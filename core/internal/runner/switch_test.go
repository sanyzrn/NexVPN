package runner

import (
	"context"
	"net/netip"
	"strings"
	"testing"
	"time"

	box "github.com/sagernet/sing-box"
	"github.com/sagernet/sing-box/adapter"
)

func TestSlotPreservesProxyAndRejectsLateCommit(t *testing.T) {
	ctx, cancel := context.WithCancel(baseContext())
	defer cancel()
	cfg := testConfigJSON("192.0.2.1", 443, "u", "p", false, false)
	options, err := parseConfig(ctx, cfg)
	if err != nil {
		t.Fatal(err)
	}
	installSlot(&options)
	b, err := box.New(box.Options{Context: ctx, Options: options})
	if err != nil {
		t.Fatal(err)
	}
	defer b.Close()
	ob, _ := b.Outbound().Outbound("proxy")
	s := ob.(*proxySlot)
	original := s.live
	defer original.scope.Close()
	for _, bad := range []string{strings.Replace(cfg, "192.0.2.1", "10.0.0.1", 1), testConfigJSON("192.0.2.1", 443, "", "", true, false), testConfigJSON("192.0.2.1", 8080, "", "", false, false)} {
		opts, err := parseConfig(ctx, bad)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := s.prepare(opts.Outbounds); err == nil || s.live != original {
			t.Fatal("unsafe candidate admitted")
		}
	}
	opts, _ := parseConfig(ctx, testConfigJSON("192.0.2.2", 9443, "", "", false, false))
	next, err := s.prepare(opts.Outbounds)
	if err != nil {
		t.Fatal(err)
	}
	defer next.scope.Close()
	if !s.commit(original, next) || s.commit(original, original) || s.live != next || b.Outbound().Default() != ob {
		t.Fatal("stale commit or changed default")
	}
}

func TestHedgedDNSAndBoundedStaleFallback(t *testing.T) {
	old, oldDoH, clock := lookupIPv4, lookupDoHIPv4, nowFunc
	defer func() { lookupIPv4, lookupDoHIPv4, nowFunc = old, oldDoH, clock; ClearProxyIPCache() }()
	ClearProxyIPCache()
	now := time.Now()
	nowFunc = func() time.Time { return now }
	lookupIPv4 = func(ctx context.Context, _ string) ([]netip.Addr, error) { <-ctx.Done(); return nil, ctx.Err() }
	lookupDoHIPv4 = func(context.Context, string) ([]netip.Addr, error) {
		return []netip.Addr{netip.MustParseAddr("192.0.2.8")}, nil
	}
	resolve := func() string { return ResolveHostIPv4(context.Background(), "test.invalid", 400*time.Millisecond) }
	if resolve() != "192.0.2.8" {
		t.Fatal("slow OS starved DoH")
	}
	MarkProxyIPCacheStale()
	lookupIPv4 = func(context.Context, string) ([]netip.Addr, error) {
		return []netip.Addr{netip.MustParseAddr("198.18.1.1")}, nil
	}
	lookupDoHIPv4 = nil
	if resolve() != "192.0.2.8" {
		t.Fatal("missing bounded fallback")
	}
	now = now.Add(7 * time.Hour)
	if resolve() != "" {
		t.Fatal("used expired or FakeIP answer")
	}
}

func TestStagedSiblingPoolRequiresLiveAcknowledgement(t *testing.T) {
	ctx, cancel := context.WithCancel(baseContext())
	defer cancel()
	cfg := testConfigJSON("192.0.2.1", 443, "u", "p", false, false)
	opts, err := parseConfig(ctx, cfg)
	if err != nil {
		t.Fatal(err)
	}
	installSlot(&opts)
	b, err := box.New(box.Options{Context: ctx, Options: opts})
	if err != nil {
		t.Fatal(err)
	}
	defer b.Close()
	ob, _ := b.Outbound().Outbound("proxy")
	s := ob.(*proxySlot)
	initial := s.live
	r := &Runner{instance: b}
	groupCfg := strings.Replace(cfg, `"tag": "proxy"`, `"tag": "ws-1"`, 1)
	groupCfg = strings.Replace(groupCfg, `{"type": "direct"`, `{"type":"http","tag":"ws-2","server":"192.0.2.2","server_port":9443,"tls":{"enabled":true,"server_name":"test.invalid"}},
 {"type":"urltest","tag":"proxy","outbounds":["ws-1","ws-2"],"url":"https://test.invalid/"},
 {"type": "direct"`, 1)
	members, err := parseConfig(ctx, groupCfg)
	if err != nil {
		t.Fatal(err)
	}
	stage := func() string {
		candidate, err := s.prepare(members.Outbounds)
		if err != nil {
			t.Fatal(err)
		}
		if candidate.Tag() != "proxy" || candidate.Type() != "urltest" {
			t.Fatal("wrong candidate group")
		}
		// Resolve member dependencies without initiating background URL tests.
		for _, step := range adapter.ListStartStages {
			if step == adapter.StartStateStarted {
				break
			}
			if err := candidate.manager.Start(step, candidate.scope); err != nil {
				t.Fatal(err)
			}
		}
		r.mu.Lock()
		defer r.mu.Unlock()
		return r.stageLocked(s, initial, candidate, extractProxySpec(members), ProbeResult{OK: true, Status: ProbeOK}).ReloadID
	}
	first := stage()
	if r.FinishReload(first, false).OK || s.live != initial {
		t.Fatal("cancel changed active route")
	}
	second := stage()
	if r.FinishReload(first, true).OK || s.live != initial {
		t.Fatal("stale confirmation changed route")
	}
	if !r.FinishReload(second, true).OK || s.live == initial || r.FinishReload(second, true).OK {
		t.Fatal("commit was not single use")
	}
	defer s.live.scope.Close()
}

func TestDoHRejectsUnrelatedAnswers(t *testing.T) {
	records := []dohJSONAnswer{
		{Name: "other.invalid.", Type: 1, Data: "192.0.2.1"},
		{Name: "edge.invalid.", Type: 1, Data: "10.0.0.1"},
		{Name: "edge.invalid.", Type: 1, Data: "192.0.2.2"},
		{Name: "Test.invalid.", Type: 5, Data: "EDGE.invalid."},
	}
	ips := proxyAnswers("test.invalid", records)
	if len(ips) != 1 || ips[0].String() != "192.0.2.2" {
		t.Fatal(ips)
	}
	records[2] = dohJSONAnswer{Name: "edge.invalid.", Type: 5, Data: "test.invalid"}
	if len(proxyAnswers("test.invalid", records)) != 0 {
		t.Fatal("cycle admitted")
	}
}
