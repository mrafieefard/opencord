// Make a sound from an audio file (desktop: trim_editor.dart): the waveform
// with a window of up to 5 seconds to drag and stretch, Play to hear that
// window, Normalize loudness and Volume, then a name, an emoji and Upload.
//
// The file is held open by the core as a draft until this screen goes: it is
// closed when the sound is uploaded, on cancel, on back, and when the app
// has been away for more than a minute (the screen then closes with a note).
// Nothing is sent until Upload; the server's refusal is shown here, where
// the user is looking, and the draft stays open for another try.
import { MobileError, MobileError_Tags, type SoundSelectionRecord } from '@opencord/core-native';
import { router } from 'expo-router';
import { useEffect, useRef, useState } from 'react';
import { AppState, StyleSheet, View } from 'react-native';

import { refusalSentence, report } from '@/core';
import { EmojiPicker } from '@/features/emoji/EmojiPicker';
import { closeSoundDraft, previewSoundDraft, soundDraft, uploadSoundDraft } from '@/state/actions/soundboardAdmin';
import { toast } from '@/state/actions/ui';
import { Button, EmptyState, SettingsList, SettingsRow, SettingsSection, space, Text } from '@/ui';

import { FieldError, GONE } from './RolePage';
import { TrimWaveform } from './TrimWaveform';
import { useLive } from './useLive';
import { clock, firstWindow, nameProblem, seconds, type SoundWindow } from './trimMath';

/** How long the app may be away before the open file is let go. */
export const AWAY_LIMIT_MS = 60_000;
export const TRIM_HINT = 'Drag the window to choose up to 5 seconds. Drag its edges to make it shorter.';
export const AWAY_NOTE = 'The sound was closed while you were away.';

/** What the user is told when an upload is refused (the desktop's `_upload` sentences). */
export function uploadProblem(error: unknown): string {
  if (MobileError.instanceOf(error) && error.tag === MobileError_Tags.Server) {
    switch (error.inner.code) {
      case 'sound_too_long':
        return 'Sounds can be at most 5 seconds long.';
      case 'sound_invalid':
        return "The server couldn't use this sound.";
      case 'forbidden':
        return 'You need Manage soundboard to upload sounds.';
    }
  }
  return refusalSentence(error);
}

export function TrimPage({ serverKey, draftId }: { serverKey: string; draftId: number }) {
  const held = soundDraft(draftId);
  const [window, setWindow] = useState<SoundWindow>(() => firstWindow(held?.draft.durationMs ?? 0));
  const [volume, setVolume] = useState(100);
  const [normalize, setNormalize] = useState(true);
  const [name, setName] = useState(held?.suggestedName ?? '');
  const [emoji, setEmoji] = useState<string | undefined>(undefined);
  const [picking, setPicking] = useState(false);
  const [uploading, setUploading] = useState(false);
  const [error, setError] = useState<string | null>(null);

  // Every way out lets the file go: upload, Cancel, back (the screen unmounts).
  const live = useLive();
  useEffect(() => () => closeSoundDraft(draftId), [draftId]);

  // Away for more than a minute: let it go and say so.
  const leftAt = useRef<number | null>(null);
  useEffect(() => {
    const subscription = AppState.addEventListener('change', (state) => {
      if (state === 'background') {
        leftAt.current = Date.now();
        return;
      }
      if (state !== 'active' || leftAt.current === null) return;
      const away = Date.now() - leftAt.current;
      leftAt.current = null;
      if (away > AWAY_LIMIT_MS) {
        closeSoundDraft(draftId);
        toast(AWAY_NOTE);
        router.back();
      }
    });
    return () => subscription.remove();
  }, [draftId]);

  if (!held) return <EmptyState title={GONE} />;
  const selection = (): SoundSelectionRecord => ({ draftId, startMs: window.startMs, lengthMs: window.lengthMs, normalize, volume });
  const problem = nameProblem(name);

  const play = () => {
    setError(null);
    previewSoundDraft(selection()).catch((failure: unknown) => setError(uploadProblem(failure)));
  };
  const upload = () => {
    if (problem !== null) {
      setError(problem);
      return;
    }
    setUploading(true);
    setError(null);
    uploadSoundDraft(serverKey, selection(), name, emoji).then(
      (sound) => {
        toast(`${sound.name} added`);
        // The user may have left while it went (Cancel, back, away): going back now would pop the screen they went back to.
        if (live.current) router.back();
      },
      (failure: unknown) => {
        if (live.current) {
          setUploading(false);
          setError(uploadProblem(failure));
        } else {
          toast(uploadProblem(failure));
        }
      },
    );
  };

  return (
    <SettingsList>
      <View style={styles.pad}>
        <Text variant="footnote" color="textMuted">
          {TRIM_HINT}
        </Text>
        <TrimWaveform waveform={held.draft.waveform} durationMs={held.draft.durationMs} window={window} onChange={setWindow} />
        <View style={styles.times}>
          <Text variant="body" tabular>{`${clock(window.startMs)} – ${clock(window.startMs + window.lengthMs)}`}</Text>
          <Text variant="body" color="textMuted" tabular>{`${seconds(window.lengthMs)} s`}</Text>
        </View>
        <Button title="Play" variant="secondary" icon="play" onPress={play} />
      </View>

      <SettingsSection>
        <SettingsRow kind="text" label="Name" placeholder="Sound name" value={name} maxLength={32} onChange={setName} />
        <SettingsRow kind="action" label={emoji === undefined ? 'Choose an emoji' : `Change emoji ${emoji}`} onPress={() => setPicking(true)} />
        {emoji !== undefined && <SettingsRow kind="action" label="Remove emoji" onPress={() => setEmoji(undefined)} />}
      </SettingsSection>

      <SettingsSection>
        <SettingsRow kind="slider" label="Volume" value={volume} min={0} max={100} step={1} format={(value) => `${value} %`} onChange={setVolume} onDone={setVolume} />
        <SettingsRow kind="switch" label="Normalize loudness" detail="Makes it about as loud as other sounds." value={normalize} onChange={setNormalize} />
      </SettingsSection>

      {error !== null && <FieldError text={error} />}
      <View style={styles.buttons}>
        <Button title="Cancel" variant="secondary" disabled={uploading} onPress={() => router.back()} />
        <Button title="Upload" variant="primary" loading={uploading} onPress={() => report(Promise.resolve(upload()), 'upload sound')} />
      </View>
      <EmojiPicker
        visible={picking}
        onPick={(picked) => {
          setEmoji(picked);
          setPicking(false);
        }}
        onClose={() => setPicking(false)}
      />
    </SettingsList>
  );
}

const styles = StyleSheet.create({
  pad: { padding: space.lg, gap: space.md },
  times: { flexDirection: 'row', justifyContent: 'space-between' },
  buttons: { flexDirection: 'row', gap: space.sm, padding: space.lg },
});
