// The voice call's controls on iOS (ControlBar.tsx is Android's): round
// Liquid Glass buttons, as the Phone app's call controls, in one frame (a
// softly filled capsule, not glass), all drawn in SwiftUI. Off, a control is glass faintly tinted
// with the text colour; Mute, Deafen and Activities are on (glass in the
// accent) when their state is; Leave is glass in the recording colour. Activities is on while an activity runs
// in the call: then it's a menu (open it, change it, close it), which grows
// out of that button alone; off, it opens the picker.
//
// With PRIORITY_SPEAKER in the channel, a long press on Mute holds priority
// speaker while the finger is down (usePrioritySpeaker): the hold is the
// button's own SwiftUI gesture (holdGesture), and the label shows above the
// bar while it lasts.
import { Button, HStack, Host, Image, Menu, Spacer } from '@expo/ui/swift-ui';
import {
  accessibilityLabel,
  background,
  buttonBorderShape,
  buttonStyle,
  controlSize,
  foregroundStyle,
  frame,
  padding,
  shapes,
  tint,
  type ModifierConfig,
} from '@expo/ui/swift-ui/modifiers';
import { StyleSheet, View } from 'react-native';

import { onHue, radius, space, Text, useTheme, withAlpha, type IconName } from '@/ui';
import { icons } from '@/ui/icons';

import type { ControlBarProps } from './ControlBar';
import { holdGesture } from './holdGesture';
import { usePrioritySpeaker } from './usePrioritySpeaker';

export type { ControlBarProps } from './ControlBar';

/** The row's height, held from the first layout: SwiftUI measures it a moment later. */
const ROW_HEIGHT = 72;
/** The frame's room around its buttons. */
const FRAME_PAD = space.sm;
/** A control's glyph, and the square it's set in. */
const GLYPH = 20;
const GLYPH_BOX = 24;

type Tone = 'plain' | 'on' | 'leave';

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
  const { colors, scheme } = useTheme();
  const priority = usePrioritySpeaker();
  const { hold, release } = priority;
  // Prominent glass for every control: plain glass vanishes over the call's
  // flat colour (and a sheet's glass), so an off control is the glass faintly
  // tinted with the text colour, and its glyph is set for either theme.
  const look = (label: string, tone: Tone) => [
    buttonStyle('glassProminent'),
    buttonBorderShape('circle'),
    controlSize('large'),
    tint(tone === 'on' ? colors.accent : tone === 'leave' ? colors.recording : withAlpha(colors.text, 0.14)),
    foregroundStyle(tone === 'on' ? colors.onAccent : tone === 'leave' ? onHue : colors.text),
    accessibilityLabel(label),
  ];
  // Its glyph in a fixed square: a circle sizes to what it holds, so every
  // control is the same size whatever its symbol's shape.
  const glyph = (icon: IconName) => <Image systemName={icons[icon].ios} size={GLYPH} modifiers={[frame({ width: GLYPH_BOX, height: GLYPH_BOX })]} />;
  const control = (icon: IconName, label: string, tone: Tone, testID: string, onPress?: () => void, extra: ModifierConfig[] = []) => (
    <Button onPress={onPress} modifiers={[...look(label, tone), ...extra]} testID={testID}>
      {glyph(icon)}
    </Button>
  );
  const showActivities = onOpenActivities !== undefined || activityActive;
  const withMenu = activityActive && activityMenu.length > 0 && onActivityAction !== undefined;

  // Only with the permission: anyone else's Mute keeps SwiftUI's plain tap.
  const muteHold = priority.allowed ? [holdGesture((held) => (held ? hold() : release()))] : [];

  return (
    <View style={styles.row} testID="control-bar">
      {priority.held && (
        <View style={styles.labelSlot} pointerEvents="none">
          <View style={[styles.label, { backgroundColor: colors.accent }]}>
            <Text variant="footnote" color="onAccent" numberOfLines={1}>
              Priority speaker
            </Text>
          </View>
        </View>
      )}
      <Host matchContents={{ vertical: true }} colorScheme={scheme} style={styles.host}>
        {/* The frame: one capsule the buttons sit in. */}
        <HStack
          modifiers={[
            padding({ vertical: FRAME_PAD, horizontal: FRAME_PAD }),
            // A soft fill, not glass: a frame of glass would be what the
            // Activities menu grows out of, taking every button with it.
            background(withAlpha(colors.text, 0.07), shapes.capsule()),
          ]}
        >
          <Spacer />
          {control(muted ? 'micOff' : 'mic', muted ? 'Unmute' : 'Mute', muted ? 'on' : 'plain', 'control-mute', () => priority.tap(onToggleMute), muteHold)}
          <Spacer />
          {control(deafened ? 'deafen' : 'listen', deafened ? 'Undeafen' : 'Deafen', deafened ? 'on' : 'plain', 'control-deafen', onToggleDeafen)}
          <Spacer />
          {onToggleCamera &&
            control(cameraOn ? 'video' : 'videoOff', cameraOn ? 'Turn camera off' : 'Turn camera on', cameraOn ? 'on' : 'plain', 'control-camera', onToggleCamera)}
          {onToggleCamera && <Spacer />}
          {onToggleScreen &&
            control('screenShare', screenOn ? 'Stop sharing screen' : 'Share screen', screenOn ? 'on' : 'plain', 'control-screen', onToggleScreen)}
          {onToggleScreen && <Spacer />}
          {control('soundboard', 'Soundboard', 'plain', 'control-soundboard', onOpenSoundboard)}
          {showActivities && <Spacer />}
          {showActivities &&
            (withMenu ? (
              <Menu label={glyph('extension')} modifiers={look('Activities', 'on')} testID="activities-menu">
                {activityMenu.map((action) => (
                  <Button
                    key={action.id}
                    label={action.title}
                    role={action.destructive ? 'destructive' : 'default'}
                    onPress={() => onActivityAction(action.id)}
                  />
                ))}
              </Menu>
            ) : (
              control('extension', 'Activities', activityActive ? 'on' : 'plain', 'control-activities', onOpenActivities)
            ))}
          <Spacer />
          {control('leave', 'Leave voice', 'leave', 'control-leave', onLeave)}
          <Spacer />
        </HStack>
      </Host>
    </View>
  );
}

const styles = StyleSheet.create({
  row: { marginHorizontal: space.md, marginBottom: space.sm },
  host: { minHeight: ROW_HEIGHT },
  // Centred above the bar: SwiftUI places Mute, so its x isn't known here.
  labelSlot: { position: 'absolute', bottom: '100%', left: 0, right: 0, alignItems: 'center', marginBottom: space.xs },
  label: { paddingHorizontal: space.sm, paddingVertical: space.xs, borderRadius: radius.row },
});
