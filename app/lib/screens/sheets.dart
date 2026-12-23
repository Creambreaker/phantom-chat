import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../models/chat_models.dart';
import '../services/api_client.dart';
import '../services/background_alert_service.dart';
import '../services/notification_service.dart';
import '../theme/p5_theme.dart';
import '../theme/p5_widgets.dart';

class OnlineUsersSheet extends StatelessWidget {
  final List<ChatUser> users;
  final int currentUserId;
  final String serverUrl;

  const OnlineUsersSheet({
    super.key,
    required this.users,
    required this.currentUserId,
    required this.serverUrl,
  });

  @override
  Widget build(BuildContext context) {
    return _SheetContainer(
      title: 'ONLINE // 在线成员 (${users.length})',
      child: users.isEmpty
          ? const Padding(
              padding: EdgeInsets.symmetric(vertical: 20),
              child: Text(
                '暂无在线成员',
                style: TextStyle(color: P5Colors.muted),
                textAlign: TextAlign.center,
              ),
            )
          : ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(context).size.height * 0.55,
              ),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: users.length,
                separatorBuilder: (_, __) => const SizedBox(height: 10),
                itemBuilder: (_, index) {
                  final u = users[index];
                  final isMe = u.id == currentUserId;
                  return Container(
                    padding: const EdgeInsets.all(10),
                    decoration: const BoxDecoration(
                      color: P5Colors.black,
                      border: Border(
                        left: BorderSide(color: P5Colors.ok, width: 4),
                      ),
                    ),
                    child: Row(
                      children: [
                        P5Avatar(
                          fullImageUrl: resolveMediaUrl(serverUrl, u.avatarUrl),
                          nickname: u.nickname,
                          size: 40,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      isMe ? '${u.nickname} (我)' : u.nickname,
                                      style: P5TextStyles.artNickname,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  if (u.isAdmin) ...[
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 5,
                                        vertical: 1,
                                      ),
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
                                ],
                              ),
                              Text(
                                '@${u.username}',
                                style: const TextStyle(
                                  color: P5Colors.muted,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Container(
                          width: 10,
                          height: 10,
                          decoration: const BoxDecoration(
                            color: P5Colors.ok,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
    );
  }
}

class ProfileSheet extends StatefulWidget {
  final ChatUser user;
  final String serverUrl;
  final ChatApiClient api;
  final void Function(ChatUser updated) onUpdated;

  const ProfileSheet({
    super.key,
    required this.user,
    required this.serverUrl,
    required this.api,
    required this.onUpdated,
  });

  @override
  State<ProfileSheet> createState() => _ProfileSheetState();
}

class _ProfileSheetState extends State<ProfileSheet> {
  late ChatUser _user;
  late TextEditingController _nickCtrl;
  final _picker = ImagePicker();
  bool _busy = false;
  String? _statusMsg;
  bool _statusIsError = false;

  @override
  void initState() {
    super.initState();
    _user = widget.user;
    _nickCtrl = TextEditingController(text: _user.nickname);
  }

  @override
  void dispose() {
    _nickCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickAndUploadAvatar() async {
    if (_busy) return;
    final picked = await _picker.pickImage(
      source: ImageSource.gallery,
      maxWidth: 1024,
      maxHeight: 1024,
      imageQuality: 88,
    );
    if (picked == null) return;

    setState(() {
      _busy = true;
      _statusMsg = null;
      _statusIsError = false;
    });

    try {
      final updated = await widget.api.uploadAvatar(picked.path);
      if (!mounted) return;
      setState(() {
        _user = updated;
        _statusMsg = '自定义头像已更新';
        _statusIsError = false;
      });
      widget.onUpdated(updated);
    } catch (e) {
      if (mounted) {
        setState(() {
          _statusMsg = '上传失败：$e';
          _statusIsError = true;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveNickname() async {
    final nick = _nickCtrl.text.trim();
    if (_busy || nick.isEmpty) return;

    setState(() {
      _busy = true;
      _statusMsg = null;
      _statusIsError = false;
    });

    try {
      final updated = await widget.api.updateNickname(nick);
      if (!mounted) return;
      setState(() {
        _user = updated;
        _statusMsg = '昵称已更新';
        _statusIsError = false;
      });
      widget.onUpdated(updated);
    } catch (e) {
      if (mounted) {
        setState(() {
          _statusMsg = '修改失败：$e';
          _statusIsError = true;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: _SheetContainer(
        title: 'PROFILE // 个人资料',
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                P5Avatar(
                  fullImageUrl:
                      resolveMediaUrl(widget.serverUrl, _user.avatarUrl),
                  nickname: _user.nickname,
                  size: 66,
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '@${_user.username}',
                        style: const TextStyle(
                          color: P5Colors.muted,
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 8),
                      P5Button(
                        label: _busy ? '处理中...' : '更换自定义头像',
                        compact: true,
                        icon: Icons.photo_library_outlined,
                        onPressed: _busy ? null : _pickAndUploadAvatar,
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _nickCtrl,
              maxLength: 24,
              decoration: const InputDecoration(
                labelText: '显示昵称',
                counterStyle: TextStyle(color: P5Colors.muted),
              ),
            ),
            if (_statusMsg != null) ...[
              const SizedBox(height: 6),
              Text(
                _statusMsg!,
                style: TextStyle(
                  color: _statusIsError ? P5Colors.red : P5Colors.ok,
                  fontSize: 13,
                ),
              ),
            ],
            const SizedBox(height: 12),
            P5Button(
              label: '保存昵称',
              onPressed: _busy ? null : _saveNickname,
            ),
          ],
        ),
      ),
    );
  }
}

class SettingsSheet extends StatefulWidget {
  final String serverUrl;
  final bool connected;
  final String cacheSizeLabel;
  final bool hasClearedWatermark;
  final bool bgAlertEnabled;
  final String bgAlertMode;
  final ChatApiClient api;
  final Future<void> Function() onClearHistoryAndCache;
  final Future<void> Function() onRestoreServerHistory;
  final Future<void> Function(bool enabled) onBgAlertEnabledChanged;
  final Future<void> Function(String mode) onBgAlertModeChanged;
  final Future<void> Function() onLogout;

  const SettingsSheet({
    super.key,
    required this.serverUrl,
    required this.connected,
    required this.cacheSizeLabel,
    required this.hasClearedWatermark,
    required this.bgAlertEnabled,
    required this.bgAlertMode,
    required this.api,
    required this.onClearHistoryAndCache,
    required this.onRestoreServerHistory,
    required this.onBgAlertEnabledChanged,
    required this.onBgAlertModeChanged,
    required this.onLogout,
  });

  @override
  State<SettingsSheet> createState() => _SettingsSheetState();
}

class _SettingsSheetState extends State<SettingsSheet> {
  final _oldPwdCtrl = TextEditingController();
  final _newPwdCtrl = TextEditingController();

  late bool _bgEnabled;
  late String _bgMode;
  bool _togglingBg = false;
  bool _changingPwd = false;
  String? _bgFeedback;
  String? _pwdFeedback;
  bool _pwdIsError = false;

  @override
  void initState() {
    super.initState();
    _bgEnabled = widget.bgAlertEnabled;
    _bgMode = widget.bgAlertMode;
  }

  @override
  void dispose() {
    _oldPwdCtrl.dispose();
    _newPwdCtrl.dispose();
    super.dispose();
  }

  Future<void> _toggleBgAlert(bool enabled) async {
    if (_togglingBg) return;
    setState(() {
      _togglingBg = true;
      _bgEnabled = enabled;
      _bgFeedback = null;
    });
    try {
      await widget.onBgAlertEnabledChanged(enabled);
      if (mounted) {
        setState(() {
          _bgFeedback = enabled ? '已开启后台震动保活提醒' : '已关闭后台震动保活提醒';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _bgEnabled = !enabled;
          _bgFeedback = '设置失败：$e';
        });
      }
    } finally {
      if (mounted) setState(() => _togglingBg = false);
    }
  }

  Future<void> _selectBgMode(String mode) async {
    if (_bgMode == mode) return;
    setState(() {
      _bgMode = mode;
      _bgFeedback = null;
    });
    await widget.onBgAlertModeChanged(mode);
    if (mounted) {
      setState(() {
        _bgFeedback = mode == 'mention' ? '已切换为：仅 @我 时震动提醒' : '已切换为：全部新消息震动提醒';
      });
    }
  }

  Future<void> _testVibration() async {
    await NotificationService.instance.testPureVibration();
    if (!mounted) return;
    setState(() => _bgFeedback = '已触发 2 段震动测试');
  }

  Future<void> _openBatteryGuide() async {
    final bg = BackgroundAlertController.instance;
    var ignoring = await bg.isIgnoringBatteryOptimizations();
    if (!ignoring) {
      await bg.requestIgnoreBatteryOptimization();
      ignoring = await bg.isIgnoringBatteryOptimizations();
    }
    if (!mounted) return;

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: P5Colors.panel,
        shape: const RoundedRectangleBorder(
          side: BorderSide(color: P5Colors.white, width: 2),
        ),
        title: const Text('电池优化 / 后台保活引导', style: P5TextStyles.artHeading),
        content: Text(
          '当前电池白名单状态：${ignoring ? "已放行（推荐）" : "未放行 / 需手动设置"}\n\n'
          'OriginOS / vivo / MIUI 后台震动保活建议：\n'
          '1. 应用信息 → 耗电管理 → 选择「允许后台高耗电 / 无限制」。\n'
          '2. 多任务卡片下拉/长按将「Phantom Chat」加锁，防止被一键清理。\n'
          '3. 通知管理 → 开启横幅与震动（本应用已禁用提示音，保持震动）。\n'
          '4. 如需开机或被杀后自动恢复，建议允许应用「自启动」。',
          style: const TextStyle(color: P5Colors.white, fontSize: 13, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('I KNOW', style: TextStyle(color: P5Colors.red)),
          ),
        ],
      ),
    );
  }

  Future<void> _submitChangePassword() async {
    if (!widget.connected || _changingPwd) return;
    final oldPwd = _oldPwdCtrl.text;
    final newPwd = _newPwdCtrl.text;

    if (oldPwd.isEmpty || newPwd.isEmpty) {
      setState(() {
        _pwdFeedback = '请完整填写旧密码与新密码';
        _pwdIsError = true;
      });
      return;
    }
    if (newPwd.length < 4) {
      setState(() {
        _pwdFeedback = '新密码长度至少为 4 位';
        _pwdIsError = true;
      });
      return;
    }

    setState(() {
      _changingPwd = true;
      _pwdFeedback = null;
      _pwdIsError = false;
    });

    try {
      await widget.api.changePassword(
        oldPassword: oldPwd,
        newPassword: newPwd,
      );
      if (!mounted) return;
      _oldPwdCtrl.clear();
      _newPwdCtrl.clear();
      setState(() {
        _pwdFeedback = '密码修改成功';
        _pwdIsError = false;
      });
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _pwdFeedback = e.message;
          _pwdIsError = true;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _pwdFeedback = '修改密码失败：$e';
          _pwdIsError = true;
        });
      }
    } finally {
      if (mounted) setState(() => _changingPwd = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: _SheetContainer(
        title: 'SYSTEM // 缓存与设置',
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.78,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  color: P5Colors.black,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color:
                                  widget.connected ? P5Colors.ok : P5Colors.warn,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              widget.connected
                                  ? '状态：已连接'
                                  : '状态：离线（仍可清缓存/退出）',
                              style: TextStyle(
                                color: widget.connected
                                    ? P5Colors.ok
                                    : P5Colors.warn,
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '服务器：${widget.serverUrl}',
                        style: const TextStyle(
                          color: P5Colors.muted,
                          fontSize: 12,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '本机缓存估算：${widget.cacheSizeLabel}',
                        style: const TextStyle(
                          color: P5Colors.white,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                P5Button(
                  label: '清除本机历史聊天记录',
                  primary: false,
                  icon: Icons.cleaning_services_outlined,
                  onPressed: () async {
                    final confirm = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        backgroundColor: P5Colors.panel,
                        shape: const RoundedRectangleBorder(
                          side: BorderSide(color: P5Colors.white, width: 2),
                        ),
                        title: const Text(
                          '确认清除本机记录？',
                          style: P5TextStyles.artHeading,
                        ),
                        content: const Text(
                          '将清空本机聊天界面与图片缓存（不会删除服务器上其他人的记录）。',
                          style: TextStyle(color: P5Colors.muted),
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(ctx, false),
                            child: const Text(
                              '取消',
                              style: TextStyle(color: P5Colors.muted),
                            ),
                          ),
                          TextButton(
                            onPressed: () => Navigator.pop(ctx, true),
                            child: const Text(
                              '确认清除',
                              style: TextStyle(color: P5Colors.red),
                            ),
                          ),
                        ],
                      ),
                    );
                    if (confirm == true) {
                      if (context.mounted) Navigator.pop(context);
                      await widget.onClearHistoryAndCache();
                    }
                  },
                ),
                if (widget.hasClearedWatermark) ...[
                  const SizedBox(height: 10),
                  P5Button(
                    label: '恢复查看服务器历史记录',
                    primary: false,
                    icon: Icons.history,
                    onPressed: () async {
                      Navigator.pop(context);
                      await widget.onRestoreServerHistory();
                    },
                  ),
                ],
                const SizedBox(height: 16),
                const Divider(color: Color(0xFF333333)),
                const SizedBox(height: 10),
                const Text(
                  '后台震动提醒',
                  style: P5TextStyles.artNickname,
                ),
                const SizedBox(height: 8),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  color: P5Colors.black,
                  child: Row(
                    children: [
                      const Expanded(
                        child: Text(
                          '开启后台震动保活提醒',
                          style: TextStyle(
                            color: P5Colors.white,
                            fontSize: 14,
                          ),
                        ),
                      ),
                      Switch(
                        value: _bgEnabled,
                        activeColor: P5Colors.red,
                        onChanged: _togglingBg ? null : _toggleBgAlert,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: _ModeChoiceButton(
                        label: '全部新消息',
                        selected: _bgMode == 'all',
                        onTap: () => _selectBgMode('all'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _ModeChoiceButton(
                        label: '仅 @我 时提醒',
                        selected: _bgMode == 'mention',
                        onTap: () => _selectBgMode('mention'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: P5Button(
                        label: '测试震动',
                        primary: false,
                        compact: true,
                        icon: Icons.vibration,
                        onPressed: _testVibration,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: P5Button(
                        label: '电池优化 / 后台保活引导',
                        primary: false,
                        compact: true,
                        icon: Icons.battery_charging_full,
                        onPressed: _openBatteryGuide,
                      ),
                    ),
                  ],
                ),
                if (_bgFeedback != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    _bgFeedback!,
                    style: const TextStyle(color: P5Colors.ok, fontSize: 12),
                  ),
                ],
                const SizedBox(height: 16),
                const Divider(color: Color(0xFF333333)),
                const SizedBox(height: 10),
                const Text(
                  '修改密码',
                  style: P5TextStyles.artNickname,
                ),
                const SizedBox(height: 8),
                if (!widget.connected)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 8),
                    child: Text(
                      '当前离线，重连服务器后可修改密码',
                      style: TextStyle(color: P5Colors.warn, fontSize: 12),
                    ),
                  ),
                TextField(
                  controller: _oldPwdCtrl,
                  obscureText: true,
                  enabled: widget.connected && !_changingPwd,
                  decoration: const InputDecoration(
                    labelText: '旧密码',
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _newPwdCtrl,
                  obscureText: true,
                  enabled: widget.connected && !_changingPwd,
                  decoration: const InputDecoration(
                    labelText: '新密码（至少 4 位）',
                    isDense: true,
                  ),
                ),
                if (_pwdFeedback != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    _pwdFeedback!,
                    style: TextStyle(
                      color: _pwdIsError ? P5Colors.red : P5Colors.ok,
                      fontSize: 12,
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                P5Button(
                  label: _changingPwd ? '提交中...' : '修改密码',
                  primary: false,
                  compact: true,
                  icon: Icons.lock_reset,
                  onPressed:
                      widget.connected && !_changingPwd ? _submitChangePassword : null,
                ),
                const SizedBox(height: 16),
                const Divider(color: Color(0xFF333333)),
                const SizedBox(height: 10),
                P5Button(
                  label: '退出登录 LOGOUT',
                  icon: Icons.logout,
                  onPressed: () async {
                    Navigator.pop(context);
                    await widget.onLogout();
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ModeChoiceButton extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _ModeChoiceButton({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? P5Colors.red : P5Colors.black,
          border: Border.all(
            color: selected ? P5Colors.white : const Color(0xFF4A4A4A),
            width: 1.8,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontFamily: P5Fonts.artCn,
            color: selected ? P5Colors.white : P5Colors.muted,
            fontSize: 14,
          ),
        ),
      ),
    );
  }
}

class _SheetContainer extends StatelessWidget {
  final String title;
  final Widget child;

  const _SheetContainer({required this.title, required this.child});

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 20),
        decoration: const BoxDecoration(
          color: P5Colors.panel,
          border: Border(
            top: BorderSide(color: P5Colors.red, width: 3),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(title, style: P5TextStyles.artHeading),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close, color: P5Colors.white),
                ),
              ],
            ),
            const Divider(color: P5Colors.red, thickness: 1.5),
            const SizedBox(height: 10),
            child,
          ],
        ),
      ),
    );
  }
}
