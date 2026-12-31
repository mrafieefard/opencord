import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/hotkeys.dart';
import 'package:opencord/core/model/voice.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/settings/local_prefs.dart';
import 'package:opencord/features/home/friend_rows.dart';
import 'package:opencord/features/shell/shell_keys.dart';
import 'package:opencord/features/shell/title_crumb.dart';
import 'package:opencord/features/tabs/tab_badge.dart';
import 'package:opencord/features/tabs/tab_layout.dart';
import 'package:opencord/features/tabs/voice_tabs.dart';
import 'package:opencord/ui/motion/oc_spring.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/theme/oc_theme.dart';
import 'package:opencord/ui/widgets/channel_glyph.dart';
import 'package:opencord/core/model/channel_kind.dart';

/// Opens a tab's menu (Task 14 sets it); null, right-click does nothing.
typedef TabMenuOpener =
    Future<void> Function(
      BuildContext context,
      WidgetRef ref,
      int tabId,
      Offset? at,
    );

/// The crumb's name is capped wider than a tab's.
const _crumbNameMax = 240.0;

/// The crumb takes at most this much of the row, as before tabs; past it
/// the server's and channel's names each get half of what's left.
const _crumbWidthFactor = 0.56;

/// The crumb's gaps, and all of it but its two names and the slash:
/// `[avatar 20][7][server][7][/][7][glyph 16][7][name]`.
const _crumbGap = 7.0, _crumbFixed = 64.0;

/// A scrolled strip fades out over this at a side with tabs hidden past it.
const _edgeFade = 12.0;

/// A label change cross-fades over this, with no bounce.
const _fade = OcSpring(0.16, 0);

/// The tab strip of the title row (voice tabs §3.1): the crumb at the
/// window's centre with one tab, tabs after the arrows with two or more,
/// and every move between them on springs.
class VoiceTabStrip extends ConsumerStatefulWidget {
  const VoiceTabStrip({super.key, required this.bounds, this.onMenu});

  final StripBounds bounds;
  final TabMenuOpener? onMenu;

  @override
  ConsumerState<VoiceTabStrip> createState() => _VoiceTabStripState();
}

/// One value moving on an [OcSpring]: a new target starts from where it
/// is, at the speed it has.
class _Spring {
  _Spring(this.value) : target = value;

  double value;
  double target;
  Simulation? _simulation;
  double _start = 0;

  bool get moving => _simulation != null;

  /// Returns whether it now moves.
  bool go(double to, OcSpring spring, double now, {bool snap = false}) {
    if (snap) {
      value = target = to;
      _simulation = null;
      return false;
    }
    if (to == target && (moving || value == to)) return moving;
    final velocity = _simulation?.dx(now - _start) ?? 0;
    target = to;
    _simulation = spring.simulation(value, to, velocity);
    _start = now;
    return true;
  }

  void step(double now) {
    final simulation = _simulation;
    if (simulation == null) return;
    final t = now - _start;
    if (simulation.isDone(t)) {
      value = target;
      _simulation = null;
    } else {
      value = simulation.x(t);
    }
  }
}

class _FaceMotion {
  _FaceMotion(
    this.face,
    this.serverNatural,
    this.slashWidth,
    this.natural, {
    required double opacity,
  }) : serverWidth = serverNatural,
       opacity = _Spring(opacity);

  final TabFace face;

  /// The server's name as wide as it wants to be, and as it is shown.
  final double serverNatural;
  double serverWidth;
  final double slashWidth;
  final double natural;
  double nameWidth = 0;
  final _Spring opacity;

  /// The server's name, its gap and the slash: what the crumb has before
  /// the glyph that a tab hasn't.
  double get midWidth =>
      face.mid.isEmpty ? 0 : serverWidth + _crumbGap + slashWidth;
}

class _TabMotion {
  _TabMotion(this.id);

  final int id;
  final x = _Spring(0), m = _Spring(0), opacity = _Spring(1);
  final scale = _Spring(1), nameWidth = _Spring(0), midWidth = _Spring(0);
  final faces = <_FaceMotion>[];
  bool closing = false;

  _FaceMotion? get face => faces.isEmpty ? null : faces.last;

  Iterable<_Spring> get springs => [
    x,
    m,
    opacity,
    scale,
    nameWidth,
    midWidth,
    for (final face in faces) face.opacity,
  ];
}

