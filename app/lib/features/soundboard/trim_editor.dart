import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/model/media_files.dart';
import 'package:opencord/core/model/sound.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/features/chat/emoji_picker.dart';
import 'package:opencord/features/soundboard/sound_span.dart';
import 'package:opencord/features/soundboard/sound_timeline.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/inline_error.dart';
import 'package:opencord/ui/widgets/oc_button.dart';
import 'package:opencord/ui/widgets/oc_dialog.dart';
import 'package:opencord/ui/widgets/oc_icon_button.dart';
import 'package:opencord/ui/widgets/oc_text_field.dart';
import 'package:opencord/ui/widgets/popover.dart';
import 'package:opencord/ui/widgets/settings.dart';
import 'package:opencord/ui/widgets/toast.dart';

/// The files a sound can be made from (Phase 2 plan §11.2).
final soundFileTypes = XTypeGroup(
  label: 'Audio and video',
  extensions: soundMediaExtensions.toList(),
);

/// Asks for a file, then opens it in the trim editor (§11.3); the new
/// sound once uploaded to [serverKey], or null.
Future<Sound?> uploadSoundFromFile(
  BuildContext context,
  WidgetRef ref, {
  required String serverKey,
}) async {
  final file = await openFile(acceptedTypeGroups: [soundFileTypes]);
  if (file == null || !context.mounted) return null;
  final repository = ref.read(repositoryProvider);
  final SoundDraft draft;
  try {
    draft = await repository.openSoundDraft(file.path);
  } on RepoException catch (error) {
    if (context.mounted) {
      showOcToast(context, "That file can't be used. ${error.message}");
    }
    return null;
  }
  if (!context.mounted) {
    repository.closeSoundDraft(draft.id);
    return null;
  }
  final sound = await showOcDialog<Sound>(
    context: context,
    builder: (_) => TrimEditor(
      serverKey: serverKey,
      draft: draft,
      suggestedName: _nameFrom(file.name),
    ),
  );
  // Uploading closes it; a dialog closed without uploading leaves it.
  if (sound == null) repository.closeSoundDraft(draft.id);
  return sound;
}

/// A file's name without its extension, cut to the longest sound name.
String _nameFrom(String fileName) {
  final dot = fileName.lastIndexOf('.');
  final name = (dot > 0 ? fileName.substring(0, dot) : fileName)
      .replaceAll(RegExp('[_-]+'), ' ')
      .trim();
  return name.length > 32 ? name.substring(0, 32).trimRight() : name;
}

/// The trim editor (§11.3): the file on a time line with a part of up to
/// five seconds chosen, play and stop, volume, name and emoji, and loudness
/// normalization (on by default).
class TrimEditor extends ConsumerStatefulWidget {
  const TrimEditor({
    super.key,
    required this.serverKey,
    required this.draft,
    this.suggestedName = '',
  });

  final String serverKey;
  final SoundDraft draft;
  final String suggestedName;

  @override
  ConsumerState<TrimEditor> createState() => _TrimEditorState();
}

