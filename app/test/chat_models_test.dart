import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:phantom_chat_app/models/chat_models.dart';
import 'package:phantom_chat_app/services/api_client.dart';
import 'package:phantom_chat_app/services/local_store.dart';
import 'package:phantom_chat_app/services/notification_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUpAll(() {
    tempDir = Directory.systemTemp.createTempSync('phantom_chat_test_');
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getTemporaryDirectory' ||
          call.method == 'getApplicationSupportDirectory' ||
          call.method == 'getApplicationDocumentsDirectory') {
        return tempDir.path;
      }
      return null;
    });
  });

  tearDownAll(() {
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  group('URL normalization & media resolution', () {
    test('normalizeServerUrl adds http scheme and trims trailing slashes', () {
      expect(
        normalizeServerUrl('192.168.1.5:8000'),
        'http://192.168.1.5:8000',
      );
      expect(
        normalizeServerUrl(' http://1.2.3.4:8000/// '),
        'http://1.2.3.4:8000',
      );
      expect(
        normalizeServerUrl('https://chat.example.com/'),
        'https://chat.example.com',
      );
      expect(normalizeServerUrl('   '), '');
    });

    test('resolveMediaUrl resolves relative paths cleanly', () {
      expect(
        resolveMediaUrl('1.2.3.4:8000', '/uploads/images/a.jpg'),
        'http://1.2.3.4:8000/uploads/images/a.jpg',
      );
      expect(
        resolveMediaUrl('http://1.2.3.4:8000/', 'uploads/avatars/u1.jpg'),
        'http://1.2.3.4:8000/uploads/avatars/u1.jpg',
      );
      expect(
        resolveMediaUrl('http://1.2.3.4:8000', 'https://cdn.test/x.jpg'),
        'https://cdn.test/x.jpg',
      );
      expect(resolveMediaUrl('http://1.2.3.4:8000', ''), '');
    });
  });

  group('Phase 1~3 models: config, roles, reply, mentions, recall', () {
    test('ServerConfig parses invite_required and recall_window_seconds', () {
      final cfg = ServerConfig.fromJson({
        'invite_required': true,
        'recall_window_seconds': 180,
      });
      expect(cfg.inviteRequired, isTrue);
      expect(cfg.recallWindowSeconds, 180);
    });

    test('ChatUser parses admin role and banned flag', () {
      final admin = ChatUser.fromJson({
        'id': 1,
        'username': '0000',
        'nickname': 'KING',
        'avatar_url': '',
        'created_at': 1000,
        'role': 'admin',
        'is_banned': 0,
      });
      expect(admin.isAdmin, isTrue);
      expect(admin.isBanned, isFalse);

      final banned = ChatUser.fromJson({
        'id': 2,
        'username': 'bad',
        'nickname': 'Bad',
        'avatar_url': '',
        'created_at': 1000,
        'role': 'member',
        'is_banned': true,
      });
      expect(banned.isAdmin, isFalse);
      expect(banned.isBanned, isTrue);
    });

    test('ChatMessage parses reply_to, mentions, and recalled_at', () {
      final msg = ChatMessage.fromJson({
        'id': 50,
        'user_id': 2,
        'username': 'morgana',
        'nickname': 'Morgana',
        'avatar_url': '',
        'msg_type': 'text',
        'content': '@KING 收到',
        'image_url': '',
        'thumb_url': '',
        'image_w': 0,
        'image_h': 0,
        'created_at': 5000,
        'role': 'member',
        'reply_to_id': 49,
        'reply_to': {
          'id': 49,
          'user_id': 1,
          'nickname': 'KING',
          'msg_type': 'image',
          'content': '',
          'thumb_url': '/uploads/images/t.jpg',
          'recalled_at': null,
        },
        'mentions': [1],
        'recalled_at': null,
      });

      expect(msg.replyToId, 49);
      expect(msg.replyTo, isNotNull);
      expect(msg.replyTo!.previewText, '[图片]');
      expect(msg.mentions, [1]);
      expect(msg.isRecalled, isFalse);

      final recalled = msg.copyWith(recalledAt: 6000, content: '');
      expect(recalled.isRecalled, isTrue);
      expect(
        msg.replyTo!.copyWith(recalledAt: 6000).previewText,
        '原消息已撤回',
      );
    });
  });

  group('LocalStore offline cache clear & pure-vibration config', () {
    test('offline clear watermark & auth clear preserve server URL', () async {
      SharedPreferences.setMockInitialValues({});
      final store = LocalStore();

      await store.saveServerUrl('10.0.0.1:8000');
      await store.clearLocalHistoryAndCache(0);
      expect(await store.isClearAllPending(), isTrue);

      await store.clearLocalHistoryAndCache(42);
      expect(await store.isClearAllPending(), isFalse);
      expect(await store.getClearedBeforeId(), 42);

      await store.setBgAlertEnabled(true);
      await store.setBgAlertMode('mention');
      expect(await store.getBgAlertEnabled(), isTrue);
      expect(await store.getBgAlertMode(), 'mention');

      await store.clearAllLocalCacheFromAuth();
      final session = await store.loadSession();
      expect(session.serverUrl, 'http://10.0.0.1:8000');
      expect(session.clearedBeforeId, 0);
      expect(session.clearAllPending, isFalse);
    });

    test('pure vibration notification details disable sound', () {
      final details = NotificationService.buildMessageNotificationDetails(
        notifId: 4001,
        ticker: 'KING',
      );
      expect(details.playSound, isFalse);
      expect(details.enableVibration, isTrue);
      expect(details.vibrationPattern, NotificationService.vibrationPattern);
    });

    test('restoreServerHistory clears local watermark without touching serverUrl',
        () async {
      SharedPreferences.setMockInitialValues({});
      final store = LocalStore();
      await store.saveServerUrl('10.0.0.2:8000');
      await store.clearLocalHistoryAndCache(88);
      expect(await store.getClearedBeforeId(), 88);

      await store.restoreServerHistory();
      expect(await store.getClearedBeforeId(), 0);
      expect(await store.isClearAllPending(), isFalse);
      final session = await store.loadSession();
      expect(session.serverUrl, 'http://10.0.0.2:8000');
    });
  });

  group('ChatApiClient limit clamping & HTTP 507 detail', () {
    test('fetchMessages clamps limit to 1..100 and surfaces 507 detail',
        () async {
      final capturedLimits = <String?>[];
      final mockClient = MockClient((req) async {
        if (req.url.path == '/api/messages') {
          capturedLimits.add(req.url.queryParameters['limit']);
          return http.Response(
            jsonEncode({'messages': [], 'has_more': false}),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (req.url.path == '/api/messages/image') {
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'detail': '服务器磁盘可用空间不足，已暂停图片上传，文字消息不受影响',
              }),
            ),
            507,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('not found', 404);
      });

      await http.runWithClient(() async {
        final api = ChatApiClient(
          serverUrl: 'http://127.0.0.1:8000',
          token: 'test-token',
        );
        await api.fetchMessages(limit: 500);
        await api.fetchMessages(limit: 0);
        await api.fetchMessages(limit: -10);
        await api.fetchMessages();

        expect(capturedLimits, ['100', '1', '1', '40']);

        final dummyImg = File('${tempDir.path}/dummy_upload.png')
          ..writeAsBytesSync([137, 80, 78, 71]);
        await expectLater(
          () => api.uploadChatImage(dummyImg.path),
          throwsA(
            isA<ApiException>()
                .having((e) => e.statusCode, 'statusCode', 507)
                .having((e) => e.message, 'message', contains('服务器磁盘可用空间不足')),
          ),
        );
      }, () => mockClient);
    });
  });
}
