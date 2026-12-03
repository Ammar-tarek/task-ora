// lib/core/services/realtime_service.dart
// Live auto-refresh: subscribes to Supabase realtime (postgres_changes) on the
// app's core tables. Screens register a callback per table and reload when a
// row changes — no manual refresh needed.

import 'dart:async';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'supabase_service.dart';

class RealtimeService {
  RealtimeService._();
  static final RealtimeService instance = RealtimeService._();

  static const _tables = [
    'tasks',
    'task_assignees',
    // Work rounds (Montage calendar bars / WORK TIME). Delivers events only
    // once the table is in the supabase_realtime publication; same-device
    // edits are signalled via [notifyLocal] regardless.
    'task_work_sessions',
    'attendance',
    'expenses',
    'penalties',
    'crm_entries',
    'profiles',
    'events',
    'client_profiles',
    'app_settings',
    'team_privileges',
    'user_privileges',
  ];

  RealtimeChannel? _channel;
  final Map<String, List<void Function()>> _listeners = {};
  final Map<String, Timer> _debounce = {};

  /// Call once after Supabase.initialize (main.dart).
  void init() {
    if (_channel != null) return;
    // Authenticated socket → realtime respects RLS, so each role only receives
    // change events for rows it can see. Callbacks just trigger RLS-scoped refetches.
    var ch = SupabaseService.client.channel('app-live');
    for (final t in _tables) {
      ch = ch.onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: t,
        callback: (_) => _fire(t),
      );
    }
    _channel = ch..subscribe();
  }

  void _fire(String table) {
    // Debounce bursts (e.g. multi-row updates) into one refresh.
    _debounce[table]?.cancel();
    _debounce[table] = Timer(const Duration(milliseconds: 400), () {
      final cbs = List.of(_listeners[table] ?? const <void Function()>[]);
      for (final cb in cbs) {
        try {
          cb();
        } catch (_) {}
      }
    });
  }

  /// Signal a change THIS device just made to [table] (e.g. an admin editing a
  /// work round), so open screens refresh immediately even when the table is
  /// not in the realtime publication. Same debounce as server events.
  void notifyLocal(String table) => _fire(table);

  /// Subscribe [onChange] to changes on any of [tables].
  void listen(List<String> tables, void Function() onChange) {
    for (final t in tables) {
      _listeners.putIfAbsent(t, () => []).add(onChange);
    }
  }

  /// Remove a previously registered [onChange] callback.
  void unlisten(void Function() onChange) {
    for (final l in _listeners.values) {
      l.remove(onChange);
    }
  }
}
