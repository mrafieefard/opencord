import 'dart:async';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:opencord/core/model/channel.dart';
import 'package:opencord/core/logs/app_log.dart';
import 'package:opencord/core/model/permissions.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/settings/keybinds.dart';
import 'package:opencord/features/chat/links.dart';
import 'package:opencord/features/shell/shortcuts.dart';
import 'package:opencord/features/plugins/website_agreement.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/oc_button.dart';
import 'package:opencord/ui/widgets/oc_dialog.dart';
import 'package:opencord/ui/widgets/oc_spinner.dart';
import 'package:opencord/ui/widgets/text_menu.dart';
import 'package:opencord/ui/widgets/oc_switch.dart';
import 'package:opencord/ui/widgets/oc_text_field.dart';
import 'package:opencord_web_area/opencord_web_area.dart';
import 'package:opencord/ui/web_area_cover.dart';

/// The plugin area for a plugin view: a custom channel's, or an activity's
/// in a call. Shows the plugin's page, or what keeps it from showing.
class PluginArea extends ConsumerStatefulWidget {
  const PluginArea({
    super.key,
    required this.place,
    this.paused = false,
    this.large = true,
    this.onEnterLarge,
    this.topRadius = 0,
    this.bottomRadius = 0,
  });

  final ViewPlaceRef place;

  /// Not drawn where its user can see it (an activity in focus mode's
  /// strip): the page is hidden, and its dialogs wait.
  final bool paused;

  /// The area is the view's large view: a channel's area, or a focused
  /// activity. Elsewhere the page is a preview: it runs, and presses on it
  /// go to what holds the area.
  final bool large;

  /// Moves an activity to its large view, when the page asks to fill the
  /// screen.
  final VoidCallback? onEnterLarge;

  /// The radius of the rounded frame the area sits at the bottom of: the
  /// page rounds with it.
  final double topRadius;
  final double bottomRadius;

  @override
  ConsumerState<PluginArea> createState() => PluginAreaState();
}

