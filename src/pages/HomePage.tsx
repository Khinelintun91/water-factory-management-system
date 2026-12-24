import { useCallback, useEffect, useRef, useState } from 'react'
import { Link } from 'react-router-dom'
import {
  AlertTriangle,
  Banknote,
  ChevronLeft,
  ChevronRight,
  HardDriveDownload,
  ReceiptText,
  TrendingUp,
  Truck,
  Wallet,
} from 'lucide-react'
import { useAuth } from '../context/AuthContext'
import { supabase } from '../lib/supabase'
import { friendlyError } from '../lib/friendlyError'
import { fetchAll } from '../lib/fetchAll'
import { exportBackup, getLastBackupAt, isBackupOverdue } from '../lib/backup'
import { monthlyBackupCsv, monthlyBackupXlsx } from '../lib/exports'
import {
  buildEmployeeSummaries,
  normalizeDateInput,
  resolveDateOnResume,
  shouldPollDashboard,
  summarizeDayTotals,
  type DayEntryInput,
  type DayHandoverInput,
  type DayPaymentInput,
  type EmpHandoverStatus,
} from '../lib/homeDashboard'
import {
  deriveBottleStockPill,
  homeSubtitleForDate,
  parseHomeAttentionCounts,
  type HomeAttentionCounts,
} from '../lib/homeAttention'
import {
  parseMonitorRows,
  summarizeMonitorCounts,
  summarizeSilenceAlerts,
} from '../lib/agentMonitor'
import {
  formatMMK,
  personName,
  todayYangon,
  type Agent,
  type AgentDamageCharge,
  type AgentDeposit,
  type AgentPayment,
  type BottleStockSummary,
  type DailyEntry,
  type DamageItem,
  type Role,
} from '../lib/types'
import { fmtDateTime12 } from '../lib/types'
import { fetchStaffDirectory, receiverName } from '../lib/staffDirectory'
import { FACE_TIERS, type FaceTier } from '../lib/cardFace'
import { ICON_STROKE, NavIcon, WaterBottle20LIcon } from '../components/icons'
import HomeAttentionStrip from '../components/HomeAttentionStrip'
import MonthLockCard from '../components/MonthLockCard'
import {
  Card,
  CardTitle,
  LoadingState,
  PageHeader,
  PrimaryButton,
  SecondaryButton,
  StatCard,
  btnPrimaryCls,
  inputCls,
} from '../components/ui'

function shiftYmd(ymd: string, deltaDays: number): string {
  const ms = Date.parse(`${ymd}T00:00:00Z`)
  if (!Number.isFinite(ms)) return ymd
  return new Date(ms + deltaDays * 86400000).toISOString().slice(0, 10)
}

function BackupCard({
  last,
  lastStatus,
  lastError,
  onReload,
}: {
  last: string | null
  lastStatus: 'loading' | 'ready' | 'error'
  lastError: string | null
  onReload: () => Promise<void>
}) {
  const [busy, setBusy] = useState(false)
  const [msg, setMsg] = useState<string | null>(null)
  const [bkMonth, setBkMonth] = useState(() => todayYangon().slice(0, 7))
  const [bkBusy, setBkBusy] = useState(false)

  async function onMonthly(kind: 'xlsx' | 'csv') {
    setBkBusy(true)
    setMsg(null)
    try {
      if (kind === 'xlsx') await monthlyBackupXlsx(bkMonth)
      else await monthlyBackupCsv(bkMonth)
      setMsg(`${bkMonth} အတွက် လစဉ် backup (${kind === 'xlsx' ? 'Excel' : 'CSV'}) ဒေါင်းလုပ် လုပ်ပြီးပါပြီ`)
    } catch (e) {
      setMsg(e instanceof Error ? friendlyError(e) : 'Export မအောင်မြင်ပါ')
    }
    setBkBusy(false)
  }

  async function onExport() {
    setBusy(true)
    setMsg(null)
    try {
      const { filename } = await exportBackup()
      setMsg(`${filename} ကို ဒေါင်းလုပ် လုပ်ပြီးပါပြီ — ဖုန်း + Google Drive၊ ၂ နေရာ သိမ်းထားပါ`)
      await onReload()
    } catch (e) {
      setMsg(e instanceof Error ? friendlyError(e) : 'Export မအောင်မြင်ပါ')
    }
    setBusy(false)
  }

  const overdue = lastStatus === 'ready' && isBackupOverdue(last)

  return (
    <div id="backup-card" className="scroll-mt-4">
      <Card tone={overdue ? 'amber' : 'default'}>
        <CardTitle>ဒေတာ Backup</CardTitle>
        {lastStatus === 'error' ? (
          <div
            className="mt-2 flex flex-wrap items-center justify-between gap-2 rounded-xl border border-red-300/80 bg-red-50/85 px-3 py-2 text-sm text-red-700 dark:border-red-500/35 dark:bg-red-950/50 dark:text-red-300"
            role="alert"
          >
            <span>Backup အချိန် ဖတ်လို့မရပါ — {lastError ?? 'ပြန်စမ်းပါ'}</span>
            <SecondaryButton size="sm" onClick={() => void onReload()}>
              ပြန်စမ်းပါ
            </SecondaryButton>
          </div>
        ) : (
          <>
            <p className="mt-1 text-sm text-slate-600 dark:text-sky-200/80">
              နောက်ဆုံး backup:{' '}
              {lastStatus === 'loading'
                ? 'စစ်ဆေးနေပါတယ်…'
                : last
                  ? fmtDateTime12(last)
                  : 'တစ်ခါမှ မလုပ်ရသေးပါ'}
            </p>
            {overdue && (
              <p className="mt-1.5 flex items-start gap-2 rounded-xl border border-amber-300/80 bg-amber-50/90 px-3 py-2 text-sm font-semibold text-amber-900 dark:border-amber-500/35 dark:bg-amber-950/55 dark:text-amber-200">
                <AlertTriangle
                  className="mt-1 h-4 w-4 shrink-0"
                  strokeWidth={ICON_STROKE}
                  aria-hidden="true"
                />
                <span>Backup လုပ်ရန် ကျန်နေပါတယ် — တစ်ပတ်မှာ တစ်ကြိမ်တော့ လုပ်ပေးပါ</span>
              </p>
            )}
          </>
        )}
        <PrimaryButton onClick={onExport} disabled={busy} className="mt-3 w-full">
          <HardDriveDownload className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
          <span>{busy ? 'ထုတ်နေပါတယ်…' : 'Backup ဒေါင်းလုပ်'}</span>
        </PrimaryButton>
        <p className="mt-2 text-xs text-slate-600 dark:text-sky-200/70">
          မှတ်တမ်း များရင် ထုတ်တာ ၂–၃ မိနစ် ကြာနိုင်ပါတယ် — ပြီးတဲ့ထိ စောင့်ပေးပါ၊ စာမျက်နှာ မပိတ်ပါနဲ့။
        </p>
        <div className="mt-4 border-t border-slate-200/80 pt-3 dark:border-sky-300/15">
          <p className="text-sm font-medium text-[#0c2338] dark:text-sky-50">
            လစဉ် မှတ်တမ်း ထုတ်ရန် (စာရင်းကိုင် အတွက်)
          </p>
          <div className="mt-2 flex gap-2">
            <input
              type="month"
              value={bkMonth}
              max={todayYangon().slice(0, 7)}
              onChange={(e) => setBkMonth(e.target.value)}
              className={`${inputCls} min-w-0 flex-1`}
            />
            <SecondaryButton size="sm" onClick={() => onMonthly('xlsx')} disabled={bkBusy}>
              Excel
            </SecondaryButton>
            <SecondaryButton size="sm" onClick={() => onMonthly('csv')} disabled={bkBusy}>
              CSV
            </SecondaryButton>
          </div>
        </div>
        {msg && <p className="mt-2 text-sm">{msg}</p>}
      </Card>
    </div>
  )
}

// ---------------------------------------------------------------------------
// Dashboard: per-day figures, auto-refreshed per app_settings.refresh_seconds.
// ---------------------------------------------------------------------------

/** Tween a number toward its new value (400ms); instant when the user
 *  prefers reduced motion. Keeps auto-refresh updates readable. */
function useAnimatedNumber(value: number): number {
  const [display, setDisplay] = useState(value)
  const prevRef = useRef(value)
  useEffect(() => {
    const from = prevRef.current
    prevRef.current = value
    if (from === value) {
      setDisplay(value)
      return
    }
    if (typeof window !== 'undefined' && window.matchMedia('(prefers-reduced-motion: reduce)').matches) {
      setDisplay(value)
      return
    }
    let raf = 0
    const start = performance.now()
    const tick = (t: number) => {
      const p = Math.min(1, (t - start) / 400)
      setDisplay(Math.round(from + (value - from) * p))
      if (p < 1) raf = requestAnimationFrame(tick)
    }
    raf = requestAnimationFrame(tick)
    return () => cancelAnimationFrame(raf)
  }, [value])
  return display
}

