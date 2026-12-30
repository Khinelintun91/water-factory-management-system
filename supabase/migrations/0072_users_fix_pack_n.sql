-- 0072_users_fix_pack_n.sql — Fix Pack N: UsersPage & account admin hardening.
--
-- Scope (Owner-approved Q1=A, Q2=A, Q3=A):
--   * N1 (Q2=A): Enforce at most one active agent login per agent_id via
--     partial unique index `profiles_one_active_agent_login`, reject closed or
--     archived or already-linked agents in `admin_create_user()`, guard NULL
--     username/role inputs, and block reactivating an agent login whose linked
--     agent is closed/archived or already has another active login in
--     `guard_profile_columns()`.
--   * N2: Enforce server-side `login_lock_status()` check on owner self-reset
--     inside `admin_reset_pin(uuid, text, text)` so a locked owner account
--     cannot be brute-forced via direct API calls.
--   * N10 (Q3=A): Lock `search_path = public` on `public.format_balance_mmk(bigint)`
--     (preserving IMMUTABLE and revoked ACLs), clearing the final remaining
--     `function_search_path_mutable` advisor warning database-wide.

-- =========================================================================
-- 1. N1 (Q2=A) — One active agent login per agent_id
-- =========================================================================
create unique index if not exists profiles_one_active_agent_login
  on public.profiles (agent_id)
  where role = 'agent' and active and agent_id is not null;

-- =========================================================================
-- 2. N1 (Q2=A) — Hardened admin_create_user (same 5-arg signature)
-- =========================================================================
create or replace function public.admin_create_user(
  p_username text,
  p_pin text,
  p_role text,
  p_agent_id uuid default null,
  p_display_name text default null
) returns jsonb
language plpgsql
security definer
set search_path = public, auth, extensions
as $$
declare
  v_caller uuid := auth.uid();
  v_username text := lower(trim(coalesce(p_username, '')));
  v_id uuid := gen_random_uuid();
  v_email text;
  v_min_pin int;
  v_display text := nullif(trim(coalesce(p_display_name, '')), '');
  v_agent record;
begin
  if v_caller is null or not exists (
    select 1 from public.profiles
    where id = v_caller and role = 'owner' and active
  ) then
    raise exception 'owner_only';
  end if;

  if v_username !~ '^[a-z0-9_.-]{3,32}$' then
    raise exception 'invalid_username';
  end if;
  if p_role is null or p_role not in ('owner', 'manager', 'co_owner', 'staff', 'agent') then
    raise exception 'invalid_role';
  end if;

  v_min_pin := case
    when p_role = 'owner' then 8
    when p_role in ('manager', 'co_owner') then 6
    else 4
  end;
  if p_pin is null or p_pin !~ '^\d+$' or length(p_pin) < v_min_pin or length(p_pin) > 12 then
    raise exception 'pin_must_be_%_to_12_digits', v_min_pin;
  end if;

  -- OA-4: single active primary owner (checked AFTER PIN floor; backed by
  -- profiles_one_active_owner index).
  if p_role = 'owner' and exists (
    select 1 from public.profiles where role = 'owner' and active
  ) then
    raise exception 'single_owner_only: an active owner account already exists'
      using errcode = 'P0001';
  end if;

  if p_role = 'agent' then
    if p_agent_id is null then
      raise exception 'agent_id_required';
    end if;
    select id, closed_at, archived_at into v_agent
      from public.agents
     where id = p_agent_id;
    if v_agent.id is null then
      raise exception 'agent_not_found';
    end if;
    if v_agent.closed_at is not null or v_agent.archived_at is not null then
      raise exception 'agent_closed_or_archived: target agent is closed or archived'
        using errcode = 'P0001';
    end if;
    if exists (
      select 1 from public.profiles
       where role = 'agent'
         and active
         and agent_id = p_agent_id
    ) then
      raise exception 'agent_login_exists: an active login already exists for this agent'
        using errcode = 'P0001';
    end if;
  end if;

  if exists (select 1 from public.profiles where username = v_username)
     or exists (select 1 from auth.users where email = v_username || '@waterfactory.local') then
    raise exception 'username_taken';
  end if;

  v_email := v_username || '@waterfactory.local';

  insert into auth.users (
    id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, is_super_admin,
    confirmation_token, recovery_token, email_change, email_change_token_new,
    email_change_token_current, phone_change, phone_change_token,
    reauthentication_token, created_at, updated_at
  ) values (
    v_id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
    v_email, extensions.crypt(p_pin, extensions.gen_salt('bf')), now(),
    '{"provider":"email","providers":["email"]}'::jsonb,
    jsonb_build_object('username', v_username, 'role', p_role),
    false, '', '', '', '', '', '', '', '', now(), now()
  );

  insert into auth.identities (id, user_id, identity_data, provider, provider_id, last_sign_in_at, created_at, updated_at)
  values (
    gen_random_uuid(), v_id,
    jsonb_build_object('sub', v_id::text, 'email', v_email, 'email_verified', true),
    'email', v_id::text, now(), now(), now()
  );

  insert into public.profiles (id, username, role, agent_id, display_name, active)
  values (v_id, v_username, p_role::public.user_role,
          case when p_role = 'agent' then p_agent_id else null end,
          v_display, true);

  return (select to_jsonb(p) from public.profiles p where p.id = v_id);
end;
$$;

revoke all on function public.admin_create_user(text, text, text, uuid, text) from public, anon;
grant execute on function public.admin_create_user(text, text, text, uuid, text) to authenticated;

