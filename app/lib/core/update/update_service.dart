import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as hashes;
import 'package:cryptography/cryptography.dart';

/// The release manifest is signed over its exact UTF-8 bytes with a key pinned
/// at build time. The hosting service is only a transport, not a signing authority.
enum UpdatePlatform { android, windows }

enum UpdateFailure {
  unavailable,
  network,
  invalidRelease,
  invalidSignature,
  invalidDownload,
  cancelled,
  installFailed,
  tunnelActive,
}

class UpdateException implements Exception {
  const UpdateException(this.failure);
  final UpdateFailure failure;
}

class AppReleaseVersion implements Comparable<AppReleaseVersion> {
  const AppReleaseVersion._(this.major, this.minor, this.patch);
  final int major;
  final int minor;
  final int patch;

  static AppReleaseVersion parse(String text) {
    final match = RegExp(
      r'^(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})$',
    ).firstMatch(text);
    if (match == null || match.end != text.length) {
      throw const UpdateException(UpdateFailure.invalidRelease);
    }
    return AppReleaseVersion._(
      int.parse(match[1]!),
      int.parse(match[2]!),
      int.parse(match[3]!),
    );
  }

  @override
  int compareTo(AppReleaseVersion other) {
    final a = major.compareTo(other.major);
    if (a != 0) return a;
    final b = minor.compareTo(other.minor);
    return b != 0 ? b : patch.compareTo(other.patch);
  }

  @override
  String toString() => '$major.$minor.$patch';
}

const int _maxAssetSize = 512 * 1024 * 1024;
const _maxManifestSize = 64 * 1024;
const _manifestName = 'nexvpn-update.json';
const _signatureName = 'nexvpn-update.json.sig';

String expectedAssetName(UpdatePlatform platform, AppReleaseVersion version) =>
    switch (platform) {
      UpdatePlatform.windows => 'NexVPN-Setup-$version.exe',
      UpdatePlatform.android => 'NexVPN-$version-android.apk',
    };

class ReleaseAsset {
  const ReleaseAsset._(this.name, this.sha256, this.size);
  final String name;
  final String sha256;
  final int size;

  static ReleaseAsset _parse(Object? value, String expectedName) {
    if (value is! Map<String, dynamic>) {
      throw const UpdateException(UpdateFailure.invalidRelease);
    }
    final name = value['name'];
    final digest = value['sha256'];
    final size = value['size'];
    if (name != expectedName ||
        digest is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(digest) ||
        digest.length != 64 ||
        size is! int ||
        size <= 0 ||
        size > _maxAssetSize) {
      throw const UpdateException(UpdateFailure.invalidRelease);
    }
    return ReleaseAsset._(name as String, digest, size);
  }
}

/// Only created after cryptographic verification. The rest of the app cannot
/// create an arbitrary installer URL or replace the verified hash.
class VerifiedUpdate {
  const VerifiedUpdate._({
    required this.version,
    required this.build,
    required this.platform,
    required this.asset,
    required this.notes,
    required Object proof,
  }) : _proof = proof;

  final AppReleaseVersion version;
  final int build;
  final UpdatePlatform platform;
  final ReleaseAsset asset;
  final String notes;
  final Object _proof;

  String get tag => 'v$version';
  Uri get downloadUri => releaseAssetUri(tag, asset.name);
}

Uri releaseAssetUri(String tag, String filename) =>
    Uri.https('github.com', '/sanyzrn/NexVPN/releases/download/$tag/$filename');

/// The GitHub release download URL is pinned to this repo and exact asset.
/// Redirects are restricted to GitHub's release storage over standard HTTPS.
bool isTrustedAssetRedirect(Uri uri) {
  return uri.scheme == 'https' &&
      uri.userInfo.isEmpty &&
      (!uri.hasPort || uri.port == 443) &&
      !uri.hasFragment &&
      const {
        'release-assets.githubusercontent.com',
        'objects.githubusercontent.com',
        'github-releases.githubusercontent.com',
      }.contains(uri.host);
}

class UpdateCancellation {
  bool _cancelled = false;
  final Set<void Function()> _listeners = {};
  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final listener in _listeners.toList()) {
      listener();
    }
    _listeners.clear();
  }

  void throwIfCancelled() {
    if (_cancelled) throw const UpdateException(UpdateFailure.cancelled);
  }

  void _addListener(void Function() listener) {
    if (_cancelled) {
      listener();
    } else {
      _listeners.add(listener);
    }
  }

  void _removeListener(void Function() listener) => _listeners.remove(listener);
}

