-- 26_bottle_stock.sql — Migration 0053: Bottle Stock system (Hybrid B+).
--
-- Fixture baseline (tests/fixture.sql):
--   Agent A (aaaaaaaa-…): entries 2 (today) + 2 (yesterday) + 1 (2020-01-15) = 5 held
--   Agent B (bbbbbbbb-…): entry 3 (today) = 3 held
--   Agent C (cccccccc-…): deposit 10 bottles (10,000), entry 10 out / 0 in / 3,000 collected
--                         → 10 held, 0 outstanding (closeout fixture)
--   Total fixture with_agents = 5 + 3 + 10 = 18.
--
-- Roles:
--   owner   11111111-1111-4111-8111-111111111111
--   manager 22222222-2222-4222-8222-222222222222
--   staff   33333333-3333-4333-8333-333333333333
--   agentA  44444444-4444-4444-8444-444444444444

-- =========================================================================
-- 1. Initialize: opening qty = F + E + A0; second initialize fails;
--    deleting opening blocked once other events exist.
-- =========================================================================
begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-4222-8222-222222222222"}', true);
select testkit.assert_error('initialize_bottle_stock: owner_only',
  $$select * from initialize_bottle_stock(100, 50, 'mgr attempt')$$);

select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select testkit.assert_true(
  (select not initialized and with_agents = 18 and counts_stale
     from bottle_stock_summary()),
  '1a: before init, initialized=false, with_agents=18, counts_stale=true');

select testkit.assert_true(
  (select initialized
      and fleet_total = 168
      and with_agents = 18
      and at_factory = 150
      and last_count_filled = 100
      and last_count_empty = 50
      and last_count_diff = 0
      and last_count_status = 'matched'
      and not open_discrepancy
      and not counts_stale
     from initialize_bottle_stock(100, 50, 'Day 1 baseline')),
  '1b: initialize_bottle_stock sets opening = F+E+A0 = 168 and matched initial count');

select testkit.assert_error('already_initialized',
  $$select * from initialize_bottle_stock(10, 10, 'second')$$);

-- Direct client INSERT of kind='opening' is also rejected.
select testkit.assert_error('fleet_opening_rpc_only',
  $$insert into fleet_events (kind, qty, reason) values ('opening', 50, 'bypass')$$);

-- Once another fleet event exists, deleting opening is blocked.
insert into fleet_events (kind, qty, reason) values ('purchase', 20, 'new batch');
select testkit.assert_error('opening_delete_blocked',
  $$delete from fleet_events where kind = 'opening'$$);

rollback;
reset role;

-- =========================================================================
-- 2. Fleet math: purchase +N, factory_loss -N, sign/reason/internal guards.
-- =========================================================================
begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select * from initialize_bottle_stock(100, 50, 'init');

-- Purchase +40: fleet 168 -> 208, at_factory 150 -> 190, with_agents stays 18.
insert into fleet_events (kind, qty, reason) values ('purchase', 40, 'ဝယ်ယူ ၄၀ ဗူး');
select testkit.assert_true(
  (select fleet_total = 208 and at_factory = 190 and with_agents = 18
     from bottle_stock_summary()),
  '2a: purchase +40 raises fleet and at_factory, leaves with_agents unchanged');

-- Factory loss -7: fleet 208 -> 201, at_factory 190 -> 183, with_agents stays 18.
insert into fleet_events (kind, qty, reason) values ('factory_loss', -7, 'စက်ရုံထဲ ဗူးကွဲ ၇ ဗူး');
select testkit.assert_true(
  (select fleet_total = 201 and at_factory = 183 and with_agents = 18
     from bottle_stock_summary()),
  '2b: factory_loss -7 lowers fleet and at_factory, leaves with_agents unchanged');

-- Guards: wrong sign, short reason, direct agent_damage_loss all fail.
select testkit.assert_error('new row for relation "fleet_events" violates check constraint "fleet_events_qty_sign_check"',
  $$insert into fleet_events (kind, qty, reason) values ('purchase', -5, 'wrong sign')$$);
