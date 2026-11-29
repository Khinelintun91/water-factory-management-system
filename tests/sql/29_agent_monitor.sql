-- 29_agent_monitor.sql — Migration 0056: Agent Monitor v1 (public.agent_bottle_monitor).
--
-- Verifies all 8 required scenarios with dates strictly relative to Yangon today:
--   1. Honest stable agent → GREEN (eff_pct = 100, 4 weeks jsonb)
--   2. Collapsed heavy leaker (held high, D_28 < 100) → RED via S_float (not gated off)
--   3. Quiet holder >= 3*gap_base → RED via S_quiet
--   4. Agent with only S_quiet active and S_quiet = 100 → GREY, never GREEN
--   5. New agent < 4 clean buckets:
--        (a) raw float ~34 (25..54) → capped YELLOW (eff_pct = 55)
--        (b) raw float < 25 at T and T-7 → RED collapse override
--   6. Fast-drain agent (H_floor(T) <= 0.90*H_floor(T-14) AND R_14 > D_14) → S_float = 100
--   7. Role gate: staff & agent raise not_authorized; owner & manager succeed
--   8. Canonical parity: held inside RPC equals public.agent_held() with entries +
--      destroying damage charge + agent_loss_waived fleet event, plus zero-entry GREY,
--      paused_holding footer, and closed agent exclusion.

begin;

-- Setup fixture agents & histories as postgres (triggers still fire normally;
-- deposit_per_bottle = 0 on synthetic agents where needed to test free held levels).
do $$
declare
  v_today date := (now() at time zone 'Asia/Yangon')::date;
  v_a1 uuid := '10000001-0000-4000-8000-000000000001'; -- 1. honest stable
  v_a2 uuid := '10000002-0000-4000-8000-000000000002'; -- 2. collapsed heavy leaker
  v_a3 uuid := '10000003-0000-4000-8000-000000000003'; -- 3. quiet holder
  v_a4 uuid := '10000004-0000-4000-8000-000000000004'; -- 4. quiet-only (S_quiet=100 -> GREY)
  v_a5a uuid := '10000005-0000-4000-8000-00000000005a'; -- 5a. new <4 buckets, raw ~34 -> YELLOW 55
  v_a5b uuid := '10000005-0000-4000-8000-00000000005b'; -- 5b. new <4 buckets, raw <25 twice -> RED
  v_a6 uuid := '10000006-0000-4000-8000-000000000006'; -- 6. fast-drain -> S_float 100
  v_a8 uuid := '10000008-0000-4000-8000-000000000008'; -- 8. canonical H(a,T) = agent_held()
  v_a0 uuid := '10000009-0000-4000-8000-000000000009'; -- zero-entry active agent -> GREY
  v_ap uuid := '10000010-0000-4000-8000-000000000010'; -- paused agent holding > 0 -> footer
  v_ac uuid := '10000011-0000-4000-8000-000000000011'; -- closed agent -> excluded
  v_dmg_item uuid := '10000099-0000-4000-8000-000000000099';
  v_off integer;
