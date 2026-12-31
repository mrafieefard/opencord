import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:opencord/core/logs/app_log.dart';
import 'package:opencord/core/model/attachment.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord_web_area/opencord_web_area.dart';

/// What plugin pages run on: the native web views, where uploads wait,
/// and the app's file picker. Set at start; tests give a fake.
@immutable
class WebAppsEnvironment {
  const WebAppsEnvironment({
    required this.platform,
    required this.uploadsDir,
    required this.pickFiles,
  });

  final WebAreaPlatform platform;

  /// `<data>/plugins/uploads`: a page's upload is written here before the
  /// core sends it, and deleted after.
  final String uploadsDir;

  /// Opens the app's file picker; empty when nothing was picked.
  final Future<List<String>> Function({
    required bool multiple,
    required List<String> accept,
  })
  pickFiles;
}

final webAppsEnvironmentProvider = Provider<WebAppsEnvironment>(
  (ref) => throw StateError('The web apps environment is not set'),
);

/// Where a plugin view opens: a plugin channel, or an activity session in a
/// call (plugins M3, §15).
@immutable
sealed class ViewPlaceRef {
  const ViewPlaceRef();

  String get server;
}

/// A plugin channel's view.
final class ChannelPlace extends ViewPlaceRef {
  const ChannelPlace(this.server, this.channel);

  @override
  final String server;
  final int channel;

  @override
  bool operator ==(Object other) =>
      other is ChannelPlace &&
      other.server == server &&
      other.channel == channel;

  @override
  int get hashCode => Object.hash(ChannelPlace, server, channel);

  @override
  String toString() => 'ChannelPlace($server, $channel)';
}

/// An activity session's view. Equal by server and session id only: the
/// session's viewers change while its view is open, and that's still the
/// same place.
final class ActivityPlace extends ViewPlaceRef {
  const ActivityPlace(this.server, this.session);

  @override
  final String server;
  final ActivitySession session;

  @override
  bool operator ==(Object other) =>
      other is ActivityPlace &&
      other.server == server &&
      other.session.id == session.id;

  @override
  int get hashCode => Object.hash(ActivityPlace, server, session.id);

  @override
  String toString() => 'ActivityPlace($server, ${session.id})';
}

/// Where a plugin view is.
sealed class PluginViewState {
  const PluginViewState();
}

/// Opening, or the page is still loading.
final class PluginViewLoading extends PluginViewState {
  const PluginViewLoading();
}

/// The page loaded.
final class PluginViewOpen extends PluginViewState {
  const PluginViewOpen(this.controller, this.viewId);
  final WebAreaController controller;
  final String viewId;
}

/// This device hasn't agreed to opening the plugin's screen.
final class PluginViewNeedsAgreement extends PluginViewState {
  const PluginViewNeedsAgreement(this.info);
  final WebAppInfo info;
}

/// The viewer said no to the plugin's screen.
final class PluginViewDeclined extends PluginViewState {
  const PluginViewDeclined(this.info);
  final WebAppInfo info;
}

/// The plugin still uses the API this app no longer shows.
final class PluginViewNeedsUpdate extends PluginViewState {
  const PluginViewNeedsUpdate();
}

/// The plugin's API is newer than this app knows.
final class PluginViewTooOld extends PluginViewState {
  const PluginViewTooOld();
}

/// A plugin without a page.
final class PluginViewNoScreen extends PluginViewState {
  const PluginViewNoScreen();
}

final class PluginViewError extends PluginViewState {
  const PluginViewError(this.message, {this.details, this.hint});
  final String message;

  /// A way round it, shown to everyone.
  final String? hint;

  /// Shown to those who manage plugins.
  final String? details;
}

/// The server closed the view, for [reason].
final class PluginViewClosed extends PluginViewState {
  const PluginViewClosed(this.reason);
  final String reason;
}

final class PluginViewWebkitMissing extends PluginViewState {
  const PluginViewWebkitMissing();
}

final class PluginViewWebview2Missing extends PluginViewState {
  const PluginViewWebview2Missing();
}

/// Something a page asked for that needs the person: shown one at a time
/// across the app, by an area that can be seen.
sealed class PluginPrompt {
  const PluginPrompt();
}

/// `alert`, `confirm` or `prompt`.
final class PluginDialogPrompt extends PluginPrompt {
  const PluginDialogPrompt(this.request);
  final WebAreaDialogRequest request;
}

/// `opencord.readClipboard()` after a press.
final class PluginClipboardPrompt extends PluginPrompt {
  const PluginClipboardPrompt(this.id);
  final Object? id;
}

/// The plugin's screen needs the person's agreement before it first opens
/// (the popup).
final class PluginAgreementPrompt extends PluginPrompt {
  const PluginAgreementPrompt(this.info);
  final WebAppInfo info;
}

/// A link the page opened after a press.
final class PluginLinkPrompt extends PluginPrompt {
  const PluginLinkPrompt(this.url);
  final String url;
}

/// A page may only open a link or read the clipboard this soon after a
/// press inside it.
const pluginPressWindowMs = 1000;

/// A page that hasn't loaded by then says so.
const pluginLoadWait = Duration(seconds: 15);

/// The views one session may hold open on a server (the server's
/// `VIEWS_PER_SESSION`); past it, a hidden kept page is offloaded first.
const pluginViewsPerSession = 4;

/// The biggest page note the core keeps (its `NOTE_MAX_BYTES`); a bigger
/// one is never sent.
const pluginNoteMaxBytes = 3 * 1024 * 1024;

/// The most bytes of note pictures kept in memory in all.
const pluginNotePicturesMaxBytes = 64 * 1024 * 1024;

/// One plugin view: its state, its page, and what the page asked for.
class PluginViewController extends ChangeNotifier {
  PluginViewController({
    required this.place,
    required this.pluginId,
    required this.pluginName,
    required this._repository,
    required this._environment,
    required this._uploadLimit,
    required this._registry,
  });

  final ViewPlaceRef place;
  final String pluginId;
  final String pluginName;
  final OpencordRepository _repository;
  final WebAppsEnvironment Function() _environment;
  final int Function() _uploadLimit;
  final PluginViewRegistry _registry;

  PluginViewState get state => _state;
  PluginViewState _state = const PluginViewLoading();

  /// The page, from the open on; null before and when it can't open.
  WebAreaController? get web => _web;
  WebAreaController? _web;

  String? get viewId => _viewId;
  String? _viewId;

  /// Whether this viewer sees page errors (the error strip).
  bool get showErrors => _showErrors;
  bool _showErrors = false;

