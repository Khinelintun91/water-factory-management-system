-- 0069_inventory_fix_pack_k.sql — Fix Pack K (Inventory / Bottle Stock Hardening)
--
-- Implements Owner-approved Fix Pack K decisions (Q1 = Option A, Q2 = Option A,
-- Q3 = Option A) from docs/reports/inventory-review-2026-12-24.md:
--   K-A (K1, K7):
--     - Add monotonic fleet_events.seq (identity) so pre-opening vs post-opening
--       events separate deterministically even inside a single transaction.
--     - Add internal set-based helper public._total_agent_held() (eliminating
--       N+1 agent_held() loops in initialize_bottle_stock & bottle_counts trigger).
--     - Anchor fleet_total on the opening event (fe.seq >= v_open_seq) in BOTH
--       bottle_stock_summary() and bottle_counts_before_insert(), fixing the
--       live-confirmed Day-1 -1,343 double-subtraction bug.
--     - Serialize initialize_bottle_stock() & bottle_counts_before_insert() with
--       advisory transaction locks.
--     - Block deleting pre-opening destroying agent_damage_charges once opening
--       exists (pre_opening_delete_blocked).
--   K-B (K2):
--     - Enforce stock_not_initialized and current-month month_lock directly
--       inside bottle_counts_before_insert() (closes direct client INSERT bypass).
--     - Attach bottle_counts_month_lock (BEFORE UPDATE OR DELETE) enforcing
--       SPEC Rule #6 across resolve_bottle_count('recount') and all mutations.
--   K-C (K3, K15):
--     - Add fleet_events.client_request_id (unique partial index) & change_reason.
--     - Update fleet_events_before_insert() (preserving future_date_not_allowed
--       FIRST for test 32, then enforcing stock_not_initialized for manual
--       purchase/factory_loss).
--     - Add idempotent Owner-only public.create_fleet_event(...).
--     - Add atomic Owner-only public.delete_fleet_event(p_event_id, p_reason)
--       explicitly enforcing ALL delete guards under SECURITY DEFINER without
--       breaking direct DELETE in untouched SQL suite 26_bottle_stock.sql.
--   K-D (K14):
--     - Add bottle_counts_notify_open AFTER INSERT trigger alerting active
--       Owner/Managers (excluding creator) whenever an open discrepancy occurs.
--
-- Untouched compatibility:
--   - Exact signatures preserved for bottle_stock_summary(),
--     initialize_bottle_stock(integer, integer, text),
--     record_bottle_count(integer, integer),
--     resolve_bottle_count(uuid, text, text).

-- =========================================================================
-- 1. Schema additions on public.fleet_events
-- =========================================================================

alter table public.fleet_events
  add column if not exists seq bigint generated always as identity;

create unique index if not exists fleet_events_seq_uidx
  on public.fleet_events (seq);

alter table public.fleet_events
  add column if not exists client_request_id uuid;

create unique index if not exists fleet_events_client_req_uidx
  on public.fleet_events (client_request_id)
  where client_request_id is not null;

alter table public.fleet_events
  add column if not exists change_reason text;

-- =========================================================================
-- 2. Internal set-based helper: public._total_agent_held()
--    Single-pass CTE mirroring 0060 bottle_stock_summary() & 0053 agent_held().
-- =========================================================================

create or replace function public._total_agent_held()
returns integer
language sql
stable
security definer
set search_path = public
as $$
  with ent as (
    select e.agent_id,
           sum(e.delivered_qty - e.returned_qty)::bigint as net_qty
      from public.daily_entries e
     where e.agent_id is not null
     group by e.agent_id
  ),
  dmg as (
    select dc.agent_id,
           sum(dc.qty)::bigint as destroyed_qty
      from public.agent_damage_charges dc
     where dc.agent_id is not null
       and dc.destroys_bottle
     group by dc.agent_id
  ),
  stl as (
    select s.agent_id,
           sum(s.returned_bottles + s.missing_bottles)::bigint as settled_qty
      from public.agent_settlements s
     where s.agent_id is not null
     group by s.agent_id
  ),
  waiv as (
    select fe.agent_id,
           sum(-fe.qty)::bigint as waived_qty
      from public.fleet_events fe
     where fe.agent_id is not null
       and fe.kind = 'agent_loss_waived'
     group by fe.agent_id
  )
  select coalesce(sum(
    coalesce(ent.net_qty, 0)
    - coalesce(dmg.destroyed_qty, 0)
    - coalesce(stl.settled_qty, 0)
    - coalesce(waiv.waived_qty, 0)
  ), 0)::integer
    from public.agents a
    left join ent  on ent.agent_id  = a.id
    left join dmg  on dmg.agent_id  = a.id
    left join stl  on stl.agent_id  = a.id
    left join waiv on waiv.agent_id = a.id;
