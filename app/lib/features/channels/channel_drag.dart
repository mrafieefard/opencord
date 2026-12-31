import 'dart:async';

import 'package:flutter/material.dart';

import 'package:opencord/core/model/channel.dart';
import 'package:opencord/features/channels/channel_row.dart';
import 'package:opencord/ui/motion/oc_animated_size.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_motion.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/ellipsis_text.dart';

/// A channel being dragged to another place in the channel list (§16),
/// possibly into another category or out of every category.
@immutable
class ChannelDrag {
  const ChannelDrag(this.channel);

  final Channel channel;
}

/// Voice channels sort after the other channels of a group (§4.2), so a
/// channel only takes a place among channels of its own side.
bool sameChannelSide(Channel a, Channel b) =>
    (a.kind == ChannelKind.voice) == (b.kind == ChannelKind.voice);

/// Lets people who may move channels drag [child] by the pointer.
class ChannelDragSource extends StatelessWidget {
  const ChannelDragSource({
    super.key,
    required this.channel,
    required this.child,
    this.onStarted,
    this.onMoved,
    this.onEnded,
  });

  final Channel channel;
  final Widget child;
  final VoidCallback? onStarted;

  /// Where the pointer is, in global coordinates.
  final ValueChanged<Offset>? onMoved;
  final VoidCallback? onEnded;

  @override
  Widget build(BuildContext context) => Draggable<ChannelDrag>(
    data: ChannelDrag(channel),
    dragAnchorStrategy: pointerDragAnchorStrategy,
    onDragStarted: onStarted,
    onDragUpdate: (details) => onMoved?.call(details.globalPosition),
    onDragEnd: (_) => onEnded?.call(),
    feedback: _ChannelDragFeedback(channel: channel),
    childWhenDragging: Opacity(opacity: 0.4, child: child),
    child: child,
  );
}

/// The channel being dragged, under the pointer.
class _ChannelDragFeedback extends StatelessWidget {
  const _ChannelDragFeedback({required this.channel});

