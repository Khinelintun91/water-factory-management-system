import { beforeEach, describe, expect, it, vi } from 'vitest'
import { allocateCash } from '../../src/lib/cashAllocation'
import { buildEntryPayload, transitionEntryMode } from '../../src/lib/entryMode'
import {
  buildEntryMonthOptions,
  checkAbnormalCash,
  checkOverReturn,
  computeDeliveryAutoFill,
  computeEntriesTotals,
  filterAgentsByQuery,
  formatAgentOptionLabel,
  formatCrossStaffDuplicateWarning,
  getEntryLockReason,
  getZeroCashDebtWarningAmount,
  sortAgentsByCode,
  summarizeLinkedPayments,
} from '../../src/lib/entrySafety'
import { toEnglish } from '../../src/lib/i18n'
import { computeFormattedCaretPos, formatMoneyInput } from '../../src/lib/moneyInput'
import {
  adoptLegacyItem,
  clear,
  dismissLegacyItem,
  enqueue,
  flushQueueWithRpc,
  LEGACY_QUEUE_KEY,
  peekAll,
  peekLegacyItems,
  queueStorageKey,
  toCreateEntryRpcArgs,
  type CreateEntryRpcArgs,
  type EntryInsert,
} from '../../src/lib/offlineQueue'
import { friendlyError } from '../../src/lib/friendlyError'

class FakeStorage {
  private m = new Map<string, string>()
  getItem(k: string) {
    return this.m.has(k) ? this.m.get(k)! : null
  }
  setItem(k: string, v: string) {
    this.m.set(k, String(v))
  }
  removeItem(k: string) {
    this.m.delete(k)
  }
  clearAll() {
    this.m.clear()
  }
}

const storage = new FakeStorage()
Object.defineProperty(globalThis, 'localStorage', { value: storage, configurable: true })

describe('Pack E — U1 credit-aware auto-fill and zero-cash warning', () => {
  it('subtracts advance credit from delivery auto-fill when balance is negative', () => {
    // 50k credit covers 30k delivery -> auto-fill 0
    expect(computeDeliveryAutoFill(30_000, -50_000, 'delivery')).toBe(0)
    // 10k credit partially covers 30k delivery -> auto-fill 20k
    expect(computeDeliveryAutoFill(30_000, -10_000, 'delivery')).toBe(20_000)
    // Exact credit -> 0
    expect(computeDeliveryAutoFill(30_000, -30_000, 'delivery')).toBe(0)
    // Positive old debt -> auto-fill stays today's charge only
    expect(computeDeliveryAutoFill(30_000, 200_000, 'delivery')).toBe(30_000)
    // Unknown (null) balance -> falls back to today's charge
    expect(computeDeliveryAutoFill(30_000, null, 'delivery')).toBe(30_000)
    // Bottle-only mode NEVER auto-fills (U8)
    expect(computeDeliveryAutoFill(30_000, 0, 'bottle_only')).toBe(0)
  })

  it('fires zero-cash red warning ONLY when resultingBalance > 0 and uses resultingBalance', () => {
    // Agent has -50k credit, today due 30k, cash 0 -> resultingBalance = -20k -> NO warning!
    const covered = allocateCash(0, 30_000, -50_000)
    expect(covered.resultingBalance).toBe(-20_000)
    expect(getZeroCashDebtWarningAmount(0, covered.resultingBalance)).toBeNull()

    // Agent has -10k credit, today due 30k, cash 0 -> resultingBalance = +20k -> warns 20k (NOT 30k!)
    const partial = allocateCash(0, 30_000, -10_000)
    expect(partial.resultingBalance).toBe(20_000)
    expect(getZeroCashDebtWarningAmount(0, partial.resultingBalance)).toBe(20_000)

    // Agent has +40k old debt, today due 30k, cash 0 -> resultingBalance = +70k -> warns 70k
    const owed = allocateCash(0, 30_000, 40_000)
    expect(getZeroCashDebtWarningAmount(0, owed.resultingBalance)).toBe(70_000)

    // Non-zero cash or null balance -> no zero-cash warning
    expect(getZeroCashDebtWarningAmount(5_000, 25_000)).toBeNull()
    expect(getZeroCashDebtWarningAmount(0, null)).toBeNull()
  })
})

