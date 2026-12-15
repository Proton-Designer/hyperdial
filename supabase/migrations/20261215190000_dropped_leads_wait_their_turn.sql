-- Stop re-ringing parallel-dial losers right away (Rayan, Dec 15 2026).
--
-- When one of a batch's legs won, every other leg was hung up ('dropped' if still ringing,
-- 'abandoned' if it had answered and heard the missed-call message). apply_leg_outcome then
-- requeued those leads with next_attempt_at = now(), priority_requeue = true and no attempt
-- counted (BUG-3/QUE-4, 20260925030000 / 20260925050000). claim_next_leads sorts
-- priority_requeue first and attempts ascending, so the very next refill (the moment the agent
-- saved the disposition) rang the same people again, and nothing capped it: some prospects were
-- rung five times in a row.
--
-- New rule: a 'dropped' or 'abandoned' leg is an ordinary attempt. It counts toward the
-- campaign's max_attempts and goes through the same retry path as 'no_answer': a
-- campaign_retry_rules row keyed 'dropped'/'abandoned' if one exists (none is seeded), otherwise
-- the campaign's retry_interval_minutes (default 120). priority_requeue is no longer set; the
-- column and claim_next_leads' ORDER BY are left as they are (nothing sets it to true anymore,
-- and claim_next_leads already clears it on claim).
--
-- Only this function changes. Every other line of the body is identical to the live version in
-- 20260925050000_voicemail_drop.sql (the latest definition). No data is changed: leads already
-- carrying priority_requeue = true from an earlier drop are picked first once more, then follow
-- the new rule.

create or replace function public.apply_leg_outcome(p_leg uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_outcome text;
  v_lead_id uuid;
  v_session_id uuid;
  v_campaign_id uuid;
  v_org_id uuid;
  v_contact_id uuid;
  v_last_block text;
  v_max_attempts int;
  v_retry_minutes int;
  v_contact_tz text;
  v_current_attempts int;
  v_rule public.campaign_retry_rules;
  v_increment int;
  v_next_status text;
  v_next_attempt_at timestamptz;
  v_schedule record;
begin
  update public.call_legs
  set outcome_applied_at = now()
  where id = p_leg and outcome_applied_at is null and outcome is not null
  returning outcome, lead_id, session_id, campaign_id, org_id, contact_id, time_block
  into v_outcome, v_lead_id, v_session_id, v_campaign_id, v_org_id, v_contact_id, v_last_block;

  if not found then
    return;
  end if;

  if v_lead_id is not null then
    select max_attempts, retry_interval_minutes into v_max_attempts, v_retry_minutes
    from public.campaigns where id = v_campaign_id;
    select timezone into v_contact_tz from public.contacts where id = v_contact_id;
    select attempts into v_current_attempts from public.campaign_leads where id = v_lead_id;

    select * into v_rule from public.campaign_retry_rules
    where campaign_id = v_campaign_id and disposition_key = v_outcome;

    -- Every outcome counts as an attempt now, 'dropped'/'abandoned' included: the person's phone
    -- rang either way.
    v_increment := 1;

    if v_outcome = 'failed' then
      v_next_status := 'exhausted';
      v_next_attempt_at := null;
    elsif v_outcome = 'connected' then
      v_next_status := null;
      v_next_attempt_at := null;
    elsif v_rule.id is not null and v_rule.action = 'out' then
      v_next_status := 'exhausted';
      v_next_attempt_at := null;
    elsif v_current_attempts + v_increment >= v_max_attempts then
      v_next_status := 'exhausted';
      v_next_attempt_at := null;
    elsif v_rule.id is not null and v_rule.action = 'retry' then
      select * into v_schedule
      from private.rotated_retry_schedule(v_last_block, v_contact_tz, greatest(1, v_rule.delay_minutes / 1440));
      v_next_status := 'queued';
      v_next_attempt_at := v_schedule.next_attempt_at;
    else
      v_next_status := 'queued';
      v_next_attempt_at := now() + make_interval(mins => coalesce(v_retry_minutes, 120));
    end if;

    update public.campaign_leads cl
    set
      status = coalesce(v_next_status, cl.status),
      attempts = cl.attempts + v_increment,
      last_outcome = v_outcome,
      next_attempt_at = coalesce(v_next_attempt_at, cl.next_attempt_at),
      priority_requeue = false,
      updated_at = now()
    where cl.id = v_lead_id;

    perform private.enqueue_nurture_tag_if_exhausted(v_org_id, v_lead_id, v_contact_id, p_leg);
  end if;

  -- TASK-F-T3 (VMD-3, GHL-9 overlap): unlike enqueue_nurture_tag_if_exhausted above, these two
  -- don't need v_lead_id at all (a contact-level count, not a lead-status transition) -- run for
  -- every leg reaching either outcome, lead or no.
  if v_outcome = 'voicemail_left' then
    perform private.enqueue_voicemail_tag_if_applicable(v_org_id, v_contact_id, p_leg);
  elsif v_outcome = 'no_answer' then
    perform private.enqueue_no_answer_tag_if_applicable(v_org_id, v_contact_id, p_leg);
  end if;

  if v_session_id is not null then
    update public.dial_sessions
    set active_leg_id = null, updated_at = now()
    where id = v_session_id and active_leg_id = p_leg;
  end if;
end;
$$;

revoke all on function public.apply_leg_outcome(uuid) from public, anon, authenticated;
grant execute on function public.apply_leg_outcome(uuid) to service_role;
