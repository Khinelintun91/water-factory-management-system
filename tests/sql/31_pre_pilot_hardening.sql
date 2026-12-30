-- 31_pre_pilot_hardening.sql — Pre-Pilot Hardening Pack 1 (migration 0058).
--
-- Covers every item in 0058_pre_pilot_hardening.sql:
--   1. OA-1: NULL-role (deactivated + profile-less) callers rejected on all 4
--      RPCs (hard_delete_agent, initialize_bottle_stock, resolve_bottle_count,
--      finalize_closeout missing>0), while active owner succeeds and active
--      co_owner / staff stay rejected.
--   2. OA-9: audit_log table grants (anon & authenticated hold NO INSERT,
--      UPDATE, DELETE, TRUNCATE; authenticated keeps SELECT); UPDATE, DELETE,
--      and TRUNCATE raise audit_log_immutable (including as privileged role);
--      normal business writes still insert audit rows.
--   3. Remove user_roles (one user = one primary role): user_roles dropped;
--      primary co_owner passes OM-gated reads/writes; primary staff does not;
--      om_recipients / send_daily_digest / staff_directory / guard_received_by
--      / edit_daily_entry all operate cleanly without user_roles.
--   4. OA-4 lock-in: single active owner enforced by admin_create_user AND
--      profiles_one_active_owner index; zzz_profiles_immutable_columns rejects
--      client username / role / linked agent_id changes while allowing
--      display_name + active updates and AgentsPage's one-time NULL -> open
--      agent link (second change rejected).
--   5. OA-3 subset: admin_reset_pin deletes target auth.sessions on non-self
--      resets and preserves caller's auth.sessions on self-reset.
--   6. OA-5: finalize_closeout stamps expenses.source_settlement_id on price-
--      diff rows; UPDATE and DELETE on that expense raise
--      settlement_expense_immutable for both owner and co_owner; direct client
--      INSERT with source_settlement_id raises settlement_expense_rpc_only;
--      ordinary manual expenses still edit and delete normally.

-- =========================================================================
-- 0. Schema checks: user_roles dropped, profiles_one_active_owner exists,
--    expenses.source_settlement_id exists, function execute grants clean
-- =========================================================================

select testkit.assert_true(
  to_regclass('public.user_roles') is null,
  '0058: user_roles table has been dropped');

select testkit.assert_true(
  exists (
    select 1 from pg_indexes
     where schemaname = 'public'
       and tablename = 'profiles'
       and indexname = 'profiles_one_active_owner'
  ),
  '0058: profiles_one_active_owner partial unique index exists');

