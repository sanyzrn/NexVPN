import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart' as cypher;

/// FxA Hawk credentials derived from a session token.
class HawkCredentials {
  const HawkCredentials({required this.id, required this.key});

  final String id;
  final List<int> key;
}

/// Pure Dart implementation of Mozilla FxA `onepw`, Hawk, and HKDF primitives.
///
/// Implements the protocol documented by Mozilla:
/// - `quickStretch = PBKDF2-HMAC-SHA256(password, quickStretchSalt, 1000, 32)`
/// - `authPW = HKDF-SHA256(quickStretch, salt=0x00, info=authPW, 32)`
/// - Hawk `id`/`key` = HKDF-SHA256(sessionToken, salt="", info=sessionToken, 64)
class FirefoxCrypto {
  static const String _quickStretchPrefix = 'identity.mozilla.com/picl/v1/quickStretch:';
  static const String _authPwInfo = 'identity.mozilla.com/picl/v1/authPW';
  static const String _sessionTokenInfo = 'identity.mozilla.com/picl/v1/sessionToken';

  static String hexEncode(List<int> bytes) =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  static List<int> hexDecode(String hex) {
    final clean = hex.trim();
    if (clean.isEmpty || clean.length.isOdd || !RegExp(r'^[0-9a-fA-F]+$').hasMatch(clean)) {
      throw const FormatException('invalid hex');
    }
    return List<int>.generate(
      clean.length ~/ 2,
      (i) => int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16),
    );
  }

  /// Derives the FxA `authPW` (hex) for [email] and [password].
  static Future<String> deriveAuthPw({
    required String email,
    required String password,
  }) async {
    final normalizedEmail = email.trim().toLowerCase();
    final pbkdf2 = cypher.Pbkdf2(
      macAlgorithm: cypher.Hmac.sha256(),
      iterations: 1000,
      bits: 256,
    );
    final stretched = await pbkdf2.deriveKey(
      secretKey: cypher.SecretKey(utf8.encode(password)),
      nonce: utf8.encode('$_quickStretchPrefix$normalizedEmail'),
    );
    final quickStretched = await stretched.extractBytes();
    final authPw = hkdfSha256(
      ikm: quickStretched,
      salt: const <int>[0],
      info: utf8.encode(_authPwInfo),
      length: 32,
    );
    return hexEncode(authPw);
  }

  /// RFC 5869 HKDF with SHA-256. An empty salt uses 32 zero bytes.
  static List<int> hkdfSha256({
    required List<int> ikm,
    required List<int> salt,
    required List<int> info,
    required int length,
  }) {
    final actualSalt = salt.isEmpty ? List<int>.filled(32, 0) : salt;
    final prk = crypto.Hmac(crypto.sha256, actualSalt).convert(ikm).bytes;
    final out = <int>[];
    var previous = const <int>[];
    var counter = 1;
    while (out.length < length) {
      previous = crypto.Hmac(crypto.sha256, prk)
          .convert(<int>[...previous, ...info, counter])
          .bytes;
      out.addAll(previous);
      counter++;
    }
    return out.sublist(0, length);
  }

  /// Derives Hawk credentials from a hex FxA session token.
  static HawkCredentials deriveHawkCredentials(String sessionTokenHex) {
    final tokenBytes = hexDecode(sessionTokenHex);
    final derived = hkdfSha256(
      ikm: tokenBytes,
      salt: const <int>[],
      info: utf8.encode(_sessionTokenInfo),
      length: 64,
    );
    return HawkCredentials(
      id: hexEncode(derived.sublist(0, 32)),
      key: derived.sublist(32),
    );
  }

  /// Creates a random Hawk nonce (6 random bytes, base64).
  static String generateNonce([Random? random]) {
    final rng = random ?? Random.secure();
    return base64Encode(List<int>.generate(6, (_) => rng.nextInt(256)));
  }

  /// Builds a Hawk Authorization header for an application/json request.
  ///
  /// [body] must be the exact JSON string sent over the wire. Pass null for
  /// requests without a payload (GET).
  static String hawkHeader({
    required HawkCredentials credentials,
    required String method,
    required Uri uri,
    String? body,
    required int ts,
    required String nonce,
    String contentType = 'application/json',
  }) {
    var payloadHash = '';
    if (body != null) {
      payloadHash = base64Encode(
        crypto.sha256.convert(utf8.encode('hawk.1.payload\n$contentType\n$body\n')).bytes,
      );
    }
    final port = uri.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80);
    final resource = uri.hasQuery ? '${uri.path}?${uri.query}' : uri.path;
    final normalized = 'hawk.1.header\n'
        '$ts\n'
        '$nonce\n'
        '${method.toUpperCase()}\n'
        '$resource\n'
        '${uri.host.toLowerCase()}\n'
        '$port\n'
        '$payloadHash\n'
        '\n';
    final mac = base64Encode(
      crypto.Hmac(crypto.sha256, credentials.key)
          .convert(utf8.encode(normalized))
          .bytes,
    );
    final buffer = StringBuffer('Hawk id="${credentials.id}", ts="$ts", nonce="$nonce"');
    if (body != null) buffer.write(', hash="$payloadHash"');
    buffer.write(', mac="$mac"');
    return buffer.toString();
  }
}
