import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/format.dart';
import 'package:opencord/core/model/user.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/features/settings/server/permission_info.dart';
import 'package:opencord/features/settings/server/role_rules.dart';
import 'package:opencord/features/settings/settings_dialog.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/confirm_dialog.dart';
import 'package:opencord/ui/widgets/hoverable.dart';
import 'package:opencord/ui/widgets/inline_error.dart';
import 'package:opencord/ui/widgets/oc_button.dart';
import 'package:opencord/ui/widgets/oc_menu.dart';
import 'package:opencord/ui/widgets/oc_switch.dart';
import 'package:opencord/ui/widgets/oc_text_field.dart';
import 'package:opencord/ui/widgets/popover.dart';
import 'package:opencord/ui/widgets/settings.dart';
import 'package:opencord/ui/widgets/toast.dart';

/// Asks, then deletes [role]; true once it is gone.
Future<bool> deleteRoleAfterAsking(
  BuildContext context,
  OpencordRepository repository,
  String serverKey,
  Role role,
) async {
  final delete = await confirmAction(
    context,
    title: 'Delete ${role.name}?',
    message: 'Everyone who has this role loses it.',
    action: 'Delete role',
  );
  if (!delete) return false;
  try {
    await repository.deleteRole(serverKey, role.id);
    return true;
  } on RepoException catch (error) {
    if (context.mounted) showOcToast(context, error.message);
    return false;
  }
}

/// A role's name, options, upload limit and permissions, waiting for the
/// save bar as in Discord.
class RoleEditor extends ConsumerStatefulWidget {
  const RoleEditor({
    super.key,
    required this.serverKey,
    required this.role,
    required this.everyone,
    required this.rules,
    required this.onDeleted,
  });

  final String serverKey;
  final Role role;
  final bool everyone;
  final RoleRules rules;
  final VoidCallback onDeleted;

  @override
  ConsumerState<RoleEditor> createState() => _RoleEditorState();
}

class _RoleEditorState extends ConsumerState<RoleEditor> with SaveBarChanges {
  late final _name = TextEditingController(text: widget.role.name)
    ..addListener(_edited);
  late final _limitController = TextEditingController()..addListener(_edited);
  String _unit = 'MB';
  bool _notSet = false;
  late var _hoist = widget.role.hoist;
  late var _mentionable = widget.role.mentionable;
  late var _permissions = widget.role.permissions;
  String? _error;

  /// What the server allows; kept here for the save bar (see
  /// [SaveBarChanges]).
  late ({int ceiling, int own, bool owner}) _limits = _readLimits();

  ({int ceiling, int own, bool owner}) _readLimits() {
    final data = ref.read(serverProvider(widget.serverKey)).data;
    return (
      ceiling: data?.uploadSettings.maxFileBytes ?? 50 * 1024 * 1024,
      own: data?.myUploadLimit ?? 0,
      owner: data?.isOwner ?? false,
    );
  }

  OpencordRepository get _repository => ref.read(repositoryProvider);

  void _edited() {
    setState(() {});
    changesEdited();
  }

  void _edit(VoidCallback change) {
    setState(change);
    changesEdited();
  }

  bool get _nameChanged => _name.text.trim() != widget.role.name;

  bool get _optionsChanged =>
      _hoist != widget.role.hoist ||
      _mentionable != widget.role.mentionable ||
      _permissions != widget.role.permissions;

  int? get _parsedBytes {
    if (_notSet) return 0;
    final num = int.tryParse(_limitController.text.trim());
    if (num == null) return null;
    return num * (_unit == 'GB' ? 1024 * 1024 * 1024 : 1024 * 1024);
  }

  String? get _limitError {
    if (_notSet) {
      if (widget.everyone) return 'A limit is required for @everyone';
      return null;
    }
    final text = _limitController.text.trim();
    if (text.isEmpty) return 'Enter a number';
    final num = int.tryParse(text);
    if (num == null || num <= 0) return 'Enter a valid positive number';
    final bytes = num * (_unit == 'GB' ? 1024 * 1024 * 1024 : 1024 * 1024);
    if (bytes < 1024 * 1024) return 'Must be at least 1 MB';

    final limits = _limits;
    if (bytes > limits.ceiling) {
      return 'Cannot exceed server maximum (${formatFileSize(limits.ceiling)})';
    }

    if (!limits.owner && bytes > limits.own) {
      return "You can't set more than your own limit (${formatFileSize(limits.own)})";
    }

    return null;
  }

