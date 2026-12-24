import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../models/chat_models.dart';
import '../theme/p5_theme.dart';
import '../theme/p5_widgets.dart';

String formatChatTime(int ms) {
  final dt = DateTime.fromMillisecondsSinceEpoch(ms);
  String p(int v) => v.toString().padLeft(2, '0');
  return '${p(dt.month)}-${p(dt.day)} ${p(dt.hour)}:${p(dt.minute)}';
}

String formatDividerTime(int ms) {
  final dt = DateTime.fromMillisecondsSinceEpoch(ms);
  final now = DateTime.now();
  String p(int v) => v.toString().padLeft(2, '0');
  final hm = '${p(dt.hour)}:${p(dt.minute)}';
  if (dt.year == now.year && dt.month == now.month && dt.day == now.day) {
    return 'TODAY $hm';
  }
  return '${dt.year}-${p(dt.month)}-${p(dt.day)} $hm';
}

class ChatTimeDivider extends StatelessWidget {
  final int timestampMs;
  const ChatTimeDivider({super.key, required this.timestampMs});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Center(
        child: Transform(
          transform: Matrix4.skewX(-0.14),
          alignment: Alignment.center,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
            decoration: BoxDecoration(
              color: P5Colors.black,
              border: Border.all(color: const Color(0xFF444444), width: 1.4),
            ),
            child: Text(
              formatDividerTime(timestampMs),
              style: P5TextStyles.timeStamp,
            ),
          ),
        ),
      ),
    );
  }
}

class ChatRecalledRow extends StatelessWidget {
  final ChatMessage message;
  final bool isMine;

  const ChatRecalledRow({
    super.key,
    required this.message,
    required this.isMine,
  });

  @override
  Widget build(BuildContext context) {
    final who = isMine ? '你' : message.nickname;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          decoration: BoxDecoration(
            color: P5Colors.panel,
            border: Border.all(color: const Color(0xFF555555), width: 1.2),
          ),
          child: Text(
            '$who 撤回了一条消息',
            style: const TextStyle(color: P5Colors.muted, fontSize: 12),
          ),
        ),
      ),
    );
  }
}

class ChatReplyPreviewBar extends StatelessWidget {
  final ChatMessage target;
  final VoidCallback onCancel;

  const ChatReplyPreviewBar({
    super.key,
    required this.target,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    final preview = target.isImage
        ? (target.content.isNotEmpty ? '[图片] ${target.content}' : '[图片]')
        : target.content;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: const BoxDecoration(
        color: P5Colors.panel,
        border: Border(top: BorderSide(color: P5Colors.red, width: 2)),
      ),
      child: Row(
        children: [
          Container(width: 4, height: 32, color: P5Colors.red),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '回复 ${target.nickname}',
                  style: const TextStyle(
                    color: Color(0xFFFCA5A5),
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  preview,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: P5Colors.white, fontSize: 12),
                ),
              ],
            ),
          ),
          IconButton(
            constraints: const BoxConstraints.tightFor(width: 32, height: 32),
            padding: EdgeInsets.zero,
            onPressed: onCancel,
            icon: const Icon(Icons.close, color: P5Colors.white, size: 18),
          ),
        ],
      ),
    );
  }
}

class ChatMentionPopup extends StatelessWidget {
  final List<ChatUser> candidates;
  final String serverUrl;
  final void Function(ChatUser user) onSelect;

