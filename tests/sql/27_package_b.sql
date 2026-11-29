-- 27_package_b.sql — Migration 0054: Package B (atomic entry/payment saves,
-- unified agent receipt, edit/delete OM notifications, payment rewrite
-- suppression during edit_daily_entry, and guard parity through RPC).
--
-- Fixture baseline (tests/fixture.sql):
--   owner    11111111-1111-4111-8111-111111111111
--   manager  22222222-2222-4222-8222-222222222222
--   staff    33333333-3333-4333-8333-333333333333
--   agentA   44444444-4444-4444-8444-444444444444 -> Agent A (aaaaaaaa-..., price 300, outstanding 1350)
--   agentB   55555555-5555-4555-8555-555555555555 -> Agent B (bbbbbbbb-..., price 300, outstanding 900)
--   Agent C  cccccccc-... (price 300, deposit 10 bottles, held 10, outstanding 0, unlinked)

-- =========================================================================
-- 1. Atomicity: when the linked payment insert fails inside
--    create_entry_with_payment, NO daily_entries row remains.
-- =========================================================================
begin;

-- Plant a test-only trigger on agent_payments that forces linked payment
-- inserts to fail (rolled back at end of this transaction).
create or replace function public._test_fail_linked_payment() returns trigger
language plpgsql as $$
begin
  if new.source_entry_id is not null then
    raise exception 'simulated_payment_failure: forced abort';
  end if;
  return new;
end $$;
create trigger _test_fail_linked_payment_trg
  before insert on public.agent_payments
  for each row execute function public._test_fail_linked_payment();

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);

-- Total cash 2000 > today charge 600 (2*300) -> tries to spawn old_debt payment -> fails!
select testkit.assert_error('simulated_payment_failure',
  $$select create_entry_with_payment(
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 2, 0, 300, 2000,
      '33333333-3333-4333-8333-333333333333', 'atomicity probe')$$);

reset role;
select testkit.assert_true(
  not exists (select 1 from daily_entries where notes = 'atomicity probe'),
  '1a: failed payment step rolls back daily_entries row atomically');

rollback;
reset role;

-- =========================================================================
-- 2. Allocation correctness via create_entry_with_payment:
--    exact, underpayment, overpayment (with & without old debt), bottle-only.
-- =========================================================================
begin;
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);

-- 2a: Exact payment (Agent A starts at outstanding 1350; deliver 5 = 1500, cash 1500)
select testkit.assert_true(
  (select (r ->> 'charge_today')::bigint = 1500
      and (r ->> 'paid_today')::bigint = 1500
      and (r ->> 'paid_old_debt')::bigint = 0
      and (r ->> 'overpayment')::bigint = 0
      and (r ->> 'new_outstanding')::bigint = 1350
      and not exists (select 1 from agent_payments where source_entry_id = (r ->> 'entry_id')::uuid)
     from (select create_entry_with_payment(
             'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 5, 0, 300, 1500,
             '33333333-3333-4333-8333-333333333333', 'exact') as r) t),
  '2a: exact payment spawns 0 linked payments and leaves old debt 1350 intact');

-- 2b: Underpayment (Agent A at 1350; deliver 4 = 1200, cash 500 -> new_outstanding 2050)
do $$
declare
  v_r jsonb;
  v_eid uuid;
begin
  v_r := create_entry_with_payment(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 4, 0, 300, 500,
    '33333333-3333-4333-8333-333333333333', 'underpay');
  v_eid := (v_r ->> 'entry_id')::uuid;
  perform testkit.assert_true(
    (v_r ->> 'charge_today')::bigint = 1200
    and (v_r ->> 'paid_today')::bigint = 500
    and (v_r ->> 'paid_old_debt')::bigint = 0
    and (v_r ->> 'overpayment')::bigint = 0
    and (v_r ->> 'new_outstanding')::bigint = 2050
    and not exists (select 1 from agent_payments where source_entry_id = v_eid),
    '2b: underpayment spawns 0 linked payments and adds unpaid 700 to outstanding');