$$;

revoke all on function public._total_agent_held() from public, anon, authenticated;

-- =========================================================================
-- 3. K-A (K1): Opening-anchored public.bottle_stock_summary()
--    Exact 0-arg signature and 17 return columns preserved.
-- =========================================================================

create or replace function public.bottle_stock_summary()
returns table (
  initialized           boolean,
  fleet_total           integer,
  with_agents           integer,
  at_factory            integer,
  last_count_id         uuid,
  last_count_filled     integer,
  last_count_empty      integer,
  last_count_at         timestamptz,
  last_count_status     text,
  last_count_diff       integer,
  open_discrepancy      boolean,
  open_count_id         uuid,
  open_diff             integer,
  counts_stale          boolean,
  since_count_delivered integer,
  since_count_returned  integer,
  paused_holding        jsonb
)
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_open_seq     bigint;
  v_init         boolean := false;
  v_fleet        integer := 0;
  v_with_agents  integer := 0;
  v_last         public.bottle_counts%rowtype;
  v_has_last     boolean := false;
  v_open         public.bottle_counts%rowtype;
  v_has_open     boolean := false;
  v_since_del    integer := 0;
  v_since_ret    integer := 0;
  v_paused       jsonb := '[]'::jsonb;
begin
  if not public.is_owner_manager() then
    raise exception 'bottle_stock_summary: not allowed'
      using errcode = '42501';
  end if;

  -- Anchor fleet_total on the opening event (fe.seq >= v_open_seq) so
  -- historical pre-opening agent_damage_loss / closeout_missing rows that
  -- were already reflected in the Day-1 physical count are never subtracted
  -- a second time (K1).
  select fe.seq into v_open_seq
    from public.fleet_events fe
   where fe.kind = 'opening'
   limit 1;

  if v_open_seq is not null then
    v_init := true;
    select coalesce(sum(fe.qty), 0)::integer
      into v_fleet
      from public.fleet_events fe
     where fe.seq >= v_open_seq;
  else
    v_init := false;
    v_fleet := 0;
  end if;

  with ent as (
    select e.agent_id,
           sum(e.delivered_qty - e.returned_qty)::bigint as net_qty
      from public.daily_entries e
     where e.agent_id is not null
     group by e.agent_id
  ),
  dmg as (
    select dc.agent_id,
           sum(dc.qty)::bigint as destroyed_qty
      from public.agent_damage_charges dc
     where dc.agent_id is not null
       and dc.destroys_bottle
     group by dc.agent_id
  ),
  stl as (
    select s.agent_id,
           sum(s.returned_bottles + s.missing_bottles)::bigint as settled_qty
      from public.agent_settlements s
     where s.agent_id is not null
     group by s.agent_id
  ),
  waiv as (
    select fe.agent_id,
           sum(-fe.qty)::bigint as waived_qty
      from public.fleet_events fe
     where fe.agent_id is not null
       and fe.kind = 'agent_loss_waived'
     group by fe.agent_id
  ),
  per_agent as (
    select a.id,
           a.name,
           a.active,
           a.closed_at,
           (
             coalesce(ent.net_qty, 0)
             - coalesce(dmg.destroyed_qty, 0)
             - coalesce(stl.settled_qty, 0)
             - coalesce(waiv.waived_qty, 0)
           )::integer as held
      from public.agents a
      left join ent  on ent.agent_id  = a.id
      left join dmg  on dmg.agent_id  = a.id
      left join stl  on stl.agent_id  = a.id
      left join waiv on waiv.agent_id = a.id
  )
  select coalesce(sum(pa.held), 0)::integer,
         coalesce(
           jsonb_agg(
             jsonb_build_object('id', pa.id, 'name', pa.name, 'held', pa.held)
             order by pa.held desc, pa.name
           ) filter (where not pa.active and pa.closed_at is null and pa.held > 0),
           '[]'::jsonb
         )
    into v_with_agents, v_paused
    from per_agent pa;

  select * into v_last
    from public.bottle_counts
   order by counted_at desc, id desc
   limit 1;
  v_has_last := found;

  select * into v_open
    from public.bottle_counts
   where status = 'open'
   order by counted_at desc, id desc
   limit 1;
  v_has_open := found;

  if v_has_last then
    select coalesce(sum(e.delivered_qty), 0)::integer,
           coalesce(sum(e.returned_qty), 0)::integer
      into v_since_del, v_since_ret
      from public.daily_entries e
     where e.agent_id is not null
       and e.created_at > v_last.counted_at;
  end if;

  return query
  select
    v_init,
    v_fleet,
    v_with_agents,
    (v_fleet - v_with_agents)::integer,
    case when v_has_last then v_last.id else null end,
    case when v_has_last then v_last.filled_count else null end,
    case when v_has_last then v_last.empty_count else null end,
    case when v_has_last then v_last.counted_at else null end,
    case when v_has_last then v_last.status else null end,
    case when v_has_last then v_last.diff else null end,
    v_has_open,
    case when v_has_open then v_open.id else null end,
    case when v_has_open then v_open.diff else null end,
    (not v_has_last) or (v_last.counted_at < now() - interval '3 days'),
    v_since_del,
    v_since_ret,
    v_paused;
