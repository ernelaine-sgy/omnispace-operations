"use client";

import { createContext, useCallback, useContext, useEffect, useMemo, useState } from "react";
import { getSupabase } from "./supabase";
import { DEMO_ENABLED } from "./config";

const AuthContext = createContext(null);
const DEMO_KEY = "omnispace_demo_role";

function readDemoRole() {
  if (typeof window === "undefined") return null;
  try {
    const val = window.sessionStorage.getItem(DEMO_KEY);
    return val === "super_admin" || val === "executive" ? val : null;
  } catch {
    return null;
  }
}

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
        ? "The api schema is not exposed in Supabase yet (Project Settings → Data API → Exposed schemas)."
        : `Could not load your access level (${error.message}).`,
    };
  }
  return { profile: data, profileError: null };
}

export function AuthProvider({ children }) {
  const [session, setSession] = useState(undefined); // undefined = still checking
  const [demoRole, setDemoRole] = useState(undefined);
  const [profileState, setProfileState] = useState({ profile: null, profileError: null, loaded: false });
  const [profileNonce, setProfileNonce] = useState(0);

  const refreshProfile = useCallback(() => {
    setProfileNonce((n) => n + 1);
  }, []);

  useEffect(() => {
    setDemoRole(readDemoRole());
    let sub;
    try {
      const supabase = getSupabase();
      supabase.auth.getSession().then(({ data }) => setSession(data.session));
      const { data } = supabase.auth.onAuthStateChange((event, s) => {
        setSession(s);
        if (event === "MFA_CHALLENGE_VERIFIED") setProfileNonce((n) => n + 1);
      });
      sub = data.subscription;
    } catch {
      // Allow local Demo preview mode even when NEXT_PUBLIC_SUPABASE_* is not configured yet.
      setSession(null);
    }
    return () => sub?.unsubscribe();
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
  }, [userId, signedOut, profileNonce]);

  const signInDemo = useCallback((role) => {
    if (!DEMO_ENABLED || (role !== "super_admin" && role !== "executive")) return;
    try {
      window.sessionStorage.setItem(DEMO_KEY, role);
    } catch {
      // ignore storage errors
    }
    setDemoRole(role);
  }, []);

  const signOut = useCallback(async () => {
    try {
      window.sessionStorage.removeItem(DEMO_KEY);
    } catch {
      // ignore
    }
    setDemoRole(null);
    try {
      await getSupabase().auth.signOut();
    } catch {
      // ignore if env vars are absent in demo-only mode
    }
  }, []);

  const value = useMemo(() => {
    if (DEMO_ENABLED && !session && (demoRole === "super_admin" || demoRole === "executive")) {
      const isSuper = demoRole === "super_admin";
      return {
        session: { user: { id: `demo-${demoRole}`, email: `${demoRole}@demo.local` } },
        loading: false,
        user: { id: `demo-${demoRole}`, email: `${demoRole}@demo.local` },
        userId: `demo-${demoRole}`,
        role: demoRole,
        orgKey: null,
        orgCode: null,
        isActive: true,
        isDemoAuth: true,
        aal: isSuper ? "aal2" : "aal1",
        preferences: null,
        profileError: null,
        displayName: isSuper ? "Demo Super Admin" : "Demo Executive",
        signInDemo,
        signOut,
      };
    }

    const user = session?.user || null;
    const p = profileState.profile;
    const active = Boolean(p?.authenticated && p?.is_active);
    return {
      session: session || null,
      loading:
        demoRole === undefined ||
        session === undefined ||
        (Boolean(session) && !profileState.loaded),
      user,
      userId: p?.user_id || user?.id || null,
      // Only an active profile has a usable role; anything else gets no navigation and no pages.
      role: active ? p.role : null,
      orgKey: active ? p.org_key || null : null,
      orgCode: active ? p.org_code || null : null,
      isActive: active,
      isDemoAuth: false,
      aal: active ? p.aal || "" : "",
      preferences: p?.preferences || null,
      profileError: profileState.profileError,
      displayName:
        p?.full_name ||
        (typeof user?.user_metadata?.full_name === "string" && user.user_metadata.full_name.trim()) ||
        user?.email ||
        "",
      signInDemo,
      signOut,
      refreshProfile,
    };
  }, [session, demoRole, profileState, signInDemo, signOut, refreshProfile]);

  return <AuthContext.Provider value={value}>{children}</AuthContext.Provider>;
}

export function useAuth() {
  const ctx = useContext(AuthContext);
  if (!ctx) throw new Error("useAuth must be used inside <AuthProvider>");
  return ctx;
}
