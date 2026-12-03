// Phone P7's developer screen (Task 5): every camera and screen in this
// device's call, each in a native tile, with the size it asked the core for.
// Join a call first. Reached by a deep link: opencord-app://dev/video
import { VideoTile, available } from '@opencord/video-view';
import { useEffect } from 'react';
import { PixelRatio, ScrollView, StyleSheet, View } from 'react-native';
import { useSafeAreaInsets } from 'react-native-safe-area-context';

import { getCore } from '@/core';
import { useAppStore } from '@/state/store';
import { Button, Text, space } from '@/ui';

const TILE_WIDTH = 320;

export default function VideoDev() {
  const insets = useSafeAreaInsets();
  const tracks = useAppStore((state) => state.videoTracks);
  const call = useAppStore((state) => state.call);
  const streams = useAppStore((state) => (call ? state.servers[call.serverKey]?.snapshot?.streams : undefined)) ?? [];
  const list = Object.values(tracks);
  const ratio = PixelRatio.get();
  const shape = list.map((track) => `${track.trackId}:${track.width}x${track.height}`).join(',');

  // Each tile wants what it draws, in pixels; the core asks the node for the
  // layers that fit (a track not named is not received).
  useEffect(() => {
    const wants = list.map((track) => {
      const height = track.width > 0 ? Math.round((TILE_WIDTH * track.height) / track.width) : 180;
      return { trackId: track.trackId, width: Math.round(TILE_WIDTH * ratio), height: Math.round(height * ratio) };
    });
    getCore().videoSetWants(wants);
    return () => getCore().videoSetWants([]);
    // eslint-disable-next-line react-hooks/exhaustive-deps -- `shape` stands for the list's tracks and sizes
  }, [shape, ratio]);

  return (
    <ScrollView contentContainerStyle={[styles.page, { paddingTop: insets.top + space.lg }]}>
      <Text variant="footnote">{`native video: ${available ? 'yes' : 'no'}, tracks: ${list.length}`}</Text>
      {streams.map((stream) => (
        <View key={stream.streamKey} style={styles.item}>
          <Text variant="footnote">{`stream ${stream.streamKey} · ${stream.fps} fps · ${stream.viewerCount} watching`}</Text>
          <View style={styles.row}>
            <Button title="Watch" variant="secondary" onPress={() => void getCore().streamWatch(stream.streamKey, true)} />
            <Button title="Stop" variant="secondary" onPress={() => void getCore().streamWatch(stream.streamKey, false)} />
          </View>
        </View>
      ))}
      {list.length === 0 && <Text variant="callout">Join a call that has a camera on or a screen shared.</Text>}
      {list.map((track) => {
        const height = track.width > 0 ? (TILE_WIDTH * track.height) / track.width : 180;
        return (
          <View key={track.trackId} style={styles.item}>
            <Text variant="footnote">{`${track.kind} · user ${track.userId} · view ${track.viewId ?? 'none'} · ${track.width}x${track.height}`}</Text>
            <VideoTile viewId={track.viewId} fit="contain" style={{ width: TILE_WIDTH, height }} />
          </View>
        );
      })}
    </ScrollView>
  );
}

const styles = StyleSheet.create({
  page: { padding: space.lg, gap: space.lg },
  item: { gap: space.sm },
  row: { flexDirection: 'row', gap: space.sm },
});
