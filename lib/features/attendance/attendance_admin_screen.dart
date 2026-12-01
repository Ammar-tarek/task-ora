// lib/features/attendance/attendance_admin_screen.dart
// Admin-only WiFi attendance page (re-enabled 2026-12).
//
//  • Department-separated: follows the workspace department chosen in
//    "Switch Department" (WorkspaceScopeNotifier). "All Departments" lists
//    everyone grouped by department.
//  • Today view: who is in now, check-in / check-out times, hours.
//  • Month view: days present + total / average hours per employee.
//  • Admin controls: WiFi attendance on/off + the company WiFi names.
// Employees never see attendance; managers have no access (router + RLS).

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/auth/auth_notifier.dart';
import '../../core/constants/departments.dart';
import '../../core/l10n/app_strings.dart';
import '../../core/models/team_model.dart';
import '../../core/providers/workspace_scope_notifier.dart';
import '../../core/repositories/attendance_repository.dart';
import '../../core/services/wifi_attendance_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/app_time.dart';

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
const _dayShort = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

String _ymd(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

String _fmtHours(double h) {
  final mins = (h * 60).round();
  final hh = mins ~/ 60;
  final mm = mins % 60;
  if (hh == 0) return '${mm}m';
  return mm == 0 ? '${hh}h' : '${hh}h ${mm}m';
}

enum _Mode { today, month }

class AttendanceAdminScreen extends StatefulWidget {
  const AttendanceAdminScreen({super.key});

  @override
  State<AttendanceAdminScreen> createState() => _AttendanceAdminScreenState();
}

class _AttendanceAdminScreenState extends State<AttendanceAdminScreen> {
  _Mode _mode = _Mode.today;
  DateTime _day = _dateOnly(AppTime.now());
  DateTime _month = DateTime(AppTime.now().year, AppTime.now().month);

  bool _loading = true;
  int _loadSeq = 0;
  List<AttendanceStaff> _staff = [];
  List<AttendanceRecord> _records = [];

  // Settings
  bool? _wifiEnabled;
  List<String> _ssids = [];
  bool _savingSettings = false;

  WorkspaceScopeNotifier? _scope;
  String? _loadedScopeKey;

  static DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _load();
      _loadSettings();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final sc = context.read<WorkspaceScopeNotifier>();
    if (!identical(sc, _scope)) {
      _scope?.removeListener(_onScope);
      _scope = sc..addListener(_onScope);
    }
  }

  @override
  void dispose() {
    _scope?.removeListener(_onScope);
    super.dispose();
  }

  void _onScope() {
    if (!mounted) return;
    if (_scope?.state.scopeKey == _loadedScopeKey) return;
    _load();
  }

  /// null = All Departments; a team id = one department; sentinel = none.
  String? get _teamId => _scope?.taskScopeTeamId;

  Future<void> _load() async {
    final seq = ++_loadSeq;
    _loadedScopeKey = _scope?.state.scopeKey;
    setState(() => _loading = true);
    final staff = await AttendanceRepository.fetchStaff(teamId: _teamId);
    final String from;
    final String to;
    if (_mode == _Mode.today) {
      from = _ymd(_day);
      to = from;
    } else {
      from = _ymd(_month);
      to = _ymd(DateTime(_month.year, _month.month + 1, 0));
    }
    final records = await AttendanceRepository.fetchRange(
      from: from,
      to: to,
      employeeIds: staff.map((s) => s.id).toList(),
    );
    if (!mounted || seq != _loadSeq) return;
    setState(() {
      _staff = staff;
      _records = records;
      _loading = false;
    });
  }

  Future<void> _loadSettings() async {
    final enabled = await WifiAttendanceService.isEnabled();
    final ssids = await WifiAttendanceService.getCompanySsids();
    if (!mounted) return;
    setState(() {
      _wifiEnabled = enabled;
      _ssids = ssids;
    });
  }

  Future<void> _setEnabled(bool v) async {
    final adminId = context.read<AuthNotifier>().profile?.id;
    setState(() => _savingSettings = true);
    try {
      await WifiAttendanceService.setEnabled(v, updatedBy: adminId);
      if (mounted) setState(() => _wifiEnabled = v);
    } catch (e) {
      _toast('Could not save: $e');
    } finally {
      if (mounted) setState(() => _savingSettings = false);
    }
  }

  Future<void> _editSsids() async {
    final ctrl = TextEditingController(text: _ssids.join('\n'));
    final result = await showDialog<List<String>>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surfaceContainerLowest,
        title: const Text('Company WiFi networks'),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'One network name (SSID) per line, exactly as it appears on the '
                'phone. Staff are checked in when connected to any of them.',
                style: AppTextStyles.bodySm.copyWith(
                  color: AppColors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: ctrl,
                minLines: 3,
                maxLines: 6,
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                  hintText: 'Cashback\nCashback-5G',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(
              ctx,
              ctrl.text
                  .split(RegExp(r'[\n,]'))
                  .map((s) => s.trim())
                  .where((s) => s.isNotEmpty)
                  .toSet()
                  .toList(),
            ),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (result == null || !mounted) return;
    final adminId = context.read<AuthNotifier>().profile?.id;
    setState(() => _savingSettings = true);
    try {
      await WifiAttendanceService.setCompanySsids(result, updatedBy: adminId);
      if (mounted) setState(() => _ssids = result);
    } catch (e) {
      _toast('Could not save: $e');
    } finally {
      if (mounted) setState(() => _savingSettings = false);
    }
  }

  void _toast(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  void _setMode(_Mode m) {
    if (m == _mode) return;
    setState(() => _mode = m);
    _load();
  }

  void _shift(int delta) {
    setState(() {
      if (_mode == _Mode.today) {
        _day = DateTime(_day.year, _day.month, _day.day + delta);
      } else {
        _month = DateTime(_month.year, _month.month + delta);
      }
    });
    _load();
  }

  // ── Build ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final scope = context.watch<WorkspaceScopeNotifier>();
    final dept = scope.effectiveDepartment;
    final deptLabel = dept == null ? S.t('All Departments') : S.t(dept.label);

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(S.t('attendance'), style: AppTextStyles.headlineSm),
            Text(
              deptLabel,
              style: AppTextStyles.bodySm.copyWith(
                color: AppColors.onSurfaceVariant,
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: _load,
          ),
        ],
      ),
      body: RefreshIndicator(
        color: AppColors.gold,
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
          children: [
            _settingsCard(),
            const SizedBox(height: 12),
            _modeAndPeriodBar(),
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
            const SizedBox(height: 8),
            if (!_loading || _staff.isNotEmpty)
              ...(_mode == _Mode.today
                  ? _todayContent(scope.state)
                  : _monthContent(scope.state)),
          ],
        ),
      ),
    );
  }

  Widget _settingsCard() {
    final enabled = _wifiEnabled;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
      decoration: BoxDecoration(
        color: AppColors.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.wifi,
                size: 20,
                color: enabled == true
                    ? AppColors.statusDone
                    : AppColors.onSurfaceVariant,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('WiFi attendance', style: AppTextStyles.labelMd),
                    Text(
                      enabled == null
                          ? 'Loading…'
                          : enabled
                          ? 'On — staff are checked in automatically on company WiFi'
                          : 'Off — nothing is recorded',
                      style: AppTextStyles.bodySm.copyWith(
                        color: AppColors.onSurfaceVariant,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              Switch(
                value: enabled ?? false,
                activeThumbColor: AppColors.gold,
                onChanged: (enabled == null || _savingSettings)
                    ? null
                    : _setEnabled,
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: _ssids.isEmpty
                      ? [
                          Text(
                            'No company WiFi set — nobody can be checked in.',
                            style: AppTextStyles.bodySm.copyWith(
                              color: AppColors.error,
                              fontSize: 11,
                            ),
                          ),
                        ]
                      : _ssids
                            .map(
                              (s) => Chip(
                                label: Text(s),
                                avatar: const Icon(
                                  Icons.router_outlined,
                                  size: 14,
                                ),
                                visualDensity: VisualDensity.compact,
                                labelStyle: AppTextStyles.bodySm,
                                backgroundColor: AppColors.surface,
                                side: BorderSide(
                                  color: AppColors.outlineVariant,
                                ),
                              ),
                            )
                            .toList(),
                ),
              ),
              TextButton.icon(
                onPressed: _savingSettings ? null : _editSsids,
                icon: const Icon(Icons.edit_outlined, size: 16),
                label: const Text('Networks'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _modeAndPeriodBar() {
    final label = _mode == _Mode.today
        ? (_day == _dateOnly(AppTime.now())
              ? 'Today · ${_dayShort[_day.weekday - 1]} ${_day.day} ${_monthNames[_day.month - 1].substring(0, 3)}'
              : '${_dayShort[_day.weekday - 1]} ${_day.day} ${_monthNames[_day.month - 1]} ${_day.year}')
        : '${_monthNames[_month.month - 1]} ${_month.year}';
    return Row(
      children: [
        SegmentedButton<_Mode>(
          segments: const [
            ButtonSegment(
              value: _Mode.today,
              label: Text('Day'),
              icon: Icon(Icons.today, size: 16),
            ),
            ButtonSegment(
              value: _Mode.month,
              label: Text('Month'),
              icon: Icon(Icons.calendar_month, size: 16),
            ),
          ],
          selected: {_mode},
          showSelectedIcon: false,
          onSelectionChanged: (s) => _setMode(s.first),
          style: const ButtonStyle(visualDensity: VisualDensity.compact),
        ),
        const Spacer(),
        IconButton(
          visualDensity: VisualDensity.compact,
          icon: const Icon(Icons.chevron_left),
          onPressed: () => _shift(-1),
        ),
        Flexible(
          child: Text(
            label,
            style: AppTextStyles.labelMd,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        IconButton(
          visualDensity: VisualDensity.compact,
          icon: const Icon(Icons.chevron_right),
          onPressed: () => _shift(1),
        ),
      ],
    );
  }

  /// Staff grouped by department when "All Departments" is in view; a single
  /// unnamed group otherwise.
  List<(String?, List<AttendanceStaff>)> _groups(WorkspaceScopeState st) {
    if (_teamId != null) return [(null, _staff)];
    final teamsById = {for (final t in st.allTeams) t.id: t};
    final map = <String, List<AttendanceStaff>>{};
    for (final s in _staff) {
      final TeamModel? team = s.teamId == null ? null : teamsById[s.teamId];
      final name = team == null
          ? 'No department'
          : S.t(Departments.fromTeam(team)?.label ?? team.name);
      map.putIfAbsent(name, () => []).add(s);
    }
    final keys = map.keys.toList()..sort();
    return [for (final k in keys) (k, map[k]!)];
  }

  Widget _groupHeader(String title, String trailing) => Padding(
    padding: const EdgeInsets.only(top: 14, bottom: 6),
    child: Row(
      children: [
        Text(title.toUpperCase(), style: AppTextStyles.labelCaps),
        const Spacer(),
        Text(
          trailing,
          style: AppTextStyles.bodySm.copyWith(
            color: AppColors.onSurfaceVariant,
          ),
        ),
      ],
    ),
  );

  List<Widget> _todayContent(WorkspaceScopeState st) {
    if (_staff.isEmpty) return [_empty('No staff in this department')];
    final byEmp = {for (final r in _records) r.employeeId: r};
    final nowUtc = DateTime.now().toUtc();
    final inNow = _records.where((r) => r.isOpen).length;
    final came = _records.where((r) => r.isCheckedIn).length;

    final out = <Widget>[
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          _pill('$inNow in now', AppColors.statusDone),
          _pill('$came came', AppColors.statusInProgress),
          _pill('${_staff.length - came} not in', AppColors.onSurfaceVariant),
        ],
      ),
    ];
    for (final (title, members) in _groups(st)) {
      final groupCame = members
          .where((m) => byEmp[m.id]?.isCheckedIn == true)
          .length;
      if (title != null) {
        out.add(_groupHeader(title, '$groupCame / ${members.length}'));
      }
      final sorted = [...members]
        ..sort((a, b) {
          int rank(AttendanceStaff s) {
            final r = byEmp[s.id];
            if (r == null || !r.isCheckedIn) return 2;
            return r.isOpen ? 0 : 1;
          }

          final c = rank(a).compareTo(rank(b));
          return c != 0
              ? c
              : a.name.toLowerCase().compareTo(b.name.toLowerCase());
        });
      if (title == null) out.add(const SizedBox(height: 8));
      out.addAll(sorted.map((s) => _dayTile(s, byEmp[s.id], nowUtc)));
    }
    return out;
  }

  Widget _dayTile(AttendanceStaff s, AttendanceRecord? r, DateTime nowUtc) {
    final Color color;
    final String status;
    if (r == null || !r.isCheckedIn) {
      color = AppColors.onSurfaceVariant;
      status = 'Not in';
    } else if (r.isOpen) {
      color = AppColors.statusDone;
      status = 'In since ${AppTime.hm(r.checkIn!)}';
    } else {
      color = AppColors.statusInProgress;
      status = '${AppTime.hm(r.checkIn!)} → ${AppTime.hm(r.checkOut!)}';
    }
    final hours = (r != null && r.isCheckedIn)
        ? _fmtHours(r.hoursAt(nowUtc))
        : null;
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(10),
        border: Border(left: BorderSide(color: color, width: 3)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              s.name,
              style: AppTextStyles.labelMd,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Text(
            status,
            style: AppTextStyles.bodySm.copyWith(
              color: color,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (hours != null) ...[
            const SizedBox(width: 10),
            SizedBox(
              width: 58,
              child: Text(
                hours,
                textAlign: TextAlign.right,
                style: AppTextStyles.dataSm,
              ),
            ),
          ],
        ],
      ),
    );
  }

  List<Widget> _monthContent(WorkspaceScopeState st) {
    if (_staff.isEmpty) return [_empty('No staff in this department')];
    final rows = AttendanceStats.month(_staff, _records);
    final rowById = {for (final r in rows) r.staff.id: r};
    final out = <Widget>[
      Padding(
        padding: const EdgeInsets.only(top: 4, bottom: 2),
        child: Row(
          children: [
            const Expanded(child: SizedBox()),
            _colHead('Days'),
            _colHead('Total'),
            _colHead('Avg/day'),
          ],
        ),
      ),
    ];
    for (final (title, members) in _groups(st)) {
      final groupRows = members.map((m) => rowById[m.id]!).toList()
        ..sort((a, b) {
          final c = b.daysPresent.compareTo(a.daysPresent);
          return c != 0
              ? c
              : a.staff.name.toLowerCase().compareTo(
                  b.staff.name.toLowerCase(),
                );
        });
      if (title != null) {
        final total = groupRows.fold<double>(0, (s, r) => s + r.totalHours);
        out.add(_groupHeader(title, _fmtHours(total)));
      }
      out.addAll(groupRows.map(_monthTile));
    }
    return out;
  }

  Widget _colHead(String t) => SizedBox(
    width: 64,
    child: Text(
      t,
      textAlign: TextAlign.right,
      style: AppTextStyles.labelCaps.copyWith(fontSize: 10),
    ),
  );

  Widget _monthTile(AttendanceMonthRow r) {
    final none = r.daysPresent == 0;
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.outlineVariant),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              r.staff.name,
              style: AppTextStyles.labelMd.copyWith(
                color: none ? AppColors.onSurfaceVariant : AppColors.onSurface,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          _cell('${r.daysPresent}'),
          _cell(none ? '—' : _fmtHours(r.totalHours)),
          _cell(none ? '—' : _fmtHours(r.avgHours)),
        ],
      ),
    );
  }

  Widget _cell(String t) => SizedBox(
    width: 64,
    child: Text(t, textAlign: TextAlign.right, style: AppTextStyles.dataSm),
  );

  Widget _pill(String text, Color c) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    decoration: BoxDecoration(
      color: c.withValues(alpha: 0.1),
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: c.withValues(alpha: 0.4)),
    ),
    child: Text(
      text,
      style: AppTextStyles.bodySm.copyWith(
        color: c,
        fontWeight: FontWeight.w600,
      ),
    ),
  );

  Widget _empty(String msg) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 40),
    child: Center(
      child: Text(
        msg,
        style: AppTextStyles.bodySm.copyWith(color: AppColors.onSurfaceVariant),
      ),
    ),
  );
}
