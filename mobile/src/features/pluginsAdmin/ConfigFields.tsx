// A plugin's settings (desktop: plugin_config_fields.dart), one row per
// field kind, in the desktop's words: Text, Secret (`Required secret`, a
// saved one shown as dots with `Replace`), Number (`Must be a valid
// number`), Boolean, Choice, Role (`Select role...`), Channel (`Select
// channel...`) and User (`Select user...`). Used by the install review
// and the plugin's page; a required one is marked `*`.
import { ChannelKind, PluginConfigKind, type PluginConfigFieldRecord } from '@opencord/core-native';
import { useMemo, useState } from 'react';
import { StyleSheet, View } from 'react-native';

import { FieldError } from '@/features/admin/RolePage';
import { useAppStore } from '@/state/store';
import { Button, SettingsRow, SettingsSection, space, Text } from '@/ui';
import type { ChoiceOption } from '@/ui/settings/SettingsRow.types';

import { badNumber, type ConfigValues } from './configModel';

const MAX_VALUE = 1000;
export const SECRET_DOTS = '••••••';
export const BAD_NUMBER = 'Must be a valid number';

export interface ConfigFieldsProps {
  serverKey: string;
  fields: readonly PluginConfigFieldRecord[];
  values: ConfigValues;
  onChange: (key: string, value: string) => void;
  /** Whether the server holds a value for a Secret already. */
  secretIsSet: (key: string) => boolean;
  disabled?: boolean;
  /** The section's title: `Configuration` in the install review, `Settings` on the plugin's page. */
  title?: string;
}

const PLACEHOLDER = {
  [PluginConfigKind.Role]: 'Select role...',
  [PluginConfigKind.Channel]: 'Select channel...',
  [PluginConfigKind.User]: 'Select user...',
} as const;

export function ConfigFields({ serverKey, fields, values, onChange, secretIsSet, disabled = false, title = 'Settings' }: ConfigFieldsProps) {
  const snapshot = useAppStore((state) => state.servers[serverKey]?.snapshot);
  const [replacing, setReplacing] = useState<ReadonlySet<string>>(new Set());

  const pickers = useMemo(
    () => ({
      [PluginConfigKind.Role]: (snapshot?.roles ?? []).map((role) => ({ key: role.id, label: role.name })),
      [PluginConfigKind.Channel]: (snapshot?.channels ?? []).filter((channel) => channel.kind !== ChannelKind.Category).map((channel) => ({ key: channel.id, label: `#${channel.name}` })),
      [PluginConfigKind.User]: (snapshot?.members ?? []).map((member) => ({ key: member.user.id, label: member.nickname ?? member.user.displayName })),
    }),
    [snapshot],
  );

  if (fields.length === 0) return null;
  return (
    <SettingsSection title={title}>
      {fields.map((field) => {
        const label = field.required ? `${field.label} *` : field.label;
        const value = values[field.key] ?? '';
        switch (field.kind) {
          case PluginConfigKind.Boolean:
            return <SettingsRow key={field.key} kind="switch" label={label} value={value.toLowerCase() === 'true'} disabled={disabled} onChange={(on) => onChange(field.key, on ? 'true' : 'false')} />;
          case PluginConfigKind.Choice: {
            const options = field.choices.map((choice) => ({ key: choice, label: choice }));
            return <SettingsRow key={field.key} kind="choice" label={label} value={value !== '' ? value : (field.choices[0] ?? '')} options={options} onChange={(key) => onChange(field.key, key)} />;
          }
          case PluginConfigKind.Role:
          case PluginConfigKind.Channel:
          case PluginConfigKind.User: {
            const placeholder = PLACEHOLDER[field.kind];
            // Unset shows the placeholder; a non-required field can be cleared back to it.
            const options: ChoiceOption[] = [{ key: '', label: placeholder }, ...pickers[field.kind]];
            return <SettingsRow key={field.key} kind="choice" label={label} value={value} options={options} onChange={(key) => onChange(field.key, key)} />;
          }
          case PluginConfigKind.Number:
            return (
              <View key={field.key}>
                <SettingsRow kind="text" label={label} placeholder={field.required ? 'Required number' : 'Number'} value={value} maxLength={MAX_VALUE} numeric onChange={(next) => onChange(field.key, next)} />
                {badNumber(field, values) && <FieldError text={BAD_NUMBER} />}
              </View>
            );
          case PluginConfigKind.Secret: {
            // A saved secret is never shown: dots, and Replace to type a new one.
            if (secretIsSet(field.key) && !replacing.has(field.key)) {
              return (
                <View key={field.key} style={styles.secret}>
                  <View style={styles.secretText}>
                    <Text variant="body">{label}</Text>
                    <Text variant="footnote" color="textMuted">
                      {SECRET_DOTS}
                    </Text>
                  </View>
                  <Button title="Replace" variant="secondary" disabled={disabled} onPress={() => setReplacing((current) => new Set(current).add(field.key))} />
                </View>
              );
            }
            return <SettingsRow key={field.key} kind="text" label={label} placeholder={field.required ? 'Required secret' : 'Secret'} value={value} maxLength={MAX_VALUE} secure onChange={(next) => onChange(field.key, next)} />;
          }
          default:
            return <SettingsRow key={field.key} kind="text" label={label} placeholder={field.required ? 'Required' : field.label} value={value} maxLength={MAX_VALUE} onChange={(next) => onChange(field.key, next)} />;
        }
      })}
    </SettingsSection>
  );
}

const styles = StyleSheet.create({
  secret: { flexDirection: 'row', alignItems: 'center', gap: space.md, paddingHorizontal: space.lg, paddingVertical: space.sm },
  secretText: { flex: 1 },
});
