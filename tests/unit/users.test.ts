import { describe, expect, it } from 'vitest'
import {
  agentReactivationBlocker,
  canDeactivateProfile,
  filterProfiles,
  groupProfilesBySection,
  isSalariedRole,
  minPinLengthForRole,
  needsDeactivateOperationalReminder,
  selectableAgentsForLogin,
  validateNewUserForm,
  validateOtherUserPinReset,
} from '../../src/lib/users'
import type { Agent, Profile } from '../../src/lib/types'

function makeAgent(overrides: Partial<Agent>): Agent {
  return {
    id: 'ag-1',
    name: 'Agent One',
    code: '01',
    address: null,
    note: null,
    default_unit_price: 1000,
    deposit_per_bottle: 5000,
    credit_limit: 0,
    active: true,
    closed_at: null,
    archived_at: null,
    ...overrides,
  }
}

function makeProfile(overrides: Partial<Profile>): Profile {
  return {
    id: 'u-1',
    username: 'staff1',
    display_name: 'Staff One',
    role: 'staff',
    agent_id: null,
    active: true,
    ...overrides,
  }
}

describe('users helpers (Fix Pack N)', () => {
  it('enforces role-specific PIN minimums (owner 8, co_owner/manager 6, staff/agent 4)', () => {
    expect(minPinLengthForRole('owner')).toBe(8)
    expect(minPinLengthForRole('co_owner')).toBe(6)
    expect(minPinLengthForRole('manager')).toBe(6)
    expect(minPinLengthForRole('staff')).toBe(4)
    expect(minPinLengthForRole('agent')).toBe(4)
  })

  it('identifies salaried roles and operational deactivation reminders accurately', () => {
    expect(isSalariedRole('staff')).toBe(true)
    expect(isSalariedRole('manager')).toBe(true)
    expect(isSalariedRole('owner')).toBe(false)
    expect(isSalariedRole('co_owner')).toBe(false)
    expect(isSalariedRole('agent')).toBe(false)

    expect(needsDeactivateOperationalReminder('staff')).toBe(true)
    expect(needsDeactivateOperationalReminder('manager')).toBe(true)
    expect(needsDeactivateOperationalReminder('co_owner')).toBe(true)
    expect(needsDeactivateOperationalReminder('agent')).toBe(false)
    expect(needsDeactivateOperationalReminder('owner')).toBe(false)
  })

  it('prevents deactivating primary active owner only', () => {
    expect(canDeactivateProfile({ role: 'owner', active: true })).toBe(false)
    expect(canDeactivateProfile({ role: 'co_owner', active: true })).toBe(true)
    expect(canDeactivateProfile({ role: 'staff', active: true })).toBe(true)
    expect(canDeactivateProfile({ role: 'staff', active: false })).toBe(true)
  })

  it('validates new user form client-side before calling admin_create_user', () => {
    expect(validateNewUserForm({ username: 'ab', pin: '1234', role: 'staff', agentId: '' }).ok).toBe(false)
    expect(validateNewUserForm({ username: 'staff1', pin: '123', role: 'staff', agentId: '' }).ok).toBe(false)
    expect(validateNewUserForm({ username: 'co1', pin: '12345', role: 'co_owner', agentId: '' }).ok).toBe(false)
    expect(validateNewUserForm({ username: 'co1', pin: '123456', role: 'co_owner', agentId: '' })).toEqual({ ok: true })
    expect(validateNewUserForm({ username: 'ag1', pin: '1234', role: 'agent', agentId: '' }).ok).toBe(false)
    expect(validateNewUserForm({ username: 'ag1', pin: '1234', role: 'agent', agentId: 'ag-1' })).toEqual({ ok: true })
  })

  it('validates other-user PIN resets by target role', () => {
    expect(validateOtherUserPinReset('staff', '123').ok).toBe(false)
    expect(validateOtherUserPinReset('staff', '1234')).toEqual({ ok: true })
    expect(validateOtherUserPinReset('co_owner', '12345').ok).toBe(false)
    expect(validateOtherUserPinReset('co_owner', '123456')).toEqual({ ok: true })
    expect(validateOtherUserPinReset('owner', '1234567').ok).toBe(false)
    expect(validateOtherUserPinReset('owner', '12345678')).toEqual({ ok: true })
  })

  it('filters selectable agents to open, unarchived, and not actively linked (Q2=A)', () => {
    const agents = [
      makeAgent({ id: 'open-free', name: 'Free Open' }),
      makeAgent({ id: 'open-linked-active', name: 'Already Linked Active' }),
      makeAgent({ id: 'open-linked-inactive', name: 'Linked Only Inactive' }),
      makeAgent({ id: 'closed-ag', name: 'Closed Agent', closed_at: '2026-12-01T00:00:00Z' }),
      makeAgent({ id: 'arch-ag', name: 'Archived Agent', archived_at: '2026-12-01T00:00:00Z' }),
    ]
    const profiles = [
      makeProfile({ id: 'p1', role: 'agent', active: true, agent_id: 'open-linked-active' }),
      makeProfile({ id: 'p2', role: 'agent', active: false, agent_id: 'open-linked-inactive' }),
    ]
    expect(selectableAgentsForLogin(agents, profiles).map((a) => a.id)).toEqual([
      'open-free',
      'open-linked-inactive',
    ])
  })

  it('detects agent reactivation blockers (closed/archived or active login exists)', () => {
    const agents = [
      makeAgent({ id: 'ag-open' }),
      makeAgent({ id: 'ag-closed', closed_at: '2026-12-01T00:00:00Z' }),
      makeAgent({ id: 'ag-arch', archived_at: '2026-12-01T00:00:00Z' }),
    ]
    const byId = new Map(agents.map((a) => [a.id, a]))
    const pActive = makeProfile({ id: 'p-act', role: 'agent', active: true, agent_id: 'ag-open' })
    const pInactDup = makeProfile({ id: 'p-dup', role: 'agent', active: false, agent_id: 'ag-open' })
    const pInactClosed = makeProfile({ id: 'p-cl', role: 'agent', active: false, agent_id: 'ag-closed' })
    const pInactArch = makeProfile({ id: 'p-ar', role: 'agent', active: false, agent_id: 'ag-arch' })
    const pStaff = makeProfile({ id: 'p-st', role: 'staff', active: false })

    expect(agentReactivationBlocker(pInactClosed, byId, [pInactClosed])).toBe('closed_or_archived')
    expect(agentReactivationBlocker(pInactArch, byId, [pInactArch])).toBe('closed_or_archived')
    expect(agentReactivationBlocker(pInactDup, byId, [pActive, pInactDup])).toBe('login_exists')
    expect(agentReactivationBlocker(pInactDup, byId, [pInactDup])).toBeNull()
    expect(agentReactivationBlocker(pStaff, byId, [pStaff])).toBeNull()
  })

  it('searches across display_name, username, and linked agent name, and groups sections cleanly', () => {
    const profiles = [
      makeProfile({ id: '1', username: 'owner', display_name: 'ပိုင်ရှင်', role: 'owner', active: true }),
      makeProfile({ id: '2', username: 'staff1', display_name: 'ခိုင်မောင်ဝင်း', role: 'staff', active: true }),
      makeProfile({ id: '3', username: 'agent1', display_name: null, role: 'agent', agent_id: 'ag-1', active: true }),
      makeProfile({ id: '4', username: 'oldstaff', display_name: 'ဟောင်း', role: 'staff', active: false }),
    ]
    const agentNames = new Map([['ag-1', 'နိုင်ကိုလင်း']])

    expect(filterProfiles(profiles, 'staff1', agentNames).map((p) => p.id)).toEqual(['2'])
    expect(filterProfiles(profiles, 'နိုင်ကိုလင်း', agentNames).map((p) => p.id)).toEqual(['3'])
    expect(filterProfiles(profiles, '', agentNames)).toHaveLength(4)

    const sections = groupProfilesBySection(profiles)
    expect(sections.map((s) => s.key)).toEqual(['owner', 'staff', 'agent', 'deactivated'])
    expect(sections[3].members.map((p) => p.id)).toEqual(['4'])
  })
})