end $$;

-- 2c: Overpayment WITH old debt (Agent A at 2050; deliver 2 = 600, cash 3000 ->
--     paid_today=600, paid_old_debt=2050 ('old_debt'), overpayment=350 ('regular'), new_outstanding=-350)
do $$
declare
  v_r jsonb;
  v_eid uuid;
begin
  v_r := create_entry_with_payment(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 2, 0, 300, 3000,
    '33333333-3333-4333-8333-333333333333', 'overpay with debt');
  v_eid := (v_r ->> 'entry_id')::uuid;
  perform testkit.assert_true(
    (v_r ->> 'charge_today')::bigint = 600
    and (v_r ->> 'paid_today')::bigint = 600
    and (v_r ->> 'paid_old_debt')::bigint = 2050
    and (v_r ->> 'overpayment')::bigint = 350
    and (v_r ->> 'new_outstanding')::bigint = -350
    and exists (select 1 from agent_payments
                 where source_entry_id = v_eid
                   and kind = 'old_debt' and amount = 2050)
    and exists (select 1 from agent_payments
                 where source_entry_id = v_eid
                   and kind = 'regular' and amount = 350),
    '2c: overpayment with old debt spawns old_debt=2050 + regular=350 and new_outstanding=-350');
end $$;

-- 2d: Overpayment WITHOUT old debt (Agent A now at -350; deliver 2 = 600, cash 1000 ->
--     paid_today=600, paid_old_debt=0, overpayment=400 ('regular'), new_outstanding=-750)
do $$
declare
  v_r jsonb;
  v_eid uuid;
begin
  v_r := create_entry_with_payment(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 2, 0, 300, 1000,
    '33333333-3333-4333-8333-333333333333', 'overpay no debt');
  v_eid := (v_r ->> 'entry_id')::uuid;
  perform testkit.assert_true(
    (v_r ->> 'charge_today')::bigint = 600
    and (v_r ->> 'paid_today')::bigint = 600
    and (v_r ->> 'paid_old_debt')::bigint = 0
    and (v_r ->> 'overpayment')::bigint = 400
    and (v_r ->> 'new_outstanding')::bigint = -750
    and not exists (select 1 from agent_payments
                     where source_entry_id = v_eid and kind = 'old_debt')
    and exists (select 1 from agent_payments
                 where source_entry_id = v_eid
                   and kind = 'regular' and amount = 400),
    '2d: overpayment without old debt spawns only regular=400 linked row');
end $$;

-- 2e: Bottle-only mode (delivered=0, returned=3, cash=0 -> 0 payments, balance unchanged -750)
do $$
declare
  v_r jsonb;
  v_eid uuid;
begin
  v_r := create_entry_with_payment(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 0, 3, 300, 0,
    '33333333-3333-4333-8333-333333333333', 'bottle only');
  v_eid := (v_r ->> 'entry_id')::uuid;
  perform testkit.assert_true(
    (v_r ->> 'charge_today')::bigint = 0
    and (v_r ->> 'paid_today')::bigint = 0
    and (v_r ->> 'paid_old_debt')::bigint = 0
    and (v_r ->> 'overpayment')::bigint = 0
    and (v_r ->> 'new_outstanding')::bigint = -750
    and not exists (select 1 from agent_payments where source_entry_id = v_eid),
    '2e: bottle-only save creates 0 payments and preserves balance');
end $$;

rollback;
reset role;

-- =========================================================================
-- 3. Unified agent receipt & standalone payment balance line:
--    * Entry with old-debt + overpayment -> EXACTLY ONE agent receipt with
--      plain Burmese split + new balance; OM delivery notice unchanged.
--    * Standalone payment (RPC & direct) -> ONE agent receipt with balance.
-- =========================================================================
begin;
update profiles set display_name = 'ဝန်ထမ်း ကိုထွန်း'
 where id = '33333333-3333-4333-8333-333333333333';
