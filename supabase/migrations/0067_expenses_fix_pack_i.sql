-- 0067_expenses_fix_pack_i.sql — Fix Pack I: Expenses page DB fixes (I-A through I-F).
--
-- Applies on top of 0001–0066. Do NOT modify earlier migrations.
--
-- Summary (owner-approved 2026-12-23):
--   I-A (I2)  — Atomic RPC public.delete_expense(p_expense_id, p_reason):
--               SECURITY DEFINER, is_owner_manager() gate, explicitly enforces
--               settlement_expense_immutable, same-day (Asia/Yangon), month_locked,
--               and trimmed reason >= 2 chars, then stamps change_reason and
--               deletes in ONE transaction (0064 M3 delete_agent_payment parity).
--   I-B (I3)  — Protect reserved auto-booked category ('ဗူးအပေါင် ဈေးကွာ') in DB:
--               (a) expense_categories_name_nonblank CHECK (btrim(name) <> '');
--               (b) BEFORE UPDATE OR DELETE trigger on expense_categories blocking
--                   rename/delete of 'ဗူးအပေါင် ဈေးကွာ';
--               (c) BEFORE INSERT OR UPDATE trigger on expenses blocking manual
--                   rows (source_settlement_id IS NULL) from using 'ဗူးအပေါင် ဈေးကွာ'.
--   I-C (I6)  — Input & change-reason validation hardening:
--               (a) VALIDATE CONSTRAINT expenses_amount_positive, drop redundant
--                   expenses_amount_check (amount >= 0);
--               (b) expenses_title_nonblank CHECK (btrim(title) <> '');
--               (c) tighten guard_expense_change_reason() to >= 2 chars on UPDATE
--                   & DELETE and include notes in v_changed;
--               (d) extend z_expenses_immutable_columns to include client_request_id.
--   I-D (I5)  — Idempotency & 15-min cross-OM duplicate check:
--               (a) add expenses.client_request_id uuid + unique partial index;
--               (b) public.create_expense(p_title, p_amount, p_category_id,
--                   p_notes, p_expense_date, p_client_request_id) returning
--                   public.expenses (OM gate, required non-reserved category,
--                   idempotent replay on client_request_id);
--               (c) public.check_recent_duplicate_expense_any(p_title, p_amount,
--                   p_expense_date) returning (found, created_at, creator_display).
--   I-E (I15) — Enrich notify_on_expense_change() UPDATE body with category name
--               change and notes-edited indicator while preserving pure
--               change_reason pre-delete stamp skip.
--   I-F (I9)  — Add descending composite indexes matching ExpensesPage ordering:
--               expenses_date_created_desc_idx (expense_date desc, created_at desc, id desc)
--               and expenses_created_desc_idx (created_at desc, id desc).

-- =========================================================================
-- I-F (I9): Composite descending indexes on public.expenses
-- =========================================================================
create index if not exists expenses_date_created_desc_idx
  on public.expenses (expense_date desc, created_at desc, id desc);

create index if not exists expenses_created_desc_idx
  on public.expenses (created_at desc, id desc);

-- =========================================================================
-- I-D (I5) schema: client_request_id + unique partial index on public.expenses
-- =========================================================================
alter table public.expenses
  add column if not exists client_request_id uuid;

create unique index if not exists expenses_client_request_id_uidx
  on public.expenses (client_request_id)
  where client_request_id is not null;

-- =========================================================================
-- I-C (I6): Constraints & immutable columns on public.expenses
-- =========================================================================
alter table public.expenses
  validate constraint expenses_amount_positive;

alter table public.expenses
  drop constraint if exists expenses_amount_check;

do $$
begin
  alter table public.expenses
    add constraint expenses_title_nonblank check (btrim(title) <> '');
exception when duplicate_object then null;
end $$;

drop trigger if exists z_expenses_immutable_columns on public.expenses;
create trigger z_expenses_immutable_columns
  before update on public.expenses
  for each row execute function public.guard_immutable_columns(
    'created_at', 'created_by', 'expense_date', 'client_request_id'
  );

-- Tighten guard_expense_change_reason(): >= 2 chars on UPDATE & DELETE,
-- and include notes in business-field change detection.
create or replace function public.guard_expense_change_reason() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_changed boolean := false;
begin
  if tg_op = 'DELETE' then
    if char_length(btrim(coalesce(old.change_reason, ''))) < 2 then
      raise exception 'change_reason_required: change reason must be at least 2 characters before delete'
        using errcode = 'P0001';
    end if;
    return old;
  end if;

  v_changed :=
       new.amount       is distinct from old.amount
    or new.expense_date is distinct from old.expense_date
    or new.title        is distinct from old.title
    or new.category_id  is distinct from old.category_id
    or new.notes        is distinct from old.notes;

  if v_changed and char_length(btrim(coalesce(new.change_reason, ''))) < 2 then
    raise exception 'change_reason_required: change reason must be at least 2 characters when editing business fields'
      using errcode = 'P0001';
  end if;

  return new;
end $$;

revoke all on function public.guard_expense_change_reason() from public, anon, authenticated;