describe('Pack E — U4 over-return warning in both delivery and bottle-only modes', () => {
  it('warns in delivery mode when returned drives held negative, and allows normal returns', () => {
    // Held 20, deliver 20 (available 40), return 200 -> projected -160 -> OVER!
    const over = checkOverReturn({ currentHeld: 20, deliveredQty: 20, returnedQty: 200 })
    expect(over.over).toBe(true)
    expect(over.availableBottles).toBe(40)
    expect(over.projectedHeld).toBe(-160)

    // Held 20, deliver 20, return 40 -> projected 0 -> OK
    const ok = checkOverReturn({ currentHeld: 20, deliveredQty: 20, returnedQty: 40 })
    expect(ok.over).toBe(false)
    expect(ok.projectedHeld).toBe(0)

    // Bottle-only mode: held 10, delivered 0, return 11 -> OVER
    const bo = checkOverReturn({ currentHeld: 10, deliveredQty: 0, returnedQty: 11 })
    expect(bo.over).toBe(true)
    expect(bo.projectedHeld).toBe(-1)

    // Edit mode: currentHeld 25 includes prev (+10 del, -5 ret = +5 net -> baseHeld = 20).
    // Editing to +10 del, -35 ret -> available 30, projected -5 -> OVER!
    const editOver = checkOverReturn({
      currentHeld: 25,
      deliveredQty: 10,
      returnedQty: 35,
      prevDeliveredQty: 10,
      prevReturnedQty: 5,
    })
    expect(editOver.over).toBe(true)
    expect(editOver.availableBottles).toBe(30)
    expect(editOver.projectedHeld).toBe(-5)
  })
})

describe('Pack E — U8 mode switch hygiene', () => {
  it('clears delivered + cash + cashTouched entering bottle_only, and preserves when leaving', () => {
    const intoBo = transitionEntryMode('bottle_only', {
      delivered: '20',
      cash: '60000',
      cashTouched: true,
    })
    expect(intoBo).toEqual({
      mode: 'bottle_only',
      delivered: '',
      cash: '',
      cashTouched: false,
    })

    const backToDel = transitionEntryMode('delivery', {
      delivered: '',
      cash: '',
      cashTouched: false,
    })
    expect(backToDel).toEqual({
      mode: 'delivery',
      delivered: '',
      cash: '',
      cashTouched: false,
    })
  })
})

describe('Pack E — U3 & U14 linked payments split, totals, lock reasons, month options', () => {
  it('summarizes linked payments and includes them in list totals', () => {
    const map = summarizeLinkedPayments([
      { source_entry_id: 'e1', amount: 20_000, kind: 'old_debt' },
      { source_entry_id: 'e1', amount: 5_000, kind: 'regular' },
      { source_entry_id: null, amount: 99_000, kind: 'old_debt' },
    ])
    expect(map.get('e1')).toEqual({ total: 25_000, oldDebt: 20_000, advance: 5_000 })

    const totals = computeEntriesTotals(
      [
        { id: 'e1', delivered_qty: 10, returned_qty: 8, amount_collected: 30_000 },
        { id: 'e2', delivered_qty: 0, returned_qty: 5, amount_collected: 0 },
      ],
      map,
    )
    expect(totals).toEqual({ count: 2, delivered: 10, returned: 13, totalCash: 55_000 })
  })

  it('computes exact row lock reasons (locked month > past day > other staff > editable)', () => {
    const locked = new Set(['2026-11'])
    expect(
      getEntryLockReason({
        canWrite: true,
        isOwnerManager: true,
        userId: 'u1',
        rowCreatedBy: 'u1',
        rowCreatedYmdYangon: '2026-12-07',
        rowEntryDate: '2026-11-15',
        lockedMonths: locked,
        todayYmd: '2026-12-07',
      }),
    ).toBe('လ ပိတ်ထားသည်')

    expect(
      getEntryLockReason({
        canWrite: true,
        isOwnerManager: true,
        userId: 'u1',
        rowCreatedBy: 'u1',
        rowCreatedYmdYangon: '2026-12-06',
        rowEntryDate: '2026-12-06',
        lockedMonths: locked,
        todayYmd: '2026-12-07',
      }),
    ).toBe('မနေ့က မှတ်တမ်း')

    expect(
      getEntryLockReason({
        canWrite: true,
        isOwnerManager: false,
        userId: 'staff-b',
        rowCreatedBy: 'staff-a',
        rowCreatedYmdYangon: '2026-12-07',
        rowEntryDate: '2026-12-07',
        lockedMonths: locked,
        todayYmd: '2026-12-07',
      }),
    ).toBe('အခြားသူ၏ မှတ်တမ်း')

    expect(
      getEntryLockReason({
        canWrite: true,
        isOwnerManager: false,
        userId: 'staff-a',
        rowCreatedBy: 'staff-a',
        rowCreatedYmdYangon: '2026-12-07',
        rowEntryDate: '2026-12-07',
        lockedMonths: locked,
        todayYmd: '2026-12-07',
      }),
    ).toBeNull()
  })

  it('drops the next-month slot and reaches back to 2020-01', () => {
    const opts = buildEntryMonthOptions('2026-12')
    expect(opts[0].value).toBe('2026-12')
    expect(opts.some((o) => o.value === '2027-01')).toBe(false)
    expect(opts[opts.length - 2].value).toBe('2020-01')
    expect(opts[opts.length - 1].value).toBe('all')
  })
})

