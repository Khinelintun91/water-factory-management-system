-- 0062_home_fix_pack_d.sql — Home Fix Pack D (Audit fixes D1, D3, D5).
--
-- Replaces public.home_attention_counts() internals ONLY (exact same
-- signature, 5 return columns/types, SECURITY DEFINER, grants, and
-- is_owner_manager() 42501 gate as migration 0061):
--
--   D1 (HIGH) — FIFO-correct overdue60_amount:
--     Replaces 0061's min(entry_date) heuristic with single-pass FIFO aging
--     using the exact same balance terms as agent_outstanding() /
--     total_receivable:
--       * For each agent, old_charges = net unpaid delivery balance on
--         entry_date < (today - 60) PLUS agent_damage_charges.total on
--         charge_date < (today - 60).
--       * fifo_credits = all-time agent_payments.amount + all-time
--         write_offs.amount + any direct delivery over-collection on
--         entry_date >= (today - 60).
--       * Applied oldest-first (FIFO):
--           agent_overdue60 = least(
--             greatest(outstanding, 0),
--             greatest(old_charges - fifo_credits, 0)
--           )
--       * overdue60_amount = SUM(agent_overdue60) across public.agents.
--     Fixes both false positives (paid-off historical credit entries no
--     longer age brand-new deliveries) and false negatives (damage-charge-
--     only overdue debt is now aged by charge_date).
--     total_receivable's formula is UNCHANGED (exact SUM(agent_outstanding())).
--
--   D3 (MEDIUM) — unhanded_count alignment with HandoverPage (option b):
--     Counts any staff/manager/co_owner (active OR deactivated today) with
--     today's cash > 0 and no cash_handovers row OR received <> expected.
--     Primary 'owner' NEVER counts as unhanded. HandoverPage is updated in
--     the same pack so deactivated-today cash holders get a settleable card.
--
--   D5 (LOW-MEDIUM) — today_events via single indexed audit_log scan:
--     Counts write_offs via audit_log (table_name = 'write_offs' and action
--     in ('insert', 'update', 'delete')) alongside daily_entries /
--     agent_payments / expenses ('update', 'delete') and month_locks
--     ('delete'), bounded by Yangon [v_day_start, v_day_end) using
--     audit_log_created_idx. Same-day-deleted write-offs stay visible and
--     counted, matching /history?filter=today-events 1:1.
--
-- Untouched:
--   - audit_log remains strictly insert-only.
--   - agent_outstanding(), bottle_stock_summary(), agent_bottle_monitor(),
--     and all existing tables/triggers are untouched.

create or replace function public.home_attention_counts()
returns table (
  unhanded_count   integer,
  open_disputes    integer,
  today_events     integer,
  total_receivable bigint,
  overdue60_amount bigint
)
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_today            date := (now() at time zone 'Asia/Yangon')::date;
  v_cutoff           date := v_today - 60;
  v_day_start        timestamptz := (v_today::timestamp at time zone 'Asia/Yangon');
  v_day_end          timestamptz := ((v_today + 1)::timestamp at time zone 'Asia/Yangon');
  v_unhanded         integer := 0;
  v_open_disputes    integer := 0;
  v_today_events     integer := 0;
  v_total_receivable bigint  := 0;
  v_overdue60_amount bigint  := 0;
