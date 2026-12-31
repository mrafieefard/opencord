import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/model/channel.dart';
import 'package:opencord/core/model/permissions.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/features/channels/channel_row.dart';
import 'package:opencord/features/dialogs/create_channel_dialog.dart';
import 'package:opencord/features/settings/server/channel_icon_picker.dart';
import 'package:opencord/features/settings/settings_dialog.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/channel_glyph.dart';
import 'package:opencord/ui/widgets/ellipsis_text.dart';
import 'package:opencord/ui/widgets/inline_error.dart';
import 'package:opencord/ui/widgets/oc_button.dart';
import 'package:opencord/ui/widgets/oc_menu.dart';
import 'package:opencord/ui/widgets/popover.dart';
import 'package:opencord/ui/widgets/oc_text_field.dart';
import 'package:opencord/ui/widgets/settings.dart';

/// A channel's or category's Overview, in its settings (§8.2).
class ChannelOverviewPage extends ConsumerWidget {
  const ChannelOverviewPage({
    super.key,
    required this.serverKey,
    required this.channelId,
  });

  final String serverKey;
  final int channelId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final channel = ref.watch(
      serverProvider(
        serverKey,
      ).select((state) => state.data?.channels[channelId]),
    );
    if (channel == null) return const SizedBox.shrink();
    return _Overview(serverKey: serverKey, channel: channel);
  }
}

class _Overview extends ConsumerStatefulWidget {
  const _Overview({required this.serverKey, required this.channel});

  final String serverKey;
  final Channel channel;

  @override
  ConsumerState<_Overview> createState() => _OverviewState();
}

class _OverviewState extends ConsumerState<_Overview> with SaveBarChanges {
  late final _name = TextEditingController(text: widget.channel.name)
    ..addListener(_changedText);
  late final _topic = TextEditingController(text: widget.channel.topic ?? '')
    ..addListener(_changedText);
  late var _bitrate = widget.channel.bitrate;
  late var _userLimit = widget.channel.userLimit;
  late var _textInVoice = widget.channel.textInVoice;
  late var _pushToTalk = _pushToTalkSaved;
  late var _parentId = widget.channel.parentId;
  late var _icon = widget.channel.icon;
  String? _error;

  OpencordRepository get _repository => ref.read(repositoryProvider);

  bool get _isVoice => widget.channel.kind == ChannelKind.voice;

  /// Kept here for the save bar (see [SaveBarChanges]).
  late final int? _everyoneRoleId = ref
      .read(serverProvider(widget.serverKey))
      .data
      ?.info
      .everyoneRoleId;

  /// The @everyone overwrite here, if there is one.
  PermissionOverwrite? get _everyoneOverwrite {
    final everyone = _everyoneRoleId;
    if (everyone == null) return null;
    return widget.channel.overwrites
        .where((o) => o.targets(OverwriteTargetKind.role, everyone))
        .firstOrNull;
  }

  /// "Push-to-talk required" is @everyone denied Use voice activity here
  /// (Phase 2 plan §5.3).
  bool get _pushToTalkSaved =>
      _everyoneOverwrite?.deny.has(Permissions.useVoiceActivity) ?? false;

  bool get _voiceChanged =>
      _bitrate != widget.channel.bitrate ||
      _userLimit != widget.channel.userLimit ||
      _textInVoice != widget.channel.textInVoice ||
      _pushToTalk != _pushToTalkSaved;

  bool get _detailsChanged {
    final channel = widget.channel;
    return _name.text.trim() != channel.name ||
        _icon != channel.icon ||
        (channel.kind.isTextLike &&
            _topic.text.trim() != (channel.topic ?? '')) ||
        (_isVoice && _voiceChanged) ||
        _parentId != channel.parentId;
  }

  @override
  bool get unsavedChanges =>
      _detailsChanged || (_isVoice && _pushToTalk != _pushToTalkSaved);

  void _changedText() {
    setState(() {});
    changesEdited();
  }

  /// [change] made to the draft, for the save bar.
  void _edit(VoidCallback change) {
    setState(change);
    changesEdited();
  }

  @override
  void dispose() {
    _name.dispose();
    _topic.dispose();
    super.dispose();
  }

