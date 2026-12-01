-- 0058_pre_pilot_hardening.sql — Pre-Pilot Hardening Pack 1.
--
-- Owner decision (2026-12-01): Option B — sole primary owner + elder brothers
-- as primary co_owner; multi-role user_roles table removed (one user = one
-- primary role). Applies on top of 0001–0057.
--
-- Summary:
--   1. OA-1 (CRITICAL): replace NULL-unsafe `app_role() <> 'owner'` with
--      `public.app_role() is distinct from 'owner'` in hard_delete_agent,
--      initialize_bottle_stock, resolve_bottle_count, and defensively in
--      finalize_closeout (missing_bottles > 0 branch).
--   2. OA-9: REVOKE INSERT/UPDATE/DELETE/TRUNCATE on public.audit_log from
--      public, anon, authenticated (authenticated keeps SELECT), and attach a
--      BEFORE UPDATE OR DELETE OR TRUNCATE FOR EACH STATEMENT immutability
--      trigger raising `audit_log_immutable`.
--   3. Remove user_roles (one user = one primary role): rewire has_role,
--      om_recipients, send_daily_digest, guard_received_by, staff_directory,
--      and edit_daily_entry to read public.profiles.role only (primary
--      co_owner continues to satisfy has_role('manager') / is_owner_manager()),
--      then DROP public.user_roles, its policies, and its audit trigger.
--   4. OA-4 lock-in: partial unique index profiles_one_active_owner; single-
--      owner check in admin_create_user (placed AFTER the PIN-length check so
--      existing PIN-floor tests stay intact); BEFORE UPDATE trigger
--      zzz_profiles_immutable_columns (sorts AFTER profiles_last_owner)
--      guarding username, role, and agent_id for client roles while keeping
--      AgentsPage's one-time NULL -> active/open agent link working.
--   5. OA-3 subset: admin_reset_pin deletes auth.sessions for non-self resets
--      (p_user_id is distinct from caller), matching 0052:797-798; self-reset
--      preserves the caller's session until Pack 2 adds own-PIN confirmation.
--   6. OA-5: add expenses.source_settlement_id (unique FK to agent_settlements
--      ON DELETE RESTRICT), stamp it inside finalize_closeout (exact 4-arg
--      signature preserved for 0031:56 and 0034:33), and guard settlement
--      expenses against direct client INSERT, UPDATE, and DELETE.

-- =========================================================================
-- 1. OA-9: audit_log table grants + immutability trigger
-- =========================================================================

revoke insert, update, delete, truncate on public.audit_log
  from public, anon, authenticated;

create or replace function public.guard_audit_log_immutable() returns trigger
language plpgsql
set search_path = public
as $$
begin
  raise exception 'audit_log_immutable: audit_log entries cannot be updated, deleted, or truncated'
    using errcode = 'P0001';
end $$;

revoke all on function public.guard_audit_log_immutable()
  from public, anon, authenticated;

drop trigger if exists audit_log_immutable on public.audit_log;
create trigger audit_log_immutable
  before update or delete or truncate on public.audit_log
  for each statement execute function public.guard_audit_log_immutable();

-- =========================================================================
-- 2. Remove user_roles: rewire all 6 SQL readers onto public.profiles only,
--    then drop user_roles table, policies, and audit trigger.
-- =========================================================================

-- 2a) has_role(user_role) — primary profiles.role only; co_owner counts as manager.
create or replace function public.has_role(p_role user_role) returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
      from public.profiles p
     where p.id = auth.uid()
       and p.active
       and (
         p.role = p_role
         or (p_role = 'manager' and p.role = 'co_owner')
       )
  );
$$;

revoke all on function public.has_role(user_role) from public, anon;
grant execute on function public.has_role(user_role) to authenticated;

-- 2b) om_recipients(uuid) — active primary owner/manager/co_owner, excluding actor.
create or replace function public.om_recipients(p_actor uuid) returns setof uuid
language sql
security definer
set search_path = public
as $$
  select p.id
    from public.profiles p
   where p.active
     and p.id is distinct from p_actor
     and p.role in ('owner', 'manager', 'co_owner');
$$;

revoke all on function public.om_recipients(uuid)
  from public, anon, authenticated;

-- 2c) send_daily_digest() — 0050 body with user_roles check simplified to profiles.role.
create or replace function public.send_daily_digest() returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_today          date := (now() at time zone 'Asia/Yangon')::date;
  v_bottles        int;
  v_charges        bigint;
  v_entry_cash     bigint;
  v_pay_cash       bigint;
  v_cash           bigint;
  v_exp            bigint;
  v_outstanding    bigint;
  v_rec_line       text;
  v_standalone_cnt int;
  v_standalone_sum bigint;
  v_edit_cnt       int;
  v_del_cnt        int;
  v_mismatch_line  text;
  v_body           text;
  v_recip          uuid;
