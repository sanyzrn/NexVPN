import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/domain/server_node.dart';
import '../core/domain/tunnel_engine.dart';
import '../engine/tunnel_controller.dart';
import 'auth_controller.dart';
import 'providers.dart';

class TunnelNotifier extends Notifier<TunnelSnapshot> {
  late TunnelController controller;
  bool _disposed = false;

  @override
  TunnelSnapshot build() {
    controller = TunnelController(
      provider: ref.watch(vpnProviderProvider),
      engine: ref.watch(tunnelEngineProvider),
      store: ref.watch(credentialStoreProvider),
      configBuilder: ref.watch(configBuilderProvider),
      logger: ref.watch(loggerProvider),
    );
    controller.onChanged = () {
      if (!_disposed) state = controller.snapshot;
    };
    ref.onDispose(() {
      _disposed = true;
      controller.dispose();
    });
    return controller.snapshot;
  }

  Future<void> connect(ServerNode node, {List<ServerNode> siblings = const <ServerNode>[]}) async {
    final session = ref.read(authProvider).session;
    if (session == null) return;
    await controller.connect(session: session, node: node, siblings: siblings);
  }

  Future<void> disconnect() => controller.disconnect();

  Future<void> reset() => controller.reset();

  Future<ProbeResult?> probeNow({bool detailed = true}) =>
      controller.probeNow(detailed: detailed);
}

final tunnelProvider = NotifierProvider<TunnelNotifier, TunnelSnapshot>(
  TunnelNotifier.new,
);

/// Server list for the signed-in session.
final serversProvider = FutureProvider<List<ServerNode>>((ref) async {
  final session = ref.watch(authProvider.select((s) => s.session));
  if (session == null) return const <ServerNode>[];
  return ref.watch(vpnProviderProvider).fetchServers(session);
});
