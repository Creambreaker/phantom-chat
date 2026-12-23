import 'dart:convert';

class ServerConfig {
  final bool inviteRequired;
  final int maxTextLength;
  final int recallWindowSeconds;

  const ServerConfig({
    this.inviteRequired = false,
    this.maxTextLength = 2000,
    this.recallWindowSeconds = 120,
  });

  factory ServerConfig.fromJson(Map<String, dynamic> json) {
    final inviteReq = json['invite_required'] == true ||
        json['require_invite_code'] == true ||
        json['registration_invite_required'] == true;
    return ServerConfig(
      inviteRequired: inviteReq,
      maxTextLength: (json['max_text_length'] as num?)?.toInt() ?? 2000,
      recallWindowSeconds:
          (json['recall_window_seconds'] as num?)?.toInt() ?? 120,
    );
  }
}

class ChatUser {
  final int id;
  final String username;
  final String nickname;
  final String avatarUrl;
  final int createdAt;
  final String role;
  final bool isBanned;

  const ChatUser({
    required this.id,
    required this.username,
    required this.nickname,
    required this.avatarUrl,
    required this.createdAt,
    this.role = 'member',
    this.isBanned = false,
  });

  bool get isAdmin => role == 'admin' || role == 'owner';

  factory ChatUser.fromJson(Map<String, dynamic> json) {
    final rawBanned = json['is_banned'];
    final banned = rawBanned == true || rawBanned == 1 || rawBanned == '1';
    return ChatUser(
      id: (json['id'] as num).toInt(),
      username: (json['username'] ?? '').toString(),
      nickname: (json['nickname'] ?? '').toString(),
      avatarUrl: (json['avatar_url'] ?? '').toString(),
      createdAt: (json['created_at'] as num?)?.toInt() ?? 0,
      role: (json['role'] ?? 'member').toString(),
      isBanned: banned,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'username': username,
        'nickname': nickname,
        'avatar_url': avatarUrl,
        'created_at': createdAt,
        'role': role,
        'is_banned': isBanned,
      };

  ChatUser copyWith({
    String? nickname,
    String? avatarUrl,
    String? role,
    bool? isBanned,
  }) {
    return ChatUser(
      id: id,
      username: username,
      nickname: nickname ?? this.nickname,
      avatarUrl: avatarUrl ?? this.avatarUrl,
      createdAt: createdAt,
      role: role ?? this.role,
      isBanned: isBanned ?? this.isBanned,
    );
  }
}

class ReplySnippet {
  final int id;
  final int userId;
  final String nickname;
  final String msgType;
  final String content;
  final String thumbUrl;
  final int? recalledAt;

  const ReplySnippet({
    required this.id,
    required this.userId,
    required this.nickname,
    required this.msgType,
    required this.content,
    required this.thumbUrl,
    this.recalledAt,
  });

  bool get isImage => msgType == 'image';
  bool get isRecalled => recalledAt != null && recalledAt! > 0;

  String get previewText {
    if (isRecalled) return '原消息已撤回';
    if (isImage) {
      return content.isNotEmpty ? '[图片] $content' : '[图片]';
    }
    return content;
  }

  factory ReplySnippet.fromJson(Map<String, dynamic> json) {
    return ReplySnippet(
      id: (json['id'] as num).toInt(),
      userId: (json['user_id'] as num?)?.toInt() ?? 0,
      nickname: (json['nickname'] ?? '').toString(),
      msgType: (json['msg_type'] ?? 'text').toString(),
      content: (json['content'] ?? '').toString(),
      thumbUrl: (json['thumb_url'] ?? '').toString(),
      recalledAt: (json['recalled_at'] as num?)?.toInt(),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'user_id': userId,
        'nickname': nickname,
        'msg_type': msgType,
        'content': content,
        'thumb_url': thumbUrl,
        'recalled_at': recalledAt,
      };

  ReplySnippet copyWith({
    String? nickname,
    String? content,
    int? recalledAt,
  }) {
    return ReplySnippet(
      id: id,
      userId: userId,
      nickname: nickname ?? this.nickname,
      msgType: msgType,
      content: content ?? this.content,
      thumbUrl: thumbUrl,
      recalledAt: recalledAt ?? this.recalledAt,
    );
  }
}

List<int> _parseMentions(dynamic raw) {
  if (raw == null) return const [];
  if (raw is List) {
    final result = <int>[];
    for (final item in raw) {
      if (item is num) {
        result.add(item.toInt());
      } else if (item != null) {
        final parsed = int.tryParse(item.toString());
        if (parsed != null) result.add(parsed);
      }
    }
    return result;
  }
  if (raw is String && raw.trim().isNotEmpty) {
    try {
      final decoded = jsonDecode(raw);
      return _parseMentions(decoded);
    } catch (_) {
      return const [];
    }
  }
  return const [];
}

class ChatMessage {
  final int id;
  final int userId;
  final String username;
  final String nickname;
  final String avatarUrl;
  final String msgType; // 'text' | 'image'
  final String content;
  final String imageUrl;
  final String thumbUrl;
  final int imageW;
  final int imageH;
  final int createdAt;
  final String role;
  final int? replyToId;
  final ReplySnippet? replyTo;
  final List<int> mentions;
  final int? recalledAt;

