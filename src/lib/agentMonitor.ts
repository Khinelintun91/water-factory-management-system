/**
 * Pure client helpers for Agent Monitor v1 + v1.1 Silence Alert (migrations 0056–0057).
 *
 * All heavy bottle-leak and dock-silence math runs server-side in
 * `public.agent_bottle_monitor()`. This module handles row normalization,
 * urgency sorting (URGENT silence promoted above RED -> YELLOW -> GREY -> GREEN;
 * WATCH keeps normal colour order), traffic-light labels, deposit-capacity chip,
 * silence alert banner summary, and summary counts.
 */

export type MonitorColour = 'RED' | 'YELLOW' | 'GREEN' | 'GREY'
export type SilenceLevel = 'URGENT' | 'WATCH' | 'NONE'

export interface MonitorWeek {
  date: string
  pct: number | null
  colour: MonitorColour
}

export interface PausedHolder {
  id: string
  code: string | null
  name: string
  held: number
}

export interface AgentMonitorRow {
  agent_id: string
  code: string | null
  name: string
  active: boolean
  first_entry_date: string | null
  age_days: number | null
  held: number
  dep_bottles: number
  capacity_pct: number | null
  d_28: number
  h_floor: number | null
  s_drift: number | null
  s_float: number | null
  s_quiet: number | null
  eff_pct: number | null
  colour: MonitorColour
  driver: string
  days_quiet: number | null
  last_return_date: string | null
  clean_buckets: number
  weeks: MonitorWeek[]
  paused_holding: PausedHolder[]
  total_delivered: number
  total_returned: number
  op_days_silent: number
  del_gap_28: number | null
  silence_level: SilenceLevel
  silence_text: string
}

const COLOUR_RANK: Record<MonitorColour, number> = {
  RED: 0,
  YELLOW: 1,
  GREY: 2,
  GREEN: 3,
}

export const COLOUR_LABELS: Record<MonitorColour, string> = {
  RED: 'အမြန်စစ်ဆေးရန်',
  YELLOW: 'စောင့်ကြည့်ရန်',
  GREEN: 'ပုံမှန်',
  GREY: 'စုဆောင်းနေဆဲ',
}

export function colourLabel(colour: MonitorColour): string {
  return COLOUR_LABELS[colour]
}

/**
 * Urgency sort:
 *   1. URGENT silence cards promoted to the very top (op_days_silent desc, then colour/eff)
 *   2. All other cards (including WATCH silence) keep RED (eff asc) -> YELLOW (eff asc)
 *      -> GREY -> GREEN (eff asc), with deterministic code/name tiebreak.
 */
export function sortMonitorRows(rows: readonly AgentMonitorRow[]): AgentMonitorRow[] {
  return [...rows].sort((a, b) => {
    const aUrgent = a.silence_level === 'URGENT' ? 0 : 1
    const bUrgent = b.silence_level === 'URGENT' ? 0 : 1
    if (aUrgent !== bUrgent) return aUrgent - bUrgent
    if (aUrgent === 0 && a.op_days_silent !== b.op_days_silent) {
      return b.op_days_silent - a.op_days_silent
    }

    const rDiff = COLOUR_RANK[a.colour] - COLOUR_RANK[b.colour]
    if (rDiff !== 0) return rDiff
    if (a.colour !== 'GREY') {
      const aPct = a.eff_pct ?? 101
      const bPct = b.eff_pct ?? 101
      if (aPct !== bPct) return aPct - bPct
    }
    const aCode = a.code ?? ''
    const bCode = b.code ?? ''
    if (aCode !== bCode) return aCode.localeCompare(bCode)
    return a.name.localeCompare(b.name)
  })
}

export interface SilenceAlertSummary {
  urgent: AgentMonitorRow[]
  watchCount: number
  hasAny: boolean
}

