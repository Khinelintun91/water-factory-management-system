-- 0065_agents_fix_pack_g.sql — Fix Pack G: Agents pages DB fixes (G1–G8).
--
-- Applies on top of 0001–0064. Do NOT modify earlier migrations.
--
-- Summary:
--   G1 (A1)       — Advance credit at closeout: add agent_settlements.credit_refund
--                   (bigint not null default 0); finalize_closeout() adds credit
--                   (-outstanding when agent_outstanding < 0) into net_refund and
--                   records it distinctly in credit_refund. Also exclude closed
--                   agents (closed_at IS NOT NULL) from home_attention_counts()
--                   total_receivable so settled credit never lingers as ghost debt.
--   G2 (A2, A17)  — finalize_closeout() clamps effective held to greatest(v_held, 0)
--                   so over-returned agents (held < 0) close cleanly at returned=0,
--                   missing=0 without deadlock. Fixes ဘူး -> ဗူး in bad_returned.
--   G3 (A10a)     — finalize_closeout() requires p_current_price > 0 ONLY when
--                   deposit bottle count > 0; with zero deposit bottles, price 0
--                   is accepted and no missing-bottle charge logic applies.
--   G4 (A5, A14)  — New atomic RPC public.create_agent_full(...) (SECURITY DEFINER,
--                   OM gate; primary owner required for account link): creates
--                   agents (trimmed code, non-blank name, case-insensitive unique
--                   code), optional agent_contacts (loose 7–15 digit phone sanity),
--                   optional opening agent_deposits (server-computed amount), and
--                   optional one-time profile link in ONE transaction.
--   G5 (A6)       — DB lifecycle guards:
--                   (a) agent_deposits & write_offs BEFORE INSERT/UPDATE reject
--                       closed/archived agents;
--                   (b) agents BEFORE UPDATE blocks changing active, default_unit_price,
--                       deposit_per_bottle, credit_limit, name, code on closed or
--                       archived rows outside closeout/archive RPCs;
--                   (c) CHECK constraints default_unit_price >= 0,
--                       deposit_per_bottle >= 0, credit_limit >= 0 on agents;
--                   (d) agent_deposits BEFORE INSERT/UPDATE recomputes
--                       amount := bottles * price_per_bottle server-side.
--   G6 (A7)       — New RPC public.agent_card_basics() returning (agent_id, tier)
--                   for all agents (is_staff_plus() gate, fixed 20M/10M/black
--                   thresholds, closed -> black, NO money amounts exposed).
--   G7 (A12)      — entries_before_write() allows bottle-only empty returns
--                   (delivered_qty = 0, returned_qty > 0, amount_collected = 0)
--                   for paused (inactive, non-closed, non-archived) agents while
--                   keeping deliveries and money entries blocked.
--   G8 (A11)      — agent_detail_stats() adds write_offs_total and damage_total
--                   (keeping all existing fields and caller gate identical).

-- =========================================================================
-- G1 schema: agent_settlements.credit_refund
-- =========================================================================

alter table public.agent_settlements
  add column if not exists credit_refund bigint not null default 0;

-- =========================================================================
-- G1 + G2 + G3: finalize_closeout(uuid, integer, integer, text)
--   Exact 4-arg signature preserved for 0031/0034 regprocedure lookups.
-- =========================================================================

