-- 45_users_pack_n.sql — Migration 0072: Fix Pack N (UsersPage & account admin hardening).
--
-- Verifies:
--   1. N1 (Q2=A): profiles_one_active_agent_login unique partial index exists and blocks
--      duplicate active agent logins at DB level (while permitting an inactive + active pair).
--   2. N1 (Q2=A): admin_create_user() rejects NULL username/role, closed agents, archived
--      agents, and agents that already have an active login; succeeds for open unlinked agents.
--   3. N1 (Q2=A): guard_profile_columns() blocks reactivating an agent login when the linked
--      agent was closed/archived or another active login now exists for that agent, and blocks
--      one-time linking onto an already-linked agent.
--   4. N2: admin_reset_pin() enforces login_lock_status() on owner self-reset (account_locked)
--      while keeping non-self reset (which clears lockout) working.
--   5. N10 (Q3=A): format_balance_mmk(bigint) has search_path=public, remains IMMUTABLE,
--      and has EXECUTE revoked from public, anon, authenticated.
--   6. ACLs on admin_create_user, admin_reset_pin, guard_profile_columns.

begin;

-- =========================================================================
-- 1. Metadata, unique index, format_balance_mmk search_path & ACLs
-- =========================================================================
select testkit.assert_true(
  exists (
    select 1 from pg_indexes
     where schemaname = 'public'
       and tablename = 'profiles'
       and indexname = 'profiles_one_active_agent_login'
  ),
  '1a: profiles_one_active_agent_login partial unique index exists');

select testkit.assert_true(
  (select p.provolatile = 'i'
      and p.proconfig = array['search_path=public']
      and not has_function_privilege('public', p.oid, 'EXECUTE')
      and not has_function_privilege('anon', p.oid, 'EXECUTE')
      and not has_function_privilege('authenticated', p.oid, 'EXECUTE')
     from pg_proc p
     join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = 'format_balance_mmk'),
  '1b: format_balance_mmk(bigint) is IMMUTABLE with search_path=public and revoked ACLs');

select testkit.assert_true(
  (select not has_function_privilege('public', 'public.admin_create_user(text,text,text,uuid,text)', 'EXECUTE')
      and not has_function_privilege('anon', 'public.admin_create_user(text,text,text,uuid,text)', 'EXECUTE')
      and has_function_privilege('authenticated', 'public.admin_create_user(text,text,text,uuid,text)', 'EXECUTE')
      and not has_function_privilege('public', 'public.admin_reset_pin(uuid,text,text)', 'EXECUTE')
      and not has_function_privilege('anon', 'public.admin_reset_pin(uuid,text,text)', 'EXECUTE')
      and has_function_privilege('authenticated', 'public.admin_reset_pin(uuid,text,text)', 'EXECUTE')
      and not has_function_privilege('public', 'public.guard_profile_columns()', 'EXECUTE')
      and not has_function_privilege('anon', 'public.guard_profile_columns()', 'EXECUTE')
      and not has_function_privilege('authenticated', 'public.guard_profile_columns()', 'EXECUTE')),
  '1c: admin_create_user, admin_reset_pin, and guard_profile_columns ACLs are locked');

-- =========================================================================
-- 2. Fixture setup for N1 & N2 tests
-- =========================================================================
insert into public.agents (id, code, name, default_unit_price, deposit_per_bottle, active, closed_at, archived_at) values
  ('45000000-0000-4000-8000-0000000000a1', 'N45O', 'PackN Open Agent',     300, 0, true,  null,  null),
  ('45000000-0000-4000-8000-0000000000a2', 'N45C', 'PackN Closed Agent',   300, 0, false, now(), null),
  ('45000000-0000-4000-8000-0000000000a3', 'N45R', 'PackN Archived Agent', 300, 0, false, null,  now());

-- Direct privileged insert of a 2nd active agent login for Agent A is rejected by unique index.
insert into auth.users (id, email) values
  ('45000000-0000-4000-8000-0000000000b1', 't_dup_idx45@waterfactory.local'),
  ('45000000-0000-4000-8000-0000000000b2', 't_inact_closed45@waterfactory.local'),
  ('45000000-0000-4000-8000-0000000000b3', 't_inact_dup45@waterfactory.local'),
  ('45000000-0000-4000-8000-0000000000b4', 't_unlinked45@waterfactory.local');

