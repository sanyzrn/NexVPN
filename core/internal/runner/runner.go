// Package runner wraps the trimmed SagerNet/sing-box core for NexVPN.
//
// It provides config validation, box lifecycle control, and real proxy-path
// probes (ProbeProxy and ProbeProxyDetailed) that measure cold establishment
// separately from warm HTTP round-trip latency.
package runner

import (
	"bufio"
	"context"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/netip"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"

	box "github.com/sagernet/sing-box"
	"github.com/sagernet/sing-box/adapter"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing/common"
	singjson "github.com/sagernet/sing/common/json"
	M "github.com/sagernet/sing/common/metadata"
	"github.com/sagernet/sing/service"
	"github.com/sagernet/sing/service/filemanager"
)

// Probe status values returned to the application layer.
const (
	ProbeOK                  = "ok"
	ProbeDNSError            = "dns_error"
	ProbeTCPError            = "tcp_error"
	ProbeProxyAuthRequired   = "proxy_auth_required"
	ProbeTLSError            = "tls_error"
	ProbeTimeout             = "timeout"
	ProbeTrafficError        = "traffic_error"
	ProbeConnectFailed       = "connect_failed"
	DefaultProbeTarget       = "cp.cloudflare.com:443"
	DefaultProbeTargetNoPort = "cp.cloudflare.com"
)

// ProbeResult is the structured result of a proxy-path connectivity probe.
// All phase fields are in milliseconds. RTTMs reports the warm HTTP HEAD
// round-trip time when the server keeps the TLS socket open, otherwise the
// first HTTP HEAD response time (never the full cold handshake time).
type ProbeResult struct {
	ReloadID    string `json:"reload_id,omitempty"`
	Status      string `json:"status"`
	OK          bool   `json:"ok"`
	Phase       string `json:"phase,omitempty"`
	Port        int    `json:"port,omitempty"`
	Target      string `json:"target"`
	RTTMs       int64  `json:"rtt_ms,omitempty"`
	TotalMs     int64  `json:"total_ms,omitempty"`
	EstablishMs int64  `json:"establish_ms,omitempty"`
	DNSMs       *int64 `json:"dns_ms,omitempty"`
	TCPMs       *int64 `json:"tcp_ms,omitempty"`
	ProxyTLSMs  *int64 `json:"proxy_tls_ms,omitempty"`
	ProxyAuthMs *int64 `json:"proxy_auth_ms,omitempty"`
	TargetTLSMs int64  `json:"target_tls_ms,omitempty"`
	HTTPMs      int64  `json:"http_ms,omitempty"`
	WarmRTTMs   *int64 `json:"warm_rtt_ms,omitempty"`
	RTTIsWarm   bool   `json:"rtt_is_warm,omitempty"`
	HTTPStatus  int    `json:"http_status,omitempty"`
	Error       string `json:"error,omitempty"`
}

// proxySpec stores the minimal active HTTP proxy outbound fields in memory
// for diagnostic phase probing. Cleared on Stop().
type proxySpec struct {
	server      string
	serverPort  uint16
	username    string
	password    string
	bearerToken string
	tlsEnabled  bool
	serverName string
	insecure   bool
}

// probeRootCAs is a test-only hook. Production code leaves it nil so the
// system trust store is used and TLS verification stays strict.
var probeRootCAs *x509.CertPool

// baseContext builds the sing-box context with the registries required by
// box.New. Only the modules compiled into this binary are registered
// (see scripts/build_core_*.ps1 for the trimmed build tags).
func baseContext() context.Context {
	ctx := filemanager.WithDefault(context.Background(), "", "", os.Getuid(), os.Getgid())
	return registryContext(ctx)
}

func parseConfig(ctx context.Context, configJSON string) (option.Options, error) {
	options, err := singjson.UnmarshalExtendedContext[option.Options](ctx, []byte(configJSON))
	if err != nil {
		return option.Options{}, err
	}
	return options, nil
}

