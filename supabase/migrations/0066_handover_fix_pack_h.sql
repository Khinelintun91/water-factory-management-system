-- 0066_handover_fix_pack_h.sql — Fix Pack H: Handover page DB fixes (H-A through H-F).
--
-- Scope (owner-approved 2026-12-09; H-B Option 1 confirmed):
--   H-A (H2)       — New RPC public.record_handover(p_employee_id, p_handover_date,
--                    p_received, p_note, p_change_reason default null) returning
--                    public.cash_handovers. SECURITY DEFINER, is_owner_manager() gate.
--                    Computes expected server-side (cash-only: daily_entries.amount_collected
--                    + cash agent_payments.amount, attributed coalesce(received_by, created_by)).
--                    Validates role in ('staff','manager','co_owner') on insert, received >= 0,
--                    note >= 2 chars when received <> expected, change_reason >= 2 chars on update.
--   H-B (H2, Opt1) — Add cash_handovers.change_reason (text), CHECK constraints
--                    expected >= 0 and received >= 0. Keep z_handovers_immutable_columns
--                    at ('created_at','handover_date','employee_id') (preserves suite 32 OA-2).
--                    Add BEFORE INSERT OR UPDATE trigger forcing NEW.received_by := auth.uid()
--                    except inside H-E primary-owner expected re-sync (preserves OLD.received_by).
--   H-C (H3-DB)    — Redefine home_attention_counts() and send_daily_digest():
--                    payments branch of handover expected counts method = 'cash' ONLY.
--                    send_daily_digest() adds daily digital total line, self-handover flag line,
--                    and includes cash_handovers in edit/delete audit counts.
--   H-D (H4, H6)   — Middle+ self-handover custody:
--                    (1) AFTER INSERT/UPDATE/DELETE notification trigger on cash_handovers:
--                        self-handover INSERT -> priority='high' to om_recipients(actor) with
--                        expected/received/diff; shortage/overage -> priority='high' to OM;
--                        UPDATE/DELETE -> notify OM (excluding actor).
--                    (2) BEFORE UPDATE/DELETE guard: blocks self-edit/self-delete when
--                        OLD.employee_id = OLD.received_by AND auth.uid() = OLD.received_by
--                        (raises 'self_handover_locked'); another OM may same-day edit.
--                    (3) handover_delete RLS restricted to primary owner only (app_role() = 'owner').
--                    (4) home_attention_counts().today_events counts cash_handovers edits/deletes
--                        and today's self-handover creations.
--   H-E (H9)       — Primary-owner past-date expected re-sync inside record_handover():
--                    when caller is primary owner, row exists for past created day, live expected
--                    differs from saved expected, and received is unchanged, updates expected +
--                    change_reason while preserving OLD.received_by (guarded via session context).
--   H-F (H8)       — Saved-row role parity across home_attention_counts() and send_daily_digest():
--                    existing saved cash_handovers rows participate in mismatch detection regardless
--                    of the employee's current role; unsaved unhanded rows still exclude owner/agent.

-- =========================================================================
-- H-B: Schema additions & CHECK constraints on cash_handovers
-- =========================================================================
alter table public.cash_handovers
  add column if not exists change_reason text;

do $$
begin
  alter table public.cash_handovers
    add constraint cash_handovers_expected_nonneg check (expected >= 0);
exception when duplicate_object then null;
end $$;

do $$
begin
  alter table public.cash_handovers
    add constraint cash_handovers_received_nonneg check (received >= 0);
exception when duplicate_object then null;
end $$;

-- =========================================================================
-- H-D (RLS): Restrict cash_handovers DELETE to primary owner only
-- =========================================================================
drop policy if exists handover_delete on public.cash_handovers;
create policy handover_delete on public.cash_handovers
  for delete to authenticated
  using (public.app_role() = 'owner');

-- =========================================================================
-- H-B (Option 1) + H-D (Self-lock) + H-E (Guard-context re-sync):
--   Triggers on public.cash_handovers
-- =========================================================================