describe('Pack E — U7 agent sorting, filtering, and label formatting', () => {
  const sample = [
    { id: '1', code: '10', name: 'Ten' },
    { id: '2', code: '2', name: 'Two' },
    { id: '3', code: null, name: 'No Code' },
    { id: '4', code: '01', name: 'One' },
  ]

  it('sorts numerically by code with empty codes last and formats code · name', () => {
    const sorted = sortAgentsByCode(sample)
    expect(sorted.map((a) => a.id)).toEqual(['4', '2', '1', '3'])
    expect(formatAgentOptionLabel(sorted[0])).toBe('01 · One')
    expect(formatAgentOptionLabel(sorted[3])).toBe('No Code')
  })

  it('filters by code or name case-insensitively', () => {
    expect(filterAgentsByQuery(sample, '01').map((a) => a.id)).toEqual(['4'])
    expect(filterAgentsByQuery(sample, 'two').map((a) => a.id)).toEqual(['2'])
    expect(filterAgentsByQuery(sample, '').length).toBe(4)
  })
})

describe('Pack E — U6 per-user offlineQueue & M2 client_request_id', () => {
  beforeEach(() => storage.clearAll())

  const makePayload = (agent: string, reqId?: string): EntryInsert =>
    buildEntryPayload({
      mode: 'delivery',
      entryDate: '2026-12-07',
      agentId: agent,
      deliveredQty: 5,
      returnedQty: 2,
      cashAmount: 5000,
      notes: 'offline',
      createdBy: 'staff-a',
      receivedBy: 'staff-a',
      clientRequestId: reqId,
    })

  it('isolates queues per user and never auto-flushes legacy global-key items', async () => {
    expect(queueStorageKey('staff-a')).toBe('wfms-entry-queue-staff-a')

    // Staff A enqueues an item (with auto-assigned client_request_id)
    const itemA = enqueue(makePayload('agent-1', '11111111-1111-4111-8111-111111111111'), undefined, 'staff-a')
    expect(toCreateEntryRpcArgs(itemA).p_client_request_id).toBe(
      '11111111-1111-4111-8111-111111111111',
    )

    // Pre-Pack-E legacy global key item exists on shared phone
    storage.setItem(
      LEGACY_QUEUE_KEY,
      JSON.stringify([{ id: 'leg-1', payload: makePayload('agent-leg'), queued_at: '2026-12-07T01:00:00Z' }]),
    )

    // Staff B logs in and flushes -> 0 calls made (neither Staff A nor legacy item is touched!)
    const callRpc = vi.fn(async (_args: CreateEntryRpcArgs) => ({ error: null }))
    const resB = await flushQueueWithRpc(callRpc, friendlyError, { userId: 'staff-b' })
    expect(resB).toEqual({ sent: 0, blocked: 0, pending: 0, networkStopped: false })
    expect(callRpc).not.toHaveBeenCalled()
    expect(peekAll('staff-a')).toHaveLength(1)

    // Legacy item surfaces as blocked with legacy_global_queue code
    const legacy = peekLegacyItems()
    expect(legacy).toHaveLength(1)
    expect(legacy[0].status).toBe('blocked')
    expect(legacy[0].blocked_code).toBe('legacy_global_queue')
    expect(legacy[0].is_legacy).toBe(true)

    // Adopting moves it to Staff B's queue and clears legacy key; dismissing removes it cleanly
    adoptLegacyItem('leg-1', 'staff-b')
    expect(peekLegacyItems()).toHaveLength(0)
    expect(peekAll('staff-b')).toHaveLength(1)
    expect(peekAll('staff-b')[0].payload.client_request_id).toBeTruthy()

    // Dismissing legacy key item works too
    storage.setItem(
      LEGACY_QUEUE_KEY,
      JSON.stringify([{ id: 'leg-2', payload: makePayload('agent-leg2'), queued_at: '2026-12-07T02:00:00Z' }]),
    )
    dismissLegacyItem('leg-2')
    expect(peekLegacyItems()).toHaveLength(0)
    clear('staff-a')
    clear('staff-b')
  })
})

