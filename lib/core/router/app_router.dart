// lib/core/router/app_router.dart
// GoRouter with auth redirect guard — navigation is 100% automatic.
// No screen ever needs to call context.go('/login') on logout.

import 'package:go_router/go_router.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/auth/auth_notifier.dart';
import '../../core/providers/workspace_scope_notifier.dart';
import '../../core/theme/app_theme.dart';

import '../../features/splash/splash_screen.dart';
import '../../features/auth/login_screen.dart';
import '../../features/auth/forgot_password_screen.dart';
import '../../features/auth/signup_screen.dart';
import '../../features/auth/pending_approval_screen.dart';
import '../../features/dashboard/admin_dashboard_screen.dart';
import '../../features/tasks/task_board_screen.dart';
import '../../features/tasks/task_table_screen.dart';
import '../../features/tasks/task_detail_screen.dart';
import '../../features/calendar/calendar_screen.dart';
import '../../features/finance/department_revenue_sheet_screen.dart';
import '../../features/settings/settings_screen.dart';
import '../../features/super_admin/archived_tasks_screen.dart';
import '../../features/analytics/advanced_analytics_screen.dart';
import '../../features/users/user_management_screen.dart';
import '../../features/users/user_privileges_screen.dart';
import '../../features/roles/roles_editor_screen.dart';
import '../../features/notifications/notifications_screen.dart';
import '../../features/expenses/daily_expenses_screen.dart';
import '../../features/sales/sales_sheet_screen.dart';
import '../../features/team/team_screen.dart';
import '../../features/teams/team_management_screen.dart';
import '../../features/teams/team_members_screen.dart';
import '../../features/teams/team_privileges_screen.dart';
import '../../features/clients/clients_screen.dart';
import '../../features/clients/client_finance_screen.dart';
import '../../features/clients/client_detail_screen.dart';
import '../../core/models/client_model.dart';
import '../../features/users/create_user_screen.dart';
import '../../features/super_admin/super_admin_report_screen.dart';
import '../widgets/bottom_nav_shell.dart';
import '../widgets/department_gate_screen.dart';
import '../../features/workspaces/department_workspace_screen.dart';
import '../../features/attendance/attendance_admin_screen.dart';
import 'workspace_routing.dart';

