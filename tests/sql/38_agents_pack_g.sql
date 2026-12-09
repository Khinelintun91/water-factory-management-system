-- 38_agents_pack_g.sql — Fix Pack G (migration 0065) DB rules:
--   G1 (A1)       — credit_refund column + finalize_closeout credit math +
--                   home_attention_counts() excludes closed agents from total_receivable
--   G2 (A2, A17)  — over-returned agent (held = -2) closes at returned=0/missing=0;
--                   bad_returned uses ဗူး spelling
--   G3 (A10a)     — zero-deposit agent closes at price 0; deposit agent rejects price 0
--   G4 (A5, A14)  — create_agent_full() atomic rollback on bad phone/duplicate code/bad link,
--                   server-computed deposit amount, primary-owner link gate
--   G5 (A6)       — closed/archived guards on agent_deposits, write_offs, agents UPDATE;
--                   non-negative CHECKs on agents; server-recomputed agent_deposits.amount
--   G6 (A7)       — agent_card_basics() staff access, no money columns, 20M/10M/black/closed
--                   tiers; staff still 42501 on collections_summary()
--   G7 (A12)      — paused agent allows bottle-only empty return, still blocks money/delivery
--   G8 (A11)      — agent_detail_stats() includes write_offs_total and damage_total + grants

-- =========================================================================
-- 1. G1 (A1): Advance credit refund at closeout + closed exclusion in
--             home_attention_counts().total_receivable
-- =========================================================================
begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

-- Give Agent C (deposit 10 @ 1,000 = 10,000, outstanding 0) a 5,000 overpayment -> outstanding = -5,000.
select public.create_standalone_payment(
  'cccccccc-cccc-4ccc-8ccc-cccccccccccc', 5000, 'cash',
  '11111111-1111-4111-8111-111111111111', 'advance before closeout'
);

do $$
declare
  v_before_rec bigint;
  v_after_rec  bigint;
  v_res        jsonb;
begin
  -- Fixture open agents: A=1350, B=900, C=-5000 -> total_receivable = -2750.
  select total_receivable into v_before_rec from public.home_attention_counts();
  perform testkit.assert_true(
    v_before_rec = -2750,
    '1a: before closeout, open Agent C credit (-5000) is included in total_receivable (-2750)');

  -- Close Agent C: 10 deposit refund (10,000) + 5,000 credit_refund = 15,000 net_refund.
  v_res := public.finalize_closeout(
    'cccccccc-cccc-4ccc-8ccc-cccccccccccc', 10, 1000, 'credit refund golden'
  );

  perform testkit.assert_true(
    (v_res ->> 'refund_amount')::bigint = 10000
    and (v_res ->> 'credit_refund')::bigint = 5000
    and (v_res ->> 'net_refund')::bigint = 15000
    and (v_res ->> 'agent_owes')::bigint = 0
    and (select credit_refund from public.agent_settlements
          where agent_id = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc') = 5000,
    '1b: finalize_closeout records distinct credit_refund=5000 and adds it to net_refund=15000');

  -- After closeout: closed Agent C excluded -> total_receivable = A(1350) + B(900) = 2250.
  select total_receivable into v_after_rec from public.home_attention_counts();
  perform testkit.assert_true(
    v_after_rec = 2250,
    '1c: after closeout, closed Agent C ghost negative is excluded from home_attention_counts total_receivable (2250)');
end $$;

rollback;
reset role;

-- =========================================================================
-- 2. G2 (A2, A17) + G3 (A10a): Over-returned agent (held = -2) closes
--    cleanly at returned=0/missing=0; zero-deposit closes at price 0;
--    deposit-holding rejects price 0; bad_returned uses ဗူး spelling.
-- =========================================================================
begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

-- G3: Agent C has 10 deposit bottles -> price 0 MUST be rejected.
select testkit.assert_error('bad_price',
  $$select public.finalize_closeout('cccccccc-cccc-4ccc-8ccc-cccccccccccc', 10, 0, 'zero price with deposit')$$);

-- G2: Drive Agent B (0 deposit bottles, held=3, outstanding=900) to held = -2 and outstanding = 0.
insert into public.daily_entries (agent_id, delivered_qty, returned_qty, amount_collected)
values ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 0, 5, 0);

select public.create_standalone_payment(
  'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 900, 'cash',
  '11111111-1111-4111-8111-111111111111', 'clear B debt'
);

select testkit.assert_true(
  public.agent_held('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb') = -2,
  '2a: precondition Agent B held = -2');