  /// The page's last error, for the strip.
  String? get pageError => _pageError;
  String? _pageError;

  /// Whether the page asked to fill the screen.
  ValueListenable<bool> get pageFullscreen => _pageFullscreen;
  final _pageFullscreen = ValueNotifier(false);

  bool get dialogsAllowed => _dialogsAllowed;
  bool _dialogsAllowed = true;

  bool get isDisposed => _disposed;
  bool _disposed = false;

  final _theme = Completer<Map<String, Object?>>();

  /// Counts the opens: an open that a close or a reopen overtook stops at
  /// its next step.
  int _gen = 0;

  /// The page's storage, once it opened.
  String? get storageId => _storageId;
  String? _storageId;
  String? _themeSent;
  bool _loaded = false;
  Timer? _loadTimer;
  final _subscriptions = <StreamSubscription<Object?>>[];
  StreamSubscription<ViewOutput>? _outputs;
  final _prompts = <PluginPrompt>[];

  /// Server outputs that came before the open answered, or before the page
  /// loaded and could hear them.
  final _early = <ViewOutput>[];
  final _beforeLoad = <String>[];
  _Upload? _upload;

  /// An upload is on its way from here to the server.
  bool _sending = false;

  /// Counts the pages this view has had: an answer meant for an earlier one
  /// must not reach the next, which numbers its requests from 1 again.
  int _page = 0;

  /// Whether an area shows this view now (smooth plugin pages design §9).
  /// Each area that attaches sets it true and false again as it goes, so
  /// two areas on one view count as two. Shown again with no page (it was
  /// offloaded), the view opens again, from its note.
  bool get shown => _shownBy > 0;
  set shown(bool value) {
    final was = shown;
    _shownBy = value ? _shownBy + 1 : (_shownBy > 0 ? _shownBy - 1 : 0);
    if (was == shown) return;
    _shownAt = ++_shownClock;
    if (shown) {
      // Shown again while its note is taken: it opens once that's done.
      if (_offloading) _shownDuringOffload = true;
      // Not while an area builds: opening notifies.
      scheduleMicrotask(() => unawaited(wake()));
    } else if (kept && !_offloading) {
      unawaited(takeNoteNow());
    }
  }

  int _shownBy = 0;

  /// When this view was last shown or hidden, as a count that only grows:
  /// the server's limit offloads the hidden page with the smallest.
  int get shownAt => _shownAt;
  int _shownAt = 0;
  static int _shownClock = 0;

  /// Whether a tab keeps this view while nothing shows it: such a page gets
  /// a note each time it goes hidden.
  bool kept = false;

  /// The picture taken with the note the page is loading from, shown until
  /// it has loaded; null otherwise.
  WebAreaPixels? get restorePicture => _restoring ? _restorePicture : null;
  WebAreaPixels? _restorePicture;

  /// The page is loading from a note: if that fails, it starts fresh once.
  bool _restoring = false;

  bool _offloading = false;
  bool _shownDuringOffload = false;
  bool _waking = false;

  /// Opens running now; an open a newer one overtook still counts until it
  /// stops.
  int _opening = 0;

  /// Where this view's note is kept: its channel. Activities keep none.
  String? get _notePlace => switch (place) {
    ChannelPlace(:final channel) => 'channel:$channel',
    ActivityPlace() => null,
  };

  /// Takes the page's note and keeps it, while the page stays alive: null
  /// when there's no loaded page, no note came, or it couldn't be kept (an
  /// older note is dropped then, so it can't load instead).
  Future<WebAreaNote?> takeNoteNow() async {
    final web = _web;
    final viewId = _viewId;
    final notePlace = _notePlace;
    if (_disposed || web == null || viewId == null || notePlace == null) {
      return null;
    }
    if (!_loaded) return null;
    final note = await web.takeNote();
    if (note == null) return null;
    final json = jsonEncode(note.toJson());
    // Told here, not by the core's refusal: it refuses a closed view the
    // same way. The page has moved on from the older note, so it goes.
    if (utf8.encode(json).length > pluginNoteMaxBytes) {
      appLog('a page note is too big to keep', name: 'views');
      await dropNote();
      return null;
    }
    try {
      await _repository.saveWebNote(viewId, notePlace, json);
    } on RepoException catch (error) {
      // The view went meanwhile: the older note is still the best there is.
      appLog('keeping a page note failed: $error', name: 'views');
      return null;
    }
    // A newer note than whatever a Reload or a refused note dropped.
    _registry._fresh.remove(place);
    _registry._keepPicture(place, pluginId, note.picture);
    return note;
  }

  /// Takes the page's note, then closes the page and the view; the
  /// controller stays, and opens again from the note when it's shown or
  /// wanted again ([wake]). A second caller gets the offload that runs.
  Future<void> offload() {
    if (_disposed) return Future.value();
    return _offloadRun ??= _offloadNow().whenComplete(() => _offloadRun = null);
  }

  Future<void>? _offloadRun;

  Future<void> _offloadNow() async {
    _offloading = true;
    _shownDuringOffload = false;
    try {
      try {
        await takeNoteNow();
      } on Object catch (error) {
        // A note is a bonus: the page closes whatever became of it.
        appLog('taking a page note failed: $error', name: 'views');
      }
      await shutDown(const PluginViewLoading());
    } finally {
      _offloading = false;
    }
    // Not merely still shown: the area that showed it may not have
    // rebuilt yet since its tab moved on.
    if (_shownDuringOffload && shown) unawaited(wake());
  }

  /// Opens the view again if it has no page and nothing is opening it: an
  /// offloaded page shown or wanted again. Does nothing otherwise, so two
  /// callers open it once.
  Future<void> wake() async {
    if (_disposed || _offloading || _waking || _opening > 0) return;
    if (_web != null || _viewId != null || _lastTheme == null) return;
    if (_state is! PluginViewLoading) return;
    _waking = true;
    try {
      await reopen();
    } finally {
      _waking = false;
    }
  }

  /// Forgets the page's note: the next open of this place starts fresh,
  /// also from a controller made after this one (Reload).
  Future<void> dropNote() async {
    _registry._pictures.remove(place);
    final notePlace = _notePlace;
    if (notePlace == null) return;
    _registry._fresh.add(place);
    if (_storageId case final storageId?) {
      await _dropStored(storageId, notePlace);
    }
  }

  Future<void> _dropStored(String storageId, String notePlace) async {
    try {
      await _repository.dropWebNote(storageId, notePlace);
    } on RepoException catch (error) {
      appLog('dropping a page note failed: $error', name: 'views');
    }
  }

