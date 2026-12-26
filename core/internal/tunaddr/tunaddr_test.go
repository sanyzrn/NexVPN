package tunaddr

import (
	"encoding/json"
	"net/netip"
	"testing"
)

func mustPrefix(s string) netip.Prefix {
	p, err := netip.ParsePrefix(s)
	if err != nil {
		panic(err)
	}
	return p
}

func TestSelectKeepsPreferredWhenClear(t *testing.T) {
	occupied := []netip.Prefix{
		mustPrefix("172.19.0.0/20"),       // WSL
		mustPrefix("172.19.212.120/30"),   // Speedo Scorpion
		mustPrefix("10.137.160.0/22"),     // OpenVPN
		mustPrefix("192.165.0.0/16"),      // Ethernet 2
		mustPrefix("0.0.0.0/0"),           // Default route ignored
		mustPrefix("0.0.0.0/1"),           // Split default ignored
		mustPrefix("128.0.0.0/1"),         // Split default ignored
	}
	sel, err := Select(DefaultPreferred, occupied, nil)
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if sel.Selected != DefaultPreferred || sel.Replaced {
		t.Fatalf("expected preferred %s to be kept, got %+v", DefaultPreferred, sel)
	}
}

func TestSelectAvoidsPreferredCollisionAndWSL(t *testing.T) {
	occupied := []netip.Prefix{
		mustPrefix("172.19.0.0/20"),
		mustPrefix("172.26.142.0/30"), // Exact collision with preferred
		mustPrefix("172.26.142.4/30"),
	}
	sel, err := Select(DefaultPreferred, occupied, nil)
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if !sel.Replaced {
		t.Fatalf("expected replacement, got %+v", sel)
	}
	chosen := mustPrefix(sel.Selected)
	for _, occ := range occupied {
		if occ.Masked().Overlaps(chosen.Masked()) {
			t.Fatalf("selected %s overlaps occupied %s", chosen, occ)
		}
	}
	if chosen.String() == "198.18.0.1/30" {
		t.Fatalf("must avoid 198.18.0.0/15 fake-IP space, got %s", chosen)
	}
}

func TestSelectAvoidsEntire172Block(t *testing.T) {
	occupied := []netip.Prefix{
		mustPrefix("172.16.0.0/12"),
		mustPrefix("10.250.0.0/16"),
	}
	sel, err := Select("172.19.0.1/30", occupied, nil)
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	chosen := mustPrefix(sel.Selected)
	for _, occ := range occupied {
		if occ.Masked().Overlaps(chosen.Masked()) {
			t.Fatalf("selected %s overlaps %s", chosen, occ)
		}
	}
}

func TestSelectFailsClosedWhenPrivateRoutesCoverAllPools(t *testing.T) {
	// Simulates a host running another VPN plus broad corporate/WSL routes
	// that cover all RFC 1918, CGNAT and fake-IP candidate pools.
	occupied := []netip.Prefix{
		mustPrefix("10.0.0.0/8"),
		mustPrefix("100.64.0.0/10"),
		mustPrefix("172.16.0.0/12"),
		mustPrefix("192.168.0.0/16"),
		mustPrefix("198.18.0.0/15"),
		mustPrefix("169.254.0.0/16"),
		mustPrefix("0.0.0.0/0"),
		mustPrefix("0.0.0.0/1"),
		mustPrefix("128.0.0.0/1"),
	}
	if _, err := Select(DefaultPreferred, occupied, nil); err == nil {
		t.Fatal("expected exhaustion instead of a documentation address")
	}
}

func TestRejectDocumentationAndAvoidRetriedSubnets(t *testing.T) {
	for _, addr := range []string{"192.0.2.1/30", "198.51.100.1/30", "203.0.113.1/30"} {
		sel, err := Select(addr, []netip.Prefix{mustPrefix("172.26.142.0/25")}, []netip.Prefix{mustPrefix("172.26.142.128/30")})
		if err != nil || sel.Selected != "172.26.142.133/30" {
			t.Fatalf("unexpected selection %v: %v", sel, err)
		}
	}
}

func TestRewriteTunConfigPreservesNonTunFields(t *testing.T) {
	cfg := `{"inbounds":[{"type":"tun","tag":"tun-in","address":["172.19.0.1/30"],"mtu":1400}],"outbounds":[{"type":"direct","tag":"direct"}]}`
	occupied := []netip.Prefix{mustPrefix("172.19.0.0/20")}
	updated, sel, err := RewriteTunConfig(cfg, occupied, nil)
	if err != nil {
		t.Fatalf("rewrite failed: %v", err)
	}
	if sel == nil || !sel.Replaced || sel.Selected == "172.19.0.1/30" {
		t.Fatalf("expected TUN address replacement, got %+v", sel)
	}
	var doc map[string]any
	if err := json.Unmarshal([]byte(updated), &doc); err != nil {
		t.Fatalf("invalid rewritten json: %v", err)
	}
	inbound := doc["inbounds"].([]any)[0].(map[string]any)
	if inbound["mtu"].(float64) != 1400 {
		t.Fatalf("mtu altered: %v", inbound["mtu"])
	}
	addr := inbound["address"].([]any)[0].(string)
	if addr != sel.Selected {
		t.Fatalf("expected %s, got %s", sel.Selected, addr)
	}
}

func TestCollectHostPrefixesWorksOnLiveHost(t *testing.T) {
	prefixes, err := CollectHostPrefixes()
	if err != nil {
		t.Fatalf("CollectHostPrefixes failed: %v", err)
	}
	if len(prefixes) == 0 {
		t.Fatal("expected at least one local/route prefix")
	}
	sel, err := Select(DefaultPreferred, prefixes, nil)
	if err != nil {
		t.Fatalf("Select failed: %v", err)
	}
	chosen := mustPrefix(sel.Selected).Masked()
	for _, p := range prefixes {
		if isRelevantConflict(p) && p.Masked().Overlaps(chosen) {
			t.Fatalf("live chosen %s overlaps host prefix %s", chosen, p)
		}
	}
	t.Logf("collected %d host/route prefixes; selected %s (replaced=%v)", len(prefixes), sel.Selected, sel.Replaced)
}

func TestULASkipsOccupiedSpace(t *testing.T) {
	if _, err := freshULA([]netip.Prefix{mustPrefix("fd00::/8")}); err == nil {
		t.Fatal("covered ULA pool must fail closed")
	}
	host, err := freshULA([]netip.Prefix{mustPrefix("::/0"), mustPrefix("fdfe:dcba:9876::/48")})
	if err != nil {
		t.Fatal(err)
	}
	p := mustPrefix(host)
	if p.Bits() != 126 || !p.Addr().IsPrivate() || p.Overlaps(mustPrefix("fdfe:dcba:9876::/48")) {
		t.Fatal(host)
	}
}
