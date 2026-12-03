// A broadcast started from Control Center (iOS) joins the call (phone P7,
// Task 14). Mounted once, at the root: the call sheet and the channel page
// can both show the call, and one broadcast must be answered once.
import { useEffect } from 'react';
import { addScreenBroadcastListener } from '@opencord/video-view';

import { adoptBroadcast } from '@/state/actions/voice';

export function useScreenBroadcast(): void {
  useEffect(() => {
    const subscription = addScreenBroadcastListener(adoptBroadcast);
    return () => subscription.remove();
  }, []);
}
