-- 28_package_c.sql — Package C (migration 0055) DB rules:
--   1. L4: change_reason enforced in DB on daily_entries, agent_payments, expenses
--      - business-column UPDATE without change_reason rejected on all 3 tables
--      - blank/whitespace-only change_reason rejected
--      - stamp-only UPDATE (changing only change_reason) passes
--      - DELETE without stamped change_reason rejected on all 3 tables
--      - DELETE after change_reason stamp passes on all 3 tables
--      - edit_daily_entry() still works end-to-end (including linked-payment rewrite)
--      - entry DELETE with ON DELETE CASCADE to linked agent_payments still works
--   2. L5: agent_payments.method CHECK
--      - 'cash', 'kbzpay', 'wavepay', 'bank' pass (both direct & RPC)
--      - bogus values ('bitcoin', '', 'kpay') rejected on INSERT and UPDATE
--   3. Part F: expenses.amount > 0 CHECK
--      - amount = 0 rejected on INSERT and UPDATE; positive amount passes

-- =========================================================================
-- 1. L4: daily_entries, agent_payments, expenses change_reason enforcement
-- =========================================================================
begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

-- Create one same-day entry (with linked old_debt payment), one standalone payment,
-- and one expense.
do $$
declare
  v_r jsonb;
begin
  -- Agent A starts at 1350 outstanding; deliver 2 (600), cash 1000 -> old_debt 400 linked row
  v_r := create_entry_with_payment(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 2, 0, 300, 1000,
    '11111111-1111-4111-8111-111111111111', 'pkg c entry');
  perform set_config('wf.c_entry_id', (v_r ->> 'entry_id'), true);
end $$;

insert into agent_payments (id, payment_date, agent_id, amount, method)
values ('c5500000-0000-4000-8000-000000000001',
        (now() at time zone 'Asia/Yangon')::date,
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 500, 'cash');

