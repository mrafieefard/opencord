// The voice call's controls (spec §8.6): 56 pt round buttons (Mute,
// Deafen, Soundboard, Activities, Leave) in one raised bar (controlLook).
// iOS draws its own, each its own Liquid Glass button (ControlBar.ios.tsx).
// Music and, on iOS, the sound output have their buttons in the header.
//
// Mute, Deafen and Activities are on (the accent) when their state is, and
// their glyph shows it; Leave is the recording colour with a white glyph.
// Activities is on while an activity runs in the call: pressed then, it
// offers a menu (open it, change it, close it); off, it opens the picker.
//
// With PRIORITY_SPEAKER in the channel, a long press on Mute holds priority
// speaker while the finger is down, labelled above the button
// (usePrioritySpeaker).
import { useCallback, useRef, type ReactNode } from 'react';
import { StyleSheet, View, useWindowDimensions } from 'react-native';
import { Touchable } from 'react-native-gesture-handler';

import { Icon, Menu, onHue, radius, space, Text, useTheme, type IconName, type MenuAction, type MenuHandle } from '@/ui';

import { BUTTON_SIZE, buttonSize, ControlCircle, ControlFrame, type ControlTone } from './controlLook';
import { usePrioritySpeaker } from './usePrioritySpeaker';

export interface ControlBarProps {
  muted: boolean;
  deafened: boolean;
  onToggleMute: () => void;
  onToggleDeafen: () => void;
  onOpenSoundboard?: () => void;
  /** Given when this device can show a camera and the server and the user's access allow one. */
  onToggleCamera?: () => void;
  cameraOn?: boolean;
  /** Given when this device can share its screen and the user's access allows it. */
  onToggleScreen?: () => void;
  screenOn?: boolean;
  /** Given when this call can start an activity (plugins M4 Task 14): the picker. */
  onOpenActivities?: () => void;
  /** An activity runs in the call: the button is on, and offers `activityMenu`. */
  activityActive?: boolean;
  activityMenu?: MenuAction[];
  onActivityAction?: (id: string) => void;
  onLeave: () => void;
}

interface ControlProps {
  icon: IconName;
  label: string;
  tone?: ControlTone;
  /** A toggle's state, for VoiceOver and TalkBack. */
  selected?: boolean;
  onPress?: () => void;
  /** Given, a long press calls it, and the finger coming up `onPressOut`. */
  onLongPress?: () => void;
  onPressOut?: () => void;
  testID: string;
  size?: number;
}

/** One round control: its glass (iOS) or fill (Android), and its glyph. */
function Control({ icon, label, tone = 'plain', selected, onPress, onLongPress, onPressOut, testID, size }: ControlProps) {
  return (
    <Touchable
      onPress={onPress}
      onLongPress={onLongPress}
      onPressOut={onPressOut}
      accessible
      accessibilityRole="button"
      accessibilityLabel={label}
      accessibilityState={selected === undefined ? undefined : { selected }}
      testID={testID}
    >
      <ControlCircle tone={tone} size={size}>
        {tone === 'leave' ? <Icon name={icon} size={24} tint={onHue} /> : <Icon name={icon} size={24} color={tone === 'on' ? 'onAccent' : 'text'} />}
      </ControlCircle>
    </Touchable>
  );
}

interface ActivitiesButtonProps {
  size: number;
  active: boolean;
  menu: MenuAction[];
  onAction?: (id: string) => void;
  onOpenPicker?: () => void;
}

/** Activities: off, the picker; on (one running), its menu, from this button alone. */
function ActivitiesButton({ size, active, menu: actions, onAction, onOpenPicker }: ActivitiesButtonProps) {
  const menu = useRef<MenuHandle>(null);
  const withMenu = active && actions.length > 0 && onAction !== undefined;
  const press = useCallback(() => {
    if (withMenu) menu.current?.open();
    else onOpenPicker?.();
  }, [withMenu, onOpenPicker]);
  const button: ReactNode = (
    <Control icon="extension" label="Activities" tone={active ? 'on' : 'plain'} selected={active} onPress={press} testID="control-activities" size={size} />
  );
  return withMenu ? (
    <Menu ref={menu} actions={actions} onAction={onAction} trigger="press" testID="activities-menu">
      {button}
    </Menu>
  ) : (
    button
  );
}

