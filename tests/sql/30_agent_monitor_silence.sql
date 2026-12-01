-- 30_agent_monitor_silence.sql — Migration 0057: Agent Monitor v1.1 Silence Alert.
--
-- Covers:
--   1. Daily-route agent (del_gap_28 = 1): silent 3 op days -> NONE, 4 op days -> WATCH, 7 op days -> URGENT
--   2. Bottle-only return (delivered = 0, returned > 0) resets op_days_silent -> NONE
--   3. Agent with held = 19 (< 20), silent 10 op days -> NONE
--   4. Paused agent (active = false, held = 50), silent 10 op days -> footer only, not main list
--   5. Rainy-season pauser archetype (returned all 165 bottles, held = 0), silent 12 op days -> NONE
--   6. Every-3-days route (del_gap_28 = 3): 8 -> NONE, 9 -> WATCH, 14 -> WATCH, 15 -> URGENT
--   7. Fallback (< 2 deliveries in trailing 28d -> del_gap_28 = 2.0): 5 -> NONE, 6 -> WATCH, 10 -> URGENT
--   8. Thingyan-style 7-calendar-day factory shutdown (0 operating days for ANY agent) -> op_days_silent = 0, NONE
--   9. Role gate: staff & agent raise not_authorized; owner & manager succeed
--  10. v1 BottleHealth% untouched: honest stable agent silent 7 op days keeps GREEN 100 while silence_level = URGENT

-- =========================================================================
-- Block A: Operating-day thresholds, bottle-only reset, held<20, paused,
--          pauser, del_gap_28=3, fallback=2.0, role gate, and v1 parity.
-- =========================================================================
begin;

do $$
declare
  v_today date := (now() at time zone 'Asia/Yangon')::date;
  -- Factory pacemaker agent: delivers every single day v_today-40..v_today
  -- so every calendar day in the last 40 days is a factory operating day.
  v_pace uuid := '20000000-0000-4000-8000-000000000000';
  v_d3   uuid := '20000001-0000-4000-8000-000000000001'; -- daily, silent 3 op days -> NONE
  v_d4   uuid := '20000002-0000-4000-8000-000000000002'; -- daily, silent 4 op days -> WATCH
  v_d7   uuid := '20000003-0000-4000-8000-000000000003'; -- daily, silent 7 op days -> URGENT (also v1 GREEN 100 check)
  v_bo   uuid := '20000004-0000-4000-8000-000000000004'; -- daily + bottle-only return on T-1 -> NONE
  v_h19  uuid := '20000005-0000-4000-8000-000000000005'; -- held=19, silent 10 op days -> NONE
  v_pau  uuid := '20000006-0000-4000-8000-000000000006'; -- paused, held=50, silent 10 op days -> footer only
  v_rnp  uuid := '20000007-0000-4000-8000-000000000007'; -- rainy pauser (165 returned, held=0), silent 12 -> NONE
  v_g3_8  uuid := '20000008-0000-4000-8000-000000000008'; -- gap=3, silent 8 -> NONE
  v_g3_9  uuid := '20000009-0000-4000-8000-000000000009'; -- gap=3, silent 9 -> WATCH
  v_g3_14 uuid := '20000010-0000-4000-8000-000000000010'; -- gap=3, silent 14 -> WATCH
  v_g3_15 uuid := '20000011-0000-4000-8000-000000000011'; -- gap=3, silent 15 -> URGENT
  v_fb5  uuid := '20000012-0000-4000-8000-000000000012'; -- fallback (<2 del in 28d -> 2.0), silent 5 -> NONE
  v_fb6  uuid := '20000013-0000-4000-8000-000000000013'; -- fallback, silent 6 -> WATCH
  v_fb10 uuid := '20000014-0000-4000-8000-000000000014'; -- fallback, silent 10 -> URGENT
  v_off integer;
