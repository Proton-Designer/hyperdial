-- name: ext
select extname, extversion, extowner::regrole::text as owner from pg_extension where extname in ('pg_net','pg_cron','pgstattuple');
-- name: privs
select t, (select relowner::regrole::text from pg_class where oid = t::regclass) as owner, (select relpersistence from pg_class where oid = t::regclass) as persistence, (select reloptions::text from pg_class where oid = t::regclass) as opts, has_table_privilege('postgres', t, 'TRUNCATE') as trunc, has_table_privilege('postgres', t, 'MAINTAIN') as maintain, has_table_privilege('postgres', t, 'DELETE') as del, pg_has_role('postgres', (select relowner from pg_class where oid = t::regclass), 'MEMBER') as owner_member from unnest(array['net._http_response','cron.job_run_details','net.http_request_queue']) t;
-- name: net_settings
select name, setting from pg_settings where name like 'pg_net%' or name in ('autovacuum','track_counts');
-- name: response_sizes
select count(*) as n, sum(pg_column_size(r.*))::bigint as live_bytes, avg(length(content))::int as avg_content, count(*) filter (where status_code >= 400 or error_msg is not null) as bad from net._http_response r;
-- name: response_codes
select status_code, left(error_msg, 80) as err, count(*) as n from net._http_response group by 1, 2 order by 3 desc limit 12;
-- name: checks_now
select (select count(*) from public.call_legs where kind = 'contact' and state <> 'ended') as open_legs, (select count(*) from public.call_legs where kind = 'contact' and state = 'ended' and outcome is not null and outcome_applied_at is null) as unapplied, (select count(*) from public.dial_sessions ds join public.call_legs al on al.id = ds.agent_leg_id where al.state = 'ended' and ds.state in ('ready_pending','ready','dialing','connecting','on_call','wrap_up','paused')) as lost_agent, (select count(*) from public.campaign_leads cl left join lateral (select l.state, l.outcome from public.call_legs l where l.lead_id = cl.id order by l.created_at desc limit 1) x on true where cl.status = 'in_flight' and (x.state is null or (x.state = 'ended' and x.outcome is null))) as stuck_leads, (select count(*) from public.coaching_sessions where status in ('starting','active')) as coaching, (select count(*) from public.call_transfers where status in ('dialing','connected')) as transfers, (select count(*) from public.inbound_calls where state <> 'ended') as inbound, (select max(created_at) from public.call_legs) as last_call;
-- name: sessions
select state, count(*) as n, max(updated_at) as last from public.dial_sessions group by 1;
-- name: open_agent_states
select state, count(*) as n, max(started_at) as last from public.agent_state_events where ended_at is null group by 1;
-- name: outbox
select status, kind, attempts, left(last_error, 160) as err, count(*) as n, min(created_at) as oldest, max(next_attempt_at) as next from public.shift_ghl_outbox group by 1, 2, 3, 4 order by n desc limit 20;
-- name: crm_jobs
select status, count(*) as n, min(next_run_at) as next from public.crm_sync_jobs group by 1;
-- name: ghl
select status, ghl_pull_enabled, ghl_reconcile_enabled, count(*) as n from public.org_integrations where provider = 'ghl' group by 1, 2, 3;
-- name: closes
select delivery_status, count(*) as n from public.contact_closes group by 1;
-- name: guard
select count(*) as n from public.campaigns where lines > 7 and high_lines_guard_enabled and deleted_at is null;
-- name: applied
select version, name from supabase_migrations.schema_migrations order by version desc limit 4;
