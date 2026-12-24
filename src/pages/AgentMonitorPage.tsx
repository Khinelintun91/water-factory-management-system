import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { Link } from 'react-router-dom'
import {
  AlertTriangle,
  ChevronDown,
  ChevronRight,
  ChevronUp,
  Clock,
  Info,
  PauseCircle,
  RefreshCw,
  Search,
  X,
} from 'lucide-react'
import { supabase } from '../lib/supabase'
import { friendlyError } from '../lib/friendlyError'
import { todayYangon } from '../lib/types'
import { ICON_STROKE, WaterBottle20LIcon } from '../components/icons'
import {
  capacityChip,
  colourLabel,
  daysSinceDateYmd,
  depositBarPct,
  filterMonitorRows,
  parseMonitorRows,
  parsePausedHolders,
  silenceChip,
  sortMonitorRows,
  summarizeMonitorCounts,
  summarizeSilenceAlerts,
  totalHeldWithPaused,
  type AgentMonitorRow,
  type MonitorColour,
  type MonitorFilter,
  type PausedHolder,
} from '../lib/agentMonitor'
import {
  Banner,
  Card,
  EmptyState,
  LoadingState,
  PageHeader,
  SecondaryButton,
  btnSecondaryCls,
  inputCls,
} from '../components/ui'

function cardBorderCls(colour: MonitorColour): string {
  switch (colour) {
    case 'RED':
      return 'glass-surface border-red-300/85 dark:border-red-500/40'
    case 'YELLOW':
      return 'glass-surface border-amber-300/85 dark:border-amber-500/40'
    case 'GREEN':
      return 'glass-surface border-emerald-300/75 dark:border-emerald-500/35'
    case 'GREY':
      return 'glass-surface border-slate-200/90 dark:border-sky-300/18'
  }
}

function headerBandCls(colour: MonitorColour): string {
  switch (colour) {
    case 'RED':
      return 'bg-red-50/85 text-red-950 dark:bg-red-950/45 dark:text-red-100'
    case 'YELLOW':
      return 'bg-amber-50/85 text-amber-950 dark:bg-amber-950/45 dark:text-amber-100'
    case 'GREEN':
      return 'bg-emerald-50/80 text-emerald-950 dark:bg-emerald-950/40 dark:text-emerald-100'
    case 'GREY':
      return 'bg-slate-100/85 text-slate-800 dark:bg-slate-800/65 dark:text-sky-100'
  }
}

function badgeCls(colour: MonitorColour): string {
  switch (colour) {
    case 'RED':
      return 'bg-red-600 text-white dark:bg-red-500'
    case 'YELLOW':
      return 'bg-amber-500 text-white dark:bg-amber-400 dark:text-slate-950'
    case 'GREEN':
      return 'bg-emerald-600 text-white dark:bg-emerald-500 dark:text-slate-950'
    case 'GREY':
      return 'bg-slate-500 text-white dark:bg-slate-600'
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
      return 'bg-slate-400 dark:bg-sky-300/60'
  }
}

function fmtSubScore(v: number | null): string {
  return v === null ? '—' : `${v}%`
}

function fmtNum(n: number): string {
  return n.toLocaleString('en-US')
}

