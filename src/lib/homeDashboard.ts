import type { Role } from './types'

/**
 * Pure dashboard aggregation, cash-attribution, handover-status, and freshness
 * lifecycle helpers for HomePage (Home UI Pack B).
 */

export interface DayEntryInput {
  delivered_qty: number
  returned_qty: number
  amount: number
  amount_collected: number
  created_by: string | null
  received_by: string | null
}

export interface DayPaymentInput {
  amount: number
  method?: string | null
  created_by: string | null
  received_by: string | null
}

export interface DayHandoverInput {
  employee_id: string
  expected: number
  received: number
}

export interface DayTotals {
  /** Delivery trips only (delivered_qty > 0). */
  trips: number
  /** Bottle-only empty pickups (delivered_qty === 0 && returned_qty > 0). */
  bottleOnlyTrips: number
  out: number
  in: number
  sales: number
  entryCash: number
  payments: number
  /** Portion of agent_payments with method === 'cash' (or unset). */
  paymentCash: number
  /** Portion of agent_payments with non-cash method (KBZPay/WavePay/Bank). */
  paymentDigital: number
  netCash: number
}

export type EmpHandoverKind = 'none' | 'pending' | 'match' | 'short' | 'over'

export interface EmpHandoverStatus {
  kind: EmpHandoverKind
  /** Signed received - expected when a cash_handovers row exists, else null. */
  diff: number | null
  /** Short Burmese badge label (empty string when kind === 'none'). */
  label: string
}

export interface EmpSummaryRow {
  id: string
  name: string
  /** Delivery trips only (delivered_qty > 0), attributed to created_by. */
  trips: number
  /** Bottle-only empty pickups (delivered_qty === 0 && returned_qty > 0). */
  bottleOnlyTrips: number
  out: number
  in: number
  /** Delivery cash attributed to coalesce(received_by, created_by). */
  cash: number
  /** Today's unpaid delivery balance (amount - amount_collected), attributed to created_by. */
  debt: number
  /** Debt collection payments attributed to coalesce(received_by, created_by). */
  payments: number
  /** Combined cash held by this person today: cash + payments. */
  totalCash: number
  /** OM-only cash handover status for the viewed date ('none' for non-OM). */
  handover: EmpHandoverStatus
}

/**
 * Compute daily totals for the Dashboard StatCards, separating delivery trips
 * (delivered_qty > 0) from bottle-only pickups (delivered_qty === 0 && returned_qty > 0),
 * and splitting agent_payments into cash vs digital (KBZPay/WavePay/Bank).
 */
export function summarizeDayTotals(
  entries: readonly DayEntryInput[],
  payments: readonly DayPaymentInput[],
): DayTotals {
  let trips = 0
  let bottleOnlyTrips = 0
  let out = 0
  let returned = 0
  let sales = 0
  let entryCash = 0

  for (const e of entries) {
    if (e.delivered_qty > 0) trips += 1
    else if (e.returned_qty > 0) bottleOnlyTrips += 1
    out += e.delivered_qty
    returned += e.returned_qty
    sales += Number(e.amount)
    entryCash += Number(e.amount_collected)
  }

  let payTotal = 0
  let paymentCash = 0
  let paymentDigital = 0
  for (const p of payments) {
    const amt = Number(p.amount)
    payTotal += amt
    const m = (p.method ?? 'cash').trim().toLowerCase()
    if (m === '' || m === 'cash') paymentCash += amt
    else paymentDigital += amt
  }

  return {
    trips,
    bottleOnlyTrips,
    out,
    in: returned,
    sales,
    entryCash,
    payments: payTotal,
    paymentCash,
    paymentDigital,
    netCash: entryCash + payTotal,
  }
}

/**
 * Evaluate an employee's cash_handovers status for the viewed date, matching
 * HandoverPage and send_daily_digest():
 *  - Saved handover row exists: compare received vs totalCash -> ကိုက်ညီ / လို / ပို
 *  - No handover row: primary `owner` is not expected to hand cash to self ('none');
 *    any other holder with totalCash > 0 is 'pending' (မအပ်ရသေး).
 */
export function evaluateEmpHandoverStatus(
  totalCash: number,
  handover: DayHandoverInput | null | undefined,
  role?: Role | null,
): EmpHandoverStatus {
  if (handover) {
    const diff = Number(handover.received) - totalCash
    if (diff === 0) return { kind: 'match', diff: 0, label: 'ကိုက်ညီ' }
    if (diff < 0) return { kind: 'short', diff, label: 'လို' }
    return { kind: 'over', diff, label: 'ပို' }
  }
  const mustHandover = role === 'staff' || role === 'manager' || role === 'co_owner'
  if (totalCash > 0 && mustHandover) {
    return { kind: 'pending', diff: null, label: 'မအပ်ရသေး' }
  }
  return { kind: 'none', diff: null, label: '' }
}