/// Called from main.dart — receives the AuthNotifier so the router
/// can listen for changes via [refreshListenable].
GoRouter makeRouter(AuthNotifier auth, WorkspaceScopeNotifier scope) {
  return GoRouter(
    initialLocation: '/splash',

    // Re-evaluate [redirect] on auth changes AND on workspace-department
    // switches — the latter is what flips an admin in/out of the Production
    // Calendar-only workspace.
    refreshListenable: Listenable.merge([auth, scope]),

    redirect: (BuildContext context, GoRouterState state) {
      final loc = state.matchedLocation;
      final status = auth.status;

      // ① Session still loading or biometric lock active — stay on splash
      if (status == AuthStatus.loading ||
          status == AuthStatus.biometricRequired) {
        return loc == '/splash' ? null : '/splash';
      }

      // ② Not logged in — must see login screen
      if (status == AuthStatus.unauthenticated) {
        if (loc == '/login' || loc == '/forgot-password' || loc == '/signup') {
          return null;
        }
        return '/login';
      }

      // ③ Pending account — employee not yet assigned to a team.
      // They can only see the pending screen until an admin/manager adds
      // them to a team. Everything else redirects here.
      final pendingProfile = auth.profile;
      final isPending =
          pendingProfile?.isEmployee == true && pendingProfile?.teamId == null;
      if (isPending) {
        return loc == '/pending' ? null : '/pending';
      }
      // Non-pending users must never sit on the pending screen.
      if (loc == '/pending') {
        final role = auth.profile?.role ?? 'employee';
        return (role == 'admin' || role == 'manager') ? '/dashboard' : '/tasks';
      }

      // ③a Department-resolution gate (FAIL CLOSED). A manager/employee with a
      // team whose department is still loading or has FAILED must not reach the
      // normal workspace — hold on /resolving (spinner while loading, error +
      // Retry on failure). Runs BEFORE the production + role guards so a
      // Production user is never briefly exposed to the full app, and a lookup
      // failure never opens it. No loop: already-on-/resolving returns null.
      final deptPending = auth.departmentGatePending;
      final deptGate = WorkspaceRouting.departmentGateRedirect(
        loc,
        pending: deptPending,
      );
      if (deptGate != null) return deptGate;
      // Resolved / not-required users must never sit on /resolving. Guard on
      // !deptPending: while STILL pending, departmentGateRedirect returns null
      // for an already-on-/resolving user (stay put), so without this guard we
      // would bounce them to their entry route → which re-triggers the gate →
      // /resolving ⇄ /tasks redirect loop that flashes right after login.
      if (!deptPending && loc == '/resolving') {
        return WorkspaceRouting.entryRouteFor(auth.profile);
      }

      // ③b Production department = Calendar-only workspace. Blocks direct-route
      // access (not just hidden nav), BEFORE entry-routing and role guards.
      //   • Scoped user (manager/employee whose team = Production): confined to
      //     /calendar; no selector (allowWorkspaces false).
      //   • Admin / super admin while the Production workspace is in view:
      //     confined to /calendar too, BUT /workspaces stays reachable so they
      //     can switch back out. Outside Production the admin is unchanged.
      // Clients and all other departments are unaffected. Navigation only — DB
      // RLS is unchanged.
      final adminProd = WorkspaceRouting.isAdminProductionCalendarOnly(
        auth.profile,
        scope.effectiveDepartment,
      );
      final productionRedirect = WorkspaceRouting.productionRedirect(
        loc,
        calendarOnly: auth.isProductionOnly || adminProd,
        allowWorkspaces: adminProd,
      );
      if (productionRedirect != null) return productionRedirect;

      // ④ Logged in — redirect away from auth-only screens & root path '/'.
      // Entry point is role-based (see WorkspaceRouting): admins/super admins
      // land on the department workspace selector, everyone else on their
      // existing workspace landing.
      if (loc == '/' ||
          loc == '/splash' ||
          loc == '/login' ||
          loc == '/signup') {
        return WorkspaceRouting.entryRouteFor(auth.profile);
      }

      // ④b The department workspace entry screen is global-only (admin /
      // super admin). Managers, employees and clients are sent to their own
      // authorized landing instead.
      if (loc == '/workspaces') {
        final redirect = WorkspaceRouting.guardWorkspaces(auth.profile);
        if (redirect != null) return redirect;
      }

      // ⑤ Role-based access control
      final profile = auth.profile;

      // Clients: tasks + calendar + their own finance only
      if (profile?.isClient == true) {
        if (loc == '/users' ||
            loc.startsWith('/users/') ||
            loc == '/roles' ||
            loc == '/teams' ||
            loc.startsWith('/teams/') ||
            loc == '/clients' ||
            loc.startsWith('/clients/') ||
            loc == '/dashboard' ||
            loc == '/analytics' ||
            loc == '/expenses' ||
            loc == '/team' ||
            loc == '/department-clients') {
          return '/tasks';
        }
      }

      // Managers: no team creation/editing, no analytics.
      // They CAN access /users, /clients, /expenses, /roles (scoped to their
      // own team — privileges only), and their own team's members screen
      // (/teams/:id/members).
      if (profile?.isManager == true) {
        // Managers are completely blocked from internal Finance + Analytics.
        if (loc.startsWith('/finance')) return '/dashboard';
        final isMembersRoute = RegExp(r'^/teams/[^/]+/members$').hasMatch(loc);
        if (!isMembersRoute && (loc == '/teams' || loc.startsWith('/teams/'))) {
          return '/dashboard';
        }
      }

      // Employees: no finance, no user/role/team management.
      if (profile?.isEmployee == true) {
        if (loc.startsWith('/finance')) return '/tasks';
        if (loc == '/users' ||
            loc.startsWith('/users/') ||
            loc == '/roles' ||
            loc == '/teams' ||
            loc.startsWith('/teams/') ||
            loc == '/team' ||
            loc == '/department-clients' ||
            loc == '/analytics' ||
            loc == '/create-user') {
          return '/tasks';
        }
      }

      // Super Admin route guard
      if (loc.startsWith('/super-admin') && profile?.isSuperAdmin != true) {
        return '/dashboard';
      }

      // WiFi attendance is ADMIN-ONLY (admins / super admins). Managers,
      // employees and clients are bounced to their normal landing.
      if (loc.startsWith('/attendance') && profile?.isAdmin != true) {
        return profile?.isClient == true ? '/tasks' : '/dashboard';
      }

      // Clients cannot create users.
      if (profile?.isClient == true && loc == '/create-user') {
        return '/tasks';
      }

      // Sales Sheet is staff-only (never clients).
      if (profile?.isClient == true && loc.startsWith('/sales-sheet')) {
        return '/tasks';
      }

      return null; // no redirect needed
    },

    routes: [
      GoRoute(path: '/', builder: (_, _) => const SplashScreen()),
      // ── Auth ──────────────────────────────────────────────────────────────
      GoRoute(path: '/splash', builder: (_, _) => const SplashScreen()),
      GoRoute(path: '/login', builder: (_, _) => const LoginScreen()),
      GoRoute(path: '/signup', builder: (_, _) => const SignUpScreen()),
      GoRoute(
        path: '/pending',
        builder: (_, _) => const PendingApprovalScreen(),
      ),
      GoRoute(
        path: '/forgot-password',
        builder: (_, _) => const ForgotPasswordScreen(),
      ),

      // ── Shell (bottom nav) ───────────────────────────────────────────────
      StatefulShellRoute.indexedStack(
        builder: (context, state, shell) => BottomNavShell(shell: shell),
        branches: [
          // 0 — Dashboard
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/dashboard',
                builder: (_, _) => const AdminDashboardScreen(),
              ),
            ],
          ),
          // 1 — Tasks
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/tasks',
                builder: (_, state) {
                  final filter =
                      state.uri.queryParameters['filter'] ??
                      (state.extra is String ? state.extra as String : null);
                  return TaskBoardScreen(initialFilter: filter);
                },
                routes: [
                  GoRoute(
                    path: 'table',
                    builder: (_, _) => const TaskTableScreen(),
                  ),
                  GoRoute(
                    path: 'detail/:id',
                    builder: (_, state) => TaskDetailScreen(
                      taskId: state.pathParameters['id'] ?? '',
                    ),
                  ),
                ],
              ),
            ],
          ),
          // 2 — Calendar
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/calendar',
                builder: (_, _) => const CalendarScreen(),
                routes: [
                  GoRoute(
                    path: 'enhanced',
                    builder: (_, _) => const CalendarScreen(),
                  ),
                ],
              ),
            ],
          ),
          // 3 — Finance (role-aware: clients see their own finance portal;
          // admins get the Department Revenue sheet). The obsolete department
          // Finance dashboard/analytics subtree (/finance/analytics[/details])
          // was retired — reporting lives at '/analytics' and the company
          // ledger at '/expenses'.
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/finance',
                builder: (_, _) => const _FinanceRouter(),
              ),
            ],
          ),
          // 4 — Settings
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/settings',
                builder: (_, _) => const SettingsScreen(),
              ),
            ],
          ),
          // 5 — Sales Sheet (nav tab shown only in the Sales workspace, next to
          // Dashboard; see BottomNavShell. RLS restricts the data to Sales staff
          // + global admins, and writes to Sales managers + global admins.)
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/sales-sheet',
                builder: (_, _) => const SalesSheetScreen(),
              ),
            ],
          ),
        ],
      ),

      // ── Full-page routes (no bottom nav) ──────────────────────────────────
      GoRoute(
        path: '/workspaces',
        builder: (_, _) => const DepartmentWorkspaceScreen(),
      ),
      GoRoute(
        path: '/resolving',
        builder: (_, _) => const DepartmentGateScreen(),
      ),
      GoRoute(
        path: '/analytics',
        builder: (_, _) => const AdvancedAnalyticsScreen(),
      ),
      GoRoute(
        path: '/super-admin/report',
        builder: (_, _) => const SuperAdminReportScreen(),
      ),
      GoRoute(
        path: '/super-admin/archived-tasks',
        builder: (_, _) => const ArchivedTasksScreen(),
      ),
      // WiFi attendance — admin only (guarded in redirect above).
      GoRoute(
        path: '/attendance',
        builder: (_, _) => const AttendanceAdminScreen(),
      ),
      // ── Removed features ────────────────────────────────────────────────
      // Kept only as safe redirects so stale deep links / saved routes don't
      // crash (clients are then sent on to '/tasks' by the redirect).
      GoRoute(path: '/attendance/reminders', redirect: (_, _) => '/attendance'),
      GoRoute(path: '/penalties', redirect: (_, _) => '/dashboard'),
      GoRoute(path: '/users', builder: (_, _) => const UserManagementScreen()),
      GoRoute(
        path: '/users/:id/privileges',
        builder: (_, state) {
          final extra = state.extra as Map<String, dynamic>?;
          return UserPrivilegesScreen(
            userId: state.pathParameters['id'] ?? '',
            userName: extra?['userName'] as String? ?? 'User',
            role: extra?['role'] as String?,
          );
        },
      ),
      GoRoute(path: '/roles', builder: (_, _) => const RolesEditorScreen()),
      GoRoute(
        path: '/notifications',
        builder: (_, _) => const NotificationsScreen(),
      ),
      GoRoute(
        path: '/expenses',
        builder: (_, _) => const DailyExpensesScreen(),
      ),
      GoRoute(path: '/team', builder: (_, _) => const TeamScreen()),
      // Department-aware Clients module (the single Clients implementation).
      // ClientsScreen scopes its list + create to the active workspace
      // department (admins) or the viewer's own department (managers).
      GoRoute(
        path: '/department-clients',
        builder: (_, _) => const ClientsScreen(),
      ),
      GoRoute(path: '/teams', builder: (_, _) => const TeamManagementScreen()),
      GoRoute(
        path: '/teams/:id/members',
        builder: (_, state) => TeamMembersScreen(
          teamId: state.pathParameters['id'] ?? '',
          teamName: state.extra as String? ?? 'Team',
        ),
      ),
      GoRoute(
        path: '/teams/:id/privileges',
        builder: (_, state) => TeamPrivilegesScreen(
          teamId: state.pathParameters['id'] ?? '',
          teamName: state.extra as String? ?? 'Team',
        ),
      ),
      GoRoute(
        path: '/create-user',
        builder: (_, state) {
          final extra = state.extra as Map<String, dynamic>?;
          return CreateUserScreen(
            teamId: extra?['teamId'] as String?,
            teamName: extra?['teamName'] as String?,
          );
        },
      ),
      // Legacy Clients route retired → the Clients module now lives at
      // '/department-clients'. Kept as a safe redirect for saved links.
      GoRoute(path: '/clients', redirect: (_, _) => '/department-clients'),
      GoRoute(
        path: '/clients/:id/details',
        builder: (_, state) => ClientDetailScreen(
          clientId: state.pathParameters['id'] ?? '',
          initialClient: state.extra is ClientModel
              ? state.extra as ClientModel
              : null,
        ),
      ),
      GoRoute(
        path: '/clients/:id/finance',
        builder: (_, state) =>
            ClientFinanceScreen(clientId: state.pathParameters['id'] ?? ''),
      ),
    ],
  );
}

