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

const String _rateLimitedMessage = 'GitHub 更新接口暂时限流，请稍后再试。';

typedef AppReleaseHttpClientFactory = HttpClient Function();

abstract interface class AppReleaseProvider {
  /// Returns the highest stable app release eligible on [platform]
  /// (defaults to the current platform): plain `vX.Y.Z` tags are eligible
  /// everywhere, `android-v`/`windows-v`/`ios-v` tags only on their own
  /// platform, and a release must carry an asset for that platform.
  /// Drafts, GitHub prereleases, suffixed tags, and other products'
  /// tags (`vps-v…`, `ext-v…`) are ignored.
  ///
  /// The primary source is the GitHub Releases JSON API. Unauthenticated
  /// API calls share a per-IP quota; when GitHub answers 403 rate-limited,
  /// the checker falls back to the public Atom release feed (same tag
  /// eligibility, but the feed carries no asset list, so fallback results
  /// have no matched asset name). Returns null when no eligible stable
  /// release exists — that is an accurate empty state, not an error.
  Future<AppReleaseInfo?> latestStableRelease({TargetPlatform? platform});
}

class AppReleaseService implements AppReleaseProvider {
  const AppReleaseService({
    AppReleaseHttpClientFactory? clientFactory,
    this.releasesUri,
    this.releaseFeedUri,
    this.requestTimeout = const Duration(seconds: 12),
  }) : _clientFactory = clientFactory;

  final AppReleaseHttpClientFactory? _clientFactory;
  final Uri? releasesUri;
  final Uri? releaseFeedUri;
  final Duration requestTimeout;

  Uri get _effectiveReleasesUri =>
      releasesUri ??
      Uri.https(
        'api.github.com',
        '/repos/$cipherbookGitHubRepository/releases',
        {'per_page': '50'},
      );

