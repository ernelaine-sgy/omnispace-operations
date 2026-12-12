# ADR 0001 — Milestone 1 implementation choices
1. **ENABLE (not FORCE) row level security.** The plan said FORCE. FORCE also binds the table owner, which breaks the SECURITY DEFINER write path (`audit.write_event`) unless an owner policy is added. Instead every function pins `search_path` and has EXECUTE revoked from public/anon/authenticated. Revisit in M2 when policies exist.
2. **Extensions deferred.** The plan listed pgcrypto/pg_cron/vault in migration 1. None is needed until M3, so none is created now.
3. **Seeds limited to documented values.** Only PSG, KPOP, and four settings stated in the system documentation. No ZPU, no reconciliation tolerance, no thresholds (D12).
4. **Audit log is append-only twice over:** revoked privileges and statement-level triggers (which fire even when no row matches).
5. **A connection cannot be enabled until configured** (endpoint, Vault secret id, transport decided).
6. **Timestamp-named, forward-only migrations.** Corrections are new migrations.
