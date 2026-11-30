// One channel or category (desktop: channel_editor.dart's Overview): its
// name, topic, category, and for a voice channel its bitrate, user limit and
// text chat, then its permissions and delete.
//
// - A switch, a choice and a slider save when touched (design §6.2), each
//   sending only its own field; a slider saves when the finger lifts. What a
//   control shows is the store's live channel, with a touch on its way shown
//   until it settles; a refusal is a toast with the server's words and the
//   control shows the channel as it is again.
// - The name and the topic are text, saved with the header's Save, which
//   sends only what changed. Until the user edits one it follows the store,
//   so someone else's change shows; once edited it keeps the user's text
//   through anyone else's change to the channel.
// - A channel deleted while the page is open (by someone else) closes it
//   with the app's not-found sentence; deleting it here goes back quietly.
// - Losing Manage channels closes the page: the server sheet's stack does
//   that for every registered page (useOpenPageGuard), and an unsaved edit
//   goes with it, unsent.
import { ChannelKind, MobileError } from '@opencord/core-native';
import { router } from 'expo-router';
import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react';

import { refusalSentence, report } from '@/core';
import { deleteChannel, updateChannelFields } from '@/state/actions/channels';
import { toast } from '@/state/actions/ui';
import { useAppStore } from '@/state/store';
import { confirm, EmptyState, SettingsList, SettingsRow, SettingsSection, useSaveButton } from '@/ui';

import { permissionsRoute } from './channelPermissionsData';
import { FieldError, GONE } from './RolePage';
import { cleanChannelName, kebabName } from './kebab';
import { useLive } from './useLive';

export const NAME_REQUIRED = 'The channel needs a name.';
export const BITRATE_FOOTER = (maxKbps: number) => `Higher bitrates sound clearer and use more bandwidth. This server allows up to ${maxKbps} kbps.`;

const NAME_MAX = 100;
const TOPIC_MAX = 1024;
/** The least a voice channel's bitrate may be, in kbps (the desktop's `Channel.minBitrate`). */
export const MIN_KBPS = 8;
/** The most people a voice channel's limit may be (the desktop's `Channel.maxUserLimit`). */
export const MAX_USER_LIMIT = 99;
const DEFAULT_MAX_BITRATE = 64_000;

/** The user limit as the desktop shows it. */
export function userLimitLabel(limit: number): string {
  return limit === 0 ? 'No limit' : `${limit} ${limit === 1 ? 'person' : 'people'}`;
}

type TouchValue = boolean | number | string;

interface Pending {
  value: TouchValue;
  touch: number;
}

