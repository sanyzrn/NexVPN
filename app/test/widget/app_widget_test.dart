import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexvpn/app.dart';
import 'package:nexvpn/core/domain/app_error.dart';
import 'package:nexvpn/core/domain/server_node.dart';
import 'package:nexvpn/core/domain/tunnel_engine.dart';
import 'package:nexvpn/core/domain/vpn_provider.dart';
import 'package:nexvpn/core/storage/secure_credential_store.dart';
import 'package:nexvpn/engine/latency_service.dart';
import 'package:nexvpn/l10n/generated/app_localizations.dart';
import 'package:nexvpn/state/providers.dart';
import 'package:nexvpn/state/settings_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fakes.dart';

ServerNode testNode() => const ServerNode(
      dcId: 1,
      city: 'Frankfurt',
      nick: 'fra',
      countryCode: 'DE',
      countryName: 'Germany',
      hostname: 'fra1.example.com',
      weight: 5,
      health: 2,
      isPro: false,
      locked: false,
    );

class _ErrorProvider extends FakeVpnProvider {
  @override
  Future<LoginResult> startLogin({
    required String username,
    required String password,
    String? twoFactorCode,
  }) async {
    throw const AppError(AppErrorCode.invalidCredentials);
  }
}

class _TwoFactorProvider extends FakeVpnProvider {
  int sessionCalls = 0;
  String? lastCode;

  @override
  Future<LoginResult> startLogin({
    required String username,
    required String password,
    String? twoFactorCode,
  }) async {
    if (twoFactorCode != null) {
      return createSession(
        username: username,
        password: password,
        secureToken: 'tok-2fa-fresh',
        twoFactorCode: twoFactorCode,
      );
    }
    return const LoginResult(outcome: LoginOutcome.requiresTwoFactor, secureToken: null);
  }

  @override
  Future<LoginResult> createSession({
    required String username,
    required String password,
    String? secureToken,
    String? twoFactorCode,
    int? captchaSolution,
    CaptchaTrail? captchaTrail,
  }) async {
    sessionCalls++;
    lastCode = twoFactorCode;
    if (twoFactorCode == '123456') {
      return LoginResult(outcome: LoginOutcome.authenticated, session: session);
    }
    return const LoginResult(
      outcome: LoginOutcome.requiresTwoFactor,
      secureToken: null,
      error: AppError(AppErrorCode.twoFactorInvalid),
    );
  }
}

class _CaptchaProvider extends FakeVpnProvider {
  int? solution;
  CaptchaTrail? trail;

  @override
  Future<LoginResult> startLogin({
    required String username,
    required String password,
    String? twoFactorCode,
  }) async {
    return const LoginResult(
      outcome: LoginOutcome.requiresCaptcha,
      captcha: CaptchaChallenge(background: null, slider: null, top: 40),
      secureToken: 'tok-captcha',
    );
  }

  @override
  Future<LoginResult> createSession({
    required String username,
    required String password,
    String? secureToken,
    String? twoFactorCode,
    int? captchaSolution,
    CaptchaTrail? captchaTrail,
  }) async {
    solution = captchaSolution;
    trail = captchaTrail;
    return LoginResult(outcome: LoginOutcome.authenticated, session: session);
  }
}

class _CountingVpnProvider extends FakeVpnProvider {
  _CountingVpnProvider({super.nodes});
  int serverCalls = 0;

  @override
  Future<List<ServerNode>> fetchServers(AuthSession session) async {
    serverCalls++;
    return nodes;
  }
}

class _BlockingStartEngine extends FakeTunnelEngine {
  final Completer<void> startGate = Completer<void>();

  @override
  Future<void> start(String configJson, {String? probeConfigJson}) async {
    startedConfigs.add(configJson);
    await startGate.future;
  }

  @override
  Future<void> stop() async {
    await super.stop();
    if (!startGate.isCompleted) {
      startGate.completeError(const AppError(AppErrorCode.coreStartFailed, detail: 'cancelled'));
    }
  }
}

