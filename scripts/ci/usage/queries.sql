-- name: ghl_result
select ghl_pull_status, ghl_pull_last_at, left(ghl_pull_counts::text, 600) as counts, left(ghl_reconcile_counts::text, 600) as rec, ghl_reconcile_at from (select o.*, to_jsonb(o) ->> 'ghl_pull_last_status' as ghl_pull_status, to_jsonb(o) ->> 'ghl_pull_last_at' as ghl_pull_last_at, to_jsonb(o) -> 'ghl_pull_last_counts' as ghl_pull_counts, to_jsonb(o) -> 'ghl_reconcile_last_counts' as ghl_reconcile_counts, to_jsonb(o) ->> 'ghl_reconcile_last_at' as ghl_reconcile_at from public.org_integrations o where provider = 'ghl') x;
-- name: ghl_cols
select string_agg(column_name, ',') as cols from information_schema.columns where table_schema = 'public' and table_name = 'org_integrations';
