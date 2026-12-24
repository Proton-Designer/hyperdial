-- Tests for 20261224100000_quiet_idle_crons.sql: an idle database answers "no work" to every check,
-- and each kind of work its Edge Function handles flips the matching check to "work".
-- Runs in one transaction, ROLLED BACK. Needs a database with no open dial sessions (local only).
begin;
set local session_replication_role = replica; -- skip FKs and triggers: only the checks are under test

create function pg_temp.expect(p_label text, p_sql text, p_want boolean) returns void
language plpgsql as $$
declare v boolean;
begin
  execute 'select ' || p_sql into v;
  if v is distinct from p_want then raise exception 'FAIL [%]: % = %', p_label, p_sql, v; end if;
  raise notice 'PASS [%]', p_label;
end $$;

-- Runs p_insert, expects p_check to become true, then undoes it.
create function pg_temp.becomes_true(p_label text, p_check text, p_insert text) returns void
language plpgsql as $$
begin
  begin
    execute p_insert;
    perform pg_temp.expect(p_label, p_check, true);
    raise exception 'undo';
  exception when raise_exception then
    if sqlerrm <> 'undo' then raise; end if;
  end;
  perform pg_temp.expect(p_label || ' (undone)', p_check, false);
end $$;

-- Idle ------------------------------------------------------------------------------------------
select pg_temp.expect('idle: ' || c, c, false) from unnest(array[
  'private.dialer_sweep_has_work()', 'private.crm_sync_has_work()', 'private.shift_outbox_has_work()',
  'private.ghl_worker_enabled(''pull'')', 'private.ghl_worker_enabled(''reconcile'')',
  'private.close_delivery_has_work()', 'private.high_lines_guard_has_work()',
  'private.reliability_check_has_work()']) c;

-- dialer-sweeper: one case per sweep ---------------------------------------------------------------
create function pg_temp.leg(p_kind text, p_state text, p_outcome text default null, p_applied text default 'null', p_id text default 'gen_random_uuid()', p_lead text default 'null')
returns text language sql as $$
  select format('insert into public.call_legs (id, org_id, session_id, campaign_id, kind, call_control_id, state, outcome, outcome_applied_at, lead_id)
    values (%s, gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), %L, gen_random_uuid()::text, %L, %L, %s, %s)',
    p_id, p_kind, p_state, p_outcome, p_applied, p_lead)
$$;
select pg_temp.becomes_true('open contact leg: ' || s, 'private.dialer_sweep_has_work()', pg_temp.leg('contact', s))
  from unnest(array['initiated','ringing','answered','amd_pending','claimed','dropped','abandoned','machine','voicemail_dropping']) s;
select pg_temp.becomes_true('ended leg, outcome never applied', 'private.dialer_sweep_has_work()',
  pg_temp.leg('contact', 'ended', 'no_answer'));
