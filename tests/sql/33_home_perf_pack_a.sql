-- 33_home_perf_pack_a.sql — Migration 0060: Home Performance Pack A.
--
-- Verifies:
--   1. All three new performance indexes exist in pg_indexes with expected
--      tables and key definitions:
--        - daily_entries_date_created_idx
--        - agent_payments_date_created_idx
--        - daily_entries_created_idx
--   2. Role gate & function privileges on bottle_stock_summary() stay exact
--      (staff / agent / NULL-role blocked with 42501; owner & manager allowed;
--       PUBLIC & anon revoked, authenticated granted).
--   3. Full 17-field EQUIVALENCE between rewritten bottle_stock_summary() and
--      the original 0053 per-agent agent_held() scalar reference computation:
--        (a) Uninitialized baseline state (no fleet_events, no bottle_counts)
--        (b) Rich operational state combining:
--              * initialized opening + purchase + factory_loss
--              * damage-destroyed bottles (destroys_bottle = true) & non-destroying parts
--              * waived bottle loss (agent_loss_waived)
--              * closed agent settlement (returned_bottles + missing_bottles)
--              * paused agent holding bottles (+ paused agent holding 0)
--              * open bottle_counts discrepancy (diff <> 0)
--              * post-count deliveries & returns (created_at > last_count_at)
--        (c) Stale-count state (counted_at older than 3 days -> counts_stale = true)

-- =========================================================================
-- 1. Indexes exist in pg_indexes
-- =========================================================================

select testkit.assert_true(
  exists (
    select 1 from pg_indexes
     where schemaname = 'public'
       and tablename = 'daily_entries'
       and indexname = 'daily_entries_date_created_idx'
       and indexdef ilike '%(entry_date desc, created_at, id)%'
  ),
  '1a: daily_entries_date_created_idx exists on (entry_date desc, created_at asc, id asc)');

select testkit.assert_true(
  exists (
    select 1 from pg_indexes
     where schemaname = 'public'
       and tablename = 'agent_payments'
       and indexname = 'agent_payments_date_created_idx'
       and indexdef ilike '%(payment_date desc, created_at, id)%'
  ),
  '1b: agent_payments_date_created_idx exists on (payment_date desc, created_at asc, id asc)');

select testkit.assert_true(
  exists (
    select 1 from pg_indexes
     where schemaname = 'public'
       and tablename = 'daily_entries'
       and indexname = 'daily_entries_created_idx'
       and indexdef ilike '%(created_at desc)%'
  ),
  '1c: daily_entries_created_idx exists on (created_at desc)');

-- =========================================================================
-- 2. OM role gate & function grants on bottle_stock_summary()
-- =========================================================================

select testkit.assert_true(
  has_function_privilege('authenticated', 'public.bottle_stock_summary()', 'EXECUTE')
  and not has_function_privilege('anon', 'public.bottle_stock_summary()', 'EXECUTE')
  and not has_function_privilege('public', 'public.bottle_stock_summary()', 'EXECUTE'),
  '2a: bottle_stock_summary() grants: authenticated only, anon/public revoked');

begin;

-- Staff blocked with 42501 ('bottle_stock_summary: not allowed').
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
select testkit.assert_error('bottle_stock_summary: not allowed',
  $$select * from public.bottle_stock_summary()$$);

-- Verify exact SQLSTATE 42501 for staff caller.
do $$
declare
  v_code text;
begin
  begin
    perform * from public.bottle_stock_summary();
    raise exception 'expected 42501 for staff caller';
  exception when others then
    v_code := sqlstate;
  end;
  if v_code <> '42501' then
    raise exception 'expected SQLSTATE 42501, got %', v_code;
  end if;
end $$;

-- Agent blocked.
select set_config('request.jwt.claims', '{"sub":"44444444-4444-4444-8444-444444444444"}', true);
select testkit.assert_error('bottle_stock_summary: not allowed',
  $$select * from public.bottle_stock_summary()$$);

-- Unknown / NULL app_role() caller blocked.
select set_config('request.jwt.claims', '{"sub":"99999999-9999-4999-8999-999999999999"}', true);
select testkit.assert_error('bottle_stock_summary: not allowed',
  $$select * from public.bottle_stock_summary()$$);

-- Manager allowed.
select set_config('request.jwt.claims', '{"sub":"22222222-2222-4222-8222-222222222222"}', true);
select testkit.assert_true(
  (select count(*) = 1 from public.bottle_stock_summary()),
  '2b: manager can call bottle_stock_summary()');

