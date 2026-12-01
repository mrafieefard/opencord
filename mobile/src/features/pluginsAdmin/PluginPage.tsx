// One plugin (desktop: plugin_page.dart), as one scrolling page: Overview
// (what it is, who signed it), Permissions, Settings (ConfigFields, Task 5),
// Running with Restart, Log (PluginLog, Task 6) and Uninstall. A crashed
// plugin says so at the top with `Start again`; one that's gone (uninstalled
// here or elsewhere) says `Plugin not found.` with `Back to plugins`.
import { PluginState, type PluginRecord } from '@opencord/core-native';
import { router, useNavigation } from 'expo-router';
import { useEffect, useLayoutEffect, useRef, useState, type ReactNode } from 'react';
import { ActivityIndicator, StyleSheet, View } from 'react-native';

import { refusalSentence, report } from '@/core';
import { FieldError } from '@/features/admin/RolePage';
import { longDate } from '@/features/servers/formatTime';
import { grantPermissions, loadPlugins, restartPluginNow, runPlugin, uninstallPluginNow } from '@/state/actions/plugins';
import { dropLog } from '@/state/actions/pluginLog';
import { toast } from '@/state/actions/ui';
import { useAppStore } from '@/state/store';
import { Button, confirm, EmptyState, Row, SettingsList, SettingsRow, SettingsSection, space, Text } from '@/ui';

import { DomainList, grantedToSend, initialGrants, PermissionSwitches, signatureLabel, SignatureNotice, githubPath } from './pluginParts';
import { PluginLog } from './PluginLog';
import { PluginSettings } from './PluginSettings';
import { pluginsRoute } from './PluginsPage';

export const CRASHED = 'Plugin has crashed';
export const NOT_FOUND = 'Plugin not found.';

export function formatBytes(bytes: number): string {
  if (bytes < 1024) return `${bytes} B`;
  const units = ['KB', 'MB', 'GB'];
  let value = bytes / 1024;
  let unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit += 1;
  }
  return `${value < 10 ? value.toFixed(1) : Math.round(value)} ${units[unit]}`;
}

