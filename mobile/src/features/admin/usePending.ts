// What a settings page shows while a touch is on its way to the server: the
// value touched, until the call settles. A later touch on the same control
// keeps its own value shown; a refusal drops it, so the control shows the
// server's value again (and the page's `report` has said why).
import { useRef, useState } from 'react';

import { refusalSentence, report } from '@/core';

type Value = boolean | number | string;

interface Pending {
  value: Value;
  touch: number;
}

export function usePending() {
  const [pending, setPending] = useState<ReadonlyMap<string, Pending>>(new Map());
  const touches = useRef(0);

  /** The value to show for `key`: the touched one while its call is on its way. */
  const shown = <T extends Value>(key: string, value: T): T => {
    const touched = pending.get(key)?.value;
    return touched !== undefined && typeof touched === typeof value ? (touched as T) : value;
  };

  /** Shows `value` for `key` at once, with no call: a slider's finger. */
  const preview = (key: string, value: Value) => {
    touches.current += 1;
    const mine = touches.current;
    setPending((current) => new Map(current).set(key, { value, touch: mine }));
  };

  /** Shows `value` and runs `save`; a failure is a toast with the server's words. */
  const touch = (key: string, value: Value, save: () => Promise<void>, what: string) => {
    touches.current += 1;
    const mine = touches.current;
    setPending((current) => new Map(current).set(key, { value, touch: mine }));
    report(
      save().finally(() => {
        setPending((current) => {
          if (current.get(key)?.touch !== mine) return current;
          const next = new Map(current);
          next.delete(key);
          return next;
        });
      }),
      what,
      refusalSentence,
    );
  };

  return { shown, preview, touch };
}
