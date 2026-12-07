// Pure form-safety helpers for Package C:
//   - E: one-tap zero-cash & auto-fill state transitions
//   - G: 15-minute duplicate entry soft-warning matcher
//   - H: abnormal-cash predicate & Burmese callout
//   - J: owner backdate banner helper (Asia/Yangon 12-hour AM/PM context)
//   - K: edit-form before -> after compact diff builder

import { formatMMK } from './types'

// ---------------------------------------------------------------------------
// E. Zero-cash button & auto-fill state
// ---------------------------------------------------------------------------

export interface CashFieldState {
  cash: string
  cashTouched: boolean
}

/**
 * One-tap "ငွေမရ (0)" transition: sets cash to "0" and locks out auto-fill
 * until the user changes agent or resets the form.
 */
export function applyZeroCash(): CashFieldState {
  return { cash: '0', cashTouched: true }
}

/**
 * Reset auto-fill state (agent switched or post-save form reset).
 */
export function resetCashAutoFill(deliveryCharge = 0): CashFieldState {
  return {
    cash: deliveryCharge > 0 ? String(deliveryCharge) : '',
    cashTouched: false,
  }
}

// ---------------------------------------------------------------------------
// G. Duplicate soft-warning matcher (15-minute window, same agent + date + qtys)
// ---------------------------------------------------------------------------

export const DUPLICATE_WINDOW_MS = 15 * 60 * 1000

export interface RecentEntryCandidate {
  id: string
  agent_id: string | null
  entry_date: string
  delivered_qty: number
  returned_qty: number
  amount_collected?: number
  created_at: string
}

/**
 * Find the most recent existing entry for the same agent and entry_date with
 * identical delivered_qty and returned_qty created within `windowMs` (15 min)
 * of `nowMs`. Matches the definition used by run_data_quality_alerts().
 */
export function findRecentDuplicateEntry(
  existing: readonly RecentEntryCandidate[],
  candidate: {
    agent_id: string
    entry_date: string
    delivered_qty: number
    returned_qty: number
  },
  nowMs: number = Date.now(),
  windowMs: number = DUPLICATE_WINDOW_MS,
): RecentEntryCandidate | null {
  if (!candidate.agent_id) return null
  let best: RecentEntryCandidate | null = null
  let bestTs = -Infinity
  for (const row of existing) {
    if (row.agent_id !== candidate.agent_id) continue
    if (row.entry_date !== candidate.entry_date) continue
    if (row.delivered_qty !== candidate.delivered_qty) continue
    if (row.returned_qty !== candidate.returned_qty) continue
    const ts = Date.parse(row.created_at)
    if (!Number.isFinite(ts)) continue
    const age = nowMs - ts
    if (age < 0 || age > windowMs) continue
    if (ts > bestTs) {
      bestTs = ts
      best = row
    }
  }
  return best
}

/** Format an ISO timestamp as 12-hour AM/PM in Asia/Yangon (e.g. "2:35 PM"). */
export function formatTime12hYangon(iso: string): string {
  const d = new Date(iso)
  if (!Number.isFinite(d.getTime())) return ''
  const parts = new Intl.DateTimeFormat('en-US', {
    timeZone: 'Asia/Yangon',
    hour: 'numeric',
    minute: '2-digit',
    hour12: true,
  }).formatToParts(d)
  const hour = parts.find((p) => p.type === 'hour')?.value ?? ''
  const minute = parts.find((p) => p.type === 'minute')?.value ?? ''
  const period = parts.find((p) => p.type === 'dayPeriod')?.value ?? ''
  return `${hour}:${minute} ${period}`.trim()
}

/** Build the plain Burmese duplicate warning message naming time & figures. */
export function formatDuplicateWarning(
  match: RecentEntryCandidate,
  agentLabel: string,
): string {
  const when = formatTime12hYangon(match.created_at)
  const qtyText =
    match.delivered_qty === 0
      ? `ဗူးခွံသီးသန့် ပြန် ${match.returned_qty} ဗူး`
      : `ပို့ ${match.delivered_qty} ဗူး · ပြန် ${match.returned_qty} ဗူး`
  const cashText =
    match.delivered_qty > 0 && typeof match.amount_collected === 'number'
      ? ` · လက်ခံငွေ ${formatMMK(match.amount_collected)}`
      : ''
  return `ထပ်နေနိုင်ပါတယ်: ${agentLabel} အတွက် ${when ? `${when} တွင် ` : ''}${qtyText}${cashText} မှတ်တမ်း ရှိပြီးသားပါ`
}

