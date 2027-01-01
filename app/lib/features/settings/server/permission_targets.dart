import 'package:flutter/material.dart';

import 'package:opencord/core/model/channel.dart';
import 'package:opencord/core/model/user.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_motion.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/avatar.dart';
import 'package:opencord/ui/widgets/ellipsis_text.dart';
import 'package:opencord/ui/widgets/hoverable.dart';
import 'package:opencord/ui/widgets/oc_button.dart';
import 'package:opencord/ui/widgets/oc_text_field.dart';
import 'package:opencord/ui/widgets/section_label.dart';

/// Whose overwrite is meant: a role or a member.
typedef OverwriteRef = ({OverwriteTargetKind kind, int id});

/// The roles and members with their own say here, and adding another.
class TargetList extends StatelessWidget {
  const TargetList({
    super.key,
    required this.data,
    required this.roles,
    required this.members,
    required this.selected,
    required this.nameOf,
    required this.countOf,
    required this.onSelect,
    required this.onAdd,
  });

  final ServerData data;
  final List<OverwriteRef> roles;
  final List<OverwriteRef> members;
  final OverwriteRef selected;
  final String Function(OverwriteRef target) nameOf;

  /// How many permissions are set for it.
  final int Function(OverwriteRef target) countOf;
  final ValueChanged<OverwriteRef> onSelect;
  final void Function(BuildContext anchor)? onAdd;

  @override
  Widget build(BuildContext context) {
    Widget item(OverwriteRef target) => _TargetRow(
      name: nameOf(target),
      memberId: target.kind == OverwriteTargetKind.member ? target.id : null,
      everyone: target.id == data.info.everyoneRoleId,
      count: countOf(target),
      selected: target == selected,
      onTap: () => onSelect(target),
    );
    const label = EdgeInsets.fromLTRB(OcSpace.s8, 0, 0, OcSpace.s6);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SectionLabel('Roles', padding: label),
        for (final target in roles) item(target),
        if (members.isNotEmpty) ...[
          const SizedBox(height: OcSpace.s12),
          const SectionLabel('Members', padding: label),
          for (final target in members) item(target),
        ],
        const SizedBox(height: OcSpace.s8),
        OutlinedControl(
          child: Builder(
            builder: (context) => OcButton.ghost(
              label: 'Add role or member',
              icon: OcIcons.add,
              dense: true,
              onPressed: onAdd == null ? null : () => onAdd!(context),
            ),
          ),
        ),
      ],
    );
  }
}

/// One role or member in the list, with how much is set for it.
class _TargetRow extends StatelessWidget {
  const _TargetRow({
    required this.name,
    required this.memberId,
    required this.everyone,
    required this.count,
    required this.selected,
    required this.onTap,
  });

  final String name;

