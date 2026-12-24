-- 0071_agent_monitor_fix_pack_m.sql — Fix Pack M: Agent Monitor hardening.
--
-- Scope:
--   * M1 (Security Advisor): Lock search_path = public on all four internal
--     IMMUTABLE monitor helper functions (_monitor_point_idx, _monitor_inputs_at,
--     _monitor_quiet_at, _monitor_silence_at) without altering IMMUTABLE,
--     ROWS 1, or revoked ACLs.
--   * M2 (Q1=A): Add OM-only SECURITY DEFINER companion RPC
--     public.agent_monitor_paused_holding() returning paused, unclosed agents
--     holding > 0 bottles so AgentMonitorPage still surfaces paused bottle
--     holders even when 0 active agents exist.
--   * Untouched: public.agent_bottle_monitor() signature, locked v1/v1.1 math,
--     and all existing SQL suites (01..43).

-- =========================================================================
-- 1. M1 — Lock search_path on internal monitor helper functions
-- =========================================================================
alter function public._monitor_point_idx(date[], date)
  set search_path = public;

alter function public._monitor_inputs_at(date, date[], integer[], integer[], integer[], integer[], date)
  set search_path = public;

alter function public._monitor_quiet_at(date, date[], date)
  set search_path = public;

alter function public._monitor_silence_at(date[], date[], date, date, integer)
  set search_path = public;

-- Re-assert revoked ACLs on all four internal helper functions
revoke all on function public._monitor_point_idx(date[], date) from public, anon, authenticated;
revoke all on function public._monitor_inputs_at(date, date[], integer[], integer[], integer[], integer[], date) from public, anon, authenticated;
revoke all on function public._monitor_quiet_at(date, date[], date) from public, anon, authenticated;
revoke all on function public._monitor_silence_at(date[], date[], date, date, integer) from public, anon, authenticated;

-- =========================================================================
-- 2. M2 (Q1=A) — OM-only companion RPC for paused bottle holders
-- =========================================================================
create or replace function public.agent_monitor_paused_holding()
returns table (
  id   uuid,
  code text,
  name text,
  held integer
)
language plpgsql
stable
security definer
set search_path = public
as $$
begin
  if not public.is_owner_manager() then
    raise exception 'not_authorized'
      using errcode = '42501';
  end if;

  return query
  select p.id,
         p.code,
         p.name,
         p.held
    from (
      select a.id,
             a.code,
             a.name,
             public.agent_held(a.id) as held
        from public.agents a
       where a.closed_at is null
         and not a.active
    ) p
   where p.held > 0
   order by p.held desc, p.name asc;
end $$;

revoke all on function public.agent_monitor_paused_holding() from public, anon;
grant execute on function public.agent_monitor_paused_holding() to authenticated;
