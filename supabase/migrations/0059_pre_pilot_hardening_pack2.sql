-- 0059_pre_pilot_hardening_pack2.sql — Pre-Pilot Hardening Pack 2.
--
-- Applies on top of migration 0058 (Pre-Pilot Hardening Pack 1). Implements
-- the owner-locked Pack 2 hardening items in exact order:
--   1. OA-2:   BEFORE UPDATE column immutability (created_at, created_by,
--              business date/month, FK owner/agent columns) on 7 ledger tables
--              + created_by lock in entries_before_write / payments_before_write.
--   2. OA-7A:  Future-date DB cap (<= Asia/Yangon today) for ALL roles
--              including Owner across all 10 date tables + month_locks /
--              bonuses / pay_month future-month & 1st-of-month checks.
--   3. OA-7B:  unlock_month(p_month date, p_reason text) Owner-only RPC with
--              mandatory reason, single audit_log delete row carrying
--              unlock_reason, high-priority OM alert, and drop locks_delete.
--   4. write_offs: DB non-blank note check (>= 2 trimmed chars) + AFTER
--              INSERT OR UPDATE OR DELETE high-priority OM alert trigger.
--   5. Payroll: guard_no_self_payroll() on salary_settings / bonuses /
--              advances (blocks self-writes AND owner/co_owner targets) +
--              pay_month() self/future/non-employee checks.
--   6. OA-3:   Remove 2-arg admin_reset_pin(uuid,text); replace with 3-arg
--              admin_reset_pin(uuid,text,text default null); raise owner PIN
--              floor to 8-12 digits (admin_create_user + admin_reset_pin);
--              require verified p_current_pin on self-reset (any length, so
--              legacy 6-digit owner PIN can upgrade); revoke ALL caller
--              auth.sessions on self-reset; update guard_auth_password_change.
--
-- Timing-sensitive RPCs (agent_bottle_monitor, agent_bottle_monitor_silence,
-- login_lock_status, log_failed_login, etc.) are intentionally untouched.

-- =========================================================================
-- 1. OA-2 — created_at / business date / created_by / FK immutability
--    (BEFORE UPDATE, ALL roles — restores run under
--    session_replication_role = 'replica' and stay unaffected.)
-- =========================================================================

create or replace function public.guard_immutable_columns() returns trigger
language plpgsql
set search_path = public
as $$
declare
  v_col text;
  v_old jsonb := to_jsonb(old);
  v_new jsonb := to_jsonb(new);
begin
  foreach v_col in array tg_argv loop
    if (v_new -> v_col) is distinct from (v_old -> v_col) then
      raise exception '%_immutable: % cannot be changed on update', v_col, v_col
        using errcode = 'P0001';
    end if;
  end loop;
  return new;
end $$;

revoke all on function public.guard_immutable_columns() from public, anon, authenticated;

-- expenses: sorts AFTER expenses_same_day AND BEFORE zzz_expenses_change_reason (0055).
drop trigger if exists expenses_immutable_columns on public.expenses;
drop trigger if exists z_expenses_immutable_columns on public.expenses;
create trigger z_expenses_immutable_columns
  before update on public.expenses
  for each row execute function public.guard_immutable_columns(
    'created_at', 'created_by', 'expense_date'
  );

drop trigger if exists deposits_immutable_columns on public.agent_deposits;
drop trigger if exists z_deposits_immutable_columns on public.agent_deposits;
create trigger z_deposits_immutable_columns
  before update on public.agent_deposits
  for each row execute function public.guard_immutable_columns(
    'created_at', 'created_by', 'deposit_date', 'agent_id'
  );

drop trigger if exists writeoffs_immutable_columns on public.write_offs;
drop trigger if exists z_writeoffs_immutable_columns on public.write_offs;
create trigger z_writeoffs_immutable_columns
  before update on public.write_offs
  for each row execute function public.guard_immutable_columns(
    'created_at', 'created_by', 'writeoff_date', 'agent_id'
  );