export function ControlBar({
  muted,
  deafened,
  onToggleMute,
  onToggleDeafen,
  onOpenSoundboard,
  onToggleCamera,
  cameraOn = false,
  onToggleScreen,
  screenOn = false,
  onOpenActivities,
  activityActive = false,
  activityMenu = [],
  onActivityAction,
  onLeave,
}: ControlBarProps) {
  const priority = usePrioritySpeaker();
  const { width } = useWindowDimensions();
  const count = 4 + (onToggleCamera ? 1 : 0) + (onToggleScreen ? 1 : 0) + (onOpenActivities || activityActive ? 1 : 0);
  const size = buttonSize(count, width);
  return (
    <ControlFrame>
      <View>
        {priority.held && <PrioritySpeakerLabel />}
        <Control
          icon={muted ? 'micOff' : 'mic'}
          label={muted ? 'Unmute' : 'Mute'}
          tone={muted ? 'on' : 'plain'}
          onPress={() => priority.tap(onToggleMute)}
          // Released on the finger coming up, and on a cancelled press,
          // which ends in a press-out too.
          onLongPress={priority.allowed ? priority.hold : undefined}
          onPressOut={priority.allowed ? priority.release : undefined}
          testID="control-mute"
          size={size}
        />
      </View>
      <Control
        icon={deafened ? 'deafen' : 'listen'}
        label={deafened ? 'Undeafen' : 'Deafen'}
        tone={deafened ? 'on' : 'plain'}
        onPress={onToggleDeafen}
        testID="control-deafen"
        size={size}
      />
      {onToggleCamera && (
        <Control
          icon={cameraOn ? 'video' : 'videoOff'}
          label={cameraOn ? 'Turn camera off' : 'Turn camera on'}
          tone={cameraOn ? 'on' : 'plain'}
          selected={cameraOn}
          onPress={onToggleCamera}
          testID="control-camera"
          size={size}
        />
      )}
      {onToggleScreen && (
        <Control
          icon="screenShare"
          label={screenOn ? 'Stop sharing screen' : 'Share screen'}
          tone={screenOn ? 'on' : 'plain'}
          selected={screenOn}
          onPress={onToggleScreen}
          testID="control-screen"
          size={size}
        />
      )}
      <Control icon="soundboard" label="Soundboard" onPress={onOpenSoundboard} testID="control-soundboard" size={size} />
      {(onOpenActivities || activityActive) && (
        <ActivitiesButton size={size} active={activityActive} menu={activityMenu} onAction={onActivityAction} onOpenPicker={onOpenActivities} />
      )}
      <Control icon="leave" label="Leave voice" tone="leave" onPress={onLeave} testID="control-leave" size={size} />
    </ControlFrame>
  );
}

/** Over Mute while priority speaker is held. */
function PrioritySpeakerLabel() {
  const { colors } = useTheme();
  return (
    <View style={styles.labelSlot} pointerEvents="none">
      <View style={[styles.label, { backgroundColor: colors.accent }]}>
        <Text variant="footnote" color="onAccent" numberOfLines={1}>
          Priority speaker
        </Text>
      </View>
    </View>
  );
}

/** Wider than the button, centred on it. */
const LABEL_WIDTH = 160;

const styles = StyleSheet.create({
  labelSlot: {
    position: 'absolute',
    bottom: BUTTON_SIZE + space.md,
    left: (BUTTON_SIZE - LABEL_WIDTH) / 2,
    width: LABEL_WIDTH,
    alignItems: 'center',
  },
  label: {
    paddingHorizontal: space.sm,
    paddingVertical: space.xs,
    borderRadius: radius.row,
  },
});
