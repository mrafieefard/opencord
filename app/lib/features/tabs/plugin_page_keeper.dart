import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/providers/plugin_views.dart';
import 'package:opencord/features/tabs/voice_tabs.dart';

/// Keeps one plugin page alive per tab: the last plugin channel opened in
/// it. Leaving it for a text channel or another tab leaves the page running,
/// hidden, with a note taken as it goes hidden. A page no tab wants any more
/// is offloaded: its note is taken, then it closes.
class PluginPageKeeper extends Notifier<Set<ChannelPlace>> {
  final _kept = <ChannelPlace, ProviderSubscription<PluginViewController>>{};

  @override
  Set<ChannelPlace> build() {
    // A rebuild closes what the last build listened to.
    _kept.clear();
    ref.listen(voiceTabsProvider, (_, tabs) => state = _keep(tabs));
    return _keep(ref.read(voiceTabsProvider));
  }

  Set<ChannelPlace> _keep(VoiceTabsState tabs) {
    final wanted = {
      for (final tab in tabs.tabs)
        if (tab.pluginPage case final page?)
          ChannelPlace(page.serverKey, page.channelId),
    };
    for (final place in [..._kept.keys]) {
      if (!wanted.contains(place)) _release(place);
    }
    for (final place in wanted) {
      if (_kept.containsKey(place)) continue;
      // A Reload makes a new controller for the place: it's kept too.
      final kept = ref.listen(
        pluginViewProvider(place),
        (_, controller) => controller.kept = true,
      );
      kept.read().kept = true;
      _kept[place] = kept;
    }
    return wanted;
  }

  /// Takes the page's note and closes it; the view closes once no widget
  /// shows it either. A place wanted again meanwhile opens again, from the
  /// note just taken, once the offload is done.
  void _release(ChannelPlace place) {
    final kept = _kept.remove(place);
    if (kept == null) return;
    final controller = kept.read()..kept = false;
    unawaited(
      controller.offload().whenComplete(() {
        if (_kept.containsKey(place) && !controller.isDisposed) {
          unawaited(controller.wake());
        }
        kept.close();
      }),
    );
  }
}

final pluginPageKeeperProvider =
    NotifierProvider<PluginPageKeeper, Set<ChannelPlace>>(PluginPageKeeper.new);
