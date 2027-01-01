import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:opencord/core/format.dart';
import 'package:opencord/core/model/user.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_motion.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/ellipsis_text.dart';
import 'package:opencord/ui/widgets/hoverable.dart';
import 'package:opencord/ui/widgets/oc_button.dart';
import 'package:opencord/ui/widgets/oc_menu.dart';
import 'package:opencord/ui/widgets/oc_text_field.dart';
import 'package:opencord/ui/widgets/toast.dart';

/// The roles, highest first with @everyone pinned at the bottom, under the
/// button that makes a new one.
class RoleList extends StatelessWidget {
  const RoleList({
    super.key,
    required this.roles,
    required this.everyone,
    required this.selected,
    required this.naming,
    required this.movable,
    required this.membersOf,
    required this.creating,
    required this.onCreate,
    required this.onPick,
    required this.onMove,
    required this.onDelete,
    required this.onNamed,
  });

  /// Without @everyone, in the order shown.
  final List<Role> roles;
  final Role? everyone;
  final int? selected;

  /// The role just made, whose name is being typed in its row.
  final int? naming;

  /// The roles the user may drag and delete.
  final List<Role> movable;
  final int Function(Role role) membersOf;
  final bool creating;
  final VoidCallback? onCreate;
  final ValueChanged<Role> onPick;

  /// Moves [Role] to the given place among [movable].
  final void Function(Role role, int index) onMove;
  final ValueChanged<Role> onDelete;

  /// The name typed for the role in [naming], or null when given up.
  final void Function(Role role, String? name) onNamed;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        OcButton(
          label: 'Create role',
          icon: OcIcons.add,
          busy: creating,
          onPressed: onCreate,
        ),
        const SizedBox(height: OcSpace.s12),
        ReorderableListView(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          buildDefaultDragHandles: false,
          proxyDecorator: (child, index, animation) =>
              Material(type: MaterialType.transparency, child: child),
          onReorderItem: (from, to) {
            final role = roles[from];
            if (!movable.contains(role)) return;
            // Only among the roles the user outranks.
            onMove(role, roles.take(to).where(movable.contains).length);
          },
          children: [
            for (final (index, role) in roles.indexed)
              if (role.id == naming)
                _NamingTile(
                  key: ValueKey(role.id),
                  name: role.name,
                  onDone: (name) => onNamed(role, name),
                )
              else
                _RoleTile(
                  key: ValueKey(role.id),
                  index: index,
                  role: role,
                  members: membersOf(role),
                  selected: role.id == selected,
                  draggable: movable.contains(role),
                  onTap: () => onPick(role),
                  onDelete: movable.contains(role)
                      ? () => onDelete(role)
                      : null,
                ),
          ],
        ),
        if (everyone case final everyone?) ...[
          Divider(height: OcSpace.s16, color: colors.border),
          _RoleTile(
            role: everyone,
            members: membersOf(everyone),
            selected: everyone.id == selected,
            draggable: false,
            onTap: () => onPick(everyone),
          ),
        ],
      ],
    );
  }
}

class _RoleTile extends StatelessWidget {
  const _RoleTile({
    super.key,
    required this.role,
    required this.members,
    required this.selected,
    required this.draggable,
    required this.onTap,
    this.onDelete,
    this.index,
  });

  final Role role;
  final int members;
  final bool selected;
  final bool draggable;
  final VoidCallback onTap;

  /// Null when this role may not be deleted.
  final VoidCallback? onDelete;

  /// Its place in the reorderable list, when it is in one.
  final int? index;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final tile = Hoverable(
      onTap: onTap,
      onSecondaryTap: (position) => showOcMenu(
        context: context,
        position: position,
        entries: [
          OcMenuItem(
            label: 'Copy role ID',
            icon: OcIcons.badge,
            onSelected: () {
              Clipboard.setData(ClipboardData(text: '${role.id}'));
              showOcToast(context, 'Role ID copied');
            },
          ),
          if (onDelete case final delete?)
            OcMenuItem(
              label: 'Delete role',
              icon: OcIcons.delete,
              onSelected: delete,
            ),
        ],
      ),
      semanticLabel: '${role.name}, ${countLabel(members)} members',
      selected: selected,
      builder: (context, state) => AnimatedContainer(
        duration: OcMotion.of(context).hover,
        height: 36,
        margin: const EdgeInsets.only(bottom: 2),
        padding: const EdgeInsets.only(left: OcSpace.s4, right: OcSpace.s8),
        decoration: BoxDecoration(
          color: selected
              ? colors.selected
              : state.active
              ? colors.hover
              : null,
          borderRadius: BorderRadius.circular(OcRadius.row),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 22,
              child: role.pluginId != null
                  ? Icon(OcIcons.lock, size: 16, color: colors.textMuted)
                  : (draggable
                        ? Icon(
                            OcIcons.dragIndicator,
                            size: 16,
                            color: colors.textMuted,
                          )
                        : null),
            ),
            Expanded(
              child: EllipsisText(
                role.name,
                style: OcText.body.copyWith(
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: colors.text,
                ),
              ),
            ),
            Text(
              countLabel(members),
              style: OcText.small.copyWith(color: colors.textMuted),
            ),
          ],
        ),
      ),
    );
    if (!draggable || index == null) return tile;
    return ReorderableDragStartListener(index: index!, child: tile);
  }
}

/// A new role's row while its name is typed: Enter or clicking away keeps
/// it, Escape leaves the name it was made with. Not draggable, so selecting
/// the text with the mouse doesn't move the row.
class _NamingTile extends StatefulWidget {
  const _NamingTile({super.key, required this.name, required this.onDone});

  final String name;
  final ValueChanged<String?> onDone;

  @override
  State<_NamingTile> createState() => _NamingTileState();
}

class _NamingTileState extends State<_NamingTile> {
  late final _name = TextEditingController.fromValue(
    TextEditingValue(
      text: widget.name,
      selection: TextSelection(baseOffset: 0, extentOffset: widget.name.length),
    ),
  );
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(_focusChanged);
    // Asked for, as autofocus gives way to what already has the focus.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  void _focusChanged() {
    if (!_focus.hasFocus) widget.onDone(_name.text);
  }

  @override
  void dispose() {
    _focus.removeListener(_focusChanged);
    _focus.dispose();
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 2),
    child: Focus(
      canRequestFocus: false,
      skipTraversal: true,
      // Escape gives up the name, not the whole dialog.
      onKeyEvent: (_, event) {
        if (event.logicalKey != LogicalKeyboardKey.escape) {
          return KeyEventResult.ignored;
        }
        if (event is KeyDownEvent) widget.onDone(null);
        return KeyEventResult.handled;
      },
      child: OcTextField(
        controller: _name,
        focusNode: _focus,
        semanticLabel: 'New role name',
        maxLength: 100,
        radius: OcRadius.row,
        onSubmitted: widget.onDone,
      ),
    ),
  );
}
