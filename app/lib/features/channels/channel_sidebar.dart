import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/model/channel.dart';
import 'package:opencord/core/model/permissions.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/settings/local_prefs.dart';
import 'package:opencord/features/settings/channel_settings.dart';
import 'package:opencord/features/channels/channel_drag.dart';
import 'package:opencord/features/channels/channel_row.dart';
import 'package:opencord/features/channels/voice_channel_row.dart';
import 'package:opencord/features/dialogs/create_channel_dialog.dart';
import 'package:opencord/features/dialogs/invite_dialog.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_motion.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/hoverable.dart';
import 'package:opencord/ui/widgets/oc_menu.dart';
import 'package:opencord/ui/widgets/toast.dart';

export 'server_head.dart';

/// The channel sidebar (§4.2).
class ChannelSidebar extends ConsumerWidget {
  const ChannelSidebar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.oc;
    final server = ref.watch(currentServerProvider);
    return ColoredBox(
      color: colors.sidebar,
      child: server == null
          ? const SizedBox()
          : _ChannelList(serverKey: server),
    );
  }
}

/// What a right-click on the channel list offers, as in Discord: create a
/// text or voice channel, in [category] when on one, or a category, and
/// invite people. Empty for people who may do none of it.
List<OcMenuEntry> _createEntries(
  BuildContext context,
  WidgetRef ref,
  String serverKey, {
  Channel? category,
}) {
  final data = ref.read(serverProvider(serverKey)).data;
  final manage = data?.can(Permissions.manageChannels) ?? false;
  final invite = data?.can(Permissions.createInvite) ?? false;
  return [
    if (manage && category != null) ...[
      OcMenuItem(
        label: 'Edit category',
        icon: OcIcons.edit,
        onSelected: () =>
            openChannelSettings(context, ref, serverKey, category.id),
      ),
      OcMenuItem(
        label: 'Delete category',
        icon: OcIcons.delete,
        onSelected: () =>
            confirmDeleteChannel(context, ref, serverKey, category),
      ),
      const OcMenuDivider(),
    ],
    if (manage) ...[
      OcMenuItem(
        label: 'Create text channel',
        icon: OcIcons.tag,
        onSelected: () => showCreateChannel(
          context,
          serverKey: serverKey,
          parentId: category?.id,
        ),
      ),
      OcMenuItem(
        label: 'Create voice channel',
        icon: OcIcons.volumeUp,
        onSelected: () => showCreateChannel(
          context,
          serverKey: serverKey,
          parentId: category?.id,
          kind: ChannelKind.voice,
        ),
      ),
      OcMenuItem(
        label: 'Create category',
        icon: OcIcons.createNewFolder,
        onSelected: () => showCreateCategory(context, serverKey: serverKey),
      ),
    ],
    if (manage && invite) const OcMenuDivider(),
    if (invite)
      OcMenuItem(
        label: 'Invite people',
        icon: OcIcons.personAdd,
        onSelected: () => showInvitePeople(context, serverKey: serverKey),
      ),
  ];
}

Future<void> _showCreateMenu(
  BuildContext context,
  WidgetRef ref,
  String serverKey,
  Offset position, {
  Channel? category,
}) async {
  final entries = _createEntries(context, ref, serverKey, category: category);
  if (entries.isEmpty) return;
  await showOcMenu(context: context, position: position, entries: entries);
}

class _ChannelList extends ConsumerStatefulWidget {
  const _ChannelList({required this.serverKey});

  final String serverKey;

  @override
  ConsumerState<_ChannelList> createState() => _ChannelListState();
}

class _ChannelListState extends ConsumerState<_ChannelList> {
  final _scroll = ScrollController();
  late final _scroller = ChannelDragScroller(_scroll, () => context);

  /// A channel is being dragged (§16).
  bool _dragging = false;

  String get serverKey => widget.serverKey;

  @override
  void dispose() {
    _scroller.stop();
    _scroll.dispose();
    super.dispose();
  }

  /// Saves [order] as the positions of one group (§16 drag and drop).
  Future<void> _reorder(List<Channel> order) async {
    try {
      await ref.read(repositoryProvider).reorderChannels(serverKey, {
        for (final (index, channel) in order.indexed) channel.id: index,
      });
    } on RepoException catch (error) {
      if (mounted) showOcToast(context, error.message);
    }
  }

