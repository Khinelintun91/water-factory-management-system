import { Link } from 'react-router-dom'
import {
  AlertTriangle,
  CheckCircle2,
  ChevronDown,
  ChevronRight,
  Eye,
  HandCoins,
  HardDriveDownload,
  MessageSquareWarning,
} from 'lucide-react'
import {
  evaluateAttentionStripState,
  type AttentionChip,
  type AttentionSourceError,
  type HomeAttentionCounts,
} from '../lib/homeAttention'
import type { BottleStockSummary } from '../lib/types'
import { ICON_STROKE, WaterBottle20LIcon } from './icons'

function ChipIcon({ id }: { id: AttentionChip['id'] }) {
  const cls = 'h-4 w-4 shrink-0'
  switch (id) {
    case 'unhanded':
      return <HandCoins className={cls} strokeWidth={ICON_STROKE} aria-hidden="true" />
    case 'disputes':
      return <MessageSquareWarning className={cls} strokeWidth={ICON_STROKE} aria-hidden="true" />
    case 'stock':
      return <WaterBottle20LIcon className={cls} strokeWidth={ICON_STROKE} />
    case 'monitor':
      return <Eye className={cls} strokeWidth={ICON_STROKE} aria-hidden="true" />
    case 'events':
      return <AlertTriangle className={cls} strokeWidth={ICON_STROKE} aria-hidden="true" />
    case 'backup':
      return <HardDriveDownload className={cls} strokeWidth={ICON_STROKE} aria-hidden="true" />
  }
}

/**
 * OM-only Attention Strip rendered at the very top of HomePage (above
 * BottleStockSummaryCard).
 *
 * D2 strict honesty rules:
 *  - Shows the green calm line ("ဒီနေ့ အရာအားလုံး ပုံမှန်ပါ") ONLY when
 *    EVERY source (home_attention_counts, bottle_stock_summary,
 *    agent_bottle_monitor, and primary-owner backup status) has loaded OK
 *    with zero errors and zero actionable chips.
 *  - Any failed source shows its own error + retry state inside the strip —
 *    never a green calm line, never a silent hide of a failed monitor check.
 */