begin
  -- Act as owner so guard_insert_today() permits backdated historical fixture entries.
  perform set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

  -- Ensure bottle stock is initialized so agent_damage_loss / agent_loss_waived fleet triggers pass.
  if not exists (select 1 from public.fleet_events where kind = 'opening') then
    perform set_config('wf.fleet_internal_write', 'initialize_bottle_stock', true);
    insert into public.fleet_events (kind, qty, reason, event_date)
    values ('opening', 10000, 'test opening', v_today);
  end if;

  insert into public.agents (id, code, name, deposit_per_bottle, default_unit_price, active, closed_at)
  values
    (v_a1,  'M01', 'Monitor Honest',        0, 1000, true,  null),
    (v_a2,  'M02', 'Monitor Collapsed',     0, 1000, true,  null),
    (v_a3,  'M03', 'Monitor Quiet',         0, 1000, true,  null),
    (v_a4,  'M04', 'Monitor QuietOnly',     0, 1000, true,  null),
    (v_a5a, 'M05', 'Monitor NewCapped',     0, 1000, true,  null),
    (v_a5b, 'M06', 'Monitor NewCollapse',   0, 1000, true,  null),
    (v_a6,  'M07', 'Monitor FastDrain',     0, 1000, true,  null),
    (v_a8,  'M08', 'Monitor CanonicalHeld', 0, 1000, true,  null),
    (v_a0,  'M09', 'Monitor ZeroEntries',   0, 1000, true,  null),
    (v_ap,  'M10', 'Monitor Paused',        0, 1000, false, null),
    (v_ac,  'M11', 'Monitor Closed',        0, 1000, false, now());

  -- Deposits for capacity_pct test (M01: 200/200 = 1.0, M08: 60/100 = 0.6)
  insert into public.agent_deposits (agent_id, bottles, price_per_bottle, amount, deposit_date)
  values
    (v_a1, 200, 10000, 2000000, v_today),
    (v_a8, 100, 10000, 1000000, v_today);

  -- 1) Honest stable agent: opening 200/0 at T-160, then 70/70 every 2 days through T
  insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
  values (v_a1, v_today - 160, 200, 0, 200000);
  for v_off in reverse 158..0 by 2 loop
    insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
    values (v_a1, v_today - v_off, 70, 70, 70000);
  end loop;

  -- 2) Collapsed heavy leaker: clean 200 held @ 35/day through T-36 (4 clean buckets),
  --    leak +150 at T-34 (held=350), then tiny top-ups 10/10 at T-12, T-6, T (D_28=30 < 100)
  insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
  values (v_a2, v_today - 160, 200, 0, 200000);
  for v_off in reverse 158..36 by 2 loop
    insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
    values (v_a2, v_today - v_off, 70, 70, 70000);
  end loop;
  insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
  values
    (v_a2, v_today - 34, 150,  0, 150000),
    (v_a2, v_today - 12,  10, 10,  10000),
    (v_a2, v_today -  6,  10, 10,  10000),
    (v_a2, v_today,       10, 10,  10000);

  -- 3) Quiet holder: active from T-50, regular returns every 2 days T-36..T-20, then 20d silence
  insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
  values (v_a3, v_today - 50, 100, 0, 100000);
  for v_off in reverse 36..20 by 2 loop
    insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
    values (v_a3, v_today - v_off, 20, 20, 20000);
  end loop;

  -- 4) Quiet-only agent (age=25, only S_quiet active and S_quiet=100 -> must be GREY, never GREEN)
  insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
  values
    (v_a4, v_today - 25, 50,  0, 50000),
    (v_a4, v_today -  1, 10, 10, 10000);

  -- 5a) New agent (<4 clean buckets = 3): first_entry T-122, buckets end -81, -53, -25.
  --     Clean 100 held @ 35/day through -26, then +450 leak at -24 (held=550), then 70/70 through T.
  --     Raw S_float ~34 at T, T-7, T-14 -> B2 caps to YELLOW 55.
  insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
  values (v_a5a, v_today - 122, 100, 0, 100000);
  for v_off in reverse 120..26 by 2 loop
    insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
    values (v_a5a, v_today - v_off, 70, 70, 70000);
  end loop;
  insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
  values (v_a5a, v_today - 24, 450, 0, 450000);
  for v_off in reverse 22..0 by 2 loop
    insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
    values (v_a5a, v_today - v_off, 70, 70, 70000);
  end loop;

  -- 5b) New agent (<4 clean buckets = 3) with collapse override: raw S_float < 25 at T and T-7 -> RED.
  insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
  values (v_a5b, v_today - 122, 100, 0, 100000);
  for v_off in reverse 120..26 by 2 loop
    insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
    values (v_a5b, v_today - v_off, 70, 70, 70000);
  end loop;
  insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
  values
    (v_a5b, v_today - 24, 450,  0, 450000),
    (v_a5b, v_today - 12,  10, 10,  10000),
    (v_a5b, v_today -  6,  10, 10,  10000),
    (v_a5b, v_today,       10, 10,  10000);

  -- 6) Fast-drain agent: 4 clean buckets @ H=100, spike to H=500 at T-28, then fast drain
  --    to H=400 at T-10 (400 <= 0.90*500 AND R_14 > D_14) -> C1 sets S_float = 100.
  insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
  values (v_a6, v_today - 160, 100, 0, 100000);
  for v_off in reverse 158..30 by 2 loop
    insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
    values (v_a6, v_today - v_off, 70, 70, 70000);
  end loop;
  insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
  values
    (v_a6, v_today - 28, 400,   0, 400000),
    (v_a6, v_today - 10,  20, 120,  20000),
    (v_a6, v_today -  6,  20,  20,  20000),
    (v_a6, v_today,       20,  20,  20000);

  -- 8) Canonical held parity: 100 delivered - 25 returned - 10 destroyed damage - 5 waived = 60
  insert into public.damage_items (id, name, unit_price, active, destroys_bottle)
  values (v_dmg_item, 'Monitor Broken Bottle', 5000, true, true);
  insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
  values (v_a8, v_today - 20, 100, 25, 100000);
  insert into public.agent_damage_charges (agent_id, item_id, qty, charge_date, note)
  values (v_a8, v_dmg_item, 10, v_today, 'broken bottles');
  insert into public.fleet_events (kind, qty, agent_id, reason, event_date)
  values ('agent_loss_waived', -5, v_a8, 'waived 5 bottles', v_today);

  -- Paused agent holding 45 bottles (insert entry while active, then pause)
  update public.agents set active = true where id = v_ap;
  insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
  values (v_ap, v_today - 10, 45, 0, 45000);
  update public.agents set active = false where id = v_ap;
