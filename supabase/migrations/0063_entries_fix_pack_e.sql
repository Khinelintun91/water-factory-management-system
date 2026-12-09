-- 0063_entries_fix_pack_e.sql — Home Fix Pack E: Entries page DB fixes (M1–M8).
--
-- Applies on top of 0001–0062. Do NOT modify earlier migrations.
--
-- Summary:
--   M1 (E18)  — Rewrite public.agent_held_totals() set-based (single-pass
--               GROUP BY CTEs matching 0060 bottle_stock_summary & 0053
--               canonical agent_held(), eliminating per-agent scalar loops).
--               Exact same signature and is_staff_plus() gate as 0053.
--   M2 (E10b) — Offline replay idempotency: add daily_entries.client_request_id
--               uuid + UNIQUE partial index, and extend create_entry_with_payment()
--               with trailing p_client_request_id uuid default null.
--   M3 (E4)   — New RPC public.entry_edit_context(p_entry_id uuid) returning
--               (linked_payments_sum, agent_balance) for same-day editable rows
--               authorized under Rule A (raises 42501 otherwise).
--   M4 (E10a) — New RPC public.check_recent_duplicate_any(...) checking the
--               15-minute duplicate window across ALL staff (no amounts/id).
--   M5 (E5)   — New atomic RPC public.delete_daily_entry(p_entry_id, p_reason)
--               enforcing Rule A + same-day + month-lock + reason >= 2 chars
--               and stamping change_reason + deleting in one transaction.
--   M6 (E17)  — Account for visit total cash in credit_limit: create_entry_with_payment
--               sets app.visit_total_cash before inserting daily_entries, and
--               entries_before_write() evaluates projected debt against it.
--   M7 (E15)  — zzz_entries_change_reason DELETE requires trimmed length >= 2
--               (aligning direct DELETE with UI/RPC; notes-only UPDATE stays).
--   M8 (E19)  — Add daily_entries_date_created_desc_idx
--               (entry_date desc, created_at desc, id desc) matching EntriesPage.

-- =========================================================================
-- M8 (E19): Descending (entry_date, created_at, id) index for EntriesPage
-- =========================================================================

create index if not exists daily_entries_date_created_desc_idx
  on public.daily_entries (entry_date desc, created_at desc, id desc);

-- =========================================================================
-- M2 (E10b) schema: daily_entries.client_request_id + unique partial index
-- =========================================================================

alter table public.daily_entries
  add column if not exists client_request_id uuid;

create unique index if not exists daily_entries_client_request_id_uidx
  on public.daily_entries (client_request_id)
  where client_request_id is not null;

-- =========================================================================
-- M1 (E18): Set-based rewrite of public.agent_held_totals()
-- =========================================================================

create or replace function public.agent_held_totals()
returns table(agent_id uuid, held bigint)
language plpgsql
stable
security definer
set search_path = public
as $$
begin
  if not public.is_staff_plus() then
    raise exception 'forbidden';
  end if;

  -- Single-pass set-based equivalent of public.agent_held(a.id) (0053):
  --   SUM(daily_entries.delivered_qty - returned_qty)
  --   - SUM(agent_damage_charges.qty WHERE destroys_bottle)
  --   - SUM(agent_settlements.returned_bottles + missing_bottles)
  --   - SUM(-fleet_events.qty WHERE kind = 'agent_loss_waived')
  return query
  with ent as (
    select e.agent_id,
           sum(e.delivered_qty - e.returned_qty)::bigint as net_qty
      from public.daily_entries e
     where e.agent_id is not null
     group by e.agent_id
  ),
  dmg as (
    select dc.agent_id,
           sum(dc.qty)::bigint as destroyed_qty
      from public.agent_damage_charges dc
     where dc.agent_id is not null
       and dc.destroys_bottle
     group by dc.agent_id
  ),
  stl as (
    select s.agent_id,
           sum(s.returned_bottles + s.missing_bottles)::bigint as settled_qty
      from public.agent_settlements s
     where s.agent_id is not null
     group by s.agent_id
  ),
  waiv as (
    select fe.agent_id,
           sum(-fe.qty)::bigint as waived_qty
      from public.fleet_events fe
     where fe.agent_id is not null
       and fe.kind = 'agent_loss_waived'
     group by fe.agent_id
  )
  select a.id as agent_id,
         (
           coalesce(ent.net_qty, 0)
           - coalesce(dmg.destroyed_qty, 0)
           - coalesce(stl.settled_qty, 0)
           - coalesce(waiv.waived_qty, 0)
         )::bigint as held
    from public.agents a
    left join ent  on ent.agent_id  = a.id
    left join dmg  on dmg.agent_id  = a.id
    left join stl  on stl.agent_id  = a.id
    left join waiv on waiv.agent_id = a.id;
