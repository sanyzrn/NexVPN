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
	"github.com/sagernet/sing-box/dns/transport/local"
	"github.com/sagernet/sing-box/protocol/direct"
	protocolhttp "github.com/sagernet/sing-box/protocol/http"
	"github.com/sagernet/sing-box/protocol/tun"
)

// registryContext registers only the modules needed for v1: the TUN inbound,
// the HTTP CONNECT proxy and direct outbounds, and HTTPS/local DNS transports.
// Everything else (QUIC, WireGuard, naive, uTLS, Clash API, ACME, DHCP,
// Tailscale...) is excluded on purpose.
func registryContext(ctx context.Context) context.Context {
	inboundRegistry := inbound.NewRegistry()
	tun.RegisterInbound(inboundRegistry)

	outboundRegistry := outbound.NewRegistry()
	direct.RegisterOutbound(outboundRegistry)
	protocolhttp.RegisterOutbound(outboundRegistry)

	endpointRegistry := endpoint.NewRegistry()

	dnsRegistry := dns.NewTransportRegistry()
	dnstransport.RegisterHTTPS(dnsRegistry)
	local.RegisterTransport(dnsRegistry)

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
