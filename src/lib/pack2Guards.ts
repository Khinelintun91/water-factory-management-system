import type { Role } from './types'

/**
 * Pure UI safety helpers for Pre-Pilot Hardening Pack 2 (migration 0059):
 *  - OA-11 confirmation reset guards for initialize_bottle_stock & resolve_bottle_count
 *  - OA-7 month-lock current-month warning & future-month guard
 *  - OA-3 owner own-PIN reset validation (accepts legacy 6-digit current PIN)
 *  - Payroll self-edit / non-salaried role guard
 */

export function shouldResetInitStockConfirm(
  prev: { filled: string; empty: string },
  next: { filled: string; empty: string },
): boolean {
  return prev.filled !== next.filled || prev.empty !== next.empty
}

export function shouldResetResolveCountConfirm(
  prev: { reason: string; mode: string },
  next: { reason: string; mode: string },
): boolean {
  return prev.reason !== next.reason || prev.mode !== next.mode
}

export interface MonthLockWarning {
  isValid: boolean
  isFuture: boolean
  isCurrentMonth: boolean
}

/**
 * Evaluate a YYYY-MM value selected in MonthLockCard against Yangon today (YYYY-MM-DD).
 */
export function evaluateMonthLockWarning(month: string, todayYmd: string): MonthLockWarning {
  if (!/^\d{4}-\d{2}$/.test(month)) {
    return { isValid: false, isFuture: false, isCurrentMonth: false }
  }
  const currentMonth = todayYmd.slice(0, 7)
  return {
    isValid: true,
    isFuture: month > currentMonth,
    isCurrentMonth: month === currentMonth,
  }
}

export type OwnPinValidationResult = { ok: true } | { ok: false; error: string }

/**
 * Validate the primary owner's self-PIN-change form:
 *  - currentPin: any non-empty digit string (>= 1 char; NEVER length-checked
 *    against the 8-digit floor so a legacy 6-digit owner PIN can upgrade).
 *  - newPin: strictly 8-12 ASCII digits.
 *  - confirmPin: must match newPin exactly.
 */
export function validateOwnerOwnPinReset(input: {
  currentPin: string
  newPin: string
  confirmPin: string
}): OwnPinValidationResult {
  if (!input.currentPin || input.currentPin.length < 1) {
    return { ok: false, error: 'လက်ရှိ PIN ထည့်ပါ' }
  }
  if (!/^\d{8,12}$/.test(input.newPin)) {
    return { ok: false, error: 'ပိုင်ရှင် PIN အသစ်သည် ဂဏန်း ၈–၁၂ လုံး ဖြစ်ရပါမယ်' }
  }
  if (input.newPin !== input.confirmPin) {
    return { ok: false, error: 'PIN အသစ် နှစ်ခု မတူညီပါ' }
  }
  return { ok: true }
}

/**
 * Whether `viewerUserId` may edit/pay `targetUserId`'s payroll row.
 * Mirrors migration 0059 DB rules:
 *  - Nobody can edit/pay their own payroll row.
 *  - Primary owner, co_owner, and agent accounts are never payroll targets.
 */
export function canEditPayrollRow(
  targetUserId: string,
  viewerUserId: string | null | undefined,
  targetRole?: Role,
): boolean {
  if (!targetUserId || !viewerUserId) return false
  if (targetUserId === viewerUserId) return false
  if (targetRole === 'owner' || targetRole === 'co_owner' || targetRole === 'agent') return false
  return true
}
