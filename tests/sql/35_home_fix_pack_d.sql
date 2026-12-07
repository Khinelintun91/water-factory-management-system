-- 35_home_fix_pack_d.sql — Migration 0062: Home Fix Pack D (Audit fixes D1, D3, D5).
--
-- Verifies:
--   1. Grants & OM role gate unchanged:
--        * authenticated granted, anon/public revoked
--        * staff blocked with exact SQLSTATE 42501; agent/NULL blocked
--        * manager and owner allowed
--   2. total_receivable == SUM(agent_outstanding(a.id)) on fixtures & mutations.
--   3. D1 FIFO overdue60_amount cases (all on isolated agents):
--        (a) old (>60d) entry fully paid later -> overdue60 delta = 0
--        (b) old (>60d) entry partially paid (+ new today entry) -> only unpaid
--            old remainder aged (NOT the recent entry)
--        (c) new credit today on an agent whose old (>60d) entry is already
--            paid off -> overdue60 delta = 0 (proves D1 false-positive fixed)
--        (d) damage-charge-only overdue debt (>60d, zero unpaid entries) ->
--            counted and aged by charge_date; partial payment reduces it;
--            recent (<60d) damage charge does NOT inflate overdue60
--   4. D3 deactivated-today cash holder:
--        * staff receives cash today then is deactivated (active = false) ->
--          unhanded_count counts them (= 1)
--        * OM records matching cash_handovers row for the deactivated holder ->
--          DB accepts it and unhanded_count drops to 0
--        * primary owner personal cash receipt STILL never counts as unhanded
--   5. D5 same-day-deleted write-off still counted in today_events via audit_log.

-- =========================================================================
-- 1. Grants & OM role gate unchanged
-- =========================================================================

select testkit.assert_true(
  has_function_privilege('authenticated', 'public.home_attention_counts()', 'EXECUTE')
  and not has_function_privilege('anon', 'public.home_attention_counts()', 'EXECUTE')
  and not has_function_privilege('public', 'public.home_attention_counts()', 'EXECUTE'),
  '1a: home_attention_counts() grants unchanged');

begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
do $$
declare
  v_code text;
begin
  begin
    perform * from public.home_attention_counts();
    raise exception 'expected 42501 for staff';
  exception when others then
    v_code := sqlstate;
  end;
  if v_code <> '42501' then
    raise exception 'expected SQLSTATE 42501 for staff, got %', v_code;
  end if;
end $$;

select set_config('request.jwt.claims', '{"sub":"44444444-4444-4444-8444-444444444444"}', true);
select testkit.assert_error('home_attention_counts: not allowed',
  $$select * from public.home_attention_counts()$$);

select set_config('request.jwt.claims', '{"sub":"99999999-9999-4999-8999-999999999999"}', true);
select testkit.assert_error('home_attention_counts: not allowed',
  $$select * from public.home_attention_counts()$$);

select set_config('request.jwt.claims', '{"sub":"22222222-2222-4222-8222-222222222222"}', true);
select testkit.assert_true(
  (select count(*) = 1 from public.home_attention_counts()),
  '1b: manager allowed');

select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select testkit.assert_true(
  (select count(*) = 1 from public.home_attention_counts()),
  '1c: owner allowed');

rollback;
reset role;

-- =========================================================================
-- 2 & 3. total_receivable == SUM(agent_outstanding()) + D1 FIFO cases (a)-(d)
-- =========================================================================

begin;

-- Setup historical rows with replica mode (same pattern as tests/fixture.sql)
-- so we can place entries/damage charges strictly older than 60 days without
-- bypassing the tested RPC itself.
set local session_replication_role = 'replica';

insert into public.agents (id, code, name, default_unit_price, deposit_per_bottle) values
  ('a6200000-0000-4000-8000-000000000001', 'D1A', 'FIFO Paid Off',        1000, 0),
  ('a6200000-0000-4000-8000-000000000002', 'D1B', 'FIFO Partial',         1000, 0),
  ('a6200000-0000-4000-8000-000000000003', 'D1C', 'FIFO Paid Plus New',   1000, 0),
  ('a6200000-0000-4000-8000-000000000004', 'D1D', 'FIFO Damage Only',     1000, 0);

insert into public.damage_items (id, name, unit_price, destroys_bottle) values
  ('da620000-0000-4000-8000-000000000001', 'Broken neck', 10000, false);

