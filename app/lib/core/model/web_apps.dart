import 'package:flutter/foundation.dart';

/// A website in a plugin's list: one its screens connect to, or, kept with
/// `frame:` before its name (`web.frames`), one they show in a frame.
({String host, bool framed}) websiteOf(String entry) =>
    entry.startsWith('frame:')
    ? (host: entry.substring('frame:'.length), framed: true)
    : (host: entry, framed: false);

/// Said under a framed website, to admins and to viewers.
const framedWebsiteNote = 'Shown inside the screen, running its own code';

/// What a plugin's web app is, shown before someone agrees to the websites
/// it connects to (web apps design §7).
@immutable
class WebAppInfo {
  const WebAppInfo({
    required this.pluginId,
    required this.name,
    required this.author,
    this.iconHash,
    this.verified = false,
    this.domains = const [],
  });

  final String pluginId;
  final String name;
  final String author;
  final String? iconHash;
  final bool verified;

  /// The websites an admin approved, which the page may reach.
  final List<String> domains;
}

/// What opening a plugin view gave.
sealed class ViewOpen {
  const ViewOpen();
}

/// A web app to show: its storage, its origin and its first page.
final class ViewOpenWeb extends ViewOpen {
  const ViewOpenWeb({
    required this.viewId,
    required this.storageId,
    required this.origin,
    required this.entryUrl,
    this.showErrors = false,
    this.dev = false,
  });

  final String viewId;
  final String storageId;
  final String origin;
  final String entryUrl;
  final bool showErrors;

  /// A dev push: the page's developer tools are on.
  final bool dev;
}

/// The person hasn't agreed to this web app's websites yet, or they
/// [changed] since they did.
final class ViewOpenNeedsAgreement extends ViewOpen {
  const ViewOpenNeedsAgreement(this.info, this.changed);

  final WebAppInfo info;
  final bool changed;
}

/// A plugin without a page: its manifest names no `web.entry`. The core
/// sends no `OpenView` for it (Opus, CP1 review: cross-track decision 1).
final class ViewOpenNoScreen extends ViewOpen {
  const ViewOpenNoScreen(this.viewId);
  final String viewId;
}

/// The plugin's API is newer than this app knows.
final class ViewOpenTooOld extends ViewOpen {
  const ViewOpenTooOld(this.viewId);
  final String viewId;
}

/// The plugin still uses an API this app no longer shows.
final class ViewOpenNeedsUpdate extends ViewOpen {
  const ViewOpenNeedsUpdate(this.viewId);
  final String viewId;
}

/// Whether someone agreed to a plugin's websites, before an activity starts.
sealed class AgreementState {
  const AgreementState();
}

final class AgreementCovered extends AgreementState {
  const AgreementCovered();
}

final class AgreementNeeded extends AgreementState {
  const AgreementNeeded(this.info, this.changed);

  final WebAppInfo info;
  final bool changed;
}

/// This device's choices for one plugin's web app (Privacy settings).
@immutable
class PluginSetting {
  const PluginSetting({
    required this.server,
    required this.serverName,
    required this.pluginId,
    required this.pluginName,
    this.agreed = false,
    this.dialogsAllowed = true,
  });

  final String server;
  final String serverName;
  final String pluginId;
  final String pluginName;
  final bool agreed;
  final bool dialogsAllowed;
}

/// A file a page picked through the bridge, named by a token only the core
/// can read.
@immutable
class PickedFile {
  const PickedFile({
    required this.token,
    required this.name,
    required this.type,
    required this.size,
  });

  final String token;
  final String name;
  final String type;
  final int size;
}

/// A web app's stored data on this device (Storage settings).
@immutable
class WebStorage {
  const WebStorage({
    required this.storageId,
    required this.server,
    required this.serverName,
    required this.pluginId,
    required this.pluginName,
  });

  final String storageId;
  final String server;
  final String serverName;
  final String pluginId;
  final String pluginName;
}

/// A file a view uploaded.
@immutable
class UploadedFile {
  const UploadedFile({required this.name, required this.size});

  final String name;
  final int size;
}
