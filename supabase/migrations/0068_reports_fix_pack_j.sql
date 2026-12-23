-- 0068_reports_fix_pack_j.sql — Fix Pack J: Reports page & write-off DB fixes (J-A through J-E).
--
-- Applies on top of 0001–0067. Do NOT modify earlier migrations.
--
-- Summary (owner-approved 2026-12-23, all 3 decisions = Option A):
--   J-A (J1, J5, J20) — Include agent_damage_charges in _report_aging_rows() and
--                       report_range() (receivable, receivableRaw, aging charge walk,
--                       perAgent.damageCharges, totals.damageCharges, profit, hasData).
--                       Exclude agents settled <= p_as_of / p_to from receivable,
--                       receivableRaw ("ပိုပေးထားငွေ"), and aging (0065 G1 credit_refund parity).
--                       Remove duplicate ' (ဖျက်ပြီး)' suffix from perAgent.name (J14).
--   J-B (J2)          — Align perAgent.bottles in report_range() with canonical
--                       public.agent_held() (0053): subtract agent_damage_charges.qty
--                       WHERE destroys_bottle (<= p_to) and fleet_events WHERE
--                       kind = 'agent_loss_waived' (<= p_to); zero out if settled <= p_to.
--   J-C (J3, J9)      — Attribute employeePerf bottles, delivery cash, and debt
--                       collections to coalesce(received_by, created_by) (0052/0066, Opt A).
--                       Split physical cash vs direct-to-bank digital payments
--                       (KBZPay/WavePay/Bank) on totals (collectedCash, collectedDigital)
--                       and employeePerf (debtCash, debtDigital, cashTotal).
--   J-D (J1, J4, J10, — Rewrite report_months() with index-friendly date bounds (no
--        J11)           to_char(...) IN (...) full scans) and include agent_damage_charges
--                       in monthly profit (Opt A) + return 'damage' per month.
--                       Make earliestYear global across business tables (not capped by p_to).
--   J-E (J6)          — Add write_offs.client_request_id + unique partial index, extend
--                       z_writeoffs_immutable_columns with client_request_id, and add
--                       atomic idempotent RPC public.create_write_off(p_agent_id,
--                       p_amount, p_note, p_client_request_id) enforcing OM gate,
--                       non-closed/non-archived agent lock, note >= 2 chars, and
--                       writeoff_exceeds_debt (p_amount <= greatest(agent_outstanding, 0),
--                       Opt A) while keeping untouched SQL suite 32 green.

-- =========================================================================
-- J-E (J6) schema: client_request_id + unique partial index on write_offs
-- =========================================================================
alter table public.write_offs
  add column if not exists client_request_id uuid;

create unique index if not exists write_offs_client_request_id_uidx
  on public.write_offs (client_request_id)
  where client_request_id is not null;

drop trigger if exists z_writeoffs_immutable_columns on public.write_offs;
create trigger z_writeoffs_immutable_columns
  before update on public.write_offs
  for each row execute function public.guard_immutable_columns(
    'created_at', 'created_by', 'writeoff_date', 'agent_id', 'client_request_id'
  );

-- =========================================================================
-- J-E (J6): Atomic, idempotent public.create_write_off(...) RPC
--   Enforces OM gate, FOR UPDATE lock on agent row, non-closed/non-archived,
--   amount > 0, note >= 2 chars, and writeoff_exceeds_debt (Opt A).
--   Table triggers still enforce attribution, insert_today, month_lock,
--   note_required, audit_log, and OM notifications.
-- =========================================================================
create or replace function public.create_write_off(
  p_agent_id          uuid,
  p_amount            bigint,
  p_note              text,
  p_client_request_id uuid default null
) returns public.write_offs
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid         uuid := auth.uid();
  v_existing    public.write_offs%rowtype;
  v_agent       public.agents%rowtype;
  v_note        text := btrim(coalesce(p_note, ''));
  v_outstanding bigint;
  v_saved       public.write_offs%rowtype;
