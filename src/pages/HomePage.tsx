import { useCallback, useEffect, useRef, useState } from 'react'
import { Link } from 'react-router-dom'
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
import { NavIcon } from '../components/icons'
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
  btnSecondaryCls,
  inputCls,
} from '../components/ui'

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
            className="mt-2 flex flex-wrap items-center justify-between gap-2 rounded-xl border border-red-200 bg-red-50/70 px-3 py-2 text-sm text-red-700 dark:border-red-900 dark:bg-red-950/30 dark:text-red-300"
            role="alert"
          >
            <span>Backup အချိန် ဖတ်လို့မရပါ — {lastError ?? 'ပြန်စမ်းပါ'}</span>
            <SecondaryButton size="sm" onClick={() => void onReload()}>
              ပြန်စမ်းပါ
            </SecondaryButton>
          </div>
        ) : (
          <>
            <p className="mt-1 text-sm opacity-80">
              နောက်ဆုံး backup:{' '}
              {lastStatus === 'loading'
                ? 'စစ်ဆေးနေပါတယ်…'
                : last
                  ? fmtDateTime12(last)
                  : 'တစ်ခါမှ မလုပ်ရသေးပါ'}
            </p>
            {overdue && (
              <p className="mt-1 text-sm font-medium text-amber-700 dark:text-amber-300">
                ⚠️ Backup လုပ်ရန် ကျန်နေပါတယ် — တစ်ပတ်မှာ တစ်ကြိမ်တော့ လုပ်ပေးပါ
              </p>
            )}
          </>
        )}
        <PrimaryButton onClick={onExport} disabled={busy} className="mt-3 w-full">
          {busy ? 'ထုတ်နေပါတယ်…' : '⬇ Backup ဒေါင်းလုပ်'}
        </PrimaryButton>
        <p className="mt-2 text-xs opacity-70">
          မှတ်တမ်း များရင် ထုတ်တာ ၂–၃ မိနစ် ကြာနိုင်ပါတယ် — ပြီးတဲ့ထိ စောင့်ပေးပါ၊ စာမျက်နှာ မပိတ်ပါနဲ့။
        </p>
        <div className="mt-4 border-t border-stone-200/80 pt-3 dark:border-neutral-800">
          <p className="text-sm font-medium">လစဉ် မှတ်တမ်း ထုတ်ရန် (စာရင်းကိုင် အတွက်)</p>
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
      return 'bg-emerald-100 text-emerald-800 dark:bg-emerald-950/60 dark:text-emerald-200'
    case 'short':
      return 'bg-red-100 text-red-700 dark:bg-red-950/60 dark:text-red-300'
    case 'over':
      return 'bg-sky-100 text-sky-800 dark:bg-sky-950/60 dark:text-sky-200'
    case 'pending':
      return 'bg-amber-100 text-amber-900 dark:bg-amber-950/60 dark:text-amber-200'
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
      className={`inline-flex items-center rounded-full px-2 py-0.5 text-xs font-semibold tabular-nums ${handoverBadgeCls(status.kind)}`}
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
    'min-h-[44px] rounded-xl border border-stone-300 bg-white px-3 py-2 text-sm shadow-sm outline-none focus:border-brand-500 focus:ring-2 focus:ring-brand-500/40 dark:border-neutral-700 dark:bg-neutral-900'

  const tileLinkCls =
    'block min-h-[44px] h-full rounded-2xl transition active:scale-[0.99] focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-brand-500'
  const interactiveCardCls = 'h-full hover:border-brand-400 dark:hover:border-brand-700'

  const paymentSplitSub =
    figs.payments > 0
      ? `ငွေသား ${formatMMK(figs.paymentCash)} · ဒစ်ဂျစ်တယ် ${formatMMK(figs.paymentDigital)}`
      : undefined

  const initialLoadFailed = !loading && !hasLoaded && msg !== null

  return (
    <>
      <Card>
        <CardTitle
          action={
            <input
              type="date"
              value={date}
              max={todayStr}
              onChange={(e) => {
                const today = todayYangon()
                setTodayStr((prev) => (prev === today ? prev : today))
                const next = normalizeDateInput(e.target.value, today)
                setDate(next.date)
                setFollowingToday(next.followingToday)
              }}
              className={dateInputCls}
            />
          }
        >
          နေ့စဉ် မြင်ကွင်း
        </CardTitle>
        {loading ? (
          <LoadingState />
        ) : initialLoadFailed ? (
          <div
            className="mt-3 flex flex-wrap items-center justify-between gap-2 rounded-xl border border-red-200 bg-red-50/70 px-3.5 py-3 text-sm text-red-700 dark:border-red-900 dark:bg-red-950/30 dark:text-red-300"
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
          <>
            {msg && (
              <div
                className="mt-2 flex flex-wrap items-center justify-between gap-2 rounded-xl border border-red-200 bg-red-50/70 px-3 py-2 text-sm text-red-700 dark:border-red-900 dark:bg-red-950/30 dark:text-red-300"
                role="alert"
              >
                <span>{msg}</span>
                <SecondaryButton size="sm" onClick={() => void load(date)}>
                  ပြန်စမ်းပါ
                </SecondaryButton>
              </div>
            )}

            <h3 className="mt-3 text-xs font-bold text-stone-500 dark:text-neutral-400">
              ငွေစာရင်း
            </h3>
            {isOM ? (
              <div className="mt-1.5 grid grid-cols-2 gap-2.5 md:grid-cols-3">
                <StatCard label="ကျသင့်ငွေ" value={<AnimMoney value={figs.sales} />} />
                <StatCard
                  label="လက်ခံငွေ စုစုပေါင်း"
                  tone="brand"
                  value={<AnimMoney value={netCash} />}
                  sub={
                    figs.entryCash > 0 ? `ပို့ချိန် ${formatMMK(figs.entryCash)}` : undefined
                  }
                />
                <Link to="/payments" className={tileLinkCls}>
                  <StatCard
                    label="ကြွေးကောက်ငွေ →"
                    value={<AnimMoney value={figs.payments} />}
                    sub={paymentSplitSub}
                    className={interactiveCardCls}
                  />
                </Link>
                <Link to="/expenses" className={tileLinkCls}>
                  <StatCard
                    label="အသုံးစရိတ် →"
                    value={<AnimMoney value={expenseTotal} />}
                    className={interactiveCardCls}
                  />
                </Link>
                <StatCard
                  label="အသားတင် ငွေ"
                  tone={netCashAfterExpenses < 0 ? 'danger' : 'brand'}
                  value={<AnimMoney value={netCashAfterExpenses} />}
                />
                <Link to="/collections" className={tileLinkCls}>
                  <StatCard
                    label="လက်ရှိ စုစုပေါင်း ရရန်ကျန်ငွေ →"
                    tone={attention && attention.total_receivable > 0 ? 'amber' : 'default'}
                    value={attention ? <AnimMoney value={attention.total_receivable} /> : '—'}
                    sub={
                      attention && attention.overdue60_amount > 0
                        ? `ရက် ၆၀ ကျော်: ${formatMMK(attention.overdue60_amount)}`
                        : undefined
                    }
                    className={interactiveCardCls}
                  />
                </Link>
              </div>
            ) : (
              <div className="mt-1.5 grid grid-cols-2 gap-2.5 md:grid-cols-4">
                <StatCard label="ကျသင့်ငွေ" value={<AnimMoney value={figs.sales} />} />
                <StatCard label="ပို့ချိန် လက်ခံငွေ" value={<AnimMoney value={figs.entryCash} />} />
                <Link to="/payments" className={tileLinkCls}>
                  <StatCard
                    label="ကြွေးကောက်ငွေ →"
                    value={<AnimMoney value={figs.payments} />}
                    sub={paymentSplitSub}
                    className={interactiveCardCls}
                  />
                </Link>
                <StatCard
                  label="လက်ခံငွေ စုစုပေါင်း"
                  tone="brand"
                  value={<AnimMoney value={netCash} />}
                />
              </div>
            )}

            <h3 className="mt-4 text-xs font-bold text-stone-500 dark:text-neutral-400">
              ဗူးစာရင်း
            </h3>
            <div className="mt-1.5 grid grid-cols-2 gap-2.5">
              <Link to="/entries" className={tileLinkCls}>
                <StatCard
                  label="ပို့ဗူး →"
                  value={
                    <>
                      <AnimCount value={figs.out} /> ဗူး
                    </>
                  }
                  sub={`ပို့ဆောင်မှု ${figs.trips.toLocaleString('en-US')} ခု`}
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
              />
            </div>

            {/* Narrow phones: one full-width row each, icon beside the
                label, so the wording stays on one line. sm+ is wide
                enough for the original two-column row. */}
            <div className="mt-3 flex flex-col gap-2.5 sm:grid sm:grid-cols-2">
              <Link to="/entries" className={`${btnPrimaryCls} w-full`}>
                <NavIcon to="/entries" className="h-5 w-5 shrink-0" />
                <span className="min-w-0 text-center">ပို့ဆောင်မှု ထည့်ရန် / ကြည့်ရန်</span>
              </Link>
              <Link to="/payments" className={`${btnSecondaryCls} w-full`}>
                <NavIcon to="/payments" className="h-5 w-5 shrink-0" />
                <span className="min-w-0 text-center">ငွေကောက်ခံမှု</span>
              </Link>
            </div>
          </>
        )}
      </Card>

      {staffView && !loading && hasLoaded && (
        <Card>
          <CardTitle
            action={
              isOM ? (
                <Link
                  to="/handover"
                  className="text-xs font-medium text-brand-700 hover:underline dark:text-brand-300"
                >
                  ငွေလွှဲအပ် →
                </Link>
              ) : undefined
            }
          >
            ဝန်ထမ်းအလိုက် အကျဉ်းချုပ်
          </CardTitle>
          {empRows.length === 0 ? (
            <p className="mt-3 text-sm text-stone-500 dark:text-neutral-400">
              ဤရက်တွင် မှတ်တမ်း မရှိပါ
            </p>
          ) : (
            <>
              {/* Phone: one card per employee — stat grid in the Agent
                  Detail StatCard arrangement (small label above, large value
                  below) so a label never shares a line with its value. */}
              <div className="mt-3 space-y-2.5 md:hidden">
                {empRows.map((r) => (
                  <div
                    key={r.id}
                    className="rounded-xl border border-stone-200/80 p-3 dark:border-neutral-800"
                  >
                    {isOM ? (
                      <Link
                        to="/handover"
                        className="flex min-h-[36px] flex-wrap items-center justify-between gap-2 rounded-lg transition active:opacity-75"
                      >
                        <span className="font-semibold text-brand-800 dark:text-brand-200">
                          {r.name}
                        </span>
                        <span className="flex items-center gap-1.5">
                          <HandoverBadge status={r.handover} />
                          <span className="text-xs text-stone-400 dark:text-neutral-500">→</span>
                        </span>
                      </Link>
                    ) : (
                      <div className="font-semibold">{r.name}</div>
                    )}
                    <dl className="mt-2.5 grid grid-cols-2 gap-x-4 gap-y-3">
                      <div>
                        <dt className="text-xs font-medium text-stone-500 dark:text-neutral-400">ပို့အရေအတွက်</dt>
                        <dd className="mt-1 text-lg font-semibold tabular-nums">
                          {r.trips}
                          {r.bottleOnlyTrips > 0 && (
                            <span className="block text-xs font-normal text-stone-500 dark:text-neutral-400">
                              ဗူးခွံသီးသန့် {r.bottleOnlyTrips.toLocaleString('en-US')} ခရီး
                            </span>
                          )}
                        </dd>
                      </div>
                      <div>
                        <dt className="text-xs font-medium text-stone-500 dark:text-neutral-400">ပို့</dt>
                        <dd className="mt-1 text-lg font-semibold tabular-nums">{r.out}</dd>
                      </div>
                      <div>
                        <dt className="text-xs font-medium text-stone-500 dark:text-neutral-400">ပြန်</dt>
                        <dd className="mt-1 text-lg font-semibold tabular-nums">{r.in}</dd>
                      </div>
                      <div>
                        <dt className="text-xs font-medium text-stone-500 dark:text-neutral-400">ဒီနေ့ ကြွေးကျန်</dt>
                        <dd className={`mt-1 text-lg font-semibold tabular-nums ${r.debt > 0 ? 'text-red-600 dark:text-red-400' : ''}`}>
                          {formatMMK(r.debt)}
                        </dd>
                      </div>
                      <div>
                        <dt className="text-xs font-medium text-stone-500 dark:text-neutral-400">လက်ခံငွေ</dt>
                        <dd className="mt-1 text-lg font-semibold tabular-nums">{formatMMK(r.cash)}</dd>
                      </div>
                      <div>
                        <dt className="text-xs font-medium text-stone-500 dark:text-neutral-400">ကောက်ခံငွေ</dt>
                        <dd className="mt-1 text-lg font-semibold tabular-nums">{formatMMK(r.payments)}</dd>
                      </div>
                      <div className="col-span-2 border-t border-stone-100 pt-2 dark:border-neutral-800/80">
                        <dt className="text-xs font-medium text-stone-500 dark:text-neutral-400">လက်ခံငွေ စုစုပေါင်း</dt>
                        <dd className="mt-1 text-lg font-bold tabular-nums text-brand-700 dark:text-brand-300">
                          {formatMMK(r.totalCash)}
                          {r.digitalPayments > 0 && (
                            <span className="block text-xs font-normal text-stone-500 dark:text-neutral-400">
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
                    <tr className="border-b border-stone-200 text-left text-stone-500 dark:border-neutral-800 dark:text-neutral-400">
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
                      <tr key={r.id} className="border-b border-stone-100 last:border-0 dark:border-neutral-800/70">
                        <td className="py-2 pr-2 font-medium">
                          {isOM ? (
                            <Link
                              to="/handover"
                              className="text-brand-800 hover:underline dark:text-brand-200"
                            >
                              {r.name}
                            </Link>
                          ) : (
                            r.name
                          )}
                        </td>
                        <td className="py-2 pr-2 text-right tabular-nums">
                          {r.trips}
                          {r.bottleOnlyTrips > 0 && (
                            <span className="block text-xs text-stone-500 dark:text-neutral-400">
                              ဗူးခွံသီးသန့် {r.bottleOnlyTrips}
                            </span>
                          )}
                        </td>
                        <td className="py-2 pr-2 text-right tabular-nums">{r.out}</td>
                        <td className="py-2 pr-2 text-right tabular-nums">{r.in}</td>
                        <td className="py-2 pr-2 text-right tabular-nums">{formatMMK(r.cash)}</td>
                        <td className={`py-2 pr-2 text-right tabular-nums ${r.debt > 0 ? 'font-medium text-red-600 dark:text-red-400' : ''}`}>
                          {formatMMK(r.debt)}
                        </td>
                        <td className="py-2 pr-2 text-right tabular-nums">{formatMMK(r.payments)}</td>
                        <td className="py-2 pr-2 text-right font-semibold tabular-nums text-brand-700 dark:text-brand-300">
                          {formatMMK(r.totalCash)}
                          {r.digitalPayments > 0 && (
                            <span className="block text-xs font-normal text-stone-500 dark:text-neutral-400">
                              ဒစ်ဂျစ်တယ် {formatMMK(r.digitalPayments)}
                            </span>
                          )}
                        </td>
                        {isOM && (
                          <td className="py-2 text-right">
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
        <p className="mt-1 text-sm opacity-80">အကောင့် ချိတ်ဆက်မှု မရှိသေးပါ</p>
      </Card>
    )
  }

  if (!loading && !hasLoaded && msg !== null) {
    return (
      <Card>
        <CardTitle>ကျွန်ုပ်၏ စာရင်း</CardTitle>
        <div
          className="mt-3 flex flex-wrap items-center justify-between gap-2 rounded-xl border border-red-200 bg-red-50/70 px-3.5 py-3 text-sm text-red-700 dark:border-red-900 dark:bg-red-950/30 dark:text-red-300"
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
          <p className="mt-1.5 px-0.5 text-xs text-stone-500 dark:text-neutral-400">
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
            <StatCard label="ယနေ့ ပို့ဗူး" value={`${figs.todayOut.toLocaleString('en-US')} ဗူး`} />
            <StatCard label="ယနေ့ ဗူးခွံပြန်" value={`${figs.todayIn.toLocaleString('en-US')} ဗူး`} />
            <StatCard label="ယနေ့ ကျသင့်ငွေ" value={formatMMK(figs.todaySales)} />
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
            />
            <StatCard label="ကိုင်ထားဗူး" value={`${figs.held.toLocaleString('en-US')} ဗူး`} />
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
          <p className="mt-3 text-sm text-stone-500 dark:text-neutral-400">မရှိသေးပါ</p>
        ) : (
          <>
            {damageItems.length > 0 && (
              <ul className="mt-1 divide-y divide-stone-100 dark:divide-neutral-800/70">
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
                <p className="mt-3 text-xs font-medium text-stone-500 dark:text-neutral-400">
                  နောက်ဆုံး ပျက်စီးမှု စရိတ်များ
                </p>
                <ul className="divide-y divide-stone-100 dark:divide-neutral-800/70">
                  {damageCharges.slice(0, 3).map((c) => (
                    <li
                      key={c.id}
                      className="flex items-baseline justify-between gap-2 py-2 text-sm"
                    >
                      <span className="min-w-0">
                        {c.item_name} × {c.qty.toLocaleString('en-US')}
                        <span className="block text-xs text-stone-500 dark:text-neutral-400">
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
          <p className="mt-3 text-sm text-stone-500 dark:text-neutral-400">မရှိသေးပါ</p>
        ) : (
          <ul className="mt-1 divide-y divide-stone-100 dark:divide-neutral-800/70">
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
                    <span className="block text-xs text-stone-500 dark:text-neutral-400">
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
        className="flex flex-wrap items-center justify-between gap-2 rounded-2xl border border-red-200 bg-red-50/70 px-4 py-3 text-sm text-red-700 shadow-card dark:border-red-900 dark:bg-red-950/30 dark:text-red-300"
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
        className="block rounded-2xl border border-stone-200/90 bg-white px-4 py-3.5 shadow-card transition hover:border-brand-400 active:scale-[0.99] dark:border-neutral-800 dark:bg-neutral-900 dark:hover:border-brand-700"
      >
        <div className="flex flex-wrap items-center justify-between gap-2">
          <span className="flex flex-wrap items-center gap-2 text-sm font-semibold">
            <NavIcon to="/inventory" className="h-4 w-4 shrink-0 text-brand-700 dark:text-brand-300" />
            <span>ဗူးလက်ကျန်စာရင်း</span>
            {stockPill && (
              <span
                className={`inline-flex items-center rounded-full px-2 py-0.5 text-xs font-semibold ${
                  stockPill.tone === 'red'
                    ? 'bg-red-100 text-red-700 dark:bg-red-950/60 dark:text-red-300'
                    : 'bg-amber-100 text-amber-900 dark:bg-amber-950/60 dark:text-amber-200'
                }`}
              >
                {stockPill.label}
              </span>
            )}
          </span>
          <span className="text-xs font-medium text-brand-700 dark:text-brand-300">ကြည့်ရန် →</span>
        </div>
        {summary.initialized ? (
          <p className="mt-1.5 text-sm tabular-nums text-stone-700 dark:text-neutral-200">
            ဗူးစုစုပေါင်း{' '}
            <strong className="font-bold">{summary.fleet_total.toLocaleString('en-US')}</strong> ·{' '}
            ကိုယ်စားလှယ်{' '}
            <strong className="font-bold">{summary.with_agents.toLocaleString('en-US')}</strong> ·{' '}
            စက်ရုံ{' '}
            <strong className="font-bold">{summary.at_factory.toLocaleString('en-US')}</strong>
          </p>
        ) : (
          <p className="mt-1.5 text-sm text-amber-700 dark:text-amber-300">
            ဗူးစတော့ စတင်သတ်မှတ်ရန် ကျန်နေပါတယ်
          </p>
        )}
      </Link>
      {loadError && (
        <div
          className="flex flex-wrap items-center justify-between gap-2 rounded-xl border border-red-200 bg-red-50/70 px-3 py-1.5 text-xs text-red-700 dark:border-red-900 dark:bg-red-950/30 dark:text-red-300"
          role="alert"
        >
          <span>ဗူးလက်ကျန်စာရင်း အသစ်မတင်နိုင်ပါ — {loadError}</span>
          <button
            type="button"
            onClick={onRetry}
            className="font-semibold underline underline-offset-2"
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
          <h2 className="px-0.5 text-base font-bold">စီမံခန့်ခွဲမှု</h2>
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
