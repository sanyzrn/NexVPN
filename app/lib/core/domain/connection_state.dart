/// Finite connection states exposed by [TunnelController].
enum TunnelState {
  disconnected,
  connecting,
  connected,
  switching,
  reconnecting,
  disconnecting,
  error,
}

/// Granular engine phase shown to the user so UI status always matches real
/// engine activity.
enum TunnelPhase {
  idle,
  resolving,
  startingCore,
  verifyingPath,
  findingHealthyServer,
  switchingServer,
  autoSwitching,
  cancelling,
}
