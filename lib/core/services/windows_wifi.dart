// lib/core/services/windows_wifi.dart
//
// Reads the connected WiFi name(s) on WINDOWS straight from the OS
// (`netsh wlan show interfaces`), for WiFi attendance.
//
// Why not only the plugins: connectivity_plus on Windows only reports adapters
// Windows marks "connected to the internet" — a VPN, a Hyper-V / WSL / Docker
// virtual switch, or a failed Windows internet check hides the WiFi, so the
// app never even looked at the name. network_info_plus stops at the first
// wireless adapter it can't read (e.g. a virtual Wi-Fi Direct adapter).
// netsh lists every adapter and is part of Windows.
//
// The process is started DETACHED (with stdio) so no console window flashes.

import 'dart:async';
import 'dart:io';

/// Result of one Windows WiFi lookup.
class WindowsWifiInfo {
  /// SSIDs of every connected WiFi adapter (empty = no WiFi connected).
  final List<String> ssids;

  /// Windows refused to reveal WiFi names because Location is off for apps
  /// (Windows 11 24H2+). Names are unknown — never treat as "left".
  final bool locationBlocked;

  const WindowsWifiInfo({required this.ssids, required this.locationBlocked});
}

class WindowsWifi {
  WindowsWifi._();

  /// Parses `netsh wlan show interfaces` output. Pure — unit-tested.
  /// Only the "SSID : name" line counts ("AP BSSID" / "BSSID" never match).
  static WindowsWifiInfo parse(String output) {
    final ssids = <String>[];
    final re = RegExp(r'^\s*SSID\s*:\s*(.*?)\s*$', multiLine: true);
    for (final m in re.allMatches(output)) {
      final name = m.group(1) ?? '';
      if (name.isNotEmpty && !ssids.contains(name)) ssids.add(name);
    }
    final lower = output.toLowerCase();
    final blocked =
        ssids.isEmpty &&
        (lower.contains('location permission') ||
            lower.contains('location services') ||
            lower.contains('ms-settings:privacy-location'));
    return WindowsWifiInfo(ssids: ssids, locationBlocked: blocked);
  }

  /// Runs netsh. Returns null when it can't be run (then the caller falls
  /// back to the plugins).
  static Future<WindowsWifiInfo?> read() async {
    try {
      if (!Platform.isWindows) return null; // throws on web → null
      final p = await Process.start('netsh', const [
        'wlan',
        'show',
        'interfaces',
      ], mode: ProcessStartMode.detachedWithStdio);
      final out = await p.stdout
          .transform(const SystemEncoding().decoder)
          .join()
          .timeout(const Duration(seconds: 8));
      unawaited(p.stderr.drain<void>().catchError((_) {}));
      return parse(out);
    } catch (_) {
      return null;
    }
  }
}