-- 1) Self-handover edit/delete lock (fires BEFORE receiver rewrite so
--    OLD.received_by is checked cleanly against auth.uid()).
create or replace function public.guard_handover_self_lock() returns trigger
language plpgsql
set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
begin
  if old.employee_id = old.received_by
     and v_uid is not null
     and v_uid = old.received_by then
    -- Permit ONLY the narrow H-E primary-owner expected re-sync path.
    if tg_op = 'UPDATE'
       and public.app_role() = 'owner'
       and current_setting('wf.handover_resync_write', true) = 'record_handover'
       and new.received = old.received
       and new.handover_date = old.handover_date
       and new.employee_id = old.employee_id then
      return new;
    end if;
    raise exception 'self_handover_locked: ကိုယ်တိုင် အပ်/လက်ခံ မှတ်တမ်းကို ကိုယ်တိုင် ပြင်/ဖျက် ၍ မရပါ'
      using errcode = 'P0001';
  end if;

  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end $$;

revoke all on function public.guard_handover_self_lock() from public, anon, authenticated;

drop trigger if exists a_handovers_self_lock on public.cash_handovers;
create trigger a_handovers_self_lock
  before update or delete on public.cash_handovers
  for each row execute function public.guard_handover_self_lock();

-- 2) Force received_by := auth.uid() on INSERT and UPDATE (Option 1),
--    preserving OLD.received_by ONLY during record_handover()'s H-E
--    primary-owner expected re-sync path.
create or replace function public.force_handover_received_by() returns trigger
language plpgsql
set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
begin
  if tg_op = 'UPDATE'
     and public.app_role() = 'owner'
     and current_setting('wf.handover_resync_write', true) = 'record_handover'
     and new.received = old.received
     and new.handover_date = old.handover_date
     and new.employee_id = old.employee_id then
    new.received_by := old.received_by;
    return new;
  end if;

  if v_uid is not null then
    new.received_by := v_uid;
  end if;
  return new;
end $$;

revoke all on function public.force_handover_received_by() from public, anon, authenticated;

drop trigger if exists b_handovers_force_received_by on public.cash_handovers;
create trigger b_handovers_force_received_by
  before insert or update on public.cash_handovers
  for each row execute function public.force_handover_received_by();

-- 3) Dedicated same-day guard for cash_handovers (replaces generic
--    guard_same_day_edit on cash_handovers ONLY to permit the H-E
--    primary-owner expected re-sync path while keeping all other
--    past-day updates/deletes strictly blocked with same_day_only).
create or replace function public.guard_handover_same_day() returns trigger
language plpgsql
set search_path = public
as $$
begin
  if tg_op = 'UPDATE'
     and public.app_role() = 'owner'
     and current_setting('wf.handover_resync_write', true) = 'record_handover'
     and new.received = old.received
     and new.handover_date = old.handover_date
     and new.employee_id = old.employee_id
     and new.received_by is not distinct from old.received_by then
    return new;
  end if;

  if (old.created_at at time zone 'Asia/Yangon')::date
     <> (now() at time zone 'Asia/Yangon')::date then
    raise exception 'same_day_only: records can only be edited or deleted on the day they were created'
      using errcode = 'P0001';
  end if;

  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end $$;

revoke all on function public.guard_handover_same_day() from public, anon, authenticated;

drop trigger if exists handovers_same_day on public.cash_handovers;
create trigger handovers_same_day
  before update or delete on public.cash_handovers
  for each row execute function public.guard_handover_same_day();

-- =========================================================================
-- H-D (Notifications): AFTER INSERT / UPDATE / DELETE on cash_handovers
-- =========================================================================
create or replace function public.notify_on_handover_change() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_actor    uuid := auth.uid();
  v_row      public.cash_handovers%rowtype;
  v_emp_name text;
  v_diff     bigint;
  v_diff_txt text;
  v_title    text;
  v_body     text;
  v_kind     text;
  v_priority text;
  v_recip    uuid;