begin
  select coalesce(sum(delivered_qty), 0),
         coalesce(sum(amount), 0),
         coalesce(sum(amount_collected), 0)
    into v_bottles, v_charges, v_entry_cash
    from daily_entries
   where entry_date = v_today;

  select coalesce(sum(amount), 0)
    into v_pay_cash
    from agent_payments
   where payment_date = v_today;

  v_cash := v_entry_cash + v_pay_cash;

  select coalesce(sum(amount), 0)
    into v_exp
    from expenses
   where expense_date = v_today;

  -- Exact sum of agent_outstanding() over all agents (includes - write_offs
  -- and + agent_damage_charges, matching migration 0042).
  select
    coalesce((select sum(e.delivered_qty::bigint * e.unit_price - e.amount_collected)
                from daily_entries e
                join agents a on a.id = e.agent_id), 0)
    - coalesce((select sum(p.amount)
                  from agent_payments p
                  join agents a on a.id = p.agent_id), 0)
    - coalesce((select sum(w.amount)
                  from write_offs w
                  join agents a on a.id = w.agent_id), 0)
    + coalesce((select sum(d.total)
                  from agent_damage_charges d
                  join agents a on a.id = d.agent_id), 0)
    into v_outstanding;

  -- Per-receiver cash totals today (received_by, fallback created_by).
  with rec_cash as (
    select holder_id, sum(amt)::bigint as total_cash
      from (
        select coalesce(received_by, created_by) as holder_id,
               amount_collected as amt
          from daily_entries
         where entry_date = v_today
           and amount_collected > 0
        union all
        select coalesce(received_by, created_by) as holder_id,
               amount as amt
          from agent_payments
         where payment_date = v_today
           and amount > 0
      ) x
     where holder_id is not null
     group by holder_id
  )
  select string_agg(
           coalesce(nullif(trim(pr.display_name), ''), pr.username)
           || ' ' || to_char(rc.total_cash, 'FM999,999,999,999'),
           ', '
           order by rc.total_cash desc,
                    coalesce(nullif(trim(pr.display_name), ''), pr.username)
         )
    into v_rec_line
    from rec_cash rc
    join profiles pr on pr.id = rc.holder_id;

  -- Standalone payments today (not spawned from a delivery entry).
  select count(*), coalesce(sum(amount), 0)
    into v_standalone_cnt, v_standalone_sum
    from agent_payments
   where payment_date = v_today
     and source_entry_id is null;

  -- Same-day edits and deletes today on core money tables (audit_log).
  select count(*) filter (where action = 'update'),
         count(*) filter (where action = 'delete')
    into v_edit_cnt, v_del_cnt
    from audit_log
   where (created_at at time zone 'Asia/Yangon')::date = v_today
     and table_name in ('daily_entries', 'agent_payments', 'expenses')
     and action in ('update', 'delete');

  -- Handover mismatches today:
  --  * staff/manager/co_owner with expected cash > 0 and no cash_handovers row
  --  * any employee with a cash_handovers row where received <> expected cash
  with rec_cash as (
    select holder_id, sum(amt)::bigint as exp_cash
      from (
        select coalesce(received_by, created_by) as holder_id,
               amount_collected as amt
          from daily_entries
         where entry_date = v_today
           and amount_collected > 0
        union all
        select coalesce(received_by, created_by) as holder_id,
               amount as amt
          from agent_payments
         where payment_date = v_today
           and amount > 0
      ) x
     where holder_id is not null
     group by holder_id
  ),
  ho as (
    select employee_id, received
      from cash_handovers
     where handover_date = v_today
  ),
  joined as (
    select coalesce(rc.holder_id, ho.employee_id) as emp_id,
           coalesce(rc.exp_cash, 0) as exp_cash,
           ho.received as rec_cash
      from rec_cash rc
      full outer join ho on ho.employee_id = rc.holder_id
  )
  select string_agg(
           coalesce(nullif(trim(pr.display_name), ''), pr.username)
           || ' ('
           || to_char(j.exp_cash, 'FM999,999,999,999')
           || '/'
           || case when j.rec_cash is null
                   then 'မအပ်ရသေး'
                   else to_char(j.rec_cash, 'FM999,999,999,999')
              end
           || ')',
           ', '
           order by coalesce(nullif(trim(pr.display_name), ''), pr.username)
         )
    into v_mismatch_line
    from joined j
    join profiles pr on pr.id = j.emp_id
   where (
           j.rec_cash is null
           and j.exp_cash > 0
           and pr.role in ('staff', 'manager', 'co_owner')
         )
      or (j.rec_cash is not null and j.rec_cash <> j.exp_cash);

  v_body :=
    'ဒီနေ့ ရေ ' || v_bottles || ' ဗူး ပို့ပြီး, ကျသင့်ငွေ '
    || to_char(v_charges, 'FM999,999,999,999') || ' ကျပ်, လက်ခံရငွေ '
    || to_char(v_cash, 'FM999,999,999,999') || ' ကျပ်, ကုန်ကျစရိတ် '
    || to_char(v_exp, 'FM999,999,999,999') || ' ကျပ်, ကြွေးကျန် စုစုပေါင်း '
    || to_char(v_outstanding, 'FM999,999,999,999') || ' ကျပ်';

  if v_rec_line is not null then
    v_body := v_body || ' | လက်ခံသူအလိုက်: ' || v_rec_line;
  end if;

  v_body := v_body
    || ' | သီးသန့်ငွေကောက်: ' || v_standalone_cnt || ' ခု ('
    || to_char(v_standalone_sum, 'FM999,999,999,999') || ' ကျပ်)'
    || ' | ပြင်/ဖျက်: ပြင် ' || v_edit_cnt || ' · ဖျက် ' || v_del_cnt;

  if v_mismatch_line is not null then
    v_body := v_body || ' | ငွေအပ်ကွာဟ: ' || v_mismatch_line;
  end if;

  for v_recip in select om_recipients(null) loop
    if exists (select 1 from notify_prefs
               where user_id = v_recip and alert_digest = false) then
      continue;
    end if;
    if exists (select 1 from notifications
               where user_id = v_recip and tag = 'digest-' || v_today) then
      continue;
    end if;
    perform insert_notification(v_recip, 'digest', 'နေ့စဉ် အကျဉ်းချုပ်',
      v_body, '/', 'normal', 'digest-' || v_today);
  end loop;
end $$;

revoke all on function public.send_daily_digest()
  from public, anon, authenticated;

-- 2d) guard_received_by() — 0052 body without user_roles.
create or replace function public.guard_received_by() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_source_entry_id uuid;
begin
  if new.received_by is null then
    return new;
  end if;

  if tg_op = 'UPDATE' and new.received_by is not distinct from old.received_by then
    return new;
  end if;

  if tg_table_name = 'agent_payments' and tg_op = 'INSERT' then
    v_source_entry_id := nullif(to_jsonb(new) ->> 'source_entry_id', '')::uuid;
    if v_source_entry_id is not null
       and exists (
         select 1
           from public.daily_entries de
          where de.id = v_source_entry_id
            and coalesce(de.received_by, de.created_by) is not distinct from new.received_by
       ) then
      return new;
    end if;
  end if;

  if not exists (
    select 1
      from public.profiles p
     where p.id = new.received_by
       and p.active
       and p.role in ('owner', 'manager', 'co_owner', 'staff')
  ) then
    raise exception 'invalid_receiver: receiver must be an active staff, manager, or owner profile'
      using errcode = 'P0001';
  end if;

  return new;
end $$;

