import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../models/chat_models.dart';

class ApiException implements Exception {
  final int statusCode;
  final String message;

  const ApiException(this.statusCode, this.message);

  @override
  String toString() => message;
}

class AuthResult {
  final String token;
  final ChatUser user;

  const AuthResult({required this.token, required this.user});
}

class MessagePage {
  final List<ChatMessage> messages;
  final bool hasMore;

  const MessagePage({required this.messages, required this.hasMore});
}

class ChatApiClient {
  final String serverUrl;
  final String token;

  ChatApiClient({required String serverUrl, this.token = ''})
      : serverUrl = normalizeServerUrl(serverUrl);

  Uri _uri(String path, [Map<String, String>? query]) {
    final base = Uri.parse(serverUrl);
    return base.replace(
      path: '${base.path}$path',
      queryParameters: query == null || query.isEmpty ? null : query,
    );
  }

  Map<String, String> _headers({bool jsonBody = false}) {
    final map = <String, String>{};
    if (token.isNotEmpty) {
      map['Authorization'] = 'Bearer $token';
    }
    if (jsonBody) {
      map['Content-Type'] = 'application/json; charset=utf-8';
    }
    return map;
  }

  Map<String, dynamic> _decodeResponse(http.Response resp) {
    final text = utf8.decode(resp.bodyBytes);
    Map<String, dynamic> data = {};
    if (text.isNotEmpty) {
      try {
        final decoded = jsonDecode(text);
        if (decoded is Map<String, dynamic>) {
          data = decoded;
        }
      } catch (_) {
        data = {'detail': text};
      }
    }
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      final detail = data['detail']?.toString() ?? '请求失败 (${resp.statusCode})';
      throw ApiException(resp.statusCode, detail);
    }
    return data;
  }

  Future<ServerConfig> fetchConfig() async {
    final resp = await http
        .get(_uri('/api/config'), headers: _headers())
        .timeout(const Duration(seconds: 5));
    final data = _decodeResponse(resp);
    return ServerConfig.fromJson(data);
  }

  Future<AuthResult> register({
    required String username,
    required String password,
    required String nickname,
    String inviteCode = '',
  }) async {
    final payload = <String, dynamic>{
      'username': username,
      'password': password,
      'nickname': nickname,
    };
    if (inviteCode.trim().isNotEmpty) {
      payload['invite_code'] = inviteCode.trim();
    }
    final resp = await http
        .post(
          _uri('/api/auth/register'),
          headers: _headers(jsonBody: true),
          body: jsonEncode(payload),
        )
        .timeout(const Duration(seconds: 12));
    final data = _decodeResponse(resp);
    return AuthResult(
      token: data['token'].toString(),
      user: ChatUser.fromJson(data['user'] as Map<String, dynamic>),
    );
  }

  Future<AuthResult> login({
    required String username,
    required String password,
  }) async {
    final resp = await http
        .post(
          _uri('/api/auth/login'),
          headers: _headers(jsonBody: true),
          body: jsonEncode({
            'username': username,
            'password': password,
          }),
        )
        .timeout(const Duration(seconds: 12));
    final data = _decodeResponse(resp);
    return AuthResult(
      token: data['token'].toString(),
      user: ChatUser.fromJson(data['user'] as Map<String, dynamic>),
    );
  }

  Future<void> logout() async {
    try {
      await http
          .post(_uri('/api/auth/logout'), headers: _headers())
          .timeout(const Duration(seconds: 2));
    } catch (_) {
      // Ignore network failure on local logout.
    }
  }

  Future<ChatUser> fetchMe() async {
    final resp = await http
        .get(_uri('/api/me'), headers: _headers())
        .timeout(const Duration(seconds: 5));
    final data = _decodeResponse(resp);
    return ChatUser.fromJson(data['user'] as Map<String, dynamic>);
  }

  Future<List<ChatUser>> fetchMembers() async {
    final resp = await http
        .get(_uri('/api/members'), headers: _headers())
        .timeout(const Duration(seconds: 8));
    final data = _decodeResponse(resp);
    final raw = (data['members'] ?? data['users']) as List<dynamic>? ?? const [];
    return raw
        .whereType<Map<String, dynamic>>()
        .map(ChatUser.fromJson)
        .toList();
  }

  Future<ChatUser> updateNickname(String nickname) async {
    final resp = await http
        .patch(
          _uri('/api/me/profile'),
          headers: _headers(jsonBody: true),
          body: jsonEncode({'nickname': nickname}),
        )
        .timeout(const Duration(seconds: 10));
    final data = _decodeResponse(resp);
    return ChatUser.fromJson(data['user'] as Map<String, dynamic>);
  }

  Future<void> changePassword({
    required String oldPassword,
    required String newPassword,
  }) async {
    final resp = await http
        .patch(
          _uri('/api/me/password'),
          headers: _headers(jsonBody: true),
          body: jsonEncode({
            'old_password': oldPassword,
            'new_password': newPassword,
          }),
        )
        .timeout(const Duration(seconds: 10));
    _decodeResponse(resp);
  }

  Future<ChatUser> uploadAvatar(String filePath) async {
    final req = http.MultipartRequest('POST', _uri('/api/me/avatar'));
    req.headers.addAll(_headers());
    req.files.add(await http.MultipartFile.fromPath('file', filePath));
    final streamed = await req.send().timeout(const Duration(seconds: 25));
    final resp = await http.Response.fromStream(streamed);
    final data = _decodeResponse(resp);
    return ChatUser.fromJson(data['user'] as Map<String, dynamic>);
  }

  Future<MessagePage> fetchMessages({
    int? beforeId,
    int? afterId,
    int limit = 40,
  }) async {
    final safeLimit = limit.clamp(1, 100);
    final query = <String, String>{'limit': '$safeLimit'};
    if (beforeId != null) query['before_id'] = '$beforeId';
    if (afterId != null && afterId > 0) query['after_id'] = '$afterId';

    final resp = await http
        .get(_uri('/api/messages', query), headers: _headers())
        .timeout(const Duration(seconds: 12));
    final data = _decodeResponse(resp);
    final rawList = (data['messages'] as List<dynamic>? ?? const []);
    final items = rawList
        .map((e) => ChatMessage.fromJson(e as Map<String, dynamic>))
        .toList();
    return MessagePage(
      messages: items,
      hasMore: data['has_more'] == true,
    );
  }

  Future<ChatMessage> sendTextHttp(
    String content, {
    int? replyToId,
    List<int>? mentions,
  }) async {
    final payload = <String, dynamic>{'content': content};
    if (replyToId != null) {
      payload['reply_to_id'] = replyToId;
    }
    if (mentions != null && mentions.isNotEmpty) {
      payload['mentions'] = mentions;
    }
    final resp = await http
        .post(
          _uri('/api/messages/text'),
          headers: _headers(jsonBody: true),
          body: jsonEncode(payload),
        )
        .timeout(const Duration(seconds: 10));
    final data = _decodeResponse(resp);
    return ChatMessage.fromJson(data['message'] as Map<String, dynamic>);
  }

  Future<ChatMessage> uploadChatImage(
    String filePath, {
    int? replyToId,
  }) async {
    final req = http.MultipartRequest('POST', _uri('/api/messages/image'));
    req.headers.addAll(_headers());
    if (replyToId != null) {
      req.fields['reply_to_id'] = '$replyToId';
    }
    req.files.add(await http.MultipartFile.fromPath('file', filePath));
    final streamed = await req.send().timeout(const Duration(seconds: 35));
    final resp = await http.Response.fromStream(streamed);
    final data = _decodeResponse(resp);
    return ChatMessage.fromJson(data['message'] as Map<String, dynamic>);
  }

  Future<int> recallMessage(int messageId) async {
    final resp = await http
        .post(_uri('/api/messages/$messageId/recall'), headers: _headers())
        .timeout(const Duration(seconds: 10));
    final data = _decodeResponse(resp);
    final rawTs = data['recalled_at'] ??
        (data['message'] is Map<String, dynamic>
            ? (data['message'] as Map<String, dynamic>)['recalled_at']
            : null);
    return (rawTs as num?)?.toInt() ?? DateTime.now().millisecondsSinceEpoch;
  }

  Future<Uint8List> downloadBytes(String url) async {
    final resp = await http
        .get(Uri.parse(url))
        .timeout(const Duration(seconds: 30));
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw ApiException(resp.statusCode, '图片下载失败 (${resp.statusCode})');
    }
    return resp.bodyBytes;
  }
}
