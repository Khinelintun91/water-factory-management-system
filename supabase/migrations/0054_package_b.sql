-- 0054_package_b.sql — Package B: atomic entry/payment saves, unified agent
-- receipt, edit/delete OM notifications, and suppression of false payment
-- notifications during entry edits.
--
-- Implements the closed Package B spec (staff-review findings M7 + M8):
--   A. create_entry_with_payment(...) — atomic SECURITY DEFINER RPC allocating
--      cash (today -> old debt -> overpayment 'regular'), inserting daily_entries
--      and linked agent_payments in ONE transaction while firing all existing
--      table triggers/guards (deposit cap, agent_inactive, credit limit,
--      guard_insert_today, guard_received_by, month lock). Also supports
--      bottle-only mode (delivered = 0, cash = 0) with zero payment rows.
--      Adds create_standalone_payment(...) so multi-part standalone payments
--      (old_debt + regular) are equally atomic with one unified agent receipt.
--   B. Suppress false "new payment" alerts inside edit_daily_entry() using a
--      transaction-local flag (wf.suppress_payment_notify = '1') honored by
--      notify_on_payment() and payment edit/delete triggers.
--   C. Edit/delete notifications for daily_entries, agent_payments, expenses:
--      notifies om_recipients(actor) (excluding actor) with before->after
--      money/qty changes (or deleted figures). Ignores pure change_reason
--      pre-delete stamps, edit_daily_entry payment rewrites, and cascaded
--      payment deletes from entry deletion.
--   D. Unified agent receipt: one receipt per entry save (split in plain
--      Burmese + resulting balance), standalone payment receipt appends
--      resulting balance, entry edit sends ONE updated receipt (ပြင်ဆင်ပြီး),
--      entry delete sends ONE cancellation notice (မှတ်တမ်း ဖျက်သိမ်း) with
--      post-cascade balance.

-- =========================================================================
-- Internal helpers (trigger/RPC-only; revoked from public/anon/authenticated)
-- =========================================================================

create or replace function public.format_balance_mmk(p_balance bigint)
returns text
language sql
immutable
as $$
  select case
    when coalesce(p_balance, 0) > 0 then
      'ကျန် ' || to_char(p_balance, 'FM999,999,999,999') || ' ကျပ်'
    when coalesce(p_balance, 0) < 0 then
      'ကျန် 0 ကျပ် (ပိုပေးထားငွေ ' || to_char(-p_balance, 'FM999,999,999,999') || ' ကျပ်)'
    else
      'ကျန် 0 ကျပ်'
  end;
$$;

revoke all on function public.format_balance_mmk(bigint) from public, anon, authenticated;

create or replace function public.profile_display_label(p_user_id uuid)
returns text
language sql
stable
security definer
set search_path = public
as $$
  select coalesce(nullif(trim(p.display_name), ''), p.username)
    from public.profiles p
   where p.id = p_user_id;
$$;

revoke all on function public.profile_display_label(uuid) from public, anon, authenticated;

-- Unified agent receipt sender for entry create & entry edit (Part D).
create or replace function public.send_entry_agent_receipt(
  p_agent_id      uuid,
  p_actor         uuid,
  p_entry_id      uuid,
  p_entry_date    date,
  p_delivered_qty integer,
  p_returned_qty  integer,
  p_charge_today  bigint,
  p_total_cash    bigint,
  p_paid_today    bigint,
  p_paid_old      bigint,
  p_overpay       bigint,
  p_new_balance   bigint,
  p_received_by   uuid,
  p_is_edit       boolean default false
) returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_agent_user uuid;
  v_receiver   text;
  v_typist     text;
  v_diff_actor boolean := false;
  v_actor_tag  text := '';
  v_split      text;
  v_title      text;
  v_body       text;
begin
  if p_agent_id is null then
    return;
  end if;

  select id into v_agent_user
    from public.profiles
   where agent_id = p_agent_id
     and active
     and id is distinct from p_actor
   limit 1;
  if v_agent_user is null then
    return;
  end if;

  v_receiver := public.profile_display_label(coalesce(p_received_by, p_actor));
  if p_received_by is not null and p_actor is not null and p_received_by <> p_actor then
    v_typist := public.profile_display_label(p_actor);
    if v_typist is not null and v_receiver is not null then
      v_diff_actor := true;
    end if;
  end if;

  if v_diff_actor then
    v_actor_tag := ' · မှတ်တမ်းတင်သူ ' || v_typist || ' · လက်ခံသူ ' || v_receiver;
  elsif v_receiver is not null then
    v_actor_tag := ' · လက်ခံသူ: ' || v_receiver;
  end if;

  if coalesce(p_delivered_qty, 0) = 0 then
    v_title := case when p_is_edit
                    then 'ဗူးခွံပြန်အပ် မှတ်တမ်း (ပြင်ဆင်ပြီး)'
                    else 'ဗူးခွံပြန်အပ် မှတ်တမ်း' end;
    v_body := p_entry_date::text
      || ' — ဗူးခွံသီးသန့် ပြန်အပ် ' || coalesce(p_returned_qty, 0) || ' ဗူး'
      || v_actor_tag
      || ' · ' || public.format_balance_mmk(p_new_balance);
  else
    v_title := case when p_is_edit
                    then 'ရေပို့ မှတ်တမ်း (ပြင်ဆင်ပြီး)'
                    else 'ရေပို့ မှတ်တမ်း' end;
    v_split := 'ယနေ့ကျသင့်ငွေ ' || to_char(coalesce(p_charge_today, 0), 'FM999,999,999,999')
      || ' ထဲက ' || to_char(coalesce(p_paid_today, 0), 'FM999,999,999,999') || ' ဆပ်';
    if coalesce(p_paid_old, 0) > 0 then
      v_split := v_split || ' / အကြွေးဟောင်း '
        || to_char(p_paid_old, 'FM999,999,999,999') || ' ဆပ်';
    end if;
    if coalesce(p_overpay, 0) > 0 then
      v_split := v_split || ' / ကြိုတင်ငွေ '
        || to_char(p_overpay, 'FM999,999,999,999');
    end if;

    v_body := p_entry_date::text
      || ' — ပို့ ' || p_delivered_qty || ' ဗူး · ပြန် ' || coalesce(p_returned_qty, 0) || ' ဗူး'
      || ' · လက်ခံငွေ ' || to_char(coalesce(p_total_cash, 0), 'FM999,999,999,999') || ' ကျပ်'
      || ' (' || v_split || ')'
      || v_actor_tag
      || ' · ' || public.format_balance_mmk(p_new_balance);
  end if;

  perform public.insert_notification(
    v_agent_user,
    'receipt',
    v_title,
    v_body,
    '/my',
    'normal',
    case when p_is_edit then 'entry_edit:' else 'receipt:' end || p_entry_id
  );
