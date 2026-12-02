-- 32_pre_pilot_hardening_pack2.sql — Pre-Pilot Hardening Pack 2 (migration 0059).
--
-- Dedicated 32-scoped UUIDs (32000000-... / 32a00000-...) so nothing collides
-- with tests/fixture.sql. Every scenario runs in BEGIN ... ROLLBACK.
--
-- Covers all 6 items of migration 0059:
--   1. OA-2:   BEFORE UPDATE column immutability across all 7 newly guarded
--              ledger tables + created_by lock on daily_entries & agent_payments
--              + positive controls (expenses same-day edit, cash_handovers
--              cross-OM upsert).
--   2. OA-7A:  Future-date DB cap (<= Asia/Yangon today, even as Owner) on all
--              10 date surfaces + Owner backdate control + month_locks non-1st
--              & future-month rejections + bonuses future-month rejection.
--   3. OA-7B:  unlock_month(date, text) RPC (direct DELETE denied, role gates,
--              blank reason, unlocked month, valid unlock -> delete + 1 audit
--              row carrying unlock_reason + high-priority OM alert).
--   4. write_offs: blank note rejected; INSERT/UPDATE/DELETE high-priority OM
--              alerts excluding the actor.
--   5. Payroll: self INSERT/UPDATE/DELETE on salary_settings/bonuses/advances
--              rejected; owner/co_owner targets rejected; pay_month self /
--              future / owner / co_owner / agent / inactive rejected; positive
--              control for co_owner managing staff payroll.
--   6. OA-3:   owner PIN 6/7 digits rejected, co_owner 6 OK, staff 4 OK;
--              self-reset current_pin_required / current_pin_incorrect with
--              hash & sessions unchanged; legacy 6-digit owner self-reset to
--              8 digits succeeds & deletes ALL caller sessions; non-self reset
--              needs no current PIN & deletes target sessions only; 2-arg
--              admin_reset_pin removed; guard_auth_password_change intact.

-- =========================================================================
-- 0. Schema & grant hygiene checks
-- =========================================================================

select testkit.assert_true(
  to_regprocedure('public.admin_reset_pin(uuid,text)') is null
  and to_regprocedure('public.admin_reset_pin(uuid,text,text)') is not null
  and to_regprocedure('public.unlock_month(date,text)') is not null,
  '0059 schema: 2-arg admin_reset_pin removed; 3-arg admin_reset_pin & unlock_month exist');

select testkit.assert_true(
  has_function_privilege('authenticated', 'public.admin_reset_pin(uuid,text,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.admin_reset_pin(uuid,text,text)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.unlock_month(date,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.unlock_month(date,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.guard_immutable_columns()', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.guard_month_locks_insert()', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.guard_bonuses_month()', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.audit_month_lock_change()', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.guard_writeoff_note()', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.notify_on_writeoff()', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.guard_no_self_payroll()', 'EXECUTE'),
  '0059 grant hygiene: internal trigger functions revoked; RPCs authenticated-only');

-- =========================================================================
-- 1. OA-2 — created_at / date-or-month / created_by / FK immutability
-- =========================================================================

begin;
-- Seed a co_owner (3200...0001) so we can test cross-OM handover upsert too.
insert into auth.users (id, email) values
  ('32000000-0000-4000-8000-000000000001', 't_co_32@waterfactory.local');
insert into profiles (id, username, display_name, role, active) values
  ('32000000-0000-4000-8000-000000000001', 't_co_32', 'Co-Owner 32', 'co_owner', true);

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

