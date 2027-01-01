import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:opencord/ui/theme/oc_channel_icons.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/hoverable.dart';
import 'package:opencord/ui/widgets/oc_button.dart';
import 'package:opencord/ui/widgets/oc_dialog.dart';
import 'package:opencord/ui/widgets/oc_text_field.dart';

/// A channel icon's readable name: `chat-dots` is "Chat dots".
String channelIconLabel(String name) => name.isEmpty
    ? 'Default'
    : '${name[0].toUpperCase()}${name.substring(1).replaceAll('-', ' ')}';

/// The icons [query] finds, best first: a word of the name starting with it,
/// then one of the icon's tags, then the name holding it anywhere, then a word
/// of its group. Every word typed has to be found.
List<String> searchChannelIcons(String query) {
  final typed = [
    for (final word in query.toLowerCase().split(RegExp('[^a-z0-9]+')))
      if (word.isNotEmpty) word,
  ];
  if (typed.isEmpty) return channelIconSet.keys.toList();
  final ranked = List.generate(4, (_) => <String>[]);
  for (final name in channelIconSet.keys) {
    var worst = 0;
    for (final word in typed) {
      final rank = _rank(name, word);
      if (rank == null) {
        worst = -1;
        break;
      }
      worst = math.max(worst, rank);
    }
    if (worst >= 0) ranked[worst].add(name);
  }
  return [for (final group in ranked) ...group];
}

/// How well [word] finds the icon [name], 0 the best, or null for not at all.
int? _rank(String name, String word) {
  bool starts(String? words) =>
      words != null && (words.startsWith(word) || words.contains(' $word'));
  if (name.startsWith(word) || name.contains('-$word')) return 0;
  if (starts(channelIconTags[name])) return 1;
  if (name.contains(word)) return 2;
  if (starts(channelIconTopics[name])) return 3;
  return null;
}

/// Asks for a channel's icon: its Solar name, empty for the default one, or
/// null when closed without picking.
Future<String?> showChannelIconPicker(
  BuildContext context, {
  required String current,
}) => showOcDialog<String>(
  context: context,
  builder: (_) => _ChannelIconPicker(current: current),
);

class _ChannelIconPicker extends StatefulWidget {
  const _ChannelIconPicker({required this.current});

  final String current;

  @override
  State<_ChannelIconPicker> createState() => _ChannelIconPickerState();
}

class _ChannelIconPickerState extends State<_ChannelIconPicker> {
  static const _cell = 44.0;
  static const _gridHeight = 360.0;

  String _query = '';

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final matches = searchChannelIcons(_query);
    // Short windows get a shorter grid, not an overflow.
    final height = math.min(
      _gridHeight,
      math.max(_cell * 2, MediaQuery.sizeOf(context).height - 280),
    );
    return OcDialog(
      title: 'Channel icon',
      width: 520,
      actions: [
        if (widget.current.isNotEmpty)
          OcButton(
            label: 'Use default icon',
            onPressed: () => Navigator.pop(context, ''),
          ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          OcTextField(
            autofocus: true,
            hint: 'Search ${channelIconSet.length} icons',
            prefixIcon: OcIcons.search,
            semanticLabel: 'Search icons',
            onChanged: (value) => setState(() => _query = value.trim()),
          ),
          const SizedBox(height: OcSpace.s12),
          SizedBox(
            height: height,
            child: matches.isEmpty
                ? Center(
                    child: Text(
                      'No icon matches that',
                      style: OcText.body.copyWith(color: colors.textMuted),
                    ),
                  )
                : GridView.builder(
                    // A new search starts at the top.
                    key: ValueKey(_query),
                    gridDelegate:
                        const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: _cell,
                          mainAxisSpacing: OcSpace.s4,
                          crossAxisSpacing: OcSpace.s4,
                        ),
                    itemCount: matches.length,
                    itemBuilder: (_, index) => _icon(matches[index]),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _icon(String name) {
    final colors = context.oc;
    final chosen = name == widget.current;
    final label = channelIconLabel(name);
    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      child: Hoverable(
        onTap: () => Navigator.pop(context, name),
        semanticLabel: label,
        selected: chosen,
        focusRadius: BorderRadius.circular(10),
        builder: (context, state) => DecoratedBox(
          decoration: BoxDecoration(
            color: chosen
                ? colors.accent
                : state.active
                ? colors.hover
                : null,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Center(
            child: Icon(
              channelIconSet[name],
              size: 22,
              color: chosen
                  ? colors.onAccent
                  : state.active
                  ? colors.text
                  : colors.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}
