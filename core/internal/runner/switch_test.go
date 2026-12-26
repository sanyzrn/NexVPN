package runner

import (
	"context"
	"net/netip"
	"strings"
	"testing"
	"time"

	box "github.com/sagernet/sing-box"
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
