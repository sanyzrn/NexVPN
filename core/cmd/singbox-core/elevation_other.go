//go:build !windows

package main

import (
	"errors"
	"io"
)

func isElevated() bool { return true }

func flushDNSCache() {}

func openPipeClient(_ string) (io.ReadWriteCloser, error) {
	return nil, errors.New("named pipes are only supported on Windows")
}

func launchElevatedRelay() int { return 0 }
