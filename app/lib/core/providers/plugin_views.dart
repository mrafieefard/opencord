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

/// This device hasn't agreed to the plugin's websites, or they [changed].
final class PluginViewNeedsAgreement extends PluginViewState {
  const PluginViewNeedsAgreement(this.info, this.changed);
  final WebAppInfo info;
  final bool changed;
}

/// The viewer said no to the plugin's websites.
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
  const PluginViewError(this.message, {this.details});
  final String message;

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

/// One plugin view: its state, its page, and what the page asked for.
class PluginViewController extends ChangeNotifier {
  PluginViewController({
    required this.place,
    required this.pluginId,
    required this.pluginName,
    required this._repository,
    required this._environment,
    required this._uploadLimit,
  });

  final ViewPlaceRef place;
  final String pluginId;
  final String pluginName;
  final OpencordRepository _repository;
  final WebAppsEnvironment Function() _environment;
  final int Function() _uploadLimit;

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
  Future<void> _uploadWork = Future.value();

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
    _lastTheme = theme;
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
      if (_disposed) {
        if (_openedId(opened) case final id?) _close(id);
        return;
      }
      switch (opened) {
        case ViewOpenNeedsAgreement(:final info, :final changed):
          // No view: nothing of the server's is for this area.
          _stopListening();
          _set(PluginViewNeedsAgreement(info, changed));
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
          await _start(web, theme);
      }
    } on RepoException catch (error) {
      appLog('open view failed: $error', name: 'views');
      if (_viewId == null) _stopListening();
      _set(PluginViewError('This plugin hit an error', details: error.message));
    } on StateError catch (error) {
      // No web views on this device (the environment isn't set).
      appLog('open view failed: $error', name: 'views');
      if (_viewId == null) _stopListening();
      _set(PluginViewError('This plugin hit an error', details: '$error'));
    }
  }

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

  Future<void> _start(ViewOpenWeb opened, Map<String, Object?> theme) async {
    _viewId = opened.viewId;
    _showErrors = opened.showErrors;
    if (opened.entryUrl.isEmpty) {
      _set(const PluginViewNoScreen());
      return;
    }
    final environment = _environment();
    final start = jsonEncode({
      'theme': theme,
      'fileInputs': _engineChoosesFiles ? 'engine' : 'bridge',
    });
    final initScript = await _repository.webAppInitScript(opened.viewId, start);
    _dialogsAllowed = await _loadDialogsAllowed();
    if (_disposed) return;
    final web = WebAreaController(
      WebAreaConfig(
        storageId: opened.storageId,
        origin: opened.origin,
        entryUrl: opened.entryUrl,
        initScript: initScript,
        devTools: opened.dev,
        files: _ViewFiles(_repository, opened.viewId),
      ),
      platform: environment.platform,
    );
    _web = web;
    web.availability.addListener(_availabilityChanged);
    _subscriptions
      ..add(web.events.listen(_event))
      ..add(web.messagesWithPress.listen(_fromPage));
    for (final output in _early) {
      if (output.viewId == opened.viewId) _fromServer(output.json);
    }
    _early.clear();
    _loadTimer = Timer(pluginLoadWait, () {
      if (!_loaded) {
        _set(const PluginViewError('This plugin is taking too long'));
      }
    });
    notifyListeners();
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
        _loaded = true;
        if (_state is! PluginViewClosed) {
          _set(PluginViewOpen(_web!, _viewId!));
        }
        if (_lastTheme case final theme?) _postTheme(theme);
        _beforeLoad.forEach(_post);
        _beforeLoad.clear();
      case WebAreaLoadFailed(:final message):
        _loadTimer?.cancel();
        _set(PluginViewError('This plugin hit an error', details: message));
      case WebAreaGone():
        _loadTimer?.cancel();
        _set(
          const PluginViewError(
            'This plugin hit an error',
            details: 'Its page stopped.',
          ),
        );
      case WebAreaNavigationBlocked(:final url):
        appLog('a plugin page may not go to $url', name: 'views');
      case WebAreaOpenLink(:final url, :final sincePressMs):
        if (_pressedJustNow(sincePressMs)) {
          _ask(PluginLinkPrompt(url));
        } else {
          appLog('a plugin page opened $url without a press', name: 'views');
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
        final web = _web;
        if (web != null) unawaited(web.reload());
      case {'t': 'state', 'state': 'closed'}:
        final reason = (message as Map)['reason'];
        _loadTimer?.cancel();
        _set(PluginViewClosed(reason is String ? reason : 'closed'));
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
        _uploadWork = _uploadWork.then((_) => _uploadStep(viewId, body));
      case 'pick_files':
        unawaited(_pick(viewId, body));
      case 'fullscreen':
        _pageFullscreen.value = body['on'] == true;
      case 'read_clipboard':
        final prompt = PluginClipboardPrompt(body['id']);
        if (_pressedJustNow(message.sincePressMs)) {
          _ask(prompt);
        } else {
          _answerClipboardWith(prompt, null);
        }
      default:
        appLog('a plugin page sent ${body['t']}', name: 'views');
    }
  }

  Future<void> _pick(String viewId, Map<String, Object?> body) async {
    final id = body['id'];
    final accept = [
      for (final type in body['accept'] as List? ?? const [])
        if (type is String) type,
    ];
    try {
      final paths = await _environment().pickFiles(
        multiple: body['multiple'] == true,
        accept: accept,
      );
      if (paths.isEmpty) {
        _post(jsonEncode({'t': 'picked', 'id': id, 'cancelled': true}));
        return;
      }
      final files = [
        for (final path in paths) await _repository.webAppPick(viewId, path),
      ];
      _post(
        jsonEncode({
          't': 'picked',
          'id': id,
          'files': [
            for (final file in files)
              {
                'token': file.token,
                'name': file.name,
                'type': file.type,
                'size': file.size,
              },
          ],
        }),
      );
    } on Object catch (error) {
      appLog('picking files failed: $error', name: 'views');
      _post(jsonEncode({'t': 'picked', 'id': id, 'cancelled': true}));
    }
  }

  /// One step of the page's upload, in order: a reserved file under the
  /// uploads folder, its chunks, then the core sends it and it's deleted.
  Future<void> _uploadStep(String viewId, Map<String, Object?> body) async {
    final id = body['id'];
    void refuse(String why) =>
        _post(jsonEncode({'t': 'uploaded', 'id': id, 'error': why}));
    switch (body['t']) {
      case 'upload_start':
        final size = body['size'];
        if (_upload != null) {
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
        _upload = null;
        upload.finish();
        try {
          final uploaded = await _repository.viewUpload(viewId, upload.path);
          _post(
            jsonEncode({
              't': 'uploaded',
              'id': id,
              'name': uploaded.name,
              'size': uploaded.size,
            }),
          );
        } on RepoException catch (error) {
          refuse(error.message);
        } finally {
          upload.delete();
        }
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
    upload
      ..finish()
      ..delete();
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

  /// The area lost its large view while the page filled it.
  void exitFullscreen() {
    if (!_pageFullscreen.value) return;
    _pageFullscreen.value = false;
    _post(jsonEncode({'t': 'fullscreen_exit'}));
  }

  /// Turns the plugin's dialogs off on this device, or back on.
  Future<void> setDialogsAllowed(bool allowed) async {
    _dialogsAllowed = allowed;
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
    _upload
      ?..finish()
      ..delete();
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

  /// [name] without folders or characters a file name can't hold.
  static String _safe(String name) {
    final base = name
        .split(RegExp(r'[/\\]'))
        .last
        .replaceAll(RegExp(r'[\x00-\x1f<>:"|?*]'), '_');
    final trimmed = base.trim();
    return trimmed.isEmpty || trimmed == '.' || trimmed == '..'
        ? 'file'
        : trimmed;
  }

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
      final controller = PluginViewController(
        place: place,
        pluginId: pluginId,
        pluginName: _pluginName(data, place, pluginId),
        repository: repository,
        environment: () => ref.read(webAppsEnvironmentProvider),
        uploadLimit: () {
          final now = ref.read(serverProvider(place.server)).data;
          return now?.myUploadLimit ??
              (now?.uploadSettings ?? UploadSettings.fallback).maxFileBytes;
        },
      );
      ref.onDispose(controller.dispose);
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
