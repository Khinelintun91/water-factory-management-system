-- 39_handover_pack_h.sql — Fix Pack H (migration 0066) DB rules:
--   H-A (H2)       — record_handover() OM gate, server-computed cash-only expected,
--                    no p_expected param, role guard on insert, received >= 0,
--                    note >= 2 on diff, change_reason >= 2 on update
--   H-B (H2, Opt1) — CHECK expected/received >= 0; direct insert/update spoofing
--                    received_by silently rewritten to auth.uid()
--   H-C (H3)       — non-cash (kbzpay) excluded from home_attention_counts() &
--                    send_daily_digest() handover expected; entries cash still counts;
--                    digest includes digital reconciliation & self-handover lines
--   H-D (H4, H6)   — Middle+ self-handover: high-priority notification to owner,
--                    self_handover_locked on self-edit/delete, another OM edit succeeds,
--                    non-owner DELETE blocked by RLS, shortage save notifies,
--                    today_events includes handover edits/deletes & self-handovers
--   H-E (H9)       — Primary-owner past-date expected re-sync updates expected with
--                    change_reason + notification & preserves original received_by;
--                    manager rejected (same_day_only); received change rejected
--   H-F (H8)       — Saved row on an owner-role profile counts identically in
--                    home_attention_counts() and send_daily_digest()

-- =========================================================================
-- 1. H-A: Grants, OM gate, role rejection, validation, server-computed expected
-- =========================================================================
begin;

select testkit.assert_true(
  has_function_privilege('authenticated', 'public.record_handover(uuid,date,bigint,text,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.record_handover(uuid,date,bigint,text,text)', 'EXECUTE')
  and not has_function_privilege('public', 'public.record_handover(uuid,date,bigint,text,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.send_daily_digest()', 'EXECUTE'),
  '1a: record_handover granted to authenticated only; send_daily_digest remains revoked');

-- Staff blocked 42501.
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
do $$
declare v_state text;
begin
  begin
    perform public.record_handover(
      '33333333-3333-4333-8333-333333333333',
      (now() at time zone 'Asia/Yangon')::date, 0
    );
    raise exception 'expected forbidden';
  exception when others then
    v_state := sqlstate;
  end;
  perform testkit.assert_true(v_state = '42501', '1b: staff blocked 42501 on record_handover');
end $$;

-- Agent blocked 42501.
select set_config('request.jwt.claims', '{"sub":"44444444-4444-4444-8444-444444444444"}', true);
do $$
declare v_state text;
begin
  begin
    perform public.record_handover(
      '33333333-3333-4333-8333-333333333333',
      (now() at time zone 'Asia/Yangon')::date, 0
    );
    raise exception 'expected forbidden';
  exception when others then
    v_state := sqlstate;
  end;
  perform testkit.assert_true(v_state = '42501', '1c: agent blocked 42501 on record_handover');
end $$;

-- Owner validation checks on record_handover.
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

select testkit.assert_error('invalid_employee_role',
  $$select public.record_handover('11111111-1111-4111-8111-111111111111', (now() at time zone 'Asia/Yangon')::date, 0)$$);
select testkit.assert_error('invalid_employee_role',
  $$select public.record_handover('44444444-4444-4444-8444-444444444444', (now() at time zone 'Asia/Yangon')::date, 0)$$);
select testkit.assert_error('invalid_received',
  $$select public.record_handover('33333333-3333-4333-8333-333333333333', (now() at time zone 'Asia/Yangon')::date, -100)$$);

-- Seed today cash for Staff (3333...): entry cash 1,200 + cash payment 800 + kbzpay 50,000.
insert into public.daily_entries (agent_id, delivered_qty, returned_qty, amount_collected, received_by)
values ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 4, 0, 1200, '33333333-3333-4333-8333-333333333333');
insert into public.agent_payments (agent_id, amount, method, received_by)
values ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 800, 'cash', '33333333-3333-4333-8333-333333333333');
insert into public.agent_payments (agent_id, amount, method, received_by)
values ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 50000, 'kbzpay', '33333333-3333-4333-8333-333333333333');

-- Diff without note rejected (1,500 <> server-computed 2,000).
select testkit.assert_error('note_required',
  $$select public.record_handover('33333333-3333-4333-8333-333333333333', (now() at time zone 'Asia/Yangon')::date, 1500, 'a')$$);

-- Diff WITH note succeeds; server computes expected = 2,000 (kbzpay 50,000 excluded) and sets received_by = owner.
do $$
declare v_row public.cash_handovers%rowtype;
begin
  v_row := public.record_handover(
    '33333333-3333-4333-8333-333333333333',
    (now() at time zone 'Asia/Yangon')::date,
    1500,
    'short 500 fuel'
  );
  perform testkit.assert_true(
    v_row.expected = 2000
    and v_row.received = 1500
    and v_row.received_by = '11111111-1111-4111-8111-111111111111'
    and v_row.note = 'short 500 fuel',
    '1d: record_handover computes cash-only expected=2000 server-side and forces received_by=caller');