export function summarizeSilenceAlerts(rows: readonly AgentMonitorRow[]): SilenceAlertSummary {
  const urgent: AgentMonitorRow[] = []
  let watchCount = 0
  for (const r of rows) {
    if (r.silence_level === 'URGENT') urgent.push(r)
    else if (r.silence_level === 'WATCH') watchCount += 1
  }
  urgent.sort((a, b) => {
    if (a.op_days_silent !== b.op_days_silent) return b.op_days_silent - a.op_days_silent
    const aCode = a.code ?? ''
    const bCode = b.code ?? ''
    if (aCode !== bCode) return aCode.localeCompare(bCode)
    return a.name.localeCompare(b.name)
  })
  return {
    urgent,
    watchCount,
    hasAny: urgent.length > 0 || watchCount > 0,
  }
}

export interface SilenceChipInfo {
  level: 'URGENT' | 'WATCH'
  text: string
}

export function silenceChip(
  level: SilenceLevel,
  text: string,
): SilenceChipInfo | null {
  if (level === 'NONE' || !text.trim()) return null
  return { level, text }
}

export interface CapacityChipInfo {
  kind: 'full' | 'near'
  title: string
  ratioText: string
}

/**
 * Separate factual deposit-capacity chip (never part of BottleHealth%).
 * Triggered when dep_bottles > 0 and capacity_pct >= 0.90.
 */
export function capacityChip(
  held: number,
  depBottles: number,
  capacityPct: number | null,
): CapacityChipInfo | null {
  if (depBottles <= 0 || capacityPct === null || !Number.isFinite(capacityPct)) return null
  if (capacityPct < 0.9) return null
  const ratioText = `(${held.toLocaleString('en-US')}/${depBottles.toLocaleString('en-US')})`
  if (capacityPct >= 1) {
    return { kind: 'full', title: 'အပေါင်ပြည့်နေ', ratioText }
  }
  return { kind: 'near', title: 'အပေါင်နီးနေ', ratioText }
}

export interface MonitorSummaryCounts {
  red: number
  yellow: number
  green: number
  grey: number
  totalHeld: number
}

export function summarizeMonitorCounts(rows: readonly AgentMonitorRow[]): MonitorSummaryCounts {
  let red = 0
  let yellow = 0
  let green = 0
  let grey = 0
  let totalHeld = 0
  for (const r of rows) {
    if (r.colour === 'RED') red += 1
    else if (r.colour === 'YELLOW') yellow += 1
    else if (r.colour === 'GREEN') green += 1
    else grey += 1
    totalHeld += r.held
  }
  return { red, yellow, green, grey, totalHeld }
}

/** Clamped 0..100 integer percentage for GREY factual card deposit bar. */
export function depositBarPct(held: number, depBottles: number): number {
  if (depBottles <= 0 || held <= 0) return 0
  return Math.max(0, Math.min(100, Math.round((held / depBottles) * 100)))
}

function asNullableNumber(v: unknown): number | null {
  if (v === null || v === undefined || v === '') return null
  const n = Number(v)
  return Number.isFinite(n) ? n : null
}

function asInt(v: unknown): number {
  const n = Number(v)
  return Number.isFinite(n) ? Math.trunc(n) : 0
}

function asColour(v: unknown): MonitorColour {
  if (v === 'RED' || v === 'YELLOW' || v === 'GREEN' || v === 'GREY') return v
  return 'GREY'
}

function asSilenceLevel(v: unknown): SilenceLevel {
  if (v === 'URGENT' || v === 'WATCH' || v === 'NONE') return v
  return 'NONE'
}

export type MonitorFilter = 'ALL' | 'URGENT_SILENCE' | MonitorColour

export function filterMonitorRows(
  rows: readonly AgentMonitorRow[],
  filter: MonitorFilter,
  query: string,
): AgentMonitorRow[] {
  const q = query.trim().toLowerCase()
  return rows.filter((r) => {
    if (filter === 'URGENT_SILENCE') {
      if (r.silence_level !== 'URGENT') return false
    } else if (filter !== 'ALL') {
      if (r.colour !== filter) return false
    }
    if (!q) return true
    const nameMatch = r.name.toLowerCase().includes(q)
    const codeMatch = (r.code ?? '').toLowerCase().includes(q)
    return nameMatch || codeMatch
  })
}

