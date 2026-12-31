import 'dart:async';
import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/bidi.dart';
import 'package:opencord/core/fences.dart';
import 'package:opencord/core/model/attachment.dart';
import 'package:opencord/core/model/commands.dart';
import 'package:opencord/core/format.dart';
import 'package:opencord/core/model/message.dart';
import 'package:opencord/core/model/permissions.dart';
import 'package:opencord/core/providers/mention_rules.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/settings/local_prefs.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/features/chat/attachments/staged_tiles.dart';
import 'package:opencord/features/chat/attachments/summary.dart';
import 'package:opencord/features/chat/chat_controller.dart';
import 'package:opencord/features/chat/composer_bar.dart';
import 'package:opencord/features/chat/composer_state.dart';
import 'package:opencord/features/chat/command_input.dart';
import 'package:opencord/features/chat/emoji_picker.dart';
import 'package:opencord/features/chat/mentions.dart';
import 'package:opencord/features/chat/popup/composer_popup.dart';
import 'package:opencord/features/chat/popup/popup_rows.dart';
import 'package:opencord/features/chat/suggestions.dart';
import 'package:opencord/features/chat/voice/mic_button.dart';
import 'package:opencord/features/chat/voice/recording_bar.dart';
import 'package:opencord/features/chat/voice/voice_recorder_state.dart';
import 'package:opencord/ui/emoji/emoji_text.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/measured_height.dart';
import 'package:opencord/ui/widgets/oc_icon_button.dart';
import 'package:opencord/ui/widgets/popover.dart';
import 'package:opencord/ui/widgets/toast.dart';
import 'package:opencord/ui/widgets/text_menu.dart';

/// How often "typing" is sent while typing (§6).
const typingInterval = Duration(seconds: 8);

/// The message box at the bottom of a text channel (§4.6).
/// The composer's height at rest: empty, one line, nothing above it. The
/// user panel and the call's control bar take it, so their top lines meet
/// the composer's at any text size; null until a composer has shown.
class RestingComposerHeight extends Notifier<double?> {
  @override
  double? build() => null;

  void set(double height) => state = height;
}

final restingComposerHeightProvider =
    NotifierProvider<RestingComposerHeight, double?>(RestingComposerHeight.new);

class Composer extends ConsumerStatefulWidget {
  const Composer({super.key, required this.channel, required this.controller});

  final ChannelRef channel;
  final ChatController controller;

  @override
  ConsumerState<Composer> createState() => _ComposerState();
}

class _ComposerState extends ConsumerState<Composer> {
  late final TextEditingController _text;
  final _focus = FocusNode(debugLabel: 'composer');
  final _field = LayerLink();
  final _frameKey = GlobalKey();
  final _fieldKey = GlobalKey();
  final _popupKey = GlobalKey<ComposerPopupState>();
  final _popup = OverlayPortalController();
  DateTime? _typingSent;
  ActiveToken? _token;
  List<Suggestion> _suggestions = const [];

  /// The commands of [_suggestions] by source; empty for anything else.
  List<PopupGroup> _groups = const [];

  /// Typing `/` and something no command matches.
  bool _noCommandMatches = false;
  int _selected = 0;

  /// The token whose suggestions were closed with Escape; they stay closed
  /// until something else is typed.
  int? _dismissedAt;

  /// A chat command being written (Phase 3 §19.6), in place of the text.
  CommandSpec? _command;

  ChannelRef get _channel => widget.channel;

  ComposerNotifier get _composer =>
      ref.read(composerProvider(_channel).notifier);

  ChannelMessagesNotifier get _messages =>
      ref.read(channelMessagesProvider(_channel).notifier);

  ServerData? get _data => ref.read(serverProvider(_channel.server)).data;

  Map<int, String> _memberNames(ServerData data) => {
    for (final member in data.members.values) member.id: member.displayName,
  };

  Map<int, String> _channelNames(ServerData data) => {
    for (final channel in data.channels.values) channel.id: channel.name,
  };

