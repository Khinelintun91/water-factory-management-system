-- 42_inventory_pack_k.sql — Migration 0069: Fix Pack K (Inventory / Bottle Stock Hardening).
--
-- Verifies Owner-approved decisions (Q1=A, Q2=A, Q3=A):
--   1. K1: Pre-opening agent_damage_loss rows never subtract twice from
--          fleet_total in bottle_stock_summary() OR bottle_counts_before_insert(),
--          even inside a single transaction; pre-opening destroying damage charge
--          deletion is blocked once opening exists, while post-opening cascade works.
--   2. K2: Direct bottle_counts INSERT before opening raises stock_not_initialized;
--          month_locks blocks record_bottle_count, direct bottle_counts INSERT,
--          resolve_bottle_count, and bottle_counts UPDATE/DELETE for ALL roles.
--   3. K3: create_fleet_event() enforces owner_only, stock_not_initialized,
--          kind/qty/reason/date/month_lock validation, sign normalization, and
--          idempotency via client_request_id.
--   4. K15: delete_fleet_event(p_event_id, p_reason) explicitly enforces ALL
--          guards under SECURITY DEFINER (owner_only, opening_delete_blocked,
--          fleet_damage_cascade_only, fleet_closeout_immutable, same_day_only,
--          month_locked, change_reason_required), logs change_reason in
--          audit_log, and reopens linked bottle_counts on count_writeoff delete.
--   5. K14 & ACLs: Open count discrepancies notify active Owner/Managers
--          (excluding creator, high priority on shortage, normal on surplus);
--          _total_agent_held is revoked from authenticated/anon; new RPCs are
--          granted only to authenticated.

-- =========================================================================
-- 1. K1: Pre-opening agent_damage_loss excluded from fleet_total & counts;
--        pre-opening damage delete blocked after opening; post-opening OK.
-- =========================================================================
begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

insert into damage_items (id, name, unit_price, destroys_bottle)
values ('da690000-0000-4000-8000-000000000001', 'ဗူးကွဲ K1', 5000, true);

-- Pre-opening destroying damage charge on Agent C (held 10 -> 6, total with_agents 18 -> 14)
-- Inserts a pre-opening agent_damage_loss (-4) into fleet_events BEFORE opening!
insert into agent_damage_charges (id, agent_id, item_id, item_name, unit_price, qty, total, destroys_bottle)
values ('dc690000-0000-4000-8000-000000000001',
        'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
        'da690000-0000-4000-8000-000000000001', 'ဗူးကွဲ K1', 5000, 4, 20000, true);

select testkit.assert_true(
  (select not initialized and fleet_total = 0 and with_agents = 14
     from bottle_stock_summary()),
  '1a: before init, pre-opening damage drops with_agents to 14 and fleet_total stays 0');

-- Initialize in the SAME transaction (identical now() timestamp — tests seq anchoring!)
select testkit.assert_true(
  (select initialized
      and fleet_total = 164
      and with_agents = 14
      and at_factory = 150
      and last_count_diff = 0
      and last_count_status = 'matched'
      and not open_discrepancy
     from initialize_bottle_stock(100, 50, 'Day 1 with pre-opening damage')),
  '1b: opening anchors fleet_total=164 and at_factory=150 (no -4 double subtraction)');

-- Subsequent blind physical count uses the same opening-anchored math
select testkit.assert_true(
  (select expected_at_factory = 150 and diff = 0 and status = 'matched'
     from record_bottle_count(100, 50)),
  '1c: bottle_counts_before_insert matches opening-anchored expected_at_factory=150');

-- Deleting the pre-opening destroying damage charge AFTER opening is blocked
select testkit.assert_error('pre_opening_delete_blocked',
  $$delete from agent_damage_charges where id = 'dc690000-0000-4000-8000-000000000001'$$);

-- Post-opening destroying damage charge (qty=2): fleet 164->162, with_agents 14->12, at_factory 150
insert into agent_damage_charges (id, agent_id, item_id, item_name, unit_price, qty, total, destroys_bottle)
values ('dc690000-0000-4000-8000-000000000002',
        'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
        'da690000-0000-4000-8000-000000000001', 'ဗူးကွဲ K1', 5000, 2, 10000, true);

select testkit.assert_true(
  (select fleet_total = 162 and with_agents = 12 and at_factory = 150
     from bottle_stock_summary()),
  '1d: post-opening damage reduces fleet_total (162) and with_agents (12), at_factory stays 150');

-- Deleting post-opening damage charge same-day cascades cleanly and restores 164/14/150
delete from agent_damage_charges where id = 'dc690000-0000-4000-8000-000000000002';

select testkit.assert_true(
  (select fleet_total = 164 and with_agents = 14 and at_factory = 150
     from bottle_stock_summary()),
  '1e: deleting post-opening damage charge cascades cleanly and restores fleet_total=164');

