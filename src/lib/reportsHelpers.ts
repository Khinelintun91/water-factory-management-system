import { toYearMonth } from './expensesHelpers'

export type QuickRangePreset = 'today' | 'this_month' | 'last_month' | 'this_year'

export type Bucket = 'd30' | 'd60' | 'd60p'

export interface AgingRow {
  bucket: Bucket
  agent: string
  date: string
  days: number
  amount: number
}

export interface AgentReport {
  id: string
  name: string
  closed: boolean
  deleted: boolean
  sales: number
  damageCharges: number
  collected: number
  writeOff: number
  receivable: number
  receivableRaw: number
  bottles: number
  deposit: number
}

export interface EmployeePerfRow {
  id: string
  bottles: number
  cash: number
  debtCash: number
  debtDigital: number
  debtCollected: number
  cashTotal: number
  total: number
}

export interface WriteOffLite {
  id: string
  agent_id: string | null
  agent_name: string | null
  writeoff_date: string
  amount: number
  note: string
  created_by: string | null
  created_at: string
}

export interface TrendRow {
  month: string
  sales: number
  damage?: number
  costs: number
  profit: number
}

export interface ReportSummaryInput {
  sales: number
  damageCharges: number
  collected: number
  collectedCash: number
  collectedDigital: number
  writeOffs: number
  expenseTotal: number
  byCategory: { name: string; total: number }[]
  payroll: number
  profit: number
  forfeitureIncome: number
  refunds: number
  depositLiability: number
  receivable: number
  receivableRaw: number
  aging: Record<Bucket, number>
  agingRows: AgingRow[]
  perAgent: AgentReport[]
}

const ISO_DATE_RE = /^\d{4}-\d{2}-\d{2}$/

/** Last day (YYYY-MM-DD) of the month containing a YYYY-MM-DD date. */
export function monthEnd(dateStr: string): string {
  const [y, m] = dateStr.split('-').map(Number)
  const last = new Date(Date.UTC(y, m, 0)).getUTCDate()
  return `${y}-${String(m).padStart(2, '0')}-${String(last).padStart(2, '0')}`
}

/** The `count` months ending at endMonth ('YYYY-MM'), ascending. */
export function monthList(endMonth: string, count: number): string[] {
  const y = Number(endMonth.slice(0, 4))
  const m = Number(endMonth.slice(5, 7))
  const out: string[] = []
  for (let i = count - 1; i >= 0; i--) {
    const d = new Date(Date.UTC(y, m - 1 - i, 1))
    out.push(`${d.getUTCFullYear()}-${String(d.getUTCMonth() + 1).padStart(2, '0')}`)
  }
  return out
}

/** Shift a YYYY-MM-DD date by `delta` days (UTC math, date-only). */
export function addDays(dateStr: string, delta: number): string {
  const d = new Date(`${dateStr}T00:00:00Z`)
  d.setUTCDate(d.getUTCDate() + delta)
  return d.toISOString().slice(0, 10)
}

/** Validate report date range inputs (non-empty YYYY-MM-DD and from <= to). */
export function validateReportRange(
  from: string,
  to: string,
): { valid: boolean; error?: string } {
  const f = (from ?? '').trim()
  const t = (to ?? '').trim()
  if (!ISO_DATE_RE.test(f) || !ISO_DATE_RE.test(t)) {
    return { valid: false, error: 'ရက်စွဲ အစနှင့် အဆုံး မှန်ကန်စွာ ရွေးပါ' }
  }
  if (f > t) {
    return { valid: false, error: 'စတင်ရက်စွဲသည် အဆုံးရက်စွဲထက် နောက်ကျ၍ မရပါ' }
  }
  return { valid: true }
}

/** One-tap date range presets anchored on Yangon today (J-G / J12). */
export function computeQuickRange(
  preset: QuickRangePreset,
  todayStr: string,
): { from: string; to: string } {
  const [y, m] = todayStr.split('-').map(Number)
  switch (preset) {
    case 'today':
      return { from: todayStr, to: todayStr }
    case 'this_month':
      return { from: `${todayStr.slice(0, 7)}-01`, to: monthEnd(todayStr) }
    case 'last_month': {
      const prev = new Date(Date.UTC(y, m - 2, 1))
      const ym = `${prev.getUTCFullYear()}-${String(prev.getUTCMonth() + 1).padStart(2, '0')}`
      const first = `${ym}-01`
      return { from: first, to: monthEnd(first) }
    }
    case 'this_year':
      return { from: `${y}-01-01`, to: `${y}-12-31` }
  }
}

