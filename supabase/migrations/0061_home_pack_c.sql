-- 0061_home_pack_c.sql — Home Pack C: Owner Attention & Receivable Summary RPC.
--
-- Adds ONE read-only SECURITY DEFINER RPC:
--   public.home_attention_counts()
--     - Gate: public.is_owner_manager() else SQLSTATE 42501.
--     - Returns ONE row:
--         * unhanded_count   integer  -- staff/manager/co_owner (NEVER owner)
--                                     -- with today's expected cash > 0 and no
--                                     -- cash_handovers row OR received <> expected.
--                                     -- Expected cash = daily_entries.amount_collected
--                                     -- + agent_payments.amount, both attributed via
--                                     -- coalesce(received_by, created_by) (mirrors
--                                     -- HandoverPage & send_daily_digest()).
--         * open_disputes    integer  -- public.disputes rows with status = 'open'.
--         * today_events     integer  -- today (Asia/Yangon) count of:
--                                     --   audit_log update/delete on daily_entries,
--                                     --   agent_payments, expenses
--                                     -- + audit_log delete on month_locks
--                                     -- + write_offs rows created today.
--         * total_receivable bigint   -- factory-wide receivable, set-based
--                                     -- exact equivalent of SUM(agent_outstanding())
--                                     -- across public.agents (mirrors 0058 digest).
--         * overdue60_amount bigint   -- sum of outstanding for agents with
--                                     -- outstanding > 0 and oldest unpaid entry
--                                     -- (delivered_qty * unit_price > amount_collected)
--                                     -- older than 60 days (< today - 60).
--
-- Performance:
--   - Uses daily_entries_date_created_idx, agent_payments_date_created_idx,
--     handover_date_idx, audit_log_created_idx, and disputes partial index.
--   - Single-pass set-based GROUP BY CTEs for receivable & overdue60 (zero
--     per-agent scalar function calls).
--   - NEVER calls data_quality_scan() or agent_bottle_monitor().
--
-- Untouched:
--   - audit_log remains strictly insert-only.
--   - agent_outstanding(), bottle_stock_summary(), agent_bottle_monitor(),
--     and all existing triggers/tables are untouched.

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
  v_day_start        timestamptz := (v_today::timestamp at time zone 'Asia/Yangon');
  v_day_end          timestamptz := ((v_today + 1)::timestamp at time zone 'Asia/Yangon');
  v_unhanded         integer := 0;
  v_open_disputes    integer := 0;
  v_audit_events     integer := 0;
  v_writeoff_events  integer := 0;
  v_total_receivable bigint  := 0;
  v_overdue60_amount bigint  := 0;
begin
  if not public.is_owner_manager() then
    raise exception 'home_attention_counts: not allowed'
      using errcode = '42501';
  end if;

  -- 1. Unhanded / mismatched cash handovers today (Asia/Yangon):
  --    Mirrors HandoverPage & send_daily_digest() (0058):
  --    role in ('staff', 'manager', 'co_owner') — NEVER primary 'owner'.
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

  -- 3. Today's (Yangon) edits/deletes on core money tables + month_locks
  --    unlocks (deletes) + write_offs created today.
  --    Bounded with [v_day_start, v_day_end) so audit_log_created_idx is used.
  select count(*)::integer
    into v_audit_events
    from public.audit_log a
   where a.created_at >= v_day_start
     and a.created_at <  v_day_end
     and (
       (a.table_name in ('daily_entries', 'agent_payments', 'expenses')
        and a.action in ('update', 'delete'))
       or (a.table_name = 'month_locks' and a.action = 'delete')
     );

  select count(*)::integer
    into v_writeoff_events
    from public.write_offs w
   where w.created_at >= v_day_start
     and w.created_at <  v_day_end;

  -- 4 & 5. Factory-wide total_receivable (exact set-based equivalent of
  --        SUM(agent_outstanding(a.id)) across public.agents, matching 0058
  --        send_daily_digest()) AND overdue60_amount (agents with outstanding > 0
  --        and min(entry_date of unpaid entries) < today - 60).
  with ent as (
    select e.agent_id,
           sum(e.delivered_qty::bigint * e.unit_price - e.amount_collected)::bigint as ent_bal,
           min(e.entry_date) filter (
             where e.delivered_qty::bigint * e.unit_price > e.amount_collected
           ) as min_unpaid_date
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
           sum(d.total)::bigint as dmg_sum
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
           ent.min_unpaid_date
      from public.agents a
      left join ent on ent.agent_id = a.id
      left join pay on pay.agent_id = a.id
      left join wo  on wo.agent_id  = a.id
      left join dmg on dmg.agent_id = a.id
  )
  select coalesce(sum(pa.outstanding), 0)::bigint,
         coalesce(
           sum(pa.outstanding) filter (
             where pa.outstanding > 0
               and pa.min_unpaid_date < (v_today - 60)
           ),
           0
         )::bigint
    into v_total_receivable, v_overdue60_amount
    from per_agent pa;

  return query
  select
    v_unhanded,
    v_open_disputes,
    (v_audit_events + v_writeoff_events)::integer,
    v_total_receivable,
    v_overdue60_amount;
end $$;

revoke all on function public.home_attention_counts() from public, anon;
grant execute on function public.home_attention_counts() to authenticated;
