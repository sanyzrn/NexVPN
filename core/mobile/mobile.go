// Package mobile is the gomobile-bind entry point for Android.
//
// It hosts NexVPN's in-memory sing-box VpnService tunnel (zero configuration
// snapshots written to disk) plus proxy-path probe and config validation
// helpers reusing the same trimmed sing-box core.
package mobile

import (
	"context"
	"encoding/json"
	"time"

	"nexvpn/core/internal/runner"
)

// CheckConfig validates a sing-box configuration JSON.
func CheckConfig(configJSON string) error {
	return runner.ValidateConfig(configJSON)
}

// ProbeResult is the Java-visible result of a proxy-path probe.
type ProbeResult struct {
	OK          bool
	Status      string
	RTTMs       int64
	TotalMs     int64
	EstablishMs int64
	TargetTLSMs int64
	HTTPMs      int64
	RTTIsWarm   bool
	HTTPStatus  int32
	Error       string
	Target      string
}

func marshalResult(res runner.ProbeResult) string {
	encoded, err := json.Marshal(res)
	if err != nil {
		return `{"ok":false,"status":"connect_failed","error":"marshal failed"}`
	}
	return string(encoded)
}

// ProbeHostsJSON runs bounded-concurrency direct HTTPS CONNECT latency probes
// without starting a VPN tunnel or modifying routes. Input JSON matches
// runner.HostLatencyRequest; output is a JSON array of runner.HostLatencyResult.
func ProbeHostsJSON(reqJSON string) string {
	var req runner.HostLatencyRequest
	if err := json.Unmarshal([]byte(reqJSON), &req); err != nil {
		return "[]"
	}
	timeout := time.Duration(req.TimeoutMs) * time.Millisecond
	if timeout <= 0 {
		timeout = 3500 * time.Millisecond
	}
	ctx, cancel := context.WithTimeout(context.Background(), timeout*4+5*time.Second)
	defer cancel()
	results := runner.ProbeHostsBatch(ctx, req, nil)
	encoded, err := json.Marshal(results)
	if err != nil {
		return "[]"
	}
	return string(encoded)
}

// ProbeProxyJSON is ProbeProxy returned as JSON with snake_case keys that
// match the Dart ProbeResult.fromJson contract.
func ProbeProxyJSON(probeConfig string, targetHost string, timeoutMs int32) string {
	return runProbeJSON(probeConfig, targetHost, timeoutMs, false)
}

// ProbeProxyDetailedJSON performs a phase-by-phase diagnostic probe and
// returns JSON matching the Dart ProbeResult.fromJson contract.
func ProbeProxyDetailedJSON(probeConfig string, targetHost string, timeoutMs int32) string {
	return runProbeJSON(probeConfig, targetHost, timeoutMs, true)
}

func runProbeJSON(probeConfig string, targetHost string, timeoutMs int32, detailed bool) string {
	resolveCtx, resolveCancel := context.WithTimeout(context.Background(), 5*time.Second)
	bootstrapped, _ := runner.ResolveProxyHosts(resolveCtx, probeConfig, 4*time.Second)
	resolveCancel()
	r := runner.NewRunner()
	if err := r.Start(bootstrapped); err != nil {
		return marshalResult(runner.ProbeResult{
			OK:     false,
			Status: runner.ProbeConnectFailed,
			Error:  err.Error(),
			Target: targetHost,
		})
	}
	defer r.Stop()
	timeout := time.Duration(timeoutMs) * time.Millisecond
	if timeout <= 0 {
		timeout = 8 * time.Second
	}
	ctx, cancel := context.WithTimeout(context.Background(), timeout+2*time.Second)
	defer cancel()
	var res runner.ProbeResult
	if detailed {
		res = r.ProbeProxyDetailed(ctx, targetHost, timeout)
	} else {
		res = r.ProbeProxy(ctx, targetHost, timeout)
	}
	return marshalResult(res)
}

// ProbeProxy starts a temporary core from probeConfig (which contains the
// same proxy outbound but no inbound) and probes targetHost strictly through
// the "proxy" outbound. The temporary core is stopped before returning.
func ProbeProxy(probeConfig string, targetHost string, timeoutMs int32) *ProbeResult {
	resolveCtx, resolveCancel := context.WithTimeout(context.Background(), 5*time.Second)
	bootstrapped, _ := runner.ResolveProxyHosts(resolveCtx, probeConfig, 4*time.Second)
	resolveCancel()
	r := runner.NewRunner()
	if err := r.Start(bootstrapped); err != nil {
		return &ProbeResult{OK: false, Status: runner.ProbeConnectFailed, Error: err.Error(), Target: targetHost}
	}
	defer r.Stop()
	timeout := time.Duration(timeoutMs) * time.Millisecond
	if timeout <= 0 {
		timeout = 8 * time.Second
	}
	ctx, cancel := context.WithTimeout(context.Background(), timeout+2*time.Second)
	defer cancel()
	res := r.ProbeProxy(ctx, targetHost, timeout)
	return &ProbeResult{
		OK:          res.OK,
		Status:      res.Status,
		RTTMs:       res.RTTMs,
		TotalMs:     res.TotalMs,
		EstablishMs: res.EstablishMs,
		TargetTLSMs: res.TargetTLSMs,
		HTTPMs:      res.HTTPMs,
		RTTIsWarm:   res.RTTIsWarm,
		HTTPStatus:  int32(res.HTTPStatus),
		Error:       res.Error,
		Target:      res.Target,
	}
}

func DownloadBytes() int64 {
	down, _ := runner.Traffic()
	return down
}

func UploadBytes() int64 {
	_, up := runner.Traffic()
	return up
}