select testkit.assert_error('new row for relation "fleet_events" violates check constraint "fleet_events_qty_sign_check"',
  $$insert into fleet_events (kind, qty, reason) values ('factory_loss', 5, 'wrong sign')$$);
select testkit.assert_error('new row for relation "fleet_events" violates check constraint "fleet_events_reason_check"',
  $$insert into fleet_events (kind, qty, reason) values ('purchase', 5, ' ')$$);
select testkit.assert_error('fleet_damage_trigger_only',
  $$insert into fleet_events (kind, qty, agent_id, reason)
    values ('agent_damage_loss', -1, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'forged')$$);

rollback;
reset role;

-- =========================================================================
-- 3. Damage link: destroys_bottle charge links 1:1 to fleet_events,
--    reduces fleet & agent_held (at_factory unchanged), cascade-deletes
--    same-day, parts charge (destroys=false) creates NO fleet row,
--    and entries_before_write deposit cap uses canonical agent_held.
-- =========================================================================
begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select * from initialize_bottle_stock(100, 50, 'init');

insert into damage_items (id, name, unit_price, destroys_bottle) values
  ('da530000-0000-4000-8000-000000000001', 'ဗူးကွဲ', 5000, true),
  ('da530000-0000-4000-8000-000000000002', 'အဖုံး', 500, false);

-- Parts charge (destroys=false) on Agent C: NO fleet row, held stays 10.
insert into agent_damage_charges (id, agent_id, item_id, item_name, unit_price, qty, total, destroys_bottle)
values ('dc530000-0000-4000-8000-000000000001',
        'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
        'da530000-0000-4000-8000-000000000002', 'x', 1, 3, 1, true);
select testkit.assert_true(
  (select not destroys_bottle from agent_damage_charges where id = 'dc530000-0000-4000-8000-000000000001')
  and (select count(*) from fleet_events where source_damage_charge_id = 'dc530000-0000-4000-8000-000000000001') = 0
  and agent_held('cccccccc-cccc-4ccc-8ccc-cccccccccccc') = 10
  and (select fleet_total = 168 and with_agents = 18 and at_factory = 150 from bottle_stock_summary()),
  '3a: parts charge ignores client destroys_bottle=true, creates no fleet row, leaves held & fleet unchanged');

-- Whole-bottle charge (destroys=true, qty=2) on Agent C (held 10 -> 8):
-- fleet 168 -> 166, with_agents 18 -> 16, at_factory stays 150!
insert into agent_damage_charges (id, agent_id, item_id, item_name, unit_price, qty, total, destroys_bottle)
values ('dc530000-0000-4000-8000-000000000002',
        'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
        'da530000-0000-4000-8000-000000000001', 'x', 1, 2, 1, false);
