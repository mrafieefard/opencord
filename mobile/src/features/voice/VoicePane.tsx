// A voice channel's pane (spec §8.6): its header, then who is in it and the
// activities running in it. Connected: tiles, link banner, control bar. An
// activity opens on its own page (showActivity), not in here.
// Not connected: tiles, Join voice button (or disabled reason).
import { AudioRouteButton, hasAudioRouteButton } from '@opencord/voice-service';
import { type Href, router } from 'expo-router';
import { useCallback, useEffect, useMemo, useState } from 'react';
import { addScreenBroadcastListener } from '@opencord/video-view';
import { type LayoutChangeEvent, Modal, StyleSheet, View, useWindowDimensions } from 'react-native';
import { Gesture, GestureDetector, GestureHandlerRootView } from 'react-native-gesture-handler';
import Animated, { useAnimatedScrollHandler, useSharedValue } from 'react-native-reanimated';
import { useSafeAreaInsets } from 'react-native-safe-area-context';

import { getCore, report } from '@/core';
import { ChatPane } from '@/features/chat/ChatPane';
import { useMusicSettingsLoader } from '@/features/music/useMusicSettingsLoader';
import { showActivitiesButton } from '@/features/plugins/ActivityPicker';
import { ActivityTile } from '@/features/plugins/ActivityTile';
import { activityActions, runActivityAction } from '@/features/plugins/activityActions';
import { useOpenActivity } from '@/features/plugins/activityHolder';
import { showActivity } from '@/features/plugins/showActivity';
import { joinVoice, leaveVoice, setDeafened, setMuted, startCamera, startScreenShare, stopCamera, stopScreenShare, adoptBroadcast } from '@/state/actions/voice';
import { useAppStore } from '@/state/store';
import { signalIconOf } from '@/state/voiceStats';
import { activitySessions, useCameraTracks, useChannelInfo, useChannelStreams, useMusicSettings, useMyVoice, useServer, useVoiceMembers } from '@/state/selectors';
import { Button, EmptyState, IconButton, PaneHeader, space, useTheme, type MenuAction } from '@/ui';

import { chrome } from '@/features/servers/chrome';

import { CALL_MARGIN, SHEETS_ABOVE_CALL } from './callInset';
import { callDrag, closeCall, useCallTop } from './callPosition';
import { ConnectedBar } from './ConnectedBar';
import { ControlBar } from './ControlBar';
import { LinkBanner } from './LinkBanner';
import { ParticipantTile } from './ParticipantTile';
import { SelfPreview } from './SelfPreview';
import { StreamTile } from './StreamTile';
import { tileGrid, tileVisible } from './tileGrid';
import { canDraw } from './VideoTile';
import { useVideoWants } from './videoWants';

export interface VoicePaneProps {
  serverKey: string;
  channelId: string;
  /** The sidebar button; on a tablet the list is always beside the pane, so there is none. */
  onOpenSidebar?: () => void;
  /** Given, the connected bar sits at the bottom while in voice elsewhere, and opens channels with it. */
  onOpenChannel?: (channelId: string) => void;
  /** In the call sheet (CallSheet): a chevron to put it away for the sidebar button. */
  asCall?: boolean;
  /** The sheet's drag, on the header too: dragging it down takes the sheet down. */
  headerGesture?: ReturnType<typeof Gesture.Pan>;
}

const GAP = space.md;
const PADDING = space.md;