end $$;

revoke all on function public.send_entry_agent_receipt(
  uuid, uuid, uuid, date, integer, integer, bigint, bigint, bigint, bigint, bigint, bigint, uuid, boolean
) from public, anon, authenticated;

-- =========================================================================
-- Part B & D: Update notify_on_entry() and notify_on_payment()
--   - notify_on_entry(): keeps OM notice unchanged; skips agent receipt when
--     wf.unified_entry_receipt = '1' (create_entry_with_payment sends one
--     unified receipt after all linked rows land).
--   - notify_on_payment():
--       * skips BOTH OM & agent when wf.suppress_payment_notify = '1'
--         (edit_daily_entry linked payment rewrite) OR
--         wf.unified_standalone_payment = '1' (create_standalone_payment
--         emits one combined OM + agent notice).
--       * skips agent receipt when wf.unified_entry_receipt = '1' or
--         new.source_entry_id is not null (covered by unified entry receipt).
--       * for standalone payments, appends resulting outstanding balance to
--         the agent's receipt notification.
-- =========================================================================

create or replace function public.notify_on_entry() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_agent_user uuid;
  v_recip      uuid;
  v_credit     bigint;
  v_balance    bigint;
  v_priority   text := 'normal';
  v_title      text := 'ရေပို့ မှတ်တမ်း အသစ်';
  v_receiver   text;
  v_typist     text;
  v_diff_actor boolean := false;
  v_actor_tag  text := '';
  v_body       text;
  v_unified    boolean := coalesce(current_setting('wf.unified_entry_receipt', true), '') = '1';
begin
  select coalesce(nullif(trim(p.display_name), ''), p.username) into v_receiver
    from profiles p
   where p.id = coalesce(new.received_by, new.created_by);

  if new.received_by is not null
     and new.created_by is not null
     and new.received_by <> new.created_by then
    select coalesce(nullif(trim(p.display_name), ''), p.username) into v_typist
      from profiles p
     where p.id = new.created_by;
    if v_typist is not null and v_receiver is not null then
      v_diff_actor := true;
    end if;
  end if;

  if v_diff_actor then
    v_actor_tag := ' · မှတ်တမ်းတင်သူ ' || v_typist || ' · လက်ခံသူ ' || v_receiver;
  elsif v_receiver is not null then
    v_actor_tag := ' · လက်ခံသူ: ' || v_receiver;
  end if;

  -- Bottle-only collection (delivered_qty = 0)
  if new.delivered_qty = 0 then
    for v_recip in select om_recipients(new.created_by) loop
      perform insert_notification(
        v_recip, 'delivery', 'ဗူးခွံပြန်ယူ မှတ်တမ်း',
        coalesce(new.agent_name, '') || ' — ' || new.returned_qty || ' ဗူး ပြန်ယူ'
          || v_actor_tag,
        '/entries', 'normal',
        'bottle_return:' || new.agent_id || ':' || new.entry_date);
    end loop;

    if not v_unified then
      select id into v_agent_user from profiles
       where agent_id = new.agent_id and active and id is distinct from new.created_by
       limit 1;
      if v_agent_user is not null then
        if v_diff_actor then
          v_body := new.entry_date::text || ' — ' || new.returned_qty
            || ' ဗူး ပြန်အပ်ပြီး (မှတ်တမ်းတင်သူ ' || v_typist
            || ' · လက်ခံသူ ' || v_receiver || ')';
        else
          v_body := new.entry_date::text || ' — ' || new.returned_qty || ' ဗူး ပြန်အပ်ပြီး'
            || case when v_receiver is not null
                    then ' (' || v_receiver || ' လက်ခံ)' else '' end;
        end if;
        perform insert_notification(
          v_agent_user, 'receipt', 'ဗူးခွံပြန်အပ် မှတ်တမ်း', v_body,
          '/my', 'normal',
          'bottle_return:' || new.agent_id || ':' || new.entry_date);
      end if;
    end if;
    return new;
  end if;

  -- Delivery row (delivered_qty > 0).
  select credit_limit into v_credit from agents where id = new.agent_id;
  if coalesce(v_credit, 0) > 0 then
    select coalesce(sum(amount - amount_collected), 0) into v_balance
      from daily_entries where agent_id = new.agent_id;
    v_balance := v_balance - coalesce(
      (select sum(amount) from agent_payments where agent_id = new.agent_id), 0);
    if v_balance > v_credit then
      v_priority := 'high';
      v_title := '⚠ ကြွေးကန့်သတ် ကျော်လွန်နေသော ရေပို့ မှတ်တမ်း';
    end if;
  end if;

  for v_recip in select om_recipients(new.created_by) loop
    perform insert_notification(
      v_recip, 'delivery', v_title,
      coalesce(new.agent_name, '') || ' — ' || new.delivered_qty || ' ဗူး · '
        || to_char(new.amount, 'FM999,999,999') || ' ကျပ်'
        || v_actor_tag,
      '/entries', v_priority,
      'delivery:' || new.agent_id || ':' || new.entry_date);
  end loop;

  if not v_unified then
    select id into v_agent_user from profiles
     where agent_id = new.agent_id and active and id is distinct from new.created_by
     limit 1;
    if v_agent_user is not null then
      if new.amount_collected > 0 and v_diff_actor then
        v_body := new.entry_date::text || ' — ' || new.delivered_qty || ' ဗူး ပို့ပြီး · ပေးချေငွေ '
          || to_char(new.amount_collected, 'FM999,999,999') || ' ကျပ် (မှတ်တမ်းတင်သူ '
          || v_typist || ' · လက်ခံသူ ' || v_receiver || ') · ကြွေး '
          || to_char(greatest(new.amount - new.amount_collected, 0), 'FM999,999,999') || ' ကျပ်';
      elsif new.amount_collected > 0 and v_receiver is not null then
        v_body := new.entry_date::text || ' — ' || new.delivered_qty || ' ဗူး ပို့ပြီး · ပေးချေငွေ '
          || to_char(new.amount_collected, 'FM999,999,999') || ' ကျပ်ကို ' || v_receiver
          || ' လက်ခံပြီး မှတ်တမ်းတင်ပြီးပါပြီ · ကြွေး '
          || to_char(greatest(new.amount - new.amount_collected, 0), 'FM999,999,999') || ' ကျပ်';
      else
        v_body := new.entry_date::text || ' — ' || new.delivered_qty || ' ဗူး ပို့ပြီး · ငွေလက်ခံ '
          || to_char(new.amount_collected, 'FM999,999,999') || ' ကျပ် · ကြွေး '
          || to_char(greatest(new.amount - new.amount_collected, 0), 'FM999,999,999') || ' ကျပ်';
      end if;
      perform insert_notification(
        v_agent_user, 'receipt', 'ရေပို့ မှတ်တမ်း', v_body,
        '/my', 'normal',
        'delivery:' || new.agent_id || ':' || new.entry_date);
    end if;
  end if;
  return new;
