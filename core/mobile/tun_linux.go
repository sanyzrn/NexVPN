//go:build linux || android

package mobile

import (
	"fmt"
	"net"
	"syscall"
	"unsafe"

	"golang.org/x/sys/unix"
)

const ifReqSize = unix.IFNAMSIZ + 64

func getTunnelName(fd int) (string, error) {
	var ifr [ifReqSize]byte
	_, _, errno := unix.Syscall(
		unix.SYS_IOCTL,
		uintptr(fd),
		uintptr(unix.TUNGETIFF),
		uintptr(unsafe.Pointer(&ifr[0])),
	)
	if errno != 0 {
		return "", fmt.Errorf("TUNGETIFF failed: %w", errno)
	}
	return unix.ByteSliceToString(ifr[:]), nil
}

func dupFD(fd int) (int, error) {
	return syscall.Dup(fd)
}

func closeFD(fd int) {
	_ = syscall.Close(fd)
}

func linkFlags(raw uint32) net.Flags {
	var f net.Flags
	if raw&syscall.IFF_UP != 0 {
		f |= net.FlagUp
	}
	if raw&syscall.IFF_RUNNING != 0 {
		f |= net.FlagRunning
	}
	if raw&syscall.IFF_BROADCAST != 0 {
		f |= net.FlagBroadcast
	}
	if raw&syscall.IFF_LOOPBACK != 0 {
		f |= net.FlagLoopback
	}
	if raw&syscall.IFF_POINTOPOINT != 0 {
		f |= net.FlagPointToPoint
	}
	if raw&syscall.IFF_MULTICAST != 0 {
		f |= net.FlagMulticast
	}
	return f
}