// ---------------------------------------------------------------------------
// H. Abnormal-cash callout (entries confirmation preview)
// ---------------------------------------------------------------------------

export const ABNORMAL_CASH_THRESHOLD = 500_000
export const ABNORMAL_CASH_MULTIPLIER = 3

export type AbnormalCashReason = 'high_amount' | 'overpayment' | 'triple_charge'

export interface AbnormalCashResult {
  abnormal: boolean
  reasons: AbnormalCashReason[]
  message: string | null
}

/**
 * Flag an entry's total cash as abnormal when it DIFFERS from today's charge
 * (delivered x unit_price) AND any of:
 *   - totalCash >= 500,000 MMK
 *   - totalCash creates an overpayment (after today's charge & old debt)
 *   - chargeToday > 0 and totalCash >= 3 * chargeToday
 *
 * Exact payment (totalCash === chargeToday) NEVER triggers, even for large
 * legitimate orders.
 */
export function checkAbnormalCash(input: {
  totalCash: number
  chargeToday: number
  createsOverpayment: boolean
}): AbnormalCashResult {
  const cash = Math.max(0, Math.trunc(input.totalCash || 0))
  const charge = Math.max(0, Math.trunc(input.chargeToday || 0))

  if (cash === charge) {
    return { abnormal: false, reasons: [], message: null }
  }

  const reasons: AbnormalCashReason[] = []
  if (cash >= ABNORMAL_CASH_THRESHOLD) reasons.push('high_amount')
  if (input.createsOverpayment) reasons.push('overpayment')
  if (charge > 0 && cash >= ABNORMAL_CASH_MULTIPLIER * charge) {
    reasons.push('triple_charge')
  }

  if (reasons.length === 0) {
    return { abnormal: false, reasons: [], message: null }
  }

  const message =
    cash > charge
      ? `ပုံမှန် မဟုတ်ပါ: ယနေ့ ကျသင့်ငွေ ${formatMMK(charge)} ထက် လက်ခံငွေ ${formatMMK(cash)} များနေပါတယ်`
      : `ပုံမှန် မဟုတ်ပါ: ယနေ့ ကျသင့်ငွေ ${formatMMK(charge)} နှင့် လက်ခံငွေ ${formatMMK(cash)} ကွာခြားနေပါတယ်`

  return { abnormal: true, reasons, message }
}

// ---------------------------------------------------------------------------
// J. Owner backdate banner text
// ---------------------------------------------------------------------------

export function formatBackdateBanner(
  selectedYmd: string,
  todayYmd: string,
  nowIso: string = new Date().toISOString(),
): string | null {
  if (!selectedYmd || selectedYmd === todayYmd) return null
  const now12h = formatTime12hYangon(nowIso)
  return `ရက်စွဲ ပြန်သတ်မှတ်ထားသည် — ${selectedYmd} (ယနေ့ ${todayYmd}${now12h ? `, ${now12h}` : ''})`
}

// ---------------------------------------------------------------------------
// K. Edit-form before -> after compact diff builder
// ---------------------------------------------------------------------------

export interface EditDiffLine {
  label: string
  before: string
  after: string
}

export interface EditDiffField {
  label: string
  before: string | number | null | undefined
  after: string | number | null | undefined
  format?: (value: string | number | null | undefined) => string
}

function defaultFormat(v: string | number | null | undefined): string {
  if (v === null || v === undefined || v === '') return '—'
  return String(v)
}

export function buildEditDiff(fields: readonly EditDiffField[]): EditDiffLine[] {
  const out: EditDiffLine[] = []
  for (const f of fields) {
    const bNorm = f.before ?? ''
    const aNorm = f.after ?? ''
    if (String(bNorm) === String(aNorm)) continue
    const fmt = f.format ?? defaultFormat
    out.push({
      label: f.label,
      before: fmt(f.before),
      after: fmt(f.after),
    })
  }
  return out
}