end $$;

revoke all on function public.notify_on_entry() from public, anon, authenticated;

create or replace function public.notify_on_payment() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_agent_user uuid;
  v_recip      uuid;
  v_receiver   text;
  v_typist     text;
  v_diff_actor boolean := false;
  v_actor_tag  text := '';
  v_body       text;
  v_balance    bigint;
begin
  -- Part B: suppress false "new payment" alerts during edit_daily_entry
  -- payment rewrites, or when create_standalone_payment sends one combined
  -- notice across its split rows.
  if coalesce(current_setting('wf.suppress_payment_notify', true), '') = '1'
     or coalesce(current_setting('wf.unified_standalone_payment', true), '') = '1' then
    return new;
  end if;

  select coalesce(nullif(trim(p.display_name), ''), p.username) into v_receiver
    from profiles p
   where p.id = coalesce(new.received_by, new.created_by);

  if new.received_by is not null
     and new.created_by is not null
     and new.received_by <> new.created_by then
    select coalesce(nullif(trim(p.display_name), ''), p.username) into v_typist
      from profiles p
     where p.id = new.created_by;
    if v_typist is not null and v_receiver is not null then
      v_diff_actor := true;
    end if;
  end if;

  if v_diff_actor then
    v_actor_tag := ' · မှတ်တမ်းတင်သူ ' || v_typist || ' · လက်ခံသူ ' || v_receiver;
  elsif v_receiver is not null then
    v_actor_tag := ' · လက်ခံသူ: ' || v_receiver;
  end if;

  for v_recip in select om_recipients(new.created_by) loop
    perform insert_notification(
      v_recip, 'collection', 'ငွေ ကောက်ခံမှု',
      coalesce(new.agent_name, '') || ' — ' || to_char(new.amount, 'FM999,999,999') || ' ကျပ် ရရှိ'
        || v_actor_tag,
      '/payments', 'normal', 'collection:' || new.agent_id || ':' || new.payment_date);
  end loop;

  -- Part D: entry-linked payments are covered by the single unified entry
  -- receipt; only standalone payments send their own agent receipt.
  if new.source_entry_id is not null
     or coalesce(current_setting('wf.unified_entry_receipt', true), '') = '1' then
    return new;
  end if;

  select id into v_agent_user from profiles
   where agent_id = new.agent_id and active and id is distinct from new.created_by
   limit 1;
  if v_agent_user is not null then
    v_balance := case when new.agent_id is not null
                      then public.agent_outstanding(new.agent_id)
                      else 0::bigint end;
    if v_diff_actor then
      v_body := 'ပေးချေငွေ ' || to_char(new.amount, 'FM999,999,999')
        || ' ကျပ် · မှတ်တမ်းတင်သူ ' || v_typist || ' · လက်ခံသူ ' || v_receiver;
    elsif v_receiver is not null then
      v_body := 'ပေးချေငွေ ' || to_char(new.amount, 'FM999,999,999') || ' ကျပ်ကို '
        || v_receiver || ' လက်ခံပြီး မှတ်တမ်းတင်ပြီးပါပြီ';
    else
      v_body := to_char(new.amount, 'FM999,999,999') || ' ကျပ် လက်ခံရရှိပါတယ်';
    end if;
    v_body := v_body || ' · ' || public.format_balance_mmk(v_balance);
    perform insert_notification(
      v_agent_user, 'receipt', 'ငွေ ပေးချေမှု မှတ်တမ်း', v_body,
      '/my', 'normal', 'collection:' || new.agent_id || ':' || new.payment_date);
  end if;
  return new;
end $$;

revoke all on function public.notify_on_payment() from public, anon, authenticated;

-- =========================================================================
-- Part A: Atomic entry save RPC — create_entry_with_payment(...)
--   Trailing p_entry_date default null preserves 7-arg calls while allowing
--   owner backdates and offline-queue date preservation (so stale queued
--   entries trigger guard_insert_today for non-owners).
-- =========================================================================

