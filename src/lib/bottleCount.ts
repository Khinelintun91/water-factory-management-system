import type { BottleCountStatus, FleetEvent, FleetEventKind, PausedHoldingAgent } from './types'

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

/**
 * Determine whether a fleet_events row occurred BEFORE the Day-1 opening event.
 * Uses the monotonic `seq` column added in migration 0069 (falling back to
 * `created_at` comparison if `seq` is absent). Pre-opening rows are excluded
 * from `fleet_total` because Day-1 physical count already reflects them.
 */
export function isPreOpeningFleetEvent(
  ev: Pick<FleetEvent, 'kind' | 'seq' | 'created_at'>,
  opening: Pick<FleetEvent, 'seq' | 'created_at'> | null | undefined,
): boolean {
  if (!opening || ev.kind === 'opening') return false
  if (typeof ev.seq === 'number' && typeof opening.seq === 'number') {
    return ev.seq < opening.seq
  }
  const evTs = Date.parse(ev.created_at)
  const openTs = Date.parse(opening.created_at)
  if (!Number.isFinite(evTs) || !Number.isFinite(openTs)) return false
  return evTs < openTs
}

export interface FleetEventImpactPreview {
  signedQty: number
  nextFleetTotal: number
  nextAtFactory: number
  exceedsFactoryStock: boolean
}

/**
 * Preview before→after fleet & factory stock impact for a manual purchase or
 * factory_loss event (shown inside the 2-step confirmation panel).
 */
export function previewFleetEventImpact(
  kind: 'purchase' | 'factory_loss',
  qty: number,
  fleetTotal: number,
  atFactory: number,
): FleetEventImpactPreview {
  const signedQty = kind === 'factory_loss' ? -qty : qty
  return {
    signedQty,
    nextFleetTotal: fleetTotal + signedQty,
    nextAtFactory: atFactory + signedQty,
    exceedsFactoryStock: kind === 'factory_loss' && qty > atFactory,
  }
}

export type FleetEventFilter =
  | 'all'
  | 'purchase'
  | 'factory_loss'
  | 'agent_damage_loss'
  | 'count_adjust'

/** Filter fleet_events history by category pill on InventoryPage. */
export function filterFleetEvents<T extends Pick<FleetEvent, 'kind'>>(
  events: readonly T[],
  filter: FleetEventFilter,
): T[] {
  if (filter === 'all') return [...events]
  if (filter === 'purchase') return events.filter((e) => e.kind === 'purchase')
  if (filter === 'factory_loss') return events.filter((e) => e.kind === 'factory_loss')
  if (filter === 'agent_damage_loss') {
    return events.filter(
      (e) =>
        e.kind === 'agent_damage_loss' ||
        e.kind === 'agent_loss_waived' ||
        e.kind === 'closeout_missing',
    )
  }
  return events.filter(
    (e) =>
      e.kind === 'count_writeoff' ||
      e.kind === 'count_surplus' ||
      e.kind === 'opening',
  )
}

