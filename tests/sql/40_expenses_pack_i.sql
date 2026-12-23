-- 40_expenses_pack_i.sql — Fix Pack I (migration 0067) DB rules:
--   I-A (I2)  — delete_expense() atomic RPC (OM gate, settlement lock, same-day,
--               month-lock, >= 2 char reason, audit + delete notification)
--   I-B (I3)  — Reserved auto-booked category ('ဗူးအပေါင် ဈေးကွာ') cannot be
--               renamed/deleted on expense_categories or used on manual expenses;
--               close-out settlement expense with source_settlement_id still works
--   I-C (I6)  — expenses_amount_positive validated, expenses_amount_check dropped,
--               expenses_title_nonblank, client_request_id immutable,
--               guard_expense_change_reason() >= 2 chars + notes coverage
--   I-D (I5)  — create_expense() OM gate, required category, idempotent replay
--               via client_request_id, owner-only backdate; 15-min cross-OM
--               check_recent_duplicate_expense_any()
--   I-E (I15) — notify_on_expense_change() includes category & notes change details
--   I-F (I9)  — Descending composite indexes exist on public.expenses

-- =========================================================================
-- 1. Grants, ACLs, indexes, and constraint metadata (I-C, I-D, I-F)
-- =========================================================================
begin;

select testkit.assert_true(
  has_function_privilege('authenticated', 'public.create_expense(text,bigint,uuid,text,date,uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.create_expense(text,bigint,uuid,text,date,uuid)', 'EXECUTE')
  and not has_function_privilege('public', 'public.create_expense(text,bigint,uuid,text,date,uuid)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.check_recent_duplicate_expense_any(text,bigint,date)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.check_recent_duplicate_expense_any(text,bigint,date)', 'EXECUTE')
  and not has_function_privilege('public', 'public.check_recent_duplicate_expense_any(text,bigint,date)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.delete_expense(uuid,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.delete_expense(uuid,text)', 'EXECUTE')
  and not has_function_privilege('public', 'public.delete_expense(uuid,text)', 'EXECUTE'),
  '1a: Pack I RPCs granted to authenticated only');