  /// The note to load the page from, if one is kept for it.
  Future<WebAreaNote?> _loadNote(ViewOpenWeb opened) async {
    final notePlace = _notePlace;
    if (notePlace == null) return null;
    if (_registry._fresh.remove(place)) {
      await _dropStored(opened.storageId, notePlace);
      return null;
    }
    final String? json;
    try {
      json = await _repository.loadWebNote(opened.viewId, notePlace);
    } on RepoException catch (error) {
      appLog('loading a page note failed: $error', name: 'views');
      return null;
    }
    if (json == null) return null;
    try {
      if (jsonDecode(json) case final Map<String, Object?> map) {
        return WebAreaNote.fromJson(map);
      }
    } on FormatException catch (error) {
      appLog('a page note is broken: $error', name: 'views');
    }
    await _dropStored(opened.storageId, notePlace);
    return null;
  }

  /// The page didn't load from its note: the note goes, and the page
  /// starts fresh, once (with no note, a second failure is an error).
  Future<void> _startFresh() async {
    _restoring = false;
    await dropNote();
    if (_disposed) return;
    await reopen();
  }

  /// One of each may wait for the person at a time, however often a page
  /// asks.
  bool _clipboardAsked = false;
  bool _linkAsked = false;
  bool _picking = false;

  void _set(PluginViewState state) {
    if (_disposed) return;
    _state = state;
    notifyListeners();
  }

  /// The page's theme: the first one opens the view; later ones go to the
  /// page once it has loaded. Never notifies, so an area may call it while
  /// it builds.
  void setTheme(Map<String, Object?> theme) {
    if (!_theme.isCompleted) {
      _theme.complete(theme);
      unawaited(_open(theme));
      return;
    }
    _postTheme(theme);
  }

  Map<String, Object?>? _lastTheme;

  void _postTheme(Map<String, Object?> theme) {
    _lastTheme = theme;
    if (!_loaded) return;
    final json = jsonEncode({'t': 'theme', ...theme});
    if (json == _themeSent) return;
    _themeSent = json;
    _post(json);
  }

  void _post(String json) {
    final web = _web;
    if (web == null || _disposed) return;
    web.post(json);
  }

  Future<void> _open(Map<String, Object?> theme) async {
    _opening++;
    try {
      await _openNow(theme);
    } finally {
      _opening--;
    }
  }

  Future<void> _openNow(Map<String, Object?> theme) async {
    final gen = _gen;
    _lastTheme = theme;
    // Its storage may be being cleared: the engines can't empty storage in
    // use, so nothing opens on it until that's done.
    await _registry.whenOpenAllowed(place.server, pluginId);
    if (_disposed || gen != _gen) return;
    if (place is ChannelPlace) {
      await _registry.makeRoom(place.server, this);
      if (_disposed || gen != _gen) return;
    }
    _outputs = _repository.viewOutputs.listen((output) {
      if (_viewId == null) {
        _early.add(output);
      } else if (output.viewId == _viewId) {
        _fromServer(output.json);
      }
    });
    try {
      final opened = await switch (place) {
        ChannelPlace(:final server, :final channel) => _repository.openView(
          server,
          channel,
        ),
        ActivityPlace(:final server, :final session) =>
          _repository.openActivityView(server, session),
      };
      if (_disposed || gen != _gen) {
        if (_openedId(opened) case final id?) _close(id);
        return;
      }
      switch (opened) {
        case ViewOpenNeedsAgreement(:final info):
          // No view: nothing of the server's is for this area. The popup
          // asks once the area can be seen.
          _stopListening();
          _set(PluginViewNeedsAgreement(info));
          _ask(PluginAgreementPrompt(info));
        case ViewOpenTooOld(:final viewId):
          _viewId = viewId;
          _early.clear();
          _set(const PluginViewTooOld());
        case ViewOpenNeedsUpdate(:final viewId):
          _viewId = viewId;
          _early.clear();
          _set(const PluginViewNeedsUpdate());
        case ViewOpenNoScreen(:final viewId):
          _viewId = viewId;
          _early.clear();
          _set(const PluginViewNoScreen());
        case final ViewOpenWeb web:
          await _start(web, theme, gen);
      }
    } on RepoException catch (error) {
      appLog('open view failed: $error', name: 'views');
      if (gen != _gen) return;
      if (_viewId == null) _stopListening();
      _set(PluginViewError('This plugin hit an error', details: error.message));
    } on StateError catch (error) {
      // No web views on this device (the environment isn't set).
      appLog('open view failed: $error', name: 'views');
      if (gen != _gen) return;
      if (_viewId == null) _stopListening();
      _set(PluginViewError('This plugin hit an error', details: '$error'));
    }
  }

  /// Nothing is loading, open or waiting to be agreed to: the view failed,
  /// was closed or was refused.
  bool get hasNoPage => switch (state) {
    PluginViewLoading() ||
    PluginViewOpen() ||
    PluginViewNeedsAgreement() => false,
    _ => true,
  };

  /// Closes the view and its page and shows [then], as for a removed
  /// agreement or cleared storage. Done once the page is gone and the view
  /// closed: only then may its storage be emptied.
  Future<void> shutDown(PluginViewState then) async {
    if (_disposed) return;
    _gen++;
    _loadTimer?.cancel();
    _loaded = false;
    _themeSent = null;
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
    _stopListening();
    _beforeLoad.clear();
    _prompts.clear();
    _upload?.discard();
    _upload = null;
    _page++;
    _clipboardAsked = false;
    _linkAsked = false;
    _pageError = null;
    _pageFullscreen.value = false;
    _restoring = false;
    final web = _web;
    _web = null;
    if (web != null) {
      web.availability.removeListener(_availabilityChanged);
      await web.dispose();
    }
    if (_viewId case final viewId?) {
      _viewId = null;
      try {
        await _repository.closeView(viewId);
      } on RepoException catch (error) {
        appLog('close view failed: $error', name: 'views');
      }
    }
    _set(then);
  }

  /// Opens the view again: after the person agreed, or pressed Review.
  /// Counts as an open from its start, so [wake] can't start another while
  /// this one closes the old page.
  Future<void> reopen() async {
    _opening++;
    try {
      await shutDown(const PluginViewLoading());
      final theme = _lastTheme;
      if (_disposed || theme == null) return;
      await _open(theme);
    } finally {
      _opening--;
    }
  }

