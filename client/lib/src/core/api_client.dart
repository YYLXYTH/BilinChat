import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';

import 'call_media.dart';
import 'models.dart';

bool _asBoolValue(dynamic v, [bool fallback = false]) {
  if (v is bool) return v;
  if (v is num) return v != 0;
  if (v is String) return v == 'true' || v == '1';
  return fallback;
}

class ApiException implements Exception {
  final int status;
  final String code;
  final String message;
  final int retryAfterSeconds;

  const ApiException({
    required this.status,
    this.code = '',
    required this.message,
    this.retryAfterSeconds = 0,
  });

  @override
  String toString() => message;
}

String contentTypeForFileName(String fileName) {
  final dot = fileName.lastIndexOf('.');
  final ext = dot >= 0 && dot < fileName.length - 1
      ? fileName.substring(dot + 1).toLowerCase().trim()
      : '';
  const types = <String, String>{
    'jpg': 'image/jpeg',
    'jpeg': 'image/jpeg',
    'png': 'image/png',
    'gif': 'image/gif',
    'webp': 'image/webp',
    'bmp': 'image/bmp',
    'avif': 'image/avif',
    'svg': 'image/svg+xml',
    'mp4': 'video/mp4',
    'webm': 'video/webm',
    'mov': 'video/quicktime',
    'mkv': 'video/x-matroska',
    'm4v': 'video/x-m4v',
    'mp3': 'audio/mpeg',
    'wav': 'audio/wav',
    'm4a': 'audio/mp4',
    'ogg': 'audio/ogg',
    'pdf': 'application/pdf',
    'txt': 'text/plain',
    'log': 'text/plain',
    'md': 'text/markdown',
    'csv': 'text/csv',
    'json': 'application/json',
    'yaml': 'text/yaml',
    'yml': 'text/yaml',
    'zip': 'application/zip',
    'jar': 'application/java-archive',
    '7z': 'application/x-7z-compressed',
    'rar': 'application/vnd.rar',
    'apk': 'application/vnd.android.package-archive',
    'exe': 'application/x-msdownload',
    'html': 'text/html',
    'htm': 'text/html',
    'xhtml': 'application/xhtml+xml',
    'js': 'application/javascript',
    'mjs': 'application/javascript',
    'xml': 'text/xml',
    'doc': 'application/msword',
    'docx': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'xls': 'application/vnd.ms-excel',
    'xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    'ppt': 'application/vnd.ms-powerpoint',
    'pptx': 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  };
  return types[ext] ?? 'application/octet-stream';
}

/// Multipart 上传请求，按已写出的字节数汇报上传进度。
class _ProgressMultipartRequest extends http.MultipartRequest {
  _ProgressMultipartRequest(super.method, super.url, this.onProgress);

  final void Function(int sent, int total)? onProgress;

  @override
  http.ByteStream finalize() {
    final byteStream = super.finalize();
    final total = contentLength;
    final callback = onProgress;
    if (callback == null) return byteStream;
    var sent = 0;
    return http.ByteStream(
      byteStream.transform(
        StreamTransformer<List<int>, List<int>>.fromHandlers(
          handleData: (data, sink) {
            sent += data.length;
            try {
              callback(sent, total);
            } catch (_) {}
            sink.add(data);
          },
        ),
      ),
    );
  }
}

class ApiClient implements CallSfuApi {
  ApiClient({required String baseUrl, String? token, http.Client? httpClient})
    : baseUrl = _stripTrailingSlash(baseUrl),
      token = token,
      client = httpClient ?? http.Client();

  String baseUrl;
  String? token;
  final http.Client client;

