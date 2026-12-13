// lib/core/services/notification_trigger_service.dart
// Single source of truth for device notifications for the signed-in user.
//
// TWO delivery paths, deduped against each other so nothing is shown twice:
//  1. Supabase Realtime INSERT on `notifications` → instant while the app is
//     active and the socket is live.
//  2. A periodic POLL (every 20s) that fetches any notifications created since
//     the last check → the safety net for when the app is minimized to the tray
//     and Windows throttles/drops the realtime socket (events would otherwise
//     queue for minutes). The poll guarantees delivery within ~20s regardless.
//
// The server (DB triggers / app) decides recipients; this just shows a device
// notification for each new row. No schema/RLS change — the poll is a plain
// RLS-scoped read of the user's own notifications.

import 'dart:async';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/profile_model.dart';
import '../services/supabase_service.dart';
import 'local_notification_service.dart';

class NotificationTriggerService {
  NotificationTriggerService._();
  static final NotificationTriggerService instance =
      NotificationTriggerService._();

  RealtimeChannel? _channel;
  Timer? _pollTimer;
  ProfileModel? _profile;

  // Only fetch notifications created AFTER this point, so login never replays a
  // backlog as toasts. Advanced on every poll.
  DateTime? _lastCheck;

  static const Duration _pollInterval = Duration(seconds: 20);

  // Dedup so Realtime + poll (or reconnects) never show the same row twice.
  final Set<String> _processedIds = <String>{};

  // HR / Financial / System types go to the HR channel; everything else to Tasks.
  static const _hrTypes = {
    'attendance_alert',
    'attendance_checkin',
    'attendance_checkout',
    'attendance_approved',
    'attendance_overridden',
    'penalty_applied',
    'penalty_created',
    'penalty_updated',
    'penalty_rejected',
    'expense_created',
    'expense_approved',
    'expense_rejected',
    'role_changed',
    'team_changed',
    'announcement_created',
    'client_updated',
  };

  /// Call after the user signs in (profile is available).
  void start(ProfileModel profile) {
    if (_profile?.id == profile.id && _channel != null) return;
    _stop();
    _profile = profile;
    _lastCheck = DateTime.now().toUtc();
    LocalNotificationService.logDiag(
      'notif START for user ${profile.id} (realtime + ${_pollInterval.inSeconds}s poll)',
    );

    // Path 1 — Realtime (instant while active).
    _channel =
        SupabaseService.client
            .channel('public:notifications:recipient_id=eq.${profile.id}')
            .onPostgresChanges(
              event: PostgresChangeEvent.insert,
              schema: 'public',
              table: 'notifications',
              filter: PostgresChangeFilter(
                type: PostgresChangeFilterType.eq,
                column: 'recipient_id',
                value: profile.id,
              ),
              callback: (payload) => _handleRow(payload.newRecord, 'realtime'),
            )
          ..subscribe((status, error) {
            LocalNotificationService.logDiag(
              'realtime SUBSCRIBE status=$status error=$error',
            );
          });

    // Path 2 — Poll fallback (catches what the throttled socket missed).
    _pollTimer = Timer.periodic(_pollInterval, (_) => _poll());
  }

  /// Call when the user signs out.
  void stop() => _stop();

  Future<void> _poll() async {
    final p = _profile;
    final since = _lastCheck;
    if (p == null || since == null) return;
    final nowUtc = DateTime.now().toUtc();
    try {
      final rows = await SupabaseService.client
          .from('notifications')
          .select(
            'id, type, title, body, reference_type, reference_id, recipient_id, created_at',
          )
          .eq('recipient_id', p.id)
          .gt('created_at', since.toIso8601String())
          .order('created_at');
      for (final row in (rows as List)) {
        _handleRow(row as Map<String, dynamic>, 'poll');
      }
      _lastCheck = nowUtc;
    } catch (e) {
      LocalNotificationService.logDiag('poll error: $e');
    }
  }

  // Shared handler for both paths. Dedup by notification id, then show once.
  void _handleRow(Map<String, dynamic> row, String source) {
    final p = _profile;
    if (p == null) return;
    final recipientId = row['recipient_id'] as String?;
    if (recipientId != null && recipientId != p.id) return;

    final notifId = row['id'] as String?;
    if (notifId != null) {
      if (_processedIds.contains(notifId)) return;
      _processedIds.add(notifId);
      if (_processedIds.length > 500) {
        _processedIds.remove(_processedIds.first);
      }
    }

    final type = row['type'] as String? ?? 'system';
    final refType = row['reference_type'] as String?;
    final refId = row['reference_id'] as String?;
    final title = row['title'] as String? ?? 'CashBack Notification';
    final body = row['body'] as String? ?? '';
    final intId = notifId != null
        ? (notifId.hashCode.abs() % 100000)
        : (DateTime.now().millisecondsSinceEpoch % 100000);

    LocalNotificationService.logDiag(
      '$source notif id=$notifId type=$type title="$title"',
    );
    LocalNotificationService.show(
      id: intId,
      title: title,
      body: body,
      type: _hrTypes.contains(type)
          ? LocalNotificationService.typeHr
          : LocalNotificationService.typeTask,
      payload: (refType != null && refId != null)
          ? '$refType:$refId'
          : 'notifications',
      dedupeKey: notifId,
    );
  }

  void _stop() {
    _pollTimer?.cancel();
    _pollTimer = null;
    if (_channel != null) {
      SupabaseService.client.removeChannel(_channel!);
      _channel = null;
    }
    _processedIds.clear();
    _profile = null;
    _lastCheck = null;
  }
}
