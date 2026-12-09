// Pure helpers for Fix Pack F (Payments + Collections pages: U1–U16).
// Kept side-effect-free so every calculation, filter, grouping, and guard
// rule is covered directly by Vitest unit tests.

import { formatMMK } from './types'
import {
  filterAgentsByQuery,
  formatAgentOptionLabel,
  formatTime12hYangon,
  sortAgentsByCode,
} from './entrySafety'

export const PAYMENT_METHOD_LABELS: Record<string, string> = {
  cash: 'ငွေသား',
  kpay: 'KBZPay',
  wave: 'WavePay',
  kbzpay: 'KBZPay',
  wavepay: 'WavePay',
  bank: 'ဘဏ်',
}

export function isCashPaymentMethod(method: string | null | undefined): boolean {
  return (method ?? 'cash') === 'cash'
}

// ---------------------------------------------------------------------------
// U1 (P1): Complete money ledger builder (entries + payments + write_offs +
//          agent_damage_charges) reconciling 100% to agent_outstanding()
// ---------------------------------------------------------------------------

export interface CollectionsEntryLite {
  id: string
  agent_id: string | null
  entry_date: string
  delivered_qty: number
  returned_qty: number
  amount: number
  amount_collected: number
  created_at: string
}

export interface CollectionsPaymentLite {
  id: string
  agent_id: string | null
  agent_name: string | null
  payment_date: string
  amount: number
  method: string
  kind?: string | null
  notes: string | null
  created_by: string | null
  received_by: string | null
  source_entry_id?: string | null
  created_at: string
}

export interface CollectionsWriteOffLite {
  id: string
  agent_id: string | null
  writeoff_date: string
  amount: number
  created_at: string
}

export interface CollectionsDamageChargeLite {
  id: string
  agent_id: string | null
  charge_date: string
  item_name: string
  qty: number
  total: number
  created_at: string
}

export interface CollectionsLedgerSource {
  entries: CollectionsEntryLite[]
  payments: CollectionsPaymentLite[]
  writeOffs: CollectionsWriteOffLite[]
  damageCharges: CollectionsDamageChargeLite[]
}

export interface CollectionsLedgerLine {
  key: string
  date: string
  createdAt: string
  label: string
  detail: string
  delta: number
  bottleOnly?: boolean
}

export interface CollectionsLedgerItem {
  line: CollectionsLedgerLine
  balance: number
}

/**
 * Build chronological per-agent money ledger including damage charges (U1/P1)
 * and accurate payment kind labels (U15/P21: old_debt -> ကြွေးကောက်,
 * regular -> ပိုပေးထားငွေ). Final running balance equals agent_outstanding().
 */
export function buildCollectionsLedger(
  src: CollectionsLedgerSource,
  agentId: string,
): CollectionsLedgerItem[] {
  const raw: (CollectionsLedgerLine & { ord: number })[] = []

  for (const e of src.entries) {
    if (e.agent_id !== agentId) continue
    const bottleOnly = e.delivered_qty === 0
    raw.push({
      key: `due-${e.id}`,
      date: e.entry_date,
      createdAt: e.created_at,
      label: bottleOnly ? 'ဗူးခွံသီးသန့် ပြန်ယူ' : 'ရေပို့',
      detail: bottleOnly
        ? `ပြန်အပ် ${e.returned_qty} ဗူး`
        : `ပို့ ${e.delivered_qty} · ပြန် ${e.returned_qty}`,
      delta: Number(e.amount) || 0,
      bottleOnly,
      ord: 0,
    })
    if ((Number(e.amount_collected) || 0) > 0) {
      raw.push({
        key: `cash-${e.id}`,
        date: e.entry_date,
        createdAt: e.created_at,
        label: 'ငွေလက်ခံ',
        detail: 'ပို့ချိန် ကောက်ငွေ',
        delta: -(Number(e.amount_collected) || 0),
        ord: 1,
      })
    }
  }

  for (const p of src.payments) {
    if (p.agent_id !== agentId) continue
    const kindLabel = p.kind === 'regular' ? 'ပိုပေးထားငွေ' : 'ကြွေးကောက်'
    const methodLabel = PAYMENT_METHOD_LABELS[p.method] ?? p.method
    raw.push({
      key: `pay-${p.id}`,
      date: p.payment_date,
      createdAt: p.created_at,
      label: kindLabel,
      detail: p.source_entry_id ? `${methodLabel} · ရေပို့မှတ်တမ်းမှ` : methodLabel,
      delta: -(Number(p.amount) || 0),
      ord: 2,
    })
  }

  for (const w of src.writeOffs) {
    if (w.agent_id !== agentId) continue
    raw.push({
      key: `wo-${w.id}`,
      date: w.writeoff_date,
      createdAt: w.created_at,
      label: 'ကြွေးပယ်ဖျက်',
      detail: '',
      delta: -(Number(w.amount) || 0),
      ord: 3,
    })
  }

  for (const d of src.damageCharges) {
    if (d.agent_id !== agentId) continue
    const detail = d.item_name ? `${d.item_name} × ${d.qty}` : ''
    raw.push({
      key: `dmg-${d.id}`,
      date: d.charge_date,
      createdAt: d.created_at,
      label: 'ပျက်စီးမှု ဒဏ်ကြေး',
      detail,
      delta: Number(d.total) || 0,
      ord: 4,
    })
  }

  raw.sort(
    (a, b) =>
      a.date.localeCompare(b.date) ||
      a.createdAt.localeCompare(b.createdAt) ||
      a.ord - b.ord ||
      a.key.localeCompare(b.key),
  )

  let balance = 0
  return raw.map(({ ord: _o, ...line }) => {
    balance += line.delta
    return { line, balance }
  })
}