/// Shows the right finance screen based on role.
/// - Client  → their own client-specific finance portal.
/// - Admin / Super Admin → the internal Department Revenue sheet.
/// - Manager / Employee → never reach here (router redirects /finance away);
///   a defensive denial is rendered just in case.
class _FinanceRouter extends StatelessWidget {
  const _FinanceRouter();

  @override
  Widget build(BuildContext context) {
    final profile = context.watch<AuthNotifier>().profile;

    if (profile?.isClient == true) {
      return ClientFinanceScreen(clientId: profile!.id, asClient: true);
    }
    if (profile?.isAdmin == true) {
      return const DepartmentRevenueSheetScreen();
    }
    return const _PrivilegeDeniedScreen(
      icon: Icons.account_balance_outlined,
      message:
          'Finance is restricted to administrators.\n'
          'Contact your admin if you need access.',
    );
  }
}

/// Shown inside any screen when a manager's team privilege blocks access.
class _PrivilegeDeniedScreen extends StatelessWidget {
  const _PrivilegeDeniedScreen({required this.icon, required this.message});
  final IconData icon;
  final String message;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 56, color: AppColors.outlineVariant),
              const SizedBox(height: 16),
              Text(
                'Access Restricted',
                style: AppTextStyles.headlineSm,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                message,
                style: AppTextStyles.bodyMd.copyWith(
                  color: AppColors.onSurfaceVariant,
                ),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