class _VoiceTabStripState extends ConsumerState<VoiceTabStrip>
    with TickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  final _motions = <int, _TabMotion>{};
  final _pillX = _Spring(0),
      _pillWidth = _Spring(28),
      _pillOpacity = _Spring(0);

  /// How far the tabs are scrolled left, when they run past the strip's end
  /// by [_overflow] (six tabs on Windows at the narrowest window).
  final _scroll = _Spring(0);
  double _overflow = 0;
  int? _lastFront;
  StripBounds? _lastBounds;

  /// Seconds on the strip's own clock, which runs while anything moves.
  double _base = 0, _now = 0;
  List<int> _lastIds = const [];
  bool _started = false;

  @override
  void dispose() {
    _ticker.dispose();
    _pulse.dispose();
    super.dispose();
  }

  void _tick(Duration elapsed) {
    _now = _base + elapsed.inMicroseconds / Duration.microsecondsPerSecond;
    var moving = false;
    for (final spring in _allSprings) {
      spring.step(_now);
      moving |= spring.moving;
    }
    _motions.removeWhere((_, t) => t.closing && !t.opacity.moving);
    for (final motion in _motions.values) {
      motion.faces.removeWhere(
        (f) => f != motion.face && !f.opacity.moving && f.opacity.value < .01,
      );
    }
    if (!moving) {
      _ticker.stop();
      _base = _now;
    }
    setState(() {});
  }

  Iterable<_Spring> get _allSprings => [
    _scroll,
    _pillX,
    _pillWidth,
    _pillOpacity,
    for (final motion in _motions.values) ...motion.springs,
  ];

  void _kick() {
    if (!_ticker.isActive) _ticker.start();
  }

  bool get _reduced => MediaQuery.disableAnimationsOf(context);

  void _go(_Spring spring, double to, OcSpring with_, {bool snap = false}) {
    if (spring.go(to, with_, _now, snap: snap || _reduced)) _kick();
  }

  double _textWidth(String text, TextStyle style) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }

  TextStyle get _midStyle => OcText.body.copyWith(
    fontSize: 13,
    fontWeight: FontWeight.w500,
    height: 1.25,
  );

  TextStyle get _nameStyle => OcText.bodyStrong.copyWith(
    fontSize: 13,
    fontWeight: FontWeight.w600,
    height: 1.25,
  );

  /// The face a tab wants: the crumb's with one tab, else its call's or its
  /// text place's.
  TabFace? _faceOf(VoiceTab tab, OwnCall? call, TabFace? crumb) {
    if (crumb != null) return crumb;
    if (call != null) {
      final data = ref.watch(serverProvider(call.serverKey)).data;
      return TabFace(
        key: 'call|${call.serverKey}|${call.channelId}',
        avatar: FaceAvatar.server,
        serverKey: call.serverKey,
        mid: data?.info.name ?? '',
        glyph: channelIcon(
          ChannelKind.voice,
          data?.channels[call.channelId]?.icon ?? '',
        ),
        name: data?.channels[call.channelId]?.name ?? '',
      );
    }
    switch (tab.text) {
      case TextChannelPlace(:final serverKey, :final channelId):
        final data = ref.watch(serverProvider(serverKey)).data;
        final channel = data?.channels[channelId];
        return TabFace(
          key: 'text|$serverKey|$channelId',
          avatar: FaceAvatar.server,
          serverKey: serverKey,
          mid: data?.info.name ?? '',
          glyph: channel == null
              ? OcIcons.tag
              : channelIcon(channel.kind, channel.icon),
          name: channel?.name ?? '',
        );
      case ConversationPlace(:final peer):
        return TabFace(
          key: 'peer|$peer',
          avatar: FaceAvatar.contact,
          peer: peer,
          mid: '',
          name: ref.watch(contactNameProvider(peer)),
        );
      case FriendsPlace() || null:
        return const TabFace(
          key: 'friends',
          avatar: FaceAvatar.home,
          mid: 'Private messages',
          glyph: OcIcons.group,
          name: 'Friends',
        );
    }
  }

  void _setFace(_TabMotion motion, TabFace face, {required bool snap}) {
    final current = motion.face;
    if (current != null && current.face == face) return;
    final next = _FaceMotion(
      face,
      face.mid.isEmpty ? 0 : _textWidth(face.mid, _midStyle),
      face.mid.isEmpty ? 0 : _textWidth('/', _midStyle),
      _textWidth(face.name, _nameStyle) + 1,
      opacity: current == null || snap ? 1 : 0,
    );
    if (current != null) _go(current.opacity, 0, _fade, snap: snap);
    if (snap) {
      motion.faces.clear();
    } else {
      _go(next.opacity, 1, _fade);
    }
    motion.faces.add(next);
  }

  /// Moves every value towards where the tabs now belong.
  void _place(
    double width,
    List<VoiceTab> tabs,
    int front,
    Map<int, TabFace> faces,
  ) {
    final ids = [for (final tab in tabs) tab.id];
    final snap = !_started;
    final removed = _lastIds.where((id) => !ids.contains(id)).toList();
    final born = _started
        ? ids.where((id) => !_motions.containsKey(id)).toList()
        : const <int>[];
    final closing = removed.isNotEmpty;
    final c = closing ? OcSpring.paneOut : OcSpring.move;
    for (final id in removed) {
      final motion = _motions[id];
      if (motion == null) continue;
      motion.closing = true;
      _go(motion.opacity, 0, OcSpring.paneOut);
      _go(motion.scale, .85, OcSpring.paneOut);
    }
    final bounds = widget.bounds;
    for (final tab in tabs) {
      final motion = _motions.putIfAbsent(tab.id, () => _TabMotion(tab.id));
      final face = faces[tab.id];
      if (face != null) {
        _setFace(motion, face, snap: snap || born.contains(tab.id));
      }
    }
    if (ids.length == 1) {
      final motion = _motions[ids.single]!;
      final face = motion.face;
      if (face == null) return;
      final half = math.max(
        0.0,
        (width * _crumbWidthFactor - _crumbFixed - face.slashWidth) / 2,
      );
      face.serverWidth = math.min(face.serverNatural, half);
      face.nameWidth = math.min(math.min(face.natural, _crumbNameMax), half);
      final crumbWidth = 57 + face.midWidth + face.nameWidth;
      final x = width / 2 - crumbWidth / 2;
      _go(motion.m, 0, c, snap: snap);
      _go(motion.x, x, c, snap: snap);
      _go(motion.nameWidth, face.nameWidth, c, snap: snap);
      _go(motion.midWidth, face.midWidth, c, snap: snap);
      _go(_pillOpacity, 0, c, snap: snap);
      _go(_pillX, x, c, snap: snap);
      _go(_pillWidth, crumbWidth, c, snap: snap);
      _overflow = 0;
      _go(_scroll, 0, c, snap: snap);
      return;
    }
    final slots = layoutTabs(
      naturalNameWidths: [
        for (final id in ids) _motions[id]!.face?.natural ?? 0,
      ],
      bounds: bounds,
    );
    _overflow = overflowOf(slots, bounds);
    final frontIndex = ids.indexOf(front);
    final changed =
        front != _lastFront ||
        bounds != _lastBounds ||
        !listEquals(ids, _lastIds);
    if (changed && frontIndex >= 0) {
      // The front tab is always in view; a scroll the user made stays
      // until the tabs or the front change.
      _go(
        _scroll,
        scrollToShow(
          slots[frontIndex],
          scroll: _scroll.target,
          bounds: bounds,
          overflow: _overflow,
        ),
        c,
        snap: snap,
      );
    } else if (_scroll.target > _overflow) {
      _go(_scroll, _overflow, c, snap: snap);
    }
    final fromCrumb = _lastIds.length == 1 && ids.length > 1;
    for (final (index, id) in ids.indexed) {
      final motion = _motions[id]!;
      final slot = slots[index];
      motion.face?.nameWidth = slot.nameWidth;
      if (born.contains(id)) {
        // Born at the +: it grows out of it and slides to its place. Its
        // x is in the scrolled strip, so the scroll is added back.
        final x = bounds.plusX + plusWidth / 2 - slot.width / 2 + _scroll.value;
        motion.x.go(x, OcSpring.move, _now, snap: true);
        motion.m.go(1, OcSpring.move, _now, snap: true);
        motion.nameWidth.go(slot.nameWidth, OcSpring.move, _now, snap: true);
        motion.midWidth.go(motion.face?.midWidth ?? 0, c, _now, snap: true);
        motion.scale.go(.55, OcSpring.pop, _now, snap: true);
        motion.opacity.go(0, _fade, _now, snap: true);
        _go(motion.scale, 1, OcSpring.pop);
        _go(motion.opacity, 1, _fade);
        if (fromCrumb) {
          _pillX.go(bounds.plusX, c, _now, snap: true);
          _pillWidth.go(plusWidth, c, _now, snap: true);
          _pillOpacity.go(1, c, _now, snap: true);
        }
      }
      if (motion.closing) {
        // Reopened while fading out.
        motion.closing = false;
        _go(motion.opacity, 1, _fade);
        _go(motion.scale, 1, OcSpring.pop);
      }
      _go(motion.m, 1, c, snap: snap);
      _go(motion.x, slot.x, c, snap: snap);
      _go(motion.nameWidth, slot.nameWidth, c, snap: snap);
      _go(motion.midWidth, motion.face?.midWidth ?? 0, c, snap: snap);
      if (id == front) {
        _go(_pillOpacity, 1, _fade, snap: snap);
        _go(_pillX, slot.x, c, snap: snap);
        _go(_pillWidth, slot.width, c, snap: snap);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final tabsState = ref.watch(voiceTabsProvider);
    final calls = ref.watch(voiceCallsProvider);
    final tabs = tabsState.tabs;
    final crumb = tabs.length == 1 ? watchCrumbFace(ref) : null;
    final faces = <int, TabFace>{
      for (final tab in tabs) tab.id: ?_faceOf(tab, calls.byTab[tab.id], crumb),
    };
    final pushToTalk =
        ref.watch(audioSettingsProvider.select((a) => a.inputMode)) ==
        InputMode.pushToTalk;
    final width = MediaQuery.sizeOf(context).width;
    _place(width, tabs, tabsState.front, faces);
    _lastIds = [for (final tab in tabs) tab.id];
    _lastFront = tabsState.front;
    _lastBounds = widget.bounds;
    _started = true;
    final one = tabs.length == 1;
    final reduced = _reduced;

    final order = [
      for (final motion in _motions.values)
        if (motion.closing) motion,
      for (final tab in tabs) ?_motions[tab.id],
    ];
    final talking = <int>{};
    final children = <Widget>[
      Positioned(
        left: _pillX.value - _scroll.value,
        top: 6,
        width: math.max(0, _pillWidth.value),
        height: 28,
        child: IgnorePointer(
          child: Opacity(
            opacity: _pillOpacity.value.clamp(0, 1),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.isDark ? colors.selected : colors.surface,
                borderRadius: BorderRadius.circular(8),
                boxShadow: OcShadows.tab(colors),
              ),
            ),
          ),
        ),
      ),
      for (final motion in order)
        if (motion.face != null)
          _tab(
            motion,
            calls: calls,
            call: calls.byTab[motion.id],
            front: motion.id == tabsState.front,
            one: one,
            pushToTalk: pushToTalk,
            talking: talking,
          ),
    ];
    if (talking.isNotEmpty && !reduced) {
      if (!_pulse.isAnimating) _pulse.repeat(reverse: true);
    } else if (_pulse.isAnimating) {
      _pulse.stop();
      _pulse.value = 0;
    }
    final stack = Stack(clipBehavior: Clip.none, children: children);
    if (_overflow <= 0 && _scroll.value <= 0) return stack;
    // Scrolled, the tabs are cut at the strip's ends, and only what shows
    // takes the pointer.
    final bounds = widget.bounds;
    final solid = colors.text.withValues(alpha: 1);
    return Listener(
      onPointerSignal: _onWheel,
      onPointerPanZoomUpdate: (event) => _scrollBy(-_major(event.panDelta)),
      child: ClipRect(
        clipper: _StripClip(bounds),
        // A side with tabs hidden past it fades out.
        child: ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (rect) {
            final w = math.max(1.0, rect.width);
            final left = _scroll.value > .5 ? _edgeFade : 0.0;
            final right = _scroll.value < _overflow - .5 ? _edgeFade : 0.0;
            return LinearGradient(
              // Only the mask's alpha counts.
              colors: [Colors.transparent, solid, solid, Colors.transparent],
              stops: [
                bounds.start / w,
                (bounds.start + left) / w,
                (bounds.end - right) / w,
                bounds.end / w,
              ],
            ).createShader(rect);
          },
          child: stack,
        ),
      ),
    );
  }

  /// The larger of a delta's two directions: a plain wheel scrolls the
  /// strip too.
  static double _major(Offset delta) =>
      delta.dx.abs() > delta.dy.abs() ? delta.dx : delta.dy;

  void _onWheel(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    GestureBinding.instance.pointerSignalResolver.register(
      event,
      (event) => _scrollBy(_major((event as PointerScrollEvent).scrollDelta)),
    );
  }

  void _scrollBy(double delta) {
    final to = (_scroll.target + delta).clamp(0.0, _overflow);
    if (to == _scroll.target) return;
    setState(() => _scroll.go(to, OcSpring.move, _now, snap: true));
  }

  Widget _tab(
    _TabMotion motion, {
    required VoiceCallsState calls,
    required OwnCall? call,
    required bool front,
    required bool one,
    required bool pushToTalk,
    required Set<int> talking,
  }) {
    final colors = context.oc;
    final m = motion.m.value.clamp(0.0, 1.0);
    final nw = motion.nameWidth.value;
    final width = _lerp(57 + motion.midWidth.value + nw, tabFixedWidth + nw, m);
    final live = call != null && calls.live?.tabId == call.tabId;
    final heard = call != null && !live && calls.hears(call);
    final held = call != null && !live && !heard;
    final self = call == null
        ? null
        : ref.watch(
            serverProvider(call.serverKey).select((s) => s.data?.self.id),
          );
    final selfInCall = call == null
        ? null
        : ref
              .watch(voiceProvider(call.serverKey))[call.channelId]
              ?.where((p) => p.userId == self)
              .firstOrNull;
    final isTalking =
        live &&
        pushToTalk &&
        ref.watch(
          speakingProvider(call.serverKey).select((s) => s.contains(self)),
        );
    if (isTalking) talking.add(motion.id);
    final badge = call == null || one
        ? null
        : tabBadgeOf(
            calls,
            call,
            colors: colors,
            pushToTalk: pushToTalk,
            talking: isTalking,
            talkKey: _talkKey(),
          );
    final face = motion.face!.face;
    final place = call != null
        ? '${face.name} · ${face.mid}'
        : face.avatar == FaceAvatar.server
        ? '#${face.name} · ${face.mid}'
        : face.name;
    final tooltip = [
      place,
      ?badge?.$3,
      if (call != null) ?pauseLineOf(selfInCall),
    ].join('\n');
    final nameColor = one || front
        ? colors.text
        : held
        ? colors.textMuted
        : colors.textSecondary;
    final glyphColor = live || heard
        ? colors.voice
        : held
        ? colors.textMuted
        : colors.textSecondary;
    final avatarBackground = Color.lerp(
      colors.selected,
      colors.avatarShades[2],
      m,
    );

    final faces = [
      for (final f in motion.faces)
        Opacity(
          opacity: f.opacity.value.clamp(0, 1),
          child: _face(
            f,
            m: m,
            avatarBackground: avatarBackground!,
            // A crumb's face keeps the crumb's colours while it fades.
            nameColor: f.face.key.startsWith('crumb|')
                ? colors.text
                : nameColor,
            glyphColor: one || f.face.key.startsWith('crumb|')
                ? colors.textSecondary
                : glyphColor,
          ),
        ),
    ];
    final slotX = _lerp(57 + motion.midWidth.value, 51, m) + nw + 6;
    final content = Stack(
      clipBehavior: Clip.none,
      children: [
        ...faces,
        Positioned(
          left: slotX,
          top: 6,
          width: 16,
          height: 16,
          child: Opacity(
            opacity: ((m - .5) * 2).clamp(0.0, 1.0),
            child: _Slot(
              badge: badge,
              pulse: isTalking ? _pulse : null,
              onClose: one
                  ? null
                  : () => ref.read(voiceTabsProvider.notifier).close(motion.id),
            ),
          ),
        ),
      ],
    );
    final tab = SizedBox(width: math.max(0, width), height: 28, child: content);
    return Positioned(
      key: ValueKey('tab-${motion.id}'),
      left: motion.x.value - _scroll.value,
      top: 6,
      width: math.max(0, width),
      height: 28,
      child: Opacity(
        opacity: motion.opacity.value.clamp(0, 1),
        child: Transform.scale(
          scale: motion.scale.value,
          child: one
              // The crumb shows where you are; the row drags through it.
              ? IgnorePointer(
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      tab,
                      // The crumb's own row, 20 tall, for the frame checks:
                      // without the name's 1 px of slack.
                      Positioned(
                        left: 0,
                        top: 4,
                        width: math.max(0, width - 1),
                        height: 20,
                        child: const SizedBox(key: ShellKeys.crumb),
                      ),
                    ],
                  ),
                )
              : _TabTarget(
                  key: ValueKey('tab-target-${motion.id}'),
                  front: front,
                  closing: motion.closing,
                  tooltip: tooltip,
                  onActivate: () =>
                      ref.read(voiceTabsProvider.notifier).activate(motion.id),
                  onMenu: widget.onMenu == null
                      ? null
                      : (at) => widget.onMenu!(context, ref, motion.id, at),
                  child: tab,
                ),
        ),
      ),
    );
  }

  /// The push-to-talk key's name, for the tooltip.
  String _talkKey() {
    final keys = ref
        .watch(keybindsProvider)
        .of(HotkeyAction.pushToTalk)
        .map((k) => Accelerator.parse(k.keys))
        .nonNulls
        .firstOrNull;
    if (keys == null) return 'the talk key';
    return keys.label(mac: Theme.of(context).platform == TargetPlatform.macOS);
  }

  Widget _face(
    _FaceMotion f, {
    required double m,
    required Color avatarBackground,
    required Color nameColor,
    required Color glyphColor,
  }) {
    final colors = context.oc;
    final face = f.face;
    final avatarScale = 1 - .1 * m;
    final avatarLeft = 6 * m;
    final glyphLeft = _lerp(34 + f.midWidth, 30, m);
    final nameLeft = glyphLeft + 16 + _lerp(7, 5, m);
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned(
          left: avatarLeft,
          top: 4 + m,
          child: Transform.scale(
            scale: avatarScale,
            alignment: Alignment.topLeft,
            child: faceAvatar(context, face, background: avatarBackground),
          ),
        ),
        if (face.mid.isNotEmpty)
          Positioned(
            left: avatarLeft + 20 * avatarScale + 7,
            top: 0,
            height: 28,
            child: Opacity(
              opacity: (1 - m * 2.5).clamp(0.0, 1.0),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: f.serverWidth,
                    child: Text(
                      face.mid,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: _midStyle.copyWith(color: colors.textSecondary),
                    ),
                  ),
                  const SizedBox(width: _crumbGap),
                  Text(
                    '/',
                    style: _midStyle.copyWith(
                      color: colors.textMuted,
                      fontWeight: FontWeight.w400,
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (face.glyphPeer case final peer?)
          Positioned(
            left: glyphLeft,
            top: 6,
            child: ContactAvatar(peer: peer, size: 16, presenceDot: false),
          )
        else if (face.glyph case final glyph?)
          Positioned(
            left: glyphLeft,
            top: 6,
            child: Icon(glyph, size: 16, color: glyphColor),
          ),
        Positioned(
          left: nameLeft,
          top: 0,
          height: 28,
          width: f.nameWidth,
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              face.name,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: _nameStyle.copyWith(color: nameColor),
            ),
          ),
        ),
      ],
    );
  }

  static double _lerp(double a, double b, double t) => a + (b - a) * t;
}

