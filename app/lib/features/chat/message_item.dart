import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import 'package:opencord/core/model/attachment.dart';
import 'package:opencord/core/model/message.dart';
import 'package:opencord/features/chat/attachments/download.dart';
import 'package:opencord/features/chat/hover_bar.dart';
import 'package:opencord/features/chat/message_actions.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/web_area_cover.dart';

/// Gives a message row's bubble the text selected in it, so the context
/// menu can offer to copy just that.
typedef SelectionChanged = void Function(String? selected);

/// A message row and what can be done to it (§4.5, §16):
///
/// * a hover bar beside the bubble, gone as soon as the pointer leaves the
///   row and the bar, as Discord's is;
/// * double-click to reply, except on buttons and links inside it;
/// * the context menu by right-click, on the message or one of its files
///   ([AttachmentTarget]), or Shift+F10 and the Menu key while
///   the row has keyboard focus.
///
/// Clicks are watched with a [Listener] rather than gesture recognizers, so
/// taps on reaction chips, links and quotes inside are never delayed.
class MessageItem extends StatefulWidget {
  const MessageItem({
    super.key,
    required this.message,
    required this.own,
    required this.first,
    required this.actions,
    required this.builder,
  });

  final Message message;
  final bool own;
  final bool first;
  final MessageActions actions;

  /// Builds the message line, reporting text selected inside it.
  final Widget Function(SelectionChanged onSelectionChanged) builder;

  /// The room above a group's first message, outside its highlight.
  static double gapAbove(bool first) => first ? OcSpace.s12 : 0;

  @override
  State<MessageItem> createState() => _MessageItemState();
}

class _MenuIntent extends Intent {
  const _MenuIntent();
}

/// Whether the pointer is on a message row or its hover bar, for rows that
/// change while hovered (a row shows the time and a background).
class MessageHover extends InheritedNotifier<ValueNotifier<bool>> {
  const MessageHover({
    super.key,
    required ValueNotifier<bool> hovered,
    required super.child,
  }) : super(notifier: hovered);

  static bool of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<MessageHover>()
          ?.notifier
          ?.value ??
      false;
}

/// Where the hover bar sits relative to the bubble.
typedef _Placement = ({Alignment target, Alignment follower, Offset offset});

class _MessageItemState extends State<MessageItem> {
  final _link = LayerLink();
  final _bubbleKey = GlobalKey();
  final _bar = OverlayPortalController();
  final _hovered = ValueNotifier(false);

  /// What a row with the keyboard focus reads instead of [_hovered].
  final _lit = ValueNotifier(true);

  /// As they were when the bar came up, so none moves under the pointer.
  List<String> _recent = const [];
  _Placement? _placement;
  bool _overRow = false;
  bool _overBar = false;
  var _popupOpen = false;
  bool _focused = false;
  String? _selection;

  DateTime? _lastDown;
  Offset? _lastDownAt;
  Offset? _secondaryDown;

  Message get _message => widget.message;

  bool get _hasBar =>
      _message.sendState != SendState.pending &&
      !_message.isSystem &&
      _barFor(_message).buttons > 0;

  @override
  void dispose() {
    _hovered.dispose();
    _lit.dispose();
    super.dispose();
  }

  void _show() {
    _hovered.value = true;
    if (!_hasBar || _bar.isShowing) return;
    _recent = widget.actions.recentReactions();
    _placement = _place();
    _bar.show();
  }

  /// The bar's actions for this message.
  HoverActionBar _barFor(Message message) {
    final actions = widget.actions;
    return HoverActionBar(
      recent: _recent,
      onQuickReact: actions.canReact(message)
          ? (emoji) => actions.quickReact(message, emoji)
          : null,
      pinned: message.pinned,
      onPin: actions.canPin(message) ? () => actions.togglePin(message) : null,
      onCopyText: message.content.isEmpty
          ? null
          : () => actions.copyText(message, selection: _selection),
      onCopyLink: message.sendState == SendState.sent
          ? () => actions.copyLink(message)
          : null,
      onCopyId: message.sendState == SendState.sent
          ? () => actions.copyId(message)
          : null,
      onDelete: actions.canDelete(message)
          ? () => _holdFor(actions.delete(message))
          : null,
      onReact: actions.canReact(message)
          ? (anchor) => _holdFor(actions.react(message, anchor: anchor))
          : null,
      onEdit: actions.canEdit(message) ? () => actions.edit(message) : null,
      onReply: actions.canReply(message) ? () => actions.reply(message) : null,
      onMore: (anchor) => _holdFor(
        actions.showMenu(
          message,
          position: anchor.bottomLeft,
          selection: _selection,
        ),
      ),
    );
  }

  /// Centred on the highlight's top edge at the right; on its bottom edge
  /// when the top has scrolled away.
  _Placement _place() {
    final overlay = Overlay.of(context).context.findRenderObject();
    final line = _bubbleKey.currentContext?.findRenderObject();
    final gap = MessageItem.gapAbove(widget.first);
    var bottom = false;
    if (overlay is RenderBox && line is RenderBox && line.hasSize) {
      final top = line.localToGlobal(Offset.zero, ancestor: overlay).dy;
      bottom =
          top + gap <
          HoverActionBar.height - HoverActionBar.overlap + OcSpace.s4;
    }
    return (
      target: Alignment(1, bottom ? 1 : -1),
      follower: Alignment(1, bottom ? -1 : 1),
      offset: Offset(
        -OcSpace.s16,
        bottom ? -HoverActionBar.overlap : gap + HoverActionBar.overlap,
      ),
    );
  }

