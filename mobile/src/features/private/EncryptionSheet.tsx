// Comparing words (design 2026-11-01 §9, the desktop's encryption_dialog.dart):
// a chat's words with the person in it, or the words two of your own
// devices compare to share the chat key (§7.2).
//
// Every answer hands back the `keys` of the one KeyWords this sheet showed:
// the words are fetched once per opening and never again, so the core
// refuses the answer if the keys changed meanwhile, rather than answering
// for words nobody saw. Words and keys stay in this sheet: never in the
// route, the store or a log.
import { OwnDeviceState, PrivateVerification, type KeyWordsRecord } from '@opencord/core-native';
import { router } from 'expo-router';
import { useEffect, useRef, useState, type ReactNode } from 'react';
import { ActivityIndicator, StyleSheet, View } from 'react-native';

import { describeError, errorKind, getCore, report } from '@/core';
import { acceptKeysFrom, approveDevice, loadPrivate, verifyPeer } from '@/state/actions/private';
import { useOwnDevices } from '@/state/selectors';
import { useAppStore } from '@/state/store';
import { Button, SheetHeader, Text, sheetLook, space, useSheetBottomInset, useTheme, type ColorToken } from '@/ui';

import { privateName } from './privateAdapter';
import { WordGrid } from './WordGrid';

/** What the sheet compares: a chat (their keys, or the new ones), or one of your devices. */
export type KeysSheetTarget = { peer: string; newKeys?: boolean } | { device: string };

/** Opens the sheet. Only ids go into the route; the words are fetched inside it. */
export function openKeysSheet(target: KeysSheetTarget): void {
  const params = 'peer' in target ? { peer: target.peer, newKeys: target.newKeys ? '1' : '0' } : { device: target.device };
  router.push({ pathname: '/private/keys', params });
}

/** "Your device ABCD": the first four characters of its id, upper case, as the desktop. */
export function deviceLabel(deviceId: string): string {
  return `Your device ${deviceId.slice(0, 4).toUpperCase()}`;
}

type Words = { state: 'loading' } | { state: 'shown'; words: KeyWordsRecord } | { state: 'failed' };

/** The words, fetched once for this opening of the sheet. */
function useWordsOnce(fetch: () => Promise<KeyWordsRecord>): Words {
  const [words, setWords] = useState<Words>({ state: 'loading' });
  const fetchOnce = useRef(fetch);
  useEffect(() => {
    let live = true;
    fetchOnce
      .current()
      .then((shown) => {
        if (live) setWords({ state: 'shown', words: shown });
      })
      .catch((error: unknown) => {
        // The kind only: never the words or keys.
        console.warn(`words failed: ${errorKind(error)}`);
        if (live) setWords({ state: 'failed' });
      });
    return () => {
      live = false;
    };
  }, []);
  return words;
}

export interface EncryptionSheetProps {
  target: KeysSheetTarget;
  onClose?: () => void;
}

export function EncryptionSheet({ target, onClose }: EncryptionSheetProps) {
  const close = onClose ?? (() => router.back());
  return 'peer' in target ? (
    <ChatWords peer={target.peer} newKeys={target.newKeys ?? false} close={close} />
  ) : (
    <DeviceWords deviceId={target.device} close={close} />
  );
}

function ChatWords({ peer, newKeys, close }: { peer: string; newKeys: boolean; close: () => void }) {
  const contact = useAppStore((state) => state.private.contacts[peer]);
  const name = privateName(contact, peer);
  const words = useWordsOnce(() => getCore().privateWords(peer, newKeys));
  const [status, statusColor]: [string, ColorToken] = newKeys
    ? ['New keys', 'textSecondary']
    : contact?.verification === PrivateVerification.Verified
      ? ['Verified', 'text']
      : contact?.verification === PrivateVerification.Mismatch
        ? ["Didn't match", 'text']
        : ['Not verified', 'textSecondary'];
  return (
    <WordsSheet
      title="End-to-end encryption"
      words={words}
      close={close}
      lead={
        <Text variant="headline" color={statusColor} testID="encryption-status">
          {status}
        </Text>
      }
      notes={[`Compare these words with ${name} in person or on a call. If they're the same, only you two can read this chat.`]}
      onMatch={(keys) => verifyPeer(peer, newKeys, true, keys)}
      onNoMatch={(keys) => verifyPeer(peer, newKeys, false, keys)}
    />
  );
}