-- Owner allowed.
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select testkit.assert_true(
  (select count(*) = 1 from public.bottle_stock_summary()),
  '2c: owner can call bottle_stock_summary()');

rollback;
reset role;

-- =========================================================================
-- 3. Full 17-field equivalence: uninitialized fixture baseline
-- =========================================================================

begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

do $$
declare
  v_got record;
  v_ref_init boolean;
  v_ref_fleet integer;
  v_ref_with_agents integer;
  v_ref_last public.bottle_counts%rowtype;
  v_ref_has_last boolean := false;
  v_ref_open public.bottle_counts%rowtype;
  v_ref_has_open boolean := false;
  v_ref_since_del integer := 0;
  v_ref_since_ret integer := 0;
  v_ref_paused jsonb;
begin
  select * into v_got from public.bottle_stock_summary();

  -- Old 0053 reference computation using scalar public.agent_held(a.id).
  select exists (select 1 from public.fleet_events where kind = 'opening') into v_ref_init;
  select coalesce(sum(fe.qty), 0)::integer into v_ref_fleet from public.fleet_events fe;
  select coalesce(sum(public.agent_held(a.id)), 0)::integer into v_ref_with_agents from public.agents a;

  select * into v_ref_last from public.bottle_counts order by counted_at desc, id desc limit 1;
  v_ref_has_last := found;

  select * into v_ref_open from public.bottle_counts where status = 'open' order by counted_at desc, id desc limit 1;
  v_ref_has_open := found;

  if v_ref_has_last then
    select coalesce(sum(e.delivered_qty), 0)::integer,
           coalesce(sum(e.returned_qty), 0)::integer
      into v_ref_since_del, v_ref_since_ret
      from public.daily_entries e
     where e.agent_id is not null
       and e.created_at > v_ref_last.counted_at;
  end if;

  select coalesce(
           jsonb_agg(
             jsonb_build_object('id', p.id, 'name', p.name, 'held', p.held)
             order by p.held desc, p.name
           ),
           '[]'::jsonb
         )
    into v_ref_paused
    from (
      select a.id, a.name, public.agent_held(a.id) as held
        from public.agents a
       where not a.active
         and a.closed_at is null
         and public.agent_held(a.id) > 0
    ) p;

  if v_got.initialized is distinct from v_ref_init
     or v_got.initialized is distinct from false
     or v_got.fleet_total is distinct from v_ref_fleet
     or v_got.with_agents is distinct from v_ref_with_agents
     or v_got.at_factory is distinct from (v_ref_fleet - v_ref_with_agents)::integer
     or v_got.last_count_id is distinct from (case when v_ref_has_last then v_ref_last.id else null end)
     or v_got.last_count_filled is distinct from (case when v_ref_has_last then v_ref_last.filled_count else null end)
     or v_got.last_count_empty is distinct from (case when v_ref_has_last then v_ref_last.empty_count else null end)
     or v_got.last_count_at is distinct from (case when v_ref_has_last then v_ref_last.counted_at else null end)
     or v_got.last_count_status is distinct from (case when v_ref_has_last then v_ref_last.status else null end)
     or v_got.last_count_diff is distinct from (case when v_ref_has_last then v_ref_last.diff else null end)
     or v_got.open_discrepancy is distinct from v_ref_has_open
     or v_got.open_count_id is distinct from (case when v_ref_has_open then v_ref_open.id else null end)
     or v_got.open_diff is distinct from (case when v_ref_has_open then v_ref_open.diff else null end)
     or v_got.counts_stale is distinct from ((not v_ref_has_last) or (v_ref_last.counted_at < now() - interval '3 days'))
     or v_got.since_count_delivered is distinct from v_ref_since_del
     or v_got.since_count_returned is distinct from v_ref_since_ret
     or v_got.paused_holding is distinct from v_ref_paused
  then
    raise exception '3a uninitialized equivalence mismatch: got=% ref_with_agents=%', to_jsonb(v_got), v_ref_with_agents;
  end if;
end $$;

rollback;
reset role;

-- =========================================================================
-- 4. Full 17-field equivalence: rich operational state
--    (damage-destroyed, parts damage, waived loss, closeout settlement,
--     paused agents [>0 and =0 held], open discrepancy, post-count flow,
--     and stale-count check)
-- =========================================================================

