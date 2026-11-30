// Notices about keys, the desktop's key_banners.dart: a card with a line and
// its buttons. In a chat, above or in place of the composer; in the
// Messages tab, the own-device notices (OwnDeviceNotice).
import { StyleSheet, View } from 'react-native';

import { report } from '@/core';
import { acceptNewKeys } from '@/state/actions/private';
import { Button, Icon, Text, radius, space, useTheme, type IconName } from '@/ui';

import { openKeysSheet } from './EncryptionSheet';

export interface KeyBannerAction {
  title: string;
  onPress: () => void;
  primary?: boolean;
}

export interface KeyBannerProps {
  icon: IconName;
  text: string;
  actions?: KeyBannerAction[];
  /** Something may be wrong: the glyph in full text colour (the hues are for voice and recording only). */
  warning?: boolean;
  testID?: string;
}

export function KeyBanner({ icon, text, actions = [], warning = false, testID }: KeyBannerProps) {
  const { colors } = useTheme();
  return (
    <View
      accessibilityRole="alert"
      testID={testID}
      style={[styles.card, { backgroundColor: colors.surface, borderColor: colors.border }]}
    >
      <View style={styles.line}>
        <Icon name={icon} size={18} color={warning ? 'text' : 'textSecondary'} />
        <Text variant="callout" style={styles.text}>
          {text}
        </Text>
      </View>
      {actions.length > 0 && (
        <View style={styles.actions}>
          {actions.map((action) => (
            <Button
              key={action.title}
              title={action.title}
              // The quieter one is text alone: a secondary button is `surface`, as the card is.
              variant={action.primary ? 'primary' : 'plain'}
              onPress={action.onPress}
            />
          ))}
        </View>
      )}
    </View>
  );
}

/** "The words didn't match": sending still works (§9.3). */
export const MISMATCH_TEXT =
  "The words didn't match. Someone may be able to read this chat. Don't send anything private.";

export function newKeysText(name: string): string {
  return (
    `${name}'s keys changed. They may have reinstalled, or someone may be trying to read this chat. ` +
    "Your messages won't reach the new keys until you compare the words."
  );
}

/**
 * Their keys changed (§8.2): Compare words or Use new keys anyway. The chat
 * shows it in the composer's place, so nothing is written until one is chosen.
 */
export function NewKeysBanner({ peer, name }: { peer: string; name: string }) {
  return (
    <KeyBanner
      icon="key"
      text={newKeysText(name)}
      testID="new-keys-banner"
      actions={[
        { title: 'Compare words', primary: true, onPress: () => openKeysSheet({ peer, newKeys: true }) },
        { title: 'Use new keys anyway', onPress: () => report(acceptNewKeys(peer), 'use new keys') },
      ]}
    />
  );
}

/** The words didn't match: a warning above the composer, which still sends (§9.3). */
export function MismatchBanner() {
  return <KeyBanner icon="warning" warning text={MISMATCH_TEXT} testID="mismatch-banner" />;
}

const styles = StyleSheet.create({
  card: {
    borderRadius: radius.tile,
    borderWidth: StyleSheet.hairlineWidth,
    paddingHorizontal: space.lg,
    paddingVertical: space.md,
    gap: space.md,
  },
  line: { flexDirection: 'row', alignItems: 'flex-start', gap: space.md },
  text: { flex: 1 },
  // Button is a full-width action on both systems: stacked, the main one first.
  actions: { gap: space.xs },
});
