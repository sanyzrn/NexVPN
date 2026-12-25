import 'package:flutter_test/flutter_test.dart';
import 'package:nexvpn/core/logging/redacted_logger.dart';

void main() {
  group('RedactedLogger', () {
    test('scrubs Bearer and Basic authorization values', () {
      final bearer = RedactedLogger.redact('Authorization: Bearer abcdef1234567890.secret');
      expect(bearer, isNot(contains('abcdef1234567890.secret')));
      expect(bearer, contains('Bearer <redacted>'));

      final basic = RedactedLogger.redact('Proxy-Authorization: Basic dXNlcjpwYXNzd29yZA==');
      expect(basic, isNot(contains('dXNlcjpwYXNzd29yZA==')));
      expect(basic, contains('Basic <redacted>'));
    });

    test('scrubs key-value secrets in JSON and query strings', () {
      final json = RedactedLogger.redact(
        '{"username":"tester","password":"hunter2","session_auth_hash":"abcdef123456","secure_token":"tok-xyz"}',
      );
      expect(json, isNot(contains('hunter2')));
      expect(json, isNot(contains('abcdef123456')));
      expect(json, isNot(contains('tok-xyz')));
      expect(json, contains('password: <redacted>'));

      final query = RedactedLogger.redact(
        'GET /Session?platform=chrome&client_auth_hash=9f6e1f0f3c0d0e2c6fb0a4f1a8f0a5c4&time=1',
      );
      expect(query, isNot(contains('9f6e1f0f3c0d0e2c6fb0a4f1a8f0a5c4')));

      final proxyCreds = RedactedLogger.redact(
        '{"proxy_username":"u123","proxy_password":"p456","Authorization":"rawtok"}',
      );
      expect(proxyCreds, isNot(contains('u123')));
      expect(proxyCreds, isNot(contains('p456')));
      expect(proxyCreds, isNot(contains('rawtok')));
    });

    test('keeps normal hostnames readable', () {
      final line = RedactedLogger.redact('connected host=cp.cloudflare.com rtt=42ms');
      expect(line, contains('cp.cloudflare.com'));
      expect(line, contains('42ms'));
    });

    test('bounded buffer, levels, export, and revision counter', () {
      final logger = RedactedLogger(maxLines: 3);
      logger.info('one');
      logger.warn('password=secret');
      logger.error('Authorization: Bearer topsecret');
      expect(logger.lines.length, 3);
      expect(logger.revision.value, 3);
      expect(logger.export(), isNot(contains('secret')));
      logger.info('four');
      expect(logger.lines.length, 3);
      expect(logger.lines.first, isNot(contains('one')));
      expect(logger.lines.last, contains('four'));
      expect(logger.lines.any((l) => l.contains('[INFO]')), isTrue);
      expect(logger.lines.any((l) => l.contains('[ERROR]')), isTrue);
      logger.clear();
      expect(logger.lines, isEmpty);
      expect(logger.revision.value, greaterThan(3));
    });
  });
}
