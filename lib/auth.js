"use client";

import { createContext, useContext, useEffect, useMemo, useState } from "react";
import { getSupabase } from "./supabase";
import { ORG_CODES } from "./config";

const AuthContext = createContext(null);

// Wrap the app once. Exposes the session, the user's organization and sign-out.
export function AuthProvider({ children }) {
  const [session, setSession] = useState(undefined); // undefined = still checking

  useEffect(() => {
    const supabase = getSupabase();
    supabase.auth.getSession().then(({ data }) => setSession(data.session));
    const { data } = supabase.auth.onAuthStateChange((_event, s) => setSession(s));
    return () => data.subscription.unsubscribe();
  }, []);

  const value = useMemo(() => {
    const org = session?.user?.app_metadata?.org;
    return {
      session: session || null,
      loading: session === undefined,
      user: session?.user || null,
      org: ORG_CODES.includes(org) ? org : null,
      role: session?.user?.app_metadata?.role || null,
      signOut: () => getSupabase().auth.signOut(),
    };
  }, [session]);

  return <AuthContext.Provider value={value}>{children}</AuthContext.Provider>;
}

export function useAuth() {
  const ctx = useContext(AuthContext);
  if (!ctx) throw new Error("useAuth must be used inside <AuthProvider>");
  return ctx;
}