select testkit.assert_true(
  (select destroys_bottle from agent_damage_charges where id = 'dc530000-0000-4000-8000-000000000002')
  and (select count(*) from fleet_events
        where source_damage_charge_id = 'dc530000-0000-4000-8000-000000000002'
          and kind = 'agent_damage_loss' and qty = -2) = 1
  and agent_held('cccccccc-cccc-4ccc-8ccc-cccccccccccc') = 8
  and (agent_detail_stats('cccccccc-cccc-4ccc-8ccc-cccccccccccc') ->> 'held')::int = 8
  and (select held from agent_held_totals() where agent_id = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc') = 8
  and (select fleet_total = 166 and with_agents = 16 and at_factory = 150 from bottle_stock_summary()),
  '3b: whole-bottle charge creates 1 linked fleet row, drops fleet & held by 2, keeps at_factory=150');

-- Direct client delete of the linked fleet_events row is forbidden.
select testkit.assert_error('fleet_damage_cascade_only',
  $$delete from fleet_events where source_damage_charge_id = 'dc530000-0000-4000-8000-000000000002'$$);

-- Canonical deposit cap: Agent C has 10 deposit bottles and now holds 8,
-- so delivering 2 replacement bottles MUST succeed (8 + 2 = 10 <= 10),
-- whereas delivering 3 must fail deposit_limit.
select testkit.assert_error('deposit_limit',
  $$insert into daily_entries (agent_id, delivered_qty, returned_qty, amount_collected)
    values ('cccccccc-cccc-4ccc-8ccc-cccccccccccc', 3, 0, 900)$$);
insert into daily_entries (id, agent_id, delivered_qty, returned_qty, amount_collected)
values ('e5300000-0000-4000-8000-000000000001', 'cccccccc-cccc-4ccc-8ccc-cccccccccccc', 2, 0, 600);
select testkit.assert_true(
  agent_held('cccccccc-cccc-4ccc-8ccc-cccccccccccc') = 10,
  '3c: replacement delivery of 2 succeeds against deposit cap using canonical agent_held');
update daily_entries set change_reason = 'stock test cleanup'
 where id = 'e5300000-0000-4000-8000-000000000001';
delete from daily_entries where id = 'e5300000-0000-4000-8000-000000000001';

-- Same-day delete of the damage charge cascades to fleet_events and restores both!
delete from agent_damage_charges where id = 'dc530000-0000-4000-8000-000000000002';
select testkit.assert_true(
  (select count(*) from fleet_events where source_damage_charge_id = 'dc530000-0000-4000-8000-000000000002') = 0
  and agent_held('cccccccc-cccc-4ccc-8ccc-cccccccccccc') = 10
  and (select fleet_total = 168 and with_agents = 18 and at_factory = 150 from bottle_stock_summary()),
  '3d: same-day delete of damage charge cascade-deletes fleet row and restores fleet & held');

rollback;
reset role;

-- =========================================================================
-- 4. Damage guards: qty > held rejected; item_id NULL rejected; closed &
--    archived agent rejected; two charges same agent same day both notify.
-- =========================================================================
begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

insert into damage_items (id, name, unit_price, destroys_bottle) values
  ('da530000-0000-4000-8000-000000000011', 'ဗူးကွဲ', 5000, true),
  ('da530000-0000-4000-8000-000000000012', 'အဖုံး', 500, false);

-- Agent A holds 5: qty = 6 destroys_bottle must fail.
select testkit.assert_error('damage_qty_exceeds_held',
  $$insert into agent_damage_charges (agent_id, item_id, item_name, unit_price, qty, total)
    values ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'da530000-0000-4000-8000-000000000011', 'x', 1, 6, 1)$$);

-- NULL item_id must fail NOT NULL / guard.
select testkit.assert_error('',
  $$insert into agent_damage_charges (agent_id, item_id, item_name, unit_price, qty, total)
    values ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', null, 'x', 500, 1, 500)$$);

-- Two charges for Agent A on the same day must BOTH create notifications.
insert into agent_damage_charges (id, agent_id, item_id, item_name, unit_price, qty, total) values
  ('dc530000-0000-4000-8000-000000000011', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'da530000-0000-4000-8000-000000000012', 'x', 1, 1, 1),
  ('dc530000-0000-4000-8000-000000000012', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'da530000-0000-4000-8000-000000000011', 'x', 1, 1, 1);

reset role;
select testkit.assert_true(
  (select count(*) from notifications
    where user_id = '44444444-4444-4444-8444-444444444444'
      and tag in ('damage:dc530000-0000-4000-8000-000000000011',
                  'damage:dc530000-0000-4000-8000-000000000012')) = 2,
  '4a: two same-day damage charges for same agent produce 2 distinct notifications');

-- Closed agent cannot receive a damage charge (nor delete existing one).
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select finalize_closeout('cccccccc-cccc-4ccc-8ccc-cccccccccccc', 10, 1000, 'close c');
select testkit.assert_error('agent_closed',
  $$insert into agent_damage_charges (agent_id, item_id, item_name, unit_price, qty, total)
    values ('cccccccc-cccc-4ccc-8ccc-cccccccccccc', 'da530000-0000-4000-8000-000000000012', 'x', 1, 1, 1)$$);

-- Dispute with kind='damage' is accepted for linked Agent A.
select set_config('request.jwt.claims', '{"sub":"44444444-4444-4444-8444-444444444444"}', true);
insert into disputes (agent_id, kind, record_id, record_date, record_summary, message)
values ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        'damage',
        'dc530000-0000-4000-8000-000000000012',
        (now() at time zone 'Asia/Yangon')::date,
        'ဗူးကွဲ × 1',
        'ကျွန်တော် မကွဲပါ');
