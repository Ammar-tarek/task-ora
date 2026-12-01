// lib/core/repositories/attendance_repository.dart
// WiFi attendance (re-enabled 2026-12): SILENT auto check-in/out for staff on
// the company WiFi, and admin-only, department-scoped reads.
//
//  • Writes come only from WifiAttendanceService (the employee's own device).
//    No notifications are sent — employees see nothing of attendance.
//  • Reads are for the admin attendance page. RLS is the boundary: after
//    PROPOSED_attendance_admin_only.sql only global admins can read other
//    people's rows (managers lose access; employees keep only their own rows,
//    which the check-in logic needs).
//  • total_hours is computed by the DB trigger calc_attendance_hours
//    (check_out − check_in) — never trusted from the client.

import '../services/supabase_service.dart';
import '../utils/app_time.dart';

class AttendanceRecord {
  final String id;
  final String employeeId;
  final String date; // attendance_date, YYYY-MM-DD (Egypt calendar day)
  final String? checkInTime; // UTC ISO
  final String? checkOutTime; // UTC ISO
  final double? totalHours;

  const AttendanceRecord({
    required this.id,
    required this.employeeId,
    required this.date,
    this.checkInTime,
    this.checkOutTime,
    this.totalHours,
  });

  factory AttendanceRecord.fromMap(Map<String, dynamic> m) => AttendanceRecord(
    id: m['id'] as String,
    employeeId: m['employee_id'] as String,
    date: m['attendance_date'] as String? ?? '',
    checkInTime: m['check_in_time'] as String?,
    checkOutTime: m['check_out_time'] as String?,
    totalHours: (m['total_hours'] as num?)?.toDouble(),
  );

  bool get isCheckedIn => checkInTime != null;

  /// Checked in and not checked out yet → currently on the company WiFi.
  bool get isOpen => checkInTime != null && checkOutTime == null;

  DateTime? get checkIn =>
      checkInTime == null ? null : AppTime.cairo(DateTime.parse(checkInTime!));
  DateTime? get checkOut => checkOutTime == null
      ? null
      : AppTime.cairo(DateTime.parse(checkOutTime!));

  /// Hours for display: the stored total, or — while still in — the live
  /// time since check-in (relative to [now]).
  double hoursAt(DateTime nowUtc) {
    if (totalHours != null && !isOpen) return totalHours!;
    final inT = checkInTime == null ? null : DateTime.tryParse(checkInTime!);
    if (inT == null) return totalHours ?? 0;
    final h = nowUtc.difference(inT).inMinutes / 60.0;
    return h < 0 ? 0 : h;
  }
}

/// A staff member the admin page lists (one row per person, even with no
/// attendance → shows as "not in").
class AttendanceStaff {
  final String id;
  final String name;
  final String? teamId;
  const AttendanceStaff({required this.id, required this.name, this.teamId});
}

/// One employee's month.
class AttendanceMonthRow {
  final AttendanceStaff staff;
  final int daysPresent;
  final double totalHours;
  const AttendanceMonthRow({
    required this.staff,
    required this.daysPresent,
    required this.totalHours,
  });

  double get avgHours => daysPresent == 0 ? 0 : totalHours / daysPresent;
}

/// Pure summary logic (unit-tested; no DB).
class AttendanceStats {
  AttendanceStats._();

  /// Per-employee month rows for [staff], from [records] of that month.
  /// Every staff member gets a row (0 days if they never checked in), sorted by
  /// days present (desc) then name.
  static List<AttendanceMonthRow> month(
    List<AttendanceStaff> staff,
    List<AttendanceRecord> records, {
    DateTime? nowUtc,
  }) {
    final now = nowUtc ?? DateTime.now().toUtc();
    final byEmp = <String, List<AttendanceRecord>>{};
    for (final r in records) {
      byEmp.putIfAbsent(r.employeeId, () => []).add(r);
    }
    final rows =
        staff.map((s) {
          final recs = byEmp[s.id] ?? const <AttendanceRecord>[];
          final present = recs.where((r) => r.isCheckedIn).toList();
          final hours = present.fold<double>(
            0,
            (sum, r) => sum + r.hoursAt(now),
          );
          return AttendanceMonthRow(
            staff: s,
            daysPresent: present.map((r) => r.date).toSet().length,
            totalHours: hours,
          );
        }).toList()..sort((a, b) {
          final c = b.daysPresent.compareTo(a.daysPresent);
          return c != 0
              ? c
              : a.staff.name.toLowerCase().compareTo(
                  b.staff.name.toLowerCase(),
                );
        });
    return rows;
  }
}

