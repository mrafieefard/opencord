import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/hotkeys.dart';

import 'package:opencord/core/model/channel_kind.dart';
import 'package:opencord/core/settings/voice_view_prefs.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/providers/voice_cues.dart';
import 'package:opencord/core/settings/local_prefs.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/features/channels/channel_sidebar.dart';
import 'package:opencord/features/channels/user_panel.dart';
import 'package:opencord/features/channels/voice_panel.dart';
import 'package:opencord/features/chat/attachment_drop.dart';
import 'package:opencord/features/chat/audio_player_bar.dart';
import 'package:opencord/features/chat/chat_area.dart';
import 'package:opencord/features/chat/chat_controller.dart';
import 'package:opencord/features/chat/composer.dart';
import 'package:opencord/features/dialogs/identity_changed_dialog.dart';
import 'package:opencord/features/home/home_main.dart';
import 'package:opencord/features/home/home_sidebar.dart';
import 'package:opencord/features/home/private_chat.dart';
import 'package:opencord/features/members/member_panel.dart';
import 'package:opencord/features/music/music_access.dart';
import 'package:opencord/features/music/music_panel.dart';
import 'package:opencord/features/servers/server_rail.dart';
import 'package:opencord/features/shell/debug_menu.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/features/tabs/new_tab_button.dart';
import 'package:opencord/features/tabs/plugin_page_keeper.dart';
import 'package:opencord/features/tabs/tab_menu.dart';
import 'package:opencord/features/tabs/tab_strip.dart';
import 'package:opencord/features/tabs/voice_tabs.dart';
import 'package:opencord/features/shell/navigation_history.dart';
import 'package:opencord/features/shell/pane_button.dart';
import 'package:opencord/features/shell/pane_switch.dart';
import 'package:opencord/features/shell/shell_drawer.dart';
import 'package:opencord/features/shell/shell_keys.dart';
import 'package:opencord/features/shell/expanded_page.dart';
import 'package:opencord/features/shell/shell_layout.dart';
import 'package:opencord/features/shell/shell_splitter.dart';
import 'package:opencord/features/shell/shortcuts.dart';
import 'package:opencord/features/shell/side_slot.dart';
import 'package:opencord/features/shell/window_title.dart';
import 'package:opencord/features/settings/user_settings.dart';
import 'package:opencord/features/soundboard/soundboard_picker.dart';
import 'package:opencord/features/switcher/quick_switcher.dart';
import 'package:opencord/features/window/app_title_bar.dart';
import 'package:opencord/features/window/window_providers.dart';
import 'package:opencord/features/voice/voice_chat_slot.dart';
import 'package:opencord/features/voice/voice_dock.dart';
import 'package:opencord/features/voice/voice_focus.dart';
import 'package:opencord/features/voice/voice_fullscreen.dart';
import 'package:opencord/features/voice/voice_reconnect_bar.dart';
import 'package:opencord/features/links/app_links.dart';
import 'package:opencord/features/shell/mac_menu_bar.dart';
import 'package:opencord/ui/motion/oc_spring.dart';
import 'package:opencord/ui/motion/spring_value.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_motion.dart';
import 'package:opencord/ui/widgets/notched_float.dart';
import 'package:opencord/ui/widgets/oc_float.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/widgets/toast.dart';

/// The desktop window: rail, channel sidebar, main column and member panel
/// (§3), with the responsive rules and the app-wide shortcuts (§7).
class DesktopShell extends ConsumerStatefulWidget {
  const DesktopShell({super.key});

  static const railKey = ShellKeys.rail;
  static const sidebarKey = ShellKeys.left;
  static const mainKey = ShellKeys.main;
  static const membersKey = ShellKeys.panel;

