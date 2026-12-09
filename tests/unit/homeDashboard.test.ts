import { describe, expect, it } from 'vitest'
import {
  buildEmployeeSummaries,
  evaluateEmpHandoverStatus,
  normalizeDateInput,
  resolveDateOnResume,
  shouldPollDashboard,
  summarizeDayTotals,
  type DayEntryInput,
  type DayPaymentInput,
} from '../../src/lib/homeDashboard'
import type { Role } from '../../src/lib/types'

describe('homeDashboard (Home UI Pack B)', () => {
  describe('summarizeDayTotals', () => {
    it('separates delivery trips (delivered_qty > 0) from bottle-only pickups (delivered_qty === 0 && returned_qty > 0)', () => {
      const entries: DayEntryInput[] = [
        { delivered_qty: 10, returned_qty: 8, amount: 3000, amount_collected: 2000, created_by: 's1', received_by: null },
        { delivered_qty: 0, returned_qty: 5, amount: 0, amount_collected: 0, created_by: 's1', received_by: null },
        { delivered_qty: 6, returned_qty: 6, amount: 1800, amount_collected: 1800, created_by: 's2', received_by: 's2' },
        { delivered_qty: 0, returned_qty: 3, amount: 0, amount_collected: 0, created_by: 's2', received_by: null },
      ]
      const payments: DayPaymentInput[] = [
        { amount: 5000, created_by: 's1', received_by: 's2' },
      ]

      expect(summarizeDayTotals(entries, payments)).toEqual({
        trips: 2,
        bottleOnlyTrips: 2,
        out: 16,
        in: 22,
        sales: 4800,
        entryCash: 3800,
        payments: 5000,
        paymentCash: 5000,
        paymentDigital: 0,
        netCash: 8800,
      })
    })

    it('splits agent_payments into paymentCash (cash/null) and paymentDigital (KBZPay/WavePay/bank)', () => {
      const payments: DayPaymentInput[] = [
        { amount: 20000, method: 'cash', created_by: 's1', received_by: 's1' },
        { amount: 5000, method: null, created_by: 's1', received_by: 's1' },
        { amount: 15000, method: 'KBZPay', created_by: 's2', received_by: 's2' },
        { amount: 8000, method: 'WavePay', created_by: 's2', received_by: 's2' },
        { amount: 12000, method: 'bank', created_by: 's2', received_by: 's2' },
      ]
      const totals = summarizeDayTotals([], payments)
      expect(totals.payments).toBe(60000)
      expect(totals.paymentCash).toBe(25000)
      expect(totals.paymentDigital).toBe(35000)
      expect(totals.netCash).toBe(60000)
    })
  })

  describe('evaluateEmpHandoverStatus', () => {
    it('flags pending when non-owner has cash > 0 and no handover row', () => {
      expect(evaluateEmpHandoverStatus(50000, null, 'staff')).toEqual({
        kind: 'pending',
        diff: null,
        label: 'မအပ်ရသေး',
      })
      expect(evaluateEmpHandoverStatus(50000, undefined, 'co_owner')).toEqual({
        kind: 'pending',
        diff: null,
        label: 'မအပ်ရသေး',
      })
    })

    it('returns none for primary owner with no handover row, or anyone with 0 cash and no handover row', () => {
      expect(evaluateEmpHandoverStatus(50000, null, 'owner')).toEqual({
        kind: 'none',
        diff: null,
        label: '',
      })
      expect(evaluateEmpHandoverStatus(0, null, 'staff')).toEqual({
        kind: 'none',
        diff: null,
        label: '',
      })
    })

    it('computes match, short, and over against combined cash when a handover row exists', () => {
      expect(
        evaluateEmpHandoverStatus(50000, { employee_id: 's1', expected: 50000, received: 50000 }, 'staff'),
      ).toEqual({ kind: 'match', diff: 0, label: 'ကိုက်ညီ' })

      expect(
        evaluateEmpHandoverStatus(50000, { employee_id: 's1', expected: 50000, received: 45000 }, 'staff'),
      ).toEqual({ kind: 'short', diff: -5000, label: 'လို' })

      expect(
        evaluateEmpHandoverStatus(50000, { employee_id: 's1', expected: 50000, received: 52000 }, 'staff'),
      ).toEqual({ kind: 'over', diff: 2000, label: 'ပို' })
    })
  })

  describe('buildEmployeeSummaries', () => {
    const names = new Map<string, string>([
      ['own', 'Ko Owner'],
      ['s1', 'Mg Aung'],
      ['s2', 'Mg Ba'],
    ])
    const roles = new Map<string, Role>([
      ['own', 'owner'],
      ['s1', 'staff'],
      ['s2', 'staff'],
    ])

    it('attributes delivery cash and debt payments to coalesce(received_by, created_by) while keeping trip counts on created_by', () => {
      // Owner typed an entry where Mg Aung physically received the 30,000 MMK,
      // and Mg Aung typed a payment where Mg Ba physically received 20,000 MMK.
      const entries: DayEntryInput[] = [
        { delivered_qty: 10, returned_qty: 5, amount: 35000, amount_collected: 30000, created_by: 'own', received_by: 's1' },
        { delivered_qty: 0, returned_qty: 4, amount: 0, amount_collected: 0, created_by: 's1', received_by: null },
      ]
      const payments: DayPaymentInput[] = [
        { amount: 20000, created_by: 's1', received_by: 's2' },
        { amount: 10000, created_by: 's1', received_by: null },
      ]
      const handovers = [
        { employee_id: 's1', expected: 40000, received: 40000 },
        { employee_id: 's2', expected: 20000, received: 15000 },
      ]

      const rows = buildEmployeeSummaries({
        entries,
        payments,
        names,
        roles,
        handovers,
        includeHandover: true,
      })

      const byId = new Map(rows.map((r) => [r.id, r]))

      // Owner recorded the delivery trip (1 trip, 10 out, 5 in, 5,000 unpaid debt)
      // but holds 0 cash because received_by was s1.
      expect(byId.get('own')).toMatchObject({
        trips: 1,
        bottleOnlyTrips: 0,
        out: 10,
        in: 5,
        debt: 5000,
        cash: 0,
        payments: 0,
        totalCash: 0,
        handover: { kind: 'none' },
      })

      // Mg Aung holds 30,000 delivery cash + 10,000 fallback payment = 40,000 (matched).
      // His bottle-only entry increments bottleOnlyTrips (1), NOT trips (0).
      expect(byId.get('s1')).toMatchObject({
        trips: 0,
        bottleOnlyTrips: 1,
        out: 0,
        in: 4,
        cash: 30000,
        payments: 10000,
        totalCash: 40000,
        handover: { kind: 'match', diff: 0, label: 'ကိုက်ညီ' },
      })

      // Mg Ba holds 20,000 payment cash, handed over 15,000 -> short by -5,000.
      expect(byId.get('s2')).toMatchObject({
        trips: 0,
        cash: 0,
        payments: 20000,
        totalCash: 20000,
        handover: { kind: 'short', diff: -5000, label: 'လို' },
      })
    })

    it('hides handover badges when includeHandover is false (staff view)', () => {
      const rows = buildEmployeeSummaries({
        entries: [
          { delivered_qty: 5, returned_qty: 5, amount: 1500, amount_collected: 1500, created_by: 's1', received_by: 's1' },
        ],
        payments: [],
        names,
        roles,
        handovers: [{ employee_id: 's1', expected: 1500, received: 1000 }],
        includeHandover: false,
      })
      expect(rows).toHaveLength(1)
      expect(rows[0].totalCash).toBe(1500)
      expect(rows[0].handover).toEqual({ kind: 'none', diff: null, label: '' })
    })

    it('falls back to အခြား ဝန်ထမ်း only when an id is missing from names map', () => {
      const rows = buildEmployeeSummaries({
        entries: [
          { delivered_qty: 2, returned_qty: 0, amount: 600, amount_collected: 600, created_by: 'unknown-id', received_by: null },
        ],
        payments: [],
        names: new Map(),
      })
      expect(rows[0].name).toBe('အခြား ဝန်ထမ်း')
    })

    it('excludes non-cash digital payments from handover badge expected math (Fix Pack H — H-I / H3)', () => {
      const rows = buildEmployeeSummaries({
        entries: [
          { delivered_qty: 10, returned_qty: 10, amount: 10000, amount_collected: 10000, created_by: 's1', received_by: 's1' },
        ],
        payments: [
          { amount: 50000, method: 'kbzpay', created_by: 's1', received_by: 's1' },
          { amount: 40000, method: 'wavepay', created_by: 's2', received_by: 's2' },
        ],
        names,
        roles,
        handovers: [{ employee_id: 's1', expected: 10000, received: 10000 }],
        includeHandover: true,
      })
      const byId = new Map(rows.map((r) => [r.id, r]))
      // s1 has 10,000 physical cash + 50,000 kbzpay -> handover of 10,000 MATCHES!
      expect(byId.get('s1')).toMatchObject({
        cash: 10000,
        cashPayments: 0,
        digitalPayments: 50000,
        cashExpected: 10000,
        totalCash: 60000,
        handover: { kind: 'match', diff: 0, label: 'ကိုက်ညီ' },
      })
      // s2 has ONLY 40,000 wavepay (0 physical cash) -> NOT pending handover!
      expect(byId.get('s2')).toMatchObject({
        cash: 0,
        cashPayments: 0,
        digitalPayments: 40000,
        cashExpected: 0,
        totalCash: 40000,
        handover: { kind: 'none', diff: null, label: '' },
      })
    })
  })

  describe('freshness lifecycle helpers', () => {
    it('polls only when visible AND viewing today', () => {
      expect(shouldPollDashboard({ date: '2026-12-02', today: '2026-12-02', visibilityState: 'visible' })).toBe(true)
      expect(shouldPollDashboard({ date: '2026-12-02', today: '2026-12-02', visibilityState: 'hidden' })).toBe(false)
      expect(shouldPollDashboard({ date: '2026-12-01', today: '2026-12-02', visibilityState: 'visible' })).toBe(false)
    })

    it('advances date at midnight Yangon rollover only when followingToday is true', () => {
      expect(resolveDateOnResume({ date: '2026-12-01', today: '2026-12-02', followingToday: true })).toBe('2026-12-02')
      expect(resolveDateOnResume({ date: '2026-12-01', today: '2026-12-02', followingToday: false })).toBe('2026-12-01')
      expect(resolveDateOnResume({ date: '2026-12-02', today: '2026-12-02', followingToday: true })).toBe('2026-12-02')
    })

    it('falls back to today when the date picker is cleared (D4)', () => {
      expect(normalizeDateInput('', '2026-12-05')).toEqual({
        date: '2026-12-05',
        followingToday: true,
      })
      expect(normalizeDateInput('   ', '2026-12-05')).toEqual({
        date: '2026-12-05',
        followingToday: true,
      })
      expect(normalizeDateInput('2026-12-01', '2026-12-05')).toEqual({
        date: '2026-12-01',
        followingToday: false,
      })
      expect(normalizeDateInput('2026-12-05', '2026-12-05')).toEqual({
        date: '2026-12-05',
        followingToday: true,
      })
    })

    it('limits pending handover badge strictly to staff/manager/co_owner roles (D3)', () => {
      expect(evaluateEmpHandoverStatus(50000, null, 'agent')).toEqual({
        kind: 'none',
        diff: null,
        label: '',
      })
      expect(evaluateEmpHandoverStatus(50000, null, null)).toEqual({
        kind: 'none',
        diff: null,
        label: '',
      })
      expect(evaluateEmpHandoverStatus(50000, null, 'manager')).toEqual({
        kind: 'pending',
        diff: null,
        label: 'မအပ်ရသေး',
      })
    })
  })
})
