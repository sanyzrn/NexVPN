package runner

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"strings"
	"sync"
	"time"
)

// defaultDNSCacheTTL controls how long a resolved real IPv4 stays fresh in
// memory before re-querying OS DNS. Even after expiry, the last known real IP
// remains usable as a fallback if DNS fails or returns a fake/sinkhole IP.
const defaultDNSCacheTTL = 5 * time.Minute

type cachedIPEntry struct {
	ip        string
	expiresAt time.Time
	discardAt time.Time
}

var (
	knownIPsMu   sync.RWMutex
	networkEpoch uint64
	knownIPs     = make(map[string]cachedIPEntry)

	// nowFunc, lookupIPv4, and lookupDoHIPv4 are overridable in unit tests.
	nowFunc    = time.Now
	lookupIPv4 = func(ctx context.Context, host string) ([]netip.Addr, error) {
		return (&net.Resolver{}).LookupNetIP(ctx, "ip4", host)
	}
	// lookupDoHIPv4 falls back to public DNS-over-HTTPS (strict TLS) only when
	// OS DNS fails or returns only sinkhole/private/fake-IP addresses.
	lookupDoHIPv4 = defaultDoHLookupIPv4
	dohClient     = &http.Client{
		CheckRedirect: func(*http.Request, []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
)

var (
	// fakeIPRange is used by sing-box FakeIP / VPN fake-IP pools.
	fakeIPRange = netip.MustParsePrefix("198.18.0.0/15")
	// cgnatRange is RFC 6598 shared address space (never a public proxy IP).
	cgnatRange = netip.MustParsePrefix("100.64.0.0/10")
	// thisNetworkRange is 0.0.0.0/8.
	thisNetworkRange = netip.MustParsePrefix("0.0.0.0/8")

	dohAResolvers = []string{
		"https://1.0.0.1/dns-query",
		"https://1.1.1.1/dns-query",
		"https://8.8.4.4/resolve",
		"https://8.8.8.8/resolve",
	}
)

// isDisallowedResolvedIP rejects fake-IP, private/RFC1918 (e.g. ISP sinkhole
// 10.10.34.36), loopback, link-local, CGNAT, multicast, and unspecified IPs
// returned when resolving a public proxy hostname.
func isDisallowedResolvedIP(addr netip.Addr) bool {
	if !addr.IsValid() || !addr.Is4() {
		return true
	}
	addr = addr.Unmap()
	return !addr.IsGlobalUnicast() || addr.As4()[0] >= 240 || fakeIPRange.Contains(addr) ||
		cgnatRange.Contains(addr) ||
		thisNetworkRange.Contains(addr) ||
		addr.IsPrivate() ||
		addr.IsLoopback() ||
		addr.IsLinkLocalUnicast() ||
		addr.IsLinkLocalMulticast() ||
		addr.IsMulticast() ||
		addr.IsUnspecified()
}

// RememberProxyIP stores a real public IPv4 for a proxy hostname in memory
// with a TTL. Private, sinkhole, loopback, and fake-IP addresses are ignored.
func RememberProxyIP(hostname, ip string) {
	if hostname == "" || ip == "" {
		return
	}
	addr, err := netip.ParseAddr(ip)
	if err != nil || isDisallowedResolvedIP(addr) {
		return
	}
	knownIPsMu.Lock()
	rememberLocked(hostname, addr)
	knownIPsMu.Unlock()
}
func rememberLocked(hostname string, addr netip.Addr) {
	if _, ok := knownIPs[hostname]; !ok && len(knownIPs) >= 128 {
		oldest := ""
		for key, entry := range knownIPs {
			if oldest == "" || entry.discardAt.Before(knownIPs[oldest].discardAt) {
				oldest = key
			}
		}
		delete(knownIPs, oldest)
	}
	knownIPs[hostname] = cachedIPEntry{
		discardAt: nowFunc().Add(6 * time.Hour),
		ip:        addr.Unmap().String(),
		expiresAt: nowFunc().Add(defaultDNSCacheTTL),
	}
}

// MarkProxyIPCacheStale expires TTLs after a network change so the next lookup
// refreshes DNS on the new ISP while preserving last-known-good real IPv4s as
// a fallback if the new network's DNS fails or poisons answers.
func MarkProxyIPCacheStale() {
	knownIPsMu.Lock()
	networkEpoch++
	for host, entry := range knownIPs {
		entry.expiresAt = time.Time{}
		knownIPs[host] = entry
	}
	knownIPsMu.Unlock()
}

// LastKnownProxyIP retrieves the last in-memory real IPv4 for a proxy hostname
// (even if expired, for fallback when DNS fails).
func LastKnownProxyIP(hostname string) (string, bool) {
	knownIPsMu.RLock()
	entry, ok := knownIPs[hostname]
	knownIPsMu.RUnlock()
	if !ok || !nowFunc().Before(entry.discardAt) {
		return "", false
	}
	return entry.ip, true
}

// InvalidateProxyIP clears a cached IPv4 mapping only if it still matches badIP
// (e.g. after a TCP/TLS/timeout failure against a stale rotated server IP) so
// subsequent lookups re-query OS/DoH DNS instead of pinning a dead address.
func InvalidateProxyIP(hostname, badIP string) {
	if hostname == "" || badIP == "" {
		return
	}
	knownIPsMu.Lock()
	if entry, ok := knownIPs[hostname]; ok && entry.ip == badIP {
		delete(knownIPs, hostname)
	}
	knownIPsMu.Unlock()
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
	networkEpoch++
	clear(knownIPs)
	knownIPsMu.Unlock()
}

type dohJSONAnswer struct {
	Name string `json:"name"`
	Type int    `json:"type"`
	Data string `json:"data"`
}

type dohJSONResponse struct {
	Status int             `json:"Status"`
	Answer []dohJSONAnswer `json:"Answer"`
}

// Follow only the queried name's CNAME chain, independent of answer order.
// Ignore unrelated A records, private addresses and cyclic aliases.
func proxyAnswers(host string, answers []dohJSONAnswer) []netip.Addr {
	normalize := func(v string) string { return strings.ToLower(strings.TrimSuffix(strings.TrimSpace(v), ".")) }
	name := normalize(host)
	seen := map[string]bool{}
	for depth := 0; depth <= 8 && name != "" && !seen[name]; depth++ {
		seen[name] = true
		var ips []netip.Addr
		var alias string
		for _, ans := range answers {
			if normalize(ans.Name) != name {
				continue
			}
			switch ans.Type {
			case 5:
				alias = normalize(ans.Data)
			case 1:
				if ip, err := netip.ParseAddr(strings.TrimSpace(ans.Data)); err == nil && !isDisallowedResolvedIP(ip) {
					ips = append(ips, ip)
				}
			}
		}
		if len(ips) > 0 {
			return ips
		}
		name = alias
	}
	return nil
}

func defaultDoHLookupIPv4(parent context.Context, host string) ([]netip.Addr, error) {
	if parent.Err() != nil {
		return nil, parent.Err()
	}
	ctx, cancel := context.WithTimeout(parent, 1800*time.Millisecond)
	defer cancel()

	type res struct {
		ips []netip.Addr
		err error
	}
	ch := make(chan res, len(dohAResolvers))
	for _, endpoint := range dohAResolvers {
		go func(base string) {
			u := base + "?name=" + url.QueryEscape(host) + "&type=A"
			req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
			if err != nil {
				ch <- res{err: err}
				return
			}
			req.Header.Set("Accept", "application/dns-json")
			resp, err := dohClient.Do(req)
			if err != nil {
				ch <- res{err: err}
				return
			}
			defer resp.Body.Close()
			if resp.StatusCode != http.StatusOK {
				ch <- res{err: fmt.Errorf("DoH HTTP %d", resp.StatusCode)}
				return
			}
			var decoded dohJSONResponse
			if err := json.NewDecoder(io.LimitReader(resp.Body, 65536)).Decode(&decoded); err != nil || decoded.Status != 0 {
				ch <- res{err: err}
				return
			}
			ch <- res{ips: proxyAnswers(host, decoded.Answer)}
		}(endpoint)
	}
	for i := 0; i < len(dohAResolvers); i++ {
		select {
		case r := <-ch:
			if r.err == nil && len(r.ips) > 0 {
				return r.ips, nil
			}
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}
	return nil, nil
}

// Race strict DoH only when OS DNS is slow or did not return a usable IP.
// A bounded stale answer is eligible only after both resolvers were tried.
func ResolveHostIPv4(parent context.Context, host string, timeout time.Duration) string {
	if host == "" || parent.Err() != nil {
		return ""
	}
	if _, err := netip.ParseAddr(host); err == nil {
		return host
	}
	if fresh, ok := freshCachedProxyIP(host); ok {
		return fresh
	}
	knownIPsMu.RLock()
	epoch := networkEpoch
	knownIPsMu.RUnlock()
	if timeout <= 0 {
		timeout = 2500 * time.Millisecond
	}
	ctx, cancel := context.WithTimeout(parent, timeout)
	defer cancel()
	answers := make(chan netip.Addr, 2)
	lookup := func(fn func(context.Context, string) ([]netip.Addr, error)) {
		if fn != nil {
			if ips, err := fn(ctx, host); err == nil {
				for _, ip := range ips {
					if !isDisallowedResolvedIP(ip) {
						answers <- ip
						return
					}
				}
			}
		}
		answers <- netip.Addr{}
	}
	go lookup(lookupIPv4)
	timer := time.NewTimer(min(300*time.Millisecond, timeout/4))
	defer timer.Stop()
	doh := lookupDoHIPv4
	started := false
	startDoH := func() {
		if !started {
			started = true
			go lookup(doh)
		}
	}
	for remaining := 2; remaining > 0; {
		select {
		case ip := <-answers:
			remaining--
			if ip.IsValid() {
				knownIPsMu.Lock()
				defer knownIPsMu.Unlock()
				if epoch != networkEpoch || parent.Err() != nil {
					return ""
				}
				rememberLocked(host, ip)
				return ip.String()
			}
			startDoH()
		case <-timer.C:
			startDoH()
		case <-ctx.Done():
			remaining = 0
		}
	}
	if parent.Err() != nil {
		return ""
	}
	knownIPsMu.RLock()
	defer knownIPsMu.RUnlock()
	if epoch != networkEpoch {
		return ""
	}
	cached := knownIPs[host]
	if nowFunc().Before(cached.discardAt) {
		return cached.ip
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
