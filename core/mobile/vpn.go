package mobile

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/netip"
	"slices"
	"sync"
	"time"

	"github.com/sagernet/sing-box/adapter"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/option"
	tun "github.com/sagernet/sing-tun"
	"github.com/sagernet/sing/common"
	"github.com/sagernet/sing/common/control"
	"github.com/sagernet/sing/common/logger"
	"github.com/sagernet/sing/common/x/list"
	"github.com/sagernet/sing/service"

	"nexvpn/core/internal/runner"
)

// PlatformBridge is implemented by Android's ProxyVpnService. All config JSON
// stays strictly in memory — no configuration.json snapshot is ever written.
type PlatformBridge interface {
	ProtectFD(fd int32) error
	OpenTun(optionsJSON string) (int32, error)
	StartNetworkMonitor() error
	StopNetworkMonitor()
	GetInterfacesJSON() (string, error)
	ClearDNSCache()
}

type tunOptionsPayload struct {
	MTU          int      `json:"mtu"`
	AutoRoute    bool     `json:"auto_route"`
	StrictRoute  bool     `json:"strict_route"`
	Inet4Address []string `json:"inet4_address"`
	Inet6Address []string `json:"inet6_address"`
	DNSServers   []string `json:"dns_servers"`
}

type networkInterfacePayload struct {
	Index      int      `json:"index"`
	MTU        int      `json:"mtu"`
	Name       string   `json:"name"`
	Addresses  []string `json:"addresses"`
	Flags      uint32   `json:"flags"`
	Type       int      `json:"type"`
	DNSServers []string `json:"dns_servers"`
	Gateways   []string `json:"gateways"`
	Metered    bool     `json:"metered"`
}

var (
	tunnelMu      sync.Mutex
	activeRunner  *runner.Runner
	activeMonitor *androidInterfaceMonitor
)

// StartTunnel resolves proxy hostnames, wires the in-memory sing-box core to
// Android's VpnService bridge, and starts the tunnel without writing any
// configuration or credentials to disk.
func StartTunnel(configJSON string, bridge PlatformBridge) error {
	if bridge == nil {
		return errors.New("platform bridge is required")
	}
	StopTunnel()

	resolveCtx, resolveCancel := context.WithTimeout(context.Background(), 5*time.Second)
	bootstrapped, _ := runner.ResolveProxyHosts(resolveCtx, configJSON, 4*time.Second)
	resolveCancel()

	platform := &androidPlatform{bridge: bridge}
	ctx := runner.NewContext(context.Background())
	ctx = service.ContextWith[adapter.PlatformInterface](ctx, platform)

	r := runner.NewRunner()
	if err := r.StartWithContext(ctx, bootstrapped); err != nil {
		return err
	}

	tunnelMu.Lock()
	activeRunner = r
	activeMonitor = platform.monitor
	tunnelMu.Unlock()
	return nil
}

// StopTunnel stops the active in-memory tunnel and clears proxy credentials.
func StopTunnel() {
	tunnelMu.Lock()
	r := activeRunner
	activeRunner = nil
	activeMonitor = nil
	tunnelMu.Unlock()
	if r != nil {
		_ = r.Stop()
	}
}

// IsTunnelRunning reports whether the in-memory tunnel is active.
func IsTunnelRunning() bool {
	tunnelMu.Lock()
	r := activeRunner
	tunnelMu.Unlock()
	return r != nil && r.Running()
}

// UpdateDefaultInterface notifies the running core when Android switches
// default network (Wi-Fi, cellular, or lost).
func UpdateDefaultInterface(name string, index int32, isExpensive bool, isConstrained bool) {
	tunnelMu.Lock()
	m := activeMonitor
	tunnelMu.Unlock()
	if m != nil {
		// Dispatch asynchronously so ConnectivityManager callback threads never
		// deadlock with Go's network manager lock.
		go m.update(name, int(index), isExpensive, isConstrained)
	}
}

// ResetNetwork resets active tunnel sockets after a network transition.
func ResetNetwork() {
	tunnelMu.Lock()
	r := activeRunner
	tunnelMu.Unlock()
	if r != nil {
		go r.ResetNetwork()
	}
}

