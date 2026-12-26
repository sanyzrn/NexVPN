//go:build windows

package main

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/svc"
	"golang.org/x/sys/windows/svc/mgr"

	"nexvpn/core/internal/runner"
)

const (
	nexvpnServiceName = "NexVPNService"
	nexvpnServicePipe = `\\.\pipe\nexvpn-service-v1`
	appVersionString  = "0.2.3"
)

var (
	procWTSGetActiveConsoleSessionId = modKernel32.NewProc("WTSGetActiveConsoleSessionId")
	procProcessIdToSessionId         = modKernel32.NewProc("ProcessIdToSessionId")
	procQueryFullProcessImageNameW   = modKernel32.NewProc("QueryFullProcessImageNameW")
)

type nexvpnService struct{}

func isServiceInstalledAndRunning() bool {
	h, err := tryOpenServicePipe(200 * time.Millisecond)
	if err != nil {
		return false
	}
	_ = windows.CloseHandle(h)
	return true
}

// relayViaInstalledService connects to NexVPNService over the protected Named
// Pipe when installed, avoiding UAC prompts during normal Connect actions.
// Returns (handled=false, exitCode=0) when the service is absent or rejects
// this client binary so callers fall back cleanly to the on-demand UAC relay.
func relayViaInstalledService() (handled bool, exitCode int) {
	pipeHandle, err := tryOpenServicePipe(500 * time.Millisecond)
	if err != nil {
		return false, 0
	}
	defer windows.CloseHandle(pipeHandle)

	// Quick liveness + version check before forwarding any config JSON.
	if err := writeOverlapped(pipeHandle, []byte("ping\n")); err != nil {
		return false, 0
	}
	pongLine, err := readLineWithTimeout(pipeHandle, 1500*time.Millisecond)
	if err != nil || !strings.Contains(pongLine, `"pong"`) || !strings.Contains(pongLine, "verified-reload-v3") {
		return false, 0
	}

	done := make(chan struct{}, 2)
	var once sync.Once
	closePipe := func() {
		once.Do(func() {
			_ = windows.CancelIoEx(pipeHandle, nil)
		})
	}

	go func() {
		buf := make([]byte, 32*1024)
		for {
			n, rErr := os.Stdin.Read(buf)
			if n > 0 {
				if err := writeOverlapped(pipeHandle, buf[:n]); err != nil {
					break
				}
			}
			if rErr != nil {
				break
			}
		}
		closePipe()
		done <- struct{}{}
	}()

	go func() {
		buf := make([]byte, 32*1024)
		for {
			n, rErr := readOverlapped(pipeHandle, buf)
			if n > 0 {
				outMu.Lock()
				_, _ = os.Stdout.Write(buf[:n])
				outMu.Unlock()
			}
			if rErr != nil {
				break
			}
		}
		done <- struct{}{}
	}()

	<-done
	return true, 0
}

func tryOpenServicePipe(wait time.Duration) (windows.Handle, error) {
	pName, err := windows.UTF16PtrFromString(nexvpnServicePipe)
	if err != nil {
		return 0, err
	}
	deadline := time.Now().Add(wait)
	for {
		h, err := windows.CreateFile(
			pName,
			windows.GENERIC_READ|windows.GENERIC_WRITE,
			0,
			nil,
			windows.OPEN_EXISTING,
			windows.FILE_FLAG_OVERLAPPED,
			0,
		)
		if err == nil {
			return h, nil
		}
		if errors.Is(err, windows.ERROR_PIPE_BUSY) && time.Now().Before(deadline) {
			time.Sleep(40 * time.Millisecond)
			continue
		}
		return 0, err
	}
}

func readLineWithTimeout(h windows.Handle, timeout time.Duration) (string, error) {
	ev, err := windows.CreateEvent(nil, 1, 0, nil)
	if err != nil {
		return "", err
	}
	defer windows.CloseHandle(ev)
	buf := make([]byte, 4096)
	var ov windows.Overlapped
	ov.HEvent = ev
	var read uint32
	err = windows.ReadFile(h, buf, &read, &ov)
	if errors.Is(err, windows.ERROR_IO_PENDING) {
		waitRes, waitErr := windows.WaitForSingleObject(ev, uint32(timeout.Milliseconds()))
		if waitErr != nil || waitRes != windows.WAIT_OBJECT_0 {
			_ = windows.CancelIoEx(h, &ov)
			return "", errors.New("pipe read timeout")
		}
		if err = windows.GetOverlappedResult(h, &ov, &read, false); err != nil {
			return "", err
		}
	} else if err != nil {
		return "", err
	}
	return strings.TrimSpace(string(buf[:read])), nil
}