-- =========================================================================
-- I-B (I3): Protect reserved auto-booked category ('ဗူးအပေါင် ဈေးကွာ')
-- =========================================================================
do $$
begin
  alter table public.expense_categories
    add constraint expense_categories_name_nonblank check (btrim(name) <> '');
exception when duplicate_object then null;
end $$;

create or replace function public.guard_reserved_expense_category() returns trigger
language plpgsql
set search_path = public
as $$
begin
  if old.name = 'ဗူးအပေါင် ဈေးကွာ' then
    if tg_op = 'DELETE' then
      raise exception 'reserved_category_immutable: စာရင်းပိတ် ဈေးကွာ အမျိုးအစားကို ဖျက်၍ မရပါ'
        using errcode = 'P0001';
    end if;
    if new.name is distinct from old.name then
      raise exception 'reserved_category_immutable: စာရင်းပိတ် ဈေးကွာ အမျိုးအစား အမည်ကို ပြောင်းလဲ၍ မရပါ'
        using errcode = 'P0001';
    end if;
  end if;

  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end $$;

revoke all on function public.guard_reserved_expense_category() from public, anon, authenticated;

drop trigger if exists categories_guard_reserved on public.expense_categories;
create trigger categories_guard_reserved
  before update or delete on public.expense_categories
  for each row execute function public.guard_reserved_expense_category();

create or replace function public.guard_manual_auto_category() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_cat_name text;
begin
  -- Closeout auto-booked expenses carry source_settlement_id IS NOT NULL.
  if new.source_settlement_id is null and new.category_id is not null then
    -- Preserve an already-assigned legacy category if an UPDATE does not change it.
    if tg_op = 'UPDATE' and old.category_id is not distinct from new.category_id then
      return new;
    end if;

    select name into v_cat_name
      from public.expense_categories
     where id = new.category_id;

    if v_cat_name = 'ဗူးအပေါင် ဈေးကွာ' then
      raise exception 'auto_category_reserved: စာရင်းပိတ် ဈေးကွာ အမျိုးအစားကို ကိုယ်တိုင် ရွေးချယ်၍ မရပါ'
        using errcode = 'P0001';
    end if;
  end if;

  return new;
end $$;

revoke all on function public.guard_manual_auto_category() from public, anon, authenticated;

drop trigger if exists expenses_guard_auto_category on public.expenses;
create trigger expenses_guard_auto_category
  before insert or update on public.expenses
  for each row execute function public.guard_manual_auto_category();

-- =========================================================================
-- I-D (I5): Idempotent public.create_expense(...) RPC
-- =========================================================================
create or replace function public.create_expense(
  p_title             text,
  p_amount            bigint,
  p_category_id       uuid,
  p_notes             text default null,
  p_expense_date      date default null,
  p_client_request_id uuid default null
) returns public.expenses
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid      uuid := auth.uid();
  v_existing public.expenses%rowtype;
  v_title    text := btrim(coalesce(p_title, ''));
  v_notes    text := nullif(btrim(coalesce(p_notes, '')), '');
  v_date     date := coalesce(p_expense_date, (now() at time zone 'Asia/Yangon')::date);
  v_cat_name text;
  v_saved    public.expenses%rowtype;
begin
  if v_uid is null or not public.is_owner_manager() then
    raise exception 'forbidden: owner or manager only'
      using errcode = '42501';
  end if;

  -- Idempotent replay check before validation/write.
  if p_client_request_id is not null then
    select * into v_existing
      from public.expenses
     where client_request_id = p_client_request_id;
    if v_existing.id is not null then
      return v_existing;
    end if;
  end if;

  if v_title = '' then
    raise exception 'invalid_title: အကြောင်းအရာ ထည့်ပါ'
      using errcode = 'P0001';
  end if;

  if p_amount is null or p_amount <= 0 then
    raise exception 'invalid_amount: ပမာဏ 0 ထက် ကြီးရပါမယ်'
      using errcode = 'P0001';
  end if;

  if p_category_id is null then
    raise exception 'category_required: အမျိုးအစား ရွေးပါ'
      using errcode = 'P0001';
  end if;

  select name into v_cat_name
    from public.expense_categories
   where id = p_category_id;
  if v_cat_name is null then
    raise exception 'invalid_category: အမျိုးအစား မတွေ့ပါ'
      using errcode = 'P0001';
  end if;
  if v_cat_name = 'ဗူးအပေါင် ဈေးကွာ' then
    raise exception 'auto_category_reserved: စာရင်းပိတ် ဈေးကွာ အမျိုးအစားကို ကိုယ်တိုင် ရွေးချယ်၍ မရပါ'
      using errcode = 'P0001';
  end if;

  begin
    insert into public.expenses (
      expense_date, category_id, title, amount, notes, client_request_id
    ) values (
      v_date, p_category_id, v_title, p_amount, v_notes, p_client_request_id
    )
    returning * into v_saved;
  exception when unique_violation then
    if p_client_request_id is not null then
      select * into v_existing
        from public.expenses
       where client_request_id = p_client_request_id;
      if v_existing.id is not null then
        return v_existing;
      end if;
    end if;
    raise;
  end;

  return v_saved;
