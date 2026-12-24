-- Supabase usage cleanup (Dec 2026): stop the timers from calling Edge Functions when there is
-- nothing to do, and stop pg_cron's own run history from growing forever.
--
-- Before: 16 cron jobs made about 7,300 function calls a day around the clock, dialing or not. Every
-- call writes several log entries (gateway, function, database), and every cron run adds a row to
-- cron.job_run_details, which pg_cron never prunes.
--
-- After: each busy job first asks the database, in SQL, whether there is work. The answer comes from
-- the same tables and states its function reads, never narrower, so a job that would have acted still
-- runs on the same tick. Schedules, functions, secrets and trigger functions are unchanged; only the
-- cron command gains a WHERE. To undo one job, re-run its original cron.schedule line.

-- 1. Is there work? -----------------------------------------------------------------------------

-- dialer-sweeper (every 30s). One branch per thing the function does: run_dialer_sweep blocks
-- 1/1b/1c, 2, 3a, 3b, then the coaching, transfer and inbound reaps. Age thresholds are left to the
-- function, so this is true a little early, never late.
create function private.dialer_sweep_has_work()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select
    exists (select 1 from public.call_legs where kind = 'contact' and state <> 'ended')
    or exists (
      select 1 from public.dial_sessions ds
      join public.call_legs al on al.id = ds.agent_leg_id
      where al.state = 'ended'
        and ds.state in ('ready_pending', 'ready', 'dialing', 'connecting', 'on_call', 'wrap_up', 'paused')
    )
    or exists (
      select 1 from public.call_legs
      where kind = 'contact' and state = 'ended' and outcome is not null and outcome_applied_at is null
    )
    or exists (
      select 1 from public.campaign_leads cl
      left join lateral (
        select l.state, l.outcome from public.call_legs l
        where l.lead_id = cl.id order by l.created_at desc limit 1
      ) last_leg on true
      where cl.status = 'in_flight'
        and (last_leg.state is null or (last_leg.state = 'ended' and last_leg.outcome is null))
    )
    or exists (select 1 from public.coaching_sessions where status in ('starting', 'active'))
    or exists (select 1 from public.call_transfers where status in ('dialing', 'connected'))
    or exists (select 1 from public.inbound_calls where state <> 'ended');
$$;

-- ghl-sync-worker (every minute): what claim_crm_sync_jobs claims, plus the expired leases it frees.
create function private.crm_sync_has_work()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select
    exists (select 1 from public.crm_sync_jobs where status = 'queued' and next_run_at <= now())
    or exists (
      select 1 from public.crm_sync_jobs
      where status = 'running' and updated_at < now() - interval '10 minutes'
    );
$$;

-- shift-ghl-sync (every minute): what claim_shift_outbox claims, same WHERE. The "earlier row still
-- waiting" part matters: production has rows that are past due but blocked behind an earlier one, and
-- without it this would say "work" every minute forever.
create function private.shift_outbox_has_work()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.shift_ghl_outbox o
    where o.status = 'pending' and o.next_attempt_at <= now()
      and not exists (
        select 1 from public.shift_ghl_outbox e
        where o.user_id is not null
          and e.org_id = o.org_id
          and e.user_id = o.user_id
          and e.status = 'pending'
          and e.id < o.id
          and e.next_attempt_at > now()
      )
  );
$$;

-- ghl-pull-worker / ghl-reconcile-worker (every 5 min): both loop over connected orgs that switched
-- the feature on. No such org, nothing to do. An org whose last reconcile was refused by GHL (401,
-- e.g. "Location is not active") counts again only after 30 minutes, so both workers keep retrying
-- and pick up by themselves once the account is back, without failing 288 times a day each.
create function private.ghl_worker_enabled(p_worker text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.org_integrations
    where provider = 'ghl' and status = 'connected'
      and case p_worker when 'pull' then ghl_pull_enabled
                        when 'reconcile' then ghl_reconcile_enabled end
      and not (
        coalesce(ghl_last_reconcile_counts ->> 'authError', 'false') = 'true'
        and ghl_last_reconcile_at > now() - interval '30 minutes'
      )
  );
$$;