drop trigger if exists advances_immutable_columns on public.advances;
drop trigger if exists z_advances_immutable_columns on public.advances;
create trigger z_advances_immutable_columns
  before update on public.advances
  for each row execute function public.guard_immutable_columns(
    'created_at', 'created_by', 'advance_date', 'user_id'
  );

drop trigger if exists bonuses_immutable_columns on public.bonuses;
drop trigger if exists z_bonuses_immutable_columns on public.bonuses;
create trigger z_bonuses_immutable_columns
  before update on public.bonuses
  for each row execute function public.guard_immutable_columns(
    'created_at', 'created_by', 'month', 'user_id'
  );

-- cash_handovers: NO created_by column; received_by legitimately changes
-- when another OM re-counts the same day via HandoverPage upsert.
drop trigger if exists handovers_immutable_columns on public.cash_handovers;
drop trigger if exists z_handovers_immutable_columns on public.cash_handovers;
create trigger z_handovers_immutable_columns
  before update on public.cash_handovers
  for each row execute function public.guard_immutable_columns(
    'created_at', 'handover_date', 'employee_id'
  );

drop trigger if exists inventory_immutable_columns on public.inventory_movements;
drop trigger if exists z_inventory_immutable_columns on public.inventory_movements;
create trigger z_inventory_immutable_columns
  before update on public.inventory_movements
  for each row execute function public.guard_immutable_columns(
    'created_at', 'created_by', 'move_date'
  );

-- daily_entries: preserve 0053 entries_before_write() verbatim and add
-- created_by immutability on UPDATE.
create or replace function public.entries_before_write() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_agent       agents%rowtype;
  v_held        integer;
  v_dep_bottles integer;
  v_due         bigint;
  v_old_due     bigint := 0;
begin
  -- Row invariant (0049): a visit must record either delivered bottles or
  -- returned empties (both zero is invalid).
  if coalesce(new.delivered_qty, 0) <= 0 and coalesce(new.returned_qty, 0) <= 0 then
    raise exception 'invalid_entry_qty: delivered_qty or returned_qty must be positive'
      using errcode = 'P0001';
  end if;

  -- UPDATE immutability guards (0049 entry type + 0051 money/date + 0059 created_by).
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

    -- Item 10 (0052 M9): use not is_owner_manager() so non-OM accounts
    -- cannot bypass credit_limit (matches 0051 payment guards).
    if auth.uid() is not null and not is_owner_manager() and v_agent.credit_limit > 0 then
      v_due := new.delivered_qty::bigint * new.unit_price - new.amount_collected;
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

-- agent_payments: preserve 0051 payments_before_write() verbatim and add
-- created_by immutability on UPDATE.
create or replace function public.payments_before_write() returns trigger
language plpgsql
set search_path = public
as $$
declare
  v_agent agents%rowtype;
begin
  -- Amount must always be strictly positive on INSERT and UPDATE.
  if new.amount is null or new.amount <= 0 then
    raise exception 'invalid_amount: payment amount must be positive'
      using errcode = 'P0001';
  end if;

  if tg_op = 'INSERT' then
    if new.agent_id is null then
      raise exception 'agent_required: agent_id cannot be null on insert'
        using errcode = 'P0001';
    end if;

    select * into v_agent from agents where id = new.agent_id;
    if v_agent.id is null then
      raise exception 'agent_not_found'
        using errcode = 'P0001';
    end if;
    if v_agent.closed_at is not null then
      raise exception 'agent_closed: cannot record payment for a closed agent'
        using errcode = 'P0001';
    end if;
    if v_agent.archived_at is not null then
      raise exception 'agent_archived: cannot record payment for an archived agent'
        using errcode = 'P0001';
    end if;
    return new;
  end if;

  -- UPDATE guards (agent_id immutability is also enforced by
  -- payments_agent_immutable).
  if new.payment_date is distinct from old.payment_date then
    raise exception 'payment_date_immutable: payment_date cannot be changed on update'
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
  if new.source_entry_id is distinct from old.source_entry_id then
    raise exception 'source_entry_immutable: source_entry_id cannot be changed on update'
      using errcode = 'P0001';
  end if;

  -- Direct client UPDATE on an entry-linked payment is forbidden; only
  -- edit_daily_entry() (SECURITY DEFINER, running as function owner) may
  -- modify linked payments.
  if old.source_entry_id is not null
     and current_user in ('authenticated', 'anon') then
    raise exception 'linked_payment_immutable: entry-linked payments can only be edited via edit_daily_entry'
      using errcode = 'P0001';
  end if;

  -- Credit-limit parity on direct non-OM amount reduction (prevents the
  -- temp-payment -> big-delivery -> shrink-temp-payment bypass).
  if current_user in ('authenticated', 'anon')
     and not is_owner_manager()
     and old.agent_id is not null
     and new.amount < old.amount then
    select * into v_agent from agents where id = old.agent_id;
    if v_agent.id is not null and v_agent.credit_limit > 0 then
      if agent_outstanding(old.agent_id) + (old.amount - new.amount) > v_agent.credit_limit then
        raise exception 'credit_limit: reducing this payment would push agent debt above the credit limit'
          using errcode = 'P0001';
      end if;
    end if;
  end if;

  return new;
