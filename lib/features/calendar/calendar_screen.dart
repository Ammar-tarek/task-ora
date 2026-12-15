// lib/features/calendar/calendar_screen.dart
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../core/auth/auth_notifier.dart';
import '../../core/repositories/notification_repository.dart';
import '../../core/constants/departments.dart';
import '../../core/providers/locale_controller.dart';
import '../../core/models/client_model.dart';
import '../../core/models/profile_model.dart';
import '../../core/models/task_model.dart';
import '../../core/providers/workspace_scope_notifier.dart';
import 'calendar_attendee_scope.dart';
import 'montage_task_spans.dart';
import '../../core/repositories/task_repository.dart';
import '../tasks/task_detail_sheet.dart';
import 'start_reminder_offsets.dart';
import '../../core/repositories/client_repository.dart';
import '../../core/services/supabase_service.dart';
import '../../core/services/realtime_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/app_time.dart';

// ── Model ──────────────────────────────────────────────────────────────────────
class CalEvent {
  const CalEvent({
    required this.id,
    required this.title,
    required this.start,
    required this.end,
    required this.color,
    this.isAllDay = false,
    this.assigneeInitials,
    this.clientName,
    this.clientId,
    this.description,
    this.link,
    this.cost,
    this.attendeeNames = const [],
    this.attendeeIds = const [],
    this.roomName,
    this.status = 'pending',
    this.shootingHours,
    this.finalVideoDuration,
    this.teamId,
    this.taskId,
    this.employeeId,
    this.isOpen = false,
  });
  final String id;
  final String title;
  final DateTime start;
  final DateTime end;
  final Color color;
  final bool isAllDay;
  final String? assigneeInitials;
  final String? clientName;
  final String? clientId;
  final String? description;
  final String? link;
  final double? cost;
  final List<String> attendeeNames;
  final List<String> attendeeIds;
  final String? roomName;
  final String status;

  /// Owning department team (events.team_id). Null for unassigned/legacy events.
  final String? teamId;

  /// Montage calendar task bar: the task this bar belongs to. Null for a normal
  /// calendar event. A task bar is one employee's work span on one task.
  final String? taskId;

  /// Montage task bar: the employee whose work this bar shows.
  final String? employeeId;

  /// Montage task bar: work still open (bar runs to today).
  final bool isOpen;

  bool get isTaskSpan => taskId != null;
  // Actual hours spent shooting. Independent of scheduled time and finalVideoDuration.
  final double? shootingHours;
  // Duration in hours of the final delivered video. Independent of the others.
  final double? finalVideoDuration;

  CalEvent copyWith({String? status}) => CalEvent(
    id: id,
    title: title,
    start: start,
    end: end,
    color: color,
    isAllDay: isAllDay,
    assigneeInitials: assigneeInitials,
    clientName: clientName,
    clientId: clientId,
    description: description,
    link: link,
    cost: cost,
    attendeeNames: attendeeNames,
    attendeeIds: attendeeIds,
    roomName: roomName,
    status: status ?? this.status,
    shootingHours: shootingHours,
    finalVideoDuration: finalVideoDuration,
    teamId: teamId,
    taskId: taskId,
    employeeId: employeeId,
    isOpen: isOpen,
  );
}

/// Montage calendar: colour of a new task's bar before anyone starts work.
const Color kNotStartedBarColor = Color(0xFF1F1F1F);

/// The event statuses the UI lets you pick, in display order.
const List<String> kEventStatuses = [
  'pending',
  'done',
  'cancelled_by_client',
  'cancelled_by_us',
];

/// Formats a decimal hours value for display, e.g. 2 -> "2 hours",
/// 1.5 -> "1.5 hours", 1 -> "1 hour", 0.25 -> "0.25 hours".
String _fmtHours(double h) {
  final s = h == h.roundToDouble() ? h.toStringAsFixed(0) : h.toString();
  return '$s ${h == 1 ? 'hour' : 'hours'}';
}

String eventStatusLabel(String status) {
  switch (status) {
    case 'done':
      return 'Done';
    case 'cancelled_by_client':
      return 'Cancelled by client';
    case 'cancelled_by_us':
      return 'Cancelled by us';
    case 'pending':
      return 'Pending';
    default:
      // Humanize any legacy status (scheduled / in_progress / completed / …).
      final s = status.replaceAll('_', ' ');
      return s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);
  }
}

Color eventStatusColor(String status) {
  switch (status) {
    case 'done':
    case 'completed':
      return AppColors.statusDone;
    case 'cancelled_by_client':
    case 'cancelled_by_us':
    case 'cancelled':
      return AppColors.error;
    default:
      return AppColors.gold;
  }
}

/// Parse an event link and accept it only when it is a safe http/https URL.
/// Anything else (empty, malformed, `javascript:`, other schemes) → null, so
/// the UI never renders or opens an unsafe link.
Uri? safeEventLink(String? raw) {
  final s = raw?.trim() ?? '';
  if (s.isEmpty) return null;
  final uri = Uri.tryParse(s);
  if (uri == null || !uri.hasScheme) return null;
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return null;
  if (!uri.hasAuthority) return null;
  return uri;
}

// ── Helpers ────────────────────────────────────────────────────────────────────
const _monthNames = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];
const _monthShort = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];
const _dayLetters = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];
const _dayShort = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

bool _isSameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

DateTime _weekStart(DateTime d) => d.subtract(Duration(days: d.weekday - 1));

