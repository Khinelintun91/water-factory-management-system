-- 0064_payments_fix_pack_f.sql — Fix Pack F: Payments + Collections DB fixes (M1–M8).
--
-- Applies on top of 0001–0063. Do NOT modify earlier migrations.
--
-- Summary:
--   M1 (P2, P18)  — Rewrite public.collections_summary(p_from, p_to) set-based
--                   (single-pass GROUP BY CTEs over daily_entries, agent_payments,
--                   write_offs, and agent_damage_charges — NO per-agent
--                   agent_outstanding() loop in any mode). Adds `damage_charges`
--                   output column; bounded-range outstanding includes damage
--                   charges by charge_date; all-time outstanding matches
--                   agent_outstanding() term for term.
--   M2 (P9)       — Payments idempotency & cross-staff duplicate check: add
--                   agent_payments.client_request_id uuid + UNIQUE partial index,
--                   extend create_standalone_payment() with trailing
--                   p_client_request_id uuid default null, and add
--                   check_recent_duplicate_payment_any(p_agent_id, p_amount,
--                   p_payment_date) (15-min window across all staff, matching
--                   both single rows and split pairs; returns no ids/notes).
--   M3 (P6)       — New atomic RPC public.delete_agent_payment(p_payment_id,
--                   p_reason): enforces staff+, entry-linked immutability,
--                   Rule A, same-day (Asia/Yangon), month-lock, reason >= 2
--                   chars, and non-OM credit_limit, then stamps change_reason
--                   and deletes in ONE transaction.
--   M4 (P12)      — Split-pair identity: add agent_payments.pair_id uuid +
--                   partial index; create_standalone_payment() sets the same
--                   pair_id on both rows when a payment splits into old_debt +
--                   regular (null on single-kind payments).
--   M5 (P13)      — payments_before_write(): kind becomes immutable on UPDATE
--                   (plus client_request_id / pair_id immutability), preserving
--                   every existing 0059 check verbatim.
--   M6 (P14)      — zzz_payments_change_reason (guard_payment_change_reason):
--                   UPDATE and DELETE require trimmed change_reason length >= 2
--                   (preserving edit_daily_entry & cascade exemptions).
--   M7 (P16)      — notify_on_payment_change(): on standalone payment UPDATE or
--                   DELETE, also send an agent-side receipt notification to the
--                   linked active agent user (before->after amounts on edit;
--                   cancellation wording on delete) while preserving OM notices.
--   M8 (P17, P18) — Add agent_payments_created_desc_idx (created_at desc, id desc)
--                   and agent_payments_date_created_desc_idx (payment_date desc,
--                   created_at desc, id desc), keeping 0060's index intact.

-- =========================================================================
-- M8 (P17, P18): Descending indexes matching Payments & Collections ORDER BY
-- =========================================================================

create index if not exists agent_payments_created_desc_idx
  on public.agent_payments (created_at desc, id desc);

create index if not exists agent_payments_date_created_desc_idx
  on public.agent_payments (payment_date desc, created_at desc, id desc);

-- =========================================================================
-- M2 (P9) + M4 (P12) schema: client_request_id + pair_id on agent_payments
-- =========================================================================

alter table public.agent_payments
  add column if not exists client_request_id uuid,
  add column if not exists pair_id uuid;

create unique index if not exists agent_payments_client_request_id_uidx
  on public.agent_payments (client_request_id)
  where client_request_id is not null;

create index if not exists agent_payments_pair_id_idx
  on public.agent_payments (pair_id)
  where pair_id is not null;

-- =========================================================================
-- M1 (P2, P18): Set-based rewrite of public.collections_summary(date, date)
--   Drop old 6-column return signature first so we can add damage_charges.
-- =========================================================================

drop function if exists public.collections_summary(date, date);