-- Seed today's rows across all 7 newly guarded tables + daily_entries + agent_payments.
insert into expenses (id, expense_date, category_id, title, amount)
values ('32e00000-0000-4000-8000-000000000001', (now() at time zone 'Asia/Yangon')::date,
        'dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'OA2 Fuel', 5000);

insert into agent_deposits (id, agent_id, deposit_date, bottles, price_per_bottle, amount)
values ('32e00000-0000-4000-8000-000000000002', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        (now() at time zone 'Asia/Yangon')::date, 5, 1000, 5000);

insert into write_offs (id, agent_id, writeoff_date, amount, note)
values ('32e00000-0000-4000-8000-000000000003', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        (now() at time zone 'Asia/Yangon')::date, 1000, 'OA2 bad debt');

insert into advances (id, user_id, advance_date, amount, installment, note)
values ('32e00000-0000-4000-8000-000000000004', '66666666-6666-4666-8666-666666666666',
        (now() at time zone 'Asia/Yangon')::date, 10000, 0, 'OA2 adv');

insert into bonuses (id, user_id, month, amount, note)
values ('32e00000-0000-4000-8000-000000000005', '66666666-6666-4666-8666-666666666666',
        to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM'), 5000, 'OA2 bonus');

insert into cash_handovers (id, handover_date, employee_id, expected, received, received_by)
values ('32e00000-0000-4000-8000-000000000006', (now() at time zone 'Asia/Yangon')::date,
        '66666666-6666-4666-8666-666666666666', 10000, 10000, '11111111-1111-4111-8111-111111111111');

insert into inventory_movements (id, move_date, kind, bottles, notes)
values ('32e00000-0000-4000-8000-000000000007', (now() at time zone 'Asia/Yangon')::date,
        'purchase', 10, 'OA2 inv');

insert into daily_entries (id, entry_date, agent_id, delivered_qty, returned_qty, amount_collected)
values ('32e00000-0000-4000-8000-000000000008', (now() at time zone 'Asia/Yangon')::date,
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 2, 1, 600);

insert into agent_payments (id, payment_date, agent_id, amount, method)
values ('32e00000-0000-4000-8000-000000000009', (now() at time zone 'Asia/Yangon')::date,
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 500, 'cash');

-- 1a) expenses: created_at, created_by, expense_date immutable
select testkit.assert_error('created_at_immutable',
  $$update expenses set created_at = now() + interval '1 day', change_reason = 'try'
     where id = '32e00000-0000-4000-8000-000000000001'$$);
select testkit.assert_error('created_by_immutable',
  $$update expenses set created_by = '22222222-2222-4222-8222-222222222222', change_reason = 'try'
     where id = '32e00000-0000-4000-8000-000000000001'$$);
select testkit.assert_error('expense_date_immutable',
  $$update expenses set expense_date = (now() at time zone 'Asia/Yangon')::date - 1, change_reason = 'try'
     where id = '32e00000-0000-4000-8000-000000000001'$$);

-- 1b) agent_deposits: created_at, created_by, deposit_date, agent_id immutable
select testkit.assert_error('created_at_immutable',
  $$update agent_deposits set created_at = now() + interval '1 day'
     where id = '32e00000-0000-4000-8000-000000000002'$$);
select testkit.assert_error('created_by_immutable',
  $$update agent_deposits set created_by = '22222222-2222-4222-8222-222222222222'
     where id = '32e00000-0000-4000-8000-000000000002'$$);
select testkit.assert_error('deposit_date_immutable',
  $$update agent_deposits set deposit_date = (now() at time zone 'Asia/Yangon')::date - 1
     where id = '32e00000-0000-4000-8000-000000000002'$$);
select testkit.assert_error('agent_id_immutable',
  $$update agent_deposits set agent_id = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
     where id = '32e00000-0000-4000-8000-000000000002'$$);

-- 1c) write_offs: created_at, created_by, writeoff_date, agent_id immutable
select testkit.assert_error('created_at_immutable',
  $$update write_offs set created_at = now() + interval '1 day'
     where id = '32e00000-0000-4000-8000-000000000003'$$);
select testkit.assert_error('created_by_immutable',
  $$update write_offs set created_by = '22222222-2222-4222-8222-222222222222'
     where id = '32e00000-0000-4000-8000-000000000003'$$);
select testkit.assert_error('writeoff_date_immutable',
  $$update write_offs set writeoff_date = (now() at time zone 'Asia/Yangon')::date - 1
     where id = '32e00000-0000-4000-8000-000000000003'$$);
select testkit.assert_error('agent_id_immutable',
  $$update write_offs set agent_id = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
     where id = '32e00000-0000-4000-8000-000000000003'$$);

-- 1d) advances: created_at, created_by, advance_date, user_id immutable
select testkit.assert_error('created_at_immutable',
  $$update advances set created_at = now() + interval '1 day'
     where id = '32e00000-0000-4000-8000-000000000004'$$);
select testkit.assert_error('created_by_immutable',
  $$update advances set created_by = '22222222-2222-4222-8222-222222222222'
     where id = '32e00000-0000-4000-8000-000000000004'$$);
select testkit.assert_error('advance_date_immutable',
  $$update advances set advance_date = (now() at time zone 'Asia/Yangon')::date - 1
     where id = '32e00000-0000-4000-8000-000000000004'$$);
