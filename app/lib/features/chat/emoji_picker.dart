import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/settings/local_prefs.dart';
import 'package:opencord/ui/emoji/emoji.dart';
import 'package:opencord/ui/emoji/emoji_data.dart';
import 'package:opencord/ui/motion/oc_spring.dart';
import 'package:opencord/ui/motion/spring_value.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_motion.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/hoverable.dart';
import 'package:opencord/ui/widgets/oc_float.dart';
import 'package:opencord/ui/widgets/oc_text_field.dart';
import 'package:opencord/ui/widgets/popover.dart';
import 'package:opencord/ui/widgets/popup_route.dart' show popupDecoration;

/// Opens the emoji picker next to [anchor].
///
/// With [onPicked] it stays open and hands over each choice, until a press
/// outside or Escape closes it; without it, for where only one emoji can be
/// chosen, the first choice closes it and is returned.
Future<String?> showEmojiPicker(
  BuildContext context, {
  required Rect anchor,
  PopoverSide side = PopoverSide.above,
  bool alignEnd = true,
  ValueChanged<String>? onPicked,
}) => showPopover<String>(
  context: context,
  anchor: anchor,
  side: side,
  alignEnd: alignEnd,
  bare: true,
  builder: (context) => EmojiPicker(
    onPicked: onPicked ?? (emoji) => Navigator.pop(context, emoji),
  ),
);

/// Moves a keyboard selection through sections laid out [columns] wide,
/// each section starting a new row. Returns the new (section, index).
(int, int) moveInGrid(
  List<int> lengths,
  (int, int) at,
  LogicalKeyboardKey key, {
  int columns = EmojiPicker.columns,
}) {
  final (section, index) = at;
  final length = lengths[section];
  int? previousSection() {
    for (var s = section - 1; s >= 0; s--) {
      if (lengths[s] > 0) return s;
    }
    return null;
  }

  int? nextSection() {
    for (var s = section + 1; s < lengths.length; s++) {
      if (lengths[s] > 0) return s;
    }
    return null;
  }

  final column = index % columns;
  if (key == LogicalKeyboardKey.arrowRight) {
    if (index + 1 < length) return (section, index + 1);
    final next = nextSection();
    return next == null ? at : (next, 0);
  }
  if (key == LogicalKeyboardKey.arrowLeft) {
    if (index > 0) return (section, index - 1);
    final previous = previousSection();
    return previous == null ? at : (previous, lengths[previous] - 1);
  }
  if (key == LogicalKeyboardKey.arrowDown) {
    final row = index ~/ columns;
    if ((row + 1) * columns < length) {
      return (
        section,
        (row + 1) * columns + column < length
            ? (row + 1) * columns + column
            : length - 1,
      );
    }
    final next = nextSection();
    return next == null
        ? at
        : (next, column < lengths[next] ? column : lengths[next] - 1);
  }
  if (key == LogicalKeyboardKey.arrowUp) {
    if (index >= columns) return (section, index - columns);
    final previous = previousSection();
    if (previous == null) return at;
    final lastRow = (lengths[previous] - 1) ~/ columns;
    final target = lastRow * columns + column;
    return (
      previous,
      target < lengths[previous] ? target : lengths[previous] - 1,
    );
  }
  return at;
}

/// The emoji picker (§4.5, §4.6), a dialog holding floats as the shell's: a
/// rail of two (recently used and favorites; the categories) beside the one
/// with the search, the skin tone, one section's grid and the emoji named
/// underneath. Arrow keys and Enter work from the search field.
class EmojiPicker extends ConsumerStatefulWidget {
  const EmojiPicker({super.key, required this.onPicked});

  final ValueChanged<String> onPicked;

  static const int columns = 8;
  static const double cell = 40;
  static const double rail = 44;
  static const double panel = columns * cell + 2 * OcSpace.s8 + 2;
  static const double width = rail + OcFloats.gap + panel + 2 * _inset;
  static const double height = 420 + 2 * _inset;