create or replace function public.create_entry_with_payment(
  p_agent_id      uuid,
  p_delivered_qty integer,
  p_returned_qty  integer,
  p_unit_price    bigint,
  p_total_cash    bigint,
  p_received_by   uuid default null,
  p_notes         text default null,
  p_entry_date    date default null
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid             uuid := auth.uid();
  v_agent           public.agents%rowtype;
  v_entry_date      date := coalesce(p_entry_date, (now() at time zone 'Asia/Yangon')::date);
  v_unit_price      bigint;
  v_charge_today    bigint := 0;
  v_out_before      bigint := 0;
  v_paid_today      bigint := 0;
  v_paid_old        bigint := 0;
  v_overpay         bigint := 0;
  v_entry_id        uuid;
  v_new_outstanding bigint := 0;
  v_notes           text := nullif(btrim(coalesce(p_notes, '')), '');
begin
  if v_uid is null or not public.is_staff_plus() then
    raise exception 'forbidden: staff or management role required'
      using errcode = '42501';
  end if;

  if coalesce(p_delivered_qty, 0) > 0 and (p_total_cash is null or p_total_cash < 0) then
    raise exception 'invalid_cash: total cash cannot be negative'
      using errcode = 'P0001';
  end if;

  if p_agent_id is not null then
    select * into v_agent from public.agents where id = p_agent_id;
  end if;

  -- p_unit_price is intentionally ignored for real agents: entries_before_write()
  -- unconditionally snapshots agents.default_unit_price server-side on INSERT
  -- (blocking staff price spoofing and keeping RPC cash allocation in sync with
  -- the booked daily_entries row).
  v_unit_price := coalesce(v_agent.default_unit_price, p_unit_price, 0);

  if coalesce(p_delivered_qty, 0) = 0 then
    -- Bottle-only mode: pass p_total_cash through so entries_before_write
    -- rejects non-zero cash with bottle_only_no_cash.
    v_charge_today := 0;
    v_paid_today   := coalesce(p_total_cash, 0);
    v_paid_old     := 0;
    v_overpay      := 0;
  else
    v_charge_today := p_delivered_qty::bigint * v_unit_price;
    v_out_before   := case when v_agent.id is not null
                           then public.agent_outstanding(p_agent_id)
                           else 0::bigint end;
    v_paid_today   := least(p_total_cash, greatest(v_charge_today, 0::bigint));
    v_paid_old     := least(p_total_cash - v_paid_today, greatest(v_out_before, 0::bigint));
    v_overpay      := p_total_cash - v_paid_today - v_paid_old;
  end if;

  -- Suppress separate per-row agent receipts while inserting; OM notices
  -- fire normally via existing triggers and ONE unified agent receipt is
  -- sent below after all rows succeed.
  perform set_config('wf.unified_entry_receipt', '1', true);

  insert into public.daily_entries (
    entry_date, agent_id, agent_name,
    delivered_qty, returned_qty, amount_collected,
    received_by, notes, created_by
  ) values (
    v_entry_date, p_agent_id, v_agent.name,
    coalesce(p_delivered_qty, 0), coalesce(p_returned_qty, 0), v_paid_today,
    p_received_by, v_notes, v_uid
  )
  returning id into v_entry_id;

  if v_paid_old > 0 then
    insert into public.agent_payments (
      payment_date, agent_id, agent_name, amount, method, kind,
      notes, created_by, received_by, source_entry_id
    ) values (
      v_entry_date, p_agent_id, v_agent.name, v_paid_old, 'cash', 'old_debt',
      'ရေပို့မှတ်တမ်းနှင့်အတူ ပေးချေသည်',
      v_uid, p_received_by, v_entry_id
    );
  end if;

  if v_overpay > 0 then
    insert into public.agent_payments (
      payment_date, agent_id, agent_name, amount, method, kind,
      notes, created_by, received_by, source_entry_id
    ) values (
      v_entry_date, p_agent_id, v_agent.name, v_overpay, 'cash', 'regular',
      'ရေပို့မှတ်တမ်းနှင့်အတူ ပိုပေးငွေ',
      v_uid, p_received_by, v_entry_id
    );
  end if;

  perform set_config('wf.unified_entry_receipt', '', true);

  v_new_outstanding := public.agent_outstanding(p_agent_id);

  perform public.send_entry_agent_receipt(
    p_agent_id, v_uid, v_entry_id, v_entry_date,
    coalesce(p_delivered_qty, 0), coalesce(p_returned_qty, 0),
    v_charge_today, coalesce(p_total_cash, 0),
    v_paid_today, v_paid_old, v_overpay,
    v_new_outstanding, p_received_by, false
  );

  return jsonb_build_object(
    'entry_id',        v_entry_id,
    'charge_today',    v_charge_today,
    'paid_today',      v_paid_today,
    'paid_old_debt',   v_paid_old,
    'overpayment',     v_overpay,
    'new_outstanding', v_new_outstanding
  );
end $$;

revoke all on function public.create_entry_with_payment(
  uuid, integer, integer, bigint, bigint, uuid, text, date
) from public, anon;
grant execute on function public.create_entry_with_payment(
  uuid, integer, integer, bigint, bigint, uuid, text, date
) to authenticated;

-- =========================================================================
-- Part E: Atomic standalone payment split RPC — create_standalone_payment()
--   Prevents partial saves & duplicate agent receipts when one standalone
--   payment crosses old debt into overpayment (old_debt + regular rows).
-- =========================================================================

create or replace function public.create_standalone_payment(
  p_agent_id     uuid,
  p_amount       bigint,
  p_method       text default 'cash',
  p_received_by  uuid default null,
  p_notes        text default null,
  p_payment_date date default null
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid             uuid := auth.uid();
  v_agent           public.agents%rowtype;
  v_pay_date        date := coalesce(p_payment_date, (now() at time zone 'Asia/Yangon')::date);
  v_method          text := coalesce(nullif(btrim(p_method), ''), 'cash');
  v_notes           text := nullif(btrim(coalesce(p_notes, '')), '');
  v_out_before      bigint := 0;
  v_debt_part       bigint := 0;
  v_rest_part       bigint := 0;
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

  perform set_config('wf.unified_standalone_payment', '1', true);

  if v_debt_part > 0 then
    insert into public.agent_payments (
      payment_date, agent_id, agent_name, amount, method, kind,
      notes, created_by, received_by
    ) values (
      v_pay_date, p_agent_id, v_agent.name, v_debt_part, v_method, 'old_debt',
      v_notes, v_uid, p_received_by
    )
    returning id into v_id1;
    v_ids := array_append(v_ids, v_id1);
  end if;

  if v_rest_part > 0 then
    insert into public.agent_payments (
      payment_date, agent_id, agent_name, amount, method, kind,
      notes, created_by, received_by
    ) values (
      v_pay_date, p_agent_id, v_agent.name, v_rest_part, v_method, 'regular',
      v_notes, v_uid, p_received_by
    )
    returning id into v_id2;
    v_ids := array_append(v_ids, v_id2);
  end if;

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
    'amount',          p_amount,
    'debt_part',       v_debt_part,
    'rest_part',       v_rest_part,
    'new_outstanding', v_new_outstanding
  );
end $$;

revoke all on function public.create_standalone_payment(
  uuid, bigint, text, uuid, text, date
) from public, anon;
grant execute on function public.create_standalone_payment(
  uuid, bigint, text, uuid, text, date
) to authenticated;

-- =========================================================================
-- Part B, C & D: edit_daily_entry(...) — exact signature preserved!
--   * Sets wf.suppress_payment_notify = '1' around linked payment rewrites
--     so ZERO false payment notifications fire.
--   * Sets wf.suppress_entry_update_notify = '1' around daily_entries UPDATE
--     and emits exactly ONE OM edit notice (before->after) and ONE unified
--     agent updated receipt (ပြင်ဆင်ပြီး).
-- =========================================================================

create or replace function public.edit_daily_entry(
  p_entry_id      uuid,
  p_delivered_qty integer,
  p_returned_qty  integer,
  p_total_cash    bigint,
  p_received_by   uuid default null,
  p_notes         text default null,
  p_change_reason text default null
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid               uuid := auth.uid();
  v_entry             daily_entries%rowtype;
  v_entry_month       date;
  v_reason            text := btrim(coalesce(p_change_reason, ''));
  v_receiver          uuid;
  v_stored_receiver   uuid;
  v_receiver_changed  boolean := false;
  v_new_amount        bigint;
  v_to_today          bigint;
  v_to_old            bigint := 0;
  v_advance           bigint := 0;
  v_outstanding_now   bigint := 0;
  v_linked_sum        bigint := 0;
  v_old_total_cash    bigint := 0;
  v_base              bigint := 0;
  v_resulting_bal     bigint := 0;
  v_old_debt_sum      bigint := 0;
  v_old_reg_sum       bigint := 0;
  v_old_linked_cnt    integer := 0;
  v_need_rewrite      boolean := false;
  v_actor_name        text;
  v_agent_label       text;
  v_changes           text[] := '{}';
  v_om_body           text;
  v_recip             uuid;
begin
  -- Active staff-plus only (owner / manager / co_owner / staff).
  if v_uid is null or not is_staff_plus() then
    raise exception 'forbidden: staff or management role required'
      using errcode = '42501';
  end if;

  select * into v_entry
    from daily_entries
   where id = p_entry_id
     for update;
  if v_entry.id is null then
    raise exception 'entry_not_found'
      using errcode = 'P0001';
  end if;

  -- Rule A (0045): OM may edit any row; staff only their own created_by row.
  if not (is_owner_manager() or v_entry.created_by = v_uid) then
    raise exception 'forbidden: staff may edit only their own entries'
      using errcode = '42501';
  end if;

  -- Same-day guard (SPEC rule 4): ALL roles, Owner included.
  if (v_entry.created_at at time zone 'Asia/Yangon')::date
     <> (now() at time zone 'Asia/Yangon')::date then
    raise exception 'same_day_only: records can only be edited or deleted on the day they were created'
      using errcode = 'P0001';
  end if;

  -- Month lock (SPEC rule 6): ALL roles, Owner included.
  v_entry_month := date_trunc('month', v_entry.entry_date)::date;
  if exists (select 1 from month_locks where month = v_entry_month) then
    raise exception 'month_locked: % is locked', v_entry_month
      using errcode = 'P0001';
  end if;

  if char_length(v_reason) < 2 then
    raise exception 'change_reason_required: change reason must be at least 2 characters'
      using errcode = 'P0001';
  end if;

  if p_received_by is null then
    v_stored_receiver := v_entry.received_by;
    v_receiver := coalesce(v_entry.received_by, v_entry.created_by);
    v_receiver_changed := false;
  else
    v_stored_receiver := p_received_by;
    v_receiver := p_received_by;
    v_receiver_changed := (p_received_by is distinct from coalesce(v_entry.received_by, v_entry.created_by));
  end if;

  if v_receiver_changed and not exists (
    select 1
      from public.profiles p
     where p.id = v_receiver
       and p.active
       and (
         p.role in ('owner', 'manager', 'co_owner', 'staff')
         or exists (
           select 1
             from public.user_roles ur
            where ur.profile_id = p.id
              and ur.role in ('owner', 'manager', 'co_owner', 'staff')
         )
       )
  ) then
    raise exception 'invalid_receiver: receiver must be an active staff, manager, or owner profile'
      using errcode = 'P0001';
  end if;

  v_actor_name := coalesce(public.profile_display_label(v_uid), '—');
  v_agent_label := coalesce(
    v_entry.agent_name,
    (select name from public.agents where id = v_entry.agent_id),
    '—'
  );

  -- Branch 1: bottle-only row (delivered_qty = 0)
  if v_entry.delivered_qty = 0 then
    if p_delivered_qty is null or p_delivered_qty <> 0 then
      raise exception 'entry_type_immutable: bottle-only entry cannot be changed to a delivery'
        using errcode = 'P0001';
    end if;
    if p_returned_qty is null or p_returned_qty <= 0 then
      raise exception 'invalid_returned_qty: returned_qty must be positive for bottle-only entries'
        using errcode = 'P0001';
    end if;
    if p_total_cash is null or p_total_cash <> 0 then
      raise exception 'bottle_only_no_cash: bottle-only entries cannot carry cash'
        using errcode = 'P0001';
    end if;

    perform set_config('wf.suppress_entry_update_notify', '1', true);
    update daily_entries
       set delivered_qty    = 0,
           returned_qty     = p_returned_qty,
           amount_collected = 0,
           received_by      = v_stored_receiver,
           notes            = nullif(btrim(coalesce(p_notes, '')), ''),
           change_reason    = v_reason
     where id = v_entry.id;
    perform set_config('wf.suppress_entry_update_notify', '', true);

    if v_entry.agent_id is not null then
      v_resulting_bal := agent_outstanding(v_entry.agent_id);
    else
      v_resulting_bal := 0;
    end if;

    if v_entry.returned_qty <> p_returned_qty then
      v_changes := array_append(v_changes,
        'ပြန် ' || v_entry.returned_qty || '→' || p_returned_qty || ' ဗူး');
    end if;
    v_om_body := 'ဗူးခွံပြန်ယူ မှတ်တမ်း ပြင်ဆင် — ' || v_agent_label
      || ' (' || v_actor_name || ')'
      || case when array_length(v_changes, 1) > 0
              then ' · ' || array_to_string(v_changes, ' · ')
              else '' end
      || ' · အကြောင်းရင်း: ' || v_reason;
    for v_recip in select public.om_recipients(v_uid) loop
      perform public.insert_notification(
        v_recip, 'entry_edit', 'ဗူးခွံပြန်ယူ မှတ်တမ်း ပြင်ဆင်',
        v_om_body, '/entries', 'high', 'entry_edit:' || v_entry.id
      );
    end loop;

    perform public.send_entry_agent_receipt(
      v_entry.agent_id, v_uid, v_entry.id, v_entry.entry_date,
      0, p_returned_qty, 0::bigint, 0::bigint, 0::bigint, 0::bigint, 0::bigint,
      v_resulting_bal, v_receiver, true
    );

    return jsonb_build_object(
      'entry_id', v_entry.id,
      'amount', 0::bigint,
      'to_today', 0::bigint,
      'to_old', 0::bigint,
      'advance', 0::bigint,
      'resulting_balance', v_resulting_bal
    );
  end if;

  -- Branch 2: delivery row (delivered_qty > 0)
  if p_delivered_qty = 0 and coalesce(p_returned_qty, 0) > 0 then
    raise exception 'entry_type_immutable: delivery entry cannot be changed to bottle-only'
      using errcode = 'P0001';
  end if;
  if p_delivered_qty is null or p_delivered_qty <= 0 then
    raise exception 'invalid_delivered_qty: delivered_qty must be positive'
      using errcode = 'P0001';
  end if;
  if p_returned_qty is null or p_returned_qty < 0 then
    raise exception 'invalid_returned_qty: returned_qty cannot be negative'
      using errcode = 'P0001';
  end if;
  if p_total_cash is null or p_total_cash < 0 then
    raise exception 'invalid_cash: total cash cannot be negative'
      using errcode = 'P0001';
  end if;

  v_new_amount := p_delivered_qty::bigint * v_entry.unit_price;

  if v_entry.agent_id is null then
    v_old_total_cash := v_entry.amount_collected;
    v_to_today := p_total_cash;
    v_resulting_bal := v_new_amount - p_total_cash;
  else
    select coalesce(sum(amount), 0),
           coalesce(sum(case when kind = 'old_debt' then amount else 0 end), 0),
           coalesce(sum(case when kind = 'regular' then amount else 0 end), 0),
           count(*)
      into v_linked_sum, v_old_debt_sum, v_old_reg_sum, v_old_linked_cnt
      from agent_payments
     where source_entry_id = v_entry.id;

    v_old_total_cash := v_entry.amount_collected + v_linked_sum;
    v_outstanding_now := agent_outstanding(v_entry.agent_id);
    v_base := v_outstanding_now - (v_entry.amount - v_entry.amount_collected) + v_linked_sum;
    v_to_today := least(p_total_cash, greatest(v_new_amount, 0::bigint));
    v_to_old   := least(p_total_cash - v_to_today, greatest(v_base, 0::bigint));
    v_advance  := p_total_cash - v_to_today - v_to_old;
    v_resulting_bal := v_base + v_new_amount - p_total_cash;

    v_need_rewrite :=
         v_old_debt_sum <> v_to_old
      or v_old_reg_sum  <> v_advance
      or v_old_linked_cnt <> (
           (case when v_to_old > 0 then 1 else 0 end)
           + (case when v_advance > 0 then 1 else 0 end)
         );

    -- Part B: suppress payment INSERT/UPDATE/DELETE notifications during
    -- linked-payment rewrite inside edit_daily_entry().
    perform set_config('wf.suppress_payment_notify', '1', true);

    if v_need_rewrite then
      delete from agent_payments
       where source_entry_id = v_entry.id;

      if v_to_old > 0 then
        insert into agent_payments (
          payment_date, agent_id, agent_name, amount, method, kind,
          notes, created_by, received_by, source_entry_id
        ) values (
          v_entry.entry_date, v_entry.agent_id, v_entry.agent_name,
          v_to_old, 'cash', 'old_debt',
          'ရေပို့မှတ်တမ်းနှင့်အတူ ပေးချေသည်',
          v_uid, v_receiver, v_entry.id
        );
      end if;

      if v_advance > 0 then
        insert into agent_payments (
          payment_date, agent_id, agent_name, amount, method, kind,
          notes, created_by, received_by, source_entry_id
        ) values (
          v_entry.entry_date, v_entry.agent_id, v_entry.agent_name,
          v_advance, 'cash', 'regular',
          'ရေပို့မှတ်တမ်းနှင့်အတူ ပိုပေးငွေ',
          v_uid, v_receiver, v_entry.id
        );
      end if;
    elsif v_old_linked_cnt > 0 and exists (
      select 1 from agent_payments
       where source_entry_id = v_entry.id
         and received_by is distinct from v_receiver
    ) then
      update agent_payments
         set received_by   = v_receiver,
             change_reason = v_reason
       where source_entry_id = v_entry.id;
    end if;

    perform set_config('wf.suppress_payment_notify', '', true);
  end if;

  perform set_config('wf.suppress_entry_update_notify', '1', true);
  update daily_entries
     set delivered_qty    = p_delivered_qty,
         returned_qty     = p_returned_qty,
         amount_collected = v_to_today,
         received_by      = v_stored_receiver,
         notes            = nullif(btrim(coalesce(p_notes, '')), ''),
         change_reason    = v_reason
   where id = v_entry.id;
  perform set_config('wf.suppress_entry_update_notify', '', true);

  -- Part C: ONE OM edit notice with compact before->after changes.
  if v_entry.delivered_qty <> p_delivered_qty then
    v_changes := array_append(v_changes,
      'ပို့ ' || v_entry.delivered_qty || '→' || p_delivered_qty || ' ဗူး');
  end if;
  if v_entry.returned_qty <> p_returned_qty then
    v_changes := array_append(v_changes,
      'ပြန် ' || v_entry.returned_qty || '→' || p_returned_qty || ' ဗူး');
  end if;
  if v_entry.amount <> v_new_amount then
    v_changes := array_append(v_changes,
      'ကျသင့်ငွေ ' || to_char(v_entry.amount, 'FM999,999,999,999')
        || '→' || to_char(v_new_amount, 'FM999,999,999,999') || ' ကျပ်');
  end if;
  if v_old_total_cash <> p_total_cash then
    v_changes := array_append(v_changes,
      'လက်ခံငွေ ' || to_char(v_old_total_cash, 'FM999,999,999,999')
        || '→' || to_char(p_total_cash, 'FM999,999,999,999') || ' ကျပ်');
  end if;

  v_om_body := 'ရေပို့မှတ်တမ်း ပြင်ဆင် — ' || v_agent_label
    || ' (' || v_actor_name || ')'
    || case when array_length(v_changes, 1) > 0
            then ' · ' || array_to_string(v_changes, ' · ')
            else '' end
    || ' · အကြောင်းရင်း: ' || v_reason;

  for v_recip in select public.om_recipients(v_uid) loop
    perform public.insert_notification(
      v_recip, 'entry_edit', 'ရေပို့မှတ်တမ်း ပြင်ဆင်',
      v_om_body, '/entries', 'high', 'entry_edit:' || v_entry.id
    );
  end loop;

  -- Part D: ONE unified agent updated receipt (ပြင်ဆင်ပြီး).
  perform public.send_entry_agent_receipt(
    v_entry.agent_id, v_uid, v_entry.id, v_entry.entry_date,
    p_delivered_qty, p_returned_qty,
    v_new_amount, p_total_cash, v_to_today, v_to_old, v_advance,
    v_resulting_bal, v_receiver, true
  );

  return jsonb_build_object(
    'entry_id', v_entry.id,
    'amount', v_new_amount,
    'to_today', v_to_today,
    'to_old', v_to_old,
    'advance', v_advance,
    'resulting_balance', v_resulting_bal
  );
end $$;

revoke all on function public.edit_daily_entry(uuid, integer, integer, bigint, uuid, text, text) from public, anon;
grant execute on function public.edit_daily_entry(uuid, integer, integer, bigint, uuid, text, text) to authenticated;

-- =========================================================================
-- Part C & D: Edit / Delete notification triggers on daily_entries,
-- agent_payments, and expenses
-- =========================================================================

-- 1) daily_entries BEFORE DELETE: stash linked payments sum before RI cascade.
create or replace function public.entries_before_delete_stash() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_linked bigint;
begin
  select coalesce(sum(amount), 0) into v_linked
    from public.agent_payments
   where source_entry_id = old.id;
  perform set_config('wf.del_entry_id', old.id::text, true);
  perform set_config('wf.del_entry_linked_sum', v_linked::text, true);
  return old;
end $$;

revoke all on function public.entries_before_delete_stash() from public, anon, authenticated;

drop trigger if exists entries_before_delete_stash_trg on public.daily_entries;
create trigger entries_before_delete_stash_trg
  before delete on public.daily_entries
  for each row execute function public.entries_before_delete_stash();

-- 2) daily_entries AFTER UPDATE OR DELETE
create or replace function public.notify_on_entry_change() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_actor        uuid := auth.uid();
  v_actor_name   text;
  v_agent_label  text;
  v_changes      text[] := '{}';
  v_om_body      text;
  v_recip        uuid;
  v_agent_user   uuid;
  v_linked_sum   bigint := 0;
  v_linked_rem   bigint := 0;
  v_total_cash   bigint := 0;
  v_new_balance  bigint := 0;
  v_reason       text;
  v_cancel_body  text;
