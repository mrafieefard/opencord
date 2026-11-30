// The server's overview (desktop: overview_page.dart): its icon, name and
// description, who may join, and the address and fingerprint to share.
//
// - The icon and the switch save when touched (design §6.2); the name and
//   the description are text, saved with the header's Save, which sends
//   only what changed. Until the user edits one it follows the store, so
//   someone else's change shows; once edited it keeps the user's text.
// - A refusal is a toast with the server's words and the control shows the
//   server as it is again.
import * as Clipboard from 'expo-clipboard';
import { MobileError } from '@opencord/core-native';
import { useCallback, useLayoutEffect, useRef, useState } from 'react';
import { ActivityIndicator, StyleSheet, View } from 'react-native';

import { refusalSentence, report } from '@/core';
import { pickPhoto } from '@/features/media/pickPhoto';
import { useImageFile } from '@/features/servers/useImageFile';
import { groupedFingerprint } from '@/features/servers/IdentityChangedScreen';
import { setServerIcon, updateServerFields } from '@/state/actions/server';
import { toast } from '@/state/actions/ui';
import { useAppStore } from '@/state/store';
import { EmptyState, ServerIcon, SettingsList, SettingsRow, SettingsSection, space, useSaveButton, useTheme } from '@/ui';

import { FieldError, GONE } from './RolePage';

export const NAME_REQUIRED = 'The server needs a name.';
export const ICON_FOOTNOTE = 'PNG, JPEG, GIF or WebP, up to 8 MB. The middle square is kept, at 256 pixels.';
export const ADDRESS_FOOTER = 'Share both: people compare the fingerprint when they add the server by its address. Invite links carry it for them.';
export const NO_FINGERPRINT = 'A public certificate vouches for this server';
const NAME_MAX = 100;
const DESCRIPTION_MAX = 500;
const ICON_SIZE = 80;

