/**
 * Pure blind-count, cash/digital split, sorting, and CSV helpers for
 * HandoverPage (Package A + Home Pack D D3 + Fix Pack H).
 *
 * True blind count (H-G / H1):
 *  - Unsaved handovers keep expected & diff completely hidden even while the
 *    counter is typing digits (`revealed = isSaved`).
 *  - Expected & diff are revealed ONLY inside the save confirmation panel
 *    (when the counter taps Save) and on saved rows.
 *  - Top summary totals aggregate SAVED rows only so uncounted employees
 *    never leak expected figures ahead of their count.
 */

export type HandoverDiffStatus = 'uncounted' | 'match' | 'short' | 'over'

export interface HandoverRowState {
  /** True when the user has typed a valid non-negative count. */
  hasInput: boolean
  /** True ONLY when the row is saved on the server (H-G true blind count). */
  revealed: boolean
  /** Parsed received figure, or null when empty / invalid. */
  received: number | null
  /** received - expected when revealed and hasInput, else null. */
  diff: number | null
  status: HandoverDiffStatus
}

/** Initial text value for an employee's received input on page load. */
export function initialReceivedInput(savedReceived: number | null | undefined): string {
  return savedReceived !== null && savedReceived !== undefined ? String(savedReceived) : ''
}

/** Parse a received-cash input string; blank string returns null (not 0). */
export function parseReceivedInput(raw: string): number | null {
  const trimmed = raw.trim()
  if (trimmed === '') return null
  const n = Number(trimmed)
  if (!Number.isFinite(n) || n < 0) return null
  return n
}

/**
 * Compute true blind-count visibility and over/short status for one employee
 * card (H-G / H1): expected and diff stay hidden (`revealed = false`,
 * `diff = null`, `status = 'uncounted'`) until `isSaved === true`.
 */
export function evaluateHandoverRow(
  rawInput: string,
  expected: number,
  isSaved: boolean,
): HandoverRowState {
  const received = parseReceivedInput(rawInput)
  const hasInput = received !== null
  const revealed = isSaved
  if (!revealed || !hasInput) {
    return { hasInput, revealed, received, diff: null, status: 'uncounted' }
  }
  const diff = received - expected
  const status: HandoverDiffStatus = diff === 0 ? 'match' : diff < 0 ? 'short' : 'over'
  return { hasInput: true, revealed: true, received, diff, status }
}

/**
 * Aggregate summary across SAVED rows ONLY so uncounted/typed-but-unsaved
 * employees never leak expected cash ahead of save (H-G / H1), plus the count
 * of unhanded cash-holding employees (`unhandedCount`) for the 4th card (H-O).
 */
export function summarizeHandoverTotals(
  rows: { rawInput: string; expected: number; isSaved: boolean }[],
): {
  exp: number
  rec: number
  diff: number
  counted: number
  total: number
  unhandedCount: number
} {
  let exp = 0
  let rec = 0
  let counted = 0
  let unhandedCount = 0
  for (const r of rows) {
    if (!r.isSaved) {
      if (r.expected > 0) unhandedCount += 1
      continue
    }
    const state = evaluateHandoverRow(r.rawInput, r.expected, true)
    counted += 1
    exp += r.expected
    if (state.received !== null) rec += state.received
  }
  return { exp, rec, diff: rec - exp, counted, total: rows.length, unhandedCount }
}

/** Canonical cash-method predicate matching migration 0066 H-C. */
export function isPhysicalCashMethod(method: string | null | undefined): boolean {
  const m = (method ?? '').trim().toLowerCase()
  return m === '' || m === 'cash'
}

export interface HandoverDayEntryInput {
  created_by: string | null
  received_by: string | null
  amount_collected: number
}

export interface HandoverDayPaymentInput {
  created_by: string | null
  received_by: string | null
  amount: number
  method?: string | null
}

export interface HandoverDayCashSummary {
  /** Physical cash expected per employee: entry cash + cash-only payments. */
  expectedCash: Map<string, number>
  /** Delivery cash (daily_entries.amount_collected) per holder. */
  entryCashByEmp: Map<string, number>
  /** Physical cash debt collections (agent_payments method='cash') per holder. */
  payCashByEmp: Map<string, number>
  /** Non-cash payments (KBZPay/WavePay/Bank) per holder (informational only). */
  digitalByEmp: Map<string, number>
  /** Daily grand total of non-cash payments for bank/wallet reconciliation. */
  digitalTotal: number
}

/**
 * Aggregate a day's entries and payments into physical-cash expected vs
 * informational digital totals (H-I / H3 + H-O delivery/collection split).
 */