  @override
  Future<void> saveChanges() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      const problem = 'The channel needs a name.';
      if (mounted) setState(() => _error = problem);
      throw const RepoException(RepoErrorKind.invalidArgument, problem);
    }
    if (mounted) setState(() => _error = null);
    final channel = widget.channel;
    final icon = _icon != channel.icon ? _icon : null;
    // A server from before channel icons saves the rest and drops this one.
    var iconDropped = false;
    try {
      if (_detailsChanged) {
        final saved = await _repository.updateChannel(
          widget.serverKey,
          channel.id,
          name: name,
          topic: channel.kind.isTextLike ? _topic.text.trim() : null,
          // Only what changed: a bitrate above a since-lowered server cap
          // stays until someone moves it.
          bitrate: _isVoice && _bitrate != channel.bitrate ? _bitrate : null,
          userLimit: _isVoice && _userLimit != channel.userLimit
              ? _userLimit
              : null,
          textInVoice: _isVoice && _textInVoice != channel.textInVoice
              ? _textInVoice
              : null,
          parentId: _parentId != channel.parentId ? _parentId ?? 0 : null,
          icon: icon,
        );
        iconDropped = icon != null && saved.icon != icon;
      }
      if (_isVoice && _pushToTalk != _pushToTalkSaved) {
        await _savePushToTalk(_pushToTalk);
      }
      if (iconDropped) {
        // Nothing is left to save, or the bar would never go.
        if (mounted) setState(() => _icon = channel.icon);
        throw const RepoException(
          RepoErrorKind.invalidArgument,
          'This server is too old for channel icons. Update it first.',
        );
      }
    } on RepoException catch (error) {
      if (mounted) setState(() => _error = error.message);
      rethrow;
    }
  }

  @override
  void discardChanges() {
    final channel = widget.channel;
    _name.text = channel.name;
    _topic.text = channel.topic ?? '';
    if (!mounted) return;
    setState(() {
      _bitrate = channel.bitrate;
      _userLimit = channel.userLimit;
      _textInVoice = channel.textInVoice;
      _pushToTalk = _pushToTalkSaved;
      _parentId = channel.parentId;
      _icon = channel.icon;
      _error = null;
    });
  }

  Future<void> _savePushToTalk(bool required) async {
    final everyone = _everyoneRoleId;
    if (everyone == null) return;
    final current = _everyoneOverwrite;
    final allow =
        (current?.allow ?? Permissions.none) - Permissions.useVoiceActivity;
    final deny = required
        ? (current?.deny ?? Permissions.none) | Permissions.useVoiceActivity
        : (current?.deny ?? Permissions.none) - Permissions.useVoiceActivity;
    if (allow.isEmpty && deny.isEmpty) {
      if (current != null) {
        await _repository.deleteOverwrite(
          widget.serverKey,
          widget.channel.id,
          OverwriteTargetKind.role,
          everyone,
        );
      }
      return;
    }
    await _repository.setOverwrite(
      widget.serverKey,
      widget.channel.id,
      PermissionOverwrite(
        targetKind: OverwriteTargetKind.role,
        targetId: everyone,
        allow: allow,
        deny: deny,
      ),
    );
  }

  void _moveTo(int? categoryId) => _edit(() => _parentId = categoryId);

  Future<void> _pickIcon() async {
    final picked = await showChannelIconPicker(context, current: _icon);
    if (picked == null || !mounted) return;
    _edit(() => _icon = picked);
  }

  /// The channel's icon as picked so far, and the way to change it.
  Widget _iconField() {
    final colors = context.oc;
    final channel = widget.channel;
    return Row(
      children: [
        ChannelGlyph(
          kind: channel.kind,
          icon: _icon,
          iconFile: watchPluginChannelIcon(ref, widget.serverKey, channel),
        ),
        const SizedBox(width: OcSpace.s12),
        Expanded(
          child: EllipsisText(
            channelIconLabel(_icon),
            style: OcText.body.copyWith(color: colors.text),
          ),
        ),
        if (_icon.isNotEmpty) ...[
          OcButton.ghost(
            label: 'Use default',
            dense: true,
            onPressed: () => _edit(() => _icon = ''),
          ),
          const SizedBox(width: OcSpace.s8),
        ],
        OcButton(label: 'Change icon', dense: true, onPressed: _pickIcon),
      ],
    );
  }

  Future<void> _delete() =>
      confirmDeleteChannel(context, ref, widget.serverKey, widget.channel);

  void _showCategories(BuildContext anchor, List<Channel> categories) {
    final current = _parentId;
    final rect = globalRectOf(anchor);
    showOcMenu(
      context: anchor,
      position: rect.bottomLeft.translate(0, 4),
      entries: [
        OcMenuItem(
          label: 'No category',
          checked: !categories.any((c) => c.id == current),
          onSelected: () => _moveTo(null),
        ),
        for (final category in categories)
          OcMenuItem(
            label: category.name,
            checked: category.id == current,
            onSelected: () => _moveTo(category.id),
          ),
      ],
    );
  }

  /// A voice channel's bitrate, user limit, voice chat and push-to-talk
  /// (Phase 2 plan §5.3).
  List<Widget> _voiceFields() {
    final colors = context.oc;
    final data = ref.watch(serverProvider(widget.serverKey)).data;
    final maxKbps =
        (data?.voiceSettings.maxVoiceBitrate ?? Channel.defaultBitrate) ~/ 1000;
    final kbps = (_bitrate ~/ 1000).clamp(Channel.minBitrate ~/ 1000, maxKbps);
    final held = data?.permissionsIn(widget.channel.id) ?? Permissions.none;
    final canRequirePushToTalk =
        held.has(Permissions.manageRoles) &&
        canGrant(held, Permissions.useVoiceActivity);
    return [
      const SizedBox(height: OcSpace.s16),
      SettingsSection(
        footer:
            'Higher bitrates sound clearer and use more bandwidth. This server '
            'allows up to $maxKbps kbps.',
        children: [
          SettingsSliderRow(
            title: 'Bitrate',
            value: kbps,
            min: Channel.minBitrate ~/ 1000,
            max: maxKbps,
            step: 8,
            shown: '$kbps kbps',
            onChanged: (value) => _edit(() => _bitrate = value * 1000),
          ),
          SettingsSliderRow(
            title: 'User limit',
            value: _userLimit,
            min: 0,
            max: Channel.maxUserLimit,
            shown: _userLimit == 0
                ? 'No limit'
                : '$_userLimit ${_userLimit == 1 ? 'person' : 'people'}',
            onChanged: (value) => _edit(() => _userLimit = value),
          ),
        ],
      ),
      const SizedBox(height: OcSpace.s16),
      SettingsSection(
        children: [
          SettingsSwitchRow(
            title: 'Text chat in this channel',
            subtitle: 'People in voice can write messages here',
            value: _textInVoice,
            onChanged: (value) => _edit(() => _textInVoice = value),
          ),
          SettingsSwitchRow(
            title: 'Push-to-talk required',
            subtitle: canRequirePushToTalk
                ? 'Everyone holds their push-to-talk key to speak here'
                : 'Needs Manage roles and Use voice activity here',
            value: _pushToTalk,
            onChanged: canRequirePushToTalk
                ? (value) => _edit(() => _pushToTalk = value)
                : null,
          ),
        ],
      ),
      const SizedBox(height: OcSpace.s8),
      Text(
        'Voice chat and push-to-talk take effect with later versions of '
        'voice.',
        style: OcText.small.copyWith(color: colors.textMuted),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final channel = widget.channel;
    final channels =
        ref.watch(
          serverProvider(
            widget.serverKey,
          ).select((state) => state.data?.channels),
        ) ??
        const <int, Channel>{};
    final categories = channels.values.where((c) => c.isCategory).toList()
      ..sort((a, b) => a.position.compareTo(b.position));
    final parent = channels[_parentId];
    Widget label(String text) => Padding(
      padding: const EdgeInsets.only(bottom: OcSpace.s8),
      child: Text(text, style: OcText.label.copyWith(color: colors.textMuted)),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!channel.isCategory) ...[
          label('ICON'),
          _iconField(),
          const SizedBox(height: OcSpace.s16),
        ],
        label(channel.isCategory ? 'CATEGORY NAME' : 'CHANNEL NAME'),
        OcTextField(
          controller: _name,
          semanticLabel: channel.isCategory ? 'Category name' : 'Channel name',
          maxLength: 100,
          inputFormatters: channel.kind.isTextLike
              ? const [KebabFormatter()]
              : null,
        ),
        if (channel.kind.isTextLike) ...[
          const SizedBox(height: OcSpace.s16),
          label('TOPIC'),
          OcTextField(
            controller: _topic,
            semanticLabel: 'Channel topic',
            hint: 'Let everyone know what this channel is for',
            maxLines: 4,
            minLines: 2,
            maxLength: 1024,
          ),
        ],
        if (_isVoice) ..._voiceFields(),
        if (_error case final error?) ...[
          const SizedBox(height: OcSpace.s12),
          InlineError(error),
        ],
        const SizedBox(height: OcSpace.s24),
        SettingsSection(
          children: [
            if (!channel.isCategory)
              Builder(
                builder: (context) => SettingsRow(
                  title: 'Category',
                  subtitle: parent?.name ?? 'No category',
                  icon: OcIcons.folder,
                  trailing: Icon(
                    OcIcons.expandMore,
                    size: 18,
                    color: colors.textMuted,
                  ),
                  onTap: () => _showCategories(context, categories),
                ),
              ),
            SettingsRow(
              title: channel.isCategory ? 'Delete category' : 'Delete channel',
              icon: OcIcons.delete,
              onTap: _delete,
            ),
          ],
        ),
      ],
    );
  }
}
