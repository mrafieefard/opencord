import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/model/permissions.dart';
import 'package:opencord/core/model/server.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/settings/local_prefs.dart';
import 'package:opencord/features/channels/notify_menu.dart';
import 'package:opencord/features/dialogs/add_server_dialog.dart';
import 'package:opencord/features/dialogs/invite_dialog.dart';
import 'package:opencord/features/members/member_avatar.dart';
import 'package:opencord/features/servers/rail_popover.dart';
import 'package:opencord/features/settings/server_settings.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/ui/motion/oc_spring.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_motion.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/popup_route.dart';
import 'package:opencord/ui/widgets/state_icon.dart';
import 'package:opencord/ui/widgets/avatar.dart';
import 'package:opencord/ui/widgets/badges.dart';
import 'package:opencord/ui/widgets/confirm_dialog.dart';
import 'package:opencord/ui/widgets/hover_icon.dart';
import 'package:opencord/ui/widgets/oc_dialog.dart';
import 'package:opencord/ui/widgets/hoverable.dart';
import 'package:opencord/ui/widgets/oc_float.dart';
import 'package:opencord/ui/widgets/oc_menu.dart';
import 'package:opencord/ui/widgets/toast.dart';
import 'package:opencord/ui/web_area_cover.dart';

/// Controls the rail popover from items down the tree (§5.2).
abstract interface class RailPopoverController {
  void showPopover(Object id, BuildContext itemContext);
  void hidePopover(Object id);
  void dismissImmediately();
}

/// Scope exposing the rail popover controller to items down the tree.
class RailPopoverScope extends InheritedWidget {
  const RailPopoverScope({
    super.key,
    required this.controller,
    required super.child,
  });

  final RailPopoverController controller;

  static RailPopoverController? of(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<RailPopoverScope>()
      ?.controller;

  @override
  bool updateShouldNotify(RailPopoverScope oldWidget) =>
      controller != oldWidget.controller;
}

/// The server rail (§5.2): one icon per server, reordered by dragging,
/// with the rail popover showing on hover/focus.
class ServerRail extends ConsumerStatefulWidget {
  const ServerRail({super.key});

  /// The three floats: private messages, the servers, "Add a server".
  static const privateKey = Key('rail-private-float');
  static const serversKey = Key('rail-servers-float');
  static const addKey = Key('rail-add-float');