begin
  if tg_op = 'DELETE' then
    v_row := old;
  else
    v_row := new;
  end if;

  select coalesce(nullif(trim(p.display_name), ''), p.username, '—')
    into v_emp_name
    from public.profiles p
   where p.id = v_row.employee_id;
  v_emp_name := coalesce(v_emp_name, '—');

  if tg_op = 'INSERT' then
    v_diff := new.received - new.expected;
    v_diff_txt := case
      when v_diff = 0 then 'ကိုက်ညီ'
      when v_diff < 0 then 'လို ' || to_char(-v_diff, 'FM999,999,999,999') || ' ကျပ်'
      else 'ပို ' || to_char(v_diff, 'FM999,999,999,999') || ' ကျပ်'
    end;

    -- (a) Self-handover INSERT -> immediate high-priority alert to primary owner & other OMs.
    if new.employee_id = new.received_by then
      v_kind := 'handover_self';
      v_priority := 'high';
      v_title := '⚠ ကိုယ်တိုင် ငွေလွှဲအပ် မှတ်တမ်း';
      v_body := v_emp_name || ' (' || new.handover_date || ') — မျှော်မှန်း '
        || to_char(new.expected, 'FM999,999,999,999') || ' · လက်ခံ '
        || to_char(new.received, 'FM999,999,999,999') || ' · ' || v_diff_txt
        || case when new.note is not null then ' (' || new.note || ')' else '' end;
      for v_recip in select public.om_recipients(v_actor) loop
        perform public.insert_notification(
          v_recip, v_kind, v_title, v_body, '/handover', v_priority,
          'handover_self:' || new.id
        );
      end loop;
    -- (b) Non-self shortage or overage -> high-priority alert to primary owner & other OMs.
    elsif v_diff <> 0 then
      v_kind := 'handover_diff';
      v_priority := 'high';
      v_title := case when v_diff < 0
        then '⚠ ငွေလွှဲအပ် လိုငွေ တွေ့ရှိ'
        else '⚠ ငွေလွှဲအပ် ပိုငွေ တွေ့ရှိ'
      end;
      v_body := v_emp_name || ' (' || new.handover_date || ') — မျှော်မှန်း '
        || to_char(new.expected, 'FM999,999,999,999') || ' · လက်ခံ '
        || to_char(new.received, 'FM999,999,999,999') || ' · ' || v_diff_txt
        || case when new.note is not null then ' (' || new.note || ')' else '' end;
      for v_recip in select public.om_recipients(v_actor) loop
        perform public.insert_notification(
          v_recip, v_kind, v_title, v_body, '/handover', v_priority,
          'handover_diff:' || new.id
        );
      end loop;
    end if;

    return new;
  elsif tg_op = 'UPDATE' then
    v_diff := new.received - new.expected;
    v_diff_txt := case
      when v_diff = 0 then 'ကိုက်ညီ'
      when v_diff < 0 then 'လို ' || to_char(-v_diff, 'FM999,999,999,999') || ' ကျပ်'
      else 'ပို ' || to_char(v_diff, 'FM999,999,999,999') || ' ကျပ်'
    end;
    v_kind := 'handover_edit';
    v_priority := case
      when old.employee_id = old.received_by or v_diff <> 0 then 'high'
      else 'normal'
    end;
    v_title := case
      when old.employee_id = old.received_by then '⚠ ကိုယ်တိုင် ငွေလွှဲအပ် ပြင်ဆင်မှု'
      when new.received = old.received and new.expected <> old.expected then 'ငွေလွှဲအပ် မျှော်မှန်းငွေ ပြန်ညှိမှု'
      else 'ငွေလွှဲအပ် မှတ်တမ်း ပြင်ဆင်မှု'
    end;
    v_body := v_emp_name || ' (' || new.handover_date || ') — မျှော်မှန်း '
      || to_char(old.expected, 'FM999,999,999,999') || ' → '
      || to_char(new.expected, 'FM999,999,999,999') || ' · လက်ခံ '
      || to_char(old.received, 'FM999,999,999,999') || ' → '
      || to_char(new.received, 'FM999,999,999,999') || ' · ' || v_diff_txt
      || case when new.change_reason is not null then ' — ' || new.change_reason else '' end;

    for v_recip in select public.om_recipients(v_actor) loop
      perform public.insert_notification(
        v_recip, v_kind, v_title, v_body, '/handover', v_priority,
        'handover_edit:' || new.id || ':' || extract(epoch from now())::bigint
      );
    end loop;
    return new;
  else
    -- DELETE
    v_kind := 'handover_delete';
    v_priority := 'high';
    v_title := '⚠ ငွေလွှဲအပ် မှတ်တမ်း ဖျက်သိမ်းမှု';
    v_body := v_emp_name || ' (' || old.handover_date || ') — မျှော်မှန်း '
      || to_char(old.expected, 'FM999,999,999,999') || ' · လက်ခံ '
      || to_char(old.received, 'FM999,999,999,999') || ' ကျပ် ဖျက်သိမ်းခဲ့သည်';
    for v_recip in select public.om_recipients(v_actor) loop
      perform public.insert_notification(
        v_recip, v_kind, v_title, v_body, '/handover', v_priority,
        'handover_delete:' || old.id
      );
    end loop;
    return old;
  end if;