select testkit.assert_error('user_id_immutable',
  $$update advances set user_id = '77777777-7777-4777-8777-777777777777'
     where id = '32e00000-0000-4000-8000-000000000004'$$);

-- 1e) bonuses: created_at, created_by, month, user_id immutable
select testkit.assert_error('created_at_immutable',
  $$update bonuses set created_at = now() + interval '1 day'
     where id = '32e00000-0000-4000-8000-000000000005'$$);
select testkit.assert_error('created_by_immutable',
  $$update bonuses set created_by = '22222222-2222-4222-8222-222222222222'
     where id = '32e00000-0000-4000-8000-000000000005'$$);
select testkit.assert_error('month_immutable',
  $$update bonuses set month = '2025-01'
     where id = '32e00000-0000-4000-8000-000000000005'$$);
select testkit.assert_error('user_id_immutable',
  $$update bonuses set user_id = '77777777-7777-4777-8777-777777777777'
     where id = '32e00000-0000-4000-8000-000000000005'$$);

-- 1f) cash_handovers: created_at, handover_date, employee_id immutable
select testkit.assert_error('created_at_immutable',
  $$update cash_handovers set created_at = now() + interval '1 day'
     where id = '32e00000-0000-4000-8000-000000000006'$$);
select testkit.assert_error('handover_date_immutable',
  $$update cash_handovers set handover_date = (now() at time zone 'Asia/Yangon')::date - 1
     where id = '32e00000-0000-4000-8000-000000000006'$$);
select testkit.assert_error('employee_id_immutable',
  $$update cash_handovers set employee_id = '77777777-7777-4777-8777-777777777777'
     where id = '32e00000-0000-4000-8000-000000000006'$$);

-- 1g) inventory_movements: created_at, created_by, move_date immutable
select testkit.assert_error('created_at_immutable',
  $$update inventory_movements set created_at = now() + interval '1 day'
     where id = '32e00000-0000-4000-8000-000000000007'$$);
select testkit.assert_error('created_by_immutable',
  $$update inventory_movements set created_by = '22222222-2222-4222-8222-222222222222'
     where id = '32e00000-0000-4000-8000-000000000007'$$);
select testkit.assert_error('move_date_immutable',
  $$update inventory_movements set move_date = (now() at time zone 'Asia/Yangon')::date - 1
     where id = '32e00000-0000-4000-8000-000000000007'$$);

-- 1h) daily_entries & agent_payments: created_by immutable
select testkit.assert_error('created_by_immutable',
  $$update daily_entries set created_by = '22222222-2222-4222-8222-222222222222', change_reason = 'try'
     where id = '32e00000-0000-4000-8000-000000000008'$$);
select testkit.assert_error('created_by_immutable',
  $$update agent_payments set created_by = '22222222-2222-4222-8222-222222222222', change_reason = 'try'
     where id = '32e00000-0000-4000-8000-000000000009'$$);

-- 1i) POSITIVE CONTROLS:
-- Ordinary same-day expense edit (with change_reason) succeeds.
update expenses
   set amount = 5500, change_reason = 'receipt updated'
 where id = '32e00000-0000-4000-8000-000000000001';
select testkit.assert_true(
  (select amount from expenses where id = '32e00000-0000-4000-8000-000000000001') = 5500,
  'OA-2 positive control: ordinary same-day expenses edit succeeds');

-- cash_handovers upsert by a DIFFERENT OM (co_owner) changing received & received_by succeeds.
select set_config('request.jwt.claims', '{"sub":"32000000-0000-4000-8000-000000000001"}', true);
insert into cash_handovers (handover_date, employee_id, expected, received, note, received_by)
values ((now() at time zone 'Asia/Yangon')::date, '66666666-6666-4666-8666-666666666666',
        10000, 9500, 'recounted', '32000000-0000-4000-8000-000000000001')
on conflict (handover_date, employee_id) do update
  set expected = excluded.expected,
      received = excluded.received,
      note = excluded.note,
      received_by = excluded.received_by;
select testkit.assert_true(
  (select received = 9500 and received_by = '32000000-0000-4000-8000-000000000001'
     from cash_handovers where id = '32e00000-0000-4000-8000-000000000006'),
  'OA-2 positive control: cash_handovers cross-OM upsert succeeds');

rollback;
reset role;

