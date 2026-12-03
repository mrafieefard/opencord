// A person in a voice channel (spec §8.6): a surface tile, 16 pt corners,
// sized to fill its share of the pane (tileGrid.ts), its avatar growing with
// it, with a 3 pt voice ring while speaking, name and glyphs.
// While a sound they played plays, a dashed ring sits outside the voice
// ring (Phase 2 plan §11.7, as the desktop's soundboard_ring.dart).
// A camera draws in place of the avatar; while its tile waits for one of
// the phone's few decoders (or the app is in the background), the avatar is
// drawn over it, the tile staying underneath to keep its place.
import { useState } from 'react';
import { StyleSheet, View } from 'react-native';
import { Touchable } from 'react-native-gesture-handler';

import { useImageFile } from '@/features/servers/useImageFile';
import { useSoundRing } from '@/state/selectors';
import type { VideoTrackState, VoiceMember } from '@/state/types';
import { Avatar, Icon, onMedia, radius, space, Text, useTheme, withAlpha } from '@/ui';

import { canDraw, VideoTile } from './VideoTile';

export interface ParticipantTileProps {
  serverKey: string;
  channelId: string;
  member: VoiceMember;
  width: number;
  height: number;
  /** The avatar's size: it grows with the tile. */
  avatar?: number;
  /** Their camera, when it is on: drawn in place of the avatar. */
  track?: VideoTrackState;
  onPress?: () => void;
}

const AVATAR = 64;
/** The dashed ring: 2 pt, 2 pt outside the voice ring. */
const SOUND_RING = 2;
const SOUND_GAP = 2;

export function ParticipantTile({ serverKey, channelId, member, width, height, avatar = AVATAR, track, onPress }: ParticipantTileProps) {
  const { colors } = useTheme();
  const avatarFile = useImageFile(serverKey, member.avatarHash);
  const playing = useSoundRing(serverKey, channelId, member.userId);
  const video = canDraw(track) ? track : undefined;
  // The view id that waits for a decoder: a new view starts not waiting.
  const [waitingView, setWaitingView] = useState<string | null>(null);
  const waiting = video !== undefined && waitingView === video.viewId;
  const viewId = video?.viewId;
  const onWaitingChange = (now: boolean) => setWaitingView(now ? (viewId ?? null) : null);

  const avatarRing = (
    <View style={styles.ringed}>
      <Avatar name={member.name} file={avatarFile} size={avatar} speaking={member.speaking} />
      {playing && (
        <View
          testID="participant-sound-ring"
          pointerEvents="none"
          style={[styles.soundRing, { borderColor: colors.text, borderRadius: avatar }]}
        />
      )}
    </View>
  );

  return (
    <Touchable onPress={onPress} accessible accessibilityRole="button" accessibilityLabel={member.name}>
      <View
        style={[
          styles.tile,
          {
            width,
            height,
            backgroundColor: colors.surface,
            // A video surface ignores rounded corners (Android's SurfaceView), so its tile has none.
            borderRadius: video ? 0 : radius.tile,
          },
        ]}
      >
        {video && <VideoTile track={video} onWaitingChange={onWaitingChange} style={StyleSheet.absoluteFill} />}
        {video && waiting && (
          <View testID="participant-video-waiting" style={[styles.overlay, { backgroundColor: colors.surface }]}>
            {avatarRing}
          </View>
        )}
        {!video && avatarRing}
        <View style={video ? [styles.footer, styles.overVideo] : styles.footer}>
          <Text variant="callout" numberOfLines={1} style={styles.name}>
            {member.name}
          </Text>
          {member.deafened ? (
            <Icon name="deafen" size={14} color="textMuted" testID="participant-deafened" />
          ) : member.muted ? (
            <Icon name="micOff" size={14} color="textMuted" testID="participant-muted" />
          ) : null}
        </View>
      </View>
    </Touchable>
  );
}

const styles = StyleSheet.create({
  // Over a video tile that waits for a decoder.
  overlay: {
    ...StyleSheet.absoluteFill,
    alignItems: 'center',
    justifyContent: 'center',
  },
  ringed: {
    padding: SOUND_RING + SOUND_GAP,
  },
  soundRing: {
    ...StyleSheet.absoluteFill,
    borderWidth: SOUND_RING,
    borderStyle: 'dashed',
  },
  tile: {
    borderRadius: radius.tile,
    alignItems: 'center',
    justifyContent: 'center',
    padding: space.sm,
    gap: space.sm,
  },
  footer: {
    flexDirection: 'row',
    alignItems: 'center',
    justifyContent: 'center',
    gap: space.xs,
    maxWidth: '100%',
    paddingHorizontal: space.xs,
  },
  name: {
    flexShrink: 1,
  },
  // The name sits over the picture, on a scrim.
  overVideo: {
    position: 'absolute',
    left: 0,
    right: 0,
    bottom: 0,
    maxWidth: undefined,
    paddingVertical: space.xs,
    backgroundColor: withAlpha(onMedia.rail, 0.55),
  },
});