select pg_temp.becomes_true('agent leg ended under session: ' || s, 'private.dialer_sweep_has_work()',
  pg_temp.leg('agent', 'ended', null, 'null', '''00000000-0000-4000-8000-000000000001''') || format(
  '; insert into public.dial_sessions (id, org_id, agent_id, campaign_id, state, agent_leg_id) values
     (gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), %L, ''00000000-0000-4000-8000-000000000001'')', s))
  from unnest(array['ready_pending','ready','dialing','connecting','on_call','wrap_up','paused']) s;
select pg_temp.becomes_true('in_flight lead with no leg', 'private.dialer_sweep_has_work()',
  'insert into public.campaign_leads (id, org_id, campaign_id, contact_id, status) values (gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), ''in_flight'')');
select pg_temp.becomes_true('in_flight lead, last leg ended with no outcome', 'private.dialer_sweep_has_work()',
  'insert into public.campaign_leads (id, org_id, campaign_id, contact_id, status) values (''00000000-0000-4000-8000-000000000002'', gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), ''in_flight''); '
  || pg_temp.leg('contact', 'ended', null, 'null', 'gen_random_uuid()', '''00000000-0000-4000-8000-000000000002'''));

-- Finished work is not work.
do $$ begin
  begin
    execute pg_temp.leg('contact', 'ended', 'no_answer', 'now()');
    perform pg_temp.expect('finished leg', 'private.dialer_sweep_has_work()', false);
    raise exception 'undo';
  exception when raise_exception then if sqlerrm <> 'undo' then raise; end if;
  end;
end $$;

-- Inbound, coaching, transfers: checked through the tables' own status lists --------------------
select pg_temp.becomes_true('inbound call: ' || s, 'private.dialer_sweep_has_work()', format(
  'insert into public.inbound_calls (org_id, call_control_id, from_e164, state) values (gen_random_uuid(), gen_random_uuid()::text, ''+15555550100'', %L)', s))
  from unnest(array['ringing','ringing_intern','bridging_session','ringing_cell','ringing_shared','voicemail']) s;

-- Queues ------------------------------------------------------------------------------------------
select pg_temp.becomes_true('due crm job', 'private.crm_sync_has_work()',
  'insert into public.crm_sync_jobs (org_id, provider, kind) values (gen_random_uuid(), ''ghl'', ''disposition'')');
select pg_temp.becomes_true('expired crm lease', 'private.crm_sync_has_work()',
  'insert into public.crm_sync_jobs (org_id, provider, kind, status, updated_at) values (gen_random_uuid(), ''ghl'', ''disposition'', ''running'', now() - interval ''11 minutes'')');
select pg_temp.becomes_true('due shift outbox row', 'private.shift_outbox_has_work()',
  'insert into public.shift_ghl_outbox (org_id, kind) values (gen_random_uuid(), ''contact_note'')');
select pg_temp.becomes_true('pull enabled', 'private.ghl_worker_enabled(''pull'')',
  'insert into public.org_integrations (org_id, provider, status, ghl_pull_enabled) values (gen_random_uuid(), ''ghl'', ''connected'', true)');
select pg_temp.becomes_true('reconcile enabled, GHL refused it 31 min ago', 'private.ghl_worker_enabled(''reconcile'')',
  'insert into public.org_integrations (org_id, provider, status, ghl_reconcile_enabled, ghl_last_reconcile_at, ghl_last_reconcile_counts) values (gen_random_uuid(), ''ghl'', ''connected'', true, now() - interval ''31 minutes'', ''{"authError": true}'')');
do $$ begin
  begin
    insert into public.org_integrations (org_id, provider, status, ghl_pull_enabled, ghl_reconcile_enabled, ghl_last_reconcile_at, ghl_last_reconcile_counts)
    values (gen_random_uuid(), 'ghl', 'connected', true, true, now() - interval '5 minutes', '{"authError": true}');
    perform pg_temp.expect('GHL refused it 5 min ago: pull waits', 'private.ghl_worker_enabled(''pull'')', false);
    perform pg_temp.expect('GHL refused it 5 min ago: reconcile waits', 'private.ghl_worker_enabled(''reconcile'')', false);
    raise exception 'undo';
  exception when raise_exception then if sqlerrm <> 'undo' then raise; end if;
  end;
end $$;

-- Past due but blocked behind the same person's earlier, still-waiting row: claim skips it, so no work.
do $$ begin
  begin
    insert into public.shift_ghl_outbox (org_id, user_id, kind, next_attempt_at)
    select '00000000-0000-4000-8000-00000000000a', '00000000-0000-4000-8000-00000000000b', 'contact_note', now() + d
    from unnest(array[interval '5 minutes', interval '-1 day']) with ordinality u(d, i) order by i;
    perform pg_temp.expect('blocked outbox row', 'private.shift_outbox_has_work()', false);
    raise exception 'undo';
  exception when raise_exception then if sqlerrm <> 'undo' then raise; end if;
  end;
end $$;
select pg_temp.becomes_true('recent webhook error', 'private.reliability_check_has_work()',
  'insert into public.webhook_processing_errors (org_id) values (gen_random_uuid())');

-- Every job is still scheduled, and the sweeper keeps its 15-minute safety net.
do $$ begin
  if (select count(*) from cron.job where command like '%has_work()%' or command like '%ghl_worker_enabled(%') <> 8
    then raise exception 'FAIL: expected 8 guarded jobs'; end if;
  if not exists (select 1 from cron.job where jobname = 'dialer-sweeper' and schedule = '30 seconds' and command like '%\% 15 = 0%')
    then raise exception 'FAIL: sweeper safety net missing'; end if;
end $$;
rollback;