end $$;

-- =========================================================================
-- 7. Role gate: staff & agent rejected with not_authorized; manager & owner allowed
-- =========================================================================
set local role authenticated;

-- Staff blocked
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
select testkit.assert_error('not_authorized',
  $$select * from public.agent_bottle_monitor()$$);

-- Agent blocked
select set_config('request.jwt.claims', '{"sub":"44444444-4444-4444-8444-444444444444"}', true);
select testkit.assert_error('not_authorized',
  $$select * from public.agent_bottle_monitor()$$);

-- Manager allowed
select set_config('request.jwt.claims', '{"sub":"22222222-2222-4222-8222-222222222222"}', true);
select testkit.assert_true(
  (select count(*) >= 9 from public.agent_bottle_monitor()),
  '7a: manager can call agent_bottle_monitor()');

-- Owner assertions on all scenarios
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

-- 1) Honest stable agent → GREEN 100, capacity_pct = 1.0, 4 weeks jsonb
select testkit.assert_true(
  (select colour = 'GREEN'
      and eff_pct = 100
      and s_drift = 100
      and s_float = 100
      and s_quiet = 100
      and held = 200
      and dep_bottles = 200
      and capacity_pct = 1.0000
      and clean_buckets >= 4
      and jsonb_array_length(weeks) = 4
     from public.agent_bottle_monitor()
    where agent_id = '10000001-0000-4000-8000-000000000001'),
  '1: honest stable agent is GREEN 100 with 4 weeks jsonb and capacity_pct = 1.0');

-- 2) Collapsed heavy leaker (D_28 = 30 < 100, held = 350) → RED via S_float (NOT gated off!)
select testkit.assert_true(
  (select colour = 'RED'
      and d_28 = 30
      and s_drift is null
      and s_float is not null
      and s_float < 10
      and s_quiet = 100
      and eff_pct = s_float
      and driver like 'ကပ်ကျန်ဗူး%'
     from public.agent_bottle_monitor()
    where agent_id = '10000002-0000-4000-8000-000000000002'),
  '2: collapsed heavy leaker (D_28 < 100) stays RED via S_float and never escapes to GREEN');

-- 3) Quiet holder (>= 3*gap_base = 15d; days_quiet = 20) → RED via S_quiet = 40
select testkit.assert_true(
  (select colour = 'RED'
      and s_quiet = 40
      and eff_pct = 40
      and days_quiet = 20
      and driver = 'ဗူးခွံ ပြန်မအပ်တာ 20 ရက်'
     from public.agent_bottle_monitor()
    where agent_id = '10000003-0000-4000-8000-000000000003'),
  '3: quiet holder (>= 3*gap_base) is RED 40 via S_quiet');

