-- 46_settings_pack_o.sql — Migration 0073: Fix Pack O (SettingsPage & MonthLockCard hardening).
--
-- Verifies:
--   1. Metadata, trigger attachment, search_path=public, and ACLs for
--      guard_app_settings_write(), public_factory_name(), guard_month_locks_insert().
--   2. O2 (Q1=A): app_settings_validate rejects blank/overlong factory_name,
--      overlong phone/address, negative/non-integer/over-cap price & deposit,
--      out-of-range debt_alert_days & refresh_seconds, and invalid last_backup_at;
--      trims factory_name and stamps server-side updated_at := now() on valid writes;
--      compatible with ISO-8601, Postgres now()::text, and JSON null last_backup_at.
--   3. O2 (Q1=A): public_factory_name() falls back to 'ရေသန့်စက်ရုံ' on blank/whitespace
--      factory_name and returns the trimmed factory_name when set (tested as anon & auth).
--   4. O4 (Q1=A): guard_month_locks_insert() pins new.locked_by := auth.uid() when an
--      authenticated manager/co-owner attempts to spoof locked_by or pass NULL, while
--      continuing to reject future months and non-first-of-month dates.

begin;

-- =========================================================================
-- 1. Metadata, search_path, and ACLs
-- =========================================================================
select testkit.assert_true(
  exists (
    select 1 from pg_trigger t
    join pg_class c on c.oid = t.tgrelid
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public'
      and c.relname = 'app_settings'
      and t.tgname = 'app_settings_validate'
      and not t.tgisinternal
  ),
  '1a: app_settings_validate trigger attached to public.app_settings');

select testkit.assert_true(
  (select p.proconfig = array['search_path=public']
      and not p.prosecdef
      and not has_function_privilege('public', p.oid, 'EXECUTE')
      and not has_function_privilege('anon', p.oid, 'EXECUTE')
      and not has_function_privilege('authenticated', p.oid, 'EXECUTE')
     from pg_proc p
     join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = 'guard_app_settings_write'),
  '1b: guard_app_settings_write has search_path=public and EXECUTE revoked');

select testkit.assert_true(
  (select p.proconfig = array['search_path=public']
      and p.prosecdef
      and not has_function_privilege('public', p.oid, 'EXECUTE')
      and has_function_privilege('anon', p.oid, 'EXECUTE')
      and has_function_privilege('authenticated', p.oid, 'EXECUTE')
     from pg_proc p
     join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = 'public_factory_name'),
  '1c: public_factory_name retains SECURITY DEFINER, search_path=public, anon+auth ACL');

select testkit.assert_true(
  (select p.proconfig = array['search_path=public']
      and not has_function_privilege('public', p.oid, 'EXECUTE')
      and not has_function_privilege('anon', p.oid, 'EXECUTE')
      and not has_function_privilege('authenticated', p.oid, 'EXECUTE')
     from pg_proc p
     join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = 'guard_month_locks_insert'),
  '1d: guard_month_locks_insert has search_path=public and EXECUTE revoked');

-- =========================================================================
-- 2. O2: app_settings_validate trigger checks (Primary Owner)
-- =========================================================================
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

-- Blank / whitespace / non-string / overlong factory_name
select testkit.assert_error('factory_name_blank',
  $$update public.app_settings set value = '""'::jsonb where key = 'factory_name'$$);

select testkit.assert_error('factory_name_blank',
  $$update public.app_settings set value = '"   "'::jsonb where key = 'factory_name'$$);

select testkit.assert_error('factory_name_blank',
  $$update public.app_settings set value = '123'::jsonb where key = 'factory_name'$$);

select testkit.assert_error('factory_name_too_long',
  $$update public.app_settings set value = to_jsonb(repeat('က', 121)) where key = 'factory_name'$$);

-- Invalid phone / address
select testkit.assert_error('setting_invalid_phone',
  $$update public.app_settings set value = to_jsonb(repeat('9', 121)) where key = 'factory_phone'$$);

select testkit.assert_error('setting_invalid_address',
  $$update public.app_settings set value = to_jsonb(repeat('A', 301)) where key = 'factory_address'$$);

-- Invalid default_price_per_bottle & default_deposit_per_bottle
select testkit.assert_error('setting_invalid_money',
  $$update public.app_settings set value = '-100'::jsonb where key = 'default_price_per_bottle'$$);

select testkit.assert_error('setting_invalid_money',
  $$update public.app_settings set value = '100.5'::jsonb where key = 'default_price_per_bottle'$$);

select testkit.assert_error('setting_invalid_money',
  $$update public.app_settings set value = '"500"'::jsonb where key = 'default_deposit_per_bottle'$$);