revoke all on function public.guard_received_by()
  from public, anon, authenticated;

-- 2e) staff_directory() — 0052 body without user_roles.
create or replace function public.staff_directory()
returns table(id uuid, name text, active boolean)
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_uid   uuid := auth.uid();
  v_agent uuid;
begin
  if v_uid is null or not exists (
    select 1 from public.profiles p where p.id = v_uid and p.active
  ) then
    raise exception 'staff_directory: not allowed'
      using errcode = '42501';
  end if;

  if public.is_staff_plus() then
    return query
    select p.id,
           coalesce(nullif(trim(p.display_name), ''), p.username),
           p.active
      from public.profiles p
     where p.role in ('owner', 'manager', 'co_owner', 'staff')
     order by p.active desc, 2;
    return;
  end if;

  v_agent := public.app_agent_id();
  if v_agent is null then
    return;
  end if;

  return query
  with referenced as (
    select distinct coalesce(e.received_by, e.created_by) as pid
      from public.daily_entries e
     where e.agent_id = v_agent
       and coalesce(e.received_by, e.created_by) is not null
    union
    select distinct coalesce(ap.received_by, ap.created_by) as pid
      from public.agent_payments ap
     where ap.agent_id = v_agent
       and coalesce(ap.received_by, ap.created_by) is not null
  )
  select p.id,
         coalesce(nullif(trim(p.display_name), ''), p.username),
         p.active
    from public.profiles p
    join referenced r on r.pid = p.id
   where p.role in ('owner', 'manager', 'co_owner', 'staff')
   order by p.active desc, 2;
end $$;

revoke all on function public.staff_directory() from public, anon;
grant execute on function public.staff_directory() to authenticated;

