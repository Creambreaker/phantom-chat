import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/web_socket_channel.dart';

import '../models/chat_models.dart';

class ChatWsClient {
  final String serverUrl;
  final String token;

  final void Function(bool connected) onConnectionChanged;
  final void Function(ChatMessage message) onMessage;
  final void Function(List<ChatUser> onlineUsers) onPresence;
  final void Function(ChatUser updatedUser) onProfileUpdated;
  final void Function() onUnauthorized;
  final void Function(
    int messageId,
    int recalledAt,
    int userId,
    String nickname,
  )? onMessageRecalled;
  final void Function(int userId)? onUserDeleted;

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _sub;
  Timer? _pingTimer;
  Timer? _reconnectTimer;
  bool _disposed = false;
  bool _connected = false;
  int _reconnectSeconds = 1;

  ChatWsClient({
    required String serverUrl,
    required this.token,
    required this.onConnectionChanged,
    required this.onMessage,
    required this.onPresence,
    required this.onProfileUpdated,
    required this.onUnauthorized,
    this.onMessageRecalled,
    this.onUserDeleted,
  }) : serverUrl = normalizeServerUrl(serverUrl);

  bool get isConnected => _connected;

  Uri _wsUri() {
    final httpUri = Uri.parse(serverUrl);
    final scheme = httpUri.scheme == 'https' ? 'wss' : 'ws';
    return httpUri.replace(
      scheme: scheme,
      path: '${httpUri.path}/ws',
      queryParameters: {'token': token},
    );
  }

  void connect() {
    if (_disposed) return;
    _cleanupSocket();

    try {
      final channel = WebSocketChannel.connect(_wsUri());
      _channel = channel;

      _sub = channel.stream.listen(
        _handleRaw,
        onError: (_) => _handleDisconnect(),
        onDone: () {
          final closeCode = channel.closeCode;
          if (closeCode == 4401 || closeCode == 4403) {
            _setConnected(false);
            onUnauthorized();
            return;
          }
          _handleDisconnect();
        },
        cancelOnError: true,
      );

      _pingTimer = Timer.periodic(const Duration(seconds: 25), (_) {
        sendJson({'type': 'ping'});
      });
    } catch (_) {
      _handleDisconnect();
    }
  }

  void _handleRaw(dynamic raw) {
    if (_disposed || raw is! String) return;
    Map<String, dynamic> data;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return;
      data = decoded;
    } catch (_) {
      return;
    }

    final type = data['type']?.toString() ?? '';
    if (type == 'init') {
      _reconnectSeconds = 1;
      _setConnected(true);
      final users = (data['online_users'] as List<dynamic>? ?? const [])
          .map((e) => ChatUser.fromJson(e as Map<String, dynamic>))
          .toList();
      onPresence(users);
    } else if (type == 'presence') {
      final users = (data['online_users'] as List<dynamic>? ?? const [])
          .map((e) => ChatUser.fromJson(e as Map<String, dynamic>))
          .toList();
      onPresence(users);
    } else if (type == 'message' && data['message'] is Map<String, dynamic>) {
      onMessage(ChatMessage.fromJson(data['message'] as Map<String, dynamic>));
    } else if (type == 'profile_updated' &&
        data['user'] is Map<String, dynamic>) {
      onProfileUpdated(
        ChatUser.fromJson(data['user'] as Map<String, dynamic>),
      );
    } else if (type == 'message_recalled') {
      final nested = data['message'] is Map<String, dynamic>
          ? data['message'] as Map<String, dynamic>
          : null;
      final messageId =
          ((data['message_id'] ?? data['id'] ?? nested?['id']) as num?)
              ?.toInt();
      if (messageId != null) {
        final recalledAt =
            ((data['recalled_at'] ?? nested?['recalled_at']) as num?)
                    ?.toInt() ??
                DateTime.now().millisecondsSinceEpoch;
        final userId =
            ((data['user_id'] ?? nested?['user_id']) as num?)?.toInt() ?? 0;
        final nickname =
            (data['nickname'] ?? nested?['nickname'] ?? '').toString();
        onMessageRecalled?.call(messageId, recalledAt, userId, nickname);
      }
    } else if (type == 'user_deleted' || type == 'user_banned') {
      final userId = ((data['user_id'] ?? data['id']) as num?)?.toInt();
      if (userId != null) {
        onUserDeleted?.call(userId);
      }
    }
  }

  void _handleDisconnect() {
    if (_disposed) return;
    _cleanupSocket();
    _setConnected(false);
    _reconnectTimer?.cancel();
    final delay = Duration(seconds: _reconnectSeconds);
    _reconnectSeconds = (_reconnectSeconds * 2).clamp(1, 10);
    _reconnectTimer = Timer(delay, connect);
  }

  void _setConnected(bool value) {
    if (_connected == value) return;
    _connected = value;
    onConnectionChanged(value);
  }

  bool sendText(
    String content, {
    int? replyToId,
    List<int>? mentions,
  }) {
    if (!_connected || _channel == null) return false;
    final payload = <String, dynamic>{
      'type': 'send_text',
      'content': content,
    };
    if (replyToId != null) {
      payload['reply_to_id'] = replyToId;
    }
    if (mentions != null && mentions.isNotEmpty) {
      payload['mentions'] = mentions;
    }
    return sendJson(payload);
  }

  bool sendJson(Map<String, dynamic> payload) {
    if (_channel == null) return false;
    try {
      _channel!.sink.add(jsonEncode(payload));
      return true;
    } catch (_) {
      return false;
    }
  }

  void _cleanupSocket() {
    _pingTimer?.cancel();
    _pingTimer = null;
    _sub?.cancel();
    _sub = null;
    try {
      _channel?.sink.close();
    } catch (_) {}
    _channel = null;
  }

  void dispose() {
    _disposed = true;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _cleanupSocket();
    _connected = false;
  }
}
