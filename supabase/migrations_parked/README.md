# Parked migrations

Files here are NOT applied by `supabase db push` (the CLI only reads `supabase/migrations/`).

- `20261102190100_h21_view_as_pre_request_config.sql` (TASK-H21): switches on `pgrst.db_pre_request`.
  Hosted Supabase refuses `alter role authenticator` (42501), so it was never applied
  (see `.brain/memory/decisions.md`, 2026-11-02). Parked so automatic deploys do not try it.
  When Supabase allows it, move it back into `supabase/migrations/` (keeping the name) and
  apply it; its rollback is in the file header.
