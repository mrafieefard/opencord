// One sound (desktop: `Edit sound` in soundboard_page.dart): its name, emoji
// and volume, Preview, and Delete sound. The emoji and the volume save when
// touched (the volume when the finger lifts); the name is text, saved with
// the header's Save. A refusal is a toast with the server's words and the
// control shows the sound as it is again.
import { MobileError } from '@opencord/core-native';
import { router } from 'expo-router';
import { useCallback, useEffect, useLayoutEffect, useRef, useState } from 'react';

import { refusalSentence, report } from '@/core';
import { EmojiPicker } from '@/features/emoji/EmojiPicker';
import { deleteSound, previewSound, updateSoundFields } from '@/state/actions/soundboardAdmin';
import { toast } from '@/state/actions/ui';
import { useAppStore } from '@/state/store';
import { confirm, EmptyState, SettingsList, SettingsRow, SettingsSection, useSaveButton } from '@/ui';

import { FieldError, GONE } from './RolePage';
import { NAME_PROBLEM, nameProblem } from './trimMath';
import { usePending } from './usePending';
import { useLive } from './useLive';

export function SoundEditPage({ serverKey, soundId }: { serverKey: string; soundId: string }) {
  const live = useLive();
  const sound = useAppStore((state) => state.servers[serverKey]?.snapshot?.soundboardSounds.find((entry) => entry.id === soundId));
  const [nameDraft, setNameDraft] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);
  const [picking, setPicking] = useState(false);
  const drafts = useRef(nameDraft);
  useLayoutEffect(() => {
    drafts.current = nameDraft;
  }, [nameDraft]);
  const { shown, preview, touch } = usePending();

  // Seen, then gone: deleted by someone else (or by this page, which goes back itself).
  const seen = useRef(false);
  const deleting = useRef(false);
  const closed = useRef(false);
  useEffect(() => {
    if (sound) {
      seen.current = true;
      return;
    }
    if (!seen.current || deleting.current || closed.current) return;
    closed.current = true;
    toast(GONE);
    router.back();
  }, [sound]);

  const nameEdited = sound !== undefined && nameDraft !== null && nameDraft.trim() !== sound.name;
  const onSave = useCallback(async () => {
    const draft = drafts.current;
    if (draft === null) return;
    const problem = nameProblem(draft);
    if (problem !== null) throw new MobileError.InvalidInput({ message: NAME_PROBLEM });
    setSaving(true);
    try {
      await updateSoundFields(serverKey, soundId, { name: draft.trim() });
      if (drafts.current === draft) setNameDraft(null);
    } finally {
      setSaving(false);
    }
  }, [serverKey, soundId]);
  useSaveButton({ dirty: nameEdited, saving, onSave, describe: refusalSentence });

  if (!sound) return <EmptyState title={GONE} />;
  const problem = nameDraft !== null ? nameProblem(nameDraft) : null;

  const remove = () =>
    confirm({
      title: `Delete ${sound.name}?`,
      message: 'It is removed from the soundboard for everyone.',
      confirmTitle: 'Delete sound',
      destructive: true,
      onConfirm: () => {
        deleting.current = true;
        report(
          deleteSound(serverKey, soundId).then(
            () => {
              if (live.current) router.back();
            },
            (error: unknown) => {
              deleting.current = false;
              throw error;
            },
          ),
          'delete sound',
          refusalSentence,
        );
      },
    });

  return (
    <SettingsList>
      <SettingsSection>
        <SettingsRow kind="text" label="Name" placeholder="Sound name" value={nameDraft ?? sound.name} maxLength={32} onChange={setNameDraft} />
        <SettingsRow kind="action" label={sound.emoji === undefined ? 'Choose an emoji' : `Change emoji ${sound.emoji}`} onPress={() => setPicking(true)} />
        {sound.emoji !== undefined && <SettingsRow kind="action" label="Remove emoji" onPress={() => touch('emoji', '', () => updateSoundFields(serverKey, soundId, { emoji: '' }), 'save sound')} />}
      </SettingsSection>
      {problem !== null && <FieldError text={problem} />}
      <SettingsSection>
        <SettingsRow
          kind="slider"
          label="Volume"
          value={shown('volume', sound.volume)}
          min={0}
          max={100}
          step={1}
          format={(value) => `${value} %`}
          onChange={(value) => preview('volume', value)}
          onDone={(value) => touch('volume', value, () => updateSoundFields(serverKey, soundId, { volume: value }), 'save sound')}
        />
        <SettingsRow kind="action" label="Preview" onPress={() => report(previewSound(serverKey, sound), 'preview sound', refusalSentence)} />
      </SettingsSection>
      <SettingsSection>
        <SettingsRow kind="destructive" label="Delete sound" onPress={remove} />
      </SettingsSection>
      <EmojiPicker
        visible={picking}
        onPick={(picked) => {
          setPicking(false);
          touch('emoji', picked, () => updateSoundFields(serverKey, soundId, { emoji: picked }), 'save sound');
        }}
        onClose={() => setPicking(false)}
      />
    </SettingsList>
  );
}