  /// Moves [moving] into [category] (null: outside every category), before
  /// or after [target] when it is dropped on a channel of its side, else
  /// at the end of its side (§16).
  Future<void> _drop(
    Channel moving,
    Channel? category, {
    Channel? target,
    bool after = false,
  }) async {
    final channels = ref.read(serverProvider(serverKey)).data?.channels;
    if (channels == null) return;
    final groups = channelTree(channels.values);
    final from = groups
        .where((group) => group.channels.any((c) => c.id == moving.id))
        .firstOrNull;
    final into = groups
        .where((group) => group.category?.id == category?.id)
        .firstOrNull;
    final side = [
      for (final channel in into?.channels ?? const <Channel>[])
        if (sameChannelSide(channel, moving)) channel,
    ];
    final order = [...side.where((c) => c.id != moving.id)];
    final at = target == null || !sameChannelSide(target, moving)
        ? order.length
        : order.indexWhere((c) => c.id == target.id) + (after ? 1 : 0);
    order.insert(at.clamp(0, order.length), moving);
    final changesCategory = from?.category?.id != category?.id;
    if (!changesCategory &&
        order.map((c) => c.id).join(',') == side.map((c) => c.id).join(',')) {
      return;
    }
    try {
      if (changesCategory) {
        await ref
            .read(repositoryProvider)
            .updateChannel(serverKey, moving.id, parentId: category?.id ?? 0);
      }
      await ref.read(repositoryProvider).reorderChannels(serverKey, {
        for (final (index, channel) in order.indexed) channel.id: index,
      });
    } on RepoException catch (error) {
      if (mounted) showOcToast(context, error.message);
    }
  }

  void _dragStarted() {
    setState(() => _dragging = true);
    _scroller.start();
  }

  void _dragEnded() {
    _scroller.stop();
    if (mounted) setState(() => _dragging = false);
  }

  static Widget _lift(Widget child, int index, Animation<double> animation) =>
      Material(type: MaterialType.transparency, child: child);

