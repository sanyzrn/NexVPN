package runner

import (
	"bufio"
	"context"
	"crypto/tls"
	"encoding/base64"
	"net"
	"net/http"
	"net/netip"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func startTrustedConnectProxy(t *testing.T, username, password string, cert tls.Certificate) (int, func()) {
	t.Helper()
	listener, err := tls.Listen("tcp", "127.0.0.1:0", &tls.Config{Certificates: []tls.Certificate{cert}})
	if err != nil {
		t.Fatal(err)
	}
	expectedAuth := "Basic " + base64.StdEncoding.EncodeToString([]byte(username+":"+password))
	go func() {
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			go func(c net.Conn) {
				defer c.Close()
				r := bufio.NewReader(c)
				req, err := http.ReadRequest(r)
				if err != nil || req.Method != http.MethodConnect {
					return
				}
				if req.Header.Get("Proxy-Authorization") != expectedAuth {
					_, _ = c.Write([]byte("HTTP/1.1 407 Proxy Authentication Required\r\nContent-Length: 0\r\n\r\n"))
					return
				}
				_, _ = c.Write([]byte("HTTP/1.1 200 Connection Established\r\n\r\n"))
				targetTLS := tls.Server(c, &tls.Config{Certificates: []tls.Certificate{cert}})
				if err := targetTLS.Handshake(); err != nil {
					return
				}
				inner := bufio.NewReader(targetTLS)
				for i := 0; i < 2; i++ {
					innerReq, err := http.ReadRequest(inner)
					if err != nil {
						return
					}
					_ = innerReq.Body.Close()
					connHdr := "keep-alive"
					if innerReq.Close || i == 1 {
						connHdr = "close"
					}
					_, _ = targetTLS.Write([]byte("HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: " + connHdr + "\r\n\r\n"))
					if connHdr == "close" {
						return
					}
				}
			}(conn)
		}
	}()
	return listener.Addr().(*net.TCPAddr).Port, func() { _ = listener.Close() }
}

func TestDNSTTLCacheSkipsRepeatedLookupsAndExpires(t *testing.T) {
	ClearProxyIPCache()
	prevLookup := lookupIPv4
	prevNow := nowFunc
	defer func() {
		lookupIPv4 = prevLookup
		nowFunc = prevNow
		ClearProxyIPCache()
	}()

	cur := time.Date(2026, 12, 25, 12, 0, 0, 0, time.UTC)
	nowFunc = func() time.Time { return cur }
	var calls atomic.Int32
	lookupIPv4 = func(ctx context.Context, host string) ([]netip.Addr, error) {
		calls.Add(1)
		return []netip.Addr{netip.MustParseAddr("192.0.2.42")}, nil
	}

	if ip := ResolveHostIPv4(context.Background(), "ttl.invalid", time.Second); ip != "192.0.2.42" {
		t.Fatalf("unexpected first ip: %s", ip)
	}
	if ip := ResolveHostIPv4(context.Background(), "ttl.invalid", time.Second); ip != "192.0.2.42" {
		t.Fatalf("unexpected cached ip: %s", ip)
	}
	if got := calls.Load(); got != 1 {
		t.Fatalf("expected 1 DNS lookup inside TTL, got %d", got)
	}

	// Advance past TTL: triggers refresh.
	cur = cur.Add(defaultDNSCacheTTL + time.Second)
	if ip := ResolveHostIPv4(context.Background(), "ttl.invalid", time.Second); ip != "192.0.2.42" {
		t.Fatalf("unexpected refreshed ip: %s", ip)
	}
	if got := calls.Load(); got != 2 {
		t.Fatalf("expected 2 DNS lookups after TTL expiry, got %d", got)
	}
}