export function VoicePane({ serverKey, channelId, onOpenSidebar, onOpenChannel, asCall = false, headerGesture }: VoicePaneProps) {
  const { colors } = useTheme();
  const insets = useSafeAreaInsets();
  const { width: windowWidth, height: windowHeight } = useWindowDimensions();
  const isTablet = windowWidth >= 768;
  const [chatOpen, setChatOpen] = useState(false);
  // The grid's room, as it lays out: the tiles fill it.
  const [room, setRoom] = useState({ width: windowWidth, height: windowHeight / 2 });

  const info = useChannelInfo(serverKey, channelId);
  const hasTextInVoice = info?.channel.textInVoice ?? false;
  useMusicSettingsLoader(serverKey);
  const musicSettings = useMusicSettings(serverKey);
  const myVoice = useMyVoice();
  const members = useVoiceMembers(serverKey, channelId);
  const cameras = useCameraTracks(serverKey, channelId);
  const streams = useChannelStreams(serverKey, channelId);
  // Your own camera draws as the small preview, not in your tile; the others' fill theirs.
  const selfId = members.find((member) => member.isSelf)?.userId;
  const cameraOn = myVoice?.cameraOn === true;
  const othersCameras = cameras.filter((camera) => camera.userId !== selfId);
  // Where the grid is scrolled to, once it stops: which tiles are in view.
  const [scrollTop, setScrollTop] = useState(0);
  const server = useServer(serverKey);
  const sessions = activitySessions(server, channelId);
  // The activity the Activities menu is about: the one open on this device,
  // else the newest running in the call.
  const open = useOpenActivity();
  const current = sessions.find((session) => open?.serverKey === serverKey && session.id === open.sessionId) ?? sessions.at(-1);

  const here = myVoice?.serverKey === serverKey && myVoice.channelId === channelId ? myVoice : null;
  const showMusic = !!(musicSettings?.supported && musicSettings.enabled);

  // The user's own tile first.
  const sorted = useMemo(
    () => [...members].sort((a, b) => Number(b.isSelf) - Number(a.isSelf) || a.name.localeCompare(b.name)),
    [members],
  );

  const join = useCallback(() => report(joinVoice(serverKey, channelId), 'join voice'), [serverKey, channelId]);
  const leave = useCallback(() => report(leaveVoice(), 'leave voice'), []);
  // From the call, where its sheets would open under it (Android), the
  // call is put away first.
  const openSheet = useCallback(
    (href: Href) => {
      if (asCall && !SHEETS_ABOVE_CALL) closeCall();
      router.push(href);
    },
    [asCall],
  );
  const signalIcon = signalIconOf(useAppStore((state) => state.voiceStats?.samples.at(-1)?.stats));
  const openConnection = useCallback(() => openSheet(`/server/${serverKey}/connection`), [openSheet, serverKey]);
  const openMusic = useCallback(() => openSheet(`/server/${serverKey}/music/${channelId}`), [openSheet, serverKey, channelId]);
  const openSoundboard = useCallback(
    () => openSheet(`/server/${serverKey}/soundboard/${channelId}`),
    [openSheet, serverKey, channelId],
  );
  const openActivities = useCallback(
    () => openSheet(`/server/${serverKey}/activities/${channelId}`),
    [openSheet, serverKey, channelId],
  );
  const canOpenActivities = showActivitiesButton(server, channelId);
  // The camera button: this phone can send one, the server allows cameras, and the user may use video.
  const snapshot = server?.snapshot;
  const canCamera = getCore().videoSupport().camera && (snapshot?.voiceSettings.cameraAllowed ?? false) && (snapshot?.serverAccess.video ?? false);
  const toggleCamera = useCallback(() => {
    if (cameraOn) stopCamera();
    else report(startCamera(), 'start camera');
  }, [cameraOn]);
  const screenOn = myVoice?.screenOn === true;
  const canScreen = getCore().videoSupport().screen && (snapshot?.serverAccess.screenshare ?? false);
  const toggleScreen = useCallback(() => {
    if (screenOn) report(stopScreenShare(), 'stop screen share');
    else report(startScreenShare(), 'start screen share');
  }, [screenOn]);
  // A broadcast started from Control Center (iOS) joins this call.
  useEffect(() => {
    const subscription = addScreenBroadcastListener(adoptBroadcast);
    return () => subscription.remove();
  }, []);
  const activityMenu: MenuAction[] = current
    ? [
        ...(sessions.length > 1
          ? sessions.map((session) => ({ id: `open:${session.id}`, title: `Open ${session.name}` }))
          : [{ id: `open:${current.id}`, title: 'Open activity' }]),
        ...(canOpenActivities ? [{ id: 'change', title: 'Change activity' }] : []),
        // Closing ends it for everyone: for its starter or who manages the channel.
        ...(activityActions(server, current, false).some((action) => action.id === 'end')
          ? [{ id: 'close', title: 'Close activity', destructive: true }]
          : []),
      ]
    : [];
  const onActivityAction = (id: string) => {
    if (id.startsWith('open:')) showActivity(serverKey, channelId, id.slice('open:'.length));
    else if (id === 'change') openActivities();
    else if (id === 'close' && current) runActivityAction(serverKey, current, 'end');
  };
  const openMember = useCallback((userId: string) => openSheet(`/server/${serverKey}/member/${userId}`), [openSheet, serverKey]);
  // In the call, the grid scrolls only when not everyone fits; a pull down
  // at its top (or anywhere, when it doesn't scroll) takes the call down.
  const callTop = useCallTop();
  const scrollY = useSharedValue(0);
  const onScroll = useAnimatedScrollHandler((event) => {
    scrollY.set(event.contentOffset.y);
  });
  const gridDrag = useMemo(
    () => (asCall ? Gesture.Simultaneous(callDrag(callTop, windowHeight, scrollY), Gesture.Native()) : null),
    [asCall, callTop, windowHeight, scrollY],
  );
  // The call floats above the screen's bottom edge (callInset): less of the
  // home indicator's room is its own.
  const bottom = asCall ? Math.max(insets.bottom - CALL_MARGIN, space.md) : insets.bottom;

  const onLayout = useCallback((event: LayoutChangeEvent) => {
    const { width, height } = event.nativeEvent.layout;
    if (width > 0 && height > 0) setRoom({ width, height });
  }, []);

  // Screen shares follow the people, then the activities, oldest first, all counted together.
  const count = sorted.length + streams.length + sessions.length;
  const grid = tileGrid(count, room.width - PADDING * 2, room.height - PADDING * 2, GAP);
  // Each camera that draws asks for the size of its tile; one out of view asks for nothing.
  useVideoWants(
    'call',
    sorted.flatMap((member, index) => {
      const track = othersCameras.find((camera) => camera.userId === member.userId);
      if (!canDraw(track)) return [];
      const wide = index === count - 1;
      return [
        {
          trackId: track.trackId,
          width: wide ? grid.lastWidth : grid.tileWidth,
          height: grid.tileHeight,
          visible: tileVisible(index, grid, scrollTop, room.height, PADDING, GAP),
        },
      ];
    }),
  );
  const openStream = useCallback(
    (streamKey: string) => {
      if (asCall) closeCall();
      router.push(`/server/${serverKey}/stream/${streamKey}`);
    },
    [asCall, serverKey],
  );
  const userLimit = info?.channel.userLimit ?? 0;
  const reason =
    info?.access.connect === false
      ? "You can't join this channel"
      : userLimit > 0 && members.length >= userLimit
        ? 'This channel is full'
        : null;

  const header = (
      <PaneHeader
        title={info?.channel.name ?? ''}
        titleIcon="voiceChannel"
        insetTop={!asCall}
        clear={asCall}
        left={
          asCall
            ? { icon: 'dismiss', label: 'Close', onPress: closeCall }
            : onOpenSidebar
              ? { icon: 'sidebar', label: 'Show channels', onPress: onOpenSidebar }
              : undefined
        }
        rightElement={
          // In the call, the sound output (iOS: speaker, iPhone, AirPods…) beside Music.
          (here && hasAudioRouteButton) || showMusic || hasTextInVoice || (asCall && here) ? (
            <>
              {hasTextInVoice && (
                <IconButton
                  icon="chat"
                  label="Chat"
                  active={chatOpen}
                  testID="voice-chat-button"
                  onPress={() => setChatOpen((prev) => !prev)}
                />
              )}
              {asCall && here && <IconButton icon={signalIcon} label="Connection" testID="connection-button" onPress={openConnection} />}
              {here && hasAudioRouteButton && <AudioRouteButton testID="control-output" tint={colors.text} style={styles.route} />}
              {showMusic && <IconButton icon="music" label="Music" onPress={openMusic} />}
            </>
          ) : undefined
        }
      />
  );

  const tiles = (
    <Animated.ScrollView
      style={styles.fill}
      contentContainerStyle={styles.grid}
      onLayout={onLayout}
      onScroll={onScroll}
      scrollEventThrottle={16}
      scrollEnabled={grid.scrolls}
      onScrollEndDrag={(event) => setScrollTop(event.nativeEvent.contentOffset.y)}
      onMomentumScrollEnd={(event) => setScrollTop(event.nativeEvent.contentOffset.y)}
      // At its top a pull takes the call down instead of stretching the grid.
      bounces={!asCall}
    >
      {count === 0 ? (
        <EmptyState title="No one's here yet" />
      ) : (
        <View style={styles.tiles}>
          {sorted.map((member, index) => (
            <ParticipantTile
              key={member.userId}
              serverKey={serverKey}
              channelId={channelId}
              member={member}
              width={index === count - 1 ? grid.lastWidth : grid.tileWidth}
              height={grid.tileHeight}
              avatar={grid.avatar}
              track={othersCameras.find((camera) => camera.userId === member.userId)}
              onPress={() => openMember(member.userId)}
            />
          ))}
          {streams.map((stream, index) => (
            <StreamTile
              key={stream.streamKey}
              name={sorted.find((member) => member.userId === stream.userId)?.name ?? 'Someone'}
              width={sorted.length + index === count - 1 ? grid.lastWidth : grid.tileWidth}
              height={grid.tileHeight}
              onPress={() => openStream(stream.streamKey)}
            />
          ))}
          {sessions.map((session, index) => (
            <ActivityTile
              key={session.id}
              serverKey={serverKey}
              session={session}
              width={sorted.length + streams.length + index === count - 1 ? grid.lastWidth : grid.tileWidth}
              height={grid.tileHeight}
            />
          ))}
        </View>
      )}
    </Animated.ScrollView>
  );

  return (
    // The call shows its glass through (CallSheet); a pane is the chat's colour.
    <View style={[styles.pane, { backgroundColor: asCall ? 'transparent' : colors.chat }]}>
      {headerGesture ? (
        <GestureDetector gesture={headerGesture}>
          <View collapsable={false}>{header}</View>
        </GestureDetector>
      ) : (
        header
      )}
      {here && <LinkBanner link={here.link} onRejoin={join} />}
      <View style={styles.contentRow}>
        <View style={styles.mainStage}>
          {gridDrag ? (
            <GestureDetector gesture={gridDrag}>{tiles}</GestureDetector>
          ) : (
            tiles
          )}
          {here && <SelfPreview on={cameraOn} width={room.width} height={room.height} />}
          {here ? (
            <View style={{ paddingBottom: bottom }}>
              <ControlBar
                muted={here.muted}
                deafened={here.deafened}
                onToggleMute={() => setMuted(!here.muted)}
                onToggleDeafen={() => setDeafened(!here.deafened)}
                onOpenSoundboard={openSoundboard}
                onToggleCamera={canCamera ? toggleCamera : undefined}
                cameraOn={cameraOn}
                onToggleScreen={canScreen ? toggleScreen : undefined}
                screenOn={screenOn}
                onOpenActivities={canOpenActivities ? openActivities : undefined}
                activityActive={current !== undefined}
                activityMenu={activityMenu}
                onActivityAction={onActivityAction}
                onLeave={leave}
              />
            </View>
          ) : (
            <>
              <View style={styles.join}>
                <Button title={reason ?? 'Join voice'} variant="voice" disabled={reason !== null} onPress={join} />
              </View>
              {/* iOS shows the call above the tab bar instead (chrome.ts). */}
              {onOpenChannel && myVoice && chrome.serversVoiceBar ? (
                <ConnectedBar serverKey={serverKey} channelId={channelId} />
              ) : (
                <View style={{ height: insets.bottom }} />
              )}
            </>
          )}
        </View>
        {isTablet && chatOpen && (
          <View style={[styles.tabletChatSlot, { borderLeftColor: colors.border, backgroundColor: colors.chat }]}>
            <ChatPane
              serverKey={serverKey}
              channelId={channelId}
              onClose={() => setChatOpen(false)}
            />
          </View>
        )}
      </View>
      {!isTablet && chatOpen && (
        <Modal
          visible={chatOpen}
          animationType="slide"
          presentationStyle="pageSheet"
          onRequestClose={() => setChatOpen(false)}
          testID="voice-chat-sheet"
        >
          <GestureHandlerRootView style={StyleSheet.absoluteFill}>
            <View style={[styles.chatSheet, { backgroundColor: colors.chat, paddingBottom: insets.bottom }]}>
              <ChatPane
                serverKey={serverKey}
                channelId={channelId}
                onClose={() => setChatOpen(false)}
              />
            </View>
          </GestureHandlerRootView>
        </Modal>
      )}
    </View>
  );
}

const styles = StyleSheet.create({
  pane: { flex: 1 },
  fill: { flex: 1 },
  grid: { flexGrow: 1, padding: PADDING },
  tiles: { flexDirection: 'row', flexWrap: 'wrap', gap: GAP },
  join: { padding: space.md },
  route: { width: 44, height: 44 },
  contentRow: { flex: 1, flexDirection: 'row' },
  mainStage: { flex: 1 },
  tabletChatSlot: { width: 360, borderLeftWidth: StyleSheet.hairlineWidth },
  chatSheet: { flex: 1 },
});
