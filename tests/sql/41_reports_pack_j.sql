-- 41_reports_pack_j.sql — Fix Pack J (migration 0068) DB rules:
--   J-A (J1, J5, J20) — agent_damage_charges in _report_aging_rows(), report_range()
--                       receivable/profit/hasData, and report_aging(); settled agents
--                       excluded from receivable, receivableRaw, and aging
--   J-B (J2)          — perAgent.bottles matches canonical agent_held() (destroys_bottle
--                       damage charges + agent_loss_waived fleet events subtracted)
--   J-C (J3, J9)      — employeePerf attributes bottles + cash + debt to
--                       coalesce(received_by, created_by) and splits cash vs digital
--   J-D (J1, J10, J11)— report_months() includes damage in profit (Opt A) with
--                       sargable bounds; earliestYear is global
--   J-E (J6)          — create_write_off() OM gate, idempotency via client_request_id,
--                       note >= 2 chars, closed/archived block, paused allowed,
--                       writeoff_exceeds_debt (Opt A), client_request_id immutable

-- =========================================================================
-- 1. Grants, ACLs, and role gates
-- =========================================================================
begin;

select testkit.assert_true(
  has_function_privilege('authenticated', 'public.create_write_off(uuid,bigint,text,uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.create_write_off(uuid,bigint,text,uuid)', 'EXECUTE')
  and not has_function_privilege('public', 'public.create_write_off(uuid,bigint,text,uuid)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.report_range(date,date)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.report_range(date,date)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.report_months(text,integer,date,date)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.report_aging(date)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public._report_aging_rows(date)', 'EXECUTE')
  and not has_function_privilege('anon', 'public._report_aging_rows(date)', 'EXECUTE')
  and not has_function_privilege('public', 'public._report_aging_rows(date)', 'EXECUTE'),
  '1a: Pack J RPC grants & _report_aging_rows revocation');

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
do $$
declare v_state text;
begin
  begin
    perform public.create_write_off('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 100, 'staff try');
    raise exception 'expected forbidden';
  exception when others then v_state := sqlstate;
  end;
  perform testkit.assert_true(v_state = '42501', '1b: staff blocked 42501 on create_write_off');

  begin
    perform public.report_range(date '2026-01-01', date '2026-01-31');
    raise exception 'expected forbidden';
  exception when others then v_state := sqlstate;
  end;
  perform testkit.assert_true(v_state = '42501', '1c: staff blocked 42501 on report_range');
end $$;

select set_config('request.jwt.claims', '{"sub":"44444444-4444-4444-8444-444444444444"}', true);
do $$
declare v_state text;
begin
  begin
    perform public.create_write_off('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 100, 'agent try');
    raise exception 'expected forbidden';
  exception when others then v_state := sqlstate;
  end;
  perform testkit.assert_true(v_state = '42501', '1d: agent blocked 42501 on create_write_off');
end $$;

rollback;
reset role;

-- =========================================================================
-- 2. J-A + J-B + J-D: Damage charges in receivable/aging/profit, canonical
--    bottles (agent_held parity), settled-agent exclusion, global earliestYear
-- =========================================================================
begin;

-- Setup isolated test agent + damage item + old damage charge + waived bottle loss.
insert into public.agents (id, name, code, default_unit_price, deposit_per_bottle)
values ('a6800000-0000-4000-8000-000000000001', 'Report Test Agent', 'RTA-68', 500, 10000);

insert into public.agent_deposits (agent_id, deposit_date, bottles, price_per_bottle, amount, note, created_by)
values (
  'a6800000-0000-4000-8000-000000000001',
  (now() at time zone 'Asia/Yangon')::date,
  20, 10000, 200000, 'opening', '11111111-1111-4111-8111-111111111111'
);

insert into public.damage_items (id, name, unit_price, destroys_bottle)
values ('d6800000-0000-4000-8000-000000000001', 'Broken Bottle 68', 10000, true);

-- Insert 10 delivered bottles today (5,000 MMK unpaid) + 2 broken bottles 70 days ago (20,000 MMK)
-- + 1 waived bottle loss today -> expected held = 10 - 2 - 1 = 7, outstanding = 25,000.
set session_replication_role = 'replica';
insert into public.daily_entries (
  id, entry_date, agent_id, agent_name, delivered_qty, returned_qty, unit_price, amount, amount_collected, created_by, received_by
) values (
  'e6800000-0000-4000-8000-000000000001',
  (now() at time zone 'Asia/Yangon')::date,
  'a6800000-0000-4000-8000-000000000001', 'Report Test Agent',
  10, 0, 500, 5000, 0,
  '22222222-2222-4222-8222-222222222222',
  '33333333-3333-4333-8333-333333333333'
);
insert into public.agent_damage_charges (
  id, agent_id, item_id, item_name, unit_price, qty, total, destroys_bottle, charge_date, created_by
) values (
  'c6800000-0000-4000-8000-000000000001',
  'a6800000-0000-4000-8000-000000000001',
  'd6800000-0000-4000-8000-000000000001', 'Broken Bottle 68',
  10000, 2, 20000, true,
  (now() at time zone 'Asia/Yangon')::date - 70,
  '11111111-1111-4111-8111-111111111111'
);
insert into public.fleet_events (
  id, kind, qty, agent_id, reason, event_date, created_by
) values (
  'f6800000-0000-4000-8000-000000000001',
  'agent_loss_waived', -1,
  'a6800000-0000-4000-8000-000000000001',
  'waived test',
  (now() at time zone 'Asia/Yangon')::date,
  '11111111-1111-4111-8111-111111111111'
);
set session_replication_role = 'origin';

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

-- Inverted date range rejected.
select testkit.assert_error('invalid_date_range',
  $$select public.report_range(date '2026-05-10', date '2026-05-01')$$);

do $$
declare
  v_today date := (now() at time zone 'Asia/Yangon')::date;
  v_from  date := v_today - 80;
  v_rr    jsonb;
  v_ag    jsonb;
  v_aging jsonb;
  v_mo    jsonb;
  v_dmg_ym text := to_char(v_today - 70, 'YYYY-MM');
  v_mo_row jsonb;
begin
  v_rr := public.report_range(v_from, v_today);

  select el into v_ag
    from jsonb_array_elements(v_rr -> 'perAgent') el
   where el ->> 'id' = 'a6800000-0000-4000-8000-000000000001';

  perform testkit.assert_true(
    (v_ag ->> 'receivable')::bigint = 25000
    and (v_ag ->> 'receivable')::bigint = public.agent_outstanding('a6800000-0000-4000-8000-000000000001')
    and (v_ag ->> 'damageCharges')::bigint = 20000
    and (v_ag ->> 'bottles')::int = 7
    and (v_ag ->> 'bottles')::int = public.agent_held('a6800000-0000-4000-8000-000000000001'),
    '2a: perAgent matches canonical agent_outstanding (25000) and agent_held (7) with damageCharges=20000'
  );

  perform testkit.assert_true(
    (v_rr ->> 'damageCharges')::bigint = 20000
    and (v_rr ->> 'profit')::bigint = (
      (v_rr ->> 'sales')::bigint
      + (v_rr ->> 'forfeitureIncome')::bigint
      + (v_rr ->> 'damageCharges')::bigint
      - (v_rr ->> 'expenseTotal')::bigint
      - (v_rr ->> 'payroll')::bigint
      - (v_rr ->> 'writeOffs')::bigint
    ),
    '2b: report_range profit includes damageCharges (Option A)'
  );

  -- Aging must include the 70-day-old 20,000 MMK damage charge in d60p.
  v_aging := public.report_aging(v_today);
  perform testkit.assert_true(
    (v_aging ->> 'd60p')::bigint >= 20000
    and (v_rr -> 'aging' ->> 'd60p')::bigint = (v_aging ->> 'd60p')::bigint,
    '2c: report_aging & report_range aging include old damage charge in d60p'
  );

  -- Global earliestYear must remain 2020 (fixture has 2020-01-15 entry).
  perform testkit.assert_true(
    (v_rr ->> 'earliestYear')::int = 2020,
    '2d: earliestYear is global (2020)'
  );

  -- report_months includes damage in monthly profit (Option A).
  v_mo := public.report_months(v_dmg_ym, 1, v_today, v_today);
  v_mo_row := v_mo -> 0;
  perform testkit.assert_true(
    (v_mo_row ->> 'damage')::bigint = 20000
    and (v_mo_row ->> 'profit')::bigint = (v_mo_row ->> 'sales')::bigint + 20000 - (v_mo_row ->> 'costs')::bigint,
    '2e: report_months includes damage in monthly profit (Option A)'
  );
end $$;

-- Settled agent with refunded advance credit must NOT leak negative credit into receivableRaw (J5).
insert into public.agents (id, name, code, default_unit_price, deposit_per_bottle)
values ('a6800000-0000-4000-8000-000000000002', 'Closed Credit Agent', 'CCA-68', 500, 0);

insert into public.agent_payments (payment_date, agent_id, amount, method)
values ((now() at time zone 'Asia/Yangon')::date, 'a6800000-0000-4000-8000-000000000002', 50000, 'cash');

select public.finalize_closeout('a6800000-0000-4000-8000-000000000002', 0, 0, 'close credit test');

do $$
declare
  v_today date := (now() at time zone 'Asia/Yangon')::date;
  v_rr    jsonb;
  v_ag    jsonb;
begin
  v_rr := public.report_range(v_today, v_today);
  select el into v_ag
    from jsonb_array_elements(v_rr -> 'perAgent') el
   where el ->> 'id' = 'a6800000-0000-4000-8000-000000000002';

  perform testkit.assert_true(
    (v_ag ->> 'receivable')::bigint = 0
    and (v_ag ->> 'receivableRaw')::bigint = 0
    and (v_ag ->> 'bottles')::int = 0,
    '2f: settled agent with credit_refund shows receivable=0 and receivableRaw=0 (no ghost credit)'
  );
end $$;

rollback;
reset role;

-- =========================================================================
-- 3. J-C: employeePerf attributes to coalesce(received_by, created_by)
--         and splits physical cash vs digital (KBZPay/WavePay/Bank)
-- =========================================================================
begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-4222-8222-222222222222"}', true);

-- Manager (2222) enters delivery + cash payment + digital payment received_by Staff (3333).
insert into public.daily_entries (agent_id, delivered_qty, returned_qty, amount_collected, received_by)
values ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 4, 0, 1200, '33333333-3333-4333-8333-333333333333');

insert into public.agent_payments (payment_date, agent_id, amount, method, received_by)
values
  ((now() at time zone 'Asia/Yangon')::date, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 500, 'cash', '33333333-3333-4333-8333-333333333333'),
  ((now() at time zone 'Asia/Yangon')::date, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 700, 'kbzpay', '33333333-3333-4333-8333-333333333333');

do $$
declare
  v_today date := (now() at time zone 'Asia/Yangon')::date;
  v_rr    jsonb;
  v_staff jsonb;
begin
  v_rr := public.report_range(v_today, v_today);

  select el into v_staff
    from jsonb_array_elements(v_rr -> 'employeePerf') el
   where el ->> 'id' = '33333333-3333-4333-8333-333333333333';

  perform testkit.assert_true(
    (v_rr ->> 'collectedDigital')::bigint = 700
    and (v_rr ->> 'collectedCash')::bigint >= 1700
    and (v_staff ->> 'bottles')::bigint >= 4
    and (v_staff ->> 'cash')::bigint = 1200
    and (v_staff ->> 'debtCash')::bigint = 500
    and (v_staff ->> 'debtDigital')::bigint = 700
    and (v_staff ->> 'cashTotal')::bigint = 1700
    and (v_staff ->> 'total')::bigint = 2400,
    '3a: employeePerf attributes bottles & collections to received_by and splits cash vs digital'
  );
end $$;

rollback;
reset role;

-- =========================================================================
-- 4. J-E: Atomic idempotent public.create_write_off(...) + writeoff_exceeds_debt
-- =========================================================================
begin;

-- Prepare a paused (active=false, open) agent with 10,000 MMK debt.
insert into public.agents (id, name, code, default_unit_price, deposit_per_bottle, active)
values ('a6800000-0000-4000-8000-000000000010', 'Paused Debt Agent', 'PDA-68', 500, 0, true);

set session_replication_role = 'replica';
insert into public.daily_entries (
  entry_date, agent_id, agent_name, delivered_qty, returned_qty, unit_price, amount, amount_collected
) values (
  (now() at time zone 'Asia/Yangon')::date - 5,
  'a6800000-0000-4000-8000-000000000010', 'Paused Debt Agent',
  20, 0, 500, 10000, 0
);
set session_replication_role = 'origin';

update public.agents set active = false where id = 'a6800000-0000-4000-8000-000000000010';

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

-- Validation guards
select testkit.assert_error('writeoff_note_required',
  $$select public.create_write_off('a6800000-0000-4000-8000-000000000010', 1000, 'x')$$);

select testkit.assert_error('invalid_amount',
  $$select public.create_write_off('a6800000-0000-4000-8000-000000000010', 0, 'bad amount')$$);

-- Option A: exceeding current debt (10,000) is rejected!
select testkit.assert_error('writeoff_exceeds_debt',
  $$select public.create_write_off('a6800000-0000-4000-8000-000000000010', 10001, 'too much')$$);

-- Paused agent within debt (4,000 <= 10,000) succeeds + idempotent replay returns same id!
do $$
declare
  v_req uuid := 'b6800000-0000-4000-8000-000000000001';
  v_wo1 public.write_offs%rowtype;
  v_wo2 public.write_offs%rowtype;
begin
  v_wo1 := public.create_write_off('a6800000-0000-4000-8000-000000000010', 4000, 'paused partial writeoff', v_req);
  v_wo2 := public.create_write_off('a6800000-0000-4000-8000-000000000010', 4000, 'paused partial writeoff', v_req);
  perform testkit.assert_true(
    v_wo1.id is not null and v_wo1.id = v_wo2.id
    and public.agent_outstanding('a6800000-0000-4000-8000-000000000010') = 6000,
    '4a: create_write_off succeeds on paused agent and replays idempotently'
  );
end $$;

-- client_request_id immutable on update.
select testkit.assert_error('client_request_id_immutable',
  $$update public.write_offs
       set client_request_id = 'b6800000-0000-4000-8000-000000000099'
     where client_request_id = 'b6800000-0000-4000-8000-000000000001'$$);

-- Second write-off exceeding remaining 6,000 debt is rejected.
select testkit.assert_error('writeoff_exceeds_debt',
  $$select public.create_write_off('a6800000-0000-4000-8000-000000000010', 7000, 'exceeds remaining')$$);

-- Locking current month blocks create_write_off even for Owner.
reset role;
insert into public.month_locks (month, locked_by)
values (date_trunc('month', (now() at time zone 'Asia/Yangon')::date)::date, '11111111-1111-4111-8111-111111111111');

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select testkit.assert_error('month_locked',
  $$select public.create_write_off('a6800000-0000-4000-8000-000000000010', 1000, 'locked month wo')$$);

rollback;
reset role;

select '41_reports_pack_j: all assertions passed';