describe('Pack E — U15 caret preservation across comma formatting', () => {
  it('preserves logical digit offset when inserting or deleting middle digits', () => {
    // User had "12,345", inserted '9' after '2' -> raw "129,345" (caret at 3) -> formatted "129,345" -> caret at 3
    expect(computeFormattedCaretPos('129,345', 3, formatMoneyInput('129,345'))).toBe(3)
    // User had "10,000", inserted '5' after '1' -> raw "150,000" (caret at 2) -> formatted "150,000" -> caret at 2
    expect(computeFormattedCaretPos('150,000', 2, formatMoneyInput('150,000'))).toBe(2)
    // User had "1,234", deleted '2' -> raw "1,34" (caret at 2) -> formatted "134" -> caret at 1
    expect(computeFormattedCaretPos('1,34', 2, formatMoneyInput('1,34'))).toBe(1)
    // Typing at end "1234" -> "1,234" -> caret at end (5)
    expect(computeFormattedCaretPos('1234', 4, formatMoneyInput('1234'))).toBe(5)
  })
})

describe('Pack E — U17 English translation coverage on Entries strings', () => {
  const MYANMAR = /[\u1000-\u109F]/

  it('translates abnormal-cash, cross-staff duplicate, and Pack E labels cleanly with zero Burmese or pcs', () => {
    const ab = checkAbnormalCash({ totalCash: 500_000, chargeToday: 100_000, createsOverpayment: true })
    const abEn = toEnglish(ab.message!)
    expect(MYANMAR.test(abEn)).toBe(false)
    expect(abEn).toContain("Today's amount due")
    expect(abEn).not.toContain('My amount due today')

    const dup = formatCrossStaffDuplicateWarning(
      { created_at: '2026-12-07T08:00:00Z', creator_display: 'Staff A' },
      'Agent 01',
      10,
      5,
    )
    const dupEn = toEnglish(dup)
    expect(MYANMAR.test(dupEn)).toBe(false)
    expect(dupEn).toContain('bottles')
    expect(dupEn).not.toMatch(/\bpcs\b/i)

    const samples = [
      'ကျသင့်ငွေ စုစုပေါင်း (ဒီနေ့ + ကြွေးဟောင်း)',
      'ဒီခရီး ကျသင့်ငွေ',
      'ဒီခရီး ကျန်ကြွေး',
      'လက်ရှိ ကိုင်ထားသော ဗူး: 10 ဗူး',
      'စပေါ် ကျန်ခွင့်: 5 ဗူး',
      'လက်ခံသူ: Mg Mg (သင် မဟုတ်ပါ)',
      'သတိ: ငွေ လုံးဝ မကောက်ရသေးပါ — 30,000 ကျပ် ကြွေးကျန် အဖြစ် ကျန်ပါမည်',
      'ပိတ်ထား · အခြားသူ၏ မှတ်တမ်း',
      'ပိတ်ထား · မနေ့က မှတ်တမ်း',
      'ပိတ်ထား · လ ပိတ်ထားသည်',
    ]
    for (const s of samples) {
      const en = toEnglish(s)
      expect(MYANMAR.test(en)).toBe(false)
      expect(en).not.toMatch(/\bpcs\b/i)
    }
  })
})
