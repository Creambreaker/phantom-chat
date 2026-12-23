import 'package:flutter_test/flutter_test.dart';
import 'package:phantom_chat_app/main.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

    // Switch to Register tab and verify nickname & invite fields appear
    await tester.tap(find.text('注册 JOIN'));
    await tester.pumpAndSettle();
    expect(find.text('昵称 NICKNAME'), findsOneWidget);
  });
}
