import { beforeEach, describe, expect, it, vi } from 'vitest'
import {
  buildCollectionsLedger,
  buildPaymentMonthOptions,
  cashHolderId,
  checkAbnormalPayment,
  computeCollectionsGrandTotals,
  computeCollectionsReportStats,
  computePaymentEditResultingBalance,
  computePaymentsListTotals,
  filterPaymentAgents,
  filterWalletAgents,
  findPairSibling,
  formatAgentVisitSplit,
  formatPaymentAgentOptionLabel,
  formatPaymentResultSentence,
  formatPaymentSplitSummary,
  formatSiblingWarning,
  formatSignedStripBalance,
  getPaymentLockReason,
  matchesCashHolder,
  mergeAgentVisitRows,
  monthDateBounds,
  type AgentSummaryTotals,
} from '../../src/lib/paymentsHelpers'
import {
  dismissBlockedPayment,
  enqueuePayment,
  flushPaymentQueueWithRpc,
  markPaymentForceRetry,
  markPaymentPending,
  paymentQueueStorageKey,
  peekAllPayments,
  toCreatePaymentRpcArgs,
  type CreatePaymentRpcArgs,
} from '../../src/lib/paymentQueue'
import { friendlyError } from '../../src/lib/friendlyError'
import { toEnglish } from '../../src/lib/i18n'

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
  clear() {
    this.m.clear()
  }
}

const storage = new FakeStorage()
Object.defineProperty(globalThis, 'localStorage', { value: storage, configurable: true })

beforeEach(() => {
  storage.clear()
})

describe('U1 (P1): buildCollectionsLedger includes damage charges and reconciles to agent_outstanding', () => {
  it('reconciles entries, payments, write-offs, and damage charges exactly', () => {
    const ledger = buildCollectionsLedger(
      {
        entries: [
          {
            id: 'e1',
            agent_id: 'a1',
            entry_date: '2026-12-01',
            delivered_qty: 10,
            returned_qty: 5,
            amount: 10000,
            amount_collected: 4000,
            created_at: '2026-12-01T03:00:00Z',
          },
          {
            id: 'e2',
            agent_id: 'a1',
            entry_date: '2026-12-02',
            delivered_qty: 0,
            returned_qty: 3,
            amount: 0,
            amount_collected: 0,
            created_at: '2026-12-02T03:00:00Z',
          },
        ],
        payments: [
          {
            id: 'p1',
            agent_id: 'a1',
            agent_name: 'Agent 1',
            payment_date: '2026-12-03',
            amount: 5000,
            method: 'cash',
            kind: 'old_debt',
            notes: null,
            created_by: 'u1',
            received_by: 'u1',
            source_entry_id: null,
            created_at: '2026-12-03T04:00:00Z',
          },
          {
            id: 'p2',
            agent_id: 'a1',
            agent_name: 'Agent 1',
            payment_date: '2026-12-03',
            amount: 2000,
            method: 'kbzpay',
            kind: 'regular',
            notes: null,
            created_by: 'u1',
            received_by: 'u1',
            source_entry_id: null,
            created_at: '2026-12-03T04:05:00Z',
          },
        ],
        writeOffs: [
          {
            id: 'w1',
            agent_id: 'a1',
            writeoff_date: '2026-12-04',
            amount: 500,
            created_at: '2026-12-04T02:00:00Z',
          },
        ],
        damageCharges: [
          {
            id: 'd1',
            agent_id: 'a1',
            charge_date: '2026-12-05',
            item_name: 'ဗူးကွဲ',
            qty: 2,
            total: 6000,
            created_at: '2026-12-05T05:00:00Z',
          },
        ],
      },
      'a1',
    )

    // Expected outstanding = (10000 - 4000) - (5000 + 2000) - 500 + 6000 = 4500
    expect(ledger.at(-1)?.balance).toBe(4500)

    const dmgRow = ledger.find((i) => i.line.key === 'dmg-d1')
    expect(dmgRow?.line.label).toBe('ပျက်စီးမှု ဒဏ်ကြေး')
    expect(dmgRow?.line.delta).toBe(6000)
    expect(dmgRow?.line.detail).toBe('ဗူးကွဲ × 2')

    // U15: payment kind labels (old_debt -> ကြွေးကောက်, regular -> ပိုပေးထားငွေ)
    expect(ledger.find((i) => i.line.key === 'pay-p1')?.line.label).toBe('ကြွေးကောက်')
    expect(ledger.find((i) => i.line.key === 'pay-p2')?.line.label).toBe('ပိုပေးထားငွေ')
  })
})