export function PluginPage({ serverKey, pluginId, children }: { serverKey: string; pluginId: string; children?: (plugin: PluginRecord) => ReactNode }) {
  const navigation = useNavigation();
  const entry = useAppStore((state) => state.pluginsAdmin[serverKey]);
  const plugin = entry?.plugins?.find((item) => item.id === pluginId);
  const [error, setError] = useState<string | null>(null);
  const [deleteData, setDeleteData] = useState(false);
  const [busy, setBusy] = useState(false);
  const loading = useRef(false);

  // Opened without the list (a link, a rebuilt screen): fetch it once.
  useEffect(() => {
    if (entry?.plugins || loading.current) return;
    loading.current = true;
    loadPlugins(serverKey).catch((failure: unknown) => setError(refusalSentence(failure)));
  }, [entry, serverKey]);

  useLayoutEffect(() => {
    if (plugin) navigation.setOptions({ title: plugin.name });
  }, [navigation, plugin?.name]); // eslint-disable-line react-hooks/exhaustive-deps

  if (!plugin) {
    if (!entry?.plugins && error === null) {
      return (
        <View style={styles.center}>
          <ActivityIndicator />
        </View>
      );
    }
    return (
      <View style={styles.gone}>
        <EmptyState title={error ?? NOT_FOUND} />
        <Button title="Back to plugins" variant="secondary" onPress={() => router.replace(pluginsRoute(serverKey))} />
      </View>
    );
  }

  const run = (work: Promise<unknown>, context: string, done?: string) => {
    setBusy(true);
    report(
      work
        .then(() => {
          if (done) toast(done);
        })
        .finally(() => setBusy(false)),
      context,
      refusalSentence,
    );
  };

  const grants = initialGrants(plugin.permissions);
  const setGrant = (name: string, on: boolean) => run(grantPermissions(serverKey, plugin.id, grantedToSend(plugin.permissions, { ...grants, [name]: on })), 'set plugin permissions');
  const running = plugin.state === PluginState.Running || plugin.state === PluginState.Starting;

  const uninstall = () =>
    confirm({
      title: `Uninstall ${plugin.name}?`,
      message: `Are you sure you want to uninstall ${plugin.name}?`,
      confirmTitle: 'Uninstall',
      destructive: true,
      onConfirm: () => {
        setBusy(true);
        uninstallPluginNow(serverKey, plugin.id, deleteData)
          .then(() => {
            dropLog(serverKey, plugin.id);
            router.replace(pluginsRoute(serverKey));
          })
          .catch((failure: unknown) => setError(refusalSentence(failure)))
          .finally(() => setBusy(false));
      },
    });

  return (
    <SettingsList>
      {plugin.state === PluginState.Crashed && (
        <View style={styles.crashed}>
          <Text variant="headline">{CRASHED}</Text>
          {plugin.statusReason !== '' && (
            <Text variant="footnote" color="textSecondary">
              {plugin.statusReason}
            </Text>
          )}
          <Button title="Start again" variant="secondary" disabled={busy} onPress={() => run(runPlugin(serverKey, plugin.id, true), 'start plugin')} />
        </View>
      )}
      {error !== null && <FieldError text={error} />}

      <SettingsSection title="Overview">
        {plugin.description !== '' && (
          <View style={styles.pad}>
            <Text variant="body">{plugin.description}</Text>
          </View>
        )}
        <Detail label="Version" value={plugin.version} />
        <Detail label="Author" value={plugin.author} />
        {plugin.github !== '' && <Detail label="GitHub" value={githubPath(plugin.github)} />}
        {plugin.license !== '' && <Detail label="Licence" value={plugin.license} />}
        <Detail label="Signature" value={signatureLabel(plugin)} />
        {plugin.keyFingerprint !== '' && <Detail label="Key fingerprint" value={plugin.keyFingerprint} mono />}
        <Detail label="Installed" value={longDate(plugin.installedAtMs)} />
        <Detail label="Updated" value={longDate(plugin.updatedAtMs)} />
        <Detail label="Storage usage" value={formatBytes(plugin.databaseBytes + plugin.filesBytes)} />
      </SettingsSection>
      <SignatureNotice plugin={plugin} />

      <PermissionSwitches permissions={plugin.permissions} grants={grants} onChange={setGrant} disabled={busy} />
      <DomainList domains={plugin.domains} />

      {/* Another device saving settings remounts the fields, so they start from what is saved. */}
      <PluginSettings key={plugin.config.map((value) => `${value.key}=${value.value}:${value.hasValue}`).join('|')} serverKey={serverKey} plugin={plugin} />
      {children?.(plugin)}

      <SettingsSection title="Running">
        <SettingsRow
          kind="switch"
          label="Running"
          value={running}
          disabled={busy}
          onChange={(on) => run(runPlugin(serverKey, plugin.id, on), 'set plugin running')}
        />
        <View style={styles.buttons}>
          <Button title="Restart" variant="secondary" disabled={busy} onPress={() => run(restartPluginNow(serverKey, plugin.id), 'restart plugin', 'Plugin restarted')} />
        </View>
      </SettingsSection>

      <PluginLog serverKey={serverKey} pluginId={plugin.id} />

      <SettingsSection title="Uninstall">
        <SettingsRow kind="switch" label="Also delete its data and files" value={deleteData} onChange={setDeleteData} />
        <View style={styles.buttons}>
          <Button title="Uninstall" variant="danger" disabled={busy} onPress={uninstall} />
        </View>
      </SettingsSection>
    </SettingsList>
  );
}

function Detail({ label, value, mono = false }: { label: string; value: string; mono?: boolean }) {
  return (
    <Row accessibilityLabel={`${label}, ${value}`} height={44} style={styles.detail}>
      <Text variant="body" style={styles.label}>
        {label}
      </Text>
      <Text variant={mono ? 'mono' : 'body'} color="textSecondary" numberOfLines={1} style={styles.value}>
        {value}
      </Text>
    </Row>
  );
}

const styles = StyleSheet.create({
  center: { padding: space.xxxl, alignItems: 'center' },
  gone: { flex: 1, alignItems: 'center', justifyContent: 'center', gap: space.md, padding: space.lg },
  crashed: { padding: space.lg, gap: space.sm },
  pad: { paddingHorizontal: space.lg, paddingVertical: space.md },
  buttons: { flexDirection: 'row', gap: space.sm, paddingHorizontal: space.lg, paddingVertical: space.md },
  detail: { paddingHorizontal: space.lg },
  label: { flex: 1 },
  value: { flexShrink: 1, textAlign: 'right' },
});
