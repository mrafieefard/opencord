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
  const [loaded, setLoaded] = useState(false);
  const [failed, setFailed] = useState(false);
  const settingsRef = useRef(settings);

  useEffect(() => {
    let mounted = true;
    report(
      getCore()
        .privacySettings()
        .then((loadedSettings) => {
          if (mounted) {
            settingsRef.current = loadedSettings;
            setSettings(loadedSettings);
            setLoaded(true);
          }
        })
        .catch((error: unknown) => {
          if (mounted) {
            setFailed(true);
          }
          throw error;
        }),
      'load privacy settings',
    );
    return () => {
      mounted = false;
    };
  }, []);

  const toggle = useCallback(
    (field: keyof PrivacySettingsRecord, value: boolean) => {
      const next: PrivacySettingsRecord = { ...settingsRef.current, [field]: value };
      settingsRef.current = next;
      setSettings(next);
      report(
        setPrivacySettings(next).catch((error: unknown) => {
          settingsRef.current = { ...settingsRef.current, [field]: !value };
          setSettings((curr) => ({ ...curr, [field]: !value }));
          throw error;
        }),
        'save privacy settings',
      );
    },
    [],
  );

  const disabled = !loaded || failed;

  return (
    <SettingsList>
      <SettingsSection>
        <SettingsRow
          kind="switch"
          label="Friend requests"
          detail="Let people send you friend requests."
          value={settings.allowFriendRequests}
          disabled={disabled}
          onChange={(value) => toggle('allowFriendRequests', value)}
        />
        <SettingsRow
          kind="switch"
          label="Message requests"
          detail="Let people who aren't your friends message you."
          value={settings.allowMessageRequests}
          disabled={disabled}
          onChange={(value) => toggle('allowMessageRequests', value)}
        />
      </SettingsSection>
    </SettingsList>
  );
}
