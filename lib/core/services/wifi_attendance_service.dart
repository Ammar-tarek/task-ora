// lib/core/services/wifi_attendance_service.dart
// SILENT WiFi attendance (re-enabled 2026-12). While the app is open (or comes
// back to the foreground) on a staff member's phone/PC, it checks them IN when
// the device is on any configured company WiFi and OUT when it leaves (after a
// grace period, so hopping between two company networks never checks out).
// Employees see nothing; only admins see attendance (admin attendance page).
//
// Changes vs the version removed on 2026-10-28:
//  • Asks for location permission (Android 10+/iOS only reveal the WiFi name
//    to apps holding it — without it the SSID is always null and check-in
//    never happened).
//  • Disabled on WEB: a browser cannot read the WiFi name; the old code then
//    treated ANY WiFi as company WiFi.
//  • Only staff (employees + managers) are tracked — admins/clients are not.
//  • No notifications on check-in/out (silent).
//
// Limitation (platform): there is no background service — detection runs
// while the app is open / resumed. An employee who never opens the app at the
// office is not recorded.

import 'dart:async';
import 'dart:convert';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:network_info_plus/network_info_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/profile_model.dart';
import '../repositories/app_settings_repository.dart';
import '../repositories/attendance_repository.dart';

// Local cache keys — mirror the central DB values so detection still works
// briefly offline. The DB (app_settings) is always the source of truth.
const _kCompanySsids = 'wifi_company_ssids'; // JSON-encoded List<String>
const _kWifiAttendance = 'wifi_attendance_enabled';
const _kSessionOpen =
    'wifi_session_open_for'; // employee id with an open session

/// Grace period before an auto check-out fires after leaving company WiFi.
/// Absorbs the hand-off blip between two company networks.
const _kDisconnectGrace = Duration(seconds: 25);

class WifiAttendanceService {
  WifiAttendanceService._();
  static final WifiAttendanceService instance = WifiAttendanceService._();

  final _network = NetworkInfo();
  String? _employeeId;
  bool _initialized = false;
  StreamSubscription<List<ConnectivityResult>>? _subscription;
  Timer? _pendingCheckout;

  // Serializes connectivity handlers so rapid callbacks can't race into
  // duplicate check-ins / check-outs.
  Future<void> _lock = Future.value();

