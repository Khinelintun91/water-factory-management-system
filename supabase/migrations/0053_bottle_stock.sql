-- 0053_bottle_stock.sql — Bottle Stock system (Hybrid B+: Owner fleet ledger,
-- blind physical counts, canonical agent_held, damage-charge stock link,
-- Owner-only closeout with missing bottles, and damage-charge disputes).
--
-- Implements the closed 2026-11-29 spec:
--   A. fleet_events — Owner-only append-only ledger (signed qty per kind,
--      agent_id per kind, mandatory reason >= 2 chars, trigger-only guard for
--      internal kinds, same-day & month-lock guards, audit_log).
--   B. bottle_counts — OM blind physical counts (server-only counted_at,
--      server-computed expected_at_factory & generated diff, auto-supersede
--      previous open rows, audit_log, no client UPDATE/DELETE).
--   C. Canonical agent_held(p_agent uuid) — single source of truth replacing
--      raw daily_entries reductions across all SQL functions & UI pages.
--   D. bottle_stock_summary() — OM single-row summary (3-day staleness rule,
--      since-count entry flow, paused-agent warning list).
--   E. initialize_bottle_stock() — one-time Owner bootstrap RPC.
--   F. record_bottle_count() — OM blind physical count RPC.
--   G. resolve_bottle_count() — Owner resolution RPC (recount/writeoff/surplus)
--      plus atomic same-day undo trigger on fleet_events DELETE and opening
--      delete protection.
--   H. Damage link (0042 completion) — destroys_bottle on damage_items and
--      snapshotted onto agent_damage_charges, atomic fleet_events insert &
--      cascade delete, closed/archived/qty>held guards, item_id NOT NULL,
--      per-charge notification tag ('damage:' || new.id).
--   I. finalize_closeout() — Owner-only when missing_bottles > 0, writes
--      closeout_missing to fleet_events so fleet & with_agents both drop once.
--   J. inventory_totals() retained for compat while InventoryPage moves to
--      bottle_stock_summary(); inventory_movements left intact for later drop.
--   M. disputes_kind_check extended with 'damage'.

-- =========================================================================
-- Part M: Extend disputes_kind_check to allow 'damage'
-- =========================================================================

alter table public.disputes drop constraint if exists disputes_kind_check;
alter table public.disputes add constraint disputes_kind_check
  check (kind in ('entry', 'payment', 'damage'));

-- =========================================================================
-- Part H (schema): destroys_bottle on damage_items & agent_damage_charges,
-- and enforce agent_damage_charges.item_id NOT NULL
-- =========================================================================

alter table public.damage_items
  add column if not exists destroys_bottle boolean not null default false;

alter table public.agent_damage_charges
  add column if not exists destroys_bottle boolean not null default false;

alter table public.agent_damage_charges
  alter column item_id set not null;

-- =========================================================================
-- Part B (schema): bottle_counts — blind physical counts
-- =========================================================================

create table if not exists public.bottle_counts (
  id                  uuid primary key default gen_random_uuid(),
  counted_at          timestamptz not null default now(),
  filled_count        integer not null check (filled_count >= 0),
  empty_count         integer not null check (empty_count >= 0),
  expected_at_factory integer not null default 0,
  diff                integer generated always as ((filled_count + empty_count) - expected_at_factory) stored,
  status              text not null default 'open'
                      check (status in ('matched', 'open', 'resolved_recount', 'resolved_writeoff', 'superseded')),
  resolved_by         uuid references public.profiles (id),
  resolved_at         timestamptz,
  resolution_note     text,
  created_by          uuid references public.profiles (id),
  created_at          timestamptz not null default now()
);

create index if not exists bottle_counts_counted_at_idx
  on public.bottle_counts (counted_at desc, id desc);

alter table public.bottle_counts enable row level security;

drop policy if exists bottle_counts_select on public.bottle_counts;
create policy bottle_counts_select on public.bottle_counts
  for select to authenticated
  using (public.is_owner_manager());

drop policy if exists bottle_counts_insert on public.bottle_counts;
create policy bottle_counts_insert on public.bottle_counts
  for insert to authenticated
  with check (public.is_owner_manager());

-- No UPDATE or DELETE policies for clients: status changes happen strictly
-- via resolve_bottle_count() and system triggers.

-- =========================================================================
-- Part A (schema): fleet_events — Owner-only append-only fleet ledger
-- =========================================================================

create table if not exists public.fleet_events (
  id                      uuid primary key default gen_random_uuid(),
  kind                    text not null
                          check (kind in (
                            'opening',
                            'purchase',
                            'factory_loss',
                            'agent_damage_loss',
                            'agent_loss_waived',
                            'closeout_missing',
                            'count_writeoff',
                            'count_surplus'
                          )),
  qty                     integer not null,
  agent_id                uuid references public.agents (id),
  source_damage_charge_id uuid unique references public.agent_damage_charges (id) on delete cascade,
  source_count_id         uuid unique references public.bottle_counts (id),
  reason                  text not null check (char_length(btrim(reason)) >= 2),
  event_date              date not null default (now() at time zone 'Asia/Yangon')::date,
  created_by              uuid references public.profiles (id),
  created_at              timestamptz not null default now(),
  constraint fleet_events_qty_sign_check check (
    (kind in ('opening', 'purchase', 'count_surplus') and qty > 0)
    or
    (kind in ('factory_loss', 'agent_damage_loss', 'agent_loss_waived', 'closeout_missing', 'count_writeoff') and qty < 0)
  ),
  constraint fleet_events_agent_id_check check (
    (kind in ('agent_damage_loss', 'agent_loss_waived', 'closeout_missing') and agent_id is not null)
    or
    (kind in ('opening', 'purchase', 'factory_loss', 'count_writeoff', 'count_surplus') and agent_id is null)
  )
);

create unique index if not exists fleet_events_one_opening
  on public.fleet_events (kind)
  where kind = 'opening';

create index if not exists fleet_events_date_idx
  on public.fleet_events (event_date desc, created_at desc);

create index if not exists fleet_events_agent_idx
  on public.fleet_events (agent_id)
  where agent_id is not null;

alter table public.fleet_events enable row level security;

drop policy if exists fleet_events_select on public.fleet_events;
create policy fleet_events_select on public.fleet_events
  for select to authenticated
  using (public.is_owner_manager());

drop policy if exists fleet_events_insert on public.fleet_events;
create policy fleet_events_insert on public.fleet_events
  for insert to authenticated
  with check (public.app_role() = 'owner');

-- No UPDATE policy: append-only ledger.

drop policy if exists fleet_events_delete on public.fleet_events;
create policy fleet_events_delete on public.fleet_events
  for delete to authenticated
  using (public.app_role() = 'owner');

-- =========================================================================
-- Part C: Canonical agent_held(p_agent uuid)
--   Single source of truth for bottles currently held by an agent:
--     SUM(daily_entries.delivered_qty - returned_qty)
--     - SUM(agent_damage_charges.qty WHERE destroys_bottle)
--     - SUM(agent_settlements.returned_bottles + missing_bottles)
--     - SUM(-fleet_events.qty WHERE kind = 'agent_loss_waived')
--   STABLE, SECURITY INVOKER (not SECURITY DEFINER); granted to authenticated.
-- =========================================================================

create or replace function public.agent_held(p_agent uuid)
returns integer
language sql
stable
set search_path = public
as $$
  select (
    coalesce((
      select sum(e.delivered_qty - e.returned_qty)
      from public.daily_entries e
      where e.agent_id = p_agent
    ), 0)
    - coalesce((
      select sum(dc.qty)
      from public.agent_damage_charges dc
      where dc.agent_id = p_agent
        and dc.destroys_bottle
    ), 0)
    - coalesce((
      select sum(s.returned_bottles + s.missing_bottles)
      from public.agent_settlements s
      where s.agent_id = p_agent
    ), 0)
    - coalesce((
      select sum(-fe.qty)
      from public.fleet_events fe
      where fe.agent_id = p_agent
        and fe.kind = 'agent_loss_waived'
    ), 0)
  )::integer;
$$;

revoke all on function public.agent_held(uuid) from public, anon;
grant execute on function public.agent_held(uuid) to authenticated;

-- =========================================================================
-- Part A & G (triggers): fleet_events guards, attribution, same-day,
-- month-lock, atomic count-resolution undo, and audit_log
-- =========================================================================

-- SECURITY INVOKER so current_user distinguishes direct client writes
-- ('authenticated'/'anon') from trusted SECURITY DEFINER triggers/RPCs.
create or replace function public.fleet_events_before_insert() returns trigger
language plpgsql
set search_path = public
as $$
declare
  v_flag text := coalesce(current_setting('wf.fleet_internal_write', true), '');
  v_agent public.agents%rowtype;
begin
  if new.kind = 'agent_damage_loss' then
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

-- SECURITY INVOKER so FK ON DELETE CASCADE from agent_damage_charges (runs as
-- table owner) passes while direct client DELETE of linked rows is rejected.
create or replace function public.fleet_events_before_delete() returns trigger
language plpgsql
set search_path = public
as $$
begin
  if old.kind = 'opening'
     and exists (select 1 from public.fleet_events where id <> old.id) then
    raise exception 'opening_delete_blocked: cannot delete opening once other fleet events exist'
      using errcode = 'P0001';
  end if;

  if old.source_damage_charge_id is not null
     and current_user in ('authenticated', 'anon') then
    raise exception 'fleet_damage_cascade_only: delete the source damage charge to reverse this fleet event'
      using errcode = 'P0001';
  end if;

  if old.kind = 'closeout_missing'
     and current_user in ('authenticated', 'anon') then
    raise exception 'fleet_closeout_immutable: closeout_missing events cannot be deleted'
      using errcode = 'P0001';
  end if;

  return old;
