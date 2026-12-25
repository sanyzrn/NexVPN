import 'package:flutter_test/flutter_test.dart';
import 'package:nexvpn/providers/windscribe/windscribe_api_client.dart';

void main() {
  group('Windscribe hashing', () {
    test('client_auth_hash matches the MD5 test vectors', () {
      // Vectors computed independently with Python hashlib.
      expect(
        WindscribeApiClient.clientAuthHash('1700000000'),
        '857933d4245d4daaa0a17141f3c31e01',
      );
      expect(
        WindscribeApiClient.clientAuthHash('0'),
        '3cd38fafdbc9a864095ac8a1e9da77c6',
      );
      final hash = WindscribeApiClient.clientAuthHash('1700000000');
      expect(hash, hash.toLowerCase());
      expect(hash.length, 32);
    });

    test('secure_token_sig matches the SHA-256 test vector', () {
      expect(
        WindscribeApiClient.secureTokenSignature('demo-token'),
        '3eb294749697d39de1809885ca6cc4f29f41092725eda70dbdbd9a714bb1aad4',
      );
    });
  });
}