function AnimMoney({ value }: { value: number }) {
  const v = useAnimatedNumber(value)
  return <>{formatMMK(v)}</>
}

function AnimCount({ value }: { value: number }) {
  const v = useAnimatedNumber(value)
  return <>{v.toLocaleString('en-US')}</>
}

function handoverBadgeCls(kind: EmpHandoverStatus['kind']): string {
  switch (kind) {
    case 'match':
      return 'bg-emerald-100/90 text-emerald-800 dark:bg-emerald-950/60 dark:text-emerald-200'
    case 'short':
      return 'bg-red-100/90 text-red-700 dark:bg-red-950/60 dark:text-red-300'
    case 'over':
      return 'bg-sky-100/90 text-sky-800 dark:bg-sky-950/60 dark:text-sky-200'
    case 'pending':
      return 'bg-amber-100/90 text-amber-900 dark:bg-amber-950/60 dark:text-amber-200'
    default:
      return ''
  }
}

function HandoverBadge({ status }: { status: EmpHandoverStatus }) {
  if (status.kind === 'none') return null
  const detail =
    status.kind === 'short' && status.diff !== null
      ? ` −${formatMMK(Math.abs(status.diff))}`
      : status.kind === 'over' && status.diff !== null
        ? ` +${formatMMK(status.diff)}`
        : ''
  return (
    <span
      className={`inline-flex items-center rounded-full px-2.5 py-0.5 text-xs font-semibold tabular-nums ${handoverBadgeCls(status.kind)}`}
    >
      {status.label}
      {detail}
    </span>
  )
}

async function fetchDay<T>(table: string, columns: string, dateCol: string, date: string): Promise<T[]> {
  const pageSize = 1000
  const out: T[] = []
  for (let from = 0; ; from += pageSize) {
    const { data, error } = await supabase
      .from(table)
      .select(columns)
      .eq(dateCol, date)
      .order('created_at', { ascending: true })
      .order('id', { ascending: true })
      .range(from, from + pageSize - 1)
    if (error) throw new Error(error.message)
    const page = (data ?? []) as T[]
    out.push(...page)
    if (page.length < pageSize) break
  }
  return out
}

const OM_QUICK_ACTIONS = [
  {
    to: '/entries',
    label: 'ပို့ဆောင်',
    gradient: 'from-sky-500 to-cyan-500 shadow-sky-500/25',
  },
  {
    to: '/payments',
    label: 'ငွေကောက်',
    gradient: 'from-emerald-500 to-teal-500 shadow-emerald-500/25',
  },
  {
    to: '/expenses',
    label: 'စရိတ်',
    gradient: 'from-amber-500 to-orange-500 shadow-amber-500/25',
  },
  {
    to: '/handover',
    label: 'ငွေလွှဲ',
    gradient: 'from-indigo-500 to-violet-500 shadow-indigo-500/25',
  },
] as const

const STAFF_QUICK_ACTIONS = [
  {
    to: '/entries',
    label: 'ပို့ဆောင်',
    gradient: 'from-sky-500 to-cyan-500 shadow-sky-500/25',
  },
  {
    to: '/payments',
    label: 'ငွေကောက်',
    gradient: 'from-emerald-500 to-teal-500 shadow-emerald-500/25',
  },
  {
    to: '/agents',
    label: 'ဆိုင်',
    gradient: 'from-blue-500 to-indigo-500 shadow-blue-500/25',
  },
] as const