  const ChatMessage({
    required this.id,
    required this.userId,
    required this.username,
    required this.nickname,
    required this.avatarUrl,
    required this.msgType,
    required this.content,
    required this.imageUrl,
    required this.thumbUrl,
    required this.imageW,
    required this.imageH,
    required this.createdAt,
    this.role = 'member',
    this.replyToId,
    this.replyTo,
    this.mentions = const [],
    this.recalledAt,
  });

  bool get isImage => msgType == 'image';
  bool get isRecalled => recalledAt != null && recalledAt! > 0;

  factory ChatMessage.fromJson(Map<String, dynamic> json) {
    ReplySnippet? snippet;
    final rawReply = json['reply_to'];
    if (rawReply is Map<String, dynamic>) {
      snippet = ReplySnippet.fromJson(rawReply);
    }
    return ChatMessage(
      id: (json['id'] as num).toInt(),
      userId: (json['user_id'] as num).toInt(),
      username: (json['username'] ?? '').toString(),
      nickname: (json['nickname'] ?? '').toString(),
      avatarUrl: (json['avatar_url'] ?? '').toString(),
      msgType: (json['msg_type'] ?? 'text').toString(),
      content: (json['content'] ?? '').toString(),
      imageUrl: (json['image_url'] ?? '').toString(),
      thumbUrl: (json['thumb_url'] ?? '').toString(),
      imageW: (json['image_w'] as num?)?.toInt() ?? 0,
      imageH: (json['image_h'] as num?)?.toInt() ?? 0,
      createdAt: (json['created_at'] as num?)?.toInt() ?? 0,
      role: (json['role'] ?? 'member').toString(),
      replyToId: (json['reply_to_id'] as num?)?.toInt(),
      replyTo: snippet,
      mentions: _parseMentions(json['mentions']),
      recalledAt: (json['recalled_at'] as num?)?.toInt(),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'user_id': userId,
        'username': username,
        'nickname': nickname,
        'avatar_url': avatarUrl,
        'msg_type': msgType,
        'content': content,
        'image_url': imageUrl,
        'thumb_url': thumbUrl,
        'image_w': imageW,
        'image_h': imageH,
        'created_at': createdAt,
        'role': role,
        'reply_to_id': replyToId,
        'reply_to': replyTo?.toJson(),
        'mentions': mentions,
        'recalled_at': recalledAt,
      };

  ChatMessage copyWith({
    String? nickname,
    String? avatarUrl,
    String? role,
    String? content,
    String? imageUrl,
    String? thumbUrl,
    int? replyToId,
    ReplySnippet? replyTo,
    List<int>? mentions,
    int? recalledAt,
  }) {
    return ChatMessage(
      id: id,
      userId: userId,
      username: username,
      nickname: nickname ?? this.nickname,
      avatarUrl: avatarUrl ?? this.avatarUrl,
      msgType: msgType,
      content: content ?? this.content,
      imageUrl: imageUrl ?? this.imageUrl,
      thumbUrl: thumbUrl ?? this.thumbUrl,
      imageW: imageW,
      imageH: imageH,
      createdAt: createdAt,
      role: role ?? this.role,
      replyToId: replyToId ?? this.replyToId,
      replyTo: replyTo ?? this.replyTo,
      mentions: mentions ?? this.mentions,
      recalledAt: recalledAt ?? this.recalledAt,
    );
  }
}

/// Normalizes user-entered server address into a clean base URL without trailing slash.
/// Examples:
/// - "192.168.1.5:8000" -> "http://192.168.1.5:8000"
/// - "http://1.2.3.4:8000/" -> "http://1.2.3.4:8000"
/// - "https://chat.example.com/" -> "https://chat.example.com"
String normalizeServerUrl(String raw) {
  var s = raw.trim();
  if (s.isEmpty) return '';
  if (!s.startsWith('http://') && !s.startsWith('https://')) {
    s = 'http://$s';
  }
  while (s.endsWith('/')) {
    s = s.substring(0, s.length - 1);
  }
  return s;
}

/// Converts a server-relative path (e.g. "/uploads/images/a.jpg") into an absolute URL.
String resolveMediaUrl(String serverUrl, String path) {
  final trimmed = path.trim();
  if (trimmed.isEmpty) return '';
  if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
    return trimmed;
  }
  final base = normalizeServerUrl(serverUrl);
  if (trimmed.startsWith('/')) {
    return '$base$trimmed';
  }
  return '$base/$trimmed';
}

/// Filters out messages hidden by the user's local "clear chat history" watermark.
List<ChatMessage> filterVisibleMessages(
  List<ChatMessage> messages,
  int clearedBeforeId,
) {
  if (clearedBeforeId <= 0) return List<ChatMessage>.from(messages);
  return messages.where((m) => m.id > clearedBeforeId).toList();
}