begin
  if tg_op = 'UPDATE' then
    -- edit_daily_entry already emits the unified OM edit + agent receipt.
    if coalesce(current_setting('wf.suppress_entry_update_notify', true), '') = '1' then
      return new;
    end if;

    -- Skip pure change_reason pre-delete stamps (no business fields changed).
    if new.delivered_qty is not distinct from old.delivered_qty
       and new.returned_qty is not distinct from old.returned_qty
       and new.amount is not distinct from old.amount
       and new.amount_collected is not distinct from old.amount_collected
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

    if old.delivered_qty <> new.delivered_qty then
      v_changes := array_append(v_changes,
        'ပို့ ' || old.delivered_qty || '→' || new.delivered_qty || ' ဗူး');
    end if;
    if old.returned_qty <> new.returned_qty then
      v_changes := array_append(v_changes,
        'ပြန် ' || old.returned_qty || '→' || new.returned_qty || ' ဗူး');
    end if;
    if old.amount <> new.amount then
      v_changes := array_append(v_changes,
        'ကျသင့်ငွေ ' || to_char(old.amount, 'FM999,999,999,999')
          || '→' || to_char(new.amount, 'FM999,999,999,999') || ' ကျပ်');
    end if;
    if old.amount_collected <> new.amount_collected then
      v_changes := array_append(v_changes,
        'လက်ခံငွေ ' || to_char(old.amount_collected, 'FM999,999,999,999')
          || '→' || to_char(new.amount_collected, 'FM999,999,999,999') || ' ကျပ်');
    end if;

    v_reason := nullif(btrim(coalesce(new.change_reason, '')), '');
    v_om_body := case when new.delivered_qty = 0
                      then 'ဗူးခွံပြန်ယူ မှတ်တမ်း ပြင်ဆင် — '
                      else 'ရေပို့မှတ်တမ်း ပြင်ဆင် — ' end
      || v_agent_label || ' (' || v_actor_name || ')'
      || case when array_length(v_changes, 1) > 0
              then ' · ' || array_to_string(v_changes, ' · ')
              else '' end
      || case when v_reason is not null
              then ' · အကြောင်းရင်း: ' || v_reason
              else '' end;

    for v_recip in select public.om_recipients(v_actor) loop
      perform public.insert_notification(
        v_recip, 'entry_edit',
        case when new.delivered_qty = 0
             then 'ဗူးခွံပြန်ယူ မှတ်တမ်း ပြင်ဆင်'
             else 'ရေပို့မှတ်တမ်း ပြင်ဆင်' end,
        v_om_body, '/entries', 'high', 'entry_edit:' || new.id
      );
    end loop;

    if new.agent_id is not null then
      select coalesce(sum(amount), 0) into v_linked_sum
        from public.agent_payments where source_entry_id = new.id;
      v_new_balance := public.agent_outstanding(new.agent_id);
      perform public.send_entry_agent_receipt(
        new.agent_id, v_actor, new.id, new.entry_date,
        new.delivered_qty, new.returned_qty,
        new.amount, new.amount_collected + v_linked_sum,
        new.amount_collected,
        coalesce((select sum(amount) from public.agent_payments where source_entry_id = new.id and kind = 'old_debt'), 0)::bigint,
        coalesce((select sum(amount) from public.agent_payments where source_entry_id = new.id and kind = 'regular'), 0)::bigint,
        v_new_balance, coalesce(new.received_by, new.created_by), true
      );
    end if;

    return new;
  end if;

  -- DELETE branch
  v_actor_name := coalesce(public.profile_display_label(v_actor), '—');
  v_agent_label := coalesce(
    old.agent_name,
    (select name from public.agents where id = old.agent_id),
    '—'
  );
  if coalesce(current_setting('wf.del_entry_id', true), '') = old.id::text then
    v_linked_sum := coalesce(nullif(current_setting('wf.del_entry_linked_sum', true), '')::bigint, 0);
  else
    select coalesce(sum(amount), 0) into v_linked_sum
      from public.agent_payments where source_entry_id = old.id;
  end if;
  v_total_cash := old.amount_collected + v_linked_sum;
  v_reason := nullif(btrim(coalesce(old.change_reason, '')), '');

  if old.delivered_qty = 0 then
    v_om_body := 'ဗူးခွံပြန်ယူ မှတ်တမ်း ဖျက်သိမ်း — ' || v_agent_label
      || ' (' || v_actor_name || ')'
      || ' · ပြန် ' || old.returned_qty || ' ဗူး'
      || case when v_reason is not null then ' · အကြောင်းရင်း: ' || v_reason else '' end;
  else
    v_om_body := 'ရေပို့မှတ်တမ်း ဖျက်သိမ်း — ' || v_agent_label
      || ' (' || v_actor_name || ')'
      || ' · ပို့ ' || old.delivered_qty || ' ဗူး · ပြန် ' || old.returned_qty || ' ဗူး'
      || ' · ကျသင့်ငွေ ' || to_char(old.amount, 'FM999,999,999,999') || ' ကျပ်'
      || ' · လက်ခံငွေ ' || to_char(v_total_cash, 'FM999,999,999,999') || ' ကျပ်'
      || case when v_reason is not null then ' · အကြောင်းရင်း: ' || v_reason else '' end;
  end if;

  for v_recip in select public.om_recipients(v_actor) loop
    perform public.insert_notification(
      v_recip, 'entry_delete',
      case when old.delivered_qty = 0
           then 'ဗူးခွံပြန်ယူ မှတ်တမ်း ဖျက်သိမ်း'
           else 'ရေပို့မှတ်တမ်း ဖျက်သိမ်း' end,
      v_om_body, '/entries', 'high', 'entry_delete:' || old.id
    );
  end loop;

  -- Part D: ONE agent cancellation notice with exact post-cascade balance.
  if old.agent_id is not null then
    select id into v_agent_user
      from public.profiles
     where agent_id = old.agent_id and active and id is distinct from v_actor
     limit 1;
    if v_agent_user is not null then
      -- Account for any linked payments not yet removed by the RI cascade
      -- trigger so resulting balance is exact regardless of trigger order.
      select coalesce(sum(amount), 0) into v_linked_rem
        from public.agent_payments where source_entry_id = old.id;
      v_new_balance := public.agent_outstanding(old.agent_id) + v_linked_rem;

      if old.delivered_qty = 0 then
        v_cancel_body := old.entry_date::text || ' — ဗူးခွံပြန်အပ် ' || old.returned_qty
          || ' ဗူး မှတ်တမ်းကို ဖျက်သိမ်းပြီးပါပြီ · ' || public.format_balance_mmk(v_new_balance);
      else
        v_cancel_body := old.entry_date::text || ' — ပို့ ' || old.delivered_qty
          || ' ဗူး · ပြန် ' || old.returned_qty || ' ဗူး · လက်ခံငွေ '
          || to_char(v_total_cash, 'FM999,999,999,999')
          || ' ကျပ် မှတ်တမ်းကို ဖျက်သိမ်းပြီးပါပြီ · ' || public.format_balance_mmk(v_new_balance);
      end if;

      perform public.insert_notification(
        v_agent_user, 'receipt', 'မှတ်တမ်း ဖျက်သိမ်း', v_cancel_body,
        '/my', 'normal', 'entry_delete:' || old.id
      );
    end if;
  end if;

  return old;
