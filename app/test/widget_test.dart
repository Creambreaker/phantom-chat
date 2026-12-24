import 'dart:convert';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:phantom_chat_app/main.dart';
import 'package:phantom_chat_app/models/chat_models.dart';
import 'package:phantom_chat_app/screens/chat_screen.dart';
import 'package:phantom_chat_app/screens/chat_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> _msgJson({
  required int id,
  required String content,
  int userId = 1,
}) =>
    {
      'id': id,
      'user_id': userId,
      'username': 'king',
      'nickname': 'KING',
      'avatar_url': '',
      'msg_type': 'text',
      'content': content,
      'image_url': '',
      'thumb_url': '',
      'image_w': 0,
      'image_h': 0,
      'created_at': 1700000000000 + id * 1000,
      'role': 'admin',
      'mentions': <int>[],
      'recalled_at': null,
    };

void main() {
  testWidgets('PhantomChatApp renders P5 Auth screen with offline clear cache', (
    WidgetTester tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const PhantomChatApp());
    await tester.pumpAndSettle();

    expect(find.text('PHANTOM CHAT'), findsOneWidget);
    expect(find.text('登录 LOGIN'), findsOneWidget);
    expect(find.text('注册 JOIN'), findsOneWidget);
    expect(find.text('清除本机缓存'), findsOneWidget);
    expect(find.text('http://120.46.94.180:37429'), findsOneWidget);

    // Switch to Register tab and verify nickname & invite fields appear
    await tester.tap(find.text('注册 JOIN'));
    await tester.pumpAndSettle();
    expect(find.text('昵称 NICKNAME'), findsOneWidget);
  });

  group('ChatMessageTile expired image placeholder', () {
    const me = ChatUser(
      id: 1,
      username: 'joker',
      nickname: 'Joker',
      avatarUrl: '',
      createdAt: 1000,
    );

    testWidgets(
        'renders expired placeholder with tap disabled when image URLs are empty',
        (WidgetTester tester) async {
      var tapped = false;
      const expiredMsg = ChatMessage(
        id: 10,
        userId: 2,
        username: 'mona',
        nickname: 'Mona',
        avatarUrl: '',
        msgType: 'image',
        content: '旧图说明',
        imageUrl: '',
        thumbUrl: '',
        imageW: 0,
        imageH: 0,
        createdAt: 1700000000000,
        replyToId: 9,
        replyTo: ReplySnippet(
          id: 9,
          userId: 1,
          nickname: 'Joker',
          msgType: 'text',
          content: '原消息',
          thumbUrl: '',
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChatMessageTile(
              message: expiredMsg,
              currentUser: me,
              serverUrl: 'http://127.0.0.1:8000',
              highlighted: false,
              onLongPress: () {},
              onTapImage: () => tapped = true,
              onTapReplyQuote: (_) {},
            ),
          ),
        ),
      );

      expect(find.text('图片已过期自动清理'), findsOneWidget);
      expect(find.text('旧图说明'), findsOneWidget);
      expect(find.text('原消息'), findsOneWidget);
      expect(find.byType(CachedNetworkImage), findsNothing);
      expect(find.byIcon(Icons.broken_image), findsNothing);

      await tester.tap(find.text('图片已过期自动清理'));
      await tester.pump();
      expect(tapped, isFalse);
    });

    testWidgets('valid image remains clickable and shows no expired placeholder',
        (WidgetTester tester) async {
      var tapped = false;
      const validMsg = ChatMessage(
        id: 11,
        userId: 2,
        username: 'mona',
        nickname: 'Mona',
        avatarUrl: '',
        msgType: 'image',
        content: '',
        imageUrl: '/uploads/images/full.jpg',
        thumbUrl: '/uploads/images/thumb.jpg',
        imageW: 800,
        imageH: 600,
        createdAt: 1700000000000,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChatMessageTile(
              message: validMsg,
              currentUser: me,
              serverUrl: 'http://127.0.0.1:8000',
              highlighted: false,
              onLongPress: () {},
              onTapImage: () => tapped = true,
              onTapReplyQuote: (_) {},
            ),
          ),
        ),
      );

      expect(find.text('图片已过期自动清理'), findsNothing);
      expect(find.byType(CachedNetworkImage), findsOneWidget);

      await tester.tap(find.byType(CachedNetworkImage));
      await tester.pump();
      expect(tapped, isTrue);
    });
  });

  testWidgets(
      'ChatScreen regulated history restoration fetches latest batch and paginates older messages on demand',
      (WidgetTester tester) async {
    final tempDir = Directory.systemTemp.createTempSync('phantom_widget_');
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathChannel, (call) async {
      if (call.method == 'getTemporaryDirectory' ||
          call.method == 'getApplicationSupportDirectory' ||
          call.method == 'getApplicationDocumentsDirectory') {
        return '${tempDir.path}/nonexistent_cache';
      }
      return null;
    });

    final recordedQueries = <Map<String, String>>[];
    final mockClient = MockClient((req) async {
      http.Response jsonResp(Map<String, dynamic> body) => http.Response.bytes(
            utf8.encode(jsonEncode(body)),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );

      if (req.url.path == '/api/config') {
        return jsonResp({
          'invite_required': false,
          'max_text_length': 2000,
          'recall_window_seconds': 120,
        });
      }
      if (req.url.path == '/api/members') {
        return jsonResp({'members': []});
      }
      if (req.url.path == '/api/messages') {
        final qp = Map<String, String>.from(req.url.queryParameters);
        recordedQueries.add(qp);
        final afterId = qp['after_id'];
        final beforeId = qp['before_id'];
        if (afterId == '5') {
          return jsonResp({
            'messages': [_msgJson(id: 6, content: '最新第6条')],
            'has_more': false,
          });
        }
        if (beforeId == '4') {
          return jsonResp({
            'messages': [
              _msgJson(id: 2, content: '第2条'),
              _msgJson(id: 3, content: '第3条'),
            ],
            'has_more': false,
          });
        }
        return jsonResp({
          'messages': [
            _msgJson(id: 4, content: '第4条'),
            _msgJson(id: 5, content: '第5条'),
            _msgJson(id: 6, content: '最新第6条'),
          ],
          'has_more': true,
        });
      }
      return http.Response('not found', 404);
    });

    try {
      await http.runWithClient(() async {
        SharedPreferences.setMockInitialValues({'phantom_cleared_before_id': 5});
        const user = ChatUser(
          id: 1,
          username: 'king',
          nickname: 'KING',
          avatarUrl: '',
          createdAt: 1000,
          role: 'admin',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ChatScreen(
              serverUrl: 'http://127.0.0.1:8000',
              token: 'tok',
              initialUser: user,
              onLoggedOut: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('最新第6条'), findsOneWidget);
        expect(find.text('第4条'), findsNothing);

        // Open Settings sheet and tap Restore Server History
        await tester.tap(find.byTooltip('缓存与设置'));
        await tester.pumpAndSettle();

        expect(find.text('恢复查看服务器历史记录'), findsOneWidget);
        await tester.tap(find.text('恢复查看服务器历史记录'));
        await tester.pumpAndSettle();

        // Restoring fetches latest single batch (limit=40, no after_id) rather than pulling all pages
        expect(
          recordedQueries.any(
            (q) =>
                !q.containsKey('after_id') &&
                !q.containsKey('before_id') &&
                q['limit'] == '40',
          ),
          isTrue,
        );
        expect(find.text('第4条'), findsOneWidget);
        expect(find.text('最新第6条'), findsOneWidget);
        expect(find.text('第2条'), findsNothing);
        expect(find.text('加载更早的历史记录'), findsOneWidget);
        expect(find.textContaining('已恢复最新'), findsOneWidget);

        // Tap top Load More to paginate older messages on demand
        await tester.tap(find.text('加载更早的历史记录'));
        await tester.pumpAndSettle();

        expect(
          recordedQueries.any((q) => q['before_id'] == '4' && q['limit'] == '30'),
          isTrue,
        );
        expect(find.text('第2条'), findsOneWidget);
        expect(find.text('第3条'), findsOneWidget);
        expect(find.text('加载更早的历史记录'), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      }, () => mockClient);
    } finally {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathChannel, null);
      if (tempDir.existsSync()) {
        try {
          tempDir.deleteSync(recursive: true);
        } catch (_) {}
      }
    }
  });
}