export function ChannelEditorPage({ serverKey, channelId }: { serverKey: string; channelId: string }) {
  const live = useLive();
  const snapshot = useAppStore((state) => state.servers[serverKey]?.snapshot);
  const channel = snapshot?.channels.find((entry) => entry.id === channelId);

  const [pending, setPending] = useState<ReadonlyMap<string, Pending>>(new Map());
  const touches = useRef(0);
  // A slider's value while the finger is down.
  const [sliding, setSliding] = useState<{ bitrate?: number; userLimit?: number }>({});
  // The text fields: null until the user edits one, while it follows the store.
  const [nameDraft, setNameDraft] = useState<string | null>(null);
  const [topicDraft, setTopicDraft] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);
  const drafts = useRef({ name: nameDraft, topic: topicDraft });
  useLayoutEffect(() => {
    drafts.current = { name: nameDraft, topic: topicDraft };
  }, [nameDraft, topicDraft]);

  // Seen, then gone: deleted by someone else (or by this page, which goes back itself).
  const seen = useRef(false);
  const deleting = useRef(false);
  const closed = useRef(false);
  useEffect(() => {
    if (channel) {
      seen.current = true;
      return;
    }
    if (!seen.current || deleting.current || closed.current) return;
    closed.current = true;
    toast(GONE);
    router.back();
  }, [channel]);

  const category = channel?.kind === ChannelKind.Category;
  const textLike = channel?.kind === ChannelKind.Text;
  const voice = channel?.kind === ChannelKind.Voice;
  const nameEdited = channel !== undefined && nameDraft !== null && cleanChannelName(nameDraft, textLike) !== channel.name;
  const topicEdited = channel !== undefined && textLike && topicDraft !== null && topicDraft.trim() !== (channel.topic ?? '');

  const onSave = useCallback(async () => {
    const current = useAppStore.getState().servers[serverKey]?.snapshot?.channels.find((entry) => entry.id === channelId);
    if (!current) return;
    const isText = current.kind === ChannelKind.Text;
    const { name, topic } = drafts.current;
    const changes: { name?: string; topic?: string } = {};
    if (name !== null) {
      const clean = cleanChannelName(name, isText);
      if (clean === '') throw new MobileError.InvalidInput({ message: NAME_REQUIRED });
      if (clean !== current.name) changes.name = clean;
    }
    if (isText && topic !== null && topic.trim() !== (current.topic ?? '')) changes.topic = topic.trim();
    setSaving(true);
    try {
      await updateChannelFields(serverKey, channelId, changes);
      // Saved: the fields follow the store again, unless edited since.
      if (drafts.current.name === name) setNameDraft(null);
      if (drafts.current.topic === topic) setTopicDraft(null);
    } finally {
      setSaving(false);
    }
  }, [channelId, serverKey]);

  useSaveButton({ dirty: nameEdited || topicEdited, saving, onSave, describe: refusalSentence });

  const touch = (key: string, value: TouchValue, save: () => Promise<void>) => {
    touches.current += 1;
    const mine = touches.current;
    setPending((current) => new Map(current).set(key, { value, touch: mine }));
    report(
      save().finally(() => {
        // A later touch on the same control keeps its own.
        setPending((current) => {
          if (current.get(key)?.touch !== mine) return current;
          const next = new Map(current);
          next.delete(key);
          return next;
        });
        setSliding((current) => (key === 'bitrate' || key === 'userLimit' ? { ...current, [key]: undefined } : current));
      }),
      'save channel',
      refusalSentence,
    );
  };

  const categories = useMemo(
    () => (snapshot?.channels ?? []).filter((entry) => entry.kind === ChannelKind.Category).sort((a, b) => a.position - b.position),
    [snapshot?.channels],
  );

  if (!snapshot || !channel) return <EmptyState title={GONE} />;

  const shown = <T extends TouchValue>(key: string, value: T): T => {
    const touched = pending.get(key)?.value;
    return touched !== undefined && typeof touched === typeof value ? (touched as T) : value;
  };
  const maxKbps = Math.floor((snapshot.voiceSettings.maxVoiceBitrate || DEFAULT_MAX_BITRATE) / 1000);
  const kbps = Math.min(Math.max(Math.floor(channel.bitrate / 1000), MIN_KBPS), maxKbps);
  const categoryIds = new Set(categories.map((entry) => entry.id));
  const parentKey = shown('parent', channel.parentId !== undefined && categoryIds.has(channel.parentId) ? channel.parentId : '0');

  const nameText = nameDraft ?? channel.name;
  const nameProblem = nameDraft !== null && cleanChannelName(nameDraft, textLike) === '' ? NAME_REQUIRED : null;
  const noun = category ? 'category' : 'channel';
  const display = textLike ? `#${channel.name}` : channel.name;

  const remove = () =>
    confirm(
      category
        ? { title: `Delete the ${channel.name} category?`, message: 'Its channels stay, outside any category.', confirmTitle: 'Delete category', destructive: true, onConfirm: runDelete }
        : { title: `Delete ${display}?`, message: `This deletes ${display} and its messages for everyone.`, confirmTitle: 'Delete channel', destructive: true, onConfirm: runDelete },
    );
  function runDelete() {
    deleting.current = true;
    report(
      deleteChannel(serverKey, channelId).then(
        () => {
          if (live.current) router.back();
        },
        (error: unknown) => {
          deleting.current = false;
          throw error;
        },
      ),
      'delete channel',
      refusalSentence,
    );
  }

  return (
    <SettingsList>
      <SettingsSection>
        <SettingsRow
          kind="text"
          label={category ? 'Category name' : 'Channel name'}
          value={nameText}
          maxLength={NAME_MAX}
          onChange={(text) => setNameDraft(textLike ? kebabName(text) : text)}
        />
        {textLike && (
          <SettingsRow
            kind="text"
            label="Channel topic"
            placeholder="Let everyone know what this channel is for"
            value={topicDraft ?? channel.topic ?? ''}
            maxLength={TOPIC_MAX}
            multiline
            onChange={setTopicDraft}
          />
        )}
      </SettingsSection>
      {nameProblem !== null && <FieldError text={nameProblem} />}

      {voice && (
        <>
          <SettingsSection footer={BITRATE_FOOTER(maxKbps)}>
            <SettingsRow
              kind="slider"
              label="Bitrate"
              value={sliding.bitrate ?? shown('bitrate', kbps)}
              min={MIN_KBPS}
              max={maxKbps}
              step={8}
              format={(value) => `${value} kbps`}
              onChange={(value) => setSliding((current) => ({ ...current, bitrate: value }))}
              onDone={(value) => touch('bitrate', value, () => updateChannelFields(serverKey, channelId, { bitrate: value * 1000 }))}
            />
            <SettingsRow
              kind="slider"
              label="User limit"
              value={sliding.userLimit ?? shown('userLimit', channel.userLimit)}
              min={0}
              max={MAX_USER_LIMIT}
              step={1}
              format={userLimitLabel}
              onChange={(value) => setSliding((current) => ({ ...current, userLimit: value }))}
              onDone={(value) => touch('userLimit', value, () => updateChannelFields(serverKey, channelId, { userLimit: value }))}
            />
          </SettingsSection>
          <SettingsSection>
            <SettingsRow
              kind="switch"
              label="Text chat in this channel"
              detail="People in voice can write messages here"
              value={shown('textInVoice', channel.textInVoice)}
              onChange={(value) => touch('textInVoice', value, () => updateChannelFields(serverKey, channelId, { textInVoice: value }))}
            />
          </SettingsSection>
        </>
      )}

      <SettingsSection>
        {!category && (
          <SettingsRow
            kind="choice"
            label="Category"
            value={parentKey}
            options={[{ key: '0', label: 'No category' }, ...categories.map((entry) => ({ key: entry.id, label: entry.name }))]}
            onChange={(key) => touch('parent', key, () => updateChannelFields(serverKey, channelId, { parentId: key }))}
          />
        )}
        <SettingsRow kind="link" label="Permissions" onPress={() => router.push(permissionsRoute(serverKey, channelId))} />
      </SettingsSection>

      <SettingsSection>
        <SettingsRow kind="destructive" label={`Delete ${noun}`} onPress={remove} />
      </SettingsSection>
    </SettingsList>
  );
}