// ---------------------------------------------------------------------------
// U2 (P3): Cash-holder attribution (coalesce(received_by, created_by))
// ---------------------------------------------------------------------------

export function cashHolderId(row: {
  received_by: string | null
  created_by: string | null
}): string | null {
  return row.received_by ?? row.created_by ?? null
}

export function matchesCashHolder(
  row: { received_by: string | null; created_by: string | null },
  filterUserId: string,
): boolean {
  if (!filterUserId) return true
  return cashHolderId(row) === filterUserId
}

// ---------------------------------------------------------------------------
// U3 (P4) + U15 (P21): Payment split toast & balance preview text
// ---------------------------------------------------------------------------

/** Unified toast split summary: uses ပိုပေးထားငွေ (never ပုံမှန် ကောက်ငွေ). */
export function formatPaymentSplitSummary(debtPart: number, restPart: number): string {
  if (debtPart > 0 && restPart > 0) {
    return `ကြွေးဟောင်း ${formatMMK(debtPart)} + ပိုပေးထားငွေ ${formatMMK(restPart)}`
  }
  if (debtPart > 0) {
    return `ကြွေးဟောင်း ${formatMMK(debtPart)}`
  }
  return `ပိုပေးထားငွေ ${formatMMK(restPart)}`
}

/**
 * Factory-viewpoint resulting-balance sentence (U3/P4 + U15/P21):
 * - Uses ကြွေးကျန် (never agent-side ကျန်ပေးရန်).
 * - Shows "ကြွေးရှင်းပြီး" ONLY when debtPart > 0.
 */
export function formatPaymentResultSentence(input: {
  prefix: 'သိမ်းပြီးရင်' | 'လက်ကျန်'
  debtPart: number
  resultingBalance: number
}): string {
  const { prefix, debtPart, resultingBalance } = input
  if (resultingBalance > 0) {
    return `${prefix}: ကြွေးကျန် ${formatMMK(resultingBalance)} ကျန်ပါမယ်`
  }
  if (resultingBalance < 0) {
    if (debtPart > 0) {
      return `${prefix}: ကြွေးရှင်းပြီး ပိုပေးထားငွေ ${formatMMK(-resultingBalance)} ဖြစ်ပါမယ်`
    }
    return `${prefix}: ပိုပေးထားငွေ ${formatMMK(-resultingBalance)} ဖြစ်ပါမယ်`
  }
  return `${prefix}: ကြွေးဟောင်း အကုန် ရှင်းပါမယ်`
}

// ---------------------------------------------------------------------------
// U4 (P5): Agent view visit grouping (merges synthetic entry + linked payments
//          into ONE visit row with split sub-line)
// ---------------------------------------------------------------------------

export interface AgentVisitSplit {
  todayCash: number
  oldDebt: number
  advance: number
}

export interface AgentDisplayPaymentRow<T extends {
  id: string
  payment_date: string
  amount: number
  source_entry_id?: string | null
  kind?: string | null
  created_at: string
}> {
  row: T
  visitSplit: AgentVisitSplit | null
}

