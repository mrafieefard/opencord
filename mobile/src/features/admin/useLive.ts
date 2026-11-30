// Whether the screen is still there. A call that answers after the user left
// (Cancel, back, access lost) must not go on to navigate: `router.back()` then
// pops the screen the user went back to.
import { useEffect, useRef, type RefObject } from 'react';

export function useLive(): RefObject<boolean> {
  const live = useRef(true);
  useEffect(() => {
    live.current = true;
    return () => {
      live.current = false;
    };
  }, []);
  return live;
}
