import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import '../models/chat_models.dart';
import '../services/api_client.dart';
import '../services/background_alert_service.dart';
import '../services/local_store.dart';
import '../services/notification_service.dart';
import '../services/ws_client.dart';
import '../theme/p5_theme.dart';
import '../theme/p5_widgets.dart';
import 'chat_widgets.dart';
import 'image_viewer_screen.dart';
import 'sheets.dart';

class ChatScreen extends StatefulWidget {
  final String serverUrl;
  final String token;
  final ChatUser initialUser;
  final VoidCallback onLoggedOut;

  const ChatScreen({
    super.key,
    required this.serverUrl,
    required this.token,
    required this.initialUser,
    required this.onLoggedOut,
  });

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> with WidgetsBindingObserver {
  final _store = LocalStore();
  final _picker = ImagePicker();
  final _msgCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();

  late ChatApiClient _api;
  late ChatWsClient _ws;
  late ChatUser _me;

  List<ChatMessage> _messages = [];
  final Set<int> _msgIds = {};
  final Map<int, GlobalKey> _msgKeys = {};
  List<ChatUser> _onlineUsers = [];
  List<ChatUser> _members = [];

  int _clearedBeforeId = 0;
  bool _clearAllPending = false;
  int _recallWindowSeconds = 120;

  bool _connected = false;
  bool _hasMore = false;
  bool _loadingOlder = false;
  bool _uploadingImage = false;
  String _uploadStatus = '';

  ChatMessage? _replyTarget;
  final Set<int> _pendingMentionIds = {};
  List<ChatUser> _mentionCandidates = [];
  int _mentionStartIdx = -1;

  int _unreadCount = 0;
  bool _unreadMentionedMe = false;
  int? _highlightedMsgId;
  Timer? _highlightTimer;

  bool _bgAlertEnabled = false;
  String _bgAlertMode = 'all';
  bool _isForeground = true;
  Timer? _fgLeaseTimer;

  int get _latestMessageId =>
      _messages.isNotEmpty ? _messages.last.id : _clearedBeforeId;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _me = widget.initialUser;
    _api = ChatApiClient(serverUrl: widget.serverUrl, token: widget.token);
    _ws = ChatWsClient(
      serverUrl: widget.serverUrl,
      token: widget.token,
      onConnectionChanged: _onWsConnectionChanged,
      onMessage: _onIncomingMessage,
      onPresence: _onPresence,
      onProfileUpdated: _onProfileUpdated,
      onUnauthorized: _forceLogout,
      onMessageRecalled: _onMessageRecalled,
      onUserDeleted: _onUserDeleted,
    );
    _scrollCtrl.addListener(_onScroll);
    _msgCtrl.addListener(_onTextChanged);
    unawaited(_bootstrap());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _fgLeaseTimer?.cancel();
    _highlightTimer?.cancel();
    _scrollCtrl.removeListener(_onScroll);
    _msgCtrl.removeListener(_onTextChanged);
    _ws.dispose();
    _msgCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final fg = state == AppLifecycleState.resumed;
    if (_isForeground == fg) return;
    _isForeground = fg;
    if (fg) {
      _startForegroundLeaseHeartbeat();
      if (_bgAlertEnabled) {
        unawaited(
          BackgroundAlertController.instance.updateForegroundLease(
            true,
            lastMsgId: _latestMessageId,
          ),
        );
      }
      if (_connected) {
        unawaited(_catchUpAfterReconnect());
      }
    } else {
      _fgLeaseTimer?.cancel();
      _fgLeaseTimer = null;
      if (_bgAlertEnabled) {
        unawaited(
          BackgroundAlertController.instance.updateForegroundLease(
            false,
            lastMsgId: _latestMessageId,
          ),
        );
      }
    }
  }

  void _startForegroundLeaseHeartbeat() {
    _fgLeaseTimer?.cancel();
    if (!_bgAlertEnabled || !_isForeground) return;
    _fgLeaseTimer = Timer.periodic(const Duration(seconds: 8), (_) {
      if (_isForeground && _bgAlertEnabled) {
        unawaited(
          BackgroundAlertController.instance.updateForegroundLease(
            true,
            lastMsgId: _latestMessageId,
          ),
        );
      }
    });
  }

