import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/model/hosting.dart';
import 'package:opencord/core/providers/hosting_state.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/features/settings/server/hosting/hosting_rows.dart';
import 'package:opencord/features/settings/server/hosting/hosting_section.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/widgets/confirm_dialog.dart';
import 'package:opencord/ui/widgets/inline_error.dart';
import 'package:opencord/ui/widgets/oc_button.dart';
import 'package:opencord/ui/widgets/toast.dart';

const _localVoice = 'voice.local';

const _rows = [
  HostingRow(
    key: _localVoice,
    title: 'Local voice server',
    subtitle:
        'Runs voice on this server. Turn it off to use only your other '
        'voice nodes.',
  ),
  HostingRow(
    key: 'voice.enabled',
    title: 'Voice and video',
    subtitle: 'Turned off, nobody sees calls on this server',
  ),
  HostingRow(
    key: 'voice.max_participants_per_channel',
    title: 'People per voice channel',
  ),
  HostingRow(
    key: 'voice.udp_port',
    title: 'Voice port (UDP)',
    subtitle: 'Forward it on your router too',
  ),
  HostingRow(
    key: 'voice.public_address',
    title: 'Voice address',
    subtitle:
        'Where apps send voice. auto uses the address they reached this '
        'server with',
  ),
];

/// The first section of Voice & Video: whether this server runs voice
/// itself and how it is reached, with what is wrong with it. It reads the
/// server again every 5 seconds while it is open, for the other nodes and
/// for the state.
class LocalVoiceSection extends StatelessWidget {
  const LocalVoiceSection({super.key, required this.serverKey});

  final String serverKey;

  @override
  Widget build(BuildContext context) => HostingGate(
    serverKey: serverKey,
    gap: HostingGap.below,
    builder: (context, settings) => hostingHasRows(settings, _rows)
        ? _LocalVoiceBody(serverKey: serverKey, settings: settings)
        : null,
  );
}

class _LocalVoiceBody extends ConsumerStatefulWidget {
  const _LocalVoiceBody({required this.serverKey, required this.settings});

  final String serverKey;
  final HostingSettings settings;

  @override
  ConsumerState<_LocalVoiceBody> createState() => _LocalVoiceBodyState();
}

class _LocalVoiceBodyState extends ConsumerState<_LocalVoiceBody> {
  static const _readEvery = Duration(seconds: 5);

  Timer? _timer;

  @override
  void initState() {
    super.initState();
    // A read again keeps what is shown until the answer comes.
    _timer = Timer.periodic(
      _readEvery,
      (_) => ref.invalidate(hostingProvider(widget.serverKey)),
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _tryAgain() async {
    try {
      await ref.read(hostingProvider(widget.serverKey).notifier).change({
        _localVoice: 'true',
      });
    } on RepoException catch (error) {
      if (mounted) showOcToast(context, error.message);
    }
  }

  /// Turning the last voice node off leaves nobody able to call.
  Future<bool> _confirm(
    BuildContext context,
    HostingSetting setting,
    String value,
  ) async {
    if (setting.key != _localVoice || value != 'false') return true;
    if (widget.settings.localVoice.otherNodesOnline > 0) return true;
    return confirmAction(
      context,
      title: 'Turn off local voice?',
      message: 'Nobody can join a call until another voice node connects.',
      action: 'Turn off',
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = widget.settings;
    final voice = settings.localVoice;
    final voiceOn = settings['voice.enabled']?.value == 'true';
    final local = settings[_localVoice];
    return HostingSectionBody(
      serverKey: widget.serverKey,
      settings: settings,
      title: 'Voice on this server',
      rows: _rows,
      confirm: _confirm,
      notes: [
        if (voiceOn && !voice.running && voice.otherNodesOnline == 0)
          const _Note(
            InlineError(
              'No voice node is online. Nobody can join a call until one '
              'connects.',
            ),
          ),
        if (voice.problem.isNotEmpty)
          _Note(
            InlineError(voice.problem),
            action: local != null && local.lockedBy == null
                ? OcButton(
                    label: 'Try again',
                    dense: true,
                    onPressed: _tryAgain,
                  )
                : null,
          ),
        if (voice.musicProblem.isNotEmpty)
          _Note(InlineError(voice.musicProblem)),
      ],
    );
  }
}

/// A line above a section's rows, with its button when it has one.
class _Note extends StatelessWidget {
  const _Note(this.message, {this.action});

  final Widget message;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(OcSpace.s16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        message,
        if (action case final button?) ...[
          const SizedBox(height: OcSpace.s12),
          button,
        ],
      ],
    ),
  );
}