  bool get _limitChanged {
    final current = widget.role.maxUploadBytes;
    if (_notSet) {
      return current != null && current > 0;
    }
    final bytes = _parsedBytes;
    if (bytes == null) return false;
    if (current == null) {
      if (widget.everyone) return bytes != _limits.ceiling;
      return true;
    }
    return bytes != current;
  }

  /// A limit typed but not a number yet counts as a change, so the bar
  /// shows and saving says what is wrong.
  bool get _limitEdited => _limitChanged || (!_notSet && _parsedBytes == null);

  @override
  bool get unsavedChanges => _nameChanged || _optionsChanged || _limitEdited;

  @override
  void initState() {
    super.initState();
    _initUploadLimit();
  }

  void _initUploadLimit() {
    final current = widget.role.maxUploadBytes;
    if (current != null && current > 0) {
      _notSet = false;
      if (current >= 1024 * 1024 * 1024 &&
          current % (1024 * 1024 * 1024) == 0) {
        _unit = 'GB';
        _limitController.text = (current ~/ (1024 * 1024 * 1024)).toString();
      } else {
        _unit = 'MB';
        _limitController.text = (current ~/ (1024 * 1024)).toString();
      }
    } else {
      if (widget.everyone) {
        _notSet = false;
        _unit = 'MB';
        _limitController.text = (_limits.ceiling ~/ (1024 * 1024)).toString();
      } else {
        _notSet = true;
        _unit = 'MB';
        _limitController.text = '';
      }
    }
  }

  @override
  void didUpdateWidget(RoleEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    final (old, role) = (oldWidget.role, widget.role);
    // Saved here or elsewhere: what is not being edited follows it.
    if (_hoist == old.hoist) _hoist = role.hoist;
    if (_mentionable == old.mentionable) _mentionable = role.mentionable;
    if (_permissions == old.permissions) _permissions = role.permissions;
    if (_name.text.trim() == old.name && old.name != role.name) {
      _quietly(_name, () => _name.text = role.name);
    }
    if (old.maxUploadBytes != role.maxUploadBytes) {
      _quietly(_limitController, _initUploadLimit);
    }
  }

  /// Follows the server in [field] without counting it as typed: this runs
  /// while building, when the save bar may not be told.
  void _quietly(TextEditingController field, VoidCallback change) {
    field.removeListener(_edited);
    change();
    field.addListener(_edited);
  }

  @override
  void dispose() {
    _name.dispose();
    _limitController.dispose();
    super.dispose();
  }

  Never _refuse(String problem) {
    if (mounted) setState(() => _error = problem);
    throw RepoException(RepoErrorKind.invalidArgument, problem);
  }

  @override
  Future<void> saveChanges() async {
    final name = _name.text.trim();
    if (name.isEmpty) _refuse('The role needs a name.');
    if (_limitEdited) {
      if (_limitError case final problem?) _refuse(problem);
    }
    if (mounted) setState(() => _error = null);
    final role = widget.role;
    try {
      await _repository.updateRole(
        widget.serverKey,
        role.id,
        name: _nameChanged ? name : null,
        permissions: _permissions != role.permissions ? _permissions : null,
        hoist: _hoist != role.hoist ? _hoist : null,
        mentionable: _mentionable != role.mentionable ? _mentionable : null,
        maxUploadBytes: _limitChanged ? _parsedBytes ?? 0 : null,
      );
    } on RepoException catch (error) {
      if (mounted) setState(() => _error = error.message);
      rethrow;
    }
  }

  @override
  void discardChanges() {
    final role = widget.role;
    _name.text = role.name;
    if (!mounted) return;
    setState(() {
      _hoist = role.hoist;
      _mentionable = role.mentionable;
      _permissions = role.permissions;
      _error = null;
      _initUploadLimit();
    });
  }