end $$;

revoke all on function public.bottle_stock_summary() from public, anon;
grant execute on function public.bottle_stock_summary() to authenticated;

-- =========================================================================
-- 4. K-A + K-B (K1, K2, K7): Hardened public.bottle_counts_before_insert()
--    + public.bottle_counts_guard_month_lock()
-- =========================================================================

create or replace function public.bottle_counts_before_insert() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_open_seq    bigint;
  v_cur_month   date := date_trunc('month', (now() at time zone 'Asia/Yangon')::date)::date;
  v_fleet       integer;
  v_with_agents integer;
  v_expected    integer;
begin
  -- Serialize count writes so concurrent calls can never leave two open rows.
  perform pg_advisory_xact_lock(hashtext('public.bottle_counts'));

  -- Enforce initialization even on direct client INSERT (K2).
  select fe.seq into v_open_seq
    from public.fleet_events fe
   where fe.kind = 'opening'
   limit 1;
  if v_open_seq is null then
    raise exception 'stock_not_initialized: initialize bottle stock first'
      using errcode = 'P0001';
  end if;

  -- SPEC Rule #6: locked month blocks new counts for ALL roles (K2).
  if exists (select 1 from public.month_locks where month = v_cur_month) then
    raise exception 'month_locked: % is locked', to_char(v_cur_month, 'YYYY-MM')
      using errcode = 'P0001';
  end if;

  -- Server-only timestamp: no client (not even owner) may backdate a count.
  new.counted_at := now();
  new.created_at := now();

  -- Compute expected_at_factory using opening-anchored fleet_total (K1) and
  -- single-pass set-based _total_agent_held() (K7) — exact parity with
  -- bottle_stock_summary().
  select coalesce(sum(fe.qty), 0)::integer
    into v_fleet
    from public.fleet_events fe
   where fe.seq >= v_open_seq;

  v_with_agents := public._total_agent_held();
  v_expected := v_fleet - v_with_agents;

  new.expected_at_factory := v_expected;

  if (new.filled_count + new.empty_count) = v_expected then
    new.status := 'matched';
  else
    new.status := 'open';
  end if;

  new.resolved_by := null;
  new.resolved_at := null;
  new.resolution_note := null;

  -- Supersede any older open discrepancy so a shortage can never be written
  -- off twice from stale counts.
  update public.bottle_counts
     set status = 'superseded'
   where status = 'open';

  return new;