end $$;

revoke all on function public.create_expense(text, bigint, uuid, text, date, uuid) from public, anon;
grant execute on function public.create_expense(text, bigint, uuid, text, date, uuid) to authenticated;

-- =========================================================================
-- I-D (I5): Cross-OM 15-min duplicate check for manual expenses
--   Returns (found, created_at, creator_display) ONLY — no ids or notes.
-- =========================================================================
create or replace function public.check_recent_duplicate_expense_any(
  p_title        text,
  p_amount       bigint,
  p_expense_date date
)
returns table(found boolean, created_at timestamptz, creator_display text)
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_uid        uuid := auth.uid();
  v_norm_title text := lower(btrim(coalesce(p_title, '')));
  v_created_at timestamptz;
  v_created_by uuid;
begin
  if v_uid is null or not public.is_owner_manager() then
    raise exception 'forbidden: owner or manager only'
      using errcode = '42501';
  end if;

  if v_norm_title = '' or p_amount is null or p_amount <= 0 or p_expense_date is null then
    return query select false, null::timestamptz, null::text;
    return;
  end if;

  select e.created_at, e.created_by
    into v_created_at, v_created_by
    from public.expenses e
   where e.expense_date = p_expense_date
     and e.amount = p_amount
     and lower(btrim(e.title)) = v_norm_title
     and e.source_settlement_id is null
     and e.created_at >= now() - interval '15 minutes'
     and e.created_at <= now() + interval '1 minute'
   order by e.created_at desc, e.id desc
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

revoke all on function public.check_recent_duplicate_expense_any(text, bigint, date) from public, anon;
grant execute on function public.check_recent_duplicate_expense_any(text, bigint, date) to authenticated;

-- =========================================================================
-- I-A (I2): Atomic public.delete_expense(p_expense_id, p_reason)
--   Enforces is_owner_manager(), settlement_expense_immutable, same-day
--   (Asia/Yangon), month-lock, and trimmed reason >= 2 chars, then stamps
--   change_reason and deletes in ONE transaction.
-- =========================================================================
create or replace function public.delete_expense(
  p_expense_id uuid,
  p_reason     text
) returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid       uuid := auth.uid();
  v_row       public.expenses%rowtype;
  v_exp_month date;
  v_reason    text := btrim(coalesce(p_reason, ''));
begin
  if v_uid is null or not public.is_owner_manager() then
    raise exception 'forbidden: owner or manager only'
      using errcode = '42501';
  end if;

  select * into v_row
    from public.expenses
   where id = p_expense_id
     for update;
  if v_row.id is null then
    raise exception 'expense_not_found'
      using errcode = 'P0001';
  end if;

  if v_row.source_settlement_id is not null then
    raise exception 'settlement_expense_immutable: close-out price difference expenses cannot be edited or deleted'
      using errcode = 'P0001';
  end if;

  -- Same-day guard (SPEC rule 4): ALL roles, Owner included.
  if (v_row.created_at at time zone 'Asia/Yangon')::date
     <> (now() at time zone 'Asia/Yangon')::date then
    raise exception 'same_day_only: records can only be edited or deleted on the day they were created'
      using errcode = 'P0001';
  end if;

  -- Month lock (SPEC rule 6): ALL roles, Owner included.
  v_exp_month := date_trunc('month', v_row.expense_date)::date;
  if exists (select 1 from public.month_locks where month = v_exp_month) then
    raise exception 'month_locked: % is locked', v_exp_month
      using errcode = 'P0001';
  end if;

  if char_length(v_reason) < 2 then
    raise exception 'change_reason_required: change reason must be at least 2 characters'
      using errcode = 'P0001';
  end if;

  -- Stamp reason and delete in ONE transaction. notify_on_expense_change()
  -- skips the stamp-only UPDATE and emits the DELETE notice with
  -- old.change_reason populated.
  update public.expenses
     set change_reason = v_reason
   where id = v_row.id;

  delete from public.expenses
   where id = v_row.id;
end $$;

revoke all on function public.delete_expense(uuid, text) from public, anon;
grant execute on function public.delete_expense(uuid, text) to authenticated;

-- =========================================================================
-- I-E (I15): Enrich notify_on_expense_change() with category & notes details
-- =========================================================================
create or replace function public.notify_on_expense_change() returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_actor      uuid := auth.uid();
  v_actor_name text;
  v_changes    text[] := '{}';
  v_old_cat    text;
  v_new_cat    text;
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
    if old.category_id is distinct from new.category_id then
      select name into v_old_cat from public.expense_categories where id = old.category_id;
      select name into v_new_cat from public.expense_categories where id = new.category_id;
      v_changes := array_append(v_changes,
        'အမျိုးအစား ' || coalesce(v_old_cat, '—') || '→' || coalesce(v_new_cat, '—'));
    end if;
    if old.notes is distinct from new.notes then
      v_changes := array_append(v_changes, 'မှတ်ချက် ပြင်ဆင်');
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
