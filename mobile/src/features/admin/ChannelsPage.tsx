// A server's channels (desktop: channels_page.dart's list): every channel
// and category in the order the channel list draws them, loose channels
// first, then each category with its channels; a tap opens one, a `+` in the
// header makes a channel or a category.
//
// Every row has a handle (desktop: the drag handle on each tile). A drop is
// worked out by channelOrder.ts and sent once, when the finger lifts: a
// channel that landed under another category (or outside every category)
// is moved there first, then every channel's position goes, from the list
// as the store has it by then (state/actions/channels.ts). Until the server
// answers the list shows the new order; a refusal is a toast with the
// server's words and the list as it was.
import { ChannelKind, type ChannelRecord } from '@opencord/core-native';
import { router, useNavigation, type Href } from 'expo-router';
import { useLayoutEffect, useMemo, useRef, useState } from 'react';
import { Platform, StyleSheet, View } from 'react-native';

import { refusalSentence, report } from '@/core';
import { moveChannel } from '@/state/actions/channels';
import { useAppStore } from '@/state/store';
import { DragList, Icon, IconButton, Menu, Row, SettingsList, SettingsRow, SettingsSection, space, Text } from '@/ui';

import { applyDrop, channelRows, planDrop, type ChannelRow } from './channelOrder';

/** A row's height: the list counts a drag in rows. */
export const CHANNEL_ROW_HEIGHT = 52;

export function channelsRoute(serverKey: string): Href {
  return `/server/${serverKey}/settings/channels`;
}

export function channelRoute(serverKey: string, channelId: string): Href {
  return `/server/${serverKey}/settings/channels/${channelId}`;
}

export type NewKind = 'channel' | 'category';

export function newChannelRoute(serverKey: string, kind: NewKind): Href {
  return `/server/${serverKey}/settings/channels/new?kind=${kind}`;
}

export const CREATE_ACTIONS = [
  { id: 'channel', title: 'Create channel', icon: 'textChannel' },
  { id: 'category', title: 'Create category', icon: 'add' },
] as const;

export const NO_CHANNELS = 'No channels yet.';

export function ChannelsPage({ serverKey }: { serverKey: string }) {
  const navigation = useNavigation();
  const channels = useAppStore((state) => state.servers[serverKey]?.snapshot?.channels);
  // The channels as dropped, while their reorder is on its way.
  const [preview, setPreview] = useState<readonly ChannelRecord[] | null>(null);
  const drops = useRef(0);
  const [dragging, setDragging] = useState(false);

  useLayoutEffect(() => {
    navigation.setOptions({
      headerRight: () => (
        <Menu actions={[...CREATE_ACTIONS]} onAction={(id) => router.push(newChannelRoute(serverKey, id === 'category' ? 'category' : 'channel'))} testID="create-menu">
          <IconButton icon="add" label="Create" onPress={() => {}} />
        </Menu>
      ),
    });
  }, [navigation, serverKey]);

  const shown = preview ?? channels;
  const rows = useMemo(() => (shown ? channelRows(shown) : []), [shown]);

  const drop = (key: string, to: number) => {
    if (!shown) return;
    const plan = planDrop(shown, key, to);
    if (!plan) return;
    drops.current += 1;
    const mine = drops.current;
    setPreview(applyDrop(shown, key, plan));
    report(
      moveChannel(serverKey, key, plan).finally(() => {
        // A later drop keeps its own order shown.
        if (drops.current === mine) setPreview(null);
      }),
      'reorder channels',
      refusalSentence,
    );
  };

  return (
    <SettingsList scrollEnabled={!dragging}>
      {rows.length === 0 ? (
        <View style={styles.empty}>
          <Text variant="footnote" color="textMuted">
            {NO_CHANNELS}
          </Text>
        </View>
      ) : (
        <SettingsSection>
          <DragList
            items={rows}
            keyOf={(row) => row.channel.id}
            rowHeight={CHANNEL_ROW_HEIGHT}
            canDrag={() => true}
            renderRow={(row) => <ChannelRowView serverKey={serverKey} row={row} indented={row.channel.parentId !== undefined && !row.category && rows.some((entry) => entry.channel.id === row.channel.parentId)} />}
            onDrop={drop}
            onDragging={setDragging}
            handleLabel={(row) => `Move ${row.channel.name}`}
            dividerInset={Platform.OS === 'ios' ? space.lg : undefined}
          />
        </SettingsSection>
      )}
      {rows.length === 0 && (
        <SettingsSection>
          <SettingsRow kind="action" label="Create channel" onPress={() => router.push(newChannelRoute(serverKey, 'channel'))} />
          <SettingsRow kind="action" label="Create category" onPress={() => router.push(newChannelRoute(serverKey, 'category'))} />
        </SettingsSection>
      )}
    </SettingsList>
  );
}

function ChannelRowView({ serverKey, row, indented }: { serverKey: string; row: ChannelRow; indented: boolean }) {
  const { channel, category } = row;
  const icon = channel.kind === ChannelKind.Voice ? 'voiceChannel' : channel.kind === ChannelKind.Plugin ? 'extension' : 'textChannel';
  return (
    <Row
      accessibilityLabel={category ? `${channel.name} category` : channel.name}
      height={CHANNEL_ROW_HEIGHT}
      onPress={() => router.push(channelRoute(serverKey, channel.id))}
      style={[styles.row, indented && styles.indented]}
    >
      {!category && (
        <View style={styles.icon}>
          <Icon name={icon} size={18} color="textSecondary" />
        </View>
      )}
      <Text variant={category ? 'caption' : 'body'} color={category ? 'textMuted' : 'text'} numberOfLines={1} style={styles.name}>
        {channel.name}
      </Text>
    </Row>
  );
}

const styles = StyleSheet.create({
  row: { paddingHorizontal: space.lg },
  // A fixed box so the names line up whichever icon a row has, with room before the name.
  icon: { width: 22, marginRight: space.md, alignItems: 'center' },
  indented: { paddingLeft: space.lg + space.xl },
  name: { flex: 1 },
  empty: { paddingHorizontal: space.lg, paddingVertical: space.lg },
});