begin;

-- Setup as owner (authenticated).
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

-- Add extra agents:
--   D (dddd60...): paused with 4 held bottles (tests multi-paused ordering)
--   E (eeee60...): paused with 0 held bottles (must NOT appear in paused_holding)
--   F (ffff60...): will be closed out with returned + missing bottles (tests agent_settlements deduction)
insert into agents (id, code, name, default_unit_price, deposit_per_bottle) values
  ('dddd6000-0000-4000-8000-000000000001', 'T04', 'Paused Agent D', 300, 0),
  ('eeee6000-0000-4000-8000-000000000002', 'T05', 'Paused Zero E', 300, 0),
  ('ffff6000-0000-4000-8000-000000000003', 'T06', 'Closing Agent F', 300, 1000);

insert into agent_deposits (agent_id, bottles, price_per_bottle, amount) values
  ('ffff6000-0000-4000-8000-000000000003', 6, 1000, 6000);

insert into daily_entries (agent_id, delivered_qty, returned_qty, amount_collected) values
  ('dddd6000-0000-4000-8000-000000000001', 4, 0, 1200),
  ('ffff6000-0000-4000-8000-000000000003', 6, 0, 1800);

-- Pause Agent B (3 held), Agent D (4 held), and Agent E (0 held).
update agents set active = false
 where id in (
   'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
   'dddd6000-0000-4000-8000-000000000001',
   'eeee6000-0000-4000-8000-000000000002'
 );

-- Initialize bottle stock (filled=100, empty=50).
select * from public.initialize_bottle_stock(100, 50, 'Pack A init');

-- Fleet purchase (+25) and factory loss (-3).
insert into fleet_events (kind, qty, reason) values
  ('purchase', 25, 'new bottles'),
  ('factory_loss', -3, 'factory breakage');

-- Damage items: one destroys_bottle=true, one destroys_bottle=false.
insert into damage_items (id, name, unit_price, destroys_bottle) values
  ('da600000-0000-4000-8000-000000000001', 'Whole Bottle Broken', 5000, true),
  ('da600000-0000-4000-8000-000000000002', 'Cap Replacement', 500, false);

-- Agent C: 2 destroyed bottles + 4 cap charges (parts must not affect held).
insert into agent_damage_charges (agent_id, item_id, item_name, unit_price, qty, total, destroys_bottle) values
  ('cccccccc-cccc-4ccc-8ccc-cccccccccccc', 'da600000-0000-4000-8000-000000000001', 'x', 1, 2, 1, false),
  ('cccccccc-cccc-4ccc-8ccc-cccccccccccc', 'da600000-0000-4000-8000-000000000002', 'x', 1, 4, 1, true);

-- Agent A: 1 waived bottle loss (agent_loss_waived -> reduces held & fleet).
insert into fleet_events (kind, qty, agent_id, reason) values
  ('agent_loss_waived', -1, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'owner waived 1 bottle');

-- Agent F: finalize_closeout with 4 returned + 2 missing bottles (tests agent_settlements + closeout_missing).
select public.finalize_closeout('ffff6000-0000-4000-8000-000000000003', 4, 1000, 'Pack A closeout');

-- Record a physical count with an open discrepancy (expected at factory is 176, count 170 -> diff = -6).
select * from public.record_bottle_count(100, 70);

-- Shift the matched initial count 20 minutes earlier and the open count 10 minutes
-- earlier (as DB owner) so the open count remains the latest count AND the next
-- entry (created_at = now()) is strictly > last_count_at, exercising the new
-- daily_entries_created_idx with non-zero since_count_delivered & since_count_returned.
reset role;
update public.bottle_counts
   set counted_at = case
                      when status = 'open' then now() - interval '10 minutes'
                      else now() - interval '20 minutes'
                    end;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

insert into daily_entries (agent_id, delivered_qty, returned_qty, amount_collected) values
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 5, 2, 1500);

-- Assert all 17 fields of bottle_stock_summary() equal the 0053 scalar reference
-- AND verify non-trivial values (open_discrepancy, paused_holding order, since_count > 0).
do $$
declare
  v_got record;
  v_ref_init boolean;
  v_ref_fleet integer;
  v_ref_with_agents integer;
  v_ref_last public.bottle_counts%rowtype;
  v_ref_has_last boolean := false;
  v_ref_open public.bottle_counts%rowtype;
  v_ref_has_open boolean := false;
  v_ref_since_del integer := 0;
  v_ref_since_ret integer := 0;
  v_ref_paused jsonb;
