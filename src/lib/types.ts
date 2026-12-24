export type Role = 'owner' | 'co_owner' | 'manager' | 'staff' | 'agent'

export interface Profile {
  id: string
  username: string
  /** Free-text display name (Burmese welcome); login username stays Latin. */
  display_name?: string | null
  role: Role
  agent_id: string | null
  active: boolean
}

/** Person's display name when set (trimmed, non-empty), else their login username. */
export function personName(p: { display_name?: string | null; username: string }): string {
  const d = p.display_name?.trim()
  return d ? d : p.username
}

export interface Agent {
  id: string
  code: string | null
  name: string
  address: string | null
  deposit_per_bottle: number
  default_unit_price: number
  credit_limit: number
  closed_at: string | null
  closed_by: string | null
  /** Set by hard_delete_agent. The row is kept; the working list hides it. */
  archived_at: string | null
  archived_by: string | null
  active: boolean
  created_at: string
  updated_at: string
}

export interface AgentDeposit {
  id: string
  agent_id: string | null
  agent_name: string | null
  deposit_date: string
  bottles: number
  price_per_bottle: number
  amount: number
  note: string | null
  created_by: string | null
  created_at: string
  updated_at: string
}

export interface WriteOff {
  id: string
  agent_id: string | null
  agent_name: string | null
  writeoff_date: string
  amount: number
  note: string
  created_by: string | null
  created_at: string
  updated_at: string
}

/** One row of the owner's shared damage price list (migration 0042 + 0053). */
export interface DamageItem {
  id: string
  name: string
  unit_price: number
  destroys_bottle: boolean
  active: boolean
  created_by: string | null
  created_at: string
  updated_at: string
}

/**
 * A damage charge against one agent (migration 0042 + 0053). item_name,
 * unit_price, and destroys_bottle are snapshots taken from the item row at
 * charge time; total = qty × unit_price snapshot, stored. Counts into
 * agent_outstanding() and (when destroys_bottle) reduces fleet & agent_held.
 */
export interface AgentDamageCharge {
  id: string
  agent_id: string
  item_id: string
  item_name: string
  unit_price: number
  destroys_bottle: boolean
  qty: number
  total: number
  charge_date: string
  note: string | null
  created_by: string | null
  created_at: string
  updated_at: string
}

export type FleetEventKind =
  | 'opening'
  | 'purchase'
  | 'factory_loss'
  | 'agent_damage_loss'
  | 'agent_loss_waived'
  | 'closeout_missing'
  | 'count_writeoff'
  | 'count_surplus'

export interface FleetEvent {
  id: string
  seq?: number
  kind: FleetEventKind
  qty: number
  agent_id: string | null
  source_damage_charge_id: string | null
  source_count_id: string | null
  reason: string
  event_date: string
  client_request_id?: string | null
  change_reason?: string | null
  created_by: string | null
  created_at: string
}

export type BottleCountStatus =
  | 'matched'
  | 'open'
  | 'resolved_recount'
  | 'resolved_writeoff'
  | 'superseded'

export interface BottleCount {
  id: string
  counted_at: string
  filled_count: number
  empty_count: number
  expected_at_factory: number
  diff: number
  status: BottleCountStatus
  resolved_by: string | null
  resolved_at: string | null
  resolution_note: string | null
  created_by: string | null
  created_at: string
}

export interface PausedHoldingAgent {
  id: string
  name: string
  held: number
}

export interface BottleStockSummary {
  initialized: boolean
  fleet_total: number
  with_agents: number
  at_factory: number
  last_count_id: string | null
  last_count_filled: number | null
  last_count_empty: number | null
  last_count_at: string | null
  last_count_status: BottleCountStatus | null
  last_count_diff: number | null
  open_discrepancy: boolean
  open_count_id: string | null
  open_diff: number | null
  counts_stale: boolean
  since_count_delivered: number
  since_count_returned: number
  paused_holding: PausedHoldingAgent[]
}

export interface AgentSettlement {
  id: string
  agent_id: string | null
  agent_name: string | null
  settle_date: string
  held_bottles: number
  returned_bottles: number
  missing_bottles: number
  current_price: number
  deposit_original: number
  refund_amount: number
  price_diff: number
  price_diff_kind: 'none' | 'extra_pay' | 'price_drop'
  forfeiture_income: number
  credit_refund?: number
  net_refund: number
  agent_owes: number
  note: string | null
  created_by: string | null
  created_at: string
}

export const PRICE_DIFF_KIND_LABELS: Record<AgentSettlement['price_diff_kind'], string> = {
  none: 'ဈေးကွာ မရှိ',
  extra_pay: 'ဈေးတက်၍ အပိုပြန်ပေး',
  price_drop: 'ဈေးကျ၍ မူလအပေါင်အပြည့် ပြန်အမ်း',
}