begin
  if not public.is_owner_manager() then
    raise exception 'home_attention_counts: not allowed'
      using errcode = '42501';
  end if;

  -- 1. Unhanded / mismatched cash handovers today (Asia/Yangon):
  --    Mirrors HandoverPage (Pack D option b) & send_daily_digest() (0058):
  --    role in ('staff', 'manager', 'co_owner') — active OR deactivated today
  --    with cash/handover — and NEVER primary 'owner'.
  --    Uses daily_entries_date_created_idx, agent_payments_date_created_idx,
  --    and handover_date_idx.
  with rec_cash as (
    select x.holder_id, sum(x.amt)::bigint as exp_cash
      from (
        select coalesce(e.received_by, e.created_by) as holder_id,
               e.amount_collected::bigint as amt
          from public.daily_entries e
         where e.entry_date = v_today
           and e.amount_collected > 0
        union all
        select coalesce(p.received_by, p.created_by) as holder_id,
               p.amount::bigint as amt
          from public.agent_payments p
         where p.payment_date = v_today
           and p.amount > 0
      ) x
     where x.holder_id is not null
     group by x.holder_id
  ),
  ho as (
    select h.employee_id, h.received
      from public.cash_handovers h
     where h.handover_date = v_today
  ),
  joined as (
    select coalesce(rc.holder_id, ho.employee_id) as emp_id,
           coalesce(rc.exp_cash, 0)::bigint as exp_cash,
           ho.received as rec_cash
      from rec_cash rc
      full outer join ho on ho.employee_id = rc.holder_id
  )
  select count(*)::integer
    into v_unhanded
    from joined j
    join public.profiles pr on pr.id = j.emp_id
   where pr.role in ('staff', 'manager', 'co_owner')
     and (
       (j.rec_cash is null and j.exp_cash > 0)
       or (j.rec_cash is not null and j.rec_cash <> j.exp_cash)
     );

  -- 2. Open agent disputes.
  select count(*)::integer
    into v_open_disputes
    from public.disputes d
   where d.status = 'open';

  -- 3. Today's (Yangon) audit events matching /history?filter=today-events:
  --    edits/deletes on core money tables + month_locks unlocks (deletes)
  --    + write_offs insert/update/delete (so same-day-deleted write-offs
  --    stay counted and match HistoryPage 1:1).
  --    Single range scan on audit_log_created_idx via [v_day_start, v_day_end).
  select count(*)::integer
    into v_today_events
    from public.audit_log a
   where a.created_at >= v_day_start
     and a.created_at <  v_day_end
     and (
       (a.table_name in ('daily_entries', 'agent_payments', 'expenses')
        and a.action in ('update', 'delete'))
       or (a.table_name = 'month_locks' and a.action = 'delete')
       or (a.table_name = 'write_offs'  and a.action in ('insert', 'update', 'delete'))
     );

  -- 4 & 5. Factory-wide total_receivable (exact set-based equivalent of
  --        SUM(agent_outstanding(a.id)) across public.agents, unchanged from
  --        0061 & 0058) AND FIFO-aged overdue60_amount (only the unpaid
  --        portion of charges strictly older than 60 days after applying
  --        payments + write-offs oldest-first, including damage charges aged
  --        by charge_date).
  with ent as (
    select e.agent_id,
           sum(e.delivered_qty::bigint * e.unit_price - e.amount_collected)::bigint as ent_bal,
           coalesce(
             sum(e.delivered_qty::bigint * e.unit_price - e.amount_collected)
               filter (where e.entry_date < v_cutoff),
             0
           )::bigint as old_bal,
           coalesce(
             sum(greatest(0::bigint, e.amount_collected::bigint - e.delivered_qty::bigint * e.unit_price))
               filter (where e.entry_date >= v_cutoff),
             0
           )::bigint as recent_overpay
      from public.daily_entries e
     where e.agent_id is not null
     group by e.agent_id
  ),
  pay as (
    select p.agent_id,
           sum(p.amount)::bigint as pay_sum
      from public.agent_payments p
     where p.agent_id is not null
     group by p.agent_id
  ),
  wo as (
    select w.agent_id,
           sum(w.amount)::bigint as wo_sum
      from public.write_offs w
     where w.agent_id is not null
     group by w.agent_id
  ),
  dmg as (
    select d.agent_id,
           sum(d.total)::bigint as dmg_sum,
           coalesce(
             sum(d.total) filter (where d.charge_date < v_cutoff),
             0
           )::bigint as old_dmg
      from public.agent_damage_charges d
     where d.agent_id is not null
     group by d.agent_id
  ),
  per_agent as (
    select a.id,
           (
             coalesce(ent.ent_bal, 0)
             - coalesce(pay.pay_sum, 0)
             - coalesce(wo.wo_sum, 0)
             + coalesce(dmg.dmg_sum, 0)
           )::bigint as outstanding,
           (
             coalesce(ent.old_bal, 0)
             + coalesce(dmg.old_dmg, 0)
           )::bigint as old_charges,
           (
             coalesce(pay.pay_sum, 0)
             + coalesce(wo.wo_sum, 0)
             + coalesce(ent.recent_overpay, 0)
           )::bigint as fifo_credits
      from public.agents a
      left join ent on ent.agent_id = a.id
      left join pay on pay.agent_id = a.id
      left join wo  on wo.agent_id  = a.id
      left join dmg on dmg.agent_id = a.id
  )
  select coalesce(sum(pa.outstanding), 0)::bigint,
         coalesce(
           sum(
             least(
               greatest(pa.outstanding, 0::bigint),
               greatest(pa.old_charges - pa.fifo_credits, 0::bigint)
             )
           ),
           0
         )::bigint
    into v_total_receivable, v_overdue60_amount
    from per_agent pa;

  return query
  select
    v_unhanded,
    v_open_disputes,
    v_today_events,
    v_total_receivable,
    v_overdue60_amount;
end $$;

revoke all on function public.home_attention_counts() from public, anon;
grant execute on function public.home_attention_counts() to authenticated;