// ---------------------------------------------------------------------------
// Pack E helpers (U1, U3, U4, U7, U8, U14, M4)
// ---------------------------------------------------------------------------

/**
 * Credit-aware delivery auto-fill (U1/E1 + U8/E13):
 * - Never auto-fills in bottle-only mode or when charge <= 0 (returns 0).
 * - When agent balance is known and negative (advance credit), subtracts the
 *   available credit from today's delivery charge: max(due + min(bal, 0), 0).
 * - Otherwise (debt >= 0 or balance unknown) auto-fills to deliveryCharge.
 */
export function computeDeliveryAutoFill(
  deliveryCharge: number,
  outstandingBefore: number | null,
  mode: 'delivery' | 'bottle_only' = 'delivery',
): number {
  if (mode === 'bottle_only') return 0
  const due = Math.max(0, Math.trunc(deliveryCharge || 0))
  if (due <= 0) return 0
  if (outstandingBefore !== null && outstandingBefore < 0) {
    return Math.max(due + Math.min(outstandingBefore, 0), 0)
  }
  return due
}

/**
 * Credit-aware zero-cash red warning predicate (U1/E1):
 * Fires ONLY when cashNum === 0 AND resultingBalance is known and > 0.
 * Returns the exact resulting debt amount to display, or null when no warning
 * should render (e.g. advance credit covers today's charge, or balance unknown).
 */
export function getZeroCashDebtWarningAmount(
  cashNum: number,
  resultingBalance: number | null,
): number | null {
  if (cashNum !== 0) return null
  if (resultingBalance === null || resultingBalance <= 0) return null
  return resultingBalance
}

export interface OverReturnCheckResult {
  over: boolean
  projectedHeld: number
  availableBottles: number
}

/**
 * Non-blocking over-return check for BOTH delivery and bottle-only modes,
 * create and edit (U4/E8): warns whenever the returned quantity would drive
 * the agent's held bottles below 0.
 */
export function checkOverReturn(input: {
  currentHeld: number | null
  deliveredQty: number
  returnedQty: number
  prevDeliveredQty?: number
  prevReturnedQty?: number
}): OverReturnCheckResult {
  if (input.currentHeld === null) {
    return { over: false, projectedHeld: 0, availableBottles: 0 }
  }
  const prevNet = (input.prevDeliveredQty ?? 0) - (input.prevReturnedQty ?? 0)
  const baseHeld = input.currentHeld - prevNet
  const availableBottles = baseHeld + Math.max(0, input.deliveredQty)
  const projectedHeld = availableBottles - Math.max(0, input.returnedQty)
  return {
    over: input.returnedQty > 0 && projectedHeld < 0,
    projectedHeld,
    availableBottles,
  }
}

export interface LinkedPaymentSplit {
  total: number
  oldDebt: number
  advance: number
}

/**
 * Group linked agent_payments rows (by source_entry_id) into total visit
 * cash split parts (U3/E3).
 */
export function summarizeLinkedPayments(
  rows: readonly { source_entry_id: string | null; amount: number; kind: string }[],
): Map<string, LinkedPaymentSplit> {
  const map = new Map<string, LinkedPaymentSplit>()
  for (const r of rows) {
    if (!r.source_entry_id) continue
    const amt = Number(r.amount) || 0
    if (amt <= 0) continue
    const cur = map.get(r.source_entry_id) ?? { total: 0, oldDebt: 0, advance: 0 }
    cur.total += amt
    if (r.kind === 'old_debt') {
      cur.oldDebt += amt
    } else {
      cur.advance += amt
    }
    map.set(r.source_entry_id, cur)
  }
  return map
}

export interface EntriesListTotals {
  count: number
  delivered: number
  returned: number
  totalCash: number
}

/**
 * Compute summary totals for the currently filtered Entries list, including
 * entry-linked payments in totalCash (U3/U14).
 */