  /// The person agreed to [info]'s screen: every view of this plugin on
  /// this server that waited for it opens.
  Future<void> agree(WebAppInfo info) async {
    try {
      await _repository.agreeToWebsites(place.server, pluginId);
    } on RepoException catch (error) {
      appLog('agreeing to a screen failed: $error', name: 'views');
      _set(PluginViewError('This plugin hit an error', details: error.message));
      return;
    }
    await _registry.reopenWaiting(place.server, pluginId);
  }

  /// The person said no: nothing loads, and Review asks again.
  void decline(WebAppInfo info) => _set(PluginViewDeclined(info));

  /// With no view id to match, every view's output would be held here.
  void _stopListening() {
    unawaited(_outputs?.cancel());
    _outputs = null;
    _early.clear();
  }

  static String? _openedId(ViewOpen opened) => switch (opened) {
    ViewOpenWeb(:final viewId) ||
    ViewOpenTooOld(:final viewId) ||
    ViewOpenNeedsUpdate(:final viewId) ||
    ViewOpenNoScreen(:final viewId) => viewId,
    ViewOpenNeedsAgreement() => null,
  };

  Future<void> _start(
    ViewOpenWeb opened,
    Map<String, Object?> theme,
    int gen,
  ) async {
    _viewId = opened.viewId;
    _storageId = opened.storageId;
    _showErrors = opened.showErrors;
    if (opened.entryUrl.isEmpty) {
      _set(const PluginViewNoScreen());
      return;
    }
    final environment = _environment();
    var restore = await _loadNote(opened);
    if (_disposed || gen != _gen) return;
    var initScript = await _initScript(opened.viewId, theme, restore?.session);
    if (initScript == null && restore?.session != null) {
      // The core refuses a session it can't read (half a surrogate pair, as
      // JSON.stringify writes a cut emoji) just as it refuses a closed
      // view: asked without it, an open view answers, and the page starts
      // fresh, its note dropped.
      if (_disposed || gen != _gen) return;
      initScript = await _initScript(opened.viewId, theme, null);
      if (initScript != null) {
        appLog('a page note was refused: the page starts fresh', name: 'views');
        restore = null;
        await dropNote();
      }
    }
    if (_disposed || gen != _gen) return;
    if (initScript == null) {
      // The core no longer has the view: it was closed meanwhile.
      await shutDown(const PluginViewClosed('closed'));
      return;
    }
    _dialogsAllowed = await _loadDialogsAllowed();
    if (_disposed || gen != _gen) return;
    final web = WebAreaController(
      WebAreaConfig(
        storageId: opened.storageId,
        origin: opened.origin,
        entryUrl: opened.entryUrl,
        initScript: initScript,
        devTools: opened.dev,
        files: _ViewFiles(_repository, opened.viewId),
        restore: restore,
      ),
      platform: environment.platform,
    );
    _web = web;
    _restoring = restore != null;
    _restorePicture = restore == null
        ? null
        : _registry._pictures[place]?.pixels;
    web.availability.addListener(_availabilityChanged);
    _subscriptions
      ..add(web.events.listen(_event))
      ..add(web.messagesWithPress.listen(_fromPage));
    final early = [..._early];
    _early.clear();
    for (final output in early) {
      if (output.viewId == opened.viewId) _fromServer(output.json);
    }
    // The server closed the view before its page was up.
    if (gen != _gen) return;
    _loadTimer = Timer(pluginLoadWait, () {
      if (_loaded) return;
      if (_restoring) {
        unawaited(_startFresh());
      } else {
        _set(const PluginViewError('This plugin is taking too long'));
      }
    });
    notifyListeners();
  }

  /// The page's start script from the core, with the noted [session] if
  /// there is one; null if the core refused it.
  Future<String?> _initScript(
    String viewId,
    Map<String, Object?> theme,
    String? session,
  ) async {
    final start = jsonEncode({
      'theme': theme,
      'fileInputs': _engineChoosesFiles ? 'engine' : 'bridge',
      // The page's sessionStorage, written back before its scripts run.
      'session': ?session,
    });
    try {
      return await _repository.webAppInitScript(viewId, start);
    } on RepoException catch (error) {
      appLog('the page start was refused: $error', name: 'views');
      return null;
    }
  }

  /// Linux and macOS have a file chooser hook; elsewhere the bridge turns
  /// file inputs into `pick_files`.
  static bool get _engineChoosesFiles =>
      defaultTargetPlatform == TargetPlatform.linux ||
      defaultTargetPlatform == TargetPlatform.macOS;

  Future<bool> _loadDialogsAllowed() async {
    try {
      final settings = await _repository.pluginSettings();
      for (final setting in settings) {
        if (setting.server == place.server && setting.pluginId == pluginId) {
          return setting.dialogsAllowed;
        }
      }
    } on RepoException catch (error) {
      appLog('plugin settings failed: $error', name: 'views');
    }
    return true;
  }

  void _availabilityChanged() {
    switch (_web?.availability.value) {
      case WebAreaAvailability.webkitMissing:
        _loadTimer?.cancel();
        _set(const PluginViewWebkitMissing());
      case WebAreaAvailability.webview2Missing:
        _loadTimer?.cancel();
        _set(const PluginViewWebview2Missing());
      case WebAreaAvailability.failed:
        _loadTimer?.cancel();
        _set(
          const PluginViewError(
            'This plugin hit an error',
            details: "Its web view couldn't start.",
          ),
        );
      case WebAreaAvailability.checking || WebAreaAvailability.ready || null:
        break;
    }
  }

  void _event(WebAreaEvent event) {
    switch (event) {
      case WebAreaLoaded():
        _loadTimer?.cancel();
        _restoring = false;
        _restorePicture = null;
        // A second load: the page reloaded itself.
        if (_loaded) _pageReplaced();
        _loaded = true;
        if (_state is! PluginViewClosed) {
          _set(PluginViewOpen(_web!, _viewId!));
        }
        if (_lastTheme case final theme?) _postTheme(theme);
        _beforeLoad.forEach(_post);
        _beforeLoad.clear();
      case WebAreaLoadFailed(:final message):
        _loadTimer?.cancel();
        if (_restoring) {
          appLog(
            'a page failed to load from its note: $message',
            name: 'views',
          );
          unawaited(_startFresh());
          return;
        }
        _set(
          PluginViewError(
            'This plugin hit an error',
            details: message,
            hint: _insideHint(message),
          ),
        );
      case WebAreaGone():
        _loadTimer?.cancel();
        _set(
          PluginViewError(
            'This plugin hit an error',
            details: 'Its page stopped.',
            hint: _insideHint(),
          ),
        );
      case WebAreaNavigationBlocked(:final url):
        appLog('a plugin page may not go to $url', name: 'views');
      case WebAreaOpenLink(:final url, :final sincePressMs):
        if (!_pressedJustNow(sincePressMs)) {
          appLog('a plugin page opened $url without a press', name: 'views');
        } else if (!_linkAsked) {
          _linkAsked = true;
          _ask(PluginLinkPrompt(url));
        }
      case WebAreaDialog(:final request):
        if (_dialogsAllowed) {
          _ask(PluginDialogPrompt(request));
        } else {
          _answerAtOnce(request);
        }
      case WebAreaChooseFiles(:final request):
        unawaited(
          _environment()
              .pickFiles(multiple: request.multiple, accept: request.accept)
              .then(request.answer, onError: (Object _) => request.answer([])),
        );
      case WebAreaFocus() || WebAreaShortcut():
        break;
    }
  }

