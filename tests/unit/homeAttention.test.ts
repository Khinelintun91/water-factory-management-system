import { describe, expect, it } from 'vitest'
import {
  buildAttentionChips,
  deriveBottleStockPill,
  evaluateAttentionStripState,
  homeSubtitleForDate,
  parseHomeAttentionCounts,
  type HomeAttentionCounts,
} from '../../src/lib/homeAttention'
import { toEnglish } from '../../src/lib/i18n'

describe('homeAttention (Home Pack C + Fix Pack D)', () => {
  describe('parseHomeAttentionCounts', () => {
    it('parses single-row array or object payload into integer fields', () => {
      expect(
        parseHomeAttentionCounts([
          {
            unhanded_count: '2',
            open_disputes: 1,
            today_events: '4',
            total_receivable: '350000',
            overdue60_amount: 120000,
          },
        ]),
      ).toEqual({
        unhanded_count: 2,
        open_disputes: 1,
        today_events: 4,
        total_receivable: 350000,
        overdue60_amount: 120000,
      })
      expect(parseHomeAttentionCounts(null)).toBeNull()
      expect(parseHomeAttentionCounts([])).toBeNull()
    })
  })

  describe('deriveBottleStockPill', () => {
    it('returns null when summary is null or clean', () => {
      expect(deriveBottleStockPill(null)).toBeNull()
      expect(
        deriveBottleStockPill({
          initialized: true,
          open_discrepancy: false,
          open_diff: 0,
          counts_stale: false,
        }),
      ).toBeNull()
    })

    it('returns amber pill when bottle stock is uninitialized', () => {
      expect(
        deriveBottleStockPill({
          initialized: false,
          open_discrepancy: false,
          open_diff: null,
          counts_stale: false,
        }),
      ).toEqual({ tone: 'amber', label: 'ဗူးစာရင်း မစရသေး' })
    })

    it('returns red pill with signed count for open discrepancy (prioritized over stale)', () => {
      expect(
        deriveBottleStockPill({
          initialized: true,
          open_discrepancy: true,
          open_diff: -7,
          counts_stale: true,
        }),
      ).toEqual({ tone: 'red', label: 'ဗူးကွာဟချက်: -7 ဗူး' })

      expect(
        deriveBottleStockPill({
          initialized: true,
          open_discrepancy: true,
          open_diff: 4,
          counts_stale: false,
        }),
      ).toEqual({ tone: 'red', label: 'ဗူးကွာဟချက်: +4 ဗူး' })
    })

    it('returns amber pill when counts are stale (>3 days)', () => {
      expect(
        deriveBottleStockPill({
          initialized: true,
          open_discrepancy: false,
          open_diff: null,
          counts_stale: true,
        }),
      ).toEqual({ tone: 'amber', label: 'ဗူး မရေတွက်တာ ၃ ရက်ကျော်' })
    })
  })

  describe('buildAttentionChips', () => {
    const zeroCounts: HomeAttentionCounts = {
      unhanded_count: 0,
      open_disputes: 0,
      today_events: 0,
      total_receivable: 0,
      overdue60_amount: 0,
    }
    const cleanStock = {
      initialized: true,
      open_discrepancy: false,
      open_diff: 0,
      counts_stale: false,
    }

    it('returns empty array when everything is clean (calm single-line state)', () => {
      expect(
        buildAttentionChips({
          counts: zeroCounts,
          bottleStock: cleanStock,
          monitor: { red: 0, urgentSilence: 0 },
          isPrimaryOwner: true,
          backupOverdue: false,
        }),
      ).toEqual([])
    })

    it('emits only non-zero chips in priority order with exact destinations (D5 filtered history)', () => {
      const chips = buildAttentionChips({
        counts: {
          unhanded_count: 2,
          open_disputes: 1,
          today_events: 3,
          total_receivable: 500000,
          overdue60_amount: 100000,
        },
        bottleStock: {
          initialized: true,
          open_discrepancy: true,
          open_diff: -5,
          counts_stale: false,
        },
        monitor: { red: 2, urgentSilence: 1 },
        isPrimaryOwner: true,
        backupOverdue: true,
      })

      expect(chips).toEqual([
        { id: 'unhanded', tone: 'amber', label: 'ငွေ မအပ်ရသေး: 2 ယောက်', to: '/handover' },
        { id: 'disputes', tone: 'red', label: 'အငြင်းပွားမှု အသစ်: 1', to: '/disputes' },
        { id: 'stock', tone: 'red', label: 'ဗူးကွာဟချက်: -5 ဗူး', to: '/inventory' },
        {
          id: 'monitor',
          tone: 'red',
          label: 'ဗူးစောင့်ကြည့်: အနီ 2 · အရေးပေါ်တိတ်ဆိတ် 1',
          to: '/agent-monitor',
        },
        {
          id: 'events',
          tone: 'amber',
          label: 'ယနေ့ ပြင်/ဖျက်/လျော့ချ: 3',
          to: '/history?filter=today-events',
        },
        { id: 'backup', tone: 'amber', label: 'Backup နောက်ကျနေပြီ', scrollToId: 'backup-card' },
      ])
    })

    it('hides the backup chip for non-primary owners (co_owner / manager) even if backupOverdue is true', () => {
      const chips = buildAttentionChips({
        counts: zeroCounts,
        bottleStock: cleanStock,
        monitor: { red: 0, urgentSilence: 0 },
        isPrimaryOwner: false,
        backupOverdue: true,
      })
      expect(chips).toEqual([])
    })
  })

  describe('evaluateAttentionStripState (D2 strict honesty)', () => {
    const cleanInput = {
      counts: {
        unhanded_count: 0,
        open_disputes: 0,
        today_events: 0,
        total_receivable: 0,
        overdue60_amount: 0,
      },
      countsLoaded: true,
      countsError: null,
      bottleStock: {
        initialized: true,
        open_discrepancy: false,
        open_diff: 0,
        counts_stale: false,
      },
      bottleStockLoaded: true,
      bottleStockError: null,
      monitor: { red: 0, urgentSilence: 0 },
      monitorLoaded: true,
      monitorError: null,
      isPrimaryOwner: true,
      backupStatus: 'ready' as const,
      backupError: null,
      backupOverdue: false,
    }

    it('returns calm ONLY when every source loaded OK with zero errors and zero chips', () => {
      expect(evaluateAttentionStripState(cleanInput)).toEqual({
        mode: 'calm',
        chips: [],
        errors: [],
      })
    })

    it('returns error (NEVER calm) when agent_bottle_monitor fails', () => {
      const state = evaluateAttentionStripState({
        ...cleanInput,
        monitor: null,
        monitorError: 'timeout',
      })
      expect(state.mode).toBe('error')
      expect(state.errors).toEqual([
        { id: 'monitor', label: 'ဗူးစောင့်ကြည့် စာရင်း ဖတ်လို့မရပါ', detail: 'timeout' },
      ])
    })

    it('returns error (NEVER calm) when bottle_stock_summary or primary-owner backup fails', () => {
      const stockFail = evaluateAttentionStripState({
        ...cleanInput,
        bottleStock: null,
        bottleStockError: 'network down',
      })
      expect(stockFail.mode).toBe('error')
      expect(stockFail.errors.map((e) => e.id)).toEqual(['bottleStock'])

      const backupFail = evaluateAttentionStripState({
        ...cleanInput,
        backupStatus: 'error',
        backupError: 'settings error',
      })
      expect(backupFail.mode).toBe('error')
      expect(backupFail.errors.map((e) => e.id)).toEqual(['backup'])

      // Non-primary co_owner does not fetch backup, so calm still works.
      const coOwnerClean = evaluateAttentionStripState({
        ...cleanInput,
        isPrimaryOwner: false,
        backupStatus: 'loading',
      })
      expect(coOwnerClean.mode).toBe('calm')
    })

    it('stays hidden (never flashes premature calm) while any required source is still loading', () => {
      expect(
        evaluateAttentionStripState({ ...cleanInput, monitorLoaded: false, monitor: null }).mode,
      ).toBe('hidden')
      expect(
        evaluateAttentionStripState({ ...cleanInput, backupStatus: 'loading' }).mode,
      ).toBe('hidden')
    })

    it('retains source errors alongside active chips so a failed monitor is never hidden silently', () => {
      const state = evaluateAttentionStripState({
        ...cleanInput,
        counts: { ...cleanInput.counts, open_disputes: 1 },
        monitor: null,
        monitorError: 'rpc failed',
      })
      expect(state.mode).toBe('chips')
      expect(state.chips.map((c) => c.id)).toEqual(['disputes'])
      expect(state.errors.map((e) => e.id)).toEqual(['monitor'])
    })
  })

  describe('homeSubtitleForDate', () => {
    it('shows "ယနေ့ …" for today and switches to selected date for past dates', () => {
      expect(
        homeSubtitleForDate({ role: 'owner', viewedDate: '2026-12-05', today: '2026-12-05' }),
      ).toBe('ယနေ့ ကျသင့်ငွေ၊ လက်ခံငွေနှင့် လုပ်ရန်အလုပ်များ')

      expect(
        homeSubtitleForDate({ role: 'owner', viewedDate: '2026-12-01', today: '2026-12-05' }),
      ).toBe('2026-12-01 — ကျသင့်ငွေ၊ လက်ခံငွေနှင့် လုပ်ရန်အလုပ်များ')

      expect(
        homeSubtitleForDate({ role: 'agent', viewedDate: '2026-12-01', today: '2026-12-05' }),
      ).toBe('ယနေ့ ကျသင့်ငွေ၊ ပေးချေငွေနှင့် လုပ်ရန်အလုပ်များ')
    })
  })

  describe('Pack D English mode translations (D2, D5, D6, D7, D8)', () => {
    it('translates dedicated band headings, error strings, and D6/D8 labels with zero Myanmar leftover', () => {
      const MYANMAR = /[\u1000-\u109F]/
      expect(toEnglish('ငွေစာရင်း')).toBe('Finance')
      expect(toEnglish('ငွေစာရင်း')).not.toBe('Cash')
      expect(toEnglish('ဗူးစာရင်း')).toBe('Bottles')
      expect(toEnglish('ဗူးစာရင်း')).not.toBe('pcs')
      expect(toEnglish('လက်ရှိ စုစုပေါင်း ရရန်ကျန်ငွေ →')).toBe('Current total receivable →')
      expect(toEnglish('ကျန်ကြွေး')).toBe('Remaining debt')

      const all = [
        'ဗူးစောင့်ကြည့် စာရင်း ဖတ်လို့မရပါ',
        'Backup အချိန် ဖတ်လို့မရပါ',
        'ယနေ့ ပြင်/ဖျက်/လျော့ချ မှတ်တမ်းများသာ ပြထားသည် (2026-12-05)',
        'မှတ်တမ်းအားလုံး ပြရန်',
      ]
      for (const s of all) {
        expect(MYANMAR.test(toEnglish(s))).toBe(false)
      }
    })
  })
})
