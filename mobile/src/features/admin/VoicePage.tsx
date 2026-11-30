// Server settings → Voice & video (desktop: voice_page.dart): the screen
// share cap, cameras, the voice bitrate cap and the AFK channel. Every
// setting saves when touched (design §6.2); a slider saves when the finger
// lifts. The soundboard's settings are on the Soundboard page.
import { ChannelKind, ScreenShareResolution } from '@opencord/core-native';
import { StyleSheet, View } from 'react-native';

import { updateVoiceFields } from '@/state/actions/serverSettings';
import { useAppStore } from '@/state/store';
import { EmptyState, SettingsList, SettingsRow, SettingsSection, Text, space } from '@/ui';

import { GONE } from './RolePage';
import { usePending } from './usePending';

export const RESOLUTIONS: { key: ScreenShareResolution; label: string }[] = [
  { key: ScreenShareResolution.P480, label: '480p' },
  { key: ScreenShareResolution.P720, label: '720p' },
  { key: ScreenShareResolution.P1080, label: '1080p' },
  { key: ScreenShareResolution.P1440, label: '1440p' },
  { key: ScreenShareResolution.Source, label: 'Source' },
];
export const FPS_CHOICES = [15, 30, 60];
export const AFK_MINUTES = [1, 5, 15, 30, 60];
export const MAX_STREAM_VIEWERS = 200;
export const MAX_CAMERAS = 50;
export const MIN_KBPS = 32;
export const MAX_KBPS = 256;
export const LATER_NOTE = 'Screen share, cameras and idle moves arrive with later versions of voice; these settings are kept for them.';

export function VoicePage({ serverKey }: { serverKey: string }) {
  const snapshot = useAppStore((state) => state.servers[serverKey]?.snapshot);
  const { shown, preview, touch } = usePending();
  if (!snapshot) return <EmptyState title={GONE} />;
  const voice = snapshot.voiceSettings;
  const channels = snapshot.channels.filter((channel) => channel.kind === ChannelKind.Voice).sort((a, b) => a.position - b.position);
  const afk = voice.afkChannelId !== undefined && channels.some((channel) => channel.id === voice.afkChannelId) ? voice.afkChannelId : '0';
  const kbps = Math.round(voice.maxVoiceBitrate / 1000);
  const save = (key: string, value: boolean | number | string, changes: Parameters<typeof updateVoiceFields>[1]) =>
    touch(key, value, () => updateVoiceFields(serverKey, changes), 'save voice settings');

  return (
    <SettingsList>
      <SettingsSection title="Screen share" footer="People sharing their screen pick up to these. Higher settings use more of the server's upload.">
        <SettingsRow
          kind="choice"
          label="Highest resolution"
          value={shown('resolution', String(voice.screenShareMaxResolution))}
          options={RESOLUTIONS.map((entry) => ({ key: String(entry.key), label: entry.label }))}
          onChange={(key) => {
            const chosen = RESOLUTIONS.find((entry) => String(entry.key) === key);
            if (chosen) save('resolution', String(chosen.key), { screenShareMaxResolution: chosen.key });
          }}
        />
        <SettingsRow
          kind="choice"
          label="Highest frame rate"
          value={String(shown('fps', voice.screenShareMaxFps))}
          options={FPS_CHOICES.map((fps) => ({ key: String(fps), label: `${fps} fps` }))}
          onChange={(key) => save('fps', Number(key), { screenShareMaxFps: Number(key) })}
        />
        <SettingsRow
          kind="slider"
          label="Viewers per stream"
          value={shown('viewers', voice.maxStreamViewers)}
          min={1}
          max={MAX_STREAM_VIEWERS}
          step={1}
          format={(value) => `${value}`}
          onChange={(value) => preview('viewers', value)}
          onDone={(value) => save('viewers', value, { maxStreamViewers: value })}
        />
      </SettingsSection>

      <SettingsSection title="Camera">
        <SettingsRow kind="switch" label="Allow cameras" value={shown('cameras', voice.cameraAllowed)} onChange={(value) => save('cameras', value, { cameraAllowed: value })} />
        <SettingsRow
          kind="slider"
          label="Cameras on at once, per channel"
          value={shown('cameraCount', voice.maxCameraParticipants)}
          min={1}
          max={MAX_CAMERAS}
          step={1}
          format={(value) => `${value}`}
          onChange={(value) => preview('cameraCount', value)}
          onDone={(value) => save('cameraCount', value, { maxCameraParticipants: value })}
        />
      </SettingsSection>

      <SettingsSection title="Voice" footer="Caps every voice channel's bitrate. Higher sounds clearer and uses more bandwidth.">
        <SettingsRow
          kind="slider"
          label="Highest voice bitrate"
          value={shown('bitrate', kbps)}
          min={MIN_KBPS}
          max={MAX_KBPS}
          step={8}
          format={(value) => `${value} kbps`}
          onChange={(value) => preview('bitrate', value)}
          onDone={(value) => save('bitrate', value, { maxVoiceBitrate: value * 1000 })}
        />
      </SettingsSection>

      <SettingsSection title="Idle" footer="People who stay idle this long are moved to the AFK channel, where they can't speak.">
        <SettingsRow
          kind="choice"
          label="AFK channel"
          value={shown('afk', afk)}
          options={[{ key: '0', label: 'None' }, ...channels.map((channel) => ({ key: channel.id, label: channel.name }))]}
          onChange={(key) => save('afk', key, { afkChannelId: key })}
        />
        <SettingsRow
          kind="choice"
          label="Move idle people after"
          value={String(shown('afkTimeout', Math.round(voice.afkTimeoutS / 60)))}
          options={AFK_MINUTES.map((minutes) => ({ key: String(minutes), label: `${minutes} min` }))}
          onChange={(key) => save('afkTimeout', Number(key), { afkTimeoutS: Number(key) * 60 })}
        />
      </SettingsSection>

      <View style={styles.note}>
        <Text variant="footnote" color="textMuted">
          {LATER_NOTE}
        </Text>
      </View>
    </SettingsList>
  );
}

const styles = StyleSheet.create({ note: { paddingHorizontal: space.lg, paddingVertical: space.md } });
