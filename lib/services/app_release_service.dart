import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../models/app_update_models.dart';
import '../models/vps_update_models.dart';
import 'vps_release_service.dart';

const String _defaultReleaseFeed =
    'https://github.com/$cipherbookGitHubRepository/releases.atom';
const int _releaseFeedResponseLimit = 512 * 1024;

typedef AppReleaseHttpClientFactory = HttpClient Function();

abstract interface class AppReleaseProvider {
  Future<AppReleaseInfo?> latestStableRelease();
}

class AppReleaseService implements AppReleaseProvider {
  const AppReleaseService({
    AppReleaseHttpClientFactory? clientFactory,
    this.releaseFeedUri,
    this.requestTimeout = const Duration(seconds: 12),
  }) : _clientFactory = clientFactory;

  final AppReleaseHttpClientFactory? _clientFactory;
  final Uri? releaseFeedUri;
  final Duration requestTimeout;

  @override
  Future<AppReleaseInfo?> latestStableRelease() async {
    final client = (_clientFactory ?? HttpClient.new)()
      ..connectionTimeout = requestTimeout
      ..userAgent = 'Cipherbook-Updater';
    try {
      final request = await client
          .getUrl(releaseFeedUri ?? Uri.parse(_defaultReleaseFeed))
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
        throw AppReleaseException(
          'GitHub Release 请求失败（${response.statusCode}）。',
        );
      }
      return _latestStableRelease(body);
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

  AppReleaseInfo? _latestStableRelease(List<int> body) {
    final xml = utf8.decode(body);
    final entries = RegExp(
      r'<entry\b[^>]*>([\s\S]*?)</entry>',
      caseSensitive: false,
    ).allMatches(xml);
    AppReleaseInfo? latest;
    for (final entryMatch in entries) {
      final entry = entryMatch.group(1)!;
      final link =
          RegExp(
                r'''<link\b[^>]*\bhref="([^"]+)"[^>]*>''',
                caseSensitive: false,
              )
              .allMatches(entry)
              .map((match) => _decodeXml(match.group(1)!))
              .where((href) => href.contains('/releases/tag/'));
      if (link.isEmpty) {
        continue;
      }
      final pageUrl = link.first;
      final uri = Uri.tryParse(pageUrl);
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
      final tagName = uri.pathSegments[tagIndex + 1];
      final match = RegExp(r'^v(\d+\.\d+\.\d+)$').firstMatch(tagName);
      if (match == null) {
        continue;
      }
      final release = AppReleaseInfo(
        tagName: tagName,
        version: match.group(1)!,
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

  Future<List<int>> _readLimited(HttpClientResponse response) async {
    if (response.contentLength > _releaseFeedResponseLimit) {
      throw const AppReleaseException('GitHub Release 响应过大。');
    }
    final bytes = BytesBuilder(copy: false);
    var length = 0;
    await for (final chunk in response) {
      length += chunk.length;
      if (length > _releaseFeedResponseLimit) {
        throw const AppReleaseException('GitHub Release 响应过大。');
      }
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }
}

class AppReleaseException implements Exception {
  const AppReleaseException(this.message);

  final String message;

  @override
  String toString() => message;
}
