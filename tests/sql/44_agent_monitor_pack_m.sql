-- 44_agent_monitor_pack_m.sql — Migration 0071: Fix Pack M (Agent Monitor hardening).
--
-- Verifies:
--   1. M1: All 4 internal monitor helpers have search_path=public, remain IMMUTABLE,
--          and have EXECUTE revoked from public, anon, authenticated.
--   2. M2: agent_monitor_paused_holding() ACLs (authenticated=true, public/anon=false,
--          SECURITY DEFINER, search_path=public) and role gate (staff & agent raise
--          not_authorized 42501; manager & owner succeed).
--   3. M2: When ALL agents are paused (0 active agents), agent_bottle_monitor() returns
--          0 rows while agent_monitor_paused_holding() still returns paused unclosed
--          holders with held > 0 ordered by held DESC, name ASC, excluding closed agents
--          and paused agents with held <= 0.
--   4. Canonical parity: held from agent_monitor_paused_holding() equals agent_held().

begin;

-- =========================================================================
-- 1. M1: Helper function search_path, volatility, and revoked ACLs
-- =========================================================================
select testkit.assert_true(
  (select count(*) = 4
     from pg_proc p
     join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname in (
        '_monitor_point_idx',
        '_monitor_inputs_at',
        '_monitor_quiet_at',
        '_monitor_silence_at'
      )
      and p.provolatile = 'i'
      and p.proconfig = array['search_path=public']
      and not has_function_privilege('public', p.oid, 'EXECUTE')
      and not has_function_privilege('anon', p.oid, 'EXECUTE')
      and not has_function_privilege('authenticated', p.oid, 'EXECUTE')),
  '1: all 4 _monitor_* helpers have search_path=public, IMMUTABLE, and revoked ACLs');

-- =========================================================================
-- 2. M2: agent_monitor_paused_holding() metadata & ACLs
-- =========================================================================
select testkit.assert_true(
  (select p.prosecdef = true
      and p.provolatile = 's'
      and p.proconfig = array['search_path=public']
      and not has_function_privilege('public', p.oid, 'EXECUTE')
      and not has_function_privilege('anon', p.oid, 'EXECUTE')
      and has_function_privilege('authenticated', p.oid, 'EXECUTE')
     from pg_proc p
     join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = 'agent_monitor_paused_holding'),
  '2: agent_monitor_paused_holding() is STABLE SECURITY DEFINER search_path=public with authenticated-only ACL');

-- =========================================================================
-- 3. Fixture setup: pause ALL existing agents, seed 2 paused holders,
--    1 paused zero-held agent, and 1 closed agent
-- =========================================================================
do $$
declare
  v_today date := (now() at time zone 'Asia/Yangon')::date;
  v_p1 uuid := '44000001-0000-4000-8000-000000000001'; -- paused, held = 80
  v_p2 uuid := '44000002-0000-4000-8000-000000000002'; -- paused, held = 30
  v_p0 uuid := '44000003-0000-4000-8000-000000000003'; -- paused, held = 0 (excluded)
  v_cl uuid := '44000004-0000-4000-8000-000000000004'; -- closed (excluded)
begin
  perform set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

  -- Pause all fixture active agents so 0 active unclosed agents remain
  update public.agents set active = false where closed_at is null;

  insert into public.agents (id, code, name, deposit_per_bottle, default_unit_price, active, closed_at)
  values
    (v_p1, 'PM1', 'PackM Paused High', 0, 1000, true,  null),
    (v_p2, 'PM2', 'PackM Paused Low',  0, 1000, true,  null),
    (v_p0, 'PM0', 'PackM Paused Zero', 0, 1000, true,  null),
    (v_cl, 'PMC', 'PackM Closed',      0, 1000, false, now());

  insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
  values
    (v_p1, v_today - 5, 80,  0, 80000),
    (v_p2, v_today - 5, 30,  0, 30000),
    (v_p0, v_today - 5, 25, 25, 25000);

  update public.agents set active = false where id in (v_p1, v_p2, v_p0);
end $$;

set local role authenticated;

-- 2b) Role gate: staff & agent rejected with not_authorized
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
select testkit.assert_error('not_authorized',
  $$select * from public.agent_monitor_paused_holding()$$);

select set_config('request.jwt.claims', '{"sub":"44444444-4444-4444-8444-444444444444"}', true);
select testkit.assert_error('not_authorized',
  $$select * from public.agent_monitor_paused_holding()$$);

-- Manager allowed
select set_config('request.jwt.claims', '{"sub":"22222222-2222-4222-8222-222222222222"}', true);
select testkit.assert_true(
  (select count(*) >= 2 from public.agent_monitor_paused_holding()),
  '2b: manager can call agent_monitor_paused_holding()');

-- Owner assertions
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

-- 3a) Main monitor returns 0 rows when 0 active agents exist
select testkit.assert_true(
  (select count(*) = 0 from public.agent_bottle_monitor()),
  '3a: agent_bottle_monitor() returns 0 rows when all agents are paused');

-- 3b) Companion RPC still returns paused holders (> 0), excludes zero-held and closed
select testkit.assert_true(
  (select exists (
     select 1 from public.agent_monitor_paused_holding()
      where id = '44000001-0000-4000-8000-000000000001'
        and code = 'PM1'
        and held = 80
        and held = public.agent_held(id)
   )
   and exists (
     select 1 from public.agent_monitor_paused_holding()
      where id = '44000002-0000-4000-8000-000000000002'
        and code = 'PM2'
        and held = 30
        and held = public.agent_held(id)
   )
   and not exists (
     select 1 from public.agent_monitor_paused_holding()
      where id in (
        '44000003-0000-4000-8000-000000000003',
        '44000004-0000-4000-8000-000000000004'
      )
   )),
  '3b: agent_monitor_paused_holding() returns paused >0 holders with canonical parity and excludes zero/closed');

-- 3c) Ordering: held DESC, name ASC (PM1 80 before PM2 30)
select testkit.assert_true(
  (select (
     select array_agg(id order by rn)
       from (
         select id, row_number() over () as rn
           from public.agent_monitor_paused_holding()
          where id in (
            '44000001-0000-4000-8000-000000000001',
            '44000002-0000-4000-8000-000000000002'
          )
       ) t
   ) = array[
     '44000001-0000-4000-8000-000000000001'::uuid,
     '44000002-0000-4000-8000-000000000002'::uuid
   ]),
  '3c: agent_monitor_paused_holding() orders by held DESC, name ASC');

rollback;
reset role;

do $$ begin raise notice '44_agent_monitor_pack_m: all assertions passed'; end $$;
