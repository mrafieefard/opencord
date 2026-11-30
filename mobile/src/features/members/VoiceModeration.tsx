// What the user may do to someone in a call, under their profile wherever
// it opens (a call's participant sheet, the members list): server-mute and
// server-deafen as switches, Move to, Disconnect, Block from music. Each
// shows only when `mayActInVoice` allows it (the desktop's menu words). A
// switch saves when touched; a refusal is a toast with the server's words.
import { useEffect, useState } from 'react';
import { StyleSheet, View } from 'react-native';
import type { MusicBlockRecord } from '@opencord/core-native';

import { getCore, refusalSentence, report } from '@/core';
import { usePending } from '@/features/admin/usePending';
import { disconnectFromCall, moveMemberTo, setServerDeafen, setServerMute } from '@/state/actions/voiceModeration';
import { useAppStore } from '@/state/store';
import { Button, confirm, SettingsRow, SettingsSection, space } from '@/ui';

import { actorOf, mayActInVoice, memberContextOf, voiceInputsOf } from './mayActOn';
import { MoveToSheet } from './MoveToSheet';

export function VoiceModeration({ serverKey, userId }: { serverKey: string; userId: string }) {
  const snapshot = useAppStore((state) => state.servers[serverKey]?.snapshot);
  const voice = useAppStore((state) => state.servers[serverKey]?.voice[userId]);
  const [moving, setMoving] = useState(false);
  const [blocks, setBlocks] = useState<MusicBlockRecord[] | null>(null);
  const { shown, touch } = usePending();
  const member = snapshot?.members.find((entry) => entry.user.id === userId);
  const channelId = voice?.channelId;
  const may = snapshot && member ? mayActInVoice(actorOf(snapshot), memberContextOf(snapshot, userId), voiceInputsOf(snapshot, channelId)) : null;
  const canBlock = may?.blockFromMusic ?? false;

  useEffect(() => {
    if (!canBlock) return;
    let live = true;
    report(
      getCore()
        .musicBlocks(serverKey)
        .then((list) => {
          if (live) setBlocks(list);
        }),
      'load music blocks',
      refusalSentence,
    );
    return () => {
      live = false;
    };
  }, [canBlock, serverKey]);

  if (!snapshot || !member || !may) return null;
  const name = member.nickname ?? member.user.displayName;
  const targets = snapshot.channels.filter((channel) => may.move.includes(channel.id)).sort((a, b) => may.move.indexOf(a.id) - may.move.indexOf(b.id));
  const blocked = blocks?.some((block) => block.userId === userId) ?? false;
  if (!may.serverMute && !may.serverDeafen && targets.length === 0 && !may.disconnect && !canBlock) return null;

  const setBlocked = (value: boolean) =>
    report(
      getCore()
        .blockFromMusic(serverKey, userId, value, '')
        .then((list) => setBlocks(list)),
      value ? 'block from music' : 'unblock from music',
      refusalSentence,
    );

  return (
    <View style={styles.box}>
      {(may.serverMute || may.serverDeafen) && voice && channelId !== undefined && (
        <SettingsSection>
          {may.serverMute && (
            <SettingsRow
              kind="switch"
              label="Server mute"
              value={shown('mute', voice?.serverMute ?? false)}
              onChange={(value) => touch('mute', value, () => setServerMute(serverKey, userId, channelId, value).then(() => {}), 'server mute')}
            />
          )}
          {may.serverDeafen && (
            <SettingsRow
              kind="switch"
              label="Server deafen"
              value={shown('deafen', voice?.serverDeaf ?? false)}
              onChange={(value) => touch('deafen', value, () => setServerDeafen(serverKey, userId, channelId, value).then(() => {}), 'server deafen')}
            />
          )}
        </SettingsSection>
      )}
      {targets.length > 0 && channelId !== undefined && (
        <>
          <SettingsSection>
            <SettingsRow kind="link" label="Move to" onPress={() => setMoving((current) => !current)} />
          </SettingsSection>
          {moving && (
            <MoveToSheet
              channels={targets}
              onPick={(toChannelId) => {
                setMoving(false);
                report(moveMemberTo(serverKey, userId, channelId, toChannelId), 'move member', refusalSentence);
              }}
            />
          )}
        </>
      )}
      <View style={styles.buttons}>
        {may.disconnect && channelId !== undefined && (
          <Button title="Disconnect" variant="danger" onPress={() => report(disconnectFromCall(serverKey, userId, channelId), 'disconnect member', refusalSentence)} />
        )}
        {canBlock && blocks !== null && (
          <Button
            title={blocked ? 'Unblock' : 'Block from music'}
            variant="secondary"
            onPress={() => {
              if (blocked) {
                setBlocked(false);
                return;
              }
              confirm({ title: `Block ${name} from music?`, confirmTitle: 'Block', destructive: true, onConfirm: () => setBlocked(true) });
            }}
          />
        )}
      </View>
    </View>
  );
}

const styles = StyleSheet.create({
  box: { gap: space.md },
  buttons: { flexDirection: 'row', gap: space.sm },
});
