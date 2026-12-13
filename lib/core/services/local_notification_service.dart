// lib/core/services/local_notification_service.dart
// Thin wrapper around flutter_local_notifications & web notifications.
// Call LocalNotificationService.init() once in main(), then use
// LocalNotificationService.show() anywhere in the app.

import 'dart:async';
import 'dart:io' show Platform, File, FileMode;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:go_router/go_router.dart';
import 'notification_route.dart';
import 'web_notification/web_notification.dart';

class NotificationAlertPayload {
  final String title;
  final String body;
  final String? payload;
  const NotificationAlertPayload({
    required this.title,
    required this.body,
    this.payload,
  });
}

class LocalNotificationService {
  LocalNotificationService._();

  static final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();

  static bool _initialized = false;

  /// Router reference for navigating when a push notification is tapped.
  static GoRouter? _router;
  static void setRouter(GoRouter router) => _router = router;

  /// Stream of in-app notification alerts for active UI banner overlays.
  static final _alertController =
      StreamController<NotificationAlertPayload>.broadcast();
  static Stream<NotificationAlertPayload> get onNotificationAlert =>
      _alertController.stream;

  // ── Notification channel IDs ──────────────────────────────────────────────

  static const _channelTaskId = 'cbtodo_tasks';
  static const _channelTaskName = 'Tasks';

  static const _channelHrId = 'cbtodo_hr';
  static const _channelHrName = 'HR & Attendance';

  // ── Windows toast identity ──────────────────────────────────────────────────
  // AppUserModelID + activation GUID let Windows show real toast notifications
  // (like WhatsApp Desktop) while the app is running. The plugin registers these
  // at init, so no manual Start Menu shortcut is normally needed on Win10/11.
  static const _winAppName = 'TaskOra';
  static const _winAumId = 'CashBack.TaskOra';
  static const _winGuid = '11072654-15fe-43c5-a7b5-37de3a985e51';

  // ── Init ──────────────────────────────────────────────────────────────────

  /// Call once in main() before runApp().
  static Future<void> init() async {
    if (_initialized) return;
    if (kIsWeb) {
      requestWebNotificationPermission();
      _initialized = true;
      return;
    }

    const androidSettings = AndroidInitializationSettings(
      '@mipmap/ic_launcher',
    );
    const iosSettings = DarwinInitializationSettings(
      requestAlertPermission: true,
      requestBadgePermission: true,
      requestSoundPermission: true,
    );

    // Windows desktop toast support. The toast logo uses the bundled CashBack
    // icon sitting next to the exe (data/flutter_assets/...), when present.
    String? winIcon;
    if (Platform.isWindows) {
      final p =
          '${File(Platform.resolvedExecutable).parent.path}\\data\\flutter_assets\\assets\\app_icon_cashback.png';
      if (File(p).existsSync()) winIcon = p;
    }
    final windowsSettings = WindowsInitializationSettings(
      appName: _winAppName,
      appUserModelId: _winAumId,
      guid: _winGuid,
      iconPath: winIcon,
    );

    await _plugin.initialize(
      settings: InitializationSettings(
        android: androidSettings,
        iOS: iosSettings,
        windows: windowsSettings,
      ),
      onDidReceiveNotificationResponse: _onNotificationTap,
    );

    // Create notification channels (Android 8+) and request permission (Android 13+).
    if (!kIsWeb && Platform.isAndroid) {
      final androidPlugin = _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      if (androidPlugin != null) {
        await androidPlugin.createNotificationChannel(
          const AndroidNotificationChannel(
            _channelTaskId,
            _channelTaskName,
            description: 'Task assignments, status changes and handoffs',
            importance: Importance.high,
          ),
        );
        await androidPlugin.createNotificationChannel(
          const AndroidNotificationChannel(
            _channelHrId,
            _channelHrName,
            description: 'Attendance check-in/out and penalty alerts',
            importance: Importance.high,
          ),
        );
        // Request POST_NOTIFICATIONS permission (Android 13+).
        await androidPlugin.requestNotificationsPermission();
      }
    }

    _initialized = true;
    logDiag(
      'LocalNotificationService init OK: initialized=true '
      'platform=${Platform.isWindows ? "windows" : "other"} '
      'winIcon=${winIcon ?? "null"}',
    );
  }

  // ── Tap handler ──────────────────────────────────────────────────────────