begin
  perform set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

  insert into public.agents (id, code, name, deposit_per_bottle, default_unit_price, active, closed_at)
  values
    (v_pace,  'S00', 'Silence Pacemaker',     0, 1000, true,  null),
    (v_d3,    'S01', 'Daily Silent 3',        0, 1000, true,  null),
    (v_d4,    'S02', 'Daily Silent 4',        0, 1000, true,  null),
    (v_d7,    'S03', 'Daily Silent 7',        0, 1000, true,  null),
    (v_bo,    'S04', 'BottleOnly Reset',      0, 1000, true,  null),
    (v_h19,   'S05', 'Held 19 Silent 10',     0, 1000, true,  null),
    (v_pau,   'S06', 'Paused Silent 10',      0, 1000, true,  null),
    (v_rnp,   'S07', 'Rainy Pauser Held 0',   0, 1000, true,  null),
    (v_g3_8,  'S08', 'Gap3 Silent 8',         0, 1000, true,  null),
    (v_g3_9,  'S09', 'Gap3 Silent 9',         0, 1000, true,  null),
    (v_g3_14, 'S10', 'Gap3 Silent 14',        0, 1000, true,  null),
    (v_g3_15, 'S11', 'Gap3 Silent 15',        0, 1000, true,  null),
    (v_fb5,   'S12', 'Fallback Silent 5',     0, 1000, true,  null),
    (v_fb6,   'S13', 'Fallback Silent 6',     0, 1000, true,  null),
    (v_fb10,  'S14', 'Fallback Silent 10',    0, 1000, true,  null);

  -- Pacemaker: factory operates every single day T-45..T
  for v_off in reverse 45..0 loop
    insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
    values (v_pace, v_today - v_off, 20, 20, 20000);
  end loop;

  -- Daily route silent 3 op days (last active T-3, held = 50)
  insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
  values (v_d3, v_today - 20, 50, 0, 50000);
  for v_off in reverse 15..3 loop
    insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
    values (v_d3, v_today - v_off, 30, 30, 30000);
  end loop;

  -- Daily route silent 4 op days (last active T-4, held = 50) -> WATCH
  insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
  values (v_d4, v_today - 20, 50, 0, 50000);
  for v_off in reverse 15..4 loop
    insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
    values (v_d4, v_today - v_off, 30, 30, 30000);
  end loop;

  -- Daily route silent 7 op days with full 160d honest history -> URGENT silence, v1 GREEN 100!
  insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
  values (v_d7, v_today - 160, 100, 0, 100000);
  for v_off in reverse 159..7 loop
    insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
    values (v_d7, v_today - v_off, 35, 35, 35000);
  end loop;

  -- Bottle-only return reset: daily deliveries through T-6, then bottle-only return on T-1
  insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
  values (v_bo, v_today - 20, 60, 0, 60000);
  for v_off in reverse 15..6 loop
    insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
    values (v_bo, v_today - v_off, 30, 30, 30000);
  end loop;
  insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
  values (v_bo, v_today - 1, 0, 5, 0);

  -- Held = 19 (< 20), silent 10 op days -> NONE
  insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
  values (v_h19, v_today - 25, 19, 0, 19000);
  for v_off in reverse 20..10 loop
    insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
    values (v_h19, v_today - v_off, 20, 20, 20000);
  end loop;

  -- Paused agent (held = 50), silent 10 op days -> paused_holding footer only
  insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
  values (v_pau, v_today - 20, 50, 0, 50000);
  for v_off in reverse 15..10 loop
    insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
    values (v_pau, v_today - v_off, 20, 20, 20000);
  end loop;
  update public.agents set active = false where id = v_pau;

  -- Rainy-season pauser archetype: built 165 held, returned all 165 (held = 0), silent 12 op days -> NONE
  insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
  values
    (v_rnp, v_today - 40, 165,   0, 165000),
    (v_rnp, v_today - 16,   0,  65,      0),
    (v_rnp, v_today - 14,   0,  50,      0),
    (v_rnp, v_today - 12,   0,  50,      0);

  -- Every-3-days routes (del_gap_28 = 3 -> Watch=9, Urgent=15)
  -- Silent 8 -> NONE
  insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
  values (v_g3_8, v_today - 35, 60, 0, 60000);
  for v_off in reverse 32..8 by 3 loop
    insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
    values (v_g3_8, v_today - v_off, 30, 30, 30000);
  end loop;

  -- Silent 9 -> WATCH
  insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
  values (v_g3_9, v_today - 36, 60, 0, 60000);
  for v_off in reverse 33..9 by 3 loop
    insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
    values (v_g3_9, v_today - v_off, 30, 30, 30000);
  end loop;

  -- Silent 14 -> WATCH
  insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
  values (v_g3_14, v_today - 41, 60, 0, 60000);
  for v_off in reverse 38..14 by 3 loop
    insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
    values (v_g3_14, v_today - v_off, 30, 30, 30000);
  end loop;

  -- Silent 15 -> URGENT
  insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
  values (v_g3_15, v_today - 42, 60, 0, 60000);
  for v_off in reverse 39..15 by 3 loop
    insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
    values (v_g3_15, v_today - v_off, 30, 30, 30000);
  end loop;

  -- Fallback (< 2 deliveries in trailing 28d -> del_gap_28 = 2.0 -> Watch=6, Urgent=10)
  insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
  values
    (v_fb5,  v_today -  5, 40, 0, 40000),
    (v_fb6,  v_today -  6, 40, 0, 40000),
    (v_fb10, v_today - 10, 40, 0, 40000);