end $$;

revoke all on function public.payments_before_write() from public, anon, authenticated;

-- =========================================================================
-- 2. OA-7A — Future-date DB cap (<= Asia/Yangon today, Owner included;
--    0018 past-date Owner backdate exception preserved) + month caps
-- =========================================================================

create or replace function public.guard_insert_today() returns trigger
language plpgsql
set search_path = public
as $$
declare
  v_today date := (now() at time zone 'Asia/Yangon')::date;
  v_date  date := (to_jsonb(new) ->> tg_argv[0])::date;
begin
  if v_date is null or v_date > v_today then
    raise exception 'future_date_not_allowed: % cannot be in the future (Asia/Yangon)', tg_argv[0]
      using errcode = 'P0001';
  end if;
  if public.app_role() = 'owner' then
    return new;
  end if;
  if v_date is distinct from v_today then
    raise exception 'same_day_only: % must be today (Asia/Yangon)', tg_argv[0]
      using errcode = 'P0001';
  end if;
  return new;
end $$;

revoke all on function public.guard_insert_today() from public, anon, authenticated;

-- agent_damage_charges: preserve 0053 damage_charge_snapshot() verbatim +
-- reject future charge_date.
create or replace function public.damage_charge_snapshot() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_agent    public.agents%rowtype;
  v_name     text;
  v_price    bigint;
  v_active   boolean;
  v_destroys boolean;
  v_held     integer;
begin
  if new.charge_date is null or new.charge_date > (now() at time zone 'Asia/Yangon')::date then
    raise exception 'future_date_not_allowed: charge_date cannot be in the future (Asia/Yangon)'
      using errcode = 'P0001';
  end if;

  if new.item_id is null then
    raise exception 'damage_item_required: item_id cannot be null'
      using errcode = 'P0001';
  end if;

  select * into v_agent from public.agents where id = new.agent_id;
  if v_agent.id is null then
    raise exception 'agent_not_found' using errcode = 'P0001';
  end if;
  if v_agent.closed_at is not null then
    raise exception 'agent_closed: cannot record damage charge for a closed agent'
      using errcode = 'P0001';
  end if;
  if v_agent.archived_at is not null then
    raise exception 'agent_archived: cannot record damage charge for an archived agent'
      using errcode = 'P0001';
  end if;

  select name, unit_price, active, destroys_bottle
    into v_name, v_price, v_active, v_destroys
    from public.damage_items
   where id = new.item_id;
  if not found then
    raise exception 'damage_item_not_found' using errcode = 'P0001';
  end if;
  if not v_active then
    raise exception 'damage_item_inactive: this damage item is not active'
      using errcode = 'P0001';
  end if;

  new.item_name       := v_name;
  new.unit_price      := v_price;
  new.destroys_bottle := v_destroys;
  new.total           := new.qty::bigint * new.unit_price;

  if new.destroys_bottle then
    v_held := public.agent_held(new.agent_id);
    if new.qty > v_held then
      raise exception 'damage_qty_exceeds_held: qty % exceeds held bottles %',
        new.qty, v_held
        using errcode = 'P0001';
    end if;
  end if;

  return new;