begin
  if v_uid is null or not public.is_owner_manager() then
    raise exception 'forbidden: owner or manager only'
      using errcode = '42501';
  end if;

  -- Idempotent replay check before validation/write.
  if p_client_request_id is not null then
    select * into v_existing
      from public.write_offs
     where client_request_id = p_client_request_id;
    if v_existing.id is not null then
      return v_existing;
    end if;
  end if;

  if p_agent_id is null then
    raise exception 'agent_required: ကိုယ်စားလှယ် ရွေးပါ'
      using errcode = 'P0001';
  end if;

  if p_amount is null or p_amount <= 0 then
    raise exception 'invalid_amount: ပမာဏ 0 ထက် ကြီးရပါမယ်'
      using errcode = 'P0001';
  end if;

  if char_length(v_note) < 2 then
    raise exception 'writeoff_note_required: ကြွေးပယ်ဖျက် အကြောင်းရင်း (အနည်းဆုံး ၂ လုံး) ရေးပါ'
      using errcode = 'P0001';
  end if;

  -- Lock agent row so concurrent write-offs serialize cleanly against debt balance.
  select * into v_agent
    from public.agents
   where id = p_agent_id
     for update;
  if v_agent.id is null then
    raise exception 'agent_not_found'
      using errcode = 'P0001';
  end if;
  if v_agent.closed_at is not null then
    raise exception 'agent_closed: cannot record write-off for a closed agent'
      using errcode = 'P0001';
  end if;
  if v_agent.archived_at is not null then
    raise exception 'agent_archived: cannot record write-off for an archived agent'
      using errcode = 'P0001';
  end if;

  -- Option A: block writing off more than the agent's current debt.
  v_outstanding := public.agent_outstanding(p_agent_id);
  if v_outstanding <= 0 or p_amount > v_outstanding then
    raise exception 'writeoff_exceeds_debt: ပယ်ဖျက်ပမာဏသည် ကိုယ်စားလှယ် လက်ရှိကြွေးကျန် (% ကျပ်) ထက် ကျော်လွန်နေပါသည်',
      to_char(greatest(v_outstanding, 0::bigint), 'FM999,999,999,999')
      using errcode = 'P0001';
  end if;

  begin
    insert into public.write_offs (
      agent_id, agent_name, amount, note, client_request_id
    ) values (
      p_agent_id, v_agent.name, p_amount, v_note, p_client_request_id
    )
    returning * into v_saved;
  exception when unique_violation then
    if p_client_request_id is not null then
      select * into v_existing
        from public.write_offs
       where client_request_id = p_client_request_id;
      if v_existing.id is not null then
        return v_existing;
      end if;
    end if;
    raise;
  end;

  return v_saved;
end $$;

revoke all on function public.create_write_off(uuid, bigint, text, uuid) from public, anon;
grant execute on function public.create_write_off(uuid, bigint, text, uuid) to authenticated;