export function mergeAgentVisitRows<
  T extends {
    id: string
    payment_date: string
    amount: number
    source_entry_id?: string | null
    kind?: string | null
    created_at: string
  },
>(rows: readonly T[]): AgentDisplayPaymentRow<T>[] {
  const byEntryId = new Map<string, { entryRow: T | null; linked: T[] }>()
  const standalone: AgentDisplayPaymentRow<T>[] = []

  for (const r of rows) {
    if (r.source_entry_id) {
      const grp = byEntryId.get(r.source_entry_id) ?? { entryRow: null, linked: [] }
      if (r.id.startsWith('entry:')) {
        grp.entryRow = r
      } else {
        grp.linked.push(r)
      }
      byEntryId.set(r.source_entry_id, grp)
    } else {
      standalone.push({ row: r, visitSplit: null })
    }
  }

  const merged: AgentDisplayPaymentRow<T>[] = [...standalone]

  for (const [, grp] of byEntryId) {
    const todayCash = grp.entryRow ? Number(grp.entryRow.amount) || 0 : 0
    let oldDebt = 0
    let advance = 0
    for (const lp of grp.linked) {
      const amt = Number(lp.amount) || 0
      if (lp.kind === 'old_debt') oldDebt += amt
      else advance += amt
    }
    const base = grp.entryRow ?? grp.linked[0]
    if (!base) continue
    const total = todayCash + oldDebt + advance
    const hasLinked = grp.linked.length > 0
    merged.push({
      row: {
        ...base,
        amount: total,
      },
      visitSplit: hasLinked ? { todayCash, oldDebt, advance } : null,
    })
  }

  merged.sort(
    (a, b) =>
      b.row.payment_date.localeCompare(a.row.payment_date) ||
      b.row.created_at.localeCompare(a.row.created_at) ||
      b.row.id.localeCompare(a.row.id),
  )

  return merged
}

export function formatAgentVisitSplit(split: AgentVisitSplit): string {
  const parts: string[] = []
  if (split.todayCash > 0) parts.push(`ဒီနေ့ ${formatMMK(split.todayCash)}`)
  if (split.oldDebt > 0) parts.push(`ကြွေးဟောင်း ${formatMMK(split.oldDebt)}`)
  if (split.advance > 0) parts.push(`ပိုပေးထားငွေ ${formatMMK(split.advance)}`)
  return parts.join(' · ')
}

// ---------------------------------------------------------------------------
// U6 (P10, P12): Abnormal-payment guard, edit balance preview, split sibling
// ---------------------------------------------------------------------------

export const ABNORMAL_PAYMENT_THRESHOLD = 500_000
export const ABNORMAL_PAYMENT_DEBT_MULTIPLIER = 3

export type AbnormalPaymentReason = 'high_amount' | 'triple_debt'

export interface AbnormalPaymentResult {
  abnormal: boolean
  reasons: AbnormalPaymentReason[]
  message: string | null
}

/**
 * Warn on Payments create/edit when amount >= 500,000 MMK OR
 * currentDebt > 0 and amount >= 3 * currentDebt (U6/P10).
 */
export function checkAbnormalPayment(input: {
  amount: number
  currentDebt: number | null
}): AbnormalPaymentResult {
  const amt = Math.max(0, Math.trunc(input.amount || 0))
  const debt = input.currentDebt
  if (amt <= 0) return { abnormal: false, reasons: [], message: null }

  const reasons: AbnormalPaymentReason[] = []
  if (amt >= ABNORMAL_PAYMENT_THRESHOLD) reasons.push('high_amount')
  if (debt !== null && debt > 0 && amt >= ABNORMAL_PAYMENT_DEBT_MULTIPLIER * debt) {
    reasons.push('triple_debt')
  }
  if (reasons.length === 0) return { abnormal: false, reasons: [], message: null }

  const message =
    reasons.includes('triple_debt') && debt !== null && debt > 0
      ? `ပုံမှန် မဟုတ်ပါ: လက်ရှိ ကြွေးကျန် ${formatMMK(debt)} ထက် ၃ ဆကျော် (${formatMMK(amt)}) ဖြစ်နေပါတယ်`
      : `ပုံမှန် မဟုတ်ပါ: ငွေပမာဏ ${formatMMK(amt)} သည် ကြီးမားနေပါတယ် — သေချာ စစ်ဆေးပါ`

  return { abnormal: true, reasons, message }
}