-- 2f) edit_daily_entry() — 0054 body without user_roles (exact signature preserved).
create or replace function public.edit_daily_entry(
  p_entry_id      uuid,
  p_delivered_qty integer,
  p_returned_qty  integer,
  p_total_cash    bigint,
  p_received_by   uuid default null,
  p_notes         text default null,
  p_change_reason text default null
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid               uuid := auth.uid();
  v_entry             daily_entries%rowtype;
  v_entry_month       date;
  v_reason            text := btrim(coalesce(p_change_reason, ''));
  v_receiver          uuid;
  v_stored_receiver   uuid;
  v_receiver_changed  boolean := false;
  v_new_amount        bigint;
  v_to_today          bigint;
  v_to_old            bigint := 0;
  v_advance           bigint := 0;
  v_outstanding_now   bigint := 0;
  v_linked_sum        bigint := 0;
  v_old_total_cash    bigint := 0;
  v_base              bigint := 0;
  v_resulting_bal     bigint := 0;
  v_old_debt_sum      bigint := 0;
  v_old_reg_sum       bigint := 0;
  v_old_linked_cnt    integer := 0;
  v_need_rewrite      boolean := false;
  v_actor_name        text;
  v_agent_label       text;
  v_changes           text[] := '{}';
  v_om_body           text;
  v_recip             uuid;
begin
  if v_uid is null or not is_staff_plus() then
    raise exception 'forbidden: staff or management role required'
      using errcode = '42501';
  end if;

  select * into v_entry
    from daily_entries
   where id = p_entry_id
     for update;
  if v_entry.id is null then
    raise exception 'entry_not_found'
      using errcode = 'P0001';
  end if;

  if not (is_owner_manager() or v_entry.created_by = v_uid) then
    raise exception 'forbidden: staff may edit only their own entries'
      using errcode = '42501';
  end if;

  if (v_entry.created_at at time zone 'Asia/Yangon')::date
     <> (now() at time zone 'Asia/Yangon')::date then
    raise exception 'same_day_only: records can only be edited or deleted on the day they were created'
      using errcode = 'P0001';
  end if;

  v_entry_month := date_trunc('month', v_entry.entry_date)::date;
  if exists (select 1 from month_locks where month = v_entry_month) then
    raise exception 'month_locked: % is locked', v_entry_month
      using errcode = 'P0001';
  end if;

  if char_length(v_reason) < 2 then
    raise exception 'change_reason_required: change reason must be at least 2 characters'
      using errcode = 'P0001';
  end if;

  if p_received_by is null then
    v_stored_receiver := v_entry.received_by;
    v_receiver := coalesce(v_entry.received_by, v_entry.created_by);
    v_receiver_changed := false;
  else
    v_stored_receiver := p_received_by;
    v_receiver := p_received_by;
    v_receiver_changed := (p_received_by is distinct from coalesce(v_entry.received_by, v_entry.created_by));
  end if;

  if v_receiver_changed and not exists (
    select 1
      from public.profiles p
     where p.id = v_receiver
       and p.active
       and p.role in ('owner', 'manager', 'co_owner', 'staff')
  ) then
    raise exception 'invalid_receiver: receiver must be an active staff, manager, or owner profile'
      using errcode = 'P0001';
  end if;

  v_actor_name := coalesce(public.profile_display_label(v_uid), '—');
  v_agent_label := coalesce(
    v_entry.agent_name,
    (select name from public.agents where id = v_entry.agent_id),
    '—'
  );

  -- Branch 1: bottle-only row (delivered_qty = 0)
  if v_entry.delivered_qty = 0 then
    if p_delivered_qty is null or p_delivered_qty <> 0 then
      raise exception 'entry_type_immutable: bottle-only entry cannot be changed to a delivery'
        using errcode = 'P0001';
    end if;
    if p_returned_qty is null or p_returned_qty <= 0 then
      raise exception 'invalid_returned_qty: returned_qty must be positive for bottle-only entries'
        using errcode = 'P0001';
    end if;
    if p_total_cash is null or p_total_cash <> 0 then
      raise exception 'bottle_only_no_cash: bottle-only entries cannot carry cash'
        using errcode = 'P0001';
    end if;

    perform set_config('wf.suppress_entry_update_notify', '1', true);
    update daily_entries
       set delivered_qty    = 0,
           returned_qty     = p_returned_qty,
           amount_collected = 0,
           received_by      = v_stored_receiver,
           notes            = nullif(btrim(coalesce(p_notes, '')), ''),
           change_reason    = v_reason
     where id = v_entry.id;
    perform set_config('wf.suppress_entry_update_notify', '', true);

    if v_entry.agent_id is not null then
      v_resulting_bal := agent_outstanding(v_entry.agent_id);
    else
      v_resulting_bal := 0;
    end if;

    if v_entry.returned_qty <> p_returned_qty then
      v_changes := array_append(v_changes,
        'ပြန် ' || v_entry.returned_qty || '→' || p_returned_qty || ' ဗူး');
    end if;
    v_om_body := 'ဗူးခွံပြန်ယူ မှတ်တမ်း ပြင်ဆင် — ' || v_agent_label
      || ' (' || v_actor_name || ')'
      || case when array_length(v_changes, 1) > 0
              then ' · ' || array_to_string(v_changes, ' · ')
              else '' end
      || ' · အကြောင်းရင်း: ' || v_reason;
    for v_recip in select public.om_recipients(v_uid) loop
      perform public.insert_notification(
        v_recip, 'entry_edit', 'ဗူးခွံပြန်ယူ မှတ်တမ်း ပြင်ဆင်',
        v_om_body, '/entries', 'high', 'entry_edit:' || v_entry.id
      );
    end loop;

    perform public.send_entry_agent_receipt(
      v_entry.agent_id, v_uid, v_entry.id, v_entry.entry_date,
      0, p_returned_qty, 0::bigint, 0::bigint, 0::bigint, 0::bigint, 0::bigint,
      v_resulting_bal, v_receiver, true
    );

    return jsonb_build_object(
      'entry_id', v_entry.id,
      'amount', 0::bigint,
      'to_today', 0::bigint,
      'to_old', 0::bigint,
      'advance', 0::bigint,
      'resulting_balance', v_resulting_bal
    );
  end if;

  -- Branch 2: delivery row (delivered_qty > 0)
  if p_delivered_qty = 0 and coalesce(p_returned_qty, 0) > 0 then
    raise exception 'entry_type_immutable: delivery entry cannot be changed to bottle-only'
      using errcode = 'P0001';
  end if;
  if p_delivered_qty is null or p_delivered_qty <= 0 then
    raise exception 'invalid_delivered_qty: delivered_qty must be positive'
      using errcode = 'P0001';
  end if;
  if p_returned_qty is null or p_returned_qty < 0 then
    raise exception 'invalid_returned_qty: returned_qty cannot be negative'
      using errcode = 'P0001';
  end if;
  if p_total_cash is null or p_total_cash < 0 then
    raise exception 'invalid_cash: total cash cannot be negative'
      using errcode = 'P0001';
  end if;

  v_new_amount := p_delivered_qty::bigint * v_entry.unit_price;

  if v_entry.agent_id is null then
    v_old_total_cash := v_entry.amount_collected;
    v_to_today := p_total_cash;
    v_resulting_bal := v_new_amount - p_total_cash;
  else
    select coalesce(sum(amount), 0),
           coalesce(sum(case when kind = 'old_debt' then amount else 0 end), 0),
           coalesce(sum(case when kind = 'regular' then amount else 0 end), 0),
           count(*)
      into v_linked_sum, v_old_debt_sum, v_old_reg_sum, v_old_linked_cnt
      from agent_payments
     where source_entry_id = v_entry.id;

    v_old_total_cash := v_entry.amount_collected + v_linked_sum;
    v_outstanding_now := agent_outstanding(v_entry.agent_id);
    v_base := v_outstanding_now - (v_entry.amount - v_entry.amount_collected) + v_linked_sum;
    v_to_today := least(p_total_cash, greatest(v_new_amount, 0::bigint));
    v_to_old   := least(p_total_cash - v_to_today, greatest(v_base, 0::bigint));
    v_advance  := p_total_cash - v_to_today - v_to_old;
    v_resulting_bal := v_base + v_new_amount - p_total_cash;

    v_need_rewrite :=
         v_old_debt_sum <> v_to_old
      or v_old_reg_sum  <> v_advance
      or v_old_linked_cnt <> (
           (case when v_to_old > 0 then 1 else 0 end)
           + (case when v_advance > 0 then 1 else 0 end)
         );

    perform set_config('wf.suppress_payment_notify', '1', true);

    if v_need_rewrite then
      delete from agent_payments
       where source_entry_id = v_entry.id;

      if v_to_old > 0 then
        insert into agent_payments (
          payment_date, agent_id, agent_name, amount, method, kind,
          notes, created_by, received_by, source_entry_id
        ) values (
          v_entry.entry_date, v_entry.agent_id, v_entry.agent_name,
          v_to_old, 'cash', 'old_debt',
          'ရေပို့မှတ်တမ်းနှင့်အတူ ပေးချေသည်',
          v_uid, v_receiver, v_entry.id
        );
      end if;

      if v_advance > 0 then
        insert into agent_payments (
          payment_date, agent_id, agent_name, amount, method, kind,
          notes, created_by, received_by, source_entry_id
        ) values (
          v_entry.entry_date, v_entry.agent_id, v_entry.agent_name,
          v_advance, 'cash', 'regular',
          'ရေပို့မှတ်တမ်းနှင့်အတူ ပိုပေးငွေ',
          v_uid, v_receiver, v_entry.id
        );
      end if;
    elsif v_old_linked_cnt > 0 and exists (
      select 1 from agent_payments
       where source_entry_id = v_entry.id
         and received_by is distinct from v_receiver
    ) then
      update agent_payments
         set received_by   = v_receiver,
             change_reason = v_reason
       where source_entry_id = v_entry.id;
    end if;

    perform set_config('wf.suppress_payment_notify', '', true);
  end if;

  perform set_config('wf.suppress_entry_update_notify', '1', true);
  update daily_entries
     set delivered_qty    = p_delivered_qty,
         returned_qty     = p_returned_qty,
         amount_collected = v_to_today,
         received_by      = v_stored_receiver,
         notes            = nullif(btrim(coalesce(p_notes, '')), ''),
         change_reason    = v_reason
   where id = v_entry.id;
  perform set_config('wf.suppress_entry_update_notify', '', true);

  if v_entry.delivered_qty <> p_delivered_qty then
    v_changes := array_append(v_changes,
      'ပို့ ' || v_entry.delivered_qty || '→' || p_delivered_qty || ' ဗူး');
  end if;
  if v_entry.returned_qty <> p_returned_qty then
    v_changes := array_append(v_changes,
      'ပြန် ' || v_entry.returned_qty || '→' || p_returned_qty || ' ဗူး');
  end if;
  if v_entry.amount <> v_new_amount then
    v_changes := array_append(v_changes,
      'ကျသင့်ငွေ ' || to_char(v_entry.amount, 'FM999,999,999,999')
        || '→' || to_char(v_new_amount, 'FM999,999,999,999') || ' ကျပ်');
  end if;
  if v_old_total_cash <> p_total_cash then
    v_changes := array_append(v_changes,
      'လက်ခံငွေ ' || to_char(v_old_total_cash, 'FM999,999,999,999')
        || '→' || to_char(p_total_cash, 'FM999,999,999,999') || ' ကျပ်');
  end if;

  v_om_body := 'ရေပို့မှတ်တမ်း ပြင်ဆင် — ' || v_agent_label
    || ' (' || v_actor_name || ')'
    || case when array_length(v_changes, 1) > 0
            then ' · ' || array_to_string(v_changes, ' · ')
            else '' end
    || ' · အကြောင်းရင်း: ' || v_reason;

  for v_recip in select public.om_recipients(v_uid) loop
    perform public.insert_notification(
      v_recip, 'entry_edit', 'ရေပို့မှတ်တမ်း ပြင်ဆင်',
      v_om_body, '/entries', 'high', 'entry_edit:' || v_entry.id
    );
  end loop;

  perform public.send_entry_agent_receipt(
    v_entry.agent_id, v_uid, v_entry.id, v_entry.entry_date,
    p_delivered_qty, p_returned_qty,
    v_new_amount, p_total_cash, v_to_today, v_to_old, v_advance,
    v_resulting_bal, v_receiver, true
  );

  return jsonb_build_object(
    'entry_id', v_entry.id,
    'amount', v_new_amount,
    'to_today', v_to_today,
    'to_old', v_to_old,
    'advance', v_advance,
    'resulting_balance', v_resulting_bal
  );
end $$;

revoke all on function public.edit_daily_entry(uuid, integer, integer, bigint, uuid, text, text) from public, anon;
grant execute on function public.edit_daily_entry(uuid, integer, integer, bigint, uuid, text, text) to authenticated;

-- 2g) Drop public.user_roles table, its RLS policies, and its audit trigger.
drop trigger if exists user_roles_audit on public.user_roles;
drop policy if exists user_roles_select on public.user_roles;
drop policy if exists user_roles_insert on public.user_roles;
drop policy if exists user_roles_delete on public.user_roles;
drop table if exists public.user_roles;

