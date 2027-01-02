import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/settings/voice_view_prefs.dart';
import 'package:opencord/features/plugins/activity_picker.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/features/shell/shell_keys.dart';
import 'package:opencord/features/soundboard/soundboard_menu.dart';
import 'package:opencord/features/soundboard/soundboard_picker.dart';
import 'package:opencord/features/voice/camera_background.dart';
import 'package:opencord/features/voice/camera_menu.dart';
import 'package:opencord/features/voice/voice_controls.dart';
import 'package:opencord/features/voice/voice_options_menu.dart';
import 'package:opencord/ui/motion/oc_spring.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_motion.dart';
import 'package:opencord/ui/theme/oc_theme.dart';
import 'package:opencord/ui/widgets/badges.dart';
import 'package:opencord/ui/widgets/hoverable.dart';
import 'package:opencord/ui/widgets/key_hint.dart';
import 'package:opencord/ui/widgets/oc_icon_button.dart';
import 'package:opencord/ui/widgets/oc_menu.dart';
import 'package:opencord/ui/widgets/popover.dart';
import 'package:opencord/ui/web_area_cover.dart';
import 'package:opencord/ui/widgets/state_icon.dart';

/// Scope and activity notifier for the voice dock (§5.14).
///
/// Moving the pointer anywhere over the main float shows the dock and
/// restarts a 2.5 s timer. Hides on exit or timer expire, unless held by
/// a pointer on it, keyboard focus inside it, or an open popup.
///
/// Not over an opened activity (a [DockQuietZone]): there the pointer is
/// the activity's, and the dock stays away until it is somewhere else, the
/// strip under the activity included.
class VoiceDockActivityNotifier extends ChangeNotifier {
  VoiceDockActivityNotifier({
    this.hideDelay = const Duration(milliseconds: 2500),
  }) {
    _resetHideTimer();
  }

  final Duration hideDelay;
  Timer? _hideTimer;
  bool _visible = true;
  bool _pointerOnDock = false;
  bool _dockFocused = false;
  int _popupCount = 0;
  int _quietZones = 0;
  bool _edgeOnly = false;
  bool _atEdge = false;
  bool _inReach = false;
  bool _disposed = false;

  bool get visible => _visible;
  bool get pointerOnDock => _pointerOnDock;
  bool get dockFocused => _dockFocused;
  int get popupCount => _popupCount;
  bool get isHeld =>
      _pointerOnDock || _dockFocused || _popupCount > 0 || _atEdge;

  /// The voice view has the whole window (fullscreen): the controls show only
  /// with the pointer on the window's bottom edge (or held), never for a
  /// pointer moving over the view.
  bool get edgeOnly => _edgeOnly;

  set edgeOnly(bool value) {
    if (_disposed || _edgeOnly == value) return;
    _edgeOnly = value;
    _atEdge = false;
    _inReach = false;
    if (value) {
      _cancelHideTimer();
      if (_visible && !isHeld) {
        _visible = false;
        notifyListeners();
      }
    } else {
      _visible = true;
      _resetHideTimer();
      notifyListeners();
    }
  }

  /// The pointer is on ([atEdge]) or off the window's bottom edge, where
  /// [edgeOnly] has the controls come from.
  void setAtEdge(bool atEdge) {
    if (_disposed || !_edgeOnly || _atEdge == atEdge) return;
    _atEdge = atEdge;
    if (atEdge) {
      _cancelHideTimer();
      if (!_visible) {
        _visible = true;
        notifyListeners();
      }
    } else {
      // Time to reach them (or gone far, and they go at once).
      _resetHideTimer();
      _hideIfFar();
    }
  }

  /// The pointer is in ([inReach]) or out of the band above the bottom edge
  /// that holds the controls (the edge, the dock and the room to reach it).
  /// Out of it, they go at once, not after the time to reach them.
  void setInReach(bool inReach) {
    if (_disposed || !_edgeOnly || _inReach == inReach) return;
    _inReach = inReach;
    if (!inReach) _hideIfFar();
  }

  /// After the events of this move are all in: the pointer is off the
  /// controls and out of reach, so they go.
  void _hideIfFar() {
    scheduleMicrotask(() {
      if (_disposed || !_edgeOnly || _inReach || isHeld || !_visible) return;
      _cancelHideTimer();
      _visible = false;
      notifyListeners();
    });
  }

  /// The pointer is over an opened activity.
  bool get pointerQuiet => _quietZones > 0;

