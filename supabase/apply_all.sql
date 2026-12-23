-- ============================================================
-- apply_all.sql -- GENERATED convenience file
-- Contains migrations 0001-0050 concatenated in filename order.
-- Regenerated: 2026-11-25. Do NOT edit by hand.
-- Paste this whole file ONCE into the Supabase SQL Editor of a
-- FRESH project and Run. (The individual files in migrations/
-- remain the source of truth.)
--
-- Files included (50):
--   0001_schema.sql
--   0002_rls.sql
--   0003_triggers.sql
--   0004_insert_date_guard.sql
--   0005_access_hardening.sql
--   0006_phase_a_parity.sql
--   0007_hard_delete_fix.sql
--   0008_hard_delete_fix2.sql
--   0009_phase_b_payroll_handover.sql
--   0010_audit_row_id_user_id.sql
--   0011_phase_c_notifications.sql
--   0012_scheduled_jobs.sql
--   0013_display_name.sql
--   0014_account_admin_rpcs.sql
--   0015_public_name_notify_escalation_dq_dedupe.sql
--   0016_live_parity_schema.sql
--   0017_collection_anomaly_prefs.sql
--   0018_owner_backdate_exception.sql
--   0019_deposit_insert_date_guard.sql
--   0020_report_aggregation.sql
--   0021_collections_aggregation.sql
--   0022_data_quality_scan.sql
--   0023_agent_stats_inventory_rpc.sql
--   0024_my_card_tier.sql
--   0025_data_quality_scan_ts_by.sql
--   0026_login_security.sql
--   0027_guard_symmetry.sql
--   0028_function_grant_sweep.sql
--   0029_agent_outstanding_caller_check.sql
--   0030_co_owner_create_user.sql
--   0031_agent_close_columns.sql
--   0032_archive_agent_instead_of_delete.sql
--   0033_agent_money_settings_month_lock.sql
--   0034_settlement_insert_via_closeout.sql
--   0035_owner_only_pin_reset.sql
--   0036_login_lockout_abuse.sql
--   0037_pin_function_search_path.sql
--   0038_definer_execute_grants.sql
--   0039_drop_agent_bottle_limit_trip_qty.sql
--   0040_card_tier_thresholds.sql
--   0041_received_by.sql
--   0042_damage_charges.sql
--   0043_notifications_realtime.sql
--   0044_om_notify_receiver_name.sql
--   0045_edit_own_rows_only.sql
--   0046_staff_own_visibility.sql
--   0047_entry_payment_link.sql
--   0048_edit_entries_expenses.sql
--   0049_bottle_only_collection.sql
--   0050_same_day_detection.sql
-- ============================================================

-- ============================================================
-- BEGIN MIGRATION: 0001_schema.sql
-- ============================================================
-- 0001_schema.sql — Water Factory Management System, Phase 1 schema
-- Apply in filename order in the Supabase SQL Editor (owner's own project).
-- Business timezone for all day logic: Asia/Yangon.

create extension if not exists pgcrypto;

create type user_role as enum ('owner', 'manager', 'staff', 'agent');

-- ---------------------------------------------------------------------------
-- Identity: one row per login, linked to Supabase Auth.
-- Login is username + PIN; the client maps username -> <username>@waterfactory.local
-- ---------------------------------------------------------------------------
create table profiles (
  id         uuid primary key references auth.users (id) on delete cascade,
  username   text not null unique,
  role       user_role not null,
  agent_id   uuid,                       -- set only when role = 'agent'
  active     boolean not null default true,
  created_at timestamptz not null default now()
);

-- ---------------------------------------------------------------------------
-- Agents (delivery agents). NOTE: no phone column here on purpose (SPEC rule 2).
-- ---------------------------------------------------------------------------
create table agents (
  id                  uuid primary key default gen_random_uuid(),
  code                text unique,
  name                text not null,
  address             text,
  deposit_per_bottle  integer not null default 0,   -- MMK per bottle, per-agent setting (SPEC rule 7)
  default_unit_price  integer not null default 0,   -- MMK, optional default delivery price
  active              boolean not null default true,
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now()
);

alter table profiles
  add constraint profiles_agent_fk foreign key (agent_id) references agents (id);

-- Phone numbers live here, under strict RLS (SPEC rule 2 fix).
create table agent_contacts (
  agent_id   uuid primary key references agents (id) on delete cascade,
  phone      text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- ---------------------------------------------------------------------------
-- Business records. created_at drives the same-day rule, so it is never
-- client-settable in practice (default now(), and the guard uses it as-is).
-- ---------------------------------------------------------------------------
create table daily_entries (              -- staff delivery entries
  id           uuid primary key default gen_random_uuid(),
  entry_date   date not null default (now() at time zone 'Asia/Yangon')::date,
  agent_id     uuid not null references agents (id),
  delivered_qty integer not null default 0 check (delivered_qty >= 0),
  returned_qty  integer not null default 0 check (returned_qty >= 0),
  unit_price   integer not null default 0 check (unit_price >= 0),   -- MMK
  amount       bigint  not null default 0 check (amount >= 0),       -- MMK
  notes        text,
  created_by   uuid references profiles (id),
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);

create table agent_payments (             -- collections from agents
  id           uuid primary key default gen_random_uuid(),
  payment_date date not null default (now() at time zone 'Asia/Yangon')::date,
  agent_id     uuid not null references agents (id),
  amount       bigint not null check (amount >= 0),                  -- MMK
  method       text not null default 'cash',
  notes        text,
  created_by   uuid references profiles (id),
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);

create table expense_categories (
  id         uuid primary key default gen_random_uuid(),
  name       text not null unique,
  created_at timestamptz not null default now()
);

create table expenses (
  id           uuid primary key default gen_random_uuid(),
  expense_date date not null default (now() at time zone 'Asia/Yangon')::date,
  category_id  uuid references expense_categories (id),
  title        text not null,
  amount       bigint not null check (amount >= 0),                  -- MMK
  notes        text,
  created_by   uuid references profiles (id),
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);

create table inventory_movements (        -- bottle stock movements
  id         uuid primary key default gen_random_uuid(),
  move_date  date not null default (now() at time zone 'Asia/Yangon')::date,
  agent_id   uuid references agents (id),          -- null = factory stock
  kind       text not null check (kind in ('in', 'out', 'adjust')),
  bottles    integer not null,
  notes      text,
  created_by uuid references profiles (id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table disputes (
  id         uuid primary key default gen_random_uuid(),
  agent_id   uuid not null references agents (id),
  message    text not null,
  status     text not null default 'open' check (status in ('open', 'replied', 'closed')),
  reply      text,
  replied_by uuid references profiles (id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- ---------------------------------------------------------------------------
-- Month locks: one row per locked month (first day of month, Yangon).
-- ---------------------------------------------------------------------------
create table month_locks (
  month     date primary key,
  locked_by uuid references profiles (id),
  locked_at timestamptz not null default now()
);

-- ---------------------------------------------------------------------------
-- Audit log: insert-only for everyone (SPEC rule 5). Written by trigger only.
-- row_id is text so non-uuid keys (e.g. month_locks.month) fit too.
-- ---------------------------------------------------------------------------
create table audit_log (
  id         bigint generated always as identity primary key,
  table_name text not null,
  row_id     text not null,
  action     text not null check (action in ('insert', 'update', 'delete')),
  old_data   jsonb,
  new_data   jsonb,
  actor      uuid,
  created_at timestamptz not null default now()
);

create table login_logs (
  id         bigint generated always as identity primary key,
  username   text not null,
  success    boolean not null,
  created_at timestamptz not null default now()
);

-- Key/value settings: factory_name, last_backup_at, ...
create table app_settings (
  key        text primary key,
  value      jsonb not null,
  updated_at timestamptz not null default now()
);

insert into app_settings (key, value) values
  ('factory_name', '"ရေသန့်စက်ရုံ"'::jsonb),
  ('last_backup_at', 'null'::jsonb)
on conflict (key) do nothing;

-- Push tokens (Phase 2 FCM wiring; table created now so the shape is stable).
create table push_tokens (
  id         uuid primary key default gen_random_uuid(),
  profile_id uuid not null references profiles (id) on delete cascade,
  token      text not null unique,
  platform   text,
  updated_at timestamptz not null default now()
);

create index daily_entries_agent_date_idx on daily_entries (agent_id, entry_date desc);
create index agent_payments_agent_date_idx on agent_payments (agent_id, payment_date desc);
create index expenses_date_idx on expenses (expense_date desc);
create index audit_log_table_row_idx on audit_log (table_name, row_id);
create index audit_log_created_idx on audit_log (created_at desc);

-- END MIGRATION: 0001_schema.sql


-- ============================================================
-- BEGIN MIGRATION: 0002_rls.sql
-- ============================================================
-- 0002_rls.sql — Row Level Security. Every SPEC access rule lives here,
-- in the database, not only in the UI (SPEC: server-side enforcement mandatory).

-- ---------------------------------------------------------------------------
-- Helpers: the single source every policy uses.
-- ---------------------------------------------------------------------------
create or replace function app_role() returns user_role
language sql stable security definer set search_path = public as $$
  select role from profiles where id = auth.uid()
$$;

create or replace function app_agent_id() returns uuid
language sql stable security definer set search_path = public as $$
  select agent_id from profiles where id = auth.uid()
$$;

create or replace function is_owner_manager() returns boolean
language sql stable as $$
  select coalesce(app_role() in ('owner', 'manager'), false)
$$;

create or replace function is_staff_plus() returns boolean
language sql stable as $$
  select coalesce(app_role() in ('owner', 'manager', 'staff'), false)
$$;

-- ---------------------------------------------------------------------------
-- profiles: owner manages accounts; everyone sees their own row;
-- owner/manager see all rows (names + roles, no secrets stored here).
-- ---------------------------------------------------------------------------
alter table profiles enable row level security;

create policy profiles_select on profiles for select to authenticated
  using (is_owner_manager() or id = auth.uid());
create policy profiles_insert on profiles for insert to authenticated
  with check (app_role() = 'owner');
create policy profiles_update on profiles for update to authenticated
  using (app_role() = 'owner') with check (app_role() = 'owner');
-- No delete policy: accounts are deactivated (active=false), never deleted.

-- ---------------------------------------------------------------------------
-- agents: readable by staff+ (no phone data in this table, so this is safe)
-- and by an agent for their own row only. Writes: owner/manager.
-- ---------------------------------------------------------------------------
alter table agents enable row level security;

create policy agents_select on agents for select to authenticated
  using (is_staff_plus() or id = app_agent_id());
create policy agents_insert on agents for insert to authenticated
  with check (is_owner_manager());
create policy agents_update on agents for update to authenticated
  using (is_owner_manager()) with check (is_owner_manager());
-- No delete policy: agents are deactivated, never deleted (business history).

-- ---------------------------------------------------------------------------
-- agent_contacts: THE phone-number fix (SPEC rule 2).
-- owner/manager: all rows. agent: own row only. staff: NO policy = no access.
-- ---------------------------------------------------------------------------
alter table agent_contacts enable row level security;

create policy contacts_select on agent_contacts for select to authenticated
  using (is_owner_manager() or agent_id = app_agent_id());
create policy contacts_insert on agent_contacts for insert to authenticated
  with check (is_owner_manager());
create policy contacts_update on agent_contacts for update to authenticated
  using (is_owner_manager() or agent_id = app_agent_id())
  with check (is_owner_manager() or agent_id = app_agent_id());
-- No delete policy.

-- ---------------------------------------------------------------------------
-- daily_entries: staff+ read all; agent reads own. Writes staff+ only
-- (delivery entry is done by staff — SPEC rule 3). Same-day + month-lock
-- are enforced by triggers in 0003 for ALL roles.
-- ---------------------------------------------------------------------------
alter table daily_entries enable row level security;

create policy entries_select on daily_entries for select to authenticated
  using (is_staff_plus() or agent_id = app_agent_id());
create policy entries_insert on daily_entries for insert to authenticated
  with check (is_staff_plus());
create policy entries_update on daily_entries for update to authenticated
  using (is_staff_plus()) with check (is_staff_plus());
create policy entries_delete on daily_entries for delete to authenticated
  using (is_staff_plus());

-- ---------------------------------------------------------------------------
-- agent_payments (collections): same shape as daily_entries.
-- ---------------------------------------------------------------------------
alter table agent_payments enable row level security;

create policy payments_select on agent_payments for select to authenticated
  using (is_staff_plus() or agent_id = app_agent_id());
create policy payments_insert on agent_payments for insert to authenticated
  with check (is_staff_plus());
create policy payments_update on agent_payments for update to authenticated
  using (is_staff_plus()) with check (is_staff_plus());
create policy payments_delete on agent_payments for delete to authenticated
  using (is_staff_plus());

-- ---------------------------------------------------------------------------
-- expenses: owner/manager only (management data). Categories readable by
-- staff+ so entry forms can list them; managed by owner/manager.
-- ---------------------------------------------------------------------------
alter table expenses enable row level security;

create policy expenses_select on expenses for select to authenticated
  using (is_owner_manager());
create policy expenses_insert on expenses for insert to authenticated
  with check (is_owner_manager());
create policy expenses_update on expenses for update to authenticated
  using (is_owner_manager()) with check (is_owner_manager());
create policy expenses_delete on expenses for delete to authenticated
  using (is_owner_manager());

alter table expense_categories enable row level security;

create policy categories_select on expense_categories for select to authenticated
  using (is_staff_plus());
create policy categories_insert on expense_categories for insert to authenticated
  with check (is_owner_manager());
create policy categories_update on expense_categories for update to authenticated
  using (is_owner_manager()) with check (is_owner_manager());

-- ---------------------------------------------------------------------------
-- inventory_movements: staff+ read all; agent reads rows tied to them.
-- Writes staff+ (triggers enforce same-day + month lock).
-- ---------------------------------------------------------------------------
alter table inventory_movements enable row level security;

create policy inventory_select on inventory_movements for select to authenticated
  using (is_staff_plus() or agent_id = app_agent_id());
create policy inventory_insert on inventory_movements for insert to authenticated
  with check (is_staff_plus());
create policy inventory_update on inventory_movements for update to authenticated
  using (is_staff_plus()) with check (is_staff_plus());
create policy inventory_delete on inventory_movements for delete to authenticated
  using (is_staff_plus());

-- ---------------------------------------------------------------------------
-- disputes: agent raises and reads own; owner/manager read/reply to all.
-- staff have no access.
-- ---------------------------------------------------------------------------
alter table disputes enable row level security;

create policy disputes_select on disputes for select to authenticated
  using (is_owner_manager() or agent_id = app_agent_id());
create policy disputes_insert on disputes for insert to authenticated
  with check (is_owner_manager() or agent_id = app_agent_id());
create policy disputes_update on disputes for update to authenticated
  using (is_owner_manager() or agent_id = app_agent_id())
  with check (is_owner_manager() or agent_id = app_agent_id());

-- ---------------------------------------------------------------------------
-- month_locks: readable by all authenticated users (the app shows lock state).
-- Interim default (SPEC TBD): owner+manager may lock; only owner may unlock
-- (delete the row). Both actions are audited by trigger.
-- ---------------------------------------------------------------------------
alter table month_locks enable row level security;

create policy locks_select on month_locks for select to authenticated using (true);
create policy locks_insert on month_locks for insert to authenticated
  with check (is_owner_manager());
create policy locks_delete on month_locks for delete to authenticated
  using (app_role() = 'owner');

-- ---------------------------------------------------------------------------
-- audit_log: SELECT owner/manager only. NO insert/update/delete policies for
-- any client role — rows are written by the security-definer trigger only,
-- and can never be edited or deleted through the API (SPEC rule 5).
-- ---------------------------------------------------------------------------
alter table audit_log enable row level security;

create policy audit_select on audit_log for select to authenticated
  using (is_owner_manager());

-- ---------------------------------------------------------------------------
-- login_logs: anyone may append an attempt (login happens pre-auth);
-- only the owner may read the history.
-- ---------------------------------------------------------------------------
alter table login_logs enable row level security;

create policy login_logs_insert on login_logs for insert to anon, authenticated
  with check (true);
create policy login_logs_select on login_logs for select to authenticated
  using (app_role() = 'owner');

-- ---------------------------------------------------------------------------
-- app_settings: readable by all authenticated users (factory name, backup
-- state); writable by the owner only.
-- ---------------------------------------------------------------------------
alter table app_settings enable row level security;

create policy settings_select on app_settings for select to authenticated using (true);
create policy settings_update on app_settings for update to authenticated
  using (app_role() = 'owner') with check (app_role() = 'owner');
create policy settings_insert on app_settings for insert to authenticated
  with check (app_role() = 'owner');

-- ---------------------------------------------------------------------------
-- push_tokens (Phase 2): a user manages their own device tokens;
-- owner/manager may read all (needed to send notifications).
-- ---------------------------------------------------------------------------
alter table push_tokens enable row level security;

create policy tokens_select on push_tokens for select to authenticated
  using (is_owner_manager() or profile_id = auth.uid());
create policy tokens_insert on push_tokens for insert to authenticated
  with check (profile_id = auth.uid());
create policy tokens_update on push_tokens for update to authenticated
  using (profile_id = auth.uid()) with check (profile_id = auth.uid());
create policy tokens_delete on push_tokens for delete to authenticated
  using (profile_id = auth.uid());

-- END MIGRATION: 0002_rls.sql


-- ============================================================
-- BEGIN MIGRATION: 0003_triggers.sql
-- ============================================================
-- 0003_triggers.sql — Rule triggers: audit, same-day, month lock, updated_at.
-- These fire for EVERY role, Owner included (SPEC rules 4, 5, 6 — the old
-- app's silent Owner exemptions are deliberately NOT reproduced here).

-- ---------------------------------------------------------------------------
-- updated_at maintenance
-- ---------------------------------------------------------------------------
create or replace function set_updated_at() returns trigger
language plpgsql as $$
begin
  new.updated_at = now();
  return new;
end $$;

create trigger agents_updated before update on agents
  for each row execute function set_updated_at();
create trigger contacts_updated before update on agent_contacts
  for each row execute function set_updated_at();
create trigger entries_updated before update on daily_entries
  for each row execute function set_updated_at();
create trigger payments_updated before update on agent_payments
  for each row execute function set_updated_at();
create trigger expenses_updated before update on expenses
  for each row execute function set_updated_at();
create trigger inventory_updated before update on inventory_movements
  for each row execute function set_updated_at();
create trigger disputes_updated before update on disputes
  for each row execute function set_updated_at();

-- ---------------------------------------------------------------------------
-- Audit: full before/after images, written as definer so the insert succeeds
-- despite audit_log having no client INSERT policy (SPEC rule 5).
-- ---------------------------------------------------------------------------
create or replace function audit_row_change() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_row_id text;
begin
  v_row_id := coalesce((to_jsonb(coalesce(new, old)) ->> 'id'),
                       (to_jsonb(coalesce(new, old)) ->> 'month'),
                       (to_jsonb(coalesce(new, old)) ->> 'agent_id'));
  if tg_op = 'INSERT' then
    insert into audit_log (table_name, row_id, action, old_data, new_data, actor)
    values (tg_table_name, v_row_id, 'insert', null, to_jsonb(new), auth.uid());
    return new;
  elsif tg_op = 'UPDATE' then
    insert into audit_log (table_name, row_id, action, old_data, new_data, actor)
    values (tg_table_name, v_row_id, 'update', to_jsonb(old), to_jsonb(new), auth.uid());
    return new;
  else
    insert into audit_log (table_name, row_id, action, old_data, new_data, actor)
    values (tg_table_name, v_row_id, 'delete', to_jsonb(old), null, auth.uid());
    return old;
  end if;
end $$;

create trigger agents_audit after insert or update or delete on agents
  for each row execute function audit_row_change();
create trigger contacts_audit after insert or update or delete on agent_contacts
  for each row execute function audit_row_change();
create trigger entries_audit after insert or update or delete on daily_entries
  for each row execute function audit_row_change();
create trigger payments_audit after insert or update or delete on agent_payments
  for each row execute function audit_row_change();
create trigger expenses_audit after insert or update or delete on expenses
  for each row execute function audit_row_change();
create trigger categories_audit after insert or update or delete on expense_categories
  for each row execute function audit_row_change();
create trigger inventory_audit after insert or update or delete on inventory_movements
  for each row execute function audit_row_change();
create trigger disputes_audit after insert or update or delete on disputes
  for each row execute function audit_row_change();
create trigger locks_audit after insert or update or delete on month_locks
  for each row execute function audit_row_change();

-- ---------------------------------------------------------------------------
-- Same-day rule (SPEC rule 4): UPDATE/DELETE allowed only when the row was
-- created on the current Asia/Yangon calendar day. Applies to ALL roles.
-- ---------------------------------------------------------------------------
create or replace function guard_same_day_edit() returns trigger
language plpgsql as $$
begin
  if (old.created_at at time zone 'Asia/Yangon')::date
     <> (now() at time zone 'Asia/Yangon')::date then
    raise exception 'same_day_only: records can only be edited or deleted on the day they were created';
  end if;
  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end $$;

create trigger entries_same_day before update or delete on daily_entries
  for each row execute function guard_same_day_edit();
create trigger payments_same_day before update or delete on agent_payments
  for each row execute function guard_same_day_edit();
create trigger expenses_same_day before update or delete on expenses
  for each row execute function guard_same_day_edit();
create trigger inventory_same_day before update or delete on inventory_movements
  for each row execute function guard_same_day_edit();

-- ---------------------------------------------------------------------------
-- Month lock (SPEC rule 6): no INSERT/UPDATE/DELETE into a locked month,
-- for ANY role. The business month comes from the row's business date.
-- ---------------------------------------------------------------------------
create or replace function guard_month_lock() returns trigger
language plpgsql as $$
declare
  v_date_field text := tg_argv[0];
  v_old_month date;
  v_new_month date;
begin
  if tg_op in ('UPDATE', 'DELETE') then
    v_old_month := date_trunc('month', (to_jsonb(old) ->> v_date_field)::date)::date;
    if exists (select 1 from month_locks where month = v_old_month) then
      raise exception 'month_locked: % is locked', v_old_month;
    end if;
  end if;
  if tg_op in ('INSERT', 'UPDATE') then
    v_new_month := date_trunc('month', (to_jsonb(new) ->> v_date_field)::date)::date;
    if exists (select 1 from month_locks where month = v_new_month) then
      raise exception 'month_locked: % is locked', v_new_month;
    end if;
    return new;
  end if;
  return old;
end $$;

create trigger entries_month_lock before insert or update or delete on daily_entries
  for each row execute function guard_month_lock('entry_date');
create trigger payments_month_lock before insert or update or delete on agent_payments
  for each row execute function guard_month_lock('payment_date');
create trigger expenses_month_lock before insert or update or delete on expenses
  for each row execute function guard_month_lock('expense_date');
create trigger inventory_month_lock before insert or update or delete on inventory_movements
  for each row execute function guard_month_lock('move_date');

-- END MIGRATION: 0003_triggers.sql


-- ============================================================
-- BEGIN MIGRATION: 0004_insert_date_guard.sql
-- ============================================================
-- 0004_insert_date_guard.sql — New records must be dated today.
--
-- QA finding 2026-11-03: the same-day guard (0003) covered UPDATE/DELETE
-- only, so a client could INSERT a record backdated to any unlocked past
-- day — silently rewriting history that was never visible on its own day.
-- This guard closes that hole for every role, Owner included: the date
-- column of a newly inserted record must equal the current Asia/Yangon
-- calendar day. (Reversible by dropping these four triggers if the
-- business ever wants next-morning backfill instead.)

create or replace function guard_insert_today() returns trigger
language plpgsql as $$
declare
  v_date date;
begin
  v_date := (to_jsonb(new) ->> tg_argv[0])::date;
  if v_date is distinct from (now() at time zone 'Asia/Yangon')::date then
    raise exception 'same_day_only: % must be today (Asia/Yangon)', tg_argv[0]
      using errcode = 'P0001';
  end if;
  return new;
end $$;

create trigger entries_insert_today before insert on daily_entries
  for each row execute function guard_insert_today('entry_date');
create trigger payments_insert_today before insert on agent_payments
  for each row execute function guard_insert_today('payment_date');
create trigger expenses_insert_today before insert on expenses
  for each row execute function guard_insert_today('expense_date');
create trigger inventory_insert_today before insert on inventory_movements
  for each row execute function guard_insert_today('move_date');

-- END MIGRATION: 0004_insert_date_guard.sql


-- ============================================================
-- BEGIN MIGRATION: 0005_access_hardening.sql
-- ============================================================
-- 0005_access_hardening.sql — Fixes from the 2026-11-03 code review.
--
-- C1: deactivated accounts (profiles.active = false) kept full data access
--     because the RLS helpers never looked at `active`. The helpers now
--     return NULL for inactive profiles, so every policy fails closed.
-- H3: created_at / created_by were client-settable on INSERT, which made
--     the same-day rule forgeable. A BEFORE INSERT trigger now forces
--     both columns to server values on the money-bearing tables.
-- M1: agents could UPDATE their own disputes without column limits and
--     forge status/reply/replied_by. Dispute updates are now
--     owner/manager only (agents raise and read; management responds).
-- M3: profiles and app_settings changes were not audited. They now are,
--     and the audit row_id also understands app_settings' `key` column.

-- C1 ---------------------------------------------------------------------
create or replace function app_role() returns user_role
language sql stable security definer set search_path = public as $$
  select role from profiles where id = auth.uid() and active
$$;

create or replace function app_agent_id() returns uuid
language sql stable security definer set search_path = public as $$
  select agent_id from profiles where id = auth.uid() and active
$$;

-- H3 ---------------------------------------------------------------------
create or replace function force_insert_attribution() returns trigger
language plpgsql as $$
begin
  new := jsonb_populate_record(new, jsonb_build_object(
    'created_at', now(),
    'created_by', auth.uid()
  ));
  return new;
end $$;

create trigger entries_attribution before insert on daily_entries
  for each row execute function force_insert_attribution();
create trigger payments_attribution before insert on agent_payments
  for each row execute function force_insert_attribution();
create trigger expenses_attribution before insert on expenses
  for each row execute function force_insert_attribution();
create trigger inventory_attribution before insert on inventory_movements
  for each row execute function force_insert_attribution();

-- M1 ---------------------------------------------------------------------
drop policy disputes_update on disputes;
create policy disputes_update on disputes for update to authenticated
  using (is_owner_manager()) with check (is_owner_manager());

-- M3 ---------------------------------------------------------------------
create or replace function audit_row_change() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_row_id text;
begin
  v_row_id := coalesce((to_jsonb(coalesce(new, old)) ->> 'id'),
                       (to_jsonb(coalesce(new, old)) ->> 'month'),
                       (to_jsonb(coalesce(new, old)) ->> 'agent_id'),
                       (to_jsonb(coalesce(new, old)) ->> 'key'));
  if tg_op = 'INSERT' then
    insert into audit_log (table_name, row_id, action, old_data, new_data, actor)
    values (tg_table_name, v_row_id, 'insert', null, to_jsonb(new), auth.uid());
    return new;
  elsif tg_op = 'UPDATE' then
    insert into audit_log (table_name, row_id, action, old_data, new_data, actor)
    values (tg_table_name, v_row_id, 'update', to_jsonb(old), to_jsonb(new), auth.uid());
    return new;
  else
    insert into audit_log (table_name, row_id, action, old_data, new_data, actor)
    values (tg_table_name, v_row_id, 'delete', to_jsonb(old), null, auth.uid());
    return old;
  end if;
end $$;

create trigger profiles_audit after insert or update or delete on profiles
  for each row execute function audit_row_change();
create trigger settings_audit after insert or update or delete on app_settings
  for each row execute function audit_row_change();

-- END MIGRATION: 0005_access_hardening.sql


-- ============================================================
-- BEGIN MIGRATION: 0006_phase_a_parity.sql
-- ============================================================
-- 0006_phase_a_parity.sql — Phase A: old-app feature parity (data layer).
--
-- Adds: co_owner + multi-role (user_roles), login lockout (pin_attempts +
-- RPCs), agent bottle/credit limits + close-out state, agent_name snapshots,
-- per-entry cash collected + change_reason, deposits ledger (agent_deposits),
-- write-offs, settlements + finalize_closeout / hard_delete_agent RPCs,
-- entry price snapshot + bottle/credit limit guards, dispute record links,
-- fixed expense categories + new settings keys, stock-move kinds.
--
-- Deliberate deviations from the old app (rebuild SPEC safeguards, kept):
-- month lock binds EVERYONE incl. Owner; edit/delete stays same-day for all
-- roles; new entries/payments/expenses must be dated today (0004).

-- ---------------------------------------------------------------------------
-- 1) Roles: co_owner + multi-role assignments
-- ---------------------------------------------------------------------------
alter type user_role add value if not exists 'co_owner';

create table if not exists user_roles (
  id         uuid primary key default gen_random_uuid(),
  profile_id uuid not null references profiles (id) on delete cascade,
  role       user_role not null,
  created_at timestamptz not null default now(),
  unique (profile_id, role)
);
alter table user_roles enable row level security;
create policy user_roles_select on user_roles for select to authenticated
  using (profile_id = auth.uid() or is_owner_manager());
create policy user_roles_insert on user_roles for insert to authenticated
  with check (app_role() = 'owner');
create policy user_roles_delete on user_roles for delete to authenticated
  using (app_role() = 'owner');

-- Effective-role check: primary role (profiles.role) OR an extra assigned
-- role; co_owner counts as manager everywhere (old-app rule).
create or replace function has_role(p_role user_role) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from profiles p
    where p.id = auth.uid() and p.active
      and (p.role = p_role
           or (p_role = 'manager' and p.role = 'co_owner')
           or exists (
             select 1 from user_roles ur
             where ur.profile_id = p.id
               and (ur.role = p_role or (p_role = 'manager' and ur.role = 'co_owner'))
           ))
  );
$$;

-- Rewire the shared helpers onto has_role so co_owner / extra roles apply
-- to every existing policy too.
create or replace function is_owner_manager() returns boolean
language sql stable security definer set search_path = public as $$
  select has_role('owner') or has_role('manager');
$$;
create or replace function is_staff_plus() returns boolean
language sql stable security definer set search_path = public as $$
  select has_role('owner') or has_role('manager') or has_role('staff');
$$;

-- ---------------------------------------------------------------------------
-- 2) Login lockout: 5 consecutive failures -> 15-minute lock (old-app rule)
-- ---------------------------------------------------------------------------
create table if not exists pin_attempts (
  username     text primary key,
  fails        integer not null default 0,
  locked_until timestamptz,
  updated_at   timestamptz not null default now()
);
alter table pin_attempts enable row level security;
-- No client policies: access only through the definer RPCs below.

create or replace function login_lock_status(p_username text) returns timestamptz
language sql security definer set search_path = public as $$
  select locked_until from pin_attempts
  where username = lower(p_username) and locked_until > now();
$$;

create or replace function record_login_failure(p_username text) returns timestamptz
language plpgsql security definer set search_path = public as $$
declare
  v_fails int;
  v_lock  timestamptz;
begin
  insert into pin_attempts (username, fails, updated_at)
  values (lower(p_username), 1, now())
  on conflict (username) do update
    set fails = case
                  when pin_attempts.locked_until is not null
                       and pin_attempts.locked_until <= now() then 1
                  else pin_attempts.fails + 1
                end,
        locked_until = case
                         when pin_attempts.locked_until is not null
                              and pin_attempts.locked_until <= now() then null
                         else pin_attempts.locked_until
                       end,
        updated_at = now()
  returning fails into v_fails;
  if v_fails >= 5 then
    update pin_attempts
      set locked_until = now() + interval '15 minutes', fails = 0, updated_at = now()
      where username = lower(p_username)
      returning locked_until into v_lock;
  end if;
  return v_lock;
end $$;

create or replace function clear_login_failures() returns void
language plpgsql security definer set search_path = public as $$
declare v_username text;
begin
  select username into v_username from profiles where id = auth.uid();
  if v_username is not null then
    delete from pin_attempts where username = lower(v_username);
  end if;
end $$;

grant execute on function login_lock_status(text) to anon, authenticated;
grant execute on function record_login_failure(text) to anon, authenticated;
grant execute on function clear_login_failures() to authenticated;

alter table login_logs add column if not exists user_agent text;

-- ---------------------------------------------------------------------------
-- 3) Agents: limits + close-out state
-- ---------------------------------------------------------------------------
alter table agents add column if not exists bottle_limit integer not null default 0;
alter table agents add column if not exists credit_limit bigint  not null default 0;
alter table agents add column if not exists closed_at  timestamptz;
alter table agents add column if not exists closed_by  uuid references profiles (id);

-- ---------------------------------------------------------------------------
-- 4) New tables: deposits ledger, write-offs, settlements
-- ---------------------------------------------------------------------------
create table agent_deposits (
  id               uuid primary key default gen_random_uuid(),
  agent_id         uuid not null references agents (id),
  agent_name       text,
  deposit_date     date not null default (now() at time zone 'Asia/Yangon')::date,
  bottles          integer not null check (bottles > 0),
  price_per_bottle integer not null check (price_per_bottle >= 0),
  amount           bigint  not null check (amount >= 0),
  note             text,
  created_by       uuid references profiles (id),
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now()
);

create table write_offs (
  id            uuid primary key default gen_random_uuid(),
  agent_id      uuid not null references agents (id),
  agent_name    text,
  writeoff_date date not null default (now() at time zone 'Asia/Yangon')::date,
  amount        bigint not null check (amount > 0),
  note          text not null,
  created_by    uuid references profiles (id),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);

create table agent_settlements (
  id                uuid primary key default gen_random_uuid(),
  agent_id          uuid not null unique references agents (id),
  agent_name        text,
  settle_date       date not null default (now() at time zone 'Asia/Yangon')::date,
  held_bottles      integer not null,
  returned_bottles  integer not null,
  missing_bottles   integer not null,
  current_price     integer not null,
  deposit_original  bigint not null,
  refund_amount     bigint not null,
  price_diff        bigint not null default 0,
  price_diff_kind   text not null default 'none'
                    check (price_diff_kind in ('none', 'extra_pay', 'price_drop')),
  forfeiture_income bigint not null default 0,
  net_refund        bigint not null default 0,
  agent_owes        bigint not null default 0,
  note              text,
  created_by        uuid references profiles (id),
  created_at        timestamptz not null default now()
);

alter table agent_deposits    enable row level security;
alter table write_offs        enable row level security;
alter table agent_settlements enable row level security;

create policy deposits_select on agent_deposits for select to authenticated
  using (is_owner_manager() or agent_id = app_agent_id());
create policy deposits_insert on agent_deposits for insert to authenticated
  with check (is_owner_manager());
create policy deposits_update on agent_deposits for update to authenticated
  using (is_owner_manager()) with check (is_owner_manager());
create policy deposits_delete on agent_deposits for delete to authenticated
  using (is_owner_manager());

create policy writeoffs_select on write_offs for select to authenticated
  using (is_owner_manager() or agent_id = app_agent_id());
create policy writeoffs_insert on write_offs for insert to authenticated
  with check (is_owner_manager());
create policy writeoffs_update on write_offs for update to authenticated
  using (is_owner_manager()) with check (is_owner_manager());
create policy writeoffs_delete on write_offs for delete to authenticated
  using (is_owner_manager());

create policy settlements_select on agent_settlements for select to authenticated
  using (is_owner_manager());
create policy settlements_insert on agent_settlements for insert to authenticated
  with check (is_owner_manager());
-- Settlements are immutable: no update/delete policies on purpose.

create index deposits_agent_idx     on agent_deposits (agent_id, deposit_date desc);
create index writeoffs_agent_idx    on write_offs (agent_id, writeoff_date desc);
create index settlements_agent_idx  on agent_settlements (agent_id);

-- ---------------------------------------------------------------------------
-- 5) Entries/payments upgrades: cash collected, change reason, name snapshot
-- ---------------------------------------------------------------------------
alter table daily_entries add column if not exists agent_name      text;
alter table daily_entries add column if not exists amount_collected bigint not null default 0
  check (amount_collected >= 0);
alter table daily_entries add column if not exists change_reason   text;
alter table agent_payments add column if not exists agent_name     text;
alter table agent_payments add column if not exists change_reason  text;

create or replace function fill_agent_name() returns trigger
language plpgsql as $$
begin
  if new.agent_id is not null then
    select name into new.agent_name from agents where id = new.agent_id;
  end if;
  return new;
end $$;

create trigger entries_fill_name before insert on daily_entries
  for each row execute function fill_agent_name();
create trigger payments_fill_name before insert on agent_payments
  for each row execute function fill_agent_name();
create trigger deposits_fill_name before insert on agent_deposits
  for each row execute function fill_agent_name();
create trigger writeoffs_fill_name before insert on write_offs
  for each row execute function fill_agent_name();
create trigger settlements_fill_name before insert on agent_settlements
  for each row execute function fill_agent_name();

update daily_entries e set agent_name = a.name
  from agents a where e.agent_id = a.id and e.agent_name is null;
update agent_payments p set agent_name = a.name
  from agents a where p.agent_id = a.id and p.agent_name is null;

-- ---------------------------------------------------------------------------
-- 6) Outstanding balance + entry guards (price snapshot, limits)
-- ---------------------------------------------------------------------------
create or replace function agent_outstanding(p_agent uuid) returns bigint
language sql stable security definer set search_path = public as $$
  select coalesce((
           select sum(delivered_qty::bigint * unit_price - amount_collected)
           from daily_entries where agent_id = p_agent), 0)
       - coalesce((select sum(amount) from agent_payments where agent_id = p_agent), 0)
       - coalesce((select sum(amount) from write_offs    where agent_id = p_agent), 0);
$$;
grant execute on function agent_outstanding(uuid) to authenticated;

create or replace function entries_before_write() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_agent       agents%rowtype;
  v_held        integer;
  v_dep_bottles integer;
  v_due         bigint;
  v_old_due     bigint := 0;
begin
  select * into v_agent from agents where id = new.agent_id;
  if v_agent.id is null then
    raise exception 'agent_not_found';
  end if;
  if v_agent.closed_at is not null then
    raise exception 'agent_closed: this agent has been closed out';
  end if;

  -- Unit price is a snapshot of the agent's price at entry time (insert
  -- only; history is never rewritten by later price changes).
  if tg_op = 'INSERT' then
    new.unit_price := v_agent.default_unit_price;
  end if;
  new.amount := new.delivered_qty::bigint * new.unit_price;

  -- Bottle caps: explicit bottle_limit, and deposit coverage when the
  -- agent pays a per-bottle deposit.
  select coalesce(sum(delivered_qty - returned_qty), 0) into v_held
    from daily_entries
    where agent_id = new.agent_id and (tg_op = 'INSERT' or id <> new.id);
  v_held := v_held + (new.delivered_qty - new.returned_qty);

  if v_agent.bottle_limit > 0 and v_held > v_agent.bottle_limit then
    raise exception 'bottle_limit: exceeds the bottle limit by % bottles',
      v_held - v_agent.bottle_limit;
  end if;

  if v_agent.deposit_per_bottle > 0 then
    select coalesce(sum(bottles), 0) into v_dep_bottles
      from agent_deposits where agent_id = new.agent_id;
    if v_held > v_dep_bottles then
      raise exception 'deposit_limit: exceeds deposit bottles by % — top-up % MMK needed',
        v_held - v_dep_bottles,
        (v_held - v_dep_bottles) * v_agent.deposit_per_bottle;
    end if;
  end if;

  -- Credit limit binds staff saves only; an Owner/Manager save is the
  -- approval (old-app rule).
  if app_role() = 'staff' and v_agent.credit_limit > 0 then
    v_due := new.delivered_qty::bigint * new.unit_price - new.amount_collected;
    if tg_op = 'UPDATE' then
      v_old_due := old.delivered_qty::bigint * old.unit_price - old.amount_collected;
    end if;
    if agent_outstanding(new.agent_id) - v_old_due + v_due > v_agent.credit_limit then
      raise exception 'credit_limit: agent debt would exceed the credit limit';
    end if;
  end if;

  return new;
end $$;

create trigger entries_before_write before insert or update on daily_entries
  for each row execute function entries_before_write();

-- ---------------------------------------------------------------------------
-- 7) Close-out: finalize + hard delete (old-app settlement math, exact)
-- ---------------------------------------------------------------------------
create or replace function finalize_closeout(
  p_agent uuid, p_returned integer, p_current_price integer, p_note text
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_agent     agents%rowtype;
  v_held      integer;
  v_dep_btls  integer;
  v_dep_amt   bigint;
  v_avg       numeric;
  v_missing   integer;
  v_missing_dep   integer;
  v_returned_dep  integer;
  v_orig_ret  numeric;
  v_curr_ret  numeric;
  v_rose      boolean;
  v_refund    bigint;
  v_diff      bigint;
  v_kind      text;
  v_forfeit   bigint;
  v_net       numeric;
  v_row       agent_settlements%rowtype;
  v_cat_id    uuid;
  v_today     date := (now() at time zone 'Asia/Yangon')::date;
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

  select coalesce(sum(delivered_qty - returned_qty), 0) into v_held
    from daily_entries where agent_id = p_agent;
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

  -- Settlement math — identical to the old app's settlement.ts.
  v_missing      := greatest(v_held - p_returned, 0);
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

  if v_diff > 0 then
    select id into v_cat_id from expense_categories where name = 'ဗူးအပေါင် ဈေးကွာ';
    insert into expenses (expense_date, category_id, title, amount, notes, created_by)
    values (
      v_today, v_cat_id,
      v_agent.name || ' — ' || case when v_kind = 'extra_pay'
                                    then 'ဈေးတက်၍ အပိုပြန်ပေး'
                                    else 'ဈေးကျ၍ မူလအပေါင်အပြည့်ပြန်အမ်း' end,
      v_diff,
      'Agent close-out price difference',
      auth.uid()
    );
  end if;

  update agents
    set closed_at = now(), closed_by = auth.uid(), active = false
    where id = p_agent;

  return to_jsonb(v_row);
end $$;
grant execute on function finalize_closeout(uuid, integer, integer, text) to authenticated;

-- Owner-only permanent delete of a CLOSED agent. Child rows keep their
-- agent_name snapshot; their agent_id is set null by the FKs below.
create or replace function hard_delete_agent(p_agent uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if app_role() <> 'owner' then
    raise exception 'forbidden: owner only';
  end if;
  if not exists (select 1 from agent_settlements where agent_id = p_agent) then
    raise exception 'not_settled: စာရင်းမပိတ်ရသေးပါ';
  end if;
  delete from agents where id = p_agent;
end $$;
grant execute on function hard_delete_agent(uuid) to authenticated;

-- FK behaviour: child rows survive an agent hard-delete via SET NULL.
alter table daily_entries   drop constraint daily_entries_agent_id_fkey;
alter table daily_entries   add constraint daily_entries_agent_id_fkey
  foreign key (agent_id) references agents (id) on delete set null;
alter table daily_entries   alter column agent_id drop not null;
alter table agent_payments  drop constraint agent_payments_agent_id_fkey;
alter table agent_payments  add constraint agent_payments_agent_id_fkey
  foreign key (agent_id) references agents (id) on delete set null;
alter table agent_payments  alter column agent_id drop not null;
alter table agent_deposits  drop constraint agent_deposits_agent_id_fkey;
alter table agent_deposits  add constraint agent_deposits_agent_id_fkey
  foreign key (agent_id) references agents (id) on delete set null;
alter table agent_deposits  alter column agent_id drop not null;
alter table write_offs      drop constraint write_offs_agent_id_fkey;
alter table write_offs      add constraint write_offs_agent_id_fkey
  foreign key (agent_id) references agents (id) on delete set null;
alter table write_offs      alter column agent_id drop not null;
alter table agent_settlements drop constraint agent_settlements_agent_id_fkey;
alter table agent_settlements add constraint agent_settlements_agent_id_fkey
  foreign key (agent_id) references agents (id) on delete set null;
alter table agent_settlements alter column agent_id drop not null;
alter table profiles        drop constraint profiles_agent_fk;
alter table profiles        add constraint profiles_agent_fk
  foreign key (agent_id) references agents (id) on delete set null;

-- ---------------------------------------------------------------------------
-- 8) Shared triggers on the new tables (attribution, updated_at, audit,
--    month lock)
-- ---------------------------------------------------------------------------
create trigger deposits_attribution before insert on agent_deposits
  for each row execute function force_insert_attribution();
create trigger writeoffs_attribution before insert on write_offs
  for each row execute function force_insert_attribution();
create trigger settlements_attribution before insert on agent_settlements
  for each row execute function force_insert_attribution();

create trigger deposits_updated before update on agent_deposits
  for each row execute function set_updated_at();
create trigger writeoffs_updated before update on write_offs
  for each row execute function set_updated_at();

create trigger deposits_audit after insert or update or delete on agent_deposits
  for each row execute function audit_row_change();
create trigger writeoffs_audit after insert or update or delete on write_offs
  for each row execute function audit_row_change();
create trigger settlements_audit after insert or update or delete on agent_settlements
  for each row execute function audit_row_change();
create trigger user_roles_audit after insert or update or delete on user_roles
  for each row execute function audit_row_change();

create trigger deposits_month_lock before insert or update or delete on agent_deposits
  for each row execute function guard_month_lock('deposit_date');
create trigger writeoffs_month_lock before insert or update or delete on write_offs
  for each row execute function guard_month_lock('writeoff_date');
create trigger settlements_month_lock before insert or update or delete on agent_settlements
  for each row execute function guard_month_lock('settle_date');

-- ---------------------------------------------------------------------------
-- 9) Disputes: link to the disputed record (one open dispute per record)
-- ---------------------------------------------------------------------------
alter table disputes add column if not exists kind           text
  check (kind in ('entry', 'payment'));
alter table disputes add column if not exists record_id      uuid;
alter table disputes add column if not exists record_date    date;
alter table disputes add column if not exists record_summary text;
create unique index if not exists disputes_one_open_per_record
  on disputes (record_id) where status = 'open' and record_id is not null;

-- ---------------------------------------------------------------------------
-- 10) Stock-move kinds (old app: produce / purchase / damage) + seeds
-- ---------------------------------------------------------------------------
alter table inventory_movements drop constraint if exists inventory_movements_kind_check;
alter table inventory_movements add constraint inventory_movements_kind_check
  check (kind in ('produce', 'purchase', 'damage', 'in', 'out', 'adjust'));

insert into expense_categories (name) values
  ('ကားဆီဖိုး'), ('ကား'), ('ရေသန့်စက်'), ('စက်ရုံ'),
  ('ဆက်သွယ်ရေး'), ('ပြုပြင်ထိန်းသိမ်းမှု'), ('အခြား'),
  ('ဗူးအပေါင် ဈေးကွာ')
on conflict (name) do nothing;

insert into app_settings (key, value) values
  ('factory_phone', '""'::jsonb),
  ('factory_address', '""'::jsonb),
  ('default_price_per_bottle', '0'::jsonb),
  ('default_deposit_per_bottle', '0'::jsonb),
  ('refresh_seconds', '30'::jsonb)
on conflict (key) do nothing;

-- END MIGRATION: 0006_phase_a_parity.sql


-- ============================================================
-- BEGIN MIGRATION: 0007_hard_delete_fix.sql
-- ============================================================
-- 0007_hard_delete_fix.sql — Fix hard_delete_agent (found in Phase A tests).
--
-- Problem: deleting an agent fires ON DELETE SET NULL on child tables,
-- which fires the child tables' BEFORE UPDATE triggers (entries_before_write
-- raised 'agent_not_found' on the nulled row; the same-day and month-lock
-- guards would also block the cascade for older rows).
--
-- Fix: the RPC detaches child rows itself with triggers temporarily
-- disabled (session_replication_role = replica, local to this transaction),
-- then deletes the agent normally so the agent's own DELETE is audited.
-- Child rows keep their agent_name snapshots (old-app behaviour).

create or replace function hard_delete_agent(p_agent uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if app_role() <> 'owner' then
    raise exception 'forbidden: owner only';
  end if;
  if not exists (select 1 from agent_settlements where agent_id = p_agent) then
    raise exception 'not_settled: စာရင်းမပိတ်ရသေးပါ';
  end if;

  perform set_config('session_replication_role', 'replica', true);
  update daily_entries     set agent_id = null where agent_id = p_agent;
  update agent_payments    set agent_id = null where agent_id = p_agent;
  update agent_deposits    set agent_id = null where agent_id = p_agent;
  update write_offs        set agent_id = null where agent_id = p_agent;
  update agent_settlements set agent_id = null where agent_id = p_agent;
  update profiles          set agent_id = null where agent_id = p_agent;
  perform set_config('session_replication_role', 'origin', true);

  delete from agents where id = p_agent;
end $$;

-- Robustness: the entry guard ignores rows whose agent has been detached.
create or replace function entries_before_write() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_agent       agents%rowtype;
  v_held        integer;
  v_dep_bottles integer;
  v_due         bigint;
  v_old_due     bigint := 0;
begin
  if new.agent_id is null then
    return new;
  end if;
  select * into v_agent from agents where id = new.agent_id;
  if v_agent.id is null then
    raise exception 'agent_not_found';
  end if;
  if v_agent.closed_at is not null then
    raise exception 'agent_closed: this agent has been closed out';
  end if;

  if tg_op = 'INSERT' then
    new.unit_price := v_agent.default_unit_price;
  end if;
  new.amount := new.delivered_qty::bigint * new.unit_price;

  select coalesce(sum(delivered_qty - returned_qty), 0) into v_held
    from daily_entries
    where agent_id = new.agent_id and (tg_op = 'INSERT' or id <> new.id);
  v_held := v_held + (new.delivered_qty - new.returned_qty);

  if v_agent.bottle_limit > 0 and v_held > v_agent.bottle_limit then
    raise exception 'bottle_limit: exceeds the bottle limit by % bottles',
      v_held - v_agent.bottle_limit;
  end if;

  if v_agent.deposit_per_bottle > 0 then
    select coalesce(sum(bottles), 0) into v_dep_bottles
      from agent_deposits where agent_id = new.agent_id;
    if v_held > v_dep_bottles then
      raise exception 'deposit_limit: exceeds deposit bottles by % — top-up % MMK needed',
        v_held - v_dep_bottles,
        (v_held - v_dep_bottles) * v_agent.deposit_per_bottle;
    end if;
  end if;

  if app_role() = 'staff' and v_agent.credit_limit > 0 then
    v_due := new.delivered_qty::bigint * new.unit_price - new.amount_collected;
    if tg_op = 'UPDATE' then
      v_old_due := old.delivered_qty::bigint * old.unit_price - old.amount_collected;
    end if;
    if agent_outstanding(new.agent_id) - v_old_due + v_due > v_agent.credit_limit then
      raise exception 'credit_limit: agent debt would exceed the credit limit';
    end if;
  end if;

  return new;
end $$;

-- END MIGRATION: 0007_hard_delete_fix.sql


-- ============================================================
-- BEGIN MIGRATION: 0008_hard_delete_fix2.sql
-- ============================================================
-- 0008_hard_delete_fix2.sql — Replace the 0007 approach.
--
-- session_replication_role cannot be set from a Supabase function
-- (permission denied), so instead the two guard functions learn to
-- recognise the ON DELETE SET NULL cascade: an UPDATE whose ONLY change
-- is agent_id -> null (the agent hard-delete detaching the row). Such
-- updates pass the same-day and month-lock guards untouched; the row
-- keeps its agent_name snapshot, exactly like the old app.

create or replace function guard_same_day_edit() returns trigger
language plpgsql as $$
begin
  -- Agent hard-delete cascade: only agent_id was nulled -> allow.
  if tg_op = 'UPDATE'
     and (to_jsonb(old) ? 'agent_id')
     and (to_jsonb(old) ->> 'agent_id') is not null
     and (to_jsonb(new) ->> 'agent_id') is null
     and (to_jsonb(old) - 'agent_id' - 'updated_at')
         = (to_jsonb(new) - 'agent_id' - 'updated_at') then
    return new;
  end if;
  if (old.created_at at time zone 'Asia/Yangon')::date
     <> (now() at time zone 'Asia/Yangon')::date then
    raise exception 'same_day_only: records can only be edited or deleted on the day they were created';
  end if;
  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end $$;

create or replace function guard_month_lock() returns trigger
language plpgsql as $$
declare
  v_date_field text := tg_argv[0];
  v_old_month date;
  v_new_month date;
begin
  -- Agent hard-delete cascade: only agent_id was nulled -> allow.
  if tg_op = 'UPDATE'
     and (to_jsonb(old) ? 'agent_id')
     and (to_jsonb(old) ->> 'agent_id') is not null
     and (to_jsonb(new) ->> 'agent_id') is null
     and (to_jsonb(old) - 'agent_id' - 'updated_at')
         = (to_jsonb(new) - 'agent_id' - 'updated_at') then
    return new;
  end if;
  if tg_op in ('UPDATE', 'DELETE') then
    v_old_month := date_trunc('month', (to_jsonb(old) ->> v_date_field)::date)::date;
    if exists (select 1 from month_locks where month = v_old_month) then
      raise exception 'month_locked: % is locked', v_old_month;
    end if;
  end if;
  if tg_op in ('INSERT', 'UPDATE') then
    v_new_month := date_trunc('month', (to_jsonb(new) ->> v_date_field)::date)::date;
    if exists (select 1 from month_locks where month = v_new_month) then
      raise exception 'month_locked: % is locked', v_new_month;
    end if;
    return new;
  end if;
  return old;
end $$;

create or replace function hard_delete_agent(p_agent uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if app_role() <> 'owner' then
    raise exception 'forbidden: owner only';
  end if;
  if not exists (select 1 from agent_settlements where agent_id = p_agent) then
    raise exception 'not_settled: စာရင်းမပိတ်ရသေးပါ';
  end if;
  -- FKs are ON DELETE SET NULL; the guard bypasses above let the cascade
  -- updates through while the rows keep their agent_name snapshots.
  delete from agents where id = p_agent;
end $$;

-- END MIGRATION: 0008_hard_delete_fix2.sql


-- ============================================================
-- BEGIN MIGRATION: 0009_phase_b_payroll_handover.sql
-- ============================================================
-- 0009_phase_b_payroll_handover.sql — Phase B data layer: payroll + handover.
--
-- Payroll model (exact old-app rules, phase2.functions.ts computePayroll):
-- population = active users whose effective roles include staff/manager/
-- co_owner; base = salary_settings.monthly_salary; bonus = sum of the
-- month's bonuses; each advance deducts from the first payroll month >= its
-- advance month: installment amount per month when installment > 0, else the
-- whole remaining balance; paying writes one immutable payroll_runs row plus
-- advance_repayments rows, atomically, via the pay_month RPC.
-- Month columns are 'YYYY-MM' text (old-app shape); a dedicated guard keeps
-- locked months closed for bonuses / payroll_runs / advance_repayments.

create table salary_settings (
  user_id        uuid primary key references profiles (id) on delete cascade,
  monthly_salary bigint not null default 0 check (monthly_salary >= 0),
  updated_at     timestamptz not null default now()
);

create table advances (
  id           uuid primary key default gen_random_uuid(),
  user_id      uuid not null references profiles (id) on delete cascade,
  advance_date date not null default (now() at time zone 'Asia/Yangon')::date,
  amount       bigint not null check (amount > 0),
  installment  bigint not null default 0 check (installment >= 0),  -- 0 = one-shot
  note         text,
  created_by   uuid references profiles (id),
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);

create table bonuses (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null references profiles (id) on delete cascade,
  month      text not null check (month ~ '^\d{4}-\d{2}$'),
  amount     bigint not null check (amount > 0),
  note       text,
  created_by uuid references profiles (id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table payroll_runs (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null references profiles (id) on delete cascade,
  month      text not null check (month ~ '^\d{4}-\d{2}$'),
  base       bigint not null,
  bonus      bigint not null,
  deduction  bigint not null,
  net        bigint not null,
  created_by uuid references profiles (id),
  created_at timestamptz not null default now(),
  unique (user_id, month)
);

create table advance_repayments (
  id         uuid primary key default gen_random_uuid(),
  advance_id uuid not null references advances (id) on delete cascade,
  month      text not null check (month ~ '^\d{4}-\d{2}$'),
  amount     bigint not null check (amount > 0),
  created_at timestamptz not null default now()
);

create table cash_handovers (
  id            uuid primary key default gen_random_uuid(),
  handover_date date not null default (now() at time zone 'Asia/Yangon')::date,
  employee_id   uuid not null references profiles (id) on delete cascade,
  expected      bigint not null,
  received      bigint not null,
  note          text,
  received_by   uuid references profiles (id),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  unique (handover_date, employee_id)
);

alter table salary_settings    enable row level security;
alter table advances           enable row level security;
alter table bonuses            enable row level security;
alter table payroll_runs       enable row level security;
alter table advance_repayments enable row level security;
alter table cash_handovers     enable row level security;

create policy salary_select on salary_settings for select to authenticated using (is_owner_manager());
create policy salary_write  on salary_settings for insert to authenticated with check (is_owner_manager());
create policy salary_update on salary_settings for update to authenticated using (is_owner_manager()) with check (is_owner_manager());

create policy advances_select on advances for select to authenticated using (is_owner_manager());
create policy advances_write  on advances for insert to authenticated with check (is_owner_manager());
create policy advances_update on advances for update to authenticated using (is_owner_manager()) with check (is_owner_manager());
create policy advances_delete on advances for delete to authenticated using (is_owner_manager());

create policy bonuses_select on bonuses for select to authenticated using (is_owner_manager());
create policy bonuses_write  on bonuses for insert to authenticated with check (is_owner_manager());
create policy bonuses_update on bonuses for update to authenticated using (is_owner_manager()) with check (is_owner_manager());
create policy bonuses_delete on bonuses for delete to authenticated using (is_owner_manager());

create policy runs_select on payroll_runs for select to authenticated using (is_owner_manager());
-- payroll_runs rows are written by the pay_month RPC only (definer bypasses
-- RLS); no client insert/update/delete policies on purpose (immutable).

create policy repayments_select on advance_repayments for select to authenticated using (is_owner_manager());
-- advance_repayments likewise: RPC-written only.

create policy handover_select on cash_handovers for select to authenticated using (is_owner_manager());
create policy handover_write  on cash_handovers for insert to authenticated with check (is_owner_manager());
create policy handover_update on cash_handovers for update to authenticated using (is_owner_manager()) with check (is_owner_manager());
create policy handover_delete on cash_handovers for delete to authenticated using (is_owner_manager());

create index advances_user_idx   on advances (user_id, advance_date);
create index bonuses_user_month  on bonuses (user_id, month);
create index runs_user_month     on payroll_runs (user_id, month);
create index repayments_adv_idx  on advance_repayments (advance_id);
create index handover_date_idx   on cash_handovers (handover_date desc);

-- Month lock for 'YYYY-MM' text-month tables.
create or replace function guard_month_lock_text() returns trigger
language plpgsql as $$
declare
  v_field text := tg_argv[0];
  v_month date;
begin
  if tg_op in ('UPDATE', 'DELETE') then
    v_month := ((to_jsonb(old) ->> v_field) || '-01')::date;
    if exists (select 1 from month_locks where month = v_month) then
      raise exception 'month_locked: % is locked', to_char(v_month, 'YYYY-MM');
    end if;
  end if;
  if tg_op in ('INSERT', 'UPDATE') then
    v_month := ((to_jsonb(new) ->> v_field) || '-01')::date;
    if exists (select 1 from month_locks where month = v_month) then
      raise exception 'month_locked: % is locked', to_char(v_month, 'YYYY-MM');
    end if;
    return new;
  end if;
  return old;
end $$;

create trigger bonuses_month_lock before insert or update or delete on bonuses
  for each row execute function guard_month_lock_text('month');
create trigger runs_month_lock before insert or update or delete on payroll_runs
  for each row execute function guard_month_lock_text('month');
create trigger repayments_month_lock before insert or update or delete on advance_repayments
  for each row execute function guard_month_lock_text('month');
create trigger advances_month_lock before insert or update or delete on advances
  for each row execute function guard_month_lock('advance_date');
create trigger handovers_month_lock before insert or update or delete on cash_handovers
  for each row execute function guard_month_lock('handover_date');

-- Attribution / updated_at / audit.
create trigger advances_attribution before insert on advances
  for each row execute function force_insert_attribution();
create trigger bonuses_attribution before insert on bonuses
  for each row execute function force_insert_attribution();
create trigger handovers_attribution before insert on cash_handovers
  for each row execute function force_insert_attribution();

create trigger advances_updated before update on advances
  for each row execute function set_updated_at();
create trigger bonuses_updated before update on bonuses
  for each row execute function set_updated_at();
create trigger salary_updated before update on salary_settings
  for each row execute function set_updated_at();
create trigger handovers_updated before update on cash_handovers
  for each row execute function set_updated_at();

create trigger salary_audit after insert or update or delete on salary_settings
  for each row execute function audit_row_change();
create trigger advances_audit after insert or update or delete on advances
  for each row execute function audit_row_change();
create trigger bonuses_audit after insert or update or delete on bonuses
  for each row execute function audit_row_change();
create trigger runs_audit after insert or update or delete on payroll_runs
  for each row execute function audit_row_change();
create trigger repayments_audit after insert or update or delete on advance_repayments
  for each row execute function audit_row_change();
create trigger handovers_audit after insert or update or delete on cash_handovers
  for each row execute function audit_row_change();

-- Pay a month's salary for one user (atomic: run + repayments).
create or replace function pay_month(p_user uuid, p_month text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_base      bigint := 0;
  v_bonus     bigint := 0;
  v_deduction bigint := 0;
  v_run       payroll_runs%rowtype;
  r           record;
  v_paid      bigint;
  v_remaining bigint;
begin
  if not is_owner_manager() then
    raise exception 'forbidden: owner/manager only';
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
grant execute on function pay_month(uuid, text) to authenticated;

-- END MIGRATION: 0009_phase_b_payroll_handover.sql


-- ============================================================
-- BEGIN MIGRATION: 0010_audit_row_id_user_id.sql
-- ============================================================
-- 0010_audit_row_id_user_id.sql — audit_row_change() row_id fallback.
--
-- salary_settings (PK = user_id, no id/month/agent_id/key column) produced a
-- NULL audit row_id, which violated audit_log's NOT NULL and blocked the
-- insert entirely. Add user_id to the fallback chain.

create or replace function audit_row_change() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_row_id text;
begin
  v_row_id := coalesce((to_jsonb(coalesce(new, old)) ->> 'id'),
                       (to_jsonb(coalesce(new, old)) ->> 'month'),
                       (to_jsonb(coalesce(new, old)) ->> 'agent_id'),
                       (to_jsonb(coalesce(new, old)) ->> 'user_id'),
                       (to_jsonb(coalesce(new, old)) ->> 'key'));
  if tg_op = 'INSERT' then
    insert into audit_log (table_name, row_id, action, old_data, new_data, actor)
    values (tg_table_name, v_row_id, 'insert', null, to_jsonb(new), auth.uid());
    return new;
  elsif tg_op = 'UPDATE' then
    insert into audit_log (table_name, row_id, action, old_data, new_data, actor)
    values (tg_table_name, v_row_id, 'update', to_jsonb(old), to_jsonb(new), auth.uid());
    return new;
  else
    insert into audit_log (table_name, row_id, action, old_data, new_data, actor)
    values (tg_table_name, v_row_id, 'delete', to_jsonb(old), null, auth.uid());
    return old;
  end if;
end $$;

-- END MIGRATION: 0010_audit_row_id_user_id.sql


-- ============================================================
-- BEGIN MIGRATION: 0011_phase_c_notifications.sql
-- ============================================================
-- 0011_phase_c_notifications.sql — Phase C data layer: in-app notifications.
--
-- Port of the old app's notification model (OLD-APP-INVENTORY §10):
-- notifications(id, user_id, kind, title, body, link, priority, tag, read_at),
-- notify_prefs(user_id, mode all/important, quiet_night), push_tokens.
-- Rows are generated by DB triggers on entries / payments / disputes so no
-- client can forge or skip them. Recipients: owner/manager/co_owner users
-- ("OM") for business events, and the agent's own linked user gets a receipt
-- for their deliveries and payments. The acting user is NOT notified about
-- their own action (deliberate: the old SQL lived in Lovable Cloud and is
-- not recoverable; self-notification is pure noise in the bell).
-- FCM sending is a separate later step (needs the Firebase service-account
-- secret); this migration only stores tokens + prefs for it.
-- digest / data_quality kinds are produced by scheduled jobs (later step);
-- the table already supports them.

create table notifications (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null references profiles (id) on delete cascade,
  kind       text not null,
  title      text not null,
  body       text not null default '',
  link       text not null default '/',
  priority   text not null default 'normal' check (priority in ('normal', 'high')),
  tag        text,
  read_at    timestamptz,
  created_at timestamptz not null default now()
);
create index notifications_user_idx on notifications (user_id, created_at desc);
create index notifications_unread_idx on notifications (user_id) where read_at is null;

create table notify_prefs (
  user_id     uuid primary key references profiles (id) on delete cascade,
  mode        text not null default 'all' check (mode in ('all', 'important')),
  quiet_night boolean not null default true,
  updated_at  timestamptz not null default now()
);

-- push_tokens already exists from 0001 (id, profile_id, token unique,
-- platform, updated_at) with own-row policies from 0002 — reused as-is.

alter table notifications enable row level security;
alter table notify_prefs  enable row level security;

-- Users see and mark only their own notifications. No client INSERT: rows
-- come from the SECURITY DEFINER generator triggers below.
create policy noti_select on notifications for select to authenticated
  using (user_id = auth.uid());
create policy noti_update on notifications for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy noti_delete on notifications for delete to authenticated
  using (user_id = auth.uid());

create policy prefs_select on notify_prefs for select to authenticated
  using (user_id = auth.uid());
create policy prefs_write on notify_prefs for insert to authenticated
  with check (user_id = auth.uid());
create policy prefs_update on notify_prefs for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());

create trigger prefs_updated before update on notify_prefs
  for each row execute function set_updated_at();

-- Recipients: active OM users (effective roles incl. co_owner as manager),
-- excluding the actor.
create or replace function om_recipients(p_actor uuid) returns setof uuid
language sql security definer set search_path = public as $$
  select p.id from profiles p
  where p.active
    and p.id is distinct from p_actor
    and (p.role in ('owner', 'manager', 'co_owner')
         or exists (select 1 from user_roles ur
                    where ur.profile_id = p.id
                      and ur.role in ('owner', 'manager', 'co_owner')))
$$;

create or replace function insert_notification(
  p_user uuid, p_kind text, p_title text, p_body text,
  p_link text, p_priority text, p_tag text
) returns void
language plpgsql security definer set search_path = public as $$
begin
  insert into notifications (user_id, kind, title, body, link, priority, tag)
  values (p_user, p_kind, p_title, p_body, p_link, p_priority, p_tag);
end $$;

-- Delivery entry -> OM notice + agent receipt.
create or replace function notify_on_entry() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_agent_user uuid;
  v_recip      uuid;
begin
  for v_recip in select om_recipients(new.created_by) loop
    perform insert_notification(
      v_recip, 'delivery', 'ရေပို့ မှတ်တမ်း အသစ်',
      coalesce(new.agent_name, '') || ' — ' || new.delivered_qty || ' ဗူး · '
        || to_char(new.amount, 'FM999,999,999') || ' ကျပ်',
      '/entries', 'normal',
      'delivery:' || new.agent_id || ':' || new.entry_date);
  end loop;

  select id into v_agent_user from profiles
   where agent_id = new.agent_id and active and id is distinct from new.created_by
   limit 1;
  if v_agent_user is not null then
    perform insert_notification(
      v_agent_user, 'receipt', 'ရေပို့ မှတ်တမ်း',
      new.entry_date::text || ' — ' || new.delivered_qty || ' ဗူး ပို့ပြီး · ငွေလက်ခံ '
        || to_char(new.amount_collected, 'FM999,999,999') || ' ကျပ် · ကြွေး '
        || to_char(greatest(new.amount - new.amount_collected, 0), 'FM999,999,999') || ' ကျပ်',
      '/my', 'normal',
      'delivery:' || new.agent_id || ':' || new.entry_date);
  end if;
  return new;
end $$;
create trigger entries_notify after insert on daily_entries
  for each row execute function notify_on_entry();

-- Payment -> OM notice + agent receipt.
create or replace function notify_on_payment() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_agent_user uuid;
  v_recip      uuid;
begin
  for v_recip in select om_recipients(new.created_by) loop
    perform insert_notification(
      v_recip, 'collection', 'ငွေ ကောက်ခံမှု',
      coalesce(new.agent_name, '') || ' — ' || to_char(new.amount, 'FM999,999,999') || ' ကျပ် ရရှိ',
      '/payments', 'normal', 'collection:' || new.agent_id || ':' || new.payment_date);
  end loop;

  select id into v_agent_user from profiles
   where agent_id = new.agent_id and active and id is distinct from new.created_by
   limit 1;
  if v_agent_user is not null then
    perform insert_notification(
      v_agent_user, 'receipt', 'ငွေ ပေးချေမှု မှတ်တမ်း',
      to_char(new.amount, 'FM999,999,999') || ' ကျပ် လက်ခံရရှိပါတယ်',
      '/my', 'normal', 'collection:' || new.agent_id || ':' || new.payment_date);
  end if;
  return new;
end $$;
create trigger payments_notify after insert on agent_payments
  for each row execute function notify_on_payment();

-- New dispute -> OM notice (high priority). The disputes table has no
-- created_by: the raiser is the profile linked to the dispute's agent.
create or replace function notify_on_dispute() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_recip uuid;
  v_actor uuid;
  v_name  text;
begin
  select id into v_actor from profiles where agent_id = new.agent_id limit 1;
  select name into v_name from agents where id = new.agent_id;
  for v_recip in select om_recipients(v_actor) loop
    perform insert_notification(
      v_recip, 'dispute', '⚠ အငြင်းပွားမှု အသစ်',
      coalesce(v_name, '') || ' — ' || left(coalesce(new.message, ''), 80),
      '/disputes', 'high', 'dispute:' || new.id);
  end loop;
  return new;
end $$;
create trigger disputes_notify after insert on disputes
  for each row execute function notify_on_dispute();

-- OM replies or closes -> tell the agent who raised it.
create or replace function notify_on_dispute_reply() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_agent_user uuid;
begin
  if (new.status in ('replied', 'closed') and old.status is distinct from new.status) then
    select id into v_agent_user from profiles
     where agent_id = new.agent_id and active limit 1;
    if v_agent_user is not null then
      perform insert_notification(
        v_agent_user, 'dispute_reply',
        case when new.status = 'replied' then 'အငြင်းပွားမှု ပြန်ဖြေရပါပြီ'
             else 'အငြင်းပွားမှု ပိတ်လိုက်ပါပြီ' end,
        coalesce(nullif(new.reply, ''),
                 'သင့် အငြင်းပွားမှုကို စစ်ဆေး ကိုင်တွယ်ပြီးပါပြီ'),
        '/disputes', 'normal', 'dispute:' || new.id);
    end if;
  end if;
  return new;
end $$;
create trigger disputes_reply_notify after update on disputes
  for each row execute function notify_on_dispute_reply();

-- END MIGRATION: 0011_phase_c_notifications.sql


-- ============================================================
-- BEGIN MIGRATION: 0012_scheduled_jobs.sql
-- ============================================================
-- 0012: Scheduled in-app jobs via pg_cron (Phase C).
--  * Daily digest: every evening 19:00 Yangon (12:30 UTC) each active
--    Owner/Manager gets a 'digest' notification with the day's figures,
--    computed from the ledger (never estimated). Users whose notify_prefs
--    mode is 'important' are skipped (digest is normal priority).
--  * Data-quality alerts: every morning 08:30 Yangon (02:00 UTC), if any
--    check fails, OM users get one 'data_quality' notification listing the
--    issues. Sent regardless of prefs mode (it is an alert, not a digest).
-- Both functions are idempotent per day (tag = kind + Yangon date).

create extension if not exists pg_cron;

create or replace function send_daily_digest() returns void
language plpgsql security definer set search_path = public as $$
declare
  v_today date := (now() at time zone 'Asia/Yangon')::date;
  v_bottles int;
  v_sales bigint;
  v_cash bigint;
  v_exp bigint;
  v_outstanding bigint;
  v_body text;
  v_recip uuid;
begin
  select coalesce(sum(delivered_qty), 0), coalesce(sum(amount), 0),
         coalesce(sum(amount_collected), 0)
    into v_bottles, v_sales, v_cash
    from daily_entries where entry_date = v_today;
  select coalesce(sum(amount), 0) into v_exp
    from expenses where expense_date = v_today;
  select coalesce((select sum(amount - amount_collected) from daily_entries), 0)
         - coalesce((select sum(amount) from agent_payments), 0)
    into v_outstanding;

  v_body :=
    'ဒီနေ့ ရေ ' || v_bottles || ' ဘူး ပို့ပြီး, ရောင်းရငွေ '
    || to_char(v_sales, 'FM999,999,999,999') || ' ကျပ်, လက်ခံရငွေ '
    || to_char(v_cash, 'FM999,999,999,999') || ' ကျပ်, ဒီနေ့ ကြွေးတိုး '
    || to_char(v_sales - v_cash, 'FM999,999,999,999') || ' ကျပ်, ကုန်ကျစရိတ် '
    || to_char(v_exp, 'FM999,999,999,999') || ' ကျပ်. ကြွေးကျန် စုစုပေါင်း '
    || to_char(v_outstanding, 'FM999,999,999,999') || ' ကျပ်';

  for v_recip in select om_recipients(null) loop
    if exists (select 1 from notify_prefs
               where user_id = v_recip and mode = 'important') then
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

create or replace function run_data_quality_alerts() returns void
language plpgsql security definer set search_path = public as $$
declare
  v_today date := (now() at time zone 'Asia/Yangon')::date;
  v_issues text[] := '{}';
  v_last_backup text;
  v_n int;
  v_body text;
  v_recip uuid;
begin
  select value #>> '{}' into v_last_backup
    from app_settings where key = 'last_backup_at';
  if v_last_backup is null
     or v_last_backup::timestamptz < now() - interval '7 days' then
    v_issues := v_issues || ('Backup နောက်ကျနေပါသည် (နောက်ဆုံး backup: '
      || coalesce(v_last_backup, 'မရှိသေး') || ')');
  end if;

  select count(*) into v_n from disputes
    where status = 'open' and created_at < now() - interval '7 days';
  if v_n > 0 then
    v_issues := v_issues || ('ရက် ၇ ရက်ကျော် ဖွင့်ထားဆဲ အငြင်းပွားမှု ' || v_n || ' ခု ရှိပါသည်');
  end if;

  select count(*) into v_n from daily_entries
    where unit_price is not null and amount <> delivered_qty * unit_price;
  if v_n > 0 then
    v_issues := v_issues || ('ပမာဏ မကိုက်ညီသော ရေပို့စာရင်း ' || v_n || ' ခု ရှိပါသည်');
  end if;

  if array_length(v_issues, 1) is null then
    return;
  end if;
  v_body := array_to_string(v_issues, ' ');

  for v_recip in select om_recipients(null) loop
    if exists (select 1 from notifications
               where user_id = v_recip and tag = 'dq-' || v_today) then
      continue;
    end if;
    perform insert_notification(v_recip, 'data_quality',
      'Data စစ်ဆေးမှု သတိပေးချက်', v_body, '/data-quality', 'high',
      'dq-' || v_today);
  end loop;
end $$;

-- Schedules (cron expressions are UTC). Replace any prior schedule of the
-- same name so re-applying this migration is safe.
do $$ begin perform cron.unschedule('wfms-daily-digest'); exception when others then null; end $$;
do $$ begin perform cron.unschedule('wfms-data-quality'); exception when others then null; end $$;
select cron.schedule('wfms-daily-digest', '30 12 * * *', $$select public.send_daily_digest()$$);
select cron.schedule('wfms-data-quality', '0 2 * * *', $$select public.run_data_quality_alerts()$$);

-- END MIGRATION: 0012_scheduled_jobs.sql


-- ============================================================
-- BEGIN MIGRATION: 0013_display_name.sql
-- ============================================================
-- 0013: Optional Burmese display name for user accounts.
-- Login usernames stay Latin (they double as the internal auth email
-- <username>@waterfactory.local, which cannot contain Burmese script).
-- display_name is free text (Burmese welcome) and is what the UI shows
-- wherever a person's name appears; it falls back to the username.
alter table public.profiles add column if not exists display_name text;

-- END MIGRATION: 0013_display_name.sql


-- ============================================================
-- BEGIN MIGRATION: 0014_account_admin_rpcs.sql
-- ============================================================
-- 0014: Owner-only account administration via security-definer RPCs.
--
-- Why RPCs instead of an Edge Function: creating a Supabase Auth user needs
-- privileged access. The Edge Function route (supabase/functions/
-- admin-create-user) could not be deployed from the build environment, so
-- the same logic lives here as database functions — versioned with the
-- schema, covered by the backup/recovery contract, and callable from the
-- app through PostgREST. Both functions re-check the caller is an active
-- Owner inside the function body; execute is granted to `authenticated`
-- only, and the internal check is the real gate.
--
-- The auth.users insert follows the verified recipe for SQL-created users:
-- bcrypt password via pgcrypto crypt(), ALL token columns as empty strings
-- (NULLs make GoTrue fail with "Database error querying schema"), plus a
-- matching auth.identities row (provider 'email').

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
  if p_role not in ('owner', 'manager', 'staff', 'agent') then
    raise exception 'invalid_role';
  end if;
  v_min_pin := case when p_role in ('owner', 'manager') then 6 else 4 end;
  if p_pin !~ '^\d+$' or length(p_pin) < v_min_pin or length(p_pin) > 12 then
    raise exception 'pin_must_be_%_to_12_digits', v_min_pin;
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

  v_min_pin := case when v_role in ('owner', 'manager') then 6 else 4 end;
  if p_new_pin !~ '^\d+$' or length(p_new_pin) < v_min_pin or length(p_new_pin) > 12 then
    raise exception 'pin_must_be_%_to_12_digits', v_min_pin;
  end if;

  update auth.users
  set encrypted_password = extensions.crypt(p_new_pin, extensions.gen_salt('bf')),
      updated_at = now()
  where id = p_user_id;

  -- A reset also frees the account from a login lockout.
  delete from public.pin_attempts where username = v_username;
end;
$$;

revoke all on function public.admin_create_user(text, text, text, uuid, text) from public, anon;
revoke all on function public.admin_reset_pin(uuid, text) from public, anon;
grant execute on function public.admin_create_user(text, text, text, uuid, text) to authenticated;
grant execute on function public.admin_reset_pin(uuid, text) to authenticated;

-- END MIGRATION: 0014_account_admin_rpcs.sql


-- ============================================================
-- BEGIN MIGRATION: 0015_public_name_notify_escalation_dq_dedupe.sql
-- ============================================================
-- 0015: three parity refinements.
-- 1) public_factory_name(): the login card shows the owner's factory name
--    before sign-in (app_settings itself is authenticated-only).
-- 2) notify_on_entry(): delivery notifications escalate to high priority
--    with a warning title when the save leaves the agent over their credit
--    limit (old-app behaviour; staff saves are blocked by the guard, so
--    this fires on owner/manager saves).
-- 3) run_data_quality_alerts(): issue-level dedupe via dq_seen — an issue
--    alerts once when it first appears, not every morning; if it clears
--    and later recurs, it alerts again.

create or replace function public.public_factory_name() returns text
language sql security definer set search_path = public as $$
  select coalesce(
    (select value #>> '{}' from app_settings where key = 'factory_name'),
    'ရေသန့်စက်ရုံ')
$$;
revoke all on function public.public_factory_name() from public;
grant execute on function public.public_factory_name() to anon, authenticated;

create or replace function notify_on_entry() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_agent_user uuid;
  v_recip      uuid;
  v_credit     bigint;
  v_balance    bigint;
  v_priority   text := 'normal';
  v_title      text := 'ရေပို့ မှတ်တမ်း အသစ်';
begin
  select credit_limit into v_credit from agents where id = new.agent_id;
  if coalesce(v_credit, 0) > 0 then
    select coalesce(sum(amount - amount_collected), 0) into v_balance
      from daily_entries where agent_id = new.agent_id;
    v_balance := v_balance - coalesce(
      (select sum(amount) from agent_payments where agent_id = new.agent_id), 0);
    if v_balance > v_credit then
      v_priority := 'high';
      v_title := '⚠ ကြွေးကန့်သတ် ကျော်လွန်နေသော ရေပို့ မှတ်တမ်း';
    end if;
  end if;

  for v_recip in select om_recipients(new.created_by) loop
    perform insert_notification(
      v_recip, 'delivery', v_title,
      coalesce(new.agent_name, '') || ' — ' || new.delivered_qty || ' ဗူး · '
        || to_char(new.amount, 'FM999,999,999') || ' ကျပ်',
      '/entries', v_priority,
      'delivery:' || new.agent_id || ':' || new.entry_date);
  end loop;

  select id into v_agent_user from profiles
   where agent_id = new.agent_id and active and id is distinct from new.created_by
   limit 1;
  if v_agent_user is not null then
    perform insert_notification(
      v_agent_user, 'receipt', 'ရေပို့ မှတ်တမ်း',
      new.entry_date::text || ' — ' || new.delivered_qty || ' ဗူး ပို့ပြီး · ငွေလက်ခံ '
        || to_char(new.amount_collected, 'FM999,999,999') || ' ကျပ် · ကြွေး '
        || to_char(greatest(new.amount - new.amount_collected, 0), 'FM999,999,999') || ' ကျပ်',
      '/my', 'normal',
      'delivery:' || new.agent_id || ':' || new.entry_date);
  end if;
  return new;
end $$;

create table if not exists public.dq_seen (
  issue_key text primary key,
  first_seen_at timestamptz not null default now()
);
alter table public.dq_seen enable row level security;
-- No client policies: only the security-definer job function touches it.

create or replace function run_data_quality_alerts() returns void
language plpgsql security definer set search_path = public as $$
declare
  v_today date := (now() at time zone 'Asia/Yangon')::date;
  v_keys text[] := '{}';
  v_texts text[] := '{}';
  v_new_keys text[] := '{}';
  v_new_texts text[] := '{}';
  v_last_backup text;
  v_n int;
  v_body text;
  v_recip uuid;
  i int;
begin
  select value #>> '{}' into v_last_backup
    from app_settings where key = 'last_backup_at';
  if v_last_backup is null
     or v_last_backup::timestamptz < now() - interval '7 days' then
    v_keys := array_append(v_keys, 'backup_stale');
    v_texts := array_append(v_texts, 'Backup နောက်ကျနေပါသည် (နောက်ဆုံး backup: '
      || coalesce(v_last_backup, 'မရှိသေး') || ')');
  end if;

  select count(*) into v_n from disputes
    where status = 'open' and created_at < now() - interval '7 days';
  if v_n > 0 then
    v_keys := array_append(v_keys, 'disputes_open_old');
    v_texts := array_append(v_texts, 'ရက် ၇ ရက်ကျော် ဖွင့်ထားဆဲ အငြင်းပွားမှု ' || v_n || ' ခု ရှိပါသည်');
  end if;

  select count(*) into v_n from daily_entries
    where unit_price is not null and amount <> delivered_qty * unit_price;
  if v_n > 0 then
    v_keys := array_append(v_keys, 'amount_mismatch');
    v_texts := array_append(v_texts, 'ပမာဏ မကိုက်ညီသော ရေပို့စာရင်း ' || v_n || ' ခု ရှိပါသည်');
  end if;

  -- Forget issues that have cleared, so a recurrence alerts afresh.
  delete from dq_seen where not (issue_key = any (v_keys));

  -- Keep only issues never alerted before.
  for i in 1 .. coalesce(array_length(v_keys, 1), 0) loop
    if not exists (select 1 from dq_seen where issue_key = v_keys[i]) then
      v_new_keys := array_append(v_new_keys, v_keys[i]);
      v_new_texts := array_append(v_new_texts, v_texts[i]);
    end if;
  end loop;

  if array_length(v_new_keys, 1) is null then
    return;
  end if;

  insert into dq_seen (issue_key)
  select unnest(v_new_keys)
  on conflict (issue_key) do nothing;

  v_body := array_to_string(v_new_texts, ' ');

  for v_recip in select om_recipients(null) loop
    if exists (select 1 from notifications
               where user_id = v_recip and tag = 'dq-' || v_today) then
      continue;
    end if;
    perform insert_notification(v_recip, 'data_quality',
      'Data စစ်ဆေးမှု သတိပေးချက်', v_body, '/data-quality', 'high',
      'dq-' || v_today);
  end loop;
end $$;

-- END MIGRATION: 0015_public_name_notify_escalation_dq_dedupe.sql


-- ============================================================
-- BEGIN MIGRATION: 0016_live_parity_schema.sql
-- ============================================================
-- 0016_live_parity_schema.sql — Live-parity gap wave (schema only).
-- * agents.trip_qty (တစ်ခါပို့ ဘူးအရေအတွက် — bottles per trip) + agents.notes.
-- * agent_payments.kind: 'regular' vs 'old_debt' (ကြွေးဟောင်းကောက်ငွေ entries
--   are a separate form in the old app; the rebuild tags them instead).
-- * notify_prefs: per-topic alert toggles (old app settings had 4 toggles).
-- * app_settings is key/value (0001), so debt_alert_days is a new KEY,
--   not a column: the debt-age threshold (days) for aging alerts.
-- * inventory_movements: 'adjust' must be an allowed kind — 0006 already
--   extended the check, so the block below only rebuilds it if missing.

alter table public.agents
  add column if not exists trip_qty integer not null default 0;
alter table public.agents
  add column if not exists notes text;

alter table public.agent_payments
  add column if not exists kind text not null default 'regular';
do $$ begin
  alter table public.agent_payments
    add constraint agent_payments_kind_check
    check (kind in ('regular', 'old_debt'));
exception when duplicate_object then null; end $$;

alter table public.notify_prefs
  add column if not exists alert_old_debt   boolean not null default true;
alter table public.notify_prefs
  add column if not exists alert_digest     boolean not null default true;
alter table public.notify_prefs
  add column if not exists alert_stock      boolean not null default true;
alter table public.notify_prefs
  add column if not exists alert_collection boolean not null default true;

insert into public.app_settings (key, value)
values ('debt_alert_days', '30'::jsonb)
on conflict (key) do nothing;

do $$
declare v_def text;
begin
  select pg_get_constraintdef(oid) into v_def
    from pg_constraint
   where conrelid = 'public.inventory_movements'::regclass
     and conname = 'inventory_movements_kind_check';
  if v_def is null or position('adjust' in v_def) = 0 then
    alter table public.inventory_movements
      drop constraint if exists inventory_movements_kind_check;
    alter table public.inventory_movements
      add constraint inventory_movements_kind_check
      check (kind in ('produce', 'purchase', 'damage', 'in', 'out', 'adjust'));
  end if;
end $$;

-- END MIGRATION: 0016_live_parity_schema.sql


-- ============================================================
-- BEGIN MIGRATION: 0017_collection_anomaly_prefs.sql
-- ============================================================
-- 0017_collection_anomaly_prefs.sql — Live-parity gap wave (alerts).
-- 1) run_data_quality_alerts(): everything from 0015 preserved (same three
--    aggregate checks, same dq_seen issue-level dedupe, same per-day tag),
--    plus a collection-anomaly check: per collector (agent_payments
--    .created_by), for yesterday and today (Yangon), flag when the day's
--    collection total is (a) >= 3x their trailing-7-day daily average and
--    >= 100,000 MMK, or (b) >= 1.5x their previous-day total and
--    >= 100,000 MMK. Each flag notifies OM users as its own data_quality
--    notification (tag 'dqcoll-<collector>-<date>'), deduped via dq_seen
--    key 'collection_anomaly:<collector>:<date>'.
-- 2) notify_prefs honoured conservatively: alert_digest=false skips the
--    evening digest; alert_collection=false skips collection-anomaly
--    alerts; alert_old_debt=false skips old-debt/aging-class data-quality
--    issues (issue classes are tracked from this migration on; all three
--    existing aggregate checks are class 'general'). mode / quiet_night
--    semantics are untouched.

create or replace function send_daily_digest() returns void
language plpgsql security definer set search_path = public as $$
declare
  v_today date := (now() at time zone 'Asia/Yangon')::date;
  v_bottles int;
  v_sales bigint;
  v_cash bigint;
  v_exp bigint;
  v_outstanding bigint;
  v_body text;
  v_recip uuid;
begin
  select coalesce(sum(delivered_qty), 0), coalesce(sum(amount), 0),
         coalesce(sum(amount_collected), 0)
    into v_bottles, v_sales, v_cash
    from daily_entries where entry_date = v_today;
  select coalesce(sum(amount), 0) into v_exp
    from expenses where expense_date = v_today;
  select coalesce((select sum(amount - amount_collected) from daily_entries), 0)
         - coalesce((select sum(amount) from agent_payments), 0)
    into v_outstanding;

  v_body :=
    'ဒီနေ့ ရေ ' || v_bottles || ' ဘူး ပို့ပြီး, ရောင်းရငွေ '
    || to_char(v_sales, 'FM999,999,999,999') || ' ကျပ်, လက်ခံရငွေ '
    || to_char(v_cash, 'FM999,999,999,999') || ' ကျပ်, ဒီနေ့ ကြွေးတိုး '
    || to_char(v_sales - v_cash, 'FM999,999,999,999') || ' ကျပ်, ကုန်ကျစရိတ် '
    || to_char(v_exp, 'FM999,999,999,999') || ' ကျပ်. ကြွေးကျန် စုစုပေါင်း '
    || to_char(v_outstanding, 'FM999,999,999,999') || ' ကျပ်';

  for v_recip in select om_recipients(null) loop
    if exists (select 1 from notify_prefs
               where user_id = v_recip and mode = 'important') then
      continue;
    end if;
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

create or replace function run_data_quality_alerts() returns void
language plpgsql security definer set search_path = public as $$
declare
  v_today date := (now() at time zone 'Asia/Yangon')::date;
  v_keys text[] := '{}';
  v_texts text[] := '{}';
  v_classes text[] := '{}';
  v_new_keys text[] := '{}';
  v_new_texts text[] := '{}';
  v_new_classes text[] := '{}';
  v_anom_keys text[] := '{}';
  v_anom_bodies text[] := '{}';
  v_all_keys text[] := '{}';
  v_last_backup text;
  v_n int;
  v_body text;
  v_recip uuid;
  i int;
begin
  select value #>> '{}' into v_last_backup
    from app_settings where key = 'last_backup_at';
  if v_last_backup is null
     or v_last_backup::timestamptz < now() - interval '7 days' then
    v_keys := array_append(v_keys, 'backup_stale');
    v_texts := array_append(v_texts, 'Backup နောက်ကျနေပါသည် (နောက်ဆုံး backup: '
      || coalesce(v_last_backup, 'မရှိသေး') || ')');
    v_classes := array_append(v_classes, 'general');
  end if;

  select count(*) into v_n from disputes
    where status = 'open' and created_at < now() - interval '7 days';
  if v_n > 0 then
    v_keys := array_append(v_keys, 'disputes_open_old');
    v_texts := array_append(v_texts, 'ရက် ၇ ရက်ကျော် ဖွင့်ထားဆဲ အငြင်းပွားမှု ' || v_n || ' ခု ရှိပါသည်');
    v_classes := array_append(v_classes, 'general');
  end if;

  select count(*) into v_n from daily_entries
    where unit_price is not null and amount <> delivered_qty * unit_price;
  if v_n > 0 then
    v_keys := array_append(v_keys, 'amount_mismatch');
    v_texts := array_append(v_texts, 'ပမာဏ မကိုက်ညီသော ရေပို့စာရင်း ' || v_n || ' ခု ရှိပါသည်');
    v_classes := array_append(v_classes, 'general');
  end if;

  -- Collection anomalies (per collector, yesterday + today, Yangon).
  -- Rule (a) wins when both fire; one flag per collector + day.
  select coalesce(array_agg(k order by k), '{}'),
         coalesce(array_agg(b order by k), '{}')
    into v_anom_keys, v_anom_bodies
    from (
      select 'collection_anomaly:' || e.collector || ':' || e.d as k,
             case when e.flag = 'a'
                  then e.who || ' သည် ပုံမှန်ထက် ၃ ဆပိုများသော ငွေကို ကောက်ခံခဲ့သည်'
                  else e.who || ' ကောက်ခံသောငွေသည် ယမန်နေ့၏ '
                       || round(e.day_total * 100.0 / e.prev_total)::int
                       || '% ရှိသည်'
             end as b
        from (
          select t.collector, t.d, t.day_total,
                 coalesce((select sum(p2.amount) / 7.0 from agent_payments p2
                            where p2.created_by = t.collector
                              and p2.payment_date >= t.d - 7
                              and p2.payment_date <  t.d), 0) as avg7,
                 coalesce((select sum(p3.amount) from agent_payments p3
                            where p3.created_by = t.collector
                              and p3.payment_date = t.d - 1), 0) as prev_total,
                 coalesce(nullif(pr.display_name, ''), pr.username) as who,
                 case
                   when t.day_total >= 100000
                        and t.day_total >= 3 * coalesce(
                              (select sum(p2.amount) / 7.0 from agent_payments p2
                                where p2.created_by = t.collector
                                  and p2.payment_date >= t.d - 7
                                  and p2.payment_date <  t.d), 0)
                     then 'a'
                   when t.day_total >= 100000
                        and coalesce((select sum(p3.amount) from agent_payments p3
                                       where p3.created_by = t.collector
                                         and p3.payment_date = t.d - 1), 0) > 0
                        and t.day_total >= 1.5 * (select sum(p3.amount) from agent_payments p3
                                                    where p3.created_by = t.collector
                                                      and p3.payment_date = t.d - 1)
                     then 'b'
                 end as flag
            from (
              select p.created_by as collector, p.payment_date as d,
                     sum(p.amount) as day_total
                from agent_payments p
               where p.created_by is not null
                 and p.payment_date in (v_today, v_today - 1)
               group by p.created_by, p.payment_date
            ) t
            join profiles pr on pr.id = t.collector
        ) e
       where e.flag is not null
    ) s;

  v_all_keys := v_keys || v_anom_keys;

  -- Forget issues that have cleared, so a recurrence alerts afresh.
  delete from dq_seen where not (issue_key = any (v_all_keys));

  -- Collection-anomaly notifications: first appearance only (dq_seen),
  -- one per flag, skipped for users with alert_collection = false.
  for i in 1 .. coalesce(array_length(v_anom_keys, 1), 0) loop
    if exists (select 1 from dq_seen where issue_key = v_anom_keys[i]) then
      continue;
    end if;
    insert into dq_seen (issue_key) values (v_anom_keys[i])
    on conflict (issue_key) do nothing;
    for v_recip in select om_recipients(null) loop
      if exists (select 1 from notify_prefs
                  where user_id = v_recip and alert_collection = false) then
        continue;
      end if;
      if exists (select 1 from notifications
                  where user_id = v_recip
                    and tag = 'dqcoll-'
                      || split_part(v_anom_keys[i], ':', 2) || '-'
                      || split_part(v_anom_keys[i], ':', 3)) then
        continue;
      end if;
      perform insert_notification(v_recip, 'data_quality',
        'Data စစ်ဆေးမှု သတိပေးချက်', v_anom_bodies[i], '/data-quality', 'high',
        'dqcoll-' || split_part(v_anom_keys[i], ':', 2) || '-'
          || split_part(v_anom_keys[i], ':', 3));
    end loop;
  end loop;

  -- Keep only aggregate issues never alerted before.
  for i in 1 .. coalesce(array_length(v_keys, 1), 0) loop
    if not exists (select 1 from dq_seen where issue_key = v_keys[i]) then
      v_new_keys := array_append(v_new_keys, v_keys[i]);
      v_new_texts := array_append(v_new_texts, v_texts[i]);
      v_new_classes := array_append(v_new_classes, v_classes[i]);
    end if;
  end loop;

  if array_length(v_new_keys, 1) is null then
    return;
  end if;

  insert into dq_seen (issue_key)
  select unnest(v_new_keys)
  on conflict (issue_key) do nothing;

  for v_recip in select om_recipients(null) loop
    if exists (select 1 from notifications
               where user_id = v_recip and tag = 'dq-' || v_today) then
      continue;
    end if;
    -- Compose this recipient's body from the issue classes they accept.
    v_body := null;
    for i in 1 .. coalesce(array_length(v_new_keys, 1), 0) loop
      if v_new_classes[i] = 'old_debt'
         and exists (select 1 from notify_prefs
                      where user_id = v_recip and alert_old_debt = false) then
        continue;
      end if;
      v_body := concat_ws(' ', v_body, v_new_texts[i]);
    end loop;
    if v_body is null then
      continue;
    end if;
    perform insert_notification(v_recip, 'data_quality',
      'Data စစ်ဆေးမှု သတိပေးချက်', v_body, '/data-quality', 'high',
      'dq-' || v_today);
  end loop;
end $$;

-- END MIGRATION: 0017_collection_anomaly_prefs.sql


-- ============================================================
-- BEGIN MIGRATION: 0018_owner_backdate_exception.sql
-- ============================================================
-- 0018_owner_backdate_exception.sql — Owner exception to the insert-date guard.
--
-- User decision 2026-11-04 (amends the 0004 rule): records must still be
-- dated today (Asia/Yangon) for staff, managers and agents, but the OWNER
-- may insert backdated records (e.g. re-entering a missed day). This
-- replaces guard_insert_today() only — the four BEFORE INSERT triggers
-- from 0004 are unchanged, and so are the month-lock triggers (a locked
-- month still rejects owner inserts) and the same-day edit/delete guard.
--
-- The check uses app_role() (0002, current version 0005): it reads the
-- PRIMARY profiles.role for auth.uid() and returns NULL when there is no
-- auth context (management-API inserts) or the profile is inactive, so
-- both of those stay guarded. has_role() is deliberately NOT used: it
-- also honours extra user_roles rows, while this exception belongs to
-- the primary owner alone — co_owner does NOT qualify.

create or replace function guard_insert_today() returns trigger
language plpgsql as $$
declare
  v_date date;
begin
  if app_role() = 'owner' then
    return new;
  end if;
  v_date := (to_jsonb(new) ->> tg_argv[0])::date;
  if v_date is distinct from (now() at time zone 'Asia/Yangon')::date then
    raise exception 'same_day_only: % must be today (Asia/Yangon)', tg_argv[0]
      using errcode = 'P0001';
  end if;
  return new;
end $$;

-- END MIGRATION: 0018_owner_backdate_exception.sql


-- ============================================================
-- BEGIN MIGRATION: 0019_deposit_insert_date_guard.sql
-- ============================================================
-- 0019_deposit_insert_date_guard.sql — Deposits join the insert-date guard.
--
-- 0004 guarded entries/payments/expenses/inventory but never agent_deposits,
-- while the agent-detail deposit form exposes a date picker — so any staff
-- user could insert a backdated deposit through the UI. This adds the same
-- guard_insert_today() trigger (with 0018's owner exception built in):
-- staff/manager inserts must be dated today (Asia/Yangon); the owner may
-- backdate. Month lock on deposits (0006) is unchanged and still binds all.

create trigger deposits_insert_today before insert on agent_deposits
  for each row execute function guard_insert_today('deposit_date');

-- END MIGRATION: 0019_deposit_insert_date_guard.sql


-- ============================================================
-- BEGIN MIGRATION: 0020_report_aggregation.sql
-- ============================================================
-- 0020_report_aggregation.sql — Server-side aggregation for the Reports page.
--
-- The Reports page used to fetchAll-scan the full daily_entries /
-- agent_payments / write_offs / agent_deposits / agent_settlements history
-- and aggregate in the browser (~30 s at 12k entries). These RPCs reproduce
-- the page's math EXACTLY in SQL (a port of the old app's getReport /
-- buildMonthlyTrend semantics, as already implemented client-side):
--
--   * per-agent receivable = max(0, sales - entry cash - payments
--     - write-offs) over ALL rows <= p_to; range figures use [p_from, p_to].
--   * aging allocates each agent's receivable to their NEWEST entries
--     first, bucketed by whole days between entry_date and p_to
--     (<=30 / 31-60 / >60).
--   * an agent with a settlement (<= p_to) shows deposit 0 and bottles 0;
--     its forfeiture_income / net_refund count only when settle_date is
--     inside the range.
--   * deleted agents (agent_id null after hard delete) group by the
--     agent_name snapshot under a 'deleted:<name>' key, exactly like the
--     client code.
--   * profit = sales + forfeiture - expenses - payroll(base+bonus)
--     - write-offs.
--
-- On top of the page-exact floored total, report_range also returns
-- `receivableRaw`: the UNfloored sum of per-agent balances. The two differ
-- when some agents are in credit (overpaid): the report card (old app
-- parity) floors each agent at 0, while the raw total matches the
-- Collections / agent_outstanding ledger total.
--
-- Access: every public function here raises unless the caller is an
-- effective owner/manager (is_owner_manager(): primary role + user_roles,
-- co_owner counts as manager — the same rule as the /reports route guard).

-- ---------------------------------------------------------------------------
-- Internal helper: aging allocation rows as of a date. NOT granted to
-- anon/authenticated; only the security-definer RPCs below call it.
-- ---------------------------------------------------------------------------
create or replace function _report_aging_rows(p_as_of date)
returns table (
  agent_key text,
  entry_date date,
  days integer,
  amount bigint,
  bucket text
)
language sql stable security definer set search_path = public as $$
  with bal as (
    select k.agent_key,
           greatest(0, sum(k.sales) - sum(k.coll) - sum(k.paid) - sum(k.wo)) as recv
    from (
      select coalesce(e.agent_id::text, 'deleted:' || coalesce(e.agent_name, 'null')) as agent_key,
             e.amount as sales, e.amount_collected as coll, 0::bigint as paid, 0::bigint as wo
      from daily_entries e
      where e.entry_date <= p_as_of
      union all
      select coalesce(p.agent_id::text, 'deleted:' || coalesce(p.agent_name, 'null')),
             0, 0, p.amount, 0
      from agent_payments p
      where p.payment_date <= p_as_of
      union all
      select coalesce(w.agent_id::text, 'deleted:' || coalesce(w.agent_name, 'null')),
             0, 0, 0, w.amount
      from write_offs w
      where w.writeoff_date <= p_as_of
    ) k
    group by k.agent_key
  ),
  walk as (
    select b.agent_key,
           e.entry_date,
           e.amount,
           coalesce(
             sum(greatest(e.amount, 0)) over (
               partition by b.agent_key
               order by e.entry_date desc, e.created_at desc, e.id desc
               rows between unbounded preceding and 1 preceding
             ), 0) as before_pos,
           b.recv
    from bal b
    join daily_entries e
      on coalesce(e.agent_id::text, 'deleted:' || coalesce(e.agent_name, 'null')) = b.agent_key
     and e.entry_date <= p_as_of
    where b.recv > 0
  )
  select w.agent_key,
         w.entry_date,
         (p_as_of - w.entry_date) as days,
         least(w.amount, w.recv - w.before_pos) as amount,
         case
           when (p_as_of - w.entry_date) <= 30 then 'd30'
           when (p_as_of - w.entry_date) <= 60 then 'd60'
           else 'd60p'
         end as bucket
  from walk w
  where w.amount > 0
    and w.before_pos < w.recv;
$$;

revoke execute on function _report_aging_rows(date) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- report_range(p_from, p_to): the main range report in one round trip.
-- ---------------------------------------------------------------------------
create or replace function report_range(p_from date, p_to date)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_result jsonb;
begin
  if not is_owner_manager() then
    raise exception 'owner_manager_only';
  end if;

  with groups as (
    select a.id::text as gkey,
           a.name as gname,
           (a.closed_at is not null) as closed,
           false as deleted,
           a.name as sort_name
    from agents a
    union all
    select d.gkey,
           coalesce(d.agent_name, '—') || ' (ဖျက်ပြီး)' as gname,
           true as closed,
           true as deleted,
           coalesce(d.agent_name, '—') as sort_name
    from (
      select distinct
             'deleted:' || coalesce(r.agent_name, 'null') as gkey,
             r.agent_name
      from (
        select agent_name from daily_entries
          where agent_id is null and entry_date <= p_to
        union all
        select agent_name from write_offs
          where agent_id is null and writeoff_date <= p_to
        union all
        select agent_name from agent_payments
          where agent_id is null and payment_date <= p_to
        union all
        select agent_name from agent_deposits
          where agent_id is null and deposit_date <= p_to
        union all
        select agent_name from agent_settlements
          where agent_id is null and settle_date <= p_to
      ) r
    ) d
  ),
  e_agg as (
    select coalesce(e.agent_id::text, 'deleted:' || coalesce(e.agent_name, 'null')) as gkey,
           sum(e.amount) as all_sales,
           sum(e.amount_collected) as all_coll,
           sum(e.delivered_qty - e.returned_qty) as bottles,
           coalesce(sum(e.amount) filter (where e.entry_date between p_from and p_to), 0) as r_sales,
           coalesce(sum(e.amount_collected) filter (where e.entry_date between p_from and p_to), 0) as r_coll
    from daily_entries e
    where e.entry_date <= p_to
    group by 1
  ),
  w_agg as (
    select coalesce(w.agent_id::text, 'deleted:' || coalesce(w.agent_name, 'null')) as gkey,
           sum(w.amount) as all_wo,
           coalesce(sum(w.amount) filter (where w.writeoff_date between p_from and p_to), 0) as r_wo
    from write_offs w
    where w.writeoff_date <= p_to
    group by 1
  ),
  p_agg as (
    select coalesce(p.agent_id::text, 'deleted:' || coalesce(p.agent_name, 'null')) as gkey,
           sum(p.amount) as all_paid,
           coalesce(sum(p.amount) filter (where p.payment_date between p_from and p_to), 0) as r_paid
    from agent_payments p
    where p.payment_date <= p_to
    group by 1
  ),
  d_agg as (
    select coalesce(d.agent_id::text, 'deleted:' || coalesce(d.agent_name, 'null')) as gkey,
           sum(d.amount) as dep_total
    from agent_deposits d
    where d.deposit_date <= p_to
    group by 1
  ),
  s_one as (
    select distinct on (s.gkey) s.gkey, s.settle_date, s.forfeiture_income, s.net_refund
    from (
      select coalesce(st.agent_id::text, 'deleted:' || coalesce(st.agent_name, 'null')) as gkey,
             st.settle_date, st.forfeiture_income, st.net_refund, st.created_at
      from agent_settlements st
      where st.settle_date <= p_to
    ) s
    order by s.gkey, s.settle_date asc, s.created_at asc
  ),
  per_agent as (
    select g.gkey,
           g.gname,
           g.closed,
           g.deleted,
           coalesce(e.r_sales, 0) as sales,
           coalesce(e.r_coll, 0) + coalesce(p.r_paid, 0) as collected,
           coalesce(w.r_wo, 0) as write_off,
           greatest(0,
             coalesce(e.all_sales, 0) - coalesce(e.all_coll, 0)
             - coalesce(p.all_paid, 0) - coalesce(w.all_wo, 0)) as receivable,
           (coalesce(e.all_sales, 0) - coalesce(e.all_coll, 0)
             - coalesce(p.all_paid, 0) - coalesce(w.all_wo, 0)) as receivable_raw,
           case when s.gkey is not null then 0 else coalesce(e.bottles, 0) end as bottles,
           case when s.gkey is not null then 0 else coalesce(d.dep_total, 0) end as deposit,
           case when s.gkey is not null and s.settle_date between p_from and p_to
                then s.forfeiture_income else 0 end as forfeiture_r,
           case when s.gkey is not null and s.settle_date between p_from and p_to
                then s.net_refund else 0 end as refund_r
    from groups g
    left join e_agg e on e.gkey = g.gkey
    left join w_agg w on w.gkey = g.gkey
    left join p_agg p on p.gkey = g.gkey
    left join d_agg d on d.gkey = g.gkey
    left join s_one s on s.gkey = g.gkey
  ),
  totals as (
    select coalesce(sum(sales), 0) as sales,
           coalesce(sum(collected), 0) as collected,
           coalesce(sum(write_off), 0) as write_offs,
           coalesce(sum(receivable), 0) as receivable,
           coalesce(sum(receivable_raw), 0) as receivable_raw,
           coalesce(sum(deposit), 0) as deposit_liability,
           coalesce(sum(forfeiture_r), 0) as forfeiture_income,
           coalesce(sum(refund_r), 0) as refunds
    from per_agent
  ),
  cat as (
    select coalesce(c.name, 'အမျိုးအစား မသတ်မှတ်') as name,
           sum(x.amount) as total,
           min(x.expense_date) as first_date,
           min(x.created_at) as first_created
    from expenses x
    left join expense_categories c on c.id = x.category_id
    where x.expense_date between p_from and p_to
    group by 1
  ),
  cat_json as (
    select coalesce(
             jsonb_agg(jsonb_build_object('name', name, 'total', total)
                       order by total desc, first_date asc, first_created asc),
             '[]'::jsonb) as by_category,
           coalesce(sum(total), 0) as expense_total
    from cat
  ),
  payroll as (
    select coalesce(sum(base + bonus), 0) as total
    from payroll_runs
    where month between to_char(p_from, 'YYYY-MM') and to_char(p_to, 'YYYY-MM')
  ),
  aging_rows as (
    select r.agent_key, r.entry_date, r.days, r.amount, r.bucket,
           g.gname
    from _report_aging_rows(p_to) r
    join groups g on g.gkey = r.agent_key
  ),
  aging_json as (
    select coalesce(sum(amount) filter (where bucket = 'd30'), 0) as d30,
           coalesce(sum(amount) filter (where bucket = 'd60'), 0) as d60,
           coalesce(sum(amount) filter (where bucket = 'd60p'), 0) as d60p,
           coalesce(
             jsonb_agg(jsonb_build_object(
                         'bucket', bucket,
                         'agent', gname,
                         'date', to_char(entry_date, 'YYYY-MM-DD'),
                         'days', greatest(0, days),
                         'amount', amount)
                       order by days desc, amount desc, gname asc, entry_date desc),
             '[]'::jsonb) as rows
    from aging_rows
  ),
  per_agent_json as (
    select coalesce(
             jsonb_agg(jsonb_build_object(
                         'id', gkey,
                         'name', gname,
                         'closed', closed,
                         'deleted', deleted,
                         'sales', sales,
                         'collected', collected,
                         'writeOff', write_off,
                         'receivable', receivable,
                         'bottles', bottles,
                         'deposit', deposit)
                       order by receivable desc, gname asc),
             '[]'::jsonb) as per_agent
    from per_agent
  ),
  emp as (
    select e.created_by as uid, 0 as src, e.entry_date as d, e.created_at as ca,
           e.delivered_qty::bigint as bottles, e.amount_collected as cash, 0::bigint as debt
    from daily_entries e
    where e.created_by is not null and e.entry_date between p_from and p_to
    union all
    select p.created_by, 1, p.payment_date, p.created_at,
           0, 0, p.amount
    from agent_payments p
    where p.created_by is not null and p.payment_date between p_from and p_to
  ),
  emp_first as (
    select distinct on (uid) uid, src, d, ca
    from emp
    order by uid, src, d, ca
  ),
  emp_agg as (
    select e.uid,
           sum(e.bottles) as bottles,
           sum(e.cash) as cash,
           sum(e.debt) as debt_collected,
           sum(e.cash + e.debt) as total,
           f.src as f_src, f.d as f_d, f.ca as f_ca
    from emp e
    join emp_first f on f.uid = e.uid
    group by e.uid, f.src, f.d, f.ca
  ),
  emp_json as (
    select coalesce(
             jsonb_agg(jsonb_build_object(
                         'id', uid,
                         'bottles', bottles,
                         'cash', cash,
                         'debtCollected', debt_collected,
                         'total', total)
                       order by f_src asc, f_d asc, f_ca asc),
             '[]'::jsonb) as employee_perf
    from emp_agg
  ),
  wo_json as (
    select coalesce(
             jsonb_agg(jsonb_build_object(
                         'id', w.id,
                         'agent_id', w.agent_id,
                         'agent_name', w.agent_name,
                         'writeoff_date', to_char(w.writeoff_date, 'YYYY-MM-DD'),
                         'amount', w.amount,
                         'note', w.note,
                         'created_by', w.created_by,
                         'created_at', w.created_at)
                       order by w.writeoff_date desc, w.created_at desc),
             '[]'::jsonb) as range_write_offs
    from write_offs w
    where w.writeoff_date between p_from and p_to
  )
  select jsonb_build_object(
    'sales', t.sales,
    'collected', t.collected,
    'writeOffs', t.write_offs,
    'expenseTotal', cj.expense_total,
    'byCategory', cj.by_category,
    'payroll', pr.total,
    'profit', t.sales + t.forfeiture_income - cj.expense_total - pr.total - t.write_offs,
    'forfeitureIncome', t.forfeiture_income,
    'refunds', t.refunds,
    'depositLiability', t.deposit_liability,
    'receivable', t.receivable,
    'receivableRaw', t.receivable_raw,
    'aging', jsonb_build_object('d30', aj.d30, 'd60', aj.d60, 'd60p', aj.d60p),
    'agingRows', aj.rows,
    'perAgent', pj.per_agent,
    'employeePerf', ej.employee_perf,
    'rangeWriteOffs', wj.range_write_offs,
    'hasData', (
      exists (select 1 from daily_entries where entry_date <= p_to)
      or exists (select 1 from expenses where expense_date between p_from and p_to)
      or exists (select 1 from agent_payments where payment_date <= p_to)
      or exists (select 1 from write_offs where writeoff_date <= p_to)
      or exists (select 1 from payroll_runs
                 where month between to_char(p_from, 'YYYY-MM') and to_char(p_to, 'YYYY-MM'))
      or exists (select 1 from agent_deposits where deposit_date <= p_to)
      or exists (select 1 from agent_settlements where settle_date <= p_to)
    ),
    'earliestYear', (
      select extract(year from min(entry_date))::int
      from daily_entries
      where entry_date <= p_to
    )
  ) into v_result
  from totals t, cat_json cj, payroll pr, aging_json aj, per_agent_json pj,
       emp_json ej, wo_json wj;

  return v_result;
end $$;

revoke execute on function report_range(date, date) from public, anon;
grant execute on function report_range(date, date) to authenticated;

-- ---------------------------------------------------------------------------
-- report_months(p_from_month, p_months, p_cap, p_exp_cap): monthly trend.
-- One series of consecutive months starting at p_from_month ('YYYY-MM').
-- Entries / write-offs / settlements are capped at p_cap (in the page,
-- the applied range's `to`); expenses are capped at p_exp_cap (rolling
-- mode passes the same `to`; per-year mode passes the year's Dec 31 —
-- mirroring the page's separate per-year expense fetch). Payroll is
-- matched by month text, as in the client code.
-- ---------------------------------------------------------------------------
create or replace function report_months(
  p_from_month text,
  p_months integer,
  p_cap date,
  p_exp_cap date
)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_result jsonb;
begin
  if not is_owner_manager() then
    raise exception 'owner_manager_only';
  end if;
  if p_months is null or p_months < 1 or p_months > 60 then
    raise exception 'invalid_months';
  end if;

  with months as (
    select to_char((p_from_month || '-01')::date + make_interval(months => i), 'YYYY-MM') as m,
           i
    from generate_series(0, p_months - 1) as i
  ),
  sales_m as (
    select to_char(e.entry_date, 'YYYY-MM') as m, sum(e.amount) as total
    from daily_entries e
    where e.entry_date <= p_cap
      and to_char(e.entry_date, 'YYYY-MM') in (select m from months)
    group by 1
  ),
  exp_m as (
    select to_char(x.expense_date, 'YYYY-MM') as m, sum(x.amount) as total
    from expenses x
    where x.expense_date <= p_exp_cap
      and to_char(x.expense_date, 'YYYY-MM') in (select m from months)
    group by 1
  ),
  pay_m as (
    select r.month as m, sum(r.base + r.bonus) as total
    from payroll_runs r
    where r.month in (select m from months)
    group by 1
  ),
  wo_m as (
    select to_char(w.writeoff_date, 'YYYY-MM') as m, sum(w.amount) as total
    from write_offs w
    where w.writeoff_date <= p_cap
      and to_char(w.writeoff_date, 'YYYY-MM') in (select m from months)
    group by 1
  ),
  forf_m as (
    select to_char(s.settle_date, 'YYYY-MM') as m, sum(s.forfeiture_income) as total
    from agent_settlements s
    where s.settle_date <= p_cap
      and to_char(s.settle_date, 'YYYY-MM') in (select m from months)
    group by 1
  )
  select coalesce(
           jsonb_agg(jsonb_build_object(
                       'month', mo.m,
                       'sales', coalesce(sm.total, 0),
                       'costs', coalesce(em.total, 0) + coalesce(pm.total, 0)
                                + coalesce(wm.total, 0),
                       'profit', coalesce(sm.total, 0) + coalesce(fm.total, 0)
                                 - (coalesce(em.total, 0) + coalesce(pm.total, 0)
                                    + coalesce(wm.total, 0)))
                     order by mo.i),
           '[]'::jsonb)
  into v_result
  from months mo
  left join sales_m sm on sm.m = mo.m
  left join exp_m em on em.m = mo.m
  left join pay_m pm on pm.m = mo.m
  left join wo_m wm on wm.m = mo.m
  left join forf_m fm on fm.m = mo.m;

  return v_result;
end $$;

revoke execute on function report_months(text, integer, date, date) from public, anon;
grant execute on function report_months(text, integer, date, date) to authenticated;

-- ---------------------------------------------------------------------------
-- report_aging(p_as_of): aging bucket totals only (Daily Brief).
-- ---------------------------------------------------------------------------
create or replace function report_aging(p_as_of date)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_result jsonb;
begin
  if not is_owner_manager() then
    raise exception 'owner_manager_only';
  end if;

  select jsonb_build_object(
    'd30', coalesce(sum(amount) filter (where bucket = 'd30'), 0),
    'd60', coalesce(sum(amount) filter (where bucket = 'd60'), 0),
    'd60p', coalesce(sum(amount) filter (where bucket = 'd60p'), 0)
  ) into v_result
  from _report_aging_rows(p_as_of);

  return v_result;
end $$;

revoke execute on function report_aging(date) from public, anon;
grant execute on function report_aging(date) to authenticated;

-- END MIGRATION: 0020_report_aggregation.sql


-- ============================================================
-- BEGIN MIGRATION: 0021_collections_aggregation.sql
-- ============================================================
-- 0021_collections_aggregation.sql — Performance wave P2: server-side
-- aggregation for the Collections page and the Agents page.
--
-- Problem: CollectionsPage downloaded EVERY daily_entries row (12,423 at
-- seed volume), every agent_payments row and every write_offs row and
-- aggregated them in the browser (~90 s); AgentsPage downloaded every
-- daily_entries row just to compute bottles-held per agent. Both pages
-- now call one RPC each and receive one small result set.
--
-- collections_summary(p_from, p_to):
--   Per-agent sales / cash / payments / write-offs / outstanding in ONE
--   call, for every agent (agents with no activity return zeros, exactly
--   like the client-side defaults the page used before).
--   - Date bounds are optional; NULL/NULL means all time, which is what
--     the Collections page shows. A bounded range filters entries by
--     entry_date, payments by payment_date, write-offs by writeoff_date.
--   - The all-time outstanding column IS agent_outstanding(agent_id) —
--     the existing single source of truth (0006) also used by the
--     credit-limit guards — so this summary can never drift from the
--     per-agent balance. For a bounded range, outstanding is the
--     range-filtered components' difference (agent_outstanding itself
--     is all-time only).
--   - Component definitions match the old client aggregation exactly:
--     sales = sum(daily_entries.amount), cash = sum(amount_collected),
--     payments = sum(agent_payments.amount), write_offs = sum(amount);
--     rows with agent_id NULL (hard-deleted agents) are excluded, as
--     before.
--   - Access mirrors the /collections route guard (App.tsx): effective
--     owner/manager only, via is_owner_manager() (has_role honours
--     user_roles extras and co_owner = manager; inactive profiles fail).
--
-- agent_held_totals():
--   (agent_id, held) for every agent, held = sum(delivered_qty -
--   returned_qty) over daily_entries — the exact formula AgentsPage
--   computed client-side. Access mirrors the /agents route guard:
--   effective owner/manager/staff, via is_staff_plus().
--
-- Both functions are security definer with an internal role check (the
-- 0014 pattern): execute is granted to `authenticated`, and the check
-- inside is the real gate (anon callers have auth.uid() NULL, so
-- has_role is false and the call is rejected).

create or replace function collections_summary(
  p_from date default null,
  p_to date default null
)
returns table(
  agent_id uuid,
  sales bigint,
  cash bigint,
  payments bigint,
  write_offs bigint,
  outstanding bigint
)
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_owner_manager() then
    raise exception 'forbidden';
  end if;
  return query
  select
    a.id,
    coalesce(e.sales, 0)::bigint,
    coalesce(e.cash, 0)::bigint,
    coalesce(p.pay, 0)::bigint,
    coalesce(w.wo, 0)::bigint,
    case
      when p_from is null and p_to is null then agent_outstanding(a.id)
      else coalesce(e.sales, 0)::bigint - coalesce(e.cash, 0)::bigint
         - coalesce(p.pay, 0)::bigint - coalesce(w.wo, 0)::bigint
    end
  from agents a
  left join (
    select en.agent_id,
           sum(en.amount) as sales,
           sum(en.amount_collected) as cash
    from daily_entries en
    where en.agent_id is not null
      and (p_from is null or en.entry_date >= p_from)
      and (p_to is null or en.entry_date <= p_to)
    group by en.agent_id
  ) e on e.agent_id = a.id
  left join (
    select pm.agent_id, sum(pm.amount) as pay
    from agent_payments pm
    where pm.agent_id is not null
      and (p_from is null or pm.payment_date >= p_from)
      and (p_to is null or pm.payment_date <= p_to)
    group by pm.agent_id
  ) p on p.agent_id = a.id
  left join (
    select wo.agent_id, sum(wo.amount) as wo
    from write_offs wo
    where wo.agent_id is not null
      and (p_from is null or wo.writeoff_date >= p_from)
      and (p_to is null or wo.writeoff_date <= p_to)
    group by wo.agent_id
  ) w on w.agent_id = a.id;
end $$;

grant execute on function collections_summary(date, date) to authenticated;

create or replace function agent_held_totals()
returns table(agent_id uuid, held bigint)
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_staff_plus() then
    raise exception 'forbidden';
  end if;
  return query
  select a.id, coalesce(sum(e.delivered_qty - e.returned_qty), 0)::bigint
  from agents a
  left join daily_entries e on e.agent_id = a.id
  group by a.id;
end $$;

grant execute on function agent_held_totals() to authenticated;

-- END MIGRATION: 0021_collections_aggregation.sql


-- ============================================================
-- BEGIN MIGRATION: 0022_data_quality_scan.sql
-- ============================================================
-- 0022_data_quality_scan.sql — Server-side data-quality scan RPC.
--
-- Performance wave P3: DataQualityPage used to fetchAll-scan
-- daily_entries / agent_payments / agent_deposits / payroll_runs /
-- expenses / write_offs / disputes / profiles in the browser and run
-- every check in JS (at 12,423 entries it produced ~15k issues and
-- took the better part of a minute; per-row RLS helper evaluation on
-- the client fetches was the bottleneck). This RPC reproduces
-- runChecks (src/pages/DataQualityPage.tsx) check-for-check in one
-- security-definer query and returns the finished issue list plus the
-- row counts the page header displays.
--
-- Return shape:
--   { "issues": [ {kind, severity, table, recordId, date, name,
--                  problem, suggestion}, ... ],
--     "counts": { "entries": n, "deposits": n, "payroll": n,
--                 "expenses": n } }
-- Issues come back in the page's final order: severity rank
-- (high < medium < low), then date DESC, stable within ties — the
-- (sec, ord) keys below recreate the page's append order so ties
-- resolve exactly as the JS stable sort did. The page still owns the
-- `locked` flag (month_locks lookup) and all rendering/filtering.
--
-- Fidelity notes (JS -> SQL semantics):
-- * All money/qty columns are integer/bigint, so the JS Number()
--   casts and |a-b| > 0.5 tolerances collapse to exact integer
--   compares (<> 0, <= -1, >= 1 as appropriate).
-- * fmt(x) in the page is Math.round(x).toLocaleString('en-US');
--   here to_char(x, 'FM999,999,999,999,999') (after round() where the
--   page rounds a quotient). Values interpolated WITHOUT fmt() in the
--   page (row counts, ages, percents) are concatenated raw here too.
-- * "Fetch order" in the page is (created_at, id) per table; the
--   per-entry iteration order is entry_date asc, stable over fetch
--   order. Both are recreated with row_number() keys.
-- * daysBetween on date-only strings is plain date subtraction.
-- * The night-entry check uses the Asia/Yangon hour of created_at
--   (the page adds 6.5h to the UTC timestamp — the same instant).
-- * Dispute dates/ages use the UTC calendar date of created_at (the
--   page slices the ISO string PostgREST returns).
-- * The running bottle balance clamps at 0 after every row; in SQL
--   cval = ssum - least(0, running-min(ssum)) is exactly that clamped
--   value, and hval = lag(cval) + delivered - returned is the
--   pre-clamp value the checks test.
-- * Owner/manager gate: is_owner_manager() (0006) — the effective-role
--   helper the page's own route gate relies on (primary role, plus
--   co_owner counts as manager, plus user_roles extras). Bare
--   app_role() would lock out co_owner users who can open the page.

create or replace function data_quality_scan() returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_today date := (now() at time zone 'Asia/Yangon')::date;
  v_bk_json jsonb;
  v_bk text;
  v_result jsonb;
begin
  if not is_owner_manager() then
    raise exception 'data_quality_scan: owner/manager only'
      using errcode = '42501';
  end if;

  -- Backup stamp, mirroring getLastBackupAt() (src/lib/backup.ts): the
  -- app_settings value must be a JSON string; tolerate the legacy
  -- double-encoded shape (a string containing a quoted ISO string).
  select value into v_bk_json from app_settings where key = 'last_backup_at';
  if v_bk_json is not null and jsonb_typeof(v_bk_json) = 'string' then
    v_bk := v_bk_json #>> '{}';
    if v_bk is not null and left(v_bk, 1) = '"' then
      v_bk := v_bk::jsonb #>> '{}';
    end if;
  end if;

  with
  prof as (
    select p.id, coalesce(nullif(btrim(p.display_name), ''), p.username) as pname
    from profiles p
  ),
  entries_f as (
    select e.*, row_number() over (order by e.created_at, e.id) as frn
    from daily_entries e
  ),
  payments_f as (
    select p.*, row_number() over (order by p.created_at, p.id) as frn
    from agent_payments p
  ),
  writeoffs_f as (
    select w.*, row_number() over (order by w.created_at, w.id) as frn
    from write_offs w
  ),
  deposits_f as (
    select d.*, row_number() over (order by d.created_at, d.id) as frn
    from agent_deposits d
  ),
  payroll_f as (
    select p.*, row_number() over (order by p.created_at, p.id) as frn
    from payroll_runs p
  ),
  expenses_f as (
    select x.*, row_number() over (order by x.created_at, x.id) as frn
    from expenses x
  ),
  disputes_f as (
    select d.*, row_number() over (order by d.created_at, d.id) as frn
    from disputes d
  ),
  -- Per-entry iteration order: entry_date asc, stable over fetch order.
  ent_sorted as (
    select e.*, row_number() over (order by e.entry_date, e.created_at, e.id) as srn
    from daily_entries e
  ),
  -- Running bottle balance (see header note for the clamp identity).
  held1 as (
    select s.id, s.agent_id, s.agent_name, s.entry_date, s.created_at, s.srn,
           s.delivered_qty, s.returned_qty,
           sum(s.delivered_qty - s.returned_qty) over (
             partition by s.agent_id
             order by s.entry_date, s.created_at, s.id
             rows between unbounded preceding and current row
           ) as ssum
    from ent_sorted s
    where s.agent_id is not null
  ),
  held2 as (
    select h.*,
           h.ssum - least(0::bigint, min(h.ssum) over (
             partition by h.agent_id
             order by h.entry_date, h.created_at, h.id
             rows between unbounded preceding and current row
           )) as cval
    from held1 h
  ),
  held3 as (
    select h.*,
           lag(h.cval, 1, 0) over (
             partition by h.agent_id
             order by h.entry_date, h.created_at, h.id
           ) + h.delivered_qty - h.returned_qty as hval
    from held2 h
  ),
  final_held as (
    select distinct on (h.agent_id) h.agent_id, h.cval
    from held3 h
    order by h.agent_id, h.entry_date desc, h.created_at desc, h.id desc
  ),
  -- First fetch-order appearance per agent (the page's Map order).
  agent_first as (
    select e.agent_id, min(e.frn) as ffrn
    from entries_f e
    where e.agent_id is not null
    group by e.agent_id
  ),
  -- Debt FIFO: d = what a trip still owes before payments/write-offs.
  entd as (
    select e.*,
           e.delivered_qty::bigint * e.unit_price - e.amount_collected as d
    from daily_entries e
    where e.agent_id is not null
  ),
  pool as (
    select u.agent_id, sum(u.amount) as pool0
    from (
      select agent_id, amount from agent_payments where agent_id is not null
      union all
      select agent_id, amount from write_offs where agent_id is not null
    ) u
    group by u.agent_id
  ),
  fifo1 as (
    select t.*,
           coalesce(p.pool0, 0) + sum(case when t.d < 0 then -t.d else 0 end)
             over (partition by t.agent_id) as pool1
    from entd t
    left join pool p on p.agent_id = t.agent_id
  ),
  fifo2 as (
    select f.*,
           sum(case when f.d > 0 then f.d else 0 end) over (
             partition by f.agent_id
             order by f.entry_date, f.created_at, f.id
             rows between unbounded preceding and 1 preceding
           ) as cum_before
    from fifo1 f
  ),
  fifo3 as (
    select f.*,
           case when f.d > 0
                then greatest(0::bigint, f.d - greatest(0::bigint, f.pool1 - coalesce(f.cum_before, 0)))
                else 0::bigint end as left_amt
    from fifo2 f
  ),
  aging as (
    select a.agent_id, sum(a.left_amt) as owed
    from fifo3 a
    where a.left_amt > 0
    group by a.agent_id
  ),
  oldest as (
    select distinct on (o.agent_id) o.agent_id, o.entry_date, o.agent_name
    from fifo3 o
    where o.left_amt > 0
    order by o.agent_id, o.entry_date, o.created_at, o.id
  ),
  -- Negative total balance per agent (over-collected).
  bal as (
    select u.aid, sum(u.delta) as bal
    from (
      select agent_id as aid, (amount - amount_collected) as delta
      from daily_entries where agent_id is not null
      union all
      select agent_id, -amount from agent_payments where agent_id is not null
      union all
      select agent_id, -amount from write_offs where agent_id is not null
    ) u
    group by u.aid
  ),
  bal_ord as (
    select z.aid, min(z.ordv) as o
    from (
      select agent_id as aid, frn as ordv from entries_f where agent_id is not null
      union all
      select agent_id, 1000000 + frn from payments_f where agent_id is not null
      union all
      select agent_id, 2000000 + frn from writeoffs_f where agent_id is not null
    ) z
    group by z.aid
  ),
  dep_bottles as (
    select d.agent_id, sum(d.bottles)::bigint as db
    from agent_deposits d
    group by d.agent_id
  )
  select jsonb_build_object(
    'issues', coalesce((
      select jsonb_agg(s.iss order by s.rk, s.dt desc, s.sec, s.ord)
      from (
        select b.sec, b.ord, b.dt,
               case b.severity when 'high' then 0 when 'medium' then 1 else 2 end as rk,
               jsonb_build_object(
                 'kind', b.kind, 'severity', b.severity, 'table', b.tbl,
                 'recordId', b.rid, 'date', b.dt, 'name', b.nm,
                 'problem', b.problem, 'suggestion', b.suggestion
               ) as iss
        from (
          -- sec 0: duplicates — same agent + day, identical numbers;
          -- one issue per row after the first (fetch order).
          select 0 as sec, r.frn as ord, 'duplicate' as kind, 'high' as severity,
                 'daily_entries' as tbl, r.id::text as rid,
                 r.entry_date::text as dt,
                 coalesce(r.agent_name, a.name, '—') as nm,
                 'တစ်ရက်တည်းတွင် မှတ်တမ်း ' || d.cnt || ' ခု (ဂဏန်းတူ)' as problem,
                 'ထပ်နေသော မှတ်တမ်းကို ဖျက်ပါ' as suggestion
          from (
            select e.*,
                   row_number() over (
                     partition by e.agent_id, e.entry_date
                     order by e.created_at, e.id
                   ) as grn
            from entries_f e
            where e.agent_id is not null
          ) r
          join (
            select agent_id, entry_date, count(*) as cnt
            from daily_entries
            where agent_id is not null
            group by agent_id, entry_date
            having count(*) >= 2
               and min(delivered_qty) = max(delivered_qty)
               and min(returned_qty) = max(returned_qty)
               and min(amount_collected) = max(amount_collected)
          ) d on d.agent_id = r.agent_id and d.entry_date = r.entry_date
          left join agents a on a.id = r.agent_id
          where r.grn > 1

          union all
          -- sec 1: per-entry checks (sub-order follows the page's
          -- check order inside its per-entry loop).
          select 1, e.srn * 16 + 1, 'impossible', 'high', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'အနုတ်ဂဏန်း ပါနေသည်',
                 'ဂဏန်းကို 0 သို့မဟုတ် အမှန်ဖြင့် ပြင်ပါ'
          from ent_sorted e
          left join agents a on a.id = e.agent_id
          where e.delivered_qty < 0 or e.returned_qty < 0 or e.amount_collected < 0

          union all
          select 1, e.srn * 16 + 2, 'impossible', 'medium', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'တစ်ရက် ' || to_char(e.delivered_qty::bigint, 'FM999,999,999,999,999') || ' ဘူး ပို့ — အလွန်များသည်',
                 'ဂဏန်း ထပ်ရိုက်မိခြင်း ရှိမရှိ စစ်ပါ'
          from ent_sorted e
          left join agents a on a.id = e.agent_id
          where e.delivered_qty > 2000

          union all
          select 1, e.srn * 16 + 3, 'impossible', 'medium', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'အနာဂတ်ရက်စွဲ',
                 'ရက်စွဲကို မှန်အောင် ပြင်ပါ'
          from ent_sorted e
          left join agents a on a.id = e.agent_id
          where e.entry_date > v_today

          union all
          select 1, e.srn * 16 + 4, 'impossible', 'low', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'ဂဏန်းအားလုံး 0 — အလွတ်မှတ်တမ်း',
                 'မလိုအပ်ပါက ဖျက်ပါ'
          from ent_sorted e
          left join agents a on a.id = e.agent_id
          where e.delivered_qty = 0 and e.returned_qty = 0 and e.amount_collected = 0
            and (e.notes is null or btrim(e.notes) = '')

          union all
          select 1, e.srn * 16 + 5, 'mismatch', 'high', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'ရောင်းငွေ မကိုက် — ' || to_char(e.delivered_qty::bigint, 'FM999,999,999,999,999')
                   || ' × ' || to_char(e.unit_price::bigint, 'FM999,999,999,999,999')
                   || ' = ' || to_char(e.delivered_qty::bigint * e.unit_price, 'FM999,999,999,999,999')
                   || ' ဖြစ်ရမည် (မှတ်ထား ' || to_char(e.amount, 'FM999,999,999,999,999') || ')',
                 'မှတ်တမ်းကို စစ်ပြီး ပြင်ပါ'
          from ent_sorted e
          left join agents a on a.id = e.agent_id
          where e.amount <> e.delivered_qty::bigint * e.unit_price

          union all
          select 1, e.srn * 16 + 6, 'snapshot', 'medium', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'ကိုယ်စားလှယ် အမည် မှတ်တမ်း (snapshot) ပျောက်နေသည်',
                 'မှတ်တမ်းကို တစ်ခါ ပြန်သိမ်းပါ (အမည် အလိုအလျောက် ပြန်ဝင်မည်)'
          from ent_sorted e
          left join agents a on a.id = e.agent_id
          where e.agent_id is not null
            and (e.agent_name is null or btrim(e.agent_name) = '')

          union all
          select 1, h.srn * 16 + 7, 'impossible', 'high', 'daily_entries', h.id::text,
                 h.entry_date::text,
                 coalesce(h.agent_name, a.name, '—'),
                 'ပို့ထားသည်ထက် ဗူးခွံ ပိုပြန်ယူ (လက်ကျန် ' || to_char(h.hval, 'FM999,999,999,999,999') || ')',
                 'ပြန်ယူဗူးခွံ အရေအတွက် သို့မဟုတ် ယခင်ပို့ဘူးကို စစ်ပြီး ပြင်ပါ'
          from held3 h
          left join agents a on a.id = h.agent_id
          where h.hval < 0

          union all
          select 1, h.srn * 16 + 8, 'impossible', 'medium', 'daily_entries', h.id::text,
                 h.entry_date::text,
                 coalesce(h.agent_name, a.name, '—'),
                 'လက်ကျန် ' || to_char(h.hval, 'FM999,999,999,999,999')
                   || ' ဘူး — ကန့်သတ်ချက် ' || to_char(a.bottle_limit::bigint, 'FM999,999,999,999,999') || ' ကျော်',
                 'ကန့်သတ်ချက် တိုးပါ သို့မဟုတ် ပို့ဘူးကို စစ်ပါ'
          from held3 h
          join agents a on a.id = h.agent_id
          where a.bottle_limit > 0 and h.hval > a.bottle_limit

          union all
          select 1, e.srn * 16 + 9, 'mismatch', 'medium', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'ယူနစ်ဈေး ' || to_char(e.unit_price::bigint, 'FM999,999,999,999,999')
                   || ' ≠ ကိုယ်စားလှယ်ဈေး ' || to_char(a.default_unit_price::bigint, 'FM999,999,999,999,999'),
                 'မှတ်တမ်းကို တစ်ခါ ပြန်သိမ်းပါ (ဈေး အလိုအလျောက် ညှိမည်)'
          from ent_sorted e
          join agents a on a.id = e.agent_id
          where e.unit_price <> a.default_unit_price

          union all
          -- sec 2: deposit amount mismatch.
          select 2, d.frn, 'mismatch', 'high', 'agent_deposits', d.id::text,
                 d.deposit_date::text,
                 coalesce(d.agent_name, a.name, '—'),
                 'အပေါင် ' || to_char(d.bottles::bigint, 'FM999,999,999,999,999')
                   || ' × ' || to_char(d.price_per_bottle::bigint, 'FM999,999,999,999,999')
                   || ' = ' || to_char(d.bottles::bigint * d.price_per_bottle, 'FM999,999,999,999,999')
                   || ' ဖြစ်ရမည် (မှတ်ထား ' || to_char(d.amount, 'FM999,999,999,999,999') || ')',
                 'ပမာဏကို ' || to_char(d.bottles::bigint * d.price_per_bottle, 'FM999,999,999,999,999') || ' ကျပ် သို့ ပြင်ပါ'
          from deposits_f d
          left join agents a on a.id = d.agent_id
          where d.amount <> d.bottles::bigint * d.price_per_bottle

          union all
          -- sec 3: payroll checks.
          select 3, p.frn * 4 + 1, 'mismatch', 'high', 'payroll_runs', p.id::text,
                 p.month,
                 coalesce(pr.pname, ''),
                 'လစာ ' || to_char(p.base, 'FM999,999,999,999,999')
                   || ' + ' || to_char(p.bonus, 'FM999,999,999,999,999')
                   || ' − ' || to_char(p.deduction, 'FM999,999,999,999,999')
                   || ' = ' || to_char(p.base + p.bonus - p.deduction, 'FM999,999,999,999,999')
                   || ' (မှတ်ထား ' || to_char(p.net, 'FM999,999,999,999,999') || ')',
                 'လစာကို ပြန်တွက်ပါ'
          from payroll_f p
          left join prof pr on pr.id = p.user_id
          where p.base + p.bonus - p.deduction <> p.net

          union all
          select 3, p.frn * 4 + 2, 'impossible', 'medium', 'payroll_runs', p.id::text,
                 p.month,
                 coalesce(pr.pname, ''),
                 'အသားတင်လစာ အနုတ်',
                 'advance အရစ်ကျ ပမာဏကို လျှော့ပါ'
          from payroll_f p
          left join prof pr on pr.id = p.user_id
          where p.net < 0

          union all
          -- sec 4: expense checks.
          select 4, x.frn * 4 + 1, 'impossible', 'medium', 'expenses', x.id::text,
                 x.expense_date::text,
                 x.title,
                 'ကုန်ကျငွေ 0 သို့မဟုတ် အနုတ်',
                 'ပမာဏကို ပြင်ပါ သို့မဟုတ် ဖျက်ပါ'
          from expenses_f x
          where x.amount <= 0

          union all
          select 4, x.frn * 4 + 2, 'impossible', 'medium', 'expenses', x.id::text,
                 x.expense_date::text,
                 x.title,
                 'အနာဂတ်ရက်စွဲ',
                 'ရက်စွဲကို ပြင်ပါ'
          from expenses_f x
          where x.expense_date > v_today

          union all
          -- sec 5: negative total balance per agent.
          select 5, o.o, 'debt', 'high', 'agents', b.aid::text,
                 v_today::text,
                 coalesce(a.name, '—'),
                 'ကိုယ်စားလှယ် လက်ကျန် အနုတ် ' || to_char(b.bal, 'FM999,999,999,999,999') || ' ကျပ် — ငွေ ပိုကောက်ခံထားသည်',
                 'ကောက်ခံမှု မှတ်တမ်းများကို စစ်ပါ'
          from bal b
          join bal_ord o on o.aid = b.aid
          left join agents a on a.id = b.aid
          where b.bal < 0

          union all
          -- sec 6: debt aging (oldest unpaid trip older than 30 days).
          select 6, f.ffrn * 2, 'debt',
                 case when (v_today - o.entry_date) > 60 then 'high' else 'medium' end,
                 'agents', g.agent_id::text,
                 o.entry_date::text,
                 coalesce(o.agent_name, a.name, '—'),
                 'ကြွေး ' || to_char(g.owed, 'FM999,999,999,999,999')
                   || ' ကျပ် — အဟောင်းဆုံး ' || (v_today - o.entry_date) || ' ရက် ကြာပြီ',
                 case when (v_today - o.entry_date) > 60
                      then 'ယနေ့ပဲ ဖုန်းဆက်ကောက်ပါ၊ ငွေမရမချင်း ထပ်မပို့ပါနှင့်'
                      else 'ကိုယ်စားလှယ်ကို သတိပေးပြီး ကောက်ခံရန် စီစဉ်ပါ' end
          from aging g
          join oldest o on o.agent_id = g.agent_id
          join agent_first f on f.agent_id = g.agent_id
          left join agents a on a.id = g.agent_id
          where (v_today - o.entry_date) > 30

          union all
          -- sec 6b: bottles held beyond deposit coverage.
          select 6, f.ffrn * 2 + 1, 'mismatch', 'medium', 'agents', fh.agent_id::text,
                 v_today::text,
                 a.name,
                 'လက်ကျန် ' || to_char(fh.cval, 'FM999,999,999,999,999')
                   || ' ဘူး > အပေါင်ယူထား ' || to_char(db.db, 'FM999,999,999,999,999') || ' ဘူး',
                 'ကျန် ' || to_char(fh.cval - db.db, 'FM999,999,999,999,999') || ' ဘူးအတွက် အပေါင် ထပ်ယူပါ သို့မဟုတ် ဘူးခွံ ပြန်သိမ်းပါ'
          from final_held fh
          join dep_bottles db on db.agent_id = fh.agent_id
          join agents a on a.id = fh.agent_id
          join agent_first f on f.agent_id = fh.agent_id
          where db.db > 0 and fh.cval > db.db

          union all
          -- sec 7: suspicious habits (>=20 bottles with 0 collected;
          -- records entered late at night, Yangon time).
          select 7, e.frn * 4 + 1, 'suspicious', 'low', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 to_char(e.delivered_qty::bigint, 'FM999,999,999,999,999') || ' ဘူး ပို့ပြီး ငွေ 0 လက်ခံ',
                 'အကြွေးသက်သက်ဟုတ်မဟုတ် ပို့သူဝန်ထမ်းကို မေးပါ'
          from entries_f e
          left join agents a on a.id = e.agent_id
          where e.delivered_qty >= 20 and e.amount_collected = 0

          union all
          select 7, e.frn * 4 + 2, 'suspicious', 'low', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'ညနက် ' || lpad((extract(hour from (e.created_at at time zone 'Asia/Yangon'))::int)::text, 2, '0')
                   || ' နာရီတွင် ထည့်သွင်း'
                   || case when coalesce(pr.pname, '') <> '' then ' (' || pr.pname || ')' else '' end,
                 'အချိန်လွန်ထည့်ရသည့် အကြောင်းကို စစ်ပါ'
          from entries_f e
          left join agents a on a.id = e.agent_id
          left join prof pr on pr.id = e.created_by
          where extract(hour from (e.created_at at time zone 'Asia/Yangon'))::int >= 22
             or extract(hour from (e.created_at at time zone 'Asia/Yangon'))::int < 5

          union all
          -- sec 8: collection anomalies — per collector (payments
          -- created_by), per day, totals >= 100,000 only. Rule (a):
          -- day >= 3x the trailing-7-day daily average (only days
          -- present in the data form the baseline; missing days count
          -- as 0 in the average). Rule (b): day >= 1.5x previous day.
          select 8, an.cord * 1000000 + an.first_frn * 4 + 0, 'collection_anomaly', 'high',
                 'agent_payments', an.created_by::text,
                 an.day::text,
                 an.pname,
                 an.pname || ' သည် ပုံမှန်ထက် ၃ ဆပိုများသော ငွေကို ကောက်ခံခဲ့သည်',
                 'ကောက်ငွေ ' || to_char(an.total, 'FM999,999,999,999,999')
                   || ' ကျပ် · ပုံမှန်ငွေ ' || to_char(round(an.wsum / 7.0)::bigint, 'FM999,999,999,999,999')
                   || ' ကျပ် — ကောက်ခံမှု မှတ်တမ်းများကို စစ်ပါ'
          from (
            select d.created_by, d.day, d.total, d.first_frn, c.cord, pf.pname,
                   (select sum(x.total) from (
                      select created_by, payment_date as day, sum(amount) as total
                      from agent_payments where created_by is not null
                      group by created_by, payment_date
                    ) x where x.created_by = d.created_by and x.day >= d.day - 7 and x.day < d.day) as wsum,
                   (select count(*) from (
                      select created_by, payment_date as day, sum(amount) as total
                      from agent_payments where created_by is not null
                      group by created_by, payment_date
                    ) x where x.created_by = d.created_by and x.day >= d.day - 7 and x.day < d.day) as wcnt
            from (
              select created_by, payment_date as day, sum(amount) as total, min(frn) as first_frn
              from payments_f where created_by is not null
              group by created_by, payment_date
            ) d
            join (
              select created_by, min(first_frn) as cord
              from (
                select created_by, payment_date as day, min(frn) as first_frn
                from payments_f where created_by is not null
                group by created_by, payment_date
              ) dd
              group by created_by
            ) c on c.created_by = d.created_by
            join prof pf on pf.id = d.created_by
            where d.total >= 100000
          ) an
          where an.wcnt > 0 and an.wsum > 0 and an.total * 7 >= 3 * an.wsum

          union all
          select 8, an.cord * 1000000 + an.first_frn * 4 + 1, 'collection_anomaly', 'high',
                 'agent_payments', an.created_by::text,
                 an.day::text,
                 an.pname,
                 an.pname || ' ကောက်ခံသောငွေသည် ယမန်နေ့၏ ' || round(an.total * 100.0 / an.prev_total) || '% ရှိသည်',
                 'ကောက်ငွေ ' || to_char(an.total, 'FM999,999,999,999,999')
                   || ' ကျပ် · ယမန်နေ့ငွေ ' || to_char(an.prev_total, 'FM999,999,999,999,999')
                   || ' ကျပ် — ကောက်ခံမှု မှတ်တမ်းများကို စစ်ပါ'
          from (
            select d.created_by, d.day, d.total, d.first_frn, c.cord, pf.pname,
                   (select x.total from (
                      select created_by, payment_date as day, sum(amount) as total
                      from agent_payments where created_by is not null
                      group by created_by, payment_date
                    ) x where x.created_by = d.created_by and x.day = d.day - 1) as prev_total
            from (
              select created_by, payment_date as day, sum(amount) as total, min(frn) as first_frn
              from payments_f where created_by is not null
              group by created_by, payment_date
            ) d
            join (
              select created_by, min(first_frn) as cord
              from (
                select created_by, payment_date as day, min(frn) as first_frn
                from payments_f where created_by is not null
                group by created_by, payment_date
              ) dd
              group by created_by
            ) c on c.created_by = d.created_by
            join prof pf on pf.id = d.created_by
            where d.total >= 100000
          ) an
          where an.prev_total is not null and an.prev_total > 0 and an.total * 2 >= 3 * an.prev_total

          union all
          -- sec 9: disputes unresolved for more than 7 days.
          select 9, d.frn, 'dispute', 'medium', 'disputes', d.id::text,
                 ((d.created_at at time zone 'UTC')::date)::text,
                 coalesce(a.name, '—'),
                 'အငြင်းပွားမှု ' || (v_today - (d.created_at at time zone 'UTC')::date) || ' ရက် ကြာပြီ — မဖြေရှင်းရသေးပါ',
                 'အငြင်းပွားမှု စာမျက်နှာတွင် ပြန်ဖြေပြီး ပိတ်ပါ'
          from disputes_f d
          left join agents a on a.id = d.agent_id
          where d.status <> 'closed'
            and (v_today - (d.created_at at time zone 'UTC')::date) > 7

          union all
          -- sec 10: backup freshness.
          select 10, 0, 'system', 'medium', 'app_settings', 'last_backup_at',
                 v_today::text,
                 'Backup',
                 'Backup တစ်ခါမှ မလုပ်ရသေးပါ',
                 'ပင်မ စာမျက်နှာမှ Backup ဒေါင်းလုပ် လုပ်ပါ'
          where v_bk is null

          union all
          select 10, 0, 'system', 'medium', 'app_settings', 'last_backup_at',
                 left(v_bk, 10),
                 'Backup',
                 'နောက်ဆုံး Backup သည် ' || (v_today - left(v_bk, 10)::date) || ' ရက် ကြာပြီ',
                 'ပင်မ စာမျက်နှာမှ Backup အသစ် ဒေါင်းလုပ် လုပ်ပါ'
          where v_bk is not null
            and v_bk ~ '^\d{4}-\d{2}-\d{2}'
            and (v_today - left(v_bk, 10)::date) > 7
        ) b
      ) s
    ), '[]'::jsonb),
    'counts', jsonb_build_object(
      'entries', (select count(*) from daily_entries),
      'deposits', (select count(*) from agent_deposits),
      'payroll', (select count(*) from payroll_runs),
      'expenses', (select count(*) from expenses)
    )
  ) into v_result;

  return v_result;
end $$;

revoke all on function public.data_quality_scan() from public, anon;
grant execute on function public.data_quality_scan() to authenticated;

-- END MIGRATION: 0022_data_quality_scan.sql


-- ============================================================
-- BEGIN MIGRATION: 0023_agent_stats_inventory_rpc.sql
-- ============================================================
-- 0023_agent_stats_inventory_rpc.sql — Click-through audit fixes (wave 2,
-- 2026-11-04): per-agent and inventory aggregates move server-side.
--
-- Problem: AgentDetailPage and CloseoutPage computed bottles-held by
-- reducing over client-fetched daily_entries. PostgREST silently caps
-- every response at 1,000 rows, so for an agent with 1,312 entry rows the
-- detail page showed held 1,071 and the close-out wizard 1,065 while the
-- true figure (SQL over all rows, and the Agents list via
-- agent_held_totals) is 1,396. The wizard also PRE-FILLS "returned" with
-- that wrong held, which would overstate missing bottles at close-out and
-- overcharge the agent. InventoryPage likewise downloaded all 12,423
-- entry rows just to compute delivered/returned sums.
--
-- agent_detail_stats(p_agent): every aggregate the detail and close-out
-- pages need, computed over the FULL tables. Access: staff-plus (the
-- pages' own roles), OR the agent themself when p_agent is their linked
-- agent (so an agent-scoped caller can never read another agent's stats).
-- inventory_totals(): the movement/entry sums behind the stock formulas,
-- mirroring InventoryPage's client math exactly (movement kinds in/out
-- are legacy and were ignored by the page; entries supply out/in).
-- Gate style mirrors 0022: raise 42501 for unauthorized callers.

create or replace function public.agent_detail_stats(p_agent uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
begin
  if not (
    public.is_staff_plus()
    or exists (
      select 1 from public.profiles p
      where p.id = auth.uid() and p.active and p.agent_id = p_agent
    )
  ) then
    raise exception 'agent_detail_stats: not allowed'
      using errcode = '42501';
  end if;

  return (
    select jsonb_build_object(
      'held', coalesce(sum(delivered_qty - returned_qty), 0),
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
  );
end;
$$;

revoke execute on function public.agent_detail_stats(uuid) from public, anon;
grant execute on function public.agent_detail_stats(uuid) to authenticated;

create or replace function public.inventory_totals()
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
begin
  if not public.is_staff_plus() then
    raise exception 'inventory_totals: not allowed'
      using errcode = '42501';
  end if;

  return (
    select jsonb_build_object(
      'produced', coalesce(sum(bottles) filter (where kind = 'produce'), 0),
      'purchased', coalesce(sum(bottles) filter (where kind = 'purchase'), 0),
      'damaged', coalesce(sum(bottles) filter (where kind = 'damage'), 0),
      'adjustments', coalesce(sum(bottles) filter (where kind = 'adjust'), 0)
    )
    from public.inventory_movements
  ) || (
    select jsonb_build_object(
      'outQty', coalesce(sum(delivered_qty), 0),
      'inQty', coalesce(sum(returned_qty), 0)
    )
    from public.daily_entries
  );
end;
$$;

revoke execute on function public.inventory_totals() from public, anon;
grant execute on function public.inventory_totals() to authenticated;

-- END MIGRATION: 0023_agent_stats_inventory_rpc.sql


-- ============================================================
-- BEGIN MIGRATION: 0024_my_card_tier.sql
-- ============================================================
-- 0024: an agent's own sales-card tier, for the wallet face on My Page.
-- The tier rule mirrors CollectionsPage exactly: rank all agents by
-- lifetime sales (sum of daily_entries.amount), split into thirds — top
-- gold, middle white, bottom black; zero sales is always black. Returns
-- ONLY the caller's tier, rank and the agent count — never another agent's
-- figures (agents cannot call collections_summary; that stays staff-plus).
create or replace function public.my_card_tier()
returns table(tier text, sales_rank int, agent_count int)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_agent uuid;
  v_rank int;
  v_count int;
  v_sales bigint;
  v_tier text;
begin
  select agent_id into v_agent
  from profiles
  where id = auth.uid() and active;

  if v_agent is null then
    return;
  end if;

  with sales as (
    select a.id, a.created_at, coalesce(sum(e.amount), 0)::bigint as total
    from agents a
    left join daily_entries e on e.agent_id = a.id
    group by a.id, a.created_at
  ),
  ranked as (
    select id, total,
           row_number() over (order by total desc, created_at asc, id asc) as rn,
           count(*) over () as cnt
    from sales
  )
  select rn::int, cnt::int, total into v_rank, v_count, v_sales
  from ranked
  where id = v_agent;

  if v_rank is null then
    return;
  end if;

  v_tier := case
    when v_sales <= 0 then 'black'
    when v_rank <= ceil(v_count / 3.0) then 'gold'
    when v_rank <= ceil(2 * v_count / 3.0) then 'white'
    else 'black'
  end;

  return query select v_tier, v_rank, v_count;
end;
$$;

revoke execute on function public.my_card_tier() from public, anon;
grant execute on function public.my_card_tier() to authenticated;

-- END MIGRATION: 0024_my_card_tier.sql


-- ============================================================
-- BEGIN MIGRATION: 0025_data_quality_scan_ts_by.sql
-- ============================================================
-- 0025: data_quality_scan gains per-issue 'ts' (the flagged record's
-- created_at) and 'by' (the recorder's display name), so the Data
-- Quality page can show which day, at what time, and by whom each
-- flagged record was entered. Full replacement of the 0022 body
-- with only the issue-JSON construction changed.
-- 0022_data_quality_scan.sql — Server-side data-quality scan RPC.
--
-- Performance wave P3: DataQualityPage used to fetchAll-scan
-- daily_entries / agent_payments / agent_deposits / payroll_runs /
-- expenses / write_offs / disputes / profiles in the browser and run
-- every check in JS (at 12,423 entries it produced ~15k issues and
-- took the better part of a minute; per-row RLS helper evaluation on
-- the client fetches was the bottleneck). This RPC reproduces
-- runChecks (src/pages/DataQualityPage.tsx) check-for-check in one
-- security-definer query and returns the finished issue list plus the
-- row counts the page header displays.
--
-- Return shape:
--   { "issues": [ {kind, severity, table, recordId, date, name,
--                  problem, suggestion}, ... ],
--     "counts": { "entries": n, "deposits": n, "payroll": n,
--                 "expenses": n } }
-- Issues come back in the page's final order: severity rank
-- (high < medium < low), then date DESC, stable within ties — the
-- (sec, ord) keys below recreate the page's append order so ties
-- resolve exactly as the JS stable sort did. The page still owns the
-- `locked` flag (month_locks lookup) and all rendering/filtering.
--
-- Fidelity notes (JS -> SQL semantics):
-- * All money/qty columns are integer/bigint, so the JS Number()
--   casts and |a-b| > 0.5 tolerances collapse to exact integer
--   compares (<> 0, <= -1, >= 1 as appropriate).
-- * fmt(x) in the page is Math.round(x).toLocaleString('en-US');
--   here to_char(x, 'FM999,999,999,999,999') (after round() where the
--   page rounds a quotient). Values interpolated WITHOUT fmt() in the
--   page (row counts, ages, percents) are concatenated raw here too.
-- * "Fetch order" in the page is (created_at, id) per table; the
--   per-entry iteration order is entry_date asc, stable over fetch
--   order. Both are recreated with row_number() keys.
-- * daysBetween on date-only strings is plain date subtraction.
-- * The night-entry check uses the Asia/Yangon hour of created_at
--   (the page adds 6.5h to the UTC timestamp — the same instant).
-- * Dispute dates/ages use the UTC calendar date of created_at (the
--   page slices the ISO string PostgREST returns).
-- * The running bottle balance clamps at 0 after every row; in SQL
--   cval = ssum - least(0, running-min(ssum)) is exactly that clamped
--   value, and hval = lag(cval) + delivered - returned is the
--   pre-clamp value the checks test.
-- * Owner/manager gate: is_owner_manager() (0006) — the effective-role
--   helper the page's own route gate relies on (primary role, plus
--   co_owner counts as manager, plus user_roles extras). Bare
--   app_role() would lock out co_owner users who can open the page.

create or replace function data_quality_scan() returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_today date := (now() at time zone 'Asia/Yangon')::date;
  v_bk_json jsonb;
  v_bk text;
  v_result jsonb;
begin
  if not is_owner_manager() then
    raise exception 'data_quality_scan: owner/manager only'
      using errcode = '42501';
  end if;

  -- Backup stamp, mirroring getLastBackupAt() (src/lib/backup.ts): the
  -- app_settings value must be a JSON string; tolerate the legacy
  -- double-encoded shape (a string containing a quoted ISO string).
  select value into v_bk_json from app_settings where key = 'last_backup_at';
  if v_bk_json is not null and jsonb_typeof(v_bk_json) = 'string' then
    v_bk := v_bk_json #>> '{}';
    if v_bk is not null and left(v_bk, 1) = '"' then
      v_bk := v_bk::jsonb #>> '{}';
    end if;
  end if;

  with
  prof as (
    select p.id, coalesce(nullif(btrim(p.display_name), ''), p.username) as pname
    from profiles p
  ),
  entries_f as (
    select e.*, row_number() over (order by e.created_at, e.id) as frn
    from daily_entries e
  ),
  payments_f as (
    select p.*, row_number() over (order by p.created_at, p.id) as frn
    from agent_payments p
  ),
  writeoffs_f as (
    select w.*, row_number() over (order by w.created_at, w.id) as frn
    from write_offs w
  ),
  deposits_f as (
    select d.*, row_number() over (order by d.created_at, d.id) as frn
    from agent_deposits d
  ),
  payroll_f as (
    select p.*, row_number() over (order by p.created_at, p.id) as frn
    from payroll_runs p
  ),
  expenses_f as (
    select x.*, row_number() over (order by x.created_at, x.id) as frn
    from expenses x
  ),
  disputes_f as (
    select d.*, row_number() over (order by d.created_at, d.id) as frn
    from disputes d
  ),
  -- Per-entry iteration order: entry_date asc, stable over fetch order.
  ent_sorted as (
    select e.*, row_number() over (order by e.entry_date, e.created_at, e.id) as srn
    from daily_entries e
  ),
  -- Running bottle balance (see header note for the clamp identity).
  held1 as (
    select s.id, s.agent_id, s.agent_name, s.entry_date, s.created_at, s.srn,
           s.delivered_qty, s.returned_qty,
           sum(s.delivered_qty - s.returned_qty) over (
             partition by s.agent_id
             order by s.entry_date, s.created_at, s.id
             rows between unbounded preceding and current row
           ) as ssum
    from ent_sorted s
    where s.agent_id is not null
  ),
  held2 as (
    select h.*,
           h.ssum - least(0::bigint, min(h.ssum) over (
             partition by h.agent_id
             order by h.entry_date, h.created_at, h.id
             rows between unbounded preceding and current row
           )) as cval
    from held1 h
  ),
  held3 as (
    select h.*,
           lag(h.cval, 1, 0) over (
             partition by h.agent_id
             order by h.entry_date, h.created_at, h.id
           ) + h.delivered_qty - h.returned_qty as hval
    from held2 h
  ),
  final_held as (
    select distinct on (h.agent_id) h.agent_id, h.cval
    from held3 h
    order by h.agent_id, h.entry_date desc, h.created_at desc, h.id desc
  ),
  -- First fetch-order appearance per agent (the page's Map order).
  agent_first as (
    select e.agent_id, min(e.frn) as ffrn
    from entries_f e
    where e.agent_id is not null
    group by e.agent_id
  ),
  -- Debt FIFO: d = what a trip still owes before payments/write-offs.
  entd as (
    select e.*,
           e.delivered_qty::bigint * e.unit_price - e.amount_collected as d
    from daily_entries e
    where e.agent_id is not null
  ),
  pool as (
    select u.agent_id, sum(u.amount) as pool0
    from (
      select agent_id, amount from agent_payments where agent_id is not null
      union all
      select agent_id, amount from write_offs where agent_id is not null
    ) u
    group by u.agent_id
  ),
  fifo1 as (
    select t.*,
           coalesce(p.pool0, 0) + sum(case when t.d < 0 then -t.d else 0 end)
             over (partition by t.agent_id) as pool1
    from entd t
    left join pool p on p.agent_id = t.agent_id
  ),
  fifo2 as (
    select f.*,
           sum(case when f.d > 0 then f.d else 0 end) over (
             partition by f.agent_id
             order by f.entry_date, f.created_at, f.id
             rows between unbounded preceding and 1 preceding
           ) as cum_before
    from fifo1 f
  ),
  fifo3 as (
    select f.*,
           case when f.d > 0
                then greatest(0::bigint, f.d - greatest(0::bigint, f.pool1 - coalesce(f.cum_before, 0)))
                else 0::bigint end as left_amt
    from fifo2 f
  ),
  aging as (
    select a.agent_id, sum(a.left_amt) as owed
    from fifo3 a
    where a.left_amt > 0
    group by a.agent_id
  ),
  oldest as (
    select distinct on (o.agent_id) o.agent_id, o.entry_date, o.agent_name
    from fifo3 o
    where o.left_amt > 0
    order by o.agent_id, o.entry_date, o.created_at, o.id
  ),
  -- Negative total balance per agent (over-collected).
  bal as (
    select u.aid, sum(u.delta) as bal
    from (
      select agent_id as aid, (amount - amount_collected) as delta
      from daily_entries where agent_id is not null
      union all
      select agent_id, -amount from agent_payments where agent_id is not null
      union all
      select agent_id, -amount from write_offs where agent_id is not null
    ) u
    group by u.aid
  ),
  bal_ord as (
    select z.aid, min(z.ordv) as o
    from (
      select agent_id as aid, frn as ordv from entries_f where agent_id is not null
      union all
      select agent_id, 1000000 + frn from payments_f where agent_id is not null
      union all
      select agent_id, 2000000 + frn from writeoffs_f where agent_id is not null
    ) z
    group by z.aid
  ),
  dep_bottles as (
    select d.agent_id, sum(d.bottles)::bigint as db
    from agent_deposits d
    group by d.agent_id
  )
  select jsonb_build_object(
    'issues', coalesce((
      select jsonb_agg(s.iss order by s.rk, s.dt desc, s.sec, s.ord)
      from (
        select b.sec, b.ord, b.dt,
               case b.severity when 'high' then 0 when 'medium' then 1 else 2 end as rk,
               jsonb_build_object(
                 'kind', b.kind, 'severity', b.severity, 'table', b.tbl,
                 'recordId', b.rid, 'date', b.dt, 'name', b.nm,
                 'problem', b.problem, 'suggestion', b.suggestion,
                 -- When the flagged record was entered, and by whom
                 -- (owner request: settle questions with staff by day,
                 -- time and responsible person). Looked up by
                 -- (table, recordId) so the per-check branches stay
                 -- untouched; aggregate/system issues and the
                 -- per-collector anomaly rows (recordId = the collector)
                 -- find no row and keep null — date only, as before.
                 'ts', case b.tbl
                   when 'daily_entries' then (select e.created_at from daily_entries e where e.id = b.rid::uuid)
                   when 'agent_payments' then (select p.created_at from agent_payments p where p.id = b.rid::uuid)
                   when 'agent_deposits' then (select d.created_at from agent_deposits d where d.id = b.rid::uuid)
                   when 'expenses' then (select x.created_at from expenses x where x.id = b.rid::uuid)
                   when 'payroll_runs' then (select r.created_at from payroll_runs r where r.id = b.rid::uuid)
                   when 'disputes' then (select q.created_at from disputes q where q.id = b.rid::uuid)
                 end,
                 'by', case b.tbl
                   when 'daily_entries' then (select pr.pname from daily_entries e join prof pr on pr.id = e.created_by where e.id = b.rid::uuid)
                   when 'agent_payments' then (select pr.pname from agent_payments p join prof pr on pr.id = p.created_by where p.id = b.rid::uuid)
                   when 'agent_deposits' then (select pr.pname from agent_deposits d join prof pr on pr.id = d.created_by where d.id = b.rid::uuid)
                   when 'expenses' then (select pr.pname from expenses x join prof pr on pr.id = x.created_by where x.id = b.rid::uuid)
                   when 'payroll_runs' then (select pr.pname from payroll_runs r join prof pr on pr.id = r.created_by where r.id = b.rid::uuid)
                 end
               ) as iss
        from (
          -- sec 0: duplicates — same agent + day, identical numbers;
          -- one issue per row after the first (fetch order).
          select 0 as sec, r.frn as ord, 'duplicate' as kind, 'high' as severity,
                 'daily_entries' as tbl, r.id::text as rid,
                 r.entry_date::text as dt,
                 coalesce(r.agent_name, a.name, '—') as nm,
                 'တစ်ရက်တည်းတွင် မှတ်တမ်း ' || d.cnt || ' ခု (ဂဏန်းတူ)' as problem,
                 'ထပ်နေသော မှတ်တမ်းကို ဖျက်ပါ' as suggestion
          from (
            select e.*,
                   row_number() over (
                     partition by e.agent_id, e.entry_date
                     order by e.created_at, e.id
                   ) as grn
            from entries_f e
            where e.agent_id is not null
          ) r
          join (
            select agent_id, entry_date, count(*) as cnt
            from daily_entries
            where agent_id is not null
            group by agent_id, entry_date
            having count(*) >= 2
               and min(delivered_qty) = max(delivered_qty)
               and min(returned_qty) = max(returned_qty)
               and min(amount_collected) = max(amount_collected)
          ) d on d.agent_id = r.agent_id and d.entry_date = r.entry_date
          left join agents a on a.id = r.agent_id
          where r.grn > 1

          union all
          -- sec 1: per-entry checks (sub-order follows the page's
          -- check order inside its per-entry loop).
          select 1, e.srn * 16 + 1, 'impossible', 'high', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'အနုတ်ဂဏန်း ပါနေသည်',
                 'ဂဏန်းကို 0 သို့မဟုတ် အမှန်ဖြင့် ပြင်ပါ'
          from ent_sorted e
          left join agents a on a.id = e.agent_id
          where e.delivered_qty < 0 or e.returned_qty < 0 or e.amount_collected < 0

          union all
          select 1, e.srn * 16 + 2, 'impossible', 'medium', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'တစ်ရက် ' || to_char(e.delivered_qty::bigint, 'FM999,999,999,999,999') || ' ဘူး ပို့ — အလွန်များသည်',
                 'ဂဏန်း ထပ်ရိုက်မိခြင်း ရှိမရှိ စစ်ပါ'
          from ent_sorted e
          left join agents a on a.id = e.agent_id
          where e.delivered_qty > 2000

          union all
          select 1, e.srn * 16 + 3, 'impossible', 'medium', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'အနာဂတ်ရက်စွဲ',
                 'ရက်စွဲကို မှန်အောင် ပြင်ပါ'
          from ent_sorted e
          left join agents a on a.id = e.agent_id
          where e.entry_date > v_today

          union all
          select 1, e.srn * 16 + 4, 'impossible', 'low', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'ဂဏန်းအားလုံး 0 — အလွတ်မှတ်တမ်း',
                 'မလိုအပ်ပါက ဖျက်ပါ'
          from ent_sorted e
          left join agents a on a.id = e.agent_id
          where e.delivered_qty = 0 and e.returned_qty = 0 and e.amount_collected = 0
            and (e.notes is null or btrim(e.notes) = '')

          union all
          select 1, e.srn * 16 + 5, 'mismatch', 'high', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'ရောင်းငွေ မကိုက် — ' || to_char(e.delivered_qty::bigint, 'FM999,999,999,999,999')
                   || ' × ' || to_char(e.unit_price::bigint, 'FM999,999,999,999,999')
                   || ' = ' || to_char(e.delivered_qty::bigint * e.unit_price, 'FM999,999,999,999,999')
                   || ' ဖြစ်ရမည် (မှတ်ထား ' || to_char(e.amount, 'FM999,999,999,999,999') || ')',
                 'မှတ်တမ်းကို စစ်ပြီး ပြင်ပါ'
          from ent_sorted e
          left join agents a on a.id = e.agent_id
          where e.amount <> e.delivered_qty::bigint * e.unit_price

          union all
          select 1, e.srn * 16 + 6, 'snapshot', 'medium', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'ကိုယ်စားလှယ် အမည် မှတ်တမ်း (snapshot) ပျောက်နေသည်',
                 'မှတ်တမ်းကို တစ်ခါ ပြန်သိမ်းပါ (အမည် အလိုအလျောက် ပြန်ဝင်မည်)'
          from ent_sorted e
          left join agents a on a.id = e.agent_id
          where e.agent_id is not null
            and (e.agent_name is null or btrim(e.agent_name) = '')

          union all
          select 1, h.srn * 16 + 7, 'impossible', 'high', 'daily_entries', h.id::text,
                 h.entry_date::text,
                 coalesce(h.agent_name, a.name, '—'),
                 'ပို့ထားသည်ထက် ဗူးခွံ ပိုပြန်ယူ (လက်ကျန် ' || to_char(h.hval, 'FM999,999,999,999,999') || ')',
                 'ပြန်ယူဗူးခွံ အရေအတွက် သို့မဟုတ် ယခင်ပို့ဘူးကို စစ်ပြီး ပြင်ပါ'
          from held3 h
          left join agents a on a.id = h.agent_id
          where h.hval < 0

          union all
          select 1, h.srn * 16 + 8, 'impossible', 'medium', 'daily_entries', h.id::text,
                 h.entry_date::text,
                 coalesce(h.agent_name, a.name, '—'),
                 'လက်ကျန် ' || to_char(h.hval, 'FM999,999,999,999,999')
                   || ' ဘူး — ကန့်သတ်ချက် ' || to_char(a.bottle_limit::bigint, 'FM999,999,999,999,999') || ' ကျော်',
                 'ကန့်သတ်ချက် တိုးပါ သို့မဟုတ် ပို့ဘူးကို စစ်ပါ'
          from held3 h
          join agents a on a.id = h.agent_id
          where a.bottle_limit > 0 and h.hval > a.bottle_limit

          union all
          select 1, e.srn * 16 + 9, 'mismatch', 'medium', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'ယူနစ်ဈေး ' || to_char(e.unit_price::bigint, 'FM999,999,999,999,999')
                   || ' ≠ ကိုယ်စားလှယ်ဈေး ' || to_char(a.default_unit_price::bigint, 'FM999,999,999,999,999'),
                 'မှတ်တမ်းကို တစ်ခါ ပြန်သိမ်းပါ (ဈေး အလိုအလျောက် ညှိမည်)'
          from ent_sorted e
          join agents a on a.id = e.agent_id
          where e.unit_price <> a.default_unit_price

          union all
          -- sec 2: deposit amount mismatch.
          select 2, d.frn, 'mismatch', 'high', 'agent_deposits', d.id::text,
                 d.deposit_date::text,
                 coalesce(d.agent_name, a.name, '—'),
                 'အပေါင် ' || to_char(d.bottles::bigint, 'FM999,999,999,999,999')
                   || ' × ' || to_char(d.price_per_bottle::bigint, 'FM999,999,999,999,999')
                   || ' = ' || to_char(d.bottles::bigint * d.price_per_bottle, 'FM999,999,999,999,999')
                   || ' ဖြစ်ရမည် (မှတ်ထား ' || to_char(d.amount, 'FM999,999,999,999,999') || ')',
                 'ပမာဏကို ' || to_char(d.bottles::bigint * d.price_per_bottle, 'FM999,999,999,999,999') || ' ကျပ် သို့ ပြင်ပါ'
          from deposits_f d
          left join agents a on a.id = d.agent_id
          where d.amount <> d.bottles::bigint * d.price_per_bottle

          union all
          -- sec 3: payroll checks.
          select 3, p.frn * 4 + 1, 'mismatch', 'high', 'payroll_runs', p.id::text,
                 p.month,
                 coalesce(pr.pname, ''),
                 'လစာ ' || to_char(p.base, 'FM999,999,999,999,999')
                   || ' + ' || to_char(p.bonus, 'FM999,999,999,999,999')
                   || ' − ' || to_char(p.deduction, 'FM999,999,999,999,999')
                   || ' = ' || to_char(p.base + p.bonus - p.deduction, 'FM999,999,999,999,999')
                   || ' (မှတ်ထား ' || to_char(p.net, 'FM999,999,999,999,999') || ')',
                 'လစာကို ပြန်တွက်ပါ'
          from payroll_f p
          left join prof pr on pr.id = p.user_id
          where p.base + p.bonus - p.deduction <> p.net

          union all
          select 3, p.frn * 4 + 2, 'impossible', 'medium', 'payroll_runs', p.id::text,
                 p.month,
                 coalesce(pr.pname, ''),
                 'အသားတင်လစာ အနုတ်',
                 'advance အရစ်ကျ ပမာဏကို လျှော့ပါ'
          from payroll_f p
          left join prof pr on pr.id = p.user_id
          where p.net < 0

          union all
          -- sec 4: expense checks.
          select 4, x.frn * 4 + 1, 'impossible', 'medium', 'expenses', x.id::text,
                 x.expense_date::text,
                 x.title,
                 'ကုန်ကျငွေ 0 သို့မဟုတ် အနုတ်',
                 'ပမာဏကို ပြင်ပါ သို့မဟုတ် ဖျက်ပါ'
          from expenses_f x
          where x.amount <= 0

          union all
          select 4, x.frn * 4 + 2, 'impossible', 'medium', 'expenses', x.id::text,
                 x.expense_date::text,
                 x.title,
                 'အနာဂတ်ရက်စွဲ',
                 'ရက်စွဲကို ပြင်ပါ'
          from expenses_f x
          where x.expense_date > v_today

          union all
          -- sec 5: negative total balance per agent.
          select 5, o.o, 'debt', 'high', 'agents', b.aid::text,
                 v_today::text,
                 coalesce(a.name, '—'),
                 'ကိုယ်စားလှယ် လက်ကျန် အနုတ် ' || to_char(b.bal, 'FM999,999,999,999,999') || ' ကျပ် — ငွေ ပိုကောက်ခံထားသည်',
                 'ကောက်ခံမှု မှတ်တမ်းများကို စစ်ပါ'
          from bal b
          join bal_ord o on o.aid = b.aid
          left join agents a on a.id = b.aid
          where b.bal < 0

          union all
          -- sec 6: debt aging (oldest unpaid trip older than 30 days).
          select 6, f.ffrn * 2, 'debt',
                 case when (v_today - o.entry_date) > 60 then 'high' else 'medium' end,
                 'agents', g.agent_id::text,
                 o.entry_date::text,
                 coalesce(o.agent_name, a.name, '—'),
                 'ကြွေး ' || to_char(g.owed, 'FM999,999,999,999,999')
                   || ' ကျပ် — အဟောင်းဆုံး ' || (v_today - o.entry_date) || ' ရက် ကြာပြီ',
                 case when (v_today - o.entry_date) > 60
                      then 'ယနေ့ပဲ ဖုန်းဆက်ကောက်ပါ၊ ငွေမရမချင်း ထပ်မပို့ပါနှင့်'
                      else 'ကိုယ်စားလှယ်ကို သတိပေးပြီး ကောက်ခံရန် စီစဉ်ပါ' end
          from aging g
          join oldest o on o.agent_id = g.agent_id
          join agent_first f on f.agent_id = g.agent_id
          left join agents a on a.id = g.agent_id
          where (v_today - o.entry_date) > 30

          union all
          -- sec 6b: bottles held beyond deposit coverage.
          select 6, f.ffrn * 2 + 1, 'mismatch', 'medium', 'agents', fh.agent_id::text,
                 v_today::text,
                 a.name,
                 'လက်ကျန် ' || to_char(fh.cval, 'FM999,999,999,999,999')
                   || ' ဘူး > အပေါင်ယူထား ' || to_char(db.db, 'FM999,999,999,999,999') || ' ဘူး',
                 'ကျန် ' || to_char(fh.cval - db.db, 'FM999,999,999,999,999') || ' ဘူးအတွက် အပေါင် ထပ်ယူပါ သို့မဟုတ် ဘူးခွံ ပြန်သိမ်းပါ'
          from final_held fh
          join dep_bottles db on db.agent_id = fh.agent_id
          join agents a on a.id = fh.agent_id
          join agent_first f on f.agent_id = fh.agent_id
          where db.db > 0 and fh.cval > db.db

          union all
          -- sec 7: suspicious habits (>=20 bottles with 0 collected;
          -- records entered late at night, Yangon time).
          select 7, e.frn * 4 + 1, 'suspicious', 'low', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 to_char(e.delivered_qty::bigint, 'FM999,999,999,999,999') || ' ဘူး ပို့ပြီး ငွေ 0 လက်ခံ',
                 'အကြွေးသက်သက်ဟုတ်မဟုတ် ပို့သူဝန်ထမ်းကို မေးပါ'
          from entries_f e
          left join agents a on a.id = e.agent_id
          where e.delivered_qty >= 20 and e.amount_collected = 0

          union all
          select 7, e.frn * 4 + 2, 'suspicious', 'low', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'ညနက် ' || lpad((extract(hour from (e.created_at at time zone 'Asia/Yangon'))::int)::text, 2, '0')
                   || ' နာရီတွင် ထည့်သွင်း'
                   || case when coalesce(pr.pname, '') <> '' then ' (' || pr.pname || ')' else '' end,
                 'အချိန်လွန်ထည့်ရသည့် အကြောင်းကို စစ်ပါ'
          from entries_f e
          left join agents a on a.id = e.agent_id
          left join prof pr on pr.id = e.created_by
          where extract(hour from (e.created_at at time zone 'Asia/Yangon'))::int >= 22
             or extract(hour from (e.created_at at time zone 'Asia/Yangon'))::int < 5

          union all
          -- sec 8: collection anomalies — per collector (payments
          -- created_by), per day, totals >= 100,000 only. Rule (a):
          -- day >= 3x the trailing-7-day daily average (only days
          -- present in the data form the baseline; missing days count
          -- as 0 in the average). Rule (b): day >= 1.5x previous day.
          select 8, an.cord * 1000000 + an.first_frn * 4 + 0, 'collection_anomaly', 'high',
                 'agent_payments', an.created_by::text,
                 an.day::text,
                 an.pname,
                 an.pname || ' သည် ပုံမှန်ထက် ၃ ဆပိုများသော ငွေကို ကောက်ခံခဲ့သည်',
                 'ကောက်ငွေ ' || to_char(an.total, 'FM999,999,999,999,999')
                   || ' ကျပ် · ပုံမှန်ငွေ ' || to_char(round(an.wsum / 7.0)::bigint, 'FM999,999,999,999,999')
                   || ' ကျပ် — ကောက်ခံမှု မှတ်တမ်းများကို စစ်ပါ'
          from (
            select d.created_by, d.day, d.total, d.first_frn, c.cord, pf.pname,
                   (select sum(x.total) from (
                      select created_by, payment_date as day, sum(amount) as total
                      from agent_payments where created_by is not null
                      group by created_by, payment_date
                    ) x where x.created_by = d.created_by and x.day >= d.day - 7 and x.day < d.day) as wsum,
                   (select count(*) from (
                      select created_by, payment_date as day, sum(amount) as total
                      from agent_payments where created_by is not null
                      group by created_by, payment_date
                    ) x where x.created_by = d.created_by and x.day >= d.day - 7 and x.day < d.day) as wcnt
            from (
              select created_by, payment_date as day, sum(amount) as total, min(frn) as first_frn
              from payments_f where created_by is not null
              group by created_by, payment_date
            ) d
            join (
              select created_by, min(first_frn) as cord
              from (
                select created_by, payment_date as day, min(frn) as first_frn
                from payments_f where created_by is not null
                group by created_by, payment_date
              ) dd
              group by created_by
            ) c on c.created_by = d.created_by
            join prof pf on pf.id = d.created_by
            where d.total >= 100000
          ) an
          where an.wcnt > 0 and an.wsum > 0 and an.total * 7 >= 3 * an.wsum

          union all
          select 8, an.cord * 1000000 + an.first_frn * 4 + 1, 'collection_anomaly', 'high',
                 'agent_payments', an.created_by::text,
                 an.day::text,
                 an.pname,
                 an.pname || ' ကောက်ခံသောငွေသည် ယမန်နေ့၏ ' || round(an.total * 100.0 / an.prev_total) || '% ရှိသည်',
                 'ကောက်ငွေ ' || to_char(an.total, 'FM999,999,999,999,999')
                   || ' ကျပ် · ယမန်နေ့ငွေ ' || to_char(an.prev_total, 'FM999,999,999,999,999')
                   || ' ကျပ် — ကောက်ခံမှု မှတ်တမ်းများကို စစ်ပါ'
          from (
            select d.created_by, d.day, d.total, d.first_frn, c.cord, pf.pname,
                   (select x.total from (
                      select created_by, payment_date as day, sum(amount) as total
                      from agent_payments where created_by is not null
                      group by created_by, payment_date
                    ) x where x.created_by = d.created_by and x.day = d.day - 1) as prev_total
            from (
              select created_by, payment_date as day, sum(amount) as total, min(frn) as first_frn
              from payments_f where created_by is not null
              group by created_by, payment_date
            ) d
            join (
              select created_by, min(first_frn) as cord
              from (
                select created_by, payment_date as day, min(frn) as first_frn
                from payments_f where created_by is not null
                group by created_by, payment_date
              ) dd
              group by created_by
            ) c on c.created_by = d.created_by
            join prof pf on pf.id = d.created_by
            where d.total >= 100000
          ) an
          where an.prev_total is not null and an.prev_total > 0 and an.total * 2 >= 3 * an.prev_total

          union all
          -- sec 9: disputes unresolved for more than 7 days.
          select 9, d.frn, 'dispute', 'medium', 'disputes', d.id::text,
                 ((d.created_at at time zone 'UTC')::date)::text,
                 coalesce(a.name, '—'),
                 'အငြင်းပွားမှု ' || (v_today - (d.created_at at time zone 'UTC')::date) || ' ရက် ကြာပြီ — မဖြေရှင်းရသေးပါ',
                 'အငြင်းပွားမှု စာမျက်နှာတွင် ပြန်ဖြေပြီး ပိတ်ပါ'
          from disputes_f d
          left join agents a on a.id = d.agent_id
          where d.status <> 'closed'
            and (v_today - (d.created_at at time zone 'UTC')::date) > 7

          union all
          -- sec 10: backup freshness.
          select 10, 0, 'system', 'medium', 'app_settings', 'last_backup_at',
                 v_today::text,
                 'Backup',
                 'Backup တစ်ခါမှ မလုပ်ရသေးပါ',
                 'ပင်မ စာမျက်နှာမှ Backup ဒေါင်းလုပ် လုပ်ပါ'
          where v_bk is null

          union all
          select 10, 0, 'system', 'medium', 'app_settings', 'last_backup_at',
                 left(v_bk, 10),
                 'Backup',
                 'နောက်ဆုံး Backup သည် ' || (v_today - left(v_bk, 10)::date) || ' ရက် ကြာပြီ',
                 'ပင်မ စာမျက်နှာမှ Backup အသစ် ဒေါင်းလုပ် လုပ်ပါ'
          where v_bk is not null
            and v_bk ~ '^\d{4}-\d{2}-\d{2}'
            and (v_today - left(v_bk, 10)::date) > 7
        ) b
      ) s
    ), '[]'::jsonb),
    'counts', jsonb_build_object(
      'entries', (select count(*) from daily_entries),
      'deposits', (select count(*) from agent_deposits),
      'payroll', (select count(*) from payroll_runs),
      'expenses', (select count(*) from expenses)
    )
  ) into v_result;

  return v_result;
end $$;

revoke all on function public.data_quality_scan() from public, anon;
grant execute on function public.data_quality_scan() to authenticated;

-- END MIGRATION: 0025_data_quality_scan_ts_by.sql


-- ============================================================
-- BEGIN MIGRATION: 0026_login_security.sql
-- ============================================================
-- 0026_login_security.sql — Login-path hardening (P0 audit Item 2, 2026-11-06).
--
-- Step-0 live verification found three login-abuse holes plus a set of
-- dangerous functions left executable by PUBLIC/anon (31 public functions
-- were anon-executable live):
--   (a) login_logs accepted DIRECT inserts from anon AND authenticated
--       under `with check (true)` (0002) — anyone holding the publishable
--       key could forge login history or flood the table until the Free
--       tier storage filled.
--   (b) record_login_failure(text) was anon-callable — anyone could lock
--       ANY username for 15 minutes at will, repeatedly (lockout-DoS),
--       without ever attempting a real login.
--   (c) insert_notification / om_recipients / send_daily_digest /
--       run_data_quality_alerts were PUBLIC-executable — anyone could
--       forge notifications to any user or fire the digest/DQ jobs at
--       will; agent_outstanding(uuid) was anon-executable, leaking any
--       agent's debt balance to anyone who knew (or guessed) a UUID.
--
-- WHAT THIS MIGRATION DOES
--   1. login_logs: the permissive INSERT policy is dropped. Direct table
--      inserts are then denied to every client role (RLS stays on; the
--      owner-only SELECT policy from 0002 is unchanged). All writes now
--      go through the new SECURITY DEFINER gateway log_login_attempt(),
--      which validates the username, truncates the user-agent, inserts
--      exactly ONE row per call, and silently drops excess volume
--      (rate shaping: max 20 rows per username per minute, max 300 rows
--      per minute overall — far above any human login pace, far below
--      a storage-flood pace).
--   2. Lockout: record_login_failure / clear_login_failures lose their
--      PUBLIC (and, for record_login_failure, all client) EXECUTE grants.
--      clear_login_failures() is different from the other two: it takes
--      no argument and acts only on the caller's OWN username
--      (auth.uid(), 0006), and the app calls it AFTER a successful
--      sign-in (AuthContext.tsx line ~141), so `authenticated` keeps it.
--      record_login_failure(text) is the hard case — see THE TENSION.
--   3. The five dangerous functions are locked down (table below).
--   4. A BEFORE UPDATE/DELETE trigger on profiles makes the final
--      ACTIVE owner undeletable, un-deactivatable and un-re-rolable at
--      the database level. Until now this guard existed only as a UI
--      check in UsersPage.toggleActive, and profiles_update (0002)
--      lets an owner rewrite any profile row — including their own —
--      through the API, locking the business out of its own system.
--
-- THE TENSION (lockout recording happens while logged OUT)
--   AuthContext.signIn() calls record_login_failure AFTER
--   signInWithPassword fails — i.e. as `anon`. Simply revoking anon
--   would silently kill the 5-fail/15-min lockout (0006). The safest
--   working design is the same gateway pattern as (1):
--   log_failed_login(p_username, p_user_agent) is the ONLY client path.
--   It (i) validates the username shape, (ii) returns the existing lock
--   untouched if the account is already locked (repeated attempts during
--   a lock no longer extend it, unlike the raw 0006 counter), (iii)
--   performs the unchanged 0006 counting logic by calling
--   record_login_failure() INTERNALLY, and (iv) writes the login_logs
--   row itself, so the failure is recorded exactly once.
--   The internal call is safe after the revoke: both functions are
--   SECURITY DEFINER owned by the migration role; a caller needs EXECUTE
--   on the gateway only, and the definer context supplies the inner
--   call. VERIFY after applying (SQL editor / PostgREST as anon):
--   rpc/record_login_failure must fail 42501, rpc/log_failed_login must
--   succeed and increment pin_attempts. If a future Postgres change ever
--   broke definer-chained calls, the fallback is to inline the 0006
--   counter body into log_failed_login — do not re-grant the raw RPC.
--
-- REQUIRED APP CHANGE (src/context/AuthContext.tsx — NOT in this file;
-- ship it WITH or BEFORE applying this migration):
--   1. logAttempt() (~lines 28-37): replace
--        supabase.from('login_logs').insert({ username, success,
--          user_agent: navigator.userAgent })
--      with
--        supabase.rpc('log_login_attempt', { p_username: username,
--          p_success: success, p_user_agent: navigator.userAgent })
--      (Keep the surrounding try/catch: logging stays best-effort.)
--   2. Failure path (~lines 109-115): replace
--        supabase.rpc('record_login_failure', { p_username: username })
--      with
--        supabase.rpc('log_failed_login', { p_username: username,
--          p_user_agent: navigator.userAgent })
--      It returns locked_until (timestamptz | null) exactly like the old
--      call. AND delete the `await logAttempt(username, false)` in this
--      branch — log_failed_login already writes that login_logs row;
--      keeping both would double-log every failed attempt.
--   3. Locked pre-check (~lines 98-103): no call change —
--      login_lock_status stays anon-callable (below); its logAttempt
--      now flows through change 1 automatically.
--   4. Success path (~lines 140-145): no change — clear_login_failures
--      keeps its `authenticated` grant and is called post-sign-in; the
--      success logAttempt flows through change 1.
--   Deploy order: if this migration lands BEFORE the app change, nothing
--   breaks hard — the old build's direct login_logs inserts are denied
--   (logAttempt swallows the error; history pauses) and its
--   record_login_failure call returns an error the code already treats
--   as "no lock" (login attempts still work; lockout counting pauses)
--   until the new build deploys.
--
-- FUNCTION GRANT TABLE (evidence = grep of src/ + migrations, 2026-11-06)
--   function                              before (live)   after            evidence
--   ------------------------------------  --------------  -----------------  --------------------------------
--   log_login_attempt(text,bool,text)     — (new)         anon+auth (only)  AuthContext.logAttempt is the
--                                                                           sole login_logs writer in src/
--   log_failed_login(text,text)           — (new)         anon+auth (only)  AuthContext failure path is the
--                                                                           sole record_login_failure caller
--   record_login_failure(text)            PUBLIC/anon/    nobody (gateway   internal: called only by
--                                         authenticated   calls it)         log_failed_login; 0006's grant
--                                                                           to anon/authenticated removed
--   clear_login_failures()                PUBLIC (+auth   authenticated     AuthContext calls it AFTER
--                                         grant, 0006)    only              sign-in; acts on own username
--   login_lock_status(text)               anon+auth       UNCHANGED         pre-login check must work as
--                                                                           anon; returns only a timestamp
--   insert_notification(uuid,text,text,   PUBLIC          nobody            DB-internal only: notify_*
--     text,text,text,text)                                                  triggers (0011/0015) and the
--                                                                           two job functions call it; no
--                                                                           src/ caller. Definer-internal
--                                                                           calls run as owner, unaffected
--   om_recipients(uuid)                   PUBLIC          nobody            DB-internal only (0011/0012/
--                                                                           0015/0017 function bodies)
--   send_daily_digest()                   PUBLIC          nobody            pg_cron only (0012 schedule);
--                                                                           cron runs as the job owner,
--                                                                           not via PUBLIC grants
--   run_data_quality_alerts()             PUBLIC          nobody            pg_cron only (0012 schedule)
--   agent_outstanding(uuid)               PUBLIC (+auth   authenticated     src/ RPC callers, all signed-in
--                                         grant, 0006)    only              pages: AgentsPage, AgentDetail-
--                                                                           Page, CloseoutPage, Collections
--   guard_last_owner()                    — (new)         nobody            trigger function; triggers do
--                                                                           not need caller EXECUTE
--
-- RESIDUAL, DELIBERATELY NOT FIXED HERE: agent_outstanding is SECURITY
-- DEFINER with no caller check, so after this migration any AUTHENTICATED
-- user (incl. an agent login) who knows another agent's UUID can still
-- read that agent's balance. The anon leak (the Step-0 finding) is
-- closed; the authenticated tightening needs a function-body change
-- (staff-plus OR own-agent check) and belongs with the Item-4 test suite
-- so entries_before_write's internal call is covered by a test first.
--
-- LEFT FOR THE LIVE-GRANT SWEEP (not touched here, by design): Step-0
-- counted 31 PUBLIC-executable functions. This migration only revokes
-- the ones classified above from traced call sites. The rest — RLS
-- helpers that MUST stay executable by authenticated because policies
-- evaluate them as the querying user (app_role, app_agent_id, has_role,
-- is_owner_manager, is_staff_plus), trigger functions not yet traced
-- (audit_row_change, notify_*, fill_agent_name, ...), and report/RPC
-- functions already revoked in 0014/0020-0025 — need one dedicated
-- sweep: dump information_schema.routine_privileges live, classify each
-- of the 31, revoke in a single follow-up migration. Blanket-revoking
-- unclassified functions from this file risks breaking policy helpers.
--
-- NOT SQL — DASHBOARD/API CONFIG THIS ITEM STILL NEEDS (follow-up step):
--   * Supabase Auth: disable_signup = true. Accounts are created only by
--     the owner via admin_create_user (0014), which inserts into
--     auth.users directly in SQL and is NOT affected by the public
--     sign-up switch; the synthetic <username>@waterfactory.local
--     addresses must never be self-registrable through the Auth API.
--   * Supabase Auth sessions (Step-0 found timebox = 0, inactivity = 0,
--     single-session = false, i.e. sessions effectively never expire):
--     proposed values for owner confirmation — inactivity timeout 7 days
--     (604800 s), session time-box 30 days (2592000 s). JWT expiry (1 h)
--     and refresh-token rotation are already on (Step-0) — leave them.
--     NOTE: whether these session controls are available on the Free
--     plan was not verifiable from the docs; check the dashboard when
--     applying, and if they are plan-gated, record that and rely on the
--     app-level re-login instead of pretending the setting exists.
--
-- ROLLBACK (comment only — do not run as part of this migration):
--   drop trigger profiles_last_owner on profiles;
--   drop function public.guard_last_owner();
--   drop function public.log_failed_login(text, text);
--   drop function public.log_login_attempt(text, boolean, text);
--   create policy login_logs_insert on login_logs for insert
--     to anon, authenticated with check (true);            -- restores hole (a)
--   grant execute on function public.record_login_failure(text)
--     to anon, authenticated;
--   grant execute on function public.clear_login_failures() to public;
--   grant execute on function public.insert_notification(uuid, text,
--     text, text, text, text, text) to public;
--   grant execute on function public.om_recipients(uuid) to public;
--   grant execute on function public.send_daily_digest() to public;
--   grant execute on function public.run_data_quality_alerts() to public;
--   grant execute on function public.agent_outstanding(uuid) to public;

-- ---------------------------------------------------------------------------
-- 1) login_logs gateway: validated, single-row, rate-shaped inserts
-- ---------------------------------------------------------------------------
create or replace function public.log_login_attempt(
  p_username text, p_success boolean, p_user_agent text default null
) returns void
language plpgsql security definer set search_path = public as $$
declare
  v_username text := lower(trim(coalesce(p_username, '')));
  v_recent   integer;
begin
  -- Shape: same alphabet as admin_create_user (0014) but length 1-64, so
  -- failed attempts against mistyped or legacy names still log, while
  -- junk (spaces, quotes, overlong strings) is dropped silently —
  -- logging must never break the login screen.
  if length(v_username) not between 1 and 64
     or v_username !~ '^[a-z0-9_.-]+$'
     or p_success is null then
    return;
  end if;
  -- Rate shaping (this function is the only insert path, and it inserts
  -- exactly one row per call, so these caps bound total volume).
  select count(*) into v_recent from login_logs
   where username = v_username and created_at > now() - interval '1 minute';
  if v_recent >= 20 then return; end if;
  select count(*) into v_recent from login_logs
   where created_at > now() - interval '1 minute';
  if v_recent >= 300 then return; end if;

  insert into login_logs (username, success, user_agent)
  values (v_username, p_success, left(p_user_agent, 512));
end $$;

-- The rate-shape counts scan login_logs by time; keep them cheap.
create index login_logs_created_idx on login_logs (created_at desc);
create index login_logs_username_created_idx
  on login_logs (username, created_at desc);

revoke all on function public.log_login_attempt(text, boolean, text) from public;
grant execute on function public.log_login_attempt(text, boolean, text)
  to anon, authenticated;

-- Direct inserts end here. RLS stays enabled; with no INSERT policy left,
-- anon and authenticated are both denied, and the definer gateway above
-- (running as owner) is the only writer. SELECT stays owner-only (0002).
drop policy login_logs_insert on login_logs;

-- ---------------------------------------------------------------------------
-- 2) Lockout gateway + grant lockdown
-- ---------------------------------------------------------------------------
create or replace function public.log_failed_login(
  p_username text, p_user_agent text default null
) returns timestamptz
language plpgsql security definer set search_path = public as $$
declare
  v_username text := lower(trim(coalesce(p_username, '')));
  v_lock     timestamptz;
begin
  if length(v_username) not between 1 and 64
     or v_username !~ '^[a-z0-9_.-]+$' then
    return null;
  end if;
  -- Already locked: report the lock without feeding the counter again
  -- (the raw 0006 path let repeat attempts keep re-arming the lock).
  select locked_until into v_lock from pin_attempts
   where username = v_username and locked_until > now();
  if v_lock is not null then
    return v_lock;
  end if;
  -- Unchanged 0006 counting (5 fails -> 15-minute lock), invoked
  -- internally — clients can no longer call it directly (below).
  v_lock := public.record_login_failure(v_username);
  -- The failure's login_logs row is written here, once (the app's
  -- failure branch must not log it a second time — see header).
  perform public.log_login_attempt(v_username, false, p_user_agent);
  return v_lock;
end $$;

revoke all on function public.log_failed_login(text, text) from public;
grant execute on function public.log_failed_login(text, text)
  to anon, authenticated;

-- The raw lockout RPCs leave the client surface. record_login_failure
-- keeps working for its one remaining caller (the gateway above, in
-- definer context); clear_login_failures stays available to signed-in
-- users because it only ever clears the caller's own username.
revoke all on function public.record_login_failure(text)
  from public, anon, authenticated;
revoke all on function public.clear_login_failures() from public, anon;
grant execute on function public.clear_login_failures() to authenticated;
-- login_lock_status(text) grants are intentionally UNCHANGED
-- (anon + authenticated, 0006): the pre-login lock check requires it,
-- and it discloses nothing but a lock expiry timestamp.

-- ---------------------------------------------------------------------------
-- 3) Dangerous PUBLIC functions (see the header table for evidence)
-- ---------------------------------------------------------------------------
revoke all on function public.insert_notification(
  uuid, text, text, text, text, text, text) from public, anon, authenticated;
revoke all on function public.om_recipients(uuid)
  from public, anon, authenticated;
revoke all on function public.send_daily_digest()
  from public, anon, authenticated;
revoke all on function public.run_data_quality_alerts()
  from public, anon, authenticated;
revoke all on function public.agent_outstanding(uuid) from public, anon;
grant execute on function public.agent_outstanding(uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- 4) Last-owner guard: the final ACTIVE owner cannot be deactivated,
--    re-roled, or deleted — at the database level, for every caller
--    including the owner themself (closes the API bypass of the
--    UsersPage UI check). Insert paths (admin_create_user) are not
--    affected; deactivating one of two owners stays allowed.
-- ---------------------------------------------------------------------------
create or replace function public.guard_last_owner() returns trigger
language plpgsql as $$
begin
  if old.role = 'owner' and old.active then
    if tg_op = 'DELETE'
       or new.active is distinct from true
       or new.role is distinct from 'owner' then
      if not exists (
        select 1 from profiles
        where role = 'owner' and active and id <> old.id
      ) then
        raise exception
          'last_owner: the final active owner account cannot be deactivated, re-roled, or deleted'
          using errcode = 'P0001';
      end if;
    end if;
  end if;
  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end $$;

create trigger profiles_last_owner before update or delete on profiles
  for each row execute function guard_last_owner();

revoke all on function public.guard_last_owner() from public, anon, authenticated;

-- END MIGRATION: 0026_login_security.sql


-- ============================================================
-- BEGIN MIGRATION: 0027_guard_symmetry.sql
-- ============================================================
-- 0027_guard_symmetry.sql — Same-day / insert-date guards reach the
-- Phase A/B money tables (P0 audit Item 3, 2026-11-06; owner decision:
-- EXTEND the guards, do not document an exception).
--
-- BASIS — SPEC rule 4: a record may be edited or deleted ONLY on the
-- same Asia/Yangon calendar day it was created, for EVERY role, Owner
-- included, enforced by trigger. 0003 enforced that on daily_entries,
-- agent_payments, expenses and inventory_movements only. The tables
-- added later — agent_deposits + write_offs (0006), advances + bonuses +
-- cash_handovers (0009) — received month-lock triggers but NO same-day
-- guard, and (except deposits, fixed in 0019) no insert-date guard. So
-- until now a write-off (which directly reduces an agent's debt), a
-- deposit, an advance, a bonus or a handover could be edited or deleted
-- on any later day in an unlocked month, and write-offs / advances /
-- handovers could be INSERTED backdated by any owner/manager — silently
-- rewriting balances that reports had already shown. This migration
-- reuses the EXISTING guard functions unchanged:
--   guard_same_day_edit()  — current definition is 0008 (created_at based;
--                            includes the agent hard-delete cascade pass)
--   guard_insert_today()   — current definition is 0018 (business-date
--                            based; primary-Owner backdate exception built
--                            in; month lock still binds the Owner)
--
-- INCLUSION MATRIX (columns checked against 0006 / 0009)
--   table           same-day  insert-today          why
--   --------------  --------  --------------------  ------------------------------
--   agent_deposits  ADD       already in 0019       deposit_date is a real
--                                                   transaction date
--   write_offs      ADD       ADD 'writeoff_date'   same; every app insert
--                                                   (Closeout/AgentDetail/
--                                                   Reports) omits the date,
--                                                   so the today default applies
--   advances        ADD       ADD 'advance_date'    real date, defaults to
--                                                   today in the UI picker
--                                                   (PayrollPage advDate)
--   bonuses         ADD       EXCLUDED              no date column at all: the
--                                                   `month` text ('YYYY-MM') is
--                                                   a TARGET payroll month the
--                                                   UI freely selects (past
--                                                   months included — paying
--                                                   last month's salary early
--                                                   this month is the normal
--                                                   flow), so a date guard is
--                                                   incoherent here; controls
--                                                   stay guard_month_lock_text
--                                                   (0009) + pay_month's
--                                                   already-paid check
--   cash_handovers  ADD       ADD 'handover_date'   real date, defaults today
--   (not in scope)  —         —                     salary_settings is in-place
--                                                   configuration (editable-
--                                                   until-paid by design), and
--                                                   payroll_runs / advance_
--                                                   repayments / agent_
--                                                   settlements are already
--                                                   immutable RPC-only /
--                                                   no-update-policy tables
--
-- CLOSE-OUT / PAYROLL INTERACTION ANALYSIS (checked line by line)
--   (a) finalize_closeout (0006 — its only definition) writes exactly
--       three things: INSERT agent_settlements (NOT guarded here;
--       settle_date is set to today anyway), a conditional INSERT into
--       expenses (already insert-guarded since 0004, dated today, so it
--       passes), and UPDATE agents.closed_at (agents has no same-day
--       guard). It performs NO insert/update/delete on ANY table this
--       migration touches — in particular it never writes write_offs;
--       it only requires agent_outstanding() <= 0 first. UNAFFECTED.
--   (b) The write-off that clears a receivable before finalize is a
--       SEPARATE client insert (CloseoutPage.onAddWriteOff; also
--       AgentDetailPage and ReportsPage) whose payload carries no
--       writeoff_date, so the column default (today, Yangon) applies
--       and the new insert guard passes for every role. The same-day
--       guard never fires on INSERT at all. UNAFFECTED.
--   (c) hard_delete_agent (0008 version) deletes the agents row; the
--       ON DELETE SET NULL foreign keys then fire BEFORE UPDATE
--       triggers on agent_deposits / write_offs rows — including the
--       two same-day triggers added here. That is safe BY DESIGN:
--       guard_same_day_edit's current (0008) definition passes an
--       UPDATE whose only change is agent_id -> null before it ever
--       looks at created_at — the exact cascade shape. This is the
--       same mechanism that already lets hard-delete detach old
--       daily_entries / agent_payments rows today. advances, bonuses
--       and cash_handovers reference profiles, not agents, so agent
--       deletion never touches them. UNAFFECTED.
--   (d) pay_month (0009) INSERTs payroll_runs + advance_repayments and
--       only SELECTs advances / bonuses — no trigger added here fires.
--       UNAFFECTED. (Its deduction reads span past months by design;
--       nothing in this migration restricts reads.)
--   (e) Cash-handover save is an UPSERT on (handover_date, employee_id)
--       (HandoverPage.onSave) for the viewed date, which defaults to
--       today. New-row path = INSERT: the insert guard requires the
--       viewed date to be today for staff/manager; the Owner keeps the
--       0018 backfill exception for a missed day. Existing-row path =
--       UPDATE: insert guards do not fire on UPDATE; the new same-day
--       guard keys on created_at, so a row created today can be
--       re-saved all day, and no row can be rewritten on a later day —
--       identical to entries/payments behaviour since 0003.
--
-- KNOWN BEHAVIOUR CHANGES (intended — SPEC rule 4 applied uniformly;
-- the edit/delete guard has NO owner exception, by 0003 design):
--   * PayrollPage's delete buttons for advances / bonuses created
--     before today will now raise 'same_day_only' (already surfaced via
--     the page's onError) instead of succeeding in an unlocked month.
--   * The advances date picker becomes effectively today-only for
--     staff/manager; past dates are owner-only (mirrors deposits, 0019).
--   * A handover for a past date can only be newly created by the Owner.
--   * Correction path after the creation day is the same as it has
--     always been for entries: no edit/delete — use a compensating
--     record where the domain has one, or an owner backdated INSERT of
--     a new record (insert path keeps the 0018 exception).
--
-- ROLLBACK (comment only): dropping these eight triggers fully undoes
-- this migration; the guard functions are shared with 0003/0004/0018/
-- 0019 and must NOT be dropped.
--   drop trigger deposits_same_day   on agent_deposits;
--   drop trigger writeoffs_same_day  on write_offs;
--   drop trigger advances_same_day   on advances;
--   drop trigger bonuses_same_day    on bonuses;
--   drop trigger handovers_same_day  on cash_handovers;
--   drop trigger writeoffs_insert_today on write_offs;
--   drop trigger advances_insert_today  on advances;
--   drop trigger handovers_insert_today on cash_handovers;

-- ---------------------------------------------------------------------------
-- Same-day edit/delete (SPEC rule 4) — UPDATE and DELETE, all roles.
-- guard_same_day_edit() is created_at-based and needs no argument.
-- ---------------------------------------------------------------------------
create trigger deposits_same_day before update or delete on agent_deposits
  for each row execute function guard_same_day_edit();
create trigger writeoffs_same_day before update or delete on write_offs
  for each row execute function guard_same_day_edit();
create trigger advances_same_day before update or delete on advances
  for each row execute function guard_same_day_edit();
create trigger bonuses_same_day before update or delete on bonuses
  for each row execute function guard_same_day_edit();
create trigger handovers_same_day before update or delete on cash_handovers
  for each row execute function guard_same_day_edit();

-- ---------------------------------------------------------------------------
-- Insert-date guard — business date must be today (Asia/Yangon) for
-- everyone except the primary Owner (0018 exception, built into the
-- function). agent_deposits was already covered in 0019; bonuses are
-- deliberately excluded (see the header matrix).
-- ---------------------------------------------------------------------------
create trigger writeoffs_insert_today before insert on write_offs
  for each row execute function guard_insert_today('writeoff_date');
create trigger advances_insert_today before insert on advances
  for each row execute function guard_insert_today('advance_date');
create trigger handovers_insert_today before insert on cash_handovers
  for each row execute function guard_insert_today('handover_date');

-- END MIGRATION: 0027_guard_symmetry.sql


-- ============================================================
-- BEGIN MIGRATION: 0028_function_grant_sweep.sql
-- ============================================================
-- 0028_function_grant_sweep.sql — PUBLIC/anon EXECUTE sweep for every
-- public-schema function NOT already handled by 0026 (P0 audit follow-up
-- to 0026_login_security.sql, 2026-11-06).
--
-- SOURCE OF THE LIST (authoritative, read-only, taken 2026-11-06 via the
-- Supabase Management API against the live project): every function in
-- schema `public` whose effective ACL — aclexplode(coalesce(proacl,
-- acldefault('f', proowner))) — grants EXECUTE to PUBLIC (grantee 0) or
-- to `anon`. That union returns 32 functions live. Step-0 counted 31;
-- the difference is a counting-method artefact (Step-0 counted PUBLIC
-- executability; this sweep counts PUBLIC *or* anon — e.g.
-- public_factory_name has no PUBLIC grant but an explicit anon grant).
-- 0026 already handled or decided 8 of the 32, leaving the 24 below:
--   handled in 0026 (revoked there — DO NOT duplicate here):
--     record_login_failure(text), clear_login_failures(),
--     insert_notification(uuid,text,text,text,text,text,text),
--     om_recipients(uuid), send_daily_digest(),
--     run_data_quality_alerts(), agent_outstanding(uuid)
--   decided UNCHANGED in 0026 (pre-login lock check must stay anon):
--     login_lock_status(text)
--   (0026's new functions — log_login_attempt, log_failed_login,
--   guard_last_owner — are not live yet and set their own grants.)
--
-- BEFORE state for 23 of the 24: EXECUTE granted to PUBLIC, postgres
-- (owner), anon, authenticated, service_role (verified per function).
-- public_factory_name is the exception: anon, authenticated,
-- service_role, owner — no PUBLIC (0015 revoked it). Explicit
-- service_role grants are left untouched throughout: service_role
-- bypasses RLS by design, is server-side only, and never ships in the
-- client (repo AGENTS.md). The owner keeps its inherent rights.
--
-- CLASSIFICATION (evidence = grep of src/ for .rpc() callers + grep of
-- supabase/migrations/ for policies / triggers / internal calls,
-- 2026-11-06)
--   A = RLS helper evaluated inside policies as the querying user:
--       keep `authenticated`, revoke PUBLIC + anon.
--   B = trigger function: revoke PUBLIC + anon + authenticated
--       (analysis below).
--   C = app-called RPC with a verified in-body caller gate:
--       keep `authenticated`, revoke PUBLIC + anon.
--   D = leave unchanged (deliberate — see the D section).
--
--   function (identity signature)          bucket  after                     evidence
--   -------------------------------------  ------  ------------------------  --------------------------------
--   app_role()                             A       authenticated only        policies throughout 0002/0005/
--                                                                           0006 use it `to authenticated`;
--                                                                           also called inside definer
--                                                                           bodies (hard_delete_agent 0008,
--                                                                           entries_before_write, 0018)
--   app_agent_id()                         A       authenticated only        policies 0002/0006 (`to
--                                                                           authenticated`); no src/ caller
--   has_role(user_role)                    A       authenticated only        0006: backs is_owner_manager /
--                                                                           is_staff_plus (both definer);
--                                                                           no policy uses it directly and
--                                                                           no src/ caller, but it is the
--                                                                           effective-role primitive every
--                                                                           policy chain resolves through —
--                                                                           treated as A per the sweep
--                                                                           brief, conservatively
--   is_owner_manager()                     A       authenticated only        policies 0002/0006 `to
--                                                                           authenticated`; in-body gate in
--                                                                           0009/0020/0021/0022/0025 RPCs
--   is_staff_plus()                        A       authenticated only        policies 0002/0006 `to
--                                                                           authenticated`; in-body gate in
--                                                                           0021/0023 RPCs
--   audit_row_change()                     B       nobody (client roles)     trigger only: 0003/0005/0006/
--                                                                           0009 `execute function` lines
--   entries_before_write()                 B       nobody                    trigger only: 0006 (+0007 note)
--   fill_agent_name()                      B       nobody                    trigger only: 0006 (5 triggers)
--   force_insert_attribution()             B       nobody                    trigger only: 0005/0006/0009
--   guard_insert_today()                   B       nobody                    trigger only: 0004/0018/0019/
--                                                                           0027 (function args are () —
--                                                                           the date column name is a
--                                                                           TRIGGER argument, not a
--                                                                           function argument)
--   guard_month_lock()                     B       nobody                    trigger only: 0003/0006/0009
--   guard_month_lock_text()                B       nobody                    trigger only: 0009
--   guard_same_day_edit()                  B       nobody                    trigger only: 0003/0027
--   notify_on_dispute()                    B       nobody                    trigger only: 0011
--   notify_on_dispute_reply()              B       nobody                    trigger only: 0011
--   notify_on_entry()                      B       nobody                    trigger only: 0011/0015
--   notify_on_payment()                    B       nobody                    trigger only: 0011
--   set_updated_at()                       B       nobody                    trigger only: 0003/0006/0009/
--                                                                           0011
--   agent_held_totals()                    C       authenticated only        src/: AgentsPage.tsx rpc();
--                                                                           body gate: is_staff_plus()
--                                                                           else 'forbidden' (0021)
--   collections_summary(date, date)        C       authenticated only        src/: AgentsPage + Collections-
--                                                                           Page rpc(); body gate:
--                                                                           is_owner_manager() (0021)
--   finalize_closeout(uuid, integer,      C       authenticated only        src/: CloseoutPage rpc(); body
--     integer, text)                                                          gate: is_owner_manager() (0006)
--   hard_delete_agent(uuid)                C       authenticated only        src/: AgentDetailPage rpc();
--                                                                           body gate: app_role()='owner'
--                                                                           (0008, current definition)
--   pay_month(uuid, text)                  C       authenticated only        src/: PayrollPage rpc(); body
--                                                                           gate: is_owner_manager() (0009)
--   public_factory_name()                  D       UNCHANGED                 see D section below
--
-- BUCKET C BODY-FIX FLAGS: NONE. Every bucket-C body's caller gate was
-- read in full for this sweep (0021, 0006, 0008, 0009 — table above);
-- each one rejects callers below its intended role before touching any
-- data, so no C function exposes another user's data to a signed-in
-- caller who passes the new grant but not the gate. (The known
-- agent_outstanding residual from 0026 — definer with NO caller gate,
-- authenticated tightening still owed — is a 0026 function and stays
-- tracked there, not duplicated here.)
--
-- BUCKET B — WHY REVOKING EXECUTE DOES NOT BREAK TRIGGERS (checked,
-- not assumed):
--   * A direct call (SELECT f(...), PostgREST /rpc/f) checks EXECUTE
--     against the CALLING role. That is the path this migration closes.
--   * Trigger firing is not a user call: the executor invokes the
--     function through the trigger manager. PostgreSQL does not check
--     the invoking (DML-writing) user's EXECUTE privilege at fire
--     time — repeatedly confirmed on pgsql-hackers (e.g. "Permissions
--     on a trigger function seem to not be checked", 2006; "Trigger
--     function permissions", 2014: inserts still work after revoking
--     PUBLIC, even for the table owner; a later thread notes the
--     EXECUTE check at CREATE TRIGGER time is done for the trigger
--     OWNER — here the migration role, which as function owner always
--     holds its own rights). What CREATE TRIGGER required was the
--     creator's EXECUTE, and all these triggers already exist.
--   * SECURITY DEFINER trigger functions (audit_row_change,
--     entries_before_write, notify_*) run as their owner regardless.
--     SECURITY INVOKER ones (the guard_* family, fill_agent_name,
--     force_insert_attribution, set_updated_at) run with the invoking
--     user's rights *for the objects their bodies touch* — revoking
--     EXECUTE on the function itself changes none of those object
--     privileges; their bodies only read trigger data (NEW/OLD,
--     month_locks, profiles via helpers) exactly as they do today.
--   * In-repo precedent: 0026 already revokes guard_last_owner() from
--     public/anon/authenticated on exactly this reasoning, and revokes
--     insert_notification from all client roles while definer trigger
--     bodies keep calling it internally.
--   CONSERVATIVE POST-APPLY VERIFICATION (required, because the claim
--   above is behaviour, not a doc guarantee): as staff, agent, and
--   owner on scratch data, exercise one INSERT + UPDATE + same-day
--   DELETE on daily_entries and agent_payments, one expense insert,
--   and confirm: audit_log rows appear, created_by is stamped,
--   month-lock and same-day violations still raise, and a dispute +
--   payment still create notifications. If ANY trigger silently stops
--   firing, roll back section 2 only (rollback comment below) and
--   reclassify that one function to D pending investigation.
--
-- BUCKET D — public_factory_name(): LEAVE UNCHANGED, DELIBERATELY.
--   0015 created it precisely so the LOGIN PAGE can show the factory
--   name BEFORE sign-in: LoginPage.tsx calls supabase.rpc(
--   'public_factory_name') with no session, i.e. as `anon`, and
--   app_settings itself is authenticated-only. It fits no other
--   bucket: A (not a policy helper), B (not a trigger), C (revoking
--   anon would break the pre-login login card — the one designed
--   behaviour). It returns exactly one string — the factory display
--   name, a value printed on the business's own signage/invoices,
--   falling back to the generic factory name — and reads no
--   per-user or money data. No evidence is missing; the anon grant is
--   the product behaviour. If the owner ever decides the factory name
--   must not be visible pre-login, that is a product change (drop the
--   login-card name), not a grant change — do not "fix" it here.
--
-- NOT DONE HERE: no function bodies change; no table/RLS changes; the
-- service_role and owner grants are untouched; 0026/0027 are not
-- modified. This file is drafted locally and must be applied in order
-- (after 0026 and 0027) through the normal migration path.
--
-- ROLLBACK (comment only — restores the exact BEFORE state):
--   -- bucket A + C (grant back to public + anon; authenticated kept):
--   grant execute on function public.app_role() to public, anon;
--   grant execute on function public.app_agent_id() to public, anon;
--   grant execute on function public.has_role(user_role) to public, anon;
--   grant execute on function public.is_owner_manager() to public, anon;
--   grant execute on function public.is_staff_plus() to public, anon;
--   grant execute on function public.agent_held_totals() to public, anon;
--   grant execute on function public.collections_summary(date, date)
--     to public, anon;
--   grant execute on function public.finalize_closeout(uuid, integer,
--     integer, text) to public, anon;
--   grant execute on function public.hard_delete_agent(uuid)
--     to public, anon;
--   grant execute on function public.pay_month(uuid, text)
--     to public, anon;
--   -- bucket B (grant back to public + anon + authenticated):
--   grant execute on function public.audit_row_change()
--     to public, anon, authenticated;
--   grant execute on function public.entries_before_write()
--     to public, anon, authenticated;
--   grant execute on function public.fill_agent_name()
--     to public, anon, authenticated;
--   grant execute on function public.force_insert_attribution()
--     to public, anon, authenticated;
--   grant execute on function public.guard_insert_today()
--     to public, anon, authenticated;
--   grant execute on function public.guard_month_lock()
--     to public, anon, authenticated;
--   grant execute on function public.guard_month_lock_text()
--     to public, anon, authenticated;
--   grant execute on function public.guard_same_day_edit()
--     to public, anon, authenticated;
--   grant execute on function public.notify_on_dispute()
--     to public, anon, authenticated;
--   grant execute on function public.notify_on_dispute_reply()
--     to public, anon, authenticated;
--   grant execute on function public.notify_on_entry()
--     to public, anon, authenticated;
--   grant execute on function public.notify_on_payment()
--     to public, anon, authenticated;
--   grant execute on function public.set_updated_at()
--     to public, anon, authenticated;
--   -- bucket D: nothing to roll back (unchanged).

-- ---------------------------------------------------------------------------
-- 1) Bucket A — RLS policy helpers: authenticated keeps EXECUTE because
--    policies evaluate as the querying (signed-in) user; anon is never a
--    policy subject in this schema (every policy is `to authenticated`)
--    and no pre-login code path calls any of these, so PUBLIC + the
--    explicit anon grant both go.
-- ---------------------------------------------------------------------------
revoke all on function public.app_role() from public, anon;
grant execute on function public.app_role() to authenticated;

revoke all on function public.app_agent_id() from public, anon;
grant execute on function public.app_agent_id() to authenticated;

revoke all on function public.has_role(user_role) from public, anon;
grant execute on function public.has_role(user_role) to authenticated;

revoke all on function public.is_owner_manager() from public, anon;
grant execute on function public.is_owner_manager() to authenticated;

revoke all on function public.is_staff_plus() from public, anon;
grant execute on function public.is_staff_plus() to authenticated;

-- ---------------------------------------------------------------------------
-- 2) Bucket B — trigger functions: no client role needs EXECUTE; direct
--    /rpc access is closed for all of them. Trigger firing does not use
--    the invoking user's EXECUTE grant (see header analysis + the
--    required post-apply trigger smoke tests there).
-- ---------------------------------------------------------------------------
revoke all on function public.audit_row_change()
  from public, anon, authenticated;
revoke all on function public.entries_before_write()
  from public, anon, authenticated;
revoke all on function public.fill_agent_name()
  from public, anon, authenticated;
revoke all on function public.force_insert_attribution()
  from public, anon, authenticated;
revoke all on function public.guard_insert_today()
  from public, anon, authenticated;
revoke all on function public.guard_month_lock()
  from public, anon, authenticated;
revoke all on function public.guard_month_lock_text()
  from public, anon, authenticated;
revoke all on function public.guard_same_day_edit()
  from public, anon, authenticated;
revoke all on function public.notify_on_dispute()
  from public, anon, authenticated;
revoke all on function public.notify_on_dispute_reply()
  from public, anon, authenticated;
revoke all on function public.notify_on_entry()
  from public, anon, authenticated;
revoke all on function public.notify_on_payment()
  from public, anon, authenticated;
revoke all on function public.set_updated_at()
  from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 3) Bucket C — app-called RPCs, each with a verified in-body caller
--    gate (header table): signed-in app pages keep working via
--    `authenticated`; the unauthenticated /rpc surface closes.
-- ---------------------------------------------------------------------------
revoke all on function public.agent_held_totals() from public, anon;
grant execute on function public.agent_held_totals() to authenticated;

revoke all on function public.collections_summary(date, date)
  from public, anon;
grant execute on function public.collections_summary(date, date)
  to authenticated;

revoke all on function public.finalize_closeout(
  uuid, integer, integer, text) from public, anon;
grant execute on function public.finalize_closeout(
  uuid, integer, integer, text) to authenticated;

revoke all on function public.hard_delete_agent(uuid) from public, anon;
grant execute on function public.hard_delete_agent(uuid)
  to authenticated;

revoke all on function public.pay_month(uuid, text) from public, anon;
grant execute on function public.pay_month(uuid, text) to authenticated;

-- ---------------------------------------------------------------------------
-- 4) Bucket D — public_factory_name(): intentionally NO statement.
--    Its anon + authenticated grants are the designed pre-login
--    behaviour (0015; LoginPage). See the header D section.
-- ---------------------------------------------------------------------------

-- END MIGRATION: 0028_function_grant_sweep.sql


-- ============================================================
-- BEGIN MIGRATION: 0029_agent_outstanding_caller_check.sql
-- ============================================================
-- 0029_agent_outstanding_caller_check.sql — agent_outstanding(uuid)
-- caller gate (Item 4 leftover from the 2026-11-06 audit; the residual
-- 0026 §C and 0028 both recorded but deliberately did not fix).
--
-- BEFORE: agent_outstanding (0006, its only definition) is SECURITY
-- DEFINER with NO caller check. 0026/0028 removed the anon/PUBLIC
-- execute grants, so the exposure narrowed to signed-in users — but
-- ANY authenticated user, including an agent login, could still call
-- it with any other agent's id and read that agent's exact outstanding
-- balance, bypassing SPEC rule 1 (agent data isolation) through the
-- RPC door while RLS kept the table door shut.
--
-- CALLER INVENTORY (grep of src/ + supabase/migrations/, 2026-11-06)
--   Direct RPC callers in src/ — all behind staff-plus route guards:
--     AgentsPage.tsx, AgentDetailPage.tsx, CloseoutPage.tsx.
--   DB-internal callers (all SECURITY DEFINER; auth.uid() inside them
--   is still the ORIGINAL caller's JWT subject, so the gate below sees
--   the real user, not the function owner):
--     entries_before_write() (0006, replaced 0007) — calls it ONLY in
--       the credit-limit branch, which runs ONLY when
--       app_role() = 'staff'. A primary-staff caller always satisfies
--       is_staff_plus(), so staff entry insertion cannot break. A
--       hypothetical multi-role caller whose PRIMARY role is 'agent'
--       never reaches the call at all (the branch is keyed on the
--       primary role — pre-existing behaviour, unchanged here).
--     finalize_closeout() (0006) — calls it only AFTER its own
--       is_owner_manager() gate; owner/manager ⊂ staff-plus. Safe.
--     collections_summary() (0021) — same: is_owner_manager() gate
--       precedes the internal call. Safe.
--   No agent-context path calls it today (MyPage does not RPC it), but
--   the gate deliberately ALLOWS an agent asking for their OWN id
--   (app_agent_id() = p_agent) so a future agent-facing balance call
--   stays possible without weakening isolation.
--   No pg_cron job, policy, view or other trigger calls it (grep of
--   0001–0028: only the three internal callers above).
--
-- THE GATE
--   if auth.uid() is not null
--      and not is_staff_plus()
--      and app_agent_id() is distinct from p_agent
--   then raise 'forbidden' (the codebase's gate wording: 0021, 0023).
--
--   The auth.uid() IS NOT NULL condition scopes the gate to JWT
--   (REST/API) callers. A direct database session (SQL Editor,
--   service_role maintenance, restore tooling) has no JWT subject;
--   those paths are already fully privileged and are NOT reachable by
--   anon — anon holds no EXECUTE grant on this function since 0026.
--   Without this condition the gate would break legitimate owner SQL
--   maintenance and the drill/test rig, for zero API-side gain.
--
-- Body is otherwise byte-equivalent to 0006: same three sums, same
-- coalesce, same return type. Language changes sql → plpgsql solely
-- to host the gate; the function stays STABLE SECURITY DEFINER with
-- search_path pinned. Grants are re-asserted (idempotent; CREATE OR
-- REPLACE preserves the ACL set by 0026/0028, these lines just make
-- the end state explicit in filename order).

create or replace function agent_outstanding(p_agent uuid) returns bigint
language plpgsql stable security definer set search_path = public as $$
begin
  if auth.uid() is not null
     and not is_staff_plus()
     and app_agent_id() is distinct from p_agent then
    raise exception 'forbidden';
  end if;

  return coalesce((
           select sum(delivered_qty::bigint * unit_price - amount_collected)
           from daily_entries where agent_id = p_agent), 0)
       - coalesce((select sum(amount) from agent_payments where agent_id = p_agent), 0)
       - coalesce((select sum(amount) from write_offs    where agent_id = p_agent), 0);
end $$;

revoke all on function public.agent_outstanding(uuid) from public, anon;
grant execute on function public.agent_outstanding(uuid) to authenticated;

-- END MIGRATION: 0029_agent_outstanding_caller_check.sql


-- ============================================================
-- BEGIN MIGRATION: 0030_co_owner_create_user.sql
-- ============================================================
-- 0030: admin_create_user accepts primary role co_owner.
--
-- Owner decision: co_owner may be the primary role on a new account.
-- Its PIN rule is the manager rule already in 0014 — digits only,
-- minimum 6, maximum 12. Owner, manager, staff, and agent bounds are
-- unchanged (owner/manager stay 6; staff/agent stay 4).
--
-- admin_reset_pin uses that same minimum when the target profile's
-- primary role is co_owner, so a later reset cannot drop the account
-- below the create rule. This is the existing case expression with
-- co_owner added to the 6-digit group. It does not change any other role.
--
-- Not changed: the caller gate (active profiles.role = 'owner' only —
-- co_owner does not gain account creation, and has_role() is not used
-- here), agent_id (still stored only for primary agent), has_role() /
-- is_owner_manager() / is_staff_plus() (co_owner already counts as
-- manager), and the 0014 execute grants (authenticated only).
-- CREATE OR REPLACE keeps those grants.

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
end;
$$;

-- END MIGRATION: 0030_co_owner_create_user.sql


-- ============================================================
-- BEGIN MIGRATION: 0031_agent_close_columns.sql
-- ============================================================
-- 0031: close columns change only inside finalize_closeout.
--
-- 0002 lets owner/manager UPDATE any agents column. That includes
-- closed_at and closed_by, so a direct update could stamp or clear a
-- close-out without finalize_closeout. This migration blocks that.
--
-- The legitimate writer is the single UPDATE inside finalize_closeout
-- (0006, replaced here only to set and clear a transaction-local GUC
-- around that statement). The caller gate, settlement math, and
-- already_closed check are unchanged.
--
-- The BEFORE UPDATE trigger allows a change to closed_at or closed_by
-- only when BOTH are true:
--   1. current_user is the owner of finalize_closeout. Inside that
--      SECURITY DEFINER function, current_user is the owner. A client
--      session's current_user stays authenticated (or whichever role
--      it SET). It cannot SET ROLE to the function owner.
--   2. the transaction-local GUC wf.agent_close_write equals
--      'finalize_closeout', which only this function sets, and which
--      it clears before returning.
-- A client can set the GUC (set_config is not a privileged call) and
-- still fail check 1. The function owner can set the GUC and pass;
-- that is the same privilege as owning the function and disabling
-- the trigger, not a client bypass.
--
-- Comparisons are IS DISTINCT FROM, so null to value, value to null,
-- and value to a different value are all guarded, while writing the
-- current value back is not a change.
--
-- AgentsPage updates that do not touch those columns stay allowed:
-- active, default_unit_price, deposit_per_bottle, credit_limit.
-- Inserts are unchanged. RLS, the
-- finalize_closeout owner/manager gate, audit, month lock, and
-- same-day guards are unchanged. agents still has no same-day guard
-- (0027).
--
-- Numbering: 0030 is not in this branch. It is PR #4. When the owner
-- applies both, apply 0030 first, then 0031. 0031 does not read any
-- object created by 0030.

create or replace function public.guard_agent_close_columns()
returns trigger
language plpgsql
set search_path = public
as $$
declare
  v_owner name;
begin
  if new.closed_at is not distinct from old.closed_at
     and new.closed_by is not distinct from old.closed_by then
    return new;
  end if;

  select pg_get_userbyid(p.proowner) into v_owner
    from pg_proc p
   where p.oid = 'public.finalize_closeout(uuid,integer,integer,text)'::regprocedure;

  if current_user is distinct from v_owner
     or current_setting('wf.agent_close_write', true) is distinct from 'finalize_closeout' then
    raise exception 'close_columns_locked: closed_at and closed_by change only inside finalize_closeout';
  end if;
  return new;
end $$;

revoke all on function public.guard_agent_close_columns() from public, anon;
grant execute on function public.guard_agent_close_columns() to authenticated;

create trigger agents_close_columns
  before update on agents
  for each row execute function public.guard_agent_close_columns();

create or replace function finalize_closeout(
  p_agent uuid, p_returned integer, p_current_price integer, p_note text
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_agent     agents%rowtype;
  v_held      integer;
  v_dep_btls  integer;
  v_dep_amt   bigint;
  v_avg       numeric;
  v_missing   integer;
  v_missing_dep   integer;
  v_returned_dep  integer;
  v_orig_ret  numeric;
  v_curr_ret  numeric;
  v_rose      boolean;
  v_refund    bigint;
  v_diff      bigint;
  v_kind      text;
  v_forfeit   bigint;
  v_net       numeric;
  v_row       agent_settlements%rowtype;
  v_cat_id    uuid;
  v_today     date := (now() at time zone 'Asia/Yangon')::date;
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

  select coalesce(sum(delivered_qty - returned_qty), 0) into v_held
    from daily_entries where agent_id = p_agent;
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

  -- Settlement math — identical to the old app's settlement.ts.
  v_missing      := greatest(v_held - p_returned, 0);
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

  if v_diff > 0 then
    select id into v_cat_id from expense_categories where name = 'ဗူးအပေါင် ဈေးကွာ';
    insert into expenses (expense_date, category_id, title, amount, notes, created_by)
    values (
      v_today, v_cat_id,
      v_agent.name || ' — ' || case when v_kind = 'extra_pay'
                                    then 'ဈေးတက်၍ အပိုပြန်ပေး'
                                    else 'ဈေးကျ၍ မူလအပေါင်အပြည့်ပြန်အမ်း' end,
      v_diff,
      'Agent close-out price difference',
      auth.uid()
    );
  end if;

  -- Local flag only. Cleared before return so the caller's transaction
  -- cannot reuse it. The trigger also requires current_user to be this
  -- function's owner, which a client SET ROLE cannot become.
  perform set_config('wf.agent_close_write', 'finalize_closeout', true);
  update agents
    set closed_at = now(), closed_by = auth.uid(), active = false
    where id = p_agent;
  perform set_config('wf.agent_close_write', '', true);

  return to_jsonb(v_row);
end $$;

-- END MIGRATION: 0031_agent_close_columns.sql


-- ============================================================
-- BEGIN MIGRATION: 0032_archive_agent_instead_of_delete.sql
-- ============================================================
-- 0032: archive a closed agent instead of deleting the row.
--
-- SPEC (Backups and data safety): business data is never deleted.
-- hard_delete_agent (0006, current body 0008) DELETE FROM agents, and
-- agent_contacts is ON DELETE CASCADE, so the phone row disappeared
-- with the agent. Ledger rows survived only because 0006 used
-- ON DELETE SET NULL. This migration keeps the RPC name the Agents
-- detail button already calls, and changes the body to an archive:
-- the agents row, the phone row, and every ledger row stay, with
-- agent_id still set. agents_audit already records the update
-- (old_data / new_data). There is no purge.
--
-- archived_at / archived_by change only inside this function. A client
-- can set the transaction-local GUC and still fail, because the
-- trigger also requires current_user to be the function owner.
-- current_user inside this SECURITY DEFINER function is that owner.
-- A direct DELETE is rejected for every role, including the table
-- owner (session_replication_role = replica still skips triggers;
-- that path is maintenance and restore, not the app).
--
-- Does not read or replace anything from 0030 or 0031. The update
-- below does not touch closed_at or closed_by, so 0031's close-column
-- trigger (if already applied) lets it through. Apply 0030 then 0031
-- first when those PRs are merged; this file does not require them.

alter table public.agents
  add column if not exists archived_at timestamptz,
  add column if not exists archived_by uuid references public.profiles (id) on delete set null;

comment on column public.agents.archived_at is
  'Set by hard_delete_agent. The row stays; the working list hides it.';

create or replace function public.hard_delete_agent(p_agent uuid) returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if app_role() <> 'owner' then
    raise exception 'forbidden: owner only';
  end if;
  if not exists (select 1 from agents where id = p_agent) then
    raise exception 'agent_not_found';
  end if;
  -- Second press of the same button is a no-op. The row is already kept.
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

create or replace function public.guard_agent_archive_columns()
returns trigger
language plpgsql
set search_path = public
as $$
declare
  v_owner name;
begin
  if new.archived_at is not distinct from old.archived_at
     and new.archived_by is not distinct from old.archived_by then
    return new;
  end if;

  select pg_get_userbyid(p.proowner) into v_owner
    from pg_proc p
   where p.oid = 'public.hard_delete_agent(uuid)'::regprocedure;

  if current_user is distinct from v_owner
     or current_setting('wf.agent_archive', true) is distinct from 'hard_delete_agent' then
    raise exception 'archive_columns_locked: archived_at and archived_by change only inside hard_delete_agent';
  end if;
  return new;
end $$;

create trigger agents_archive_columns
  before update on public.agents
  for each row execute function public.guard_agent_archive_columns();

create or replace function public.guard_agent_not_deleted()
returns trigger
language plpgsql
set search_path = public
as $$
begin
  raise exception 'business_data_kept: agents are archived, never deleted'
    using errcode = 'P0001';
end $$;

create trigger agents_never_delete
  before delete on public.agents
  for each row execute function public.guard_agent_not_deleted();

revoke all on function public.guard_agent_archive_columns() from public, anon, authenticated;
revoke all on function public.guard_agent_not_deleted() from public, anon, authenticated;
-- END MIGRATION: 0032_archive_agent_instead_of_delete.sql

-- ============================================================
-- BEGIN MIGRATION: 0033_agent_money_settings_month_lock.sql
-- ============================================================
-- 0033: month-lock the agent columns that feed new money, and keep
-- the audit that already records every change.
--
-- OWNER DECISION (conservative, because SPEC is ambiguous here):
--   SPEC rule 4 is same-day edit/delete of a record. An agent's price,
--   deposit, bottle limit and credit limit are the live settings for
--   the next delivery (SPEC rule 7). Freezing them on the creation day
--   would make a price change impossible after that day, so this
--   migration does NOT put guard_same_day_edit on agents.
--   SPEC rule 6 is a locked month on business tables, with no role
--   exemption. Historical money does not live on the agent row:
--   daily_entries.unit_price is snapshotted at insert (0006) and
--   agent_deposits stores price_per_bottle and amount. Those dated
--   rows already have month-lock triggers. Changing the agent settings
--   later does not rewrite them.
--   What this migration adds: while the CURRENT Asia/Yangon month is
--   locked, default_unit_price, deposit_per_bottle, bottle_limit and
--   credit_limit cannot change (any role, owner included). A lock on
--   a past month does not freeze them — one old lock would otherwise
--   freeze prices forever. active, name, notes, trip_qty and the
--   close/archive columns are not money snapshots and stay editable.
--   agents_audit (0003) already writes old_data and new_data for every
--   update. That trigger is unchanged.
--
-- The check reads month_locks. locks_select is true for every
-- authenticated user (0002), same as guard_month_lock. Invoker, not
-- definer, so current_user stays the caller.
--
-- Does not depend on 0030 or 0031. It does not touch closed_at or
-- closed_by, so 0031's trigger ignores these updates.

create or replace function public.guard_agent_money_settings()
returns trigger
language plpgsql
set search_path = public
as $$
declare
  v_month date;
begin
  if new.default_unit_price is not distinct from old.default_unit_price
     and new.deposit_per_bottle is not distinct from old.deposit_per_bottle
     and new.bottle_limit is not distinct from old.bottle_limit
     and new.credit_limit is not distinct from old.credit_limit then
    return new;
  end if;

  v_month := date_trunc(
    'month', (now() at time zone 'Asia/Yangon')::date
  )::date;
  if exists (select 1 from month_locks where month = v_month) then
    raise exception 'month_locked: % is locked', v_month
      using errcode = 'P0001';
  end if;
  return new;
end $$;

create trigger agents_money_settings
  before update on public.agents
  for each row execute function public.guard_agent_money_settings();

revoke all on function public.guard_agent_money_settings() from public, anon, authenticated;
-- END MIGRATION: 0033_agent_money_settings_month_lock.sql

-- ============================================================
-- BEGIN MIGRATION: 0034_settlement_insert_via_closeout.sql
-- ============================================================
-- 0034: a direct insert into agent_settlements cannot skip
-- finalize_closeout's checks.
--
-- 0006's settlements_insert policy let any owner/manager insert a
-- settlement row. That row did not run the receivable, bottle, or
-- price checks, and it did not set closed_at. finalize_closeout is
-- SECURITY DEFINER, so it bypasses RLS and is the intended writer.
--
-- The trigger allows the insert only when current_user is the owner
-- of finalize_closeout. Inside that function, current_user is the
-- owner, so its INSERT still works. A client session stays
-- `authenticated` and is rejected even if it sets a GUC. This does
-- not replace finalize_closeout, so it stays valid whether or not
-- 0031 has replaced that function (0031's body is still the same
-- owner, and still inserts one settlement row). service_role is not
-- the function owner, so it cannot insert either.
--
-- The client insert policy is dropped as well. Select stays.
-- No update or delete policy is added.
--
-- Does not depend on 0030 or 0031.

create or replace function public.guard_settlement_insert()
returns trigger
language plpgsql
set search_path = public
as $$
declare
  v_owner name;
begin
  select pg_get_userbyid(p.proowner) into v_owner
    from pg_proc p
   where p.oid = 'public.finalize_closeout(uuid,integer,integer,text)'::regprocedure;

  if current_user is distinct from v_owner then
    raise exception 'settlement_via_closeout_only: agent_settlements are inserted only by finalize_closeout'
      using errcode = 'P0001';
  end if;
  return new;
end $$;

create trigger settlements_via_closeout
  before insert on public.agent_settlements
  for each row execute function public.guard_settlement_insert();

revoke all on function public.guard_settlement_insert() from public, anon, authenticated;

drop policy if exists settlements_insert on public.agent_settlements;
-- END MIGRATION: 0034_settlement_insert_via_closeout.sql

-- ============================================================
-- BEGIN MIGRATION: 0035_owner_only_pin_reset.sql
-- ============================================================
-- 0035: only an active primary owner may set a PIN.
--
-- Owner decision 2026-11-16: co_owner, manager, staff, agent, and every
-- other non-owner cannot change a PIN, including their own. There is
-- no self-service PIN change. The Home screen does not offer one.
--
-- The allowed path is the existing admin_reset_pin (0014). This file
-- does not replace that function, so 0030 can still replace it before
-- or after this migration without losing its co_owner PIN floor. The
-- caller gate and the digit rule stay inside admin_reset_pin:
-- active primary profiles.role = 'owner', digits only, 6-12 for
-- owner/manager and 4-12 for every other primary role (0014).
--
-- auth.users.encrypted_password may change only when current_user is
-- the owner of admin_reset_pin. Inside that SECURITY DEFINER function,
-- current_user is the function owner, and the owner check plus the
-- digit rule have already run. A client session (authenticated, anon)
-- is rejected. On hosted Supabase, GoTrue's updateUser and the
-- recovery password write run as supabase_auth_admin, not as the
-- function owner, so those writes are rejected too.
--
-- What this migration cannot close from here (do not treat as done):
--   * If a host runs GoTrue as the same role that owns admin_reset_pin,
--     this trigger cannot tell updateUser apart from the RPC. Hosted
--     Supabase uses supabase_auth_admin for GoTrue and postgres /
--     supabase_admin for SQL functions. Confirm that split on the live
--     project; this repo cannot read the live role.
--   * A session that is the function owner (SQL editor as postgres)
--     can still set encrypted_password directly and skip the digit
--     rule. That is the same privilege as owning the function.
--   * INSERT of a new auth user is not blocked. Dashboard "add user"
--     and admin_create_user stay available. The first owner is created
--     that way (SETUP).
--   * Leaked-password protection and the Auth dashboard's recovery
--     toggle are hosted settings. This file does not change them.
--     Recovery's password write is an UPDATE of encrypted_password, so
--     the trigger rejects it when GoTrue is not the function owner.
--
-- The audit row records that a PIN was reset, for whom, and by whom.
-- It does not store the PIN or the password hash. audit_log stays
-- insert-only (no new update/delete policy).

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
   where p.oid = 'public.admin_reset_pin(uuid,text)'::regprocedure;

  if current_user is distinct from v_owner then
    raise exception 'pin_change_owner_only: only the owner can set a PIN, through admin_reset_pin'
      using errcode = 'P0001';
  end if;
  return new;
end $$;

create trigger auth_password_owner_only
  before update of encrypted_password on auth.users
  for each row execute function public.guard_auth_password_change();

revoke all on function public.guard_auth_password_change() from public, anon, authenticated;

create or replace function public.audit_pin_reset()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_username text;
begin
  if new.encrypted_password is not distinct from old.encrypted_password then
    return new;
  end if;

  select username into v_username
    from public.profiles
   where id = new.id;

  -- Names and the event only. Never the PIN, and never the hash.
  insert into public.audit_log (table_name, row_id, action, old_data, new_data, actor)
  values (
    'auth.users',
    new.id::text,
    'update',
    jsonb_build_object('event', 'pin_reset', 'username', v_username),
    jsonb_build_object('event', 'pin_reset', 'username', v_username),
    auth.uid()
  );
  return new;
end $$;

create trigger auth_password_audit
  after update of encrypted_password on auth.users
  for each row execute function public.audit_pin_reset();

revoke all on function public.audit_pin_reset() from public, anon, authenticated;
-- END MIGRATION: 0035_owner_only_pin_reset.sql

-- ============================================================
-- BEGIN MIGRATION: 0036_login_lockout_abuse.sql
-- ============================================================
-- 0036: anonymous callers cannot lock a username that is not an account.
--
-- log_failed_login (0026) is anon-callable on purpose: the login screen
-- records a failure before a session exists, and 5 failures lock that
-- username for 15 minutes. The same grant let anyone lock ANY string
-- that matched ^[a-z0-9_.-]{1,64}$, including names that are not users,
-- and walk every real username.
--
-- This keeps the 5-failure / 15-minute lock for a username that exists
-- in profiles, including the "sixth call returns the same lock" rule.
-- A well-formed unknown username is logged (the 0026 rate limits still
-- apply) and returns null. It does not insert pin_attempts.
--
-- A second brake: at most 30 counted failures across all real accounts
-- in one minute. The count is login_logs failure rows for a username
-- that exists in profiles, not pin_attempts rows: a lock resets
-- pin_attempts.fails to 0, so a row count cannot see the 5 failures.
-- Already-locked calls return before this count, so one account still
-- locks at 5 and does not keep adding. Past the ceiling, further
-- counts are not started. Owner decision: 30 per minute.
-- tests/sql/10_api_gap_fixes.sql asserts that number.
--
-- log_login_attempt still accepts anon failure rows (the locked-before
-- sign-in path). A success row is written only when the caller is
-- signed in as that active username. The app calls it after sign-in.
--
-- Grants are unchanged: anon + authenticated, not PUBLIC (0026).
-- login_lock_status stays anon-callable so the screen can show a lock.
-- Does not depend on 0030 or 0031.

create or replace function public.log_login_attempt(
  p_username text, p_success boolean, p_user_agent text default null
) returns void
language plpgsql security definer set search_path = public as $$
declare
  v_username text := lower(trim(coalesce(p_username, '')));
  v_recent   integer;
begin
  if length(v_username) not between 1 and 64
     or v_username !~ '^[a-z0-9_.-]+$'
     or p_success is null then
    return;
  end if;

  -- Success is only the signed-in user's own username. Anon cannot
  -- write a fake successful login. Failures stay anon-callable.
  if p_success then
    if auth.uid() is null
       or not exists (
         select 1 from profiles
          where id = auth.uid()
            and lower(username) = v_username
            and active
       ) then
      return;
    end if;
  end if;

  select count(*) into v_recent from login_logs
   where username = v_username and created_at > now() - interval '1 minute';
  if v_recent >= 20 then return; end if;
  select count(*) into v_recent from login_logs
   where created_at > now() - interval '1 minute';
  if v_recent >= 300 then return; end if;

  insert into login_logs (username, success, user_agent)
  values (v_username, p_success, left(p_user_agent, 512));
end $$;

create or replace function public.log_failed_login(
  p_username text, p_user_agent text default null
) returns timestamptz
language plpgsql security definer set search_path = public as $$
declare
  v_username text := lower(trim(coalesce(p_username, '')));
  v_lock     timestamptz;
  v_recent   integer;
begin
  if length(v_username) not between 1 and 64
     or v_username !~ '^[a-z0-9_.-]+$' then
    return null;
  end if;

  select locked_until into v_lock from pin_attempts
   where username = v_username and locked_until > now();
  if v_lock is not null then
    return v_lock;
  end if;

  -- Not an account: do not create a pin_attempts row and do not lock.
  if not exists (
    select 1 from profiles where lower(username) = v_username
  ) then
    perform public.log_login_attempt(v_username, false, p_user_agent);
    return null;
  end if;

  -- 30 counted failures per minute, all real accounts together.
  -- login_logs, not pin_attempts: locking a username sets fails back
  -- to 0, so the attempt row no longer shows how many failures it took.
  select count(*) into v_recent
    from login_logs
   where success = false
     and created_at > now() - interval '1 minute'
     and exists (
       select 1 from profiles
        where lower(username) = login_logs.username
     );
  if v_recent >= 30 then
    perform public.log_login_attempt(v_username, false, p_user_agent);
    return null;
  end if;

  v_lock := public.record_login_failure(v_username);
  perform public.log_login_attempt(v_username, false, p_user_agent);
  return v_lock;
end $$;
-- END MIGRATION: 0036_login_lockout_abuse.sql

-- ============================================================
-- BEGIN MIGRATION: 0037_pin_function_search_path.sql
-- ============================================================
-- 0037: pin search_path on the eight invoker trigger functions the
-- security advisor flagged. Bodies are the latest definitions
-- (0003 set_updated_at, 0005 force_insert_attribution, 0006
-- fill_agent_name, 0008 guard_same_day_edit and guard_month_lock,
-- 0009 guard_month_lock_text, 0018 guard_insert_today, 0026
-- guard_last_owner). CREATE OR REPLACE keeps the triggers and the
-- grants 0026/0028 already set. search_path = public matches every
-- other function in this repo. auth.uid() in force_insert_attribution
-- is schema-qualified, so it does not need auth on the path.
--
-- Does not depend on 0030 or 0031.

create or replace function public.set_updated_at() returns trigger
language plpgsql
set search_path = public
as $$
begin
  new.updated_at = now();
  return new;
end $$;

create or replace function public.force_insert_attribution() returns trigger
language plpgsql
set search_path = public
as $$
begin
  new := jsonb_populate_record(new, jsonb_build_object(
    'created_at', now(),
    'created_by', auth.uid()
  ));
  return new;
end $$;

create or replace function public.fill_agent_name() returns trigger
language plpgsql
set search_path = public
as $$
begin
  if new.agent_id is not null then
    select name into new.agent_name from agents where id = new.agent_id;
  end if;
  return new;
end $$;

create or replace function public.guard_same_day_edit() returns trigger
language plpgsql
set search_path = public
as $$
begin
  -- Agent hard-delete cascade: only agent_id was nulled -> allow.
  -- 0032 no longer deletes agents. The bypass stays so a replica
  -- restore or an old cascade shape is not rejected by this guard.
  if tg_op = 'UPDATE'
     and (to_jsonb(old) ? 'agent_id')
     and (to_jsonb(old) ->> 'agent_id') is not null
     and (to_jsonb(new) ->> 'agent_id') is null
     and (to_jsonb(old) - 'agent_id' - 'updated_at')
         = (to_jsonb(new) - 'agent_id' - 'updated_at') then
    return new;
  end if;
  if (old.created_at at time zone 'Asia/Yangon')::date
     <> (now() at time zone 'Asia/Yangon')::date then
    raise exception 'same_day_only: records can only be edited or deleted on the day they were created';
  end if;
  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end $$;

create or replace function public.guard_month_lock() returns trigger
language plpgsql
set search_path = public
as $$
declare
  v_date_field text := tg_argv[0];
  v_old_month date;
  v_new_month date;
begin
  -- Agent hard-delete cascade: only agent_id was nulled -> allow.
  if tg_op = 'UPDATE'
     and (to_jsonb(old) ? 'agent_id')
     and (to_jsonb(old) ->> 'agent_id') is not null
     and (to_jsonb(new) ->> 'agent_id') is null
     and (to_jsonb(old) - 'agent_id' - 'updated_at')
         = (to_jsonb(new) - 'agent_id' - 'updated_at') then
    return new;
  end if;
  if tg_op in ('UPDATE', 'DELETE') then
    v_old_month := date_trunc('month', (to_jsonb(old) ->> v_date_field)::date)::date;
    if exists (select 1 from month_locks where month = v_old_month) then
      raise exception 'month_locked: % is locked', v_old_month;
    end if;
  end if;
  if tg_op in ('INSERT', 'UPDATE') then
    v_new_month := date_trunc('month', (to_jsonb(new) ->> v_date_field)::date)::date;
    if exists (select 1 from month_locks where month = v_new_month) then
      raise exception 'month_locked: % is locked', v_new_month;
    end if;
    return new;
  end if;
  return old;
end $$;

create or replace function public.guard_month_lock_text() returns trigger
language plpgsql
set search_path = public
as $$
declare
  v_field text := tg_argv[0];
  v_month date;
begin
  if tg_op in ('UPDATE', 'DELETE') then
    v_month := ((to_jsonb(old) ->> v_field) || '-01')::date;
    if exists (select 1 from month_locks where month = v_month) then
      raise exception 'month_locked: % is locked', to_char(v_month, 'YYYY-MM');
    end if;
  end if;
  if tg_op in ('INSERT', 'UPDATE') then
    v_month := ((to_jsonb(new) ->> v_field) || '-01')::date;
    if exists (select 1 from month_locks where month = v_month) then
      raise exception 'month_locked: % is locked', to_char(v_month, 'YYYY-MM');
    end if;
    return new;
  end if;
  return old;
end $$;

create or replace function public.guard_insert_today() returns trigger
language plpgsql
set search_path = public
as $$
declare
  v_date date;
begin
  if app_role() = 'owner' then
    return new;
  end if;
  v_date := (to_jsonb(new) ->> tg_argv[0])::date;
  if v_date is distinct from (now() at time zone 'Asia/Yangon')::date then
    raise exception 'same_day_only: % must be today (Asia/Yangon)', tg_argv[0]
      using errcode = 'P0001';
  end if;
  return new;
end $$;

create or replace function public.guard_last_owner() returns trigger
language plpgsql
set search_path = public
as $$
begin
  if old.role = 'owner' and old.active then
    if tg_op = 'DELETE'
       or new.active is distinct from true
       or new.role is distinct from 'owner' then
      if not exists (
        select 1 from profiles
        where role = 'owner' and active and id <> old.id
      ) then
        raise exception
          'last_owner: the final active owner account cannot be deactivated, re-roled, or deleted'
          using errcode = 'P0001';
      end if;
    end if;
  end if;
  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end $$;
-- END MIGRATION: 0037_pin_function_search_path.sql

-- ============================================================
-- BEGIN MIGRATION: 0038_definer_execute_grants.sql
-- ============================================================
-- 0038: execute grants for the 25 SECURITY DEFINER functions that
-- authenticated can call (the RPC matrix through admin_reset_pin).
--
-- Review result: authenticated must KEEP execute on all 25.
--   * The five helpers (app_role, app_agent_id, has_role,
--     is_owner_manager, is_staff_plus) are evaluated as the signed-in
--     user inside RLS policies. Revoking authenticated would break
--     every policy.
--   * The other twenty are called from the React app. Postgres has one
--     role, `authenticated`, for owner, manager, co-owner, staff and
--     agent. The business-role check stays in the function body
--     (forbidden / owner_only / the 0029 outstanding gate). Revoking
--     authenticated would take the screens down; it would not draw a
--     finer line between those app roles.
--   * anon keeps execute only on the four pre-login functions:
--     public_factory_name, login_lock_status, log_failed_login,
--     log_login_attempt. clear_login_failures stays authenticated-only.
--   * PUBLIC does not need any of them. login_lock_status was the one
--     still executable by PUBLIC, because 0006 granted anon and
--     authenticated and 0026 left that function's grants unchanged, so
--     the default PUBLIC grant survived. This file revokes PUBLIC and
--     re-grants anon and authenticated.
--   * service_role grants are not touched (0028).
--
-- In-function role checks are not removed.
-- Does not depend on 0030 or 0031. 0035 adds no client RPC.

-- Pre-login four: no PUBLIC, anon + authenticated kept.
revoke all on function public.public_factory_name() from public;
grant execute on function public.public_factory_name() to anon, authenticated;

revoke all on function public.login_lock_status(text) from public;
grant execute on function public.login_lock_status(text) to anon, authenticated;

revoke all on function public.log_failed_login(text, text) from public;
grant execute on function public.log_failed_login(text, text) to anon, authenticated;

revoke all on function public.log_login_attempt(text, boolean, text) from public;
grant execute on function public.log_login_attempt(text, boolean, text) to anon, authenticated;

-- Signed-in only. anon and PUBLIC do not need these. Body gates stay.
revoke all on function public.clear_login_failures() from public, anon;
grant execute on function public.clear_login_failures() to authenticated;

revoke all on function public.app_role() from public, anon;
grant execute on function public.app_role() to authenticated;

revoke all on function public.app_agent_id() from public, anon;
grant execute on function public.app_agent_id() to authenticated;

revoke all on function public.has_role(user_role) from public, anon;
grant execute on function public.has_role(user_role) to authenticated;

revoke all on function public.is_owner_manager() from public, anon;
grant execute on function public.is_owner_manager() to authenticated;

revoke all on function public.is_staff_plus() from public, anon;
grant execute on function public.is_staff_plus() to authenticated;

revoke all on function public.agent_outstanding(uuid) from public, anon;
grant execute on function public.agent_outstanding(uuid) to authenticated;

revoke all on function public.agent_held_totals() from public, anon;
grant execute on function public.agent_held_totals() to authenticated;

revoke all on function public.agent_detail_stats(uuid) from public, anon;
grant execute on function public.agent_detail_stats(uuid) to authenticated;

revoke all on function public.collections_summary(date, date) from public, anon;
grant execute on function public.collections_summary(date, date) to authenticated;

revoke all on function public.inventory_totals() from public, anon;
grant execute on function public.inventory_totals() to authenticated;

revoke all on function public.report_range(date, date) from public, anon;
grant execute on function public.report_range(date, date) to authenticated;

revoke all on function public.report_months(text, integer, date, date) from public, anon;
grant execute on function public.report_months(text, integer, date, date) to authenticated;

revoke all on function public.report_aging(date) from public, anon;
grant execute on function public.report_aging(date) to authenticated;

revoke all on function public.data_quality_scan() from public, anon;
grant execute on function public.data_quality_scan() to authenticated;

revoke all on function public.my_card_tier() from public, anon;
grant execute on function public.my_card_tier() to authenticated;

revoke all on function public.finalize_closeout(uuid, integer, integer, text) from public, anon;
grant execute on function public.finalize_closeout(uuid, integer, integer, text) to authenticated;

revoke all on function public.hard_delete_agent(uuid) from public, anon;
grant execute on function public.hard_delete_agent(uuid) to authenticated;

revoke all on function public.pay_month(uuid, text) from public, anon;
grant execute on function public.pay_month(uuid, text) to authenticated;

revoke all on function public.admin_create_user(text, text, text, uuid, text) from public, anon;
grant execute on function public.admin_create_user(text, text, text, uuid, text) to authenticated;

revoke all on function public.admin_reset_pin(uuid, text) from public, anon;
grant execute on function public.admin_reset_pin(uuid, text) to authenticated;
-- END MIGRATION: 0038_definer_execute_grants.sql

-- ============================================================
-- BEGIN MIGRATION: 0039_drop_agent_bottle_limit_trip_qty.sql
-- ============================================================
-- 0039: remove the agent bottle_limit and trip_qty settings entirely.
--
-- Owner decision 2026-11-16: the only cap on how many bottles an
-- agent can hold out is the deposit itself -- the agent states how
-- many bottles he deposits for, the per-bottle deposit rate is set
-- at the current bottle price, and that deposit bottle count caps
-- him. A second, separate bottle limit (and a per-trip quantity)
-- only confused the workflow. PR #14 removed both settings from
-- every screen; this migration removes them from the database too.
--
--   1. entries_before_write() (0006, replaced 0007): the explicit
--      bottle_limit check is removed. The deposit check below it is
--      unchanged and remains the only bottle cap.
--   2. data_quality_scan() (0022, replaced 0025): the "held bottles
--      exceed the bottle limit" issue check is removed.
--   3. guard_agent_money_settings() (0033): bottle_limit is no
--      longer one of the month-lock-frozen money fields.
--   4. agents.bottle_limit and agents.trip_qty are dropped.
--
-- Historical migrations are not edited; this file supersedes their
-- column references in order. Live apply is a separate owner
-- decision, after 0030-0038.

-- 1) entries_before_write: deposit cap only.
create or replace function entries_before_write() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_agent       agents%rowtype;
  v_held        integer;
  v_dep_bottles integer;
  v_due         bigint;
  v_old_due     bigint := 0;
begin
  if new.agent_id is null then
    return new;
  end if;
  select * into v_agent from agents where id = new.agent_id;
  if v_agent.id is null then
    raise exception 'agent_not_found';
  end if;
  if v_agent.closed_at is not null then
    raise exception 'agent_closed: this agent has been closed out';
  end if;

  if tg_op = 'INSERT' then
    new.unit_price := v_agent.default_unit_price;
  end if;
  new.amount := new.delivered_qty::bigint * new.unit_price;

  select coalesce(sum(delivered_qty - returned_qty), 0) into v_held
    from daily_entries
    where agent_id = new.agent_id and (tg_op = 'INSERT' or id <> new.id);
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

  if app_role() = 'staff' and v_agent.credit_limit > 0 then
    v_due := new.delivered_qty::bigint * new.unit_price - new.amount_collected;
    if tg_op = 'UPDATE' then
      v_old_due := old.delivered_qty::bigint * old.unit_price - old.amount_collected;
    end if;
    if agent_outstanding(new.agent_id) - v_old_due + v_due > v_agent.credit_limit then
      raise exception 'credit_limit: agent debt would exceed the credit limit';
    end if;
  end if;

  return new;
end $$;

-- 2) data_quality_scan: no bottle-limit issue check.
create or replace function data_quality_scan() returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_today date := (now() at time zone 'Asia/Yangon')::date;
  v_bk_json jsonb;
  v_bk text;
  v_result jsonb;
begin
  if not is_owner_manager() then
    raise exception 'data_quality_scan: owner/manager only'
      using errcode = '42501';
  end if;

  -- Backup stamp, mirroring getLastBackupAt() (src/lib/backup.ts): the
  -- app_settings value must be a JSON string; tolerate the legacy
  -- double-encoded shape (a string containing a quoted ISO string).
  select value into v_bk_json from app_settings where key = 'last_backup_at';
  if v_bk_json is not null and jsonb_typeof(v_bk_json) = 'string' then
    v_bk := v_bk_json #>> '{}';
    if v_bk is not null and left(v_bk, 1) = '"' then
      v_bk := v_bk::jsonb #>> '{}';
    end if;
  end if;

  with
  prof as (
    select p.id, coalesce(nullif(btrim(p.display_name), ''), p.username) as pname
    from profiles p
  ),
  entries_f as (
    select e.*, row_number() over (order by e.created_at, e.id) as frn
    from daily_entries e
  ),
  payments_f as (
    select p.*, row_number() over (order by p.created_at, p.id) as frn
    from agent_payments p
  ),
  writeoffs_f as (
    select w.*, row_number() over (order by w.created_at, w.id) as frn
    from write_offs w
  ),
  deposits_f as (
    select d.*, row_number() over (order by d.created_at, d.id) as frn
    from agent_deposits d
  ),
  payroll_f as (
    select p.*, row_number() over (order by p.created_at, p.id) as frn
    from payroll_runs p
  ),
  expenses_f as (
    select x.*, row_number() over (order by x.created_at, x.id) as frn
    from expenses x
  ),
  disputes_f as (
    select d.*, row_number() over (order by d.created_at, d.id) as frn
    from disputes d
  ),
  -- Per-entry iteration order: entry_date asc, stable over fetch order.
  ent_sorted as (
    select e.*, row_number() over (order by e.entry_date, e.created_at, e.id) as srn
    from daily_entries e
  ),
  -- Running bottle balance (see header note for the clamp identity).
  held1 as (
    select s.id, s.agent_id, s.agent_name, s.entry_date, s.created_at, s.srn,
           s.delivered_qty, s.returned_qty,
           sum(s.delivered_qty - s.returned_qty) over (
             partition by s.agent_id
             order by s.entry_date, s.created_at, s.id
             rows between unbounded preceding and current row
           ) as ssum
    from ent_sorted s
    where s.agent_id is not null
  ),
  held2 as (
    select h.*,
           h.ssum - least(0::bigint, min(h.ssum) over (
             partition by h.agent_id
             order by h.entry_date, h.created_at, h.id
             rows between unbounded preceding and current row
           )) as cval
    from held1 h
  ),
  held3 as (
    select h.*,
           lag(h.cval, 1, 0) over (
             partition by h.agent_id
             order by h.entry_date, h.created_at, h.id
           ) + h.delivered_qty - h.returned_qty as hval
    from held2 h
  ),
  final_held as (
    select distinct on (h.agent_id) h.agent_id, h.cval
    from held3 h
    order by h.agent_id, h.entry_date desc, h.created_at desc, h.id desc
  ),
  -- First fetch-order appearance per agent (the page's Map order).
  agent_first as (
    select e.agent_id, min(e.frn) as ffrn
    from entries_f e
    where e.agent_id is not null
    group by e.agent_id
  ),
  -- Debt FIFO: d = what a trip still owes before payments/write-offs.
  entd as (
    select e.*,
           e.delivered_qty::bigint * e.unit_price - e.amount_collected as d
    from daily_entries e
    where e.agent_id is not null
  ),
  pool as (
    select u.agent_id, sum(u.amount) as pool0
    from (
      select agent_id, amount from agent_payments where agent_id is not null
      union all
      select agent_id, amount from write_offs where agent_id is not null
    ) u
    group by u.agent_id
  ),
  fifo1 as (
    select t.*,
           coalesce(p.pool0, 0) + sum(case when t.d < 0 then -t.d else 0 end)
             over (partition by t.agent_id) as pool1
    from entd t
    left join pool p on p.agent_id = t.agent_id
  ),
  fifo2 as (
    select f.*,
           sum(case when f.d > 0 then f.d else 0 end) over (
             partition by f.agent_id
             order by f.entry_date, f.created_at, f.id
             rows between unbounded preceding and 1 preceding
           ) as cum_before
    from fifo1 f
  ),
  fifo3 as (
    select f.*,
           case when f.d > 0
                then greatest(0::bigint, f.d - greatest(0::bigint, f.pool1 - coalesce(f.cum_before, 0)))
                else 0::bigint end as left_amt
    from fifo2 f
  ),
  aging as (
    select a.agent_id, sum(a.left_amt) as owed
    from fifo3 a
    where a.left_amt > 0
    group by a.agent_id
  ),
  oldest as (
    select distinct on (o.agent_id) o.agent_id, o.entry_date, o.agent_name
    from fifo3 o
    where o.left_amt > 0
    order by o.agent_id, o.entry_date, o.created_at, o.id
  ),
  -- Negative total balance per agent (over-collected).
  bal as (
    select u.aid, sum(u.delta) as bal
    from (
      select agent_id as aid, (amount - amount_collected) as delta
      from daily_entries where agent_id is not null
      union all
      select agent_id, -amount from agent_payments where agent_id is not null
      union all
      select agent_id, -amount from write_offs where agent_id is not null
    ) u
    group by u.aid
  ),
  bal_ord as (
    select z.aid, min(z.ordv) as o
    from (
      select agent_id as aid, frn as ordv from entries_f where agent_id is not null
      union all
      select agent_id, 1000000 + frn from payments_f where agent_id is not null
      union all
      select agent_id, 2000000 + frn from writeoffs_f where agent_id is not null
    ) z
    group by z.aid
  ),
  dep_bottles as (
    select d.agent_id, sum(d.bottles)::bigint as db
    from agent_deposits d
    group by d.agent_id
  )
  select jsonb_build_object(
    'issues', coalesce((
      select jsonb_agg(s.iss order by s.rk, s.dt desc, s.sec, s.ord)
      from (
        select b.sec, b.ord, b.dt,
               case b.severity when 'high' then 0 when 'medium' then 1 else 2 end as rk,
               jsonb_build_object(
                 'kind', b.kind, 'severity', b.severity, 'table', b.tbl,
                 'recordId', b.rid, 'date', b.dt, 'name', b.nm,
                 'problem', b.problem, 'suggestion', b.suggestion,
                 -- When the flagged record was entered, and by whom
                 -- (owner request: settle questions with staff by day,
                 -- time and responsible person). Looked up by
                 -- (table, recordId) so the per-check branches stay
                 -- untouched; aggregate/system issues and the
                 -- per-collector anomaly rows (recordId = the collector)
                 -- find no row and keep null — date only, as before.
                 'ts', case b.tbl
                   when 'daily_entries' then (select e.created_at from daily_entries e where e.id = b.rid::uuid)
                   when 'agent_payments' then (select p.created_at from agent_payments p where p.id = b.rid::uuid)
                   when 'agent_deposits' then (select d.created_at from agent_deposits d where d.id = b.rid::uuid)
                   when 'expenses' then (select x.created_at from expenses x where x.id = b.rid::uuid)
                   when 'payroll_runs' then (select r.created_at from payroll_runs r where r.id = b.rid::uuid)
                   when 'disputes' then (select q.created_at from disputes q where q.id = b.rid::uuid)
                 end,
                 'by', case b.tbl
                   when 'daily_entries' then (select pr.pname from daily_entries e join prof pr on pr.id = e.created_by where e.id = b.rid::uuid)
                   when 'agent_payments' then (select pr.pname from agent_payments p join prof pr on pr.id = p.created_by where p.id = b.rid::uuid)
                   when 'agent_deposits' then (select pr.pname from agent_deposits d join prof pr on pr.id = d.created_by where d.id = b.rid::uuid)
                   when 'expenses' then (select pr.pname from expenses x join prof pr on pr.id = x.created_by where x.id = b.rid::uuid)
                   when 'payroll_runs' then (select pr.pname from payroll_runs r join prof pr on pr.id = r.created_by where r.id = b.rid::uuid)
                 end
               ) as iss
        from (
          -- sec 0: duplicates — same agent + day, identical numbers;
          -- one issue per row after the first (fetch order).
          select 0 as sec, r.frn as ord, 'duplicate' as kind, 'high' as severity,
                 'daily_entries' as tbl, r.id::text as rid,
                 r.entry_date::text as dt,
                 coalesce(r.agent_name, a.name, '—') as nm,
                 'တစ်ရက်တည်းတွင် မှတ်တမ်း ' || d.cnt || ' ခု (ဂဏန်းတူ)' as problem,
                 'ထပ်နေသော မှတ်တမ်းကို ဖျက်ပါ' as suggestion
          from (
            select e.*,
                   row_number() over (
                     partition by e.agent_id, e.entry_date
                     order by e.created_at, e.id
                   ) as grn
            from entries_f e
            where e.agent_id is not null
          ) r
          join (
            select agent_id, entry_date, count(*) as cnt
            from daily_entries
            where agent_id is not null
            group by agent_id, entry_date
            having count(*) >= 2
               and min(delivered_qty) = max(delivered_qty)
               and min(returned_qty) = max(returned_qty)
               and min(amount_collected) = max(amount_collected)
          ) d on d.agent_id = r.agent_id and d.entry_date = r.entry_date
          left join agents a on a.id = r.agent_id
          where r.grn > 1

          union all
          -- sec 1: per-entry checks (sub-order follows the page's
          -- check order inside its per-entry loop).
          select 1, e.srn * 16 + 1, 'impossible', 'high', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'အနုတ်ဂဏန်း ပါနေသည်',
                 'ဂဏန်းကို 0 သို့မဟုတ် အမှန်ဖြင့် ပြင်ပါ'
          from ent_sorted e
          left join agents a on a.id = e.agent_id
          where e.delivered_qty < 0 or e.returned_qty < 0 or e.amount_collected < 0

          union all
          select 1, e.srn * 16 + 2, 'impossible', 'medium', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'တစ်ရက် ' || to_char(e.delivered_qty::bigint, 'FM999,999,999,999,999') || ' ဘူး ပို့ — အလွန်များသည်',
                 'ဂဏန်း ထပ်ရိုက်မိခြင်း ရှိမရှိ စစ်ပါ'
          from ent_sorted e
          left join agents a on a.id = e.agent_id
          where e.delivered_qty > 2000

          union all
          select 1, e.srn * 16 + 3, 'impossible', 'medium', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'အနာဂတ်ရက်စွဲ',
                 'ရက်စွဲကို မှန်အောင် ပြင်ပါ'
          from ent_sorted e
          left join agents a on a.id = e.agent_id
          where e.entry_date > v_today

          union all
          select 1, e.srn * 16 + 4, 'impossible', 'low', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'ဂဏန်းအားလုံး 0 — အလွတ်မှတ်တမ်း',
                 'မလိုအပ်ပါက ဖျက်ပါ'
          from ent_sorted e
          left join agents a on a.id = e.agent_id
          where e.delivered_qty = 0 and e.returned_qty = 0 and e.amount_collected = 0
            and (e.notes is null or btrim(e.notes) = '')

          union all
          select 1, e.srn * 16 + 5, 'mismatch', 'high', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'ရောင်းငွေ မကိုက် — ' || to_char(e.delivered_qty::bigint, 'FM999,999,999,999,999')
                   || ' × ' || to_char(e.unit_price::bigint, 'FM999,999,999,999,999')
                   || ' = ' || to_char(e.delivered_qty::bigint * e.unit_price, 'FM999,999,999,999,999')
                   || ' ဖြစ်ရမည် (မှတ်ထား ' || to_char(e.amount, 'FM999,999,999,999,999') || ')',
                 'မှတ်တမ်းကို စစ်ပြီး ပြင်ပါ'
          from ent_sorted e
          left join agents a on a.id = e.agent_id
          where e.amount <> e.delivered_qty::bigint * e.unit_price

          union all
          select 1, e.srn * 16 + 6, 'snapshot', 'medium', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'ကိုယ်စားလှယ် အမည် မှတ်တမ်း (snapshot) ပျောက်နေသည်',
                 'မှတ်တမ်းကို တစ်ခါ ပြန်သိမ်းပါ (အမည် အလိုအလျောက် ပြန်ဝင်မည်)'
          from ent_sorted e
          left join agents a on a.id = e.agent_id
          where e.agent_id is not null
            and (e.agent_name is null or btrim(e.agent_name) = '')

          union all
          select 1, h.srn * 16 + 7, 'impossible', 'high', 'daily_entries', h.id::text,
                 h.entry_date::text,
                 coalesce(h.agent_name, a.name, '—'),
                 'ပို့ထားသည်ထက် ဗူးခွံ ပိုပြန်ယူ (လက်ကျန် ' || to_char(h.hval, 'FM999,999,999,999,999') || ')',
                 'ပြန်ယူဗူးခွံ အရေအတွက် သို့မဟုတ် ယခင်ပို့ဘူးကို စစ်ပြီး ပြင်ပါ'
          from held3 h
          left join agents a on a.id = h.agent_id
          where h.hval < 0

          union all
          select 1, e.srn * 16 + 9, 'mismatch', 'medium', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'ယူနစ်ဈေး ' || to_char(e.unit_price::bigint, 'FM999,999,999,999,999')
                   || ' ≠ ကိုယ်စားလှယ်ဈေး ' || to_char(a.default_unit_price::bigint, 'FM999,999,999,999,999'),
                 'မှတ်တမ်းကို တစ်ခါ ပြန်သိမ်းပါ (ဈေး အလိုအလျောက် ညှိမည်)'
          from ent_sorted e
          join agents a on a.id = e.agent_id
          where e.unit_price <> a.default_unit_price

          union all
          -- sec 2: deposit amount mismatch.
          select 2, d.frn, 'mismatch', 'high', 'agent_deposits', d.id::text,
                 d.deposit_date::text,
                 coalesce(d.agent_name, a.name, '—'),
                 'အပေါင် ' || to_char(d.bottles::bigint, 'FM999,999,999,999,999')
                   || ' × ' || to_char(d.price_per_bottle::bigint, 'FM999,999,999,999,999')
                   || ' = ' || to_char(d.bottles::bigint * d.price_per_bottle, 'FM999,999,999,999,999')
                   || ' ဖြစ်ရမည် (မှတ်ထား ' || to_char(d.amount, 'FM999,999,999,999,999') || ')',
                 'ပမာဏကို ' || to_char(d.bottles::bigint * d.price_per_bottle, 'FM999,999,999,999,999') || ' ကျပ် သို့ ပြင်ပါ'
          from deposits_f d
          left join agents a on a.id = d.agent_id
          where d.amount <> d.bottles::bigint * d.price_per_bottle

          union all
          -- sec 3: payroll checks.
          select 3, p.frn * 4 + 1, 'mismatch', 'high', 'payroll_runs', p.id::text,
                 p.month,
                 coalesce(pr.pname, ''),
                 'လစာ ' || to_char(p.base, 'FM999,999,999,999,999')
                   || ' + ' || to_char(p.bonus, 'FM999,999,999,999,999')
                   || ' − ' || to_char(p.deduction, 'FM999,999,999,999,999')
                   || ' = ' || to_char(p.base + p.bonus - p.deduction, 'FM999,999,999,999,999')
                   || ' (မှတ်ထား ' || to_char(p.net, 'FM999,999,999,999,999') || ')',
                 'လစာကို ပြန်တွက်ပါ'
          from payroll_f p
          left join prof pr on pr.id = p.user_id
          where p.base + p.bonus - p.deduction <> p.net

          union all
          select 3, p.frn * 4 + 2, 'impossible', 'medium', 'payroll_runs', p.id::text,
                 p.month,
                 coalesce(pr.pname, ''),
                 'အသားတင်လစာ အနုတ်',
                 'advance အရစ်ကျ ပမာဏကို လျှော့ပါ'
          from payroll_f p
          left join prof pr on pr.id = p.user_id
          where p.net < 0

          union all
          -- sec 4: expense checks.
          select 4, x.frn * 4 + 1, 'impossible', 'medium', 'expenses', x.id::text,
                 x.expense_date::text,
                 x.title,
                 'ကုန်ကျငွေ 0 သို့မဟုတ် အနုတ်',
                 'ပမာဏကို ပြင်ပါ သို့မဟုတ် ဖျက်ပါ'
          from expenses_f x
          where x.amount <= 0

          union all
          select 4, x.frn * 4 + 2, 'impossible', 'medium', 'expenses', x.id::text,
                 x.expense_date::text,
                 x.title,
                 'အနာဂတ်ရက်စွဲ',
                 'ရက်စွဲကို ပြင်ပါ'
          from expenses_f x
          where x.expense_date > v_today

          union all
          -- sec 5: negative total balance per agent.
          select 5, o.o, 'debt', 'high', 'agents', b.aid::text,
                 v_today::text,
                 coalesce(a.name, '—'),
                 'ကိုယ်စားလှယ် လက်ကျန် အနုတ် ' || to_char(b.bal, 'FM999,999,999,999,999') || ' ကျပ် — ငွေ ပိုကောက်ခံထားသည်',
                 'ကောက်ခံမှု မှတ်တမ်းများကို စစ်ပါ'
          from bal b
          join bal_ord o on o.aid = b.aid
          left join agents a on a.id = b.aid
          where b.bal < 0

          union all
          -- sec 6: debt aging (oldest unpaid trip older than 30 days).
          select 6, f.ffrn * 2, 'debt',
                 case when (v_today - o.entry_date) > 60 then 'high' else 'medium' end,
                 'agents', g.agent_id::text,
                 o.entry_date::text,
                 coalesce(o.agent_name, a.name, '—'),
                 'ကြွေး ' || to_char(g.owed, 'FM999,999,999,999,999')
                   || ' ကျပ် — အဟောင်းဆုံး ' || (v_today - o.entry_date) || ' ရက် ကြာပြီ',
                 case when (v_today - o.entry_date) > 60
                      then 'ယနေ့ပဲ ဖုန်းဆက်ကောက်ပါ၊ ငွေမရမချင်း ထပ်မပို့ပါနှင့်'
                      else 'ကိုယ်စားလှယ်ကို သတိပေးပြီး ကောက်ခံရန် စီစဉ်ပါ' end
          from aging g
          join oldest o on o.agent_id = g.agent_id
          join agent_first f on f.agent_id = g.agent_id
          left join agents a on a.id = g.agent_id
          where (v_today - o.entry_date) > 30

          union all
          -- sec 6b: bottles held beyond deposit coverage.
          select 6, f.ffrn * 2 + 1, 'mismatch', 'medium', 'agents', fh.agent_id::text,
                 v_today::text,
                 a.name,
                 'လက်ကျန် ' || to_char(fh.cval, 'FM999,999,999,999,999')
                   || ' ဘူး > အပေါင်ယူထား ' || to_char(db.db, 'FM999,999,999,999,999') || ' ဘူး',
                 'ကျန် ' || to_char(fh.cval - db.db, 'FM999,999,999,999,999') || ' ဘူးအတွက် အပေါင် ထပ်ယူပါ သို့မဟုတ် ဘူးခွံ ပြန်သိမ်းပါ'
          from final_held fh
          join dep_bottles db on db.agent_id = fh.agent_id
          join agents a on a.id = fh.agent_id
          join agent_first f on f.agent_id = fh.agent_id
          where db.db > 0 and fh.cval > db.db

          union all
          -- sec 7: suspicious habits (>=20 bottles with 0 collected;
          -- records entered late at night, Yangon time).
          select 7, e.frn * 4 + 1, 'suspicious', 'low', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 to_char(e.delivered_qty::bigint, 'FM999,999,999,999,999') || ' ဘူး ပို့ပြီး ငွေ 0 လက်ခံ',
                 'အကြွေးသက်သက်ဟုတ်မဟုတ် ပို့သူဝန်ထမ်းကို မေးပါ'
          from entries_f e
          left join agents a on a.id = e.agent_id
          where e.delivered_qty >= 20 and e.amount_collected = 0

          union all
          select 7, e.frn * 4 + 2, 'suspicious', 'low', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'ညနက် ' || lpad((extract(hour from (e.created_at at time zone 'Asia/Yangon'))::int)::text, 2, '0')
                   || ' နာရီတွင် ထည့်သွင်း'
                   || case when coalesce(pr.pname, '') <> '' then ' (' || pr.pname || ')' else '' end,
                 'အချိန်လွန်ထည့်ရသည့် အကြောင်းကို စစ်ပါ'
          from entries_f e
          left join agents a on a.id = e.agent_id
          left join prof pr on pr.id = e.created_by
          where extract(hour from (e.created_at at time zone 'Asia/Yangon'))::int >= 22
             or extract(hour from (e.created_at at time zone 'Asia/Yangon'))::int < 5

          union all
          -- sec 8: collection anomalies — per collector (payments
          -- created_by), per day, totals >= 100,000 only. Rule (a):
          -- day >= 3x the trailing-7-day daily average (only days
          -- present in the data form the baseline; missing days count
          -- as 0 in the average). Rule (b): day >= 1.5x previous day.
          select 8, an.cord * 1000000 + an.first_frn * 4 + 0, 'collection_anomaly', 'high',
                 'agent_payments', an.created_by::text,
                 an.day::text,
                 an.pname,
                 an.pname || ' သည် ပုံမှန်ထက် ၃ ဆပိုများသော ငွေကို ကောက်ခံခဲ့သည်',
                 'ကောက်ငွေ ' || to_char(an.total, 'FM999,999,999,999,999')
                   || ' ကျပ် · ပုံမှန်ငွေ ' || to_char(round(an.wsum / 7.0)::bigint, 'FM999,999,999,999,999')
                   || ' ကျပ် — ကောက်ခံမှု မှတ်တမ်းများကို စစ်ပါ'
          from (
            select d.created_by, d.day, d.total, d.first_frn, c.cord, pf.pname,
                   (select sum(x.total) from (
                      select created_by, payment_date as day, sum(amount) as total
                      from agent_payments where created_by is not null
                      group by created_by, payment_date
                    ) x where x.created_by = d.created_by and x.day >= d.day - 7 and x.day < d.day) as wsum,
                   (select count(*) from (
                      select created_by, payment_date as day, sum(amount) as total
                      from agent_payments where created_by is not null
                      group by created_by, payment_date
                    ) x where x.created_by = d.created_by and x.day >= d.day - 7 and x.day < d.day) as wcnt
            from (
              select created_by, payment_date as day, sum(amount) as total, min(frn) as first_frn
              from payments_f where created_by is not null
              group by created_by, payment_date
            ) d
            join (
              select created_by, min(first_frn) as cord
              from (
                select created_by, payment_date as day, min(frn) as first_frn
                from payments_f where created_by is not null
                group by created_by, payment_date
              ) dd
              group by created_by
            ) c on c.created_by = d.created_by
            join prof pf on pf.id = d.created_by
            where d.total >= 100000
          ) an
          where an.wcnt > 0 and an.wsum > 0 and an.total * 7 >= 3 * an.wsum

          union all
          select 8, an.cord * 1000000 + an.first_frn * 4 + 1, 'collection_anomaly', 'high',
                 'agent_payments', an.created_by::text,
                 an.day::text,
                 an.pname,
                 an.pname || ' ကောက်ခံသောငွေသည် ယမန်နေ့၏ ' || round(an.total * 100.0 / an.prev_total) || '% ရှိသည်',
                 'ကောက်ငွေ ' || to_char(an.total, 'FM999,999,999,999,999')
                   || ' ကျပ် · ယမန်နေ့ငွေ ' || to_char(an.prev_total, 'FM999,999,999,999,999')
                   || ' ကျပ် — ကောက်ခံမှု မှတ်တမ်းများကို စစ်ပါ'
          from (
            select d.created_by, d.day, d.total, d.first_frn, c.cord, pf.pname,
                   (select x.total from (
                      select created_by, payment_date as day, sum(amount) as total
                      from agent_payments where created_by is not null
                      group by created_by, payment_date
                    ) x where x.created_by = d.created_by and x.day = d.day - 1) as prev_total
            from (
              select created_by, payment_date as day, sum(amount) as total, min(frn) as first_frn
              from payments_f where created_by is not null
              group by created_by, payment_date
            ) d
            join (
              select created_by, min(first_frn) as cord
              from (
                select created_by, payment_date as day, min(frn) as first_frn
                from payments_f where created_by is not null
                group by created_by, payment_date
              ) dd
              group by created_by
            ) c on c.created_by = d.created_by
            join prof pf on pf.id = d.created_by
            where d.total >= 100000
          ) an
          where an.prev_total is not null and an.prev_total > 0 and an.total * 2 >= 3 * an.prev_total

          union all
          -- sec 9: disputes unresolved for more than 7 days.
          select 9, d.frn, 'dispute', 'medium', 'disputes', d.id::text,
                 ((d.created_at at time zone 'UTC')::date)::text,
                 coalesce(a.name, '—'),
                 'အငြင်းပွားမှု ' || (v_today - (d.created_at at time zone 'UTC')::date) || ' ရက် ကြာပြီ — မဖြေရှင်းရသေးပါ',
                 'အငြင်းပွားမှု စာမျက်နှာတွင် ပြန်ဖြေပြီး ပိတ်ပါ'
          from disputes_f d
          left join agents a on a.id = d.agent_id
          where d.status <> 'closed'
            and (v_today - (d.created_at at time zone 'UTC')::date) > 7

          union all
          -- sec 10: backup freshness.
          select 10, 0, 'system', 'medium', 'app_settings', 'last_backup_at',
                 v_today::text,
                 'Backup',
                 'Backup တစ်ခါမှ မလုပ်ရသေးပါ',
                 'ပင်မ စာမျက်နှာမှ Backup ဒေါင်းလုပ် လုပ်ပါ'
          where v_bk is null

          union all
          select 10, 0, 'system', 'medium', 'app_settings', 'last_backup_at',
                 left(v_bk, 10),
                 'Backup',
                 'နောက်ဆုံး Backup သည် ' || (v_today - left(v_bk, 10)::date) || ' ရက် ကြာပြီ',
                 'ပင်မ စာမျက်နှာမှ Backup အသစ် ဒေါင်းလုပ် လုပ်ပါ'
          where v_bk is not null
            and v_bk ~ '^\d{4}-\d{2}-\d{2}'
            and (v_today - left(v_bk, 10)::date) > 7
        ) b
      ) s
    ), '[]'::jsonb),
    'counts', jsonb_build_object(
      'entries', (select count(*) from daily_entries),
      'deposits', (select count(*) from agent_deposits),
      'payroll', (select count(*) from payroll_runs),
      'expenses', (select count(*) from expenses)
    )
  ) into v_result;

  return v_result;
end $$;

-- 3) guard_agent_money_settings: price / deposit / credit limit only.
create or replace function public.guard_agent_money_settings()
returns trigger
language plpgsql
set search_path = public
as $$
declare
  v_month date;
begin
  if new.default_unit_price is not distinct from old.default_unit_price
     and new.deposit_per_bottle is not distinct from old.deposit_per_bottle
     and new.credit_limit is not distinct from old.credit_limit then
    return new;
  end if;

  v_month := date_trunc(
    'month', (now() at time zone 'Asia/Yangon')::date
  )::date;
  if exists (select 1 from month_locks where month = v_month) then
    raise exception 'month_locked: % is locked', v_month
      using errcode = 'P0001';
  end if;
  return new;
end $$;

-- 4) Drop the columns.
alter table agents drop column if exists bottle_limit;
alter table agents drop column if exists trip_qty;
-- END MIGRATION: 0039_drop_agent_bottle_limit_trip_qty.sql

-- ============================================================
-- BEGIN MIGRATION: 0040_card_tier_thresholds.sql
-- ============================================================
-- 0040: my_card_tier() — fixed lifetime amount-due thresholds replace
-- the rank-thirds rule of 0024 (owner's rule, 2026-11-16):
--   lifetime amount due >= 20,000,000 MMK  → 'gold'
--   lifetime amount due >= 10,000,000 MMK  → 'white'
--   below that (including zero)            → 'black'
--
-- "Amount due" (ကျသင့်ငွေ) is the sum of daily_entries.amount —
-- bottles delivered × the factory's per-bottle price: what the agent
-- owes the factory, not the agent's own resale.
--
-- The tier now depends ONLY on the caller's own lifetime amount due,
-- so the ranked CTE over every agent is gone entirely: the function
-- reads the caller's own agent id from profiles and sums only that
-- agent's daily_entries.amount. It returns ONLY the caller's tier and
-- their own lifetime amount-due total — never another agent's figures.
--
-- sales_rank / agent_count are dropped from the result: with fixed
-- thresholds there is no rank to report. Callers (MyPage, AgentHome)
-- are updated in the same change — My Page shows the lifetime
-- amount-due caption instead of the rank caption. The client-side
-- mirror is cardTierForSales() in src/lib/cardFace.ts.
--
-- CREATE OR REPLACE cannot change a function's return type, so the
-- 0024 function is dropped and recreated; the grants from 0024 are
-- re-asserted below (authenticated only, as before).
drop function if exists public.my_card_tier();

create function public.my_card_tier()
returns table(tier text, lifetime_sales bigint)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_agent uuid;
  v_sales bigint;
begin
  select agent_id into v_agent
  from profiles
  where id = auth.uid() and active;

  if v_agent is null then
    return;
  end if;

  select coalesce(sum(e.amount), 0)::bigint into v_sales
  from daily_entries e
  where e.agent_id = v_agent;

  return query select
    case
      when v_sales >= 20000000 then 'gold'
      when v_sales >= 10000000 then 'white'
      else 'black'
    end,
    v_sales;
end;
$$;

revoke execute on function public.my_card_tier() from public, anon;
grant execute on function public.my_card_tier() to authenticated;
-- END MIGRATION: 0040_card_tier_thresholds.sql

-- ============================================================
-- BEGIN MIGRATION: 0041_received_by.sql
-- ============================================================
-- 0041: received_by — cash accountability follows the staff member who
-- physically RECEIVED the money, not necessarily the one who typed the
-- record (owner's rule, 2026-11-17).
--
-- daily_entries.amount_collected and every agent_payments row are cash
-- an agent handed to a person. Until now the only name on those rows
-- was created_by (the typist). This migration adds received_by to both
-- tables:
--   * existing rows are backfilled received_by = created_by (the best
--     available record of who took the cash at the time);
--   * new rows may leave it NULL in the database — every reader
--     (notification triggers, client display, the cash-handover
--     expectation) derives the receiver as
--     coalesce(received_by, created_by). The entry/payment forms send
--     it explicitly (defaulting to the current user), so NULL remains
--     only for rows written by older clients or direct SQL.
--
-- Agent receipts (the notifications an agent gets for their own
-- deliveries and payments) now NAME the receiver when cash moved, so
-- the agent can say exactly who they paid:
--   "ပေးချေငွေ {amount} ကျပ်ကို {receiver name} လက်ခံပြီး မှတ်တမ်းတင်ပြီးပါပြီ"
-- The receiver's display name resolves exactly like the UI's
-- personName(): profiles.display_name when set (trimmed, non-empty),
-- else the login username.
--
-- staff_directory(): agents and staff cannot read other users'
-- profiles (profiles_select is owner/manager-or-self), yet the
-- received-by form select (writers) and the agent-side "လက်ခံသူ:" lines
-- both need staff names. This definer RPC is the narrow bridge: it
-- returns ONLY id + display name + active flag for users holding a
-- non-agent effective role (primary role or a user_roles grant) —
-- no usernames beyond the display-name fallback, no agent accounts,
-- no contact data.

alter table daily_entries  add column if not exists received_by uuid references profiles (id);
alter table agent_payments add column if not exists received_by uuid references profiles (id);

-- The backfill runs under session_replication_role = 'replica' (the
-- fixture's own pattern for system-level data surgery): the same-day
-- edit guard and the month-lock guard would otherwise reject every
-- historical row, and the audit trigger would log one pseudo-edit per
-- row. The backfill changes no business fact — it materialises exactly
-- what every reader already assumed (coalesce(received_by,
-- created_by)) — so it is a system attribution, not a user edit.
set session_replication_role = 'replica';
update daily_entries  set received_by = created_by
 where received_by is null and created_by is not null;
update agent_payments set received_by = created_by
 where received_by is null and created_by is not null;
set session_replication_role = 'origin';

create or replace function public.staff_directory()
returns table(id uuid, name text, active boolean)
language sql security definer set search_path = public as $$
  select p.id,
         coalesce(nullif(trim(p.display_name), ''), p.username),
         p.active
    from profiles p
   where exists (
           select 1
             from (select p.role as r
                   union all
                   select ur.role from user_roles ur where ur.profile_id = p.id) roles
            where roles.r in ('owner', 'manager', 'co_owner', 'staff')
         )
   order by p.active desc, 2
$$;
revoke all on function public.staff_directory() from public;
grant execute on function public.staff_directory() to authenticated;

-- Delivery entry -> OM notice + agent receipt (0015 body, with the
-- receiver named on the agent receipt when cash was collected).
create or replace function notify_on_entry() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_agent_user uuid;
  v_recip      uuid;
  v_credit     bigint;
  v_balance    bigint;
  v_priority   text := 'normal';
  v_title      text := 'ရေပို့ မှတ်တမ်း အသစ်';
  v_receiver   text;
  v_body       text;
begin
  select credit_limit into v_credit from agents where id = new.agent_id;
  if coalesce(v_credit, 0) > 0 then
    select coalesce(sum(amount - amount_collected), 0) into v_balance
      from daily_entries where agent_id = new.agent_id;
    v_balance := v_balance - coalesce(
      (select sum(amount) from agent_payments where agent_id = new.agent_id), 0);
    if v_balance > v_credit then
      v_priority := 'high';
      v_title := '⚠ ကြွေးကန့်သတ် ကျော်လွန်နေသော ရေပို့ မှတ်တမ်း';
    end if;
  end if;

  for v_recip in select om_recipients(new.created_by) loop
    perform insert_notification(
      v_recip, 'delivery', v_title,
      coalesce(new.agent_name, '') || ' — ' || new.delivered_qty || ' ဗူး · '
        || to_char(new.amount, 'FM999,999,999') || ' ကျပ်',
      '/entries', v_priority,
      'delivery:' || new.agent_id || ':' || new.entry_date);
  end loop;

  select id into v_agent_user from profiles
   where agent_id = new.agent_id and active and id is distinct from new.created_by
   limit 1;
  if v_agent_user is not null then
    select coalesce(nullif(trim(p.display_name), ''), p.username) into v_receiver
      from profiles p
     where p.id = coalesce(new.received_by, new.created_by);
    if new.amount_collected > 0 and v_receiver is not null then
      v_body := new.entry_date::text || ' — ' || new.delivered_qty || ' ဗူး ပို့ပြီး · ပေးချေငွေ '
        || to_char(new.amount_collected, 'FM999,999,999') || ' ကျပ်ကို ' || v_receiver
        || ' လက်ခံပြီး မှတ်တမ်းတင်ပြီးပါပြီ · ကြွေး '
        || to_char(greatest(new.amount - new.amount_collected, 0), 'FM999,999,999') || ' ကျပ်';
    else
      v_body := new.entry_date::text || ' — ' || new.delivered_qty || ' ဗူး ပို့ပြီး · ငွေလက်ခံ '
        || to_char(new.amount_collected, 'FM999,999,999') || ' ကျပ် · ကြွေး '
        || to_char(greatest(new.amount - new.amount_collected, 0), 'FM999,999,999') || ' ကျပ်';
    end if;
    perform insert_notification(
      v_agent_user, 'receipt', 'ရေပို့ မှတ်တမ်း', v_body,
      '/my', 'normal',
      'delivery:' || new.agent_id || ':' || new.entry_date);
  end if;
  return new;
end $$;

-- Payment -> OM notice + agent receipt (0011 body, with the receiver
-- named on the agent receipt).
create or replace function notify_on_payment() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_agent_user uuid;
  v_recip      uuid;
  v_receiver   text;
  v_body       text;
begin
  for v_recip in select om_recipients(new.created_by) loop
    perform insert_notification(
      v_recip, 'collection', 'ငွေ ကောက်ခံမှု',
      coalesce(new.agent_name, '') || ' — ' || to_char(new.amount, 'FM999,999,999') || ' ကျပ် ရရှိ',
      '/payments', 'normal', 'collection:' || new.agent_id || ':' || new.payment_date);
  end loop;

  select id into v_agent_user from profiles
   where agent_id = new.agent_id and active and id is distinct from new.created_by
   limit 1;
  if v_agent_user is not null then
    select coalesce(nullif(trim(p.display_name), ''), p.username) into v_receiver
      from profiles p
     where p.id = coalesce(new.received_by, new.created_by);
    if v_receiver is not null then
      v_body := 'ပေးချေငွေ ' || to_char(new.amount, 'FM999,999,999') || ' ကျပ်ကို '
        || v_receiver || ' လက်ခံပြီး မှတ်တမ်းတင်ပြီးပါပြီ';
    else
      v_body := to_char(new.amount, 'FM999,999,999') || ' ကျပ် လက်ခံရရှိပါတယ်';
    end if;
    perform insert_notification(
      v_agent_user, 'receipt', 'ငွေ ပေးချေမှု မှတ်တမ်း', v_body,
      '/my', 'normal', 'collection:' || new.agent_id || ':' || new.payment_date);
  end if;
  return new;
end $$;
-- END MIGRATION: 0041_received_by.sql
-- BEGIN MIGRATION: 0042_damage_charges.sql
-- 0042_damage_charges.sql — damage charges: bottle caps (အဖုံး), dispenser
-- taps (ရေတပ်ခေါင်း) and anything else an agent breaks are charged to the
-- agent at prices the OWNER sets (owner's design, agreed 2026-11-16).
--
-- THE MODEL
--   damage_items          — ONE shared price list for the whole factory.
--                           The owner defines items (name + unit price) on
--                           a dedicated owner page; a price change there is
--                           instantly the price every agent sees. Items are
--                           DEACTIVATED, never hard-deleted (no DELETE
--                           policy exists), so old charge rows stay
--                           readable forever.
--   agent_damage_charges  — one row per charge against one agent. Each row
--                           SNAPSHOTS the item name + unit price at charge
--                           time (filled by a BEFORE INSERT trigger from
--                           the item row, never trusted from the client),
--                           so later price changes never rewrite history.
--                           total is computed by the same trigger as
--                           qty × snapshot price and stored.
--
-- MONEY: a charge is agent debt. agent_outstanding() gains
--   + coalesce(sum(agent_damage_charges.total), 0)
-- so charges settle through the ordinary paths that already read that
-- function: agent payments, the credit-limit check in
-- entries_before_write(), collections_summary()'s all-time column and
-- finalize_closeout()'s receivable_open gate. (The range-bounded report
-- and data-quality formulas in 0020/0021/0025 keep their period scope —
-- they are period views, not the outstanding balance.)
--
-- ACCESS (SPEC rule 1 + the owner's "recording is owner-only" decision)
--   damage_items:  SELECT — owner/manager see ALL rows (incl. inactive,
--                  needed to manage the list); any other authenticated
--                  user (agents, staff) sees ACTIVE rows only, enforced
--                  by the policy itself, not a client filter.
--                  INSERT/UPDATE — owner only (app_role() = 'owner').
--                  DELETE — no policy: deactivation is the only removal.
--   charges:       SELECT — owner/manager all rows; an agent only their
--                  own (agent_id = app_agent_id()).
--                  INSERT — owner only. A BEFORE INSERT trigger rejects
--                  an inactive item ('damage_item_inactive') and fills
--                  the snapshots + total.
--                  UPDATE — no policy: a charge is a ledger fact.
--                  DELETE — owner only, and the shared guards still bind
--                  it: same-day only (guard_same_day_edit) and never in
--                  a locked month (guard_month_lock) — the same-day
--                  delete + re-record is the correction path, exactly
--                  like every other business table.
--
-- NOTIFICATION: an AFTER INSERT trigger sends the agent's linked user
-- the standard 'receipt' notification naming the charge (the
-- notify_on_payment pattern from 0011/0041). Unlinked agents get none.

-- ---------------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------------
create table damage_items (
  id         uuid primary key default gen_random_uuid(),
  name       text not null,
  unit_price bigint not null check (unit_price >= 0),
  active     boolean not null default true,
  created_by uuid references profiles (id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table agent_damage_charges (
  id          uuid primary key default gen_random_uuid(),
  agent_id    uuid not null references agents (id),
  item_id     uuid references damage_items (id) on delete restrict,
  item_name   text not null,
  unit_price  bigint not null check (unit_price >= 0),
  qty         integer not null check (qty > 0),
  total       bigint not null check (total >= 0),
  charge_date date not null default (now() at time zone 'Asia/Yangon')::date,
  note        text,
  created_by  uuid references profiles (id),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

create index damage_charges_agent_idx on agent_damage_charges (agent_id, charge_date desc);

-- ---------------------------------------------------------------------------
-- Snapshot + total (BEFORE INSERT): the item row is the only source of
-- truth for name/price; an inactive or missing item rejects the charge.
-- ---------------------------------------------------------------------------
create or replace function damage_charge_snapshot() returns trigger
language plpgsql as $$
declare
  v_name   text;
  v_price  bigint;
  v_active boolean;
begin
  if new.item_id is not null then
    select name, unit_price, active into v_name, v_price, v_active
      from damage_items where id = new.item_id;
    if not found then
      raise exception 'damage_item_not_found';
    end if;
    if not v_active then
      raise exception 'damage_item_inactive: this damage item is not active';
    end if;
    new.item_name  := v_name;
    new.unit_price := v_price;
  end if;
  new.total := new.qty::bigint * new.unit_price;
  return new;
end $$;

create trigger damage_charges_snapshot before insert on agent_damage_charges
  for each row execute function damage_charge_snapshot();

-- ---------------------------------------------------------------------------
-- Agent receipt notification (AFTER INSERT) — the notify_on_payment
-- agent-receipt pattern: linked, active agent user only, never the actor.
-- ---------------------------------------------------------------------------
create or replace function notify_on_damage_charge() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_agent_user uuid;
begin
  select id into v_agent_user from profiles
   where agent_id = new.agent_id and active and id is distinct from new.created_by
   limit 1;
  if v_agent_user is not null then
    perform insert_notification(
      v_agent_user, 'receipt', 'ပျက်စီးမှု စရိတ် မှတ်တမ်း',
      'ပျက်စီးမှု စရိတ် ' || to_char(new.total, 'FM999,999,999')
        || ' ကျပ် မှတ်တမ်းတင်ထားပါတယ် — ' || new.item_name || ' × ' || new.qty,
      '/my', 'normal', 'damage:' || new.agent_id || ':' || new.charge_date);
  end if;
  return new;
end $$;

create trigger damage_charges_notify after insert on agent_damage_charges
  for each row execute function notify_on_damage_charge();

-- ---------------------------------------------------------------------------
-- Shared triggers: attribution, updated_at, audit, guards.
-- ---------------------------------------------------------------------------
create trigger damage_items_attribution before insert on damage_items
  for each row execute function force_insert_attribution();
create trigger damage_charges_attribution before insert on agent_damage_charges
  for each row execute function force_insert_attribution();

create trigger damage_items_updated before update on damage_items
  for each row execute function set_updated_at();
create trigger damage_charges_updated before update on agent_damage_charges
  for each row execute function set_updated_at();

create trigger damage_items_audit after insert or update or delete on damage_items
  for each row execute function audit_row_change();
create trigger damage_charges_audit after insert or update or delete on agent_damage_charges
  for each row execute function audit_row_change();

create trigger damage_charges_same_day before update or delete on agent_damage_charges
  for each row execute function guard_same_day_edit();
create trigger damage_charges_month_lock before insert or update or delete on agent_damage_charges
  for each row execute function guard_month_lock('charge_date');

-- ---------------------------------------------------------------------------
-- RLS
-- ---------------------------------------------------------------------------
alter table damage_items         enable row level security;
alter table agent_damage_charges enable row level security;

create policy damage_items_select on damage_items for select to authenticated
  using (is_owner_manager() or active);
create policy damage_items_insert on damage_items for insert to authenticated
  with check (app_role() = 'owner');
create policy damage_items_update on damage_items for update to authenticated
  using (app_role() = 'owner') with check (app_role() = 'owner');
-- No damage_items DELETE policy: items are deactivated, never deleted.

create policy damage_charges_select on agent_damage_charges for select to authenticated
  using (is_owner_manager() or agent_id = app_agent_id());
create policy damage_charges_insert on agent_damage_charges for insert to authenticated
  with check (app_role() = 'owner');
create policy damage_charges_delete on agent_damage_charges for delete to authenticated
  using (app_role() = 'owner');
-- No charges UPDATE policy: correct a charge by same-day delete + re-record.

-- ---------------------------------------------------------------------------
-- agent_outstanding(): the 0029 body (caller gate unchanged) plus the
-- damage-charges term. Charges are agent debt, so every existing reader
-- (payments flow, credit-limit check, collections all-time column,
-- close-out gate) picks them up with no further change.
-- ---------------------------------------------------------------------------
create or replace function agent_outstanding(p_agent uuid) returns bigint
language plpgsql stable security definer set search_path = public as $$
begin
  if auth.uid() is not null
     and not is_staff_plus()
     and app_agent_id() is distinct from p_agent then
    raise exception 'forbidden';
  end if;

  return coalesce((
           select sum(delivered_qty::bigint * unit_price - amount_collected)
           from daily_entries where agent_id = p_agent), 0)
       - coalesce((select sum(amount) from agent_payments where agent_id = p_agent), 0)
       - coalesce((select sum(amount) from write_offs    where agent_id = p_agent), 0)
       + coalesce((select sum(total)  from agent_damage_charges where agent_id = p_agent), 0);
end $$;

revoke all on function public.agent_outstanding(uuid) from public, anon;
grant execute on function public.agent_outstanding(uuid) to authenticated;
-- END MIGRATION: 0042_damage_charges.sql
-- BEGIN MIGRATION: 0043_notifications_realtime.sql
-- 0043_notifications_realtime.sql — instant in-app notifications.
--
-- Notification ROWS have always been written instantly: the DB triggers
-- from 0011 (and the notify triggers added since) insert into
-- public.notifications in the same transaction as the delivery, payment,
-- dispute, or damage charge that caused them. What was missing is the
-- DELIVERY to an already-open app: the client polled every 30 seconds,
-- and phone browsers suspend background timers, so a signed-in user
-- often saw a new notification only after a manual refresh.
--
-- This migration adds public.notifications to the `supabase_realtime`
-- publication, which is what Supabase Realtime (postgres_changes)
-- streams. The client (NotificationBell) subscribes to INSERT/UPDATE
-- on its own rows and reloads on any event; the 30-second poll stays
-- as a fallback.
--
-- ACCESS: nothing widens. Realtime evaluates the table's RLS policies
-- for the subscriber's JWT before delivering an event, and the 0011
-- policies on notifications are own-rows-only (user_id = auth.uid()),
-- so a user can only ever receive events for their own notifications.
-- The client filter (user_id=eq.<own id>) is a second narrowing, not
-- the enforcement.
--
-- IDEMPOTENT, in the style of 0001/0012 creating platform objects they
-- rely on (`create extension if not exists pgcrypto` / `pg_cron`):
--   * A real Supabase project already has the `supabase_realtime`
--     publication; it is created here ONLY when missing, so this file
--     also runs clean on a plain PostgreSQL (the test-suite rig, the
--     restore drill) where the platform object does not exist.
--   * The table is added only when it is not already a member, so
--     re-running this file (or apply_all.sql) never fails.

do $$
begin
  if not exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    create publication supabase_realtime;
  end if;

  if not exists (
    select 1
      from pg_publication_tables
     where pubname = 'supabase_realtime'
       and schemaname = 'public'
       and tablename = 'notifications'
  ) then
    alter publication supabase_realtime add table public.notifications;
  end if;
end $$;
-- END MIGRATION: 0043_notifications_realtime.sql
-- BEGIN MIGRATION: 0044_om_notify_receiver_name.sql
-- 0044: OM notifications name the RECEIVER (owner's request, 2026-11-20).
--
-- 0041 made cash accountability follow the staff member who physically
-- received the money (received_by, read as coalesce(received_by,
-- created_by)) and named that person on the AGENT's receipt. But the
-- notices owner/manager/co_owner get for the same delivery or payment
-- still carried only the agent name + qty/amount — the owner reading a
-- "ရေပို့ မှတ်တမ်း အသစ်" notification could not tell WHICH staff member
-- took the delivery/cash without opening the entry.
--
-- This migration create-or-replaces notify_on_entry() and
-- notify_on_payment() with bodies identical to 0041 EXCEPT:
--   * each function resolves the receiver name ONCE before the OM loop,
--     exactly like the agent receipt already does (display_name when
--     set (trimmed, non-empty), else username, of
--     coalesce(new.received_by, new.created_by));
--   * the OM-recipient body gains the suffix
--       ' · လက်ခံသူ: <receiver name>'
--     when a name resolves. If none resolves (defensive only —
--     created_by is always stamped), the body stays byte-identical to
--     0041, and a notification can never fail over a missing name.
--
-- Nothing else changes: recipient sets (om_recipients excludes the
-- recorder), the credit-limit high-priority title logic, agent receipt
-- bodies (their own name lookup is kept verbatim), kinds, links,
-- priorities and tags are all exactly as in 0041.

-- Delivery entry -> OM notice (now naming the receiver) + agent receipt.
create or replace function notify_on_entry() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_agent_user uuid;
  v_recip      uuid;
  v_credit     bigint;
  v_balance    bigint;
  v_priority   text := 'normal';
  v_title      text := 'ရေပို့ မှတ်တမ်း အသစ်';
  v_receiver   text;
  v_body       text;
begin
  select credit_limit into v_credit from agents where id = new.agent_id;
  if coalesce(v_credit, 0) > 0 then
    select coalesce(sum(amount - amount_collected), 0) into v_balance
      from daily_entries where agent_id = new.agent_id;
    v_balance := v_balance - coalesce(
      (select sum(amount) from agent_payments where agent_id = new.agent_id), 0);
    if v_balance > v_credit then
      v_priority := 'high';
      v_title := '⚠ ကြွေးကန့်သတ် ကျော်လွန်နေသော ရေပို့ မှတ်တမ်း';
    end if;
  end if;

  -- 0044: receiver name for the OM notice, resolved exactly like the
  -- agent receipt below (the receipt block re-resolves it verbatim).
  select coalesce(nullif(trim(p.display_name), ''), p.username) into v_receiver
    from profiles p
   where p.id = coalesce(new.received_by, new.created_by);

  for v_recip in select om_recipients(new.created_by) loop
    perform insert_notification(
      v_recip, 'delivery', v_title,
      coalesce(new.agent_name, '') || ' — ' || new.delivered_qty || ' ဗူး · '
        || to_char(new.amount, 'FM999,999,999') || ' ကျပ်'
        || case when v_receiver is not null
                then ' · လက်ခံသူ: ' || v_receiver else '' end,
      '/entries', v_priority,
      'delivery:' || new.agent_id || ':' || new.entry_date);
  end loop;

  select id into v_agent_user from profiles
   where agent_id = new.agent_id and active and id is distinct from new.created_by
   limit 1;
  if v_agent_user is not null then
    select coalesce(nullif(trim(p.display_name), ''), p.username) into v_receiver
      from profiles p
     where p.id = coalesce(new.received_by, new.created_by);
    if new.amount_collected > 0 and v_receiver is not null then
      v_body := new.entry_date::text || ' — ' || new.delivered_qty || ' ဗူး ပို့ပြီး · ပေးချေငွေ '
        || to_char(new.amount_collected, 'FM999,999,999') || ' ကျပ်ကို ' || v_receiver
        || ' လက်ခံပြီး မှတ်တမ်းတင်ပြီးပါပြီ · ကြွေး '
        || to_char(greatest(new.amount - new.amount_collected, 0), 'FM999,999,999') || ' ကျပ်';
    else
      v_body := new.entry_date::text || ' — ' || new.delivered_qty || ' ဗူး ပို့ပြီး · ငွေလက်ခံ '
        || to_char(new.amount_collected, 'FM999,999,999') || ' ကျပ် · ကြွေး '
        || to_char(greatest(new.amount - new.amount_collected, 0), 'FM999,999,999') || ' ကျပ်';
    end if;
    perform insert_notification(
      v_agent_user, 'receipt', 'ရေပို့ မှတ်တမ်း', v_body,
      '/my', 'normal',
      'delivery:' || new.agent_id || ':' || new.entry_date);
  end if;
  return new;
end $$;

-- Payment -> OM notice (now naming the receiver) + agent receipt.
create or replace function notify_on_payment() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_agent_user uuid;
  v_recip      uuid;
  v_receiver   text;
  v_body       text;
begin
  -- 0044: receiver name for the OM notice, resolved exactly like the
  -- agent receipt below (the receipt block re-resolves it verbatim).
  select coalesce(nullif(trim(p.display_name), ''), p.username) into v_receiver
    from profiles p
   where p.id = coalesce(new.received_by, new.created_by);

  for v_recip in select om_recipients(new.created_by) loop
    perform insert_notification(
      v_recip, 'collection', 'ငွေ ကောက်ခံမှု',
      coalesce(new.agent_name, '') || ' — ' || to_char(new.amount, 'FM999,999,999') || ' ကျပ် ရရှိ'
        || case when v_receiver is not null
                then ' · လက်ခံသူ: ' || v_receiver else '' end,
      '/payments', 'normal', 'collection:' || new.agent_id || ':' || new.payment_date);
  end loop;

  select id into v_agent_user from profiles
   where agent_id = new.agent_id and active and id is distinct from new.created_by
   limit 1;
  if v_agent_user is not null then
    select coalesce(nullif(trim(p.display_name), ''), p.username) into v_receiver
      from profiles p
     where p.id = coalesce(new.received_by, new.created_by);
    if v_receiver is not null then
      v_body := 'ပေးချေငွေ ' || to_char(new.amount, 'FM999,999,999') || ' ကျပ်ကို '
        || v_receiver || ' လက်ခံပြီး မှတ်တမ်းတင်ပြီးပါပြီ';
    else
      v_body := to_char(new.amount, 'FM999,999,999') || ' ကျပ် လက်ခံရရှိပါတယ်';
    end if;
    perform insert_notification(
      v_agent_user, 'receipt', 'ငွေ ပေးချေမှု မှတ်တမ်း', v_body,
      '/my', 'normal', 'collection:' || new.agent_id || ':' || new.payment_date);
  end if;
  return new;
end $$;
-- END MIGRATION: 0044_om_notify_receiver_name.sql
-- BEGIN MIGRATION: 0045_edit_own_rows_only.sql
-- 0045_edit_own_rows_only.sql — Rule A: a staff member may edit or
-- delete ONLY the records they created; owner / manager / co_owner may
-- edit or delete anyone's (owner decision 2026-11-20).
--
-- PROBLEM (owner's screenshot, verified in code): the UPDATE/DELETE
-- policies written in 0002 for daily_entries and agent_payments are
-- `is_staff_plus()` alone — ANY staff account could edit or delete ANY
-- other staff member's same-day entry or payment, and the app showed
-- them the ပြင်/ဖျက် buttons for it. One staff member's record was
-- indistinguishable from, and editable by, every other staff member.
--
-- BEFORE (all from 0002; no later migration replaced them):
--   entries_update   using + with check (is_staff_plus())
--   entries_delete   using (is_staff_plus())
--   payments_update  using + with check (is_staff_plus())
--   payments_delete  using (is_staff_plus())
--   expenses_update  using + with check (is_owner_manager())
--   expenses_delete  using (is_owner_manager())
-- Expenses differed in shape: owner/manager ONLY — staff could not
-- read, create, or edit expenses at all. The same expression is
-- applied below for consistency, with one precision: expenses_select
-- deliberately STAYS is_owner_manager() (SPEC: expenses are
-- management data; no read access is widened by this migration), and
-- because an UPDATE must read the row it targets, a staff member
-- still cannot reach even their own expense rows today — the own-row
-- clause is in place, governing immediately if expense visibility is
-- ever widened, and OM behaviour is unchanged meanwhile.
--
-- AFTER (same expression on all three tables):
--   is_staff_plus() and (is_owner_manager() or created_by = auth.uid())
--   * is_owner_manager() is the 0006 helper: has_role('owner') or
--     has_role('manager'), and has_role('manager') is true for
--     co_owner — so owner / manager / co_owner keep full edit rights.
--   * A non-OM staff user passes only on rows whose created_by is
--     their own id. created_by is stamped by force_insert_attribution
--     (0005) on every insert, so it always names the real author.
--   * The WITH CHECK repeats the expression: a staff user editing
--     their own row cannot hand it to someone else by rewriting
--     created_by in the same update.
--   * The is_staff_plus() wrapper keeps AGENT rights exactly as they
--     were: a pure agent satisfies neither branch (agents create no
--     rows on these tables — INSERT stays staff+ / OM only), so
--     agents still cannot update or delete anything here.
--
-- UNCHANGED, deliberately:
--   * SELECT and INSERT policies on all three tables.
--   * The same-day guard and month-lock TRIGGERS (0003/0008/0027):
--     they fire after the policy admits a row and still bind EVERY
--     role, the owner included — Rule A narrows WHO, the triggers
--     still govern WHEN.
--   * SECURITY DEFINER flows (e.g. the 0007 agent-delete cascade)
--     run as the function owner and are unaffected by RLS.

drop policy entries_update on daily_entries;
create policy entries_update on daily_entries for update to authenticated
  using (is_staff_plus() and (is_owner_manager() or created_by = auth.uid()))
  with check (is_staff_plus() and (is_owner_manager() or created_by = auth.uid()));
drop policy entries_delete on daily_entries;
create policy entries_delete on daily_entries for delete to authenticated
  using (is_staff_plus() and (is_owner_manager() or created_by = auth.uid()));

drop policy payments_update on agent_payments;
create policy payments_update on agent_payments for update to authenticated
  using (is_staff_plus() and (is_owner_manager() or created_by = auth.uid()))
  with check (is_staff_plus() and (is_owner_manager() or created_by = auth.uid()));
drop policy payments_delete on agent_payments;
create policy payments_delete on agent_payments for delete to authenticated
  using (is_staff_plus() and (is_owner_manager() or created_by = auth.uid()));

drop policy expenses_update on expenses;
create policy expenses_update on expenses for update to authenticated
  using (is_staff_plus() and (is_owner_manager() or created_by = auth.uid()))
  with check (is_staff_plus() and (is_owner_manager() or created_by = auth.uid()));
drop policy expenses_delete on expenses;
create policy expenses_delete on expenses for delete to authenticated
  using (is_staff_plus() and (is_owner_manager() or created_by = auth.uid()));
-- END MIGRATION: 0045_edit_own_rows_only.sql
-- BEGIN MIGRATION: 0046_staff_own_visibility.sql
-- 0046_staff_own_visibility.sql — a staff member sees ONLY their own
-- records (owner decision 2026-11-20, variant 2: own-created rows plus
-- rows where they are the named receiver).
--
-- PROBLEM (owner's report, verified in code): migration 0045 (Rule A)
-- stopped a staff member from EDITING another staff member's records,
-- but the SELECT policies from 0002 still let every staff account READ
-- every other staff member's entries and payments — the lists showed
-- everyone's records to everyone, so one staff member's record still
-- sat in another staff member's account looking like their own.
--
-- BEFORE (both from 0002; no later migration replaced them):
--   entries_select   using (is_staff_plus() or agent_id = app_agent_id())
--   payments_select  using (is_staff_plus() or agent_id = app_agent_id())
--
-- AFTER (same expression on both tables):
--   is_owner_manager()
--   or (has_role('staff')
--       and (created_by = auth.uid() or received_by = auth.uid()))
--   or agent_id = app_agent_id()
--   * Owner / manager / co_owner (is_owner_manager(), the 0006 helper;
--     co_owner counts as manager) keep reading ALL rows, unchanged.
--   * A non-OM staff user reads only rows they created OR rows where
--     they are the receiver (received_by, 0041). The receiver branch
--     is the owner's chosen variant: the receiver is accountable for
--     the cash (the 0041 rule), so a record naming them must be
--     visible to them; the typist who created it sees it too.
--     created_by is stamped by force_insert_attribution (0005) on
--     every insert, and received_by was backfilled = created_by in
--     0041, so every production row carries both attributions. A row
--     with created_by NULL (only possible from before 0005) falls to
--     OM-only visibility.
--   * The agent branch `agent_id = app_agent_id()` is preserved
--     VERBATIM from 0002. A pure agent satisfies neither the OM nor
--     the staff branch, so an agent's visible set is exactly what it
--     was: their own agent's rows, nothing else (proven in
--     tests/sql/19_staff_own_visibility.sql against the fixture).
--   * A multi-role staff+agent user gets the union of the staff
--     branch (own created/received rows) and the agent branch (their
--     agent's rows) — the same composition the old OR produced,
--     minus the staff-read-all this migration removes.
--
-- UNCHANGED, deliberately:
--   * INSERT / UPDATE / DELETE policies (0045 Rule A stands as-is).
--   * expenses: SELECT stays is_owner_manager() — staff never read
--     expenses; nothing to scope.
--   * Every SECURITY DEFINER RPC (agent_outstanding,
--     collections_summary, agent_held_totals, report_*, agent
--     detail stats, my_card_tier, data_quality_scan): they bypass
--     RLS and keep returning factory-wide figures to their existing
--     callers. Pages that mix direct reads with RPC figures can
--     therefore show a staff user an RPC total that is wider than
--     their (now own-only) row list — inventoried in the PR body
--     and flagged for the owner, NOT changed here.
--   * The same-day guard and month-lock triggers: they govern
--     writes, not reads, and still bind every role.

drop policy entries_select on daily_entries;
create policy entries_select on daily_entries for select to authenticated
  using (
    is_owner_manager()
    or (has_role('staff')
        and (created_by = auth.uid() or received_by = auth.uid()))
    or agent_id = app_agent_id()
  );

drop policy payments_select on agent_payments;
create policy payments_select on agent_payments for select to authenticated
  using (
    is_owner_manager()
    or (has_role('staff')
        and (created_by = auth.uid() or received_by = auth.uid()))
    or agent_id = app_agent_id()
  );
-- END MIGRATION: 0046_staff_own_visibility.sql
-- BEGIN MIGRATION: 0047_entry_payment_link.sql
-- 0047_entry_payment_link.sql — link an entry-spawned old-debt payment
-- to the entry that spawned it, so deleting the entry deletes the
-- payment with it.
--
-- PROBLEM (live incident, 2026-11-20): saving a delivery entry with a
-- ကြွေးကောက် (old-debt) amount makes EntriesPage insert a SEPARATE
-- agent_payments row (kind 'old_debt', note 'ရေပို့မှတ်တမ်းနှင့်အတူ
-- ပေးချေသည်') with no reference back to the entry. When that entry
-- was later deleted — same day, by its own creator, entirely
-- legitimately — the payment survived as an orphan: it kept counting
-- in the Home received-cash totals (400,000 shown for 200,000 really
-- received) and pushed the agent's agent_outstanding() to -200,000,
-- a phantom ပိုပေးထားငွေ (overpaid) balance for money the factory
-- never received.
--
-- FIX: agent_payments.source_entry_id points at the spawning
-- daily_entries row, ON DELETE CASCADE. EntriesPage sets it on the
-- one insert that spawns such a payment (the online save path in
-- doInsert, which now reads the new entry's id back). Standalone
-- payments — recorded directly on the Payments page, and every
-- pre-0047 row — keep source_entry_id NULL and are never cascaded.
--
-- OFFLINE QUEUE: deliberately nothing to link there. The queue
-- (lib/offlineQueue) stores daily_entries payloads ONLY; a
-- ကြွေးကောက် amount never enters it (EntriesPage tells the user to
-- record it separately on the Payments page after reconnecting), so
-- a replayed entry never spawns a payment and there is no payment
-- row to carry a link for.
--
-- BEHAVIOUR NOTES:
--   * The cascade performs a plain row DELETE on agent_payments, so
--     the payments_audit trigger (0003) writes its usual before-image
--     to audit_log for the cascaded row with the deleting user as
--     actor — the SPEC rule-5 trail covers BOTH rows of the pair
--     (asserted in tests/sql/20_entry_payment_link.sql).
--   * The payments same-day guard and month-lock BEFORE DELETE
--     triggers fire on the cascaded delete too. Entry and payment
--     are created in the same save (same created_at day; the payment
--     carries the entry's date), so any entry delete those guards
--     allow also passes for its payment — the pair still moves
--     together, and a locked month still blocks both.
--   * Rule A (0045) is unaffected: a referential cascade is not a
--     policy-checked delete, so it fires for whoever legitimately
--     deletes the entry (its creator, or owner/manager/co_owner).
--   * Editing an entry does NOT touch its payment (no ON UPDATE
--     action, and the app edit path never writes payments) —
--     unchanged behaviour.

alter table agent_payments
  add column if not exists source_entry_id uuid
  constraint agent_payments_source_entry_fkey
    references daily_entries (id) on delete cascade;

-- FK columns carry an index elsewhere in this schema (0001, 0006,
-- 0009): the cascade's child-row lookup uses it on every entry delete.
create index if not exists payments_source_entry_idx
  on agent_payments (source_entry_id);
-- END MIGRATION: 0047_entry_payment_link.sql


-- ============================================================
-- BEGIN MIGRATION: 0048_edit_entries_expenses.sql
-- ============================================================
-- 0048_edit_entries_expenses.sql — Server-side support for the same-day
-- edit forms across daily_entries, agent_payments and expenses:
--
--   1. expenses.change_reason: matches daily_entries and agent_payments
--      (0006) so same-day edits and deletes on expenses carry an audit
--      reason in audit_log (old_data / new_data).
--   2. entries_agent_immutable: BEFORE UPDATE trigger on daily_entries
--      that rejects any change to agent_id (owner rule 2026-11-24: an
--      entry's agent cannot be changed when editing; delete and re-enter
--      if the wrong agent was chosen).
--   3. edit_daily_entry(...): atomic SECURITY DEFINER RPC that updates
--      a delivery entry AND reconciles its source_entry_id-linked
--      agent_payments (0047) in a single transaction, enforcing EVERY
--      server-side rule directly in the database:
--        * authenticated + active staff-plus (is_staff_plus())
--        * Rule A (0045): owner/manager/co_owner may edit any row;
--          non-OM staff may edit ONLY rows they created
--          (created_by = auth.uid()), even when named as received_by
--        * Same-day guard (SPEC rule 4, 0003): ALL roles, Owner included
--        * Month lock (SPEC rule 6, 0003): ALL roles, Owner included
--        * Agent immutability + unit_price snapshot preserved
--        * Deposit limit & staff credit limit (entries_before_write,
--          evaluated against the already-updated linked payments so the
--          final balance is exact)
--        * Immutable audit_log (entries_audit + payments_audit fire as
--          usual with actor = auth.uid())
--      This also fixes the cross-role linked-payment RLS edge case where
--      OM editing a staff member's entry created linked payments with
--      created_by = OM that the staff member could not delete on a later
--      same-day edit of their own entry.

-- 1) expenses.change_reason
alter table expenses add column if not exists change_reason text;

-- 2) Immutable agent_id on daily_entries UPDATE
create or replace function public.guard_entry_agent_immutable() returns trigger
language plpgsql
set search_path = public
as $$
begin
  if new.agent_id is distinct from old.agent_id then
    raise exception 'agent_immutable: agent cannot be changed when editing an entry'
      using errcode = 'P0001';
  end if;
  return new;
end $$;

revoke all on function public.guard_entry_agent_immutable() from public, anon, authenticated;

drop trigger if exists entries_agent_immutable on daily_entries;
create trigger entries_agent_immutable
  before update on daily_entries
  for each row execute function public.guard_entry_agent_immutable();

-- 3) Atomic same-day delivery-entry edit with cash reallocation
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
  v_uid             uuid := auth.uid();
  v_entry           daily_entries%rowtype;
  v_entry_month     date;
  v_reason          text := btrim(coalesce(p_change_reason, ''));
  v_receiver        uuid;
  v_new_amount      bigint;
  v_to_today        bigint;
  v_to_old          bigint := 0;
  v_advance         bigint := 0;
  v_outstanding_now bigint := 0;
  v_linked_sum      bigint := 0;
  v_base            bigint := 0;
  v_resulting_bal   bigint := 0;
  v_old_debt_sum    bigint := 0;
  v_old_reg_sum     bigint := 0;
  v_old_linked_cnt  integer := 0;
  v_need_rewrite    boolean := false;
begin
  -- Active staff-plus only (owner / manager / co_owner / staff).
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

  -- Rule A (0045): OM may edit any row; staff only their own created_by row.
  if not (is_owner_manager() or v_entry.created_by = v_uid) then
    raise exception 'forbidden: staff may edit only their own entries'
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
  if exists (select 1 from month_locks where month = v_entry_month) then
    raise exception 'month_locked: % is locked', v_entry_month
      using errcode = 'P0001';
  end if;

  -- Input validation.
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
  if char_length(v_reason) < 2 then
    raise exception 'change_reason_required: change reason must be at least 2 characters'
      using errcode = 'P0001';
  end if;

  v_receiver := coalesce(p_received_by, v_entry.received_by, v_entry.created_by);
  if v_receiver is not null and not exists (select 1 from profiles where id = v_receiver) then
    raise exception 'user_not_found'
      using errcode = 'P0001';
  end if;

  -- Preserve the row's snapshot unit_price (and never change agent_id).
  v_new_amount := p_delivered_qty::bigint * v_entry.unit_price;

  if v_entry.agent_id is null then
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

    v_outstanding_now := agent_outstanding(v_entry.agent_id);
    -- Mirror editBaseOutstanding + allocateCash (src/lib/cashAllocation.ts).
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

    -- Reconcile linked payments BEFORE updating daily_entries so
    -- entries_before_write's credit_limit check sees the exact final
    -- balance. Any trigger failure on daily_entries rolls back the
    -- entire transaction atomically.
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
  end if;

  update daily_entries
     set delivered_qty    = p_delivered_qty,
         returned_qty     = p_returned_qty,
         amount_collected = v_to_today,
         received_by      = v_receiver,
         notes            = nullif(btrim(coalesce(p_notes, '')), ''),
         change_reason    = v_reason
   where id = v_entry.id;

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
-- END MIGRATION: 0048_edit_entries_expenses.sql

-- ============================================================
-- BEGIN MIGRATION: 0049_bottle_only_collection.sql
-- ============================================================
-- 0049_bottle_only_collection.sql — Support bottle-only collection trips
-- (delivered_qty = 0, returned_qty > 0, zero money) enforced in Postgres.
--
--   1. entries_before_write():
--        * Enforces the row invariant: delivered_qty > 0 OR returned_qty > 0
--          (both zero is rejected on INSERT and UPDATE).
--        * Enforces entry-type immutability on UPDATE: a bottle-only row
--          (delivered_qty = 0) cannot be turned into a delivery row
--          (delivered_qty > 0), and a delivery row cannot be turned into a
--          bottle-only row (wrong type = delete and re-enter, matching
--          0048's agent-immutable spirit).
--        * Enforces zero money on bottle-only rows: amount = 0 and
--          amount_collected = 0 (any non-zero amount_collected is rejected).
--        * Bottle-only rows only reduce held bottles and add zero debt, so
--          deposit_limit and credit_limit checks apply only to delivery rows
--          (staff must never be blocked from collecting empties from an
--          already-over-limit agent).
--   2. payments_guard_source_entry (BEFORE INSERT OR UPDATE on agent_payments):
--        * Rejects linking any agent_payments row (source_entry_id) to a
--          bottle-only daily_entries row (delivered_qty = 0).
--   3. edit_daily_entry(...):
--        * Bottle-only rows may be edited for returned_qty (> 0), receiver,
--          and notes only; delivered_qty must stay 0 and total cash must
--          stay 0. Delivery rows keep 0048's exact behaviour and reject
--          switching to delivered_qty = 0.
--   4. notify_on_entry():
--        * Bottle-only rows (delivered_qty = 0) emit dedicated Burmese
--          notices naming the returned bottle count and receiver with NO
--          money, and skip the credit-limit red-flag check entirely.
--        * Delivery rows (delivered_qty > 0) stay byte-identical to 0044.

-- 1) entries_before_write: invariant, type immutability, zero-money guard,
--    and delivery-only deposit/credit cap enforcement.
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
  -- Row invariant: a visit must record either delivered bottles or returned
  -- empties (both zero is invalid).
  if coalesce(new.delivered_qty, 0) <= 0 and coalesce(new.returned_qty, 0) <= 0 then
    raise exception 'invalid_entry_qty: delivered_qty or returned_qty must be positive'
      using errcode = 'P0001';
  end if;

  -- Entry type is fixed at creation (delivery vs bottle-only).
  if tg_op = 'UPDATE' then
    if old.delivered_qty = 0 and new.delivered_qty > 0 then
      raise exception 'entry_type_immutable: bottle-only entry cannot be changed to a delivery'
        using errcode = 'P0001';
    end if;
    if old.delivered_qty > 0 and new.delivered_qty = 0 then
      raise exception 'entry_type_immutable: delivery entry cannot be changed to bottle-only'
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

  if new.agent_id is null then
    return new;
  end if;

  select * into v_agent from agents where id = new.agent_id;
  if v_agent.id is null then
    raise exception 'agent_not_found';
  end if;
  if v_agent.closed_at is not null then
    raise exception 'agent_closed: this agent has been closed out';
  end if;

  if tg_op = 'INSERT' then
    new.unit_price := v_agent.default_unit_price;
  end if;
  new.amount := new.delivered_qty::bigint * new.unit_price;

  -- Bottle-only returns only decrease held bottles and add zero debt, so
  -- deposit_limit and credit_limit apply strictly to delivery rows.
  if new.delivered_qty > 0 then
    select coalesce(sum(delivered_qty - returned_qty), 0) into v_held
      from daily_entries
      where agent_id = new.agent_id and (tg_op = 'INSERT' or id <> new.id);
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

    if app_role() = 'staff' and v_agent.credit_limit > 0 then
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

-- 2) Block linking any agent_payments row to a bottle-only daily_entries row.
create or replace function public.guard_payment_source_entry() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_delivered integer;
begin
  if new.source_entry_id is not null then
    select delivered_qty into v_delivered
      from daily_entries
     where id = new.source_entry_id;
    if v_delivered is not null and v_delivered = 0 then
      raise exception 'bottle_only_no_cash: linked payments cannot be created for a bottle-only entry'
        using errcode = 'P0001';
    end if;
  end if;
  return new;
end $$;

revoke all on function public.guard_payment_source_entry() from public, anon, authenticated;

drop trigger if exists payments_guard_source_entry on agent_payments;
create trigger payments_guard_source_entry
  before insert or update on agent_payments
  for each row execute function public.guard_payment_source_entry();

-- 3) edit_daily_entry: allow same-day editing of bottle-only rows
--    (returned_qty, received_by, notes only) and forbid type switching.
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
  v_uid             uuid := auth.uid();
  v_entry           daily_entries%rowtype;
  v_entry_month     date;
  v_reason          text := btrim(coalesce(p_change_reason, ''));
  v_receiver        uuid;
  v_new_amount      bigint;
  v_to_today        bigint;
  v_to_old          bigint := 0;
  v_advance         bigint := 0;
  v_outstanding_now bigint := 0;
  v_linked_sum      bigint := 0;
  v_base            bigint := 0;
  v_resulting_bal   bigint := 0;
  v_old_debt_sum    bigint := 0;
  v_old_reg_sum     bigint := 0;
  v_old_linked_cnt  integer := 0;
  v_need_rewrite    boolean := false;
begin
  -- Active staff-plus only (owner / manager / co_owner / staff).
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

  -- Rule A (0045): OM may edit any row; staff only their own created_by row.
  if not (is_owner_manager() or v_entry.created_by = v_uid) then
    raise exception 'forbidden: staff may edit only their own entries'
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
  if exists (select 1 from month_locks where month = v_entry_month) then
    raise exception 'month_locked: % is locked', v_entry_month
      using errcode = 'P0001';
  end if;

  if char_length(v_reason) < 2 then
    raise exception 'change_reason_required: change reason must be at least 2 characters'
      using errcode = 'P0001';
  end if;

  v_receiver := coalesce(p_received_by, v_entry.received_by, v_entry.created_by);
  if v_receiver is not null and not exists (select 1 from profiles where id = v_receiver) then
    raise exception 'user_not_found'
      using errcode = 'P0001';
  end if;

  -- Branch by fixed entry type (bottle-only vs delivery).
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

    update daily_entries
       set delivered_qty    = 0,
           returned_qty     = p_returned_qty,
           amount_collected = 0,
           received_by      = v_receiver,
           notes            = nullif(btrim(coalesce(p_notes, '')), ''),
           change_reason    = v_reason
     where id = v_entry.id;

    if v_entry.agent_id is not null then
      v_resulting_bal := agent_outstanding(v_entry.agent_id);
    else
      v_resulting_bal := 0;
    end if;

    return jsonb_build_object(
      'entry_id', v_entry.id,
      'amount', 0::bigint,
      'to_today', 0::bigint,
      'to_old', 0::bigint,
      'advance', 0::bigint,
      'resulting_balance', v_resulting_bal
    );
  end if;

  -- Delivery row validation: type cannot switch to bottle-only.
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

  -- Preserve the row's snapshot unit_price (and never change agent_id).
  v_new_amount := p_delivered_qty::bigint * v_entry.unit_price;

  if v_entry.agent_id is null then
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

    v_outstanding_now := agent_outstanding(v_entry.agent_id);
    -- Mirror editBaseOutstanding + allocateCash (src/lib/cashAllocation.ts).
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
  end if;

  update daily_entries
     set delivered_qty    = p_delivered_qty,
         returned_qty     = p_returned_qty,
         amount_collected = v_to_today,
         received_by      = v_receiver,
         notes            = nullif(btrim(coalesce(p_notes, '')), ''),
         change_reason    = v_reason
   where id = v_entry.id;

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

-- 4) notify_on_entry: dedicated bottle-only wording with no money and no
--    credit-limit red-flag; delivery rows stay byte-identical to 0044.
create or replace function public.notify_on_entry() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_agent_user uuid;
  v_recip      uuid;
  v_credit     bigint;
  v_balance    bigint;
  v_priority   text := 'normal';
  v_title      text := 'ရေပို့ မှတ်တမ်း အသစ်';
  v_receiver   text;
  v_body       text;
begin
  select coalesce(nullif(trim(p.display_name), ''), p.username) into v_receiver
    from profiles p
   where p.id = coalesce(new.received_by, new.created_by);

  -- Bottle-only collection (delivered_qty = 0): dedicated notice naming
  -- returned bottles and receiver, no money, no credit-limit red-flag.
  if new.delivered_qty = 0 then
    for v_recip in select om_recipients(new.created_by) loop
      perform insert_notification(
        v_recip, 'delivery', 'ဗူးခွံပြန်ယူ မှတ်တမ်း',
        coalesce(new.agent_name, '') || ' — ' || new.returned_qty || ' ဗူး ပြန်ယူ'
          || case when v_receiver is not null
                  then ' · လက်ခံသူ: ' || v_receiver else '' end,
        '/entries', 'normal',
        'bottle_return:' || new.agent_id || ':' || new.entry_date);
    end loop;

    select id into v_agent_user from profiles
     where agent_id = new.agent_id and active and id is distinct from new.created_by
     limit 1;
    if v_agent_user is not null then
      v_body := new.entry_date::text || ' — ' || new.returned_qty || ' ဗူး ပြန်အပ်ပြီး'
        || case when v_receiver is not null
                then ' (' || v_receiver || ' လက်ခံ)' else '' end;
      perform insert_notification(
        v_agent_user, 'receipt', 'ဗူးခွံပြန်အပ် မှတ်တမ်း', v_body,
        '/my', 'normal',
        'bottle_return:' || new.agent_id || ':' || new.entry_date);
    end if;
    return new;
  end if;

  -- Delivery row (delivered_qty > 0): byte-identical to migration 0044.
  select credit_limit into v_credit from agents where id = new.agent_id;
  if coalesce(v_credit, 0) > 0 then
    select coalesce(sum(amount - amount_collected), 0) into v_balance
      from daily_entries where agent_id = new.agent_id;
    v_balance := v_balance - coalesce(
      (select sum(amount) from agent_payments where agent_id = new.agent_id), 0);
    if v_balance > v_credit then
      v_priority := 'high';
      v_title := '⚠ ကြွေးကန့်သတ် ကျော်လွန်နေသော ရေပို့ မှတ်တမ်း';
    end if;
  end if;

  for v_recip in select om_recipients(new.created_by) loop
    perform insert_notification(
      v_recip, 'delivery', v_title,
      coalesce(new.agent_name, '') || ' — ' || new.delivered_qty || ' ဗူး · '
        || to_char(new.amount, 'FM999,999,999') || ' ကျပ်'
        || case when v_receiver is not null
                then ' · လက်ခံသူ: ' || v_receiver else '' end,
      '/entries', v_priority,
      'delivery:' || new.agent_id || ':' || new.entry_date);
  end loop;

  select id into v_agent_user from profiles
   where agent_id = new.agent_id and active and id is distinct from new.created_by
   limit 1;
  if v_agent_user is not null then
    if new.amount_collected > 0 and v_receiver is not null then
      v_body := new.entry_date::text || ' — ' || new.delivered_qty || ' ဗူး ပို့ပြီး · ပေးချေငွေ '
        || to_char(new.amount_collected, 'FM999,999,999') || ' ကျပ်ကို ' || v_receiver
        || ' လက်ခံပြီး မှတ်တမ်းတင်ပြီးပါပြီ · ကြွေး '
        || to_char(greatest(new.amount - new.amount_collected, 0), 'FM999,999,999') || ' ကျပ်';
    else
      v_body := new.entry_date::text || ' — ' || new.delivered_qty || ' ဗူး ပို့ပြီး · ငွေလက်ခံ '
        || to_char(new.amount_collected, 'FM999,999,999') || ' ကျပ် · ကြွေး '
        || to_char(greatest(new.amount - new.amount_collected, 0), 'FM999,999,999') || ' ကျပ်';
    end if;
    perform insert_notification(
      v_agent_user, 'receipt', 'ရေပို့ မှတ်တမ်း', v_body,
      '/my', 'normal',
      'delivery:' || new.agent_id || ':' || new.entry_date);
  end if;
  return new;
end $$;

revoke all on function public.notify_on_entry() from public, anon, authenticated;
-- END MIGRATION: 0049_bottle_only_collection.sql

-- ============================================================
-- BEGIN MIGRATION: 0050_same_day_detection.sql
-- ============================================================
-- 0050_same_day_detection.sql — Package A: same-day error detection.
--
--   1. send_daily_digest() (replaces 0017):
--        * Today's cash now equals daily_entries.amount_collected +
--          agent_payments.amount for today (includes both entry-linked and
--          standalone payments).
--        * Total outstanding equals the sum of agent_outstanding() across
--          all agents (includes - write_offs + agent_damage_charges).
--        * Terminology fixed: uses ကျသင့်ငွေ (never ရောင်းရငွေ) and ဗူး.
--        * Delivered to all OM recipients unless alert_digest = false;
--          notify_prefs.mode = 'important' no longer skips the digest.
--          Existing dedupe tag ('digest-' || v_today) preserved.
--        * Adds a compact reconciliation section:
--            - per-receiver cash totals today (received_by, fallback created_by)
--            - standalone payments count + sum today
--            - same-day edits and deletes count today (audit_log on
--              daily_entries / agent_payments / expenses)
--            - handover mismatches / unrecorded handovers today (omitted
--              when none).
--   2. run_data_quality_alerts() (replaces 0017) + 18:30 Yangon cron job:
--        * Keeps all existing checks (backup_stale, disputes_open_old,
--          amount_mismatch, collection_anomaly) and existing 08:30 Yangon
--          cron job ('wfms-data-quality', '0 2 * * *' UTC).
--        * Adds same-day anomaly checks (covering today and yesterday,
--          deduped via dq_seen + per-issue notification tags so the 18:30
--          and 08:30 runs never double-alert):
--            - duplicate entries (same agent, delivered, returned, cash
--              within 15 minutes)
--            - negative held bottles (agents active today/yesterday whose
--              cumulative delivered - returned < 0)
--            - delivered_qty > 2000
--        * Schedules a second daily pg_cron job 'wfms-data-quality-evening'
--          at 18:30 Yangon ('0 12 * * *' UTC) so anomalies are flagged
--          before the midnight same-day edit cutoff.

-- 1) Fixed + reconciliation-enabled 19:00 Yangon daily digest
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
           and (
             pr.role in ('staff', 'manager')
             or exists (
               select 1 from user_roles ur
                where ur.profile_id = pr.id
                  and ur.role in ('staff', 'manager', 'co_owner')
             )
           )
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

  -- Send to every OM recipient unless alert_digest = false explicitly;
  -- mode = 'important' does NOT skip the evening reconciliation digest.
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

revoke all on function public.send_daily_digest() from public, anon, authenticated;

-- 2) Extended data-quality alerts with same-day anomaly checks (duplicates,
--    negative held bottles, delivered_qty > 2000) + 18:30 Yangon schedule.
create or replace function public.run_data_quality_alerts() returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_today          date := (now() at time zone 'Asia/Yangon')::date;
  v_keys           text[] := '{}';
  v_texts          text[] := '{}';
  v_classes        text[] := '{}';
  v_new_keys       text[] := '{}';
  v_new_texts      text[] := '{}';
  v_new_classes    text[] := '{}';
  v_anom_keys      text[] := '{}';
  v_anom_bodies    text[] := '{}';
  v_sd_keys        text[] := '{}';
  v_sd_tags        text[] := '{}';
  v_sd_bodies      text[] := '{}';
  v_all_keys       text[] := '{}';
  v_last_backup    text;
  v_n              int;
  v_body           text;
  v_recip          uuid;
  i                int;
begin
  -- Existing aggregate checks (0012 / 0015 / 0017).
  select value #>> '{}' into v_last_backup
    from app_settings where key = 'last_backup_at';
  if v_last_backup is null
     or v_last_backup::timestamptz < now() - interval '7 days' then
    v_keys := array_append(v_keys, 'backup_stale');
    v_texts := array_append(v_texts, 'Backup နောက်ကျနေပါသည် (နောက်ဆုံး backup: '
      || coalesce(v_last_backup, 'မရှိသေး') || ')');
    v_classes := array_append(v_classes, 'general');
  end if;

  select count(*) into v_n from disputes
    where status = 'open' and created_at < now() - interval '7 days';
  if v_n > 0 then
    v_keys := array_append(v_keys, 'disputes_open_old');
    v_texts := array_append(v_texts, 'ရက် ၇ ရက်ကျော် ဖွင့်ထားဆဲ အငြင်းပွားမှု ' || v_n || ' ခု ရှိပါသည်');
    v_classes := array_append(v_classes, 'general');
  end if;

  select count(*) into v_n from daily_entries
    where unit_price is not null and amount <> delivered_qty * unit_price;
  if v_n > 0 then
    v_keys := array_append(v_keys, 'amount_mismatch');
    v_texts := array_append(v_texts, 'ပမာဏ မကိုက်ညီသော ရေပို့စာရင်း ' || v_n || ' ခု ရှိပါသည်');
    v_classes := array_append(v_classes, 'general');
  end if;

  -- Collection anomalies (per collector, yesterday + today, Yangon — 0017).
  select coalesce(array_agg(k order by k), '{}'),
         coalesce(array_agg(b order by k), '{}')
    into v_anom_keys, v_anom_bodies
    from (
      select 'collection_anomaly:' || e.collector || ':' || e.d as k,
             case when e.flag = 'a'
                  then e.who || ' သည် ပုံမှန်ထက် ၃ ဆပိုများသော ငွေကို ကောက်ခံခဲ့သည်'
                  else e.who || ' ကောက်ခံသောငွေသည် ယမန်နေ့၏ '
                       || round(e.day_total * 100.0 / e.prev_total)::int
                       || '% ရှိသည်'
             end as b
        from (
          select t.collector, t.d, t.day_total,
                 coalesce((select sum(p2.amount) / 7.0 from agent_payments p2
                            where p2.created_by = t.collector
                              and p2.payment_date >= t.d - 7
                              and p2.payment_date <  t.d), 0) as avg7,
                 coalesce((select sum(p3.amount) from agent_payments p3
                            where p3.created_by = t.collector
                              and p3.payment_date = t.d - 1), 0) as prev_total,
                 coalesce(nullif(pr.display_name, ''), pr.username) as who,
                 case
                   when t.day_total >= 100000
                        and t.day_total >= 3 * coalesce(
                              (select sum(p2.amount) / 7.0 from agent_payments p2
                                where p2.created_by = t.collector
                                  and p2.payment_date >= t.d - 7
                                  and p2.payment_date <  t.d), 0)
                     then 'a'
                   when t.day_total >= 100000
                        and coalesce((select sum(p3.amount) from agent_payments p3
                                       where p3.created_by = t.collector
                                         and p3.payment_date = t.d - 1), 0) > 0
                        and t.day_total >= 1.5 * (select sum(p3.amount) from agent_payments p3
                                                    where p3.created_by = t.collector
                                                      and p3.payment_date = t.d - 1)
                     then 'b'
                 end as flag
            from (
              select p.created_by as collector, p.payment_date as d,
                     sum(p.amount) as day_total
                from agent_payments p
               where p.created_by is not null
                 and p.payment_date in (v_today, v_today - 1)
               group by p.created_by, p.payment_date
            ) t
            join profiles pr on pr.id = t.collector
        ) e
       where e.flag is not null
    ) s;

  -- Same-day anomaly checks (0050):
  --   1) Duplicate entries within 15 minutes (same agent, delivered, returned, cash)
  --   2) Negative held bottles (agents with activity today/yesterday and held < 0)
  --   3) Extreme delivered quantity (delivered_qty > 2000)
  -- Keyed per-issue so 18:30 Yangon catches today's mistakes immediately and
  -- the next morning's 08:30 run never double-alerts them.
  select coalesce(array_agg(k order by k), '{}'),
         coalesce(array_agg(tg order by k), '{}'),
         coalesce(array_agg(b order by k), '{}')
    into v_sd_keys, v_sd_tags, v_sd_bodies
    from (
      -- (a) Duplicate entries within 15 minutes (today / yesterday)
      select 'dup_entry:' || d.id as k,
             'dqdup-' || d.id as tg,
             'ထပ်တူမှတ်တမ်း သံသယ — ' || d.aname
               || ' (' || d.entry_date::text
               || ' · ပို့ ' || d.delivered_qty || ' ဗူး'
               || ' · ပြန် ' || d.returned_qty || ' ဗူး'
               || ' · ' || to_char(d.amount_collected, 'FM999,999,999,999') || ' ကျပ်)' as b
        from (
          select distinct on (e2.id)
                 e2.id,
                 e2.entry_date,
                 e2.delivered_qty,
                 e2.returned_qty,
                 e2.amount_collected,
                 coalesce(e2.agent_name, a.name, '—') as aname
            from daily_entries e2
            join daily_entries e1
              on e1.agent_id = e2.agent_id
             and e1.delivered_qty = e2.delivered_qty
             and e1.returned_qty = e2.returned_qty
             and e1.amount_collected = e2.amount_collected
             and (e1.created_at < e2.created_at
                  or (e1.created_at = e2.created_at and e1.id < e2.id))
             and e2.created_at - e1.created_at <= interval '15 minutes'
            left join agents a on a.id = e2.agent_id
           where e2.agent_id is not null
             and e2.entry_date in (v_today, v_today - 1)
           order by e2.id, e1.created_at desc
        ) d

      union all

      -- (b) Negative held bottles for agents with entries today / yesterday
      select 'neg_held:' || nh.agent_id || ':' || nh.last_date as k,
             'dqheld-' || nh.agent_id || '-' || nh.last_date as tg,
             'ကိုင်ထားဗူး အနုတ်ဖြစ်နေသည် — ' || nh.aname
               || ' (လက်ကျန် ' || nh.held || ' ဗူး)' as b
        from (
          select e.agent_id,
                 coalesce(a.name, max(e.agent_name), '—') as aname,
                 sum(e.delivered_qty - e.returned_qty)::bigint as held,
                 max(e.entry_date) as last_date
            from daily_entries e
            left join agents a on a.id = e.agent_id
           where e.agent_id is not null
           group by e.agent_id, a.name
          having sum(e.delivered_qty - e.returned_qty) < 0
             and max(e.entry_date) in (v_today, v_today - 1)
        ) nh

      union all

      -- (c) Extreme delivered quantity (> 2000 bottles, today / yesterday)
      select 'high_qty:' || e.id as k,
             'dqqty-' || e.id as tg,
             'ပို့သည့်ဗူး အလွန်များနေသည် — ' || coalesce(e.agent_name, a.name, '—')
               || ' (' || e.entry_date::text || ' · '
               || to_char(e.delivered_qty::bigint, 'FM999,999,999') || ' ဗူး)' as b
        from daily_entries e
        left join agents a on a.id = e.agent_id
       where e.delivered_qty > 2000
         and e.entry_date in (v_today, v_today - 1)
    ) sd;

  v_all_keys := v_keys || v_anom_keys || v_sd_keys;

  -- Forget issues that have cleared, so a recurrence alerts afresh.
  delete from dq_seen where not (issue_key = any (v_all_keys));

  -- Collection-anomaly notifications: first appearance only (dq_seen),
  -- one per flag, skipped for users with alert_collection = false.
  for i in 1 .. coalesce(array_length(v_anom_keys, 1), 0) loop
    if exists (select 1 from dq_seen where issue_key = v_anom_keys[i]) then
      continue;
    end if;
    insert into dq_seen (issue_key) values (v_anom_keys[i])
    on conflict (issue_key) do nothing;
    for v_recip in select om_recipients(null) loop
      if exists (select 1 from notify_prefs
                  where user_id = v_recip and alert_collection = false) then
        continue;
      end if;
      if exists (select 1 from notifications
                  where user_id = v_recip
                    and tag = 'dqcoll-'
                      || split_part(v_anom_keys[i], ':', 2) || '-'
                      || split_part(v_anom_keys[i], ':', 3)) then
        continue;
      end if;
      perform insert_notification(v_recip, 'data_quality',
        'Data စစ်ဆေးမှု သတိပေးချက်', v_anom_bodies[i], '/data-quality', 'high',
        'dqcoll-' || split_part(v_anom_keys[i], ':', 2) || '-'
          || split_part(v_anom_keys[i], ':', 3));
    end loop;
  end loop;

  -- Same-day anomaly notifications (duplicates, negative held, qty > 2000):
  -- first appearance only (dq_seen + per-issue notification tag).
  for i in 1 .. coalesce(array_length(v_sd_keys, 1), 0) loop
    if exists (select 1 from dq_seen where issue_key = v_sd_keys[i]) then
      continue;
    end if;
    insert into dq_seen (issue_key) values (v_sd_keys[i])
    on conflict (issue_key) do nothing;
    for v_recip in select om_recipients(null) loop
      if exists (select 1 from notifications
                  where user_id = v_recip and tag = v_sd_tags[i]) then
        continue;
      end if;
      perform insert_notification(v_recip, 'data_quality',
        'Data စစ်ဆေးမှု သတိပေးချက်', v_sd_bodies[i], '/data-quality', 'high',
        v_sd_tags[i]);
    end loop;
  end loop;

  -- Keep only aggregate issues never alerted before.
  for i in 1 .. coalesce(array_length(v_keys, 1), 0) loop
    if not exists (select 1 from dq_seen where issue_key = v_keys[i]) then
      v_new_keys := array_append(v_new_keys, v_keys[i]);
      v_new_texts := array_append(v_new_texts, v_texts[i]);
      v_new_classes := array_append(v_new_classes, v_classes[i]);
    end if;
  end loop;

  if array_length(v_new_keys, 1) is null then
    return;
  end if;

  insert into dq_seen (issue_key)
  select unnest(v_new_keys)
  on conflict (issue_key) do nothing;

  for v_recip in select om_recipients(null) loop
    if exists (select 1 from notifications
               where user_id = v_recip and tag = 'dq-' || v_today) then
      continue;
    end if;
    v_body := null;
    for i in 1 .. coalesce(array_length(v_new_keys, 1), 0) loop
      if v_new_classes[i] = 'old_debt'
         and exists (select 1 from notify_prefs
                      where user_id = v_recip and alert_old_debt = false) then
        continue;
      end if;
      v_body := concat_ws(' ', v_body, v_new_texts[i]);
    end loop;
    if v_body is null then
      continue;
    end if;
    perform insert_notification(v_recip, 'data_quality',
      'Data စစ်ဆေးမှု သတိပေးချက်', v_body, '/data-quality', 'high',
      'dq-' || v_today);
  end loop;
end $$;

revoke all on function public.run_data_quality_alerts() from public, anon, authenticated;

-- 3) Add 18:30 Yangon (12:00 UTC) same-day anomaly run alongside existing
--    08:30 Yangon ('wfms-data-quality', '0 2 * * *' UTC) job.
do $$ begin perform cron.unschedule('wfms-data-quality-evening'); exception when others then null; end $$;
select cron.schedule('wfms-data-quality-evening', '0 12 * * *', $$select public.run_data_quality_alerts()$$);
-- END MIGRATION: 0050_same_day_detection.sql


-- ============================================================
-- BEGIN MIGRATION: 0051_staff_hole_fixes.sql
-- ============================================================
-- 0051_staff_hole_fixes.sql — Pack 1: close the 6 proven staff money &
-- data holes in Postgres (per docs/reports/staff-account-review-2026-11-28.md
-- and SPEC.md: server-side enforcement is mandatory).
--
--   Item 1 (M2) — Remove obsolete agent_id -> NULL hard-delete cascade
--                 bypass from guard_same_day_edit() and guard_month_lock()
--                 (agents have been archive-only since 0032); attach
--                 agent_immutable triggers to agent_payments and
--                 inventory_movements (reusing 0048's guard_entry_agent_immutable).
--   Item 2 (M1+M4) — Lock immutable columns on UPDATE:
--                 * daily_entries: reject changes to unit_price, entry_date,
--                   and created_at in entries_before_write().
--                 * agent_payments: BEFORE INSERT OR UPDATE trigger enforces
--                   amount > 0; locks payment_date, created_at, source_entry_id
--                   on UPDATE; blocks direct client UPDATE on entry-linked
--                   payments (source_entry_id IS NOT NULL) while keeping
--                   edit_daily_entry() (SECURITY DEFINER) working; and blocks
--                   non-OM amount reductions that would push debt above
--                   credit_limit.
--                 * agent_payments: BEFORE DELETE trigger blocks direct client
--                   DELETE on entry-linked payments while preserving both
--                   edit_daily_entry() and ON DELETE CASCADE from daily_entries,
--                   and blocks direct non-OM DELETE of standalone payments when
--                   removing the payment would push agent_outstanding above
--                   credit_limit (OM exempt).
--   Item 3 (M6) — Reject INSERT with agent_id IS NULL on daily_entries and
--                 agent_payments (pre-existing NULL rows remain readable and
--                 do not break unrelated UPDATEs). Also reject agent_payments
--                 INSERT for closed (closed_at) or archived (archived_at) agents.
--   Item 4 (M3/D2) — Lock inventory_movements RLS (SELECT: OM or own agent;
--                 INSERT/UPDATE/DELETE: OM only) and inventory_totals() RPC
--                 to is_owner_manager().
--   Item 5 (D1) — Lock agent_detail_stats(uuid) RPC to is_owner_manager()
--                 or own agent (p_agent = app_agent_id()).

-- =========================================================================
-- Item 1 (M2): remove legacy agent_id -> NULL cascade bypass from guards
--              and enforce agent_id immutability on agent_payments &
--              inventory_movements.
-- =========================================================================

create or replace function public.guard_same_day_edit() returns trigger
language plpgsql
set search_path = public
as $$
begin
  if (old.created_at at time zone 'Asia/Yangon')::date
     <> (now() at time zone 'Asia/Yangon')::date then
    raise exception 'same_day_only: records can only be edited or deleted on the day they were created';
  end if;
  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end $$;

revoke all on function public.guard_same_day_edit() from public, anon, authenticated;

create or replace function public.guard_month_lock() returns trigger
language plpgsql
set search_path = public
as $$
declare
  v_date_field text := tg_argv[0];
  v_old_month date;
  v_new_month date;
begin
  if tg_op in ('UPDATE', 'DELETE') then
    v_old_month := date_trunc('month', (to_jsonb(old) ->> v_date_field)::date)::date;
    if exists (select 1 from month_locks where month = v_old_month) then
      raise exception 'month_locked: % is locked', v_old_month;
    end if;
  end if;
  if tg_op in ('INSERT', 'UPDATE') then
    v_new_month := date_trunc('month', (to_jsonb(new) ->> v_date_field)::date)::date;
    if exists (select 1 from month_locks where month = v_new_month) then
      raise exception 'month_locked: % is locked', v_new_month;
    end if;
    return new;
  end if;
  return old;
end $$;

revoke all on function public.guard_month_lock() from public, anon, authenticated;

-- Reuse 0048's generic guard_entry_agent_immutable() (checks
-- `new.agent_id is distinct from old.agent_id`, so pre-existing NULL rows
-- stay untouched when agent_id remains NULL, while any change — including
-- detaching to NULL — is rejected).
drop trigger if exists payments_agent_immutable on public.agent_payments;
create trigger payments_agent_immutable
  before update on public.agent_payments
  for each row execute function public.guard_entry_agent_immutable();

drop trigger if exists inventory_agent_immutable on public.inventory_movements;
create trigger inventory_agent_immutable
  before update on public.inventory_movements
  for each row execute function public.guard_entry_agent_immutable();

-- =========================================================================
-- Item 2 (M1) + Item 3 (M6): daily_entries write guard
--   - Reject INSERT with agent_id IS NULL.
--   - On UPDATE, reject changes to unit_price, entry_date, or created_at
--     (edit_daily_entry() and UI change_reason stamp never modify them).
--   - Preserve all 0049 bottle-only, deposit_limit, and credit_limit rules.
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
  v_due         bigint;
  v_old_due     bigint := 0;
begin
  -- Row invariant (0049): a visit must record either delivered bottles or
  -- returned empties (both zero is invalid).
  if coalesce(new.delivered_qty, 0) <= 0 and coalesce(new.returned_qty, 0) <= 0 then
    raise exception 'invalid_entry_qty: delivered_qty or returned_qty must be positive'
      using errcode = 'P0001';
  end if;

  -- UPDATE immutability guards (0049 entry type + 0051 money/date columns).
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
  end if;

  -- Bottle-only rows must never carry money.
  if new.delivered_qty = 0 then
    new.amount := 0;
    if coalesce(new.amount_collected, 0) <> 0 then
      raise exception 'bottle_only_no_cash: bottle-only entries cannot carry cash'
        using errcode = 'P0001';
    end if;
  end if;

  -- Item 3 (M6): new entries must always reference an agent. Pre-existing
  -- historical NULL rows (if any) keep working on unrelated UPDATEs without
  -- tripping agent lookup.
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

  if tg_op = 'INSERT' then
    new.unit_price := v_agent.default_unit_price;
  end if;
  new.amount := new.delivered_qty::bigint * new.unit_price;

  -- Bottle-only returns only decrease held bottles and add zero debt, so
  -- deposit_limit and credit_limit apply strictly to delivery rows.
  if new.delivered_qty > 0 then
    select coalesce(sum(delivered_qty - returned_qty), 0) into v_held
      from daily_entries
      where agent_id = new.agent_id and (tg_op = 'INSERT' or id <> new.id);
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

    if app_role() = 'staff' and v_agent.credit_limit > 0 then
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

-- =========================================================================
-- Item 2 (M4) + Item 3 (M6): agent_payments write & delete guards
--   SECURITY INVOKER so current_user distinguishes direct client writes
--   ('authenticated' / 'anon') from SECURITY DEFINER RPC edit_daily_entry()
--   and PostgreSQL ON DELETE CASCADE RI triggers (both run as table/function
--   owner, never as 'authenticated').
-- =========================================================================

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

drop trigger if exists payments_before_write on public.agent_payments;
create trigger payments_before_write
  before insert or update on public.agent_payments
  for each row execute function public.payments_before_write();

create or replace function public.payments_before_delete() returns trigger
language plpgsql
set search_path = public
as $$
declare
  v_credit_limit bigint;
begin
  -- Direct client DELETE on an entry-linked payment is forbidden.
  -- Both edit_daily_entry() (SECURITY DEFINER) and ON DELETE CASCADE from
  -- daily_entries (RI trigger) execute as the owner role, not authenticated.
  if old.source_entry_id is not null
     and current_user in ('authenticated', 'anon') then
    raise exception 'linked_payment_immutable: entry-linked payments can only be deleted via their delivery entry'
      using errcode = 'P0001';
  end if;

  -- Credit-limit delete guard: a direct non-OM DELETE of a payment must be
  -- rejected if removing it would push agent_outstanding above credit_limit.
  if current_user in ('authenticated', 'anon')
     and not is_owner_manager()
     and old.agent_id is not null then
    select credit_limit into v_credit_limit
      from agents
     where id = old.agent_id;
    if coalesce(v_credit_limit, 0) > 0 then
      if agent_outstanding(old.agent_id) + old.amount > v_credit_limit then
        raise exception 'credit_limit: deleting this payment would push agent debt above the credit limit'
          using errcode = 'P0001';
      end if;
    end if;
  end if;

  return old;
end $$;

revoke all on function public.payments_before_delete() from public, anon, authenticated;

drop trigger if exists payments_before_delete on public.agent_payments;
create trigger payments_before_delete
  before delete on public.agent_payments
  for each row execute function public.payments_before_delete();

-- =========================================================================
-- Item 4 (M3/D2): lock inventory_movements RLS & inventory_totals() to OM
-- =========================================================================

drop policy if exists inventory_select on public.inventory_movements;
create policy inventory_select on public.inventory_movements for select to authenticated
  using (is_owner_manager() or agent_id = app_agent_id());

drop policy if exists inventory_insert on public.inventory_movements;
create policy inventory_insert on public.inventory_movements for insert to authenticated
  with check (is_owner_manager());

drop policy if exists inventory_update on public.inventory_movements;
create policy inventory_update on public.inventory_movements for update to authenticated
  using (is_owner_manager())
  with check (is_owner_manager());

drop policy if exists inventory_delete on public.inventory_movements;
create policy inventory_delete on public.inventory_movements for delete to authenticated
  using (is_owner_manager());

create or replace function public.inventory_totals()
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
begin
  if not public.is_owner_manager() then
    raise exception 'inventory_totals: not allowed'
      using errcode = '42501';
  end if;

  return (
    select jsonb_build_object(
      'produced', coalesce(sum(bottles) filter (where kind = 'produce'), 0),
      'purchased', coalesce(sum(bottles) filter (where kind = 'purchase'), 0),
      'damaged', coalesce(sum(bottles) filter (where kind = 'damage'), 0),
      'adjustments', coalesce(sum(bottles) filter (where kind = 'adjust'), 0)
    )
    from public.inventory_movements
  ) || (
    select jsonb_build_object(
      'outQty', coalesce(sum(delivered_qty), 0),
      'inQty', coalesce(sum(returned_qty), 0)
    )
    from public.daily_entries
  );
end;
$$;

revoke all on function public.inventory_totals() from public, anon;
grant execute on function public.inventory_totals() to authenticated;

-- =========================================================================
-- Item 5 (D1): lock agent_detail_stats(uuid) to OM or own agent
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

  return (
    select jsonb_build_object(
      'held', coalesce(sum(delivered_qty - returned_qty), 0),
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
  );
end;
$$;

revoke all on function public.agent_detail_stats(uuid) from public, anon;
grant execute on function public.agent_detail_stats(uuid) to authenticated;
-- END MIGRATION: 0051_staff_hole_fixes.sql


-- ============================================================
-- BEGIN MIGRATION: 0052_pack2_receiver_deactivated.sql
-- ============================================================
-- 0052_pack2_receiver_deactivated.sql — Pack 2: close remaining staff-account
-- holes in Postgres (design basis: docs/reports/pack2-opinion-2026-11-28.md).
--
--   Item 1 (M5)     — Shared BEFORE INSERT OR UPDATE trigger guard_received_by()
--                     on daily_entries and agent_payments validating non-null
--                     new/changed received_by against active profiles holding
--                     an eligible role (owner/manager/co_owner/staff across
--                     profiles.role + user_roles.role). NULL stays allowed;
--                     Owner stays allowed; edit_daily_entry() aligned to the
--                     same error code and preserves unchanged deactivated-today
--                     receivers during same-day linked-payment rewrites.
--   Item 3 (M5)     — notify_on_entry() & notify_on_payment(): when
--                     received_by <> created_by (both non-null), OM and agent
--                     notifications show BOTH မှတ်တမ်းတင်သူ <typist> ·
--                     လက်ခံသူ <receiver>; same-person / NULL keeps exact
--                     0044/0049 single-name format.
--   Item 4 (D3)     — staff_directory(): requires active profile caller;
--                     is_staff_plus() (incl. dual-role staff+agent) gets full
--                     roster; pure agents see only receivers referenced via
--                     coalesce(received_by, created_by) on their own
--                     daily_entries & agent_payments.
--   Item 6 (D4b)    — Active-profile RLS checks on settings_select,
--                     locks_select, damage_items_select, noti_select/update,
--                     prefs_*, tokens_*. profiles_select intentionally kept
--                     accessible to own inactive row so sign-in can show the
--                     deactivated message.
--   Item 7 (D4c)    — AFTER UPDATE OF active ON public.profiles trigger
--                     sync_profile_active_to_auth(): deactivation sets finite
--                     auth.users.banned_until = '2999-12-31 00:00:00+00' and
--                     deletes auth.sessions; reactivation clears banned_until.
--   Item 8 (L1)     — Drop noti_delete policy; BEFORE UPDATE trigger restricts
--                     client (authenticated/anon) updates on notifications to
--                     read_at only.
--   Item 9 (D5+L2)  — categories_select, expenses_update, expenses_delete
--                     locked to is_owner_manager().
--   Item 10 (M9)    — entries_before_write(): reject INSERT for inactive
--                     agents (active = false) and align credit_limit gate from
--                     app_role() = 'staff' to not is_owner_manager().

-- =========================================================================
-- Item 1 (M5): validate received_by on daily_entries & agent_payments
--              + align edit_daily_entry()
-- =========================================================================

create or replace function public.guard_received_by() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_source_entry_id uuid;
begin
  -- NULL stays allowed everywhere (CloseoutPage, legacy offlineQueue,
  -- fallback coalesce(received_by, created_by)).
  if new.received_by is null then
    return new;
  end if;

  -- On UPDATE, an unchanged receiver is never re-rejected so edits to
  -- quantity/notes remain possible if that receiver was deactivated later.
  if tg_op = 'UPDATE' and new.received_by is not distinct from old.received_by then
    return new;
  end if;

  -- Critical edge case: edit_daily_entry() rewrites linked agent_payments
  -- via DELETE + INSERT when cash changes. If the parent entry's stored
  -- receiver was deactivated midday and is NOT being changed, allow the
  -- rewritten linked payment to keep that same receiver.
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
       and (
         p.role in ('owner', 'manager', 'co_owner', 'staff')
         or exists (
           select 1
             from public.user_roles ur
            where ur.profile_id = p.id
              and ur.role in ('owner', 'manager', 'co_owner', 'staff')
         )
       )
  ) then
    raise exception 'invalid_receiver: receiver must be an active staff, manager, or owner profile'
      using errcode = 'P0001';
  end if;

  return new;
end $$;

revoke all on function public.guard_received_by() from public, anon, authenticated;

drop trigger if exists entries_guard_received_by on public.daily_entries;
create trigger entries_guard_received_by
  before insert or update on public.daily_entries
  for each row execute function public.guard_received_by();

drop trigger if exists payments_guard_received_by on public.agent_payments;
create trigger payments_guard_received_by
  before insert or update on public.agent_payments
  for each row execute function public.guard_received_by();

-- Align edit_daily_entry() (0049) receiver check with guard_received_by():
--   * Changing received_by to an inactive/agent/unknown profile fails with
--     the exact same 'invalid_receiver' error.
--   * Leaving an unchanged receiver (even if deactivated midday) keeps
--     working on both daily_entries UPDATE and linked agent_payments rewrite.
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
  v_base              bigint := 0;
  v_resulting_bal     bigint := 0;
  v_old_debt_sum      bigint := 0;
  v_old_reg_sum       bigint := 0;
  v_old_linked_cnt    integer := 0;
  v_need_rewrite      boolean := false;
begin
  -- Active staff-plus only (owner / manager / co_owner / staff).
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

  -- Rule A (0045): OM may edit any row; staff only their own created_by row.
  if not (is_owner_manager() or v_entry.created_by = v_uid) then
    raise exception 'forbidden: staff may edit only their own entries'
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
  if exists (select 1 from month_locks where month = v_entry_month) then
    raise exception 'month_locked: % is locked', v_entry_month
      using errcode = 'P0001';
  end if;

  if char_length(v_reason) < 2 then
    raise exception 'change_reason_required: change reason must be at least 2 characters'
      using errcode = 'P0001';
  end if;

  -- Preserve NULL received_by when caller omitted p_received_by and the row
  -- stored NULL (so guard_received_by sees an unchanged receiver even if
  -- created_by was deactivated midday); for linked payments use effective
  -- receiver coalesce(v_stored_receiver, v_entry.created_by).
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
       and (
         p.role in ('owner', 'manager', 'co_owner', 'staff')
         or exists (
           select 1
             from public.user_roles ur
            where ur.profile_id = p.id
              and ur.role in ('owner', 'manager', 'co_owner', 'staff')
         )
       )
  ) then
    raise exception 'invalid_receiver: receiver must be an active staff, manager, or owner profile'
      using errcode = 'P0001';
  end if;

  -- Branch by fixed entry type (bottle-only vs delivery).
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

    update daily_entries
       set delivered_qty    = 0,
           returned_qty     = p_returned_qty,
           amount_collected = 0,
           received_by      = v_stored_receiver,
           notes            = nullif(btrim(coalesce(p_notes, '')), ''),
           change_reason    = v_reason
     where id = v_entry.id;

    if v_entry.agent_id is not null then
      v_resulting_bal := agent_outstanding(v_entry.agent_id);
    else
      v_resulting_bal := 0;
    end if;

    return jsonb_build_object(
      'entry_id', v_entry.id,
      'amount', 0::bigint,
      'to_today', 0::bigint,
      'to_old', 0::bigint,
      'advance', 0::bigint,
      'resulting_balance', v_resulting_bal
    );
  end if;

  -- Delivery row validation: type cannot switch to bottle-only.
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

  -- Preserve the row's snapshot unit_price (and never change agent_id).
  v_new_amount := p_delivered_qty::bigint * v_entry.unit_price;

  if v_entry.agent_id is null then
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

    v_outstanding_now := agent_outstanding(v_entry.agent_id);
    -- Mirror editBaseOutstanding + allocateCash (src/lib/cashAllocation.ts).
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
  end if;

  update daily_entries
     set delivered_qty    = p_delivered_qty,
         returned_qty     = p_returned_qty,
         amount_collected = v_to_today,
         received_by      = v_stored_receiver,
         notes            = nullif(btrim(coalesce(p_notes, '')), ''),
         change_reason    = v_reason
   where id = v_entry.id;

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

-- =========================================================================
-- Item 3 (M5 anti-framing): notify_on_entry() & notify_on_payment()
--   When received_by IS DISTINCT FROM created_by (both non-null), show BOTH
--   မှတ်တမ်းတင်သူ <typist> · လက်ခံသူ <receiver> in OM and agent notices.
--   When they are the same person (or received_by IS NULL), keep the exact
--   0044/0049 single-name format.
-- =========================================================================

create or replace function public.notify_on_entry() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_agent_user uuid;
  v_recip      uuid;
  v_credit     bigint;
  v_balance    bigint;
  v_priority   text := 'normal';
  v_title      text := 'ရေပို့ မှတ်တမ်း အသစ်';
  v_receiver   text;
  v_typist     text;
  v_diff_actor boolean := false;
  v_actor_tag  text := '';
  v_body       text;
begin
  select coalesce(nullif(trim(p.display_name), ''), p.username) into v_receiver
    from profiles p
   where p.id = coalesce(new.received_by, new.created_by);

  if new.received_by is not null
     and new.created_by is not null
     and new.received_by <> new.created_by then
    select coalesce(nullif(trim(p.display_name), ''), p.username) into v_typist
      from profiles p
     where p.id = new.created_by;
    if v_typist is not null and v_receiver is not null then
      v_diff_actor := true;
    end if;
  end if;

  if v_diff_actor then
    v_actor_tag := ' · မှတ်တမ်းတင်သူ ' || v_typist || ' · လက်ခံသူ ' || v_receiver;
  elsif v_receiver is not null then
    v_actor_tag := ' · လက်ခံသူ: ' || v_receiver;
  end if;

  -- Bottle-only collection (delivered_qty = 0): dedicated notice naming
  -- returned bottles and receiver, no money, no credit-limit red-flag.
  if new.delivered_qty = 0 then
    for v_recip in select om_recipients(new.created_by) loop
      perform insert_notification(
        v_recip, 'delivery', 'ဗူးခွံပြန်ယူ မှတ်တမ်း',
        coalesce(new.agent_name, '') || ' — ' || new.returned_qty || ' ဗူး ပြန်ယူ'
          || v_actor_tag,
        '/entries', 'normal',
        'bottle_return:' || new.agent_id || ':' || new.entry_date);
    end loop;

    select id into v_agent_user from profiles
     where agent_id = new.agent_id and active and id is distinct from new.created_by
     limit 1;
    if v_agent_user is not null then
      if v_diff_actor then
        v_body := new.entry_date::text || ' — ' || new.returned_qty
          || ' ဗူး ပြန်အပ်ပြီး (မှတ်တမ်းတင်သူ ' || v_typist
          || ' · လက်ခံသူ ' || v_receiver || ')';
      else
        v_body := new.entry_date::text || ' — ' || new.returned_qty || ' ဗူး ပြန်အပ်ပြီး'
          || case when v_receiver is not null
                  then ' (' || v_receiver || ' လက်ခံ)' else '' end;
      end if;
      perform insert_notification(
        v_agent_user, 'receipt', 'ဗူးခွံပြန်အပ် မှတ်တမ်း', v_body,
        '/my', 'normal',
        'bottle_return:' || new.agent_id || ':' || new.entry_date);
    end if;
    return new;
  end if;

  -- Delivery row (delivered_qty > 0).
  select credit_limit into v_credit from agents where id = new.agent_id;
  if coalesce(v_credit, 0) > 0 then
    select coalesce(sum(amount - amount_collected), 0) into v_balance
      from daily_entries where agent_id = new.agent_id;
    v_balance := v_balance - coalesce(
      (select sum(amount) from agent_payments where agent_id = new.agent_id), 0);
    if v_balance > v_credit then
      v_priority := 'high';
      v_title := '⚠ ကြွေးကန့်သတ် ကျော်လွန်နေသော ရေပို့ မှတ်တမ်း';
    end if;
  end if;

  for v_recip in select om_recipients(new.created_by) loop
    perform insert_notification(
      v_recip, 'delivery', v_title,
      coalesce(new.agent_name, '') || ' — ' || new.delivered_qty || ' ဗူး · '
        || to_char(new.amount, 'FM999,999,999') || ' ကျပ်'
        || v_actor_tag,
      '/entries', v_priority,
      'delivery:' || new.agent_id || ':' || new.entry_date);
  end loop;

  select id into v_agent_user from profiles
   where agent_id = new.agent_id and active and id is distinct from new.created_by
   limit 1;
  if v_agent_user is not null then
    if new.amount_collected > 0 and v_diff_actor then
      v_body := new.entry_date::text || ' — ' || new.delivered_qty || ' ဗူး ပို့ပြီး · ပေးချေငွေ '
        || to_char(new.amount_collected, 'FM999,999,999') || ' ကျပ် (မှတ်တမ်းတင်သူ '
        || v_typist || ' · လက်ခံသူ ' || v_receiver || ') · ကြွေး '
        || to_char(greatest(new.amount - new.amount_collected, 0), 'FM999,999,999') || ' ကျပ်';
    elsif new.amount_collected > 0 and v_receiver is not null then
      v_body := new.entry_date::text || ' — ' || new.delivered_qty || ' ဗူး ပို့ပြီး · ပေးချေငွေ '
        || to_char(new.amount_collected, 'FM999,999,999') || ' ကျပ်ကို ' || v_receiver
        || ' လက်ခံပြီး မှတ်တမ်းတင်ပြီးပါပြီ · ကြွေး '
        || to_char(greatest(new.amount - new.amount_collected, 0), 'FM999,999,999') || ' ကျပ်';
    else
      v_body := new.entry_date::text || ' — ' || new.delivered_qty || ' ဗူး ပို့ပြီး · ငွေလက်ခံ '
        || to_char(new.amount_collected, 'FM999,999,999') || ' ကျပ် · ကြွေး '
        || to_char(greatest(new.amount - new.amount_collected, 0), 'FM999,999,999') || ' ကျပ်';
    end if;
    perform insert_notification(
      v_agent_user, 'receipt', 'ရေပို့ မှတ်တမ်း', v_body,
      '/my', 'normal',
      'delivery:' || new.agent_id || ':' || new.entry_date);
  end if;
  return new;
end $$;

revoke all on function public.notify_on_entry() from public, anon, authenticated;

create or replace function public.notify_on_payment() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_agent_user uuid;
  v_recip      uuid;
  v_receiver   text;
  v_typist     text;
  v_diff_actor boolean := false;
  v_actor_tag  text := '';
  v_body       text;
begin
  select coalesce(nullif(trim(p.display_name), ''), p.username) into v_receiver
    from profiles p
   where p.id = coalesce(new.received_by, new.created_by);

  if new.received_by is not null
     and new.created_by is not null
     and new.received_by <> new.created_by then
    select coalesce(nullif(trim(p.display_name), ''), p.username) into v_typist
      from profiles p
     where p.id = new.created_by;
    if v_typist is not null and v_receiver is not null then
      v_diff_actor := true;
    end if;
  end if;

  if v_diff_actor then
    v_actor_tag := ' · မှတ်တမ်းတင်သူ ' || v_typist || ' · လက်ခံသူ ' || v_receiver;
  elsif v_receiver is not null then
    v_actor_tag := ' · လက်ခံသူ: ' || v_receiver;
  end if;

  for v_recip in select om_recipients(new.created_by) loop
    perform insert_notification(
      v_recip, 'collection', 'ငွေ ကောက်ခံမှု',
      coalesce(new.agent_name, '') || ' — ' || to_char(new.amount, 'FM999,999,999') || ' ကျပ် ရရှိ'
        || v_actor_tag,
      '/payments', 'normal', 'collection:' || new.agent_id || ':' || new.payment_date);
  end loop;

  select id into v_agent_user from profiles
   where agent_id = new.agent_id and active and id is distinct from new.created_by
   limit 1;
  if v_agent_user is not null then
    if v_diff_actor then
      v_body := 'ပေးချေငွေ ' || to_char(new.amount, 'FM999,999,999')
        || ' ကျပ် · မှတ်တမ်းတင်သူ ' || v_typist || ' · လက်ခံသူ ' || v_receiver;
    elsif v_receiver is not null then
      v_body := 'ပေးချေငွေ ' || to_char(new.amount, 'FM999,999,999') || ' ကျပ်ကို '
        || v_receiver || ' လက်ခံပြီး မှတ်တမ်းတင်ပြီးပါပြီ';
    else
      v_body := to_char(new.amount, 'FM999,999,999') || ' ကျပ် လက်ခံရရှိပါတယ်';
    end if;
    perform insert_notification(
      v_agent_user, 'receipt', 'ငွေ ပေးချေမှု မှတ်တမ်း', v_body,
      '/my', 'normal', 'collection:' || new.agent_id || ':' || new.payment_date);
  end if;
  return new;
end $$;

revoke all on function public.notify_on_payment() from public, anon, authenticated;

-- =========================================================================
-- Item 4 (D3): gate staff_directory()
--   - Caller must be an active profile (42501 otherwise).
--   - is_staff_plus() (incl. dual-role staff+agent) gets full roster.
--   - Pure agents see only receivers referenced via coalesce(received_by,
--     created_by) across their own daily_entries & agent_payments.
-- =========================================================================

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
     where exists (
             select 1
               from (select p.role as r
                     union all
                     select ur.role from public.user_roles ur where ur.profile_id = p.id) roles
              where roles.r in ('owner', 'manager', 'co_owner', 'staff')
           )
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
   where exists (
           select 1
             from (select p.role as r
                   union all
                   select ur.role from public.user_roles ur where ur.profile_id = p.id) roles
            where roles.r in ('owner', 'manager', 'co_owner', 'staff')
         )
   order by p.active desc, 2;
end $$;

revoke all on function public.staff_directory() from public, anon;
grant execute on function public.staff_directory() to authenticated;

-- =========================================================================
-- Item 6 (D4b) + Item 8 (L1): RLS active checks + lock notifications
--   NOTE: profiles_select is intentionally NOT gated on active so signIn()
--   can read active = false and show the disabled-account message.
-- =========================================================================

drop policy if exists settings_select on public.app_settings;
create policy settings_select on public.app_settings for select to authenticated
  using (exists (select 1 from public.profiles p where p.id = auth.uid() and p.active));

drop policy if exists locks_select on public.month_locks;
create policy locks_select on public.month_locks for select to authenticated
  using (exists (select 1 from public.profiles p where p.id = auth.uid() and p.active));

drop policy if exists damage_items_select on public.damage_items;
create policy damage_items_select on public.damage_items for select to authenticated
  using (
    is_owner_manager()
    or (active and exists (select 1 from public.profiles p where p.id = auth.uid() and p.active))
  );

drop policy if exists noti_select on public.notifications;
create policy noti_select on public.notifications for select to authenticated
  using (
    user_id = auth.uid()
    and exists (select 1 from public.profiles p where p.id = auth.uid() and p.active)
  );

drop policy if exists noti_update on public.notifications;
create policy noti_update on public.notifications for update to authenticated
  using (
    user_id = auth.uid()
    and exists (select 1 from public.profiles p where p.id = auth.uid() and p.active)
  )
  with check (
    user_id = auth.uid()
    and exists (select 1 from public.profiles p where p.id = auth.uid() and p.active)
  );

-- Item 8 (L1): drop noti_delete completely (the app never deletes notifications).
drop policy if exists noti_delete on public.notifications;

-- Item 8 (L1): client (authenticated/anon) updates on notifications may
-- change read_at ONLY; any other column change raises. SECURITY INVOKER so
-- current_user distinguishes client updates from SECURITY DEFINER code.
create or replace function public.guard_notification_update() returns trigger
language plpgsql
set search_path = public
as $$
begin
  if current_user in ('authenticated', 'anon') then
    if (to_jsonb(new) - 'read_at') is distinct from (to_jsonb(old) - 'read_at') then
      raise exception 'notification_read_at_only: only read_at may be updated on notifications'
        using errcode = 'P0001';
    end if;
  end if;
  return new;
end $$;

revoke all on function public.guard_notification_update() from public, anon, authenticated;

drop trigger if exists notifications_read_at_only on public.notifications;
create trigger notifications_read_at_only
  before update on public.notifications
  for each row execute function public.guard_notification_update();

drop policy if exists prefs_select on public.notify_prefs;
create policy prefs_select on public.notify_prefs for select to authenticated
  using (
    user_id = auth.uid()
    and exists (select 1 from public.profiles p where p.id = auth.uid() and p.active)
  );

drop policy if exists prefs_write on public.notify_prefs;
create policy prefs_write on public.notify_prefs for insert to authenticated
  with check (
    user_id = auth.uid()
    and exists (select 1 from public.profiles p where p.id = auth.uid() and p.active)
  );

drop policy if exists prefs_update on public.notify_prefs;
create policy prefs_update on public.notify_prefs for update to authenticated
  using (
    user_id = auth.uid()
    and exists (select 1 from public.profiles p where p.id = auth.uid() and p.active)
  )
  with check (
    user_id = auth.uid()
    and exists (select 1 from public.profiles p where p.id = auth.uid() and p.active)
  );

drop policy if exists tokens_select on public.push_tokens;
create policy tokens_select on public.push_tokens for select to authenticated
  using (
    is_owner_manager()
    or (profile_id = auth.uid()
        and exists (select 1 from public.profiles p where p.id = auth.uid() and p.active))
  );

drop policy if exists tokens_insert on public.push_tokens;
create policy tokens_insert on public.push_tokens for insert to authenticated
  with check (
    profile_id = auth.uid()
    and exists (select 1 from public.profiles p where p.id = auth.uid() and p.active)
  );

drop policy if exists tokens_update on public.push_tokens;
create policy tokens_update on public.push_tokens for update to authenticated
  using (
    profile_id = auth.uid()
    and exists (select 1 from public.profiles p where p.id = auth.uid() and p.active)
  )
  with check (
    profile_id = auth.uid()
    and exists (select 1 from public.profiles p where p.id = auth.uid() and p.active)
  );

drop policy if exists tokens_delete on public.push_tokens;
create policy tokens_delete on public.push_tokens for delete to authenticated
  using (
    profile_id = auth.uid()
    and exists (select 1 from public.profiles p where p.id = auth.uid() and p.active)
  );

-- =========================================================================
-- Item 7 (D4c): sync profiles.active -> auth.users.banned_until + auth.sessions
--   Finite far-future timestamp (never 'infinity' — GoTrue cannot scan it).
-- =========================================================================

create or replace function public.sync_profile_active_to_auth() returns trigger
language plpgsql
security definer
set search_path = public, auth
as $$
begin
  if new.active is not distinct from old.active then
    return new;
  end if;

  if not new.active then
    update auth.users
       set banned_until = timestamptz '2999-12-31 00:00:00+00',
           updated_at   = now()
     where id = new.id;
    delete from auth.sessions
     where user_id = new.id;
  else
    update auth.users
       set banned_until = null,
           updated_at   = now()
     where id = new.id;
  end if;

  return new;
end $$;

revoke all on function public.sync_profile_active_to_auth() from public, anon, authenticated;

drop trigger if exists profiles_sync_auth_ban on public.profiles;
create trigger profiles_sync_auth_ban
  after update of active on public.profiles
  for each row execute function public.sync_profile_active_to_auth();

-- =========================================================================
-- Item 9 (D5 + L2): lock expense_categories SELECT & expenses UPDATE/DELETE
--                   to is_owner_manager()
-- =========================================================================

drop policy if exists categories_select on public.expense_categories;
create policy categories_select on public.expense_categories for select to authenticated
  using (is_owner_manager());

drop policy if exists expenses_update on public.expenses;
create policy expenses_update on public.expenses for update to authenticated
  using (is_owner_manager())
  with check (is_owner_manager());

drop policy if exists expenses_delete on public.expenses;
create policy expenses_delete on public.expenses for delete to authenticated
  using (is_owner_manager());

-- =========================================================================
-- Item 10 (M9): entries_before_write() consistency
--   - Reject INSERT for inactive agents (agents.active = false).
--   - Align credit_limit gate from app_role() = 'staff' to
--     not is_owner_manager() (matching payments_before_write/delete in 0051).
--   - Preserve all 0049/0051 invariants otherwise.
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
  v_due         bigint;
  v_old_due     bigint := 0;
begin
  -- Row invariant (0049): a visit must record either delivered bottles or
  -- returned empties (both zero is invalid).
  if coalesce(new.delivered_qty, 0) <= 0 and coalesce(new.returned_qty, 0) <= 0 then
    raise exception 'invalid_entry_qty: delivered_qty or returned_qty must be positive'
      using errcode = 'P0001';
  end if;

  -- UPDATE immutability guards (0049 entry type + 0051 money/date columns).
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
    select coalesce(sum(delivered_qty - returned_qty), 0) into v_held
      from daily_entries
      where agent_id = new.agent_id and (tg_op = 'INSERT' or id <> new.id);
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

    -- Item 10 (M9): use not is_owner_manager() so dual-role agent+staff
    -- accounts cannot bypass credit_limit (matches 0051 payment guards).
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
-- END MIGRATION: 0052_pack2_receiver_deactivated.sql

-- ============================================================
-- BEGIN MIGRATION: 0053_bottle_stock.sql
-- ============================================================
-- 0053_bottle_stock.sql — Bottle Stock system (Hybrid B+: Owner fleet ledger,
-- blind physical counts, canonical agent_held, damage-charge stock link,
-- Owner-only closeout with missing bottles, and damage-charge disputes).
--
-- Implements the closed 2026-11-29 spec:
--   A. fleet_events — Owner-only append-only ledger (signed qty per kind,
--      agent_id per kind, mandatory reason >= 2 chars, trigger-only guard for
--      internal kinds, same-day & month-lock guards, audit_log).
--   B. bottle_counts — OM blind physical counts (server-only counted_at,
--      server-computed expected_at_factory & generated diff, auto-supersede
--      previous open rows, audit_log, no client UPDATE/DELETE).
--   C. Canonical agent_held(p_agent uuid) — single source of truth replacing
--      raw daily_entries reductions across all SQL functions & UI pages.
--   D. bottle_stock_summary() — OM single-row summary (3-day staleness rule,
--      since-count entry flow, paused-agent warning list).
--   E. initialize_bottle_stock() — one-time Owner bootstrap RPC.
--   F. record_bottle_count() — OM blind physical count RPC.
--   G. resolve_bottle_count() — Owner resolution RPC (recount/writeoff/surplus)
--      plus atomic same-day undo trigger on fleet_events DELETE and opening
--      delete protection.
--   H. Damage link (0042 completion) — destroys_bottle on damage_items and
--      snapshotted onto agent_damage_charges, atomic fleet_events insert &
--      cascade delete, closed/archived/qty>held guards, item_id NOT NULL,
--      per-charge notification tag ('damage:' || new.id).
--   I. finalize_closeout() — Owner-only when missing_bottles > 0, writes
--      closeout_missing to fleet_events so fleet & with_agents both drop once.
--   J. inventory_totals() retained for compat while InventoryPage moves to
--      bottle_stock_summary(); inventory_movements left intact for later drop.
--   M. disputes_kind_check extended with 'damage'.

-- =========================================================================
-- Part M: Extend disputes_kind_check to allow 'damage'
-- =========================================================================

alter table public.disputes drop constraint if exists disputes_kind_check;
alter table public.disputes add constraint disputes_kind_check
  check (kind in ('entry', 'payment', 'damage'));

-- =========================================================================
-- Part H (schema): destroys_bottle on damage_items & agent_damage_charges,
-- and enforce agent_damage_charges.item_id NOT NULL
-- =========================================================================

alter table public.damage_items
  add column if not exists destroys_bottle boolean not null default false;

alter table public.agent_damage_charges
  add column if not exists destroys_bottle boolean not null default false;

alter table public.agent_damage_charges
  alter column item_id set not null;

-- =========================================================================
-- Part B (schema): bottle_counts — blind physical counts
-- =========================================================================

create table if not exists public.bottle_counts (
  id                  uuid primary key default gen_random_uuid(),
  counted_at          timestamptz not null default now(),
  filled_count        integer not null check (filled_count >= 0),
  empty_count         integer not null check (empty_count >= 0),
  expected_at_factory integer not null default 0,
  diff                integer generated always as ((filled_count + empty_count) - expected_at_factory) stored,
  status              text not null default 'open'
                      check (status in ('matched', 'open', 'resolved_recount', 'resolved_writeoff', 'superseded')),
  resolved_by         uuid references public.profiles (id),
  resolved_at         timestamptz,
  resolution_note     text,
  created_by          uuid references public.profiles (id),
  created_at          timestamptz not null default now()
);

create index if not exists bottle_counts_counted_at_idx
  on public.bottle_counts (counted_at desc, id desc);

alter table public.bottle_counts enable row level security;

drop policy if exists bottle_counts_select on public.bottle_counts;
create policy bottle_counts_select on public.bottle_counts
  for select to authenticated
  using (public.is_owner_manager());

drop policy if exists bottle_counts_insert on public.bottle_counts;
create policy bottle_counts_insert on public.bottle_counts
  for insert to authenticated
  with check (public.is_owner_manager());

-- No UPDATE or DELETE policies for clients: status changes happen strictly
-- via resolve_bottle_count() and system triggers.

-- =========================================================================
-- Part A (schema): fleet_events — Owner-only append-only fleet ledger
-- =========================================================================

create table if not exists public.fleet_events (
  id                      uuid primary key default gen_random_uuid(),
  kind                    text not null
                          check (kind in (
                            'opening',
                            'purchase',
                            'factory_loss',
                            'agent_damage_loss',
                            'agent_loss_waived',
                            'closeout_missing',
                            'count_writeoff',
                            'count_surplus'
                          )),
  qty                     integer not null,
  agent_id                uuid references public.agents (id),
  source_damage_charge_id uuid unique references public.agent_damage_charges (id) on delete cascade,
  source_count_id         uuid unique references public.bottle_counts (id),
  reason                  text not null check (char_length(btrim(reason)) >= 2),
  event_date              date not null default (now() at time zone 'Asia/Yangon')::date,
  created_by              uuid references public.profiles (id),
  created_at              timestamptz not null default now(),
  constraint fleet_events_qty_sign_check check (
    (kind in ('opening', 'purchase', 'count_surplus') and qty > 0)
    or
    (kind in ('factory_loss', 'agent_damage_loss', 'agent_loss_waived', 'closeout_missing', 'count_writeoff') and qty < 0)
  ),
  constraint fleet_events_agent_id_check check (
    (kind in ('agent_damage_loss', 'agent_loss_waived', 'closeout_missing') and agent_id is not null)
    or
    (kind in ('opening', 'purchase', 'factory_loss', 'count_writeoff', 'count_surplus') and agent_id is null)
  )
);

create unique index if not exists fleet_events_one_opening
  on public.fleet_events (kind)
  where kind = 'opening';

create index if not exists fleet_events_date_idx
  on public.fleet_events (event_date desc, created_at desc);

create index if not exists fleet_events_agent_idx
  on public.fleet_events (agent_id)
  where agent_id is not null;

alter table public.fleet_events enable row level security;

drop policy if exists fleet_events_select on public.fleet_events;
create policy fleet_events_select on public.fleet_events
  for select to authenticated
  using (public.is_owner_manager());

drop policy if exists fleet_events_insert on public.fleet_events;
create policy fleet_events_insert on public.fleet_events
  for insert to authenticated
  with check (public.app_role() = 'owner');

-- No UPDATE policy: append-only ledger.

drop policy if exists fleet_events_delete on public.fleet_events;
create policy fleet_events_delete on public.fleet_events
  for delete to authenticated
  using (public.app_role() = 'owner');

-- =========================================================================
-- Part C: Canonical agent_held(p_agent uuid)
--   Single source of truth for bottles currently held by an agent:
--     SUM(daily_entries.delivered_qty - returned_qty)
--     - SUM(agent_damage_charges.qty WHERE destroys_bottle)
--     - SUM(agent_settlements.returned_bottles + missing_bottles)
--     - SUM(-fleet_events.qty WHERE kind = 'agent_loss_waived')
--   STABLE, SECURITY INVOKER (not SECURITY DEFINER); granted to authenticated.
-- =========================================================================

create or replace function public.agent_held(p_agent uuid)
returns integer
language sql
stable
set search_path = public
as $$
  select (
    coalesce((
      select sum(e.delivered_qty - e.returned_qty)
      from public.daily_entries e
      where e.agent_id = p_agent
    ), 0)
    - coalesce((
      select sum(dc.qty)
      from public.agent_damage_charges dc
      where dc.agent_id = p_agent
        and dc.destroys_bottle
    ), 0)
    - coalesce((
      select sum(s.returned_bottles + s.missing_bottles)
      from public.agent_settlements s
      where s.agent_id = p_agent
    ), 0)
    - coalesce((
      select sum(-fe.qty)
      from public.fleet_events fe
      where fe.agent_id = p_agent
        and fe.kind = 'agent_loss_waived'
    ), 0)
  )::integer;
$$;

revoke all on function public.agent_held(uuid) from public, anon;
grant execute on function public.agent_held(uuid) to authenticated;

-- =========================================================================
-- Part A & G (triggers): fleet_events guards, attribution, same-day,
-- month-lock, atomic count-resolution undo, and audit_log
-- =========================================================================

-- SECURITY INVOKER so current_user distinguishes direct client writes
-- ('authenticated'/'anon') from trusted SECURITY DEFINER triggers/RPCs.
create or replace function public.fleet_events_before_insert() returns trigger
language plpgsql
set search_path = public
as $$
declare
  v_flag text := coalesce(current_setting('wf.fleet_internal_write', true), '');
  v_agent public.agents%rowtype;
begin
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

-- SECURITY INVOKER so FK ON DELETE CASCADE from agent_damage_charges (runs as
-- table owner) passes while direct client DELETE of linked rows is rejected.
create or replace function public.fleet_events_before_delete() returns trigger
language plpgsql
set search_path = public
as $$
begin
  if old.kind = 'opening'
     and exists (select 1 from public.fleet_events where id <> old.id) then
    raise exception 'opening_delete_blocked: cannot delete opening once other fleet events exist'
      using errcode = 'P0001';
  end if;

  if old.source_damage_charge_id is not null
     and current_user in ('authenticated', 'anon') then
    raise exception 'fleet_damage_cascade_only: delete the source damage charge to reverse this fleet event'
      using errcode = 'P0001';
  end if;

  if old.kind = 'closeout_missing'
     and current_user in ('authenticated', 'anon') then
    raise exception 'fleet_closeout_immutable: closeout_missing events cannot be deleted'
      using errcode = 'P0001';
  end if;

  return old;
end $$;

revoke all on function public.fleet_events_before_delete() from public, anon, authenticated;

-- Atomic undo: deleting a same-day count_writeoff or count_surplus reopens
-- its source bottle_counts row (resolved_* cleared).
create or replace function public.fleet_events_after_delete() returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if old.kind in ('count_writeoff', 'count_surplus')
     and old.source_count_id is not null then
    update public.bottle_counts
       set status = 'open',
           resolved_by = null,
           resolved_at = null,
           resolution_note = null
     where id = old.source_count_id
       and status = 'resolved_writeoff';
  end if;
  return old;
end $$;

revoke all on function public.fleet_events_after_delete() from public, anon, authenticated;

drop trigger if exists fleet_events_before_insert_trg on public.fleet_events;
create trigger fleet_events_before_insert_trg
  before insert on public.fleet_events
  for each row execute function public.fleet_events_before_insert();

drop trigger if exists fleet_events_attribution on public.fleet_events;
create trigger fleet_events_attribution
  before insert on public.fleet_events
  for each row execute function public.force_insert_attribution();

drop trigger if exists fleet_events_before_delete_trg on public.fleet_events;
create trigger fleet_events_before_delete_trg
  before delete on public.fleet_events
  for each row execute function public.fleet_events_before_delete();

drop trigger if exists fleet_events_same_day on public.fleet_events;
create trigger fleet_events_same_day
  before update or delete on public.fleet_events
  for each row execute function public.guard_same_day_edit();

drop trigger if exists fleet_events_month_lock on public.fleet_events;
create trigger fleet_events_month_lock
  before insert or update or delete on public.fleet_events
  for each row execute function public.guard_month_lock('event_date');

drop trigger if exists fleet_events_after_delete_trg on public.fleet_events;
create trigger fleet_events_after_delete_trg
  after delete on public.fleet_events
  for each row execute function public.fleet_events_after_delete();

drop trigger if exists fleet_events_audit on public.fleet_events;
create trigger fleet_events_audit
  after insert or update or delete on public.fleet_events
  for each row execute function public.audit_row_change();

-- =========================================================================
-- Part B (triggers): bottle_counts server-only timestamp, server-computed
-- expected_at_factory, status, auto-supersede previous open rows, audit
-- =========================================================================

create or replace function public.bottle_counts_before_insert() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_fleet       integer;
  v_with_agents integer;
  v_expected    integer;
begin
  -- Server-only timestamp: no client (not even owner) may backdate a count.
  new.counted_at := now();
  new.created_at := now();

  -- Compute expected_at_factory strictly server-side from live stock math.
  select coalesce(sum(qty), 0)::integer into v_fleet from public.fleet_events;
  select coalesce(sum(public.agent_held(a.id)), 0)::integer into v_with_agents from public.agents a;
  v_expected := v_fleet - v_with_agents;

  new.expected_at_factory := v_expected;

  if (new.filled_count + new.empty_count) = v_expected then
    new.status := 'matched';
  else
    new.status := 'open';
  end if;

  new.resolved_by := null;
  new.resolved_at := null;
  new.resolution_note := null;

  -- Guardrail: supersede any older open discrepancy so a shortage can never
  -- be written off twice from stale counts.
  update public.bottle_counts
     set status = 'superseded'
   where status = 'open';

  return new;
end $$;

revoke all on function public.bottle_counts_before_insert() from public, anon, authenticated;

drop trigger if exists bottle_counts_before_insert_trg on public.bottle_counts;
create trigger bottle_counts_before_insert_trg
  before insert on public.bottle_counts
  for each row execute function public.bottle_counts_before_insert();

drop trigger if exists bottle_counts_attribution on public.bottle_counts;
create trigger bottle_counts_attribution
  before insert on public.bottle_counts
  for each row execute function public.force_insert_attribution();

drop trigger if exists bottle_counts_audit on public.bottle_counts;
create trigger bottle_counts_audit
  after insert or update or delete on public.bottle_counts
  for each row execute function public.audit_row_change();

-- =========================================================================
-- Part H (triggers): damage_charge_snapshot(), atomic fleet_events link,
-- closed/archived/qty>held guards, and per-charge notification tag
-- =========================================================================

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

create or replace function public.damage_charge_after_insert() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_reason text;
begin
  if new.destroys_bottle then
    v_reason := btrim(coalesce(new.item_name, ''));
    if char_length(v_reason) < 2 then
      v_reason := 'ဗူးပျက်စီး (' || v_reason || ')';
    end if;
    if nullif(btrim(coalesce(new.note, '')), '') is not null then
      v_reason := v_reason || ' — ' || btrim(new.note);
    end if;

    perform set_config('wf.fleet_internal_write', 'damage_charge', true);
    insert into public.fleet_events (
      kind, qty, agent_id, source_damage_charge_id, reason, event_date
    ) values (
      'agent_damage_loss', -new.qty, new.agent_id, new.id, v_reason, new.charge_date
    );
    perform set_config('wf.fleet_internal_write', '', true);
  end if;

  return new;
end $$;

revoke all on function public.damage_charge_after_insert() from public, anon, authenticated;

drop trigger if exists damage_charges_fleet_link on public.agent_damage_charges;
create trigger damage_charges_fleet_link
  after insert on public.agent_damage_charges
  for each row execute function public.damage_charge_after_insert();

create or replace function public.damage_charge_before_delete() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_agent public.agents%rowtype;
begin
  select * into v_agent from public.agents where id = old.agent_id;
  if v_agent.id is not null and (v_agent.closed_at is not null or v_agent.archived_at is not null) then
    raise exception 'agent_closed: cannot delete damage charge for a closed agent'
      using errcode = 'P0001';
  end if;
  return old;
end $$;

revoke all on function public.damage_charge_before_delete() from public, anon, authenticated;

drop trigger if exists damage_charges_before_delete_trg on public.agent_damage_charges;
create trigger damage_charges_before_delete_trg
  before delete on public.agent_damage_charges
  for each row execute function public.damage_charge_before_delete();

-- Fix notification tag collision (0042:130): per-charge unique tag so two
-- charges for the same agent on the same day both notify.
create or replace function public.notify_on_damage_charge() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_agent_user uuid;
begin
  select id into v_agent_user from public.profiles
   where agent_id = new.agent_id and active and id is distinct from new.created_by
   limit 1;
  if v_agent_user is not null then
    perform public.insert_notification(
      v_agent_user, 'receipt', 'ပျက်စီးမှု စရိတ် မှတ်တမ်း',
      'ပျက်စီးမှု စရိတ် ' || to_char(new.total, 'FM999,999,999')
        || ' ကျပ် မှတ်တမ်းတင်ထားပါတယ် — ' || new.item_name || ' × ' || new.qty,
      '/my', 'normal', 'damage:' || new.id);
  end if;
  return new;
end $$;

revoke all on function public.notify_on_damage_charge() from public, anon, authenticated;

-- =========================================================================
-- Part D, E, F, G: Bottle Stock RPCs
-- =========================================================================

create or replace function public.bottle_stock_summary()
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
stable
security definer
set search_path = public
as $$
declare
  v_init         boolean;
  v_fleet        integer;
  v_with_agents  integer;
  v_last         public.bottle_counts%rowtype;
  v_has_last     boolean := false;
  v_open         public.bottle_counts%rowtype;
  v_has_open     boolean := false;
  v_since_del    integer := 0;
  v_since_ret    integer := 0;
  v_paused       jsonb;
begin
  if not public.is_owner_manager() then
    raise exception 'bottle_stock_summary: not allowed'
      using errcode = '42501';
  end if;

  select exists (select 1 from public.fleet_events where kind = 'opening') into v_init;
  select coalesce(sum(fe.qty), 0)::integer into v_fleet from public.fleet_events fe;
  select coalesce(sum(public.agent_held(a.id)), 0)::integer into v_with_agents from public.agents a;

  select * into v_last
    from public.bottle_counts
   order by counted_at desc, id desc
   limit 1;
  v_has_last := found;

  select * into v_open
    from public.bottle_counts
   where status = 'open'
   order by counted_at desc, id desc
   limit 1;
  v_has_open := found;

  if v_has_last then
    select coalesce(sum(e.delivered_qty), 0)::integer,
           coalesce(sum(e.returned_qty), 0)::integer
      into v_since_del, v_since_ret
      from public.daily_entries e
     where e.agent_id is not null
       and e.created_at > v_last.counted_at;
  end if;

  select coalesce(
           jsonb_agg(
             jsonb_build_object('id', p.id, 'name', p.name, 'held', p.held)
             order by p.held desc, p.name
           ),
           '[]'::jsonb
         )
    into v_paused
    from (
      select a.id, a.name, public.agent_held(a.id) as held
        from public.agents a
       where not a.active
         and a.closed_at is null
         and public.agent_held(a.id) > 0
    ) p;

  return query
  select
    v_init,
    v_fleet,
    v_with_agents,
    (v_fleet - v_with_agents)::integer,
    case when v_has_last then v_last.id else null end,
    case when v_has_last then v_last.filled_count else null end,
    case when v_has_last then v_last.empty_count else null end,
    case when v_has_last then v_last.counted_at else null end,
    case when v_has_last then v_last.status else null end,
    case when v_has_last then v_last.diff else null end,
    v_has_open,
    case when v_has_open then v_open.id else null end,
    case when v_has_open then v_open.diff else null end,
    (not v_has_last) or (v_last.counted_at < now() - interval '3 days'),
    v_since_del,
    v_since_ret,
    v_paused;
end $$;

revoke all on function public.bottle_stock_summary() from public, anon;
grant execute on function public.bottle_stock_summary() to authenticated;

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
  if public.app_role() <> 'owner' then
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

create or replace function public.record_bottle_count(
  p_filled integer,
  p_empty  integer
)
returns public.bottle_counts
language plpgsql
security definer
set search_path = public
as $$
declare
  v_row public.bottle_counts%rowtype;
begin
  if not public.is_owner_manager() then
    raise exception 'record_bottle_count: owner_manager_only'
      using errcode = '42501';
  end if;

  if p_filled is null or p_filled < 0 or p_empty is null or p_empty < 0 then
    raise exception 'invalid_count: filled and empty counts must be >= 0'
      using errcode = 'P0001';
  end if;

  if not exists (select 1 from public.fleet_events where kind = 'opening') then
    raise exception 'stock_not_initialized: initialize bottle stock first'
      using errcode = 'P0001';
  end if;

  insert into public.bottle_counts (filled_count, empty_count)
  values (p_filled, p_empty)
  returning * into v_row;

  return v_row;
end $$;

revoke all on function public.record_bottle_count(integer, integer) from public, anon;
grant execute on function public.record_bottle_count(integer, integer) to authenticated;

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
  if public.app_role() <> 'owner' then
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

-- =========================================================================
-- Part C & I & J: Replace ALL duplicate agent_held computations across DB
--   1. agent_held_totals() (replaces 0021)
--   2. agent_detail_stats(uuid) (replaces 0051)
--   3. inventory_totals() (replaces 0051; kept for compat, uses canonical held)
--   4. entries_before_write() (replaces 0052)
--   5. finalize_closeout() (replaces 0031; Owner-only missing > 0 + fleet row)
--   6. run_data_quality_alerts() (replaces 0050; canonical negative-held check)
--   7. data_quality_scan() (replaces 0039; canonical held in sec 6b)
-- =========================================================================

-- 1) agent_held_totals()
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
  return query
  select a.id, public.agent_held(a.id)::bigint
  from public.agents a;
end $$;

revoke all on function public.agent_held_totals() from public, anon;
grant execute on function public.agent_held_totals() to authenticated;

-- 2) agent_detail_stats(uuid)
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
  );
end;
$$;

revoke all on function public.agent_detail_stats(uuid) from public, anon;
grant execute on function public.agent_detail_stats(uuid) to authenticated;

-- 3) inventory_totals() — retained for backward compatibility; InventoryPage
--    now uses bottle_stock_summary().
create or replace function public.inventory_totals()
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
begin
  if not public.is_owner_manager() then
    raise exception 'inventory_totals: not allowed'
      using errcode = '42501';
  end if;

  return (
    select jsonb_build_object(
      'produced', coalesce(sum(bottles) filter (where kind = 'produce'), 0),
      'purchased', coalesce(sum(bottles) filter (where kind = 'purchase'), 0),
      'damaged', coalesce(sum(bottles) filter (where kind = 'damage'), 0),
      'adjustments', coalesce(sum(bottles) filter (where kind = 'adjust'), 0)
    )
    from public.inventory_movements
  ) || (
    select jsonb_build_object(
      'outQty', coalesce(sum(delivered_qty), 0),
      'inQty', coalesce(sum(returned_qty), 0)
    )
    from public.daily_entries
    where agent_id is not null
  ) || jsonb_build_object(
    'withAgents', coalesce((select sum(public.agent_held(a.id)) from public.agents a), 0)
  );
end;
$$;

revoke all on function public.inventory_totals() from public, anon;
grant execute on function public.inventory_totals() to authenticated;

-- 4) entries_before_write() — preserves all 0049/0051/0052 rules and replaces
--    the deposit-cap held sum with canonical agent_held(new.agent_id).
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

  -- UPDATE immutability guards (0049 entry type + 0051 money/date columns).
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

    -- Item 10 (0052 M9): use not is_owner_manager() so dual-role agent+staff
    -- accounts cannot bypass credit_limit (matches 0051 payment guards).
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

-- 5) finalize_closeout() — canonical agent_held(), Owner-only when
--    missing_bottles > 0, and inserts fleet_events(kind='closeout_missing').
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

  -- Settlement math — identical to the old app's settlement.ts.
  v_missing := greatest(v_held - p_returned, 0);

  -- Owner decision (0053): closing with missing bottles permanently reduces
  -- the factory fleet and is therefore Owner-only.
  if v_missing > 0 and app_role() <> 'owner' then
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
    insert into expenses (expense_date, category_id, title, amount, notes, created_by)
    values (
      v_today, v_cat_id,
      v_agent.name || ' — ' || case when v_kind = 'extra_pay'
                                    then 'ဈေးတက်၍ အပိုပြန်ပေး'
                                    else 'ဈေးကျ၍ မူလအပေါင်အပြည့်ပြန်အမ်း' end,
      v_diff,
      'Agent close-out price difference',
      auth.uid()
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

-- 6) run_data_quality_alerts() — negative held check uses canonical agent_held()
create or replace function public.run_data_quality_alerts() returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_today          date := (now() at time zone 'Asia/Yangon')::date;
  v_keys           text[] := '{}';
  v_texts          text[] := '{}';
  v_classes        text[] := '{}';
  v_new_keys       text[] := '{}';
  v_new_texts      text[] := '{}';
  v_new_classes    text[] := '{}';
  v_anom_keys      text[] := '{}';
  v_anom_bodies    text[] := '{}';
  v_sd_keys        text[] := '{}';
  v_sd_tags        text[] := '{}';
  v_sd_bodies      text[] := '{}';
  v_all_keys       text[] := '{}';
  v_last_backup    text;
  v_n              int;
  v_body           text;
  v_recip          uuid;
  i                int;
begin
  -- Existing aggregate checks (0012 / 0015 / 0017).
  select value #>> '{}' into v_last_backup
    from app_settings where key = 'last_backup_at';
  if v_last_backup is null
     or v_last_backup::timestamptz < now() - interval '7 days' then
    v_keys := array_append(v_keys, 'backup_stale');
    v_texts := array_append(v_texts, 'Backup နောက်ကျနေပါသည် (နောက်ဆုံး backup: '
      || coalesce(v_last_backup, 'မရှိသေး') || ')');
    v_classes := array_append(v_classes, 'general');
  end if;

  select count(*) into v_n from disputes
    where status = 'open' and created_at < now() - interval '7 days';
  if v_n > 0 then
    v_keys := array_append(v_keys, 'disputes_open_old');
    v_texts := array_append(v_texts, 'ရက် ၇ ရက်ကျော် ဖွင့်ထားဆဲ အငြင်းပွားမှု ' || v_n || ' ခု ရှိပါသည်');
    v_classes := array_append(v_classes, 'general');
  end if;

  select count(*) into v_n from daily_entries
    where unit_price is not null and amount <> delivered_qty * unit_price;
  if v_n > 0 then
    v_keys := array_append(v_keys, 'amount_mismatch');
    v_texts := array_append(v_texts, 'ပမာဏ မကိုက်ညီသော ရေပို့စာရင်း ' || v_n || ' ခု ရှိပါသည်');
    v_classes := array_append(v_classes, 'general');
  end if;

  -- Collection anomalies (per collector, yesterday + today, Yangon — 0017).
  select coalesce(array_agg(k order by k), '{}'),
         coalesce(array_agg(b order by k), '{}')
    into v_anom_keys, v_anom_bodies
    from (
      select 'collection_anomaly:' || e.collector || ':' || e.d as k,
             case when e.flag = 'a'
                  then e.who || ' သည် ပုံမှန်ထက် ၃ ဆပိုများသော ငွေကို ကောက်ခံခဲ့သည်'
                  else e.who || ' ကောက်ခံသောငွေသည် ယမန်နေ့၏ '
                       || round(e.day_total * 100.0 / e.prev_total)::int
                       || '% ရှိသည်'
             end as b
        from (
          select t.collector, t.d, t.day_total,
                 coalesce((select sum(p2.amount) / 7.0 from agent_payments p2
                            where p2.created_by = t.collector
                              and p2.payment_date >= t.d - 7
                              and p2.payment_date <  t.d), 0) as avg7,
                 coalesce((select sum(p3.amount) from agent_payments p3
                            where p3.created_by = t.collector
                              and p3.payment_date = t.d - 1), 0) as prev_total,
                 coalesce(nullif(pr.display_name, ''), pr.username) as who,
                 case
                   when t.day_total >= 100000
                        and t.day_total >= 3 * coalesce(
                              (select sum(p2.amount) / 7.0 from agent_payments p2
                                where p2.created_by = t.collector
                                  and p2.payment_date >= t.d - 7
                                  and p2.payment_date <  t.d), 0)
                     then 'a'
                   when t.day_total >= 100000
                        and coalesce((select sum(p3.amount) from agent_payments p3
                                       where p3.created_by = t.collector
                                         and p3.payment_date = t.d - 1), 0) > 0
                        and t.day_total >= 1.5 * (select sum(p3.amount) from agent_payments p3
                                                    where p3.created_by = t.collector
                                                      and p3.payment_date = t.d - 1)
                     then 'b'
                 end as flag
            from (
              select p.created_by as collector, p.payment_date as d,
                     sum(p.amount) as day_total
                from agent_payments p
               where p.created_by is not null
                 and p.payment_date in (v_today, v_today - 1)
               group by p.created_by, p.payment_date
            ) t
            join profiles pr on pr.id = t.collector
        ) e
       where e.flag is not null
    ) s;

  -- Same-day anomaly checks (0050 + canonical agent_held in 0053):
  select coalesce(array_agg(k order by k), '{}'),
         coalesce(array_agg(tg order by k), '{}'),
         coalesce(array_agg(b order by k), '{}')
    into v_sd_keys, v_sd_tags, v_sd_bodies
    from (
      -- (a) Duplicate entries within 15 minutes (today / yesterday)
      select 'dup_entry:' || d.id as k,
             'dqdup-' || d.id as tg,
             'ထပ်တူမှတ်တမ်း သံသယ — ' || d.aname
               || ' (' || d.entry_date::text
               || ' · ပို့ ' || d.delivered_qty || ' ဗူး'
               || ' · ပြန် ' || d.returned_qty || ' ဗူး'
               || ' · ' || to_char(d.amount_collected, 'FM999,999,999,999') || ' ကျပ်)' as b
        from (
          select distinct on (e2.id)
                 e2.id,
                 e2.entry_date,
                 e2.delivered_qty,
                 e2.returned_qty,
                 e2.amount_collected,
                 coalesce(e2.agent_name, a.name, '—') as aname
            from daily_entries e2
            join daily_entries e1
              on e1.agent_id = e2.agent_id
             and e1.delivered_qty = e2.delivered_qty
             and e1.returned_qty = e2.returned_qty
             and e1.amount_collected = e2.amount_collected
             and (e1.created_at < e2.created_at
                  or (e1.created_at = e2.created_at and e1.id < e2.id))
             and e2.created_at - e1.created_at <= interval '15 minutes'
            left join agents a on a.id = e2.agent_id
           where e2.agent_id is not null
             and e2.entry_date in (v_today, v_today - 1)
           order by e2.id, e1.created_at desc
        ) d

      union all

      -- (b) Negative held bottles for agents with entries today / yesterday
      select 'neg_held:' || nh.agent_id || ':' || nh.last_date as k,
             'dqheld-' || nh.agent_id || '-' || nh.last_date as tg,
             'ကိုင်ထားဗူး အနုတ်ဖြစ်နေသည် — ' || nh.aname
               || ' (လက်ကျန် ' || nh.held || ' ဗူး)' as b
        from (
          select e.agent_id,
                 coalesce(a.name, max(e.agent_name), '—') as aname,
                 public.agent_held(e.agent_id)::bigint as held,
                 max(e.entry_date) as last_date
            from daily_entries e
            left join agents a on a.id = e.agent_id
           where e.agent_id is not null
           group by e.agent_id, a.name
          having public.agent_held(e.agent_id) < 0
             and max(e.entry_date) in (v_today, v_today - 1)
        ) nh

      union all

      -- (c) Extreme delivered quantity (> 2000 bottles, today / yesterday)
      select 'high_qty:' || e.id as k,
             'dqqty-' || e.id as tg,
             'ပို့သည့်ဗူး အလွန်များနေသည် — ' || coalesce(e.agent_name, a.name, '—')
               || ' (' || e.entry_date::text || ' · '
               || to_char(e.delivered_qty::bigint, 'FM999,999,999') || ' ဗူး)' as b
        from daily_entries e
        left join agents a on a.id = e.agent_id
       where e.delivered_qty > 2000
         and e.entry_date in (v_today, v_today - 1)
    ) sd;

  v_all_keys := v_keys || v_anom_keys || v_sd_keys;

  delete from dq_seen where not (issue_key = any (v_all_keys));

  for i in 1 .. coalesce(array_length(v_anom_keys, 1), 0) loop
    if exists (select 1 from dq_seen where issue_key = v_anom_keys[i]) then
      continue;
    end if;
    insert into dq_seen (issue_key) values (v_anom_keys[i])
    on conflict (issue_key) do nothing;
    for v_recip in select om_recipients(null) loop
      if exists (select 1 from notify_prefs
                  where user_id = v_recip and alert_collection = false) then
        continue;
      end if;
      if exists (select 1 from notifications
                  where user_id = v_recip
                    and tag = 'dqcoll-'
                      || split_part(v_anom_keys[i], ':', 2) || '-'
                      || split_part(v_anom_keys[i], ':', 3)) then
        continue;
      end if;
      perform insert_notification(v_recip, 'data_quality',
        'Data စစ်ဆေးမှု သတိပေးချက်', v_anom_bodies[i], '/data-quality', 'high',
        'dqcoll-' || split_part(v_anom_keys[i], ':', 2) || '-'
          || split_part(v_anom_keys[i], ':', 3));
    end loop;
  end loop;

  for i in 1 .. coalesce(array_length(v_sd_keys, 1), 0) loop
    if exists (select 1 from dq_seen where issue_key = v_sd_keys[i]) then
      continue;
    end if;
    insert into dq_seen (issue_key) values (v_sd_keys[i])
    on conflict (issue_key) do nothing;
    for v_recip in select om_recipients(null) loop
      if exists (select 1 from notifications
                  where user_id = v_recip and tag = v_sd_tags[i]) then
        continue;
      end if;
      perform insert_notification(v_recip, 'data_quality',
        'Data စစ်ဆေးမှု သတိပေးချက်', v_sd_bodies[i], '/data-quality', 'high',
        v_sd_tags[i]);
    end loop;
  end loop;

  for i in 1 .. coalesce(array_length(v_keys, 1), 0) loop
    if not exists (select 1 from dq_seen where issue_key = v_keys[i]) then
      v_new_keys := array_append(v_new_keys, v_keys[i]);
      v_new_texts := array_append(v_new_texts, v_texts[i]);
      v_new_classes := array_append(v_new_classes, v_classes[i]);
    end if;
  end loop;

  if array_length(v_new_keys, 1) is null then
    return;
  end if;

  insert into dq_seen (issue_key)
  select unnest(v_new_keys)
  on conflict (issue_key) do nothing;

  for v_recip in select om_recipients(null) loop
    if exists (select 1 from notifications
               where user_id = v_recip and tag = 'dq-' || v_today) then
      continue;
    end if;
    v_body := null;
    for i in 1 .. coalesce(array_length(v_new_keys, 1), 0) loop
      if v_new_classes[i] = 'old_debt'
         and exists (select 1 from notify_prefs
                      where user_id = v_recip and alert_old_debt = false) then
        continue;
      end if;
      v_body := concat_ws(' ', v_body, v_new_texts[i]);
    end loop;
    if v_body is null then
      continue;
    end if;
    perform insert_notification(v_recip, 'data_quality',
      'Data စစ်ဆေးမှု သတိပေးချက်', v_body, '/data-quality', 'high',
      'dq-' || v_today);
  end loop;
end $$;

revoke all on function public.run_data_quality_alerts() from public, anon, authenticated;

-- 7) data_quality_scan() — replaces 0039 so section 6b (bottles held beyond
--    deposit coverage) uses canonical agent_held(a.id) and does not false-alarm
--    after destroyed bottles are charged/replaced or agents are closed out.
create or replace function public.data_quality_scan() returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_today   date := (now() at time zone 'Asia/Yangon')::date;
  v_bk_json jsonb;
  v_bk      text := null;
  v_result  jsonb;
begin
  if not is_owner_manager() then
    raise exception 'data_quality_scan: owner/manager only'
      using errcode = '42501';
  end if;

  select value into v_bk_json from app_settings where key = 'last_backup_at';
  if v_bk_json is not null and jsonb_typeof(v_bk_json) = 'string' then
    v_bk := v_bk_json #>> '{}';
    if v_bk is not null and left(v_bk, 1) = '"' then
      v_bk := v_bk::jsonb #>> '{}';
    end if;
  end if;

  with
  prof as (
    select p.id, coalesce(nullif(btrim(p.display_name), ''), p.username) as pname
    from profiles p
  ),
  entries_f as (
    select e.*, row_number() over (order by e.created_at, e.id) as frn
    from daily_entries e
  ),
  payments_f as (
    select p.*, row_number() over (order by p.created_at, p.id) as frn
    from agent_payments p
  ),
  writeoffs_f as (
    select w.*, row_number() over (order by w.created_at, w.id) as frn
    from write_offs w
  ),
  deposits_f as (
    select d.*, row_number() over (order by d.created_at, d.id) as frn
    from agent_deposits d
  ),
  payroll_f as (
    select p.*, row_number() over (order by p.created_at, p.id) as frn
    from payroll_runs p
  ),
  expenses_f as (
    select x.*, row_number() over (order by x.created_at, x.id) as frn
    from expenses x
  ),
  disputes_f as (
    select d.*, row_number() over (order by d.created_at, d.id) as frn
    from disputes d
  ),
  ent_sorted as (
    select e.*, row_number() over (order by e.entry_date, e.created_at, e.id) as srn
    from daily_entries e
  ),
  held1 as (
    select s.id, s.agent_id, s.agent_name, s.entry_date, s.created_at, s.srn,
           s.delivered_qty, s.returned_qty,
           sum(s.delivered_qty - s.returned_qty) over (
             partition by s.agent_id
             order by s.entry_date, s.created_at, s.id
             rows between unbounded preceding and current row
           ) as ssum
    from ent_sorted s
    where s.agent_id is not null
  ),
  held2 as (
    select h.*,
           h.ssum - least(0::bigint, min(h.ssum) over (
             partition by h.agent_id
             order by h.entry_date, h.created_at, h.id
             rows between unbounded preceding and current row
           )) as cval
    from held1 h
  ),
  held3 as (
    select h.*,
           lag(h.cval, 1, 0) over (
             partition by h.agent_id
             order by h.entry_date, h.created_at, h.id
           ) + h.delivered_qty - h.returned_qty as hval
    from held2 h
  ),
  agent_first as (
    select e.agent_id, min(e.frn) as ffrn
    from entries_f e
    where e.agent_id is not null
    group by e.agent_id
  ),
  entd as (
    select e.*,
           e.delivered_qty::bigint * e.unit_price - e.amount_collected as d
    from daily_entries e
    where e.agent_id is not null
  ),
  pool as (
    select u.agent_id, sum(u.amount) as pool0
    from (
      select agent_id, amount from agent_payments where agent_id is not null
      union all
      select agent_id, amount from write_offs where agent_id is not null
    ) u
    group by u.agent_id
  ),
  fifo1 as (
    select t.*,
           coalesce(p.pool0, 0) + sum(case when t.d < 0 then -t.d else 0 end)
             over (partition by t.agent_id) as pool1
    from entd t
    left join pool p on p.agent_id = t.agent_id
  ),
  fifo2 as (
    select f.*,
           sum(case when f.d > 0 then f.d else 0 end) over (
             partition by f.agent_id
             order by f.entry_date, f.created_at, f.id
             rows between unbounded preceding and 1 preceding
           ) as cum_before
    from fifo1 f
  ),
  fifo3 as (
    select f.*,
           case when f.d > 0
                then greatest(0::bigint, f.d - greatest(0::bigint, f.pool1 - coalesce(f.cum_before, 0)))
                else 0::bigint end as left_amt
    from fifo2 f
  ),
  aging as (
    select a.agent_id, sum(a.left_amt) as owed
    from fifo3 a
    where a.left_amt > 0
    group by a.agent_id
  ),
  oldest as (
    select distinct on (o.agent_id) o.agent_id, o.entry_date, o.agent_name
    from fifo3 o
    where o.left_amt > 0
    order by o.agent_id, o.entry_date, o.created_at, o.id
  ),
  bal as (
    select u.aid, sum(u.delta) as bal
    from (
      select agent_id as aid, (amount - amount_collected) as delta
      from daily_entries where agent_id is not null
      union all
      select agent_id, -amount from agent_payments where agent_id is not null
      union all
      select agent_id, -amount from write_offs where agent_id is not null
    ) u
    group by u.aid
  ),
  bal_ord as (
    select z.aid, min(z.ordv) as o
    from (
      select agent_id as aid, frn as ordv from entries_f where agent_id is not null
      union all
      select agent_id, 1000000 + frn from payments_f where agent_id is not null
      union all
      select agent_id, 2000000 + frn from writeoffs_f where agent_id is not null
    ) z
    group by z.aid
  ),
  dep_bottles as (
    select d.agent_id, sum(d.bottles)::bigint as db
    from agent_deposits d
    group by d.agent_id
  ),
  canon_held as (
    select a.id as agent_id, public.agent_held(a.id)::bigint as cval
    from agents a
  )
  select jsonb_build_object(
    'issues', coalesce((
      select jsonb_agg(s.iss order by s.rk, s.dt desc, s.sec, s.ord)
      from (
        select b.sec, b.ord, b.dt,
               case b.severity when 'high' then 0 when 'medium' then 1 else 2 end as rk,
               jsonb_build_object(
                 'kind', b.kind, 'severity', b.severity, 'table', b.tbl,
                 'recordId', b.rid, 'date', b.dt, 'name', b.nm,
                 'problem', b.problem, 'suggestion', b.suggestion,
                 'ts', case b.tbl
                   when 'daily_entries' then (select e.created_at from daily_entries e where e.id = b.rid::uuid)
                   when 'agent_payments' then (select p.created_at from agent_payments p where p.id = b.rid::uuid)
                   when 'agent_deposits' then (select d.created_at from agent_deposits d where d.id = b.rid::uuid)
                   when 'expenses' then (select x.created_at from expenses x where x.id = b.rid::uuid)
                   when 'payroll_runs' then (select r.created_at from payroll_runs r where r.id = b.rid::uuid)
                   when 'disputes' then (select q.created_at from disputes q where q.id = b.rid::uuid)
                 end,
                 'by', case b.tbl
                   when 'daily_entries' then (select pr.pname from daily_entries e join prof pr on pr.id = e.created_by where e.id = b.rid::uuid)
                   when 'agent_payments' then (select pr.pname from agent_payments p join prof pr on pr.id = p.created_by where p.id = b.rid::uuid)
                   when 'agent_deposits' then (select pr.pname from agent_deposits d join prof pr on pr.id = d.created_by where d.id = b.rid::uuid)
                   when 'expenses' then (select pr.pname from expenses x join prof pr on pr.id = x.created_by where x.id = b.rid::uuid)
                   when 'payroll_runs' then (select pr.pname from payroll_runs r join prof pr on pr.id = r.created_by where r.id = b.rid::uuid)
                 end
               ) as iss
        from (
          -- sec 0: duplicates
          select 0 as sec, r.frn as ord, 'duplicate' as kind, 'high' as severity,
                 'daily_entries' as tbl, r.id::text as rid,
                 r.entry_date::text as dt,
                 coalesce(r.agent_name, a.name, '—') as nm,
                 'တစ်ရက်တည်းတွင် မှတ်တမ်း ' || d.cnt || ' ခု (ဂဏန်းတူ)' as problem,
                 'ထပ်နေသော မှတ်တမ်းကို ဖျက်ပါ' as suggestion
          from (
            select e.*,
                   row_number() over (
                     partition by e.agent_id, e.entry_date
                     order by e.created_at, e.id
                   ) as grn
            from entries_f e
            where e.agent_id is not null
          ) r
          join (
            select agent_id, entry_date, count(*) as cnt
            from daily_entries
            where agent_id is not null
            group by agent_id, entry_date
            having count(*) >= 2
               and min(delivered_qty) = max(delivered_qty)
               and min(returned_qty) = max(returned_qty)
               and min(amount_collected) = max(amount_collected)
          ) d on d.agent_id = r.agent_id and d.entry_date = r.entry_date
          left join agents a on a.id = r.agent_id
          where r.grn > 1

          union all
          -- sec 1: per-entry checks
          select 1, e.srn * 16 + 1, 'impossible', 'high', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'အနုတ်ဂဏန်း ပါနေသည်',
                 'ဂဏန်းကို 0 သို့မဟုတ် အမှန်ဖြင့် ပြင်ပါ'
          from ent_sorted e
          left join agents a on a.id = e.agent_id
          where e.delivered_qty < 0 or e.returned_qty < 0 or e.amount_collected < 0

          union all
          select 1, e.srn * 16 + 2, 'impossible', 'medium', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'တစ်ရက် ' || to_char(e.delivered_qty::bigint, 'FM999,999,999,999,999') || ' ဗူး ပို့ — အလွန်များသည်',
                 'ဂဏန်း ထပ်ရိုက်မိခြင်း ရှိမရှိ စစ်ပါ'
          from ent_sorted e
          left join agents a on a.id = e.agent_id
          where e.delivered_qty > 2000

          union all
          select 1, e.srn * 16 + 3, 'impossible', 'medium', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'အနာဂတ်ရက်စွဲ',
                 'ရက်စွဲကို မှန်အောင် ပြင်ပါ'
          from ent_sorted e
          left join agents a on a.id = e.agent_id
          where e.entry_date > v_today

          union all
          select 1, e.srn * 16 + 4, 'impossible', 'low', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'ဂဏန်းအားလုံး 0 — အလွတ်မှတ်တမ်း',
                 'မလိုအပ်ပါက ဖျက်ပါ'
          from ent_sorted e
          left join agents a on a.id = e.agent_id
          where e.delivered_qty = 0 and e.returned_qty = 0 and e.amount_collected = 0
            and (e.notes is null or btrim(e.notes) = '')

          union all
          select 1, e.srn * 16 + 5, 'mismatch', 'high', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'ကျသင့်ငွေ မကိုက် — ' || to_char(e.delivered_qty::bigint, 'FM999,999,999,999,999')
                   || ' × ' || to_char(e.unit_price::bigint, 'FM999,999,999,999,999')
                   || ' = ' || to_char(e.delivered_qty::bigint * e.unit_price, 'FM999,999,999,999,999')
                   || ' ဖြစ်ရမည် (မှတ်ထား ' || to_char(e.amount, 'FM999,999,999,999,999') || ')',
                 'မှတ်တမ်းကို စစ်ပြီး ပြင်ပါ'
          from ent_sorted e
          left join agents a on a.id = e.agent_id
          where e.amount <> e.delivered_qty::bigint * e.unit_price

          union all
          select 1, e.srn * 16 + 6, 'snapshot', 'medium', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'ကိုယ်စားလှယ် အမည် မှတ်တမ်း (snapshot) ပျောက်နေသည်',
                 'မှတ်တမ်းကို တစ်ခါ ပြန်သိမ်းပါ (အမည် အလိုအလျောက် ပြန်ဝင်မည်)'
          from ent_sorted e
          left join agents a on a.id = e.agent_id
          where e.agent_id is not null
            and (e.agent_name is null or btrim(e.agent_name) = '')

          union all
          select 1, h.srn * 16 + 7, 'impossible', 'high', 'daily_entries', h.id::text,
                 h.entry_date::text,
                 coalesce(h.agent_name, a.name, '—'),
                 'ပို့ထားသည်ထက် ဗူးခွံ ပိုပြန်ယူ (လက်ကျန် ' || to_char(h.hval, 'FM999,999,999,999,999') || ')',
                 'ပြန်ယူဗူးခွံ အရေအတွက် သို့မဟုတ် ယခင်ပို့ဗူးကို စစ်ပြီး ပြင်ပါ'
          from held3 h
          left join agents a on a.id = h.agent_id
          where h.hval < 0

          union all
          select 1, e.srn * 16 + 9, 'mismatch', 'medium', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'ယူနစ်ဈေး ' || to_char(e.unit_price::bigint, 'FM999,999,999,999,999')
                   || ' ≠ ကိုယ်စားလှယ်ဈေး ' || to_char(a.default_unit_price::bigint, 'FM999,999,999,999,999'),
                 'မှတ်တမ်းကို တစ်ခါ ပြန်သိမ်းပါ (ဈေး အလိုအလျောက် ညှိမည်)'
          from ent_sorted e
          join agents a on a.id = e.agent_id
          where e.unit_price <> a.default_unit_price

          union all
          -- sec 2: deposit amount mismatch
          select 2, d.frn, 'mismatch', 'high', 'agent_deposits', d.id::text,
                 d.deposit_date::text,
                 coalesce(d.agent_name, a.name, '—'),
                 'အပေါင် ' || to_char(d.bottles::bigint, 'FM999,999,999,999,999')
                   || ' × ' || to_char(d.price_per_bottle::bigint, 'FM999,999,999,999,999')
                   || ' = ' || to_char(d.bottles::bigint * d.price_per_bottle, 'FM999,999,999,999,999')
                   || ' ဖြစ်ရမည် (မှတ်ထား ' || to_char(d.amount, 'FM999,999,999,999,999') || ')',
                 'ပမာဏကို ' || to_char(d.bottles::bigint * d.price_per_bottle, 'FM999,999,999,999,999') || ' ကျပ် သို့ ပြင်ပါ'
          from deposits_f d
          left join agents a on a.id = d.agent_id
          where d.amount <> d.bottles::bigint * d.price_per_bottle

          union all
          -- sec 3: payroll checks
          select 3, p.frn * 4 + 1, 'mismatch', 'high', 'payroll_runs', p.id::text,
                 p.month,
                 coalesce(pr.pname, ''),
                 'လစာ ' || to_char(p.base, 'FM999,999,999,999,999')
                   || ' + ' || to_char(p.bonus, 'FM999,999,999,999,999')
                   || ' − ' || to_char(p.deduction, 'FM999,999,999,999,999')
                   || ' = ' || to_char(p.base + p.bonus - p.deduction, 'FM999,999,999,999,999')
                   || ' (မှတ်ထား ' || to_char(p.net, 'FM999,999,999,999,999') || ')',
                 'လစာကို ပြန်တွက်ပါ'
          from payroll_f p
          left join prof pr on pr.id = p.user_id
          where p.base + p.bonus - p.deduction <> p.net

          union all
          select 3, p.frn * 4 + 2, 'impossible', 'medium', 'payroll_runs', p.id::text,
                 p.month,
                 coalesce(pr.pname, ''),
                 'အသားတင်လစာ အနုတ်',
                 'advance အရစ်ကျ ပမာဏကို လျှော့ပါ'
          from payroll_f p
          left join prof pr on pr.id = p.user_id
          where p.net < 0

          union all
          -- sec 4: expense checks
          select 4, x.frn * 4 + 1, 'impossible', 'medium', 'expenses', x.id::text,
                 x.expense_date::text,
                 x.title,
                 'ကုန်ကျငွေ 0 သို့မဟုတ် အနုတ်',
                 'ပမာဏကို ပြင်ပါ သို့မဟုတ် ဖျက်ပါ'
          from expenses_f x
          where x.amount <= 0

          union all
          select 4, x.frn * 4 + 2, 'impossible', 'medium', 'expenses', x.id::text,
                 x.expense_date::text,
                 x.title,
                 'အနာဂတ်ရက်စွဲ',
                 'ရက်စွဲကို ပြင်ပါ'
          from expenses_f x
          where x.expense_date > v_today

          union all
          -- sec 5: negative total balance per agent
          select 5, o.o, 'debt', 'high', 'agents', b.aid::text,
                 v_today::text,
                 coalesce(a.name, '—'),
                 'ကိုယ်စားလှယ် လက်ကျန် အနုတ် ' || to_char(b.bal, 'FM999,999,999,999,999') || ' ကျပ် — ငွေ ပိုကောက်ခံထားသည်',
                 'ကောက်ခံမှု မှတ်တမ်းများကို စစ်ပါ'
          from bal b
          join bal_ord o on o.aid = b.aid
          left join agents a on a.id = b.aid
          where b.bal < 0

          union all
          -- sec 6: debt aging
          select 6, f.ffrn * 2, 'debt',
                 case when (v_today - o.entry_date) > 60 then 'high' else 'medium' end,
                 'agents', g.agent_id::text,
                 o.entry_date::text,
                 coalesce(o.agent_name, a.name, '—'),
                 'ကြွေး ' || to_char(g.owed, 'FM999,999,999,999,999')
                   || ' ကျပ် — အဟောင်းဆုံး ' || (v_today - o.entry_date) || ' ရက် ကြာပြီ',
                 case when (v_today - o.entry_date) > 60
                      then 'ယနေ့ပဲ ဖုန်းဆက်ကောက်ပါ၊ ငွေမရမချင်း ထပ်မပို့ပါနှင့်'
                      else 'ကိုယ်စားလှယ်ကို သတိပေးပြီး ကောက်ခံရန် စီစဉ်ပါ' end
          from aging g
          join oldest o on o.agent_id = g.agent_id
          join agent_first f on f.agent_id = g.agent_id
          left join agents a on a.id = g.agent_id
          where (v_today - o.entry_date) > 30

          union all
          -- sec 6b: bottles held beyond deposit coverage (canonical agent_held)
          select 6, f.ffrn * 2 + 1, 'mismatch', 'medium', 'agents', ch.agent_id::text,
                 v_today::text,
                 a.name,
                 'လက်ကျန် ' || to_char(ch.cval, 'FM999,999,999,999,999')
                   || ' ဗူး > အပေါင်ယူထား ' || to_char(db.db, 'FM999,999,999,999,999') || ' ဗူး',
                 'ကျန် ' || to_char(ch.cval - db.db, 'FM999,999,999,999,999') || ' ဗူးအတွက် အပေါင် ထပ်ယူပါ သို့မဟုတ် ဗူးခွံ ပြန်သိမ်းပါ'
          from canon_held ch
          join dep_bottles db on db.agent_id = ch.agent_id
          join agents a on a.id = ch.agent_id
          join agent_first f on f.agent_id = ch.agent_id
          where db.db > 0 and ch.cval > db.db

          union all
          -- sec 7: suspicious habits
          select 7, e.frn * 4 + 1, 'suspicious', 'low', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 to_char(e.delivered_qty::bigint, 'FM999,999,999,999,999') || ' ဗူး ပို့ပြီး ငွေ 0 လက်ခံ',
                 'အကြွေးသက်သက်ဟုတ်မဟုတ် ပို့သူဝန်ထမ်းကို မေးပါ'
          from entries_f e
          left join agents a on a.id = e.agent_id
          where e.delivered_qty >= 20 and e.amount_collected = 0

          union all
          select 7, e.frn * 4 + 2, 'suspicious', 'low', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'ညနက် ' || lpad((extract(hour from (e.created_at at time zone 'Asia/Yangon'))::int)::text, 2, '0')
                   || ' နာရီတွင် ထည့်သွင်း'
                   || case when coalesce(pr.pname, '') <> '' then ' (' || pr.pname || ')' else '' end,
                 'အချိန်လွန်ထည့်ရသည့် အကြောင်းကို စစ်ပါ'
          from entries_f e
          left join agents a on a.id = e.agent_id
          left join prof pr on pr.id = e.created_by
          where extract(hour from (e.created_at at time zone 'Asia/Yangon'))::int >= 22
             or extract(hour from (e.created_at at time zone 'Asia/Yangon'))::int < 5

          union all
          -- sec 8: collection anomalies
          select 8, an.cord * 1000000 + an.first_frn * 4 + 0, 'collection_anomaly', 'high',
                 'agent_payments', an.created_by::text,
                 an.day::text,
                 an.pname,
                 an.pname || ' သည် ပုံမှန်ထက် ၃ ဆပိုများသော ငွေကို ကောက်ခံခဲ့သည်',
                 'ကောက်ငွေ ' || to_char(an.total, 'FM999,999,999,999,999')
                   || ' ကျပ် · ပုံမှန်ငွေ ' || to_char(round(an.wsum / 7.0)::bigint, 'FM999,999,999,999,999')
                   || ' ကျပ် — ကောက်ခံမှု မှတ်တမ်းများကို စစ်ပါ'
          from (
            select d.created_by, d.day, d.total, d.first_frn, c.cord, pf.pname,
                   (select sum(x.total) from (
                      select created_by, payment_date as day, sum(amount) as total
                      from agent_payments where created_by is not null
                      group by created_by, payment_date
                    ) x where x.created_by = d.created_by and x.day >= d.day - 7 and x.day < d.day) as wsum,
                   (select count(*) from (
                      select created_by, payment_date as day, sum(amount) as total
                      from agent_payments where created_by is not null
                      group by created_by, payment_date
                    ) x where x.created_by = d.created_by and x.day >= d.day - 7 and x.day < d.day) as wcnt
            from (
              select created_by, payment_date as day, sum(amount) as total, min(frn) as first_frn
              from payments_f where created_by is not null
              group by created_by, payment_date
            ) d
            join (
              select created_by, min(first_frn) as cord
              from (
                select created_by, payment_date as day, min(frn) as first_frn
                from payments_f where created_by is not null
                group by created_by, payment_date
              ) dd
              group by created_by
            ) c on c.created_by = d.created_by
            join prof pf on pf.id = d.created_by
            where d.total >= 100000
          ) an
          where an.wcnt > 0 and an.wsum > 0 and an.total * 7 >= 3 * an.wsum

          union all
          select 8, an.cord * 1000000 + an.first_frn * 4 + 1, 'collection_anomaly', 'high',
                 'agent_payments', an.created_by::text,
                 an.day::text,
                 an.pname,
                 an.pname || ' ကောက်ခံသောငွေသည် ယမန်နေ့၏ ' || round(an.total * 100.0 / an.prev_total) || '% ရှိသည်',
                 'ကောက်ငွေ ' || to_char(an.total, 'FM999,999,999,999,999')
                   || ' ကျပ် · ယမန်နေ့ငွေ ' || to_char(an.prev_total, 'FM999,999,999,999,999')
                   || ' ကျပ် — ကောက်ခံမှု မှတ်တမ်းများကို စစ်ပါ'
          from (
            select d.created_by, d.day, d.total, d.first_frn, c.cord, pf.pname,
                   (select x.total from (
                      select created_by, payment_date as day, sum(amount) as total
                      from agent_payments where created_by is not null
                      group by created_by, payment_date
                    ) x where x.created_by = d.created_by and x.day = d.day - 1) as prev_total
            from (
              select created_by, payment_date as day, sum(amount) as total, min(frn) as first_frn
              from payments_f where created_by is not null
              group by created_by, payment_date
            ) d
            join (
              select created_by, min(first_frn) as cord
              from (
                select created_by, payment_date as day, min(frn) as first_frn
                from payments_f where created_by is not null
                group by created_by, payment_date
              ) dd
              group by created_by
            ) c on c.created_by = d.created_by
            join prof pf on pf.id = d.created_by
            where d.total >= 100000
          ) an
          where an.prev_total is not null and an.prev_total > 0 and an.total * 2 >= 3 * an.prev_total

          union all
          -- sec 9: disputes unresolved for more than 7 days
          select 9, d.frn, 'dispute', 'medium', 'disputes', d.id::text,
                 ((d.created_at at time zone 'UTC')::date)::text,
                 coalesce(a.name, '—'),
                 'အငြင်းပွားမှု ' || (v_today - (d.created_at at time zone 'UTC')::date) || ' ရက် ကြာပြီ — မဖြေရှင်းရသေးပါ',
                 'အငြင်းပွားမှု စာမျက်နှာတွင် ပြန်ဖြေပြီး ပိတ်ပါ'
          from disputes_f d
          left join agents a on a.id = d.agent_id
          where d.status <> 'closed'
            and (v_today - (d.created_at at time zone 'UTC')::date) > 7

          union all
          -- sec 10: backup freshness
          select 10, 0, 'system', 'medium', 'app_settings', 'last_backup_at',
                 v_today::text,
                 'Backup',
                 'Backup တစ်ခါမှ မလုပ်ရသေးပါ',
                 'ပင်မ စာမျက်နှာမှ Backup ဒေါင်းလုပ် လုပ်ပါ'
          where v_bk is null

          union all
          select 10, 0, 'system', 'medium', 'app_settings', 'last_backup_at',
                 left(v_bk, 10),
                 'Backup',
                 'နောက်ဆုံး Backup သည် ' || (v_today - left(v_bk, 10)::date) || ' ရက် ကြာပြီ',
                 'ပင်မ စာမျက်နှာမှ Backup အသစ် ဒေါင်းလုပ် လုပ်ပါ'
          where v_bk is not null
            and v_bk ~ '^\d{4}-\d{2}-\d{2}'
            and (v_today - left(v_bk, 10)::date) > 7
        ) b
      ) s
    ), '[]'::jsonb),
    'counts', jsonb_build_object(
      'entries', (select count(*) from daily_entries),
      'deposits', (select count(*) from agent_deposits),
      'payroll', (select count(*) from payroll_runs),
      'expenses', (select count(*) from expenses)
    )
  ) into v_result;

  return v_result;
end $$;

revoke all on function public.data_quality_scan() from public, anon;
grant execute on function public.data_quality_scan() to authenticated;
-- END MIGRATION: 0053_bottle_stock.sql

-- ============================================================
-- BEGIN MIGRATION: 0054_package_b.sql
-- 0054_package_b.sql — Package B: atomic entry/payment saves, unified agent
-- receipt, edit/delete OM notifications, and suppression of false payment
-- notifications during entry edits.
--
-- Implements the closed Package B spec (staff-review findings M7 + M8):
--   A. create_entry_with_payment(...) — atomic SECURITY DEFINER RPC allocating
--      cash (today -> old debt -> overpayment 'regular'), inserting daily_entries
--      and linked agent_payments in ONE transaction while firing all existing
--      table triggers/guards (deposit cap, agent_inactive, credit limit,
--      guard_insert_today, guard_received_by, month lock). Also supports
--      bottle-only mode (delivered = 0, cash = 0) with zero payment rows.
--      Adds create_standalone_payment(...) so multi-part standalone payments
--      (old_debt + regular) are equally atomic with one unified agent receipt.
--   B. Suppress false "new payment" alerts inside edit_daily_entry() using a
--      transaction-local flag (wf.suppress_payment_notify = '1') honored by
--      notify_on_payment() and payment edit/delete triggers.
--   C. Edit/delete notifications for daily_entries, agent_payments, expenses:
--      notifies om_recipients(actor) (excluding actor) with before->after
--      money/qty changes (or deleted figures). Ignores pure change_reason
--      pre-delete stamps, edit_daily_entry payment rewrites, and cascaded
--      payment deletes from entry deletion.
--   D. Unified agent receipt: one receipt per entry save (split in plain
--      Burmese + resulting balance), standalone payment receipt appends
--      resulting balance, entry edit sends ONE updated receipt (ပြင်ဆင်ပြီး),
--      entry delete sends ONE cancellation notice (မှတ်တမ်း ဖျက်သိမ်း) with
--      post-cascade balance.

-- =========================================================================
-- Internal helpers (trigger/RPC-only; revoked from public/anon/authenticated)
-- =========================================================================

create or replace function public.format_balance_mmk(p_balance bigint)
returns text
language sql
immutable
as $$
  select case
    when coalesce(p_balance, 0) > 0 then
      'ကျန် ' || to_char(p_balance, 'FM999,999,999,999') || ' ကျပ်'
    when coalesce(p_balance, 0) < 0 then
      'ကျန် 0 ကျပ် (ပိုပေးထားငွေ ' || to_char(-p_balance, 'FM999,999,999,999') || ' ကျပ်)'
    else
      'ကျန် 0 ကျပ်'
  end;
$$;

revoke all on function public.format_balance_mmk(bigint) from public, anon, authenticated;

create or replace function public.profile_display_label(p_user_id uuid)
returns text
language sql
stable
security definer
set search_path = public
as $$
  select coalesce(nullif(trim(p.display_name), ''), p.username)
    from public.profiles p
   where p.id = p_user_id;
$$;

revoke all on function public.profile_display_label(uuid) from public, anon, authenticated;

-- Unified agent receipt sender for entry create & entry edit (Part D).
create or replace function public.send_entry_agent_receipt(
  p_agent_id      uuid,
  p_actor         uuid,
  p_entry_id      uuid,
  p_entry_date    date,
  p_delivered_qty integer,
  p_returned_qty  integer,
  p_charge_today  bigint,
  p_total_cash    bigint,
  p_paid_today    bigint,
  p_paid_old      bigint,
  p_overpay       bigint,
  p_new_balance   bigint,
  p_received_by   uuid,
  p_is_edit       boolean default false
) returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_agent_user uuid;
  v_receiver   text;
  v_typist     text;
  v_diff_actor boolean := false;
  v_actor_tag  text := '';
  v_split      text;
  v_title      text;
  v_body       text;
begin
  if p_agent_id is null then
    return;
  end if;

  select id into v_agent_user
    from public.profiles
   where agent_id = p_agent_id
     and active
     and id is distinct from p_actor
   limit 1;
  if v_agent_user is null then
    return;
  end if;

  v_receiver := public.profile_display_label(coalesce(p_received_by, p_actor));
  if p_received_by is not null and p_actor is not null and p_received_by <> p_actor then
    v_typist := public.profile_display_label(p_actor);
    if v_typist is not null and v_receiver is not null then
      v_diff_actor := true;
    end if;
  end if;

  if v_diff_actor then
    v_actor_tag := ' · မှတ်တမ်းတင်သူ ' || v_typist || ' · လက်ခံသူ ' || v_receiver;
  elsif v_receiver is not null then
    v_actor_tag := ' · လက်ခံသူ: ' || v_receiver;
  end if;

  if coalesce(p_delivered_qty, 0) = 0 then
    v_title := case when p_is_edit
                    then 'ဗူးခွံပြန်အပ် မှတ်တမ်း (ပြင်ဆင်ပြီး)'
                    else 'ဗူးခွံပြန်အပ် မှတ်တမ်း' end;
    v_body := p_entry_date::text
      || ' — ဗူးခွံသီးသန့် ပြန်အပ် ' || coalesce(p_returned_qty, 0) || ' ဗူး'
      || v_actor_tag
      || ' · ' || public.format_balance_mmk(p_new_balance);
  else
    v_title := case when p_is_edit
                    then 'ရေပို့ မှတ်တမ်း (ပြင်ဆင်ပြီး)'
                    else 'ရေပို့ မှတ်တမ်း' end;
    v_split := 'ယနေ့ကျသင့်ငွေ ' || to_char(coalesce(p_charge_today, 0), 'FM999,999,999,999')
      || ' ထဲက ' || to_char(coalesce(p_paid_today, 0), 'FM999,999,999,999') || ' ဆပ်';
    if coalesce(p_paid_old, 0) > 0 then
      v_split := v_split || ' / အကြွေးဟောင်း '
        || to_char(p_paid_old, 'FM999,999,999,999') || ' ဆပ်';
    end if;
    if coalesce(p_overpay, 0) > 0 then
      v_split := v_split || ' / ကြိုတင်ငွေ '
        || to_char(p_overpay, 'FM999,999,999,999');
    end if;

    v_body := p_entry_date::text
      || ' — ပို့ ' || p_delivered_qty || ' ဗူး · ပြန် ' || coalesce(p_returned_qty, 0) || ' ဗူး'
      || ' · လက်ခံငွေ ' || to_char(coalesce(p_total_cash, 0), 'FM999,999,999,999') || ' ကျပ်'
      || ' (' || v_split || ')'
      || v_actor_tag
      || ' · ' || public.format_balance_mmk(p_new_balance);
  end if;

  perform public.insert_notification(
    v_agent_user,
    'receipt',
    v_title,
    v_body,
    '/my',
    'normal',
    case when p_is_edit then 'entry_edit:' else 'receipt:' end || p_entry_id
  );
end $$;

revoke all on function public.send_entry_agent_receipt(
  uuid, uuid, uuid, date, integer, integer, bigint, bigint, bigint, bigint, bigint, bigint, uuid, boolean
) from public, anon, authenticated;

-- =========================================================================
-- Part B & D: Update notify_on_entry() and notify_on_payment()
--   - notify_on_entry(): keeps OM notice unchanged; skips agent receipt when
--     wf.unified_entry_receipt = '1' (create_entry_with_payment sends one
--     unified receipt after all linked rows land).
--   - notify_on_payment():
--       * skips BOTH OM & agent when wf.suppress_payment_notify = '1'
--         (edit_daily_entry linked payment rewrite) OR
--         wf.unified_standalone_payment = '1' (create_standalone_payment
--         emits one combined OM + agent notice).
--       * skips agent receipt when wf.unified_entry_receipt = '1' or
--         new.source_entry_id is not null (covered by unified entry receipt).
--       * for standalone payments, appends resulting outstanding balance to
--         the agent's receipt notification.
-- =========================================================================

create or replace function public.notify_on_entry() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_agent_user uuid;
  v_recip      uuid;
  v_credit     bigint;
  v_balance    bigint;
  v_priority   text := 'normal';
  v_title      text := 'ရေပို့ မှတ်တမ်း အသစ်';
  v_receiver   text;
  v_typist     text;
  v_diff_actor boolean := false;
  v_actor_tag  text := '';
  v_body       text;
  v_unified    boolean := coalesce(current_setting('wf.unified_entry_receipt', true), '') = '1';
begin
  select coalesce(nullif(trim(p.display_name), ''), p.username) into v_receiver
    from profiles p
   where p.id = coalesce(new.received_by, new.created_by);

  if new.received_by is not null
     and new.created_by is not null
     and new.received_by <> new.created_by then
    select coalesce(nullif(trim(p.display_name), ''), p.username) into v_typist
      from profiles p
     where p.id = new.created_by;
    if v_typist is not null and v_receiver is not null then
      v_diff_actor := true;
    end if;
  end if;

  if v_diff_actor then
    v_actor_tag := ' · မှတ်တမ်းတင်သူ ' || v_typist || ' · လက်ခံသူ ' || v_receiver;
  elsif v_receiver is not null then
    v_actor_tag := ' · လက်ခံသူ: ' || v_receiver;
  end if;

  -- Bottle-only collection (delivered_qty = 0)
  if new.delivered_qty = 0 then
    for v_recip in select om_recipients(new.created_by) loop
      perform insert_notification(
        v_recip, 'delivery', 'ဗူးခွံပြန်ယူ မှတ်တမ်း',
        coalesce(new.agent_name, '') || ' — ' || new.returned_qty || ' ဗူး ပြန်ယူ'
          || v_actor_tag,
        '/entries', 'normal',
        'bottle_return:' || new.agent_id || ':' || new.entry_date);
    end loop;

    if not v_unified then
      select id into v_agent_user from profiles
       where agent_id = new.agent_id and active and id is distinct from new.created_by
       limit 1;
      if v_agent_user is not null then
        if v_diff_actor then
          v_body := new.entry_date::text || ' — ' || new.returned_qty
            || ' ဗူး ပြန်အပ်ပြီး (မှတ်တမ်းတင်သူ ' || v_typist
            || ' · လက်ခံသူ ' || v_receiver || ')';
        else
          v_body := new.entry_date::text || ' — ' || new.returned_qty || ' ဗူး ပြန်အပ်ပြီး'
            || case when v_receiver is not null
                    then ' (' || v_receiver || ' လက်ခံ)' else '' end;
        end if;
        perform insert_notification(
          v_agent_user, 'receipt', 'ဗူးခွံပြန်အပ် မှတ်တမ်း', v_body,
          '/my', 'normal',
          'bottle_return:' || new.agent_id || ':' || new.entry_date);
      end if;
    end if;
    return new;
  end if;

  -- Delivery row (delivered_qty > 0).
  select credit_limit into v_credit from agents where id = new.agent_id;
  if coalesce(v_credit, 0) > 0 then
    select coalesce(sum(amount - amount_collected), 0) into v_balance
      from daily_entries where agent_id = new.agent_id;
    v_balance := v_balance - coalesce(
      (select sum(amount) from agent_payments where agent_id = new.agent_id), 0);
    if v_balance > v_credit then
      v_priority := 'high';
      v_title := '⚠ ကြွေးကန့်သတ် ကျော်လွန်နေသော ရေပို့ မှတ်တမ်း';
    end if;
  end if;

  for v_recip in select om_recipients(new.created_by) loop
    perform insert_notification(
      v_recip, 'delivery', v_title,
      coalesce(new.agent_name, '') || ' — ' || new.delivered_qty || ' ဗူး · '
        || to_char(new.amount, 'FM999,999,999') || ' ကျပ်'
        || v_actor_tag,
      '/entries', v_priority,
      'delivery:' || new.agent_id || ':' || new.entry_date);
  end loop;

  if not v_unified then
    select id into v_agent_user from profiles
     where agent_id = new.agent_id and active and id is distinct from new.created_by
     limit 1;
    if v_agent_user is not null then
      if new.amount_collected > 0 and v_diff_actor then
        v_body := new.entry_date::text || ' — ' || new.delivered_qty || ' ဗူး ပို့ပြီး · ပေးချေငွေ '
          || to_char(new.amount_collected, 'FM999,999,999') || ' ကျပ် (မှတ်တမ်းတင်သူ '
          || v_typist || ' · လက်ခံသူ ' || v_receiver || ') · ကြွေး '
          || to_char(greatest(new.amount - new.amount_collected, 0), 'FM999,999,999') || ' ကျပ်';
      elsif new.amount_collected > 0 and v_receiver is not null then
        v_body := new.entry_date::text || ' — ' || new.delivered_qty || ' ဗူး ပို့ပြီး · ပေးချေငွေ '
          || to_char(new.amount_collected, 'FM999,999,999') || ' ကျပ်ကို ' || v_receiver
          || ' လက်ခံပြီး မှတ်တမ်းတင်ပြီးပါပြီ · ကြွေး '
          || to_char(greatest(new.amount - new.amount_collected, 0), 'FM999,999,999') || ' ကျပ်';
      else
        v_body := new.entry_date::text || ' — ' || new.delivered_qty || ' ဗူး ပို့ပြီး · ငွေလက်ခံ '
          || to_char(new.amount_collected, 'FM999,999,999') || ' ကျပ် · ကြွေး '
          || to_char(greatest(new.amount - new.amount_collected, 0), 'FM999,999,999') || ' ကျပ်';
      end if;
      perform insert_notification(
        v_agent_user, 'receipt', 'ရေပို့ မှတ်တမ်း', v_body,
        '/my', 'normal',
        'delivery:' || new.agent_id || ':' || new.entry_date);
    end if;
  end if;
  return new;
end $$;

revoke all on function public.notify_on_entry() from public, anon, authenticated;

create or replace function public.notify_on_payment() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_agent_user uuid;
  v_recip      uuid;
  v_receiver   text;
  v_typist     text;
  v_diff_actor boolean := false;
  v_actor_tag  text := '';
  v_body       text;
  v_balance    bigint;
begin
  -- Part B: suppress false "new payment" alerts during edit_daily_entry
  -- payment rewrites, or when create_standalone_payment sends one combined
  -- notice across its split rows.
  if coalesce(current_setting('wf.suppress_payment_notify', true), '') = '1'
     or coalesce(current_setting('wf.unified_standalone_payment', true), '') = '1' then
    return new;
  end if;

  select coalesce(nullif(trim(p.display_name), ''), p.username) into v_receiver
    from profiles p
   where p.id = coalesce(new.received_by, new.created_by);

  if new.received_by is not null
     and new.created_by is not null
     and new.received_by <> new.created_by then
    select coalesce(nullif(trim(p.display_name), ''), p.username) into v_typist
      from profiles p
     where p.id = new.created_by;
    if v_typist is not null and v_receiver is not null then
      v_diff_actor := true;
    end if;
  end if;

  if v_diff_actor then
    v_actor_tag := ' · မှတ်တမ်းတင်သူ ' || v_typist || ' · လက်ခံသူ ' || v_receiver;
  elsif v_receiver is not null then
    v_actor_tag := ' · လက်ခံသူ: ' || v_receiver;
  end if;

  for v_recip in select om_recipients(new.created_by) loop
    perform insert_notification(
      v_recip, 'collection', 'ငွေ ကောက်ခံမှု',
      coalesce(new.agent_name, '') || ' — ' || to_char(new.amount, 'FM999,999,999') || ' ကျပ် ရရှိ'
        || v_actor_tag,
      '/payments', 'normal', 'collection:' || new.agent_id || ':' || new.payment_date);
  end loop;

  -- Part D: entry-linked payments are covered by the single unified entry
  -- receipt; only standalone payments send their own agent receipt.
  if new.source_entry_id is not null
     or coalesce(current_setting('wf.unified_entry_receipt', true), '') = '1' then
    return new;
  end if;

  select id into v_agent_user from profiles
   where agent_id = new.agent_id and active and id is distinct from new.created_by
   limit 1;
  if v_agent_user is not null then
    v_balance := case when new.agent_id is not null
                      then public.agent_outstanding(new.agent_id)
                      else 0::bigint end;
    if v_diff_actor then
      v_body := 'ပေးချေငွေ ' || to_char(new.amount, 'FM999,999,999')
        || ' ကျပ် · မှတ်တမ်းတင်သူ ' || v_typist || ' · လက်ခံသူ ' || v_receiver;
    elsif v_receiver is not null then
      v_body := 'ပေးချေငွေ ' || to_char(new.amount, 'FM999,999,999') || ' ကျပ်ကို '
        || v_receiver || ' လက်ခံပြီး မှတ်တမ်းတင်ပြီးပါပြီ';
    else
      v_body := to_char(new.amount, 'FM999,999,999') || ' ကျပ် လက်ခံရရှိပါတယ်';
    end if;
    v_body := v_body || ' · ' || public.format_balance_mmk(v_balance);
    perform insert_notification(
      v_agent_user, 'receipt', 'ငွေ ပေးချေမှု မှတ်တမ်း', v_body,
      '/my', 'normal', 'collection:' || new.agent_id || ':' || new.payment_date);
  end if;
  return new;
end $$;

revoke all on function public.notify_on_payment() from public, anon, authenticated;

-- =========================================================================
-- Part A: Atomic entry save RPC — create_entry_with_payment(...)
--   Trailing p_entry_date default null preserves 7-arg calls while allowing
--   owner backdates and offline-queue date preservation (so stale queued
--   entries trigger guard_insert_today for non-owners).
-- =========================================================================

create or replace function public.create_entry_with_payment(
  p_agent_id      uuid,
  p_delivered_qty integer,
  p_returned_qty  integer,
  p_unit_price    bigint,
  p_total_cash    bigint,
  p_received_by   uuid default null,
  p_notes         text default null,
  p_entry_date    date default null
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid             uuid := auth.uid();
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

  if coalesce(p_delivered_qty, 0) > 0 and (p_total_cash is null or p_total_cash < 0) then
    raise exception 'invalid_cash: total cash cannot be negative'
      using errcode = 'P0001';
  end if;

  if p_agent_id is not null then
    select * into v_agent from public.agents where id = p_agent_id;
  end if;

  -- p_unit_price is intentionally ignored for real agents: entries_before_write()
  -- unconditionally snapshots agents.default_unit_price server-side on INSERT
  -- (blocking staff price spoofing and keeping RPC cash allocation in sync with
  -- the booked daily_entries row).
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

  insert into public.daily_entries (
    entry_date, agent_id, agent_name,
    delivered_qty, returned_qty, amount_collected,
    received_by, notes, created_by
  ) values (
    v_entry_date, p_agent_id, v_agent.name,
    coalesce(p_delivered_qty, 0), coalesce(p_returned_qty, 0), v_paid_today,
    p_received_by, v_notes, v_uid
  )
  returning id into v_entry_id;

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
  uuid, integer, integer, bigint, bigint, uuid, text, date
) from public, anon;
grant execute on function public.create_entry_with_payment(
  uuid, integer, integer, bigint, bigint, uuid, text, date
) to authenticated;

-- =========================================================================
-- Part E: Atomic standalone payment split RPC — create_standalone_payment()
--   Prevents partial saves & duplicate agent receipts when one standalone
--   payment crosses old debt into overpayment (old_debt + regular rows).
-- =========================================================================

create or replace function public.create_standalone_payment(
  p_agent_id     uuid,
  p_amount       bigint,
  p_method       text default 'cash',
  p_received_by  uuid default null,
  p_notes        text default null,
  p_payment_date date default null
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid             uuid := auth.uid();
  v_agent           public.agents%rowtype;
  v_pay_date        date := coalesce(p_payment_date, (now() at time zone 'Asia/Yangon')::date);
  v_method          text := coalesce(nullif(btrim(p_method), ''), 'cash');
  v_notes           text := nullif(btrim(coalesce(p_notes, '')), '');
  v_out_before      bigint := 0;
  v_debt_part       bigint := 0;
  v_rest_part       bigint := 0;
  v_id1             uuid;
  v_id2             uuid;
  v_ids             uuid[] := '{}';
  v_new_outstanding bigint := 0;
  v_receiver        text;
  v_typist          text;
  v_diff_actor      boolean := false;
  v_actor_tag       text := '';
  v_recip           uuid;
  v_agent_user      uuid;
  v_body            text;
begin
  if v_uid is null or not public.is_staff_plus() then
    raise exception 'forbidden: staff or management role required'
      using errcode = '42501';
  end if;

  if p_amount is null or p_amount <= 0 then
    raise exception 'invalid_amount: payment amount must be positive'
      using errcode = 'P0001';
  end if;

  if p_agent_id is not null then
    select * into v_agent from public.agents where id = p_agent_id;
  end if;

  v_out_before := case when v_agent.id is not null
                       then public.agent_outstanding(p_agent_id)
                       else 0::bigint end;
  v_debt_part := least(p_amount, greatest(v_out_before, 0::bigint));
  v_rest_part := p_amount - v_debt_part;

  perform set_config('wf.unified_standalone_payment', '1', true);

  if v_debt_part > 0 then
    insert into public.agent_payments (
      payment_date, agent_id, agent_name, amount, method, kind,
      notes, created_by, received_by
    ) values (
      v_pay_date, p_agent_id, v_agent.name, v_debt_part, v_method, 'old_debt',
      v_notes, v_uid, p_received_by
    )
    returning id into v_id1;
    v_ids := array_append(v_ids, v_id1);
  end if;

  if v_rest_part > 0 then
    insert into public.agent_payments (
      payment_date, agent_id, agent_name, amount, method, kind,
      notes, created_by, received_by
    ) values (
      v_pay_date, p_agent_id, v_agent.name, v_rest_part, v_method, 'regular',
      v_notes, v_uid, p_received_by
    )
    returning id into v_id2;
    v_ids := array_append(v_ids, v_id2);
  end if;

  perform set_config('wf.unified_standalone_payment', '', true);

  v_new_outstanding := public.agent_outstanding(p_agent_id);

  -- Emit ONE OM collection notice + ONE agent receipt (with resulting balance)
  -- covering the full standalone payment amount.
  v_receiver := public.profile_display_label(coalesce(p_received_by, v_uid));
  if p_received_by is not null and p_received_by <> v_uid then
    v_typist := public.profile_display_label(v_uid);
    if v_typist is not null and v_receiver is not null then
      v_diff_actor := true;
    end if;
  end if;

  if v_diff_actor then
    v_actor_tag := ' · မှတ်တမ်းတင်သူ ' || v_typist || ' · လက်ခံသူ ' || v_receiver;
  elsif v_receiver is not null then
    v_actor_tag := ' · လက်ခံသူ: ' || v_receiver;
  end if;

  for v_recip in select public.om_recipients(v_uid) loop
    perform public.insert_notification(
      v_recip, 'collection', 'ငွေ ကောက်ခံမှု',
      coalesce(v_agent.name, '') || ' — ' || to_char(p_amount, 'FM999,999,999') || ' ကျပ် ရရှိ'
        || v_actor_tag,
      '/payments', 'normal', 'collection:' || p_agent_id || ':' || v_pay_date
    );
  end loop;

  select id into v_agent_user
    from public.profiles
   where agent_id = p_agent_id and active and id is distinct from v_uid
   limit 1;
  if v_agent_user is not null then
    if v_diff_actor then
      v_body := 'ပေးချေငွေ ' || to_char(p_amount, 'FM999,999,999')
        || ' ကျပ် · မှတ်တမ်းတင်သူ ' || v_typist || ' · လက်ခံသူ ' || v_receiver;
    elsif v_receiver is not null then
      v_body := 'ပေးချေငွေ ' || to_char(p_amount, 'FM999,999,999') || ' ကျပ်ကို '
        || v_receiver || ' လက်ခံပြီး မှတ်တမ်းတင်ပြီးပါပြီ';
    else
      v_body := to_char(p_amount, 'FM999,999,999') || ' ကျပ် လက်ခံရရှိပါတယ်';
    end if;
    v_body := v_body || ' · ' || public.format_balance_mmk(v_new_outstanding);
    perform public.insert_notification(
      v_agent_user, 'receipt', 'ငွေ ပေးချေမှု မှတ်တမ်း', v_body,
      '/my', 'normal', 'collection:' || p_agent_id || ':' || v_pay_date
    );
  end if;

  return jsonb_build_object(
    'payment_ids',     to_jsonb(v_ids),
    'amount',          p_amount,
    'debt_part',       v_debt_part,
    'rest_part',       v_rest_part,
    'new_outstanding', v_new_outstanding
  );
end $$;

revoke all on function public.create_standalone_payment(
  uuid, bigint, text, uuid, text, date
) from public, anon;
grant execute on function public.create_standalone_payment(
  uuid, bigint, text, uuid, text, date
) to authenticated;

-- =========================================================================
-- Part B, C & D: edit_daily_entry(...) — exact signature preserved!
--   * Sets wf.suppress_payment_notify = '1' around linked payment rewrites
--     so ZERO false payment notifications fire.
--   * Sets wf.suppress_entry_update_notify = '1' around daily_entries UPDATE
--     and emits exactly ONE OM edit notice (before->after) and ONE unified
--     agent updated receipt (ပြင်ဆင်ပြီး).
-- =========================================================================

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
  -- Active staff-plus only (owner / manager / co_owner / staff).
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

  -- Rule A (0045): OM may edit any row; staff only their own created_by row.
  if not (is_owner_manager() or v_entry.created_by = v_uid) then
    raise exception 'forbidden: staff may edit only their own entries'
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
       and (
         p.role in ('owner', 'manager', 'co_owner', 'staff')
         or exists (
           select 1
             from public.user_roles ur
            where ur.profile_id = p.id
              and ur.role in ('owner', 'manager', 'co_owner', 'staff')
         )
       )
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

    -- Part B: suppress payment INSERT/UPDATE/DELETE notifications during
    -- linked-payment rewrite inside edit_daily_entry().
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

  -- Part C: ONE OM edit notice with compact before->after changes.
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

  -- Part D: ONE unified agent updated receipt (ပြင်ဆင်ပြီး).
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

-- =========================================================================
-- Part C & D: Edit / Delete notification triggers on daily_entries,
-- agent_payments, and expenses
-- =========================================================================

-- 1) daily_entries BEFORE DELETE: stash linked payments sum before RI cascade.
create or replace function public.entries_before_delete_stash() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_linked bigint;
begin
  select coalesce(sum(amount), 0) into v_linked
    from public.agent_payments
   where source_entry_id = old.id;
  perform set_config('wf.del_entry_id', old.id::text, true);
  perform set_config('wf.del_entry_linked_sum', v_linked::text, true);
  return old;
end $$;

revoke all on function public.entries_before_delete_stash() from public, anon, authenticated;

drop trigger if exists entries_before_delete_stash_trg on public.daily_entries;
create trigger entries_before_delete_stash_trg
  before delete on public.daily_entries
  for each row execute function public.entries_before_delete_stash();

-- 2) daily_entries AFTER UPDATE OR DELETE
create or replace function public.notify_on_entry_change() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_actor        uuid := auth.uid();
  v_actor_name   text;
  v_agent_label  text;
  v_changes      text[] := '{}';
  v_om_body      text;
  v_recip        uuid;
  v_agent_user   uuid;
  v_linked_sum   bigint := 0;
  v_linked_rem   bigint := 0;
  v_total_cash   bigint := 0;
  v_new_balance  bigint := 0;
  v_reason       text;
  v_cancel_body  text;
begin
  if tg_op = 'UPDATE' then
    -- edit_daily_entry already emits the unified OM edit + agent receipt.
    if coalesce(current_setting('wf.suppress_entry_update_notify', true), '') = '1' then
      return new;
    end if;

    -- Skip pure change_reason pre-delete stamps (no business fields changed).
    if new.delivered_qty is not distinct from old.delivered_qty
       and new.returned_qty is not distinct from old.returned_qty
       and new.amount is not distinct from old.amount
       and new.amount_collected is not distinct from old.amount_collected
       and new.received_by is not distinct from old.received_by
       and new.notes is not distinct from old.notes then
      return new;
    end if;

    v_actor_name := coalesce(public.profile_display_label(v_actor), '—');
    v_agent_label := coalesce(
      new.agent_name,
      (select name from public.agents where id = new.agent_id),
      '—'
    );

    if old.delivered_qty <> new.delivered_qty then
      v_changes := array_append(v_changes,
        'ပို့ ' || old.delivered_qty || '→' || new.delivered_qty || ' ဗူး');
    end if;
    if old.returned_qty <> new.returned_qty then
      v_changes := array_append(v_changes,
        'ပြန် ' || old.returned_qty || '→' || new.returned_qty || ' ဗူး');
    end if;
    if old.amount <> new.amount then
      v_changes := array_append(v_changes,
        'ကျသင့်ငွေ ' || to_char(old.amount, 'FM999,999,999,999')
          || '→' || to_char(new.amount, 'FM999,999,999,999') || ' ကျပ်');
    end if;
    if old.amount_collected <> new.amount_collected then
      v_changes := array_append(v_changes,
        'လက်ခံငွေ ' || to_char(old.amount_collected, 'FM999,999,999,999')
          || '→' || to_char(new.amount_collected, 'FM999,999,999,999') || ' ကျပ်');
    end if;

    v_reason := nullif(btrim(coalesce(new.change_reason, '')), '');
    v_om_body := case when new.delivered_qty = 0
                      then 'ဗူးခွံပြန်ယူ မှတ်တမ်း ပြင်ဆင် — '
                      else 'ရေပို့မှတ်တမ်း ပြင်ဆင် — ' end
      || v_agent_label || ' (' || v_actor_name || ')'
      || case when array_length(v_changes, 1) > 0
              then ' · ' || array_to_string(v_changes, ' · ')
              else '' end
      || case when v_reason is not null
              then ' · အကြောင်းရင်း: ' || v_reason
              else '' end;

    for v_recip in select public.om_recipients(v_actor) loop
      perform public.insert_notification(
        v_recip, 'entry_edit',
        case when new.delivered_qty = 0
             then 'ဗူးခွံပြန်ယူ မှတ်တမ်း ပြင်ဆင်'
             else 'ရေပို့မှတ်တမ်း ပြင်ဆင်' end,
        v_om_body, '/entries', 'high', 'entry_edit:' || new.id
      );
    end loop;

    if new.agent_id is not null then
      select coalesce(sum(amount), 0) into v_linked_sum
        from public.agent_payments where source_entry_id = new.id;
      v_new_balance := public.agent_outstanding(new.agent_id);
      perform public.send_entry_agent_receipt(
        new.agent_id, v_actor, new.id, new.entry_date,
        new.delivered_qty, new.returned_qty,
        new.amount, new.amount_collected + v_linked_sum,
        new.amount_collected,
        coalesce((select sum(amount) from public.agent_payments where source_entry_id = new.id and kind = 'old_debt'), 0)::bigint,
        coalesce((select sum(amount) from public.agent_payments where source_entry_id = new.id and kind = 'regular'), 0)::bigint,
        v_new_balance, coalesce(new.received_by, new.created_by), true
      );
    end if;

    return new;
  end if;

  -- DELETE branch
  v_actor_name := coalesce(public.profile_display_label(v_actor), '—');
  v_agent_label := coalesce(
    old.agent_name,
    (select name from public.agents where id = old.agent_id),
    '—'
  );
  if coalesce(current_setting('wf.del_entry_id', true), '') = old.id::text then
    v_linked_sum := coalesce(nullif(current_setting('wf.del_entry_linked_sum', true), '')::bigint, 0);
  else
    select coalesce(sum(amount), 0) into v_linked_sum
      from public.agent_payments where source_entry_id = old.id;
  end if;
  v_total_cash := old.amount_collected + v_linked_sum;
  v_reason := nullif(btrim(coalesce(old.change_reason, '')), '');

  if old.delivered_qty = 0 then
    v_om_body := 'ဗူးခွံပြန်ယူ မှတ်တမ်း ဖျက်သိမ်း — ' || v_agent_label
      || ' (' || v_actor_name || ')'
      || ' · ပြန် ' || old.returned_qty || ' ဗူး'
      || case when v_reason is not null then ' · အကြောင်းရင်း: ' || v_reason else '' end;
  else
    v_om_body := 'ရေပို့မှတ်တမ်း ဖျက်သိမ်း — ' || v_agent_label
      || ' (' || v_actor_name || ')'
      || ' · ပို့ ' || old.delivered_qty || ' ဗူး · ပြန် ' || old.returned_qty || ' ဗူး'
      || ' · ကျသင့်ငွေ ' || to_char(old.amount, 'FM999,999,999,999') || ' ကျပ်'
      || ' · လက်ခံငွေ ' || to_char(v_total_cash, 'FM999,999,999,999') || ' ကျပ်'
      || case when v_reason is not null then ' · အကြောင်းရင်း: ' || v_reason else '' end;
  end if;

  for v_recip in select public.om_recipients(v_actor) loop
    perform public.insert_notification(
      v_recip, 'entry_delete',
      case when old.delivered_qty = 0
           then 'ဗူးခွံပြန်ယူ မှတ်တမ်း ဖျက်သိမ်း'
           else 'ရေပို့မှတ်တမ်း ဖျက်သိမ်း' end,
      v_om_body, '/entries', 'high', 'entry_delete:' || old.id
    );
  end loop;

  -- Part D: ONE agent cancellation notice with exact post-cascade balance.
  if old.agent_id is not null then
    select id into v_agent_user
      from public.profiles
     where agent_id = old.agent_id and active and id is distinct from v_actor
     limit 1;
    if v_agent_user is not null then
      -- Account for any linked payments not yet removed by the RI cascade
      -- trigger so resulting balance is exact regardless of trigger order.
      select coalesce(sum(amount), 0) into v_linked_rem
        from public.agent_payments where source_entry_id = old.id;
      v_new_balance := public.agent_outstanding(old.agent_id) + v_linked_rem;

      if old.delivered_qty = 0 then
        v_cancel_body := old.entry_date::text || ' — ဗူးခွံပြန်အပ် ' || old.returned_qty
          || ' ဗူး မှတ်တမ်းကို ဖျက်သိမ်းပြီးပါပြီ · ' || public.format_balance_mmk(v_new_balance);
      else
        v_cancel_body := old.entry_date::text || ' — ပို့ ' || old.delivered_qty
          || ' ဗူး · ပြန် ' || old.returned_qty || ' ဗူး · လက်ခံငွေ '
          || to_char(v_total_cash, 'FM999,999,999,999')
          || ' ကျပ် မှတ်တမ်းကို ဖျက်သိမ်းပြီးပါပြီ · ' || public.format_balance_mmk(v_new_balance);
      end if;

      perform public.insert_notification(
        v_agent_user, 'receipt', 'မှတ်တမ်း ဖျက်သိမ်း', v_cancel_body,
        '/my', 'normal', 'entry_delete:' || old.id
      );
    end if;
  end if;

  return old;
end $$;

revoke all on function public.notify_on_entry_change() from public, anon, authenticated;

drop trigger if exists entries_notify_change on public.daily_entries;
create trigger entries_notify_change
  after update or delete on public.daily_entries
  for each row execute function public.notify_on_entry_change();

-- 3) agent_payments AFTER UPDATE OR DELETE (standalone only; skips
--    edit_daily_entry rewrites and entry-delete cascades).
create or replace function public.notify_on_payment_change() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_actor       uuid := auth.uid();
  v_actor_name  text;
  v_agent_label text;
  v_changes     text[] := '{}';
  v_reason      text;
  v_om_body     text;
  v_recip       uuid;
begin
  if coalesce(current_setting('wf.suppress_payment_notify', true), '') = '1' then
    return coalesce(new, old);
  end if;

  if tg_op = 'UPDATE' then
    if old.source_entry_id is not null then
      return new;
    end if;

    -- Ignore pure change_reason pre-delete stamps.
    if new.amount is not distinct from old.amount
       and new.method is not distinct from old.method
       and new.kind is not distinct from old.kind
       and new.received_by is not distinct from old.received_by
       and new.notes is not distinct from old.notes then
      return new;
    end if;

    v_actor_name := coalesce(public.profile_display_label(v_actor), '—');
    v_agent_label := coalesce(
      new.agent_name,
      (select name from public.agents where id = new.agent_id),
      '—'
    );
    if old.amount <> new.amount then
      v_changes := array_append(v_changes,
        'ပမာဏ ' || to_char(old.amount, 'FM999,999,999,999')
          || '→' || to_char(new.amount, 'FM999,999,999,999') || ' ကျပ်');
    end if;
    if old.method is distinct from new.method then
      v_changes := array_append(v_changes, old.method || '→' || new.method);
    end if;
    v_reason := nullif(btrim(coalesce(new.change_reason, '')), '');

    v_om_body := 'ငွေကောက်ခံမှု ပြင်ဆင် — ' || v_agent_label
      || ' (' || v_actor_name || ')'
      || case when array_length(v_changes, 1) > 0
              then ' · ' || array_to_string(v_changes, ' · ')
              else '' end
      || case when v_reason is not null then ' · အကြောင်းရင်း: ' || v_reason else '' end;

    for v_recip in select public.om_recipients(v_actor) loop
      perform public.insert_notification(
        v_recip, 'payment_edit', 'ငွေကောက်ခံမှု ပြင်ဆင်',
        v_om_body, '/payments', 'high', 'payment_edit:' || new.id
      );
    end loop;

    return new;
  end if;

  -- DELETE: skip cascaded deletes of entry-linked payments.
  if old.source_entry_id is not null then
    return old;
  end if;

  v_actor_name := coalesce(public.profile_display_label(v_actor), '—');
  v_agent_label := coalesce(
    old.agent_name,
    (select name from public.agents where id = old.agent_id),
    '—'
  );
  v_reason := nullif(btrim(coalesce(old.change_reason, '')), '');

  v_om_body := 'ငွေကောက်ခံမှု ဖျက်သိမ်း — ' || v_agent_label
    || ' (' || v_actor_name || ')'
    || ' · ' || to_char(old.amount, 'FM999,999,999,999') || ' ကျပ်'
    || ' (' || old.payment_date::text || ')'
    || case when v_reason is not null then ' · အကြောင်းရင်း: ' || v_reason else '' end;

  for v_recip in select public.om_recipients(v_actor) loop
    perform public.insert_notification(
      v_recip, 'payment_delete', 'ငွေကောက်ခံမှု ဖျက်သိမ်း',
      v_om_body, '/payments', 'high', 'payment_delete:' || old.id
    );
  end loop;

  return old;
end $$;

revoke all on function public.notify_on_payment_change() from public, anon, authenticated;

drop trigger if exists payments_notify_change on public.agent_payments;
create trigger payments_notify_change
  after update or delete on public.agent_payments
  for each row execute function public.notify_on_payment_change();

-- 4) expenses AFTER UPDATE OR DELETE
create or replace function public.notify_on_expense_change() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_actor      uuid := auth.uid();
  v_actor_name text;
  v_changes    text[] := '{}';
  v_reason     text;
  v_om_body    text;
  v_recip      uuid;
begin
  if tg_op = 'UPDATE' then
    -- Ignore pure change_reason pre-delete stamps.
    if new.title is not distinct from old.title
       and new.amount is not distinct from old.amount
       and new.category_id is not distinct from old.category_id
       and new.notes is not distinct from old.notes then
      return new;
    end if;

    v_actor_name := coalesce(public.profile_display_label(v_actor), '—');
    if old.amount <> new.amount then
      v_changes := array_append(v_changes,
        'ပမာဏ ' || to_char(old.amount, 'FM999,999,999,999')
          || '→' || to_char(new.amount, 'FM999,999,999,999') || ' ကျပ်');
    end if;
    if old.title is distinct from new.title then
      v_changes := array_append(v_changes, old.title || '→' || new.title);
    end if;
    v_reason := nullif(btrim(coalesce(new.change_reason, '')), '');

    v_om_body := 'အသုံးစရိတ် ပြင်ဆင် — ' || coalesce(new.title, '—')
      || ' (' || v_actor_name || ')'
      || case when array_length(v_changes, 1) > 0
              then ' · ' || array_to_string(v_changes, ' · ')
              else '' end
      || case when v_reason is not null then ' · အကြောင်းရင်း: ' || v_reason else '' end;

    for v_recip in select public.om_recipients(v_actor) loop
      perform public.insert_notification(
        v_recip, 'expense_edit', 'အသုံးစရိတ် ပြင်ဆင်',
        v_om_body, '/expenses', 'high', 'expense_edit:' || new.id
      );
    end loop;

    return new;
  end if;

  -- DELETE branch
  v_actor_name := coalesce(public.profile_display_label(v_actor), '—');
  v_reason := nullif(btrim(coalesce(old.change_reason, '')), '');

  v_om_body := 'အသုံးစရိတ် ဖျက်သိမ်း — ' || coalesce(old.title, '—')
    || ' (' || v_actor_name || ')'
    || ' · ' || to_char(old.amount, 'FM999,999,999,999') || ' ကျပ်'
    || ' (' || old.expense_date::text || ')'
    || case when v_reason is not null then ' · အကြောင်းရင်း: ' || v_reason else '' end;

  for v_recip in select public.om_recipients(v_actor) loop
    perform public.insert_notification(
      v_recip, 'expense_delete', 'အသုံးစရိတ် ဖျက်သိမ်း',
      v_om_body, '/expenses', 'high', 'expense_delete:' || old.id
    );
  end loop;

  return old;
end $$;

revoke all on function public.notify_on_expense_change() from public, anon, authenticated;

drop trigger if exists expenses_notify_change on public.expenses;
create trigger expenses_notify_change
  after update or delete on public.expenses
  for each row execute function public.notify_on_expense_change();
-- END MIGRATION: 0054_package_b.sql
-- BEGIN MIGRATION: 0055_package_c.sql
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
-- END MIGRATION: 0055_package_c.sql

-- BEGIN MIGRATION: 0056_agent_monitor.sql
-- monitor_v2_helpers.sql — performance helpers for agent_bottle_monitor().
-- v2.1: binary-search point lookups + tiny slice scans instead of full-array
-- passes per anchor. Same definitions/outputs as v2.

create or replace function public._monitor_point_idx(
  p_dts    date[],
  p_target date
)
returns integer
language plpgsql
immutable
as $$
declare
  lo integer := 1;
  hi integer := coalesce(array_length(p_dts, 1), 0);
  mid integer;
begin
  -- last index i with p_dts[i] <= p_target; 0 when none
  if hi = 0 or p_target is null or p_dts[1] > p_target then
    return 0;
  end if;
  while lo < hi loop
    mid := (lo + hi + 1) / 2;
    if p_dts[mid] <= p_target then lo := mid; else hi := mid - 1; end if;
  end loop;
  return lo;
end $$;

create or replace function public._monitor_inputs_at(
  p_first     date,
  p_dts       date[],
  p_cum_h     integer[],
  p_cum_del   integer[],
  p_cum_ret   integer[],
  p_cum_deld  integer[],
  p_at        date
)
returns table (
  h_at        integer,
  hf_now      integer,
  hf_14       integer,
  hf_28       integer,
  d_28        integer,
  del_days_28 integer,
  d_14        integer,
  r_14        integer,
  db14_28     numeric
)
language plpgsql
immutable
as $$
declare
  i_d    integer;  -- point idx at p_at
  i_6    integer;  -- p_at - 6
  i_14   integer;  -- p_at - 14
  i_20   integer;  -- p_at - 20
  i_28   integer;  -- p_at - 28
  i_34   integer;  -- p_at - 34
  i_42   integer;  -- p_at - 42
  j      integer;
  wmin   integer;
  ph_6   integer;
  ph_20  integer;
  ph_34  integer;
begin
  if p_first is null or p_at is null or coalesce(array_length(p_dts, 1), 0) = 0 then
    h_at := 0; hf_now := null; hf_14 := null; hf_28 := null;
    d_28 := 0; del_days_28 := 0; d_14 := 0; r_14 := 0; db14_28 := 0;
    return next; return;
  end if;

  i_d  := public._monitor_point_idx(p_dts, p_at);
  i_6  := public._monitor_point_idx(p_dts, p_at - 6);
  i_14 := public._monitor_point_idx(p_dts, p_at - 14);
  i_20 := public._monitor_point_idx(p_dts, p_at - 20);
  i_28 := public._monitor_point_idx(p_dts, p_at - 28);
  i_34 := public._monitor_point_idx(p_dts, p_at - 34);
  i_42 := public._monitor_point_idx(p_dts, p_at - 42);

  h_at := case when i_d = 0 then 0 else p_cum_h[i_d] end;

  -- H_floor(p_at): min over [p_at-6, p_at] of the H step function
  if p_at < p_first + 6 then
    hf_now := null;
  else
    ph_6 := case when i_6 = 0 then 0 else p_cum_h[i_6] end;
    wmin := ph_6;
    for j in (i_6 + 1) .. i_d loop
      if p_cum_h[j] < wmin then wmin := p_cum_h[j]; end if;
    end loop;
    hf_now := wmin;
  end if;

  -- H_floor(p_at - 14)
  if (p_at - 14) < p_first + 6 then
    hf_14 := null;
  else
    ph_20 := case when i_20 = 0 then 0 else p_cum_h[i_20] end;
    wmin := ph_20;
    for j in (i_20 + 1) .. i_14 loop
      if p_cum_h[j] < wmin then wmin := p_cum_h[j]; end if;
    end loop;
    hf_14 := wmin;
  end if;

  -- H_floor(p_at - 28)
  if (p_at - 28) < p_first + 6 then
    hf_28 := null;
  else
    ph_34 := case when i_34 = 0 then 0 else p_cum_h[i_34] end;
    wmin := ph_34;
    for j in (i_34 + 1) .. i_28 loop
      if p_cum_h[j] < wmin then wmin := p_cum_h[j]; end if;
    end loop;
    hf_28 := wmin;
  end if;

  d_28        := (case when i_d = 0 then 0 else p_cum_del[i_d] end)
               - (case when i_28 = 0 then 0 else p_cum_del[i_28] end);
  del_days_28 := (case when i_d = 0 then 0 else p_cum_deld[i_d] end)
               - (case when i_28 = 0 then 0 else p_cum_deld[i_28] end);
  d_14        := (case when i_d = 0 then 0 else p_cum_del[i_d] end)
               - (case when i_14 = 0 then 0 else p_cum_del[i_14] end);
  r_14        := (case when i_d = 0 then 0 else p_cum_ret[i_d] end)
               - (case when i_14 = 0 then 0 else p_cum_ret[i_14] end);
  db14_28     := ((case when i_28 = 0 then 0 else p_cum_del[i_28] end)
               - (case when i_42 = 0 then 0 else p_cum_del[i_42] end))::numeric / 14.0;
  return next;
end $$;

create or replace function public._monitor_quiet_at(
  p_first   date,
  p_ret_dts date[],
  p_at      date
)
returns table (
  last_ret date,
  gap_base numeric
)
language plpgsql
immutable
as $$
declare
  n       integer := coalesce(array_length(p_ret_dts, 1), 0);
  i_last  integer;
  i_lo    integer;
  j       integer;
  gaps    numeric[] := '{}';
  med     numeric := null;
begin
  last_ret := null;
  gap_base := 5.0;
  if p_first is null or p_at is null or n = 0 then
    return next; return;
  end if;
  i_last := public._monitor_point_idx(p_ret_dts, p_at);
  if i_last = 0 then
    return next; return;
  end if;
  last_ret := p_ret_dts[i_last];
  -- gaps between consecutive return dates inside [max(first+14, at-90), at]
  i_lo := public._monitor_point_idx(p_ret_dts, greatest(p_first + 14, p_at - 90) - 1);
  for j in (i_lo + 2) .. i_last loop
    gaps := gaps || ((p_ret_dts[j] - p_ret_dts[j - 1])::numeric);
  end loop;
  if array_length(gaps, 1) is not null then
    select percentile_cont(0.5) within group (order by g) into med from unnest(gaps) as g;
    gap_base := greatest(5.0::numeric, coalesce(med, 5.0::numeric));
  end if;
  return next;
end $$;

revoke all on function public._monitor_point_idx(date[], date) from public, anon, authenticated;
revoke all on function public._monitor_inputs_at(date, date[], integer[], integer[], integer[], integer[], date) from public, anon, authenticated;
revoke all on function public._monitor_quiet_at(date, date[], date) from public, anon, authenticated;

-- 0056_agent_monitor.sql — Agent Monitor v1 (bottle-leak early detection).
--
-- Internals (v2, performance): per-agent cumulative series are aggregated
-- ONCE into arrays; all window/floor/bucket inputs for the 6 weekly eval
-- offsets come from two small IMMUTABLE array helpers (_monitor_inputs_at,
-- _monitor_quiet_at). Same signature, gate, math and outputs as v1 — the
-- first CTE version took ~79s on 13k entries (correlated subqueries per
-- offset), over PostgREST's statement timeout.
--
-- Scope:
--   * ZERO new tables, ZERO triggers, ZERO cron changes.
--   * ONE read-only SECURITY DEFINER RPC: public.agent_bottle_monitor()
--       - Owner/Manager only (is_owner_manager() gate, raises 'not_authorized').
--       - Returns one row per active, unclosed agent (closed_at IS NULL AND active = true),
--         including agents with zero entries (GREY factual card).
--       - Paused agents (active = false AND closed_at IS NULL AND held > 0) are returned
--         in paused_holding jsonb (same array on every row) for the collapsed footer.
--       - Evaluates locked v1 math at T = Asia/Yangon today, plus T-7..T-35 internally
--         for weekly confirmation/smoothing and the 4-week breakdown (weeks jsonb).

create or replace function public.agent_bottle_monitor()
returns table (
  agent_id         uuid,
  code             text,
  name             text,
  active           boolean,
  first_entry_date date,
  age_days         integer,
  held             integer,
  dep_bottles      integer,
  capacity_pct     numeric,
  d_28             integer,
  h_floor          integer,
  s_drift          integer,
  s_float          integer,
  s_quiet          integer,
  eff_pct          integer,
  colour           text,
  driver           text,
  days_quiet       integer,
  last_return_date date,
  clean_buckets    integer,
  weeks            jsonb,
  paused_holding   jsonb,
  total_delivered  integer,
  total_returned   integer
)
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_today date := (now() at time zone 'Asia/Yangon')::date;
begin
  if not public.is_owner_manager() then
    raise exception 'not_authorized'
      using errcode = '42501';
  end if;

  return query
  with
  -- 1) Active unclosed agents (main list)
  active_agents as (
    select a.id as agent_id,
           a.code,
           a.name,
           a.active
      from public.agents a
     where a.closed_at is null
       and a.active = true
  ),

  -- 2) Paused unclosed agents holding > 0 bottles (footer list, attached to every row)
  paused_list as (
    select coalesce(
             jsonb_agg(
               jsonb_build_object(
                 'id',   p.id,
                 'code', p.code,
                 'name', p.name,
                 'held', p.held
               )
               order by p.held desc, p.name asc
             ),
             '[]'::jsonb
           ) as paused_json
      from (
        select a.id,
               a.code,
               a.name,
               public.agent_held(a.id) as held
          from public.agents a
         where a.closed_at is null
           and not a.active
           and public.agent_held(a.id) > 0
      ) p
  ),

  -- 3) Per-agent entry aggregates (first_entry_date, since-start totals, deposit bottles)
  agent_meta as (
    select aa.agent_id,
           aa.code,
           aa.name,
           aa.active,
           (select min(e.entry_date) from public.daily_entries e where e.agent_id = aa.agent_id) as first_entry_date,
           coalesce((select sum(e.delivered_qty)::integer from public.daily_entries e where e.agent_id = aa.agent_id), 0) as total_delivered,
           coalesce((select sum(e.returned_qty)::integer  from public.daily_entries e where e.agent_id = aa.agent_id), 0) as total_returned,
           coalesce((select sum(d.bottles)::integer       from public.agent_deposits d where d.agent_id = aa.agent_id), 0) as dep_bottles,
           public.agent_held(aa.agent_id) as held_today
      from active_agents aa
  ),

  -- 4) Daily per-agent movement base: net held delta (mirrors public.agent_held
  --    exactly) plus delivered/returned quantities for flow windows.
  daily_base as materialized (
    select x.agent_id,
           x.dt,
           sum(x.delta)::integer   as net_delta,
           sum(x.del_qty)::integer as del_qty,
           sum(x.ret_qty)::integer as ret_qty
      from (
        select e.agent_id, e.entry_date as dt,
               (e.delivered_qty - e.returned_qty)::integer as delta,
               e.delivered_qty::integer as del_qty,
               e.returned_qty::integer  as ret_qty
          from public.daily_entries e
          join active_agents aa on aa.agent_id = e.agent_id
        union all
        select dc.agent_id, dc.charge_date as dt, (-dc.qty)::integer as delta, 0, 0
          from public.agent_damage_charges dc
          join active_agents aa on aa.agent_id = dc.agent_id
         where dc.destroys_bottle
        union all
        select s.agent_id, s.settle_date as dt,
               (-(s.returned_bottles + s.missing_bottles))::integer as delta, 0, 0
          from public.agent_settlements s
          join active_agents aa on aa.agent_id = s.agent_id
        union all
        select fe.agent_id, fe.event_date as dt, fe.qty::integer as delta, 0, 0
          from public.fleet_events fe
          join active_agents aa on aa.agent_id = fe.agent_id
         where fe.kind = 'agent_loss_waived'
      ) x
     group by x.agent_id, x.dt
  ),

  -- 5) One cumulative series per agent stored as parallel arrays (computed ONCE).
  --    The *_f columns accumulate only flow days on/after first_entry_date + 14,
  --    so any post-Day-14 window sum is a difference of two point lookups.
  series_arrays as materialized (
    select s.agent_id,
           array_agg(s.dt order by s.dt)         as dts,
           array_agg(s.cum_h order by s.dt)      as cum_h,
           array_agg(s.cum_del_f order by s.dt)  as cum_del,
           array_agg(s.cum_ret_f order by s.dt)  as cum_ret,
           array_agg(s.cum_deld_f order by s.dt) as cum_deld
      from (
        select db.agent_id,
               db.dt,
               (sum(db.net_delta) over w)::integer as cum_h,
               (sum(case when db.dt >= am.first_entry_date + 14 then db.del_qty else 0 end) over w)::integer as cum_del_f,
               (sum(case when db.dt >= am.first_entry_date + 14 then db.ret_qty else 0 end) over w)::integer as cum_ret_f,
               (sum(case when db.dt >= am.first_entry_date + 14 and db.del_qty > 0 then 1 else 0 end) over w)::integer as cum_deld_f
          from daily_base db
          join agent_meta am on am.agent_id = db.agent_id
        window w as (partition by db.agent_id order by db.dt
                     rows between unbounded preceding and current row)
      ) s
     group by s.agent_id
  ),

  -- 6) Return dates per agent (every date with returned_qty > 0)
  ret_arrays as materialized (
    select db.agent_id,
           array_agg(db.dt order by db.dt) as ret_dts
      from daily_base db
     where db.ret_qty > 0
     group by db.agent_id
  ),

  -- 7) Fixed non-overlapping 28-day buckets starting at first_entry_date + 14:
  --    bucket k = [first + 14 + 28*k, first + 41 + 28*k]; complete for T when b_end < T.
  bucket_grid as (
    select am.agent_id,
           am.first_entry_date,
           (am.first_entry_date + 41 + 28 * gs.k)::date as b_end
      from agent_meta am
      cross join lateral generate_series(
        0,
        greatest(-1, ((v_today - (am.first_entry_date + 42)) / 28))
      ) as gs(k)
     where am.first_entry_date is not null
       and (am.first_entry_date + 41 + 28 * gs.k) < v_today
  ),

  -- 8) Bucket metrics via the array helper (definitions identical to v1)
  bucket_metrics as (
    select bg.agent_id,
           bg.first_entry_date,
           bg.b_end,
           (bg.b_end - bg.first_entry_date)::integer as b_age,
           inp.d_28,
           inp.del_days_28,
           (inp.d_14::numeric / 14.0) as db14_now,
           inp.db14_28,
           inp.hf_now,
           inp.hf_14,
           inp.hf_28
      from bucket_grid bg
      join series_arrays sa on sa.agent_id = bg.agent_id
      cross join lateral public._monitor_inputs_at(
        bg.first_entry_date, sa.dts, sa.cum_h, sa.cum_del, sa.cum_ret, sa.cum_deld, bg.b_end
      ) inp
  ),

  -- 9) Qualifying non-recursive clean buckets + bucket FloatDays
  clean_bucket_pool as (
    select bm.agent_id,
           bm.b_end,
           (bm.hf_now::numeric / (bm.d_28::numeric / 28.0)) as float_days
      from bucket_metrics bm
     where bm.d_28 >= 100
       and bm.del_days_28 >= 4
       and bm.hf_now is not null
       and bm.hf_now >= 20
       and (
         -- Standalone local S_drift(b_end): inactive for non-low-volume reason
         -- (e.g. bucket k=0 where age=41 < 42) counts as >= 80.
         bm.b_age < 42
         or bm.hf_14 is null
         or bm.hf_28 is null
         or (bm.hf_now - bm.hf_28) < greatest(20, round(0.03 * bm.d_28)::integer)
         or (
              bm.db14_now > 0
              and bm.db14_28 > 0
              and (bm.hf_now::numeric / bm.db14_now) < 1.15 * (bm.hf_28::numeric / bm.db14_28)
            )
         or (bm.db14_28 = 0 and bm.db14_now > 0)
         or not (bm.hf_now > bm.hf_14 and bm.hf_14 > bm.hf_28)
         or ((bm.hf_now - bm.hf_28)::numeric / bm.d_28::numeric) <= 0.015
         or least(
              100,
              greatest(
                0,
                round(100.0 - 10.0 * (100.0 * ((bm.hf_now - bm.hf_28)::numeric / bm.d_28::numeric) - 1.5))::integer
              )
            ) >= 80
       )
  ),

  -- 10) Six weekly evaluation offsets per agent:
  --     w = 0 (T), 1 (T-7), 2 (T-14), 3 (T-21), 4 (T-28), 5 (T-35).
  --     Needed so T, T-7, T-14, T-21 each have full (D, D-7, D-14) confirmation history.
  eval_grid as (
    select am.agent_id,
           am.first_entry_date,
           am.held_today,
           gs.w as week_idx,
           (v_today - 7 * gs.w)::date as eval_date,
           case when am.first_entry_date is null then null
                else ((v_today - 7 * gs.w) - am.first_entry_date)::integer
           end as age_days
      from agent_meta am
      cross join generate_series(0, 5) as gs(w)
  ),

  -- 11) Raw per-date inputs at each of the 6 weekly eval dates (array helpers)
  eval_inputs as (
    select eg.agent_id,
           eg.first_entry_date,
           eg.week_idx,
           eg.eval_date,
           eg.age_days,
           case when eg.week_idx = 0 then eg.held_today
                when eg.first_entry_date is null or eg.eval_date < eg.first_entry_date then 0
                else coalesce(inp.h_at, 0)
           end as held_at_d,
           coalesce(inp.d_28, 0)        as d_28,
           coalesce(inp.del_days_28, 0) as del_days_28,
           coalesce(inp.d_14, 0)        as d_14,
           coalesce(inp.r_14, 0)        as r_14,
           coalesce(inp.db14_28, 0::numeric) as db14_28,
           inp.hf_now,
           inp.hf_14,
           inp.hf_28,
           q.last_ret as last_ret_date,
           coalesce(q.gap_base, 5.0::numeric) as gap_base,
           coalesce(cb.clean_count, 0) as clean_count,
           cb.min3_avg
      from eval_grid eg
      left join series_arrays sa on sa.agent_id = eg.agent_id
      left join ret_arrays ra on ra.agent_id = eg.agent_id
      left join lateral public._monitor_inputs_at(
        eg.first_entry_date, sa.dts, sa.cum_h, sa.cum_del, sa.cum_ret, sa.cum_deld, eg.eval_date
      ) inp on eg.first_entry_date is not null
      left join lateral public._monitor_quiet_at(
        eg.first_entry_date, ra.ret_dts, eg.eval_date
      ) q on eg.first_entry_date is not null
      left join lateral (
        select count(*)::integer as clean_count,
               avg(sub.float_days) filter (where sub.rn <= 3) as min3_avg
          from (
            select cbp.float_days,
                   row_number() over (order by cbp.float_days asc, cbp.b_end asc) as rn
              from clean_bucket_pool cbp
             where cbp.agent_id = eg.agent_id
               and cbp.b_end < eg.eval_date
          ) sub
      ) cb on true
  ),

  -- 12) Compute raw per-date sub-scores (S_drift, S_float post-C1/pre-B2, S_quiet)
  eval_scores as (
    select ei.*,
           case when ei.first_entry_date is null or ei.eval_date < ei.first_entry_date then null
                else (ei.eval_date - coalesce(ei.last_ret_date, ei.first_entry_date))::integer
           end as days_quiet_at_d,
           case when ei.hf_now is not null and ei.hf_28 is not null
                then (ei.hf_now - ei.hf_28)::integer
                else null
           end as delta_h_28,
           case when ei.min3_avg is not null and ei.clean_count >= 2
                then (1.30 * ei.min3_avg * (ei.d_28::numeric / 28.0))
                else null
           end as h_expected,
           -- S_quiet (active Day 14+, requires held >= 20; veto-only)
           case
             when ei.first_entry_date is null or ei.age_days < 14 or ei.held_at_d < 20 then null
             when (ei.eval_date - coalesce(ei.last_ret_date, ei.first_entry_date)) < ceil(1.5 * ei.gap_base) then 100
             when (ei.eval_date - coalesce(ei.last_ret_date, ei.first_entry_date)) < (3.0 * ei.gap_base) then 65
             else 40
           end as raw_s_quiet,
           -- S_drift (active Day 42+, requires D_28 >= 100 AND >= 4 delivery days)
           case
             when ei.first_entry_date is null or ei.age_days < 42
                  or ei.d_28 < 100 or ei.del_days_28 < 4 then null
             when ei.hf_now is null or ei.hf_14 is null or ei.hf_28 is null then 100
             when (ei.hf_now - ei.hf_28) < greatest(20, round(0.03 * ei.d_28)::integer) then 100
             when (ei.d_14::numeric / 14.0) > 0
                  and ei.db14_28 > 0
                  and (ei.hf_now::numeric / (ei.d_14::numeric / 14.0))
                      < 1.15 * (ei.hf_28::numeric / ei.db14_28) then 100
             when ei.db14_28 = 0 and (ei.d_14::numeric / 14.0) > 0 then 100
             when not (ei.hf_now > ei.hf_14 and ei.hf_14 > ei.hf_28) then 100
             when ((ei.hf_now - ei.hf_28)::numeric / ei.d_28::numeric) <= 0.015 then 100
             else least(
                    100,
                    greatest(
                      0,
                      round(100.0 - 10.0 * (100.0 * ((ei.hf_now - ei.hf_28)::numeric / ei.d_28::numeric) - 1.5))::integer
                    )
                  )
           end as raw_s_drift,
           -- Fast active-drain flag (C1)
           (
             ei.first_entry_date is not null
             and ei.age_days >= 98
             and ei.hf_now is not null
             and ei.hf_now >= 20
             and ei.clean_count >= 2
             and ei.hf_14 is not null
             and ei.hf_now::numeric <= 0.90 * ei.hf_14::numeric
             and ei.r_14 > ei.d_14
           ) as is_fast_drain,
           -- S_float (active Day 98+, NOT gated by D_28; includes C1 drain, pre-B2)
           case
             when ei.first_entry_date is null or ei.age_days < 98 or ei.hf_now is null then null
             when ei.hf_now < 20 then
               case when ei.d_28 >= 100 then 100 else null end
             when ei.clean_count < 2 or ei.min3_avg is null then null
             -- C1 fast drain
             when ei.hf_14 is not null
                  and ei.hf_now::numeric <= 0.90 * ei.hf_14::numeric
                  and ei.r_14 > ei.d_14 then 100
             -- C1 mild drain
             when ei.hf_14 is not null and ei.hf_now < ei.hf_14 then
               greatest(
                 60,
                 case
                   when ei.hf_now::numeric <= (1.30 * ei.min3_avg * (ei.d_28::numeric / 28.0)) then 100
                   else least(
                          100,
                          greatest(
                            0,
                            round(100.0 * (1.30 * ei.min3_avg * (ei.d_28::numeric / 28.0)) / ei.hf_now::numeric)::integer
                          )
                        )
                 end
               )
             -- Flat or rising floor
             else
               case
                 when ei.hf_now::numeric <= (1.30 * ei.min3_avg * (ei.d_28::numeric / 28.0)) then 100
                 else least(
                        100,
                        greatest(
                          0,
                          round(100.0 * (1.30 * ei.min3_avg * (ei.d_28::numeric / 28.0)) / ei.hf_now::numeric)::integer
                        )
                      )
               end
           end as raw_s_float
      from eval_inputs ei
  ),

  -- 13) Join each display week w in {0, 1, 2, 3} with w+1 (D-7) and w+2 (D-14)
  --     to apply confirmation/smoothing, B2 cap + collapse override, and display clamping.
  week_smoothed as (
    select s0.*,
           s1.raw_s_drift as d1_drift,
           s1.raw_s_float as d1_float,
           s1.clean_count as d1_clean_count,
           s2.raw_s_float as d2_float,
           -- Effective S_drift after 2-week Red & 2-week Yellow confirmation
           case
             when s0.raw_s_drift is null then null
             when s0.raw_s_drift < 55 then
               case
                 when s1.raw_s_drift is not null and s1.raw_s_drift < 55 then s0.raw_s_drift
                 when s1.raw_s_drift is not null and s1.raw_s_drift < 80 then 55
                 else 100
               end
             when s0.raw_s_drift < 80 then
               case
                 when s1.raw_s_drift is not null and s1.raw_s_drift < 80 then s0.raw_s_drift
                 else 100
               end
             else s0.raw_s_drift
           end as eff_drift,
           -- Effective S_float after B2 cap (with <25 twice collapse override),
           -- 2-week Red, and 3-week Yellow confirmation
           case
             when s0.raw_s_float is null then null
             -- B2 collapse override: clean_count < 4 and raw < 25 at D and D-7
             when s0.clean_count < 4
                  and s0.raw_s_float < 25
                  and s1.raw_s_float is not null
                  and s1.raw_s_float < 25 then s0.raw_s_float
             -- B2 cap when clean_count < 4 (without override): capped >= 55, still needs 3-wk Yellow
             when s0.clean_count < 4 then
               case
                 when greatest(55, s0.raw_s_float) < 80 then
                   case
                     when s1.raw_s_float is not null and s1.raw_s_float < 80
                          and s2.raw_s_float is not null and s2.raw_s_float < 80
                       then greatest(55, s0.raw_s_float)
                     else 100
                   end
                 else greatest(55, s0.raw_s_float)
               end
             -- Full S_float (clean_count >= 4)
             when s0.raw_s_float < 55 then
               case
                 when s1.raw_s_float is not null and s1.raw_s_float < 55
                      and (s1.clean_count >= 4 or s1.raw_s_float < 25)
                   then s0.raw_s_float
                 when s1.raw_s_float is not null and s1.raw_s_float < 80 then 55
                 else 100
               end
             when s0.raw_s_float < 80 then
               case
                 when s1.raw_s_float is not null and s1.raw_s_float < 80
                      and s2.raw_s_float is not null and s2.raw_s_float < 80
                   then s0.raw_s_float
                 else 100
               end
             else s0.raw_s_float
           end as eff_float
      from eval_scores s0
      left join eval_scores s1
        on s1.agent_id = s0.agent_id and s1.week_idx = s0.week_idx + 1
      left join eval_scores s2
        on s2.agent_id = s0.agent_id and s2.week_idx = s0.week_idx + 2
     where s0.week_idx <= 3
  ),

  -- 14) Combine effective sub-scores into (eff_pct, colour, driver) per week w in {0..3}
  week_final as (
    select ws.*,
           -- Effective headline percentage (NULL when GREY)
           case
             when ws.eff_drift is null and ws.eff_float is null then
               case when ws.raw_s_quiet is not null and ws.raw_s_quiet < 80
                    then ws.raw_s_quiet
                    else null
               end
             else
               least(
                 coalesce(ws.eff_drift, 100),
                 coalesce(ws.eff_float, 100),
                 coalesce(ws.raw_s_quiet, 100)
               )
           end as calc_eff_pct
      from week_smoothed ws
  ),

  week_labelled as (
    select wf.*,
           case
             when wf.calc_eff_pct is null then 'GREY'
             when wf.calc_eff_pct < 55    then 'RED'
             when wf.calc_eff_pct < 80    then 'YELLOW'
             else 'GREEN'
           end as calc_colour,
           case
             -- GREY reasons
             when wf.calc_eff_pct is null then
               case
                 when wf.first_entry_date is null or wf.age_days < 42 then 'စုဆောင်းနေဆဲ'
                 else 'ပို့အားနည်း'
               end
             -- RED / YELLOW limiting driver (quiet -> float -> drift tie-break)
             when wf.calc_eff_pct < 80 then
               case
                 when wf.raw_s_quiet is not null and wf.raw_s_quiet = wf.calc_eff_pct and wf.raw_s_quiet < 80
                   then 'ဗူးခွံ ပြန်မအပ်တာ ' || coalesce(wf.days_quiet_at_d, 0) || ' ရက်'
                 when wf.eff_float is not null and wf.eff_float = wf.calc_eff_pct and wf.eff_float < 80
                   then 'ကပ်ကျန်ဗူး ~'
                        || greatest(0, coalesce(wf.hf_now, 0) - coalesce(round(wf.h_expected)::integer, 0))
                        || ' ဗူး'
                 when wf.eff_drift is not null and wf.eff_drift = wf.calc_eff_pct and wf.eff_drift < 80
                   then 'ကိုင်ထားဗူး တက်နေသည် (+' || coalesce(wf.delta_h_28, 0) || ' ဗူး / ၂၈ ရက်)'
                 else ''
               end
             -- GREEN fast active drain note (C1)
             when wf.is_fast_drain then 'ဗူးခွံ ပြန်ဝင်နေဆဲ'
             else ''
           end as calc_driver
      from week_final wf
  ),

  -- 15) Pack 4-week breakdown jsonb [T, T-7, T-14, T-21]
  weeks_agg as (
    select wl.agent_id,
           jsonb_agg(
             jsonb_build_object(
               'date',   to_char(wl.eval_date, 'YYYY-MM-DD'),
               'pct',    wl.calc_eff_pct,
               'colour', wl.calc_colour
             )
             order by wl.week_idx asc
           ) as weeks_json
      from week_labelled wl
     group by wl.agent_id
  )

  select
    am.agent_id,
    am.code,
    am.name,
    am.active,
    am.first_entry_date,
    t0.age_days,
    am.held_today                                     as held,
    am.dep_bottles,
    case when am.dep_bottles > 0
         then round(am.held_today::numeric / am.dep_bottles::numeric, 4)
         else null
    end                                               as capacity_pct,
    t0.d_28,
    t0.hf_now                                         as h_floor,
    t0.raw_s_drift                                    as s_drift,
    t0.raw_s_float                                    as s_float,
    t0.raw_s_quiet                                    as s_quiet,
    t0.calc_eff_pct                                   as eff_pct,
    t0.calc_colour                                    as colour,
    t0.calc_driver                                    as driver,
    t0.days_quiet_at_d                                as days_quiet,
    t0.last_ret_date                                  as last_return_date,
    t0.clean_count                                    as clean_buckets,
    wa.weeks_json                                     as weeks,
    pl.paused_json                                    as paused_holding,
    am.total_delivered,
    am.total_returned
  from agent_meta am
  join week_labelled t0
    on t0.agent_id = am.agent_id and t0.week_idx = 0
  join weeks_agg wa
    on wa.agent_id = am.agent_id
  cross join paused_list pl
  order by am.code nulls last, am.name asc;
end $$;

revoke all on function public.agent_bottle_monitor() from public, anon;
grant execute on function public.agent_bottle_monitor() to authenticated;
-- END MIGRATION: 0056_agent_monitor.sql

-- BEGIN MIGRATION: 0057_agent_monitor_silence.sql
-- 0057_agent_monitor_silence.sql — Agent Monitor v1.1: Total Dock Silence Alert.
--
-- Scope:
--   * ZERO new tables, ZERO triggers, ZERO cron changes.
--   * Adds ONE small IMMUTABLE helper public._monitor_silence_at() using the
--     existing O(log N) binary-search helper public._monitor_point_idx().
--   * Extends public.agent_bottle_monitor() with 4 new columns ONLY:
--       op_days_silent integer
--       del_gap_28     numeric
--       silence_level  text   ('URGENT' | 'WATCH' | 'NONE')
--       silence_text   text   (neutral Burmese, '' when 'NONE'; day count = CALENDAR days since last activity — thresholds use operating days, the displayed count is what the owner counts)
--   * Existing 24 columns, math, v1 colour calibration, role gate, and v2.1
--     binary-search performance internals are preserved byte-identically.

create or replace function public._monitor_silence_at(
  p_op_dts   date[],
  p_del_dts  date[],
  p_last_act date,
  p_today    date,
  p_held     integer
)
returns table (
  op_days_silent integer,
  del_gap_28     numeric,
  silence_level  text,
  silence_text   text
)
language plpgsql
immutable
rows 1
as $$
declare
  i_t          integer;
  i_last_op    integer;
  i_del_hi     integer;
  i_del_lo     integer;
  j            integer;
  gaps         numeric[] := '{}';
  med          numeric   := null;
  v_gap        numeric;
  v_watch      integer;
  v_urgent     integer;
begin
  op_days_silent := 0;
  del_gap_28     := null;
  silence_level  := 'NONE';
  silence_text   := '';

  if p_last_act is null or p_today is null then
    return next;
    return;
  end if;

  -- Operating days in (last_activity_date, T] via O(log N) binary search.
  -- Factory-closed days (e.g. Thingyan) are absent from p_op_dts and add 0.
  i_t       := public._monitor_point_idx(p_op_dts, p_today);
  i_last_op := public._monitor_point_idx(p_op_dts, p_last_act);
  op_days_silent := greatest(0, i_t - i_last_op);

  -- Agent's own median gap (calendar days) between consecutive delivery dates
  -- in trailing 28 days anchored at last_activity_date: (last_act - 28, last_act].
  -- Fallback when fewer than 2 delivery dates exist in that window: 2.0 days.
  v_gap := 2.0;
  if coalesce(array_length(p_del_dts, 1), 0) >= 2 then
    i_del_hi := public._monitor_point_idx(p_del_dts, p_last_act);
    i_del_lo := public._monitor_point_idx(p_del_dts, p_last_act - 28);
    if i_del_hi - i_del_lo >= 2 then
      for j in (i_del_lo + 2) .. i_del_hi loop
        gaps := gaps || ((p_del_dts[j] - p_del_dts[j - 1])::numeric);
      end loop;
      if array_length(gaps, 1) is not null then
        select percentile_cont(0.5) within group (order by g)
          into med
          from unnest(gaps) as g;
        v_gap := greatest(1.0::numeric, coalesce(med, 2.0::numeric));
      end if;
    end if;
  end if;

  del_gap_28 := round(v_gap, 2);

  -- Gate: only active agents holding >= 20 bottles can trigger silence flags.
  if coalesce(p_held, 0) < 20 then
    return next;
    return;
  end if;

  v_watch  := greatest(4, ceil(3.0 * v_gap)::integer);
  v_urgent := greatest(7, ceil(5.0 * v_gap)::integer);

  if op_days_silent >= v_urgent then
    silence_level := 'URGENT';
    silence_text  := 'ရေမယူ/ဗူးမအပ်တာ ' || (p_today - p_last_act) || ' ရက်';
  elsif op_days_silent >= v_watch then
    silence_level := 'WATCH';
    silence_text  := 'ရေမယူ/ဗူးမအပ်တာ ' || (p_today - p_last_act) || ' ရက်';
  end if;

  return next;
end $$;

revoke all on function public._monitor_silence_at(date[], date[], date, date, integer) from public, anon, authenticated;

-- Tell the planner all three single-row helpers return 1 row (prevents 1000^3
-- cardinality blowup and avoids triggering multi-second LLVM JIT compilation).
alter function public._monitor_inputs_at(date, date[], integer[], integer[], integer[], integer[], date) rows 1;
alter function public._monitor_quiet_at(date, date[], date) rows 1;

-- Adding output columns to a RETURNS TABLE function requires DROP + CREATE.
drop function if exists public.agent_bottle_monitor();

create or replace function public.agent_bottle_monitor()
returns table (
  agent_id         uuid,
  code             text,
  name             text,
  active           boolean,
  first_entry_date date,
  age_days         integer,
  held             integer,
  dep_bottles      integer,
  capacity_pct     numeric,
  d_28             integer,
  h_floor          integer,
  s_drift          integer,
  s_float          integer,
  s_quiet          integer,
  eff_pct          integer,
  colour           text,
  driver           text,
  days_quiet       integer,
  last_return_date date,
  clean_buckets    integer,
  weeks            jsonb,
  paused_holding   jsonb,
  total_delivered  integer,
  total_returned   integer,
  op_days_silent   integer,
  del_gap_28       numeric,
  silence_level    text,
  silence_text     text
)
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_today date := (now() at time zone 'Asia/Yangon')::date;
begin
  if not public.is_owner_manager() then
    raise exception 'not_authorized'
      using errcode = '42501';
  end if;

  return query
  with
  -- 1) Active unclosed agents (main list)
  active_agents as (
    select a.id as agent_id,
           a.code,
           a.name,
           a.active
      from public.agents a
     where a.closed_at is null
       and a.active = true
  ),

  -- 2) Paused unclosed agents holding > 0 bottles (footer list, attached to every row)
  paused_list as (
    select coalesce(
             jsonb_agg(
               jsonb_build_object(
                 'id',   p.id,
                 'code', p.code,
                 'name', p.name,
                 'held', p.held
               )
               order by p.held desc, p.name asc
             ),
             '[]'::jsonb
           ) as paused_json
      from (
        select a.id,
               a.code,
               a.name,
               public.agent_held(a.id) as held
          from public.agents a
         where a.closed_at is null
           and not a.active
           and public.agent_held(a.id) > 0
      ) p
  ),

  -- 2b) Factory operating days <= v_today (any daily_entries row for ANY agent)
  op_days as materialized (
    select coalesce(array_agg(d.dt order by d.dt), '{}'::date[]) as op_dts
      from (
        select distinct e.entry_date as dt
          from public.daily_entries e
         where e.entry_date <= v_today
      ) d
  ),

  -- 3) Per-agent entry aggregates (first_entry_date, since-start totals, deposit bottles)
  agent_meta as (
    select aa.agent_id,
           aa.code,
           aa.name,
           aa.active,
           (select min(e.entry_date) from public.daily_entries e where e.agent_id = aa.agent_id) as first_entry_date,
           coalesce((select sum(e.delivered_qty)::integer from public.daily_entries e where e.agent_id = aa.agent_id), 0) as total_delivered,
           coalesce((select sum(e.returned_qty)::integer  from public.daily_entries e where e.agent_id = aa.agent_id), 0) as total_returned,
           coalesce((select sum(d.bottles)::integer       from public.agent_deposits d where d.agent_id = aa.agent_id), 0) as dep_bottles,
           public.agent_held(aa.agent_id) as held_today
      from active_agents aa
  ),

  -- 4) Daily per-agent movement base: net held delta (mirrors public.agent_held
  --    exactly) plus delivered/returned quantities for flow windows.
  daily_base as materialized (
    select x.agent_id,
           x.dt,
           sum(x.delta)::integer   as net_delta,
           sum(x.del_qty)::integer as del_qty,
           sum(x.ret_qty)::integer as ret_qty
      from (
        select e.agent_id, e.entry_date as dt,
               (e.delivered_qty - e.returned_qty)::integer as delta,
               e.delivered_qty::integer as del_qty,
               e.returned_qty::integer  as ret_qty
          from public.daily_entries e
          join active_agents aa on aa.agent_id = e.agent_id
        union all
        select dc.agent_id, dc.charge_date as dt, (-dc.qty)::integer as delta, 0, 0
          from public.agent_damage_charges dc
          join active_agents aa on aa.agent_id = dc.agent_id
         where dc.destroys_bottle
        union all
        select s.agent_id, s.settle_date as dt,
               (-(s.returned_bottles + s.missing_bottles))::integer as delta, 0, 0
          from public.agent_settlements s
          join active_agents aa on aa.agent_id = s.agent_id
        union all
        select fe.agent_id, fe.event_date as dt, fe.qty::integer as delta, 0, 0
          from public.fleet_events fe
          join active_agents aa on aa.agent_id = fe.agent_id
         where fe.kind = 'agent_loss_waived'
      ) x
     group by x.agent_id, x.dt
  ),

  -- 5) One cumulative series per agent stored as parallel arrays (computed ONCE).
  --    The *_f columns accumulate only flow days on/after first_entry_date + 14,
  --    so any post-Day-14 window sum is a difference of two point lookups.
  series_arrays as materialized (
    select s.agent_id,
           array_agg(s.dt order by s.dt)         as dts,
           array_agg(s.cum_h order by s.dt)      as cum_h,
           array_agg(s.cum_del_f order by s.dt)  as cum_del,
           array_agg(s.cum_ret_f order by s.dt)  as cum_ret,
           array_agg(s.cum_deld_f order by s.dt) as cum_deld
      from (
        select db.agent_id,
               db.dt,
               (sum(db.net_delta) over w)::integer as cum_h,
               (sum(case when db.dt >= am.first_entry_date + 14 then db.del_qty else 0 end) over w)::integer as cum_del_f,
               (sum(case when db.dt >= am.first_entry_date + 14 then db.ret_qty else 0 end) over w)::integer as cum_ret_f,
               (sum(case when db.dt >= am.first_entry_date + 14 and db.del_qty > 0 then 1 else 0 end) over w)::integer as cum_deld_f
          from daily_base db
          join agent_meta am on am.agent_id = db.agent_id
        window w as (partition by db.agent_id order by db.dt
                     rows between unbounded preceding and current row)
      ) s
     group by s.agent_id
  ),

  -- 6) Return dates per agent (every date with returned_qty > 0)
  ret_arrays as materialized (
    select db.agent_id,
           array_agg(db.dt order by db.dt) as ret_dts
      from daily_base db
     where db.ret_qty > 0
     group by db.agent_id
  ),

  -- 6b) Delivery dates & last activity date (delivered > 0 OR returned > 0) per agent
  act_arrays as materialized (
    select db.agent_id,
           coalesce(
             array_agg(db.dt order by db.dt) filter (where db.del_qty > 0 and db.dt <= v_today),
             '{}'::date[]
           ) as del_dts,
           max(db.dt) filter (where db.dt <= v_today and (db.del_qty > 0 or db.ret_qty > 0)) as last_act_date
      from daily_base db
     group by db.agent_id
  ),

  -- 7) Fixed non-overlapping 28-day buckets starting at first_entry_date + 14:
  --    bucket k = [first + 14 + 28*k, first + 41 + 28*k]; complete for T when b_end < T.
  bucket_grid as (
    select am.agent_id,
           am.first_entry_date,
           (am.first_entry_date + 41 + 28 * gs.k)::date as b_end
      from agent_meta am
      cross join lateral generate_series(
        0,
        greatest(-1, ((v_today - (am.first_entry_date + 42)) / 28))
      ) as gs(k)
     where am.first_entry_date is not null
       and (am.first_entry_date + 41 + 28 * gs.k) < v_today
  ),

  -- 8) Bucket metrics via the array helper (definitions identical to v1)
  bucket_metrics as (
    select bg.agent_id,
           bg.first_entry_date,
           bg.b_end,
           (bg.b_end - bg.first_entry_date)::integer as b_age,
           inp.d_28,
           inp.del_days_28,
           (inp.d_14::numeric / 14.0) as db14_now,
           inp.db14_28,
           inp.hf_now,
           inp.hf_14,
           inp.hf_28
      from bucket_grid bg
      join series_arrays sa on sa.agent_id = bg.agent_id
      cross join lateral public._monitor_inputs_at(
        bg.first_entry_date, sa.dts, sa.cum_h, sa.cum_del, sa.cum_ret, sa.cum_deld, bg.b_end
      ) inp
  ),

  -- 9) Qualifying non-recursive clean buckets + bucket FloatDays
  clean_bucket_pool as (
    select bm.agent_id,
           bm.b_end,
           (bm.hf_now::numeric / (bm.d_28::numeric / 28.0)) as float_days
      from bucket_metrics bm
     where bm.d_28 >= 100
       and bm.del_days_28 >= 4
       and bm.hf_now is not null
       and bm.hf_now >= 20
       and (
         -- Standalone local S_drift(b_end): inactive for non-low-volume reason
         -- (e.g. bucket k=0 where age=41 < 42) counts as >= 80.
         bm.b_age < 42
         or bm.hf_14 is null
         or bm.hf_28 is null
         or (bm.hf_now - bm.hf_28) < greatest(20, round(0.03 * bm.d_28)::integer)
         or (
              bm.db14_now > 0
              and bm.db14_28 > 0
              and (bm.hf_now::numeric / bm.db14_now) < 1.15 * (bm.hf_28::numeric / bm.db14_28)
            )
         or (bm.db14_28 = 0 and bm.db14_now > 0)
         or not (bm.hf_now > bm.hf_14 and bm.hf_14 > bm.hf_28)
         or ((bm.hf_now - bm.hf_28)::numeric / bm.d_28::numeric) <= 0.015
         or least(
              100,
              greatest(
                0,
                round(100.0 - 10.0 * (100.0 * ((bm.hf_now - bm.hf_28)::numeric / bm.d_28::numeric) - 1.5))::integer
              )
            ) >= 80
       )
  ),

  -- 10) Six weekly evaluation offsets per agent:
  --     w = 0 (T), 1 (T-7), 2 (T-14), 3 (T-21), 4 (T-28), 5 (T-35).
  --     Needed so T, T-7, T-14, T-21 each have full (D, D-7, D-14) confirmation history.
  eval_grid as (
    select am.agent_id,
           am.first_entry_date,
           am.held_today,
           gs.w as week_idx,
           (v_today - 7 * gs.w)::date as eval_date,
           case when am.first_entry_date is null then null
                else ((v_today - 7 * gs.w) - am.first_entry_date)::integer
           end as age_days
      from agent_meta am
      cross join generate_series(0, 5) as gs(w)
  ),

  -- 11) Raw per-date inputs at each of the 6 weekly eval dates (array helpers)
  eval_inputs as (
    select eg.agent_id,
           eg.first_entry_date,
           eg.week_idx,
           eg.eval_date,
           eg.age_days,
           case when eg.week_idx = 0 then eg.held_today
                when eg.first_entry_date is null or eg.eval_date < eg.first_entry_date then 0
                else coalesce(inp.h_at, 0)
           end as held_at_d,
           coalesce(inp.d_28, 0)        as d_28,
           coalesce(inp.del_days_28, 0) as del_days_28,
           coalesce(inp.d_14, 0)        as d_14,
           coalesce(inp.r_14, 0)        as r_14,
           coalesce(inp.db14_28, 0::numeric) as db14_28,
           inp.hf_now,
           inp.hf_14,
           inp.hf_28,
           q.last_ret as last_ret_date,
           coalesce(q.gap_base, 5.0::numeric) as gap_base,
           coalesce(cb.clean_count, 0) as clean_count,
           cb.min3_avg
      from eval_grid eg
      left join series_arrays sa on sa.agent_id = eg.agent_id
      left join ret_arrays ra on ra.agent_id = eg.agent_id
      left join lateral public._monitor_inputs_at(
        eg.first_entry_date, sa.dts, sa.cum_h, sa.cum_del, sa.cum_ret, sa.cum_deld, eg.eval_date
      ) inp on eg.first_entry_date is not null
      left join lateral public._monitor_quiet_at(
        eg.first_entry_date, ra.ret_dts, eg.eval_date
      ) q on eg.first_entry_date is not null
      left join lateral (
        select count(*)::integer as clean_count,
               avg(sub.float_days) filter (where sub.rn <= 3) as min3_avg
          from (
            select cbp.float_days,
                   row_number() over (order by cbp.float_days asc, cbp.b_end asc) as rn
              from clean_bucket_pool cbp
             where cbp.agent_id = eg.agent_id
               and cbp.b_end < eg.eval_date
          ) sub
      ) cb on true
  ),

  -- 12) Compute raw per-date sub-scores (S_drift, S_float post-C1/pre-B2, S_quiet)
  eval_scores as (
    select ei.*,
           case when ei.first_entry_date is null or ei.eval_date < ei.first_entry_date then null
                else (ei.eval_date - coalesce(ei.last_ret_date, ei.first_entry_date))::integer
           end as days_quiet_at_d,
           case when ei.hf_now is not null and ei.hf_28 is not null
                then (ei.hf_now - ei.hf_28)::integer
                else null
           end as delta_h_28,
           case when ei.min3_avg is not null and ei.clean_count >= 2
                then (1.30 * ei.min3_avg * (ei.d_28::numeric / 28.0))
                else null
           end as h_expected,
           -- S_quiet (active Day 14+, requires held >= 20; veto-only)
           case
             when ei.first_entry_date is null or ei.age_days < 14 or ei.held_at_d < 20 then null
             when (ei.eval_date - coalesce(ei.last_ret_date, ei.first_entry_date)) < ceil(1.5 * ei.gap_base) then 100
             when (ei.eval_date - coalesce(ei.last_ret_date, ei.first_entry_date)) < (3.0 * ei.gap_base) then 65
             else 40
           end as raw_s_quiet,
           -- S_drift (active Day 42+, requires D_28 >= 100 AND >= 4 delivery days)
           case
             when ei.first_entry_date is null or ei.age_days < 42
                  or ei.d_28 < 100 or ei.del_days_28 < 4 then null
             when ei.hf_now is null or ei.hf_14 is null or ei.hf_28 is null then 100
             when (ei.hf_now - ei.hf_28) < greatest(20, round(0.03 * ei.d_28)::integer) then 100
             when (ei.d_14::numeric / 14.0) > 0
                  and ei.db14_28 > 0
                  and (ei.hf_now::numeric / (ei.d_14::numeric / 14.0))
                      < 1.15 * (ei.hf_28::numeric / ei.db14_28) then 100
             when ei.db14_28 = 0 and (ei.d_14::numeric / 14.0) > 0 then 100
             when not (ei.hf_now > ei.hf_14 and ei.hf_14 > ei.hf_28) then 100
             when ((ei.hf_now - ei.hf_28)::numeric / ei.d_28::numeric) <= 0.015 then 100
             else least(
                    100,
                    greatest(
                      0,
                      round(100.0 - 10.0 * (100.0 * ((ei.hf_now - ei.hf_28)::numeric / ei.d_28::numeric) - 1.5))::integer
                    )
                  )
           end as raw_s_drift,
           -- Fast active-drain flag (C1)
           (
             ei.first_entry_date is not null
             and ei.age_days >= 98
             and ei.hf_now is not null
             and ei.hf_now >= 20
             and ei.clean_count >= 2
             and ei.hf_14 is not null
             and ei.hf_now::numeric <= 0.90 * ei.hf_14::numeric
             and ei.r_14 > ei.d_14
           ) as is_fast_drain,
           -- S_float (active Day 98+, NOT gated by D_28; includes C1 drain, pre-B2)
           case
             when ei.first_entry_date is null or ei.age_days < 98 or ei.hf_now is null then null
             when ei.hf_now < 20 then
               case when ei.d_28 >= 100 then 100 else null end
             when ei.clean_count < 2 or ei.min3_avg is null then null
             -- C1 fast drain
             when ei.hf_14 is not null
                  and ei.hf_now::numeric <= 0.90 * ei.hf_14::numeric
                  and ei.r_14 > ei.d_14 then 100
             -- C1 mild drain
             when ei.hf_14 is not null and ei.hf_now < ei.hf_14 then
               greatest(
                 60,
                 case
                   when ei.hf_now::numeric <= (1.30 * ei.min3_avg * (ei.d_28::numeric / 28.0)) then 100
                   else least(
                          100,
                          greatest(
                            0,
                            round(100.0 * (1.30 * ei.min3_avg * (ei.d_28::numeric / 28.0)) / ei.hf_now::numeric)::integer
                          )
                        )
                 end
               )
             -- Flat or rising floor
             else
               case
                 when ei.hf_now::numeric <= (1.30 * ei.min3_avg * (ei.d_28::numeric / 28.0)) then 100
                 else least(
                        100,
                        greatest(
                          0,
                          round(100.0 * (1.30 * ei.min3_avg * (ei.d_28::numeric / 28.0)) / ei.hf_now::numeric)::integer
                        )
                      )
               end
           end as raw_s_float
      from eval_inputs ei
  ),

  -- 13) Join each display week w in {0, 1, 2, 3} with w+1 (D-7) and w+2 (D-14)
  --     to apply confirmation/smoothing, B2 cap + collapse override, and display clamping.
  week_smoothed as (
    select s0.*,
           s1.raw_s_drift as d1_drift,
           s1.raw_s_float as d1_float,
           s1.clean_count as d1_clean_count,
           s2.raw_s_float as d2_float,
           -- Effective S_drift after 2-week Red & 2-week Yellow confirmation
           case
             when s0.raw_s_drift is null then null
             when s0.raw_s_drift < 55 then
               case
                 when s1.raw_s_drift is not null and s1.raw_s_drift < 55 then s0.raw_s_drift
                 when s1.raw_s_drift is not null and s1.raw_s_drift < 80 then 55
                 else 100
               end
             when s0.raw_s_drift < 80 then
               case
                 when s1.raw_s_drift is not null and s1.raw_s_drift < 80 then s0.raw_s_drift
                 else 100
               end
             else s0.raw_s_drift
           end as eff_drift,
           -- Effective S_float after B2 cap (with <25 twice collapse override),
           -- 2-week Red, and 3-week Yellow confirmation
           case
             when s0.raw_s_float is null then null
             -- B2 collapse override: clean_count < 4 and raw < 25 at D and D-7
             when s0.clean_count < 4
                  and s0.raw_s_float < 25
                  and s1.raw_s_float is not null
                  and s1.raw_s_float < 25 then s0.raw_s_float
             -- B2 cap when clean_count < 4 (without override): capped >= 55, still needs 3-wk Yellow
             when s0.clean_count < 4 then
               case
                 when greatest(55, s0.raw_s_float) < 80 then
                   case
                     when s1.raw_s_float is not null and s1.raw_s_float < 80
                          and s2.raw_s_float is not null and s2.raw_s_float < 80
                       then greatest(55, s0.raw_s_float)
                     else 100
                   end
                 else greatest(55, s0.raw_s_float)
               end
             -- Full S_float (clean_count >= 4)
             when s0.raw_s_float < 55 then
               case
                 when s1.raw_s_float is not null and s1.raw_s_float < 55
                      and (s1.clean_count >= 4 or s1.raw_s_float < 25)
                   then s0.raw_s_float
                 when s1.raw_s_float is not null and s1.raw_s_float < 80 then 55
                 else 100
               end
             when s0.raw_s_float < 80 then
               case
                 when s1.raw_s_float is not null and s1.raw_s_float < 80
                      and s2.raw_s_float is not null and s2.raw_s_float < 80
                   then s0.raw_s_float
                 else 100
               end
             else s0.raw_s_float
           end as eff_float
      from eval_scores s0
      left join eval_scores s1
        on s1.agent_id = s0.agent_id and s1.week_idx = s0.week_idx + 1
      left join eval_scores s2
        on s2.agent_id = s0.agent_id and s2.week_idx = s0.week_idx + 2
     where s0.week_idx <= 3
  ),

  -- 14) Combine effective sub-scores into (eff_pct, colour, driver) per week w in {0..3}
  week_final as (
    select ws.*,
           -- Effective headline percentage (NULL when GREY)
           case
             when ws.eff_drift is null and ws.eff_float is null then
               case when ws.raw_s_quiet is not null and ws.raw_s_quiet < 80
                    then ws.raw_s_quiet
                    else null
               end
             else
               least(
                 coalesce(ws.eff_drift, 100),
                 coalesce(ws.eff_float, 100),
                 coalesce(ws.raw_s_quiet, 100)
               )
           end as calc_eff_pct
      from week_smoothed ws
  ),

  week_labelled as (
    select wf.*,
           case
             when wf.calc_eff_pct is null then 'GREY'
             when wf.calc_eff_pct < 55    then 'RED'
             when wf.calc_eff_pct < 80    then 'YELLOW'
             else 'GREEN'
           end as calc_colour,
           case
             -- GREY reasons
             when wf.calc_eff_pct is null then
               case
                 when wf.first_entry_date is null or wf.age_days < 42 then 'စုဆောင်းနေဆဲ'
                 else 'ပို့အားနည်း'
               end
             -- RED / YELLOW limiting driver (quiet -> float -> drift tie-break)
             when wf.calc_eff_pct < 80 then
               case
                 when wf.raw_s_quiet is not null and wf.raw_s_quiet = wf.calc_eff_pct and wf.raw_s_quiet < 80
                   then 'ဗူးခွံ ပြန်မအပ်တာ ' || coalesce(wf.days_quiet_at_d, 0) || ' ရက်'
                 when wf.eff_float is not null and wf.eff_float = wf.calc_eff_pct and wf.eff_float < 80
                   then 'ကပ်ကျန်ဗူး ~'
                        || greatest(0, coalesce(wf.hf_now, 0) - coalesce(round(wf.h_expected)::integer, 0))
                        || ' ဗူး'
                 when wf.eff_drift is not null and wf.eff_drift = wf.calc_eff_pct and wf.eff_drift < 80
                   then 'ကိုင်ထားဗူး တက်နေသည် (+' || coalesce(wf.delta_h_28, 0) || ' ဗူး / ၂၈ ရက်)'
                 else ''
               end
             -- GREEN fast active drain note (C1)
             when wf.is_fast_drain then 'ဗူးခွံ ပြန်ဝင်နေဆဲ'
             else ''
           end as calc_driver
      from week_final wf
  ),

  -- 15) Pack 4-week breakdown jsonb [T, T-7, T-14, T-21]
  weeks_agg as (
    select wl.agent_id,
           jsonb_agg(
             jsonb_build_object(
               'date',   to_char(wl.eval_date, 'YYYY-MM-DD'),
               'pct',    wl.calc_eff_pct,
               'colour', wl.calc_colour
             )
             order by wl.week_idx asc
           ) as weeks_json
      from week_labelled wl
     group by wl.agent_id
  )

  select
    am.agent_id,
    am.code,
    am.name,
    am.active,
    am.first_entry_date,
    t0.age_days,
    am.held_today                                     as held,
    am.dep_bottles,
    case when am.dep_bottles > 0
         then round(am.held_today::numeric / am.dep_bottles::numeric, 4)
         else null
    end                                               as capacity_pct,
    t0.d_28,
    t0.hf_now                                         as h_floor,
    t0.raw_s_drift                                    as s_drift,
    t0.raw_s_float                                    as s_float,
    t0.raw_s_quiet                                    as s_quiet,
    t0.calc_eff_pct                                   as eff_pct,
    t0.calc_colour                                    as colour,
    t0.calc_driver                                    as driver,
    t0.days_quiet_at_d                                as days_quiet,
    t0.last_ret_date                                  as last_return_date,
    t0.clean_count                                    as clean_buckets,
    wa.weeks_json                                     as weeks,
    pl.paused_json                                    as paused_holding,
    am.total_delivered,
    am.total_returned,
    sil.op_days_silent,
    sil.del_gap_28,
    sil.silence_level,
    sil.silence_text
  from agent_meta am
  join week_labelled t0
    on t0.agent_id = am.agent_id and t0.week_idx = 0
  join weeks_agg wa
    on wa.agent_id = am.agent_id
  left join act_arrays aa2
    on aa2.agent_id = am.agent_id
  cross join op_days od
  cross join lateral public._monitor_silence_at(
    od.op_dts,
    coalesce(aa2.del_dts, '{}'::date[]),
    aa2.last_act_date,
    v_today,
    am.held_today
  ) sil
  cross join paused_list pl
  order by am.code nulls last, am.name asc;
end $$;

revoke all on function public.agent_bottle_monitor() from public, anon;
grant execute on function public.agent_bottle_monitor() to authenticated;
-- END MIGRATION: 0057_agent_monitor_silence.sql

-- BEGIN MIGRATION: 0058_pre_pilot_hardening.sql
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
-- END MIGRATION: 0058_pre_pilot_hardening.sql

-- BEGIN MIGRATION: 0059_pre_pilot_hardening_pack2.sql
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
-- END MIGRATION: 0059_pre_pilot_hardening_pack2.sql

-- BEGIN MIGRATION: 0060_home_perf_pack_a.sql
-- 0060_home_perf_pack_a.sql — Home Performance Pack A (DB-only).
--
-- Addresses Landmines 1 & 2 from docs/reports/owner-home-review-2026-12-02.md
-- (verified on code and live DB 2026-12-02):
--   A. Add date-leading and created_at indexes so HomePage's 30-second daily
--      queries and bottle_stock_summary()'s since-last-count query use index
--      scans instead of full sequential scans of daily_entries / agent_payments:
--        - daily_entries_date_created_idx  (entry_date desc, created_at asc, id asc)
--        - agent_payments_date_created_idx (payment_date desc, created_at asc, id asc)
--        - daily_entries_created_idx       (created_at desc)
--   B. Rewrite public.bottle_stock_summary() internals ONLY:
--        - Exact same signature, 17 return columns/types, security attributes,
--          grants, and is_owner_manager() gate (42501) as migration 0053.
--        - Replaces N+1 per-agent public.agent_held(a.id) scalar calls (plus
--          2 extra calls per paused agent) with single-pass set-based GROUP BY
--          agent_id CTEs mirroring agent_held() term for term.
--        - Uses daily_entries_created_idx for the since-last-count flow query.
--
-- Out of scope / untouched:
--   - public.agent_held(uuid) is NOT modified (13 other call sites depend on it).
--   - public.agent_bottle_monitor() and all other RPCs/triggers are untouched.

-- =========================================================================
-- A. Indexes
-- =========================================================================

create index if not exists daily_entries_date_created_idx
  on public.daily_entries (entry_date desc, created_at asc, id asc);

create index if not exists agent_payments_date_created_idx
  on public.agent_payments (payment_date desc, created_at asc, id asc);

create index if not exists daily_entries_created_idx
  on public.daily_entries (created_at desc);

-- =========================================================================
-- B. Set-based rewrite of public.bottle_stock_summary() (internals only)
-- =========================================================================

create or replace function public.bottle_stock_summary()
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
stable
security definer
set search_path = public
as $$
declare
  v_init         boolean := false;
  v_fleet        integer := 0;
  v_with_agents  integer := 0;
  v_last         public.bottle_counts%rowtype;
  v_has_last     boolean := false;
  v_open         public.bottle_counts%rowtype;
  v_has_open     boolean := false;
  v_since_del    integer := 0;
  v_since_ret    integer := 0;
  v_paused       jsonb := '[]'::jsonb;
begin
  if not public.is_owner_manager() then
    raise exception 'bottle_stock_summary: not allowed'
      using errcode = '42501';
  end if;

  -- Single scan of fleet_events for both initialization check and fleet total.
  select coalesce(bool_or(fe.kind = 'opening'), false),
         coalesce(sum(fe.qty), 0)::integer
    into v_init, v_fleet
    from public.fleet_events fe;

  -- Single-pass set-based equivalent of SUM(public.agent_held(a.id)) over
  -- public.agents and paused_holding jsonb (active = false, closed_at is null,
  -- held > 0). Mirrors public.agent_held(p_agent) (0053) term for term:
  --   SUM(daily_entries.delivered_qty - returned_qty)
  --   - SUM(agent_damage_charges.qty WHERE destroys_bottle)
  --   - SUM(agent_settlements.returned_bottles + missing_bottles)
  --   - SUM(-fleet_events.qty WHERE kind = 'agent_loss_waived')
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
  ),
  per_agent as (
    select a.id,
           a.name,
           a.active,
           a.closed_at,
           (
             coalesce(ent.net_qty, 0)
             - coalesce(dmg.destroyed_qty, 0)
             - coalesce(stl.settled_qty, 0)
             - coalesce(waiv.waived_qty, 0)
           )::integer as held
      from public.agents a
      left join ent  on ent.agent_id  = a.id
      left join dmg  on dmg.agent_id  = a.id
      left join stl  on stl.agent_id  = a.id
      left join waiv on waiv.agent_id = a.id
  )
  select coalesce(sum(pa.held), 0)::integer,
         coalesce(
           jsonb_agg(
             jsonb_build_object('id', pa.id, 'name', pa.name, 'held', pa.held)
             order by pa.held desc, pa.name
           ) filter (where not pa.active and pa.closed_at is null and pa.held > 0),
           '[]'::jsonb
         )
    into v_with_agents, v_paused
    from per_agent pa;

  select * into v_last
    from public.bottle_counts
   order by counted_at desc, id desc
   limit 1;
  v_has_last := found;

  select * into v_open
    from public.bottle_counts
   where status = 'open'
   order by counted_at desc, id desc
   limit 1;
  v_has_open := found;

  -- Uses daily_entries_created_idx (created_at desc) instead of a full scan.
  if v_has_last then
    select coalesce(sum(e.delivered_qty), 0)::integer,
           coalesce(sum(e.returned_qty), 0)::integer
      into v_since_del, v_since_ret
      from public.daily_entries e
     where e.agent_id is not null
       and e.created_at > v_last.counted_at;
  end if;

  return query
  select
    v_init,
    v_fleet,
    v_with_agents,
    (v_fleet - v_with_agents)::integer,
    case when v_has_last then v_last.id else null end,
    case when v_has_last then v_last.filled_count else null end,
    case when v_has_last then v_last.empty_count else null end,
    case when v_has_last then v_last.counted_at else null end,
    case when v_has_last then v_last.status else null end,
    case when v_has_last then v_last.diff else null end,
    v_has_open,
    case when v_has_open then v_open.id else null end,
    case when v_has_open then v_open.diff else null end,
    (not v_has_last) or (v_last.counted_at < now() - interval '3 days'),
    v_since_del,
    v_since_ret,
    v_paused;
end $$;

revoke all on function public.bottle_stock_summary() from public, anon;
grant execute on function public.bottle_stock_summary() to authenticated;
-- END MIGRATION: 0060_home_perf_pack_a.sql

-- BEGIN MIGRATION: 0061_home_pack_c.sql
-- 0061_home_pack_c.sql — Home Pack C: Owner Attention & Receivable Summary RPC.
--
-- Adds ONE read-only SECURITY DEFINER RPC:
--   public.home_attention_counts()
--     - Gate: public.is_owner_manager() else SQLSTATE 42501.
--     - Returns ONE row:
--         * unhanded_count   integer  -- staff/manager/co_owner (NEVER owner)
--                                     -- with today's expected cash > 0 and no
--                                     -- cash_handovers row OR received <> expected.
--                                     -- Expected cash = daily_entries.amount_collected
--                                     -- + agent_payments.amount, both attributed via
--                                     -- coalesce(received_by, created_by) (mirrors
--                                     -- HandoverPage & send_daily_digest()).
--         * open_disputes    integer  -- public.disputes rows with status = 'open'.
--         * today_events     integer  -- today (Asia/Yangon) count of:
--                                     --   audit_log update/delete on daily_entries,
--                                     --   agent_payments, expenses
--                                     -- + audit_log delete on month_locks
--                                     -- + write_offs rows created today.
--         * total_receivable bigint   -- factory-wide receivable, set-based
--                                     -- exact equivalent of SUM(agent_outstanding())
--                                     -- across public.agents (mirrors 0058 digest).
--         * overdue60_amount bigint   -- sum of outstanding for agents with
--                                     -- outstanding > 0 and oldest unpaid entry
--                                     -- (delivered_qty * unit_price > amount_collected)
--                                     -- older than 60 days (< today - 60).
--
-- Performance:
--   - Uses daily_entries_date_created_idx, agent_payments_date_created_idx,
--     handover_date_idx, audit_log_created_idx, and disputes partial index.
--   - Single-pass set-based GROUP BY CTEs for receivable & overdue60 (zero
--     per-agent scalar function calls).
--   - NEVER calls data_quality_scan() or agent_bottle_monitor().
--
-- Untouched:
--   - audit_log remains strictly insert-only.
--   - agent_outstanding(), bottle_stock_summary(), agent_bottle_monitor(),
--     and all existing triggers/tables are untouched.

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
  v_day_start        timestamptz := (v_today::timestamp at time zone 'Asia/Yangon');
  v_day_end          timestamptz := ((v_today + 1)::timestamp at time zone 'Asia/Yangon');
  v_unhanded         integer := 0;
  v_open_disputes    integer := 0;
  v_audit_events     integer := 0;
  v_writeoff_events  integer := 0;
  v_total_receivable bigint  := 0;
  v_overdue60_amount bigint  := 0;
begin
  if not public.is_owner_manager() then
    raise exception 'home_attention_counts: not allowed'
      using errcode = '42501';
  end if;

  -- 1. Unhanded / mismatched cash handovers today (Asia/Yangon):
  --    Mirrors HandoverPage & send_daily_digest() (0058):
  --    role in ('staff', 'manager', 'co_owner') — NEVER primary 'owner'.
  --    Uses daily_entries_date_created_idx, agent_payments_date_created_idx,
  --    and handover_date_idx.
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

  -- 3. Today's (Yangon) edits/deletes on core money tables + month_locks
  --    unlocks (deletes) + write_offs created today.
  --    Bounded with [v_day_start, v_day_end) so audit_log_created_idx is used.
  select count(*)::integer
    into v_audit_events
    from public.audit_log a
   where a.created_at >= v_day_start
     and a.created_at <  v_day_end
     and (
       (a.table_name in ('daily_entries', 'agent_payments', 'expenses')
        and a.action in ('update', 'delete'))
       or (a.table_name = 'month_locks' and a.action = 'delete')
     );

  select count(*)::integer
    into v_writeoff_events
    from public.write_offs w
   where w.created_at >= v_day_start
     and w.created_at <  v_day_end;

  -- 4 & 5. Factory-wide total_receivable (exact set-based equivalent of
  --        SUM(agent_outstanding(a.id)) across public.agents, matching 0058
  --        send_daily_digest()) AND overdue60_amount (agents with outstanding > 0
  --        and min(entry_date of unpaid entries) < today - 60).
  with ent as (
    select e.agent_id,
           sum(e.delivered_qty::bigint * e.unit_price - e.amount_collected)::bigint as ent_bal,
           min(e.entry_date) filter (
             where e.delivered_qty::bigint * e.unit_price > e.amount_collected
           ) as min_unpaid_date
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
           sum(d.total)::bigint as dmg_sum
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
           ent.min_unpaid_date
      from public.agents a
      left join ent on ent.agent_id = a.id
      left join pay on pay.agent_id = a.id
      left join wo  on wo.agent_id  = a.id
      left join dmg on dmg.agent_id = a.id
  )
  select coalesce(sum(pa.outstanding), 0)::bigint,
         coalesce(
           sum(pa.outstanding) filter (
             where pa.outstanding > 0
               and pa.min_unpaid_date < (v_today - 60)
           ),
           0
         )::bigint
    into v_total_receivable, v_overdue60_amount
    from per_agent pa;

  return query
  select
    v_unhanded,
    v_open_disputes,
    (v_audit_events + v_writeoff_events)::integer,
    v_total_receivable,
    v_overdue60_amount;
end $$;

revoke all on function public.home_attention_counts() from public, anon;
grant execute on function public.home_attention_counts() to authenticated;
-- END MIGRATION: 0061_home_pack_c.sql

-- BEGIN MIGRATION: 0062_home_fix_pack_d.sql
-- 0062_home_fix_pack_d.sql — Home Fix Pack D (Audit fixes D1, D3, D5).
--
-- Replaces public.home_attention_counts() internals ONLY (exact same
-- signature, 5 return columns/types, SECURITY DEFINER, grants, and
-- is_owner_manager() 42501 gate as migration 0061):
--
--   D1 (HIGH) — FIFO-correct overdue60_amount:
--     Replaces 0061's min(entry_date) heuristic with single-pass FIFO aging
--     using the exact same balance terms as agent_outstanding() /
--     total_receivable:
--       * For each agent, old_charges = net unpaid delivery balance on
--         entry_date < (today - 60) PLUS agent_damage_charges.total on
--         charge_date < (today - 60).
--       * fifo_credits = all-time agent_payments.amount + all-time
--         write_offs.amount + any direct delivery over-collection on
--         entry_date >= (today - 60).
--       * Applied oldest-first (FIFO):
--           agent_overdue60 = least(
--             greatest(outstanding, 0),
--             greatest(old_charges - fifo_credits, 0)
--           )
--       * overdue60_amount = SUM(agent_overdue60) across public.agents.
--     Fixes both false positives (paid-off historical credit entries no
--     longer age brand-new deliveries) and false negatives (damage-charge-
--     only overdue debt is now aged by charge_date).
--     total_receivable's formula is UNCHANGED (exact SUM(agent_outstanding())).
--
--   D3 (MEDIUM) — unhanded_count alignment with HandoverPage (option b):
--     Counts any staff/manager/co_owner (active OR deactivated today) with
--     today's cash > 0 and no cash_handovers row OR received <> expected.
--     Primary 'owner' NEVER counts as unhanded. HandoverPage is updated in
--     the same pack so deactivated-today cash holders get a settleable card.
--
--   D5 (LOW-MEDIUM) — today_events via single indexed audit_log scan:
--     Counts write_offs via audit_log (table_name = 'write_offs' and action
--     in ('insert', 'update', 'delete')) alongside daily_entries /
--     agent_payments / expenses ('update', 'delete') and month_locks
--     ('delete'), bounded by Yangon [v_day_start, v_day_end) using
--     audit_log_created_idx. Same-day-deleted write-offs stay visible and
--     counted, matching /history?filter=today-events 1:1.
--
-- Untouched:
--   - audit_log remains strictly insert-only.
--   - agent_outstanding(), bottle_stock_summary(), agent_bottle_monitor(),
--     and all existing tables/triggers are untouched.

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

  -- 1. Unhanded / mismatched cash handovers today (Asia/Yangon):
  --    Mirrors HandoverPage (Pack D option b) & send_daily_digest() (0058):
  --    role in ('staff', 'manager', 'co_owner') — active OR deactivated today
  --    with cash/handover — and NEVER primary 'owner'.
  --    Uses daily_entries_date_created_idx, agent_payments_date_created_idx,
  --    and handover_date_idx.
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

  -- 3. Today's (Yangon) audit events matching /history?filter=today-events:
  --    edits/deletes on core money tables + month_locks unlocks (deletes)
  --    + write_offs insert/update/delete (so same-day-deleted write-offs
  --    stay counted and match HistoryPage 1:1).
  --    Single range scan on audit_log_created_idx via [v_day_start, v_day_end).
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

  -- 4 & 5. Factory-wide total_receivable (exact set-based equivalent of
  --        SUM(agent_outstanding(a.id)) across public.agents, unchanged from
  --        0061 & 0058) AND FIFO-aged overdue60_amount (only the unpaid
  --        portion of charges strictly older than 60 days after applying
  --        payments + write-offs oldest-first, including damage charges aged
  --        by charge_date).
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
-- END MIGRATION: 0062_home_fix_pack_d.sql

-- BEGIN MIGRATION: 0063_entries_fix_pack_e.sql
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
-- END MIGRATION: 0063_entries_fix_pack_e.sql

-- BEGIN MIGRATION: 0064_payments_fix_pack_f.sql
-- 0064_payments_fix_pack_f.sql — Fix Pack F: Payments + Collections DB fixes (M1–M8).
--
-- Applies on top of 0001–0063. Do NOT modify earlier migrations.
--
-- Summary:
--   M1 (P2, P18)  — Rewrite public.collections_summary(p_from, p_to) set-based
--                   (single-pass GROUP BY CTEs over daily_entries, agent_payments,
--                   write_offs, and agent_damage_charges — NO per-agent
--                   agent_outstanding() loop in any mode). Adds `damage_charges`
--                   output column; bounded-range outstanding includes damage
--                   charges by charge_date; all-time outstanding matches
--                   agent_outstanding() term for term.
--   M2 (P9)       — Payments idempotency & cross-staff duplicate check: add
--                   agent_payments.client_request_id uuid + UNIQUE partial index,
--                   extend create_standalone_payment() with trailing
--                   p_client_request_id uuid default null, and add
--                   check_recent_duplicate_payment_any(p_agent_id, p_amount,
--                   p_payment_date) (15-min window across all staff, matching
--                   both single rows and split pairs; returns no ids/notes).
--   M3 (P6)       — New atomic RPC public.delete_agent_payment(p_payment_id,
--                   p_reason): enforces staff+, entry-linked immutability,
--                   Rule A, same-day (Asia/Yangon), month-lock, reason >= 2
--                   chars, and non-OM credit_limit, then stamps change_reason
--                   and deletes in ONE transaction.
--   M4 (P12)      — Split-pair identity: add agent_payments.pair_id uuid +
--                   partial index; create_standalone_payment() sets the same
--                   pair_id on both rows when a payment splits into old_debt +
--                   regular (null on single-kind payments).
--   M5 (P13)      — payments_before_write(): kind becomes immutable on UPDATE
--                   (plus client_request_id / pair_id immutability), preserving
--                   every existing 0059 check verbatim.
--   M6 (P14)      — zzz_payments_change_reason (guard_payment_change_reason):
--                   UPDATE and DELETE require trimmed change_reason length >= 2
--                   (preserving edit_daily_entry & cascade exemptions).
--   M7 (P16)      — notify_on_payment_change(): on standalone payment UPDATE or
--                   DELETE, also send an agent-side receipt notification to the
--                   linked active agent user (before->after amounts on edit;
--                   cancellation wording on delete) while preserving OM notices.
--   M8 (P17, P18) — Add agent_payments_created_desc_idx (created_at desc, id desc)
--                   and agent_payments_date_created_desc_idx (payment_date desc,
--                   created_at desc, id desc), keeping 0060's index intact.

-- =========================================================================
-- M8 (P17, P18): Descending indexes matching Payments & Collections ORDER BY
-- =========================================================================

create index if not exists agent_payments_created_desc_idx
  on public.agent_payments (created_at desc, id desc);

create index if not exists agent_payments_date_created_desc_idx
  on public.agent_payments (payment_date desc, created_at desc, id desc);

-- =========================================================================
-- M2 (P9) + M4 (P12) schema: client_request_id + pair_id on agent_payments
-- =========================================================================

alter table public.agent_payments
  add column if not exists client_request_id uuid,
  add column if not exists pair_id uuid;

create unique index if not exists agent_payments_client_request_id_uidx
  on public.agent_payments (client_request_id)
  where client_request_id is not null;

create index if not exists agent_payments_pair_id_idx
  on public.agent_payments (pair_id)
  where pair_id is not null;

-- =========================================================================
-- M1 (P2, P18): Set-based rewrite of public.collections_summary(date, date)
--   Drop old 6-column return signature first so we can add damage_charges.
-- =========================================================================

drop function if exists public.collections_summary(date, date);

create or replace function public.collections_summary(
  p_from date default null,
  p_to   date default null
)
returns table(
  agent_id       uuid,
  sales          bigint,
  cash           bigint,
  payments       bigint,
  write_offs     bigint,
  damage_charges bigint,
  outstanding    bigint
)
language plpgsql
stable
security definer
set search_path = public
as $$
begin
  if not public.is_owner_manager() then
    raise exception 'forbidden'
      using errcode = '42501';
  end if;

  -- Single-pass set-based aggregation over all 4 money tables.
  -- In all-time mode (p_from IS NULL AND p_to IS NULL), `outstanding` matches
  -- public.agent_outstanding(a.id) (0042) term for term:
  --   sum(delivered_qty::bigint * unit_price - amount_collected)
  --   - sum(agent_payments.amount)
  --   - sum(write_offs.amount)
  --   + sum(agent_damage_charges.total)
  -- In bounded mode, all four components (including damage charges by
  -- charge_date) are filtered to [p_from, p_to].
  return query
  with ent as (
    select en.agent_id,
           sum(en.amount)::bigint as sales,
           sum(en.amount_collected)::bigint as cash,
           sum(en.delivered_qty::bigint * en.unit_price - en.amount_collected)::bigint as due_net
      from public.daily_entries en
     where en.agent_id is not null
       and (p_from is null or en.entry_date >= p_from)
       and (p_to   is null or en.entry_date <= p_to)
     group by en.agent_id
  ),
  pay as (
    select pm.agent_id,
           sum(pm.amount)::bigint as pay
      from public.agent_payments pm
     where pm.agent_id is not null
       and (p_from is null or pm.payment_date >= p_from)
       and (p_to   is null or pm.payment_date <= p_to)
     group by pm.agent_id
  ),
  wo as (
    select w.agent_id,
           sum(w.amount)::bigint as wo
      from public.write_offs w
     where w.agent_id is not null
       and (p_from is null or w.writeoff_date >= p_from)
       and (p_to   is null or w.writeoff_date <= p_to)
     group by w.agent_id
  ),
  dmg as (
    select dc.agent_id,
           sum(dc.total)::bigint as dmg
      from public.agent_damage_charges dc
     where dc.agent_id is not null
       and (p_from is null or dc.charge_date >= p_from)
       and (p_to   is null or dc.charge_date <= p_to)
     group by dc.agent_id
  )
  select
    a.id as agent_id,
    coalesce(e.sales, 0)::bigint as sales,
    coalesce(e.cash,  0)::bigint as cash,
    coalesce(p.pay,   0)::bigint as payments,
    coalesce(w.wo,    0)::bigint as write_offs,
    coalesce(d.dmg,   0)::bigint as damage_charges,
    (
      coalesce(e.due_net, 0)
      - coalesce(p.pay, 0)
      - coalesce(w.wo,  0)
      + coalesce(d.dmg, 0)
    )::bigint as outstanding
  from public.agents a
  left join ent e on e.agent_id = a.id
  left join pay p on p.agent_id = a.id
  left join wo  w on w.agent_id = a.id
  left join dmg d on d.agent_id = a.id;
end $$;

revoke all on function public.collections_summary(date, date) from public, anon;
grant execute on function public.collections_summary(date, date) to authenticated;

-- =========================================================================
-- M2 (P9) + M4 (P12): Idempotent & split-pair-tagged create_standalone_payment()
--   Drop the 6-arg signature from 0054 so 5/6/7-arg calls resolve uniquely
--   to this single 7-arg function with trailing defaults.
-- =========================================================================

drop function if exists public.create_standalone_payment(
  uuid, bigint, text, uuid, text, date
);

create or replace function public.create_standalone_payment(
  p_agent_id          uuid,
  p_amount            bigint,
  p_method            text default 'cash',
  p_received_by       uuid default null,
  p_notes             text default null,
  p_payment_date      date default null,
  p_client_request_id uuid default null
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid             uuid := auth.uid();
  v_existing        public.agent_payments%rowtype;
  v_agent           public.agents%rowtype;
  v_pay_date        date := coalesce(p_payment_date, (now() at time zone 'Asia/Yangon')::date);
  v_method          text := coalesce(nullif(btrim(p_method), ''), 'cash');
  v_notes           text := nullif(btrim(coalesce(p_notes, '')), '');
  v_out_before      bigint := 0;
  v_debt_part       bigint := 0;
  v_rest_part       bigint := 0;
  v_total_amount    bigint := 0;
  v_pair_id         uuid := null;
  v_id1             uuid;
  v_id2             uuid;
  v_ids             uuid[] := '{}';
  v_new_outstanding bigint := 0;
  v_receiver        text;
  v_typist          text;
  v_diff_actor      boolean := false;
  v_actor_tag       text := '';
  v_recip           uuid;
  v_agent_user      uuid;
  v_body            text;
begin
  if v_uid is null or not public.is_staff_plus() then
    raise exception 'forbidden: staff or management role required'
      using errcode = '42501';
  end if;

  -- M2: Idempotent replay check by client_request_id before writing anything.
  if p_client_request_id is not null then
    select * into v_existing
      from public.agent_payments
     where client_request_id = p_client_request_id;
    if v_existing.id is not null then
      if not (public.is_owner_manager() or v_existing.created_by = v_uid) then
        raise exception 'forbidden: client_request_id belongs to another user'
          using errcode = '42501';
      end if;

      if v_existing.pair_id is not null then
        select coalesce(array_agg(p.id order by case when p.kind = 'old_debt' then 0 else 1 end, p.created_at asc, p.id asc), '{}'),
               coalesce(sum(case when p.kind = 'old_debt' then p.amount else 0 end), 0)::bigint,
               coalesce(sum(case when p.kind = 'regular'  then p.amount else 0 end), 0)::bigint,
               coalesce(sum(p.amount), 0)::bigint
          into v_ids, v_debt_part, v_rest_part, v_total_amount
          from public.agent_payments p
         where p.pair_id = v_existing.pair_id;
      else
        v_ids          := array[v_existing.id];
        v_debt_part    := case when v_existing.kind = 'old_debt' then v_existing.amount else 0 end;
        v_rest_part    := case when v_existing.kind = 'regular'  then v_existing.amount else 0 end;
        v_total_amount := v_existing.amount;
      end if;

      v_new_outstanding := case when v_existing.agent_id is not null
                                then public.agent_outstanding(v_existing.agent_id)
                                else 0::bigint end;
      return jsonb_build_object(
        'payment_ids',     to_jsonb(v_ids),
        'pair_id',         v_existing.pair_id,
        'amount',          v_total_amount,
        'debt_part',       v_debt_part,
        'rest_part',       v_rest_part,
        'new_outstanding', v_new_outstanding
      );
    end if;
  end if;

  if p_amount is null or p_amount <= 0 then
    raise exception 'invalid_amount: payment amount must be positive'
      using errcode = 'P0001';
  end if;

  if p_agent_id is not null then
    select * into v_agent from public.agents where id = p_agent_id;
  end if;

  v_out_before := case when v_agent.id is not null
                       then public.agent_outstanding(p_agent_id)
                       else 0::bigint end;
  v_debt_part := least(p_amount, greatest(v_out_before, 0::bigint));
  v_rest_part := p_amount - v_debt_part;

  -- M4: Tag split payments (old_debt + regular) with a shared pair_id;
  -- single-kind payments leave pair_id NULL.
  if v_debt_part > 0 and v_rest_part > 0 then
    v_pair_id := gen_random_uuid();
  end if;

  perform set_config('wf.unified_standalone_payment', '1', true);

  begin
    if v_debt_part > 0 then
      insert into public.agent_payments (
        payment_date, agent_id, agent_name, amount, method, kind,
        notes, created_by, received_by, client_request_id, pair_id
      ) values (
        v_pay_date, p_agent_id, v_agent.name, v_debt_part, v_method, 'old_debt',
        v_notes, v_uid, p_received_by, p_client_request_id, v_pair_id
      )
      returning id into v_id1;
      v_ids := array_append(v_ids, v_id1);
    end if;

    if v_rest_part > 0 then
      insert into public.agent_payments (
        payment_date, agent_id, agent_name, amount, method, kind,
        notes, created_by, received_by, client_request_id, pair_id
      ) values (
        v_pay_date, p_agent_id, v_agent.name, v_rest_part, v_method, 'regular',
        v_notes, v_uid, p_received_by,
        case when v_debt_part = 0 then p_client_request_id else null end,
        v_pair_id
      )
      returning id into v_id2;
      v_ids := array_append(v_ids, v_id2);
    end if;
  exception when unique_violation then
    perform set_config('wf.unified_standalone_payment', '', true);
    if p_client_request_id is not null then
      select * into v_existing
        from public.agent_payments
       where client_request_id = p_client_request_id;
      if v_existing.id is not null then
        if not (public.is_owner_manager() or v_existing.created_by = v_uid) then
          raise exception 'forbidden: client_request_id belongs to another user'
            using errcode = '42501';
        end if;
        if v_existing.pair_id is not null then
          select coalesce(array_agg(p.id order by case when p.kind = 'old_debt' then 0 else 1 end, p.created_at asc, p.id asc), '{}'),
                 coalesce(sum(case when p.kind = 'old_debt' then p.amount else 0 end), 0)::bigint,
                 coalesce(sum(case when p.kind = 'regular'  then p.amount else 0 end), 0)::bigint,
                 coalesce(sum(p.amount), 0)::bigint
            into v_ids, v_debt_part, v_rest_part, v_total_amount
            from public.agent_payments p
           where p.pair_id = v_existing.pair_id;
        else
          v_ids          := array[v_existing.id];
          v_debt_part    := case when v_existing.kind = 'old_debt' then v_existing.amount else 0 end;
          v_rest_part    := case when v_existing.kind = 'regular'  then v_existing.amount else 0 end;
          v_total_amount := v_existing.amount;
        end if;
        v_new_outstanding := case when v_existing.agent_id is not null
                                  then public.agent_outstanding(v_existing.agent_id)
                                  else 0::bigint end;
        return jsonb_build_object(
          'payment_ids',     to_jsonb(v_ids),
          'pair_id',         v_existing.pair_id,
          'amount',          v_total_amount,
          'debt_part',       v_debt_part,
          'rest_part',       v_rest_part,
          'new_outstanding', v_new_outstanding
        );
      end if;
    end if;
    raise;
  end;

  perform set_config('wf.unified_standalone_payment', '', true);

  v_new_outstanding := public.agent_outstanding(p_agent_id);

  -- Emit ONE OM collection notice + ONE agent receipt (with resulting balance)
  -- covering the full standalone payment amount.
  v_receiver := public.profile_display_label(coalesce(p_received_by, v_uid));
  if p_received_by is not null and p_received_by <> v_uid then
    v_typist := public.profile_display_label(v_uid);
    if v_typist is not null and v_receiver is not null then
      v_diff_actor := true;
    end if;
  end if;

  if v_diff_actor then
    v_actor_tag := ' · မှတ်တမ်းတင်သူ ' || v_typist || ' · လက်ခံသူ ' || v_receiver;
  elsif v_receiver is not null then
    v_actor_tag := ' · လက်ခံသူ: ' || v_receiver;
  end if;

  for v_recip in select public.om_recipients(v_uid) loop
    perform public.insert_notification(
      v_recip, 'collection', 'ငွေ ကောက်ခံမှု',
      coalesce(v_agent.name, '') || ' — ' || to_char(p_amount, 'FM999,999,999') || ' ကျပ် ရရှိ'
        || v_actor_tag,
      '/payments', 'normal', 'collection:' || p_agent_id || ':' || v_pay_date
    );
  end loop;

  select id into v_agent_user
    from public.profiles
   where agent_id = p_agent_id and active and id is distinct from v_uid
   limit 1;
  if v_agent_user is not null then
    if v_diff_actor then
      v_body := 'ပေးချေငွေ ' || to_char(p_amount, 'FM999,999,999')
        || ' ကျပ် · မှတ်တမ်းတင်သူ ' || v_typist || ' · လက်ခံသူ ' || v_receiver;
    elsif v_receiver is not null then
      v_body := 'ပေးချေငွေ ' || to_char(p_amount, 'FM999,999,999') || ' ကျပ်ကို '
        || v_receiver || ' လက်ခံပြီး မှတ်တမ်းတင်ပြီးပါပြီ';
    else
      v_body := to_char(p_amount, 'FM999,999,999') || ' ကျပ် လက်ခံရရှိပါတယ်';
    end if;
    v_body := v_body || ' · ' || public.format_balance_mmk(v_new_outstanding);
    perform public.insert_notification(
      v_agent_user, 'receipt', 'ငွေ ပေးချေမှု မှတ်တမ်း', v_body,
      '/my', 'normal', 'collection:' || p_agent_id || ':' || v_pay_date
    );
  end if;

  return jsonb_build_object(
    'payment_ids',     to_jsonb(v_ids),
    'pair_id',         v_pair_id,
    'amount',          p_amount,
    'debt_part',       v_debt_part,
    'rest_part',       v_rest_part,
    'new_outstanding', v_new_outstanding
  );
end $$;

revoke all on function public.create_standalone_payment(
  uuid, bigint, text, uuid, text, date, uuid
) from public, anon;
grant execute on function public.create_standalone_payment(
  uuid, bigint, text, uuid, text, date, uuid
) to authenticated;

-- =========================================================================
-- M2 (P9): Cross-staff 15-min duplicate check for standalone payments
--   Matches both single rows and split pairs (grouped by coalesce(pair_id, id)).
--   Returns (found, created_at, creator_display) ONLY — no ids or notes.
-- =========================================================================

create or replace function public.check_recent_duplicate_payment_any(
  p_agent_id     uuid,
  p_amount       bigint,
  p_payment_date date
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

  select max(p.created_at),
         (array_agg(p.created_by order by p.created_at desc, p.id desc))[1]
    into v_created_at, v_created_by
    from public.agent_payments p
   where p.agent_id = p_agent_id
     and p.payment_date = p_payment_date
     and p.source_entry_id is null
     and p.created_at >= now() - interval '15 minutes'
     and p.created_at <= now() + interval '1 minute'
   group by coalesce(p.pair_id, p.id)
  having sum(p.amount) = p_amount
   order by max(p.created_at) desc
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

revoke all on function public.check_recent_duplicate_payment_any(uuid, bigint, date) from public, anon;
grant execute on function public.check_recent_duplicate_payment_any(uuid, bigint, date) to authenticated;

-- =========================================================================
-- M3 (P6): Atomic delete_agent_payment(p_payment_id, p_reason)
--   Enforces staff+, linked_payment_immutable, Rule A, same-day (Asia/Yangon),
--   month-lock, reason >= 2 chars, and non-OM credit_limit, then stamps
--   change_reason and deletes in ONE transaction.
-- =========================================================================

create or replace function public.delete_agent_payment(
  p_payment_id uuid,
  p_reason     text
) returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid          uuid := auth.uid();
  v_pay          public.agent_payments%rowtype;
  v_pay_month    date;
  v_credit_limit bigint;
  v_reason       text := btrim(coalesce(p_reason, ''));
begin
  if v_uid is null or not public.is_staff_plus() then
    raise exception 'forbidden: staff or management role required'
      using errcode = '42501';
  end if;

  select * into v_pay
    from public.agent_payments
   where id = p_payment_id
     for update;
  if v_pay.id is null then
    raise exception 'payment_not_found'
      using errcode = 'P0001';
  end if;

  -- Entry-linked payments can only be removed via their delivery entry.
  if v_pay.source_entry_id is not null then
    raise exception 'linked_payment_immutable: entry-linked payments can only be deleted via their delivery entry'
      using errcode = 'P0001';
  end if;

  -- Rule A (0045): OM may delete any standalone payment; staff only own created_by.
  if not (public.is_owner_manager() or v_pay.created_by = v_uid) then
    raise exception 'forbidden: staff may delete only their own payments'
      using errcode = '42501';
  end if;

  -- Same-day guard (SPEC rule 4): ALL roles, Owner included.
  if (v_pay.created_at at time zone 'Asia/Yangon')::date
     <> (now() at time zone 'Asia/Yangon')::date then
    raise exception 'same_day_only: records can only be edited or deleted on the day they were created'
      using errcode = 'P0001';
  end if;

  -- Month lock (SPEC rule 6): ALL roles, Owner included.
  v_pay_month := date_trunc('month', v_pay.payment_date)::date;
  if exists (select 1 from public.month_locks where month = v_pay_month) then
    raise exception 'month_locked: % is locked', v_pay_month
      using errcode = 'P0001';
  end if;

  if char_length(v_reason) < 2 then
    raise exception 'change_reason_required: change reason must be at least 2 characters'
      using errcode = 'P0001';
  end if;

  -- Credit-limit delete guard for non-OM callers (mirrors payments_before_delete
  -- because this SECURITY DEFINER RPC runs as the function owner).
  if not public.is_owner_manager() and v_pay.agent_id is not null then
    select credit_limit into v_credit_limit
      from public.agents
     where id = v_pay.agent_id;
    if coalesce(v_credit_limit, 0) > 0 then
      if public.agent_outstanding(v_pay.agent_id) + v_pay.amount > v_credit_limit then
        raise exception 'credit_limit: deleting this payment would push agent debt above the credit limit'
          using errcode = 'P0001';
      end if;
    end if;
  end if;

  -- Stamp reason and delete in ONE transaction. notify_on_payment_change()
  -- skips the stamp-only UPDATE and emits the DELETE notice with
  -- old.change_reason populated.
  update public.agent_payments
     set change_reason = v_reason
   where id = v_pay.id;

  delete from public.agent_payments
   where id = v_pay.id;
end $$;

revoke all on function public.delete_agent_payment(uuid, text) from public, anon;
grant execute on function public.delete_agent_payment(uuid, text) to authenticated;

-- =========================================================================
-- M5 (P13): payments_before_write() — make kind (and client_request_id /
--           pair_id) immutable on UPDATE, preserving 0059 verbatim.
-- =========================================================================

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
  if new.kind is distinct from old.kind then
    raise exception 'kind_immutable: payment kind cannot be changed on update'
      using errcode = 'P0001';
  end if;
  if new.client_request_id is distinct from old.client_request_id then
    raise exception 'client_request_id_immutable: client_request_id cannot be changed on update'
      using errcode = 'P0001';
  end if;
  if new.pair_id is distinct from old.pair_id then
    raise exception 'pair_id_immutable: pair_id cannot be changed on update'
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
-- M6 (P14): zzz_payments_change_reason — UPDATE & DELETE require >= 2 chars
--           (preserving edit_daily_entry & ON DELETE CASCADE exemptions)
-- =========================================================================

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

    if char_length(btrim(coalesce(old.change_reason, ''))) < 2 then
      raise exception 'change_reason_required: change reason must be at least 2 characters before delete'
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
    or new.method       is distinct from old.method
    or new.kind         is distinct from old.kind;

  if v_changed and char_length(btrim(coalesce(new.change_reason, ''))) < 2 then
    raise exception 'change_reason_required: change reason must be at least 2 characters when editing business fields'
      using errcode = 'P0001';
  end if;

  return new;
end $$;

revoke all on function public.guard_payment_change_reason() from public, anon, authenticated;

-- =========================================================================
-- M7 (P16): notify_on_payment_change() — also notify linked active agent
--           user on standalone payment UPDATE or DELETE (agent-side wording)
-- =========================================================================

create or replace function public.notify_on_payment_change() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_actor       uuid := auth.uid();
  v_actor_name  text;
  v_agent_label text;
  v_changes     text[] := '{}';
  v_reason      text;
  v_om_body     text;
  v_recip       uuid;
  v_agent_user  uuid;
  v_balance     bigint;
  v_agent_body  text;
begin
  if coalesce(current_setting('wf.suppress_payment_notify', true), '') = '1' then
    return coalesce(new, old);
  end if;

  if tg_op = 'UPDATE' then
    if old.source_entry_id is not null then
      return new;
    end if;

    -- Ignore pure change_reason pre-delete stamps.
    if new.amount is not distinct from old.amount
       and new.method is not distinct from old.method
       and new.kind is not distinct from old.kind
       and new.received_by is not distinct from old.received_by
       and new.notes is not distinct from old.notes then
      return new;
    end if;

    v_actor_name := coalesce(public.profile_display_label(v_actor), '—');
    v_agent_label := coalesce(
      new.agent_name,
      (select name from public.agents where id = new.agent_id),
      '—'
    );
    if old.amount <> new.amount then
      v_changes := array_append(v_changes,
        'ပမာဏ ' || to_char(old.amount, 'FM999,999,999,999')
          || '→' || to_char(new.amount, 'FM999,999,999,999') || ' ကျပ်');
    end if;
    if old.method is distinct from new.method then
      v_changes := array_append(v_changes, old.method || '→' || new.method);
    end if;
    v_reason := nullif(btrim(coalesce(new.change_reason, '')), '');

    v_om_body := 'ငွေကောက်ခံမှု ပြင်ဆင် — ' || v_agent_label
      || ' (' || v_actor_name || ')'
      || case when array_length(v_changes, 1) > 0
              then ' · ' || array_to_string(v_changes, ' · ')
              else '' end
      || case when v_reason is not null then ' · အကြောင်းရင်း: ' || v_reason else '' end;

    for v_recip in select public.om_recipients(v_actor) loop
      perform public.insert_notification(
        v_recip, 'payment_edit', 'ငွေကောက်ခံမှု ပြင်ဆင်',
        v_om_body, '/payments', 'high', 'payment_edit:' || new.id
      );
    end loop;

    -- M7: Also notify linked active agent user with agent-side wording.
    if new.agent_id is not null then
      select id into v_agent_user
        from public.profiles
       where agent_id = new.agent_id and active and id is distinct from v_actor
       limit 1;
      if v_agent_user is not null then
        v_balance := public.agent_outstanding(new.agent_id);
        v_agent_body := new.payment_date::text || ' — ပေးချေငွေ မှတ်တမ်း ပြင်ဆင်ပြီး'
          || case when old.amount <> new.amount
                  then ' · ပမာဏ ' || to_char(old.amount, 'FM999,999,999,999')
                       || '→' || to_char(new.amount, 'FM999,999,999,999') || ' ကျပ်'
                  else ' · ' || to_char(new.amount, 'FM999,999,999,999') || ' ကျပ်'
             end
          || ' · ' || public.format_balance_mmk(v_balance);
        perform public.insert_notification(
          v_agent_user, 'receipt', 'ငွေ ပေးချေမှု မှတ်တမ်း ပြင်ဆင်',
          v_agent_body, '/my', 'normal', 'payment_edit:' || new.id
        );
      end if;
    end if;

    return new;
  end if;

  -- DELETE: skip cascaded deletes of entry-linked payments.
  if old.source_entry_id is not null then
    return old;
  end if;

  v_actor_name := coalesce(public.profile_display_label(v_actor), '—');
  v_agent_label := coalesce(
    old.agent_name,
    (select name from public.agents where id = old.agent_id),
    '—'
  );
  v_reason := nullif(btrim(coalesce(old.change_reason, '')), '');

  v_om_body := 'ငွေကောက်ခံမှု ဖျက်သိမ်း — ' || v_agent_label
    || ' (' || v_actor_name || ')'
    || ' · ' || to_char(old.amount, 'FM999,999,999,999') || ' ကျပ်'
    || ' (' || old.payment_date::text || ')'
    || case when v_reason is not null then ' · အကြောင်းရင်း: ' || v_reason else '' end;

  for v_recip in select public.om_recipients(v_actor) loop
    perform public.insert_notification(
      v_recip, 'payment_delete', 'ငွေကောက်ခံမှု ဖျက်သိမ်း',
      v_om_body, '/payments', 'high', 'payment_delete:' || old.id
    );
  end loop;

  -- M7: Also notify linked active agent user with agent-side cancellation wording.
  if old.agent_id is not null then
    select id into v_agent_user
      from public.profiles
     where agent_id = old.agent_id and active and id is distinct from v_actor
     limit 1;
    if v_agent_user is not null then
      v_balance := public.agent_outstanding(old.agent_id);
      v_agent_body := old.payment_date::text || ' — ပေးချေငွေ '
        || to_char(old.amount, 'FM999,999,999,999')
        || ' ကျပ် မှတ်တမ်းကို ဖျက်သိမ်းပြီးပါပြီ · '
        || public.format_balance_mmk(v_balance);
      perform public.insert_notification(
        v_agent_user, 'receipt', 'ငွေ ပေးချေမှု မှတ်တမ်း ဖျက်သိမ်း',
        v_agent_body, '/my', 'normal', 'payment_delete:' || old.id
      );
    end if;
  end if;

  return old;
end $$;

revoke all on function public.notify_on_payment_change() from public, anon, authenticated;
-- END MIGRATION: 0064_payments_fix_pack_f.sql

-- BEGIN MIGRATION: 0065_agents_fix_pack_g.sql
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
-- END MIGRATION: 0065_agents_fix_pack_g.sql

-- BEGIN MIGRATION: 0066_handover_fix_pack_h.sql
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
-- END MIGRATION: 0066_handover_fix_pack_h.sql

-- BEGIN MIGRATION: 0067_expenses_fix_pack_i.sql
-- 0067_expenses_fix_pack_i.sql — Fix Pack I: Expenses page DB fixes (I-A through I-F).
--
-- Applies on top of 0001–0066. Do NOT modify earlier migrations.
--
-- Summary (owner-approved 2026-12-23):
--   I-A (I2)  — Atomic RPC public.delete_expense(p_expense_id, p_reason):
--               SECURITY DEFINER, is_owner_manager() gate, explicitly enforces
--               settlement_expense_immutable, same-day (Asia/Yangon), month_locked,
--               and trimmed reason >= 2 chars, then stamps change_reason and
--               deletes in ONE transaction (0064 M3 delete_agent_payment parity).
--   I-B (I3)  — Protect reserved auto-booked category ('ဗူးအပေါင် ဈေးကွာ') in DB:
--               (a) expense_categories_name_nonblank CHECK (btrim(name) <> '');
--               (b) BEFORE UPDATE OR DELETE trigger on expense_categories blocking
--                   rename/delete of 'ဗူးအပေါင် ဈေးကွာ';
--               (c) BEFORE INSERT OR UPDATE trigger on expenses blocking manual
--                   rows (source_settlement_id IS NULL) from using 'ဗူးအပေါင် ဈေးကွာ'.
--   I-C (I6)  — Input & change-reason validation hardening:
--               (a) VALIDATE CONSTRAINT expenses_amount_positive, drop redundant
--                   expenses_amount_check (amount >= 0);
--               (b) expenses_title_nonblank CHECK (btrim(title) <> '');
--               (c) tighten guard_expense_change_reason() to >= 2 chars on UPDATE
--                   & DELETE and include notes in v_changed;
--               (d) extend z_expenses_immutable_columns to include client_request_id.
--   I-D (I5)  — Idempotency & 15-min cross-OM duplicate check:
--               (a) add expenses.client_request_id uuid + unique partial index;
--               (b) public.create_expense(p_title, p_amount, p_category_id,
--                   p_notes, p_expense_date, p_client_request_id) returning
--                   public.expenses (OM gate, required non-reserved category,
--                   idempotent replay on client_request_id);
--               (c) public.check_recent_duplicate_expense_any(p_title, p_amount,
--                   p_expense_date) returning (found, created_at, creator_display).
--   I-E (I15) — Enrich notify_on_expense_change() UPDATE body with category name
--               change and notes-edited indicator while preserving pure
--               change_reason pre-delete stamp skip.
--   I-F (I9)  — Add descending composite indexes matching ExpensesPage ordering:
--               expenses_date_created_desc_idx (expense_date desc, created_at desc, id desc)
--               and expenses_created_desc_idx (created_at desc, id desc).

-- =========================================================================
-- I-F (I9): Composite descending indexes on public.expenses
-- =========================================================================
create index if not exists expenses_date_created_desc_idx
  on public.expenses (expense_date desc, created_at desc, id desc);

create index if not exists expenses_created_desc_idx
  on public.expenses (created_at desc, id desc);

-- =========================================================================
-- I-D (I5) schema: client_request_id + unique partial index on public.expenses
-- =========================================================================
alter table public.expenses
  add column if not exists client_request_id uuid;

create unique index if not exists expenses_client_request_id_uidx
  on public.expenses (client_request_id)
  where client_request_id is not null;

-- =========================================================================
-- I-C (I6): Constraints & immutable columns on public.expenses
-- =========================================================================
alter table public.expenses
  validate constraint expenses_amount_positive;

alter table public.expenses
  drop constraint if exists expenses_amount_check;

do $$
begin
  alter table public.expenses
    add constraint expenses_title_nonblank check (btrim(title) <> '');
exception when duplicate_object then null;
end $$;

drop trigger if exists z_expenses_immutable_columns on public.expenses;
create trigger z_expenses_immutable_columns
  before update on public.expenses
  for each row execute function public.guard_immutable_columns(
    'created_at', 'created_by', 'expense_date', 'client_request_id'
  );

-- Tighten guard_expense_change_reason(): >= 2 chars on UPDATE & DELETE,
-- and include notes in business-field change detection.
create or replace function public.guard_expense_change_reason() returns trigger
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
       new.amount       is distinct from old.amount
    or new.expense_date is distinct from old.expense_date
    or new.title        is distinct from old.title
    or new.category_id  is distinct from old.category_id
    or new.notes        is distinct from old.notes;

  if v_changed and char_length(btrim(coalesce(new.change_reason, ''))) < 2 then
    raise exception 'change_reason_required: change reason must be at least 2 characters when editing business fields'
      using errcode = 'P0001';
  end if;

  return new;
end $$;

revoke all on function public.guard_expense_change_reason() from public, anon, authenticated;

-- =========================================================================
-- I-B (I3): Protect reserved auto-booked category ('ဗူးအပေါင် ဈေးကွာ')
-- =========================================================================
do $$
begin
  alter table public.expense_categories
    add constraint expense_categories_name_nonblank check (btrim(name) <> '');
exception when duplicate_object then null;
end $$;

create or replace function public.guard_reserved_expense_category() returns trigger
language plpgsql
set search_path = public
as $$
begin
  if old.name = 'ဗူးအပေါင် ဈေးကွာ' then
    if tg_op = 'DELETE' then
      raise exception 'reserved_category_immutable: စာရင်းပိတ် ဈေးကွာ အမျိုးအစားကို ဖျက်၍ မရပါ'
        using errcode = 'P0001';
    end if;
    if new.name is distinct from old.name then
      raise exception 'reserved_category_immutable: စာရင်းပိတ် ဈေးကွာ အမျိုးအစား အမည်ကို ပြောင်းလဲ၍ မရပါ'
        using errcode = 'P0001';
    end if;
  end if;

  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end $$;

revoke all on function public.guard_reserved_expense_category() from public, anon, authenticated;

drop trigger if exists categories_guard_reserved on public.expense_categories;
create trigger categories_guard_reserved
  before update or delete on public.expense_categories
  for each row execute function public.guard_reserved_expense_category();

create or replace function public.guard_manual_auto_category() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_cat_name text;
begin
  -- Closeout auto-booked expenses carry source_settlement_id IS NOT NULL.
  if new.source_settlement_id is null and new.category_id is not null then
    -- Preserve an already-assigned legacy category if an UPDATE does not change it.
    if tg_op = 'UPDATE' and old.category_id is not distinct from new.category_id then
      return new;
    end if;

    select name into v_cat_name
      from public.expense_categories
     where id = new.category_id;

    if v_cat_name = 'ဗူးအပေါင် ဈေးကွာ' then
      raise exception 'auto_category_reserved: စာရင်းပိတ် ဈေးကွာ အမျိုးအစားကို ကိုယ်တိုင် ရွေးချယ်၍ မရပါ'
        using errcode = 'P0001';
    end if;
  end if;

  return new;
end $$;

revoke all on function public.guard_manual_auto_category() from public, anon, authenticated;

drop trigger if exists expenses_guard_auto_category on public.expenses;
create trigger expenses_guard_auto_category
  before insert or update on public.expenses
  for each row execute function public.guard_manual_auto_category();

-- =========================================================================
-- I-D (I5): Idempotent public.create_expense(...) RPC
-- =========================================================================
create or replace function public.create_expense(
  p_title             text,
  p_amount            bigint,
  p_category_id       uuid,
  p_notes             text default null,
  p_expense_date      date default null,
  p_client_request_id uuid default null
) returns public.expenses
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid      uuid := auth.uid();
  v_existing public.expenses%rowtype;
  v_title    text := btrim(coalesce(p_title, ''));
  v_notes    text := nullif(btrim(coalesce(p_notes, '')), '');
  v_date     date := coalesce(p_expense_date, (now() at time zone 'Asia/Yangon')::date);
  v_cat_name text;
  v_saved    public.expenses%rowtype;
begin
  if v_uid is null or not public.is_owner_manager() then
    raise exception 'forbidden: owner or manager only'
      using errcode = '42501';
  end if;

  -- Idempotent replay check before validation/write.
  if p_client_request_id is not null then
    select * into v_existing
      from public.expenses
     where client_request_id = p_client_request_id;
    if v_existing.id is not null then
      return v_existing;
    end if;
  end if;

  if v_title = '' then
    raise exception 'invalid_title: အကြောင်းအရာ ထည့်ပါ'
      using errcode = 'P0001';
  end if;

  if p_amount is null or p_amount <= 0 then
    raise exception 'invalid_amount: ပမာဏ 0 ထက် ကြီးရပါမယ်'
      using errcode = 'P0001';
  end if;

  if p_category_id is null then
    raise exception 'category_required: အမျိုးအစား ရွေးပါ'
      using errcode = 'P0001';
  end if;

  select name into v_cat_name
    from public.expense_categories
   where id = p_category_id;
  if v_cat_name is null then
    raise exception 'invalid_category: အမျိုးအစား မတွေ့ပါ'
      using errcode = 'P0001';
  end if;
  if v_cat_name = 'ဗူးအပေါင် ဈေးကွာ' then
    raise exception 'auto_category_reserved: စာရင်းပိတ် ဈေးကွာ အမျိုးအစားကို ကိုယ်တိုင် ရွေးချယ်၍ မရပါ'
      using errcode = 'P0001';
  end if;

  begin
    insert into public.expenses (
      expense_date, category_id, title, amount, notes, client_request_id
    ) values (
      v_date, p_category_id, v_title, p_amount, v_notes, p_client_request_id
    )
    returning * into v_saved;
  exception when unique_violation then
    if p_client_request_id is not null then
      select * into v_existing
        from public.expenses
       where client_request_id = p_client_request_id;
      if v_existing.id is not null then
        return v_existing;
      end if;
    end if;
    raise;
  end;

  return v_saved;
end $$;

revoke all on function public.create_expense(text, bigint, uuid, text, date, uuid) from public, anon;
grant execute on function public.create_expense(text, bigint, uuid, text, date, uuid) to authenticated;

-- =========================================================================
-- I-D (I5): Cross-OM 15-min duplicate check for manual expenses
--   Returns (found, created_at, creator_display) ONLY — no ids or notes.
-- =========================================================================
create or replace function public.check_recent_duplicate_expense_any(
  p_title        text,
  p_amount       bigint,
  p_expense_date date
)
returns table(found boolean, created_at timestamptz, creator_display text)
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_uid        uuid := auth.uid();
  v_norm_title text := lower(btrim(coalesce(p_title, '')));
  v_created_at timestamptz;
  v_created_by uuid;
begin
  if v_uid is null or not public.is_owner_manager() then
    raise exception 'forbidden: owner or manager only'
      using errcode = '42501';
  end if;

  if v_norm_title = '' or p_amount is null or p_amount <= 0 or p_expense_date is null then
    return query select false, null::timestamptz, null::text;
    return;
  end if;

  select e.created_at, e.created_by
    into v_created_at, v_created_by
    from public.expenses e
   where e.expense_date = p_expense_date
     and e.amount = p_amount
     and lower(btrim(e.title)) = v_norm_title
     and e.source_settlement_id is null
     and e.created_at >= now() - interval '15 minutes'
     and e.created_at <= now() + interval '1 minute'
   order by e.created_at desc, e.id desc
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

revoke all on function public.check_recent_duplicate_expense_any(text, bigint, date) from public, anon;
grant execute on function public.check_recent_duplicate_expense_any(text, bigint, date) to authenticated;

-- =========================================================================
-- I-A (I2): Atomic public.delete_expense(p_expense_id, p_reason)
--   Enforces is_owner_manager(), settlement_expense_immutable, same-day
--   (Asia/Yangon), month-lock, and trimmed reason >= 2 chars, then stamps
--   change_reason and deletes in ONE transaction.
-- =========================================================================
create or replace function public.delete_expense(
  p_expense_id uuid,
  p_reason     text
) returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid       uuid := auth.uid();
  v_row       public.expenses%rowtype;
  v_exp_month date;
  v_reason    text := btrim(coalesce(p_reason, ''));
begin
  if v_uid is null or not public.is_owner_manager() then
    raise exception 'forbidden: owner or manager only'
      using errcode = '42501';
  end if;

  select * into v_row
    from public.expenses
   where id = p_expense_id
     for update;
  if v_row.id is null then
    raise exception 'expense_not_found'
      using errcode = 'P0001';
  end if;

  if v_row.source_settlement_id is not null then
    raise exception 'settlement_expense_immutable: close-out price difference expenses cannot be edited or deleted'
      using errcode = 'P0001';
  end if;

  -- Same-day guard (SPEC rule 4): ALL roles, Owner included.
  if (v_row.created_at at time zone 'Asia/Yangon')::date
     <> (now() at time zone 'Asia/Yangon')::date then
    raise exception 'same_day_only: records can only be edited or deleted on the day they were created'
      using errcode = 'P0001';
  end if;

  -- Month lock (SPEC rule 6): ALL roles, Owner included.
  v_exp_month := date_trunc('month', v_row.expense_date)::date;
  if exists (select 1 from public.month_locks where month = v_exp_month) then
    raise exception 'month_locked: % is locked', v_exp_month
      using errcode = 'P0001';
  end if;

  if char_length(v_reason) < 2 then
    raise exception 'change_reason_required: change reason must be at least 2 characters'
      using errcode = 'P0001';
  end if;

  -- Stamp reason and delete in ONE transaction. notify_on_expense_change()
  -- skips the stamp-only UPDATE and emits the DELETE notice with
  -- old.change_reason populated.
  update public.expenses
     set change_reason = v_reason
   where id = v_row.id;

  delete from public.expenses
   where id = v_row.id;
end $$;

revoke all on function public.delete_expense(uuid, text) from public, anon;
grant execute on function public.delete_expense(uuid, text) to authenticated;

-- =========================================================================
-- I-E (I15): Enrich notify_on_expense_change() with category & notes details
-- =========================================================================
create or replace function public.notify_on_expense_change() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_actor      uuid := auth.uid();
  v_actor_name text;
  v_changes    text[] := '{}';
  v_old_cat    text;
  v_new_cat    text;
  v_reason     text;
  v_om_body    text;
  v_recip      uuid;
begin
  if tg_op = 'UPDATE' then
    -- Ignore pure change_reason pre-delete stamps.
    if new.title is not distinct from old.title
       and new.amount is not distinct from old.amount
       and new.category_id is not distinct from old.category_id
       and new.notes is not distinct from old.notes then
      return new;
    end if;

    v_actor_name := coalesce(public.profile_display_label(v_actor), '—');
    if old.amount <> new.amount then
      v_changes := array_append(v_changes,
        'ပမာဏ ' || to_char(old.amount, 'FM999,999,999,999')
          || '→' || to_char(new.amount, 'FM999,999,999,999') || ' ကျပ်');
    end if;
    if old.title is distinct from new.title then
      v_changes := array_append(v_changes, old.title || '→' || new.title);
    end if;
    if old.category_id is distinct from new.category_id then
      select name into v_old_cat from public.expense_categories where id = old.category_id;
      select name into v_new_cat from public.expense_categories where id = new.category_id;
      v_changes := array_append(v_changes,
        'အမျိုးအစား ' || coalesce(v_old_cat, '—') || '→' || coalesce(v_new_cat, '—'));
    end if;
    if old.notes is distinct from new.notes then
      v_changes := array_append(v_changes, 'မှတ်ချက် ပြင်ဆင်');
    end if;
    v_reason := nullif(btrim(coalesce(new.change_reason, '')), '');

    v_om_body := 'အသုံးစရိတ် ပြင်ဆင် — ' || coalesce(new.title, '—')
      || ' (' || v_actor_name || ')'
      || case when array_length(v_changes, 1) > 0
              then ' · ' || array_to_string(v_changes, ' · ')
              else '' end
      || case when v_reason is not null then ' · အကြောင်းရင်း: ' || v_reason else '' end;

    for v_recip in select public.om_recipients(v_actor) loop
      perform public.insert_notification(
        v_recip, 'expense_edit', 'အသုံးစရိတ် ပြင်ဆင်',
        v_om_body, '/expenses', 'high', 'expense_edit:' || new.id
      );
    end loop;

    return new;
  end if;

  -- DELETE branch
  v_actor_name := coalesce(public.profile_display_label(v_actor), '—');
  v_reason := nullif(btrim(coalesce(old.change_reason, '')), '');

  v_om_body := 'အသုံးစရိတ် ဖျက်သိမ်း — ' || coalesce(old.title, '—')
    || ' (' || v_actor_name || ')'
    || ' · ' || to_char(old.amount, 'FM999,999,999,999') || ' ကျပ်'
    || ' (' || old.expense_date::text || ')'
    || case when v_reason is not null then ' · အကြောင်းရင်း: ' || v_reason else '' end;

  for v_recip in select public.om_recipients(v_actor) loop
    perform public.insert_notification(
      v_recip, 'expense_delete', 'အသုံးစရိတ် ဖျက်သိမ်း',
      v_om_body, '/expenses', 'high', 'expense_delete:' || old.id
    );
  end loop;

  return old;
end $$;

revoke all on function public.notify_on_expense_change() from public, anon, authenticated;
-- END MIGRATION: 0067_expenses_fix_pack_i.sql

-- BEGIN MIGRATION: 0068_reports_fix_pack_j.sql
-- 0068_reports_fix_pack_j.sql — Fix Pack J: Reports page & write-off DB fixes (J-A through J-E).
--
-- Applies on top of 0001–0067. Do NOT modify earlier migrations.
--
-- Summary (owner-approved 2026-12-23, all 3 decisions = Option A):
--   J-A (J1, J5, J20) — Include agent_damage_charges in _report_aging_rows() and
--                       report_range() (receivable, receivableRaw, aging charge walk,
--                       perAgent.damageCharges, totals.damageCharges, profit, hasData).
--                       Exclude agents settled <= p_as_of / p_to from receivable,
--                       receivableRaw ("ပိုပေးထားငွေ"), and aging (0065 G1 credit_refund parity).
--                       Remove duplicate ' (ဖျက်ပြီး)' suffix from perAgent.name (J14).
--   J-B (J2)          — Align perAgent.bottles in report_range() with canonical
--                       public.agent_held() (0053): subtract agent_damage_charges.qty
--                       WHERE destroys_bottle (<= p_to) and fleet_events WHERE
--                       kind = 'agent_loss_waived' (<= p_to); zero out if settled <= p_to.
--   J-C (J3, J9)      — Attribute employeePerf bottles, delivery cash, and debt
--                       collections to coalesce(received_by, created_by) (0052/0066, Opt A).
--                       Split physical cash vs direct-to-bank digital payments
--                       (KBZPay/WavePay/Bank) on totals (collectedCash, collectedDigital)
--                       and employeePerf (debtCash, debtDigital, cashTotal).
--   J-D (J1, J4, J10, — Rewrite report_months() with index-friendly date bounds (no
--        J11)           to_char(...) IN (...) full scans) and include agent_damage_charges
--                       in monthly profit (Opt A) + return 'damage' per month.
--                       Make earliestYear global across business tables (not capped by p_to).
--   J-E (J6)          — Add write_offs.client_request_id + unique partial index, extend
--                       z_writeoffs_immutable_columns with client_request_id, and add
--                       atomic idempotent RPC public.create_write_off(p_agent_id,
--                       p_amount, p_note, p_client_request_id) enforcing OM gate,
--                       non-closed/non-archived agent lock, note >= 2 chars, and
--                       writeoff_exceeds_debt (p_amount <= greatest(agent_outstanding, 0),
--                       Opt A) while keeping untouched SQL suite 32 green.

-- =========================================================================
-- J-E (J6) schema: client_request_id + unique partial index on write_offs
-- =========================================================================
alter table public.write_offs
  add column if not exists client_request_id uuid;

create unique index if not exists write_offs_client_request_id_uidx
  on public.write_offs (client_request_id)
  where client_request_id is not null;

drop trigger if exists z_writeoffs_immutable_columns on public.write_offs;
create trigger z_writeoffs_immutable_columns
  before update on public.write_offs
  for each row execute function public.guard_immutable_columns(
    'created_at', 'created_by', 'writeoff_date', 'agent_id', 'client_request_id'
  );

-- =========================================================================
-- J-E (J6): Atomic, idempotent public.create_write_off(...) RPC
--   Enforces OM gate, FOR UPDATE lock on agent row, non-closed/non-archived,
--   amount > 0, note >= 2 chars, and writeoff_exceeds_debt (Opt A).
--   Table triggers still enforce attribution, insert_today, month_lock,
--   note_required, audit_log, and OM notifications.
-- =========================================================================
create or replace function public.create_write_off(
  p_agent_id          uuid,
  p_amount            bigint,
  p_note              text,
  p_client_request_id uuid default null
) returns public.write_offs
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid         uuid := auth.uid();
  v_existing    public.write_offs%rowtype;
  v_agent       public.agents%rowtype;
  v_note        text := btrim(coalesce(p_note, ''));
  v_outstanding bigint;
  v_saved       public.write_offs%rowtype;
begin
  if v_uid is null or not public.is_owner_manager() then
    raise exception 'forbidden: owner or manager only'
      using errcode = '42501';
  end if;

  -- Idempotent replay check before validation/write.
  if p_client_request_id is not null then
    select * into v_existing
      from public.write_offs
     where client_request_id = p_client_request_id;
    if v_existing.id is not null then
      return v_existing;
    end if;
  end if;

  if p_agent_id is null then
    raise exception 'agent_required: ကိုယ်စားလှယ် ရွေးပါ'
      using errcode = 'P0001';
  end if;

  if p_amount is null or p_amount <= 0 then
    raise exception 'invalid_amount: ပမာဏ 0 ထက် ကြီးရပါမယ်'
      using errcode = 'P0001';
  end if;

  if char_length(v_note) < 2 then
    raise exception 'writeoff_note_required: ကြွေးပယ်ဖျက် အကြောင်းရင်း (အနည်းဆုံး ၂ လုံး) ရေးပါ'
      using errcode = 'P0001';
  end if;

  -- Lock agent row so concurrent write-offs serialize cleanly against debt balance.
  select * into v_agent
    from public.agents
   where id = p_agent_id
     for update;
  if v_agent.id is null then
    raise exception 'agent_not_found'
      using errcode = 'P0001';
  end if;
  if v_agent.closed_at is not null then
    raise exception 'agent_closed: cannot record write-off for a closed agent'
      using errcode = 'P0001';
  end if;
  if v_agent.archived_at is not null then
    raise exception 'agent_archived: cannot record write-off for an archived agent'
      using errcode = 'P0001';
  end if;

  -- Option A: block writing off more than the agent's current debt.
  v_outstanding := public.agent_outstanding(p_agent_id);
  if v_outstanding <= 0 or p_amount > v_outstanding then
    raise exception 'writeoff_exceeds_debt: ပယ်ဖျက်ပမာဏသည် ကိုယ်စားလှယ် လက်ရှိကြွေးကျန် (% ကျပ်) ထက် ကျော်လွန်နေပါသည်',
      to_char(greatest(v_outstanding, 0::bigint), 'FM999,999,999,999')
      using errcode = 'P0001';
  end if;

  begin
    insert into public.write_offs (
      agent_id, agent_name, amount, note, client_request_id
    ) values (
      p_agent_id, v_agent.name, p_amount, v_note, p_client_request_id
    )
    returning * into v_saved;
  exception when unique_violation then
    if p_client_request_id is not null then
      select * into v_existing
        from public.write_offs
       where client_request_id = p_client_request_id;
      if v_existing.id is not null then
        return v_existing;
      end if;
    end if;
    raise;
  end;

  return v_saved;
end $$;

revoke all on function public.create_write_off(uuid, bigint, text, uuid) from public, anon;
grant execute on function public.create_write_off(uuid, bigint, text, uuid) to authenticated;

-- =========================================================================
-- J-A (J1, J5): Internal _report_aging_rows(p_as_of)
--   - Includes agent_damage_charges in both balance and charge-date walk
--   - Excludes agents settled <= p_as_of
--   - Remains revoked from public/anon/authenticated
-- =========================================================================
create or replace function public._report_aging_rows(p_as_of date)
returns table (
  agent_key text,
  entry_date date,
  days integer,
  amount bigint,
  bucket text
)
language sql
stable
security definer
set search_path = public
as $$
  with settled as (
    select distinct
           coalesce(st.agent_id::text, 'deleted:' || coalesce(st.agent_name, 'null')) as agent_key
      from public.agent_settlements st
     where st.settle_date <= p_as_of
  ),
  bal as (
    select k.agent_key,
           greatest(0::bigint, sum(k.sales) + sum(k.dmg) - sum(k.coll) - sum(k.paid) - sum(k.wo))::bigint as recv
      from (
        select coalesce(e.agent_id::text, 'deleted:' || coalesce(e.agent_name, 'null')) as agent_key,
               e.amount::bigint as sales,
               0::bigint as dmg,
               e.amount_collected::bigint as coll,
               0::bigint as paid,
               0::bigint as wo
          from public.daily_entries e
         where e.entry_date <= p_as_of
        union all
        select dc.agent_id::text,
               0::bigint,
               dc.total::bigint,
               0::bigint,
               0::bigint,
               0::bigint
          from public.agent_damage_charges dc
         where dc.charge_date <= p_as_of
        union all
        select coalesce(p.agent_id::text, 'deleted:' || coalesce(p.agent_name, 'null')),
               0::bigint,
               0::bigint,
               0::bigint,
               p.amount::bigint,
               0::bigint
          from public.agent_payments p
         where p.payment_date <= p_as_of
        union all
        select coalesce(w.agent_id::text, 'deleted:' || coalesce(w.agent_name, 'null')),
               0::bigint,
               0::bigint,
               0::bigint,
               0::bigint,
               w.amount::bigint
          from public.write_offs w
         where w.writeoff_date <= p_as_of
      ) k
     where not exists (select 1 from settled s where s.agent_key = k.agent_key)
     group by k.agent_key
  ),
  charges as (
    select coalesce(e.agent_id::text, 'deleted:' || coalesce(e.agent_name, 'null')) as agent_key,
           e.entry_date as charge_date,
           e.created_at,
           e.id,
           e.amount::bigint as amt
      from public.daily_entries e
     where e.entry_date <= p_as_of
       and e.amount > 0
    union all
    select dc.agent_id::text as agent_key,
           dc.charge_date as charge_date,
           dc.created_at,
           dc.id,
           dc.total::bigint as amt
      from public.agent_damage_charges dc
     where dc.charge_date <= p_as_of
       and dc.total > 0
  ),
  walk as (
    select b.agent_key,
           c.charge_date,
           c.amt,
           coalesce(
             sum(c.amt) over (
               partition by b.agent_key
               order by c.charge_date desc, c.created_at desc, c.id desc
               rows between unbounded preceding and 1 preceding
             ), 0)::bigint as before_pos,
           b.recv
      from bal b
      join charges c on c.agent_key = b.agent_key
     where b.recv > 0
  )
  select w.agent_key,
         w.charge_date as entry_date,
         (p_as_of - w.charge_date)::integer as days,
         least(w.amt, w.recv - w.before_pos)::bigint as amount,
         case
           when (p_as_of - w.charge_date) <= 30 then 'd30'
           when (p_as_of - w.charge_date) <= 60 then 'd60'
           else 'd60p'
         end as bucket
    from walk w
   where w.amt > 0
     and w.before_pos < w.recv;
$$;

revoke all on function public._report_aging_rows(date) from public, anon, authenticated;

-- =========================================================================
-- J-A + J-B + J-C + J-D: report_range(p_from, p_to)
-- =========================================================================
create or replace function public.report_range(p_from date, p_to date)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_result jsonb;
begin
  if not public.is_owner_manager() then
    raise exception 'owner_manager_only'
      using errcode = '42501';
  end if;

  if p_from is null or p_to is null or p_from > p_to then
    raise exception 'invalid_date_range: ရက်စွဲ အပိုင်းအခြား မမှန်ပါ'
      using errcode = 'P0001';
  end if;

  with groups as (
    select a.id::text as gkey,
           a.name as gname,
           (a.closed_at is not null) as closed,
           false as deleted,
           a.name as sort_name
      from public.agents a
    union all
    select d.gkey,
           coalesce(d.agent_name, '—') as gname,
           true as closed,
           true as deleted,
           coalesce(d.agent_name, '—') as sort_name
      from (
        select distinct
               'deleted:' || coalesce(r.agent_name, 'null') as gkey,
               r.agent_name
          from (
            select agent_name from public.daily_entries
              where agent_id is null and entry_date <= p_to
            union all
            select agent_name from public.write_offs
              where agent_id is null and writeoff_date <= p_to
            union all
            select agent_name from public.agent_payments
              where agent_id is null and payment_date <= p_to
            union all
            select agent_name from public.agent_deposits
              where agent_id is null and deposit_date <= p_to
            union all
            select agent_name from public.agent_settlements
              where agent_id is null and settle_date <= p_to
          ) r
      ) d
  ),
  e_agg as (
    select coalesce(e.agent_id::text, 'deleted:' || coalesce(e.agent_name, 'null')) as gkey,
           sum(e.amount)::bigint as all_sales,
           sum(e.amount_collected)::bigint as all_coll,
           sum(e.delivered_qty - e.returned_qty)::bigint as bottles,
           coalesce(sum(e.amount) filter (where e.entry_date between p_from and p_to), 0)::bigint as r_sales,
           coalesce(sum(e.amount_collected) filter (where e.entry_date between p_from and p_to), 0)::bigint as r_coll
      from public.daily_entries e
     where e.entry_date <= p_to
     group by 1
  ),
  dmg_agg as (
    select dc.agent_id::text as gkey,
           sum(dc.total)::bigint as all_dmg,
           coalesce(sum(dc.total) filter (where dc.charge_date between p_from and p_to), 0)::bigint as r_dmg,
           coalesce(sum(dc.qty) filter (where dc.destroys_bottle), 0)::bigint as dmg_btls
      from public.agent_damage_charges dc
     where dc.charge_date <= p_to
     group by 1
  ),
  waived_agg as (
    select fe.agent_id::text as gkey,
           coalesce(sum(-fe.qty), 0)::bigint as waived_btls
      from public.fleet_events fe
     where fe.agent_id is not null
       and fe.kind = 'agent_loss_waived'
       and fe.event_date <= p_to
     group by 1
  ),
  w_agg as (
    select coalesce(w.agent_id::text, 'deleted:' || coalesce(w.agent_name, 'null')) as gkey,
           sum(w.amount)::bigint as all_wo,
           coalesce(sum(w.amount) filter (where w.writeoff_date between p_from and p_to), 0)::bigint as r_wo
      from public.write_offs w
     where w.writeoff_date <= p_to
     group by 1
  ),
  p_agg as (
    select coalesce(p.agent_id::text, 'deleted:' || coalesce(p.agent_name, 'null')) as gkey,
           sum(p.amount)::bigint as all_paid,
           coalesce(sum(p.amount) filter (where p.payment_date between p_from and p_to), 0)::bigint as r_paid,
           coalesce(sum(p.amount) filter (
             where p.payment_date between p_from and p_to
               and coalesce(nullif(lower(btrim(p.method)), ''), 'cash') = 'cash'
           ), 0)::bigint as r_paid_cash,
           coalesce(sum(p.amount) filter (
             where p.payment_date between p_from and p_to
               and coalesce(nullif(lower(btrim(p.method)), ''), 'cash') <> 'cash'
           ), 0)::bigint as r_paid_digital
      from public.agent_payments p
     where p.payment_date <= p_to
     group by 1
  ),
  d_agg as (
    select coalesce(d.agent_id::text, 'deleted:' || coalesce(d.agent_name, 'null')) as gkey,
           sum(d.amount)::bigint as dep_total
      from public.agent_deposits d
     where d.deposit_date <= p_to
     group by 1
  ),
  s_one as (
    select distinct on (s.gkey) s.gkey, s.settle_date, s.forfeiture_income, s.net_refund
      from (
        select coalesce(st.agent_id::text, 'deleted:' || coalesce(st.agent_name, 'null')) as gkey,
               st.settle_date, st.forfeiture_income, st.net_refund, st.created_at
          from public.agent_settlements st
         where st.settle_date <= p_to
      ) s
     order by s.gkey, s.settle_date asc, s.created_at asc
  ),
  per_agent as (
    select g.gkey,
           g.gname,
           g.closed,
           g.deleted,
           coalesce(e.r_sales, 0)::bigint as sales,
           coalesce(dm.r_dmg, 0)::bigint as damage_charges,
           (coalesce(e.r_coll, 0) + coalesce(p.r_paid_cash, 0))::bigint as collected_cash,
           coalesce(p.r_paid_digital, 0)::bigint as collected_digital,
           (coalesce(e.r_coll, 0) + coalesce(p.r_paid, 0))::bigint as collected,
           coalesce(w.r_wo, 0)::bigint as write_off,
           case when s.gkey is not null then 0::bigint
                else greatest(0::bigint,
                  coalesce(e.all_sales, 0) + coalesce(dm.all_dmg, 0)
                  - coalesce(e.all_coll, 0) - coalesce(p.all_paid, 0) - coalesce(w.all_wo, 0)
                )::bigint
           end as receivable,
           case when s.gkey is not null then 0::bigint
                else (
                  coalesce(e.all_sales, 0) + coalesce(dm.all_dmg, 0)
                  - coalesce(e.all_coll, 0) - coalesce(p.all_paid, 0) - coalesce(w.all_wo, 0)
                )::bigint
           end as receivable_raw,
           case when s.gkey is not null then 0::bigint
                else (
                  coalesce(e.bottles, 0) - coalesce(dm.dmg_btls, 0) - coalesce(wa.waived_btls, 0)
                )::bigint
           end as bottles,
           case when s.gkey is not null then 0::bigint else coalesce(d.dep_total, 0)::bigint end as deposit,
           case when s.gkey is not null and s.settle_date between p_from and p_to
                then s.forfeiture_income::bigint else 0::bigint end as forfeiture_r,
           case when s.gkey is not null and s.settle_date between p_from and p_to
                then s.net_refund::bigint else 0::bigint end as refund_r
      from groups g
      left join e_agg      e  on e.gkey  = g.gkey
      left join dmg_agg    dm on dm.gkey = g.gkey
      left join waived_agg wa on wa.gkey = g.gkey
      left join w_agg      w  on w.gkey  = g.gkey
      left join p_agg      p  on p.gkey  = g.gkey
      left join d_agg      d  on d.gkey  = g.gkey
      left join s_one      s  on s.gkey  = g.gkey
  ),
  totals as (
    select coalesce(sum(sales), 0)::bigint as sales,
           coalesce(sum(damage_charges), 0)::bigint as damage_charges,
           coalesce(sum(collected), 0)::bigint as collected,
           coalesce(sum(collected_cash), 0)::bigint as collected_cash,
           coalesce(sum(collected_digital), 0)::bigint as collected_digital,
           coalesce(sum(write_off), 0)::bigint as write_offs,
           coalesce(sum(receivable), 0)::bigint as receivable,
           coalesce(sum(receivable_raw), 0)::bigint as receivable_raw,
           coalesce(sum(deposit), 0)::bigint as deposit_liability,
           coalesce(sum(forfeiture_r), 0)::bigint as forfeiture_income,
           coalesce(sum(refund_r), 0)::bigint as refunds
      from per_agent
  ),
  cat as (
    select coalesce(c.name, 'အမျိုးအစား မသတ်မှတ်') as name,
           sum(x.amount)::bigint as total,
           min(x.expense_date) as first_date,
           min(x.created_at) as first_created
      from public.expenses x
      left join public.expense_categories c on c.id = x.category_id
     where x.expense_date between p_from and p_to
     group by 1
  ),
  cat_json as (
    select coalesce(
             jsonb_agg(jsonb_build_object('name', name, 'total', total)
                       order by total desc, first_date asc, first_created asc),
             '[]'::jsonb) as by_category,
           coalesce(sum(total), 0)::bigint as expense_total
      from cat
  ),
  payroll as (
    select coalesce(sum(base + bonus), 0)::bigint as total
      from public.payroll_runs
     where month between to_char(p_from, 'YYYY-MM') and to_char(p_to, 'YYYY-MM')
  ),
  aging_rows as (
    select r.agent_key, r.entry_date, r.days, r.amount, r.bucket,
           case when g.deleted then g.gname || ' (ဖျက်ပြီး)' else g.gname end as gname
      from public._report_aging_rows(p_to) r
      join groups g on g.gkey = r.agent_key
  ),
  aging_json as (
    select coalesce(sum(amount) filter (where bucket = 'd30'), 0)::bigint as d30,
           coalesce(sum(amount) filter (where bucket = 'd60'), 0)::bigint as d60,
           coalesce(sum(amount) filter (where bucket = 'd60p'), 0)::bigint as d60p,
           coalesce(
             jsonb_agg(jsonb_build_object(
                         'bucket', bucket,
                         'agent', gname,
                         'date', to_char(entry_date, 'YYYY-MM-DD'),
                         'days', greatest(0, days),
                         'amount', amount)
                       order by days desc, amount desc, gname asc, entry_date desc),
             '[]'::jsonb) as rows
      from aging_rows
  ),
  per_agent_json as (
    select coalesce(
             jsonb_agg(jsonb_build_object(
                         'id', gkey,
                         'name', gname,
                         'closed', closed,
                         'deleted', deleted,
                         'sales', sales,
                         'damageCharges', damage_charges,
                         'collected', collected,
                         'writeOff', write_off,
                         'receivable', receivable,
                         'receivableRaw', receivable_raw,
                         'bottles', bottles,
                         'deposit', deposit)
                       order by receivable desc, gname asc),
             '[]'::jsonb) as per_agent
      from per_agent
  ),
  -- J-C (Opt A): attribute bottles, delivery cash, and debt collections to
  -- coalesce(received_by, created_by); split physical cash vs digital.
  emp as (
    select coalesce(e.received_by, e.created_by) as uid,
           0 as src,
           e.entry_date as d,
           e.created_at as ca,
           e.delivered_qty::bigint as bottles,
           e.amount_collected::bigint as cash,
           0::bigint as debt_cash,
           0::bigint as debt_digital
      from public.daily_entries e
     where coalesce(e.received_by, e.created_by) is not null
       and e.entry_date between p_from and p_to
    union all
    select coalesce(p.received_by, p.created_by) as uid,
           1 as src,
           p.payment_date as d,
           p.created_at as ca,
           0::bigint as bottles,
           0::bigint as cash,
           case when coalesce(nullif(lower(btrim(p.method)), ''), 'cash') = 'cash'
                then p.amount::bigint else 0::bigint end as debt_cash,
           case when coalesce(nullif(lower(btrim(p.method)), ''), 'cash') <> 'cash'
                then p.amount::bigint else 0::bigint end as debt_digital
      from public.agent_payments p
     where coalesce(p.received_by, p.created_by) is not null
       and p.payment_date between p_from and p_to
  ),
  emp_first as (
    select distinct on (uid) uid, src, d, ca
      from emp
     order by uid, src, d, ca
  ),
  emp_agg as (
    select e.uid,
           sum(e.bottles)::bigint as bottles,
           sum(e.cash)::bigint as cash,
           sum(e.debt_cash)::bigint as debt_cash,
           sum(e.debt_digital)::bigint as debt_digital,
           sum(e.debt_cash + e.debt_digital)::bigint as debt_collected,
           sum(e.cash + e.debt_cash)::bigint as cash_total,
           sum(e.cash + e.debt_cash + e.debt_digital)::bigint as total,
           f.src as f_src, f.d as f_d, f.ca as f_ca
      from emp e
      join emp_first f on f.uid = e.uid
     group by e.uid, f.src, f.d, f.ca
  ),
  emp_json as (
    select coalesce(
             jsonb_agg(jsonb_build_object(
                         'id', uid,
                         'bottles', bottles,
                         'cash', cash,
                         'debtCash', debt_cash,
                         'debtDigital', debt_digital,
                         'debtCollected', debt_collected,
                         'cashTotal', cash_total,
                         'total', total)
                       order by total desc, f_src asc, f_d asc, f_ca asc),
             '[]'::jsonb) as employee_perf
      from emp_agg
  ),
  wo_json as (
    select coalesce(
             jsonb_agg(jsonb_build_object(
                         'id', w.id,
                         'agent_id', w.agent_id,
                         'agent_name', w.agent_name,
                         'writeoff_date', to_char(w.writeoff_date, 'YYYY-MM-DD'),
                         'amount', w.amount,
                         'note', w.note,
                         'created_by', w.created_by,
                         'created_at', w.created_at)
                       order by w.writeoff_date desc, w.created_at desc, w.id desc),
             '[]'::jsonb) as range_write_offs
      from public.write_offs w
     where w.writeoff_date between p_from and p_to
  )
  select jsonb_build_object(
    'sales', t.sales,
    'damageCharges', t.damage_charges,
    'collected', t.collected,
    'collectedCash', t.collected_cash,
    'collectedDigital', t.collected_digital,
    'writeOffs', t.write_offs,
    'expenseTotal', cj.expense_total,
    'byCategory', cj.by_category,
    'payroll', pr.total,
    'profit', t.sales + t.forfeiture_income + t.damage_charges - cj.expense_total - pr.total - t.write_offs,
    'forfeitureIncome', t.forfeiture_income,
    'refunds', t.refunds,
    'depositLiability', t.deposit_liability,
    'receivable', t.receivable,
    'receivableRaw', t.receivable_raw,
    'aging', jsonb_build_object('d30', aj.d30, 'd60', aj.d60, 'd60p', aj.d60p),
    'agingRows', aj.rows,
    'perAgent', pj.per_agent,
    'employeePerf', ej.employee_perf,
    'rangeWriteOffs', wj.range_write_offs,
    'hasData', (
      exists (select 1 from public.daily_entries where entry_date <= p_to)
      or exists (select 1 from public.agent_damage_charges where charge_date <= p_to)
      or exists (select 1 from public.expenses where expense_date between p_from and p_to)
      or exists (select 1 from public.agent_payments where payment_date <= p_to)
      or exists (select 1 from public.write_offs where writeoff_date <= p_to)
      or exists (select 1 from public.payroll_runs
                 where month between to_char(p_from, 'YYYY-MM') and to_char(p_to, 'YYYY-MM'))
      or exists (select 1 from public.agent_deposits where deposit_date <= p_to)
      or exists (select 1 from public.agent_settlements where settle_date <= p_to)
    ),
    -- J-D (J11): global earliest business year (not truncated by p_to).
    'earliestYear', nullif(
      least(
        coalesce((select extract(year from min(entry_date))::int from public.daily_entries), 9999),
        coalesce((select extract(year from min(expense_date))::int from public.expenses), 9999),
        coalesce((select extract(year from min(payment_date))::int from public.agent_payments), 9999),
        coalesce((select extract(year from min(charge_date))::int from public.agent_damage_charges), 9999),
        coalesce((select extract(year from min(deposit_date))::int from public.agent_deposits), 9999)
      ),
      9999
    )
  ) into v_result
  from totals t, cat_json cj, payroll pr, aging_json aj, per_agent_json pj,
       emp_json ej, wo_json wj;

  return v_result;
end $$;

revoke all on function public.report_range(date, date) from public, anon;
grant execute on function public.report_range(date, date) to authenticated;

-- =========================================================================
-- J-D (J1, J10): report_months(p_from_month, p_months, p_cap, p_exp_cap)
--   - Index-friendly date range bounds (replaces to_char(...) IN (...))
--   - Includes agent_damage_charges in profit (Opt A) and returns 'damage'
-- =========================================================================
create or replace function public.report_months(
  p_from_month text,
  p_months integer,
  p_cap date,
  p_exp_cap date
)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_start_date date;
  v_end_date   date;
  v_sales_cap  date;
  v_exp_cap    date;
  v_start_ym   text;
  v_end_ym     text;
  v_result     jsonb;
begin
  if not public.is_owner_manager() then
    raise exception 'owner_manager_only'
      using errcode = '42501';
  end if;
  if p_months is null or p_months < 1 or p_months > 60 then
    raise exception 'invalid_months'
      using errcode = 'P0001';
  end if;
  if p_from_month is null or p_from_month !~ '^\d{4}-\d{2}$' then
    raise exception 'invalid_month'
      using errcode = 'P0001';
  end if;

  v_start_date := (p_from_month || '-01')::date;
  v_end_date   := (v_start_date + make_interval(months => p_months) - interval '1 day')::date;
  v_sales_cap  := least(coalesce(p_cap, v_end_date), v_end_date);
  v_exp_cap    := least(coalesce(p_exp_cap, v_end_date), v_end_date);
  v_start_ym   := to_char(v_start_date, 'YYYY-MM');
  v_end_ym     := to_char(v_end_date, 'YYYY-MM');

  with months as (
    select to_char(v_start_date + make_interval(months => i), 'YYYY-MM') as m,
           i
      from generate_series(0, p_months - 1) as i
  ),
  sales_m as (
    select to_char(e.entry_date, 'YYYY-MM') as m, sum(e.amount)::bigint as total
      from public.daily_entries e
     where e.entry_date >= v_start_date
       and e.entry_date <= v_sales_cap
     group by 1
  ),
  dmg_m as (
    select to_char(dc.charge_date, 'YYYY-MM') as m, sum(dc.total)::bigint as total
      from public.agent_damage_charges dc
     where dc.charge_date >= v_start_date
       and dc.charge_date <= v_sales_cap
     group by 1
  ),
  exp_m as (
    select to_char(x.expense_date, 'YYYY-MM') as m, sum(x.amount)::bigint as total
      from public.expenses x
     where x.expense_date >= v_start_date
       and x.expense_date <= v_exp_cap
     group by 1
  ),
  pay_m as (
    select r.month as m, sum(r.base + r.bonus)::bigint as total
      from public.payroll_runs r
     where r.month >= v_start_ym
       and r.month <= v_end_ym
     group by 1
  ),
  wo_m as (
    select to_char(w.writeoff_date, 'YYYY-MM') as m, sum(w.amount)::bigint as total
      from public.write_offs w
     where w.writeoff_date >= v_start_date
       and w.writeoff_date <= v_sales_cap
     group by 1
  ),
  forf_m as (
    select to_char(s.settle_date, 'YYYY-MM') as m, sum(s.forfeiture_income)::bigint as total
      from public.agent_settlements s
     where s.settle_date >= v_start_date
       and s.settle_date <= v_sales_cap
     group by 1
  )
  select coalesce(
           jsonb_agg(jsonb_build_object(
                       'month', mo.m,
                       'sales', coalesce(sm.total, 0),
                       'damage', coalesce(dm.total, 0),
                       'costs', coalesce(em.total, 0) + coalesce(pm.total, 0)
                                + coalesce(wm.total, 0),
                       'profit', coalesce(sm.total, 0) + coalesce(fm.total, 0) + coalesce(dm.total, 0)
                                 - (coalesce(em.total, 0) + coalesce(pm.total, 0)
                                    + coalesce(wm.total, 0)))
                     order by mo.i),
           '[]'::jsonb)
    into v_result
    from months mo
    left join sales_m sm on sm.m = mo.m
    left join dmg_m   dm on dm.m = mo.m
    left join exp_m   em on em.m = mo.m
    left join pay_m   pm on pm.m = mo.m
    left join wo_m    wm on wm.m = mo.m
    left join forf_m  fm on fm.m = mo.m;

  return v_result;
end $$;

revoke all on function public.report_months(text, integer, date, date) from public, anon;
grant execute on function public.report_months(text, integer, date, date) to authenticated;

-- =========================================================================
-- J-A: report_aging(p_as_of) — delegates to updated _report_aging_rows()
-- =========================================================================
create or replace function public.report_aging(p_as_of date)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_result jsonb;
begin
  if not public.is_owner_manager() then
    raise exception 'owner_manager_only'
      using errcode = '42501';
  end if;

  select jsonb_build_object(
    'd30', coalesce(sum(amount) filter (where bucket = 'd30'), 0)::bigint,
    'd60', coalesce(sum(amount) filter (where bucket = 'd60'), 0)::bigint,
    'd60p', coalesce(sum(amount) filter (where bucket = 'd60p'), 0)::bigint
  ) into v_result
  from public._report_aging_rows(p_as_of);

  return v_result;
end $$;

revoke all on function public.report_aging(date) from public, anon;
grant execute on function public.report_aging(date) to authenticated;
-- END MIGRATION: 0068_reports_fix_pack_j.sql
