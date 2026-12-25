package runner

import (
	"bufio"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/base64"
	"encoding/pem"
	"fmt"
	"math/big"
	"net"
	"net/http"
	"os"
	"testing"
	"time"
)

func testConfigJSON(proxyHost string, proxyPort int, username, password string, insecure bool, withTun bool) string {
	inbounds := "[]"
	if withTun {
		inbounds = `[{"type":"tun","tag":"tun-in","address":["172.19.0.1/30"],"mtu":1400,"auto_route":true,"strict_route":true,"stack":"gvisor"}]`
	}
	insecureField := ""
	if insecure {
		insecureField = `,"insecure":true`
	}
	return fmt.Sprintf(`{
  "log": {"level": "warn", "timestamp": true},
  "dns": {
    "servers": [
      {"tag": "remote-dns", "type": "https", "server": "1.1.1.1", "detour": "proxy"},
      {"tag": "local-dns", "type": "https", "server": "1.1.1.1"}
    ],
    "rules": [{"domain": ["api.windscribe.com", "assets.windscribe.com", "localhost"], "server": "local-dns"}],
    "final": "remote-dns",
    "strategy": "ipv4_only"
  },
  "inbounds": %s,
  "outbounds": [
    {"type": "http", "tag": "proxy", "server": %q, "server_port": %d, "username": %q, "password": %q, "domain_resolver": "local-dns",
     "tls": {"enabled": true, "server_name": "localhost"%s}},
    {"type": "direct", "tag": "direct"}
  ],
  "route": {
    "rules": [
      {"action": "sniff"},
      {"protocol": "dns", "action": "hijack-dns"},
      {"network": "udp", "action": "reject"},
      {"ip_is_private": true, "outbound": "direct"},
      {"domain": ["api.windscribe.com", "assets.windscribe.com"], "outbound": "direct"}
    ],
    "final": "proxy",
    "auto_detect_interface": true
  }
}`, inbounds, proxyHost, proxyPort, username, password, insecureField)
}

func TestValidateConfigAcceptsGeneratedConfig(t *testing.T) {
	config := testConfigJSON("proxy.example.com", 443, "user", "pass", false, true)
	if err := ValidateConfig(config); err != nil {
		t.Fatalf("expected generated config to validate, got: %v", err)
	}
}

func TestValidateConfigRejectsMalformedConfig(t *testing.T) {
	if err := ValidateConfig(`{"outbounds": [`); err == nil {
		t.Fatal("expected malformed JSON to be rejected")
	}
	if err := ValidateConfig(`{"outbounds": [{"type": "unknown-protocol", "tag": "x"}]}`); err == nil {
		t.Fatal("expected unknown outbound type to be rejected")
	}
}

// generateTestPKI creates a CA and a leaf certificate for "target.invalid".
func generateTestPKI(t *testing.T) (caPEM []byte, leaf tls.Certificate, caPool *x509.CertPool) {
	t.Helper()
	caKey, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	caTemplate := &x509.Certificate{
		SerialNumber:          big.NewInt(1),
		Subject:               pkix.Name{CommonName: "NexVPN Test CA"},
		NotBefore:             time.Now().Add(-time.Hour),
		NotAfter:              time.Now().Add(time.Hour),
		KeyUsage:              x509.KeyUsageCertSign | x509.KeyUsageDigitalSignature,
		BasicConstraintsValid: true,
		IsCA:                  true,
	}
	caDER, err := x509.CreateCertificate(rand.Reader, caTemplate, caTemplate, &caKey.PublicKey, caKey)
	if err != nil {
		t.Fatal(err)
	}
	caCert, err := x509.ParseCertificate(caDER)
	if err != nil {
		t.Fatal(err)
	}
	leafKey, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	leafTemplate := &x509.Certificate{
		SerialNumber: big.NewInt(2),
		Subject:      pkix.Name{CommonName: "target.invalid"},
		DNSNames:     []string{"target.invalid", "localhost"},
		IPAddresses:  []net.IP{net.ParseIP("127.0.0.1")},
		NotBefore:    time.Now().Add(-time.Hour),
		NotAfter:     time.Now().Add(time.Hour),
		KeyUsage:     x509.KeyUsageDigitalSignature,
		ExtKeyUsage:  []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
	}
	leafDER, err := x509.CreateCertificate(rand.Reader, leafTemplate, caCert, &leafKey.PublicKey, caKey)
	if err != nil {
		t.Fatal(err)
	}
	caPEM = pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: caDER})
	leafPEM := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: leafDER})
	leafKeyDER, err := x509.MarshalECPrivateKey(leafKey)
	if err != nil {
		t.Fatal(err)
	}
	keyPEM := pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: leafKeyDER})
	leafCert, err := tls.X509KeyPair(leafPEM, keyPEM)
	if err != nil {
		t.Fatal(err)
	}
	caPool = x509.NewCertPool()
	caPool.AppendCertsFromPEM(caPEM)
	return caPEM, leafCert, caPool
}

// generateProxyCert creates a self-signed certificate for the local proxy.
func generateProxyCert(t *testing.T) tls.Certificate {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	template := &x509.Certificate{
		SerialNumber: big.NewInt(3),
		Subject:      pkix.Name{CommonName: "localhost"},
		DNSNames:     []string{"localhost"},
		IPAddresses:  []net.IP{net.ParseIP("127.0.0.1")},
		NotBefore:    time.Now().Add(-time.Hour),
		NotAfter:     time.Now().Add(time.Hour),
		KeyUsage:     x509.KeyUsageDigitalSignature,
		ExtKeyUsage:  []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
	}
	der, err := x509.CreateCertificate(rand.Reader, template, template, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	certPEM := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})
	keyDER, err := x509.MarshalECPrivateKey(key)
	if err != nil {
		t.Fatal(err)
	}
	keyPEM := pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: keyDER})
	cert, err := tls.X509KeyPair(certPEM, keyPEM)
	if err != nil {
		t.Fatal(err)
	}
	return cert
}