select testkit.assert_error('setting_invalid_money',
  $$update public.app_settings set value = '10000001'::jsonb where key = 'default_deposit_per_bottle'$$);

-- Invalid debt_alert_days & refresh_seconds
select testkit.assert_error('setting_invalid_days',
  $$update public.app_settings set value = '0'::jsonb where key = 'debt_alert_days'$$);

select testkit.assert_error('setting_invalid_days',
  $$update public.app_settings set value = '3651'::jsonb where key = 'debt_alert_days'$$);

select testkit.assert_error('setting_invalid_refresh',
  $$update public.app_settings set value = '4'::jsonb where key = 'refresh_seconds'$$);

select testkit.assert_error('setting_invalid_refresh',
  $$update public.app_settings set value = '3601'::jsonb where key = 'refresh_seconds'$$);

-- Invalid last_backup_at
select testkit.assert_error('setting_invalid_timestamp',
  $$update public.app_settings set value = '"not-a-timestamp"'::jsonb where key = 'last_backup_at'$$);

select testkit.assert_error('setting_invalid_timestamp',
  $$update public.app_settings set value = '99999'::jsonb where key = 'last_backup_at'$$);

-- Valid writes succeed: factory_name trimmed, server-side updated_at enforced
update public.app_settings
   set value = '"  ရေသန့်စက်ရုံ စမ်းသပ်  "'::jsonb,
       updated_at = '2020-01-01T00:00:00Z'::timestamptz
 where key = 'factory_name';

select testkit.assert_true(
  (select value #>> '{}' = 'ရေသန့်စက်ရုံ စမ်းသပ်'
      and updated_at > '2025-01-01T00:00:00Z'::timestamptz
     from public.app_settings
    where key = 'factory_name'),
  '2a: factory_name is trimmed and updated_at is forced to now()');

-- Valid money, days, refresh, and last_backup_at (ISO, now()::text, null)
insert into public.app_settings (key, value) values
  ('default_price_per_bottle', '1500'::jsonb),
  ('default_deposit_per_bottle', '0'::jsonb),
  ('debt_alert_days', '14'::jsonb),
  ('refresh_seconds', '15'::jsonb),
  ('last_backup_at', '"2026-12-30T07:00:00.000Z"'::jsonb)
on conflict (key) do update set value = excluded.value;

insert into public.app_settings (key, value)
values ('last_backup_at', to_jsonb(now()::text))
on conflict (key) do update set value = excluded.value;

insert into public.app_settings (key, value)
values ('last_backup_at', 'null'::jsonb)
on conflict (key) do update set value = excluded.value;

select testkit.assert_true(
  (select public.public_factory_name() = 'ရေသန့်စက်ရုံ စမ်းသပ်'),
  '2b: public_factory_name returns trimmed factory_name for authenticated');

-- =========================================================================
-- 3. O2: public_factory_name() blank fallback (tested as anon)
-- =========================================================================
reset role;
alter table public.app_settings disable trigger app_settings_validate;
update public.app_settings set value = '"   "'::jsonb where key = 'factory_name';
alter table public.app_settings enable trigger app_settings_validate;

set local role anon;
select testkit.assert_true(
  public.public_factory_name() = 'ရေသန့်စက်ရုံ',
  '3a: public_factory_name falls back to generic title on blank factory_name for anon');

-- =========================================================================
-- 4. O4: month_locks.locked_by attribution pinning (Manager caller)
-- =========================================================================
reset role;
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-4222-8222-222222222222"}', true);

-- Manager attempts to spoof locked_by to Primary Owner UUID
insert into public.month_locks (month, locked_by)
values ('2025-01-01', '11111111-1111-4111-8111-111111111111');

select testkit.assert_true(
  (select locked_by = '22222222-2222-4222-8222-222222222222'
     from public.month_locks
    where month = '2025-01-01'),
  '4a: spoofed locked_by is overwritten with caller auth.uid()');

-- Manager inserts NULL locked_by -> pinned to caller auth.uid()
insert into public.month_locks (month, locked_by)
values ('2025-02-01', null);

select testkit.assert_true(
  (select locked_by = '22222222-2222-4222-8222-222222222222'
     from public.month_locks
    where month = '2025-02-01'),
  '4b: NULL locked_by is pinned to caller auth.uid()');

-- Existing future-month and first-of-month guards remain intact
select testkit.assert_error('future_month_not_allowed',
  $$insert into public.month_locks (month) values ('2099-01-01')$$);

select testkit.assert_error('invalid_month',
  $$insert into public.month_locks (month) values ('2025-03-15')$$);

rollback;
