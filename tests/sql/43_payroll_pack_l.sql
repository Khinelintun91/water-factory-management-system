-- 43_payroll_pack_l.sql — Migration 0070: Fix Pack L (Payroll Hardening).
--
-- Verifies Owner-approved decisions (Q1=A, Q2=A, Q3=A):
--   1. L1: Paid-month bonuses cannot be inserted/updated/deleted (DB trigger + RPC);
--          repaid advances cannot be updated or deleted (closes ON DELETE CASCADE hole).
--   2. L2 & L4: Strict YYYY-(01..12) month check ('2026-99' -> invalid_month),
--          advances installment <= amount, guard_no_self_payroll rejects agent &
--          inactive staff targets, client_request_id immutable on update.
--   3. L3 (Q1=A): pay_month() caps total deduction at (base + bonus) so net >= 0
--          always and un-deducted advance balance carries over to next month.
--   4. L5 (Q3=A): create_bonus, delete_bonus, create_advance, delete_advance
--          enforce role, self, target, paid/repaid, same-day, month-lock,
--          idempotency, and mandatory delete reason (logged in audit_log).
--   5. L5 (Q2=A) & ACLs: payroll_runs, salary_settings, bonuses, advances notify
--          active OM (excluding actor) with link '/payroll'; strict function ACLs.

-- =========================================================================
-- 1. L1: Paid-month bonus lock & repaid-advance lock
-- =========================================================================
begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

