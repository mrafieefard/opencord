// Server settings → Upload settings (desktop: uploads_page.dart): the file
// types members may not upload. Adding and removing an extension each take
// effect when touched (design §6.2), worked out from the list as the store
// has it then, so two quick touches both land.
import { useState } from 'react';
import { StyleSheet } from 'react-native';

import { refusalSentence, report } from '@/core';
import { changeBlockedExtensions } from '@/state/actions/serverSettings';
import { useAppStore } from '@/state/store';
import { EmptyState, IconButton, Row, SettingsList, SettingsRow, SettingsSection, space, Text } from '@/ui';

import { BLOCK_PROGRAMS_PRESET, INVALID_EXTENSION, normalizeExtension, withExtensions } from './extensions';
import { FieldError, GONE } from './RolePage';

export const BLOCKED_FOOTER = 'Files with these extensions will be rejected when members try to upload them.';

export function UploadsPage({ serverKey }: { serverKey: string }) {
  const snapshot = useAppStore((state) => state.servers[serverKey]?.snapshot);
  const [text, setText] = useState('');
  const [error, setError] = useState<string | null>(null);
  if (!snapshot) return <EmptyState title={GONE} />;
  const blocked = snapshot.uploadSettings.blockedExtensions;

  const add = () => {
    const extension = normalizeExtension(text);
    if (extension === null) {
      setError(INVALID_EXTENSION);
      return;
    }
    setError(null);
    // The text stays until the server has taken it: a refusal leaves it to try again.
    report(
      changeBlockedExtensions(serverKey, (current) => withExtensions(current, [extension])).then(() => setText((now) => (normalizeExtension(now) === extension ? '' : now))),
      'block extension',
      refusalSentence,
    );
  };
  const remove = (extension: string) =>
    report(changeBlockedExtensions(serverKey, (current) => current.filter((entry) => entry !== extension)), 'unblock extension', refusalSentence);
  const blockPrograms = () => report(changeBlockedExtensions(serverKey, (current) => withExtensions(current, BLOCK_PROGRAMS_PRESET)), 'block programs', refusalSentence);

  return (
    <SettingsList>
      <SettingsSection title="Blocked file types" footer={BLOCKED_FOOTER}>
        <SettingsRow
          kind="text"
          label="Add extension"
          placeholder="Add extension, e.g. exe or sh"
          value={text}
          maxLength={40}
          onChange={(value) => {
            setText(value);
            setError(null);
          }}
        />
        <SettingsRow kind="action" label="Add" onPress={add} disabled={text.trim() === ''} />
        <SettingsRow kind="action" label="Block programs" onPress={blockPrograms} />
      </SettingsSection>
      {error !== null && <FieldError text={error} />}
      {blocked.length > 0 && (
        <SettingsSection>
          {blocked.map((extension) => (
            <Row key={extension} accessibilityLabel={extension} height={48} style={styles.row}>
              <Text variant="body" numberOfLines={1} style={styles.name}>
                {extension}
              </Text>
              <IconButton icon="close" label={`Remove ${extension}`} size={40} onPress={() => remove(extension)} />
            </Row>
          ))}
        </SettingsSection>
      )}
    </SettingsList>
  );
}

const styles = StyleSheet.create({
  row: { paddingLeft: space.lg, paddingRight: space.sm },
  name: { flex: 1 },
});