  const ChatMentionPopup({
    super.key,
    required this.candidates,
    required this.serverUrl,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(maxHeight: 200),
      margin: const EdgeInsets.fromLTRB(10, 0, 10, 4),
      decoration: BoxDecoration(
        color: P5Colors.panel,
        border: Border.all(color: P5Colors.white, width: 2),
        boxShadow: const [
          BoxShadow(color: P5Colors.red, offset: Offset(4, 4), blurRadius: 0),
        ],
      ),
      child: ListView.separated(
        shrinkWrap: true,
        itemCount: candidates.length,
        separatorBuilder: (_, __) =>
            const Divider(height: 1, color: Color(0xFF333333)),
        itemBuilder: (_, idx) {
          final u = candidates[idx];
          return InkWell(
            onTap: () => onSelect(u),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(
                children: [
                  P5Avatar(
                    fullImageUrl: resolveMediaUrl(serverUrl, u.avatarUrl),
                    nickname: u.nickname,
                    size: 28,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      u.nickname,
                      style: P5TextStyles.artNickname,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Text(
                    '@${u.username}',
                    style: const TextStyle(color: P5Colors.muted, fontSize: 12),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class ChatMessageTile extends StatelessWidget {
  final ChatMessage message;
  final ChatUser currentUser;
  final String serverUrl;
  final bool highlighted;
  final VoidCallback onLongPress;
  final VoidCallback onTapImage;
  final void Function(int replyId) onTapReplyQuote;

  const ChatMessageTile({
    super.key,
    required this.message,
    required this.currentUser,
    required this.serverUrl,
    required this.highlighted,
    required this.onLongPress,
    required this.onTapImage,
    required this.onTapReplyQuote,
  });

  List<TextSpan> _buildMentionSpans(String text, bool isMine) {
    final re = RegExp(r'@[^\s@]{1,24}');
    final myNick = currentUser.nickname.toLowerCase();
    final myUname = currentUser.username.toLowerCase();
    final spans = <TextSpan>[];
    var last = 0;

    for (final match in re.allMatches(text)) {
      if (match.start > last) {
        spans.add(TextSpan(text: text.substring(last, match.start)));
      }
      final token = match.group(0)!;
      final name = token.substring(1).toLowerCase();
      final isMe =
          (myNick.isNotEmpty && name == myNick) || (myUname.isNotEmpty && name == myUname);
      spans.add(
        TextSpan(
          text: token,
          style: TextStyle(
            color: isMe
                ? P5Colors.white
                : (isMine ? const Color(0xFFFEF08A) : const Color(0xFFFDE047)),
            backgroundColor: isMe ? P5Colors.red : null,
            fontWeight: FontWeight.w800,
          ),
        ),
      );
      last = match.end;
    }
    if (last < text.length) {
      spans.add(TextSpan(text: text.substring(last)));
    }
    return spans;
  }

  Widget _buildReplyQuote(ReplySnippet snippet, bool isMine) {
    return GestureDetector(
      onTap: () => onTapReplyQuote(snippet.id),
      child: Container(
        margin: const EdgeInsets.only(bottom: 7),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: isMine
              ? const Color(0x73111111)
              : const Color(0xB8111111),
          border: Border(
            left: BorderSide(
              color: isMine ? P5Colors.white : P5Colors.red,
              width: 3,
            ),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              snippet.nickname.isNotEmpty ? snippet.nickname : '原消息',
              style: TextStyle(
                color: isMine ? P5Colors.white : const Color(0xFFFCA5A5),
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 1),
            Text(
              snippet.previewText,
              style: const TextStyle(color: Color(0xFFD4D4D4), fontSize: 12),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isMine = message.userId == currentUser.id;
    final mentionedMe = !isMine && message.mentions.contains(currentUser.id);
    final avatarFullUrl = resolveMediaUrl(serverUrl, message.avatarUrl);

    final avatar = P5Avatar(
      fullImageUrl: avatarFullUrl,
      nickname: message.nickname,
      size: 40,
      borderColor: isMine ? P5Colors.red : P5Colors.white,
    );

    final bubble = message.isImage
        ? _buildImageBubble(isMine, mentionedMe)
        : _buildTextBubble(context, isMine, mentionedMe);

    final metaWidgets = <Widget>[
      Text(
        message.nickname,
        style: isMine
            ? P5TextStyles.artNickname.copyWith(color: const Color(0xFFFCA5A5))
            : P5TextStyles.artNickname,
      ),
      if (message.role == 'admin') ...[
        const SizedBox(width: 5),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
          color: P5Colors.red,
          child: const Text(
            'ADMIN',
            style: TextStyle(
              fontFamily: P5Fonts.display,
              color: P5Colors.white,
              fontSize: 10,
              letterSpacing: 0.8,
            ),
          ),
        ),
      ],
      if (mentionedMe) ...[
        const SizedBox(width: 5),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
          decoration: BoxDecoration(
            color: P5Colors.red,
            border: Border.all(color: P5Colors.white, width: 1),
          ),
          child: const Text(
            '@我',
            style: TextStyle(
              color: P5Colors.white,
              fontSize: 10,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
      ],
      const SizedBox(width: 6),
      Text(formatChatTime(message.createdAt), style: P5TextStyles.timeStamp),
    ];

    final body = Flexible(
      child: Column(
        crossAxisAlignment:
            isMine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: [
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: isMine ? WrapAlignment.end : WrapAlignment.start,
            children: metaWidgets,
          ),
          const SizedBox(height: 5),
          GestureDetector(
            onLongPress: onLongPress,
            child: bubble,
          ),
        ],
      ),
    );

    return AnimatedContainer(
      duration: const Duration(milliseconds: 350),
      color: highlighted ? const Color(0x55E60012) : Colors.transparent,
      padding: const EdgeInsets.fromLTRB(4, 3, 4, 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment:
            isMine ? MainAxisAlignment.end : MainAxisAlignment.start,
        children: isMine
            ? [body, const SizedBox(width: 10), avatar]
            : [avatar, const SizedBox(width: 10), body],
      ),
    );
  }

  Widget _buildTextBubble(BuildContext context, bool isMine, bool mentionedMe) {
    return Container(
      constraints: BoxConstraints(
        maxWidth: MediaQuery.of(context).size.width * 0.72,
      ),
      decoration: BoxDecoration(
        boxShadow: [
          BoxShadow(
            color: mentionedMe ? P5Colors.red : Colors.black,
            offset: Offset(isMine ? -4 : 4, 4),
            blurRadius: 0,
          ),
        ],
      ),
      child: ClipPath(
        clipper: P5BubbleClipper(isMine: isMine),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: isMine ? P5Colors.red : P5Colors.panel,
            border: Border.all(
              color: mentionedMe ? P5Colors.red : P5Colors.white,
              width: 2,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (message.replyTo != null)
                _buildReplyQuote(message.replyTo!, isMine),
              SelectableText.rich(
                TextSpan(
                  style: P5TextStyles.chatBody,
                  children: _buildMentionSpans(message.content, isMine),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildImageBubble(bool isMine, bool mentionedMe) {
    final isExpired =
        message.thumbUrl.trim().isEmpty && message.imageUrl.trim().isEmpty;
    final thumbUrl = isExpired
        ? ''
        : resolveMediaUrl(
            serverUrl,
            message.thumbUrl.isNotEmpty ? message.thumbUrl : message.imageUrl,
          );

    final bubble = Container(
      constraints: const BoxConstraints(maxWidth: 230),
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: isMine ? P5Colors.red : P5Colors.panel,
        border: Border.all(
          color: mentionedMe ? P5Colors.red : P5Colors.white,
          width: 2,
        ),
        boxShadow: [
          BoxShadow(
            color: mentionedMe ? P5Colors.red : Colors.black,
            offset: Offset(isMine ? -4 : 4, 4),
            blurRadius: 0,
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (message.replyTo != null)
            _buildReplyQuote(message.replyTo!, isMine),
          if (isExpired)
            Container(
              width: 196,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 18),
              decoration: BoxDecoration(
                color: P5Colors.black,
                border: Border.all(
                  color: isMine
                      ? const Color(0x88FFFFFF)
                      : const Color(0xFF4A4A4A),
                  width: 1.5,
                ),
              ),
              child: const Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.image_not_supported_outlined,
                    color: P5Colors.muted,
                    size: 26,
                  ),
                  SizedBox(height: 6),
                  Text(
                    '图片已过期自动清理',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: P5Colors.muted,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            )
          else
            CachedNetworkImage(
              imageUrl: thumbUrl,
              fit: BoxFit.cover,
              placeholder: (_, __) => const SizedBox(
                width: 180,
                height: 140,
                child: Center(
                  child: CircularProgressIndicator(color: P5Colors.white),
                ),
              ),
              errorWidget: (_, __, ___) => const SizedBox(
                width: 180,
                height: 120,
                child: Center(
                  child: Icon(Icons.broken_image, color: P5Colors.muted),
                ),
              ),
            ),
          if (message.content.isNotEmpty) ...[
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(message.content, style: P5TextStyles.chatBody),
            ),
          ],
        ],
      ),
    );

    if (isExpired) {
      return bubble;
    }

    return GestureDetector(
      onTap: onTapImage,
      child: bubble,
    );
  }
}

class ChatUnreadPill extends StatelessWidget {
  final int unreadCount;
  final bool mentionedMe;
  final VoidCallback onTap;

  const ChatUnreadPill({
    super.key,
    required this.unreadCount,
    required this.mentionedMe,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final label = mentionedMe ? '↓ 有人@你 ($unreadCount)' : '↓ $unreadCount 条新消息';
    return GestureDetector(
      onTap: onTap,
      child: Transform(
        transform: Matrix4.skewX(-0.14),
        alignment: Alignment.center,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          decoration: BoxDecoration(
            color: mentionedMe ? P5Colors.red : P5Colors.black,
            border: Border.all(color: P5Colors.white, width: 2),
            boxShadow: [
              BoxShadow(
                color: mentionedMe ? P5Colors.black : P5Colors.red,
                offset: const Offset(4, 4),
                blurRadius: 0,
              ),
            ],
          ),
          child: Text(
            label,
            style: const TextStyle(
              fontFamily: P5Fonts.artCn,
              color: P5Colors.white,
              fontSize: 13,
              letterSpacing: 0.6,
            ),
          ),
        ),
      ),
    );
  }
}