end $$;

revoke all on function public.fleet_events_before_delete() from public, anon, authenticated;

-- Atomic undo: deleting a same-day count_writeoff or count_surplus reopens
-- its source bottle_counts row (resolved_* cleared).
create or replace function public.fleet_events_after_delete() returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if old.kind in ('count_writeoff', 'count_surplus')
     and old.source_count_id is not null then
    update public.bottle_counts
       set status = 'open',
           resolved_by = null,
           resolved_at = null,
           resolution_note = null
     where id = old.source_count_id
       and status = 'resolved_writeoff';
  end if;
  return old;
end $$;

revoke all on function public.fleet_events_after_delete() from public, anon, authenticated;

drop trigger if exists fleet_events_before_insert_trg on public.fleet_events;
create trigger fleet_events_before_insert_trg
  before insert on public.fleet_events
  for each row execute function public.fleet_events_before_insert();

drop trigger if exists fleet_events_attribution on public.fleet_events;
create trigger fleet_events_attribution
  before insert on public.fleet_events
  for each row execute function public.force_insert_attribution();

drop trigger if exists fleet_events_before_delete_trg on public.fleet_events;
create trigger fleet_events_before_delete_trg
  before delete on public.fleet_events
  for each row execute function public.fleet_events_before_delete();

drop trigger if exists fleet_events_same_day on public.fleet_events;
create trigger fleet_events_same_day
  before update or delete on public.fleet_events
  for each row execute function public.guard_same_day_edit();

drop trigger if exists fleet_events_month_lock on public.fleet_events;
create trigger fleet_events_month_lock
  before insert or update or delete on public.fleet_events
  for each row execute function public.guard_month_lock('event_date');

drop trigger if exists fleet_events_after_delete_trg on public.fleet_events;
create trigger fleet_events_after_delete_trg
  after delete on public.fleet_events
  for each row execute function public.fleet_events_after_delete();

drop trigger if exists fleet_events_audit on public.fleet_events;
create trigger fleet_events_audit
  after insert or update or delete on public.fleet_events
  for each row execute function public.audit_row_change();

-- =========================================================================
-- Part B (triggers): bottle_counts server-only timestamp, server-computed
-- expected_at_factory, status, auto-supersede previous open rows, audit
-- =========================================================================

create or replace function public.bottle_counts_before_insert() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_fleet       integer;
  v_with_agents integer;
  v_expected    integer;
begin
  -- Server-only timestamp: no client (not even owner) may backdate a count.
  new.counted_at := now();
  new.created_at := now();

  -- Compute expected_at_factory strictly server-side from live stock math.
  select coalesce(sum(qty), 0)::integer into v_fleet from public.fleet_events;
  select coalesce(sum(public.agent_held(a.id)), 0)::integer into v_with_agents from public.agents a;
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

  -- Guardrail: supersede any older open discrepancy so a shortage can never
  -- be written off twice from stale counts.
  update public.bottle_counts
     set status = 'superseded'
   where status = 'open';

  return new;
end $$;

revoke all on function public.bottle_counts_before_insert() from public, anon, authenticated;

drop trigger if exists bottle_counts_before_insert_trg on public.bottle_counts;
create trigger bottle_counts_before_insert_trg
  before insert on public.bottle_counts
  for each row execute function public.bottle_counts_before_insert();

drop trigger if exists bottle_counts_attribution on public.bottle_counts;
create trigger bottle_counts_attribution
  before insert on public.bottle_counts
  for each row execute function public.force_insert_attribution();

drop trigger if exists bottle_counts_audit on public.bottle_counts;
create trigger bottle_counts_audit
  after insert or update or delete on public.bottle_counts
  for each row execute function public.audit_row_change();

-- =========================================================================
-- Part H (triggers): damage_charge_snapshot(), atomic fleet_events link,
-- closed/archived/qty>held guards, and per-charge notification tag
-- =========================================================================

create or replace function public.damage_charge_snapshot() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_agent    public.agents%rowtype;
  v_name     text;
  v_price    bigint;
  v_active   boolean;
  v_destroys boolean;
  v_held     integer;
begin
  if new.item_id is null then
    raise exception 'damage_item_required: item_id cannot be null'
      using errcode = 'P0001';
  end if;

  select * into v_agent from public.agents where id = new.agent_id;
  if v_agent.id is null then
    raise exception 'agent_not_found' using errcode = 'P0001';
  end if;
  if v_agent.closed_at is not null then
    raise exception 'agent_closed: cannot record damage charge for a closed agent'
      using errcode = 'P0001';
  end if;
  if v_agent.archived_at is not null then
    raise exception 'agent_archived: cannot record damage charge for an archived agent'
      using errcode = 'P0001';
  end if;

  select name, unit_price, active, destroys_bottle
    into v_name, v_price, v_active, v_destroys
    from public.damage_items
   where id = new.item_id;
  if not found then
    raise exception 'damage_item_not_found' using errcode = 'P0001';
  end if;
  if not v_active then
    raise exception 'damage_item_inactive: this damage item is not active'
      using errcode = 'P0001';
  end if;

  new.item_name       := v_name;
  new.unit_price      := v_price;
  new.destroys_bottle := v_destroys;
  new.total           := new.qty::bigint * new.unit_price;

  if new.destroys_bottle then
    v_held := public.agent_held(new.agent_id);
    if new.qty > v_held then
      raise exception 'damage_qty_exceeds_held: qty % exceeds held bottles %',
        new.qty, v_held
        using errcode = 'P0001';
    end if;
  end if;

  return new;
end $$;

revoke all on function public.damage_charge_snapshot() from public, anon, authenticated;

create or replace function public.damage_charge_after_insert() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_reason text;
begin
  if new.destroys_bottle then
    v_reason := btrim(coalesce(new.item_name, ''));
    if char_length(v_reason) < 2 then
      v_reason := 'ဗူးပျက်စီး (' || v_reason || ')';
    end if;
    if nullif(btrim(coalesce(new.note, '')), '') is not null then
      v_reason := v_reason || ' — ' || btrim(new.note);
    end if;

    perform set_config('wf.fleet_internal_write', 'damage_charge', true);
    insert into public.fleet_events (
      kind, qty, agent_id, source_damage_charge_id, reason, event_date
    ) values (
      'agent_damage_loss', -new.qty, new.agent_id, new.id, v_reason, new.charge_date
    );
    perform set_config('wf.fleet_internal_write', '', true);
  end if;

  return new;
end $$;

revoke all on function public.damage_charge_after_insert() from public, anon, authenticated;

drop trigger if exists damage_charges_fleet_link on public.agent_damage_charges;
create trigger damage_charges_fleet_link
  after insert on public.agent_damage_charges
  for each row execute function public.damage_charge_after_insert();

create or replace function public.damage_charge_before_delete() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_agent public.agents%rowtype;
begin
  select * into v_agent from public.agents where id = old.agent_id;
  if v_agent.id is not null and (v_agent.closed_at is not null or v_agent.archived_at is not null) then
    raise exception 'agent_closed: cannot delete damage charge for a closed agent'
      using errcode = 'P0001';
  end if;
  return old;
end $$;

revoke all on function public.damage_charge_before_delete() from public, anon, authenticated;

drop trigger if exists damage_charges_before_delete_trg on public.agent_damage_charges;
create trigger damage_charges_before_delete_trg
  before delete on public.agent_damage_charges
  for each row execute function public.damage_charge_before_delete();

-- Fix notification tag collision (0042:130): per-charge unique tag so two
-- charges for the same agent on the same day both notify.
create or replace function public.notify_on_damage_charge() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_agent_user uuid;
begin
  select id into v_agent_user from public.profiles
   where agent_id = new.agent_id and active and id is distinct from new.created_by
   limit 1;
  if v_agent_user is not null then
    perform public.insert_notification(
      v_agent_user, 'receipt', 'ပျက်စီးမှု စရိတ် မှတ်တမ်း',
      'ပျက်စီးမှု စရိတ် ' || to_char(new.total, 'FM999,999,999')
        || ' ကျပ် မှတ်တမ်းတင်ထားပါတယ် — ' || new.item_name || ' × ' || new.qty,
      '/my', 'normal', 'damage:' || new.id);
  end if;
  return new;
end $$;

revoke all on function public.notify_on_damage_charge() from public, anon, authenticated;

-- =========================================================================
-- Part D, E, F, G: Bottle Stock RPCs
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
  v_init         boolean;
  v_fleet        integer;
  v_with_agents  integer;
  v_last         public.bottle_counts%rowtype;
  v_has_last     boolean := false;
  v_open         public.bottle_counts%rowtype;
  v_has_open     boolean := false;
  v_since_del    integer := 0;
  v_since_ret    integer := 0;
  v_paused       jsonb;
