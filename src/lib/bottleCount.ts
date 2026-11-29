import type { BottleCountStatus, FleetEventKind, PausedHoldingAgent } from './types'

/**
 * Pure blind-count and display helpers for the Bottle Stock system (migration 0053).
 *
 * Mirrors src/lib/handoverCount.ts: expected factory stock stays hidden until
 * both physical counts (filled and empty) are entered, preventing lazy copying.
 */

export const COUNT_STALE_DAYS = 3
export const COUNT_STALE_MS = COUNT_STALE_DAYS * 24 * 60 * 60 * 1000

export type BlindBottleStatus = 'uncounted' | 'match' | 'short' | 'over'

export interface BlindBottleEvaluation {
  filled: number | null
  empty: number | null
  countedTotal: number | null
  hasBothInputs: boolean
  revealed: boolean
  diff: number | null
  status: BlindBottleStatus
}

/** Parse a non-negative integer input; blank or invalid returns null (not 0). */
export function parseNonNegativeInt(raw: string): number | null {
  const trimmed = raw.trim()
  if (trimmed === '' || !/^\d+$/.test(trimmed)) return null
  const n = Number(trimmed)
  if (!Number.isSafeInteger(n) || n < 0) return null
  return n
}

/** Evaluate a blind physical bottle count against expected factory bottles. */
export function evaluateBlindBottleCount(
  filledRaw: string,
  emptyRaw: string,
  expectedAtFactory: number,
  isSubmitted = false,
): BlindBottleEvaluation {
  const filled = parseNonNegativeInt(filledRaw)
  const empty = parseNonNegativeInt(emptyRaw)
  const hasBothInputs = filled !== null && empty !== null
  const revealed = isSubmitted && hasBothInputs
  if (!hasBothInputs) {
    return {
      filled,
      empty,
      countedTotal: null,
      hasBothInputs: false,
      revealed: false,
      diff: null,
      status: 'uncounted',
    }
  }
  const countedTotal = filled + empty
  if (!revealed) {
    return {
      filled,
      empty,
      countedTotal,
      hasBothInputs: true,
      revealed: false,
      diff: null,
      status: 'uncounted',
    }
  }
  const diff = countedTotal - expectedAtFactory
  const status: BlindBottleStatus = diff === 0 ? 'match' : diff < 0 ? 'short' : 'over'
  return {
    filled,
    empty,
    countedTotal,
    hasBothInputs: true,
    revealed: true,
    diff,
    status,
  }
}

/** Check whether the newest bottle count is missing or older than 3 days. */
export function isBottleCountStale(lastCountAt: string | null | undefined, nowMs = Date.now()): boolean {
  if (!lastCountAt) return true
  const ts = Date.parse(lastCountAt)
  if (!Number.isFinite(ts)) return true
  return nowMs - ts > COUNT_STALE_MS
}

/** Aggregate count and total held bottles across paused (inactive, not closed) agents. */
export function summarizePausedHolding(paused: readonly PausedHoldingAgent[]): {
  agentCount: number
  totalBottles: number
} {
  let totalBottles = 0
  for (const p of paused) {
    totalBottles += Number(p.held) || 0
  }
  return { agentCount: paused.length, totalBottles }
}

/** Compute live bootstrap opening fleet preview: filled + empty + withAgents. */
export function previewOpeningFleet(
  filledRaw: string,
  emptyRaw: string,
  withAgents: number,
): number | null {
  const filled = parseNonNegativeInt(filledRaw)
  const empty = parseNonNegativeInt(emptyRaw)
  if (filled === null || empty === null) return null
  return filled + empty + withAgents
}

export const FLEET_EVENT_KIND_LABELS: Record<FleetEventKind, string> = {
  opening: 'စတင်သတ်မှတ်ချက်',
  purchase: 'ဗူးအသစ် ဝယ်ယူ',
  factory_loss: 'စက်ရုံထဲ ပျက်စီး/ပျောက်',
  agent_damage_loss: 'ကိုယ်စားလှယ် ဗူးပျက်စီး',
  agent_loss_waived: 'ကိုယ်စားလှယ် ဗူးပျက်စီး (ကင်းလွတ်)',
  closeout_missing: 'လုပ်ငန်းပိတ် ပျောက်ဗူး',
  count_writeoff: 'ရေတွက်စစ်ဆေး လျော့ဗူး',
  count_surplus: 'ရေတွက်စစ်ဆေး ပိုဗူး',
}

/** Burmese status chip label for a bottle_counts row. */
export function bottleCountStatusLabel(status: BottleCountStatus, diff: number): string {
  switch (status) {
    case 'matched':
      return 'ကိုက်ညီ'
    case 'open':
      return diff < 0 ? 'လျော့နေ (မဖြေရှင်းရသေး)' : 'ပိုနေ (မဖြေရှင်းရသေး)'
    case 'resolved_recount':
      return 'ပြန်ရေတွက် ဖြေရှင်းပြီး'
    case 'resolved_writeoff':
      return diff > 0 ? 'ပိုဗူး စာရင်းညှိပြီး' : 'လျော့ဗူး စာရင်းလျှော့ပြီး'
    case 'superseded':
      return 'အသစ်ဖြင့် အစားထိုးပြီး'
  }
}

/** Whether an Owner may delete a same-day fleet_events row from InventoryPage. */
export function canDeleteFleetEventKind(kind: FleetEventKind): boolean {
  return (
    kind === 'purchase' ||
    kind === 'factory_loss' ||
    kind === 'count_writeoff' ||
    kind === 'count_surplus'
  )
}