create or replace function public.finalize_closeout(
  p_agent uuid, p_returned integer, p_current_price integer, p_note text
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_agent         agents%rowtype;
  v_held          integer;
  v_eff_held      integer;
  v_out           bigint;
  v_credit_refund bigint := 0;
  v_dep_btls      integer;
  v_dep_amt       bigint;
  v_price         integer;
  v_avg           numeric := 0;
  v_missing       integer := 0;
  v_missing_dep   integer := 0;
  v_returned_dep  integer := 0;
  v_orig_ret      numeric := 0;
  v_curr_ret      numeric := 0;
  v_rose          boolean := false;
  v_refund        bigint := 0;
  v_diff          bigint := 0;
  v_kind          text := 'none';
  v_forfeit       bigint := 0;
  v_net           numeric := 0;
  v_row           agent_settlements%rowtype;
  v_cat_id        uuid;
  v_today         date := (now() at time zone 'Asia/Yangon')::date;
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

  -- G2: clamp effective held to >= 0 so over-returned agents (held < 0) close
  -- cleanly with returned = 0, missing = 0 instead of deadlocking.
  v_held     := public.agent_held(p_agent);
  v_eff_held := greatest(v_held, 0);

  select coalesce(sum(bottles), 0), coalesce(sum(amount), 0)
    into v_dep_btls, v_dep_amt
    from agent_deposits where agent_id = p_agent;

  if p_returned is null or p_returned < 0 or p_returned > v_eff_held then
    raise exception 'bad_returned: ပြန်အပ်ဗူး အရေအတွက် မမှန်ပါ';
  end if;

  -- G1: block positive receivable; carry negative balance (advance credit)
  -- forward as a distinct credit_refund component added to net_refund.
  v_out := public.agent_outstanding(p_agent);
  if v_out > 0 then
    raise exception 'receivable_open: ရရန်ကျန်ငွေ မရှင်းရသေးပါ';
  end if;
  v_credit_refund := case when v_out < 0 then -v_out else 0::bigint end;

  -- G3: p_current_price > 0 required ONLY when deposit bottle count > 0.
  if v_dep_btls > 0 then
    if p_current_price is null or p_current_price <= 0 then
      raise exception 'bad_price: ယနေ့ ပေါက်ဈေး ထည့်ပါ';
    end if;
    v_price := p_current_price;
  else
    if p_current_price is null or p_current_price < 0 then
      raise exception 'bad_price: ယနေ့ ပေါက်ဈေး ထည့်ပါ';
    end if;
    v_price := p_current_price;
  end if;

  v_missing := greatest(v_eff_held - p_returned, 0);

  if v_missing > 0 and public.app_role() is distinct from 'owner' then
    raise exception 'closeout_missing_owner_only: ပျောက်ဗူးရှိသော စာရင်းပိတ်ခြင်းကို ပိုင်ရှင်သာ လုပ်ဆောင်နိုင်ပါသည်'
      using errcode = 'P0001';
  end if;

  if v_dep_btls > 0 then
    v_avg          := v_dep_amt::numeric / v_dep_btls;
    v_missing_dep  := least(v_missing, v_dep_btls);
    v_returned_dep := greatest(v_dep_btls - v_missing_dep, 0);
    v_orig_ret     := v_avg * v_returned_dep;
    v_curr_ret     := v_price::numeric * v_returned_dep;
    v_rose         := v_curr_ret > v_orig_ret;
    v_refund       := round(case when v_rose then v_curr_ret else v_orig_ret end)::bigint;
    v_diff         := round(abs(v_curr_ret - v_orig_ret))::bigint;
    v_kind         := case when v_diff = 0 then 'none'
                           when v_rose then 'extra_pay' else 'price_drop' end;
    v_forfeit      := v_missing::bigint * v_price;
    v_net          := v_refund + v_avg * v_missing_dep - v_forfeit + v_credit_refund;
  else
    -- Zero deposit bottles: no deposit refund or missing-bottle charge logic.
    v_refund  := 0;
    v_diff    := 0;
    v_kind    := 'none';
    v_forfeit := 0;
    v_net     := v_credit_refund;
  end if;

  insert into agent_settlements (
    agent_id, settle_date, held_bottles, returned_bottles, missing_bottles,
    current_price, deposit_original, refund_amount, price_diff, price_diff_kind,
    forfeiture_income, credit_refund, net_refund, agent_owes, note, created_by
  ) values (
    p_agent, v_today, v_eff_held, p_returned, v_missing,
    v_price, v_dep_amt, v_refund, v_diff, v_kind,
    v_forfeit, v_credit_refund,
    greatest(round(v_net), 0)::bigint, greatest(round(-v_net), 0)::bigint,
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

-- =========================================================================
-- G1: home_attention_counts() — exclude closed agents from total_receivable
--   Preserves every other field, signature, gate, and 0062 FIFO logic verbatim.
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

  -- 1. Unhanded / mismatched cash handovers today (Asia/Yangon).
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
   where pr.role in ('staff', 'manager', 'co_owner')
     and (
       (j.rec_cash is null and j.exp_cash > 0)
       or (j.rec_cash is not null and j.rec_cash <> j.exp_cash)
     );

  -- 2. Open agent disputes.
  select count(*)::integer
    into v_open_disputes
    from public.disputes d
   where d.status = 'open';

  -- 3. Today's (Yangon) audit events matching /history?filter=today-events.
  select count(*)::integer
    into v_today_events
    from public.audit_log a
   where a.created_at >= v_day_start
     and a.created_at <  v_day_end
     and (
       (a.table_name in ('daily_entries', 'agent_payments', 'expenses')
        and a.action in ('update', 'delete'))
       or (a.table_name = 'month_locks' and a.action = 'delete')
       or (a.table_name = 'write_offs'  and a.action in ('insert', 'update', 'delete'))
     );

  -- 4 & 5. Open-agent total_receivable (closed agents excluded per G1 so
  --        settled advance credits never leave ghost negative receivable)
  --        AND FIFO-aged overdue60_amount (unchanged from 0062).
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
-- G5 (A6): DB lifecycle & money-integrity guards on agents, agent_deposits,
--          and write_offs
-- =========================================================================

-- G5(c): non-negative CHECK constraints on agents pricing/limit columns
--        (NOT VALID for live-apply safety; strictly checked on all future writes).
alter table public.agents
  drop constraint if exists agents_default_unit_price_nonneg,
  drop constraint if exists agents_deposit_per_bottle_nonneg,
  drop constraint if exists agents_credit_limit_nonneg;

alter table public.agents
  add constraint agents_default_unit_price_nonneg check (default_unit_price >= 0) not valid,
  add constraint agents_deposit_per_bottle_nonneg check (deposit_per_bottle >= 0) not valid,
  add constraint agents_credit_limit_nonneg       check (credit_limit >= 0) not valid;

-- G5(b): extend guard_agent_close_columns() so closed/archived agents cannot
--        have business fields (active, default_unit_price, deposit_per_bottle,
--        credit_limit, name, code) modified outside closeout/archive RPCs.
create or replace function public.guard_agent_close_columns()
returns trigger
language plpgsql
set search_path = public
as $$
declare
  v_close_owner   name;
  v_archive_owner name;
  v_in_archive    boolean := false;
begin
  -- Preserve 0031 closed_at / closed_by lock verbatim.
  if new.closed_at is distinct from old.closed_at
     or new.closed_by is distinct from old.closed_by then
    select pg_get_userbyid(p.proowner) into v_close_owner
      from pg_proc p
     where p.oid = 'public.finalize_closeout(uuid,integer,integer,text)'::regprocedure;

    if current_user is distinct from v_close_owner
       or current_setting('wf.agent_close_write', true) is distinct from 'finalize_closeout' then
      raise exception 'close_columns_locked: closed_at and closed_by change only inside finalize_closeout';
    end if;
  end if;

  -- G5(b): once closed or archived, core business fields are locked against
  -- direct edits (hard_delete_agent archiving an already-closed agent is allowed).
  if old.closed_at is not null or old.archived_at is not null then
    if new.active is distinct from old.active
       or new.default_unit_price is distinct from old.default_unit_price
       or new.deposit_per_bottle is distinct from old.deposit_per_bottle
       or new.credit_limit is distinct from old.credit_limit
       or new.name is distinct from old.name
       or new.code is distinct from old.code then
      select pg_get_userbyid(p.proowner) into v_archive_owner
        from pg_proc p
       where p.oid = 'public.hard_delete_agent(uuid)'::regprocedure;
      v_in_archive := (
        current_user is not distinct from v_archive_owner
        and current_setting('wf.agent_archive', true) = 'hard_delete_agent'
      );
      if not v_in_archive then
        raise exception 'agent_closed: cannot modify a closed or archived agent'
          using errcode = 'P0001';
      end if;
    end if;
  end if;

  return new;
end $$;

revoke all on function public.guard_agent_close_columns() from public, anon;
grant execute on function public.guard_agent_close_columns() to authenticated;

-- G5(a) + G5(d): agent_deposits BEFORE INSERT/UPDATE rejects closed/archived
--                agents AND recomputes amount := bottles * price_per_bottle.
create or replace function public.deposits_before_write() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_agent public.agents%rowtype;
begin
  if new.agent_id is null then
    if tg_op = 'INSERT' then
      raise exception 'agent_required: agent_id cannot be null on insert'
        using errcode = 'P0001';
    end if;
  else
    select * into v_agent from public.agents where id = new.agent_id;
    if v_agent.id is null then
      raise exception 'agent_not_found' using errcode = 'P0001';
    end if;
    if v_agent.closed_at is not null then
      raise exception 'agent_closed: cannot record deposit for a closed agent'
        using errcode = 'P0001';
    end if;
    if v_agent.archived_at is not null then
      raise exception 'agent_archived: cannot record deposit for an archived agent'
        using errcode = 'P0001';
    end if;
  end if;

  -- G5(d): always compute amount server-side (client value ignored).
  new.amount := new.bottles::bigint * new.price_per_bottle;
  return new;
end $$;

revoke all on function public.deposits_before_write() from public, anon, authenticated;

drop trigger if exists deposits_before_write_trg on public.agent_deposits;
create trigger deposits_before_write_trg
  before insert or update on public.agent_deposits
  for each row execute function public.deposits_before_write();

-- G5(a): write_offs BEFORE INSERT/UPDATE rejects closed/archived agents.
create or replace function public.writeoffs_before_write() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_agent public.agents%rowtype;
begin
  if new.agent_id is null then
    if tg_op = 'INSERT' then
      raise exception 'agent_required: agent_id cannot be null on insert'
        using errcode = 'P0001';
    end if;
  else
    select * into v_agent from public.agents where id = new.agent_id;
    if v_agent.id is null then
      raise exception 'agent_not_found' using errcode = 'P0001';
    end if;
    if v_agent.closed_at is not null then
      raise exception 'agent_closed: cannot record write-off for a closed agent'
        using errcode = 'P0001';
    end if;
    if v_agent.archived_at is not null then
      raise exception 'agent_archived: cannot record write-off for an archived agent'
        using errcode = 'P0001';
    end if;
  end if;

  return new;
end $$;

revoke all on function public.writeoffs_before_write() from public, anon, authenticated;

drop trigger if exists writeoffs_before_write_trg on public.write_offs;
create trigger writeoffs_before_write_trg
  before insert or update on public.write_offs
  for each row execute function public.writeoffs_before_write();

-- =========================================================================
-- G4 (A5 + A14): Atomic create_agent_full(...) RPC
--   OM gate (primary owner required when p_link_profile_id is supplied).
--   Any validation or write failure rolls back the entire transaction.
-- =========================================================================

create or replace function public.create_agent_full(
  p_name               text,
  p_code               text    default null,
  p_phone              text    default null,
  p_address            text    default null,
  p_notes              text    default null,
  p_deposit_bottles    integer default 0,
  p_deposit_price      integer default 0,
  p_credit_limit       bigint  default 0,
  p_unit_price         integer default 0,
  p_link_profile_id    uuid    default null,
  p_init_deposit_price integer default null
) returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_name        text := btrim(coalesce(p_name, ''));
  v_code        text := nullif(btrim(coalesce(p_code, '')), '');
  v_phone       text := nullif(btrim(coalesce(p_phone, '')), '');
  v_address     text := nullif(btrim(coalesce(p_address, '')), '');
  v_notes       text := nullif(btrim(coalesce(p_notes, '')), '');
  v_dep_bottles integer := coalesce(p_deposit_bottles, 0);
  v_dep_price   integer := coalesce(p_deposit_price, 0);
  v_init_price  integer := coalesce(p_init_deposit_price, p_deposit_price, 0);
  v_credit      bigint  := coalesce(p_credit_limit, 0);
  v_unit_price  integer := coalesce(p_unit_price, 0);
  v_digits      integer;
  v_prof        public.profiles%rowtype;
  v_new_id      uuid;
begin
  if not public.is_owner_manager() then
    raise exception 'forbidden: owner/manager only'
      using errcode = '42501';
  end if;

  if p_link_profile_id is not null and public.app_role() is distinct from 'owner' then
    raise exception 'owner_only: only primary owner can link a login account'
      using errcode = '42501';
  end if;

  if v_name = '' then
    raise exception 'invalid_name: ကိုယ်စားလှယ် အမည် ထည့်ပါ'
      using errcode = 'P0001';
  end if;

  if v_code is not null and exists (
    select 1 from public.agents a
     where a.code is not null
       and lower(btrim(a.code)) = lower(v_code)
  ) then
    raise exception 'duplicate_code: ဒီကုဒ်ကို အခြား ကိုယ်စားလှယ်တွင် သုံးပြီးသား ဖြစ်ပါသည်'
      using errcode = 'P0001';
  end if;

  if v_phone is not null then
    if v_phone !~ '^[0-9+\- ]+$' then
      raise exception 'invalid_phone: ဖုန်းနံပါတ်တွင် ဂဏန်းနှင့် + - သာ ပါဝင်ရပါမည်'
        using errcode = 'P0001';
    end if;
    v_digits := char_length(regexp_replace(v_phone, '[^0-9]', '', 'g'));
    if v_digits < 7 or v_digits > 15 then
      raise exception 'invalid_phone: ဖုန်းနံပါတ်သည် ဂဏန်း ၇ လုံးမှ ၁၅ လုံးအတွင်း ဖြစ်ရပါမည်'
        using errcode = 'P0001';
    end if;
  end if;

  if v_dep_bottles < 0 or v_dep_price < 0 or v_init_price < 0 or v_credit < 0 or v_unit_price < 0 then
    raise exception 'invalid_amount: ပမာဏများသည် 0 ထက် မနည်းရပါ'
      using errcode = 'P0001';
  end if;

  if p_link_profile_id is not null then
    select * into v_prof from public.profiles where id = p_link_profile_id;
    if v_prof.id is null or v_prof.role <> 'agent' or v_prof.agent_id is not null then
      raise exception 'invalid_link_profile: မချိတ်ဆက်ရသေးသော ကိုယ်စားလှယ် အကောင့်ကိုသာ ရွေးချယ်နိုင်ပါသည်'
        using errcode = 'P0001';
    end if;
  end if;

  insert into public.agents (
    name, code, address, deposit_per_bottle, default_unit_price, credit_limit, notes
  ) values (
    v_name, v_code, v_address, v_dep_price, v_unit_price, v_credit, v_notes
  )
  returning id into v_new_id;

  if v_phone is not null then
    insert into public.agent_contacts (agent_id, phone)
    values (v_new_id, v_phone);
  end if;

  if v_dep_bottles > 0 then
    insert into public.agent_deposits (
      agent_id, deposit_date, bottles, price_per_bottle, amount, note, created_by
    ) values (
      v_new_id,
      (now() at time zone 'Asia/Yangon')::date,
      v_dep_bottles,
      v_init_price,
      v_dep_bottles::bigint * v_init_price,
      'အစအပေါင်',
      auth.uid()
    );
  end if;

  if p_link_profile_id is not null then
    update public.profiles
       set agent_id = v_new_id
     where id = p_link_profile_id;
  end if;

  return v_new_id;
end $$;

revoke all on function public.create_agent_full(
  text, text, text, text, text, integer, integer, bigint, integer, uuid, integer
) from public, anon;
grant execute on function public.create_agent_full(
  text, text, text, text, text, integer, integer, bigint, integer, uuid, integer
) to authenticated;

-- =========================================================================
-- G6 (A7): agent_card_basics() — staff-safe card tiers (NO money amounts)
-- =========================================================================

create or replace function public.agent_card_basics()
returns table(agent_id uuid, tier text)
language plpgsql
stable
security definer
set search_path = public
as $$
begin
  if not public.is_staff_plus() then
    raise exception 'forbidden: staff or management role required'
      using errcode = '42501';
  end if;

  return query
  with sales as (
    select e.agent_id,
           coalesce(sum(e.amount), 0)::bigint as total
      from public.daily_entries e
     where e.agent_id is not null
     group by e.agent_id
  )
  select a.id as agent_id,
         case
           when a.closed_at is not null then 'black'
           when coalesce(s.total, 0) >= 20000000 then 'gold'
           when coalesce(s.total, 0) >= 10000000 then 'white'
           else 'black'
         end as tier
    from public.agents a
    left join sales s on s.agent_id = a.id;
end $$;

revoke all on function public.agent_card_basics() from public, anon;
grant execute on function public.agent_card_basics() to authenticated;

-- =========================================================================
-- G7 (A12): entries_before_write() — allow bottle-only returns for paused
--           (inactive, non-closed, non-archived) agents; preserve 0063 verbatim.
-- =========================================================================

create or replace function public.entries_before_write() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_agent       agents%rowtype;
  v_held        integer;
  v_dep_bottles integer;
  v_visit_cash  bigint;
  v_due         bigint;
  v_old_due     bigint := 0;
begin
  -- Row invariant (0049): a visit must record either delivered bottles or
  -- returned empties (both zero is invalid).
  if coalesce(new.delivered_qty, 0) <= 0 and coalesce(new.returned_qty, 0) <= 0 then
    raise exception 'invalid_entry_qty: delivered_qty or returned_qty must be positive'
      using errcode = 'P0001';
  end if;

  -- UPDATE immutability guards (0049 + 0051 + 0059 + 0063 client_request_id).
  if tg_op = 'UPDATE' then
    if old.delivered_qty = 0 and new.delivered_qty > 0 then
      raise exception 'entry_type_immutable: bottle-only entry cannot be changed to a delivery'
        using errcode = 'P0001';
    end if;
    if old.delivered_qty > 0 and new.delivered_qty = 0 then
      raise exception 'entry_type_immutable: delivery entry cannot be changed to bottle-only'
        using errcode = 'P0001';
    end if;
    if new.unit_price is distinct from old.unit_price then
      raise exception 'unit_price_immutable: unit_price cannot be changed on update'
        using errcode = 'P0001';
    end if;
    if new.entry_date is distinct from old.entry_date then
      raise exception 'entry_date_immutable: entry_date cannot be changed on update'
        using errcode = 'P0001';
    end if;
    if new.created_at is distinct from old.created_at then
      raise exception 'created_at_immutable: created_at cannot be changed on update'
        using errcode = 'P0001';
    end if;
    if new.created_by is distinct from old.created_by then
      raise exception 'created_by_immutable: created_by cannot be changed on update'
        using errcode = 'P0001';
    end if;
    if new.client_request_id is distinct from old.client_request_id then
      raise exception 'client_request_id_immutable: client_request_id cannot be changed on update'
        using errcode = 'P0001';
    end if;
  end if;

  -- Bottle-only rows must never carry money.
  if new.delivered_qty = 0 then
    new.amount := 0;
    if coalesce(new.amount_collected, 0) <> 0 then
      raise exception 'bottle_only_no_cash: bottle-only entries cannot carry cash'
        using errcode = 'P0001';
    end if;
  end if;

  -- Item 3 (0051 M6): new entries must always reference an agent.
  if new.agent_id is null then
    if tg_op = 'INSERT' then
      raise exception 'agent_required: agent_id cannot be null on insert'
        using errcode = 'P0001';
    end if;
    new.amount := new.delivered_qty::bigint * new.unit_price;
    return new;
  end if;

  select * into v_agent from agents where id = new.agent_id;
  if v_agent.id is null then
    raise exception 'agent_not_found';
  end if;
  if v_agent.closed_at is not null then
    raise exception 'agent_closed: this agent has been closed out';
  end if;
  if v_agent.archived_at is not null then
    raise exception 'agent_archived: this agent has been archived';
  end if;
  if tg_op = 'INSERT' and not v_agent.active then
    -- G7 (A12): allow bottle-only empty returns (delivered=0, returned>0,
    -- cash=0) for paused agents; deliveries / money entries stay blocked.
    if not (
      coalesce(new.delivered_qty, 0) = 0
      and coalesce(new.returned_qty, 0) > 0
      and coalesce(new.amount_collected, 0) = 0
    ) then
      raise exception 'agent_inactive: cannot record entry for an inactive agent'
        using errcode = 'P0001';
    end if;
  end if;

  if tg_op = 'INSERT' then
    new.unit_price := v_agent.default_unit_price;
  end if;
  new.amount := new.delivered_qty::bigint * new.unit_price;

  -- Bottle-only returns only decrease held bottles and add zero debt, so
  -- deposit_limit and credit_limit apply strictly to delivery rows.
  if new.delivered_qty > 0 then
    v_held := public.agent_held(new.agent_id);
    if tg_op = 'UPDATE' then
      v_held := v_held - (old.delivered_qty - old.returned_qty);
    end if;
    v_held := v_held + (new.delivered_qty - new.returned_qty);

    if v_agent.deposit_per_bottle > 0 then
      select coalesce(sum(bottles), 0) into v_dep_bottles
        from agent_deposits where agent_id = new.agent_id;
      if v_held > v_dep_bottles then
        raise exception 'deposit_limit: exceeds deposit bottles by % — top-up % MMK needed',
          v_held - v_dep_bottles,
          (v_held - v_dep_bottles) * v_agent.deposit_per_bottle;
      end if;
    end if;

    -- M6 (0063): credit_limit uses the visit's total cash when supplied by
    -- create_entry_with_payment (via app.visit_total_cash), else falls back
    -- to new.amount_collected (direct inserts & edit_daily_entry updates).
    if auth.uid() is not null and not is_owner_manager() and v_agent.credit_limit > 0 then
      v_visit_cash := coalesce(
        nullif(current_setting('app.visit_total_cash', true), '')::bigint,
        new.amount_collected
      );
      v_due := new.delivered_qty::bigint * new.unit_price - v_visit_cash;
      if tg_op = 'UPDATE' then
        v_old_due := old.delivered_qty::bigint * old.unit_price - old.amount_collected;
      end if;
      if agent_outstanding(new.agent_id) - v_old_due + v_due > v_agent.credit_limit then
        raise exception 'credit_limit: agent debt would exceed the credit limit';
      end if;
    end if;
  end if;

  return new;
end $$;

revoke all on function public.entries_before_write() from public, anon, authenticated;

-- =========================================================================
-- G8 (A11): agent_detail_stats(uuid) — add write_offs_total and damage_total
--           preserving all existing keys and caller gate identically.
-- =========================================================================

create or replace function public.agent_detail_stats(p_agent uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
begin
  if not (
    public.is_owner_manager()
    or (p_agent is not null and p_agent is not distinct from public.app_agent_id())
  ) then
    raise exception 'agent_detail_stats: not allowed'
      using errcode = '42501';
  end if;

  return jsonb_build_object(
    'held', public.agent_held(p_agent)
  ) || (
    select jsonb_build_object(
      'sales', coalesce(sum(amount), 0),
      'collectedEntries', coalesce(sum(amount_collected), 0)
    )
    from public.daily_entries
    where agent_id = p_agent
  ) || (
    select jsonb_build_object(
      'paymentsTotal', coalesce(sum(amount), 0)
    )
    from public.agent_payments
    where agent_id = p_agent
  ) || (
    select jsonb_build_object(
      'depBottles', coalesce(sum(bottles), 0),
      'depAmount', coalesce(sum(amount), 0)
    )
    from public.agent_deposits
    where agent_id = p_agent
  ) || (
    select jsonb_build_object(
      'write_offs_total', coalesce(sum(amount), 0)
    )
    from public.write_offs
    where agent_id = p_agent
  ) || (
    select jsonb_build_object(
      'damage_total', coalesce(sum(total), 0)
    )
    from public.agent_damage_charges
    where agent_id = p_agent
  );
end;
$$;

revoke all on function public.agent_detail_stats(uuid) from public, anon;
grant execute on function public.agent_detail_stats(uuid) to authenticated;