class _TrimEditorState extends ConsumerState<TrimEditor>
    with SingleTickerProviderStateMixin {
  late final _name = TextEditingController(text: widget.suggestedName);
  late final _limits = SoundLimits(
    widget.draft.duration.inMilliseconds,
    longest: maxSoundDuration.inMilliseconds,
  );
  late var _span = SoundSpan(0, _limits.max);

  /// Through the part while it plays.
  late final _playback = AnimationController(vsync: this)
    ..addStatusListener((status) {
      if (status.isCompleted) setState(() => _playing = false);
    });
  late final _repository = ref.read(repositoryProvider);
  var _playing = false;

  /// Each play and stop, so that a play still starting knows it was stopped.
  var _plays = 0;
  var _volume = 100;
  var _normalize = true;
  String? _emoji;
  var _uploading = false;
  String? _error;

  SoundWindow get _window => SoundWindow(
    draftId: widget.draft.id,
    start: Duration(milliseconds: _span.start),
    length: Duration(milliseconds: _span.length),
    normalize: _normalize,
    volume: _volume,
  );

  @override
  void initState() {
    super.initState();
    // Read now: dispose can't.
    _repository;
  }

  @override
  void dispose() {
    if (_playing) _repository.stopSoundPreview();
    _playback.dispose();
    _name.dispose();
    super.dispose();
  }

  /// What is heard is what is chosen: a change stops it.
  void _choose(SoundSpan span) {
    if (span == _span) return;
    _stop();
    setState(() => _span = span);
  }

  void _stop() {
    if (!_playing) return;
    _plays++;
    _playback.stop();
    _repository.stopSoundPreview();
    setState(() => _playing = false);
  }

  Future<void> _toggle() async {
    if (_playing) return _stop();
    final play = ++_plays;
    final window = _window;
    setState(() {
      _playing = true;
      _error = null;
    });
    try {
      await _repository.previewSoundDraft(window);
    } on RepoException catch (error) {
      if (mounted && play == _plays) {
        setState(() {
          _playing = false;
          _error = error.message;
        });
      }
      return;
    }
    // Stopped while it was starting: it must not be left playing.
    if (!mounted || play != _plays) {
      if (!mounted || !_playing) _repository.stopSoundPreview();
      return;
    }
    _playback.duration = window.length;
    unawaited(_playback.forward(from: 0));
  }

  Future<void> _upload() async {
    final name = _name.text.trim();
    if (name.length < 2) {
      setState(() => _error = 'Give the sound a name of 2 to 32 characters.');
      return;
    }
    _stop();
    setState(() {
      _uploading = true;
      _error = null;
    });
    try {
      final sound = await ref
          .read(repositoryProvider)
          .uploadSound(widget.serverKey, _window, name: name, emoji: _emoji);
      if (mounted) Navigator.pop(context, sound);
    } on RepoException catch (error) {
      if (!mounted) return;
      setState(() {
        _uploading = false;
        _error = switch (error.kind) {
          RepoErrorKind.soundTooLong => 'Sounds can be at most 5 seconds long.',
          RepoErrorKind.soundInvalid => "The server couldn't use this sound.",
          RepoErrorKind.soundboardFull => error.message,
          RepoErrorKind.forbidden =>
            'You need Manage soundboard to upload sounds.',
          _ => error.message,
        };
      });
    }
  }

  Future<void> _pickEmoji(BuildContext anchor) async {
    final emoji = await showEmojiPicker(
      anchor,
      anchor: globalRectOf(anchor),
      side: PopoverSide.below,
      alignEnd: false,
    );
    if (emoji != null && mounted) setState(() => _emoji = emoji);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    return OcDialog(
      title: 'Upload sound',
      width: 480,
      actions: [
        OcButton(label: 'Cancel', onPressed: () => Navigator.pop(context)),
        OcButton.primary(
          label: 'Upload',
          busy: _uploading,
          onPressed: _uploading ? null : _upload,
        ),
      ],
      child: ConstrainedBox(
        // Scrolls in a short window, rather than overflowing.
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height - 220,
        ),
        child: SingleChildScrollView(child: _body(colors)),
      ),
    );
  }

  Widget _body(OcColors colors) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(
        'Choose up to 5 seconds.',
        style: OcText.small.copyWith(color: colors.textSecondary),
      ),
      const SizedBox(height: OcSpace.s12),
      SoundTimeline(
        waveform: widget.draft.waveform,
        limits: _limits,
        span: _span,
        onChanged: _choose,
        onPlay: _toggle,
        playback: _playback,
      ),
      const SizedBox(height: OcSpace.s8),
      Row(
        children: [
          OcButton(
            label: _playing ? 'Stop' : 'Play',
            icon: _playing ? OcIcons.stop : OcIcons.playArrow,
            dense: true,
            onPressed: _toggle,
          ),
          const SizedBox(width: OcSpace.s12),
          Expanded(
            child: Text(
              '${_clock(_span.start)} – ${_clock(_span.end)}  ·  '
              '${(_span.length / 1000).toStringAsFixed(1)} s',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: OcText.small.copyWith(color: colors.textSecondary),
            ),
          ),
        ],
      ),
      const SizedBox(height: OcSpace.s12),
      Row(
        children: [
          Builder(
            // A tile the field's height, so that it lines up with the rest.
            builder: (anchor) => OcIconButton(
              icon: OcIcons.mood,
              tooltip: _emoji == null ? 'Choose an emoji' : 'Change emoji',
              size: OcIconButtonSize.field,
              borderRadius: BorderRadius.circular(OcRadius.input),
              fill: (lit) => lit ? colors.selected : colors.hover,
              onPressed: () => _pickEmoji(anchor),
            ),
          ),
          if (_emoji case final emoji?) ...[
            Text(
              emoji,
              style: const TextStyle(
                fontFamily: OcText.emojiFamily,
                fontSize: 20,
              ),
            ),
            OcIconButton(
              icon: OcIcons.close,
              tooltip: 'Remove emoji',
              size: OcIconButtonSize.compact,
              onPressed: () => setState(() => _emoji = null),
            ),
          ],
          const SizedBox(width: OcSpace.s8),
          Expanded(
            child: OcTextField(
              controller: _name,
              hint: 'Sound name',
              maxLength: 32,
              semanticLabel: 'Sound name',
              onSubmitted: (_) => _upload(),
            ),
          ),
        ],
      ),
      const SizedBox(height: OcSpace.s8),
      SettingsSliderRow(
        title: 'Volume',
        value: _volume,
        min: 0,
        max: 100,
        shown: '$_volume %',
        onChanged: (value) {
          _stop();
          setState(() => _volume = value);
        },
      ),
      SettingsSwitchRow(
        title: 'Normalize loudness',
        subtitle: 'Makes it about as loud as other sounds.',
        value: _normalize,
        onChanged: (value) {
          _stop();
          setState(() => _normalize = value);
        },
      ),
      if (_error case final error?) ...[
        const SizedBox(height: OcSpace.s8),
        InlineError(error),
      ],
    ],
  );
}

/// m:ss.s
String _clock(int ms) {
  final seconds = ms / 1000;
  final minutes = seconds ~/ 60;
  final rest = (seconds - minutes * 60).toStringAsFixed(1).padLeft(4, '0');
  return '$minutes:$rest';
}
