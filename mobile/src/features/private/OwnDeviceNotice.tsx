// Your own devices (design 2026-11-01 §7, the desktop's own_device_notice.dart),
// at the top of the Messages tab, from the core's two states:
// - a device that offered this one its chat key: Compare words takes it;
// - this device has no chats while another of yours has other keys: it
//   waits to be approved there (ThisDeviceNotice), or keeps its own keys;
// - this device has chats: each other device of yours with other keys gets
//   Approve (gives it this device's key) or Not mine.
import { OwnDeviceState } from '@opencord/core-native';
import { StyleSheet, View } from 'react-native';

import { report } from '@/core';
import { keepNewKeys, rejectDevice } from '@/state/actions/private';
import { useOwnDevices, useThisDeviceUnapproved } from '@/state/selectors';
import { space } from '@/ui';

import { deviceLabel, openKeysSheet } from './EncryptionSheet';
import { KeyBanner } from './KeyBanner';

export const UNAPPROVED_TEXT =
  'Your other devices use different keys. Approve this device on one of them so they share your chats.';

export const OTHER_DEVICE_TEXT = "A device signed in as you with different keys. Approve it only if it's yours.";

/**
 * This device waits to be approved: Compare words shows the words your
 * other device shows when you tap Approve there; Keep new keys stops waiting.
 */
export function ThisDeviceNotice() {
  const own = useOwnDevices();
  const unapproved = useThisDeviceUnapproved();
  if (!unapproved) return null;
  const first = own.devices.find((d) => d.state === OwnDeviceState.Other) ?? own.devices[0];
  return (
    <KeyBanner
      icon="key"
      text={UNAPPROVED_TEXT}
      testID="this-device-notice"
      actions={[
        ...(first ? [{ title: 'Compare words', primary: true, onPress: () => openKeysSheet({ device: first.deviceId }) }] : []),
        { title: 'Keep new keys', onPress: keepNewKeys },
      ]}
    />
  );
}

export function OfferingNotice({ deviceId }: { deviceId: string }) {
  return (
    <KeyBanner
      icon="key"
      text={`${deviceLabel(deviceId)} wants to give this device its keys.`}
      testID="offering-notice"
      actions={[{ title: 'Compare words', primary: true, onPress: () => openKeysSheet({ device: deviceId }) }]}
    />
  );
}

export function OwnDeviceNotice() {
  const own = useOwnDevices();
  const offering = own.devices.filter((d) => d.state === OwnDeviceState.Offering);
  const others = own.hasChats ? own.devices.filter((d) => d.state === OwnDeviceState.Other) : [];
  const unapproved = useThisDeviceUnapproved();
  if (offering.length === 0 && others.length === 0 && !unapproved) return null;
  return (
    <View style={styles.notices} testID="own-device-notice">
      {offering.map((device) => (
        <OfferingNotice key={device.deviceId} deviceId={device.deviceId} />
      ))}
      {offering.length === 0 && <ThisDeviceNotice />}
      {others.map((device) => (
        <KeyBanner
          key={device.deviceId}
          icon="warning"
          warning
          text={OTHER_DEVICE_TEXT}
          testID="other-device-notice"
          actions={[
            { title: 'Approve', primary: true, onPress: () => openKeysSheet({ device: device.deviceId }) },
            { title: 'Not mine', onPress: () => report(rejectDevice(device.deviceId), 'not mine') },
          ]}
        />
      ))}
    </View>
  );
}

const styles = StyleSheet.create({
  notices: { gap: space.sm, paddingHorizontal: space.lg, paddingVertical: space.sm },
});
