-- 0073_settings_fix_pack_o.sql — Fix Pack O: SettingsPage & MonthLockCard DB hardening.
--
-- 1. O2 (Q1=A): Validate all known app_settings keys in a BEFORE INSERT OR UPDATE
--    trigger (guard_app_settings_write) and stamp server-side updated_at := now().
--    Blocks blank/overlong factory_name, invalid phone/address, negative or
--    non-integer default_price_per_bottle / default_deposit_per_bottle,
--    out-of-range debt_alert_days / refresh_seconds, and unparseable last_backup_at.
--    Compatible with 23_same_day_detection.sql (now()::text) and JS ISO-8601 strings.
-- 2. O2 (Q1=A): Harden public_factory_name() so blank/whitespace factory_name falls
--    back to the generic 'ရေသန့်စက်ရုံ' title (preserving anon + authenticated ACL).
-- 3. O4 (Q1=A): Pin new.locked_by := auth.uid() in guard_month_locks_insert() for
--    authenticated/anon callers so managers/co-owners cannot spoof lock attribution.
--
-- Security: all trigger functions set search_path = public and revoke EXECUTE from
-- public, anon, authenticated; public_factory_name() retains search_path = public
-- and explicit anon/authenticated EXECUTE only (function_search_path_mutable = 0).

-- =========================================================================
-- 1. O2 (Q1=A) — app_settings validation + server-side updated_at trigger
-- =========================================================================
create or replace function public.guard_app_settings_write() returns trigger
language plpgsql
set search_path = public
as $$
declare
  v_str text;
  v_num numeric;
begin
  if new.key is null or btrim(new.key) = '' then
    raise exception 'setting_invalid_key: setting key cannot be blank'
      using errcode = 'P0001';
  end if;

  if new.value is null then
    raise exception 'setting_invalid_value: setting value cannot be null'
      using errcode = 'P0001';
  end if;

  case new.key
    when 'factory_name' then
      if jsonb_typeof(new.value) <> 'string' then
        raise exception 'factory_name_blank: factory_name must be a non-blank string'
          using errcode = 'P0001';
      end if;
      v_str := btrim(new.value #>> '{}');
      if v_str = '' then
        raise exception 'factory_name_blank: factory_name cannot be blank'
          using errcode = 'P0001';
      end if;
      if char_length(v_str) > 120 then
        raise exception 'factory_name_too_long: factory_name must be at most 120 characters'
          using errcode = 'P0001';
      end if;
      new.value := to_jsonb(v_str);

    when 'factory_phone' then
      if jsonb_typeof(new.value) not in ('string', 'null') then
        raise exception 'setting_invalid_phone: factory_phone must be a string'
          using errcode = 'P0001';
      end if;
      if jsonb_typeof(new.value) = 'string' then
        v_str := btrim(new.value #>> '{}');
        if char_length(v_str) > 120 then
          raise exception 'setting_invalid_phone: factory_phone must be at most 120 characters'
            using errcode = 'P0001';
        end if;
        new.value := to_jsonb(v_str);
      end if;

    when 'factory_address' then
      if jsonb_typeof(new.value) not in ('string', 'null') then
        raise exception 'setting_invalid_address: factory_address must be a string'
          using errcode = 'P0001';
      end if;
      if jsonb_typeof(new.value) = 'string' then
        v_str := btrim(new.value #>> '{}');
        if char_length(v_str) > 300 then
          raise exception 'setting_invalid_address: factory_address must be at most 300 characters'
            using errcode = 'P0001';
        end if;
        new.value := to_jsonb(v_str);
      end if;

    when 'default_price_per_bottle', 'default_deposit_per_bottle' then
      if jsonb_typeof(new.value) <> 'number' then
        raise exception 'setting_invalid_money: % must be an integer between 0 and 10000000', new.key
          using errcode = 'P0001';
      end if;
      v_num := (new.value #>> '{}')::numeric;
      if v_num <> trunc(v_num) or v_num < 0 or v_num > 10000000 then
        raise exception 'setting_invalid_money: % must be an integer between 0 and 10000000', new.key
          using errcode = 'P0001';
      end if;

    when 'debt_alert_days' then
      if jsonb_typeof(new.value) <> 'number' then
        raise exception 'setting_invalid_days: debt_alert_days must be an integer between 1 and 3650'
          using errcode = 'P0001';
      end if;
      v_num := (new.value #>> '{}')::numeric;
      if v_num <> trunc(v_num) or v_num < 1 or v_num > 3650 then
        raise exception 'setting_invalid_days: debt_alert_days must be an integer between 1 and 3650'
          using errcode = 'P0001';
      end if;

    when 'refresh_seconds' then
      if jsonb_typeof(new.value) <> 'number' then
        raise exception 'setting_invalid_refresh: refresh_seconds must be an integer between 5 and 3600'
          using errcode = 'P0001';
      end if;
      v_num := (new.value #>> '{}')::numeric;
      if v_num <> trunc(v_num) or v_num < 5 or v_num > 3600 then
        raise exception 'setting_invalid_refresh: refresh_seconds must be an integer between 5 and 3600'
          using errcode = 'P0001';
      end if;

    when 'last_backup_at' then
      if jsonb_typeof(new.value) = 'null' then
        null;
      elsif jsonb_typeof(new.value) = 'string' then
        v_str := btrim(new.value #>> '{}');
        if v_str <> '' then
          begin
            perform v_str::timestamptz;
          exception when others then
            raise exception 'setting_invalid_timestamp: last_backup_at must be a valid timestamp'
              using errcode = 'P0001';
          end;
        end if;
      else
        raise exception 'setting_invalid_timestamp: last_backup_at must be a valid timestamp or null'
          using errcode = 'P0001';
      end if;

    else
      null;
  end case;

  new.updated_at := now();
  return new;
end;
$$;

revoke all on function public.guard_app_settings_write() from public, anon, authenticated;

drop trigger if exists app_settings_validate on public.app_settings;
create trigger app_settings_validate
  before insert or update on public.app_settings
  for each row execute function public.guard_app_settings_write();

-- =========================================================================
-- 2. O2 (Q1=A) — public_factory_name() blank-string fallback
-- =========================================================================
create or replace function public.public_factory_name() returns text
language sql
security definer
set search_path = public
as $$
  select coalesce(
    nullif(btrim((select value #>> '{}' from public.app_settings where key = 'factory_name')), ''),
    'ရေသန့်စက်ရုံ'
  )
$$;

revoke all on function public.public_factory_name() from public;
grant execute on function public.public_factory_name() to anon, authenticated;

-- =========================================================================
-- 3. O4 (Q1=A) — month_locks.locked_by attribution pinning
-- =========================================================================
create or replace function public.guard_month_locks_insert() returns trigger
language plpgsql
set search_path = public
as $$
declare
  v_cur_month date := date_trunc('month', (now() at time zone 'Asia/Yangon')::date)::date;
begin
  if new.month is null or new.month <> date_trunc('month', new.month)::date then
    raise exception 'invalid_month: month must be the first day of a month'
      using errcode = 'P0001';
  end if;
  if new.month > v_cur_month then
    raise exception 'future_month_not_allowed: cannot lock a future month'
      using errcode = 'P0001';
  end if;
  if current_user in ('authenticated', 'anon') then
    new.locked_by := auth.uid();
  end if;
  return new;
end;
$$;

revoke all on function public.guard_month_locks_insert() from public, anon, authenticated;

drop trigger if exists month_locks_no_future on public.month_locks;
create trigger month_locks_no_future
  before insert on public.month_locks
  for each row execute function public.guard_month_locks_insert();