func extractProxySpec(options option.Options) *proxySpec {
	// Prefer exact "proxy" HTTP outbound; when "proxy" is a urltest group over
	// sibling hosts, inspect its first HTTP member ("ws-1", etc.).
	var firstHTTP *option.HTTPOutboundOptions
	for _, ob := range options.Outbounds {
		if ob.Type != C.TypeHTTP {
			continue
		}
		httpOpts, ok := ob.Options.(*option.HTTPOutboundOptions)
		if !ok || httpOpts == nil {
			continue
		}
		if ob.Tag == "proxy" {
			return specFromHTTP(httpOpts)
		}
		if firstHTTP == nil || !isResolvedProxy(firstHTTP) && isResolvedProxy(httpOpts) {
			firstHTTP = httpOpts
		}
	}
	if firstHTTP != nil {
		return specFromHTTP(firstHTTP)
	}
	return nil
}

func specFromHTTP(httpOpts *option.HTTPOutboundOptions) *proxySpec {
	tlsOpts := common.PtrValueOrDefault(httpOpts.TLS)
	serverName := tlsOpts.ServerName
	if serverName == "" {
		serverName = httpOpts.Server
	}
	bearerToken := ""
	if headers := httpOpts.Headers.Build(); headers != nil {
		auth := strings.TrimSpace(headers.Get("Proxy-Authorization"))
		if len(auth) > len("Bearer ") && strings.EqualFold(auth[:len("Bearer ")], "Bearer ") {
			bearerToken = strings.TrimSpace(auth[len("Bearer "):])
		}
	}
	return &proxySpec{
		server:      httpOpts.Server,
		serverPort:  httpOpts.ServerPort,
		username:    httpOpts.Username,
		password:    httpOpts.Password,
		bearerToken: bearerToken,
		tlsEnabled:  tlsOpts.Enabled,
		serverName:  serverName,
		insecure:    tlsOpts.Insecure,
	}
}

// ValidateConfig parses and constructs the sing-box instance without starting
// it. Any error means the configuration is malformed or unsupported.
func ValidateConfig(configJSON string) error {
	ctx, cancel := context.WithCancel(baseContext())
	defer cancel()
	options, err := parseConfig(ctx, configJSON)
	if err != nil {
		return err
	}
	instance, err := box.New(box.Options{Context: ctx, Options: options})
	if err != nil {
		return err
	}
	return instance.Close()
}

// Runner owns a running sing-box instance.
type Runner struct {
	mu       sync.Mutex
	ctx      context.Context
	cancel   context.CancelFunc
	instance *box.Box
	spec     *proxySpec
	pending  *pendingReload
}

// NewRunner creates an idle runner.
func NewRunner() *Runner {
	return &Runner{}
}

// Start validates and starts the sing-box instance for the given config.
func (r *Runner) Start(configJSON string) error {
	return r.StartWithContext(baseContext(), configJSON)
}

// StartWithContext validates and starts the sing-box instance using a caller
// context (for example, carrying an Android adapter.PlatformInterface).
// Config parsing and proxy credentials remain strictly in memory.
//
// Config parsing and box construction happen BEFORE closing any active
// instance so malformed or unconstructable configs never tear down a working
// tunnel. Use Reload on a live TUN.
func (r *Runner) StartWithContext(parentCtx context.Context, configJSON string) error {
	r.mu.Lock()
	defer r.mu.Unlock()

	if parentCtx == nil {
		parentCtx = baseContext()
	}
	options, err := parseConfig(parentCtx, configJSON)
	if err != nil {
		return fmt.Errorf("decode config: %w", err)
	}
	spec := extractProxySpec(options)
	if len(options.Inbounds) > 0 && spec != nil {
		installSlot(&options)
	}
	ctx, cancel := context.WithCancel(parentCtx)
	instance, err := box.New(box.Options{Context: ctx, Options: options})
	if err != nil {
		cancel()
		return fmt.Errorf("create core: %w", err)
	}

	if r.instance != nil {
		r.stopLocked()
	}

	if err := instance.Start(); err != nil {
		cancel()
		_ = instance.Close()
		return fmt.Errorf("start core: %w", err)
	}
	r.ctx = ctx
	r.cancel = cancel
	if ob, ok := instance.Outbound().Outbound("proxy"); ok {
		if slot, ok := ob.(*proxySlot); ok {
			activeMeter.Store(&slot.meter)
		}
	}
	r.instance = instance
	r.spec = spec
	return nil
}

