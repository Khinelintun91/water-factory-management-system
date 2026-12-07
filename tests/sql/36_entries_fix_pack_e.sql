-- 36_entries_fix_pack_e.sql — Home Fix Pack E (migration 0063) DB rules:
--   M1 (E18)  — set-based agent_held_totals() exact equivalence vs agent_held(a.id)
--               across entries, destroys_bottle damage, waived loss, settlements; gate check
--   M2 (E10b) — create_entry_with_payment() idempotency via p_client_request_id
--   M3 (E4)   — entry_edit_context() gate (Rule A + same-day + month-lock + 42501)
--               and linked cash visibility across OM rewrite
--   M4 (E10a) — check_recent_duplicate_any() cross-staff 15-min match, window boundary,
--               agent role rejection (42501)
--   M5 (E5)   — atomic delete_daily_entry() (Rule A, same-day, month-lock, reason>=2,
--               cascade delete + audit_log)
--   M6 (E17)  — credit_limit accounts for visit total cash (limit 50k, out 60k,
--               due 30k: cash 50k -> succeeds proj 40k; cash 0 -> blocked proj 90k)
--   M7 (E15)  — zzz_entries_change_reason DELETE requires >= 2 chars; notes-only UPDATE kept
--   M8 (E19)  — daily_entries_date_created_desc_idx present alongside 0060 index
--   Grants    — privilege hygiene on all new/updated RPCs

-- =========================================================================
-- 1. M1 (E18): agent_held_totals() set-based equivalence + gate
-- =========================================================================
begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

-- Baseline equivalence on every agent in fixture.
select testkit.assert_true(
  not exists (
    select 1
      from public.agents a
      full outer join public.agent_held_totals() h on h.agent_id = a.id
     where h.agent_id is null
        or a.id is null
        or h.held <> public.agent_held(a.id)::bigint
  ),
  '1a: baseline agent_held_totals() matches public.agent_held(a.id) for every agent');

-- Add all 4 held-reducing event types: damage (destroys_bottle=true),
-- waived fleet_events (agent_loss_waived), and settlement on Agent C / Agent A.
insert into public.damage_items (id, name, unit_price, destroys_bottle)
values ('da630000-0000-4000-8000-000000000001', 'Whole bottle 0063', 3000, true);

insert into public.agent_damage_charges (id, agent_id, item_id, item_name, unit_price, qty, total)
values ('dc630000-0000-4000-8000-000000000001',
        'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
        'da630000-0000-4000-8000-000000000001', 'Whole bottle 0063', 3000, 2, 6000);

insert into public.fleet_events (kind, qty, agent_id, reason)
values ('agent_loss_waived', -1, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'waived 1 bottle test');