  static String _stripTrailingSlash(String url) {
    var s = url.trim();
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  Uri _uri(String path, [Map<String, String>? query]) {
    final raw = path.startsWith('http://') || path.startsWith('https://')
        ? path
        : '$baseUrl${path.startsWith('/') ? path : '/$path'}';
    var uri = Uri.parse(raw);
    if (query != null && query.isNotEmpty) {
      uri = uri.replace(queryParameters: {...uri.queryParameters, ...query});
    }
    return uri;
  }

  Map<String, String> _headers(
    Map<String, String>? extra, {
    bool hasBody = false,
  }) {
    final h = <String, String>{'Accept': 'application/json'};
    final t = token;
    if (t != null && t.isNotEmpty) h['Authorization'] = 'Bearer $t';
    if (hasBody) h['Content-Type'] = 'application/json';
    if (extra != null) h.addAll(extra);
    return h;
  }

  Never _throwForResponse(http.BaseResponse resp, String bodyText) {
    var message = '请求失败 (${resp.statusCode})';
    var code = '';
    if (bodyText.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(bodyText);
        if (decoded is Map) {
          final err = decoded['error'];
          if (err != null && '$err'.trim().isNotEmpty) message = '$err';
          if (decoded['code'] != null) code = '${decoded['code']}';
        }
      } catch (_) {}
    }
    var retryAfter = 0;
    if (resp.statusCode == 429) {
      final headerVal = resp.headers['retry-after'];
      retryAfter = int.tryParse(headerVal ?? '') ?? 60;
      if (retryAfter <= 0) retryAfter = 60;
    }
    throw ApiException(
      status: resp.statusCode,
      code: code,
      message: message,
      retryAfterSeconds: retryAfter,
    );
  }