  /// Keeps the row lit and its bar up while [popup], opened from them, is.
  Future<void> _holdFor(Future<void> popup) async {
    _popupOpen = true;
    try {
      await popup;
    } finally {
      _popupOpen = false;
      if (mounted) _scheduleHide();
    }
  }

  /// Hides the bar once the pointer event that left has been handled:
  /// leaving the row for its bar enters the bar in the same event.
  void _scheduleHide() {
    scheduleMicrotask(() {
      if (!mounted || _overRow || _overBar || _popupOpen) return;
      _hovered.value = false;
      if (_bar.isShowing) _bar.hide();
    });
  }

  HitTestResult _hitTest(Offset position) {
    final result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(
      result,
      position,
      View.of(context).viewId,
    );
    return result;
  }

  /// The file at [position], if any ([AttachmentTarget]).
  Attachment? _attachmentAt(Offset position) {
    for (final entry in _hitTest(position).path) {
      if (entry.target case RenderMetaData(
        metaData: final Attachment attachment,
      )) {
        return attachment;
      }
    }
    return null;
  }

  /// Whether [position] is on something clickable inside the message: a
  /// reaction chip, a link, the reply quote.
  bool _onControl(Offset position) {
    return _hitTest(position).path.any(
      (entry) =>
          entry.target is MouseTrackerAnnotation &&
          (entry.target as MouseTrackerAnnotation).cursor ==
              SystemMouseCursors.click,
    );
  }

  void _onPointerDown(PointerDownEvent event) {
    if (event.buttons == kSecondaryMouseButton) {
      _secondaryDown = event.position;
      return;
    }
    if (event.buttons != kPrimaryButton) return;
    // The clock rather than event time stamps, which tests leave at zero.
    final now = clock.now();
    final last = _lastDown;
    final quick =
        last != null &&
        now.difference(last) <= kDoubleTapTimeout &&
        (event.position - _lastDownAt!).distance <= kDoubleTapSlop;
    _lastDown = now;
    _lastDownAt = event.position;
    if (quick && !_onControl(event.position)) {
      _lastDown = null;
      if (widget.actions.canReply(_message)) widget.actions.reply(_message);
    }
  }

  void _onPointerUp(PointerUpEvent event) {
    final down = _secondaryDown;
    _secondaryDown = null;
    if (down == null || (event.position - down).distance > kTouchSlop) return;
    // A file's menu is the message's, with the file's own items first.
    final attachment = _attachmentAt(event.position);
    if (attachment == null && _onControl(event.position)) return;
    _show();
    // Once the text has had the press too: pressed off its selection, it
    // lets go of it, and the menu offers only what is still selected.
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (!mounted) return;
        _holdFor(
          widget.actions.showMenu(
            _message,
            position: event.position,
            selection: _selection,
            attachment: attachment,
          ),
        );
      })
      ..ensureVisualUpdate();
  }

  void _menuFromKeyboard() {
    final box = context.findRenderObject()! as RenderBox;
    _show();
    _holdFor(
      widget.actions.showMenu(
        _message,
        position: box.localToGlobal(box.size.center(Offset.zero)),
        selection: _selection,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final message = _message;
    final anchored = CompositedTransformTarget(
      link: _link,
      child: KeyedSubtree(
        key: _bubbleKey,
        child: widget.builder((selected) => _selection = selected),
      ),
    );
    return OverlayPortal(
      controller: _bar,
      overlayChildBuilder: (context) => Positioned(
        left: 0,
        top: 0,
        child: CompositedTransformFollower(
          link: _link,
          showWhenUnlinked: false,
          targetAnchor: _placement?.target ?? Alignment.topRight,
          followerAnchor: _placement?.follower ?? Alignment.topLeft,
          offset: _placement?.offset ?? Offset.zero,
          child: MouseRegion(
            onEnter: (_) {
              _overBar = true;
              _show();
            },
            onExit: (_) {
              _overBar = false;
              _scheduleHide();
            },
            child: WebAreaCover(onlyShows: true, child: _barFor(message)),
          ),
        ),
      ),
      child: FocusableActionDetector(
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.f10, shift: true): _MenuIntent(),
          SingleActivator(LogicalKeyboardKey.contextMenu): _MenuIntent(),
        },
        actions: {
          _MenuIntent: CallbackAction<_MenuIntent>(
            onInvoke: (_) => _menuFromKeyboard(),
          ),
        },
        // The keyboard's place is lit as a hovered row is.
        onShowFocusHighlight: (value) => setState(() => _focused = value),
        child: MouseRegion(
          onEnter: (_) {
            _overRow = true;
            _show();
          },
          onExit: (_) {
            _overRow = false;
            _scheduleHide();
          },
          child: Listener(
            onPointerDown: _onPointerDown,
            onPointerUp: _onPointerUp,
            child: MessageHover(
              hovered: _focused ? _lit : _hovered,
              child: anchored,
            ),
          ),
        ),
      ),
    );
  }
}
