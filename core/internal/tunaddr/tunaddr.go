// Package tunaddr picks a collision-free IPv4 /30 TUN address by checking
// live network interface addresses and routing table entries.
package tunaddr

import (
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/netip"
	"runtime"
)

// DefaultPreferred is the fallback TUN address when a config omits one.
const DefaultPreferred = "172.26.142.1/30"

// Selection summarizes which TUN address was chosen and whether it changed.
type Selection struct {
	Preferred     string `json:"preferred"`
	Selected      string `json:"selected"`
	Replaced      bool   `json:"replaced"`
	ConflictCount int    `json:"conflict_count"`
}

// CollectHostPrefixes returns IPv4 prefixes from all local network interfaces
// and platform routing tables.
func CollectHostPrefixes() ([]netip.Prefix, error) {
	seen := make(map[netip.Prefix]struct{})
	var out []netip.Prefix
	add := func(p netip.Prefix) {
		if !p.IsValid() {
			return
		}
		p = p.Masked()
		if _, ok := seen[p]; ok {
			return
		}
		seen[p] = struct{}{}
		out = append(out, p)
	}

	ifaces, err := net.Interfaces()
	var ifaceErr error
	if err != nil {
		ifaceErr = err
	} else {
		for _, iface := range ifaces {
			addrs, err := iface.Addrs()
			if err != nil {
				continue
			}
			for _, addr := range addrs {
				var p netip.Prefix
				switch v := addr.(type) {
				case *net.IPNet:
					ip4 := v.IP.To4()
					if ip4 == nil {
						if p6, err := netip.ParsePrefix(v.String()); err == nil && p6.Addr().Is6() {
							add(p6)
						}
						continue
					}
					ones, bits := v.Mask.Size()
					if bits != 32 || ones < 0 {
						continue
					}
					ipAddr, ok := netip.AddrFromSlice(ip4)
					if !ok {
						continue
					}
					p = netip.PrefixFrom(ipAddr, ones)
				case *net.IPAddr:
					ip4 := v.IP.To4()
					if ip4 == nil {
						continue
					}
					ipAddr, ok := netip.AddrFromSlice(ip4)
					if !ok {
						continue
					}
					p = netip.PrefixFrom(ipAddr, 32)
				default:
					continue
				}
				add(p)
			}
		}
	}

	routePrefixes, routeErr := collectRoutePrefixes()
	for _, rp := range routePrefixes {
		add(rp)
	}

	if runtime.GOOS == "windows" && (ifaceErr != nil || routeErr != nil) {
		return nil, fmt.Errorf("incomplete network inventory: interfaces=%v routes=%v", ifaceErr, routeErr)
	}
	if ifaceErr != nil && routeErr != nil {
		return nil, fmt.Errorf("collect interfaces: %w; collect routes: %v", ifaceErr, routeErr)
	}
	return out, nil
}

// isRelevantConflict reports whether an occupied prefix should block a /30
// TUN candidate. Default (0.0.0.0/0) and split-default VPN routes (0.0.0.0/1,
// 128.0.0.0/1) cover half or all of IPv4 and are ignored.
func isRelevantConflict(p netip.Prefix) bool {
	if !p.IsValid() || !p.Addr().Is4() {
		return false
	}
	if p.Bits() <= 1 {
		return false
	}
	return true
}

func overlapsAny(candidate netip.Prefix, occupied []netip.Prefix, excluded []netip.Prefix) bool {
	cand := candidate.Masked()
	for _, p := range occupied {
		if !isRelevantConflict(p) {
			continue
		}
		if p.Masked().Overlaps(cand) {
			return true
		}
	}
	for _, p := range excluded {
		if !p.IsValid() || !p.Addr().Is4() {
			continue
		}
		if p.Masked().Overlaps(cand) {
			return true
		}
	}
	return false
}