-- Settle Agent B's 900 debt and close out with 2 returned + 1 missing (tests agent_settlements deduction).
insert into public.agent_payments (payment_date, agent_id, amount, method)
values ((now() at time zone 'Asia/Yangon')::date, 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 900, 'cash');
select public.finalize_closeout('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 2, 1000, 'Pack E closeout');

select testkit.assert_true(
  not exists (
    select 1
      from public.agents a
      full outer join public.agent_held_totals() h on h.agent_id = a.id
     where h.agent_id is null
        or a.id is null
        or h.held <> public.agent_held(a.id)::bigint
  )
  and (select held from public.agent_held_totals() where agent_id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa') = 4
  and (select held from public.agent_held_totals() where agent_id = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb') = 0
  and (select held from public.agent_held_totals() where agent_id = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc') = 8,
  '1b: agent_held_totals() matches agent_held() across entries, damage, waived loss, and settlements');

-- Staff succeeds (EntriesPage caller); agent role is rejected.
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
select testkit.assert_true(
  (select count(*) from public.agent_held_totals()) = (select count(*) from public.agents),
  '1c: staff can call agent_held_totals()');

select set_config('request.jwt.claims', '{"sub":"44444444-4444-4444-8444-444444444444"}', true);
select testkit.assert_error('forbidden', $$select * from public.agent_held_totals()$$);

rollback;
reset role;

-- =========================================================================
-- 2. M2 (E10b): create_entry_with_payment() idempotency via client_request_id
-- =========================================================================
begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);

do $$
declare
  v_req_id uuid := '11111111-2222-4333-8444-555555555555';
  v_r1     jsonb;
  v_r2     jsonb;
  v_eid    uuid;
begin
  -- Agent A starts at outstanding 1350. Deliver 2 (600), cash 2500 ->
  -- paid_today=600, paid_old_debt=1350, overpayment=550, new_outstanding=-550.
  v_r1 := public.create_entry_with_payment(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 2, 0, 300, 2500,
    '33333333-3333-4333-8333-333333333333', 'idem test', null, v_req_id
  );
  v_r2 := public.create_entry_with_payment(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 2, 0, 300, 2500,
    '33333333-3333-4333-8333-333333333333', 'idem test', null, v_req_id
  );
  v_eid := (v_r1 ->> 'entry_id')::uuid;

  perform testkit.assert_true(
    v_r1 = v_r2
    and (select count(*) from public.daily_entries where client_request_id = v_req_id) = 1
    and (select count(*) from public.agent_payments where source_entry_id = v_eid) = 2
    and public.agent_outstanding('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa') = -550,
    '2a: replaying same client_request_id returns identical result with 1 entry and 1 set of linked payments');
end $$;

-- Another staff member replaying Staff A's client_request_id is rejected (42501).
select set_config('request.jwt.claims', '{"sub":"66666666-6666-4666-8666-666666666666"}', true);
select testkit.assert_error('forbidden',
  $$select public.create_entry_with_payment(
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 2, 0, 300, 2500,
      '66666666-6666-4666-8666-666666666666', 'stolen id', null,
      '11111111-2222-4333-8444-555555555555')$$);

-- Updating client_request_id on an existing entry is blocked.
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select testkit.assert_error('client_request_id_immutable',
  $$update public.daily_entries
       set client_request_id = '22222222-2222-4333-8444-555555555555',
           change_reason = 'tamper'
     where client_request_id = '11111111-2222-4333-8444-555555555555'$$);

rollback;
reset role;

-- =========================================================================
-- 3. M3 (E4): entry_edit_context() gate + linked payment read across OM edit
-- =========================================================================
begin;

-- Staff A creates entry with received_by = Staff B (6666...) and overpayment.
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);

do $$
declare
  v_r jsonb;
begin
  v_r := public.create_entry_with_payment(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 2, 0, 300, 1000,
    '66666666-6666-4666-8666-666666666666', 'e4 scenario');
  perform set_config('wf.e4_entry_id', (v_r ->> 'entry_id'), true);
end $$;

-- Owner edits cash 1000 -> 1200 (keeping received_by = Staff B):
-- linked payment is rewritten with created_by = Owner, received_by = Staff B (600 old_debt).
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select public.edit_daily_entry(
  current_setting('wf.e4_entry_id')::uuid,
  2, 0, 1200,
  '66666666-6666-4666-8666-666666666666',
  'owner edited',
  'owner cash fix'
);

-- Staff A (creator of daily_entries, invisible to linked agent_payments under 0046!)
-- calls entry_edit_context -> gets exact linked_payments_sum = 600 and agent_balance = 750.
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
select testkit.assert_true(
  (select linked_payments_sum = 600 and agent_balance = 750
     from public.entry_edit_context(current_setting('wf.e4_entry_id')::uuid)),
  '3a: Staff A gets exact linked_payments_sum=600 and agent_balance=750 via entry_edit_context after OM rewrite');

-- Owner also succeeds on Staff A's same-day row.
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select testkit.assert_true(
  (select linked_payments_sum = 600 and agent_balance = 750
     from public.entry_edit_context(current_setting('wf.e4_entry_id')::uuid)),
  '3b: OM gets exact context on staff same-day entry');

-- Staff B (even though received_by = Staff B!) cannot edit Staff A's row -> SQLSTATE 42501.
select set_config('request.jwt.claims', '{"sub":"66666666-6666-4666-8666-666666666666"}', true);
do $$
declare v_state text := '';
begin
  perform * from public.entry_edit_context(current_setting('wf.e4_entry_id')::uuid);
exception when others then
  v_state := sqlstate;
end;
$$;
select testkit.assert_error('forbidden',
  format('select * from public.entry_edit_context(%L::uuid)', current_setting('wf.e4_entry_id')));
do $$
declare v_state text := '';
begin
  begin
    perform * from public.entry_edit_context(current_setting('wf.e4_entry_id')::uuid);
  exception when others then
    v_state := sqlstate;
  end;
  perform testkit.assert_true(v_state = '42501', '3c: Staff B entry_edit_context raises SQLSTATE 42501');
end $$;

-- Agent role -> 42501.
select set_config('request.jwt.claims', '{"sub":"44444444-4444-4444-8444-444444444444"}', true);
select testkit.assert_error('forbidden',
  format('select * from public.entry_edit_context(%L::uuid)', current_setting('wf.e4_entry_id')));

-- Yesterday's entry -> 42501 even for Owner (same-day guard).
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
do $$
declare v_state text := '';
begin
  begin
    perform * from public.entry_edit_context('e0000000-0000-4000-8000-000000000001'::uuid);
  exception when others then
    v_state := sqlstate;
  end;
  perform testkit.assert_true(v_state = '42501', '3d: Owner entry_edit_context on yesterday row raises SQLSTATE 42501');
end $$;

-- Locked current month -> 42501 even for Owner.
reset role;
insert into public.month_locks (month, locked_by)
values (date_trunc('month', (now() at time zone 'Asia/Yangon')::date)::date,
        '11111111-1111-4111-8111-111111111111')
on conflict do nothing;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select testkit.assert_error('forbidden',
  format('select * from public.entry_edit_context(%L::uuid)', current_setting('wf.e4_entry_id')));

rollback;
reset role;

-- =========================================================================
-- 4. M4 (E10a): check_recent_duplicate_any() cross-staff match + boundaries
-- =========================================================================
begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);

do $$
declare
  v_r jsonb;
begin
  v_r := public.create_entry_with_payment(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 7, 2, 300, 2100,
    '33333333-3333-4333-8333-333333333333', 'dup probe');
  perform set_config('wf.dup_entry_id', (v_r ->> 'entry_id'), true);
end $$;

-- Staff B cannot see Staff A's entry via RLS, yet check_recent_duplicate_any matches it!
select set_config('request.jwt.claims', '{"sub":"66666666-6666-4666-8666-666666666666"}', true);
select testkit.assert_true(
  not exists (select 1 from public.daily_entries where id = current_setting('wf.dup_entry_id')::uuid)
  and (select found and created_at is not null and creator_display = 't_staff'
         from public.check_recent_duplicate_any(
           'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
           (now() at time zone 'Asia/Yangon')::date,
           7, 2
         )),
  '4a: cross-staff duplicate detected via check_recent_duplicate_any despite 0046 RLS');

-- Different quantities -> found = false.
select testkit.assert_true(
  (select not found and created_at is null and creator_display is null
     from public.check_recent_duplicate_any(
       'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
       (now() at time zone 'Asia/Yangon')::date,
       7, 3
     )),
  '4b: different quantities return found=false');

-- Entry older than 15 minutes -> found = false.
reset role;
set local session_replication_role = 'replica';
update public.daily_entries
   set created_at = now() - interval '20 minutes'
 where id = current_setting('wf.dup_entry_id')::uuid;
set local session_replication_role = 'origin';

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"66666666-6666-4666-8666-666666666666"}', true);
select testkit.assert_true(
  (select not found
     from public.check_recent_duplicate_any(
       'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
       (now() at time zone 'Asia/Yangon')::date,
       7, 2
     )),
  '4c: entry older than 15 minutes returns found=false');