/**
 * Build per-employee daily summary rows.
 *  - Cash (`amount_collected` on entries, `amount` on payments) is ALWAYS
 *    attributed to `coalesce(received_by, created_by)` — matching HandoverPage
 *    and `send_daily_digest()`.
 *  - Delivery counts (`trips`, `bottleOnlyTrips`, `out`, `in`, `debt`) are
 *    attributed to `created_by`.
 *  - When `includeHandover` is true (OM viewers only), attaches the employee's
 *    handover badge status from `handovers`.
 */
export function buildEmployeeSummaries(input: {
  entries: readonly DayEntryInput[]
  payments: readonly DayPaymentInput[]
  names: ReadonlyMap<string, string>
  roles?: ReadonlyMap<string, Role>
  handovers?: readonly DayHandoverInput[]
  includeHandover?: boolean
}): EmpSummaryRow[] {
  const { entries, payments, names, roles, handovers = [], includeHandover = false } = input
  const handoverByEmp = new Map<string, DayHandoverInput>(
    handovers.map((h) => [h.employee_id, h]),
  )

  const m = new Map<string, EmpSummaryRow>()
  const getOrCreate = (id: string): EmpSummaryRow => {
    const existing = m.get(id)
    if (existing) return existing
    const row: EmpSummaryRow = {
      id,
      name: id === 'unknown' ? '—' : (names.get(id) ?? 'အခြား ဝန်ထမ်း'),
      trips: 0,
      bottleOnlyTrips: 0,
      out: 0,
      in: 0,
      cash: 0,
      debt: 0,
      payments: 0,
      totalCash: 0,
      handover: { kind: 'none', diff: null, label: '' },
    }
    m.set(id, row)
    return row
  }

  for (const e of entries) {
    const creatorId = e.created_by ?? 'unknown'
    const creatorRow = getOrCreate(creatorId)
    if (e.delivered_qty > 0) creatorRow.trips += 1
    else if (e.returned_qty > 0) creatorRow.bottleOnlyTrips += 1
    creatorRow.out += e.delivered_qty
    creatorRow.in += e.returned_qty
    creatorRow.debt += Number(e.amount) - Number(e.amount_collected)

    const collected = Number(e.amount_collected)
    if (collected > 0) {
      const cashHolderId = e.received_by ?? e.created_by ?? 'unknown'
      const holderRow = getOrCreate(cashHolderId)
      holderRow.cash += collected
    }
  }

  for (const p of payments) {
    const cashHolderId = p.received_by ?? p.created_by ?? 'unknown'
    const holderRow = getOrCreate(cashHolderId)
    holderRow.payments += Number(p.amount)
  }

  // If OM saved a handover row for someone with no entries/payments left
  // (e.g. same-day deletion after handover), still surface the mismatch.
  if (includeHandover) {
    for (const h of handovers) {
      getOrCreate(h.employee_id)
    }
  }

  for (const row of m.values()) {
    row.totalCash = row.cash + row.payments
    if (includeHandover && row.id !== 'unknown') {
      row.handover = evaluateEmpHandoverStatus(
        row.totalCash,
        handoverByEmp.get(row.id),
        roles?.get(row.id) ?? null,
      )
    }
  }

  return [...m.values()].sort((a, b) => a.name.localeCompare(b.name))
}

/**
 * Whether the Dashboard 30s auto-refresh timer should fire a network load:
 * pause when the document is hidden OR when the viewed date is not today.
 */
export function shouldPollDashboard(input: {
  date: string
  today: string
  visibilityState: string
}): boolean {
  return input.visibilityState === 'visible' && input.date === input.today
}

/**
 * Resolve the viewed date when returning to the tab (visibilitychange):
 * if the user was following today and the Yangon calendar day rolled over past
 * midnight, advance to the new today; otherwise preserve the user's chosen date.
 */
export function resolveDateOnResume(input: {
  date: string
  today: string
  followingToday: boolean
}): string {
  if (input.followingToday && input.date !== input.today) {
    return input.today
  }
  return input.date
}

/**
 * D4 clear-date hygiene: clearing a native <input type="date"> emits '' —
 * fall back to `today` (and re-enable followingToday) instead of sending
 * an invalid empty date filter to PostgREST.
 */
export function normalizeDateInput(
  rawNext: string,
  today: string,
): { date: string; followingToday: boolean } {
  const trimmed = rawNext.trim()
  if (!trimmed) {
    return { date: today, followingToday: true }
  }
  return { date: trimmed, followingToday: trimmed === today }
}
