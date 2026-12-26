// Command singbox-core is the Windows standalone NexVPN core.
//
// Modes:
//   - Unelevated (default): launches an elevated child via UAC ("runas")
//     connected over an ACL-protected per-session Named Pipe and relays
//     stdin/stdout in memory (zero credentials on disk or CLI args).
//   - Elevated (direct or --pipe <name>): runs the trimmed sing-box core.
//   - --precheck: validates proxy reachability & auth with NO TUN inbound and
//     NO elevation required (avoids UAC prompts and route edits on bad creds).
//
// Protocol (line based, stdin/stdout or Named Pipe):
//  1. First line: sing-box JSON config (in memory only).
//  2. Following lines: "probe [host] [timeoutMs]", "probe_diag [host] [timeoutMs]",
//     "stage_reload <json>", "commit_reload <id>", "abort_reload <id>", "stop" | "quit".
//  3. EOF triggers clean teardown and DNS cache flush.
package main

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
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
	Down       int64                     `json:"down,omitempty"`
	Up         int64                     `json:"up,omitempty"`
	Event      string                    `json:"event"`
	State      string                    `json:"state,omitempty"`
	Code       string                    `json:"code,omitempty"`
	Message    string                    `json:"message,omitempty"`
	TunAddress string                    `json:"tun_address,omitempty"`
	Replaced   bool                      `json:"replaced,omitempty"`
	Probe      *runner.ProbeResult       `json:"probe,omitempty"`
	Latency    *runner.HostLatencyResult `json:"result,omitempty"`
}

var (
	outMu   sync.Mutex
	outSink io.Writer = os.Stdout
)

