import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:http/http.dart' as http;
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../models/chat_models.dart';
import 'notification_service.dart';

const String kBgServerUrl = 'bg_server_url';
const String kBgToken = 'bg_token';
const String kBgUserId = 'bg_user_id';
const String kBgAlertMode = 'bg_alert_mode'; // 'all' | 'mention'
const String kBgLastMsgId = 'bg_last_msg_id';
const String kBgIsForeground = 'bg_is_foreground';
const String kBgFgLeaseMs = 'bg_fg_lease_ms';

/// Background isolate entry point for flutter_foreground_task (v8.x).
@pragma('vm:entry-point')
void startPhantomBgCallback() {
  FlutterForegroundTask.setTaskHandler(PhantomBgTaskHandler());
}

class PhantomBgTaskHandler extends TaskHandler {
  String _serverUrl = '';
  String _token = '';
  int _myUserId = 0;
  String _alertMode = 'all';
  int _lastMsgId = 0;

  // Fail-closed foreground lease: considered foreground ONLY if lease <= 15s old.
  bool _isForeground = false;
  DateTime? _lastForegroundLeaseAt;

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _wsSub;
  Timer? _pingTimer;
  Timer? _reconnectTimer;

  bool _wsConnected = false;
  bool _disposed = false;
  bool _polling = false;
  int _reconnectSeconds = 2;
  DateTime? _lastActivityAt;

  bool get _effectiveForeground {
    if (!_isForeground || _lastForegroundLeaseAt == null) return false;
    return DateTime.now().difference(_lastForegroundLeaseAt!).inSeconds <= 15;
  }

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    _disposed = false;
    await NotificationService.instance.init();

    _serverUrl = normalizeServerUrl(
      await FlutterForegroundTask.getData<String>(key: kBgServerUrl) ?? '',
    );
    _token = await FlutterForegroundTask.getData<String>(key: kBgToken) ?? '';
    _myUserId = await FlutterForegroundTask.getData<int>(key: kBgUserId) ?? 0;
    _alertMode =
        await FlutterForegroundTask.getData<String>(key: kBgAlertMode) ?? 'all';
    _lastMsgId =
        await FlutterForegroundTask.getData<int>(key: kBgLastMsgId) ?? 0;
    _isForeground =
        (await FlutterForegroundTask.getData<bool>(key: kBgIsForeground)) ==
            true;
    final leaseMs =
        await FlutterForegroundTask.getData<int>(key: kBgFgLeaseMs);
    _lastForegroundLeaseAt =
        leaseMs != null ? DateTime.fromMillisecondsSinceEpoch(leaseMs) : null;