-- Agent role is forbidden (protects cross-agent isolation).
select set_config('request.jwt.claims', '{"sub":"44444444-4444-4444-8444-444444444444"}', true);
select testkit.assert_error('forbidden',
  $$select * from public.check_recent_duplicate_any(
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
      (now() at time zone 'Asia/Yangon')::date, 3, 0)$$);

rollback;
reset role;

-- =========================================================================
-- 5. M5 (E5): Atomic delete_daily_entry() rules + cascade + audit
-- =========================================================================
begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);

do $$
declare
  v_r jsonb;
begin
  v_r := public.create_entry_with_payment(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 2, 0, 300, 1000,
    '33333333-3333-4333-8333-333333333333', 'atomic del');
  perform set_config('wf.del_id', (v_r ->> 'entry_id'), true);
end $$;

-- 1-char reason rejected.
select testkit.assert_error('change_reason_required',
  format('select public.delete_daily_entry(%L::uuid, %L)', current_setting('wf.del_id'), 'x'));

-- Staff B cannot delete Staff A's row (Rule A -> 42501).
select set_config('request.jwt.claims', '{"sub":"66666666-6666-4666-8666-666666666666"}', true);
select testkit.assert_error('forbidden',
  format('select public.delete_daily_entry(%L::uuid, %L)', current_setting('wf.del_id'), 'not mine'));

