import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as hashes;
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexvpn/core/update/update_service.dart';

class _Reply {
  _Reply(this.data, {this.status = 200, this.declaredLength});
  final List<int> data;
  final int status;
  final int? declaredLength;
}

class _Transport implements UpdateTransport {
  final replies = <Uri, _Reply>{};
  final requests = <Uri>[];
  int closed = 0;

  @override
  Future<UpdateResponse> get(
    Uri uri, {
    required bool asset,
    required UpdateCancellation cancellation,
  }) async {
    cancellation.throwIfCancelled();
    requests.add(uri);
    final reply = replies[uri];
    if (reply == null) throw const UpdateException(UpdateFailure.network);
    return UpdateResponse(
      statusCode: reply.status,
      bytes: Stream.fromIterable([reply.data]),
      contentLength: reply.declaredLength ?? reply.data.length,
      close: () => closed++,
    );
  }
}

class _Fixture {
  _Fixture({
    required this.service,
    required this.transport,
    required this.manifest,
    required this.release,
    required this.payload,
    required this.keyPair,
    required this.publicKey,
  });
  final UpdateService service;
  final _Transport transport;
  final Map<String, Object?> manifest;
  final Map<String, Object?> release;
  final List<int> payload;
  final SimpleKeyPair keyPair;
  final String publicKey;

  String get tag => release['tag_name']! as String;

  Future<void> signManifest({bool sign = true}) async {
    final bytes = utf8.encode(jsonEncode(manifest));
    final signature = await Ed25519().sign(bytes, keyPair: keyPair);
    transport.replies[releaseAssetUri(tag, 'nexvpn-update.json')] = _Reply(
      bytes,
    );
    transport.replies[releaseAssetUri(tag, 'nexvpn-update.json.sig')] = _Reply(
      sign ? signature.bytes : List<int>.filled(64, 0),
    );
    transport.replies[UpdateService.latestReleaseUri] = _Reply(
      utf8.encode(jsonEncode(release)),
    );
  }

  Future<VerifiedUpdate?> check({
    String version = '0.2.0',
    String build = '2',
    UpdatePlatform platform = UpdatePlatform.android,
    UpdateService? using,
  }) => (using ?? service).check(
    installedVersion: version,
    installedBuild: build,
    platform: platform,
  );
}

Future<_Fixture> _fixture({
  String version = '0.2.1',
  int build = 3,
  bool prerelease = false,
}) async {
  final ed = Ed25519();
  final key = await ed.newKeyPairFromSeed(List<int>.generate(32, (i) => i));
  final public = base64Encode((await key.extractPublicKey()).bytes);
  final payload = utf8.encode('test-only verified installer contents');
  final sha = hashes.sha256.convert(payload).toString();
  final parsed = AppReleaseVersion.parse(version);
  final win = expectedAssetName(UpdatePlatform.windows, parsed);
  final apk = expectedAssetName(UpdatePlatform.android, parsed);
  final tag = 'v$version';
  final manifest = <String, Object?>{
    'schema': 1,
    'version': version,
    'build': build,
    'assets': <String, Object?>{
      'windows': {'name': win, 'sha256': sha, 'size': payload.length},
      'android': {'name': apk, 'sha256': sha, 'size': payload.length},
    },
  };
  final release = <String, Object?>{
    'tag_name': tag,
    'draft': false,
    'prerelease': prerelease,
    'body': 'Test release notes (rendered as plain text)',
    'assets': [
      for (final entry in {
        win: payload.length,
        apk: payload.length,
        'nexvpn-update.json': 1,
        'nexvpn-update.json.sig': 64,
      }.entries)
        {
          'name': entry.key,
          'browser_download_url': releaseAssetUri(tag, entry.key).toString(),
          'size': entry.value,
        },
    ],
  };
  final transport = _Transport();
  for (final asset in [win, apk]) {
    transport.replies[releaseAssetUri(tag, asset)] = _Reply(payload);
  }
  final fixture = _Fixture(
    service: UpdateService(publicKey: public, transport: transport),
    manifest: manifest,
    release: release,
    transport: transport,
    payload: payload,
    keyPair: key,
    publicKey: public,
  );
  await fixture.signManifest();
  return fixture;
}

Matcher fails(UpdateFailure failure) => throwsA(
  isA<UpdateException>().having((e) => e.failure, 'failure', failure),
);