String _fmtDate(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

// ── View enum ──────────────────────────────────────────────────────────────────
enum _CalView { month, week, day }

// ── Screen ─────────────────────────────────────────────────────────────────────
/// Montage task bars to show: one employee's bars (null = everyone), optionally
/// without the bars of tasks nobody is assigned to (empty employee id).
List<CalEvent> montageVisibleEvents(
  List<CalEvent> events, {
  String? employeeId,
  bool hideUnassigned = false,
}) => events
    .where((e) => employeeId == null || e.employeeId == employeeId)
    .where((e) => !hideUnassigned || e.employeeId != '')
    .toList();

class CalendarScreen extends StatefulWidget {
  const CalendarScreen({super.key});
  @override
  State<CalendarScreen> createState() => _CalendarScreenState();
}

// ── Department colours (shared Video Production + Marketing calendar) ─────────
// Events are coloured by their owning team so the two shared calendars are easy
// to tell apart. Other teams / client events keep the default colours.
const String _kVideoProductionTeamId = '794f294c-77cc-4845-b8ba-b5fa9198fd55';
const String _kMarketingTeamId = 'f398bbb2-f5c2-4a1c-852e-745c911c1264';
const Color _kVideoProductionColor = Color(0xFF1E88E5); // blue
const Color _kMarketingColor = Color(0xFFF57C00); // orange

/// Colour for an event: team colour for the shared departments, else red for a
/// client-linked event, else the app primary.
Color _eventColor({String? teamId, String? clientId}) {
  if (teamId == _kVideoProductionTeamId) return _kVideoProductionColor;
  if (teamId == _kMarketingTeamId) return _kMarketingColor;
  if (clientId != null) return const Color(0xFFBA1A1A);
  return AppColors.primary;
}

class _CalendarScreenState extends State<CalendarScreen> {
  _CalView _view = _CalView.month;
  DateTime _focusedDate = DateTime.now();
  DateTime _selectedDate = DateTime.now();
  final _today = DateTime.now();
  List<CalEvent> _events = [];

  // Admin "view by department" scope comes from the workspace department
  // selector (WorkspaceScopeNotifier). No in-calendar TEAM chips — the active
  // department drives the fetch, and RLS is the real isolation boundary.
  WorkspaceScopeNotifier? _scope;

  // Unread notification count, for the AppBar bell badge.
  int _unreadNotifs = 0;

  // ── Montage mode ──────────────────────────────────────────────────────────
  // In the Montage department the calendar shows ONLY task bars (one per
  // employee per started task, Start work → Submit for review). Normal events
  // are not loaded there. Every other department is unchanged.
  bool _montage = false;
  String? _employeeFilter; // null = all employees
  bool _hideUnassigned = false; // hide bars of tasks nobody is assigned to

  // Load bookkeeping. Scope changes can fire several loads back to back; each
  // gets a sequence number and only the NEWEST may update the screen, so a
  // slow older response can never overwrite a newer one (e.g. briefly showing
  // another department's events). [_loading] drives a thin progress bar so a
  // reload never looks like a frozen calendar.
  int _loadSeq = 0;
  bool _loading = false;
  String? _loadedScopeKey;
  Map<String, Color> _employeeColors = const {};
  Map<String, String> _employeeNames = const {};

  @override
  void initState() {
    super.initState();
    _loadEvents();
    _loadUnread();
    // Live refresh: the Calendar tab stays alive in the background, so without
    // this an admin's start/end correction, a hold/resume or a new event only
    // showed after a manual Refresh.
    RealtimeService.instance.listen(const [
      'tasks',
      'task_assignees',
      'task_work_sessions',
      'events',
    ], _onRealtime);
  }

  void _onRealtime() {
    if (mounted) _loadEvents();
  }

  /// Count this user's unread notifications for the bell badge. Best-effort —
  /// failures just leave the badge hidden.
  Future<void> _loadUnread() async {
    final profile = context.read<AuthNotifier>().profile;
    if (profile == null) return;
    try {
      final list = await NotificationRepository.fetchForUser(profile.id);
      if (mounted) {
        setState(() => _unreadNotifs = list.where((n) => !n.isRead).length);
      }
    } catch (_) {
      /* leave badge hidden */
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final sc = context.read<WorkspaceScopeNotifier>();
    if (!identical(sc, _scope)) {
      _scope?.removeListener(_onScopeChanged);
      _scope = sc..addListener(_onScopeChanged);
    }
  }

  @override
  void dispose() {
    RealtimeService.instance.unlisten(_onRealtime);
    _scope?.removeListener(_onScopeChanged);
    super.dispose();
  }

  void _onScopeChanged() {
    if (!mounted) return;
    // Only reload when the department scope REALLY changed.
    final key = _scope?.state.scopeKey;
    if (key != null && key == _loadedScopeKey) return;
    _loadEvents();
  }

  /// Events to render. Department/role filtering is enforced by the database
  /// RLS at fetch time, so no client-side security filtering happens here.
  /// In Montage mode the employee filter narrows the task bars.
  List<CalEvent> get _displayEvents {
    if (!_montage) return _events;
    return montageVisibleEvents(
      _events,
      employeeId: _employeeFilter,
      hideUnassigned: _hideUnassigned,
    );
  }

  /// True when the active workspace is the Montage department (any role
  /// except client). Admins: the selected department; managers/employees:
  /// their own department.
  bool _isMontageWorkspace(ProfileModel? profile) {
    if (profile == null || profile.isClient) return false;
    return context.read<WorkspaceScopeNotifier>().effectiveDepartment ==
        Department.montage;
  }

  /// The Montage team id for the current viewer, or null if not resolved yet.
  String? _montageTeamId() {
    final st = context.read<WorkspaceScopeNotifier>().state;
    return st.isGlobal ? st.teamFor(Department.montage)?.id : st.ownTeam?.id;
  }

  Future<void> _loadMontageTasks(int seq) async {
    final teamId = _montageTeamId();
    final tasks = teamId == null
        ? const <TaskModel>[]
        : await TaskRepository.fetchStartedTasksForCalendar(teamId);
    // One bar per WORK ROUND (a hold leaves a gap, resume starts a new bar).
    final rounds = await TaskRepository.fetchWorkSessionsForTasks(
      tasks.map((t) => t.id).toList(),
    );
    if (!mounted || seq != _loadSeq) return; // a newer load superseded this one
    final spans = rounds == null
        ? MontageTaskSpan.fromTasks(tasks)
        : montageSpansFromRounds(tasks, rounds);
    final names = <String, String>{
      for (final sp in spans) sp.employeeId: sp.employeeName,
    };
    final colors = EmployeeColors.assign(names.keys.where((k) => k.isNotEmpty));
    setState(() {
      _loading = false;
      _montage = true;
      _employeeNames = names;
      _employeeColors = colors;
      // Drop a filter for an employee who no longer has any bar.
      if (_employeeFilter != null && !names.containsKey(_employeeFilter)) {
        _employeeFilter = null;
      }
      _events = spans
          .map(
            (sp) => CalEvent(
              id: sp.id,
              title: sp.title,
              // Whole days: start of the first day → end of the last day.
              start: sp.startDay,
              end: DateTime(
                sp.endDay.year,
                sp.endDay.month,
                sp.endDay.day,
                23,
                59,
              ),
              // Not started yet → black; coloured once the employee starts.
              color: sp.notStarted
                  ? kNotStartedBarColor
                  : colors[sp.employeeId] ?? AppColors.primary,
              isAllDay: true,
              status: sp.status,
              teamId: teamId,
              taskId: sp.taskId,
              employeeId: sp.employeeId,
              isOpen: sp.isOpen,
              attendeeNames: [sp.employeeName],
              attendeeIds: [sp.employeeId],
              assigneeInitials: sp.employeeName.trim().isEmpty
                  ? null
                  : sp.employeeName.trim().substring(0, 1).toUpperCase(),
            ),
          )
          .toList();
    });
  }

  Future<void> _loadEvents() async {
    final seq = ++_loadSeq;
    _loadedScopeKey =
        _scope?.state.scopeKey ??
        context.read<WorkspaceScopeNotifier>().state.scopeKey;
    if (mounted && !_loading) setState(() => _loading = true);
    final profile = context.read<AuthNotifier>().profile;
    if (_isMontageWorkspace(profile)) {
      await _loadMontageTasks(seq);
      return;
    }
    if (_montage) {
      setState(() {
        _montage = false;
        _employeeFilter = null;
        // Never show Montage task bars under another department's header.
        _events = [];
      });
    }
    final List<CalEventData> data;
    if (profile?.isClient == true) {
      // Clients keep their existing client-specific visibility (events linked to
      // them, RLS-filtered to is_client_visible). They are never routed through
      // the department-wide fetch.
      data = await ClientRepository.fetchClientEvents(profile!.id);
    } else {
      // Department scope is an ADMIN-only narrowing to the active workspace
      // (null = All Departments). Managers/employees pass null; RLS restricts
      // them to their department's shared events plus events they own/attend.
      final scopeTeamId = profile?.isAdmin == true
          ? context.read<WorkspaceScopeNotifier>().taskScopeTeamId
          : null;
      data = await ClientRepository.fetchDepartmentEvents(
        scopedTeamId: scopeTeamId,
      );
    }
    if (!mounted || seq != _loadSeq) return; // superseded by a newer load
    setState(() {
      _loading = false;
      _events = data
          .map(
            (e) => CalEvent(
              id: e.id,
              title: e.title,
              start: e.start,
              end: e.end,
              color: _eventColor(teamId: e.teamId, clientId: e.clientId),
              clientId: e.clientId,
              clientName: e.clientName,
              description: e.description,
              link: e.link,
              cost: e.cost,
              roomName: e.roomName,
              status: e.status,
              teamId: e.teamId,
              shootingHours: e.shootingHours,
              finalVideoDuration: e.finalVideoDuration,
              attendeeNames: e.attendeeNames,
              attendeeIds: e.attendeeIds,
              assigneeInitials: e.attendeeNames.isNotEmpty
                  ? e.attendeeNames.first.substring(0, 1).toUpperCase()
                  : null,
            ),
          )
          .toList();
    });
  }

  List<CalEvent> _eventsForDay(DateTime day) =>
      _displayEvents
          .where((e) => CalendarDaySpan.coversDay(e.start, e.end, day))
          .toList()
        ..sort((a, b) => a.start.compareTo(b.start));

  void _navigate(int delta) => setState(() {
    if (_view == _CalView.month) {
      _focusedDate = DateTime(_focusedDate.year, _focusedDate.month + delta);
    } else if (_view == _CalView.week) {
      _focusedDate = _focusedDate.add(Duration(days: delta * 7));
    } else {
      _focusedDate = _focusedDate.add(Duration(days: delta));
    }
  });

  String get _headerLabel {
    switch (_view) {
      case _CalView.month:
        return '${_monthNames[_focusedDate.month - 1]} ${_focusedDate.year}';
      case _CalView.week:
        final ws = _weekStart(_focusedDate);
        final we = ws.add(const Duration(days: 6));
        if (ws.month == we.month) {
          return '${_monthShort[ws.month - 1]} ${ws.day}–${we.day}, ${ws.year}';
        }
        return '${_monthShort[ws.month - 1]} ${ws.day} – ${_monthShort[we.month - 1]} ${we.day}, ${we.year}';
      case _CalView.day:
        return '${_dayShort[_focusedDate.weekday - 1]}, ${_monthShort[_focusedDate.month - 1]} ${_focusedDate.day}';
    }
  }

  // ── BUILD ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    context.select<LocaleController, Locale>((l) => l.locale);
    final profile = context.select<AuthNotifier, ProfileModel?>(
      (a) => a.profile,
    );

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: _buildAppBar(profile),
      floatingActionButton: _buildFab(profile),
      body: Column(
        children: [
          if (_montage) _buildEmployeeFilter() else _buildTeamLegend(),
          SizedBox(
            height: 2,
            child: _loading
                ? LinearProgressIndicator(
                    minHeight: 2,
                    color: AppColors.gold,
                    backgroundColor: Colors.transparent,
                  )
                : null,
          ),
          Expanded(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              transitionBuilder: (child, anim) =>
                  FadeTransition(opacity: anim, child: child),
              child: KeyedSubtree(
                key: ValueKey(
                  '${_view}_${_focusedDate.year}_${_focusedDate.month}_${_focusedDate.day}',
                ),
                child: _buildBody(),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ── Sub-build Layout Helpers ────────────────────────────────────────────────

  PreferredSizeWidget _buildAppBar(ProfileModel? profile) {
    return AppBar(
      backgroundColor: AppColors.surfaceContainerLowest,
      elevation: 0,
      leading: IconButton(
        icon: const Icon(Icons.chevron_left),
        onPressed: () => _navigate(-1),
      ),
      title: GestureDetector(
        onTap: () => setState(() {
          _focusedDate = _today;
          _selectedDate = _today;
        }),
        child: Text(_headerLabel, style: AppTextStyles.headlineSm),
      ),
      centerTitle: true,
      actions: [
        // Notifications bell — opens the notifications list (new events land
        // here). Red dot when there are unread ones. Reachable for everyone,
        // including the Calendar-only Production department.
        IconButton(
          tooltip: 'Notifications',
          icon: Stack(
            clipBehavior: Clip.none,
            children: [
              const Icon(Icons.notifications_outlined),
              if (_unreadNotifs > 0)
                Positioned(
                  top: -2,
                  right: -2,
                  child: Container(
                    width: 8,
                    height: 8,
                    decoration: const BoxDecoration(
                      color: AppColors.error,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
            ],
          ),
          onPressed: () async {
            await context.push('/notifications');
            if (mounted) _loadUnread();
          },
        ),
        IconButton(
          icon: const Icon(Icons.chevron_right),
          onPressed: () => _navigate(1),
        ),
        TextButton(
          onPressed: () => setState(() {
            _focusedDate = _today;
            _selectedDate = _today;
          }),
          child: Text(
            'Today',
            style: AppTextStyles.labelMd.copyWith(color: AppColors.goldDark),
          ),
        ),
        IconButton(
          icon: const Icon(Icons.refresh),
          tooltip: 'Refresh events',
          onPressed: _loadEvents,
        ),
        if (profile?.isAdmin == true)
          IconButton(
            icon: const Icon(Icons.meeting_room_outlined),
            tooltip: 'Manage rooms',
            onPressed: () => _showManageRoomsSheet(context),
          ),
        _ViewSwitcherPill(
          current: _view,
          onChanged: (v) => setState(() => _view = v),
        ),
        const SizedBox(width: 8),
      ],
      bottom: PreferredSize(
        preferredSize: const Size.fromHeight(1),
        child: Container(height: 1, color: AppColors.outlineVariant),
      ),
    );
  }

  Widget? _buildFab(ProfileModel? profile) {
    // Montage calendar shows task bars only — tasks are created on the board.
    if (_montage) return null;
    final canAddEvent =
        profile == null ||
        profile.isAdmin ||
        profile.isManager ||
        profile.isClient;
    if (!canAddEvent) return null;
    return FloatingActionButton(
      onPressed: () => _showAddEventSheet(context),
      backgroundColor: AppColors.primary,
      tooltip: 'Add event',
      child: const Icon(Icons.add, color: AppColors.gold),
    );
  }

  /// Montage: employee chips — colour key AND filter. "All" + one chip per
  /// employee who has a bar, each with how many bars they have in this month.
  Widget _buildEmployeeFilter() {
    final hasUnassigned = _employeeNames.containsKey('');
    final base = montageVisibleEvents(_events, hideUnassigned: _hideUnassigned);
    final ids = _employeeNames.keys
        .where((id) => !_hideUnassigned || id.isNotEmpty)
        .toList()
      ..sort(
        (a, b) => _employeeNames[a]!.toLowerCase().compareTo(
          _employeeNames[b]!.toLowerCase(),
        ),
      );
    final monthStart = DateTime(_focusedDate.year, _focusedDate.month, 1);
    final nextMonth = DateTime(_focusedDate.year, _focusedDate.month + 1, 1);
    int countFor(String? id) => base
        .where((e) => id == null || e.employeeId == id)
        .where(
          (e) => !e.end.isBefore(monthStart) && e.start.isBefore(nextMonth),
        )
        .length;

    Widget chip({required String? id, required String label, Color? color}) {
      final selected = _employeeFilter == id;
      final c = color ?? AppColors.primary;
      return Padding(
        padding: const EdgeInsets.only(right: 6),
        child: ChoiceChip(
          selected: selected,
          showCheckmark: false,
          onSelected: (_) => setState(() => _employeeFilter = id),
          avatar: color == null
              ? null
              : Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(color: c, shape: BoxShape.circle),
                ),
          label: Text('$label · ${countFor(id)}'),
          selectedColor: c.withValues(alpha: 0.18),
          backgroundColor: AppColors.surfaceContainerLowest,
          labelStyle: AppTextStyles.bodySm.copyWith(
            color: selected ? c : AppColors.onSurface,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(8),
            side: BorderSide(color: selected ? c : AppColors.outlineVariant),
          ),
          visualDensity: VisualDensity.compact,
        ),
      );
    }

    return Container(
      width: double.infinity,
      color: AppColors.surfaceContainerLowest,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: _employeeNames.isEmpty
          ? Text(
              'No tasks yet. A new task shows as a black bar, and takes the '
              "employee's colour once they press Start work.",
              style: AppTextStyles.bodySm.copyWith(
                color: AppColors.onSurfaceVariant,
              ),
            )
          : SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  if (hasUnassigned)
                    Padding(
                      padding: const EdgeInsets.only(right: 10),
                      child: OutlinedButton.icon(
                        onPressed: () => setState(() {
                          _hideUnassigned = !_hideUnassigned;
                          // The Unassigned chip goes away, so drop its filter.
                          if (_hideUnassigned && _employeeFilter == '') {
                            _employeeFilter = null;
                          }
                        }),
                        icon: Icon(
                          _hideUnassigned
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                          size: 16,
                        ),
                        label: Text(
                          _hideUnassigned
                              ? 'Show unassigned'
                              : 'Hide unassigned',
                        ),
                        style: OutlinedButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          minimumSize: const Size(0, 36),
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          foregroundColor: AppColors.primary,
                          side: BorderSide(color: AppColors.outlineVariant),
                          textStyle: AppTextStyles.bodySm,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                      ),
                    ),
                  chip(id: null, label: 'All'),
                  for (final id in ids)
                    chip(
                      id: id,
                      label: _employeeNames[id]!,
                      color: _employeeColors[id],
                    ),
                  // Colour key: black = new task, nobody started it yet.
                  if (base.any((e) => e.color == kNotStartedBarColor)) ...[
                    const SizedBox(width: 6),
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: kNotStartedBarColor,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      'Not started',
                      style: AppTextStyles.bodySm.copyWith(
                        color: AppColors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
    );
  }

  /// Colour key for the shared Video Production + Marketing calendar. Hidden
  /// when the current events have neither team (nothing to disambiguate).
  Widget _buildTeamLegend() {
    final hasVp = _events.any((e) => e.teamId == _kVideoProductionTeamId);
    final hasMktg = _events.any((e) => e.teamId == _kMarketingTeamId);
    if (!hasVp && !hasMktg) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Row(
        children: [
          if (hasVp) _legendDot(_kVideoProductionColor, 'Video Production'),
          if (hasVp && hasMktg) const SizedBox(width: 16),
          if (hasMktg) _legendDot(_kMarketingColor, 'Marketing'),
        ],
      ),
    );
  }

  Widget _legendDot(Color c, String label) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 10,
        height: 10,
        decoration: BoxDecoration(color: c, shape: BoxShape.circle),
      ),
      const SizedBox(width: 6),
      Text(label, style: AppTextStyles.bodySm),
    ],
  );

  /// Tap on any calendar item: task bars open the task, events open as before.
  void _onItemTap(CalEvent e) {
    if (e.isTaskSpan) {
      _openTask(e.taskId!);
    } else {
      _showEventDetail(e);
    }
  }

  void _openTask(String taskId) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => TaskDetailSheet(taskId: taskId, onUpdated: _loadEvents),
    );
  }

  List<CalEvent> get _taskSpans =>
      _montage ? _displayEvents.where((e) => e.isTaskSpan).toList() : const [];

  Widget _buildBody() {
    if (_montage && _view == _CalView.week) {
      return _SpanWeekBody(
        weekStart: _weekStart(_focusedDate),
        selectedDate: _selectedDate,
        today: _today,
        spans: _taskSpans,
        eventsForDay: _eventsForDay,
        onDayTap: (d) => setState(() {
          _selectedDate = d;
          _focusedDate = d;
        }),
        onEventTap: _onItemTap,
      );
    }
    if (_montage && _view == _CalView.day) {
      return _AgendaForDay(
        day: _focusedDate,
        events: _eventsForDay(_focusedDate),
        onEventTap: _onItemTap,
      );
    }
    switch (_view) {
      case _CalView.month:
        return _MonthBody(
          focusedDate: _focusedDate,
          selectedDate: _selectedDate,
          today: _today,
          eventsForDay: _eventsForDay,
          spans: _taskSpans,
          // Montage: week rows always grow to fit EVERY task bar (the month
          // scrolls when needed) — no bar is ever hidden behind "+N more".
          expandAll: _montage,
          onDayTap: (d) => setState(() => _selectedDate = d),
          onEventTap: _onItemTap,
        );
      case _CalView.week:
        return _WeekBody(
          weekStart: _weekStart(_focusedDate),
          selectedDate: _selectedDate,
          today: _today,
          eventsForDay: _eventsForDay,
          onDayTap: (d) => setState(() {
            _selectedDate = d;
            _focusedDate = d;
          }),
          onEventTap: _showEventDetail,
        );
      case _CalView.day:
        return _DayBody(
          day: _focusedDate,
          today: _today,
          eventsForDay: _eventsForDay,
          onEventTap: _showEventDetail,
        );
    }
  }

  Future<void> _deleteEvent(CalEvent event) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surfaceContainerLowest,
        title: const Text('Delete Event?'),
        content: Text('Are you sure you want to delete "${event.title}"?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.statusHigh,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirm == true) {
      await ClientRepository.deleteEvent(event.id);
      if (mounted) {
        setState(() {
          _events.removeWhere((e) => e.id == event.id);
        });
      }
    }
  }

  void _showEventDetail(CalEvent event) {
    final profile = context.read<AuthNotifier>().profile;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: AppColors.surfaceContainerLowest,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (_) => _EventDetailSheet(
        event: event,
        profile: profile,
        onEdit: () => _showEditEventSheet(event),
        onDelete: () => _deleteEvent(event),
        onEdited: (updated) => setState(() {
          final idx = _events.indexWhere((e) => e.id == updated.id);
          if (idx != -1) _events[idx] = updated;
        }),
        onStatusChanged: (status) => setState(() {
          final idx = _events.indexWhere((e) => e.id == event.id);
          if (idx != -1) _events[idx] = _events[idx].copyWith(status: status);
        }),
        onDeleted: () => setState(() {
          _events.removeWhere((e) => e.id == event.id);
        }),
      ),
    );
  }

  void _showEditEventSheet(CalEvent event) {
    final profile = context.read<AuthNotifier>().profile;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: AppColors.surfaceContainerLowest,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (_) => _EditEventSheet(
        event: event,
        createdBy: profile?.id ?? '',
        onDelete: () => _deleteEvent(event),
        onUpdated: (updated) => setState(() {
          final idx = _events.indexWhere((e) => e.id == updated.id);
          if (idx != -1) _events[idx] = updated;
        }),
      ),
    );
  }

  void _showManageRoomsSheet(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: AppColors.surfaceContainerLowest,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (_) => const _ManageRoomsSheet(),
    );
  }

  void _showAddEventSheet(BuildContext context) {
    final profile = context.read<AuthNotifier>().profile;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: AppColors.surfaceContainerLowest,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (_) => _AddEventSheet(
        initialDate: _selectedDate,
        profile: profile,
        onCreated: () => _loadEvents(),
      ),
    );
  }
}

