// Package tunaddr picks a collision-free IPv4 /30 TUN address by checking
// live network interface addresses and routing table entries.
package tunaddr

import (
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/netip"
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
		if !p.IsValid() || !p.Addr().Is4() {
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
		if err == nil && pref.Addr().Is4() && pref.Bits() >= 24 && pref.Bits() <= 30 {
			if !overlapsAny(pref, occupied, excluded) {
				sel.Selected = pref.String()
				sel.Replaced = false
				return sel, nil
			}
		}
	}

	// Search deterministic RFC 1918 /30 pools first, avoiding 198.18.0.0/15
	// which fake-IP VPNs commonly claim.
	searchThird := func(first, second byte, startThird, endThird int) (netip.Prefix, bool) {
		for third := startThird; third <= endThird; third++ {
			// Step through /30 blocks inside the /24, starting at .1/30.
			for host := 1; host < 252; host += 4 {
				// Skip .141/.142? No, keep deterministic coverage.
				cand := netip.PrefixFrom(netip.AddrFrom4([4]byte{first, second, byte(third), byte(host)}), 30)
				if !overlapsAny(cand, occupied, excluded) {
					return cand, true
				}
			}
		}
		return netip.Prefix{}, false
	}

	// 1. Preferred 172.26.142.1/30..172.31.x, then 172.20..172.25, then 172.16..172.19
	//    (naturally skipping WSL 172.19.0.0/20 and any existing VPN adapters).
	secondOrder := []byte{26, 27, 28, 29, 30, 31, 25, 24, 23, 22, 21, 20, 18, 17, 16, 19}
	for _, second := range secondOrder {
		start := 142
		if second != 26 {
			start = 10
		}
		if cand, ok := searchThird(172, second, start, 250); ok {
			sel.Selected = cand.String()
			sel.Replaced = cand.String() != preferred
			return sel, nil
		}
		if start > 1 {
			if cand, ok := searchThird(172, second, 1, start-1); ok {
				sel.Selected = cand.String()
				sel.Replaced = cand.String() != preferred
				return sel, nil
			}
		}
	}

	// 2. High 10.250-254.x.1/30 RFC 1918 fallback.
	for second := byte(250); second <= 254; second++ {
		if cand, ok := searchThird(10, second, 1, 250); ok {
			sel.Selected = cand.String()
			sel.Replaced = cand.String() != preferred
			return sel, nil
		}
	}

	// 3. CGNAT 100.120-127.x.1/30 fallback (checked against Tailscale/ISP).
	for second := byte(120); second <= 127; second++ {
		if cand, ok := searchThird(100, second, 1, 250); ok {
			sel.Selected = cand.String()
			sel.Replaced = cand.String() != preferred
			return sel, nil
		}
	}

	// 4. High 192.168.240-254.1/30 fallback.
	if cand, ok := searchThird(192, 168, 240, 254); ok {
		sel.Selected = cand.String()
		sel.Replaced = cand.String() != preferred
		return sel, nil
	}

	// 5. IANA documentation ranges (TEST-NET-1/2/3). Other VPNs, WSL,
	// Hyper-V and corporate networks often install broad RFC 1918/CGNAT
	// routes (10/8, 172.16/12, 192.168/16, 100.64/10) that cover every
	// private candidate. These non-global ranges are outside those broad
	// routes, the 198.18.0.0/15 fake-IP range, and link-local/loopback,
	// so a /30 here cannot steal traffic from another VPN or LAN route.
	for _, block := range []struct{ first, second, third byte }{
		{192, 0, 2},
		{198, 51, 100},
		{203, 0, 113},
	} {
		if cand, ok := searchThird(block.first, block.second, int(block.third), int(block.third)); ok {
			sel.Selected = cand.String()
			sel.Replaced = cand.String() != preferred
			return sel, nil
		}
	}

	return Selection{}, errors.New("no collision-free IPv4 /30 TUN subnet available")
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
