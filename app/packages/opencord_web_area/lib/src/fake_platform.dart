import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'platform.dart';

/// One area the fake made.
class FakeWebArea {
  FakeWebArea(this.area, this.config, this.host, this.shortcuts);

  final int area;
  final WebAreaConfig config;
  final WebAreaHost host;
  List<SingleActivator> shortcuts;
  Rect? frame;

  /// The part of [frame] that shows; the whole frame when nothing cuts it.
  Rect? clip;
  bool visible = false;
  double topRadius = 0;
  double bottomRadius = 0;
  bool interactive = true;
  final posted = <String>[];
  bool disposed = false;
}

/// Web areas without a system web view, for tests: it records each call
/// and lets a test act as the page.
class FakeWebAreaPlatform extends WebAreaPlatform {
  FakeWebAreaPlatform({this.unavailable});

  /// When set, every `create` fails this way.
  WebAreaAvailability? unavailable;

  /// Each call, like `create:1`, `setFrame:1:0,0,200,100:visible`,
  /// `post:1:{...}`, `dispose:1`.
  final calls = <String>[];
  final areas = <int, FakeWebArea>{};

  /// What [snapshot] gives back, as a PNG; a test sets it, and may set
  /// [snapshotDelay] to make it late.
  Uint8List? picture;

  /// A picture in another form, as Linux sends it; when set, it's what
  /// [snapshot] gives instead of [picture].
  WebAreaPixels? pixels;
  Duration snapshotDelay = Duration.zero;

  /// What [takeNote] gives back; a test sets it, and may set [noteDelay]
  /// to make it late.
  WebAreaNote? note;
  Duration noteDelay = Duration.zero;

  /// When set, the calls on an area (`setFrame`, `post`, `reload`, `focus`,
  /// `blur`, `snapshot`, `takeNote`, `setShortcuts`) fail with it after
  /// they're recorded, as a native part does for an area it already
  /// dropped.
  PlatformException? failWith;

  /// When set, [snapshot] alone fails with it.
  PlatformException? snapshotFailWith;

  void _fail() {
    if (failWith case final error?) throw error;
  }

  /// Bytes per storage id, for [sizeOf]; a storage not here is null.
  final storageSizes = <String, int>{};

  FakeWebArea _area(int area) =>
      areas[area] ?? (throw StateError('no area $area'));

  /// What [create] answers.
  WebAreaSurface surface = const WebAreaFloating();

  /// What [insideStatus] answers. (Not `insideStatus` itself: that name is
  /// the method's.)
  WebAreaInsideStatus insideAnswer = const WebAreaInsideStatus(
    available: false,
  );

  /// Awaited by [insideStatus] before it answers, so a test can hold the
  /// question open.
  Future<void> Function()? onInsideStatus;

  @override
  Future<WebAreaInsideStatus> insideStatus() async {
    await onInsideStatus?.call();
    return insideAnswer;
  }

  @override
  Future<WebAreaSurface> create(
    int area,
    WebAreaConfig config,
    List<SingleActivator> shortcuts,
    WebAreaHost host,
  ) async {
    calls.add('create:$area');
    if (unavailable case final why?) throw WebAreaUnavailable(why);
    areas[area] = FakeWebArea(area, config, host, shortcuts);
    return surface;
  }

  /// Each pointer event, like `mouse:down:20,30:1` (kind, phase, position,
  /// buttons, and a scroll's or pan's delta).
  final pointers = <String>[];

