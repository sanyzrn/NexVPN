import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexvpn/app.dart';
import 'package:nexvpn/core/domain/app_error.dart';
import 'package:nexvpn/core/domain/server_node.dart';
import 'package:nexvpn/core/domain/tunnel_engine.dart';
import 'package:nexvpn/core/domain/vpn_provider.dart';
import 'package:nexvpn/core/storage/secure_credential_store.dart';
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
  Future<LoginResult> startLogin({required String username, required String password}) async {
    throw const AppError(AppErrorCode.invalidCredentials);
  }
}

class _TwoFactorProvider extends FakeVpnProvider {
  int sessionCalls = 0;
  String? lastCode;


  @override
  Future<LoginResult> startLogin({required String username, required String password}) async {
    return const LoginResult(outcome: LoginOutcome.requiresTwoFactor, secureToken: 'tok-2fa');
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
      secureToken: 'tok-2fa',
      error: AppError(AppErrorCode.twoFactorInvalid),
    );
  }
}

class _CaptchaProvider extends FakeVpnProvider {
  int? solution;
  CaptchaTrail? trail;

  @override
  Future<LoginResult> startLogin({required String username, required String password}) async {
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

Future<void> pumpApp(
  WidgetTester tester, {
  required VpnProvider provider,
  required CredentialStore store,
  required FakeTunnelEngine engine,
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
      ],
      child: const NexVpnApp(),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('English sign in is LTR and signs in to the compact shell', (tester) async {
    final provider = FakeVpnProvider(nodes: <ServerNode>[testNode()]);
    await pumpApp(
      tester,
      provider: provider,
      store: InMemoryCredentialStore(),
      engine: FakeTunnelEngine(),
    );

    expect(find.text('Welcome back'), findsOneWidget);
    final directionality = tester.widget<Directionality>(
      find.ancestor(of: find.text('Welcome back'), matching: find.byType(Directionality)).first,
    );
    expect(directionality.textDirection, TextDirection.ltr);

    await tester.enterText(find.byKey(const Key('usernameField')), 'tester');
    await tester.enterText(find.byKey(const Key('passwordField')), 'secret');
    await tester.tap(find.byKey(const Key('signInButton')));
    await tester.pumpAndSettle();

    expect(find.text('Not connected'), findsWidgets);
    expect(find.text('Connect'), findsWidgets);
  });

  testWidgets('invalid credentials show a localized error banner', (tester) async {
    await pumpApp(
      tester,
      provider: _ErrorProvider(),
      store: InMemoryCredentialStore(),
      engine: FakeTunnelEngine(),
    );
    await tester.enterText(find.byKey(const Key('usernameField')), 'tester');
    await tester.enterText(find.byKey(const Key('passwordField')), 'wrong');
    await tester.tap(find.byKey(const Key('signInButton')));
    await tester.pumpAndSettle();

    expect(find.text('Invalid username or password.'), findsOneWidget);
    expect(find.text('Welcome back'), findsOneWidget);
  });

  testWidgets('2FA prompt keeps credentials and accepts a valid code', (tester) async {
    final provider = _TwoFactorProvider();
    await pumpApp(
      tester,
      provider: provider,
      store: InMemoryCredentialStore(),
      engine: FakeTunnelEngine(),
    );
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
    expect(find.text('Not connected'), findsWidgets);
  });

  testWidgets('captcha needs a real user drag and cancel returns to sign in', (tester) async {
    final provider = _CaptchaProvider();
    await pumpApp(
      tester,
      provider: provider,
      store: InMemoryCredentialStore(),
      engine: FakeTunnelEngine(),
    );
    // Trigger captcha stage directly through a shorter first step.
    await tester.enterText(find.byKey(const Key('usernameField')), 'tester');
    await tester.enterText(find.byKey(const Key('passwordField')), 'secret');
    await tester.tap(find.byKey(const Key('signInButton')));
    await tester.pumpAndSettle();

    expect(find.text('Verify you are human'), findsOneWidget);
    // Verify is disabled before any drag.
    await tester.tap(find.text('Verify and sign in'));
    await tester.pumpAndSettle();
    expect(provider.solution, isNull);

    // Cancel returns to the normal form.
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Verify you are human'), findsNothing);
    expect(find.byKey(const Key('signInButton')), findsOneWidget);

    // Start again and drag the slider to solve the user-operated challenge.
    await tester.enterText(find.byKey(const Key('usernameField')), 'tester');
    await tester.enterText(find.byKey(const Key('passwordField')), 'secret');
    await tester.tap(find.byKey(const Key('signInButton')));
    await tester.pumpAndSettle();
    await tester.drag(find.byKey(const Key('captchaTrack')), const Offset(80, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Verify and sign in'));
    await tester.pumpAndSettle();

    expect(provider.solution, isNotNull);
    expect(provider.solution, greaterThan(0));
    expect(provider.trail, isNotNull);
    expect(provider.trail!.x, isNotEmpty);
    expect(provider.trail!.x.length, provider.trail!.y.length);
    expect(find.text('Not connected'), findsWidgets);
  });

  testWidgets('persian locale renders RTL', (tester) async {
    await pumpApp(
      tester,
      provider: FakeVpnProvider(),
      store: InMemoryCredentialStore(),
      engine: FakeTunnelEngine(),
      prefs: <String, Object>{'language': 'fa'},
    );
    expect(find.text('خوش آمدید'), findsOneWidget);
    final directionality = tester.widget<Directionality>(
      find.ancestor(of: find.text('خوش آمدید'), matching: find.byType(Directionality)).first,
    );
    expect(directionality.textDirection, TextDirection.rtl);
  });

  testWidgets('theme and language selectors update the app', (tester) async {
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
    expect(find.text('Connected'), findsNothing);

    // Connect through the orb with the fake engine.
    // Use bounded pumps because the connected orb rotates its dashed ring continuously.
    await tester.tap(find.byKey(const Key('powerOrb')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Connected'), findsWidgets);

    // Switch to Settings and change theme to dark.
    await tester.tap(find.text('Settings'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('Dark'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app.themeMode, ThemeMode.dark);
    expect(Theme.of(tester.element(find.text('Settings').last)).brightness, Brightness.dark);

    // Switch language to Persian; the settings title becomes Persian and RTL.
    await tester.tap(find.text('فارسی'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('تنظیمات'), findsWidgets);
  });
}
