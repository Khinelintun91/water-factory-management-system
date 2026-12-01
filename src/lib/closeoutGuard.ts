/**
 * Pure closeout safety guards (OA-5 + OA-10):
 *  - Missing-bottle closeouts (`missing > 0`) are strictly primary-owner only
 *    (mirrors `finalize_closeout` in migrations 0053 & 0058).
 *  - Two-step confirmation state must reset whenever returned-bottle or price
 *    inputs change after opening the confirmation panel.
 */

export interface CloseoutGateInput {
  returnedValid: boolean
  step2Done: boolean
  priceNum: number
  missing: number
  isPrimaryOwner: boolean
}

export interface CloseoutGateState {
  missingOwnerBlocked: boolean
  canFinalize: boolean
}

export function evaluateCloseoutGate(input: CloseoutGateInput): CloseoutGateState {
  const missingOwnerBlocked = input.missing > 0 && !input.isPrimaryOwner
  const canFinalize =
    input.returnedValid && input.step2Done && input.priceNum > 0 && !missingOwnerBlocked
  return { missingOwnerBlocked, canFinalize }
}

/** Returns true when confirmation state must reset after opening the confirm card. */
export function shouldResetCloseoutConfirm(
  prev: { returned: string; price: string },
  next: { returned: string; price: string },
): boolean {
  return prev.returned !== next.returned || prev.price !== next.price
}