// ResetNetwork asks the active sing-box instance to reset network sockets and
// re-evaluate interfaces after a connectivity change.
func (r *Runner) ResetNetwork() {
	r.mu.Lock()
	instance := r.instance
	r.mu.Unlock()
	if instance != nil {
		instance.Network().ResetNetwork(context.Background())
	}
}

// NewContext exposes the trimmed sing-box registry context for platform
// wrappers (such as Android VpnService).
func NewContext(parent context.Context) context.Context {
	if parent == nil {
		parent = context.Background()
	}
	ctx := filemanager.WithDefault(parent, "", "", os.Getuid(), os.Getgid())
	return registryContext(ctx)
}

// Stop closes the instance, clears in-memory proxy credentials, and releases the tunnel.
func (r *Runner) Stop() error {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.stopLocked()
}

func (r *Runner) stopLocked() error {
	if r.pending != nil {
		r.discardLocked()
	}
	if r.spec != nil {
		r.spec.password = ""
		r.spec.username = ""
		r.spec.bearerToken = ""
		r.spec = nil
	}
	if r.instance == nil {
		return nil
	}
	if ob, ok := r.instance.Outbound().Outbound("proxy"); ok {
		if slot, ok := ob.(*proxySlot); ok {
			activeMeter.CompareAndSwap(&slot.meter, nil)
		}
	}
	err := r.instance.Close()
	r.instance = nil
	if r.cancel != nil {
		r.cancel()
		r.cancel = nil
	}
	r.ctx = nil
	return err
}

// Running reports whether an instance is active.
func (r *Runner) Running() bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.instance != nil
}

func normalizeTarget(targetHost string) (target string, host string) {
	targetHost = strings.TrimSpace(targetHost)
	if targetHost == "" {
		targetHost = DefaultProbeTarget
	}
	if _, _, err := net.SplitHostPort(targetHost); err != nil {
		targetHost = net.JoinHostPort(targetHost, "443")
	}
	host, _, _ = net.SplitHostPort(targetHost)
	return targetHost, host
}

func int64Ptr(v int64) *int64 { return &v }

func (r *Runner) snapshot() (context.Context, *box.Box, *proxySpec) {
	r.mu.Lock()
	defer r.mu.Unlock()
	var specCopy *proxySpec
	if r.spec != nil {
		cp := *r.spec
		specCopy = &cp
	}
	return r.ctx, r.instance, specCopy
}

// ProbeProxy performs a real TLS handshake plus HTTP HEAD request to
// targetHost strictly through the active "proxy" outbound. No local port is
// opened. When the target keeps the connection alive and time permits, a
// second HEAD is sent on the same TLS socket to measure warm HTTP RTT
// separately from cold connection establishment.
func (r *Runner) ProbeProxy(parent context.Context, targetHost string, timeout time.Duration) ProbeResult {
	if timeout <= 0 {
		timeout = 8 * time.Second
	}
	targetAddr, host := normalizeTarget(targetHost)
	runCtx, _, _ := r.snapshot()
	if runCtx == nil {
		return ProbeResult{Status: ProbeConnectFailed, Target: targetAddr, Error: "core is not running"}
	}
	// Bounded retry (max 1 extra attempt) only on transient transport failures.
	// Never retry 407 auth failures or TLS certificate validation errors.
	parent, cancel := context.WithTimeout(parent, timeout)
	defer cancel()
	const maxAttempts = 2
	var result ProbeResult
	for attempt := 0; attempt < maxAttempts; attempt++ {
		if attempt > 0 {
			if deadline, ok := parent.Deadline(); ok && time.Until(deadline) < 1800*time.Millisecond {
				break
			}
			select {
			case <-time.After(150 * time.Millisecond):
			case <-parent.Done():
				return result
			}
		}
		result = r.probeProxyOnce(parent, targetAddr, host, timeout)
		if result.OK || (result.Status != ProbeTCPError && result.Status != ProbeConnectFailed) {
			return result
		}
		if runCtx.Err() != nil {
			return result
		}
	}
	return result
}

