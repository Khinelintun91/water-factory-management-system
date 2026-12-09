import { describe, expect, it } from 'vitest'
import {
  computeSettlementPreview,
  evaluateCloseoutGate,
  shouldResetCloseoutConfirm,
} from '../../src/lib/closeoutGuard'

describe('evaluateCloseoutGate (OA-5 + OA-10)', () => {
  it('allows co_owner / manager when missing === 0 and all step prerequisites hold', () => {
    expect(
      evaluateCloseoutGate({
        returnedValid: true,
        step2Done: true,
        priceNum: 1000,
        missing: 0,
        isPrimaryOwner: false,
      }),
    ).toEqual({ missingOwnerBlocked: false, canFinalize: true })
  })

  it('blocks co_owner / manager when missing > 0 (owner-only rule)', () => {
    expect(
      evaluateCloseoutGate({
        returnedValid: true,
        step2Done: true,
        priceNum: 1000,
        missing: 2,
        isPrimaryOwner: false,
      }),
    ).toEqual({ missingOwnerBlocked: true, canFinalize: false })
  })

  it('allows primary owner when missing > 0', () => {
    expect(
      evaluateCloseoutGate({
        returnedValid: true,
        step2Done: true,
        priceNum: 1000,
        missing: 2,
        isPrimaryOwner: true,
      }),
    ).toEqual({ missingOwnerBlocked: false, canFinalize: true })
  })

  it('keeps canFinalize false when returned invalid, debt uncleared, or price <= 0', () => {
    expect(
      evaluateCloseoutGate({
        returnedValid: false,
        step2Done: true,
        priceNum: 1000,
        missing: 0,
        isPrimaryOwner: true,
      }).canFinalize,
    ).toBe(false)
    expect(
      evaluateCloseoutGate({
        returnedValid: true,
        step2Done: false,
        priceNum: 1000,
        missing: 0,
        isPrimaryOwner: true,
      }).canFinalize,
    ).toBe(false)
    expect(
      evaluateCloseoutGate({
        returnedValid: true,
        step2Done: true,
        priceNum: 0,
        missing: 0,
        isPrimaryOwner: true,
      }).canFinalize,
    ).toBe(false)
  })
})

describe('shouldResetCloseoutConfirm (OA-5 two-step confirmation reset)', () => {
  it('returns false when returned and price are unchanged', () => {
    expect(
      shouldResetCloseoutConfirm({ returned: '10', price: '1000' }, { returned: '10', price: '1000' }),
    ).toBe(false)
  })

  it('returns true when returned changes', () => {
    expect(
      shouldResetCloseoutConfirm({ returned: '10', price: '1000' }, { returned: '9', price: '1000' }),
    ).toBe(true)
  })

  it('returns true when price changes', () => {
    expect(
      shouldResetCloseoutConfirm({ returned: '10', price: '1000' }, { returned: '10', price: '1200' }),
    ).toBe(true)
  })
})

describe('Fix Pack G — evaluateCloseoutGate (G3 zero-deposit + G14 fail-closed)', () => {
  it('accepts price 0 when depBottles === 0 (G3)', () => {
    expect(
      evaluateCloseoutGate({
        returnedValid: true,
        step2Done: true,
        priceNum: 0,
        missing: 0,
        isPrimaryOwner: false,
        depBottles: 0,
      }),
    ).toEqual({ missingOwnerBlocked: false, canFinalize: true })
  })

  it('still rejects price 0 when depBottles > 0 (G3)', () => {
    expect(
      evaluateCloseoutGate({
        returnedValid: true,
        step2Done: true,
        priceNum: 0,
        missing: 0,
        isPrimaryOwner: true,
        depBottles: 5,
      }).canFinalize,
    ).toBe(false)
  })

  it('fails closed when loadFailed is true (G14)', () => {
    expect(
      evaluateCloseoutGate({
        returnedValid: true,
        step2Done: true,
        priceNum: 3000,
        missing: 0,
        isPrimaryOwner: true,
        depBottles: 5,
        loadFailed: true,
      }).canFinalize,
    ).toBe(false)
  })
})

describe('Fix Pack G — computeSettlementPreview (G1 credit, G2 held<0, G3 zero-deposit)', () => {
  it('adds negative outstanding (advance credit) to netRefund and exposes creditRefund distinctly (G1)', () => {
    const p = computeSettlementPreview(10, 10, 10, 10000, 1000, -5000)
    expect(p.refund).toBe(10000)
    expect(p.creditRefund).toBe(5000)
    expect(p.netRefund).toBe(15000)
    expect(p.agentOwes).toBe(0)
  })

  it('clamps over-returned held < 0 to effectiveHeld = 0 with missing = 0 (G2)', () => {
    const p = computeSettlementPreview(-2, 0, 5, 15000, 3000, 0)
    expect(p.effectiveHeld).toBe(0)
    expect(p.missing).toBe(0)
    expect(p.refund).toBe(15000)
    expect(p.netRefund).toBe(15000)
  })

  it('handles zero-deposit agent at price 0 with and without advance credit (G3 + G1)', () => {
    const p0 = computeSettlementPreview(-2, 0, 0, 0, 0, 0)
    expect(p0.effectiveHeld).toBe(0)
    expect(p0.missing).toBe(0)
    expect(p0.refund).toBe(0)
    expect(p0.forfeiture).toBe(0)
    expect(p0.creditRefund).toBe(0)
    expect(p0.netRefund).toBe(0)
    expect(p0.agentOwes).toBe(0)

    const pCredit = computeSettlementPreview(0, 0, 0, 0, 0, -4500)
    expect(pCredit.refund).toBe(0)
    expect(pCredit.creditRefund).toBe(4500)
    expect(pCredit.netRefund).toBe(4500)
    expect(pCredit.agentOwes).toBe(0)
  })
})
