import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:vibration/vibration.dart';

/// Handles pure-vibration (zero-ringtone) Android notifications and hardware
/// vibrator fallbacks for OriginOS/MIUI compatibility.
class NotificationService {
  NotificationService._();
  static final NotificationService instance = NotificationService._();

  static const String strongChannelId = 'phantom_chat_strong_v1';

  static final Int64List vibrationPattern =
      Int64List.fromList([0, 180, 120, 180]);
  static const List<int> hardwareVibrationPattern = [0, 180, 120, 180];
  static const List<int> hardwareVibrationIntensities = [0, 220, 0, 220];

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  bool _initialized = false;
  int _nextId = 4000;

  bool get _isAndroid => !kIsWeb && Platform.isAndroid;

  static AndroidNotificationDetails buildMessageNotificationDetails({
    required int notifId,
    required String ticker,
  }) {
    return AndroidNotificationDetails(
      strongChannelId,
      'Phantom Chat 震动消息提醒',
      channelDescription: '新消息与 @提醒，横幅弹窗与2段震动',
      importance: Importance.max,
      priority: Priority.max,
      playSound: false,
      enableVibration: true,
      vibrationPattern: vibrationPattern,
      category: AndroidNotificationCategory.message,
      visibility: NotificationVisibility.private,
      fullScreenIntent: false,
      autoCancel: true,
      onlyAlertOnce: false,
      groupKey: 'phantom_chat_msg_$notifId',
      ticker: ticker,
    );
  }

  Future<void> init() async {
    if (_initialized || !_isAndroid) return;
    try {
      const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
      const initSettings = InitializationSettings(android: androidInit);
      await _plugin.initialize(initSettings);

      final androidPlugin = _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();

      if (androidPlugin != null) {
        await androidPlugin.createNotificationChannel(
          AndroidNotificationChannel(
            strongChannelId,
            'Phantom Chat 震动消息提醒',
            description: '新消息与 @提醒，横幅弹窗与2段震动',
            importance: Importance.max,
            playSound: false,
            enableVibration: true,
            vibrationPattern: vibrationPattern,
          ),
        );
      }

      _initialized = true;
    } catch (_) {
      // Safe no-op in host-VM tests or unsupported environments.
    }
  }

  /// Displays a pure-vibration heads-up Android notification and invokes the
  /// hardware vibrator directly (for OriginOS/MIUI when playSound is false).
  Future<void> showMessageVibrationAlert({
    required String title,
    required String body,
  }) async {
    if (!_isAndroid) return;
    try {
      await init();
      final notifId = _nextId++;
      final androidDetails = buildMessageNotificationDetails(
        notifId: notifId,
        ticker: title,
      );
      await _plugin.show(
        notifId,
        title,
        body,
        NotificationDetails(android: androidDetails),
      );
      await Future<void>.delayed(const Duration(milliseconds: 60));
      await _triggerHardwareVibration();
    } catch (_) {
      // Safe no-op in unit tests / unsupported environments.
    }
  }

  /// Foreground light feedback: single 80ms crisp vibration (no notification).
  Future<void> triggerForegroundLightVibration() async {
    if (!_isAndroid) return;
    try {
      final hasVibrator = await Vibration.hasVibrator();
      if (hasVibrator == true) {
        await Vibration.vibrate(duration: 80);
      }
    } catch (_) {}
  }

  /// User-triggered test of the pure-vibration pattern from Settings.
  Future<void> testPureVibration() async {
    if (!_isAndroid) return;
    await _triggerHardwareVibration();
  }

  Future<void> _triggerHardwareVibration() async {
    try {
      final hasVibrator = await Vibration.hasVibrator();
      if (hasVibrator == true) {
        final hasCustom = await Vibration.hasCustomVibrationsSupport();
        if (hasCustom == true) {
          final hasAmp = await Vibration.hasAmplitudeControl();
          if (hasAmp == true) {
            await Vibration.vibrate(
              pattern: hardwareVibrationPattern,
              intensities: hardwareVibrationIntensities,
            );
          } else {
            await Vibration.vibrate(pattern: hardwareVibrationPattern);
          }
        } else {
          await Vibration.vibrate(duration: 280);
        }
      }
    } catch (_) {
      // Safe no-op on devices without vibrator or in host-VM tests.
    }
  }
}
