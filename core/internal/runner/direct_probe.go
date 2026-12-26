package runner

import (
	"bufio"
	"context"
	"crypto/tls"
	"encoding/base64"
	"net"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"
)

// HostLatencyRequest describes a lightweight direct HTTPS CONNECT batch probe.
// No TUN device, routing rule, or sing-box instance is created.
type HostLatencyRequest struct {
	Hosts        []string `json:"hosts"`
	Port         int      `json:"port,omitempty"`
	Username     string   `json:"username"`
	Password     string   `json:"password"`
	BearerToken  string   `json:"bearer_token,omitempty"`
	Target       string   `json:"target,omitempty"`
	TimeoutMs    int      `json:"timeout_ms,omitempty"`
	Concurrency  int      `json:"concurrency,omitempty"`
	ExcludeTunIP string   `json:"exclude_tun_ip,omitempty"`
}

// HostLatencyResult holds measured round-trip latency separate from DNS,
// TCP, TLS, auth, and cold connection establishment time for a single proxy host.
type HostLatencyResult struct {
	Host        string `json:"host"`
	Port        int    `json:"port,omitempty"`
	ResolvedIP  string `json:"resolved_ip,omitempty"`
	OK          bool   `json:"ok"`
	Status      string `json:"status"`
	Phase       string `json:"phase,omitempty"`
	RTTMs       int64  `json:"rtt_ms,omitempty"`
	EstablishMs int64  `json:"establish_ms,omitempty"`
	DNSMs       *int64 `json:"dns_ms,omitempty"`
	TCPMs       *int64 `json:"tcp_ms,omitempty"`
	ProxyTLSMs  *int64 `json:"proxy_tls_ms,omitempty"`
	ProxyAuthMs *int64 `json:"proxy_auth_ms,omitempty"`
	TargetTLSMs int64  `json:"target_tls_ms,omitempty"`
	HTTPMs      int64  `json:"http_ms,omitempty"`
	WarmRTTMs   *int64 `json:"warm_rtt_ms,omitempty"`
	TotalMs     int64  `json:"total_ms,omitempty"`
	RTTIsWarm   bool   `json:"rtt_is_warm,omitempty"`
	HTTPStatus  int    `json:"http_status,omitempty"`
	Error       string `json:"error,omitempty"`
}

// isValidBearerToken rejects empty, oversized, or control/whitespace-bearing
// tokens before they are written into a raw CONNECT request, preventing header
// injection in the zero-TUN probe path.
func isValidBearerToken(token string) bool {
	if token == "" || len(token) > 8192 {
		return false
	}
	for _, r := range token {
		if r <= 0x20 || r >= 0x7f {
			return false
		}
	}
	return true
}

// ProbeHostLatency connects directly to a Windscribe HTTPS CONNECT proxy with
// strict TLS validation, measures tunnel establishment separately from warm
// HTTP HEAD round-trip latency, and caches the real resolved IPv4 in memory.
func ProbeHostLatency(
	parent context.Context,
	host string,
	port int,
	username string,
	password string,
	targetHost string,
	timeout time.Duration,
) HostLatencyResult {
	return probeHostLatencyWithBypass(parent, host, port, username, password, "", targetHost, timeout, 0)
}