select testkit.assert_true(
  exists (select 1 from disputes
           where kind = 'damage'
             and record_id = 'dc530000-0000-4000-8000-000000000012'),
  '4b: agent can file dispute with kind=damage');

rollback;
reset role;

-- =========================================================================
-- 5. Counts: forged expected/counted_at overwritten; open -> superseded;
--    writeoff -> same-day undo reopens; empty reason rejected; surplus &
--    recount modes; role gates (manager count ok, resolve/fleet fail;
--    staff cannot read bottle_stock_summary).
-- =========================================================================
begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select * from initialize_bottle_stock(100, 50, 'init'); -- at_factory = 150

-- Forged direct INSERT: client tries to fake expected=145, status='matched',
-- and backdate counted_at to 2020-01-01. Trigger must overwrite all three!
insert into bottle_counts (id, counted_at, filled_count, empty_count, expected_at_factory, status)
values ('bc530000-0000-4000-8000-000000000001',
        timestamptz '2020-01-01 00:00:00+00',
        95, 50, 145, 'matched');

select testkit.assert_true(
  (select expected_at_factory = 150
      and diff = -5
      and status = 'open'
      and counted_at > now() - interval '1 minute'
     from bottle_counts where id = 'bc530000-0000-4000-8000-000000000001'),
  '5a: direct insert overwrites forged expected, status, and backdated counted_at');

-- Manager CAN record a count (via RPC) and it supersedes the older open row.
select set_config('request.jwt.claims', '{"sub":"22222222-2222-4222-8222-222222222222"}', true);
select testkit.assert_true(
  (select expected_at_factory = 150 and diff = -3 and status = 'open'
     from record_bottle_count(97, 50)),
  '5b: manager can record blind count (diff=-3, status=open)');

select testkit.assert_true(
  (select status from bottle_counts where id = 'bc530000-0000-4000-8000-000000000001') = 'superseded',
  '5c: newer count auto-supersedes previous open count');

-- Manager CANNOT resolve a count and CANNOT insert fleet_events.
select testkit.assert_error('resolve_bottle_count: owner_only',
  $$select * from resolve_bottle_count(
      (select id from bottle_counts where status = 'open' limit 1),
      'writeoff', 'manager try')$$);
select testkit.assert_error('new row violates row-level security',
  $$insert into fleet_events (kind, qty, reason) values ('purchase', 10, 'mgr try')$$);

-- Staff CANNOT call bottle_stock_summary() or record_bottle_count().
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
select testkit.assert_error('bottle_stock_summary: not allowed',
  $$select * from bottle_stock_summary()$$);
select testkit.assert_error('record_bottle_count: owner_manager_only',
  $$select * from record_bottle_count(97, 50)$$);

-- Owner writeoff with empty/1-char reason rejected; valid reason succeeds.
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select testkit.assert_error('reason_required',
  $$select * from resolve_bottle_count(
      (select id from bottle_counts where status = 'open' limit 1),
      'writeoff', ' ')$$);