end $$;

revoke all on function public.notify_on_handover_change() from public, anon, authenticated;

drop trigger if exists handovers_notify on public.cash_handovers;
create trigger handovers_notify
  after insert or update or delete on public.cash_handovers
  for each row execute function public.notify_on_handover_change();

-- =========================================================================
-- H-A + H-E: public.record_handover(...) RPC
-- =========================================================================
create or replace function public.record_handover(
  p_employee_id   uuid,
  p_handover_date date,
  p_received      bigint,
  p_note          text default null,
  p_change_reason text default null
) returns public.cash_handovers
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid         uuid := auth.uid();
  v_today       date := (now() at time zone 'Asia/Yangon')::date;
  v_emp         public.profiles%rowtype;
  v_existing    public.cash_handovers%rowtype;
  v_expected    bigint := 0;
  v_note        text := nullif(btrim(coalesce(p_note, '')), '');
  v_reason      text := nullif(btrim(coalesce(p_change_reason, '')), '');
  v_saved       public.cash_handovers%rowtype;
  v_is_past     boolean;
begin
  if not public.is_owner_manager() then
    raise exception 'forbidden: owner or manager only'
      using errcode = '42501';
  end if;

  if p_handover_date is null then
    raise exception 'invalid_date: ရက်စွဲ ထည့်ပါ'
      using errcode = 'P0001';
  end if;

  if p_received is null or p_received < 0 then
    raise exception 'invalid_received: လက်ခံရငွေ ၀ နှင့်အထက် ဖြစ်ရပါမည်'
      using errcode = 'P0001';
  end if;

  select * into v_emp from public.profiles where id = p_employee_id;
  if v_emp.id is null then
    raise exception 'invalid_employee: ဝန်ထမ်း မတွေ့ပါ'
      using errcode = 'P0001';
  end if;

  select *
    into v_existing
    from public.cash_handovers
   where handover_date = p_handover_date
     and employee_id = p_employee_id
   for update;

  -- On INSERT, enforce settleable employee roles only (H-A / H-F).
  if v_existing.id is null
     and v_emp.role not in ('staff', 'manager', 'co_owner') then
    raise exception 'invalid_employee_role: ဤအကောင့်အတွက် ငွေလွှဲအပ် မှတ်တမ်း မထည့်နိုင်ပါ'
      using errcode = 'P0001';
  end if;

  -- Canonical server-side physical-cash expected (H-A + H-C):
  --   daily_entries.amount_collected (always physical cash)
  -- + agent_payments.amount WHERE method = 'cash' ONLY
  -- attributed to coalesce(received_by, created_by) = p_employee_id.
  select
    coalesce((
      select sum(e.amount_collected)::bigint
        from public.daily_entries e
       where e.entry_date = p_handover_date
         and e.amount_collected > 0
         and coalesce(e.received_by, e.created_by) = p_employee_id
    ), 0)
    + coalesce((
      select sum(p.amount)::bigint
        from public.agent_payments p
       where p.payment_date = p_handover_date
         and p.amount > 0
         and coalesce(nullif(lower(btrim(p.method)), ''), 'cash') = 'cash'
         and coalesce(p.received_by, p.created_by) = p_employee_id
    ), 0)
    into v_expected;

  if v_existing.id is not null then
    -- UPDATE path: change_reason (>= 2 chars) always required (H-A / H-E).
    if v_reason is null or length(v_reason) < 2 then
      raise exception 'change_reason_required: ပြင်ဆင်ရသည့် အကြောင်းပြချက် (အနည်းဆုံး ၂ လုံး) ထည့်ပါ'
        using errcode = 'P0001';
    end if;

    v_is_past := (v_existing.created_at at time zone 'Asia/Yangon')::date <> v_today;

    -- H-E: Primary-owner past-date expected re-sync when live expected drifted
    -- and received is unchanged (preserves OLD.received_by via guard context).
    if v_is_past
       and public.app_role() = 'owner'
       and v_existing.expected is distinct from v_expected
       and p_received = v_existing.received then
      perform set_config('wf.handover_resync_write', 'record_handover', true);
      begin
        update public.cash_handovers
           set expected = v_expected,
               change_reason = v_reason,
               note = coalesce(v_note, note)
         where id = v_existing.id
        returning * into v_saved;
      exception when others then
        perform set_config('wf.handover_resync_write', '', true);
        raise;
      end;
      perform set_config('wf.handover_resync_write', '', true);
      return v_saved;
    end if;

    -- Normal same-day UPDATE (or rejected by guard_handover_same_day if past):
    if p_received <> v_expected and (v_note is null or length(v_note) < 2) then
      raise exception 'note_required: ငွေပမာဏ ကွာဟနေသဖြင့် မှတ်ချက် (အနည်းဆုံး ၂ လုံး) ထည့်ပါ'
        using errcode = 'P0001';
    end if;

    update public.cash_handovers
       set expected = v_expected,
           received = p_received,
           note = v_note,
           change_reason = v_reason,
           received_by = v_uid
     where id = v_existing.id
    returning * into v_saved;
    return v_saved;
  end if;

  -- INSERT path: note (>= 2 chars) required whenever received <> expected.
  if p_received <> v_expected and (v_note is null or length(v_note) < 2) then
    raise exception 'note_required: ငွေပမာဏ ကွာဟနေသဖြင့် မှတ်ချက် (အနည်းဆုံး ၂ လုံး) ထည့်ပါ'
      using errcode = 'P0001';
  end if;

  insert into public.cash_handovers (
    handover_date, employee_id, expected, received, note, received_by
  )
  values (
    p_handover_date, p_employee_id, v_expected, p_received, v_note, v_uid
  )
  returning * into v_saved;

  return v_saved;
