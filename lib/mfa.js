// MFA step-up for Super Admin actions. The database requires an aal2 session for every admin RPC
// (app.admin_gate, setting require_admin_mfa); this only gets the user there with Supabase Auth's TOTP API.
import { getSupabase } from "./supabase";

export async function mfaState() {
  const auth = getSupabase().auth;
  const [{ data: aal }, { data: factors }] = await Promise.all([auth.mfa.getAuthenticatorAssuranceLevel(), auth.mfa.listFactors()]);
  const verified = (factors?.totp || []).filter((f) => f.status === "verified");
  return { level: aal?.currentLevel || null, factor: verified[0] || null };
}

/** Start enrolling a new TOTP factor: returns { factorId, qrCode, secret }. */
export async function enrollTotp() {
  const auth = getSupabase().auth;
  // drop half-finished enrollments so a new QR code can be issued
  const { data: list } = await auth.mfa.listFactors();
  for (const f of list?.all || []) if (f.factor_type === "totp" && f.status !== "verified") await auth.mfa.unenroll({ factorId: f.id });
  const { data, error } = await auth.mfa.enroll({ factorType: "totp", friendlyName: "OmniSpace authenticator" });
  if (error) throw error;
  return { factorId: data.id, qrCode: safeSvgDataUrl(data.totp.qr_code), secret: data.totp.secret };
}

// supabase-js turns the SVG into "data:image/svg+xml;utf-8,<svg …>" without encoding it, so a "#" (colour) in the SVG
// ends the URL early and the image breaks. Re-encode it.
export function safeSvgDataUrl(qr) {
  const m = /^data:image\/svg\+xml;utf-8,(<svg[\s\S]*)$/.exec(qr || "");
  return m ? `data:image/svg+xml;charset=utf-8,${encodeURIComponent(m[1])}` : qr;
}

/** Verify a 6-digit code: the session becomes aal2. */
export async function verifyTotp(factorId, code) {
  const { error } = await getSupabase().auth.mfa.challengeAndVerify({ factorId, code: code.trim() });
  if (error) throw error;
}