class UpdateResponse {
  UpdateResponse({
    required this.statusCode,
    required this.bytes,
    this.contentLength = -1,
    void Function()? close,
  }) : _close = close ?? _noop;

  final int statusCode;
  final Stream<List<int>> bytes;
  final int contentLength;
  final void Function() _close;

  static void _noop() {}
  void close() => _close();
}

/// Injectable transport makes verification independent of the network and the
/// platform, and permits deterministic denial/rollback tests.
abstract interface class UpdateTransport {
  Future<UpdateResponse> get(
    Uri uri, {
    required bool asset,
    required UpdateCancellation cancellation,
  });
}

class GithubUpdateTransport implements UpdateTransport {
  @override
  Future<UpdateResponse> get(
    Uri uri, {
    required bool asset,
    required UpdateCancellation cancellation,
  }) async {
    // Callers cannot supply arbitrary hosts or URL paths to this transport.
    final initialValid =
        uri.scheme == 'https' &&
        uri.userInfo.isEmpty &&
        (!uri.hasPort || uri.port == 443) &&
        (!uri.hasQuery || !asset && uri == UpdateService.betaReleasesUri) &&
        !uri.hasFragment &&
        (asset
            ? uri.host == 'github.com' &&
                  uri.path.startsWith('/sanyzrn/NexVPN/releases/download/') &&
                  uri.pathSegments.length == 6 &&
                  !uri.pathSegments.any((s) => s == '..' || s == '.')
            : uri == UpdateService.latestReleaseUri ||
                  uri == UpdateService.betaReleasesUri);
    if (!initialValid) {
      throw const UpdateException(UpdateFailure.invalidRelease);
    }
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20)
      ..idleTimeout = const Duration(seconds: 20)
      ..autoUncompress = false;
    void close() {
      cancellation._removeListener(close);
      client.close(force: true);
    }

    cancellation._addListener(close);

    try {
      cancellation.throwIfCancelled();
      var current = uri;
      for (var hop = 0; hop <= 4; hop++) {
        final request = await client
            .getUrl(current)
            .timeout(const Duration(seconds: 20));
        // Never send application credentials or cookies to release hosts.
        request.followRedirects = false;
        request.headers.set(HttpHeaders.userAgentHeader, 'NexVPN-Updater');
        request.headers.set(
          HttpHeaders.acceptHeader,
          asset ? 'application/octet-stream' : 'application/vnd.github+json',
        );
        request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
        final response = await request.close().timeout(
          const Duration(seconds: 20),
        );
        cancellation.throwIfCancelled();
        if ({301, 302, 303, 307, 308}.contains(response.statusCode)) {
          final location = response.headers.value(HttpHeaders.locationHeader);
          if (!asset || location == null || hop == 4) {
            throw const UpdateException(UpdateFailure.invalidRelease);
          }
          final next = current.resolve(location);
          if (!isTrustedAssetRedirect(next)) {
            throw const UpdateException(UpdateFailure.invalidRelease);
          }
          await response.drain<void>().timeout(const Duration(seconds: 10));
          current = next;
          continue;
        }
        final encoding = response.headers.value(
          HttpHeaders.contentEncodingHeader,
        );
        if (encoding != null && encoding.toLowerCase() != 'identity') {
          throw const UpdateException(UpdateFailure.invalidRelease);
        }
        return UpdateResponse(
          statusCode: response.statusCode,
          bytes: response.timeout(const Duration(seconds: 25)),
          contentLength: response.contentLength,
          close: close,
        );
      }
      throw const UpdateException(UpdateFailure.invalidRelease);
    } catch (error) {
      close();
      cancellation.throwIfCancelled();
      if (error is UpdateException) rethrow;
      throw const UpdateException(UpdateFailure.network);
    }
  }
}

class DownloadedUpdate {
  const DownloadedUpdate._(this.update, this.file);
  final VerifiedUpdate update;
  final File file;
}