export default function HomeAttentionStrip({
  counts,
  countsLoaded,
  countsError,
  onRetryCounts,
  bottleStock,
  bottleStockLoaded,
  bottleStockError,
  onRetryBottleStock,
  monitor,
  monitorLoaded,
  monitorError,
  onRetryMonitor,
  isPrimaryOwner,
  backupStatus,
  backupError,
  backupOverdue,
  onRetryBackup,
}: {
  counts: HomeAttentionCounts | null
  countsLoaded: boolean
  countsError: string | null
  onRetryCounts: () => void
  bottleStock: BottleStockSummary | null
  bottleStockLoaded: boolean
  bottleStockError: string | null
  onRetryBottleStock: () => void
  monitor: { red: number; urgentSilence: number } | null
  monitorLoaded: boolean
  monitorError: string | null
  onRetryMonitor: () => void
  isPrimaryOwner: boolean
  backupStatus: 'loading' | 'ready' | 'error'
  backupError: string | null
  backupOverdue: boolean
  onRetryBackup: () => void
}) {
  const state = evaluateAttentionStripState({
    counts,
    countsLoaded,
    countsError,
    bottleStock,
    bottleStockLoaded,
    bottleStockError,
    monitor,
    monitorLoaded,
    monitorError,
    isPrimaryOwner,
    backupStatus,
    backupError,
    backupOverdue,
  })

  if (state.mode === 'hidden') return null

  const retryFor = (id: AttentionSourceError['id']) => {
    switch (id) {
      case 'counts':
        return onRetryCounts
      case 'bottleStock':
        return onRetryBottleStock
      case 'monitor':
        return onRetryMonitor
      case 'backup':
        return onRetryBackup
    }
  }

  const chipCls = (tone: 'red' | 'amber') =>
    tone === 'red'
      ? 'inline-flex min-h-[44px] items-center gap-2 rounded-2xl border border-red-300/90 bg-red-50/85 px-3.5 py-2 text-left text-xs font-semibold text-red-800 shadow-sm transition hover:bg-red-100/90 active:scale-[0.98] dark:border-red-500/40 dark:bg-red-950/60 dark:text-red-200 dark:hover:bg-red-950/85'
      : 'inline-flex min-h-[44px] items-center gap-2 rounded-2xl border border-amber-300/90 bg-amber-50/85 px-3.5 py-2 text-left text-xs font-semibold text-amber-950 shadow-sm transition hover:bg-amber-100/90 active:scale-[0.98] dark:border-amber-500/35 dark:bg-amber-950/55 dark:text-amber-100 dark:hover:bg-amber-950/80'

  const chipBadgeCls = (tone: 'red' | 'amber') =>
    tone === 'red'
      ? 'flex h-6 w-6 shrink-0 items-center justify-center rounded-lg bg-red-100 text-red-700 dark:bg-red-900/70 dark:text-red-200'
      : 'flex h-6 w-6 shrink-0 items-center justify-center rounded-lg bg-amber-100 text-amber-800 dark:bg-amber-900/70 dark:text-amber-200'

  if (state.mode === 'calm') {
    return (
      <div className="glass-surface flex items-center gap-2.5 rounded-2xl border px-4 py-3 text-xs font-medium text-[#0c2338] dark:text-sky-100">
        <span
          className="flex h-7 w-7 shrink-0 items-center justify-center rounded-xl bg-emerald-100/90 text-emerald-700 dark:bg-emerald-950/70 dark:text-emerald-300"
          aria-hidden="true"
        >
          <CheckCircle2 className="h-4 w-4" strokeWidth={ICON_STROKE} />
        </span>
        <span>ဒီနေ့ အရာအားလုံး ပုံမှန်ပါ</span>
      </div>
    )
  }

  const renderErrors = (errors: AttentionSourceError[]) => (
    <div className="space-y-1.5" role="alert">
      {errors.map((err) => (
        <div
          key={err.id}
          className="flex flex-wrap items-center justify-between gap-2 rounded-2xl border border-red-300/80 bg-red-50/85 px-3.5 py-2 text-xs text-red-800 dark:border-red-500/35 dark:bg-red-950/55 dark:text-red-200"
        >
          <span className="flex min-w-0 items-center gap-2">
            <AlertTriangle className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
            <span className="min-w-0 break-words">
              {err.label} — {err.detail}
            </span>
          </span>
          <button
            type="button"
            onClick={retryFor(err.id)}
            className="min-h-[44px] shrink-0 rounded-xl px-2.5 font-semibold underline underline-offset-2 transition hover:bg-red-100/80 dark:hover:bg-red-900/40"
          >
            ပြန်စမ်းပါ
          </button>
        </div>
      ))}
    </div>
  )

  if (state.mode === 'error') {
    return (
      <section aria-label="အာရုံစိုက်ရန်" className="space-y-2">
        {renderErrors(state.errors)}
      </section>
    )
  }

  return (
    <section
      aria-label="အာရုံစိုက်ရန်"
      className="glass-amber space-y-2.5 rounded-2xl border px-4 py-3.5"
    >
      <div className="flex items-center gap-2">
        <span
          className="flex h-7 w-7 shrink-0 items-center justify-center rounded-xl bg-amber-200/80 text-amber-900 dark:bg-amber-900/60 dark:text-amber-200"
          aria-hidden="true"
        >
          <AlertTriangle className="h-4 w-4" strokeWidth={ICON_STROKE} />
        </span>
        <span className="text-xs font-bold text-[#0c2338] dark:text-amber-100">
          အာရုံစိုက်ရန် ({state.chips.length})
        </span>
      </div>
      <div className="flex flex-wrap gap-2">
        {state.chips.map((c) =>
          c.scrollToId ? (
            <button
              key={c.id}
              type="button"
              onClick={() => {
                document.getElementById(c.scrollToId!)?.scrollIntoView({ behavior: 'smooth', block: 'start' })
              }}
              className={chipCls(c.tone)}
            >
              <span className={chipBadgeCls(c.tone)}>
                <ChipIcon id={c.id} />
              </span>
              <span className="min-w-0 break-words">{c.label}</span>
              <ChevronDown className="h-4 w-4 shrink-0 opacity-70" strokeWidth={ICON_STROKE} aria-hidden="true" />
            </button>
          ) : (
            <Link key={c.id} to={c.to ?? '/'} className={chipCls(c.tone)}>
              <span className={chipBadgeCls(c.tone)}>
                <ChipIcon id={c.id} />
              </span>
              <span className="min-w-0 break-words">{c.label}</span>
              <ChevronRight className="h-4 w-4 shrink-0 opacity-70" strokeWidth={ICON_STROKE} aria-hidden="true" />
            </Link>
          ),
        )}
      </div>
      {state.errors.length > 0 && renderErrors(state.errors)}
    </section>
  )
}
