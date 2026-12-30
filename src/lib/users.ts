import { personName, ROLE_LABELS, type Agent, type Profile, type Role } from './types'

/** Display order for the account-list role groups (by primary role). */
export const ROLE_GROUP_ORDER: readonly Role[] = ['owner', 'co_owner', 'manager', 'staff', 'agent']

/** Roles allowed when creating a new account (sole primary owner enforced in 0058). */
export const CREATABLE_ROLES: readonly Role[] = ['co_owner', 'manager', 'staff', 'agent']

/** Minimum PIN digit length enforced by DB (migration 0059). */
export function minPinLengthForRole(role: Role): number {
  if (role === 'owner') return 8
  if (role === 'co_owner' || role === 'manager') return 6
  return 4
}

/** Only manager and staff accounts receive monthly payroll (migrations 0059 / 0070). */
export function isSalariedRole(role: Role): boolean {
  return role === 'manager' || role === 'staff'
}

/** Primary active owner can never be deactivated (guard_last_owner). */
export function canDeactivateProfile(p: Pick<Profile, 'role' | 'active'>): boolean {
  return !(p.role === 'owner' && p.active)
}

/** Whether deactivating this role warrants checking today's cash handover / payroll. */
export function needsDeactivateOperationalReminder(role: Role): boolean {
  return role === 'staff' || role === 'manager' || role === 'co_owner'
}

export type ValidationResult = { ok: true } | { ok: false; error: string }

/** Client-side pre-check mirroring admin_create_user() (migration 0072). */
export function validateNewUserForm(input: {
  username: string
  pin: string
  role: Role
  agentId: string
}): ValidationResult {
  const uname = input.username.trim().toLowerCase()
  if (!/^[a-z0-9_.-]{3,32}$/.test(uname)) {
    return {
      ok: false,
      error: 'အသုံးပြုသူအမည်သည် အင်္ဂလိပ် အသေး စာလုံး၊ ဂဏန်း၊ _ . - သာ ဖြစ်ရမည် (၃–၃၂ လုံး)',
    }
  }
  const minPin = minPinLengthForRole(input.role)
  if (!/^\d+$/.test(input.pin) || input.pin.length < minPin || input.pin.length > 12) {
    if (minPin === 8) return { ok: false, error: 'ပိုင်ရှင် PIN သည် ဂဏန်း ၈–၁၂ လုံး ဖြစ်ရပါမယ်' }
    if (minPin === 6) {
      return { ok: false, error: 'တွဲဖက်ပိုင်ရှင်/မန်နေဂျာ PIN သည် ဂဏန်း ၆–၁၂ လုံး ဖြစ်ရပါမယ်' }
    }
    return { ok: false, error: 'PIN သည် ဂဏန်း ၄–၁၂ လုံး ဖြစ်ရပါမယ်' }
  }
  if (input.role === 'agent' && !input.agentId) {
    return { ok: false, error: 'ကိုယ်စားလှယ် အကောင့်အတွက် ကိုယ်စားလှယ် ရွေးပါ' }
  }
  return { ok: true }
}

/** Client-side pre-check for resetting another user's PIN (migration 0059). */
export function validateOtherUserPinReset(role: Role, newPin: string): ValidationResult {
  const minPin = minPinLengthForRole(role)
  if (!/^\d+$/.test(newPin) || newPin.length < minPin || newPin.length > 12) {
    if (minPin === 8) return { ok: false, error: 'ပိုင်ရှင် PIN သည် ဂဏန်း ၈–၁၂ လုံး ဖြစ်ရပါမယ်' }
    if (minPin === 6) {
      return { ok: false, error: 'တွဲဖက်ပိုင်ရှင်/မန်နေဂျာ PIN သည် ဂဏန်း ၆–၁၂ လုံး ဖြစ်ရပါမယ်' }
    }
    return { ok: false, error: 'PIN သည် ဂဏန်း ၄–၁၂ လုံး ဖြစ်ရပါမယ်' }
  }
  return { ok: true }
}

/**
 * Agents eligible to receive a new agent login (Q2=A / N1):
 * must be open (`closed_at == null`), unarchived (`archived_at == null`),
 * and not already linked to an active `agent` profile.
 */
export function selectableAgentsForLogin(
  agents: readonly Agent[],
  profiles: readonly Profile[],
): Agent[] {
  const activeLinkedAgentIds = new Set<string>()
  for (const p of profiles) {
    if (p.role === 'agent' && p.active && p.agent_id) {
      activeLinkedAgentIds.add(p.agent_id)
    }
  }
  return agents.filter(
    (a) => !a.closed_at && !a.archived_at && !activeLinkedAgentIds.has(a.id),
  )
}

/**
 * Check whether an inactive agent profile can be reactivated without hitting
 * migration 0072 DB guards (`agent_closed_or_archived` / `agent_login_exists`).
 */
export function agentReactivationBlocker(
  target: Profile,
  agentsById: ReadonlyMap<string, Agent>,
  profiles: readonly Profile[],
): 'closed_or_archived' | 'login_exists' | null {
  if (target.role !== 'agent' || target.active || !target.agent_id) return null
  const agent = agentsById.get(target.agent_id)
  if (!agent || agent.closed_at || agent.archived_at) return 'closed_or_archived'
  const conflict = profiles.some(
    (p) => p.role === 'agent' && p.active && p.agent_id === target.agent_id && p.id !== target.id,
  )
  return conflict ? 'login_exists' : null
}

/** Case-insensitive search across display_name, username, role label, and linked agent name. */
export function filterProfiles(
  profiles: readonly Profile[],
  query: string,
  agentNameById: ReadonlyMap<string, string>,
): Profile[] {
  const q = query.trim().toLowerCase()
  if (!q) return [...profiles]
  return profiles.filter((p) => {
    const disp = (p.display_name ?? '').toLowerCase()
    const uname = p.username.toLowerCase()
    const linked = p.agent_id ? (agentNameById.get(p.agent_id) ?? '').toLowerCase() : ''
    return disp.includes(q) || uname.includes(q) || linked.includes(q)
  })
}

export interface AccountSection {
  key: string
  label: string
  members: Profile[]
}

/** Group active accounts by ROLE_GROUP_ORDER and pull deactivated rows into one bottom section. */
export function groupProfilesBySection(profiles: readonly Profile[]): AccountSection[] {
  const byDisplayName = (a: Profile, b: Profile) =>
    personName(a).localeCompare(personName(b), 'my')
  const deactivated = profiles.filter((p) => !p.active).sort(byDisplayName)
  return [
    ...ROLE_GROUP_ORDER.map((r) => ({
      key: r as string,
      label: ROLE_LABELS[r],
      members: profiles.filter((p) => p.active && p.role === r).sort(byDisplayName),
    })).filter((s) => s.members.length > 0),
    ...(deactivated.length > 0
      ? [{ key: 'deactivated', label: 'ပိတ်ထားသော အကောင့်များ', members: deactivated }]
      : []),
  ]
}
