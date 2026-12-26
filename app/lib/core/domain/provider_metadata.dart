/// Stable identifiers for VPN providers supported by NexVPN.
enum VpnProviderId {
  windscribe,
  firefoxIpProtection;

  String get storageId => switch (this) {
        VpnProviderId.windscribe => 'windscribe',
        VpnProviderId.firefoxIpProtection => 'firefox_ip_protection',
      };

  static VpnProviderId fromStorage(String? value) => switch (value) {
        'firefox_ip_protection' => VpnProviderId.firefoxIpProtection,
        _ => VpnProviderId.windscribe,
      };
}

/// Static provider capabilities used by the engine and minimal UI.
class ProviderMetadata {
  const ProviderMetadata({
    required this.id,
    required this.displayName,
    required this.protocolName,
    required this.supportsCaptcha,
    required this.supportsPortSelection,
  });

  final VpnProviderId id;
  final String displayName;
  final String protocolName;
  final bool supportsCaptcha;
  final bool supportsPortSelection;
}
