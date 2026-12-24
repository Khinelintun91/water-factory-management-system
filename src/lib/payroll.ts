import type {
  Advance,
  AdvanceRepayment,
  Bonus,
  PayrollRun,
  Profile,
  Role,
  SalarySetting,
} from './types'

/**
 * Pure Payroll calculation & visibility helpers (Fix Pack L, migration 0070).
 *
 * Mirrors public.pay_month(p_user, p_month) Q1 Option A rules:
 *  - Advances are processed in deterministic (advance_date, created_at, id) order.
 *  - Total deduction for a month is capped at greatest(base + bonus, 0) so
 *    net pay is NEVER negative (net >= 0) and any un-deducted remainder
 *    automatically carries forward to the next payroll month.
 *  - Active staff & manager accounts always render; deactivated (active = false)
 *    staff & manager accounts render in read-only mode whenever they have a
 *    payroll run in the viewed month, bonuses in the viewed month, or an
 *    unpaid advance (outstanding > 0).
 */

export const PAYROLL_MONTH_NAMES = [
  'ဇန်နဝါရီ',
  'ဖေဖော်ဝါရီ',
  'မတ်',
  'ဧပြီ',
  'မေ',
  'ဇွန်',
  'ဇူလိုင်',
  'ဩဂုတ်',
  'စက်တင်ဘာ',
  'အောက်တိုဘာ',
  'နိုဝင်ဘာ',
  'ဒီဇင်ဘာ',
] as const

export interface AdvanceView extends Advance {
  repaidTotal: number
  remainingNow: number
  /** Uncapped plan amount this advance wants to deduct in the viewed month (null = none). */
  rawPlanAmount: number | null
  /** Actual deduction after Q1 cap at (base + bonus) (null = none). */
  planAmount: number | null
  /** Portion deferred to next month because (base + bonus) was exhausted. */
  deferredAmount: number
  /** True when this advance has any recorded advance_repayments row (any month). */
  hasAnyRepayment: boolean
  /** True when it has a repayment recorded in the viewed month. */
  repaidThisMonth: boolean
}

export interface UserPayroll {
  user: Profile
  roles: Role[]
  base: number
  bonuses: Bonus[]
  bonusTotal: number
  advances: AdvanceView[]
  /** Actual remaining unpaid advances across all dates. */
  outstanding: number
  /** Uncapped planned deduction for this month (before Q1 cap). */
  uncappedDeduction: number
  /** Actual deduction (stored run.deduction if paid, else Q1-capped deduction). */
  deduction: number
  /** Un-deducted carry-over amount when uncappedDeduction > base + bonus. */
  carryOverAmount: number
  net: number
  run: PayrollRun | null
}

export interface MonthPayrollSummary {
  employeeCount: number
  paidCount: number
  unpaidCount: number
  totalNet: number
  paidNet: number
  unpaidNet: number
  totalOutstanding: number
}

/** Month dropdown options from 2020-01 up through the given Yangon YYYY-MM-DD date (newest first). */
export function buildPayrollMonthOptions(todayYmd: string): { value: string; label: string }[] {
  const [y, m] = todayYmd.split('-').map(Number)
  const out: { value: string; label: string }[] = []
  let yy = y
  let mm = m
  while (yy > 2020 || (yy === 2020 && mm >= 1)) {
    out.push({
      value: `${yy}-${String(mm).padStart(2, '0')}`,
      label: `${PAYROLL_MONTH_NAMES[mm - 1]} ${yy}`,
    })
    mm -= 1
    if (mm === 0) {
      mm = 12
      yy -= 1
    }
  }
  return out
}

function compareAdvances(a: Advance, b: Advance): number {
  if (a.advance_date !== b.advance_date) return a.advance_date.localeCompare(b.advance_date)
  if (a.created_at !== b.created_at) return a.created_at.localeCompare(b.created_at)
  return a.id.localeCompare(b.id)
}

/**
 * Compute all visible employee payroll rows for `month` (YYYY-MM).
 * Matches migration 0070 `pay_month()` deterministic order & Q1 deduction cap.
 */
