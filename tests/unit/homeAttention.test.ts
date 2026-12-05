import { describe, expect, it } from 'vitest'
import {
  buildAttentionChips,
  deriveBottleStockPill,
  homeSubtitleForDate,
  parseHomeAttentionCounts,
  type HomeAttentionCounts,
} from '../../src/lib/homeAttention'

describe('homeAttention (Home Pack C)', () => {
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

    it('emits only non-zero chips in priority order with exact destinations', () => {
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
        { id: 'events', tone: 'amber', label: 'ယနေ့ ပြင်/ဖျက်/လျော့ချ: 3', to: '/history' },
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
})