/**
 * Agents eligible for a manual write-off: any open, non-archived agent
 * (includes paused agents `active = false`, who frequently hold bad debt).
 */
export function isWriteOffEligibleAgent(a: {
  closed_at?: string | null
  archived_at?: string | null
}): boolean {
  return !a.closed_at && !a.archived_at
}

/** Client-side preflight validation for creating a write-off (mirrors 0068 create_write_off). */
export function validateWriteOffInput(input: {
  agentId: string
  amount: number
  note: string
  agentDebt: number | null
  todayStr: string
  lockedMonths: ReadonlySet<string>
}): { ok: boolean; error?: string } {
  if (!input.agentId) return { ok: false, error: 'ကိုယ်စားလှယ် ရွေးပါ' }
  if (!Number.isInteger(input.amount) || input.amount <= 0) {
    return { ok: false, error: 'ပမာဏကို မှန်ကန်သော ကိန်းပြည့် ထည့်ပါ' }
  }
  if (input.note.trim().length < 2) {
    return { ok: false, error: 'ကြွေးပယ်ဖျက် အကြောင်းရင်း (အနည်းဆုံး ၂ လုံး) ရေးပါ' }
  }
  if (input.lockedMonths.has(toYearMonth(input.todayStr))) {
    return {
      ok: false,
      error: `${toYearMonth(input.todayStr)} လ ပိတ်ထားပြီးသားပါ — စာရင်း သွင်း/ပြင်/ဖျက် လို့ မရပါ`,
    }
  }
  if (input.agentDebt !== null) {
    if (input.agentDebt <= 0) {
      return { ok: false, error: 'ဤကိုယ်စားလှယ်တွင် ကြွေးကျန် မရှိပါ' }
    }
    if (input.amount > input.agentDebt) {
      return {
        ok: false,
        error: `ပယ်ဖျက်ပမာဏသည် ကိုယ်စားလှယ် လက်ရှိကြွေးကျန် (${input.agentDebt.toLocaleString('en-US')} ကျပ်) ထက် ကျော်လွန်နေပါသည်`,
      }
    }
  }
  return { ok: true }
}

/**
 * Count today's delivery trips not yet fully paid at visit time, accounting
 * for entry-linked payments (`source_entry_id`) in addition to `amount_collected` (J15).
 */
export function countUnpaidTodayTrips(
  todayEntries: readonly { id: string; amount: number; amount_collected: number }[],
  linkedPaidByEntry: ReadonlyMap<string, number>,
): number {
  let count = 0
  for (const e of todayEntries) {
    const visitPaid = (Number(e.amount_collected) || 0) + (linkedPaidByEntry.get(e.id) ?? 0)
    if ((Number(e.amount) || 0) > visitPaid) count += 1
  }
  return count
}

export interface ReportExcelSheet {
  name: string
  rows: (string | number)[][]
}