/// Checks the latest stable release on explicit request, verifies the signed
/// manifest before offering a download, and never installs automatically.
class UpdateService {
  UpdateService({
    String publicKey = const String.fromEnvironment('NEXVPN_UPDATE_PUBLIC_KEY'),
    UpdateTransport? transport,
    String channel = const String.fromEnvironment(
      'NEXVPN_UPDATE_CHANNEL',
      defaultValue: 'stable',
    ),
  }) : _publicKey = _decodeKey(publicKey),
       _transport = transport ?? GithubUpdateTransport(),
       _channel = channel;

  static final latestReleaseUri = Uri.https(
    'api.github.com',
    '/repos/sanyzrn/NexVPN/releases/latest',
  );
  static final betaReleasesUri = Uri.https(
    'api.github.com',
    '/repos/sanyzrn/NexVPN/releases',
    {'per_page': '20'},
  );
  final String _channel;
  final List<int>? _publicKey;
  final UpdateTransport _transport;
  final Object _proof = Object();

  bool get isConfigured =>
      _publicKey != null && (_channel == 'stable' || _channel == 'beta');

  static List<int>? _decodeKey(String encoded) {
    try {
      final bytes = base64Decode(encoded);
      return bytes.length == 32 && base64Encode(bytes) == encoded
          ? bytes
          : null;
    } on FormatException {
      return null;
    }
  }

  Future<VerifiedUpdate?> check({
    required String installedVersion,
    required String installedBuild,
    required UpdatePlatform platform,
    UpdateCancellation? cancellation,
  }) async {
    final key = _publicKey;
    if (key == null || !isConfigured) {
      throw const UpdateException(UpdateFailure.unavailable);
    }
    final cancel = cancellation ?? UpdateCancellation();
    final current = AppReleaseVersion.parse(installedVersion);
    final currentBuild = _parseBuild(installedBuild);
    final metadata = await _read(
      _channel == 'beta' ? betaReleasesUri : latestReleaseUri,
      asset: false,
      maximum: 1024 * 1024,
      cancellation: cancel,
      allowNotFound: true,
    );
    if (metadata == null) return null;
    final release = _channel == 'beta'
        ? _selectBetaRelease(metadata)
        : _parseObject(metadata);
    if (release == null) return null;
    final tag = release['tag_name'];
    if (tag is! String ||
        !tag.startsWith('v') ||
        release['draft'] != false ||
        release['prerelease'] is! bool ||
        (_channel != 'beta' && release['prerelease'] != false)) {
      throw const UpdateException(UpdateFailure.invalidRelease);
    }
    final tagVersion = AppReleaseVersion.parse(tag.substring(1));
    if (tag != 'v$tagVersion') {
      throw const UpdateException(UpdateFailure.invalidRelease);
    }
    final releaseAssets = release['assets'];
    if (releaseAssets is! List) {
      throw const UpdateException(UpdateFailure.invalidRelease);
    }
    // Require exactly one entry and an exact same-repo browser URL, rather
    // than blindly using any URL returned by release metadata.
    void requireAsset(String name, {int? expectedSize}) {
      final matches = releaseAssets
          .where((a) => a is Map && a['name'] == name)
          .toList();
      if (matches.length != 1) {
        throw const UpdateException(UpdateFailure.invalidRelease);
      }
      final asset = matches.single as Map;
      if (asset['browser_download_url'] !=
              releaseAssetUri(tag, name).toString() ||
          (expectedSize != null && asset['size'] != expectedSize)) {
        throw const UpdateException(UpdateFailure.invalidRelease);
      }
    }

    requireAsset(_manifestName);
    requireAsset(_signatureName, expectedSize: 64);
    final manifest = (await _read(
      releaseAssetUri(tag, _manifestName),
      asset: true,
      maximum: _maxManifestSize,
      cancellation: cancel,
    ))!;
    final signature = (await _read(
      releaseAssetUri(tag, _signatureName),
      asset: true,
      maximum: 64,
      cancellation: cancel,
    ))!;
    if (signature.length != 64) {
      throw const UpdateException(UpdateFailure.invalidSignature);
    }
    bool verified;
    try {
      verified = await Ed25519().verify(
        manifest,
        signature: Signature(
          signature,
          publicKey: SimplePublicKey(key, type: KeyPairType.ed25519),
        ),
      );
    } catch (_) {
      verified = false;
    }
    cancel.throwIfCancelled();
    if (!verified) throw const UpdateException(UpdateFailure.invalidSignature);
    final body = _parseObject(manifest);
    if (body['schema'] != 1 ||
        body['schema'] is! int ||
        body['version'] != tagVersion.toString() ||
        body['build'] is! int ||
        body['assets'] is! Map<String, dynamic>) {
      throw const UpdateException(UpdateFailure.invalidRelease);
    }
    final build = _parseBuild(body['build'].toString());
    final assets = body['assets'] as Map<String, dynamic>;
    final win = ReleaseAsset._parse(
      assets['windows'],
      expectedAssetName(UpdatePlatform.windows, tagVersion),
    );
    final android = ReleaseAsset._parse(
      assets['android'],
      expectedAssetName(UpdatePlatform.android, tagVersion),
    );
    requireAsset(win.name, expectedSize: win.size);
    requireAsset(android.name, expectedSize: android.size);

    final versionOrder = tagVersion.compareTo(current);
    final buildOrder = build.compareTo(currentBuild);
    if (versionOrder <= 0 && buildOrder <= 0) return null;
    if (versionOrder <= 0 || buildOrder <= 0) {
      throw const UpdateException(UpdateFailure.invalidRelease);
    }
    final notes = release['body'] is String ? release['body'] as String : '';
    return VerifiedUpdate._(
      version: tagVersion,
      build: build,
      platform: platform,
      asset: platform == UpdatePlatform.windows ? win : android,
      // Render as inert text; no Markdown/link evaluation.
      notes: notes.length > 6000 ? notes.substring(0, 6000) : notes,
      proof: _proof,
    );
  }