export function aggregateHandoverDayCash(
  entries: readonly HandoverDayEntryInput[],
  payments: readonly HandoverDayPaymentInput[],
): HandoverDayCashSummary {
  const expectedCash = new Map<string, number>()
  const entryCashByEmp = new Map<string, number>()
  const payCashByEmp = new Map<string, number>()
  const digitalByEmp = new Map<string, number>()
  let digitalTotal = 0

  for (const e of entries) {
    const holder = e.received_by ?? e.created_by
    const amt = Number(e.amount_collected) || 0
    if (!holder || amt <= 0) continue
    entryCashByEmp.set(holder, (entryCashByEmp.get(holder) ?? 0) + amt)
    expectedCash.set(holder, (expectedCash.get(holder) ?? 0) + amt)
  }

  for (const p of payments) {
    const holder = p.received_by ?? p.created_by
    const amt = Number(p.amount) || 0
    if (amt <= 0) continue
    if (isPhysicalCashMethod(p.method)) {
      if (!holder) continue
      payCashByEmp.set(holder, (payCashByEmp.get(holder) ?? 0) + amt)
      expectedCash.set(holder, (expectedCash.get(holder) ?? 0) + amt)
    } else {
      digitalTotal += amt
      if (holder) {
        digitalByEmp.set(holder, (digitalByEmp.get(holder) ?? 0) + amt)
      }
    }
  }

  return { expectedCash, entryCashByEmp, payCashByEmp, digitalByEmp, digitalTotal }
}

export interface OtherReceiver {
  id: string
  name: string
  amount: number
  kind: 'owner' | 'inactive' | 'other'
}

/**
 * Collect every receiver who has physical cash > 0 today and is NOT rendered
 * in the settleable handover cards (primarily Owner direct receipts).
 */
export function collectOtherReceivers(
  expected: ReadonlyMap<string, number>,
  employeeIds: ReadonlySet<string>,
  profiles: readonly { id: string; name: string; role: string; active: boolean }[],
): OtherReceiver[] {
  const byId = new Map(profiles.map((p) => [p.id, p]))
  const out: OtherReceiver[] = []
  for (const [id, amount] of expected.entries()) {
    if (amount <= 0 || employeeIds.has(id)) continue
    const p = byId.get(id)
    const kind: OtherReceiver['kind'] = !p
      ? 'other'
      : !p.active
        ? 'inactive'
        : p.role === 'owner'
          ? 'owner'
          : 'other'
    out.push({
      id,
      name: p?.name ?? '—',
      amount,
      kind,
    })
  }
  return out.sort((a, b) => b.amount - a.amount || a.name.localeCompare(b.name))
}

export interface HandoverEmployeeCandidate {
  id: string
  name: string
  role: string
  active: boolean
}

export interface SettleableHandoverEmployee {
  id: string
  name: string
  active: boolean
}

const HANDOVER_ROLES = new Set(['staff', 'manager', 'co_owner'])

/**
 * Choose which employees receive a handover card on HandoverPage (D3 + H-F):
 *  - ANY profile that already has a saved cash_handovers row for the date
 *    (never hidden even if the role later changed — H-F parity)
 *  - Any active staff/manager/co_owner
 *  - Any deactivated staff/manager/co_owner with physical cash > 0 on this date
 *  - Unsaved primary 'owner' and 'agent' NEVER get handover cards.
 */
export function selectHandoverEmployees(
  profiles: readonly HandoverEmployeeCandidate[],
  expected: ReadonlyMap<string, number>,
  savedIds: ReadonlySet<string>,
): SettleableHandoverEmployee[] {
  return profiles
    .filter(
      (p) =>
        savedIds.has(p.id) ||
        (HANDOVER_ROLES.has(p.role) && (p.active || (expected.get(p.id) ?? 0) > 0)),
    )
    .map((p) => ({ id: p.id, name: p.name, active: p.active }))
}

/**
 * Order handover cards for counter efficiency (H-O):
 *   0 = unhanded with physical cash > 0
 *   1 = unsaved with 0 cash
 *   2 = already saved
 * Alphabetical by name inside each bucket.
 */
export function sortHandoverEmployees(
  employees: readonly SettleableHandoverEmployee[],
  expected: ReadonlyMap<string, number>,
  savedIds: ReadonlySet<string>,
): SettleableHandoverEmployee[] {
  const rank = (e: SettleableHandoverEmployee): number => {
    if (savedIds.has(e.id)) return 2
    if ((expected.get(e.id) ?? 0) > 0) return 0
    return 1
  }
  return [...employees].sort((a, b) => {
    const ra = rank(a)
    const rb = rank(b)
    if (ra !== rb) return ra - rb
    return a.name.localeCompare(b.name)
  })
}

export interface DailyHandoverCsvInput {
  employee_id: string
  expected: number
  received: number
  received_by: string | null
  note: string | null
}

/**
 * Build rows for the `ငွေလွှဲအပ်` section of dailySummaryCsv (H-N / H11).
 */
export function buildDailyHandoverCsvRows(
  handovers: readonly DailyHandoverCsvInput[],
  names: ReadonlyMap<string, string>,
): Record<string, string | number>[] {
  return [...handovers]
    .sort((a, b) =>
      (names.get(a.employee_id) ?? a.employee_id).localeCompare(
        names.get(b.employee_id) ?? b.employee_id,
      ),
    )
    .map((h) => {
      const exp = Number(h.expected) || 0
      const rec = Number(h.received) || 0
      return {
        ဝန်ထမ်း: names.get(h.employee_id) ?? '—',
        မျှော်မှန်းငွေ: exp,
        လက်ခံရငွေ: rec,
        ကွာခြားချက်: rec - exp,
        လက်ခံသူ: h.received_by ? (names.get(h.received_by) ?? '—') : '—',
        မှတ်ချက်: h.note ?? '',
      }
    })
}
