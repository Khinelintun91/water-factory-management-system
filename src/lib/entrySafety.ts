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