func (r *Runner) probeProxyOnce(parent context.Context, targetAddr, host string, timeout time.Duration) ProbeResult {
	result := ProbeResult{Status: ProbeConnectFailed, Target: targetAddr}

	runCtx, instance, spec := r.snapshot()
	if instance == nil || runCtx == nil {
		result.Error = "core is not running"
		return result
	}
	if spec != nil {
		result.Port = int(spec.serverPort)
	}
	outbound, found := instance.Outbound().Outbound("proxy")
	if !found {
		result.Error = "proxy outbound not found"
		return result
	}

	ctx, cancel := context.WithTimeout(parent, timeout)
	defer cancel()

	totalStart := time.Now()
	establishStart := totalStart
	conn, err := outbound.DialContext(ctx, "tcp", M.ParseSocksaddr(targetAddr))
	if err != nil {
		result.EstablishMs = time.Since(establishStart).Milliseconds()
		result.TotalMs = time.Since(totalStart).Milliseconds()
		return classifyPhaseError(ctx, result, "establish", err)
	}
	result.EstablishMs = time.Since(establishStart).Milliseconds()
	defer conn.Close()

	if err := probeOverTunnelConn(ctx, conn, host, totalStart, &result); err != nil {
		phase := result.Phase
		if phase == "" {
			phase = "target_tls"
		}
		return classifyPhaseError(ctx, result, phase, err)
	}

	// Guard against reporting OK if the runner was stopped while probing.
	if runCtx.Err() != nil {
		result.OK = false
		result.Status = ProbeConnectFailed
		result.Error = "core stopped during probe"
		return result
	}
	return result
}