// ProbeActiveTunnelJSON probes targetHost directly through the running
// tunnel's "proxy" outbound without spawning a second core instance.
func ProbeActiveTunnelJSON(targetHost string, timeoutMs int32, detailed bool) string {
	tunnelMu.Lock()
	r := activeRunner
	tunnelMu.Unlock()
	if r == nil || !r.Running() {
		return marshalResult(runner.ProbeResult{
			OK:     false,
			Status: runner.ProbeConnectFailed,
			Error:  "tunnel is not running",
			Target: targetHost,
		})
	}
	timeout := time.Duration(timeoutMs) * time.Millisecond
	if timeout <= 0 {
		timeout = 8 * time.Second
	}
	ctx, cancel := context.WithTimeout(context.Background(), timeout+4*time.Second)
	defer cancel()
	var res runner.ProbeResult
	if detailed {
		res = r.ProbeProxyDetailed(ctx, targetHost, timeout)
	} else {
		res = r.ProbeProxy(ctx, targetHost, timeout)
	}
	return marshalResult(res)
}

var _ adapter.PlatformInterface = (*androidPlatform)(nil)

type androidPlatform struct {
	bridge         PlatformBridge
	networkManager adapter.NetworkManager
	monitor        *androidInterfaceMonitor

	mu            sync.Mutex
	myTunName     string
	myTunAddress  []netip.Addr
	defaultIface  *control.Interface
	isExpensive   bool
	isConstrained bool
}

func (p *androidPlatform) Initialize(networkManager adapter.NetworkManager) error {
	p.networkManager = networkManager
	return nil
}

func (p *androidPlatform) UsePlatformAutoDetectInterfaceControl() bool { return true }

func (p *androidPlatform) AutoDetectInterfaceControl(fd int) error {
	return p.bridge.ProtectFD(int32(fd))
}

func (p *androidPlatform) UsePlatformInterface() bool { return true }

func (p *androidPlatform) OpenInterface(options *tun.Options, _ option.TunPlatformOptions) (tun.Tun, error) {
	payload := tunOptionsPayload{
		MTU:         int(options.MTU),
		AutoRoute:   options.AutoRoute,
		StrictRoute: options.StrictRoute,
	}
	for _, prefix := range options.Inet4Address {
		payload.Inet4Address = append(payload.Inet4Address, prefix.String())
	}
	for _, prefix := range options.Inet6Address {
		payload.Inet6Address = append(payload.Inet6Address, prefix.String())
	}
	if dnsServers, err := options.DNSServerAddress(); err == nil {
		for _, addr := range dnsServers {
			payload.DNSServers = append(payload.DNSServers, addr.String())
		}
	}
	encoded, err := json.Marshal(payload)
	if err != nil {
		return nil, err
	}
	rawFD, err := p.bridge.OpenTun(string(encoded))
	if err != nil {
		return nil, err
	}
	fd := int(rawFD)
	defer closeFD(fd)

	name, err := getTunnelName(fd)
	if err != nil {
		return nil, fmt.Errorf("query tun name: %w", err)
	}
	dup, err := dupFD(fd)
	if err != nil {
		return nil, fmt.Errorf("dup tun fd: %w", err)
	}
	options.Name = name
	options.FileDescriptor = dup
	if options.InterfaceMonitor != nil {
		options.InterfaceMonitor.RegisterMyInterface(name)
	}

	addrs := make([]netip.Addr, 0, len(options.Inet4Address)+len(options.Inet6Address))
	for _, prefix := range options.Inet4Address {
		addrs = append(addrs, prefix.Addr())
	}
	for _, prefix := range options.Inet6Address {
		addrs = append(addrs, prefix.Addr())
	}
	p.mu.Lock()
	p.myTunName = name
	p.myTunAddress = addrs
	p.mu.Unlock()
	if p.monitor != nil {
		p.monitor.RegisterMyInterface(name)
	}
	return tun.New(*options)
}

func (p *androidPlatform) ProcessPlatformOptions(option.TunPlatformOptions) error { return nil }