func makeServicePipeSA() (*windows.SecurityAttributes, error) {
	// Only SYSTEM, Built-in Administrators, and Interactive desktop user.
	const sddl = "D:P(A;;GA;;;SY)(A;;GA;;;BA)(A;;GRGW;;;IU)"
	sd, err := windows.SecurityDescriptorFromString(sddl)
	if err != nil {
		return nil, err
	}
	return &windows.SecurityAttributes{
		Length:             uint32(unsafe.Sizeof(windows.SecurityAttributes{})),
		SecurityDescriptor: sd,
		InheritHandle:      0,
	}, nil
}

func verifyServiceClient(pipeHandle windows.Handle, allowedDirs []string) error {
	var clientPID uint32
	r, _, callErr := procGetNamedPipeCliPID.Call(uintptr(pipeHandle), uintptr(unsafe.Pointer(&clientPID)))
	if r == 0 || clientPID == 0 {
		return fmt.Errorf("cannot read client pid: %v", callErr)
	}
	procH, err := windows.OpenProcess(windows.PROCESS_QUERY_LIMITED_INFORMATION, false, clientPID)
	if err != nil {
		return fmt.Errorf("cannot open client process: %w", err)
	}
	defer windows.CloseHandle(procH)

	// Verify client is in the active interactive console session.
	var clientSession uint32
	rs, _, _ := procProcessIdToSessionId.Call(uintptr(clientPID), uintptr(unsafe.Pointer(&clientSession)))
	activeConsole, _, _ := procWTSGetActiveConsoleSessionId.Call()
	if rs != 0 && activeConsole != 0xFFFFFFFF && clientSession != uint32(activeConsole) {
		return errors.New("client is not in active console session")
	}

	// Verify exact executable path matches installed nexvpn.exe or singbox-core.exe.
	pathBuf := make([]uint16, 1024)
	size := uint32(len(pathBuf))
	rp, _, callErr := procQueryFullProcessImageNameW.Call(
		uintptr(procH),
		0,
		uintptr(unsafe.Pointer(&pathBuf[0])),
		uintptr(unsafe.Pointer(&size)),
	)
	if rp == 0 || size == 0 {
		return fmt.Errorf("cannot query client image path: %v", callErr)
	}
	clientPath, err := filepath.Abs(syscall.UTF16ToString(pathBuf[:size]))
	if err != nil {
		return err
	}
	clientLower := strings.ToLower(clientPath)
	for _, allowed := range allowedDirs {
		if clientLower == strings.ToLower(allowed) {
			return nil
		}
	}
	return errors.New("client executable is not authorized")
}

func allowedClientPaths() []string {
	exe, err := os.Executable()
	if err != nil {
		return nil
	}
	dir := filepath.Dir(exe)
	absCore, _ := filepath.Abs(exe)
	absApp, _ := filepath.Abs(filepath.Join(dir, "nexvpn.exe"))
	return []string{absCore, absApp}
}

func runServiceMain() error {
	return svc.Run(nexvpnServiceName, &nexvpnService{})
}

