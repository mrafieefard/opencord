// Server settings → Bans (desktop: invites_bans_pages.dart): who is banned,
// since when and why, and Unban (asked first, with the desktop's words).
import type { BanRecord } from '@opencord/core-native';
import { useCallback, useRef, useState } from 'react';
import { ActivityIndicator, StyleSheet, View } from 'react-native';
import { useFocusEffect } from 'expo-router';

import { getCore, refusalSentence, report } from '@/core';
import { longDate } from '@/features/servers/formatTime';
import { useImageFile } from '@/features/servers/useImageFile';
import { useAppStore } from '@/state/store';
import { Avatar, Button, confirm, EmptyState, SettingsList, SettingsSection, space, Text, Row } from '@/ui';

import { FieldError, GONE } from './RolePage';

export const NO_BANS = 'No one is banned.';
export const LOAD_FAILED = 'The bans could not be loaded.';

/** `Since <date>`, then the reason when there is one (desktop). */
export function banLine(ban: Pick<BanRecord, 'createdAtMs' | 'reason'>): string {
  return ['Since ' + longDate(ban.createdAtMs), ...(ban.reason ? [ban.reason] : [])].join(' · ');
}

export function BansPage({ serverKey }: { serverKey: string }) {
  const snapshot = useAppStore((state) => state.servers[serverKey]?.snapshot);
  const [bans, setBans] = useState<BanRecord[] | null>(null);
  const [error, setError] = useState<string | null>(null);
  const loads = useRef(0);

  const load = useCallback(() => {
    loads.current += 1;
    const mine = loads.current;
    getCore()
      .fetchBans(serverKey)
      .then(
        (list) => {
          if (loads.current !== mine) return;
          setBans(list);
          setError(null);
        },
        (failure: unknown) => {
          if (loads.current !== mine) return;
          setError(refusalSentence(failure) || LOAD_FAILED);
        },
      );
  }, [serverKey]);
  useFocusEffect(load);

  if (!snapshot) return <EmptyState title={GONE} />;

  const unban = (ban: BanRecord) =>
    confirm({
      title: `Unban ${ban.user.displayName}?`,
      message: 'They can join again with an invite.',
      confirmTitle: 'Unban',
      onConfirm: () =>
        report(
          getCore()
            .unbanMember(serverKey, ban.user.id)
            .then(() => {
              // A later load must not bring the row back: this answer is newer than any in flight.
              loads.current += 1;
              setBans((current) => (current ?? []).filter((entry) => entry.user.id !== ban.user.id));
            }),
          'unban member',
          refusalSentence,
        ),
    });

  return (
    <SettingsList>
      {error !== null && (
        <View style={styles.pad}>
          <FieldError text={error} />
          <Button title="Try again" variant="secondary" onPress={load} />
        </View>
      )}
      {bans === null && error === null && (
        <View style={styles.center}>
          <ActivityIndicator />
        </View>
      )}
      {bans !== null && bans.length === 0 && (
        <View style={styles.pad}>
          <Text variant="footnote" color="textMuted">
            {NO_BANS}
          </Text>
        </View>
      )}
      {bans !== null && bans.length > 0 && (
        <SettingsSection>
          {bans.map((ban) => (
            <BanRow key={ban.user.id} serverKey={serverKey} ban={ban} onUnban={() => unban(ban)} />
          ))}
        </SettingsSection>
      )}
    </SettingsList>
  );
}

function BanRow({ serverKey, ban, onUnban }: { serverKey: string; ban: BanRecord; onUnban: () => void }) {
  const file = useImageFile(serverKey, ban.user.avatarHash);
  return (
    <Row accessibilityLabel={ban.user.displayName} height={72} style={styles.row}>
      <Avatar name={ban.user.displayName} file={file} size={36} />
      <View style={styles.text}>
        <Text variant="body" numberOfLines={1}>
          {ban.user.displayName}
        </Text>
        <Text variant="footnote" color="textMuted" numberOfLines={2}>
          {banLine(ban)}
        </Text>
      </View>
      <Button title="Unban" variant="secondary" onPress={onUnban} />
    </Row>
  );
}

const styles = StyleSheet.create({
  row: { paddingHorizontal: space.lg },
  text: { flex: 1, marginHorizontal: space.md },
  pad: { padding: space.lg, gap: space.md },
  center: { padding: space.xxl, alignItems: 'center' },
});
