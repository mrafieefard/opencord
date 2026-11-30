// Server settings → Private messages (desktop: private_messages_page.dart):
// whether members can message each other privately through this server, and
// whether only friends can. Both save when touched (design §6.2).
import { updatePrivateFields } from '@/state/actions/serverSettings';
import { useAppStore } from '@/state/store';
import { EmptyState, SettingsList, SettingsRow, SettingsSection } from '@/ui';

import { FieldError, GONE } from './RolePage';
import { usePending } from './usePending';

export const CONFIG_OFF = "Private messages are turned off in this server's config file ([private_messages] enabled = false).";
export const ENABLED_DETAIL = "Members can message each other privately through this server. Messages are end-to-end encrypted: the server can't read them.";
export const FRIENDS_DETAIL = "Messages go only between two members who are each other's friends; friend requests still go through. Their apps tell this server who their friends are.";

export function PrivateMessagesPage({ serverKey }: { serverKey: string }) {
  const snapshot = useAppStore((state) => state.servers[serverKey]?.snapshot);
  const { shown, touch } = usePending();
  if (!snapshot) return <EmptyState title={GONE} />;
  const settings = snapshot.privateSettings;
  const allowed = settings.allowedByConfig;
  const enabled = shown('enabled', allowed && settings.enabled);
  const friendsOnly = shown('friendsOnly', settings.friendsOnly);

  return (
    <SettingsList>
      {!allowed && <FieldError text={CONFIG_OFF} />}
      <SettingsSection>
        <SettingsRow
          kind="switch"
          label="Private messages"
          detail={ENABLED_DETAIL}
          value={enabled}
          disabled={!allowed}
          onChange={(value) => touch('enabled', value, () => updatePrivateFields(serverKey, { enabled: value }), 'save private message settings')}
        />
        <SettingsRow
          kind="switch"
          label="Only between friends"
          detail={FRIENDS_DETAIL}
          value={friendsOnly}
          disabled={!allowed || !enabled}
          onChange={(value) => touch('friendsOnly', value, () => updatePrivateFields(serverKey, { friendsOnly: value }), 'save private message settings')}
        />
      </SettingsSection>
    </SettingsList>
  );
}
