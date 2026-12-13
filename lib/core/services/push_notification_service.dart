// lib/core/services/push_notification_service.dart
// Handles Firebase Cloud Messaging (FCM) initialization across Web, Android, and iOS,
// background message handlers, FCM token registration with Supabase profiles table,
// and notification triggers.

import 'dart:async';
import 'package:flutter/foundation.dart'
    show kIsWeb, debugPrint, defaultTargetPlatform;
import 'package:flutter/widgets.dart' show WidgetsBinding;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import '../../firebase_options.dart';
import '../models/profile_model.dart';
import '../repositories/profile_repository.dart';
import 'local_notification_service.dart';

@pragma('vm:entry-point')
Future<void> _firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  // Ensure Firebase is initialized when handling background/terminated messages
  try {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
  } catch (_) {}
}

class PushNotificationService {
  PushNotificationService._();
  static final PushNotificationService instance = PushNotificationService._();

  static bool _initialized = false;
  String? _currentUserId;
  // This device's current FCM token (to unregister only this device on logout).
  String? _currentToken;
  StreamSubscription<String>? _refreshSub;

  static String get _platform => kIsWeb ? 'web' : defaultTargetPlatform.name;

  /// Store [token] for [userId]: one row per device (user_push_tokens) so
  /// every device gets pushes, plus the legacy single-slot profiles.fcm_token
  /// that older app versions / the previous Edge Function read.
  Future<void> _saveToken(String userId, String token) async {
    _currentToken = token;
    await ProfileRepository.registerPushToken(token, _platform);
    await ProfileRepository.updateFcmToken(userId, token);
  }

  /// Web Push (VAPID) public key from Firebase → Cloud Messaging → Web config.
  /// Required by FCM to mint a token on WEB only. Safe to embed in the web
  /// client (it is the public half of the key pair). Ignored on Android/iOS.
  static const String _webVapidKey =
      'BOS4B6zTSh0N5BizqhxMrGSJNchKs5HOMKScPojddHG_O20wxeSxga3Nfx60UUZcDszsrKJUuLjtd1OaOUwqFao';

  /// Call once during app startup.
  static Future<void> init() async {
    if (_initialized) return;

    try {
      await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform,
      );

      final isSupported = kIsWeb
          ? await FirebaseMessaging.instance.isSupported()
          : true;
      if (!isSupported) {
        debugPrint(
          '[FCM] Web Push is not supported in this browser environment.',
        );
        return;
      }

      if (!kIsWeb) {
        FirebaseMessaging.onBackgroundMessage(
          _firebaseMessagingBackgroundHandler,
        );
      }

      final messaging = FirebaseMessaging.instance;

      // Request permissions (alert, badge, sound)
      final settings = await messaging.requestPermission(
        alert: true,
        badge: true,
        sound: true,
        provisional: false,
      );

      debugPrint('[FCM] Permission status: ${settings.authorizationStatus}');

      if (!kIsWeb) {
        // Set foreground notification options for native platforms
        await messaging.setForegroundNotificationPresentationOptions(
          alert: true,
          badge: true,
          sound: true,
        );
      }

      // ── Foreground Message Listener ──────────────────────────────────────
      FirebaseMessaging.onMessage.listen((RemoteMessage message) {
        final notification = message.notification;
        final title =
            notification?.title ?? message.data['title'] ?? 'CashBack Alert';
        final body = notification?.body ?? message.data['body'] ?? '';
        final type = message.data['type'] ?? 'task';
        final refType = message.data['reference_type'];
        final refId = message.data['reference_id'];
        final rowId = message.data['id'] as String?;

        LocalNotificationService.show(
          title: title,
          body: body,
          type: type == 'hr'
              ? LocalNotificationService.typeHr
              : LocalNotificationService.typeTask,
          payload: (refType != null && refId != null)
              ? '$refType:$refId'
              : 'notifications',
          dedupeKey: rowId,
        );
      });

      // ── Notification Click (App opened from background) ─────────────────
      // Deep-link to the referenced page instead of re-showing the alert.
      FirebaseMessaging.onMessageOpenedApp.listen((RemoteMessage message) {
        LocalNotificationService.navigateToReference(
          referenceType: message.data['reference_type'] as String?,
          referenceId: message.data['reference_id'] as String?,
          type: message.data['type'] as String?,
        );
      });

      // ── Cold start: app launched from terminated by tapping a push ───────
      final initialMessage = await FirebaseMessaging.instance
          .getInitialMessage();
      if (initialMessage != null) {
        final data = initialMessage.data;
        // Defer until the first frame so the router/widget tree exists.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          LocalNotificationService.navigateToReference(
            referenceType: data['reference_type'] as String?,
            referenceId: data['reference_id'] as String?,
            type: data['type'] as String?,
          );
        });
      }

      _initialized = true;
    } catch (e) {
      debugPrint('[FCM] Initialization error or missing platform config: $e');
    }
  }

  /// Explicitly check or request notification permissions via FCM.
  Future<NotificationSettings?> requestNotificationPermission() async {
    try {
      if (!_initialized) await init();
      final isSupported = kIsWeb
          ? await FirebaseMessaging.instance.isSupported()
          : true;
      if (!isSupported) return null;

      final settings = await FirebaseMessaging.instance.requestPermission(
        alert: true,
        badge: true,
        sound: true,
        provisional: false,
      );

      if (_currentUserId != null &&
          (settings.authorizationStatus == AuthorizationStatus.authorized ||
              settings.authorizationStatus ==
                  AuthorizationStatus.provisional)) {
        final token = await FirebaseMessaging.instance.getToken(
          vapidKey: kIsWeb ? _webVapidKey : null,
        );
        if (token != null) {
          await _saveToken(_currentUserId!, token);
        }
      }

      return settings;
    } catch (e) {
      debugPrint('[FCM] Error requesting notification permission: $e');
      return null;
    }
  }

  /// Call after user signs in to register & sync their FCM Token to Supabase.
  void start(ProfileModel profile) async {
    _currentUserId = profile.id;

    try {
      if (!_initialized) await init();

      final isSupported = kIsWeb
          ? await FirebaseMessaging.instance.isSupported()
          : true;
      if (!isSupported) return;

      final messaging = FirebaseMessaging.instance;

      // Fetch and update token (web requires the VAPID key; native ignores it)
      final token = await messaging.getToken(
        vapidKey: kIsWeb ? _webVapidKey : null,
      );
      if (token != null) {
        await _saveToken(profile.id, token);
      }

      // Listen for token refreshes (once — start() can run on every auth
      // change; stacking listeners re-saved the token many times).
      _refreshSub ??= messaging.onTokenRefresh.listen((newToken) async {
        final uid = _currentUserId;
        if (uid == null) return;
        final old = _currentToken;
        await _saveToken(uid, newToken);
        if (old != null && old != newToken) {
          await ProfileRepository.unregisterPushToken(old);
        }
      });
    } catch (e) {
      debugPrint('[FCM] Error syncing FCM token for user ${profile.id}: $e');
    }
  }

  /// Unregister THIS device's push token. Call ONLY on explicit user logout —
  /// never on app close, backgrounding, or biometric lock. The user's other
  /// devices (phone / other browsers) keep receiving pushes.
  Future<void> stop() async {
    final uid = _currentUserId;
    final token = _currentToken;
    if (uid != null && token != null) {
      await ProfileRepository.unregisterPushToken(token);
      await ProfileRepository.clearFcmTokenIfMatches(uid, token);
    }
    _currentUserId = null;
    _currentToken = null;
  }
}