end $$;

revoke all on function public.damage_charge_snapshot() from public, anon, authenticated;

-- fleet_events: preserve 0053 fleet_events_before_insert() verbatim +
-- reject future event_date.
create or replace function public.fleet_events_before_insert() returns trigger
language plpgsql
set search_path = public
as $$
declare
  v_flag text := coalesce(current_setting('wf.fleet_internal_write', true), '');
  v_agent public.agents%rowtype;
begin
  if new.event_date is null or new.event_date > (now() at time zone 'Asia/Yangon')::date then
    raise exception 'future_date_not_allowed: event_date cannot be in the future (Asia/Yangon)'
      using errcode = 'P0001';
  end if;

  if new.kind = 'agent_damage_loss' then
    if current_user in ('authenticated', 'anon') or v_flag <> 'damage_charge' then
      raise exception 'fleet_damage_trigger_only: agent_damage_loss can only be created via agent_damage_charges'
        using errcode = 'P0001';
    end if;
  elsif new.kind = 'closeout_missing' then
    if current_user in ('authenticated', 'anon') or v_flag <> 'finalize_closeout' then
      raise exception 'fleet_closeout_only: closeout_missing can only be created via finalize_closeout'
        using errcode = 'P0001';
    end if;
  elsif new.kind in ('count_writeoff', 'count_surplus') then
    if current_user in ('authenticated', 'anon') or v_flag <> 'resolve_bottle_count' then
      raise exception 'fleet_count_resolve_only: count writeoff/surplus must be created via resolve_bottle_count'
        using errcode = 'P0001';
    end if;
  elsif new.kind = 'opening' then
    if current_user in ('authenticated', 'anon') or v_flag <> 'initialize_bottle_stock' then
      raise exception 'fleet_opening_rpc_only: opening must be created via initialize_bottle_stock'
        using errcode = 'P0001';
    end if;
  elsif new.kind = 'agent_loss_waived' then
    select * into v_agent from public.agents where id = new.agent_id;
    if v_agent.id is null then
      raise exception 'agent_not_found' using errcode = 'P0001';
    end if;
    if v_agent.closed_at is not null then
      raise exception 'agent_closed: cannot record waived loss for a closed agent'
        using errcode = 'P0001';
    end if;
    if v_agent.archived_at is not null then
      raise exception 'agent_archived: cannot record waived loss for an archived agent'
        using errcode = 'P0001';
    end if;
    if (-new.qty) > public.agent_held(new.agent_id) then
      raise exception 'damage_qty_exceeds_held: qty % exceeds held bottles %',
        -new.qty, public.agent_held(new.agent_id)
        using errcode = 'P0001';
    end if;
  end if;

  return new;
end $$;

revoke all on function public.fleet_events_before_insert() from public, anon, authenticated;

-- month_locks: 1st-of-month CHECK + no future month on INSERT.
alter table public.month_locks
  drop constraint if exists month_locks_first_of_month_check;
alter table public.month_locks
  add constraint month_locks_first_of_month_check
  check (month = date_trunc('month', month)::date);

create or replace function public.guard_month_locks_insert() returns trigger
language plpgsql
set search_path = public
as $$
declare
  v_cur_month date := date_trunc('month', (now() at time zone 'Asia/Yangon')::date)::date;
begin
  if new.month is null or new.month <> date_trunc('month', new.month)::date then
    raise exception 'invalid_month: month must be the first day of a month'
      using errcode = 'P0001';
  end if;
  if new.month > v_cur_month then
    raise exception 'future_month_not_allowed: cannot lock a future month'
      using errcode = 'P0001';
  end if;
  return new;
end $$;

revoke all on function public.guard_month_locks_insert() from public, anon, authenticated;

drop trigger if exists month_locks_no_future on public.month_locks;
create trigger month_locks_no_future
  before insert on public.month_locks
  for each row execute function public.guard_month_locks_insert();