-- =========================================================================
-- 3. OA-4 + OA-3 subset: single active owner lock, profiles column guard,
--    and non-self session revocation inside admin_reset_pin
-- =========================================================================

create unique index if not exists profiles_one_active_owner
  on public.profiles (role)
  where role = 'owner' and active;

create or replace function public.admin_create_user(
  p_username text,
  p_pin text,
  p_role text,
  p_agent_id uuid default null,
  p_display_name text default null
) returns jsonb
language plpgsql
security definer
set search_path = public, auth, extensions
as $$
declare
  v_caller uuid := auth.uid();
  v_username text := lower(trim(p_username));
  v_id uuid := gen_random_uuid();
  v_email text;
  v_min_pin int;
  v_display text := nullif(trim(coalesce(p_display_name, '')), '');
begin
  if v_caller is null or not exists (
    select 1 from public.profiles
    where id = v_caller and role = 'owner' and active
  ) then
    raise exception 'owner_only';
  end if;

  if v_username !~ '^[a-z0-9_.-]{3,32}$' then
    raise exception 'invalid_username';
  end if;
  if p_role not in ('owner', 'manager', 'co_owner', 'staff', 'agent') then
    raise exception 'invalid_role';
  end if;
  v_min_pin := case when p_role in ('owner', 'manager', 'co_owner') then 6 else 4 end;
  if p_pin !~ '^\d+$' or length(p_pin) < v_min_pin or length(p_pin) > 12 then
    raise exception 'pin_must_be_%_to_12_digits', v_min_pin;
  end if;

  -- OA-4: single active primary owner (checked AFTER PIN floor so existing
  -- PIN-length tests stay intact; backed by profiles_one_active_owner index).
  if p_role = 'owner' and exists (
    select 1 from public.profiles where role = 'owner' and active
  ) then
    raise exception 'single_owner_only: an active owner account already exists'
      using errcode = 'P0001';
  end if;

  if p_role = 'agent' then
    if p_agent_id is null then
      raise exception 'agent_id_required';
    end if;
    if not exists (select 1 from public.agents where id = p_agent_id) then
      raise exception 'agent_not_found';
    end if;
  end if;
  if exists (select 1 from public.profiles where username = v_username)
     or exists (select 1 from auth.users where email = v_username || '@waterfactory.local') then
    raise exception 'username_taken';
  end if;

  v_email := v_username || '@waterfactory.local';

  insert into auth.users (
    id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, is_super_admin,
    confirmation_token, recovery_token, email_change, email_change_token_new,
    email_change_token_current, phone_change, phone_change_token,
    reauthentication_token, created_at, updated_at
  ) values (
    v_id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
    v_email, extensions.crypt(p_pin, extensions.gen_salt('bf')), now(),
    '{"provider":"email","providers":["email"]}'::jsonb,
    jsonb_build_object('username', v_username, 'role', p_role),
    false, '', '', '', '', '', '', '', '', now(), now()
  );

  insert into auth.identities (id, user_id, identity_data, provider, provider_id, last_sign_in_at, created_at, updated_at)
  values (
    gen_random_uuid(), v_id,
    jsonb_build_object('sub', v_id::text, 'email', v_email, 'email_verified', true),
    'email', v_id::text, now(), now(), now()
  );

  insert into public.profiles (id, username, role, agent_id, display_name, active)
  values (v_id, v_username, p_role::public.user_role,
          case when p_role = 'agent' then p_agent_id else null end,
          v_display, true);

  return (select to_jsonb(p) from public.profiles p where p.id = v_id);