/** Build all 7 Excel sheets for the ReportsPage workbook export (J-H / J16). */
export function buildReportExcelSheets(params: {
  from: string
  to: string
  report: ReportSummaryInput
  employeePerf: readonly EmployeePerfRow[]
  rangeWriteOffs: readonly WriteOffLite[]
  displayTrend: readonly TrendRow[]
  profileNameById: ReadonlyMap<string, string>
}): ReportExcelSheet[] {
  const { from, to, report, employeePerf, rangeWriteOffs, displayTrend, profileNameById } = params

  const summaryRows: (string | number)[][] = [
    ['အကြောင်းအရာ', 'ပမာဏ (ကျပ်)'],
    ['အချိန်ကာလ', `${from} မှ ${to}`],
    ['ကျသင့်ငွေ', report.sales],
    ['ပျက်စီးကြေး', report.damageCharges],
    ['ကောက်ခံရငွေ (စုစုပေါင်း)', report.collected],
    ['ကောက်ခံရငွေ (ငွေသား)', report.collectedCash],
    ['ကောက်ခံရငွေ (ဒစ်ဂျစ်တယ်/ဘဏ်)', report.collectedDigital],
    ['ကြွေးကျန်', report.receivable],
    ['ပိုပေးထားငွေ', report.receivable - report.receivableRaw],
    ['အသုံးစရိတ်', report.expenseTotal],
    ['လစာ', report.payroll],
    ['လျော်ကြေး/စွန့်ပစ်', report.writeOffs],
    ['ဗူးမအပ်၍ ရငွေ', report.forfeitureIncome],
    ['အမြတ်', report.profit],
    ['အပေါင် စုစုပေါင်း', report.depositLiability],
    ['ပြန်အမ်းပြီး', report.refunds],
  ]

  const perAgentRows: (string | number)[][] = [
    ['အမည်', 'ကျသင့်ငွေ', 'ပျက်စီးကြေး', 'ကောက်ခံရငွေ', 'လျော်ကြေး/စွန့်ပစ်', 'ကြွေးကျန်', 'လက်ထဲ ဗူး', 'အပေါင်'],
    ...report.perAgent.map((a) => [
      a.deleted ? `${a.name} (ဖျက်ပြီး)` : a.closed ? `${a.name} (ပိတ်ပြီး)` : a.name,
      a.sales,
      a.damageCharges,
      a.collected,
      a.writeOff,
      a.receivable,
      a.bottles,
      a.deposit,
    ]),
  ]

  const catRows: (string | number)[][] = [
    ['အမျိုးအစား', 'ပမာဏ (ကျပ်)'],
    ...report.byCategory.map((c) => [c.name, c.total]),
    ['စုစုပေါင်း', report.expenseTotal],
  ]

  const empRows: (string | number)[][] = [
    ['ဝန်ထမ်း', 'ပို့ဗူး', 'ပို့ချိန် ငွေသား', 'ကြွေးကောက် (ငွေသား)', 'ကြွေးကောက် (ဒစ်ဂျစ်တယ်)', 'ငွေသား စုစုပေါင်း', 'စုစုပေါင်း'],
    ...employeePerf.map((r) => [
      profileNameById.get(r.id) ?? 'အခြား ဝန်ထမ်း',
      r.bottles,
      r.cash,
      r.debtCash,
      r.debtDigital,
      r.cashTotal,
      r.total,
    ]),
  ]

  const agingRows: (string | number)[][] = [
    ['ကိုယ်စားလှယ်', 'ရက်စွဲ', 'ရက်', 'ပမာဏ (ကျပ်)'],
    ...report.agingRows.map((r) => [r.agent, r.date, r.days, r.amount]),
  ]

  const woRows: (string | number)[][] = [
    ['ရက်စွဲ', 'ကိုယ်စားလှယ်', 'ပမာဏ (ကျပ်)', 'အကြောင်းအရင်း', 'လုပ်ဆောင်သူ'],
    ...rangeWriteOffs.map((w) => [
      w.writeoff_date,
      w.agent_name ?? '—',
      w.amount,
      w.note,
      w.created_by ? (profileNameById.get(w.created_by) ?? 'အခြား ဝန်ထမ်း') : '—',
    ]),
  ]

  const trendRows: (string | number)[][] = [
    ['လ', 'ကျသင့်ငွေ', 'ပျက်စီးကြေး', 'ကုန်ကျစရိတ်', 'အမြတ်'],
    ...displayTrend.map((t) => [t.month, t.sales, t.damage ?? 0, t.costs, t.profit]),
  ]

  return [
    { name: 'အကျဉ်းချုပ်', rows: summaryRows },
    { name: 'ကိုယ်စားလှယ်အလိုက်', rows: perAgentRows },
    { name: 'စရိတ်အမျိုးအစား', rows: catRows },
    { name: 'ဝန်ထမ်းစွမ်းဆောင်ရည်', rows: empRows },
    { name: 'ကြွေးသက်တမ်း', rows: agingRows },
    { name: 'ကြွေးပယ်ဖျက်', rows: woRows },
    { name: 'လအလိုက်', rows: trendRows },
  ]
}

/** Generate a UUIDv4 client_request_id for idempotent create_write_off() calls. */
export function newWriteOffRequestId(): string {
  if (typeof crypto !== 'undefined' && typeof crypto.randomUUID === 'function') {
    return crypto.randomUUID()
  }
  return 'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'.replace(/[xy]/g, (c) => {
    const r = (Math.random() * 16) | 0
    const v = c === 'x' ? r : (r & 0x3) | 0x8
    return v.toString(16)
  })
}
