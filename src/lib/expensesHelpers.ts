/** Auto-booked by finalize_closeout(); never offered as a manual form choice. */
export const AUTO_EXPENSE_CATEGORY = 'ဗူးအပေါင် ဈေးကွာ'

/** Threshold (MMK) for showing a high-amount sanity cue in the confirm box. */
export const LARGE_EXPENSE_WARN_MMK = 500_000

const MONTH_NAMES = [
  'ဇန်နဝါရီ', 'ဖေဖော်ဝါရီ', 'မတ်', 'ဧပြီ', 'မေ', 'ဇွန်',
  'ဇူလိုင်', 'ဩဂုတ်', 'စက်တင်ဘာ', 'အောက်တိုဘာ', 'နိုဝင်ဘာ', 'ဒီဇင်ဘာ',
]

export interface ExpenseRecord {
  id: string
  expense_date: string
  category_id: string | null
  title: string
  amount: number
  notes: string | null
  change_reason: string | null
  source_settlement_id: string | null
  created_by: string | null
  created_at: string
}

export interface ExpenseCategory {
  id: string
  name: string
}

export interface ExpenseFilterInput {
  monthFilter: string
  categoryFilter: string
  query: string
}

export interface ExpenseBreakdownItem {
  name: string
  total: number
  pct: number
}

export interface ExpenseBreakdown {
  total: number
  items: ExpenseBreakdownItem[]
}

const ISO_DATE_RE = /^\d{4}-\d{2}-\d{2}$/

/**
 * Month filter options: "all" + every month from the 2020-01 floor through
 * the CURRENT Yangon month, newest first (no impossible next month; future
 * expense dates are rejected by guard_insert_today).
 */
export function buildExpenseMonthOptions(todayStr: string): { value: string; label: string }[] {
  const [y, m] = todayStr.split('-').map(Number)
  const out: { value: string; label: string }[] = [{ value: 'all', label: 'အားလုံး' }]
  let yy = y
  let mm = m
  while (yy > 2020 || (yy === 2020 && mm >= 1)) {
    out.push({
      value: `${yy}-${String(mm).padStart(2, '0')}`,
      label: `${MONTH_NAMES[mm - 1]} ${yy}`,
    })
    mm -= 1
    if (mm === 0) {
      mm = 12
      yy -= 1
    }
  }
  return out
}

/** Format a YYYY-MM key (or 'all') into a human-readable Burmese period label. */
export function formatExpensePeriodLabel(monthFilter: string): string {
  if (monthFilter === 'all') return 'အားလုံး'
  const [y, m] = monthFilter.split('-').map(Number)
  if (!y || !m || m < 1 || m > 12) return monthFilter
  return `${MONTH_NAMES[m - 1]} ${y}`
}

/**
 * Keep a YYYY-MM-DD date input valid even if the user taps Clear on mobile
 * native date pickers (falls back cleanly to `fallback`).
 */
export function normalizeExpenseDateInput(raw: string, fallback: string): string {
  const trimmed = (raw ?? '').trim()
  return ISO_DATE_RE.test(trimmed) ? trimmed : fallback
}

/** Normalize a month_locks `month` value ('YYYY-MM-01' or 'YYYY-MM') to 'YYYY-MM'. */
export function toYearMonth(dateOrMonth: string): string {
  return (dateOrMonth ?? '').slice(0, 7)
}

export function isExpenseMonthLocked(
  dateStr: string,
  lockedMonths: ReadonlySet<string>,
): boolean {
  if (!dateStr) return false
  return lockedMonths.has(toYearMonth(dateStr))
}

export type ExpenseMutationBlockReason = 'settlement' | 'locked' | 'past'

/** Convert an ISO timestamp to YYYY-MM-DD in Asia/Yangon. */
export function isoToYangonDate(iso: string): string {
  const d = new Date(iso)
  if (Number.isNaN(d.getTime())) return ''
  return new Intl.DateTimeFormat('en-CA', { timeZone: 'Asia/Yangon' }).format(d)
}

/**
 * Determine whether an OM user may same-day edit/delete an expense row in UI
 * (DB triggers guard_settlement_expense, guard_month_lock, guard_same_day_edit
 * remain authoritative).
 */