  Future<void> _bootstrap() async {
    _clearedBeforeId = await _store.getClearedBeforeId();
    _clearAllPending = await _store.isClearAllPending();
    _bgAlertEnabled = await _store.getBgAlertEnabled();
    _bgAlertMode = await _store.getBgAlertMode();

    final cached = await _store.loadCachedMessages();
    if (mounted && cached.isNotEmpty && !_clearAllPending) {
      _mergeMessages(filterVisibleMessages(cached, _clearedBeforeId));
      setState(() {});
      _jumpToBottom();
    }

    if (_bgAlertEnabled) {
      await _syncBackgroundService();
      _startForegroundLeaseHeartbeat();
    }

    unawaited(_loadServerConfig());
    unawaited(_loadMembers());
    await _loadLatestFromServer();
    _ws.connect();
  }

  Future<void> _syncBackgroundService() async {
    final maxId = _latestMessageId > 0
        ? _latestMessageId
        : await _store.getLastKnownMaxId();
    await BackgroundAlertController.instance.syncConfigAndStart(
      serverUrl: widget.serverUrl,
      token: widget.token,
      userId: _me.id,
      alertMode: _bgAlertMode,
      lastMsgId: maxId,
      isForeground: _isForeground,
    );
  }

  Future<void> _loadServerConfig() async {
    try {
      final cfg = await _api.fetchConfig();
      if (mounted) {
        _recallWindowSeconds = cfg.recallWindowSeconds;
      }
    } catch (_) {}
  }

  Future<void> _loadMembers() async {
    try {
      final list = await _api.fetchMembers();
      if (mounted) {
        _members = list;
      }
    } catch (_) {}
  }

  Future<void> _resolvePendingClearIfNeeded() async {
    if (!_clearAllPending) return;
    final page = await _api.fetchMessages(limit: 1);
    if (page.messages.isNotEmpty) {
      final serverMaxId = page.messages.last.id;
      if (serverMaxId > _clearedBeforeId) {
        _clearedBeforeId = serverMaxId;
        await _store.setClearedBeforeId(_clearedBeforeId);
      }
    }
    _clearAllPending = false;
    await _store.setClearAllPending(false);
  }

  Future<void> _loadLatestFromServer({bool rethrowError = false}) async {
    try {
      await _resolvePendingClearIfNeeded();
      final page = await _api.fetchMessages(
        afterId: _clearedBeforeId > 0 ? _clearedBeforeId : null,
        limit: 40,
      );
      if (!mounted) return;
      _messages = [];
      _msgIds.clear();
      _hasMore = page.hasMore;
      _mergeMessages(filterVisibleMessages(page.messages, _clearedBeforeId));
      setState(() {});
      await _store.saveCachedMessages(_messages);
      if (_bgAlertEnabled && _latestMessageId > 0) {
        unawaited(
          BackgroundAlertController.instance.updateForegroundLease(
            _isForeground,
            lastMsgId: _latestMessageId,
          ),
        );
      }
      _jumpToBottom();
    } on ApiException catch (e) {
      if (e.statusCode == 401 || e.statusCode == 403) {
        await _forceLogout();
        return;
      }
      if (rethrowError) rethrow;
    } catch (_) {
      if (rethrowError) rethrow;
    }
  }

  Future<void> _catchUpAfterReconnect() async {
    try {
      if (_clearAllPending) {
        await _loadLatestFromServer();
        return;
      }
      final anchorId = _latestMessageId;
      if (anchorId <= 0) {
        await _loadLatestFromServer();
        return;
      }
      final page = await _api.fetchMessages(afterId: anchorId, limit: 100);
      if (!mounted || page.messages.isEmpty) return;
      final nearBottom = _isNearBottom();
      final added = _mergeMessages(page.messages);
      setState(() {
        if (!nearBottom) {
          for (final m in added) {
            if (m.userId != _me.id) {
              _unreadCount++;
              if (m.mentions.contains(_me.id)) _unreadMentionedMe = true;
            }
          }
        }
      });
      await _store.saveCachedMessages(_messages);
      if (nearBottom) _animateToBottom();
    } catch (_) {}
  }

