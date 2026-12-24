-- 0070_payroll_fix_pack_l.sql — Fix Pack L (Payroll Hardening)
--
-- Implements Owner-approved Fix Pack L decisions (Q1 = Option A, Q2 = Option A,
-- Q3 = Option A) from docs/reports/payroll-review-2026-12-24.md:
--   L-A (L1, L2, L4):
--     - Tighten YYYY-(01..12) month CHECK constraints on bonuses, payroll_runs,
--       and advance_repayments so invalid months like '2026-99' fail cleanly.
--     - Add advances_installment_lte_amount CHECK (installment <= amount).
--     - Add advance_repayments_adv_month_uidx UNIQUE (advance_id, month).
--     - Add payroll_runs integrity CHECKs (base >= 0, bonus >= 0, deduction >= 0,
--       net >= 0, net = base + bonus - deduction).
--     - Add client_request_id (unique partial index) & change_reason to bonuses
--       and advances; include client_request_id in z_bonuses_immutable_columns
--       and z_advances_immutable_columns.
--   L-B (L1, L4):
--     - Tighten guard_no_self_payroll() (preserving self_payroll_forbidden FIRST
--       for untouched 32_pre_pilot_hardening_pack2.sql) to reject agent and
--       inactive targets on INSERT/UPDATE.
--     - Add bonuses_guard_paid_month (BEFORE INSERT OR UPDATE OR DELETE) so
--       bonuses cannot diverge from an already-paid payroll_runs row.
--     - Add advances_guard_repaid (BEFORE UPDATE OR DELETE) so advances with
--       recorded advance_repayments cannot be mutated or cascade-deleted.
--   L-C (L2, L3, Q1 = Option A):
--     - Harden pay_month(uuid, text) (preserving exact 2-arg signature for
--       10_api_gap_fixes.sql:514): validate strict YYYY-(01..12), serialize
--       per-user via pg_advisory_xact_lock, and cap total advance deductions
--       at greatest(base + bonus, 0) in deterministic (advance_date, created_at, id)
--       order so net >= 0 always and excess balance carries over to next month.
--   L-D (L5, Q2 = Option A, Q3 = Option A):
--     - Add idempotent SECURITY DEFINER RPCs: create_bonus, delete_bonus,
--       create_advance, delete_advance explicitly enforcing ALL role, self-payroll,
--       target, paid-month/repaid, same-day, month-lock, and reason guards
--       without breaking untouched direct DML in 32_pre_pilot_hardening_pack2.sql.
--     - Add OM notification triggers on payroll_runs (INSERT), salary_settings
--       (INSERT/UPDATE), bonuses (INSERT/DELETE), and advances (INSERT/DELETE)
--       using kinds 'payroll', 'payroll_edit', 'payroll_delete' and link '/payroll'.

-- =========================================================================
-- 1. L-A: Schema & constraint hardening
-- =========================================================================

alter table public.bonuses
  drop constraint if exists bonuses_month_check;
alter table public.bonuses
  add constraint bonuses_month_check
  check (month ~ '^\d{4}-(0[1-9]|1[0-2])$');

alter table public.payroll_runs
  drop constraint if exists payroll_runs_month_check;
alter table public.payroll_runs
  add constraint payroll_runs_month_check
  check (month ~ '^\d{4}-(0[1-9]|1[0-2])$');

alter table public.payroll_runs
  drop constraint if exists payroll_runs_amounts_check;
alter table public.payroll_runs
  add constraint payroll_runs_amounts_check
  check (
    base >= 0
    and bonus >= 0
    and deduction >= 0
    and net >= 0
    and net = base + bonus - deduction
  );

alter table public.advance_repayments
  drop constraint if exists advance_repayments_month_check;
alter table public.advance_repayments
  add constraint advance_repayments_month_check
  check (month ~ '^\d{4}-(0[1-9]|1[0-2])$');

create unique index if not exists advance_repayments_adv_month_uidx
  on public.advance_repayments (advance_id, month);

alter table public.advances
  drop constraint if exists advances_installment_lte_amount;
alter table public.advances
  add constraint advances_installment_lte_amount
  check (installment <= amount);

-- Idempotency & delete-reason columns on bonuses and advances
alter table public.bonuses
  add column if not exists client_request_id uuid;
create unique index if not exists bonuses_client_req_uidx
  on public.bonuses (client_request_id)
  where client_request_id is not null;
alter table public.bonuses
  add column if not exists change_reason text;

