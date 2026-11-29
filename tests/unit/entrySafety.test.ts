import { describe, expect, it } from 'vitest'
import { syncAutoCash } from '../../src/lib/cashAllocation'
import {
  applyZeroCash,
  buildEditDiff,
  checkAbnormalCash,
  DUPLICATE_WINDOW_MS,
  findRecentDuplicateEntry,
  formatBackdateBanner,
  formatDuplicateWarning,
  resetCashAutoFill,
  type RecentEntryCandidate,
} from '../../src/lib/entrySafety'

describe('entrySafety — zero-cash & auto-fill state (Part 2E)', () => {
  it('applyZeroCash sets cash to 0 and locks out auto-fill on subsequent qty changes', () => {
    const zeroed = applyZeroCash()
    expect(zeroed).toEqual({ cash: '0', cashTouched: true })
    // Qty changes from 5 to 10 (charge 3000 -> 6000): cash MUST stay "0"
    expect(syncAutoCash(zeroed.cash, 6000, zeroed.cashTouched)).toBe('0')
  })

  it('resetCashAutoFill re-arms auto-fill on agent change or post-save reset', () => {
    const reset = resetCashAutoFill(0)
    expect(reset).toEqual({ cash: '', cashTouched: false })
    expect(syncAutoCash(reset.cash, 3000, reset.cashTouched)).toBe('3000')

    const switched = resetCashAutoFill(4500)
    expect(switched).toEqual({ cash: '4500', cashTouched: false })
    expect(syncAutoCash(switched.cash, 6000, switched.cashTouched)).toBe('6000')
  })
})

describe('entrySafety — duplicate soft-warning matcher (Part 3G)', () => {
  const nowMs = Date.parse('2026-11-29T08:00:00Z')
  const makeRow = (
    overrides: Partial<RecentEntryCandidate> = {},
  ): RecentEntryCandidate => ({
    id: 'e-1',
    agent_id: 'agent-1',
    entry_date: '2026-11-29',
    delivered_qty: 10,
    returned_qty: 5,
    amount_collected: 3000,
    created_at: new Date(nowMs - 5 * 60 * 1000).toISOString(),
    ...overrides,
  })

  it('matches inside the 15-minute window (14:59)', () => {
    const within = makeRow({
      created_at: new Date(nowMs - (DUPLICATE_WINDOW_MS - 1000)).toISOString(),
    })
    const hit = findRecentDuplicateEntry(
      [within],
      { agent_id: 'agent-1', entry_date: '2026-11-29', delivered_qty: 10, returned_qty: 5 },
      nowMs,
    )
    expect(hit?.id).toBe('e-1')
    expect(formatDuplicateWarning(within, 'ကိုအောင်')).toContain('ကိုအောင်')
    expect(formatDuplicateWarning(within, 'ကိုအောင်')).toContain('10 ဗူး')
  })

  it('does NOT match outside the 15-minute window (15:01)', () => {
    const outside = makeRow({
      created_at: new Date(nowMs - (DUPLICATE_WINDOW_MS + 1000)).toISOString(),
    })
    const hit = findRecentDuplicateEntry(
      [outside],
      { agent_id: 'agent-1', entry_date: '2026-11-29', delivered_qty: 10, returned_qty: 5 },
      nowMs,
    )
    expect(hit).toBeNull()
  })

  it('ignores different delivered_qty, returned_qty, agent_id, or entry_date', () => {
    const rows = [
      makeRow({ id: 'diff-del', delivered_qty: 11 }),
      makeRow({ id: 'diff-ret', returned_qty: 4 }),
      makeRow({ id: 'diff-agent', agent_id: 'agent-2' }),
      makeRow({ id: 'diff-date', entry_date: '2026-11-28' }),
    ]
    const hit = findRecentDuplicateEntry(
      rows,
      { agent_id: 'agent-1', entry_date: '2026-11-29', delivered_qty: 10, returned_qty: 5 },
      nowMs,
    )
    expect(hit).toBeNull()
  })

  it('picks the most recent matching entry when multiple exist', () => {
    const older = makeRow({ id: 'older', created_at: new Date(nowMs - 10 * 60 * 1000).toISOString() })
    const newer = makeRow({ id: 'newer', created_at: new Date(nowMs - 2 * 60 * 1000).toISOString() })
    const hit = findRecentDuplicateEntry(
      [older, newer],
      { agent_id: 'agent-1', entry_date: '2026-11-29', delivered_qty: 10, returned_qty: 5 },
      nowMs,
    )
    expect(hit?.id).toBe('newer')
  })
})