end;
$$;

revoke all on function public.admin_create_user(text, text, text, uuid, text) from public, anon;
grant execute on function public.admin_create_user(text, text, text, uuid, text) to authenticated;

create or replace function public.admin_reset_pin(
  p_user_id uuid,
  p_new_pin text
) returns void
language plpgsql
security definer
set search_path = public, auth, extensions
as $$
declare
  v_caller uuid := auth.uid();
  v_role text;
  v_username text;
  v_min_pin int;
begin
  if v_caller is null or not exists (
    select 1 from public.profiles
    where id = v_caller and role = 'owner' and active
  ) then
    raise exception 'owner_only';
  end if;

  select role, username into v_role, v_username
  from public.profiles where id = p_user_id;
  if v_role is null then
    raise exception 'user_not_found';
  end if;

  v_min_pin := case when v_role in ('owner', 'manager', 'co_owner') then 6 else 4 end;
  if p_new_pin !~ '^\d+$' or length(p_new_pin) < v_min_pin or length(p_new_pin) > 12 then
    raise exception 'pin_must_be_%_to_12_digits', v_min_pin;
  end if;

  update auth.users
  set encrypted_password = extensions.crypt(p_new_pin, extensions.gen_salt('bf')),
      updated_at = now()
  where id = p_user_id;

  -- A reset also frees the account from a login lockout.
  delete from public.pin_attempts where username = v_username;

  -- OA-3 subset: revoke active sessions for non-self resets (matches 0052:797-798).
  -- Self-reset preserves caller's session until Pack 2 adds own-PIN confirmation.
  if p_user_id is distinct from v_caller then
    delete from auth.sessions where user_id = p_user_id;
  end if;
end;
$$;

revoke all on function public.admin_reset_pin(uuid, text) from public, anon;
grant execute on function public.admin_reset_pin(uuid, text) to authenticated;

-- OA-4: BEFORE UPDATE guard on profiles (sorts AFTER profiles_last_owner).
-- SECURITY INVOKER so current_user distinguishes client sessions from
-- privileged maintenance / SQL Editor sessions.
create or replace function public.guard_profile_columns() returns trigger
language plpgsql
set search_path = public
as $$
declare
  v_agent public.agents%rowtype;
begin
  if current_user not in ('authenticated', 'anon') then
    return new;
  end if;

  if new.username is distinct from old.username then
    raise exception 'profile_username_immutable: username cannot be changed'
      using errcode = 'P0001';
  end if;

  if new.role is distinct from old.role then
    raise exception 'profile_role_immutable: role cannot be changed directly'
      using errcode = 'P0001';
  end if;

  if new.agent_id is distinct from old.agent_id then
    -- Permit ONLY AgentsPage's one-time link of an unlinked agent login
    -- to a non-closed, non-archived agent.
    if old.role = 'agent'
       and old.agent_id is null
       and new.agent_id is not null then
      select * into v_agent from public.agents where id = new.agent_id;
      if v_agent.id is null or v_agent.closed_at is not null or v_agent.archived_at is not null then
        raise exception 'profile_agent_link_immutable: target agent must be open and unarchived'
          using errcode = 'P0001';
      end if;
    else
      raise exception 'profile_agent_link_immutable: agent_id cannot be changed'
        using errcode = 'P0001';
    end if;
  end if;

  return new;
end $$;

revoke all on function public.guard_profile_columns()
  from public, anon, authenticated;

drop trigger if exists zzz_profiles_immutable_columns on public.profiles;
create trigger zzz_profiles_immutable_columns
  before update on public.profiles
  for each row execute function public.guard_profile_columns();

-- =========================================================================
-- 4. OA-5: expenses.source_settlement_id + immutability trigger
-- =========================================================================

alter table public.expenses
  add column if not exists source_settlement_id uuid unique
    references public.agent_settlements (id) on delete restrict;

-- SECURITY INVOKER so client sessions ('authenticated'/'anon') are blocked
-- while finalize_closeout (SECURITY DEFINER) can insert linked rows.
-- Trigger name sorts BEFORE zzz_expenses_change_reason so specific errors fire first.
create or replace function public.guard_settlement_expense() returns trigger
language plpgsql
set search_path = public
as $$
begin
  if current_user not in ('authenticated', 'anon') then
    if tg_op = 'DELETE' then
      return old;
    end if;
    return new;
  end if;

  if tg_op = 'INSERT' then
    if new.source_settlement_id is not null then
      raise exception 'settlement_expense_rpc_only: source_settlement_id can only be set by finalize_closeout'
        using errcode = 'P0001';
    end if;
    return new;
  end if;

  if old.source_settlement_id is not null then
    raise exception 'settlement_expense_immutable: close-out price difference expenses cannot be edited or deleted'
      using errcode = 'P0001';
  end if;

  if tg_op = 'UPDATE' and new.source_settlement_id is not null then
    raise exception 'settlement_expense_rpc_only: source_settlement_id can only be set by finalize_closeout'
      using errcode = 'P0001';
  end if;

  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end $$;

revoke all on function public.guard_settlement_expense()
  from public, anon, authenticated;

drop trigger if exists expenses_guard_settlement on public.expenses;
create trigger expenses_guard_settlement
  before insert or update or delete on public.expenses
  for each row execute function public.guard_settlement_expense();

-- =========================================================================
-- 5. OA-1 (CRITICAL) + OA-5: NULL-safe owner gate (`is distinct from 'owner'`)
--    in hard_delete_agent, initialize_bottle_stock, resolve_bottle_count,
--    and finalize_closeout (exact 4-arg signature preserved + source_settlement_id).
-- =========================================================================

create or replace function public.hard_delete_agent(p_agent uuid) returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if public.app_role() is distinct from 'owner' then
    raise exception 'forbidden: owner only'
      using errcode = '42501';
  end if;
  if not exists (select 1 from agents where id = p_agent) then
    raise exception 'agent_not_found';
  end if;
  if exists (select 1 from agents where id = p_agent and archived_at is not null) then
    return;
  end if;
  if not exists (select 1 from agent_settlements where agent_id = p_agent) then
    raise exception 'not_settled: စာရင်းမပိတ်ရသေးပါ';
  end if;

  perform set_config('wf.agent_archive', 'hard_delete_agent', true);
  update agents
     set archived_at = now(),
         archived_by = auth.uid(),
         active = false
   where id = p_agent;
  perform set_config('wf.agent_archive', '', true);
