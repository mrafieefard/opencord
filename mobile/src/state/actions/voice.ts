// Voice on this device: joining (microphone, audio session, the
// foreground service, then the core), leaving, its toggles, and others'
// volume. The service follows the store: it stops whenever this device's
// voice ends, however it ended, and its notification follows the channel.
import { ScreenShareResolution, VoiceCueKind } from '@opencord/core-native';
import { cancelScreenShare, prepareScreenShare, type ScreenSize } from '@opencord/video-view';
import { VoiceService, type VoiceNotification } from '@opencord/voice-service';
import * as Haptics from 'expo-haptics';

import { getCore, refusalSentence } from '@/core';
import { enterVoiceAudio, leaveVoiceAudio } from '@/features/voice/audioSession';
import { clearLeaveCueHandled, markLeaveCueHandled } from '@/features/voice/voiceCues';
import { ensureCamera, explainCamera } from '@/features/voice/cameraPermission';
import { askForNotifications, ensureMicrophone, explainMicrophone } from '@/features/voice/micPermission';

import { DEFAULT_USER_AUDIO, useAppStore } from '../store';
import { channelKey, type AppState, type MyVoice, type UserAudio } from '../types';
import { stopMicTestForCall } from './audio';
import { toast } from './ui';
import { forgetLastCall } from './lastCall';

/** The notification the service shows, or null while it isn't running. */
let shown: string | null = null;

function showService(notification: VoiceNotification): void {
  if (shown === notification.title) return;
  shown = notification.title;
  VoiceService.start(notification);
}

function stopService(): void {
  if (shown === null) return;
  shown = null;
  VoiceService.stop();
}

/** "In voice: Lounge · Night Owls". */
export function voiceNotification(state: Pick<AppState, 'servers'>, serverKey: string, channelId: string): VoiceNotification {
  const server = state.servers[serverKey];
  const snapshot = server?.snapshot ?? null;
  const channel = snapshot?.channels.find((candidate) => candidate.id === channelId)?.name ?? 'Voice';
  const name = snapshot?.name ?? server?.entry.name ?? 'Opencord';
  return { title: `In voice: ${channel} · ${name}`, text: '' };
}

/** False when the microphone was refused; throws what the core throws. */
export async function joinVoice(serverKey: string, channelId: string): Promise<boolean> {
  if (!(await ensureMicrophone())) {
    explainMicrophone();
    return false;
  }
  await askForNotifications();
  // Before the call's session and engine: the core would carry a running
  // test into the call (Voice & audio, actions/audio.ts).
  await stopMicTestForCall();
  await enterVoiceAudio();
  // Started before the join, while the app is in the foreground, as
  // Android 14 requires for a microphone service.
  showService(voiceNotification(useAppStore.getState(), serverKey, channelId));
  try {
    await getCore().voiceJoin(serverKey, channelId);
  } catch (error: unknown) {
    // Still in voice elsewhere: the service stays, back on that channel.
    const still = useAppStore.getState().myVoice;
    if (still) showService(voiceNotification(useAppStore.getState(), still.serverKey, still.channelId));
    else stopService();
    throw error;
  }
  // Spec §9.3: a medium tap for joining or leaving voice.
  void Haptics.impactAsync(Haptics.ImpactFeedbackStyle.Medium);
  return true;
}

export async function leaveVoice(): Promise<void> {
  void Haptics.impactAsync(Haptics.ImpactFeedbackStyle.Medium);
  const state = useAppStore.getState();
  const hadVoice = state.myVoice !== null;
  const cuesOff = state.prefs.cuesOff;
  if (hadVoice && !cuesOff.includes('joinLeave')) {
    try {
      getCore().cuePlay(VoiceCueKind.Leave, 1);
      markLeaveCueHandled();
    } catch (e) {
      console.warn(`failed to play leave cue: ${e}`);
    }
  }
  // Forgotten now, not when the server says so: an app killed in between must offer nothing.
  forgetLastCall();
  try {
    await getCore().voiceLeave();
  } catch (error) {
    clearLeaveCueHandled();
    throw error;
  } finally {
    stopService();
    await new Promise((resolve) => setTimeout(resolve, 500));
    await leaveVoiceAudio();
  }
}

/** Whether the microphone was muted before deafening, given back after. */
let mutedBeforeDeafen = false;

/** Unmuting while deafened undeafens too, as on the desktop and in Discord. */
export function setMuted(muted: boolean): void {
  const core = getCore();
  if (!muted && useAppStore.getState().myVoice?.deafened) core.voiceSetDeaf(false);
  core.voiceSetMute(muted);
}