// ── View switcher pill ─────────────────────────────────────────────────────────
class _ViewSwitcherPill extends StatelessWidget {
  const _ViewSwitcherPill({required this.current, required this.onChanged});
  final _CalView current;
  final ValueChanged<_CalView> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.outlineVariant, width: 0.5),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: _CalView.values.map((v) {
          final active = v == current;
          final label = v.name[0].toUpperCase() + v.name.substring(1);
          return GestureDetector(
            onTap: () => onChanged(v),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: active ? AppColors.primary : Colors.transparent,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                label,
                style: AppTextStyles.labelMd.copyWith(
                  color: active
                      ? AppColors.onPrimary
                      : AppColors.onSurfaceVariant,
                  fontSize: 11,
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }
}

// ── Month body ─────────────────────────────────────────────────────────────────
class _MonthBody extends StatelessWidget {
  const _MonthBody({
    required this.focusedDate,
    required this.selectedDate,
    required this.today,
    required this.eventsForDay,
    required this.onDayTap,
    required this.onEventTap,
    this.spans = const [],
    this.expandAll = false,
  });
  final DateTime focusedDate;
  final DateTime selectedDate;
  final DateTime today;
  final List<CalEvent> Function(DateTime) eventsForDay;
  final ValueChanged<DateTime> onDayTap;
  final ValueChanged<CalEvent> onEventTap;

  /// Montage task bars, drawn as continuous lines across day cells.
  final List<CalEvent> spans;

  /// "Show all tasks": week rows grow to fit every bar (the grid scrolls).
  final bool expandAll;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        // Day-of-week headers
        Container(
          color: AppColors.surfaceContainerLowest,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(
            children: _dayLetters
                .map(
                  (l) => Expanded(
                    child: Center(
                      child: Text(l, style: AppTextStyles.labelCaps),
                    ),
                  ),
                )
                .toList(),
          ),
        ),
        Container(height: 1, color: AppColors.outlineVariant),
        // Dense month grid — fills most of the screen (TimeTree style).
        Expanded(
          flex: expandAll ? 5 : 3,
          child: _MonthGrid(
            focusedDate: focusedDate,
            selectedDate: selectedDate,
            today: today,
            eventsForDay: eventsForDay,
            onDayTap: onDayTap,
            spans: spans,
            onSpanTap: onEventTap,
            expandAll: expandAll,
          ),
        ),
        Container(height: 1, color: AppColors.outlineVariant),
        // Compact agenda for the selected day.
        Expanded(
          flex: 2,
          child: _AgendaForDay(
            day: selectedDate,
            events: eventsForDay(selectedDate),
            onEventTap: onEventTap,
          ),
        ),
      ],
    );
  }
}

class _MonthGrid extends StatelessWidget {
  const _MonthGrid({
    required this.focusedDate,
    required this.selectedDate,
    required this.today,
    required this.eventsForDay,
    required this.onDayTap,
    this.spans = const [],
    this.onSpanTap,
    this.expandAll = false,
  });
  final DateTime focusedDate;
  final DateTime selectedDate;
  final DateTime today;
  final List<CalEvent> Function(DateTime) eventsForDay;
  final ValueChanged<DateTime> onDayTap;
  final List<CalEvent> spans;
  final ValueChanged<CalEvent>? onSpanTap;

  /// Every bar visible: rows grow to fit all lanes and the grid scrolls.
  final bool expandAll;

  /// Row height in "show all" mode: day number + every lane + a little air.
  static double expandedRowHeight(int lanes) =>
      math.max(72.0, _kSpanTop + lanes * _kSpanLaneH + 10);