describe('entrySafety — abnormal-cash predicate (Part 3H)', () => {
  it('never triggers on exact payment, even >= 500,000', () => {
    const res = checkAbnormalCash({
      totalCash: 600_000,
      chargeToday: 600_000,
      createsOverpayment: false,
    })
    expect(res.abnormal).toBe(false)
    expect(res.message).toBeNull()
  })

  it('does not trigger on normal small underpayment', () => {
    const res = checkAbnormalCash({
      totalCash: 50_000,
      chargeToday: 100_000,
      createsOverpayment: false,
    })
    expect(res.abnormal).toBe(false)
  })

  it('triggers on cash >= 500,000 when different from today charge', () => {
    const res = checkAbnormalCash({
      totalCash: 500_000,
      chargeToday: 100_000,
      createsOverpayment: false,
    })
    expect(res.abnormal).toBe(true)
    expect(res.reasons).toContain('high_amount')
    expect(res.reasons).toContain('triple_charge')
    expect(res.message).toContain('500,000')
    expect(res.message).toContain('100,000')
  })

  it('triggers on overpayment even for small amounts', () => {
    const res = checkAbnormalCash({
      totalCash: 15_000,
      chargeToday: 10_000,
      createsOverpayment: true,
    })
    expect(res.abnormal).toBe(true)
    expect(res.reasons).toEqual(['overpayment'])
  })

  it('triggers on cash >= 3x today charge even without overpayment (large old debt)', () => {
    const res = checkAbnormalCash({
      totalCash: 30_000,
      chargeToday: 10_000,
      createsOverpayment: false,
    })
    expect(res.abnormal).toBe(true)
    expect(res.reasons).toEqual(['triple_charge'])
  })

  it('does not trigger on 2.9x charge when paying off old debt without overpayment and < 500,000', () => {
    const res = checkAbnormalCash({
      totalCash: 29_000,
      chargeToday: 10_000,
      createsOverpayment: false,
    })
    expect(res.abnormal).toBe(false)
  })
})

describe('entrySafety — backdate banner & edit diff (Parts 3J, 3K)', () => {
  it('returns null when selected date equals today, and Burmese banner with 12h time when backdated', () => {
    expect(formatBackdateBanner('2026-11-29', '2026-11-29')).toBeNull()
    const msg = formatBackdateBanner('2026-11-27', '2026-11-29', '2026-11-29T08:30:00Z')
    expect(msg).toContain('ရက်စွဲ ပြန်သတ်မှတ်ထားသည် — 2026-11-27')
    expect(msg).toMatch(/AM|PM/)
  })

  it('builds compact before -> after diff lines and returns empty array when unchanged', () => {
    expect(
      buildEditDiff([
        { label: 'ပမာဏ', before: 5000, after: 5000 },
        { label: 'မှတ်ချက်', before: null, after: '' },
      ]),
    ).toEqual([])

    expect(
      buildEditDiff([
        { label: 'ပို့', before: 10, after: 12 },
        { label: 'ငွေ', before: 3000, after: 3600, format: (v) => `${v} ကျပ်` },
        { label: 'ပြန်', before: 5, after: 5 },
      ]),
    ).toEqual([
      { label: 'ပို့', before: '10', after: '12' },
      { label: 'ငွေ', before: '3000 ကျပ်', after: '3600 ကျပ်' },
    ])
  })
})