end $$;

revoke all on function public.record_handover(uuid, date, bigint, text, text) from public, anon;
grant execute on function public.record_handover(uuid, date, bigint, text, text) to authenticated;

-- =========================================================================
-- H-C + H-D + H-F: Redefine public.home_attention_counts()
--   - payments in exp_cash filtered to method = 'cash' ONLY (H-C / H3)
--   - saved handover rows count in mismatch regardless of current role (H-F / H8)
--   - today_events adds cash_handovers audit updates/deletes + today's self-handovers (H-D)
--   - total_receivable (closed excluded from 0065) & FIFO overdue60 (0062) unchanged
-- =========================================================================
create or replace function public.home_attention_counts()
returns table (
  unhanded_count   integer,
  open_disputes    integer,
  today_events     integer,
  total_receivable bigint,
  overdue60_amount bigint
)
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_today            date := (now() at time zone 'Asia/Yangon')::date;
  v_cutoff           date := v_today - 60;
  v_day_start        timestamptz := (v_today::timestamp at time zone 'Asia/Yangon');
  v_day_end          timestamptz := ((v_today + 1)::timestamp at time zone 'Asia/Yangon');
  v_unhanded         integer := 0;
  v_open_disputes    integer := 0;
  v_today_events     integer := 0;
  v_total_receivable bigint  := 0;
  v_overdue60_amount bigint  := 0;