  @override
  Widget build(BuildContext context) {
    final firstOfMonth = DateTime(focusedDate.year, focusedDate.month, 1);
    final daysInMonth = DateTime(
      focusedDate.year,
      focusedDate.month + 1,
      0,
    ).day;
    final startOffset = firstOfMonth.weekday - 1;
    final totalCells = startOffset + daysInMonth;
    final rows = (totalCells / 7).ceil();

    // [minRow]: in expandAll mode, the screen-filling height each row would
    // have in the classic layout — rows never get shorter than that.
    List<Widget> buildRows(double minRow) => List.generate(rows, (week) {
      // ── Task-bar lanes for this week row (Montage) ──
      final weekStart = DateTime(
        focusedDate.year,
        focusedDate.month,
        1 - startOffset + week * 7,
      );
      // Only in-month columns are real day cells; clip bars to them.
      final firstCol = week == 0 ? startOffset : 0;
      final lastCol = (startOffset + daysInMonth - 1 - week * 7).clamp(0, 6);
      final placements = spans.isEmpty
          ? const <SpanPlacement<CalEvent>>[]
          : SpanLanes.layout<CalEvent>(
              weekStart: weekStart,
              items: spans,
              startOf: (e) => e.start,
              endOf: (e) => e.end,
            );
      final totalLanes = placements.isEmpty
          ? 0
          : placements.map((p) => p.lane).reduce((a, b) => a > b ? a : b) + 1;
      final row = LayoutBuilder(
        builder: (context, box) {
          final cw = box.maxWidth / 7;
          // How many bar lanes really FIT in this row's height. If not
          // all do, the last slot shows "+N more" instead of silently
          // cutting bars off.
          final fit = SpanLaneFit.compute(
            totalLanes: totalLanes,
            rowHeight: box.maxHeight,
            top: _kSpanTop,
            laneHeight: _kSpanLaneH,
          );
          final visible = placements
              .where((p) => p.lane < fit.visibleLanes)
              .toList();
          final laneCount = fit.reservedLanes;
          final hiddenByCol = <int, int>{};
          for (final p in placements.where((p) => p.lane >= fit.visibleLanes)) {
            for (var c = p.startCol; c <= p.endCol; c++) {
              hiddenByCol[c] = (hiddenByCol[c] ?? 0) + 1;
            }
          }
          return Stack(
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: List.generate(7, (dow) {
                  final cellIndex = week * 7 + dow;
                  final dayNum = cellIndex - startOffset + 1;
                  if (dayNum < 1 || dayNum > daysInMonth) {
                    return Expanded(
                      child: Container(
                        decoration: BoxDecoration(
                          border: Border(
                            right: BorderSide(
                              color: AppColors.outlineVariant,
                              width: 0.5,
                            ),
                            bottom: BorderSide(
                              color: AppColors.outlineVariant,
                              width: 0.5,
                            ),
                          ),
                        ),
                      ),
                    );
                  }
                  final cellDate = DateTime(
                    focusedDate.year,
                    focusedDate.month,
                    dayNum,
                  );
                  final isToday = _isSameDay(cellDate, today);
                  final isSelected = _isSameDay(cellDate, selectedDate);
                  // Task bars are drawn as an overlay; cells list only events.
                  final dayEvents = eventsForDay(
                    cellDate,
                  ).where((e) => !e.isTaskSpan).toList();
                  final isWeekend = dow >= 5;

                  return Expanded(
                    child: GestureDetector(
                      onTap: () => onDayTap(cellDate),
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 52),
                        clipBehavior: Clip.hardEdge,
                        decoration: BoxDecoration(
                          color: isSelected && !isToday
                              ? AppColors.primary.withValues(alpha: 0.06)
                              : isWeekend
                              ? AppColors.surface.withValues(alpha: 0.5)
                              : Colors.transparent,
                          border: Border(
                            right: BorderSide(
                              color: AppColors.outlineVariant,
                              width: 0.5,
                            ),
                            bottom: BorderSide(
                              color: AppColors.outlineVariant,
                              width: 0.5,
                            ),
                            top: isSelected
                                ? BorderSide(color: AppColors.primary, width: 2)
                                : BorderSide.none,
                          ),
                        ),
                        padding: const EdgeInsets.fromLTRB(4, 4, 2, 2),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Align(
                              alignment: Alignment.topCenter,
                              child: Container(
                                width: 26,
                                height: 26,
                                decoration: BoxDecoration(
                                  color: isToday
                                      ? AppColors.goldDark
                                      : Colors.transparent,
                                  shape: BoxShape.circle,
                                ),
                                alignment: Alignment.center,
                                child: Text(
                                  '$dayNum',
                                  style: AppTextStyles.bodyMd.copyWith(
                                    fontSize: 13,
                                    fontWeight: isToday || isSelected
                                        ? FontWeight.w700
                                        : FontWeight.w400,
                                    color: isToday
                                        ? AppColors.onPrimary
                                        : isWeekend
                                        ? AppColors.onSurfaceVariant
                                        : AppColors.onSurface,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 2),
                            // Bounded + clipping so a full day's chips can never
                            // overflow the fixed-height cell (RenderFlex bottom
                            // overflow). Excess is clipped, not errored.
                            Expanded(
                              child: SingleChildScrollView(
                                physics: const NeverScrollableScrollPhysics(),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    // Room for the overlaid task-bar lanes.
                                    if (laneCount > 0)
                                      SizedBox(height: laneCount * _kSpanLaneH),
                                    ...dayEvents
                                        .take(4)
                                        .map(
                                          (e) => Container(
                                            margin: const EdgeInsets.only(
                                              bottom: 1,
                                            ),
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 4,
                                              vertical: 1,
                                            ),
                                            decoration: BoxDecoration(
                                              color: e.color.withValues(
                                                alpha: 0.15,
                                              ),
                                              borderRadius:
                                                  BorderRadius.circular(3),
                                              border: Border(
                                                left: BorderSide(
                                                  color: e.color,
                                                  width: 2,
                                                ),
                                              ),
                                            ),
                                            child: Text(
                                              e.title,
                                              style: AppTextStyles.bodySm
                                                  .copyWith(
                                                    fontSize: 9,
                                                    color: e.color,
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                        ),
                                    if (dayEvents.length > 4)
                                      Padding(
                                        padding: const EdgeInsets.only(left: 2),
                                        child: Text(
                                          '+${dayEvents.length - 4} more',
                                          style: AppTextStyles.bodySm.copyWith(
                                            fontSize: 9,
                                            color: AppColors.onSurfaceVariant,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                }),
              ),
              // Continuous task bars (one Positioned per week segment).
              for (final p in visible)
                if (p.endCol >= firstCol && p.startCol <= lastCol)
                  Positioned(
                    top: _kSpanTop + p.lane * _kSpanLaneH,
                    left:
                        (p.startCol < firstCol ? firstCol : p.startCol) * cw +
                        1,
                    width:
                        ((p.endCol > lastCol ? lastCol : p.endCol) -
                                (p.startCol < firstCol
                                    ? firstCol
                                    : p.startCol) +
                                1) *
                            cw -
                        2,
                    height: _kSpanLaneH - 2,
                    child: _SpanBar(
                      event: p.item,
                      roundLeft: !p.continuesLeft && p.startCol >= firstCol,
                      roundRight: !p.continuesRight && p.endCol <= lastCol,
                      onTap: onSpanTap == null
                          ? null
                          : () => onSpanTap!(p.item),
                    ),
                  ),
              // "+N more" per day where bars did not fit (tap the day →
              // its full list appears in the agenda below).
              for (final entry in hiddenByCol.entries)
                if (entry.key >= firstCol && entry.key <= lastCol)
                  Positioned(
                    top: _kSpanTop + fit.visibleLanes * _kSpanLaneH,
                    left: entry.key * cw + 3,
                    width: cw - 6,
                    height: _kSpanLaneH - 2,
                    child: GestureDetector(
                      onTap: () => onDayTap(
                        DateTime(
                          weekStart.year,
                          weekStart.month,
                          weekStart.day + entry.key,
                        ),
                      ),
                      child: Container(
                        alignment: Alignment.centerLeft,
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        decoration: BoxDecoration(
                          color: AppColors.outlineVariant.withValues(
                            alpha: 0.5,
                          ),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          '+${entry.value} more',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyles.bodySm.copyWith(
                            fontSize: 9,
                            fontWeight: FontWeight.w700,
                            color: AppColors.onSurface,
                          ),
                        ),
                      ),
                    ),
                  ),
            ],
          );
        },
      );
      return expandAll
          ? SizedBox(
              height: math.max(minRow, expandedRowHeight(totalLanes)),
              child: row,
            )
          : Expanded(child: row);
    });

    return Container(
      color: AppColors.surfaceContainerLowest,
      child: expandAll
          ? LayoutBuilder(
              builder: (context, box) => SingleChildScrollView(
                child: Column(
                  children: buildRows(
                    box.maxHeight.isFinite ? box.maxHeight / rows : 72,
                  ),
                ),
              ),
            )
          : Column(children: buildRows(0)),
    );
  }
}

/// How many bar lanes fit in a month-grid row (pure; unit-tested).
class SpanLaneFit {
  const SpanLaneFit({required this.visibleLanes, required this.hasHidden});

  /// Lanes drawn as bars.
  final int visibleLanes;

  /// Some lanes did not fit → a "+N more" slot is shown under the bars.
  final bool hasHidden;

  /// Vertical slots used (bars + the "+N more" slot).
  int get reservedLanes => visibleLanes + (hasHidden ? 1 : 0);

  static SpanLaneFit compute({
    required int totalLanes,
    required double rowHeight,
    required double top,
    required double laneHeight,
  }) {
    if (totalLanes <= 0) {
      return const SpanLaneFit(visibleLanes: 0, hasHidden: false);
    }
    final room = rowHeight.isFinite
        ? ((rowHeight - top - 2) / laneHeight).floor()
        : totalLanes;
    final slots = room < 0 ? 0 : room;
    if (totalLanes <= slots) {
      return SpanLaneFit(visibleLanes: totalLanes, hasHidden: false);
    }
    // Keep one slot for "+N more" (when there is any room at all).
    final bars = slots > 0 ? slots - 1 : 0;
    return SpanLaneFit(visibleLanes: bars, hasHidden: true);
  }
}

// ── Agenda list ────────────────────────────────────────────────────────────────
class _AgendaForDay extends StatelessWidget {
  const _AgendaForDay({
    required this.day,
    required this.events,
    required this.onEventTap,
  });
  final DateTime day;
  final List<CalEvent> events;
  final ValueChanged<CalEvent> onEventTap;

  @override
  Widget build(BuildContext context) {
    final label =
        '${_dayShort[day.weekday - 1]}, ${_monthShort[day.month - 1]} ${day.day}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Text(label, style: AppTextStyles.headlineSm),
        ),
        if (events.isEmpty)
          Expanded(
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.event_available,
                    size: 40,
                    color: AppColors.outlineVariant,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'No events',
                    style: AppTextStyles.bodyMd.copyWith(
                      color: AppColors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          )
        else
          Expanded(
            child: ListView.separated(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 80),
              itemCount: events.length,
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder: (_, i) => _AgendaEventTile(
                event: events[i],
                onTap: () => onEventTap(events[i]),
              ),
            ),
          ),
      ],
    );
  }
}

class _AgendaEventTile extends StatelessWidget {
  const _AgendaEventTile({required this.event, required this.onTap});
  final CalEvent event;
  final VoidCallback onTap;

  String _timeLabel() {
    if (event.isTaskSpan) {
      String d(DateTime x) => '${_monthShort[x.month - 1]} ${x.day}';
      final who = event.attendeeNames.isEmpty
          ? ''
          : '${event.attendeeNames.first} · ';
      return event.isOpen
          ? '$who${d(event.start)} → in progress'
          : '$who${d(event.start)} → ${d(event.end)}';
    }
    if (event.isAllDay) return 'All day';
    final s = event.start;
    final e = event.end;
    String fmt(DateTime d) => AppTime.hm(d);
    return '${fmt(s)} – ${fmt(e)}';
  }

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.surfaceContainerLowest,
          borderRadius: BorderRadius.circular(10),
          border: Border(left: BorderSide(color: event.color, width: 3)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.04),
              blurRadius: 6,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(event.title, style: AppTextStyles.labelMd),
                  const SizedBox(height: 3),
                  Row(
                    children: [
                      Icon(
                        Icons.access_time,
                        size: 12,
                        color: AppColors.onSurfaceVariant,
                      ),
                      const SizedBox(width: 4),
                      Text(_timeLabel(), style: AppTextStyles.dataSm),
                    ],
                  ),
                ],
              ),
            ),
            if (event.assigneeInitials != null)
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: event.color.withValues(alpha: 0.18),
                  shape: BoxShape.circle,
                ),
                alignment: Alignment.center,
                child: Text(
                  event.assigneeInitials!,
                  style: AppTextStyles.labelMd.copyWith(
                    fontSize: 10,
                    color: event.color,
                  ),
                ),
              ),
            const SizedBox(width: 4),
            Icon(
              Icons.chevron_right,
              color: AppColors.outlineVariant,
              size: 18,
            ),
          ],
        ),
      ),
    );
  }
}

// ── Montage task bars ──────────────────────────────────────────────────────────
// Vertical geometry shared by the month grid overlay and its cell spacer:
// cell top padding (4) + day circle (26) + gap (2).
const double _kSpanTop = 32;
const double _kSpanLaneH = 15;

/// One segment of a task bar. Square ends where the bar continues into the
/// previous / next week; open (still in progress) bars fade at the right end.
class _SpanBar extends StatelessWidget {
  const _SpanBar({
    required this.event,
    required this.roundLeft,
    required this.roundRight,
    this.onTap,
    this.fontSize = 9,
  });
  final CalEvent event;
  final bool roundLeft;
  final bool roundRight;
  final VoidCallback? onTap;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    const r = Radius.circular(4);
    final c = event.color;
    return Tooltip(
      message: event.attendeeNames.isEmpty
          ? event.title
          : '${event.title} · ${event.attendeeNames.first}',
      waitDuration: const Duration(milliseconds: 400),
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          alignment: Alignment.centerLeft,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.only(
              topLeft: roundLeft ? r : Radius.zero,
              bottomLeft: roundLeft ? r : Radius.zero,
              topRight: roundRight ? r : Radius.zero,
              bottomRight: roundRight ? r : Radius.zero,
            ),
            gradient: LinearGradient(
              colors: event.isOpen && roundRight
                  ? [c, c, c.withValues(alpha: 0.35)]
                  : [c, c, c],
              stops: const [0, 0.7, 1],
            ),
          ),
          child: Text(
            event.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyles.bodySm.copyWith(
              fontSize: fontSize,
              color: Colors.white,
              fontWeight: FontWeight.w600,
              height: 1.1,
            ),
          ),
        ),
      ),
    );
  }
}

/// Montage week view: day header + task-bar lanes (Gantt style) + the agenda
/// of the selected day. Replaces the hourly grid, which is meaningless for
/// whole-day work spans.
class _SpanWeekBody extends StatelessWidget {
  const _SpanWeekBody({
    required this.weekStart,
    required this.selectedDate,
    required this.today,
    required this.spans,
    required this.eventsForDay,
    required this.onDayTap,
    required this.onEventTap,
  });
  final DateTime weekStart;
  final DateTime selectedDate;
  final DateTime today;
  final List<CalEvent> spans;
  final List<CalEvent> Function(DateTime) eventsForDay;
  final ValueChanged<DateTime> onDayTap;
  final ValueChanged<CalEvent> onEventTap;

  static const double _laneH = 22;