export default function AgentMonitorPage() {
  const [todayYmd, setTodayYmd] = useState<string>(() => todayYangon())
  const [rows, setRows] = useState<AgentMonitorRow[]>([])
  const [pausedFallback, setPausedFallback] = useState<PausedHolder[]>([])
  const [lastFactoryDate, setLastFactoryDate] = useState<string | null>(null)
  const [loading, setLoading] = useState(true)
  const [refreshing, setRefreshing] = useState(false)
  const [hasLoadedOnce, setHasLoadedOnce] = useState(false)
  const [loadError, setLoadError] = useState<string | null>(null)
  const [statusFilter, setStatusFilter] = useState<MonitorFilter>('ALL')
  const [searchQuery, setSearchQuery] = useState('')
  const [expandedIds, setExpandedIds] = useState<Set<string>>(() => new Set())
  const [pausedOpen, setPausedOpen] = useState(false)

  const loadSeqRef = useRef(0)
  const mountedRef = useRef(true)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  const load = useCallback(async (isRefresh = false) => {
    const seq = ++loadSeqRef.current
    if (isRefresh) setRefreshing(true)
    else setLoading(true)
    setLoadError(null)
    try {
      const [monRes, lastOpRes] = await Promise.all([
        supabase.rpc('agent_bottle_monitor'),
        supabase
          .from('daily_entries')
          .select('entry_date')
          .order('entry_date', { ascending: false })
          .limit(1),
      ])
      if (!mountedRef.current || seq !== loadSeqRef.current) return
      if (monRes.error) throw new Error(monRes.error.message)

      const parsed = parseMonitorRows(monRes.data)

      // M2 (Q1=A): When 0 active agents exist, agent_bottle_monitor() returns 0 rows,
      // so query agent_monitor_paused_holding() to ensure paused bottle holders never vanish.
      let fallbackPaused: PausedHolder[] = []
      if (parsed.length === 0) {
        const pausedRes = await supabase.rpc('agent_monitor_paused_holding')
        if (!mountedRef.current || seq !== loadSeqRef.current) return
        if (pausedRes.error) throw new Error(pausedRes.error.message)
        fallbackPaused = parsePausedHolders(pausedRes.data)
      }

      const lastRow =
        !lastOpRes.error && Array.isArray(lastOpRes.data)
          ? (lastOpRes.data[0] as { entry_date?: string } | undefined)
          : undefined

      setRows(parsed)
      setPausedFallback(fallbackPaused)
      setLastFactoryDate(typeof lastRow?.entry_date === 'string' ? lastRow.entry_date : null)
      setHasLoadedOnce(true)
    } catch (err) {
      if (!mountedRef.current || seq !== loadSeqRef.current) return
      setLoadError(friendlyError(err))
    }
    if (mountedRef.current && seq === loadSeqRef.current) {
      setLoading(false)
      setRefreshing(false)
    }
  }, [])

  useEffect(() => {
    void load(false)
  }, [load])

  // M4: Yangon midnight calendar rollover on focus / visibility restore
  useEffect(() => {
    const checkRollover = () => {
      if (document.visibilityState === 'hidden') return
      const next = todayYangon()
      if (next !== todayYmd) {
        setTodayYmd(next)
        void load(true)
      }
    }
    window.addEventListener('focus', checkRollover)
    document.addEventListener('visibilitychange', checkRollover)
    return () => {
      window.removeEventListener('focus', checkRollover)
      document.removeEventListener('visibilitychange', checkRollover)
    }
  }, [todayYmd, load])

  const sorted = useMemo(() => sortMonitorRows(rows), [rows])
  const counts = useMemo(() => summarizeMonitorCounts(sorted), [sorted])
  const silenceSummary = useMemo(() => summarizeSilenceAlerts(sorted), [sorted])
  const pausedHolding = useMemo(
    () => (sorted.length > 0 ? sorted[0].paused_holding : pausedFallback),
    [sorted, pausedFallback],
  )
  const heldTotals = useMemo(
    () => totalHeldWithPaused(counts.totalHeld, pausedHolding),
    [counts.totalHeld, pausedHolding],
  )
  const factoryQuietDays = useMemo(
    () => daysSinceDateYmd(lastFactoryDate, todayYmd),
    [lastFactoryDate, todayYmd],
  )
  const filtered = useMemo(
    () => filterMonitorRows(sorted, statusFilter, searchQuery),
    [sorted, statusFilter, searchQuery],
  )

  const hasFilterActive = statusFilter !== 'ALL' || searchQuery.trim().length > 0

  function toggleExpand(agentId: string) {
    setExpandedIds((prev) => {
      const next = new Set(prev)
      if (next.has(agentId)) next.delete(agentId)
      else next.add(agentId)
      return next
    })
  }

  function toggleStatusFilter(next: MonitorFilter) {
    setStatusFilter((prev) => (prev === next ? 'ALL' : next))
  }

  const filterPillBase =
    'inline-flex min-h-[44px] items-center gap-1.5 rounded-full border px-3 py-1.5 text-xs font-semibold tabular-nums transition active:scale-[0.98]'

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
            <RefreshCw
              className={`h-4 w-4 shrink-0 ${refreshing ? 'animate-spin' : ''}`}
              strokeWidth={ICON_STROKE}
              aria-hidden="true"
            />
            <span>{refreshing ? 'ဖတ်နေပါတယ်…' : 'ပြန်လည်ဖတ်ရန်'}</span>
          </SecondaryButton>
        }
      />

      {/* M4: Honest error handling — refresh error keeps snapshot visible with Retry */}
      {loadError && hasLoadedOnce && (
        <Banner tone="red">
          <div className="flex flex-wrap items-center justify-between gap-2">
            <div className="flex items-start gap-2">
              <AlertTriangle
                className="mt-1 h-4 w-4 shrink-0"
                strokeWidth={ICON_STROKE}
                aria-hidden="true"
              />
              <span>{loadError}</span>
            </div>
            <SecondaryButton
              size="sm"
              onClick={() => void load(true)}
              disabled={refreshing}
            >
              ပြန်စမ်းမည်
            </SecondaryButton>
          </div>
        </Banner>
      )}

      {loading ? (
        <LoadingState />
      ) : loadError && !hasLoadedOnce ? (
        /* M4: Initial load failure — NEVER show misleading EmptyState */
        <Card className="border-red-300/85 bg-red-50/80 dark:border-red-500/40 dark:bg-red-950/40">
          <div className="flex flex-col items-start gap-3 sm:flex-row sm:items-center sm:justify-between">
            <div className="flex items-start gap-2.5 text-sm text-red-900 dark:text-red-100">
              <AlertTriangle
                className="mt-1 h-5 w-5 shrink-0 text-red-600 dark:text-red-400"
                strokeWidth={ICON_STROKE}
                aria-hidden="true"
              />
              <div className="space-y-1">
                <p className="font-semibold">စောင့်ကြည့်စာရင်း ဖတ်လို့မရပါ</p>
                <p className="text-xs text-red-800/90 dark:text-red-200/90">{loadError}</p>
              </div>
            </div>
            <SecondaryButton size="sm" onClick={() => void load(false)}>
              ပြန်စမ်းမည်
            </SecondaryButton>
          </div>
        </Card>
      ) : sorted.length === 0 && pausedHolding.length === 0 ? (
        <Card>
          <EmptyState text="စောင့်ကြည့်ရန် ကိုယ်စားလှယ် မရှိသေးပါ" />
        </Card>
      ) : (
        <>
          {/* Q2=A (M5): Contextual banner when factory has had >= 7 quiet calendar days */}
          {factoryQuietDays !== null && factoryQuietDays >= 7 && sorted.length > 0 && (
            <Banner tone="amber">
              <div className="flex items-start gap-2.5">
                <Clock
                  className="mt-1 h-4 w-4 shrink-0"
                  strokeWidth={ICON_STROKE}
                  aria-hidden="true"
                />
                <div className="space-y-1 text-xs">
                  <p className="text-sm font-semibold">စက်ရုံ လည်ပတ်မှု ရပ်နားထားသည်</p>
                  <p className="tabular-nums">
                    <span>နောက်ဆုံး မှတ်တမ်းသွင်းရက်:</span>{' '}
                    <span className="font-semibold">{lastFactoryDate}</span>{' '}
                    <span>({fmtNum(factoryQuietDays)}</span> <span>ရက်</span>{' '}
                    <span>ကြာပြီ</span>
                    <span>)</span>
                  </p>
                  <p className="opacity-90">
                    စက်ရုံပိတ်ရက်ကြာနေပါက ရက်ပြက္ခဒိန်အခြေခံ အနီ/အဝါ ရမှတ်များ ကျဆင်းနိုင်ပြီး
                    ရေမယူ/ဗူးမအပ် သတိပေးချက်ကသာ စက်ရုံလည်ပတ်ရက်အလိုက် တိကျစွာ တွက်ချက်ထားပါသည်။
                  </p>
                </div>
              </div>
            </Banner>
          )}

          {/* Silence Alert top banner (hidden when no Urgent or Watch agents exist) */}
          {silenceSummary.hasAny && (
            <Banner tone={silenceSummary.urgent.length > 0 ? 'red' : 'amber'}>
              <div className="space-y-2">
                <div className="flex items-center gap-2 font-semibold">
                  <AlertTriangle
                    className="h-4 w-4 shrink-0"
                    strokeWidth={ICON_STROKE}
                    aria-hidden="true"
                  />
                  <span>ရေမယူ/ဗူးမအပ် သတိပြုရန်</span>
                </div>
                {silenceSummary.urgent.length > 0 && (
                  <ul className="space-y-1.5 text-xs">
                    {silenceSummary.urgent.map((u) => (
                      <li key={u.agent_id}>
                        <Link
                          to={`/agents/${u.agent_id}`}
                          className="flex min-h-[44px] flex-wrap items-center justify-between gap-2 rounded-xl border border-red-300/60 bg-white/70 px-3 py-2 transition hover:bg-white/95 dark:border-red-500/35 dark:bg-slate-900/55 dark:hover:bg-slate-900/80"
                        >
                          <span className="inline-flex min-w-0 flex-wrap items-center gap-1.5">
                            <span className="h-2 w-2 shrink-0 rounded-full bg-red-500" />
                            <span className="font-semibold">
                              {u.name}
                              {u.code ? ` (${u.code})` : ''}
                            </span>
                            <span className="tabular-nums opacity-85">— {u.silence_text}</span>
                          </span>
                          <ChevronRight
                            className="h-4 w-4 shrink-0 opacity-70"
                            strokeWidth={ICON_STROKE}
                            aria-hidden="true"
                          />
                        </Link>
                      </li>
                    ))}
                  </ul>
                )}
                {silenceSummary.watchCount > 0 && (
                  <p className="text-xs font-medium tabular-nums">
                    <span>စောင့်ကြည့်အဆင့်:</span>{' '}
                    <span>{fmtNum(silenceSummary.watchCount)}</span> <span>ဦး</span>
                  </p>
                )}
              </div>
            </Banner>
          )}

          {/* M3 + Q3=A (M7): Grand total parity strip + interactive filter chips + search */}
          <Card>
            <div className="space-y-3">
              <div className="flex flex-wrap items-center justify-between gap-2">
                <div className="flex items-center gap-2.5 text-sm text-slate-600 dark:text-sky-100/80">
                  <span className="flex h-9 w-9 shrink-0 items-center justify-center rounded-xl bg-sky-500/12 text-sky-700 dark:bg-sky-400/15 dark:text-sky-300">
                    <WaterBottle20LIcon className="h-5 w-5" />
                  </span>
                  <div className="space-y-1">
                    <div>
                      <span>ကိုယ်စားလှယ်များလက်ထဲ စုစုပေါင်း:</span>{' '}
                      <span className="font-bold tabular-nums text-slate-900 dark:text-sky-50">
                        {fmtNum(heldTotals.total)}
                      </span>{' '}
                      <span className="font-bold text-slate-900 dark:text-sky-50">ဗူး</span>
                    </div>
                    {heldTotals.paused > 0 && (
                      <div className="text-xs tabular-nums text-slate-500 dark:text-sky-200/70">
                        <span>လက်ရှိ</span> {fmtNum(heldTotals.active)} <span>ဗူး</span> ·{' '}
                        <span>ရပ်ထား</span> {fmtNum(heldTotals.paused)} <span>ဗူး</span>
                      </div>
                    )}
                  </div>
                </div>
              </div>

              {sorted.length > 0 && (
                <>
                  {/* Interactive status filter chips (>= 44px touch targets) */}
                  <div
                    role="group"
                    aria-label="အခြေအနေ စစ်ထုတ်ရန်"
                    className="flex flex-wrap items-center gap-2"
                  >
                    <button
                      type="button"
                      aria-pressed={statusFilter === 'ALL'}
                      onClick={() => setStatusFilter('ALL')}
                      className={`${filterPillBase} ${
                        statusFilter === 'ALL'
                          ? 'brand-gradient border-transparent text-white shadow-sm'
                          : 'border-slate-200/90 bg-white/75 text-slate-700 hover:bg-white dark:border-sky-300/20 dark:bg-slate-900/50 dark:text-sky-100 dark:hover:bg-slate-800/70'
                      }`}
                    >
                      <span>အားလုံး</span>
                      <span>{fmtNum(sorted.length)}</span>
                    </button>

                    {silenceSummary.urgent.length > 0 && (
                      <button
                        type="button"
                        aria-pressed={statusFilter === 'URGENT_SILENCE'}
                        onClick={() => toggleStatusFilter('URGENT_SILENCE')}
                        className={`${filterPillBase} ${
                          statusFilter === 'URGENT_SILENCE'
                            ? 'border-red-600 bg-red-600 text-white shadow-sm dark:border-red-500 dark:bg-red-500'
                            : 'border-red-300/80 bg-red-50/90 text-red-900 hover:bg-red-100/90 dark:border-red-500/40 dark:bg-red-950/55 dark:text-red-200'
                        }`}
                      >
                        <AlertTriangle
                          className="h-3.5 w-3.5 shrink-0"
                          strokeWidth={ICON_STROKE}
                          aria-hidden="true"
                        />
                        <span>အရေးပေါ်တိတ်ဆိတ်</span>
                        <span>{fmtNum(silenceSummary.urgent.length)}</span>
                      </button>
                    )}

                    <button
                      type="button"
                      aria-pressed={statusFilter === 'RED'}
                      onClick={() => toggleStatusFilter('RED')}
                      className={`${filterPillBase} ${
                        statusFilter === 'RED'
                          ? 'border-red-600 bg-red-600 text-white shadow-sm dark:border-red-500 dark:bg-red-500'
                          : 'border-red-200/90 bg-red-50/85 text-red-800 hover:bg-red-100/85 dark:border-red-500/35 dark:bg-red-950/50 dark:text-red-200'
                      }`}
                    >
                      <span
                        className={`h-2 w-2 rounded-full ${
                          statusFilter === 'RED' ? 'bg-white' : 'bg-red-500'
                        }`}
                      />
                      <span>အမြန်စစ်ဆေးရန်</span>
                      <span>{fmtNum(counts.red)}</span>
                    </button>

                    <button
                      type="button"
                      aria-pressed={statusFilter === 'YELLOW'}
                      onClick={() => toggleStatusFilter('YELLOW')}
                      className={`${filterPillBase} ${
                        statusFilter === 'YELLOW'
                          ? 'border-amber-500 bg-amber-500 text-white shadow-sm dark:border-amber-400 dark:bg-amber-400 dark:text-slate-950'
                          : 'border-amber-200/90 bg-amber-50/85 text-amber-900 hover:bg-amber-100/85 dark:border-amber-500/35 dark:bg-amber-950/50 dark:text-amber-200'
                      }`}
                    >
                      <span
                        className={`h-2 w-2 rounded-full ${
                          statusFilter === 'YELLOW' ? 'bg-white dark:bg-slate-950' : 'bg-amber-500'
                        }`}
                      />
                      <span>စောင့်ကြည့်ရန်</span>
                      <span>{fmtNum(counts.yellow)}</span>
                    </button>

                    <button
                      type="button"
                      aria-pressed={statusFilter === 'GREEN'}
                      onClick={() => toggleStatusFilter('GREEN')}
                      className={`${filterPillBase} ${
                        statusFilter === 'GREEN'
                          ? 'border-emerald-600 bg-emerald-600 text-white shadow-sm dark:border-emerald-500 dark:bg-emerald-500 dark:text-slate-950'
                          : 'border-emerald-200/90 bg-emerald-50/85 text-emerald-900 hover:bg-emerald-100/85 dark:border-emerald-500/35 dark:bg-emerald-950/50 dark:text-emerald-200'
                      }`}
                    >
                      <span
                        className={`h-2 w-2 rounded-full ${
                          statusFilter === 'GREEN' ? 'bg-white dark:bg-slate-950' : 'bg-emerald-500'
                        }`}
                      />
                      <span>ပုံမှန်</span>
                      <span>{fmtNum(counts.green)}</span>
                    </button>

                    {counts.grey > 0 && (
                      <button
                        type="button"
                        aria-pressed={statusFilter === 'GREY'}
                        onClick={() => toggleStatusFilter('GREY')}
                        className={`${filterPillBase} ${
                          statusFilter === 'GREY'
                            ? 'border-slate-600 bg-slate-600 text-white shadow-sm dark:border-slate-500 dark:bg-slate-500'
                            : 'border-slate-200/90 bg-slate-100/85 text-slate-700 hover:bg-slate-200/85 dark:border-sky-300/20 dark:bg-slate-800/70 dark:text-sky-100'
                        }`}
                      >
                        <span
                          className={`h-2 w-2 rounded-full ${
                            statusFilter === 'GREY' ? 'bg-white' : 'bg-slate-500'
                          }`}
                        />
                        <span>စုဆောင်းနေဆဲ</span>
                        <span>{fmtNum(counts.grey)}</span>
                      </button>
                    )}
                  </div>

                  {/* Search input */}
                  <div className="relative">
                    <Search
                      className="pointer-events-none absolute left-3.5 top-1/2 h-4 w-4 -translate-y-1/2 text-slate-400 dark:text-sky-300/60"
                      strokeWidth={ICON_STROKE}
                      aria-hidden="true"
                    />
                    <input
                      type="search"
                      value={searchQuery}
                      onChange={(e) => setSearchQuery(e.target.value)}
                      placeholder="ကိုယ်စားလှယ် အမည် သို့မဟုတ် ကုဒ်ဖြင့် ရှာရန်…"
                      aria-label="ကိုယ်စားလှယ် ရှာရန်"
                      className={`${inputCls} min-h-[44px] pl-10 pr-12`}
                    />
                    {searchQuery && (
                      <button
                        type="button"
                        onClick={() => setSearchQuery('')}
                        aria-label="ရှာဖွေမှု ရှင်းရန်"
                        className="absolute right-1 top-1/2 flex h-11 w-11 -translate-y-1/2 items-center justify-center rounded-xl text-slate-500 transition hover:bg-slate-200/60 hover:text-slate-800 dark:text-sky-200/75 dark:hover:bg-slate-700/60 dark:hover:text-sky-50"
                      >
                        <X className="h-4 w-4" strokeWidth={ICON_STROKE} aria-hidden="true" />
                      </button>
                    )}
                  </div>
                </>
              )}
            </div>
          </Card>

          {/* Ranked active agent cards (or filter-empty / zero-active notice) */}
          {sorted.length === 0 ? (
            <Card>
              <div className="flex items-start gap-2.5 text-sm text-slate-700 dark:text-sky-100/85">
                <Info
                  className="mt-1 h-4 w-4 shrink-0 text-sky-600 dark:text-sky-400"
                  strokeWidth={ICON_STROKE}
                  aria-hidden="true"
                />
                <span>
                  လက်ရှိ လည်ပတ်နေသော ကိုယ်စားလှယ် မရှိသေးပါ — အောက်တွင် ဗူးကိုင်ထားဆဲ ရပ်ထားသော
                  ကိုယ်စားလှယ်များကို စစ်ဆေးနိုင်ပါသည်။
                </span>
              </div>
            </Card>
          ) : filtered.length === 0 ? (
            <Card>
              <div className="flex flex-col items-center gap-3 py-4 text-center">
                <p className="text-sm text-slate-600 dark:text-sky-200/75">
                  ရှာဖွေမှုနှင့် ကိုက်ညီသော ကိုယ်စားလှယ် မတွေ့ပါ
                </p>
                {hasFilterActive && (
                  <SecondaryButton
                    size="sm"
                    onClick={() => {
                      setStatusFilter('ALL')
                      setSearchQuery('')
                    }}
                  >
                    စစ်ထုတ်မှု ရှင်းရန်
                  </SecondaryButton>
                )}
              </div>
            </Card>
          ) : (
            <div className="grid grid-cols-1 gap-3 lg:grid-cols-2">
              {filtered.map((row) => {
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
                      className="block min-h-[44px] w-full text-left focus:outline-none focus-visible:ring-2 focus-visible:ring-brand-500"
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
                            className={`mt-1 inline-flex items-center rounded-full px-2.5 py-0.5 text-xs font-semibold ${badgeCls(row.colour)}`}
                          >
                            {colourLabel(row.colour)}
                          </span>
                        </div>
                        <div className="shrink-0 text-right">
                          <div className="text-2xl font-extrabold leading-none tabular-nums">
                            {row.eff_pct !== null ? `${row.eff_pct}%` : '—'}
                          </div>
                          <div className="mt-1 inline-flex items-center gap-1 text-xs opacity-75">
                            <span>{expanded ? 'ပိတ်ရန်' : 'အသေးစိတ်'}</span>
                            {expanded ? (
                              <ChevronUp
                                className="h-3.5 w-3.5 shrink-0"
                                strokeWidth={ICON_STROKE}
                                aria-hidden="true"
                              />
                            ) : (
                              <ChevronDown
                                className="h-3.5 w-3.5 shrink-0"
                                strokeWidth={ICON_STROKE}
                                aria-hidden="true"
                              />
                            )}
                          </div>
                        </div>
                      </div>

                      {/* Core evidence body */}
                      <div className="space-y-2 px-4 py-3 text-sm">
                        {row.driver && (
                          <p className="font-medium text-slate-800 dark:text-sky-50">
                            {row.driver}
                          </p>
                        )}

                        {/* Factual line */}
                        <div className="flex flex-wrap items-center gap-x-2 gap-y-1 text-xs text-slate-600 dark:text-sky-200/75">
                          <span className="font-semibold tabular-nums text-slate-900 dark:text-sky-50">
                            <span>ကိုင်ထား</span> {fmtNum(row.held)} <span>ဗူး</span>
                          </span>
                          <span>·</span>
                          <span>
                            <span>နောက်ဆုံး ပြန်အပ်</span>{' '}
                            <span className="tabular-nums">
                              {row.last_return_date ?? 'မရှိသေး'}
                            </span>
                          </span>
                          {row.days_quiet !== null && row.days_quiet > 0 && (
                            <>
                              <span>·</span>
                              <span className="tabular-nums">
                                {fmtNum(row.days_quiet)} <span>ရက်</span>
                              </span>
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
                                    ? 'border-red-400/90 bg-red-100/90 text-red-900 dark:border-red-500/50 dark:bg-red-950/60 dark:text-red-200'
                                    : 'border-amber-400/90 bg-amber-100/90 text-amber-950 dark:border-amber-500/50 dark:bg-amber-950/60 dark:text-amber-200'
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
                                    ? 'border-amber-400/90 bg-amber-100/90 text-amber-950 dark:border-amber-500/50 dark:bg-amber-950/60 dark:text-amber-200'
                                    : 'border-slate-300/90 bg-slate-100/85 text-slate-800 dark:border-sky-300/20 dark:bg-slate-800/75 dark:text-sky-100'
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
                          <div className="space-y-2 rounded-xl border border-slate-200/80 bg-white/65 p-2.5 text-xs dark:border-sky-300/15 dark:bg-slate-900/55">
                            <div>
                              <div className="flex items-center justify-between gap-2 text-slate-600 dark:text-sky-100/80">
                                <span>အပေါင်ကာကွယ်မှု</span>
                                <span className="font-semibold tabular-nums">
                                  {row.dep_bottles > 0 ? (
                                    <>
                                      {fmtNum(row.held)} / {fmtNum(row.dep_bottles)}{' '}
                                      <span>ဗူး</span> (
                                      {Math.round((row.held / row.dep_bottles) * 100)}%)
                                    </>
                                  ) : (
                                    <span>အပေါင် မရှိ</span>
                                  )}
                                </span>
                              </div>
                              {row.dep_bottles > 0 && (
                                <div className="mt-1 h-1.5 w-full overflow-hidden rounded-full bg-slate-200/90 dark:bg-slate-800">
                                  <div
                                    className={`h-full rounded-full ${
                                      depPct >= 90 ? 'bg-amber-500' : 'bg-brand-500'
                                    }`}
                                    style={{ width: `${depPct}%` }}
                                  />
                                </div>
                              )}
                            </div>
                            <div className="flex flex-wrap items-center justify-between gap-2 text-slate-600 dark:text-sky-200/75">
                              <span className="tabular-nums">
                                <span>စုစုပေါင်း ပို့</span> {fmtNum(row.total_delivered)}{' '}
                                <span>ဗူး</span> · <span>ပြန်</span>{' '}
                                {fmtNum(row.total_returned)} <span>ဗူး</span>
                              </span>
                              {row.age_days !== null && row.age_days < 42 && (
                                <span className="tabular-nums text-xs">
                                  <span>ဒေတာ</span> {fmtNum(row.age_days)} / 42 <span>ရက်</span>
                                </span>
                              )}
                            </div>
                          </div>
                        )}
                      </div>
                    </button>

                    {/* Expandable 4-week breakdown + sub-score rows + AgentDetail link */}
                    {expanded && (
                      <div className="space-y-3 border-t border-slate-200/80 bg-white/55 px-4 py-3 text-xs dark:border-sky-300/15 dark:bg-slate-900/45">
                        {/* 4-week breakdown from weeks jsonb */}
                        <div>
                          <div className="mb-1.5 font-semibold text-slate-700 dark:text-sky-100/85">
                            အပတ်စဉ် မှတ်တမ်း (၄ ပတ်)
                          </div>
                          <div className="grid grid-cols-2 gap-1.5 sm:grid-cols-4">
                            {row.weeks.map((w) => (
                              <div
                                key={w.date}
                                className="flex items-center justify-between rounded-xl border border-slate-200/80 bg-white/80 px-2.5 py-2 dark:border-sky-300/15 dark:bg-slate-900/70"
                              >
                                <span className="tabular-nums text-xs text-slate-500 dark:text-sky-200/70">
                                  {w.date.slice(5)}
                                </span>
                                <span className="inline-flex items-center gap-1 font-semibold tabular-nums text-slate-800 dark:text-sky-50">
                                  <span className={`h-2 w-2 rounded-full ${dotCls(w.colour)}`} />
                                  {w.pct !== null ? `${w.pct}%` : '—'}
                                </span>
                              </div>
                            ))}
                          </div>
                        </div>

                        {/* Raw sub-score rows + cycle context */}
                        <div className="grid grid-cols-3 gap-1.5">
                          <div className="rounded-xl border border-slate-200/80 bg-white/80 px-2.5 py-2 dark:border-sky-300/15 dark:bg-slate-900/70">
                            <div className="text-xs text-slate-500 dark:text-sky-200/70">
                              တက်နှုန်း (S_drift)
                            </div>
                            <div className="mt-1 font-bold tabular-nums text-slate-900 dark:text-sky-50">
                              {fmtSubScore(row.s_drift)}
                            </div>
                          </div>
                          <div className="rounded-xl border border-slate-200/80 bg-white/80 px-2.5 py-2 dark:border-sky-300/15 dark:bg-slate-900/70">
                            <div className="text-xs text-slate-500 dark:text-sky-200/70">
                              ကပ်ကျန် (S_float)
                            </div>
                            <div className="mt-1 font-bold tabular-nums text-slate-900 dark:text-sky-50">
                              {fmtSubScore(row.s_float)}
                            </div>
                          </div>
                          <div className="rounded-xl border border-slate-200/80 bg-white/80 px-2.5 py-2 dark:border-sky-300/15 dark:bg-slate-900/70">
                            <div className="text-xs text-slate-500 dark:text-sky-200/70">
                              ပြန်အပ် (S_quiet)
                            </div>
                            <div className="mt-1 font-bold tabular-nums text-slate-900 dark:text-sky-50">
                              {fmtSubScore(row.s_quiet)}
                            </div>
                          </div>
                        </div>

                        <div className="flex flex-wrap items-center justify-between gap-2 pt-1 text-xs text-slate-600 dark:text-sky-200/75">
                          <span className="tabular-nums">
                            <span>၂၈ ရက် ပို့</span> {fmtNum(row.d_28)} <span>ဗူး</span> ·{' '}
                            <span>၇ ရက် ကြမ်းခင်း</span>{' '}
                            {row.h_floor !== null ? (
                              <>
                                {fmtNum(row.h_floor)} <span>ဗူး</span>
                              </>
                            ) : (
                              '—'
                            )}
                          </span>
                          <Link
                            to={`/agents/${row.agent_id}`}
                            className={`${btnSecondaryCls} inline-flex min-h-[44px] items-center gap-1 px-3.5 py-2 text-xs`}
                          >
                            <span>အသေးစိတ်ကြည့်ရန်</span>
                            <ChevronRight
                              className="h-4 w-4 shrink-0"
                              strokeWidth={ICON_STROKE}
                              aria-hidden="true"
                            />
                          </Link>
                        </div>
                      </div>
                    )}
                  </div>
                )
              })}
            </div>
          )}

          {/* M2: Paused-agent card (rendered whenever count > 0, even if 0 active agents exist) */}
          {pausedHolding.length > 0 && (
            <Card>
              <button
                type="button"
                onClick={() => setPausedOpen((v) => !v)}
                aria-expanded={pausedOpen}
                className="flex min-h-[44px] w-full items-center justify-between gap-2 text-left text-sm font-semibold text-slate-800 dark:text-sky-50"
              >
                <span className="inline-flex flex-wrap items-center gap-2">
                  <PauseCircle
                    className="h-4 w-4 shrink-0 text-amber-600 dark:text-amber-400"
                    strokeWidth={ICON_STROKE}
                    aria-hidden="true"
                  />
                  <span>ရပ်ထားသော ကိုယ်စားလှယ်များ</span>
                  <span className="text-xs font-medium tabular-nums text-slate-500 dark:text-sky-200/75">
                    ({fmtNum(pausedHolding.length)} <span>ဦး</span> · {fmtNum(heldTotals.paused)}{' '}
                    <span>ဗူး</span>)
                  </span>
                </span>
                <span className="inline-flex shrink-0 items-center gap-1 text-xs font-normal text-slate-500 dark:text-sky-200/75">
                  <span>{pausedOpen ? 'ပိတ်ရန်' : 'ကြည့်ရန်'}</span>
                  {pausedOpen ? (
                    <ChevronUp
                      className="h-4 w-4 shrink-0"
                      strokeWidth={ICON_STROKE}
                      aria-hidden="true"
                    />
                  ) : (
                    <ChevronDown
                      className="h-4 w-4 shrink-0"
                      strokeWidth={ICON_STROKE}
                      aria-hidden="true"
                    />
                  )}
                </span>
              </button>
              {pausedOpen && (
                <ul className="mt-2 divide-y divide-slate-200/80 text-sm dark:divide-sky-300/15">
                  {pausedHolding.map((p) => (
                    <li key={p.id}>
                      <Link
                        to={`/agents/${p.id}`}
                        className="flex min-h-[44px] items-center justify-between gap-2 py-2 transition hover:opacity-85"
                      >
                        <div className="min-w-0 truncate">
                          <span className="font-medium text-sky-700 dark:text-sky-300">
                            {p.name}
                          </span>
                          {p.code && (
                            <span className="ml-1.5 text-xs text-slate-500 dark:text-sky-200/70">
                              ({p.code})
                            </span>
                          )}
                        </div>
                        <span className="inline-flex shrink-0 items-center gap-1.5 font-semibold tabular-nums text-amber-800 dark:text-amber-300">
                          <span>
                            {fmtNum(p.held)} <span>ဗူး</span>
                          </span>
                          <ChevronRight
                            className="h-4 w-4 shrink-0 text-slate-400 dark:text-sky-300/60"
                            strokeWidth={ICON_STROKE}
                            aria-hidden="true"
                          />
                        </span>
                      </Link>
                    </li>
                  ))}
                </ul>
              )}
            </Card>
          )}

          <p className="px-1 text-xs text-slate-500 dark:text-sky-200/70">
            မှတ်ချက် — အနီ/အဝါ ပြခြင်းသည် စစ်ဆေးရန် အချက်ပြခြင်းသာဖြစ်ပြီး ဆိုင်ဘက်ကျန်ဗူး၊
            မမှတ်မိသော ပျက်စီးဗူး သို့မဟုတ် ရေတွက်မှားမှုများကြောင့်လည်း ဖြစ်နိုင်ပါသည်။
          </p>
        </>
      )}
    </div>
  )
}