export interface HeldTotals {
  active: number
  paused: number
  total: number
}

/**
 * Total bottles held across active + paused agents for 1:1 parity with
 * bottle_stock_summary().with_agents.
 */
export function totalHeldWithPaused(
  activeTotalHeld: number,
  paused: readonly PausedHolder[],
): HeldTotals {
  const pausedSum = paused.reduce((sum, p) => sum + p.held, 0)
  return {
    active: activeTotalHeld,
    paused: pausedSum,
    total: activeTotalHeld + pausedSum,
  }
}

/**
 * Whole calendar-day difference (todayYmd - lastDateYmd) using UTC midnight
 * arithmetic so browser timezone never shifts the count.
 */
export function daysSinceDateYmd(lastDateYmd: string | null, todayYmd: string): number | null {
  if (!lastDateYmd || !/^\d{4}-\d{2}-\d{2}$/.test(lastDateYmd)) return null
  if (!/^\d{4}-\d{2}-\d{2}$/.test(todayYmd)) return null
  const [ly, lm, ld] = lastDateYmd.split('-').map(Number)
  const [ty, tm, td] = todayYmd.split('-').map(Number)
  const lastMs = Date.UTC(ly, lm - 1, ld)
  const todayMs = Date.UTC(ty, tm - 1, td)
  const diff = Math.floor((todayMs - lastMs) / 86_400_000)
  return diff >= 0 ? diff : 0
}

export function parsePausedHolders(raw: unknown): PausedHolder[] {
  if (!Array.isArray(raw)) return []
  return raw.map((p) => {
    const pp = (p ?? {}) as Record<string, unknown>
    return {
      id: String(pp.id ?? ''),
      code: typeof pp.code === 'string' ? pp.code : null,
      name: String(pp.name ?? ''),
      held: asInt(pp.held),
    }
  })
}

export function parseMonitorRows(raw: unknown): AgentMonitorRow[] {
  if (!Array.isArray(raw)) return []
  return raw.map((item) => {
    const r = (item ?? {}) as Record<string, unknown>
    const rawWeeks = Array.isArray(r.weeks) ? r.weeks : []
    const weeks: MonitorWeek[] = rawWeeks.map((w) => {
      const ww = (w ?? {}) as Record<string, unknown>
      return {
        date: typeof ww.date === 'string' ? ww.date : '',
        pct: asNullableNumber(ww.pct),
        colour: asColour(ww.colour),
      }
    })
    const paused_holding = parsePausedHolders(r.paused_holding)
    return {
      agent_id: String(r.agent_id ?? ''),
      code: typeof r.code === 'string' ? r.code : null,
      name: String(r.name ?? ''),
      active: Boolean(r.active),
      first_entry_date: typeof r.first_entry_date === 'string' ? r.first_entry_date : null,
      age_days: asNullableNumber(r.age_days),
      held: asInt(r.held),
      dep_bottles: asInt(r.dep_bottles),
      capacity_pct: asNullableNumber(r.capacity_pct),
      d_28: asInt(r.d_28),
      h_floor: asNullableNumber(r.h_floor),
      s_drift: asNullableNumber(r.s_drift),
      s_float: asNullableNumber(r.s_float),
      s_quiet: asNullableNumber(r.s_quiet),
      eff_pct: asNullableNumber(r.eff_pct),
      colour: asColour(r.colour),
      driver: typeof r.driver === 'string' ? r.driver : '',
      days_quiet: asNullableNumber(r.days_quiet),
      last_return_date: typeof r.last_return_date === 'string' ? r.last_return_date : null,
      clean_buckets: asInt(r.clean_buckets),
      weeks,
      paused_holding,
      total_delivered: asInt(r.total_delivered),
      total_returned: asInt(r.total_returned),
      op_days_silent: asInt(r.op_days_silent),
      del_gap_28: asNullableNumber(r.del_gap_28),
      silence_level: asSilenceLevel(r.silence_level),
      silence_text: typeof r.silence_text === 'string' ? r.silence_text : '',
    }
  })
}
