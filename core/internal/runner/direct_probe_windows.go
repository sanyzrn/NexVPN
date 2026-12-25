//go:build windows

package runner

import (
	"encoding/binary"
	"net"
	"net/netip"
	"strings"
	"syscall"
	"unsafe"
)

func parseTunIP(cidrOrIP string) netip.Addr {
	s := strings.TrimSpace(cidrOrIP)
	if s == "" {
		return netip.Addr{}
	}
	if p, err := netip.ParsePrefix(s); err == nil {
		return p.Addr().Unmap()
	}
	if a, err := netip.ParseAddr(s); err == nil {
		return a.Unmap()
	}
	return netip.Addr{}
}

func looksVirtualTunnelName(name string) bool {
	lower := strings.ToLower(name)
	return strings.Contains(lower, "wintun") ||
		strings.Contains(lower, "tun") ||
		strings.Contains(lower, "tap") ||
		strings.Contains(lower, "vpn") ||
		strings.Contains(lower, "wireguard") ||
		strings.Contains(lower, "wsl") ||
		strings.Contains(lower, "hyper-v") ||
		strings.Contains(lower, "vethernet")
}

const ipUnicastIf = 31

var (
	modIphlpapi          = syscall.NewLazyDLL("iphlpapi.dll")
	procGetBestInterface = modIphlpapi.NewProc("GetBestInterface")
)

func physicalInterfaceForBypass(tunCIDROrIP string) int {
	if tunCIDROrIP == "" {
		return 0
	}
	tunIP := parseTunIP(tunCIDROrIP)
	if !tunIP.IsValid() || !tunIP.Is4() {
		return 0
	}
	ifaces, err := net.Interfaces()
	if err != nil {
		return 0
	}
	tunIdx := 0
	physIdx := 0
	for _, iface := range ifaces {
		if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 {
			continue
		}
		addrs, err := iface.Addrs()
		if err != nil {
			continue
		}
		isTun := false
		hasIPv4 := false
		for _, a := range addrs {
			ipNet, ok := a.(*net.IPNet)
			if !ok {
				continue
			}
			v4 := ipNet.IP.To4()
			if v4 == nil {
				continue
			}
			hasIPv4 = true
			addr, ok := netip.AddrFromSlice(v4)
			if ok && addr == tunIP {
				isTun = true
			}
		}
		if isTun {
			tunIdx = iface.Index
			continue
		}
		if hasIPv4 && physIdx == 0 && !looksVirtualTunnelName(iface.Name) {
			physIdx = iface.Index
		}
	}
	if tunIdx == 0 || physIdx == 0 {
		return 0
	}
	// Bind probe sockets to the physical NIC only when our TUN currently owns
	// the default route toward public destinations.
	bestIdx := bestInterfaceIPv4(netip.MustParseAddr("1.1.1.1"))
	if bestIdx != tunIdx {
		return 0
	}
	return physIdx
}

func bestInterfaceIPv4(dst netip.Addr) int {
	b := dst.As4()
	dest := binary.LittleEndian.Uint32(b[:])
	var idx uint32
	r, _, _ := procGetBestInterface.Call(uintptr(dest), uintptr(unsafe.Pointer(&idx)))
	if r != 0 {
		return 0
	}
	return int(idx)
}

func bindSocketToInterface(dialer *net.Dialer, ifaceIdx int) {
	if dialer == nil || ifaceIdx <= 0 {
		return
	}
	// Windows IP_UNICAST_IF expects the interface index in network byte order.
	var raw [4]byte
	binary.BigEndian.PutUint32(raw[:], uint32(ifaceIdx))
	optVal := int(binary.LittleEndian.Uint32(raw[:]))
	dialer.Control = func(network, address string, c syscall.RawConn) error {
		if network != "tcp4" && network != "tcp" {
			return nil
		}
		var setErr error
		_ = c.Control(func(fd uintptr) {
			setErr = syscall.SetsockoptInt(syscall.Handle(fd), syscall.IPPROTO_IP, ipUnicastIf, optVal)
		})
		return setErr
	}
}