create or replace function public.collections_summary(
  p_from date default null,
  p_to   date default null
)
returns table(
  agent_id       uuid,
  sales          bigint,
  cash           bigint,
  payments       bigint,
  write_offs     bigint,
  damage_charges bigint,
  outstanding    bigint
)
language plpgsql
stable
security definer
set search_path = public
as $$
begin
  if not public.is_owner_manager() then
    raise exception 'forbidden'
      using errcode = '42501';
  end if;

  -- Single-pass set-based aggregation over all 4 money tables.
  -- In all-time mode (p_from IS NULL AND p_to IS NULL), `outstanding` matches
  -- public.agent_outstanding(a.id) (0042) term for term:
  --   sum(delivered_qty::bigint * unit_price - amount_collected)
  --   - sum(agent_payments.amount)
  --   - sum(write_offs.amount)
  --   + sum(agent_damage_charges.total)
  -- In bounded mode, all four components (including damage charges by
  -- charge_date) are filtered to [p_from, p_to].
  return query
  with ent as (
    select en.agent_id,
           sum(en.amount)::bigint as sales,
           sum(en.amount_collected)::bigint as cash,
           sum(en.delivered_qty::bigint * en.unit_price - en.amount_collected)::bigint as due_net
      from public.daily_entries en
     where en.agent_id is not null
       and (p_from is null or en.entry_date >= p_from)
       and (p_to   is null or en.entry_date <= p_to)
     group by en.agent_id
  ),
  pay as (
    select pm.agent_id,
           sum(pm.amount)::bigint as pay
      from public.agent_payments pm
     where pm.agent_id is not null
       and (p_from is null or pm.payment_date >= p_from)
       and (p_to   is null or pm.payment_date <= p_to)
     group by pm.agent_id
  ),
  wo as (
    select w.agent_id,
           sum(w.amount)::bigint as wo
      from public.write_offs w
     where w.agent_id is not null
       and (p_from is null or w.writeoff_date >= p_from)
       and (p_to   is null or w.writeoff_date <= p_to)
     group by w.agent_id
  ),
  dmg as (
    select dc.agent_id,
           sum(dc.total)::bigint as dmg
      from public.agent_damage_charges dc
     where dc.agent_id is not null
       and (p_from is null or dc.charge_date >= p_from)
       and (p_to   is null or dc.charge_date <= p_to)
     group by dc.agent_id
  )
  select
    a.id as agent_id,
    coalesce(e.sales, 0)::bigint as sales,
    coalesce(e.cash,  0)::bigint as cash,
    coalesce(p.pay,   0)::bigint as payments,
    coalesce(w.wo,    0)::bigint as write_offs,
    coalesce(d.dmg,   0)::bigint as damage_charges,
    (
      coalesce(e.due_net, 0)
      - coalesce(p.pay, 0)
      - coalesce(w.wo,  0)
      + coalesce(d.dmg, 0)
    )::bigint as outstanding
  from public.agents a
  left join ent e on e.agent_id = a.id
  left join pay p on p.agent_id = a.id
  left join wo  w on w.agent_id = a.id
  left join dmg d on d.agent_id = a.id;
end $$;

revoke all on function public.collections_summary(date, date) from public, anon;
grant execute on function public.collections_summary(date, date) to authenticated;

-- =========================================================================
-- M2 (P9) + M4 (P12): Idempotent & split-pair-tagged create_standalone_payment()
--   Drop the 6-arg signature from 0054 so 5/6/7-arg calls resolve uniquely
--   to this single 7-arg function with trailing defaults.
-- =========================================================================

drop function if exists public.create_standalone_payment(
  uuid, bigint, text, uuid, text, date
);

