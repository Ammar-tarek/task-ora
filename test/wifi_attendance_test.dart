// WiFi attendance: SSID matching rules + the admin month summary.

import 'package:flutter_test/flutter_test.dart';
import 'package:task_ora/core/repositories/attendance_repository.dart';
import 'package:task_ora/core/services/wifi_attendance_service.dart';
import 'package:task_ora/core/services/windows_wifi.dart';

void main() {
  group('Windows WiFi (netsh)', () {
    // Real `netsh wlan show interfaces` output (connected to Tawteen).
    const connected = '''
There is 1 interface on the system:

    Name                   : WiFi
    Description            : Intel(R) Dual Band Wireless-AC 3165
    State                  : connected
    SSID                   : Tawteen
    AP BSSID               : 10:71:b3:00:ff:d2
    Band                   : 5 GHz
    Profile                : Tawteen
''';
    // Two adapters: a disconnected virtual one first, then the real one.
    const twoAdapters = '''
There are 2 interfaces on the system:

    Name                   : Wi-Fi 2
    State                  : disconnected

    Name                   : WiFi
    State                  : connected
    SSID                   : Tawteen
    BSSID                  : 10:71:b3:00:ff:d2
''';
    const blocked = '''
Network shell commands need location permission to access WLAN information.
Turn on Location services on the Location page in Privacy & security settings.
ms-settings:privacy-location
''';
    const disconnected = '''
There is 1 interface on the system:

    Name                   : WiFi
    State                  : disconnected
''';

    test('reads the SSID; BSSID lines never count', () {
      expect(WindowsWifi.parse(connected).ssids, ['Tawteen']);
      expect(WindowsWifi.parse(twoAdapters).ssids, ['Tawteen']);
    });

    test('company WiFi on any adapter → yes (even if Windows says the '
        'network is "ethernet" / VPN)', () {
      for (final out in [connected, twoAdapters]) {
        expect(
          WifiAttendanceService.classifyWindows(WindowsWifi.parse(out), [
            'Tawteen',
          ]),
          OfficeWifi.yes,
        );
      }
    });

    test('Location off → unknown (never a false check-out)', () {
      final info = WindowsWifi.parse(blocked);
      expect(info.locationBlocked, isTrue);
      expect(
        WifiAttendanceService.classifyWindows(info, ['Tawteen']),
        OfficeWifi.unknown,
      );
    });

    test('WiFi off / other WiFi → no', () {
      expect(
        WifiAttendanceService.classifyWindows(WindowsWifi.parse(disconnected), [
          'Tawteen',
        ]),
        OfficeWifi.no,
      );
      expect(
        WifiAttendanceService.classifyWindows(
          const WindowsWifiInfo(ssids: ['Home'], locationBlocked: false),
          ['Tawteen'],
        ),
        OfficeWifi.no,
      );
    });
  });

  group('WifiAttendanceService.classifyOfficeWifi', () {
    OfficeWifi c(
      bool wifi,
      String? name, [
      List<String> cfg = const ['Tawteen'],
    ]) => WifiAttendanceService.classifyOfficeWifi(
      onWifi: wifi,
      current: name,
      configured: cfg,
    );

    test('company WiFi → yes', () {
      expect(c(true, '"Tawteen"'), OfficeWifi.yes);
    });
    test('no WiFi at all / another readable WiFi → no (check-out)', () {
      expect(c(false, null), OfficeWifi.no);
      expect(c(true, 'HomeWiFi'), OfficeWifi.no);
    });
    test(
      'name unreadable (background, GPS off) → unknown, never check-out',
      () {
        expect(c(true, null), OfficeWifi.unknown);
        expect(c(true, '<unknown ssid>'), OfficeWifi.unknown);
        expect(c(true, ''), OfficeWifi.unknown);
      },
    );
    test('nothing configured → never counts', () {
      expect(c(true, 'Tawteen', const []), OfficeWifi.no);
    });
  });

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
