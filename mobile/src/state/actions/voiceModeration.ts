// Moderating people in a call (phone P5, Task 4).
//
// Each action is sent for the channel the screen showed the member in, and
// only if the store still has them there: a member who left or was moved
// while the menu was open is not sent a stale action on the wrong channel.
// The server decides who may; its refusal is the returned promise's error,
// and the change itself arrives as a VoiceStateChanged.
import { getCore } from '@/core';
import { useAppStore } from '@/state/store';

function stillIn(serverKey: string, userId: string, channelId: string): boolean {
  return useAppStore.getState().servers[serverKey]?.voice[userId]?.channelId === channelId;
}

/** Whether anything was sent. */
export async function setServerMute(serverKey: string, userId: string, channelId: string, value: boolean): Promise<boolean> {
  if (!stillIn(serverKey, userId, channelId)) return false;
  await getCore().serverMute(serverKey, userId, value);
  return true;
}

export async function setServerDeafen(serverKey: string, userId: string, channelId: string, value: boolean): Promise<boolean> {
  if (!stillIn(serverKey, userId, channelId)) return false;
  await getCore().serverDeafen(serverKey, userId, value);
  return true;
}

export async function moveMemberTo(serverKey: string, userId: string, fromChannelId: string, toChannelId: string): Promise<boolean> {
  if (!stillIn(serverKey, userId, fromChannelId)) return false;
  await getCore().moveMember(serverKey, userId, toChannelId);
  return true;
}

export async function disconnectFromCall(serverKey: string, userId: string, channelId: string): Promise<boolean> {
  if (!stillIn(serverKey, userId, channelId)) return false;
  await getCore().disconnectMember(serverKey, userId);
  return true;
}