func TestProbeHostLatencyAndBatch(t *testing.T) {
	_, leafCert, caPool := generateTestPKI(t)
	prev := probeRootCAs
	probeRootCAs = caPool
	defer func() { probeRootCAs = prev }()

	port, closeProxy := startTrustedConnectProxy(t, "u", "p", leafCert)
	defer closeProxy()

	okRes := ProbeHostLatency(context.Background(), "127.0.0.1", port, "u", "p", "target.invalid:443", 3*time.Second)
	if !okRes.OK || okRes.Status != ProbeOK {
		t.Fatalf("expected ok direct probe, got %+v", okRes)
	}
	if !okRes.RTTIsWarm || okRes.RTTMs < 0 || okRes.TotalMs < okRes.RTTMs {
		t.Fatalf("unexpected latency breakdown: %+v", okRes)
	}
	if okRes.DNSMs == nil || okRes.TCPMs == nil || okRes.ProxyTLSMs == nil || okRes.ProxyAuthMs == nil || okRes.WarmRTTMs == nil {
		t.Fatalf("expected separated phase timings on direct probe, got %+v", okRes)
	}

	// Untrusted proxy cert must be rejected strictly (never bypassed).
	untrustedPort, closeUntrusted := startTestConnectProxy(t, "u", "p", leafCert)
	defer closeUntrusted()
	untrusted := ProbeHostLatency(context.Background(), "127.0.0.1", untrustedPort, "u", "p", "target.invalid:443", 3*time.Second)
	if untrusted.OK || untrusted.Status != ProbeTLSError {
		t.Fatalf("expected strict tls_error for untrusted proxy cert, got %+v", untrusted)
	}

	badAuth := ProbeHostLatency(context.Background(), "127.0.0.1", port, "u", "wrong", "target.invalid:443", 3*time.Second)
	if badAuth.OK || badAuth.Status != ProbeProxyAuthRequired {
		t.Fatalf("expected 407 auth failure, got %+v", badAuth)
	}

	batch := ProbeHostsBatch(context.Background(), HostLatencyRequest{
		Hosts:       []string{"127.0.0.1", "127.0.0.1"},
		Port:        port,
		Username:    "u",
		Password:    "p",
		Target:      "target.invalid:443",
		TimeoutMs:   3000,
		Concurrency: 4,
	}, nil)
	if len(batch) != 1 || !batch[0].OK {
		t.Fatalf("expected 1 deduplicated OK batch result, got %+v", batch)
	}
}

func TestValidateServiceConfigPolicy(t *testing.T) {
	valid := `{
		"log": {"level": "warn", "timestamp": true},
		"dns": {
			"servers": [
				{"tag": "remote-dns", "type": "https", "server": "1.1.1.1", "detour": "proxy"},
				{"tag": "fake-dns", "type": "fakeip", "inet4_range": "198.18.0.0/15"},
				{"tag": "bootstrap-dns", "type": "local"}
			],
			"rules": [{"query_type": ["A"], "server": "fake-dns"}],
			"final": "remote-dns"
		},
		"inbounds": [{"type": "tun", "tag": "tun-in", "address": ["172.26.142.1/30"], "mtu": 1400, "auto_route": true, "strict_route": true, "stack": "gvisor"}],
		"outbounds": [
			{"type": "http", "tag": "ws-1", "server": "192.0.2.1", "server_port": 443, "username": "u", "password": "p", "connect_timeout": "4s", "tls": {"enabled": true, "server_name": "a.example.com", "insecure": false}},
			{"type": "urltest", "tag": "proxy", "outbounds": ["ws-1"], "url": "https://cp.cloudflare.com/generate_204"},
			{"type": "direct", "tag": "direct"}
		],
		"route": {"rules": [{"action": "sniff"}], "final": "proxy", "auto_detect_interface": true, "default_domain_resolver": "bootstrap-dns"}
	}`
	if err := ValidateServiceConfig(valid); err != nil {
		t.Fatalf("expected valid service config on 443, got: %v", err)
	}
	valid9443 := strings.Replace(valid, `"server_port": 443`, `"server_port": 9443`, 1)
	if err := ValidateServiceConfig(valid9443); err != nil {
		t.Fatalf("expected valid service config on 9443, got: %v", err)
	}

	cases := []struct {
		name string
		cfg  string
	}{
		{"experimental clash api", strings.Replace(valid, `"log":`, `"experimental":{"clash_api":{"external_controller":"127.0.0.1:9090"}},"log":`, 1)},
		{"log file output", strings.Replace(valid, `"level": "warn"`, `"level": "warn", "output": "C:\\temp\\evil.log"`, 1)},
		{"insecure tls", strings.Replace(valid, `"insecure": false`, `"insecure": true`, 1)},
		{"disallowed port 8080", strings.Replace(valid, `"server_port": 443`, `"server_port": 8080`, 1)},
		{"disallowed port 8443", strings.Replace(valid, `"server_port": 443`, `"server_port": 8443`, 1)},
		{"disallowed port 80", strings.Replace(valid, `"server_port": 443`, `"server_port": 80`, 1)},
		{"urltest with direct", strings.Replace(valid, `"outbounds": ["ws-1"]`, `"outbounds": ["ws-1","direct"]`, 1)},
		{"disallowed inbound", strings.Replace(valid, `"type": "tun"`, `"type": "mixed"`, 1)},
		{"oversized", strings.Repeat(" ", MaxServiceConfigBytes+10)},
	}
	for _, tc := range cases {
		if err := ValidateServiceConfig(tc.cfg); err == nil {
			t.Errorf("case %q: expected policy rejection, got nil", tc.name)
		}
	}
}

