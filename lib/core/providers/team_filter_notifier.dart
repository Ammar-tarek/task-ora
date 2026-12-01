// lib/core/providers/team_filter_notifier.dart
// Admin "view by team" state — now a MIRROR of WorkspaceScopeNotifier.
//
// History: this used to be a second, independent copy of "which department is
// the admin in". The two could drift apart (a switch made before teams were
// hydrated, a token refresh resetting only one of them, the task-table chip
// writing only this one), so the header said one department while the data
// showed another. WorkspaceScopeNotifier is now the single source of truth:
//   • this notifier follows the scope automatically;
//   • select()/clear() route the choice THROUGH the scope (by department), so
//     every screen and the header always agree.
// Manager/employee views never use it (they are pinned to their own team).

import 'package:flutter/foundation.dart';
import '../constants/departments.dart';
import '../models/team_model.dart';
import '../repositories/team_repository.dart';
import 'workspace_scope_notifier.dart';

class TeamFilterNotifier extends ChangeNotifier {
  TeamFilterNotifier([this._scope]) {
    _scope?.addListener(_syncFromScope);
    _syncFromScope();
  }

  final WorkspaceScopeNotifier? _scope;
  String? _selectedTeamId;
  List<TeamModel> _teams = [];
  bool _loaded = false;

  String? get selectedTeamId => _selectedTeamId;

  /// Teams an admin can filter by: department workspaces only (the internal
  /// "Admins" team is not a workspace and never scoped any data).
  List<TeamModel> get teams =>
      _teams.where((t) => Departments.fromTeam(t) != null).toList();

  TeamModel? get selectedTeam => _selectedTeamId == null
      ? null
      : _teams.cast<TeamModel?>().firstWhere(
          (t) => t?.id == _selectedTeamId,
          orElse: () => null,
        );

  Future<void> loadTeams() async {
    if (_loaded) return;
    _teams = await TeamRepository.fetchAll(activeOnly: true);
    _loaded = true;
    notifyListeners();
  }

  Future<void> reload() async {
    _loaded = false;
    _teams = await TeamRepository.fetchAll(activeOnly: true);
    _loaded = true;
    notifyListeners();
  }

  /// Select by team → switches the WORKSPACE department (single source of
  /// truth); this notifier then follows via [_syncFromScope].
  void select(String? teamId) {
    final scope = _scope;
    if (scope == null) {
      _set(teamId);
      return;
    }
    if (teamId == null) {
      scope.select(null);
      return;
    }
    Department? dept = scope.state.departmentForTeamId(teamId);
    if (dept == null) {
      for (final t in _teams) {
        if (t.id == teamId) dept = Departments.fromTeam(t);
      }
    }
    if (dept != null) scope.select(dept);
  }

  void clear() => select(null);

  /// Mirror the scope: the selected department's team, or null for
  /// "All Departments" / non-admin. While a department is selected but the
  /// teams are still loading, keep the current value (avoids a flash to All).
  void _syncFromScope() {
    final scope = _scope;
    if (scope == null) return;
    final st = scope.state;
    if (!st.isGlobal || st.selected == null) {
      _set(null);
      return;
    }
    final team = st.teamFor(st.selected!);
    if (team != null) _set(team.id);
  }

  void _set(String? teamId) {
    if (_selectedTeamId == teamId) return;
    _selectedTeamId = teamId;
    notifyListeners();
  }

  @override
  void dispose() {
    _scope?.removeListener(_syncFromScope);
    super.dispose();
  }
}
