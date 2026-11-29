import { useCallback, useEffect, useMemo, useState } from 'react'
import { Link } from 'react-router-dom'
import { supabase } from '../lib/supabase'
import { friendlyError } from '../lib/friendlyError'
import {
  capacityChip,
  colourLabel,
  depositBarPct,
  parseMonitorRows,
  silenceChip,
  sortMonitorRows,
  summarizeMonitorCounts,
  summarizeSilenceAlerts,
  type AgentMonitorRow,
  type MonitorColour,
} from '../lib/agentMonitor'
import {
  Banner,
  Card,
  EmptyState,
  LoadingState,
  PageHeader,
  SecondaryButton,
  btnSecondaryCls,
} from '../components/ui'

const fmtQty = (n: number) => `${n.toLocaleString('en-US')} ဗူး`

function cardBorderCls(colour: MonitorColour): string {
  switch (colour) {
    case 'RED':
      return 'border-red-300/90 bg-white dark:border-red-900/80 dark:bg-neutral-900'
    case 'YELLOW':
      return 'border-amber-300/90 bg-white dark:border-amber-900/80 dark:bg-neutral-900'
    case 'GREEN':
      return 'border-emerald-200/90 bg-white dark:border-emerald-900/60 dark:bg-neutral-900'
    case 'GREY':
      return 'border-stone-200 bg-white dark:border-neutral-800 dark:bg-neutral-900'
  }
}

function headerBandCls(colour: MonitorColour): string {
  switch (colour) {
    case 'RED':
      return 'bg-red-50/90 text-red-950 dark:bg-red-950/45 dark:text-red-100'
    case 'YELLOW':
      return 'bg-amber-50/90 text-amber-950 dark:bg-amber-950/45 dark:text-amber-100'
    case 'GREEN':
      return 'bg-emerald-50/80 text-emerald-950 dark:bg-emerald-950/40 dark:text-emerald-100'
    case 'GREY':
      return 'bg-stone-100/90 text-stone-800 dark:bg-neutral-800/80 dark:text-neutral-200'
  }
}

function badgeCls(colour: MonitorColour): string {
  switch (colour) {
    case 'RED':
      return 'bg-red-600 text-white dark:bg-red-500'
    case 'YELLOW':
      return 'bg-amber-500 text-white dark:bg-amber-500 dark:text-neutral-950'
    case 'GREEN':
      return 'bg-emerald-600 text-white dark:bg-emerald-500 dark:text-neutral-950'
    case 'GREY':
      return 'bg-stone-500 text-white dark:bg-neutral-600'
  }
}

function dotCls(colour: MonitorColour): string {
  switch (colour) {
    case 'RED':
      return 'bg-red-500'
    case 'YELLOW':
      return 'bg-amber-500'
    case 'GREEN':
      return 'bg-emerald-500'
    case 'GREY':
      return 'bg-stone-400 dark:bg-neutral-500'
  }
}

function fmtSubScore(v: number | null): string {
  return v === null ? '—' : `${v}%`
}

