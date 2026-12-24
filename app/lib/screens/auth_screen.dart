import 'dart:async';

import 'package:flutter/material.dart';

import '../models/chat_models.dart';
import '../services/api_client.dart';
import '../services/local_store.dart';
import '../theme/p5_theme.dart';
import '../theme/p5_widgets.dart';

class AuthScreen extends StatefulWidget {
  static const String defaultServerUrl = String.fromEnvironment(
    'PHANTOM_DEFAULT_SERVER_URL',
    defaultValue: 'http://120.46.94.180:37429',
  );

  final String initialServerUrl;
  final void Function(String serverUrl, String token, ChatUser user)
      onAuthenticated;

  const AuthScreen({
    super.key,
    required this.initialServerUrl,
    required this.onAuthenticated,
  });

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  final _serverCtrl = TextEditingController();
  final _usernameCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  final _nicknameCtrl = TextEditingController();
  final _inviteCtrl = TextEditingController();
  final _store = LocalStore();

  Timer? _configDebounce;
  bool _isRegister = false;
  bool _inviteRequired = false;
  bool _submitting = false;
  bool _clearingCache = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _serverCtrl.text = widget.initialServerUrl.isNotEmpty
        ? widget.initialServerUrl
        : AuthScreen.defaultServerUrl;
    _serverCtrl.addListener(_onServerUrlChanged);
    if (_serverCtrl.text.isNotEmpty) {
      unawaited(_probeServerConfig(_serverCtrl.text));
    }
  }

  @override
  void dispose() {
    _configDebounce?.cancel();
    _serverCtrl.removeListener(_onServerUrlChanged);
    _serverCtrl.dispose();
    _usernameCtrl.dispose();
    _passwordCtrl.dispose();
    _nicknameCtrl.dispose();
    _inviteCtrl.dispose();
    super.dispose();
  }

  void _onServerUrlChanged() {
    _configDebounce?.cancel();
    final raw = _serverCtrl.text.trim();
    if (raw.isEmpty) return;
    _configDebounce = Timer(const Duration(milliseconds: 550), () {
      if (mounted) {
        unawaited(_probeServerConfig(raw));
      }
    });
  }

  Future<void> _probeServerConfig(String rawUrl) async {
    final normalized = normalizeServerUrl(rawUrl);
    if (normalized.isEmpty) return;
    try {
      final api = ChatApiClient(serverUrl: normalized);
      final config = await api.fetchConfig();
      if (!mounted) return;
      if (normalizeServerUrl(_serverCtrl.text) == normalized &&
          _inviteRequired != config.inviteRequired) {
        setState(() => _inviteRequired = config.inviteRequired);
      }
    } catch (_) {
      // Silent best-effort probe: never block auth if server is unreachable.
    }
  }

  Future<void> _clearLocalCache() async {
    if (_clearingCache) return;
    setState(() => _clearingCache = true);
    try {
      await _store.clearAllLocalCacheFromAuth();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已清除本机缓存与图片临时文件（保留服务器地址）')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('清除缓存失败：$e')),
      );
    } finally {
      if (mounted) setState(() => _clearingCache = false);
    }
  }

  Future<void> _submit() async {
    final server = normalizeServerUrl(_serverCtrl.text);
    final username = _usernameCtrl.text.trim();
    final password = _passwordCtrl.text;
    final nickname = _nicknameCtrl.text.trim();
    final inviteCode = _inviteCtrl.text.trim();

    if (server.isEmpty) {
      setState(() => _error = '请输入服务器地址');
      return;
    }
    if (username.isEmpty || password.isEmpty) {
      setState(() => _error = '请输入用户名和密码');
      return;
    }
    if (_isRegister && nickname.isEmpty) {
      setState(() => _error = '注册时请填写昵称');
      return;
    }
    if (_isRegister && _inviteRequired && inviteCode.isEmpty) {
      setState(() => _error = '当前频道已开启邀请码，请填写邀请码');
      return;
    }

    setState(() {
      _submitting = true;
      _error = null;
    });

    try {
      await _store.saveServerUrl(server);
      final api = ChatApiClient(serverUrl: server);
      final res = _isRegister
          ? await api.register(
              username: username,
              password: password,
              nickname: nickname,
              inviteCode: inviteCode,
            )
          : await api.login(
              username: username,
              password: password,
            );
      await _store.saveSession(
        serverUrl: server,
        token: res.token,
        user: res.user,
      );
      if (!mounted) return;
      widget.onAuthenticated(server, res.token, res.user);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = '连接服务器失败，请检查地址与网络：$e');
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: P5StripesBackground(
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 28),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Transform.rotate(
                      angle: -0.035,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 14,
                        ),
                        decoration: BoxDecoration(
                          color: P5Colors.red,
                          border: Border.all(color: P5Colors.black, width: 3),
                          boxShadow: const [
                            BoxShadow(
                              color: P5Colors.white,
                              offset: Offset(6, 6),
                              blurRadius: 0,
                            ),
                          ],
                        ),
                        child: const Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'PHANTOM CHAT',
                              style: TextStyle(
                                fontFamily: P5Fonts.display,
                                color: P5Colors.white,
                                fontSize: 32,
                                letterSpacing: 2.0,
                                height: 1.0,
                              ),
                            ),
                            SizedBox(height: 4),
                            Text(
                              '怪盗密信 // 公共频道',
                              style: TextStyle(
                                fontFamily: P5Fonts.artCn,
                                color: P5Colors.white,
                                fontSize: 17,
                                letterSpacing: 1.2,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 24),
                    P5Card(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: _ModeTab(
                                  label: '登录 LOGIN',
                                  active: !_isRegister,
                                  onTap: () => setState(() {
                                    _isRegister = false;
                                    _error = null;
                                  }),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: _ModeTab(
                                  label: '注册 JOIN',
                                  active: _isRegister,
                                  onTap: () {
                                    setState(() {
                                      _isRegister = true;
                                      _error = null;
                                    });
                                    unawaited(
                                      _probeServerConfig(_serverCtrl.text),
                                    );
                                  },
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 18),
                          TextField(
                            controller: _serverCtrl,
                            keyboardType: TextInputType.url,
                            decoration: const InputDecoration(
                              labelText: '服务器地址 SERVER',
                              hintText: '例：120.46.94.180:37429',
                            ),
                          ),
                          const SizedBox(height: 14),
                          TextField(
                            controller: _usernameCtrl,
                            decoration: const InputDecoration(
                              labelText: '用户名 USERNAME',
                              hintText: '3~24位字母、数字或下划线',
                            ),
                          ),
                          const SizedBox(height: 14),
                          TextField(
                            controller: _passwordCtrl,
                            obscureText: true,
                            decoration: const InputDecoration(
                              labelText: '密码 PASSWORD',
                              hintText: '至少 4 位',
                            ),
                          ),
                          if (_isRegister) ...[
                            const SizedBox(height: 14),
                            TextField(
                              controller: _nicknameCtrl,
                              decoration: const InputDecoration(
                                labelText: '昵称 NICKNAME',
                                hintText: '聊天室显示的名称',
                              ),
                            ),
                            const SizedBox(height: 14),
                            TextField(
                              controller: _inviteCtrl,
                              decoration: InputDecoration(
                                labelText: '邀请码 INVITE CODE',
                                hintText: _inviteRequired
                                    ? '邀请码（本群已开启，必填）'
                                    : '邀请码（若群开启则必填）',
                              ),
                            ),
                          ],
                          if (_error != null) ...[
                            const SizedBox(height: 14),
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: P5Colors.red.withValues(alpha: 0.2),
                                border: const Border(
                                  left: BorderSide(
                                    color: P5Colors.red,
                                    width: 4,
                                  ),
                                ),
                              ),
                              child: Text(
                                _error!,
                                style: const TextStyle(
                                  color: Color(0xFFFECACA),
                                  fontSize: 13,
                                ),
                              ),
                            ),
                          ],
                          const SizedBox(height: 18),
                          P5Button(
                            label: _submitting
                                ? '连接中...'
                                : (_isRegister ? '注册并进入频道' : '进入公共频道'),
                            onPressed: _submitting ? null : _submit,
                            icon: Icons.bolt,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    P5Button(
                      label: _clearingCache ? '清理中...' : '清除本机缓存',
                      primary: false,
                      compact: true,
                      icon: Icons.cleaning_services_outlined,
                      onPressed: _clearingCache ? null : _clearLocalCache,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ModeTab extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _ModeTab({
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Transform(
        transform: Matrix4.skewX(-0.1),
        alignment: Alignment.center,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            color: active ? P5Colors.white : P5Colors.black,
            border: Border.all(
              color: active ? P5Colors.red : const Color(0xFF444444),
              width: 2,
            ),
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            style: TextStyle(
              fontFamily: P5Fonts.artCn,
              color: active ? P5Colors.black : P5Colors.muted,
              fontSize: 15,
              letterSpacing: 0.8,
            ),
          ),
        ),
      ),
    );
  }
}