func probeHostLatencyWithBypass(
	parent context.Context,
	host string,
	port int,
	username string,
	password string,
	bearerToken string,
	targetHost string,
	timeout time.Duration,
	bypassIfaceIdx int,
) HostLatencyResult {
	host = strings.TrimSpace(host)
	res := HostLatencyResult{Host: host, Status: ProbeConnectFailed}
	if host == "" {
		res.Error = "empty host"
		return res
	}
	if port <= 0 || port > 65535 {
		port = 443
	}
	res.Port = port
	bearerToken = strings.TrimSpace(bearerToken)
	if bearerToken != "" && !isValidBearerToken(bearerToken) {
		res.Phase = "proxy_auth"
		res.Status = ProbeConnectFailed
		res.Error = "invalid bearer token"
		return res
	}
	if timeout <= 0 {
		timeout = 3500 * time.Millisecond
	}
	targetAddr, targetName := normalizeTarget(targetHost)

	ctx, cancel := context.WithTimeout(parent, timeout)
	defer cancel()

	totalStart := time.Now()
	dnsTimeout := timeout / 2
	if dnsTimeout < 800*time.Millisecond {
		dnsTimeout = 800 * time.Millisecond
	}
	if dnsTimeout > 2200*time.Millisecond {
		dnsTimeout = 2200 * time.Millisecond
	}
	dnsStart := time.Now()
	resolvedIP := ResolveHostIPv4(ctx, host, dnsTimeout)
	res.DNSMs = int64Ptr(time.Since(dnsStart).Milliseconds())
	if resolvedIP == "" {
		res.Phase = "dns"
		if ctx.Err() != nil {
			res.Status = ProbeTimeout
			res.Error = redactProbeError(ctx.Err())
		} else {
			res.Status = ProbeDNSError
			res.Error = "dns lookup failed"
		}
		res.TotalMs = time.Since(totalStart).Milliseconds()
		return res
	}
	usedCache := resolvedIP != host
	res.ResolvedIP = resolvedIP
	if err := ctx.Err(); err != nil {
		pr := classifyPhaseError(ctx, ProbeResult{Target: targetAddr}, "dns", err)
		res.Status = pr.Status
		res.Phase = pr.Phase
		res.Error = pr.Error
		res.TotalMs = time.Since(totalStart).Milliseconds()
		return res
	}

	dialer := &net.Dialer{}
	if bypassIfaceIdx > 0 {
		bindSocketToInterface(dialer, bypassIfaceIdx)
	}
	tcpStart := time.Now()
	rawConn, err := dialer.DialContext(ctx, "tcp4", net.JoinHostPort(resolvedIP, strconv.Itoa(port)))
	res.TCPMs = int64Ptr(time.Since(tcpStart).Milliseconds())
	if err != nil {
		if usedCache {
			InvalidateProxyIP(host, resolvedIP)
		}
		pr := classifyPhaseError(ctx, ProbeResult{Target: targetAddr}, "tcp", err)
		res.Status = pr.Status
		res.Phase = pr.Phase
		res.Error = pr.Error
		res.TotalMs = time.Since(totalStart).Milliseconds()
		return res
	}
	defer rawConn.Close()
	if deadline, ok := ctx.Deadline(); ok {
		_ = rawConn.SetDeadline(deadline)
	}

	// Strict TLS handshake pinned to the original proxy hostname (never IP).
	tlsStart := time.Now()
	pTLS := tls.Client(rawConn, &tls.Config{
		ServerName: host,
		MinVersion: tls.VersionTLS12,
		RootCAs:    probeRootCAs,
	})
	if err := pTLS.HandshakeContext(ctx); err != nil {
		res.ProxyTLSMs = int64Ptr(time.Since(tlsStart).Milliseconds())
		if usedCache {
			InvalidateProxyIP(host, resolvedIP)
		}
		pr := classifyPhaseError(ctx, ProbeResult{Target: targetAddr}, "proxy_tls", err)
		res.Status = pr.Status
		res.Phase = pr.Phase
		res.Error = pr.Error
		res.TotalMs = time.Since(totalStart).Milliseconds()
		return res
	}
	res.ProxyTLSMs = int64Ptr(time.Since(tlsStart).Milliseconds())

	// HTTP CONNECT + proxy authentication (Bearer token or Basic credentials).
	authStart := time.Now()
	var reqBuf strings.Builder
	reqBuf.WriteString("CONNECT ")
	reqBuf.WriteString(targetAddr)
	reqBuf.WriteString(" HTTP/1.1\r\nHost: ")
	reqBuf.WriteString(targetAddr)
	reqBuf.WriteString("\r\nProxy-Connection: Keep-Alive\r\n")
	switch {
	case bearerToken != "":
		reqBuf.WriteString("Proxy-Authorization: Bearer ")
		reqBuf.WriteString(bearerToken)
		reqBuf.WriteString("\r\n")
	case username != "":
		token := base64.StdEncoding.EncodeToString([]byte(username + ":" + password))
		reqBuf.WriteString("Proxy-Authorization: Basic ")
		reqBuf.WriteString(token)
		reqBuf.WriteString("\r\n")
	}
	reqBuf.WriteString("\r\n")
	if _, err := pTLS.Write([]byte(reqBuf.String())); err != nil {
		res.ProxyAuthMs = int64Ptr(time.Since(authStart).Milliseconds())
		pr := classifyPhaseError(ctx, ProbeResult{Target: targetAddr}, "proxy_auth", err)
		res.Status = pr.Status
		res.Phase = pr.Phase
		res.Error = pr.Error
		res.TotalMs = time.Since(totalStart).Milliseconds()
		return res
	}
	proxyReader := bufio.NewReader(pTLS)
	connectResp, err := http.ReadResponse(proxyReader, &http.Request{Method: http.MethodConnect})
	res.ProxyAuthMs = int64Ptr(time.Since(authStart).Milliseconds())
	if err != nil {
		pr := classifyPhaseError(ctx, ProbeResult{Target: targetAddr}, "proxy_auth", err)
		res.Status = pr.Status
		res.Phase = pr.Phase
		res.Error = pr.Error
		res.TotalMs = time.Since(totalStart).Milliseconds()
		return res
	}
	_ = connectResp.Body.Close()
	if connectResp.StatusCode == http.StatusProxyAuthRequired {
		res.Status = ProbeProxyAuthRequired
		res.Phase = "proxy_auth"
		res.HTTPStatus = connectResp.StatusCode
		res.Error = "proxy authentication required"
		res.TotalMs = time.Since(totalStart).Milliseconds()
		return res
	}
	if connectResp.StatusCode != http.StatusOK {
		res.Status = ProbeConnectFailed
		res.Phase = "proxy_auth"
		res.HTTPStatus = connectResp.StatusCode
		res.Error = "unexpected proxy status " + strconv.Itoa(connectResp.StatusCode)
		res.TotalMs = time.Since(totalStart).Milliseconds()
		return res
	}
	res.EstablishMs = time.Since(totalStart).Milliseconds()

	var tunnelConn net.Conn = pTLS
	if proxyReader.Buffered() > 0 {
		tunnelConn = &bufferedConn{Conn: pTLS, reader: proxyReader}
	}

	probeRes := ProbeResult{Target: targetAddr}
	if err := probeOverTunnelConn(ctx, tunnelConn, targetName, totalStart, &probeRes); err != nil {
		phase := probeRes.Phase
		if phase == "" {
			phase = "target_tls"
		}
		probeRes = classifyPhaseError(ctx, probeRes, phase, err)
	}
	res.OK = probeRes.OK
	res.Status = probeRes.Status
	res.Phase = probeRes.Phase
	res.RTTMs = probeRes.RTTMs
	res.TargetTLSMs = probeRes.TargetTLSMs
	res.HTTPMs = probeRes.HTTPMs
	res.WarmRTTMs = probeRes.WarmRTTMs
	res.RTTIsWarm = probeRes.RTTIsWarm
	res.TotalMs = probeRes.TotalMs
	res.HTTPStatus = probeRes.HTTPStatus
	res.Error = probeRes.Error
	return res
}