func (p *androidPlatform) MyInterfaceAddress() []netip.Addr {
	p.mu.Lock()
	defer p.mu.Unlock()
	return slices.Clone(p.myTunAddress)
}

func (p *androidPlatform) UsePlatformDefaultInterfaceMonitor() bool { return true }

func (p *androidPlatform) CreateDefaultInterfaceMonitor(log logger.Logger) tun.DefaultInterfaceMonitor {
	m := &androidInterfaceMonitor{
		platform: p,
		logger:   log,
	}
	p.mu.Lock()
	p.monitor = m
	p.mu.Unlock()
	return m
}

func (p *androidPlatform) UsePlatformNetworkInterfaces() bool { return true }

func (p *androidPlatform) NetworkInterfaces() ([]adapter.NetworkInterface, error) {
	raw, err := p.bridge.GetInterfacesJSON()
	if err != nil {
		return nil, err
	}
	if raw == "" {
		return nil, nil
	}
	var payloads []networkInterfacePayload
	if err := json.Unmarshal([]byte(raw), &payloads); err != nil {
		return nil, fmt.Errorf("decode interfaces: %w", err)
	}
	p.mu.Lock()
	myTun := p.myTunName
	defIface := p.defaultIface
	expensive := p.isExpensive
	constrained := p.isConstrained
	p.mu.Unlock()

	result := make([]adapter.NetworkInterface, 0, len(payloads))
	for _, item := range payloads {
		var addrs []netip.Prefix
		for _, a := range item.Addresses {
			if prefix, err := netip.ParsePrefix(a); err == nil {
				addrs = append(addrs, prefix)
			}
		}
		var gateways []netip.Addr
		for _, g := range item.Gateways {
			if addr, err := netip.ParseAddr(g); err == nil && addr.IsValid() {
				gateways = append(gateways, addr.Unmap().WithZone(""))
			}
		}
		isDefault := item.Name != myTun && defIface != nil && item.Index == defIface.Index
		result = append(result, adapter.NetworkInterface{
			Interface: control.Interface{
				Index:     item.Index,
				MTU:       item.MTU,
				Name:      item.Name,
				Addresses: addrs,
				Flags:     linkFlags(item.Flags),
			},
			Type:        C.InterfaceType(item.Type),
			DNSServers:  item.DNSServers,
			Gateways:    gateways,
			Expensive:   item.Metered || (isDefault && expensive),
			Constrained: isDefault && constrained,
		})
	}
	return common.UniqBy(result, func(it adapter.NetworkInterface) string { return it.Name }), nil
}

func (p *androidPlatform) UnderNetworkExtension() bool                { return false }
func (p *androidPlatform) NetworkExtensionIncludeAllNetworks() bool   { return false }
func (p *androidPlatform) ClearDNSCache()                             { p.bridge.ClearDNSCache() }
func (p *androidPlatform) RequestPermissionForWIFIState() error       { return nil }
func (p *androidPlatform) UsePlatformWIFIMonitor() bool               { return false }
func (p *androidPlatform) ReadWIFIState(context.Context) adapter.WIFIState { return adapter.WIFIState{} }
func (p *androidPlatform) UsePlatformConnectionOwnerFinder() bool     { return false }
func (p *androidPlatform) FindConnectionOwner(*adapter.FindConnectionOwnerRequest) (*adapter.ConnectionOwner, error) {
	return nil, errors.New("unsupported")
}
func (p *androidPlatform) UsePlatformNotification() bool                            { return false }
func (p *androidPlatform) SendNotification(*adapter.Notification) error             { return nil }
func (p *androidPlatform) CancelNotification(string, int32) error                   { return nil }
func (p *androidPlatform) UsePlatformNeighborResolver() bool                        { return false }
func (p *androidPlatform) StartNeighborMonitor(adapter.NeighborUpdateListener) error { return nil }
func (p *androidPlatform) CloseNeighborMonitor(adapter.NeighborUpdateListener) error { return nil }
func (p *androidPlatform) UsePlatformShell() bool                                   { return false }
func (p *androidPlatform) CheckPlatformShell() error                                { return errors.New("unsupported") }
func (p *androidPlatform) OpenShellSession(*adapter.PlatformUser, string, []string, string, int32, int32) (adapter.ShellSession, error) {
	return nil, errors.New("unsupported")
}
func (p *androidPlatform) LookupUser(string) (*adapter.PlatformUser, error) {
	return nil, errors.New("unsupported")
}
func (p *androidPlatform) LookupSFTPServer() (string, error)    { return "", errors.New("unsupported") }
func (p *androidPlatform) ReadSystemSSHHostKey() ([]byte, error) { return nil, errors.New("unsupported") }
func (p *androidPlatform) TailscaleHostname() string            { return "" }
func (p *androidPlatform) UsePlatformBridge() bool              { return false }
func (p *androidPlatform) CreateBridge(adapter.BridgeOptions) (adapter.BridgeSession, error) {
	return nil, errors.New("unsupported")
}

