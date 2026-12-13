// lib/core/services/windows_tray_service.dart
//
// Windows-only system-tray behaviour (Option A): close → hide to tray (app
// keeps running so the Supabase realtime listener + toasts stay alive), a tray
// menu with Open / Exit, and launch-at-login. No-op on Android / iOS / web /
// macOS / Linux — every entry point is guarded by [_isWin], so other platforms
// are untouched.

import 'dart:io' show File, Platform;
import 'package:flutter/foundation.dart'
    show kIsWeb, defaultTargetPlatform, TargetPlatform, debugPrint;
import 'package:launch_at_startup/launch_at_startup.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

class WindowsTrayService with WindowListener, TrayListener {
  WindowsTrayService._();
  static final WindowsTrayService instance = WindowsTrayService._();

  static bool get _isWin =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  /// Call BEFORE runApp(). Initializes window_manager and makes the window's
  /// close button HIDE to the tray instead of quitting.
  static Future<void> initWindow() async {
    if (!_isWin) return;
    await windowManager.ensureInitialized();
    await windowManager.setPreventClose(true);
    windowManager.addListener(instance);
  }

  /// Call AFTER runApp(). Adds the tray icon + menu and enables launch-at-login.
  static Future<void> setupTrayAndStartup() async {
    if (!_isWin) return;
    trayManager.addListener(instance);
    try {
      final icon = _trayIconPath();
      if (icon != null) await trayManager.setIcon(icon);
      await trayManager.setToolTip('TaskOra');
      await trayManager.setContextMenu(
        Menu(
          items: [
            MenuItem(key: 'show', label: 'Open TaskOra'),
            MenuItem.separator(),
            MenuItem(key: 'exit', label: 'Exit'),
          ],
        ),
      );
    } catch (e) {
      debugPrint('[tray] setup failed: $e');
    }
    try {
      final info = await PackageInfo.fromPlatform();
      launchAtStartup.setup(
        appName: info.appName.isEmpty ? 'TaskOra' : info.appName,
        appPath: Platform.resolvedExecutable,
      );
      await launchAtStartup.enable();
    } catch (e) {
      debugPrint('[tray] launch-at-startup failed: $e');
    }
  }

  // The CashBack logo .ico bundled next to the exe (data/flutter_assets/...).
  static String? _trayIconPath() {
    try {
      final dir = File(Platform.resolvedExecutable).parent.path;
      final p = '$dir\\data\\flutter_assets\\assets\\tray_icon.ico';
      return File(p).existsSync() ? p : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _showWindow() async {
    await windowManager.show();
    await windowManager.focus();
  }

  // ── WindowListener ─────────────────────────────────────────────────────────
  @override
  void onWindowClose() async {
    // Close button → hide to tray (do not exit). The process keeps running, so
    // NotificationTriggerService's realtime listener + Windows toasts stay live.
    if (await windowManager.isPreventClose()) {
      await windowManager.hide();
    }
  }

  // ── TrayListener ───────────────────────────────────────────────────────────
  @override
  void onTrayIconMouseDown() => _showWindow();

  @override
  void onTrayIconRightMouseDown() => trayManager.popUpContextMenu();

  @override
  void onTrayMenuItemClick(MenuItem menuItem) async {
    switch (menuItem.key) {
      case 'show':
        await _showWindow();
      case 'exit':
        // Real shutdown: allow the close and destroy the window → process exits.
        await windowManager.setPreventClose(false);
        await windowManager.destroy();
    }
  }
}