  final Channel channel;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    return Transform.translate(
      offset: const Offset(OcSpace.s12, OcSpace.s4),
      child: Material(
        color: colors.elevated,
        borderRadius: BorderRadius.circular(OcRadius.row),
        elevation: 4,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: OcSpace.s8,
            vertical: OcSpace.s4,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ChannelLineIcon(
                kind: channel.kind,
                icon: channel.icon,
                selected: true,
              ),
              const SizedBox(width: OcSpace.s8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 200),
                child: EllipsisText(
                  channel.name,
                  style: OcText.small.copyWith(color: colors.text),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A channel others may be dropped before or after: the half of it the
/// pointer is over decides which, and a line shows where it will go.
/// Only takes channels of its own side (text or voice); others fall
/// through to the group around it.
class ChannelDropTarget extends StatefulWidget {
  const ChannelDropTarget({
    super.key,
    required this.channel,
    required this.onDrop,
    required this.child,
  });

  final Channel channel;
  final void Function(Channel moving, {required bool after}) onDrop;
  final Widget child;

  @override
  State<ChannelDropTarget> createState() => _ChannelDropTargetState();
}

class _ChannelDropTargetState extends State<ChannelDropTarget> {
  /// Null when nothing is over it, else whether the drop goes after it.
  bool? _after;

  void _moved(Offset global) {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    final after = box.globalToLocal(global).dy > box.size.height / 2;
    if (after != _after) setState(() => _after = after);
  }

  void _clear() {
    if (_after != null) setState(() => _after = null);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    return DragTarget<ChannelDrag>(
      onWillAcceptWithDetails: (details) =>
          details.data.channel.id != widget.channel.id &&
          sameChannelSide(details.data.channel, widget.channel),
      onMove: (details) => _moved(details.offset),
      onLeave: (_) => _clear(),
      onAcceptWithDetails: (details) {
        final after = _after ?? false;
        _clear();
        widget.onDrop(details.data.channel, after: after);
      },
      builder: (context, _, _) => Stack(
        clipBehavior: Clip.none,
        children: [
          widget.child,
          if (_after case final after?)
            Positioned(
              key: const ValueKey('channel-drop-line'),
              left: 8,
              right: 8,
              // In the 2 px gap under a row, or under the row above.
              top: after ? null : -2,
              bottom: after ? 0 : null,
              height: 2,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.accent,
                    borderRadius: BorderRadius.circular(1),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A category, or the channels outside every category, that takes a
/// dropped channel at the end of its side. Outlined while one is over it.
class ChannelGroupTarget extends StatelessWidget {
  const ChannelGroupTarget({
    super.key,
    required this.onDrop,
    required this.child,
  });

  final ValueChanged<Channel> onDrop;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    return DragTarget<ChannelDrag>(
      onAcceptWithDetails: (details) => onDrop(details.data.channel),
      builder: (context, candidates, _) => Stack(
        children: [
          child,
          Positioned.fill(
            child: IgnorePointer(
              child: AnimatedOpacity(
                opacity: candidates.isEmpty ? 0 : 1,
                duration: OcMotion.of(context).hover,
                child: Container(
                  key: candidates.isEmpty
                      ? null
                      : const ValueKey('channel-group-drop'),
                  margin: const EdgeInsets.symmetric(horizontal: 4),
                  decoration: BoxDecoration(
                    color: colors.text.withValues(alpha: 0.04),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: colors.textMuted, width: 1.5),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Where a channel goes to leave its category: grows in at the top of the
/// list while one is dragged and no channel is outside every category yet.
class NoCategoryDropZone extends StatelessWidget {
  const NoCategoryDropZone({
    super.key,
    required this.visible,
    required this.onDrop,
  });

  final bool visible;
  final ValueChanged<Channel> onDrop;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final motion = OcMotion.of(context);
    return OcAnimatedSize(
      duration: motion.hover,
      curve: OcMotion.curve,
      alignment: Alignment.topCenter,
      child: !visible
          ? const SizedBox(width: double.infinity)
          : DragTarget<ChannelDrag>(
              onAcceptWithDetails: (details) => onDrop(details.data.channel),
              builder: (context, candidates, _) => AnimatedContainer(
                key: const ValueKey('no-category-zone'),
                duration: motion.hover,
                height: ChannelRowView.height,
                margin: const EdgeInsets.fromLTRB(8, 4, 8, 6),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: candidates.isEmpty ? null : colors.selected,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: candidates.isEmpty ? colors.border : colors.text,
                  ),
                ),
                child: Text(
                  'No category',
                  style: OcText.small.copyWith(
                    color: candidates.isEmpty ? colors.textMuted : colors.text,
                  ),
                ),
              ),
            ),
    );
  }
}

/// Scrolls [controller] while a dragged channel is held near the top or
/// bottom edge of the list it scrolls.
class ChannelDragScroller {
  ChannelDragScroller(this.controller, this.list);

  final ScrollController controller;

  /// The list's context, to find its edges.
  final BuildContext Function() list;

  static const double _edge = 40;
  static const double _maxStep = 12;

  Offset? _pointer;
  Timer? _timer;

  void start() {
    _timer ??= Timer.periodic(const Duration(milliseconds: 16), (_) => _tick());
  }

  void move(Offset global) => _pointer = global;

  void stop() {
    _timer?.cancel();
    _timer = null;
    _pointer = null;
  }

  void _tick() {
    final pointer = _pointer;
    final box = list().findRenderObject();
    if (pointer == null || box is! RenderBox || !box.hasSize) return;
    if (!controller.hasClients) return;
    final y = box.globalToLocal(pointer).dy;
    final height = box.size.height;
    final double step;
    if (y < _edge) {
      step = -_maxStep * (1 - (y / _edge).clamp(0, 1));
    } else if (y > height - _edge) {
      step = _maxStep * (1 - ((height - y) / _edge).clamp(0, 1));
    } else {
      return;
    }
    final position = controller.position;
    final to = (position.pixels + step).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (to != position.pixels) controller.jumpTo(to);
  }
}