  Future<void> _delete() async {
    if (await deleteRoleAfterAsking(
      context,
      _repository,
      widget.serverKey,
      widget.role,
    )) {
      widget.onDeleted();
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final role = widget.role;
    final rules = widget.rules;
    final isPluginRole = role.pluginId != null;
    final editable = rules.canManage(role);
    final pluginName = isPluginRole
        ? () {
            final plugins =
                ref.watch(pluginsProvider(widget.serverKey)).value ?? const [];
            final plugin = plugins
                .where((p) => p.id == role.pluginId)
                .firstOrNull;
            if (plugin != null) return plugin.name;
            final pluginUsers = ref.watch(
              serverProvider(
                widget.serverKey,
              ).select((s) => s.data?.pluginUsers),
            );
            final pluginUser = pluginUsers?.values
                .where((u) => u.pluginId == role.pluginId)
                .firstOrNull;
            return pluginUser?.name ?? role.name;
          }()
        : null;
    ref.watch(
      serverProvider(widget.serverKey).select(
        (s) => (
          s.data?.uploadSettings.maxFileBytes,
          s.data?.myUploadLimit,
          s.data?.isOwner,
        ),
      ),
    );
    _limits = _readLimits();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (isPluginRole)
          Padding(
            padding: const EdgeInsets.only(bottom: OcSpace.s16),
            child: Row(
              children: [
                Icon(OcIcons.lock, size: 16, color: colors.textSecondary),
                const SizedBox(width: OcSpace.s8),
                Expanded(
                  child: Text(
                    'Belongs to the plugin $pluginName. Its permissions follow the plugin\'s.',
                    style: OcText.small.copyWith(color: colors.textSecondary),
                  ),
                ),
              ],
            ),
          )
        else if (!editable)
          Padding(
            padding: const EdgeInsets.only(bottom: OcSpace.s16),
            child: Text(
              'This role is at or above your own, so you can look but not '
              'change it.',
              style: OcText.small.copyWith(color: colors.textSecondary),
            ),
          ),
        SettingsSection(
          title: 'Role',
          children: [
            Padding(
              padding: const EdgeInsets.all(OcSpace.s16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'ROLE NAME',
                    style: OcText.label.copyWith(color: colors.textMuted),
                  ),
                  const SizedBox(height: OcSpace.s8),
                  OcTextField(
                    controller: _name,
                    enabled: editable && !widget.everyone && !isPluginRole,
                    semanticLabel: 'Role name',
                    maxLength: 100,
                  ),
                ],
              ),
            ),
            if (!widget.everyone) ...[
              SettingsSwitchRow(
                title: 'Display separately',
                subtitle: 'Its members get their own section in the list',
                value: _hoist,
                onChanged: editable && !isPluginRole
                    ? (value) => _edit(() => _hoist = value)
                    : null,
              ),
              SettingsSwitchRow(
                title: 'Allow anyone to @mention it',
                value: _mentionable,
                onChanged: editable && !isPluginRole
                    ? (value) => _edit(() => _mentionable = value)
                    : null,
              ),
            ],
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: OcSpace.s16,
                vertical: OcSpace.s12,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Maximum file size',
                    style: OcText.bodyStrong.copyWith(color: colors.text),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    widget.everyone
                        ? 'The largest file anyone can send, unless one of '
                              'their roles allows more.'
                        : 'The largest file members with this role can '
                              'send. Members get the largest limit among '
                              'their roles.',
                    style: OcText.small.copyWith(color: colors.textSecondary),
                  ),
                  const SizedBox(height: OcSpace.s8),
                  Row(
                    children: [
                      Expanded(
                        child: OcTextField(
                          key: const Key('role-max-upload-size'),
                          controller: _limitController,
                          enabled: editable && !_notSet && !isPluginRole,
                          semanticLabel: 'Maximum file size',
                          hint: _notSet ? 'No limit of its own' : 'Size',
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                          ],
                          suffix: _UnitPicker(
                            unit: _unit,
                            enabled: editable && !_notSet && !isPluginRole,
                            onPicked: (unit) => _edit(() => _unit = unit),
                          ),
                        ),
                      ),
                      if (!widget.everyone) ...[
                        const SizedBox(width: OcSpace.s12),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            OcSwitch(
                              value: _notSet,
                              semanticLabel: 'Not set',
                              onChanged: editable && !isPluginRole
                                  ? (value) => _edit(() => _notSet = value)
                                  : null,
                            ),
                            const SizedBox(width: OcSpace.s6),
                            Text(
                              'Not set',
                              style: OcText.body.copyWith(color: colors.text),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                  if (_limitError case final err?) ...[
                    const SizedBox(height: OcSpace.s8),
                    InlineError(err),
                  ],
                ],
              ),
            ),
          ],
        ),
        if (_error case final error?) ...[
          const SizedBox(height: OcSpace.s12),
          InlineError(error),
        ],
        for (final (group, infos) in permissionGroups) ...[
          const SizedBox(height: OcSpace.s24),
          SettingsSection(
            title: group,
            footer: group == 'Advanced'
                ? 'Administrators have every permission in every channel, '
                      'whatever the channels say, and can manage everything '
                      'below their own role. Give it only to people you would '
                      'trust with the whole server.'
                : group == 'Voice & Video'
                ? 'Voice arrives in Phase 2; these are kept for it.'
                : null,
            children: [
              for (final info in infos)
                _PermissionRow(
                  info: info,
                  value: isPluginRole ? false : _permissions.has(info.bit),
                  editable: editable && !isPluginRole,
                  canChange: rules.canChange(info.bit) && !isPluginRole,
                  onChanged: (on) => _edit(
                    () => _permissions = on
                        ? _permissions | info.bit
                        : _permissions - info.bit,
                  ),
                ),
            ],
          ),
        ],
        if (!widget.everyone && editable && !isPluginRole) ...[
          const SizedBox(height: OcSpace.s24),
          Align(
            alignment: Alignment.centerLeft,
            child: OcButton(
              label: 'Delete role',
              icon: OcIcons.delete,
              onPressed: _delete,
            ),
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
    required this.editable,
    required this.canChange,
    required this.onChanged,
  });

  final PermissionInfo info;
  final bool value;
  final bool editable;
  final bool canChange;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    // On or off, changing it needs holding the permission.
    final enabled = editable && canChange;
    final row = SettingsSwitchRow(
      title: info.later ? '${info.label} (later)' : info.label,
      subtitle: info.description,
      value: value,
      onChanged: enabled ? onChanged : null,
    );
    if (enabled || !editable) return row;
    return Tooltip(
      message: "You don't have this permission, so you can't change it",
      child: row,
    );
  }
}

