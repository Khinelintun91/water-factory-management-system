import { describe, expect, it } from 'vitest'
import {
  canEditPayrollRow,
  evaluateMonthLockWarning,
  shouldResetInitStockConfirm,
  shouldResetResolveCountConfirm,
  validateOwnerOwnPinReset,
} from '../../src/lib/pack2Guards'

describe('pack2Guards (Pre-Pilot Hardening Pack 2 / 0059)', () => {
  describe('shouldResetInitStockConfirm', () => {
    it('stays open when filled and empty inputs are unchanged', () => {
      expect(
        shouldResetInitStockConfirm({ filled: '100', empty: '50' }, { filled: '100', empty: '50' }),
      ).toBe(false)
    })

    it('resets when filled or empty changes', () => {
      expect(
        shouldResetInitStockConfirm({ filled: '100', empty: '50' }, { filled: '101', empty: '50' }),
      ).toBe(true)
      expect(
        shouldResetInitStockConfirm({ filled: '100', empty: '50' }, { filled: '100', empty: '49' }),
      ).toBe(true)
    })
  })

  describe('shouldResetResolveCountConfirm', () => {
    it('stays open when reason and mode are unchanged', () => {
      expect(
        shouldResetResolveCountConfirm(
          { reason: 'broken', mode: 'writeoff' },
          { reason: 'broken', mode: 'writeoff' },
        ),
      ).toBe(false)
    })

    it('resets when reason or mode changes', () => {
      expect(
        shouldResetResolveCountConfirm(
          { reason: 'broken', mode: 'writeoff' },
          { reason: 'broken edited', mode: 'writeoff' },
        ),
      ).toBe(true)
      expect(
        shouldResetResolveCountConfirm(
          { reason: 'broken', mode: 'writeoff' },
          { reason: 'broken', mode: 'surplus' },
        ),
      ).toBe(true)
    })
  })

  describe('evaluateMonthLockWarning', () => {
    it('marks invalid formats as invalid', () => {
      expect(evaluateMonthLockWarning('', '2026-12-02')).toEqual({
        isValid: false,
        isFuture: false,
        isCurrentMonth: false,
      })
      expect(evaluateMonthLockWarning('2026-12-01', '2026-12-02').isValid).toBe(false)
    })

    it('detects past, current, and future months accurately', () => {
      expect(evaluateMonthLockWarning('2026-11', '2026-12-02')).toEqual({
        isValid: true,
        isFuture: false,
        isCurrentMonth: false,
      })
      expect(evaluateMonthLockWarning('2026-12', '2026-12-02')).toEqual({
        isValid: true,
        isFuture: false,
        isCurrentMonth: true,
      })
      expect(evaluateMonthLockWarning('2027-01', '2026-12-02')).toEqual({
        isValid: true,
        isFuture: true,
        isCurrentMonth: false,
      })
    })
  })

  describe('validateOwnerOwnPinReset', () => {
    it('accepts legacy 6-digit current PIN when upgrading to an 8-12 digit new PIN', () => {
      expect(
        validateOwnerOwnPinReset({
          currentPin: '123456',
          newPin: '12345678',
          confirmPin: '12345678',
        }),
      ).toEqual({ ok: true })
    })

    it('rejects empty current PIN', () => {
      const res = validateOwnerOwnPinReset({
        currentPin: '',
        newPin: '12345678',
        confirmPin: '12345678',
      })
      expect(res.ok).toBe(false)
      if (!res.ok) expect(res.error).toContain('လက်ရှိ PIN')
    })

    it('rejects new PIN shorter than 8 digits or longer than 12 digits or non-digits', () => {
      expect(
        validateOwnerOwnPinReset({
          currentPin: '123456',
          newPin: '1234567',
          confirmPin: '1234567',
        }).ok,
      ).toBe(false)
      expect(
        validateOwnerOwnPinReset({
          currentPin: '123456',
          newPin: '1234567890123',
          confirmPin: '1234567890123',
        }).ok,
      ).toBe(false)
      expect(
        validateOwnerOwnPinReset({
          currentPin: '123456',
          newPin: '1234abcd',
          confirmPin: '1234abcd',
        }).ok,
      ).toBe(false)
    })

    it('rejects mismatched new PIN confirmation', () => {
      const res = validateOwnerOwnPinReset({
        currentPin: '123456',
        newPin: '12345678',
        confirmPin: '87654321',
      })
      expect(res.ok).toBe(false)
      if (!res.ok) expect(res.error).toContain('မတူညီ')
    })
  })

  describe('canEditPayrollRow', () => {
    it('blocks editing own payroll row for any role', () => {
      expect(canEditPayrollRow('u1', 'u1', 'manager')).toBe(false)
      expect(canEditPayrollRow('u1', 'u1', 'staff')).toBe(false)
    })

    it('blocks owner, co_owner, and agent targets even for another viewer', () => {
      expect(canEditPayrollRow('u2', 'u1', 'owner')).toBe(false)
      expect(canEditPayrollRow('u2', 'u1', 'co_owner')).toBe(false)
      expect(canEditPayrollRow('u2', 'u1', 'agent')).toBe(false)
    })

    it('allows editing another salaried manager or staff row', () => {
      expect(canEditPayrollRow('u2', 'u1', 'manager')).toBe(true)
      expect(canEditPayrollRow('u3', 'u1', 'staff')).toBe(true)
    })

    it('blocks when viewer id is missing', () => {
      expect(canEditPayrollRow('u2', null, 'staff')).toBe(false)
      expect(canEditPayrollRow('u2', undefined, 'staff')).toBe(false)
    })
  })
})