// ProbeProxyDetailed breaks down proxy connectivity into individual phases:
// DNS (via the core's local-dns transport), TCP connect (via the direct
// outbound), proxy TLS handshake, HTTP CONNECT/auth, target TLS handshake,
// first HTTP HEAD, and warm HTTP HEAD RTT.
func (r *Runner) ProbeProxyDetailed(parent context.Context, targetHost string, timeout time.Duration) ProbeResult {
	if timeout <= 0 {
		timeout = 10 * time.Second
	}
	targetAddr, host := normalizeTarget(targetHost)
	result := ProbeResult{Status: ProbeConnectFailed, Target: targetAddr}

	runCtx, instance, spec := r.snapshot()
	if instance == nil || runCtx == nil {
		result.Error = "core is not running"
		return result
	}
	if spec == nil {
		return r.ProbeProxy(parent, targetHost, timeout)
	}
	result.Port = int(spec.serverPort)
	directOut, found := instance.Outbound().Outbound("direct")
	if !found {
		return r.ProbeProxy(parent, targetHost, timeout)
	}

	ctx, cancel := context.WithTimeout(parent, timeout)
	defer cancel()

	totalStart := time.Now()

	// Phase 1: DNS resolution via local-dns (when server is a domain).
	var resolvedAddr netip.Addr
	dnsStart := time.Now()
	if parsed, err := netip.ParseAddr(spec.server); err == nil {
		resolvedAddr = parsed
		result.DNSMs = int64Ptr(0)
	} else {
		dnsRouter := service.FromContext[adapter.DNSRouter](runCtx)
		if dnsRouter == nil {
			// Fall back to the authoritative proxy probe if DNSRouter is absent.
			return r.ProbeProxy(parent, targetHost, timeout)
		}
		var qOpts adapter.DNSQueryOptions
		qOpts.Strategy = C.DomainStrategyIPv4Only
		if tm := service.FromContext[adapter.DNSTransportManager](runCtx); tm != nil {
			if localT, ok := tm.Transport("local-dns"); ok {
				qOpts.Transport = localT
			}
		}
		ips, err := dnsRouter.Lookup(ctx, spec.server, qOpts)
		result.DNSMs = int64Ptr(time.Since(dnsStart).Milliseconds())
		if err != nil || len(ips) == 0 {
			result.TotalMs = time.Since(totalStart).Milliseconds()
			if err == nil {
				err = errors.New("dns lookup returned no addresses")
			}
			return classifyPhaseError(ctx, result, "dns", err)
		}
		resolvedAddr = ips[0]
	}

	// Phase 2: TCP connect to the proxy IP:port via the direct outbound.
	tcpStart := time.Now()
	proxyDest := M.SocksaddrFrom(resolvedAddr, spec.serverPort)
	rawConn, err := directOut.DialContext(ctx, "tcp", proxyDest)
	result.TCPMs = int64Ptr(time.Since(tcpStart).Milliseconds())
	if err != nil {
		result.TotalMs = time.Since(totalStart).Milliseconds()
		return classifyPhaseError(ctx, result, "tcp", err)
	}
	defer rawConn.Close()

	if deadline, ok := ctx.Deadline(); ok {
		_ = rawConn.SetDeadline(deadline)
	}

	// Phase 3: Proxy TLS handshake (if enabled).
	var proxyConn net.Conn = rawConn
	if spec.tlsEnabled {
		tlsStart := time.Now()
		pTLS := tls.Client(rawConn, &tls.Config{
			ServerName:         spec.serverName,
			MinVersion:         tls.VersionTLS12,
			RootCAs:            probeRootCAs,
			InsecureSkipVerify: spec.insecure, // matches explicit outbound option only
		})
		if err := pTLS.HandshakeContext(ctx); err != nil {
			result.ProxyTLSMs = int64Ptr(time.Since(tlsStart).Milliseconds())
			result.TotalMs = time.Since(totalStart).Milliseconds()
			return classifyPhaseError(ctx, result, "proxy_tls", err)
		}
		result.ProxyTLSMs = int64Ptr(time.Since(tlsStart).Milliseconds())
		proxyConn = pTLS
	}

	// Phase 4: HTTP CONNECT + proxy authentication (Bearer or Basic).
	authStart := time.Now()
	var reqBuf strings.Builder
	reqBuf.WriteString("CONNECT ")
	reqBuf.WriteString(targetAddr)
	reqBuf.WriteString(" HTTP/1.1\r\nHost: ")
	reqBuf.WriteString(targetAddr)
	reqBuf.WriteString("\r\nProxy-Connection: Keep-Alive\r\n")
	switch {
	case spec.bearerToken != "":
		reqBuf.WriteString("Proxy-Authorization: Bearer ")
		reqBuf.WriteString(spec.bearerToken)
		reqBuf.WriteString("\r\n")
	case spec.username != "":
		token := base64.StdEncoding.EncodeToString([]byte(spec.username + ":" + spec.password))
		reqBuf.WriteString("Proxy-Authorization: Basic ")
		reqBuf.WriteString(token)
		reqBuf.WriteString("\r\n")
	}
	reqBuf.WriteString("\r\n")
	if _, err := proxyConn.Write([]byte(reqBuf.String())); err != nil {
		result.ProxyAuthMs = int64Ptr(time.Since(authStart).Milliseconds())
		result.TotalMs = time.Since(totalStart).Milliseconds()
		return classifyPhaseError(ctx, result, "proxy_auth", err)
	}
	proxyReader := bufio.NewReader(proxyConn)
	connectResp, err := http.ReadResponse(proxyReader, &http.Request{Method: http.MethodConnect})
	result.ProxyAuthMs = int64Ptr(time.Since(authStart).Milliseconds())
	if err != nil {
		result.TotalMs = time.Since(totalStart).Milliseconds()
		return classifyPhaseError(ctx, result, "proxy_auth", err)
	}
	_ = connectResp.Body.Close()
	if connectResp.StatusCode == http.StatusProxyAuthRequired {
		result.Status = ProbeProxyAuthRequired
		result.Phase = "proxy_auth"
		result.HTTPStatus = connectResp.StatusCode
		result.OK = false
		result.Error = "proxy authentication required"
		result.TotalMs = time.Since(totalStart).Milliseconds()
		return result
	}
	if connectResp.StatusCode != http.StatusOK {
		result.Status = ProbeConnectFailed
		result.Phase = "proxy_auth"
		result.HTTPStatus = connectResp.StatusCode
		result.OK = false
		result.Error = "unexpected proxy status " + strconv.Itoa(connectResp.StatusCode)
		result.TotalMs = time.Since(totalStart).Milliseconds()
		return result
	}

	result.EstablishMs = time.Since(totalStart).Milliseconds()

	// Preserve any bytes already buffered beyond the CONNECT response header.
	var tunnelConn net.Conn = proxyConn
	if proxyReader.Buffered() > 0 {
		tunnelConn = &bufferedConn{Conn: proxyConn, reader: proxyReader}
	}

	if err := probeOverTunnelConn(ctx, tunnelConn, host, totalStart, &result); err != nil {
		phase := result.Phase
		if phase == "" {
			phase = "target_tls"
		}
		return classifyPhaseError(ctx, result, phase, err)
	}
	if runCtx.Err() != nil {
		result.OK = false
		result.Status = ProbeConnectFailed
		result.Error = "core stopped during probe"
		return result
	}
	return result
}

