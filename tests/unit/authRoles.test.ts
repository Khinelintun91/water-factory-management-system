import { describe, expect, it } from 'vitest'
import { canAccessRoute, deriveAuthRoles } from '../../src/lib/roles'
import { friendlyError } from '../../src/lib/friendlyError'

describe('deriveAuthRoles (one user = one primary role, migration 0058)', () => {
  it('active owner is primaryOwner, OM, and staffPlus', () => {
    const r = deriveAuthRoles({ role: 'owner', active: true })
    expect(r.roles).toEqual(['owner'])
    expect(r.isPrimaryOwner).toBe(true)
    expect(r.isOM).toBe(true)
    expect(r.isStaffPlus).toBe(true)
  })

  it('active co_owner is OM and staffPlus, implies manager, but NOT primaryOwner', () => {
    const r = deriveAuthRoles({ role: 'co_owner', active: true })
    expect(r.roles).toEqual(['co_owner', 'manager'])
    expect(r.isPrimaryOwner).toBe(false)
    expect(r.isOM).toBe(true)
    expect(r.isStaffPlus).toBe(true)
  })

  it('active manager is OM and staffPlus, NOT primaryOwner', () => {
    const r = deriveAuthRoles({ role: 'manager', active: true })
    expect(r.roles).toEqual(['manager'])
    expect(r.isPrimaryOwner).toBe(false)
    expect(r.isOM).toBe(true)
    expect(r.isStaffPlus).toBe(true)
  })

  it('active staff is staffPlus only', () => {
    const r = deriveAuthRoles({ role: 'staff', active: true })
    expect(r.roles).toEqual(['staff'])
    expect(r.isPrimaryOwner).toBe(false)
    expect(r.isOM).toBe(false)
    expect(r.isStaffPlus).toBe(true)
  })

  it('active agent has none of primaryOwner / OM / staffPlus', () => {
    const r = deriveAuthRoles({ role: 'agent', active: true })
    expect(r.roles).toEqual(['agent'])
    expect(r.isPrimaryOwner).toBe(false)
    expect(r.isOM).toBe(false)
    expect(r.isStaffPlus).toBe(false)
  })

  it('inactive or null/undefined profile yields empty roles and all false booleans', () => {
    for (const input of [
      null,
      undefined,
      { role: 'owner' as const, active: false },
      { role: 'co_owner' as const, active: false },
    ]) {
      const r = deriveAuthRoles(input)
      expect(r.roles).toEqual([])
      expect(r.isPrimaryOwner).toBe(false)
      expect(r.isOM).toBe(false)
      expect(r.isStaffPlus).toBe(false)
    }
  })
})

describe('canAccessRoute (shared by Guard and NAV.filter — OA-10)', () => {
  const owner = deriveAuthRoles({ role: 'owner', active: true })
  const coOwner = deriveAuthRoles({ role: 'co_owner', active: true })
  const manager = deriveAuthRoles({ role: 'manager', active: true })
  const staff = deriveAuthRoles({ role: 'staff', active: true })
  const agent = deriveAuthRoles({ role: 'agent', active: true })
  const anon = deriveAuthRoles(null)

  it('primaryOwnerOnly routes (/users, /damage-items) allow owner only', () => {
    const rule = { roles: ['owner'], primaryOwnerOnly: true }
    expect(canAccessRoute(rule, owner)).toBe(true)
    expect(canAccessRoute(rule, coOwner)).toBe(false)
    expect(canAccessRoute(rule, manager)).toBe(false)
    expect(canAccessRoute(rule, staff)).toBe(false)
    expect(canAccessRoute(rule, agent)).toBe(false)
    expect(canAccessRoute(rule, anon)).toBe(false)
  })

  it('OM routes allow owner, co_owner, and manager; block staff and agent', () => {
    const rule = { roles: ['owner', 'manager'] }
    expect(canAccessRoute(rule, owner)).toBe(true)
    expect(canAccessRoute(rule, coOwner)).toBe(true)
    expect(canAccessRoute(rule, manager)).toBe(true)
    expect(canAccessRoute(rule, staff)).toBe(false)
    expect(canAccessRoute(rule, agent)).toBe(false)
  })

  it('staff+ routes allow owner, co_owner, manager, staff; block agent', () => {
    const rule = { roles: ['owner', 'manager', 'staff'] }
    expect(canAccessRoute(rule, owner)).toBe(true)
    expect(canAccessRoute(rule, coOwner)).toBe(true)
    expect(canAccessRoute(rule, manager)).toBe(true)
    expect(canAccessRoute(rule, staff)).toBe(true)
    expect(canAccessRoute(rule, agent)).toBe(false)
  })

  it('agent-only route (/my) allows agent only', () => {
    const rule = { roles: ['agent'] }
    expect(canAccessRoute(rule, agent)).toBe(true)
    expect(canAccessRoute(rule, owner)).toBe(false)
    expect(canAccessRoute(rule, coOwner)).toBe(false)
    expect(canAccessRoute(rule, staff)).toBe(false)
  })
})

describe('friendlyError mappings for migration 0058 error codes', () => {
  it('maps OA-4, OA-5, and OA-9 database error codes to Burmese messages', () => {
    expect(friendlyError('single_owner_only')).toContain('ပိုင်ရှင်')
    expect(friendlyError('duplicate key value violates unique constraint "profiles_one_active_owner"')).toContain(
      'ပိုင်ရှင်',
    )
    expect(friendlyError('profile_username_immutable')).toContain('username')
    expect(friendlyError('profile_role_immutable')).toContain('အခန်းကဏ္ဍ')
    expect(friendlyError('profile_agent_link_immutable')).toContain('ကိုယ်စားလှယ်')
    expect(friendlyError('settlement_expense_immutable')).toContain('စာရင်းပိတ်')
    expect(friendlyError('settlement_expense_rpc_only')).toContain('စာရင်းပိတ်')
    expect(friendlyError('audit_log_immutable')).toContain('မှတ်တမ်း')
  })
})