describe('U2 (P3): cash-holder attribution coalesce(received_by, created_by)', () => {
  it('attributes cash to received_by when set, else created_by', () => {
    const r1 = { created_by: 'staff-a', received_by: 'staff-b' }
    const r2 = { created_by: 'staff-a', received_by: null }
    expect(cashHolderId(r1)).toBe('staff-b')
    expect(cashHolderId(r2)).toBe('staff-a')
    expect(matchesCashHolder(r1, 'staff-b')).toBe(true)
    expect(matchesCashHolder(r1, 'staff-a')).toBe(false)
    expect(matchesCashHolder(r2, 'staff-a')).toBe(true)
    expect(matchesCashHolder(r1, '')).toBe(true)
  })
})

describe('U3 (P4) & U15 (P21): honest split & balance preview text', () => {
  it('uses unified ပိုပေးထားငွေ in toast split summary (never ပုံမှန် ကောက်ငွေ)', () => {
    expect(formatPaymentSplitSummary(10000, 5000)).toContain('ပိုပေးထားငွေ')
    expect(formatPaymentSplitSummary(0, 5000)).toBe('ပိုပေးထားငွေ 5,000 ကျပ်')
    expect(formatPaymentSplitSummary(0, 5000)).not.toContain('ပုံမှန်')
    expect(formatPaymentSplitSummary(10000, 0)).toBe('ကြွေးဟောင်း 10,000 ကျပ်')
  })

  it('shows ကြွေးရှင်းပြီး ONLY when debtPart > 0 and uses factory-side ကြွေးကျန်', () => {
    // Debt cleared + overpayment
    const cleared = formatPaymentResultSentence({
      prefix: 'လက်ကျန်',
      debtPart: 5000,
      resultingBalance: -3000,
    })
    expect(cleared).toContain('ကြွေးရှင်းပြီး')
    expect(cleared).toContain('ပိုပေးထားငွေ 3,000 ကျပ်')

    // Zero debt before -> pure overpayment MUST NOT say ကြွေးရှင်းပြီး
    const pureAdvance = formatPaymentResultSentence({
      prefix: 'လက်ကျန်',
      debtPart: 0,
      resultingBalance: -8000,
    })
    expect(pureAdvance).not.toContain('ကြွေးရှင်းပြီး')
    expect(pureAdvance).toBe('လက်ကျန်: ပိုပေးထားငွေ 8,000 ကျပ် ဖြစ်ပါမယ်')

    // Remaining debt uses ကြွေးကျန် (not agent-side ကျန်ပေးရန်)
    const owed = formatPaymentResultSentence({
      prefix: 'သိမ်းပြီးရင်',
      debtPart: 4000,
      resultingBalance: 6000,
    })
    expect(owed).toContain('ကြွေးကျန်')
    expect(owed).not.toContain('ကျန်ပေးရန်')
  })
})