end $$;

-- Update without change_reason rejected; update with change_reason succeeds.
select testkit.assert_error('change_reason_required',
  $$select public.record_handover('33333333-3333-4333-8333-333333333333', (now() at time zone 'Asia/Yangon')::date, 2000, null, null)$$);

do $$
declare v_row public.cash_handovers%rowtype;
begin
  v_row := public.record_handover(
    '33333333-3333-4333-8333-333333333333',
    (now() at time zone 'Asia/Yangon')::date,
    2000,
    null,
    'recounted cash box'
  );
  perform testkit.assert_true(
    v_row.expected = 2000
    and v_row.received = 2000
    and v_row.change_reason = 'recounted cash box',
    '1e: record_handover update requires and persists change_reason');
end $$;

rollback;
reset role;

-- =========================================================================
-- 2. H-B (Option 1): CHECK constraints + received_by spoof rewrite on direct DML
-- =========================================================================
begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

select testkit.assert_error('new row for relation "cash_handovers" violates check constraint "cash_handovers_expected_nonneg"',
  $$insert into public.cash_handovers (handover_date, employee_id, expected, received)
    values ((now() at time zone 'Asia/Yangon')::date, '33333333-3333-4333-8333-333333333333', -1, 0)$$);

select testkit.assert_error('new row for relation "cash_handovers" violates check constraint "cash_handovers_received_nonneg"',
  $$insert into public.cash_handovers (handover_date, employee_id, expected, received)
    values ((now() at time zone 'Asia/Yangon')::date, '33333333-3333-4333-8333-333333333333', 0, -50)$$);

-- Manager (2222...) tries direct INSERT spoofing received_by = owner (1111...) -> silently rewritten to 2222...
select set_config('request.jwt.claims', '{"sub":"22222222-2222-4222-8222-222222222222"}', true);
insert into public.cash_handovers (id, handover_date, employee_id, expected, received, received_by)
values ('c6600000-0000-4000-8000-000000000001',
        (now() at time zone 'Asia/Yangon')::date,
        '33333333-3333-4333-8333-333333333333',
        1000, 1000, '11111111-1111-4111-8111-111111111111');

select testkit.assert_true(
  (select received_by from public.cash_handovers where id = 'c6600000-0000-4000-8000-000000000001')
    = '22222222-2222-4222-8222-222222222222',
  '2a: direct insert spoofing received_by is silently rewritten to auth.uid()');

-- Owner (1111...) tries direct UPDATE spoofing received_by = manager (2222...) -> silently rewritten to 1111...
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
update public.cash_handovers
   set received = 1100, received_by = '22222222-2222-4222-8222-222222222222'
 where id = 'c6600000-0000-4000-8000-000000000001';

select testkit.assert_true(
  (select received_by from public.cash_handovers where id = 'c6600000-0000-4000-8000-000000000001')
    = '11111111-1111-4111-8111-111111111111',
  '2b: direct update spoofing received_by is silently rewritten to auth.uid()');

rollback;
reset role;

-- =========================================================================
-- 3. H-C: Digital payments excluded from cash expected in home_attention_counts
--         and send_daily_digest; entries cash still counts; digital digest line
-- =========================================================================
begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

-- Staff (3333...) records ONLY a 50,000 kbzpay payment today -> unhanded_count stays 0!
insert into public.agent_payments (agent_id, amount, method, received_by)
values ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 50000, 'kbzpay', '33333333-3333-4333-8333-333333333333');

select testkit.assert_true(
  (select unhanded_count = 0 from public.home_attention_counts()),
  '3a: kbzpay payment does NOT raise exp_cash or unhanded_count');

-- Verify digest has digital reconciliation line and NO handover mismatch.
reset role;
select public.send_daily_digest();
select testkit.assert_true(
  exists (
    select 1 from public.notifications
     where user_id = '11111111-1111-4111-8111-111111111111'
       and kind = 'digest'
       and body like '%ဒစ်ဂျစ်တယ် (ဘဏ်/KPay/Wave): 50,000 ကျပ်%'
       and body not like '%ငွေအပ်ကွာဟ%'
  ),
  '3b: send_daily_digest shows digital bank-reconciliation line and omits handover mismatch');

-- Add entry cash 1,200 for Staff -> unhanded_count becomes 1; matching handover clears to 0.
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
insert into public.daily_entries (agent_id, delivered_qty, returned_qty, amount_collected, received_by)
values ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 4, 0, 1200, '33333333-3333-4333-8333-333333333333');

