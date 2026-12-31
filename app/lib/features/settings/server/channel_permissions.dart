import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/model/channel.dart';
import 'package:opencord/core/model/permissions.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/features/settings/server/overwrites.dart';
import 'package:opencord/features/settings/server/permission_info.dart';
import 'package:opencord/features/settings/server/permission_targets.dart';
import 'package:opencord/features/settings/settings_dialog.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/confirm_dialog.dart';
import 'package:opencord/ui/widgets/oc_button.dart';
import 'package:opencord/ui/widgets/popover.dart';
import 'package:opencord/ui/widgets/settings.dart';
import 'package:opencord/ui/widgets/tri_state.dart';

/// Who may do what in a channel or category, in its settings (§8.2).
class ChannelPermissionsPage extends ConsumerWidget {
  const ChannelPermissionsPage({
    super.key,
    required this.serverKey,
    required this.channelId,
  });

  final String serverKey;
  final int channelId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final channel = ref.watch(
      serverProvider(
        serverKey,
      ).select((state) => state.data?.channels[channelId]),
    );
    if (channel == null) return const SizedBox.shrink();
    return _Permissions(serverKey: serverKey, channel: channel);
  }
}

PermissionOverwrite _blank(OverwriteRef target) => PermissionOverwrite(
  targetKind: target.kind,
  targetId: target.id,
  allow: Permissions.none,
  deny: Permissions.none,
);

class _Permissions extends ConsumerStatefulWidget {
  const _Permissions({required this.serverKey, required this.channel});

  final String serverKey;
  final Channel channel;

  @override
  ConsumerState<_Permissions> createState() => _PermissionsState();
}

