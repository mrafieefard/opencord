// A screen share, full screen (phone P7). Opening it asks the core to receive
// the share (`streamWatch`); leaving stops it, so nobody pays for a picture
// nobody is looking at. The device may turn to landscape here as anywhere in
// the app. The share's sound has its own volume and mute, for this device only.
import { useEffect, useState } from 'react';
import { StyleSheet, View, useWindowDimensions } from 'react-native';
import { useSafeAreaInsets } from 'react-native-safe-area-context';
import { router } from 'expo-router';

import { getCore, report } from '@/core';
import { setStreamMute, setStreamVolume } from '@/state/actions/voice';
import { useChannelStreams, useScreenTrack, useVoiceMembers } from '@/state/selectors';
import { EmptyState, IconButton, Slider, Text, space, useTheme } from '@/ui';

import { canDraw, VideoTile } from './VideoTile';
import { useVideoWants } from './videoWants';

export interface StreamPageProps {
  serverKey: string;
  /** `stream:<channel>:<user>`. */
  streamKey: string;
}

/** The channel and sharer a stream key names, or null when it is not one. */
export function parseStreamKey(streamKey: string): { channelId: string; userId: string } | null {
  const [prefix, channelId, userId, extra] = streamKey.split(':');
  return prefix === 'stream' && channelId && userId && extra === undefined ? { channelId, userId } : null;
}

export function StreamPage({ serverKey, streamKey }: StreamPageProps) {
  const { colors } = useTheme();
  const insets = useSafeAreaInsets();
  const { width, height } = useWindowDimensions();
  const parsed = parseStreamKey(streamKey);
  const channelId = parsed?.channelId ?? '';
  const userId = parsed?.userId ?? '';
  const live = useChannelStreams(serverKey, channelId).find((stream) => stream.streamKey === streamKey);
  const track = useScreenTrack(serverKey, channelId, userId);
  const sharer = useVoiceMembers(serverKey, channelId).find((member) => member.userId === userId);
  const [volume, setVolume] = useState(1);
  const [muted, setMuted] = useState(false);
  // The view id that waits for one of the phone's decoders (all in use by camera tiles).
  const [waitingView, setWaitingView] = useState<string | null>(null);
  const viewId = canDraw(track) ? track.viewId : undefined;
  const waiting = viewId !== undefined && waitingView === viewId;

  // Watching lasts as long as the page is open.
  useEffect(() => {
    if (!live) return undefined;
    report(getCore().streamWatch(streamKey, true), 'watch stream');
    return () => report(getCore().streamWatch(streamKey, false), 'stop watching stream');
    // `live` going from there to gone is the share ending; its key is what the watch is about.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [streamKey, live !== undefined]);

  // The picture is as wide as the room allows, in the share's own shape.
  const room = { width, height: height - insets.top - insets.bottom - 160 };
  const shape = track && track.width > 0 && track.height > 0 ? track.width / track.height : 16 / 9;
  const pictureWidth = Math.min(room.width, room.height * shape);
  const pictureHeight = pictureWidth / shape;
  useVideoWants('stream', track ? [{ trackId: track.trackId, width: pictureWidth, height: pictureHeight, visible: true }] : []);

  const name = sharer?.name ?? 'Someone';
  return (
    <View style={[styles.page, { backgroundColor: colors.chat, paddingTop: insets.top, paddingBottom: insets.bottom }]}>
      <View style={styles.header}>
        <IconButton icon="back" label="Back" onPress={() => router.back()} />
        <Text variant="headline" numberOfLines={1} style={styles.title}>
          {`${name}'s screen`}
        </Text>
      </View>
      {!live ? (
        <EmptyState title="This screen share has ended." />
      ) : (
        <>
          <View style={styles.stage}>
            {canDraw(track) ? (
              <View style={{ width: pictureWidth, height: pictureHeight }}>
                <VideoTile
                  track={track}
                  fit="contain"
                  onWaitingChange={(now) => setWaitingView(now ? track.viewId : null)}
                  style={StyleSheet.absoluteFill}
                />
                {waiting && (
                  <View testID="stream-waiting" style={[styles.waiting, { backgroundColor: colors.chat }]}>
                    <Text variant="callout" color="textSecondary">
                      Waiting for the picture…
                    </Text>
                  </View>
                )}
              </View>
            ) : (
              <Text variant="callout" color="textSecondary">
                Waiting for the picture…
              </Text>
            )}
          </View>
          {live.hasAudio && (
            <View style={styles.sound}>
              <IconButton
                icon={muted ? 'volumeOff' : 'volume'}
                label={muted ? 'Unmute' : 'Mute'}
                onPress={() => {
                  setMuted(!muted);
                  setStreamMute(serverKey, userId, !muted);
                }}
              />
              <View style={styles.slider}>
                <Slider
                  value={volume}
                  min={0}
                  max={2}
                  step={0.01}
                  onChange={(next) => {
                    setVolume(next);
                    setStreamVolume(serverKey, userId, next);
                  }}
                  accessibilityLabel="Stream volume"
                />
              </View>
            </View>
          )}
        </>
      )}
    </View>
  );
}

const styles = StyleSheet.create({
  page: { flex: 1 },
  header: { flexDirection: 'row', alignItems: 'center', gap: space.sm, paddingHorizontal: space.sm },
  title: { flex: 1 },
  stage: { flex: 1, alignItems: 'center', justifyContent: 'center' },
  waiting: { ...StyleSheet.absoluteFill, alignItems: 'center', justifyContent: 'center' },
  sound: { flexDirection: 'row', alignItems: 'center', gap: space.sm, paddingHorizontal: space.lg, paddingBottom: space.md },
  slider: { flex: 1 },
});