  @override
  void initState() {
    super.initState();
    _text = EmojiTextController(
      text: ref.read(composerProvider(_channel)).draft,
    );
    _text.addListener(_onChanged);
    ref.listenManual(composerProvider(_channel), _onComposerState);
    widget.controller.attachComposer(_requestFocus);
    HardwareKeyboard.instance.addHandler(_typeToFocus);
  }

  @override
  void didUpdateWidget(Composer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller.detachComposer(_requestFocus);
      widget.controller.attachComposer(_requestFocus);
    }
  }

  Size? _window;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // The popup's width and height are measured from the field as it was:
    // measure again once the field has its new place.
    final window = MediaQuery.sizeOf(context);
    if (_window != null && _window != window) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    }
    _window = window;
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_typeToFocus);
    widget.controller.detachComposer(_requestFocus);
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _requestFocus() {
    _focus.requestFocus();
    _text.selection = TextSelection.collapsed(offset: _text.text.length);
  }

  /// Replies and edits started elsewhere (the message menu) arrive here;
  /// the text follows the state when something other than typing changed
  /// it.
  void _onComposerState(ComposerState? previous, ComposerState next) {
    final startedEditing =
        next.editing != null && previous?.editing != next.editing;
    final data = _data;
    final text = startedEditing && data != null
        ? decodeMentions(
            next.draft,
            members: _memberNames(data),
            channels: _channelNames(data),
            roles: mentionableRoles(data, widget.channel.channel),
          )
        : next.draft;
    if (text != _text.text) {
      _text.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
    }
    if (previous?.replyTo != next.replyTo ||
        previous?.editing != next.editing) {
      setState(() {});
    }
  }

  void _onChanged() {
    _composer.setDraft(_text.text);
    _sendTyping();
    _updateSuggestions();
    setState(() {});
  }

  void _sendTyping() {
    if (_text.text.trim().isEmpty) return;
    if (ref.read(composerProvider(_channel)).editing != null) return;
    final now = clock.now();
    final last = _typingSent;
    if (last != null && now.difference(last) < typingInterval) return;
    _typingSent = now;
    unawaited(
      ref
          .read(repositoryProvider)
          .startTyping(_channel.server, _channel.channel)
          .catchError((Object _) {}),
    );
  }

  // Autocomplete -------------------------------------------------------------

  /// "/" and a word at the start: the commands it could be.
  List<Suggestion>? _commandSuggestions(ServerData data) {
    final text = _text.text;
    final match = RegExp(r'^/(\S*)$').firstMatch(text);
    if (match == null ||
        _text.selection.baseOffset != text.length ||
        ref.read(composerProvider(_channel)).editing != null) {
      return null;
    }
    final voice = ref.read(voiceSessionProvider);
    return [
      for (final spec in matchingCommands(data.commands, match[1]!))
        CommandSuggestion(
          spec,
          unavailable: commandUnavailable(
            spec,
            data: data,
            channelId: _channel.channel,
            voice: voice,
            serverKey: _channel.server,
          ),
        ),
    ];
  }

  void _updateSuggestions() {
    final previousQuery = _token?.query;
    final previouslySelected = _suggestions.elementAtOrNull(_selected);
    final selection = _text.selection;
    final data = _data;
    final channel = data?.channels[_channel.channel];
    final commands = data == null ? null : _commandSuggestions(data);
    final token = commands != null
        ? (trigger: '/', query: _text.text.substring(1), start: 0)
        : selection.isCollapsed && data != null && channel != null
        ? activeToken(_text.text, selection.baseOffset)
        : null;
    if (token?.start != _dismissedAt) _dismissedAt = null;
    final listed = token == null || _dismissedAt != null
        ? const <Suggestion>[]
        : commands ??
              suggest(
                data!,
                channel!,
                token,
                skinTone: ref.read(skinToneProvider),
              );
    _groups = commands == null || listed.isEmpty
        ? const []
        : groupCommands(listed.cast<CommandSuggestion>(), data!);
    final suggestions = _groups.isEmpty ? listed : flatRows(_groups);
    _noCommandMatches =
        commands != null && _dismissedAt == null && listed.isEmpty;
    _token = token;
    if (!_sameSuggestions(suggestions)) {
      _selected = token?.query == previousQuery
          ? _sameRowIn(suggestions, previouslySelected)
          : 0;
    }
    _suggestions = suggestions;
    if (suggestions.isEmpty && !_noCommandMatches) {
      if (_popup.isShowing) _popup.hide();
    } else if (!_popup.isShowing) {
      _popup.show();
    }
  }

  String _rowKey(Suggestion suggestion) => switch (suggestion) {
    CommandSuggestion(:final spec) => '${spec.source}/${spec.name}',
    _ => suggestion.insert,
  };

  bool _sameSuggestions(List<Suggestion> other) {
    if (other.length != _suggestions.length) return false;
    for (var i = 0; i < other.length; i++) {
      if (_rowKey(other[i]) != _rowKey(_suggestions[i])) return false;
    }
    return true;
  }

  /// Where the selected row went when the list changed under it, or the
  /// nearest real row if it's gone.
  int _sameRowIn(List<Suggestion> next, Suggestion? selected) {
    if (next.isEmpty) return 0;
    if (selected != null) {
      final key = _rowKey(selected);
      final at = next.indexWhere((row) => _rowKey(row) == key);
      if (at >= 0) return at;
    }
    return math.min(_selected, next.length - 1);
  }

  void _pick(Suggestion suggestion) {
    if (suggestion case CommandSuggestion(:final spec, :final unavailable)) {
      if (unavailable != null) {
        showOcToast(context, unavailable);
        return;
      }
      _text.clear();
      if (_popup.isShowing) _popup.hide();
      setState(() => _command = spec);
      return;
    }
    final token = _token;
    if (token == null) return;
    final caret = _text.selection.baseOffset;
    final text = _text.text.replaceRange(token.start, caret, suggestion.insert);
    final offset = token.start + suggestion.insert.length;
    _text.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: offset),
    );
    _focus.requestFocus();
  }

  void _insert(String insert) {
    final selection = _text.selection.isValid
        ? _text.selection
        : TextSelection.collapsed(offset: _text.text.length);
    final text = _text.text.replaceRange(
      selection.start,
      selection.end,
      insert,
    );
    _text.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(
        offset: selection.start + insert.length,
      ),
    );
  }

  // Keys ----------------------------------------------------------------------

  bool get _composing =>
      _text.value.composing.isValid && !_text.value.composing.isCollapsed;

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    // Keys belong to the input method while it composes (§4.6).
    if (_composing) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final keyboard = HardwareKeyboard.instance;
    final shift = keyboard.isShiftPressed;
    final suggesting = _popup.isShowing && _suggestions.isNotEmpty;

    if (_popup.isShowing &&
        _noCommandMatches &&
        key == LogicalKeyboardKey.escape) {
      _dismissedAt = _token?.start;
      _updateSuggestions();
      setState(() {});
      return KeyEventResult.handled;
    }

    if (suggesting) {
      if (key == LogicalKeyboardKey.arrowDown ||
          key == LogicalKeyboardKey.arrowUp) {
        final step = key == LogicalKeyboardKey.arrowDown ? 1 : -1;
        if (_groups.length > 1 &&
            (keyboard.isControlPressed || keyboard.isMetaPressed)) {
          setState(() => _selected = stepGroup(_groups, _selected, step));
          _popupKey.currentState?.scrollToGroupOf(_selected);
          return KeyEventResult.handled;
        }
        setState(
          () => _selected = stepRow(_selected, step, _suggestions.length),
        );
        _popupKey.currentState?.scrollToRow(_selected);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.enter ||
          key == LogicalKeyboardKey.numpadEnter ||
          key == LogicalKeyboardKey.tab) {
        _pick(_suggestions[_selected]);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.escape) {
        _dismissedAt = _token?.start;
        _updateSuggestions();
        setState(() {});
        return KeyEventResult.handled;
      }
    }

    if ((key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter) &&
        !shift) {
      final sel = _text.selection;
      final textBefore = sel.isValid && sel.start >= 0
          ? _text.text.substring(0, sel.start)
          : _text.text;
      if (endsInsideFence(textBefore)) {
        final start = sel.isValid && sel.start >= 0
            ? sel.start
            : _text.text.length;
        final end = sel.isValid && sel.end >= 0 ? sel.end : start;
        final newText = _text.text.replaceRange(start, end, '\n');
        _text.value = TextEditingValue(
          text: newText,
          selection: TextSelection.collapsed(offset: start + 1),
        );
        return KeyEventResult.handled;
      }
      _submit();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      final state = ref.read(composerProvider(_channel));
      if (state.replyTo == null && state.editing == null) {
        return KeyEventResult.ignored;
      }
      _composer.cancel();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp && _text.text.isEmpty) {
      return _editLast() ? KeyEventResult.handled : KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.pageUp ||
        key == LogicalKeyboardKey.pageDown) {
      widget.controller.scrollPage(key == LogicalKeyboardKey.pageUp ? -1 : 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyV &&
        (keyboard.isControlPressed || keyboard.isMetaPressed)) {
      unawaited(_checkPaste());
    }
    return KeyEventResult.ignored;
  }

  Future<void> _checkPaste() async {
    final hasText = await Clipboard.hasStrings();
    if (hasText || !mounted || !_canAttach) return;
    final Uint8List? bytes;
    try {
      bytes = await ref.read(repositoryProvider).clipboardImage();
    } on RepoException catch (error) {
      if (mounted) showOcToast(context, error.message);
      return;
    }
    if (bytes == null || !mounted) return;
    final now = ref.read(clockProvider)().toLocal();
    String two(int value) => value.toString().padLeft(2, '0');
    final stamp =
        '${now.year}${two(now.month)}${two(now.day)}'
        '-${two(now.hour)}${two(now.minute)}${two(now.second)}';
    _composer.stageBytes('pasted-image-$stamp.png', bytes);
  }

  /// Whether this member may attach files in this channel.
  bool get _canAttach =>
      ref
          .read(serverProvider(_channel.server))
          .data
          ?.permissionsIn(_channel.channel)
          .has(Permissions.attachFiles) ??
      false;

  /// ↑ in an empty composer edits your last message (§4.6, §7).
  bool _editLast() {
    final self = _data?.self.id;
    final mine = ref
        .read(channelMessagesProvider(_channel))
        .messages
        .lastWhere(
          (message) =>
              message.authorId == self &&
              message.sendState == SendState.sent &&
              !message.isSystem,
          orElse: () => _none,
        );
    if (identical(mine, _none)) return false;
    _composer.edit(mine);
    return true;
  }

  static final _none = Message(
    id: 0,
    channelId: 0,
    authorId: 0,
    content: '',
    createdAt: DateTime(0),
  );

  // Sending -----------------------------------------------------------------

  bool get _coolingDown => ref.read(sendCooldownProvider(_channel)) != null;

  Future<void> _submit() async {
    final data = _data;
    if (data == null) return;
    final text = _text.text.trim();
    final state = ref.read(composerProvider(_channel));
    final encoded = encodeMentions(
      text,
      members: _memberNames(data),
      channels: _channelNames(data),
      roles: mentionableRoles(data, widget.channel.channel),
    );
    final editing = state.editing;
    if (editing != null) {
      if (text.isEmpty) return;
      _composer.sent();
      if (encoded == editing.content) return;
      try {
        await _messages.edit(editing.id, encoded);
      } on RepoException catch (error) {
        if (!mounted) return;
        // Nothing written is lost: back to editing, with the new text.
        _composer
          ..edit(editing)
          ..setDraft(text);
        showOcToast(context, error.message);
      }
      return;
    }
    if ((text.isEmpty && state.staged.isEmpty) ||
        _coolingDown ||
        state.hasProblem) {
      return;
    }
    if (_typedCommandName(data, text, state) case final name?) {
      _composer.sent();
      unawaited(_runTyped(name));
      return;
    }
    final staged = List<StagedFile>.of(state.staged);
    _composer.sent();
    _composer.clearStaged();
    if (staged.isNotEmpty) {
      unawaited(
        _messages.sendWithFiles(encoded, staged, replyToId: state.replyTo?.id),
      );
    } else {
      unawaited(_messages.send(encoded, replyToId: state.replyTo?.id));
    }
    unawaited(widget.controller.scrollToEnd());
  }

  /// `/name` sent without picking from the list: the name, if the server
  /// has a command called that. The server decides which one runs (§26.5).
  String? _typedCommandName(ServerData data, String text, ComposerState state) {
    if (state.staged.isNotEmpty) return null;
    final name = RegExp(r'^/(\S+)$').firstMatch(text)?[1]?.toLowerCase();
    if (name == null) return null;
    return data.commands.commands.any((spec) => spec.matches(name))
        ? name
        : null;
  }

  Future<void> _runTyped(String name) async {
    try {
      await ref
          .read(repositoryProvider)
          .executeCommand(
            _channel.server,
            _channel.channel,
            name,
            const {},
            nonce: '${DateTime.now().microsecondsSinceEpoch}',
          );
    } on RepoException catch (error) {
      if (!mounted) return;
      ref
          .read(
            ephemeralNotesProvider((
              server: _channel.server,
              channel: _channel.channel,
            )).notifier,
          )
          .add(
            EphemeralNote(
              channelId: _channel.channel,
              nonce: '',
              content: error.message,
              at: DateTime.now(),
              error: true,
            ),
          );
    }
  }

  // Type to focus -------------------------------------------------------------

  /// Typing a character anywhere in the window focuses the composer and
  /// types it there (§16). Not while another text field, a menu or a
  /// dialog has the keyboard, and not for spaces, which press buttons.
  bool _typeToFocus(KeyEvent event) {
    if (event is! KeyDownEvent ||
        _focus.hasFocus ||
        !mounted ||
        _command != null) {
      return false;
    }
    final character = event.character;
    if (character == null ||
        character.isEmpty ||
        character.trim().isEmpty ||
        character.runes.any((rune) => rune < 0x20 || rune == 0x7F)) {
      return false;
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed) {
      return false;
    }
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return false;
    final focused = FocusManager.instance.primaryFocus?.context;
    // A key typed in another of the app's windows, the media viewer's,
    // is that window's: taking it would leave the viewer without Esc.
    if (focused != null && View.maybeOf(focused) != View.maybeOf(context)) {
      return false;
    }
    if (focused != null &&
        (focused.widget is EditableText ||
            focused.findAncestorWidgetOfExactType<EditableText>() != null)) {
      return false;
    }
    if (!_canSend()) return false;
    _requestFocus();
    _insert(character);
    return true;
  }

  bool _canSend() =>
      _data?.permissionsIn(_channel.channel).has(Permissions.sendMessages) ??
      false;

  // Building ------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final data = ref.watch(
      serverProvider(_channel.server).select((state) => state.data),
    );
    final channel = data?.channels[_channel.channel];
    final canSend =
        data?.permissionsIn(_channel.channel).has(Permissions.sendMessages) ??
        false;
    final canVoice =
        data
            ?.permissionsIn(_channel.channel)
            .has(Permissions.sendVoiceMessages) ??
        false;
    final voiceState = ref.watch(voiceRecorderProvider(_channel));
    ref.listen(
      voiceRecorderProvider(_channel).select((state) => state.problem),
      (_, problem) {
        if (problem != null) showOcToast(context, problem.message);
      },
    );
    final isRecording = voiceState.phase != RecordingPhase.idle;
    final state = ref.watch(composerProvider(_channel));
    final cooldown = ref.watch(sendCooldownProvider(_channel));
    ref.listen(
      serverProvider(_channel.server).select((state) => state.data?.commands),
      (_, _) => setState(_updateSuggestions),
    );
    final decoration = BoxDecoration(
      color: colors.sidebar,
      border: Border(top: BorderSide(color: colors.border)),
    );
    if (data == null || channel == null) return const SizedBox.shrink();
    if (!canSend) {
      return Container(
        decoration: decoration,
        padding: const EdgeInsets.all(OcSpace.s16),
        alignment: Alignment.center,
        child: Text(
          'You do not have permission to send messages in this channel.',
          textAlign: TextAlign.center,
          style: OcText.body.copyWith(color: colors.textMuted),
        ),
      );
    }
    final hasText = _text.text.trim().isNotEmpty;
    final editing = state.editing;
    final replyTo = state.replyTo;
    final about = editing ?? replyTo;
    final canAttach = data
        .permissionsIn(_channel.channel)
        .has(Permissions.attachFiles);
    // Suggestions open above all of this, reply bar included.
    final composer = CompositedTransformTarget(
      link: _field,
      child: ComposerFrame(
        key: _frameKey,
        above: [
          if (about != null)
            ComposerContextBar(
              editing: editing != null,
              title: editing != null
                  ? 'Edit message'
                  : 'Reply to ${data.authorOf(about.authorId).name}',
              preview: previewText(
                messageSummary(about),
                user: (id) => data.authorOf(id).name,
                channel: (id) => data.channels[id]?.name,
                role: (id) => data.roles[id]?.name,
              ),
              onTap: () => widget.controller.jumpToMessage(about.id),
              onClose: _composer.cancel,
            ),
          if (state.staged.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: OcSpace.s4),
              child: StagedTiles(
                files: state.staged,
                limit: data.myUploadLimit,
                blocked: data.uploadSettings.blockedExtensions,
                maxFiles: data.uploadSettings.maxAttachments,
                onRemove: _composer.removeStaged,
              ),
            ),
        ],
        leading: [
          OcIconButton(
            icon: OcIcons.attachFile,
            tooltip: canAttach
                ? 'Attach files · up to ${formatFileSize(data.myUploadLimit)} each'
                : "You can't attach files here",
            onPressed: canAttach
                ? () async {
                    final files = await openFiles();
                    if (files.isNotEmpty) {
                      await _composer.stagePaths(
                        files.map((f) => f.path).toList(),
                      );
                    }
                  }
                : null,
          ),
        ],
        field: _input(context, channel.name),
        trailing: [
          if (cooldown != null)
            Padding(
              padding: const EdgeInsets.only(right: OcSpace.s6, bottom: 4),
              child: _Countdown(until: cooldown),
            ),
          Builder(
            builder: (context) => OcIconButton(
              icon: OcIcons.mood,
              tooltip: 'Emoji',
              onPressed: () async {
                var picked = false;
                await showEmojiPicker(
                  context,
                  anchor: globalRectOf(context),
                  onPicked: (emoji) {
                    if (!mounted) return;
                    picked = true;
                    _insert(emoji);
                  },
                );
                if (picked && mounted) _focus.requestFocus();
              },
            ),
          ),
          if (hasText || editing != null || state.staged.isNotEmpty)
            OcIconButton(
              icon: editing != null ? OcIcons.check : OcIcons.send,
              tooltip: editing != null ? 'Save' : 'Send',
              active: true,
              activeStyle: OcActiveStyle.inverted,
              onPressed:
                  (cooldown != null && editing == null) || state.hasProblem
                  ? null
                  : _submit,
            )
          else if (canVoice)
            MicButton(channel: _channel),
        ],
        cover: isRecording ? RecordingBar(channel: _channel) : null,
      ),
    );
    // Always wrapped, or the field would be rebuilt as typing starts.
    return MeasuredHeight(onChanged: _measured, child: composer);
  }

  /// Keeps the height only at rest: empty, and nothing above the field.
  void _measured(double height) {
    if (!mounted || _text.text.isNotEmpty) return;
    final state = ref.read(composerProvider(_channel));
    if (state.editing != null ||
        state.replyTo != null ||
        state.staged.isNotEmpty) {
      return;
    }
    ref.read(restingComposerHeightProvider.notifier).set(height);
  }

  Widget _input(BuildContext context, String channelName) {
    // One portal either way: swapping it for the command's own leaves its
    // semantics behind.
    return OverlayPortal(
      controller: _popup,
      overlayChildBuilder: (context) => Positioned(
        left: 0,
        top: 0,
        child: CompositedTransformFollower(
          link: _field,
          showWhenUnlinked: false,
          targetAnchor: Alignment.topLeft,
          followerAnchor: Alignment.bottomLeft,
          offset: const Offset(0, -PopupMetrics.gap),
          child: ComposerPopup(
            key: _popupKey,
            serverKey: _channel.server,
            width: _frameWidth(),
            maxHeight: _roomAbove(),
            groups: _groups,
            rows: _groups.isEmpty ? _suggestions : const [],
            title: _popupTitle,
            selected: _selected,
            onHover: (index) => setState(() => _selected = index),
            onPick: _pick,
            emptyText: 'No commands match /${_token?.query ?? ''}',
          ),
        ),
      ),
      child: switch (_command) {
        final spec? => CommandInput(
          key: ValueKey(spec.name),
          serverKey: _channel.server,
          channelId: _channel.channel,
          spec: spec,
          popupLink: _field,
          popupWidth: _frameWidth,
          popupMaxHeight: _roomAbove,
          onClose: () {
            setState(() => _command = null);
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _focus.requestFocus();
            });
          },
        ),
        null => KeyedSubtree(
          key: _fieldKey,
          child: Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onKeyEvent: _onKey,
            child: TextField(
              controller: _text,
              focusNode: _focus,
              minLines: 1,
              maxLines: 8,
              keyboardType: TextInputType.multiline,
              textInputAction: TextInputAction.newline,
              style: OcText.body.copyWith(color: context.oc.text),
              cursorColor: context.oc.text,
              textDirection: textDirectionOf(_text.text),
              decoration: composerFieldDecoration(
                context,
                'Message #$channelName',
              ),
              contextMenuBuilder: ocTextMenu,
            ),
          ),
        ),
      },
    );
  }

  String get _popupTitle => switch (_suggestions.firstOrNull) {
    MemberSuggestion() ||
    EveryoneSuggestion() ||
    RoleSuggestion() => 'Mentions',
    ChannelSuggestion() => 'Channels',
    EmojiSuggestion() => 'Emoji',
    CommandSuggestion() || ChoiceSuggestion() || null => '',
  };

  RenderBox? get _frame {
    final box = _frameKey.currentContext?.findRenderObject();
    return box is RenderBox && box.hasSize ? box : null;
  }

  /// The popup is as wide as the composer.
  double _frameWidth() => _frame?.size.width ?? 320;

  /// It never reaches past the top of the window.
  double _roomAbove() {
    final at = _frame?.localToGlobal(Offset.zero).dy;
    if (at == null) return PopupMetrics.cap;
    final top = at - layerOrigin(context).dy;
    return math.min(PopupMetrics.cap, top - 2 * PopupMetrics.gap);
  }
}

/// "4 s" until sending works again (§4.6).
class _Countdown extends StatefulWidget {
  const _Countdown({required this.until});

  final DateTime until;

  @override
  State<_Countdown> createState() => _CountdownState();
}

class _CountdownState extends State<_Countdown> {
  late final Timer _tick;

  @override
  void initState() {
    super.initState();
    // Started here: a lazy field first read in dispose never ran.
    _tick = Timer.periodic(
      const Duration(milliseconds: 250),
      (_) => setState(() {}),
    );
  }

  @override
  void dispose() {
    _tick.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final left = widget.until.difference(clock.now());
    final seconds = (left.inMilliseconds / 1000).ceil().clamp(0, 9999);
    return Tooltip(
      message: 'Sending too fast: you can send again in a moment',
      child: Text(
        '$seconds s',
        style: OcText.small.copyWith(color: context.oc.textMuted),
      ),
    );
  }
}