  /// For a failed page drawn inside Flutter on Linux: turning the switch off
  /// brings back the floating page. Not for a sandbox that couldn't start,
  /// though: inside the app the same fatal error would likely crash it.
  String? _insideHint([String? message]) =>
      defaultTargetPlatform == TargetPlatform.linux &&
          _web?.surface.value is WebAreaTexture &&
          message != webAreaNoSandbox
      ? 'Turning off "Draw plugin pages inside Opencord" in Settings may help.'
      : null;

  static bool _pressedJustNow(int? sincePressMs) =>
      sincePressMs != null && sincePressMs <= pluginPressWindowMs;

  /// Dialogs turned off: as if the person pressed the safe button.
  static void _answerAtOnce(WebAreaDialogRequest request) =>
      request.answer(ok: request.kind == 'alert');

  void _ask(PluginPrompt prompt) {
    _prompts.add(prompt);
    notifyListeners();
  }

  /// A server output for this view.
  void _fromServer(String json) {
    final Object? message;
    try {
      message = jsonDecode(json);
    } on FormatException {
      return;
    }
    switch (message) {
      case {'t': 'state', 'state': 'reload'}:
        if (_web case final web?) {
          _pageReplaced();
          unawaited(web.reload());
        }
      case {'t': 'state', 'state': 'closed'}:
        final reason = (message as Map)['reason'];
        final closed = PluginViewClosed(reason is String ? reason : 'closed');
        _set(closed);
        // Nothing of a closed view goes on: its page, network and sound.
        unawaited(shutDown(closed));
      case {'t': 'event'}:
        if (_loaded) {
          _post(json);
        } else {
          _beforeLoad.add(json);
        }
      default:
        // Not for a page (a blocks batch from an old mock script).
        break;
    }
  }

  /// A bridge message from the page.
  void _fromPage(WebAreaMessage message) {
    final viewId = _viewId;
    if (viewId == null) return;
    final Map<String, Object?> body;
    try {
      body = (jsonDecode(message.json) as Map).cast<String, Object?>();
    } on Object {
      appLog('a plugin page sent a broken message', name: 'views');
      return;
    }
    switch (body['t']) {
      case 'send':
        _repository.viewInput(viewId, message.json);
      case 'error':
        _repository.viewInput(viewId, message.json);
        if (_showErrors && body['message'] is String) {
          _pageError = body['message']! as String;
          notifyListeners();
        }
      case 'upload_start' || 'upload_chunk' || 'upload_end':
        try {
          _uploadStep(viewId, body);
        } on FileSystemException catch (error) {
          appLog('saving an upload failed: $error', name: 'views');
          _abortUpload("The upload couldn't be saved.");
        }
      case 'pick_files':
        unawaited(_pick(viewId, body));
      case 'fullscreen':
        // Only a press may take the large view, as a browser's fullscreen
        // needs one; leaving it needs none.
        final on = body['on'] == true;
        if (!on || _pressedJustNow(message.sincePressMs)) {
          _pageFullscreen.value = on;
        }
      case 'read_clipboard':
        final prompt = PluginClipboardPrompt(body['id']);
        if (_clipboardAsked || !_pressedJustNow(message.sincePressMs)) {
          _answerClipboardWith(prompt, null);
        } else {
          _clipboardAsked = true;
          _ask(prompt);
        }
      default:
        appLog('a plugin page sent ${body['t']}', name: 'views');
    }
  }

  /// The page is being replaced (a reload): what the old one left half done
  /// goes, and the new one needs the theme again.
  void _pageReplaced() {
    _loaded = false;
    _themeSent = null;
    _abortUpload('The page reloaded.');
    _page++;
    _pageFullscreen.value = false;
  }

  Future<void> _pick(String viewId, Map<String, Object?> body) async {
    final id = body['id'];
    final page = _page;
    void answer(Map<String, Object?> picked) {
      if (page == _page) {
        _post(jsonEncode({'t': 'picked', 'id': id, ...picked}));
      }
    }

    if (_picking) return answer({'cancelled': true});
    _picking = true;
    final raw = body['accept'];
    try {
      final paths = await _environment().pickFiles(
        multiple: body['multiple'] == true,
        accept: [if (raw is List) ...raw.whereType<String>()],
      );
      if (paths.isEmpty) return answer({'cancelled': true});
      final files = [
        for (final path in paths) await _repository.webAppPick(viewId, path),
      ];
      answer({
        'files': [
          for (final file in files)
            {
              'token': file.token,
              'name': file.name,
              'type': file.type,
              'size': file.size,
            },
        ],
      });
    } on Object catch (error) {
      appLog('picking files failed: $error', name: 'views');
      answer({'cancelled': true});
    } finally {
      _picking = false;
    }
  }

  /// One step of the page's upload, in order: a reserved file under the
  /// uploads folder, its chunks, then the core sends it and it's deleted.
  void _uploadStep(String viewId, Map<String, Object?> body) {
    final id = body['id'];
    void refuse(String why) =>
        _post(jsonEncode({'t': 'uploaded', 'id': id, 'error': why}));
    switch (body['t']) {
      case 'upload_start':
        final size = body['size'];
        if (_upload != null || _sending) {
          refuse('Another upload is still going.');
        } else if (size is! int || size < 0) {
          refuse('The upload has no size.');
        } else if (size > _uploadLimit()) {
          refuse('The file is bigger than this server takes.');
        } else {
          try {
            _upload = _Upload.reserve(
              _environment().uploadsDir,
              id: id,
              name: body['name'] is String ? body['name']! as String : 'file',
              size: size,
            );
          } on FileSystemException catch (error) {
            appLog('reserving an upload failed: $error', name: 'views');
            refuse("The upload couldn't start.");
          }
        }
      case 'upload_chunk':
        final upload = _upload;
        if (upload == null || upload.id != id) return;
        final data = body['data'];
        final bytes = data is String ? _decode(data) : null;
        if (bytes == null ||
            bytes.length > _Upload.chunkLimit ||
            body['seq'] != upload.nextSeq) {
          _abortUpload("The upload's data was broken.");
          return;
        }
        if (upload.written + bytes.length > upload.size) {
          _abortUpload('The upload was bigger than it said.');
          return;
        }
        upload.write(bytes);
      case 'upload_end':
        final upload = _upload;
        if (upload == null || upload.id != id) return;
        upload.finish();
        _upload = null;
        _sending = true;
        unawaited(_send(viewId, upload));
    }
  }