begin
  select * into v_got from public.bottle_stock_summary();

  select exists (select 1 from public.fleet_events where kind = 'opening') into v_ref_init;
  select coalesce(sum(fe.qty), 0)::integer into v_ref_fleet from public.fleet_events fe;
  select coalesce(sum(public.agent_held(a.id)), 0)::integer into v_ref_with_agents from public.agents a;

  select * into v_ref_last from public.bottle_counts order by counted_at desc, id desc limit 1;
  v_ref_has_last := found;

  select * into v_ref_open from public.bottle_counts where status = 'open' order by counted_at desc, id desc limit 1;
  v_ref_has_open := found;

  if v_ref_has_last then
    select coalesce(sum(e.delivered_qty), 0)::integer,
           coalesce(sum(e.returned_qty), 0)::integer
      into v_ref_since_del, v_ref_since_ret
      from public.daily_entries e
     where e.agent_id is not null
       and e.created_at > v_ref_last.counted_at;
  end if;

  select coalesce(
           jsonb_agg(
             jsonb_build_object('id', p.id, 'name', p.name, 'held', p.held)
             order by p.held desc, p.name
           ),
           '[]'::jsonb
         )
    into v_ref_paused
    from (
      select a.id, a.name, public.agent_held(a.id) as held
        from public.agents a
       where not a.active
         and a.closed_at is null
         and public.agent_held(a.id) > 0
    ) p;

  -- Sanity-check that our scenario actually exercised every branch!
  if not v_got.initialized
     or not v_got.open_discrepancy
     or v_got.open_diff >= 0
     or v_got.counts_stale
     or v_got.since_count_delivered < 5
     or v_got.since_count_returned <> 2
     or jsonb_array_length(v_got.paused_holding) <> 2
     or (v_got.paused_holding -> 0 ->> 'name') <> 'Paused Agent D'
     or (v_got.paused_holding -> 1 ->> 'name') <> 'Test Agent B'
  then
    raise exception '4a scenario sanity check failed: %', to_jsonb(v_got);
  end if;

  -- Exact 17-field equivalence vs old 0053 scalar-agent_held reference.
  if v_got.initialized is distinct from v_ref_init
     or v_got.fleet_total is distinct from v_ref_fleet
     or v_got.with_agents is distinct from v_ref_with_agents
     or v_got.at_factory is distinct from (v_ref_fleet - v_ref_with_agents)::integer
     or v_got.last_count_id is distinct from (case when v_ref_has_last then v_ref_last.id else null end)
     or v_got.last_count_filled is distinct from (case when v_ref_has_last then v_ref_last.filled_count else null end)
     or v_got.last_count_empty is distinct from (case when v_ref_has_last then v_ref_last.empty_count else null end)
     or v_got.last_count_at is distinct from (case when v_ref_has_last then v_ref_last.counted_at else null end)
     or v_got.last_count_status is distinct from (case when v_ref_has_last then v_ref_last.status else null end)
     or v_got.last_count_diff is distinct from (case when v_ref_has_last then v_ref_last.diff else null end)
     or v_got.open_discrepancy is distinct from v_ref_has_open
     or v_got.open_count_id is distinct from (case when v_ref_has_open then v_ref_open.id else null end)
     or v_got.open_diff is distinct from (case when v_ref_has_open then v_ref_open.diff else null end)
     or v_got.counts_stale is distinct from ((not v_ref_has_last) or (v_ref_last.counted_at < now() - interval '3 days'))
     or v_got.since_count_delivered is distinct from v_ref_since_del
     or v_got.since_count_returned is distinct from v_ref_since_ret
     or v_got.paused_holding is distinct from v_ref_paused
  then
    raise exception '4b rich operational equivalence mismatch: got=% ref_fleet=% ref_with_agents=% ref_paused=%',
      to_jsonb(v_got), v_ref_fleet, v_ref_with_agents, v_ref_paused;
  end if;
end $$;

-- Stale count (> 3 days old) flips counts_stale = true.
reset role;
update public.bottle_counts
   set counted_at = now() - interval '4 days';

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select testkit.assert_true(
  (select counts_stale from public.bottle_stock_summary()),
  '4c: counts older than 3 days flip counts_stale = true');

rollback;
reset role;

select '33_home_perf_pack_a: all assertions passed';