-- =========================================================================
-- 2. OA-7A & OA-7B — Future-date DB cap (10 date surfaces + month caps) &
--    unlock_month(p_month, p_reason) RPC
-- =========================================================================

begin;
insert into auth.users (id, email) values
  ('32000000-0000-4000-8000-000000000001', 't_co_32@waterfactory.local'),
  ('32000000-0000-4000-8000-000000000002', 't_noprof_32@waterfactory.local');
insert into profiles (id, username, display_name, role, active) values
  ('32000000-0000-4000-8000-000000000001', 't_co_32', 'Co-Owner 32', 'co_owner', true);

-- Seed a damage_item so agent_damage_charges can be tested.
insert into damage_items (id, name, unit_price, destroys_bottle, active)
values ('32d00000-0000-4000-8000-000000000001', 'Cap 32', 500, false, true);

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

-- 2a) Future date (today + 1) rejected EVEN AS OWNER on all 10 date surfaces.
select testkit.assert_error('future_date_not_allowed',
  $$insert into daily_entries (entry_date, agent_id, delivered_qty, returned_qty, amount_collected)
    values ((now() at time zone 'Asia/Yangon')::date + 1, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 1, 0, 300)$$);
select testkit.assert_error('future_date_not_allowed',
  $$insert into agent_payments (payment_date, agent_id, amount, method)
    values ((now() at time zone 'Asia/Yangon')::date + 1, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 300, 'cash')$$);
select testkit.assert_error('future_date_not_allowed',
  $$insert into expenses (expense_date, title, amount)
    values ((now() at time zone 'Asia/Yangon')::date + 1, 'Future exp', 500)$$);
select testkit.assert_error('future_date_not_allowed',
  $$insert into inventory_movements (move_date, kind, bottles)
    values ((now() at time zone 'Asia/Yangon')::date + 1, 'purchase', 5)$$);
select testkit.assert_error('future_date_not_allowed',
  $$insert into agent_deposits (deposit_date, agent_id, bottles, price_per_bottle, amount)
    values ((now() at time zone 'Asia/Yangon')::date + 1, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 2, 1000, 2000)$$);
select testkit.assert_error('future_date_not_allowed',
  $$insert into write_offs (writeoff_date, agent_id, amount, note)
    values ((now() at time zone 'Asia/Yangon')::date + 1, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 100, 'future wo')$$);
select testkit.assert_error('future_date_not_allowed',
  $$insert into advances (advance_date, user_id, amount)
    values ((now() at time zone 'Asia/Yangon')::date + 1, '66666666-6666-4666-8666-666666666666', 1000)$$);
select testkit.assert_error('future_date_not_allowed',
  $$insert into cash_handovers (handover_date, employee_id, expected, received)
    values ((now() at time zone 'Asia/Yangon')::date + 1, '66666666-6666-4666-8666-666666666666', 100, 100)$$);
select testkit.assert_error('future_date_not_allowed',
  $$insert into agent_damage_charges (charge_date, agent_id, item_id, qty)
    values ((now() at time zone 'Asia/Yangon')::date + 1, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
            '32d00000-0000-4000-8000-000000000001', 1)$$);
select testkit.assert_error('future_date_not_allowed',
  $$insert into fleet_events (kind, qty, reason, event_date)
    values ('purchase', 5, 'future purchase', (now() at time zone 'Asia/Yangon')::date + 1)$$);

-- 2b) Positive control: Owner backdating (today - 1, unlocked month) still succeeds.
insert into daily_entries (entry_date, agent_id, delivered_qty, returned_qty, amount_collected)
values ((now() at time zone 'Asia/Yangon')::date - 1, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 1, 0, 300);

-- 2c) month_locks: non-1st and future month rejected.
select testkit.assert_error('invalid_month',
  $$insert into month_locks (month, locked_by)
    values (date '2025-02-15', '11111111-1111-4111-8111-111111111111')$$);
select testkit.assert_error('future_month_not_allowed',
  $$insert into month_locks (month, locked_by)
    values ((date_trunc('month', (now() at time zone 'Asia/Yangon')::date) + interval '1 month')::date,
            '11111111-1111-4111-8111-111111111111')$$);

-- 2d) unlock_month: lock a past month (2025-03-01) and verify all gates.
insert into month_locks (month, locked_by)
values (date '2025-03-01', '11111111-1111-4111-8111-111111111111');

