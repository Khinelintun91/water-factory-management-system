import type { Profile, Role } from './types'

export interface DerivedAuthRoles {
  /** Effective role list derived solely from the active primary profile role (co_owner implies manager). */
  roles: Role[]
  /** True ONLY for an active primary `owner` account (matches DB `app_role() = 'owner'`). */
  isPrimaryOwner: boolean
  /** True for an active primary `owner`, `co_owner`, or `manager` (matches DB `is_owner_manager()`). */
  isOM: boolean
  /** True for an active primary `owner`, `co_owner`, `manager`, or `staff` (matches DB `is_staff_plus()`). */
  isStaffPlus: boolean
}

const EMPTY_AUTH_ROLES: DerivedAuthRoles = {
  roles: [],
  isPrimaryOwner: false,
  isOM: false,
  isStaffPlus: false,
}

/**
 * Derive all canonical client-side permission flags from the active user's
 * primary profile role (one user = one primary role; `user_roles` removed in
 * migration 0058). `co_owner` counts as `manager` everywhere (SPEC.md).
 */
export function deriveAuthRoles(
  profile: Pick<Profile, 'role' | 'active'> | null | undefined,
): DerivedAuthRoles {
  if (!profile || !profile.active) return EMPTY_AUTH_ROLES
  const primary = profile.role
  const roles: Role[] = primary === 'co_owner' ? ['co_owner', 'manager'] : [primary]
  const isPrimaryOwner = primary === 'owner'
  const isOM = primary === 'owner' || primary === 'co_owner' || primary === 'manager'
  const isStaffPlus = isOM || primary === 'staff'
  return { roles, isPrimaryOwner, isOM, isStaffPlus }
}

/**
 * Shared route & navigation visibility gate used by both `App.tsx` `<Guard>`
 * and `NAV.filter` so owner-only routes (`/users`, `/damage-items`) check
 * `isPrimaryOwner` consistently in both places.
 */
export function canAccessRoute(
  rule: { roles: readonly string[]; primaryOwnerOnly?: boolean },
  auth: Pick<DerivedAuthRoles, 'roles' | 'isPrimaryOwner'>,
): boolean {
  if (rule.primaryOwnerOnly) return auth.isPrimaryOwner
  return rule.roles.some((r) => auth.roles.includes(r as Role))
}
