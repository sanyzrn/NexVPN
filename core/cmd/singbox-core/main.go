// Command singbox-core is the Windows standalone NexVPN core.
//
// Protocol (line based, stdin/stdout):
//  1. The first line on stdin is the sing-box JSON config (in memory only).
//  2. Each following line is a command:
//     - "probe [host] [timeoutMs]"
//     - "stop" | "quit"
//  3. stdin EOF triggers a clean teardown.
//
// Every event on stdout is one JSON object per line:
//
//	{"event":"status","state":"running"}
//	{"event":"probe", ...ProbeResult}
//	{"event":"error","code":"...","message":"..."}
package main

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/signal"
	"strings"
	"sync"
	"syscall"
	"time"

	"nexvpn/core/internal/runner"
)

type event struct {
	Event   string             `json:"event"`
	State   string             `json:"state,omitempty"`
	Code    string             `json:"code,omitempty"`
	Message string             `json:"message,omitempty"`
	Probe   *runner.ProbeResult `json:"probe,omitempty"`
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

func classifyStartError(err error) string {
	lower := strings.ToLower(err.Error())
	switch {
	case strings.Contains(lower, "access is denied"), strings.Contains(lower, "requires elevation"),
		strings.Contains(lower, "administrator"):
		return "admin_required"
	case strings.Contains(lower, "wintun"):
		return "wintun_missing"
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
	if err := runner.ValidateConfig(configJSON); err != nil {
		fail("config_invalid", err.Error())
		os.Exit(2)
	}

	r := runner.NewRunner()
	if err := r.Start(configJSON); err != nil {
		fail(classifyStartError(err), err.Error())
		os.Exit(1)
	}
	emit(event{Event: "status", State: "running"})

	// Teardown on stdin EOF or termination signals.
	stopCh := make(chan string, 4)
	go func() {
		for {
			line, err := reader.ReadString('\n')
			line = strings.TrimSpace(line)
			if line != "" {
				handleCommand(r, line)
			}
			if err != nil {
				stopCh <- "stdin_eof"
				return
			}
		}
	}()
	sigCh := make(chan os.Signal, 2)
	signal.Notify(sigCh, os.Interrupt, syscall.SIGTERM)
	go func() {
		<-sigCh
		stopCh <- "signal"
	}()

	reason := <-stopCh
	emit(event{Event: "status", State: "stopping", Message: reason})
	_ = r.Stop()
	emit(event{Event: "status", State: "stopped"})
}

func handleCommand(r *runner.Runner, line string) {
	fields := strings.Fields(line)
	if len(fields) == 0 {
		return
	}
	switch fields[0] {
	case "probe":
		target := runner.DefaultProbeTarget
		timeout := 8 * time.Second
		if len(fields) > 1 {
			target = fields[1]
		}
		if len(fields) > 2 {
			if ms, err := time.ParseDuration(fields[2] + "ms"); err == nil {
				timeout = ms
			}
		}
		ctx, cancel := context.WithTimeout(context.Background(), timeout+2*time.Second)
		result := r.ProbeProxy(ctx, target, timeout)
		cancel()
		emit(event{Event: "probe", Probe: &result})
	case "stop", "quit":
		emit(event{Event: "status", State: "stopping", Message: "command"})
		_ = r.Stop()
		emit(event{Event: "status", State: "stopped"})
		os.Exit(0)
	default:
		fail("unknown_command", "unknown command: "+fields[0])
	}
}
