import 'package:flutter/material.dart';

import 'models/chat_models.dart';
import 'screens/auth_screen.dart';
import 'screens/chat_screen.dart';
import 'services/api_client.dart';
import 'services/background_alert_service.dart';
import 'services/local_store.dart';
import 'services/notification_service.dart';
import 'theme/p5_theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  BackgroundAlertController.instance.initForegroundTask();
  NotificationService.instance.init();
  runApp(const PhantomChatApp());
}

class PhantomChatApp extends StatelessWidget {
  const PhantomChatApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Phantom Chat',
      debugShowCheckedModeBanner: false,
      theme: buildP5Theme(),
      home: const _RootRouter(),
    );
  }
}

class _RootRouter extends StatefulWidget {
  const _RootRouter();

  @override
  State<_RootRouter> createState() => _RootRouterState();
}

class _RootRouterState extends State<_RootRouter> {
  final _store = LocalStore();

  bool _loading = true;
  String _serverUrl = '';
  String _token = '';
  ChatUser? _user;

  @override
  void initState() {
    super.initState();
    _restoreSession();
  }

  Future<void> _restoreSession() async {
    final stored = await _store.loadSession();
    if (!mounted) return;

    _serverUrl = stored.serverUrl;
    if (!stored.isLoggedIn) {
      setState(() => _loading = false);
      return;
    }

    try {
      final api = ChatApiClient(
        serverUrl: stored.serverUrl,
        token: stored.token,
      );
      final freshUser = await api.fetchMe();
      await _store.saveUser(freshUser);
      if (!mounted) return;
      setState(() {
        _token = stored.token;
        _user = freshUser;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (e.statusCode == 401 || e.statusCode == 403) {
        await _store.clearAuthOnly();
        await BackgroundAlertController.instance.stop();
        if (!mounted) return;
        setState(() {
          _token = '';
          _user = null;
          _loading = false;
        });
      } else {
        // Non-auth HTTP error (e.g. 502/503): allow offline entry with cached user.
        if (!mounted) return;
        setState(() {
          _token = stored.user != null ? stored.token : '';
          _user = stored.user;
          _loading = false;
        });
      }
    } catch (_) {
      // Offline startup: allow entering ChatScreen with cached user so user can
      // inspect cached chat, clear local cache, or logout while WS retries.
      if (!mounted) return;
      setState(() {
        _token = stored.user != null ? stored.token : '';
        _user = stored.user;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(
        backgroundColor: P5Colors.black,
        body: Center(
          child: CircularProgressIndicator(color: P5Colors.red),
        ),
      );
    }

    if (_token.isNotEmpty && _user != null && _serverUrl.isNotEmpty) {
      return ChatScreen(
        serverUrl: _serverUrl,
        token: _token,
        initialUser: _user!,
        onLoggedOut: () {
          setState(() {
            _token = '';
            _user = null;
          });
        },
      );
    }

    return AuthScreen(
      initialServerUrl: _serverUrl,
      onAuthenticated: (serverUrl, token, user) {
        setState(() {
          _serverUrl = serverUrl;
          _token = token;
          _user = user;
        });
      },
    );
  }
}