-- =========================================================================
-- J-A (J1, J5): Internal _report_aging_rows(p_as_of)
--   - Includes agent_damage_charges in both balance and charge-date walk
--   - Excludes agents settled <= p_as_of
--   - Remains revoked from public/anon/authenticated
-- =========================================================================
create or replace function public._report_aging_rows(p_as_of date)
returns table (
  agent_key text,
  entry_date date,
  days integer,
  amount bigint,
  bucket text
)
language sql
stable
security definer
set search_path = public
as $$
  with settled as (
    select distinct
           coalesce(st.agent_id::text, 'deleted:' || coalesce(st.agent_name, 'null')) as agent_key
      from public.agent_settlements st
     where st.settle_date <= p_as_of
  ),
  bal as (
    select k.agent_key,
           greatest(0::bigint, sum(k.sales) + sum(k.dmg) - sum(k.coll) - sum(k.paid) - sum(k.wo))::bigint as recv
      from (
        select coalesce(e.agent_id::text, 'deleted:' || coalesce(e.agent_name, 'null')) as agent_key,
               e.amount::bigint as sales,
               0::bigint as dmg,
               e.amount_collected::bigint as coll,
               0::bigint as paid,
               0::bigint as wo
          from public.daily_entries e
         where e.entry_date <= p_as_of
        union all
        select dc.agent_id::text,
               0::bigint,
               dc.total::bigint,
               0::bigint,
               0::bigint,
               0::bigint
          from public.agent_damage_charges dc
         where dc.charge_date <= p_as_of
        union all
        select coalesce(p.agent_id::text, 'deleted:' || coalesce(p.agent_name, 'null')),
               0::bigint,
               0::bigint,
               0::bigint,
               p.amount::bigint,
               0::bigint
          from public.agent_payments p
         where p.payment_date <= p_as_of
        union all
        select coalesce(w.agent_id::text, 'deleted:' || coalesce(w.agent_name, 'null')),
               0::bigint,
               0::bigint,
               0::bigint,
               0::bigint,
               w.amount::bigint
          from public.write_offs w
         where w.writeoff_date <= p_as_of
      ) k
     where not exists (select 1 from settled s where s.agent_key = k.agent_key)
     group by k.agent_key
  ),
  charges as (
    select coalesce(e.agent_id::text, 'deleted:' || coalesce(e.agent_name, 'null')) as agent_key,
           e.entry_date as charge_date,
           e.created_at,
           e.id,
           e.amount::bigint as amt
      from public.daily_entries e
     where e.entry_date <= p_as_of
       and e.amount > 0
    union all
    select dc.agent_id::text as agent_key,
           dc.charge_date as charge_date,
           dc.created_at,
           dc.id,
           dc.total::bigint as amt
      from public.agent_damage_charges dc
     where dc.charge_date <= p_as_of
       and dc.total > 0
  ),
  walk as (
    select b.agent_key,
           c.charge_date,
           c.amt,
           coalesce(
             sum(c.amt) over (
               partition by b.agent_key
               order by c.charge_date desc, c.created_at desc, c.id desc
               rows between unbounded preceding and 1 preceding
             ), 0)::bigint as before_pos,
           b.recv
      from bal b
      join charges c on c.agent_key = b.agent_key
     where b.recv > 0
  )
  select w.agent_key,
         w.charge_date as entry_date,
         (p_as_of - w.charge_date)::integer as days,
         least(w.amt, w.recv - w.before_pos)::bigint as amount,
         case
           when (p_as_of - w.charge_date) <= 30 then 'd30'
           when (p_as_of - w.charge_date) <= 60 then 'd60'
           else 'd60p'
         end as bucket
    from walk w
   where w.amt > 0
     and w.before_pos < w.recv;
$$;

revoke all on function public._report_aging_rows(date) from public, anon, authenticated;

