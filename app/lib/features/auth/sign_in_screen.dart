import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/error_text.dart';
import '../../l10n/generated/app_localizations.dart';
import '../../state/auth_controller.dart';
import '../../theme/app_theme.dart';
import '../../widgets/ui.dart';
import 'captcha_panel.dart';

class SignInScreen extends ConsumerStatefulWidget {
  const SignInScreen({super.key});

  @override
  ConsumerState<SignInScreen> createState() => _SignInScreenState();
}

class _SignInScreenState extends ConsumerState<SignInScreen> {
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  final _twoFactorController = TextEditingController();
  bool _obscurePassword = true;

  @override
  void dispose() {
    _usernameController.dispose();
    _passwordController.dispose();
    _twoFactorController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final auth = ref.read(authProvider);
    final notifier = ref.read(authProvider.notifier);
    if (auth.requiresTwoFactor) {
      await notifier.submitTwoFactor(_twoFactorController.text);
      return;
    }
    final username = _usernameController.text.trim();
    final password = _passwordController.text;
    if (username.isEmpty || password.isEmpty) return;
    FocusScope.of(context).unfocus();
    await notifier.signIn(username, password);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = context.colors;
    final auth = ref.watch(authProvider);
    final lockedFields = auth.busy || auth.requiresTwoFactor || auth.requiresCaptcha;

    return Scaffold(
      backgroundColor: c.canvasBg,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 404),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 28,
                        height: 28,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: c.surfaceMuted,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: c.border),
                        ),
                        child: Icon(Icons.bolt, size: 17, color: c.accent),
                      ),
                      const SizedBox(width: 9),
                      Text(
                        l.appTitle,
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: c.text),
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  Text(
                    l.signInTitle,
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, letterSpacing: -0.3, color: c.text),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    l.signInSubtitle,
                    style: TextStyle(fontSize: 12.5, color: c.textSecondary),
                  ),
                  const SizedBox(height: 18),
                  if (auth.error != null) ...[
                    ErrorBanner(message: localizeAppError(l, auth.error!.code)),
                    const SizedBox(height: 12),
                  ],
                  Text(l.usernameLabel, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500, color: c.textSecondary)),
                  const SizedBox(height: 5),
                  TextField(
                    key: const Key('usernameField'),
                    controller: _usernameController,
                    enabled: !lockedFields,
                    textInputAction: TextInputAction.next,
                    autocorrect: false,
                    style: const TextStyle(fontSize: 12.5),
                    decoration: InputDecoration(hintText: l.usernameHint),
                  ),
                  const SizedBox(height: 12),
                  Text(l.passwordLabel, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500, color: c.textSecondary)),
                  const SizedBox(height: 5),
                  TextField(
                    key: const Key('passwordField'),
                    controller: _passwordController,
                    enabled: !lockedFields,
                    obscureText: _obscurePassword,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => _submit(),
                    style: const TextStyle(fontSize: 12.5),
                    decoration: InputDecoration(
                      hintText: l.passwordHint,
                      suffixIcon: IconButton(
                        onPressed: () => setState(() => _obscurePassword = !_obscurePassword),
                        icon: Icon(
                          _obscurePassword ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                          size: 16,
                          color: c.textMuted,
                        ),
                      ),
                    ),
                  ),
                  if (auth.requiresTwoFactor) ...[
                    const SizedBox(height: 12),
                    Text(
                      l.twoFactorLabel,
                      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500, color: c.textSecondary),
                    ),
                    const SizedBox(height: 5),
                    TextField(
                      key: const Key('twoFactorField'),
                      controller: _twoFactorController,
                      enabled: !auth.busy,
                      autofocus: true,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(8)],
                      onSubmitted: (_) => _submit(),
                      style: const TextStyle(fontSize: 13, letterSpacing: 1.5),
                      decoration: InputDecoration(hintText: l.twoFactorHint),
                    ),
                    const SizedBox(height: 5),
                    Text(l.twoFactorHelp, style: TextStyle(fontSize: 11, color: c.textMuted)),
                  ],
                  const SizedBox(height: 16),
                  if (auth.requiresCaptcha && auth.captcha != null)
                    CaptchaPanel(
                      key: ValueKey<String>('captcha-${auth.secureToken ?? ''}'),
                      challenge: auth.captcha!,
                      busy: auth.busy,
                      onVerify: (solution, trail) {
                        ref.read(authProvider.notifier).submitCaptcha(solution, trail);
                      },
                      onCancel: () => ref.read(authProvider.notifier).cancelChallenge(),
                    )
                  else ...[
                    PrimaryButton(
                      key: const Key('signInButton'),
                      label: auth.busy
                          ? l.signingIn
                          : (auth.requiresTwoFactor ? l.twoFactorLabel : l.signInButton),
                      onPressed: auth.busy ? null : _submit,
                    ),
                    if (auth.requiresTwoFactor) ...[
                      const SizedBox(height: 8),
                      Center(
                        child: TextButton(
                          onPressed: auth.busy ? null : () => ref.read(authProvider.notifier).cancelChallenge(),
                          child: Text(
                            l.cancel,
                            style: TextStyle(fontSize: 12, color: c.textSecondary),
                          ),
                        ),
                      ),
                    ],
                  ],
                  const SizedBox(height: 20),
                  Divider(color: c.border, height: 1),
                  const SizedBox(height: 12),
                  Text(l.unofficialNote, style: TextStyle(fontSize: 11, color: c.textMuted)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