class PluginAreaState extends ConsumerState<PluginArea>
    with WidgetsBindingObserver {
  /// The window is hidden or minimized.
  bool _windowHidden = false;

  /// The view this area shows, listened to for its prompts.
  PluginViewController? _attached;

  /// The page whose shortcut presses this area runs, and what each index
  /// in its shortcut list means.
  WebAreaController? _shortcutsFor;
  StreamSubscription<WebAreaEvent>? _shortcutPresses;
  List<Intent> _shortcutIntents = const [];
  String _shortcutsSent = '';
  bool _drainScheduled = false;

  ViewPlaceRef get _place => widget.place;

  /// The plugin channel this area draws, or null for an activity.
  Channel? _channel(ServerData? serverData) => switch (_place) {
    ChannelPlace(:final channel) => serverData?.channels[channel],
    ActivityPlace() => null,
  };

  /// Whether the person can see this area: its page's prompts wait until
  /// they can.
  bool get _visible =>
      mounted &&
      !widget.paused &&
      !_windowHidden &&
      TickerMode.valuesOf(context).enabled;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Back in sight (the settings over the app closed): what waited shows.
    TickerMode.valuesOf(context);
    _scheduleDrain();
  }

  @override
  void didUpdateWidget(PluginArea oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.paused != widget.paused) _scheduleDrain();
    // The large view went while the page filled it: the page leaves its
    // fullscreen too.
    if (oldWidget.large && !widget.large) _attached?.exitFullscreen();
  }

  @override
  void dispose() {
    _detach();
    unawaited(_shortcutPresses?.cancel());
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        _windowHidden = false;
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
        _windowHidden = true;
      case AppLifecycleState.inactive:
      case AppLifecycleState.detached:
        return;
    }
    _scheduleDrain();
  }

  /// Shows [controller]'s view from now on: a new one after Reload or a
  /// new place, the same one on every other build.
  void _attach(PluginViewController controller) {
    if (identical(controller, _attached)) return;
    _detach();
    _attached = controller;
    controller.shown = true;
    controller.addListener(_scheduleDrain);
    controller.pageFullscreen.addListener(_fullscreenChanged);
    _scheduleDrain();
    if (_place is ChannelPlace && controller.hasNoPage) _tryAgain(controller);
  }

  /// A tab keeps a channel's view while nothing shows it, and its page may
  /// be gone by then: coming back opens it again, as a new view would.
  /// After the frame, since a reopen notifies.
  void _tryAgain(PluginViewController controller) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !identical(_attached, controller)) return;
      if (!controller.isDisposed && controller.hasNoPage) {
        unawaited(controller.reopen());
      }
    });
  }

  /// Gives [web] the app's shortcuts: the native view has the keyboard, so
  /// it reports these presses instead of Flutter hearing them. Keys with no
  /// modifier stay the page's (Escape closes its own modals), and so do
  /// the editing keys. Keybinds, push-to-talk and the global hotkeys run
  /// from the system's hook and need nothing here.
  void _syncShortcuts(WebAreaController web) {
    if (!identical(web, _shortcutsFor)) {
      unawaited(_shortcutPresses?.cancel());
      _shortcutsFor = web;
      _shortcutsSent = '';
      _shortcutPresses = web.events.listen((event) {
        if (event is! WebAreaShortcut || !mounted) return;
        if (event.index < 0 || event.index >= _shortcutIntents.length) return;
        Actions.maybeInvoke(context, _shortcutIntents[event.index]);
      });
    }
    final bound = ref.watch(keybindsProvider.select((k) => k.bound));
    final entries = [
      for (final MapEntry(:key, :value) in leavingKeybinds(
        shellShortcuts(Theme.of(context).platform),
        bound,
      ).entries)
        if (key is SingleActivator && _pageMayLose(key)) (key, value),
    ];
    final signature = entries
        .map(
          (e) =>
              '${e.$1.trigger.keyId}:${e.$1.control}${e.$1.alt}'
              '${e.$1.shift}${e.$1.meta}',
        )
        .join(',');
    if (signature == _shortcutsSent) return;
    _shortcutsSent = signature;
    _shortcutIntents = [for (final e in entries) e.$2];
    web.shortcuts = [for (final e in entries) e.$1];
  }

  static final _editingKeys = {
    LogicalKeyboardKey.keyA,
    LogicalKeyboardKey.keyC,
    LogicalKeyboardKey.keyV,
    LogicalKeyboardKey.keyX,
    LogicalKeyboardKey.keyY,
    LogicalKeyboardKey.keyZ,
  };

  /// Whether the app may take [shortcut] from the page.
  static bool _pageMayLose(SingleActivator shortcut) {
    final modified =
        shortcut.control || shortcut.meta || shortcut.alt || shortcut.shift;
    if (!modified) return false;
    final primary = shortcut.control || shortcut.meta;
    return !(primary &&
        !shortcut.alt &&
        _editingKeys.contains(shortcut.trigger));
  }

  void _detach() {
    final controller = _attached;
    if (controller == null) return;
    _attached = null;
    if (controller.isDisposed) return;
    controller.shown = false;
    controller.removeListener(_scheduleDrain);
    controller.pageFullscreen.removeListener(_fullscreenChanged);
  }

  void _fullscreenChanged() {
    final controller = _attached;
    if (controller == null || !controller.pageFullscreen.value) return;
    if (!widget.large) widget.onEnterLarge?.call();
  }

  void _scheduleDrain() {
    if (_drainScheduled) return;
    _drainScheduled = true;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        _drainScheduled = false;
        _drain();
      })
      ..ensureVisualUpdate();
  }

  /// Hands the page's waiting prompts to the app's queue, while the person
  /// can see this area.
  void _drain() {
    final controller = _attached;
    if (controller == null || controller.isDisposed || !_visible) return;
    for (final prompt in controller.takePrompts()) {
      unawaited(
        ref
            .read(pluginPromptQueueProvider)
            .run(() => _show(controller, prompt)),
      );
    }
  }

  Future<void> _show(
    PluginViewController controller,
    PluginPrompt prompt,
  ) async {
    if (controller.isDisposed) return;
    // Hidden while it waited its turn: it waits for an area that shows.
    if (!_visible) {
      controller.returnPrompt(prompt);
      return;
    }
    switch (prompt) {
      case PluginDialogPrompt(:final request):
        if (request.isAnswered) return;
        if (!controller.dialogsAllowed) {
          request.answer(ok: request.kind == 'alert');
          return;
        }
        final answer = await showOcDialog<_DialogAnswer>(
          context: context,
          builder: (context) => _PageDialog(
            server: _place.server,
            pluginId: controller.pluginId,
            pluginName: controller.pluginName,
            request: request,
          ),
        );
        if ((answer?.stop ?? false) && !controller.isDisposed) {
          await controller.setDialogsAllowed(false);
        }
        request.answer(ok: answer?.ok ?? false, text: answer?.text);
      case PluginClipboardPrompt():
        final allowed = await showOcDialog<bool>(
          context: context,
          builder: (context) => _ClipboardDialog(
            server: _place.server,
            pluginId: controller.pluginId,
            pluginName: controller.pluginName,
          ),
        );
        if (controller.isDisposed) return;
        await controller.answerClipboard(prompt, allowed ?? false);
      case PluginLinkPrompt(:final url):
        if (!mounted) return;
        try {
          await openPageLink(context, ref, url);
        } finally {
          controller.linkAnswered();
        }
      case PluginAgreementPrompt(:final info):
        await _askAgreement(controller, info);
    }
  }

  /// The popup, before the plugin's page first opens. Asks the core again
  /// first: another view may have been agreed to meanwhile.
  Future<void> _askAgreement(
    PluginViewController controller,
    WebAppInfo info,
  ) async {
    // Another view's Open already reopened this one.
    if (controller.state is! PluginViewNeedsAgreement) return;
    final repository = ref.read(repositoryProvider);
    try {
      final state = await repository.websiteAgreement(
        _place.server,
        controller.pluginId,
      );
      if (controller.isDisposed || !mounted) return;
      if (state is AgreementCovered) {
        await controller.reopen();
        return;
      }
      if (state case AgreementNeeded(info: final now)) info = now;
    } on RepoException catch (error) {
      appLog('website agreement failed: $error', name: 'views');
    }
    if (controller.isDisposed || !mounted) return;
    final agreed = await askWebsiteAgreement(
      context,
      server: _place.server,
      info: info,
    );
    if (controller.isDisposed) return;
    if (agreed) {
      await controller.agree(info);
    } else {
      controller.decline(info);
    }
  }

  Widget _stateMessage(
    BuildContext context, {
    required String message,
    IconData icon = OcIcons.info,
    Widget? action,
    String? body,
    String? details,
  }) {
    final colors = context.oc;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(OcSpace.s24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 48, color: colors.textMuted),
              const SizedBox(height: OcSpace.s16),
              Text(
                message,
                textAlign: TextAlign.center,
                style: OcText.header.copyWith(fontSize: 16, color: colors.text),
              ),
              if (body != null) ...[
                const SizedBox(height: OcSpace.s8),
                Text(
                  body,
                  textAlign: TextAlign.center,
                  style: OcText.body.copyWith(color: colors.textSecondary),
                ),
              ],
              if (details != null && details.isNotEmpty) ...[
                const SizedBox(height: OcSpace.s12),
                Container(
                  padding: const EdgeInsets.all(OcSpace.s12),
                  decoration: BoxDecoration(
                    color: colors.surface,
                    borderRadius: BorderRadius.circular(OcRadius.input),
                    border: Border.all(color: colors.border),
                  ),
                  child: SelectableText(
                    details,
                    style: OcText.mono.copyWith(
                      fontSize: 12,
                      color: colors.textSecondary,
                    ),
                    contextMenuBuilder: ocTextMenu,
                  ),
                ),
              ],
              if (action != null) ...[
                const SizedBox(height: OcSpace.s20),
                action,
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _reload() => OcButton.primary(
    label: 'Reload',
    onPressed: () => unawaited(_reloadFresh()),
  );

  /// Reload starts the page fresh: its note goes first (§11).
  Future<void> _reloadFresh() async {
    await ref.read(pluginViewProvider(_place)).dropNote();
    if (!mounted) return;
    ref.invalidate(pluginViewProvider(_place));
  }

  /// Loading: the spinner, over the picture of the page as its note was
  /// taken when it's loading from one. The page itself is placed here,
  /// hidden, so it loads at its real size (a page that reads its spot from
  /// its address, like a map in a frame, lays out against it).
  Widget _loading(PluginViewController controller) {
    final picture = controller.restorePicture;
    final web = controller.web;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (web != null && !widget.paused)
          WebArea(controller: web, hidden: true, interactive: false),
        if (picture != null)
          _NotePicture(
            key: const ValueKey('plugin-restore-picture'),
            pixels: picture,
          ),
        const Center(child: OcSpinner()),
      ],
    );
  }

  /// The open page, with the app's shortcuts handed to it.
  Widget _openPage(PluginViewController controller, WebAreaController web) {
    _syncShortcuts(web);
    final error = controller.showErrors ? controller.pageError : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // The page floats over this part; nothing of Flutter's may be drawn
        // under it.
        Expanded(
          child: widget.paused
              ? const SizedBox.expand()
              : CoverableWebArea(
                  controller: web,
                  topRadius: widget.topRadius,
                  // Under the error strip, the page's corners aren't the
                  // frame's.
                  bottomRadius: error == null ? widget.bottomRadius : 0,
                  interactive: widget.large,
                  // A covered page that gave no picture.
                  placeholder: ColoredBox(
                    key: const ValueKey('web-area-placeholder'),
                    color: context.oc.chat,
                    child: Center(
                      child: Icon(
                        OcIcons.extension,
                        size: 48,
                        color: context.oc.textMuted,
                      ),
                    ),
                  ),
                ),
        ),
        if (error != null) _ErrorStrip(message: error),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final serverData = ref.watch(serverProvider(_place.server)).data;
    final channel = _channel(serverData);

    // A channel's own unavailable states (§14.4); an activity has none.
    if (channel?.pluginState == PluginChannelState.typeGone) {
      return _stateMessage(
        context,
        message: 'This plugin no longer provides this channel',
        icon: OcIcons.extension,
      );
    }
    if (channel?.pluginState == PluginChannelState.pluginStopped) {
      return _stateMessage(
        context,
        message: 'This channel is unavailable',
        icon: OcIcons.extension,
      );
    }

    final controller = ref.watch(pluginViewProvider(_place));
    _attach(controller);
    // The first theme opens the view; a change reaches the page.
    controller.setTheme(pluginPageTheme(colors, Theme.of(context).brightness));
    final canSeeDetails =
        serverData?.isOwner == true ||
        serverData?.can(Permissions.administrator) == true ||
        serverData?.can(Permissions.managePlugins) == true;

    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) => ColoredBox(
        color: colors.chat,
        child: switch (controller.state) {
          PluginViewLoading() => _loading(controller),
          PluginViewOpen(controller: final web) => _openPage(controller, web),
          // The popup asks once the area can be seen.
          PluginViewNeedsAgreement() => const Center(child: OcSpinner()),
          PluginViewDeclined(:final info) => _stateMessage(
            context,
            message: '${info.name} opens after you agree to it',
            icon: OcIcons.extension,
            action: OcButton.primary(
              label: 'Review',
              onPressed: () => unawaited(controller.reopen()),
            ),
          ),
          PluginViewNeedsUpdate() => _stateMessage(
            context,
            message: 'This plugin needs an update',
            icon: OcIcons.warning,
          ),
          PluginViewTooOld() => _stateMessage(
            context,
            message: 'Update Opencord to open this',
            icon: OcIcons.warning,
          ),
          PluginViewNoScreen() => _stateMessage(
            context,
            message: 'This plugin has no screen',
            icon: OcIcons.extension,
          ),
          PluginViewError(:final message, :final details, :final hint) =>
            _stateMessage(
              context,
              message: message,
              icon: OcIcons.error,
              body: hint,
              details: canSeeDetails ? details : null,
              action: _reload(),
            ),
          // Its viewer left the call: the activity's tile is going.
          PluginViewClosed(reason: 'left_call') => const SizedBox.shrink(),
          PluginViewClosed(:final reason) => switch (reason) {
            'plugin_stopped' => _stateMessage(
              context,
              message: 'This plugin stopped',
              icon: OcIcons.extension,
            ),
            'lost_access' => _stateMessage(
              context,
              message: 'You can no longer see this channel',
              icon: OcIcons.extension,
            ),
            'channel_deleted' => _stateMessage(
              context,
              message: 'This channel was deleted',
              icon: OcIcons.extension,
            ),
            'activity_ended' => _stateMessage(
              context,
              message: 'This activity ended',
              icon: OcIcons.extension,
            ),
            'unavailable' => _stateMessage(
              context,
              message: 'This channel is unavailable',
              icon: OcIcons.extension,
            ),
            'storage_cleared' => _stateMessage(
              context,
              message: "${controller.pluginName}'s storage was cleared",
              icon: OcIcons.extension,
              action: _reload(),
            ),
            _ => _stateMessage(
              context,
              message: 'This plugin closed its view',
              icon: OcIcons.extension,
              action: _reload(),
            ),
          },
          PluginViewWebkitMissing() => _stateMessage(
            context,
            message: 'Plugins need WebKitGTK 4.1',
            icon: OcIcons.warning,
            body:
                'Install libwebkit2gtk-4.1-0 (Debian, Ubuntu) or '
                'webkit2gtk-4.1 (Arch, Fedora), then restart Opencord.',
          ),
          PluginViewWebview2Missing() => _stateMessage(
            context,
            message: 'Plugins need Microsoft Edge WebView2',
            icon: OcIcons.warning,
            body:
                'Install the WebView2 Runtime from Microsoft, then restart '
                'Opencord.',
          ),
        },
      ),
    );
  }
}

