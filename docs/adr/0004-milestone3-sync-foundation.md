# ADR 0004: Milestone 3 synchronization foundation (D3-independent part)
Status: applied to the central project 2026-12-13; evidence in docs/evidence/m3_live_supabase.md.

1. **Schemas stay as built** (`app`, `org`, `integration`, `core`, `reporting`, `audit`, `api`; `public` empty), approved by the owner. See docs/architecture.md.
2. **ZPU is a pending registry row** with placeholder code `ZPU_PENDING`, inactive, no industry/city, no connection, capabilities or source system. A trigger refuses those while it is pending. Registry approval state now recorded for every org (KPOP approved, PSG provisional, from REVIEWED_FILE_STATUS.md).
3. **Source systems** are a registry in `org` pointing at the approved baseline adapters; seeded inactive. Transport stays on `org_connection` (D3).
4. **Batches use the contract v1.3 request shape** and entity list verbatim, a fixed `updated_until`, an idempotency key, a strict lifecycle enforced by trigger for every caller, and one active batch per source+entity (prevents checkpoint races).
5. **Checkpoints (D5 implemented)**: table named `integration.sync_checkpoint` (proposed as `entity_cursor`). Only `advance_checkpoint` writes it; never backwards; byte-wise key comparison to match the adapters' `collate "C"` ordering. Checked live under the project's `en_US.UTF-8` collation, where the default order differs.
6. **Partial batches advance the checkpoint**, because every rejected record is already in quarantine; nothing is lost.
7. **Quarantine is generic** (payload + reasons) so it does not depend on staging grain. Evidence is immutable and undeletable; closing requires a reviewer and a note.
8. **Visibility**: batch status and checkpoint freshness for all active users (batches carry only a short `failure_code`); sync log and quarantine for Super Admins only.
9. **Worker RLS policies.** The worker is subject to RLS. Without its own policies it saw zero rows, a latent bug from Milestone 1 grants. Fixed with `TO omnispace_worker` policies that are still limited by grants. Integrity triggers are `SECURITY DEFINER` so they see every row whatever the caller.
10. **Deferred** (depend on D3/D4): triggering syncs, retry/replay/backfill execution, connection management RPCs, checkpoint reset.