  /// Gives the core a finished upload, and tells the page that sent it.
  Future<void> _send(String viewId, _Upload upload) async {
    final page = _page;
    Map<String, Object?> answer;
    try {
      final uploaded = await _repository.viewUpload(viewId, upload.path);
      answer = {'name': uploaded.name, 'size': uploaded.size};
    } on RepoException catch (error) {
      answer = {'error': error.message};
    } on Object catch (error) {
      appLog('sending an upload failed: $error', name: 'views');
      answer = {'error': "The upload didn't reach the server."};
    } finally {
      upload.delete();
      _sending = false;
    }
    if (page == _page) {
      _post(jsonEncode({'t': 'uploaded', 'id': upload.id, ...answer}));
    }
  }

  static Uint8List? _decode(String data) {
    try {
      return base64Decode(data);
    } on FormatException {
      return null;
    }
  }

  void _abortUpload(String why) {
    final upload = _upload;
    if (upload == null) return;
    _upload = null;
    upload.discard();
    _post(jsonEncode({'t': 'uploaded', 'id': upload.id, 'error': why}));
  }

  /// The prompts waiting for an area that can be seen to show them.
  List<PluginPrompt> takePrompts() {
    final taken = [
      for (final prompt in _prompts)
        if (prompt is! PluginDialogPrompt || !prompt.request.isAnswered) prompt,
    ];
    _prompts.clear();
    return taken;
  }

  /// [prompt] couldn't be shown after all (its area went away): it waits
  /// for another.
  void returnPrompt(PluginPrompt prompt) {
    if (_disposed) return;
    _prompts.insert(0, prompt);
    notifyListeners();
  }

  /// The person answered a [PluginLinkPrompt]: the page may ask again.
  void linkAnswered() => _linkAsked = false;

  /// The area lost its large view while the page filled it.
  void exitFullscreen() {
    if (!_pageFullscreen.value) return;
    _pageFullscreen.value = false;
    _post(jsonEncode({'t': 'fullscreen_exit'}));
  }

  /// Turns the plugin's dialogs off on this device, or back on.
  Future<void> setDialogsAllowed(bool allowed) async {
    _registry.dialogsChanged(place.server, pluginId, allowed);
    try {
      await _repository.setDialogsAllowed(place.server, pluginId, allowed);
    } on RepoException catch (error) {
      // Off for this view still; the next one asks again.
      appLog('saving the dialogs setting failed: $error', name: 'views');
    }
  }

  /// The person answered [PluginClipboardPrompt]: only [allowed] reads the
  /// clipboard.
  Future<void> answerClipboard(
    PluginClipboardPrompt prompt,
    bool allowed,
  ) async {
    _clipboardAsked = false;
    if (!allowed) return _answerClipboardWith(prompt, null);
    String? text;
    try {
      text = await _repository.readClipboardText();
    } on RepoException catch (error) {
      appLog('reading the clipboard failed: $error', name: 'views');
    }
    _answerClipboardWith(prompt, text);
  }

  void _answerClipboardWith(PluginClipboardPrompt prompt, String? text) =>
      _post(jsonEncode({'t': 'clipboard', 'id': prompt.id, 'text': text}));

  void _close(String viewId) => unawaited(
    _repository
        .closeView(viewId)
        .catchError(
          (Object e) => appLog('close view failed: $e', name: 'views'),
        ),
  );

  @override
  void dispose() {
    _disposed = true;
    _loadTimer?.cancel();
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    unawaited(_outputs?.cancel());
    _upload?.discard();
    _upload = null;
    final web = _web;
    if (web != null) {
      web.availability.removeListener(_availabilityChanged);
      unawaited(web.dispose());
    }
    if (_viewId case final viewId?) _close(viewId);
    _pageFullscreen.dispose();
    super.dispose();
  }
}

/// A page's files, served by the core for its view.
class _ViewFiles implements WebAreaFiles {
  const _ViewFiles(this._repository, this._viewId);

  final OpencordRepository _repository;
  final String _viewId;

  @override
  Future<WebAreaResponse> fetch(String url) =>
      _repository.fetchForView(_viewId, url);
}

/// A page's upload on its way: a file of its own under the uploads folder,
/// named as the page named it.
class _Upload {
  _Upload._(this.id, this.size, this._folder, this._file);

  /// The bridge sends at most this much at once.
  static const chunkLimit = 256 * 1024;

  static var _next = 0;

  factory _Upload.reserve(
    String uploadsDir, {
    required Object? id,
    required String name,
    required int size,
  }) {
    final folder = Directory(
      '$uploadsDir${Platform.pathSeparator}'
      '${DateTime.now().microsecondsSinceEpoch}-${_next++}',
    )..createSync(recursive: true);
    final file = File('${folder.path}${Platform.pathSeparator}${_safe(name)}');
    return _Upload._(id, size, folder, file.openSync(mode: FileMode.write));
  }

  /// [name] without folders, or anything a file name can't hold on some
  /// system: Windows drops trailing dots and spaces, and opens a device
  /// for names like `COM1` (or `COM¹`), whatever follows them.
  static String _safe(String name) {
    final base = name
        .split(RegExp(r'[/\\]'))
        .last
        .replaceAll(RegExp(r'[\x00-\x1f<>:"|?*]'), '_');
    final trimmed = base.trim().replaceFirst(RegExp(r'[. ]+$'), '');
    if (trimmed.isEmpty) return 'file';
    return _device.hasMatch(trimmed) ? '_$trimmed' : trimmed;
  }

  static final _device = RegExp(
    r'^(con|prn|aux|nul|com[0-9¹²³]|lpt[0-9¹²³]) *(\.|$)',
    caseSensitive: false,
  );

  final Object? id;
  final int size;
  final Directory _folder;
  final RandomAccessFile _file;
  int written = 0;
  int nextSeq = 0;
  bool _finished = false;