  Future<void> _synchronized(Future<void> Function() action) {
    final completer = Completer<void>();
    _lock = _lock.then((_) async {
      try {
        await action();
        completer.complete();
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future.catchError((_) {});
  }

  /// Only staff are tracked, and never on the web.
  static bool shouldTrack(ProfileModel? p) =>
      !kIsWeb && p != null && (p.isEmployee || p.isManager);

  // ── Settings (central app_settings, cached locally) ─────────────────────────

  static Future<List<String>> getCompanySsids() async {
    try {
      final ssids = await AppSettingsRepository.getWifiSsids();
      final p = await SharedPreferences.getInstance();
      await p.setString(_kCompanySsids, jsonEncode(ssids));
      return ssids;
    } catch (_) {
      final p = await SharedPreferences.getInstance();
      final cached = p.getString(_kCompanySsids);
      if (cached != null) {
        try {
          final decoded = jsonDecode(cached);
          if (decoded is List) return decoded.map((e) => e.toString()).toList();
        } catch (_) {}
      }
      return <String>[];
    }
  }

  /// Admin only — persists the SSID list centrally for all devices.
  static Future<void> setCompanySsids(
    List<String> ssids, {
    String? updatedBy,
  }) async {
    await AppSettingsRepository.setWifiSsids(ssids, updatedBy: updatedBy);
  }

  static Future<bool> isEnabled() async {
    try {
      final enabled = await AppSettingsRepository.isWifiEnabled();
      final p = await SharedPreferences.getInstance();
      await p.setBool(_kWifiAttendance, enabled);
      return enabled;
    } catch (_) {
      final p = await SharedPreferences.getInstance();
      return p.getBool(_kWifiAttendance) ?? false;
    }
  }

  /// Admin only — toggles WiFi attendance centrally for all devices.
  static Future<void> setEnabled(bool enabled, {String? updatedBy}) =>
      AppSettingsRepository.setWifiEnabled(enabled, updatedBy: updatedBy);

  // ── Lifecycle ──────────────────────────────────────────────────────────────

  /// Start tracking for [profile] (no-op for non-staff / web / disabled).
  Future<void> init(ProfileModel profile) async {
    if (!shouldTrack(profile)) {
      dispose();
      return;
    }
    if (_initialized && _employeeId == profile.id) return;
    if (!await isEnabled()) return;
    _employeeId = profile.id;
    _initialized = true;

    await _ensureLocationPermission();

    await _subscription?.cancel();
    _subscription = Connectivity().onConnectivityChanged.listen(
      (_) => _synchronized(_evaluate),
    );
    await checkNow();
  }

  void dispose() {
    _subscription?.cancel();
    _subscription = null;
    _pendingCheckout?.cancel();
    _pendingCheckout = null;
    _initialized = false;
    _employeeId = null;
  }

  /// Called on app resume and on init.
  Future<void> checkNow() => _synchronized(_evaluate);

  // ── Core logic ─────────────────────────────────────────────────────────────

  Future<void> _ensureLocationPermission() async {
    // Android (10+) and iOS only expose the WiFi name to apps with location
    // permission. Desktop platforms don't need it.
    final mobile =
        defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS;
    if (!mobile) return;
    try {
      final status = await Permission.locationWhenInUse.status;
      if (!status.isGranted && !status.isPermanentlyDenied) {
        await Permission.locationWhenInUse.request();
      }
    } catch (_) {}
  }

  Future<void> _evaluate() async {
    final emp = _employeeId;
    if (emp == null) return;
    if (!await isEnabled()) {
      _pendingCheckout?.cancel();
      _pendingCheckout = null;
      return;
    }
    if (await _onCompanyNetwork()) {
      await _handleConnected(emp);
    } else {
      _handleDisconnected(emp);
    }
  }

  /// True when the device is on ANY configured company SSID. With no SSID
  /// configured nothing counts (never "any WiFi" — that would let anyone check
  /// in from home).
  Future<bool> _onCompanyNetwork() async {
    final results = await Connectivity().checkConnectivity();
    if (!results.contains(ConnectivityResult.wifi)) return false;
    final companySsids = await getCompanySsids();
    if (companySsids.isEmpty) return false;
    String? current;
    try {
      current = await _network.getWifiName();
    } catch (_) {}
    return matchesCompany(current, companySsids);
  }

  /// Pure: is [current] one of the [configured] SSIDs (normalized)?
  /// An empty [configured] list matches nothing.
  static bool matchesCompany(String? current, List<String> configured) {
    if (current == null || configured.isEmpty) return false;
    final norm = normalizeSsid(current);
    if (norm.isEmpty || norm == '<unknown ssid>') return false;
    for (final ssid in configured) {
      if (normalizeSsid(ssid) == norm) return true;
    }
    return false;
  }

  /// Strip the quotes some platforms add around the SSID, and trim.
  static String normalizeSsid(String s) => s.replaceAll('"', '').trim();

  Future<void> _handleConnected(String emp) async {
    _pendingCheckout?.cancel();
    _pendingCheckout = null;
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getString(_kSessionOpen) != emp) {
      await prefs.setString(_kSessionOpen, emp);
    }
    // Idempotent: keeps the first check-in of the day, re-opens if needed.
    await AttendanceRepository.autoCheckIn(emp);
  }

  void _handleDisconnected(String emp) {
    if (_pendingCheckout != null) return; // already waiting out the grace
    _pendingCheckout = Timer(_kDisconnectGrace, () {
      _synchronized(() => _finalizeCheckout(emp));
    });
  }

  Future<void> _finalizeCheckout(String emp) async {
    _pendingCheckout = null;
    if (_employeeId != emp) return;
    if (await _onCompanyNetwork()) return; // came back during the grace window
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getString(_kSessionOpen) != emp) return; // nothing opened here
    await prefs.remove(_kSessionOpen);
    await AttendanceRepository.autoCheckOut(emp);
  }
}
