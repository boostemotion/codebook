import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../models/remote_sync_models.dart';

abstract class RemoteSyncApi {
  Future<RemoteSyncServerInfo> getServerInfo();

  Future<RemoteSyncBootstrapResult> bootstrap({
    required String bootstrapToken,
    required String displayName,
    required String deviceName,
    required RemoteSyncKeyEnvelope keyEnvelope,
    required Uint8List rotationVerifier,
  });

  Future<RemoteSyncKeyEnvelope> getKeyEnvelope(String deviceToken);

  Future<RemoteSyncKeyEnvelope> rotateKeyEnvelope({
    required String deviceToken,
    required int expectedEnvelopeRevision,
    required Uint8List rotationVerifier,
    required RemoteSyncKeyEnvelope keyEnvelope,
  });

  Future<RemoteSyncPairing> createPairing(String deviceToken);

  Future<RemoteSyncClaimResult> claimPairing({
    required String code,
    required String deviceName,
  });

  Future<RemoteSyncDevice> updateCurrentDeviceName({
    required String deviceToken,
    required String deviceName,
  }) async {
    throw UnsupportedError(
      'This remote sync server does not support renaming.',
    );
  }

  Future<List<RemoteSyncDevice>> listDevices(String deviceToken);

  Future<void> revokeDevice({
    required String deviceToken,
    required String deviceId,
  });

  Future<RemoteSyncHead> getHead(String deviceToken);

  Future<RemoteSyncRevision> downloadRevision({
    required String deviceToken,
    required int revision,
  });

  Future<RemoteSyncHead> uploadRevision({
    required String deviceToken,
    required int revision,
    required int baseRevision,
    required String parentHash,
    required Uint8List bytes,
    String? idempotencyKey,
  });
}

class RemoteSyncClient implements RemoteSyncApi {
  RemoteSyncClient({
    required Uri baseUri,
    HttpClient Function()? clientFactory,
    this.connectionTimeout = const Duration(seconds: 10),
    this.requestTimeout = const Duration(seconds: 30),
  }) : baseUri = _normalizeBaseUri(baseUri),
       _clientFactory = clientFactory ?? HttpClient.new,
       _sha256 = Sha256();

  final Uri baseUri;
  final HttpClient Function() _clientFactory;
  final Duration connectionTimeout;
  final Duration requestTimeout;
  final Sha256 _sha256;

  @override
  Future<RemoteSyncServerInfo> getServerInfo() async {
    final response = await _send(method: 'GET', path: '/v1/server-info');
    final info = RemoteSyncServerInfo.fromJson(
      _decodeObject(response, expectedStatus: HttpStatus.ok),
    );
    if (info.protocolVersion != remoteSyncProtocolVersion) {
      throw const RemoteSyncConfigurationException('服务器同步协议版本不兼容。');
    }
    return info;
  }

  @override
  Future<RemoteSyncBootstrapResult> bootstrap({
    required String bootstrapToken,
    required String displayName,
    required String deviceName,
    required RemoteSyncKeyEnvelope keyEnvelope,
    required Uint8List rotationVerifier,
  }) async {
    if (bootstrapToken.trim().isEmpty) {
      throw const RemoteSyncConfigurationException('服务器初始化凭据不能为空。');
    }
    keyEnvelope.validate();
    if (rotationVerifier.length != remoteSyncKeyMaterialLength) {
      throw const RemoteSyncConfigurationException('同步密钥轮换校验值无效。');
    }
    final response = await _send(
      method: 'POST',
      path: '/v1/account/bootstrap',
      headers: {'X-Cipherbook-Bootstrap-Token': bootstrapToken.trim()},
      jsonBody: {
        'displayName': displayName.trim(),
        'deviceName': deviceName.trim(),
        'keyEnvelope': keyEnvelope.toApiJson(),
        'keyRotationVerifier': base64Encode(rotationVerifier),
      },
    );
    final json = _decodeObject(response, expectedStatus: HttpStatus.created);
    final account = _readMap(json, 'account');
    return RemoteSyncBootstrapResult(
      accountId: _readString(account, 'id'),
      device: RemoteSyncDevice.fromJson(_readMap(json, 'device')),
      deviceToken: _readString(json, 'deviceToken'),
    );
  }

  @override
  Future<RemoteSyncKeyEnvelope> getKeyEnvelope(String deviceToken) async {
    final response = await _send(
      method: 'GET',
      path: '/v1/account/key-envelope',
      deviceToken: deviceToken,
    );
    return RemoteSyncKeyEnvelope.fromApiJson(
      _decodeObject(response, expectedStatus: HttpStatus.ok),
    );
  }

