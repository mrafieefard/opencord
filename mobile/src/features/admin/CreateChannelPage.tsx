// Make a channel or a category (desktop: create_channel_dialog.dart): the
// kind (a channel is text or voice), the name (kebab case for text, as the
// desktop types it), a topic for a text channel and the category it goes in.
// Nothing is sent until Create; the server's refusal is a toast and the form
// stays as it is. Plugin channel types are P6's.
import { ChannelKind } from '@opencord/core-native';
import { router } from 'expo-router';
import { useState } from 'react';
import { StyleSheet, View } from 'react-native';

import { refusalSentence, report } from '@/core';
import { createChannel } from '@/state/actions/channels';
import { useAppStore } from '@/state/store';
import { Button, SettingsList, SettingsRow, SettingsSection, space } from '@/ui';

import { cleanChannelName, kebabName } from './kebab';
import type { NewKind } from './ChannelsPage';
import { useLive } from './useLive';

const NAME_MAX = 100;
const TOPIC_MAX = 1024;

export function CreateChannelPage({ serverKey, kind }: { serverKey: string; kind: NewKind }) {
  const channels = useAppStore((state) => state.servers[serverKey]?.snapshot?.channels);
  const [voice, setVoice] = useState(false);
  const [name, setName] = useState('');
  const [topic, setTopic] = useState('');
  const [parentId, setParentId] = useState('0');
  const [busy, setBusy] = useState(false);
  const live = useLive();

  const category = kind === 'category';
  const channelKind = category ? ChannelKind.Category : voice ? ChannelKind.Voice : ChannelKind.Text;
  const textLike = channelKind === ChannelKind.Text;
  const clean = cleanChannelName(name, textLike);
  const categories = (channels ?? []).filter((entry) => entry.kind === ChannelKind.Category).sort((a, b) => a.position - b.position);

  const create = () => {
    if (clean === '' || busy) return;
    setBusy(true);
    report(
      createChannel(serverKey, channelKind, clean, textLike && topic.trim() !== '' ? topic.trim() : undefined, category || parentId === '0' ? undefined : parentId)
        .then(() => {
          if (live.current) router.back();
        })
        .finally(() => {
          if (live.current) setBusy(false);
        }),
      'create channel',
      refusalSentence,
    );
  };

  return (
    <SettingsList>
      {!category && (
        <SettingsSection title="Channel type">
          <SettingsRow kind="check" label="Text" detail="Messages, links and code" checked={!voice} onPress={() => setVoice(false)} />
          <SettingsRow kind="check" label="Voice" detail="Talk, share your screen" checked={voice} onPress={() => setVoice(true)} />
        </SettingsSection>
      )}
      <SettingsSection>
        <SettingsRow
          kind="text"
          label={category ? 'Category name' : 'Channel name'}
          placeholder={category ? 'New category' : textLike ? 'new-channel' : 'New channel'}
          value={name}
          maxLength={NAME_MAX}
          onChange={(text) => setName(textLike ? kebabName(text) : text)}
        />
        {textLike && (
          <SettingsRow kind="text" label="Channel topic" placeholder="Let everyone know what this channel is for" value={topic} maxLength={TOPIC_MAX} multiline onChange={setTopic} />
        )}
      </SettingsSection>
      {!category && (
        <SettingsSection>
          <SettingsRow
            kind="choice"
            label="Category"
            value={parentId}
            options={[{ key: '0', label: 'No category' }, ...categories.map((entry) => ({ key: entry.id, label: entry.name }))]}
            onChange={setParentId}
          />
        </SettingsSection>
      )}
      <View style={styles.button}>
        <Button title={category ? 'Create category' : 'Create channel'} variant="primary" loading={busy} disabled={clean === ''} onPress={create} />
      </View>
    </SettingsList>
  );
}

const styles = StyleSheet.create({
  button: { padding: space.lg },
});
