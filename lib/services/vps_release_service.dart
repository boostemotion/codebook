import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../models/vps_update_models.dart';

const String cipherbookGitHubRepository = 'boostemotion/codebook';
const int _githubReleaseResponseLimit = 512 * 1024;

typedef GitHubHttpClientFactory = HttpClient Function();

abstract class VpsReleaseProvider {
  Future<VpsReleaseInfo?> latestStableRelease();
}

class VpsReleaseService implements VpsReleaseProvider {
  VpsReleaseService({
    GitHubHttpClientFactory? clientFactory,
    Uri? releasesUri,
    this.requestTimeout = const Duration(seconds: 12),
  }) : _clientFactory = clientFactory ?? HttpClient.new,
       releasesUri =
           releasesUri ??
           Uri.https(
             'api.github.com',
             '/repos/$cipherbookGitHubRepository/releases',
             {'per_page': '50'},
           );

  final GitHubHttpClientFactory _clientFactory;
  final Uri releasesUri;
  final Duration requestTimeout;

  @override
  Future<VpsReleaseInfo?> latestStableRelease() async {
    final client = _clientFactory()
      ..connectionTimeout = requestTimeout
      ..userAgent = 'Cipherbook-VPS-Updater/1';
    try {
      final request = await client.getUrl(releasesUri).timeout(requestTimeout);
      request
        ..followRedirects = false
        ..persistentConnection = false;
      request.headers
        ..set(HttpHeaders.acceptHeader, 'application/vnd.github+json')
        ..set('X-GitHub-Api-Version', '2022-11-28');
      final response = await request.close().timeout(requestTimeout);
      final body = await _readLimited(response).timeout(requestTimeout);
      if (response.statusCode == HttpStatus.forbidden &&
          response.headers.value('x-ratelimit-remaining') == '0') {
        throw const VpsReleaseException('GitHub 暂时限制了更新检测，请稍后再试。');
      }
      if (response.statusCode != HttpStatus.ok) {
        throw VpsReleaseException(
          'GitHub Release 请求失败（${response.statusCode}）。',
        );
      }
      return _latestStableRelease(body);
    } on VpsReleaseException {
      rethrow;
    } on TimeoutException {
      throw const VpsReleaseException('检测 VPS 更新超时。');
    } on SocketException {
      throw const VpsReleaseException('无法连接 GitHub 检测 VPS 更新。');
    } on HandshakeException {
      throw const VpsReleaseException('连接 GitHub 时 HTTPS 证书验证失败。');
    } on FormatException {
      throw const VpsReleaseException('GitHub 返回的 Release 数据无效。');
    } finally {
      client.close(force: true);
    }
  }

  VpsReleaseInfo? _latestStableRelease(List<int> body) {
    final decoded = jsonDecode(utf8.decode(body));
    if (decoded is! List<dynamic>) {
      throw const FormatException('GitHub release response must be a list.');
    }

    VpsReleaseInfo? latest;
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
      final match = RegExp(r'^vps-v(\d+\.\d+\.\d+)$').firstMatch(tagName);
      if (match == null) {
        continue;
      }
      final version = match.group(1)!;
      final release = VpsReleaseInfo(
        tagName: tagName,
        version: version,
        pageUrl: entry['html_url'] is String
            ? entry['html_url'] as String
            : 'https://github.com/$cipherbookGitHubRepository/releases/tag/${Uri.encodeComponent(tagName)}',
        publishedAt: entry['published_at'] is String
            ? DateTime.tryParse(entry['published_at'] as String)?.toUtc()
            : null,
      );
      if (latest == null ||
          compareSemanticVersions(release.version, latest.version)! > 0) {
        latest = release;
      }
    }
    return latest;
  }

  Future<List<int>> _readLimited(HttpClientResponse response) async {
    if (response.contentLength > _githubReleaseResponseLimit) {
      throw const VpsReleaseException('GitHub Release 响应过大。');
    }
    final bytes = BytesBuilder(copy: false);
    var length = 0;
    await for (final chunk in response) {
      length += chunk.length;
      if (length > _githubReleaseResponseLimit) {
        throw const VpsReleaseException('GitHub Release 响应过大。');
      }
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }
}

class VpsReleaseException implements Exception {
  const VpsReleaseException(this.message);

  final String message;

  @override
  String toString() => message;
}