-- Direct DELETE as Owner is denied by RLS (locks_delete dropped -> 0 rows affected).
delete from month_locks where month = date '2025-03-01';
select testkit.assert_true(
  exists (select 1 from month_locks where month = date '2025-03-01'),
  'OA-7B: direct DELETE FROM month_locks denied even for Owner');

-- Non-owners (co_owner, staff, profile-less NULL role) rejected with owner_only.
select set_config('request.jwt.claims', '{"sub":"32000000-0000-4000-8000-000000000001"}', true);
select testkit.assert_error('owner_only',
  $$select unlock_month(date '2025-03-01', 'co_owner try')$$);
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
select testkit.assert_error('owner_only',
  $$select unlock_month(date '2025-03-01', 'staff try')$$);
select set_config('request.jwt.claims', '{"sub":"32000000-0000-4000-8000-000000000002"}', true);
select testkit.assert_error('owner_only',
  $$select unlock_month(date '2025-03-01', 'noprof try')$$);

-- Owner validation: non-1st, blank reason, unlocked month all rejected.
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select testkit.assert_error('invalid_month',
  $$select unlock_month(date '2025-03-15', 'valid reason')$$);
select testkit.assert_error('unlock_reason_required',
  $$select unlock_month(date '2025-03-01', '   ')$$);
select testkit.assert_error('unlock_reason_required',
  $$select unlock_month(date '2025-03-01', 'x')$$);
select testkit.assert_error('month_not_locked',
  $$select unlock_month(date '2025-04-01', 'not locked')$$);

-- Valid unlock: deletes lock, writes 1 audit delete row with unlock_reason,
-- notifies other OM (co_owner & manager) with high priority, NOT owner actor.
select unlock_month(date '2025-03-01', 'late supplier bill');
select testkit.assert_true(
  not exists (select 1 from month_locks where month = date '2025-03-01'),
  'OA-7B: unlock_month removes month_locks row');

reset role;
select testkit.assert_true(
  (select count(*) from audit_log
    where table_name = 'month_locks'
      and row_id = '2025-03-01'
      and action = 'delete'
      and new_data ->> 'unlock_reason' = 'late supplier bill') = 1,
  'OA-7B: exactly 1 audit_log delete row carrying unlock_reason');
select testkit.assert_true(
  exists (
    select 1 from notifications
     where user_id = '32000000-0000-4000-8000-000000000001'
       and kind = 'month_unlock'
       and priority = 'high'
       and body like '%late supplier bill%'
  )
  and exists (
    select 1 from notifications
     where user_id = '22222222-2222-4222-8222-222222222222'
       and kind = 'month_unlock'
       and priority = 'high'
  )
  and not exists (
    select 1 from notifications
     where user_id = '11111111-1111-4111-8111-111111111111'
       and kind = 'month_unlock'
  ),
  'OA-7B: high-priority month_unlock alert sent to other OM only');

rollback;
reset role;

-- =========================================================================
-- 3. write_offs — blank note rejected + INSERT/UPDATE/DELETE OM alerts
-- =========================================================================

begin;
insert into auth.users (id, email) values
  ('32000000-0000-4000-8000-000000000001', 't_co_32@waterfactory.local');
insert into profiles (id, username, display_name, role, active) values
  ('32000000-0000-4000-8000-000000000001', 't_co_32', 'Co-Owner 32', 'co_owner', true);

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"32000000-0000-4000-8000-000000000001"}', true);

-- Blank note rejected.
select testkit.assert_error('writeoff_note_required',
  $$insert into write_offs (agent_id, amount, note)
    values ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 500, '   ')$$);

-- co_owner insert alerts owner (and manager), NOT co_owner self.
insert into write_offs (id, agent_id, amount, note)
values ('32f00000-0000-4000-8000-000000000001', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 2500, 'shop closed');

reset role;
select testkit.assert_true(
  exists (
    select 1 from notifications
     where user_id = '11111111-1111-4111-8111-111111111111'
       and kind = 'write_off'
       and priority = 'high'
       and tag = 'write_off:32f00000-0000-4000-8000-000000000001'
       and body like '%shop closed%'
  )
  and not exists (
    select 1 from notifications
     where user_id = '32000000-0000-4000-8000-000000000001'
       and tag = 'write_off:32f00000-0000-4000-8000-000000000001'
  ),
  'write_offs: co_owner insert alerts owner (high priority) and not self');