/// The overwrites as edited, waiting for the save bar as in Discord: who
/// was added or removed, and each permission set differently.
class _PermissionsState extends ConsumerState<_Permissions>
    with SaveBarChanges {
  OverwriteRef? _selected;
  final _added = <OverwriteRef>{};
  final _removed = <OverwriteRef>{};
  final _states = <OverwriteRef, Map<Permissions, TriState>>{};

  /// The channel's overwrites as saved; kept here for the save bar (see
  /// [SaveBarChanges]).
  late List<PermissionOverwrite> _saved = widget.channel.overwrites;

  /// What turning Private on did to the editor's own overwrite: how it was
  /// before and what it became, to put back if it is turned off unsaved.
  ({
    bool added,
    bool removed,
    Map<Permissions, TriState>? states,
    PermissionOverwrite? result,
  })?
  _ownWayIn;

  OpencordRepository get _repository => ref.read(repositoryProvider);

  PermissionOverwrite? _savedOf(
    List<PermissionOverwrite> saved,
    OverwriteRef target,
  ) => saved.where((o) => o.targets(target.kind, target.id)).firstOrNull;

  /// [target]'s overwrite with the edits made here, over [saved].
  PermissionOverwrite? _editedOf(
    List<PermissionOverwrite> saved,
    OverwriteRef target,
  ) {
    if (_removed.contains(target)) return null;
    final states = _states[target];
    var overwrite =
        _savedOf(saved, target) ??
        (_added.contains(target) || states != null ? _blank(target) : null);
    if (overwrite == null) return null;
    for (final MapEntry(key: bit, value: state)
        in (states ?? const <Permissions, TriState>{}).entries) {
      overwrite = withState(overwrite!, bit, state);
    }
    return overwrite;
  }

  @override
  bool get unsavedChanges =>
      _added.isNotEmpty || _removed.isNotEmpty || _states.isNotEmpty;

  void _edit(VoidCallback change) {
    setState(change);
    changesEdited();
  }

  void _setState(OverwriteRef target, Permissions bit, TriState state) =>
      _edit(() {
        _removed.remove(target);
        final states = _states.putIfAbsent(target, () => {});
        if (overwriteState(_savedOf(_saved, target), bit) == state) {
          states.remove(bit);
        } else {
          states[bit] = state;
        }
        if (states.isEmpty) _states.remove(target);
      });

  void _remove(OverwriteRef target) => _edit(() {
    _states.remove(target);
    if (!_added.remove(target)) _removed.add(target);
  });

  @override
  Future<void> saveChanges() async {
    // Over what is saved now, so edits made meanwhile elsewhere (such as
    // Push-to-talk required) stay.
    final saved =
        ref
            .read(serverProvider(widget.serverKey))
            .data
            ?.channels[widget.channel.id]
            ?.overwrites ??
        _saved;
    final channel = widget.channel.id;
    for (final target in _removed) {
      if (_savedOf(saved, target) == null) continue;
      await _repository.deleteOverwrite(
        widget.serverKey,
        channel,
        target.kind,
        target.id,
      );
    }
    final changed = [
      for (final target in {..._added, ..._states.keys})
        if (!_removed.contains(target))
          if (_editedOf(saved, target) case final edited?
              when edited != _savedOf(saved, target))
            edited,
    ];
    // Those that give View channel first: making a channel private would
    // otherwise shut its editor out before their own access is saved.
    bool grantsView(PermissionOverwrite o) =>
        o.allow.has(Permissions.viewChannel);
    for (final overwrite in [
      ...changed.where(grantsView),
      ...changed.where((o) => !grantsView(o)),
    ]) {
      await _repository.setOverwrite(widget.serverKey, channel, overwrite);
    }
    _added.clear();
    _removed.clear();
    _states.clear();
    _ownWayIn = null;
  }

  @override
  void discardChanges() {
    if (!mounted) return;
    setState(() {
      _added.clear();
      _removed.clear();
      _states.clear();
      _ownWayIn = null;
    });
  }

  Future<void> _add(
    BuildContext anchor,
    ServerData data, {
    required bool private,
  }) async {
    bool missing(OverwriteRef target) => _editedOf(_saved, target) == null;
    final target = await showPopover<OverwriteRef>(
      context: anchor,
      anchor: globalRectOf(anchor),
      builder: (context) => TargetPicker(
        roles: [
          for (final role in data.rolesDescending)
            if (role.id != data.info.everyoneRoleId &&
                missing((kind: OverwriteTargetKind.role, id: role.id)))
              role,
        ],
        members: [
          for (final member in data.members.values)
            if (missing((kind: OverwriteTargetKind.member, id: member.id)))
              member,
        ],
      ),
    );
    if (target == null || !mounted) return;
    _edit(() {
      if (!_removed.remove(target)) _added.add(target);
      _selected = target;
    });
    // Added to a private channel to get in, as in Discord.
    if (private && _maySet(data, target, TriState.allow)) {
      _setState(target, Permissions.viewChannel, TriState.allow);
    }
  }

  /// Whether View channel of [target] may be set to [state] here.
  bool _maySet(ServerData data, OverwriteRef target, TriState state) =>
      canSetState(
        data.permissionsIn(widget.channel.id),
        _editedOf(_saved, target) ?? _blank(target),
        Permissions.viewChannel,
        state,
      );

  /// Whether the user would still see the channel with @everyone shut out.
  bool _keepsAccess(ServerData data) {
    if (data.isOwner || data.serverPermissions.has(Permissions.administrator)) {
      return true;
    }
    return [
      (kind: OverwriteTargetKind.member, id: data.self.id),
      for (final role in data.selfMember?.roleIds ?? const <int>[])
        (kind: OverwriteTargetKind.role, id: role),
    ].any(
      (target) =>
          _editedOf(_saved, target)?.allow.has(Permissions.viewChannel) ??
          false,
    );
  }

  Future<void> _setPrivate(
    ServerData data,
    OverwriteRef everyone,
    bool private,
  ) async {
    if (!private) {
      // Only asked for a channel that is private as saved.
      final saved = _savedOf(_saved, everyone);
      if ((saved?.deny.has(Permissions.viewChannel) ?? false) &&
          !await _confirmShowing(data, everyone)) {
        return;
      }
      _setState(everyone, Permissions.viewChannel, TriState.inherit);
      _takeBackWayIn(data);
      return;
    }
    // Keep the one doing it inside.
    if (!_keepsAccess(data)) {
      final self = (kind: OverwriteTargetKind.member, id: data.self.id);
      if (!_maySet(data, self, TriState.allow)) return;
      final added = _added.contains(self);
      final removed = _removed.contains(self);
      final states = _states[self] == null ? null : {..._states[self]!};
      if (_editedOf(_saved, self) == null) {
        _edit(() {
          if (!_removed.remove(self)) _added.add(self);
        });
      }
      _setState(self, Permissions.viewChannel, TriState.allow);
      _ownWayIn = (
        added: added,
        removed: removed,
        states: states,
        result: _editedOf(_saved, self),
      );
    }
    _setState(everyone, Permissions.viewChannel, TriState.deny);
  }

  /// Undoes what [_setPrivate] gave the editor, unless they changed it since.
  void _takeBackWayIn(ServerData data) {
    final way = _ownWayIn;
    _ownWayIn = null;
    final self = (kind: OverwriteTargetKind.member, id: data.self.id);
    if (way == null || _editedOf(_saved, self) != way.result) return;
    _edit(() {
      way.added ? _added.add(self) : _added.remove(self);
      way.removed ? _removed.add(self) : _removed.remove(self);
      if (way.states case final states?) {
        _states[self] = states;
      } else {
        _states.remove(self);
      }
    });
  }

  /// Asks before a denial of View channel is lifted: it shows the channel,
  /// and its history, to everyone it covers, so not on one stray click.
  Future<bool> _confirmShowing(ServerData data, OverwriteRef target) async {
    final channel = data.channels[widget.channel.id] ?? widget.channel;
    final name = channel.isCategory ? channel.name : '#${channel.name}';
    final everyone = target.id == data.info.everyoneRoleId;
    final show = await confirmAction(
      context,
      title: everyone
          ? 'Make $name visible to everyone?'
          : 'Let ${_nameOf(data, target)} see $name?',
      message: everyone
          ? 'Everyone on the server will see it and can read its history.'
          : 'They will see it and can read its history.',
      action: everyone ? 'Make visible' : 'Remove',
    );
    return show && mounted;
  }

  String _nameOf(ServerData data, OverwriteRef target) => switch (target.kind) {
    OverwriteTargetKind.role => data.roles[target.id]?.name ?? 'Deleted role',
    OverwriteTargetKind.member => data.authorOf(target.id).name,
  };

  @override
  Widget build(BuildContext context) {
    final data = ref.watch(
      serverProvider(widget.serverKey).select((state) => state.data),
    );
    if (data == null) return const SizedBox.shrink();
    final channel = data.channels[widget.channel.id] ?? widget.channel;
    _saved = channel.overwrites;
    final everyone = (
      kind: OverwriteTargetKind.role,
      id: data.info.everyoneRoleId,
    );
    final shown = [
      for (final overwrite in _saved)
        (kind: overwrite.targetKind, id: overwrite.targetId),
      ..._added,
    ];
    final members =
        [
          for (final target in shown)
            if (target.kind == OverwriteTargetKind.member &&
                _editedOf(_saved, target) != null)
              target,
        ]..sort(
          (a, b) => _nameOf(
            data,
            a,
          ).toLowerCase().compareTo(_nameOf(data, b).toLowerCase()),
        );
    final roles = <OverwriteRef>[
      everyone,
      for (final role in data.rolesDescending)
        if (role.id != data.info.everyoneRoleId &&
            _editedOf(_saved, (kind: OverwriteTargetKind.role, id: role.id)) !=
                null)
          (kind: OverwriteTargetKind.role, id: role.id),
    ];
    final target = [...roles, ...members].contains(_selected)
        ? _selected!
        : everyone;
    final overwrite = _editedOf(_saved, target);
    final held = data.permissionsIn(channel.id);
    final canManage = canGrant(held, Permissions.manageRoles);
    final private =
        overwriteState(_editedOf(_saved, everyone), Permissions.viewChannel) ==
        TriState.deny;
    final mayToggle =
        canManage &&
        _maySet(data, everyone, private ? TriState.inherit : TriState.deny) &&
        (private ||
            _keepsAccess(data) ||
            _maySet(data, (
              kind: OverwriteTargetKind.member,
              id: data.self.id,
            ), TriState.allow));

    final list = TargetList(
      data: data,
      roles: roles,
      members: members,
      selected: target,
      nameOf: (candidate) => _nameOf(data, candidate),
      countOf: (candidate) {
        final edited = _editedOf(_saved, candidate);
        if (edited == null) return 0;
        return [
          for (final (_, infos) in permissionGroups)
            for (final info in infos)
              if (info.perChannel &&
                  overwriteState(edited, info.bit) != TriState.inherit)
                info,
        ].length;
      },
      onSelect: (candidate) => setState(() => _selected = candidate),
      onAdd: canManage
          ? (anchor) => _add(anchor, data, private: private)
          : null,
    );
    final panel = _panel(
      context,
      data: data,
      channel: channel,
      target: target,
      everyone: everyone,
      overwrite: overwrite,
      canManage: canManage,
    );

    final switchCard = SettingsSection(
      children: [
        SettingsSwitchRow(
          title: channel.isCategory ? 'Private category' : 'Private channel',
          subtitle: channel.isCategory
              ? 'Hides the category itself from everyone you do not add. The '
                    'channels in it keep their own settings.'
              : 'Only the roles and members you add can see it.',
          icon: OcIcons.lock,
          value: private,
          onChanged: mayToggle
              ? (value) => _setPrivate(data, everyone, value)
              : null,
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        const padding = SettingsPage.pagePadding;
        // Side by side while both have room, at this text size.
        final scale = MediaQuery.textScalerOf(context).scale(1);
        final beside = constraints.maxWidth - padding.horizontal >= 520 * scale;
        // Above what is pinned, once it is.
        const pinnedTop = OcSpace.s12;
        return CustomScrollView(
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                padding.left,
                padding.top,
                padding.right,
                OcSpace.s20 - pinnedTop,
              ),
              sliver: SliverToBoxAdapter(child: switchCard),
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                padding.left,
                0,
                padding.right,
                padding.bottom,
              ),
              sliver: beside
                  // The list stays put while the permissions scroll past it.
                  ? SliverCrossAxisGroup(
                      slivers: [
                        SliverConstrainedCrossAxis(
                          maxExtent: 196 * scale,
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
                                padding: const EdgeInsets.only(top: pinnedTop),
                                child: list,
                              ),
                            ),
                          ),
                        ),
                        const SliverConstrainedCrossAxis(
                          maxExtent: OcSpace.s20,
                          sliver: SliverToBoxAdapter(),
                        ),
                        SliverCrossAxisExpanded(
                          flex: 1,
                          sliver: SliverPadding(
                            padding: const EdgeInsets.only(top: pinnedTop),
                            sliver: SliverToBoxAdapter(child: panel),
                          ),
                        ),
                      ],
                    )
                  : SliverToBoxAdapter(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const SizedBox(height: pinnedTop),
                          list,
                          const SizedBox(height: OcSpace.s16),
                          panel,
                        ],
                      ),
                    ),
            ),
          ],
        );
      },
    );
  }

  /// What the chosen role or member may do here, group by group.
  Widget _panel(
    BuildContext context, {
    required ServerData data,
    required Channel channel,
    required OverwriteRef target,
    required OverwriteRef everyone,
    required PermissionOverwrite? overwrite,
    required bool canManage,
  }) {
    final colors = context.oc;
    final held = data.permissionsIn(channel.id);
    // A text channel has no calls in it; what is already set still shows.
    bool relevant(String group, List<PermissionInfo> infos) {
      if (!channel.kind.isTextLike) return true;
      if (!const {'Voice & Video', 'Soundboard', 'Music'}.contains(group)) {
        return true;
      }
      return infos.any(
        (info) => overwriteState(overwrite, info.bit) != TriState.inherit,
      );
    }

    final name = _nameOf(data, target);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: OcSpace.s12,
          runSpacing: OcSpace.s8,
          children: [
            Text(name, style: OcText.title.copyWith(color: colors.text)),
            if (overwrite != null && canManage)
              OutlinedControl(
                child: OcButton.ghost(
                  label: target == everyone
                      ? 'Reset to inherit'
                      : 'Remove $name',
                  icon: target == everyone ? OcIcons.refresh : OcIcons.delete,
                  dense: true,
                  onPressed: () async {
                    if (overwrite.deny.has(Permissions.viewChannel) &&
                        !await _confirmShowing(data, target)) {
                      return;
                    }
                    _remove(target);
                  },
                ),
              ),
          ],
        ),
        const SizedBox(height: OcSpace.s4),
        Text(
          [
            if (target == everyone)
              'What everyone may do here, unless a role or member says '
                  'otherwise.'
            else
              'Allow or deny for $name here. Inherit keeps what their roles '
                  'say.',
            if (!canManage) 'You need Manage roles here to change these.',
          ].join(' '),
          style: OcText.small.copyWith(color: colors.textSecondary),
        ),
        for (final (group, infos) in permissionGroups)
          if ([...infos.where((info) => info.perChannel)] case final rows
              when rows.isNotEmpty && relevant(group, rows)) ...[
            const SizedBox(height: OcSpace.s16),
            SettingsSection(
              title: group,
              children: [
                for (final info in rows)
                  _PermissionRow(
                    info: info,
                    value: overwriteState(overwrite, info.bit),
                    allowed: {
                      for (final state in TriState.values)
                        if (canSetState(
                          held,
                          overwrite ?? _blank(target),
                          info.bit,
                          state,
                        ))
                          state,
                    },
                    onChanged: canManage
                        ? (state) => _setState(target, info.bit, state)
                        : null,
                  ),
              ],
            ),
          ],
      ],
    );
  }
}

class _PermissionRow extends StatelessWidget {
  const _PermissionRow({
    required this.info,
    required this.value,
    required this.allowed,
    required this.onChanged,
  });

  final PermissionInfo info;
  final TriState value;

  /// The states the server would accept from this editor.
  final Set<TriState> allowed;
  final ValueChanged<TriState>? onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: OcSpace.s16,
        vertical: OcSpace.s10,
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  info.later ? '${info.label} (later)' : info.label,
                  style: OcText.body.copyWith(color: colors.text),
                ),
                const SizedBox(height: 2),
                Text(
                  info.description,
                  style: OcText.small.copyWith(color: colors.textMuted),
                ),
              ],
            ),
          ),
          const SizedBox(width: OcSpace.s12),
          TriStateControl(
            label: info.label,
            value: value,
            enabled: {value, ...allowed},
            onChanged: onChanged == null
                ? null
                : (state) {
                    if (state != value) onChanged!(state);
                  },
          ),
        ],
      ),
    );
  }
}