alter table public.advances
  add column if not exists client_request_id uuid;
create unique index if not exists advances_client_req_uidx
  on public.advances (client_request_id)
  where client_request_id is not null;
alter table public.advances
  add column if not exists change_reason text;

-- Include client_request_id in immutable-column UPDATE triggers
drop trigger if exists z_bonuses_immutable_columns on public.bonuses;
create trigger z_bonuses_immutable_columns
  before update on public.bonuses
  for each row execute function public.guard_immutable_columns(
    'created_at', 'created_by', 'month', 'user_id', 'client_request_id'
  );

drop trigger if exists z_advances_immutable_columns on public.advances;
create trigger z_advances_immutable_columns
  before update on public.advances
  for each row execute function public.guard_immutable_columns(
    'created_at', 'created_by', 'advance_date', 'user_id', 'client_request_id'
  );

-- =========================================================================
-- 2. L-B: Hardened payroll triggers (self/target, month format, paid-month
--         bonus lock, repaid-advance lock)
-- =========================================================================

-- SECURITY INVOKER so current_user distinguishes client sessions from
-- privileged maintenance / restore sessions. Keeps self_payroll_forbidden
-- BEFORE invalid_payroll_target (required by 32_pre_pilot_hardening_pack2.sql).
create or replace function public.guard_no_self_payroll() returns trigger
language plpgsql
set search_path = public
as $$
declare
  v_target        uuid;
  v_target_role   public.user_role;
  v_target_active boolean;
begin
  if current_user not in ('authenticated', 'anon') then
    return case when tg_op = 'DELETE' then old else new end;
  end if;

  v_target := case when tg_op = 'DELETE' then old.user_id else new.user_id end;
  if v_target is not null and v_target = auth.uid() then
    raise exception 'self_payroll_forbidden: cannot modify your own payroll records'
      using errcode = 'P0001';
  end if;

  select role, active into v_target_role, v_target_active
    from public.profiles
   where id = v_target;

  if not found or v_target_role not in ('staff', 'manager') then
    raise exception 'invalid_payroll_target: payroll target must be an active staff or manager account'
      using errcode = 'P0001';
  end if;

  if tg_op in ('INSERT', 'UPDATE') and not coalesce(v_target_active, false) then
    raise exception 'invalid_payroll_target: payroll target must be an active staff or manager account'
      using errcode = 'P0001';
  end if;

  return case when tg_op = 'DELETE' then old else new end;
end $$;

revoke all on function public.guard_no_self_payroll() from public, anon, authenticated;

create or replace function public.guard_bonuses_month() returns trigger
language plpgsql
set search_path = public
as $$
begin
  if new.month is null or new.month !~ '^\d{4}-(0[1-9]|1[0-2])$' then
    raise exception 'invalid_month: month must be YYYY-MM'
      using errcode = 'P0001';
  end if;
  if new.month > to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM') then
    raise exception 'future_month_not_allowed: bonus month cannot be in the future'
      using errcode = 'P0001';
  end if;
  return new;
end $$;

revoke all on function public.guard_bonuses_month() from public, anon, authenticated;

-- Harden guard_month_lock_text() so invalid months like '2026-99' raise clean
-- invalid_month instead of crashing on (v_ym || '-01')::date (L2).
create or replace function public.guard_month_lock_text() returns trigger
language plpgsql
set search_path = public
as $$
declare
  v_field text := tg_argv[0];
  v_ym    text;
  v_month date;
begin
  if tg_op in ('UPDATE', 'DELETE') then
    v_ym := to_jsonb(old) ->> v_field;
    if v_ym is null or v_ym !~ '^\d{4}-(0[1-9]|1[0-2])$' then
      raise exception 'invalid_month: month must be YYYY-MM'
        using errcode = 'P0001';
    end if;
    v_month := (v_ym || '-01')::date;
    if exists (select 1 from public.month_locks where month = v_month) then
      raise exception 'month_locked: % is locked', to_char(v_month, 'YYYY-MM')
        using errcode = 'P0001';
    end if;
  end if;
  if tg_op in ('INSERT', 'UPDATE') then
    v_ym := to_jsonb(new) ->> v_field;
    if v_ym is null or v_ym !~ '^\d{4}-(0[1-9]|1[0-2])$' then
      raise exception 'invalid_month: month must be YYYY-MM'
        using errcode = 'P0001';
    end if;
    v_month := (v_ym || '-01')::date;
    if exists (select 1 from public.month_locks where month = v_month) then
      raise exception 'month_locked: % is locked', to_char(v_month, 'YYYY-MM')
        using errcode = 'P0001';
    end if;
    return new;
  end if;
  return old;