/// The theme a plugin page gets: its mode and the `--opencord-*` values.
Map<String, Object?> pluginPageTheme(OcColors colors, Brightness brightness) =>
    {
      'mode': brightness == Brightness.dark ? 'dark' : 'light',
      'vars': {
        '--opencord-bg': _css(colors.chat),
        '--opencord-surface': _css(colors.surface),
        '--opencord-surface-raised': _css(colors.elevated),
        '--opencord-text': _css(colors.text),
        '--opencord-text-muted': _css(colors.textMuted),
        '--opencord-accent': _css(colors.accent),
        '--opencord-on-accent': _css(colors.onAccent),
        '--opencord-border': _css(colors.border),
        // The app has no danger or success colour of its own: recording's
        // red and the voice blue stand in.
        '--opencord-danger': _css(colors.recording),
        '--opencord-success': _css(colors.voice),
        '--opencord-warning': _css(colors.warning),
        '--opencord-radius': '${OcRadius.input.round()}px',
        '--opencord-font':
            "'${OcText.fontFamily}', system-ui, -apple-system, 'Segoe UI', "
            'sans-serif',
      },
    };

String _css(Color color) {
  final argb = color.toARGB32();
  final alpha = (argb >> 24) & 0xff;
  if (alpha == 0xff) {
    return '#${(argb & 0xffffff).toRadixString(16).padLeft(6, '0')}';
  }
  return 'rgba(${(argb >> 16) & 0xff}, ${(argb >> 8) & 0xff}, '
      '${argb & 0xff}, ${(alpha / 255).toStringAsFixed(3)})';
}

