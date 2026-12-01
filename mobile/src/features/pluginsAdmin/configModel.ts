// A plugin's settings as the phone edits them (phone P6, Task 5): what each
// field starts as, which ones block saving, and which changed (only those
// are sent). Pure; ConfigFields.tsx draws it.
//
// A Secret's value never comes to the phone (the record says only that it
// has one). `values[key]` for a Secret is what the person typed to replace
// it, empty otherwise, and an empty Secret is never sent, so saving the
// other settings keeps it.
import { PluginConfigKind, type PluginConfigFieldRecord, type PluginConfigValueRecord, type PluginRecord } from '@opencord/core-native';

export type ConfigValues = Readonly<Record<string, string>>;

/** The values to start from: the record's, a Secret's always empty. */
export function initialConfig(plugin: Pick<PluginRecord, 'configFields' | 'config'>): Record<string, string> {
  const values: Record<string, string> = {};
  for (const field of plugin.configFields) {
    values[field.key] = field.kind === PluginConfigKind.Secret ? '' : (plugin.config.find((value) => value.key === field.key)?.value ?? '');
  }
  return values;
}

/** Whether the server holds a value for this Secret already. */
export function secretIsSet(plugin: Pick<PluginRecord, 'config'>, key: string): boolean {
  return plugin.config.find((value) => value.key === key)?.hasValue === true;
}

function blank(field: PluginConfigFieldRecord, values: ConfigValues, hasSecret: (key: string) => boolean): boolean {
  switch (field.kind) {
    // Always have an answer: off, or the first choice.
    case PluginConfigKind.Boolean:
      return false;
    case PluginConfigKind.Choice:
      return field.choices.length === 0 && (values[field.key] ?? '') === '';
    case PluginConfigKind.Secret:
      return !hasSecret(field.key) && (values[field.key] ?? '') === '';
    default:
      return (values[field.key] ?? '').trim() === '';
  }
}

/** The first required setting still empty, or null. Saving waits for it. */
export function missingRequired(fields: readonly PluginConfigFieldRecord[], values: ConfigValues, hasSecret: (key: string) => boolean): PluginConfigFieldRecord | null {
  return fields.find((field) => field.required && blank(field, values, hasSecret)) ?? null;
}

export function badNumber(field: PluginConfigFieldRecord, values: ConfigValues): boolean {
  const value = (values[field.key] ?? '').trim();
  return field.kind === PluginConfigKind.Number && value !== '' && !Number.isFinite(Number(value));
}

/** A Number that isn't one, in a sentence; null when every one is fine. */
export function configProblem(fields: readonly PluginConfigFieldRecord[], values: ConfigValues): string | null {
  const bad = fields.find((field) => badNumber(field, values));
  return bad ? `${bad.label} must be a valid number` : null;
}

/**
 * The settings to send: those changed from where they started. A Secret goes
 * only when something was typed for it, so a kept one is never resent. The
 * server keeps every setting not sent. [fillChoices] is for an install.
 */
export function configToSend(fields: readonly PluginConfigFieldRecord[], initial: ConfigValues, values: ConfigValues, fillChoices = false): PluginConfigValueRecord[] {
  return fields.flatMap((field) => {
    let value = field.kind === PluginConfigKind.Secret ? (values[field.key] ?? '') : (values[field.key] ?? '').trim();
    // An install fills a Choice nobody set with its first option, the one it shows (the desktop's review does too);
    // a saved plugin's page sends one only when it is picked.
    if (fillChoices && field.kind === PluginConfigKind.Choice && value === '') value = field.choices[0] ?? '';
    if (field.kind === PluginConfigKind.Secret) return value === '' ? [] : [{ key: field.key, value, hasValue: true }];
    if (value === (initial[field.key] ?? '').trim()) return [];
    return [{ key: field.key, value, hasValue: value !== '' }];
  });
}