/// The strip's ends, from top to bottom of the row.
class _StripClip extends CustomClipper<Rect> {
  const _StripClip(this.bounds);

  final StripBounds bounds;

  @override
  Rect getClip(Size size) =>
      Rect.fromLTRB(bounds.start, 0, bounds.end, size.height);

  @override
  bool shouldReclip(_StripClip old) => old.bounds != bounds;
}

/// A tab's slot: its badge, which gives way to `×` on hover and focus.
class _Slot extends StatelessWidget {
  const _Slot({
    required this.badge,
    required this.pulse,
    required this.onClose,
  });

  final (IconData, Color, String)? badge;
  final Animation<double>? pulse;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final hovered = _TabHover.of(context);
    final badge = this.badge;
    Widget? glyph;
    if (badge != null) {
      final icon = Icon(badge.$1, size: 16, color: badge.$2);
      final pulse = this.pulse;
      glyph = pulse == null
          ? icon
          : FadeTransition(
              opacity: Tween(begin: 1.0, end: .45).animate(pulse),
              child: icon,
            );
    }
    return Stack(
      clipBehavior: Clip.none,
      children: [
        if (glyph != null && !hovered) glyph,
        if (hovered && onClose != null)
          Positioned(
            left: -2,
            top: -2,
            width: 20,
            height: 20,
            child: _CloseButton(onPressed: onClose!),
          ),
      ],
    );
  }
}