  Future<void> _loadOlderHistory() async {
    if (_loadingOlder || !_hasMore || _messages.isEmpty) return;
    setState(() => _loadingOlder = true);
    try {
      final oldestId = _messages.first.id;
      final page = await _api.fetchMessages(
        beforeId: oldestId,
        afterId: _clearedBeforeId > 0 ? _clearedBeforeId : null,
        limit: 30,
      );
      if (!mounted) return;
      _hasMore = page.hasMore;
      _mergeMessages(page.messages);
      setState(() {});
      await _store.saveCachedMessages(_messages);
      if (mounted && (page.messages.isEmpty || !_hasMore)) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('已加载全部历史记录')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('加载历史记录失败：$e')),
        );
      }
    } finally {
      if (mounted) setState(() => _loadingOlder = false);
    }
  }

  List<ChatMessage> _mergeMessages(List<ChatMessage> incoming) {
    final added = <ChatMessage>[];
    for (final m in incoming) {
      if (m.id <= _clearedBeforeId) continue;
      if (_msgIds.contains(m.id)) {
        final idx = _messages.indexWhere((x) => x.id == m.id);
        if (idx >= 0) _messages[idx] = m;
        continue;
      }
      _msgIds.add(m.id);
      _messages.add(m);
      added.add(m);
    }
    if (added.isNotEmpty) {
      _messages.sort((a, b) => a.id.compareTo(b.id));
    }
    return added;
  }

  void _onWsConnectionChanged(bool connected) {
    if (!mounted) return;
    setState(() => _connected = connected);
    if (connected) {
      unawaited(_loadMembers());
      unawaited(_catchUpAfterReconnect());
    }
  }

  void _onIncomingMessage(ChatMessage msg) {
    if (!mounted) return;
    final nearBottom = _isNearBottom();
    final isMine = msg.userId == _me.id;
    final added = _mergeMessages([msg]);
    setState(() {
      if (added.isNotEmpty && !isMine && !nearBottom) {
        _unreadCount++;
        if (msg.mentions.contains(_me.id)) _unreadMentionedMe = true;
      }
    });
    unawaited(_store.saveCachedMessages(_messages));
    if (_bgAlertEnabled && msg.id > 0) {
      unawaited(
        BackgroundAlertController.instance.updateForegroundLease(
          _isForeground,
          lastMsgId: msg.id,
        ),
      );
    }
    if (added.isNotEmpty && !isMine && _isForeground && _bgAlertEnabled) {
      final mentionedMe = msg.mentions.contains(_me.id);
      if (_bgAlertMode == 'all' || mentionedMe) {
        unawaited(NotificationService.instance.triggerForegroundLightVibration());
      }
    }
    if (nearBottom || isMine) {
      _animateToBottom();
    }
  }

  void _onMessageRecalled(
    int messageId,
    int recalledAt,
    int userId,
    String nickname,
  ) {
    if (!mounted) return;
    var changed = false;
    final updated = _messages.map((m) {
      var next = m;
      if (m.id == messageId) {
        changed = true;
        next = m.copyWith(
          recalledAt: recalledAt,
          content: '',
          imageUrl: '',
          thumbUrl: '',
        );
      }
      if (next.replyTo != null && next.replyTo!.id == messageId) {
        changed = true;
        next = next.copyWith(
          replyTo: next.replyTo!.copyWith(
            recalledAt: recalledAt,
            content: '',
          ),
        );
      }
      return next;
    }).toList();
    if (!changed) return;
    setState(() {
      _messages = updated;
      if (_replyTarget?.id == messageId) _replyTarget = null;
    });
    unawaited(_store.saveCachedMessages(_messages));
  }

  void _onPresence(List<ChatUser> users) {
    if (!mounted) return;
    setState(() => _onlineUsers = users);
  }

  void _onProfileUpdated(ChatUser updated) {
    if (!mounted) return;
    setState(() {
      if (updated.id == _me.id) {
        _me = updated;
        unawaited(_store.saveUser(updated));
      }
      _messages = _messages.map((m) {
        var next = m;
        if (m.userId == updated.id) {
          next = next.copyWith(
            nickname: updated.nickname,
            avatarUrl: updated.avatarUrl,
            role: updated.role,
          );
        }
        if (next.replyTo != null && next.replyTo!.userId == updated.id) {
          next = next.copyWith(
            replyTo: next.replyTo!.copyWith(nickname: updated.nickname),
          );
        }
        return next;
      }).toList();
      final idx = _members.indexWhere((u) => u.id == updated.id);
      if (idx >= 0) _members[idx] = updated;
    });
    unawaited(_store.saveCachedMessages(_messages));
  }

  void _onUserDeleted(int userId) {
    if (!mounted) return;
    if (userId == _me.id) {
      unawaited(_forceLogout());
      return;
    }
    unawaited(_loadMembers());
    unawaited(_loadLatestFromServer());
  }

  void _onScroll() {
    if (_unreadCount > 0 && _isNearBottom(threshold: 90)) {
      setState(() {
        _unreadCount = 0;
        _unreadMentionedMe = false;
      });
    }
  }

  bool _isNearBottom({double threshold = 140}) {
    if (!_scrollCtrl.hasClients) return true;
    final pos = _scrollCtrl.position;
    return (pos.maxScrollExtent - pos.pixels) < threshold;
  }

  void _jumpToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.jumpTo(_scrollCtrl.position.maxScrollExtent);
      }
    });
  }

  void _animateToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(
          _scrollCtrl.position.maxScrollExtent,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
    });
  }

  void _jumpToMessage(int messageId) {
    final key = _msgKeys[messageId];
    final ctx = key?.currentContext;
    if (ctx == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('原消息不在当前已加载范围内')),
      );
      return;
    }
    Scrollable.ensureVisible(
      ctx,
      duration: const Duration(milliseconds: 280),
      alignment: 0.35,
    );
    _highlightTimer?.cancel();
    setState(() => _highlightedMsgId = messageId);
    _highlightTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _highlightedMsgId = null);
    });
  }

  List<ChatUser> _mergedMentionPool() {
    final map = <int, ChatUser>{};
    for (final u in _members) {
      map[u.id] = u;
    }
    for (final u in _onlineUsers) {
      map[u.id] = u;
    }
    map.remove(_me.id);
    return map.values.toList();
  }

  void _onTextChanged() {
    final val = _msgCtrl.text;
    final sel = _msgCtrl.selection;
    final cursor = sel.isValid && sel.baseOffset >= 0 ? sel.baseOffset : val.length;
    final before = val.substring(0, cursor);
    final match = RegExp(r'(?:^|[\s\u3000])@([^\s@]{0,24})$').firstMatch(before);
    if (match == null) {
      if (_mentionCandidates.isNotEmpty) {
        setState(() {
          _mentionCandidates = [];
          _mentionStartIdx = -1;
        });
      }
      return;
    }
    final q = (match.group(1) ?? '').toLowerCase();
    final atIdx = before.lastIndexOf('@');
    final filtered = _mergedMentionPool()
        .where(
          (u) =>
              q.isEmpty ||
              u.nickname.toLowerCase().contains(q) ||
              u.username.toLowerCase().contains(q),
        )
        .take(8)
        .toList();
    setState(() {
      _mentionCandidates = filtered;
      _mentionStartIdx = filtered.isEmpty ? -1 : atIdx;
    });
  }

  void _insertMention(ChatUser user) {
    if (_mentionStartIdx < 0) return;
    final val = _msgCtrl.text;
    final sel = _msgCtrl.selection;
    final cursor = sel.isValid && sel.baseOffset >= 0 ? sel.baseOffset : val.length;
    final before = val.substring(0, _mentionStartIdx);
    final after = val.substring(cursor);
    final inserted = '@${user.nickname} ';
    final nextText = '$before$inserted$after';
    final nextCursor = before.length + inserted.length;
    _pendingMentionIds.add(user.id);
    _msgCtrl.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: nextCursor),
    );
    setState(() {
      _mentionCandidates = [];
      _mentionStartIdx = -1;
    });
  }

  Future<void> _sendText() async {
    final text = _msgCtrl.text.trim();
    if (text.isEmpty) return;
    final replyToId = _replyTarget?.id;
    final mentions = _pendingMentionIds.toList();

    _msgCtrl.clear();
    _pendingMentionIds.clear();
    setState(() {
      _replyTarget = null;
      _mentionCandidates = [];
      _mentionStartIdx = -1;
    });

    if (_ws.sendText(text, replyToId: replyToId, mentions: mentions)) return;

    try {
      final sent = await _api.sendTextHttp(
        text,
        replyToId: replyToId,
        mentions: mentions,
      );
      _onIncomingMessage(sent);
    } catch (e) {
      if (!mounted) return;
      _msgCtrl.text = text;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('发送失败：$e')),
      );
    }
  }

  Future<void> _showImageSourcePicker() async {
    if (_uploadingImage) return;
    final choice = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: P5Colors.panel,
      shape: const Border(top: BorderSide(color: P5Colors.red, width: 3)),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library_outlined, color: P5Colors.white),
              title: const Text('从相册选择', style: P5TextStyles.artNickname),
              subtitle: const Text('支持多选！', style: TextStyle(color: P5Colors.muted, fontSize: 12)),
              onTap: () => Navigator.pop(ctx, 'gallery'),
            ),
            const Divider(height: 1, color: Color(0xFF333333)),
            ListTile(
              leading: const Icon(Icons.camera_alt_outlined, color: P5Colors.white),
              title: const Text('拍照发送', style: P5TextStyles.artNickname),
              onTap: () => Navigator.pop(ctx, 'camera'),
            ),
          ],
        ),
      ),
    );
    if (choice == 'gallery') {
      final pickedList = await _picker.pickMultiImage(
        maxWidth: 1600,
        maxHeight: 1600,
        imageQuality: 85,
      );
      if (pickedList.isNotEmpty) {
        await _uploadMultipleImages(pickedList.map((e) => e.path).toList());
      }
    } else if (choice == 'camera') {
      final picked = await _picker.pickImage(
        source: ImageSource.camera,
        maxWidth: 1600,
        maxHeight: 1600,
        imageQuality: 85,
      );
      if (picked != null) {
        await _uploadMultipleImages([picked.path]);
      }
    }
  }

  Future<void> _uploadMultipleImages(List<String> paths) async {
    if (paths.isEmpty || _uploadingImage) return;
    final firstReplyId = _replyTarget?.id;
    setState(() {
      _uploadingImage = true;
      _uploadStatus = paths.length > 1 ? '1/${paths.length}' : '...';
      if (firstReplyId != null) _replyTarget = null;
    });

    var okCount = 0;
    var failCount = 0;
    String? lastError;
    try {
      for (var i = 0; i < paths.length; i++) {
        if (mounted && paths.length > 1) {
          setState(() => _uploadStatus = '${i + 1}/${paths.length}');
        }
        try {
          final msg = await _api.uploadChatImage(
            paths[i],
            replyToId: i == 0 ? firstReplyId : null,
          );
          _onIncomingMessage(msg);
          okCount++;
        } on ApiException catch (e) {
          if (e.statusCode == 401 || e.statusCode == 403) {
            await _forceLogout();
            return;
          }
          failCount++;
          if (e.message.trim().isNotEmpty) {
            lastError = e.message.trim();
          }
        } catch (e) {
          failCount++;
          final msg = e.toString().trim();
          if (msg.isNotEmpty) {
            lastError = msg;
          }
        }
      }
      if (mounted && failCount > 0) {
        final detailSuffix =
            lastError != null && lastError.isNotEmpty ? '：$lastError' : '';
        final text = okCount > 0
            ? '图片发送完成：成功 $okCount 张，失败 $failCount 张$detailSuffix'
            : (lastError != null && lastError.isNotEmpty
                ? '图片发送失败：$lastError'
                : '图片发送失败（$failCount 张）');
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(text)),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _uploadingImage = false;
          _uploadStatus = '';
        });
      }
    }
  }

  bool _canRecall(ChatMessage msg) {
    if (msg.isRecalled) return false;
    if (_me.isAdmin) return true;
    if (msg.userId != _me.id) return false;
    final ageMs = DateTime.now().millisecondsSinceEpoch - msg.createdAt;
    return ageMs <= _recallWindowSeconds * 1000;
  }

  void _openMessageActions(ChatMessage msg) {
    if (msg.isRecalled) return;
    final canRecall = _canRecall(msg);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: P5Colors.panel,
      shape: const Border(top: BorderSide(color: P5Colors.red, width: 3)),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.reply, color: P5Colors.white),
              title: const Text('引用回复', style: P5TextStyles.artNickname),
              onTap: () {
                Navigator.pop(ctx);
                setState(() => _replyTarget = msg);
              },
            ),
            if (!msg.isImage && msg.content.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.copy, color: P5Colors.white),
                title: const Text('复制文字', style: P5TextStyles.artNickname),
                onTap: () async {
                  Navigator.pop(ctx);
                  await Clipboard.setData(ClipboardData(text: msg.content));
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('已复制消息')),
                    );
                  }
                },
              ),
            if (canRecall)
              ListTile(
                leading: const Icon(Icons.undo, color: P5Colors.red),
                title: const Text(
                  '撤回消息',
                  style: TextStyle(
                    fontFamily: P5Fonts.artCn,
                    color: P5Colors.red,
                    fontSize: 16,
                  ),
                ),
                onTap: () async {
                  Navigator.pop(ctx);
                  try {
                    final ts = await _api.recallMessage(msg.id);
                    _onMessageRecalled(msg.id, ts, msg.userId, msg.nickname);
                  } catch (e) {
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('撤回失败：$e')),
                      );
                    }
                  }
                },
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _forceLogout() async {
    _fgLeaseTimer?.cancel();
    _ws.dispose();
    await BackgroundAlertController.instance.stop();
    await _store.clearAuthOnly();
    if (mounted) widget.onLoggedOut();
  }

  Future<void> _logout() async {
    await _api.logout();
    await _forceLogout();
  }

  void _openOnlineSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => OnlineUsersSheet(
        users: _onlineUsers,
        currentUserId: _me.id,
        serverUrl: widget.serverUrl,
      ),
    );
  }

  void _openProfileSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => ProfileSheet(
        user: _me,
        serverUrl: widget.serverUrl,
        api: _api,
        onUpdated: _onProfileUpdated,
      ),
    );
  }

  Future<void> _openSettingsSheet() async {
    final bytes = await _store.estimateCacheBytes();
    final label = _formatBytes(bytes);
    if (!mounted) return;

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => SettingsSheet(
        serverUrl: widget.serverUrl,
        connected: _connected,
        cacheSizeLabel: label,
        hasClearedWatermark: _clearedBeforeId > 0 || _clearAllPending,
        bgAlertEnabled: _bgAlertEnabled,
        bgAlertMode: _bgAlertMode,
        api: _api,
        onClearHistoryAndCache: () async {
          final lastKnown = await _store.getLastKnownMaxId();
          var latestId = _latestMessageId;
          if (lastKnown > latestId) latestId = lastKnown;
          await _store.clearLocalHistoryAndCache(latestId);
          if (!mounted) return;
          setState(() {
            if (latestId > 0) {
              _clearedBeforeId = latestId;
              _clearAllPending = false;
            } else {
              _clearAllPending = true;
            }
            _messages = [];
            _msgIds.clear();
            _hasMore = false;
            _replyTarget = null;
            _unreadCount = 0;
            _unreadMentionedMe = false;
          });
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('已清除本机历史聊天记录与图片缓存')),
          );
        },
        onRestoreServerHistory: () async {
          await _store.restoreServerHistory();
          if (!mounted) return;
          setState(() {
            _clearedBeforeId = 0;
            _clearAllPending = false;
          });
          try {
            await _loadLatestFromServer(rethrowError: true);
            if (!mounted) return;
            final String feedback;
            if (_hasMore) {
              feedback =
                  '已恢复最新 ${_messages.length} 条记录，可在顶部点击「加载更早的历史记录」分页查看';
            } else if (_messages.isNotEmpty) {
              feedback = '已恢复全部服务器历史记录（共 ${_messages.length} 条）';
            } else {
              feedback = '服务器上暂无历史记录';
            }
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(feedback)),
            );
          } catch (_) {
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('已重置本地清理标记，当前离线，联网后将自动加载最新记录'),
              ),
            );
          }
        },
        onBgAlertEnabledChanged: (enabled) async {
          _bgAlertEnabled = enabled;
          await _store.setBgAlertEnabled(enabled);
          if (enabled) {
            await _syncBackgroundService();
            _startForegroundLeaseHeartbeat();
          } else {
            _fgLeaseTimer?.cancel();
            _fgLeaseTimer = null;
            await BackgroundAlertController.instance.stop();
          }
        },
        onBgAlertModeChanged: (mode) async {
          _bgAlertMode = mode;
          await _store.setBgAlertMode(mode);
          await BackgroundAlertController.instance.updateAlertMode(mode);
        },
        onLogout: _logout,
      ),
    );
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: P5StripesBackground(
        child: SafeArea(
          child: Column(
            children: [
              _buildTopBar(),
              if (!_connected)
                Container(
                  width: double.infinity,
                  color: P5Colors.warn,
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  alignment: Alignment.center,
                  child: const Text(
                    '正在重连服务器...（离线也可进入设置清缓存）',
                    style: TextStyle(
                      color: P5Colors.black,
                      fontWeight: FontWeight.w800,
                      fontSize: 12,
                    ),
                  ),
                ),
              Expanded(
                child: Stack(
                  children: [
                    RefreshIndicator(
                      color: P5Colors.red,
                      backgroundColor: P5Colors.panel,
                      onRefresh:
                          _hasMore ? _loadOlderHistory : _catchUpAfterReconnect,
                      child: _messages.isEmpty
                          ? ListView(
                              physics: const AlwaysScrollableScrollPhysics(),
                              children: const [
                                SizedBox(height: 160),
                                Center(
                                  child: Text(
                                    '暂无消息，发送第一条密信吧',
                                    style: TextStyle(
                                      fontFamily: P5Fonts.artCn,
                                      color: P5Colors.muted,
                                      fontSize: 16,
                                    ),
                                  ),
                                ),
                              ],
                            )
                          : ListView.builder(
                              controller: _scrollCtrl,
                              physics: const AlwaysScrollableScrollPhysics(),
                              padding: const EdgeInsets.fromLTRB(12, 12, 12, 22),
                              itemCount: _messages.length + (_hasMore ? 1 : 0),
                              itemBuilder: (_, idx) {
                                if (_hasMore && idx == 0) {
                                  return Padding(
                                    padding: const EdgeInsets.only(bottom: 12),
                                    child: Center(
                                      child: P5Button(
                                        label: _loadingOlder
                                            ? '加载中...'
                                            : '加载更早的历史记录',
                                        primary: false,
                                        compact: true,
                                        onPressed: _loadingOlder
                                            ? null
                                            : _loadOlderHistory,
                                      ),
                                    ),
                                  );
                                }
                                final msgIdx = _hasMore ? idx - 1 : idx;
                                final msg = _messages[msgIdx];
                                final prev =
                                    msgIdx > 0 ? _messages[msgIdx - 1] : null;
                                final showDivider = prev == null ||
                                    (msg.createdAt - prev.createdAt) >=
                                        5 * 60 * 1000;
                                final itemKey = _msgKeys.putIfAbsent(
                                  msg.id,
                                  () => GlobalKey(),
                                );

                                final contentWidget = msg.isRecalled
                                    ? ChatRecalledRow(
                                        key: itemKey,
                                        message: msg,
                                        isMine: msg.userId == _me.id,
                                      )
                                    : ChatMessageTile(
                                        key: itemKey,
                                        message: msg,
                                        currentUser: _me,
                                        serverUrl: widget.serverUrl,
                                        highlighted:
                                            _highlightedMsgId == msg.id,
                                        onLongPress: () =>
                                            _openMessageActions(msg),
                                        onTapImage: () {
                                          if (msg.imageUrl.trim().isEmpty &&
                                              msg.thumbUrl.trim().isEmpty) {
                                            return;
                                          }
                                          final fullUrl = resolveMediaUrl(
                                            widget.serverUrl,
                                            msg.imageUrl,
                                          );
                                          Navigator.of(context).push(
                                            MaterialPageRoute<void>(
                                              builder: (_) => ImageViewerScreen(
                                                imageUrl: fullUrl,
                                                caption: msg.content,
                                                api: _api,
                                              ),
                                            ),
                                          );
                                        },
                                        onTapReplyQuote: _jumpToMessage,
                                      );

                                if (!showDivider) return contentWidget;
                                return Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    ChatTimeDivider(timestampMs: msg.createdAt),
                                    contentWidget,
                                  ],
                                );
                              },
                            ),
                    ),
                    if (_unreadCount > 0)
                      Positioned(
                        right: 14,
                        bottom: 12,
                        child: ChatUnreadPill(
                          unreadCount: _unreadCount,
                          mentionedMe: _unreadMentionedMe,
                          onTap: () {
                            setState(() {
                              _unreadCount = 0;
                              _unreadMentionedMe = false;
                            });
                            _animateToBottom();
                          },
                        ),
                      ),
                    if (_mentionCandidates.isNotEmpty)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: ChatMentionPopup(
                          candidates: _mentionCandidates,
                          serverUrl: widget.serverUrl,
                          onSelect: _insertMention,
                        ),
                      ),
                  ],
                ),
              ),
              if (_replyTarget != null)
                ChatReplyPreviewBar(
                  target: _replyTarget!,
                  onCancel: () => setState(() => _replyTarget = null),
                ),
              _buildComposer(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTopBar() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: const BoxDecoration(
        color: P5Colors.black,
        border: Border(
          bottom: BorderSide(color: P5Colors.red, width: 3),
        ),
      ),
      child: Row(
        children: [
          Transform(
            transform: Matrix4.skewX(-0.14),
            alignment: Alignment.center,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: P5Colors.red,
                border: Border.all(color: P5Colors.white, width: 2),
              ),
              child: const Text(
                'PHANTOM',
                style: TextStyle(
                  fontFamily: P5Fonts.display,
                  color: P5Colors.white,
                  fontSize: 19,
                  letterSpacing: 1.4,
                  height: 1.0,
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          GestureDetector(
            onTap: _openOnlineSheet,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: P5Colors.panel,
                border: Border.all(color: P5Colors.white, width: 1.8),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: _connected ? P5Colors.ok : P5Colors.warn,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    'ONLINE ${_onlineUsers.length}',
                    style: P5TextStyles.displayBadge,
                  ),
                ],
              ),
            ),
          ),
          const Spacer(),
          IconButton(
            tooltip: '个人资料',
            onPressed: _openProfileSheet,
            icon: const Icon(Icons.person_outline, color: P5Colors.white),
          ),
          IconButton(
            tooltip: '缓存与设置',
            onPressed: _openSettingsSheet,
            icon: const Icon(Icons.tune, color: P5Colors.white),
          ),
        ],
      ),
    );
  }

  Widget _buildComposer() {
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
      decoration: const BoxDecoration(
        color: P5Colors.black,
        border: Border(
          top: BorderSide(color: P5Colors.white, width: 2.5),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          P5Button(
            label: _uploadingImage ? _uploadStatus : '图',
            primary: false,
            compact: true,
            icon: Icons.image_outlined,
            onPressed: _uploadingImage ? null : _showImageSourcePicker,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: _msgCtrl,
              minLines: 1,
              maxLines: 4,
              maxLength: 2000,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => _sendText(),
              decoration: const InputDecoration(
                hintText: '输入消息...',
                counterText: '',
                isDense: true,
              ),
            ),
          ),
          const SizedBox(width: 8),
          P5Button(
            label: '发送',
            compact: true,
            onPressed: _sendText,
          ),
        ],
      ),
    );
  }
}
