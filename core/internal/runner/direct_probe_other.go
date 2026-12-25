//go:build !windows

package runner

import "net"

func physicalInterfaceForBypass(tunCIDROrIP string) int {
	// Android excludes the app's own package via VpnService.addDisallowedApplication,
	// so sockets opened by NexVPN already bypass the tunnel cleanly.
	return 0
}

func bindSocketToInterface(dialer *net.Dialer, ifaceIdx int) {}
