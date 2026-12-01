// Pieces of the plugin pages the review sheet and a plugin's page (Task 4)
// share, in the desktop's words (badges.dart, review_dialog.dart).
import { GithubCheck, PluginSignature, PluginState, type PluginPermissionGrantRecord, type PluginRecord } from '@opencord/core-native';
import { StyleSheet, View } from 'react-native';

import { Icon, SettingsRow, SettingsSection, space, Text } from '@/ui';

export const UNSIGNED_WARNING = 'Unsigned: anyone could have changed this plugin. Install it only if you trust where it came from.';
export const GITHUB_MISMATCH = 'GitHub publishes a different key';
export const GITHUB_FAILED = "Couldn't check GitHub";
export const NOT_GRANTABLE = "You don't have this permission yourself";

/** The state badge's word (PluginStatusBadge). */
export function stateLabel(state: PluginState): string {
  switch (state) {
    case PluginState.Running:
      return 'Running';
    case PluginState.Stopped:
      return 'Stopped';
    case PluginState.Crashed:
      return 'Crashed';
    case PluginState.Starting:
      return 'Starting';
  }
}

/** The signature badge's word (PluginSignatureBadge). */
export function signatureLabel(plugin: Pick<PluginRecord, 'signature' | 'githubCheck'>): string {
  if (plugin.signature === PluginSignature.Dev) return 'Dev';
  if (plugin.githubCheck === GithubCheck.Verified) return 'Verified';
  if (plugin.signature === PluginSignature.Signed) return 'Signed';
  return 'Unsigned';
}

/** `owner/repository` as the record has it; a leading `github.com/` isn't doubled. */
export function githubPath(github: string): string {
  return github.replace(/^(https?:\/\/)?github\.com\//, '');
}

/**
 * The signature and GitHub lines (review_dialog.dart): verified, a key
 * GitHub doesn't publish, GitHub not checked, and the unsigned warning.
 * The review sheet draws it above the permissions and Install.
 */
export function SignatureNotice({ plugin }: { plugin: Pick<PluginRecord, 'signature' | 'githubCheck' | 'github'> }) {
  const lines: { key: string; icon: 'check' | 'warning'; text: string; muted?: boolean }[] = [];
  if (plugin.githubCheck === GithubCheck.Verified) lines.push({ key: 'verified', icon: 'check', text: `Verified: github.com/${githubPath(plugin.github)}` });
  else if (plugin.githubCheck === GithubCheck.Mismatch) lines.push({ key: 'mismatch', icon: 'warning', text: GITHUB_MISMATCH });
  else if (plugin.githubCheck === GithubCheck.Failed) lines.push({ key: 'failed', icon: 'warning', text: GITHUB_FAILED, muted: true });
  if (plugin.signature === PluginSignature.Unsigned) lines.push({ key: 'unsigned', icon: 'warning', text: UNSIGNED_WARNING });
  if (lines.length === 0) return null;
  return (
    <View style={styles.notice}>
      {lines.map((line) => (
        <View key={line.key} style={styles.line} accessible accessibilityRole={line.icon === 'warning' ? 'alert' : 'text'}>
          <Icon name={line.icon} size={16} color={line.muted ? 'textMuted' : 'text'} />
          <Text variant="footnote" color={line.muted ? 'textMuted' : 'text'} style={styles.lineText}>
            {line.text}
          </Text>
        </View>
      ))}
    </View>
  );
}

/**
 * Each permission's switch to start from: what the record says is granted. One the
 * viewer can't grant but the plugin already holds starts on (its switch is
 * disabled): the server replaces the whole list with what is sent, so leaving
 * it out would revoke it.
 */
export function initialGrants(permissions: readonly PluginPermissionGrantRecord[]): Record<string, boolean> {
  return Object.fromEntries(permissions.map((permission) => [permission.name, permission.granted]));
}

/**
 * The permissions to send: those left on that the viewer can grant, and those
 * the plugin already holds (the viewer can't change them, and must not lose them).
 */
export function grantedToSend(permissions: readonly PluginPermissionGrantRecord[], grants: Readonly<Record<string, boolean>>): string[] {
  return permissions.filter((permission) => grants[permission.name] === true && (permission.grantable || permission.granted)).map((permission) => permission.name);
}

export interface PermissionSwitchesProps {
  permissions: readonly PluginPermissionGrantRecord[];
  grants: Readonly<Record<string, boolean>>;
  onChange: (name: string, on: boolean) => void;
  /** Permissions an update adds: marked `New`. */
  newPermissions?: readonly string[];
  disabled?: boolean;
}

/** The `Permissions` section: a switch per requested permission; one the user lacks can't be turned on. */
export function PermissionSwitches({ permissions, grants, onChange, newPermissions = [], disabled = false }: PermissionSwitchesProps) {
  if (permissions.length === 0) return null;
  return (
    <SettingsSection title="Permissions">
      {permissions.map((permission) => {
        const notes = [...(newPermissions.includes(permission.name) ? ['New'] : []), ...(permission.grantable ? [] : [NOT_GRANTABLE])];
        return (
          <SettingsRow
            key={permission.name}
            kind="switch"
            label={permission.name}
            detail={notes.length > 0 ? notes.join(' · ') : undefined}
            value={grants[permission.name] === true}
            disabled={disabled || !permission.grantable}
            onChange={(on) => onChange(permission.name, on)}
          />
        );
      })}
    </SettingsSection>
  );
}

/** The `Domains` section: the hosts the plugin may reach. */
export function DomainList({ domains }: { domains: readonly string[] }) {
  if (domains.length === 0) return null;
  return (
    <SettingsSection title="Domains">
      {domains.map((domain) => (
        <View key={domain} style={styles.domain}>
          <Text variant="mono">{domain}</Text>
        </View>
      ))}
    </SettingsSection>
  );
}

const styles = StyleSheet.create({
  notice: { paddingHorizontal: space.lg, gap: space.sm },
  line: { flexDirection: 'row', alignItems: 'flex-start', gap: space.sm },
  lineText: { flex: 1 },
  domain: { paddingHorizontal: space.lg, paddingVertical: space.sm },
});