  @override
  Widget build(BuildContext context) {
    final ws = DateTime(weekStart.year, weekStart.month, weekStart.day);
    final days = List.generate(
      7,
      (i) => DateTime(ws.year, ws.month, ws.day + i),
    );
    final placements = SpanLanes.layout<CalEvent>(
      weekStart: ws,
      items: spans,
      startOf: (e) => e.start,
      endOf: (e) => e.end,
    );
    final lanes = placements.isEmpty
        ? 0
        : placements.map((p) => p.lane).reduce((a, b) => a > b ? a : b) + 1;
    final selectedInWeek = days.any((d) => _isSameDay(d, selectedDate));
    final agendaDay = selectedInWeek ? selectedDate : days.first;

    return Column(
      children: [
        Container(
          color: AppColors.surfaceContainerLowest,
          child: Row(
            children: days.map((d) {
              final isToday = _isSameDay(d, today);
              final isSel = _isSameDay(d, agendaDay);
              return Expanded(
                child: GestureDetector(
                  onTap: () => onDayTap(d),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    decoration: BoxDecoration(
                      border: Border(
                        bottom: BorderSide(
                          color: isSel
                              ? AppColors.primary
                              : AppColors.outlineVariant,
                          width: isSel ? 2 : 0.5,
                        ),
                      ),
                    ),
                    child: Column(
                      children: [
                        Text(
                          _dayShort[d.weekday - 1].toUpperCase(),
                          style: AppTextStyles.labelCaps.copyWith(
                            color: isToday
                                ? AppColors.goldDark
                                : AppColors.onSurfaceVariant,
                            fontSize: 10,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Container(
                          width: 28,
                          height: 28,
                          decoration: BoxDecoration(
                            color: isToday
                                ? AppColors.goldDark
                                : Colors.transparent,
                            shape: BoxShape.circle,
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            '${d.day}',
                            style: AppTextStyles.bodyMd.copyWith(
                              fontWeight: FontWeight.w700,
                              color: isToday
                                  ? AppColors.onPrimary
                                  : AppColors.onSurface,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ),
        Container(
          color: AppColors.surfaceContainerLowest,
          constraints: const BoxConstraints(maxHeight: 240),
          child: lanes == 0
              ? Padding(
                  padding: const EdgeInsets.all(16),
                  child: Center(
                    child: Text(
                      'No task work this week',
                      style: AppTextStyles.bodySm.copyWith(
                        color: AppColors.onSurfaceVariant,
                      ),
                    ),
                  ),
                )
              : SingleChildScrollView(
                  child: LayoutBuilder(
                    builder: (context, box) {
                      final cw = box.maxWidth / 7;
                      return SizedBox(
                        height: lanes * _laneH + 8,
                        child: Stack(
                          children: [
                            // Day column guides.
                            Row(
                              children: List.generate(
                                7,
                                (i) => Expanded(
                                  child: Container(
                                    decoration: BoxDecoration(
                                      color: i >= 5
                                          ? AppColors.surface.withValues(
                                              alpha: 0.5,
                                            )
                                          : Colors.transparent,
                                      border: Border(
                                        right: BorderSide(
                                          color: AppColors.outlineVariant,
                                          width: 0.5,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            for (final p in placements)
                              Positioned(
                                top: 4 + p.lane * _laneH,
                                left: p.startCol * cw + 2,
                                width: (p.endCol - p.startCol + 1) * cw - 4,
                                height: _laneH - 4,
                                child: _SpanBar(
                                  event: p.item,
                                  roundLeft: !p.continuesLeft,
                                  roundRight: !p.continuesRight,
                                  fontSize: 11,
                                  onTap: () => onEventTap(p.item),
                                ),
                              ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
        ),
        Container(height: 1, color: AppColors.outlineVariant),
        Expanded(
          child: _AgendaForDay(
            day: agendaDay,
            events: eventsForDay(agendaDay),
            onEventTap: onEventTap,
          ),
        ),
      ],
    );
  }
}

// ── Week body ──────────────────────────────────────────────────────────────────
class _WeekBody extends StatefulWidget {
  const _WeekBody({
    required this.weekStart,
    required this.selectedDate,
    required this.today,
    required this.eventsForDay,
    required this.onDayTap,
    required this.onEventTap,
  });
  final DateTime weekStart;
  final DateTime selectedDate;
  final DateTime today;
  final List<CalEvent> Function(DateTime) eventsForDay;
  final ValueChanged<DateTime> onDayTap;
  final ValueChanged<CalEvent> onEventTap;

  @override
  State<_WeekBody> createState() => _WeekBodyState();
}

class _WeekBodyState extends State<_WeekBody> {
  static const _startHour = 7;
  static const _endHour = 22;
  static const _rowH = 56.0;
  static const _timeColW = 52.0;

  late final ScrollController _scrollCtrl;

  @override
  void initState() {
    super.initState();
    final nowH = DateTime.now().hour.clamp(_startHour, _endHour);
    final initialOffset = ((nowH - _startHour) * _rowH - 100).clamp(
      0.0,
      double.infinity,
    );
    _scrollCtrl = ScrollController(initialScrollOffset: initialOffset);
  }

  @override
  void dispose() {
    _scrollCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final days = List.generate(
      7,
      (i) => widget.weekStart.add(Duration(days: i)),
    );
    final hours = List.generate(
      _endHour - _startHour + 1,
      (i) => _startHour + i,
    );
    final gridH = hours.length * _rowH;

    return Column(
      children: [
        Container(
          color: AppColors.surfaceContainerLowest,
          child: Row(
            children: [
              SizedBox(width: _timeColW),
              ...days.map((d) {
                final isToday = _isSameDay(d, widget.today);
                final isSelected = _isSameDay(d, widget.selectedDate);
                return Expanded(
                  child: GestureDetector(
                    onTap: () => widget.onDayTap(d),
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      decoration: BoxDecoration(
                        border: Border(
                          bottom: BorderSide(
                            color: isSelected
                                ? AppColors.primary
                                : AppColors.outlineVariant,
                            width: isSelected ? 2 : 0.5,
                          ),
                        ),
                      ),
                      child: Column(
                        children: [
                          Text(
                            _dayShort[d.weekday - 1].toUpperCase(),
                            style: AppTextStyles.labelCaps.copyWith(
                              color: isToday
                                  ? AppColors.goldDark
                                  : AppColors.onSurfaceVariant,
                              fontSize: 10,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Container(
                            width: 30,
                            height: 30,
                            decoration: BoxDecoration(
                              color: isToday
                                  ? AppColors.goldDark
                                  : Colors.transparent,
                              shape: BoxShape.circle,
                            ),
                            alignment: Alignment.center,
                            child: Text(
                              '${d.day}',
                              style: AppTextStyles.bodyMd.copyWith(
                                fontWeight: FontWeight.w700,
                                color: isToday
                                    ? AppColors.onPrimary
                                    : AppColors.onSurface,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }),
            ],
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            controller: _scrollCtrl,
            child: SizedBox(
              height: gridH + 1,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: _timeColW,
                    child: Stack(
                      children: hours.map((h) {
                        final top = (h - _startHour) * _rowH;
                        return Positioned(
                          top: top - 8,
                          left: 0,
                          right: 0,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            child: Text(
                              '${h.toString().padLeft(2, '0')}:00',
                              style: AppTextStyles.dataSm.copyWith(
                                fontSize: 10,
                              ),
                              textAlign: TextAlign.right,
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                  ...List.generate(days.length, (colIdx) {
                    final day = days[colIdx];
                    final dayEvents = widget.eventsForDay(day);
                    final isWeekend = day.weekday >= 6;
                    return Expanded(
                      child: Stack(
                        children: [
                          Column(
                            children: hours
                                .map(
                                  (_) => Container(
                                    height: _rowH,
                                    decoration: BoxDecoration(
                                      color: isWeekend
                                          ? AppColors.surface.withValues(
                                              alpha: 0.4,
                                            )
                                          : Colors.transparent,
                                      border: Border(
                                        right: BorderSide(
                                          color: AppColors.outlineVariant,
                                          width: 0.5,
                                        ),
                                        bottom: BorderSide(
                                          color: AppColors.outlineVariant,
                                          width: 0.5,
                                        ),
                                      ),
                                    ),
                                  ),
                                )
                                .toList(),
                          ),
                          if (_isSameDay(day, widget.today))
                            _CurrentTimeLine(
                              startHour: _startHour,
                              rowH: _rowH,
                            ),
                          ...dayEvents.where((e) => !e.isAllDay).map((e) {
                            final topFrac =
                                (e.start.hour + e.start.minute / 60.0) -
                                _startHour;
                            final durH =
                                (e.end.difference(e.start).inMinutes / 60.0)
                                    .clamp(0.5, 24.0);
                            final top = topFrac * _rowH;
                            final height = durH * _rowH - 3;
                            return Positioned(
                              top: top,
                              left: 2,
                              right: 2,
                              height: height,
                              child: GestureDetector(
                                onTap: () => widget.onEventTap(e),
                                child: _TimeGridEvent(event: e),
                              ),
                            );
                          }),
                        ],
                      ),
                    );
                  }),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

// ── Day body ───────────────────────────────────────────────────────────────────
class _DayBody extends StatefulWidget {
  const _DayBody({
    required this.day,
    required this.today,
    required this.eventsForDay,
    required this.onEventTap,
  });
  final DateTime day;
  final DateTime today;
  final List<CalEvent> Function(DateTime) eventsForDay;
  final ValueChanged<CalEvent> onEventTap;

  @override
  State<_DayBody> createState() => _DayBodyState();
}

class _DayBodyState extends State<_DayBody> {
  static const _startHour = 7;
  static const _endHour = 22;
  static const _rowH = 64.0;
  static const _timeColW = 56.0;

  late final ScrollController _scrollCtrl;

  @override
  void initState() {
    super.initState();
    final nowH = DateTime.now().hour.clamp(_startHour, _endHour);
    final initialOffset = ((nowH - _startHour) * _rowH - 120).clamp(
      0.0,
      double.infinity,
    );
    _scrollCtrl = ScrollController(initialScrollOffset: initialOffset);
  }

  @override
  void dispose() {
    _scrollCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final hours = List.generate(
      _endHour - _startHour + 1,
      (i) => _startHour + i,
    );
    final dayEvents = widget
        .eventsForDay(widget.day)
        .where((e) => !e.isAllDay)
        .toList();
    final allDayEvents = widget
        .eventsForDay(widget.day)
        .where((e) => e.isAllDay)
        .toList();
    final gridH = hours.length * _rowH;
    final isToday = _isSameDay(widget.day, widget.today);

    return Column(
      children: [
        if (allDayEvents.isNotEmpty)
          Container(
            color: AppColors.surfaceContainerLowest,
            padding: const EdgeInsets.all(8),
            child: Row(
              children: [
                SizedBox(
                  width: _timeColW,
                  child: Text('All day', style: AppTextStyles.dataSm),
                ),
                ...allDayEvents.map(
                  (e) => Expanded(
                    child: Container(
                      margin: const EdgeInsets.symmetric(horizontal: 2),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: e.color.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(4),
                        border: Border(
                          left: BorderSide(color: e.color, width: 3),
                        ),
                      ),
                      child: Text(
                        e.title,
                        style: AppTextStyles.bodySm.copyWith(
                          color: e.color,
                          fontSize: 11,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        Expanded(
          child: SingleChildScrollView(
            controller: _scrollCtrl,
            child: SizedBox(
              height: gridH.toDouble(),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: _timeColW,
                    child: Stack(
                      children: hours.map((h) {
                        final top = (h - _startHour) * _rowH;
                        return Positioned(
                          top: top - 8,
                          left: 0,
                          right: 4,
                          child: Text(
                            '${h.toString().padLeft(2, '0')}:00',
                            style: AppTextStyles.dataSm.copyWith(fontSize: 11),
                            textAlign: TextAlign.right,
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                  Expanded(
                    child: Stack(
                      children: [
                        Column(
                          children: hours
                              .map(
                                (_) => Container(
                                  height: _rowH,
                                  decoration: BoxDecoration(
                                    border: Border(
                                      bottom: BorderSide(
                                        color: AppColors.outlineVariant,
                                        width: 0.5,
                                      ),
                                    ),
                                  ),
                                ),
                              )
                              .toList(),
                        ),
                        if (isToday)
                          _CurrentTimeLine(startHour: _startHour, rowH: _rowH),
                        ...dayEvents.map((e) {
                          final topFrac =
                              (e.start.hour + e.start.minute / 60.0) -
                              _startHour;
                          final durH =
                              (e.end.difference(e.start).inMinutes / 60.0)
                                  .clamp(0.5, 24.0);
                          return Positioned(
                            top: topFrac * _rowH,
                            left: 4,
                            right: 4,
                            height: durH * _rowH - 3,
                            child: GestureDetector(
                              onTap: () => widget.onEventTap(e),
                              child: _TimeGridEvent(
                                event: e,
                                showAssignee: true,
                              ),
                            ),
                          );
                        }),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

// ── Time grid event block ──────────────────────────────────────────────────────
class _TimeGridEvent extends StatelessWidget {
  const _TimeGridEvent({required this.event, this.showAssignee = false});
  final CalEvent event;
  final bool showAssignee;

  @override
  Widget build(BuildContext context) {
    final s = event.start;
    final e = event.end;
    String fmt(DateTime d) => AppTime.hm(d);

    return Container(
      padding: const EdgeInsets.fromLTRB(6, 4, 4, 4),
      decoration: BoxDecoration(
        color: event.color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(6),
        border: Border(left: BorderSide(color: event.color, width: 3)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  event.title,
                  style: AppTextStyles.labelMd.copyWith(
                    color: event.color,
                    fontSize: 11,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  '${fmt(s)} – ${fmt(e)}',
                  style: AppTextStyles.dataSm.copyWith(
                    fontSize: 9,
                    color: event.color.withValues(alpha: 0.8),
                  ),
                ),
              ],
            ),
          ),
          if (showAssignee && event.assigneeInitials != null)
            Container(
              width: 20,
              height: 20,
              decoration: BoxDecoration(
                color: event.color.withValues(alpha: 0.2),
                shape: BoxShape.circle,
              ),
              alignment: Alignment.center,
              child: Text(
                event.assigneeInitials!,
                style: AppTextStyles.labelMd.copyWith(
                  fontSize: 8,
                  color: event.color,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// ── Current time indicator ─────────────────────────────────────────────────────
class _CurrentTimeLine extends StatelessWidget {
  const _CurrentTimeLine({required this.startHour, required this.rowH});
  final int startHour;
  final double rowH;

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final top = (now.hour + now.minute / 60.0 - startHour) * rowH;
    return Positioned(
      top: top,
      left: 0,
      right: 0,
      child: Row(
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: const BoxDecoration(
              color: AppColors.error,
              shape: BoxShape.circle,
            ),
          ),
          Expanded(child: Container(height: 1.5, color: AppColors.error)),
        ],
      ),
    );
  }
}

// ── Event detail bottom sheet ──────────────────────────────────────────────────
class _EventDetailSheet extends StatefulWidget {
  const _EventDetailSheet({
    required this.event,
    this.profile,
    this.onEdit,
    this.onDelete,
    this.onEdited,
    this.onStatusChanged,
    this.onDeleted,
  });
  final CalEvent event;
  final ProfileModel? profile;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;
  final ValueChanged<CalEvent>? onEdited;
  final ValueChanged<String>? onStatusChanged;
  final VoidCallback? onDeleted;

  @override
  State<_EventDetailSheet> createState() => _EventDetailSheetState();
}

class _EventDetailSheetState extends State<_EventDetailSheet> {
  late String _status = widget.event.status;
  bool _busy = false;

  CalEvent get _event => widget.event;
  ProfileModel? get _profile => widget.profile;

  String _timeLabel() {
    if (_event.isAllDay) return 'All day';
    String fmt(DateTime d) => AppTime.hm(d);
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return '${months[_event.start.month - 1]} ${_event.start.day}  •  ${fmt(_event.start)} – ${fmt(_event.end)}';
  }

  Future<void> _changeStatus(String status) async {
    if (status == _status || _busy) return;
    setState(() => _busy = true);
    await ClientRepository.updateEventStatus(
      eventId: _event.id,
      status: status,
      changedBy: _profile?.id,
    );
    if (!mounted) return;
    setState(() {
      _status = status;
      _busy = false;
    });
    widget.onStatusChanged?.call(status);
  }

  Future<void> _confirmDelete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete event?'),
        content: Text(
          'This permanently removes "${_event.title}". This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    await ClientRepository.deleteEvent(_event.id);
    if (!mounted) return;
    widget.onDeleted?.call();
    Navigator.pop(context);
  }

  Widget _statusChip(String status) {
    final color = eventStatusColor(status);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Text(
        eventStatusLabel(status),
        style: AppTextStyles.labelMd.copyWith(color: color, fontSize: 11),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final canEdit =
        _profile != null &&
        (_profile!.isAdmin || _profile!.isManager || _profile!.isClient);
    // Status changes and deletion are staff-management actions (not clients).
    final canManage =
        _profile != null && (_profile!.isAdmin || _profile!.isManager);
    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.78,
      ),
      child: SafeArea(
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: AppColors.outlineVariant,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Container(
                      width: 14,
                      height: 14,
                      decoration: BoxDecoration(
                        color: _event.color,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _event.title,
                        style: AppTextStyles.headlineSm,
                      ),
                    ),
                    if (_event.assigneeInitials != null)
                      Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          color: _event.color.withValues(alpha: 0.15),
                          shape: BoxShape.circle,
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          _event.assigneeInitials!,
                          style: AppTextStyles.labelMd.copyWith(
                            color: _event.color,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerLeft,
                  child: _statusChip(_status),
                ),
                // Legacy/unassigned events (no owning department) are visible only
                // to admins in the All-Departments view — never to department
                // users. Flag them so an admin can reassign them.
                if (_profile?.isAdmin == true && _event.teamId == null) ...[
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.statusHigh.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: AppColors.statusHigh.withValues(alpha: 0.4),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.help_outline,
                            size: 13,
                            color: AppColors.statusHigh,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            'No department — not shown in any department calendar',
                            style: AppTextStyles.labelMd.copyWith(
                              color: AppColors.statusHigh,
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                _DetailRow(
                  icon: Icons.access_time_outlined,
                  text: _timeLabel(),
                ),
                if ((_event.description ?? '').trim().isNotEmpty)
                  _DetailRow(
                    icon: Icons.notes_outlined,
                    text: _event.description!.trim(),
                  ),
                if (safeEventLink(_event.link) != null)
                  _EventLinkRow(uri: safeEventLink(_event.link)!),
                if (_event.shootingHours != null)
                  _DetailRow(
                    icon: Icons.videocam_outlined,
                    text: 'Shooting Hours: ${_fmtHours(_event.shootingHours!)}',
                  ),
                if (_event.finalVideoDuration != null)
                  _DetailRow(
                    icon: Icons.movie_outlined,
                    text:
                        'Final Video Duration: ${_fmtHours(_event.finalVideoDuration!)}',
                  ),
                if (_event.roomName != null)
                  _DetailRow(
                    icon: Icons.meeting_room_outlined,
                    text: 'Room: ${_event.roomName}',
                  ),
                if (_event.clientName != null)
                  _DetailRow(
                    icon: Icons.business_outlined,
                    text: _event.clientName!,
                  ),
                if (_event.cost != null && _event.cost! > 0)
                  _DetailRow(
                    icon: Icons.attach_money_outlined,
                    text: 'Cost: ${_event.cost!.toStringAsFixed(2)} EGP',
                  ),
                if (_event.attendeeNames.isNotEmpty)
                  _DetailRow(
                    icon: Icons.group_outlined,
                    text: _event.attendeeNames.join(', '),
                  ),
                if (_event.assigneeInitials != null &&
                    _event.attendeeNames.isEmpty)
                  _DetailRow(
                    icon: Icons.person_outline,
                    text: 'Assigned to ${_event.assigneeInitials}',
                  ),

                // Status selector (staff only).
                if (canManage) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Status',
                    style: AppTextStyles.labelCaps.copyWith(
                      color: AppColors.onSurfaceVariant,
                      fontSize: 10,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final s in kEventStatuses)
                        ChoiceChip(
                          label: Text(eventStatusLabel(s)),
                          selected: _status == s,
                          onSelected: _busy ? null : (_) => _changeStatus(s),
                          labelStyle: AppTextStyles.labelMd.copyWith(
                            fontSize: 11,
                            color: _status == s
                                ? eventStatusColor(s)
                                : AppColors.onSurfaceVariant,
                          ),
                          selectedColor: eventStatusColor(
                            s,
                          ).withValues(alpha: 0.15),
                          backgroundColor: AppColors.surface,
                          side: BorderSide(
                            color: _status == s
                                ? eventStatusColor(s).withValues(alpha: 0.5)
                                : AppColors.outlineVariant,
                          ),
                          showCheckmark: false,
                        ),
                    ],
                  ),
                ],

                const SizedBox(height: 16),
                Row(
                  children: [
                    if (canEdit) ...[
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _busy
                              ? null
                              : () {
                                  Navigator.pop(context);
                                  widget.onEdit?.call();
                                },
                          icon: const Icon(Icons.edit_outlined, size: 16),
                          label: const Text('Edit'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AppColors.onSurface,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                    ],
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close, size: 16),
                        label: const Text('Close'),
                        style: FilledButton.styleFrom(
                          backgroundColor: AppColors.primary,
                        ),
                      ),
                    ),
                  ],
                ),
                // Delete (staff only) — destructive, kept separate below.
                if (canManage) ...[
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: TextButton.icon(
                      onPressed: _busy ? null : _confirmDelete,
                      icon: const Icon(Icons.delete_outline, size: 18),
                      label: const Text('Delete event'),
                      style: TextButton.styleFrom(
                        foregroundColor: AppColors.error,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({required this.icon, required this.text});
  final IconData icon;
  final String text;
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          Icon(icon, size: 18, color: AppColors.onSurfaceVariant),
          const SizedBox(width: 12),
          Expanded(child: Text(text, style: AppTextStyles.bodyMd)),
        ],
      ),
    );
  }
}

// ── Clickable event link row (opens a validated http/https URL externally) ─────
class _EventLinkRow extends StatelessWidget {
  const _EventLinkRow({required this.uri});
  final Uri uri;

  Future<void> _open(BuildContext context) async {
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not open ${uri.toString()}'),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        onTap: () => _open(context),
        borderRadius: BorderRadius.circular(6),
        child: Row(
          children: [
            Icon(Icons.link_outlined, size: 18, color: AppColors.gold),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                uri.toString(),
                style: AppTextStyles.bodyMd.copyWith(
                  color: AppColors.gold,
                  decoration: TextDecoration.underline,
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            Icon(
              Icons.open_in_new,
              size: 16,
              color: AppColors.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }
}

// ── Add event bottom sheet ─────────────────────────────────────────────────────
class _AddEventSheet extends StatefulWidget {
  const _AddEventSheet({
    required this.initialDate,
    required this.profile,
    required this.onCreated,
  });
  final DateTime initialDate;
  final ProfileModel? profile;
  final VoidCallback onCreated;

  @override
  State<_AddEventSheet> createState() => _AddEventSheetState();
}

class _AddEventSheetState extends State<_AddEventSheet> {
  final _titleCtrl = TextEditingController();
  final _descCtrl = TextEditingController();
  final _linkCtrl = TextEditingController();
  final _locationCtrl = TextEditingController();
  // Shared by the Scrollbar + SingleChildScrollView so the scrollbar always
  // has a ScrollPosition (fixes "ScrollController has no ScrollPosition").
  final _scrollCtrl = ScrollController();
  // Chosen START-time reminder offsets (minutes before start). Phase 1.
  final Set<int> _reminderOffsets = {};
  // Dept-scoped attendees (Phase 2A).
  final Set<String> _selectedEmployeeIds = {};

  // Department ownership (events.team_id) is DERIVED from the active workspace —
  // no in-form picker. Admins switch department via the WorkspaceHeaderBar
  // before opening this form; managers/employees are bound to their own team.
  String? _teamId; // owning department team; null = no active department
  Department? _dept;
  bool _isAdmin = false;

  List<ClientModel> _clients = [];
  ClientModel? _selectedClient;
  // client_type filter for the active workspace (department-scoped clients).
  String? _clientFilter;

  bool _loadingClients = true;
  bool _saving = false;

  late DateTime _startTime;
  late DateTime _endTime;

  @override
  void initState() {
    super.initState();
    final d = widget.initialDate;
    _startTime = DateTime(d.year, d.month, d.day, 10);
    _endTime = DateTime(d.year, d.month, d.day, 11);
    _resolveTeam();
    _fetchClients();
  }

  Future<void> _pickDate(bool isStart) async {
    final base = isStart ? _startTime : _endTime;
    final picked = await showDatePicker(
      context: context,
      initialDate: base,
      firstDate: DateTime(base.year - 1),
      lastDate: DateTime(base.year + 2),
    );
    if (picked == null) return;
    setState(() {
      if (isStart) {
        _startTime = DateTime(
          picked.year,
          picked.month,
          picked.day,
          _startTime.hour,
          _startTime.minute,
        );
        // Keep end on/after start.
        if (_endTime.isBefore(_startTime)) {
          _endTime = _startTime.add(const Duration(hours: 1));
        }
      } else {
        _endTime = DateTime(
          picked.year,
          picked.month,
          picked.day,
          _endTime.hour,
          _endTime.minute,
        );
      }
    });
  }

  /// Derive the owning department/team from the ACTIVE workspace (never an
  /// in-form picker). Admins get the active department (null = All Departments,
  /// which blocks save); managers/employees get their own verified team. RLS is
  /// the real boundary: a scoped user cannot push another team_id.
  void _resolveTeam() {
    final profile = widget.profile;
    _isAdmin = profile?.isAdmin == true;
    final scope = context.read<WorkspaceScopeNotifier>();
    _teamId = CalendarAttendeeScope.ownerTeamId(
      isAdmin: _isAdmin,
      activeDeptTeamId: scope.activeDepartmentTeamId,
      profileTeamId: profile?.teamId,
    );
    _dept = _teamId == null ? null : scope.state.departmentForTeamId(_teamId);
    _clientFilter = scope.activeClientTypeFilter;
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _descCtrl.dispose();
    _linkCtrl.dispose();
    _locationCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  /// Clients are scoped to the active department (client_type), the same source
  /// of truth as the Clients module; RLS is the real boundary.
  Future<void> _fetchClients() async {
    final list = await ClientRepository.fetchClients(clientType: _clientFilter);
    if (mounted) {
      setState(() {
        _clients = list;
        _loadingClients = false;
      });
    }
  }

  Future<void> _pickTime(bool isStart) async {
    final initial = TimeOfDay.fromDateTime(isStart ? _startTime : _endTime);
    final picked = await showTimePicker(context: context, initialTime: initial);
    if (picked == null) return;
    setState(() {
      if (isStart) {
        _startTime = DateTime(
          _startTime.year,
          _startTime.month,
          _startTime.day,
          picked.hour,
          picked.minute,
        );
      } else {
        _endTime = DateTime(
          _endTime.year,
          _endTime.month,
          _endTime.day,
          picked.hour,
          picked.minute,
        );
      }
    });
  }

  String _fmt(DateTime d) => AppTime.hm(d);

  Future<void> _save() async {
    final title = _titleCtrl.text.trim();
    if (title.isEmpty) {
      _showMessage('Event title is required.');
      return;
    }

    final profile = widget.profile;
    // Department/team is derived from the active workspace (see [_resolveTeam]).
    final String? teamId = _teamId;

    // A specific department is required — never create an orphaned team_id=null
    // event. Admins in "All Departments" must pick one in the top bar first.
    if (teamId == null) {
      _showMessage(
        _isAdmin
            ? 'Pick a department in the top bar before creating an event.'
            : 'Your account has no department, so you cannot create events.',
      );
      return;
    }

    if (!_endTime.isAfter(_startTime)) {
      _showMessage('End time must be after the start time.');
      return;
    }

    // Validate the optional link up front — reject anything that is not a safe
    // http/https URL instead of saving an unopenable value.
    final linkText = _linkCtrl.text.trim();
    if (linkText.isNotEmpty && safeEventLink(linkText) == null) {
      _showMessage('Enter a valid http(s) link, or leave it empty.');
      return;
    }

    setState(() => _saving = true);

    try {
      final locationText = _locationCtrl.text.trim();
      final newId = await ClientRepository.createEvent(
        title: title,
        start: _startTime,
        end: _endTime,
        clientId: _selectedClient?.id,
        description: _descCtrl.text.trim().isEmpty
            ? null
            : _descCtrl.text.trim(),
        link: linkText.isEmpty ? null : linkText,
        location: locationText.isEmpty ? null : locationText,
        createdBy: profile?.id ?? '',
        teamId: teamId,
        attendeeIds: _selectedEmployeeIds.toList(),
      );
      if (newId != null && _reminderOffsets.isNotEmpty) {
        final remErr = await ClientRepository.setStartReminderOffsets(
          newId,
          StartReminderOffsets.normalize(_reminderOffsets),
        );
        if (remErr != null && mounted) _showMessage(remErr);
      }
    } on BookingConflictException catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        _showMessage(e.message);
      }
      return;
    }

    if (mounted) {
      Navigator.pop(context);
      widget.onCreated();
    }
  }

  void _showMessage(String text) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text), backgroundColor: AppColors.error),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.72,
      ),
      child: Padding(
        padding: EdgeInsets.only(
          left: 24,
          right: 24,
          top: 24,
          bottom: MediaQuery.of(context).viewInsets.bottom + 32,
        ),
        child: Scrollbar(
          controller: _scrollCtrl,
          thumbVisibility: true,
          child: SingleChildScrollView(
            controller: _scrollCtrl,
            physics: const AlwaysScrollableScrollPhysics(),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.outlineVariant,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(height: 20),
                Text('New Meeting / Event', style: AppTextStyles.headlineSm),
                const SizedBox(height: 16),

                TextField(
                  controller: _titleCtrl,
                  decoration: InputDecoration(
                    labelText: 'Event title *',
                    prefixIcon: const Icon(Icons.title, size: 20),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
                const SizedBox(height: 12),

                // Read-only department context (derived from the active
                // workspace). No picker — admins switch department in the top
                // bar before opening this form.
                _DeptContextChip(
                  label: _dept?.label,
                  isAdmin: _isAdmin,
                  isStudio: _dept == Department.studio,
                ),
                const SizedBox(height: 12),

                // Start / End dates — multi-day events supported.
                Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        onTap: () => _pickDate(true),
                        child: InputDecorator(
                          decoration: InputDecoration(
                            labelText: 'Start date',
                            prefixIcon: const Icon(Icons.event, size: 18),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                          ),
                          child: Text(
                            _fmtDate(_startTime),
                            style: AppTextStyles.bodyMd,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: InkWell(
                        onTap: () => _pickDate(false),
                        child: InputDecorator(
                          decoration: InputDecoration(
                            labelText: 'End date',
                            prefixIcon: const Icon(
                              Icons.event_outlined,
                              size: 18,
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                          ),
                          child: Text(
                            _fmtDate(_endTime),
                            style: AppTextStyles.bodyMd,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),

                Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        onTap: () => _pickTime(true),
                        child: InputDecorator(
                          decoration: InputDecoration(
                            labelText: 'Start time',
                            prefixIcon: const Icon(Icons.access_time, size: 18),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                          ),
                          child: Text(
                            _fmt(_startTime),
                            style: AppTextStyles.bodyMd,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: InkWell(
                        onTap: () => _pickTime(false),
                        child: InputDecorator(
                          decoration: InputDecoration(
                            labelText: 'End time',
                            prefixIcon: const Icon(
                              Icons.access_time_filled,
                              size: 18,
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                          ),
                          child: Text(
                            _fmt(_endTime),
                            style: AppTextStyles.bodyMd,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),

                if (_loadingClients)
                  const LinearProgressIndicator()
                else if (_clients.isEmpty)
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.surface,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: AppColors.outlineVariant),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.info_outline,
                          size: 18,
                          color: AppColors.onSurfaceVariant,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'No clients — an admin must create clients first.',
                            style: AppTextStyles.bodySm.copyWith(
                              color: AppColors.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                  )
                else
                  DropdownButtonFormField<ClientModel>(
                    initialValue: _selectedClient,
                    dropdownColor: AppColors.surfaceContainerLowest,
                    decoration: InputDecoration(
                      labelText: 'Client (optional)',
                      prefixIcon: const Icon(Icons.business_outlined, size: 20),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                    items: [
                      DropdownMenuItem(
                        value: null,
                        child: Text(
                          '— No client —',
                          style: AppTextStyles.bodyMd,
                        ),
                      ),
                      ..._clients.map(
                        (c) => DropdownMenuItem(
                          value: c,
                          child: Text(
                            c.companyName,
                            style: AppTextStyles.bodyMd,
                          ),
                        ),
                      ),
                    ],
                    onChanged: (v) => setState(() => _selectedClient = v),
                  ),
                const SizedBox(height: 12),

                TextField(
                  controller: _descCtrl,
                  maxLines: 3,
                  decoration: InputDecoration(
                    labelText: 'Description (optional)',
                    alignLabelWithHint: true,
                    prefixIcon: const Icon(Icons.notes_outlined, size: 20),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
                const SizedBox(height: 12),

                TextField(
                  controller: _linkCtrl,
                  keyboardType: TextInputType.url,
                  decoration: InputDecoration(
                    labelText: 'Link (optional)',
                    hintText: 'https://…',
                    prefixIcon: const Icon(Icons.link_outlined, size: 20),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
                const SizedBox(height: 12),

                TextField(
                  controller: _locationCtrl,
                  decoration: InputDecoration(
                    labelText: 'Location (optional)',
                    prefixIcon: const Icon(Icons.place_outlined, size: 20),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
                const SizedBox(height: 12),

                _ReminderOffsetPicker(
                  selected: _reminderOffsets,
                  onChanged: (s) => setState(() {
                    _reminderOffsets
                      ..clear()
                      ..addAll(s);
                  }),
                ),

                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: _saving ? null : _save,
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      foregroundColor: AppColors.onPrimary,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                    child: _saving
                        ? CircularProgressIndicator(
                            strokeWidth: 2,
                            color: AppColors.onPrimary,
                          )
                        : Text(
                            'Create event',
                            style: TextStyle(
                              color: AppColors.onPrimary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ── Edit event bottom sheet (manager & client only) ────────────────────────────
class _EditEventSheet extends StatefulWidget {
  const _EditEventSheet({
    required this.event,
    required this.createdBy,
    this.onDelete,
    required this.onUpdated,
  });
  final CalEvent event;
  final String createdBy;
  final VoidCallback? onDelete;
  final ValueChanged<CalEvent> onUpdated;

  @override
  State<_EditEventSheet> createState() => _EditEventSheetState();
}

class _EditEventSheetState extends State<_EditEventSheet> {
  late final TextEditingController _titleCtrl;
  late final TextEditingController _descCtrl;
  late final TextEditingController _linkCtrl;
  late final TextEditingController _locationCtrl;
  // Shared by the Scrollbar + SingleChildScrollView (see _AddEventSheetState).
  final _scrollCtrl = ScrollController();
  // Dept-scoped attendees (Phase 2A), preloaded from the event.
  final Set<String> _selectedEmployeeIds = {};

  List<ClientModel> _clients = [];
  ClientModel? _selectedClient;
  // Clients scoped to THIS EVENT's department (client_type), not the active
  // workspace — editing another department's event still shows its own clients.
  String? _clientFilter;

  bool _loadingClients = true;
  bool _saving = false;
  // Chosen START-time reminder offsets, loaded from the event. Phase 1.
  final Set<int> _reminderOffsets = {};
  bool _loadingReminders = true;
  bool _reminderLoadFailed = false;

  late DateTime _startTime;
  late DateTime _endTime;

  @override
  void initState() {
    super.initState();
    final e = widget.event;
    _titleCtrl = TextEditingController(text: e.title);
    _descCtrl = TextEditingController(text: e.description ?? '');
    _linkCtrl = TextEditingController(text: e.link ?? '');
    _locationCtrl = TextEditingController(text: e.roomName ?? '');
    _startTime = e.start;
    _endTime = e.end;
    _selectedEmployeeIds.addAll(e.attendeeIds);
    _loadReminders();
    // Resolve the event's own department client_type filter from its team_id.
    final scope = context.read<WorkspaceScopeNotifier>();
    final dept = scope.state.departmentForTeamId(e.teamId);
    _clientFilter = dept == null
        ? null
        : scope.state.teamFor(dept)?.department?.toLowerCase();
    _fetchClients();
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _descCtrl.dispose();
    _linkCtrl.dispose();
    _locationCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickDate(bool isStart) async {
    final base = isStart ? _startTime : _endTime;
    final picked = await showDatePicker(
      context: context,
      initialDate: base,
      firstDate: DateTime(base.year - 2),
      lastDate: DateTime(base.year + 2),
    );
    if (picked == null) return;
    setState(() {
      if (isStart) {
        _startTime = DateTime(
          picked.year,
          picked.month,
          picked.day,
          _startTime.hour,
          _startTime.minute,
        );
        if (_endTime.isBefore(_startTime)) {
          _endTime = _startTime.add(const Duration(hours: 1));
        }
      } else {
        _endTime = DateTime(
          picked.year,
          picked.month,
          picked.day,
          _endTime.hour,
          _endTime.minute,
        );
      }
    });
  }

  /// Load this event's start-reminder offsets. Distinguishes a real empty list
  /// from a read failure so the UI never shows "no reminders" wrongly, and the
  /// save never overwrites existing settings from an unknown state.
  Future<void> _loadReminders() async {
    if (mounted) setState(() => _loadingReminders = true);
    final res = await ClientRepository.fetchStartReminderOffsets(
      widget.event.id,
    );
    if (!mounted) return;
    setState(() {
      _loadingReminders = false;
      _reminderLoadFailed = !res.ok;
      if (res.ok) {
        _reminderOffsets
          ..clear()
          ..addAll(res.offsets!);
      }
    });
  }

  Future<void> _fetchClients() async {
    final list = await ClientRepository.fetchClients(clientType: _clientFilter);
    if (!mounted) return;
    setState(() {
      _clients = list;
      _loadingClients = false;
      if (widget.event.clientId != null) {
        try {
          _selectedClient = list.firstWhere(
            (c) => c.id == widget.event.clientId,
          );
        } catch (_) {
          _selectedClient = null;
        }
      }
    });
  }

  Future<void> _pickTime(bool isStart) async {
    final initial = TimeOfDay.fromDateTime(isStart ? _startTime : _endTime);
    final picked = await showTimePicker(context: context, initialTime: initial);
    if (picked == null) return;
    setState(() {
      if (isStart) {
        _startTime = DateTime(
          _startTime.year,
          _startTime.month,
          _startTime.day,
          picked.hour,
          picked.minute,
        );
      } else {
        _endTime = DateTime(
          _endTime.year,
          _endTime.month,
          _endTime.day,
          picked.hour,
          picked.minute,
        );
      }
    });
  }

  String _fmt(DateTime d) => AppTime.hm(d);

  Future<void> _save() async {
    final title = _titleCtrl.text.trim();
    if (title.isEmpty) {
      _showMessage('Event title is required.');
      return;
    }
    if (!_endTime.isAfter(_startTime)) {
      _showMessage('End time must be after the start time.');
      return;
    }
    final linkText = _linkCtrl.text.trim();
    if (linkText.isNotEmpty && safeEventLink(linkText) == null) {
      _showMessage('Enter a valid http(s) link, or leave it empty.');
      return;
    }
    setState(() => _saving = true);

    final description = _descCtrl.text.trim().isEmpty
        ? null
        : _descCtrl.text.trim();
    final link = linkText.isEmpty ? null : linkText;

    try {
      // Only the supported fields are updated; legacy data (cost, room,
      // shooting/final, attendees) is preserved server-side.
      await ClientRepository.updateEvent(
        eventId: widget.event.id,
        title: title,
        start: _startTime,
        end: _endTime,
        clientId: _selectedClient?.id,
        description: description,
        link: link,
        location: _locationCtrl.text.trim().isEmpty
            ? null
            : _locationCtrl.text.trim(),
        attendeeIds: _selectedEmployeeIds.toList(),
      );
      // Only persist reminders when we actually loaded the current ones. If the
      // load failed (or is still running), leave the event's reminders UNCHANGED
      // rather than overwriting an unknown state.
      if (!_reminderLoadFailed && !_loadingReminders) {
        final remErr = await ClientRepository.setStartReminderOffsets(
          widget.event.id,
          StartReminderOffsets.normalize(_reminderOffsets),
        );
        if (remErr != null && mounted) _showMessage(remErr);
      } else if (_reminderLoadFailed && mounted) {
        _showMessage('Reminders were not changed (they could not be loaded).');
      }
    } on BookingConflictException catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        _showMessage(e.message);
      }
      return;
    }

    // Keep legacy fields on the in-memory event so the detail view still shows
    // any historical cost/room/attendees for this record.
    final e = widget.event;
    final updated = CalEvent(
      id: e.id,
      title: title,
      start: _startTime,
      end: _endTime,
      color: _selectedClient != null
          ? const Color(0xFFBA1A1A)
          : AppColors.primary,
      isAllDay: e.isAllDay,
      assigneeInitials: e.assigneeInitials,
      clientId: _selectedClient?.id,
      clientName: _selectedClient?.companyName,
      description: description,
      link: link,
      cost: e.cost,
      attendeeNames: e.attendeeNames,
      attendeeIds: e.attendeeIds,
      roomName: e.roomName,
      status: e.status,
      shootingHours: e.shootingHours,
      finalVideoDuration: e.finalVideoDuration,
      teamId: e.teamId,
    );

    if (mounted) {
      Navigator.pop(context);
      widget.onUpdated(updated);
    }
  }

  void _showMessage(String text) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text), backgroundColor: AppColors.error),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.72,
      ),
      child: Padding(
        padding: EdgeInsets.only(
          left: 24,
          right: 24,
          top: 24,
          bottom: MediaQuery.of(context).viewInsets.bottom + 32,
        ),
        child: Scrollbar(
          controller: _scrollCtrl,
          thumbVisibility: true,
          child: SingleChildScrollView(
            controller: _scrollCtrl,
            physics: const AlwaysScrollableScrollPhysics(),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.outlineVariant,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(height: 20),
                Text('Edit Meeting / Event', style: AppTextStyles.headlineSm),
                const SizedBox(height: 16),

                TextField(
                  controller: _titleCtrl,
                  decoration: InputDecoration(
                    labelText: 'Event title *',
                    prefixIcon: const Icon(Icons.title, size: 20),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
                const SizedBox(height: 12),

                Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        onTap: () => _pickTime(true),
                        child: InputDecorator(
                          decoration: InputDecoration(
                            labelText: 'Start time',
                            prefixIcon: const Icon(Icons.access_time, size: 18),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                          ),
                          child: Text(
                            _fmt(_startTime),
                            style: AppTextStyles.bodyMd,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: InkWell(
                        onTap: () => _pickTime(false),
                        child: InputDecorator(
                          decoration: InputDecoration(
                            labelText: 'End time',
                            prefixIcon: const Icon(
                              Icons.access_time_filled,
                              size: 18,
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                          ),
                          child: Text(
                            _fmt(_endTime),
                            style: AppTextStyles.bodyMd,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),

                if (_loadingClients)
                  const LinearProgressIndicator()
                else if (_clients.isNotEmpty)
                  DropdownButtonFormField<ClientModel>(
                    initialValue: _selectedClient,
                    dropdownColor: AppColors.surfaceContainerLowest,
                    decoration: InputDecoration(
                      labelText: 'Client (optional)',
                      prefixIcon: const Icon(Icons.business_outlined, size: 20),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                    items: [
                      DropdownMenuItem(
                        value: null,
                        child: Text(
                          '— No client —',
                          style: AppTextStyles.bodyMd,
                        ),
                      ),
                      ..._clients.map(
                        (c) => DropdownMenuItem(
                          value: c,
                          child: Text(
                            c.companyName,
                            style: AppTextStyles.bodyMd,
                          ),
                        ),
                      ),
                    ],
                    onChanged: (v) => setState(() => _selectedClient = v),
                  ),
                const SizedBox(height: 12),

                TextField(
                  controller: _descCtrl,
                  maxLines: 3,
                  decoration: InputDecoration(
                    labelText: 'Description (optional)',
                    alignLabelWithHint: true,
                    prefixIcon: const Icon(Icons.notes_outlined, size: 20),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
                const SizedBox(height: 12),

                TextField(
                  controller: _linkCtrl,
                  keyboardType: TextInputType.url,
                  decoration: InputDecoration(
                    labelText: 'Link (optional)',
                    hintText: 'https://…',
                    prefixIcon: const Icon(Icons.link_outlined, size: 20),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
                const SizedBox(height: 12),

                // Start / End dates — multi-day events supported.
                Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        onTap: () => _pickDate(true),
                        child: InputDecorator(
                          decoration: InputDecoration(
                            labelText: 'Start date',
                            prefixIcon: const Icon(Icons.event, size: 18),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                          ),
                          child: Text(
                            _fmtDate(_startTime),
                            style: AppTextStyles.bodyMd,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: InkWell(
                        onTap: () => _pickDate(false),
                        child: InputDecorator(
                          decoration: InputDecoration(
                            labelText: 'End date',
                            prefixIcon: const Icon(
                              Icons.event_outlined,
                              size: 18,
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                          ),
                          child: Text(
                            _fmtDate(_endTime),
                            style: AppTextStyles.bodyMd,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),

                TextField(
                  controller: _locationCtrl,
                  decoration: InputDecoration(
                    labelText: 'Location (optional)',
                    prefixIcon: const Icon(Icons.place_outlined, size: 20),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
                const SizedBox(height: 12),

                _ReminderOffsetPicker(
                  selected: _reminderOffsets,
                  loading: _loadingReminders,
                  failed: _reminderLoadFailed,
                  onRetry: _loadReminders,
                  onChanged: (s) => setState(() {
                    _reminderOffsets
                      ..clear()
                      ..addAll(s);
                  }),
                ),

                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: _saving ? null : _save,
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      foregroundColor: AppColors.onPrimary,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                    child: _saving
                        ? CircularProgressIndicator(
                            strokeWidth: 2,
                            color: AppColors.onPrimary,
                          )
                        : Text(
                            'Save changes',
                            style: TextStyle(
                              color: AppColors.onPrimary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                  ),
                ),
                if (widget.onDelete != null) ...[
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: () {
                        Navigator.pop(context);
                        widget.onDelete?.call();
                      },
                      icon: const Icon(
                        Icons.delete_outline,
                        size: 18,
                        color: AppColors.error,
                      ),
                      label: const Text(
                        'Delete Event',
                        style: TextStyle(color: AppColors.error),
                      ),
                      style: OutlinedButton.styleFrom(
                        side: const BorderSide(color: AppColors.error),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ── Manage Rooms sheet (admin only) ───────────────────────────────────────────
class _ManageRoomsSheet extends StatefulWidget {
  const _ManageRoomsSheet();

  @override
  State<_ManageRoomsSheet> createState() => _ManageRoomsSheetState();
}

class _ManageRoomsSheetState extends State<_ManageRoomsSheet> {
  final _nameCtrl = TextEditingController();
  final _capacityCtrl = TextEditingController();
  List<Map<String, String>> _rooms = []; // [{id, name}]
  bool _loading = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _fetchRooms();
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _capacityCtrl.dispose();
    super.dispose();
  }

  Future<void> _fetchRooms() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await SupabaseService.client
          .from('rooms')
          .select('id, name')
          .order('name');
      if (mounted) {
        setState(() {
          _rooms = (data as List)
              .map(
                (r) => {
                  'id': r['id'].toString(),
                  'name': r['name'] as String? ?? '',
                },
              )
              .toList();
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'Could not load rooms.';
        });
      }
    }
  }

  Future<void> _addRoom() async {
    final name = _nameCtrl.text.trim();
    final capacity = int.tryParse(_capacityCtrl.text.trim());
    if (name.isEmpty || capacity == null || capacity <= 0) {
      setState(() => _error = 'Enter a valid room name and capacity (> 0).');
      return;
    }
    setState(() => _saving = true);
    try {
      await SupabaseService.client.from('rooms').insert({
        'name': name,
        'capacity': capacity,
      });
      _nameCtrl.clear();
      _capacityCtrl.clear();
      await _fetchRooms();
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = 'Failed to add room.';
        });
      }
      return;
    }
    if (mounted) setState(() => _saving = false);
  }

  Future<void> _deleteRoom(String id) async {
    try {
      await SupabaseService.client.from('rooms').delete().eq('id', id);
      await _fetchRooms();
    } catch (_) {
      if (mounted) setState(() => _error = 'Failed to delete room.');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.72,
      ),
      child: Padding(
        padding: EdgeInsets.only(
          left: 24,
          right: 24,
          top: 24,
          bottom: MediaQuery.of(context).viewInsets.bottom + 32,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: AppColors.outlineVariant,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 20),
            Row(
              children: [
                const Icon(Icons.meeting_room_outlined, size: 20),
                const SizedBox(width: 10),
                Text('Manage Meeting Rooms', style: AppTextStyles.headlineSm),
              ],
            ),
            const SizedBox(height: 16),

            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _nameCtrl,
                    decoration: InputDecoration(
                      labelText: 'Room name',
                      hintText: 'e.g. Board Room',
                      prefixIcon: const Icon(
                        Icons.add_circle_outline,
                        size: 20,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                    ),
                    onSubmitted: (_) => _addRoom(),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 90,
                  child: TextField(
                    controller: _capacityCtrl,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: 'Capacity',
                      hintText: '10',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                    ),
                    onSubmitted: (_) => _addRoom(),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _saving ? null : _addRoom,
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 14,
                    ),
                  ),
                  child: _saving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: AppColors.gold,
                          ),
                        )
                      : const Text(
                          'Add',
                          style: TextStyle(color: AppColors.gold),
                        ),
                ),
              ],
            ),

            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: AppTextStyles.bodySm.copyWith(color: AppColors.error),
              ),
            ],

            const SizedBox(height: 16),

            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: CircularProgressIndicator(),
              )
            else if (_rooms.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Text(
                  'No rooms yet. Add one above.',
                  style: AppTextStyles.bodyMd.copyWith(
                    color: AppColors.onSurfaceVariant,
                  ),
                ),
              )
            else
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 280),
                child: ListView.separated(
                  // ignore: deprecated_member_use
                  cacheExtent: 200.0,
                  addRepaintBoundaries: true,
                  itemCount: _rooms.length,
                  separatorBuilder: (_, _) =>
                      Divider(height: 1, color: AppColors.outlineVariant),
                  itemBuilder: (_, i) {
                    final room = _rooms[i];
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        Icons.meeting_room_outlined,
                        size: 20,
                        color: AppColors.onSurfaceVariant,
                      ),
                      title: Text(room['name']!, style: AppTextStyles.bodyMd),
                      trailing: IconButton(
                        icon: const Icon(
                          Icons.delete_outline,
                          size: 20,
                          color: AppColors.error,
                        ),
                        tooltip: 'Delete room',
                        onPressed: () => _deleteRoom(room['id']!),
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Read-only department context shown in the event form (replaces the old
/// Department dropdown). The owning department comes from the active workspace.
class _DeptContextChip extends StatelessWidget {
  const _DeptContextChip({
    required this.label,
    required this.isAdmin,
    required this.isStudio,
  });
  final String? label;
  final bool isAdmin;
  final bool isStudio;

  @override
  Widget build(BuildContext context) {
    if (label == null) {
      // No active department. Admins must pick one in the top bar first.
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: AppColors.error.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: AppColors.error.withValues(alpha: 0.3)),
        ),
        child: Row(
          children: [
            Icon(Icons.info_outline, size: 16, color: AppColors.error),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                isAdmin
                    ? 'Pick a department in the top bar before creating an event.'
                    : 'Your account has no department.',
                style: AppTextStyles.bodySm.copyWith(color: AppColors.error),
              ),
            ),
          ],
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: AppColors.surfaceContainerLowest,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: AppColors.outlineVariant),
          ),
          child: Row(
            children: [
              Icon(Icons.workspaces_outline, size: 18, color: AppColors.gold),
              const SizedBox(width: 8),
              Text('Department: ', style: AppTextStyles.bodySm),
              Text(
                label!,
                style: AppTextStyles.labelMd.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
        if (isStudio)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              'Studio events are room bookings and cannot overlap another booking.',
              style: AppTextStyles.bodySm.copyWith(
                color: AppColors.onSurfaceVariant,
              ),
            ),
          ),
      ],
    );
  }
}

/// Multi-select picker for START-time reminder offsets (Phase 1). Minute values
/// come from StartReminderOffsets.allowed; delivery is server-side.
class _ReminderOffsetPicker extends StatelessWidget {
  const _ReminderOffsetPicker({
    required this.selected,
    required this.onChanged,
    this.loading = false,
    this.failed = false,
    this.onRetry,
  });
  final Set<int> selected;
  final ValueChanged<Set<int>> onChanged;
  final bool loading;
  final bool failed;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final header = Row(
      children: [
        const Icon(Icons.alarm, size: 18, color: AppColors.gold),
        const SizedBox(width: 6),
        Text('Reminders (before start)', style: AppTextStyles.labelMd),
      ],
    );

    if (loading) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          header,
          const SizedBox(height: 8),
          Row(
            children: [
              const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: AppColors.gold,
                ),
              ),
              const SizedBox(width: 8),
              Text('Loading reminders…', style: AppTextStyles.bodySm),
            ],
          ),
        ],
      );
    }

    if (failed) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          header,
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Could not load reminders. They were left unchanged.',
                  style: AppTextStyles.bodySm.copyWith(color: AppColors.error),
                ),
              ),
              TextButton.icon(
                onPressed: onRetry,
                icon: const Icon(Icons.refresh, size: 16),
                label: const Text('Retry'),
              ),
            ],
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        header,
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: StartReminderOffsets.allowed.map((o) {
            final sel = selected.contains(o);
            return FilterChip(
              label: Text(
                StartReminderOffsets.label(o),
                style: AppTextStyles.bodySm,
              ),
              selected: sel,
              onSelected: (v) {
                final next = {...selected};
                if (v) {
                  next.add(o);
                } else {
                  next.remove(o);
                }
                onChanged(next);
              },
              selectedColor: AppColors.primary.withValues(alpha: 0.2),
              checkmarkColor: AppColors.primary,
            );
          }).toList(),
        ),
      ],
    );
  }
}