end $$;

revoke all on function public.agent_held_totals() from public, anon;
grant execute on function public.agent_held_totals() to authenticated;

-- =========================================================================
-- M6 (E17): entries_before_write() accounts for app.visit_total_cash
--           (preserves 0059 verbatim + client_request_id immutability)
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
  if tg_op = 'INSERT' and not v_agent.active then
    raise exception 'agent_inactive: cannot record entry for an inactive agent'
      using errcode = 'P0001';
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
-- M2 (E10b) + M6 (E17): Idempotent & credit-limit-aware create_entry_with_payment()
--   Drop the 8-arg signature from 0054 so 7/8/9-arg calls resolve uniquely
--   to the single 9-arg function with trailing defaults.
-- =========================================================================

drop function if exists public.create_entry_with_payment(
  uuid, integer, integer, bigint, bigint, uuid, text, date
);

create or replace function public.create_entry_with_payment(
  p_agent_id          uuid,
  p_delivered_qty     integer,
  p_returned_qty      integer,
  p_unit_price        bigint,
  p_total_cash        bigint,
  p_received_by       uuid default null,
  p_notes             text default null,
  p_entry_date        date default null,
  p_client_request_id uuid default null
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid             uuid := auth.uid();
  v_existing        public.daily_entries%rowtype;
  v_agent           public.agents%rowtype;
  v_entry_date      date := coalesce(p_entry_date, (now() at time zone 'Asia/Yangon')::date);
  v_unit_price      bigint;
  v_charge_today    bigint := 0;
  v_out_before      bigint := 0;
  v_paid_today      bigint := 0;
  v_paid_old        bigint := 0;
  v_overpay         bigint := 0;
  v_entry_id        uuid;
  v_new_outstanding bigint := 0;
  v_notes           text := nullif(btrim(coalesce(p_notes, '')), '');
begin
  if v_uid is null or not public.is_staff_plus() then
    raise exception 'forbidden: staff or management role required'
      using errcode = '42501';
  end if;

  -- M2: Idempotent replay check by client_request_id before writing anything.
  if p_client_request_id is not null then
    select * into v_existing
      from public.daily_entries
     where client_request_id = p_client_request_id;
    if v_existing.id is not null then
      if not (public.is_owner_manager() or v_existing.created_by = v_uid) then
        raise exception 'forbidden: client_request_id belongs to another user'
          using errcode = '42501';
      end if;
      select coalesce(sum(case when kind = 'old_debt' then amount else 0 end), 0)::bigint,
             coalesce(sum(case when kind = 'regular'  then amount else 0 end), 0)::bigint
        into v_paid_old, v_overpay
        from public.agent_payments
       where source_entry_id = v_existing.id;
      v_new_outstanding := case when v_existing.agent_id is not null
                                then public.agent_outstanding(v_existing.agent_id)
                                else 0::bigint end;
      return jsonb_build_object(
        'entry_id',        v_existing.id,
        'charge_today',    v_existing.amount,
        'paid_today',      v_existing.amount_collected,
        'paid_old_debt',   v_paid_old,
        'overpayment',     v_overpay,
        'new_outstanding', v_new_outstanding
      );
    end if;
  end if;

  if coalesce(p_delivered_qty, 0) > 0 and (p_total_cash is null or p_total_cash < 0) then
    raise exception 'invalid_cash: total cash cannot be negative'
      using errcode = 'P0001';
  end if;

  if p_agent_id is not null then
    select * into v_agent from public.agents where id = p_agent_id;
  end if;

  -- p_unit_price is intentionally ignored for real agents: entries_before_write()
  -- unconditionally snapshots agents.default_unit_price server-side on INSERT.
  v_unit_price := coalesce(v_agent.default_unit_price, p_unit_price, 0);

  if coalesce(p_delivered_qty, 0) = 0 then
    -- Bottle-only mode: pass p_total_cash through so entries_before_write
    -- rejects non-zero cash with bottle_only_no_cash.
    v_charge_today := 0;
    v_paid_today   := coalesce(p_total_cash, 0);
    v_paid_old     := 0;
    v_overpay      := 0;
  else
    v_charge_today := p_delivered_qty::bigint * v_unit_price;
    v_out_before   := case when v_agent.id is not null
                           then public.agent_outstanding(p_agent_id)
                           else 0::bigint end;
    v_paid_today   := least(p_total_cash, greatest(v_charge_today, 0::bigint));
    v_paid_old     := least(p_total_cash - v_paid_today, greatest(v_out_before, 0::bigint));
    v_overpay      := p_total_cash - v_paid_today - v_paid_old;
  end if;

  -- Suppress separate per-row agent receipts while inserting; OM notices
  -- fire normally via existing triggers and ONE unified agent receipt is
  -- sent below after all rows succeed.
  perform set_config('wf.unified_entry_receipt', '1', true);

  -- M6: expose visit total cash to entries_before_write()'s credit_limit check.
  if coalesce(p_delivered_qty, 0) > 0 then
    perform set_config('app.visit_total_cash', p_total_cash::text, true);
  else
    perform set_config('app.visit_total_cash', '', true);
  end if;

  begin
    insert into public.daily_entries (
      entry_date, agent_id, agent_name,
      delivered_qty, returned_qty, amount_collected,
      received_by, notes, created_by, client_request_id
    ) values (
      v_entry_date, p_agent_id, v_agent.name,
      coalesce(p_delivered_qty, 0), coalesce(p_returned_qty, 0), v_paid_today,
      p_received_by, v_notes, v_uid, p_client_request_id
    )
    returning id into v_entry_id;
  exception when unique_violation then
    perform set_config('app.visit_total_cash', '', true);
    perform set_config('wf.unified_entry_receipt', '', true);
    if p_client_request_id is not null then
      select * into v_existing
        from public.daily_entries
       where client_request_id = p_client_request_id;
      if v_existing.id is not null then
        if not (public.is_owner_manager() or v_existing.created_by = v_uid) then
          raise exception 'forbidden: client_request_id belongs to another user'
            using errcode = '42501';
        end if;
        select coalesce(sum(case when kind = 'old_debt' then amount else 0 end), 0)::bigint,
               coalesce(sum(case when kind = 'regular'  then amount else 0 end), 0)::bigint
          into v_paid_old, v_overpay
          from public.agent_payments
         where source_entry_id = v_existing.id;
        v_new_outstanding := case when v_existing.agent_id is not null
                                  then public.agent_outstanding(v_existing.agent_id)
                                  else 0::bigint end;
        return jsonb_build_object(
          'entry_id',        v_existing.id,
          'charge_today',    v_existing.amount,
          'paid_today',      v_existing.amount_collected,
          'paid_old_debt',   v_paid_old,
          'overpayment',     v_overpay,
          'new_outstanding', v_new_outstanding
        );
      end if;
    end if;
    raise;
  end;

  perform set_config('app.visit_total_cash', '', true);

  if v_paid_old > 0 then
    insert into public.agent_payments (
      payment_date, agent_id, agent_name, amount, method, kind,
      notes, created_by, received_by, source_entry_id
    ) values (
      v_entry_date, p_agent_id, v_agent.name, v_paid_old, 'cash', 'old_debt',
      'ရေပို့မှတ်တမ်းနှင့်အတူ ပေးချေသည်',
      v_uid, p_received_by, v_entry_id
    );
  end if;

  if v_overpay > 0 then
    insert into public.agent_payments (
      payment_date, agent_id, agent_name, amount, method, kind,
      notes, created_by, received_by, source_entry_id
    ) values (
      v_entry_date, p_agent_id, v_agent.name, v_overpay, 'cash', 'regular',
      'ရေပို့မှတ်တမ်းနှင့်အတူ ပိုပေးငွေ',
      v_uid, p_received_by, v_entry_id
    );
  end if;

  perform set_config('wf.unified_entry_receipt', '', true);

  v_new_outstanding := public.agent_outstanding(p_agent_id);

  perform public.send_entry_agent_receipt(
    p_agent_id, v_uid, v_entry_id, v_entry_date,
    coalesce(p_delivered_qty, 0), coalesce(p_returned_qty, 0),
    v_charge_today, coalesce(p_total_cash, 0),
    v_paid_today, v_paid_old, v_overpay,
    v_new_outstanding, p_received_by, false
  );

  return jsonb_build_object(
    'entry_id',        v_entry_id,
    'charge_today',    v_charge_today,
    'paid_today',      v_paid_today,
    'paid_old_debt',   v_paid_old,
    'overpayment',     v_overpay,
    'new_outstanding', v_new_outstanding
  );
end $$;

revoke all on function public.create_entry_with_payment(
  uuid, integer, integer, bigint, bigint, uuid, text, date, uuid
) from public, anon;
grant execute on function public.create_entry_with_payment(
  uuid, integer, integer, bigint, bigint, uuid, text, date, uuid
) to authenticated;

-- =========================================================================
-- M3 (E4): entry_edit_context(p_entry_id) — safe linked-cash + balance read
-- =========================================================================

create or replace function public.entry_edit_context(p_entry_id uuid)
returns table(linked_payments_sum bigint, agent_balance bigint)
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_uid         uuid := auth.uid();
  v_entry       public.daily_entries%rowtype;
  v_entry_month date;
  v_linked_sum  bigint := 0;
  v_balance     bigint := 0;
begin
  if v_uid is null or not public.is_staff_plus() then
    raise exception 'forbidden: staff or management role required'
      using errcode = '42501';
  end if;

  select * into v_entry
    from public.daily_entries
   where id = p_entry_id;
  if v_entry.id is null then
    raise exception 'forbidden: entry not found'
      using errcode = '42501';
  end if;

  -- Rule A (0045): OM may edit any row; staff only their own created_by row.
  if not (public.is_owner_manager() or v_entry.created_by = v_uid) then
    raise exception 'forbidden: staff may edit only their own entries'
      using errcode = '42501';
  end if;

  -- Same-day guard (SPEC rule 4): ALL roles, Owner included.
  if (v_entry.created_at at time zone 'Asia/Yangon')::date
     <> (now() at time zone 'Asia/Yangon')::date then
    raise exception 'forbidden: same_day_only'
      using errcode = '42501';
  end if;

  -- Month lock (SPEC rule 6): ALL roles, Owner included.
  v_entry_month := date_trunc('month', v_entry.entry_date)::date;
  if exists (select 1 from public.month_locks where month = v_entry_month) then
    raise exception 'forbidden: month_locked'
      using errcode = '42501';
  end if;

  select coalesce(sum(p.amount), 0)::bigint
    into v_linked_sum
    from public.agent_payments p
   where p.source_entry_id = v_entry.id;

  if v_entry.agent_id is not null then
    v_balance := public.agent_outstanding(v_entry.agent_id)::bigint;
  end if;

  return query select v_linked_sum, v_balance;
end $$;

revoke all on function public.entry_edit_context(uuid) from public, anon;
grant execute on function public.entry_edit_context(uuid) to authenticated;

-- =========================================================================
-- M4 (E10a): check_recent_duplicate_any(...) — cross-staff 15-min check
-- =========================================================================

create or replace function public.check_recent_duplicate_any(
  p_agent_id   uuid,
  p_entry_date date,
  p_delivered  integer,
  p_returned   integer
)
returns table(found boolean, created_at timestamptz, creator_display text)
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_uid        uuid := auth.uid();
  v_created_at timestamptz;
  v_created_by uuid;
begin
  if v_uid is null or not public.is_staff_plus() then
    raise exception 'forbidden: staff or management role required'
      using errcode = '42501';
  end if;

  select e.created_at, e.created_by
    into v_created_at, v_created_by
    from public.daily_entries e
   where e.agent_id = p_agent_id
     and e.entry_date = p_entry_date
     and e.delivered_qty = p_delivered
     and e.returned_qty = p_returned
     and e.created_at >= now() - interval '15 minutes'
     and e.created_at <= now() + interval '1 minute'
   order by e.created_at desc
   limit 1;

  if v_created_at is not null then
    return query
    select true,
           v_created_at,
           coalesce(public.profile_display_label(v_created_by), '—');
  else
    return query
    select false, null::timestamptz, null::text;
  end if;
end $$;

revoke all on function public.check_recent_duplicate_any(uuid, date, integer, integer) from public, anon;
grant execute on function public.check_recent_duplicate_any(uuid, date, integer, integer) to authenticated;

-- =========================================================================
-- M5 (E5): Atomic delete_daily_entry(p_entry_id, p_reason)
-- =========================================================================

create or replace function public.delete_daily_entry(
  p_entry_id uuid,
  p_reason   text
) returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid         uuid := auth.uid();
  v_entry       public.daily_entries%rowtype;
  v_entry_month date;
  v_reason      text := btrim(coalesce(p_reason, ''));
begin
  if v_uid is null or not public.is_staff_plus() then
    raise exception 'forbidden: staff or management role required'
      using errcode = '42501';
  end if;

  select * into v_entry
    from public.daily_entries
   where id = p_entry_id
     for update;
  if v_entry.id is null then
    raise exception 'entry_not_found'
      using errcode = 'P0001';
  end if;

  -- Rule A (0045): OM may delete any row; staff only their own created_by row.
  if not (public.is_owner_manager() or v_entry.created_by = v_uid) then
    raise exception 'forbidden: staff may delete only their own entries'
      using errcode = '42501';
  end if;

  -- Same-day guard (SPEC rule 4): ALL roles, Owner included.
  if (v_entry.created_at at time zone 'Asia/Yangon')::date
     <> (now() at time zone 'Asia/Yangon')::date then
    raise exception 'same_day_only: records can only be edited or deleted on the day they were created'
      using errcode = 'P0001';
  end if;

  -- Month lock (SPEC rule 6): ALL roles, Owner included.
  v_entry_month := date_trunc('month', v_entry.entry_date)::date;
  if exists (select 1 from public.month_locks where month = v_entry_month) then
    raise exception 'month_locked: % is locked', v_entry_month
      using errcode = 'P0001';
  end if;

  if char_length(v_reason) < 2 then
    raise exception 'change_reason_required: change reason must be at least 2 characters'
      using errcode = 'P0001';
  end if;

  -- Stamp reason and delete in ONE transaction. notify_on_entry_change()
  -- skips the stamp-only UPDATE (0054) and emits the DELETE notice with
  -- old.change_reason populated; FK ON DELETE CASCADE removes linked payments.
  update public.daily_entries
     set change_reason = v_reason
   where id = v_entry.id;

  delete from public.daily_entries
   where id = v_entry.id;
end $$;

revoke all on function public.delete_daily_entry(uuid, text) from public, anon;
grant execute on function public.delete_daily_entry(uuid, text) to authenticated;

-- =========================================================================
-- M7 (E15): zzz_entries_change_reason DELETE requires trimmed length >= 2
--           (notes-only UPDATE exemption from 0055 stays intact)
-- =========================================================================

create or replace function public.guard_entry_change_reason() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_changed boolean := false;
begin
  if tg_op = 'DELETE' then
    if char_length(btrim(coalesce(old.change_reason, ''))) < 2 then
      raise exception 'change_reason_required: change reason must be at least 2 characters before delete'
        using errcode = 'P0001';
    end if;
    return old;
  end if;

  v_changed :=
       new.delivered_qty    is distinct from old.delivered_qty
    or new.returned_qty     is distinct from old.returned_qty
    or new.amount_collected is distinct from old.amount_collected
    or new.received_by      is distinct from old.received_by
    or new.entry_date       is distinct from old.entry_date
    or new.agent_id         is distinct from old.agent_id;

  if v_changed and btrim(coalesce(new.change_reason, '')) = '' then
    raise exception 'change_reason_required: change reason is required when editing business fields'
      using errcode = 'P0001';
  end if;

  return new;
end $$;

revoke all on function public.guard_entry_change_reason() from public, anon, authenticated;