  void ping() {
    if (_disposed || pointerQuiet || _edgeOnly) return;
    final wasHidden = !_visible;
    _visible = true;
    _resetHideTimer();
    if (wasHidden) notifyListeners();
  }

  /// The pointer entered ([inside]) or left an opened activity. Entering
  /// hides the dock at once, unless something holds it.
  void setPointerInQuietZone(bool inside) {
    if (_disposed) return;
    _quietZones = math.max(0, _quietZones + (inside ? 1 : -1));
    // Fullscreen: the activity is under all of it; the band at the bottom
    // decides (see [setInReach]).
    if (_edgeOnly) return;
    if (!inside || isHeld || !_visible) {
      if (!inside) _resetHideTimer();
      return;
    }
    _cancelHideTimer();
    _visible = false;
    notifyListeners();
  }

  void onExit() {
    if (!isHeld) {
      _cancelHideTimer();
      _visible = false;
      notifyListeners();
    }
  }

  void setPointerOnDock(bool onDock) {
    // A part leaving with the whole view says so after this is gone.
    if (_disposed || _pointerOnDock == onDock) return;
    // Fullscreen: the bottom edge is the only way to them. Reaching where a
    // hidden control lies (the fullscreen button, the people row) brings
    // nothing back.
    if (onDock && _edgeOnly && !_visible) return;
    _pointerOnDock = onDock;
    if (onDock) {
      _cancelHideTimer();
      _visible = true;
    } else {
      _resetHideTimer();
      if (_edgeOnly) _hideIfFar();
    }
    notifyListeners();
  }

  void setDockFocused(bool focused) {
    if (_dockFocused == focused) return;
    _dockFocused = focused;
    if (focused) {
      _cancelHideTimer();
      _visible = true;
    } else {
      _resetHideTimer();
    }
    notifyListeners();
  }

  void hold() {
    _popupCount++;
    _cancelHideTimer();
    _visible = true;
    notifyListeners();
  }

  void release() {
    if (_popupCount > 0) {
      _popupCount--;
      if (!isHeld) {
        _resetHideTimer();
        if (_edgeOnly) _hideIfFar();
      }
      notifyListeners();
    }
  }

  /// How long the controls wait, in fullscreen, for the pointer to reach them
  /// after it leaves the bottom edge or them.
  static const edgeLeaveDelay = Duration(seconds: 2);

  void _resetHideTimer() {
    _cancelHideTimer();
    _hideTimer = Timer(_edgeOnly ? edgeLeaveDelay : hideDelay, () {
      if (!isHeld) {
        _visible = false;
        notifyListeners();
      }
    });
  }

  void _cancelHideTimer() {
    _hideTimer?.cancel();
    _hideTimer = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelHideTimer();
    super.dispose();
  }
}

class VoiceDockActivity extends InheritedNotifier<VoiceDockActivityNotifier> {
  const VoiceDockActivity({
    super.key,
    required VoiceDockActivityNotifier notifier,
    required super.child,
  }) : super(notifier: notifier);

  static VoiceDockActivityNotifier? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<VoiceDockActivity>()?.notifier;

  static VoiceDockActivityNotifier? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<VoiceDockActivity>()?.notifier;
}

/// Hosts [VoiceDockActivity] with a [MouseRegion] covering its child.
class VoiceDockActivityScope extends StatefulWidget {
  const VoiceDockActivityScope({
    super.key,
    required this.child,
    this.hideDelay = const Duration(milliseconds: 2500),
    this.edgeOnly = false,
  });

  final Widget child;
  final Duration hideDelay;

  /// See [VoiceDockActivityNotifier.edgeOnly].
  final bool edgeOnly;

  @override
  State<VoiceDockActivityScope> createState() => _VoiceDockActivityScopeState();
}

class _VoiceDockActivityScopeState extends State<VoiceDockActivityScope> {
  late final VoiceDockActivityNotifier _activity = VoiceDockActivityNotifier(
    hideDelay: widget.hideDelay,
  )..edgeOnly = widget.edgeOnly;

  @override
  void didUpdateWidget(VoiceDockActivityScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    _activity.edgeOnly = widget.edgeOnly;
  }

  @override
  void dispose() {
    _activity.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return VoiceDockActivity(
      notifier: _activity,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (_) => _activity.ping(),
        child: MouseRegion(
          onEnter: (_) => _activity.ping(),
          onHover: (_) => _activity.ping(),
          onExit: (event) {
            final box = context.findRenderObject() as RenderBox?;
            if (box != null && box.attached) {
              final rect = box.localToGlobal(Offset.zero) & box.size;
              if (rect.contains(event.position)) {
                return;
              }
            }
            _activity.onExit();
          },
          child: widget.child,
        ),
      ),
    );
  }
}