do $$
declare
  v_today date := (now() at time zone 'Asia/Yangon')::date;
  v_old   date := v_today - 90;
  v_rec   date := v_today - 10;
begin
  -- Case (a): Old entry 10,000 (90d ago) fully paid via agent_payments (10d ago) -> overdue 0.
  insert into public.daily_entries (entry_date, agent_id, delivered_qty, returned_qty, unit_price, amount, amount_collected, created_at)
  values (v_old, 'a6200000-0000-4000-8000-000000000001', 10, 0, 1000, 10000, 0, now() - interval '90 days');
  insert into public.agent_payments (payment_date, agent_id, amount, method, created_at)
  values (v_rec, 'a6200000-0000-4000-8000-000000000001', 10000, 'cash', now() - interval '10 days');

  -- Case (b): Old entry 10,000 (90d ago), partial payment 4,000 (10d ago), PLUS recent entry 5,000 (today).
  --   outstanding = 11,000; FIFO overdue60 = 10,000 - 4,000 = 6,000 (ONLY the old unpaid remainder!).
  insert into public.daily_entries (entry_date, agent_id, delivered_qty, returned_qty, unit_price, amount, amount_collected, created_at)
  values (v_old, 'a6200000-0000-4000-8000-000000000002', 10, 0, 1000, 10000, 0, now() - interval '90 days'),
         (v_today, 'a6200000-0000-4000-8000-000000000002', 5, 0, 1000, 5000, 0, now());
  insert into public.agent_payments (payment_date, agent_id, amount, method, created_at)
  values (v_rec, 'a6200000-0000-4000-8000-000000000002', 4000, 'cash', now() - interval '10 days');

  -- Case (c): Old entry 20,000 (90d ago) fully paid (89d ago), then brand-new credit 30,000 today.
  --   outstanding = 30,000; FIFO overdue60 = 0 (proves D1 false-positive is eliminated!).
  insert into public.daily_entries (entry_date, agent_id, delivered_qty, returned_qty, unit_price, amount, amount_collected, created_at)
  values (v_old, 'a6200000-0000-4000-8000-000000000003', 20, 0, 1000, 20000, 0, now() - interval '90 days'),
         (v_today, 'a6200000-0000-4000-8000-000000000003', 30, 0, 1000, 30000, 0, now());
  insert into public.agent_payments (payment_date, agent_id, amount, method, created_at)
  values (v_today - 89, 'a6200000-0000-4000-8000-000000000003', 20000, 'cash', now() - interval '89 days');

  -- Case (d): Damage-charge-only overdue debt (NO unpaid entries at all: cash-on-delivery entry only).
  --   Old damage charge 50,000 (90d ago) + recent damage charge 15,000 (10d ago) - payment 20,000 (5d ago).
  --   outstanding = 45,000; FIFO overdue60 = 50,000 - 20,000 = 30,000 (aged by charge_date!).
  insert into public.daily_entries (entry_date, agent_id, delivered_qty, returned_qty, unit_price, amount, amount_collected, created_at)
  values (v_old, 'a6200000-0000-4000-8000-000000000004', 5, 5, 1000, 5000, 5000, now() - interval '90 days');
  insert into public.agent_damage_charges (charge_date, agent_id, item_id, item_name, unit_price, qty, total, destroys_bottle, created_at)
  values (v_old, 'a6200000-0000-4000-8000-000000000004', 'da620000-0000-4000-8000-000000000001', 'Broken neck', 10000, 5, 50000, false, now() - interval '90 days'),
         (v_rec, 'a6200000-0000-4000-8000-000000000004', 'da620000-0000-4000-8000-000000000001', 'Broken neck', 15000, 1, 15000, false, now() - interval '10 days');
  insert into public.agent_payments (payment_date, agent_id, amount, method, created_at)
  values (v_today - 5, 'a6200000-0000-4000-8000-000000000004', 20000, 'cash', now() - interval '5 days');
end $$;

set local session_replication_role = 'origin';
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

do $$
declare
  v_got record;
  v_ref_sum bigint;
  -- Expected overdue60:
  --   Fixture Agent A: 150
  --   Case (a) D1A:      0
  --   Case (b) D1B:  6,000
  --   Case (c) D1C:      0
  --   Case (d) D1D: 30,000
  --   Total       = 36,150
  v_expected_overdue bigint := 36150;
