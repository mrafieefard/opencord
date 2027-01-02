import { readFileSync } from 'node:fs';
import { join } from 'node:path';

import config from '../../app.config';

function pluginOptions(name: string): unknown {
  const entry = (config.plugins ?? []).find((candidate) => (Array.isArray(candidate) ? candidate[0] : candidate) === name);
  return Array.isArray(entry) && entry.length === 2 ? entry[1] : undefined;
}

describe('the app config', () => {
  it('no plugin blocks the microphone voice needs', () => {
    // expo-image-picker's `microphonePermission: false` removes RECORD_AUDIO
    // from the manifest and NSMicrophoneUsageDescription from Info.plist.
    const picker = pluginOptions('expo-image-picker');
    expect(picker).toBeDefined();
    expect(picker).not.toMatchObject({ microphonePermission: false });
    expect(config.android?.permissions).toContain('android.permission.RECORD_AUDIO');
    expect(config.ios?.infoPlist?.NSMicrophoneUsageDescription).toBe('Opencord uses the microphone in voice channels.');
  });

  it('needs iOS 18, as the core built for it does', () => {
    const core = readFileSync(join(__dirname, '../../scripts/build-core.sh'), 'utf8');
    expect(pluginOptions('expo-build-properties')).toMatchObject({ ios: { deploymentTarget: '18.0' } });
    expect(core).toContain('${IPHONEOS_DEPLOYMENT_TARGET:-18.0}');
  });
});