select testkit.assert_true(
  (select status = 'resolved_writeoff' and resolved_by = '11111111-1111-4111-8111-111111111111'
     from resolve_bottle_count(
       (select id from bottle_counts where status = 'open' limit 1),
       'writeoff', 'ဂိုဒေါင်စစ် ပျောက် ၃ ဗူး')),
  '5d: owner writeoff resolves count and marks resolved_writeoff');

select testkit.assert_true(
  (select fleet_total = 165 and at_factory = 147 and not open_discrepancy
     from bottle_stock_summary())
  and exists (select 1 from fleet_events where kind = 'count_writeoff' and qty = -3),
  '5e: writeoff inserted fleet_events count_writeoff=-3 and lowered fleet/at_factory');

-- Same-day delete of count_writeoff reopens the bottle_counts row atomically!
delete from fleet_events where kind = 'count_writeoff';
select testkit.assert_true(
  (select fleet_total = 168 and at_factory = 150 and open_discrepancy and open_diff = -3
     from bottle_stock_summary())
  and (select status = 'open' and resolved_by is null and resolved_at is null
         from bottle_counts where diff = -3),
  '5f: deleting count_writeoff same-day restores fleet and reopens bottle_counts row');

-- Surplus path (diff > 0): record count with +4, resolve as surplus, delete reopens.
select * from record_bottle_count(104, 50); -- diff = +4
select testkit.assert_true(
  (select status = 'resolved_writeoff'
     from resolve_bottle_count(
       (select id from bottle_counts where status = 'open' limit 1),
       'surplus', 'မသွင်းမိသော ဗူးအပို ၄ ဗူး')),
  '5g-1: surplus resolution marks resolved_writeoff');
select testkit.assert_true(
  (select fleet_total = 172 and at_factory = 154 from bottle_stock_summary()),
  '5g-2: surplus resolution inserts count_surplus=+4 and raises fleet');
delete from fleet_events where kind = 'count_surplus';
select testkit.assert_true(
  (select open_discrepancy and open_diff = 4 and fleet_total = 168 from bottle_stock_summary()),
  '5h: deleting count_surplus same-day reopens count');

-- Recount resolution: new matched count supersedes open +4, then resolve_bottle_count('recount') marks it resolved_recount.
select * from record_bottle_count(100, 50); -- diff = 0, matched
select testkit.assert_true(
  (select status = 'resolved_recount'
     from resolve_bottle_count(
       (select id from bottle_counts where diff = 4 limit 1),
       'recount', 'ပြန်ရေတွက် ကိုက်ညီ')),
  '5i: recount resolution marks prior discrepancy resolved_recount after matched recount');

rollback;
reset role;

-- =========================================================================
-- 6. Closeout: manager ok for missing=0; manager blocked for missing>0;
--    owner ok for missing>0, agent_held=0, fleet drops by missing ONCE,
--    with_agents drops by (returned+missing) ONCE (no double subtraction).
-- =========================================================================
begin;

-- 6a: Manager closeout with missing = 0 succeeds.
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select * from initialize_bottle_stock(100, 50, 'init'); -- fleet=168, with_agents=18, at_factory=150

select set_config('request.jwt.claims', '{"sub":"22222222-2222-4222-8222-222222222222"}', true);
-- Missing = 3 (10 held, 7 returned) MUST fail for manager!
select testkit.assert_error('closeout_missing_owner_only',
  $$select finalize_closeout('cccccccc-cccc-4ccc-8ccc-cccccccccccc', 7, 1000, 'mgr missing')$$);

-- Missing = 0 (10 held, 10 returned) succeeds for manager!
select finalize_closeout('cccccccc-cccc-4ccc-8ccc-cccccccccccc', 10, 1000, 'mgr full return');
select testkit.assert_true(
  agent_held('cccccccc-cccc-4ccc-8ccc-cccccccccccc') = 0
  and (select fleet_total = 168 and with_agents = 8 and at_factory = 160 from bottle_stock_summary())
  and (select count(*) from fleet_events where kind = 'closeout_missing') = 0,
  '6a: manager closeout missing=0 succeeds, moves 10 bottles to factory, fleet stays 168');

