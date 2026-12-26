package runner

import (
	"bufio"
	"context"
	"crypto/tls"
	"net"
	"net/http"
	"strings"
	"testing"
	"time"
)

func startBearerConnectProxy(t *testing.T, token string, cert tls.Certificate) (int, func()) {
	t.Helper()
	listener, err := tls.Listen("tcp", "127.0.0.1:0", &tls.Config{Certificates: []tls.Certificate{cert}})
	if err != nil {
		t.Fatal(err)
	}
	expectedAuth := "Bearer " + token
	go func() {
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			go func(c net.Conn) {
				defer c.Close()
				r := bufio.NewReader(c)
				req, err := http.ReadRequest(r)
				if err != nil || req.Method != http.MethodConnect {
					return
				}
				if req.Header.Get("Proxy-Authorization") != expectedAuth {
					_, _ = c.Write([]byte("HTTP/1.1 407 Proxy Authentication Required\r\nContent-Length: 0\r\n\r\n"))
					return
				}
				_, _ = c.Write([]byte("HTTP/1.1 200 Connection Established\r\n\r\n"))
				targetTLS := tls.Server(c, &tls.Config{Certificates: []tls.Certificate{cert}})
				if err := targetTLS.Handshake(); err != nil {
					return
				}
				inner := bufio.NewReader(targetTLS)
				for i := 0; i < 2; i++ {
					innerReq, err := http.ReadRequest(inner)
					if err != nil {
						return
					}
					_ = innerReq.Body.Close()
					connHdr := "keep-alive"
					if innerReq.Close || i == 1 {
						connHdr = "close"
					}
					_, _ = targetTLS.Write([]byte("HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: " + connHdr + "\r\n\r\n"))
					if connHdr == "close" {
						return
					}
				}
			}(conn)
		}
	}()
	return listener.Addr().(*net.TCPAddr).Port, func() { _ = listener.Close() }
}

func TestDirectProbeSupportsBearerToken(t *testing.T) {
	_, leafCert, caPool := generateTestPKI(t)
	prev := probeRootCAs
	probeRootCAs = caPool
	defer func() { probeRootCAs = prev }()

	port, closeProxy := startBearerConnectProxy(t, "pass.jwt.token", leafCert)
	defer closeProxy()

	ok := ProbeHostsBatch(context.Background(), HostLatencyRequest{
		Hosts:       []string{"127.0.0.1"},
		Port:        port,
		BearerToken: "pass.jwt.token",
		Target:      "target.invalid:443",
		TimeoutMs:   3000,
	}, nil)
	if len(ok) != 1 || !ok[0].OK || ok[0].Status != ProbeOK {
		t.Fatalf("expected ok bearer probe, got %+v", ok)
	}

	bad := ProbeHostsBatch(context.Background(), HostLatencyRequest{
		Hosts:       []string{"127.0.0.1"},
		Port:        port,
		BearerToken: "wrong.jwt.token",
		Target:      "target.invalid:443",
		TimeoutMs:   3000,
	}, nil)
	if len(bad) != 1 || bad[0].OK || bad[0].Status != ProbeProxyAuthRequired {
		t.Fatalf("expected 407 for wrong bearer token, got %+v", bad)
	}
}

func TestDirectProbeRejectsBearerHeaderInjection(t *testing.T) {
	for _, token := range []string{"bad\r\nX-Injected: 1", "has space", "tab\ttoken"} {
		res := probeHostLatencyWithBypass(context.Background(), "127.0.0.1", 443, "", "", token, "target.invalid:443", time.Second, 0)
		if res.OK || res.Status != ProbeConnectFailed || res.Error != "invalid bearer token" {
			t.Fatalf("token %q: expected invalid token rejection, got %+v", token, res)
		}
	}
}

func TestRunnerProbeProxyWithBearerHeadersConfig(t *testing.T) {
	_, leafCert, caPool := generateTestPKI(t)
	prev := probeRootCAs
	probeRootCAs = caPool
	defer func() { probeRootCAs = prev }()

	port, closeProxy := startBearerConnectProxy(t, "pass.jwt.token", leafCert)
	defer closeProxy()

	config := strings.Replace(
		testConfigJSON("127.0.0.1", port, "unused", "unused", true, false),
		`"username": "unused", "password": "unused"`,
		`"headers": {"Proxy-Authorization": "Bearer pass.jwt.token"}`,
		1,
	)
	r := NewRunner()
	if err := r.Start(config); err != nil {
		t.Fatalf("start runner: %v", err)
	}
	defer r.Stop()
	result := r.ProbeProxy(context.Background(), "target.invalid:443", 5*time.Second)
	if !result.OK || result.Status != ProbeOK {
		t.Fatalf("expected ok runner probe with bearer header, got %+v", result)
	}
}