/// Around an opened activity: while the pointer is over it, the voice dock
/// stays hidden, so nothing of Opencord's draws over the activity. The dock
/// comes back when the pointer is anywhere else, the strip under the
/// activity included.
class DockQuietZone extends StatefulWidget {
  const DockQuietZone({super.key, required this.child, this.active = true});

  final Widget child;

  /// Off, the pointer on [child] counts as anywhere else (a small preview of
  /// the activity). The widget stays in the tree either way, so the page
  /// under it keeps its state.
  final bool active;

  @override
  State<DockQuietZone> createState() => _DockQuietZoneState();
}

class _DockQuietZoneState extends State<DockQuietZone> {
  VoiceDockActivityNotifier? _activity;
  bool _inside = false;

  void _set(bool inside) {
    if (!widget.active && inside) return;
    if (_inside == inside) return;
    _inside = inside;
    _activity?.setPointerInQuietZone(inside);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final activity = VoiceDockActivity.maybeOf(context);
    if (activity != _activity) {
      if (_inside) _activity?.setPointerInQuietZone(false);
      _activity = activity;
      if (_inside) activity?.setPointerInQuietZone(true);
    }
  }

  @override
  void didUpdateWidget(DockQuietZone oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Made small with the pointer on it: the dock is free again.
    if (oldWidget.active && !widget.active && _inside) {
      _inside = false;
      _activity?.setPointerInQuietZone(false);
    }
  }

  @override
  void dispose() {
    // The tile going away with the pointer on it gives the dock back.
    if (_inside) _activity?.setPointerInQuietZone(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) => _set(true),
    onExit: (_) => _set(false),
    child: widget.child,
  );
}

/// The band along the window's very bottom, in the frame outside the page,
/// where the pointer asks for the voice view's controls in fullscreen: its
/// last [edge] pixels bring them, and they stay while the pointer is in the
/// rest of the band, [reach] tall, on its way to them. Out of the band (up
/// on the page) they go at once.
class DockEdgeTrigger extends StatefulWidget {
  const DockEdgeTrigger({super.key});

  /// How tall the trigger is: the frame's gap and a little.
  static const double edge = 10;

  /// How tall the band is: the dock's place and a little over it.
  static const double reach = 96;

  @override
  State<DockEdgeTrigger> createState() => _DockEdgeTriggerState();
}

class _DockEdgeTriggerState extends State<DockEdgeTrigger> {
  VoiceDockActivityNotifier? _activity;
  bool _onEdge = false;
  bool _inReach = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _activity = VoiceDockActivity.maybeOf(context);
  }

  @override
  void dispose() {
    final activity = _activity;
    if (activity != null && (_onEdge || _inReach)) {
      final (edge, reach) = (_onEdge, _inReach);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (edge) activity.setAtEdge(false);
        if (reach) activity.setInReach(false);
      });
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    opaque: false,
    onEnter: (_) {
      _inReach = true;
      _activity?.setInReach(true);
    },
    onExit: (_) {
      _inReach = false;
      _activity?.setInReach(false);
    },
    child: Align(
      alignment: Alignment.bottomCenter,
      child: MouseRegion(
        opaque: false,
        onEnter: (_) {
          _onEdge = true;
          _activity?.setAtEdge(true);
        },
        onExit: (_) {
          _onEdge = false;
          _activity?.setAtEdge(false);
        },
        child: const SizedBox(
          height: DockEdgeTrigger.edge,
          width: double.infinity,
        ),
      ),
    ),
  );
}

/// Something that lies over the voice view in fullscreen and comes and goes
/// with the dock (the people along the bottom): out of sight it takes no press,
/// in sight it holds the dock, and over a native page it covers it.
class DockOverlay extends StatefulWidget {
  const DockOverlay({super.key, required this.child});

  final Widget child;

  @override
  State<DockOverlay> createState() => _DockOverlayState();
}

class _DockOverlayState extends State<DockOverlay> {
  VoiceDockActivityNotifier? _activity;
  bool _hovered = false;

