// lib/main.dart
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:provider/provider.dart';
import 'core/services/supabase_service.dart';
import 'core/services/realtime_service.dart';
import 'core/services/local_notification_service.dart';
import 'core/services/notification_trigger_service.dart';
import 'core/services/apk_update_service.dart';
import 'core/auth/auth_notifier.dart';
import 'core/providers/locale_controller.dart';
import 'core/providers/team_filter_notifier.dart';
import 'core/providers/team_privileges_notifier.dart';
import 'core/providers/workspace_scope_notifier.dart';
import 'core/providers/theme_controller.dart';
import 'core/services/push_notification_service.dart';
import 'core/services/wifi_attendance_service.dart';
import 'core/services/windows_tray_service.dart';
import 'package:go_router/go_router.dart';
import 'core/router/app_router.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'core/theme/app_theme.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Windows: close button hides to the tray (keeps realtime + toasts alive).
  // No-op on every other platform.
  await WindowsTrayService.initWindow();

  // Parallelize core startup requirements (Supabase & locale formatting)
  await Future.wait([
    initializeDateFormatting('ar', null),
    SupabaseService.initialize(),
  ]);

  RealtimeService.instance.init(); // live auto-refresh across the app

  final auth = AuthNotifier();
  final teamPrivs = TeamPrivilegesNotifier(auth);
  final workspaceScope = WorkspaceScopeNotifier(auth);

  // Create the router exactly once — must live outside the widget tree
  // to avoid duplicate-navigator-key assertions on rebuilds.
  final router = makeRouter(auth, workspaceScope);
  LocalNotificationService.setRouter(router);

  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: auth),
        // Mirrors the workspace scope (single source of truth for department).
        ChangeNotifierProvider(create: (_) => TeamFilterNotifier(workspaceScope)),
        ChangeNotifierProvider.value(value: teamPrivs),
        ChangeNotifierProvider.value(value: workspaceScope),
        ChangeNotifierProvider(create: (_) => ThemeController()),
        ChangeNotifierProvider(create: (_) => LocaleController()),
      ],
      child: CbToDoApp(router: router),
    ),
  );

  // Secondary non-blocking background initialization after initial frame render
  Future.wait([
    LocalNotificationService.init(),
    PushNotificationService.init(),
  ]);

  // Windows tray icon + menu + launch-at-login (no-op elsewhere).
  WindowsTrayService.setupTrayAndStartup();
}

class CbToDoApp extends StatefulWidget {
  const CbToDoApp({super.key, required this.router});
  final GoRouter router;
  @override
  State<CbToDoApp> createState() => _CbToDoAppState();
}

class _CbToDoAppState extends State<CbToDoApp> with WidgetsBindingObserver {
  AuthNotifier? _auth;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final newAuth = Provider.of<AuthNotifier>(context, listen: false);
    if (_auth != newAuth) {
      _auth?.removeListener(_onAuthChanged);
      _auth = newAuth;
      _auth?.addListener(_onAuthChanged);
      _onAuthChanged();
    }
  }

  @override
  void dispose() {
    _auth?.removeListener(_onAuthChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _onAuthChanged() {
    final auth = _auth;
    if (auth == null) return;

    final profile = auth.profile;
    // Silent WiFi attendance — staff only (employees + managers), never web.
    // init() is a no-op for everyone else and when the admin has it switched off.
    if (auth.isLoggedIn && profile != null) {
      WifiAttendanceService.instance.init(profile);
    } else {
      WifiAttendanceService.instance.dispose();
    }

    // Start / stop realtime notification triggers & FCM push based on login state & check updates.
    if (auth.isLoggedIn && profile != null) {
      NotificationTriggerService.instance.start(profile);
      PushNotificationService.instance.start(profile);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !kIsWeb) ApkUpdateService.checkForUpdates(context);
      });
    } else {
      // Only stop the realtime notification listener on non-authenticated
      // states (loading, biometric lock, logged out). Do NOT clear the FCM
      // token here — transient states must keep it registered. The token is
      // cleared solely on explicit logout (AuthNotifier.signOut).
      NotificationTriggerService.instance.stop();
    }
  }

  // Re-check for app updates whenever the app comes back to the foreground.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      final profile = context.read<AuthNotifier>().profile;
      if (profile != null) {
        // Re-check company WiFi on every return to the foreground (also picks
        // up the admin switching WiFi attendance on since the last launch).
        WifiAttendanceService.instance
            .init(profile)
            .then((_) => WifiAttendanceService.instance.checkNow());
        if (!kIsWeb) ApkUpdateService.checkForUpdates(context);
      }
      // Refresh privileges so admin/manager edits take effect on next foreground.
      context.read<TeamPrivilegesNotifier>().reload();
    }
  }

  @override
  Widget build(BuildContext context) {
    // Rebuild whenever the theme mode changes so the palette swap takes effect.
    final isDark = context.select<ThemeController, bool>((t) => t.isDark);
    final locale = context.select<LocaleController, Locale>((l) => l.locale);

    return MaterialApp.router(
      title: 'CashBack',
      debugShowCheckedModeBanner: false,
      locale: locale,
      // Build ONLY the active palette. AppTheme.build mutates the global
      // AppColors statics, so building both here would leave the statics in
      // whichever ran last (dark) — breaking pages that read AppColors.* directly.
      theme: AppTheme.build(isDark),
      routerConfig: widget.router,
      scrollBehavior: const AppScrollBehavior(),
      supportedLocales: const [Locale('en'), Locale('ar')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
    );
  }
}