    if (_serverUrl.isNotEmpty && _token.isNotEmpty) {
      _connectWebSocket();
    }
  }

  @override
  void onReceiveData(Object data) {
    if (data is! Map) return;
    final type = data['type']?.toString();
    if (type == 'lifecycle') {
      final fg = data['is_foreground'] == true;
      _isForeground = fg;
      if (fg) {
        final rawLease = data['lease_at_ms'];
        final leaseMs = rawLease is num ? rawLease.toInt() : null;
        _lastForegroundLeaseAt = leaseMs != null
            ? DateTime.fromMillisecondsSinceEpoch(leaseMs)
            : DateTime.now();
      } else {
        _lastForegroundLeaseAt = null;
      }
      final rawLastId = data['last_msg_id'];
      if (rawLastId is num && rawLastId.toInt() > _lastMsgId) {
        _lastMsgId = rawLastId.toInt();
        unawaited(
          FlutterForegroundTask.saveData(key: kBgLastMsgId, value: _lastMsgId),
        );
      }
    } else if (type == 'config') {
      final newUrl = data['server_url']?.toString();
      final newToken = data['token']?.toString();
      final newUserId = data['user_id'];
      final newMode = data['alert_mode']?.toString();
      final newLastId = data['last_msg_id'];

      var reconnectNeeded = false;
      if (newUrl != null && newUrl.isNotEmpty) {
        final normalized = normalizeServerUrl(newUrl);
        if (normalized != _serverUrl) {
          _serverUrl = normalized;
          reconnectNeeded = true;
        }
      }
      if (newToken != null && newToken.isNotEmpty && newToken != _token) {
        _token = newToken;
        reconnectNeeded = true;
      }
      if (newUserId is num) {
        _myUserId = newUserId.toInt();
      }
      if (newMode == 'all' || newMode == 'mention') {
        _alertMode = newMode!;
      }
      if (newLastId is num && newLastId.toInt() > _lastMsgId) {
        _lastMsgId = newLastId.toInt();
      }
      _updateBanner();
      if (reconnectNeeded && _serverUrl.isNotEmpty && _token.isNotEmpty) {
        _cleanupSocket();
        _connectWebSocket();
      }
    }
  }

  @override
  void onRepeatEvent(DateTime timestamp) {
    if (_disposed || _serverUrl.isEmpty || _token.isEmpty) return;

    if (_wsConnected && _lastActivityAt != null) {
      final staleSec = DateTime.now().difference(_lastActivityAt!).inSeconds;
      if (staleSec > 48) {
        _handleWsDisconnect();
      }
    }

    if (!_wsConnected) {
      _connectWebSocket();
      unawaited(_pollHttpFallback());
    }
  }

  @override
  Future<void> onDestroy(DateTime timestamp) async {
    _disposed = true;
    _reconnectTimer?.cancel();
    _cleanupSocket();
  }

  @override
  void onNotificationPressed() {
    FlutterForegroundTask.launchApp('/');
  }

  Uri _buildWsUri() {
    final httpUri = Uri.parse(_serverUrl);
    final scheme = httpUri.scheme == 'https' ? 'wss' : 'ws';
    return httpUri.replace(
      scheme: scheme,
      path: '${httpUri.path}/ws',
      queryParameters: {'token': _token},
    );
  }

  void _connectWebSocket() {
    if (_disposed || _wsConnected || _serverUrl.isEmpty || _token.isEmpty) {
      return;
    }
    _reconnectTimer?.cancel();
    _cleanupSocket();

    try {
      final channel = IOWebSocketChannel.connect(
        _buildWsUri(),
        pingInterval: const Duration(seconds: 20),
        connectTimeout: const Duration(seconds: 6),
      );
      _channel = channel;
      _wsSub = channel.stream.listen(
        _onWsMessage,
        onError: (_) => _handleWsDisconnect(),
        onDone: () {
          final code = channel.closeCode;
          if (code == 4401 || code == 4403) {
            _cleanupSocket();
            return;
          }
          _handleWsDisconnect();
        },
        cancelOnError: true,
      );

      _wsConnected = true;
      _lastActivityAt = DateTime.now();
      _reconnectSeconds = 2;

      _pingTimer = Timer.periodic(const Duration(seconds: 20), (_) {
        try {
          _channel?.sink.add(jsonEncode({'type': 'ping'}));
        } catch (_) {
          _handleWsDisconnect();
        }
      });
      _updateBanner();
    } catch (_) {
      _handleWsDisconnect();
    }
  }

  void _handleWsDisconnect() {
    _cleanupSocket();
    _updateBanner();
    if (_disposed) return;

    final delay = Duration(seconds: _reconnectSeconds);
    _reconnectSeconds = (_reconnectSeconds * 2).clamp(2, 16);
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(delay, _connectWebSocket);
  }

  void _cleanupSocket() {
    _pingTimer?.cancel();
    _pingTimer = null;
    _wsSub?.cancel();
    _wsSub = null;
    try {
      _channel?.sink.close();
    } catch (_) {}
    _channel = null;
    _wsConnected = false;
  }

  Future<void> _onWsMessage(dynamic raw) async {
    if (_disposed || raw is! String) return;
    _lastActivityAt = DateTime.now();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return;
      final type = decoded['type']?.toString() ?? '';
      if (type == 'init') {
        _wsConnected = true;
        _updateBanner();
      } else if (type == 'message' &&
          decoded['message'] is Map<String, dynamic>) {
        await _processIncomingMessage(
          decoded['message'] as Map<String, dynamic>,
        );
      }
    } catch (_) {}
  }

  Future<void> _pollHttpFallback() async {
    if (_polling || _disposed || _serverUrl.isEmpty || _token.isEmpty) return;
    _polling = true;
    try {
      final base = Uri.parse(_serverUrl);
      final query = <String, String>{
        'limit': _lastMsgId > 0 ? '20' : '1',
      };
      if (_lastMsgId > 0) {
        query['after_id'] = '$_lastMsgId';
      }
      final uri = base.replace(
        path: '${base.path}/api/messages',
        queryParameters: query,
      );
      final resp = await http.get(
        uri,
        headers: {'Authorization': 'Bearer $_token'},
      ).timeout(const Duration(seconds: 6));
      if (resp.statusCode < 200 || resp.statusCode >= 300) return;

      final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
      if (decoded is! Map<String, dynamic>) return;
      final rawList = decoded['messages'];
      if (rawList is! List) return;

      // If _lastMsgId was 0, seed watermark silently so we don't alert on history.
      if (_lastMsgId == 0) {
        for (final item in rawList) {
          if (item is Map<String, dynamic>) {
            final id = (item['id'] as num?)?.toInt() ?? 0;
            if (id > _lastMsgId) _lastMsgId = id;
          }
        }
        if (_lastMsgId > 0) {
          await FlutterForegroundTask.saveData(
            key: kBgLastMsgId,
            value: _lastMsgId,
          );
        }
        return;
      }

      for (final item in rawList) {
        if (item is Map<String, dynamic>) {
          await _processIncomingMessage(item);
        }
      }
    } catch (_) {
      // Next repeat interval will retry.
    } finally {
      _polling = false;
    }
  }

  Future<void> _processIncomingMessage(Map<String, dynamic> raw) async {
    ChatMessage msg;
    try {
      msg = ChatMessage.fromJson(raw);
    } catch (_) {
      return;
    }

    if (msg.id <= _lastMsgId) return;
    _lastMsgId = msg.id;
    await FlutterForegroundTask.saveData(key: kBgLastMsgId, value: _lastMsgId);

    if (msg.isRecalled) return;
    if (_myUserId > 0 && msg.userId == _myUserId) return;
    if (_effectiveForeground) return;

    final mentionedMe = _myUserId > 0 && msg.mentions.contains(_myUserId);
    if (_alertMode == 'mention' && !mentionedMe) return;

    final title = mentionedMe ? '[有人@你] ${msg.nickname}' : msg.nickname;
    final body = msg.isImage
        ? (msg.content.isNotEmpty ? '[图片] ${msg.content}' : '[图片]')
        : msg.content;

    await NotificationService.instance.showMessageVibrationAlert(
      title: title,
      body: body,
    );
  }

  void _updateBanner() {
    final modeText = _alertMode == 'mention' ? '仅@我震动' : '全部新消息震动';
    final linkText = _wsConnected ? '长连接在线' : '轮询重连中';
    FlutterForegroundTask.updateService(
      notificationTitle: 'Phantom Chat ($linkText)',
      notificationText: '$modeText · 震动保活运行中',
    );
  }
}