-- bonuses: reject future month on INSERT.
create or replace function public.guard_bonuses_month() returns trigger
language plpgsql
set search_path = public
as $$
begin
  if new.month > to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM') then
    raise exception 'future_month_not_allowed: bonus month cannot be in the future'
      using errcode = 'P0001';
  end if;
  return new;
end $$;

revoke all on function public.guard_bonuses_month() from public, anon, authenticated;

drop trigger if exists bonuses_no_future_month on public.bonuses;
create trigger bonuses_no_future_month
  before insert on public.bonuses
  for each row execute function public.guard_bonuses_month();

-- =========================================================================
-- 3. OA-7B — unlock_month(p_month date, p_reason text) RPC + drop direct
--    locks_delete policy + single audit_log row with unlock_reason + OM alert
-- =========================================================================

drop policy if exists locks_delete on public.month_locks;

create or replace function public.audit_month_lock_change() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_reason text;
begin
  if tg_op = 'INSERT' then
    insert into public.audit_log (table_name, row_id, action, old_data, new_data, actor)
    values ('month_locks', new.month::text, 'insert', null, to_jsonb(new), auth.uid());
    return new;
  elsif tg_op = 'UPDATE' then
    insert into public.audit_log (table_name, row_id, action, old_data, new_data, actor)
    values ('month_locks', new.month::text, 'update', to_jsonb(old), to_jsonb(new), auth.uid());
    return new;
  else
    v_reason := nullif(btrim(coalesce(current_setting('wf.month_unlock_reason', true), '')), '');
    insert into public.audit_log (table_name, row_id, action, old_data, new_data, actor)
    values (
      'month_locks',
      old.month::text,
      'delete',
      to_jsonb(old),
      case when v_reason is not null then jsonb_build_object('unlock_reason', v_reason) else null end,
      auth.uid()
    );
    return old;
  end if;
end $$;

revoke all on function public.audit_month_lock_change() from public, anon, authenticated;

drop trigger if exists locks_audit on public.month_locks;
create trigger locks_audit
  after insert or update or delete on public.month_locks
  for each row execute function public.audit_month_lock_change();

create or replace function public.unlock_month(
  p_month  date,
  p_reason text
) returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_reason     text := btrim(coalesce(p_reason, ''));
  v_deleted    public.month_locks%rowtype;
  v_actor      uuid := auth.uid();
  v_actor_name text;
  v_ym         text;
  v_recip      uuid;
begin
  if public.app_role() is distinct from 'owner' then
    raise exception 'owner_only: only the primary owner can unlock a month'
      using errcode = '42501';
  end if;

  if p_month is null or p_month <> date_trunc('month', p_month)::date then
    raise exception 'invalid_month: month must be the first day of a month'
      using errcode = 'P0001';
  end if;

  if char_length(v_reason) < 2 then
    raise exception 'unlock_reason_required: unlock reason must be at least 2 characters'
      using errcode = 'P0001';
  end if;

  perform set_config('wf.month_unlock_reason', v_reason, true);
  delete from public.month_locks
   where month = p_month
   returning * into v_deleted;
  perform set_config('wf.month_unlock_reason', '', true);

  if v_deleted.month is null then
    raise exception 'month_not_locked: % is not locked', to_char(p_month, 'YYYY-MM')
      using errcode = 'P0001';
  end if;

  v_ym := to_char(p_month, 'YYYY-MM');
  v_actor_name := coalesce(public.profile_display_label(v_actor), 'Owner');

  for v_recip in select public.om_recipients(v_actor) loop
    perform public.insert_notification(
      v_recip,
      'month_unlock',
      'လ Lock ပြန်ဖွင့်ခြင်း',
      v_ym || ' လကို ' || v_actor_name || ' မှ ပြန်ဖွင့်လိုက်ပါတယ် — အကြောင်းရင်း: ' || v_reason,
      '/reports',
      'high',
      'month_unlock:' || v_ym
    );
  end loop;
end $$;

revoke all on function public.unlock_month(date, text) from public, anon;
grant execute on function public.unlock_month(date, text) to authenticated;

-- =========================================================================
-- 4. write_offs — DB non-blank note guard + OM high-priority alert trigger
-- =========================================================================