// Select chooses an IPv4 /30 TUN host address (e.g. "172.26.142.1/30") that
// does not overlap occupied interface/route prefixes or excluded prefixes.
func Select(preferred string, occupied []netip.Prefix, excluded []netip.Prefix) (Selection, error) {
	sel := Selection{Preferred: preferred}
	conflicts := 0
	for _, p := range occupied {
		if isRelevantConflict(p) {
			conflicts++
		}
	}
	sel.ConflictCount = conflicts

	if preferred != "" {
		pref, err := netip.ParsePrefix(preferred)
		if err == nil && pref.Addr().Is4() && pref.Addr().IsPrivate() && pref.Bits() == 30 && pref.Addr() == pref.Masked().Addr().Next() {
			if !overlapsAny(pref, occupied, excluded) {
				sel.Selected = pref.String()
				sel.Replaced = false
				return sel, nil
			}
		}
	}

	// Split only partially occupied blocks. A covering corporate route
	// prunes its entire subtree, even with no free private space.
	blocked := make([]netip.Prefix, 0, len(occupied)+len(excluded))
	for _, p := range occupied {
		if isRelevantConflict(p) {
			blocked = append(blocked, p.Masked())
		}
	}
	blocked = append(blocked, excluded...)
	var search func(netip.Prefix) (netip.Addr, bool)
	search = func(block netip.Prefix) (netip.Addr, bool) {
		partial := false
		for _, p := range blocked {
			if !p.Overlaps(block) {
				continue
			}
			if p.Bits() <= block.Bits() || block.Bits() == 30 {
				return netip.Addr{}, false
			}
			partial = true
		}
		if !partial {
			return block.Addr().Next(), true
		}
		n := block.Bits()
		if host, ok := search(netip.PrefixFrom(block.Addr(), n+1)); ok {
			return host, true
		}
		raw := block.Addr().As4()
		raw[n/8] |= 1 << (7 - n%8)
		return search(netip.PrefixFrom(netip.AddrFrom4(raw), n+1))
	}
	for _, pool := range []string{"172.26.142.0/24", "172.16.0.0/12", "10.0.0.0/8", "192.168.0.0/16", "100.64.0.0/10"} {
		if host, ok := search(netip.MustParsePrefix(pool)); ok {
			sel.Selected = netip.PrefixFrom(host, 30).String()
			sel.Replaced = sel.Selected != preferred
			return sel, nil
		}
	}

	return Selection{}, errors.New("no collision-free IPv4 /30 TUN subnet available")
}

// Avoid the fixed ULA used by many sing-box clients. Each Windows start
// (including a retry after an address collision) gets a new local /48.
func freshULA(occupied []netip.Prefix) (string, error) {
	for attempt := 0; attempt < 16; attempt++ {
		var raw [16]byte
		raw[0], raw[15] = 0xfd, 1
		if _, err := rand.Read(raw[1:6]); err != nil {
			return "", err
		}
		host := netip.AddrFrom16(raw)
		network := netip.PrefixFrom(host, 48)
		free := true
		for _, prefix := range occupied {
			if prefix.Bits() > 1 && network.Overlaps(prefix) {
				free = false
				break
			}
		}
		if free {
			return netip.PrefixFrom(host, 126).String(), nil
		}
	}
	return "", errors.New("no collision-free IPv6 TUN subnet available")
}

// RewriteTunConfig replaces the first IPv4 address of any "tun" inbound with a
// collision-free /30 selected against occupied and excluded prefixes.
// Returns the original JSON unchanged if no tun inbound exists.
func RewriteTunConfig(configJSON string, occupied []netip.Prefix, excluded []netip.Prefix) (string, *Selection, error) {
	var doc map[string]any
	if err := json.Unmarshal([]byte(configJSON), &doc); err != nil {
		return "", nil, fmt.Errorf("decode config: %w", err)
	}
	rawInbounds, ok := doc["inbounds"].([]any)
	if !ok || len(rawInbounds) == 0 {
		return configJSON, nil, nil
	}

	var chosen *Selection
	for _, entry := range rawInbounds {
		inbound, ok := entry.(map[string]any)
		if !ok {
			continue
		}
		if typ, _ := inbound["type"].(string); typ != "tun" {
			continue
		}
		preferred := DefaultPreferred
		var keepOther []string
		if rawAddrs, ok := inbound["address"].([]any); ok {
			foundV4 := false
			for _, a := range rawAddrs {
				s, ok := a.(string)
				if !ok || s == "" {
					continue
				}
				p, err := netip.ParsePrefix(s)
				if err == nil && p.Addr().Is4() && !foundV4 {
					preferred = s
					foundV4 = true
				} else if err == nil && p.Addr().Is6() {
					keepOther = append(keepOther, s)
				}
			}
		} else if s, ok := inbound["address"].(string); ok && s != "" {
			preferred = s
		}

		sel, err := Select(preferred, occupied, excluded)
		if err != nil {
			return "", nil, err
		}
		if runtime.GOOS == "windows" && len(keepOther) != 0 {
			v6, err := freshULA(occupied)
			if err != nil {
				return "", nil, err
			}
			keepOther = []string{v6}
			sel.Replaced = true
		}
		chosen = &sel
		updated := make([]string, 0, 1+len(keepOther))
		updated = append(updated, sel.Selected)
		updated = append(updated, keepOther...)
		inbound["address"] = updated
		break
	}

	if chosen == nil {
		return configJSON, nil, nil
	}
	if !chosen.Replaced {
		return configJSON, chosen, nil
	}
	encoded, err := json.Marshal(doc)
	if err != nil {
		return "", nil, fmt.Errorf("encode config: %w", err)
	}
	return string(encoded), chosen, nil
}