  Uri get _effectiveReleaseFeedUri =>
      releaseFeedUri ??
      Uri.https('github.com', '/$cipherbookGitHubRepository/releases.atom');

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
      return await _fetchFromApi(client, platformTag);
    } on _RateLimited {
      // The JSON API is quota-limited per IP and needs no token here: fall
      // back to the public Atom feed, which GitHub does not rate-limit the
      // same way. Only if that also fails do we surface the rate limit to
      // the user — as an actionable retry message, not a bare status code.
      try {
        return await _fetchFromAtomFeed(client, platformTag);
      } on Object {
        throw const AppReleaseException(_rateLimitedMessage);
      }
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

  Future<AppReleaseInfo?> _fetchFromApi(
    HttpClient client,
    String platformTag,
  ) async {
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
    final status = response.statusCode;
    if (status == HttpStatus.forbidden) {
      final remaining = response.headers.value('x-ratelimit-remaining');
      final bodyText = utf8.decode(body, allowMalformed: true).toLowerCase();
      if (remaining == '0' || bodyText.contains('rate limit')) {
        throw const _RateLimited();
      }
      throw const AppReleaseException('GitHub 拒绝了更新检测请求，请稍后再试。');
    }
    if (status == HttpStatus.notFound) {
      // No releases endpoint (e.g. renamed repository): an accurate
      // empty state, not a failure the user can act on.
      return null;
    }
    if (status != HttpStatus.ok) {
      throw AppReleaseException('GitHub Release 请求失败，请稍后再试。');
    }
    return _latestStableReleaseFromApi(body, platformTag);
  }

  Future<AppReleaseInfo?> _fetchFromAtomFeed(
    HttpClient client,
    String platformTag,
  ) async {
    final request = await client
        .getUrl(_effectiveReleaseFeedUri)
        .timeout(requestTimeout);
    request
      ..followRedirects = false
      ..persistentConnection = false;
    request.headers.set(
      HttpHeaders.acceptHeader,
      'application/atom+xml, application/xml;q=0.9',
    );
    final response = await request.close().timeout(requestTimeout);
    final body = await _readLimited(response).timeout(requestTimeout);
    if (response.statusCode != HttpStatus.ok) {
      throw const _RateLimited();
    }
    return _latestStableReleaseFromAtom(body, platformTag);
  }

  AppReleaseInfo? _latestStableReleaseFromApi(
    List<int> body,
    String platformTag,
  ) {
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
        assetDigest: asset.digest,
        checksumManifestUrl: _checksumManifestUrl(entry['assets']),
      );
      if (latest == null ||
          compareSemanticVersions(release.version, latest.version)! > 0) {
        latest = release;
      }
    }
    return latest;
  }

  /// Atom fallback parser. The feed has no draft/prerelease flags or asset
  /// lists, so eligibility is tag-based only (drafts never appear in the
  /// feed); results therefore carry no matched asset name.
  AppReleaseInfo? _latestStableReleaseFromAtom(
    List<int> body,
    String platformTag,
  ) {
    final xml = utf8.decode(body);
    final entries = RegExp(
      r'<entry\b[^>]*>([\s\S]*?)</entry>',
      caseSensitive: false,
    ).allMatches(xml);
    AppReleaseInfo? latest;
    for (final entryMatch in entries) {
      final entry = entryMatch.group(1)!;
      final links = RegExp(
        r'''<link\b[^>]*\bhref="([^"]+)"[^>]*>''',
        caseSensitive: false,
      ).allMatches(entry).map((match) => _decodeXml(match.group(1)!));
      String? pageUrl;
      String? tagName;
      for (final href in links) {
        final uri = Uri.tryParse(href);
        if (uri == null ||
            uri.scheme != 'https' ||
            uri.host != 'github.com' ||
            uri.userInfo.isNotEmpty) {
          continue;
        }
        final tagIndex = uri.pathSegments.indexWhere(
          (segment) => segment == 'tag',
        );
        if (tagIndex < 0 || tagIndex + 1 >= uri.pathSegments.length) {
          continue;
        }
        pageUrl = href;
        tagName = uri.pathSegments[tagIndex + 1];
        break;
      }
      if (pageUrl == null || tagName == null) {
        continue;
      }
      final version = _eligibleVersion(tagName, platformTag);
      if (version == null) {
        continue;
      }
      final release = AppReleaseInfo(
        tagName: tagName,
        version: version,
        pageUrl: pageUrl,
        title: _entryText(entry, 'title'),
        publishedAt: DateTime.tryParse(
          _entryText(entry, 'updated') ?? '',
        )?.toUtc(),
      );
      if (latest == null ||
          compareSemanticVersions(release.version, latest.version)! > 0) {
        latest = release;
      }
    }
    return latest;
  }

  String? _entryText(String entry, String tag) {
    final match = RegExp(
      '<$tag\\b[^>]*>([\\s\\S]*?)</$tag>',
      caseSensitive: false,
    ).firstMatch(entry);
    final value = match == null ? null : _decodeXml(match.group(1)!).trim();
    return value == null || value.isEmpty ? null : value;
  }

  String _decodeXml(String value) {
    return value
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'");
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
          digest: _assetDigestHex(asset['digest']),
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

class _RateLimited implements Exception {
  const _RateLimited();
}

String? _checksumManifestUrl(dynamic assets) {
  if (assets is! List<dynamic>) {
    return null;
  }
  for (final asset in assets) {
    if (asset is Map<String, dynamic> &&
        asset['name'] is String &&
        (asset['name'] as String).toLowerCase() == 'sha256sums' &&
        asset['browser_download_url'] is String) {
      return asset['browser_download_url'] as String;
    }
  }
  return null;
}

String? _assetDigestHex(dynamic digest) {
  if (digest is! String) {
    return null;
  }
  final value = digest.contains(':')
      ? digest.substring(digest.indexOf(':') + 1)
      : digest;
  final normalized = value.trim().toLowerCase();
  return RegExp(r'^[0-9a-f]{64}$').hasMatch(normalized) ? normalized : null;
}

class _ReleaseAsset {
  const _ReleaseAsset({required this.name, this.url, this.digest});

  final String name;
  final String? url;
  final String? digest;
}

class AppReleaseException implements Exception {
  const AppReleaseException(this.message);

  final String message;

  @override
  String toString() => message;
}