create or replace function public.create_standalone_payment(
  p_agent_id          uuid,
  p_amount            bigint,
  p_method            text default 'cash',
  p_received_by       uuid default null,
  p_notes             text default null,
  p_payment_date      date default null,
  p_client_request_id uuid default null
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid             uuid := auth.uid();
  v_existing        public.agent_payments%rowtype;
  v_agent           public.agents%rowtype;
  v_pay_date        date := coalesce(p_payment_date, (now() at time zone 'Asia/Yangon')::date);
  v_method          text := coalesce(nullif(btrim(p_method), ''), 'cash');
  v_notes           text := nullif(btrim(coalesce(p_notes, '')), '');
  v_out_before      bigint := 0;
  v_debt_part       bigint := 0;
  v_rest_part       bigint := 0;
  v_total_amount    bigint := 0;
  v_pair_id         uuid := null;
  v_id1             uuid;
  v_id2             uuid;
  v_ids             uuid[] := '{}';
  v_new_outstanding bigint := 0;
  v_receiver        text;
  v_typist          text;
  v_diff_actor      boolean := false;
  v_actor_tag       text := '';
  v_recip           uuid;
  v_agent_user      uuid;
  v_body            text;
begin
  if v_uid is null or not public.is_staff_plus() then
    raise exception 'forbidden: staff or management role required'
      using errcode = '42501';
  end if;

  -- M2: Idempotent replay check by client_request_id before writing anything.
  if p_client_request_id is not null then
    select * into v_existing
      from public.agent_payments
     where client_request_id = p_client_request_id;
    if v_existing.id is not null then
      if not (public.is_owner_manager() or v_existing.created_by = v_uid) then
        raise exception 'forbidden: client_request_id belongs to another user'
          using errcode = '42501';
      end if;

      if v_existing.pair_id is not null then
        select coalesce(array_agg(p.id order by case when p.kind = 'old_debt' then 0 else 1 end, p.created_at asc, p.id asc), '{}'),
               coalesce(sum(case when p.kind = 'old_debt' then p.amount else 0 end), 0)::bigint,
               coalesce(sum(case when p.kind = 'regular'  then p.amount else 0 end), 0)::bigint,
               coalesce(sum(p.amount), 0)::bigint
          into v_ids, v_debt_part, v_rest_part, v_total_amount
          from public.agent_payments p
         where p.pair_id = v_existing.pair_id;
      else
        v_ids          := array[v_existing.id];
        v_debt_part    := case when v_existing.kind = 'old_debt' then v_existing.amount else 0 end;
        v_rest_part    := case when v_existing.kind = 'regular'  then v_existing.amount else 0 end;
        v_total_amount := v_existing.amount;
      end if;

      v_new_outstanding := case when v_existing.agent_id is not null
                                then public.agent_outstanding(v_existing.agent_id)
                                else 0::bigint end;
      return jsonb_build_object(
        'payment_ids',     to_jsonb(v_ids),
        'pair_id',         v_existing.pair_id,
        'amount',          v_total_amount,
        'debt_part',       v_debt_part,
        'rest_part',       v_rest_part,
        'new_outstanding', v_new_outstanding
      );
    end if;
  end if;

  if p_amount is null or p_amount <= 0 then
    raise exception 'invalid_amount: payment amount must be positive'
      using errcode = 'P0001';
  end if;

  if p_agent_id is not null then
    select * into v_agent from public.agents where id = p_agent_id;
  end if;

  v_out_before := case when v_agent.id is not null
                       then public.agent_outstanding(p_agent_id)
                       else 0::bigint end;
  v_debt_part := least(p_amount, greatest(v_out_before, 0::bigint));
  v_rest_part := p_amount - v_debt_part;

  -- M4: Tag split payments (old_debt + regular) with a shared pair_id;
  -- single-kind payments leave pair_id NULL.
  if v_debt_part > 0 and v_rest_part > 0 then
    v_pair_id := gen_random_uuid();
  end if;

  perform set_config('wf.unified_standalone_payment', '1', true);

  begin
    if v_debt_part > 0 then
      insert into public.agent_payments (
        payment_date, agent_id, agent_name, amount, method, kind,
        notes, created_by, received_by, client_request_id, pair_id
      ) values (
        v_pay_date, p_agent_id, v_agent.name, v_debt_part, v_method, 'old_debt',
        v_notes, v_uid, p_received_by, p_client_request_id, v_pair_id
      )
      returning id into v_id1;
      v_ids := array_append(v_ids, v_id1);
    end if;

    if v_rest_part > 0 then
      insert into public.agent_payments (
        payment_date, agent_id, agent_name, amount, method, kind,
        notes, created_by, received_by, client_request_id, pair_id
      ) values (
        v_pay_date, p_agent_id, v_agent.name, v_rest_part, v_method, 'regular',
        v_notes, v_uid, p_received_by,
        case when v_debt_part = 0 then p_client_request_id else null end,
        v_pair_id
      )
      returning id into v_id2;
      v_ids := array_append(v_ids, v_id2);
    end if;
  exception when unique_violation then
    perform set_config('wf.unified_standalone_payment', '', true);
    if p_client_request_id is not null then
      select * into v_existing
        from public.agent_payments
       where client_request_id = p_client_request_id;
      if v_existing.id is not null then
        if not (public.is_owner_manager() or v_existing.created_by = v_uid) then
          raise exception 'forbidden: client_request_id belongs to another user'
            using errcode = '42501';
        end if;
        if v_existing.pair_id is not null then
          select coalesce(array_agg(p.id order by case when p.kind = 'old_debt' then 0 else 1 end, p.created_at asc, p.id asc), '{}'),
                 coalesce(sum(case when p.kind = 'old_debt' then p.amount else 0 end), 0)::bigint,
                 coalesce(sum(case when p.kind = 'regular'  then p.amount else 0 end), 0)::bigint,
                 coalesce(sum(p.amount), 0)::bigint
            into v_ids, v_debt_part, v_rest_part, v_total_amount
            from public.agent_payments p
           where p.pair_id = v_existing.pair_id;
        else
          v_ids          := array[v_existing.id];
          v_debt_part    := case when v_existing.kind = 'old_debt' then v_existing.amount else 0 end;
          v_rest_part    := case when v_existing.kind = 'regular'  then v_existing.amount else 0 end;
          v_total_amount := v_existing.amount;
        end if;
        v_new_outstanding := case when v_existing.agent_id is not null
                                  then public.agent_outstanding(v_existing.agent_id)
                                  else 0::bigint end;
        return jsonb_build_object(
          'payment_ids',     to_jsonb(v_ids),
          'pair_id',         v_existing.pair_id,
          'amount',          v_total_amount,
          'debt_part',       v_debt_part,
          'rest_part',       v_rest_part,
          'new_outstanding', v_new_outstanding
        );
      end if;
    end if;
    raise;
  end;

  perform set_config('wf.unified_standalone_payment', '', true);

  v_new_outstanding := public.agent_outstanding(p_agent_id);

  -- Emit ONE OM collection notice + ONE agent receipt (with resulting balance)
  -- covering the full standalone payment amount.
  v_receiver := public.profile_display_label(coalesce(p_received_by, v_uid));
  if p_received_by is not null and p_received_by <> v_uid then
    v_typist := public.profile_display_label(v_uid);
    if v_typist is not null and v_receiver is not null then
      v_diff_actor := true;
    end if;
  end if;

  if v_diff_actor then
    v_actor_tag := ' · မှတ်တမ်းတင်သူ ' || v_typist || ' · လက်ခံသူ ' || v_receiver;
  elsif v_receiver is not null then
    v_actor_tag := ' · လက်ခံသူ: ' || v_receiver;
  end if;

  for v_recip in select public.om_recipients(v_uid) loop
    perform public.insert_notification(
      v_recip, 'collection', 'ငွေ ကောက်ခံမှု',
      coalesce(v_agent.name, '') || ' — ' || to_char(p_amount, 'FM999,999,999') || ' ကျပ် ရရှိ'
        || v_actor_tag,
      '/payments', 'normal', 'collection:' || p_agent_id || ':' || v_pay_date
    );
  end loop;

  select id into v_agent_user
    from public.profiles
   where agent_id = p_agent_id and active and id is distinct from v_uid
   limit 1;
  if v_agent_user is not null then
    if v_diff_actor then
      v_body := 'ပေးချေငွေ ' || to_char(p_amount, 'FM999,999,999')
        || ' ကျပ် · မှတ်တမ်းတင်သူ ' || v_typist || ' · လက်ခံသူ ' || v_receiver;
    elsif v_receiver is not null then
      v_body := 'ပေးချေငွေ ' || to_char(p_amount, 'FM999,999,999') || ' ကျပ်ကို '
        || v_receiver || ' လက်ခံပြီး မှတ်တမ်းတင်ပြီးပါပြီ';
    else
      v_body := to_char(p_amount, 'FM999,999,999') || ' ကျပ် လက်ခံရရှိပါတယ်';
    end if;
    v_body := v_body || ' · ' || public.format_balance_mmk(v_new_outstanding);
    perform public.insert_notification(
      v_agent_user, 'receipt', 'ငွေ ပေးချေမှု မှတ်တမ်း', v_body,
      '/my', 'normal', 'collection:' || p_agent_id || ':' || v_pay_date
    );
  end if;

  return jsonb_build_object(
    'payment_ids',     to_jsonb(v_ids),
    'pair_id',         v_pair_id,
    'amount',          p_amount,
    'debt_part',       v_debt_part,
    'rest_part',       v_rest_part,
    'new_outstanding', v_new_outstanding
  );
end $$;

revoke all on function public.create_standalone_payment(
  uuid, bigint, text, uuid, text, date, uuid
) from public, anon;
grant execute on function public.create_standalone_payment(
  uuid, bigint, text, uuid, text, date, uuid
) to authenticated;

-- =========================================================================
-- M2 (P9): Cross-staff 15-min duplicate check for standalone payments
--   Matches both single rows and split pairs (grouped by coalesce(pair_id, id)).
--   Returns (found, created_at, creator_display) ONLY — no ids or notes.
-- =========================================================================

create or replace function public.check_recent_duplicate_payment_any(
  p_agent_id     uuid,
  p_amount       bigint,
  p_payment_date date
)
returns table(found boolean, created_at timestamptz, creator_display text)
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_uid        uuid := auth.uid();
  v_created_at timestamptz;
  v_created_by uuid;
begin
  if v_uid is null or not public.is_staff_plus() then
    raise exception 'forbidden: staff or management role required'
      using errcode = '42501';
  end if;

  select max(p.created_at),
         (array_agg(p.created_by order by p.created_at desc, p.id desc))[1]
    into v_created_at, v_created_by
    from public.agent_payments p
   where p.agent_id = p_agent_id
     and p.payment_date = p_payment_date
     and p.source_entry_id is null
     and p.created_at >= now() - interval '15 minutes'
     and p.created_at <= now() + interval '1 minute'
   group by coalesce(p.pair_id, p.id)
  having sum(p.amount) = p_amount
   order by max(p.created_at) desc
   limit 1;

  if v_created_at is not null then
    return query
    select true,
           v_created_at,
           coalesce(public.profile_display_label(v_created_by), '—');
  else
    return query
    select false, null::timestamptz, null::text;
  end if;
end $$;

revoke all on function public.check_recent_duplicate_payment_any(uuid, bigint, date) from public, anon;
grant execute on function public.check_recent_duplicate_payment_any(uuid, bigint, date) to authenticated;

-- =========================================================================
-- M3 (P6): Atomic delete_agent_payment(p_payment_id, p_reason)
--   Enforces staff+, linked_payment_immutable, Rule A, same-day (Asia/Yangon),
--   month-lock, reason >= 2 chars, and non-OM credit_limit, then stamps
--   change_reason and deletes in ONE transaction.
-- =========================================================================

create or replace function public.delete_agent_payment(
  p_payment_id uuid,
  p_reason     text
) returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid          uuid := auth.uid();
  v_pay          public.agent_payments%rowtype;
  v_pay_month    date;
  v_credit_limit bigint;
  v_reason       text := btrim(coalesce(p_reason, ''));
begin
  if v_uid is null or not public.is_staff_plus() then
    raise exception 'forbidden: staff or management role required'
      using errcode = '42501';
  end if;

  select * into v_pay
    from public.agent_payments
   where id = p_payment_id
     for update;
  if v_pay.id is null then
    raise exception 'payment_not_found'
      using errcode = 'P0001';
  end if;

  -- Entry-linked payments can only be removed via their delivery entry.
  if v_pay.source_entry_id is not null then
    raise exception 'linked_payment_immutable: entry-linked payments can only be deleted via their delivery entry'
      using errcode = 'P0001';
  end if;

  -- Rule A (0045): OM may delete any standalone payment; staff only own created_by.
  if not (public.is_owner_manager() or v_pay.created_by = v_uid) then
    raise exception 'forbidden: staff may delete only their own payments'
      using errcode = '42501';
  end if;

  -- Same-day guard (SPEC rule 4): ALL roles, Owner included.
  if (v_pay.created_at at time zone 'Asia/Yangon')::date
     <> (now() at time zone 'Asia/Yangon')::date then
    raise exception 'same_day_only: records can only be edited or deleted on the day they were created'
      using errcode = 'P0001';
  end if;

  -- Month lock (SPEC rule 6): ALL roles, Owner included.
  v_pay_month := date_trunc('month', v_pay.payment_date)::date;
  if exists (select 1 from public.month_locks where month = v_pay_month) then
    raise exception 'month_locked: % is locked', v_pay_month
      using errcode = 'P0001';
  end if;

  if char_length(v_reason) < 2 then
    raise exception 'change_reason_required: change reason must be at least 2 characters'
      using errcode = 'P0001';
  end if;

  -- Credit-limit delete guard for non-OM callers (mirrors payments_before_delete
  -- because this SECURITY DEFINER RPC runs as the function owner).
  if not public.is_owner_manager() and v_pay.agent_id is not null then
    select credit_limit into v_credit_limit
      from public.agents
     where id = v_pay.agent_id;
    if coalesce(v_credit_limit, 0) > 0 then
      if public.agent_outstanding(v_pay.agent_id) + v_pay.amount > v_credit_limit then
        raise exception 'credit_limit: deleting this payment would push agent debt above the credit limit'
          using errcode = 'P0001';
      end if;
    end if;
  end if;

  -- Stamp reason and delete in ONE transaction. notify_on_payment_change()
  -- skips the stamp-only UPDATE and emits the DELETE notice with
  -- old.change_reason populated.
  update public.agent_payments
     set change_reason = v_reason
   where id = v_pay.id;

  delete from public.agent_payments
   where id = v_pay.id;
end $$;

revoke all on function public.delete_agent_payment(uuid, text) from public, anon;
grant execute on function public.delete_agent_payment(uuid, text) to authenticated;

-- =========================================================================
-- M5 (P13): payments_before_write() — make kind (and client_request_id /
--           pair_id) immutable on UPDATE, preserving 0059 verbatim.
-- =========================================================================

create or replace function public.payments_before_write() returns trigger
language plpgsql
set search_path = public
as $$
declare
  v_agent agents%rowtype;
begin
  -- Amount must always be strictly positive on INSERT and UPDATE.
  if new.amount is null or new.amount <= 0 then
    raise exception 'invalid_amount: payment amount must be positive'
      using errcode = 'P0001';
  end if;

  if tg_op = 'INSERT' then
    if new.agent_id is null then
      raise exception 'agent_required: agent_id cannot be null on insert'
        using errcode = 'P0001';
    end if;

    select * into v_agent from agents where id = new.agent_id;
    if v_agent.id is null then
      raise exception 'agent_not_found'
        using errcode = 'P0001';
    end if;
    if v_agent.closed_at is not null then
      raise exception 'agent_closed: cannot record payment for a closed agent'
        using errcode = 'P0001';
    end if;
    if v_agent.archived_at is not null then
      raise exception 'agent_archived: cannot record payment for an archived agent'
        using errcode = 'P0001';
    end if;
    return new;
  end if;

  -- UPDATE guards (agent_id immutability is also enforced by
  -- payments_agent_immutable).
  if new.payment_date is distinct from old.payment_date then
    raise exception 'payment_date_immutable: payment_date cannot be changed on update'
      using errcode = 'P0001';
  end if;
  if new.created_at is distinct from old.created_at then
    raise exception 'created_at_immutable: created_at cannot be changed on update'
      using errcode = 'P0001';
  end if;
  if new.created_by is distinct from old.created_by then
    raise exception 'created_by_immutable: created_by cannot be changed on update'
      using errcode = 'P0001';
  end if;
  if new.source_entry_id is distinct from old.source_entry_id then
    raise exception 'source_entry_immutable: source_entry_id cannot be changed on update'
      using errcode = 'P0001';
  end if;
  if new.kind is distinct from old.kind then
    raise exception 'kind_immutable: payment kind cannot be changed on update'
      using errcode = 'P0001';
  end if;
  if new.client_request_id is distinct from old.client_request_id then
    raise exception 'client_request_id_immutable: client_request_id cannot be changed on update'
      using errcode = 'P0001';
  end if;
  if new.pair_id is distinct from old.pair_id then
    raise exception 'pair_id_immutable: pair_id cannot be changed on update'
      using errcode = 'P0001';
  end if;

  -- Direct client UPDATE on an entry-linked payment is forbidden; only
  -- edit_daily_entry() (SECURITY DEFINER, running as function owner) may
  -- modify linked payments.
  if old.source_entry_id is not null
     and current_user in ('authenticated', 'anon') then
    raise exception 'linked_payment_immutable: entry-linked payments can only be edited via edit_daily_entry'
      using errcode = 'P0001';
  end if;

  -- Credit-limit parity on direct non-OM amount reduction (prevents the
  -- temp-payment -> big-delivery -> shrink-temp-payment bypass).
  if current_user in ('authenticated', 'anon')
     and not is_owner_manager()
     and old.agent_id is not null
     and new.amount < old.amount then
    select * into v_agent from agents where id = old.agent_id;
    if v_agent.id is not null and v_agent.credit_limit > 0 then
      if agent_outstanding(old.agent_id) + (old.amount - new.amount) > v_agent.credit_limit then
        raise exception 'credit_limit: reducing this payment would push agent debt above the credit limit'
          using errcode = 'P0001';
      end if;
    end if;
  end if;

  return new;
end $$;

revoke all on function public.payments_before_write() from public, anon, authenticated;

-- =========================================================================
-- M6 (P14): zzz_payments_change_reason — UPDATE & DELETE require >= 2 chars
--           (preserving edit_daily_entry & ON DELETE CASCADE exemptions)
-- =========================================================================

create or replace function public.guard_payment_change_reason() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_changed boolean := false;
begin
  if tg_op = 'DELETE' then
    -- Linked agent_payments rows (source_entry_id IS NOT NULL) deleted by:
    --   (a) edit_daily_entry() internal linked-payment rewrite (p_change_reason
    --       already validated >= 2 chars; wf.suppress_payment_notify = '1'), OR
    --   (b) ON DELETE CASCADE from daily_entries (parent delete already passed
    --       zzz_entries_change_reason and stashed wf.del_entry_id = old.id).
    if old.source_entry_id is not null then
      if coalesce(current_setting('wf.suppress_payment_notify', true), '') = '1'
         or coalesce(current_setting('wf.del_entry_id', true), '') = old.source_entry_id::text
         or not exists (select 1 from public.daily_entries where id = old.source_entry_id) then
        return old;
      end if;
    end if;

    if char_length(btrim(coalesce(old.change_reason, ''))) < 2 then
      raise exception 'change_reason_required: change reason must be at least 2 characters before delete'
        using errcode = 'P0001';
    end if;
    return old;
  end if;

  -- UPDATE: exempt edit_daily_entry() internal linked-payment sync.
  if old.source_entry_id is not null
     and coalesce(current_setting('wf.suppress_payment_notify', true), '') = '1' then
    return new;
  end if;

  v_changed :=
       new.amount       is distinct from old.amount
    or new.payment_date is distinct from old.payment_date
    or new.received_by  is distinct from old.received_by
    or new.agent_id     is distinct from old.agent_id
    or new.method       is distinct from old.method
    or new.kind         is distinct from old.kind;

  if v_changed and char_length(btrim(coalesce(new.change_reason, ''))) < 2 then
    raise exception 'change_reason_required: change reason must be at least 2 characters when editing business fields'
      using errcode = 'P0001';
  end if;

  return new;
end $$;

revoke all on function public.guard_payment_change_reason() from public, anon, authenticated;

-- =========================================================================
-- M7 (P16): notify_on_payment_change() — also notify linked active agent
--           user on standalone payment UPDATE or DELETE (agent-side wording)
-- =========================================================================

create or replace function public.notify_on_payment_change() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_actor       uuid := auth.uid();
  v_actor_name  text;
  v_agent_label text;
  v_changes     text[] := '{}';
  v_reason      text;
  v_om_body     text;
  v_recip       uuid;
  v_agent_user  uuid;
  v_balance     bigint;
  v_agent_body  text;
begin
  if coalesce(current_setting('wf.suppress_payment_notify', true), '') = '1' then
    return coalesce(new, old);
  end if;

  if tg_op = 'UPDATE' then
    if old.source_entry_id is not null then
      return new;
    end if;

    -- Ignore pure change_reason pre-delete stamps.
    if new.amount is not distinct from old.amount
       and new.method is not distinct from old.method
       and new.kind is not distinct from old.kind
       and new.received_by is not distinct from old.received_by
       and new.notes is not distinct from old.notes then
      return new;
    end if;

    v_actor_name := coalesce(public.profile_display_label(v_actor), '—');
    v_agent_label := coalesce(
      new.agent_name,
      (select name from public.agents where id = new.agent_id),
      '—'
    );
    if old.amount <> new.amount then
      v_changes := array_append(v_changes,
        'ပမာဏ ' || to_char(old.amount, 'FM999,999,999,999')
          || '→' || to_char(new.amount, 'FM999,999,999,999') || ' ကျပ်');
    end if;
    if old.method is distinct from new.method then
      v_changes := array_append(v_changes, old.method || '→' || new.method);
    end if;
    v_reason := nullif(btrim(coalesce(new.change_reason, '')), '');

    v_om_body := 'ငွေကောက်ခံမှု ပြင်ဆင် — ' || v_agent_label
      || ' (' || v_actor_name || ')'
      || case when array_length(v_changes, 1) > 0
              then ' · ' || array_to_string(v_changes, ' · ')
              else '' end
      || case when v_reason is not null then ' · အကြောင်းရင်း: ' || v_reason else '' end;

    for v_recip in select public.om_recipients(v_actor) loop
      perform public.insert_notification(
        v_recip, 'payment_edit', 'ငွေကောက်ခံမှု ပြင်ဆင်',
        v_om_body, '/payments', 'high', 'payment_edit:' || new.id
      );
    end loop;

    -- M7: Also notify linked active agent user with agent-side wording.
    if new.agent_id is not null then
      select id into v_agent_user
        from public.profiles
       where agent_id = new.agent_id and active and id is distinct from v_actor
       limit 1;
      if v_agent_user is not null then
        v_balance := public.agent_outstanding(new.agent_id);
        v_agent_body := new.payment_date::text || ' — ပေးချေငွေ မှတ်တမ်း ပြင်ဆင်ပြီး'
          || case when old.amount <> new.amount
                  then ' · ပမာဏ ' || to_char(old.amount, 'FM999,999,999,999')
                       || '→' || to_char(new.amount, 'FM999,999,999,999') || ' ကျပ်'
                  else ' · ' || to_char(new.amount, 'FM999,999,999,999') || ' ကျပ်'
             end
          || ' · ' || public.format_balance_mmk(v_balance);
        perform public.insert_notification(
          v_agent_user, 'receipt', 'ငွေ ပေးချေမှု မှတ်တမ်း ပြင်ဆင်',
          v_agent_body, '/my', 'normal', 'payment_edit:' || new.id
        );
      end if;
    end if;

    return new;
  end if;

  -- DELETE: skip cascaded deletes of entry-linked payments.
  if old.source_entry_id is not null then
    return old;
  end if;

  v_actor_name := coalesce(public.profile_display_label(v_actor), '—');
  v_agent_label := coalesce(
    old.agent_name,
    (select name from public.agents where id = old.agent_id),
    '—'
  );
  v_reason := nullif(btrim(coalesce(old.change_reason, '')), '');

  v_om_body := 'ငွေကောက်ခံမှု ဖျက်သိမ်း — ' || v_agent_label
    || ' (' || v_actor_name || ')'
    || ' · ' || to_char(old.amount, 'FM999,999,999,999') || ' ကျပ်'
    || ' (' || old.payment_date::text || ')'
    || case when v_reason is not null then ' · အကြောင်းရင်း: ' || v_reason else '' end;

  for v_recip in select public.om_recipients(v_actor) loop
    perform public.insert_notification(
      v_recip, 'payment_delete', 'ငွေကောက်ခံမှု ဖျက်သိမ်း',
      v_om_body, '/payments', 'high', 'payment_delete:' || old.id
    );
  end loop;

  -- M7: Also notify linked active agent user with agent-side cancellation wording.
  if old.agent_id is not null then
    select id into v_agent_user
      from public.profiles
     where agent_id = old.agent_id and active and id is distinct from v_actor
     limit 1;
    if v_agent_user is not null then
      v_balance := public.agent_outstanding(old.agent_id);
      v_agent_body := old.payment_date::text || ' — ပေးချေငွေ '
        || to_char(old.amount, 'FM999,999,999,999')
        || ' ကျပ် မှတ်တမ်းကို ဖျက်သိမ်းပြီးပါပြီ · '
        || public.format_balance_mmk(v_balance);
      perform public.insert_notification(
        v_agent_user, 'receipt', 'ငွေ ပေးချေမှု မှတ်တမ်း ဖျက်သိမ်း',
        v_agent_body, '/my', 'normal', 'payment_delete:' || old.id
      );
    end if;
  end if;

  return old;
end $$;

revoke all on function public.notify_on_payment_change() from public, anon, authenticated;