  @override
  ConsumerState<ServerRail> createState() => _ServerRailState();
}

class _ServerRailState extends ConsumerState<ServerRail>
    with TickerProviderStateMixin
    implements RailPopoverController {
  final _portalController = OverlayPortalController();
  late final AnimationController _scaleController;
  late final AnimationController _opacityController;
  late final AnimationController _yController;
  Timer? _leaveTimer;
  Object? _activeId;
  double _currentY = 0.0;
  double _targetY = 0.0;
  bool _visible = false;

  /// On its way out, the wait for the pointer over.
  bool _leaving = false;

  /// A rail item is being dragged: no popover until it lands.
  bool _reordering = false;

  /// The add dialog is out of the button's float: the float is the dialog.
  bool _addOpen = false;

  Future<void> _openAdd(BuildContext item) async {
    hidePopover('add');
    setState(() => _addOpen = true);
    // The float itself goes to the middle and becomes the dialog.
    await showAddServer(
      context,
      from: globalRectOf(item),
      fromChild: OcFloat(
        child: Center(
          child: Icon(OcIcons.add, size: 28, color: context.oc.text),
        ),
      ),
    );
    // It is back in its place once the float has flown home.
    await Future<void>.delayed(ocDialogFromClose);
    if (mounted) setState(() => _addOpen = false);
  }

  @override
  void initState() {
    super.initState();
    _scaleController = AnimationController.unbounded(vsync: this, value: 0.96);
    _opacityController = AnimationController(vsync: this, value: 0.0);
    _yController = AnimationController.unbounded(vsync: this);
    _yController.addListener(() {
      setState(() {
        _currentY = _yController.value;
      });
    });
  }

  Size? _window;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // The name popover is placed by where its item was.
    final window = MediaQuery.sizeOf(context);
    if (_window != null && _window != window) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) dismissImmediately();
      });
    }
    _window = window;
  }

  @override
  void dispose() {
    _leaveTimer?.cancel();
    _scaleController.dispose();
    _opacityController.dispose();
    _yController.dispose();
    super.dispose();
  }

  @override
  void showPopover(Object id, BuildContext itemContext) {
    // Under a menu, which lets the pointer through to here, it would only
    // show behind it.
    if (ModalRoute.of(context)?.isCurrent == false) return;
    final box = itemContext.findRenderObject() as RenderBox?;
    if (box == null || !box.attached) return;
    final center = box.localToGlobal(box.size.center(Offset.zero));
    _showAt(id, center.dy - layerOrigin(context).dy);
  }

  void _showAt(Object id, double y) {
    if (_reordering) return;
    _leaveTimer?.cancel();
    _leaveTimer = null;
    final motion = OcMotion.of(context);

    if (!_visible || _leaving || !_portalController.isShowing) {
      // From wherever a fade had got to, and with no slide, as the prototype.
      if (!_leaving) {
        _scaleController.value = 0.96;
        _opacityController.value = 0.0;
      }
      _leaving = false;
      _visible = true;
      _activeId = id;
      _yController.stop();
      _currentY = y;
      _targetY = y;
      if (!_portalController.isShowing) _portalController.show();
      if (motion.reduced) {
        _scaleController.value = 1.0;
      } else {
        _scaleController.animateWith(
          OcSpring.pop.simulation(
            _scaleController.value,
            1.0,
            _scaleController.velocity,
          ),
        );
      }
      _opacityController.animateTo(
        1.0,
        duration: motion.railPop,
        curve: OcMotion.curve,
      );
      setState(() {});
    } else {
      _activeId = id;
      if ((_targetY - y).abs() > 0.5) {
        final fromY = _currentY;
        _targetY = y;
        _yController.stop();
        if (motion.reduced) {
          _currentY = y;
        } else {
          _yController.value = fromY;
          _yController.animateWith(OcSpring.paneOut.simulation(fromY, y, 0.0));
        }
      }
      setState(() {});
    }
  }

  @override
  void hidePopover(Object id) {
    if (_activeId != id) return;
    _leaveTimer?.cancel();
    _leaveTimer = Timer(OcMotion.railPopWait, () {
      _leaveTimer = null;
      if (!mounted || !_visible) return;
      final fade = OcMotion.of(context).railPop;
      _leaving = true;
      _scaleController.animateTo(0.96, duration: fade, curve: OcMotion.curveIn);
      _opacityController
          .animateTo(0.0, duration: fade, curve: OcMotion.curveIn)
          .whenCompleteOrCancel(() {
            // Coming back turns the fade around and clears [_leaving].
            if (mounted && _leaving) dismissImmediately();
          });
    });
  }

  @override
  void dismissImmediately() {
    _leaveTimer?.cancel();
    _leaveTimer = null;
    _leaving = false;
    _scaleController.stop();
    _opacityController.stop();
    _yController.stop();
    _visible = false;
    _activeId = null;
    if (_portalController.isShowing) {
      _portalController.hide();
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final motion = OcMotion.of(context);
    final servers = ref.watch(serverListProvider);

    ref.listen(serverListProvider, (prev, next) {
      if (_activeId is String && !next.any((s) => s.key == _activeId)) {
        dismissImmediately();
      }
    });

    return RailPopoverScope(
      controller: this,
      child: Stack(
        fit: StackFit.passthrough,
        // The floats' shadows reach past the rail.
        clipBehavior: Clip.none,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Private messages, the servers and "Add a server" each float on
              // their own, with the shell's gap between them.
              OcFloat(
                key: ServerRail.privateKey,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: _squareInset),
                  child: Builder(
                    builder: (item) => Hoverable(
                      onTap: () =>
                          ref.read(navigationProvider.notifier).openHome(),
                      semanticLabel: 'Private messages',
                      onHover: (hovered) {
                        if (hovered) {
                          showPopover('private', item);
                        } else {
                          hidePopover('private');
                        }
                      },
                      onFocusChange: (focused) {
                        if (focused) {
                          showPopover('private', item);
                        } else {
                          hidePopover('private');
                        }
                      },
                      builder: (context, state) => RailItemView(
                        id: 'private',
                        name: 'Private',
                        glyph: OcIcons.chat,
                        // Its own float: the filled button alone says it's open,
                        // and it keeps the hovered shape.
                        pill: false,
                        morphs: false,
                        selected: ref.watch(homeShownProvider),
                        hovered: state.active,
                        mentions: ref.watch(privateUnreadProvider),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: OcFloats.gap),
              Expanded(
                child: OcFloat(
                  key: ServerRail.serversKey,
                  child: ReorderableListView.builder(
                    // Each item ends in its gap of 6; the first icon sits as far
                    // from the float's edge as it does from the sides.
                    padding: const EdgeInsets.only(top: _squareInset),
                    buildDefaultDragHandles: false,
                    itemCount: servers.length,
                    proxyDecorator: (child, index, animation) =>
                        Opacity(opacity: 0.9, child: child),
                    onReorderStart: (index) {
                      _reordering = true;
                      dismissImmediately();
                    },
                    onReorderEnd: (index) => _reordering = false,
                    onReorderItem: (from, to) => ref
                        .read(serverListProvider.notifier)
                        .move(servers[from].key, to),
                    itemBuilder: (context, index) => Padding(
                      key: ValueKey(servers[index].key),
                      padding: const EdgeInsets.only(bottom: 6),
                      child: ReorderableDragStartListener(
                        index: index,
                        child: _RailEntry(server: servers[index]),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: OcFloats.gap),
              Opacity(
                opacity: _addOpen ? 0 : 1,
                child: OcFloat(
                  key: ServerRail.addKey,
                  child: SizedBox(
                    height: _addSize,
                    child: Builder(
                      builder: (item) => Hoverable(
                        onTap: () => _openAdd(item),
                        semanticLabel: 'Add a server',
                        onHover: (hovered) {
                          if (hovered) {
                            showPopover('add', item);
                          } else {
                            hidePopover('add');
                          }
                        },
                        onFocusChange: (focused) {
                          if (focused) {
                            showPopover('add', item);
                          } else {
                            hidePopover('add');
                          }
                        },
                        builder: (context, state) => AnimatedContainer(
                          duration: motion.hover,
                          curve: OcMotion.curve,
                          // The hover fills the whole float, which clips it
                          // to its corners.
                          decoration: BoxDecoration(
                            color: state.active
                                ? colors.hover
                                : Colors.transparent,
                          ),
                          alignment: Alignment.center,
                          child: HoverIcon(
                            OcIcons.add,
                            size: 28,
                            color: state.active
                                ? colors.text
                                : colors.textSecondary,
                            hovered: state.active,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          // Beside the floats, not round them: an OverlayPortal puts its
          // child under a semantics node it grafts the popover onto, and
          // with the floats under it Flutter left their semantics nodes
          // orphaned, which broke the semantics tree for good. The popover
          // is placed in overlay coordinates, so the anchor needs no size.
          Positioned(
            left: 0,
            top: 0,
            child: OverlayPortal(
              controller: _portalController,
              overlayChildBuilder: (context) {
                if (!_visible || _activeId == null) {
                  return const SizedBox.shrink();
                }
                return Positioned(
                  left: 78,
                  top: _currentY,
                  child: FractionalTranslation(
                    translation: const Offset(0, -0.5),
                    child: IgnorePointer(
                      // Plugin pages under it hide behind a picture of
                      // themselves.
                      child: WebAreaCover(
                        onlyShows: true,
                        child: FadeTransition(
                          key: const Key('rail-popover-fade'),
                          opacity: _opacityController,
                          child: ScaleTransition(
                            key: const Key('rail-popover-scale'),
                            scale: _scaleController,
                            alignment: Alignment.centerLeft,
                            child: RailPopover(id: _activeId!),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
              child: const SizedBox.shrink(),
            ),
          ),
        ],
      ),
    );
  }
}

/// Inside the private messages float: with a rail item's own 3 above and below
/// its icon and the float's 1 px border, the icon sits 8 from every edge, so
/// the float is a square as wide as the rail.
const double _squareInset = 4;

/// The "Add a server" tile fills its float, a square as wide as the rail
/// (inside the border), and its hover with it.
const double _addSize = OcFloats.rail - 2;

/// Where a server's connection stands, as the rail shows it (§5.2).
enum RailConnection { connected, connecting, failed }

/// The user's own call on a server: none, in the front tab (a green badge),
/// or only in other tabs. Only one server can have the front tab's call.
enum RailVoice { none, front, background }

/// [key]'s call as the rail shows it, from the user's calls by tab.
RailVoice railVoiceOf(VoiceCallsState calls, String key) {
  if (calls.byTab[calls.frontTab]?.serverKey == key) return RailVoice.front;
  return calls.onServer(key) == null ? RailVoice.none : RailVoice.background;
}

String _stateLabel(ConnectionStatus status) => switch (status.phase) {
  ConnectionPhase.connected => 'Connected',
  ConnectionPhase.connecting => 'Connecting…',
  ConnectionPhase.reconnecting => 'Reconnecting…',
  ConnectionPhase.failed => 'Connection failed',
};

class _RailEntry extends ConsumerWidget {
  const _RailEntry({required this.server});

  final ServerSummary server;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final key = server.key;
    final selected =
        !ref.watch(homeShownProvider) &&
        ref.watch(currentServerProvider) == key;
    final status = ref.watch(serverProvider(key).select((s) => s.connection));
    final name =
        ref.watch(serverProvider(key).select((s) => s.data?.info.name)) ??
        server.name;
    final prefs = ref.watch(notificationPrefsProvider);
    final muted = prefs.serverMuted(key);
    final unread = ref.watch(
      activityProvider(key).select(
        (activity) => activity.channels.entries.any(
          (entry) => entry.value.unread && !prefs.muted(key, entry.key),
        ),
      ),
    );
    final mentions = ref.watch(activityProvider(key).select((a) => a.mentions));
    final voice = ref.watch(
      voiceCallsProvider.select((calls) => railVoiceOf(calls, key)),
    );
    final scope = RailPopoverScope.of(context);

    return Hoverable(
      onTap: () => ref.read(navigationProvider.notifier).openServer(key),
      onSecondaryTap: (position) {
        // The name popover would sit under the menu.
        scope?.dismissImmediately();
        _showMenu(context, ref, position, name);
      },
      semanticLabel: '$name, ${_stateLabel(status)}',
      selected: selected,
      focusRadius: BorderRadius.circular(OcRadius.serverIconActive),
      onHover: (hovered) {
        if (hovered) {
          scope?.showPopover(key, context);
        } else {
          scope?.hidePopover(key);
        }
      },
      onFocusChange: (focused) {
        if (focused) {
          scope?.showPopover(key, context);
        } else {
          scope?.hidePopover(key);
        }
      },
      builder: (context, state) => RailItemView(
        id: key,
        name: name,
        icon: avatarImage(
          ref,
          key,
          ref.watch(serverProvider(key).select((s) => s.data?.info.iconHash)),
        ),
        selected: selected,
        hovered: state.active,
        unread: unread && !muted,
        mentions: mentions,
        voice: voice,
        connection: switch (status.phase) {
          ConnectionPhase.connected => RailConnection.connected,
          ConnectionPhase.connecting ||
          ConnectionPhase.reconnecting => RailConnection.connecting,
          ConnectionPhase.failed => RailConnection.failed,
        },
      ),
    );
  }

  /// Mark as read · Notifications · Invite people ·
  /// Server settings (if permitted) · Copy address · — · Leave server.
  Future<void> _showMenu(
    BuildContext context,
    WidgetRef ref,
    Offset position,
    String name,
  ) {
    final data = ref.read(serverProvider(server.key)).data;
    return showOcMenu(
      context: context,
      position: position,
      entries: [
        OcMenuItem(
          label: 'Mark as read',
          icon: OcIcons.markChatRead,
          onSelected: () =>
              ref.read(activityProvider(server.key).notifier).markAllRead(),
        ),
        notifyMenu(ref, server.key),
        if (data?.can(Permissions.createInvite) ?? false)
          OcMenuItem(
            label: 'Invite people',
            icon: OcIcons.personAdd,
            onSelected: () => showInvitePeople(context, serverKey: server.key),
          ),
        if (canOpenServerSettings(data))
          OcMenuItem(
            label: 'Server settings',
            icon: OcIcons.settings,
            onSelected: () =>
                showServerSettings(context, ref, serverKey: server.key),
          ),
        OcMenuItem(
          label: 'Copy address',
          icon: OcIcons.link,
          onSelected: () {
            Clipboard.setData(ClipboardData(text: server.key));
            showOcToast(context, 'Address copied');
          },
        ),
        const OcMenuDivider(),
        OcMenuItem(
          label: 'Leave server',
          icon: OcIcons.logout,
          onSelected: () => confirmLeaveServer(context, ref, server.key, name),
        ),
      ],
    );
  }
}

/// Asks before forgetting a server (§4.1). Phase 1 has no "leave" request,
/// so the membership stays on the server and adding it again works.
Future<void> confirmLeaveServer(
  BuildContext context,
  WidgetRef ref,
  String serverKey,
  String name,
) async {
  final leave = await confirmAction(
    context,
    title: 'Leave $name?',
    message:
        '$name will be removed from this device. You stay a member, so you '
        'can add it again later.',
    action: 'Leave server',
  );
  if (!leave) return;
  // Its plugins' pages close and their storage on this device goes first.
  await ref.read(pluginWebDataProvider).clearServer(serverKey);
  await ref.read(repositoryProvider).removeServer(serverKey);
}

/// One rail item (§5.2), separate from its data so every state can be
/// drawn on its own.
class RailItemView extends StatelessWidget {
  const RailItemView({
    super.key,
    required this.id,
    required this.name,
    this.glyph,
    this.selected = false,
    this.hovered = false,
    this.unread = false,
    this.mentions = 0,
    this.connection = RailConnection.connected,
    this.icon,
    this.pill = true,
    this.morphs = true,
    this.voice = RailVoice.none,
  });

  final Object id;
  final String name;

  /// Optional glyph drawn centered instead of initials.
  final IconData? glyph;

  /// The server's icon, when it has one.
  final ImageProvider? icon;
  final bool selected;
  final bool hovered;
  final bool unread;
  final int mentions;
  final RailConnection connection;

  /// The pill on the left edge for selected, hovered and unread.
  final bool pill;

  /// Whether the icon rounds off at rest and squares to the hovered radius
  /// when hovered or selected; when false it keeps the hovered radius.
  final bool morphs;

  /// The speaker chip at the top right while the user is in a call here.
  final RailVoice voice;

  static const double height = 52;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final motion = OcMotion.of(context);
    final pill = !this.pill
        ? 0.0
        : selected
        ? 34.0
        : hovered
        ? 18.0
        : unread
        ? 8.0
        : 0.0;
    return SizedBox(
      width: OcSize.railWidth,
      height: height,
      child: Stack(
        children: [
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            child: Center(
              child: AnimatedContainer(
                duration: motion.morph,
                curve: OcMotion.curve,
                width: 4,
                height: pill,
                decoration: BoxDecoration(
                  color: colors.text,
                  borderRadius: const BorderRadius.horizontal(
                    right: Radius.circular(4),
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            top: 3,
            left: 0,
            right: 0,
            child: Center(
              child: SizedBox.square(
                dimension: OcSize.serverIcon,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    TweenAnimationBuilder<double>(
                      tween: Tween(
                        end: selected || hovered || !morphs
                            ? OcRadius.serverIconActive
                            : OcRadius.serverIcon,
                      ),
                      duration: motion.morph,
                      curve: OcMotion.curve,
                      builder: (context, radius, _) {
                        final initials = Text(
                          initialsOf(name),
                          textScaler: TextScaler.noScaling,
                          style: OcText.bodyStrong.copyWith(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            height: 1,
                            color: selected ? colors.onAccent : colors.text,
                          ),
                        );
                        final centerContent = glyph != null
                            ? StateIcon(
                                glyph!,
                                size: 20,
                                color: selected ? colors.onAccent : colors.text,
                                hovered: hovered,
                              )
                            : initials;
                        final icon = this.icon;
                        return AnimatedContainer(
                          duration: motion.hover,
                          curve: OcMotion.curve,
                          width: OcSize.serverIcon,
                          height: OcSize.serverIcon,
                          alignment: Alignment.center,
                          clipBehavior: icon == null
                              ? Clip.none
                              : Clip.antiAlias,
                          decoration: BoxDecoration(
                            color: selected
                                ? colors.accent
                                : hovered
                                ? colors.selected
                                : colors.hover,
                            borderRadius: BorderRadius.circular(radius),
                          ),
                          child: icon == null
                              ? centerContent
                              : Image(
                                  image: icon,
                                  width: OcSize.serverIcon,
                                  height: OcSize.serverIcon,
                                  fit: BoxFit.cover,
                                  gaplessPlayback: true,
                                  errorBuilder: (context, error, stack) =>
                                      centerContent,
                                ),
                        );
                      },
                    ),
                    // New messages at the bottom right: the badge at -4, its
                    // ring outside that.
                    Positioned(
                      bottom: -(4 + railBadgeRing),
                      right: -(4 + railBadgeRing),
                      child: _BadgePop(
                        child: mentions > 0
                            ? _Ringed(
                                key: const ValueKey('mentions'),
                                ring: colors.sidebar,
                                radius: 9 + railBadgeRing,
                                child: UnreadBadge(count: mentions),
                              )
                            : null,
                      ),
                    ),
                    // The top right: reconnecting or failed while the server
                    // is disconnected, else the speaker while you're in a call
                    // here.
                    Positioned(
                      top: -_TopChip.inset,
                      right: -_TopChip.inset,
                      child: _BadgePop(
                        child: connection != RailConnection.connected
                            ? _TopChip(
                                key: const Key('rail-connection'),
                                ring: colors.sidebar,
                                color: colors.sidebar,
                                icon: connection == RailConnection.failed
                                    ? OcIcons.error
                                    : OcIcons.sync,
                                iconColor: colors.textSecondary,
                              )
                            : voice != RailVoice.none
                            ? _TopChip(
                                key: const Key('rail-voice'),
                                ring: colors.sidebar,
                                // Green for the front tab's call; a call in a
                                // tab behind keeps the rail's colour.
                                color: voice == RailVoice.front
                                    ? colors.live
                                    : colors.sidebar,
                                icon: OcIcons.volumeUp,
                                iconColor: colors.text,
                              )
                            : null,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The ring of the rail's colour round a rail icon's badges, parting them
/// from the icon.
const double railBadgeRing = 3;

/// The round chip at a rail icon's top right: the new messages badge's
/// size, 18 px, in the same ring of the rail's colour ([railBadgeRing]),
/// which parts it from the icon. As far out as the badge, the ring outside that.
class _TopChip extends StatelessWidget {
  const _TopChip({
    super.key,
    required this.ring,
    required this.color,
    required this.icon,
    required this.iconColor,
  });

  /// The chip itself, inside its ring.
  static const double size = 18;
  static const double ringWidth = railBadgeRing;

  /// How far the ring's outer edge reaches past the icon's corner.
  static const double inset = 4 + ringWidth;

  final Color ring;
  final Color color;
  final IconData icon;
  final Color iconColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(ringWidth),
      decoration: BoxDecoration(color: ring, shape: BoxShape.circle),
      // Going green or back as the front tab changes fades, rather than
      // pops.
      child: AnimatedContainer(
        duration: OcMotion.of(context).hover,
        curve: OcMotion.curve,
        width: size,
        height: size,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        child: Icon(icon, size: 12, color: iconColor),
      ),
    );
  }
}

/// A rail badge coming and going: it pops in on [OcSpring.pop] from half its
/// size, and shrinks away on the exit fade. A [child] with a new key swaps the
/// same way; null shows nothing. Under reduced motion it changes at once.
class _BadgePop extends StatelessWidget {
  const _BadgePop({required this.child});

  final Widget? child;

  static const double _from = 0.5;

  @override
  Widget build(BuildContext context) {
    final motion = OcMotion.of(context);
    return AnimatedSwitcher(
      duration: motion.reduced ? Duration.zero : OcSpring.pop.settle,
      reverseDuration: motion.exit,
      // Each transition gets its own curves: the spring overshoots, and an
      // opacity can't.
      switchInCurve: Curves.linear,
      switchOutCurve: Curves.linear,
      transitionBuilder: (child, animation) => FadeTransition(
        opacity: CurvedAnimation(
          parent: animation,
          curve: OcMotion.curve,
          reverseCurve: OcMotion.curveIn,
        ),
        child: ScaleTransition(
          scale: Tween(begin: _from, end: 1.0).animate(
            CurvedAnimation(
              parent: animation,
              curve: OcSpring.pop.curve,
              reverseCurve: OcMotion.curveIn,
            ),
          ),
          child: child,
        ),
      ),
      child: child ?? const SizedBox.shrink(key: ValueKey('none')),
    );
  }
}

/// A 2 px ring in the rail's color around a badge (§5.2).
class _Ringed extends StatelessWidget {
  const _Ringed({
    super.key,
    required this.ring,
    required this.radius,
    required this.child,
  });

  final Color ring;
  final double radius;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(railBadgeRing),
      decoration: BoxDecoration(
        color: ring,
        borderRadius: BorderRadius.circular(radius),
      ),
      child: child,
    );
  }
}
