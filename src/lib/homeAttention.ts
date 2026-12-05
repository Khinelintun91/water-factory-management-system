import type { BottleStockSummary } from './types'

/**
 * Pure Owner Home Pack C helpers:
 *  - Parsing home_attention_counts() RPC output
 *  - Shared bottle-stock status pill (reused by Attention Strip + BottleStockSummaryCard)
 *  - Attention Strip chip derivation (OM-only, hidden when count = 0)
 *  - Dynamic PageHeader subtitle for viewed date
 */

export interface HomeAttentionCounts {
  unhanded_count: number
  open_disputes: number
  today_events: number
  total_receivable: number
  overdue60_amount: number
}

export interface BottleStockPill {
  tone: 'red' | 'amber'
  label: string
}

export interface AttentionChip {
  id: 'unhanded' | 'disputes' | 'stock' | 'monitor' | 'events' | 'backup'
  tone: 'red' | 'amber'
  label: string
  /** Router path for standard navigation chips. */
  to?: string
  /** DOM element id for in-page scroll chips (e.g. 'backup-card'). */
  scrollToId?: string
}

export function parseHomeAttentionCounts(raw: unknown): HomeAttentionCounts | null {
  const row = Array.isArray(raw) ? raw[0] : raw
  if (!row || typeof row !== 'object') return null
  const r = row as Record<string, unknown>
  return {
    unhanded_count: Number(r.unhanded_count ?? 0),
    open_disputes: Number(r.open_disputes ?? 0),
    today_events: Number(r.today_events ?? 0),
    total_receivable: Number(r.total_receivable ?? 0),
    overdue60_amount: Number(r.overdue60_amount ?? 0),
  }
}

/**
 * Shared bottle-stock attention pill derived from bottle_stock_summary().
 * Used BOTH inside HomeAttentionStrip AND inside BottleStockSummaryCard
 * (replacing the bare 10px amber dot).
 */
export function deriveBottleStockPill(
  summary: Pick<
    BottleStockSummary,
    'initialized' | 'open_discrepancy' | 'open_diff' | 'counts_stale'
  > | null,
): BottleStockPill | null {
  if (!summary) return null
  if (!summary.initialized) {
    return { tone: 'amber', label: 'ဗူးစာရင်း မစရသေး' }
  }
  if (summary.open_discrepancy) {
    const diff = summary.open_diff ?? 0
    const signed = `${diff > 0 ? '+' : ''}${diff.toLocaleString('en-US')}`
    return { tone: 'red', label: `ဗူးကွာဟချက်: ${signed} ဗူး` }
  }
  if (summary.counts_stale) {
    return { tone: 'amber', label: 'ဗူး မရေတွက်တာ ၃ ရက်ကျော်' }
  }
  return null
}

/**
 * Derive the ordered list of actionable attention chips for OM viewers.
 * Each chip appears ONLY when its count/condition is non-zero.
 */
export function buildAttentionChips(input: {
  counts: HomeAttentionCounts | null
  bottleStock: Pick<
    BottleStockSummary,
    'initialized' | 'open_discrepancy' | 'open_diff' | 'counts_stale'
  > | null
  monitor: { red: number; urgentSilence: number } | null
  isPrimaryOwner: boolean
  backupOverdue: boolean
}): AttentionChip[] {
  const chips: AttentionChip[] = []
  const { counts, bottleStock, monitor, isPrimaryOwner, backupOverdue } = input

  if (counts && counts.unhanded_count > 0) {
    chips.push({
      id: 'unhanded',
      tone: 'amber',
      label: `ငွေ မအပ်ရသေး: ${counts.unhanded_count.toLocaleString('en-US')} ယောက်`,
      to: '/handover',
    })
  }

  if (counts && counts.open_disputes > 0) {
    chips.push({
      id: 'disputes',
      tone: 'red',
      label: `အငြင်းပွားမှု အသစ်: ${counts.open_disputes.toLocaleString('en-US')}`,
      to: '/disputes',
    })
  }

  const stockPill = deriveBottleStockPill(bottleStock)
  if (stockPill) {
    chips.push({
      id: 'stock',
      tone: stockPill.tone,
      label: stockPill.label,
      to: '/inventory',
    })
  }

  if (monitor && (monitor.red > 0 || monitor.urgentSilence > 0)) {
    chips.push({
      id: 'monitor',
      tone: 'red',
      label: `ဗူးစောင့်ကြည့်: အနီ ${monitor.red.toLocaleString('en-US')} · အရေးပေါ်တိတ်ဆိတ် ${monitor.urgentSilence.toLocaleString('en-US')}`,
      to: '/agent-monitor',
    })
  }

  if (counts && counts.today_events > 0) {
    chips.push({
      id: 'events',
      tone: 'amber',
      label: `ယနေ့ ပြင်/ဖျက်/လျော့ချ: ${counts.today_events.toLocaleString('en-US')}`,
      to: '/history',
    })
  }

  if (isPrimaryOwner && backupOverdue) {
    chips.push({
      id: 'backup',
      tone: 'amber',
      label: 'Backup နောက်ကျနေပြီ',
      scrollToId: 'backup-card',
    })
  }

  return chips
}

/**
 * PageHeader subtitle for HomePage: shows the selected date when viewing a
 * non-today date, keeping "ယနေ့ …" for today and agent view.
 */
export function homeSubtitleForDate(input: {
  role: string | undefined
  viewedDate: string
  today: string
}): string {
  if (input.role === 'agent') {
    return 'ယနေ့ ကျသင့်ငွေ၊ ပေးချေငွေနှင့် လုပ်ရန်အလုပ်များ'
  }
  if (input.viewedDate && input.viewedDate !== input.today) {
    return `${input.viewedDate} — ကျသင့်ငွေ၊ လက်ခံငွေနှင့် လုပ်ရန်အလုပ်များ`
  }
  return 'ယနေ့ ကျသင့်ငွေ၊ လက်ခံငွေနှင့် လုပ်ရန်အလုပ်များ'
}
