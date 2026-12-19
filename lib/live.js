"use client";
// useLiveTick(): a number that goes up whenever a store's pushed change reaches the central warehouse. Add it to a
// screen's data-loading effect so an open page re-reads on its own. See lib/liveCore.js.
import { useEffect, useState } from "react";
import { createLiveRefresher, LIVE_EVENT, LIVE_TOPIC } from "./liveCore";
import { getSupabase } from "./supabase";

function subscribeToChanges(onMessage, onStatus) {
  let channel = null;
  let closed = false;
  (async () => {
    try {
      const sb = getSupabase();
      // Private channel: Realtime checks the signed-in user's token against the policy on realtime.messages.
      const { data } = await sb.auth.getSession();
      if (closed) return;
      if (!data?.session?.access_token) return onStatus("CHANNEL_ERROR");
      sb.realtime.setAuth(data.session.access_token);
      channel = sb
        .channel(LIVE_TOPIC, { config: { private: true } })
        .on("broadcast", { event: LIVE_EVENT }, (msg) => onMessage(msg?.payload || {}))
        .subscribe((status) => onStatus(status));
    } catch {
      onStatus("CHANNEL_ERROR");
    }
  })();
  return () => {
    closed = true;
    if (channel) getSupabase().removeChannel(channel);
  };
}

export function useLiveTick({ enabled = true } = {}) {
  const [tick, setTick] = useState(0);
  useEffect(() => {
    if (!enabled || typeof window === "undefined") return undefined;
    const refresher = createLiveRefresher({
      subscribe: subscribeToChanges,
      onTick: () => setTick((t) => t + 1),
      isVisible: () => document.visibilityState !== "hidden",
    });
    const onVisible = () => {
      if (document.visibilityState !== "hidden") refresher.visible();
    };
    document.addEventListener("visibilitychange", onVisible);
    return () => {
      document.removeEventListener("visibilitychange", onVisible);
      refresher.stop();
    };
  }, [enabled]);
  return tick;
}