begin
  if not public.is_owner_manager() then
    raise exception 'bottle_stock_summary: not allowed'
      using errcode = '42501';
  end if;

  select exists (select 1 from public.fleet_events where kind = 'opening') into v_init;
  select coalesce(sum(fe.qty), 0)::integer into v_fleet from public.fleet_events fe;
  select coalesce(sum(public.agent_held(a.id)), 0)::integer into v_with_agents from public.agents a;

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

  select coalesce(
           jsonb_agg(
             jsonb_build_object('id', p.id, 'name', p.name, 'held', p.held)
             order by p.held desc, p.name
           ),
           '[]'::jsonb
         )
    into v_paused
    from (
      select a.id, a.name, public.agent_held(a.id) as held
        from public.agents a
       where not a.active
         and a.closed_at is null
         and public.agent_held(a.id) > 0
    ) p;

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
  if public.app_role() <> 'owner' then
    raise exception 'initialize_bottle_stock: owner_only'
      using errcode = '42501';
  end if;

  if p_filled is null or p_filled < 0 or p_empty is null or p_empty < 0 then
    raise exception 'invalid_count: filled and empty counts must be >= 0'
      using errcode = 'P0001';
  end if;

  if exists (select 1 from public.fleet_events where kind = 'opening') then
    raise exception 'already_initialized: bottle stock opening already exists'
      using errcode = 'P0001';
  end if;

  select coalesce(sum(public.agent_held(a.id)), 0)::integer into v_a0 from public.agents a;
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

create or replace function public.record_bottle_count(
  p_filled integer,
  p_empty  integer
)
returns public.bottle_counts
language plpgsql
security definer
set search_path = public
as $$
declare
  v_row public.bottle_counts%rowtype;
begin
  if not public.is_owner_manager() then
    raise exception 'record_bottle_count: owner_manager_only'
      using errcode = '42501';
  end if;

  if p_filled is null or p_filled < 0 or p_empty is null or p_empty < 0 then
    raise exception 'invalid_count: filled and empty counts must be >= 0'
      using errcode = 'P0001';
  end if;

  if not exists (select 1 from public.fleet_events where kind = 'opening') then
    raise exception 'stock_not_initialized: initialize bottle stock first'
      using errcode = 'P0001';
  end if;

  insert into public.bottle_counts (filled_count, empty_count)
  values (p_filled, p_empty)
  returning * into v_row;

  return v_row;
end $$;

revoke all on function public.record_bottle_count(integer, integer) from public, anon;
grant execute on function public.record_bottle_count(integer, integer) to authenticated;

create or replace function public.resolve_bottle_count(
  p_count_id uuid,
  p_mode     text,
  p_reason   text default null
)
returns public.bottle_counts
language plpgsql
security definer
set search_path = public
as $$
declare
  v_cnt    public.bottle_counts%rowtype;
  v_reason text := nullif(btrim(coalesce(p_reason, '')), '');
begin
  if public.app_role() <> 'owner' then
    raise exception 'resolve_bottle_count: owner_only'
      using errcode = '42501';
  end if;

  select * into v_cnt
    from public.bottle_counts
   where id = p_count_id
     for update;
  if not found then
    raise exception 'count_not_found' using errcode = 'P0001';
  end if;

  if p_mode = 'recount' then
    if v_cnt.status not in ('open', 'superseded') then
      raise exception 'count_not_resolvable: count is already resolved'
        using errcode = 'P0001';
    end if;
    if not exists (
      select 1 from public.bottle_counts newer
       where newer.id <> v_cnt.id
         and newer.counted_at >= v_cnt.counted_at
         and (newer.diff = 0 or newer.status = 'matched')
    ) then
      raise exception 'recount_not_matched: a newer matched count is required'
        using errcode = 'P0001';
    end if;

    update public.bottle_counts
       set status = 'resolved_recount',
           resolved_by = auth.uid(),
           resolved_at = now(),
           resolution_note = v_reason
     where id = p_count_id
     returning * into v_cnt;

    return v_cnt;
  end if;

  if p_mode = 'writeoff' then
    if v_cnt.status <> 'open' then
      raise exception 'count_not_open: only an open count can be written off'
        using errcode = 'P0001';
    end if;
    if v_cnt.diff >= 0 then
      raise exception 'count_diff_not_negative: writeoff requires diff < 0'
        using errcode = 'P0001';
    end if;
    if v_reason is null or char_length(v_reason) < 2 then
      raise exception 'reason_required: reason must be at least 2 characters'
        using errcode = 'P0001';
    end if;

    perform set_config('wf.fleet_internal_write', 'resolve_bottle_count', true);
    insert into public.fleet_events (kind, qty, agent_id, source_count_id, reason, event_date)
    values ('count_writeoff', v_cnt.diff, null, p_count_id, v_reason, (now() at time zone 'Asia/Yangon')::date);
    perform set_config('wf.fleet_internal_write', '', true);

    update public.bottle_counts
       set status = 'resolved_writeoff',
           resolved_by = auth.uid(),
           resolved_at = now(),
           resolution_note = v_reason
     where id = p_count_id
     returning * into v_cnt;

    return v_cnt;
  end if;

  if p_mode = 'surplus' then
    if v_cnt.status <> 'open' then
      raise exception 'count_not_open: only an open count can be resolved as surplus'
        using errcode = 'P0001';
    end if;
    if v_cnt.diff <= 0 then
      raise exception 'count_diff_not_positive: surplus requires diff > 0'
        using errcode = 'P0001';
    end if;
    if v_reason is null or char_length(v_reason) < 2 then
      raise exception 'reason_required: reason must be at least 2 characters'
        using errcode = 'P0001';
    end if;

    perform set_config('wf.fleet_internal_write', 'resolve_bottle_count', true);
    insert into public.fleet_events (kind, qty, agent_id, source_count_id, reason, event_date)
    values ('count_surplus', v_cnt.diff, null, p_count_id, v_reason, (now() at time zone 'Asia/Yangon')::date);
    perform set_config('wf.fleet_internal_write', '', true);

    update public.bottle_counts
       set status = 'resolved_writeoff',
           resolved_by = auth.uid(),
           resolved_at = now(),
           resolution_note = v_reason
     where id = p_count_id
     returning * into v_cnt;

    return v_cnt;
  end if;

  raise exception 'invalid_resolve_mode: expected recount, writeoff, or surplus'
    using errcode = 'P0001';
end $$;

revoke all on function public.resolve_bottle_count(uuid, text, text) from public, anon;
grant execute on function public.resolve_bottle_count(uuid, text, text) to authenticated;

-- =========================================================================
-- Part C & I & J: Replace ALL duplicate agent_held computations across DB
--   1. agent_held_totals() (replaces 0021)
--   2. agent_detail_stats(uuid) (replaces 0051)
--   3. inventory_totals() (replaces 0051; kept for compat, uses canonical held)
--   4. entries_before_write() (replaces 0052)
--   5. finalize_closeout() (replaces 0031; Owner-only missing > 0 + fleet row)
--   6. run_data_quality_alerts() (replaces 0050; canonical negative-held check)
--   7. data_quality_scan() (replaces 0039; canonical held in sec 6b)
-- =========================================================================

-- 1) agent_held_totals()
create or replace function public.agent_held_totals()
returns table(agent_id uuid, held bigint)
language plpgsql
stable
security definer
set search_path = public
as $$
begin
  if not public.is_staff_plus() then
    raise exception 'forbidden';
  end if;
  return query
  select a.id, public.agent_held(a.id)::bigint
  from public.agents a;
end $$;

revoke all on function public.agent_held_totals() from public, anon;
grant execute on function public.agent_held_totals() to authenticated;

-- 2) agent_detail_stats(uuid)
create or replace function public.agent_detail_stats(p_agent uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
begin
  if not (
    public.is_owner_manager()
    or (p_agent is not null and p_agent is not distinct from public.app_agent_id())
  ) then
    raise exception 'agent_detail_stats: not allowed'
      using errcode = '42501';
  end if;

  return jsonb_build_object(
    'held', public.agent_held(p_agent)
  ) || (
    select jsonb_build_object(
      'sales', coalesce(sum(amount), 0),
      'collectedEntries', coalesce(sum(amount_collected), 0)
    )
    from public.daily_entries
    where agent_id = p_agent
  ) || (
    select jsonb_build_object(
      'paymentsTotal', coalesce(sum(amount), 0)
    )
    from public.agent_payments
    where agent_id = p_agent
  ) || (
    select jsonb_build_object(
      'depBottles', coalesce(sum(bottles), 0),
      'depAmount', coalesce(sum(amount), 0)
    )
    from public.agent_deposits
    where agent_id = p_agent
  );
end;
$$;

revoke all on function public.agent_detail_stats(uuid) from public, anon;
grant execute on function public.agent_detail_stats(uuid) to authenticated;

-- 3) inventory_totals() — retained for backward compatibility; InventoryPage
--    now uses bottle_stock_summary().
create or replace function public.inventory_totals()
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
begin
  if not public.is_owner_manager() then
    raise exception 'inventory_totals: not allowed'
      using errcode = '42501';
  end if;

  return (
    select jsonb_build_object(
      'produced', coalesce(sum(bottles) filter (where kind = 'produce'), 0),
      'purchased', coalesce(sum(bottles) filter (where kind = 'purchase'), 0),
      'damaged', coalesce(sum(bottles) filter (where kind = 'damage'), 0),
      'adjustments', coalesce(sum(bottles) filter (where kind = 'adjust'), 0)
    )
    from public.inventory_movements
  ) || (
    select jsonb_build_object(
      'outQty', coalesce(sum(delivered_qty), 0),
      'inQty', coalesce(sum(returned_qty), 0)
    )
    from public.daily_entries
    where agent_id is not null
  ) || jsonb_build_object(
    'withAgents', coalesce((select sum(public.agent_held(a.id)) from public.agents a), 0)
  );
end;
$$;

revoke all on function public.inventory_totals() from public, anon;
grant execute on function public.inventory_totals() to authenticated;