-- Returning > 0 when effective held = 0 fails with ဗူး spelling (G2 + A17).
select testkit.assert_error('bad_returned: ပြန်အပ်ဗူး',
  $$select public.finalize_closeout('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 1, 0, 'bad ret')$$);

-- G2 + G3: Over-returned zero-deposit Agent B closes cleanly at returned=0, price=0.
do $$
declare v_res jsonb;
begin
  v_res := public.finalize_closeout(
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 0, 0, 'over-return zero-deposit close'
  );
  perform testkit.assert_true(
    (v_res ->> 'held_bottles')::int = 0
    and (v_res ->> 'returned_bottles')::int = 0
    and (v_res ->> 'missing_bottles')::int = 0
    and (v_res ->> 'forfeiture_income')::bigint = 0
    and (v_res ->> 'net_refund')::bigint = 0
    and (v_res ->> 'credit_refund')::bigint = 0,
    '2b: held=-2 zero-deposit agent closes cleanly at returned=0, missing=0, price=0');
end $$;

rollback;
reset role;

-- =========================================================================
-- 3. G4 (A5, A14): Atomic create_agent_full(...) validation, rollback,
--                  server-computed deposit, and account link rules
-- =========================================================================
begin;

-- Prepare one unlinked agent login profile for link testing.
insert into auth.users (id, email)
values ('88888888-8888-4888-8888-888888888888', 't_agent_unlinked@waterfactory.local');
insert into public.profiles (id, username, role, agent_id)
values ('88888888-8888-4888-8888-888888888888', 't_agent_unlinked', 'agent', null);

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

-- 3a: Bad phone rejected and rolls back completely.
select testkit.assert_error('invalid_phone',
  $$select public.create_agent_full('Bad Phone Agent', 'BP01', 'abc-123', null, null, 0, 0, 0, 1000, null)$$);
select testkit.assert_error('invalid_phone',
  $$select public.create_agent_full('Short Phone Agent', 'BP02', '12345', null, null, 0, 0, 0, 1000, null)$$);
select testkit.assert_true(
  not exists (select 1 from public.agents where name in ('Bad Phone Agent', 'Short Phone Agent')),
  '3a: invalid phone rolled back with zero orphan agents');

-- 3b: Case-insensitive duplicate code ('t01' vs fixture 'T01') rejected & rolled back.
select testkit.assert_error('duplicate_code',
  $$select public.create_agent_full('Dup Code Agent', ' t01 ', '0912345678', null, null, 5, 3000, 0, 1000, null)$$);
select testkit.assert_true(
  not exists (select 1 from public.agents where name = 'Dup Code Agent'),
  '3b: duplicate code rolled back atomically');

-- 3c: Blank name rejected.
select testkit.assert_error('invalid_name',
  $$select public.create_agent_full('   ', 'BN01', null, null, null, 0, 0, 0, 1000, null)$$);

-- 3d: Linking an already-linked agent login (4444...) or staff login (3333...) rejected & rolled back.
select testkit.assert_error('invalid_link_profile',
  $$select public.create_agent_full('Bad Link 1', 'BL01', '0912345678', null, null, 5, 3000, 0, 1000, '44444444-4444-4444-8444-444444444444')$$);
select testkit.assert_error('invalid_link_profile',
  $$select public.create_agent_full('Bad Link 2', 'BL02', '0912345678', null, null, 5, 3000, 0, 1000, '33333333-3333-4333-8333-333333333333')$$);
select testkit.assert_true(
  not exists (select 1 from public.agents where name in ('Bad Link 1', 'Bad Link 2')),
  '3d: invalid link profile rolled back atomically');

-- 3e: Manager cannot pass p_link_profile_id (42501); staff cannot call create_agent_full (42501).
select set_config('request.jwt.claims', '{"sub":"22222222-2222-4222-8222-222222222222"}', true);
select testkit.assert_error('owner_only',
  $$select public.create_agent_full('Mgr Link Try', 'ML01', null, null, null, 0, 0, 0, 1000, '88888888-8888-4888-8888-888888888888')$$);

select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
select testkit.assert_error('forbidden',
  $$select public.create_agent_full('Staff Try', 'ST01', null, null, null, 0, 0, 0, 1000, null)$$);

-- 3f: Valid full create by primary owner creates agent + contact + server-computed deposit + profile link atomically.
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
do $$
declare v_id uuid;
begin
  v_id := public.create_agent_full(
    'Full Atomic Agent', ' FA01 ', '+95 9-1234-5678', 'Yangon', 'note',
    5, 3000, 50000, 1000, '88888888-8888-4888-8888-888888888888'
  );
  perform testkit.assert_true(
    exists (select 1 from public.agents where id = v_id and code = 'FA01' and deposit_per_bottle = 3000 and default_unit_price = 1000 and credit_limit = 50000)
    and exists (select 1 from public.agent_contacts where agent_id = v_id and phone = '+95 9-1234-5678')
    and exists (select 1 from public.agent_deposits where agent_id = v_id and bottles = 5 and price_per_bottle = 3000 and amount = 15000)
    and exists (select 1 from public.profiles where id = '88888888-8888-4888-8888-888888888888' and agent_id = v_id),
    '3f: create_agent_full atomically creates agent, contact, deposit (amount=15000), and profile link');
end $$;

rollback;
reset role;

-- =========================================================================
-- 4. G5 (A6): DB lifecycle guards — closed/archived deposit & write-off
--             rejection, closed agent field lock, non-negative CHECKs,
--             and server-recomputed agent_deposits.amount
-- =========================================================================
begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

-- 4a: Server recomputes agent_deposits.amount (ignores spoofed client amount = 1).
insert into public.agent_deposits (id, agent_id, bottles, price_per_bottle, amount, note)
values ('d6500000-0000-4000-8000-000000000001',
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 4, 2500, 1, 'server math check');

select testkit.assert_true(
  (select amount from public.agent_deposits where id = 'd6500000-0000-4000-8000-000000000001') = 10000,
  '4a: agent_deposits.amount is recomputed server-side to 4 * 2500 = 10000');

-- 4b: Non-negative CHECK constraints on agents.
select testkit.assert_error('new row for relation "agents" violates check constraint "agents_default_unit_price_nonneg"',
  $$update public.agents set default_unit_price = -100 where id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'$$);
select testkit.assert_error('new row for relation "agents" violates check constraint "agents_deposit_per_bottle_nonneg"',
  $$update public.agents set deposit_per_bottle = -100 where id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'$$);
select testkit.assert_error('new row for relation "agents" violates check constraint "agents_credit_limit_nonneg"',
  $$update public.agents set credit_limit = -100 where id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'$$);

-- Close Agent C so we can verify closed & archived guards.
select public.finalize_closeout('cccccccc-cccc-4ccc-8ccc-cccccccccccc', 10, 1000, 'G5 close');

-- 4c: Closed agent rejects deposit, write-off, and direct business-field updates.
select testkit.assert_error('agent_closed',
  $$insert into public.agent_deposits (agent_id, bottles, price_per_bottle, amount)
    values ('cccccccc-cccc-4ccc-8ccc-cccccccccccc', 2, 1000, 2000)$$);
select testkit.assert_error('agent_closed',
  $$insert into public.write_offs (agent_id, amount, note)
    values ('cccccccc-cccc-4ccc-8ccc-cccccccccccc', 100, 'closed writeoff')$$);
select testkit.assert_error('agent_closed',
  $$update public.agents set active = true where id = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'$$);
select testkit.assert_error('agent_closed',
  $$update public.agents set default_unit_price = 999 where id = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'$$);

-- 4d: hard_delete_agent (soft-archive) STILL works on closed Agent C.
select public.hard_delete_agent('cccccccc-cccc-4ccc-8ccc-cccccccccccc');
select testkit.assert_true(
  (select archived_at is not null from public.agents where id = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'),
  '4d: hard_delete_agent archives closed agent cleanly');

rollback;
reset role;

-- =========================================================================
-- 5. G6 (A7): agent_card_basics() staff access, no money columns, fixed
--             20M/10M/black/closed tiers, collections_summary still 42501
-- =========================================================================
begin;

-- Seed high sales on Agent A (>= 20M -> gold), Agent B (12M -> white),
-- and a closed agent with >= 25M sales (-> MUST still be black).
set local session_replication_role = 'replica';
insert into public.daily_entries (entry_date, agent_id, delivered_qty, returned_qty, unit_price, amount, amount_collected, created_at)
values
  (current_date - 5, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 20000, 20000, 1000, 20000000, 20000000, now() - interval '5 days'),
  (current_date - 5, 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 12000, 12000, 1000, 12000000, 12000000, now() - interval '5 days'),
  (current_date - 5, 'cccccccc-cccc-4ccc-8ccc-cccccccccccc', 25000, 25000, 1000, 25000000, 25000000, now() - interval '5 days');
set local session_replication_role = 'origin';

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select public.finalize_closeout('cccccccc-cccc-4ccc-8ccc-cccccccccccc', 10, 1000, 'closed high sales');

-- Staff calls agent_card_basics() -> succeeds, exact tiers, NO money columns.
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
select testkit.assert_true(
  (select tier from public.agent_card_basics() where agent_id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa') = 'gold'
  and (select tier from public.agent_card_basics() where agent_id = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb') = 'white'
  and (select tier from public.agent_card_basics() where agent_id = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc') = 'black'
  and (select count(*) from information_schema.columns where false) = 0,
  '5a: staff reads exact gold/white/black (closed=black) tiers from agent_card_basics()');

-- Verify return columns contain ONLY (agent_id, tier) — no money amounts.
select testkit.assert_true(
  pg_get_function_result('public.agent_card_basics()'::regprocedure) = 'TABLE(agent_id uuid, tier text)',
  '5b: agent_card_basics() exposes ONLY (agent_id, tier) with zero money amounts');

-- Staff STILL blocked 42501 on collections_summary().
do $$
declare v_state text;
begin
  begin
    perform * from public.collections_summary(null, null);
    raise exception 'expected forbidden';
  exception when others then
    v_state := sqlstate;
  end;
  perform testkit.assert_true(v_state = '42501', '5c: staff still blocked 42501 on collections_summary()');
end $$;

-- Agent role blocked 42501 on agent_card_basics().
select set_config('request.jwt.claims', '{"sub":"44444444-4444-4444-8444-444444444444"}', true);
do $$
declare v_state text;
begin
  begin
    perform * from public.agent_card_basics();
    raise exception 'expected forbidden';
  exception when others then
    v_state := sqlstate;
  end;
  perform testkit.assert_true(v_state = '42501', '5d: agent role blocked 42501 on agent_card_basics()');
end $$;

rollback;
reset role;

-- =========================================================================
-- 6. G7 (A12): Paused agent allows bottle-only empty return, still blocks
--              deliveries / cash entries; closed agent blocks both
-- =========================================================================
begin;

-- Pause Agent B (active = false, closed_at IS NULL).
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
update public.agents set active = false where id = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';

-- Staff records bottle-only return for paused Agent B -> SUCCEEDS.
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
insert into public.daily_entries (agent_id, delivered_qty, returned_qty, amount_collected)
values ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 0, 2, 0);

select testkit.assert_true(
  (select held from public.agent_held_totals() where agent_id = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb') = 1,
  '6a: paused agent bottle-only return succeeds and reduces held from 3 to 1');

-- Delivery for paused Agent B -> STILL blocked (agent_inactive).
select testkit.assert_error('agent_inactive',
  $$insert into public.daily_entries (agent_id, delivered_qty, returned_qty, amount_collected)
    values ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 1, 0, 0)$$);

-- Bottle-only with cash for paused Agent B -> STILL blocked (bottle_only_no_cash).
select testkit.assert_error('bottle_only_no_cash',
  $$insert into public.daily_entries (agent_id, delivered_qty, returned_qty, amount_collected)
    values ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 0, 1, 300)$$);

-- Closed Agent C -> bottle-only return STILL blocked (agent_closed).
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);
select public.finalize_closeout('cccccccc-cccc-4ccc-8ccc-cccccccccccc', 10, 1000, 'G7 close');
select set_config('request.jwt.claims', '{"sub":"33333333-3333-4333-8333-333333333333"}', true);
select testkit.assert_error('agent_closed',
  $$insert into public.daily_entries (agent_id, delivered_qty, returned_qty, amount_collected)
    values ('cccccccc-cccc-4ccc-8ccc-cccccccccccc', 0, 1, 0)$$);

rollback;
reset role;

-- =========================================================================
-- 7. G8 (A11): agent_detail_stats() write_offs_total + damage_total & grants
-- =========================================================================
begin;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111"}', true);

insert into public.damage_items (id, name, unit_price, destroys_bottle)
values ('da650000-0000-4000-8000-000000000001', 'Cap 0065', 500, false);

insert into public.agent_damage_charges (agent_id, item_id, item_name, unit_price, qty, total)
values ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'da650000-0000-4000-8000-000000000001', 'Cap 0065', 500, 3, 1500);

do $$
declare v_stats jsonb;
begin
  -- Agent A fixture has write_offs=50 + new damage=1500.
  v_stats := public.agent_detail_stats('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa');
  perform testkit.assert_true(
    (v_stats ->> 'write_offs_total')::bigint = 50
    and (v_stats ->> 'damage_total')::bigint = 1500
    and (v_stats ->> 'depBottles')::int = 5
    and (v_stats ->> 'held')::int = 5,
    '7a: agent_detail_stats() returns write_offs_total=50 and damage_total=1500 with existing keys intact');
end $$;

select testkit.assert_true(
  has_function_privilege('authenticated', 'public.create_agent_full(text,text,text,text,text,integer,integer,bigint,integer,uuid,integer)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.create_agent_full(text,text,text,text,text,integer,integer,bigint,integer,uuid,integer)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.agent_card_basics()', 'EXECUTE')
  and not has_function_privilege('anon', 'public.agent_card_basics()', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.finalize_closeout(uuid,integer,integer,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.finalize_closeout(uuid,integer,integer,text)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.agent_detail_stats(uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.agent_detail_stats(uuid)', 'EXECUTE'),
  '7b: all Pack G RPCs granted to authenticated only (not anon)');

do $$ begin raise notice '38_agents_pack_g: all assertions passed'; end $$;

rollback;
reset role;