  @override
  Future<RemoteSyncKeyEnvelope> rotateKeyEnvelope({
    required String deviceToken,
    required int expectedEnvelopeRevision,
    required Uint8List rotationVerifier,
    required RemoteSyncKeyEnvelope keyEnvelope,
  }) async {
    if (expectedEnvelopeRevision < 1 ||
        keyEnvelope.envelopeRevision != expectedEnvelopeRevision + 1) {
      throw const RemoteSyncConfigurationException('同步密钥信封版本不连续。');
    }
    if (rotationVerifier.length != remoteSyncKeyMaterialLength) {
      throw const RemoteSyncConfigurationException('同步密钥轮换校验值无效。');
    }
    keyEnvelope.validate();
    final response = await _send(
      method: 'PUT',
      path: '/v1/account/key-envelope',
      deviceToken: deviceToken,
      jsonBody: {
        'expectedEnvelopeRevision': expectedEnvelopeRevision,
        'keyRotationVerifier': base64Encode(rotationVerifier),
        'keyEnvelope': keyEnvelope.toApiJson(),
      },
    );
    return RemoteSyncKeyEnvelope.fromApiJson(
      _decodeObject(response, expectedStatus: HttpStatus.ok),
    );
  }

  @override
  Future<RemoteSyncPairing> createPairing(String deviceToken) async {
    final response = await _send(
      method: 'POST',
      path: '/v1/pairings',
      deviceToken: deviceToken,
    );
    return RemoteSyncPairing.fromJson(
      _decodeObject(response, expectedStatus: HttpStatus.created),
    );
  }

  @override
  Future<RemoteSyncClaimResult> claimPairing({
    required String code,
    required String deviceName,
  }) async {
    final response = await _send(
      method: 'POST',
      path: '/v1/pairings/claim',
      jsonBody: {'code': code.trim(), 'deviceName': deviceName.trim()},
    );
    final json = _decodeObject(response, expectedStatus: HttpStatus.created);
    return RemoteSyncClaimResult(
      accountId: _readString(json, 'accountId'),
      device: RemoteSyncDevice.fromJson(_readMap(json, 'device')),
      deviceToken: _readString(json, 'deviceToken'),
    );
  }

  @override
  Future<RemoteSyncDevice> updateCurrentDeviceName({
    required String deviceToken,
    required String deviceName,
  }) async {
    final normalized = deviceName.trim();
    if (normalized.isEmpty || normalized.length > 128) {
      throw const RemoteSyncConfigurationException('设备名称必须为 1 到 128 个字符。');
    }
    final response = await _send(
      method: 'PATCH',
      path: '/v1/devices/current',
      deviceToken: deviceToken,
      jsonBody: {'deviceName': normalized},
    );
    return RemoteSyncDevice.fromJson(
      _decodeObject(response, expectedStatus: HttpStatus.ok),
    );
  }

  @override
  Future<List<RemoteSyncDevice>> listDevices(String deviceToken) async {
    final response = await _send(
      method: 'GET',
      path: '/v1/devices',
      deviceToken: deviceToken,
    );
    final json = _decodeObject(response, expectedStatus: HttpStatus.ok);
    final rawDevices = json['devices'];
    if (rawDevices is! List<dynamic> ||
        rawDevices.length > 16 ||
        rawDevices.any((device) => device is! Map<String, dynamic>)) {
      throw const RemoteSyncException('服务器返回的设备列表无效。');
    }
    return rawDevices
        .cast<Map<String, dynamic>>()
        .map(RemoteSyncDevice.fromJson)
        .toList();
  }

  @override
  Future<void> revokeDevice({
    required String deviceToken,
    required String deviceId,
  }) async {
    final response = await _send(
      method: 'DELETE',
      path: '/v1/devices/${Uri.encodeComponent(deviceId)}',
      deviceToken: deviceToken,
    );
    _expectStatus(response, HttpStatus.noContent);
  }

  @override
  Future<RemoteSyncHead> getHead(String deviceToken) async {
    final response = await _send(
      method: 'GET',
      path: '/v1/vault/head',
      deviceToken: deviceToken,
    );
    return RemoteSyncHead.fromJson(
      _decodeObject(response, expectedStatus: HttpStatus.ok),
    );
  }