rollback;
reset role;

-- 6b: Owner closeout with missing = 3 (7 returned, 3 missing).
begin;
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select * from initialize_bottle_stock(100, 50, 'init'); -- fleet=168, with_agents=18, at_factory=150

select finalize_closeout('cccccccc-cccc-4ccc-8ccc-cccccccccccc', 7, 1000, 'owner missing 3');
select testkit.assert_true(
  agent_held('cccccccc-cccc-4ccc-8ccc-cccccccccccc') = 0
  and (select fleet_total = 165 and with_agents = 8 and at_factory = 157 from bottle_stock_summary())
  and (select count(*) from fleet_events
        where kind = 'closeout_missing'
          and agent_id = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'
          and qty = -3) = 1,
  '6b: owner closeout missing=3 drops fleet once (168->165), with_agents once (18->8), at_factory +7 (150->157)');

-- Closeout missing fleet event cannot be deleted directly by client.
select testkit.assert_error('fleet_closeout_immutable',
  $$delete from fleet_events where kind = 'closeout_missing'$$);

rollback;
reset role;

-- =========================================================================
-- 7. Paused agent (active=false, closed_at IS NULL) stays in with_agents
--    and appears in paused_holding.
-- =========================================================================
begin;
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select * from initialize_bottle_stock(100, 50, 'init');

update agents set active = false where id = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';

select testkit.assert_true(
  (select with_agents = 18
      and at_factory = 150
      and jsonb_array_length(paused_holding) = 1
      and (paused_holding -> 0 ->> 'id') = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
      and (paused_holding -> 0 ->> 'held')::int = 3
     from bottle_stock_summary()),
  '7: paused agent B (held=3) stays in with_agents=18 and appears in paused_holding');

rollback;
reset role;

-- =========================================================================
-- 8. data_quality_scan uses canonical held (destroyed bottles do NOT
--    trigger false deposit-overage or negative-held alarms).
-- =========================================================================
begin;
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select * from initialize_bottle_stock(100, 50, 'init');

insert into damage_items (id, name, unit_price, destroys_bottle)
values ('da530000-0000-4000-8000-000000000088', 'ဗူးကွဲ', 5000, true);

-- Agent C: deposit = 10, delivered = 10. Destroy 2 -> canonical held = 8.
-- Then deliver 2 replacements -> canonical held = 10 (= deposit), raw = 12 (> deposit!).
insert into agent_damage_charges (agent_id, item_id, item_name, unit_price, qty, total)
values ('cccccccc-cccc-4ccc-8ccc-cccccccccccc', 'da530000-0000-4000-8000-000000000088', 'x', 1, 2, 1);
insert into daily_entries (agent_id, delivered_qty, returned_qty, amount_collected)
values ('cccccccc-cccc-4ccc-8ccc-cccccccccccc', 2, 0, 600);

-- Assert data_quality_scan() produces ZERO sec 6b deposit-overage mismatch for Agent C
-- and ZERO negative-held issue for Agent C.
select testkit.assert_true(
  not exists (
    select 1
      from jsonb_array_elements(data_quality_scan() -> 'issues') elem
     where elem ->> 'recordId' = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'
       and elem ->> 'table' = 'agents'
       and elem ->> 'kind' = 'mismatch'
  ),
  '8a: data_quality_scan sec 6b uses canonical held (no false deposit-overage alarm after destroyed+replaced bottles)');

-- Also verify run_data_quality_alerts() does not emit a false neg_held alert for Agent C.
reset role;
select run_data_quality_alerts();
select testkit.assert_true(
  not exists (
    select 1 from notifications
     where tag like 'dqheld-cccccccc-cccc-4ccc-8ccc-cccccccccccc-%'
  ),
  '8b: run_data_quality_alerts emits no false negative-held alert for Agent C');

rollback;
reset role;

select '26_bottle_stock: all assertions passed';