void main() {
  test('stable versions are strict and numerically ordered', () {
    expect(
      AppReleaseVersion.parse(
        '1.10.0',
      ).compareTo(AppReleaseVersion.parse('1.2.99')),
      greaterThan(0),
    );
    for (final invalid in [
      '1.2',
      '1.02.3',
      '1.2.3-beta',
      '1.2.3+5',
      'v1.2.3',
      '1.2.3\n',
    ]) {
      expect(
        () => AppReleaseVersion.parse(invalid),
        fails(UpdateFailure.invalidRelease),
      );
    }
  });

  test(
    'trusted redirect only permits exact release storage hosts over HTTPS',
    () {
      expect(
        isTrustedAssetRedirect(
          Uri.parse('https://release-assets.githubusercontent.com/a?token=x'),
        ),
        isTrue,
      );
      for (final url in [
        'http://release-assets.githubusercontent.com/a',
        'https://release-assets.githubusercontent.com.evil.invalid/a',
        'https://user@release-assets.githubusercontent.com/a',
        'https://release-assets.githubusercontent.com:8443/a',
        'https://github.com/other/repo/releases/download/v1.0.0/a',
        'https://api.github.com/a',
        'file:///installer.exe',
      ]) {
        expect(isTrustedAssetRedirect(Uri.parse(url)), isFalse, reason: url);
      }
    },
  );

  test('missing or malformed key disables update network work', () async {
    final transport = _Transport();
    for (final key in [
      '',
      'invalid',
      base64Encode([0, 1]),
    ]) {
      final service = UpdateService(publicKey: key, transport: transport);
      expect(service.isConfigured, isFalse);
      await expectLater(
        service.check(
          installedVersion: '0.2.0',
          installedBuild: '2',
          platform: UpdatePlatform.android,
        ),
        fails(UpdateFailure.unavailable),
      );
    }
    expect(transport.requests, isEmpty);
  });

  test('verified manifest selects exact Windows and Android assets', () async {
    final f = await _fixture();
    final apk = (await f.check())!;
    expect(apk.asset.name, 'NexVPN-0.2.1-android.apk');
    expect(apk.build, 3);
    expect(apk.notes, contains('plain text'));
    expect(
      apk.downloadUri.toString(),
      'https://github.com/sanyzrn/NexVPN/releases/download/v0.2.1/NexVPN-0.2.1-android.apk',
    );
    expect(
      (await f.check(platform: UpdatePlatform.windows))!.asset.name,
      'NexVPN-Setup-0.2.1.exe',
    );
    expect(f.transport.closed, 6);
  });

  test('404 means no published stable release', () async {
    final f = await _fixture();
    f.transport.replies[UpdateService.latestReleaseUri] = _Reply(
      [],
      status: 404,
    );
    expect(await f.check(), isNull);
    expect(f.transport.requests, [UpdateService.latestReleaseUri]);
  });

  test('same and strictly older verified release never offered', () async {
    final f = await _fixture();
    expect(await f.check(version: '0.2.1', build: '3'), isNull);
    expect(await f.check(version: '0.3.0', build: '10'), isNull);
  });

  test('a signed higher version with lower build is rejected', () async {
    final f = await _fixture(build: 1);
    await expectLater(f.check(), fails(UpdateFailure.invalidRelease));
  });

  test('manifest modification after signing is rejected', () async {
    final f = await _fixture();
    final uri = releaseAssetUri(f.tag, 'nexvpn-update.json');
    final altered = [...f.transport.replies[uri]!.data, 10];
    f.transport.replies[uri] = _Reply(altered);
    await expectLater(f.check(), fails(UpdateFailure.invalidSignature));
  });

  test('malformed signature and different signing key fail closed', () async {
    final f = await _fixture();
    final uri = releaseAssetUri(f.tag, 'nexvpn-update.json.sig');
    f.transport.replies[uri] = _Reply([1, 2]);
    await expectLater(f.check(), fails(UpdateFailure.invalidSignature));
    await f.signManifest();
    final otherKey = await Ed25519().newKeyPairFromSeed(
      List<int>.filled(32, 9),
    );
    final otherPublic = base64Encode((await otherKey.extractPublicKey()).bytes);
    await expectLater(
      f.check(
        using: UpdateService(publicKey: otherPublic, transport: f.transport),
      ),
      fails(UpdateFailure.invalidSignature),
    );
  });

  test('manifest contract mismatches rejected even if signed', () async {
    final f = await _fixture();
    f.manifest['version'] = '0.2.2';
    await f.signManifest();
    await expectLater(f.check(), fails(UpdateFailure.invalidRelease));
    f.manifest['version'] = '0.2.1';
    f.manifest['schema'] = 2;
    await f.signManifest();
    await expectLater(f.check(), fails(UpdateFailure.invalidRelease));
    f.manifest['schema'] = 1;
    (f.manifest['assets'] as Map)['windows']['size'] = 0;
    await f.signManifest();
    await expectLater(f.check(), fails(UpdateFailure.invalidRelease));
  });

  test(
    'foreign or duplicate download URL is rejected before fetching',
    () async {
      final f = await _fixture();
      final assets = f.release['assets'] as List;
      (assets[2] as Map)['browser_download_url'] =
          'https://example.invalid/nexvpn-update.json';
      await f.signManifest();
      await expectLater(f.check(), fails(UpdateFailure.invalidRelease));
      expect(f.transport.requests, [UpdateService.latestReleaseUri]);
      (assets[2] as Map)['browser_download_url'] = releaseAssetUri(
        f.tag,
        'nexvpn-update.json',
      ).toString();
      assets.add(assets[2]);
      await f.signManifest();
      await expectLater(f.check(), fails(UpdateFailure.invalidRelease));
    },
  );

  test('default channel rejects prerelease and draft', () async {
    final f = await _fixture(prerelease: true);
    await expectLater(f.check(), fails(UpdateFailure.invalidRelease));
    f.release['prerelease'] = false;
    f.release['draft'] = true;
    await f.signManifest();
    await expectLater(f.check(), fails(UpdateFailure.invalidRelease));
  });

  test(
    'beta is explicit, ignores draft and allows plain-version prereleases',
    () async {
      final f = await _fixture(prerelease: true);
      final release = f.release;
      f.transport.replies[UpdateService.betaReleasesUri] = _Reply(
        utf8.encode(
          jsonEncode([
            {...release, 'tag_name': 'v9.9.9', 'draft': true},
            release,
            {...release, 'tag_name': 'v0.3.1-beta.1', 'prerelease': true},
          ]),
        ),
      );
      final beta = UpdateService(
        publicKey: f.publicKey,
        transport: f.transport,
        channel: 'beta',
      );
      expect((await f.check(using: beta))!.version.toString(), '0.2.1');
      expect(f.transport.requests.first, UpdateService.betaReleasesUri);
    },
  );

  test(
    'download is stored privately only after size and hash verification; recheck catches mutation',
    () async {
      final f = await _fixture();
      final update = (await f.check())!;
      final tmp = await Directory.systemTemp.createTemp('nexvpn-updater-test-');
      addTearDown(() => tmp.delete(recursive: true));
      final progresses = <double>[];
      final file = await f.service.download(
        update,
        supportDirectory: tmp,
        cancellation: UpdateCancellation(),
        onProgress: progresses.add,
      );
      expect(file.file.path, endsWith('NexVPN-0.2.1-android.apk'));
      expect(
        file.file.parent.parent.path,
        '${tmp.path}${Platform.pathSeparator}nexvpn-updates',
      );
      expect(await file.file.readAsBytes(), f.payload);
      expect(progresses.last, 1);
      await f.service.verifyForInstall(file);
      final changed = List<int>.from(f.payload)..[0] ^= 1;
      await file.file.writeAsBytes(changed);
      await expectLater(
        f.service.verifyForInstall(file),
        fails(UpdateFailure.invalidDownload),
      );
      await f.service.discard(file);
      expect(await file.file.exists(), isFalse);
    },
  );

  test(
    'wrong download hash, truncated bytes, excess bytes and cancellation clean partial data',
    () async {
      final f = await _fixture();
      final update = (await f.check())!;
      final tmp = await Directory.systemTemp.createTemp('nexvpn-updater-test-');
      addTearDown(() => tmp.delete(recursive: true));
      final dir = Directory(
        '${tmp.path}${Platform.pathSeparator}nexvpn-updates',
      );
      for (final bad in [
        List<int>.filled(f.payload.length, 0),
        f.payload.sublist(1),
        [...f.payload, 0],
      ]) {
        f.transport.replies[update.downloadUri] = _Reply(
          bad,
          declaredLength: f.payload.length,
        );
        await expectLater(
          f.service.download(
            update,
            supportDirectory: tmp,
            cancellation: UpdateCancellation(),
          ),
          fails(UpdateFailure.invalidDownload),
        );
        expect(await dir.list().toList(), isEmpty);
      }
      f.transport.replies[update.downloadUri] = _Reply(f.payload);
      final cancel = UpdateCancellation();
      await expectLater(
        f.service.download(
          update,
          supportDirectory: tmp,
          cancellation: cancel,
          onProgress: (_) => cancel.cancel(),
        ),
        fails(UpdateFailure.cancelled),
      );
      expect(await dir.list().toList(), isEmpty);
    },
  );
}
