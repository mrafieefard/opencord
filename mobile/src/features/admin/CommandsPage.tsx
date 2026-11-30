// Server settings → Commands (desktop: commands_page.dart): each command on
// or off, grouped by where it comes from: Opencord's own by feature, then
// one group per plugin. A switch saves when touched (design §6.2).
//
// - The list comes from `command_settings` (every command, on or off) when
//   the page opens and after each CommandsUpdated; a load that finishes
//   after a touch doesn't undo it (only the latest load counts, and a
//   touched switch shows its value until its call settles).
// - Names repeat across sources, so such a command shows its source under
//   its name.
// - Where a command is allowed and where results go are the desktop's
//   (not P4's): this page switches commands on and off.
import { MobileError, MobileError_Tags, type CommandListRecord, type CommandRecord, type PluginUserRecord } from '@opencord/core-native';
import { useCallback, useEffect, useRef, useState } from 'react';
import { ActivityIndicator, StyleSheet, View } from 'react-native';

import { getCore, refusalSentence } from '@/core';
import { SourceIcon } from '@/features/chat/commands/SourceIcon';
import { inTurn } from '@/state/actions/inTurn';
import { useAppStore } from '@/state/store';
import { Button, EmptyState, SettingsList, SettingsRow, SettingsSection, space } from '@/ui';

import { FieldError, GONE } from './RolePage';
import { usePending } from './usePending';

export const LOAD_FAILED = 'The commands could not be loaded.';
export const MUSIC_FOOTER = 'Music commands show only while music is set up. /volume and /music are the app’s own and always work.';
const FEATURES: Record<string, string> = { music: 'Music' };

export interface CommandGroup {
  key: string;
  title: string;
  /** The plugin's source, or null for Opencord's own. */
  source: { id: string; name: string; avatarHash?: string } | null;
  commands: CommandRecord[];
}

/** Opencord's commands by feature, then one group per plugin, in the order they come. */
export function groupCommands(list: CommandListRecord, pluginUsers: readonly PluginUserRecord[]): CommandGroup[] {
  const groups = new Map<string, CommandGroup>();
  for (const command of list.commands) {
    const plugin = command.source !== '';
    const key = plugin ? command.source : command.feature;
    let group = groups.get(key);
    if (!group) {
      const pluginId = command.source.slice('plugin:'.length);
      const user = plugin ? pluginUsers.find((each) => each.pluginId === pluginId) : undefined;
      const name = plugin ? (user?.name ?? pluginId) : (FEATURES[command.feature] ?? command.feature);
      group = { key, title: name, source: plugin ? { id: command.source, name, avatarHash: user?.avatarHash } : null, commands: [] };
      groups.set(key, group);
    }
    group.commands.push(command);
  }
  return [...groups.values()];
}

const keyOf = (command: Pick<CommandRecord, 'source' | 'name'>) => `${command.source}\n${command.name}`;

export function CommandsPage({ serverKey }: { serverKey: string }) {
  const snapshot = useAppStore((state) => state.servers[serverKey]?.snapshot);
  const commandsNow = snapshot?.commands;
  const [loaded, setLoaded] = useState<{ list: CommandListRecord | null; error: string | null }>({ list: null, error: null });
  const loads = useRef(0);
  const { shown, touch } = usePending();

  const load = useCallback(() => {
    loads.current += 1;
    const mine = loads.current;
    getCore()
      .commandSettings(serverKey)
      .then(
        (list) => {
          if (loads.current === mine) setLoaded({ list, error: null });
        },
        (error: unknown) => {
          if (loads.current !== mine) return;
          const server = MobileError.instanceOf(error) && error.tag === MobileError_Tags.Server;
          setLoaded((current) => ({ list: current.list, error: server ? refusalSentence(error) : LOAD_FAILED }));
        },
      );
  }, [serverKey]);

  // When the page opens, and after each CommandsUpdated (it replaces the snapshot's list).
  useEffect(() => {
    load();
  }, [load, commandsNow]);

  if (!snapshot) return <EmptyState title={GONE} />;
  if (loaded.list === null) {
    return (
      <SettingsList>
        {loaded.error === null ? (
          <View style={styles.center}>
            <ActivityIndicator />
          </View>
        ) : (
          <View style={styles.center}>
            <FieldError text={loaded.error} />
            <Button title="Try again" variant="secondary" onPress={load} />
          </View>
        )}
      </SettingsList>
    );
  }

  const list = loaded.list;
  const counts = new Map<string, number>();
  for (const command of list.commands) counts.set(command.name, (counts.get(command.name) ?? 0) + 1);
  const groups = groupCommands(list, snapshot.pluginUsers);

  const switchTo = (command: CommandRecord, enabled: boolean) =>
    touch(
      keyOf(command),
      enabled,
      () =>
        inTurn(`commands\n${serverKey}`, async () => {
          const next = await getCore().updateCommandSettings(serverKey, { source: command.source, name: command.name, enabled });
          // The reply is the whole list as the server has it.
          loads.current += 1;
          setLoaded({ list: next, error: null });
        }),
      'save command',
    );

  return (
    <SettingsList>
      {loaded.error !== null && <FieldError text={loaded.error} />}
      {groups.map((group) => (
        <SettingsSection
          key={group.key}
          title={group.title}
          titleLeading={group.source ? <SourceIcon serverKey={serverKey} source={group.source} size={16} radius={5} /> : undefined}
          footer={group.key === 'music' ? MUSIC_FOOTER : undefined}
        >
          {group.commands.map((command) => (
            <SettingsRow
              key={keyOf(command)}
              kind="switch"
              label={`/${command.name}`}
              detail={detailOf(command, (counts.get(command.name) ?? 0) > 1, group.title)}
              value={shown(keyOf(command), command.enabled)}
              onChange={(enabled) => switchTo(command, enabled)}
            />
          ))}
        </SettingsSection>
      ))}
    </SettingsList>
  );
}

function detailOf(command: CommandRecord, repeated: boolean, sourceName: string): string {
  const what = command.permissionSummary === '' ? command.description : `${command.description} · ${command.permissionSummary}`;
  return repeated ? `${sourceName} · ${what}` : what;
}

const styles = StyleSheet.create({ center: { alignItems: 'stretch', padding: space.xxl, gap: space.md } });