/// Main-isolate controller used by main.dart, ChatScreen, and SettingsSheet.
class BackgroundAlertController {
  BackgroundAlertController._();
  static final BackgroundAlertController instance =
      BackgroundAlertController._();

  bool _initialized = false;

  bool get isSupported => !kIsWeb && Platform.isAndroid;

  void initForegroundTask() {
    if (_initialized || !isSupported) return;
    try {
      FlutterForegroundTask.initCommunicationPort();
      FlutterForegroundTask.init(
        androidNotificationOptions: AndroidNotificationOptions(
          channelId: 'phantom_chat_fg_service',
          channelName: 'Phantom Chat 后台保活',
          channelDescription: '保持聊天连接以接收震动消息提醒',
          channelImportance: NotificationChannelImportance.LOW,
          priority: NotificationPriority.LOW,
          playSound: false,
          enableVibration: false,
          onlyAlertOnce: true,
        ),
        iosNotificationOptions: const IOSNotificationOptions(
          showNotification: false,
          playSound: false,
        ),
        foregroundTaskOptions: ForegroundTaskOptions(
          eventAction: ForegroundTaskEventAction.repeat(15000),
          autoRunOnBoot: false,
          autoRunOnMyPackageReplaced: false,
          allowWakeLock: true,
          allowWifiLock: true,
        ),
      );
      _initialized = true;
    } catch (_) {
      // Safe no-op in host-VM unit tests.
    }
  }