/// MB or GB, picked inside the size field it belongs to.
class _UnitPicker extends StatelessWidget {
  const _UnitPicker({
    required this.unit,
    required this.enabled,
    required this.onPicked,
  });

  final String unit;
  final bool enabled;
  final ValueChanged<String> onPicked;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    return Padding(
      padding: const EdgeInsets.only(right: OcSpace.s4),
      child: Hoverable(
        onTap: enabled
            ? () {
                final rect = globalRectOf(context);
                showOcMenu(
                  context: context,
                  position: rect.bottomLeft.translate(0, 4),
                  entries: [
                    for (final each in const ['MB', 'GB'])
                      OcMenuItem(
                        label: each,
                        checked: unit == each,
                        onSelected: () => onPicked(each),
                      ),
                  ],
                );
              }
            : null,
        semanticLabel: 'Unit $unit',
        focusRadius: BorderRadius.circular(6),
        builder: (context, state) => Container(
          padding: const EdgeInsets.symmetric(
            horizontal: OcSpace.s6,
            vertical: 2,
          ),
          decoration: BoxDecoration(
            color: state.active ? colors.selected : null,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                unit,
                style: OcText.bodyStrong.copyWith(
                  color: enabled ? colors.text : colors.textMuted,
                ),
              ),
              Icon(
                OcIcons.expandMore,
                size: 16,
                color: enabled ? colors.textSecondary : colors.textMuted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