func emit(e event) {
	outMu.Lock()
	defer outMu.Unlock()
	data, err := json.Marshal(e)
	if err != nil {
		return
	}
	data = append(data, '\n')
	_, _ = outSink.Write(data)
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
	case isTunCollisionError(err), strings.Contains(lower, "no collision-free"):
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
	// Pre-resolve proxy hostnames to IPv4 (keeping TLS server_name strict) so
	// outbound dials never stall on cold DoH lookups.
	resolveCtx, resolveCancel := context.WithTimeout(context.Background(), 5*time.Second)
	bootstrapped, _ := runner.ResolveProxyHosts(resolveCtx, configJSON, 4*time.Second)
	resolveCancel()

	var excluded []netip.Prefix
	var lastErr error
	var lastSel *tunaddr.Selection

	const maxAttempts = 5
	for attempt := 0; attempt < maxAttempts; attempt++ {
		occupied, inventoryErr := tunaddr.CollectHostPrefixes()
		if inventoryErr != nil {
			return nil, inventoryErr
		}
		effective, sel, err := tunaddr.RewriteTunConfig(bootstrapped, occupied, excluded)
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

func runPrecheck(in io.Reader) int {
	reader := bufio.NewReaderSize(in, 1024*1024)
	configJSON, err := readConfigLine(reader)
	if err != nil {
		fail("config_missing", "no config received on stdin: "+err.Error())
		return 2
	}
	resolveCtx, resolveCancel := context.WithTimeout(context.Background(), 5*time.Second)
	bootstrapped, _ := runner.ResolveProxyHosts(resolveCtx, configJSON, 4*time.Second)
	resolveCancel()
	if err := runner.ValidateConfig(bootstrapped); err != nil {
		fail("config_invalid", err.Error())
		return 2
	}
	r := runner.NewRunner()
	if err := r.Start(bootstrapped); err != nil {
		fail(classifyStartError(err), err.Error())
		return 1
	}
	defer r.Stop()
	ctx, cancel := context.WithTimeout(context.Background(), 14*time.Second)
	defer cancel()
	res := r.ProbeProxy(ctx, runner.DefaultProbeTarget, 8*time.Second)
	emit(event{Event: "probe", Probe: &res})
	if !res.OK {
		return 1
	}
	return 0
}

func runProbeBatch(in io.Reader) int {
	reader := bufio.NewReaderSize(in, 256*1024)
	line, err := readConfigLine(reader)
	if err != nil {
		fail("config_missing", "no probe batch request received: "+err.Error())
		return 2
	}
	var req runner.HostLatencyRequest
	if err := json.Unmarshal([]byte(line), &req); err != nil {
		fail("config_invalid", "invalid probe batch request: "+err.Error())
		return 2
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	// Closing stdin cancels in-flight probes immediately.
	go func() {
		buf := make([]byte, 256)
		for {
			_, rErr := reader.Read(buf)
			if rErr != nil {
				cancel()
				return
			}
		}
	}()

	runner.ProbeHostsBatch(ctx, req, func(res runner.HostLatencyResult) {
		rCopy := res
		emit(event{Event: "host_latency", Latency: &rCopy})
	})
	emit(event{Event: "done"})
	return 0
}

func parseArgs() (mode string, pipeName string) {
	args := os.Args[1:]
	for i := 0; i < len(args); i++ {
		switch args[i] {
		case "--precheck":
			mode = "precheck"
		case "--probe-batch":
			mode = "probe-batch"
		case "--service":
			mode = "service"
		case "--install-service":
			mode = "install-service"
		case "--uninstall-service":
			mode = "uninstall-service"
		case "--pipe":
			if i+1 < len(args) {
				pipeName = args[i+1]
				i++
			}
		}
	}
	return mode, pipeName
}

func main() {
	mode, pipeName := parseArgs()
	switch mode {
	case "precheck":
		os.Exit(runPrecheck(os.Stdin))
	case "probe-batch":
		os.Exit(runProbeBatch(os.Stdin))
	case "service":
		if err := runServiceMain(); err != nil {
			os.Exit(1)
		}
		return
	case "install-service":
		if err := installWindowsService(); err != nil {
			fmt.Fprintln(os.Stderr, err.Error())
			os.Exit(1)
		}
		return
	case "uninstall-service":
		if err := uninstallWindowsService(); err != nil {
			fmt.Fprintln(os.Stderr, err.Error())
			os.Exit(1)
		}
		return
	}

	var in io.Reader = os.Stdin
	if pipeName != "" {
		pipe, err := openPipeClient(pipeName)
		if err != nil {
			os.Exit(2)
		}
		defer pipe.Close()
		in = pipe
		outMu.Lock()
		outSink = pipe
		outMu.Unlock()
	}

	if !isElevated() {
		if pipeName != "" {
			fail("admin_required", "elevated pipe child does not have Administrator rights")
			os.Exit(2)
		}
		// Prefer the installed privileged service (zero UAC prompts per connect);
		// fall back seamlessly to the on-demand UAC relay for portable runs.
		if handled, code := relayViaInstalledService(); handled {
			os.Exit(code)
		}
		os.Exit(launchElevatedRelay())
	}

	reader := bufio.NewReaderSize(in, 1024*1024)
	configJSON, err := readConfigLine(reader)
	if err != nil {
		fail("config_missing", "no config received: "+err.Error())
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
	// Evict any pre-tunnel poisoned/sinkhole DNS entries (e.g. 10.10.34.36).
	flushDNSCache()

	// Teardown serialized on stopCh so command, EOF, and signals never race.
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
	flushDNSCache()
	emit(event{Event: "status", State: "stopped"})
}

func handleCommand(r *runner.Runner, line string) bool {
	return handleCommandWithPolicy(r, line, false)
}

func handleCommandWithPolicy(r *runner.Runner, line string, enforceServicePolicy bool) bool {
	fields := strings.Fields(line)
	if len(fields) == 0 {
		return false
	}
	switch fields[0] {
	case "traffic":
		down, up := runner.Traffic()
		emit(event{Event: "traffic", Down: down, Up: up})
		return false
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
		ctx, cancel := context.WithTimeout(context.Background(), timeout+6*time.Second)
		var result runner.ProbeResult
		if fields[0] == "probe_diag" {
			result = r.ProbeProxyDetailed(ctx, target, timeout)
		} else {
			result = r.ProbeProxy(ctx, target, timeout)
		}
		cancel()
		emit(event{Event: "probe", Probe: &result})
		return false
	case "commit_reload", "abort_reload":
		if len(fields) != 2 {
			emit(event{Event: "reload_error", Code: "config_invalid"})
			return false
		}
		result := r.FinishReload(fields[1], fields[0] == "commit_reload")
		emit(event{Event: "reload_ok", State: "running", Probe: &result})
		return false
	case "stage_reload":
		idx := strings.IndexByte(line, ' ')
		if idx < 0 {
			emit(event{Event: "reload_error", Code: "config_missing", Message: "missing config payload"})
			return false
		}
		newConfig := strings.TrimSpace(line[idx+1:])
		if newConfig == "" {
			emit(event{Event: "reload_error", Code: "config_missing", Message: "empty config payload"})
			return false
		}
		if enforceServicePolicy {
			if err := runner.ValidateServiceConfig(newConfig); err != nil {
				emit(event{Event: "reload_error", Code: "config_invalid", Message: err.Error()})
				return false
			}
		} else if err := runner.ValidateConfig(newConfig); err != nil {
			emit(event{Event: "reload_error", Code: "config_invalid", Message: err.Error()})
			return false
		}
		result := r.PrepareReload(newConfig)
		emit(event{Event: "reload_ok", State: "running", Probe: &result})
		return false
	case "stop", "quit":
		return true
	default:
		fail("unknown_command", "unknown command: "+fields[0])
		return false
	}
}