-- 4) entries_before_write() — preserves all 0049/0051/0052 rules and replaces
--    the deposit-cap held sum with canonical agent_held(new.agent_id).
create or replace function public.entries_before_write() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_agent       agents%rowtype;
  v_held        integer;
  v_dep_bottles integer;
  v_due         bigint;
  v_old_due     bigint := 0;
begin
  -- Row invariant (0049): a visit must record either delivered bottles or
  -- returned empties (both zero is invalid).
  if coalesce(new.delivered_qty, 0) <= 0 and coalesce(new.returned_qty, 0) <= 0 then
    raise exception 'invalid_entry_qty: delivered_qty or returned_qty must be positive'
      using errcode = 'P0001';
  end if;

  -- UPDATE immutability guards (0049 entry type + 0051 money/date columns).
  if tg_op = 'UPDATE' then
    if old.delivered_qty = 0 and new.delivered_qty > 0 then
      raise exception 'entry_type_immutable: bottle-only entry cannot be changed to a delivery'
        using errcode = 'P0001';
    end if;
    if old.delivered_qty > 0 and new.delivered_qty = 0 then
      raise exception 'entry_type_immutable: delivery entry cannot be changed to bottle-only'
        using errcode = 'P0001';
    end if;
    if new.unit_price is distinct from old.unit_price then
      raise exception 'unit_price_immutable: unit_price cannot be changed on update'
        using errcode = 'P0001';
    end if;
    if new.entry_date is distinct from old.entry_date then
      raise exception 'entry_date_immutable: entry_date cannot be changed on update'
        using errcode = 'P0001';
    end if;
    if new.created_at is distinct from old.created_at then
      raise exception 'created_at_immutable: created_at cannot be changed on update'
        using errcode = 'P0001';
    end if;
  end if;

  -- Bottle-only rows must never carry money.
  if new.delivered_qty = 0 then
    new.amount := 0;
    if coalesce(new.amount_collected, 0) <> 0 then
      raise exception 'bottle_only_no_cash: bottle-only entries cannot carry cash'
        using errcode = 'P0001';
    end if;
  end if;

  -- Item 3 (0051 M6): new entries must always reference an agent.
  if new.agent_id is null then
    if tg_op = 'INSERT' then
      raise exception 'agent_required: agent_id cannot be null on insert'
        using errcode = 'P0001';
    end if;
    new.amount := new.delivered_qty::bigint * new.unit_price;
    return new;
  end if;

  select * into v_agent from agents where id = new.agent_id;
  if v_agent.id is null then
    raise exception 'agent_not_found';
  end if;
  if v_agent.closed_at is not null then
    raise exception 'agent_closed: this agent has been closed out';
  end if;
  if tg_op = 'INSERT' and not v_agent.active then
    raise exception 'agent_inactive: cannot record entry for an inactive agent'
      using errcode = 'P0001';
  end if;

  if tg_op = 'INSERT' then
    new.unit_price := v_agent.default_unit_price;
  end if;
  new.amount := new.delivered_qty::bigint * new.unit_price;

  -- Bottle-only returns only decrease held bottles and add zero debt, so
  -- deposit_limit and credit_limit apply strictly to delivery rows.
  if new.delivered_qty > 0 then
    v_held := public.agent_held(new.agent_id);
    if tg_op = 'UPDATE' then
      v_held := v_held - (old.delivered_qty - old.returned_qty);
    end if;
    v_held := v_held + (new.delivered_qty - new.returned_qty);

    if v_agent.deposit_per_bottle > 0 then
      select coalesce(sum(bottles), 0) into v_dep_bottles
        from agent_deposits where agent_id = new.agent_id;
      if v_held > v_dep_bottles then
        raise exception 'deposit_limit: exceeds deposit bottles by % — top-up % MMK needed',
          v_held - v_dep_bottles,
          (v_held - v_dep_bottles) * v_agent.deposit_per_bottle;
      end if;
    end if;

    -- Item 10 (0052 M9): use not is_owner_manager() so dual-role agent+staff
    -- accounts cannot bypass credit_limit (matches 0051 payment guards).
    if auth.uid() is not null and not is_owner_manager() and v_agent.credit_limit > 0 then
      v_due := new.delivered_qty::bigint * new.unit_price - new.amount_collected;
      if tg_op = 'UPDATE' then
        v_old_due := old.delivered_qty::bigint * old.unit_price - old.amount_collected;
      end if;
      if agent_outstanding(new.agent_id) - v_old_due + v_due > v_agent.credit_limit then
        raise exception 'credit_limit: agent debt would exceed the credit limit';
      end if;
    end if;
  end if;

  return new;
end $$;

revoke all on function public.entries_before_write() from public, anon, authenticated;

-- 5) finalize_closeout() — canonical agent_held(), Owner-only when
--    missing_bottles > 0, and inserts fleet_events(kind='closeout_missing').
create or replace function public.finalize_closeout(
  p_agent uuid, p_returned integer, p_current_price integer, p_note text
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_agent        agents%rowtype;
  v_held         integer;
  v_dep_btls     integer;
  v_dep_amt      bigint;
  v_avg          numeric;
  v_missing      integer;
  v_missing_dep  integer;
  v_returned_dep integer;
  v_orig_ret     numeric;
  v_curr_ret     numeric;
  v_rose         boolean;
  v_refund       bigint;
  v_diff         bigint;
  v_kind         text;
  v_forfeit      bigint;
  v_net          numeric;
  v_row          agent_settlements%rowtype;
  v_cat_id       uuid;
  v_today        date := (now() at time zone 'Asia/Yangon')::date;
begin
  if not is_owner_manager() then
    raise exception 'forbidden: owner/manager only';
  end if;
  select * into v_agent from agents where id = p_agent;
  if v_agent.id is null then raise exception 'agent_not_found'; end if;
  if v_agent.closed_at is not null
     or exists (select 1 from agent_settlements where agent_id = p_agent) then
    raise exception 'already_closed: စာရင်းပိတ်ပြီးသားပါ';
  end if;

  v_held := public.agent_held(p_agent);
  select coalesce(sum(bottles), 0), coalesce(sum(amount), 0)
    into v_dep_btls, v_dep_amt
    from agent_deposits where agent_id = p_agent;

  if p_returned is null or p_returned < 0 or p_returned > v_held then
    raise exception 'bad_returned: ပြန်အပ်ဘူး အရေအတွက် မမှန်ပါ';
  end if;
  if agent_outstanding(p_agent) > 0 then
    raise exception 'receivable_open: ရရန်ကျန်ငွေ မရှင်းရသေးပါ';
  end if;
  if p_current_price is null or p_current_price <= 0 then
    raise exception 'bad_price: ယနေ့ ပေါက်ဈေး ထည့်ပါ';
  end if;

  -- Settlement math — identical to the old app's settlement.ts.
  v_missing := greatest(v_held - p_returned, 0);

  -- Owner decision (0053): closing with missing bottles permanently reduces
  -- the factory fleet and is therefore Owner-only.
  if v_missing > 0 and app_role() <> 'owner' then
    raise exception 'closeout_missing_owner_only: ပျောက်ဗူးရှိသော စာရင်းပိတ်ခြင်းကို ပိုင်ရှင်သာ လုပ်ဆောင်နိုင်ပါသည်'
      using errcode = 'P0001';
  end if;

  v_avg          := case when v_dep_btls > 0 then v_dep_amt::numeric / v_dep_btls else 0 end;
  v_missing_dep  := least(v_missing, v_dep_btls);
  v_returned_dep := greatest(v_dep_btls - v_missing_dep, 0);
  v_orig_ret     := v_avg * v_returned_dep;
  v_curr_ret     := p_current_price::numeric * v_returned_dep;
  v_rose         := v_curr_ret > v_orig_ret;
  v_refund       := round(case when v_rose then v_curr_ret else v_orig_ret end)::bigint;
  v_diff         := round(abs(v_curr_ret - v_orig_ret))::bigint;
  v_kind         := case when v_diff = 0 then 'none'
                         when v_rose then 'extra_pay' else 'price_drop' end;
  v_forfeit      := v_missing::bigint * p_current_price;
  v_net          := v_refund + v_avg * v_missing_dep - v_forfeit;

  insert into agent_settlements (
    agent_id, settle_date, held_bottles, returned_bottles, missing_bottles,
    current_price, deposit_original, refund_amount, price_diff, price_diff_kind,
    forfeiture_income, net_refund, agent_owes, note, created_by
  ) values (
    p_agent, v_today, v_held, p_returned, v_missing,
    p_current_price, v_dep_amt, v_refund, v_diff, v_kind,
    v_forfeit, greatest(round(v_net), 0)::bigint, greatest(round(-v_net), 0)::bigint,
    p_note, auth.uid()
  ) returning * into v_row;

  if v_missing > 0 then
    perform set_config('wf.fleet_internal_write', 'finalize_closeout', true);
    insert into public.fleet_events (kind, qty, agent_id, reason, event_date)
    values ('closeout_missing', -v_missing, p_agent, 'လုပ်ငန်းပိတ် ပျောက်ဗူး', v_today);
    perform set_config('wf.fleet_internal_write', '', true);
  end if;

  if v_diff > 0 then
    select id into v_cat_id from expense_categories where name = 'ဗူးအပေါင် ဈေးကွာ';
    insert into expenses (expense_date, category_id, title, amount, notes, created_by)
    values (
      v_today, v_cat_id,
      v_agent.name || ' — ' || case when v_kind = 'extra_pay'
                                    then 'ဈေးတက်၍ အပိုပြန်ပေး'
                                    else 'ဈေးကျ၍ မူလအပေါင်အပြည့်ပြန်အမ်း' end,
      v_diff,
      'Agent close-out price difference',
      auth.uid()
    );
  end if;

  perform set_config('wf.agent_close_write', 'finalize_closeout', true);
  update agents
    set closed_at = now(), closed_by = auth.uid(), active = false
    where id = p_agent;
  perform set_config('wf.agent_close_write', '', true);

  return to_jsonb(v_row);
end $$;

revoke all on function public.finalize_closeout(uuid, integer, integer, text) from public, anon;
grant execute on function public.finalize_closeout(uuid, integer, integer, text) to authenticated;

-- 6) run_data_quality_alerts() — negative held check uses canonical agent_held()
create or replace function public.run_data_quality_alerts() returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_today          date := (now() at time zone 'Asia/Yangon')::date;
  v_keys           text[] := '{}';
  v_texts          text[] := '{}';
  v_classes        text[] := '{}';
  v_new_keys       text[] := '{}';
  v_new_texts      text[] := '{}';
  v_new_classes    text[] := '{}';
  v_anom_keys      text[] := '{}';
  v_anom_bodies    text[] := '{}';
  v_sd_keys        text[] := '{}';
  v_sd_tags        text[] := '{}';
  v_sd_bodies      text[] := '{}';
  v_all_keys       text[] := '{}';
  v_last_backup    text;
  v_n              int;
  v_body           text;
  v_recip          uuid;
  i                int;