create or replace function public.guard_writeoff_note() returns trigger
language plpgsql
set search_path = public
as $$
begin
  if char_length(btrim(coalesce(new.note, ''))) < 2 then
    raise exception 'writeoff_note_required: write-off note must be at least 2 characters'
      using errcode = 'P0001';
  end if;
  return new;
end $$;

revoke all on function public.guard_writeoff_note() from public, anon, authenticated;

drop trigger if exists writeoffs_note_required on public.write_offs;
create trigger writeoffs_note_required
  before insert or update on public.write_offs
  for each row execute function public.guard_writeoff_note();

create or replace function public.notify_on_writeoff() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_actor      uuid := coalesce(auth.uid(), case when tg_op = 'DELETE' then old.created_by else new.created_by end);
  v_actor_name text := coalesce(public.profile_display_label(v_actor), '—');
  v_agent_id   uuid := case when tg_op = 'DELETE' then old.agent_id else new.agent_id end;
  v_agent_name text := coalesce(case when tg_op = 'DELETE' then old.agent_name else new.agent_name end, '—');
  v_title      text;
  v_body       text;
  v_tag        text;
  v_recip      uuid;
begin
  if tg_op = 'INSERT' then
    v_title := 'ကြွေးပယ်ဖျက် မှတ်တမ်း';
    v_body  := v_agent_name || ' — '
      || to_char(new.amount, 'FM999,999,999,999') || ' ကျပ် ('
      || v_actor_name || ') — ' || btrim(new.note);
    v_tag   := 'write_off:' || new.id::text;
  elsif tg_op = 'UPDATE' then
    v_title := 'ကြွေးပယ်ဖျက် ပြင်ဆင်';
    v_body  := v_agent_name || ' — '
      || to_char(old.amount, 'FM999,999,999,999') || '→'
      || to_char(new.amount, 'FM999,999,999,999') || ' ကျပ် ('
      || v_actor_name || ') — ' || btrim(new.note);
    v_tag   := 'write_off_edit:' || new.id::text;
  else
    v_title := 'ကြွေးပယ်ဖျက် ဖျက်သိမ်း';
    v_body  := v_agent_name || ' — '
      || to_char(old.amount, 'FM999,999,999,999') || ' ကျပ် ('
      || v_actor_name || ') — ' || btrim(old.note);
    v_tag   := 'write_off_delete:' || old.id::text;
  end if;

  for v_recip in select public.om_recipients(v_actor) loop
    perform public.insert_notification(
      v_recip,
      'write_off',
      v_title,
      v_body,
      '/agents/' || v_agent_id::text,
      'high',
      v_tag
    );
  end loop;

  return case when tg_op = 'DELETE' then old else new end;
end $$;

revoke all on function public.notify_on_writeoff() from public, anon, authenticated;

drop trigger if exists writeoffs_notify on public.write_offs;
create trigger writeoffs_notify
  after insert or update or delete on public.write_offs
  for each row execute function public.notify_on_writeoff();

-- =========================================================================
-- 5. Payroll — block self-payroll & owner/co_owner payroll targets +
--    pay_month() self / future-month / target-role validation
-- =========================================================================

-- SECURITY INVOKER so current_user distinguishes client sessions from
-- privileged maintenance / restore sessions.
create or replace function public.guard_no_self_payroll() returns trigger
language plpgsql
set search_path = public
as $$
declare
  v_target      uuid;
  v_target_role public.user_role;
begin
  if current_user not in ('authenticated', 'anon') then
    return case when tg_op = 'DELETE' then old else new end;
  end if;

  v_target := case when tg_op = 'DELETE' then old.user_id else new.user_id end;
  if v_target is not null and v_target = auth.uid() then
    raise exception 'self_payroll_forbidden: cannot modify your own payroll records'
      using errcode = 'P0001';
  end if;

  select role into v_target_role
    from public.profiles
   where id = v_target;

  if v_target_role in ('owner', 'co_owner') then
    raise exception 'invalid_payroll_target: owner and co-owner accounts are not payroll targets'
      using errcode = 'P0001';
  end if;

  return case when tg_op = 'DELETE' then old else new end;