-- Fixture paystaff (6666...): base=300,000, bonus=20,000, one-shot advance=30,000 -> net=290,000
select pay_month('66666666-6666-4666-8666-666666666666',
                 to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM'));

-- Direct bonus INSERT/UPDATE/DELETE in paid month rejected
select testkit.assert_error('payroll_already_paid',
  $$insert into bonuses (user_id, month, amount, note)
    values ('66666666-6666-4666-8666-666666666666',
            to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM'), 5000, 'late')$$);

select testkit.assert_error('payroll_already_paid',
  $$update bonuses set amount = 25000
     where user_id = '66666666-6666-4666-8666-666666666666'
       and month = to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM')$$);

select testkit.assert_error('payroll_already_paid',
  $$delete from bonuses
     where user_id = '66666666-6666-4666-8666-666666666666'
       and month = to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM')$$);

-- RPC bonus create/delete in paid month also rejected
select testkit.assert_error('payroll_already_paid',
  $$select * from create_bonus('66666666-6666-4666-8666-666666666666',
            to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM'), 5000, 'late rpc', null)$$);

select testkit.assert_error('payroll_already_paid',
  $$select delete_bonus((select id from bonuses
                          where user_id = '66666666-6666-4666-8666-666666666666'
                            and month = to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM') limit 1),
                        'try delete paid')$$);

-- Direct advance UPDATE/DELETE & RPC delete on repaid advance rejected (no cascade wipe!)
select testkit.assert_error('advance_has_repayments',
  $$update advances set amount = 10000
     where user_id = '66666666-6666-4666-8666-666666666666'$$);

select testkit.assert_error('advance_has_repayments',
  $$delete from advances
     where user_id = '66666666-6666-4666-8666-666666666666'$$);

select testkit.assert_error('advance_has_repayments',
  $$select delete_advance((select id from advances
                            where user_id = '66666666-6666-4666-8666-666666666666' limit 1),
                          'try wipe repaid')$$);

rollback;
reset role;

-- =========================================================================
-- 2. L2 & L4: Strict month format, installment <= amount, agent/inactive
--             target rejection, client_request_id immutability
-- =========================================================================
begin;

-- Seed an inactive staff account for target testing
insert into auth.users (id, email)
values ('70000000-0000-4000-8000-000000000001', 'inactive_l@test.local')
on conflict do nothing;
insert into public.profiles (id, username, display_name, role, active)
values ('70000000-0000-4000-8000-000000000001', 'inactive_l', 'Inactive Staff', 'staff', false);

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

-- Invalid month '2026-99' rejected cleanly (no date cast crash)
select testkit.assert_error('invalid_month',
  $$select pay_month('77777777-7777-4777-8777-777777777777', '2026-99')$$);
select testkit.assert_error('invalid_month',
  $$select * from create_bonus('77777777-7777-4777-8777-777777777777', '2026-99', 5000, 'bad', null)$$);
select testkit.assert_error('invalid_month',
  $$insert into bonuses (user_id, month, amount)
    values ('77777777-7777-4777-8777-777777777777', '2026-99', 5000)$$);

-- Installment > amount rejected on RPC and direct INSERT
select testkit.assert_error('invalid_installment',
  $$select * from create_advance('77777777-7777-4777-8777-777777777777', null, 50000, 60000, 'too big', null)$$);
select testkit.assert_error('new row for relation "advances" violates check constraint "advances_installment_lte_amount"',
  $$insert into advances (user_id, amount, installment)
    values ('77777777-7777-4777-8777-777777777777', 50000, 60000)$$);

-- Agent and inactive staff targets rejected by guard_no_self_payroll on ALL 3 tables
select testkit.assert_error('invalid_payroll_target',
  $$insert into salary_settings (user_id, monthly_salary)
    values ('44444444-4444-4444-8444-444444444444', 100000)$$);
select testkit.assert_error('invalid_payroll_target',
  $$insert into salary_settings (user_id, monthly_salary)
    values ('70000000-0000-4000-8000-000000000001', 100000)$$);
select testkit.assert_error('invalid_payroll_target',
  $$insert into bonuses (user_id, month, amount)
    values ('44444444-4444-4444-8444-444444444444', to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM'), 5000)$$);
select testkit.assert_error('invalid_payroll_target',
  $$insert into bonuses (user_id, month, amount)
    values ('70000000-0000-4000-8000-000000000001', to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM'), 5000)$$);
select testkit.assert_error('invalid_payroll_target',
  $$insert into advances (user_id, amount)
    values ('44444444-4444-4444-8444-444444444444', 5000)$$);
select testkit.assert_error('invalid_payroll_target',
  $$insert into advances (user_id, amount)
    values ('70000000-0000-4000-8000-000000000001', 5000)$$);

-- client_request_id immutable on UPDATE for bonuses and advances
select * from create_bonus(
  '77777777-7777-4777-8777-777777777777',
  to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM'),
  5000, 'imm test', '70000000-aaaa-4000-8000-000000000001'
);
select testkit.assert_error('client_request_id_immutable',
  $$update bonuses set client_request_id = '70000000-aaaa-4000-8000-000000000099'
     where client_request_id = '70000000-aaaa-4000-8000-000000000001'$$);

select * from create_advance(
  '77777777-7777-4777-8777-777777777777',
  null, 10000, 0, 'imm adv', '70000000-bbbb-4000-8000-000000000001'
);
select testkit.assert_error('client_request_id_immutable',
  $$update advances set client_request_id = '70000000-bbbb-4000-8000-000000000099'
     where client_request_id = '70000000-bbbb-4000-8000-000000000001'$$);

rollback;
reset role;

-- =========================================================================
-- 3. L3 (Q1=Option A): Cap deduction at (base + bonus) & carry over remainder
-- =========================================================================
begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

-- Owner gives paystaff2 (base=320,000, bonus=0) a 400,000 one-shot advance dated last month
do $$
declare
  v_prev_date  date := (date_trunc('month', (now() at time zone 'Asia/Yangon')::date)::date - interval '5 days')::date;
  v_prev_month text := to_char(v_prev_date, 'YYYY-MM');
  v_cur_month  text := to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM');
  v_r1         jsonb;
  v_r2         jsonb;
begin
  perform public.create_advance(
    '77777777-7777-4777-8777-777777777777',
    v_prev_date,
    400000,
    0,
    'large one-shot advance',
    '70000000-cccc-4000-8000-000000000001'
  );

  -- Month 1 (previous month): capped at 320,000 -> net = 0 (never negative!), 80,000 carries over
  v_r1 := public.pay_month('77777777-7777-4777-8777-777777777777', v_prev_month);
  perform testkit.assert_true(
    (v_r1->>'deduction')::bigint = 320000 and (v_r1->>'net')::bigint = 0,
    '3a: pay_month caps deduction at base+bonus (320,000) so net=0');

  -- Month 2 (current month): remaining 80,000 automatically deducted -> net = 240,000
  v_r2 := public.pay_month('77777777-7777-4777-8777-777777777777', v_cur_month);
  perform testkit.assert_true(
    (v_r2->>'deduction')::bigint = 80000 and (v_r2->>'net')::bigint = 240000,
    '3b: un-deducted 80,000 automatically carries forward to next month (net=240,000)');

  -- Total repayments across both months equal full 400,000 advance
  perform testkit.assert_true(
    (select coalesce(sum(ar.amount), 0)
       from public.advance_repayments ar
       join public.advances a on a.id = ar.advance_id
      where a.client_request_id = '70000000-cccc-4000-8000-000000000001') = 400000,
    '3c: total advance_repayments across 2 months equals 400,000');
end $$;

rollback;
reset role;

-- =========================================================================
-- 4. L5 (Q3=Option A): create/delete RPC idempotency, guards, audit reason
-- =========================================================================
begin;

set local role authenticated;

-- Staff rejected on all 4 RPCs
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
select testkit.assert_error('create_bonus: owner_manager_only',
  $$select * from create_bonus('77777777-7777-4777-8777-777777777777', to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM'), 1000, 'staff', null)$$);
select testkit.assert_error('delete_bonus: owner_manager_only',
  $$select delete_bonus('00000000-0000-4000-8000-000000000001', 'staff')$$);
select testkit.assert_error('create_advance: owner_manager_only',
  $$select * from create_advance('77777777-7777-4777-8777-777777777777', null, 1000, 0, 'staff', null)$$);
select testkit.assert_error('delete_advance: owner_manager_only',
  $$select delete_advance('00000000-0000-4000-8000-000000000001', 'staff')$$);

-- Manager self-target rejected; Manager backdated advance rejected
select set_config('request.jwt.claims', '{"sub":"22222222-2222-4222-8222-222222222222"}', true);
select testkit.assert_error('self_payroll_forbidden',
  $$select * from create_bonus('22222222-2222-4222-8222-222222222222', to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM'), 1000, 'self', null)$$);
select testkit.assert_error('self_payroll_forbidden',
  $$select * from create_advance('22222222-2222-4222-8222-222222222222', null, 1000, 0, 'self', null)$$);
select testkit.assert_error('same_day_only',
  $$select * from create_advance('77777777-7777-4777-8777-777777777777', ((now() at time zone 'Asia/Yangon')::date - 1), 1000, 0, 'mgr backdate', null)$$);

-- Owner idempotent create_bonus & create_advance + delete with reason & audit_log capture
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
do $$
declare
  v_cur text := to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM');
  v_b1  public.bonuses%rowtype;
  v_b2  public.bonuses%rowtype;
  v_a1  public.advances%rowtype;
  v_a2  public.advances%rowtype;
begin
  select * into v_b1 from public.create_bonus('77777777-7777-4777-8777-777777777777', v_cur, 15000, 'ot', '70000000-dddd-4000-8000-000000000001');
  select * into v_b2 from public.create_bonus('77777777-7777-4777-8777-777777777777', v_cur, 15000, 'ot', '70000000-dddd-4000-8000-000000000001');
  perform testkit.assert_true(v_b1.id = v_b2.id, '4a: create_bonus idempotent replay returns same id');

  select * into v_a1 from public.create_advance('77777777-7777-4777-8777-777777777777', null, 40000, 20000, 'emg', '70000000-eeee-4000-8000-000000000001');
  select * into v_a2 from public.create_advance('77777777-7777-4777-8777-777777777777', null, 40000, 20000, 'emg', '70000000-eeee-4000-8000-000000000001');
  perform testkit.assert_true(v_a1.id = v_a2.id, '4b: create_advance idempotent replay returns same id');
end $$;

-- Delete validation: not found & short reason
select testkit.assert_error('bonus_not_found',
  $$select delete_bonus('00000000-0000-4000-8000-000000000099', 'missing')$$);
select testkit.assert_error('advance_not_found',
  $$select delete_advance('00000000-0000-4000-8000-000000000099', 'missing')$$);
select testkit.assert_error('change_reason_required',
  $$select delete_bonus((select id from bonuses where client_request_id = '70000000-dddd-4000-8000-000000000001'), 'a')$$);
select testkit.assert_error('change_reason_required',
  $$select delete_advance((select id from advances where client_request_id = '70000000-eeee-4000-8000-000000000001'), 'a')$$);

-- Valid same-day delete captures change_reason in audit_log
do $$
declare
  v_bid uuid := (select id from public.bonuses where client_request_id = '70000000-dddd-4000-8000-000000000001');
  v_aid uuid := (select id from public.advances where client_request_id = '70000000-eeee-4000-8000-000000000001');
begin
  perform public.delete_bonus(v_bid, 'ပမာဏ မှားထည့်မိ');
  perform testkit.assert_true(
    not exists (select 1 from public.bonuses where id = v_bid)
    and exists (
      select 1 from public.audit_log
       where table_name = 'bonuses'
         and row_id = v_bid::text
         and action = 'delete'
         and old_data->>'change_reason' = 'ပမာဏ မှားထည့်မိ'
    ),
    '4c: delete_bonus deletes row and logs change_reason in audit_log');

  perform public.delete_advance(v_aid, 'နှစ်ခါ ထပ်ထည့်မိ');
  perform testkit.assert_true(
    not exists (select 1 from public.advances where id = v_aid)
    and exists (
      select 1 from public.audit_log
       where table_name = 'advances'
         and row_id = v_aid::text
         and action = 'delete'
         and old_data->>'change_reason' = 'နှစ်ခါ ထပ်ထည့်မိ'
    ),
    '4d: delete_advance deletes row and logs change_reason in audit_log');
end $$;

-- Same-day & month-lock guards on delete_bonus / delete_advance
reset role;
set local session_replication_role = 'replica';
insert into public.bonuses (user_id, month, amount, note, client_request_id, created_at)
values (
  '77777777-7777-4777-8777-777777777777',
  to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM'),
  5000, 'old', '70000000-dddd-4000-8000-000000000002',
  now() - interval '2 days'
);
set local session_replication_role = 'origin';

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select testkit.assert_error('same_day_only',
  $$select delete_bonus((select id from bonuses where client_request_id = '70000000-dddd-4000-8000-000000000002'), 'too late')$$);
select testkit.assert_error('same_day_only',
  $$select delete_advance('e0000000-0000-4000-8000-000000000007', 'too late')$$);

-- Month-lock blocks delete_bonus / delete_advance even on same-day rows
select * from create_bonus('77777777-7777-4777-8777-777777777777', to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM'), 5000, 'lk', '70000000-dddd-4000-8000-000000000003');
select * from create_advance('77777777-7777-4777-8777-777777777777', null, 5000, 0, 'lk', '70000000-eeee-4000-8000-000000000003');
do $$
declare
  v_cur_month date := date_trunc('month', (now() at time zone 'Asia/Yangon')::date)::date;
begin
  insert into public.month_locks (month) values (v_cur_month);
end $$;

select testkit.assert_error('month_locked',
  $$select delete_bonus((select id from bonuses where client_request_id = '70000000-dddd-4000-8000-000000000003'), 'locked')$$);
select testkit.assert_error('month_locked',
  $$select delete_advance((select id from advances where client_request_id = '70000000-eeee-4000-8000-000000000003'), 'locked')$$);

rollback;
reset role;

-- =========================================================================
-- 5. L5 (Q2=Option A): OM notifications on payroll mutations + ACLs
-- =========================================================================
begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-4222-8222-222222222222"}', true);

-- Manager updates salary, creates+deletes bonus, creates+deletes advance, pays paystaff2
update salary_settings set monthly_salary = 330000
 where user_id = '77777777-7777-4777-8777-777777777777';

do $$
declare
  v_cur text := to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM');
  v_b   public.bonuses%rowtype;
  v_a   public.advances%rowtype;
begin
  select * into v_b from public.create_bonus('77777777-7777-4777-8777-777777777777', v_cur, 12000, 'mgr bonus', null);
  perform public.delete_bonus(v_b.id, 'cancel bonus');
  select * into v_a from public.create_advance('77777777-7777-4777-8777-777777777777', null, 15000, 0, 'mgr adv', null);
  perform public.delete_advance(v_a.id, 'cancel adv');
  perform public.pay_month('77777777-7777-4777-8777-777777777777', v_cur);
end $$;

reset role;
-- Owner (1111...) receives notifications for salary_edit, bonus create/delete, advance create/delete, and payroll_run
select testkit.assert_true(
  exists (select 1 from public.notifications where user_id = '11111111-1111-4111-8111-111111111111' and kind = 'payroll_edit' and link = '/payroll' and tag like 'salary:%')
  and exists (select 1 from public.notifications where user_id = '11111111-1111-4111-8111-111111111111' and kind = 'payroll' and link = '/payroll' and tag like 'bonus:%')
  and exists (select 1 from public.notifications where user_id = '11111111-1111-4111-8111-111111111111' and kind = 'payroll_delete' and link = '/payroll' and tag like 'bonus_del:%' and body like '%cancel bonus%')
  and exists (select 1 from public.notifications where user_id = '11111111-1111-4111-8111-111111111111' and kind = 'payroll' and link = '/payroll' and tag like 'advance:%')
  and exists (select 1 from public.notifications where user_id = '11111111-1111-4111-8111-111111111111' and kind = 'payroll_delete' and link = '/payroll' and tag like 'advance_del:%' and body like '%cancel adv%')
  and exists (select 1 from public.notifications where user_id = '11111111-1111-4111-8111-111111111111' and kind = 'payroll' and priority = 'high' and link = '/payroll' and tag like 'payroll_run:%'),
  '5a: Owner receives all payroll notifications with /payroll link and delete reasons');

-- Actor (Manager 2222...) is excluded from own payroll notifications
select testkit.assert_true(
  not exists (
    select 1 from public.notifications
     where user_id = '22222222-2222-4222-8222-222222222222'
       and kind in ('payroll', 'payroll_edit', 'payroll_delete')
  ),
  '5b: Actor (Manager) is excluded from own payroll notifications');

-- ACL assertions
select testkit.assert_true(
  not has_function_privilege('authenticated', 'public.guard_bonuses_paid_month()', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.guard_advances_repaid()', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.notify_on_payroll_run()', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.notify_on_salary_setting()', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.notify_on_bonus_change()', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.notify_on_advance_change()', 'EXECUTE'),
  '5c: all internal trigger functions revoked from authenticated');

select testkit.assert_true(
  has_function_privilege('authenticated', 'public.create_bonus(uuid,text,bigint,text,uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.create_bonus(uuid,text,bigint,text,uuid)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.delete_bonus(uuid,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.delete_bonus(uuid,text)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.create_advance(uuid,date,bigint,bigint,text,uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.create_advance(uuid,date,bigint,bigint,text,uuid)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.delete_advance(uuid,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.delete_advance(uuid,text)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.pay_month(uuid,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.pay_month(uuid,text)', 'EXECUTE'),
  '5d: payroll RPCs executable by authenticated only');

rollback;
reset role;

select '43_payroll_pack_l: all assertions passed';