begin
  if not public.is_owner_manager() then
    raise exception 'home_attention_counts: not allowed'
      using errcode = '42501';
  end if;

  -- 1. Unhanded / mismatched physical-cash handovers today (Asia/Yangon).
  with rec_cash as (
    select x.holder_id, sum(x.amt)::bigint as exp_cash
      from (
        select coalesce(e.received_by, e.created_by) as holder_id,
               e.amount_collected::bigint as amt
          from public.daily_entries e
         where e.entry_date = v_today
           and e.amount_collected > 0
        union all
        select coalesce(p.received_by, p.created_by) as holder_id,
               p.amount::bigint as amt
          from public.agent_payments p
         where p.payment_date = v_today
           and p.amount > 0
           and coalesce(nullif(lower(btrim(p.method)), ''), 'cash') = 'cash'
      ) x
     where x.holder_id is not null
     group by x.holder_id
  ),
  ho as (
    select h.employee_id, h.received
      from public.cash_handovers h
     where h.handover_date = v_today
  ),
  joined as (
    select coalesce(rc.holder_id, ho.employee_id) as emp_id,
           coalesce(rc.exp_cash, 0)::bigint as exp_cash,
           ho.received as rec_cash
      from rec_cash rc
      full outer join ho on ho.employee_id = rc.holder_id
  )
  select count(*)::integer
    into v_unhanded
    from joined j
    join public.profiles pr on pr.id = j.emp_id
   where (
           j.rec_cash is null
           and j.exp_cash > 0
           and pr.role in ('staff', 'manager', 'co_owner')
         )
      or (
           j.rec_cash is not null
           and j.rec_cash <> j.exp_cash
         );

  -- 2. Open agent disputes.
  select count(*)::integer
    into v_open_disputes
    from public.disputes d
   where d.status = 'open';

  -- 3. Today's (Yangon) audit events (0062/0065 indexed bounds + H-D handover
  --    edits/deletes and today's self-handover creations).
  select
    coalesce((
      select count(*)::integer
        from public.audit_log a
       where a.created_at >= v_day_start
         and a.created_at <  v_day_end
         and (
           (a.table_name in ('daily_entries', 'agent_payments', 'expenses', 'cash_handovers')
            and a.action in ('update', 'delete'))
           or (a.table_name = 'month_locks' and a.action = 'delete')
           or (a.table_name = 'write_offs'  and a.action in ('insert', 'update', 'delete'))
         )
    ), 0)
    + coalesce((
      select count(*)::integer
        from public.cash_handovers h
       where h.created_at >= v_day_start
         and h.created_at <  v_day_end
         and h.employee_id = h.received_by
    ), 0)
    into v_today_events;

  -- 4 & 5. Open-agent total_receivable (0065 G1) and FIFO-aged overdue60_amount (0062 D1).
  with ent as (
    select e.agent_id,
           sum(e.delivered_qty::bigint * e.unit_price - e.amount_collected)::bigint as ent_bal,
           coalesce(
             sum(e.delivered_qty::bigint * e.unit_price - e.amount_collected)
               filter (where e.entry_date < v_cutoff),
             0
           )::bigint as old_bal,
           coalesce(
             sum(greatest(0::bigint, e.amount_collected::bigint - e.delivered_qty::bigint * e.unit_price))
               filter (where e.entry_date >= v_cutoff),
             0
           )::bigint as recent_overpay
      from public.daily_entries e
     where e.agent_id is not null
     group by e.agent_id
  ),
  pay as (
    select p.agent_id,
           sum(p.amount)::bigint as pay_sum
      from public.agent_payments p
     where p.agent_id is not null
     group by p.agent_id
  ),
  wo as (
    select w.agent_id,
           sum(w.amount)::bigint as wo_sum
      from public.write_offs w
     where w.agent_id is not null
     group by w.agent_id
  ),
  dmg as (
    select d.agent_id,
           sum(d.total)::bigint as dmg_sum,
           coalesce(
             sum(d.total) filter (where d.charge_date < v_cutoff),
             0
           )::bigint as old_dmg
      from public.agent_damage_charges d
     where d.agent_id is not null
     group by d.agent_id
  ),
  per_agent as (
    select a.id,
           (
             coalesce(ent.ent_bal, 0)
             - coalesce(pay.pay_sum, 0)
             - coalesce(wo.wo_sum, 0)
             + coalesce(dmg.dmg_sum, 0)
           )::bigint as outstanding,
           (
             coalesce(ent.old_bal, 0)
             + coalesce(dmg.old_dmg, 0)
           )::bigint as old_charges,
           (
             coalesce(pay.pay_sum, 0)
             + coalesce(wo.wo_sum, 0)
             + coalesce(ent.recent_overpay, 0)
           )::bigint as fifo_credits
      from public.agents a
      left join ent on ent.agent_id = a.id
      left join pay on pay.agent_id = a.id
      left join wo  on wo.agent_id  = a.id
      left join dmg on dmg.agent_id = a.id
     where a.closed_at is null
  )
  select coalesce(sum(pa.outstanding), 0)::bigint,
         coalesce(
           sum(
             least(
               greatest(pa.outstanding, 0::bigint),
               greatest(pa.old_charges - pa.fifo_credits, 0::bigint)
             )
           ),
           0
         )::bigint
    into v_total_receivable, v_overdue60_amount
    from per_agent pa;

  return query
  select
    v_unhanded,
    v_open_disputes,
    v_today_events,
    v_total_receivable,
    v_overdue60_amount;