end $$;

revoke all on function public.guard_no_self_payroll() from public, anon, authenticated;

drop trigger if exists salary_no_self_payroll on public.salary_settings;
create trigger salary_no_self_payroll
  before insert or update or delete on public.salary_settings
  for each row execute function public.guard_no_self_payroll();

drop trigger if exists bonuses_no_self_payroll on public.bonuses;
create trigger bonuses_no_self_payroll
  before insert or update or delete on public.bonuses
  for each row execute function public.guard_no_self_payroll();

drop trigger if exists advances_no_self_payroll on public.advances;
create trigger advances_no_self_payroll
  before insert or update or delete on public.advances
  for each row execute function public.guard_no_self_payroll();

create or replace function public.pay_month(p_user uuid, p_month text) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_base          bigint := 0;
  v_bonus         bigint := 0;
  v_deduction     bigint := 0;
  v_run           payroll_runs%rowtype;
  r               record;
  v_paid          bigint;
  v_remaining     bigint;
  v_target_role   public.user_role;
  v_target_active boolean;
begin
  if not public.is_owner_manager() then
    raise exception 'forbidden: owner/manager only';
  end if;
  if p_month is null or p_month !~ '^\d{4}-\d{2}$' then
    raise exception 'invalid_month: month must be YYYY-MM'
      using errcode = 'P0001';
  end if;
  if p_month > to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM') then
    raise exception 'future_month_not_allowed: cannot run payroll for a future month'
      using errcode = 'P0001';
  end if;
  if p_user = auth.uid() then
    raise exception 'self_payroll_forbidden: cannot run payroll for yourself'
      using errcode = 'P0001';
  end if;

  select role, active into v_target_role, v_target_active
    from public.profiles
   where id = p_user;
  if not found or not v_target_active or v_target_role in ('owner', 'co_owner', 'agent') then
    raise exception 'invalid_payroll_target: payroll target must be an active staff or manager account'
      using errcode = 'P0001';
  end if;

  if exists (select 1 from month_locks where month = (p_month || '-01')::date) then
    raise exception 'month_locked: % is locked', p_month;
  end if;
  if exists (select 1 from payroll_runs where user_id = p_user and month = p_month) then
    raise exception 'already_paid: ဒီလအတွက် ပေးပြီးသားပါ';
  end if;

  select coalesce(monthly_salary, 0) into v_base
    from salary_settings where user_id = p_user;
  v_base := coalesce(v_base, 0);
  select coalesce(sum(amount), 0) into v_bonus
    from bonuses where user_id = p_user and month = p_month;

  -- Pass 1: compute the deduction (old-app plan rules).
  for r in select * from advances where user_id = p_user order by advance_date, created_at loop
    select coalesce(sum(amount), 0) into v_paid
      from advance_repayments where advance_id = r.id and month <> p_month;
    v_remaining := r.amount - v_paid;
    if v_remaining <= 0 then continue; end if;
    if to_char(r.advance_date, 'YYYY-MM') > p_month then continue; end if;
    v_deduction := v_deduction
      + case when r.installment > 0 then least(r.installment, v_remaining)
             else v_remaining end;
  end loop;

  insert into payroll_runs (user_id, month, base, bonus, deduction, net, created_by)
  values (p_user, p_month, v_base, v_bonus, v_deduction,
          v_base + v_bonus - v_deduction, auth.uid())
  returning * into v_run;

  -- Pass 2: write the repayment rows with the same deterministic plan.
  for r in select * from advances where user_id = p_user order by advance_date, created_at loop
    select coalesce(sum(amount), 0) into v_paid
      from advance_repayments where advance_id = r.id and month <> p_month;
    v_remaining := r.amount - v_paid;
    if v_remaining <= 0 then continue; end if;
    if to_char(r.advance_date, 'YYYY-MM') > p_month then continue; end if;
    insert into advance_repayments (advance_id, month, amount)
    values (r.id, p_month,
            case when r.installment > 0 then least(r.installment, v_remaining)
                 else v_remaining end);
  end loop;

  return to_jsonb(v_run);
