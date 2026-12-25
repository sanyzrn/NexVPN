//go:build !windows

package main

import "errors"

func relayViaInstalledService() (handled bool, exitCode int) {
	return false, 0
}

func runServiceMain() error {
	return errors.New("windows service mode is only supported on Windows")
}

func installWindowsService() error {
	return errors.New("windows service install is only supported on Windows")
}

func uninstallWindowsService() error {
	return errors.New("windows service uninstall is only supported on Windows")
}