type bufferedConn struct {
	net.Conn
	reader *bufio.Reader
}

func (b *bufferedConn) Read(p []byte) (int, error) {
	return b.reader.Read(p)
}

func probeOverTunnelConn(
	ctx context.Context,
	conn net.Conn,
	host string,
	totalStart time.Time,
	result *ProbeResult,
) error {
	if deadline, ok := ctx.Deadline(); ok {
		_ = conn.SetDeadline(deadline)
	}

	tlsStart := time.Now()
	result.Phase = "target_tls"
	tlsConn := tls.Client(conn, &tls.Config{
		ServerName: host,
		MinVersion: tls.VersionTLS12,
		RootCAs:    probeRootCAs,
	})
	if err := tlsConn.HandshakeContext(ctx); err != nil {
		result.TargetTLSMs = time.Since(tlsStart).Milliseconds()
		result.TotalMs = time.Since(totalStart).Milliseconds()
		return err
	}
	result.TargetTLSMs = time.Since(tlsStart).Milliseconds()

	reader := bufio.NewReader(tlsConn)

	// First HEAD request (keep-alive so we can measure a warm second RTT).
	httpStart := time.Now()
	result.Phase = "http"
	firstReq := "HEAD / HTTP/1.1\r\nHost: " + host + "\r\nUser-Agent: NexVPN-Probe/1.0\r\nConnection: keep-alive\r\n\r\n"
	if _, err := tlsConn.Write([]byte(firstReq)); err != nil {
		result.HTTPMs = time.Since(httpStart).Milliseconds()
		result.TotalMs = time.Since(totalStart).Milliseconds()
		return err
	}
	response, err := http.ReadResponse(reader, &http.Request{Method: http.MethodHead})
	result.HTTPMs = time.Since(httpStart).Milliseconds()
	if err != nil {
		result.TotalMs = time.Since(totalStart).Milliseconds()
		return err
	}
	_ = response.Body.Close()
	result.HTTPStatus = response.StatusCode
	result.TotalMs = time.Since(totalStart).Milliseconds()

	switch {
	case response.StatusCode == http.StatusProxyAuthRequired:
		result.Status = ProbeProxyAuthRequired
		result.Phase = "proxy_auth"
		result.OK = false
		result.Error = "proxy authentication required"
		return nil
	case response.StatusCode >= 200 && response.StatusCode < 400:
		result.Status = ProbeOK
		result.Phase = "ok"
		result.OK = true
		result.RTTMs = max(1, result.HTTPMs)
		result.RTTIsWarm = false
	default:
		result.Status = ProbeTrafficError
		result.Phase = "http"
		result.OK = false
		result.Error = "unexpected HTTP status " + response.Status
		return nil
	}

	// Best-effort second HEAD on the already-established TLS tunnel for true RTT.
	canKeepAlive := !response.Close && !strings.EqualFold(response.Header.Get("Connection"), "close")
	if canKeepAlive {
		deadline, hasDeadline := ctx.Deadline()
		if !hasDeadline || time.Until(deadline) >= 600*time.Millisecond {
			warmStart := time.Now()
			if !hasDeadline || time.Until(deadline) > 1500*time.Millisecond {
				_ = conn.SetDeadline(warmStart.Add(1500 * time.Millisecond))
			}
			secondReq := "HEAD / HTTP/1.1\r\nHost: " + host + "\r\nUser-Agent: NexVPN-Probe/1.0\r\nConnection: close\r\n\r\n"
			if _, err := tlsConn.Write([]byte(secondReq)); err == nil {
				if warmResp, err := http.ReadResponse(reader, &http.Request{Method: http.MethodHead}); err == nil {
					_ = warmResp.Body.Close()
					if warmResp.StatusCode >= 200 && warmResp.StatusCode < 400 {
						warm := max(1, time.Since(warmStart).Milliseconds())
						result.WarmRTTMs = &warm
						result.RTTMs = warm
						result.RTTIsWarm = true
					}
				}
			}
		}
	}
	return nil
}