export function computeEntriesTotals(
  rows: readonly { id: string; delivered_qty: number; returned_qty: number; amount_collected: number }[],
  linkedByEntry: ReadonlyMap<string, LinkedPaymentSplit>,
): EntriesListTotals {
  let delivered = 0
  let returned = 0
  let totalCash = 0
  for (const r of rows) {
    delivered += r.delivered_qty
    returned += r.returned_qty
    totalCash += r.amount_collected + (linkedByEntry.get(r.id)?.total ?? 0)
  }
  return { count: rows.length, delivered, returned, totalCash }
}

/**
 * Determine why a row is locked for editing/deleting for a writer user
 * (U14/E27). Returns null when the row IS editable.
 */
export function getEntryLockReason(input: {
  canWrite: boolean
  isOwnerManager: boolean
  userId: string | null
  rowCreatedBy: string | null
  rowCreatedYmdYangon: string
  rowEntryDate: string
  lockedMonths: ReadonlySet<string>
  todayYmd: string
}): string | null {
  if (!input.canWrite) return null
  if (input.lockedMonths.has(input.rowEntryDate.slice(0, 7))) {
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

/** Sort agents by code (numeric-aware, empty codes last), tie-break by name (U7/E12). */
export function sortAgentsByCode<T extends { code: string | null; name: string }>(
  agents: readonly T[],
): T[] {
  return [...agents].sort((a, b) => {
    const ca = (a.code ?? '').trim()
    const cb = (b.code ?? '').trim()
    if (ca && !cb) return -1
    if (!ca && cb) return 1
    if (ca && cb) {
      const cmp = ca.localeCompare(cb, undefined, { numeric: true, sensitivity: 'base' })
      if (cmp !== 0) return cmp
    }
    return a.name.localeCompare(b.name, undefined, { sensitivity: 'base' })
  })
}

/** Filter agents by code or name substring (case-insensitive, U7/E12). */
export function filterAgentsByQuery<T extends { code: string | null; name: string }>(
  agents: readonly T[],
  query: string,
): T[] {
  const q = query.trim().toLowerCase()
  if (!q) return [...agents]
  return agents.filter((a) => {
    const code = (a.code ?? '').toLowerCase()
    const name = a.name.toLowerCase()
    return code.includes(q) || name.includes(q)
  })
}

/** Display label for agent picker options: "code · name" when code exists (U7/E12). */
export function formatAgentOptionLabel(agent: { code: string | null; name: string }): string {
  const c = (agent.code ?? '').trim()
  return c ? `${c} · ${agent.name}` : agent.name
}

/**
 * Format cross-staff duplicate warning returned by check_recent_duplicate_any()
 * (M4/E10a — names time, creator, and quantities, never amounts).
 */
export function formatCrossStaffDuplicateWarning(
  match: { created_at: string; creator_display?: string | null },
  agentLabel: string,
  deliveredQty: number,
  returnedQty: number,
): string {
  const when = formatTime12hYangon(match.created_at)
  const qtyText =
    deliveredQty === 0
      ? `ဗူးခွံသီးသန့် ပြန် ${returnedQty} ဗူး`
      : `ပို့ ${deliveredQty} ဗူး · ပြန် ${returnedQty} ဗူး`
  const byText = match.creator_display ? ` (${match.creator_display})` : ''
  return `ထပ်နေနိုင်ပါတယ်: ${agentLabel} အတွက် ${when ? `${when} တွင် ` : ''}${qtyText}${byText} မှတ်တမ်း ရှိပြီးသားပါ`
}

/**
 * Build month filter options from the current Yangon month back to 2020-01
 * (no unusable next-month slot — U14/E27).
 */
export function buildEntryMonthOptions(currentYm: string): { value: string; label: string }[] {
  const [curY, curM] = currentYm.split('-').map(Number)
  const out: { value: string; label: string }[] = []
  let y = curY
  let m = curM
  while (y > 2020 || (y === 2020 && m >= 1)) {
    const ym = `${y}-${String(m).padStart(2, '0')}`
    out.push({ value: ym, label: ym })
    m -= 1
    if (m === 0) {
      m = 12
      y -= 1
    }
  }
  out.push({ value: 'all', label: 'အားလုံး (၂၀၂၀ မှ ယနေ့)' })
  return out
}