class _FakeLatencyProber implements HostLatencyProber {
  @override
  Future<List<HostLatencyEntry>> probeHosts({
    required List<String> hosts,
    required ProxyCredentials credentials,
    String targetHost = 'cp.cloudflare.com',
    int port = 443,
    int timeoutMs = 3500,
    int concurrency = 6,
    String? excludeTunIp,
    void Function(HostLatencyEntry entry)? onResult,
    bool Function()? isCancelled,
  }) async {
    final now = DateTime.now();
    final out = <HostLatencyEntry>[];
    for (final host in hosts) {
      final entry = switch (host) {
        'fra1.example.com' => HostLatencyEntry(
            host: host,
            state: HostLatencyState.reachable,
            rttMs: 65,
            measuredAt: now,
          ),
        'ro1.example.com' => HostLatencyEntry(
            host: host,
            state: HostLatencyState.reachable,
            rttMs: 280,
            measuredAt: now,
          ),
        'de1.example.com' => HostLatencyEntry(
            host: host,
            state: HostLatencyState.reachable,
            rttMs: 95,
            measuredAt: now,
          ),
        _ => HostLatencyEntry(
            host: host,
            state: HostLatencyState.unreachable,
            measuredAt: now,
          ),
      };
      out.add(entry);
      onResult?.call(entry);
    }
    return out;
  }
}

