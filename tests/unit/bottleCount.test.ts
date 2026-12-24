import { describe, expect, it } from 'vitest'
import {
  COUNT_STALE_DAYS,
  COUNT_STALE_MS,
  bottleCountStatusLabel,
  canDeleteFleetEventKind,
  evaluateBlindBottleCount,
  filterFleetEvents,
  isBottleCountStale,
  isPreOpeningFleetEvent,
  parseNonNegativeInt,
  previewFleetEventImpact,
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

  describe('Fix Pack K helpers (pre-opening, impact preview, filters)', () => {
    it('detects pre-opening events deterministically via seq and falls back to timestamp', () => {
      const opening = { seq: 656, created_at: '2026-12-24T05:00:00Z' }
      expect(
        isPreOpeningFleetEvent(
          { kind: 'agent_damage_loss', seq: 655, created_at: '2026-12-24T05:00:00Z' },
          opening,
        ),
      ).toBe(true)
      expect(
        isPreOpeningFleetEvent(
          { kind: 'opening', seq: 656, created_at: '2026-12-24T05:00:00Z' },
          opening,
        ),
      ).toBe(false)
      expect(
        isPreOpeningFleetEvent(
          { kind: 'purchase', seq: 657, created_at: '2026-12-24T05:00:00Z' },
          opening,
        ),
      ).toBe(false)
      expect(
        isPreOpeningFleetEvent(
          { kind: 'agent_damage_loss', created_at: '2026-11-29T00:00:00Z' },
          { created_at: '2026-12-24T05:00:00Z' },
        ),
      ).toBe(true)
      expect(
        isPreOpeningFleetEvent(
          { kind: 'agent_damage_loss', seq: 1, created_at: '2026-11-29T00:00:00Z' },
          null,
        ),
      ).toBe(false)
    })

    it('previews purchase and factory_loss stock impact and flags factory stock overflow', () => {
      expect(previewFleetEventImpact('purchase', 50, 500, 120)).toEqual({
        signedQty: 50,
        nextFleetTotal: 550,
        nextAtFactory: 170,
        exceedsFactoryStock: false,
      })
      expect(previewFleetEventImpact('factory_loss', 20, 500, 120)).toEqual({
        signedQty: -20,
        nextFleetTotal: 480,
        nextAtFactory: 100,
        exceedsFactoryStock: false,
      })
      expect(previewFleetEventImpact('factory_loss', 150, 500, 120)).toEqual({
        signedQty: -150,
        nextFleetTotal: 350,
        nextAtFactory: -30,
        exceedsFactoryStock: true,
      })
    })

    it('filters fleet events by category pill', () => {
      const sample = [
        { id: '1', kind: 'opening' as const },
        { id: '2', kind: 'purchase' as const },
        { id: '3', kind: 'factory_loss' as const },
        { id: '4', kind: 'agent_damage_loss' as const },
        { id: '5', kind: 'agent_loss_waived' as const },
        { id: '6', kind: 'closeout_missing' as const },
        { id: '7', kind: 'count_writeoff' as const },
        { id: '8', kind: 'count_surplus' as const },
      ]
      expect(filterFleetEvents(sample, 'all')).toHaveLength(8)
      expect(filterFleetEvents(sample, 'purchase').map((e) => e.id)).toEqual(['2'])
      expect(filterFleetEvents(sample, 'factory_loss').map((e) => e.id)).toEqual(['3'])
      expect(filterFleetEvents(sample, 'agent_damage_loss').map((e) => e.id)).toEqual(['4', '5', '6'])
      expect(filterFleetEvents(sample, 'count_adjust').map((e) => e.id)).toEqual(['1', '7', '8'])
    })
  })
})