end $$;

revoke all on function public.notify_on_entry_change() from public, anon, authenticated;

drop trigger if exists entries_notify_change on public.daily_entries;
create trigger entries_notify_change
  after update or delete on public.daily_entries
  for each row execute function public.notify_on_entry_change();

-- 3) agent_payments AFTER UPDATE OR DELETE (standalone only; skips
--    edit_daily_entry rewrites and entry-delete cascades).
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

  return old;
end $$;

revoke all on function public.notify_on_payment_change() from public, anon, authenticated;

drop trigger if exists payments_notify_change on public.agent_payments;
create trigger payments_notify_change
  after update or delete on public.agent_payments
  for each row execute function public.notify_on_payment_change();

-- 4) expenses AFTER UPDATE OR DELETE
create or replace function public.notify_on_expense_change() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_actor      uuid := auth.uid();
  v_actor_name text;
  v_changes    text[] := '{}';
  v_reason     text;
  v_om_body    text;
  v_recip      uuid;
begin
  if tg_op = 'UPDATE' then
    -- Ignore pure change_reason pre-delete stamps.
    if new.title is not distinct from old.title
       and new.amount is not distinct from old.amount
       and new.category_id is not distinct from old.category_id
       and new.notes is not distinct from old.notes then
      return new;
    end if;

    v_actor_name := coalesce(public.profile_display_label(v_actor), '—');
    if old.amount <> new.amount then
      v_changes := array_append(v_changes,
        'ပမာဏ ' || to_char(old.amount, 'FM999,999,999,999')
          || '→' || to_char(new.amount, 'FM999,999,999,999') || ' ကျပ်');
    end if;
    if old.title is distinct from new.title then
      v_changes := array_append(v_changes, old.title || '→' || new.title);
    end if;
    v_reason := nullif(btrim(coalesce(new.change_reason, '')), '');

    v_om_body := 'အသုံးစရိတ် ပြင်ဆင် — ' || coalesce(new.title, '—')
      || ' (' || v_actor_name || ')'
      || case when array_length(v_changes, 1) > 0
              then ' · ' || array_to_string(v_changes, ' · ')
              else '' end
      || case when v_reason is not null then ' · အကြောင်းရင်း: ' || v_reason else '' end;

    for v_recip in select public.om_recipients(v_actor) loop
      perform public.insert_notification(
        v_recip, 'expense_edit', 'အသုံးစရိတ် ပြင်ဆင်',
        v_om_body, '/expenses', 'high', 'expense_edit:' || new.id
      );
    end loop;

    return new;
  end if;

  -- DELETE branch
  v_actor_name := coalesce(public.profile_display_label(v_actor), '—');
  v_reason := nullif(btrim(coalesce(old.change_reason, '')), '');

  v_om_body := 'အသုံးစရိတ် ဖျက်သိမ်း — ' || coalesce(old.title, '—')
    || ' (' || v_actor_name || ')'
    || ' · ' || to_char(old.amount, 'FM999,999,999,999') || ' ကျပ်'
    || ' (' || old.expense_date::text || ')'
    || case when v_reason is not null then ' · အကြောင်းရင်း: ' || v_reason else '' end;

  for v_recip in select public.om_recipients(v_actor) loop
    perform public.insert_notification(
      v_recip, 'expense_delete', 'အသုံးစရိတ် ဖျက်သိမ်း',
      v_om_body, '/expenses', 'high', 'expense_delete:' || old.id
    );
  end loop;

  return old;
end $$;

revoke all on function public.notify_on_expense_change() from public, anon, authenticated;

drop trigger if exists expenses_notify_change on public.expenses;
create trigger expenses_notify_change
  after update or delete on public.expenses
  for each row execute function public.notify_on_expense_change();