Future<void> pumpApp(
  WidgetTester tester, {
  required VpnProvider provider,
  required CredentialStore store,
  required FakeTunnelEngine engine,
  HostLatencyProber? latencyProber,
  Map<String, Object> prefs = const <String, Object>{},
}) async {
  SharedPreferences.setMockInitialValues(prefs);
  final sp = await SharedPreferences.getInstance();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(sp),
        vpnProviderProvider.overrideWithValue(provider),
        credentialStoreProvider.overrideWithValue(store),
        tunnelEngineProvider.overrideWithValue(engine),
        latencyProberProvider.overrideWithValue(latencyProber ?? _FakeLatencyProber()),
      ],
      child: const NexVpnApp(),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> openAccountInSettings(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('openAccountButton')));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('launches straight into Connect even when signed out', (tester) async {
    await pumpApp(
      tester,
      provider: FakeVpnProvider(nodes: <ServerNode>[testNode()]),
      store: InMemoryCredentialStore(),
      engine: FakeTunnelEngine(),
    );

    expect(find.text('Not connected'), findsWidgets);
    expect(find.text('Sign in to connect'), findsOneWidget);
    expect(find.byKey(const Key('openAccountButton')), findsOneWidget);

    await openAccountInSettings(tester);
    expect(find.byKey(const Key('usernameField')), findsOneWidget);
    await tester.enterText(find.byKey(const Key('usernameField')), 'tester');
    await tester.enterText(find.byKey(const Key('passwordField')), 'secret');
    await tester.tap(find.byKey(const Key('signInButton')));
    await tester.pumpAndSettle();

    expect(find.text('Sign out'), findsOneWidget);
    expect(find.text('Language'), findsNothing);
    expect(find.text('فارسی'), findsNothing);
  });

  testWidgets('invalid credentials show a localized error inside Settings Account', (tester) async {
    await pumpApp(
      tester,
      provider: _ErrorProvider(),
      store: InMemoryCredentialStore(),
      engine: FakeTunnelEngine(),
    );
    await openAccountInSettings(tester);
    await tester.enterText(find.byKey(const Key('usernameField')), 'tester');
    await tester.enterText(find.byKey(const Key('passwordField')), 'wrong');
    await tester.tap(find.byKey(const Key('signInButton')));
    await tester.pumpAndSettle();

    expect(find.text('Invalid username or password.'), findsOneWidget);
    expect(find.byKey(const Key('signInButton')), findsOneWidget);
  });

  testWidgets('2FA prompt works inside Settings Account', (tester) async {
    final provider = _TwoFactorProvider();
    await pumpApp(
      tester,
      provider: provider,
      store: InMemoryCredentialStore(),
      engine: FakeTunnelEngine(),
    );
    await openAccountInSettings(tester);
    await tester.enterText(find.byKey(const Key('usernameField')), 'tester');
    await tester.enterText(find.byKey(const Key('passwordField')), 'secret');
    await tester.tap(find.byKey(const Key('signInButton')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('twoFactorField')), findsOneWidget);
    await tester.enterText(find.byKey(const Key('twoFactorField')), '000000');
    await tester.tap(find.byKey(const Key('signInButton')));
    await tester.pumpAndSettle();
    expect(find.text('The two-factor code is not valid.'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('twoFactorField')), '123456');
    await tester.tap(find.byKey(const Key('signInButton')));
    await tester.pumpAndSettle();
    expect(provider.lastCode, '123456');
    expect(find.text('Sign out'), findsOneWidget);
  });

  testWidgets('captcha inside Settings Account needs a real drag and supports cancel', (tester) async {
    final provider = _CaptchaProvider();
    await pumpApp(
      tester,
      provider: provider,
      store: InMemoryCredentialStore(),
      engine: FakeTunnelEngine(),
    );
    await openAccountInSettings(tester);
    await tester.enterText(find.byKey(const Key('usernameField')), 'tester');
    await tester.enterText(find.byKey(const Key('passwordField')), 'secret');
    await tester.tap(find.byKey(const Key('signInButton')));
    await tester.pumpAndSettle();

    expect(find.text('Verify you are human'), findsOneWidget);
    await tester.ensureVisible(find.text('Verify and sign in'));
    await tester.tap(find.text('Verify and sign in'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(provider.solution, isNull);

    await tester.ensureVisible(find.text('Cancel'));
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Verify you are human'), findsNothing);
    expect(find.byKey(const Key('signInButton')), findsOneWidget);

    await tester.enterText(find.byKey(const Key('usernameField')), 'tester');
    await tester.enterText(find.byKey(const Key('passwordField')), 'secret');
    await tester.tap(find.byKey(const Key('signInButton')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('captchaTrack')));
    await tester.drag(find.byKey(const Key('captchaTrack')), const Offset(80, 0));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Verify and sign in'));
    await tester.tap(find.text('Verify and sign in'));
    await tester.pumpAndSettle();

    expect(provider.solution, isNotNull);
    expect(provider.solution, greaterThan(0));
    expect(provider.trail, isNotNull);
    expect(provider.trail!.x, isNotEmpty);
    expect(provider.trail!.x.length, provider.trail!.y.length);
    expect(find.text('Sign out'), findsOneWidget);
  });

  testWidgets('defaults to English LTR even when stored language preference is fa', (tester) async {
    await pumpApp(
      tester,
      provider: FakeVpnProvider(),
      store: InMemoryCredentialStore(),
      engine: FakeTunnelEngine(),
      prefs: <String, Object>{'language': 'fa'},
    );
    expect(find.text('Not connected'), findsWidgets);
    final directionality = tester.widget<Directionality>(
      find.ancestor(of: find.text('Not connected').first, matching: find.byType(Directionality)).first,
    );
    expect(directionality.textDirection, TextDirection.ltr);

    // Retained Persian localization resources remain intact for future use.
    expect(AppLocalizations.supportedLocales.any((l) => l.languageCode == 'fa'), isTrue);
  });

  testWidgets('connected session switches theme without exposing language selector', (tester) async {
    final store = InMemoryCredentialStore();
    await store.writeSessionAuthHash('session-hash-123');
    final provider = FakeVpnProvider(nodes: <ServerNode>[testNode()]);
    await pumpApp(
      tester,
      provider: provider,
      store: store,
      engine: FakeTunnelEngine(probeResults: const [
        ProbeResult(ok: true, status: ProbeStatus.ok, rttMs: 31, target: 'cp.cloudflare.com:443'),
      ]),
    );
    await tester.tap(find.byKey(const Key('connectButton')));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('Connected'), findsNothing);

    await tester.longPress(find.byKey(const Key('connectButton')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Connected'), findsWidgets);

    await tester.tap(find.text('Settings'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('Dark'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app.themeMode, ThemeMode.dark);
    expect(Theme.of(tester.element(find.text('Settings').last)).brightness, Brightness.dark);
    expect(find.text('Language'), findsNothing);
    expect(find.text('فارسی'), findsNothing);
  });

  testWidgets('servers tab displays measured latency and sorts ascending', (tester) async {
    final store = InMemoryCredentialStore();
    await store.writeSessionAuthHash('session-hash-123');
    final provider = FakeVpnProvider(nodes: const <ServerNode>[
      ServerNode(
        dcId: 1,
        city: 'Bucharest',
        nick: 'otp',
        countryCode: 'RO',
        countryName: 'Romania',
        hostname: 'ro1.example.com',
        weight: 5,
        health: 2,
        isPro: false,
        locked: false,
      ),
      ServerNode(
        dcId: 2,
        city: 'Frankfurt',
        nick: 'fra',
        countryCode: 'DE',
        countryName: 'Germany',
        hostname: 'de1.example.com',
        weight: 5,
        health: 2,
        isPro: false,
        locked: false,
      ),
    ]);
    await pumpApp(
      tester,
      provider: provider,
      store: store,
      engine: FakeTunnelEngine(),
    );

    await tester.tap(find.text('Servers'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('280 ms'), findsWidgets);
    expect(find.text('95 ms'), findsWidgets);

    final beforeRo = tester.getTopLeft(find.text('Romania')).dy;
    final beforeDe = tester.getTopLeft(find.text('Germany')).dy;
    expect(beforeRo, lessThan(beforeDe));

    await tester.tap(find.text('Latency'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Romania'), findsNothing);
    expect(find.text('Germany'), findsNothing);
    expect(find.textContaining('fra ·'), findsOneWidget);
    expect(find.textContaining('otp ·'), findsOneWidget);
    final afterRo = tester.getTopLeft(find.textContaining('otp ·')).dy;
    final afterDe = tester.getTopLeft(find.textContaining('fra ·')).dy;
    expect(afterDe, lessThan(afterRo));

    await tester.tap(find.byTooltip('Add favorite').first);
    await tester.pump();
    await tester.tap(find.byTooltip('Favorites'));
    await tester.pumpAndSettle();
    expect(find.textContaining('fra ·'), findsOneWidget);
    expect(find.textContaining('otp ·'), findsNothing);
    expect(find.byTooltip('Remove favorite'), findsOneWidget);
  });

  testWidgets('redesigned home places info at top, connect button at bottom, and exposes port/auto-switch without overflow', (tester) async {
    tester.view.physicalSize = const Size(404, 580);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final store = InMemoryCredentialStore();
    await store.writeSessionAuthHash('session-hash-123');
    await pumpApp(
      tester,
      provider: FakeVpnProvider(nodes: <ServerNode>[testNode()]),
      store: store,
      engine: FakeTunnelEngine(),
    );

    final statusTop = tester.getTopLeft(find.text('Not connected').first).dy;
    final serverTop = tester.getTopLeft(find.text('Choose a server')).dy;
    final connectTop = tester.getTopLeft(find.byKey(const Key('connectButton'))).dy;
    expect(statusTop, lessThan(connectTop));
    expect(serverTop, lessThan(connectTop));
    expect(connectTop, greaterThan(380), reason: 'connect button must stay anchored at the bottom thumb zone');

    // Expand connection details -> verify Auto / 443 / 9443 and Auto-switch 5/10/15/30/60s.
    await tester.tap(find.text('Connection details'));
    await tester.pumpAndSettle();
    expect(find.text('Auto'), findsWidgets);
    expect(find.text('443'), findsOneWidget);
    expect(find.text('9443'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const Key('homeAutoSwitchToggle')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('homeAutoSwitchToggle')));
    await tester.pumpAndSettle();
    for (final label in <String>['5s', '10s', '15s', '30s', '60s']) {
      await tester.ensureVisible(find.text(label));
      expect(find.text(label), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
  });

  for (final size in const <Size>[Size(390, 800), Size(404, 580)]) {
    testWidgets('header status pill is geometrically centered at ${size.width.toInt()}x${size.height.toInt()}', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final store = InMemoryCredentialStore();
      await store.writeSessionAuthHash('session-hash-123');
      await pumpApp(
        tester,
        provider: FakeVpnProvider(nodes: <ServerNode>[testNode()]),
        store: store,
        engine: FakeTunnelEngine(probeResults: const [
          ProbeResult(ok: true, status: ProbeStatus.ok, rttMs: 31, target: 'cp.cloudflare.com:443'),
        ]),
      );

      await tester.longPress(find.byKey(const Key('connectButton')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      final pillRect = tester.getRect(find.byKey(const Key('headerStatusPill')));
      expect(
        (pillRect.center.dx - size.width / 2).abs(),
        lessThanOrEqualTo(0.5),
        reason: 'Connected pill should sit at true horizontal center for $size',
      );
      expect(tester.takeException(), isNull);
    });
  }

  for (final size in const <Size>[Size(360, 480), Size(404, 580)]) {
    testWidgets('servers tab hides filter tabs and locked nodes, shows live best location, unifies refresh+ping, and handles staging/toggle at ${size.width.toInt()}x${size.height.toInt()}', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final store = InMemoryCredentialStore();
      await store.writeSessionAuthHash('session-hash-123');
      final provider = _CountingVpnProvider(nodes: const <ServerNode>[
        ServerNode(
          dcId: 1,
          city: 'Bucharest',
          nick: 'otp',
          countryCode: 'RO',
          countryName: 'Romania',
          hostname: 'ro1.example.com',
          weight: 5,
          health: 2,
          isPro: false,
          locked: false,
        ),
        ServerNode(
          dcId: 2,
          city: 'Frankfurt',
          nick: 'fra',
          countryCode: 'DE',
          countryName: 'Germany',
          hostname: 'de1.example.com',
          weight: 5,
          health: 2,
          isPro: false,
          locked: false,
        ),
        ServerNode(
          dcId: 3,
          city: 'Zurich',
          nick: 'zrh',
          countryCode: 'CH',
          countryName: 'Switzerland',
          hostname: 'ch1.example.com',
          weight: 5,
          health: 2,
          isPro: true,
          locked: true,
        ),
      ]);
      await pumpApp(
        tester,
        provider: provider,
        store: store,
        engine: FakeTunnelEngine(probeResults: const [
          ProbeResult(ok: true, status: ProbeStatus.ok, rttMs: 42, target: 'cp.cloudflare.com:443'),
        ]),
      );

      // Autopilot connects to fastest measured DC (Frankfurt, 95 ms).
      await tester.longPress(find.byKey(const Key('connectButton')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      await tester.tap(find.text('Servers'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      // No All/Free/Pro filter tabs and no locked Pro server.
      expect(find.text('All'), findsNothing);
      expect(find.text('Free'), findsNothing);
      expect(find.text('Pro'), findsNothing);
      expect(find.text('Switzerland'), findsNothing);
      expect(find.text('2 locations'), findsOneWidget);

      // Best location card shows fastest unlocked location name + ping.
      final bestCard = find.byKey(const Key('bestLocationCard'));
      expect(find.descendant(of: bestCard, matching: find.text('Germany · Frankfurt')), findsOneWidget);
      expect(find.descendant(of: bestCard, matching: find.text('95 ms')), findsOneWidget);

      // Unified refresh+ping button triggers refresh + sweep cleanly.
      final beforeRefreshCalls = provider.serverCalls;
      await tester.tap(find.byKey(const Key('refreshAndPingButton')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(provider.serverCalls, greaterThan(beforeRefreshCalls));

      // Default-expanded first country (Romania) collapses and re-expands cleanly.
      expect(find.text('Bucharest'), findsOneWidget);
      await tester.tap(find.text('Romania'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Bucharest'), findsNothing);
      await tester.tap(find.text('Romania'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Bucharest'), findsOneWidget);

      // Tapping non-active Bucharest stages Switch server without overflow; dismiss clears it.
      await tester.tap(find.text('Bucharest'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Switch server'), findsOneWidget);

      await tester.tap(find.byTooltip('Cancel'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Switch server'), findsNothing);

      // Expand Germany, tap already-connected Frankfurt -> does NOT stage "Switch server".
      await tester.ensureVisible(find.text('Germany'));
      await tester.tap(find.text('Germany'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.ensureVisible(find.text('Frankfurt'));
      await tester.tap(find.text('Frankfurt'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Switch server'), findsNothing);

      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('provider selector switches the account form to Firefox IP Protection', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          credentialStoreProvider.overrideWithValue(InMemoryCredentialStore()),
          tunnelEngineProvider.overrideWithValue(FakeTunnelEngine()),
          latencyProberProvider.overrideWithValue(_FakeLatencyProber()),
        ],
        child: const NexVpnApp(),
      ),
    );
    await tester.pumpAndSettle();
    await openAccountInSettings(tester);
    expect(find.byKey(const Key('providerSegmented')), findsOneWidget);
    expect(find.text('Sign in with your Windscribe account.'), findsOneWidget);

    await tester.tap(find.text('Firefox IP Protection'));
    await tester.pumpAndSettle();
    expect(find.text('Sign in with your Mozilla account.'), findsOneWidget);
    expect(find.text('Email'), findsOneWidget);
    expect(find.text('Unofficial client. Not affiliated with Mozilla or Firefox.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Cancel button cancels an in-flight manual connect despite pending connect action', (tester) async {
    final store = InMemoryCredentialStore();
    await store.writeSessionAuthHash('session-hash-123');
    final engine = _BlockingStartEngine();
    await pumpApp(
      tester,
      provider: FakeVpnProvider(nodes: <ServerNode>[testNode()]),
      store: store,
      engine: engine,
    );

    await tester.longPress(find.byKey(const Key('connectButton')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Cancel'), findsWidgets);

    // Tapping Cancel MUST NOT be swallowed by ConnectView's connect lock.
    await tester.tap(find.byKey(const Key('connectButton')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(engine.stops, greaterThanOrEqualTo(1));
    expect(find.text('Not connected'), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