end $$;

set local role authenticated;

-- 9) Role gate unchanged: staff & agent rejected with not_authorized
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
select testkit.assert_error('not_authorized',
  $$select * from public.agent_bottle_monitor()$$);

select set_config('request.jwt.claims', '{"sub":"44444444-4444-4444-8444-444444444444"}', true);
select testkit.assert_error('not_authorized',
  $$select * from public.agent_bottle_monitor()$$);

-- Manager allowed
select set_config('request.jwt.claims', '{"sub":"22222222-2222-4222-8222-222222222222"}', true);
select testkit.assert_true(
  (select count(*) >= 14 from public.agent_bottle_monitor()),
  '9a: manager can call extended agent_bottle_monitor()');

-- Owner assertions
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

-- 1a) Daily silent 3 op days -> NONE
select testkit.assert_true(
  (select op_days_silent = 3 and del_gap_28 = 1.00 and silence_level = 'NONE' and silence_text = ''
     from public.agent_bottle_monitor()
    where agent_id = '20000001-0000-4000-8000-000000000001'),
  '1a: daily agent silent 3 op days is NONE');

-- 1b) Daily silent 4 op days -> WATCH
select testkit.assert_true(
  (select op_days_silent = 4
      and del_gap_28 = 1.00
      and silence_level = 'WATCH'
      and silence_text = 'ရေမယူ/ဗူးမအပ်တာ 4 ရက်'
     from public.agent_bottle_monitor()
    where agent_id = '20000002-0000-4000-8000-000000000002'),
  '1b: daily agent silent 4 op days is WATCH');

-- 1c & 10) Daily silent 7 op days -> URGENT while v1 BottleHealth% remains GREEN (>= 95; 1.30 * 21/28 = 98%)
select testkit.assert_true(
  (select op_days_silent = 7
      and del_gap_28 = 1.00
      and silence_level = 'URGENT'
      and silence_text = 'ရေမယူ/ဗူးမအပ်တာ 7 ရက်'
      and colour = 'GREEN'
      and eff_pct >= 95
     from public.agent_bottle_monitor()
    where agent_id = '20000003-0000-4000-8000-000000000003'),
  '1c/10: daily agent silent 7 op days is URGENT while v1 eff_pct/colour stays GREEN');

-- 2) Bottle-only return resets silence counter -> NONE
select testkit.assert_true(
  (select op_days_silent = 1 and silence_level = 'NONE' and silence_text = ''
     from public.agent_bottle_monitor()
    where agent_id = '20000004-0000-4000-8000-000000000004'),
  '2: bottle-only return resets op_days_silent to 1 -> NONE');

-- 3) held = 19 (< 20), silent 10 op days -> NONE
select testkit.assert_true(
  (select held = 19 and op_days_silent = 10 and silence_level = 'NONE' and silence_text = ''
     from public.agent_bottle_monitor()
    where agent_id = '20000005-0000-4000-8000-000000000005'),
  '3: held=19 (<20) silent 10 op days is suppressed -> NONE');

-- 4) Paused agent excluded from main rows, present in paused_holding footer only
select testkit.assert_true(
  not exists (
    select 1 from public.agent_bottle_monitor()
     where agent_id = '20000006-0000-4000-8000-000000000006'
  )
  and exists (
    select 1
      from public.agent_bottle_monitor() m,
           jsonb_array_elements(m.paused_holding) elem
     where elem->>'id' = '20000006-0000-4000-8000-000000000006'
       and (elem->>'held')::int = 50
     limit 1
  ),
  '4: paused agent silent 10 op days stays in paused_holding footer only');