select testkit.assert_true(
  (select unhanded_count = 1 from public.home_attention_counts()),
  '3c: entry physical cash still raises unhanded_count to 1');

do $$
begin
  perform public.record_handover(
    '33333333-3333-4333-8333-333333333333',
    (now() at time zone 'Asia/Yangon')::date,
    1200
  );
end $$;

select testkit.assert_true(
  (select unhanded_count = 0 from public.home_attention_counts()),
  '3d: handover matching entries cash (1200) clears unhanded_count despite 50,000 kbzpay');

rollback;
reset role;

-- =========================================================================
-- 4. H-D: Middle+ self-handover alert, self_handover_locked, other-OM edit,
--         owner-only DELETE RLS, shortage alert, and today_events counting
-- =========================================================================
begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-4222-8222-222222222222"}', true);

-- Manager (2222...) takes 5,000 cash and records a SELF-handover.
insert into public.daily_entries (agent_id, delivered_qty, returned_qty, amount_collected, received_by)
values ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 5, 0, 5000, '22222222-2222-4222-8222-222222222222');

do $$
declare v_ev_before int; v_ev_after int;
begin
  select today_events into v_ev_before from public.home_attention_counts();
  perform public.record_handover(
    '22222222-2222-4222-8222-222222222222',
    (now() at time zone 'Asia/Yangon')::date,
    5000
  );
  select today_events into v_ev_after from public.home_attention_counts();
  perform testkit.assert_true(
    v_ev_after = v_ev_before + 1,
    '4a: self-handover INSERT increments home_attention_counts().today_events by 1');
end $$;

-- Check high-priority self-handover notification arrived for primary owner (reset role to inspect owner inbox).
reset role;
select testkit.assert_true(
  exists (
    select 1 from public.notifications
     where user_id = '11111111-1111-4111-8111-111111111111'
       and kind = 'handover_self'
       and priority = 'high'
       and body like '%5,000%'
  ),
  '4b: self-handover INSERT fires high-priority notification to primary owner');

-- Digest also flags the self-handover.
select public.send_daily_digest();
select testkit.assert_true(
  exists (
    select 1 from public.notifications
     where user_id = '11111111-1111-4111-8111-111111111111'
       and kind = 'digest'
       and body like '%ကိုယ်တိုင် အပ်/လက်ခံ:%'
  ),
  '4c: send_daily_digest includes explicit self-handover flag line');

-- Manager trying to self-edit their own self-handover -> self_handover_locked!
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-4222-8222-222222222222"}', true);
select testkit.assert_error('self_handover_locked',
  $$select public.record_handover('22222222-2222-4222-8222-222222222222', (now() at time zone 'Asia/Yangon')::date, 4500, 'short', 'manager self edit')$$);

-- Another OM (primary owner 1111...) editing that same-day self-handover SUCCEEDS.
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
do $$
declare v_row public.cash_handovers%rowtype;
begin
  v_row := public.record_handover(
    '22222222-2222-4222-8222-222222222222',
    (now() at time zone 'Asia/Yangon')::date,
    4500,
    'short 500 verified',
    'owner recount'
  );
  perform testkit.assert_true(
    v_row.received = 4500 and v_row.received_by = '11111111-1111-4111-8111-111111111111',
    '4d: another OM (owner) can same-day edit manager self-handover');
end $$;

-- Non-self shortage save by Manager on Staff -> high-priority handover_diff notification to owner.
select set_config('request.jwt.claims', '{"sub":"22222222-2222-4222-8222-222222222222"}', true);
insert into public.daily_entries (agent_id, delivered_qty, returned_qty, amount_collected, received_by)
values ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 3, 0, 3000, '33333333-3333-4333-8333-333333333333');

do $$
begin
  perform public.record_handover(
    '33333333-3333-4333-8333-333333333333',
    (now() at time zone 'Asia/Yangon')::date,
    2500,
    'short 500'
  );
end $$;

-- Non-owner (manager) DELETE blocked by RLS (0 rows affected).
delete from public.cash_handovers
 where employee_id = '33333333-3333-4333-8333-333333333333'
   and handover_date = (now() at time zone 'Asia/Yangon')::date;

reset role;
select testkit.assert_true(
  exists (
    select 1 from public.cash_handovers
     where employee_id = '33333333-3333-4333-8333-333333333333'
       and handover_date = (now() at time zone 'Asia/Yangon')::date
  ),
  '4e: non-owner OM DELETE on cash_handovers blocked by RLS');

select testkit.assert_true(
  exists (
    select 1 from public.notifications
     where user_id = '11111111-1111-4111-8111-111111111111'
       and kind = 'handover_diff'
       and priority = 'high'
       and body like '%500%'
  ),
  '4f: non-self shortage save fires high-priority handover_diff notification to owner');