rollback;
reset role;

-- =========================================================================
-- 2. K2: Direct bottle_counts INSERT uninitialized guard + month_locks
-- =========================================================================
begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

-- Direct client INSERT into bottle_counts before opening is blocked
select testkit.assert_error('stock_not_initialized',
  $$insert into bottle_counts (filled_count, empty_count) values (10, 5)$$);

-- Direct purchase INSERT before opening is blocked
select testkit.assert_error('stock_not_initialized',
  $$insert into fleet_events (kind, qty, reason) values ('purchase', 10, 'pre-init buy')$$);

-- Initialize and record a shortage count
select * from initialize_bottle_stock(100, 50, 'init k2');
select * from record_bottle_count(95, 50);

-- Lock current Yangon month
do $$
declare
  v_cur_month date := date_trunc('month', (now() at time zone 'Asia/Yangon')::date)::date;
begin
  insert into public.month_locks (month) values (v_cur_month);
end $$;

select testkit.assert_error('month_locked',
  $$select * from record_bottle_count(100, 50)$$);

select testkit.assert_error('month_locked',
  $$insert into bottle_counts (filled_count, empty_count) values (100, 50)$$);

select testkit.assert_error('month_locked',
  $$select resolve_bottle_count((select id from bottle_counts where status = 'open' limit 1), 'writeoff', 'locked test')$$);

-- Table-owner / SECURITY DEFINER UPDATE & DELETE on bottle_counts are also blocked by bottle_counts_month_lock
reset role;
select testkit.assert_error('month_locked',
  $$update public.bottle_counts set resolution_note = 'tamper' where status = 'open'$$);
select testkit.assert_error('month_locked',
  $$delete from public.bottle_counts where status = 'open'$$);

-- Unlock current month as Owner and verify count succeeds again
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
do $$
declare
  v_cur_month date := date_trunc('month', (now() at time zone 'Asia/Yangon')::date)::date;
begin
  perform public.unlock_month(v_cur_month, 'reopen for test');
end $$;

select testkit.assert_true(
  (select status = 'matched' and diff = 0 from record_bottle_count(100, 50)),
  '2a: after unlock, record_bottle_count succeeds and matches');

rollback;
reset role;

-- =========================================================================
-- 3. K3: create_fleet_event() role, validation, sign normalization, idempotency
-- =========================================================================
begin;

set local role authenticated;

-- Non-owner rejected
select set_config('request.jwt.claims', '{"sub":"22222222-2222-4222-8222-222222222222"}', true);
select testkit.assert_error('create_fleet_event: owner_only',
  $$select * from create_fleet_event('purchase', 10, 'mgr try', null, null)$$);

select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
select testkit.assert_error('create_fleet_event: owner_only',
  $$select * from create_fleet_event('purchase', 10, 'staff try', null, null)$$);

-- Owner before initialization rejected
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select testkit.assert_error('stock_not_initialized',
  $$select * from create_fleet_event('purchase', 10, 'before init', null, null)$$);

-- Initialize stock (fleet=168, with_agents=18, at_factory=150)
select * from initialize_bottle_stock(100, 50, 'init k3');

-- Validation checks
select testkit.assert_error('invalid_fleet_kind',
  $$select * from create_fleet_event('opening', 10, 'bad kind', null, null)$$);
select testkit.assert_error('invalid_qty',
  $$select * from create_fleet_event('purchase', 0, 'zero qty', null, null)$$);
select testkit.assert_error('invalid_qty',
  $$select * from create_fleet_event('factory_loss', -5, 'neg input', null, null)$$);
select testkit.assert_error('reason_required',
  $$select * from create_fleet_event('purchase', 10, 'a', null, null)$$);
select testkit.assert_error('future_date_not_allowed',
  $$select * from create_fleet_event('purchase', 10, 'future', ((now() at time zone 'Asia/Yangon')::date + 1), null)$$);

-- Purchase + idempotent replay
do $$
declare
  v_req uuid := '69690000-0000-4000-8000-000000000001';
  v_r1  public.fleet_events%rowtype;
  v_r2  public.fleet_events%rowtype;
begin
  select * into v_r1 from public.create_fleet_event('purchase', 30, 'ဝယ်ယူ ၃၀ ဗူး', null, v_req);
  select * into v_r2 from public.create_fleet_event('purchase', 30, 'ဝယ်ယူ ၃၀ ဗူး', null, v_req);
  perform testkit.assert_true(v_r1.id = v_r2.id and v_r1.qty = 30,
    '3a: create_fleet_event replays idempotently on duplicate client_request_id');
end $$;

