-- 37_payments_fix_pack_f.sql — Fix Pack F (migration 0064) DB rules:
--   M1 (P2, P18)  — set-based collections_summary() equivalence vs agent_outstanding()
--                   across all agents including damage charges + bounded-range damage + OM gate
--   M2 (P9)       — create_standalone_payment() idempotency (single & split) +
--                   check_recent_duplicate_payment_any() cross-staff 15-min window
--   M3 (P6)       — atomic delete_agent_payment() rules (Rule A, same-day, month-lock,
--                   linked_payment_immutable, reason >= 2, non-OM credit_limit, audit_log)
--   M4 (P12)      — pair_id set & equal on split payments, NULL on single-kind
--   M5 (P13)      — payments_before_write() kind / client_request_id / pair_id immutability
--   M6 (P14)      — zzz_payments_change_reason UPDATE & DELETE require trimmed length >= 2
--   M7 (P16)      — notify_on_payment_change() notifies linked agent on UPDATE & DELETE
--                   while preserving OM notifications
--   M8 (P17, P18) — new descending indexes present alongside 0060 index + RPC grants

-- =========================================================================
-- 1. M1 (P2, P18): set-based collections_summary() equivalence, bounded
--    damage inclusion, and OM gate
-- =========================================================================
begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

-- Baseline all-time equivalence on every agent in fixture.
select testkit.assert_true(
  not exists (
    select 1
      from public.agents a
      full outer join public.collections_summary(null, null) cs on cs.agent_id = a.id
     where cs.agent_id is null
        or a.id is null
        or cs.outstanding <> public.agent_outstanding(a.id)
  ),
  '1a: baseline collections_summary(null,null) matches agent_outstanding(a.id) for every agent');

-- Add damage charges: one today for Agent A (6,000), one 10 days ago for Agent B (3,000 via replica).
insert into public.damage_items (id, name, unit_price, destroys_bottle)
values ('da640000-0000-4000-8000-000000000001', 'Bottle Damage 0064', 3000, true);

insert into public.agent_damage_charges (id, agent_id, item_id, item_name, unit_price, qty, total)
values ('dc640000-0000-4000-8000-000000000001',
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        'da640000-0000-4000-8000-000000000001', 'Bottle Damage 0064', 3000, 2, 6000);

reset role;
set local session_replication_role = 'replica';
insert into public.agent_damage_charges (
  id, charge_date, agent_id, item_id, item_name, unit_price, qty, total, destroys_bottle, created_at
) values (
  'dc640000-0000-4000-8000-000000000002',
  ((now() at time zone 'Asia/Yangon')::date - 10),
  'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
  'da640000-0000-4000-8000-000000000001', 'Bottle Damage 0064', 3000, 1, 3000, true,
  now() - interval '10 days'
);
set local session_replication_role = 'origin';

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