  Future<bool> requestPermissions() async {
    if (!isSupported) return false;
    try {
      final perm = await FlutterForegroundTask.checkNotificationPermission();
      if (perm != NotificationPermission.granted) {
        final req =
            await FlutterForegroundTask.requestNotificationPermission();
        return req == NotificationPermission.granted;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> isIgnoringBatteryOptimizations() async {
    if (!isSupported) return false;
    try {
      return await FlutterForegroundTask.isIgnoringBatteryOptimizations;
    } catch (_) {
      return false;
    }
  }

  Future<bool> requestIgnoreBatteryOptimization() async {
    if (!isSupported) return false;
    try {
      return await FlutterForegroundTask.requestIgnoreBatteryOptimization();
    } catch (_) {
      return false;
    }
  }

  Future<bool> isRunning() async {
    if (!isSupported) return false;
    try {
      return await FlutterForegroundTask.isRunningService;
    } catch (_) {
      return false;
    }
  }

  Future<void> syncConfigAndStart({
    required String serverUrl,
    required String token,
    required int userId,
    required String alertMode,
    required int lastMsgId,
    bool isForeground = true,
  }) async {
    if (!isSupported) return;
    initForegroundTask();
    try {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      await FlutterForegroundTask.saveData(
        key: kBgServerUrl,
        value: normalizeServerUrl(serverUrl),
      );
      await FlutterForegroundTask.saveData(key: kBgToken, value: token);
      await FlutterForegroundTask.saveData(key: kBgUserId, value: userId);
      await FlutterForegroundTask.saveData(key: kBgAlertMode, value: alertMode);
      if (lastMsgId > 0) {
        await FlutterForegroundTask.saveData(
          key: kBgLastMsgId,
          value: lastMsgId,
        );
      }
      await FlutterForegroundTask.saveData(
        key: kBgIsForeground,
        value: isForeground,
      );
      await FlutterForegroundTask.saveData(
        key: kBgFgLeaseMs,
        value: isForeground ? nowMs : 0,
      );

      final running = await FlutterForegroundTask.isRunningService;
      if (running) {
        FlutterForegroundTask.sendDataToTask({
          'type': 'config',
          'server_url': normalizeServerUrl(serverUrl),
          'token': token,
          'user_id': userId,
          'alert_mode': alertMode,
          'last_msg_id': lastMsgId,
        });
        FlutterForegroundTask.sendDataToTask({
          'type': 'lifecycle',
          'is_foreground': isForeground,
          'lease_at_ms': nowMs,
          'last_msg_id': lastMsgId,
        });
      } else {
        await requestPermissions();
        final modeText = alertMode == 'mention' ? '仅@我震动' : '全部新消息震动';
        await FlutterForegroundTask.startService(
          serviceId: 5001,
          notificationTitle: 'Phantom Chat 后台保活中',
          notificationText: '$modeText · 纯震动保活运行中',
          callback: startPhantomBgCallback,
        );
      }
    } catch (_) {}
  }

  Future<void> stop() async {
    if (!isSupported) return;
    try {
      if (await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.stopService();
      }
    } catch (_) {}
  }

  Future<void> updateForegroundLease(
    bool isForeground, {
    int? lastMsgId,
  }) async {
    if (!isSupported) return;
    try {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      await FlutterForegroundTask.saveData(
        key: kBgIsForeground,
        value: isForeground,
      );
      await FlutterForegroundTask.saveData(
        key: kBgFgLeaseMs,
        value: isForeground ? nowMs : 0,
      );
      if (lastMsgId != null && lastMsgId > 0) {
        await FlutterForegroundTask.saveData(
          key: kBgLastMsgId,
          value: lastMsgId,
        );
      }
      if (await FlutterForegroundTask.isRunningService) {
        FlutterForegroundTask.sendDataToTask({
          'type': 'lifecycle',
          'is_foreground': isForeground,
          'lease_at_ms': nowMs,
          if (lastMsgId != null && lastMsgId > 0) 'last_msg_id': lastMsgId,
        });
      }
    } catch (_) {}
  }

  Future<void> updateAlertMode(String mode) async {
    if (!isSupported) return;
    try {
      final normalized = mode == 'mention' ? 'mention' : 'all';
      await FlutterForegroundTask.saveData(
        key: kBgAlertMode,
        value: normalized,
      );
      if (await FlutterForegroundTask.isRunningService) {
        FlutterForegroundTask.sendDataToTask({
          'type': 'config',
          'alert_mode': normalized,
        });
      }
    } catch (_) {}
  }
}
