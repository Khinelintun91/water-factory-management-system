import { describe, expect, it } from 'vitest'
import {
  buildPayrollMonthOptions,
  computePayrollRows,
  summarizeMonthPayroll,
} from '../../src/lib/payroll'
import { NOTIFICATION_KIND_STYLE } from '../../src/components/NotificationBell'
import type { Advance, AdvanceRepayment, Bonus, PayrollRun, Profile, SalarySetting } from '../../src/lib/types'

const staffActive: Profile = {
  id: 'u-staff-1',
  username: 'ko_min',
  display_name: 'ကိုမင်း',
  role: 'staff',
  agent_id: null,
  active: true,
}

const staffInactiveWithRun: Profile = {
  id: 'u-staff-2',
  username: 'ko_aung',
  display_name: 'ကိုအောင်',
  role: 'staff',
  agent_id: null,
  active: false,
}

const staffInactiveNoActivity: Profile = {
  id: 'u-staff-3',
  username: 'ko_gone',
  display_name: 'ကိုဂွန်း',
  role: 'staff',
  agent_id: null,
  active: false,
}

const ownerProfile: Profile = {
  id: 'u-owner',
  username: 'owner',
  display_name: 'ပိုင်ရှင်',
  role: 'owner',
  agent_id: null,
  active: true,
}

describe('payroll pure helpers (Fix Pack L)', () => {
  it('caps advance deductions at (base + bonus) and calculates carry-over (Q1 Option A)', () => {
    const salaries: SalarySetting[] = [
      { user_id: 'u-staff-1', monthly_salary: 300_000, updated_at: '2026-12-01T00:00:00Z' },
    ]
    const bonuses: Bonus[] = [
      {
        id: 'b-1',
        user_id: 'u-staff-1',
        month: '2026-12',
        amount: 20_000,
        note: 'OT',
        created_by: 'u-owner',
        created_at: '2026-12-10T00:00:00Z',
        updated_at: '2026-12-10T00:00:00Z',
      },
    ]
    const advances: Advance[] = [
      {
        id: 'a-1',
        user_id: 'u-staff-1',
        advance_date: '2026-12-05',
        amount: 250_000,
        installment: 0,
        note: 'First',
        created_by: 'u-owner',
        created_at: '2026-12-05T00:00:00Z',
        updated_at: '2026-12-05T00:00:00Z',
      },
      {
        id: 'a-2',
        user_id: 'u-staff-1',
        advance_date: '2026-12-12',
        amount: 150_000,
        installment: 0,
        note: 'Second',
        created_by: 'u-owner',
        created_at: '2026-12-12T00:00:00Z',
        updated_at: '2026-12-12T00:00:00Z',
      },
    ]

    const rows = computePayrollRows({
      profiles: [ownerProfile, staffActive],
      salaries,
      bonuses,
      advances,
      repayments: [],
      runs: [],
      month: '2026-12',
    })

    expect(rows).toHaveLength(1)
    const row = rows[0]
    expect(row.base).toBe(300_000)
    expect(row.bonusTotal).toBe(20_000)
    expect(row.uncappedDeduction).toBe(400_000)
    expect(row.deduction).toBe(320_000)
    expect(row.carryOverAmount).toBe(80_000)
    expect(row.net).toBe(0)
    // Deterministic allocation: first advance takes 250,000, second takes 70,000 with 80,000 deferred
    expect(row.advances[0].planAmount).toBe(250_000)
    expect(row.advances[0].deferredAmount).toBe(0)
    expect(row.advances[1].planAmount).toBe(70_000)
    expect(row.advances[1].deferredAmount).toBe(80_000)
  })

  it('keeps deactivated employees visible when they have a paid run or unpaid advance, hiding idle ones (L6)', () => {
    const runs: PayrollRun[] = [
      {
        id: 'r-1',
        user_id: 'u-staff-2',
        month: '2026-11',
        base: 280_000,
        bonus: 0,
        deduction: 30_000,
        net: 250_000,
        created_by: 'u-owner',
        created_at: '2026-11-30T10:00:00Z',
      },
    ]
    const advances: Advance[] = [
      {
        id: 'a-old',
        user_id: 'u-staff-2',
        advance_date: '2026-11-10',
        amount: 50_000,
        installment: 30_000,
        note: null,
        created_by: 'u-owner',
        created_at: '2026-11-10T00:00:00Z',
        updated_at: '2026-11-10T00:00:00Z',
      },
    ]
    const repayments: AdvanceRepayment[] = [
      {
        id: 'rep-1',
        advance_id: 'a-old',
        month: '2026-11',
        amount: 30_000,
        created_at: '2026-11-30T10:00:00Z',
      },
    ]

    const rows = computePayrollRows({
      profiles: [staffInactiveNoActivity, staffInactiveWithRun, staffActive],
      salaries: [{ user_id: 'u-staff-1', monthly_salary: 300_000, updated_at: '2026-11-01T00:00:00Z' }],
      bonuses: [],
      advances,
      repayments,
      runs,
      month: '2026-11',
    })

    // Active staff first, then inactive staff with paid run/unpaid advance; idle inactive hidden
    expect(rows.map((r) => r.user.id)).toEqual(['u-staff-1', 'u-staff-2'])
    expect(rows[1].outstanding).toBe(20_000)
    expect(rows[1].advances[0].hasAnyRepayment).toBe(true)

    const summary = summarizeMonthPayroll(rows)
    expect(summary).toEqual({
      employeeCount: 2,
      paidCount: 1,
      unpaidCount: 1,
      totalNet: 550_000,
      paidNet: 250_000,
      unpaidNet: 300_000,
      totalOutstanding: 20_000,
    })
  })

  it('builds month options from 2020-01 through the provided Yangon date (newest first)', () => {
    const opts = buildPayrollMonthOptions('2026-12-24')
    expect(opts[0].value).toBe('2026-12')
    expect(opts[opts.length - 1].value).toBe('2020-01')
    expect(opts).toHaveLength(7 * 12)
  })

  it('registers HandCoins icon styles for payroll notification kinds (Q2)', () => {
    expect(NOTIFICATION_KIND_STYLE.payroll).toBeDefined()
    expect(NOTIFICATION_KIND_STYLE.payroll_edit).toBeDefined()
    expect(NOTIFICATION_KIND_STYLE.payroll_delete).toBeDefined()
  })
})