-- Agent role rejected (42501).
select set_config('request.jwt.claims', '{"sub":"44444444-4444-4444-8444-444444444444"}', true);
select testkit.assert_error('forbidden',
  format('select public.delete_daily_entry(%L::uuid, %L)', current_setting('wf.del_id'), 'agent try'));

-- Yesterday's row rejected EVEN for Owner (same_day_only).
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select testkit.assert_error('same_day_only',
  $$select public.delete_daily_entry('e0000000-0000-4000-8000-000000000001'::uuid, 'old row')$$);

-- Staff A deletes own same-day entry with linked payment atomically.
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
select public.delete_daily_entry(current_setting('wf.del_id')::uuid, 'မှားထည့်မိ');

reset role;
select testkit.assert_true(
  not exists (select 1 from public.daily_entries where id = current_setting('wf.del_id')::uuid)
  and not exists (select 1 from public.agent_payments where source_entry_id = current_setting('wf.del_id')::uuid)
  and exists (
    select 1 from public.audit_log
     where table_name = 'daily_entries'
       and action = 'delete'
       and row_id = current_setting('wf.del_id')
       and old_data ->> 'change_reason' = 'မှားထည့်မိ'
  ),
  '5a: delete_daily_entry deletes entry + cascades linked payments + records delete audit with reason');

-- Month lock blocks delete_daily_entry EVEN for Owner.
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
do $$
declare
  v_r jsonb;
begin
  v_r := public.create_entry_with_payment(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 1, 0, 300, 300,
    '11111111-1111-4111-8111-111111111111', 'lock test');
  perform set_config('wf.lock_del_id', (v_r ->> 'entry_id'), true);
end $$;

reset role;
insert into public.month_locks (month, locked_by)
values (date_trunc('month', (now() at time zone 'Asia/Yangon')::date)::date,
        '11111111-1111-4111-8111-111111111111')
on conflict do nothing;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select testkit.assert_error('month_locked',
  format('select public.delete_daily_entry(%L::uuid, %L)', current_setting('wf.lock_del_id'), 'locked test'));

rollback;
reset role;

-- =========================================================================
-- 6. M6 (E17): credit_limit accounts for visit total cash (both directions)
--    Pinned review scenario: limit 50,000, outstanding 60,000, due 30,000:
--      - cash 50,000 -> projected 40,000 -> staff SUCCEEDS
--      - cash 0      -> projected 90,000 -> staff BLOCKED (credit_limit)
--      - cash 20,000 -> projected 70,000 -> staff BLOCKED (credit_limit)
-- =========================================================================
begin;

insert into public.agents (id, code, name, default_unit_price, deposit_per_bottle, credit_limit, active)
values ('e6300000-0000-4000-8000-000000000001', 'T63', 'Credit Test Agent', 3000, 0, 50000, true);

-- Owner creates initial 60,000 debt (20 bottles * 3,000, cash 0) — OM exempt from credit_limit.
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select public.create_entry_with_payment(
  'e6300000-0000-4000-8000-000000000001', 20, 0, 3000, 0,
  '11111111-1111-4111-8111-111111111111', 'seed 60k debt'
);

-- Switch to Staff: verify starting outstanding is 60,000.
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
select testkit.assert_true(
  public.agent_outstanding('e6300000-0000-4000-8000-000000000001') = 60000,
  '6a: baseline outstanding = 60,000 (> 50,000 limit)');

-- Cash 0 (projected 90,000 > 50,000) -> BLOCKED.
select testkit.assert_error('credit_limit',
  $$select public.create_entry_with_payment(
      'e6300000-0000-4000-8000-000000000001', 10, 0, 3000, 0,
      '33333333-3333-4333-8333-333333333333', 'zero cash blocked')$$);

-- Cash 20,000 (projected 70,000 > 50,000) -> BLOCKED.
select testkit.assert_error('credit_limit',
  $$select public.create_entry_with_payment(
      'e6300000-0000-4000-8000-000000000001', 10, 0, 3000, 20000,
      '33333333-3333-4333-8333-333333333333', 'partial cash blocked')$$);

