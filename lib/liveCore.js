// Live refresh, without React or Supabase, so it can be tested in Node.
//
// A store's push ends with a broadcast on the private Realtime channel "omnispace:data" naming the store and the
// entities that changed (never the records). Screens re-read their data when that happens. Several broadcasts
// within `debounceMs` (half a second) lead to one re-read. If the channel cannot be joined (Realtime switched off, no network), the
// screens fall back to re-reading every `pollMs` while the tab is visible, so an open page still catches up.

export const LIVE_TOPIC = "omnispace:data";
export const LIVE_EVENT = "data_changed";

export function createLiveRefresher({
  subscribe,             // (onMessage, onStatus) => unsubscribe; onStatus gets "SUBSCRIBED" | "CHANNEL_ERROR" | "TIMED_OUT" | "CLOSED"
  onTick,                // called once per re-read
  isVisible = () => true,
  setTimer = setTimeout,
  clearTimer = clearTimeout,
  debounceMs = 500,
  pollMs = 60000,
  connectGraceMs = 10000,
}) {
  let debounce = null;
  let poll = null;
  let grace = null;
  let subscribed = false;
  let stopped = false;
  let pending = false;

  const fire = () => {
    debounce = null;
    if (stopped) return;
    if (!isVisible()) {
      pending = true; // re-read when the tab is shown again
      return;
    }
    onTick();
  };
  const schedule = () => {
    if (stopped || debounce) return;
    debounce = setTimer(fire, debounceMs);
  };
  const startPolling = () => {
    if (stopped || poll) return;
    const loop = () => {
      poll = setTimer(loop, pollMs);
      if (isVisible()) onTick();
    };
    poll = setTimer(loop, pollMs);
  };
  const stopPolling = () => {
    if (poll) clearTimer(poll);
    poll = null;
  };

  const unsubscribe = subscribe(
    () => schedule(),
    (status) => {
      if (stopped) return;
      if (status === "SUBSCRIBED") {
        subscribed = true;
        if (grace) clearTimer(grace);
        grace = null;
        stopPolling();
      } else if (status === "CHANNEL_ERROR" || status === "TIMED_OUT" || status === "CLOSED") {
        subscribed = false;
        startPolling();
      }
    }
  );
  grace = setTimer(() => {
    grace = null;
    if (!subscribed) startPolling();
  }, connectGraceMs);

  return {
    // The tab became visible again: catch up on a broadcast that arrived while it was hidden.
    visible() {
      if (pending && !stopped) {
        pending = false;
        onTick();
      }
    },
    get mode() {
      return subscribed ? "live" : poll ? "polling" : "connecting";
    },
    stop() {
      stopped = true;
      if (debounce) clearTimer(debounce);
      if (grace) clearTimer(grace);
      stopPolling();
      if (typeof unsubscribe === "function") unsubscribe();
    },
  };
}