-- =========================================================================
-- J-A + J-B + J-C + J-D: report_range(p_from, p_to)
-- =========================================================================
create or replace function public.report_range(p_from date, p_to date)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_result jsonb;
begin
  if not public.is_owner_manager() then
    raise exception 'owner_manager_only'
      using errcode = '42501';
  end if;

  if p_from is null or p_to is null or p_from > p_to then
    raise exception 'invalid_date_range: ရက်စွဲ အပိုင်းအခြား မမှန်ပါ'
      using errcode = 'P0001';
  end if;

  with groups as (
    select a.id::text as gkey,
           a.name as gname,
           (a.closed_at is not null) as closed,
           false as deleted,
           a.name as sort_name
      from public.agents a
    union all
    select d.gkey,
           coalesce(d.agent_name, '—') as gname,
           true as closed,
           true as deleted,
           coalesce(d.agent_name, '—') as sort_name
      from (
        select distinct
               'deleted:' || coalesce(r.agent_name, 'null') as gkey,
               r.agent_name
          from (
            select agent_name from public.daily_entries
              where agent_id is null and entry_date <= p_to
            union all
            select agent_name from public.write_offs
              where agent_id is null and writeoff_date <= p_to
            union all
            select agent_name from public.agent_payments
              where agent_id is null and payment_date <= p_to
            union all
            select agent_name from public.agent_deposits
              where agent_id is null and deposit_date <= p_to
            union all
            select agent_name from public.agent_settlements
              where agent_id is null and settle_date <= p_to
          ) r
      ) d
  ),
  e_agg as (
    select coalesce(e.agent_id::text, 'deleted:' || coalesce(e.agent_name, 'null')) as gkey,
           sum(e.amount)::bigint as all_sales,
           sum(e.amount_collected)::bigint as all_coll,
           sum(e.delivered_qty - e.returned_qty)::bigint as bottles,
           coalesce(sum(e.amount) filter (where e.entry_date between p_from and p_to), 0)::bigint as r_sales,
           coalesce(sum(e.amount_collected) filter (where e.entry_date between p_from and p_to), 0)::bigint as r_coll
      from public.daily_entries e
     where e.entry_date <= p_to
     group by 1
  ),
  dmg_agg as (
    select dc.agent_id::text as gkey,
           sum(dc.total)::bigint as all_dmg,
           coalesce(sum(dc.total) filter (where dc.charge_date between p_from and p_to), 0)::bigint as r_dmg,
           coalesce(sum(dc.qty) filter (where dc.destroys_bottle), 0)::bigint as dmg_btls
      from public.agent_damage_charges dc
     where dc.charge_date <= p_to
     group by 1
  ),
  waived_agg as (
    select fe.agent_id::text as gkey,
           coalesce(sum(-fe.qty), 0)::bigint as waived_btls
      from public.fleet_events fe
     where fe.agent_id is not null
       and fe.kind = 'agent_loss_waived'
       and fe.event_date <= p_to
     group by 1
  ),
  w_agg as (
    select coalesce(w.agent_id::text, 'deleted:' || coalesce(w.agent_name, 'null')) as gkey,
           sum(w.amount)::bigint as all_wo,
           coalesce(sum(w.amount) filter (where w.writeoff_date between p_from and p_to), 0)::bigint as r_wo
      from public.write_offs w
     where w.writeoff_date <= p_to
     group by 1
  ),
  p_agg as (
    select coalesce(p.agent_id::text, 'deleted:' || coalesce(p.agent_name, 'null')) as gkey,
           sum(p.amount)::bigint as all_paid,
           coalesce(sum(p.amount) filter (where p.payment_date between p_from and p_to), 0)::bigint as r_paid,
           coalesce(sum(p.amount) filter (
             where p.payment_date between p_from and p_to
               and coalesce(nullif(lower(btrim(p.method)), ''), 'cash') = 'cash'
           ), 0)::bigint as r_paid_cash,
           coalesce(sum(p.amount) filter (
             where p.payment_date between p_from and p_to
               and coalesce(nullif(lower(btrim(p.method)), ''), 'cash') <> 'cash'
           ), 0)::bigint as r_paid_digital
      from public.agent_payments p
     where p.payment_date <= p_to
     group by 1
  ),
  d_agg as (
    select coalesce(d.agent_id::text, 'deleted:' || coalesce(d.agent_name, 'null')) as gkey,
           sum(d.amount)::bigint as dep_total
      from public.agent_deposits d
     where d.deposit_date <= p_to
     group by 1
  ),
  s_one as (
    select distinct on (s.gkey) s.gkey, s.settle_date, s.forfeiture_income, s.net_refund
      from (
        select coalesce(st.agent_id::text, 'deleted:' || coalesce(st.agent_name, 'null')) as gkey,
               st.settle_date, st.forfeiture_income, st.net_refund, st.created_at
          from public.agent_settlements st
         where st.settle_date <= p_to
      ) s
     order by s.gkey, s.settle_date asc, s.created_at asc
  ),
  per_agent as (
    select g.gkey,
           g.gname,
           g.closed,
           g.deleted,
           coalesce(e.r_sales, 0)::bigint as sales,
           coalesce(dm.r_dmg, 0)::bigint as damage_charges,
           (coalesce(e.r_coll, 0) + coalesce(p.r_paid_cash, 0))::bigint as collected_cash,
           coalesce(p.r_paid_digital, 0)::bigint as collected_digital,
           (coalesce(e.r_coll, 0) + coalesce(p.r_paid, 0))::bigint as collected,
           coalesce(w.r_wo, 0)::bigint as write_off,
           case when s.gkey is not null then 0::bigint
                else greatest(0::bigint,
                  coalesce(e.all_sales, 0) + coalesce(dm.all_dmg, 0)
                  - coalesce(e.all_coll, 0) - coalesce(p.all_paid, 0) - coalesce(w.all_wo, 0)
                )::bigint
           end as receivable,
           case when s.gkey is not null then 0::bigint
                else (
                  coalesce(e.all_sales, 0) + coalesce(dm.all_dmg, 0)
                  - coalesce(e.all_coll, 0) - coalesce(p.all_paid, 0) - coalesce(w.all_wo, 0)
                )::bigint
           end as receivable_raw,
           case when s.gkey is not null then 0::bigint
                else (
                  coalesce(e.bottles, 0) - coalesce(dm.dmg_btls, 0) - coalesce(wa.waived_btls, 0)
                )::bigint
           end as bottles,
           case when s.gkey is not null then 0::bigint else coalesce(d.dep_total, 0)::bigint end as deposit,
           case when s.gkey is not null and s.settle_date between p_from and p_to
                then s.forfeiture_income::bigint else 0::bigint end as forfeiture_r,
           case when s.gkey is not null and s.settle_date between p_from and p_to
                then s.net_refund::bigint else 0::bigint end as refund_r
      from groups g
      left join e_agg      e  on e.gkey  = g.gkey
      left join dmg_agg    dm on dm.gkey = g.gkey
      left join waived_agg wa on wa.gkey = g.gkey
      left join w_agg      w  on w.gkey  = g.gkey
      left join p_agg      p  on p.gkey  = g.gkey
      left join d_agg      d  on d.gkey  = g.gkey
      left join s_one      s  on s.gkey  = g.gkey
  ),
  totals as (
    select coalesce(sum(sales), 0)::bigint as sales,
           coalesce(sum(damage_charges), 0)::bigint as damage_charges,
           coalesce(sum(collected), 0)::bigint as collected,
           coalesce(sum(collected_cash), 0)::bigint as collected_cash,
           coalesce(sum(collected_digital), 0)::bigint as collected_digital,
           coalesce(sum(write_off), 0)::bigint as write_offs,
           coalesce(sum(receivable), 0)::bigint as receivable,
           coalesce(sum(receivable_raw), 0)::bigint as receivable_raw,
           coalesce(sum(deposit), 0)::bigint as deposit_liability,
           coalesce(sum(forfeiture_r), 0)::bigint as forfeiture_income,
           coalesce(sum(refund_r), 0)::bigint as refunds
      from per_agent
  ),
  cat as (
    select coalesce(c.name, 'အမျိုးအစား မသတ်မှတ်') as name,
           sum(x.amount)::bigint as total,
           min(x.expense_date) as first_date,
           min(x.created_at) as first_created
      from public.expenses x
      left join public.expense_categories c on c.id = x.category_id
     where x.expense_date between p_from and p_to
     group by 1
  ),
  cat_json as (
    select coalesce(
             jsonb_agg(jsonb_build_object('name', name, 'total', total)
                       order by total desc, first_date asc, first_created asc),
             '[]'::jsonb) as by_category,
           coalesce(sum(total), 0)::bigint as expense_total
      from cat
  ),
  payroll as (
    select coalesce(sum(base + bonus), 0)::bigint as total
      from public.payroll_runs
     where month between to_char(p_from, 'YYYY-MM') and to_char(p_to, 'YYYY-MM')
  ),
  aging_rows as (
    select r.agent_key, r.entry_date, r.days, r.amount, r.bucket,
           case when g.deleted then g.gname || ' (ဖျက်ပြီး)' else g.gname end as gname
      from public._report_aging_rows(p_to) r
      join groups g on g.gkey = r.agent_key
  ),
  aging_json as (
    select coalesce(sum(amount) filter (where bucket = 'd30'), 0)::bigint as d30,
           coalesce(sum(amount) filter (where bucket = 'd60'), 0)::bigint as d60,
           coalesce(sum(amount) filter (where bucket = 'd60p'), 0)::bigint as d60p,
           coalesce(
             jsonb_agg(jsonb_build_object(
                         'bucket', bucket,
                         'agent', gname,
                         'date', to_char(entry_date, 'YYYY-MM-DD'),
                         'days', greatest(0, days),
                         'amount', amount)
                       order by days desc, amount desc, gname asc, entry_date desc),
             '[]'::jsonb) as rows
      from aging_rows
  ),
  per_agent_json as (
    select coalesce(
             jsonb_agg(jsonb_build_object(
                         'id', gkey,
                         'name', gname,
                         'closed', closed,
                         'deleted', deleted,
                         'sales', sales,
                         'damageCharges', damage_charges,
                         'collected', collected,
                         'writeOff', write_off,
                         'receivable', receivable,
                         'receivableRaw', receivable_raw,
                         'bottles', bottles,
                         'deposit', deposit)
                       order by receivable desc, gname asc),
             '[]'::jsonb) as per_agent
      from per_agent
  ),
  -- J-C (Opt A): attribute bottles, delivery cash, and debt collections to
  -- coalesce(received_by, created_by); split physical cash vs digital.
  emp as (
    select coalesce(e.received_by, e.created_by) as uid,
           0 as src,
           e.entry_date as d,
           e.created_at as ca,
           e.delivered_qty::bigint as bottles,
           e.amount_collected::bigint as cash,
           0::bigint as debt_cash,
           0::bigint as debt_digital
      from public.daily_entries e
     where coalesce(e.received_by, e.created_by) is not null
       and e.entry_date between p_from and p_to
    union all
    select coalesce(p.received_by, p.created_by) as uid,
           1 as src,
           p.payment_date as d,
           p.created_at as ca,
           0::bigint as bottles,
           0::bigint as cash,
           case when coalesce(nullif(lower(btrim(p.method)), ''), 'cash') = 'cash'
                then p.amount::bigint else 0::bigint end as debt_cash,
           case when coalesce(nullif(lower(btrim(p.method)), ''), 'cash') <> 'cash'
                then p.amount::bigint else 0::bigint end as debt_digital
      from public.agent_payments p
     where coalesce(p.received_by, p.created_by) is not null
       and p.payment_date between p_from and p_to
  ),
  emp_first as (
    select distinct on (uid) uid, src, d, ca
      from emp
     order by uid, src, d, ca
  ),
  emp_agg as (
    select e.uid,
           sum(e.bottles)::bigint as bottles,
           sum(e.cash)::bigint as cash,
           sum(e.debt_cash)::bigint as debt_cash,
           sum(e.debt_digital)::bigint as debt_digital,
           sum(e.debt_cash + e.debt_digital)::bigint as debt_collected,
           sum(e.cash + e.debt_cash)::bigint as cash_total,
           sum(e.cash + e.debt_cash + e.debt_digital)::bigint as total,
           f.src as f_src, f.d as f_d, f.ca as f_ca
      from emp e
      join emp_first f on f.uid = e.uid
     group by e.uid, f.src, f.d, f.ca
  ),
  emp_json as (
    select coalesce(
             jsonb_agg(jsonb_build_object(
                         'id', uid,
                         'bottles', bottles,
                         'cash', cash,
                         'debtCash', debt_cash,
                         'debtDigital', debt_digital,
                         'debtCollected', debt_collected,
                         'cashTotal', cash_total,
                         'total', total)
                       order by total desc, f_src asc, f_d asc, f_ca asc),
             '[]'::jsonb) as employee_perf
      from emp_agg
  ),
  wo_json as (
    select coalesce(
             jsonb_agg(jsonb_build_object(
                         'id', w.id,
                         'agent_id', w.agent_id,
                         'agent_name', w.agent_name,
                         'writeoff_date', to_char(w.writeoff_date, 'YYYY-MM-DD'),
                         'amount', w.amount,
                         'note', w.note,
                         'created_by', w.created_by,
                         'created_at', w.created_at)
                       order by w.writeoff_date desc, w.created_at desc, w.id desc),
             '[]'::jsonb) as range_write_offs
      from public.write_offs w
     where w.writeoff_date between p_from and p_to
  )
  select jsonb_build_object(
    'sales', t.sales,
    'damageCharges', t.damage_charges,
    'collected', t.collected,
    'collectedCash', t.collected_cash,
    'collectedDigital', t.collected_digital,
    'writeOffs', t.write_offs,
    'expenseTotal', cj.expense_total,
    'byCategory', cj.by_category,
    'payroll', pr.total,
    'profit', t.sales + t.forfeiture_income + t.damage_charges - cj.expense_total - pr.total - t.write_offs,
    'forfeitureIncome', t.forfeiture_income,
    'refunds', t.refunds,
    'depositLiability', t.deposit_liability,
    'receivable', t.receivable,
    'receivableRaw', t.receivable_raw,
    'aging', jsonb_build_object('d30', aj.d30, 'd60', aj.d60, 'd60p', aj.d60p),
    'agingRows', aj.rows,
    'perAgent', pj.per_agent,
    'employeePerf', ej.employee_perf,
    'rangeWriteOffs', wj.range_write_offs,
    'hasData', (
      exists (select 1 from public.daily_entries where entry_date <= p_to)
      or exists (select 1 from public.agent_damage_charges where charge_date <= p_to)
      or exists (select 1 from public.expenses where expense_date between p_from and p_to)
      or exists (select 1 from public.agent_payments where payment_date <= p_to)
      or exists (select 1 from public.write_offs where writeoff_date <= p_to)
      or exists (select 1 from public.payroll_runs
                 where month between to_char(p_from, 'YYYY-MM') and to_char(p_to, 'YYYY-MM'))
      or exists (select 1 from public.agent_deposits where deposit_date <= p_to)
      or exists (select 1 from public.agent_settlements where settle_date <= p_to)
    ),
    -- J-D (J11): global earliest business year (not truncated by p_to).
    'earliestYear', nullif(
      least(
        coalesce((select extract(year from min(entry_date))::int from public.daily_entries), 9999),
        coalesce((select extract(year from min(expense_date))::int from public.expenses), 9999),
        coalesce((select extract(year from min(payment_date))::int from public.agent_payments), 9999),
        coalesce((select extract(year from min(charge_date))::int from public.agent_damage_charges), 9999),
        coalesce((select extract(year from min(deposit_date))::int from public.agent_deposits), 9999)
      ),
      9999
    )
  ) into v_result
  from totals t, cat_json cj, payroll pr, aging_json aj, per_agent_json pj,
       emp_json ej, wo_json wj;

  return v_result;
