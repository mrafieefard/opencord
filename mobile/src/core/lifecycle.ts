// What runs once the identity is loaded: Voice & audio's events, prefs,
// servers, the event loop,
// the voice service following the store, and coming back to the foreground
// (retrying what isn't connected).
import { AppState, type AppStateStatus } from 'react-native';

import { getCore, report, setErrorShower, startEventLoop, type EventLoop } from '@/core';
import { watchAudioEvents } from '@/state/actions/audio';
import { loadPrefs } from '@/state/actions/prefs';
import { catchUpAvatar, catchUpPresence } from '@/state/actions/presence';
import { catchUpName } from '@/state/actions/profile';
import { loadPrivate } from '@/state/actions/private';
import { offerClosedCall, watchLastCall } from '@/state/actions/rejoin';
import { loadServers, retryDisconnected } from '@/state/actions/servers';
import { setAppActive, toast } from '@/state/actions/ui';
import { watchVoiceService } from '@/state/actions/voice';
import { watchVoiceNoteAudio } from '@/state/actions/voiceMessages';
import { reloadAfterReady } from '@/state/actions/chat';
import { onEvents, setReadyHook, setToaster } from '@/state/store';
import { watchOpenActivity } from '@/features/plugins/activityHolder';
import { watchCallWarmth } from '@/features/plugins/warmUp';

let loop: EventLoop | null = null;
let appStateSubscription: { remove(): void } | null = null;
let unwatchVoice: (() => void) | null = null;
let unwatchVoiceNotes: (() => void) | null = null;
let unwatchLastCall: (() => void) | null = null;
let unwatchCallWarmth: (() => void) | null = null;
let unwatchOpenActivity: (() => void) | null = null;

export function startApp(options: { privateOpened: boolean }): void {
  setToaster((text) => toast(text));
  setErrorShower((text) => toast(text, 'error'));
  setReadyHook((serverKey) => {
    catchUpName(serverKey);
    catchUpPresence(serverKey);
    catchUpAvatar(serverKey);
    report(reloadAfterReady(serverKey), 'reload messages');
  });
  watchAudioEvents();
  loadPrefs();
  loadServers();
  // Leave private.loaded false when the private store didn't open; the user
  // already received one notice and shouldn't see a second NotInitialized error.
  if (options.privateOpened) report(loadPrivate(), 'load private');
  loop?.stop();
  loop = startEventLoop(getCore(), onEvents);
  unwatchVoice?.();
  unwatchVoice = watchVoiceService();
  // The call the app closed in is offered before this start's own calls are remembered.
  offerClosedCall();
  unwatchLastCall?.();
  unwatchLastCall = watchLastCall();
  unwatchCallWarmth?.();
  unwatchCallWarmth = watchCallWarmth();
  unwatchOpenActivity?.();
  unwatchOpenActivity = watchOpenActivity();
  unwatchVoiceNotes?.();
  unwatchVoiceNotes = watchVoiceNoteAudio();
  appStateSubscription?.remove();
  appStateSubscription = AppState.addEventListener('change', (state: AppStateStatus) => {
    setAppActive(state === 'active');
    if (state === 'active') report(retryDisconnected(), 'retrying servers');
  });
}