  @override
  Future<RemoteSyncRevision> downloadRevision({
    required String deviceToken,
    required int revision,
  }) async {
    if (revision < 1) {
      throw const RemoteSyncConfigurationException('远程 revision 必须大于 0。');
    }
    final response = await _send(
      method: 'GET',
      path: '/v1/vault/revisions/$revision',
      deviceToken: deviceToken,
      maxResponseBytes: remoteSyncMaxDocumentBytes,
    );
    _expectStatus(response, HttpStatus.ok);
    final responseRevision = int.tryParse(
      response.header('x-cipherbook-revision') ?? '',
    );
    final hash = response.header('x-cipherbook-blob-hash') ?? '';
    final parentHash = response.header('x-cipherbook-parent-hash') ?? '';
    if (responseRevision != revision ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(hash) ||
        (parentHash.isNotEmpty &&
            !RegExp(r'^[0-9a-f]{64}$').hasMatch(parentHash))) {
      throw const RemoteSyncException('服务器返回的远程 revision 元数据无效。');
    }
    final computedHash = _hex((await _sha256.hash(response.body)).bytes);
    if (computedHash != hash) {
      throw const RemoteSyncException('远程 revision 内容哈希不匹配。');
    }
    return RemoteSyncRevision(
      bytes: response.body,
      revision: revision,
      hash: hash,
      parentHash: parentHash,
    );
  }

  @override
  Future<RemoteSyncHead> uploadRevision({
    required String deviceToken,
    required int revision,
    required int baseRevision,
    required String parentHash,
    required Uint8List bytes,
    String? idempotencyKey,
  }) async {
    if (revision != baseRevision + 1 || revision < 1) {
      throw const RemoteSyncConfigurationException('远程上传 revision 不连续。');
    }
    if (bytes.isEmpty || bytes.length > remoteSyncMaxDocumentBytes) {
      throw const RemoteSyncConfigurationException('远程 revision 大小无效。');
    }
    final hash = await _sha256.hash(bytes);
    final contentHash = _hex(hash.bytes);
    final key = idempotencyKey ?? _randomToken(24);
    final response = await _send(
      method: 'PUT',
      path: '/v1/vault/revisions/$revision',
      deviceToken: deviceToken,
      binaryBody: bytes,
      maxResponseBytes: remoteSyncMaxJsonBytes,
      headers: {
        'X-Cipherbook-Base-Revision': '$baseRevision',
        'X-Cipherbook-Parent-Hash': parentHash,
        'X-Cipherbook-Content-SHA256': contentHash,
        'Idempotency-Key': key,
      },
    );
    if (response.statusCode == HttpStatus.conflict) {
      final error = _decodeError(response);
      final rawHead = error.json['head'];
      if (rawHead is! Map<String, dynamic>) {
        throw _httpException(response, error);
      }
      throw RemoteSyncConflictException(
        code: error.code,
        message: error.message,
        head: RemoteSyncHead.fromJson(rawHead),
      );
    }
    if (response.statusCode == HttpStatus.noContent) {
      return getHead(deviceToken);
    }
    return RemoteSyncHead.fromJson(
      _decodeObject(response, expectedStatus: HttpStatus.created),
    );
  }

