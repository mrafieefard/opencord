// `Move to`: the voice channels the user may move this member into, one
// row each (mayActInVoice has already left out the member's own channel,
// text channels and any channel the user may not move people into).
import { SettingsRow, SettingsSection } from '@/ui';

export interface MoveToSheetProps {
  channels: { id: string; name: string }[];
  onPick: (channelId: string) => void;
}

export function MoveToSheet({ channels, onPick }: MoveToSheetProps) {
  return (
    <SettingsSection>
      {channels.map((channel) => (
        <SettingsRow key={channel.id} kind="link" label={channel.name} icon="voiceChannel" onPress={() => onPick(channel.id)} />
      ))}
    </SettingsSection>
  );
}