rollback;
reset role;

-- =========================================================================
-- 5. H-E: Primary-owner past-date expected re-sync preserves received_by
--         and fires notification; manager & received-change rejected
-- =========================================================================
begin;

-- Seed a yesterday handover originally received by Manager (2222...) and a backdated entry.
set local session_replication_role = 'replica';
insert into public.cash_handovers (id, handover_date, employee_id, expected, received, note, received_by, created_at)
values (
  'c6600000-0000-4000-8000-000000000099',
  (now() at time zone 'Asia/Yangon')::date - 1,
  '33333333-3333-4333-8333-333333333333',
  5000, 5000, 'yesterday ok',
  '22222222-2222-4222-8222-222222222222',
  now() - interval '1 day'
);
insert into public.daily_entries (entry_date, agent_id, delivered_qty, returned_qty, unit_price, amount, amount_collected, created_by, received_by, created_at)
values (
  (now() at time zone 'Asia/Yangon')::date - 1,
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  8, 0, 1000, 8000, 8000,
  '33333333-3333-4333-8333-333333333333',
  '33333333-3333-4333-8333-333333333333',
  now() - interval '1 day'
);
set local session_replication_role = 'origin';

-- Manager rejected (same_day_only) on past-date re-sync.
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-4222-8222-222222222222"}', true);
select testkit.assert_error('same_day_only',
  $$select public.record_handover('33333333-3333-4333-8333-333333333333', (now() at time zone 'Asia/Yangon')::date - 1, 5000, 'note', 'mgr resync try')$$);

-- Primary owner attempting to change received on past-date row -> still same_day_only.
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select testkit.assert_error('same_day_only',
  $$select public.record_handover('33333333-3333-4333-8333-333333333333', (now() at time zone 'Asia/Yangon')::date - 1, 8000, 'note', 'owner change rec')$$);

-- Primary owner re-sync keeping received=5000 SUCCEEDS, updates expected=8000, preserves received_by=2222...
do $$
declare v_row public.cash_handovers%rowtype;
begin
  v_row := public.record_handover(
    '33333333-3333-4333-8333-333333333333',
    (now() at time zone 'Asia/Yangon')::date - 1,
    5000,
    null,
    'owner backdated entry resync'
  );
  perform testkit.assert_true(
    v_row.expected = 8000
    and v_row.received = 5000
    and v_row.received_by = '22222222-2222-4222-8222-222222222222'
    and v_row.change_reason = 'owner backdated entry resync',
    '5a: H-E owner past-date re-sync updates expected=8000 and preserves original received_by');
end $$;

reset role;
select testkit.assert_true(
  exists (
    select 1 from public.notifications
     where user_id = '22222222-2222-4222-8222-222222222222'
       and kind = 'handover_edit'
       and body like '%5,000 → 8,000%'
       and body like '%owner backdated entry resync%'
  ),
  '5b: H-E owner re-sync fires notification with before->after expected and reason');

rollback;
reset role;

-- =========================================================================
-- 6. H-F: Saved row on an owner-role profile counts identically in
--         home_attention_counts() and send_daily_digest()
-- =========================================================================
begin;

-- Seed owner (1111...) with 3,000 today cash + a saved mismatched handover (received=1,000).
set local session_replication_role = 'replica';
insert into public.daily_entries (entry_date, agent_id, delivered_qty, returned_qty, unit_price, amount, amount_collected, created_by, received_by)
values ((now() at time zone 'Asia/Yangon')::date, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 3, 0, 1000, 3000, 3000,
        '11111111-1111-4111-8111-111111111111', '11111111-1111-4111-8111-111111111111');
insert into public.cash_handovers (handover_date, employee_id, expected, received, received_by)
values ((now() at time zone 'Asia/Yangon')::date, '11111111-1111-4111-8111-111111111111', 3000, 1000, '22222222-2222-4222-8222-222222222222');
set local session_replication_role = 'origin';

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select testkit.assert_true(
  (select unhanded_count = 1 from public.home_attention_counts()),
  '6a: saved mismatched handover on owner-role profile counts in home_attention_counts()');

reset role;
select public.send_daily_digest();
select testkit.assert_true(
  exists (
    select 1 from public.notifications
     where user_id = '11111111-1111-4111-8111-111111111111'
       and kind = 'digest'
       and body like '%ငွေအပ်ကွာဟ:%(3,000/1,000)%'
  ),
  '6b: saved mismatched handover on owner-role profile appears identically in send_daily_digest()');

do $$ begin raise notice '39_handover_pack_h: all assertions passed'; end $$;

rollback;
reset role;