end $$;

revoke all on function public.bottle_counts_before_insert() from public, anon, authenticated;

create or replace function public.bottle_counts_guard_month_lock() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_cnt_month date := date_trunc('month', (old.counted_at at time zone 'Asia/Yangon')::date)::date;
  v_cur_month date := date_trunc('month', (now() at time zone 'Asia/Yangon')::date)::date;
begin
  if exists (select 1 from public.month_locks where month = v_cnt_month) then
    raise exception 'month_locked: % is locked', to_char(v_cnt_month, 'YYYY-MM')
      using errcode = 'P0001';
  end if;

  if tg_op = 'UPDATE' and v_cur_month <> v_cnt_month then
    if exists (select 1 from public.month_locks where month = v_cur_month) then
      raise exception 'month_locked: % is locked', to_char(v_cur_month, 'YYYY-MM')
        using errcode = 'P0001';
    end if;
  end if;

  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end $$;

revoke all on function public.bottle_counts_guard_month_lock() from public, anon, authenticated;

drop trigger if exists bottle_counts_month_lock on public.bottle_counts;
create trigger bottle_counts_month_lock
  before update or delete on public.bottle_counts
  for each row execute function public.bottle_counts_guard_month_lock();

-- =========================================================================
-- 5. K-A (K1, K7): Updated public.initialize_bottle_stock(integer, integer, text)
--    Exact 3-arg signature preserved for tests/sql/31_pre_pilot_hardening.sql.
-- =========================================================================

create or replace function public.initialize_bottle_stock(
  p_filled integer,
  p_empty  integer,
  p_note   text default null
)
returns table (
  initialized           boolean,
  fleet_total           integer,
  with_agents           integer,
  at_factory            integer,
  last_count_id         uuid,
  last_count_filled     integer,
  last_count_empty      integer,
  last_count_at         timestamptz,
  last_count_status     text,
  last_count_diff       integer,
  open_discrepancy      boolean,
  open_count_id         uuid,
  open_diff             integer,
  counts_stale          boolean,
  since_count_delivered integer,
  since_count_returned  integer,
  paused_holding        jsonb
)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_a0     integer;
  v_total  integer;
  v_reason text;
begin
  if public.app_role() is distinct from 'owner' then
    raise exception 'initialize_bottle_stock: owner_only'
      using errcode = '42501';
  end if;

  perform pg_advisory_xact_lock(hashtext('public.fleet_opening'));

  if p_filled is null or p_filled < 0 or p_empty is null or p_empty < 0 then
    raise exception 'invalid_count: filled and empty counts must be >= 0'
      using errcode = 'P0001';
  end if;

  if exists (select 1 from public.fleet_events where kind = 'opening') then
    raise exception 'already_initialized: bottle stock opening already exists'
      using errcode = 'P0001';
  end if;

  v_a0 := public._total_agent_held();
  v_total := p_filled + p_empty + v_a0;
  if v_total <= 0 then
    raise exception 'invalid_opening_qty: total fleet must be positive'
      using errcode = 'P0001';
  end if;

  v_reason := coalesce(nullif(btrim(p_note), ''), 'စတင်သတ်မှတ်ချက်');
  if char_length(v_reason) < 2 then
    v_reason := 'စတင်သတ်မှတ်ချက်';
  end if;

  perform set_config('wf.fleet_internal_write', 'initialize_bottle_stock', true);
  insert into public.fleet_events (kind, qty, agent_id, reason, event_date)
  values ('opening', v_total, null, v_reason, (now() at time zone 'Asia/Yangon')::date);
  perform set_config('wf.fleet_internal_write', '', true);

  insert into public.bottle_counts (filled_count, empty_count)
  values (p_filled, p_empty);

  return query select * from public.bottle_stock_summary();
end $$;

revoke all on function public.initialize_bottle_stock(integer, integer, text) from public, anon;
grant execute on function public.initialize_bottle_stock(integer, integer, text) to authenticated;