-- co_owner same-day UPDATE & DELETE also alert owner.
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"32000000-0000-4000-8000-000000000001"}', true);
update write_offs set amount = 3000, note = 'adjusted wo'
 where id = '32f00000-0000-4000-8000-000000000001';
delete from write_offs where id = '32f00000-0000-4000-8000-000000000001';

-- owner insert alerts co_owner & manager (not self).
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
insert into write_offs (id, agent_id, amount, note)
values ('32f00000-0000-4000-8000-000000000002', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 1500, 'owner waiver');

reset role;
select testkit.assert_true(
  exists (
    select 1 from notifications
     where user_id = '11111111-1111-4111-8111-111111111111'
       and tag = 'write_off_edit:32f00000-0000-4000-8000-000000000001'
       and priority = 'high'
  )
  and exists (
    select 1 from notifications
     where user_id = '11111111-1111-4111-8111-111111111111'
       and tag = 'write_off_delete:32f00000-0000-4000-8000-000000000001'
       and priority = 'high'
  )
  and exists (
    select 1 from notifications
     where user_id = '32000000-0000-4000-8000-000000000001'
       and tag = 'write_off:32f00000-0000-4000-8000-000000000002'
       and priority = 'high'
  )
  and exists (
    select 1 from notifications
     where user_id = '22222222-2222-4222-8222-222222222222'
       and tag = 'write_off:32f00000-0000-4000-8000-000000000002'
       and priority = 'high'
  )
  and not exists (
    select 1 from notifications
     where user_id = '11111111-1111-4111-8111-111111111111'
       and tag = 'write_off:32f00000-0000-4000-8000-000000000002'
  ),
  'write_offs: UPDATE/DELETE alert owner; owner INSERT alerts co_owner/manager only');

rollback;
reset role;

-- =========================================================================
-- 4. Payroll — self-payroll blocked + owner/co_owner non-targets +
--    pay_month validation + positive control for co_owner paying staff
-- =========================================================================

begin;
insert into auth.users (id, email) values
  ('32000000-0000-4000-8000-000000000001', 't_co_32@waterfactory.local'),
  ('32000000-0000-4000-8000-000000000003', 't_inact_32@waterfactory.local');
insert into profiles (id, username, display_name, role, active) values
  ('32000000-0000-4000-8000-000000000001', 't_co_32', 'Co-Owner 32', 'co_owner', true),
  ('32000000-0000-4000-8000-000000000003', 't_inact_32', 'Inactive Staff', 'staff', false);

-- Pre-seed a salary, bonus, and advance for manager (2222...) as privileged role
-- so we can test self UPDATE and self DELETE as manager.
insert into salary_settings (user_id, monthly_salary)
values ('22222222-2222-4222-8222-222222222222', 400000);
insert into bonuses (id, user_id, month, amount, note)
values ('32b00000-0000-4000-8000-000000000001', '22222222-2222-4222-8222-222222222222',
        to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM'), 10000, 'seed');
insert into advances (id, user_id, advance_date, amount)
values ('32b00000-0000-4000-8000-000000000002', '22222222-2222-4222-8222-222222222222',
        (now() at time zone 'Asia/Yangon')::date, 5000);

set local role authenticated;

-- 4a) Manager self INSERT/UPDATE/DELETE on salary_settings, bonuses, advances, pay_month -> self_payroll_forbidden
select set_config('request.jwt.claims', '{"sub":"22222222-2222-4222-8222-222222222222"}', true);
select testkit.assert_error('self_payroll_forbidden',
  $$update salary_settings set monthly_salary = 999999 where user_id = '22222222-2222-4222-8222-222222222222'$$);
