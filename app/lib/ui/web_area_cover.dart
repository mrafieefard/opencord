import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:opencord/ui/widgets/popup_route.dart';
import 'package:opencord_web_area/opencord_web_area.dart';

/// What is drawn over plugin pages now. A plugin's page is a native view
/// floating above Flutter, so anything Flutter draws over it has to say
/// so: the page then hides behind a picture of itself (web apps design
/// §6). Dialogs and see-through pages cover every page; a [WebAreaCover]
/// covers the pages under it, and an [OcPopupRoute] (a menu, a popover)
/// puts one around itself.
class WebAreaCovers extends ChangeNotifier {
  final _routes = <Route<Object?>>{};
  final _popups = <Route<Object?>>{};
  final _rects = <Object, ({Rect rect, bool onlyShows})>{};
  bool _notifying = false;
  bool _disposed = false;

  /// A dialog, menu or other route that draws over the app is open.
  bool get routeOpen => _routes.isNotEmpty;

  /// A menu or popover is open: pages beside it take no presses, so a click
  /// on one reaches the popup's barrier.
  bool get popupOpen => _popups.isNotEmpty;

  /// Where [WebAreaCover]s are, in global logical pixels.
  Iterable<Rect> get rects => _rects.values.map((cover) => cover.rect);

  /// Whether a page at [area] must hide, or, [drawnInside] Flutter, take no
  /// input. Such a page is under a cover without hiding, so one that only
  /// shows (a toast, a tooltip) takes nothing from it: what is typed
  /// meanwhile still reaches the page.
  bool covers(Rect area, {bool drawnInside = false}) =>
      routeOpen ||
      _rects.values.any(
        (cover) =>
            !(drawnInside && cover.onlyShows) && cover.rect.overlaps(area),
      );

  /// Routes that draw over everything under them: every [PopupRoute] but
  /// an [OcPopupRoute], and a page that isn't opaque (the media viewer).
  static bool drawsOver(Route<Object?> route) =>
      route is! OcPopupRoute &&
      (route is PopupRoute || (route is ModalRoute && !route.opaque));

  void _addRoute(Route<Object?> route) {
    final added = drawsOver(route)
        ? _routes.add(route)
        : route is OcPopupRoute && _popups.add(route);
    if (added) _changed();
  }

  void _removeRoute(Route<Object?>? route) {
    if (route == null) return;
    final popup = _popups.remove(route);
    if (_routes.remove(route) || popup) _changed();
  }

  /// Sets where [owner]'s cover is; null takes it away. [onlyShows] as
  /// [WebAreaCover.onlyShows].
  void setCover(Object owner, Rect? rect, {bool onlyShows = false}) {
    final cover = rect == null ? null : (rect: rect, onlyShows: onlyShows);
    if (_rects[owner] == cover) return;
    if (cover == null) {
      _rects.remove(owner);
    } else {
      _rects[owner] = cover;
    }
    _changed();
  }

