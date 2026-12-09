import type { AgentSettlement } from './types'

/**
 * Pure closeout safety guards & settlement preview math (OA-5 + OA-10 + Fix Pack G):
 *  - G1 (A1): negative agent_outstanding (advance credit) is added to net_refund
 *    and surfaced separately as `creditRefund` (stored in agent_settlements.credit_refund).
 *  - G2 (A2): effective held is clamped to `Math.max(held, 0)` so over-returned
 *    agents (`held < 0`) close cleanly at returned = 0 / missing = 0 without deadlock.
 *  - G3 (A10a): positive price (`priceNum > 0`) is required ONLY when `depBottles > 0`;
 *    with zero deposit bottles, price 0 is valid and no missing-bottle charge logic applies.
 *  - G14 (A9): `loadFailed` forces `canFinalize = false` (fail-closed).
 *  - Missing-bottle closeouts (`missing > 0`) remain strictly primary-owner only.
 */

export interface CloseoutGateInput {
  returnedValid: boolean
  step2Done: boolean
  priceNum: number
  missing: number
  isPrimaryOwner: boolean
  /** Number of deposit bottles held; defaults to 1 (price > 0 required). */
  depBottles?: number
  /** True when any required closeout load query failed (fail-closed). */
  loadFailed?: boolean
}

export interface CloseoutGateState {
  missingOwnerBlocked: boolean
  canFinalize: boolean
}

export function evaluateCloseoutGate(input: CloseoutGateInput): CloseoutGateState {
  const missingOwnerBlocked = input.missing > 0 && !input.isPrimaryOwner
  const depBottles = input.depBottles ?? 1
  const priceOk = depBottles > 0 ? input.priceNum > 0 : input.priceNum >= 0
  const canFinalize =
    !input.loadFailed &&
    input.returnedValid &&
    input.step2Done &&
    priceOk &&
    !missingOwnerBlocked
  return { missingOwnerBlocked, canFinalize }
}

/** Returns true when confirmation state must reset after opening the confirm card. */
export function shouldResetCloseoutConfirm(
  prev: { returned: string; price: string },
  next: { returned: string; price: string },
): boolean {
  return prev.returned !== next.returned || prev.price !== next.price
}

export interface SettlementPreview {
  effectiveHeld: number
  missing: number
  avg: number
  origRet: number
  currRet: number
  refund: number
  priceDiff: number
  kind: AgentSettlement['price_diff_kind']
  forfeiture: number
  creditRefund: number
  netRefund: number
  agentOwes: number
}

/**
 * Pure mirror of `public.finalize_closeout` (migration 0065 — G1, G2, G3):
 *  - effectiveHeld = max(held, 0)
 *  - missing = max(effectiveHeld - returned, 0)
 *  - creditRefund = outstanding < 0 ? -outstanding : 0
 *  - When depBottles > 0: bottle deposit refund / price_diff / forfeiture
 *    follow the original formula, and `creditRefund` is added to `net`.
 *  - When depBottles === 0: deposit refund / price_diff / forfeiture are 0,
 *    and `net = creditRefund`.
 */
export function computeSettlementPreview(
  held: number,
  returned: number,
  depBottles: number,
  depAmount: number,
  price: number,
  outstanding = 0,
): SettlementPreview {
  const effectiveHeld = Math.max(held, 0)
  const clampedReturned = Math.max(0, Math.min(returned, effectiveHeld))
  const missing = Math.max(effectiveHeld - clampedReturned, 0)
  const creditRefund = outstanding < 0 ? -outstanding : 0

  if (depBottles <= 0) {
    return {
      effectiveHeld,
      missing,
      avg: 0,
      origRet: 0,
      currRet: 0,
      refund: 0,
      priceDiff: 0,
      kind: 'none',
      forfeiture: 0,
      creditRefund,
      netRefund: Math.max(0, Math.round(creditRefund)),
      agentOwes: 0,
    }
  }

  const avg = depAmount / depBottles
  const missingDep = Math.min(missing, depBottles)
  const returnedDep = Math.max(depBottles - missingDep, 0)
  const origRet = avg * returnedDep
  const currRet = price * returnedDep
  const refund = Math.round(Math.max(origRet, currRet))
  const priceDiff = Math.round(Math.abs(currRet - origRet))
  const kind: SettlementPreview['kind'] =
    priceDiff === 0 ? 'none' : currRet > origRet ? 'extra_pay' : 'price_drop'
  const forfeiture = missing * price
  const net = refund + avg * missingDep - forfeiture + creditRefund

  return {
    effectiveHeld,
    missing,
    avg,
    origRet,
    currRet,
    refund,
    priceDiff,
    kind,
    forfeiture,
    creditRefund,
    netRefund: Math.max(0, Math.round(net)),
    agentOwes: Math.max(0, Math.round(-net)),
  }
}