delete from notifications;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);

-- Agent A starts at outstanding 1350. Deliver 4 (1200), return 1, cash 3000 ->
-- today 1200, old_debt 1350, overpayment 450, new_outstanding -450.
select create_entry_with_payment(
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 4, 1, 300, 3000,
  '33333333-3333-4333-8333-333333333333', 'receipt test');

reset role;
select testkit.assert_true(
  (select count(*) from notifications
    where user_id = '44444444-4444-4444-8444-444444444444') = 1,
  '3a: agent receives EXACTLY ONE notification for an entry spawning 2 linked payments');

select testkit.assert_true(
  exists (select 1 from notifications
           where user_id = '44444444-4444-4444-8444-444444444444'
             and kind = 'receipt'
             and body like '%ပို့ 4 ဗူး%'
             and body like '%ပြန် 1 ဗူး%'
             and body like '%လက်ခံငွေ 3,000 ကျပ်%'
             and body like '%ယနေ့ကျသင့်ငွေ 1,200 ထဲက 1,200 ဆပ်%'
             and body like '%အကြွေးဟောင်း 1,350 ဆပ်%'
             and body like '%ကြိုတင်ငွေ 450%'
             and body like '%ကျန် 0 ကျပ် (ပိုပေးထားငွေ 450 ကျပ်)%'),
  '3b: unified agent receipt contains qty, total cash, plain split, and new balance');

select testkit.assert_true(
  exists (select 1 from notifications
           where user_id = '11111111-1111-4111-8111-111111111111'
             and kind = 'delivery'
             and body = 'Test Agent A — 4 ဗူး · 1,200 ကျပ် · လက်ခံသူ: ဝန်ထမ်း ကိုထွန်း'),
  '3c: OM delivery notification format is unchanged');

-- Standalone payment via create_standalone_payment on Agent B (outstanding 900, pay 1200 ->
-- splits old_debt 900 + regular 300 in one transaction, sends ONE agent receipt with balance).
delete from notifications;
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
select testkit.assert_true(
  (select (r ->> 'debt_part')::bigint = 900
      and (r ->> 'rest_part')::bigint = 300
      and (r ->> 'new_outstanding')::bigint = -300
     from (select create_standalone_payment(
             'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 1200, 'cash',
             '33333333-3333-4333-8333-333333333333', 'split pay') as r) t),
  '3d: create_standalone_payment splits old_debt=900 + regular=300 atomically');

reset role;
select testkit.assert_true(
  (select count(*) from notifications
    where user_id = '55555555-5555-4555-8555-555555555555'
      and kind = 'receipt'
      and body like '%1,200 ကျပ်%'
      and body like '%ကျန် 0 ကျပ် (ပိုပေးထားငွေ 300 ကျပ်)%') = 1
  and (select count(*) from notifications
        where user_id = '11111111-1111-4111-8111-111111111111'
          and kind = 'collection') = 1,
  '3e: standalone payment sends exactly ONE agent receipt with balance + ONE OM collection notice');

rollback;
reset role;

-- =========================================================================
-- 4. Edit & Delete notifications:
--    * edit_daily_entry -> ZERO payment/collection alerts, ONE OM edit
--      notice (before->after), ONE agent updated receipt (ပြင်ဆင်ပြီး).
--    * Delete entry (with pre-delete change_reason stamp) -> ZERO edit
--      notices, ONE OM entry_delete, ONE agent cancellation receipt with
--      post-cascade balance, ZERO payment_delete notices from cascade.
-- =========================================================================
begin;
update profiles set display_name = 'ဝန်ထမ်း ကိုထွန်း'
 where id = '33333333-3333-4333-8333-333333333333';

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);