func (s *nexvpnService) Execute(_ []string, r <-chan svc.ChangeRequest, status chan<- svc.Status) (bool, uint32) {
	const accepted = svc.AcceptStop | svc.AcceptShutdown
	status <- svc.Status{State: svc.StartPending}

	sa, err := makeServicePipeSA()
	if err != nil {
		return false, 1
	}
	pName, err := windows.UTF16PtrFromString(nexvpnServicePipe)
	if err != nil {
		return false, 1
	}
	allowed := allowedClientPaths()

	stopAll := make(chan struct{})
	var stopOnce sync.Once
	triggerStop := func() {
		stopOnce.Do(func() { close(stopAll) })
	}

	var activeMu sync.Mutex
	var activeRunner *runner.Runner
	setActive := func(rn *runner.Runner) {
		activeMu.Lock()
		activeRunner = rn
		activeMu.Unlock()
	}
	stopActive := func() {
		activeMu.Lock()
		rn := activeRunner
		activeRunner = nil
		activeMu.Unlock()
		if rn != nil {
			_ = rn.Stop()
			flushDNSCache()
		}
	}

	// Single-instance pipe server loop: at most one active tunnel session.
	go func() {
		var busyMu sync.Mutex
		inSession := false
		for {
			select {
			case <-stopAll:
				return
			default:
			}
			pipeH, err := windows.CreateNamedPipe(
				pName,
				windows.PIPE_ACCESS_DUPLEX|windows.FILE_FLAG_OVERLAPPED,
				windows.PIPE_TYPE_BYTE|windows.PIPE_READMODE_BYTE|windows.PIPE_WAIT|pipeRejectRemoteClients,
				1,
				65536,
				65536,
				0,
				sa,
			)
			if err != nil {
				select {
				case <-stopAll:
					return
				case <-time.After(200 * time.Millisecond):
					continue
				}
			}
			ev, err := windows.CreateEvent(nil, 1, 0, nil)
			if err != nil {
				_ = windows.CloseHandle(pipeH)
				continue
			}
			var ov windows.Overlapped
			ov.HEvent = ev
			connErr := windows.ConnectNamedPipe(pipeH, &ov)
			already := errors.Is(connErr, windows.ERROR_PIPE_CONNECTED)
			if connErr != nil && !already && !errors.Is(connErr, windows.ERROR_IO_PENDING) {
				_ = windows.CloseHandle(ev)
				_ = windows.CloseHandle(pipeH)
				continue
			}
			connected := already
			for !connected {
				select {
				case <-stopAll:
					_ = windows.CancelIoEx(pipeH, &ov)
					_ = windows.CloseHandle(ev)
					_ = windows.CloseHandle(pipeH)
					return
				default:
				}
				wr, wErr := windows.WaitForSingleObject(ev, 250)
				if wErr == nil && wr == windows.WAIT_OBJECT_0 {
					var tr uint32
					if windows.GetOverlappedResult(pipeH, &ov, &tr, false) == nil {
						connected = true
					}
					break
				}
				if wr != uint32(windows.WAIT_TIMEOUT) {
					break
				}
			}
			_ = windows.CloseHandle(ev)
			if !connected {
				_ = windows.CloseHandle(pipeH)
				continue
			}

			if err := verifyServiceClient(pipeH, allowed); err != nil {
				_ = windows.DisconnectNamedPipe(pipeH)
				_ = windows.CloseHandle(pipeH)
				continue
			}

			busyMu.Lock()
			if inSession {
				busyMu.Unlock()
				_ = writeOverlapped(pipeH, []byte(`{"event":"error","code":"core_start_failed","message":"service is busy"}`+"\n"))
				_ = windows.DisconnectNamedPipe(pipeH)
				_ = windows.CloseHandle(pipeH)
				continue
			}
			inSession = true
			busyMu.Unlock()

			serveServiceSession(pipeH, stopAll, setActive, stopActive)

			busyMu.Lock()
			inSession = false
			busyMu.Unlock()
			_ = windows.DisconnectNamedPipe(pipeH)
			_ = windows.CloseHandle(pipeH)
		}
	}()

	status <- svc.Status{State: svc.Running, Accepts: accepted}

	for req := range r {
		switch req.Cmd {
		case svc.Interrogate:
			status <- req.CurrentStatus
		case svc.Stop, svc.Shutdown:
			status <- svc.Status{State: svc.StopPending}
			triggerStop()
			stopActive()
			return false, 0
		}
	}
	triggerStop()
	stopActive()
	return false, 0
}

type overlappedRW struct {
	h windows.Handle
}

func (o *overlappedRW) Read(p []byte) (int, error) {
	return readOverlapped(o.h, p)
}

func (o *overlappedRW) Write(p []byte) (int, error) {
	err := writeOverlapped(o.h, p)
	return len(p), err
}