end $$;

revoke all on function public.hard_delete_agent(uuid) from public, anon;
grant execute on function public.hard_delete_agent(uuid) to authenticated;

create or replace function public.initialize_bottle_stock(
  p_filled integer,
  p_empty  integer,
  p_note   text default null
)
returns table (
  initialized           boolean,
  fleet_total           integer,
  with_agents           integer,
  at_factory            integer,
  last_count_id         uuid,
  last_count_filled     integer,
  last_count_empty      integer,
  last_count_at         timestamptz,
  last_count_status     text,
  last_count_diff       integer,
  open_discrepancy      boolean,
  open_count_id         uuid,
  open_diff             integer,
  counts_stale          boolean,
  since_count_delivered integer,
  since_count_returned  integer,
  paused_holding        jsonb
)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_a0     integer;
  v_total  integer;
  v_reason text;
begin
  if public.app_role() is distinct from 'owner' then
    raise exception 'initialize_bottle_stock: owner_only'
      using errcode = '42501';
  end if;

  if p_filled is null or p_filled < 0 or p_empty is null or p_empty < 0 then
    raise exception 'invalid_count: filled and empty counts must be >= 0'
      using errcode = 'P0001';
  end if;

  if exists (select 1 from public.fleet_events where kind = 'opening') then
    raise exception 'already_initialized: bottle stock opening already exists'
      using errcode = 'P0001';
  end if;

  select coalesce(sum(public.agent_held(a.id)), 0)::integer into v_a0 from public.agents a;
  v_total := p_filled + p_empty + v_a0;
  if v_total <= 0 then
    raise exception 'invalid_opening_qty: total fleet must be positive'
      using errcode = 'P0001';
  end if;

  v_reason := coalesce(nullif(btrim(p_note), ''), 'စတင်သတ်မှတ်ချက်');
  if char_length(v_reason) < 2 then
    v_reason := 'စတင်သတ်မှတ်ချက်';
  end if;

  perform set_config('wf.fleet_internal_write', 'initialize_bottle_stock', true);
  insert into public.fleet_events (kind, qty, agent_id, reason, event_date)
  values ('opening', v_total, null, v_reason, (now() at time zone 'Asia/Yangon')::date);
  perform set_config('wf.fleet_internal_write', '', true);

  insert into public.bottle_counts (filled_count, empty_count)
  values (p_filled, p_empty);

  return query select * from public.bottle_stock_summary();
end $$;

revoke all on function public.initialize_bottle_stock(integer, integer, text) from public, anon;
grant execute on function public.initialize_bottle_stock(integer, integer, text) to authenticated;

create or replace function public.resolve_bottle_count(
  p_count_id uuid,
  p_mode     text,
  p_reason   text default null
)
returns public.bottle_counts
language plpgsql
security definer
set search_path = public
as $$
declare
  v_cnt    public.bottle_counts%rowtype;
  v_reason text := nullif(btrim(coalesce(p_reason, '')), '');
begin
  if public.app_role() is distinct from 'owner' then
    raise exception 'resolve_bottle_count: owner_only'
      using errcode = '42501';
  end if;

  select * into v_cnt
    from public.bottle_counts
   where id = p_count_id
     for update;
  if not found then
    raise exception 'count_not_found' using errcode = 'P0001';
  end if;

  if p_mode = 'recount' then
    if v_cnt.status not in ('open', 'superseded') then
      raise exception 'count_not_resolvable: count is already resolved'
        using errcode = 'P0001';
    end if;
    if not exists (
      select 1 from public.bottle_counts newer
       where newer.id <> v_cnt.id
         and newer.counted_at >= v_cnt.counted_at
         and (newer.diff = 0 or newer.status = 'matched')
    ) then
      raise exception 'recount_not_matched: a newer matched count is required'
        using errcode = 'P0001';
    end if;

    update public.bottle_counts
       set status = 'resolved_recount',
           resolved_by = auth.uid(),
           resolved_at = now(),
           resolution_note = v_reason
     where id = p_count_id
     returning * into v_cnt;

    return v_cnt;
  end if;

  if p_mode = 'writeoff' then
    if v_cnt.status <> 'open' then
      raise exception 'count_not_open: only an open count can be written off'
        using errcode = 'P0001';
    end if;
    if v_cnt.diff >= 0 then
      raise exception 'count_diff_not_negative: writeoff requires diff < 0'
        using errcode = 'P0001';
    end if;
    if v_reason is null or char_length(v_reason) < 2 then
      raise exception 'reason_required: reason must be at least 2 characters'
        using errcode = 'P0001';
    end if;

    perform set_config('wf.fleet_internal_write', 'resolve_bottle_count', true);
    insert into public.fleet_events (kind, qty, agent_id, source_count_id, reason, event_date)
    values ('count_writeoff', v_cnt.diff, null, p_count_id, v_reason, (now() at time zone 'Asia/Yangon')::date);
    perform set_config('wf.fleet_internal_write', '', true);

    update public.bottle_counts
       set status = 'resolved_writeoff',
           resolved_by = auth.uid(),
           resolved_at = now(),
           resolution_note = v_reason
     where id = p_count_id
     returning * into v_cnt;

    return v_cnt;
  end if;

  if p_mode = 'surplus' then
    if v_cnt.status <> 'open' then
      raise exception 'count_not_open: only an open count can be resolved as surplus'
        using errcode = 'P0001';
    end if;
    if v_cnt.diff <= 0 then
      raise exception 'count_diff_not_positive: surplus requires diff > 0'
        using errcode = 'P0001';
    end if;
    if v_reason is null or char_length(v_reason) < 2 then
      raise exception 'reason_required: reason must be at least 2 characters'
        using errcode = 'P0001';
    end if;

    perform set_config('wf.fleet_internal_write', 'resolve_bottle_count', true);
    insert into public.fleet_events (kind, qty, agent_id, source_count_id, reason, event_date)
    values ('count_surplus', v_cnt.diff, null, p_count_id, v_reason, (now() at time zone 'Asia/Yangon')::date);
    perform set_config('wf.fleet_internal_write', '', true);

    update public.bottle_counts
       set status = 'resolved_writeoff',
           resolved_by = auth.uid(),
           resolved_at = now(),
           resolution_note = v_reason
     where id = p_count_id
     returning * into v_cnt;

    return v_cnt;
  end if;

  raise exception 'invalid_resolve_mode: expected recount, writeoff, or surplus'
    using errcode = 'P0001';
