import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/features/chat/voice/voice_recorder_state.dart';
import 'package:opencord/features/desktop/cisco_openh264.dart';
import 'package:opencord/features/desktop/cisco_openh264_warning.dart';
import 'package:opencord/features/plugins/activity_picker.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/features/soundboard/soundboard_menu.dart';
import 'package:opencord/features/tabs/voice_tabs.dart';
import 'package:opencord/features/soundboard/soundboard_picker.dart';
import 'package:opencord/features/voice/camera_menu.dart';
import 'package:opencord/features/voice/connection_info.dart';
import 'package:opencord/features/voice/noise_chip.dart';
import 'package:opencord/features/voice/voice_controls.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_motion.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/hoverable.dart';
import 'package:opencord/ui/widgets/oc_icon_button.dart';
import 'package:opencord/ui/widgets/oc_menu.dart';
import 'package:opencord/ui/widgets/popover.dart';
import 'package:opencord/ui/widgets/state_icon.dart';

/// The voice connected panel (§5.5), above the user panel while in voice.
class VoiceConnectedPanel extends ConsumerWidget {
  const VoiceConnectedPanel({
    super.key,
    this.serverKey,
    this.channelId,
    this.inVoice = true,
  });

  final String? serverKey;
  final int? channelId;
  final bool inVoice;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final voice = ref.watch(voiceSessionProvider);
    final server = serverKey ?? voice.serverKey;
    final chId = channelId ?? voice.channelId;
    if (server == null || chId == null) return const SizedBox.shrink();
    final colors = context.oc;
    final channel = ref.watch(
      serverProvider(server).select((s) => s.data?.channels[chId]?.name),
    );
    final serverName = ref.watch(
      serverProvider(server).select((s) => s.data?.info.name),
    );
    final capabilities = ref.read(repositoryProvider).capabilities;
    final activities = watchCanStartActivity(ref);
    final afk = ref.watch(inAfkChannelProvider);
    final connection = ref.watch(voiceConnectionProvider);
    final isRecordingVoice = ref.watch(isRecordingVoiceProvider);
    final status = isRecordingVoice
        ? 'Recording a voice message'
        : (connection?.phase.label ?? 'Voice connected');
    final detail = connection?.detail;
    // Rebuilt when the bars change, not with every report.
    final bars = ref.watch(voiceStatsProvider.select((stats) => stats?.bars));
    final quality = bars == null ? null : connectionQuality(bars);
    // The live call shows in every tab (voice tabs spec §3.6): say so where
    // another tab holds it, and mute the title when it isn't heard.
    final (elsewhere, heard) = ref.watch(
      voiceCallsProvider.select((calls) {
        final live = calls.live;
        if (live == null) return (false, true);
        return (live.tabId != calls.frontTab, calls.hears(live));
      }),
    );
    final rounded = BorderRadius.circular(8);
    return IgnorePointer(
      // On its way out it only shows the channel it was in.
      ignoring: !inVoice,
      child: Container(
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 10),
        decoration: BoxDecoration(color: colors.sidebar),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (ref.watch(ciscoOpenH264BlocksVideoProvider)) ...[
              const CiscoOpenH264Warning(),
              const SizedBox(height: 8),
            ],
            Row(
              children: [
                Expanded(
                  child: Hoverable(
                    onTap: () async {
                      if (await goToCall(ref, server, chId)) return;
                      ref
                          .read(navigationProvider.notifier)
                          .openChannel(server, chId);
                    },
                    onSecondaryTap: (pos) => showPopover<void>(
                      context: context,
                      anchor: Rect.fromLTWH(pos.dx, pos.dy, 1, 1),
                      side: PopoverSide.right,
                      builder: (_) => const ConnectionGraph(),
                    ),
                    focusRadius: rounded,
                    builder: (context, state) => AnimatedContainer(
                      duration: OcMotion.of(context).hover,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: state.active ? colors.hover : null,
                        borderRadius: rounded,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _ConnectionStatusRow(
                            status: status,
                            detail: detail,
                            quality: quality,
                            heard: heard,
                          ),
                          const SizedBox(height: 1),
                          Semantics(
                            label:
                                '${channel ?? 'Voice'}, ${serverName ?? ''}. Open the voice view',
                            button: true,
                            child: Text(
                              '${channel ?? ''} / ${serverName ?? ''}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: OcText.meta.copyWith(
                                fontSize: 12.5,
                                height: 1.35,
                                color: colors.textMuted,
                              ),
                            ),
                          ),
                          if (elsewhere)
                            Text(
                              'In another tab',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: OcText.meta.copyWith(
                                fontSize: 12.5,
                                height: 1.35,
                                color: colors.textMuted,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                const NoiseChip(),
                const SizedBox(width: 6),
                OcIconButton(
                  icon: OcIcons.callEnd,
                  iconSize: 20,
                  tooltip: 'Disconnect',
                  size: OcIconButtonSize.compact,
                  color: colors.textSecondary,
                  onPressed: () => leaveVoice(context, ref),
                ),
              ],
            ),
            if (capabilities.camera ||
                capabilities.screenShare ||
                capabilities.soundboard ||
                activities) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  for (final (index, toggle) in [
                    if (capabilities.camera)
                      _Toggle(
                        icon: voice.camera
                            ? OcIcons.videocam
                            : OcIcons.videocamOff,
                        label: 'Camera',
                        active: voice.camera,
                        hint: afk && !voice.camera ? afkHint : null,
                        onTap: afk && !voice.camera
                            ? null
                            : () => toggleCamera(context, ref),
                        onSecondaryTap: (position) => showCameraMenu(
                          context,
                          ref,
                          position,
                          settings: true,
                        ),
                      ),
                    if (capabilities.screenShare)
                      Builder(
                        builder: (button) => _Toggle(
                          icon: OcIcons.screenShare,
                          label: voice.screensharing ? 'Live' : 'Screen',
                          active: voice.screensharing,
                          hint: afk ? afkHint : null,
                          onTap: afk
                              ? null
                              : () => screenshareControl(
                                  context,
                                  ref,
                                  anchor: globalRectOf(button),
                                ),
                        ),
                      ),
                    if (activities)
                      _Toggle(
                        icon: OcIcons.activity,
                        label: 'Activities',
                        active: false,
                        hint: afk ? afkHint : null,
                        onTap: afk ? null : () => showActivityPicker(context),
                      ),
                    if (capabilities.soundboard)
                      Builder(
                        builder: (button) => _Toggle(
                          icon: OcIcons.speaker,
                          label: 'Soundboard',
                          hint: afk
                              ? afkHint
                              : voice.deafened
                              ? 'Undeafen to use the soundboard'
                              : null,
                          active: false,
                          onSecondaryTap: (_) {
                            final anchor = globalRectOf(button);
                            showOcMenu(
                              context: button,
                              position: anchor.bottomCenter,
                              anchor: anchor,
                              width: 240,
                              entries: soundboardMenuEntries(),
                            );
                          },
                          onTap: afk || voice.deafened
                              ? null
                              : () => showSoundboardPicker(
                                  context,
                                  anchor: globalRectOf(button),
                                  side: PopoverSide.right,
                                ),
                        ),
                      ),
                  ].indexed) ...[
                    if (index > 0) const SizedBox(width: 8),
                    Expanded(child: toggle),
                  ],
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// An equal-width icon toggle, inverted while on (§5.5).
class _Toggle extends StatelessWidget {
  const _Toggle({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
    this.onSecondaryTap,
    this.hint,
  });

  final IconData icon;
  final String label;
  final bool active;

  /// Null while the toggle can't be used; [hint] says why.
  final VoidCallback? onTap;
  final String? hint;
  final ValueChanged<Offset>? onSecondaryTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    // Icons only: the name shows on hover.
    return Tooltip(
      message: hint ?? label,
      excludeFromSemantics: true,
      child: Hoverable(
        onTap: onTap,
        onSecondaryTap: onSecondaryTap,
        semanticLabel: label,
        selected: active,
        focusRadius: BorderRadius.circular(10),
        builder: (context, state) {
          final foreground = active
              ? colors.onAccent
              : onTap == null
              ? colors.textMuted
              : (state.active ? colors.text : colors.textSecondary);
          return AnimatedContainer(
            duration: OcMotion.of(context).hover,
            height: 36,
            decoration: BoxDecoration(
              color: active
                  ? colors.accent
                  : state.active
                  ? colors.selected
                  : colors.hover,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Center(
              child: StateIcon(
                icon,
                size: 20,
                color: foreground,
                hovered: onTap != null && state.hovered,
              ),
            ),
          );
        },
      ),
    );
  }
}

/// The signal bars' icon with a no-wait tooltip showing the ping (§10).
class _SignalBarsIcon extends ConsumerWidget {
  const _SignalBarsIcon({required this.quality});

  final (IconData, String)? quality;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.oc;
    final ping = ref.watch(voiceStatsProvider.select((stats) => stats?.pingMs));
    final icon = Icon(
      quality?.$1 ?? OcIcons.graphicEq,
      size: 16,
      color: colors.text,
    );
    if (quality == null || ping == null) {
      return icon;
    }
    return Tooltip(
      message: '$ping ms',
      waitDuration: Duration.zero,
      excludeFromSemantics: true,
      child: icon,
    );
  }
}

/// The status line: signal bars with ping tooltip, status label, and a tap
/// opening the connection graph (§10).
class _ConnectionStatusRow extends ConsumerWidget {
  const _ConnectionStatusRow({
    required this.status,
    this.detail,
    required this.quality,
    this.heard = true,
  });

  final String status;
  final String? detail;
  final (IconData, String)? quality;

  /// Whether the user hears the call; the title is muted when not.
  final bool heard;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ping = ref.watch(voiceStatsProvider.select((stats) => stats?.pingMs));
    final label = [
      status,
      if (quality != null) 'Connection ${quality!.$2}',
      if (ping != null && quality != null) '$ping ms',
      ?detail,
      'Show the connection graph',
    ].join('. ');

    return Builder(
      builder: (line) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => showPopover<void>(
          context: context,
          anchor: globalRectOf(line),
          side: PopoverSide.right,
          builder: (_) => const ConnectionGraph(),
        ),
        child: Semantics(
          label: label,
          button: true,
          child: Row(
            children: [
              _SignalBarsIcon(quality: quality),
              const SizedBox(width: 6),
              Flexible(
                child: _StatusText(status, detail: detail, heard: heard),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The connection's phase, with more about it on hover when there is more.
class _StatusText extends StatelessWidget {
  const _StatusText(this.status, {this.detail, this.heard = true});

  final String status;
  final String? detail;
  final bool heard;

  @override
  Widget build(BuildContext context) {
    final text = Text(
      status,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: OcText.header.copyWith(
        fontSize: 13,
        fontWeight: FontWeight.w600,
        height: 1.35,
        color: heard ? context.oc.text : context.oc.textMuted,
      ),
    );
    return switch (detail) {
      final detail? => Tooltip(
        message: detail,
        excludeFromSemantics: true,
        child: text,
      ),
      null => text,
    };
  }
}