func serveServiceSession(
	pipeH windows.Handle,
	stopAll <-chan struct{},
	setActive func(*runner.Runner),
	stopActive func(),
) {
	rw := &overlappedRW{h: pipeH}
	reader := bufio.NewReaderSize(rw, runner.MaxServiceConfigBytes+4096)
	var writeMu sync.Mutex
	sendEvent := func(e event) {
		data, err := json.Marshal(e)
		if err != nil {
			return
		}
		data = append(data, '\n')
		writeMu.Lock()
		_, _ = rw.Write(data)
		writeMu.Unlock()
	}

	// First line may be "ping" (liveness check) followed by config JSON, or directly config JSON.
	var configJSON string
	for {
		line, err := reader.ReadString('\n')
		trimmed := strings.TrimSpace(line)
		if trimmed == "ping" {
			sendEvent(event{Event: "pong", Message: appVersionString + " verified-reload-v3"})
			continue
		}
		if trimmed != "" {
			configJSON = trimmed
			break
		}
		if err != nil {
			return
		}
	}

	if err := runner.ValidateServiceConfig(configJSON); err != nil {
		sendEvent(event{Event: "error", Code: "config_invalid", Message: err.Error()})
		return
	}

	// Temporarily route emit() from startWithCollisionRetry/handleCommand to this pipe.
	outMu.Lock()
	prevSink := outSink
	outSink = &syncWriter{mu: &writeMu, w: rw}
	outMu.Unlock()
	defer func() {
		outMu.Lock()
		outSink = prevSink
		outMu.Unlock()
	}()

	emit(event{Event: "status", State: "starting"})
	rn := runner.NewRunner()
	sel, err := startWithCollisionRetry(rn, configJSON)
	if err != nil {
		code := classifyStartError(err)
		if strings.HasPrefix(err.Error(), "config invalid:") {
			code = "config_invalid"
		}
		fail(code, err.Error())
		return
	}
	setActive(rn)
	tunAddr := ""
	if sel != nil {
		tunAddr = sel.Selected
	}
	emit(event{Event: "status", State: "running", TunAddress: tunAddr, Replaced: sel != nil && sel.Replaced})
	flushDNSCache()

	stopCh := make(chan string, 4)
	var once sync.Once
	requestStop := func(reason string) {
		once.Do(func() { stopCh <- reason })
	}

	go func() {
		for {
			line, err := reader.ReadString('\n')
			trimmed := strings.TrimSpace(line)
			if trimmed != "" {
				if trimmed == "ping" {
					emit(event{Event: "pong", Message: appVersionString + " verified-reload-v3"})
				} else if shouldStop := handleCommandWithPolicy(rn, trimmed, true); shouldStop {
					requestStop("command")
					return
				}
			}
			if err != nil {
				requestStop("client_closed")
				return
			}
		}
	}()

	var reason string
	select {
	case reason = <-stopCh:
	case <-stopAll:
		reason = "service_stop"
	}
	emit(event{Event: "status", State: "stopping", Message: reason})
	stopActive()
	emit(event{Event: "status", State: "stopped"})
}

type syncWriter struct {
	mu *sync.Mutex
	w  io.Writer
}

func (s *syncWriter) Write(p []byte) (int, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.w.Write(p)
}

func installWindowsService() error {
	if !isElevated() {
		return errors.New("administrator privileges are required to install NexVPNService")
	}
	exePath, err := os.Executable()
	if err != nil {
		return err
	}
	exePath, err = filepath.Abs(exePath)
	if err != nil {
		return err
	}

	m, err := mgr.Connect()
	if err != nil {
		return err
	}
	defer m.Disconnect()

	cfg := mgr.Config{
		StartType:   mgr.StartAutomatic,
		DisplayName: "NexVPN Tunnel Service",
		Description: "Manages the NexVPN WinTUN interface securely without repeated UAC prompts.",
	}
	s, err := m.OpenService(nexvpnServiceName)
	if err != nil {
		s, err = m.CreateService(nexvpnServiceName, exePath, cfg, "--service")
		if err != nil {
			return err
		}
	} else {
		_ = stopServiceAndWait(s, 8*time.Second)
		cfg.BinaryPathName = fmt.Sprintf(`"%s" --service`, exePath)
		if err := s.UpdateConfig(cfg); err != nil {
			_ = s.Close()
			return err
		}
	}
	defer s.Close()

	// Configure automatic recovery on unexpected crash.
	_ = s.SetRecoveryActions([]mgr.RecoveryAction{
		{Type: mgr.ServiceRestart, Delay: 2 * time.Second},
		{Type: mgr.ServiceRestart, Delay: 5 * time.Second},
		{Type: mgr.NoAction, Delay: 0},
	}, 60)

	if err := s.Start(); err != nil && !strings.Contains(strings.ToLower(err.Error()), "already running") {
		return err
	}
	return nil
}

func uninstallWindowsService() error {
	if !isElevated() {
		return errors.New("administrator privileges are required to uninstall NexVPNService")
	}
	m, err := mgr.Connect()
	if err != nil {
		return err
	}
	defer m.Disconnect()

	s, err := m.OpenService(nexvpnServiceName)
	if err != nil {
		return nil // Already absent.
	}
	defer s.Close()

	_ = stopServiceAndWait(s, 8*time.Second)
	return s.Delete()
}

func stopServiceAndWait(s *mgr.Service, timeout time.Duration) error {
	st, err := s.Query()
	if err != nil {
		return err
	}
	if st.State == svc.Stopped {
		return nil
	}
	_, _ = s.Control(svc.Stop)
	deadline := time.Now().Add(timeout)
	for time.Now().Before(deadline) {
		time.Sleep(200 * time.Millisecond)
		st, err = s.Query()
		if err != nil || st.State == svc.Stopped {
			return nil
		}
	}
	return errors.New("service stop timed out")
}