end $$;

revoke all on function public.pay_month(uuid, text) from public, anon;
grant execute on function public.pay_month(uuid, text) to authenticated;

-- =========================================================================
-- 6. OA-3 — Owner PIN floor 8-12 digits, 3-arg admin_reset_pin with
--    mandatory current PIN on self-reset, ALL sessions deleted on self-reset,
--    and update guard_auth_password_change() (0035) to 3-arg regprocedure
-- =========================================================================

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
  v_min_pin := case
    when p_role = 'owner' then 8
    when p_role in ('manager', 'co_owner') then 6
    else 4
  end;
  if p_pin is null or p_pin !~ '^\d+$' or length(p_pin) < v_min_pin or length(p_pin) > 12 then
    raise exception 'pin_must_be_%_to_12_digits', v_min_pin;
  end if;

  -- OA-4: single active primary owner (checked AFTER PIN floor; backed by
  -- profiles_one_active_owner index).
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

-- Remove the 2-arg overload completely (no unguarded self-reset backdoor).
drop function if exists public.admin_reset_pin(uuid, text);

create or replace function public.admin_reset_pin(
  p_user_id     uuid,
  p_new_pin     text,
  p_current_pin text default null
) returns void
language plpgsql
security definer
set search_path = public, auth, extensions
as $$
declare
  v_caller   uuid := auth.uid();
  v_role     text;
  v_username text;
  v_min_pin  int;
  v_hash     text;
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

  v_min_pin := case
    when v_role = 'owner' then 8
    when v_role in ('manager', 'co_owner') then 6
    else 4
  end;
  if p_new_pin is null or p_new_pin !~ '^\d+$' or length(p_new_pin) < v_min_pin or length(p_new_pin) > 12 then
    raise exception 'pin_must_be_%_to_12_digits', v_min_pin;
  end if;

  -- Self-reset: require caller's current PIN (any non-empty length so a
  -- legacy 6-digit owner PIN can upgrade to 8-12 digits).
  if p_user_id = v_caller then
    if p_current_pin is null or length(p_current_pin) = 0 then
      raise exception 'current_pin_required: current PIN is required to change your own PIN'
        using errcode = 'P0001';
    end if;

    select encrypted_password into v_hash
      from auth.users
     where id = v_caller;

    if v_hash is null or extensions.crypt(p_current_pin, v_hash) is distinct from v_hash then
      perform public.log_failed_login(v_username, 'admin_reset_pin');
      raise exception 'current_pin_incorrect: current PIN is incorrect'
        using errcode = 'P0001';
    end if;
  end if;

  update auth.users
  set encrypted_password = extensions.crypt(p_new_pin, extensions.gen_salt('bf')),
      updated_at = now()
  where id = p_user_id;

  -- A reset also frees the account from a login lockout.
  delete from public.pin_attempts where username = v_username;

  -- Revoke ALL active sessions for the target user (both non-self and self;
  -- on self-reset the client signs out so the owner signs back in with the
  -- new 8-12 digit PIN, booting any other device holding a refresh token).
  delete from auth.sessions where user_id = p_user_id;
end;
$$;

revoke all on function public.admin_reset_pin(uuid, text, text) from public, anon;
grant execute on function public.admin_reset_pin(uuid, text, text) to authenticated;

-- Update 0035 trigger function to resolve the new 3-arg signature.
create or replace function public.guard_auth_password_change()
returns trigger
language plpgsql
set search_path = public
as $$
declare
  v_owner name;
begin
  if new.encrypted_password is not distinct from old.encrypted_password then
    return new;
  end if;

  select pg_get_userbyid(p.proowner) into v_owner
    from pg_proc p
   where p.oid = 'public.admin_reset_pin(uuid,text,text)'::regprocedure;

  if current_user is distinct from v_owner then
    raise exception 'pin_change_owner_only: only the owner can set a PIN, through admin_reset_pin'
      using errcode = 'P0001';
  end if;
  return new;
end $$;

revoke all on function public.guard_auth_password_change() from public, anon, authenticated;