export function OverviewPage({ serverKey }: { serverKey: string }) {
  const { colors } = useTheme();
  const server = useAppStore((state) => state.servers[serverKey]);
  const snapshot = server?.snapshot;
  const iconFile = useImageFile(serverKey, snapshot?.iconHash);

  // The text fields: null until the user edits one, while it follows the store.
  const [nameDraft, setNameDraft] = useState<string | null>(null);
  const [descriptionDraft, setDescriptionDraft] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);
  const drafts = useRef({ name: nameDraft, description: descriptionDraft });
  useLayoutEffect(() => {
    drafts.current = { name: nameDraft, description: descriptionDraft };
  }, [descriptionDraft, nameDraft]);
  // A touch on its way: the switch shows its value, the icon a spinner.
  const [openJoin, setOpenJoin] = useState<boolean | null>(null);
  const [iconBusy, setIconBusy] = useState(false);
  const touches = useRef(0);

  const nameEdited = Boolean(snapshot) && nameDraft !== null && nameDraft.trim() !== snapshot?.name;
  const descriptionEdited = Boolean(snapshot) && descriptionDraft !== null && descriptionDraft.trim() !== snapshot?.description;

  const onSave = useCallback(async () => {
    const current = useAppStore.getState().servers[serverKey]?.snapshot;
    if (!current) return;
    const { name, description } = drafts.current;
    const changes: { name?: string; description?: string } = {};
    if (name !== null) {
      if (name.trim() === '') throw new MobileError.InvalidInput({ message: NAME_REQUIRED });
      if (name.trim() !== current.name) changes.name = name.trim();
    }
    if (description !== null && description.trim() !== current.description) changes.description = description.trim();
    setSaving(true);
    try {
      await updateServerFields(serverKey, changes);
      // Saved: the fields follow the store again, unless edited since.
      if (drafts.current.name === name) setNameDraft(null);
      if (drafts.current.description === description) setDescriptionDraft(null);
    } finally {
      setSaving(false);
    }
  }, [serverKey]);

  useSaveButton({ dirty: nameEdited || descriptionEdited, saving, onSave, describe: refusalSentence });

  if (!server || !snapshot) return <EmptyState title={GONE} />;

  const hasIcon = snapshot.iconHash !== undefined;
  const choosePicture = () =>
    report(
      pickPhoto({ title: 'Server icon', allowRemove: hasIcon }).then(async (picked) => {
        if (picked.kind === 'cancelled') return;
        setIconBusy(true);
        try {
          await setServerIcon(serverKey, picked.kind === 'picked' ? picked.file.path : undefined);
        } finally {
          setIconBusy(false);
        }
      }),
      'change server icon',
      refusalSentence,
    );

  const toggleOpenJoin = (value: boolean) => {
    touches.current += 1;
    const mine = touches.current;
    setOpenJoin(value);
    report(
      updateServerFields(serverKey, { openJoin: value }).finally(() => {
        // A later touch keeps its own value shown.
        if (touches.current === mine) setOpenJoin(null);
      }),
      'save server',
      refusalSentence,
    );
  };

  const copy = (text: string, done: string) => report(Clipboard.setStringAsync(text).then(() => toast(done)), 'copy');
  const fingerprint = server.entry.fingerprint;
  const nameProblem = nameDraft !== null && nameDraft.trim() === '' ? NAME_REQUIRED : null;

  return (
    <SettingsList>
      <View style={styles.icon}>
        <View>
          <ServerIcon name={snapshot.name} file={iconFile} size={ICON_SIZE} />
          {iconBusy && (
            <View style={[StyleSheet.absoluteFill, styles.busy, { backgroundColor: colors.scrim }]}>
              <ActivityIndicator color={colors.accent} size="small" />
            </View>
          )}
        </View>
      </View>
      <SettingsSection footer={ICON_FOOTNOTE}>
        <SettingsRow kind="action" label={hasIcon ? 'Change' : 'Add a picture'} onPress={choosePicture} disabled={iconBusy} />
        {hasIcon && <SettingsRow kind="destructive" label="Remove" disabled={iconBusy} onPress={() => report(removeIcon(serverKey, setIconBusy), 'remove server icon', refusalSentence)} />}
      </SettingsSection>

      <SettingsSection>
        <SettingsRow kind="text" label="Name" value={nameDraft ?? snapshot.name} maxLength={NAME_MAX} onChange={setNameDraft} />
        <SettingsRow
          kind="text"
          label="Description"
          placeholder="What this server is about"
          value={descriptionDraft ?? snapshot.description}
          maxLength={DESCRIPTION_MAX}
          multiline
          onChange={setDescriptionDraft}
        />
      </SettingsSection>
      {nameProblem !== null && <FieldError text={nameProblem} />}

      <SettingsSection>
        <SettingsRow
          kind="switch"
          label="Open to anyone with the address"
          detail="Off: people need an invite to join"
          value={openJoin ?? snapshot.openJoin}
          onChange={toggleOpenJoin}
        />
      </SettingsSection>

      <SettingsSection title="Address" footer={ADDRESS_FOOTER}>
        <SettingsRow kind="value" label="Address" value={serverKey} mono />
        <SettingsRow kind="action" label="Copy address" onPress={() => copy(serverKey, 'Address copied')} />
        <SettingsRow kind="value" label="Fingerprint" value={fingerprint === undefined ? NO_FINGERPRINT : groupedFingerprint(fingerprint)} mono={fingerprint !== undefined} />
        {fingerprint !== undefined && <SettingsRow kind="action" label="Copy fingerprint" onPress={() => copy(groupedFingerprint(fingerprint), 'Fingerprint copied')} />}
      </SettingsSection>
    </SettingsList>
  );
}

async function removeIcon(serverKey: string, busy: (value: boolean) => void): Promise<void> {
  busy(true);
  try {
    await setServerIcon(serverKey, undefined);
  } finally {
    busy(false);
  }
}

const styles = StyleSheet.create({
  icon: { alignItems: 'center', paddingVertical: space.lg },
  busy: { alignItems: 'center', justifyContent: 'center' },
});

