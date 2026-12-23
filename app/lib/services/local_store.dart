import 'dart:convert';
import 'dart:io';

import 'package:flutter/painting.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/chat_models.dart';

class StoredSession {
  final String serverUrl;
  final String token;
  final ChatUser? user;
  final int clearedBeforeId;
  final bool clearAllPending;

  const StoredSession({
    required this.serverUrl,
    required this.token,
    required this.user,
    required this.clearedBeforeId,
    this.clearAllPending = false,
  });

  bool get isLoggedIn => serverUrl.isNotEmpty && token.isNotEmpty;
}

class LocalStore {
  static const _kServerUrl = 'phantom_server_url';
  static const _kToken = 'phantom_auth_token';
  static const _kUserJson = 'phantom_user_json';
  static const _kClearedBeforeId = 'phantom_cleared_before_id';
  static const _kClearAllPending = 'phantom_clear_all_pending';
  static const _kLastKnownMaxId = 'phantom_last_known_max_id';
  static const _kCachedMessages = 'phantom_cached_messages';
  static const _kBgAlertEnabled = 'phantom_bg_alert_enabled';
  static const _kBgAlertMode = 'phantom_bg_alert_mode';
  static const _maxCachedMessages = 100;

  Future<StoredSession> loadSession() async {
    final prefs = await SharedPreferences.getInstance();
    final serverUrl = prefs.getString(_kServerUrl) ?? '';
    final token = prefs.getString(_kToken) ?? '';
    final userRaw = prefs.getString(_kUserJson);
    ChatUser? user;
    if (userRaw != null && userRaw.isNotEmpty) {
      try {
        user = ChatUser.fromJson(jsonDecode(userRaw) as Map<String, dynamic>);
      } catch (_) {}
    }
    final clearedBeforeId = prefs.getInt(_kClearedBeforeId) ?? 0;
    final clearAllPending = prefs.getBool(_kClearAllPending) ?? false;
    return StoredSession(
      serverUrl: serverUrl,
      token: token,
      user: user,
      clearedBeforeId: clearedBeforeId,
      clearAllPending: clearAllPending,
    );
  }

  Future<void> saveSession({
    required String serverUrl,
    required String token,
    required ChatUser user,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kServerUrl, normalizeServerUrl(serverUrl));
    await prefs.setString(_kToken, token);
    await prefs.setString(_kUserJson, jsonEncode(user.toJson()));
  }

  Future<void> saveServerUrl(String serverUrl) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kServerUrl, normalizeServerUrl(serverUrl));
  }

  Future<void> saveUser(ChatUser user) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kUserJson, jsonEncode(user.toJson()));
  }

  Future<void> clearAuthOnly() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kToken);
    await prefs.remove(_kUserJson);
    await prefs.remove(_kCachedMessages);
  }

  Future<int> getClearedBeforeId() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(_kClearedBeforeId) ?? 0;
  }

  Future<void> setClearedBeforeId(int id) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kClearedBeforeId, id);
  }

  Future<bool> isClearAllPending() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_kClearAllPending) ?? false;
  }

  Future<void> setClearAllPending(bool pending) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kClearAllPending, pending);
  }

  Future<int> getLastKnownMaxId() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(_kLastKnownMaxId) ?? 0;
  }

  Future<void> updateLastKnownMaxId(int id) async {
    if (id <= 0) return;
    final prefs = await SharedPreferences.getInstance();
    final current = prefs.getInt(_kLastKnownMaxId) ?? 0;
    if (id > current) {
      await prefs.setInt(_kLastKnownMaxId, id);
    }
  }

  Future<bool> getBgAlertEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_kBgAlertEnabled) ?? false;
  }

  Future<void> setBgAlertEnabled(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kBgAlertEnabled, enabled);
  }

  Future<String> getBgAlertMode() async {
    final prefs = await SharedPreferences.getInstance();
    final mode = prefs.getString(_kBgAlertMode);
    if (mode == 'mention' || mode == 'all') return mode!;
    return 'all';
  }

  Future<void> setBgAlertMode(String mode) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kBgAlertMode, mode == 'mention' ? 'mention' : 'all');
  }

  Future<List<ChatMessage>> loadCachedMessages() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kCachedMessages);
    if (raw == null || raw.isEmpty) return [];
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list
          .map((e) => ChatMessage.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> saveCachedMessages(List<ChatMessage> messages) async {
    final prefs = await SharedPreferences.getInstance();
    final slice = messages.length > _maxCachedMessages
        ? messages.sublist(messages.length - _maxCachedMessages)
        : messages;
    final encoded = jsonEncode(slice.map((m) => m.toJson()).toList());
    await prefs.setString(_kCachedMessages, encoded);
    if (messages.isNotEmpty) {
      await updateLastKnownMaxId(messages.last.id);
    }
  }

  /// Clears local cached messages, sets the local hide watermark, and empties image & temp caches.
  /// Works 100% locally offline!
  Future<void> clearLocalHistoryAndCache(int latestMessageId) async {
    final prefs = await SharedPreferences.getInstance();
    if (latestMessageId > 0) {
      await prefs.setInt(_kClearedBeforeId, latestMessageId);
      await prefs.setBool(_kClearAllPending, false);
      final currentMax = prefs.getInt(_kLastKnownMaxId) ?? 0;
      if (latestMessageId > currentMax) {
        await prefs.setInt(_kLastKnownMaxId, latestMessageId);
      }
    } else {
      await prefs.setBool(_kClearAllPending, true);
    }
    await prefs.remove(_kCachedMessages);
    await _wipeImageAndTempCaches();
  }

  /// Wipes cached messages, temp files, image cache, and resets clear watermark
  /// directly from AuthScreen when server is unreachable (keeps server URL intact).
  Future<void> clearAllLocalCacheFromAuth() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kCachedMessages);
    await prefs.setInt(_kClearedBeforeId, 0);
    await prefs.setBool(_kClearAllPending, false);
    await prefs.setInt(_kLastKnownMaxId, 0);
    await _wipeImageAndTempCaches();
  }

  Future<void> _wipeImageAndTempCaches() async {
    try {
      await DefaultCacheManager().emptyCache();
    } catch (_) {}

    try {
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    } catch (_) {}

    try {
      final dir = await getTemporaryDirectory();
      if (dir.existsSync()) {
        await for (final entity in dir.list(followLinks: false)) {
          try {
            await entity.delete(recursive: true);
          } catch (_) {
            // Skip locked or in-use files safely.
          }
        }
      }
    } catch (_) {}
  }

  /// Resets the local hide watermark so the client can browse server history again.
  Future<void> restoreServerHistory() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kClearedBeforeId, 0);
    await prefs.setBool(_kClearAllPending, false);
  }

  /// Estimates total bytes in the app's temporary/cache directory for display in Settings.
  Future<int> estimateCacheBytes() async {
    try {
      final dir = await getTemporaryDirectory();
      if (!dir.existsSync()) return 0;
      var total = 0;
      await for (final entity in dir.list(recursive: true, followLinks: false)) {
        if (entity is File) {
          try {
            total += await entity.length();
          } catch (_) {}
        }
      }
      return total;
    } catch (_) {
      return 0;
    }
  }
}
