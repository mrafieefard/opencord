// One after another: touches on one thing (a channel's overwrites, a role)
// go to the server in the order they were made, each starting only once
// every earlier one has settled. So each is worked out from the store as
// the one before it left it, never from what the page showed when it was
// pressed.

/** The last touch on each key, settled or not; an entry leaves once its touch settles. */
const queues = new Map<string, Promise<unknown>>();

/** Runs `work` after every earlier touch on `key` has settled; its result is `work`'s. */
export function inTurn(key: string, work: () => Promise<void>): Promise<void> {
  const earlier = queues.get(key) ?? Promise.resolve();
  // An earlier touch's failure is its own caller's to show; this one runs either way.
  const mine = earlier.then(work, work);
  // Never rejects: `mine` carries the failure to the caller.
  const settled: Promise<unknown> = Promise.allSettled([mine]).then(() => {
    if (queues.get(key) === settled) queues.delete(key);
  });
  queues.set(key, settled);
  return mine;
}