  @override
  Widget build(BuildContext context) {
    final channels = ref.watch(
      serverProvider(serverKey).select((s) => s.data?.channels),
    );
    if (channels == null) return const SizedBox();
    final manage =
        ref.watch(
          serverProvider(
            serverKey,
          ).select((s) => s.data?.can(Permissions.manageChannels)),
        ) ??
        false;
    final collapsed = ref.watch(collapsedCategoriesProvider);
    final current = ref.watch(currentChannelProvider);
    final voice = ref.watch(voiceSessionProvider);
    final inVoiceHere = voice.serverKey == serverKey ? voice.channelId : null;

    Widget source(Channel channel, Widget child) => ChannelDragSource(
      channel: channel,
      onStarted: _dragStarted,
      onMoved: _scroller.move,
      onEnded: _dragEnded,
      child: child,
    );

    /// A channel's row. People who may move channels drag it anywhere in
    /// the list, and drop others before or after it.
    Widget row(Channel channel, Channel? category) {
      final Widget view = channel.kind == ChannelKind.voice
          ? VoiceChannelRow(
              serverKey: serverKey,
              channel: channel,
              // A voice channel drags by its own line, so the people in it
              // can be dragged to other channels.
              dragHeader: manage ? (header) => source(channel, header) : null,
            )
          : ChannelRow(serverKey: serverKey, channel: channel);
      if (!manage) return KeyedSubtree(key: ValueKey(channel.id), child: view);
      return ChannelDropTarget(
        key: ValueKey(channel.id),
        channel: channel,
        onDrop: (moving, {required after}) =>
            _drop(moving, category, target: channel, after: after),
        child: channel.kind == ChannelKind.voice ? view : source(channel, view),
      );
    }

    List<Widget> rows(ChannelGroup group, {required bool folded}) => [
      // Collapsed categories still show the open channel and the voice
      // channel the user is in (§4.2).
      for (final channel in group.channels)
        if (!folded || channel.id == current || channel.id == inVoiceHere)
          row(channel, group.category),
    ];

    /// A group takes a channel dropped on it outside its rows.
    Widget target(Channel? category, Widget child) => manage
        ? ChannelGroupTarget(
            onDrop: (moving) => _drop(moving, category),
            child: child,
          )
        : child;

    final groups = channelTree(channels.values);
    final loose = groups.where((group) => group.category == null).firstOrNull;
    final categories = [
      for (final group in groups)
        if (group.category case final category?) (category, group),
    ];
    // Categories drag as blocks, their channels with them; channels drag
    // anywhere, into other categories too (§16). A right-click between
    // channels offers to create one.
    final list = ReorderableListView(
      scrollController: _scroll,
      padding: const EdgeInsets.only(top: 4, bottom: 8),
      buildDefaultDragHandles: false,
      proxyDecorator: _lift,
      header: loose == null
          ? (manage
                ? NoCategoryDropZone(
                    visible: _dragging,
                    onDrop: (moving) => _drop(moving, null),
                  )
                : null)
          : target(
              null,
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: rows(loose, folded: false),
              ),
            ),
      onReorderItem: (from, to) {
        final order = [for (final (category, _) in categories) category];
        final moved = order.removeAt(from);
        order.insert(to.clamp(0, order.length), moved);
        _reorder(order);
      },
      children: [
        for (final (index, (category, group)) in categories.indexed)
          KeyedSubtree(
            key: ValueKey(category.id),
            child: target(
              category,
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _CategoryRow(
                    serverKey: serverKey,
                    category: category,
                    collapsed: collapsed.contains(
                      categoryKey(serverKey, category.id),
                    ),
                    dragIndex: manage ? index : null,
                  ),
                  ...rows(
                    group,
                    folded: collapsed.contains(
                      categoryKey(serverKey, category.id),
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onSecondaryTapUp: (details) =>
          _showCreateMenu(context, ref, serverKey, details.globalPosition),
      child: list,
    );
  }
}

class _CategoryRow extends ConsumerStatefulWidget {
  const _CategoryRow({
    required this.serverKey,
    required this.category,
    required this.collapsed,
    this.dragIndex,
  });

  final String serverKey;
  final Channel category;
  final bool collapsed;
  final int? dragIndex;

  @override
  ConsumerState<_CategoryRow> createState() => _CategoryRowState();
}

class _CategoryRowState extends ConsumerState<_CategoryRow> {
  bool _hovered = false;
  bool _buttonFocused = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final manage =
        ref.watch(
          serverProvider(
            widget.serverKey,
          ).select((s) => s.data?.can(Permissions.manageChannels)),
        ) ??
        false;

    final canEdit = ref.watch(
      serverProvider(widget.serverKey).select(
        (s) => s.data != null && canEditChannel(s.data!, widget.category.id),
      ),
    );
    final showButtons = _hovered || _buttonFocused;

    final toggle = Hoverable(
      onTap: () => ref
          .read(collapsedCategoriesProvider.notifier)
          .toggle(widget.serverKey, widget.category.id),
      onSecondaryTap: (position) => _showCreateMenu(
        context,
        ref,
        widget.serverKey,
        position,
        category: widget.category,
      ),
      semanticLabel:
          '${widget.category.name}, ${widget.collapsed ? 'collapsed' : 'expanded'}',
      cursor: SystemMouseCursors.basic,
      builder: (context, state) => Row(
        children: [
          AnimatedRotation(
            turns: widget.collapsed ? -0.25 : 0,
            duration: OcMotion.of(context).morph,
            curve: OcMotion.curve,
            child: Icon(
              OcIcons.expandMore,
              size: 16,
              color: state.active ? colors.textSecondary : colors.textMuted,
            ),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              widget.category.name.toUpperCase(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: OcText.meta.copyWith(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.7,
                color: colors.textMuted,
              ),
            ),
          ),
        ],
      ),
    );

    final draggableToggle = widget.dragIndex == null
        ? toggle
        : ReorderableDragStartListener(index: widget.dragIndex!, child: toggle);

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 8, 12, 4),
        child: Row(
          children: [
            Expanded(child: draggableToggle),
            if (manage || canEdit)
              Focus(
                onFocusChange: (f) => setState(() => _buttonFocused = f),
                child: AnimatedOpacity(
                  opacity: showButtons ? 1.0 : 0.0,
                  duration: OcMotion.of(context).hover,
                  curve: OcMotion.curve,
                  child: IgnorePointer(
                    ignoring: !showButtons,
                    child: Row(
                      children: [
                        if (canEdit)
                          _CategoryButton(
                            key: const ValueKey('category-settings'),
                            icon: OcIcons.settings,
                            label: 'Edit ${widget.category.name}',
                            onTap: () => openChannelSettings(
                              context,
                              ref,
                              widget.serverKey,
                              widget.category.id,
                            ),
                          ),
                        if (manage)
                          _CategoryButton(
                            icon: OcIcons.add,
                            label: 'Create channel in ${widget.category.name}',
                            onTap: () => showCreateChannel(
                              context,
                              serverKey: widget.serverKey,
                              parentId: widget.category.id,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// A button at the end of a category row, shown while the row is hovered.
class _CategoryButton extends StatelessWidget {
  const _CategoryButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 20,
    height: 20,
    child: Hoverable(
      onTap: onTap,
      focusRadius: BorderRadius.circular(4),
      semanticLabel: label,
      builder: (context, state) =>
          Center(child: Icon(icon, size: 16, color: context.oc.textMuted)),
    ),
  );
}
