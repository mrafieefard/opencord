import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/features/members/member_avatar.dart';
import 'package:opencord/core/model/presence.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/settings/local_prefs.dart';
import 'package:opencord/features/chat/composer.dart';
import 'package:opencord/features/settings/user_settings.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/features/soundboard/soundboard_ring.dart';
import 'package:opencord/features/voice/voice_options_menu.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_motion.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/avatar.dart';
import 'package:opencord/ui/widgets/hoverable.dart';
import 'package:opencord/ui/widgets/oc_icon_button.dart';
import 'package:opencord/ui/widgets/oc_menu.dart';
import 'package:opencord/ui/widgets/popover.dart';
import 'package:opencord/ui/widgets/ellipsis_text.dart';

/// The user panel (§4.2): who you are, how you appear, and mute, deafen and
/// settings one click away.
class UserPanel extends ConsumerWidget {
  const UserPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.oc;
    final server = ref.watch(currentServerProvider);
    final self = server == null
        ? null
        : ref.watch(serverProvider(server).select((s) => s.data?.selfMember));
    final identity = ref.watch(localIdentityProvider);
    final name = self?.user.displayName ?? identity?.displayName ?? 'You';
    final presence = ref.watch(selfPresenceProvider);
    final voice = ref.watch(voiceSessionProvider);
    final session = ref.read(voiceSessionProvider.notifier);
    final afk = ref.watch(inAfkChannelProvider);
    final resting = ref.watch(restingComposerHeightProvider);
    return Container(
      height: resting != null
          ? math.max(resting, OcFloats.bottom - 2)
          : (OcFloats.bottom - 2),
      padding: const EdgeInsets.fromLTRB(8, 0, 6, 0),
      decoration: BoxDecoration(color: colors.sidebar),
      child: Row(
        children: [
          Expanded(
            child: Hoverable(
              // The panel's context: the menu opens above the panel.
              onTap: () => _choosePresence(context, ref),
              semanticLabel: '$name, ${presence.label}. Change status',
              builder: (context, state) => AnimatedContainer(
                duration: OcMotion.of(context).hover,
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: state.active ? colors.hover : null,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  children: [
                    _SelfAvatar(
                      id: self?.id ?? name,
                      name: name,
                      image: server == null
                          ? null
                          : avatarImage(ref, server, self?.user.avatarHash),
                      presence: presence.shown,
                      ringColor: state.active ? colors.hover : colors.sidebar,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          EllipsisText(
                            name,
                            style: OcText.bodyStrong.copyWith(
                              color: colors.text,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              height: 1.25,
                            ),
                          ),
                          Text(
                            presence.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: OcText.meta.copyWith(
                              color: colors.textMuted,
                              fontSize: 11,
                              height: 1.25,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          _SplitButton(
            side: AudioSide.input,
            button: (options, radius, fill) => OcIconButton(
              onSecondaryTap: options,
              borderRadius: radius,
              fill: fill,
              icon: afk ? OcIcons.micOff : OcIcons.mic,
              activeIcon: OcIcons.micOff,
              tooltip: afk
                  ? afkHint
                  : voice.muted
                  ? 'Unmute'
                  : 'Mute',
              active: !afk && voice.muted,
              // One colour at rest, hovered and muted: only the shape and the
              // background change.
              color: colors.text,
              size: OcIconButtonSize.panel,
              onPressed: afk ? null : session.toggleMute,
            ),
          ),
          _SplitButton(
            side: AudioSide.output,
            button: (options, radius, fill) => OcIconButton(
              onSecondaryTap: options,
              borderRadius: radius,
              fill: fill,
              icon: OcIcons.headphones,
              activeIcon: OcIcons.headsetOff,
              tooltip: voice.deafened ? 'Undeafen' : 'Deafen',
              active: voice.deafened,
              // One colour at rest, hovered and muted: only the shape and the
              // background change.
              color: colors.text,
              size: OcIconButtonSize.panel,
              onPressed: session.toggleDeafen,
            ),
          ),
          OcIconButton(
            icon: OcIcons.settings,
            tooltip: 'User settings',
            size: OcIconButtonSize.panel,
            onPressed: () => showUserSettings(context),
          ),
        ],
      ),
    );
  }

  Future<void> _choosePresence(BuildContext context, WidgetRef ref) {
    final rect = globalRectOf(context);
    return showOcMenu(
      context: context,
      // 8 above the panel: the rows, then the menu's padding 4 and border 1
      // at each end.
      position: rect.topLeft.translate(
        0,
        -8 - SelfPresence.values.length * 32 - 2 * (4 + 1),
      ),
      entries: [
        for (final presence in SelfPresence.values)
          OcMenuItem(
            label: presence.label,
            watchChecked: (ref) => presence == ref.watch(selfPresenceProvider),
            onSelected: () =>
                ref.read(selfPresenceProvider.notifier).choose(presence),
          ),
      ],
    );
  }
}

/// Your picture, ringed while the call hears you, or in blue while your
/// soundboard sound plays. Apart from the panel, which it would otherwise
/// rebuild many times a second.
class _SelfAvatar extends ConsumerWidget {
  const _SelfAvatar({
    required this.id,
    required this.name,
    required this.image,
    required this.presence,
    required this.ringColor,
  });

  final Object id;
  final String name;
  final ImageProvider? image;
  final Presence presence;
  final Color ringColor;

  static const double _size = 38;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The call's server, which need not be the one on screen.
    final call = ref.watch(
      voiceSessionProvider.select((s) => s.connected ? s.serverKey : null),
    );
    final me = call == null
        ? null
        : ref.watch(serverProvider(call).select((s) => s.data?.self.id));
    final speaking =
        call != null &&
        me != null &&
        ref.watch(speakingProvider(call).select((ids) => ids.contains(me)));
    final sounding =
        call != null && me != null && playingSound(ref, call, me) != null;
    return OcAvatar(
      id: id,
      name: name,
      image: image,
      size: _size,
      presence: presence,
      ringColor: ringColor,
      // The soundboard's ring takes the speaking ring's place, under the
      // presence badge like it.
      speaking: speaking || sounding,
      speakingColor: sounding ? context.oc.soundboardRing : null,
    );
  }
}

/// A button with a small chevron that opens its side's quick audio menu
/// (§4.2): the microphone's, or the speakers'. They look apart until the
/// pointer is on either, or the menu shows: then they join, the one under the
/// pointer the brighter. A right-click on the button opens the menu too.
class _SplitButton extends ConsumerStatefulWidget {
  const _SplitButton({required this.side, required this.button});

  final AudioSide side;

  /// Builds the button, given what its right-click does and, while joined,
  /// its corners and background.
  final Widget Function(
    ValueChanged<Offset> options,
    BorderRadius? radius,
    Color Function(bool lit)? fill,
  )
  button;

  @override
  ConsumerState<_SplitButton> createState() => _SplitButtonState();
}

class _SplitButtonState extends ConsumerState<_SplitButton> {
  /// The menu opens from the chevron however it was asked for.
  final _chevron = GlobalKey();
  bool _hovered = false;
  bool _open = false;

  static const _corner = Radius.circular(8);

  /// What of the pair opens the menu: the chevron, and the button by its
  /// right-click.
  List<OpenerZone> _openers(BuildContext chevron) {
    final pair = globalRectOf(context);
    final options = globalRectOf(chevron);
    final main = Rect.fromLTRB(pair.left, pair.top, options.left, pair.bottom);
    return [(rect: main, primary: false), (rect: options, primary: true)];
  }

  Future<void> _show() async {
    final chevron = _chevron.currentContext;
    if (_open || chevron == null) return;
    setState(() => _open = true);
    try {
      await showQuickAudioMenu(
        chevron,
        ref,
        widget.side,
        openers: _openers(chevron),
      );
    } finally {
      if (mounted) setState(() => _open = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final motion = OcMotion.of(context);
    final joined = _hovered || _open;
    final lit = Color.lerp(colors.selected, colors.text, 0.12)!;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 1,
        children: [
          widget.button(
            (_) => _show(),
            joined ? const BorderRadius.horizontal(left: _corner) : null,
            joined ? (on) => on ? lit : colors.selected : null,
          ),
          Hoverable(
            key: _chevron,
            onTap: _show,
            semanticLabel: switch (widget.side) {
              AudioSide.input => 'Input options',
              AudioSide.output => 'Output options',
            },
            focusRadius: BorderRadius.circular(6),
            builder: (context, state) => AnimatedContainer(
              duration: motion.hover,
              curve: OcMotion.curve,
              width: 14,
              height: OcIconButtonSize.panel.extent,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: state.active
                    ? lit
                    : joined
                    ? colors.selected
                    : colors.selected.withValues(alpha: 0),
                borderRadius: joined
                    ? const BorderRadius.horizontal(right: _corner)
                    : BorderRadius.circular(6),
              ),
              child: AnimatedRotation(
                turns: _open ? 0.5 : 0,
                duration: motion.hover,
                curve: OcMotion.curve,
                child: Icon(
                  OcIcons.expandMore,
                  size: 14,
                  color: joined || state.active
                      ? colors.text
                      : colors.textMuted,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Which quick audio menu: the microphone's or the speakers'.
enum AudioSide { input, output }

/// The quick audio menu (§4.2, §17.1): one side's device and volume, and for
/// the microphone its noise suppression and level, without opening settings.
Future<void> showQuickAudioMenu(
  BuildContext context,
  WidgetRef ref,
  AudioSide side, {
  List<OpenerZone>? openers,
}) {
  final anchor = globalRectOf(context);
  return showOcMenu(
    context: context,
    // Below the button, so the menu lines up with its edge; with no room
    // there it goes above.
    position: anchor.bottomCenter,
    anchor: anchor,
    openers: openers,
    width: 260,
    entries: switch (side) {
      AudioSide.input => microphoneEntries(context, ref),
      AudioSide.output => speakerEntries(context, ref),
    },
  );
}