export function canMutateExpenseRow(
  row: Pick<ExpenseRecord, 'source_settlement_id' | 'expense_date' | 'created_at'>,
  lockedMonths: ReadonlySet<string>,
  todayStr: string,
): { allowed: boolean; reason?: ExpenseMutationBlockReason } {
  if (row.source_settlement_id) return { allowed: false, reason: 'settlement' }
  if (isExpenseMonthLocked(row.expense_date, lockedMonths)) {
    return { allowed: false, reason: 'locked' }
  }
  if (isoToYangonDate(row.created_at) !== todayStr) return { allowed: false, reason: 'past' }
  return { allowed: true }
}

/** Filter expenses by month, category, and free-text query (title/notes/category). */
export function filterExpenses<T extends ExpenseRecord>(
  rows: readonly T[],
  filter: ExpenseFilterInput,
  categoryNameById: ReadonlyMap<string, string>,
): T[] {
  const q = filter.query.trim().toLowerCase()
  return rows.filter((r) => {
    if (filter.monthFilter !== 'all' && !r.expense_date.startsWith(filter.monthFilter)) {
      return false
    }
    if (filter.categoryFilter === 'uncategorized') {
      if (r.category_id !== null) return false
    } else if (filter.categoryFilter !== 'all') {
      if (r.category_id !== filter.categoryFilter) return false
    }
    if (q) {
      const cat = (r.category_id ? categoryNameById.get(r.category_id) : '') ?? ''
      const hay = `${r.title} ${r.notes ?? ''} ${cat}`.toLowerCase()
      if (!hay.includes(q)) return false
    }
    return true
  })
}

/** Per-category breakdown computed over the currently filtered rows. */
export function summarizeExpenseBreakdown(
  rows: readonly Pick<ExpenseRecord, 'category_id' | 'amount'>[],
  categoryNameById: ReadonlyMap<string, string>,
): ExpenseBreakdown {
  const totals = new Map<string, number>()
  let grandTotal = 0
  for (const r of rows) {
    const amt = Number(r.amount) || 0
    const name = (r.category_id ? categoryNameById.get(r.category_id) : undefined) || 'အမျိုးအစား မသတ်မှတ်'
    totals.set(name, (totals.get(name) ?? 0) + amt)
    grandTotal += amt
  }
  const items: ExpenseBreakdownItem[] = [...totals.entries()]
    .map(([name, total]) => ({
      name,
      total,
      pct: grandTotal > 0 ? (total / grandTotal) * 100 : 0,
    }))
    .sort((a, b) => b.total - a.total || a.name.localeCompare(b.name))
  return { total: grandTotal, items }
}

/** Running total of expenses recorded for a specific YYYY-MM-DD date. */
export function computeDayExpenseTotal(
  rows: readonly Pick<ExpenseRecord, 'expense_date' | 'amount'>[],
  dateStr: string,
): number {
  let sum = 0
  for (const r of rows) {
    if (r.expense_date === dateStr) sum += Number(r.amount) || 0
  }
  return sum
}

/** Build CSV headers + rows for filtered Expenses export (includes creator). */
export function buildExpenseCsvData(
  rows: readonly ExpenseRecord[],
  categoryNameById: ReadonlyMap<string, string>,
  creatorNameById: ReadonlyMap<string, string>,
): { headers: string[]; rows: (string | number)[][] } {
  return {
    headers: ['ရက်စွဲ', 'အမျိုးအစား', 'အကြောင်းအရာ', 'ငွေပမာဏ', 'ထည့်သူ', 'မှတ်ချက်'],
    rows: rows.map((r) => [
      r.expense_date,
      (r.category_id ? categoryNameById.get(r.category_id) : undefined) ?? '',
      r.title,
      r.amount,
      (r.created_by ? creatorNameById.get(r.created_by) : undefined) ?? '',
      r.notes ?? '',
    ]),
  }
}

/** Generate a UUIDv4 client_request_id for idempotent create_expense() calls. */
export function newExpenseRequestId(): string {
  if (typeof crypto !== 'undefined' && typeof crypto.randomUUID === 'function') {
    return crypto.randomUUID()
  }
  // Fallback RFC4122 v4 generator for environments without crypto.randomUUID.
  return 'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'.replace(/[xy]/g, (c) => {
    const r = (Math.random() * 16) | 0
    const v = c === 'x' ? r : (r & 0x3) | 0x8
    return v.toString(16)
  })
}