export function computePayrollRows(input: {
  profiles: readonly Profile[]
  salaries: readonly SalarySetting[]
  bonuses: readonly Bonus[]
  advances: readonly Advance[]
  repayments: readonly AdvanceRepayment[]
  runs: readonly PayrollRun[]
  month: string
}): UserPayroll[] {
  const { profiles, salaries, bonuses, advances, repayments, runs, month } = input
  const salaryByUser = new Map(salaries.map((s) => [s.user_id, s.monthly_salary]))
  const runByUser = new Map(runs.map((r) => [r.user_id, r]))
  const repsByAdvance = new Map<string, AdvanceRepayment[]>()
  for (const rep of repayments) {
    const list = repsByAdvance.get(rep.advance_id)
    if (list) list.push(rep)
    else repsByAdvance.set(rep.advance_id, [rep])
  }

  const eligible = profiles.filter((p) => p.role === 'staff' || p.role === 'manager')
  const rows: UserPayroll[] = []

  for (const user of eligible) {
    const myBonuses = bonuses.filter((b) => b.user_id === user.id)
    const bonusTotal = myBonuses.reduce((s, b) => s + b.amount, 0)
    const salaryBase = salaryByUser.get(user.id) ?? 0
    const run = runByUser.get(user.id) ?? null

    const budget = Math.max(salaryBase + bonusTotal, 0)
    let capLeft = budget
    let outstanding = 0
    let uncappedDeduction = 0
    let cappedDeduction = 0

    const myAdvances = advances.filter((a) => a.user_id === user.id).sort(compareAdvances)
    const advanceViews: AdvanceView[] = myAdvances.map((a) => {
      const reps = repsByAdvance.get(a.id) ?? []
      const repaidTotal = reps.reduce((s, r) => s + r.amount, 0)
      const paidOtherMonths = reps
        .filter((r) => r.month !== month)
        .reduce((s, r) => s + r.amount, 0)
      const remaining = a.amount - paidOtherMonths
      const remainingNow = Math.max(a.amount - repaidTotal, 0)
      if (remainingNow > 0) outstanding += remainingNow

      let rawPlanAmount: number | null = null
      let planAmount: number | null = null
      let deferredAmount = 0

      if (remaining > 0 && a.advance_date.slice(0, 7) <= month) {
        const raw = a.installment > 0 ? Math.min(a.installment, remaining) : remaining
        rawPlanAmount = raw
        uncappedDeduction += raw
        const take = Math.min(raw, capLeft)
        capLeft -= take
        planAmount = take
        cappedDeduction += take
        deferredAmount = raw - take
      }

      return {
        ...a,
        repaidTotal,
        remainingNow,
        rawPlanAmount,
        planAmount,
        deferredAmount,
        hasAnyRepayment: reps.length > 0,
        repaidThisMonth: reps.some((r) => r.month === month),
      }
    })

    // L6: Active employees always show; deactivated employees show read-only
    // when they have a paid run or bonus in the viewed month, or unpaid advance.
    const showInactive = !user.active && (run !== null || myBonuses.length > 0 || outstanding > 0)
    if (!user.active && !showInactive) continue

    const base = run ? run.base : salaryBase
    const finalBonus = run ? run.bonus : bonusTotal
    const deduction = run ? run.deduction : cappedDeduction
    const net = run ? run.net : base + finalBonus - deduction
    const carryOverAmount = run ? 0 : Math.max(uncappedDeduction - cappedDeduction, 0)

    rows.push({
      user,
      roles: [user.role],
      base,
      bonuses: myBonuses,
      bonusTotal: finalBonus,
      advances: advanceViews,
      outstanding,
      uncappedDeduction,
      deduction,
      carryOverAmount,
      net,
      run,
    })
  }

  // Show active employees first (alphabetical by username), then historical inactive rows.
  rows.sort((a, b) => {
    if (a.user.active !== b.user.active) return a.user.active ? -1 : 1
    return a.user.username.localeCompare(b.user.username)
  })

  return rows
}

/** Aggregate top-of-page KPI totals across all visible employee rows for the viewed month. */
export function summarizeMonthPayroll(rows: readonly UserPayroll[]): MonthPayrollSummary {
  let paidCount = 0
  let unpaidCount = 0
  let totalNet = 0
  let paidNet = 0
  let unpaidNet = 0
  let totalOutstanding = 0

  for (const r of rows) {
    totalNet += r.net
    totalOutstanding += r.outstanding
    if (r.run) {
      paidCount += 1
      paidNet += r.net
    } else if (r.user.active) {
      unpaidCount += 1
      unpaidNet += r.net
    }
  }

  return {
    employeeCount: rows.length,
    paidCount,
    unpaidCount,
    totalNet,
    paidNet,
    unpaidNet,
    totalOutstanding,
  }
}
