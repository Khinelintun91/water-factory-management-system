-- 34_home_pack_c.sql — Migration 0061: Home Pack C (home_attention_counts RPC).
--
-- Verifies:
--   1. Grants & OM role gate:
--        * authenticated granted, anon/public revoked
--        * staff blocked with exact SQLSTATE 42501
--        * agent and NULL-role blocked
--        * manager and owner allowed
--   2. unhanded_count:
--        * employee (staff/co_owner) with today's cash (via received_by or created_by)
--          and no cash_handovers row -> counted
--        * after matching cash_handovers row -> not counted
--        * mismatched cash_handovers row (received <> expected) -> counted
--        * primary owner with today's cash and no handover row -> NEVER counted
--   3. open_disputes:
--        * counts disputes with status = 'open'; closed/replied disputes excluded
--   4. today_events:
--        * one daily_entries update + one write_offs insert today = delta +2
--        * month_locks unlock (delete) today increments by +1
--   5. total_receivable == SUM(agent_outstanding(a.id)) equivalence across
--      all agents on the fixture set (plus damage charge & write-off deltas),
--      and overdue60_amount matches agents with outstanding > 0 and oldest
--      unpaid entry < today - 60.

-- =========================================================================
-- 1. Grants & OM role gate
-- =========================================================================

select testkit.assert_true(
  has_function_privilege('authenticated', 'public.home_attention_counts()', 'EXECUTE')
  and not has_function_privilege('anon', 'public.home_attention_counts()', 'EXECUTE')
  and not has_function_privilege('public', 'public.home_attention_counts()', 'EXECUTE'),
  '1a: home_attention_counts() grants: authenticated only, anon/public revoked');

begin;

-- Staff blocked with exact SQLSTATE 42501.
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
select testkit.assert_error('home_attention_counts: not allowed',
  $$select * from public.home_attention_counts()$$);

do $$
declare
  v_code text;
begin
  begin
    perform * from public.home_attention_counts();
    raise exception 'expected 42501 for staff caller';
  exception when others then
    v_code := sqlstate;
  end;
  if v_code <> '42501' then
    raise exception 'expected SQLSTATE 42501, got %', v_code;
  end if;
end $$;

-- Agent blocked.
select set_config('request.jwt.claims', '{"sub":"44444444-4444-4444-8444-444444444444"}', true);
select testkit.assert_error('home_attention_counts: not allowed',
  $$select * from public.home_attention_counts()$$);

-- NULL app_role() caller blocked.
select set_config('request.jwt.claims', '{"sub":"99999999-9999-4999-8999-999999999999"}', true);
select testkit.assert_error('home_attention_counts: not allowed',
  $$select * from public.home_attention_counts()$$);

-- Manager allowed.
select set_config('request.jwt.claims', '{"sub":"22222222-2222-4222-8222-222222222222"}', true);
select testkit.assert_true(
  (select count(*) = 1 from public.home_attention_counts()),
  '1b: manager can call home_attention_counts()');

-- Owner allowed.
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select testkit.assert_true(
  (select count(*) = 1 from public.home_attention_counts()),
  '1c: owner can call home_attention_counts()');

rollback;
reset role;

-- =========================================================================
-- 2. unhanded_count (staff counted, matched handover clears, mismatch
--    re-counts, owner NEVER counted; received_by attribution verified)
-- =========================================================================

begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

-- Baseline fixture has no today cash attributed to profiles (created_by is NULL).
select testkit.assert_true(
  (select unhanded_count = 0 from public.home_attention_counts()),
  '2a: baseline unhanded_count is 0');

-- Owner personally receives cash today (amount_collected=600) -> owner NEVER counted.
insert into daily_entries (agent_id, delivered_qty, returned_qty, amount_collected, received_by)
values ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 2, 0, 600, '11111111-1111-4111-8111-111111111111');
select testkit.assert_true(
  (select unhanded_count = 0 from public.home_attention_counts()),
  '2b: owner personal cash receipt never counts as unhanded');

-- Owner enters a delivery where staff (3333...) physically received 900 MMK,
-- plus a payment where staff received 500 MMK -> staff expected = 1,400 -> unhanded_count = 1.
insert into daily_entries (agent_id, delivered_qty, returned_qty, amount_collected, received_by)
values ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 3, 0, 900, '33333333-3333-4333-8333-333333333333');
insert into agent_payments (agent_id, amount, method, received_by)
values ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 500, 'cash', '33333333-3333-4333-8333-333333333333');

select testkit.assert_true(
  (select unhanded_count = 1 from public.home_attention_counts()),
  '2c: staff with received_by cash and no handover row increments unhanded_count to 1');

-- Record a matching cash_handovers row (received = 1400) -> unhanded_count drops to 0.
insert into cash_handovers (id, employee_id, expected, received)
values ('c6100000-0000-4000-8000-000000000001', '33333333-3333-4333-8333-333333333333', 1400, 1400);

select testkit.assert_true(
  (select unhanded_count = 0 from public.home_attention_counts()),
  '2d: matching cash_handovers row clears unhanded_count back to 0');

-- Update handover to a short amount (received = 1200 <> 1400) -> unhanded_count = 1.
update cash_handovers set received = 1200
 where id = 'c6100000-0000-4000-8000-000000000001';

select testkit.assert_true(
  (select unhanded_count = 1 from public.home_attention_counts()),
  '2e: mismatched cash_handovers row (received <> expected) counts as unhanded');

