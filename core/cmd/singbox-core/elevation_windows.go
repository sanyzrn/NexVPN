//go:build windows

package main

import (
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
)

const (
	errorCancelled          = 1223
	seeMaskNoCloseProcess   = 0x00000040
	pipeRejectRemoteClients = 0x00000008
	pipePrefix              = `\\.\pipe\nexvpn-core-`
)

var (
	modShell32              = windows.NewLazySystemDLL("shell32.dll")
	procShellExecuteExW     = modShell32.NewProc("ShellExecuteExW")
	modKernel32             = windows.NewLazySystemDLL("kernel32.dll")
	procGetNamedPipeCliPID  = modKernel32.NewProc("GetNamedPipeClientProcessId")
	modDNSAPI               = windows.NewLazySystemDLL("dnsapi.dll")
	procDnsFlushResolverCch = modDNSAPI.NewProc("DnsFlushResolverCache")
)

type shellExecuteInfoW struct {
	cbSize       uint32
	fMask        uint32
	hwnd         windows.Handle
	lpVerb       *uint16
	lpFile       *uint16
	lpParameters *uint16
	lpDirectory  *uint16
	nShow        int32
	hInstApp     windows.Handle
	lpIDList     uintptr
	lpClass      *uint16
	hkeyClass    windows.Handle
	dwHotKey     uint32
	hIcon        windows.Handle
	hProcess     windows.Handle
}

func isElevated() bool {
	var token windows.Token
	if err := windows.OpenProcessToken(windows.CurrentProcess(), windows.TOKEN_QUERY, &token); err != nil {
		return false
	}
	defer token.Close()
	return token.IsElevated()
}

// flushDNSCache clears Windows' resolver cache on disconnect so stand-in FakeIP
// addresses do not outlive the tunnel.
func flushDNSCache() {
	_, _, _ = procDnsFlushResolverCch.Call()
}

func currentUserSIDString() (string, error) {
	var token windows.Token
	if err := windows.OpenProcessToken(windows.CurrentProcess(), windows.TOKEN_QUERY, &token); err != nil {
		return "", err
	}
	defer token.Close()
	tu, err := token.GetTokenUser()
	if err != nil {
		return "", err
	}
	return tu.User.Sid.String(), nil
}