  @override
  void dispose() {
    // Gone from under the pointer, it hears no exit.
    final activity = _activity;
    if (activity != null && _hovered) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => activity.setPointerOnDock(false),
      );
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _activity = VoiceDockActivity.of(context);
    final visible = _activity?.visible ?? true;
    return WebAreaCover(
      enabled: visible,
      child: MouseRegion(
        onEnter: (_) {
          _hovered = true;
          _activity?.setPointerOnDock(true);
        },
        onExit: (_) {
          _hovered = false;
          _activity?.setPointerOnDock(false);
        },
        child: IgnorePointer(
          ignoring: !visible,
          child: AnimatedOpacity(
            opacity: visible ? 1 : 0,
            duration: OcMotion.of(context).fadeQuick,
            curve: OcMotion.curve,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// The voice dock (§5.14): separate floating containers inside the voice view,
/// [VoiceDock.bottomGap] above its bottom edge. The tiles keep out of that
/// strip whether the dock shows or not.
///
/// Hides after 2.5 s of inactivity unless held by hover, focus, or open popup.
class VoiceDock extends ConsumerStatefulWidget {
  const VoiceDock({super.key, required this.channel});

  static const double height = 52, bottomGap = 12;

  final ChannelRef channel;

  @override
  ConsumerState<VoiceDock> createState() => _VoiceDockState();
}

/// The dock's menus that a chevron opens.
enum _DockMenu { voice, camera }

class _VoiceDockState extends ConsumerState<VoiceDock>
    with TickerProviderStateMixin {
  late final AnimationController _translateController;
  late final AnimationController _opacityController;
  VoiceDockActivityNotifier? _activity;
  bool _lastVisible = false;

  /// Whose chevron is turned.
  _DockMenu? _openMenu;

  @override
  void initState() {
    super.initState();
    _translateController = AnimationController.unbounded(
      vsync: this,
      value: 16.0,
    );
    _opacityController = AnimationController(vsync: this, value: 0.0);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _activity?.ping();
      _onActivityChanged();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final newActivity = VoiceDockActivity.of(context);
    if (newActivity != _activity) {
      _activity?.removeListener(_onActivityChanged);
      _activity = newActivity;
      _activity?.addListener(_onActivityChanged);
    }
    if (MediaQuery.disableAnimationsOf(context)) {
      final visible = _activity?.visible ?? true;
      _lastVisible = visible;
      _translateController.value = visible ? 0.0 : 16.0;
      _opacityController.value = visible ? 1.0 : 0.0;
    }
  }

  void _onActivityChanged() {
    final visible = _activity?.visible ?? true;
    if (visible == _lastVisible) return;
    _lastVisible = visible;
    final motion = OcMotion.of(context);
    final reduced = MediaQuery.disableAnimationsOf(context);

    if (reduced) {
      _translateController.value = visible ? 0.0 : 16.0;
      _opacityController.value = visible ? 1.0 : 0.0;
      return;
    }

    if (visible) {
      _translateController.animateWith(
        OcSpring.pop.simulation(
          _translateController.value,
          0.0,
          _translateController.velocity,
        ),
      );
      _opacityController.animateTo(
        1.0,
        duration: motion.fadeQuick,
        curve: OcMotion.curve,
      );
    } else {
      _translateController.animateTo(
        16.0,
        duration: motion.exit,
        curve: OcMotion.curveIn,
      );
      _opacityController.animateTo(
        0.0,
        duration: motion.exit,
        curve: OcMotion.curveIn,
      );
    }
  }

  @override
  void dispose() {
    _activity?.removeListener(_onActivityChanged);
    _translateController.dispose();
    _opacityController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final platform = Theme.of(context).platform;
    final session = ref.read(voiceSessionProvider.notifier);
    final voice = ref.watch(voiceSessionProvider);
    final capabilities = ref.watch(repositoryProvider).capabilities;
    final visible = _activity?.visible ?? true;
    final activities = watchCanStartActivity(ref);
    final afk = ref.watch(inAfkChannelProvider);

    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedBuilder(
        animation: Listenable.merge([_translateController, _opacityController]),
        builder: (context, child) {
          final dy = _translateController.value;
          final opacity = _opacityController.value.clamp(0.0, 1.0);
          return Transform.translate(
            offset: Offset(0, dy),
            child: Opacity(opacity: opacity, child: child),
          );
        },
        // Over an activity's page (fullscreen), the page hides behind a
        // picture of itself while the dock shows.
        child: WebAreaCover(
          enabled: visible,
          child: MouseRegion(
            onEnter: (_) => _activity?.setPointerOnDock(true),
            onExit: (_) => _activity?.setPointerOnDock(false),
            child: Focus(
              onFocusChange: (f) => _activity?.setDockFocused(f),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final voiceWidth = _DockGroup.widthOf([
                      _DockSplitButton.width,
                      if (capabilities.camera) _DockSplitButton.width,
                    ]);
                    final toolsWidth = _DockGroup.widthOf([
                      if (capabilities.screenShare) _DockButton.extent,
                      if (activities) _DockButton.extent,
                      if (capabilities.soundboard) _DockButton.extent,
                      _DockButton.extent,
                    ]);
                    // The tools go as one container where there is no room for
                    // it: the dock never scrolls.
                    final tools =
                        voiceWidth +
                            toolsWidth +
                            _DisconnectButton.width +
                            2 * _dockGap <=
                        constraints.maxWidth;
                    // Shrinks only where even the rest is too wide.
                    return FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Row(
                        key: ShellKeys.dock,
                        mainAxisSize: MainAxisSize.min,
                        spacing: _dockGap,
                        children: [
                          _DockGroup(
                            children: [
                              _DockSplitButton(
                                icon: afk ? OcIcons.micOff : OcIcons.mic,
                                activeIcon: voice.deafened
                                    ? OcIcons.headsetOff
                                    : OcIcons.micOff,
                                hint: afk ? afkHint : null,
                                tooltip: voice.deafened
                                    ? 'Undeafen'
                                    : voice.muted
                                    ? 'Unmute'
                                    : 'Mute',
                                shortcut: appShortcut(
                                  LogicalKeyboardKey.keyM,
                                  platform,
                                  shift: true,
                                ),
                                active: !afk && voice.muted,
                                onPressed: afk ? null : session.toggleMute,
                                optionsLabel: 'Voice options',
                                open: _openMenu == _DockMenu.voice,
                                onOptions: _showVoiceOptions,
                              ),
                              if (capabilities.camera)
                                _DockSplitButton(
                                  icon: OcIcons.videocamOff,
                                  activeIcon: OcIcons.videocam,
                                  tooltip: voice.camera
                                      ? 'Turn off camera'
                                      : 'Turn on camera',
                                  hint: afk && !voice.camera ? afkHint : null,
                                  active: voice.camera,
                                  onPressed: afk && !voice.camera
                                      ? null
                                      : () => toggleCamera(context, ref),
                                  optionsLabel: 'Camera options',
                                  open: _openMenu == _DockMenu.camera,
                                  onOptions: _showCameraOptions,
                                ),
                            ],
                          ),
                          if (tools)
                            _DockGroup(
                              children: [
                                if (capabilities.screenShare)
                                  Builder(
                                    builder: (button) => _DockButton(
                                      icon: OcIcons.screenShare,
                                      tooltip: voice.screensharing
                                          ? 'Screen share options'
                                          : 'Share your screen',
                                      active: voice.screensharing,
                                      hint: afk ? afkHint : null,
                                      onPressed: afk
                                          ? null
                                          : () => _held(
                                              () => screenshareControl(
                                                context,
                                                ref,
                                                anchor: _popupAnchor(button),
                                              ),
                                            ),
                                    ),
                                  ),
                                if (activities)
                                  _DockButton(
                                    icon: OcIcons.activity,
                                    tooltip: 'Activities',
                                    hint: afk ? afkHint : null,
                                    onPressed: afk
                                        ? null
                                        : () => _held(
                                            () => showActivityPicker(context),
                                          ),
                                  ),
                                if (capabilities.soundboard)
                                  Builder(
                                    builder: (button) => _DockButton(
                                      icon: OcIcons.speaker,
                                      tooltip: 'Soundboard',
                                      shortcut: appShortcut(
                                        LogicalKeyboardKey.keyB,
                                        platform,
                                        shift: true,
                                      ),
                                      hint: afk
                                          ? afkHint
                                          : voice.deafened
                                          ? 'Undeafen to use the soundboard'
                                          : null,
                                      onSecondary: () => _held(
                                        () => _showDockMenu(
                                          button,
                                          soundboardMenuEntries(),
                                          width: 240,
                                        ),
                                      ),
                                      onPressed: afk || voice.deafened
                                          ? null
                                          : () => _held(
                                              () => showSoundboardPicker(
                                                context,
                                                anchor: _popupAnchor(button),
                                              ),
                                            ),
                                    ),
                                  ),
                                Builder(
                                  builder: (button) => _DockButton(
                                    icon: OcIcons.moreHoriz,
                                    tooltip: 'More options',
                                    onPressed: () => _showMore(button),
                                  ),
                                ),
                              ],
                            ),
                          _DisconnectButton(
                            onPressed: () => leaveVoice(context, ref),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Keeps the dock up while what [show] opens is open.
  Future<void> _held(Future<void> Function() show) async {
    final activity = _activity;
    activity?.hold();
    try {
      await show();
    } finally {
      activity?.release();
    }
  }

  /// [_held], with [menu]'s chevron turned meanwhile.
  Future<void> _turned(_DockMenu menu, Future<void> Function() show) async {
    if (_openMenu != null) return;
    setState(() => _openMenu = menu);
    try {
      await _held(show);
    } finally {
      if (mounted) setState(() => _openMenu = null);
    }
  }

  /// The button's place, raised so that what opens from it clears the dock.
  Rect _popupAnchor(BuildContext button) {
    final rect = globalRectOf(button);
    return Rect.fromLTRB(
      rect.left,
      rect.top - _popupLift,
      rect.right,
      rect.bottom,
    );
  }

  Future<void> _showDockMenu(
    BuildContext button,
    List<OcMenuEntry> entries, {
    double? width,
    List<OpenerZone>? openers,
  }) {
    final anchor = _popupAnchor(button);
    return showOcMenu(
      context: context,
      // Below the button, so the menu lines up with its edge; with no room
      // there it goes above.
      position: anchor.bottomCenter,
      anchor: anchor,
      openers: openers,
      entries: entries,
      width: width,
    );
  }

  /// What the chevron and the right-click of Mute open.
  Future<void> _showVoiceOptions(BuildContext button) => _turned(
    _DockMenu.voice,
    () => _showDockMenu(
      button,
      voiceOptionEntries(button, ref),
      width: 260,
      openers: _DockSplitButton.openers(button),
    ),
  );

  /// What the chevron and the right-click of Camera open.
  Future<void> _showCameraOptions(BuildContext button) =>
      _turned(_DockMenu.camera, () async {
        final cameras = await cameraEntries(context, ref);
        if (!mounted || !button.mounted) return;
        await _showDockMenu(button, openers: _DockSplitButton.openers(button), [
          cameraDeviceItem(cameras),
          cameraBackgroundItem(context, ref),
          const OcMenuDivider(),
          voiceSettingsItem(context),
        ]);
      });

  Future<void> _showMore(BuildContext button) => _held(
    () => _showDockMenu(button, [
      OcMenuItem(
        label: 'Hide non-video participants',
        toggle: true,
        watchChecked: (ref) => ref.watch(
          voiceViewPrefsProvider.select((prefs) => prefs.hideNonVideo),
        ),
        onSelected: ref
            .read(voiceViewPrefsProvider.notifier)
            .toggleHideNonVideo,
      ),
    ]),
  );
}

/// How much higher than its button a dock popup keeps clear of.
const double _popupLift = 10;

/// Between the dock's containers.
const double _dockGap = 8;

/// The corners of the containers and Disconnect, and of the buttons inside a
/// container, which sit 6 within it.
const double _dockRadius = 16, _buttonRadius = 10;

/// The icons stand on their container, with no plate behind them at rest.
const double _iconSize = 22, _chevronSize = 16;

/// One of the dock's containers: buttons that belong together.
class _DockGroup extends StatelessWidget {
  const _DockGroup({required this.children});

  final List<Widget> children;

  static const double _padding = 5, _gap = 4;

  /// How wide one holding buttons of [widths] is: its border and padding on
  /// both sides, the buttons and the gaps.
  static double widthOf(List<double> widths) =>
      widths.fold(2 * (_padding + 1), (sum, width) => sum + width) +
      _gap * (widths.length - 1);

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    return Container(
      height: VoiceDock.height,
      padding: const EdgeInsets.all(_padding),
      decoration: BoxDecoration(
        color: colors.sidebar,
        borderRadius: const BorderRadius.all(Radius.circular(_dockRadius)),
        border: Border.all(color: colors.border, width: 1),
        boxShadow: OcShadows.menu(colors),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: _gap,
        children: children,
      ),
    );
  }
}

/// Shows and hides a voice channel's chat, from its header.
class VoiceChatButton extends ConsumerWidget {
  const VoiceChatButton({super.key, required this.channel});

  final ChannelRef channel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final open = ref.watch(
      voiceViewPrefsProvider.select((prefs) => prefs.chatOpen),
    );
    final unread = ref.watch(
      activityProvider(
        channel.server,
      ).select((activity) => activity.of(channel.channel).read.unread),
    );
    void toggle() {
      if (!open) {
        ref.read(memberPanelProvider.notifier).close();
      }
      ref.read(voiceViewPrefsProvider.notifier).toggleChat();
    }

    final tooltip = switch ((open, unread)) {
      (true, _) => 'Hide chat',
      (false, 0) => 'Show chat',
      (false, final count) => 'Show chat, $count unread',
    };
    return Stack(
      clipBehavior: Clip.none,
      children: [
        OcIconButton(
          icon: OcIcons.chat,
          tooltip: tooltip,
          active: open,
          onPressed: toggle,
        ),
        if (!open && unread > 0)
          Positioned(
            right: 0,
            top: 0,
            child: IgnorePointer(child: UnreadBadge(count: unread)),
          ),
      ],
    );
  }
}

/// The tooltip of a dock button, above the dock rather than over its edge.
class _DockTooltip extends StatelessWidget {
  const _DockTooltip({required this.message, required this.child});

  final String message;
  final Widget child;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: message,
    excludeFromSemantics: true,
    preferBelow: false,
    verticalOffset: VoiceDock.height / 2 + 8,
    child: child,
  );
}

/// A dock button and the chevron beside it. They look apart until the
/// pointer is on either, or the options show: then they join, the one under
/// the pointer the brighter. The chevron opens the button's options, and so
/// does a right-click on either.
class _DockSplitButton extends StatefulWidget {
  const _DockSplitButton({
    required this.icon,
    required this.activeIcon,
    required this.tooltip,
    this.shortcut,
    required this.active,
    required this.onPressed,
    this.hint,
    required this.optionsLabel,
    required this.open,
    required this.onOptions,
  });

  final IconData icon;
  final IconData activeIcon;
  final String tooltip;
  final SingleActivator? shortcut;
  final bool active;

  /// Null while the button can't be used; [hint] says why. Its options
  /// still open.
  final VoidCallback? onPressed;
  final String? hint;
  final String optionsLabel;

  /// Its options show: the chevron is turned.
  final bool open;

  /// Given the pair, for the options to open from.
  final ValueChanged<BuildContext> onOptions;

  static const double _chevronWidth = 22;
  static const double width = _DockButton.extent + 1 + _chevronWidth;

  /// What of the pair opens its options: the chevron, and the button by its
  /// right-click.
  static List<OpenerZone> openers(BuildContext pair) {
    final rect = globalRectOf(pair);
    final main = Rect.fromLTWH(
      rect.left,
      rect.top,
      _DockButton.extent,
      rect.height,
    );
    final chevron = Rect.fromLTRB(
      rect.right - _chevronWidth,
      rect.top,
      rect.right,
      rect.bottom,
    );
    return [(rect: main, primary: false), (rect: chevron, primary: true)];
  }

  @override
  State<_DockSplitButton> createState() => _DockSplitButtonState();
}

class _DockSplitButtonState extends State<_DockSplitButton> {
  bool _hovered = false;

  void _options() => widget.onOptions(context);

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final motion = OcMotion.of(context);
    final active = widget.active;
    final shortcut = widget.shortcut;
    final enabled = widget.onPressed != null;
    final message =
        widget.hint ??
        (shortcut == null
            ? widget.tooltip
            : '${widget.tooltip} (${shortcutLabel(shortcut, Theme.of(context).platform)})');

    final joined = _hovered || widget.open;
    // Brighter than the other buttons' hover, to stand out from its pair.
    final lit = Color.lerp(colors.selected, colors.text, 0.12)!;
    const corner = Radius.circular(_buttonRadius);
    final inner = joined ? Radius.zero : corner;
    final left = BorderRadius.horizontal(left: corner, right: inner);
    final right = BorderRadius.horizontal(left: inner, right: corner);

    Widget half({
      required BorderRadius radius,
      required double width,
      required Color fill,
      required Color edge,
      required Widget child,
    }) => AnimatedContainer(
      duration: motion.hover,
      curve: OcMotion.curve,
      width: width,
      height: _DockButton.extent,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: fill,
        borderRadius: radius,
        border: Border.all(color: edge),
      ),
      child: child,
    );

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 1,
        children: [
          _DockTooltip(
            message: message,
            child: Hoverable(
              onTap: widget.onPressed,
              onSecondaryTap: (_) => _options(),
              semanticLabel: widget.tooltip,
              button: true,
              selected: active ? true : null,
              focusRadius: left,
              builder: (_, state) {
                final fill = active
                    ? (state.active
                          ? Color.lerp(colors.accent, colors.onAccent, 0.12)!
                          : colors.accent)
                    : state.active
                    ? lit
                    : joined
                    ? colors.selected
                    : colors.selected.withValues(alpha: 0);
                return half(
                  radius: left,
                  width: _DockButton.extent,
                  fill: fill,
                  edge: fill,
                  child: StateIcon(
                    active ? widget.activeIcon : widget.icon,
                    size: _iconSize,
                    color: active
                        ? colors.onAccent
                        : (enabled ? colors.text : colors.textMuted),
                    hovered: enabled && state.hovered,
                  ),
                );
              },
            ),
          ),
          _DockTooltip(
            message: widget.optionsLabel,
            child: Hoverable(
              onTap: _options,
              onSecondaryTap: (_) => _options(),
              semanticLabel: widget.optionsLabel,
              button: true,
              focusRadius: right,
              builder: (_, state) {
                final fill = state.active
                    ? lit
                    : joined
                    ? colors.selected
                    : colors.selected.withValues(alpha: 0);
                return half(
                  radius: right,
                  width: _DockSplitButton._chevronWidth,
                  fill: fill,
                  edge: fill,
                  child: AnimatedRotation(
                    turns: widget.open ? 0.5 : 0,
                    duration: motion.hover,
                    curve: OcMotion.curve,
                    child: Icon(
                      OcIcons.expandLess,
                      size: _chevronSize,
                      color: joined || state.active
                          ? colors.text
                          : colors.textMuted,
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _DockButton extends StatelessWidget {
  const _DockButton({
    required this.icon,
    required this.tooltip,
    this.shortcut,
    this.active = false,
    required this.onPressed,
    this.onSecondary,
    this.hint,
  });

  static const double extent = 40;

  final IconData icon;
  final String tooltip;
  final SingleActivator? shortcut;
  final bool active;

  /// Null while the button can't be used; [hint] says why.
  final VoidCallback? onPressed;

  /// What a right-click does, usable or not.
  final VoidCallback? onSecondary;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final motion = OcMotion.of(context);
    final message =
        hint ??
        (shortcut == null
            ? tooltip
            : '$tooltip (${shortcutLabel(shortcut!, Theme.of(context).platform)})');

    final button = Hoverable(
      onTap: onPressed,
      onSecondaryTap: onSecondary == null ? null : (_) => onSecondary!(),
      semanticLabel: tooltip,
      button: true,
      selected: active ? true : null,
      focusRadius: BorderRadius.circular(_buttonRadius),
      builder: (context, state) {
        final background = active
            ? (state.active
                  ? Color.lerp(colors.accent, colors.onAccent, 0.12)!
                  : colors.accent)
            : (state.active
                  ? colors.selected
                  : colors.selected.withValues(alpha: 0));
        final foreground = active
            ? colors.onAccent
            : (onPressed == null ? colors.textMuted : colors.text);

        final circle = AnimatedContainer(
          duration: motion.hover,
          curve: OcMotion.curve,
          width: extent,
          height: extent,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(_buttonRadius),
            color: background,
            border: Border.all(color: background, width: 1),
          ),
          child: Center(
            child: StateIcon(
              icon,
              size: _iconSize,
              color: foreground,
              hovered: onPressed != null && state.hovered,
            ),
          ),
        );

        return AnimatedScale(
          scale: state.pressed ? 0.97 : 1.0,
          duration: motion.press,
          curve: OcMotion.curve,
          child: circle,
        );
      },
    );

    return _DockTooltip(message: message, child: button);
  }
}

class _DisconnectButton extends StatelessWidget {
  const _DisconnectButton({required this.onPressed});

  final VoidCallback onPressed;

  static const double width = 64;
  static const _radius = BorderRadius.all(Radius.circular(_dockRadius));

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final motion = OcMotion.of(context);
    return _DockTooltip(
      message: 'Disconnect',
      child: Hoverable(
        onTap: onPressed,
        semanticLabel: 'Disconnect',
        button: true,
        focusRadius: _radius,
        builder: (context, state) => AnimatedScale(
          scale: state.pressed ? 0.97 : 1.0,
          duration: motion.press,
          curve: OcMotion.curve,
          child: AnimatedContainer(
            duration: motion.hover,
            curve: OcMotion.curve,
            width: width,
            height: VoiceDock.height,
            decoration: BoxDecoration(
              borderRadius: _radius,
              color: state.active
                  ? Color.lerp(colors.accent, colors.onAccent, 0.12)
                  : colors.accent,
              boxShadow: OcShadows.menu(colors),
            ),
            child: Icon(
              OcIcons.callEnd,
              size: _iconSize,
              color: colors.onAccent,
            ),
          ),
        ),
      ),
    );
  }
}
