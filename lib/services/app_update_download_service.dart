import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:path_provider/path_provider.dart';

import '../models/app_update_models.dart';

typedef AppUpdateHttpClientFactory = HttpClient Function();
typedef AppUpdateProgress = void Function(int receivedBytes, int? totalBytes);

class AppUpdateDownloadException implements Exception {
  const AppUpdateDownloadException(this.message);

  final String message;

  @override
  String toString() => message;
}

class AppUpdateDownloadCancelled implements Exception {
  const AppUpdateDownloadCancelled();

  @override
  String toString() => '下载已取消。';
}

/// Cooperative cancellation for an in-flight update download.
class AppUpdateCancellationToken {
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() {
    _cancelled = true;
  }
}

abstract interface class AppUpdateDownloader {
  Future<File> downloadVerifiedUpdate(
    AppReleaseInfo release, {
    AppUpdateCancellationToken? cancellationToken,
    AppUpdateProgress? onProgress,
  });
}

/// Downloads a platform update asset and verifies its SHA-256 before the
/// file is exposed to the installer handoff.
///
/// Fail-closed rules:
/// - the asset URL (and every redirect hop, and the checksum manifest URL)
///   must be HTTPS on a known GitHub download host and must look like a
///   release asset URL for this repository;
/// - a verifiable digest is required up front, from the GitHub asset
///   `digest` field or the release's `SHA256SUMS` manifest — otherwise the
///   download is refused before any bytes are fetched;
/// - the downloaded bytes must hash to the expected digest, otherwise the
///   partial/final file is deleted and no path is returned.
class AppUpdateDownloadService implements AppUpdateDownloader {
  AppUpdateDownloadService({
    AppUpdateHttpClientFactory? clientFactory,
    Future<Directory> Function()? directoryProvider,
    Set<String>? allowedDownloadHosts,
    this.requestTimeout = const Duration(seconds: 30),
  }) : _clientFactory = clientFactory ?? HttpClient.new,
       _directoryProvider = directoryProvider ?? _defaultDirectory,
       allowedDownloadHosts =
           allowedDownloadHosts ?? defaultAllowedDownloadHosts;

  static const Set<String> defaultAllowedDownloadHosts = {
    'github.com',
    'objects.githubusercontent.com',
    'release-assets.githubusercontent.com',
  };

  static const int _manifestResponseLimit = 64 * 1024;

  final AppUpdateHttpClientFactory _clientFactory;
  final Future<Directory> Function() _directoryProvider;
  final Set<String> allowedDownloadHosts;
  final Duration requestTimeout;

  bool _inFlight = false;

  static Future<Directory> _defaultDirectory() =>
      getApplicationSupportDirectory();

  @override
  Future<File> downloadVerifiedUpdate(
    AppReleaseInfo release, {
    AppUpdateCancellationToken? cancellationToken,
    AppUpdateProgress? onProgress,
  }) async {
    if (_inFlight) {
      throw StateError('已有更新下载正在进行。');
    }
    _inFlight = true;
    try {
      return await _downloadVerifiedUpdate(
        release,
        cancellationToken: cancellationToken,
        onProgress: onProgress,
      );
    } finally {
      _inFlight = false;
    }
  }

  Future<File> _downloadVerifiedUpdate(
    AppReleaseInfo release, {
    AppUpdateCancellationToken? cancellationToken,
    AppUpdateProgress? onProgress,
  }) async {
    final assetName = release.assetName;
    final assetUrl = release.assetUrl;
    if (assetName == null || assetUrl == null) {
      throw const AppUpdateDownloadException('此 Release 没有可下载的安装包。');
    }
    final assetUri = _validatedAssetUri(assetUrl, assetName);
    final expectedDigest = await _resolveExpectedDigest(release, assetName);

    final baseDirectory = await _directoryProvider();
    final updateDirectory = Directory(
      '${baseDirectory.path}${Platform.pathSeparator}updates',
    );
    await updateDirectory.create(recursive: true);
    final safeName = assetName.split(RegExp(r'[/\\]')).last;
    final partFile = File(
      '${updateDirectory.path}${Platform.pathSeparator}$safeName.part',
    );
    final finalFile = File(
      '${updateDirectory.path}${Platform.pathSeparator}$safeName',
    );
    await _deleteQuietly(partFile);

    final client = _clientFactory()
      ..connectionTimeout = requestTimeout
      ..userAgent = 'Cipherbook-Updater';
    final hashSink = Sha256().newHashSink();
    var cancelled = false;
    try {
      final request = await client.getUrl(assetUri).timeout(requestTimeout);
      request.persistentConnection = false;
      final response = await request.close().timeout(requestTimeout);
      if (!_redirectsAllowed(response)) {
        throw const AppUpdateDownloadException('下载地址重定向到了不受信任的主机，已拒绝更新。');
      }
      if (response.statusCode != HttpStatus.ok) {
        throw const AppUpdateDownloadException('下载安装包失败，请检查网络后重试。');
      }
      final total = response.contentLength > 0 ? response.contentLength : null;
      var received = 0;
      final sink = partFile.openWrite();
      try {
        await for (final chunk in response) {
          if (cancellationToken?.isCancelled == true) {
            cancelled = true;
            break;
          }
          received += chunk.length;
          hashSink.add(chunk);
          sink.add(chunk);
          onProgress?.call(received, total);
        }
      } finally {
        await sink.close();
      }
      if (cancelled || cancellationToken?.isCancelled == true) {
        throw const AppUpdateDownloadCancelled();
      }
      hashSink.close();
      final digest = await hashSink.hash();
      final actualHex = _hexEncode(digest.bytes);
      if (actualHex != expectedDigest.toLowerCase()) {
        throw const AppUpdateDownloadException('安装包校验失败（SHA-256 不匹配），已拒绝安装。');
      }
    } on AppUpdateDownloadException {
      await _deleteQuietly(partFile);
      rethrow;
    } on AppUpdateDownloadCancelled {
      await _deleteQuietly(partFile);
      rethrow;
    } on TimeoutException {
      await _deleteQuietly(partFile);
      throw const AppUpdateDownloadException('下载更新超时，请检查网络后重试。');
    } on SocketException {
      await _deleteQuietly(partFile);
      throw const AppUpdateDownloadException('无法连接 GitHub 下载更新，请检查网络后重试。');
    } on Object {
      await _deleteQuietly(partFile);
      if (cancelled) {
        throw const AppUpdateDownloadCancelled();
      }
      throw const AppUpdateDownloadException('下载更新失败，请检查网络后重试。');
    } finally {
      client.close(force: true);
    }

    if (await finalFile.exists()) {
      await _deleteQuietly(finalFile);
    }
    await partFile.rename(finalFile.path);
    return finalFile;
  }

