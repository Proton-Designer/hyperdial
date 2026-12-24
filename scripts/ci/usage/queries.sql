-- name: size
select pg_database_size(current_database()) as db_bytes, pg_total_relation_size('net._http_response') as net_bytes, (select count(*) from net._http_response) as net_rows, pg_total_relation_size('cron.job_run_details') as cron_bytes, (select count(*) from cron.job_run_details) as cron_rows, now();
-- name: counts
select (select count(*) from public.call_legs) as call_legs, (select count(*) from public.campaign_leads) as campaign_leads, (select count(*) from public.contacts) as contacts, (select count(*) from public.inbound_calls) as inbound_calls, (select count(*) from public.manual_call_logs) as manual_call_logs, (select count(*) from storage.objects) as files, (select count(*) from public.dispositions) as dispositions, (select count(*) from public.contact_closes) as closes;
-- name: live_now
select (select count(*) from public.dial_sessions where state not in ('stopped','completed')) as open_sessions, (select count(*) from public.call_legs where state <> 'ended') as open_legs, (select count(*) from public.inbound_calls where state <> 'ended') as open_inbound, (select max(created_at) from public.call_legs) as last_call;
-- name: jobs
select jobname, schedule, active, left(command, 150) as command from cron.job order by 1;
-- name: runs_30m
select j.jobname, d.status, count(*) as n, max(d.start_time) as last, max(left(d.return_message, 80)) as msg from cron.job_run_details d join cron.job j using (jobid) where d.start_time > now() - interval '30 minutes' group by 1, 2 order by 1;
-- name: applied
select version from supabase_migrations.schema_migrations order by version desc limit 2;