  static void _onNotificationTap(NotificationResponse response) {
    if (_router == null) return;
    final payload = response.payload;
    // Payload is "<reference_type>:<reference_id>" (set in [show] from the push
    // data); anything else (null, empty, 'notifications') opens the list.
    if (payload == null || payload.isEmpty || payload == 'notifications') {
      _router!.go('/notifications');
      return;
    }
    final idx = payload.indexOf(':');
    if (idx <= 0) {
      _router!.go('/notifications');
      return;
    }
    navigateToReference(
      referenceType: payload.substring(0, idx),
      referenceId: payload.substring(idx + 1),
    );
  }

  /// Navigate to the page a notification references. [referenceType] /
  /// [referenceId] come from the notifications row and the FCM data payload;
  /// [type] is the fallback notification type. Opens the notifications list when
  /// there is no specific in-app target. Shared by the local-notification tap
  /// handler and the FCM background / terminated-launch handlers.
  static void navigateToReference({
    String? referenceType,
    String? referenceId,
    String? type,
  }) {
    final router = _router;
    if (router == null) return;
    final route = notificationRouteFor(
      referenceType: referenceType,
      type: type,
      referenceId: referenceId,
    );
    router.go(route ?? '/notifications');
  }

  // ── Public API ────────────────────────────────────────────────────────────

  static const String typeTask = 'task';
  static const String typeHr = 'hr';

  // Cross-path de-duplication: the same `notifications` row can arrive via BOTH
  // the Supabase Realtime listener (foreground) and FCM onMessage. Suppress a
  // repeat of the same row id within a short window so it's shown only once.
  static final Map<String, int> _recentKeys = {};
  static const int _dedupeWindowMs = 15000;

  /// TEMP diagnostic: append a line to `<exeDir>\taskora_notif.log` (works in
  /// release). Remove after the Windows-toast delivery is confirmed.
  static void logDiag(String msg) {
    if (kIsWeb) return;
    try {
      final dir = File(Platform.resolvedExecutable).parent.path;
      File('$dir\\taskora_notif.log').writeAsStringSync(
        '${DateTime.now().toIso8601String()}  $msg\n',
        mode: FileMode.append,
        flush: true,
      );
    } catch (_) {}
  }

  static bool _isDuplicate(String? key) {
    if (key == null || key.isEmpty) return false;
    final now = DateTime.now().millisecondsSinceEpoch;
    _recentKeys.removeWhere((_, ts) => now - ts > _dedupeWindowMs);
    if (_recentKeys.containsKey(key)) return true;
    _recentKeys[key] = now;
    return false;
  }

  /// Show a local notification immediately & emit in-app banner alert.
  /// Pass [dedupeKey] (the notifications row id) so the same event delivered
  /// via both Realtime and FCM is only shown once.
  static Future<void> show({
    required String title,
    required String body,
    String type = typeTask,
    int? id,
    String? payload,
    String? dedupeKey,
  }) async {
    // Drop a duplicate of the same notification row (Realtime + FCM overlap).
    if (_isDuplicate(dedupeKey)) {
      logDiag('show("$title") SKIPPED as duplicate (dedupeKey=$dedupeKey)');
      return;
    }
    logDiag('show("$title") init=$_initialized web=$kIsWeb');

    final alert = NotificationAlertPayload(
      title: title,
      body: body,
      payload: payload,
    );

    if (kIsWeb) {
      // Web OS notifications can be blocked, so keep the in-app banner too.
      _alertController.add(alert);
      showWebNotification(title: title, body: body);
      return;
    }
    if (!_initialized) {
      // No native notification channel available → banner is the only alert.
      logDiag(
        'show("$title") NOT initialized → in-app banner only, no OS toast',
      );
      _alertController.add(alert);
      return;
    }
    // Native (Android / iOS / Windows): the OS toast is the SINGLE alert. We do
    // NOT also broadcast the in-app banner, so one event isn't shown twice.

    final channelId = type == typeHr ? _channelHrId : _channelTaskId;
    final channelName = type == typeHr ? _channelHrName : _channelTaskName;

    final androidDetails = AndroidNotificationDetails(
      channelId,
      channelName,
      importance: Importance.high,
      priority: Priority.high,
      styleInformation: BigTextStyleInformation(body),
    );

    final notifDetails = NotificationDetails(
      android: androidDetails,
      iOS: const DarwinNotificationDetails(
        presentAlert: true,
        presentBadge: true,
        presentSound: true,
      ),
      windows: const WindowsNotificationDetails(),
    );

    try {
      await _plugin.show(
        id: id ?? (DateTime.now().millisecondsSinceEpoch % 100000),
        title: title,
        body: body,
        notificationDetails: notifDetails,
        payload: payload,
      );
      logDiag('OS toast SENT ok: "$title"');
    } catch (e) {
      logDiag('OS toast ERROR for "$title": $e');
    }
  }
}