-- close-delivery-worker (every 5 min): what claim_contact_closes claims.
create function private.close_delivery_has_work()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.contact_closes
    where delivery_status = 'pending' and next_attempt_at <= now()
      and (claimed_at is null or claimed_at < now() - interval '3 minutes')
  );
$$;

-- campaign-lines-guard-check (every 5 min): campaigns check_high_lines_drop_rate_guard looks at.
create function private.high_lines_guard_has_work()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.campaigns
    where lines > 7 and high_lines_guard_enabled and deleted_at is null
  );
$$;

-- reliability-alert-check (every 5 min): an open dial session, an open agent state the supervisor
-- alerts watch, or a recent webhook error (the function looks back 15 minutes).
create function private.reliability_check_has_work()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select
    exists (select 1 from public.dial_sessions where state not in ('stopped', 'completed'))
    or exists (
      select 1 from public.agent_state_events
      where ended_at is null and state in ('wrap_up', 'paused', 'paused_agent_lost', 'on_call')
    )
    or exists (
      select 1 from public.webhook_processing_errors where occurred_at > now() - interval '20 minutes'
    );
$$;

revoke all on function
  private.dialer_sweep_has_work(), private.crm_sync_has_work(), private.shift_outbox_has_work(),
  private.ghl_worker_enabled(text), private.close_delivery_has_work(),
  private.high_lines_guard_has_work(), private.reliability_check_has_work()
from public;

-- 2. Same jobs, same schedules, now with the check (cron.schedule updates a job by name) ----------

-- dialer-sweeper also runs a full sweep every 15 minutes whatever the check says: a safety net in
-- case the function learns a new sweep and dialer_sweep_has_work() does not.
select cron.schedule('dialer-sweeper', '30 seconds',
  $$select private.trigger_dialer_sweeper()
    where private.dialer_sweep_has_work() or extract(minute from now())::int % 15 = 0;$$);
select cron.schedule('ghl-sync-worker', '* * * * *',
  $$select private.trigger_ghl_sync_worker() where private.crm_sync_has_work();$$);
select cron.schedule('shift-ghl-sync', '* * * * *',
  $$select private.trigger_shift_job('shift-ghl-sync') where private.shift_outbox_has_work();$$);
select cron.schedule('ghl-pull-worker', '*/5 * * * *',
  $$select private.trigger_ghl_pull_worker() where private.ghl_worker_enabled('pull');$$);
select cron.schedule('ghl-reconcile-worker', '2-59/5 * * * *',
  $$select private.trigger_ghl_reconcile_worker() where private.ghl_worker_enabled('reconcile');$$);
select cron.schedule('close-delivery-worker', '4-59/5 * * * *',
  $$select private.trigger_close_delivery_worker() where private.close_delivery_has_work();$$);
select cron.schedule('campaign-lines-guard-check', '*/5 * * * *',
  $$select private.trigger_high_lines_guard_check() where private.high_lines_guard_has_work();$$);
select cron.schedule('reliability-alert-check', '*/5 * * * *',
  $$select private.trigger_reliability_alert_check() where private.reliability_check_has_work();$$);

-- 3. Space ---------------------------------------------------------------------------------------
-- pg_net and pg_cron write their tables from background workers that never report to autovacuum, so
-- the rows they delete or update are never reclaimed. Measured on production 2026-12-24:
-- net._http_response held 1,841 live rows (2.7 MB, pg_net expires them after 6 hours) in a 1,036 MB
-- table. A plain VACUUM every hour lets that space be reused; it deletes no live row and blocks nobody.
select cron.schedule('pg-net-vacuum', '11 * * * *', $$vacuum net._http_response;$$);

-- pg_cron never cleans its own run history either (677,000 rows, 123 MB, since September). Keep 7
-- days of "job N ran at T"; no calls, contacts or recordings live here. Two jobs because VACUUM
-- cannot share a transaction with the DELETE.
select cron.schedule('cron-history-prune', '50 3 * * *',
  $$delete from cron.job_run_details where start_time < now() - interval '7 days';$$);
select cron.schedule('cron-history-vacuum', '20 4 * * *', $$vacuum cron.job_run_details;$$);