-- 4) Quiet-only agent with S_quiet = 100 → GREY, NEVER GREEN
select testkit.assert_true(
  (select colour = 'GREY'
      and eff_pct is null
      and s_drift is null
      and s_float is null
      and s_quiet = 100
      and driver = 'စုဆောင်းနေဆဲ'
     from public.agent_bottle_monitor()
    where agent_id = '10000004-0000-4000-8000-000000000004'),
  '4: agent with only S_quiet=100 active is GREY (eff_pct NULL), never GREEN');

-- 5a) New agent < 4 clean buckets with raw float ~34 → B2 caps to YELLOW 55
select testkit.assert_true(
  (select clean_buckets = 3
      and s_float >= 25
      and s_float < 55
      and eff_pct = 55
      and colour = 'YELLOW'
     from public.agent_bottle_monitor()
    where agent_id = '10000005-0000-4000-8000-00000000005a'),
  '5a: new agent (<4 clean buckets) with raw float ~34 is capped to YELLOW 55');

-- 5b) New agent < 4 clean buckets with raw float < 25 at T and T-7 → RED collapse override
select testkit.assert_true(
  (select clean_buckets = 3
      and s_float < 25
      and eff_pct = s_float
      and colour = 'RED'
     from public.agent_bottle_monitor()
    where agent_id = '10000005-0000-4000-8000-00000000005b'),
  '5b: new agent (<4 clean buckets) with raw float < 25 twice triggers RED collapse override');

-- 6) Fast-drain agent → C1 sets S_float = 100, GREEN, driver 'ဗူးခွံ ပြန်ဝင်နေဆဲ'
select testkit.assert_true(
  (select s_float = 100
      and colour = 'GREEN'
      and eff_pct = 100
      and driver = 'ဗူးခွံ ပြန်ဝင်နေဆဲ'
     from public.agent_bottle_monitor()
    where agent_id = '10000006-0000-4000-8000-000000000006'),
  '6: fast-drain agent (H_floor <= 0.90*H_floor(T-14) and R_14 > D_14) scores S_float = 100');

-- 8) Canonical held parity: RPC held = public.agent_held() = 60 (100 - 25 - 10 dmg - 5 waived)
select testkit.assert_true(
  (select m.held = 60
      and m.held = public.agent_held(m.agent_id)
      and m.dep_bottles = 100
      and m.capacity_pct = 0.6000
      and m.total_delivered = 100
      and m.total_returned = 25
     from public.agent_bottle_monitor() m
    where m.agent_id = '10000008-0000-4000-8000-000000000008'),
  '8: held inside RPC equals canonical public.agent_held() with damage + waiver deductions');

-- Extra invariants: zero-entry GREY, paused agent in paused_holding only, closed agent excluded
select testkit.assert_true(
  (select colour = 'GREY'
      and eff_pct is null
      and first_entry_date is null
      and age_days is null
      and held = 0
      and total_delivered = 0
      and total_returned = 0
     from public.agent_bottle_monitor()
    where agent_id = '10000009-0000-4000-8000-000000000009'),
  '9a: zero-entry active agent appears as GREY factual card');

select testkit.assert_true(
  not exists (
    select 1 from public.agent_bottle_monitor()
     where agent_id in (
       '10000010-0000-4000-8000-000000000010',
       '10000011-0000-4000-8000-000000000011'
     )
  ),
  '9b: paused and closed agents are excluded from main monitor rows');

select testkit.assert_true(
  (select exists (
     select 1
       from jsonb_array_elements(m.paused_holding) elem
      where elem->>'id' = '10000010-0000-4000-8000-000000000010'
        and (elem->>'held')::int = 45
        and elem->>'code' = 'M10'
   )
   and not exists (
     select 1
       from jsonb_array_elements(m.paused_holding) elem
      where elem->>'id' = '10000011-0000-4000-8000-000000000011'
   )
   from public.agent_bottle_monitor() m
   limit 1),
  '9c: paused_holding jsonb contains paused agent holding 45 bottles and excludes closed agent');

rollback;
reset role;

do $$ begin raise notice '29_agent_monitor: all assertions passed'; end $$;