describe('U4 (P5): mergeAgentVisitRows groups entry + linked payments into ONE visit', () => {
  it('combines synthetic entry row and linked payments into one row with split', () => {
    const merged = mergeAgentVisitRows([
      {
        id: 'entry:e1',
        payment_date: '2026-12-09',
        amount: 3000,
        source_entry_id: 'e1',
        kind: null,
        created_at: '2026-12-09T03:00:00Z',
      },
      {
        id: 'p-old',
        payment_date: '2026-12-09',
        amount: 2000,
        source_entry_id: 'e1',
        kind: 'old_debt',
        created_at: '2026-12-09T03:00:01Z',
      },
      {
        id: 'p-adv',
        payment_date: '2026-12-09',
        amount: 1000,
        source_entry_id: 'e1',
        kind: 'regular',
        created_at: '2026-12-09T03:00:02Z',
      },
      {
        id: 'p-solo',
        payment_date: '2026-12-08',
        amount: 5000,
        source_entry_id: null,
        kind: 'old_debt',
        created_at: '2026-12-08T03:00:00Z',
      },
    ])

    expect(merged).toHaveLength(2)
    expect(merged[0].row.amount).toBe(6000)
    expect(merged[0].visitSplit).toEqual({ todayCash: 3000, oldDebt: 2000, advance: 1000 })
    expect(formatAgentVisitSplit(merged[0].visitSplit!)).toBe(
      'ဒီနေ့ 3,000 ကျပ် · ကြွေးဟောင်း 2,000 ကျပ် · ပိုပေးထားငွေ 1,000 ကျပ်',
    )
    expect(merged[1].row.id).toBe('p-solo')
    expect(merged[1].visitSplit).toBeNull()
  })
})

describe('U5 (P9): per-user offline paymentQueue with idempotent client_request_id', () => {
  it('isolates queues strictly per user and passes client_request_id on replay', async () => {
    expect(paymentQueueStorageKey('u1')).toBe('wfms-payment-queue-u1')

    const q1 = enqueuePayment(
      {
        payment_date: '2026-12-09',
        agent_id: 'a1',
        amount: 10000,
        method: 'cash',
        received_by: 'u1',
        notes: 'offline pay',
        created_by: 'u1',
        client_request_id: '11111111-1111-4111-8111-111111111111',
      },
      { agent_name: 'Agent 1' },
      'u1',
    )
    enqueuePayment(
      {
        payment_date: '2026-12-09',
        agent_id: 'a2',
        amount: 20000,
        method: 'kbzpay',
        received_by: 'u2',
        notes: null,
        created_by: 'u2',
      },
      { agent_name: 'Agent 2' },
      'u2',
    )

    expect(peekAllPayments('u1')).toHaveLength(1)
    expect(peekAllPayments('u2')).toHaveLength(1)

    const args = toCreatePaymentRpcArgs(q1)
    expect(args.p_client_request_id).toBe('11111111-1111-4111-8111-111111111111')

    const callRpc = vi.fn(async (_a: CreatePaymentRpcArgs) => ({ error: null }))
    const res = await flushPaymentQueueWithRpc(callRpc, friendlyError, { userId: 'u1' })
    expect(res).toEqual({ sent: 1, blocked: 0, pending: 0, networkStopped: false })
    expect(callRpc).toHaveBeenCalledTimes(1)
    expect(peekAllPayments('u1')).toHaveLength(0)
    // User 2's queue untouched!
    expect(peekAllPayments('u2')).toHaveLength(1)
  })

  it('blocks server rule errors and supports duplicate_suspected force retry and dismiss', async () => {
    const q = enqueuePayment(
      {
        payment_date: '2026-12-09',
        agent_id: 'a1',
        amount: 5000,
        method: 'cash',
        received_by: 'u1',
        notes: null,
        created_by: 'u1',
      },
      { agent_name: 'Agent 1' },
      'u1',
    )

    const resDup = await flushPaymentQueueWithRpc(
      async () => ({ error: null }),
      friendlyError,
      {
        userId: 'u1',
        checkDuplicate: async () => 'ထပ်နေနိုင်ပါတယ်',
      },
    )
    expect(resDup.blocked).toBe(1)
    expect(peekAllPayments('u1')[0].blocked_code).toBe('duplicate_suspected')

    markPaymentForceRetry(q.id, 'u1')
    const resForced = await flushPaymentQueueWithRpc(
      async () => ({ error: { message: 'month_locked: 2026-12 is locked' } }),
      friendlyError,
      {
        userId: 'u1',
        checkDuplicate: async () => 'ထပ်နေနိုင်ပါတယ်',
      },
    )
    expect(resForced.blocked).toBe(1)
    expect(peekAllPayments('u1')[0].blocked_reason).toContain('ပိတ်ထား')

    markPaymentPending(q.id, 'u1')
    expect(peekAllPayments('u1')[0].status).toBe('pending')

    dismissBlockedPayment(q.id, 'u1')
    expect(peekAllPayments('u1')).toHaveLength(0)
  })
})