end $$;

revoke all on function public.guard_month_lock_text() from public, anon, authenticated;

-- L1: Block bonus insert/update/delete once payroll_runs exists for (user_id, month).
create or replace function public.guard_bonuses_paid_month() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_user  uuid := case when tg_op = 'DELETE' then old.user_id else new.user_id end;
  v_month text := case when tg_op = 'DELETE' then old.month else new.month end;
begin
  if exists (
    select 1 from public.payroll_runs pr
     where pr.user_id = v_user
       and pr.month = v_month
  ) then
    raise exception 'payroll_already_paid: ဒီလအတွက် လစာ ပေးပြီးသားဖြစ်၍ အပိုဆု ထည့်/ပြင်/ဖျက် ၍ မရပါ'
      using errcode = 'P0001';
  end if;
  return case when tg_op = 'DELETE' then old else new end;
end $$;

revoke all on function public.guard_bonuses_paid_month() from public, anon, authenticated;

drop trigger if exists bonuses_guard_paid_month on public.bonuses;
create trigger bonuses_guard_paid_month
  before insert or update or delete on public.bonuses
  for each row execute function public.guard_bonuses_paid_month();

-- L1: Block advance update/delete once any advance_repayments row exists
-- (closes the ON DELETE CASCADE hole that wiped repayment history).
create or replace function public.guard_advances_repaid() returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if exists (
    select 1 from public.advance_repayments ar
     where ar.advance_id = old.id
  ) then
    raise exception 'advance_has_repayments: ဤကြိုတင်ငွေကို လစာမှ ပြန်ဖြတ်ပြီးသား ရှိနေသဖြင့် ပြင်/ဖျက် ၍ မရပါ'
      using errcode = 'P0001';
  end if;
  return case when tg_op = 'DELETE' then old else new end;
end $$;

revoke all on function public.guard_advances_repaid() from public, anon, authenticated;

drop trigger if exists advances_guard_repaid on public.advances;
create trigger advances_guard_repaid
  before update or delete on public.advances
  for each row execute function public.guard_advances_repaid();

-- =========================================================================
-- 3. L-C (L2, L3, Q1 = Option A): Serialized, deduction-capped pay_month(uuid, text)
--    Exact 2-arg signature preserved for tests/sql/10_api_gap_fixes.sql:514.
-- =========================================================================

create or replace function public.pay_month(p_user uuid, p_month text) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_base          bigint := 0;
  v_bonus         bigint := 0;
  v_budget        bigint := 0;
  v_cap_left      bigint := 0;
  v_deduction     bigint := 0;
  v_run           public.payroll_runs%rowtype;
  r               record;
  v_paid          bigint;
  v_remaining     bigint;
  v_plan          bigint;
  v_take          bigint;
  v_target_role   public.user_role;
  v_target_active boolean;