select testkit.assert_true(
  (select fleet_total = 198 and at_factory = 180 from bottle_stock_summary()),
  '3b: idempotent purchase applied exactly once (fleet=198, at_factory=180)');

-- Factory loss normalizes positive input -> negative qty
select testkit.assert_true(
  (select qty = -7 and kind = 'factory_loss'
     from create_fleet_event('factory_loss', 7, 'စက်ရုံထဲ ဗူးကွဲ', null, '69690000-0000-4000-8000-000000000002')),
  '3c: create_fleet_event normalizes factory_loss positive qty to -7');

select testkit.assert_true(
  (select fleet_total = 191 and at_factory = 173 from bottle_stock_summary()),
  '3d: factory_loss reduces fleet_total to 191 and at_factory to 173');

-- Locked month blocks create_fleet_event
do $$
declare
  v_cur_month date := date_trunc('month', (now() at time zone 'Asia/Yangon')::date)::date;
begin
  insert into public.month_locks (month) values (v_cur_month);
end $$;

select testkit.assert_error('month_locked',
  $$select * from create_fleet_event('purchase', 5, 'locked month', null, '69690000-0000-4000-8000-000000000003')$$);

rollback;
reset role;

-- =========================================================================
-- 4. K15 (Q3=Option A): delete_fleet_event() guards, audit reason, reopen
-- =========================================================================
begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

select * from initialize_bottle_stock(100, 50, 'init k15');

insert into damage_items (id, name, unit_price, destroys_bottle)
values ('da690000-0000-4000-8000-000000000002', 'ဗူးကွဲ K15', 5000, true);

insert into agent_damage_charges (id, agent_id, item_id, item_name, unit_price, qty, total, destroys_bottle)
values ('dc690000-0000-4000-8000-000000000003',
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        'da690000-0000-4000-8000-000000000002', 'ဗူးကွဲ K15', 5000, 1, 5000, true);

-- Create purchase & shortage writeoff
select * from create_fleet_event('purchase', 20, 'test buy k15', null, '69690000-0000-4000-8000-000000000010');
select * from record_bottle_count(165, 0);
select resolve_bottle_count((select id from bottle_counts where status = 'open' limit 1), 'writeoff', 'shortage writeoff');

-- Non-owner rejected
select set_config('request.jwt.claims', '{"sub":"22222222-2222-4222-8222-222222222222"}', true);
select testkit.assert_error('delete_fleet_event: owner_only',
  $$select delete_fleet_event((select id from fleet_events where kind = 'purchase' limit 1), 'mgr delete')$$);

select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

-- Missing event
select testkit.assert_error('fleet_event_not_found',
  $$select delete_fleet_event('00000000-0000-4000-8000-000000000099', 'not found')$$);

-- Opening delete blocked
select testkit.assert_error('opening_delete_blocked',
  $$select delete_fleet_event((select id from fleet_events where kind = 'opening' limit 1), 'try opening')$$);

-- Linked agent_damage_loss blocked even under SECURITY DEFINER
select testkit.assert_error('fleet_damage_cascade_only',
  $$select delete_fleet_event((select id from fleet_events where kind = 'agent_damage_loss' limit 1), 'try damage')$$);

-- Short delete reason blocked
select testkit.assert_error('change_reason_required',
  $$select delete_fleet_event((select id from fleet_events where kind = 'purchase' limit 1), 'x')$$);

-- Valid same-day purchase delete succeeds and logs change_reason in audit_log
do $$
declare
  v_pid uuid := (select id from public.fleet_events where kind = 'purchase' limit 1);
begin
  perform public.delete_fleet_event(v_pid, 'မှားထည့်မိ၍ ဖျက်');
  perform testkit.assert_true(
    not exists (select 1 from public.fleet_events where id = v_pid),
    '4a: delete_fleet_event deleted purchase row');
  perform testkit.assert_true(
    exists (
      select 1 from public.audit_log
       where table_name = 'fleet_events'
         and row_id = v_pid::text
         and action = 'delete'
         and old_data->>'change_reason' = 'မှားထည့်မိ၍ ဖျက်'
    ),
    '4b: audit_log DELETE captures change_reason');
end $$;

-- Valid same-day count_writeoff delete succeeds AND reopens linked bottle_counts
do $$
declare
  v_wid uuid := (select id from public.fleet_events where kind = 'count_writeoff' limit 1);
  v_cid uuid := (select source_count_id from public.fleet_events where id = v_wid);
begin
  perform public.delete_fleet_event(v_wid, 'ပြန်စစ်ရန် ဖျက်');
  perform testkit.assert_true(
    (select status = 'open' and resolved_at is null from public.bottle_counts where id = v_cid),
    '4c: delete_fleet_event on count_writeoff reopens linked bottle_counts row');
end $$;