class AttendanceRepository {
  AttendanceRepository._();

  static final _client = SupabaseService.client;

  // attendance has THREE FKs to profiles (employee_id, approved_by,
  // overridden_by), so any embed must name the employee FK explicitly.
  static const _cols =
      'id, employee_id, attendance_date, check_in_time, check_out_time, total_hours';

  static String _todayCairo() =>
      AppTime.now().toIso8601String().substring(0, 10);

  // ── Writes (employee's own device, via WifiAttendanceService) ─────────────

  /// Latest OPEN session (check-in set, no check-out), by session state — not
  /// by date — so a session that started yesterday can still be closed.
  static Future<Map<String, dynamic>?> _openSession(String employeeId) =>
      _client
          .from('attendance')
          .select('id, attendance_date, check_in_time, is_approved')
          .eq('employee_id', employeeId)
          .not('check_in_time', 'is', null)
          .isFilter('check_out_time', null)
          .order('check_in_time', ascending: false)
          .limit(1)
          .maybeSingle();

  /// Silent auto check-in. The FIRST check-in of the day is kept; coming back
  /// on WiFi later the same day re-opens the session (clears check-out) so the
  /// next departure records the real end of the day. Never throws.
  static Future<void> autoCheckIn(String employeeId) async {
    try {
      final today = _todayCairo();
      final now = DateTime.now().toUtc().toIso8601String();

      // Still inside a session that began on an earlier day → nothing to do.
      final open = await _openSession(employeeId);
      if (open != null && open['attendance_date'] != today) return;

      final existing = await _client
          .from('attendance')
          .select('check_in_time, is_approved')
          .eq('employee_id', employeeId)
          .eq('attendance_date', today)
          .maybeSingle();

      if (existing != null) {
        if (existing['is_approved'] == true) return; // locked by an admin
        if (existing['check_in_time'] != null) {
          await _client
              .from('attendance')
              .update({'check_out_time': null})
              .eq('employee_id', employeeId)
              .eq('attendance_date', today);
          return;
        }
      }

      await _client.from('attendance').upsert({
        'employee_id': employeeId,
        'attendance_date': today,
        'check_in_time': now,
        'check_out_time': null,
        'total_hours': null,
      }, onConflict: 'employee_id, attendance_date');
    } catch (_) {
      // Silent by design: attendance must never interrupt the employee.
    }
  }

  /// Silent auto check-out: closes the open session. Hours are computed by the
  /// DB trigger. Never throws.
  static Future<void> autoCheckOut(String employeeId) async {
    try {
      final nowDt = DateTime.now().toUtc();
      final row = await _openSession(employeeId);
      if (row == null || row['is_approved'] == true) return;
      final inTime = DateTime.tryParse(row['check_in_time'] as String? ?? '');
      // DB constraint: check-out must be strictly after check-in.
      if (inTime != null && !nowDt.isAfter(inTime)) return;
      await _client
          .from('attendance')
          .update({'check_out_time': nowDt.toIso8601String()})
          .eq('id', row['id'] as String);
    } catch (_) {}
  }

  // ── Admin reads ────────────────────────────────────────────────────────────

  /// Staff (employees + managers, active, non-client) of [teamId], or of every
  /// department when [teamId] is null. Admin accounts are not tracked.
  static Future<List<AttendanceStaff>> fetchStaff({String? teamId}) async {
    try {
      var q = _client
          .from('profiles')
          .select('id, full_name, team_id')
          .inFilter('role', ['employee', 'manager'])
          .eq('status', 'active');
      if (teamId != null) q = q.eq('team_id', teamId);
      final data = await q.order('full_name');
      return (data as List)
          .map(
            (m) => AttendanceStaff(
              id: m['id'] as String,
              name: m['full_name'] as String? ?? 'Unknown',
              teamId: m['team_id'] as String?,
            ),
          )
          .toList();
    } catch (_) {
      return [];
    }
  }

  /// Records between [from] and [to] (inclusive, YYYY-MM-DD) for [employeeIds].
  static Future<List<AttendanceRecord>> fetchRange({
    required String from,
    required String to,
    required List<String> employeeIds,
  }) async {
    if (employeeIds.isEmpty) return [];
    try {
      final data = await _client
          .from('attendance')
          .select(_cols)
          .inFilter('employee_id', employeeIds)
          .gte('attendance_date', from)
          .lte('attendance_date', to)
          .order('attendance_date');
      return (data as List)
          .map((m) => AttendanceRecord.fromMap(m as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return [];
    }
  }
}
