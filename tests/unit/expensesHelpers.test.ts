import { describe, expect, it } from 'vitest'
import {
  AUTO_EXPENSE_CATEGORY,
  buildExpenseCsvData,
  buildExpenseMonthOptions,
  canMutateExpenseRow,
  computeDayExpenseTotal,
  filterExpenses,
  formatExpensePeriodLabel,
  isExpenseMonthLocked,
  isoToYangonDate,
  newExpenseRequestId,
  normalizeExpenseDateInput,
  summarizeExpenseBreakdown,
  toYearMonth,
  type ExpenseRecord,
} from '../../src/lib/expensesHelpers'

function makeExpense(overrides: Partial<ExpenseRecord> = {}): ExpenseRecord {
  return {
    id: 'exp-1',
    expense_date: '2026-12-23',
    category_id: 'cat-fuel',
    title: 'ကားဆီဖိုး',
    amount: 25000,
    notes: null,
    change_reason: null,
    source_settlement_id: null,
    created_by: 'u-owner',
    created_at: '2026-12-23T04:00:00Z', // 10:30 Yangon on 2026-12-23
    ...overrides,
  }
}

describe('expensesHelpers (Fix Pack I)', () => {
  it('buildExpenseMonthOptions starts at current Yangon month (no future next month) down to 2020-01', () => {
    const opts = buildExpenseMonthOptions('2026-12-23')
    expect(opts[0]).toEqual({ value: 'all', label: 'အားလုံး' })
    expect(opts[1]).toEqual({ value: '2026-12', label: 'ဒီဇင်ဘာ 2026' })
    expect(opts.some((o) => o.value === '2027-01')).toBe(false)
    expect(opts[opts.length - 1]).toEqual({ value: '2020-01', label: 'ဇန်နဝါရီ 2020' })
  })

  it('formatExpensePeriodLabel formats all and YYYY-MM keys', () => {
    expect(formatExpensePeriodLabel('all')).toBe('အားလုံး')
    expect(formatExpensePeriodLabel('2026-01')).toBe('ဇန်နဝါရီ 2026')
    expect(formatExpensePeriodLabel('2026-12')).toBe('ဒီဇင်ဘာ 2026')
  })

  it('normalizeExpenseDateInput falls back cleanly when mobile clear empties date', () => {
    expect(normalizeExpenseDateInput('2026-12-20', '2026-12-23')).toBe('2026-12-20')
    expect(normalizeExpenseDateInput('', '2026-12-23')).toBe('2026-12-23')
    expect(normalizeExpenseDateInput('invalid', '2026-12-23')).toBe('2026-12-23')
  })

  it('isExpenseMonthLocked normalizes YYYY-MM-01 lock rows and detects locked dates', () => {
    const locks = new Set([toYearMonth('2026-11-01')])
    expect(isExpenseMonthLocked('2026-11-15', locks)).toBe(true)
    expect(isExpenseMonthLocked('2026-12-01', locks)).toBe(false)
    expect(isExpenseMonthLocked('', locks)).toBe(false)
  })

  it('canMutateExpenseRow enforces settlement lock, month lock, and Yangon same-day rule', () => {
    const emptyLocks = new Set<string>()
    const novLocked = new Set(['2026-11'])

    // Today's normal row -> allowed
    expect(canMutateExpenseRow(makeExpense(), emptyLocks, '2026-12-23')).toEqual({ allowed: true })

    // Settlement auto-booked row -> blocked
    expect(
      canMutateExpenseRow(makeExpense({ source_settlement_id: 'settle-1' }), emptyLocks, '2026-12-23'),
    ).toEqual({ allowed: false, reason: 'settlement' })

    // Locked month -> blocked even if created today (e.g. owner backdate into locked month)
    expect(
      canMutateExpenseRow(makeExpense({ expense_date: '2026-11-28' }), novLocked, '2026-12-23'),
    ).toEqual({ allowed: false, reason: 'locked' })

    // Created yesterday in Yangon -> blocked
    expect(
      canMutateExpenseRow(makeExpense({ created_at: '2026-12-22T17:00:00Z' }), emptyLocks, '2026-12-23'),
    ).toEqual({ allowed: false, reason: 'past' })

    // 17:30 UTC on Dec 22 = 00:00 Yangon on Dec 23 -> allowed on 2026-12-23!
    expect(isoToYangonDate('2026-12-22T17:30:00Z')).toBe('2026-12-23')
    expect(
      canMutateExpenseRow(makeExpense({ created_at: '2026-12-22T17:30:00Z' }), emptyLocks, '2026-12-23'),
    ).toEqual({ allowed: true })
  })

  it('filterExpenses filters by month, category, uncategorized, and search query', () => {
    const cats = new Map([
      ['cat-fuel', 'ကားဆီဖိုး'],
      ['cat-repair', 'ပြုပြင်ထိန်းသိမ်းမှု'],
    ])
    const rows = [
      makeExpense({ id: '1', expense_date: '2026-12-23', category_id: 'cat-fuel', title: 'ကား ၃A ဒီဇယ်', notes: 'ဆိုင်ကြီး' }),
      makeExpense({ id: '2', expense_date: '2026-11-10', category_id: 'cat-repair', title: 'ဘီးဖာ', notes: 'လမ်းဘေး' }),
      makeExpense({ id: '3', expense_date: '2026-12-05', category_id: null, title: 'အထွေထွေဝယ်', notes: null }),
    ]

    expect(
      filterExpenses(rows, { monthFilter: '2026-12', categoryFilter: 'all', query: '' }, cats).map((r) => r.id),
    ).toEqual(['1', '3'])

    expect(
      filterExpenses(rows, { monthFilter: 'all', categoryFilter: 'cat-repair', query: '' }, cats).map((r) => r.id),
    ).toEqual(['2'])

    expect(
      filterExpenses(rows, { monthFilter: 'all', categoryFilter: 'uncategorized', query: '' }, cats).map((r) => r.id),
    ).toEqual(['3'])

    expect(
      filterExpenses(rows, { monthFilter: 'all', categoryFilter: 'all', query: 'လမ်းဘေး' }, cats).map((r) => r.id),
    ).toEqual(['2'])
  })

  it('summarizeExpenseBreakdown follows filtered rows dynamically and computes percentages', () => {
    const cats = new Map([
      ['cat-fuel', 'ကားဆီဖိုး'],
      ['cat-repair', 'ပြုပြင်ထိန်းသိမ်းမှု'],
    ])
    const rows = [
      makeExpense({ category_id: 'cat-fuel', amount: 60000 }),
      makeExpense({ category_id: 'cat-fuel', amount: 15000 }),
      makeExpense({ category_id: 'cat-repair', amount: 25000 }),
    ]
    const bd = summarizeExpenseBreakdown(rows, cats)
    expect(bd.total).toBe(100000)
    expect(bd.items).toEqual([
      { name: 'ကားဆီဖိုး', total: 75000, pct: 75 },
      { name: 'ပြုပြင်ထိန်းသိမ်းမှု', total: 25000, pct: 25 },
    ])
  })

  it('computeDayExpenseTotal sums only rows matching target date (for backdate confirm)', () => {
    const rows = [
      makeExpense({ expense_date: '2026-12-23', amount: 30000 }),
      makeExpense({ expense_date: '2026-12-22', amount: 12000 }),
      makeExpense({ expense_date: '2026-12-22', amount: 8000 }),
    ]
    expect(computeDayExpenseTotal(rows, '2026-12-22')).toBe(20000)
    expect(computeDayExpenseTotal(rows, '2026-12-23')).toBe(30000)
    expect(computeDayExpenseTotal(rows, '2026-12-21')).toBe(0)
  })

  it('buildExpenseCsvData includes creator column and preserves title alongside category', () => {
    const cats = new Map([['cat-fuel', 'ကားဆီဖိုး']])
    const creators = new Map([['u-owner', 'ဦးမောင်']])
    const csv = buildExpenseCsvData([makeExpense({ notes: 'ဘောက်ချာ ၁၂' })], cats, creators)
    expect(csv.headers).toEqual(['ရက်စွဲ', 'အမျိုးအစား', 'အကြောင်းအရာ', 'ငွေပမာဏ', 'ထည့်သူ', 'မှတ်ချက်'])
    expect(csv.rows).toEqual([
      ['2026-12-23', 'ကားဆီဖိုး', 'ကားဆီဖိုး', 25000, 'ဦးမောင်', 'ဘောက်ချာ ၁၂'],
    ])
  })

  it('exposes reserved auto category constant and generates valid UUIDv4 request IDs', () => {
    expect(AUTO_EXPENSE_CATEGORY).toBe('ဗူးအပေါင် ဈေးကွာ')
    const id1 = newExpenseRequestId()
    const id2 = newExpenseRequestId()
    expect(id1).toMatch(/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i)
    expect(id1).not.toBe(id2)
  })
})