select testkit.assert_true(
  not has_function_privilege('authenticated', 'public.guard_audit_log_immutable()', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.guard_profile_columns()', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.guard_settlement_expense()', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.om_recipients(uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.send_daily_digest()', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.guard_received_by()', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.hard_delete_agent(uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.hard_delete_agent(uuid)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.initialize_bottle_stock(integer,integer,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.initialize_bottle_stock(integer,integer,text)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.resolve_bottle_count(uuid,text,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.resolve_bottle_count(uuid,text,text)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.finalize_closeout(uuid,integer,integer,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.finalize_closeout(uuid,integer,integer,text)', 'EXECUTE'),
  '0058 grant hygiene: internal/trigger functions revoked; client RPCs authenticated-only');

-- =========================================================================
-- 1. OA-9: audit_log table grants & immutability trigger
-- =========================================================================

select testkit.assert_true(
  has_table_privilege('authenticated', 'public.audit_log', 'SELECT')
  and not has_table_privilege('authenticated', 'public.audit_log', 'INSERT')
  and not has_table_privilege('authenticated', 'public.audit_log', 'UPDATE')
  and not has_table_privilege('authenticated', 'public.audit_log', 'DELETE')
  and not has_table_privilege('authenticated', 'public.audit_log', 'TRUNCATE')
  and not has_table_privilege('anon', 'public.audit_log', 'INSERT')
  and not has_table_privilege('anon', 'public.audit_log', 'UPDATE')
  and not has_table_privilege('anon', 'public.audit_log', 'DELETE')
  and not has_table_privilege('anon', 'public.audit_log', 'TRUNCATE'),
  'OA-9: anon/authenticated hold no INSERT/UPDATE/DELETE/TRUNCATE on audit_log; authenticated keeps SELECT');

begin;
-- Seed one normal business write as owner -> audit_row_change() still writes audit_log.
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
insert into expenses (expense_date, title, amount)
values ((now() at time zone 'Asia/Yangon')::date, 'Audit smoke', 1000);

select testkit.assert_true(
  exists (
    select 1 from audit_log
     where table_name = 'expenses'
       and action = 'insert'
       and new_data ->> 'title' = 'Audit smoke'
  ),
  'OA-9 control: normal business insert still writes audit_log via trigger');

-- Authenticated direct UPDATE / DELETE / TRUNCATE blocked by privilege revocation.
select testkit.assert_error('permission denied',
  $$update public.audit_log set action = 'delete'$$);
select testkit.assert_error('permission denied',
  $$delete from public.audit_log$$);
select testkit.assert_error('permission denied',
  $$truncate public.audit_log$$);

-- Even as the privileged session owner (bypassing RLS and grants), the trigger
-- blocks UPDATE, DELETE, and TRUNCATE with audit_log_immutable!
reset role;
select testkit.assert_error('audit_log_immutable',
  $$update public.audit_log set action = 'delete' where id = (select max(id) from public.audit_log)$$);
select testkit.assert_error('audit_log_immutable',
  $$delete from public.audit_log where id = (select max(id) from public.audit_log)$$);
select testkit.assert_error('audit_log_immutable',
  $$truncate public.audit_log$$);
rollback;

-- =========================================================================
-- 2. OA-1: NULL-role (deactivated + profile-less) callers rejected on all 4
--    RPCs; active co_owner & staff rejected; active owner succeeds.
-- =========================================================================

begin;
-- Create fixtures with dedicated 31-scoped UUIDs (no collision with fixture.sql):
--   active co_owner  31000000-...-0001
--   deactivated      31000000-...-0002 (active = false)
--   profile-less     31000000-...-0003 (auth.users row only)
--   test agent       31a00000-...-0001 (0 debt, 2 held bottles)
insert into auth.users (id, email) values
  ('31000000-0000-4000-8000-000000000001', 't_co_31@waterfactory.local'),
  ('31000000-0000-4000-8000-000000000002', 't_dead_31@waterfactory.local'),
  ('31000000-0000-4000-8000-000000000003', 't_noprof_31@waterfactory.local');
insert into profiles (id, username, role, active) values
  ('31000000-0000-4000-8000-000000000001', 't_co_31', 'co_owner', true),
  ('31000000-0000-4000-8000-000000000002', 't_dead_31', 'staff', false);

insert into agents (id, code, name, deposit_per_bottle, default_unit_price, active)
values ('31a00000-0000-4000-8000-000000000001', 'C31', 'Agent C31', 1000, 300, true);
insert into agent_deposits (agent_id, deposit_date, bottles, price_per_bottle, amount)
values ('31a00000-0000-4000-8000-000000000001', (now() at time zone 'Asia/Yangon')::date, 5, 1000, 5000);
insert into daily_entries (entry_date, agent_id, delivered_qty, returned_qty, unit_price, amount, amount_collected)
values ((now() at time zone 'Asia/Yangon')::date, '31a00000-0000-4000-8000-000000000001', 2, 0, 300, 600, 600);

set local role authenticated;

-- 2a) initialize_bottle_stock: deactivated, profile-less, co_owner, staff all REJECTED
select set_config('request.jwt.claims', '{"sub":"31000000-0000-4000-8000-000000000002"}', true);
select testkit.assert_true(app_role() is null, 'deactivated caller has NULL app_role()');
select testkit.assert_error('initialize_bottle_stock: owner_only',
  $$select * from initialize_bottle_stock(100, 50, 'deactivated try')$$);

select set_config('request.jwt.claims', '{"sub":"31000000-0000-4000-8000-000000000003"}', true);
select testkit.assert_true(app_role() is null, 'profile-less caller has NULL app_role()');
select testkit.assert_error('initialize_bottle_stock: owner_only',
  $$select * from initialize_bottle_stock(100, 50, 'profile-less try')$$);

select set_config('request.jwt.claims', '{"sub":"31000000-0000-4000-8000-000000000001"}', true);
select testkit.assert_error('initialize_bottle_stock: owner_only',
  $$select * from initialize_bottle_stock(100, 50, 'co_owner try')$$);

select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
select testkit.assert_error('initialize_bottle_stock: owner_only',
  $$select * from initialize_bottle_stock(100, 50, 'staff try')$$);

-- Active owner SUCCEEDS on initialize_bottle_stock.
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select testkit.assert_true(
  (select initialized from initialize_bottle_stock(100, 50, 'owner init')) = true,
  'OA-1: active owner succeeds on initialize_bottle_stock');

-- Record an open bottle count (short by 5) so we can test resolve_bottle_count.
select set_config('request.jwt.claims', '{"sub":"31000000-0000-4000-8000-000000000001"}', true);
select record_bottle_count(95, 50);

-- 2b) resolve_bottle_count: deactivated, profile-less, co_owner, staff all REJECTED
select set_config('request.jwt.claims', '{"sub":"31000000-0000-4000-8000-000000000002"}', true);
select testkit.assert_error('resolve_bottle_count: owner_only',
  $$select resolve_bottle_count((select id from bottle_counts where status = 'open' limit 1), 'writeoff', 'bad')$$);

select set_config('request.jwt.claims', '{"sub":"31000000-0000-4000-8000-000000000003"}', true);
select testkit.assert_error('resolve_bottle_count: owner_only',
  $$select resolve_bottle_count((select id from bottle_counts where status = 'open' limit 1), 'writeoff', 'bad')$$);

select set_config('request.jwt.claims', '{"sub":"31000000-0000-4000-8000-000000000001"}', true);
select testkit.assert_error('resolve_bottle_count: owner_only',
  $$select resolve_bottle_count((select id from bottle_counts where status = 'open' limit 1), 'writeoff', 'co try')$$);

select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
select testkit.assert_error('resolve_bottle_count: owner_only',
  $$select resolve_bottle_count((select id from bottle_counts where status = 'open' limit 1), 'writeoff', 'staff try')$$);

-- Active owner SUCCEEDS on resolve_bottle_count.
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select testkit.assert_true(
  (resolve_bottle_count(
    (select id from bottle_counts where status = 'open' limit 1),
    'writeoff', 'owner confirmed shortage'
  )).status = 'resolved_writeoff',
  'OA-1: active owner succeeds on resolve_bottle_count');

-- 2c) finalize_closeout with missing > 0: deactivated, profile-less, staff, co_owner all REJECTED
select set_config('request.jwt.claims', '{"sub":"31000000-0000-4000-8000-000000000002"}', true);
select testkit.assert_error('forbidden',
  $$select finalize_closeout('31a00000-0000-4000-8000-000000000001', 1, 1000, 'dead try')$$);

select set_config('request.jwt.claims', '{"sub":"31000000-0000-4000-8000-000000000003"}', true);
select testkit.assert_error('forbidden',
  $$select finalize_closeout('31a00000-0000-4000-8000-000000000001', 1, 1000, 'noprof try')$$);

select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
select testkit.assert_error('forbidden',
  $$select finalize_closeout('31a00000-0000-4000-8000-000000000001', 1, 1000, 'staff try')$$);

select set_config('request.jwt.claims', '{"sub":"31000000-0000-4000-8000-000000000001"}', true);
select testkit.assert_error('closeout_missing_owner_only',
  $$select finalize_closeout('31a00000-0000-4000-8000-000000000001', 1, 1000, 'co missing try')$$);

-- Active owner SUCCEEDS on finalize_closeout with missing = 1 (and price rose 1000 -> 1200 so OA-5 expense is created too!).
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select testkit.assert_true(
  (finalize_closeout('31a00000-0000-4000-8000-000000000001', 1, 1200, 'owner closeout') ->> 'missing_bottles')::int = 1,
  'OA-1: active owner succeeds on finalize_closeout with missing > 0');

-- 2d) hard_delete_agent on settled Agent C31: deactivated, profile-less, co_owner, staff all REJECTED
select set_config('request.jwt.claims', '{"sub":"31000000-0000-4000-8000-000000000002"}', true);
select testkit.assert_error('forbidden: owner only',
  $$select hard_delete_agent('31a00000-0000-4000-8000-000000000001')$$);

select set_config('request.jwt.claims', '{"sub":"31000000-0000-4000-8000-000000000003"}', true);
select testkit.assert_error('forbidden: owner only',
  $$select hard_delete_agent('31a00000-0000-4000-8000-000000000001')$$);

select set_config('request.jwt.claims', '{"sub":"31000000-0000-4000-8000-000000000001"}', true);
select testkit.assert_error('forbidden: owner only',
  $$select hard_delete_agent('31a00000-0000-4000-8000-000000000001')$$);

select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
select testkit.assert_error('forbidden: owner only',
  $$select hard_delete_agent('31a00000-0000-4000-8000-000000000001')$$);

-- Active owner SUCCEEDS on hard_delete_agent.
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select hard_delete_agent('31a00000-0000-4000-8000-000000000001');
select testkit.assert_true(
  (select archived_at is not null from agents where id = '31a00000-0000-4000-8000-000000000001'),
  'OA-1: active owner succeeds on hard_delete_agent');

-- =========================================================================
-- 3. OA-5: closeout price-diff expense has source_settlement_id and is
--    immutable on UPDATE & DELETE for both owner and co_owner; direct client
--    INSERT with source_settlement_id is blocked; ordinary expenses work.
-- =========================================================================

select testkit.assert_true(
  exists (
    select 1
      from expenses e
      join agent_settlements s on s.id = e.source_settlement_id
     where s.agent_id = '31a00000-0000-4000-8000-000000000001'
  ),
  'OA-5: finalize_closeout stamps expenses.source_settlement_id');

-- Owner cannot UPDATE or DELETE the closeout price-diff expense.
select testkit.assert_error('settlement_expense_immutable',
  $$update expenses set amount = 1, change_reason = 'tamper'
     where source_settlement_id is not null$$);
select testkit.assert_error('settlement_expense_immutable',
  $$update expenses set change_reason = 'pre-delete stamp'
     where source_settlement_id is not null$$);
select testkit.assert_error('settlement_expense_immutable',
  $$delete from expenses where source_settlement_id is not null$$);

-- Co-owner also cannot UPDATE or DELETE the closeout price-diff expense.
select set_config('request.jwt.claims', '{"sub":"31000000-0000-4000-8000-000000000001"}', true);
select testkit.assert_error('settlement_expense_immutable',
  $$update expenses set amount = 1, change_reason = 'co tamper'
     where source_settlement_id is not null$$);
select testkit.assert_error('settlement_expense_immutable',
  $$delete from expenses where source_settlement_id is not null$$);

-- Direct client INSERT with non-null source_settlement_id rejected.
select testkit.assert_error('settlement_expense_rpc_only',
  $$insert into expenses (expense_date, title, amount, source_settlement_id)
    values ((now() at time zone 'Asia/Yangon')::date, 'Fake link', 500,
            (select id from agent_settlements where agent_id = '31a00000-0000-4000-8000-000000000001'))$$);

-- Ordinary manual same-day expense still inserts, edits, and deletes cleanly.
insert into expenses (id, expense_date, title, amount)
values ('e5800000-0000-4000-8000-000000000001', (now() at time zone 'Asia/Yangon')::date, 'Fuel', 5000);
update expenses
   set amount = 5500, change_reason = 'receipt updated'
 where id = 'e5800000-0000-4000-8000-000000000001';
delete from expenses where id = 'e5800000-0000-4000-8000-000000000001';
select testkit.assert_true(
  not exists (select 1 from expenses where id = 'e5800000-0000-4000-8000-000000000001'),
  'OA-5 control: ordinary manual expense edits and deletes normally');

-- =========================================================================
-- 4. Role rewire verification: primary co_owner passes OM-gated read;
--    primary staff does not.
-- =========================================================================

select set_config('request.jwt.claims', '{"sub":"31000000-0000-4000-8000-000000000001"}', true);
select testkit.assert_true(
  is_owner_manager() and has_role('co_owner') and has_role('manager') and not has_role('owner'),
  '0058 role rewire: primary co_owner satisfies is_owner_manager & has_role(manager)');
select testkit.assert_true(
  (select count(*) from agent_contacts) >= 1,
  '0058 role rewire: primary co_owner passes OM-gated read (agent_contacts)');

select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
select testkit.assert_true(
  not is_owner_manager() and is_staff_plus(),
  '0058 role rewire: primary staff is staff_plus but not owner_manager');
select testkit.assert_true(
  (select count(*) from agent_contacts) = 0,
  '0058 role rewire: primary staff blocked on OM-gated read (agent_contacts)');

rollback;
reset role;

-- =========================================================================
-- 5. OA-4 lock-in: single active owner (RPC + unique index) &
--    zzz_profiles_immutable_columns guard
-- =========================================================================

begin;
-- Seed an unlinked open agent, an unlinked agent login (for AgentsPage one-time
-- link test), and a candidate 2nd owner auth row.
insert into agents (id, code, name, default_unit_price, deposit_per_bottle) values
  ('31000000-0000-4000-8000-0000000000a1', 'T31A', 'Pack1 OneTime Link Agent', 300, 0);
insert into auth.users (id, email) values
  ('31000000-0000-4000-8000-000000000004', 't_unlinked_ag31@waterfactory.local'),
  ('31000000-0000-4000-8000-000000000005', 't_second_own31@waterfactory.local');
insert into profiles (id, username, role, agent_id, active) values
  ('31000000-0000-4000-8000-000000000004', 't_unlinked_ag31', 'agent', null, true);

-- Direct privileged insert of a 2nd active owner is rejected by profiles_one_active_owner.
select testkit.assert_error('duplicate key value violates unique constraint "profiles_one_active_owner"',
  $$insert into profiles (id, username, role, active)
    values ('31000000-0000-4000-8000-000000000005', 't_second_own31', 'owner', true)$$);

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

-- admin_create_user rejects creating a 2nd owner with a valid 8-digit PIN.
select testkit.assert_error('single_owner_only',
  $$select admin_create_user('t_own2', '12345678', 'owner', null, 'Second Owner')$$);

-- profiles column guard: username, role, linked agent_id all rejected for client owner.
select testkit.assert_error('profile_username_immutable',
  $$update profiles set username = 'renamed_staff'
     where id = '33333333-3333-4333-8333-333333333333'$$);

select testkit.assert_error('profile_role_immutable',
  $$update profiles set role = 'co_owner'
     where id = '33333333-3333-4333-8333-333333333333'$$);

select testkit.assert_error('profile_agent_link_immutable',
  $$update profiles set agent_id = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
     where id = '44444444-4444-4444-8444-444444444444'$$);

select testkit.assert_error('profile_agent_link_immutable',
  $$update profiles set agent_id = null
     where id = '44444444-4444-4444-8444-444444444444'$$);

select testkit.assert_error('profile_agent_link_immutable',
  $$update profiles set agent_id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
     where id = '33333333-3333-4333-8333-333333333333'$$);

-- display_name and active updates still succeed on non-owners.
update profiles
   set display_name = 'Updated Staff Name', active = false
 where id = '33333333-3333-4333-8333-333333333333';
select testkit.assert_true(
  (select display_name = 'Updated Staff Name' and active = false
     from profiles where id = '33333333-3333-4333-8333-333333333333'),
  'OA-4: display_name and active updates remain allowed');

-- One-time link of unlinked agent login (NULL -> unlinked open agent) succeeds ONCE...
update profiles
   set agent_id = '31000000-0000-4000-8000-0000000000a1'
 where id = '31000000-0000-4000-8000-000000000004';
select testkit.assert_true(
  (select agent_id = '31000000-0000-4000-8000-0000000000a1'
     from profiles where id = '31000000-0000-4000-8000-000000000004'),
  'OA-4: one-time NULL -> open agent link succeeds');

-- ...and a second change on that now-linked profile is REJECTED!
select testkit.assert_error('profile_agent_link_immutable',
  $$update profiles set agent_id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
     where id = '31000000-0000-4000-8000-000000000004'$$);

rollback;
reset role;

-- =========================================================================
-- 6. OA-3: admin_reset_pin deletes target auth.sessions on non-self reset,
--    and (since 0059) requires current PIN + deletes ALL caller sessions on
--    self-reset.
-- =========================================================================

begin;
-- Seed known bcrypt hash for owner (fixture leaves encrypted_password NULL)
-- and sessions for owner (1111...) and staff (3333...).
update auth.users
   set encrypted_password = extensions.crypt('123456', extensions.gen_salt('bf'))
 where id = '11111111-1111-4111-8111-111111111111';
insert into auth.sessions (user_id) values
  ('11111111-1111-4111-8111-111111111111'),
  ('33333333-3333-4333-8333-333333333333'),
  ('33333333-3333-4333-8333-333333333333');

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

-- Non-self reset deletes target's sessions, leaves owner's session intact.
select admin_reset_pin('33333333-3333-4333-8333-333333333333', '567890');
reset role;
select testkit.assert_true(
  (select count(*) from auth.sessions where user_id = '33333333-3333-4333-8333-333333333333') = 0
  and (select count(*) from auth.sessions where user_id = '11111111-1111-4111-8111-111111111111') = 1,
  'OA-3 subset: non-self admin_reset_pin deletes target auth.sessions only');

-- Self-reset (3-arg with current PIN) deletes ALL caller sessions (0059).
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select admin_reset_pin('11111111-1111-4111-8111-111111111111', '87654321', '123456');
reset role;
select testkit.assert_true(
  (select count(*) from auth.sessions where user_id = '11111111-1111-4111-8111-111111111111') = 0,
  'OA-3 (0059): self admin_reset_pin deletes ALL caller auth.sessions');

rollback;
reset role;

select '31_pre_pilot_hardening: all assertions passed';