begin
  -- Existing aggregate checks (0012 / 0015 / 0017).
  select value #>> '{}' into v_last_backup
    from app_settings where key = 'last_backup_at';
  if v_last_backup is null
     or v_last_backup::timestamptz < now() - interval '7 days' then
    v_keys := array_append(v_keys, 'backup_stale');
    v_texts := array_append(v_texts, 'Backup နောက်ကျနေပါသည် (နောက်ဆုံး backup: '
      || coalesce(v_last_backup, 'မရှိသေး') || ')');
    v_classes := array_append(v_classes, 'general');
  end if;

  select count(*) into v_n from disputes
    where status = 'open' and created_at < now() - interval '7 days';
  if v_n > 0 then
    v_keys := array_append(v_keys, 'disputes_open_old');
    v_texts := array_append(v_texts, 'ရက် ၇ ရက်ကျော် ဖွင့်ထားဆဲ အငြင်းပွားမှု ' || v_n || ' ခု ရှိပါသည်');
    v_classes := array_append(v_classes, 'general');
  end if;

  select count(*) into v_n from daily_entries
    where unit_price is not null and amount <> delivered_qty * unit_price;
  if v_n > 0 then
    v_keys := array_append(v_keys, 'amount_mismatch');
    v_texts := array_append(v_texts, 'ပမာဏ မကိုက်ညီသော ရေပို့စာရင်း ' || v_n || ' ခု ရှိပါသည်');
    v_classes := array_append(v_classes, 'general');
  end if;

  -- Collection anomalies (per collector, yesterday + today, Yangon — 0017).
  select coalesce(array_agg(k order by k), '{}'),
         coalesce(array_agg(b order by k), '{}')
    into v_anom_keys, v_anom_bodies
    from (
      select 'collection_anomaly:' || e.collector || ':' || e.d as k,
             case when e.flag = 'a'
                  then e.who || ' သည် ပုံမှန်ထက် ၃ ဆပိုများသော ငွေကို ကောက်ခံခဲ့သည်'
                  else e.who || ' ကောက်ခံသောငွေသည် ယမန်နေ့၏ '
                       || round(e.day_total * 100.0 / e.prev_total)::int
                       || '% ရှိသည်'
             end as b
        from (
          select t.collector, t.d, t.day_total,
                 coalesce((select sum(p2.amount) / 7.0 from agent_payments p2
                            where p2.created_by = t.collector
                              and p2.payment_date >= t.d - 7
                              and p2.payment_date <  t.d), 0) as avg7,
                 coalesce((select sum(p3.amount) from agent_payments p3
                            where p3.created_by = t.collector
                              and p3.payment_date = t.d - 1), 0) as prev_total,
                 coalesce(nullif(pr.display_name, ''), pr.username) as who,
                 case
                   when t.day_total >= 100000
                        and t.day_total >= 3 * coalesce(
                              (select sum(p2.amount) / 7.0 from agent_payments p2
                                where p2.created_by = t.collector
                                  and p2.payment_date >= t.d - 7
                                  and p2.payment_date <  t.d), 0)
                     then 'a'
                   when t.day_total >= 100000
                        and coalesce((select sum(p3.amount) from agent_payments p3
                                       where p3.created_by = t.collector
                                         and p3.payment_date = t.d - 1), 0) > 0
                        and t.day_total >= 1.5 * (select sum(p3.amount) from agent_payments p3
                                                    where p3.created_by = t.collector
                                                      and p3.payment_date = t.d - 1)
                     then 'b'
                 end as flag
            from (
              select p.created_by as collector, p.payment_date as d,
                     sum(p.amount) as day_total
                from agent_payments p
               where p.created_by is not null
                 and p.payment_date in (v_today, v_today - 1)
               group by p.created_by, p.payment_date
            ) t
            join profiles pr on pr.id = t.collector
        ) e
       where e.flag is not null
    ) s;

  -- Same-day anomaly checks (0050 + canonical agent_held in 0053):
  select coalesce(array_agg(k order by k), '{}'),
         coalesce(array_agg(tg order by k), '{}'),
         coalesce(array_agg(b order by k), '{}')
    into v_sd_keys, v_sd_tags, v_sd_bodies
    from (
      -- (a) Duplicate entries within 15 minutes (today / yesterday)
      select 'dup_entry:' || d.id as k,
             'dqdup-' || d.id as tg,
             'ထပ်တူမှတ်တမ်း သံသယ — ' || d.aname
               || ' (' || d.entry_date::text
               || ' · ပို့ ' || d.delivered_qty || ' ဗူး'
               || ' · ပြန် ' || d.returned_qty || ' ဗူး'
               || ' · ' || to_char(d.amount_collected, 'FM999,999,999,999') || ' ကျပ်)' as b
        from (
          select distinct on (e2.id)
                 e2.id,
                 e2.entry_date,
                 e2.delivered_qty,
                 e2.returned_qty,
                 e2.amount_collected,
                 coalesce(e2.agent_name, a.name, '—') as aname
            from daily_entries e2
            join daily_entries e1
              on e1.agent_id = e2.agent_id
             and e1.delivered_qty = e2.delivered_qty
             and e1.returned_qty = e2.returned_qty
             and e1.amount_collected = e2.amount_collected
             and (e1.created_at < e2.created_at
                  or (e1.created_at = e2.created_at and e1.id < e2.id))
             and e2.created_at - e1.created_at <= interval '15 minutes'
            left join agents a on a.id = e2.agent_id
           where e2.agent_id is not null
             and e2.entry_date in (v_today, v_today - 1)
           order by e2.id, e1.created_at desc
        ) d

      union all

      -- (b) Negative held bottles for agents with entries today / yesterday
      select 'neg_held:' || nh.agent_id || ':' || nh.last_date as k,
             'dqheld-' || nh.agent_id || '-' || nh.last_date as tg,
             'ကိုင်ထားဗူး အနုတ်ဖြစ်နေသည် — ' || nh.aname
               || ' (လက်ကျန် ' || nh.held || ' ဗူး)' as b
        from (
          select e.agent_id,
                 coalesce(a.name, max(e.agent_name), '—') as aname,
                 public.agent_held(e.agent_id)::bigint as held,
                 max(e.entry_date) as last_date
            from daily_entries e
            left join agents a on a.id = e.agent_id
           where e.agent_id is not null
           group by e.agent_id, a.name
          having public.agent_held(e.agent_id) < 0
             and max(e.entry_date) in (v_today, v_today - 1)
        ) nh

      union all

      -- (c) Extreme delivered quantity (> 2000 bottles, today / yesterday)
      select 'high_qty:' || e.id as k,
             'dqqty-' || e.id as tg,
             'ပို့သည့်ဗူး အလွန်များနေသည် — ' || coalesce(e.agent_name, a.name, '—')
               || ' (' || e.entry_date::text || ' · '
               || to_char(e.delivered_qty::bigint, 'FM999,999,999') || ' ဗူး)' as b
        from daily_entries e
        left join agents a on a.id = e.agent_id
       where e.delivered_qty > 2000
         and e.entry_date in (v_today, v_today - 1)
    ) sd;

  v_all_keys := v_keys || v_anom_keys || v_sd_keys;

  delete from dq_seen where not (issue_key = any (v_all_keys));

  for i in 1 .. coalesce(array_length(v_anom_keys, 1), 0) loop
    if exists (select 1 from dq_seen where issue_key = v_anom_keys[i]) then
      continue;
    end if;
    insert into dq_seen (issue_key) values (v_anom_keys[i])
    on conflict (issue_key) do nothing;
    for v_recip in select om_recipients(null) loop
      if exists (select 1 from notify_prefs
                  where user_id = v_recip and alert_collection = false) then
        continue;
      end if;
      if exists (select 1 from notifications
                  where user_id = v_recip
                    and tag = 'dqcoll-'
                      || split_part(v_anom_keys[i], ':', 2) || '-'
                      || split_part(v_anom_keys[i], ':', 3)) then
        continue;
      end if;
      perform insert_notification(v_recip, 'data_quality',
        'Data စစ်ဆေးမှု သတိပေးချက်', v_anom_bodies[i], '/data-quality', 'high',
        'dqcoll-' || split_part(v_anom_keys[i], ':', 2) || '-'
          || split_part(v_anom_keys[i], ':', 3));
    end loop;
  end loop;

  for i in 1 .. coalesce(array_length(v_sd_keys, 1), 0) loop
    if exists (select 1 from dq_seen where issue_key = v_sd_keys[i]) then
      continue;
    end if;
    insert into dq_seen (issue_key) values (v_sd_keys[i])
    on conflict (issue_key) do nothing;
    for v_recip in select om_recipients(null) loop
      if exists (select 1 from notifications
                  where user_id = v_recip and tag = v_sd_tags[i]) then
        continue;
      end if;
      perform insert_notification(v_recip, 'data_quality',
        'Data စစ်ဆေးမှု သတိပေးချက်', v_sd_bodies[i], '/data-quality', 'high',
        v_sd_tags[i]);
    end loop;
  end loop;

  for i in 1 .. coalesce(array_length(v_keys, 1), 0) loop
    if not exists (select 1 from dq_seen where issue_key = v_keys[i]) then
      v_new_keys := array_append(v_new_keys, v_keys[i]);
      v_new_texts := array_append(v_new_texts, v_texts[i]);
      v_new_classes := array_append(v_new_classes, v_classes[i]);
    end if;
  end loop;

  if array_length(v_new_keys, 1) is null then
    return;
  end if;

  insert into dq_seen (issue_key)
  select unnest(v_new_keys)
  on conflict (issue_key) do nothing;

  for v_recip in select om_recipients(null) loop
    if exists (select 1 from notifications
               where user_id = v_recip and tag = 'dq-' || v_today) then
      continue;
    end if;
    v_body := null;
    for i in 1 .. coalesce(array_length(v_new_keys, 1), 0) loop
      if v_new_classes[i] = 'old_debt'
         and exists (select 1 from notify_prefs
                      where user_id = v_recip and alert_old_debt = false) then
        continue;
      end if;
      v_body := concat_ws(' ', v_body, v_new_texts[i]);
    end loop;
    if v_body is null then
      continue;
    end if;
    perform insert_notification(v_recip, 'data_quality',
      'Data စစ်ဆေးမှု သတိပေးချက်', v_body, '/data-quality', 'high',
      'dq-' || v_today);
  end loop;
