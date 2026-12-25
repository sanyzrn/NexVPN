package runner

import (
	"context"
	"encoding/json"
	"net"
	"net/netip"
	"sync"
	"time"
)

// knownIPs caches the last resolved non-fake IPv4 per proxy hostname strictly
// in memory for the lifetime of the process. Used only as a fallback when DNS
// fails (or returns a fake-IP address) during a reconnect or network change.
var (
	knownIPsMu sync.RWMutex
	knownIPs   = make(map[string]string)

	// lookupIPv4 is overridable in unit tests.
	lookupIPv4 = func(ctx context.Context, host string) ([]netip.Addr, error) {
		return (&net.Resolver{}).LookupNetIP(ctx, "ip4", host)
	}
)

// RememberProxyIP stores the last resolved IPv4 for a proxy hostname in memory.
func RememberProxyIP(hostname, ip string) {
	if hostname == "" || ip == "" {
		return
	}
	if addr, err := netip.ParseAddr(ip); err != nil || !addr.Is4() {
		return
	}
	knownIPsMu.Lock()
	knownIPs[hostname] = ip
	knownIPsMu.Unlock()
}

// LastKnownProxyIP retrieves the last in-memory IPv4 for a proxy hostname.
func LastKnownProxyIP(hostname string) (string, bool) {
	knownIPsMu.RLock()
	ip, ok := knownIPs[hostname]
	knownIPsMu.RUnlock()
	return ip, ok
}

// fakeIPRange is used by sing-box FakeIP / VPN fake-IP pools. When multiple A
// records exist, real addresses are preferred over fake-IP addresses.
var fakeIPRange = netip.MustParsePrefix("198.18.0.0/15")

// ResolveProxyHosts pre-resolves HTTP proxy outbound hostnames to IPv4
// addresses before starting the tunnel so each outbound TCP/TLS dial avoids
// stalling on cold ISP-side DoH lookups (e.g. 1.1.1.1:443 TLS failures).
// TLS server_name stays pinned to the original hostname for strict validation.
//
// Resolution failures (or fake-IP-only answers when a real cached IP exists)
// fall back to the in-memory knownIPs cache, or leave the hostname untouched.
func ResolveProxyHosts(parent context.Context, configJSON string, timeout time.Duration) (string, map[string]string) {
	if timeout <= 0 {
		timeout = 4 * time.Second
	}
	var doc map[string]any
	if err := json.Unmarshal([]byte(configJSON), &doc); err != nil {
		return configJSON, nil
	}
	rawOutbounds, ok := doc["outbounds"].([]any)
	if !ok || len(rawOutbounds) == 0 {
		return configJSON, nil
	}

	resolved := make(map[string]string)
	var targets []map[string]any
	hostSet := make(map[string]struct{})
	for _, entry := range rawOutbounds {
		ob, ok := entry.(map[string]any)
		if !ok {
			continue
		}
		if typ, _ := ob["type"].(string); typ != "http" {
			continue
		}
		srv, _ := ob["server"].(string)
		if srv == "" {
			continue
		}
		if _, err := netip.ParseAddr(srv); err == nil {
			continue // Already an IP literal.
		}
		targets = append(targets, ob)
		hostSet[srv] = struct{}{}
	}
	if len(targets) == 0 {
		return configJSON, nil
	}

	// Resolve all unique proxy hostnames concurrently with bounded timeout.
	var wg sync.WaitGroup
	var resMu sync.Mutex
	for host := range hostSet {
		wg.Add(1)
		go func(h string) {
			defer wg.Done()
			ctx, cancel := context.WithTimeout(parent, timeout)
			defer cancel()
			ips, err := lookupIPv4(ctx, h)
			var realIP, fallbackFake netip.Addr
			if err == nil && len(ips) > 0 {
				for _, ip := range ips {
					if !ip.Is4() {
						continue
					}
					if !fakeIPRange.Contains(ip) {
						realIP = ip
						break
					}
					if !fallbackFake.IsValid() {
						fallbackFake = ip
					}
				}
			}
			resMu.Lock()
			defer resMu.Unlock()
			switch {
			case realIP.IsValid():
				ipStr := realIP.String()
				resolved[h] = ipStr
				RememberProxyIP(h, ipStr)
			default:
				if cached, ok := LastKnownProxyIP(h); ok {
					resolved[h] = cached
				} else if fallbackFake.IsValid() {
					resolved[h] = fallbackFake.String()
				}
			}
		}(host)
	}
	wg.Wait()

	if len(resolved) == 0 {
		return configJSON, nil
	}

	changed := false
	for _, ob := range targets {
		srv, _ := ob["server"].(string)
		ip, ok := resolved[srv]
		if !ok || ip == "" {
			continue
		}
		// Keep TLS server_name pinned to the real hostname for strict validation.
		if tlsMap, ok := ob["tls"].(map[string]any); ok {
			if sn, _ := tlsMap["server_name"].(string); sn == "" {
				tlsMap["server_name"] = srv
			}
		} else {
			ob["tls"] = map[string]any{"enabled": true, "server_name": srv}
		}
		ob["server"] = ip
		delete(ob, "domain_resolver")
		changed = true
	}

	if !changed {
		return configJSON, nil
	}
	encoded, err := json.Marshal(doc)
	if err != nil {
		return configJSON, nil
	}
	return string(encoded), resolved
}
