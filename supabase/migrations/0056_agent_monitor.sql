-- 0056_agent_monitor.sql — Agent Monitor v1 (bottle-leak early detection).
--
-- Scope:
--   * ZERO new tables, ZERO triggers, ZERO cron changes.
--   * ONE read-only SECURITY DEFINER RPC: public.agent_bottle_monitor()
--       - Owner/Manager only (is_owner_manager() gate, raises 'not_authorized').
--       - Returns one row per active, unclosed agent (closed_at IS NULL AND active = true),
--         including agents with zero entries (GREY factual card).
--       - Paused agents (active = false AND closed_at IS NULL AND held > 0) are returned
--         in paused_holding jsonb (same array on every row) for the collapsed footer.
--       - Evaluates locked v1 math at T = Asia/Yangon today, plus T-7..T-35 internally
--         for weekly confirmation/smoothing and the 4-week breakdown (weeks jsonb).

create or replace function public.agent_bottle_monitor()
returns table (
  agent_id         uuid,
  code             text,
  name             text,
  active           boolean,
  first_entry_date date,
  age_days         integer,
  held             integer,
  dep_bottles      integer,
  capacity_pct     numeric,
  d_28             integer,
  h_floor          integer,
  s_drift          integer,
  s_float          integer,
  s_quiet          integer,
  eff_pct          integer,
  colour           text,
  driver           text,
  days_quiet       integer,
  last_return_date date,
  clean_buckets    integer,
  weeks            jsonb,
  paused_holding   jsonb,
  total_delivered  integer,
  total_returned   integer
)
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_today date := (now() at time zone 'Asia/Yangon')::date;
begin
  if not public.is_owner_manager() then
    raise exception 'not_authorized'
      using errcode = '42501';
  end if;

  return query
  with
  -- 1) Active unclosed agents (main list)
  active_agents as (
    select a.id as agent_id,
           a.code,
           a.name,
           a.active
      from public.agents a
     where a.closed_at is null
       and a.active = true
  ),

  -- 2) Paused unclosed agents holding > 0 bottles (footer list, attached to every row)
  paused_list as (
    select coalesce(
             jsonb_agg(
               jsonb_build_object(
                 'id',   p.id,
                 'code', p.code,
                 'name', p.name,
                 'held', p.held
               )
               order by p.held desc, p.name asc
             ),
             '[]'::jsonb
           ) as paused_json
      from (
        select a.id,
               a.code,
               a.name,
               public.agent_held(a.id) as held
          from public.agents a
         where a.closed_at is null
           and not a.active
           and public.agent_held(a.id) > 0
      ) p
  ),

  -- 3) Per-agent entry aggregates (first_entry_date, since-start totals, deposit bottles)
  agent_meta as (
    select aa.agent_id,
           aa.code,
           aa.name,
           aa.active,
           (select min(e.entry_date) from public.daily_entries e where e.agent_id = aa.agent_id) as first_entry_date,
           coalesce((select sum(e.delivered_qty)::integer from public.daily_entries e where e.agent_id = aa.agent_id), 0) as total_delivered,
           coalesce((select sum(e.returned_qty)::integer  from public.daily_entries e where e.agent_id = aa.agent_id), 0) as total_returned,
           coalesce((select sum(d.bottles)::integer       from public.agent_deposits d where d.agent_id = aa.agent_id), 0) as dep_bottles,
           public.agent_held(aa.agent_id) as held_today
      from active_agents aa
  ),

  -- 4) Daily net bottle-held deltas mirroring public.agent_held(uuid) exactly
  daily_deltas as (
    select x.agent_id,
           x.dt,
           sum(x.delta)::integer as net_delta
      from (
        select e.agent_id, e.entry_date as dt, (e.delivered_qty - e.returned_qty)::integer as delta
          from public.daily_entries e
          join active_agents aa on aa.agent_id = e.agent_id
        union all
        select dc.agent_id, dc.charge_date as dt, (-dc.qty)::integer as delta
          from public.agent_damage_charges dc
          join active_agents aa on aa.agent_id = dc.agent_id
         where dc.destroys_bottle
        union all
        select s.agent_id, s.settle_date as dt, (-(s.returned_bottles + s.missing_bottles))::integer as delta
          from public.agent_settlements s
          join active_agents aa on aa.agent_id = s.agent_id
        union all
        select fe.agent_id, fe.event_date as dt, fe.qty::integer as delta
          from public.fleet_events fe
          join active_agents aa on aa.agent_id = fe.agent_id
         where fe.kind = 'agent_loss_waived'
      ) x
     group by x.agent_id, x.dt
  ),

  -- 5) Sparse cumulative H(a, dt) step function
  h_series as (
    select dd.agent_id,
           dd.dt,
           sum(dd.net_delta) over (
             partition by dd.agent_id
             order by dd.dt asc
             rows between unbounded preceding and current row
           )::integer as h_cum
      from daily_deltas dd
  ),

  -- 6) Daily delivery/return aggregates per active agent (post-Day-14 flow lookups)
  daily_flows as (
    select e.agent_id,
           e.entry_date as dt,
           sum(e.delivered_qty)::integer as del_qty,
           sum(e.returned_qty)::integer  as ret_qty,
           (sum(e.delivered_qty) > 0)    as has_delivery,
           (sum(e.returned_qty)  > 0)    as has_return
      from public.daily_entries e
      join active_agents aa on aa.agent_id = e.agent_id
     group by e.agent_id, e.entry_date
  ),

  -- 7) Fixed non-overlapping 28-day buckets starting at first_entry_date + 14:
  --    bucket k = [first + 14 + 28*k, first + 41 + 28*k]; complete for T when b_end < T.
  bucket_grid as (
    select am.agent_id,
           am.first_entry_date,
           (am.first_entry_date + 41 + 28 * gs.k)::date as b_end
      from agent_meta am
      cross join lateral generate_series(
        0,
        greatest(-1, ((v_today - (am.first_entry_date + 42)) / 28))
      ) as gs(k)
     where am.first_entry_date is not null
       and (am.first_entry_date + 41 + 28 * gs.k) < v_today
  ),

  -- 8) Bucket metrics & standalone S_drift(b_end) for clean-bucket qualification
  bucket_metrics as (
    select bg.agent_id,
           bg.first_entry_date,
           bg.b_end,
           (bg.b_end - bg.first_entry_date)::integer as b_age,
           coalesce((
             select sum(df.del_qty)::integer
               from daily_flows df
              where df.agent_id = bg.agent_id
                and df.dt >  bg.b_end - 28
                and df.dt <= bg.b_end
                and df.dt >= bg.first_entry_date + 14
           ), 0) as d_28,
           coalesce((
             select count(*)::integer
               from daily_flows df
              where df.agent_id = bg.agent_id
                and df.has_delivery
                and df.dt >  bg.b_end - 28
                and df.dt <= bg.b_end
                and df.dt >= bg.first_entry_date + 14
           ), 0) as del_days_28,
           coalesce((
             select sum(df.del_qty)::numeric / 14.0
               from daily_flows df
              where df.agent_id = bg.agent_id
                and df.dt >  bg.b_end - 14
                and df.dt <= bg.b_end
                and df.dt >= bg.first_entry_date + 14
           ), 0) as db14_now,
           coalesce((
             select sum(df.del_qty)::numeric / 14.0
               from daily_flows df
              where df.agent_id = bg.agent_id
                and df.dt >  bg.b_end - 42
                and df.dt <= bg.b_end - 28
                and df.dt >= bg.first_entry_date + 14
           ), 0) as db14_28,
           -- H_floor(b_end)
           case when bg.b_end < bg.first_entry_date + 6 then null
                else least(
                  coalesce((
                    select hs.h_cum from h_series hs
                     where hs.agent_id = bg.agent_id and hs.dt <= bg.b_end - 6
                     order by hs.dt desc limit 1
                  ), 0),
                  coalesce((
                    select min(hs.h_cum) from h_series hs
                     where hs.agent_id = bg.agent_id
                       and hs.dt >  bg.b_end - 6
                       and hs.dt <= bg.b_end
                  ), coalesce((
                    select hs.h_cum from h_series hs
                     where hs.agent_id = bg.agent_id and hs.dt <= bg.b_end - 6
                     order by hs.dt desc limit 1
                  ), 0))
                )
           end as hf_now,
           -- H_floor(b_end - 14)
           case when (bg.b_end - 14) < bg.first_entry_date + 6 then null
                else least(
                  coalesce((
                    select hs.h_cum from h_series hs
                     where hs.agent_id = bg.agent_id and hs.dt <= bg.b_end - 20
                     order by hs.dt desc limit 1
                  ), 0),
                  coalesce((
                    select min(hs.h_cum) from h_series hs
                     where hs.agent_id = bg.agent_id
                       and hs.dt >  bg.b_end - 20
                       and hs.dt <= bg.b_end - 14
                  ), coalesce((
                    select hs.h_cum from h_series hs
                     where hs.agent_id = bg.agent_id and hs.dt <= bg.b_end - 20
                     order by hs.dt desc limit 1
                  ), 0))
                )
           end as hf_14,
           -- H_floor(b_end - 28)
           case when (bg.b_end - 28) < bg.first_entry_date + 6 then null
                else least(
                  coalesce((
                    select hs.h_cum from h_series hs
                     where hs.agent_id = bg.agent_id and hs.dt <= bg.b_end - 34
                     order by hs.dt desc limit 1
                  ), 0),
                  coalesce((
                    select min(hs.h_cum) from h_series hs
                     where hs.agent_id = bg.agent_id
                       and hs.dt >  bg.b_end - 34
                       and hs.dt <= bg.b_end - 28
                  ), coalesce((
                    select hs.h_cum from h_series hs
                     where hs.agent_id = bg.agent_id and hs.dt <= bg.b_end - 34
                     order by hs.dt desc limit 1
                  ), 0))
                )
           end as hf_28
      from bucket_grid bg
  ),

  -- 9) Qualifying non-recursive clean buckets + bucket FloatDays
  clean_bucket_pool as (
    select bm.agent_id,
           bm.b_end,
           (bm.hf_now::numeric / (bm.d_28::numeric / 28.0)) as float_days
      from bucket_metrics bm
     where bm.d_28 >= 100
       and bm.del_days_28 >= 4
       and bm.hf_now is not null
       and bm.hf_now >= 20
       and (
         -- Standalone local S_drift(b_end): inactive for non-low-volume reason
         -- (e.g. bucket k=0 where age=41 < 42) counts as >= 80.
         bm.b_age < 42
         or bm.hf_14 is null
         or bm.hf_28 is null
         or (bm.hf_now - bm.hf_28) < greatest(20, round(0.03 * bm.d_28)::integer)
         or (
              bm.db14_now > 0
              and bm.db14_28 > 0
              and (bm.hf_now::numeric / bm.db14_now) < 1.15 * (bm.hf_28::numeric / bm.db14_28)
            )
         or (bm.db14_28 = 0 and bm.db14_now > 0)
         or not (bm.hf_now > bm.hf_14 and bm.hf_14 > bm.hf_28)
         or ((bm.hf_now - bm.hf_28)::numeric / bm.d_28::numeric) <= 0.015
         or least(
              100,
              greatest(
                0,
                round(100.0 - 10.0 * (100.0 * ((bm.hf_now - bm.hf_28)::numeric / bm.d_28::numeric) - 1.5))::integer
              )
            ) >= 80
       )
  ),

  -- 10) Six weekly evaluation offsets per agent:
  --     w = 0 (T), 1 (T-7), 2 (T-14), 3 (T-21), 4 (T-28), 5 (T-35).
  --     Needed so T, T-7, T-14, T-21 each have full (D, D-7, D-14) confirmation history.
  eval_grid as (
    select am.agent_id,
           am.first_entry_date,
           am.held_today,
           gs.w as week_idx,
           (v_today - 7 * gs.w)::date as eval_date,
           case when am.first_entry_date is null then null
                else ((v_today - 7 * gs.w) - am.first_entry_date)::integer
           end as age_days
      from agent_meta am
      cross join generate_series(0, 5) as gs(w)
  ),

  -- 11) Raw per-date inputs at each of the 6 weekly eval dates
  eval_inputs as (
    select eg.agent_id,
           eg.first_entry_date,
           eg.week_idx,
           eg.eval_date,
           eg.age_days,
           -- H(a, eval_date); reuse public.agent_held() at T (week_idx = 0)
           case when eg.week_idx = 0 then eg.held_today
                when eg.first_entry_date is null or eg.eval_date < eg.first_entry_date then 0
                else coalesce((
                  select hs.h_cum from h_series hs
                   where hs.agent_id = eg.agent_id and hs.dt <= eg.eval_date
                   order by hs.dt desc limit 1
                ), 0)
           end as held_at_d,
           -- Post-Day-14 flow sums
           case when eg.first_entry_date is null then 0
                else coalesce((
                  select sum(df.del_qty)::integer from daily_flows df
                   where df.agent_id = eg.agent_id
                     and df.dt >  eg.eval_date - 28
                     and df.dt <= eg.eval_date
                     and df.dt >= eg.first_entry_date + 14
                ), 0)
           end as d_28,
           case when eg.first_entry_date is null then 0
                else coalesce((
                  select count(*)::integer from daily_flows df
                   where df.agent_id = eg.agent_id
                     and df.has_delivery
                     and df.dt >  eg.eval_date - 28
                     and df.dt <= eg.eval_date
                     and df.dt >= eg.first_entry_date + 14
                ), 0)
           end as del_days_28,
           case when eg.first_entry_date is null then 0
                else coalesce((
                  select sum(df.del_qty)::integer from daily_flows df
                   where df.agent_id = eg.agent_id
                     and df.dt >  eg.eval_date - 14
                     and df.dt <= eg.eval_date
                     and df.dt >= eg.first_entry_date + 14
                ), 0)
           end as d_14,
           case when eg.first_entry_date is null then 0
                else coalesce((
                  select sum(df.ret_qty)::integer from daily_flows df
                   where df.agent_id = eg.agent_id
                     and df.dt >  eg.eval_date - 14
                     and df.dt <= eg.eval_date
                     and df.dt >= eg.first_entry_date + 14
                ), 0)
           end as r_14,
           case when eg.first_entry_date is null then 0::numeric
                else coalesce((
                  select sum(df.del_qty)::numeric / 14.0 from daily_flows df
                   where df.agent_id = eg.agent_id
                     and df.dt >  eg.eval_date - 42
                     and df.dt <= eg.eval_date - 28
                     and df.dt >= eg.first_entry_date + 14
                ), 0::numeric)
           end as db14_28,
           -- H_floor(eval_date), H_floor(eval_date - 14), H_floor(eval_date - 28)
           case when eg.first_entry_date is null or eg.eval_date < eg.first_entry_date + 6 then null
                else least(
                  coalesce((
                    select hs.h_cum from h_series hs
                     where hs.agent_id = eg.agent_id and hs.dt <= eg.eval_date - 6
                     order by hs.dt desc limit 1
                  ), 0),
                  coalesce((
                    select min(hs.h_cum) from h_series hs
                     where hs.agent_id = eg.agent_id
                       and hs.dt >  eg.eval_date - 6
                       and hs.dt <= eg.eval_date
                  ), coalesce((
                    select hs.h_cum from h_series hs
                     where hs.agent_id = eg.agent_id and hs.dt <= eg.eval_date - 6
                     order by hs.dt desc limit 1
                  ), 0))
                )
           end as hf_now,
           case when eg.first_entry_date is null or (eg.eval_date - 14) < eg.first_entry_date + 6 then null
                else least(
                  coalesce((
                    select hs.h_cum from h_series hs
                     where hs.agent_id = eg.agent_id and hs.dt <= eg.eval_date - 20
                     order by hs.dt desc limit 1
                  ), 0),
                  coalesce((
                    select min(hs.h_cum) from h_series hs
                     where hs.agent_id = eg.agent_id
                       and hs.dt >  eg.eval_date - 20
                       and hs.dt <= eg.eval_date - 14
                  ), coalesce((
                    select hs.h_cum from h_series hs
                     where hs.agent_id = eg.agent_id and hs.dt <= eg.eval_date - 20
                     order by hs.dt desc limit 1
                  ), 0))
                )
           end as hf_14,
           case when eg.first_entry_date is null or (eg.eval_date - 28) < eg.first_entry_date + 6 then null
                else least(
                  coalesce((
                    select hs.h_cum from h_series hs
                     where hs.agent_id = eg.agent_id and hs.dt <= eg.eval_date - 34
                     order by hs.dt desc limit 1
                  ), 0),
                  coalesce((
                    select min(hs.h_cum) from h_series hs
                     where hs.agent_id = eg.agent_id
                       and hs.dt >  eg.eval_date - 34
                       and hs.dt <= eg.eval_date - 28
                  ), coalesce((
                    select hs.h_cum from h_series hs
                     where hs.agent_id = eg.agent_id and hs.dt <= eg.eval_date - 34
                     order by hs.dt desc limit 1
                  ), 0))
                )
           end as hf_28,
           -- Return-gap & last return date for S_quiet
           (
             select max(df.dt) from daily_flows df
              where df.agent_id = eg.agent_id
                and df.has_return
                and df.dt <= eg.eval_date
           ) as last_ret_date,
           coalesce((
             select greatest(
                      5.0::numeric,
                      percentile_cont(0.5) within group (order by rg.gap)::numeric
                    )
               from (
                 select (r.dt - lag(r.dt) over (order by r.dt))::numeric as gap
                   from (
                     select df.dt
                       from daily_flows df
                      where df.agent_id = eg.agent_id
                        and df.has_return
                        and eg.first_entry_date is not null
                        and df.dt >= greatest(eg.first_entry_date + 14, eg.eval_date - 90)
                        and df.dt <= eg.eval_date
                   ) r
               ) rg
              where rg.gap is not null
           ), 5.0::numeric) as gap_base,
           -- Clean bucket count & Min3Avg as of eval_date
           coalesce(cb.clean_count, 0) as clean_count,
           cb.min3_avg
      from eval_grid eg
      left join lateral (
        select count(*)::integer as clean_count,
               avg(sub.float_days) filter (where sub.rn <= 3) as min3_avg
          from (
            select cbp.float_days,
                   row_number() over (order by cbp.float_days asc, cbp.b_end asc) as rn
              from clean_bucket_pool cbp
             where cbp.agent_id = eg.agent_id
               and cbp.b_end < eg.eval_date
          ) sub
      ) cb on true
  ),

  -- 12) Compute raw per-date sub-scores (S_drift, S_float post-C1/pre-B2, S_quiet)
  eval_scores as (
    select ei.*,
           case when ei.first_entry_date is null or ei.eval_date < ei.first_entry_date then null
                else (ei.eval_date - coalesce(ei.last_ret_date, ei.first_entry_date))::integer
           end as days_quiet_at_d,
           case when ei.hf_now is not null and ei.hf_28 is not null
                then (ei.hf_now - ei.hf_28)::integer
                else null
           end as delta_h_28,
           case when ei.min3_avg is not null and ei.clean_count >= 2
                then (1.30 * ei.min3_avg * (ei.d_28::numeric / 28.0))
                else null
           end as h_expected,
           -- S_quiet (active Day 14+, requires held >= 20; veto-only)
           case
             when ei.first_entry_date is null or ei.age_days < 14 or ei.held_at_d < 20 then null
             when (ei.eval_date - coalesce(ei.last_ret_date, ei.first_entry_date)) < ceil(1.5 * ei.gap_base) then 100
             when (ei.eval_date - coalesce(ei.last_ret_date, ei.first_entry_date)) < (3.0 * ei.gap_base) then 65
             else 40
           end as raw_s_quiet,
           -- S_drift (active Day 42+, requires D_28 >= 100 AND >= 4 delivery days)
           case
             when ei.first_entry_date is null or ei.age_days < 42
                  or ei.d_28 < 100 or ei.del_days_28 < 4 then null
             when ei.hf_now is null or ei.hf_14 is null or ei.hf_28 is null then 100
             when (ei.hf_now - ei.hf_28) < greatest(20, round(0.03 * ei.d_28)::integer) then 100
             when (ei.d_14::numeric / 14.0) > 0
                  and ei.db14_28 > 0
                  and (ei.hf_now::numeric / (ei.d_14::numeric / 14.0))
                      < 1.15 * (ei.hf_28::numeric / ei.db14_28) then 100
             when ei.db14_28 = 0 and (ei.d_14::numeric / 14.0) > 0 then 100
             when not (ei.hf_now > ei.hf_14 and ei.hf_14 > ei.hf_28) then 100
             when ((ei.hf_now - ei.hf_28)::numeric / ei.d_28::numeric) <= 0.015 then 100
             else least(
                    100,
                    greatest(
                      0,
                      round(100.0 - 10.0 * (100.0 * ((ei.hf_now - ei.hf_28)::numeric / ei.d_28::numeric) - 1.5))::integer
                    )
                  )
           end as raw_s_drift,
           -- Fast active-drain flag (C1)
           (
             ei.first_entry_date is not null
             and ei.age_days >= 98
             and ei.hf_now is not null
             and ei.hf_now >= 20
             and ei.clean_count >= 2
             and ei.hf_14 is not null
             and ei.hf_now::numeric <= 0.90 * ei.hf_14::numeric
             and ei.r_14 > ei.d_14
           ) as is_fast_drain,
           -- S_float (active Day 98+, NOT gated by D_28; includes C1 drain, pre-B2)
           case
             when ei.first_entry_date is null or ei.age_days < 98 or ei.hf_now is null then null
             when ei.hf_now < 20 then
               case when ei.d_28 >= 100 then 100 else null end
             when ei.clean_count < 2 or ei.min3_avg is null then null
             -- C1 fast drain
             when ei.hf_14 is not null
                  and ei.hf_now::numeric <= 0.90 * ei.hf_14::numeric
                  and ei.r_14 > ei.d_14 then 100
             -- C1 mild drain
             when ei.hf_14 is not null and ei.hf_now < ei.hf_14 then
               greatest(
                 60,
                 case
                   when ei.hf_now::numeric <= (1.30 * ei.min3_avg * (ei.d_28::numeric / 28.0)) then 100
                   else least(
                          100,
                          greatest(
                            0,
                            round(100.0 * (1.30 * ei.min3_avg * (ei.d_28::numeric / 28.0)) / ei.hf_now::numeric)::integer
                          )
                        )
                 end
               )
             -- Flat or rising floor
             else
               case
                 when ei.hf_now::numeric <= (1.30 * ei.min3_avg * (ei.d_28::numeric / 28.0)) then 100
                 else least(
                        100,
                        greatest(
                          0,
                          round(100.0 * (1.30 * ei.min3_avg * (ei.d_28::numeric / 28.0)) / ei.hf_now::numeric)::integer
                        )
                      )
               end
           end as raw_s_float
      from eval_inputs ei
  ),

  -- 13) Join each display week w in {0, 1, 2, 3} with w+1 (D-7) and w+2 (D-14)
  --     to apply confirmation/smoothing, B2 cap + collapse override, and display clamping.
  week_smoothed as (
    select s0.*,
           s1.raw_s_drift as d1_drift,
           s1.raw_s_float as d1_float,
           s1.clean_count as d1_clean_count,
           s2.raw_s_float as d2_float,
           -- Effective S_drift after 2-week Red & 2-week Yellow confirmation
           case
             when s0.raw_s_drift is null then null
             when s0.raw_s_drift < 55 then
               case
                 when s1.raw_s_drift is not null and s1.raw_s_drift < 55 then s0.raw_s_drift
                 when s1.raw_s_drift is not null and s1.raw_s_drift < 80 then 55
                 else 100
               end
             when s0.raw_s_drift < 80 then
               case
                 when s1.raw_s_drift is not null and s1.raw_s_drift < 80 then s0.raw_s_drift
                 else 100
               end
             else s0.raw_s_drift
           end as eff_drift,
           -- Effective S_float after B2 cap (with <25 twice collapse override),
           -- 2-week Red, and 3-week Yellow confirmation
           case
             when s0.raw_s_float is null then null
             -- B2 collapse override: clean_count < 4 and raw < 25 at D and D-7
             when s0.clean_count < 4
                  and s0.raw_s_float < 25
                  and s1.raw_s_float is not null
                  and s1.raw_s_float < 25 then s0.raw_s_float
             -- B2 cap when clean_count < 4 (without override): capped >= 55, still needs 3-wk Yellow
             when s0.clean_count < 4 then
               case
                 when greatest(55, s0.raw_s_float) < 80 then
                   case
                     when s1.raw_s_float is not null and s1.raw_s_float < 80
                          and s2.raw_s_float is not null and s2.raw_s_float < 80
                       then greatest(55, s0.raw_s_float)
                     else 100
                   end
                 else greatest(55, s0.raw_s_float)
               end
             -- Full S_float (clean_count >= 4)
             when s0.raw_s_float < 55 then
               case
                 when s1.raw_s_float is not null and s1.raw_s_float < 55
                      and (s1.clean_count >= 4 or s1.raw_s_float < 25)
                   then s0.raw_s_float
                 when s1.raw_s_float is not null and s1.raw_s_float < 80 then 55
                 else 100
               end
             when s0.raw_s_float < 80 then
               case
                 when s1.raw_s_float is not null and s1.raw_s_float < 80
                      and s2.raw_s_float is not null and s2.raw_s_float < 80
                   then s0.raw_s_float
                 else 100
               end
             else s0.raw_s_float
           end as eff_float
      from eval_scores s0
      left join eval_scores s1
        on s1.agent_id = s0.agent_id and s1.week_idx = s0.week_idx + 1
      left join eval_scores s2
        on s2.agent_id = s0.agent_id and s2.week_idx = s0.week_idx + 2
     where s0.week_idx <= 3
  ),

  -- 14) Combine effective sub-scores into (eff_pct, colour, driver) per week w in {0..3}
  week_final as (
    select ws.*,
           -- Effective headline percentage (NULL when GREY)
           case
             when ws.eff_drift is null and ws.eff_float is null then
               case when ws.raw_s_quiet is not null and ws.raw_s_quiet < 80
                    then ws.raw_s_quiet
                    else null
               end
             else
               least(
                 coalesce(ws.eff_drift, 100),
                 coalesce(ws.eff_float, 100),
                 coalesce(ws.raw_s_quiet, 100)
               )
           end as calc_eff_pct
      from week_smoothed ws
  ),

  week_labelled as (
    select wf.*,
           case
             when wf.calc_eff_pct is null then 'GREY'
             when wf.calc_eff_pct < 55    then 'RED'
             when wf.calc_eff_pct < 80    then 'YELLOW'
             else 'GREEN'
           end as calc_colour,
           case
             -- GREY reasons
             when wf.calc_eff_pct is null then
               case
                 when wf.first_entry_date is null or wf.age_days < 42 then 'စုဆောင်းနေဆဲ'
                 else 'ပို့အားနည်း'
               end
             -- RED / YELLOW limiting driver (quiet -> float -> drift tie-break)
             when wf.calc_eff_pct < 80 then
               case
                 when wf.raw_s_quiet is not null and wf.raw_s_quiet = wf.calc_eff_pct and wf.raw_s_quiet < 80
                   then 'ဗူးခွံ ပြန်မအပ်တာ ' || coalesce(wf.days_quiet_at_d, 0) || ' ရက်'
                 when wf.eff_float is not null and wf.eff_float = wf.calc_eff_pct and wf.eff_float < 80
                   then 'ကပ်ကျန်ဗူး ~'
                        || greatest(0, coalesce(wf.hf_now, 0) - coalesce(round(wf.h_expected)::integer, 0))
                        || ' ဗူး'
                 when wf.eff_drift is not null and wf.eff_drift = wf.calc_eff_pct and wf.eff_drift < 80
                   then 'ကိုင်ထားဗူး တက်နေသည် (+' || coalesce(wf.delta_h_28, 0) || ' ဗူး / ၂၈ ရက်)'
                 else ''
               end
             -- GREEN fast active drain note (C1)
             when wf.is_fast_drain then 'ဗူးခွံ ပြန်ဝင်နေဆဲ'
             else ''
           end as calc_driver
      from week_final wf
  ),

  -- 15) Pack 4-week breakdown jsonb [T, T-7, T-14, T-21]
  weeks_agg as (
    select wl.agent_id,
           jsonb_agg(
             jsonb_build_object(
               'date',   to_char(wl.eval_date, 'YYYY-MM-DD'),
               'pct',    wl.calc_eff_pct,
               'colour', wl.calc_colour
             )
             order by wl.week_idx asc
           ) as weeks_json
      from week_labelled wl
     group by wl.agent_id
  )

  select
    am.agent_id,
    am.code,
    am.name,
    am.active,
    am.first_entry_date,
    t0.age_days,
    am.held_today                                     as held,
    am.dep_bottles,
    case when am.dep_bottles > 0
         then round(am.held_today::numeric / am.dep_bottles::numeric, 4)
         else null
    end                                               as capacity_pct,
    t0.d_28,
    t0.hf_now                                         as h_floor,
    t0.raw_s_drift                                    as s_drift,
    t0.raw_s_float                                    as s_float,
    t0.raw_s_quiet                                    as s_quiet,
    t0.calc_eff_pct                                   as eff_pct,
    t0.calc_colour                                    as colour,
    t0.calc_driver                                    as driver,
    t0.days_quiet_at_d                                as days_quiet,
    t0.last_ret_date                                  as last_return_date,
    t0.clean_count                                    as clean_buckets,
    wa.weeks_json                                     as weeks,
    pl.paused_json                                    as paused_holding,
    am.total_delivered,
    am.total_returned
  from agent_meta am
  join week_labelled t0
    on t0.agent_id = am.agent_id and t0.week_idx = 0
  join weeks_agg wa
    on wa.agent_id = am.agent_id
  cross join paused_list pl
  order by am.code nulls last, am.name asc;
end $$;

revoke all on function public.agent_bottle_monitor() from public, anon;
grant execute on function public.agent_bottle_monitor() to authenticated;