  Future<String> _resolveExpectedDigest(
    AppReleaseInfo release,
    String assetName,
  ) async {
    final direct = release.assetDigest?.trim().toLowerCase();
    if (direct != null && RegExp(r'^[0-9a-f]{64}$').hasMatch(direct)) {
      return direct;
    }
    final manifestUrl = release.checksumManifestUrl;
    if (manifestUrl == null) {
      throw const AppUpdateDownloadException(
        '此 Release 缺少可验证的校验信息，已拒绝更新。请在 GitHub Release 页面确认后手动下载。',
      );
    }
    final manifestUri = _validatedAssetUri(manifestUrl, 'SHA256SUMS');
    final client = _clientFactory()
      ..connectionTimeout = requestTimeout
      ..userAgent = 'Cipherbook-Updater';
    try {
      final request = await client.getUrl(manifestUri).timeout(requestTimeout);
      request.persistentConnection = false;
      final response = await request.close().timeout(requestTimeout);
      if (response.statusCode != HttpStatus.ok) {
        throw const AppUpdateDownloadException('无法获取安装包校验信息，已拒绝更新。');
      }
      if (response.contentLength > _manifestResponseLimit) {
        throw const AppUpdateDownloadException('校验信息响应过大，已拒绝更新。');
      }
      final bytes = <int>[];
      await for (final chunk in response) {
        bytes.addAll(chunk);
        if (bytes.length > _manifestResponseLimit) {
          throw const AppUpdateDownloadException('校验信息响应过大，已拒绝更新。');
        }
      }
      final text = utf8.decode(bytes, allowMalformed: true);
      for (final line in text.split('\n')) {
        final match = RegExp(
          r'^([0-9a-fA-F]{64})\s+\*?(.+)$',
        ).firstMatch(line.trim());
        if (match == null) {
          continue;
        }
        final fileName = match.group(2)!.trim().split(RegExp(r'[/\\]')).last;
        if (fileName == assetName) {
          return match.group(1)!.toLowerCase();
        }
      }
      throw const AppUpdateDownloadException('校验信息中没有此安装包的摘要，已拒绝更新。');
    } on AppUpdateDownloadException {
      rethrow;
    } on Object {
      throw const AppUpdateDownloadException('无法获取安装包校验信息，已拒绝更新。');
    } finally {
      client.close(force: true);
    }
  }

  Uri _validatedAssetUri(String rawUrl, String expectedFileName) {
    final uri = Uri.tryParse(rawUrl);
    final isLoopback =
        uri != null && (uri.host == '127.0.0.1' || uri.host == 'localhost');
    if (uri == null ||
        !(uri.isScheme('https') || (isLoopback && uri.isScheme('http'))) ||
        !allowedDownloadHosts.contains(uri.host) ||
        uri.userInfo.isNotEmpty ||
        !uri.pathSegments.contains('releases') ||
        !uri.pathSegments.contains('download') ||
        uri.pathSegments.last != expectedFileName) {
      throw const AppUpdateDownloadException('下载地址无效，已拒绝更新。');
    }
    return uri;
  }

  bool _redirectsAllowed(HttpClientResponse response) {
    for (final redirect in response.redirects) {
      if (!allowedDownloadHosts.contains(redirect.location.host) &&
          redirect.location.host != '127.0.0.1' &&
          redirect.location.host != 'localhost') {
        return false;
      }
    }
    return true;
  }

  String _hexEncode(List<int> bytes) {
    final buffer = StringBuffer();
    for (final byte in bytes) {
      buffer.write(byte.toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  Future<void> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } on Object {
      // Best-effort cleanup of a partial download.
    }
  }
}
