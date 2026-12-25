//go:build windows

package main

import (
	"errors"

	"golang.org/x/sys/windows"
)

func isElevated() bool {
	var token windows.Token
	if err := windows.OpenProcessToken(windows.CurrentProcess(), windows.TOKEN_QUERY, &token); err != nil {
		return false
	}
	defer token.Close()
	return token.IsElevated()
}

// relaunchElevated is a placeholder: when stdio is redirected we cannot show
// a UAC prompt and keep the pipes. The GUI reports admin_required, and the
// user starts the core from an elevated shell (see README checklist). A
// service-based helper is planned for Milestone 4.
func relaunchElevated() error {
	return errors.New("start singbox-core from an Administrator shell or run NexVPN as Administrator")
}