end $$;

revoke all on function public.resolve_bottle_count(uuid, text, text) from public, anon;
grant execute on function public.resolve_bottle_count(uuid, text, text) to authenticated;

-- Exact 4-arg signature preserved for 0031:56 and 0034:33 regprocedure lookups!
create or replace function public.finalize_closeout(
  p_agent uuid, p_returned integer, p_current_price integer, p_note text
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_agent        agents%rowtype;
  v_held         integer;
  v_dep_btls     integer;
  v_dep_amt      bigint;
  v_avg          numeric;
  v_missing      integer;
  v_missing_dep  integer;
  v_returned_dep integer;
  v_orig_ret     numeric;
  v_curr_ret     numeric;
  v_rose         boolean;
  v_refund       bigint;
  v_diff         bigint;
  v_kind         text;
  v_forfeit      bigint;
  v_net          numeric;
  v_row          agent_settlements%rowtype;
  v_cat_id       uuid;
  v_today        date := (now() at time zone 'Asia/Yangon')::date;
begin
  if not is_owner_manager() then
    raise exception 'forbidden: owner/manager only';
  end if;
  select * into v_agent from agents where id = p_agent;
  if v_agent.id is null then raise exception 'agent_not_found'; end if;
  if v_agent.closed_at is not null
     or exists (select 1 from agent_settlements where agent_id = p_agent) then
    raise exception 'already_closed: စာရင်းပိတ်ပြီးသားပါ';
  end if;

  v_held := public.agent_held(p_agent);
  select coalesce(sum(bottles), 0), coalesce(sum(amount), 0)
    into v_dep_btls, v_dep_amt
    from agent_deposits where agent_id = p_agent;

  if p_returned is null or p_returned < 0 or p_returned > v_held then
    raise exception 'bad_returned: ပြန်အပ်ဘူး အရေအတွက် မမှန်ပါ';
  end if;
  if agent_outstanding(p_agent) > 0 then
    raise exception 'receivable_open: ရရန်ကျန်ငွေ မရှင်းရသေးပါ';
  end if;
  if p_current_price is null or p_current_price <= 0 then
    raise exception 'bad_price: ယနေ့ ပေါက်ဈေး ထည့်ပါ';
  end if;

  v_missing := greatest(v_held - p_returned, 0);

  if v_missing > 0 and public.app_role() is distinct from 'owner' then
    raise exception 'closeout_missing_owner_only: ပျောက်ဗူးရှိသော စာရင်းပိတ်ခြင်းကို ပိုင်ရှင်သာ လုပ်ဆောင်နိုင်ပါသည်'
      using errcode = 'P0001';
  end if;

  v_avg          := case when v_dep_btls > 0 then v_dep_amt::numeric / v_dep_btls else 0 end;
  v_missing_dep  := least(v_missing, v_dep_btls);
  v_returned_dep := greatest(v_dep_btls - v_missing_dep, 0);
  v_orig_ret     := v_avg * v_returned_dep;
  v_curr_ret     := p_current_price::numeric * v_returned_dep;
  v_rose         := v_curr_ret > v_orig_ret;
  v_refund       := round(case when v_rose then v_curr_ret else v_orig_ret end)::bigint;
  v_diff         := round(abs(v_curr_ret - v_orig_ret))::bigint;
  v_kind         := case when v_diff = 0 then 'none'
                         when v_rose then 'extra_pay' else 'price_drop' end;
  v_forfeit      := v_missing::bigint * p_current_price;
  v_net          := v_refund + v_avg * v_missing_dep - v_forfeit;

  insert into agent_settlements (
    agent_id, settle_date, held_bottles, returned_bottles, missing_bottles,
    current_price, deposit_original, refund_amount, price_diff, price_diff_kind,
    forfeiture_income, net_refund, agent_owes, note, created_by
  ) values (
    p_agent, v_today, v_held, p_returned, v_missing,
    p_current_price, v_dep_amt, v_refund, v_diff, v_kind,
    v_forfeit, greatest(round(v_net), 0)::bigint, greatest(round(-v_net), 0)::bigint,
    p_note, auth.uid()
  ) returning * into v_row;

  if v_missing > 0 then
    perform set_config('wf.fleet_internal_write', 'finalize_closeout', true);
    insert into public.fleet_events (kind, qty, agent_id, reason, event_date)
    values ('closeout_missing', -v_missing, p_agent, 'လုပ်ငန်းပိတ် ပျောက်ဗူး', v_today);
    perform set_config('wf.fleet_internal_write', '', true);
  end if;

  if v_diff > 0 then
    select id into v_cat_id from expense_categories where name = 'ဗူးအပေါင် ဈေးကွာ';
    insert into expenses (
      expense_date, category_id, title, amount, notes, created_by, source_settlement_id
    ) values (
      v_today, v_cat_id,
      v_agent.name || ' — ' || case when v_kind = 'extra_pay'
                                    then 'ဈေးတက်၍ အပိုပြန်ပေး'
                                    else 'ဈေးကျ၍ မူလအပေါင်အပြည့်ပြန်အမ်း' end,
      v_diff,
      'Agent close-out price difference',
      auth.uid(),
      v_row.id
    );
  end if;

  perform set_config('wf.agent_close_write', 'finalize_closeout', true);
  update agents
    set closed_at = now(), closed_by = auth.uid(), active = false
    where id = p_agent;
  perform set_config('wf.agent_close_write', '', true);

  return to_jsonb(v_row);
end $$;

revoke all on function public.finalize_closeout(uuid, integer, integer, text) from public, anon;
grant execute on function public.finalize_closeout(uuid, integer, integer, text) to authenticated;
