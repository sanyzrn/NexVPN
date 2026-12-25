//go:build !linux && !android

package mobile

import (
	"errors"
	"net"
)

func getTunnelName(fd int) (string, error) {
	return "", errors.New("TUNGETIFF is only supported on Linux/Android")
}

func dupFD(fd int) (int, error) {
	return fd, errors.New("dupFD is only supported on Linux/Android")
}

func closeFD(fd int) {}

func linkFlags(raw uint32) net.Flags {
	return net.Flags(raw)
}
