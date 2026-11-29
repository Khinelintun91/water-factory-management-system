import { describe, expect, it } from 'vitest'
import { formatMoneyInput, parseMoneyDigits, parseMoneyInt } from '../../src/lib/moneyInput'

describe('moneyInput (Package C Part 2D)', () => {
  it('formats integers and numeric strings with comma thousand separators', () => {
    expect(formatMoneyInput('')).toBe('')
    expect(formatMoneyInput(null)).toBe('')
    expect(formatMoneyInput(undefined)).toBe('')
    expect(formatMoneyInput('0')).toBe('0')
    expect(formatMoneyInput(0)).toBe('0')
    expect(formatMoneyInput('500')).toBe('500')
    expect(formatMoneyInput('1000')).toBe('1,000')
    expect(formatMoneyInput(100000)).toBe('100,000')
    expect(formatMoneyInput('1250000')).toBe('1,250,000')
  })

  it('strips pasted commas, spaces, and letters cleanly', () => {
    expect(parseMoneyDigits('100,000')).toBe('100000')
    expect(parseMoneyDigits('MMK 1,250,000 ကျပ်')).toBe('1250000')
    expect(parseMoneyDigits('abc-!@#')).toBe('')
    expect(parseMoneyDigits('00050')).toBe('50')
    expect(parseMoneyDigits('000')).toBe('0')
    expect(formatMoneyInput('100,000abc')).toBe('100,000')
  })

  it('round-trips formatted values back to exact integers', () => {
    for (const n of [0, 1, 99, 1000, 12345, 100000, 500000, 9999999]) {
      const formatted = formatMoneyInput(n)
      expect(parseMoneyInt(formatted)).toBe(n)
      expect(parseMoneyInt(parseMoneyDigits(formatted))).toBe(n)
    }
    expect(parseMoneyInt('')).toBe(0)
    expect(parseMoneyInt('letters')).toBe(0)
    expect(parseMoneyInt(null)).toBe(0)
    expect(parseMoneyInt(-50)).toBe(0)
  })
})
