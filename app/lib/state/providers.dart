import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../core/config/singbox_config_builder.dart';
import '../core/domain/tunnel_engine.dart';
import '../core/domain/vpn_provider.dart';
import '../core/logging/redacted_logger.dart';
import '../core/storage/secure_credential_store.dart';
import '../engine/android_tunnel_engine.dart';
import '../engine/latency_service.dart';
import '../engine/windows_tunnel_engine.dart';
import '../providers/windscribe/windscribe_api_client.dart';
import '../providers/windscribe/windscribe_provider.dart';

final loggerProvider = Provider<RedactedLogger>((ref) => RedactedLogger());

final credentialStoreProvider = Provider<CredentialStore>(
  (ref) => SecureCredentialStore(),
);

final apiClientProvider = Provider<WindscribeApiClient>(
  (ref) => WindscribeApiClient(logger: ref.watch(loggerProvider)),
);

final vpnProviderProvider = Provider<VpnProvider>(
  (ref) => WindscribeProvider(
    client: ref.watch(apiClientProvider),
    store: ref.watch(credentialStoreProvider),
    logger: ref.watch(loggerProvider),
  ),
);

final configBuilderProvider = Provider<SingboxConfigBuilder>(
  (ref) => SingboxConfigBuilder(),
);

TunnelEngine createDefaultTunnelEngine(RedactedLogger logger) {
  if (Platform.isWindows) {
    return WindowsTunnelEngine(logger: logger);
  }
  return AndroidTunnelEngine(logger: logger);
}

final tunnelEngineProvider = Provider<TunnelEngine>((ref) {
  final engine = createDefaultTunnelEngine(ref.watch(loggerProvider));
  ref.onDispose(() {
    if (engine is WindowsTunnelEngine) {
      engine.dispose();
    } else if (engine is AndroidTunnelEngine) {
      engine.dispose();
    }
  });
  return engine;
});

final latencyProberProvider = Provider<HostLatencyProber>(
  (ref) => PlatformHostLatencyProber(logger: ref.watch(loggerProvider)),
);

final appVersionProvider = FutureProvider<String>((ref) async {
  try {
    final info = await PackageInfo.fromPlatform();
    return info.version;
  } catch (_) {
    return '0.2.1';
  }
});