var _ tun.DefaultInterfaceMonitor = (*androidInterfaceMonitor)(nil)

type androidInterfaceMonitor struct {
	platform     *androidPlatform
	logger       logger.Logger
	callbacks    list.List[tun.DefaultInterfaceUpdateCallback]
	myInterfaces []string
	initialized  bool
}

func (m *androidInterfaceMonitor) Start() error {
	return m.platform.bridge.StartNetworkMonitor()
}

func (m *androidInterfaceMonitor) Close() error {
	m.platform.bridge.StopNetworkMonitor()
	return nil
}

func (m *androidInterfaceMonitor) DefaultInterface() *control.Interface {
	m.platform.mu.Lock()
	defer m.platform.mu.Unlock()
	return m.platform.defaultIface
}

func (m *androidInterfaceMonitor) OverrideAndroidVPN() bool { return false }
func (m *androidInterfaceMonitor) AndroidVPNEnabled() bool  { return false }

func (m *androidInterfaceMonitor) RegisterCallback(callback tun.DefaultInterfaceUpdateCallback) *list.Element[tun.DefaultInterfaceUpdateCallback] {
	m.platform.mu.Lock()
	defer m.platform.mu.Unlock()
	return m.callbacks.PushBack(callback)
}

func (m *androidInterfaceMonitor) UnregisterCallback(element *list.Element[tun.DefaultInterfaceUpdateCallback]) {
	m.platform.mu.Lock()
	defer m.platform.mu.Unlock()
	m.callbacks.Remove(element)
}

func (m *androidInterfaceMonitor) RegisterMyInterface(name string) {
	m.platform.mu.Lock()
	defer m.platform.mu.Unlock()
	m.myInterfaces = append(m.myInterfaces, name)
}

func (m *androidInterfaceMonitor) MyInterfaces() []string {
	m.platform.mu.Lock()
	defer m.platform.mu.Unlock()
	return slices.Clone(m.myInterfaces)
}

func (m *androidInterfaceMonitor) update(name string, index int, isExpensive bool, isConstrained bool) {
	p := m.platform
	p.mu.Lock()
	p.isExpensive = isExpensive
	p.isConstrained = isConstrained
	nm := p.networkManager
	p.mu.Unlock()

	if nm != nil {
		if err := nm.UpdateInterfaces(); err != nil {
			m.logger.Error("update interfaces: ", err)
		}
	}

	p.mu.Lock()
	if index == -1 || nm == nil {
		p.defaultIface = nil
		m.initialized = true
		cbs := m.callbacks.Array()
		p.mu.Unlock()
		for _, cb := range cbs {
			cb(nil, 0)
		}
		return
	}
	newIface, err := nm.InterfaceFinder().ByIndex(index)
	if err != nil {
		p.mu.Unlock()
		m.logger.Error("find updated interface ", name, ": ", err)
		return
	}
	oldIface := p.defaultIface
	p.defaultIface = newIface
	if m.initialized && oldIface != nil && oldIface.Name == newIface.Name && oldIface.Index == newIface.Index {
		p.mu.Unlock()
		return
	}
	m.initialized = true
	cbs := m.callbacks.Array()
	p.mu.Unlock()
	for _, cb := range cbs {
		cb(newIface, 0)
	}
}
