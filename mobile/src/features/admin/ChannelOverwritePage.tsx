// One role's or member's permissions in a channel (desktop: the
// Permissions tab of channel_editor.dart): every permission a channel can
// allow or deny, each Deny · Inherit · Allow, saved on touch. What a
// control shows is the store's live channel, with a touch on its way to the
// server shown until it settles; a refusal is a toast with the server's
// words, and the control shows the channel as it is again.
import { ChannelKind, OverwriteTarget } from '@opencord/core-native';
import { router } from 'expo-router';
import { useCallback, useRef, useState } from 'react';
import { Platform, StyleSheet, View } from 'react-native';

import { refusalSentence, report } from '@/core';
import { chooseOverwriteState, removeOverwrite } from '@/state/actions/channelOverwrites';
import { confirm, EmptyState, Segmented, SettingsList, SettingsRow, SettingsSection, space, Text } from '@/ui';

import { channelLabel, targetName, useChannelPermissionsData, type ChannelPermissionsData } from './channelPermissionsData';
import { findOverwrite, OVERWRITE_CHOICES, overwriteState, type OverwriteChoice, type OverwriteTargetRef } from './overwrites';
import { permissionGroups, permissionTitle, type PermissionInfo } from './permissionInfo';
import { useLive } from './useLive';

/** The desktop's groups with only what a channel can allow or deny; groups left empty go. */
const CHANNEL_GROUPS = permissionGroups
  .map((group) => ({ title: group.title, permissions: group.permissions.filter((permission) => permission.perChannel) }))
  .filter((group) => group.permissions.length > 0);

export const CATEGORY_SENTENCE = 'These apply to the category itself; the channels in it keep their own.';
export const READ_ONLY_SENTENCE = 'You need Manage roles here to change these.';

/** The desktop's sentence over the controls, whole. */
function headerSentence(data: ChannelPermissionsData, target: OverwriteTargetRef, everyone: boolean): string {
  return [
    data.channel.kind === ChannelKind.Category ? CATEGORY_SENTENCE : null,
    everyone
      ? 'What everyone may do here, unless a role or member says otherwise.'
      : `Allow or deny for ${targetName(data, target)} here. Inherit keeps what their roles say.`,
    data.editable ? null : READ_ONLY_SENTENCE,
  ]
    .filter((part) => part !== null)
    .join(' ');
}

/** A touch on its way to the server: its choice, and which touch it was. */
interface Pending {
  choice: OverwriteChoice;
  touch: number;
}

export interface ChannelOverwritePageProps {
  serverKey: string;
  channelId: string;
  target: OverwriteTargetRef;
}

