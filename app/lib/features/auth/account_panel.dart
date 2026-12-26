import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/domain/provider_metadata.dart';
import '../../l10n/error_text.dart';
import '../../l10n/generated/app_localizations.dart';
import '../../state/auth_controller.dart';
import '../../state/providers.dart';
import '../../state/settings_controller.dart';
import '../../state/tunnel_provider.dart';
import '../../theme/app_theme.dart';
import '../../widgets/ui.dart';
import 'captcha_panel.dart';

/// Account management panel embedded inside Settings.
///
/// Hosts Windscribe sign-in, 2FA, CAPTCHA, session-restore retry, quota
/// display, and sign-out without blocking app startup.
class AccountPanel extends ConsumerStatefulWidget {
  const AccountPanel({super.key});

  @override
  ConsumerState<AccountPanel> createState() => _AccountPanelState();
}

class _AccountPanelState extends ConsumerState<AccountPanel> {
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

  VpnProviderId? _viewing;
  bool get _secondary => _viewing != null && _viewing != ref.read(activeProviderIdProvider);
  NotifierProvider<AuthNotifier, AuthState> get _auth => _secondary ? otherAuthProvider : authProvider;

  void _selectProvider(VpnProviderId provider) {
    FocusScope.of(context).unfocus();
    _usernameController.clear();
    _passwordController.clear();
    _twoFactorController.clear();
    setState(() => _viewing = provider);
    if (ref.read(authProvider).session == null && !ref.read(authProvider).restoring &&
        !ref.read(tunnelProvider).isBusy && ref.read(tunnelProvider).activeHost == null) {
      ref.read(settingsProvider.notifier).setProvider(provider);
    }
  }