-- All-time equivalence WITH damage charges.
-- Agent A: baseline 1350 + 6000 = 7350; Agent B: baseline 900 + 3000 = 3900; Agent C: 0.
select testkit.assert_true(
  not exists (
    select 1
      from public.agents a
      full outer join public.collections_summary(null, null) cs on cs.agent_id = a.id
     where cs.agent_id is null
        or a.id is null
        or cs.outstanding <> public.agent_outstanding(a.id)
  )
  and (select damage_charges from public.collections_summary(null, null) where agent_id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa') = 6000
  and (select outstanding    from public.collections_summary(null, null) where agent_id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa') = 7350
  and (select damage_charges from public.collections_summary(null, null) where agent_id = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb') = 3000
  and (select outstanding    from public.collections_summary(null, null) where agent_id = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb') = 3900,
  '1b: collections_summary(null,null) includes damage_charges and equals agent_outstanding() for every agent');

-- Bounded range [today, today]: includes Agent A's today entry (600) + today damage (6000) = 6600;
-- excludes Agent B's 10-day-old damage (3000) so Agent B has damage=0, sales=900, outstanding=900.
do $$
declare
  v_today date := (now() at time zone 'Asia/Yangon')::date;
  v_a     record;
  v_b     record;
begin
  select * into v_a
    from public.collections_summary(v_today, v_today)
   where agent_id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
  select * into v_b
    from public.collections_summary(v_today, v_today)
   where agent_id = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';

  perform testkit.assert_true(
    v_a.sales = 600 and v_a.damage_charges = 6000 and v_a.outstanding = 6600
    and v_b.sales = 900 and v_b.damage_charges = 0 and v_b.outstanding = 900,
    '1c: bounded collections_summary(today,today) includes in-range damage and excludes out-of-range damage');
end $$;

-- OM gate: staff and agent rejected with SQLSTATE 42501.
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
do $$
declare v_state text;
begin
  begin
    perform * from public.collections_summary(null, null);
    raise exception 'expected forbidden for staff';
  exception when others then
    v_state := sqlstate;
  end;
  perform testkit.assert_true(v_state = '42501', '1d: staff blocked from collections_summary with 42501');
end $$;

select set_config('request.jwt.claims', '{"sub":"44444444-4444-4444-8444-444444444444"}', true);
select testkit.assert_error('forbidden', $$select * from public.collections_summary(null, null)$$);

rollback;
reset role;

-- =========================================================================
-- 2. M2 (P9) + M4 (P12): create_standalone_payment() idempotency, pair_id,
--    and check_recent_duplicate_payment_any()
-- =========================================================================
begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);

do $$
declare
  v_req_split  uuid := '64000001-1111-4111-8111-111111111111';
  v_req_single uuid := '64000002-1111-4111-8111-111111111111';
  v_req_adv    uuid := '64000003-1111-4111-8111-111111111111';
  v_r1         jsonb;
  v_r2         jsonb;
  v_pair       uuid;
  v_s1         jsonb;
  v_s2         jsonb;
  v_a1         jsonb;
  v_a2         jsonb;
begin
  -- 2a: Split payment on Agent A (outstanding 1350, pay 2000 -> 1350 old_debt + 650 regular).
  v_r1 := public.create_standalone_payment(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 2000, 'cash',
    '33333333-3333-4333-8333-333333333333', 'split idem test', null, v_req_split
  );
  v_r2 := public.create_standalone_payment(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 2000, 'cash',
    '33333333-3333-4333-8333-333333333333', 'split idem test', null, v_req_split
  );
  v_pair := (v_r1 ->> 'pair_id')::uuid;

  perform testkit.assert_true(
    v_r1 = v_r2
    and v_pair is not null
    and (v_r1 ->> 'debt_part')::bigint = 1350
    and (v_r1 ->> 'rest_part')::bigint = 650
    and (v_r1 ->> 'amount')::bigint = 2000
    and jsonb_array_length(v_r1 -> 'payment_ids') = 2
    and (select count(*) from public.agent_payments where pair_id = v_pair) = 2
    and (select count(*) from public.agent_payments where client_request_id = v_req_split) = 1
    and public.agent_outstanding('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa') = -650,
    '2a: split payment sets shared pair_id and replays idempotently without duplicate rows');

  -- 2b: Single-kind old_debt payment on Agent B (outstanding 900, pay 500 -> pair_id NULL).
  v_s1 := public.create_standalone_payment(
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 500, 'kbzpay',
    '33333333-3333-4333-8333-333333333333', 'single debt test', null, v_req_single
  );
  v_s2 := public.create_standalone_payment(
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 500, 'kbzpay',
    '33333333-3333-4333-8333-333333333333', 'single debt test', null, v_req_single
  );

  perform testkit.assert_true(
    v_s1 = v_s2
    and (v_s1 ->> 'pair_id') is null
    and jsonb_array_length(v_s1 -> 'payment_ids') = 1
    and (select pair_id from public.agent_payments where client_request_id = v_req_single) is null
    and (select count(*) from public.agent_payments where client_request_id = v_req_single) = 1
    and public.agent_outstanding('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb') = 400,
    '2b: single-kind old_debt payment leaves pair_id NULL and replays idempotently');

  -- 2c: Single-kind regular (advance) payment on Agent C (outstanding 0, pay 400 -> pair_id NULL).
  v_a1 := public.create_standalone_payment(
    'cccccccc-cccc-4ccc-8ccc-cccccccccccc', 400, 'wavepay',
    '33333333-3333-4333-8333-333333333333', 'single adv test', null, v_req_adv
  );
  v_a2 := public.create_standalone_payment(
    'cccccccc-cccc-4ccc-8ccc-cccccccccccc', 400, 'wavepay',
    '33333333-3333-4333-8333-333333333333', 'single adv test', null, v_req_adv
  );

  perform testkit.assert_true(
    v_a1 = v_a2
    and (v_a1 ->> 'pair_id') is null
    and (v_a1 ->> 'debt_part')::bigint = 0
    and (v_a1 ->> 'rest_part')::bigint = 400
    and public.agent_outstanding('cccccccc-cccc-4ccc-8ccc-cccccccccccc') = -400,
    '2c: single-kind regular payment leaves pair_id NULL and replays idempotently');
end $$;

-- 2d: Cross-staff replay of Staff 1's client_request_id is rejected with 42501.
select set_config('request.jwt.claims', '{"sub":"66666666-6666-4666-8666-666666666666"}', true);
do $$
declare v_state text;
begin
  begin
    perform public.create_standalone_payment(
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 2000, 'cash',
      '66666666-6666-4666-8666-666666666666', 'stolen', null,
      '64000001-1111-4111-8111-111111111111'::uuid
    );
    raise exception 'expected forbidden on cross-staff replay';
  exception when others then
    v_state := sqlstate;
  end;
  perform testkit.assert_true(v_state = '42501', '2d: cross-staff client_request_id replay blocked with 42501');
end $$;

-- 2e: check_recent_duplicate_payment_any() detects BOTH split pair (2000) and
-- single payment (500) across staff (Staff 2 sees Staff 1's recent payment).
do $$
declare
  v_today date := (now() at time zone 'Asia/Yangon')::date;
  v_dup_split  record;
  v_dup_single record;
  v_dup_miss   record;
begin
  select * into v_dup_split
    from public.check_recent_duplicate_payment_any(
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 2000, v_today
    );
  select * into v_dup_single
    from public.check_recent_duplicate_payment_any(
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 500, v_today
    );
  select * into v_dup_miss
    from public.check_recent_duplicate_payment_any(
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 999, v_today
    );

  perform testkit.assert_true(
    v_dup_split.found = true and v_dup_split.created_at is not null and v_dup_split.creator_display is not null
    and v_dup_single.found = true and v_dup_single.creator_display is not null
    and v_dup_miss.found = false and v_dup_miss.created_at is null,
    '2e: check_recent_duplicate_payment_any() matches split pairs & single payments across staff');
end $$;

-- 2f: Payments older than 15 minutes are NOT matched.
reset role;
set local session_replication_role = 'replica';
update public.agent_payments
   set created_at = now() - interval '20 minutes'
 where client_request_id = '64000002-1111-4111-8111-111111111111';
set local session_replication_role = 'origin';

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"66666666-6666-4666-8666-666666666666"}', true);
select testkit.assert_true(
  (select found from public.check_recent_duplicate_payment_any(
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 500, (now() at time zone 'Asia/Yangon')::date
  )) = false,
  '2f: payments older than 15 minutes do not trigger duplicate match');

-- 2g: Agent role is blocked from check_recent_duplicate_payment_any() with 42501.
select set_config('request.jwt.claims', '{"sub":"44444444-4444-4444-8444-444444444444"}', true);
do $$
declare v_state text;
begin
  begin
    perform * from public.check_recent_duplicate_payment_any(
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 2000, (now() at time zone 'Asia/Yangon')::date
    );
    raise exception 'expected forbidden for agent';
  exception when others then
    v_state := sqlstate;
  end;
  perform testkit.assert_true(v_state = '42501', '2g: agent blocked from check_recent_duplicate_payment_any with 42501');
end $$;

rollback;
reset role;

-- =========================================================================
-- 3. M3 (P6): Atomic delete_agent_payment(p_payment_id, p_reason)
-- =========================================================================
begin;

-- Prepare: Staff 1 creates a standalone payment on Agent B, an entry-linked
-- payment on Agent A, and a locked-month payment created today (replica).
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);

-- Create standalone payment via RPC (Agent B debt 900 -> pay 300).
do $$
declare
  v_res jsonb;
  v_pid uuid;
  v_eid jsonb;
  v_linked_id uuid;
begin
  v_res := public.create_standalone_payment(
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 300, 'cash',
    '33333333-3333-4333-8333-333333333333', 'del test'
  );
  v_pid := (v_res -> 'payment_ids' ->> 0)::uuid;
  perform set_config('test.del_pid', v_pid::text, true);

  -- Create entry with linked payment (Agent A debt 1350, deliver 2=600, cash 1000 -> linked 400).
  v_eid := public.create_entry_with_payment(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 2, 0, 300, 1000,
    '33333333-3333-4333-8333-333333333333', 'linked test'
  );
  select id into v_linked_id
    from public.agent_payments
   where source_entry_id = (v_eid ->> 'entry_id')::uuid
   limit 1;
  perform set_config('test.linked_pid', v_linked_id::text, true);
end $$;

-- 3a: Entry-linked payment cannot be deleted via delete_agent_payment.
select testkit.assert_error('linked_payment_immutable',
  $$select public.delete_agent_payment(current_setting('test.linked_pid')::uuid, 'linked test reason')$$);

-- 3b: Reason < 2 chars rejected.
select testkit.assert_error('change_reason_required',
  $$select public.delete_agent_payment(current_setting('test.del_pid')::uuid, 'x')$$);
select testkit.assert_error('change_reason_required',
  $$select public.delete_agent_payment(current_setting('test.del_pid')::uuid, '   ')$$);

-- 3c: Rule A — Staff 2 cannot delete Staff 1's payment (42501).
select set_config('request.jwt.claims', '{"sub":"66666666-6666-4666-8666-666666666666"}', true);
do $$
declare v_state text;
begin
  begin
    perform public.delete_agent_payment(current_setting('test.del_pid')::uuid, 'other staff');
    raise exception 'expected 42501';
  exception when others then
    v_state := sqlstate;
  end;
  perform testkit.assert_true(v_state = '42501', '3c: Rule A blocks other staff deleting payment with 42501');
end $$;

-- 3d: Agent role blocked (42501).
select set_config('request.jwt.claims', '{"sub":"44444444-4444-4444-8444-444444444444"}', true);
do $$
declare v_state text;
begin
  begin
    perform public.delete_agent_payment(current_setting('test.del_pid')::uuid, 'agent try');
    raise exception 'expected 42501';
  exception when others then
    v_state := sqlstate;
  end;
  perform testkit.assert_true(v_state = '42501', '3d: agent role blocked from delete_agent_payment with 42501');
end $$;

-- 3e: Same-day guard blocks deleting yesterday's payment (even for Owner).
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select testkit.assert_error('same_day_only',
  $$select public.delete_agent_payment('e0000000-0000-4000-8000-000000000003'::uuid, 'owner old try')$$);

-- 3f: Month-lock guard blocks deleting locked-month payment created today (even for Owner).
reset role;
set local session_replication_role = 'replica';
insert into public.agent_payments (id, payment_date, agent_id, amount, method, kind, created_by, created_at)
values ('64000009-0000-4000-8000-000000000001', date '2020-01-15',
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 200, 'cash', 'old_debt',
        '11111111-1111-4111-8111-111111111111', now());
set local session_replication_role = 'origin';

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select testkit.assert_error('month_locked',
  $$select public.delete_agent_payment('64000009-0000-4000-8000-000000000001'::uuid, 'locked month try')$$);

-- 3g: Non-OM credit_limit guard on delete_agent_payment (Agent B outstanding=600,
-- set credit_limit=700 -> deleting 300 payment pushes outstanding to 900 > 700 -> blocked for staff!).
reset role;
update public.agents set credit_limit = 700 where id = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
select testkit.assert_error('credit_limit',
  $$select public.delete_agent_payment(current_setting('test.del_pid')::uuid, 'would exceed limit')$$);

-- Clear credit limit and verify Staff 1 can atomically delete own payment + audit_log captures reason.
reset role;
update public.agents set credit_limit = 0 where id = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
select public.delete_agent_payment(current_setting('test.del_pid')::uuid, 'မှားထည့်မိ');

reset role;
select testkit.assert_true(
  not exists (select 1 from public.agent_payments where id = current_setting('test.del_pid')::uuid)
  and exists (
    select 1 from public.audit_log
     where table_name = 'agent_payments'
       and action = 'delete'
       and row_id = current_setting('test.del_pid')
       and old_data ->> 'change_reason' = 'မှားထည့်မိ'
  ),
  '3h: delete_agent_payment atomically deletes row and records change_reason in audit_log');

rollback;
reset role;

-- =========================================================================
-- 4. M5 (P13) + M6 (P14): kind / client_request_id / pair_id immutability
--    and zzz_payments_change_reason >= 2 chars on UPDATE & DELETE
-- =========================================================================
begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

do $$
declare
  v_res jsonb;
  v_pid uuid;
begin
  -- Split payment on Agent A (1350 debt, pay 1600 -> old_debt 1350 + regular 250 with pair_id & client_request_id).
  v_res := public.create_standalone_payment(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 1600, 'cash',
    '11111111-1111-4111-8111-111111111111', 'imm test', null,
    '64000010-1111-4111-8111-111111111111'::uuid
  );
  v_pid := (v_res -> 'payment_ids' ->> 0)::uuid;
  perform set_config('test.imm_pid', v_pid::text, true);
end $$;

-- 4a: M5 kind is immutable on UPDATE.
select testkit.assert_error('kind_immutable',
  $$update public.agent_payments
       set kind = 'regular', change_reason = 'try flip kind'
     where id = current_setting('test.imm_pid')::uuid$$);

-- 4b: M5 client_request_id is immutable on UPDATE.
select testkit.assert_error('client_request_id_immutable',
  $$update public.agent_payments
       set client_request_id = null, change_reason = 'try clear req id'
     where id = current_setting('test.imm_pid')::uuid$$);

-- 4c: M5 pair_id is immutable on UPDATE.
select testkit.assert_error('pair_id_immutable',
  $$update public.agent_payments
       set pair_id = null, change_reason = 'try clear pair id'
     where id = current_setting('test.imm_pid')::uuid$$);

-- 4d: M6 UPDATE requires trimmed change_reason >= 2 chars (1-char fails, 2-char passes).
select testkit.assert_error('change_reason_required',
  $$update public.agent_payments
       set amount = 1300, change_reason = 'a'
     where id = current_setting('test.imm_pid')::uuid$$);

update public.agent_payments
   set amount = 1300, change_reason = 'ab'
 where id = current_setting('test.imm_pid')::uuid;

select testkit.assert_true(
  (select amount from public.agent_payments where id = current_setting('test.imm_pid')::uuid) = 1300,
  '4d: 2-char change_reason passes on payment UPDATE');

-- 4e: M6 DELETE requires trimmed old.change_reason >= 2 chars (1-char stamp fails, 2-char passes).
update public.agent_payments
   set change_reason = 'x'
 where id = current_setting('test.imm_pid')::uuid;

select testkit.assert_error('change_reason_required',
  $$delete from public.agent_payments where id = current_setting('test.imm_pid')::uuid$$);

update public.agent_payments
   set change_reason = 'xy'
 where id = current_setting('test.imm_pid')::uuid;

delete from public.agent_payments where id = current_setting('test.imm_pid')::uuid;

select testkit.assert_true(
  not exists (select 1 from public.agent_payments where id = current_setting('test.imm_pid')::uuid),
  '4e: 2-char change_reason passes on payment DELETE');

rollback;
reset role;

-- =========================================================================
-- 5. M7 (P16): notify_on_payment_change() notifies linked active agent user
--    on standalone payment UPDATE & DELETE while keeping OM notices intact
-- =========================================================================
begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

do $$
declare
  v_res jsonb;
  v_pid uuid;
begin
  v_res := public.create_standalone_payment(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 500, 'cash',
    '11111111-1111-4111-8111-111111111111', 'notify test'
  );
  v_pid := (v_res -> 'payment_ids' ->> 0)::uuid;
  perform set_config('test.not_pid', v_pid::text, true);
end $$;

-- Edit amount 500 -> 700.
update public.agent_payments
   set amount = 700, change_reason = 'ပမာဏအမှန်'
 where id = current_setting('test.not_pid')::uuid;

reset role;
select testkit.assert_true(
  exists (
    select 1 from public.notifications
     where user_id = '44444444-4444-4444-8444-444444444444'
       and kind = 'receipt'
       and link = '/my'
       and tag = 'payment_edit:' || current_setting('test.not_pid')
       and body like '%500→700%'
       and body like '%ပေးချေငွေ%'
  )
  and exists (
    select 1 from public.notifications
     where user_id = '22222222-2222-4222-8222-222222222222'
       and kind = 'payment_edit'
       and tag = 'payment_edit:' || current_setting('test.not_pid')
  ),
  '5a: standalone payment UPDATE notifies both linked agent (before->after) and OM');

-- Delete via delete_agent_payment.
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select public.delete_agent_payment(current_setting('test.not_pid')::uuid, 'ထပ်ထည့်မိ');

reset role;
select testkit.assert_true(
  exists (
    select 1 from public.notifications
     where user_id = '44444444-4444-4444-8444-444444444444'
       and kind = 'receipt'
       and link = '/my'
       and tag = 'payment_delete:' || current_setting('test.not_pid')
       and body like '%700%'
       and body like '%ဖျက်သိမ်း%'
  )
  and exists (
    select 1 from public.notifications
     where user_id = '22222222-2222-4222-8222-222222222222'
       and kind = 'payment_delete'
       and tag = 'payment_delete:' || current_setting('test.not_pid')
  ),
  '5b: standalone payment DELETE notifies both linked agent (cancellation) and OM');

rollback;
reset role;

-- =========================================================================
-- 6. M8 (P17, P18): Indexes & RPC privilege hygiene
-- =========================================================================
begin;

select testkit.assert_true(
  exists (select 1 from pg_indexes where schemaname = 'public' and indexname = 'agent_payments_created_desc_idx')
  and exists (select 1 from pg_indexes where schemaname = 'public' and indexname = 'agent_payments_date_created_desc_idx')
  and exists (select 1 from pg_indexes where schemaname = 'public' and indexname = 'agent_payments_date_created_idx')
  and exists (select 1 from pg_indexes where schemaname = 'public' and indexname = 'agent_payments_client_request_id_uidx')
  and exists (select 1 from pg_indexes where schemaname = 'public' and indexname = 'agent_payments_pair_id_idx'),
  '6a: all new Pack F indexes exist alongside 0060 index');

select testkit.assert_true(
  has_function_privilege('authenticated', 'public.collections_summary(date,date)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.collections_summary(date,date)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.create_standalone_payment(uuid,bigint,text,uuid,text,date,uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.create_standalone_payment(uuid,bigint,text,uuid,text,date,uuid)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.check_recent_duplicate_payment_any(uuid,bigint,date)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.check_recent_duplicate_payment_any(uuid,bigint,date)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.delete_agent_payment(uuid,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.delete_agent_payment(uuid,text)', 'EXECUTE'),
  '6b: all Pack F RPCs granted to authenticated only (not anon)');

do $$ begin raise notice '37_payments_fix_pack_f: all assertions passed'; end $$;

rollback;