func makePipeSecurityAttributes() (*windows.SecurityAttributes, error) {
	sid, err := currentUserSIDString()
	if err != nil {
		return nil, err
	}
	// Allow only SYSTEM, Built-in Administrators, and the launching user.
	sddl := fmt.Sprintf("D:P(A;;GA;;;SY)(A;;GA;;;BA)(A;;GA;;;%s)", sid)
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

func randomPipeSuffix() (string, error) {
	var b [16]byte
	if _, err := rand.Read(b[:]); err != nil {
		return "", err
	}
	return hex.EncodeToString(b[:]), nil
}

func isValidPipeName(name string) bool {
	if !strings.HasPrefix(name, pipePrefix) {
		return false
	}
	suffix := strings.TrimPrefix(name, pipePrefix)
	if len(suffix) != 32 {
		return false
	}
	_, err := hex.DecodeString(suffix)
	return err == nil
}

// openPipeClient connects the elevated child to the parent's ACL-protected pipe.
func openPipeClient(pipeName string) (io.ReadWriteCloser, error) {
	if !isValidPipeName(pipeName) {
		return nil, errors.New("invalid pipe name")
	}
	pName, err := windows.UTF16PtrFromString(pipeName)
	if err != nil {
		return nil, err
	}
	deadline := time.Now().Add(10 * time.Second)
	for {
		handle, err := windows.CreateFile(
			pName,
			windows.GENERIC_READ|windows.GENERIC_WRITE,
			0,
			nil,
			windows.OPEN_EXISTING,
			0,
			0,
		)
		if err == nil {
			return os.NewFile(uintptr(handle), pipeName), nil
		}
		if errors.Is(err, windows.ERROR_PIPE_BUSY) && time.Now().Before(deadline) {
			time.Sleep(50 * time.Millisecond)
			continue
		}
		return nil, err
	}
}

// launchElevatedRelay creates a restrictive Named Pipe, starts an elevated
// child via ShellExecuteExW("runas") passing only the random pipe name (never
// credentials or config), verifies the connected client PID, and relays
// os.Stdin <-> pipe <-> os.Stdout in memory.
func launchElevatedRelay() int {
	suffix, err := randomPipeSuffix()
	if err != nil {
		fail("core_start_failed", "cannot generate ipc channel: "+err.Error())
		return 1
	}
	pipeName := pipePrefix + suffix
	sa, err := makePipeSecurityAttributes()
	if err != nil {
		fail("core_start_failed", "cannot secure ipc channel: "+err.Error())
		return 1
	}
	pName, err := windows.UTF16PtrFromString(pipeName)
	if err != nil {
		fail("core_start_failed", err.Error())
		return 1
	}

	pipeHandle, err := windows.CreateNamedPipe(
		pName,
		windows.PIPE_ACCESS_DUPLEX|windows.FILE_FLAG_FIRST_PIPE_INSTANCE|windows.FILE_FLAG_OVERLAPPED,
		windows.PIPE_TYPE_BYTE|windows.PIPE_READMODE_BYTE|windows.PIPE_WAIT|pipeRejectRemoteClients,
		1,
		65536,
		65536,
		0,
		sa,
	)
	if err != nil {
		fail("core_start_failed", "cannot create ipc pipe: "+err.Error())
		return 1
	}
	defer windows.CloseHandle(pipeHandle)

	exePath, err := os.Executable()
	if err != nil {
		fail("core_start_failed", "cannot locate core executable: "+err.Error())
		return 1
	}
	exePath, _ = filepath.Abs(exePath)

	verbPtr, _ := windows.UTF16PtrFromString("runas")
	filePtr, _ := windows.UTF16PtrFromString(exePath)
	paramsPtr, _ := windows.UTF16PtrFromString("--pipe " + pipeName)

	// Start overlapped ConnectNamedPipe before spawning child so there is no race.
	ev, err := windows.CreateEvent(nil, 1, 0, nil)
	if err != nil {
		fail("core_start_failed", "cannot create ipc event: "+err.Error())
		return 1
	}
	defer windows.CloseHandle(ev)

	var ov windows.Overlapped
	ov.HEvent = ev
	connErr := windows.ConnectNamedPipe(pipeHandle, &ov)
	alreadyConnected := errors.Is(connErr, windows.ERROR_PIPE_CONNECTED)
	if connErr != nil && !alreadyConnected && !errors.Is(connErr, windows.ERROR_IO_PENDING) {
		fail("core_start_failed", "ConnectNamedPipe failed: "+connErr.Error())
		return 1
	}

	sei := shellExecuteInfoW{
		cbSize:       uint32(unsafe.Sizeof(shellExecuteInfoW{})),
		fMask:        seeMaskNoCloseProcess,
		lpVerb:       verbPtr,
		lpFile:       filePtr,
		lpParameters: paramsPtr,
		nShow:        0, // SW_HIDE
	}
	r1, _, callErr := procShellExecuteExW.Call(uintptr(unsafe.Pointer(&sei)))
	if r1 == 0 {
		if errno, ok := callErr.(syscall.Errno); ok && errno == errorCancelled {
			fail("elevation_cancelled", "Administrator permission was declined.")
			return 3
		}
		fail("admin_required", "Administrator elevation failed: "+callErr.Error())
		return 2
	}
	if sei.hProcess != 0 {
		defer windows.CloseHandle(sei.hProcess)
	}

	childPID, _ := windows.GetProcessId(sei.hProcess)
	if !alreadyConnected {
		handles := []windows.Handle{ev}
		if sei.hProcess != 0 {
			handles = append(handles, sei.hProcess)
		}
		waitIdx, waitErr := windows.WaitForMultipleObjects(handles, false, 30000)
		if waitErr != nil || waitIdx == uint32(windows.WAIT_TIMEOUT) {
			_ = windows.CancelIoEx(pipeHandle, &ov)
			fail("core_start_failed", "elevated core did not connect in time")
			return 1
		}
		if waitIdx == windows.WAIT_OBJECT_0+1 {
			var exitCode uint32
			_ = windows.GetExitCodeProcess(sei.hProcess, &exitCode)
			_ = windows.CancelIoEx(pipeHandle, &ov)
			fail("core_start_failed", "elevated core exited before connecting (code "+strconv.FormatUint(uint64(exitCode), 10)+")")
			return 1
		}
		var transferred uint32
		if err := windows.GetOverlappedResult(pipeHandle, &ov, &transferred, false); err != nil {
			fail("core_start_failed", "ipc connect error: "+err.Error())
			return 1
		}
	}

	// Verify the connected client is the elevated process we launched.
	if childPID != 0 {
		var connectedPID uint32
		r, _, _ := procGetNamedPipeCliPID.Call(uintptr(pipeHandle), uintptr(unsafe.Pointer(&connectedPID)))
		if r != 0 && connectedPID != 0 && connectedPID != childPID {
			_ = windows.DisconnectNamedPipe(pipeHandle)
			fail("core_start_failed", "ipc client verification failed")
			return 1
		}
	}

	// Relay stdin -> pipe and pipe -> stdout cleanly over overlapped handles.
	done := make(chan struct{}, 2)
	var once sync.Once
	closePipe := func() {
		once.Do(func() {
			_ = windows.CancelIoEx(pipeHandle, nil)
			_ = windows.DisconnectNamedPipe(pipeHandle)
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
	if sei.hProcess != 0 {
		_, _ = windows.WaitForSingleObject(sei.hProcess, 7000)
	}
	return 0
}

func readOverlapped(h windows.Handle, buf []byte) (int, error) {
	ev, err := windows.CreateEvent(nil, 1, 0, nil)
	if err != nil {
		return 0, err
	}
	defer windows.CloseHandle(ev)
	var ov windows.Overlapped
	ov.HEvent = ev
	var read uint32
	err = windows.ReadFile(h, buf, &read, &ov)
	if errors.Is(err, windows.ERROR_IO_PENDING) {
		err = windows.GetOverlappedResult(h, &ov, &read, true)
	}
	if err != nil {
		return int(read), err
	}
	if read == 0 {
		return 0, io.EOF
	}
	return int(read), nil
}

func writeOverlapped(h windows.Handle, data []byte) error {
	for len(data) > 0 {
		ev, err := windows.CreateEvent(nil, 1, 0, nil)
		if err != nil {
			return err
		}
		var ov windows.Overlapped
		ov.HEvent = ev
		var written uint32
		err = windows.WriteFile(h, data, &written, &ov)
		if errors.Is(err, windows.ERROR_IO_PENDING) {
			err = windows.GetOverlappedResult(h, &ov, &written, true)
		}
		_ = windows.CloseHandle(ev)
		if err != nil {
			return err
		}
		if written == 0 {
			return io.ErrShortWrite
		}
		data = data[written:]
	}
	return nil
}