/** Resulting balance when editing a payment from oldAmount to newAmount. */
export function computePaymentEditResultingBalance(
  currentBalance: number | null,
  oldAmount: number,
  newAmount: number,
): number | null {
  if (currentBalance === null) return null
  return currentBalance + oldAmount - newAmount
}

export interface PairSiblingCandidate {
  id: string
  pair_id?: string | null
  kind?: string | null
  amount: number
}

export function findPairSibling<T extends PairSiblingCandidate>(
  rows: readonly T[],
  target: T,
): T | null {
  if (!target.pair_id) return null
  return rows.find((r) => r.id !== target.id && r.pair_id === target.pair_id) ?? null
}

export function formatSiblingWarning(sibling: PairSiblingCandidate): string {
  const kindLabel = sibling.kind === 'old_debt' ? 'ကြွေးဟောင်း' : 'ပိုပေးထားငွေ'
  return `တွဲဖက်မှတ်တမ်း (${kindLabel} ${formatMMK(sibling.amount)}) ရှိပါတယ် — ဤလုပ်ဆောင်ချက်သည် ထိုတွဲဖက်မှတ်တမ်းကို ပြောင်းလဲမည် မဟုတ်ပါ`
}

// ---------------------------------------------------------------------------
// U5 / M2: Cross-staff duplicate payment warning text
// ---------------------------------------------------------------------------

export function formatCrossStaffPaymentDuplicateWarning(
  match: { created_at: string; creator_display?: string | null },
  agentLabel: string,
  amount: number,
): string {
  const when = formatTime12hYangon(match.created_at)
  const byText = match.creator_display ? ` (${match.creator_display})` : ''
  return `ထပ်နေနိုင်ပါတယ်: ${agentLabel} အတွက် ${when ? `${when} တွင် ` : ''}${formatMMK(amount)}${byText} ငွေကောက်ခံမှု မှတ်တမ်း ရှိပြီးသားပါ`
}

// ---------------------------------------------------------------------------
// U10 (P15): Payment agent picker — includes paused (နားထား), excludes closed/archived
// ---------------------------------------------------------------------------

export interface PaymentAgentCandidate {
  id: string
  code: string | null
  name: string
  active: boolean
  closed_at?: string | null
  archived_at?: string | null
}

export function filterPaymentAgents<T extends PaymentAgentCandidate>(
  agents: readonly T[],
  query = '',
): T[] {
  const eligible = agents.filter((a) => !a.closed_at && !a.archived_at)
  return filterAgentsByQuery(sortAgentsByCode(eligible), query)
}

export function formatPaymentAgentOptionLabel(agent: {
  code: string | null
  name: string
  active: boolean
}): string {
  const base = formatAgentOptionLabel(agent)
  return agent.active ? base : `${base} (နားထား)`
}

// ---------------------------------------------------------------------------
// U11 / U14: Month options (no next-month slot) & server-side date bounds
// ---------------------------------------------------------------------------

const MYANMAR_MONTH_NAMES = [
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
]

/**
 * Month filter options for PaymentsPage: "all" + current month back to 2020-01.
 * Drops the unusable next-month slot (U14/P20).
 */
export function buildPaymentMonthOptions(currentYm: string): { value: string; label: string }[] {
  const [y, m] = currentYm.split('-').map(Number)
  const out: { value: string; label: string }[] = [{ value: 'all', label: 'အားလုံး' }]
  let yy = y
  let mm = m
  while (yy > 2020 || (yy === 2020 && mm >= 1)) {
    out.push({
      value: `${yy}-${String(mm).padStart(2, '0')}`,
      label: `${MYANMAR_MONTH_NAMES[mm - 1]} ${yy}`,
    })
    mm -= 1
    if (mm === 0) {
      mm = 12
      yy -= 1
    }
  }
  return out
}

/** Exact inclusive [from, to] YYYY-MM-DD bounds for a YYYY-MM month string. */
export function monthDateBounds(ym: string): { from: string; to: string } {
  const [y, m] = ym.split('-').map(Number)
  const lastDay = new Date(Date.UTC(y, m, 0)).getUTCDate()
  return {
    from: `${y}-${String(m).padStart(2, '0')}-01`,
    to: `${y}-${String(m).padStart(2, '0')}-${String(lastDay).padStart(2, '0')}`,
  }
}

