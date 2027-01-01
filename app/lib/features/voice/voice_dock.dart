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
  bool _disposed = false;

  bool get visible => _visible;
  bool get pointerOnDock => _pointerOnDock;
  bool get dockFocused => _dockFocused;
  int get popupCount => _popupCount;
  bool get isHeld => _pointerOnDock || _dockFocused || _popupCount > 0;

  /// The pointer is over an opened activity.
  bool get pointerQuiet => _quietZones > 0;

  void ping() {
    if (_disposed || pointerQuiet) return;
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
    _pointerOnDock = onDock;
    if (onDock) {
      _cancelHideTimer();
      _visible = true;
    } else {
      _resetHideTimer();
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
      }
      notifyListeners();
    }
  }

  void _resetHideTimer() {
    _cancelHideTimer();
    _hideTimer = Timer(hideDelay, () {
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
  });

  final Widget child;
  final Duration hideDelay;

  @override
  State<VoiceDockActivityScope> createState() => _VoiceDockActivityScopeState();
}

class _VoiceDockActivityScopeState extends State<VoiceDockActivityScope> {
  late final VoiceDockActivityNotifier _activity = VoiceDockActivityNotifier(
    hideDelay: widget.hideDelay,
  );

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
  const DockQuietZone({super.key, required this.child});

  final Widget child;

  @override
  State<DockQuietZone> createState() => _DockQuietZoneState();
}

class _DockQuietZoneState extends State<DockQuietZone> {
  VoiceDockActivityNotifier? _activity;
  bool _inside = false;

  void _set(bool inside) {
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
