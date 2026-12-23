import { describe, expect, it } from 'vitest'
import {
  addDays,
  buildReportExcelSheets,
  computeQuickRange,
  countUnpaidTodayTrips,
  isWriteOffEligibleAgent,
  monthEnd,
  monthList,
  newWriteOffRequestId,
  validateReportRange,
  validateWriteOffInput,
} from '../../src/lib/reportsHelpers'

describe('reportsHelpers (Fix Pack J)', () => {
  it('monthEnd, monthList, and addDays handle leap years and year boundaries', () => {
    expect(monthEnd('2024-02-10')).toBe('2024-02-29')
    expect(monthEnd('2026-02-10')).toBe('2026-02-28')
    expect(monthList('2026-02', 3)).toEqual(['2025-12', '2026-01', '2026-02'])
    expect(addDays('2026-01-01', -1)).toBe('2025-12-31')
  })

  it('validateReportRange rejects blank, malformed, and inverted ranges', () => {
    expect(validateReportRange('2026-12-01', '2026-12-31')).toEqual({ valid: true })
    expect(validateReportRange('2026-12-15', '2026-12-15')).toEqual({ valid: true })
    expect(validateReportRange('', '2026-12-31').valid).toBe(false)
    expect(validateReportRange('2026-12-31', '2026-12-01').valid).toBe(false)
  })

  it('computeQuickRange computes today, this_month, last_month (across Jan->Dec), and this_year', () => {
    expect(computeQuickRange('today', '2026-01-15')).toEqual({ from: '2026-01-15', to: '2026-01-15' })
    expect(computeQuickRange('this_month', '2026-01-15')).toEqual({ from: '2026-01-01', to: '2026-01-31' })
    expect(computeQuickRange('last_month', '2026-01-15')).toEqual({ from: '2025-12-01', to: '2025-12-31' })
    expect(computeQuickRange('this_year', '2026-01-15')).toEqual({ from: '2026-01-01', to: '2026-12-31' })
  })

  it('isWriteOffEligibleAgent includes paused agents and excludes closed/archived agents', () => {
    expect(isWriteOffEligibleAgent({ closed_at: null, archived_at: null })).toBe(true)
    expect(isWriteOffEligibleAgent({ closed_at: '2026-12-01T00:00:00Z', archived_at: null })).toBe(false)
    expect(isWriteOffEligibleAgent({ closed_at: null, archived_at: '2026-12-01T00:00:00Z' })).toBe(false)
  })

  it('validateWriteOffInput enforces note >= 2, locked month, positive debt, and <= agentDebt', () => {
    const empty = new Set<string>()
    const locked = new Set(['2026-12'])

    expect(
      validateWriteOffInput({
        agentId: 'a1',
        amount: 5000,
        note: 'ဆိုင်ပိတ်',
        agentDebt: 10000,
        todayStr: '2026-12-23',
        lockedMonths: empty,
      }),
    ).toEqual({ ok: true })

    // 1-char note rejected
    expect(
      validateWriteOffInput({
        agentId: 'a1',
        amount: 5000,
        note: 'x',
        agentDebt: 10000,
        todayStr: '2026-12-23',
        lockedMonths: empty,
      }).ok,
    ).toBe(false)

    // Over-debt rejected (Option A)
    expect(
      validateWriteOffInput({
        agentId: 'a1',
        amount: 12000,
        note: 'too big',
        agentDebt: 10000,
        todayStr: '2026-12-23',
        lockedMonths: empty,
      }).ok,
    ).toBe(false)

    // Zero or negative debt rejected
    expect(
      validateWriteOffInput({
        agentId: 'a1',
        amount: 100,
        note: 'no debt',
        agentDebt: 0,
        todayStr: '2026-12-23',
        lockedMonths: empty,
      }).ok,
    ).toBe(false)

    // Locked month rejected
    expect(
      validateWriteOffInput({
        agentId: 'a1',
        amount: 1000,
        note: 'locked',
        agentDebt: 10000,
        todayStr: '2026-12-23',
        lockedMonths: locked,
      }).ok,
    ).toBe(false)
  })

  it('countUnpaidTodayTrips credits entry-linked payments before marking a trip unpaid', () => {
    const entries = [
      { id: 'e1', amount: 5000, amount_collected: 5000 }, // paid in cash
      { id: 'e2', amount: 5000, amount_collected: 0 }, // paid via linked payment
      { id: 'e3', amount: 5000, amount_collected: 2000 }, // still owes 3000
    ]
    const linked = new Map([['e2', 5000]])
    expect(countUnpaidTodayTrips(entries, linked)).toBe(1)
  })

  it('buildReportExcelSheets builds all 7 sheets including damage charges and cash/digital splits', () => {
    const sheets = buildReportExcelSheets({
      from: '2026-12-01',
      to: '2026-12-31',
      report: {
        sales: 100000,
        damageCharges: 20000,
        collected: 80000,
        collectedCash: 60000,
        collectedDigital: 20000,
        writeOffs: 5000,
        expenseTotal: 15000,
        byCategory: [{ name: 'ကားဆီဖိုး', total: 15000 }],
        payroll: 10000,
        profit: 90000,
        forfeitureIncome: 0,
        refunds: 0,
        depositLiability: 50000,
        receivable: 35000,
        receivableRaw: 35000,
        aging: { d30: 35000, d60: 0, d60p: 0 },
        agingRows: [{ bucket: 'd30', agent: 'Agent A', date: '2026-12-10', days: 13, amount: 35000 }],
        perAgent: [
          {
            id: 'a1',
            name: 'Agent A',
            closed: false,
            deleted: false,
            sales: 100000,
            damageCharges: 20000,
            collected: 80000,
            writeOff: 5000,
            receivable: 35000,
            receivableRaw: 35000,
            bottles: 10,
            deposit: 50000,
          },
        ],
      },
      employeePerf: [
        {
          id: 'u1',
          bottles: 20,
          cash: 40000,
          debtCash: 20000,
          debtDigital: 20000,
          debtCollected: 40000,
          cashTotal: 60000,
          total: 80000,
        },
      ],
      rangeWriteOffs: [
        {
          id: 'w1',
          agent_id: 'a1',
          agent_name: 'Agent A',
          writeoff_date: '2026-12-15',
          amount: 5000,
          note: 'waived',
          created_by: 'u1',
          created_at: '2026-12-15T04:00:00Z',
        },
      ],
      displayTrend: [{ month: '2026-12', sales: 100000, damage: 20000, costs: 30000, profit: 90000 }],
      profileNameById: new Map([['u1', 'ဦးမောင်']]),
    })
    expect(sheets.map((s) => s.name)).toEqual([
      'အကျဉ်းချုပ်',
      'ကိုယ်စားလှယ်အလိုက်',
      'စရိတ်အမျိုးအစား',
      'ဝန်ထမ်းစွမ်းဆောင်ရည်',
      'ကြွေးသက်တမ်း',
      'ကြွေးပယ်ဖျက်',
      'လအလိုက်',
    ])
    expect(sheets[0]!.rows).toContainEqual(['ပျက်စီးကြေး', 20000])
    expect(sheets[0]!.rows).toContainEqual(['ကောက်ခံရငွေ (ငွေသား)', 60000])
    expect(sheets[0]!.rows).toContainEqual(['ကောက်ခံရငွေ (ဒစ်ဂျစ်တယ်/ဘဏ်)', 20000])
  })

  it('generates distinct UUIDv4 request IDs', () => {
    const a = newWriteOffRequestId()
    const b = newWriteOffRequestId()
    expect(a).toMatch(/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i)
    expect(a).not.toBe(b)
  })
})
