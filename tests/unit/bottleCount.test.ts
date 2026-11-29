import { describe, expect, it } from 'vitest'
import {
  COUNT_STALE_DAYS,
  COUNT_STALE_MS,
  bottleCountStatusLabel,
  canDeleteFleetEventKind,
  evaluateBlindBottleCount,
  isBottleCountStale,
  parseNonNegativeInt,
  previewOpeningFleet,
  summarizePausedHolding,
} from '../../src/lib/bottleCount'

describe('bottleCount helpers', () => {
  describe('parseNonNegativeInt', () => {
    it('returns null for empty, whitespace, negative, or non-integer inputs', () => {
      expect(parseNonNegativeInt('')).toBeNull()
      expect(parseNonNegativeInt('   ')).toBeNull()
      expect(parseNonNegativeInt('-5')).toBeNull()
      expect(parseNonNegativeInt('12.5')).toBeNull()
      expect(parseNonNegativeInt('abc')).toBeNull()
    })

    it('parses zero and positive integers cleanly', () => {
      expect(parseNonNegativeInt('0')).toBe(0)
      expect(parseNonNegativeInt(' 120 ')).toBe(120)
    })
  })

  describe('evaluateBlindBottleCount', () => {
    it('keeps expected diff hidden until both inputs are typed and submitted', () => {
      const before = evaluateBlindBottleCount('100', '50', 160, false)
      expect(before.hasBothInputs).toBe(true)
      expect(before.countedTotal).toBe(150)
      expect(before.revealed).toBe(false)
      expect(before.diff).toBeNull()
      expect(before.status).toBe('uncounted')
    })

    it('reveals match, short, and over once submitted', () => {
      const match = evaluateBlindBottleCount('100', '50', 150, true)
      expect(match.revealed).toBe(true)
      expect(match.diff).toBe(0)
      expect(match.status).toBe('match')

      const short = evaluateBlindBottleCount('95', '50', 150, true)
      expect(short.diff).toBe(-5)
      expect(short.status).toBe('short')

      const over = evaluateBlindBottleCount('103', '50', 150, true)
      expect(over.diff).toBe(3)
      expect(over.status).toBe('over')
    })

    it('returns uncounted when either input is missing', () => {
      const missing = evaluateBlindBottleCount('100', '', 150, true)
      expect(missing.hasBothInputs).toBe(false)
      expect(missing.revealed).toBe(false)
      expect(missing.status).toBe('uncounted')
    })
  })

  describe('isBottleCountStale (3-day owner rule)', () => {
    const now = Date.parse('2026-11-29T12:00:00Z')

    it('uses a 3-day threshold', () => {
      expect(COUNT_STALE_DAYS).toBe(3)
    })

    it('treats null or invalid timestamps as stale', () => {
      expect(isBottleCountStale(null, now)).toBe(true)
      expect(isBottleCountStale(undefined, now)).toBe(true)
      expect(isBottleCountStale('not-a-date', now)).toBe(true)
    })

    it('returns false within 3 days and true past 3 days', () => {
      const fresh = new Date(now - COUNT_STALE_MS + 60_000).toISOString()
      const stale = new Date(now - COUNT_STALE_MS - 60_000).toISOString()
      expect(isBottleCountStale(fresh, now)).toBe(false)
      expect(isBottleCountStale(stale, now)).toBe(true)
    })
  })

  describe('summarizePausedHolding & previewOpeningFleet', () => {
    it('sums paused agents and their held bottles', () => {
      expect(summarizePausedHolding([])).toEqual({ agentCount: 0, totalBottles: 0 })
      expect(
        summarizePausedHolding([
          { id: 'a', name: 'Agent 1', held: 12 },
          { id: 'b', name: 'Agent 2', held: 8 },
        ]),
      ).toEqual({ agentCount: 2, totalBottles: 20 })
    })

    it('previews opening fleet as filled + empty + withAgents', () => {
      expect(previewOpeningFleet('200', '100', 300)).toBe(600)
      expect(previewOpeningFleet('', '100', 300)).toBeNull()
    })
  })

  describe('labels and deletable kinds', () => {
    it('distinguishes writeoff vs surplus on resolved_writeoff', () => {
      expect(bottleCountStatusLabel('matched', 0)).toBe('ကိုက်ညီ')
      expect(bottleCountStatusLabel('resolved_writeoff', -3)).toContain('လျော့ဗူး')
      expect(bottleCountStatusLabel('resolved_writeoff', 4)).toContain('ပိုဗူး')
      expect(bottleCountStatusLabel('superseded', -1)).toContain('အစားထိုး')
    })

    it('allows same-day UI delete only on manual/count fleet kinds', () => {
      expect(canDeleteFleetEventKind('purchase')).toBe(true)
      expect(canDeleteFleetEventKind('factory_loss')).toBe(true)
      expect(canDeleteFleetEventKind('count_writeoff')).toBe(true)
      expect(canDeleteFleetEventKind('count_surplus')).toBe(true)
      expect(canDeleteFleetEventKind('opening')).toBe(false)
      expect(canDeleteFleetEventKind('agent_damage_loss')).toBe(false)
      expect(canDeleteFleetEventKind('closeout_missing')).toBe(false)
    })
  })
})
