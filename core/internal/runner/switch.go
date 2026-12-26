package runner

import (
	"context"
	"errors"
	"net"
	"net/netip"
	"sync"
	"time"

	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/adapter/outbound"
	"github.com/sagernet/sing-box/log"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing-box/protocol/group"
	protocolhttp "github.com/sagernet/sing-box/protocol/http"
	M "github.com/sagernet/sing/common/metadata"
	"github.com/sagernet/sing/service"
)

// The router and remote DNS both retain this same dialer for the entire TUN
// lifetime. Only HTTPS outbounds and their urltest group are replaceable.
type proxySlot struct {
	outbound.Adapter
	ctx    context.Context
	router adapter.Router
	logger log.ContextLogger
	mu     sync.RWMutex
	live   *pool
}
type pool struct {
	adapter.Outbound
	scope   *adapter.Scope
	manager *outbound.Manager
}
type slotOptions struct{ members []option.Outbound }

func installSlot(options *option.Options) {
	var outer []option.Outbound
	for _, ob := range options.Outbounds {
		if ob.Type == "direct" {
			outer = append(outer, ob)
		}
	}
	opts := &slotOptions{members: options.Outbounds}
	options.Outbounds = append([]option.Outbound{{Type: "nex-slot", Tag: "proxy", Options: opts}}, outer...)
}

func newSlot(ctx context.Context, router adapter.Router, logger log.ContextLogger, tag string, opts slotOptions) (adapter.Outbound, error) {
	s := &proxySlot{Adapter: outbound.NewAdapter("nex-slot", tag, []string{"tcp"}, nil), ctx: ctx, router: router, logger: logger}
	p, err := s.prepare(opts.members)
	if err != nil {
		return nil, err
	}
	s.live = p
	return s, nil
}

func (s *proxySlot) prepare(members []option.Outbound) (*pool, error) {
	// Clone the service registry so groups with the same member tags cannot
	// accidentally resolve against the old generation or its direct outbound.
	reg := outbound.NewRegistry()
	protocolhttp.RegisterOutbound(reg)
	group.RegisterURLTest(reg)
	manager := outbound.NewManager(reg, service.FromContext[adapter.EndpointManager](s.ctx), "proxy")
	ctx := service.ContextWith[adapter.OutboundManager](service.ExtendContext(s.ctx), manager)
	scope := adapter.NewScope(ctx, s.logger)
	success := false
	defer func() {
		if !success {
			_ = scope.Close()
		}
	}()
	valid := map[string]bool{}
	for _, ob := range members {
		if ob.Type != "http" {
			continue
		}
		h := ob.Options.(*option.HTTPOutboundOptions)
		if h.TLS == nil || !h.TLS.Enabled || h.TLS.Insecure || h.TLS.ServerName == "" || (h.ServerPort != 443 && h.ServerPort != 9443) || h.Detour != "" {
			return nil, errors.New("invalid HTTPS proxy")
		}
		// Never allow a failed bootstrap to fall through to an unfiltered local lookup.
		addr, err := netip.ParseAddr(h.Server)
		if err != nil || isDisallowedResolvedIP(addr) {
			continue
		}
		if err := manager.Create(scope.Context(), s.router, s.logger, ob.Tag, ob.Type, h); err != nil {
			return nil, err
		}
		valid[ob.Tag] = true
	}
	for _, ob := range members {
		if ob.Type != "urltest" || ob.Tag != "proxy" {
			continue
		}
		opts := *ob.Options.(*option.URLTestOutboundOptions)
		tags := []string{}
		for _, tag := range opts.Outbounds {
			if valid[tag] {
				tags = append(tags, tag)
			}
		}
		opts.Outbounds = tags
		if len(tags) == 0 {
			return nil, errors.New("no resolved group members")
		}
		if err := manager.Create(scope.Context(), s.router, s.logger, ob.Tag, ob.Type, &opts); err != nil {
			return nil, err
		}
	}
	if manager.Default() == nil {
		return nil, errors.New("no resolved HTTPS proxy")
	}
	success = true
	return &pool{Outbound: manager.Default(), scope: scope, manager: manager}, nil
}

func (s *proxySlot) Start(stage adapter.StartStage, scope *adapter.Scope) error {
	if stage == adapter.StartStateInitialize {
		scope.Add(func() error {
			s.mu.Lock()
			old := s.live
			s.live = nil
			s.mu.Unlock()
			return old.scope.Close()
		})
	}
	return s.live.manager.Start(stage, s.live.scope)
}
func (s *proxySlot) DialContext(ctx context.Context, network string, destination M.Socksaddr) (net.Conn, error) {
	s.mu.RLock()
	p := s.live
	s.mu.RUnlock()
	if p == nil {
		return nil, net.ErrClosed
	}
	return p.DialContext(ctx, network, destination)
}
func (s *proxySlot) ListenPacket(context.Context, M.Socksaddr) (net.PacketConn, error) {
	return nil, net.ErrClosed
}

func (s *proxySlot) commit(expected, next *pool) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	if expected == nil || s.live != expected {
		return false
	}
	s.live = next
	return true
}

// Reload probes an isolated pool before publishing it. Failure, stop or a
// concurrent winner leaves forwarding and the DNS detour untouched.
func (r *Runner) Reload(config string) ProbeResult {
	result := ProbeResult{Status: ProbeConnectFailed, Phase: "reload", Target: DefaultProbeTarget}
	run, box, _ := r.snapshot()
	if box == nil {
		return result
	}
	ob, _ := box.Outbound().Outbound("proxy")
	slot, ok := ob.(*proxySlot)
	if !ok {
		return result
	}
	slot.mu.RLock()
	previous := slot.live
	slot.mu.RUnlock()
	ctx, cancel := context.WithTimeout(run, 12*time.Second)
	defer cancel()
	start := time.Now()
	boot, _ := ResolveProxyHosts(ctx, config, 3500*time.Millisecond)
	result.DNSMs = int64Ptr(time.Since(start).Milliseconds())
	options, err := parseConfig(baseContext(), boot)
	if err != nil || ctx.Err() != nil {
		return result
	}
	next, err := slot.prepare(options.Outbounds)
	if err != nil {
		result.Status = ProbeDNSError
		result.Phase = "dns"
		return result
	}
	committed := false
	defer func() {
		if !committed {
			_ = next.scope.Close()
		}
	}()
	for _, stage := range adapter.ListStartStages {
		if err := next.manager.Start(stage, next.scope); err != nil {
			return result
		}
	}
	spec := extractProxySpec(options)
	if spec == nil {
		return result
	}
	result.Port = int(spec.serverPort)
	probeCtx, finish := context.WithTimeout(ctx, 7500*time.Millisecond)
	defer finish()
	dial := time.Now()
	conn, err := next.DialContext(probeCtx, "tcp", M.ParseSocksaddr(DefaultProbeTarget))
	result.EstablishMs = time.Since(dial).Milliseconds()
	if err != nil {
		return classifyPhaseError(probeCtx, result, "establish", err)
	}
	defer conn.Close()
	if err := probeOverTunnelConn(probeCtx, conn, DefaultProbeTargetNoPort, start, &result); err != nil {
		return classifyPhaseError(probeCtx, result, result.Phase, err)
	}
	if !result.OK {
		return result
	}
	r.mu.Lock()
	if r.instance == box && ctx.Err() == nil && slot.commit(previous, next) {
		r.spec = spec
		committed = true
	}
	r.mu.Unlock()
	if !committed {
		result.OK = false
		result.Status = ProbeConnectFailed
		return result
	}
	_ = previous.scope.Close()
	return result
}
