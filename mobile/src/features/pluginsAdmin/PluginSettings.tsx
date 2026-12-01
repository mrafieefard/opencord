// The Settings section of a plugin's page: the fields and a Save that is
// off until a required one is filled and something changed. Only changed
// values are sent, and a Secret only when a new one was typed; after a save
// the typed text is dropped (a secret is never kept in state longer than
// its field).
import type { PluginRecord } from '@opencord/core-native';
import { useState } from 'react';
import { StyleSheet, View } from 'react-native';

import { refusalSentence } from '@/core';
import { errorKind } from '@/core/errors';
import { FieldError } from '@/features/admin/RolePage';
import { saveConfig } from '@/state/actions/plugins';
import { toast } from '@/state/actions/ui';
import { Button, space } from '@/ui';

import { ConfigFields } from './ConfigFields';
import { configProblem, configToSend, initialConfig, missingRequired, secretIsSet } from './configModel';

export function PluginSettings({ serverKey, plugin }: { serverKey: string; plugin: PluginRecord }) {
  const [initial, setInitial] = useState(() => initialConfig(plugin));
  const [values, setValues] = useState(initial);
  // Bumped by a save: the fields start over (a Replace that was open closes).
  const [version, setVersion] = useState(0);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  if (plugin.configFields.length === 0) return null;

  const hasSecret = (key: string) => secretIsSet(plugin, key);
  const changes = configToSend(plugin.configFields, initial, values);
  const missing = missingRequired(plugin.configFields, values, hasSecret);
  const problem = configProblem(plugin.configFields, values);
  const canSave = !busy && changes.length > 0 && missing === null && problem === null;

  const save = () => {
    if (!canSave) return;
    setBusy(true);
    setError(null);
    saveConfig(serverKey, plugin.id, changes).then(
      (saved) => {
        const next = initialConfig(saved);
        setInitial(next);
        setValues(next);
        setVersion((current) => current + 1);
        setBusy(false);
        toast('Settings saved');
      },
      (failure: unknown) => {
        console.warn(`save plugin settings failed: ${errorKind(failure)}`);
        setBusy(false);
        setError(refusalSentence(failure));
      },
    );
  };

  return (
    <>
      <ConfigFields key={version} serverKey={serverKey} fields={plugin.configFields} values={values} secretIsSet={hasSecret} disabled={busy} onChange={(key, value) => setValues((current) => ({ ...current, [key]: value }))} />
      {missing !== null && <FieldError text={`${missing.label} is required`} />}
      {error !== null && <FieldError text={error} />}
      <View style={styles.buttons}>
        <Button title="Save" variant="primary" loading={busy} disabled={!canSave} onPress={save} />
      </View>
    </>
  );
}

const styles = StyleSheet.create({ buttons: { paddingHorizontal: space.lg, paddingVertical: space.md } });
