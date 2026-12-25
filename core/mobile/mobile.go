// Package mobile is the gomobile-bind entry point for Android.
//
// The Android app uses sing-box's official experimental/libbox AAR for the
// VpnService tunnel (Libbox.newCommandServer + StartOrReloadService). This
// wrapper adds NexVPN's proxy-path probe and config validation helpers that
// reuse the same trimmed sing-box core.
package mobile

import (
	"context"
	"time"

	"nexvpn/core/internal/runner"
)

// CheckConfig validates a sing-box configuration JSON.
func CheckConfig(configJSON string) error {
	return runner.ValidateConfig(configJSON)
}

// ProbeResult is the Java-visible result of a proxy-path probe.
type ProbeResult struct {
	OK         bool
	Status     string
	RTTMs      int64
	HTTPStatus int32
	Error      string
	Target     string
}

// ProbeProxy starts a temporary core from probeConfig (which contains the
// same proxy outbound but no inbound) and probes targetHost strictly through
// the "proxy" outbound. The temporary core is stopped before returning.
func ProbeProxy(probeConfig string, targetHost string, timeoutMs int32) *ProbeResult {
	r := runner.NewRunner()
	if err := r.Start(probeConfig); err != nil {
		return &ProbeResult{OK: false, Status: runner.ProbeConnectFailed, Error: err.Error(), Target: targetHost}
	}
	defer r.Stop()
	ctx, cancel := context.WithTimeout(context.Background(), time.Duration(timeoutMs)*time.Millisecond+2*time.Second)
	defer cancel()
	res := r.ProbeProxy(ctx, targetHost, time.Duration(timeoutMs)*time.Millisecond)
	return &ProbeResult{
		OK:         res.OK,
		Status:     res.Status,
		RTTMs:      res.RTTMs,
		HTTPStatus: int32(res.HTTPStatus),
		Error:      res.Error,
		Target:     res.Target,
	}
}