class _CloseButton extends StatefulWidget {
  const _CloseButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  State<_CloseButton> createState() => _CloseButtonState();
}

class _CloseButtonState extends State<_CloseButton> {
  var _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    return Semantics(
      button: true,
      label: 'Close tab',
      child: Tooltip(
        message: 'Close tab',
        excludeFromSemantics: true,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onPressed,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: _hovered ? colors.selected : null,
                borderRadius: BorderRadius.circular(5),
              ),
              child: Center(
                child: Icon(
                  OcIcons.close,
                  size: 15,
                  color: _hovered ? colors.text : colors.textSecondary,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Whether the pointer is over the tab, or the tab has focus.
class _TabHover extends InheritedWidget {
  const _TabHover({required this.active, required super.child});

  final bool active;

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_TabHover>()?.active ?? false;

  @override
  bool updateShouldNotify(_TabHover old) => old.active != active;
}

/// A tab with two or more: hover, focus, click, right-click, keys.
class _TabTarget extends StatefulWidget {
  const _TabTarget({
    super.key,
    required this.front,
    required this.closing,
    required this.tooltip,
    required this.onActivate,
    required this.onMenu,
    required this.child,
  });

  final bool front;
  final bool closing;
  final String tooltip;
  final VoidCallback onActivate;
  final Future<void> Function(Offset? at)? onMenu;
  final Widget child;

  @override
  State<_TabTarget> createState() => _TabTargetState();
}

class _TabTargetState extends State<_TabTarget> {
  var _hovered = false, _focused = false, _menuOpen = false;

  /// The tab stays lit while its menu is open.
  Future<void> _menu(Offset? at) async {
    setState(() => _menuOpen = true);
    try {
      await widget.onMenu!(at);
    } finally {
      if (mounted) setState(() => _menuOpen = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final reduced = MediaQuery.disableAnimationsOf(context);
    return IgnorePointer(
      ignoring: widget.closing,
      child: Focus(
        onFocusChange: (focused) => setState(() => _focused = focused),
        onKeyEvent: (node, event) {
          if (event is! KeyDownEvent) return KeyEventResult.ignored;
          final key = event.logicalKey;
          if (key == LogicalKeyboardKey.enter ||
              key == LogicalKeyboardKey.space) {
            widget.onActivate();
            return KeyEventResult.handled;
          }
          final menu =
              key == LogicalKeyboardKey.contextMenu ||
              (key == LogicalKeyboardKey.f10 &&
                  HardwareKeyboard.instance.isShiftPressed);
          if (menu && widget.onMenu != null) {
            // From the keyboard it opens under the tab.
            final box = context.findRenderObject();
            _menu(
              box is RenderBox && box.hasSize
                  ? box.localToGlobal(Offset(0, box.size.height + 4))
                  : null,
            );
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Semantics(
          button: true,
          selected: widget.front,
          label: widget.tooltip.split('\n').first,
          child: Tooltip(
            message: widget.tooltip,
            excludeFromSemantics: true,
            waitDuration: const Duration(milliseconds: 500),
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              onEnter: (_) => setState(() => _hovered = true),
              onExit: (_) => setState(() => _hovered = false),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.onActivate,
                onSecondaryTapUp: widget.onMenu == null
                    ? null
                    : (details) => _menu(details.globalPosition),
                child: AnimatedContainer(
                  // Hover is never a spring.
                  duration: reduced
                      ? Duration.zero
                      : const Duration(milliseconds: 80),
                  decoration: BoxDecoration(
                    color: (_hovered || _menuOpen) && !widget.front
                        ? colors.hover
                        : null,
                    borderRadius: BorderRadius.circular(8),
                    border: _focused
                        ? Border.all(color: colors.voice, width: 2)
                        : null,
                  ),
                  child: _TabHover(
                    active: _hovered || _focused || _menuOpen,
                    child: widget.child,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
