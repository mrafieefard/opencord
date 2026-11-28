// User settings → Privacy (spec §3 P3, plan Task 9).
import { useCallback, useEffect, useState } from 'react';
import type { PrivacySettingsRecord } from '@opencord/core-native';

import { getCore, report } from '@/core';
import { setPrivacySettings } from '@/state/actions/private';
import { SettingsList, SettingsRow, SettingsSection } from '@/ui';

const DEFAULTS: PrivacySettingsRecord = {
  allowFriendRequests: true,
  allowMessageRequests: true,
};

export function PrivacyPage() {
  const [settings, setSettings] = useState<PrivacySettingsRecord>(DEFAULTS);

  useEffect(() => {
    let mounted = true;
    report(
      getCore()
        .privacySettings()
        .then((loaded) => {
          if (mounted) setSettings(loaded);
        }),
      'load privacy settings',
    );
    return () => {
      mounted = false;
    };
  }, []);

  const update = useCallback(
    (changes: Partial<PrivacySettingsRecord>) => {
      setSettings((prev) => {
        const next: PrivacySettingsRecord = { ...prev, ...changes };
        report(setPrivacySettings(next), 'save privacy settings');
        return next;
      });
    },
    [],
  );

  return (
    <SettingsList>
      <SettingsSection>
        <SettingsRow
          kind="switch"
          label="Friend requests"
          detail="Let people send you friend requests."
          value={settings.allowFriendRequests}
          onChange={(value) => update({ allowFriendRequests: value })}
        />
        <SettingsRow
          kind="switch"
          label="Message requests"
          detail="Let people who aren't your friends message you."
          value={settings.allowMessageRequests}
          onChange={(value) => update({ allowMessageRequests: value })}
        />
      </SettingsSection>
    </SettingsList>
  );
}