begin
  if not public.is_owner_manager() then
    raise exception 'forbidden: owner/manager only'
      using errcode = '42501';
  end if;
  if p_month is null or p_month !~ '^\d{4}-(0[1-9]|1[0-2])$' then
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
  if not found or not v_target_active or v_target_role not in ('staff', 'manager') then
    raise exception 'invalid_payroll_target: payroll target must be an active staff or manager account'
      using errcode = 'P0001';
  end if;

  -- Serialize all payroll runs for this employee so concurrent calls across
  -- the same or different months can never double-deduct an advance (L2).
  perform pg_advisory_xact_lock(hashtext('public.pay_month:' || p_user::text));

  if exists (select 1 from public.month_locks where month = (p_month || '-01')::date) then
    raise exception 'month_locked: % is locked', p_month
      using errcode = 'P0001';
  end if;
  if exists (select 1 from public.payroll_runs where user_id = p_user and month = p_month) then
    raise exception 'already_paid: ဒီလအတွက် ပေးပြီးသားပါ'
      using errcode = 'P0001';
  end if;

  select coalesce(monthly_salary, 0) into v_base
    from public.salary_settings
   where user_id = p_user;
  v_base := coalesce(v_base, 0);

  select coalesce(sum(amount), 0) into v_bonus
    from public.bonuses
   where user_id = p_user
     and month = p_month;

  -- Q1 (Option A): Cap total advance deductions at (base + bonus) so net >= 0
  -- always and any un-deducted advance balance automatically carries forward.
  v_budget := greatest(v_base + v_bonus, 0);
  v_cap_left := v_budget;

  -- Pass 1: compute total capped deduction in deterministic order.
  for r in
    select *
      from public.advances
     where user_id = p_user
     order by advance_date, created_at, id
  loop
    exit when v_cap_left <= 0;
    select coalesce(sum(amount), 0) into v_paid
      from public.advance_repayments
     where advance_id = r.id
       and month <> p_month;
    v_remaining := r.amount - v_paid;
    if v_remaining <= 0 then continue; end if;
    if to_char(r.advance_date, 'YYYY-MM') > p_month then continue; end if;
    v_plan := case when r.installment > 0 then least(r.installment, v_remaining)
                   else v_remaining end;
    v_take := least(v_plan, v_cap_left);
    if v_take > 0 then
      v_deduction := v_deduction + v_take;
      v_cap_left := v_cap_left - v_take;
    end if;
  end loop;

  insert into public.payroll_runs (user_id, month, base, bonus, deduction, net, created_by)
  values (p_user, p_month, v_base, v_bonus, v_deduction,
          v_base + v_bonus - v_deduction, auth.uid())
  returning * into v_run;

  -- Pass 2: write the repayment rows with the exact same capped allocation.
  v_cap_left := v_budget;
  for r in
    select *
      from public.advances
     where user_id = p_user
     order by advance_date, created_at, id
  loop
    exit when v_cap_left <= 0;
    select coalesce(sum(amount), 0) into v_paid
      from public.advance_repayments
     where advance_id = r.id
       and month <> p_month;
    v_remaining := r.amount - v_paid;
    if v_remaining <= 0 then continue; end if;
    if to_char(r.advance_date, 'YYYY-MM') > p_month then continue; end if;
    v_plan := case when r.installment > 0 then least(r.installment, v_remaining)
                   else v_remaining end;
    v_take := least(v_plan, v_cap_left);
    if v_take > 0 then
      insert into public.advance_repayments (advance_id, month, amount)
      values (r.id, p_month, v_take);
      v_cap_left := v_cap_left - v_take;
    end if;
  end loop;

  return to_jsonb(v_run);
end $$;

revoke all on function public.pay_month(uuid, text) from public, anon;
grant execute on function public.pay_month(uuid, text) to authenticated;

-- =========================================================================
-- 4. L-D (L5, Q3 = Option A): Idempotent create/delete RPCs for bonuses & advances
--    Explicitly enforce all guards under SECURITY DEFINER without touching
--    direct table DELETE for untouched SQL suite 32_pre_pilot_hardening_pack2.sql.
-- =========================================================================

create or replace function public.create_bonus(
  p_user              uuid,
  p_month             text,
  p_amount            bigint,
  p_note              text default null,
  p_client_request_id uuid default null
)
returns public.bonuses
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid           uuid := auth.uid();
  v_existing      public.bonuses%rowtype;
  v_target_role   public.user_role;
  v_target_active boolean;
  v_note          text := nullif(btrim(coalesce(p_note, '')), '');
  v_saved         public.bonuses%rowtype;
begin
  if v_uid is null or not public.is_owner_manager() then
    raise exception 'create_bonus: owner_manager_only'
      using errcode = '42501';
  end if;

  -- Idempotent replay check before validation/write.
  if p_client_request_id is not null then
    select * into v_existing
      from public.bonuses
     where client_request_id = p_client_request_id;
    if v_existing.id is not null then
      return v_existing;
    end if;
  end if;

  if p_user is null then
    raise exception 'invalid_payroll_target: payroll target must be an active staff or manager account'
      using errcode = 'P0001';
  end if;
  if p_user = v_uid then
    raise exception 'self_payroll_forbidden: cannot modify your own payroll records'
      using errcode = 'P0001';
  end if;

  select role, active into v_target_role, v_target_active
    from public.profiles
   where id = p_user;
  if not found or not v_target_active or v_target_role not in ('staff', 'manager') then
    raise exception 'invalid_payroll_target: payroll target must be an active staff or manager account'
      using errcode = 'P0001';
  end if;

  if p_month is null or p_month !~ '^\d{4}-(0[1-9]|1[0-2])$' then
    raise exception 'invalid_month: month must be YYYY-MM'
      using errcode = 'P0001';
  end if;
  if p_month > to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM') then
    raise exception 'future_month_not_allowed: bonus month cannot be in the future'
      using errcode = 'P0001';
  end if;
  if exists (select 1 from public.month_locks where month = (p_month || '-01')::date) then
    raise exception 'month_locked: % is locked', p_month
      using errcode = 'P0001';
  end if;
  if exists (select 1 from public.payroll_runs where user_id = p_user and month = p_month) then
    raise exception 'payroll_already_paid: ဒီလအတွက် လစာ ပေးပြီးသားဖြစ်၍ အပိုဆု ထည့်/ပြင်/ဖျက် ၍ မရပါ'
      using errcode = 'P0001';
  end if;
  if p_amount is null or p_amount <= 0 then
    raise exception 'invalid_amount: bonus amount must be positive'
      using errcode = 'P0001';
  end if;

  begin
    insert into public.bonuses (user_id, month, amount, note, client_request_id)
    values (p_user, p_month, p_amount, v_note, p_client_request_id)
    returning * into v_saved;
  exception when unique_violation then
    if p_client_request_id is not null then
      select * into v_existing
        from public.bonuses
       where client_request_id = p_client_request_id;
      if v_existing.id is not null then
        return v_existing;
      end if;
    end if;
    raise;
  end;

  return v_saved;