  /// Set for a member, whose avatar it shows.
  final int? memberId;
  final bool everyone;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    return Hoverable(
      onTap: onTap,
      semanticLabel: name,
      selected: selected,
      builder: (context, state) => AnimatedContainer(
        duration: OcMotion.of(context).hover,
        constraints: const BoxConstraints(minHeight: 34),
        margin: const EdgeInsets.only(bottom: 2),
        padding: const EdgeInsets.symmetric(horizontal: OcSpace.s8),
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
            if (memberId case final id?)
              OcAvatar(id: id, name: name, size: 18)
            else
              Icon(
                everyone ? OcIcons.group : OcIcons.shieldPerson,
                size: 18,
                color: colors.textSecondary,
              ),
            const SizedBox(width: OcSpace.s8),
            Expanded(
              child: EllipsisText(
                name,
                style: OcText.body.copyWith(
                  fontWeight: selected ? FontWeight.w600 : null,
                  color: selected ? colors.text : colors.textSecondary,
                ),
              ),
            ),
            if (count > 0) ...[
              const SizedBox(width: OcSpace.s6),
              Semantics(
                label: '$count set',
                excludeSemantics: true,
                child: Container(
                  constraints: const BoxConstraints(minWidth: 18),
                  padding: const EdgeInsets.symmetric(horizontal: 5),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    border: Border.all(color: colors.border),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Text(
                    '$count',
                    style: OcText.meta.copyWith(color: colors.textMuted),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// A role or member in the search results.
class _TargetTile extends StatelessWidget {
  const _TargetTile({
    required this.label,
    required this.member,
    required this.onTap,
  });

  final String label;
  final bool member;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    return Hoverable(
      onTap: onTap,
      semanticLabel: label,
      builder: (context, state) => AnimatedContainer(
        duration: OcMotion.of(context).hover,
        height: 34,
        margin: const EdgeInsets.only(bottom: 2),
        padding: const EdgeInsets.symmetric(horizontal: OcSpace.s8),
        decoration: BoxDecoration(
          color: state.active ? colors.hover : null,
          borderRadius: BorderRadius.circular(OcRadius.row),
        ),
        child: Row(
          children: [
            Icon(
              member ? OcIcons.person : OcIcons.shieldPerson,
              size: 16,
              color: colors.textSecondary,
            ),
            const SizedBox(width: OcSpace.s8),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: OcText.body.copyWith(color: colors.text),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

typedef _Candidate = ({OverwriteTargetKind kind, int id, String name});

/// Searches the roles and members that have no overwrite here yet.
class TargetPicker extends StatefulWidget {
  const TargetPicker({super.key, required this.roles, required this.members});

  final List<Role> roles;
  final List<Member> members;

  @override
  State<TargetPicker> createState() => _TargetPickerState();
}

class _TargetPickerState extends State<TargetPicker> {
  final _query = TextEditingController();

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  void _pick(_Candidate candidate) => Navigator.pop<OverwriteRef>(context, (
    kind: candidate.kind,
    id: candidate.id,
  ));

  /// Roles, then members by name, that match the search.
  ({List<_Candidate> roles, List<_Candidate> members}) _matches(String text) {
    final query = text.trim().toLowerCase();
    bool matches(String name) => name.toLowerCase().contains(query);
    return (
      roles: [
        for (final role in widget.roles)
          if (matches(role.name))
            (kind: OverwriteTargetKind.role, id: role.id, name: role.name),
      ],
      members: [
        for (final member in widget.members)
          if (matches(member.displayName))
            (
              kind: OverwriteTargetKind.member,
              id: member.id,
              name: member.displayName,
            ),
      ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase())),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final query = _query.text.trim();
    final (:roles, :members) = _matches(query);
    final results = [...roles, ...members];
    Widget header(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(
        OcSpace.s8,
        OcSpace.s8,
        OcSpace.s8,
        OcSpace.s4,
      ),
      child: Text(text, style: OcText.label.copyWith(color: colors.textMuted)),
    );
    return SizedBox(
      width: 260,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          OcTextField(
            controller: _query,
            autofocus: true,
            hint: 'Search roles and members',
            prefixIcon: OcIcons.search,
            semanticLabel: 'Search roles and members',
            onChanged: (_) => setState(() {}),
            onSubmitted: (text) {
              final (:roles, :members) = _matches(text);
              if ([...roles, ...members].firstOrNull case final first?) {
                _pick(first);
              }
            },
          ),
          const SizedBox(height: OcSpace.s4),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 280),
            child: ListView(
              shrinkWrap: true,
              children: [
                if (roles.isNotEmpty) header('ROLES'),
                for (final candidate in roles)
                  _TargetTile(
                    label: candidate.name,
                    member: false,
                    onTap: () => _pick(candidate),
                  ),
                if (members.isNotEmpty) header('MEMBERS'),
                for (final candidate in members)
                  _TargetTile(
                    label: candidate.name,
                    member: true,
                    onTap: () => _pick(candidate),
                  ),
                if (results.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(OcSpace.s12),
                    child: Text(
                      query.isEmpty
                          ? 'Every role and member already has its own '
                                'permissions here.'
                          : 'No role or member matches.',
                      style: OcText.small.copyWith(color: colors.textMuted),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A hairline around a ghost button, so it shows on the page's background.
class OutlinedControl extends StatelessWidget {
  const OutlinedControl({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    position: DecorationPosition.foreground,
    decoration: BoxDecoration(
      border: Border.all(color: context.oc.border),
      // A dense button's corners.
      borderRadius: BorderRadius.circular(8),
    ),
    child: child,
  );
}