describe('U6 (P10, P12): abnormal payment guard, edit balance, and split sibling', () => {
  it('flags amount >= 500,000 or >= 3x debt when debt > 0', () => {
    expect(checkAbnormalPayment({ amount: 500_000, currentDebt: 400_000 }).reasons).toEqual([
      'high_amount',
    ])
    expect(checkAbnormalPayment({ amount: 60_000, currentDebt: 20_000 }).reasons).toEqual([
      'triple_debt',
    ])
    expect(checkAbnormalPayment({ amount: 50_000, currentDebt: 20_000 }).abnormal).toBe(false)
    // Zero or negative debt does not trigger triple_debt
    expect(checkAbnormalPayment({ amount: 100_000, currentDebt: 0 }).abnormal).toBe(false)
    expect(checkAbnormalPayment({ amount: 100_000, currentDebt: -50_000 }).abnormal).toBe(false)
  })

  it('computes edit resulting balance and finds split-pair sibling', () => {
    // Current balance 10,000 after a 5,000 payment -> editing payment to 8,000 yields 7,000
    expect(computePaymentEditResultingBalance(10000, 5000, 8000)).toBe(7000)
    expect(computePaymentEditResultingBalance(null, 5000, 8000)).toBeNull()

    const r1 = { id: 'p1', pair_id: 'pair-1', kind: 'old_debt', amount: 12000 }
    const r2 = { id: 'p2', pair_id: 'pair-1', kind: 'regular', amount: 3000 }
    const r3 = { id: 'p3', pair_id: null, kind: 'old_debt', amount: 5000 }
    expect(findPairSibling([r1, r2, r3], r1)).toEqual(r2)
    expect(findPairSibling([r1, r2, r3], r3)).toBeNull()
    expect(formatSiblingWarning(r2)).toContain('ပိုပေးထားငွေ 3,000 ကျပ်')
    expect(formatSiblingWarning(r2)).toContain('ပြောင်းလဲမည် မဟုတ်ပါ')
  })
})

describe('U10 (P15): payment agent picker includes paused (နားထား), excludes closed/archived', () => {
  it('sorts by code, filters by query, includes paused, excludes closed/archived', () => {
    const list = [
      { id: '1', code: '10', name: 'Ten', active: true, closed_at: null, archived_at: null },
      { id: '2', code: '2', name: 'Paused Two', active: false, closed_at: null, archived_at: null },
      { id: '3', code: '3', name: 'Closed', active: false, closed_at: '2026-10-01', archived_at: null },
      { id: '4', code: '4', name: 'Archived', active: false, closed_at: null, archived_at: '2026-10-01' },
    ]
    const all = filterPaymentAgents(list)
    expect(all.map((a) => a.id)).toEqual(['2', '1'])
    expect(formatPaymentAgentOptionLabel(all[0])).toBe('2 · Paused Two (နားထား)')
    expect(formatPaymentAgentOptionLabel(all[1])).toBe('10 · Ten')
    expect(filterPaymentAgents(list, 'paused').map((a) => a.id)).toEqual(['2'])
  })
})

