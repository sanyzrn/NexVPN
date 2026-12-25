// Command singbox-core is the Windows standalone NexVPN core.
//
// Protocol (line based, stdin/stdout):
//  1. The first line on stdin is the sing-box JSON config (in memory only).
//  2. Each following line is a command:
//     - "probe [host] [timeoutMs]"
//     - "probe_diag [host] [timeoutMs]"
//     - "stop" | "quit"
//  3. stdin EOF triggers a clean teardown.
//
// Every event on stdout is one JSON object per line:
//
//	{"event":"status","state":"tun_selected","tun_address":"172.26.142.1/30"}
//	{"event":"status","state":"running","tun_address":"172.26.142.1/30"}
//	{"event":"probe", ...ProbeResult}
//	{"event":"error","code":"...","message":"..."}
package main

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"net/netip"
	"os"
	"os/signal"
	"strings"
	"sync"
	"syscall"
	"time"

	"nexvpn/core/internal/runner"
	"nexvpn/core/internal/tunaddr"
)

type event struct {
	Event      string              `json:"event"`
	State      string              `json:"state,omitempty"`
	Code       string              `json:"code,omitempty"`
	Message    string              `json:"message,omitempty"`
	TunAddress string              `json:"tun_address,omitempty"`
	Replaced   bool                `json:"replaced,omitempty"`
	Probe      *runner.ProbeResult `json:"probe,omitempty"`
}

var (
	outMu  sync.Mutex
	stdout = bufio.NewWriter(os.Stdout)
)

func emit(e event) {
	outMu.Lock()
	defer outMu.Unlock()
	data, err := json.Marshal(e)
	if err != nil {
		return
	}
	_, _ = stdout.Write(data)
	_ = stdout.WriteByte('\n')
	_ = stdout.Flush()
}

func fail(code, message string) {
	emit(event{Event: "error", Code: code, Message: message})
}

func isTunCollisionError(err error) bool {
	if err == nil {
		return false
	}
	lower := strings.ToLower(err.Error())
	return strings.Contains(lower, "object already exists") ||
		strings.Contains(lower, "already exists") ||
		strings.Contains(lower, "address already in use") ||
		strings.Contains(lower, "cannot assign requested address")
}

func classifyStartError(err error) string {
	lower := strings.ToLower(err.Error())
	switch {
	case strings.Contains(lower, "access is denied"), strings.Contains(lower, "requires elevation"),
		strings.Contains(lower, "administrator"):
		return "admin_required"
	case strings.Contains(lower, "wintun"):
		return "wintun_missing"
	case isTunCollisionError(err):
		return "tun_collision"
	default:
		return "core_start_failed"
	}
}

func readConfigLine(reader *bufio.Reader) (string, error) {
	line, err := reader.ReadString('\n')
	trimmed := strings.TrimSpace(line)
	if trimmed != "" {
		return trimmed, nil
	}
	if err != nil {
		return "", err
	}
	return "", fmt.Errorf("empty config line")
}

func startWithCollisionRetry(r *runner.Runner, configJSON string) (*tunaddr.Selection, error) {
	occupied, _ := tunaddr.CollectHostPrefixes()
	var excluded []netip.Prefix
	var lastErr error
	var lastSel *tunaddr.Selection

	const maxAttempts = 5
	for attempt := 0; attempt < maxAttempts; attempt++ {
		effective, sel, err := tunaddr.RewriteTunConfig(configJSON, occupied, excluded)
		if err != nil {
			return nil, err
		}
		lastSel = sel
		if sel != nil {
			emit(event{
				Event:      "status",
				State:      "tun_selected",
				TunAddress: sel.Selected,
				Replaced:   sel.Replaced || attempt > 0,
			})
		}
		if err := runner.ValidateConfig(effective); err != nil {
			return lastSel, fmt.Errorf("config invalid: %w", err)
		}
		if err := r.Start(effective); err != nil {
			lastErr = err
			if sel != nil && isTunCollisionError(err) {
				if p, parseErr := netip.ParsePrefix(sel.Selected); parseErr == nil {
					excluded = append(excluded, p.Masked())
					continue
				}
			}
			return lastSel, err
		}
		return lastSel, nil
	}
	return lastSel, lastErr
}

func main() {
	if !isElevated() {
		if err := relaunchElevated(); err != nil {
			fail("admin_required", "singbox-core requires Administrator rights to create the WinTUN interface: "+err.Error())
			os.Exit(2)
		}
		return
	}

	reader := bufio.NewReaderSize(os.Stdin, 1024*1024)
	configJSON, err := readConfigLine(reader)
	if err != nil {
		fail("config_missing", "no config received on stdin: "+err.Error())
		os.Exit(2)
	}

	emit(event{Event: "status", State: "starting"})
	r := runner.NewRunner()
	sel, err := startWithCollisionRetry(r, configJSON)
	if err != nil {
		code := classifyStartError(err)
		if strings.HasPrefix(err.Error(), "config invalid:") {
			code = "config_invalid"
		}
		fail(code, err.Error())
		os.Exit(1)
	}
	tunAddr := ""
	if sel != nil {
		tunAddr = sel.Selected
	}
	emit(event{Event: "status", State: "running", TunAddress: tunAddr, Replaced: sel != nil && sel.Replaced})

	// Teardown serialized on stopCh so command, stdin EOF, and signals never race.
	stopCh := make(chan string, 4)
	var stopOnce sync.Once
	requestStop := func(reason string) {
		stopOnce.Do(func() {
			stopCh <- reason
		})
	}

	go func() {
		for {
			line, err := reader.ReadString('\n')
			line = strings.TrimSpace(line)
			if line != "" {
				if shouldStop := handleCommand(r, line); shouldStop {
					requestStop("command")
					return
				}
			}
			if err != nil {
				requestStop("stdin_eof")
				return
			}
		}
	}()
	sigCh := make(chan os.Signal, 2)
	signal.Notify(sigCh, os.Interrupt, syscall.SIGTERM)
	go func() {
		<-sigCh
		requestStop("signal")
	}()

	reason := <-stopCh
	emit(event{Event: "status", State: "stopping", Message: reason})
	_ = r.Stop()
	emit(event{Event: "status", State: "stopped"})
}

func handleCommand(r *runner.Runner, line string) bool {
	fields := strings.Fields(line)
	if len(fields) == 0 {
		return false
	}
	switch fields[0] {
	case "probe", "probe_diag":
		target := runner.DefaultProbeTarget
		timeout := 8 * time.Second
		if fields[0] == "probe_diag" {
			timeout = 10 * time.Second
		}
		if len(fields) > 1 {
			target = fields[1]
		}
		if len(fields) > 2 {
			if ms, err := time.ParseDuration(fields[2] + "ms"); err == nil && ms > 0 {
				timeout = ms
			}
		}
		ctx, cancel := context.WithTimeout(context.Background(), timeout+2*time.Second)
		var result runner.ProbeResult
		if fields[0] == "probe_diag" {
			result = r.ProbeProxyDetailed(ctx, target, timeout)
		} else {
			result = r.ProbeProxy(ctx, target, timeout)
		}
		cancel()
		emit(event{Event: "probe", Probe: &result})
		return false
	case "stop", "quit":
		return true
	default:
		fail("unknown_command", "unknown command: "+fields[0])
		return false
	}
}
