// Server settings → Invites (desktop: invites_bans_pages.dart): the server's
// invites with who made each, its uses and when it expires. Create invite
// opens the invite sheet; a row's menu copies its link or code, or revokes it
// (asked first, with the desktop's words). The list is fetched when the page
// opens and again when it is back in view, so an invite just made shows.
import * as Clipboard from 'expo-clipboard';
import type { InviteRecord } from '@opencord/core-native';
import { router, useFocusEffect } from 'expo-router';
import { useCallback, useRef, useState } from 'react';
import { ActivityIndicator, StyleSheet, View } from 'react-native';

import { getCore, refusalSentence, report } from '@/core';
import { memberName } from '@/state/selectors';
import { toast } from '@/state/actions/ui';
import { useAppStore } from '@/state/store';
import { Button, confirm, EmptyState, Icon, Menu, Row, SettingsList, SettingsRow, SettingsSection, space, Text } from '@/ui';

import { FieldError, GONE } from './RolePage';

export const INVITES_FOOTER = 'Links stop working when they expire or reach their limit.';
export const NO_INVITES = 'No invites yet. Create one to bring people in.';
export const LOAD_FAILED = 'The invites could not be loaded.';
const ACTIONS = [
  { id: 'link', title: 'Copy link', icon: 'copy' },
  { id: 'code', title: 'Copy code', icon: 'copy' },
  { id: 'revoke', title: 'Revoke invite', icon: 'delete', destructive: true },
] as const;

/** When an invite ends, as the desktop says it (`expiryLabel`). */
export function expiryLabel(expiresAtMs: number | undefined, nowMs: number): string {
  if (expiresAtMs === undefined) return 'Never';
  const left = expiresAtMs - nowMs;
  if (left <= 0) return 'Expired';
  const plural = (count: number, unit: string) => `in ${count} ${unit}${count === 1 ? '' : 's'}`;
  const minutes = Math.floor(left / 60_000);
  const hours = Math.floor(left / 3_600_000);
  const days = Math.floor(left / 86_400_000);
  if (days >= 1) return plural(days, 'day');
  if (hours >= 1) return plural(hours, 'hour');
  return plural(minutes < 1 ? 1 : minutes, 'minute');
}

export function usesLabel(invite: Pick<InviteRecord, 'uses' | 'maxUses'>): string {
  return invite.maxUses === undefined ? `${invite.uses}` : `${invite.uses} / ${invite.maxUses}`;
}

export function InvitesPage({ serverKey }: { serverKey: string }) {
  const snapshot = useAppStore((state) => state.servers[serverKey]?.snapshot);
  const [invites, setInvites] = useState<InviteRecord[] | null>(null);
  const [error, setError] = useState<string | null>(null);
  // When the list was loaded: "in 2 days" is counted from then.
  const [now, setNow] = useState(() => Date.now());
  const loads = useRef(0);

  const load = useCallback(() => {
    loads.current += 1;
    const mine = loads.current;
    getCore()
      .invitesFetch(serverKey)
      .then(
        (list) => {
          if (loads.current !== mine) return;
          setInvites(list);
          setNow(Date.now());
          setError(null);
        },
        (failure: unknown) => {
          if (loads.current !== mine) return;
          setError(refusalSentence(failure) || LOAD_FAILED);
        },
      );
  }, [serverKey]);
  // When the page opens, and each time it comes back into view.
  useFocusEffect(load);

  if (!snapshot) return <EmptyState title={GONE} />;

  const revoke = (invite: InviteRecord) =>
    confirm({
      title: 'Revoke this invite?',
      message: `The link ${invite.code} stops working for everyone who has it.`,
      confirmTitle: 'Revoke invite',
      destructive: true,
      onConfirm: () =>
        report(
          getCore()
            .inviteRevoke(serverKey, invite.code)
            .then(() => {
              // A later load must not bring it back: this answer is newer than any in flight.
              loads.current += 1;
              setInvites((current) => (current ?? []).filter((entry) => entry.code !== invite.code));
            }),
          'revoke invite',
          refusalSentence,
        ),
    });

  const copy = (text: string, done: string) => report(Clipboard.setStringAsync(text).then(() => toast(done)), 'copy');
  const onAction = (invite: InviteRecord, id: string) => {
    if (id === 'link') copy(invite.link, 'Invite link copied');
    else if (id === 'code') copy(invite.code, 'Invite code copied');
    else if (id === 'revoke') revoke(invite);
  };

  return (
    <SettingsList>
      <SettingsSection footer={INVITES_FOOTER}>
        <SettingsRow kind="action" label="Create invite" onPress={() => router.push(`/server/${serverKey}/invite`)} />
      </SettingsSection>
      {error !== null && (
        <View style={styles.error}>
          <FieldError text={error} />
          <Button title="Try again" variant="secondary" onPress={load} />
        </View>
      )}
      {invites === null && error === null && (
        <View style={styles.center}>
          <ActivityIndicator />
        </View>
      )}
      {invites !== null && invites.length === 0 && (
        <View style={styles.empty}>
          <Text variant="footnote" color="textMuted">
            {NO_INVITES}
          </Text>
        </View>
      )}
      {invites !== null && invites.length > 0 && (
        <SettingsSection>
          {invites.map((invite) => (
            <Menu key={invite.code} actions={[...ACTIONS]} onAction={(id) => onAction(invite, id)} testID={`invite-menu-${invite.code}`}>
              <Row accessibilityLabel={`Invite ${invite.code}`} height={72} style={styles.row}>
                <View style={styles.text}>
                  <Text variant="mono" numberOfLines={1}>
                    {invite.code}
                  </Text>
                  <Text variant="footnote" color="textMuted" numberOfLines={1}>
                    {`Made by ${invite.createdBy === undefined ? 'Someone' : memberName(snapshot, invite.createdBy) ?? 'Someone'} · Uses ${usesLabel(invite)} · Expires ${expiryLabel(invite.expiresAtMs, now)}`}
                  </Text>
                </View>
                <Icon name="more" size={20} color="textMuted" />
              </Row>
            </Menu>
          ))}
        </SettingsSection>
      )}
    </SettingsList>
  );
}

const styles = StyleSheet.create({
  row: { paddingHorizontal: space.lg, gap: space.md },
  text: { flex: 1, gap: space.xs },
  error: { padding: space.lg, gap: space.md },
  center: { padding: space.xxl, alignItems: 'center' },
  empty: { paddingHorizontal: space.lg, paddingVertical: space.lg },
});
