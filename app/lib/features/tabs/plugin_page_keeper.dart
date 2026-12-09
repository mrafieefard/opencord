import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/providers/plugin_views.dart';
import 'package:opencord/features/tabs/voice_tabs.dart';

/// Keeps one plugin page alive per tab: the last plugin channel opened in
/// it. Leaving it for a text channel or another tab leaves the page running,
/// hidden. A page no tab wants any more is let go.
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
      _kept[place] ??= ref.listen(pluginViewProvider(place), (_, _) {});
    }
    return wanted;
  }

  /// The view closes once no widget shows it either.
  void _release(ChannelPlace place) => _kept.remove(place)?.close();
}

final pluginPageKeeperProvider =
    NotifierProvider<PluginPageKeeper, Set<ChannelPlace>>(PluginPageKeeper.new);
