-- name: size
select pg_database_size(current_database()) as db_bytes, pg_total_relation_size('net._http_response') as net_bytes, (select count(*) from net._http_response) as net_rows, pg_total_relation_size('cron.job_run_details') as cron_bytes, (select count(*) from cron.job_run_details) as cron_rows, now();
-- name: counts
select (select count(*) from public.call_legs) as call_legs, (select count(*) from public.campaign_leads) as campaign_leads, (select count(*) from public.contacts) as contacts, (select count(*) from public.inbound_calls) as inbound_calls, (select count(*) from public.manual_call_logs) as manual_call_logs, (select count(*) from storage.objects) as files, (select count(*) from public.dispositions) as dispositions, (select count(*) from public.contact_closes) as closes;
-- name: runs_since_deploy
select j.jobname, d.status, left(d.return_message, 80) as msg, count(*) as n, max(d.start_time) as last from cron.job_run_details d join cron.job j using (jobid) where d.start_time > '2026-12-24 03:34:00+00' group by 1, 2, 3 order by 1, 4 desc;
-- name: replies_since_deploy
select status_code, left(content, 60) as c, count(*) as n from net._http_response where created > '2026-12-24 03:34:00+00' group by 1, 2 order by 3 desc limit 15;
-- name: reconcile
select ghl_last_reconcile_at, ghl_last_reconcile_counts ->> 'authError' as auth_error, ghl_last_pull_at, ghl_last_pull_status from public.org_integrations where provider = 'ghl';
