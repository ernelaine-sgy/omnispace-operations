"use client";

import { createContext, useContext, useEffect, useMemo, useState } from "react";
import { getSupabase } from "./supabase";

const AuthContext = createContext(null);

// Who the signed-in user is, according to the central database (api.whoami(), backed by app.profiles).
// The login token's app_metadata / user_metadata are deliberately NOT used for roles: a user can edit their own
// user_metadata, and the database is the single authority. If the profile cannot be loaded, the app fails closed.
async function loadProfile() {
  const { data, error } = await getSupabase().schema("api").rpc("whoami");
  if (error) {
    const notExposed = error.code === "PGRST106";
    return {
      profile: null,
      profileError: notExposed
        ? "The api schema is not exposed in Supabase yet (decision D18, pending owner approval: Project Settings → Data API → Exposed schemas)."
        : `Could not load your access level (${error.message}).`,
    };
  }
  return { profile: data, profileError: null };
}

export function AuthProvider({ children }) {
  const [session, setSession] = useState(undefined); // undefined = still checking
  const [profileState, setProfileState] = useState({ profile: null, profileError: null, loaded: false });

  useEffect(() => {
    const supabase = getSupabase();
    supabase.auth.getSession().then(({ data }) => setSession(data.session));
    const { data } = supabase.auth.onAuthStateChange((_event, s) => setSession(s));
    return () => data.subscription.unsubscribe();
  }, []);

  // Reload the profile only when the signed-in user changes, not on every hourly token refresh.
  const userId = session?.user?.id;
  const signedOut = session === null;
  useEffect(() => {
    let cancelled = false;
    if (!userId) {
      setProfileState({ profile: null, profileError: null, loaded: signedOut });
      return undefined;
    }
    setProfileState({ profile: null, profileError: null, loaded: false });
    loadProfile().then((r) => {
      if (!cancelled) setProfileState({ ...r, loaded: true });
    });
    return () => {
      cancelled = true;
    };
  }, [userId, signedOut]);

  const value = useMemo(() => {
    const user = session?.user || null;
    const p = profileState.profile;
    const active = Boolean(p?.authenticated && p?.is_active);
    return {
      session: session || null,
      loading: session === undefined || (Boolean(session) && !profileState.loaded),
      user,
      // Only an active profile has a usable role; anything else gets no navigation and no pages.
      role: active ? p.role : null,
      isActive: active,
      profileError: profileState.profileError,
      displayName:
        (typeof user?.user_metadata?.full_name === "string" && user.user_metadata.full_name.trim()) ||
        user?.email ||
        "",
      signOut: () => getSupabase().auth.signOut(),
    };
  }, [session, profileState]);

  return <AuthContext.Provider value={value}>{children}</AuthContext.Provider>;
}

export function useAuth() {
  const ctx = useContext(AuthContext);
  if (!ctx) throw new Error("useAuth must be used inside <AuthProvider>");
  return ctx;
}