end $$;

revoke all on function public.create_bonus(uuid, text, bigint, text, uuid) from public, anon;
grant execute on function public.create_bonus(uuid, text, bigint, text, uuid) to authenticated;

create or replace function public.delete_bonus(
  p_bonus_id uuid,
  p_reason   text
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid         uuid := auth.uid();
  v_row         public.bonuses%rowtype;
  v_target_role public.user_role;
  v_reason      text := btrim(coalesce(p_reason, ''));
begin
  if v_uid is null or not public.is_owner_manager() then
    raise exception 'delete_bonus: owner_manager_only'
      using errcode = '42501';
  end if;

  select * into v_row
    from public.bonuses
   where id = p_bonus_id
     for update;
  if v_row.id is null then
    raise exception 'bonus_not_found'
      using errcode = 'P0001';
  end if;

  if v_row.user_id = v_uid then
    raise exception 'self_payroll_forbidden: cannot modify your own payroll records'
      using errcode = 'P0001';
  end if;

  select role into v_target_role from public.profiles where id = v_row.user_id;
  if not found or v_target_role not in ('staff', 'manager') then
    raise exception 'invalid_payroll_target: payroll target must be an active staff or manager account'
      using errcode = 'P0001';
  end if;

  if exists (
    select 1 from public.payroll_runs
     where user_id = v_row.user_id
       and month = v_row.month
  ) then
    raise exception 'payroll_already_paid: ဒီလအတွက် လစာ ပေးပြီးသားဖြစ်၍ အပိုဆု ထည့်/ပြင်/ဖျက် ၍ မရပါ'
      using errcode = 'P0001';
  end if;

  -- SPEC Rule #4: same-day delete for ALL roles, Owner included.
  if (v_row.created_at at time zone 'Asia/Yangon')::date
     <> (now() at time zone 'Asia/Yangon')::date then
    raise exception 'same_day_only: records can only be edited or deleted on the day they were created'
      using errcode = 'P0001';
  end if;

  -- SPEC Rule #6: locked month blocks ALL roles.
  if exists (select 1 from public.month_locks where month = (v_row.month || '-01')::date) then
    raise exception 'month_locked: % is locked', v_row.month
      using errcode = 'P0001';
  end if;

  if char_length(v_reason) < 2 then
    raise exception 'change_reason_required: change reason must be at least 2 characters'
      using errcode = 'P0001';
  end if;

  update public.bonuses
     set change_reason = v_reason
   where id = v_row.id;

  delete from public.bonuses
   where id = v_row.id;
end $$;

revoke all on function public.delete_bonus(uuid, text) from public, anon;
grant execute on function public.delete_bonus(uuid, text) to authenticated;

create or replace function public.create_advance(
  p_user              uuid,
  p_advance_date      date,
  p_amount            bigint,
  p_installment       bigint default 0,
  p_note              text default null,
  p_client_request_id uuid default null
)
returns public.advances
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid           uuid := auth.uid();
  v_today         date := (now() at time zone 'Asia/Yangon')::date;
  v_date          date := coalesce(p_advance_date, v_today);
  v_inst          bigint := coalesce(p_installment, 0);
  v_note          text := nullif(btrim(coalesce(p_note, '')), '');
  v_existing      public.advances%rowtype;
  v_target_role   public.user_role;
  v_target_active boolean;
  v_saved         public.advances%rowtype;
begin
  if v_uid is null or not public.is_owner_manager() then
    raise exception 'create_advance: owner_manager_only'
      using errcode = '42501';
  end if;

  -- Idempotent replay check before validation/write.
  if p_client_request_id is not null then
    select * into v_existing
      from public.advances
     where client_request_id = p_client_request_id;
    if v_existing.id is not null then
      return v_existing;
    end if;
  end if;

  if p_user is null then
    raise exception 'invalid_payroll_target: payroll target must be an active staff or manager account'
      using errcode = 'P0001';
  end if;
  if p_user = v_uid then
    raise exception 'self_payroll_forbidden: cannot modify your own payroll records'
      using errcode = 'P0001';
  end if;

  select role, active into v_target_role, v_target_active
    from public.profiles
   where id = p_user;
  if not found or not v_target_active or v_target_role not in ('staff', 'manager') then
    raise exception 'invalid_payroll_target: payroll target must be an active staff or manager account'
      using errcode = 'P0001';
  end if;

  if v_date > v_today then
    raise exception 'future_date_not_allowed: advance_date cannot be in the future (Asia/Yangon)'
      using errcode = 'P0001';
  end if;
  if v_date <> v_today and public.app_role() is distinct from 'owner' then
    raise exception 'same_day_only: advance_date must be today (Asia/Yangon)'
      using errcode = 'P0001';
  end if;
  if exists (select 1 from public.month_locks where month = date_trunc('month', v_date)::date) then
    raise exception 'month_locked: % is locked', to_char(v_date, 'YYYY-MM')
      using errcode = 'P0001';
  end if;

  if p_amount is null or p_amount <= 0 then
    raise exception 'invalid_amount: advance amount must be positive'
      using errcode = 'P0001';
  end if;
  if v_inst < 0 or v_inst > p_amount then
    raise exception 'invalid_installment: လစဉ် ဖြတ်မည့် ပမာဏသည် ကြိုတင်ငွေ ပမာဏထက် မကျော်ရပါ'
      using errcode = 'P0001';
  end if;

  begin
    insert into public.advances (user_id, advance_date, amount, installment, note, client_request_id)
    values (p_user, v_date, p_amount, v_inst, v_note, p_client_request_id)
    returning * into v_saved;
  exception when unique_violation then
    if p_client_request_id is not null then
      select * into v_existing
        from public.advances
       where client_request_id = p_client_request_id;
      if v_existing.id is not null then
        return v_existing;
      end if;
    end if;
    raise;
  end;

  return v_saved;
end $$;

revoke all on function public.create_advance(uuid, date, bigint, bigint, text, uuid) from public, anon;
grant execute on function public.create_advance(uuid, date, bigint, bigint, text, uuid) to authenticated;

create or replace function public.delete_advance(
  p_advance_id uuid,
  p_reason     text
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid         uuid := auth.uid();
  v_row         public.advances%rowtype;
  v_target_role public.user_role;
  v_ev_month    date;
  v_reason      text := btrim(coalesce(p_reason, ''));
begin
  if v_uid is null or not public.is_owner_manager() then
    raise exception 'delete_advance: owner_manager_only'
      using errcode = '42501';
  end if;

  select * into v_row
    from public.advances
   where id = p_advance_id
     for update;
  if v_row.id is null then
    raise exception 'advance_not_found'
      using errcode = 'P0001';
  end if;

  if v_row.user_id = v_uid then
    raise exception 'self_payroll_forbidden: cannot modify your own payroll records'
      using errcode = 'P0001';
  end if;

  select role into v_target_role from public.profiles where id = v_row.user_id;
  if not found or v_target_role not in ('staff', 'manager') then
    raise exception 'invalid_payroll_target: payroll target must be an active staff or manager account'
      using errcode = 'P0001';
  end if;

  if exists (select 1 from public.advance_repayments where advance_id = v_row.id) then
    raise exception 'advance_has_repayments: ဤကြိုတင်ငွေကို လစာမှ ပြန်ဖြတ်ပြီးသား ရှိနေသဖြင့် ပြင်/ဖျက် ၍ မရပါ'
      using errcode = 'P0001';
  end if;

  -- SPEC Rule #4: same-day delete for ALL roles, Owner included.
  if (v_row.created_at at time zone 'Asia/Yangon')::date
     <> (now() at time zone 'Asia/Yangon')::date then
    raise exception 'same_day_only: records can only be edited or deleted on the day they were created'
      using errcode = 'P0001';
  end if;

  -- SPEC Rule #6: locked month blocks ALL roles.
  v_ev_month := date_trunc('month', v_row.advance_date)::date;
  if exists (select 1 from public.month_locks where month = v_ev_month) then
    raise exception 'month_locked: % is locked', to_char(v_ev_month, 'YYYY-MM')
      using errcode = 'P0001';
  end if;

  if char_length(v_reason) < 2 then
    raise exception 'change_reason_required: change reason must be at least 2 characters'
      using errcode = 'P0001';
  end if;

  update public.advances
     set change_reason = v_reason
   where id = v_row.id;

  delete from public.advances
   where id = v_row.id;
end $$;

revoke all on function public.delete_advance(uuid, text) from public, anon;
grant execute on function public.delete_advance(uuid, text) to authenticated;

-- =========================================================================
-- 5. L-D (L5, Q2 = Option A): OM notifications on payroll mutations
-- =========================================================================

create or replace function public.notify_on_payroll_run() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_actor      uuid := auth.uid();
  v_actor_name text;
  v_emp_name   text;
  v_body       text;
  v_recip      uuid;
begin
  if v_actor is null then
    return new;
  end if;
  v_actor_name := coalesce(public.profile_display_label(v_actor), 'စီမံသူ');
  v_emp_name   := coalesce(public.profile_display_label(new.user_id), 'ဝန်ထမ်း');

  v_body := v_emp_name || ' (' || new.month || ') — '
    || to_char(new.net, 'FM999,999,999,999') || ' ကျပ် (အခြေခံ '
    || to_char(new.base, 'FM999,999,999,999')
    || ' + အပိုဆု ' || to_char(new.bonus, 'FM999,999,999,999')
    || ' − ဖြတ် ' || to_char(new.deduction, 'FM999,999,999,999')
    || ') · ' || v_actor_name;

  for v_recip in select public.om_recipients(v_actor) loop
    perform public.insert_notification(
      v_recip,
      'payroll',
      'လစာ ပေးပြီး',
      v_body,
      '/payroll',
      'high',
      'payroll_run:' || new.id::text
    );
  end loop;

  return new;
end $$;

revoke all on function public.notify_on_payroll_run() from public, anon, authenticated;

drop trigger if exists payroll_runs_notify on public.payroll_runs;
create trigger payroll_runs_notify
  after insert on public.payroll_runs
  for each row execute function public.notify_on_payroll_run();

create or replace function public.notify_on_salary_setting() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_actor      uuid := auth.uid();
  v_actor_name text;
  v_emp_name   text;
  v_body       text;
  v_recip      uuid;
begin
  if v_actor is null then
    return new;
  end if;
  if tg_op = 'UPDATE' and old.monthly_salary = new.monthly_salary then
    return new;
  end if;
  v_actor_name := coalesce(public.profile_display_label(v_actor), 'စီမံသူ');
  v_emp_name   := coalesce(public.profile_display_label(new.user_id), 'ဝန်ထမ်း');

  if tg_op = 'INSERT' then
    v_body := v_emp_name || ' — '
      || to_char(new.monthly_salary, 'FM999,999,999,999') || ' ကျပ် (' || v_actor_name || ')';
  else
    v_body := v_emp_name || ' — '
      || to_char(old.monthly_salary, 'FM999,999,999,999') || ' → '
      || to_char(new.monthly_salary, 'FM999,999,999,999') || ' ကျပ် (' || v_actor_name || ')';
  end if;

  for v_recip in select public.om_recipients(v_actor) loop
    perform public.insert_notification(
      v_recip,
      'payroll_edit',
      'အခြေခံလစာ ပြောင်းလဲ',
      v_body,
      '/payroll',
      'high',
      'salary:' || new.user_id::text || ':' || extract(epoch from now())::bigint::text
    );
  end loop;

  return new;
end $$;

revoke all on function public.notify_on_salary_setting() from public, anon, authenticated;

drop trigger if exists salary_settings_notify on public.salary_settings;
create trigger salary_settings_notify
  after insert or update on public.salary_settings
  for each row execute function public.notify_on_salary_setting();

create or replace function public.notify_on_bonus_change() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_actor      uuid := auth.uid();
  v_actor_name text;
  v_emp_id     uuid := case when tg_op = 'DELETE' then old.user_id else new.user_id end;
  v_emp_name   text;
  v_kind       text;
  v_title      text;
  v_body       text;
  v_priority   text;
  v_tag        text;
  v_recip      uuid;
begin
  if v_actor is null then
    return case when tg_op = 'DELETE' then old else new end;
  end if;
  v_actor_name := coalesce(public.profile_display_label(v_actor), 'စီမံသူ');
  v_emp_name   := coalesce(public.profile_display_label(v_emp_id), 'ဝန်ထမ်း');

  if tg_op = 'INSERT' then
    v_kind     := 'payroll';
    v_title    := 'အပိုဆု ထည့်သွင်း';
    v_priority := 'normal';
    v_body     := v_emp_name || ' (' || new.month || ') — +'
      || to_char(new.amount, 'FM999,999,999,999') || ' ကျပ် (' || v_actor_name || ')'
      || case when nullif(btrim(coalesce(new.note, '')), '') is not null
              then ' · ' || btrim(new.note) else '' end;
    v_tag      := 'bonus:' || new.id::text;
  else
    v_kind     := 'payroll_delete';
    v_title    := 'အပိုဆု ဖျက်သိမ်း';
    v_priority := 'high';
    v_body     := v_emp_name || ' (' || old.month || ') — '
      || to_char(old.amount, 'FM999,999,999,999') || ' ကျပ် (' || v_actor_name || ')'
      || case when nullif(btrim(coalesce(old.change_reason, '')), '') is not null
              then ' — ' || btrim(old.change_reason) else '' end;
    v_tag      := 'bonus_del:' || old.id::text;
  end if;

  for v_recip in select public.om_recipients(v_actor) loop
    perform public.insert_notification(
      v_recip,
      v_kind,
      v_title,
      v_body,
      '/payroll',
      v_priority,
      v_tag
    );
  end loop;

  return case when tg_op = 'DELETE' then old else new end;
end $$;

revoke all on function public.notify_on_bonus_change() from public, anon, authenticated;

drop trigger if exists bonuses_notify on public.bonuses;
create trigger bonuses_notify
  after insert or delete on public.bonuses
  for each row execute function public.notify_on_bonus_change();

create or replace function public.notify_on_advance_change() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_actor      uuid := auth.uid();
  v_actor_name text;
  v_emp_id     uuid := case when tg_op = 'DELETE' then old.user_id else new.user_id end;
  v_emp_name   text;
  v_kind       text;
  v_title      text;
  v_body       text;
  v_priority   text;
  v_tag        text;
  v_recip      uuid;
begin
  if v_actor is null then
    return case when tg_op = 'DELETE' then old else new end;
  end if;
  v_actor_name := coalesce(public.profile_display_label(v_actor), 'စီမံသူ');
  v_emp_name   := coalesce(public.profile_display_label(v_emp_id), 'ဝန်ထမ်း');

  if tg_op = 'INSERT' then
    v_kind     := 'payroll';
    v_title    := 'ကြိုတင်ငွေ ထုတ်ပေး';
    v_priority := 'high';
    v_body     := v_emp_name || ' (' || new.advance_date::text || ') — '
      || to_char(new.amount, 'FM999,999,999,999') || ' ကျပ် (' || v_actor_name || ')'
      || case when nullif(btrim(coalesce(new.note, '')), '') is not null
              then ' · ' || btrim(new.note) else '' end;
    v_tag      := 'advance:' || new.id::text;
  else
    v_kind     := 'payroll_delete';
    v_title    := 'ကြိုတင်ငွေ ဖျက်သိမ်း';
    v_priority := 'high';
    v_body     := v_emp_name || ' (' || old.advance_date::text || ') — '
      || to_char(old.amount, 'FM999,999,999,999') || ' ကျပ် (' || v_actor_name || ')'
      || case when nullif(btrim(coalesce(old.change_reason, '')), '') is not null
              then ' — ' || btrim(old.change_reason) else '' end;
    v_tag      := 'advance_del:' || old.id::text;
  end if;

  for v_recip in select public.om_recipients(v_actor) loop
    perform public.insert_notification(
      v_recip,
      v_kind,
      v_title,
      v_body,
      '/payroll',
      v_priority,
      v_tag
    );
  end loop;

  return case when tg_op = 'DELETE' then old else new end;
end $$;

revoke all on function public.notify_on_advance_change() from public, anon, authenticated;

drop trigger if exists advances_notify on public.advances;
create trigger advances_notify
  after insert or delete on public.advances
  for each row execute function public.notify_on_advance_change();