/** Deafening mutes too; undeafening gives back the mute from before. */
export function setDeafened(deafened: boolean): void {
  const core = getCore();
  if (deafened) {
    mutedBeforeDeafen = useAppStore.getState().myVoice?.muted ?? false;
    core.voiceSetMute(true);
    core.voiceSetDeaf(true);
  } else {
    core.voiceSetDeaf(false);
    core.voiceSetMute(mutedBeforeDeafen);
  }
}

function setUserAudio(serverKey: string, userId: string, change: Partial<UserAudio>): void {
  const key = channelKey(serverKey, userId);
  useAppStore.setState((state) => ({
    userAudio: { ...state.userAudio, [key]: { ...(state.userAudio[key] ?? DEFAULT_USER_AUDIO), ...change } },
  }));
}

/** 0–2, 1 being as sent. */
export function setUserVolume(serverKey: string, userId: string, volume: number): void {
  setUserAudio(serverKey, userId, { volume });
  getCore().voiceSetUserVolume(serverKey, userId, volume);
}

export function setUserLocalMute(serverKey: string, userId: string, muted: boolean): void {
  setUserAudio(serverKey, userId, { mutedForMe: muted });
  getCore().voiceSetUserLocalMute(serverKey, userId, muted);
}

/**
 * Turns this device's camera on in its call. False when the camera was
 * refused or the server said no (its words are shown as a toast).
 */
export async function startCamera(): Promise<boolean> {
  if (!(await ensureCamera())) {
    explainCamera();
    return false;
  }
  try {
    setCameraOn(true);
    await getCore().cameraStart();
    return true;
  } catch (error: unknown) {
    setCameraOn(false);
    toast(refusalSentence(error), 'error');
    return false;
  }
}

export function stopCamera(): void {
  getCore().cameraStop();
  setCameraOn(false);
}

/**
 * Shares the screen: the system's consent first (Android's dialog; iOS's
 * broadcast picker), then the core goes live at the size the system gave.
 * False when the person said no, or the core refused (a toast says why).
 */
export async function startScreenShare(): Promise<boolean> {
  const size = await prepareScreenShare();
  if (!size) return false;
  return goLive(size);
}

/** A share being started: a second start (or a second listener's answer) waits for it. */
let startingScreen = false;

async function goLive(size: ScreenSize): Promise<boolean> {
  if (startingScreen) {
    cancelScreenShare();
    return false;
  }
  startingScreen = true;
  // On before the core answers: a stop that arrives meanwhile (the system ended it) is then not overwritten.
  setScreenOn(true);
  try {
    const core = getCore();
    await core.screenShareStart(
      { resolution: ScreenShareResolution.P720, fps: 30, hasAudio: core.videoSupport().screenSound },
      size.width,
      size.height,
    );
    return true;
  } catch (error: unknown) {
    setScreenOn(false);
    cancelScreenShare();
    toast(refusalSentence(error), 'error');
    return false;
  } finally {
    startingScreen = false;
  }
}

export async function stopScreenShare(): Promise<void> {
  setScreenOn(false);
  try {
    await getCore().screenShareStop();
  } catch (error: unknown) {
    toast(refusalSentence(error), 'error');
  }
}

/** A broadcast started from Control Center (iOS): joins the call when there is one, else is refused. */
export function adoptBroadcast(size: ScreenSize): void {
  const state = useAppStore.getState();
  if (!state.myVoice || state.myVoice.screenOn) {
    cancelScreenShare();
    return;
  }
  void goLive(size);
}

function setScreenOn(screenOn: boolean): void {
  useAppStore.setState((state) => (state.myVoice ? { myVoice: { ...state.myVoice, screenOn } } : state));
}

function setCameraOn(cameraOn: boolean): void {
  useAppStore.setState((state) => (state.myVoice ? { myVoice: { ...state.myVoice, cameraOn } } : state));
}

/** How loud a screen share's sound is, from 0 to 2, for this device only. */
export function setStreamVolume(serverKey: string, userId: string, volume: number): void {
  getCore().setStreamVolume(serverKey, userId, volume);
}

export function setStreamMute(serverKey: string, userId: string, muted: boolean): void {
  getCore().setStreamMute(serverKey, userId, muted);
}

/** Keeps the service in step with this device's voice; returns the unsubscribe. */
export function watchVoiceService(): () => void {
  shown = null;
  return useAppStore.subscribe((state, previous) => {
    const now: MyVoice | null = state.myVoice;
    const before: MyVoice | null = previous.myVoice;
    if (before && !now) stopService();
    else if (now) showService(voiceNotification(state, now.serverKey, now.channelId));
  });
}
