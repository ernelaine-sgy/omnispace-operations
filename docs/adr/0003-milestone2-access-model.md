# ADR 0003 — Milestone 2 access model
Status: applied to the central project; test evidence in docs/evidence/.

1. **Role authority is `app.profiles`**, never JWT claims or user_metadata (a user can edit their own user_metadata). Resolves D7.
2. **New accounts are inactive Executives.** Only a Super Admin can activate or promote them (RPCs that audit every change).
3. **Read-only for API roles.** `authenticated` has SELECT only; all writes go through SECURITY DEFINER RPCs with a pinned empty search_path. Direct INSERT/UPDATE/DELETE are denied by privileges, not just by RLS.
4. **Super Admin writes require MFA** (JWT `aal2`), controlled by `require_admin_mfa` (default true). Consequence: a Super Admin must enrol TOTP before using admin RPCs. Switching the setting off needs direct DB access, so there is no API path to weaken it.
5. **A Super Admin cannot change their own role or active flag** (CANNOT_MODIFY_SELF), so an active Super Admin always remains. Deactivation and archival take effect on the next request, even with a still-valid token.
6. **First Super Admin** is created by `app.bootstrap_super_admin(email)`, executable only by the DB owner, refusing to run when an active Super Admin exists.
7. **Executives cannot see** connection endpoints, Vault secret references or overlap settings (column-level grant) or system settings.
8. **Deferred to Milestone 3:** RPCs to manage org_connection (enable/disable, configure), because they depend on decision D3 (adapter transport).
9. Customer data never appears in this layer; profiles hold only the account's own e-mail via auth.users.

10. **Amended 2026-12-13 (migration 20):** the audit log is readable by Super Admins only (it was any active user), matching master prompt section 4 and the frontend navigation.
