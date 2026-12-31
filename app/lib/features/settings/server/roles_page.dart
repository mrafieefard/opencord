import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/model/permissions.dart';
import 'package:opencord/core/model/user.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/features/settings/server/role_editor.dart';
import 'package:opencord/features/settings/server/role_list.dart';
import 'package:opencord/features/settings/server/role_rules.dart';
import 'package:opencord/features/settings/settings_dialog.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/widgets/toast.dart';

/// Roles (§8.2): the list on the left, highest first with @everyone pinned
/// at the bottom; the chosen role's name, display options and permissions
/// on the right. The list stays put while the role scrolls past it.
class ServerRolesPage extends ConsumerStatefulWidget {
  const ServerRolesPage({super.key, required this.serverKey});

  final String serverKey;

  @override
  ConsumerState<ServerRolesPage> createState() => _ServerRolesPageState();
}

class _ServerRolesPageState extends ConsumerState<ServerRolesPage>
    with SaveBarChanges {
  int? _selected;
  var _creating = false;

  /// The role just made, while its name is typed in the list.
  int? _naming;

  /// The roles dragged into a new order (highest first), waiting for the
  /// save bar; null when none were.
  List<int>? _order;

  OpencordRepository get _repository => ref.read(repositoryProvider);

  /// Another role's editor, once unsaved changes may go.
  Future<void> _pick(int role) async {
    if (role == _selected) return;
    if (!await confirmLeavingUnsaved(context) || !mounted) return;
    setState(() => _selected = role);
  }

  Future<void> _create() async {
    if (!await confirmLeavingUnsaved(context) || !mounted) return;
    setState(() => _creating = true);
    try {
      final role = await _repository.createRole(
        widget.serverKey,
        name: 'New role',
      );
      if (mounted) {
        setState(() {
          _selected = role.id;
          _naming = role.id;
        });
      }
    } on RepoException catch (error) {
      if (mounted) showOcToast(context, error.message);
    }
    if (mounted) setState(() => _creating = false);
  }

  /// Keeps the name typed for a new role; null or nothing keeps the one it
  /// was made with.
  Future<void> _named(Role role, String? name) async {
    // Once: the field losing focus reports again as it goes.
    if (_naming != role.id) return;
    setState(() => _naming = null);
    final typed = name?.trim() ?? '';
    if (typed.isEmpty || typed == role.name) return;
    try {
      await _repository.updateRole(widget.serverKey, role.id, name: typed);
    } on RepoException catch (error) {
      if (mounted) showOcToast(context, error.message);
    }
  }

  void _deleted(int role) {
    if (!mounted) return;
    setState(() {
      if (_selected == role) _selected = null;
    });
  }

  Future<void> _delete(Role role) async {
    if (await deleteRoleAfterAsking(
      context,
      _repository,
      widget.serverKey,
      role,
    )) {
      _deleted(role.id);
    }
  }

  /// The order of the roles the user may move as saved (highest first);
  /// kept here for the save bar (see [SaveBarChanges]).
  var _savedOrder = const <int>[];

  /// The dragged order over the roles there are now (some may have come or
  /// gone since), or null when it changes nothing.
  List<int>? get _pendingOrder {
    final order = _order;
    if (order == null) return null;
    final now = [
      for (final id in order)
        if (_savedOrder.contains(id)) id,
      for (final id in _savedOrder)
        if (!order.contains(id)) id,
    ];
    return listEquals(now, _savedOrder) ? null : now;
  }

  @override
  bool get unsavedChanges => _pendingOrder != null;

  /// Moves [role] to [index] among [order] (highest first), the roles the
  /// user may move.
  void _move(List<Role> order, Role role, int index) {
    final moved = [...order]..remove(role);
    moved.insert(index.clamp(0, moved.length), role);
    setState(() => _order = [for (final role in moved) role.id]);
    changesEdited();
  }

  @override
  Future<void> saveChanges() async {
    final order = _pendingOrder;
    if (order == null) return;
    await _repository.reorderRoles(widget.serverKey, order.reversed.toList());
    if (mounted) setState(() => _order = null);
  }

  @override
  void discardChanges() {
    if (mounted) setState(() => _order = null);
  }

  /// [roles] (highest first) with those the user may move in [_order].
  List<Role> _ordered(List<Role> roles, List<Role> movable) {
    final order = _order;
    if (order == null) return roles;
    final byId = {for (final role in movable) role.id: role};
    final moved = [
      for (final id in order) ?byId[id],
      for (final role in movable)
        if (!order.contains(role.id)) role,
    ].iterator;
    // The roles the user may not move keep their places.
    return [
      for (final role in roles)
        if (byId.containsKey(role.id) && moved.moveNext())
          moved.current
        else
          role,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final data = ref.watch(
      serverProvider(widget.serverKey).select((state) => state.data),
    );
    if (data == null) return const SizedBox.shrink();
    final rules = RoleRules(data);
    final everyone = data.roles[data.info.everyoneRoleId];
    final saved = [
      for (final role in data.rolesDescending)
        if (role.id != data.info.everyoneRoleId) role,
    ];
    final savedMovable = [
      for (final role in saved)
        if (rules.canManage(role)) role,
    ];
    final there = [for (final role in savedMovable) role.id];
    // Roles came or went under a waiting order: the save bar looks again,
    // whenever the server says so.
    if (_order != null && !listEquals(there, _savedOrder)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) changesEdited();
      });
    }
    _savedOrder = there;
    final roles = _ordered(saved, savedMovable);
    final movable = [
      for (final role in roles)
        if (rules.canManage(role)) role,
    ];
    final selected = data.roles[_selected] ?? roles.firstOrNull ?? everyone;

    final list = RoleList(
      roles: roles,
      everyone: everyone,
      selected: selected?.id,
      naming: _naming,
      movable: movable,
      membersOf: (role) => role.id == data.info.everyoneRoleId
          ? data.members.length
          : data.members.values
                .where((member) => member.roleIds.contains(role.id))
                .length,
      creating: _creating,
      onCreate: data.can(Permissions.manageRoles) ? _create : null,
      onPick: (role) => _pick(role.id),
      onMove: (role, index) => _move(movable, role, index),
      onDelete: _delete,
      onNamed: _named,
    );
    final Widget editor = selected == null
        ? const SizedBox.shrink()
        : RoleEditor(
            key: ValueKey(selected.id),
            serverKey: widget.serverKey,
            role: selected,
            everyone: selected.id == data.info.everyoneRoleId,
            rules: rules,
            onDeleted: () => _deleted(selected.id),
          );

    return LayoutBuilder(
      builder: (context, constraints) {
        const padding = SettingsPage.pagePadding;
        // Side by side while both have room, at this text size.
        final scale = MediaQuery.textScalerOf(context).scale(1);
        final beside = constraints.maxWidth - padding.horizontal >= 540 * scale;
        return CustomScrollView(
          slivers: [
            SliverPadding(
              // The top is inside, so the pinned list keeps it.
              padding: EdgeInsets.fromLTRB(
                padding.left,
                0,
                padding.right,
                padding.bottom,
              ),
              sliver: beside
                  ? SliverCrossAxisGroup(
                      slivers: [
                        SliverConstrainedCrossAxis(
                          maxExtent: 220 * scale,
                          sliver: PinnedHeaderSliver(
                            // Scrolls by itself when it outgrows the page,
                            // clear of the save bar.
                            child: ConstrainedBox(
                              constraints: BoxConstraints(
                                maxHeight: math.max(
                                  0,
                                  constraints.maxHeight - SaveBar.height,
                                ),
                              ),
                              child: SingleChildScrollView(
                                padding: EdgeInsets.only(top: padding.top),
                                child: list,
                              ),
                            ),
                          ),
                        ),
                        const SliverConstrainedCrossAxis(
                          maxExtent: OcSpace.s24,
                          sliver: SliverToBoxAdapter(),
                        ),
                        SliverCrossAxisExpanded(
                          flex: 1,
                          sliver: SliverPadding(
                            padding: EdgeInsets.only(top: padding.top),
                            sliver: SliverToBoxAdapter(child: editor),
                          ),
                        ),
                      ],
                    )
                  : SliverToBoxAdapter(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SizedBox(height: padding.top),
                          list,
                          const SizedBox(height: OcSpace.s16),
                          editor,
                        ],
                      ),
                    ),
            ),
          ],
        );
      },
    );
  }
}
