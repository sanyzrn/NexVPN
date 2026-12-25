//go:build !windows

package tunaddr

import "net/netip"

func collectRoutePrefixes() ([]netip.Prefix, error) {
	return nil, nil
}