end $$;

revoke all on function public.report_range(date, date) from public, anon;
grant execute on function public.report_range(date, date) to authenticated;

-- =========================================================================
-- J-D (J1, J10): report_months(p_from_month, p_months, p_cap, p_exp_cap)
--   - Index-friendly date range bounds (replaces to_char(...) IN (...))
--   - Includes agent_damage_charges in profit (Opt A) and returns 'damage'
-- =========================================================================
create or replace function public.report_months(
  p_from_month text,
  p_months integer,
  p_cap date,
  p_exp_cap date
)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_start_date date;
  v_end_date   date;
  v_sales_cap  date;
  v_exp_cap    date;
  v_start_ym   text;
  v_end_ym     text;
  v_result     jsonb;
begin
  if not public.is_owner_manager() then
    raise exception 'owner_manager_only'
      using errcode = '42501';
  end if;
  if p_months is null or p_months < 1 or p_months > 60 then
    raise exception 'invalid_months'
      using errcode = 'P0001';
  end if;
  if p_from_month is null or p_from_month !~ '^\d{4}-\d{2}$' then
    raise exception 'invalid_month'
      using errcode = 'P0001';
  end if;

  v_start_date := (p_from_month || '-01')::date;
  v_end_date   := (v_start_date + make_interval(months => p_months) - interval '1 day')::date;
  v_sales_cap  := least(coalesce(p_cap, v_end_date), v_end_date);
  v_exp_cap    := least(coalesce(p_exp_cap, v_end_date), v_end_date);
  v_start_ym   := to_char(v_start_date, 'YYYY-MM');
  v_end_ym     := to_char(v_end_date, 'YYYY-MM');

  with months as (
    select to_char(v_start_date + make_interval(months => i), 'YYYY-MM') as m,
           i
      from generate_series(0, p_months - 1) as i
  ),
  sales_m as (
    select to_char(e.entry_date, 'YYYY-MM') as m, sum(e.amount)::bigint as total
      from public.daily_entries e
     where e.entry_date >= v_start_date
       and e.entry_date <= v_sales_cap
     group by 1
  ),
  dmg_m as (
    select to_char(dc.charge_date, 'YYYY-MM') as m, sum(dc.total)::bigint as total
      from public.agent_damage_charges dc
     where dc.charge_date >= v_start_date
       and dc.charge_date <= v_sales_cap
     group by 1
  ),
  exp_m as (
    select to_char(x.expense_date, 'YYYY-MM') as m, sum(x.amount)::bigint as total
      from public.expenses x
     where x.expense_date >= v_start_date
       and x.expense_date <= v_exp_cap
     group by 1
  ),
  pay_m as (
    select r.month as m, sum(r.base + r.bonus)::bigint as total
      from public.payroll_runs r
     where r.month >= v_start_ym
       and r.month <= v_end_ym
     group by 1
  ),
  wo_m as (
    select to_char(w.writeoff_date, 'YYYY-MM') as m, sum(w.amount)::bigint as total
      from public.write_offs w
     where w.writeoff_date >= v_start_date
       and w.writeoff_date <= v_sales_cap
     group by 1
  ),
  forf_m as (
    select to_char(s.settle_date, 'YYYY-MM') as m, sum(s.forfeiture_income)::bigint as total
      from public.agent_settlements s
     where s.settle_date >= v_start_date
       and s.settle_date <= v_sales_cap
     group by 1
  )
  select coalesce(
           jsonb_agg(jsonb_build_object(
                       'month', mo.m,
                       'sales', coalesce(sm.total, 0),
                       'damage', coalesce(dm.total, 0),
                       'costs', coalesce(em.total, 0) + coalesce(pm.total, 0)
                                + coalesce(wm.total, 0),
                       'profit', coalesce(sm.total, 0) + coalesce(fm.total, 0) + coalesce(dm.total, 0)
                                 - (coalesce(em.total, 0) + coalesce(pm.total, 0)
                                    + coalesce(wm.total, 0)))
                     order by mo.i),
           '[]'::jsonb)
    into v_result
    from months mo
    left join sales_m sm on sm.m = mo.m
    left join dmg_m   dm on dm.m = mo.m
    left join exp_m   em on em.m = mo.m
    left join pay_m   pm on pm.m = mo.m
    left join wo_m    wm on wm.m = mo.m
    left join forf_m  fm on fm.m = mo.m;

  return v_result;
end $$;

revoke all on function public.report_months(text, integer, date, date) from public, anon;
grant execute on function public.report_months(text, integer, date, date) to authenticated;

-- =========================================================================
-- J-A: report_aging(p_as_of) — delegates to updated _report_aging_rows()
-- =========================================================================
create or replace function public.report_aging(p_as_of date)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_result jsonb;
begin
  if not public.is_owner_manager() then
    raise exception 'owner_manager_only'
      using errcode = '42501';
  end if;

  select jsonb_build_object(
    'd30', coalesce(sum(amount) filter (where bucket = 'd30'), 0)::bigint,
    'd60', coalesce(sum(amount) filter (where bucket = 'd60'), 0)::bigint,
    'd60p', coalesce(sum(amount) filter (where bucket = 'd60p'), 0)::bigint
  ) into v_result
  from public._report_aging_rows(p_as_of);

  return v_result;
end $$;

revoke all on function public.report_aging(date) from public, anon;
grant execute on function public.report_aging(date) to authenticated;
