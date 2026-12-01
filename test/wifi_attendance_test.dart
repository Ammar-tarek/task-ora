// WiFi attendance: SSID matching rules + the admin month summary.

import 'package:flutter_test/flutter_test.dart';
import 'package:task_ora/core/repositories/attendance_repository.dart';
import 'package:task_ora/core/services/wifi_attendance_service.dart';

void main() {
  group('WifiAttendanceService.matchesCompany', () {
    test('matches any configured network, ignoring quotes and spaces', () {
      expect(
        WifiAttendanceService.matchesCompany('"Cashback"', [
          'MOMO',
          'Cashback',
        ]),
        isTrue,
      );
      expect(
        WifiAttendanceService.matchesCompany(' MOMO ', ['MOMO', 'Cashback']),
        isTrue,
      );
    });

    test('other networks do not count', () {
      expect(
        WifiAttendanceService.matchesCompany('HomeWiFi', ['MOMO', 'Cashback']),
        isFalse,
      );
    });

    test('unknown SSID (no location permission) never counts', () {
      expect(WifiAttendanceService.matchesCompany(null, ['MOMO']), isFalse);
      expect(
        WifiAttendanceService.matchesCompany('<unknown ssid>', ['MOMO']),
        isFalse,
      );
      expect(WifiAttendanceService.matchesCompany('', ['MOMO']), isFalse);
    });

    test('no configured network → nobody is checked in (never "any WiFi")', () {
      expect(WifiAttendanceService.matchesCompany('Cashback', []), isFalse);
    });
  });

  group('AttendanceStats.month', () {
    const a = AttendanceStaff(id: 'a', name: 'Aya');
    const b = AttendanceStaff(id: 'b', name: 'Bassem');
    const c = AttendanceStaff(id: 'c', name: 'Carol');

    AttendanceRecord rec(
      String emp,
      String day, {
      double? hours,
      bool open = false,
    }) => AttendanceRecord(
      id: '$emp-$day',
      employeeId: emp,
      date: day,
      checkInTime: '${day}T07:00:00Z',
      checkOutTime: open ? null : '${day}T15:00:00Z',
      totalHours: open ? null : hours,
    );

    test('counts days + hours per employee; absentees get a zero row', () {
      final rows = AttendanceStats.month(
        [a, b, c],
        [
          rec('a', '2026-12-01', hours: 8),
          rec('a', '2026-12-02', hours: 6.5),
          rec('b', '2026-12-01', hours: 9),
        ],
      );
      expect(rows.map((r) => r.staff.id).toList(), ['a', 'b', 'c']);
      expect(rows[0].daysPresent, 2);
      expect(rows[0].totalHours, 14.5);
      expect(rows[0].avgHours, 7.25);
      expect(rows[1].daysPresent, 1);
      expect(rows[2].daysPresent, 0);
      expect(rows[2].avgHours, 0);
    });

    test('an open session counts live hours up to now', () {
      final rows = AttendanceStats.month(
        [a],
        [rec('a', '2026-12-01', open: true)],
        nowUtc: DateTime.utc(2026, 12, 1, 10, 30),
      );
      expect(rows.single.daysPresent, 1);
      expect(rows.single.totalHours, 3.5);
    });
  });
}