  String get path => _file.path;

  void write(Uint8List bytes) {
    _file.writeFromSync(bytes);
    written += bytes.length;
    nextSeq++;
  }

  void finish() {
    if (_finished) return;
    _finished = true;
    _file.closeSync();
  }

  /// Drops an upload that won't be sent.
  void discard() {
    try {
      finish();
    } on FileSystemException catch (error) {
      appLog('closing an upload failed: $error', name: 'views');
    }
    delete();
  }

  /// The core deletes an upload it sent from here; what's left of it goes.
  void delete() {
    try {
      _folder.deleteSync(recursive: true);
    } on PathNotFoundException {
      // Gone already.
    } on FileSystemException catch (error) {
      appLog('deleting an upload failed: $error', name: 'views');
    }
  }
}

/// The app's queue of plugin prompts: one at a time, whichever page asked.
class PluginPromptQueue {
  Future<void> _tail = Future.value();

  Future<T> run<T>(Future<T> Function() show) {
    final result = _tail.then((_) => show());
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }
}

final pluginPromptQueueProvider = Provider<PluginPromptQueue>(
  (ref) => PluginPromptQueue(),
);

/// Every plugin view alive in the app, shown or kept (an activity opened
/// on another page, an area under the settings): what Remove, Clear and
/// an agreement act on.
class PluginViewRegistry {
  final _live = <PluginViewController>{};
  final _held = <(String, String), Completer<void>>{};

  /// The picture taken with each place's last note, in memory only, for
  /// the newest [_picturesKept] places within [pluginNotePicturesMaxBytes].
  final _pictures = <ViewPlaceRef, ({String pluginId, WebAreaPixels pixels})>{};
  static const _picturesKept = 6;

  /// Places whose next open starts fresh (Reload), whatever note is kept.
  final _fresh = <ViewPlaceRef>{};

  /// The picture kept with [place]'s last note.
  @visibleForTesting
  WebAreaPixels? pictureOf(ViewPlaceRef place) => _pictures[place]?.pixels;

  /// Keeps [picture] as [place]'s, dropping the oldest past the count and
  /// [pluginNotePicturesMaxBytes].
  @visibleForTesting
  void keepPicture(ViewPlaceRef place, WebAreaPixels? picture) =>
      _keepPicture(place, '', picture);

  /// Forgets the pictures of [pluginId]'s pages on [server], whether or not
  /// their views are still alive.
  void _dropPictures(String server, String pluginId) => _pictures.removeWhere(
    (place, kept) => place.server == server && kept.pluginId == pluginId,
  );

  void _keepPicture(
    ViewPlaceRef place,
    String pluginId,
    WebAreaPixels? picture,
  ) {
    _pictures.remove(place);
    if (picture == null) return;
    _pictures[place] = (pluginId: pluginId, pixels: picture);
    int bytes() =>
        _pictures.values.fold(0, (sum, p) => sum + p.pixels.bytes.length);
    while (_pictures.length > 1 &&
        (_pictures.length > _picturesKept ||
            bytes() > pluginNotePicturesMaxBytes)) {
      _pictures.remove(_pictures.keys.first);
    }
  }

  /// The views of [pluginId] on [server].
  List<PluginViewController> of(String server, String pluginId) => [
    for (final controller in _live)
      if (controller.place.server == server && controller.pluginId == pluginId)
        controller,
  ];

  /// Waits while [pluginId]'s views on [server] may not open.
  Future<void> whenOpenAllowed(String server, String pluginId) async {
    for (
      var held = _held[(server, pluginId)];
      held != null;
      held = _held[(server, pluginId)]
    ) {
      await held.future;
    }
  }

  /// Runs [body] while no view of [pluginId] on [server] may open.
  Future<T> holding<T>(
    String server,
    String pluginId,
    Future<T> Function() body,
  ) async {
    await whenOpenAllowed(server, pluginId);
    final held = Completer<void>();
    _held[(server, pluginId)] = held;
    try {
      return await body();
    } finally {
      _held.remove((server, pluginId));
      held.complete();
    }
  }

  /// Closes every view of [pluginId] on [server] and its page; each then
  /// shows what [then] gives. Done when all of them are closed.
  Future<void> closeAll(
    String server,
    String pluginId,
    PluginViewState Function(PluginViewController controller) then,
  ) => Future.wait([
    for (final controller in of(server, pluginId))
      controller.shutDown(then(controller)),
  ]);

  /// Opens again each view of [pluginId] on [server] that waited for the
  /// person to agree to its websites.
  Future<void> reopenWaiting(String server, String pluginId) => Future.wait([
    for (final controller in of(server, pluginId))
      if (controller.state is PluginViewNeedsAgreement ||
          controller.state is PluginViewDeclined)
        controller.reopen(),
  ]);

  /// Before a channel view opens on [server]: with [pluginViewsPerSession]
  /// views open there (activities count), the hidden kept channel page
  /// shown longest ago is offloaded. With none, the view opens anyway and
  /// the server's refusal shows.
  Future<void> makeRoom(String server, PluginViewController opening) async {
    // A view being offloaded keeps its id until it has closed: counted now,
    // it would make another page go too. Its close comes before this open,
    // and so does that of one that started while this waited.
    for (;;) {
      final running = [
        for (final controller in _live)
          if (controller.place.server == server &&
              !identical(controller, opening))
            ?controller._offloadRun,
      ];
      if (running.isEmpty) break;
      await Future.wait(running);
    }
    final open = [
      for (final controller in _live)
        if (controller.place.server == server &&
            controller.viewId != null &&
            !identical(controller, opening))
          controller,
    ];
    if (open.length < pluginViewsPerSession) return;
    PluginViewController? oldest;
    for (final controller in open) {
      if (controller.place is! ChannelPlace ||
          controller.shown ||
          !controller.kept ||
          controller._offloading) {
        continue;
      }
      if (oldest == null || controller.shownAt < oldest.shownAt) {
        oldest = controller;
      }
    }
    await oldest?.offload();
  }

  /// The plugin's dialogs were turned on or off: open pages follow at once.
  void dialogsChanged(String server, String pluginId, bool allowed) {
    for (final controller in of(server, pluginId)) {
      controller._dialogsAllowed = allowed;
    }
  }
}

final pluginViewRegistryProvider = Provider<PluginViewRegistry>(
  (ref) => PluginViewRegistry(),
);

/// This device's data for plugins' web apps: agreements, dialogs and
/// storage, kept in step with the views open now.
class PluginWebData {
  PluginWebData(this._repository, this._registry, this._environment);