  /// The dialog's border and its room around the floats.
  static const double _inset = OcSpace.s8 + 1;

  @override
  ConsumerState<EmojiPicker> createState() => _EmojiPickerState();
}

final _arrows = {
  LogicalKeyboardKey.arrowLeft,
  LogicalKeyboardKey.arrowRight,
  LogicalKeyboardKey.arrowUp,
  LogicalKeyboardKey.arrowDown,
};

/// The rail's sections: these two, then a [EmojiCategory] each.
const _recent = 0, _favorites = 1, _categories = 2;

/// How many recently used show.
const _recentCount = 3 * EmojiPicker.columns;

/// The hand the skin tones are shown on.
const _hand = '\u{270B}';

String _labelOf(int section) => switch (section) {
  _recent => 'Recently used',
  _favorites => 'Favorites',
  _ => EmojiCategory.values[section - _categories].label,
};

IconData _iconOf(int section) => switch (section) {
  _recent => OcIcons.history,
  _favorites => OcIcons.star,
  _ => EmojiCategory.values[section - _categories].icon,
};

class _EmojiPickerState extends ConsumerState<EmojiPicker> {
  final _search = TextEditingController();
  final _scroll = ScrollController();

  /// Only the footer listens, so passing over the grid rebuilds no cell.
  final _hovered = ValueNotifier<Emoji?>(null);
  String _query = '';
  List<Emoji> _results = const [];
  int _section = _recent;
  int _selected = 0;

  /// Recently used as it was before the first pick: the picker may stay open,
  /// and an emoji must not move from under the pointer.
  List<String>? _heldRecent;

  static final Map<EmojiCategory, List<Emoji>> _byCategory = {
    for (final category in EmojiCategory.values)
      category: [
        for (final emoji in emojiData)
          if (emoji.category == category) emoji,
      ],
  };

  @override
  void dispose() {
    _search.dispose();
    _scroll.dispose();
    _hovered.dispose();
    super.dispose();
  }

  /// What the grid shows: one section, so no more is ever built than that.
  /// With [watch], the picker rebuilds when the section changes.
  List<Emoji> _shown({required bool watch}) {
    if (_query.isNotEmpty) return _results;
    List<Emoji> known(Iterable<String> chars) => [
      for (final char in chars) ?emojiForChar(char),
    ];
    return switch (_section) {
      _recent => known(
        _heldRecent ??
            recentEmoji(
              watch
                  ? ref.watch(emojiUsageProvider)
                  : ref.read(emojiUsageProvider),
              count: _recentCount,
            ),
      ),
      _favorites => known(
        watch
            ? ref.watch(favoriteEmojiProvider)
            : ref.read(favoriteEmojiProvider),
      ),
      _ => _byCategory[EmojiCategory.values[_section - _categories]]!,
    };
  }

  void _toTop() {
    _selected = 0;
    _hovered.value = null;
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _open(int section) => setState(() {
    _section = section;
    _heldRecent = null;
    _query = '';
    _search.clear();
    _toTop();
  });

  void _reveal(int index) {
    if (!_scroll.hasClients) return;
    final top = (index ~/ EmojiPicker.columns) * EmojiPicker.cell;
    final position = _scroll.position;
    if (top < position.pixels) {
      position.jumpTo(top);
    } else if (top + EmojiPicker.cell >
        position.pixels + position.viewportDimension) {
      position.jumpTo(top + EmojiPicker.cell - position.viewportDimension);
    }
  }

  void _pick(Emoji emoji) {
    _heldRecent ??= recentEmoji(
      ref.read(emojiUsageProvider),
      count: _recentCount,
    );
    ref.read(emojiUsageProvider.notifier).use(emoji.char);
    widget.onPicked(emoji.toned(ref.read(skinToneProvider)));
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final emoji = _shown(watch: false);
    if (emoji.isEmpty) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      if (_selected < emoji.length) _pick(emoji[_selected]);
      return KeyEventResult.handled;
    }
    // Arrows move through the grid even while typing, like Discord's
    // picker; everything else goes to the search field.
    if (!_arrows.contains(key)) return KeyEventResult.ignored;
    final moved = moveInGrid([emoji.length], (0, _selected), key).$2;
    _hovered.value = null;
    setState(() => _selected = moved);
    _reveal(moved);
    return KeyEventResult.handled;
  }