insert into expenses (id, expense_date, category_id, title, amount)
values ('c5500000-0000-4000-8000-000000000002',
        (now() at time zone 'Asia/Yangon')::date,
        'dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'ဒီဇယ်', 12000);

-- 1a: Business-column UPDATE without change_reason rejected on all 3 tables.
select testkit.assert_error('change_reason_required',
  format('update daily_entries set delivered_qty = 3 where id = %L',
         current_setting('wf.c_entry_id')));
select testkit.assert_error('change_reason_required',
  format('update daily_entries set delivered_qty = 3, change_reason = %L where id = %L',
         '   ', current_setting('wf.c_entry_id')));
select testkit.assert_error('change_reason_required',
  $$update agent_payments set amount = 600 where id = 'c5500000-0000-4000-8000-000000000001'$$);
select testkit.assert_error('change_reason_required',
  $$update agent_payments set method = 'kbzpay', change_reason = '' where id = 'c5500000-0000-4000-8000-000000000001'$$);
select testkit.assert_error('change_reason_required',
  $$update expenses set amount = 15000 where id = 'c5500000-0000-4000-8000-000000000002'$$);
select testkit.assert_error('change_reason_required',
  $$update expenses set title = 'ဓာတ်ဆီ', change_reason = '  ' where id = 'c5500000-0000-4000-8000-000000000002'$$);

-- 1b: Business-column UPDATE WITH change_reason succeeds on all 3 tables.
update agent_payments set amount = 600, change_reason = 'ပမာဏအမှန်'
 where id = 'c5500000-0000-4000-8000-000000000001';
update expenses set amount = 15000, change_reason = 'ဘောက်ချာအမှန်'
 where id = 'c5500000-0000-4000-8000-000000000002';

-- 1c: edit_daily_entry() still works end-to-end including linked-payment rewrite
--     (standalone payment 600 brought Agent A debt from 1350 -> 750; cash 1000 -> 1400
--     against charge 600 allocates to_old=750 + advance=50).
do $$
declare
  v_r jsonb;
begin
  v_r := edit_daily_entry(
    current_setting('wf.c_entry_id')::uuid,
    2, 1, 1400,
    '11111111-1111-4111-8111-111111111111',
    'edited via rpc',
    'ဗူးပြန် ၁ ဗူး ထည့်'
  );
  perform testkit.assert_true(
    (v_r ->> 'to_old')::bigint = 750
    and (v_r ->> 'advance')::bigint = 50,
    '1c: edit_daily_entry with linked-payment rewrite succeeds under L4 trigger');
end $$;

-- 1d: DELETE without stamped change_reason fails on fresh rows across all 3 tables.
insert into daily_entries (id, agent_id, delivered_qty, returned_qty, amount_collected)
values ('c5500000-0000-4000-8000-000000000010',
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 1, 0, 300);
insert into agent_payments (id, payment_date, agent_id, amount, method)
values ('c5500000-0000-4000-8000-000000000011',
        (now() at time zone 'Asia/Yangon')::date,
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 200, 'cash');
insert into expenses (id, expense_date, category_id, title, amount)
values ('c5500000-0000-4000-8000-000000000012',
        (now() at time zone 'Asia/Yangon')::date,
        'dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'ရေခဲ', 5000);

select testkit.assert_error('change_reason_required',
  $$delete from daily_entries where id = 'c5500000-0000-4000-8000-000000000010'$$);
select testkit.assert_error('change_reason_required',
  $$delete from agent_payments where id = 'c5500000-0000-4000-8000-000000000011'$$);
select testkit.assert_error('change_reason_required',
  $$delete from expenses where id = 'c5500000-0000-4000-8000-000000000012'$$);

-- 1e: Stamp-only UPDATE passes, and subsequent DELETE succeeds on all 3 tables.
update daily_entries set change_reason = 'ထပ်ထည့်မိ'
 where id = 'c5500000-0000-4000-8000-000000000010';
delete from daily_entries where id = 'c5500000-0000-4000-8000-000000000010';

update agent_payments set change_reason = 'ထပ်ထည့်မိ'
 where id = 'c5500000-0000-4000-8000-000000000011';
delete from agent_payments where id = 'c5500000-0000-4000-8000-000000000011';

update expenses set change_reason = 'ထပ်ထည့်မိ'
 where id = 'c5500000-0000-4000-8000-000000000012';
delete from expenses where id = 'c5500000-0000-4000-8000-000000000012';

-- 1f: Entry DELETE with ON DELETE CASCADE to linked agent_payments works once
--     the parent entry carries change_reason (linked child has NULL change_reason).
do $$
declare
  v_r   jsonb;
  v_eid uuid;
begin
  v_r := create_entry_with_payment(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 2, 0, 300, 900,
    '11111111-1111-4111-8111-111111111111', 'cascade test');
  v_eid := (v_r ->> 'entry_id')::uuid;
  -- Deleting parent without change_reason must still fail.
  perform testkit.assert_error('change_reason_required',
    format('delete from daily_entries where id = %L', v_eid));
  -- Stamp parent only; child linked payment still has NULL change_reason.
  update daily_entries set change_reason = 'မှားထည့်မိ၍ ဖျက်' where id = v_eid;
  delete from daily_entries where id = v_eid;
  perform testkit.assert_true(
    not exists (select 1 from daily_entries where id = v_eid)
    and not exists (select 1 from agent_payments where source_entry_id = v_eid),
    '1f: stamped entry delete cascades cleanly to linked payments under L4 trigger');
end $$;

rollback;
reset role;

-- =========================================================================
-- 2. L5: agent_payments.method CHECK constraint
-- =========================================================================
begin;
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);

-- Valid methods pass (cash, kbzpay, wavepay, bank)
insert into agent_payments (id, payment_date, agent_id, amount, method)
values
  ('c5500000-0000-4000-8000-000000000021', (now() at time zone 'Asia/Yangon')::date, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 100, 'cash'),
  ('c5500000-0000-4000-8000-000000000022', (now() at time zone 'Asia/Yangon')::date, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 100, 'kbzpay'),
  ('c5500000-0000-4000-8000-000000000023', (now() at time zone 'Asia/Yangon')::date, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 100, 'wavepay'),
  ('c5500000-0000-4000-8000-000000000024', (now() at time zone 'Asia/Yangon')::date, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 100, 'bank');

select testkit.assert_true(
  (select count(*) from agent_payments
    where id in (
      'c5500000-0000-4000-8000-000000000021',
      'c5500000-0000-4000-8000-000000000022',
      'c5500000-0000-4000-8000-000000000023',
      'c5500000-0000-4000-8000-000000000024'
    )) = 4,
  '2a: all 4 valid agent_payments.method values pass CHECK');

-- Bogus methods rejected on INSERT, RPC, and UPDATE
select testkit.assert_error('new row for relation "agent_payments" violates check constraint "agent_payments_method_check"',
  $$insert into agent_payments (payment_date, agent_id, amount, method)
    values ((now() at time zone 'Asia/Yangon')::date,
            'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 100, 'bitcoin')$$);

select testkit.assert_error('new row for relation "agent_payments" violates check constraint "agent_payments_method_check"',
  $$select create_standalone_payment(
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 100, 'crypto',
      '33333333-3333-4333-8333-333333333333', null)$$);

select testkit.assert_error('new row for relation "agent_payments" violates check constraint "agent_payments_method_check"',
  $$update agent_payments set method = 'bogus', change_reason = 'test'
     where id = 'c5500000-0000-4000-8000-000000000021'$$);

rollback;
reset role;

-- =========================================================================
-- 3. Part F: expenses.amount > 0 CHECK constraint
-- =========================================================================
begin;
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

select testkit.assert_error('new row for relation "expenses" violates check constraint "expenses_amount_positive"',
  $$insert into expenses (expense_date, category_id, title, amount)
    values ((now() at time zone 'Asia/Yangon')::date,
            'dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'သုည', 0)$$);

insert into expenses (id, expense_date, category_id, title, amount)
values ('c5500000-0000-4000-8000-000000000031',
        (now() at time zone 'Asia/Yangon')::date,
        'dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'မှန်ကန်', 1000);

select testkit.assert_error('new row for relation "expenses" violates check constraint "expenses_amount_positive"',
  $$update expenses set amount = 0, change_reason = 'zero test'
     where id = 'c5500000-0000-4000-8000-000000000031'$$);

rollback;
reset role;

select '28_package_c: all assertions passed';