-- Create entry with linked old_debt payment (Agent A starts 1350; deliver 5=1500, cash 2000 -> old_debt 500, bal 850)
do $$
declare
  v_res jsonb;
  v_eid uuid;
begin
  v_res := create_entry_with_payment(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 5, 0, 300, 2000,
    '33333333-3333-4333-8333-333333333333', 'to edit');
  v_eid := (v_res ->> 'entry_id')::uuid;
  perform set_config('wf.test_eid', v_eid::text, true);
end $$;

reset role;
delete from notifications;

-- Staff edits entry via edit_daily_entry: 5->6 bottles (1500->1800), cash 2000->2500 (rewrites old_debt 500->700)
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
select edit_daily_entry(
  current_setting('wf.test_eid')::uuid,
  6, 1, 2500,
  '33333333-3333-4333-8333-333333333333',
  'edited note',
  'ဗူးအရေအတွက် ပြင်'
);

reset role;
select testkit.assert_true(
  (select count(*) from notifications where kind in ('collection', 'payment_edit', 'payment_delete')) = 0,
  '4a: edit_daily_entry produces ZERO payment/collection notifications');

select testkit.assert_true(
  (select count(*) from notifications
    where user_id = '11111111-1111-4111-8111-111111111111'
      and kind = 'entry_edit'
      and priority = 'high'
      and body like '%Test Agent A%'
      and body like '%ဝန်ထမ်း ကိုထွန်း%'
      and body like '%ပို့ 5→6 ဗူး%'
      and body like '%ပြန် 0→1 ဗူး%'
      and body like '%ကျသင့်ငွေ 1,500→1,800 ကျပ်%'
      and body like '%လက်ခံငွေ 2,000→2,500 ကျပ်%') = 1
  and (select count(*) from notifications
        where user_id = '22222222-2222-4222-8222-222222222222'
          and kind = 'entry_edit') = 1,
  '4b: edit_daily_entry produces ONE OM entry_edit notice per OM member with before->after');

select testkit.assert_true(
  (select count(*) from notifications
    where user_id = '44444444-4444-4444-8444-444444444444') = 1
  and exists (select 1 from notifications
               where user_id = '44444444-4444-4444-8444-444444444444'
                 and kind = 'receipt'
                 and title like '%ပြင်ဆင်ပြီး%'
                 and body like '%ပို့ 6 ဗူး%'
                 and body like '%လက်ခံငွေ 2,500 ကျပ်%'
                 and body like '%ကျန် 650 ကျပ်%'),
  '4c: edit_daily_entry sends EXACTLY ONE agent updated receipt with new figures & balance');

-- Now test UI delete flow: stamp change_reason first, then DELETE daily_entries!
delete from notifications;
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
update daily_entries set change_reason = 'မှားထည့်မိ'
 where id = current_setting('wf.test_eid')::uuid;
delete from daily_entries where id = current_setting('wf.test_eid')::uuid;

reset role;
select testkit.assert_true(
  (select count(*) from notifications where kind in ('entry_edit', 'payment_delete', 'payment_edit')) = 0,
  '4d: pre-delete change_reason stamp + entry delete produces ZERO edit and ZERO cascade payment_delete notices');

select testkit.assert_true(
  (select count(*) from notifications
    where user_id = '11111111-1111-4111-8111-111111111111'
      and kind = 'entry_delete'
      and priority = 'high'
      and body like '%Test Agent A%'
      and body like '%ပို့ 6 ဗူး%'
      and body like '%လက်ခံငွေ 2,500 ကျပ်%'
      and body like '%မှားထည့်မိ%') = 1,
  '4e: delete entry produces ONE OM entry_delete notice with deleted total cash & reason');

select testkit.assert_true(
  (select count(*) from notifications
    where user_id = '44444444-4444-4444-8444-444444444444') = 1
  and exists (select 1 from notifications
               where user_id = '44444444-4444-4444-8444-444444444444'
                 and kind = 'receipt'
                 and title = 'မှတ်တမ်း ဖျက်သိမ်း'
                 and body like '%ကျန် 1,350 ကျပ်%'),
  '4f: delete entry sends ONE agent cancellation notice with exact post-cascade balance (1,350)');

