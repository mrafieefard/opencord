// User settings → Privacy (spec §3 P3, plan Task 9).
import { useCallback, useEffect, useRef, useState } from 'react';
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
  const [disabled, setDisabled] = useState(false);
  const editedRef = useRef(false);

  useEffect(() => {
    let mounted = true;
    getCore()
      .privacySettings()
      .then((loaded) => {
        if (mounted && !editedRef.current) {
          setSettings(loaded);
        }
      })
      .catch(() => {
        if (mounted) {
          setDisabled(true);
        }
      });
    return () => {
      mounted = false;
    };
  }, []);

  const update = useCallback(
    async (changes: Partial<PrivacySettingsRecord>) => {
      editedRef.current = true;
      const prev = settings;
      const next: PrivacySettingsRecord = { ...prev, ...changes };
      setSettings(next);
      try {
        await setPrivacySettings(next);
      } catch (error: unknown) {
        setSettings(prev);
        report(Promise.reject(error), 'save privacy settings');
      }
    },
    [settings],
  );

  return (
    <SettingsList>
      <SettingsSection>
        <SettingsRow
          kind="switch"
          label="Friend requests"
          detail="Let people send you friend requests."
          value={settings.allowFriendRequests}
          disabled={disabled}
          onChange={(value) => {
            void update({ allowFriendRequests: value });
          }}
        />
        <SettingsRow
          kind="switch"
          label="Message requests"
          detail="Let people who aren't your friends message you."
          value={settings.allowMessageRequests}
          disabled={disabled}
          onChange={(value) => {
            void update({ allowMessageRequests: value });
          }}
        />
      </SettingsSection>
    </SettingsList>
  );
}