func TestValidateServiceConfigAllowsBearerHTTPProxy(t *testing.T) {
	base := `{
		"log": {"level": "warn", "timestamp": true},
		"dns": {
			"servers": [
				{"tag": "remote-dns", "type": "https", "server": "1.1.1.1", "detour": "proxy"},
				{"tag": "fake-dns", "type": "fakeip", "inet4_range": "198.18.0.0/15"},
				{"tag": "bootstrap-dns", "type": "local"}
			],
			"rules": [{"query_type": ["A"], "server": "fake-dns"}],
			"final": "remote-dns"
		},
		"inbounds": [{"type": "tun", "tag": "tun-in", "address": ["172.26.142.1/30"], "mtu": 1400, "auto_route": true, "strict_route": true, "stack": "gvisor"}],
		"outbounds": [
			{"type": "http", "tag": "ff-1", "server": "192.0.2.1", "server_port": 2499, "headers": {"Proxy-Authorization": "Bearer abc.def.ghi"}, "connect_timeout": "4s", "tls": {"enabled": true, "server_name": "a.example.com", "insecure": false}},
			{"type": "urltest", "tag": "proxy", "outbounds": ["ff-1"], "url": "https://cp.cloudflare.com/generate_204"},
			{"type": "direct", "tag": "direct"}
		],
		"route": {"rules": [{"action": "sniff"}], "final": "proxy", "auto_detect_interface": true, "default_domain_resolver": "bootstrap-dns"}
	}`
	if err := ValidateServiceConfig(base); err != nil {
		t.Fatalf("expected bearer config on 2499 to validate, got: %v", err)
	}
	on443 := strings.Replace(base, `"server_port": 2499`, `"server_port": 443`, 1)
	if err := ValidateServiceConfig(on443); err != nil {
		t.Fatalf("expected bearer config on 443 to validate, got: %v", err)
	}
	cases := []struct {
		name string
		cfg  string
	}{
		{"disallowed port", strings.Replace(base, `"server_port": 2499`, `"server_port": 2500`, 1)},
		{"port 2499 basic only", strings.Replace(strings.Replace(strings.Replace(base, `"headers": {"Proxy-Authorization": "Bearer abc.def.ghi"}`, `"username": "u", "password": "p"`, 1), `"headers": `, ``, 1), `"server_port": 2499`, `"server_port": 2499`, 1)},
		{"header plus password", strings.Replace(base, `"headers": {"Proxy-Authorization": "Bearer abc.def.ghi"}`, `"headers": {"Proxy-Authorization": "Bearer abc.def.ghi"}, "password": "p"`, 1)},
		{"basic header value", strings.Replace(base, `"Bearer abc.def.ghi"`, `"Basic dXNlcjpwYXNz"`, 1)},
		{"extra header", strings.Replace(base, `"headers": {"Proxy-Authorization": "Bearer abc.def.ghi"}`, `"headers": {"Proxy-Authorization": "Bearer abc.def.ghi", "X-Test": "1"}`, 1)},
		{"header plus username", strings.Replace(base, `"headers": {"Proxy-Authorization": "Bearer abc.def.ghi"}`, `"headers": {"Proxy-Authorization": "Bearer abc.def.ghi"}, "username": "u"`, 1)},
		{"whitespace token", strings.Replace(base, `"Bearer abc.def.ghi"`, `"Bearer abc def"`, 1)},
	}
	for _, tc := range cases {
		if err := ValidateServiceConfig(tc.cfg); err == nil {
			t.Errorf("case %q: expected policy rejection, got nil", tc.name)
		}
	}
}

func TestRedactProbeErrorRedactsBearer(t *testing.T) {
	got := redactProbeError(assertErr("request failed with Bearer secret.jwt.value"))
	if strings.Contains(got, "secret.jwt.value") || !strings.Contains(got, "Bearer <redacted>") {
		t.Fatalf("expected bearer redaction, got %q", got)
	}
}

func TestSpecFromHTTPExtractsBearer(t *testing.T) {
	ctx, cancel := context.WithCancel(baseContext())
	defer cancel()
	cfg := strings.Replace(
		testConfigJSON("127.0.0.1", 2499, "unused", "unused", false, false),
		`"username": "unused", "password": "unused"`,
		`"headers": {"Proxy-Authorization": "Bearer pass.jwt.token"}`,
		1,
	)
	options, err := parseConfig(ctx, cfg)
	if err != nil {
		t.Fatal(err)
	}
	spec := extractProxySpec(options)
	if spec == nil || spec.bearerToken != "pass.jwt.token" || spec.username != "" {
		t.Fatalf("expected bearer token extracted into proxySpec, got %+v", spec)
	}
}

type assertErr string

func (e assertErr) Error() string { return string(e) }
