import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:opencord/core/format.dart';
import 'package:opencord/core/providers/plugin_views.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/ui/widgets/inline_error.dart';
import 'package:opencord/ui/widgets/oc_button.dart';
import 'package:opencord/ui/widgets/settings.dart';
import 'package:opencord/ui/widgets/toast.dart';

/// Privacy → Plugins: what this device agreed to for each plugin, and its
/// dialogs. Each change takes effect at once; the save bar isn't involved.
class PluginSettingsSection extends ConsumerStatefulWidget {
  const PluginSettingsSection({super.key});

  @override
  ConsumerState<PluginSettingsSection> createState() =>
      _PluginSettingsSectionState();
}

class _PluginSettingsSectionState extends ConsumerState<PluginSettingsSection> {
  List<PluginSetting>? _settings;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final settings = await ref.read(repositoryProvider).pluginSettings();
      if (mounted) setState(() => _settings = settings);
    } on RepoException catch (error) {
      if (mounted) setState(() => _error = error.message);
    }
  }

  Future<void> _act(Future<void> Function() action) async {
    try {
      await action();
    } on RepoException catch (error) {
      if (mounted) showOcToast(context, error.message);
    }
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final data = ref.read(pluginWebDataProvider);
    final settings = _settings;
    return SettingsSection(
      title: 'Plugins',
      children: [
        if (_error case final error?)
          InlineError(error)
        else if (settings == null)
          const SettingsRow(title: 'Loading…')
        else if (settings.isEmpty)
          const SettingsRow(title: 'No plugin settings yet.')
        else
          for (final setting in settings) ...[
            SettingsRow(
              title: '${setting.pluginName} on ${setting.serverName}',
              subtitle: setting.agreed ? 'Agreed to its websites' : null,
              trailing: setting.agreed
                  ? OcButton(
                      label: 'Remove',
                      dense: true,
                      onPressed: () => _act(
                        () => data.forgetWebsites(
                          setting.server,
                          setting.pluginId,
                        ),
                      ),
                    )
                  : null,
            ),
            SettingsSwitchRow(
              title: 'Allow dialogs',
              value: setting.dialogsAllowed,
              onChanged: (allowed) => _act(
                () => data.setDialogsAllowed(
                  setting.server,
                  setting.pluginId,
                  allowed,
                ),
              ),
            ),
          ],
      ],
    );
  }
}

/// Windows & behavior → Plugin storage: what each plugin's pages keep on
/// this device, its size, and Clear.
class PluginStorageSection extends ConsumerStatefulWidget {
  const PluginStorageSection({super.key});

  @override
  ConsumerState<PluginStorageSection> createState() =>
      _PluginStorageSectionState();
}

class _PluginStorageSectionState extends ConsumerState<PluginStorageSection> {
  List<WebStorage>? _storages;
  final _sizes = <String, int?>{};
  final _clearing = <String>{};
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final storages = await ref.read(repositoryProvider).webStorages();
      if (!mounted) return;
      setState(() => _storages = storages);
      final data = ref.read(pluginWebDataProvider);
      for (final storage in storages) {
        int? size;
        try {
          size = await data.sizeOf(storage.storageId);
        } on Object {
          // The system can't tell: shown as unknown.
          size = null;
        }
        if (!mounted) return;
        setState(() => _sizes[storage.storageId] = size);
      }
    } on RepoException catch (error) {
      if (mounted) setState(() => _error = error.message);
    }
  }

  Future<void> _clear(WebStorage storage) async {
    setState(() => _clearing.add(storage.storageId));
    try {
      await ref.read(pluginWebDataProvider).clear(storage);
      if (mounted) {
        showOcToast(context, "${storage.pluginName}'s storage cleared");
      }
    } on Object catch (error) {
      if (mounted) {
        showOcToast(
          context,
          error is RepoException ? error.message : 'Clearing failed',
        );
      }
    } finally {
      if (mounted) setState(() => _clearing.remove(storage.storageId));
    }
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final storages = _storages;
    return SettingsSection(
      title: 'Plugin storage',
      footer:
          'What plugins keep on this device for their pages. Leaving a '
          'server or uninstalling a plugin clears it.',
      children: [
        if (_error case final error?)
          InlineError(error)
        else if (storages == null)
          const SettingsRow(title: 'Calculating…')
        else if (storages.isEmpty)
          const SettingsRow(title: 'No plugin has stored anything.')
        else
          for (final storage in storages)
            SettingsRow(
              title: '${storage.pluginName} on ${storage.serverName}',
              subtitle: switch (_sizes[storage.storageId]) {
                final size? => formatFileSize(size),
                null => '—',
              },
              trailing: OcButton(
                label: 'Clear',
                dense: true,
                busy: _clearing.contains(storage.storageId),
                onPressed: () => _clear(storage),
              ),
            ),
      ],
    );
  }
}