-- Same-day guard on old row (simulate yesterday via superuser reset)
select * from create_fleet_event('purchase', 5, 'old row test', null, '69690000-0000-4000-8000-000000000011');
reset role;
update public.fleet_events
   set created_at = now() - interval '2 days'
 where client_request_id = '69690000-0000-4000-8000-000000000011';

-- Closeout missing event guard
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

select testkit.assert_error('same_day_only',
  $$select delete_fleet_event((select id from fleet_events where client_request_id = '69690000-0000-4000-8000-000000000011'), 'too late')$$);

-- Finalize Agent C closeout with 1 missing bottle -> creates closeout_missing
select finalize_closeout(
  'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
  (select agent_held('cccccccc-cccc-4ccc-8ccc-cccccccccccc') - 1),
  1000,
  'closeout missing k15'
);

select testkit.assert_error('fleet_closeout_immutable',
  $$select delete_fleet_event((select id from fleet_events where kind = 'closeout_missing' limit 1), 'try closeout')$$);

-- Locked month guard on delete_fleet_event
select * from create_fleet_event('purchase', 6, 'lock delete test', null, '69690000-0000-4000-8000-000000000012');
do $$
declare
  v_cur_month date := date_trunc('month', (now() at time zone 'Asia/Yangon')::date)::date;
begin
  insert into public.month_locks (month) values (v_cur_month);
end $$;

select testkit.assert_error('month_locked',
  $$select delete_fleet_event((select id from fleet_events where client_request_id = '69690000-0000-4000-8000-000000000012'), 'locked month delete')$$);

rollback;
reset role;

-- =========================================================================
-- 5. K14 (Q2=Option A): Open count discrepancy notifications + RPC ACLs
-- =========================================================================
begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select * from initialize_bottle_stock(100, 50, 'init k14');

-- Manager records matched count -> 0 bcount notifications
select set_config('request.jwt.claims', '{"sub":"22222222-2222-4222-8222-222222222222"}', true);
do $$
declare
  v_cnt public.bottle_counts%rowtype;
begin
  select * into v_cnt from public.record_bottle_count(100, 50);
  perform testkit.assert_true(v_cnt.status = 'matched', '5a: matched count');
end $$;

reset role;
select testkit.assert_true(
  not exists (select 1 from public.notifications where tag like 'bcount:%'),
  '5b: matched count creates 0 notifications');

-- Manager records shortage count (-6) -> Owner notified (high), Manager NOT notified
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-4222-8222-222222222222"}', true);
do $$
declare
  v_cnt public.bottle_counts%rowtype;
begin
  select * into v_cnt from public.record_bottle_count(94, 50);
  perform testkit.assert_true(v_cnt.status = 'open' and v_cnt.diff = -6, '5c: shortage count recorded');
end $$;

reset role;
select testkit.assert_true(
  exists (
    select 1 from public.notifications
     where user_id = '11111111-1111-4111-8111-111111111111'
       and kind = 'data_quality'
       and priority = 'high'
       and link = '/inventory'
       and tag like 'bcount:%'
  ),
  '5d: Owner receives high-priority data_quality notification on shortage');

select testkit.assert_true(
  not exists (
    select 1 from public.notifications
     where user_id = '22222222-2222-4222-8222-222222222222'
       and tag like 'bcount:%'
  ),
  '5e: Creator (Manager) is excluded from own discrepancy notification');

-- Owner records surplus count (+5) -> Manager notified (normal), Owner NOT notified for that tag
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
do $$
declare
  v_cnt public.bottle_counts%rowtype;
begin
  select * into v_cnt from public.record_bottle_count(105, 50);
  perform testkit.assert_true(v_cnt.status = 'open' and v_cnt.diff = 5, '5f: surplus count recorded');
end $$;

reset role;
select testkit.assert_true(
  exists (
    select 1 from public.notifications
     where user_id = '22222222-2222-4222-8222-222222222222'
       and kind = 'data_quality'
       and priority = 'normal'
       and link = '/inventory'
       and tag like 'bcount:%'
  ),
  '5g: Manager receives normal-priority notification on Owner surplus count');

-- ACL assertions
select testkit.assert_true(
  not has_function_privilege('authenticated', 'public._total_agent_held()', 'EXECUTE')
  and not has_function_privilege('anon', 'public._total_agent_held()', 'EXECUTE'),
  '5h: _total_agent_held() is internal-only (revoked from authenticated & anon)');

select testkit.assert_true(
  has_function_privilege('authenticated', 'public.create_fleet_event(text,integer,text,date,uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.create_fleet_event(text,integer,text,date,uuid)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.delete_fleet_event(uuid,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.delete_fleet_event(uuid,text)', 'EXECUTE'),
  '5i: create_fleet_event & delete_fleet_event executable by authenticated only');

rollback;
reset role;