  @override
  ConsumerState<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends ConsumerState<DesktopShell>
    with TickerProviderStateMixin {
  bool _sidebarDrawer = false;
  bool _membersDrawer = false;

  /// [_membersDrawer] is on its way out: the page's notch is already opening.
  bool _membersDrawerClosing = false;

  /// Whether the page was asked to be expanded when the shell was last built.
  bool _pageExpandedBefore = false;
  final _sidebarDrawerKey = GlobalKey<ShellDrawerState>();
  final _membersDrawerKey = GlobalKey<ShellDrawerState>();
  ShellLayout _layout = ShellLayout.wide;

  /// The left column's width, springing to its clamped target.
  late final AnimationController _sidebarWidthController =
      AnimationController.unbounded(vsync: this);
  double? _lastClampedTarget;
  final _leftDrag = _SplitterDrag();

  /// The right pane's springs are its slot's own.
  final _sideDrag = _SplitterDrag();

  @override
  void dispose() {
    _sidebarWidthController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    ref.listenManual(
      windowTitleProvider,
      (previous, title) => ref.read(nativeWindowProvider).setTitle(title),
      fireImmediately: true,
    );
    ref.listenManual(identityChangesProvider, (previous, next) {
      for (final MapEntry(key: server, value: status) in next.entries) {
        if (previous?.containsKey(server) ?? false) continue;
        final name =
            ref.read(serverProvider(server)).data?.info.name ??
            ref
                .read(serverListProvider)
                .where((summary) => summary.key == server)
                .firstOrNull
                ?.name ??
            server;
        showIdentityChanged(
          context,
          serverKey: server,
          name: name,
          status: status,
        );
      }
    });
    // The window left fullscreen by F11 or the system: the voice view goes
    // back to its place.
    ref.listenManual(
      windowStatusProvider.select((status) => status.fullscreen),
      (previous, fullscreen) {
        if (previous == true &&
            !fullscreen &&
            ref.read(voiceFullscreenProvider)) {
          ref.read(voiceFullscreenProvider.notifier).windowLeft();
        }
      },
    );
    ref.listenManual(appLinkInboxProvider, (_, links) {
      if (links.isNotEmpty) _openLinks();
    }, fireImmediately: true);
    // Voice sounds play while the shell is up (Phase 2 §12).
    ref.listenManual(voiceCuesProvider, (_, _) {});
    // The core hears which call is live and each call's flags (voice tabs).
    ref.listenManual(voiceFocusSyncProvider, (_, _) {});
    ref.listenManual(voiceTabsProvider, (_, _) {});
    // An uninstalled plugin's storage on this device is cleared.
    ref.listenManual(webStorageJanitorProvider, (_, _) {});
    // Each tab's plugin page stays alive while another place is shown.
    ref.listenManual(pluginPageKeeperProvider, (_, _) {});
    // Whatever asks for Music opens the pane too (§5.9), `/music` for one.
    ref.listenManual(rightPanelModeProvider, (_, mode) {
      if (mode == RightPanelMode.music && mounted) _openRightPanel();
    });
    // Going anywhere shuts the drawers, as the prototype's `go` does.
    ref.listenManual(navigationProvider, (_, _) {
      _sidebarDrawerKey.currentState?.close();
      _membersDrawerKey.currentState?.close();
    });
    ref.listenManual(audioNoticeProvider, (_, _) => _showNotice());
    WidgetsBinding.instance.addPostFrameCallback((_) => _showNotice());
  }

  void _showNotice() {
    if (!mounted) return;
    final notice = ref.read(audioNoticeProvider);
    if (notice == null) return;
    if (!ref.read(audioNoticeProvider.notifier).take(notice)) return;
    showOcToast(
      context,
      notice.message,
      actions: [
        if (notice.actionLabel case final label?)
          ToastAction(
            // Unmute is the only action a voice notice offers.
            icon: OcIcons.mic,
            label: label,
            onPressed: notice.onAction ?? () {},
          ),
      ],
    );
  }

  /// Opens the `opencord://` links waiting in the inbox (§15), after the
  /// frame, since they may open dialogs.
  void _openLinks() {
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      for (final text in ref.read(appLinkInboxProvider.notifier).takeAll()) {
        final link = parseAppLink(text);
        if (link == null) {
          showOcToast(context, 'Opencord cannot open that link.');
          continue;
        }
        await openAppLink(context, ref, link);
        if (!mounted) return;
      }
    });
  }

  void _toggleFullscreen() {
    final fullscreen = ref.read(windowStatusProvider).fullscreen;
    ref.read(nativeWindowProvider).setFullscreen(!fullscreen);
  }

  void _selectMembers() => _showRightPanel(RightPanelMode.people);

  /// Opens the right-side panel on [mode].
  void _showRightPanel(RightPanelMode mode) {
    ref.read(rightPanelModeProvider.notifier).set(mode);
    _openRightPanel();
  }

  /// A voice channel's chat holds the panel's place while it is open, so it
  /// closes. A drawer on its way out turns back.
  void _openRightPanel() {
    if (_layout.membersInline) {
      if (ref.read(voiceChatShownProvider)) {
        ref.read(voiceViewPrefsProvider.notifier).toggleChat();
      }
      ref.read(memberPanelProvider.notifier).open();
    } else {
      _membersDrawerKey.currentState?.reopen();
      setState(() {
        _membersDrawer = true;
        _membersDrawerClosing = false;
      });
    }
  }

  void _closeRightPanel() {
    if (_layout.membersInline) {
      ref.read(memberPanelProvider.notifier).close();
    } else {
      _membersDrawerKey.currentState?.close();
    }
  }

  /// The users list, or the music panel in its place (§5.13). What's under
  /// the new one's header fades in, and the old one goes at once.
  Widget _rightPanel({required bool music}) {
    final channel = ref.read(musicChannelProvider);
    return AnimatedSwitcher(
      duration: OcMotion.of(context).fade,
      switchInCurve: OcMotion.curve,
      layoutBuilder: (current, _) => current ?? const SizedBox.shrink(),
      transitionBuilder: (child, animation) =>
          PaneSwapFade(opacity: animation, child: child),
      child: music && channel != null
          ? MusicPanel(
              key: const ValueKey('music'),
              channel: channel,
              onClose: _closeRightPanel,
            )
          : MemberPanel(
              key: const ValueKey('people'),
              onClose: _closeRightPanel,
            ),
    );
  }

  void _toggleMembers() {
    final panelOpen = _layout.membersInline
        ? ref.read(memberPanelProvider) &&
              ref.read(serverListProvider).isNotEmpty &&
              !ref.read(voiceChatShownProvider)
        : _membersDrawer && !_membersDrawerClosing;
    final mode = ref.read(rightPanelModeProvider);
    if (panelOpen && mode == RightPanelMode.people) {
      _closeRightPanel();
    } else {
      _selectMembers();
    }
  }

  void _stepChannel(int delta, {bool unreadOnly = false}) {
    if (ref.read(homeShownProvider)) return;
    final server = ref.read(currentServerProvider);
    if (server == null) return;
    final channels = ref.read(serverProvider(server)).data?.channels;
    if (channels == null) return;
    final order = [
      for (final channel in navigableChannels(channels.values)) channel.id,
    ];
    final current = ref.read(currentChannelProvider);
    final activity = ref.read(activityProvider(server));
    final next = unreadOnly
        ? neighborWhere(order, current, delta, (id) => activity.of(id).unread)
        : neighbor(order, current, delta);
    if (next != null) {
      final nextChannel = channels[next];
      if (nextChannel != null && !canOpen(context, nextChannel)) return;
      ref.read(navigationProvider.notifier).openChannel(server, next);
    }
  }

  void _stepServer(int delta) {
    final order = [
      for (final server in ref.read(serverListProvider)) server.key,
    ];
    final next = neighbor(order, ref.read(currentServerProvider), delta);
    if (next != null) ref.read(navigationProvider.notifier).openServer(next);
  }

  /// Escape with nothing else to close: leaves voice focus mode, or marks
  /// the open channel read (§7).
  void _escape() {
    // Fullscreen first: Escape gives the window back.
    if (ref.read(voiceFullscreenProvider)) {
      ref.read(voiceFullscreenProvider.notifier).exit();
      return;
    }
    final server = ref.read(currentServerProvider);
    final channel = ref.read(currentChannelProvider);
    if (server == null || channel == null) return;
    final focus = voiceFocusProvider((server: server, channel: channel));
    if (ref.read(focus) != null) {
      ref.read(focus.notifier).clear();
      return;
    }
    ref.read(activityProvider(server).notifier).markRead(channel);
  }

  Map<Type, Action<Intent>> _actions() => {
    ChannelStepIntent: CallbackAction<ChannelStepIntent>(
      onInvoke: (intent) => _stepChannel(intent.delta),
    ),
    UnreadStepIntent: CallbackAction<UnreadStepIntent>(
      onInvoke: (intent) => _stepChannel(intent.delta, unreadOnly: true),
    ),
    ServerStepIntent: CallbackAction<ServerStepIntent>(
      onInvoke: (intent) => _stepServer(intent.delta),
    ),
    ToggleMuteIntent: CallbackAction<ToggleMuteIntent>(
      onInvoke: (_) => ref.read(voiceSessionProvider.notifier).toggleMute(),
    ),
    ToggleDeafenIntent: CallbackAction<ToggleDeafenIntent>(
      onInvoke: (_) => ref.read(voiceSessionProvider.notifier).toggleDeafen(),
    ),
    ToggleMembersIntent: CallbackAction<ToggleMembersIntent>(
      onInvoke: (_) => _toggleMembers(),
    ),
    OpenSoundboardIntent: CallbackAction<OpenSoundboardIntent>(
      onInvoke: (_) => _openSoundboard(),
    ),
    MarkReadIntent: CallbackAction<MarkReadIntent>(onInvoke: (_) => _escape()),
    UserSettingsIntent: CallbackAction<UserSettingsIntent>(
      onInvoke: (_) => showUserSettings(context),
    ),
    QuickSwitcherIntent: CallbackAction<QuickSwitcherIntent>(
      onInvoke: (_) => showQuickSwitcher(context, ref),
    ),
    DebugMenuIntent: CallbackAction<DebugMenuIntent>(
      onInvoke: (_) => showDebugMenu(context, ref),
    ),
    FullscreenIntent: CallbackAction<FullscreenIntent>(
      onInvoke: (_) => _toggleFullscreen(),
    ),
    ..._tabActions(),
    BackIntent: CallbackAction<BackIntent>(
      onInvoke: (_) => ref.read(navigationHistoryProvider.notifier).back(),
    ),
    ForwardIntent: CallbackAction<ForwardIntent>(
      onInvoke: (_) => ref.read(navigationHistoryProvider.notifier).forward(),
    ),
  };

  /// The tab keys (voice tabs §3.10). Each is off when it has nothing to
  /// do, so the key goes on to whatever else wants it.
  Map<Type, Action<Intent>> _tabActions() {
    VoiceTabsNotifier tabs() => ref.read(voiceTabsProvider.notifier);
    int count() => ref.read(voiceTabsProvider).tabs.length;
    return {
      NewTabIntent: _TabAction<NewTabIntent>(
        (_) => count() < maxTabs,
        (_) => tabs().add(),
      ),
      CloseTabIntent: _TabAction<CloseTabIntent>(
        (_) => count() > 1,
        (_) => tabs().close(ref.read(voiceTabsProvider).front),
      ),
      ReopenTabIntent: _TabAction<ReopenTabIntent>(
        (_) => tabs().canReopen,
        (_) => tabs().reopenClosed(),
      ),
      NextTabIntent: _TabAction<NextTabIntent>(
        (_) => count() > 1,
        (_) => tabs().next(),
      ),
      PreviousTabIntent: _TabAction<PreviousTabIntent>(
        (_) => count() > 1,
        (_) => tabs().previous(),
      ),
      TabAtIntent: _TabAction<TabAtIntent>(
        (intent) =>
            count() > 1 && (intent.index == 8 || intent.index < count()),
        (intent) => tabs().activateIndex(intent.index),
      ),
    };
  }

  /// From the keyboard there is no button to open it from: it opens above
  /// the window's bottom middle.
  void _openSoundboard() {
    final voice = ref.read(voiceSessionProvider);
    if (!voice.connected ||
        !ref.read(repositoryProvider).capabilities.soundboard) {
      return;
    }
    if (voice.deafened) {
      showOcToast(context, 'Undeafen to use the soundboard.');
      return;
    }
    final size = MediaQuery.sizeOf(context);
    showSoundboardPicker(
      context,
      anchor: Rect.fromCenter(
        center: Offset(size.width / 2, size.height - OcSpace.s24),
        width: 1,
        height: 1,
      ),
    );
  }

  /// The splitter after the left column, [width] wide now (§5.7).
  Widget _leftSplitter({
    required double width,
    required double min,
    required double max,
  }) {
    final saved = ref.read(sidebarWidthProvider.notifier);
    return Positioned(
      left:
          OcFloats.gap +
          OcFloats.rail +
          OcFloats.gap +
          width +
          (OcFloats.gap - ShellSplitter.hitWidth) / 2,
      top: 0,
      bottom: OcFloats.gap,
      child: ShellSplitter(
        label: 'Resize the channel list',
        gapKey: ShellKeys.splitter,
        currentWidth: width,
        minWidth: min,
        maxWidth: max,
        isDragging: _leftDrag.active,
        onDragStart: () {
          _sidebarWidthController.stop();
          setState(() => _leftDrag.start(width.clamp(min, max)));
        },
        onDragDelta: (delta) => setState(() {
          _leftDrag.move(delta, min, max);
          _sidebarWidthController.value = _leftDrag.width;
        }),
        onDragEnd: () {
          if (!_leftDrag.active) return;
          final dragged = _leftDrag.width;
          var moved = false;
          setState(() {
            moved = _leftDrag.end();
            // A click changes nothing: a spring it stopped carries on.
            _lastClampedTarget = moved
                ? dragged
                : _sidebarWidthController.value;
          });
          if (moved) saved.save(dragged);
        },
        onReset: saved.reset,
        onStep: (delta) {
          final next = (width + delta).clamp(min, max);
          _sidebarWidthController.value = next;
          _lastClampedTarget = next;
          saved.save(next);
          setState(() {});
        },
      ),
    );
  }

  /// The splitter before the right pane, at its resting edge while its slot
  /// is open (follow-ups §2). The pane's own springs settle it.
  Widget _sideSplitter({
    required SideContent side,
    required double width,
    required double min,
    required double max,
  }) {
    final saved = ref.read(sideWidthProvider(side).notifier);
    return Positioned(
      right: OcFloats.gap + width + (OcFloats.gap - ShellSplitter.hitWidth) / 2,
      top: 0,
      bottom: OcFloats.gap,
      child: ShellSplitter(
        label: 'Resize the right pane',
        gapKey: ShellKeys.sideSplitter,
        growsLeft: true,
        currentWidth: width,
        minWidth: min,
        maxWidth: max,
        isDragging: _sideDrag.active,
        onDragStart: () => setState(() => _sideDrag.start(width)),
        onDragDelta: (delta) => setState(() => _sideDrag.move(delta, min, max)),
        onDragEnd: () {
          if (!_sideDrag.active) return;
          final dragged = _sideDrag.width;
          var moved = false;
          setState(() => moved = _sideDrag.end());
          if (moved) saved.save(dragged);
        },
        onReset: saved.reset,
        onStep: (delta) => saved.save((width + delta).clamp(min, max)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final serverView =
        !ref.watch(homeShownProvider) &&
        ref.watch(serverListProvider.select((servers) => servers.isNotEmpty));
    final paneWanted =
        ref.watch(memberPanelProvider) && !ref.watch(voiceChatShownProvider);

    final server = ref.watch(currentServerProvider);
    final channelId = ref.watch(currentChannelProvider);
    final channel = server == null
        ? null
        : ref.watch(
            serverProvider(
              server,
            ).select((state) => state.data?.channels[channelId]),
          );
    final open = server == null || channel == null
        ? null
        : (server: server, channel: channel.id);
    final isVoice =
        !ref.watch(homeShownProvider) &&
        channel != null &&
        channel.kind == ChannelKind.voice;
    // The voice view has the whole window: all else is out of sight, and
    // still in the tree, so nothing in it is rebuilt.
    final wantsFullscreen = ref.watch(voiceFullscreenProvider);
    final fullscreen = wantsFullscreen && isVoice;
    if (wantsFullscreen && !isVoice) {
      // Left the voice page some other way: the window comes back.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) ref.read(voiceFullscreenProvider.notifier).exit();
      });
    }

    // The voice channel open, or else the one this device is in: the
    // now-playing card opens its music from a text channel too (§19.3).
    final musicChannel = ref.watch(musicChannelProvider);
    final musicShown =
        musicChannel != null &&
        ref.watch(musicOfferedProvider(musicChannel)) &&
        ref.watch(rightPanelModeProvider) == RightPanelMode.music;

    // Text fields (the composer, searches) need Material underneath.
    return Material(
      type: MaterialType.transparency,
      child: Shortcuts(
        shortcuts: leavingKeybinds(
          shellShortcuts(Theme.of(context).platform),
          ref.watch(keybindsProvider.select((keybinds) => keybinds.bound)),
        ),
        child: Actions(
          actions: _actions(),
          child: MacMenuBar(
            child: Listener(
              onPointerDown: (event) {
                if (ref.read(recordingKeybindProvider)) return;
                if (event.buttons & kBackMouseButton != 0) {
                  if (!_isBound(ref, MouseButton.back)) {
                    ref.read(navigationHistoryProvider.notifier).back();
                  }
                } else if (event.buttons & kForwardMouseButton != 0) {
                  if (!_isBound(ref, MouseButton.forward)) {
                    ref.read(navigationHistoryProvider.notifier).forward();
                  }
                }
              },
              child: Focus(
                autofocus: true,
                child: ColoredBox(
                  color: colors.rail,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Offstage(
                        offstage: fullscreen,
                        child: AppTitleBar(
                          leading: const HistoryArrows(),
                          strip: (bounds) => VoiceTabStrip(
                            bounds: bounds,
                            onMenu: (context, ref, tabId, at) =>
                                showTabMenu(context, ref, tabId, at: at),
                          ),
                          plus: const NewTabButton(),
                        ),
                      ),
                      const VoiceReconnectBar(),
                      Expanded(
                        child: LayoutBuilder(
                          builder: (context, constraints) {
                            final layout = ShellLayout.forWidth(
                              constraints.maxWidth,
                            );
                            _layout = layout;
                            // The channel list gives the page its room.
                            final asked = ref.watch(pageExpandedProvider);
                            final expanded =
                                layout.sidebarInline && serverView && asked;
                            // Only a page just expanded has panels to lower.
                            final justAsked = asked && !_pageExpandedBefore;
                            _pageExpandedBefore = asked;
                            final listTaken =
                                layout.sidebarInline &&
                                !expanded &&
                                !fullscreen;
                            final window = constraints.maxWidth;
                            final defaultWidth = layout.sidebarWidth;
                            final savedWidth = ref.watch(sidebarWidthProvider);
                            final targetWidth = savedWidth ?? defaultWidth;

                            // Decided by the chat's default width, so
                            // dragging it never flips it to the full page.
                            final hasRoomForBoth =
                                (window -
                                    (OcFloats.gap +
                                        OcFloats.rail +
                                        OcFloats.gap +
                                        (listTaken ? targetWidth : 0) +
                                        OcFloats.gap +
                                        OcFloats.gap) -
                                    OcFloats.voiceChat -
                                    OcFloats.gap) >=
                                OcFloats.voiceStageMin;
                            final voiceChat = ref.watch(voiceChatShownProvider);
                            final voiceChatInSlot =
                                isVoice &&
                                voiceChat &&
                                hasRoomForBoth &&
                                !fullscreen;
                            final voiceChatAlone =
                                isVoice &&
                                voiceChat &&
                                !hasRoomForBoth &&
                                !fullscreen;

                            final side = voiceChatInSlot
                                ? SideContent.voiceChat
                                : (musicShown
                                      ? SideContent.music
                                      : SideContent.people);

                            final paneOpen =
                                !fullscreen &&
                                (layout.membersInline
                                    ? (paneWanted || voiceChatInSlot)
                                    : _membersDrawer && !_membersDrawerClosing);
                            final slotOpen =
                                layout.membersInline &&
                                (paneWanted || voiceChatInSlot) &&
                                serverView &&
                                !fullscreen;

                            // The pane gives way first, down to its minimum,
                            // then the left column (follow-ups §2).
                            final sideMin = side.minWidth;
                            final sideMax = math.max(
                              sideMin,
                              math.min(
                                OcFloats.sideMax,
                                window -
                                    OcFloats.rail -
                                    4 * OcFloats.gap -
                                    (listTaken
                                        ? targetWidth.clamp(
                                            OcFloats.leftMin,
                                            OcFloats.leftMax,
                                          )
                                        : 0) -
                                    side.mainMin,
                              ),
                            );
                            final sideTarget =
                                ref.watch(sideWidthProvider(side)) ??
                                side.defaultWidth;
                            // A drawer is at its default width.
                            final paneWidth = !layout.membersInline
                                ? side.defaultWidth
                                : _sideDrag.active
                                ? _sideDrag.width
                                : sideTarget.clamp(sideMin, sideMax);

                            final minWidth = OcFloats.leftMin;
                            final maxWidth = math.max(
                              minWidth,
                              math.min(
                                OcFloats.leftMax,
                                window -
                                    OcFloats.rail -
                                    4 * OcFloats.gap -
                                    (slotOpen ? paneWidth : 0) -
                                    OcFloats.mainMin,
                              ),
                            );
                            final clampedTarget = targetWidth.clamp(
                              minWidth,
                              maxWidth,
                            );

                            if (!_leftDrag.active) {
                              if (_lastClampedTarget == null) {
                                _sidebarWidthController.value = clampedTarget;
                                _lastClampedTarget = clampedTarget;
                              } else if (_lastClampedTarget != clampedTarget) {
                                _lastClampedTarget = clampedTarget;
                                if (MediaQuery.disableAnimationsOf(context)) {
                                  _sidebarWidthController.value = clampedTarget;
                                } else {
                                  _sidebarWidthController.animateWith(
                                    OcSpring.pane.simulation(
                                      _sidebarWidthController.value,
                                      clampedTarget,
                                      _sidebarWidthController.velocity,
                                    ),
                                  );
                                }
                              }
                            }

                            return AnimatedBuilder(
                              animation: _sidebarWidthController,
                              builder: (context, _) {
                                final currentSidebarWidth = _leftDrag.active
                                    ? _leftDrag.width
                                    : _sidebarWidthController.value;

                                return SpringValue.listenable(
                                  // No pane button in fullscreen, so no notch for it.
                                  target: paneOpen || fullscreen
                                      ? 0
                                      : OcFloats.notch,
                                  spring: OcSpring.pane,
                                  falling: OcSpring.paneOut,
                                  fallingDelay: OcMotion.notchDelay,
                                  builder: (context, notch, _) => ShellMetrics(
                                    mainInner: ShellMetrics.mainInnerFor(
                                      window: constraints.maxWidth,
                                      left: listTaken ? currentSidebarWidth : 0,
                                      side: slotOpen ? paneWidth : 0,
                                      rail: !fullscreen,
                                    ),
                                    // Only a server's page has a notch, and it
                                    // goes and comes with the page.
                                    notch: serverView && !fullscreen
                                        ? notch
                                        : const AlwaysStoppedAnimation(0.0),
                                    layout: layout,
                                    child: Stack(
                                      children: [
                                        Padding(
                                          padding: EdgeInsets.fromLTRB(
                                            OcFloats.gap,
                                            fullscreen ? OcFloats.gap : 0,
                                            OcFloats.gap,
                                            // Fullscreen, the frame under the
                                            // page is the page's own: the
                                            // pointer there asks for the
                                            // controls.
                                            fullscreen ? 0 : OcFloats.gap,
                                          ),
                                          child: Row(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.stretch,
                                            children: [
                                              // The rail gives the update
                                              // square its room while an
                                              // update waits.
                                              Offstage(
                                                offstage: fullscreen,
                                                child: const SizedBox(
                                                  width: OcSize.railWidth,
                                                  child: Column(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .stretch,
                                                    children: [
                                                      Expanded(
                                                        // Three floats of
                                                        // its own.
                                                        child: KeyedSubtree(
                                                          key: ShellKeys.rail,
                                                          child: ServerRail(),
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              ),
                                              if (layout.sidebarInline)
                                                _ListSlot(
                                                  open:
                                                      !expanded && !fullscreen,
                                                  width: currentSidebarWidth,
                                                  child: _LeftColumn(
                                                    panels: !expanded,
                                                  ),
                                                ),
                                              SizedBox(
                                                width: fullscreen
                                                    ? 0
                                                    : OcFloats.gap,
                                              ),
                                              Expanded(
                                                // Toasts sit at the bottom
                                                // of the main column, the
                                                // same place on every page.
                                                child: ToastAnchor(
                                                  child: _MainColumn(
                                                    layout: layout,
                                                    paneOpen: paneOpen,
                                                    onOpenPane: _openRightPanel,
                                                    voiceChatAlone:
                                                        voiceChatAlone,
                                                    fullscreen: fullscreen,
                                                    onOpenSidebar:
                                                        layout.sidebarInline
                                                        ? null
                                                        : () => setState(
                                                            () =>
                                                                _sidebarDrawer =
                                                                    true,
                                                          ),
                                                  ),
                                                ),
                                              ),
                                              if (layout.membersInline)
                                                SideSlot(
                                                  open: slotOpen,
                                                  width: paneWidth,
                                                  float: !voiceChatInSlot,
                                                  // A click alone moves
                                                  // nothing, nor stops a
                                                  // spring.
                                                  immediate:
                                                      _sideDrag.active &&
                                                      _sideDrag.moved,
                                                  child:
                                                      voiceChatInSlot &&
                                                          open != null
                                                      ? VoiceChatSlot(
                                                          channel: open,
                                                          onClose: () => ref
                                                              .read(
                                                                voiceViewPrefsProvider
                                                                    .notifier,
                                                              )
                                                              .toggleChat(),
                                                        )
                                                      : _rightPanel(
                                                          music: musicShown,
                                                        ),
                                                ),
                                            ],
                                          ),
                                        ),
                                        // Over the floats, so their hit areas
                                        // can reach 4 into each.
                                        if (listTaken)
                                          _leftSplitter(
                                            width: currentSidebarWidth,
                                            min: minWidth,
                                            max: maxWidth,
                                          ),
                                        if (slotOpen)
                                          _sideSplitter(
                                            side: side,
                                            width: paneWidth,
                                            min: sideMin,
                                            max: sideMax,
                                          ),
                                        if (expanded && !fullscreen)
                                          Positioned.fill(
                                            // Keyed: a splitter coming or
                                            // going before it must not
                                            // make it anew, which raises
                                            // its panels.
                                            key: const ValueKey('auto-hide'),
                                            child: AutoHideColumn(
                                              raised: justAsked,
                                              left:
                                                  OcFloats.gap * 2 +
                                                  OcFloats.rail,
                                              width: currentSidebarWidth,
                                              list: const _LeftColumn(
                                                panels: false,
                                              ),
                                              panels: const _LeftPanels(),
                                            ),
                                          ),
                                        if (!layout.sidebarInline &&
                                            _sidebarDrawer)
                                          ShellDrawer(
                                            key: _sidebarDrawerKey,
                                            fromRight: false,
                                            inset:
                                                OcFloats.gap * 2 +
                                                OcFloats.rail,
                                            width: layout.leftDrawerWidth(
                                              constraints.maxWidth,
                                            ),
                                            onClose: () => setState(
                                              () => _sidebarDrawer = false,
                                            ),
                                            child: const _LeftColumn(),
                                          ),
                                        if (!layout.membersInline &&
                                            _membersDrawer)
                                          ShellDrawer(
                                            key: _membersDrawerKey,
                                            fromRight: true,
                                            width: paneWidth,
                                            onClosing: () => setState(
                                              () =>
                                                  _membersDrawerClosing = true,
                                            ),
                                            onClose: () => setState(() {
                                              _membersDrawer = false;
                                              _membersDrawerClosing = false;
                                            }),
                                            child: _rightPanel(
                                              music: musicShown,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                            );
                          },
                        ),
                      ),
                    ],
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

/// A splitter's drag (§5.7): the width its column shows meanwhile, and where
/// the pointer has the edge, limits aside. Past a limit the column waits for
/// the pointer to come back.
class _SplitterDrag {
  bool active = false;

  /// Whether the pointer has moved since it went down: a click moves nothing.
  bool moved = false;
  double width = 0;
  double _pointer = 0;

  void start(double from) {
    active = true;
    moved = false;
    width = from;
    _pointer = from;
  }

  /// The column [delta] wider, kept within [min] and [max].
  void move(double delta, double min, double max) {
    moved = true;
    _pointer += delta;
    width = _pointer.clamp(min, max);
  }

  /// Ends the drag, and says whether it moved anything.
  bool end() {
    final wasMoved = moved;
    active = false;
    moved = false;
    return wasMoved;
  }
}

/// The left column's place beside the rail, the gap before it included. It
/// closes toward the rail, its content keeping its width.
class _ListSlot extends StatelessWidget {
  const _ListSlot({
    required this.open,
    required this.width,
    required this.child,
  });

  final bool open;
  final double width;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return SpringValue(
      target: open ? 1 : 0,
      spring: OcSpring.pane,
      falling: OcSpring.paneOut,
      immediate: MediaQuery.disableAnimationsOf(context),
      builder: (context, value, column) {
        final shown = value.clamp(0.0, 1.0);
        final full = OcFloats.gap + width;
        return SizedBox(
          width: full * shown,
          // Gone, it keeps its place in the list.
          child: Offstage(
            offstage: shown == 0,
            child: ClipRect(
              // At rest nothing is cut, and the floats keep their shadows.
              clipBehavior: shown < 1 ? Clip.hardEdge : Clip.none,
              child: OverflowBox(
                alignment: Alignment.centerRight,
                minWidth: full,
                maxWidth: full,
                child: column,
              ),
            ),
          ),
        );
      },
      child: Padding(
        padding: const EdgeInsets.only(left: OcFloats.gap),
        child: KeyedSubtree(key: ShellKeys.left, child: child),
      ),
    );
  }
}

/// The left column: head slot, channels float, voice panel and user panel (§2).
class _LeftColumn extends ConsumerWidget {
  const _LeftColumn({this.panels = true});

  /// Off while they float over an expanded page on their own.
  final bool panels;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.oc;
    final homeShown = ref.watch(homeShownProvider);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (homeShown) const HomeHead() else const ServerHead(),
        const SizedBox(height: OcFloats.gap),
        Expanded(
          child: OcFloat(
            key: ShellKeys.channels,
            color: colors.sidebar,
            child: homeShown ? const HomeSidebar() : const ChannelSidebar(),
          ),
        ),
        if (panels) const _LeftPanels(),
      ],
    );
  }
}

/// The voice panel and user panel under the channels float.
class _LeftPanels extends StatelessWidget {
  const _LeftPanels();

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _VoiceCardSlot(),
        const SizedBox(height: OcFloats.gap),
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: OcFloats.bottom),
          child: const OcFloat(key: ShellKeys.me, child: UserPanel()),
        ),
      ],
    );
  }
}

/// The animated slot for the voice connected card (§5.5).
///
/// Springs into view on [OcSpring.pane] and leaves on [OcSpring.paneOut].
/// Keeps showing the last channel name while leaving so nothing jumps.
class _VoiceCardSlot extends ConsumerStatefulWidget {
  const _VoiceCardSlot();

  @override
  ConsumerState<_VoiceCardSlot> createState() => _VoiceCardSlotState();
}

class _VoiceCardSlotState extends ConsumerState<_VoiceCardSlot> {
  String? _lastServer;
  int? _lastChannel;

  @override
  Widget build(BuildContext context) {
    final voice = ref.watch(voiceSessionProvider);
    final inVoice = voice.serverKey != null && voice.channelId != null;
    if (inVoice) {
      _lastServer = voice.serverKey;
      _lastChannel = voice.channelId;
    }

    final colors = context.oc;

    return SpringValue(
      target: inVoice ? 1.0 : 0.0,
      spring: OcSpring.pane,
      falling: OcSpring.paneOut,
      builder: (context, factor, child) {
        if ((factor <= 0.0001 && !inVoice) ||
            _lastServer == null ||
            _lastChannel == null) {
          return const SizedBox.shrink();
        }
        final shown = factor.clamp(0.0, 1.0);
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(height: OcFloats.gap * shown),
            ClipRRect(
              key: ShellKeys.vcard,
              // At rest nothing is cut, and the float keeps its shadow.
              clipBehavior: shown < 1 ? Clip.antiAlias : Clip.none,
              borderRadius: BorderRadius.circular(OcFloats.radius),
              child: Align(
                alignment: Alignment.topCenter,
                heightFactor: shown,
                child: OcFloat(
                  color: colors.sidebar,
                  child: VoiceConnectedPanel(
                    serverKey: inVoice ? voice.serverKey : _lastServer,
                    channelId: inVoice ? voice.channelId : _lastChannel,
                    inVoice: inVoice,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// The main column: main float with notch, and composer float underneath (§2).
class _MainColumn extends ConsumerWidget {
  const _MainColumn({
    required this.layout,
    required this.paneOpen,
    required this.onOpenPane,
    required this.onOpenSidebar,
    this.voiceChatAlone = false,
    this.fullscreen = false,
  });

  final ShellLayout layout;
  final bool paneOpen;
  final VoidCallback onOpenPane;
  final VoidCallback? onOpenSidebar;
  final bool voiceChatAlone;

  /// The voice view has the whole window.
  final bool fullscreen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.oc;
    final homeShown = ref.watch(homeShownProvider);
    final currentPeer = ref.watch(currentPeerProvider);
    // Here, above the main float and the composer float: a provider that
    // first refreshes in one of them can't tell the other during the build.
    if (currentPeer != null) {
      ref.watch(contactNameProvider(currentPeer));
      ref.watch(sharedServersProvider(currentPeer));
    }

    final server = ref.watch(currentServerProvider);
    final channelId = ref.watch(currentChannelProvider);
    final channel = server == null
        ? null
        : ref.watch(
            serverProvider(
              server,
            ).select((state) => state.data?.channels[channelId]),
          );
    final open = server == null || channel == null
        ? null
        : (server: server, channel: channel.id);
    final noServers = ref.watch(
      serverListProvider.select((servers) => servers.isEmpty),
    );

    final bool isChat;
    final bool isVoice;
    if (homeShown) {
      isChat = currentPeer != null;
      isVoice = false;
    } else {
      isChat = !noServers && open != null && channel!.kind.isTextLike;
      isVoice =
          !noServers && open != null && channel!.kind == ChannelKind.voice;
    }

    final hasComposer = isChat || (isVoice && voiceChatAlone);

    Widget mainContent;
    Widget? composerContent;

    if (homeShown) {
      mainContent = HomeMain(
        onOpenSidebar: onOpenSidebar,
        includeComposer: false,
      );
      if (currentPeer != null) {
        composerContent = PrivateChatBottomBar(
          key: ValueKey(('private-composer', currentPeer)),
          peer: currentPeer,
        );
      }
    } else {
      mainContent = ChatArea(
        onOpenSidebar: onOpenSidebar,
        includeComposer: false,
        voiceChatAlone: voiceChatAlone,
      );
      if (hasComposer && open != null) {
        composerContent = Composer(
          key: ValueKey(('composer', open)),
          channel: open,
          controller: ref.read(chatControllerProvider),
        );
      }
    }

    final isChannelChat = !homeShown && isChat;
    final notch = ShellMetrics.maybeOf(context)!.notch;
    return AttachmentDropZone(
      channel: isChannelChat ? open : null,
      radius: OcFloats.radius,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Its own float above the main page, on every page.
          const AudioPlayerBar(),
          Expanded(
            child: Stack(
              children: [
                Positioned.fill(
                  child: (isVoice && !voiceChatAlone)
                      ? VoiceDockActivityScope(
                          edgeOnly: fullscreen,
                          child: Stack(
                            children: [
                              Positioned(
                                left: 0,
                                top: 0,
                                right: 0,
                                bottom: fullscreen ? DockEdgeTrigger.edge : 0,
                                child: NotchedFloat(
                                  key: ShellKeys.main,
                                  notch: notch,
                                  color: colors.chat,
                                  child: mainContent,
                                ),
                              ),
                              // The window's bottom edge, outside the page.
                              if (fullscreen)
                                const Positioned(
                                  left: 0,
                                  right: 0,
                                  bottom: 0,
                                  height: DockEdgeTrigger.reach,
                                  child: DockEdgeTrigger(),
                                ),
                            ],
                          ),
                        )
                      : NotchedFloat(
                          key: ShellKeys.main,
                          notch: notch,
                          color: colors.chat,
                          child: mainContent,
                        ),
                ),
                if (!homeShown && !noServers && !fullscreen)
                  Positioned(
                    top: 0,
                    right: 0,
                    child: PaneButton(
                      notch: notch,
                      open: paneOpen,
                      onOpen: onOpenPane,
                    ),
                  ),
              ],
            ),
          ),
          if (hasComposer && composerContent != null) ...[
            const SizedBox(height: OcFloats.gap),
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: OcFloats.bottom),
              child: OcFloat(
                key: ShellKeys.composer,
                color: colors.sidebar,
                child: composerContent,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Whether [button] is bound to a keybind whose modifiers are currently held.
bool _isBound(WidgetRef ref, MouseButton button) {
  final bound = ref.read(keybindsProvider).bound;
  final keyboard = HardwareKeyboard.instance;
  for (final binding in bound) {
    final accelerator = Accelerator.parse(binding.keys);
    if (accelerator != null && accelerator.button == button) {
      if (accelerator.modifiersHeld(keyboard)) {
        return true;
      }
    }
  }
  return false;
}

/// A tab key's action: enabled only when it has something to do.
class _TabAction<T extends Intent> extends Action<T> {
  _TabAction(this._enabled, this._run);

  final bool Function(T intent) _enabled;
  final void Function(T intent) _run;

  @override
  bool isEnabled(T intent) => _enabled(intent);

  @override
  Object? invoke(T intent) {
    _run(intent);
    return null;
  }
}
