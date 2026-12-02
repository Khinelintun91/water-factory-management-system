-- 0060_home_perf_pack_a.sql — Home Performance Pack A (DB-only).
--
-- Addresses Landmines 1 & 2 from docs/reports/owner-home-review-2026-12-02.md
-- (verified on code and live DB 2026-12-02):
--   A. Add date-leading and created_at indexes so HomePage's 30-second daily
--      queries and bottle_stock_summary()'s since-last-count query use index
--      scans instead of full sequential scans of daily_entries / agent_payments:
--        - daily_entries_date_created_idx  (entry_date desc, created_at asc, id asc)
--        - agent_payments_date_created_idx (payment_date desc, created_at asc, id asc)
--        - daily_entries_created_idx       (created_at desc)
--   B. Rewrite public.bottle_stock_summary() internals ONLY:
--        - Exact same signature, 17 return columns/types, security attributes,
--          grants, and is_owner_manager() gate (42501) as migration 0053.
--        - Replaces N+1 per-agent public.agent_held(a.id) scalar calls (plus
--          2 extra calls per paused agent) with single-pass set-based GROUP BY
--          agent_id CTEs mirroring agent_held() term for term.
--        - Uses daily_entries_created_idx for the since-last-count flow query.
--
-- Out of scope / untouched:
--   - public.agent_held(uuid) is NOT modified (13 other call sites depend on it).
--   - public.agent_bottle_monitor() and all other RPCs/triggers are untouched.

-- =========================================================================
-- A. Indexes
-- =========================================================================

create index if not exists daily_entries_date_created_idx
  on public.daily_entries (entry_date desc, created_at asc, id asc);

create index if not exists agent_payments_date_created_idx
  on public.agent_payments (payment_date desc, created_at asc, id asc);

create index if not exists daily_entries_created_idx
  on public.daily_entries (created_at desc);

-- =========================================================================
-- B. Set-based rewrite of public.bottle_stock_summary() (internals only)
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

  -- Single scan of fleet_events for both initialization check and fleet total.
  select coalesce(bool_or(fe.kind = 'opening'), false),
         coalesce(sum(fe.qty), 0)::integer
    into v_init, v_fleet
    from public.fleet_events fe;

  -- Single-pass set-based equivalent of SUM(public.agent_held(a.id)) over
  -- public.agents and paused_holding jsonb (active = false, closed_at is null,
  -- held > 0). Mirrors public.agent_held(p_agent) (0053) term for term:
  --   SUM(daily_entries.delivered_qty - returned_qty)
  --   - SUM(agent_damage_charges.qty WHERE destroys_bottle)
  --   - SUM(agent_settlements.returned_bottles + missing_bottles)
  --   - SUM(-fleet_events.qty WHERE kind = 'agent_loss_waived')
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

  -- Uses daily_entries_created_idx (created_at desc) instead of a full scan.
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