begin
  select * into v_got from public.home_attention_counts();
  select coalesce(sum(public.agent_outstanding(a.id)), 0)::bigint
    into v_ref_sum
    from public.agents a;

  if v_got.total_receivable is distinct from v_ref_sum then
    raise exception '2a total_receivable mismatch: got=% ref=%', v_got.total_receivable, v_ref_sum;
  end if;

  if v_got.overdue60_amount is distinct from v_expected_overdue then
    raise exception '3a FIFO overdue60_amount mismatch: got=% expected=%', v_got.overdue60_amount, v_expected_overdue;
  end if;

  -- Pay remaining 6,000 of Case (b) today -> overdue60 drops by 6,000 (to 30,150)
  -- even though Case (b) still owes 5,000 from today's entry!
  insert into public.agent_payments (agent_id, amount, method)
  values ('a6200000-0000-4000-8000-000000000002', 6000, 'cash');

  select * into v_got from public.home_attention_counts();
  select coalesce(sum(public.agent_outstanding(a.id)), 0)::bigint
    into v_ref_sum
    from public.agents a;

  if v_got.total_receivable is distinct from v_ref_sum then
    raise exception '2b post-payment total_receivable mismatch: got=% ref=%', v_got.total_receivable, v_ref_sum;
  end if;
  if v_got.overdue60_amount is distinct from 30150 then
    raise exception '3b post-payment FIFO overdue60_amount mismatch: got=% expected=30150', v_got.overdue60_amount;
  end if;

  -- Write off remaining 30,000 old damage debt on Case (d) -> overdue60 drops to 150 (fixture Agent A only).
  insert into public.write_offs (agent_id, amount, note)
  values ('a6200000-0000-4000-8000-000000000004', 30000, 'clear old damage');

  select * into v_got from public.home_attention_counts();
  if v_got.overdue60_amount is distinct from 150 then
    raise exception '3c post-writeoff FIFO overdue60_amount mismatch: got=% expected=150', v_got.overdue60_amount;
  end if;
end $$;

rollback;
reset role;

-- =========================================================================
-- 4. D3: Deactivated-today cash holder is counted & settleable; owner never counted
-- =========================================================================

begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

-- Staff (3333...) receives 900 cash today while active, then is deactivated today.
insert into public.daily_entries (agent_id, delivered_qty, returned_qty, amount_collected, received_by)
values ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 3, 0, 900, '33333333-3333-4333-8333-333333333333');

-- Primary owner also receives 600 cash today -> must NEVER count as unhanded.
insert into public.daily_entries (agent_id, delivered_qty, returned_qty, amount_collected, received_by)
values ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 2, 0, 600, '11111111-1111-4111-8111-111111111111');

-- Deactivate staff today.
update public.profiles set active = false
 where id = '33333333-3333-4333-8333-333333333333';

select testkit.assert_true(
  (select unhanded_count = 1 from public.home_attention_counts()),
  '4a: deactivated-today staff with cash > 0 is counted in unhanded_count (owner excluded)');

-- OM records a matching cash_handovers row for the deactivated employee -> succeeds and clears count to 0.
insert into public.cash_handovers (id, employee_id, expected, received, received_by)
values ('c6200000-0000-4000-8000-000000000001', '33333333-3333-4333-8333-333333333333', 900, 900, '11111111-1111-4111-8111-111111111111');

select testkit.assert_true(
  (select unhanded_count = 0 from public.home_attention_counts()),
  '4b: recording matching handover for deactivated-today staff clears unhanded_count to 0');

rollback;
reset role;

-- =========================================================================
-- 5. D5: Same-day-deleted write-off remains counted in today_events via audit_log
-- =========================================================================

begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

do $$
declare
  v_before integer;
  v_after_ins integer;
  v_after_del integer;
  v_wo_id uuid := 'f6200000-0000-4000-8000-000000000001';
begin
  select today_events into v_before from public.home_attention_counts();

  insert into public.write_offs (id, agent_id, amount, note)
  values (v_wo_id, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 100, 'pack d delete check');

  select today_events into v_after_ins from public.home_attention_counts();
  if v_after_ins <> v_before + 1 then
    raise exception '5a expected today_events=% after write_off insert, got %', v_before + 1, v_after_ins;
  end if;

  delete from public.write_offs where id = v_wo_id;

  select today_events into v_after_del from public.home_attention_counts();
  if v_after_del <> v_before + 2 then
    raise exception '5b expected today_events=% after same-day write_off delete (audit_log insert+delete), got %', v_before + 2, v_after_del;
  end if;
end $$;

rollback;
reset role;

select '35_home_fix_pack_d: all assertions passed';