export interface DailyEntry {
  id: string
  entry_date: string
  agent_id: string
  agent_name: string | null
  delivered_qty: number
  returned_qty: number
  unit_price: number
  amount: number
  amount_collected: number
  change_reason: string | null
  notes: string | null
  created_by: string | null
  /** Who physically received the cash (0041); NULL reads as created_by. */
  received_by: string | null
  created_at: string
  updated_at: string
}

export interface AgentPayment {
  id: string
  payment_date: string
  agent_id: string
  agent_name: string | null
  amount: number
  method: string
  change_reason: string | null
  notes: string | null
  created_by: string | null
  /** Who physically received the cash (0041); NULL reads as created_by. */
  received_by: string | null
  /** Entry that spawned this payment (0047): set only on the old-debt
   * payment EntriesPage creates alongside a delivery entry; deleting
   * that entry cascades to this payment. NULL = standalone payment. */
  source_entry_id: string | null
  created_at: string
  updated_at: string
}

export interface SalarySetting {
  user_id: string
  monthly_salary: number
  updated_at: string
}

export interface Advance {
  id: string
  user_id: string
  advance_date: string
  amount: number
  /** 0 = one-shot deduction; > 0 = fixed amount deducted per month. */
  installment: number
  note: string | null
  client_request_id?: string | null
  change_reason?: string | null
  created_by: string | null
  created_at: string
  updated_at: string
}

export interface Bonus {
  id: string
  user_id: string
  /** 'YYYY-MM' */
  month: string
  amount: number
  note: string | null
  client_request_id?: string | null
  change_reason?: string | null
  created_by: string | null
  created_at: string
  updated_at: string
}

export interface PayrollRun {
  id: string
  user_id: string
  /** 'YYYY-MM' */
  month: string
  base: number
  bonus: number
  deduction: number
  net: number
  created_by: string | null
  created_at: string
}

export interface AdvanceRepayment {
  id: string
  advance_id: string
  /** 'YYYY-MM' — the payroll month the repayment was deducted in. */
  month: string
  amount: number
  created_at: string
}

export interface AuditLogRow {
  id: number
  table_name: string
  row_id: string
  action: 'insert' | 'update' | 'delete'
  old_data: Record<string, unknown> | null
  new_data: Record<string, unknown> | null
  actor: string | null
  created_at: string
}

export const ROLE_LABELS: Record<Role, string> = {
  owner: 'ပိုင်ရှင်',
  co_owner: 'ပူးတွဲပိုင်ရှင်',
  manager: 'မန်နေဂျာ',
  staff: 'ဝန်ထမ်း',
  agent: 'ကိုယ်စားလှယ်',
}

export function formatMMK(n: number): string {
  return `${n.toLocaleString('en-US')} ကျပ်`
}

function yangonParts(d: Date) {
  const parts = new Intl.DateTimeFormat('en-GB', {
    timeZone: 'Asia/Yangon',
    hour: '2-digit',
    minute: '2-digit',
    day: '2-digit',
    month: '2-digit',
    year: 'numeric',
    hourCycle: 'h23',
  }).formatToParts(d)
  const get = (t: string) => parts.find((p) => p.type === t)?.value ?? ''
  return {
    hour: Number(get('hour')),
    minute: get('minute'),
    day: get('day'),
    month: get('month'),
    year: get('year'),
  }
}

/**
 * 12-hour clock with AM/PM ONLY — the user cannot read 24h format and
 * does not want Burmese daypart words either (instructions 2026-11-04).
 * "9:27 AM" / "5:27 PM", always Asia/Yangon.
 */
export function fmtTime12(iso: string | Date): string {
  const d = typeof iso === 'string' ? new Date(iso) : iso
  const p = yangonParts(d)
  const h12 = p.hour % 12 === 0 ? 12 : p.hour % 12
  return `${h12}:${p.minute} ${p.hour < 12 ? 'AM' : 'PM'}`
}

/** "4/11/2026 · 5:27 PM". */
export function fmtDateTime12(iso: string | Date): string {
  const d = typeof iso === 'string' ? new Date(iso) : iso
  const p = yangonParts(d)
  return `${Number(p.day)}/${Number(p.month)}/${p.year} · ${fmtTime12(d)}`
}

/** Today's date (YYYY-MM-DD) in Asia/Yangon. */
export function todayYangon(): string {
  return new Intl.DateTimeFormat('en-CA', { timeZone: 'Asia/Yangon' }).format(new Date())
}

/** True when an ISO timestamp falls on today's Yangon calendar day (same-day rule mirror for UI hints; the DB trigger is authoritative). */
export function isTodayYangon(iso: string): boolean {
  const d = new Intl.DateTimeFormat('en-CA', { timeZone: 'Asia/Yangon' }).format(new Date(iso))
  return d === todayYangon()
}