-- 5) Rainy-season pauser (held = 0), silent 12 op days -> NONE
select testkit.assert_true(
  (select held = 0 and op_days_silent = 12 and silence_level = 'NONE' and silence_text = ''
     from public.agent_bottle_monitor()
    where agent_id = '20000007-0000-4000-8000-000000000007'),
  '5: rainy-season pauser (held=0) silent 12 op days is NONE');

-- 6) Every-3-days route (del_gap_28 = 3 -> Watch=9, Urgent=15)
select testkit.assert_true(
  (select del_gap_28 = 3.00 and op_days_silent = 8 and silence_level = 'NONE'
     from public.agent_bottle_monitor() where agent_id = '20000008-0000-4000-8000-000000000008')
  and
  (select del_gap_28 = 3.00 and op_days_silent = 9 and silence_level = 'WATCH'
     from public.agent_bottle_monitor() where agent_id = '20000009-0000-4000-8000-000000000009')
  and
  (select del_gap_28 = 3.00 and op_days_silent = 14 and silence_level = 'WATCH'
     from public.agent_bottle_monitor() where agent_id = '20000010-0000-4000-8000-000000000010')
  and
  (select del_gap_28 = 3.00 and op_days_silent = 15 and silence_level = 'URGENT'
     from public.agent_bottle_monitor() where agent_id = '20000011-0000-4000-8000-000000000011'),
  '6: del_gap_28=3 triggers WATCH at 9 op days and URGENT at 15 op days');

-- 7) Fallback (< 2 deliveries in trailing 28d -> del_gap_28 = 2.0 -> Watch=6, Urgent=10)
select testkit.assert_true(
  (select del_gap_28 = 2.00 and op_days_silent = 5 and silence_level = 'NONE'
     from public.agent_bottle_monitor() where agent_id = '20000012-0000-4000-8000-000000000012')
  and
  (select del_gap_28 = 2.00 and op_days_silent = 6 and silence_level = 'WATCH'
     from public.agent_bottle_monitor() where agent_id = '20000013-0000-4000-8000-000000000013')
  and
  (select del_gap_28 = 2.00 and op_days_silent = 10 and silence_level = 'URGENT'
     from public.agent_bottle_monitor() where agent_id = '20000014-0000-4000-8000-000000000014'),
  '7: fallback del_gap_28=2.0 triggers WATCH at 6 op days and URGENT at 10 op days');

rollback;
reset role;

-- =========================================================================
-- Block B: Thingyan-style 7-day factory shutdown (7 consecutive calendar days
--          T-8..T-2 with 0 operating days for ANY agent).
--          Fixture has operating days only on T-1 and T (2 operating days).
--          A daily agent last active on T-9 has 9 calendar days elapsed (which
--          would be URGENT on calendar days), but the 7 shutdown days add 0,
--          leaving op_days_silent = 2 -> NONE.
-- =========================================================================
begin;

do $$
declare
  v_today date := (now() at time zone 'Asia/Yangon')::date;
  v_th    uuid := '20000020-0000-4000-8000-000000000020';
  v_off   integer;
begin
  perform set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

  insert into public.agents (id, code, name, deposit_per_bottle, default_unit_price, active, closed_at)
  values (v_th, 'S20', 'Thingyan Daily Agent', 0, 1000, true, null);

  -- Daily route active through T-9, then 7 consecutive calendar days (T-8..T-2)
  -- with zero factory entries for ANY agent, followed by fixture entries on T-1 & T.
  insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
  values (v_th, v_today - 25, 80, 0, 80000);
  for v_off in reverse 20..9 loop
    insert into public.daily_entries (agent_id, entry_date, delivered_qty, returned_qty, amount_collected)
    values (v_th, v_today - v_off, 30, 30, 30000);
  end loop;
end $$;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

select testkit.assert_true(
  (select op_days_silent = 2
      and del_gap_28 = 1.00
      and silence_level = 'NONE'
      and silence_text = ''
     from public.agent_bottle_monitor()
    where agent_id = '20000020-0000-4000-8000-000000000020'),
  '8: 7 consecutive non-operating calendar days (T-8..T-2) add 0 -> op_days_silent=2, NONE');

rollback;
reset role;

do $$ begin raise notice '30_agent_monitor_silence: all assertions passed'; end $$;