end $$;

revoke all on function public.home_attention_counts() from public, anon;
grant execute on function public.home_attention_counts() to authenticated;

-- =========================================================================
-- H-C + H-F: Redefine public.send_daily_digest()
--   - Cash-only expected for handover mismatches (H-C / H3)
--   - Daily digital reconciliation line (KBZPay/WavePay/Bank) when > 0 (H-C / H3)
--   - Self-handover flag line when any exist today (H-C / H4)
--   - Edit/delete counts include cash_handovers (H-C / H6)
--   - Saved-row role parity preserved (H-F / H8)
--   - EXECUTE remains revoked from authenticated (suite 31 pin)
-- =========================================================================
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
  v_digital_cash   bigint;
  v_cash           bigint;
  v_exp            bigint;
  v_outstanding    bigint;
  v_rec_line       text;
  v_standalone_cnt int;
  v_standalone_sum bigint;
  v_edit_cnt       int;
  v_del_cnt        int;
  v_mismatch_line  text;
  v_self_line      text;
  v_body           text;
  v_recip          uuid;
begin
  select coalesce(sum(delivered_qty), 0),
         coalesce(sum(amount), 0),
         coalesce(sum(amount_collected), 0)
    into v_bottles, v_charges, v_entry_cash
    from public.daily_entries
   where entry_date = v_today;

  select coalesce(sum(amount), 0),
         coalesce(sum(amount) filter (
           where coalesce(nullif(lower(btrim(method)), ''), 'cash') <> 'cash'
         ), 0)
    into v_pay_cash, v_digital_cash
    from public.agent_payments
   where payment_date = v_today;

  v_cash := v_entry_cash + v_pay_cash;

  select coalesce(sum(amount), 0)
    into v_exp
    from public.expenses
   where expense_date = v_today;

  -- Exact sum of agent_outstanding() over all agents (includes - write_offs
  -- and + agent_damage_charges, matching migration 0042).
  select
    coalesce((select sum(e.delivered_qty::bigint * e.unit_price - e.amount_collected)
                from public.daily_entries e
                join public.agents a on a.id = e.agent_id), 0)
    - coalesce((select sum(p.amount)
                  from public.agent_payments p
                  join public.agents a on a.id = p.agent_id), 0)
    - coalesce((select sum(w.amount)
                  from public.write_offs w
                  join public.agents a on a.id = w.agent_id), 0)
    + coalesce((select sum(d.total)
                  from public.agent_damage_charges d
                  join public.agents a on a.id = d.agent_id), 0)
    into v_outstanding;

  -- Per-receiver physical cash totals today (received_by, fallback created_by;
  -- cash-only for agent_payments per H3).
  with rec_cash as (
    select holder_id, sum(amt)::bigint as total_cash
      from (
        select coalesce(received_by, created_by) as holder_id,
               amount_collected as amt
          from public.daily_entries
         where entry_date = v_today
           and amount_collected > 0
        union all
        select coalesce(received_by, created_by) as holder_id,
               amount as amt
          from public.agent_payments
         where payment_date = v_today
           and amount > 0
           and coalesce(nullif(lower(btrim(method)), ''), 'cash') = 'cash'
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
    join public.profiles pr on pr.id = rc.holder_id;

  -- Standalone payments today (not spawned from a delivery entry).
  select count(*), coalesce(sum(amount), 0)
    into v_standalone_cnt, v_standalone_sum
    from public.agent_payments
   where payment_date = v_today
     and source_entry_id is null;

  -- Same-day edits and deletes today on core money & handover tables (audit_log).
  select count(*) filter (where action = 'update'),
         count(*) filter (where action = 'delete')
    into v_edit_cnt, v_del_cnt
    from public.audit_log
   where (created_at at time zone 'Asia/Yangon')::date = v_today
     and table_name in ('daily_entries', 'agent_payments', 'expenses', 'cash_handovers')
     and action in ('update', 'delete');

  -- Physical-cash handover mismatches today (H-C cash-only + H-F saved-row parity):
  with rec_cash as (
    select holder_id, sum(amt)::bigint as exp_cash
      from (
        select coalesce(received_by, created_by) as holder_id,
               amount_collected as amt
          from public.daily_entries
         where entry_date = v_today
           and amount_collected > 0
        union all
        select coalesce(received_by, created_by) as holder_id,
               amount as amt
          from public.agent_payments
         where payment_date = v_today
           and amount > 0
           and coalesce(nullif(lower(btrim(method)), ''), 'cash') = 'cash'
      ) x
     where holder_id is not null
     group by holder_id
  ),
  ho as (
    select employee_id, received
      from public.cash_handovers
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
    join public.profiles pr on pr.id = j.emp_id
   where (
           j.rec_cash is null
           and j.exp_cash > 0
           and pr.role in ('staff', 'manager', 'co_owner')
         )
      or (j.rec_cash is not null and j.rec_cash <> j.exp_cash);

  -- Self-handover flag today (H-C / H4 Middle+):
  select string_agg(
           coalesce(nullif(trim(pr.display_name), ''), pr.username)
           || ' (' || to_char(h.received, 'FM999,999,999,999') || ')',
           ', '
           order by coalesce(nullif(trim(pr.display_name), ''), pr.username)
         )
    into v_self_line
    from public.cash_handovers h
    join public.profiles pr on pr.id = h.employee_id
   where h.handover_date = v_today
     and h.employee_id = h.received_by;

  v_body :=
    'ဒီနေ့ ရေ ' || v_bottles || ' ဗူး ပို့ပြီး, ကျသင့်ငွေ '
    || to_char(v_charges, 'FM999,999,999,999') || ' ကျပ်, လက်ခံရငွေ '
    || to_char(v_cash, 'FM999,999,999,999') || ' ကျပ်, ကုန်ကျစရိတ် '
    || to_char(v_exp, 'FM999,999,999,999') || ' ကျပ်, ကြွေးကျန် စုစုပေါင်း '
    || to_char(v_outstanding, 'FM999,999,999,999') || ' ကျပ်';

  if v_digital_cash > 0 then
    v_body := v_body
      || ' | ဒစ်ဂျစ်တယ် (ဘဏ်/KPay/Wave): '
      || to_char(v_digital_cash, 'FM999,999,999,999') || ' ကျပ်';
  end if;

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

  if v_self_line is not null then
    v_body := v_body || ' | ကိုယ်တိုင် အပ်/လက်ခံ: ' || v_self_line;
  end if;

  for v_recip in select public.om_recipients(null) loop
    if exists (select 1 from public.notify_prefs
               where user_id = v_recip and alert_digest = false) then
      continue;
    end if;
    if exists (select 1 from public.notifications
               where user_id = v_recip and tag = 'digest-' || v_today) then
      continue;
    end if;
    perform public.insert_notification(v_recip, 'digest', 'နေ့စဉ် အကျဉ်းချုပ်',
      v_body, '/', 'normal', 'digest-' || v_today);
  end loop;
end $$;

revoke all on function public.send_daily_digest() from public, anon, authenticated;