select testkit.assert_error('duplicate key value violates unique constraint "profiles_one_active_agent_login"',
  $$insert into public.profiles (id, username, role, agent_id, active)
    values ('45000000-0000-4000-8000-0000000000b1', 't_dup_idx45', 'agent', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', true)$$);

-- Seed: inactive login linked to closed agent, inactive login linked to Agent A (which has active t_agenta),
-- and an active unlinked agent login.
insert into public.profiles (id, username, role, agent_id, active) values
  ('45000000-0000-4000-8000-0000000000b2', 't_inact_closed45', 'agent', '45000000-0000-4000-8000-0000000000a2', false),
  ('45000000-0000-4000-8000-0000000000b3', 't_inact_dup45',    'agent', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', false),
  ('45000000-0000-4000-8000-0000000000b4', 't_unlinked45',     'agent', null, true);

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

-- =========================================================================
-- 3. N1: admin_create_user NULL, closed, archived, and duplicate guards
-- =========================================================================
select testkit.assert_error('invalid_username',
  $$select public.admin_create_user(null, '1234', 'staff', null, null)$$);

select testkit.assert_error('invalid_role',
  $$select public.admin_create_user('t_nullrole45', '1234', null, null, null)$$);

select testkit.assert_error('agent_closed_or_archived',
  $$select public.admin_create_user('t_ag_closed45', '1234', 'agent', '45000000-0000-4000-8000-0000000000a2', 'Closed Login')$$);

select testkit.assert_error('agent_closed_or_archived',
  $$select public.admin_create_user('t_ag_arch45', '1234', 'agent', '45000000-0000-4000-8000-0000000000a3', 'Arch Login')$$);

select testkit.assert_error('agent_login_exists',
  $$select public.admin_create_user('t_ag_dup45', '1234', 'agent', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'Dup Login')$$);

-- Creating login for open, unlinked agent succeeds...
select testkit.assert_true(
  (public.admin_create_user(
     't_ag_open45', '1234', 'agent', '45000000-0000-4000-8000-0000000000a1', 'Open Login'
   ) ->> 'agent_id') = '45000000-0000-4000-8000-0000000000a1',
  '3a: admin_create_user succeeds for open unlinked agent');

-- ...and a 2nd login for that same agent is now rejected!
select testkit.assert_error('agent_login_exists',
  $$select public.admin_create_user('t_ag_open45_2', '1234', 'agent', '45000000-0000-4000-8000-0000000000a1', 'Open Login 2')$$);

-- =========================================================================
-- 4. N1: guard_profile_columns blocks unsafe reactivation & dup one-time link
-- =========================================================================
select testkit.assert_error('agent_closed_or_archived',
  $$update public.profiles set active = true
     where id = '45000000-0000-4000-8000-0000000000b2'$$);

select testkit.assert_error('agent_login_exists',
  $$update public.profiles set active = true
     where id = '45000000-0000-4000-8000-0000000000b3'$$);

select testkit.assert_error('agent_login_exists',
  $$update public.profiles set agent_id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
     where id = '45000000-0000-4000-8000-0000000000b4'$$);

-- =========================================================================
-- 5. N2: admin_reset_pin enforces login_lock_status on owner self-reset
-- =========================================================================
reset role;
insert into public.pin_attempts (username, fails, locked_until, updated_at)
values ('t_owner', 0, now() + interval '15 minutes', now())
on conflict (username) do update
  set locked_until = excluded.locked_until, updated_at = now();

-- Also lock staff to confirm owner can still unlock a locked NON-self account via reset
insert into public.pin_attempts (username, fails, locked_until, updated_at)
values ('t_staff', 0, now() + interval '15 minutes', now())
on conflict (username) do update
  set locked_until = excluded.locked_until, updated_at = now();

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

-- Self-reset blocked while owner is locked
select testkit.assert_error('account_locked',
  $$select public.admin_reset_pin('11111111-1111-4111-8111-111111111111', '87654321', '123456')$$);

-- Owner resetting locked staff still succeeds and clears staff's lockout
select public.admin_reset_pin('33333333-3333-4333-8333-333333333333', '5678');
select testkit.assert_true(
  public.login_lock_status('t_staff') is null,
  '5b: non-self admin_reset_pin still clears target lockout');

rollback;
reset role;

do $$ begin raise notice '45_users_pack_n: all assertions passed'; end $$;