-- =========================================================================
-- 6. K-A (K1): Guard pre-opening destroying damage charge deletion after opening
-- =========================================================================

create or replace function public.damage_charge_before_delete() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_agent    public.agents%rowtype;
  v_open_seq bigint;
begin
  select * into v_agent from public.agents where id = old.agent_id;
  if v_agent.id is not null and (v_agent.closed_at is not null or v_agent.archived_at is not null) then
    raise exception 'agent_closed: cannot delete damage charge for a closed agent'
      using errcode = 'P0001';
  end if;

  if old.destroys_bottle then
    select fe.seq into v_open_seq
      from public.fleet_events fe
     where fe.kind = 'opening'
     limit 1;
    if v_open_seq is not null
       and exists (
         select 1
           from public.fleet_events fe
          where fe.source_damage_charge_id = old.id
            and fe.seq < v_open_seq
       ) then
      raise exception 'pre_opening_delete_blocked: ဗူးစတော့ စတင်သတ်မှတ်ချက် မတိုင်မီ ဗူးပျက်စီး မှတ်တမ်းကို ဖျက်၍ မရပါ'
        using errcode = 'P0001';
    end if;
  end if;

  return old;
end $$;

revoke all on function public.damage_charge_before_delete() from public, anon, authenticated;

-- =========================================================================
-- 7. K-C (K3): fleet_events_before_insert() + idempotent create_fleet_event()
-- =========================================================================

create or replace function public.fleet_events_before_insert() returns trigger
language plpgsql
set search_path = public
as $$
declare
  v_flag  text := coalesce(current_setting('wf.fleet_internal_write', true), '');
  v_agent public.agents%rowtype;
begin
  -- Future-date guard MUST remain first (verified by 32_pre_pilot_hardening_pack2.sql).
  if new.event_date is null or new.event_date > (now() at time zone 'Asia/Yangon')::date then
    raise exception 'future_date_not_allowed: event_date cannot be in the future (Asia/Yangon)'
      using errcode = 'P0001';
  end if;

  if new.kind in ('purchase', 'factory_loss') then
    if not exists (select 1 from public.fleet_events where kind = 'opening') then
      raise exception 'stock_not_initialized: initialize bottle stock first'
        using errcode = 'P0001';
    end if;
  elsif new.kind = 'agent_damage_loss' then
    if current_user in ('authenticated', 'anon') or v_flag <> 'damage_charge' then
      raise exception 'fleet_damage_trigger_only: agent_damage_loss can only be created via agent_damage_charges'
        using errcode = 'P0001';
    end if;
  elsif new.kind = 'closeout_missing' then
    if current_user in ('authenticated', 'anon') or v_flag <> 'finalize_closeout' then
      raise exception 'fleet_closeout_only: closeout_missing can only be created via finalize_closeout'
        using errcode = 'P0001';
    end if;
  elsif new.kind in ('count_writeoff', 'count_surplus') then
    if current_user in ('authenticated', 'anon') or v_flag <> 'resolve_bottle_count' then
      raise exception 'fleet_count_resolve_only: count writeoff/surplus must be created via resolve_bottle_count'
        using errcode = 'P0001';
    end if;
  elsif new.kind = 'opening' then
    if current_user in ('authenticated', 'anon') or v_flag <> 'initialize_bottle_stock' then
      raise exception 'fleet_opening_rpc_only: opening must be created via initialize_bottle_stock'
        using errcode = 'P0001';
    end if;
  elsif new.kind = 'agent_loss_waived' then
    select * into v_agent from public.agents where id = new.agent_id;
    if v_agent.id is null then
      raise exception 'agent_not_found' using errcode = 'P0001';
    end if;
    if v_agent.closed_at is not null then
      raise exception 'agent_closed: cannot record waived loss for a closed agent'
        using errcode = 'P0001';
    end if;
    if v_agent.archived_at is not null then
      raise exception 'agent_archived: cannot record waived loss for an archived agent'
        using errcode = 'P0001';
    end if;
    if (-new.qty) > public.agent_held(new.agent_id) then
      raise exception 'damage_qty_exceeds_held: qty % exceeds held bottles %',
        -new.qty, public.agent_held(new.agent_id)
        using errcode = 'P0001';
    end if;
  end if;

  return new;