func classifyPhaseError(ctx context.Context, result ProbeResult, phase string, err error) ProbeResult {
	result.OK = false
	result.Phase = phase
	result.Error = redactProbeError(err)

	lower := strings.ToLower(err.Error())
	// Auth failure always wins regardless of phase.
	if strings.Contains(lower, "authentication required") || strings.Contains(lower, "status 407") || strings.Contains(lower, "407 proxy") {
		result.Status = ProbeProxyAuthRequired
		result.Phase = "proxy_auth"
		return result
	}
	if errors.Is(err, context.DeadlineExceeded) || errors.Is(ctx.Err(), context.DeadlineExceeded) || errors.Is(err, context.Canceled) {
		result.Status = ProbeTimeout
		return result
	}
	var netErr net.Error
	if errors.As(err, &netErr) && netErr.Timeout() {
		result.Status = ProbeTimeout
		return result
	}

	var dnsErr *net.DNSError
	switch phase {
	case "dns":
		result.Status = ProbeDNSError
		return result
	case "tcp":
		result.Status = ProbeTCPError
		return result
	case "proxy_tls":
		if strings.Contains(lower, "tls") || strings.Contains(lower, "x509") || strings.Contains(lower, "certificate") || strings.Contains(lower, "handshake") {
			result.Status = ProbeTLSError
		} else {
			result.Status = ProbeTCPError
		}
		return result
	case "proxy_auth":
		result.Status = ProbeConnectFailed
		return result
	case "target_tls":
		if isCertOrTLSValidationError(lower) {
			result.Status = ProbeTLSError
		} else {
			// Proxy CONNECT succeeded, so a dropped/reset target stream means traffic failed through the tunnel.
			result.Status = ProbeTrafficError
		}
		return result
	case "http":
		result.Status = ProbeTrafficError
		return result
	}

	// "establish" or unknown phase: infer precisely from error type & message.
	switch {
	case errors.As(err, &dnsErr),
		strings.Contains(lower, "no such host"),
		strings.Contains(lower, "dns lookup"),
		strings.Contains(lower, "server misbehaving"),
		strings.Contains(lower, "name resolution"):
		result.Status = ProbeDNSError
		result.Phase = "dns"
	case strings.Contains(lower, "x509"),
		strings.Contains(lower, "certificate"),
		strings.Contains(lower, "tls"),
		strings.Contains(lower, "handshake"):
		result.Status = ProbeTLSError
		result.Phase = "proxy_tls"
	case strings.Contains(lower, "connection refused"),
		strings.Contains(lower, "connection reset"),
		strings.Contains(lower, "actively refused"),
		strings.Contains(lower, "network is unreachable"),
		strings.Contains(lower, "no route to host"),
		strings.Contains(lower, "host is unreachable"),
		strings.Contains(lower, "wsarecv"),
		strings.Contains(lower, "wsasend"),
		strings.Contains(lower, "connectex"):
		result.Status = ProbeTCPError
		result.Phase = "tcp"
	default:
		result.Status = ProbeConnectFailed
	}
	return result
}

func isCertOrTLSValidationError(lower string) bool {
	return strings.Contains(lower, "x509") ||
		strings.Contains(lower, "certificate") ||
		strings.Contains(lower, "unknown authority") ||
		strings.Contains(lower, "bad certificate")
}

func classifyError(ctx context.Context, result ProbeResult, err error) ProbeResult {
	return classifyPhaseError(ctx, result, result.Phase, err)
}

// redactProbeError keeps error text short and free of credentials.
func redactProbeError(err error) string {
	if err == nil {
		return ""
	}
	msg := err.Error()
	for _, scheme := range []string{"Basic ", "Bearer "} {
		lower := strings.ToLower(msg)
		if idx := strings.Index(lower, strings.ToLower(scheme)); idx >= 0 {
			msg = msg[:idx] + scheme + "<redacted>"
		}
	}
	if len(msg) > 300 {
		msg = msg[:300]
	}
	return msg
}
