"use client";

import { useEffect, useState } from "react";
import { getSupabase } from "../lib/supabase";
import LoginForm from "./LoginForm";
import OrgDashboard from "./OrgDashboard";

export default function App() {
  const [session, setSession] = useState(undefined); // undefined = still checking

  useEffect(() => {
    const supabase = getSupabase();
    supabase.auth.getSession().then(({ data }) => setSession(data.session));
    const { data } = supabase.auth.onAuthStateChange((_event, s) => setSession(s));
    return () => data.subscription.unsubscribe();
  }, []);

  if (session === undefined) return <p className="muted center">Loading…</p>;
  if (!session) return <LoginForm />;
  return <OrgDashboard session={session} />;
}