  /// Covers change during builds and route pushes: listeners hear it once,
  /// after the frame.
  void _changed() {
    if (_notifying) return;
    _notifying = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _notifying = false;
      // The app may have gone in the frame that changed a cover.
      if (!_disposed) notifyListeners();
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

final webAreaCoversProvider = Provider<WebAreaCovers>((ref) {
  final covers = WebAreaCovers();
  ref.onDispose(covers.dispose);
  return covers;
});

/// The covers of the app around [context]; null outside the app (a widget
/// shown on its own), where nothing is covered.
WebAreaCovers? _coversOf(BuildContext context) {
  try {
    return ProviderScope.containerOf(
      context,
      listen: false,
    ).read(webAreaCoversProvider);
  } on StateError {
    return null;
  }
}

/// Tells [WebAreaCovers] which routes are open on the app's navigator.
class WebAreaCoverObserver extends NavigatorObserver {
  WebAreaCoverObserver(this.covers);

  final WebAreaCovers covers;

  @override
  void didPush(Route<Object?> route, Route<Object?>? previousRoute) =>
      covers._addRoute(route);

  @override
  void didPop(Route<Object?> route, Route<Object?>? previousRoute) =>
      covers._removeRoute(route);

  @override
  void didRemove(Route<Object?> route, Route<Object?>? previousRoute) =>
      covers._removeRoute(route);

  @override
  void didReplace({Route<Object?>? newRoute, Route<Object?>? oldRoute}) {
    covers._removeRoute(oldRoute);
    if (newRoute != null) covers._addRoute(newRoute);
  }
}

/// Something Flutter draws over the app outside a route (a toast, a hover
/// bar, a drawer): plugin pages under it hide while it's there.
class WebAreaCover extends StatefulWidget {
  const WebAreaCover({
    super.key,
    this.inflate = 0,
    this.onlyShows = false,
    this.enabled = true,
    required this.child,
  });

  /// Off, nothing is covered: a control that is there but out of sight (the
  /// voice dock hidden) leaves the page under it alone.
  final bool enabled;

  /// How far past [child] it covers: a shadow's reach.
  final double inflate;

  /// It never wants the keyboard (a toast, a tooltip, a hover bar): a page
  /// drawn inside Flutter keeps its input under it.
  final bool onlyShows;
  final Widget child;

  @override
  State<WebAreaCover> createState() => _WebAreaCoverState();
}

class _WebAreaCoverState extends State<WebAreaCover> {
  WebAreaCovers? _covers;

  @override
  void initState() {
    super.initState();
    _covers = _coversOf(context);
    if (_covers != null) _watch();
  }

  /// It may move without rebuilding (a hover bar follows its message).
  void _watch() {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final box = context.findRenderObject();
      if (box is RenderBox && box.hasSize && box.attached) {
        _covers?.setCover(
          this,
          widget.enabled
              ? (box.localToGlobal(Offset.zero) & box.size).inflate(
                  widget.inflate,
                )
              : null,
          onlyShows: widget.onlyShows,
        );
      }
      _watch();
    });
  }

  @override
  void dispose() {
    _covers?.setCover(this, null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// A [WebArea] that hides its page while anything covers it.
class CoverableWebArea extends StatefulWidget {
  const CoverableWebArea({
    super.key,
    required this.controller,
    this.topRadius = 0,
    this.bottomRadius = 0,
    this.interactive = true,
    this.placeholder,
  });

  final WebAreaController controller;

  /// As [WebArea]'s.
  final double topRadius;
  final double bottomRadius;
  final bool interactive;
  final Widget? placeholder;

  @override
  State<CoverableWebArea> createState() => _CoverableWebAreaState();
}

class _CoverableWebAreaState extends State<CoverableWebArea> {
  WebAreaCovers? _covers;
  bool _covered = false;
  bool _popupOpen = false;

  @override
  void initState() {
    super.initState();
    _covers = _coversOf(context)?..addListener(_check);
    _watch();
  }

  void _watch() {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _check();
      _watch();
    });
  }

  void _check() {
    if (!mounted) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize || !box.attached) return;
    final covered =
        _covers?.covers(
          box.localToGlobal(Offset.zero) & box.size,
          drawnInside: widget.controller.surface.value is WebAreaTexture,
        ) ??
        false;
    final popupOpen = _covers?.popupOpen ?? false;
    if (covered != _covered || popupOpen != _popupOpen) {
      setState(() {
        _covered = covered;
        _popupOpen = popupOpen;
      });
    }
  }

  @override
  void dispose() {
    _covers?.removeListener(_check);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => WebArea(
    controller: widget.controller,
    covered: _covered,
    topRadius: widget.topRadius,
    bottomRadius: widget.bottomRadius,
    interactive: widget.interactive && !_popupOpen,
    placeholder: widget.placeholder,
  );
}