// startTestConnectProxy starts a local TLS HTTPS CONNECT proxy that expects
// Basic auth. On valid auth it answers 200 and then serves a TLS connection
// with the target leaf certificate and a 200 response to the probe's HEAD.
func startTestConnectProxy(t *testing.T, username, password string, targetCert tls.Certificate) (int, func()) {
	t.Helper()
	proxyCert := generateProxyCert(t)
	listener, err := tls.Listen("tcp", "127.0.0.1:0", &tls.Config{Certificates: []tls.Certificate{proxyCert}})
	if err != nil {
		t.Fatal(err)
	}
	expectedAuth := "Basic " + base64.StdEncoding.EncodeToString([]byte(username+":"+password))
	go func() {
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			go func(conn net.Conn) {
				defer conn.Close()
				reader := bufio.NewReader(conn)
				req, err := http.ReadRequest(reader)
				if err != nil || req.Method != http.MethodConnect {
					return
				}
				if req.Header.Get("Proxy-Authorization") != expectedAuth {
					_, _ = conn.Write([]byte("HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic realm=\"test\"\r\nContent-Length: 0\r\n\r\n"))
					return
				}
				_, _ = conn.Write([]byte("HTTP/1.1 200 Connection Established\r\n\r\n"))
				targetTLS := tls.Server(conn, &tls.Config{Certificates: []tls.Certificate{targetCert}})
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
	addr := listener.Addr().(*net.TCPAddr)
	return addr.Port, func() { _ = listener.Close() }
}

func TestProbeProxyOKAndAuthRequired(t *testing.T) {
	caPEM, leafCert, caPool := generateTestPKI(t)
	_ = caPEM
	prev := probeRootCAs
	probeRootCAs = caPool
	defer func() { probeRootCAs = prev }()

	port, closeProxy := startTestConnectProxy(t, "good", "secret", leafCert)
	defer closeProxy()

	// Valid credentials: probe must succeed through the proxy outbound.
	goodConfig := testConfigJSON("127.0.0.1", port, "good", "secret", true, false)
	r := NewRunner()
	if err := r.Start(goodConfig); err != nil {
		t.Fatalf("start runner: %v", err)
	}
	result := r.ProbeProxy(context.Background(), "target.invalid:443", 5*time.Second)
	if result.Status != ProbeOK || !result.OK {
		t.Fatalf("expected ok probe, got %+v", result)
	}
	if result.RTTMs < 0 {
		t.Fatalf("expected non-negative RTT, got %d", result.RTTMs)
	}
	if !result.RTTIsWarm || result.WarmRTTMs == nil {
		t.Fatalf("expected warm RTT from keep-alive probe, got %+v", result)
	}

	detailed := r.ProbeProxyDetailed(context.Background(), "target.invalid:443", 5*time.Second)
	if detailed.Status != ProbeOK || !detailed.OK {
		t.Fatalf("expected ok detailed probe, got %+v", detailed)
	}
	if detailed.DNSMs == nil || detailed.TCPMs == nil || detailed.ProxyTLSMs == nil || detailed.ProxyAuthMs == nil || detailed.WarmRTTMs == nil {
		t.Fatalf("expected all phase timings to be populated, got %+v", detailed)
	}
	if !detailed.RTTIsWarm || detailed.TotalMs < 0 || detailed.EstablishMs < 0 {
		t.Fatalf("unexpected detailed timing summary: %+v", detailed)
	}
	_ = r.Stop()

	// Wrong credentials: the proxy answers 407 -> proxy_auth_required.
	badConfig := testConfigJSON("127.0.0.1", port, "good", "wrong", true, false)
	r2 := NewRunner()
	if err := r2.Start(badConfig); err != nil {
		t.Fatalf("start runner with wrong creds: %v", err)
	}
	result = r2.ProbeProxy(context.Background(), "target.invalid:443", 5*time.Second)
	if result.Status != ProbeProxyAuthRequired || result.OK {
		t.Fatalf("expected proxy_auth_required, got %+v", result)
	}
	detailedBad := r2.ProbeProxyDetailed(context.Background(), "target.invalid:443", 5*time.Second)
	if detailedBad.Status != ProbeProxyAuthRequired || detailedBad.OK {
		t.Fatalf("expected detailed proxy_auth_required, got %+v", detailedBad)
	}
	_ = r2.Stop()
}

func TestProbeProxyTimeout(t *testing.T) {
	if testing.Short() {
		t.Skip("skipping timeout test in short mode")
	}
	// Port that nothing listens on, with wrong credentials and a closed proxy.
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	port := listener.Addr().(*net.TCPAddr).Port
	_ = listener.Close()
	config := testConfigJSON("127.0.0.1", port, "u", "p", true, false)
	r := NewRunner()
	if err := r.Start(config); err != nil {
		t.Fatalf("start runner: %v", err)
	}
	defer r.Stop()
	result := r.ProbeProxy(context.Background(), "target.invalid:443", 1500*time.Millisecond)
	if result.OK || result.Status != ProbeConnectFailed && result.Status != ProbeTimeout {
		t.Fatalf("expected connect failure, got %+v", result)
	}
}

func TestMain(m *testing.M) {
	os.Exit(m.Run())
}