-- Direct INSERT without RPC (due 30,000, collected 30,000 -> projected 60,000 > 50,000) -> BLOCKED.
select testkit.assert_error('credit_limit',
  $$insert into public.daily_entries (agent_id, delivered_qty, returned_qty, amount_collected)
    values ('e6300000-0000-4000-8000-000000000001', 10, 0, 30000)$$);

-- Cash 50,000 (due 30,000 + old_debt 20,000 -> projected 40,000 <= 50,000) -> SUCCEEDS!
do $$
declare
  v_r jsonb;
begin
  v_r := public.create_entry_with_payment(
    'e6300000-0000-4000-8000-000000000001', 10, 0, 3000, 50000,
    '33333333-3333-4333-8333-333333333333', 'paydown succeeds'
  );
  perform testkit.assert_true(
    (v_r ->> 'paid_today')::bigint = 30000
    and (v_r ->> 'paid_old_debt')::bigint = 20000
    and (v_r ->> 'new_outstanding')::bigint = 40000
    and public.agent_outstanding('e6300000-0000-4000-8000-000000000001') = 40000,
    '6b: staff delivery with 50,000 cash paying debt down to 40,000 (<= 50,000 limit) succeeds');
end $$;

rollback;
reset role;

-- =========================================================================
-- 7. M7 (E15): zzz_entries_change_reason DELETE >= 2 chars; notes-only UPDATE kept
-- =========================================================================
begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

insert into public.daily_entries (id, agent_id, delivered_qty, returned_qty, amount_collected)
values ('e6300000-0000-4000-8000-000000000099',
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 1, 0, 300);

-- Notes-only direct UPDATE without change_reason still passes (deliberate 0055 rule).
update public.daily_entries set notes = 'minor note'
 where id = 'e6300000-0000-4000-8000-000000000099';

-- 1-char change_reason before direct DELETE is rejected.
update public.daily_entries set change_reason = 'a'
 where id = 'e6300000-0000-4000-8000-000000000099';
select testkit.assert_error('change_reason_required',
  $$delete from public.daily_entries where id = 'e6300000-0000-4000-8000-000000000099'$$);

-- 2-char change_reason before direct DELETE succeeds.
update public.daily_entries set change_reason = 'ok'
 where id = 'e6300000-0000-4000-8000-000000000099';
delete from public.daily_entries where id = 'e6300000-0000-4000-8000-000000000099';

select testkit.assert_true(
  not exists (select 1 from public.daily_entries where id = 'e6300000-0000-4000-8000-000000000099'),
  '7a: direct DELETE requires >= 2 trimmed chars while notes-only UPDATE exemption stays');

rollback;
reset role;

-- =========================================================================
-- 8. M8 (E19) & Privilege hygiene
-- =========================================================================
select testkit.assert_true(
  exists (
    select 1 from pg_indexes
     where schemaname = 'public'
       and tablename = 'daily_entries'
       and indexname = 'daily_entries_date_created_desc_idx'
  )
  and exists (
    select 1 from pg_indexes
     where schemaname = 'public'
       and tablename = 'daily_entries'
       and indexname = 'daily_entries_date_created_idx'
  )
  and exists (
    select 1 from pg_indexes
     where schemaname = 'public'
       and tablename = 'daily_entries'
       and indexname = 'daily_entries_client_request_id_uidx'
  ),
  '8a: 0063 indexes exist alongside 0060 daily_entries_date_created_idx');

select testkit.assert_true(
  has_function_privilege('authenticated', 'public.agent_held_totals()', 'EXECUTE')
  and not has_function_privilege('anon', 'public.agent_held_totals()', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.create_entry_with_payment(uuid,integer,integer,bigint,bigint,uuid,text,date,uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.create_entry_with_payment(uuid,integer,integer,bigint,bigint,uuid,text,date,uuid)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.entry_edit_context(uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.entry_edit_context(uuid)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.check_recent_duplicate_any(uuid,date,integer,integer)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.check_recent_duplicate_any(uuid,date,integer,integer)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.delete_daily_entry(uuid,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.delete_daily_entry(uuid,text)', 'EXECUTE'),
  '8b: all 0063 RPCs granted to authenticated only (revoked from anon/public)');

select '36_entries_fix_pack_e: all assertions passed';
