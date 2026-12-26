package runner

import (
	"encoding/json"
	"errors"
	"fmt"
	"strings"
)

// MaxServiceConfigBytes caps IPC config payloads accepted by the privileged
// Windows service to prevent memory abuse.
const MaxServiceConfigBytes = 256 * 1024

var allowedDNSServers = map[string]bool{
	"1.1.1.1": true,
	"1.0.0.1": true,
	"8.8.8.8": true,
	"9.9.9.9": true,
}

func isAllowedHTTPProxyPort(port int) bool {
	return port == 443 || port == 9443 || port == 2499
}

func isAllowedBearerHeaderValue(value string) bool {
	const prefix = "Bearer "
	if len(value) <= len(prefix) || !strings.EqualFold(value[:len(prefix)], prefix) {
		return false
	}
	token := strings.TrimSpace(value[len(prefix):])
	if token == "" || len(token) > 8192 {
		return false
	}
	for _, r := range token {
		if r <= 0x20 || r >= 0x7f {
			return false
		}
	}
	return true
}

// ValidateServiceConfig enforces a narrow security policy on sing-box configs
// received by the privileged Windows service before touching WinTUN or routes.
// It rejects file output paths, experimental APIs/caches, non-TUN inbounds,
// arbitrary outbound types/ports, and insecure TLS settings.
func ValidateServiceConfig(configJSON string) error {
	if len(configJSON) == 0 || len(configJSON) > MaxServiceConfigBytes {
		return errors.New("config size out of allowed bounds")
	}
	var doc map[string]any
	if err := json.Unmarshal([]byte(configJSON), &doc); err != nil {
		return fmt.Errorf("invalid config json: %w", err)
	}

	// Reject any experimental block (clash_api, cache_file, v2ray_api, etc.).
	if exp, exists := doc["experimental"]; exists && exp != nil {
		return errors.New("experimental config block is not permitted by service")
	}

	// Reject log file output paths so callers cannot write arbitrary files.
	if logRaw, ok := doc["log"].(map[string]any); ok {
		if output, _ := logRaw["output"].(string); strings.TrimSpace(output) != "" {
			return errors.New("log output file is not permitted by service")
		}
	}

	// Allow at most one inbound and only type "tun".
	if rawInbounds, ok := doc["inbounds"].([]any); ok {
		if len(rawInbounds) > 1 {
			return errors.New("at most one inbound is permitted")
		}
		for _, entry := range rawInbounds {
			inb, ok := entry.(map[string]any)
			if !ok {
				return errors.New("malformed inbound entry")
			}
			typ, _ := inb["type"].(string)
			if typ != "tun" {
				return fmt.Errorf("inbound type %q is not permitted", typ)
			}
		}
	}

	// Outbounds: strictly http (TLS enabled & verified, port 443/9443/2499), urltest, direct.
	rawOutbounds, ok := doc["outbounds"].([]any)
	if !ok || len(rawOutbounds) == 0 {
		return errors.New("missing outbounds")
	}
	if len(rawOutbounds) > 16 {
		return errors.New("too many outbounds")
	}
	for _, entry := range rawOutbounds {
		ob, ok := entry.(map[string]any)
		if !ok {
			return errors.New("malformed outbound entry")
		}
		typ, _ := ob["type"].(string)
		switch typ {
		case "direct":
		case "urltest":
			members, _ := ob["outbounds"].([]any)
			for _, m := range members {
				tag, _ := m.(string)
				if tag == "direct" {
					return errors.New("urltest outbound may not include direct")
				}
			}
		case "http":
			srv, _ := ob["server"].(string)
			if strings.TrimSpace(srv) == "" {
				return errors.New("http outbound missing server")
			}
			portNum, _ := ob["server_port"].(float64)
			if !isAllowedHTTPProxyPort(int(portNum)) || portNum != float64(int(portNum)) {
				return fmt.Errorf("http outbound port %v is not permitted", portNum)
			}
			hasBearer := false
			if rawHeaders, exists := ob["headers"]; exists && rawHeaders != nil {
				headers, ok := rawHeaders.(map[string]any)
				if !ok || len(headers) != 1 {
					return errors.New("http outbound headers are not permitted")
				}
				for key, rawValue := range headers {
					if !strings.EqualFold(key, "Proxy-Authorization") {
						return fmt.Errorf("http outbound header %q is not permitted", key)
					}
					value, ok := rawValue.(string)
					if !ok || !isAllowedBearerHeaderValue(value) {
						return errors.New("http outbound bearer header is invalid")
					}
					hasBearer = true
				}
				if username, _ := ob["username"].(string); username != "" {
					return errors.New("http outbound may not combine bearer header and basic auth")
				}
				if password, _ := ob["password"].(string); password != "" {
					return errors.New("http outbound may not combine bearer header and basic auth")
				}
			}
			if int(portNum) == 2499 && !hasBearer {
				return errors.New("http outbound port 2499 requires a bearer header")
			}
			tlsMap, ok := ob["tls"].(map[string]any)
			if !ok {
				return errors.New("http outbound must enable TLS")
			}
			if enabled, _ := tlsMap["enabled"].(bool); !enabled {
				return errors.New("http outbound TLS must be enabled")
			}
			if insecure, _ := tlsMap["insecure"].(bool); insecure {
				return errors.New("insecure TLS is not permitted")
			}
		default:
			return fmt.Errorf("outbound type %q is not permitted", typ)
		}
	}

	// DNS servers: strictly fakeip, local, or approved DoH resolvers.
	if dnsMap, ok := doc["dns"].(map[string]any); ok {
		if servers, ok := dnsMap["servers"].([]any); ok {
			for _, s := range servers {
				sm, ok := s.(map[string]any)
				if !ok {
					return errors.New("malformed dns server")
				}
				typ, _ := sm["type"].(string)
				switch typ {
				case "fakeip", "local":
				case "https":
					srv, _ := sm["server"].(string)
					if !allowedDNSServers[srv] {
						return fmt.Errorf("dns server %q is not permitted", srv)
					}
				default:
					return fmt.Errorf("dns transport %q is not permitted", typ)
				}
			}
		}
	}

	return ValidateConfig(configJSON)
}