func TestResolveHostIPv4RejectsSinkholeFallsBackToDoHAndKeepsStaleCache(t *testing.T) {
	ClearProxyIPCache()
	prevLookup := lookupIPv4
	prevDoH := lookupDoHIPv4
	defer func() {
		lookupIPv4 = prevLookup
		lookupDoHIPv4 = prevDoH
		ClearProxyIPCache()
	}()

	// Private/sinkhole IP (e.g. ISP sinkhole 10.10.34.36) must never be cached.
	RememberProxyIP("sink.invalid", "10.10.34.36")
	if _, ok := LastKnownProxyIP("sink.invalid"); ok {
		t.Fatal("expected sinkhole/private IP to be rejected from cache")
	}

	// OS DNS returns only ISP sinkhole IPs; DoH fallback recovers public IPv4.
	var dohCalls atomic.Int32
	lookupIPv4 = func(ctx context.Context, host string) ([]netip.Addr, error) {
		return []netip.Addr{
			netip.MustParseAddr("10.10.34.36"),
			netip.MustParseAddr("100.64.0.10"),
			netip.MustParseAddr("192.168.1.1"),
		}, nil
	}
	lookupDoHIPv4 = func(ctx context.Context, host string) ([]netip.Addr, error) {
		dohCalls.Add(1)
		return []netip.Addr{netip.MustParseAddr("203.0.113.77")}, nil
	}
	got := ResolveHostIPv4(context.Background(), "sink.invalid", 2*time.Second)
	if got != "203.0.113.77" {
		t.Fatalf("expected DoH public IPv4 recovery, got %q", got)
	}
	if dohCalls.Load() != 1 {
		t.Fatalf("expected 1 DoH call, got %d", dohCalls.Load())
	}

	// Network change marks cache stale without wiping last-known-good IPv4.
	MarkProxyIPCacheStale()
	var osCalls atomic.Int32
	lookupIPv4 = func(ctx context.Context, host string) ([]netip.Addr, error) {
		osCalls.Add(1)
		return []netip.Addr{netip.MustParseAddr("10.10.34.36")}, nil
	}
	// Still returns last-known-good public IPv4 even when new ISP returns sinkhole.
	gotAfterSwitch := ResolveHostIPv4(context.Background(), "sink.invalid", 2*time.Second)
	if gotAfterSwitch != "203.0.113.77" {
		t.Fatalf("expected stale real IPv4 fallback after network switch, got %q", gotAfterSwitch)
	}
	if osCalls.Load() != 1 {
		t.Fatalf("expected fresh OS lookup after MarkProxyIPCacheStale, got %d", osCalls.Load())
	}

	// InvalidateProxyIP removes stale IP only when matching.
	InvalidateProxyIP("sink.invalid", "192.0.2.9")
	if ip, ok := LastKnownProxyIP("sink.invalid"); !ok || ip != "203.0.113.77" {
		t.Fatalf("expected non-matching invalidation to keep cached ip, got %q ok=%v", ip, ok)
	}
	InvalidateProxyIP("sink.invalid", "203.0.113.77")
	if _, ok := LastKnownProxyIP("sink.invalid"); ok {
		t.Fatal("expected matching InvalidateProxyIP to clear cached ip")
	}
}

