//go:build windows

package tunaddr

import (
	"fmt"
	"math/bits"
	"net/netip"
	"unsafe"

	"golang.org/x/sys/windows"
)

var (
	modIPHelpAPI           = windows.NewLazySystemDLL("iphlpapi.dll")
	procGetIPForwardTable  = modIPHelpAPI.NewProc("GetIpForwardTable")
)

const errorInsufficientBuffer = 122

type mibIPForwardRow struct {
	ForwardDest      uint32
	ForwardMask      uint32
	ForwardPolicy    uint32
	ForwardNextHop   uint32
	ForwardIfIndex   uint32
	ForwardType      uint32
	ForwardProto     uint32
	ForwardAge       uint32
	ForwardNextHopAS uint32
	ForwardMetric1   uint32
	ForwardMetric2   uint32
	ForwardMetric3   uint32
	ForwardMetric4   uint32
	ForwardMetric5   uint32
}

func u32ToIPv4(v uint32) netip.Addr {
	return netip.AddrFrom4([4]byte{byte(v), byte(v >> 8), byte(v >> 16), byte(v >> 24)})
}

func maskPrefixLen(v uint32) (int, bool) {
	// Convert network-order mask bytes into host-order uint32.
	mask := uint32(byte(v))<<24 | uint32(byte(v>>8))<<16 | uint32(byte(v>>16))<<8 | uint32(byte(v>>24))
	ones := bits.OnesCount32(mask)
	// Ensure contiguous mask bits (leading ones only).
	var expected uint32
	if ones > 0 {
		expected = ^uint32(0) << (32 - ones)
	}
	if mask != expected {
		return 0, false
	}
	return ones, true
}

func collectRoutePrefixes() ([]netip.Prefix, error) {
	var size uint32
	r1, _, _ := procGetIPForwardTable.Call(0, uintptr(unsafe.Pointer(&size)), 0)
	if r1 != errorInsufficientBuffer && r1 != 0 {
		return nil, fmt.Errorf("GetIpForwardTable size query failed: %d", r1)
	}
	if size < 4 {
		return nil, nil
	}

	buf := make([]byte, size+1024)
	size = uint32(len(buf))
	r1, _, _ = procGetIPForwardTable.Call(
		uintptr(unsafe.Pointer(&buf[0])),
		uintptr(unsafe.Pointer(&size)),
		0,
	)
	if r1 != 0 {
		return nil, fmt.Errorf("GetIpForwardTable failed: %d", r1)
	}

	numEntries := *(*uint32)(unsafe.Pointer(&buf[0]))
	rowSize := unsafe.Sizeof(mibIPForwardRow{})
	headerSize := unsafe.Sizeof(uint32(0))
	maxEntries := (uintptr(len(buf)) - headerSize) / rowSize
	if uintptr(numEntries) > maxEntries {
		numEntries = uint32(maxEntries)
	}

	rows := unsafe.Slice((*mibIPForwardRow)(unsafe.Pointer(&buf[headerSize])), numEntries)
	out := make([]netip.Prefix, 0, len(rows))
	for _, row := range rows {
		ones, ok := maskPrefixLen(row.ForwardMask)
		if !ok {
			continue
		}
		out = append(out, netip.PrefixFrom(u32ToIPv4(row.ForwardDest), ones).Masked())
	}
	return out, nil
}