  Future<void> _submit() async {
    final auth = ref.read(_auth);
    final notifier = ref.read(_auth.notifier);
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
    final settings = ref.watch(settingsProvider);
    final auth = ref.watch(_auth);
    final metadata = ref.watch(_secondary ? otherVpnProvider : vpnProviderProvider).metadata;
    final providerSelector = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l.providerLabel,
          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: c.textSecondary),
        ),
        const SizedBox(height: 5),
        Segmented<VpnProviderId>(
          key: const Key('providerSegmented'),
          items: [
            SegItem(VpnProviderId.windscribe, l.providerWindscribe),
            SegItem(VpnProviderId.firefoxIpProtection, l.providerFirefox),
          ],
          selected: _viewing ?? settings.provider,
          onChanged: (value) {
            if (auth.busy || auth.requiresTwoFactor || auth.requiresCaptcha) return;
            _selectProvider(value);
          },
        ),
        const SizedBox(height: 10),
      ],
    );
    ref.listen<AuthState>(_auth, (prev, next) {
      if ((prev?.requiresTwoFactor == true && !next.requiresTwoFactor && !next.requiresCaptcha) ||
          (prev?.session == null && next.session != null)) {
        _twoFactorController.clear();
        _passwordController.clear();
      }
    });
    final session = auth.session;

    if (session != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          providerSelector,
          if (auth.sessionStale && auth.restoreFailed) ...[
            ErrorBanner(
              message: l.sessionOfflineNote,
              actionLabel: l.retrySession,
              onAction: () => ref.read(_auth.notifier).retryRestore(),
            ),
            const SizedBox(height: 10),
          ],
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: c.accentDim,
                  shape: BoxShape.circle,
                  border: Border.all(color: c.accentGlow),
                ),
                child: Text(
                  session.username.isEmpty ? '?' : session.username.substring(0, 1).toUpperCase(),
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.accent),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Directionality(
                            textDirection: TextDirection.ltr,
                            child: Text(
                              session.username,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.text),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        StatusBadge(
                          text: session.isPremium ? l.planPro : l.planFree,
                          foreground: session.isPremium ? c.accent : c.textSecondary,
                          background: session.isPremium ? c.accentDim : c.surfaceMuted,
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      l.sessionSecured,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 10.5, color: c.textMuted),
                    ),
                  ],
                ),
              ),
              StatusBadge(
                text: session.isActive ? l.accountStatusActive : l.accountStatusExpired,
                foreground: session.isActive ? c.success : c.warn,
                background: session.isActive ? c.successDim : c.warnDim,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Divider(color: c.border, height: 1),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SectionLabel(l.dataUsed),
                    const SizedBox(height: 2),
                    Text(
                      session.isUnlimited
                          ? l.unlimited
                          : l.quotaOf(
                              '\u2066${formatBytes(session.trafficUsed)}\u2069',
                              '\u2066${formatBytes(session.trafficMax)}\u2069',
                            ),
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: c.text,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
              SecondaryButton(
                label: l.signOut,
                icon: Icons.logout,
                onPressed: () => ref.read(_auth.notifier).signOut(),
              ),
            ],
          ),
        ],
      );
    }

    final lockedFields = auth.busy || auth.requiresTwoFactor || auth.requiresCaptcha;
    final isFirefox = metadata.id == VpnProviderId.firefoxIpProtection;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        providerSelector,
        if (auth.restoring) ...[
          Row(
            children: [
              SizedBox(
                width: 13,
                height: 13,
                child: CircularProgressIndicator(strokeWidth: 1.8, color: c.accent),
              ),
              const SizedBox(width: 8),
              Text(
                l.restoringSession,
                style: TextStyle(fontSize: 11.5, color: c.textSecondary),
              ),
            ],
          ),
          const SizedBox(height: 10),
        ],
        Text(
          isFirefox ? l.signInSubtitleFirefox : l.signInSubtitle,
          style: TextStyle(fontSize: 11.5, color: c.textSecondary),
        ),
        const SizedBox(height: 10),
        if (auth.error != null) ...[
          ErrorBanner(
            message: localizeAppError(l, auth.error!.code),
            actionLabel: auth.restoreFailed ? l.retrySession : null,
            onAction: auth.restoreFailed
                ? () => ref.read(_auth.notifier).retryRestore()
                : null,
          ),
          const SizedBox(height: 10),
        ],
        Text(
          isFirefox ? l.emailLabel : l.usernameLabel,
          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: c.textSecondary),
        ),
        const SizedBox(height: 4),
        TextField(
          key: const Key('usernameField'),
          controller: _usernameController,
          enabled: !lockedFields,
          textInputAction: TextInputAction.next,
          autocorrect: false,
          keyboardType: isFirefox ? TextInputType.emailAddress : TextInputType.text,
          style: const TextStyle(fontSize: 12.5),
          decoration: InputDecoration(hintText: isFirefox ? l.emailHint : l.usernameHint),
        ),
        const SizedBox(height: 9),
        Text(
          l.passwordLabel,
          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: c.textSecondary),
        ),
        const SizedBox(height: 4),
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
          const SizedBox(height: 9),
          Text(
            l.twoFactorLabel,
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: c.textSecondary),
          ),
          const SizedBox(height: 4),
          TextField(
            key: const Key('twoFactorField'),
            controller: _twoFactorController,
            enabled: !auth.busy,
            autofocus: true,
            autofillHints: const <String>[AutofillHints.oneTimeCode],
            keyboardType: TextInputType.number,
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(8),
            ],
            onSubmitted: (_) => _submit(),
            style: const TextStyle(fontSize: 13, letterSpacing: 1.5),
            decoration: InputDecoration(hintText: l.twoFactorHint),
          ),
          const SizedBox(height: 4),
          Text(
            isFirefox ? l.twoFactorHelpFirefox : l.twoFactorHelp,
            style: TextStyle(fontSize: 10.5, color: c.textMuted),
          ),
        ],
        const SizedBox(height: 12),
        if (auth.requiresCaptcha && auth.captcha != null)
          CaptchaPanel(
            key: ValueKey<String>('captcha-${auth.secureToken ?? ''}'),
            challenge: auth.captcha!,
            busy: auth.busy,
            onVerify: (solution, trail) {
              ref.read(_auth.notifier).submitCaptcha(solution, trail);
            },
            onCancel: () => ref.read(_auth.notifier).cancelChallenge(),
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
            const SizedBox(height: 6),
            Center(
              child: TextButton(
                onPressed: auth.busy
                    ? null
                    : () => ref.read(_auth.notifier).cancelChallenge(),
                child: Text(
                  l.cancel,
                  style: TextStyle(fontSize: 11.5, color: c.textSecondary),
                ),
              ),
            ),
          ],
        ],
        const SizedBox(height: 8),
        Text(
          isFirefox ? l.firefoxUnofficialNote : l.unofficialNote,
          style: TextStyle(fontSize: 10.5, color: c.textMuted),
        ),
      ],
    );
  }
}