  Future<_RemoteHttpResponse> _send({
    required String method,
    required String path,
    String? deviceToken,
    Map<String, String> headers = const {},
    Map<String, dynamic>? jsonBody,
    Uint8List? binaryBody,
    int maxResponseBytes = remoteSyncMaxJsonBytes,
  }) async {
    final client = _clientFactory()
      ..connectionTimeout = connectionTimeout
      ..userAgent = 'Cipherbook-RemoteSync/$remoteSyncProtocolVersion';
    try {
      final request = await client
          .openUrl(method, _uri(path))
          .timeout(connectionTimeout);
      request
        ..followRedirects = false
        ..persistentConnection = false;
      request.headers.set(HttpHeaders.acceptHeader, '*/*');
      if (deviceToken != null) {
        if (deviceToken.trim().length < 32) {
          throw const RemoteSyncConfigurationException('设备 token 无效。');
        }
        request.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer ${deviceToken.trim()}',
        );
      }
      for (final entry in headers.entries) {
        request.headers.set(entry.key, entry.value);
      }
      if (jsonBody != null) {
        final bytes = utf8.encode(jsonEncode(jsonBody));
        request.headers.contentType = ContentType.json;
        request.headers.contentLength = bytes.length;
        request.add(bytes);
      } else if (binaryBody != null) {
        request.headers.contentType = ContentType.binary;
        request.headers.contentLength = binaryBody.length;
        request.add(binaryBody);
      } else {
        request.headers.contentLength = 0;
      }

      final response = await request.close().timeout(requestTimeout);
      final responseBytes = await _readLimited(
        response,
        maxResponseBytes,
      ).timeout(requestTimeout);
      final responseHeaders = <String, String>{};
      response.headers.forEach((name, values) {
        if (values.isNotEmpty) {
          responseHeaders[name.toLowerCase()] = values.first;
        }
      });
      return _RemoteHttpResponse(
        statusCode: response.statusCode,
        headers: responseHeaders,
        body: responseBytes,
      );
    } on RemoteSyncException {
      rethrow;
    } on TimeoutException {
      throw const RemoteSyncException('连接远程同步服务器超时。');
    } on SocketException {
      throw const RemoteSyncException('无法连接远程同步服务器。');
    } on HandshakeException {
      throw const RemoteSyncException('远程同步服务器 HTTPS 证书验证失败。');
    } on HttpException {
      throw const RemoteSyncException('远程同步 HTTP 请求失败。');
    } on FormatException {
      throw const RemoteSyncException('远程同步服务器地址或响应无效。');
    } finally {
      client.close(force: true);
    }
  }

  Map<String, dynamic> _decodeObject(
    _RemoteHttpResponse response, {
    required int expectedStatus,
  }) {
    _expectStatus(response, expectedStatus);
    try {
      final decoded = jsonDecode(utf8.decode(response.body));
      if (decoded is Map<String, dynamic>) {
        return decoded;
      }
    } on Object {
      // Converted into one stable protocol error below.
    }
    throw const RemoteSyncException('远程同步服务器返回的 JSON 无效。');
  }

  void _expectStatus(_RemoteHttpResponse response, int expectedStatus) {
    if (response.statusCode == expectedStatus) {
      return;
    }
    final decoded = _decodeError(response);
    throw _httpException(response, decoded);
  }

  RemoteSyncHttpException _httpException(
    _RemoteHttpResponse response,
    _RemoteError decoded,
  ) => RemoteSyncHttpException(
    statusCode: response.statusCode,
    code: decoded.code,
    message: decoded.message,
  );

  _RemoteError _decodeError(_RemoteHttpResponse response) {
    try {
      final decoded = jsonDecode(utf8.decode(response.body));
      if (decoded is Map<String, dynamic>) {
        final code = decoded['code'];
        final message = decoded['message'];
        if (code is String && message is String) {
          return _RemoteError(code: code, message: message, json: decoded);
        }
      }
    } on Object {
      // Use the stable fallback below.
    }
    return _RemoteError(
      code: 'http_${response.statusCode}',
      message: '远程同步请求失败（${response.statusCode}）。',
      json: const {},
    );
  }

  Uri _uri(String endpoint) {
    final basePath = baseUri.path == '/'
        ? ''
        : baseUri.path.replaceFirst(RegExp(r'/+$'), '');
    return baseUri.replace(
      path: '$basePath$endpoint',
      query: null,
      fragment: null,
    );
  }

  Future<Uint8List> _readLimited(
    HttpClientResponse response,
    int maxBytes,
  ) async {
    if (response.contentLength > maxBytes) {
      throw const RemoteSyncException('远程同步服务器响应过大。');
    }
    final bytes = BytesBuilder(copy: false);
    var length = 0;
    await for (final chunk in response) {
      length += chunk.length;
      if (length > maxBytes) {
        throw const RemoteSyncException('远程同步服务器响应过大。');
      }
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }

  static Uri _normalizeBaseUri(Uri value) {
    validateRemoteSyncBaseUri(value);
    if (value.hasQuery || value.hasFragment) {
      throw const RemoteSyncConfigurationException('远程同步服务器地址不能包含查询参数或片段。');
    }
    return value;
  }

  static String _hex(List<int> bytes) =>
      bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

  static String _randomToken(int byteCount) {
    final random = Random.secure();
    final bytes = List<int>.generate(byteCount, (_) => random.nextInt(256));
    return base64UrlEncode(bytes).replaceAll('=', '');
  }
}

class _RemoteHttpResponse {
  const _RemoteHttpResponse({
    required this.statusCode,
    required this.headers,
    required this.body,
  });

  final int statusCode;
  final Map<String, String> headers;
  final Uint8List body;

  String? header(String name) => headers[name.toLowerCase()];
}

class _RemoteError {
  const _RemoteError({
    required this.code,
    required this.message,
    required this.json,
  });

  final String code;
  final String message;
  final Map<String, dynamic> json;
}

String _readString(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is String && value.isNotEmpty) {
    return value;
  }
  throw RemoteSyncException('远程同步响应缺少字段：$key');
}

Map<String, dynamic> _readMap(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is Map<String, dynamic>) {
    return value;
  }
  throw RemoteSyncException('远程同步响应字段无效：$key');
}