end $$;

revoke all on function public.fleet_events_before_insert() from public, anon, authenticated;

create or replace function public.create_fleet_event(
  p_kind              text,
  p_qty               integer,
  p_reason            text,
  p_event_date        date default null,
  p_client_request_id uuid default null
)
returns public.fleet_events
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid        uuid := auth.uid();
  v_existing   public.fleet_events%rowtype;
  v_reason     text := btrim(coalesce(p_reason, ''));
  v_date       date := coalesce(p_event_date, (now() at time zone 'Asia/Yangon')::date);
  v_signed_qty integer;
  v_saved      public.fleet_events%rowtype;
begin
  if v_uid is null or public.app_role() is distinct from 'owner' then
    raise exception 'create_fleet_event: owner_only'
      using errcode = '42501';
  end if;

  -- Idempotent replay check before validation/write.
  if p_client_request_id is not null then
    select * into v_existing
      from public.fleet_events
     where client_request_id = p_client_request_id;
    if v_existing.id is not null then
      return v_existing;
    end if;
  end if;

  if p_kind is null or p_kind not in ('purchase', 'factory_loss') then
    raise exception 'invalid_fleet_kind: ဝယ်ယူ သို့မဟုတ် စက်ရုံပျက်စီး အမျိုးအစား ရွေးပါ'
      using errcode = 'P0001';
  end if;

  if p_qty is null or p_qty <= 0 then
    raise exception 'invalid_qty: ဗူး အရေအတွက် 0 ထက် ကြီးရပါမယ်'
      using errcode = 'P0001';
  end if;

  if char_length(v_reason) < 2 then
    raise exception 'reason_required: reason must be at least 2 characters'
      using errcode = 'P0001';
  end if;

  v_signed_qty := case when p_kind = 'factory_loss' then -p_qty else p_qty end;

  begin
    insert into public.fleet_events (
      kind, qty, agent_id, reason, event_date, client_request_id
    ) values (
      p_kind, v_signed_qty, null, v_reason, v_date, p_client_request_id
    )
    returning * into v_saved;
  exception when unique_violation then
    if p_client_request_id is not null then
      select * into v_existing
        from public.fleet_events
       where client_request_id = p_client_request_id;
      if v_existing.id is not null then
        return v_existing;
      end if;
    end if;
    raise;
  end;

  return v_saved;
end $$;

revoke all on function public.create_fleet_event(text, integer, text, date, uuid) from public, anon;
grant execute on function public.create_fleet_event(text, integer, text, date, uuid) to authenticated;

-- =========================================================================
-- 8. K-C (K15, Q3 = Option A): Atomic Owner-only delete_fleet_event(p_event_id, p_reason)
--    Explicitly enforces ALL delete guards under SECURITY DEFINER (since
--    current_user is table owner, not 'authenticated'), stamps change_reason,
--    and deletes in ONE transaction. Direct DELETE remains untouched for
--    SQL suite 26_bottle_stock.sql.
-- =========================================================================

