import { useCallback, useEffect, useState } from 'react'
import { useSearchParams } from 'react-router-dom'
import { supabase } from '../lib/supabase'
import { friendlyError } from '../lib/friendlyError'
import { historyCsv } from '../lib/exports'
import {
  TODAY_EVENTS_FILTER,
  TODAY_EVENTS_POSTGREST_OR,
  yangonDayBoundsIso,
} from '../lib/historyFilter'
import { todayYangon, type AuditLogRow } from '../lib/types'
import { fmtDateTime12 } from '../lib/types'
import {
  EmptyState,
  LoadingState,
  PageHeader,
  SecondaryButton,
  cardCls,
} from '../components/ui'

const ACTION_LABELS: Record<AuditLogRow['action'], string> = {
  insert: 'အသစ်ထည့်',
  update: 'ပြင်ဆင်',
  delete: 'ဖျက်',
}

export default function HistoryPage() {
  const [searchParams, setSearchParams] = useSearchParams()
  const todayEventsOnly = searchParams.get('filter') === TODAY_EVENTS_FILTER
  const [rows, setRows] = useState<AuditLogRow[]>([])
  const [loading, setLoading] = useState(true)
  const [loadError, setLoadError] = useState<string | null>(null)
  const [openId, setOpenId] = useState<number | null>(null)
  const [hasMore, setHasMore] = useState(false)

  const buildQuery = useCallback(() => {
    let q = supabase.from('audit_log').select('*')
    if (todayEventsOnly) {
      const { startIso, endIso } = yangonDayBoundsIso(todayYangon())
      q = q
        .gte('created_at', startIso)
        .lt('created_at', endIso)
        .or(TODAY_EVENTS_POSTGREST_OR)
    }
    return q
      .order('created_at', { ascending: false })
      .order('id', { ascending: false })
  }, [todayEventsOnly])

  const load = useCallback(async () => {
    setLoading(true)
    setLoadError(null)
    const { data, error } = await buildQuery().limit(100)
    if (error) {
      setLoadError(friendlyError(error))
      setLoading(false)
      return
    }
    setRows((data ?? []) as AuditLogRow[])
    setHasMore((data ?? []).length === 100)
    setLoading(false)
  }, [buildQuery])

  async function loadMore() {
    const { data, error } = await buildQuery().range(rows.length, rows.length + 99)
    if (error) {
      setLoadError(friendlyError(error))
      return
    }
    const page = (data ?? []) as AuditLogRow[]
    setRows((prev) => [...prev, ...page])
    setHasMore(page.length === 100)
  }

  useEffect(() => {
    void load()
  }, [load])

  // Export the rows currently loaded (including any "load more" pages) —
  // same shaping pattern as the Data-Quality page's CSV export.
  const [okMsg, setOkMsg] = useState<string | null>(null)

  function onExportCsv() {
    historyCsv(
      rows.map((r) => ({
        အချိန်: fmtDateTime12(r.created_at),
        ဇယား: r.table_name,
        လုပ်ဆောင်ချက်: ACTION_LABELS[r.action],
        'မှတ်တမ်း ID': r.row_id,
        'အရင် အချက်အလက်': r.old_data ? JSON.stringify(r.old_data) : '',
        'အသစ် အချက်အလက်': r.new_data ? JSON.stringify(r.new_data) : '',
      })),
      `history-${todayYangon()}.csv`,
    )
    setOkMsg('CSV ဖိုင် ဒေါင်းလုပ် လုပ်ပြီးပါပြီ')
  }

  function clearFilter() {
    const next = new URLSearchParams(searchParams)
    next.delete('filter')
    setSearchParams(next, { replace: true })
  }

  return (
    <div className="space-y-4 lg:space-y-6">
      <PageHeader
        title="ပြောင်းလဲမှုမှတ်တမ်း"
        subtitle="မည်သူ ဘာပြောင်းခဲ့လဲ ပြန်ကြည့်ရန်"
        action={
          <SecondaryButton
            onClick={onExportCsv}
            disabled={loading || rows.length === 0}
            className="shrink-0"
          >
            CSV ဒေါင်းလုပ်
          </SecondaryButton>
        }
      />
      {todayEventsOnly && (
        <div className="flex flex-wrap items-center justify-between gap-2 rounded-2xl border border-amber-300 bg-amber-50/80 px-4 py-2.5 text-sm text-amber-900 dark:border-amber-800 dark:bg-amber-950/40 dark:text-amber-200">
          <span className="font-medium">
            ယနေ့ ပြင်/ဖျက်/လျော့ချ မှတ်တမ်းများသာ ပြထားသည် ({todayYangon()})
          </span>
          <SecondaryButton size="sm" onClick={clearFilter}>
            မှတ်တမ်းအားလုံး ပြရန်
          </SecondaryButton>
        </div>
      )}
      <p className="text-sm text-stone-500 dark:text-neutral-400">
        မှတ်တမ်းအားလုံးကို ပြင်ဆင်/ဖျက်ချ၍ မရပါ (ပိုင်ရှင် အပါအဝင်)။ မှားယွင်းမှု ဖြစ်ခဲ့ရင် ဒီမှတ်တမ်းက
        မူလ အချက်အလက်ကို ပြန်ဆယ်ရန် သုံးနိုင်ပါတယ်။
      </p>
      {okMsg && (
        <p className="text-sm text-emerald-600 dark:text-emerald-400">{okMsg}</p>
      )}
      {loadError && (
        <div
          className="flex flex-wrap items-center justify-between gap-2 rounded-xl border border-red-200 bg-red-50/70 px-3.5 py-2.5 text-sm text-red-700 dark:border-red-900 dark:bg-red-950/30 dark:text-red-300"
          role="alert"
        >
          <span>{loadError}</span>
          <SecondaryButton size="sm" onClick={() => void load()}>
            ပြန်စမ်းပါ
          </SecondaryButton>
        </div>
      )}

      {loading ? (
        <LoadingState />
      ) : rows.length === 0 ? (
        <EmptyState text="မှတ်တမ် မရှိသေးပါ" />
      ) : (
        <ul className={`${cardCls} divide-y divide-stone-100 overflow-hidden dark:divide-neutral-800/70`}>
          {rows.map((r) => (
            <li key={r.id} className="px-3.5">
              <button
                className="flex min-h-[52px] w-full items-center justify-between gap-2 py-2 text-left"
                onClick={() => setOpenId(openId === r.id ? null : r.id)}
              >
                <span className="font-medium">
                  {r.table_name} · {ACTION_LABELS[r.action]}
                </span>
                <span className="shrink-0 text-xs text-stone-500 dark:text-neutral-400">
                  {fmtDateTime12(r.created_at)}
                </span>
              </button>
              {openId === r.id && (
                <div className="space-y-2 pb-3.5 text-xs">
                  {r.old_data && (
                    <pre className="overflow-x-auto rounded-lg bg-red-50 p-2.5 dark:bg-red-950/40">
                      အရင်: {JSON.stringify(r.old_data, null, 1)}
                    </pre>
                  )}
                  {r.new_data && (
                    <pre className="overflow-x-auto rounded-lg bg-brand-50 p-2.5 dark:bg-brand-950/40">
                      အသစ်: {JSON.stringify(r.new_data, null, 1)}
                    </pre>
                  )}
                </div>
              )}
            </li>
          ))}
        </ul>
      )}
      {hasMore && (
        <SecondaryButton onClick={loadMore} className="w-full">
          နောက်ထပ် ၁၀၀ ကြည့်ရန်
        </SecondaryButton>
      )}
    </div>
  )
}