function Dashboard({
  attention,
  onDateChange,
}: {
  attention: HomeAttentionCounts | null
  onDateChange: (nextDate: string) => void
}) {
  const { isStaffPlus, isOM } = useAuth()
  const [todayStr, setTodayStr] = useState(todayYangon())
  const [date, setDate] = useState(todayYangon())
  const [followingToday, setFollowingToday] = useState(true)
  const [entries, setEntries] = useState<DayEntryInput[]>([])
  const [payments, setPayments] = useState<DayPaymentInput[]>([])
  const [handovers, setHandovers] = useState<DayHandoverInput[]>([])
  const [expenseTotal, setExpenseTotal] = useState(0)
  const [names, setNames] = useState<Map<string, string>>(new Map())
  const [rolesById, setRolesById] = useState<Map<string, Role>>(new Map())
  const [loading, setLoading] = useState(true)
  const [hasLoaded, setHasLoaded] = useState(false)
  const [msg, setMsg] = useState<string | null>(null)
  const [refreshSec, setRefreshSec] = useState(30)
  const loadSeqRef = useRef(0)

  const staffView = isStaffPlus
  // L3 (1): expenses table is OM-only in RLS; staff cannot read it, so skip
  // fetching it and hide the expense/net-cash tiles instead of showing "0 ကျပ်".
  const canSeeExpenses = isOM

  useEffect(() => {
    onDateChange(date)
  }, [date, onDateChange])

  const load = useCallback(async (d: string) => {
    const seq = ++loadSeqRef.current
    try {
      const [en, pm, ex, ho, profs, staffDir] = await Promise.all([
        fetchDay<DayEntryInput>(
          'daily_entries',
          'delivered_qty, returned_qty, amount, amount_collected, created_by, received_by',
          'entry_date',
          d,
        ),
        fetchDay<DayPaymentInput>(
          'agent_payments',
          'amount, method, created_by, received_by',
          'payment_date',
          d,
        ),
        canSeeExpenses
          ? fetchDay<{ amount: number }>('expenses', 'amount', 'expense_date', d)
          : Promise.resolve<{ amount: number }[]>([]),
        isOM
          ? fetchDay<DayHandoverInput>(
              'cash_handovers',
              'employee_id, expected, received',
              'handover_date',
              d,
            )
          : Promise.resolve<DayHandoverInput[]>([]),
        supabase.from('profiles').select('id, username, display_name, role'),
        isOM
          ? Promise.resolve<{ data: { id: string; name: string }[] | null; error: null }>({
              data: null,
              error: null,
            })
          : supabase.rpc('staff_directory'),
      ])
      if (seq !== loadSeqRef.current) return
      if (profs.error) throw new Error(profs.error.message)
      if (!isOM && staffDir.error) throw new Error(staffDir.error.message)

      const nextNames = new Map<string, string>()
      if (!isOM && Array.isArray(staffDir.data)) {
        for (const row of staffDir.data as { id: string; name: string }[]) {
          nextNames.set(row.id, row.name)
        }
      }
      const nextRoles = new Map<string, Role>()
      for (const p of (profs.data ?? []) as {
        id: string
        username: string
        display_name?: string | null
        role: Role
      }[]) {
        nextNames.set(p.id, personName(p))
        nextRoles.set(p.id, p.role)
      }

      setEntries(en)
      setPayments(pm)
      setHandovers(ho)
      setExpenseTotal(ex.reduce((s, x) => s + Number(x.amount), 0))
      setNames(nextNames)
      setRolesById(nextRoles)
      setHasLoaded(true)
      setMsg(null)
    } catch (err) {
      if (seq !== loadSeqRef.current) return
      setMsg(friendlyError(err))
    }
    if (seq === loadSeqRef.current) setLoading(false)
  }, [canSeeExpenses, isOM])

  useEffect(() => {
    setLoading(true)
    setHasLoaded(false)
    setMsg(null)
    void load(date)
  }, [load, date])

  // Read the auto-refresh interval once (seconds; seeded as 30).
  useEffect(() => {
    supabase
      .from('app_settings')
      .select('value')
      .eq('key', 'refresh_seconds')
      .maybeSingle()
      .then(({ data }) => {
        const v = (data as { value: unknown } | null)?.value
        const secs = typeof v === 'number' ? v : Number(v)
        if (Number.isFinite(secs) && secs >= 5) setRefreshSec(secs)
      })
  }, [])

  const loadRef = useRef(load)
  loadRef.current = load
  const dateRef = useRef(date)
  dateRef.current = date
  const followingTodayRef = useRef(followingToday)
  followingTodayRef.current = followingToday

  useEffect(() => {
    // D4: ONE resume listener (visibilitychange ONLY — never paired with
    // window.focus, so returning to the tab never double-fires load()).
    const syncOnResume = () => {
      if (document.visibilityState !== 'visible') return
      const today = todayYangon()
      setTodayStr((prev) => (prev === today ? prev : today))
      const nextDate = resolveDateOnResume({
        date: dateRef.current,
        today,
        followingToday: followingTodayRef.current,
      })
      if (nextDate !== dateRef.current) {
        setDate(nextDate)
        return
      }
      if (nextDate === today) {
        void loadRef.current(nextDate)
      }
    }

    const t = refreshSec
      ? setInterval(() => {
          const today = todayYangon()
          setTodayStr((prev) => (prev === today ? prev : today))
          const nextDate = resolveDateOnResume({
            date: dateRef.current,
            today,
            followingToday: followingTodayRef.current,
          })
          if (nextDate !== dateRef.current) {
            if (document.visibilityState === 'visible') setDate(nextDate)
            return
          }
          if (
            shouldPollDashboard({
              date: dateRef.current,
              today,
              visibilityState: document.visibilityState,
            })
          ) {
            void loadRef.current(dateRef.current)
          }
        }, refreshSec * 1000)
      : null

    document.addEventListener('visibilitychange', syncOnResume)
    return () => {
      if (t) clearInterval(t)
      document.removeEventListener('visibilitychange', syncOnResume)
    }
  }, [refreshSec])

  function applyDate(raw: string) {
    const today = todayYangon()
    setTodayStr((prev) => (prev === today ? prev : today))
    const next = normalizeDateInput(raw, today)
    setDate(next.date)
    setFollowingToday(next.followingToday)
  }

  const figs = summarizeDayTotals(entries, payments)
  const netCash = figs.netCash
  const netCashAfterExpenses = netCash - expenseTotal

  const empRows = buildEmployeeSummaries({
    entries,
    payments,
    names,
    roles: rolesById,
    handovers,
    includeHandover: isOM,
  })

  const dateInputCls =
    'min-h-[44px] min-w-0 flex-1 rounded-xl border border-slate-300/85 bg-white/85 px-2.5 py-2 text-sm font-medium text-[#0c2338] shadow-sm outline-none transition focus:border-brand-500 focus:ring-2 focus:ring-brand-500/35 dark:border-sky-300/20 dark:bg-slate-900/70 dark:text-sky-50 sm:flex-none'

  const dateStepBtnCls =
    'flex h-11 w-11 shrink-0 items-center justify-center rounded-xl border border-slate-300/80 bg-white/80 text-[#0c2338] shadow-sm transition hover:bg-white active:scale-95 disabled:pointer-events-none disabled:opacity-40 dark:border-sky-300/20 dark:bg-slate-900/65 dark:text-sky-100 dark:hover:bg-slate-800/80'

  const tileLinkCls =
    'block min-h-[44px] h-full rounded-2xl transition active:scale-[0.99] focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-brand-500'
  const interactiveCardCls = 'h-full hover:border-brand-400 dark:hover:border-sky-400/50'

  const paymentSplitSub =
    figs.payments > 0
      ? `ငွေသား ${formatMMK(figs.paymentCash)} · ဒစ်ဂျစ်တယ် ${formatMMK(figs.paymentDigital)}`
      : undefined

  const initialLoadFailed = !loading && !hasLoaded && msg !== null
  const isToday = date === todayStr
  const quickActions = isOM ? OM_QUICK_ACTIONS : STAFF_QUICK_ACTIONS

  return (
    <>
      {/* Liquid Glass Hero Command Card */}
      <section className="glass-surface relative overflow-hidden rounded-2xl border p-4 lg:p-5">
        <span
          aria-hidden="true"
          className="brand-gradient pointer-events-none absolute inset-x-0 top-0 h-1 opacity-90"
        />
        <div className="flex flex-col gap-2.5 sm:flex-row sm:items-center sm:justify-between">
          <h2 className="text-base font-semibold text-[#0c2338] dark:text-sky-50">
            နေ့စဉ် မြင်ကွင်း
          </h2>
          <div className="flex flex-wrap items-center gap-1.5">
            <button
              type="button"
              onClick={() => applyDate(shiftYmd(date, -1))}
              aria-label="ယခင်နေ့"
              title="ယခင်နေ့"
              className={dateStepBtnCls}
            >
              <ChevronLeft className="h-5 w-5" strokeWidth={ICON_STROKE} aria-hidden="true" />
            </button>
            <input
              type="date"
              value={date}
              max={todayStr}
              onChange={(e) => applyDate(e.target.value)}
              className={dateInputCls}
            />
            <button
              type="button"
              onClick={() => applyDate(shiftYmd(date, 1))}
              disabled={date >= todayStr}
              aria-label="နောက်နေ့"
              title="နောက်နေ့"
              className={dateStepBtnCls}
            >
              <ChevronRight className="h-5 w-5" strokeWidth={ICON_STROKE} aria-hidden="true" />
            </button>
            {!isToday && (
              <button
                type="button"
                onClick={() => applyDate(todayStr)}
                className="brand-gradient min-h-[44px] shrink-0 rounded-xl px-3 py-2 text-xs font-semibold text-white shadow-sm transition hover:brightness-95 active:scale-[0.98]"
              >
                ဒီနေ့
              </button>
            )}
          </div>
        </div>

        {loading ? (
          <LoadingState />
        ) : initialLoadFailed ? (
          <div
            className="mt-3 flex flex-wrap items-center justify-between gap-2 rounded-xl border border-red-300/80 bg-red-50/85 px-3.5 py-3 text-sm text-red-700 dark:border-red-500/35 dark:bg-red-950/50 dark:text-red-300"
            role="alert"
          >
            <span>{msg}</span>
            <SecondaryButton
              size="sm"
              onClick={() => {
                setLoading(true)
                setMsg(null)
                void load(date)
              }}
            >
              ပြန်စမ်းပါ
            </SecondaryButton>
          </div>
        ) : (
          <div className="mt-3.5 space-y-3">
            {msg && (
              <div
                className="flex flex-wrap items-center justify-between gap-2 rounded-xl border border-red-300/80 bg-red-50/85 px-3 py-2 text-sm text-red-700 dark:border-red-500/35 dark:bg-red-950/50 dark:text-red-300"
                role="alert"
              >
                <span>{msg}</span>
                <SecondaryButton size="sm" onClick={() => void load(date)}>
                  ပြန်စမ်းပါ
                </SecondaryButton>
              </div>
            )}

            {/* Hero Primary Metric: လက်ခံငွေ စုစုပေါင်း */}
            <div className="glass-brand rounded-2xl border p-4">
              <div className="flex items-start justify-between gap-3">
                <div className="min-w-0 flex-1">
                  <div className="text-xs font-semibold text-brand-800 dark:text-sky-200">
                    လက်ခံငွေ စုစုပေါင်း
                  </div>
                  <div className="mt-1 text-2xl font-bold tabular-nums text-brand-700 dark:text-sky-300 sm:text-3xl">
                    <AnimMoney value={netCash} />
                  </div>
                </div>
                <span
                  aria-hidden="true"
                  className="brand-gradient flex h-11 w-11 shrink-0 items-center justify-center rounded-2xl text-white shadow-sm shadow-sky-500/30"
                >
                  <Banknote className="h-5 w-5" strokeWidth={ICON_STROKE} />
                </span>
              </div>

              {/* 2-Column Frosted Breakdown Pills */}
              <div className="mt-3 grid grid-cols-1 gap-2 sm:grid-cols-2">
                <div className="rounded-xl border border-white/80 bg-white/75 px-3.5 py-2.5 dark:border-sky-300/15 dark:bg-slate-900/55">
                  <div className="text-xs font-medium text-slate-600 dark:text-sky-200/75">
                    ပို့ချိန် ငွေသား
                  </div>
                  <div className="mt-1 text-base font-bold tabular-nums text-[#0c2338] dark:text-sky-50">
                    <AnimMoney value={figs.entryCash} />
                  </div>
                </div>
                <Link
                  to="/payments"
                  className="block rounded-xl border border-white/80 bg-white/75 px-3.5 py-2.5 transition hover:border-brand-400 active:scale-[0.99] dark:border-sky-300/15 dark:bg-slate-900/55 dark:hover:border-sky-400/50"
                >
                  <div className="flex items-center justify-between gap-1 text-xs font-medium text-slate-600 dark:text-sky-200/75">
                    <span>ကြွေးကောက်ငွေ</span>
                    <ChevronRight className="h-4 w-4 shrink-0 opacity-70" strokeWidth={ICON_STROKE} aria-hidden="true" />
                  </div>
                  <div className="mt-1 text-base font-bold tabular-nums text-[#0c2338] dark:text-sky-50">
                    <AnimMoney value={figs.payments} />
                  </div>
                  {paymentSplitSub && (
                    <div className="mt-1 text-xs text-slate-600 dark:text-sky-200/75">
                      {paymentSplitSub}
                    </div>
                  )}
                </Link>
              </div>
            </div>
          </div>
        )}
      </section>

      {/* 1-Tap Quick Action Squircle Strip */}
      <nav aria-label="အမြန်လုပ်ဆောင်ရန်">
        <div className={isOM ? 'grid grid-cols-4 gap-2' : 'grid grid-cols-3 gap-2.5'}>
          {quickActions.map((act) => (
            <Link
              key={act.to}
              to={act.to}
              className="glass-surface flex min-h-[76px] flex-col items-center justify-center gap-1.5 rounded-2xl border px-1.5 py-2.5 text-center transition hover:border-brand-400 active:scale-[0.97] dark:hover:border-sky-400/50"
            >
              <span
                className={`flex h-10 w-10 items-center justify-center rounded-2xl bg-gradient-to-br text-white shadow-sm ${act.gradient}`}
              >
                <NavIcon to={act.to} className="h-5 w-5" />
              </span>
              <span className="whitespace-nowrap text-xs font-semibold leading-[1.85] text-[#0c2338] dark:text-sky-50">
                {act.label}
              </span>
            </Link>
          ))}
        </div>
      </nav>

      {/* KPI Grids (ငွေစာရင်း + ဗူးစာရင်း) with Tinted Icon Badges */}
      {!loading && !initialLoadFailed && (
        <div className="space-y-4">
          <section className="space-y-2">
            <h3 className="px-0.5 text-xs font-bold text-slate-600 dark:text-sky-200/75">
              ငွေစာရင်း
            </h3>
            {isOM ? (
              <div className="grid grid-cols-2 gap-2.5 lg:grid-cols-4">
                <StatCard
                  label="ကျသင့်ငွေ"
                  value={<AnimMoney value={figs.sales} />}
                  icon={<Banknote className="h-4 w-4" strokeWidth={ICON_STROKE} />}
                  iconCls="bg-sky-100/90 text-sky-700 dark:bg-sky-900/60 dark:text-sky-300"
                />
                <Link to="/expenses" className={tileLinkCls}>
                  <StatCard
                    label="အသုံးစရိတ် →"
                    value={<AnimMoney value={expenseTotal} />}
                    icon={<ReceiptText className="h-4 w-4" strokeWidth={ICON_STROKE} />}
                    iconCls="bg-amber-100/90 text-amber-800 dark:bg-amber-950/60 dark:text-amber-300"
                    className={interactiveCardCls}
                  />
                </Link>
                <StatCard
                  label="အသားတင် ငွေ"
                  tone={netCashAfterExpenses < 0 ? 'danger' : 'brand'}
                  value={<AnimMoney value={netCashAfterExpenses} />}
                  icon={<TrendingUp className="h-4 w-4" strokeWidth={ICON_STROKE} />}
                  iconCls={
                    netCashAfterExpenses < 0
                      ? 'bg-red-100/90 text-red-700 dark:bg-red-950/60 dark:text-red-300'
                      : 'bg-emerald-100/90 text-emerald-700 dark:bg-emerald-950/60 dark:text-emerald-300'
                  }
                />
                <Link to="/collections" className={tileLinkCls}>
                  <StatCard
                    label="စုစုပေါင်း ရရန်ကျန်ငွေ →"
                    tone={attention && attention.total_receivable > 0 ? 'amber' : 'default'}
                    value={attention ? <AnimMoney value={attention.total_receivable} /> : '—'}
                    sub={
                      attention && attention.overdue60_amount > 0
                        ? `ရက် ၆၀ ကျော်: ${formatMMK(attention.overdue60_amount)}`
                        : undefined
                    }
                    icon={<Wallet className="h-4 w-4" strokeWidth={ICON_STROKE} />}
                    iconCls="bg-orange-100/90 text-orange-700 dark:bg-orange-950/60 dark:text-orange-300"
                    className={interactiveCardCls}
                  />
                </Link>
              </div>
            ) : (
              <div className="grid grid-cols-1 gap-2.5 sm:grid-cols-2">
                <StatCard
                  label="ကျသင့်ငွေ"
                  value={<AnimMoney value={figs.sales} />}
                  icon={<Banknote className="h-4 w-4" strokeWidth={ICON_STROKE} />}
                  iconCls="bg-sky-100/90 text-sky-700 dark:bg-sky-900/60 dark:text-sky-300"
                />
              </div>
            )}
          </section>

          <section className="space-y-2">
            <h3 className="px-0.5 text-xs font-bold text-slate-600 dark:text-sky-200/75">
              ဗူးစာရင်း
            </h3>
            <div className="grid grid-cols-2 gap-2.5">
              <Link to="/entries" className={tileLinkCls}>
                <StatCard
                  label="ပို့ဗူး →"
                  value={
                    <>
                      <AnimCount value={figs.out} /> ဗူး
                    </>
                  }
                  sub={`ပို့ဆောင်မှု ${figs.trips.toLocaleString('en-US')} ခု`}
                  icon={<Truck className="h-4 w-4" strokeWidth={ICON_STROKE} />}
                  iconCls="bg-cyan-100/90 text-cyan-700 dark:bg-cyan-900/60 dark:text-cyan-300"
                  className={interactiveCardCls}
                />
              </Link>
              <StatCard
                label="ဗူးခွံပြန်"
                value={
                  <>
                    <AnimCount value={figs.in} /> ဗူး
                  </>
                }
                sub={
                  figs.bottleOnlyTrips > 0
                    ? `ဗူးခွံသီးသန့် ${figs.bottleOnlyTrips.toLocaleString('en-US')} ခရီး`
                    : undefined
                }
                icon={<WaterBottle20LIcon className="h-4 w-4" strokeWidth={ICON_STROKE} />}
                iconCls="bg-sky-100/90 text-sky-700 dark:bg-sky-900/60 dark:text-sky-300"
              />
            </div>
          </section>
        </div>
      )}

      {staffView && !loading && hasLoaded && (
        <Card>
          <CardTitle
            action={
              isOM ? (
                <Link
                  to="/handover"
                  className="inline-flex min-h-[44px] items-center gap-1 text-xs font-semibold text-brand-700 hover:underline dark:text-sky-300"
                >
                  <span>ငွေလွှဲအပ်</span>
                  <ChevronRight className="h-4 w-4" strokeWidth={ICON_STROKE} aria-hidden="true" />
                </Link>
              ) : undefined
            }
          >
            ဝန်ထမ်းအလိုက် အကျဉ်းချုပ်
          </CardTitle>
          {empRows.length === 0 ? (
            <p className="mt-3 text-sm text-slate-600 dark:text-sky-200/75">
              ဤရက်တွင် မှတ်တမ်း မရှိပါ
            </p>
          ) : (
            <>
              {/* Phone: one frosted card per employee */}
              <div className="mt-3 space-y-2.5 md:hidden">
                {empRows.map((r) => (
                  <div
                    key={r.id}
                    className="rounded-xl border border-slate-200/80 bg-white/65 p-3.5 dark:border-sky-300/15 dark:bg-slate-900/45"
                  >
                    {isOM ? (
                      <Link
                        to="/handover"
                        className="flex min-h-[44px] flex-wrap items-center justify-between gap-2 rounded-lg transition active:opacity-75"
                      >
                        <span className="font-semibold text-brand-800 dark:text-sky-200">
                          {r.name}
                        </span>
                        <span className="flex items-center gap-1.5">
                          <HandoverBadge status={r.handover} />
                          <ChevronRight
                            className="h-4 w-4 text-slate-400 dark:text-sky-300/60"
                            strokeWidth={ICON_STROKE}
                            aria-hidden="true"
                          />
                        </span>
                      </Link>
                    ) : (
                      <div className="font-semibold text-[#0c2338] dark:text-sky-50">{r.name}</div>
                    )}
                    <dl className="mt-2.5 grid grid-cols-2 gap-x-4 gap-y-3">
                      <div>
                        <dt className="text-xs font-medium text-slate-600 dark:text-sky-200/75">
                          ပို့အရေအတွက်
                        </dt>
                        <dd className="mt-1 text-lg font-semibold tabular-nums">
                          {r.trips}
                          {r.bottleOnlyTrips > 0 && (
                            <span className="block text-xs font-normal text-slate-600 dark:text-sky-200/70">
                              ဗူးခွံသီးသန့် {r.bottleOnlyTrips.toLocaleString('en-US')} ခရီး
                            </span>
                          )}
                        </dd>
                      </div>
                      <div>
                        <dt className="text-xs font-medium text-slate-600 dark:text-sky-200/75">ပို့</dt>
                        <dd className="mt-1 text-lg font-semibold tabular-nums">{r.out}</dd>
                      </div>
                      <div>
                        <dt className="text-xs font-medium text-slate-600 dark:text-sky-200/75">ပြန်</dt>
                        <dd className="mt-1 text-lg font-semibold tabular-nums">{r.in}</dd>
                      </div>
                      <div>
                        <dt className="text-xs font-medium text-slate-600 dark:text-sky-200/75">
                          ဒီနေ့ ကြွေးကျန်
                        </dt>
                        <dd className={`mt-1 text-lg font-semibold tabular-nums ${r.debt > 0 ? 'text-red-600 dark:text-red-400' : ''}`}>
                          {formatMMK(r.debt)}
                        </dd>
                      </div>
                      <div>
                        <dt className="text-xs font-medium text-slate-600 dark:text-sky-200/75">
                          လက်ခံငွေ
                        </dt>
                        <dd className="mt-1 text-lg font-semibold tabular-nums">{formatMMK(r.cash)}</dd>
                      </div>
                      <div>
                        <dt className="text-xs font-medium text-slate-600 dark:text-sky-200/75">
                          ကောက်ခံငွေ
                        </dt>
                        <dd className="mt-1 text-lg font-semibold tabular-nums">{formatMMK(r.payments)}</dd>
                      </div>
                      <div className="col-span-2 border-t border-slate-200/75 pt-2 dark:border-sky-300/15">
                        <dt className="text-xs font-medium text-slate-600 dark:text-sky-200/75">
                          လက်ခံငွေ စုစုပေါင်း
                        </dt>
                        <dd className="mt-1 text-lg font-bold tabular-nums text-brand-700 dark:text-sky-300">
                          {formatMMK(r.totalCash)}
                          {r.digitalPayments > 0 && (
                            <span className="block text-xs font-normal text-slate-600 dark:text-sky-200/70">
                              ငွေသား {formatMMK(r.cashExpected)} · ဒစ်ဂျစ်တယ် {formatMMK(r.digitalPayments)}
                            </span>
                          )}
                        </dd>
                      </div>
                    </dl>
                  </div>
                ))}
              </div>
              {/* Tablet / desktop: table. */}
              <div className="mt-3 hidden overflow-x-auto md:block">
                <table className="w-full min-w-[680px] text-sm">
                  <thead>
                    <tr className="border-b border-slate-200/80 text-left text-slate-600 dark:border-sky-300/15 dark:text-sky-200/75">
                      <th className="py-2 pr-2 font-medium">ဝန်ထမ်း</th>
                      <th className="py-2 pr-2 text-right font-medium">ပို့အရေအတွက်</th>
                      <th className="py-2 pr-2 text-right font-medium">ပို့</th>
                      <th className="py-2 pr-2 text-right font-medium">ပြန်</th>
                      <th className="py-2 pr-2 text-right font-medium">လက်ခံငွေ</th>
                      <th className="py-2 pr-2 text-right font-medium">ဒီနေ့ ကြွေးကျန်</th>
                      <th className="py-2 pr-2 text-right font-medium">ကောက်ခံငွေ</th>
                      <th className="py-2 pr-2 text-right font-medium">လက်ခံငွေ စုစုပေါင်း</th>
                      {isOM && <th className="py-2 text-right font-medium">ငွေလွှဲအပ်</th>}
                    </tr>
                  </thead>
                  <tbody>
                    {empRows.map((r) => (
                      <tr key={r.id} className="border-b border-slate-200/60 last:border-0 dark:border-sky-300/10">
                        <td className="py-2.5 pr-2 font-medium">
                          {isOM ? (
                            <Link
                              to="/handover"
                              className="text-brand-800 hover:underline dark:text-sky-200"
                            >
                              {r.name}
                            </Link>
                          ) : (
                            r.name
                          )}
                        </td>
                        <td className="py-2.5 pr-2 text-right tabular-nums">
                          {r.trips}
                          {r.bottleOnlyTrips > 0 && (
                            <span className="block text-xs text-slate-600 dark:text-sky-200/70">
                              ဗူးခွံသီးသန့် {r.bottleOnlyTrips}
                            </span>
                          )}
                        </td>
                        <td className="py-2.5 pr-2 text-right tabular-nums">{r.out}</td>
                        <td className="py-2.5 pr-2 text-right tabular-nums">{r.in}</td>
                        <td className="py-2.5 pr-2 text-right tabular-nums">{formatMMK(r.cash)}</td>
                        <td className={`py-2.5 pr-2 text-right tabular-nums ${r.debt > 0 ? 'font-medium text-red-600 dark:text-red-400' : ''}`}>
                          {formatMMK(r.debt)}
                        </td>
                        <td className="py-2.5 pr-2 text-right tabular-nums">{formatMMK(r.payments)}</td>
                        <td className="py-2.5 pr-2 text-right font-semibold tabular-nums text-brand-700 dark:text-sky-300">
                          {formatMMK(r.totalCash)}
                          {r.digitalPayments > 0 && (
                            <span className="block text-xs font-normal text-slate-600 dark:text-sky-200/70">
                              ဒစ်ဂျစ်တယ် {formatMMK(r.digitalPayments)}
                            </span>
                          )}
                        </td>
                        {isOM && (
                          <td className="py-2.5 text-right">
                            <Link to="/handover">
                              <HandoverBadge status={r.handover} />
                            </Link>
                          </td>
                        )}
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </>
          )}
        </Card>
      )}
    </>
  )
}

/**
 * Agent home: the agent's OWN figures only — never the factory-wide
 * daily dashboard. Every query is filtered by the agent's own id in
 * the client as well (RLS also scopes the rows; the explicit filter
 * is required for the same index/timeout reason documented in
 * MyPage). No expenses, no factory net, no other agents or staff.
 *
 * Layout: own wallet face (same card as My Page) → today's figures →
 * own status → latest own records → full-detail link to My Page.
 */
interface LatestRecord {
  kind: 'entry' | 'payment'
  id: string
  date: string
  createdAt: string
  delivered: number
  returned: number
  amount: number
  /** Resolved receiver name (0041) when cash moved on this record. */
  receiver: string | null
}

function AgentHome() {
  const { profile } = useAuth()
  const agentId = profile?.agent_id ?? null
  const [loading, setLoading] = useState(true)
  const [hasLoaded, setHasLoaded] = useState(false)
  const [msg, setMsg] = useState<string | null>(null)
  const [agent, setAgent] = useState<Agent | null>(null)
  const [cardTier, setCardTier] = useState<{ tier: FaceTier; lifetimeSales: number } | null>(null)
  const [latest, setLatest] = useState<LatestRecord[]>([])
  // Damage charges (0042): the shared price list (active items) + own
  // charges — the total is the damage part of the outstanding breakdown.
  const [damageItems, setDamageItems] = useState<DamageItem[]>([])
  const [damageCharges, setDamageCharges] = useState<AgentDamageCharge[]>([])
  const [damageTotal, setDamageTotal] = useState(0)
  const [figs, setFigs] = useState({
    todayOut: 0,
    todayIn: 0,
    todaySales: 0,
    held: 0,
    depBottles: 0,
    depTotal: 0,
    outstanding: 0,
    lifetimeSales: 0,
    lifetimeCollected: 0,
  })

  const load = useCallback(async () => {
    if (!agentId) {
      setLoading(false)
      return
    }
    try {
      const today = todayYangon()
      const [en, pm, dep, ag, out, ct, dir, di, dc, detailStats] = await Promise.all([
        fetchAll<Pick<DailyEntry, 'id' | 'entry_date' | 'created_at' | 'delivered_qty' | 'returned_qty' | 'amount' | 'amount_collected' | 'created_by' | 'received_by'>>(
          (from, to) =>
            supabase
              .from('daily_entries')
              .select('*')
              .eq('agent_id', agentId)
              .order('entry_date', { ascending: false })
              .order('created_at', { ascending: false })
              .range(from, to),
        ),
        fetchAll<Pick<AgentPayment, 'id' | 'payment_date' | 'created_at' | 'amount' | 'created_by' | 'received_by'>>((from, to) =>
          supabase
            .from('agent_payments')
            .select('*')
            .eq('agent_id', agentId)
            .order('payment_date', { ascending: false })
            .order('created_at', { ascending: false })
            .range(from, to),
        ),
        fetchAll<Pick<AgentDeposit, 'bottles' | 'amount'>>((from, to) =>
          supabase
            .from('agent_deposits')
            .select('bottles, amount')
            .eq('agent_id', agentId)
            .order('id')
            .range(from, to),
        ),
        supabase.from('agents').select('*').eq('id', agentId).maybeSingle(),
        supabase.rpc('agent_outstanding', { p_agent: agentId }),
        supabase.rpc('my_card_tier'),
        fetchStaffDirectory(),
        supabase.from('damage_items').select('*').eq('active', true).order('created_at', { ascending: true }),
        fetchAll<AgentDamageCharge>((from, to) =>
          supabase
            .from('agent_damage_charges')
            .select('*')
            .eq('agent_id', agentId)
            .order('charge_date', { ascending: false })
            .order('created_at', { ascending: false })
            .range(from, to),
        ),
        supabase.rpc('agent_detail_stats', { p_agent: agentId }),
      ])
      if (ag.error) throw new Error(ag.error.message)
      if (out.error) throw new Error(out.error.message)
      if (ct.error) throw new Error(ct.error.message)
      if (di.error) throw new Error(di.error.message)
      if (detailStats.error) throw new Error(detailStats.error.message)

      setDamageItems((di.data ?? []) as DamageItem[])
      setDamageCharges(dc)
      setDamageTotal(dc.reduce((s, c) => s + Number(c.total), 0))
      const mine = en.filter((e) => e.entry_date === today)
      const detailObj = (detailStats.data ?? null) as { held?: number } | null
      const canonicalHeld =
        typeof detailObj?.held === 'number'
          ? detailObj.held
          : en.reduce((s, e) => s + e.delivered_qty - e.returned_qty, 0) -
            dc.filter((c) => c.destroys_bottle).reduce((s, c) => s + c.qty, 0)
      setFigs({
        todayOut: mine.reduce((s, e) => s + e.delivered_qty, 0),
        todayIn: mine.reduce((s, e) => s + e.returned_qty, 0),
        todaySales: mine.reduce((s, e) => s + Number(e.amount), 0),
        held: canonicalHeld,
        depBottles: dep.reduce((s, d) => s + d.bottles, 0),
        depTotal: dep.reduce((s, d) => s + Number(d.amount), 0),
        outstanding: typeof out.data === 'number' ? out.data : 0,
        lifetimeSales: en.reduce((s, e) => s + Number(e.amount), 0),
        lifetimeCollected:
          en.reduce((s, e) => s + Number(e.amount_collected), 0) +
          pm.reduce((s, p) => s + Number(p.amount), 0),
      })
      setAgent((ag.data as Agent | null) ?? null)
      const tierRows = (ct.data ?? []) as { tier: FaceTier; lifetime_sales: number }[]
      setCardTier(
        tierRows[0]
          ? { tier: tierRows[0].tier, lifetimeSales: Number(tierRows[0].lifetime_sales) }
          : null,
      )
      // Latest own activity, entries and payments merged newest-first
      // (business date, then creation time within the day).
      const merged: LatestRecord[] = [
        ...en.map((e) => ({
          kind: 'entry' as const,
          id: e.id,
          date: e.entry_date,
          createdAt: e.created_at,
          delivered: e.delivered_qty,
          returned: e.returned_qty,
          amount: Number(e.amount),
          // Cash moved on an entry when collected; bottle-only entries
          // name who collected the returned empties.
          receiver:
            Number(e.amount_collected) > 0 || e.delivered_qty === 0
              ? receiverName(dir, e)
              : null,
        })),
        ...pm.map((p) => ({
          kind: 'payment' as const,
          id: p.id,
          date: p.payment_date,
          createdAt: p.created_at,
          delivered: 0,
          returned: 0,
          amount: Number(p.amount),
          receiver: receiverName(dir, p),
        })),
      ].sort((a, b) => b.date.localeCompare(a.date) || b.createdAt.localeCompare(a.createdAt))
      setLatest(merged.slice(0, 5))
      setHasLoaded(true)
      setMsg(null)
    } catch (err) {
      setMsg(friendlyError(err))
    }
    setLoading(false)
  }, [agentId])

  useEffect(() => {
    void load()
  }, [load])

  if (!agentId) {
    return (
      <Card>
        <CardTitle>ကျွန်ုပ်၏ စာရင်း</CardTitle>
        <p className="mt-1 text-sm text-slate-600 dark:text-sky-200/80">
          အကောင့် ချိတ်ဆက်မှု မရှိသေးပါ
        </p>
      </Card>
    )
  }

  if (!loading && !hasLoaded && msg !== null) {
    return (
      <Card>
        <CardTitle>ကျွန်ုပ်၏ စာရင်း</CardTitle>
        <div
          className="mt-3 flex flex-wrap items-center justify-between gap-2 rounded-xl border border-red-300/80 bg-red-50/85 px-3.5 py-3 text-sm text-red-700 dark:border-red-500/35 dark:bg-red-950/50 dark:text-red-300"
          role="alert"
        >
          <span>{msg}</span>
          <SecondaryButton
            size="sm"
            onClick={() => {
              setLoading(true)
              setMsg(null)
              void load()
            }}
          >
            ပြန်စမ်းပါ
          </SecondaryButton>
        </div>
      </Card>
    )
  }

  // The agent's own wallet face (same card as My Page): the balance is
  // signed internally; a negative balance is an overpayment and shows
  // as ပိုပေးထားငွေ with a positive amount. A closed (settled) agent's
  // face is black with settled zeroes, as on My Page.
  const closed = agent?.closed_at != null
  const faceOutstanding = closed ? 0 : figs.outstanding
  const faceTier = cardTier ? FACE_TIERS[closed ? 'black' : cardTier.tier] : null

  return (
    <>
      {cardTier && faceTier && agent && (
        <div>
          <div
            style={{ background: faceTier.bg }}
            className={`relative flex h-[168px] w-full flex-col justify-between rounded-2xl p-4 shadow-card lg:h-[184px] ${faceTier.text} ${faceTier.extra}`}
          >
            <span className="flex items-start justify-between gap-2">
              <span className="min-w-0 font-semibold">
                {agent.name}
                {agent.code && (
                  <span className={`ml-2 text-xs font-normal ${faceTier.sub}`}>({agent.code})</span>
                )}
                {!agent.active && !agent.closed_at && (
                  <span className={`ml-2 text-xs ${faceTier.sub}`}>(ပိတ်ထားသည်)</span>
                )}
              </span>
              <span
                className={`shrink-0 font-bold tabular-nums ${faceOutstanding < 0 ? faceTier.neg : ''}`}
              >
                {formatMMK(Math.abs(faceOutstanding))}
              </span>
            </span>
            <span className="block w-full space-y-1.5">
              <span className="flex items-center justify-between gap-3">
                <span className="min-w-0">
                  <span className={`block text-xs ${faceTier.faint}`}>
                    {faceOutstanding < 0 ? 'ပိုပေးထားငွေ' : 'ကျန်ကြွေး'}
                  </span>
                  <span className="block text-[28px] font-bold leading-[1.3] tabular-nums">
                    {formatMMK(Math.abs(faceOutstanding))}
                  </span>
                </span>
                <span
                  aria-hidden="true"
                  className={`pointer-events-none shrink-0 opacity-25 ${faceTier.text}`}
                >
                  <svg width="52" height="36" viewBox="0 0 52 36" fill="none">
                    <circle cx="18" cy="18" r="15" stroke="currentColor" strokeWidth="2" />
                    <circle cx="34" cy="18" r="15" stroke="currentColor" strokeWidth="2" />
                  </svg>
                </span>
              </span>
              {faceOutstanding > 0 && damageTotal > 0 && faceOutstanding - damageTotal > 0 && (
                <span className={`block w-full text-xs ${faceTier.sub}`}>
                  ကျသင့်ငွေကြွေး {formatMMK(faceOutstanding - damageTotal)} + ပျက်စီးမှု{' '}
                  {formatMMK(damageTotal)}
                </span>
              )}
              <span className={`block w-full text-xs ${faceTier.sub}`}>
                ကျသင့်ငွေ {formatMMK(figs.lifetimeSales)} · ပေးချေပြီး {formatMMK(figs.lifetimeCollected)}
              </span>
            </span>
          </div>
          <p className="mt-1.5 px-0.5 text-xs text-slate-600 dark:text-sky-200/75">
            စုစုပေါင်း ကျသင့်ငွေ: {formatMMK(figs.lifetimeSales)}
          </p>
        </div>
      )}

      <Card>
        <CardTitle>ယနေ့ ကျွန်ုပ်၏ အကျဉ်းချုပ်</CardTitle>
        {msg && <p className="mt-2 text-sm text-red-600">{msg}</p>}
        {loading ? (
          <LoadingState />
        ) : (
          <div className="mt-3 grid grid-cols-2 gap-2.5">
            <StatCard
              label="ယနေ့ ပို့ဗူး"
              value={`${figs.todayOut.toLocaleString('en-US')} ဗူး`}
              icon={<Truck className="h-4 w-4" strokeWidth={ICON_STROKE} />}
              iconCls="bg-cyan-100/90 text-cyan-700 dark:bg-cyan-900/60 dark:text-cyan-300"
            />
            <StatCard
              label="ယနေ့ ဗူးခွံပြန်"
              value={`${figs.todayIn.toLocaleString('en-US')} ဗူး`}
              icon={<WaterBottle20LIcon className="h-4 w-4" strokeWidth={ICON_STROKE} />}
              iconCls="bg-sky-100/90 text-sky-700 dark:bg-sky-900/60 dark:text-sky-300"
            />
            <StatCard
              label="ယနေ့ ကျသင့်ငွေ"
              value={formatMMK(figs.todaySales)}
              icon={<Banknote className="h-4 w-4" strokeWidth={ICON_STROKE} />}
              iconCls="bg-emerald-100/90 text-emerald-700 dark:bg-emerald-950/60 dark:text-emerald-300"
            />
          </div>
        )}
      </Card>

      <Card>
        <CardTitle>ကျွန်ုပ်၏ အခြေအနေ</CardTitle>
        {loading ? (
          <LoadingState />
        ) : (
          <div className="mt-3 grid grid-cols-2 gap-2.5">
            <StatCard
              label={figs.outstanding < 0 ? 'ပိုပေးထားငွေ' : 'စုစုပေါင်း ကျန်ကြွေး'}
              value={formatMMK(Math.abs(figs.outstanding))}
              tone="brand"
              icon={<Wallet className="h-4 w-4" strokeWidth={ICON_STROKE} />}
            />
            <StatCard
              label="ကိုင်ထားဗူး"
              value={`${figs.held.toLocaleString('en-US')} ဗူး`}
              icon={<WaterBottle20LIcon className="h-4 w-4" strokeWidth={ICON_STROKE} />}
            />
            <StatCard
              label="အပေါင် စုစုပေါင်း"
              value={formatMMK(figs.depTotal)}
              sub={`${figs.depBottles.toLocaleString('en-US')} ဗူး`}
            />
            {agent && agent.deposit_per_bottle > 0 && (
              <StatCard
                label="ထပ်ယူနိုင်သောဗူး"
                value={`${Math.max(0, figs.depBottles - figs.held).toLocaleString('en-US')} ဗူး`}
              />
            )}
            {agent && (
              <StatCard label="ရောင်းဈေး" value={`${formatMMK(agent.default_unit_price)}/ဗူး`} />
            )}
          </div>
        )}
      </Card>

      <Card>
        <CardTitle>ပျက်စီးမှု ဈေးနှုန်းစာရင်း</CardTitle>
        {loading ? (
          <LoadingState />
        ) : damageItems.length === 0 && damageCharges.length === 0 ? (
          <p className="mt-3 text-sm text-slate-600 dark:text-sky-200/75">မရှိသေးပါ</p>
        ) : (
          <>
            {damageItems.length > 0 && (
              <ul className="mt-1 divide-y divide-slate-200/70 dark:divide-sky-300/10">
                {damageItems.map((it) => (
                  <li
                    key={it.id}
                    className="flex items-baseline justify-between gap-2 py-2 text-sm"
                  >
                    <span className="min-w-0">{it.name}</span>
                    <span className="shrink-0 font-semibold tabular-nums">
                      {formatMMK(it.unit_price)}
                    </span>
                  </li>
                ))}
              </ul>
            )}
            {damageCharges.length > 0 && (
              <>
                <p className="mt-3 text-xs font-medium text-slate-600 dark:text-sky-200/75">
                  နောက်ဆုံး ပျက်စီးမှု စရိတ်များ
                </p>
                <ul className="divide-y divide-slate-200/70 dark:divide-sky-300/10">
                  {damageCharges.slice(0, 3).map((c) => (
                    <li
                      key={c.id}
                      className="flex items-baseline justify-between gap-2 py-2 text-sm"
                    >
                      <span className="min-w-0">
                        {c.item_name} × {c.qty.toLocaleString('en-US')}
                        <span className="block text-xs text-slate-600 dark:text-sky-200/70">
                          {c.charge_date}
                        </span>
                      </span>
                      <span className="shrink-0 font-semibold tabular-nums">
                        {formatMMK(c.total)}
                      </span>
                    </li>
                  ))}
                </ul>
              </>
            )}
          </>
        )}
      </Card>

      <Card>
        <CardTitle>နောက်ဆုံး မှတ်တမ်းများ</CardTitle>
        {loading ? (
          <LoadingState />
        ) : latest.length === 0 ? (
          <p className="mt-3 text-sm text-slate-600 dark:text-sky-200/75">မရှိသေးပါ</p>
        ) : (
          <ul className="mt-1 divide-y divide-slate-200/70 dark:divide-sky-300/10">
            {latest.map((r) => {
              const bottleOnly = r.kind === 'entry' && r.delivered === 0
              return (
                <li
                  key={`${r.kind}:${r.id}`}
                  className="flex items-baseline justify-between gap-2 py-2.5 text-sm"
                >
                  <span className="min-w-0">
                    {bottleOnly ? (
                      <>
                        ဗူးခွံသီးသန့် ပြန်ယူ — ပြန်အပ်{' '}
                        {r.returned.toLocaleString('en-US')} ဗူး
                      </>
                    ) : r.kind === 'entry' ? (
                      <>
                        ပို့ဆောင်မှု — {r.delivered.toLocaleString('en-US')} ဗူး ပို့ ·{' '}
                        {r.returned.toLocaleString('en-US')} ဗူး ပြန်
                      </>
                    ) : (
                      <>ငွေပေးချေမှု</>
                    )}
                    <span className="block text-xs text-slate-600 dark:text-sky-200/70">
                      {r.date}
                      {r.receiver ? ` · လက်ခံသူ ${r.receiver}` : ''}
                    </span>
                  </span>
                  {!bottleOnly && (
                    <span className="shrink-0 font-semibold tabular-nums">
                      {formatMMK(r.amount)}
                    </span>
                  )}
                </li>
              )
            })}
          </ul>
        )}
      </Card>

      {!loading && (
        <Link to="/my" className={`${btnPrimaryCls} w-full`}>
          ကျွန်ုပ်၏ စာရင်း အပြည့်အစုံ
        </Link>
      )}
    </>
  )
}

function BottleStockSummaryCard({
  summary,
  loaded,
  loadError,
  onRetry,
}: {
  summary: BottleStockSummary | null
  loaded: boolean
  loadError: string | null
  onRetry: () => void
}) {
  if (!loaded) return null

  if (!summary) {
    return (
      <div
        className="flex flex-wrap items-center justify-between gap-2 rounded-2xl border border-red-300/80 bg-red-50/85 px-4 py-3 text-sm text-red-700 shadow-card dark:border-red-500/35 dark:bg-red-950/50 dark:text-red-300"
        role="alert"
      >
        <span className="flex items-center gap-2">
          <NavIcon to="/inventory" className="h-4 w-4 shrink-0" />
          <span>ဗူးလက်ကျန်စာရင်း ဖတ်လို့မရပါ — {loadError ?? 'ပြန်စမ်းပါ'}</span>
        </span>
        <SecondaryButton size="sm" onClick={onRetry}>
          ပြန်စမ်းပါ
        </SecondaryButton>
      </div>
    )
  }

  const stockPill = deriveBottleStockPill(summary)

  return (
    <div className="space-y-1.5">
      <Link
        to="/inventory"
        className="glass-surface block rounded-2xl border px-4 py-3.5 transition hover:border-brand-400 active:scale-[0.99] dark:hover:border-sky-400/50"
      >
        <div className="flex flex-wrap items-center justify-between gap-2">
          <span className="flex flex-wrap items-center gap-2 text-sm font-semibold text-[#0c2338] dark:text-sky-50">
            <span
              aria-hidden="true"
              className="flex h-8 w-8 shrink-0 items-center justify-center rounded-xl bg-sky-100/90 text-brand-700 dark:bg-sky-900/60 dark:text-sky-300"
            >
              <WaterBottle20LIcon className="h-4 w-4" strokeWidth={ICON_STROKE} />
            </span>
            <span>ဗူးလက်ကျန်စာရင်း</span>
            {stockPill && (
              <span
                className={`inline-flex items-center rounded-full px-2.5 py-0.5 text-xs font-semibold ${
                  stockPill.tone === 'red'
                    ? 'bg-red-100/90 text-red-700 dark:bg-red-950/60 dark:text-red-300'
                    : 'bg-amber-100/90 text-amber-900 dark:bg-amber-950/60 dark:text-amber-200'
                }`}
              >
                {stockPill.label}
              </span>
            )}
          </span>
          <span className="inline-flex items-center gap-0.5 text-xs font-semibold text-brand-700 dark:text-sky-300">
            <span>ကြည့်ရန်</span>
            <ChevronRight className="h-4 w-4" strokeWidth={ICON_STROKE} aria-hidden="true" />
          </span>
        </div>
        {summary.initialized ? (
          <p className="mt-2 text-sm tabular-nums text-slate-700 dark:text-sky-100/90">
            ဗူးစုစုပေါင်း{' '}
            <strong className="font-bold text-[#0c2338] dark:text-sky-50">
              {summary.fleet_total.toLocaleString('en-US')}
            </strong>{' '}
            · ကိုယ်စားလှယ်{' '}
            <strong className="font-bold text-[#0c2338] dark:text-sky-50">
              {summary.with_agents.toLocaleString('en-US')}
            </strong>{' '}
            · စက်ရုံ{' '}
            <strong className="font-bold text-[#0c2338] dark:text-sky-50">
              {summary.at_factory.toLocaleString('en-US')}
            </strong>
          </p>
        ) : (
          <p className="mt-2 text-sm font-medium text-amber-800 dark:text-amber-300">
            ဗူးစတော့ စတင်သတ်မှတ်ရန် ကျန်နေပါတယ်
          </p>
        )}
      </Link>
      {loadError && (
        <div
          className="flex flex-wrap items-center justify-between gap-2 rounded-xl border border-red-300/80 bg-red-50/85 px-3 py-1.5 text-xs text-red-700 dark:border-red-500/35 dark:bg-red-950/50 dark:text-red-300"
          role="alert"
        >
          <span>ဗူးလက်ကျန်စာရင်း အသစ်မတင်နိုင်ပါ — {loadError}</span>
          <button
            type="button"
            onClick={onRetry}
            className="min-h-[44px] font-semibold underline underline-offset-2"
          >
            ပြန်စမ်းပါ
          </button>
        </div>
      )}
    </div>
  )
}

export default function HomePage() {
  const { profile, isPrimaryOwner, isOM } = useAuth()
  const role = profile?.role
  const [viewedDate, setViewedDate] = useState(todayYangon())

  // Shared OM-only state — fetched ONCE on mount + visibilitychange (NEVER in 30s interval)
  const [attention, setAttention] = useState<HomeAttentionCounts | null>(null)
  const [attentionLoaded, setAttentionLoaded] = useState(false)
  const [attentionError, setAttentionError] = useState<string | null>(null)

  const [bottleStock, setBottleStock] = useState<BottleStockSummary | null>(null)
  const [bottleStockLoaded, setBottleStockLoaded] = useState(false)
  const [bottleStockError, setBottleStockError] = useState<string | null>(null)

  const [monitor, setMonitor] = useState<{ red: number; urgentSilence: number } | null>(null)
  const [monitorLoaded, setMonitorLoaded] = useState(false)
  const [monitorError, setMonitorError] = useState<string | null>(null)

  // Shared primary-owner backup status (used by both HomeAttentionStrip and BackupCard)
  const [lastBackup, setLastBackup] = useState<string | null>(null)
  const [lastBackupStatus, setLastBackupStatus] = useState<'loading' | 'ready' | 'error'>('loading')
  const [lastBackupError, setLastBackupError] = useState<string | null>(null)

  const loadAttention = useCallback(async () => {
    if (!isOM) return
    const { data, error } = await supabase.rpc('home_attention_counts')
    if (error) {
      setAttentionError(friendlyError(error))
      setAttentionLoaded(true)
      return
    }
    const parsed = parseHomeAttentionCounts(data)
    if (parsed) {
      setAttention(parsed)
      setAttentionError(null)
    } else {
      setAttentionError('အာရုံစိုက်ရန် စာရင်း ဖတ်လို့မရပါ')
    }
    setAttentionLoaded(true)
  }, [isOM])

  const loadBottleStock = useCallback(async () => {
    if (!isOM) return
    const { data, error } = await supabase.rpc('bottle_stock_summary')
    if (error) {
      setBottleStockError(friendlyError(error))
      setBottleStockLoaded(true)
      return
    }
    const row = Array.isArray(data)
      ? (data[0] as BottleStockSummary | undefined)
      : (data as BottleStockSummary | null)
    if (row) {
      setBottleStock(row)
      setBottleStockError(null)
    } else {
      setBottleStockError('ဗူးလက်ကျန်စာရင်း ဖတ်လို့မရပါ')
    }
    setBottleStockLoaded(true)
  }, [isOM])

  const loadMonitor = useCallback(async () => {
    if (!isOM) return
    const { data, error } = await supabase.rpc('agent_bottle_monitor')
    if (error) {
      setMonitorError(friendlyError(error))
      setMonitorLoaded(true)
      return
    }
    const rows = parseMonitorRows(data)
    const counts = summarizeMonitorCounts(rows)
    const silence = summarizeSilenceAlerts(rows)
    setMonitor({ red: counts.red, urgentSilence: silence.urgent.length })
    setMonitorError(null)
    setMonitorLoaded(true)
  }, [isOM])

  const loadLastBackup = useCallback(async () => {
    if (!isPrimaryOwner) return
    setLastBackupStatus('loading')
    setLastBackupError(null)
    const res = await getLastBackupAt()
    if (!res.ok) {
      setLastBackupStatus('error')
      setLastBackupError(friendlyError(res.error))
      return
    }
    setLastBackup(res.value)
    setLastBackupStatus('ready')
  }, [isPrimaryOwner])

  // D2: Heavy analytical RPC agent_bottle_monitor() runs ONCE on Home mount
  // (OM only) and NEVER on visibilitychange/focus return.
  useEffect(() => {
    if (!isOM) return
    void loadMonitor()
  }, [isOM, loadMonitor])

  // Lightweight summary RPCs + primary-owner backup status run on mount and
  // refresh once on visibilitychange (single resume listener — D4).
  useEffect(() => {
    if (!isOM) return
    void loadAttention()
    void loadBottleStock()
    if (isPrimaryOwner) void loadLastBackup()
    const onVisible = () => {
      if (document.visibilityState === 'visible') {
        void loadAttention()
        void loadBottleStock()
        if (isPrimaryOwner) void loadLastBackup()
      }
    }
    document.addEventListener('visibilitychange', onVisible)
    return () => {
      document.removeEventListener('visibilitychange', onVisible)
    }
  }, [isOM, isPrimaryOwner, loadAttention, loadBottleStock, loadLastBackup])

  const backupOverdue =
    isPrimaryOwner && lastBackupStatus === 'ready' && isBackupOverdue(lastBackup)

  return (
    <div className="space-y-4 lg:space-y-6">
      <PageHeader
        title="ပင်မ"
        subtitle={homeSubtitleForDate({
          role,
          viewedDate,
          today: todayYangon(),
        })}
      />

      {isOM && (
        <HomeAttentionStrip
          counts={attention}
          countsLoaded={attentionLoaded}
          countsError={attentionError}
          onRetryCounts={() => void loadAttention()}
          bottleStock={bottleStock}
          bottleStockLoaded={bottleStockLoaded}
          bottleStockError={bottleStockError}
          onRetryBottleStock={() => void loadBottleStock()}
          monitor={monitor}
          monitorLoaded={monitorLoaded}
          monitorError={monitorError}
          onRetryMonitor={() => void loadMonitor()}
          isPrimaryOwner={isPrimaryOwner}
          backupStatus={lastBackupStatus}
          backupError={lastBackupError}
          backupOverdue={backupOverdue}
          onRetryBackup={() => void loadLastBackup()}
        />
      )}

      {isOM && (
        <BottleStockSummaryCard
          summary={bottleStock}
          loaded={bottleStockLoaded}
          loadError={bottleStockError}
          onRetry={() => void loadBottleStock()}
        />
      )}

      {role === 'agent' ? (
        <AgentHome />
      ) : (
        <Dashboard attention={attention} onDateChange={setViewedDate} />
      )}

      {/* Management tools: visually demoted below the daily summary.
          PIN changes are not here. Only the owner sets a PIN, from the
          Users page, through admin_reset_pin. */}
      {isOM && (
        <section className="space-y-3">
          <h2 className="px-0.5 text-base font-bold text-[#0c2338] dark:text-sky-50">
            စီမံခန့်ခွဲမှု
          </h2>
          <div className="grid items-start gap-4 lg:grid-cols-3">
            {isPrimaryOwner && (
              <BackupCard
                last={lastBackup}
                lastStatus={lastBackupStatus}
                lastError={lastBackupError}
                onReload={loadLastBackup}
              />
            )}
            <MonthLockCard collapsible />
          </div>
        </section>
      )}
    </div>
  )
}