end $$;

revoke all on function public.run_data_quality_alerts() from public, anon, authenticated;

-- 7) data_quality_scan() — replaces 0039 so section 6b (bottles held beyond
--    deposit coverage) uses canonical agent_held(a.id) and does not false-alarm
--    after destroyed bottles are charged/replaced or agents are closed out.
create or replace function public.data_quality_scan() returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_today   date := (now() at time zone 'Asia/Yangon')::date;
  v_bk_json jsonb;
  v_bk      text := null;
  v_result  jsonb;
begin
  if not is_owner_manager() then
    raise exception 'data_quality_scan: owner/manager only'
      using errcode = '42501';
  end if;

  select value into v_bk_json from app_settings where key = 'last_backup_at';
  if v_bk_json is not null and jsonb_typeof(v_bk_json) = 'string' then
    v_bk := v_bk_json #>> '{}';
    if v_bk is not null and left(v_bk, 1) = '"' then
      v_bk := v_bk::jsonb #>> '{}';
    end if;
  end if;

  with
  prof as (
    select p.id, coalesce(nullif(btrim(p.display_name), ''), p.username) as pname
    from profiles p
  ),
  entries_f as (
    select e.*, row_number() over (order by e.created_at, e.id) as frn
    from daily_entries e
  ),
  payments_f as (
    select p.*, row_number() over (order by p.created_at, p.id) as frn
    from agent_payments p
  ),
  writeoffs_f as (
    select w.*, row_number() over (order by w.created_at, w.id) as frn
    from write_offs w
  ),
  deposits_f as (
    select d.*, row_number() over (order by d.created_at, d.id) as frn
    from agent_deposits d
  ),
  payroll_f as (
    select p.*, row_number() over (order by p.created_at, p.id) as frn
    from payroll_runs p
  ),
  expenses_f as (
    select x.*, row_number() over (order by x.created_at, x.id) as frn
    from expenses x
  ),
  disputes_f as (
    select d.*, row_number() over (order by d.created_at, d.id) as frn
    from disputes d
  ),
  ent_sorted as (
    select e.*, row_number() over (order by e.entry_date, e.created_at, e.id) as srn
    from daily_entries e
  ),
  held1 as (
    select s.id, s.agent_id, s.agent_name, s.entry_date, s.created_at, s.srn,
           s.delivered_qty, s.returned_qty,
           sum(s.delivered_qty - s.returned_qty) over (
             partition by s.agent_id
             order by s.entry_date, s.created_at, s.id
             rows between unbounded preceding and current row
           ) as ssum
    from ent_sorted s
    where s.agent_id is not null
  ),
  held2 as (
    select h.*,
           h.ssum - least(0::bigint, min(h.ssum) over (
             partition by h.agent_id
             order by h.entry_date, h.created_at, h.id
             rows between unbounded preceding and current row
           )) as cval
    from held1 h
  ),
  held3 as (
    select h.*,
           lag(h.cval, 1, 0) over (
             partition by h.agent_id
             order by h.entry_date, h.created_at, h.id
           ) + h.delivered_qty - h.returned_qty as hval
    from held2 h
  ),
  agent_first as (
    select e.agent_id, min(e.frn) as ffrn
    from entries_f e
    where e.agent_id is not null
    group by e.agent_id
  ),
  entd as (
    select e.*,
           e.delivered_qty::bigint * e.unit_price - e.amount_collected as d
    from daily_entries e
    where e.agent_id is not null
  ),
  pool as (
    select u.agent_id, sum(u.amount) as pool0
    from (
      select agent_id, amount from agent_payments where agent_id is not null
      union all
      select agent_id, amount from write_offs where agent_id is not null
    ) u
    group by u.agent_id
  ),
  fifo1 as (
    select t.*,
           coalesce(p.pool0, 0) + sum(case when t.d < 0 then -t.d else 0 end)
             over (partition by t.agent_id) as pool1
    from entd t
    left join pool p on p.agent_id = t.agent_id
  ),
  fifo2 as (
    select f.*,
           sum(case when f.d > 0 then f.d else 0 end) over (
             partition by f.agent_id
             order by f.entry_date, f.created_at, f.id
             rows between unbounded preceding and 1 preceding
           ) as cum_before
    from fifo1 f
  ),
  fifo3 as (
    select f.*,
           case when f.d > 0
                then greatest(0::bigint, f.d - greatest(0::bigint, f.pool1 - coalesce(f.cum_before, 0)))
                else 0::bigint end as left_amt
    from fifo2 f
  ),
  aging as (
    select a.agent_id, sum(a.left_amt) as owed
    from fifo3 a
    where a.left_amt > 0
    group by a.agent_id
  ),
  oldest as (
    select distinct on (o.agent_id) o.agent_id, o.entry_date, o.agent_name
    from fifo3 o
    where o.left_amt > 0
    order by o.agent_id, o.entry_date, o.created_at, o.id
  ),
  bal as (
    select u.aid, sum(u.delta) as bal
    from (
      select agent_id as aid, (amount - amount_collected) as delta
      from daily_entries where agent_id is not null
      union all
      select agent_id, -amount from agent_payments where agent_id is not null
      union all
      select agent_id, -amount from write_offs where agent_id is not null
    ) u
    group by u.aid
  ),
  bal_ord as (
    select z.aid, min(z.ordv) as o
    from (
      select agent_id as aid, frn as ordv from entries_f where agent_id is not null
      union all
      select agent_id, 1000000 + frn from payments_f where agent_id is not null
      union all
      select agent_id, 2000000 + frn from writeoffs_f where agent_id is not null
    ) z
    group by z.aid
  ),
  dep_bottles as (
    select d.agent_id, sum(d.bottles)::bigint as db
    from agent_deposits d
    group by d.agent_id
  ),
  canon_held as (
    select a.id as agent_id, public.agent_held(a.id)::bigint as cval
    from agents a
  )
  select jsonb_build_object(
    'issues', coalesce((
      select jsonb_agg(s.iss order by s.rk, s.dt desc, s.sec, s.ord)
      from (
        select b.sec, b.ord, b.dt,
               case b.severity when 'high' then 0 when 'medium' then 1 else 2 end as rk,
               jsonb_build_object(
                 'kind', b.kind, 'severity', b.severity, 'table', b.tbl,
                 'recordId', b.rid, 'date', b.dt, 'name', b.nm,
                 'problem', b.problem, 'suggestion', b.suggestion,
                 'ts', case b.tbl
                   when 'daily_entries' then (select e.created_at from daily_entries e where e.id = b.rid::uuid)
                   when 'agent_payments' then (select p.created_at from agent_payments p where p.id = b.rid::uuid)
                   when 'agent_deposits' then (select d.created_at from agent_deposits d where d.id = b.rid::uuid)
                   when 'expenses' then (select x.created_at from expenses x where x.id = b.rid::uuid)
                   when 'payroll_runs' then (select r.created_at from payroll_runs r where r.id = b.rid::uuid)
                   when 'disputes' then (select q.created_at from disputes q where q.id = b.rid::uuid)
                 end,
                 'by', case b.tbl
                   when 'daily_entries' then (select pr.pname from daily_entries e join prof pr on pr.id = e.created_by where e.id = b.rid::uuid)
                   when 'agent_payments' then (select pr.pname from agent_payments p join prof pr on pr.id = p.created_by where p.id = b.rid::uuid)
                   when 'agent_deposits' then (select pr.pname from agent_deposits d join prof pr on pr.id = d.created_by where d.id = b.rid::uuid)
                   when 'expenses' then (select pr.pname from expenses x join prof pr on pr.id = x.created_by where x.id = b.rid::uuid)
                   when 'payroll_runs' then (select pr.pname from payroll_runs r join prof pr on pr.id = r.created_by where r.id = b.rid::uuid)
                 end
               ) as iss
        from (
          -- sec 0: duplicates
          select 0 as sec, r.frn as ord, 'duplicate' as kind, 'high' as severity,
                 'daily_entries' as tbl, r.id::text as rid,
                 r.entry_date::text as dt,
                 coalesce(r.agent_name, a.name, '—') as nm,
                 'တစ်ရက်တည်းတွင် မှတ်တမ်း ' || d.cnt || ' ခု (ဂဏန်းတူ)' as problem,
                 'ထပ်နေသော မှတ်တမ်းကို ဖျက်ပါ' as suggestion
          from (
            select e.*,
                   row_number() over (
                     partition by e.agent_id, e.entry_date
                     order by e.created_at, e.id
                   ) as grn
            from entries_f e
            where e.agent_id is not null
          ) r
          join (
            select agent_id, entry_date, count(*) as cnt
            from daily_entries
            where agent_id is not null
            group by agent_id, entry_date
            having count(*) >= 2
               and min(delivered_qty) = max(delivered_qty)
               and min(returned_qty) = max(returned_qty)
               and min(amount_collected) = max(amount_collected)
          ) d on d.agent_id = r.agent_id and d.entry_date = r.entry_date
          left join agents a on a.id = r.agent_id
          where r.grn > 1

          union all
          -- sec 1: per-entry checks
          select 1, e.srn * 16 + 1, 'impossible', 'high', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'အနုတ်ဂဏန်း ပါနေသည်',
                 'ဂဏန်းကို 0 သို့မဟုတ် အမှန်ဖြင့် ပြင်ပါ'
          from ent_sorted e
          left join agents a on a.id = e.agent_id
          where e.delivered_qty < 0 or e.returned_qty < 0 or e.amount_collected < 0

          union all
          select 1, e.srn * 16 + 2, 'impossible', 'medium', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'တစ်ရက် ' || to_char(e.delivered_qty::bigint, 'FM999,999,999,999,999') || ' ဗူး ပို့ — အလွန်များသည်',
                 'ဂဏန်း ထပ်ရိုက်မိခြင်း ရှိမရှိ စစ်ပါ'
          from ent_sorted e
          left join agents a on a.id = e.agent_id
          where e.delivered_qty > 2000

          union all
          select 1, e.srn * 16 + 3, 'impossible', 'medium', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'အနာဂတ်ရက်စွဲ',
                 'ရက်စွဲကို မှန်အောင် ပြင်ပါ'
          from ent_sorted e
          left join agents a on a.id = e.agent_id
          where e.entry_date > v_today

          union all
          select 1, e.srn * 16 + 4, 'impossible', 'low', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'ဂဏန်းအားလုံး 0 — အလွတ်မှတ်တမ်း',
                 'မလိုအပ်ပါက ဖျက်ပါ'
          from ent_sorted e
          left join agents a on a.id = e.agent_id
          where e.delivered_qty = 0 and e.returned_qty = 0 and e.amount_collected = 0
            and (e.notes is null or btrim(e.notes) = '')

          union all
          select 1, e.srn * 16 + 5, 'mismatch', 'high', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'ကျသင့်ငွေ မကိုက် — ' || to_char(e.delivered_qty::bigint, 'FM999,999,999,999,999')
                   || ' × ' || to_char(e.unit_price::bigint, 'FM999,999,999,999,999')
                   || ' = ' || to_char(e.delivered_qty::bigint * e.unit_price, 'FM999,999,999,999,999')
                   || ' ဖြစ်ရမည် (မှတ်ထား ' || to_char(e.amount, 'FM999,999,999,999,999') || ')',
                 'မှတ်တမ်းကို စစ်ပြီး ပြင်ပါ'
          from ent_sorted e
          left join agents a on a.id = e.agent_id
          where e.amount <> e.delivered_qty::bigint * e.unit_price

          union all
          select 1, e.srn * 16 + 6, 'snapshot', 'medium', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'ကိုယ်စားလှယ် အမည် မှတ်တမ်း (snapshot) ပျောက်နေသည်',
                 'မှတ်တမ်းကို တစ်ခါ ပြန်သိမ်းပါ (အမည် အလိုအလျောက် ပြန်ဝင်မည်)'
          from ent_sorted e
          left join agents a on a.id = e.agent_id
          where e.agent_id is not null
            and (e.agent_name is null or btrim(e.agent_name) = '')

          union all
          select 1, h.srn * 16 + 7, 'impossible', 'high', 'daily_entries', h.id::text,
                 h.entry_date::text,
                 coalesce(h.agent_name, a.name, '—'),
                 'ပို့ထားသည်ထက် ဗူးခွံ ပိုပြန်ယူ (လက်ကျန် ' || to_char(h.hval, 'FM999,999,999,999,999') || ')',
                 'ပြန်ယူဗူးခွံ အရေအတွက် သို့မဟုတ် ယခင်ပို့ဗူးကို စစ်ပြီး ပြင်ပါ'
          from held3 h
          left join agents a on a.id = h.agent_id
          where h.hval < 0

          union all
          select 1, e.srn * 16 + 9, 'mismatch', 'medium', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'ယူနစ်ဈေး ' || to_char(e.unit_price::bigint, 'FM999,999,999,999,999')
                   || ' ≠ ကိုယ်စားလှယ်ဈေး ' || to_char(a.default_unit_price::bigint, 'FM999,999,999,999,999'),
                 'မှတ်တမ်းကို တစ်ခါ ပြန်သိမ်းပါ (ဈေး အလိုအလျောက် ညှိမည်)'
          from ent_sorted e
          join agents a on a.id = e.agent_id
          where e.unit_price <> a.default_unit_price

          union all
          -- sec 2: deposit amount mismatch
          select 2, d.frn, 'mismatch', 'high', 'agent_deposits', d.id::text,
                 d.deposit_date::text,
                 coalesce(d.agent_name, a.name, '—'),
                 'အပေါင် ' || to_char(d.bottles::bigint, 'FM999,999,999,999,999')
                   || ' × ' || to_char(d.price_per_bottle::bigint, 'FM999,999,999,999,999')
                   || ' = ' || to_char(d.bottles::bigint * d.price_per_bottle, 'FM999,999,999,999,999')
                   || ' ဖြစ်ရမည် (မှတ်ထား ' || to_char(d.amount, 'FM999,999,999,999,999') || ')',
                 'ပမာဏကို ' || to_char(d.bottles::bigint * d.price_per_bottle, 'FM999,999,999,999,999') || ' ကျပ် သို့ ပြင်ပါ'
          from deposits_f d
          left join agents a on a.id = d.agent_id
          where d.amount <> d.bottles::bigint * d.price_per_bottle

          union all
          -- sec 3: payroll checks
          select 3, p.frn * 4 + 1, 'mismatch', 'high', 'payroll_runs', p.id::text,
                 p.month,
                 coalesce(pr.pname, ''),
                 'လစာ ' || to_char(p.base, 'FM999,999,999,999,999')
                   || ' + ' || to_char(p.bonus, 'FM999,999,999,999,999')
                   || ' − ' || to_char(p.deduction, 'FM999,999,999,999,999')
                   || ' = ' || to_char(p.base + p.bonus - p.deduction, 'FM999,999,999,999,999')
                   || ' (မှတ်ထား ' || to_char(p.net, 'FM999,999,999,999,999') || ')',
                 'လစာကို ပြန်တွက်ပါ'
          from payroll_f p
          left join prof pr on pr.id = p.user_id
          where p.base + p.bonus - p.deduction <> p.net

          union all
          select 3, p.frn * 4 + 2, 'impossible', 'medium', 'payroll_runs', p.id::text,
                 p.month,
                 coalesce(pr.pname, ''),
                 'အသားတင်လစာ အနုတ်',
                 'advance အရစ်ကျ ပမာဏကို လျှော့ပါ'
          from payroll_f p
          left join prof pr on pr.id = p.user_id
          where p.net < 0

          union all
          -- sec 4: expense checks
          select 4, x.frn * 4 + 1, 'impossible', 'medium', 'expenses', x.id::text,
                 x.expense_date::text,
                 x.title,
                 'ကုန်ကျငွေ 0 သို့မဟုတ် အနုတ်',
                 'ပမာဏကို ပြင်ပါ သို့မဟုတ် ဖျက်ပါ'
          from expenses_f x
          where x.amount <= 0

          union all
          select 4, x.frn * 4 + 2, 'impossible', 'medium', 'expenses', x.id::text,
                 x.expense_date::text,
                 x.title,
                 'အနာဂတ်ရက်စွဲ',
                 'ရက်စွဲကို ပြင်ပါ'
          from expenses_f x
          where x.expense_date > v_today

          union all
          -- sec 5: negative total balance per agent
          select 5, o.o, 'debt', 'high', 'agents', b.aid::text,
                 v_today::text,
                 coalesce(a.name, '—'),
                 'ကိုယ်စားလှယ် လက်ကျန် အနုတ် ' || to_char(b.bal, 'FM999,999,999,999,999') || ' ကျပ် — ငွေ ပိုကောက်ခံထားသည်',
                 'ကောက်ခံမှု မှတ်တမ်းများကို စစ်ပါ'
          from bal b
          join bal_ord o on o.aid = b.aid
          left join agents a on a.id = b.aid
          where b.bal < 0

          union all
          -- sec 6: debt aging
          select 6, f.ffrn * 2, 'debt',
                 case when (v_today - o.entry_date) > 60 then 'high' else 'medium' end,
                 'agents', g.agent_id::text,
                 o.entry_date::text,
                 coalesce(o.agent_name, a.name, '—'),
                 'ကြွေး ' || to_char(g.owed, 'FM999,999,999,999,999')
                   || ' ကျပ် — အဟောင်းဆုံး ' || (v_today - o.entry_date) || ' ရက် ကြာပြီ',
                 case when (v_today - o.entry_date) > 60
                      then 'ယနေ့ပဲ ဖုန်းဆက်ကောက်ပါ၊ ငွေမရမချင်း ထပ်မပို့ပါနှင့်'
                      else 'ကိုယ်စားလှယ်ကို သတိပေးပြီး ကောက်ခံရန် စီစဉ်ပါ' end
          from aging g
          join oldest o on o.agent_id = g.agent_id
          join agent_first f on f.agent_id = g.agent_id
          left join agents a on a.id = g.agent_id
          where (v_today - o.entry_date) > 30

          union all
          -- sec 6b: bottles held beyond deposit coverage (canonical agent_held)
          select 6, f.ffrn * 2 + 1, 'mismatch', 'medium', 'agents', ch.agent_id::text,
                 v_today::text,
                 a.name,
                 'လက်ကျန် ' || to_char(ch.cval, 'FM999,999,999,999,999')
                   || ' ဗူး > အပေါင်ယူထား ' || to_char(db.db, 'FM999,999,999,999,999') || ' ဗူး',
                 'ကျန် ' || to_char(ch.cval - db.db, 'FM999,999,999,999,999') || ' ဗူးအတွက် အပေါင် ထပ်ယူပါ သို့မဟုတ် ဗူးခွံ ပြန်သိမ်းပါ'
          from canon_held ch
          join dep_bottles db on db.agent_id = ch.agent_id
          join agents a on a.id = ch.agent_id
          join agent_first f on f.agent_id = ch.agent_id
          where db.db > 0 and ch.cval > db.db

          union all
          -- sec 7: suspicious habits
          select 7, e.frn * 4 + 1, 'suspicious', 'low', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 to_char(e.delivered_qty::bigint, 'FM999,999,999,999,999') || ' ဗူး ပို့ပြီး ငွေ 0 လက်ခံ',
                 'အကြွေးသက်သက်ဟုတ်မဟုတ် ပို့သူဝန်ထမ်းကို မေးပါ'
          from entries_f e
          left join agents a on a.id = e.agent_id
          where e.delivered_qty >= 20 and e.amount_collected = 0

          union all
          select 7, e.frn * 4 + 2, 'suspicious', 'low', 'daily_entries', e.id::text,
                 e.entry_date::text,
                 coalesce(e.agent_name, a.name, '—'),
                 'ညနက် ' || lpad((extract(hour from (e.created_at at time zone 'Asia/Yangon'))::int)::text, 2, '0')
                   || ' နာရီတွင် ထည့်သွင်း'
                   || case when coalesce(pr.pname, '') <> '' then ' (' || pr.pname || ')' else '' end,
                 'အချိန်လွန်ထည့်ရသည့် အကြောင်းကို စစ်ပါ'
          from entries_f e
          left join agents a on a.id = e.agent_id
          left join prof pr on pr.id = e.created_by
          where extract(hour from (e.created_at at time zone 'Asia/Yangon'))::int >= 22
             or extract(hour from (e.created_at at time zone 'Asia/Yangon'))::int < 5

          union all
          -- sec 8: collection anomalies
          select 8, an.cord * 1000000 + an.first_frn * 4 + 0, 'collection_anomaly', 'high',
                 'agent_payments', an.created_by::text,
                 an.day::text,
                 an.pname,
                 an.pname || ' သည် ပုံမှန်ထက် ၃ ဆပိုများသော ငွေကို ကောက်ခံခဲ့သည်',
                 'ကောက်ငွေ ' || to_char(an.total, 'FM999,999,999,999,999')
                   || ' ကျပ် · ပုံမှန်ငွေ ' || to_char(round(an.wsum / 7.0)::bigint, 'FM999,999,999,999,999')
                   || ' ကျပ် — ကောက်ခံမှု မှတ်တမ်းများကို စစ်ပါ'
          from (
            select d.created_by, d.day, d.total, d.first_frn, c.cord, pf.pname,
                   (select sum(x.total) from (
                      select created_by, payment_date as day, sum(amount) as total
                      from agent_payments where created_by is not null
                      group by created_by, payment_date
                    ) x where x.created_by = d.created_by and x.day >= d.day - 7 and x.day < d.day) as wsum,
                   (select count(*) from (
                      select created_by, payment_date as day, sum(amount) as total
                      from agent_payments where created_by is not null
                      group by created_by, payment_date
                    ) x where x.created_by = d.created_by and x.day >= d.day - 7 and x.day < d.day) as wcnt
            from (
              select created_by, payment_date as day, sum(amount) as total, min(frn) as first_frn
              from payments_f where created_by is not null
              group by created_by, payment_date
            ) d
            join (
              select created_by, min(first_frn) as cord
              from (
                select created_by, payment_date as day, min(frn) as first_frn
                from payments_f where created_by is not null
                group by created_by, payment_date
              ) dd
              group by created_by
            ) c on c.created_by = d.created_by
            join prof pf on pf.id = d.created_by
            where d.total >= 100000
          ) an
          where an.wcnt > 0 and an.wsum > 0 and an.total * 7 >= 3 * an.wsum

          union all
          select 8, an.cord * 1000000 + an.first_frn * 4 + 1, 'collection_anomaly', 'high',
                 'agent_payments', an.created_by::text,
                 an.day::text,
                 an.pname,
                 an.pname || ' ကောက်ခံသောငွေသည် ယမန်နေ့၏ ' || round(an.total * 100.0 / an.prev_total) || '% ရှိသည်',
                 'ကောက်ငွေ ' || to_char(an.total, 'FM999,999,999,999,999')
                   || ' ကျပ် · ယမန်နေ့ငွေ ' || to_char(an.prev_total, 'FM999,999,999,999,999')
                   || ' ကျပ် — ကောက်ခံမှု မှတ်တမ်းများကို စစ်ပါ'
          from (
            select d.created_by, d.day, d.total, d.first_frn, c.cord, pf.pname,
                   (select x.total from (
                      select created_by, payment_date as day, sum(amount) as total
                      from agent_payments where created_by is not null
                      group by created_by, payment_date
                    ) x where x.created_by = d.created_by and x.day = d.day - 1) as prev_total
            from (
              select created_by, payment_date as day, sum(amount) as total, min(frn) as first_frn
              from payments_f where created_by is not null
              group by created_by, payment_date
            ) d
            join (
              select created_by, min(first_frn) as cord
              from (
                select created_by, payment_date as day, min(frn) as first_frn
                from payments_f where created_by is not null
                group by created_by, payment_date
              ) dd
              group by created_by
            ) c on c.created_by = d.created_by
            join prof pf on pf.id = d.created_by
            where d.total >= 100000
          ) an
          where an.prev_total is not null and an.prev_total > 0 and an.total * 2 >= 3 * an.prev_total

          union all
          -- sec 9: disputes unresolved for more than 7 days
          select 9, d.frn, 'dispute', 'medium', 'disputes', d.id::text,
                 ((d.created_at at time zone 'UTC')::date)::text,
                 coalesce(a.name, '—'),
                 'အငြင်းပွားမှု ' || (v_today - (d.created_at at time zone 'UTC')::date) || ' ရက် ကြာပြီ — မဖြေရှင်းရသေးပါ',
                 'အငြင်းပွားမှု စာမျက်နှာတွင် ပြန်ဖြေပြီး ပိတ်ပါ'
          from disputes_f d
          left join agents a on a.id = d.agent_id
          where d.status <> 'closed'
            and (v_today - (d.created_at at time zone 'UTC')::date) > 7

          union all
          -- sec 10: backup freshness
          select 10, 0, 'system', 'medium', 'app_settings', 'last_backup_at',
                 v_today::text,
                 'Backup',
                 'Backup တစ်ခါမှ မလုပ်ရသေးပါ',
                 'ပင်မ စာမျက်နှာမှ Backup ဒေါင်းလုပ် လုပ်ပါ'
          where v_bk is null

          union all
          select 10, 0, 'system', 'medium', 'app_settings', 'last_backup_at',
                 left(v_bk, 10),
                 'Backup',
                 'နောက်ဆုံး Backup သည် ' || (v_today - left(v_bk, 10)::date) || ' ရက် ကြာပြီ',
                 'ပင်မ စာမျက်နှာမှ Backup အသစ် ဒေါင်းလုပ် လုပ်ပါ'
          where v_bk is not null
            and v_bk ~ '^\d{4}-\d{2}-\d{2}'
            and (v_today - left(v_bk, 10)::date) > 7
        ) b
      ) s
    ), '[]'::jsonb),
    'counts', jsonb_build_object(
      'entries', (select count(*) from daily_entries),
      'deposits', (select count(*) from agent_deposits),
      'payroll', (select count(*) from payroll_runs),
      'expenses', (select count(*) from expenses)
    )
  ) into v_result;

  return v_result;
end $$;

revoke all on function public.data_quality_scan() from public, anon;
grant execute on function public.data_quality_scan() to authenticated;