rollback;
reset role;

-- =========================================================================
-- 3. open_disputes count
-- =========================================================================

begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

select testkit.assert_true(
  (select open_disputes = 0 from public.home_attention_counts()),
  '3a: baseline open_disputes is 0');

-- Agent A raises an open dispute; Owner also verifies a replied/closed dispute is excluded.
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"44444444-4444-4444-8444-444444444444"}', true);
insert into disputes (id, agent_id, message, status) values
  ('d6100000-0000-4000-8000-000000000001', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'count check', 'open');

select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select testkit.assert_true(
  (select open_disputes = 1 from public.home_attention_counts()),
  '3b: open dispute increments open_disputes to 1');

update disputes set status = 'replied', reply = 'checked', replied_by = '11111111-1111-4111-8111-111111111111'
 where id = 'd6100000-0000-4000-8000-000000000001';

select testkit.assert_true(
  (select open_disputes = 0 from public.home_attention_counts()),
  '3c: replied dispute no longer counted in open_disputes');

rollback;
reset role;

-- =========================================================================
-- 4. today_events (1 update + 1 write_off = +2; +1 month_locks unlock = +3)
-- =========================================================================

begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

do $$
declare
  v_before integer;
  v_after2 integer;
  v_after3 integer;
  v_entry_id uuid := 'e6100000-0000-4000-8000-000000000001';
begin
  select today_events into v_before from public.home_attention_counts();

  -- Insert a today entry (inserts do NOT count in today_events), then update it (+1).
  insert into public.daily_entries (id, agent_id, delivered_qty, returned_qty, amount_collected)
  values (v_entry_id, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 2, 0, 0);

  update public.daily_entries
     set delivered_qty = 3, change_reason = 'qty correction'
   where id = v_entry_id;

  -- Insert one write_off today (+1).
  insert into public.write_offs (agent_id, amount, note)
  values ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 100, 'pack c write-off test');

  select today_events into v_after2 from public.home_attention_counts();
  if v_after2 <> v_before + 2 then
    raise exception '4a expected today_events=% (before % + 2), got %', v_before + 2, v_before, v_after2;
  end if;

  -- Unlock locked fixture month 2020-01-01 (+1 via month_locks delete audit row).
  perform public.unlock_month(date '2020-01-01', 'pack c unlock audit check');

  select today_events into v_after3 from public.home_attention_counts();
  if v_after3 <> v_before + 3 then
    raise exception '4b expected today_events=% (before % + 3), got %', v_before + 3, v_before, v_after3;
  end if;
end $$;

rollback;
reset role;

-- =========================================================================
-- 5. total_receivable == SUM(agent_outstanding()) & overdue60_amount
-- =========================================================================

begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

-- Baseline fixture equivalence (updated for 0062 D1 FIFO overdue60_amount):
--   Agent A has 300 MMK from 2020-01-15 (< today - 60) + 1200 MMK recent
--   (yesterday + today) - 100 payment - 50 write-off = 1350 outstanding;
--   FIFO overdue60 = 300 - 150 = 150 (after +200 write-off -> 0).
--   Agent B has today unpaid entry (900) -> NOT >60 days old.
--   Agent C has 0 outstanding.
--   Total = 2250, overdue60 = 150 -> 0 after +200 write-off.
do $$
declare
  v_got record;
  v_ref_sum bigint;
  v_agent_a bigint;
begin
  select * into v_got from public.home_attention_counts();
  select coalesce(sum(public.agent_outstanding(a.id)), 0)::bigint
    into v_ref_sum
    from public.agents a;
  v_agent_a := public.agent_outstanding('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa');

  if v_got.total_receivable is distinct from v_ref_sum then
    raise exception '5a total_receivable mismatch: got=% ref=%', v_got.total_receivable, v_ref_sum;
  end if;
  if v_got.overdue60_amount is distinct from 150 then
    raise exception '5b overdue60_amount mismatch: got=% expected=150 (agent_a=%)', v_got.overdue60_amount, v_agent_a;
  end if;

  -- Add a damage charge on Agent B (+500) and a write-off on Agent A (-200) and re-check equivalence.
  insert into public.damage_items (id, name, unit_price, destroys_bottle)
  values ('da610000-0000-4000-8000-000000000001', 'Cap', 500, false);
  insert into public.agent_damage_charges (agent_id, item_id, item_name, unit_price, qty, total, destroys_bottle)
  values ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 'da610000-0000-4000-8000-000000000001', 'Cap', 500, 1, 500, false);
  insert into public.write_offs (agent_id, amount, note)
  values ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 200, 'reduce overdue');

  select * into v_got from public.home_attention_counts();
  select coalesce(sum(public.agent_outstanding(a.id)), 0)::bigint
    into v_ref_sum
    from public.agents a;
  v_agent_a := public.agent_outstanding('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa');

  if v_got.total_receivable is distinct from v_ref_sum then
    raise exception '5c post-mutation total_receivable mismatch: got=% ref=%', v_got.total_receivable, v_ref_sum;
  end if;
  if v_got.overdue60_amount is distinct from 0 then
    raise exception '5d post-mutation overdue60_amount mismatch: got=% expected=0 (agent_a=%)', v_got.overdue60_amount, v_agent_a;
  end if;
end $$;

rollback;
reset role;

select '34_home_pack_c: all assertions passed';
