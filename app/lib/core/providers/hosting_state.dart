import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/model/hosting.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';

/// The server's settings for one server, read while a settings page shows
/// them and read again on a new session.
class HostingNotifier extends AsyncNotifier<HostingSettings> {
  HostingNotifier(this.serverKey);

  final String serverKey;

  OpencordRepository get _repository => ref.read(repositoryProvider);

  @override
  Future<HostingSettings> build() {
    ref.listen(serverProvider(serverKey).select((s) => s.epoch), (
      previous,
      next,
    ) {
      if (previous != null && previous != next) unawaited(_reread());
    });
    return _repository.fetchHostingSettings(serverKey);
  }

  /// Saves [changes] together; a null value goes back to the default. The
  /// state becomes what the server answered, and only then: a refused
  /// change throws to the caller and the old values stay.
  Future<void> change(Map<String, String?> changes) async {
    final settings = await _repository.updateHostingSettings(
      serverKey,
      changes,
    );
    state = AsyncData(settings);
  }

  Future<void> retry() async {
    state = const AsyncLoading();
    state = await AsyncValue.guard(
      () => _repository.fetchHostingSettings(serverKey),
    );
  }

  Future<void> _reread() async {
    try {
      state = AsyncData(await _repository.fetchHostingSettings(serverKey));
    } on RepoException {
      // Reconnecting again; the next session tries once more.
    }
  }
}

final hostingProvider = AsyncNotifierProvider.autoDispose
    .family<HostingNotifier, HostingSettings, String>(HostingNotifier.new);