select testkit.assert_true(
  not has_function_privilege('authenticated', 'public.guard_reserved_expense_category()', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.guard_manual_auto_category()', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.guard_expense_change_reason()', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.notify_on_expense_change()', 'EXECUTE'),
  '1b: trigger functions remain revoked from authenticated');

select testkit.assert_true(
  exists (
    select 1 from pg_constraint con
    join pg_class c on c.oid = con.conrelid
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public' and c.relname = 'expenses'
      and con.conname = 'expenses_amount_positive' and con.convalidated = true
  )
  and not exists (
    select 1 from pg_constraint con
    join pg_class c on c.oid = con.conrelid
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public' and c.relname = 'expenses'
      and con.conname = 'expenses_amount_check'
  )
  and exists (
    select 1 from pg_indexes
    where schemaname = 'public' and tablename = 'expenses'
      and indexname = 'expenses_date_created_desc_idx'
  )
  and exists (
    select 1 from pg_indexes
    where schemaname = 'public' and tablename = 'expenses'
      and indexname = 'expenses_created_desc_idx'
  ),
  '1c: expenses_amount_positive validated, legacy check dropped, composite indexes exist');

-- Staff & agent blocked (42501) on all 3 RPCs.
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
do $$
declare v_state text;
begin
  begin
    perform public.create_expense('Fuel', 1000, 'dddddddd-dddd-4ddd-8ddd-dddddddddddd');
    raise exception 'expected forbidden';
  exception when others then v_state := sqlstate;
  end;
  perform testkit.assert_true(v_state = '42501', '1d: staff blocked on create_expense');

  begin
    perform * from public.check_recent_duplicate_expense_any('Fuel', 1000, (now() at time zone 'Asia/Yangon')::date);
    raise exception 'expected forbidden';
  exception when others then v_state := sqlstate;
  end;
  perform testkit.assert_true(v_state = '42501', '1e: staff blocked on check_recent_duplicate_expense_any');

  begin
    perform public.delete_expense('e0000000-0000-4000-8000-000000000004', 'trying');
    raise exception 'expected forbidden';
  exception when others then v_state := sqlstate;
  end;
  perform testkit.assert_true(v_state = '42501', '1f: staff blocked on delete_expense');
end $$;

select set_config('request.jwt.claims', '{"sub":"44444444-4444-4444-8444-444444444444"}', true);
do $$
declare v_state text;
begin
  begin
    perform public.create_expense('Fuel', 1000, 'dddddddd-dddd-4ddd-8ddd-dddddddddddd');
    raise exception 'expected forbidden';
  exception when others then v_state := sqlstate;
  end;
  perform testkit.assert_true(v_state = '42501', '1g: agent blocked on create_expense');
end $$;

rollback;
reset role;

-- =========================================================================
-- 2. I-B: Reserved auto-booked category protection ('ဗူးအပေါင် ဈေးကွာ')
-- =========================================================================
begin;

-- Ensure reserved category exists in fixture DB for this test.
insert into public.expense_categories (name)
values ('ဗူးအပေါင် ဈေးကွာ')
on conflict (name) do nothing;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

select testkit.assert_error('reserved_category_immutable',
  $$update public.expense_categories
       set name = 'renamed'
     where name = 'ဗူးအပေါင် ဈေးကွာ'$$);

select testkit.assert_error(
  'new row for relation "expense_categories" violates check constraint "expense_categories_name_nonblank"',
  $$insert into public.expense_categories (name) values ('   ')$$);

select testkit.assert_error('auto_category_reserved',
  $$insert into public.expenses (expense_date, category_id, title, amount)
    values (
      (now() at time zone 'Asia/Yangon')::date,
      (select id from public.expense_categories where name = 'ဗူးအပေါင် ဈေးကွာ'),
      'Manual fake closeout',
      5000
    )$$);

select testkit.assert_error('auto_category_reserved',
  $$select public.create_expense(
      'Manual via RPC',
      5000,
      (select id from public.expense_categories where name = 'ဗူးအပေါင် ဈေးကွာ')
    )$$);

-- Changing an ordinary expense into the reserved category is also rejected.
insert into public.expenses (id, expense_date, category_id, title, amount)
values (
  'e6700000-0000-4000-8000-000000000001',
  (now() at time zone 'Asia/Yangon')::date,
  'dddddddd-dddd-4ddd-8ddd-dddddddddddd',
  'Normal diesel',
  15000
);

select testkit.assert_error('auto_category_reserved',
  $$update public.expenses
       set category_id = (select id from public.expense_categories where name = 'ဗူးအပေါင် ဈေးကွာ'),
           change_reason = 'try switching'
     where id = 'e6700000-0000-4000-8000-000000000001'$$);

rollback;
reset role;

-- =========================================================================
-- 3. I-C & I-E: Validation, change_reason >= 2 + notes, client_request_id
--               immutability, and enriched edit notifications
-- =========================================================================
begin;

insert into public.expense_categories (id, name)
values ('eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee', 'စမ်းသပ် ပြုပြင်မှု')
on conflict do nothing;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-4222-8222-222222222222"}', true);

-- Blank title blocked on direct insert.
select testkit.assert_error(
  'new row for relation "expenses" violates check constraint "expenses_title_nonblank"',
  $$insert into public.expenses (expense_date, category_id, title, amount)
    values ((now() at time zone 'Asia/Yangon')::date, 'dddddddd-dddd-4ddd-8ddd-dddddddddddd', '   ', 2000)$$);

-- Create via RPC with client_request_id.
do $$
declare
  v_req uuid := 'a6700000-0000-4000-8000-000000000001';
  v_row public.expenses%rowtype;
begin
  v_row := public.create_expense(
    'ကားဆီဖိုး', 25000, 'dddddddd-dddd-4ddd-8ddd-dddddddddddd',
    'မူလမှတ်ချက်', (now() at time zone 'Asia/Yangon')::date, v_req
  );
  perform testkit.assert_true(v_row.id is not null and v_row.amount = 25000, '3a: create_expense inserts row');

  -- Replay same client_request_id returns exact same row id.
  perform testkit.assert_true(
    (public.create_expense(
      'ကားဆီဖိုး', 25000, 'dddddddd-dddd-4ddd-8ddd-dddddddddddd',
      'မူလမှတ်ချက်', (now() at time zone 'Asia/Yangon')::date, v_req
    )).id = v_row.id,
    '3b: idempotent replay returns same expense id'
  );
end $$;

-- 1-char change_reason rejected on amount edit AND on notes-only edit.
select testkit.assert_error('change_reason_required',
  $$update public.expenses
       set amount = 26000, change_reason = 'x'
     where client_request_id = 'a6700000-0000-4000-8000-000000000001'$$);

select testkit.assert_error('change_reason_required',
  $$update public.expenses
       set notes = 'မှတ်ချက်ပြင်', change_reason = 'x'
     where client_request_id = 'a6700000-0000-4000-8000-000000000001'$$);

-- client_request_id immutable on update.
select testkit.assert_error('client_request_id_immutable',
  $$update public.expenses
       set client_request_id = 'a6700000-0000-4000-8000-000000000099',
           change_reason = 'try rewrite req id'
     where client_request_id = 'a6700000-0000-4000-8000-000000000001'$$);

-- Valid category + notes update succeeds and emits enriched OM notification (I-E).
update public.expenses
   set category_id = 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
       notes = 'ကားအမှတ် ၃A',
       change_reason = 'အမျိုးအစား မှားရွေးမိ၍ ပြင်'
 where client_request_id = 'a6700000-0000-4000-8000-000000000001';

reset role;
select testkit.assert_true(
  exists (
    select 1 from public.notifications
     where user_id = '11111111-1111-4111-8111-111111111111'
       and kind = 'expense_edit'
       and body like '%စမ်းသပ် ပြုပြင်မှု%'
       and body like '%မှတ်ချက် ပြင်ဆင်%'
       and body like '%အမျိုးအစား မှားရွေးမိ၍ ပြင်%'
  ),
  '3c: expense_edit notification includes category diff, notes indicator, and reason');

rollback;
reset role;

-- =========================================================================
-- 4. I-D: Validation, owner-only backdate, and 15-min cross-OM duplicate check
-- =========================================================================
begin;

set local role authenticated;
-- Manager cannot backdate; validation errors fire cleanly.
select set_config('request.jwt.claims', '{"sub":"22222222-2222-4222-8222-222222222222"}', true);

select testkit.assert_error('invalid_title',
  $$select public.create_expense('  ', 5000, 'dddddddd-dddd-4ddd-8ddd-dddddddddddd')$$);

select testkit.assert_error('invalid_amount',
  $$select public.create_expense('ဒီဇယ်', 0, 'dddddddd-dddd-4ddd-8ddd-dddddddddddd')$$);

select testkit.assert_error('category_required',
  $$select public.create_expense('ဒီဇယ်', 5000, null)$$);

select testkit.assert_error('same_day_only',
  $$select public.create_expense(
      'ဒီဇယ်', 5000, 'dddddddd-dddd-4ddd-8ddd-dddddddddddd',
      null, (now() at time zone 'Asia/Yangon')::date - 1
    )$$);

select testkit.assert_error('future_date_not_allowed',
  $$select public.create_expense(
      'ဒီဇယ်', 5000, 'dddddddd-dddd-4ddd-8ddd-dddddddddddd',
      null, (now() at time zone 'Asia/Yangon')::date + 1
    )$$);

-- Manager creates today's expense.
select public.create_expense(
  '  ကားဘီးဖာ  ', 18000, 'dddddddd-dddd-4ddd-8ddd-dddddddddddd',
  'လမ်းဘေးဆိုင်', (now() at time zone 'Asia/Yangon')::date, null
);

-- Owner sees duplicate warning across OM (case/whitespace normalized) and can backdate.
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

select testkit.assert_true(
  exists (
    select 1
      from public.check_recent_duplicate_expense_any(
             'ကားဘီးဖာ', 18000, (now() at time zone 'Asia/Yangon')::date
           )
     where found = true and created_at is not null and creator_display is not null
  ),
  '4a: cross-OM 15-min duplicate check detects matching expense');

select testkit.assert_true(
  exists (
    select 1
      from public.check_recent_duplicate_expense_any(
             'ကားဘီးဖာ', 19000, (now() at time zone 'Asia/Yangon')::date
           )
     where found = false
  ),
  '4b: non-matching amount returns found = false');

do $$
declare v_back public.expenses%rowtype;
begin
  v_back := public.create_expense(
    'မနေ့က ဒီဇယ်', 40000, 'dddddddd-dddd-4ddd-8ddd-dddddddddddd',
    null, (now() at time zone 'Asia/Yangon')::date - 1, null
  );
  perform testkit.assert_true(
    v_back.expense_date = (now() at time zone 'Asia/Yangon')::date - 1,
    '4c: primary owner backdate succeeds via create_expense'
  );
end $$;

rollback;
reset role;

-- =========================================================================
-- 5. I-A: Atomic public.delete_expense(p_expense_id, p_reason)
-- =========================================================================
begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

-- Missing ID -> expense_not_found.
select testkit.assert_error('expense_not_found',
  $$select public.delete_expense('e6700000-0000-4000-8000-999999999999', 'valid reason')$$);

-- Past-day expense -> same_day_only (even for Owner!).
select testkit.assert_error('same_day_only',
  $$select public.delete_expense('e0000000-0000-4000-8000-000000000004', 'past delete try')$$);

-- Create a fresh same-day expense.
insert into public.expenses (id, expense_date, category_id, title, amount)
values (
  'e6700000-0000-4000-8000-000000000050',
  (now() at time zone 'Asia/Yangon')::date,
  'dddddddd-dddd-4ddd-8ddd-dddddddddddd',
  'မှားထည့်မိသော စရိတ်',
  12000
);

-- Short (< 2 chars) reason rejected without mutating change_reason.
select testkit.assert_error('change_reason_required',
  $$select public.delete_expense('e6700000-0000-4000-8000-000000000050', 'x')$$);

select testkit.assert_true(
  (select change_reason from public.expenses where id = 'e6700000-0000-4000-8000-000000000050') is null,
  '5a: rejected delete_expense leaves row untouched');

-- Valid delete_expense succeeds atomically, logs reason in delete audit, notifies OM.
select set_config('request.jwt.claims', '{"sub":"22222222-2222-4222-8222-222222222222"}', true);
select public.delete_expense('e6700000-0000-4000-8000-000000000050', 'နှစ်ခါ ထပ်ထည့်မိ၍ ဖျက်');

reset role;
select testkit.assert_true(
  not exists (select 1 from public.expenses where id = 'e6700000-0000-4000-8000-000000000050')
  and exists (
    select 1 from public.audit_log
     where table_name = 'expenses'
       and row_id = 'e6700000-0000-4000-8000-000000000050'
       and action = 'delete'
       and old_data->>'change_reason' = 'နှစ်ခါ ထပ်ထည့်မိ၍ ဖျက်'
  )
  and exists (
    select 1 from public.notifications
     where user_id = '11111111-1111-4111-8111-111111111111'
       and kind = 'expense_delete'
       and body like '%နှစ်ခါ ထပ်ထည့်မိ၍ ဖျက်%'
  )
  and not exists (
    select 1 from public.notifications
     where kind = 'expense_edit'
       and tag = 'expense_edit:e6700000-0000-4000-8000-000000000050'
  ),
  '5b: delete_expense removes row, logs delete with reason, sends only delete notice');

-- Month lock blocks delete_expense even for Owner on same day.
insert into public.expenses (id, expense_date, category_id, title, amount, created_by)
values (
  'e6700000-0000-4000-8000-000000000051',
  (now() at time zone 'Asia/Yangon')::date,
  'dddddddd-dddd-4ddd-8ddd-dddddddddddd',
  'Locked month exp',
  9000,
  '11111111-1111-4111-8111-111111111111'
);

insert into public.month_locks (month, locked_by)
values (
  date_trunc('month', (now() at time zone 'Asia/Yangon')::date)::date,
  '11111111-1111-4111-8111-111111111111'
);

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select testkit.assert_error('month_locked',
  $$select public.delete_expense('e6700000-0000-4000-8000-000000000051', 'locked delete try')$$);

rollback;
reset role;

-- =========================================================================
-- 6. I-A + I-B: Settlement auto-booked expense still created by closeout
--               AND blocked from delete_expense()
-- =========================================================================
begin;

insert into public.expense_categories (name)
values ('ဗူးအပေါင် ဈေးကွာ')
on conflict (name) do nothing;

insert into public.agents (id, name, code, default_unit_price, deposit_per_bottle)
values ('a6700000-0000-4000-8000-000000000060', 'Closeout Exp Agent', 'CEA-67', 500, 10000);

insert into public.agent_deposits (agent_id, deposit_date, bottles, price_per_bottle, amount, note, created_by)
values (
  'a6700000-0000-4000-8000-000000000060',
  (now() at time zone 'Asia/Yangon')::date,
  5, 10000, 50000, 'opening', '11111111-1111-4111-8111-111111111111'
);

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

-- Price rose from 10,000 -> 12,000 -> finalize_closeout books auto expense in 'ဗူးအပေါင် ဈေးကွာ'.
select public.finalize_closeout('a6700000-0000-4000-8000-000000000060', 0, 12000, 'close test');

select testkit.assert_true(
  exists (
    select 1
      from public.expenses e
      join public.expense_categories c on c.id = e.category_id
     where e.source_settlement_id is not null
       and c.name = 'ဗူးအပေါင် ဈေးကွာ'
       and e.amount = 10000
  ),
  '6a: finalize_closeout still books auto expense into reserved category');

select testkit.assert_error('settlement_expense_immutable',
  $$select public.delete_expense(
      (select id from public.expenses where source_settlement_id is not null order by created_at desc limit 1),
      'try deleting closeout expense'
    )$$);

rollback;
reset role;

select '40_expenses_pack_i: all assertions passed';