  // The beta channel is a compile-time opt-in. Published GitHub prereleases
  // still use a plain vX.Y.Z tag and monotonically increasing signed build.
  static Map<String, dynamic>? _selectBetaRelease(List<int> bytes) {
    final Object? value;
    try {
      value = jsonDecode(utf8.decode(bytes));
    } catch (_) {
      throw const UpdateException(UpdateFailure.invalidRelease);
    }
    if (value is! List) {
      throw const UpdateException(UpdateFailure.invalidRelease);
    }
    AppReleaseVersion? latest;
    Map<String, dynamic>? chosen;
    for (final entry in value) {
      if (entry is! Map<String, dynamic> ||
          entry['draft'] != false ||
          entry['prerelease'] is! bool ||
          entry['tag_name'] is! String) {
        continue;
      }
      final tag = entry['tag_name'] as String;
      if (!tag.startsWith('v')) continue;
      try {
        final version = AppReleaseVersion.parse(tag.substring(1));
        if (tag != 'v$version') continue;
        if (latest == null || version.compareTo(latest) > 0) {
          latest = version;
          chosen = entry;
        }
      } on UpdateException {
        // Other prerelease conventions (e.g. vX.Y.Z-beta.1) are ineligible.
      }
    }
    return chosen;
  }

  static int _parseBuild(String build) {
    final value = int.tryParse(build);
    if (value == null ||
        value <= 0 ||
        value > 2147483647 ||
        value.toString() != build) {
      throw const UpdateException(UpdateFailure.invalidRelease);
    }
    return value;
  }

  static Map<String, dynamic> _parseObject(List<int> data) {
    try {
      final value = jsonDecode(utf8.decode(data));
      if (value is Map<String, dynamic>) return value;
    } catch (_) {}
    throw const UpdateException(UpdateFailure.invalidRelease);
  }

  Future<List<int>?> _read(
    Uri uri, {
    required bool asset,
    required int maximum,
    required UpdateCancellation cancellation,
    bool allowNotFound = false,
  }) async {
    final response = await _transport.get(
      uri,
      asset: asset,
      cancellation: cancellation,
    );
    try {
      cancellation.throwIfCancelled();
      if (allowNotFound && response.statusCode == 404) return null;
      if (response.statusCode != 200) {
        throw const UpdateException(UpdateFailure.network);
      }
      if (response.contentLength > maximum) {
        throw const UpdateException(UpdateFailure.invalidRelease);
      }
      final bytes = <int>[];
      await for (final chunk in response.bytes) {
        cancellation.throwIfCancelled();
        if (bytes.length + chunk.length > maximum) {
          throw const UpdateException(UpdateFailure.invalidRelease);
        }
        bytes.addAll(chunk);
      }
      cancellation.throwIfCancelled();
      return bytes;
    } catch (error) {
      cancellation.throwIfCancelled();
      if (error is UpdateException) rethrow;
      throw const UpdateException(UpdateFailure.network);
    } finally {
      response.close();
    }
  }