function DeviceWords({ deviceId, close }: { deviceId: string; close: () => void }) {
  useEffect(() => {
    report(loadPrivate(), 'load private');
  }, []);
  const own = useOwnDevices();
  const device = own.devices.find((d) => d.deviceId === deviceId);
  const label = deviceLabel(deviceId);
  const words = useWordsOnce(() => getCore().privatePairingWords(deviceId));
  // The core's states: a device that offered its key is answered with
  // accept; on a device with chats, They match gives it this one's key;
  // a device without chats can only wait for the other to offer.
  if (device?.state === OwnDeviceState.Offering) {
    return (
      <WordsSheet
        title="Take its keys"
        words={words}
        close={close}
        lead={<Text variant="body">{`${label} wants to give this device its keys.`}</Text>}
        notes={['Only tap They match if both screens show these words.']}
        onMatch={(keys) => acceptKeysFrom(deviceId, true, keys)}
        onNoMatch={(keys) => acceptKeysFrom(deviceId, false, keys)}
      />
    );
  }
  if (own.hasChats) {
    return (
      <WordsSheet
        title="Approve this device"
        words={words}
        close={close}
        lead={<Text variant="body">{`Check that ${label} shows the same words.`}</Text>}
        notes={['Only tap They match if both screens show these words.', 'They match gives it the keys to your chats.']}
        onMatch={(keys) => approveDevice(deviceId, keys)}
        // Nothing was given: closing is the answer, as on the desktop.
        onNoMatch={async () => {}}
      />
    );
  }
  return (
    <WordsSheet
      title="Compare words"
      words={words}
      close={close}
      lead={<Text variant="body">{`Check that ${label} shows the same words, then tap Approve and They match there.`}</Text>}
      notes={[`They match works here once ${label} sends its keys.`]}
      waiting
    />
  );
}

interface WordsSheetProps {
  title: string;
  words: Words;
  lead: ReactNode;
  notes: string[];
  close: () => void;
  /** Answers with the shown words' keys; the sheet closes when the core replies. */
  onMatch?: (keys: string) => Promise<void>;
  onNoMatch?: (keys: string) => Promise<void>;
  /** Nothing to answer yet: the buttons show, disabled. */
  waiting?: boolean;
}

function WordsSheet({ title, words, lead, notes, close, onMatch, onNoMatch, waiting = false }: WordsSheetProps) {
  const { colors } = useTheme();
  const bottomInset = useSheetBottomInset();
  const [busy, setBusy] = useState<'match' | 'noMatch' | null>(null);
  const [error, setError] = useState<string | null>(null);
  const mounted = useRef(true);
  useEffect(() => {
    // Set here too: strict mode runs the clean-up once before the real mount.
    mounted.current = true;
    return () => {
      mounted.current = false;
    };
  }, []);

  const shown = words.state === 'shown' ? words.words : null;
  const answer = (which: 'match' | 'noMatch') => {
    const call = which === 'match' ? onMatch : onNoMatch;
    if (!shown || !call || busy) return;
    setBusy(which);
    setError(null);
    call(shown.keys)
      .then(() => {
        if (mounted.current) close();
      })
      .catch((failure: unknown) => {
        // Shown here, where the person is looking; the sheet stays open.
        if (!mounted.current) return;
        setError(describeError(failure));
        setBusy(null);
      });
  };
  const off = waiting || shown === null || busy !== null;

  return (
    <View
      style={{
        backgroundColor: sheetLook.background(colors),
        paddingHorizontal: space.lg,
        paddingBottom: bottomInset + space.lg,
      }}
    >
      <SheetHeader title={title} onClose={close} />
      <View style={styles.body}>
        {lead}
        {words.state === 'shown' ? (
          <WordGrid words={words.words.words} />
        ) : words.state === 'failed' ? (
          <Text variant="callout" color="textSecondary" testID="words-failed">
            {"The words couldn't be worked out."}
          </Text>
        ) : (
          <View style={styles.loading}>
            <ActivityIndicator color={colors.textSecondary} />
          </View>
        )}
        {notes.map((note) => (
          <Text key={note} variant="callout" color="textSecondary">
            {note}
          </Text>
        ))}
        {error !== null && (
          <Text variant="callout" accessibilityRole="alert" testID="words-error">
            {error}
          </Text>
        )}
        <View style={styles.buttons}>
          <Button title="They match" variant="primary" onPress={() => answer('match')} disabled={off} loading={busy === 'match'} />
          <Button
            title="They don't match"
            variant="secondary"
            onPress={() => answer('noMatch')}
            disabled={off}
            loading={busy === 'noMatch'}
          />
        </View>
      </View>
    </View>
  );
}

const styles = StyleSheet.create({
  body: { gap: space.md },
  // About the grid's height, so the sheet doesn't jump when the words come.
  loading: { height: 4 * 46 + 3 * 6, alignItems: 'center', justifyContent: 'center' },
  buttons: { gap: space.sm, marginTop: space.sm },
});