func TestProbeHostLatencyClassifiesDNSTCPAndTrafficErrors(t *testing.T) {
	ClearProxyIPCache()
	prevLookup := lookupIPv4
	prevDoH := lookupDoHIPv4
	defer func() {
		lookupIPv4 = prevLookup
		lookupDoHIPv4 = prevDoH
		ClearProxyIPCache()
	}()

	// 1. DNS failure must report dns_error / phase=dns.
	lookupIPv4 = func(ctx context.Context, host string) ([]netip.Addr, error) {
		return nil, &net.DNSError{Err: "no such host", Name: host}
	}
	lookupDoHIPv4 = nil
	dnsRes := ProbeHostLatency(context.Background(), "missing.invalid", 443, "u", "p", "target.invalid:443", 2*time.Second)
	if dnsRes.OK || dnsRes.Status != ProbeDNSError || dnsRes.Phase != "dns" {
		t.Fatalf("expected dns_error phase=dns, got %+v", dnsRes)
	}

	// 2. Closed port on IP literal must report tcp_error / phase=tcp.
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	closedPort := ln.Addr().(*net.TCPAddr).Port
	_ = ln.Close()
	tcpRes := ProbeHostLatency(context.Background(), "127.0.0.1", closedPort, "u", "p", "target.invalid:443", 2*time.Second)
	if tcpRes.OK || (tcpRes.Status != ProbeTCPError && tcpRes.Status != ProbeTimeout) || tcpRes.Phase != "tcp" {
		t.Fatalf("expected tcp_error/timeout phase=tcp, got %+v", tcpRes)
	}

	// 3. Proxy succeeds TLS + 200 CONNECT then drops tunnel before target HTTP -> traffic_error.
	_, leafCert, caPool := generateTestPKI(t)
	prevCA := probeRootCAs
	probeRootCAs = caPool
	defer func() { probeRootCAs = prevCA }()
	dropListener, err := tls.Listen("tcp", "127.0.0.1:0", &tls.Config{Certificates: []tls.Certificate{leafCert}})
	if err != nil {
		t.Fatal(err)
	}
	defer dropListener.Close()
	go func() {
		conn, acceptErr := dropListener.Accept()
		if acceptErr != nil {
			return
		}
		defer conn.Close()
		r := bufio.NewReader(conn)
		_, _ = http.ReadRequest(r)
		_, _ = conn.Write([]byte("HTTP/1.1 200 Connection Established\r\n\r\n"))
		// Immediately close without relaying target TLS/HTTP traffic.
	}()
	dropPort := dropListener.Addr().(*net.TCPAddr).Port
	trafficRes := ProbeHostLatency(context.Background(), "127.0.0.1", dropPort, "u", "p", "target.invalid:443", 2*time.Second)
	if trafficRes.OK || trafficRes.Status != ProbeTrafficError || trafficRes.Phase != "target_tls" {
		t.Fatalf("expected traffic_error phase=target_tls, got %+v", trafficRes)
	}
}
