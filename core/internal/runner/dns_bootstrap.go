package runner

import (
	"context"
	"encoding/json"
	"net"
	"net/netip"
	"sync"
	"time"
)

// defaultDNSCacheTTL controls how long a resolved real IPv4 stays fresh in
// memory before re-querying OS DNS. Even after expiry, the last known real IP
// remains usable as a fallback if DNS fails or returns a fake-IP address.
const defaultDNSCacheTTL = 5 * time.Minute

type cachedIPEntry struct {
	ip        string
	expiresAt time.Time
}

var (
	knownIPsMu sync.RWMutex
	knownIPs   = make(map[string]cachedIPEntry)

	// nowFunc and lookupIPv4 are overridable in unit tests.
	nowFunc    = time.Now
	lookupIPv4 = func(ctx context.Context, host string) ([]netip.Addr, error) {
		return (&net.Resolver{}).LookupNetIP(ctx, "ip4", host)
	}
)

// RememberProxyIP stores a real IPv4 for a proxy hostname in memory with a TTL.
func RememberProxyIP(hostname, ip string) {
	if hostname == "" || ip == "" {
		return
	}
	addr, err := netip.ParseAddr(ip)
	if err != nil || !addr.Is4() || fakeIPRange.Contains(addr) {
		return
	}
	knownIPsMu.Lock()
	knownIPs[hostname] = cachedIPEntry{
		ip:        ip,
		expiresAt: nowFunc().Add(defaultDNSCacheTTL),
	}
	knownIPsMu.Unlock()
}

// LastKnownProxyIP retrieves the last in-memory real IPv4 for a proxy hostname
// (even if expired, for fallback when DNS fails).
func LastKnownProxyIP(hostname string) (string, bool) {
	knownIPsMu.RLock()
	entry, ok := knownIPs[hostname]
	knownIPsMu.RUnlock()
	if !ok {
		return "", false
	}
	return entry.ip, true
}

func freshCachedProxyIP(hostname string) (string, bool) {
	knownIPsMu.RLock()
	entry, ok := knownIPs[hostname]
	knownIPsMu.RUnlock()
	if !ok || !nowFunc().Before(entry.expiresAt) {
		return "", false
	}
	return entry.ip, true
}

// ClearProxyIPCache clears the in-memory DNS cache (used in tests).
func ClearProxyIPCache() {
	knownIPsMu.Lock()
	clear(knownIPs)
	knownIPsMu.Unlock()
}

// fakeIPRange is used by sing-box FakeIP / VPN fake-IP pools. When multiple A
// records exist, real addresses are preferred over fake-IP addresses.
var fakeIPRange = netip.MustParsePrefix("198.18.0.0/15")

// ResolveHostIPv4 resolves one proxy hostname using the fresh in-memory TTL
// cache first, then OS IPv4 lookup, preferring real non-fake IPv4 addresses.
func ResolveHostIPv4(parent context.Context, host string, timeout time.Duration) string {
	if host == "" {
		return ""
	}
	if _, err := netip.ParseAddr(host); err == nil {
		return host
	}
	if fresh, ok := freshCachedProxyIP(host); ok {
		return fresh
	}
	if timeout <= 0 {
		timeout = 2500 * time.Millisecond
	}
	ctx, cancel := context.WithTimeout(parent, timeout)
	defer cancel()
	ips, err := lookupIPv4(ctx, host)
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
	if realIP.IsValid() {
		ipStr := realIP.String()
		RememberProxyIP(host, ipStr)
		return ipStr
	}
	if cached, ok := LastKnownProxyIP(host); ok {
		return cached
	}
	if fallbackFake.IsValid() {
		return fallbackFake.String()
	}
	return ""
}

// ResolveProxyHosts pre-resolves HTTP proxy outbound hostnames to IPv4
// addresses before starting the tunnel so each outbound TCP/TLS dial avoids
// stalling on cold ISP-side DoH lookups (e.g. 1.1.1.1:443 TLS failures).
// TLS server_name stays pinned to the original hostname for strict validation.
//
// Fresh cached real IPv4s return immediately (0 ms). Resolution failures (or
// fake-IP-only answers when a real cached IP exists) fall back to the
// in-memory knownIPs cache, or leave the hostname untouched.
func ResolveProxyHosts(parent context.Context, configJSON string, timeout time.Duration) (string, map[string]string) {
	if timeout <= 0 {
		timeout = 2500 * time.Millisecond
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
			ipStr := ResolveHostIPv4(parent, h, timeout)
			if ipStr == "" {
				return
			}
			resMu.Lock()
			resolved[h] = ipStr
			resMu.Unlock()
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