describe('U13 (P19), U14 (P20), U16 (P22): wallet stack, month options, totals, lock reasons', () => {
  it('formats signed collapsed-strip balance explicitly without colour alone', () => {
    expect(formatSignedStripBalance(-15000)).toBe('+ ပိုပေး 15,000 ကျပ်')
    expect(formatSignedStripBalance(25000)).toBe('− 25,000 ကျပ်')
    expect(formatSignedStripBalance(0)).toBe('0 ကျပ်')
  })

  it('filters wallet stack by query and debtOnly and computes grand totals', () => {
    const agents = [
      { id: 'a1', code: '01', name: 'Alpha' },
      { id: 'a2', code: '02', name: 'Beta' },
      { id: 'a3', code: '03', name: 'Gamma' },
    ]
    const totals = new Map<string, AgentSummaryTotals>([
      ['a1', { sales: 10000, cash: 0, payments: 0, writeOffs: 0, damageCharges: 0, outstanding: 10000 }],
      ['a2', { sales: 5000, cash: 8000, payments: 0, writeOffs: 0, damageCharges: 0, outstanding: -3000 }],
      ['a3', { sales: 0, cash: 0, payments: 0, writeOffs: 0, damageCharges: 0, outstanding: 0 }],
    ])
    expect(filterWalletAgents(agents, totals, '', true).map((a) => a.id)).toEqual(['a1'])
    expect(filterWalletAgents(agents, totals, '02', false).map((a) => a.id)).toEqual(['a2'])
    expect(computeCollectionsGrandTotals(agents, totals)).toEqual({
      totalOwed: 10000,
      owedCount: 1,
      totalOverpaid: 3000,
      overpaidCount: 1,
    })
  })

  it('builds month options without next-month slot and accurate monthDateBounds', () => {
    const opts = buildPaymentMonthOptions('2026-12')
    expect(opts[0]).toEqual({ value: 'all', label: 'အားလုံး' })
    expect(opts[1].value).toBe('2026-12')
    expect(opts.some((o) => o.value === '2027-01')).toBe(false)
    expect(opts.at(-1)?.value).toBe('2020-01')

    expect(monthDateBounds('2024-02')).toEqual({ from: '2024-02-01', to: '2024-02-29' })
    expect(monthDateBounds('2026-12')).toEqual({ from: '2026-12-01', to: '2026-12-31' })
  })

  it('computes report stats (agent count + cash/digital split), list totals, and lock reasons', () => {
    const rows = [
      { agent_id: 'a1', amount: 10000, method: 'cash' },
      { agent_id: 'a1', amount: 5000, method: 'kbzpay' },
      { agent_id: 'a2', amount: 8000, method: 'bank' },
    ]
    expect(computeCollectionsReportStats(rows)).toEqual({
      count: 3,
      total: 23000,
      agentCount: 2,
      cash: 10000,
      digital: 13000,
    })
    expect(computePaymentsListTotals(rows)).toEqual({
      count: 3,
      total: 23000,
      cash: 10000,
      digital: 13000,
    })

    expect(
      getPaymentLockReason({
        canWrite: true,
        isOwnerManager: false,
        userId: 'u1',
        rowCreatedBy: 'u2',
        rowCreatedYmdYangon: '2026-12-09',
        rowPaymentDate: '2026-12-09',
        rowSourceEntryId: null,
        lockedMonths: new Set(),
        todayYmd: '2026-12-09',
      }),
    ).toBe('အခြားသူ၏ မှတ်တမ်း')

    expect(
      getPaymentLockReason({
        canWrite: true,
        isOwnerManager: true,
        userId: 'u1',
        rowCreatedBy: 'u1',
        rowCreatedYmdYangon: '2026-12-09',
        rowPaymentDate: '2026-12-09',
        rowSourceEntryId: 'e1',
        lockedMonths: new Set(),
        todayYmd: '2026-12-09',
      }),
    ).toBe('ရေပို့မှတ်တမ်းမှ')
  })

  it('translates Pack F Burmese strings cleanly via toEnglish() with zero raw Myanmar chars', () => {
    const MY = /[\u1000-\u109F]/
    const samples = [
      'ရေပို့မှတ်တမ်းမှ',
      'ပိတ်ထား · ရေပို့မှတ်တမ်းမှ',
      'ပျက်စီးမှု ဒဏ်ကြေး',
      'ကျန်ကြွေး',
      'ရက်စွဲ မှ',
      'ရက်စွဲ အထိ',
      'ကြွေးရှိသူများသာ',
      '+ ပိုပေး 15,000 ကျပ်',
      'Agent A ထံမှ 50,000 ကျပ် ကို KBZPay ဖြင့် Ko Aung လက်ခံမှတ်တမ်းတင်ပါမည်။',
    ]
    for (const s of samples) {
      expect(MY.test(toEnglish(s))).toBe(false)
    }
  })
})