rollback;
reset role;

-- =========================================================================
-- 5. Expenses & standalone payment edit/delete -> OM notice fires;
--    actor excluded; other OM member receives it.
-- =========================================================================
begin;
update profiles set display_name = 'မန်နေဂျာ ဒေါ်မေ'
 where id = '22222222-2222-4222-8222-222222222222';
delete from notifications;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-4222-8222-222222222222"}', true);

insert into expenses (id, expense_date, category_id, title, amount, notes)
values ('e5400000-0000-4000-8000-000000000001',
        (now() at time zone 'Asia/Yangon')::date,
        'dddddddd-dddd-4ddd-8ddd-dddddddddddd',
        'ဓာတ်ဆီဖိုး', 15000, null);

update expenses
   set amount = 18000, change_reason = 'ဘောက်ချာအမှန်'
 where id = 'e5400000-0000-4000-8000-000000000001';

reset role;
select testkit.assert_true(
  (select count(*) from notifications
    where user_id = '11111111-1111-4111-8111-111111111111'
      and kind = 'expense_edit'
      and body like '%ဓာတ်ဆီဖိုး%'
      and body like '%မန်နေဂျာ ဒေါ်မေ%'
      and body like '%15,000→18,000 ကျပ်%') = 1
  and (select count(*) from notifications
        where user_id = '22222222-2222-4222-8222-222222222222'
          and kind = 'expense_edit') = 0,
  '5a: manager expense edit notifies owner with before->after and excludes actor');

delete from notifications;
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-4222-8222-222222222222"}', true);
-- Pre-delete change_reason stamp + delete
update expenses set change_reason = 'ထပ်နေ၍ ဖျက်'
 where id = 'e5400000-0000-4000-8000-000000000001';
delete from expenses where id = 'e5400000-0000-4000-8000-000000000001';

reset role;
select testkit.assert_true(
  (select count(*) from notifications where kind = 'expense_edit') = 0
  and (select count(*) from notifications
        where user_id = '11111111-1111-4111-8111-111111111111'
          and kind = 'expense_delete'
          and body like '%ဓာတ်ဆီဖိုး%'
          and body like '%18,000 ကျပ်%'
          and body like '%ထပ်နေ၍ ဖျက်%') = 1
  and (select count(*) from notifications
        where user_id = '22222222-2222-4222-8222-222222222222') = 0,
  '5b: manager expense delete notifies owner only (actor excluded, no false edit on stamp)');

-- Standalone payment edit & delete notify OM (actor excluded)
delete from notifications;
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-4222-8222-222222222222"}', true);
insert into agent_payments (id, payment_date, agent_id, amount, method)
values ('e5400000-0000-4000-8000-000000000002',
        (now() at time zone 'Asia/Yangon')::date,
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 500, 'cash');
update agent_payments set amount = 700, change_reason = 'ငွေပြင်'
 where id = 'e5400000-0000-4000-8000-000000000002';
update agent_payments set change_reason = 'ဖျက်သိမ်း'
 where id = 'e5400000-0000-4000-8000-000000000002';
delete from agent_payments where id = 'e5400000-0000-4000-8000-000000000002';

reset role;
select testkit.assert_true(
  (select count(*) from notifications
    where user_id = '11111111-1111-4111-8111-111111111111'
      and kind = 'payment_edit' and body like '%500→700 ကျပ်%') = 1
  and (select count(*) from notifications
        where user_id = '11111111-1111-4111-8111-111111111111'
          and kind = 'payment_delete' and body like '%700 ကျပ်%') = 1
  and (select count(*) from notifications
        where user_id = '22222222-2222-4222-8222-222222222222'
          and kind in ('payment_edit', 'payment_delete')) = 0,
  '5c: standalone payment edit & delete notify other OM members and exclude actor');

