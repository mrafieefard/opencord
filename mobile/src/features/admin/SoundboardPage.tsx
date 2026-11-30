// Server settings → Soundboard (desktop: soundboard_page.dart): the
// soundboard's own settings for who manages the server, and the sounds with
// Upload sound for who manages the soundboard. Settings save when touched
// (design §6.2); the sounds' fields are on a sound's page.
import { router, type Href } from 'expo-router';
import { useState } from 'react';
import { StyleSheet, View } from 'react-native';

import { refusalSentence, report } from '@/core';
import { pickAudio } from '@/features/music/pickAudio';
import { memberName } from '@/state/selectors';
import { closeSoundDraft, openSoundDraft, previewSound } from '@/state/actions/soundboardAdmin';
import { updateVoiceFields } from '@/state/actions/serverSettings';
import { useAppStore } from '@/state/store';
import { EmptyState, IconButton, Row, SettingsList, SettingsRow, SettingsSection, space, Text } from '@/ui';

import { GONE } from './RolePage';
import { useLive } from './useLive';
import { usePending } from './usePending';

export const SOUNDBOARD_FOOTER = 'Sounds play for everyone in a voice channel, on their own devices. Cooldowns and the limit of three at once keep it bearable.';
export const NO_SOUNDS_MANAGER = 'No sounds yet. Upload one from an audio file.';
export const NO_SOUNDS = 'No sounds yet.';
const MAX_COOLDOWN_S = 30;
const MAX_SOUNDS_LIMIT = 200;

export function soundRoute(serverKey: string, soundId: string): Href {
  return `/server/${serverKey}/settings/soundboard/${soundId}`;
}

export function newSoundRoute(serverKey: string, draftId: number): Href {
  return `/server/${serverKey}/settings/soundboard/new?draft=${draftId}`;
}

export function SoundboardPage({ serverKey }: { serverKey: string }) {
  const snapshot = useAppStore((state) => state.servers[serverKey]?.snapshot);
  const { shown, preview, touch } = usePending();
  const [opening, setOpening] = useState(false);
  const live = useLive();
  if (!snapshot) return <EmptyState title={GONE} />;
  const voice = snapshot.voiceSettings;
  const manageServer = Boolean(snapshot.serverAccess.manageServer);
  const manageSounds = Boolean(snapshot.serverAccess.manageSoundboard);
  const sounds = snapshot.soundboardSounds;
  const save = (key: string, value: boolean | number, changes: Parameters<typeof updateVoiceFields>[1]) =>
    touch(key, value, () => updateVoiceFields(serverKey, changes), 'save soundboard settings');

  const upload = () => {
    setOpening(true);
    report(
      pickAudio()
        .then(async (files) => {
          const file = files[0];
          if (!file) return;
          const draftId = await openSoundDraft(file);
          // The page went (back, access lost) while the file was chosen and read: nothing opens the trim screen, so nothing would close the draft.
          if (!live.current) {
            closeSoundDraft(draftId);
            return;
          }
          try {
            router.push(newSoundRoute(serverKey, draftId));
          } catch (failure) {
            // The screen that closes the draft never opened.
            closeSoundDraft(draftId);
            throw failure;
          }
        })
        .finally(() => setOpening(false)),
      'upload sound',
      refusalSentence,
    );
  };

  return (
    <SettingsList>
      {manageServer && (
        <SettingsSection title="Soundboard" footer={SOUNDBOARD_FOOTER}>
          <SettingsRow kind="switch" label="Soundboard enabled" value={shown('enabled', voice.soundboardEnabled)} onChange={(value) => save('enabled', value, { soundboardEnabled: value })} />
          <SettingsRow
            kind="switch"
            label="Allow default sounds"
            detail="The sounds that come with Opencord."
            value={shown('defaults', voice.allowDefaultSounds)}
            onChange={(value) => save('defaults', value, { allowDefaultSounds: value })}
          />
          <SettingsRow
            kind="switch"
            label="Allow sounds from other servers"
            detail="For people with Use external sounds."
            value={shown('external', voice.allowExternalSounds)}
            onChange={(value) => save('external', value, { allowExternalSounds: value })}
          />
          <SettingsRow
            kind="slider"
            label="Cooldown between sounds, per person"
            value={shown('cooldown', voice.soundCooldownS)}
            min={0}
            max={MAX_COOLDOWN_S}
            step={1}
            format={(value) => `${value} s`}
            onChange={(value) => preview('cooldown', value)}
            onDone={(value) => save('cooldown', value, { soundCooldownS: value })}
          />
          <SettingsRow
            kind="slider"
            label="Most sounds"
            value={shown('most', voice.maxSounds)}
            min={0}
            max={MAX_SOUNDS_LIMIT}
            step={1}
            format={(value) => `${value}`}
            onChange={(value) => preview('most', value)}
            onDone={(value) => save('most', value, { maxSounds: value })}
          />
        </SettingsSection>
      )}

      <SettingsSection title={`Sounds · ${sounds.length} / ${voice.maxSounds}`}>
        {manageSounds && <SettingsRow kind="action" label="Upload sound" onPress={upload} disabled={opening || sounds.length >= voice.maxSounds} />}
      </SettingsSection>
      {sounds.length === 0 ? (
        <View style={styles.empty}>
          <Text variant="footnote" color="textMuted">
            {manageSounds ? NO_SOUNDS_MANAGER : NO_SOUNDS}
          </Text>
        </View>
      ) : (
        <SettingsSection>
          {sounds.map((sound) => (
            <Row key={sound.id} accessibilityLabel={sound.name} height={64} onPress={manageSounds ? () => router.push(soundRoute(serverKey, sound.id)) : undefined} style={styles.row}>
              <Text variant="title2" style={styles.emoji}>
                {sound.emoji ?? ''}
              </Text>
              <View style={styles.text}>
                <Text variant="body" numberOfLines={1}>
                  {sound.name}
                </Text>
                <Text variant="footnote" color="textMuted" numberOfLines={1}>
                  {[`${Math.round(sound.durationMs / 1000)} s`, `${sound.volume} %`, ...(sound.uploaderId ? [`by ${memberName(snapshot, sound.uploaderId) ?? 'Someone'}`] : [])].join(' · ')}
                </Text>
              </View>
              <IconButton icon="play" label={`Preview ${sound.name}`} size={40} onPress={() => report(previewSound(serverKey, sound), 'preview sound', refusalSentence)} />
            </Row>
          ))}
        </SettingsSection>
      )}
    </SettingsList>
  );
}

const styles = StyleSheet.create({
  row: { paddingLeft: space.lg, paddingRight: space.sm },
  emoji: { width: 28, textAlign: 'center', marginRight: space.md },
  text: { flex: 1 },
  empty: { paddingHorizontal: space.lg, paddingVertical: space.lg },
});