// ProbeHostsBatch probes multiple hosts with bounded concurrency, invoking
// onResult as each probe completes so callers can stream live UI updates and
// cancel early.
func ProbeHostsBatch(
	ctx context.Context,
	req HostLatencyRequest,
	onResult func(HostLatencyResult),
) []HostLatencyResult {
	seen := make(map[string]struct{}, len(req.Hosts))
	hosts := make([]string, 0, len(req.Hosts))
	for _, h := range req.Hosts {
		h = strings.TrimSpace(h)
		if h == "" {
			continue
		}
		if _, dup := seen[h]; dup {
			continue
		}
		seen[h] = struct{}{}
		hosts = append(hosts, h)
	}
	if len(hosts) == 0 {
		return nil
	}

	concurrency := req.Concurrency
	if concurrency <= 0 {
		concurrency = 6
	}
	if concurrency > 12 {
		concurrency = 12
	}
	if concurrency > len(hosts) {
		concurrency = len(hosts)
	}
	timeout := time.Duration(req.TimeoutMs) * time.Millisecond
	if timeout <= 0 {
		timeout = 3500 * time.Millisecond
	}
	port := req.Port
	if port <= 0 {
		port = 443
	}
	target := req.Target
	if target == "" {
		target = DefaultProbeTarget
	}

	jobs := make(chan string)
	results := make([]HostLatencyResult, 0, len(hosts))
	bypassIfaceIdx := physicalInterfaceForBypass(req.ExcludeTunIP)
	var resMu sync.Mutex
	var wg sync.WaitGroup

	for i := 0; i < concurrency; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for host := range jobs {
				if ctx.Err() != nil {
					return
				}
				r := probeHostLatencyWithBypass(ctx, host, port, req.Username, req.Password, req.BearerToken, target, timeout, bypassIfaceIdx)
				if ctx.Err() != nil && !r.OK {
					return
				}
				resMu.Lock()
				results = append(results, r)
				if onResult != nil {
					onResult(r)
				}
				resMu.Unlock()
			}
		}()
	}

feed:
	for _, host := range hosts {
		select {
		case jobs <- host:
		case <-ctx.Done():
			break feed
		}
	}
	close(jobs)
	wg.Wait()
	return results
}