  @override
  Future<void> pointer(int area, WebAreaPointer event) async {
    String xy(Offset o) => '${o.dx.round()},${o.dy.round()}';
    pointers.add(
      '${event.kind.name}:${event.phase.name}:${xy(event.position)}:'
      '${event.buttons}'
      '${switch (event.phase) {
        WebAreaPointerPhase.scroll || WebAreaPointerPhase.pan => ':${xy(event.scrollDelta)}',
        _ => '',
      }}',
    );
    _fail();
    _area(area);
  }

  /// The files dropped on pages, as `x,y:path,path`.
  final drops = <String>[];

  @override
  Future<void> drop(int area, Offset position, List<String> paths) async {
    drops.add(
      '${position.dx.round()},${position.dy.round()}:${paths.join(',')}',
    );
    _fail();
    _area(area);
  }

  @override
  Future<void> setInteractive(int area, bool interactive) async {
    calls.add('setInteractive:$area:$interactive');
    _fail();
    _area(area).interactive = interactive;
  }

  @override
  Future<void> setFrame(
    int area,
    Rect frame, {
    required bool visible,
    Rect? clip,
    double topRadius = 0,
    double bottomRadius = 0,
    bool interactive = true,
  }) async {
    final fake = _area(area)
      ..frame = frame
      ..clip = clip ?? frame
      ..visible = visible
      ..topRadius = topRadius
      ..bottomRadius = bottomRadius
      ..interactive = interactive;
    String rect(Rect r) =>
        '${r.left.round()},${r.top.round()},'
        '${r.width.round()},${r.height.round()}';
    calls.add(
      'setFrame:$area:${rect(frame)}:'
      '${visible ? 'visible' : 'hidden'}'
      '${clip == null || clip == frame ? '' : ':clip=${rect(clip)}'}'
      '${bottomRadius == 0 ? '' : ':radius=${bottomRadius.round()}'}'
      '${topRadius == 0 ? '' : ':top=${topRadius.round()}'}'
      '${interactive ? '' : ':passive'}',
    );
    _fail();
    assert(!fake.disposed);
  }

  @override
  Future<void> post(int area, String json) async {
    calls.add('post:$area:$json');
    _fail();
    _area(area).posted.add(json);
  }

  @override
  Future<void> reload(int area) async {
    calls.add('reload:$area');
    _fail();
  }

  @override
  Future<void> focus(int area) async {
    calls.add('focus:$area');
    _fail();
  }

  /// The areas [blur] was asked for, in order.
  final blurs = <int>[];

  @override
  Future<void> blur(int area) async {
    blurs.add(area);
    _fail();
  }

  @override
  Future<WebAreaPixels?> snapshot(int area) async {
    calls.add('snapshot:$area');
    _fail();
    if (snapshotFailWith case final error?) throw error;
    if (snapshotDelay > Duration.zero) await Future.delayed(snapshotDelay);
    if (pixels case final pixels?) return pixels;
    final png = picture;
    if (png == null) return null;
    return WebAreaPixels(
      bytes: png,
      width: 0,
      height: 0,
      stride: 0,
      format: WebAreaPixelFormat.png,
    );
  }

  @override
  Future<WebAreaNote?> takeNote(int area) async {
    calls.add('takeNote:$area');
    _fail();
    if (noteDelay > Duration.zero) await Future.delayed(noteDelay);
    return note;
  }

  @override
  Future<void> setShortcuts(int area, List<SingleActivator> shortcuts) async {
    calls.add('setShortcuts:$area:${shortcuts.length}');
    _fail();
    _area(area).shortcuts = shortcuts;
  }

  @override
  Future<void> dispose(int area) async {
    calls.add('dispose:$area');
    // A destroyed view shows nothing.
    _area(area)
      ..disposed = true
      ..visible = false;
  }

  @override
  Future<int?> sizeOf(String storageId) async {
    calls.add('storageSize:$storageId');
    return storageSizes[storageId];
  }

  /// Awaited by [clear] before it empties the storage, so a test can hold
  /// a clear half done.
  Future<void> Function(String storageId)? onClear;

  @override
  Future<void> clear(String storageId) async {
    calls.add('clearStorage:$storageId');
    await onClear?.call(storageId);
    storageSizes.remove(storageId);
  }

  // As the page ---------------------------------------------------------

  /// The compositor shows these popups over a texture page.
  void showPopups(int area, List<WebAreaPopup> popups) =>
      _area(area).host.popups(popups);

  /// The page sends a bridge message.
  void deliver(int area, String json, {int? sincePressMs}) =>
      _area(area).host.message(json, sincePressMs);

  /// The page finished loading.
  void load(int area) => _area(area).host.loaded();

  /// The page failed to load.
  void fail(int area, String message) => _area(area).host.loadFailed(message);

  void pressShortcut(int area, int index) => _area(area).host.shortcut(index);

  Future<({bool ok, String? text})> askDialog(
    int area,
    String kind,
    String message, {
    String? defaultText,
  }) => _area(area).host.dialog(kind, message, defaultText);

  Future<List<String>> chooseFiles(
    int area, {
    List<String> accept = const [],
    bool multiple = false,
  }) => _area(area).host.chooseFiles(accept, multiple);

  void clickLink(int area, String url, int? sincePressMs) =>
      _area(area).host.openLink(url, sincePressMs);

  /// The page asks for [url]; served by the area's [WebAreaFiles].
  Future<WebAreaResponse> fetch(int area, String url) =>
      _area(area).host.fetch(url);
}