  Widget _railGroup(List<int> sections) => _RailGroup(
    sections: sections,
    selected: _query.isEmpty ? _section : null,
    onOpen: _open,
  );

  /// The tones in a column under their button.
  Future<void> _chooseTone(BuildContext button) async {
    final current = ref.read(skinToneProvider);
    final chosen = await showPopover<int>(
      context: button,
      anchor: globalRectOf(button),
      alignEnd: true,
      padding: const EdgeInsets.all(OcSpace.s4),
      builder: (context) => Column(
        mainAxisSize: MainAxisSize.min,
        spacing: OcSpace.s2,
        children: [
          for (var tone = 0; tone <= 5; tone++)
            _ToneButton(
              tone: tone,
              on: tone == current,
              onTap: () => Navigator.pop(context, tone),
            ),
        ],
      ),
    );
    if (chosen != null && mounted) {
      ref.read(skinToneProvider.notifier).choose(chosen);
    }
  }

  Widget _grid(List<Emoji> emoji, int tone) {
    final colors = context.oc;
    if (emoji.isEmpty) {
      return Center(
        child: Text(
          _query.isNotEmpty
              ? 'No emoji match "$_query"'
              : 'No favorites yet.\nRight-click an emoji to add it.',
          textAlign: TextAlign.center,
          style: OcText.small.copyWith(color: colors.textSecondary),
        ),
      );
    }
    return GridView.builder(
      controller: _scroll,
      padding: EdgeInsets.zero,
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: EmojiPicker.columns,
        mainAxisExtent: EmojiPicker.cell,
      ),
      itemCount: emoji.length,
      itemBuilder: (context, index) {
        final item = emoji[index];
        return _EmojiCell(
          emoji: item,
          char: item.toned(tone),
          selected: _selected == index,
          onHover: (hovered) {
            if (hovered) {
              _hovered.value = item;
            } else if (_hovered.value == item) {
              _hovered.value = null;
            }
          },
          onTap: () => _pick(item),
          onFavorite: () =>
              ref.read(favoriteEmojiProvider.notifier).toggle(item.char),
        );
      },
    );
  }

  Widget _footer(List<Emoji> emoji, int tone) {
    final colors = context.oc;
    final favorites = ref.watch(favoriteEmojiProvider);
    return Container(
      height: 44,
      margin: const EdgeInsets.only(top: OcSpace.s6),
      padding: const EdgeInsets.only(top: OcSpace.s4),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: colors.border)),
      ),
      child: ValueListenableBuilder(
        valueListenable: _hovered,
        builder: (context, hovered, _) {
          final shown =
              hovered ?? (_selected < emoji.length ? emoji[_selected] : null);
          if (shown == null) return const SizedBox.shrink();
          return Row(
            children: [
              Text(
                shown.toned(tone),
                style: const TextStyle(
                  fontFamily: OcText.emojiFamily,
                  fontSize: 26,
                ),
              ),
              const SizedBox(width: OcSpace.s10),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      ':${shown.shortcode}:',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: OcText.small.copyWith(
                        fontWeight: FontWeight.w600,
                        color: colors.text,
                      ),
                    ),
                    Text(
                      shown.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: OcText.meta.copyWith(color: colors.textMuted),
                    ),
                  ],
                ),
              ),
              if (favorites.contains(shown.char))
                Icon(
                  OcIcons.star,
                  size: OcSize.iconInline,
                  color: colors.textSecondary,
                  semanticLabel: 'Favorite',
                ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final tone = ref.watch(skinToneProvider);
    final emoji = _shown(watch: true);
    return Container(
      width: EmojiPicker.width,
      height: EmojiPicker.height,
      padding: const EdgeInsets.all(OcSpace.s8),
      decoration: popupDecoration(
        colors,
      ).copyWith(borderRadius: BorderRadius.circular(OcRadius.dialog)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: OcFloats.gap,
        children: [
          SizedBox(
            width: EmojiPicker.rail,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: OcFloats.gap,
              children: [
                OcFloat(
                  radius: OcRadius.row,
                  child: _railGroup(const [_recent, _favorites]),
                ),
                Expanded(
                  child: OcFloat(
                    radius: OcRadius.row,
                    child: SingleChildScrollView(
                      child: _railGroup([
                        for (var i = 0; i < EmojiCategory.values.length; i++)
                          _categories + i,
                      ]),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: OcFloat(
              radius: OcRadius.row,
              child: Padding(
                padding: const EdgeInsets.all(OcSpace.s8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      spacing: OcSpace.s6,
                      children: [
                        Expanded(
                          child: Focus(
                            onKeyEvent: _onKey,
                            child: OcTextField(
                              controller: _search,
                              autofocus: true,
                              hint: 'Search emoji',
                              prefixIcon: OcIcons.search,
                              semanticLabel: 'Search emoji',
                              onChanged: (value) => setState(() {
                                _query = value.trim();
                                _results = searchEmoji(_query, limit: 160);
                                _toTop();
                              }),
                              onSubmitted: (_) {},
                            ),
                          ),
                        ),
                        Tooltip(
                          message: 'Skin tone',
                          child: Builder(
                            builder: (button) => _ToneButton(
                              tone: tone,
                              onTap: () => _chooseTone(button),
                            ),
                          ),
                        ),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.only(
                        top: OcSpace.s8,
                        bottom: OcSpace.s4,
                      ),
                      child: Text(
                        (_query.isEmpty ? _labelOf(_section) : 'Results')
                            .toUpperCase(),
                        style: OcText.label.copyWith(color: colors.textMuted),
                      ),
                    ),
                    Expanded(child: _grid(emoji, tone)),
                    _footer(emoji, tone),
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

/// One float of the rail: its sections' buttons, with a highlight that slides
/// to the open one and fades while it is in the other float.
class _RailGroup extends StatefulWidget {
  const _RailGroup({
    required this.sections,
    required this.selected,
    required this.onOpen,
  });

  final List<int> sections;

  /// The open section; null while searching.
  final int? selected;
  final ValueChanged<int> onOpen;

  @override
  State<_RailGroup> createState() => _RailGroupState();
}

class _RailGroupState extends State<_RailGroup> {
  static const double _button = OcSize.hitCompact, _step = _button + OcSpace.s4;

  /// Where the highlight last was, so it fades out in place.
  int _last = 0;

  /// Whether it showed last time: coming back from the other float it appears
  /// where it belongs instead of sliding there.
  bool _visible = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final motion = OcMotion.of(context);
    final at = widget.selected == null
        ? -1
        : widget.sections.indexOf(widget.selected!);
    if (at != -1) _last = at;
    final appearing = at != -1 && !_visible;
    _visible = at != -1;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: OcSpace.s4),
      child: Center(
        child: SizedBox(
          width: _button,
          height: widget.sections.length * _step - OcSpace.s4,
          child: Stack(
            children: [
              SpringValue(
                target: _last * _step,
                spring: OcSpring.move,
                immediate: appearing,
                child: AnimatedOpacity(
                  opacity: at == -1 ? 0 : 1,
                  duration: motion.fadeQuick,
                  curve: OcMotion.curve,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: colors.selected,
                      borderRadius: BorderRadius.circular(_button / 2),
                    ),
                  ),
                ),
                builder: (context, top, child) => Positioned(
                  top: top,
                  left: 0,
                  width: _button,
                  height: _button,
                  child: child!,
                ),
              ),
              for (final (index, section) in widget.sections.indexed)
                Positioned(
                  top: index * _step,
                  left: 0,
                  width: _button,
                  height: _button,
                  child: Tooltip(
                    message: _labelOf(section),
                    excludeFromSemantics: true,
                    child: Hoverable(
                      onTap: () => widget.onOpen(section),
                      semanticLabel: _labelOf(section),
                      selected: index == at,
                      focusRadius: BorderRadius.circular(_button / 2),
                      builder: (context, state) => AnimatedContainer(
                        duration: motion.hover,
                        decoration: BoxDecoration(
                          color: colors.hover.withValues(
                            alpha: state.active && index != at ? 1 : 0,
                          ),
                          borderRadius: BorderRadius.circular(_button / 2),
                        ),
                        child: Icon(
                          _iconOf(section),
                          size: OcSize.iconRow,
                          color: index == at
                              ? colors.text
                              : colors.textSecondary,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A hand in one of the skin tones.
class _ToneButton extends StatelessWidget {
  const _ToneButton({required this.tone, required this.onTap, this.on = false});

  /// 0 for the default, else 1 (light) to 5 (dark).
  final int tone;
  final VoidCallback onTap;
  final bool on;

  static const _names = [
    'Default',
    'Light',
    'Medium-light',
    'Medium',
    'Medium-dark',
    'Dark',
  ];

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    return Hoverable(
      onTap: onTap,
      semanticLabel: '${_names[tone]} skin tone',
      selected: on,
      focusRadius: BorderRadius.circular(OcRadius.menu),
      builder: (context, state) => AnimatedContainer(
        duration: OcMotion.of(context).hover,
        width: 36,
        height: 36,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: colors.selected.withValues(alpha: on || state.active ? 1 : 0),
          borderRadius: BorderRadius.circular(OcRadius.menu),
        ),
        child: Text(
          tonedChar(_hand, tone),
          style: const TextStyle(
            fontFamily: OcText.emojiFamily,
            fontSize: 20,
            height: 1.1,
          ),
        ),
      ),
    );
  }
}

class _EmojiCell extends StatelessWidget {
  const _EmojiCell({
    required this.emoji,
    required this.char,
    required this.selected,
    required this.onHover,
    required this.onTap,
    required this.onFavorite,
  });

  final Emoji emoji;

  /// [emoji] in the chosen skin tone.
  final String char;
  final bool selected;
  final ValueChanged<bool> onHover;
  final VoidCallback onTap;
  final VoidCallback onFavorite;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    // Cells are no Tab stops: arrow keys move through the grid from the
    // search field.
    return MouseRegion(
      onEnter: (_) => onHover(true),
      onExit: (_) => onHover(false),
      child: ExcludeFocus(
        child: Hoverable(
          onTap: onTap,
          onSecondaryTap: (_) => onFavorite(),
          semanticLabel: emoji.name,
          focusRadius: BorderRadius.circular(OcRadius.menu),
          builder: (context, state) {
            final on = selected || state.active;
            final motion = OcMotion.of(context);
            return AnimatedContainer(
              duration: motion.hover,
              curve: OcMotion.curve,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: colors.selected.withValues(alpha: on ? 1 : 0),
                borderRadius: BorderRadius.circular(OcRadius.menu),
              ),
              child: AnimatedScale(
                scale: state.pressed
                    ? 0.9
                    : on
                    ? 1.18
                    : 1,
                duration: motion.hover,
                curve: OcMotion.curve,
                child: Text(
                  char,
                  style: const TextStyle(
                    fontFamily: OcText.emojiFamily,
                    fontSize: 24,
                    height: 1.1,
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
