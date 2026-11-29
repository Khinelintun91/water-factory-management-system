-- 0055_package_c.sql — Package C: DB-enforced change_reason (L4),
-- agent_payments.method CHECK (L5), and expenses.amount > 0 CHECK (Part F).
--
-- Applies on top of 0001–0054. Do NOT modify earlier migrations.
--
-- Summary:
--   1. L4: BEFORE UPDATE OR DELETE triggers on daily_entries, agent_payments,
--      and expenses enforcing non-blank change_reason in Postgres:
--      - UPDATE changing any business column with blank/NULL change_reason ->
--        raises `change_reason_required`.
--      - Stamp-only UPDATE (changing only change_reason, or notes-only) passes.
--      - DELETE with blank/NULL old.change_reason -> raises `change_reason_required`.
--      - Exempts internal linked-payment rewrites inside edit_daily_entry()
--        (which validates p_change_reason >= 2 and sets wf.suppress_payment_notify='1')
--        and ON DELETE CASCADE deletes of linked agent_payments after the parent
--        daily_entries delete already passed the rule (wf.del_entry_id = source_entry_id
--        or parent row already removed).
--      - Named zzz_* so earlier specific guards (same_day_only, month_locked,
--        unit_price_immutable, linked_payment_immutable, credit_limit,
--        invalid_receiver, invalid_amount, agent_immutable) fire first.
--   2. L5: CHECK constraint `agent_payments_method_check` limiting method to
--      ('cash', 'kbzpay', 'wavepay', 'bank') — the exact 4 values the app writes
--      (PaymentsPage, CloseoutPage default, create_entry_with_payment,
--      create_standalone_payment, edit_daily_entry). Added NOT VALID so any
--      historical pre-0055 legacy rows (e.g. 'kpay', 'wave') never block live
--      migration apply while every future INSERT/UPDATE is strictly checked.
--   3. Part F: CHECK constraint `expenses_amount_positive` enforcing amount > 0
--      on expenses (0001_schema only had amount >= 0). Added NOT VALID for
--      live-apply safety; strictly enforced on all future INSERT/UPDATE.

-- =========================================================================
-- 1. L4: DB-enforced change_reason on daily_entries, agent_payments, expenses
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
    if btrim(coalesce(old.change_reason, '')) = '' then
      raise exception 'change_reason_required: change reason is required before delete'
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

create or replace function public.guard_payment_change_reason() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_changed boolean := false;
begin
  if tg_op = 'DELETE' then
    -- Linked agent_payments rows (source_entry_id IS NOT NULL) deleted by:
    --   (a) edit_daily_entry() internal linked-payment rewrite (p_change_reason
    --       already validated >= 2 chars; wf.suppress_payment_notify = '1'), OR
    --   (b) ON DELETE CASCADE from daily_entries (parent delete already passed
    --       zzz_entries_change_reason and stashed wf.del_entry_id = old.id).
    if old.source_entry_id is not null then
      if coalesce(current_setting('wf.suppress_payment_notify', true), '') = '1'
         or coalesce(current_setting('wf.del_entry_id', true), '') = old.source_entry_id::text
         or not exists (select 1 from public.daily_entries where id = old.source_entry_id) then
        return old;
      end if;
    end if;

    if btrim(coalesce(old.change_reason, '')) = '' then
      raise exception 'change_reason_required: change reason is required before delete'
        using errcode = 'P0001';
    end if;
    return old;
  end if;

  -- UPDATE: exempt edit_daily_entry() internal linked-payment sync.
  if old.source_entry_id is not null
     and coalesce(current_setting('wf.suppress_payment_notify', true), '') = '1' then
    return new;
  end if;

  v_changed :=
       new.amount       is distinct from old.amount
    or new.payment_date is distinct from old.payment_date
    or new.received_by  is distinct from old.received_by
    or new.agent_id     is distinct from old.agent_id
    or new.method       is distinct from old.method;

  if v_changed and btrim(coalesce(new.change_reason, '')) = '' then
    raise exception 'change_reason_required: change reason is required when editing business fields'
      using errcode = 'P0001';
  end if;

  return new;
end $$;

revoke all on function public.guard_payment_change_reason() from public, anon, authenticated;

create or replace function public.guard_expense_change_reason() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_changed boolean := false;
begin
  if tg_op = 'DELETE' then
    if btrim(coalesce(old.change_reason, '')) = '' then
      raise exception 'change_reason_required: change reason is required before delete'
        using errcode = 'P0001';
    end if;
    return old;
  end if;

  v_changed :=
       new.amount       is distinct from old.amount
    or new.expense_date is distinct from old.expense_date
    or new.title        is distinct from old.title
    or new.category_id  is distinct from old.category_id;

  if v_changed and btrim(coalesce(new.change_reason, '')) = '' then
    raise exception 'change_reason_required: change reason is required when editing business fields'
      using errcode = 'P0001';
  end if;

  return new;
end $$;

revoke all on function public.guard_expense_change_reason() from public, anon, authenticated;

drop trigger if exists zzz_entries_change_reason on public.daily_entries;
create trigger zzz_entries_change_reason
  before update or delete on public.daily_entries
  for each row execute function public.guard_entry_change_reason();

drop trigger if exists zzz_payments_change_reason on public.agent_payments;
create trigger zzz_payments_change_reason
  before update or delete on public.agent_payments
  for each row execute function public.guard_payment_change_reason();

drop trigger if exists zzz_expenses_change_reason on public.expenses;
create trigger zzz_expenses_change_reason
  before update or delete on public.expenses
  for each row execute function public.guard_expense_change_reason();

-- =========================================================================
-- 2. L5: agent_payments.method CHECK constraint
-- =========================================================================

alter table public.agent_payments
  drop constraint if exists agent_payments_method_check;
alter table public.agent_payments
  add constraint agent_payments_method_check
  check (method in ('cash', 'kbzpay', 'wavepay', 'bank')) not valid;

-- =========================================================================
-- 3. Part F: expenses.amount > 0 CHECK constraint
-- =========================================================================

alter table public.expenses
  drop constraint if exists expenses_amount_positive;
alter table public.expenses
  add constraint expenses_amount_positive
  check (amount > 0) not valid;
