// Package runner wraps the trimmed SagerNet/sing-box core for NexVPN.
//
// It provides config validation, box lifecycle control, and a real
// proxy-path probe (ProbeProxy) that dials a target strictly through the
// configured "proxy" outbound.
package runner

import (
	"bufio"
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"fmt"
	"net"
	"net/http"
	"os"
	"strings"
	"sync"
	"time"

	box "github.com/sagernet/sing-box"
	"github.com/sagernet/sing-box/option"
	singjson "github.com/sagernet/sing/common/json"
	M "github.com/sagernet/sing/common/metadata"
	"github.com/sagernet/sing/service/filemanager"
)

// Probe status values returned to the application layer.
const (
	ProbeOK                  = "ok"
	ProbeProxyAuthRequired   = "proxy_auth_required"
	ProbeTLSError            = "tls_error"
	ProbeTimeout             = "timeout"
	ProbeConnectFailed       = "connect_failed"
	DefaultProbeTarget       = "cp.cloudflare.com:443"
	DefaultProbeTargetNoPort = "cp.cloudflare.com"
)

// ProbeResult is the structured result of a proxy-path connectivity probe.
type ProbeResult struct {
	Status     string `json:"status"`
	OK         bool   `json:"ok"`
	Target     string `json:"target"`
	RTTMs      int64  `json:"rtt_ms,omitempty"`
	HTTPStatus int    `json:"http_status,omitempty"`
	Error      string `json:"error,omitempty"`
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
}

// NewRunner creates an idle runner.
func NewRunner() *Runner {
	return &Runner{}
}

// Start validates and starts the sing-box instance for the given config.
func (r *Runner) Start(configJSON string) error {
	r.mu.Lock()
	defer r.mu.Unlock()

	if r.instance != nil {
		r.stopLocked()
	}

	ctx := baseContext()
	options, err := parseConfig(ctx, configJSON)
	if err != nil {
		return fmt.Errorf("decode config: %w", err)
	}
	ctx, cancel := context.WithCancel(ctx)
	instance, err := box.New(box.Options{Context: ctx, Options: options})
	if err != nil {
		cancel()
		return fmt.Errorf("create core: %w", err)
	}
	if err := instance.Start(); err != nil {
		cancel()
		return fmt.Errorf("start core: %w", err)
	}
	r.ctx = ctx
	r.cancel = cancel
	r.instance = instance
	return nil
}

// Stop closes the instance and releases the tunnel.
func (r *Runner) Stop() error {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.stopLocked()
}

func (r *Runner) stopLocked() error {
	if r.instance == nil {
		return nil
	}
	err := r.instance.Close()
	r.instance = nil
	if r.cancel != nil {
		r.cancel()
		r.cancel = nil
	}
	return err
}

// Running reports whether an instance is active.
func (r *Runner) Running() bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.instance != nil
}

// ProbeProxy performs a real TLS handshake plus HTTP HEAD request to
// targetHost strictly through the active "proxy" outbound. No local port is
// opened. targetHost may be "host" (port 443 is assumed) or "host:port".
func (r *Runner) ProbeProxy(parent context.Context, targetHost string, timeout time.Duration) ProbeResult {
	if timeout <= 0 {
		timeout = 8 * time.Second
	}
	targetHost = strings.TrimSpace(targetHost)
	if targetHost == "" {
		targetHost = DefaultProbeTarget
	}
	if _, _, err := net.SplitHostPort(targetHost); err != nil {
		targetHost = net.JoinHostPort(targetHost, "443")
	}
	host, _, _ := net.SplitHostPort(targetHost)
	result := ProbeResult{Status: ProbeConnectFailed, Target: targetHost}

	r.mu.Lock()
	instance := r.instance
	r.mu.Unlock()
	if instance == nil {
		result.Error = "core is not running"
		return result
	}
	outbound, found := instance.Outbound().Outbound("proxy")
	if !found {
		result.Error = "proxy outbound not found"
		return result
	}

	ctx, cancel := context.WithTimeout(parent, timeout)
	defer cancel()

	start := time.Now()
	conn, err := outbound.DialContext(ctx, "tcp", M.ParseSocksaddr(targetHost))
	if err != nil {
		return classifyError(ctx, result, err)
	}
	defer conn.Close()

	if deadline, ok := ctx.Deadline(); ok {
		_ = conn.SetDeadline(deadline)
	}

	tlsConn := tls.Client(conn, &tls.Config{
		ServerName: host,
		MinVersion: tls.VersionTLS12,
		RootCAs:    probeRootCAs,
	})
	if err := tlsConn.HandshakeContext(ctx); err != nil {
		return classifyError(ctx, result, err)
	}

	request := "HEAD / HTTP/1.1\r\nHost: " + host + "\r\nUser-Agent: NexVPN-Probe/1.0\r\nConnection: close\r\n\r\n"
	if _, err := tlsConn.Write([]byte(request)); err != nil {
		return classifyError(ctx, result, err)
	}
	reader := bufio.NewReader(tlsConn)
	response, err := http.ReadResponse(reader, &http.Request{Method: http.MethodHead})
	if err != nil {
		return classifyError(ctx, result, err)
	}
	_ = response.Body.Close()
	result.HTTPStatus = response.StatusCode
	result.RTTMs = time.Since(start).Milliseconds()
	switch {
	case response.StatusCode == http.StatusProxyAuthRequired:
		result.Status = ProbeProxyAuthRequired
		result.OK = false
		result.Error = "proxy authentication required"
	case response.StatusCode >= 200 && response.StatusCode < 400:
		result.Status = ProbeOK
		result.OK = true
	default:
		result.Status = ProbeConnectFailed
		result.OK = false
		result.Error = "unexpected HTTP status " + response.Status
	}
	return result
}

func classifyError(ctx context.Context, result ProbeResult, err error) ProbeResult {
	result.OK = false
	result.Error = redactProbeError(err)
	if errors.Is(err, context.DeadlineExceeded) || errors.Is(ctx.Err(), context.DeadlineExceeded) {
		result.Status = ProbeTimeout
		return result
	}
	if errors.Is(err, context.Canceled) {
		result.Status = ProbeTimeout
		return result
	}
	var netErr net.Error
	if errors.As(err, &netErr) && netErr.Timeout() {
		result.Status = ProbeTimeout
		return result
	}
	lower := strings.ToLower(err.Error())
	switch {
	case strings.Contains(lower, "authentication required"), strings.Contains(lower, "407"):
		result.Status = ProbeProxyAuthRequired
	case strings.Contains(lower, "tls"), strings.Contains(lower, "x509"), strings.Contains(lower, "certificate"):
		result.Status = ProbeTLSError
	default:
		result.Status = ProbeConnectFailed
	}
	return result
}

// redactProbeError keeps error text short and free of credentials.
func redactProbeError(err error) string {
	if err == nil {
		return ""
	}
	msg := err.Error()
	if idx := strings.Index(msg, "Basic "); idx >= 0 {
		msg = msg[:idx] + "Basic <redacted>"
	}
	if len(msg) > 300 {
		msg = msg[:300]
	}
	return msg
}
