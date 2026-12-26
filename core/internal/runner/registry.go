package runner

import (
	"context"

	box "github.com/sagernet/sing-box"
	"github.com/sagernet/sing-box/adapter/certificate"
	"github.com/sagernet/sing-box/adapter/endpoint"
	"github.com/sagernet/sing-box/adapter/inbound"
	"github.com/sagernet/sing-box/adapter/outbound"
	"github.com/sagernet/sing-box/adapter/service"
	"github.com/sagernet/sing-box/dns"
	dnstransport "github.com/sagernet/sing-box/dns/transport"
	"github.com/sagernet/sing-box/dns/transport/fakeip"
	"github.com/sagernet/sing-box/dns/transport/local"
	"github.com/sagernet/sing-box/protocol/direct"
	"github.com/sagernet/sing-box/protocol/group"
	protocolhttp "github.com/sagernet/sing-box/protocol/http"
	"github.com/sagernet/sing-box/protocol/tun"
)

// registryContext registers only the modules needed for v1: the TUN inbound,
// HTTP CONNECT proxy, direct, and urltest failover outbounds, plus HTTPS,
// local, and in-memory FakeIP DNS transports.
func registryContext(ctx context.Context) context.Context {
	inboundRegistry := inbound.NewRegistry()
	tun.RegisterInbound(inboundRegistry)

	outboundRegistry := outbound.NewRegistry()
	direct.RegisterOutbound(outboundRegistry)
	protocolhttp.RegisterOutbound(outboundRegistry)
	group.RegisterURLTest(outboundRegistry)
	outbound.Register(outboundRegistry, "nex-slot", newSlot)

	endpointRegistry := endpoint.NewRegistry()

	dnsRegistry := dns.NewTransportRegistry()
	dnstransport.RegisterHTTPS(dnsRegistry)
	local.RegisterTransport(dnsRegistry)
	fakeip.RegisterTransport(dnsRegistry)

	serviceRegistry := service.NewRegistry()
	certificateRegistry := certificate.NewRegistry()

	return box.Context(
		ctx,
		inboundRegistry,
		outboundRegistry,
		endpointRegistry,
		dnsRegistry,
		serviceRegistry,
		certificateRegistry,
	)
}