rollback;
reset role;

-- =========================================================================
-- 6. Guards still fire through create_entry_with_payment:
--    deposit_limit, agent_inactive, invalid_receiver, same_day_only
--    (non-owner backdate), and month_locked (even owner).
-- =========================================================================
begin;

-- 6a: Deposit cap on Agent C (holds 10/10 deposit bottles)
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
select testkit.assert_error('deposit_limit',
  $$select create_entry_with_payment(
      'cccccccc-cccc-4ccc-8ccc-cccccccccccc', 1, 0, 300, 300,
      '33333333-3333-4333-8333-333333333333', null)$$);

-- 6b: invalid_receiver (agent profile is not eligible)
select testkit.assert_error('invalid_receiver',
  $$select create_entry_with_payment(
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 1, 0, 300, 300,
      '44444444-4444-4444-8444-444444444444', null)$$);

-- 6c: non-owner backdated insert fails same_day_only
select testkit.assert_error('same_day_only',
  $$select create_entry_with_payment(
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 1, 0, 300, 300,
      '33333333-3333-4333-8333-333333333333', null,
      ((now() at time zone 'Asia/Yangon')::date - 1))$$);

-- 6d: agent_inactive rejected
reset role;
update agents set active = false where id = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
select testkit.assert_error('agent_inactive',
  $$select create_entry_with_payment(
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 1, 0, 300, 300,
      '33333333-3333-4333-8333-333333333333', null)$$);

-- 6e: month_locked rejected EVEN for Owner (2020-01-01 is locked in fixture)
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select testkit.assert_error('month_locked',
  $$select create_entry_with_payment(
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 1, 0, 300, 300,
      '11111111-1111-4111-8111-111111111111', null, date '2020-01-15')$$);

-- 6f: Owner backdate to unlocked yesterday succeeds!
select testkit.assert_true(
  (create_entry_with_payment(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 1, 0, 300, 300,
    '11111111-1111-4111-8111-111111111111', 'owner backdate',
    ((now() at time zone 'Asia/Yangon')::date - 1)) ->> 'entry_id') is not null,
  '6f: owner backdate to unlocked date succeeds through create_entry_with_payment');

-- 6g: Spoofed p_unit_price (0 and 999999) is ignored; agents.default_unit_price (300) wins
--     for both charge_today and the booked daily_entries.unit_price / amount.
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
do $$
declare
  v_r0   jsonb;
  v_id0  uuid;
  v_rhi  jsonb;
  v_idhi uuid;
begin
  v_r0 := create_entry_with_payment(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 2, 0, 0, 600,
    '33333333-3333-4333-8333-333333333333', 'spoof zero price');
  v_id0 := (v_r0 ->> 'entry_id')::uuid;
  perform testkit.assert_true(
    (v_r0 ->> 'charge_today')::bigint = 600
    and (v_r0 ->> 'paid_today')::bigint = 600
    and exists (select 1 from daily_entries
                 where id = v_id0 and unit_price = 300 and amount = 600),
    '6g-1: spoofed p_unit_price=0 is ignored; agents.default_unit_price (300) is booked');

  v_rhi := create_entry_with_payment(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 2, 0, 999999, 600,
    '33333333-3333-4333-8333-333333333333', 'spoof huge price');
  v_idhi := (v_rhi ->> 'entry_id')::uuid;
  perform testkit.assert_true(
    (v_rhi ->> 'charge_today')::bigint = 600
    and (v_rhi ->> 'paid_today')::bigint = 600
    and exists (select 1 from daily_entries
                 where id = v_idhi and unit_price = 300 and amount = 600),
    '6g-2: spoofed p_unit_price=999999 is ignored; agents.default_unit_price (300) is booked');
end $$;

rollback;
reset role;

select '27_package_b: all assertions passed';
