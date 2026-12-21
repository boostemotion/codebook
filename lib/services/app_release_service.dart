import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;

import '../models/app_update_models.dart';
import '../models/vps_update_models.dart';
import 'vps_release_service.dart' show cipherbookGitHubRepository;

const int _releaseResponseLimit = 512 * 1024;

typedef AppReleaseHttpClientFactory = HttpClient Function();

abstract interface class AppReleaseProvider {
  /// Returns the highest stable app release eligible on [platform]
  /// (defaults to the current platform): plain `vX.Y.Z` tags are eligible
  /// everywhere, `android-v`/`windows-v`/`ios-v` tags only on their own
  /// platform, and a release must carry an asset for that platform.
  /// Drafts, GitHub prereleases, suffixed tags, and other products'
  /// tags (`vps-v…`, `ext-v…`) are ignored.
  Future<AppReleaseInfo?> latestStableRelease({TargetPlatform? platform});
}

class AppReleaseService implements AppReleaseProvider {
  const AppReleaseService({
    AppReleaseHttpClientFactory? clientFactory,
    this.releasesUri,
    this.requestTimeout = const Duration(seconds: 12),
  }) : _clientFactory = clientFactory;

  final AppReleaseHttpClientFactory? _clientFactory;
  final Uri? releasesUri;
  final Duration requestTimeout;

  Uri get _effectiveReleasesUri =>
      releasesUri ??
      Uri.https(
        'api.github.com',
        '/repos/$cipherbookGitHubRepository/releases',
        {'per_page': '50'},
      );

  @override
  Future<AppReleaseInfo?> latestStableRelease({
    TargetPlatform? platform,
  }) async {
    final effectivePlatform = platform ?? defaultTargetPlatform;
    final platformTag = _platformTag(effectivePlatform);
    if (platformTag == null) {
      return null;
    }
    final client = (_clientFactory ?? HttpClient.new)()
      ..connectionTimeout = requestTimeout
      ..userAgent = 'Cipherbook-Updater';
    try {
      final request = await client
          .getUrl(_effectiveReleasesUri)
          .timeout(requestTimeout);
      request
        ..followRedirects = false
        ..persistentConnection = false;
      request.headers
        ..set(HttpHeaders.acceptHeader, 'application/vnd.github+json')
        ..set('X-GitHub-Api-Version', '2022-11-28');
      final response = await request.close().timeout(requestTimeout);
      final body = await _readLimited(response).timeout(requestTimeout);
      if (response.statusCode != HttpStatus.ok) {
        throw AppReleaseException(
          'GitHub Release 请求失败（${response.statusCode}）。',
        );
      }
      return _latestStableRelease(body, platformTag);
    } on AppReleaseException {
      rethrow;
    } on TimeoutException {
      throw const AppReleaseException('检测 GitHub 更新超时。');
    } on SocketException {
      throw const AppReleaseException('无法连接 GitHub 检测应用更新。');
    } on HandshakeException {
      throw const AppReleaseException('连接 GitHub 时 HTTPS 证书验证失败。');
    } on FormatException {
      throw const AppReleaseException('GitHub 返回的 Release 数据无效。');
    } finally {
      client.close(force: true);
    }
  }

  AppReleaseInfo? _latestStableRelease(List<int> body, String platformTag) {
    final decoded = jsonDecode(utf8.decode(body));
    if (decoded is! List<dynamic>) {
      throw const FormatException('GitHub release response must be a list.');
    }

    AppReleaseInfo? latest;
    for (final entry in decoded) {
      if (entry is! Map<String, dynamic> ||
          entry['draft'] == true ||
          entry['prerelease'] == true) {
        continue;
      }
      final tagName = entry['tag_name'];
      if (tagName is! String) {
        continue;
      }
      final version = _eligibleVersion(tagName, platformTag);
      if (version == null) {
        continue;
      }
      final asset = _matchingAsset(entry['assets'], platformTag);
      if (asset == null) {
        continue;
      }
      final release = AppReleaseInfo(
        tagName: tagName,
        version: version,
        pageUrl: entry['html_url'] is String
            ? entry['html_url'] as String
            : 'https://github.com/$cipherbookGitHubRepository/releases/tag/${Uri.encodeComponent(tagName)}',
        title: entry['name'] is String ? entry['name'] as String : null,
        publishedAt: entry['published_at'] is String
            ? DateTime.tryParse(entry['published_at'] as String)?.toUtc()
            : null,
        assetName: asset.name,
        assetUrl: asset.url,
      );
      if (latest == null ||
          compareSemanticVersions(release.version, latest.version)! > 0) {
        latest = release;
      }
    }
    return latest;
  }

  /// Returns the semantic version when [tagName] may be offered as a stable
  /// app update on the platform identified by [platformTag]: plain `vX.Y.Z`
  /// everywhere, `<platform>-vX.Y.Z` only on that platform. Anything else
  /// (other products, `-beta`/suffix tags) is rejected by the anchors.
  String? _eligibleVersion(String tagName, String platformTag) {
    final plain = RegExp(r'^v(\d+\.\d+\.\d+)$').firstMatch(tagName);
    if (plain != null) {
      return plain.group(1);
    }
    final prefixed = RegExp(
      r'^(android|windows|ios)-v(\d+\.\d+\.\d+)$',
    ).firstMatch(tagName);
    if (prefixed != null && prefixed.group(1) == platformTag) {
      return prefixed.group(2);
    }
    return null;
  }

  _ReleaseAsset? _matchingAsset(dynamic assets, String platformTag) {
    if (assets is! List<dynamic>) {
      return null;
    }
    for (final asset in assets) {
      if (asset is! Map<String, dynamic> || asset['name'] is! String) {
        continue;
      }
      final name = asset['name'] as String;
      if (_assetExtensionMatches(name, platformTag)) {
        return _ReleaseAsset(
          name: name,
          url: asset['browser_download_url'] is String
              ? asset['browser_download_url'] as String
              : null,
        );
      }
    }
    return null;
  }

  bool _assetExtensionMatches(String assetName, String platformTag) {
    final lower = assetName.toLowerCase();
    return switch (platformTag) {
      'android' => lower.endsWith('.apk'),
      'windows' => lower.endsWith('.exe'),
      'ios' => lower.endsWith('.ipa'),
      _ => false,
    };
  }

  String? _platformTag(TargetPlatform platform) => switch (platform) {
    TargetPlatform.android => 'android',
    TargetPlatform.windows => 'windows',
    TargetPlatform.iOS => 'ios',
    _ => null,
  };

  Future<List<int>> _readLimited(HttpClientResponse response) async {
    if (response.contentLength > _releaseResponseLimit) {
      throw const AppReleaseException('GitHub Release 响应过大。');
    }
    final bytes = BytesBuilder(copy: false);
    var length = 0;
    await for (final chunk in response) {
      length += chunk.length;
      if (length > _releaseResponseLimit) {
        throw const AppReleaseException('GitHub Release 响应过大。');
      }
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }
}

class _ReleaseAsset {
  const _ReleaseAsset({required this.name, this.url});

  final String name;
  final String? url;
}

class AppReleaseException implements Exception {
  const AppReleaseException(this.message);

  final String message;

  @override
  String toString() => message;
}
