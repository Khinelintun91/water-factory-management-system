import { describe, expect, it } from 'vitest'
import { evaluateCloseoutGate, shouldResetCloseoutConfirm } from '../../src/lib/closeoutGuard'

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