export function ChannelOverwritePage({ serverKey, channelId, target }: ChannelOverwritePageProps) {
  const data = useChannelPermissionsData(serverKey, channelId);
  const [pending, setPending] = useState<ReadonlyMap<string, Pending>>(new Map());
  const touches = useRef(0);
  const live = useLive();

  const choose = useCallback(
    (name: string, choice: OverwriteChoice) => {
      touches.current += 1;
      const touch = touches.current;
      setPending((current) => new Map(current).set(name, { choice, touch }));
      report(
        chooseOverwriteState(serverKey, channelId, target, name, choice).finally(() => {
          // A later touch on the same permission keeps its own.
          setPending((current) => {
            if (current.get(name)?.touch !== touch) return current;
            const next = new Map(current);
            next.delete(name);
            return next;
          });
        }),
        'save channel overwrite',
        refusalSentence,
      );
    },
    [channelId, serverKey, target],
  );

  if (!data) return <EmptyState title="That's gone. It may have been deleted." />;
  const everyone = target.kind === OverwriteTarget.Role && target.id === data.everyoneRoleId;
  const overwrite = findOverwrite(data.channel.overwrites, target);
  const name = targetName(data, target);

  const remove = () => {
    const confirmTitle = everyone ? 'Reset' : 'Remove';
    const onConfirm = () =>
      report(
        removeOverwrite(serverKey, channelId, target).then(() => {
          // Gone from the list: back to it. @everyone stays listed, all Inherit.
          if (!everyone && live.current) router.back();
        }),
        'remove channel overwrite',
        refusalSentence,
      );
    // Lifting a View channels denial shows the channel, and its history, to
    // everyone it covers: the desktop's question, word for word.
    if (overwrite && overwriteState(overwrite, 'VIEW_CHANNEL') === 'deny') {
      const channel = channelLabel(data.channel);
      confirm({
        title: everyone ? `Make ${channel} visible to everyone?` : `Let ${name} see ${channel}?`,
        message: everyone ? 'Everyone on the server will see it and can read its history.' : 'They will see it and can read its history.',
        confirmTitle: everyone ? 'Make visible' : 'Remove',
        destructive: true,
        onConfirm,
      });
      return;
    }
    // New on the phone: the desktop asks only in the case above.
    confirm({
      title: everyone ? 'Reset to inherit?' : `Remove ${name}?`,
      message: everyone ? 'Every permission here goes back to Inherit.' : 'Every permission here goes back to what their roles say.',
      confirmTitle,
      destructive: true,
      onConfirm,
    });
  };

  return (
    <SettingsList>
      <PermissionsSentence text={headerSentence(data, target, everyone)} />
      {CHANNEL_GROUPS.map((group) => (
        <SettingsSection key={group.title} title={group.title}>
          {group.permissions.map((permission) => (
            <PermissionRow
              key={permission.name}
              permission={permission}
              value={pending.get(permission.name)?.choice ?? overwriteState(overwrite, permission.name)}
              onChoose={data.editable ? choose : null}
            />
          ))}
        </SettingsSection>
      ))}
      {overwrite && data.editable && (
        <SettingsSection>
          <SettingsRow kind="destructive" label={everyone ? 'Reset to inherit' : `Remove ${name}`} onPress={remove} />
        </SettingsSection>
      )}
    </SettingsList>
  );
}

/** A page's sentence over its sections, in line with their titles. */
export function PermissionsSentence({ text }: { text: string }) {
  return (
    <Text variant="footnote" color="textSecondary" style={styles.sentence}>
      {text}
    </Text>
  );
}

interface PermissionRowProps {
  permission: PermissionInfo;
  value: OverwriteChoice;
  /** Null when the user may only look. */
  onChoose: ((name: string, choice: OverwriteChoice) => void) | null;
}

function PermissionRow({ permission, value, onChoose }: PermissionRowProps) {
  const index = OVERWRITE_CHOICES.findIndex((entry) => entry.choice === value);
  return (
    <View testID={`permission-${permission.name}`} style={styles.row}>
      <View style={styles.titles}>
        <Text variant="body" style={styles.title}>
          {permissionTitle(permission)}
        </Text>
        {onChoose === null && (
          <Text variant="body" color="textMuted">
            {OVERWRITE_CHOICES[index]?.label}
          </Text>
        )}
      </View>
      <Text variant="footnote" color="textMuted">
        {permission.description}
      </Text>
      {onChoose !== null && (
        <View style={styles.control}>
          <Segmented
            values={OVERWRITE_CHOICES.map((entry) => entry.label)}
            index={index}
            onChange={(position) => {
              const chosen = OVERWRITE_CHOICES[position]?.choice;
              if (chosen !== undefined && chosen !== value) onChoose(permission.name, chosen);
            }}
          />
        </View>
      )}
    </View>
  );
}

const styles = StyleSheet.create({
  // In line with the sections' titles: inside iOS's inset cards, at Android's row edge.
  sentence: { paddingHorizontal: Platform.OS === 'ios' ? space.lg * 2 : space.lg, paddingTop: space.lg },
  row: { paddingHorizontal: space.lg, paddingVertical: space.md, gap: space.xs },
  titles: { flexDirection: 'row', alignItems: 'center', gap: space.md },
  title: { flex: 1 },
  control: { paddingTop: space.sm },
});