/// A page's picture from its note, drawn to fill the area.
class _NotePicture extends StatefulWidget {
  const _NotePicture({super.key, required this.pixels});

  final WebAreaPixels pixels;

  @override
  State<_NotePicture> createState() => _NotePictureState();
}

class _NotePictureState extends State<_NotePicture> {
  ui.Image? _image;

  @override
  void initState() {
    super.initState();
    unawaited(_decode());
  }

  Future<void> _decode() async {
    final ui.Image image;
    try {
      image = await webAreaImage(widget.pixels);
    } on Exception catch (error) {
      appLog('a page note picture is unreadable: $error', name: 'views');
      return;
    }
    if (!mounted) {
      image.dispose();
      return;
    }
    setState(() => _image = image);
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      RawImage(image: _image, fit: BoxFit.fill);
}

/// The page's last error, for those who see errors, under the page.
class _ErrorStrip extends StatelessWidget {
  const _ErrorStrip({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: OcSpace.s12,
        vertical: OcSpace.s6,
      ),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(top: BorderSide(color: colors.border)),
      ),
      child: Row(
        children: [
          Icon(OcIcons.error, size: 14, color: colors.recording),
          const SizedBox(width: OcSpace.s8),
          Expanded(
            child: Text(
              message,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: OcText.mono.copyWith(
                fontSize: 12,
                color: colors.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// How the person answered a page's dialog.
typedef _DialogAnswer = ({bool ok, String? text, bool stop});

/// A page's `alert`, `confirm` or `prompt`, headed with its plugin.
class _PageDialog extends StatefulWidget {
  const _PageDialog({
    required this.server,
    required this.pluginId,
    required this.pluginName,
    required this.request,
  });

  final String server;
  final String pluginId;
  final String pluginName;
  final WebAreaDialogRequest request;

  /// A page's message and suggested text are shown up to this long.
  static const messageLimit = 2000;

  static String cut(String text) =>
      text.length > messageLimit ? text.substring(0, messageLimit) : text;

  @override
  State<_PageDialog> createState() => _PageDialogState();
}

class _PageDialogState extends State<_PageDialog> {
  late final _text = TextEditingController(
    text: _PageDialog.cut(widget.request.defaultText ?? ''),
  );
  var _stop = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _answer(bool ok) => Navigator.pop<_DialogAnswer>(context, (
    ok: ok,
    text: ok && widget.request.kind == 'prompt' ? _text.text : null,
    stop: _stop,
  ));

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final request = widget.request;
    final message = _PageDialog.cut(request.message);
    final stopLabel = "Don't show dialogs from ${widget.pluginName}";
    return OcDialog(
      title: widget.pluginName,
      leading: PluginWebAppIcon(
        server: widget.server,
        pluginId: widget.pluginId,
        pluginName: widget.pluginName,
      ),
      actions: [
        if (request.kind != 'alert')
          OcButton(label: 'Cancel', onPressed: () => _answer(false)),
        OcButton.primary(
          label: 'OK',
          autofocus: request.kind != 'prompt',
          onPressed: () => _answer(true),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Plain text: nothing in it is a link or markup.
          Text(message, style: OcText.body.copyWith(color: colors.text)),
          if (request.kind == 'prompt') ...[
            const SizedBox(height: OcSpace.s12),
            OcTextField(
              controller: _text,
              autofocus: true,
              onSubmitted: (_) => _answer(true),
            ),
          ],
          const SizedBox(height: OcSpace.s16),
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => setState(() => _stop = !_stop),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    stopLabel,
                    style: OcText.body.copyWith(color: colors.textSecondary),
                  ),
                ),
                OcSwitch(
                  value: _stop,
                  semanticLabel: stopLabel,
                  onChanged: (value) => setState(() => _stop = value),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Asks before a page reads the clipboard. Nothing of the clipboard shows.
class _ClipboardDialog extends StatelessWidget {
  const _ClipboardDialog({
    required this.server,
    required this.pluginId,
    required this.pluginName,
  });

  final String server;
  final String pluginId;
  final String pluginName;

  @override
  Widget build(BuildContext context) => OcDialog(
    title: '$pluginName wants to read your clipboard',
    leading: PluginWebAppIcon(
      server: server,
      pluginId: pluginId,
      pluginName: pluginName,
    ),
    actions: [
      OcButton(
        label: "Don't allow",
        onPressed: () => Navigator.pop(context, false),
      ),
      OcButton.primary(
        label: 'Allow',
        onPressed: () => Navigator.pop(context, true),
      ),
    ],
    child: const Text('It will see whatever you last copied.'),
  );
}

/// Extensions for the types pages ask for, where the picker filters by
/// extension only.
const _extensionsOfType = {
  'image/*': ['png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'svg'],
  'audio/*': ['mp3', 'ogg', 'wav', 'm4a', 'flac'],
  'video/*': ['mp4', 'webm', 'mov', 'mkv'],
  'text/*': ['txt', 'csv', 'md', 'html'],
  'image/png': ['png'],
  'image/jpeg': ['jpg', 'jpeg'],
  'image/gif': ['gif'],
  'image/webp': ['webp'],
  'image/svg+xml': ['svg'],
  'audio/mpeg': ['mp3'],
  'audio/ogg': ['ogg'],
  'audio/wav': ['wav'],
  'audio/mp4': ['m4a'],
  'video/mp4': ['mp4'],
  'video/webm': ['webm'],
  'text/plain': ['txt'],
  'text/csv': ['csv'],
  'application/json': ['json'],
  'application/pdf': ['pdf'],
  'application/zip': ['zip'],
};

/// The picker's filter for a page's `accept` (`.png`, `image/*`). Empty
/// shows every file: nothing was asked for, or Windows, which filters by
/// extension only, was asked for a type with no extension known here.
List<XTypeGroup> _pageFileTypes(List<String> accept) {
  final extensions = <String>{
    for (final type in accept)
      if (type.startsWith('.') && type.length > 1) type.substring(1),
  };
  final mimeTypes = [
    for (final type in accept)
      if (type.contains('/')) type,
  ];
  if (defaultTargetPlatform == TargetPlatform.windows) {
    for (final type in mimeTypes) {
      final known = _extensionsOfType[type.toLowerCase()];
      if (known == null) return const [];
      extensions.addAll(known);
    }
    mimeTypes.clear();
  }
  if (extensions.isEmpty && mimeTypes.isEmpty) return const [];
  return [
    XTypeGroup(
      label: 'files',
      extensions: extensions.isEmpty ? null : [...extensions],
      mimeTypes: mimeTypes.isEmpty ? null : mimeTypes,
    ),
  ];
}

/// The app's file picker for a plugin page: [accept] as the page gave it,
/// [multiple] or one file. Empty when nothing was picked.
Future<List<String>> pickFilesForPage({
  required bool multiple,
  required List<String> accept,
}) async {
  final groups = _pageFileTypes(accept);
  if (multiple) {
    final files = await openFiles(acceptedTypeGroups: groups);
    return [for (final file in files) file.path];
  }
  final file = await openFile(acceptedTypeGroups: groups);
  return file == null ? const [] : [file.path];
}