  /// Destination is application-private storage, not a caller-supplied filename.
  /// A partial/failed download is deleted; only a hash-verified file is returned.
  Future<DownloadedUpdate> download(
    VerifiedUpdate update, {
    required Directory supportDirectory,
    required UpdateCancellation cancellation,
    void Function(double progress)? onProgress,
  }) async {
    if (!isConfigured) throw const UpdateException(UpdateFailure.unavailable);
    if (!identical(update._proof, _proof)) {
      throw const UpdateException(UpdateFailure.invalidSignature);
    }
    cancellation.throwIfCancelled();
    final root = Directory(
      '${supportDirectory.path}${Platform.pathSeparator}nexvpn-updates',
    );
    await root.create(recursive: true);
    final folder = await root.createTemp('download-');
    final partial = File('${folder.path}${Platform.pathSeparator}payload.part');
    final target = File(
      '${folder.path}${Platform.pathSeparator}${update.asset.name}',
    );
    UpdateResponse? response;
    RandomAccessFile? output;
    var success = false;
    try {
      response = await _transport.get(
        update.downloadUri,
        asset: true,
        cancellation: cancellation,
      );
      if (response.statusCode != 200) {
        throw const UpdateException(UpdateFailure.network);
      }
      if (response.contentLength >= 0 &&
          response.contentLength != update.asset.size) {
        throw const UpdateException(UpdateFailure.invalidDownload);
      }
      output = await partial.open(mode: FileMode.write);
      var received = 0;
      await for (final chunk in response.bytes) {
        cancellation.throwIfCancelled();
        received += chunk.length;
        if (received > update.asset.size) {
          throw const UpdateException(UpdateFailure.invalidDownload);
        }
        await output.writeFrom(chunk);
        onProgress?.call(received / update.asset.size);
      }
      await output.close();
      output = null;
      cancellation.throwIfCancelled();
      if (received != update.asset.size) {
        throw const UpdateException(UpdateFailure.invalidDownload);
      }
      await _verifyFile(partial, update.asset);
      cancellation.throwIfCancelled();
      await partial.rename(target.path);
      success = true;
      return DownloadedUpdate._(update, target);
    } catch (error) {
      cancellation.throwIfCancelled();
      if (error is UpdateException) rethrow;
      throw const UpdateException(UpdateFailure.invalidDownload);
    } finally {
      response?.close();
      try {
        await output?.close();
      } on FileSystemException {
        // Clean partial files even if closing a failed write also fails.
      }
      if (!success) {
        try {
          await folder.delete(recursive: true);
        } on FileSystemException {
          // A failed cleanup must never result in a trusted installer.
        }
      }
    }
  }

  static Future<void> _verifyFile(File file, ReleaseAsset asset) async {
    try {
      if (await file.length() != asset.size) {
        throw const UpdateException(UpdateFailure.invalidDownload);
      }
      final digest = await hashes.sha256.bind(file.openRead()).first;
      if (digest.toString() != asset.sha256) {
        throw const UpdateException(UpdateFailure.invalidDownload);
      }
    } catch (error) {
      if (error is UpdateException) rethrow;
      throw const UpdateException(UpdateFailure.invalidDownload);
    }
  }

  /// Recheck bytes immediately before invoking a native installer. This checks
  /// actual file bytes, not cached metadata from the initial download.
  Future<void> verifyForInstall(DownloadedUpdate downloaded) async {
    if (!isConfigured) throw const UpdateException(UpdateFailure.unavailable);
    if (!identical(downloaded.update._proof, _proof)) {
      throw const UpdateException(UpdateFailure.invalidSignature);
    }
    await _verifyFile(downloaded.file, downloaded.update.asset);
  }

  Future<void> discard(DownloadedUpdate downloaded) async {
    try {
      await downloaded.file.parent.delete(recursive: true);
    } on FileSystemException {
      // Stale files are never launched without a fresh verified handle.
    }
  }
}