select testkit.assert_error('self_payroll_forbidden',
  $$insert into bonuses (user_id, month, amount)
    values ('22222222-2222-4222-8222-222222222222', to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM'), 5000)$$);
select testkit.assert_error('self_payroll_forbidden',
  $$update bonuses set amount = 20000 where id = '32b00000-0000-4000-8000-000000000001'$$);
select testkit.assert_error('self_payroll_forbidden',
  $$delete from bonuses where id = '32b00000-0000-4000-8000-000000000001'$$);
select testkit.assert_error('self_payroll_forbidden',
  $$insert into advances (user_id, amount)
    values ('22222222-2222-4222-8222-222222222222', 2000)$$);
select testkit.assert_error('self_payroll_forbidden',
  $$update advances set amount = 1000 where id = '32b00000-0000-4000-8000-000000000002'$$);
select testkit.assert_error('self_payroll_forbidden',
  $$delete from advances where id = '32b00000-0000-4000-8000-000000000002'$$);
select testkit.assert_error('self_payroll_forbidden',
  $$select pay_month('22222222-2222-4222-8222-222222222222', to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM'))$$);

-- 4b) Owner/co_owner targets rejected on salary_settings, bonuses, advances, pay_month.
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select testkit.assert_error('self_payroll_forbidden',
  $$insert into salary_settings (user_id, monthly_salary) values ('11111111-1111-4111-8111-111111111111', 500000)$$);
select testkit.assert_error('invalid_payroll_target',
  $$insert into salary_settings (user_id, monthly_salary) values ('32000000-0000-4000-8000-000000000001', 500000)$$);
select testkit.assert_error('invalid_payroll_target',
  $$insert into bonuses (user_id, month, amount)
    values ('32000000-0000-4000-8000-000000000001', to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM'), 5000)$$);
select testkit.assert_error('invalid_payroll_target',
  $$insert into advances (user_id, amount) values ('32000000-0000-4000-8000-000000000001', 5000)$$);
select testkit.assert_error('self_payroll_forbidden',
  $$select pay_month('11111111-1111-4111-8111-111111111111', to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM'))$$);
select testkit.assert_error('invalid_payroll_target',
  $$select pay_month('32000000-0000-4000-8000-000000000001', to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM'))$$);
select testkit.assert_error('invalid_payroll_target',
  $$select pay_month('44444444-4444-4444-8444-444444444444', to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM'))$$);
select testkit.assert_error('invalid_payroll_target',
  $$select pay_month('32000000-0000-4000-8000-000000000003', to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM'))$$);

-- Future month rejected on bonuses and pay_month.
select testkit.assert_error('future_month_not_allowed',
  $$insert into bonuses (user_id, month, amount)
    values ('66666666-6666-4666-8666-666666666666',
            to_char((now() at time zone 'Asia/Yangon') + interval '1 month', 'YYYY-MM'), 1000)$$);
select testkit.assert_error('future_month_not_allowed',
  $$select pay_month('66666666-6666-4666-8666-666666666666',
                     to_char((now() at time zone 'Asia/Yangon') + interval '1 month', 'YYYY-MM'))$$);

-- Manager trying to add salary for owner also hits invalid_payroll_target.
select set_config('request.jwt.claims', '{"sub":"22222222-2222-4222-8222-222222222222"}', true);
select testkit.assert_error('invalid_payroll_target',
  $$insert into salary_settings (user_id, monthly_salary) values ('11111111-1111-4111-8111-111111111111', 500000)$$);
select testkit.assert_error('invalid_payroll_target',
  $$select pay_month('11111111-1111-4111-8111-111111111111', to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM'))$$);

-- 4c) POSITIVE CONTROL: co_owner sets salary, adds/deletes bonus & advance, and runs pay_month for staff.
select set_config('request.jwt.claims', '{"sub":"32000000-0000-4000-8000-000000000001"}', true);
update salary_settings set monthly_salary = 310000 where user_id = '66666666-6666-4666-8666-666666666666';
insert into bonuses (id, user_id, month, amount, note)
values ('32b00000-0000-4000-8000-000000000009', '66666666-6666-4666-8666-666666666666',
        to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM'), 5000, 'temp');
delete from bonuses where id = '32b00000-0000-4000-8000-000000000009';
insert into advances (id, user_id, amount, note)
values ('32b00000-0000-4000-8000-000000000010', '66666666-6666-4666-8666-666666666666', 2000, 'temp');
delete from advances where id = '32b00000-0000-4000-8000-000000000010';
select pay_month('66666666-6666-4666-8666-666666666666', to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM'));
select testkit.assert_true(
  (select base from payroll_runs
    where user_id = '66666666-6666-4666-8666-666666666666'
      and month = to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM')) = 310000,
  'Payroll positive control: co_owner manages and pays staff cleanly');

rollback;
reset role;

-- =========================================================================
-- 5. OA-3 — Owner PIN floor 8-12, 3-arg admin_reset_pin, legacy 6-digit
--    upgrade, ALL caller sessions deleted on self-reset, 0035 trigger intact
-- =========================================================================

do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin nologin noinherit;
  end if;
end $$;

begin;
-- Seed legacy 6-digit owner PIN + co_owner + sessions.
insert into auth.users (id, email, encrypted_password) values
  ('32000000-0000-4000-8000-000000000001', 't_co_32@waterfactory.local',
   extensions.crypt('123456', extensions.gen_salt('bf')));
insert into profiles (id, username, role, active) values
  ('32000000-0000-4000-8000-000000000001', 't_co_32', 'co_owner', true);

update auth.users
   set encrypted_password = extensions.crypt('123456', extensions.gen_salt('bf'))
 where id = '11111111-1111-4111-8111-111111111111';

insert into auth.sessions (user_id) values
  ('11111111-1111-4111-8111-111111111111'),
  ('11111111-1111-4111-8111-111111111111'),
  ('32000000-0000-4000-8000-000000000001'),
  ('33333333-3333-4333-8333-333333333333');

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

-- Owner new PIN of 6 or 7 digits rejected.
select testkit.assert_error('pin_must_be_8_to_12_digits',
  $$select admin_reset_pin('11111111-1111-4111-8111-111111111111', '123456', '123456')$$);
select testkit.assert_error('pin_must_be_8_to_12_digits',
  $$select admin_reset_pin('11111111-1111-4111-8111-111111111111', '1234567', '123456')$$);

-- Self-reset without current PIN or with wrong current PIN rejected; hash & sessions untouched.
select testkit.assert_error('current_pin_required',
  $$select admin_reset_pin('11111111-1111-4111-8111-111111111111', '12345678')$$);
select testkit.assert_error('current_pin_required',
  $$select admin_reset_pin('11111111-1111-4111-8111-111111111111', '12345678', '')$$);
select testkit.assert_error('current_pin_incorrect',
  $$select admin_reset_pin('11111111-1111-4111-8111-111111111111', '12345678', '999999')$$);

reset role;
select testkit.assert_true(
  (select extensions.crypt('123456', encrypted_password) = encrypted_password
     from auth.users where id = '11111111-1111-4111-8111-111111111111')
  and (select count(*) from auth.sessions where user_id = '11111111-1111-4111-8111-111111111111') = 2,
  'OA-3: failed self-reset leaves owner hash and sessions intact');

-- Non-self resets (co_owner 6-digit, staff 4-digit) need NO current PIN and delete target sessions only.
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select admin_reset_pin('32000000-0000-4000-8000-000000000001', '654321');
select admin_reset_pin('33333333-3333-4333-8333-333333333333', '4321');

reset role;
select testkit.assert_true(
  (select count(*) from auth.sessions where user_id = '32000000-0000-4000-8000-000000000001') = 0
  and (select count(*) from auth.sessions where user_id = '33333333-3333-4333-8333-333333333333') = 0
  and (select count(*) from auth.sessions where user_id = '11111111-1111-4111-8111-111111111111') = 2,
  'OA-3: non-self resets succeed without current PIN and delete target sessions only');

-- Legacy 6-digit owner self-resets to 8 digits -> succeeds, hash changed, ALL caller sessions deleted.
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select admin_reset_pin('11111111-1111-4111-8111-111111111111', '87654321', '123456');

reset role;
select testkit.assert_true(
  (select extensions.crypt('87654321', encrypted_password) = encrypted_password
     from auth.users where id = '11111111-1111-4111-8111-111111111111')
  and (select count(*) from auth.sessions where user_id = '11111111-1111-4111-8111-111111111111') = 0,
  'OA-3: legacy 6-digit owner self-reset to 8 digits updates hash and deletes ALL caller sessions');

-- guard_auth_password_change (0035) still blocks direct password updates by authenticated & supabase_auth_admin.
grant usage on schema auth to supabase_auth_admin;
grant select, update on auth.users to authenticated, supabase_auth_admin;
grant usage on schema testkit to supabase_auth_admin;
grant execute on all functions in schema testkit to supabase_auth_admin;

set local role authenticated;
select testkit.assert_error('pin_change_owner_only',
  $$update auth.users set encrypted_password = 'bad'
     where id = '11111111-1111-4111-8111-111111111111'$$);
set local role supabase_auth_admin;
select testkit.assert_error('pin_change_owner_only',
  $$update auth.users set encrypted_password = 'bad'
     where id = '11111111-1111-4111-8111-111111111111'$$);

rollback;
reset role;

select '32_pre_pilot_hardening_pack2: all assertions passed';
