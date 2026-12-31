import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'package:opencord/ui/theme/oc_motion.dart';

/// A titled section of the settings page that is showing.
@immutable
class OutlineEntry {
  const OutlineEntry._(this.token, this.title, this.context);

  /// What the section registered with; the same for as long as it lives.
  final Object token;
  final String title;

  /// The section's own, to find where it is.
  final BuildContext context;
}

/// The headings of the settings page that is showing, in the order they
/// stand: every titled [SettingsSection] registers itself, the navigation
/// lists them under its page, and a tap there scrolls to the heading. Which
/// one is at the top of the page is [active].
class SettingsOutline extends ChangeNotifier {
  final _registered = <Object, (String, BuildContext)>{};
  var _entries = const <OutlineEntry>[];
  Object? _active;
  var _scheduled = false;
  var _disposed = false;

  /// Left where a tap put it, while the page stays where that tap scrolled
  /// it: a heading near the end can't reach the top.
  Object? _pinned;
  double _pinnedAt = 0;

  /// Top to bottom.
  List<OutlineEntry> get entries => _entries;

  /// The heading the page is at, or null with none.
  Object? get active => _active;

  /// How far under the top of the page a heading may start and still count
  /// as the one being read.
  static const double _reading = 48;

  /// Room left above a heading it scrolled to: the page's own at its top,
  /// so the first heading goes back to where the page starts.
  static const double _above = 24;

  void register(Object token, String title, BuildContext context) {
    final known = _registered[token];
    if (known != null && known.$1 == title && known.$2 == context) return;
    _registered[token] = (title, context);
    _schedule();
  }

  void unregister(Object token) {
    if (_registered.remove(token) != null) _schedule();
  }

  /// The page moved: which heading it is at may have changed.
  void scrolled() {
    if (_disposed) return;
    final active = _findActive();
    if (active == _active) return;
    _active = active;
    notifyListeners();
  }

  /// After the frame, when the sections are laid out and can be put in
  /// order; the tree can't be rebuilt while it is being built.
  void _schedule() {
    if (_scheduled || _disposed) return;
    _scheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (_disposed) return;
      _refresh();
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  void _refresh() {
    final placed = <(OutlineEntry, Offset)>[];
    for (final MapEntry(key: token, value: (title, context))
        in _registered.entries) {
      if (!context.mounted) continue;
      final box = context.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      placed.add((
        OutlineEntry._(token, title, context),
        box.localToGlobal(Offset.zero),
      ));
    }
    placed.sort((a, b) {
      final byTop = a.$2.dy.compareTo(b.$2.dy);
      return byTop != 0 ? byTop : a.$2.dx.compareTo(b.$2.dx);
    });
    final entries = [for (final (entry, _) in placed) entry];
    final changed =
        entries.length != _entries.length ||
        [
          for (var i = 0; i < entries.length; i++)
            entries[i].token != _entries[i].token ||
                entries[i].title != _entries[i].title,
        ].any((differs) => differs);
    _entries = entries;
    final active = _findActive();
    if (changed || active != _active) {
      _active = active;
      notifyListeners();
    }
  }

  ScrollableState? get _scrollable {
    for (final entry in _entries) {
      if (entry.context.mounted) return Scrollable.maybeOf(entry.context);
    }
    return null;
  }

  double? _topOf(OutlineEntry entry, RenderBox viewport) {
    final box = entry.context.findRenderObject();
    if (!entry.context.mounted || box is! RenderBox || !box.attached) {
      return null;
    }
    return box.localToGlobal(Offset.zero).dy -
        viewport.localToGlobal(Offset.zero).dy;
  }

  Object? _findActive() {
    if (_entries.isEmpty) return null;
    final scrollable = _scrollable;
    final viewport = scrollable?.context.findRenderObject();
    if (scrollable == null || viewport is! RenderBox || !viewport.attached) {
      return _entries.first.token;
    }
    final position = scrollable.position;
    if (_pinned != null) {
      if ((position.pixels - _pinnedAt).abs() < 1) return _pinned;
      _pinned = null;
    }
    if (position.hasPixels &&
        position.maxScrollExtent > 0 &&
        position.pixels >= position.maxScrollExtent - 1) {
      return _entries.last.token;
    }
    var active = _entries.first.token;
    for (final entry in _entries) {
      final top = _topOf(entry, viewport);
      if (top != null && top <= _reading) active = entry.token;
    }
    return active;
  }

  /// Scrolls the page to [entry]'s heading.
  Future<void> jumpTo(OutlineEntry entry) async {
    final scrollable = Scrollable.maybeOf(entry.context);
    final viewport = scrollable?.context.findRenderObject();
    if (scrollable == null || viewport is! RenderBox) return;
    final top = _topOf(entry, viewport);
    if (top == null) return;
    final position = scrollable.position;
    final target = (position.pixels + top - _above).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    _pinned = entry.token;
    _pinnedAt = target;
    if (_active != entry.token) {
      _active = entry.token;
      notifyListeners();
    }
    final duration = OcMotion.of(entry.context).scroll;
    if (duration == Duration.zero) {
      position.jumpTo(target);
    } else {
      await position.animateTo(
        target,
        duration: duration,
        curve: Curves.easeOutCubic,
      );
    }
    // Scrolling stops a pixel or so short of the target at times.
    if (_pinned == entry.token) _pinnedAt = position.pixels;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// Hands the page's sections the dialog's [SettingsOutline].
class SettingsOutlineScope extends InheritedWidget {
  const SettingsOutlineScope({
    super.key,
    required this.outline,
    required super.child,
  });

  final SettingsOutline outline;

  static SettingsOutline? of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<SettingsOutlineScope>()?.outline;

  @override
  bool updateShouldNotify(SettingsOutlineScope oldWidget) => false;
}

/// Registers a titled section with the dialog's outline for as long as it
/// is on the page.
class OutlineHeading extends StatefulWidget {
  const OutlineHeading({super.key, required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  State<OutlineHeading> createState() => _OutlineHeadingState();
}

class _OutlineHeadingState extends State<OutlineHeading> {
  final _token = Object();
  SettingsOutline? _outline;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final outline = SettingsOutlineScope.of(context);
    if (outline != _outline) _outline?.unregister(_token);
    _outline = outline;
    outline?.register(_token, widget.title, context);
  }

  @override
  void didUpdateWidget(OutlineHeading old) {
    super.didUpdateWidget(old);
    _outline?.register(_token, widget.title, context);
  }

  @override
  void dispose() {
    _outline?.unregister(_token);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
