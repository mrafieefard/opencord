import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/widgets/oc_menu.dart';

/// The app's menu for a text that is typed or selected, in place of
/// Flutter's own: give it to every [TextField] and [SelectableText] as their
/// `contextMenuBuilder`.
Widget ocTextMenu(BuildContext context, EditableTextState field) =>
    _OnShown(run: () => _openForField(field));

/// [ocTextMenu] for a [SelectionArea].
Widget ocSelectionMenu(BuildContext context, SelectableRegionState region) =>
    _OnShown(run: () => _openForRegion(region));

/// For a selection inside something with a menu of its own, which shows the
/// selection's items itself, like a message.
Widget ocNoTextMenu(BuildContext context, SelectableRegionState region) =>
    _OnShown(run: region.hideToolbar);

/// Flutter asks for its toolbar as a widget; the app's menu is a route, so
/// this stands where the toolbar would and opens it.
class _OnShown extends StatefulWidget {
  const _OnShown({required this.run});

  final VoidCallback run;

  @override
  State<_OnShown> createState() => _OnShownState();
}

class _OnShownState extends State<_OnShown> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.run();
    });
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

SingleActivator _shortcut(LogicalKeyboardKey key) {
  final apple = defaultTargetPlatform == TargetPlatform.macOS;
  return SingleActivator(key, control: !apple, meta: apple);
}

OcMenuItem _cut(VoidCallback run) => OcMenuItem(
  label: 'Cut',
  icon: OcIcons.contentCut,
  shortcut: _shortcut(LogicalKeyboardKey.keyX),
  onSelected: run,
);

OcMenuItem _copy(VoidCallback run) => OcMenuItem(
  label: 'Copy',
  icon: OcIcons.contentCopy,
  shortcut: _shortcut(LogicalKeyboardKey.keyC),
  onSelected: run,
);

OcMenuItem _paste(VoidCallback run) => OcMenuItem(
  label: 'Paste',
  icon: OcIcons.contentPaste,
  shortcut: _shortcut(LogicalKeyboardKey.keyV),
  onSelected: run,
);

OcMenuItem _selectAll(VoidCallback run) => OcMenuItem(
  label: 'Select all',
  icon: OcIcons.selectAll,
  shortcut: _shortcut(LogicalKeyboardKey.keyA),
  onSelected: run,
);

Future<void> _openForField(EditableTextState field) async {
  if (!field.mounted) return;
  final position = field.contextMenuAnchors.primaryAnchor;
  // Flutter counts its toolbar as open otherwise, and the next right click
  // would only close it.
  field.hideToolbar();
  final value = field.textEditingValue;
  final selection = value.selection;
  final selected = selection.isValid && !selection.isCollapsed;
  final writable = !field.widget.readOnly;
  // A password stays where it is.
  final readable = !field.widget.obscureText;
  const cause = SelectionChangedCause.toolbar;
  final entries = <OcMenuEntry>[
    if (selected && readable) ...[
      if (writable) _cut(() => field.cutSelection(cause)),
      _copy(() => field.copySelection(cause)),
    ],
    if (writable) _paste(() => unawaited(field.pasteText(cause))),
    if (value.text.isNotEmpty) _selectAll(() => field.selectAll(cause)),
  ];
  if (entries.isEmpty) return;

  final focus = field.widget.focusNode;
  // A one-line field selects all of itself whenever its focus changes, as
  // when the menu takes the keyboard.
  void keepSelection() {
    final controller = field.widget.controller;
    if (controller.text == value.text && controller.selection != selection) {
      controller.selection = selection;
    }
  }

  focus.addListener(keepSelection);
  try {
    await showOcMenu(
      context: field.context,
      position: position,
      entries: entries,
      keepFocus: focus,
    );
  } finally {
    if (field.mounted) focus.removeListener(keepSelection);
  }
}

Future<void> _openForRegion(SelectableRegionState region) async {
  if (!region.mounted) return;
  final position = region.contextMenuAnchors.primaryAnchor;
  final buttons = region.contextMenuButtonItems;
  region.hideToolbar();
  VoidCallback? of(ContextMenuButtonType type) =>
      buttons.where((button) => button.type == type).firstOrNull?.onPressed;
  final entries = <OcMenuEntry>[
    if (of(ContextMenuButtonType.copy) case final copy?) _copy(copy),
    if (of(ContextMenuButtonType.selectAll) case final selectAll?)
      _selectAll(selectAll),
  ];
  if (entries.isEmpty) return;
  await showOcMenu(
    context: region.context,
    position: position,
    entries: entries,
    keepFocus: FocusManager.instance.primaryFocus,
  );
}
