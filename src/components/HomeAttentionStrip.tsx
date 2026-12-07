import { Link } from 'react-router-dom'
import {
  evaluateAttentionStripState,
  type AttentionSourceError,
  type HomeAttentionCounts,
} from '../lib/homeAttention'
import type { BottleStockSummary } from '../lib/types'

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
      ? 'inline-flex min-h-[40px] items-center gap-1.5 rounded-full border border-red-300 bg-red-50 px-3.5 py-1.5 text-xs font-semibold text-red-800 transition hover:bg-red-100 active:scale-[0.98] dark:border-red-800 dark:bg-red-950/50 dark:text-red-200 dark:hover:bg-red-950/80'
      : 'inline-flex min-h-[40px] items-center gap-1.5 rounded-full border border-amber-300 bg-amber-50 px-3.5 py-1.5 text-xs font-semibold text-amber-900 transition hover:bg-amber-100 active:scale-[0.98] dark:border-amber-800 dark:bg-amber-950/40 dark:text-amber-200 dark:hover:bg-amber-950/70'

  const dotCls = (tone: 'red' | 'amber') =>
    tone === 'red' ? 'h-2 w-2 shrink-0 rounded-full bg-red-500' : 'h-2 w-2 shrink-0 rounded-full bg-amber-500'

  if (state.mode === 'calm') {
    return (
      <div className="flex items-center gap-2 rounded-2xl border border-stone-200/80 bg-stone-50/80 px-4 py-2.5 text-xs text-stone-600 dark:border-neutral-800 dark:bg-neutral-900/60 dark:text-neutral-300">
        <span className="h-2 w-2 shrink-0 rounded-full bg-emerald-500" aria-hidden="true" />
        <span>ဒီနေ့ အရာအားလုံး ပုံမှန်ပါ</span>
      </div>
    )
  }

  const renderErrors = (errors: AttentionSourceError[]) => (
    <div className="space-y-1.5" role="alert">
      {errors.map((err) => (
        <div
          key={err.id}
          className="flex flex-wrap items-center justify-between gap-2 rounded-xl border border-red-200 bg-red-50/70 px-3 py-2 text-xs text-red-700 dark:border-red-900 dark:bg-red-950/30 dark:text-red-300"
        >
          <span>
            {err.label} — {err.detail}
          </span>
          <button
            type="button"
            onClick={retryFor(err.id)}
            className="shrink-0 font-semibold underline underline-offset-2"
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
      className="space-y-2 rounded-2xl border border-amber-200/90 bg-white px-4 py-3 shadow-card dark:border-amber-900/60 dark:bg-neutral-900"
    >
      <div className="flex items-center justify-between gap-2">
        <span className="text-xs font-bold tracking-wide text-stone-700 dark:text-neutral-200">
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
              <span className={dotCls(c.tone)} aria-hidden="true" />
              <span>{c.label}</span>
              <span aria-hidden="true">↓</span>
            </button>
          ) : (
            <Link key={c.id} to={c.to ?? '/'} className={chipCls(c.tone)}>
              <span className={dotCls(c.tone)} aria-hidden="true" />
              <span>{c.label}</span>
              <span aria-hidden="true">→</span>
            </Link>
          ),
        )}
      </div>
      {state.errors.length > 0 && renderErrors(state.errors)}
    </section>
  )
}