// ---------------------------------------------------------------------------
// U13 (P19): Wallet stack filtering & explicit signed balance text
// ---------------------------------------------------------------------------

export interface AgentSummaryTotals {
  sales: number
  cash: number
  payments: number
  writeOffs: number
  damageCharges: number
  outstanding: number
}

export function filterWalletAgents<T extends { id: string; code: string | null; name: string }>(
  agents: readonly T[],
  totals: ReadonlyMap<string, AgentSummaryTotals>,
  query: string,
  debtOnly: boolean,
): T[] {
  const byQuery = filterAgentsByQuery(agents, query)
  if (!debtOnly) return byQuery
  return byQuery.filter((a) => (totals.get(a.id)?.outstanding ?? 0) > 0)
}

/**
 * Explicit text-and-sign balance label for collapsed wallet strips (U13/P19)
 * so overpaid vs owed is never communicated by colour alone.
 */
export function formatSignedStripBalance(outstanding: number): string {
  if (outstanding < 0) return `+ ပိုပေး ${formatMMK(-outstanding)}`
  if (outstanding > 0) return `− ${formatMMK(outstanding)}`
  return formatMMK(0)
}

// ---------------------------------------------------------------------------
// U16 (P22): Collections grand totals, report stats, Payments totals & lock reason
// ---------------------------------------------------------------------------

export interface CollectionsGrandTotals {
  totalOwed: number
  owedCount: number
  totalOverpaid: number
  overpaidCount: number
}

export function computeCollectionsGrandTotals(
  agents: readonly { id: string }[],
  totals: ReadonlyMap<string, AgentSummaryTotals>,
): CollectionsGrandTotals {
  let totalOwed = 0
  let owedCount = 0
  let totalOverpaid = 0
  let overpaidCount = 0
  for (const a of agents) {
    const out = totals.get(a.id)?.outstanding ?? 0
    if (out > 0) {
      totalOwed += out
      owedCount += 1
    } else if (out < 0) {
      totalOverpaid += -out
      overpaidCount += 1
    }
  }
  return { totalOwed, owedCount, totalOverpaid, overpaidCount }
}

export interface CollectionsReportStats {
  count: number
  total: number
  agentCount: number
  cash: number
  digital: number
}

export function computeCollectionsReportStats(
  rows: readonly { agent_id: string | null; amount: number; method: string }[],
): CollectionsReportStats {
  let total = 0
  let cash = 0
  let digital = 0
  const agentSet = new Set<string>()
  for (const r of rows) {
    const amt = Number(r.amount) || 0
    total += amt
    if (isCashPaymentMethod(r.method)) cash += amt
    else digital += amt
    if (r.agent_id) agentSet.add(r.agent_id)
  }
  return {
    count: rows.length,
    total,
    agentCount: agentSet.size,
    cash,
    digital,
  }
}

export interface PaymentsListTotals {
  count: number
  total: number
  cash: number
  digital: number
}

export function computePaymentsListTotals(
  rows: readonly { amount: number; method: string }[],
): PaymentsListTotals {
  let total = 0
  let cash = 0
  let digital = 0
  for (const r of rows) {
    const amt = Number(r.amount) || 0
    total += amt
    if (isCashPaymentMethod(r.method)) cash += amt
    else digital += amt
  }
  return { count: rows.length, total, cash, digital }
}

/**
 * Determine why a standalone payment row is locked for a writer user (U16/P22).
 * Returns null when the row IS editable (or when the viewer is read-only).
 */
export function getPaymentLockReason(input: {
  canWrite: boolean
  isOwnerManager: boolean
  userId: string | null
  rowCreatedBy: string | null
  rowCreatedYmdYangon: string
  rowPaymentDate: string
  rowSourceEntryId: string | null
  lockedMonths: ReadonlySet<string>
  todayYmd: string
}): string | null {
  if (!input.canWrite) return null
  if (input.rowSourceEntryId) return 'ရေပို့မှတ်တမ်းမှ'
  if (input.lockedMonths.has(input.rowPaymentDate.slice(0, 7))) {
    return 'လ ပိတ်ထားသည်'
  }
  if (input.rowCreatedYmdYangon !== input.todayYmd) {
    return 'မနေ့က မှတ်တမ်း'
  }
  if (!input.isOwnerManager && input.rowCreatedBy !== input.userId) {
    return 'အခြားသူ၏ မှတ်တမ်း'
  }
  return null
}
