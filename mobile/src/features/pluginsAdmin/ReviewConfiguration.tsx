// The review sheet's `Configuration` section, for now: Text and Number
// settings can be typed; every other kind (Secret, Boolean, Choice, Role,
// Channel, User) is listed and set on the plugin's page once it's
// installed; a required one of those makes the server refuse the install
// (`<label> is required`, shown on the page) until Task 5's fields.
// Task 5 replaces this file's component with ConfigFields.tsx, keeping the
// same props (fields, values, onChange). No secret ever passes through it.
import { PluginConfigKind, type PluginConfigFieldRecord, type PluginConfigValueRecord, type PluginRecord } from '@opencord/core-native';

import { SettingsRow, SettingsSection } from '@/ui';

export const SET_LATER = 'Set after installing';
/**
 * A required setting of a kind this section can't type yet: the server
 * refuses the install without it (`<label> is required`), so the row
 * doesn't say it can wait.
 */
export const REQUIRED = 'Required';
export const CONFIG_NOTE = "The other settings are on the plugin's page once it's installed.";
const MAX_VALUE = 1000;

/** The kinds this section can type in. */
function typed(field: PluginConfigFieldRecord): boolean {
  return field.kind === PluginConfigKind.Text || field.kind === PluginConfigKind.Number;
}

/** What the typed settings start as: the record's values (an update's), never a secret's. */
export function initialConfig(plugin: Pick<PluginRecord, 'configFields' | 'config'>): Record<string, string> {
  const values: Record<string, string> = {};
  for (const field of plugin.configFields) {
    if (!typed(field)) continue;
    values[field.key] = plugin.config.find((value) => value.key === field.key)?.value ?? '';
  }
  return values;
}

/** A typed Number that isn't one, as the desktop says it; null when every one is fine. */
export function configProblem(fields: readonly PluginConfigFieldRecord[], values: Readonly<Record<string, string>>): string | null {
  for (const field of fields) {
    const value = values[field.key]?.trim() ?? '';
    if (field.kind === PluginConfigKind.Number && value !== '' && !Number.isFinite(Number(value))) return `${field.label} must be a valid number`;
  }
  return null;
}

/**
 * The settings to send: only those typed differently from where they
 * started. The server keeps every setting not sent (an update keeps the
 * installed version's), so nothing untouched is resent.
 */
export function configToSend(fields: readonly PluginConfigFieldRecord[], initial: Readonly<Record<string, string>>, values: Readonly<Record<string, string>>): PluginConfigValueRecord[] {
  return fields.flatMap((field) => {
    if (!typed(field)) return [];
    const value = (values[field.key] ?? '').trim();
    if (value === (initial[field.key] ?? '').trim()) return [];
    return [{ key: field.key, value, hasValue: value !== '' }];
  });
}

export interface ReviewConfigurationProps {
  fields: readonly PluginConfigFieldRecord[];
  values: Readonly<Record<string, string>>;
  onChange: (key: string, value: string) => void;
}

export function ReviewConfiguration({ fields, values, onChange }: ReviewConfigurationProps) {
  if (fields.length === 0) return null;
  const later = fields.some((field) => !typed(field) && !field.required);
  return (
    <SettingsSection title="Configuration" footer={later ? CONFIG_NOTE : undefined}>
      {fields.map((field) =>
        typed(field) ? (
          <SettingsRow
            key={field.key}
            kind="text"
            label={field.label}
            placeholder={field.label}
            value={values[field.key] ?? ''}
            maxLength={MAX_VALUE}
            onChange={(value) => onChange(field.key, value)}
          />
        ) : (
          <SettingsRow key={field.key} kind="value" label={field.label} value={field.required ? REQUIRED : SET_LATER} />
        ),
      )}
    </SettingsSection>
  );
}