-- =========================================================================
-- 3. N1 (Q2=A) — Hardened guard_profile_columns (immutability + reactivation)
-- =========================================================================
create or replace function public.guard_profile_columns() returns trigger
language plpgsql
set search_path = public
as $$
declare
  v_agent public.agents%rowtype;
begin
  if current_user not in ('authenticated', 'anon') then
    return new;
  end if;

  if new.username is distinct from old.username then
    raise exception 'profile_username_immutable: username cannot be changed'
      using errcode = 'P0001';
  end if;

  if new.role is distinct from old.role then
    raise exception 'profile_role_immutable: role cannot be changed directly'
      using errcode = 'P0001';
  end if;

  if new.agent_id is distinct from old.agent_id then
    -- Permit ONLY AgentsPage's one-time link of an unlinked agent login
    -- to a non-closed, non-archived agent with no other active login.
    if old.role = 'agent'
       and old.agent_id is null
       and new.agent_id is not null then
      select * into v_agent from public.agents where id = new.agent_id;
      if v_agent.id is null or v_agent.closed_at is not null or v_agent.archived_at is not null then
        raise exception 'profile_agent_link_immutable: target agent must be open and unarchived'
          using errcode = 'P0001';
      end if;
      if new.active and exists (
        select 1 from public.profiles
         where role = 'agent'
           and active
           and agent_id = new.agent_id
           and id <> old.id
      ) then
        raise exception 'agent_login_exists: an active login already exists for this agent'
          using errcode = 'P0001';
      end if;
    else
      raise exception 'profile_agent_link_immutable: agent_id cannot be changed'
        using errcode = 'P0001';
    end if;
  end if;

  -- N1: Block reactivating an agent login if the linked agent is closed/archived
  -- or another active login already exists for that agent.
  if old.role = 'agent'
     and not old.active
     and new.active
     and new.agent_id is not null then
    select * into v_agent from public.agents where id = new.agent_id;
    if v_agent.id is null or v_agent.closed_at is not null or v_agent.archived_at is not null then
      raise exception 'agent_closed_or_archived: target agent is closed or archived'
        using errcode = 'P0001';
    end if;
    if exists (
      select 1 from public.profiles
       where role = 'agent'
         and active
         and agent_id = new.agent_id
         and id <> old.id
    ) then
      raise exception 'agent_login_exists: an active login already exists for this agent'
        using errcode = 'P0001';
    end if;
  end if;

  return new;
end $$;

revoke all on function public.guard_profile_columns()
  from public, anon, authenticated;

-- =========================================================================
-- 4. N2 — Hardened admin_reset_pin (self-reset lockout enforcement)
-- =========================================================================
create or replace function public.admin_reset_pin(
  p_user_id     uuid,
  p_new_pin     text,
  p_current_pin text default null
) returns void
language plpgsql
security definer
set search_path = public, auth, extensions
as $$
declare
  v_caller       uuid := auth.uid();
  v_role         text;
  v_username     text;
  v_min_pin      int;
  v_hash         text;
  v_locked_until timestamptz;
begin
  if v_caller is null or not exists (
    select 1 from public.profiles
    where id = v_caller and role = 'owner' and active
  ) then
    raise exception 'owner_only';
  end if;

  select role, username into v_role, v_username
  from public.profiles where id = p_user_id;
  if v_role is null then
    raise exception 'user_not_found';
  end if;

  v_min_pin := case
    when v_role = 'owner' then 8
    when v_role in ('manager', 'co_owner') then 6
    else 4
  end;
  if p_new_pin is null or p_new_pin !~ '^\d+$' or length(p_new_pin) < v_min_pin or length(p_new_pin) > 12 then
    raise exception 'pin_must_be_%_to_12_digits', v_min_pin;
  end if;

  -- Self-reset: enforce lockout status first, then require caller's current PIN
  -- (any non-empty length so a legacy 6-digit owner PIN can upgrade to 8-12 digits).
  if p_user_id = v_caller then
    v_locked_until := public.login_lock_status(v_username);
    if v_locked_until is not null then
      raise exception 'account_locked: account is temporarily locked due to failed attempts'
        using errcode = 'P0001';
    end if;

    if p_current_pin is null or length(p_current_pin) = 0 then
      raise exception 'current_pin_required: current PIN is required to change your own PIN'
        using errcode = 'P0001';
    end if;

    select encrypted_password into v_hash
      from auth.users
     where id = v_caller;

    if v_hash is null or extensions.crypt(p_current_pin, v_hash) is distinct from v_hash then
      perform public.log_failed_login(v_username, 'admin_reset_pin');
      raise exception 'current_pin_incorrect: current PIN is incorrect'
        using errcode = 'P0001';
    end if;
  end if;

  update auth.users
  set encrypted_password = extensions.crypt(p_new_pin, extensions.gen_salt('bf')),
      updated_at = now()
  where id = p_user_id;

  -- A reset also frees the account from a login lockout.
  delete from public.pin_attempts where username = v_username;

  -- Revoke ALL active sessions for the target user (both non-self and self).
  delete from auth.sessions where user_id = p_user_id;
end;
$$;

revoke all on function public.admin_reset_pin(uuid, text, text) from public, anon;
grant execute on function public.admin_reset_pin(uuid, text, text) to authenticated;

-- =========================================================================
-- 5. N10 (Q3=A) — Lock search_path on public.format_balance_mmk(bigint)
-- =========================================================================
alter function public.format_balance_mmk(bigint)
  set search_path = public;

revoke all on function public.format_balance_mmk(bigint) from public, anon, authenticated;