  final OpencordRepository _repository;
  final PluginViewRegistry _registry;
  final WebAppsEnvironment Function() _environment;

  /// Forgets the agreement to [pluginId]'s websites on [server], and closes
  /// its open views: they ask again when opened.
  Future<void> forgetWebsites(String server, String pluginId) async {
    await _repository.forgetWebsites(server, pluginId);
    await _registry.closeAll(
      server,
      pluginId,
      (controller) => PluginViewDeclined(
        WebAppInfo(pluginId: pluginId, name: controller.pluginName, author: ''),
      ),
    );
  }

  Future<void> setDialogsAllowed(
    String server,
    String pluginId,
    bool allowed,
  ) async {
    await _repository.setDialogsAllowed(server, pluginId, allowed);
    _registry.dialogsChanged(server, pluginId, allowed);
  }

  /// How much [storageId] holds, or null where the system can't tell.
  Future<int?> sizeOf(String storageId) =>
      _environment().platform.sizeOf(storageId);

  /// Empties [storage]: its plugin's open views on its server close first
  /// (the engines can't empty storage in use), and none opens until done.
  Future<void> clear(WebStorage storage) =>
      _registry.holding(storage.server, storage.pluginId, () async {
        await _registry.closeAll(
          storage.server,
          storage.pluginId,
          (_) => const PluginViewClosed('storage_cleared'),
        );
        await _environment().platform.clear(storage.storageId);
        await _repository.forgetWebStorage(storage.storageId);
        // The pictures kept with the notes the core just dropped.
        _registry._dropPictures(storage.server, storage.pluginId);
      });

  /// Empties every storage of [server]'s plugins, as the server is left.
  Future<void> clearServer(String server) =>
      _clearWhere((storage) => storage.server == server);

  /// Empties [pluginId]'s storage on [server], as it's uninstalled.
  Future<void> clearPlugin(String server, String pluginId) => _clearWhere(
    (storage) => storage.server == server && storage.pluginId == pluginId,
  );

  Future<void> _clearWhere(bool Function(WebStorage storage) test) async {
    final List<WebStorage> storages;
    try {
      storages = await _repository.webStorages();
    } on RepoException catch (error) {
      appLog('listing plugin storage failed: $error', name: 'views');
      return;
    }
    for (final storage in storages.where(test)) {
      try {
        await clear(storage);
      } on Object catch (error) {
        appLog('clearing plugin storage failed: $error', name: 'views');
      }
    }
  }
}

final pluginWebDataProvider = Provider<PluginWebData>(
  (ref) => PluginWebData(
    ref.watch(repositoryProvider),
    ref.watch(pluginViewRegistryProvider),
    () => ref.read(webAppsEnvironmentProvider),
  ),
);

/// Clears a plugin's storage on this device when it's uninstalled: its
/// plugin user stops being installed, or goes. Kept alive by the shell.
final webStorageJanitorProvider = Provider<void>((ref) {
  final watched = <String>{};
  void watch(String server) {
    if (!watched.add(server)) return;
    ref.listen(serverProvider(server).select((s) => s.data?.pluginUsers), (
      before,
      now,
    ) {
      // Not connected, either side: nothing to compare.
      if (before == null || now == null) return;
      final installed = {
        for (final user in now.values)
          if (user.installed) user.pluginId,
      };
      for (final user in before.values) {
        if (user.installed && !installed.contains(user.pluginId)) {
          unawaited(
            ref.read(pluginWebDataProvider).clearPlugin(server, user.pluginId),
          );
        }
      }
    });
  }

  ref.listen(serverListProvider, (_, servers) {
    for (final server in servers) {
      watch(server.key);
    }
  }, fireImmediately: true);
});

/// One plugin view's controller: opens the view once an area gives it a
/// theme, runs its page, and closes it when nothing shows it any more.
final pluginViewProvider = Provider.autoDispose
    .family<PluginViewController, ViewPlaceRef>((ref, place) {
      final repository = ref.watch(repositoryProvider);
      final data = ref.read(serverProvider(place.server)).data;
      final pluginId = switch (place) {
        ChannelPlace(:final channel) => data?.channels[channel]?.pluginId ?? '',
        ActivityPlace(:final session) => session.pluginId,
      };
      final registry = ref.watch(pluginViewRegistryProvider);
      final controller = PluginViewController(
        place: place,
        pluginId: pluginId,
        pluginName: _pluginName(data, place, pluginId),
        registry: registry,
        repository: repository,
        environment: () => ref.read(webAppsEnvironmentProvider),
        uploadLimit: () {
          final now = ref.read(serverProvider(place.server)).data;
          return now?.myUploadLimit ??
              (now?.uploadSettings ?? UploadSettings.fallback).maxFileBytes;
        },
      );
      registry._live.add(controller);
      ref.onDispose(() {
        registry._live.remove(controller);
        controller.dispose();
      });
      return controller;
    });

/// The plugin's name as this server shows it: its user's name, else its
/// channel type's plugin name, else the activity's.
String _pluginName(ServerData? data, ViewPlaceRef place, String pluginId) {
  for (final user in data?.pluginUsers.values ?? const <PluginUser>[]) {
    if (user.pluginId == pluginId) return user.name;
  }
  for (final type in data?.pluginChannelTypes ?? const <PluginChannelType>[]) {
    if (type.pluginId == pluginId) return type.pluginName;
  }
  return switch (place) {
    ActivityPlace(:final session) => session.name,
    ChannelPlace() => pluginId,
  };
}

/// A reference to a plugin asset file: server, plugin and file path.
@immutable
class PluginAssetRef {
  const PluginAssetRef({
    required this.serverKey,
    required this.pluginId,
    required this.path,
    this.sha256 = '',
  });

  final String serverKey;
  final String pluginId;
  final String path;
  final String sha256;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PluginAssetRef &&
          other.serverKey == serverKey &&
          other.pluginId == pluginId &&
          other.path == path &&
          other.sha256 == sha256;

  @override
  int get hashCode => Object.hash(serverKey, pluginId, path, sha256);
}

/// Loads a plugin asset onto disk and yields its local path.
final pluginAssetFileProvider = FutureProvider.autoDispose
    .family<String, PluginAssetRef>((ref, asset) async {
      if (asset.path.isEmpty) return '';
      final repository = ref.watch(repositoryProvider);
      return repository.pluginAssetFile(
        asset.serverKey,
        asset.pluginId,
        asset.path,
        asset.sha256,
      );
    });
