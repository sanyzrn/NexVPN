import 'dart:convert';

import 'package:flutter/foundation.dart';

/// Keeps a bounded in-memory log of redacted diagnostics.
///
/// Every line passes through [redact] before storage, so tokens, passwords
/// and authorization headers never reach the log viewer or exports.
class RedactedLogger {
  RedactedLogger({this.maxLines = 400});

  final int maxLines;
  final List<String> _lines = <String>[];

  /// Bumped on every new entry so widgets can rebuild the log viewer.
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  static final RegExp _bearer = RegExp(r'Bearer\s+[A-Za-z0-9._~+/\-=]+', caseSensitive: false);
  static final RegExp _basic = RegExp(r'Basic\s+[A-Za-z0-9+/=]+', caseSensitive: false);
  static final RegExp _kvSecret = RegExp(
    r'''["']?(password|proxy_password|proxy_username|session_auth_hash|secure_token|secure_token_sig|client_auth_hash|2fa_code|captcha_solution|access_token|refresh_token|bearer_token|authpw|session_?token|accessToken|refreshToken|bearerToken|proxyPass|token)["']?\s*[:=]\s*["']?[^"'&\s,}]+["']?''',
    caseSensitive: false,
  );
  static final RegExp _authHeader = RegExp(
    r'''["']?(authorization|proxy-authorization)["']?\s*[:=]\s*(?!Bearer\b|Basic\b)["']?[^"'&\s,}]+["']?''',
    caseSensitive: false,
  );

  static String redact(String input) {
    var out = input
        .replaceAll(_bearer, 'Bearer <redacted>')
        .replaceAll(_basic, 'Basic <redacted>')
        .replaceAllMapped(_authHeader, (m) => '${m.group(1)}: <redacted>')
        .replaceAllMapped(_kvSecret, (m) => '${m.group(1)}: <redacted>');
    // Scrub any remaining long base64-like Basic credentials.
    out = out.replaceAllMapped(
      RegExp(r'[A-Za-z0-9+/]{24,}={0,2}'),
      (m) => _looksLikeSecret(m.group(0)!) ? '<redacted>' : m.group(0)!,
    );
    return out;
  }

  static bool _looksLikeSecret(String s) {
    // Hostnames and normal words do not contain '+', '/', or long digit runs.
    return s.contains('+') || s.contains('/') || s.contains(RegExp(r'[0-9]{6}'));
  }

  void info(String message) => _add('INFO', message);
  void warn(String message) => _add('WARN', message);
  void error(String message) => _add('ERROR', message);

  void _add(String level, String message) {
    final now = DateTime.now().toUtc().toIso8601String();
    _lines.add(redact('$now [$level] $message'));
    while (_lines.length > maxLines) {
      _lines.removeAt(0);
    }
    revision.value++;
  }

  List<String> get lines => List<String>.unmodifiable(_lines);

  String export() => lines.join('\n');

  void clear() {
    _lines.clear();
    revision.value++;
  }
}

/// Logs a model map with redaction applied (for diagnostics export).
String redactedJson(Object? value) => RedactedLogger.redact(jsonEncode(value));