create or replace function public.delete_fleet_event(
  p_event_id uuid,
  p_reason   text
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid      uuid := auth.uid();
  v_row      public.fleet_events%rowtype;
  v_ev_month date;
  v_reason   text := btrim(coalesce(p_reason, ''));
begin
  if v_uid is null or public.app_role() is distinct from 'owner' then
    raise exception 'delete_fleet_event: owner_only'
      using errcode = '42501';
  end if;

  select * into v_row
    from public.fleet_events
   where id = p_event_id
     for update;
  if v_row.id is null then
    raise exception 'fleet_event_not_found'
      using errcode = 'P0001';
  end if;

  if v_row.kind = 'opening' then
    raise exception 'opening_delete_blocked: cannot delete opening fleet event'
      using errcode = 'P0001';
  end if;

  if v_row.source_damage_charge_id is not null or v_row.kind = 'agent_damage_loss' then
    raise exception 'fleet_damage_cascade_only: delete the source damage charge to reverse this fleet event'
      using errcode = 'P0001';
  end if;

  if v_row.kind = 'closeout_missing' then
    raise exception 'fleet_closeout_immutable: closeout_missing events cannot be deleted'
      using errcode = 'P0001';
  end if;

  -- Same-day guard (SPEC Rule #4): ALL roles, Owner included.
  if (v_row.created_at at time zone 'Asia/Yangon')::date
     <> (now() at time zone 'Asia/Yangon')::date then
    raise exception 'same_day_only: records can only be edited or deleted on the day they were created'
      using errcode = 'P0001';
  end if;

  -- Month lock (SPEC Rule #6): ALL roles, Owner included.
  v_ev_month := date_trunc('month', v_row.event_date)::date;
  if exists (select 1 from public.month_locks where month = v_ev_month) then
    raise exception 'month_locked: % is locked', to_char(v_ev_month, 'YYYY-MM')
      using errcode = 'P0001';
  end if;

  if char_length(v_reason) < 2 then
    raise exception 'change_reason_required: change reason must be at least 2 characters'
      using errcode = 'P0001';
  end if;

  -- Stamp change_reason and delete in ONE transaction so audit_log's DELETE
  -- old_data captures the reason and fleet_events_after_delete reopens any
  -- linked count_writeoff / count_surplus bottle_counts row.
  update public.fleet_events
     set change_reason = v_reason
   where id = v_row.id;

  delete from public.fleet_events
   where id = v_row.id;
end $$;

revoke all on function public.delete_fleet_event(uuid, text) from public, anon;
grant execute on function public.delete_fleet_event(uuid, text) to authenticated;

-- =========================================================================
-- 9. K-D (K14, Q2 = Option A): Notify Owner/Managers on open bottle count discrepancy
-- =========================================================================

create or replace function public.notify_on_bottle_count_open() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_actor_name text;
  v_title      text;
  v_body       text;
  v_priority   text;
  v_recip      uuid;
  v_counted    integer := new.filled_count + new.empty_count;
begin
  if new.status <> 'open' or new.diff = 0 then
    return new;
  end if;

  v_actor_name := coalesce(public.profile_display_label(new.created_by), 'စီမံသူ');
  if new.diff < 0 then
    v_title := 'ဗူးရေတွက် ကွာဟချက် (လျော့နေ)';
    v_priority := 'high';
    v_body := v_actor_name || ' ရေတွက်မှုတွင် ' || to_char(new.diff, 'FM999,999,999')
      || ' ဗူး လျော့နေပါတယ် (စာရင်း ' || to_char(new.expected_at_factory, 'FM999,999,999')
      || ' · ရေတွက် ' || to_char(v_counted, 'FM999,999,999') || ')';
  else
    v_title := 'ဗူးရေတွက် ကွာဟချက် (ပိုနေ)';
    v_priority := 'normal';
    v_body := v_actor_name || ' ရေတွက်မှုတွင် +' || to_char(new.diff, 'FM999,999,999')
      || ' ဗူး ပိုနေပါတယ် (စာရင်း ' || to_char(new.expected_at_factory, 'FM999,999,999')
      || ' · ရေတွက် ' || to_char(v_counted, 'FM999,999,999') || ')';
  end if;

  for v_recip in
    select p.id
      from public.profiles p
     where p.active
       and p.role in ('owner', 'manager', 'co_owner')
       and p.id is distinct from new.created_by
  loop
    perform public.insert_notification(
      v_recip,
      'data_quality',
      v_title,
      v_body,
      '/inventory',
      v_priority,
      'bcount:' || new.id
    );
  end loop;

  return new;
end $$;

revoke all on function public.notify_on_bottle_count_open() from public, anon, authenticated;

drop trigger if exists bottle_counts_notify_open on public.bottle_counts;
create trigger bottle_counts_notify_open
  after insert on public.bottle_counts
  for each row execute function public.notify_on_bottle_count_open();