  dynamic _decodeBody(http.Response resp) {
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      _throwForResponse(resp, resp.body);
    }
    if (resp.bodyBytes.isEmpty) return <String, dynamic>{};
    try {
      return jsonDecode(resp.body);
    } catch (_) {
      return resp.body;
    }
  }

  static bool _looksLikeTimeout(String message) {
    final m = message.toLowerCase();
    return m.contains('timed out') || m.contains('timeout');
  }

  /// Maps transport / IO failures to user-facing [ApiException]s. Transport
  /// failures are classified precisely (timeout, DNS, refused connection, no
  /// network, TLS/certificate, cancelled) while malformed payloads and
  /// serialization errors keep their own distinct codes.
  Never _networkError(Object e) {
    const timeoutMessage = '请求超时，请检查网络连接或服务器状态';
    if (e is TimeoutException) {
      throw const ApiException(
        status: 0,
        code: 'TIMEOUT',
        message: timeoutMessage,
      );
    }
    if (e is HandshakeException || e is TlsException) {
      throw const ApiException(
        status: 0,
        code: 'TLS_ERROR',
        message: '安全连接失败（TLS 握手或证书校验未通过）',
      );
    }
    if (e is SocketException) {
      final detail = '${e.message} ${e.osError?.message ?? ''}'.toLowerCase();
      final code = e.osError?.errorCode;
      if (detail.contains('failed host lookup') ||
          detail.contains('name or service not known') ||
          detail.contains('nodename nor servname') ||
          detail.contains('no address associated') ||
          code == 11001 ||
          code == -2) {
        throw const ApiException(
          status: 0,
          code: 'DNS_ERROR',
          message: '无法解析服务器地址，请检查域名或 DNS 设置',
        );
      }
      if (detail.contains('connection refused') ||
          code == 10061 ||
          code == 111 ||
          code == 61) {
        throw const ApiException(
          status: 0,
          code: 'CONNECTION_REFUSED',
          message: '服务器拒绝连接，请确认服务已启动且端口正确',
        );
      }
      if (detail.contains('network is unreachable') ||
          detail.contains('network is down') ||
          detail.contains('no route to host') ||
          detail.contains('host is unreachable') ||
          code == 10051 ||
          code == 10064 ||
          code == 10065 ||
          code == 101 ||
          code == 113 ||
          code == 51 ||
          code == 65) {
        throw const ApiException(
          status: 0,
          code: 'NO_NETWORK',
          message: '网络不可用，请检查网络连接',
        );
      }
      if (_looksLikeTimeout(detail)) {
        throw const ApiException(
          status: 0,
          code: 'TIMEOUT',
          message: timeoutMessage,
        );
      }
      throw ApiException(
        status: 0,
        code: 'NETWORK_ERROR',
        message: '网络连接失败：${e.message}',
        retryAfterSeconds: 0,
      );
    }
    if (e is http.ClientException) {
      final msg = e.message.toLowerCase();
      if (msg.contains('abort') ||
          msg.contains('cancel') ||
          msg.contains('client is closed') ||
          msg.contains('client is already closed')) {
        throw const ApiException(
          status: 0,
          code: 'CANCELLED',
          message: '请求已取消',
        );
      }
      if (_looksLikeTimeout(msg)) {
        throw const ApiException(
          status: 0,
          code: 'TIMEOUT',
          message: timeoutMessage,
        );
      }
      throw ApiException(
        status: 0,
        code: 'NETWORK_ERROR',
        message: '网络请求失败：${e.message}',
      );
    }
    if (e is HttpException) {
      final msg = e.message.toLowerCase();
      if (_looksLikeTimeout(msg)) {
        throw const ApiException(
          status: 0,
          code: 'TIMEOUT',
          message: timeoutMessage,
        );
      }
      throw ApiException(
        status: 0,
        code: 'NETWORK_ERROR',
        message: '网络连接失败：${e.message}',
      );
    }
    if (e is IOException) {
      throw ApiException(
        status: 0,
        code: 'NETWORK_ERROR',
        message: '网络连接失败：$e',
      );
    }
    if (e is FormatException) {
      throw ApiException(
        status: 0,
        code: 'BAD_RESPONSE',
        message: '服务器返回数据格式异常：${e.message}',
      );
    }
    if (e is JsonUnsupportedObjectError) {
      throw const ApiException(
        status: 0,
        code: 'ENCODE_ERROR',
        message: '请求数据编码失败',
      );
    }
    throw ApiException(
      status: 0,
      code: 'UNEXPECTED_ERROR',
      message: '请求处理失败：$e',
    );
  }

  Future<dynamic> get(
    String path, {
    Map<String, String>? query,
    Map<String, String>? headers,
  }) async {
    try {
      final resp = await client
          .get(_uri(path, query), headers: _headers(headers))
          .timeout(const Duration(seconds: 20));
      return _decodeBody(resp);
    } on ApiException {
      rethrow;
    } catch (e) {
      _networkError(e);
    }
  }

  Future<dynamic> post(String path, [Object? body]) async {
    try {
      final encoded = body != null ? jsonEncode(body) : null;
      final resp = await client
          .post(
            _uri(path),
            headers: _headers(null, hasBody: body != null),
            body: encoded,
          )
          .timeout(const Duration(seconds: 20));
      return _decodeBody(resp);
    } on ApiException {
      rethrow;
    } catch (e) {
      _networkError(e);
    }
  }

  Future<dynamic> patch(String path, [Object? body]) async {
    try {
      final encoded = body != null ? jsonEncode(body) : null;
      final resp = await client
          .patch(
            _uri(path),
            headers: _headers(null, hasBody: body != null),
            body: encoded,
          )
          .timeout(const Duration(seconds: 20));
      return _decodeBody(resp);
    } on ApiException {
      rethrow;
    } catch (e) {
      _networkError(e);
    }
  }

  Future<dynamic> delete(String path, [Object? body]) async {
    try {
      final encoded = body != null ? jsonEncode(body) : null;
      final resp = await client
          .delete(
            _uri(path),
            headers: _headers(null, hasBody: body != null),
            body: encoded,
          )
          .timeout(const Duration(seconds: 20));
      return _decodeBody(resp);
    } on ApiException {
      rethrow;
    } catch (e) {
      _networkError(e);
    }
  }

  Future<Map<String, dynamic>> bootstrapWithCache({
    String? etag,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    try {
      final headers = <String, String>{};
      if (etag != null && etag.isNotEmpty) headers['If-None-Match'] = etag;
      final resp = await client
          .get(_uri('/api/bootstrap'), headers: _headers(headers))
          .timeout(timeout);
      final respEtag = resp.headers['etag'];
      if (resp.statusCode == 304) {
        return <String, dynamic>{
          'notModified': true,
          if (respEtag != null)
            'etag': respEtag
          else if (etag != null)
            'etag': etag,
        };
      }
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        _throwForResponse(resp, resp.body);
      }
      final decoded = jsonDecode(resp.body);
      final map = decoded is Map
          ? Map<String, dynamic>.from(decoded)
          : <String, dynamic>{};
      if (respEtag != null) map['etag'] = respEtag;
      return map;
    } on ApiException {
      rethrow;
    } catch (e) {
      _networkError(e);
    }
  }

  Future<SiteInfo> fetchSite() async {
    final body = await get('/api/site');
    return SiteInfo.fromJson(
      body is Map ? Map<String, dynamic>.from(body) : null,
    );
  }

  String absoluteUrl(String pathOrUrl) {
    if (pathOrUrl.isEmpty) return '';
    if (pathOrUrl.startsWith('http://') || pathOrUrl.startsWith('https://')) {
      return pathOrUrl;
    }
    return '$baseUrl${pathOrUrl.startsWith('/') ? pathOrUrl : '/$pathOrUrl'}';
  }

  Future<Attachment> uploadFile({
    required String filePath,
    required String fileName,
    required String purpose,
    int? width,
    int? height,
    void Function(int sent, int total)? onProgress,
    Duration uploadTimeout = const Duration(seconds: 60),
  }) async {
    try {
      final req = _ProgressMultipartRequest(
        'POST',
        _uri('/api/upload'),
        onProgress,
      );
      final t = token;
      if (t != null && t.isNotEmpty) req.headers['Authorization'] = 'Bearer $t';
      req.fields['purpose'] = purpose;
      if (width != null) req.fields['width'] = '$width';
      if (height != null) req.fields['height'] = '$height';
      req.files.add(
        await http.MultipartFile.fromPath(
          'file',
          filePath,
          filename: fileName,
          contentType: MediaType.parse(contentTypeForFileName(fileName)),
        ),
      );
      onProgress?.call(0, req.contentLength);
      // One timeout must cover the whole exchange: sending the body, waiting
      // for response headers, and reading the response body. Otherwise a
      // server that stalls mid-body could hang the upload forever.
      Future<http.Response> sendAndRead() async {
        final streamed = await client.send(req);
        return http.Response.fromStream(streamed);
      }

      final resp = await sendAndRead().timeout(uploadTimeout);
      final data = _decodeBody(resp);
      if (data is Map) {
        final file = data['file'];
        return Attachment.fromJson(
          file is Map ? Map<String, dynamic>.from(file) : null,
        );
      }
      return Attachment.fromJson(null);
    } on ApiException {
      rethrow;
    } catch (e) {
      _networkError(e);
    }
  }

  static List<Map<String, dynamic>> _mapList(dynamic value) {
    if (value is! List) return <Map<String, dynamic>>[];
    return value
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m))
        .toList();
  }

  static Map<String, dynamic> _asMap(dynamic value) {
    return value is Map
        ? Map<String, dynamic>.from(value)
        : <String, dynamic>{};
  }

  Future<Map<String, dynamic>> adminOverview() async {
    return _asMap(await get('/api/admin/overview'));
  }

  Future<List<Map<String, dynamic>>> adminUsers() async {
    final body = await get('/api/admin/users');
    return _mapList(body is Map ? body['users'] : null);
  }

  Future<Map<String, dynamic>> createAdminUser({
    required String username,
    required String password,
    String? displayName,
    bool? isAdmin,
  }) async {
    final body = await post('/api/admin/users', <String, dynamic>{
      'username': username,
      'password': password,
      if (displayName != null && displayName.isNotEmpty)
        'displayName': displayName,
      if (isAdmin != null) 'isAdmin': isAdmin,
    });
    return _asMap(body);
  }

  Future<void> updateAdminUser(
    int userId, {
    bool? isDisabled,
    String? displayName,
    bool? isAdmin,
  }) async {
    await patch('/api/admin/users/$userId', <String, dynamic>{
      if (isDisabled != null) 'isDisabled': isDisabled,
      if (displayName != null) 'displayName': displayName,
      if (isAdmin != null) 'isAdmin': isAdmin,
    });
  }

  Future<void> resetAdminUserPassword(int userId, String password) async {
    await post('/api/admin/users/$userId/reset-password', <String, dynamic>{
      'password': password,
    });
  }

  Future<void> deleteAdminUser(int userId) async {
    await delete('/api/admin/users/$userId');
  }

  Future<void> deleteAdminChannel(int channelId) async {
    await delete('/api/admin/channels/$channelId');
  }

  Future<void> deleteAdminDm(int dmId) async {
    await delete('/api/admin/dms/$dmId');
  }

  Future<List<Map<String, dynamic>>> adminMessagesSearch({
    String keyword = '',
    int? channelId,
    int? userId,
    String? kind,
  }) async {
    final query = <String, String>{
      if (keyword.trim().isNotEmpty) 'keyword': keyword.trim(),
      if (channelId != null) 'channelId': '$channelId',
      if (userId != null) 'userId': '$userId',
      if (kind != null && kind.isNotEmpty) 'kind': kind,
    };
    final body = await get(
      '/api/admin/messages/search',
      query: query.isEmpty ? null : query,
    );
    return _mapList(body is Map ? body['messages'] : null);
  }

  Future<List<Map<String, dynamic>>> adminRoomMessages(
    String kind,
    int roomId, {
    int? before,
  }) async {
    final body = await get(
      '/api/admin/rooms/$kind/$roomId/messages',
      query: before != null ? <String, String>{'before': '$before'} : null,
    );
    return _mapList(body is Map ? body['messages'] : null);
  }

  Future<void> deleteAdminMessage(int messageId) async {
    await delete('/api/admin/messages/$messageId');
  }

  /// 撤回消息（普通成员 2 分钟内仅可撤回自己的消息；群主/管理员可撤回任意消息）。
  Future<void> recallMessage(int messageId) async {
    await delete('/api/messages/$messageId');
  }

  Future<List<Map<String, dynamic>>> activeCalls() async {
    final body = await get('/api/calls/active');
    return _mapList(body is Map ? body['calls'] : null);
  }

  Future<Map<String, dynamic>> createCall({
    required int channelId,
    required String channelKind,
    required String kind,
    required List<int> inviteUserIds,
  }) async {
    final body = await post('/api/calls', {
      'channelId': channelId,
      'channelKind': channelKind,
      'kind': kind,
      'inviteUserIds': inviteUserIds,
    });
    return _asMap(body is Map ? body['call'] : null);
  }

  Future<void> endCall(int callId) async {
    await post('/api/calls/$callId/end');
  }

  Map<String, dynamic> _asJsonMap(dynamic body) =>
      body is Map ? Map<String, dynamic>.from(body) : <String, dynamic>{};

  @override
  Future<Map<String, dynamic>> callSfuJoin(int callId) async {
    return _asJsonMap(
      await post('/api/calls/$callId/sfu/join', <String, dynamic>{}),
    );
  }

  @override
  Future<Map<String, dynamic>> callSfuPublish(
    int callId, {
    required String generation,
    required Map<String, dynamic> sessionDescription,
    required List<Map<String, dynamic>> tracks,
  }) async {
    return _asJsonMap(
      await post('/api/calls/$callId/sfu/publish', <String, dynamic>{
        'generation': generation,
        'sessionDescription': sessionDescription,
        'tracks': tracks,
      }),
    );
  }

  @override
  Future<Map<String, dynamic>> callSfuUnpublish(
    int callId, {
    required String generation,
    required String publicationId,
  }) async {
    return _asJsonMap(
      await post('/api/calls/$callId/sfu/unpublish', <String, dynamic>{
        'generation': generation,
        'publicationId': publicationId,
      }),
    );
  }

  @override
  Future<Map<String, dynamic>> callSfuSync(
    int callId, {
    required String generation,
  }) async {
    return _asJsonMap(
      await post('/api/calls/$callId/sfu/sync', <String, dynamic>{
        'generation': generation,
      }),
    );
  }

  @override
  Future<Map<String, dynamic>> callSfuRenegotiate(
    int callId, {
    required String generation,
    required Map<String, dynamic> sessionDescription,
  }) async {
    return _asJsonMap(
      await post('/api/calls/$callId/sfu/renegotiate', <String, dynamic>{
        'generation': generation,
        'sessionDescription': sessionDescription,
      }),
    );
  }

  @override
  Future<Map<String, dynamic>> callSfuLeave(
    int callId, {
    String? generation,
  }) async {
    return _asJsonMap(
      await post('/api/calls/$callId/sfu/leave', <String, dynamic>{
        if (generation != null && generation.isNotEmpty)
          'generation': generation,
      }),
    );
  }

  Future<Map<String, dynamic>> adminGetSiteSettings() async {
    final body = await get('/api/admin/site-settings');
    return _asMap(body is Map ? body['site'] : null);
  }

  Future<Map<String, dynamic>> adminUpdateSiteSettings({
    String? siteName,
    String? siteIconUrl,
    bool? allowPublicRegister,
    int? maxMessageLength,
    int? messageRetentionDays,
    int? softDeleteRetentionDays,
    int? gcBatchSize,
    int? gcMaxBatchesPerRun,
    String? allowedFileTypes,
    int? maxUploadMb,
    String? ntfyAllowedHosts,
    bool? allowLocalPush,
    String? clientDeepLinkBase,
  }) async {
    final body = await patch('/api/admin/site-settings', <String, dynamic>{
      if (siteName != null) 'siteName': siteName,
      if (siteIconUrl != null) 'siteIconUrl': siteIconUrl,
      if (allowPublicRegister != null)
        'allowPublicRegister': allowPublicRegister,
      if (maxMessageLength != null) 'maxMessageLength': maxMessageLength,
      if (messageRetentionDays != null)
        'messageRetentionDays': messageRetentionDays,
      if (softDeleteRetentionDays != null)
        'softDeleteRetentionDays': softDeleteRetentionDays,
      if (gcBatchSize != null) 'gcBatchSize': gcBatchSize,
      if (gcMaxBatchesPerRun != null) 'gcMaxBatchesPerRun': gcMaxBatchesPerRun,
      if (allowedFileTypes != null) 'allowedFileTypes': allowedFileTypes,
      if (maxUploadMb != null) 'maxUploadMb': maxUploadMb,
      if (ntfyAllowedHosts != null) 'ntfyAllowedHosts': ntfyAllowedHosts,
      if (allowLocalPush != null) 'allowLocalPush': allowLocalPush,
      if (clientDeepLinkBase != null) 'clientDeepLinkBase': clientDeepLinkBase,
    });
    return _asMap(body is Map ? body['site'] : null);
  }

  Future<List<Map<String, dynamic>>> adminRegisterLinks() async {
    final body = await get('/api/admin/register-links');
    return _mapList(body is Map ? body['invites'] : null);
  }

  Future<Map<String, dynamic>> createAdminRegisterLink(String note) async {
    final body = await post('/api/admin/register-links', <String, dynamic>{
      'note': note,
    });
    return _asMap(body is Map ? body['invite'] : null);
  }

  Future<void> revokeAdminRegisterLink(int inviteId) async {
    await delete('/api/admin/register-links/$inviteId');
  }

  Future<List<Map<String, dynamic>>> adminChannels() async {
    final body = await get('/api/admin/channels');
    return _mapList(body is Map ? body['channels'] : null);
  }

  Future<List<Map<String, dynamic>>> adminDms() async {
    final body = await get('/api/admin/dms');
    return _mapList(body is Map ? body['dms'] : null);
  }

  // -------------------------------------------------------------------------
  // Web-v3 room settings, membership, files, essences, search & context
  // -------------------------------------------------------------------------

  Future<RoomSettings> updateChannelPreferences(
    int channelId, {
    String? remark,
    bool? isPinned,
    String? notifyMode,
  }) async {
    final body = await patch(
      '/api/channels/$channelId/preferences',
      <String, dynamic>{
        if (remark != null) 'remark': remark,
        if (isPinned != null) 'isPinned': isPinned,
        if (notifyMode != null) 'notifyMode': notifyMode,
      },
    );
    final map = _asMap(body is Map ? body['settings'] : null);
    return RoomSettings.fromJson(map.isEmpty ? null : map);
  }

  Future<Map<String, dynamic>> clearChannelHistory(int channelId) async {
    final body = await post('/api/channels/$channelId/clear-history');
    return _asMap(body);
  }

  Future<UserInfo> updateMyMembership(
    int channelId, {
    String? nickname,
    String? title,
  }) async {
    final body = await patch(
      '/api/channels/$channelId/my-membership',
      <String, dynamic>{
        if (nickname != null) 'nickname': nickname,
        if (title != null) 'title': title,
      },
    );
    return UserInfo.fromJson(
      body is Map && body['member'] is Map
          ? Map<String, dynamic>.from(body['member'] as Map)
          : null,
    );
  }

  Future<UserInfo> setMemberTitle(
    int channelId,
    int userId,
    String title,
  ) async {
    final body = await patch(
      '/api/channels/$channelId/members/$userId/title',
      <String, dynamic>{'title': title},
    );
    return UserInfo.fromJson(
      body is Map && body['member'] is Map
          ? Map<String, dynamic>.from(body['member'] as Map)
          : null,
    );
  }

  Future<void> leaveChannel(int channelId) async {
    await post('/api/channels/$channelId/leave');
  }

  Future<List<UserInfo>> transferChannelOwner(int channelId, int userId) async {
    final body = await post(
      '/api/channels/$channelId/transfer-owner',
      <String, dynamic>{'userId': userId},
    );
    return _mapList(body is Map ? body['members'] : null)
        .map(UserInfo.fromJson)
        .toList();
  }

  Future<void> inviteMembers(int channelId, List<int> userIds) async {
    await post('/api/channels/$channelId/invite', <String, dynamic>{
      'userIds': userIds,
    });
  }

  Future<void> removeMember(int channelId, int userId) async {
    await delete('/api/channels/$channelId/members/$userId');
  }

  Future<RoomFileList> getChannelFiles(
    int channelId, {
    String kind = 'all',
    String keyword = '',
    int? before,
    int limit = 30,
  }) async {
    final query = <String, String>{
      'kind': kind,
      if (keyword.trim().isNotEmpty) 'keyword': keyword.trim(),
      if (before != null) 'before': '$before',
      'limit': '$limit',
    };
    final body = await get('/api/channels/$channelId/files', query: query);
    final map = body is Map
        ? Map<String, dynamic>.from(body)
        : <String, dynamic>{};
    final files = _mapList(map['files']).map(RoomFile.fromJson).toList();
    return RoomFileList(files: files, hasMore: _asBoolValue(map['hasMore']));
  }

  Future<RoomEssenceList> getChannelEssences(
    int channelId, {
    int? before,
    int limit = 30,
  }) async {
    final query = <String, String>{
      if (before != null) 'before': '$before',
      'limit': '$limit',
    };
    final body = await get('/api/channels/$channelId/essences', query: query);
    final map = body is Map
        ? Map<String, dynamic>.from(body)
        : <String, dynamic>{};
    final essences = _mapList(map['essences'])
        .map((m) => Message.fromJson(m))
        .toList();
    return RoomEssenceList(
      essences: essences,
      hasMore: _asBoolValue(map['hasMore']),
    );
  }

  static List<ChannelAnnouncement> _parseAnnouncements(dynamic body) {
    final items = body is Map ? body['items'] : null;
    return _mapList(items).map(ChannelAnnouncement.fromJson).toList();
  }

  Future<List<ChannelAnnouncement>> fetchChannelAnnouncements(
    int channelId,
  ) async {
    final body = await get('/api/channels/$channelId/announcements');
    return _parseAnnouncements(body);
  }

  Future<List<ChannelAnnouncement>> createChannelAnnouncement(
    int channelId,
    String content,
  ) async {
    final body = await post(
      '/api/channels/$channelId/announcements',
      <String, dynamic>{'content': content},
    );
    return _parseAnnouncements(body);
  }

  Future<List<ChannelAnnouncement>> deleteChannelAnnouncement(
    int channelId,
    int announcementId,
  ) async {
    final body = await delete(
      '/api/channels/$channelId/announcements/$announcementId',
    );
    return _parseAnnouncements(body);
  }

  Future<void> addChannelEssence(int channelId, int messageId) async {
    await post('/api/channels/$channelId/essences', <String, dynamic>{
      'messageId': messageId,
    });
  }

  Future<void> removeChannelEssence(int channelId, int messageId) async {
    await delete('/api/channels/$channelId/essences/$messageId');
  }

  Future<MessageSearchResults> searchMessages({
    String keyword = '',
    int? roomId,
    String? kind,
    int? before,
    int limit = 30,
  }) async {
    final query = <String, String>{
      if (keyword.trim().isNotEmpty) 'keyword': keyword.trim(),
      if (roomId != null) 'roomId': '$roomId',
      if (kind != null && kind.isNotEmpty) 'kind': kind,
      if (before != null) 'before': '$before',
      'limit': '$limit',
    };
    final body = await get('/api/messages/search', query: query);
    final map = body is Map
        ? Map<String, dynamic>.from(body)
        : <String, dynamic>{};
    final hits = _mapList(map['messages'])
        .map(MessageSearchHit.fromJson)
        .toList();
    return MessageSearchResults(
      hits: hits,
      hasMore: _asBoolValue(map['hasMore']),
    );
  }

  Future<MessageContext> getMessageContext({
    required int roomId,
    required int messageId,
    int limit = 15,
  }) async {
    final body = await get(
      '/api/messages/context',
      query: <String, String>{
        'roomId': '$roomId',
        'messageId': '$messageId',
        'limit': '$limit',
      },
    );
    final map = body is Map
        ? Map<String, dynamic>.from(body)
        : <String, dynamic>{};
    final messages = _mapList(map['messages'])
        .map((m) => Message.fromJson(m, roomId: roomId))
        .toList();
    return MessageContext(
      messages: messages,
      hasMoreBefore: _asBoolValue(map['hasMoreBefore']),
      hasMoreAfter: _asBoolValue(map['hasMoreAfter']),
    );
  }

  Future<Map<String, dynamic>> updateMyPreferences({
    required bool pushIncludePreview,
  }) async {
    final body = await patch('/api/me/preferences', <String, dynamic>{
      'pushIncludePreview': pushIncludePreview,
    });
    return _asMap(body);
  }
}