export default function AgentMonitorPage() {
  const [rows, setRows] = useState<AgentMonitorRow[]>([])
  const [loading, setLoading] = useState(true)
  const [refreshing, setRefreshing] = useState(false)
  const [msg, setMsg] = useState<string | null>(null)
  const [expandedIds, setExpandedIds] = useState<Set<string>>(() => new Set())
  const [pausedOpen, setPausedOpen] = useState(false)

  const load = useCallback(async (isRefresh = false) => {
    if (isRefresh) setRefreshing(true)
    else setLoading(true)
    setMsg(null)
    try {
      const { data, error } = await supabase.rpc('agent_bottle_monitor')
      if (error) throw new Error(error.message)
      setRows(parseMonitorRows(data))
    } catch (err) {
      setMsg(friendlyError(err))
    }
    setLoading(false)
    setRefreshing(false)
  }, [])

  useEffect(() => {
    void load(false)
  }, [load])

  const sorted = useMemo(() => sortMonitorRows(rows), [rows])
  const counts = useMemo(() => summarizeMonitorCounts(sorted), [sorted])
  const silenceSummary = useMemo(() => summarizeSilenceAlerts(sorted), [sorted])
  const pausedHolding = useMemo(
    () => (sorted.length > 0 ? sorted[0].paused_holding : []),
    [sorted],
  )
  const pausedTotalBottles = useMemo(
    () => pausedHolding.reduce((sum, p) => sum + p.held, 0),
    [pausedHolding],
  )

  function toggleExpand(agentId: string) {
    setExpandedIds((prev) => {
      const next = new Set(prev)
      if (next.has(agentId)) next.delete(agentId)
      else next.add(agentId)
      return next
    })
  }

  return (
    <div className="space-y-4">
      <PageHeader
        title="ကိုယ်စားလှယ် ဗူးစောင့်ကြည့်ရန်"
        subtitle="ကိုယ်စားလှယ်အလိုက် ဗူးလည်ပတ်မှုနှင့် ပြန်ဝင်နှုန်း စစ်ဆေးချက်"
        action={
          <SecondaryButton
            size="sm"
            onClick={() => void load(true)}
            disabled={loading || refreshing}
          >
            {refreshing ? 'ဖတ်နေပါတယ်…' : 'ပြန်လည်ဖတ်ရန်'}
          </SecondaryButton>
        }
      />

      {msg && <Banner tone="red">{msg}</Banner>}

      {loading ? (
        <LoadingState />
      ) : sorted.length === 0 ? (
        <Card>
          <EmptyState text="စောင့်ကြည့်ရန် ကိုယ်စားလှယ် မရှိသေးပါ" />
        </Card>
      ) : (
        <>
          {/* Silence Alert top banner (hidden when no Urgent or Watch agents exist) */}
          {silenceSummary.hasAny && (
            <Banner tone={silenceSummary.urgent.length > 0 ? 'red' : 'amber'}>
              <div className="space-y-1.5">
                <p className="font-semibold">ရေမယူ/ဗူးမအပ် သတိပြုရန်</p>
                {silenceSummary.urgent.length > 0 && (
                  <ul className="space-y-1 text-xs">
                    {silenceSummary.urgent.map((u) => (
                      <li key={u.agent_id} className="flex flex-wrap items-center gap-1.5">
                        <span className="h-2 w-2 shrink-0 rounded-full bg-red-500" />
                        <Link
                          to={`/agents/${u.agent_id}`}
                          className="font-semibold underline decoration-current/40 underline-offset-2 hover:decoration-current"
                        >
                          {u.name}
                          {u.code ? ` (${u.code})` : ''}
                        </Link>
                        <span className="tabular-nums">— {u.op_days_silent} ရက်</span>
                      </li>
                    ))}
                  </ul>
                )}
                {silenceSummary.watchCount > 0 && (
                  <p className="text-xs font-medium tabular-nums">
                    စောင့်ကြည့်အဆင့်: {silenceSummary.watchCount.toLocaleString('en-US')} ဦး
                  </p>
                )}
              </div>
            </Banner>
          )}

          {/* Compact summary strip */}
          <Card>
            <div className="flex flex-wrap items-center justify-between gap-2">
              <div className="text-sm text-stone-600 dark:text-neutral-300">
                <span>ကိုယ်စားလှယ်များလက်ထဲ စုစုပေါင်း: </span>
                <span className="font-bold tabular-nums text-stone-900 dark:text-neutral-100">
                  {fmtQty(counts.totalHeld)}
                </span>
              </div>
              <div className="flex flex-wrap items-center gap-1.5 text-xs font-semibold tabular-nums">
                <span className="inline-flex items-center gap-1 rounded-full bg-red-100 px-2.5 py-1 text-red-800 dark:bg-red-950/60 dark:text-red-200">
                  <span className="h-2 w-2 rounded-full bg-red-500" />
                  <span>အမြန်စစ်ဆေးရန်</span>
                  <span>{counts.red}</span>
                </span>
                <span className="inline-flex items-center gap-1 rounded-full bg-amber-100 px-2.5 py-1 text-amber-900 dark:bg-amber-950/60 dark:text-amber-200">
                  <span className="h-2 w-2 rounded-full bg-amber-500" />
                  <span>စောင့်ကြည့်ရန်</span>
                  <span>{counts.yellow}</span>
                </span>
                <span className="inline-flex items-center gap-1 rounded-full bg-emerald-100 px-2.5 py-1 text-emerald-900 dark:bg-emerald-950/60 dark:text-emerald-200">
                  <span className="h-2 w-2 rounded-full bg-emerald-500" />
                  <span>ပုံမှန်</span>
                  <span>{counts.green}</span>
                </span>
                {counts.grey > 0 && (
                  <span className="inline-flex items-center gap-1 rounded-full bg-stone-200 px-2.5 py-1 text-stone-700 dark:bg-neutral-800 dark:text-neutral-300">
                    <span className="h-2 w-2 rounded-full bg-stone-500" />
                    <span>စုဆောင်းနေဆဲ</span>
                    <span>{counts.grey}</span>
                  </span>
                )}
              </div>
            </div>
          </Card>

          {/* Ranked agent cards */}
          <div className="grid grid-cols-1 gap-3 lg:grid-cols-2">
            {sorted.map((row) => {
              const expanded = expandedIds.has(row.agent_id)
              const cap = capacityChip(row.held, row.dep_bottles, row.capacity_pct)
              const sil = silenceChip(row.silence_level, row.silence_text)
              const depPct = depositBarPct(row.held, row.dep_bottles)
              return (
                <div
                  key={row.agent_id}
                  className={`overflow-hidden rounded-2xl border shadow-sm transition ${cardBorderCls(row.colour)}`}
                >
                  {/* Clickable card summary header + body */}
                  <button
                    type="button"
                    onClick={() => toggleExpand(row.agent_id)}
                    aria-expanded={expanded}
                    className="block w-full text-left focus:outline-none focus-visible:ring-2 focus-visible:ring-brand-500"
                  >
                    {/* Colour band header */}
                    <div
                      className={`flex items-center justify-between gap-2 px-4 py-3 ${headerBandCls(row.colour)}`}
                    >
                      <div className="min-w-0">
                        <div className="flex flex-wrap items-baseline gap-1.5">
                          <span className="truncate text-base font-bold">{row.name}</span>
                          {row.code && (
                            <span className="text-xs font-medium opacity-75">({row.code})</span>
                          )}
                        </div>
                        <span
                          className={`mt-1 inline-flex items-center rounded-full px-2 py-0.5 text-[11px] font-semibold ${badgeCls(row.colour)}`}
                        >
                          {colourLabel(row.colour)}
                        </span>
                      </div>
                      <div className="shrink-0 text-right">
                        <div className="text-2xl font-extrabold leading-none tabular-nums">
                          {row.eff_pct !== null ? `${row.eff_pct}%` : '—'}
                        </div>
                        <div className="mt-1 text-[11px] opacity-70">
                          {expanded ? 'ပိတ်ရန် ▲' : 'အသေးစိတ် ▼'}
                        </div>
                      </div>
                    </div>

                    {/* Core evidence body */}
                    <div className="space-y-2 px-4 py-3 text-sm">
                      {row.driver && (
                        <p className="font-medium text-stone-800 dark:text-neutral-100">
                          {row.driver}
                        </p>
                      )}

                      {/* Factual line */}
                      <div className="flex flex-wrap items-center gap-x-2 gap-y-1 text-xs text-stone-600 dark:text-neutral-400">
                        <span className="font-semibold tabular-nums text-stone-800 dark:text-neutral-200">
                          ကိုင်ထား {fmtQty(row.held)}
                        </span>
                        <span>·</span>
                        <span>
                          နောက်ဆုံး ပြန်အပ်{' '}
                          <span className="tabular-nums">
                            {row.last_return_date ?? 'မရှိသေး'}
                          </span>
                        </span>
                        {row.days_quiet !== null && row.days_quiet > 0 && (
                          <>
                            <span>·</span>
                            <span className="tabular-nums">{row.days_quiet} ရက်</span>
                          </>
                        )}
                      </div>

                      {/* Separate factual chips (silence + deposit capacity, strictly outside %) */}
                      {(sil || cap) && (
                        <div className="flex flex-wrap items-center gap-1.5">
                          {sil && (
                            <span
                              className={`inline-flex items-center gap-1 rounded-full border px-2.5 py-0.5 text-xs font-semibold tabular-nums ${
                                sil.level === 'URGENT'
                                  ? 'border-red-400 bg-red-100 text-red-900 dark:border-red-700 dark:bg-red-950/60 dark:text-red-200'
                                  : 'border-amber-400 bg-amber-100 text-amber-950 dark:border-amber-700 dark:bg-amber-950/60 dark:text-amber-200'
                              }`}
                            >
                              <span
                                className={`h-1.5 w-1.5 rounded-full ${
                                  sil.level === 'URGENT' ? 'bg-red-500' : 'bg-amber-500'
                                }`}
                              />
                              <span>{sil.text}</span>
                            </span>
                          )}
                          {cap && (
                            <span
                              className={`inline-flex items-center gap-1 rounded-full border px-2.5 py-0.5 text-xs font-semibold tabular-nums ${
                                cap.kind === 'full'
                                  ? 'border-amber-400 bg-amber-100 text-amber-950 dark:border-amber-700 dark:bg-amber-950/60 dark:text-amber-200'
                                  : 'border-stone-300 bg-stone-100 text-stone-800 dark:border-neutral-700 dark:bg-neutral-800 dark:text-neutral-200'
                              }`}
                            >
                              <span>{cap.title}</span>
                              <span>{cap.ratioText}</span>
                            </span>
                          )}
                        </div>
                      )}

                      {/* GREY factual card extras: deposit bar + since-start totals */}
                      {row.colour === 'GREY' && (
                        <div className="space-y-2 rounded-xl border border-stone-200/80 bg-stone-50/80 p-2.5 text-xs dark:border-neutral-800 dark:bg-neutral-950/50">
                          <div>
                            <div className="flex items-center justify-between text-stone-600 dark:text-neutral-300">
                              <span>အပေါင်ကာကွယ်မှု</span>
                              <span className="font-semibold tabular-nums">
                                {row.dep_bottles > 0
                                  ? `${row.held.toLocaleString('en-US')} / ${row.dep_bottles.toLocaleString('en-US')} ဗူး (${Math.round((row.held / row.dep_bottles) * 100)}%)`
                                  : 'အပေါင် မရှိ'}
                              </span>
                            </div>
                            {row.dep_bottles > 0 && (
                              <div className="mt-1 h-1.5 w-full overflow-hidden rounded-full bg-stone-200 dark:bg-neutral-800">
                                <div
                                  className={`h-full rounded-full ${
                                    depPct >= 90 ? 'bg-amber-500' : 'bg-brand-500'
                                  }`}
                                  style={{ width: `${depPct}%` }}
                                />
                              </div>
                            )}
                          </div>
                          <div className="flex flex-wrap items-center justify-between gap-2 text-stone-600 dark:text-neutral-400">
                            <span className="tabular-nums">
                              စုစုပေါင်း ပို့ {fmtQty(row.total_delivered)} · ပြန်{' '}
                              {fmtQty(row.total_returned)}
                            </span>
                            {row.age_days !== null && row.age_days < 42 && (
                              <span className="tabular-nums text-[11px]">
                                ဒေတာ {row.age_days} / 42 ရက်
                              </span>
                            )}
                          </div>
                        </div>
                      )}
                    </div>
                  </button>

                  {/* Expandable 4-week breakdown + sub-score rows + AgentDetail link */}
                  {expanded && (
                    <div className="space-y-3 border-t border-stone-200/80 bg-stone-50/70 px-4 py-3 text-xs dark:border-neutral-800 dark:bg-neutral-950/40">
                      {/* 4-week breakdown from weeks jsonb */}
                      <div>
                        <div className="mb-1.5 font-semibold text-stone-700 dark:text-neutral-300">
                          အပတ်စဉ် မှတ်တမ်း (၄ ပတ်)
                        </div>
                        <div className="grid grid-cols-2 gap-1.5 sm:grid-cols-4">
                          {row.weeks.map((w) => (
                            <div
                              key={w.date}
                              className="flex items-center justify-between rounded-lg border border-stone-200/80 bg-white px-2.5 py-1.5 dark:border-neutral-800 dark:bg-neutral-900"
                            >
                              <span className="tabular-nums text-[11px] text-stone-500 dark:text-neutral-400">
                                {w.date.slice(5)}
                              </span>
                              <span className="inline-flex items-center gap-1 font-semibold tabular-nums text-stone-800 dark:text-neutral-100">
                                <span className={`h-2 w-2 rounded-full ${dotCls(w.colour)}`} />
                                {w.pct !== null ? `${w.pct}%` : '—'}
                              </span>
                            </div>
                          ))}
                        </div>
                      </div>

                      {/* Raw sub-score rows + cycle context */}
                      <div className="grid grid-cols-3 gap-1.5">
                        <div className="rounded-lg border border-stone-200/80 bg-white px-2.5 py-1.5 dark:border-neutral-800 dark:bg-neutral-900">
                          <div className="text-[11px] text-stone-500 dark:text-neutral-400">
                            တက်နှုန်း (S_drift)
                          </div>
                          <div className="mt-0.5 font-bold tabular-nums text-stone-900 dark:text-neutral-100">
                            {fmtSubScore(row.s_drift)}
                          </div>
                        </div>
                        <div className="rounded-lg border border-stone-200/80 bg-white px-2.5 py-1.5 dark:border-neutral-800 dark:bg-neutral-900">
                          <div className="text-[11px] text-stone-500 dark:text-neutral-400">
                            ကပ်ကျန် (S_float)
                          </div>
                          <div className="mt-0.5 font-bold tabular-nums text-stone-900 dark:text-neutral-100">
                            {fmtSubScore(row.s_float)}
                          </div>
                        </div>
                        <div className="rounded-lg border border-stone-200/80 bg-white px-2.5 py-1.5 dark:border-neutral-800 dark:bg-neutral-900">
                          <div className="text-[11px] text-stone-500 dark:text-neutral-400">
                            ပြန်အပ် (S_quiet)
                          </div>
                          <div className="mt-0.5 font-bold tabular-nums text-stone-900 dark:text-neutral-100">
                            {fmtSubScore(row.s_quiet)}
                          </div>
                        </div>
                      </div>

                      <div className="flex flex-wrap items-center justify-between gap-2 pt-1 text-[11px] text-stone-500 dark:text-neutral-400">
                        <span className="tabular-nums">
                          ၂၈ ရက် ပို့ {fmtQty(row.d_28)} · ၇ ရက် ကြမ်းခင်း{' '}
                          {row.h_floor !== null ? fmtQty(row.h_floor) : '—'}
                        </span>
                        <Link
                          to={`/agents/${row.agent_id}`}
                          className={`${btnSecondaryCls} min-h-[36px] px-3 py-1.5 text-xs`}
                        >
                          အသေးစိတ်ကြည့်ရန် →
                        </Link>
                      </div>
                    </div>
                  )}
                </div>
              )
            })}
          </div>

          {/* Paused-agent collapsed footer (rendered ONLY when count > 0) */}
          {pausedHolding.length > 0 && (
            <Card>
              <button
                type="button"
                onClick={() => setPausedOpen((v) => !v)}
                aria-expanded={pausedOpen}
                className="flex w-full items-center justify-between gap-2 text-left text-sm font-semibold text-stone-800 dark:text-neutral-100"
              >
                <span>
                  ရပ်ထားသော ကိုယ်စားလှယ်များ ({pausedHolding.length.toLocaleString('en-US')} ဦး ·{' '}
                  {fmtQty(pausedTotalBottles)})
                </span>
                <span className="text-xs font-normal text-stone-500 dark:text-neutral-400">
                  {pausedOpen ? 'ပိတ်ရန် ▲' : 'ကြည့်ရန် ▼'}
                </span>
              </button>
              {pausedOpen && (
                <ul className="mt-3 divide-y divide-stone-200/80 text-sm dark:divide-neutral-800">
                  {pausedHolding.map((p) => (
                    <li key={p.id} className="flex items-center justify-between gap-2 py-2">
                      <div className="min-w-0 truncate">
                        <Link
                          to={`/agents/${p.id}`}
                          className="font-medium text-brand-700 hover:underline dark:text-brand-300"
                        >
                          {p.name}
                        </Link>
                        {p.code && (
                          <span className="ml-1.5 text-xs text-stone-500 dark:text-neutral-400">
                            ({p.code})
                          </span>
                        )}
                      </div>
                      <span className="shrink-0 font-semibold tabular-nums text-amber-800 dark:text-amber-300">
                        {fmtQty(p.held)}
                      </span>
                    </li>
                  ))}
                </ul>
              )}
            </Card>
          )}

          <p className="px-1 text-xs text-stone-500 dark:text-neutral-400">
            မှတ်ချက် — အနီ/အဝါ ပြခြင်းသည် စစ်ဆေးရန် အချက်ပြခြင်းသာဖြစ်ပြီး ဆိုင်ဘက်ကျန်ဗူး၊ မမှတ်မိသော ပျက်စီးဗူး သို့မဟုတ် ရေတွက်မှားမှုများကြောင့်လည်း ဖြစ်နိုင်ပါသည်။
          </p>
        </>
      )}
    </div>
  )
}
