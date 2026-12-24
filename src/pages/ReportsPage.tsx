import {
  Suspense,
  lazy,
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  type ReactNode,
} from 'react'
import { Link } from 'react-router-dom'
import {
  AlertTriangle,
  Banknote,
  BarChart3,
  Clock,
  Download,
  HandCoins,
  Printer,
  ReceiptText,
  TrendingDown,
  TrendingUp,
  Wallet,
} from 'lucide-react'
import { useAuth } from '../context/AuthContext'
import { supabase } from '../lib/supabase'
import { friendlyError } from '../lib/friendlyError'
import { fetchAll } from '../lib/fetchAll'
import { formatMMK, personName, todayYangon, type Agent } from '../lib/types'
import { parseMoneyInt } from '../lib/moneyInput'
import { toYearMonth } from '../lib/expensesHelpers'
import {
  addDays,
  buildReportExcelSheets,
  computeQuickRange,
  countUnpaidTodayTrips,
  isWriteOffEligibleAgent,
  monthEnd,
  monthList,
  newWriteOffRequestId,
  validateReportRange,
  validateWriteOffInput,
  type AgentReport,
  type AgingRow,
  type Bucket,
  type EmployeePerfRow,
  type QuickRangePreset,
  type ReportSummaryInput,
  type TrendRow,
  type WriteOffLite,
} from '../lib/reportsHelpers'
import { ICON_STROKE, WaterBottle20LIcon } from '../components/icons'
import { MoneyInput } from '../components/MoneyInput'
import MonthLockCard from '../components/MonthLockCard'
import {
  Banner,
  Card,
  CardTitle,
  EmptyState,
  Field,
  LoadingState,
  PageHeader,
  PrimaryButton,
  SecondaryButton,
  StatCard,
  inputCls,
} from '../components/ui'

// Recharts is heavy — keep it in its own chunk, loaded only with this page's
// trend card.
const MonthlyTrendChart = lazy(() => import('../components/MonthlyTrendChart'))

interface EntryLite {
  id: string
  agent_id: string | null
  agent_name: string | null
  entry_date: string
  delivered_qty: number
  returned_qty: number
  amount: number
  amount_collected: number
  created_at: string
}

interface LinkedPayLite {
  source_entry_id: string | null
  amount: number
}

interface ProfileLite {
  id: string
  username: string
  display_name: string | null
}

interface DisputeLite {
  id: string
  status: string
}

interface ReportRpc extends ReportSummaryInput {
  employeePerf: EmployeePerfRow[]
  rangeWriteOffs: WriteOffLite[]
  hasData: boolean
  earliestYear: number | null
}

const EMPTY_REPORT: ReportSummaryInput = {
  sales: 0,
  damageCharges: 0,
  collected: 0,
  collectedCash: 0,
  collectedDigital: 0,
  writeOffs: 0,
  expenseTotal: 0,
  byCategory: [],
  payroll: 0,
  profit: 0,
  forfeitureIncome: 0,
  refunds: 0,
  depositLiability: 0,
  receivable: 0,
  receivableRaw: 0,
  aging: { d30: 0, d60: 0, d60p: 0 },
  agingRows: [],
  perAgent: [],
}

const BUCKET_LABELS: Record<Bucket, string> = {
  d30: 'ရက် ၃၀ အတွင်း',
  d60: 'ရက် ၃၁–၆၀',
  d60p: 'ရက် ၆၀ ကျော်',
}

const QUICK_PRESETS: { id: QuickRangePreset; label: string }[] = [
  { id: 'today', label: 'ဒီနေ့' },
  { id: 'this_month', label: 'ဒီလ' },
  { id: 'last_month', label: 'ပြီးခဲ့သည့်လ' },
  { id: 'this_year', label: 'ဒီနှစ်' },
]

type BriefSeverity = 'high' | 'warn' | 'info'
type BriefGroup = 'dispute' | 'debt' | 'sales'

interface BriefItem {
  group: BriefGroup
  severity: BriefSeverity
  text: string
}

const BRIEF_SEVERITY: Record<
  BriefSeverity,
  { label: string; rowCls: string; badgeCls: string }
> = {
  high: {
    label: 'အရေးကြီး',
    rowCls: 'border-red-300/80 bg-red-50/85 dark:border-red-500/35 dark:bg-red-950/40',
    badgeCls: 'bg-red-100 text-red-700 dark:bg-red-950/70 dark:text-red-300',
  },
  warn: {
    label: 'သတိပေးချက်',
    rowCls: 'border-amber-300/80 bg-amber-50/85 dark:border-amber-500/35 dark:bg-amber-950/40',
    badgeCls: 'bg-amber-100 text-amber-800 dark:bg-amber-900/70 dark:text-amber-200',
  },
  info: {
    label: 'အချက်အလက်',
    rowCls: 'border-sky-200/80 bg-sky-50/70 dark:border-sky-300/20 dark:bg-slate-800/55',
    badgeCls: 'bg-sky-100 text-sky-800 dark:bg-sky-900/60 dark:text-sky-200',
  },
}

export default function ReportsPage() {
  const { profile, isOM } = useAuth()
  const [today, setToday] = useState(() => todayYangon())
  const [from, setFrom] = useState(() => `${todayYangon().slice(0, 7)}-01`)
  const [to, setTo] = useState(() => monthEnd(todayYangon()))
  const [applied, setApplied] = useState(() => {
    const t = todayYangon()
    return { from: `${t.slice(0, 7)}-01`, to: monthEnd(t) }
  })
  const [rangeErr, setRangeErr] = useState<string | null>(null)

  const [agents, setAgents] = useState<Agent[]>([])
  const [profiles, setProfiles] = useState<ProfileLite[]>([])
  const [lockedMonths, setLockedMonths] = useState<Set<string>>(() => new Set())
  const [agentDebtById, setAgentDebtById] = useState<Map<string, number>>(() => new Map())

  const [reportData, setReportData] = useState<ReportRpc | null>(null)
  const [trend, setTrend] = useState<TrendRow[]>([])
  const [loading, setLoading] = useState(true)
  const [loadErr, setLoadErr] = useState<string | null>(null)
  const [showAgingDetail, setShowAgingDetail] = useState(false)
  const [exporting, setExporting] = useState(false)

  // Daily Brief (always about TODAY, independent of the applied range).
  const [openDisputes, setOpenDisputes] = useState(0)
  const [briefEntries, setBriefEntries] = useState<EntryLite[]>([])
  const [todayLinkedPaid, setTodayLinkedPaid] = useState<Map<string, number>>(() => new Map())
  const [briefAging, setBriefAging] = useState<Record<Bucket, number>>({
    d30: 0,
    d60: 0,
    d60p: 0,
  })
  const [focusDispute, setFocusDispute] = useState(true)
  const [focusDebt, setFocusDebt] = useState(true)
  const [focusSales, setFocusSales] = useState(true)

  // Write-off form (J-E / J-F / J6).
  const [woAgentId, setWoAgentId] = useState('')
  const [woAmount, setWoAmount] = useState('')
  const [woNote, setWoNote] = useState('')
  const [woConfirming, setWoConfirming] = useState(false)
  const [woRequestId, setWoRequestId] = useState(() => newWriteOffRequestId())
  const [woMsg, setWoMsg] = useState<string | null>(null)
  const [woOk, setWoOk] = useState<string | null>(null)
  const [woBusy, setWoBusy] = useState(false)
  const [okMsg, setOkMsg] = useState<string | null>(null)

  // Trend controls: rolling window size, or a full calendar year (SPEC.md:30).
  const [trendCount, setTrendCount] = useState<6 | 12 | 24>(12)
  const [trendYear, setTrendYear] = useState('')
  const [yearTrendRows, setYearTrendRows] = useState<TrendRow[]>([])
  const [yearTrendLoading, setYearTrendLoading] = useState(false)
  const [yearTrendErr, setYearTrendErr] = useState<string | null>(null)
  const [yearTrendReload, setYearTrendReload] = useState(0)

  const loadSeqRef = useRef(0)

  const resetWoConfirm = useCallback(() => {
    setWoConfirming(false)
    setWoRequestId(newWriteOffRequestId())
  }, [])

  const load = useCallback(async () => {
    const seq = ++loadSeqRef.current
    setLoading(true)
    setLoadErr(null)
    try {
      const { from: f, to: t } = applied
      const trendMonths = monthList(t.slice(0, 7), 24)
      const briefFrom = addDays(today, -7)

      const [agRows, pfRows, lockRes, dsp, bEn, linkedToday, rr, tm, ra, colRes] = await Promise.all([
        fetchAll<Agent>((a, b) =>
          supabase.from('agents').select('*').order('name').order('id').range(a, b),
        ),
        fetchAll<ProfileLite>((a, b) =>
          supabase
            .from('profiles')
            .select('id, username, display_name')
            .order('username')
            .order('id')
            .range(a, b),
        ),
        supabase.from('month_locks').select('month'),
        fetchAll<DisputeLite>((a, b) =>
          supabase
            .from('disputes')
            .select('id, status')
            .eq('status', 'open')
            .order('created_at', { ascending: true })
            .order('id', { ascending: true })
            .range(a, b),
        ),
        fetchAll<EntryLite>((a, b) =>
          supabase
            .from('daily_entries')
            .select('id, agent_id, agent_name, entry_date, delivered_qty, returned_qty, amount, amount_collected, created_at')
            .gte('entry_date', briefFrom)
            .lte('entry_date', today)
            .order('entry_date', { ascending: true })
            .order('created_at', { ascending: true })
            .order('id', { ascending: true })
            .range(a, b),
        ),
        fetchAll<LinkedPayLite>((a, b) =>
          supabase
            .from('agent_payments')
            .select('source_entry_id, amount')
            .eq('payment_date', today)
            .not('source_entry_id', 'is', null)
            .order('id', { ascending: true })
            .range(a, b),
        ),
        supabase.rpc('report_range', { p_from: f, p_to: t }),
        supabase.rpc('report_months', {
          p_from_month: trendMonths[0],
          p_months: 24,
          p_cap: t,
          p_exp_cap: t,
        }),
        supabase.rpc('report_aging', { p_as_of: today }),
        // Canonical live all-time debt per agent for the write-off form guard (J6).
        supabase.rpc('collections_summary', { p_from: null, p_to: null }),
      ])
      if (lockRes.error) throw new Error(lockRes.error.message)
      if (rr.error) throw new Error(rr.error.message)
      if (tm.error) throw new Error(tm.error.message)
      if (ra.error) throw new Error(ra.error.message)
      if (colRes.error) throw new Error(colRes.error.message)
      if (seq !== loadSeqRef.current) return

      const linkedMap = new Map<string, number>()
      for (const lp of linkedToday) {
        if (!lp.source_entry_id) continue
        linkedMap.set(
          lp.source_entry_id,
          (linkedMap.get(lp.source_entry_id) ?? 0) + (Number(lp.amount) || 0),
        )
      }

      const debtMap = new Map<string, number>()
      for (const c of (colRes.data ?? []) as { agent_id: string; outstanding: number }[]) {
        debtMap.set(c.agent_id, Number(c.outstanding) || 0)
      }

      setProfiles(pfRows)
      setAgents(agRows)
      setLockedMonths(
        new Set(((lockRes.data ?? []) as { month: string }[]).map((l) => toYearMonth(l.month))),
      )
      setAgentDebtById(debtMap)
      setReportData(rr.data as ReportRpc)
      setTrend((tm.data ?? []) as TrendRow[])
      setBriefAging((ra.data ?? { d30: 0, d60: 0, d60p: 0 }) as Record<Bucket, number>)
      setOpenDisputes(dsp.length)
      setBriefEntries(bEn)
      setTodayLinkedPaid(linkedMap)
    } catch (err) {
      if (seq !== loadSeqRef.current) return
      setLoadErr(friendlyError(err))
    } finally {
      if (seq === loadSeqRef.current) setLoading(false)
    }
  }, [applied, today])

  useEffect(() => {
    void load()
  }, [load])

  // Midnight Yangon rollover: update today & refresh Daily Brief / month locks (J8).
  useEffect(() => {
    const checkRollover = () => {
      if (document.visibilityState === 'hidden') return
      const nowToday = todayYangon()
      if (nowToday !== today) setToday(nowToday)
    }
    document.addEventListener('visibilitychange', checkRollover)
    window.addEventListener('focus', checkRollover)
    return () => {
      document.removeEventListener('visibilitychange', checkRollover)
      window.removeEventListener('focus', checkRollover)
    }
  }, [today])

  const report = useMemo<ReportSummaryInput>(() => {
    if (!reportData) return EMPTY_REPORT
    const perAgent = [...(reportData.perAgent ?? [])].sort(
      (a, b) => b.receivable - a.receivable || a.name.localeCompare(b.name),
    )
    const agingRows = [...(reportData.agingRows ?? [])].sort(
      (a, b) => b.days - a.days || b.amount - a.amount,
    )
    return {
      sales: Number(reportData.sales) || 0,
      damageCharges: Number(reportData.damageCharges) || 0,
      collected: Number(reportData.collected) || 0,
      collectedCash: Number(reportData.collectedCash) || 0,
      collectedDigital: Number(reportData.collectedDigital) || 0,
      writeOffs: Number(reportData.writeOffs) || 0,
      expenseTotal: Number(reportData.expenseTotal) || 0,
      byCategory: reportData.byCategory ?? [],
      payroll: Number(reportData.payroll) || 0,
      profit: Number(reportData.profit) || 0,
      forfeitureIncome: Number(reportData.forfeitureIncome) || 0,
      refunds: Number(reportData.refunds) || 0,
      depositLiability: Number(reportData.depositLiability) || 0,
      receivable: Number(reportData.receivable) || 0,
      receivableRaw: Number(reportData.receivableRaw) || 0,
      aging: reportData.aging ?? { d30: 0, d60: 0, d60p: 0 },
      agingRows: agingRows as AgingRow[],
      perAgent: perAgent as AgentReport[],
    }
  }, [reportData])

  const profileNameById = useMemo(
    () => new Map(profiles.map((p) => [p.id, personName(p)])),
    [profiles],
  )

  const employeePerf = useMemo(
    () => [...(reportData?.employeePerf ?? [])].sort((a, b) => b.total - a.total),
    [reportData],
  )

  const rangeWriteOffs = useMemo(
    () =>
      [...(reportData?.rangeWriteOffs ?? [])].sort(
        (a, b) =>
          b.writeoff_date.localeCompare(a.writeoff_date) ||
          b.created_at.localeCompare(a.created_at),
      ),
    [reportData],
  )

  // Per-year 12-month view (SPEC.md:30): ALWAYS fetch all 12 months of the
  // chosen calendar year (`p_cap: ${trendYear}-12-31`, independent of applied.to)
  // and surface errors honestly with a Retry button (fixes J4 & J7).
  useEffect(() => {
    if (!trendYear) {
      setYearTrendRows([])
      setYearTrendErr(null)
      setYearTrendLoading(false)
      return
    }
    let cancelled = false
    setYearTrendLoading(true)
    setYearTrendErr(null)
    ;(async () => {
      try {
        const yearEnd = `${trendYear}-12-31`
        const { data, error } = await supabase.rpc('report_months', {
          p_from_month: `${trendYear}-01`,
          p_months: 12,
          p_cap: yearEnd,
          p_exp_cap: yearEnd,
        })
        if (error) throw new Error(error.message)
        if (!cancelled) setYearTrendRows((data ?? []) as TrendRow[])
      } catch (err) {
        if (!cancelled) {
          setYearTrendRows([])
          setYearTrendErr(friendlyError(err))
        }
      } finally {
        if (!cancelled) setYearTrendLoading(false)
      }
    })()
    return () => {
      cancelled = true
    }
  }, [trendYear, yearTrendReload])

  const displayTrend = trendYear ? yearTrendRows : trend.slice(-trendCount)

  const momChange = (pick: (t: TrendRow) => number) => {
    if (trend.length < 2) return null
    const cur = pick(trend[trend.length - 1]!)
    const prev = pick(trend[trend.length - 2]!)
    if (prev === 0) return null
    return ((cur - prev) / Math.abs(prev)) * 100
  }
  const momProfit = momChange((t) => t.profit)
  const currentTrendMonth = trend.length ? trend[trend.length - 1]! : null
  const bestTrendMonth = displayTrend.length
    ? displayTrend.reduce((best, t) => (t.profit > best.profit ? t : best), displayTrend[0]!)
    : null

  const yearOptions = useMemo(() => {
    const cur = Number(today.slice(0, 4))
    const earliest = Math.min(cur, reportData?.earliestYear ?? cur)
    const out: string[] = []
    for (let y = cur; y >= earliest; y--) out.push(String(y))
    return out
  }, [reportData, today])

  // --- Daily Brief ---------------------------------------------------------
  const briefItems = useMemo<BriefItem[]>(() => {
    const items: BriefItem[] = []
    if (openDisputes > 0) {
      items.push({
        group: 'dispute',
        severity: 'high',
        text: `ဖွင့်ထားဆဲ အငြင်းပွားမှု ${openDisputes} ခု ရှိပါသည်`,
      })
    }
    if (briefAging.d60p > 0) {
      items.push({
        group: 'debt',
        severity: 'high',
        text: `ရက် ၆၀ ကျော် ကြွေး ${formatMMK(briefAging.d60p)} ရှိပါသည်`,
      })
    }
    if (briefAging.d60 > 0) {
      items.push({
        group: 'debt',
        severity: 'warn',
        text: `ရက် ၃၁–၆၀ ကြွေး ${formatMMK(briefAging.d60)} ရှိပါသည်`,
      })
    }
    const todayEntries = briefEntries.filter((e) => e.entry_date === today)
    const unpaidTrips = countUnpaidTodayTrips(todayEntries, todayLinkedPaid)
    if (unpaidTrips > 0) {
      items.push({
        group: 'debt',
        severity: 'info',
        text: `ဒီနေ့ အပြည့် မပေးရသေးသော ခရီး ${unpaidTrips} ခု`,
      })
    }
    const todaySales = todayEntries.reduce((s, e) => s + e.amount, 0)
    const prev7From = addDays(today, -7)
    const prev7Sales = briefEntries
      .filter((e) => e.entry_date >= prev7From && e.entry_date < today)
      .reduce((s, e) => s + e.amount, 0)
    const prev7Avg = prev7Sales / 7
    if (todayEntries.length === 0 || todaySales === 0) {
      items.push({
        group: 'sales',
        severity: 'warn',
        text: 'ဒီနေ့ ကျသင့်ငွေ မှတ်တမ်း မရှိသေးပါ',
      })
    } else if (prev7Avg > 0 && todaySales < prev7Avg * 0.8) {
      items.push({
        group: 'sales',
        severity: 'warn',
        text: 'ဒီနေ့ ကျသင့်ငွေ ပျမ်းမျှ အောက် နည်းနေပါသည်',
      })
    } else if (todaySales > 0) {
      items.push({
        group: 'sales',
        severity: 'info',
        text: 'ဒီနေ့ ကျသင့်ငွေ ပုံမှန် အခြေအနေပါ',
      })
    }
    const deliveredPrev7 = new Set(
      briefEntries
        .filter((e) => e.entry_date >= prev7From && e.entry_date < today && e.agent_id)
        .map((e) => e.agent_id as string),
    )
    const deliveredToday = new Set(
      todayEntries.filter((e) => e.agent_id).map((e) => e.agent_id as string),
    )
    const notDelivered = [...deliveredPrev7].filter((id) => !deliveredToday.has(id)).length
    if (notDelivered > 0) {
      items.push({
        group: 'sales',
        severity: 'info',
        text: `ဒီနေ့ မပို့ရသေးသော ကိုယ်စားလှယ် ${notDelivered} ဦး ရှိပါသည်`,
      })
    }
    return items
  }, [openDisputes, briefAging, briefEntries, todayLinkedPaid, today])

  const briefVisible = briefItems.filter(
    (i) =>
      (i.group === 'dispute' && focusDispute) ||
      (i.group === 'debt' && focusDebt) ||
      (i.group === 'sales' && focusSales),
  )

  // --- Date range apply & quick presets (J12) ------------------------------
  function onApplyRange() {
    const check = validateReportRange(from, to)
    if (!check.valid) {
      setRangeErr(check.error ?? 'ရက်စွဲ အပိုင်းအခြား မမှန်ပါ')
      return
    }
    setRangeErr(null)
    setApplied({ from, to })
  }

  function onQuickPreset(preset: QuickRangePreset) {
    const next = computeQuickRange(preset, today)
    setRangeErr(null)
    setFrom(next.from)
    setTo(next.to)
    setApplied(next)
  }

  // --- Write-off form (J-E / J-F / J6) -------------------------------------
  const eligibleWriteOffAgents = useMemo(
    () => agents.filter((a) => isWriteOffEligibleAgent(a)),
    [agents],
  )
  const selectedWoAgent = useMemo(
    () => eligibleWriteOffAgents.find((a) => a.id === woAgentId) ?? null,
    [eligibleWriteOffAgents, woAgentId],
  )
  const selectedWoDebt = useMemo(() => {
    if (!woAgentId) return null
    return agentDebtById.has(woAgentId) ? (agentDebtById.get(woAgentId) ?? 0) : null
  }, [woAgentId, agentDebtById])
  const woAmountNum = parseMoneyInt(woAmount)
  const todayMonthLocked = lockedMonths.has(toYearMonth(today))

  function onStartWriteOffConfirm() {
    setWoMsg(null)
    setWoOk(null)
    if (!profile) {
      setWoMsg('အကောင့် ပြန်ဝင်ပြီးမှ ထပ်ကြိုးစားပါ')
      return
    }
    const check = validateWriteOffInput({
      agentId: woAgentId,
      amount: woAmountNum,
      note: woNote,
      agentDebt: selectedWoDebt,
      todayStr: today,
      lockedMonths,
    })
    if (!check.ok) {
      setWoMsg(check.error ?? 'အချက်အလက် မှန်ကန်စွာ ထည့်ပါ')
      return
    }
    setWoConfirming(true)
  }

  async function onConfirmWriteOff() {
    if (woBusy || !selectedWoAgent) return
    setWoBusy(true)
    setWoMsg(null)
    setWoOk(null)
    try {
      const { error } = await supabase.rpc('create_write_off', {
        p_agent_id: selectedWoAgent.id,
        p_amount: woAmountNum,
        p_note: woNote.trim(),
        p_client_request_id: woRequestId,
      })
      if (error) {
        setWoMsg(friendlyError(error))
        setWoConfirming(false)
        return
      }
      setWoOk('ကြွေးပယ်ဖျက် မှတ်တမ်း သိမ်းပြီးပါပြီ')
      setWoAmount('')
      setWoNote('')
      setWoConfirming(false)
      setWoRequestId(newWriteOffRequestId())
      await load()
    } catch (err) {
      setWoMsg(friendlyError(err))
    } finally {
      setWoBusy(false)
    }
  }

  const hasData = reportData?.hasData ?? false

  async function exportExcel() {
    if (exporting) return
    setExporting(true)
    setLoadErr(null)
    setOkMsg(null)
    try {
      const XLSX = await import('xlsx')
      const wb = XLSX.utils.book_new()
      const sheets = buildReportExcelSheets({
        from: applied.from,
        to: applied.to,
        report,
        employeePerf,
        rangeWriteOffs,
        displayTrend,
        profileNameById,
      })
      for (const s of sheets) {
        XLSX.utils.book_append_sheet(wb, XLSX.utils.aoa_to_sheet(s.rows), s.name)
      }
      XLSX.writeFile(wb, `report-${applied.from}-${applied.to}.xlsx`)
      setOkMsg('Excel ဖိုင် ဒေါင်းလုပ် လုပ်ပြီးပါပြီ')
    } catch (err) {
      setLoadErr(friendlyError(err))
    } finally {
      setExporting(false)
    }
  }

  const collectedSub =
    report.collectedDigital > 0
      ? `ငွေသား ${formatMMK(report.collectedCash)} · ဒစ်ဂျစ်တယ် ${formatMMK(report.collectedDigital)}`
      : undefined

  const cards: {
    label: string
    value: number
    sub?: string
    highlight?: boolean
    icon: ReactNode
    iconCls?: string
  }[] = [
    {
      label: 'ကျသင့်ငွေ',
      value: report.sales,
      icon: <BarChart3 className="h-4 w-4" strokeWidth={ICON_STROKE} />,
    },
    {
      label: 'ပျက်စီးကြေး',
      value: report.damageCharges,
      icon: <AlertTriangle className="h-4 w-4" strokeWidth={ICON_STROKE} />,
      iconCls: 'bg-amber-100/90 text-amber-700 dark:bg-amber-950/60 dark:text-amber-300',
    },
    {
      label: 'ကောက်ခံရငွေ',
      value: report.collected,
      sub: collectedSub,
      icon: <Banknote className="h-4 w-4" strokeWidth={ICON_STROKE} />,
      iconCls: 'bg-emerald-100/90 text-emerald-700 dark:bg-emerald-950/60 dark:text-emerald-300',
    },
    {
      label: 'ကြွေးကျန်',
      value: report.receivable,
      icon: <Wallet className="h-4 w-4" strokeWidth={ICON_STROKE} />,
      iconCls:
        report.receivable > 0
          ? 'bg-red-100/90 text-red-700 dark:bg-red-950/60 dark:text-red-300'
          : undefined,
    },
    // Agents who overpaid: floored receivable minus raw open-agent ledger net
    // equals total advance credit held by the factory (closed agents excluded).
    {
      label: 'ပိုပေးထားငွေ',
      value: report.receivable - report.receivableRaw,
      icon: <Banknote className="h-4 w-4" strokeWidth={ICON_STROKE} />,
      iconCls: 'bg-teal-100/90 text-teal-700 dark:bg-teal-950/60 dark:text-teal-300',
    },
    {
      label: 'အသုံးစရိတ်',
      value: report.expenseTotal,
      icon: <ReceiptText className="h-4 w-4" strokeWidth={ICON_STROKE} />,
      iconCls: 'bg-amber-100/90 text-amber-800 dark:bg-amber-950/60 dark:text-amber-300',
    },
    {
      label: 'လစာ',
      value: report.payroll,
      icon: <HandCoins className="h-4 w-4" strokeWidth={ICON_STROKE} />,
      iconCls: 'bg-indigo-100/90 text-indigo-700 dark:bg-indigo-950/60 dark:text-indigo-300',
    },
    {
      label: 'လျော်ကြေး/စွန့်ပစ်',
      value: report.writeOffs,
      icon: <AlertTriangle className="h-4 w-4" strokeWidth={ICON_STROKE} />,
      iconCls: 'bg-rose-100/90 text-rose-700 dark:bg-rose-950/60 dark:text-rose-300',
    },
    {
      label: 'ဗူးမအပ်၍ ရငွေ',
      value: report.forfeitureIncome,
      icon: <WaterBottle20LIcon className="h-4 w-4" />,
      iconCls: 'bg-cyan-100/90 text-cyan-700 dark:bg-cyan-950/60 dark:text-cyan-300',
    },
    {
      label: 'အပေါင် စုစုပေါင်း',
      value: report.depositLiability,
      icon: <WaterBottle20LIcon className="h-4 w-4" />,
    },
    {
      label: 'ပြန်အမ်းပြီး',
      value: report.refunds,
      icon: <Banknote className="h-4 w-4" strokeWidth={ICON_STROKE} />,
      iconCls: 'bg-slate-200/80 text-slate-700 dark:bg-slate-800 dark:text-slate-300',
    },
    {
      label: 'အမြတ်',
      value: report.profit,
      highlight: true,
      icon: <TrendingUp className="h-4 w-4" strokeWidth={ICON_STROKE} />,
    },
  ]
  const maxCat = Math.max(1, ...report.byCategory.map((c) => c.total))

  return (
    <div className="space-y-4 lg:space-y-6">
      <PageHeader
        title="အစီရင်ခံစာများ"
        subtitle="ကာလအလိုက် ကျသင့်ငွေ၊ စရိတ်၊ လစာနှင့် အမြတ် ကြည့်ရန်"
      />
      <p className="text-sm text-slate-600 dark:text-slate-400">
        ရွေးထားတဲ့ ကာလအတွင်း ကျသင့်ငွေ၊ ကောက်ခံမှု၊ စရိတ်၊ လစာ နဲ့ အမြတ်ကို ဒီနေရာမှာ
        ကြည့်နိုင်ပါတယ်။
      </p>

      <Card className="space-y-3">
        <CardTitle>နေ့စဉ် အကျဉ်းချုပ် (Daily Brief)</CardTitle>
        <div className="flex flex-wrap gap-4 text-sm">
          <label className="inline-flex min-h-[44px] cursor-pointer items-center gap-2">
            <input
              type="checkbox"
              checked={focusDispute}
              onChange={(e) => setFocusDispute(e.target.checked)}
              className="h-5 w-5 accent-sky-600"
            />
            အငြင်းပွားမှု
          </label>
          <label className="inline-flex min-h-[44px] cursor-pointer items-center gap-2">
            <input
              type="checkbox"
              checked={focusDebt}
              onChange={(e) => setFocusDebt(e.target.checked)}
              className="h-5 w-5 accent-sky-600"
            />
            ကြွေး
          </label>
          <label className="inline-flex min-h-[44px] cursor-pointer items-center gap-2">
            <input
              type="checkbox"
              checked={focusSales}
              onChange={(e) => setFocusSales(e.target.checked)}
              className="h-5 w-5 accent-sky-600"
            />
            ကျသင့်ငွေ
          </label>
        </div>
        {loading ? (
          <LoadingState />
        ) : loadErr && !reportData ? (
          <p className="text-sm text-red-600 dark:text-red-400">{loadErr}</p>
        ) : briefItems.length === 0 ? (
          <div
            className={`flex items-center justify-between gap-2 rounded-xl border px-3.5 py-2.5 text-sm ${BRIEF_SEVERITY.info.rowCls}`}
          >
            <span>ဒီနေ့ လုပ်စရာ မရှိပါ</span>
            <span
              className={`shrink-0 rounded-full px-2.5 py-1 text-xs font-semibold ${BRIEF_SEVERITY.info.badgeCls}`}
            >
              {BRIEF_SEVERITY.info.label}
            </span>
          </div>
        ) : briefVisible.length === 0 ? (
          <p className="text-sm text-slate-600 dark:text-slate-400">
            ရွေးထားသော အုပ်စုများတွင် ပြစရာ မရှိပါ
          </p>
        ) : (
          <ul className="space-y-2">
            {briefVisible.map((item, i) => (
              <li
                key={i}
                className={`flex items-center justify-between gap-2 rounded-xl border px-3.5 py-2.5 text-sm ${BRIEF_SEVERITY[item.severity].rowCls}`}
              >
                <span>{item.text}</span>
                <span
                  className={`shrink-0 rounded-full px-2.5 py-1 text-xs font-semibold ${BRIEF_SEVERITY[item.severity].badgeCls}`}
                >
                  {BRIEF_SEVERITY[item.severity].label}
                </span>
              </li>
            ))}
          </ul>
        )}
      </Card>

      <Card className="space-y-3 print:hidden">
        <div className="flex flex-wrap gap-2">
          {QUICK_PRESETS.map((p) => {
            const presetRange = computeQuickRange(p.id, today)
            const isActive =
              applied.from === presetRange.from && applied.to === presetRange.to
            return (
              <button
                key={p.id}
                type="button"
                aria-pressed={isActive}
                onClick={() => onQuickPreset(p.id)}
                className={`inline-flex min-h-[44px] items-center rounded-full border px-3.5 text-sm font-medium transition active:scale-[0.98] ${
                  isActive
                    ? 'brand-gradient border-transparent text-white shadow-sm'
                    : 'glass-surface text-slate-700 hover:bg-sky-50/70 dark:text-slate-200 dark:hover:bg-slate-800/60'
                }`}
              >
                {p.label}
              </button>
            )
          })}
        </div>
        <div className="grid grid-cols-1 gap-2.5 sm:grid-cols-2">
          <Field label="ရက်စ မှ">
            <input
              type="date"
              value={from}
              onChange={(e) => {
                setFrom(e.target.value)
                setRangeErr(null)
              }}
              className={inputCls}
            />
          </Field>
          <Field label="ရက်စ အထိ">
            <input
              type="date"
              value={to}
              onChange={(e) => {
                setTo(e.target.value)
                setRangeErr(null)
              }}
              className={inputCls}
            />
          </Field>
        </div>
        {rangeErr && (
          <p className="text-sm text-red-600 dark:text-red-400" role="alert">
            {rangeErr}
          </p>
        )}
        <div className="flex flex-wrap gap-2">
          <PrimaryButton onClick={onApplyRange} className="flex-1">
            အစီရင်ခံစာ ကြည့်ရန်
          </PrimaryButton>
          <SecondaryButton
            onClick={exportExcel}
            disabled={exporting || loading || !hasData}
          >
            <span className="inline-flex items-center gap-1.5">
              <Download className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
              <span>Excel ထုတ်ရန်</span>
            </span>
          </SecondaryButton>
          <SecondaryButton onClick={() => window.print()}>
            <span className="inline-flex items-center gap-1.5">
              <Printer className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
              <span>ပုံနှိပ်ရန်</span>
            </span>
          </SecondaryButton>
        </div>
      </Card>

      {loadErr && (
        <Banner tone="red">
          <div className="flex flex-wrap items-center justify-between gap-2">
            <span>{loadErr}</span>
            <SecondaryButton size="sm" onClick={() => void load()} disabled={loading}>
              ထပ်မံ ကြိုးစားမည်
            </SecondaryButton>
          </div>
        </Banner>
      )}
      {okMsg && <Banner tone="brand">{okMsg}</Banner>}

      {loading ? (
        <LoadingState />
      ) : loadErr && !reportData ? null : !hasData ? (
        <EmptyState text="ဒီကာလအတွင်း စာရင်း မရှိသေးပါ — ကာလ ပြောင်းပြီး ပြန်ကြည့်ပါ။" />
      ) : (
        <>
          <div className="grid grid-cols-2 gap-2.5 md:grid-cols-3 lg:grid-cols-4">
            {cards.map((c) =>
              c.highlight ? (
                <div
                  key={c.label}
                  className={`col-span-2 rounded-2xl p-4 text-white shadow-card md:col-span-3 lg:col-span-1 ${
                    c.value < 0
                      ? 'bg-gradient-to-br from-red-600 to-rose-700'
                      : 'brand-gradient'
                  }`}
                >
                  <div className="flex items-start justify-between gap-2">
                    <div className="text-sm font-medium opacity-95">{c.label}</div>
                    <span
                      aria-hidden="true"
                      className="flex h-8 w-8 shrink-0 items-center justify-center rounded-xl bg-white/20 text-white"
                    >
                      {c.value < 0 ? (
                        <TrendingDown className="h-4 w-4" strokeWidth={ICON_STROKE} />
                      ) : (
                        c.icon
                      )}
                    </span>
                  </div>
                  <div className="mt-1 text-xl font-bold tabular-nums">{formatMMK(c.value)}</div>
                </div>
              ) : (
                <StatCard
                  key={c.label}
                  label={c.label}
                  value={formatMMK(c.value)}
                  sub={c.sub}
                  icon={c.icon}
                  iconCls={c.iconCls}
                  tone={c.label === 'ကြွေးကျန်' && c.value > 0 ? 'danger' : 'default'}
                />
              ),
            )}
          </div>

          <Card className="space-y-2.5">
            <CardTitle>စရိတ် အမျိုးအစားအလိုက်</CardTitle>
            {report.byCategory.map((c) => (
              <div key={c.name} className="text-sm">
                <div className="flex items-center justify-between gap-2">
                  <span>{c.name}</span>
                  <span className="font-medium tabular-nums">{formatMMK(c.total)}</span>
                </div>
                <div className="mt-1 h-2 overflow-hidden rounded-full bg-sky-100/90 dark:bg-slate-800">
                  <div
                    className="brand-gradient h-2 rounded-full"
                    style={{ width: `${Math.round((c.total / maxCat) * 100)}%` }}
                  />
                </div>
              </div>
            ))}
            {report.byCategory.length === 0 && (
              <p className="text-sm text-slate-600 dark:text-slate-400">ဒီကာလအတွင်း အသုံးစရိတ် မရှိပါ</p>
            )}
          </Card>

          <Card className="space-y-3">
            <CardTitle>ကြွေး သက်တမ်း (ကြွေးကျန် ခွဲခြားချက်)</CardTitle>
            <div className="grid grid-cols-1 gap-2.5 sm:grid-cols-3">
              {(Object.keys(BUCKET_LABELS) as Bucket[]).map((b) => (
                <StatCard
                  key={b}
                  label={BUCKET_LABELS[b]}
                  value={formatMMK(report.aging[b])}
                  tone={b === 'd60p' && report.aging[b] > 0 ? 'danger' : 'default'}
                  icon={
                    b === 'd60p' ? (
                      <AlertTriangle className="h-4 w-4" strokeWidth={ICON_STROKE} />
                    ) : (
                      <Clock className="h-4 w-4" strokeWidth={ICON_STROKE} />
                    )
                  }
                  iconCls={
                    b === 'd60' && report.aging[b] > 0
                      ? 'bg-amber-100/90 text-amber-800 dark:bg-amber-950/60 dark:text-amber-300'
                      : undefined
                  }
                />
              ))}
            </div>
            <button
              type="button"
              onClick={() => setShowAgingDetail((v) => !v)}
              className="inline-flex min-h-[44px] items-center text-sm font-medium text-brand-700 print:hidden dark:text-brand-300"
            >
              {showAgingDetail ? 'အသေးစိတ် ပိတ်ရန်' : 'အသေးစိတ် ကြည့်ရန်'}
            </button>
            {showAgingDetail && (
              <div className="overflow-x-auto">
                <table className="w-full text-sm">
                  <thead>
                    <tr className="border-b border-sky-200/70 text-left text-slate-600 dark:border-sky-300/15 dark:text-slate-300">
                      <th className="py-2 pr-2 font-medium">ကိုယ်စားလှယ်</th>
                      <th className="py-2 pr-2 font-medium">ရက်စွဲ</th>
                      <th className="py-2 pr-2 text-right font-medium">ရက်</th>
                      <th className="py-2 text-right font-medium">ပမာဏ</th>
                    </tr>
                  </thead>
                  <tbody>
                    {report.agingRows.map((r, i) => (
                      <tr key={i} className="border-b border-sky-100/80 last:border-0 dark:border-sky-300/10">
                        <td className="py-2 pr-2">{r.agent}</td>
                        <td className="py-2 pr-2 whitespace-nowrap">{r.date}</td>
                        <td className="py-2 pr-2 text-right tabular-nums">{r.days}</td>
                        <td className="py-2 text-right tabular-nums">{formatMMK(r.amount)}</td>
                      </tr>
                    ))}
                    {report.agingRows.length === 0 && (
                      <tr>
                        <td colSpan={4} className="py-2 text-slate-600 dark:text-slate-400">
                          ကြွေးကျန် မရှိပါ
                        </td>
                      </tr>
                    )}
                  </tbody>
                </table>
              </div>
            )}
          </Card>

          <Card className="space-y-3">
            <CardTitle>ကိုယ်စားလှယ်အလိုက် အကျဉ်းချုပ်</CardTitle>
            <div className="overflow-x-auto">
              <table className="w-full min-w-[660px] text-sm">
                <thead>
                  <tr className="border-b border-sky-200/70 text-left text-slate-600 dark:border-sky-300/15 dark:text-slate-300">
                    <th className="py-2 pr-2 font-medium">အမည်</th>
                    <th className="py-2 pr-2 text-right font-medium">ကျသင့်ငွေ</th>
                    <th className="py-2 pr-2 text-right font-medium">ပျက်စီးကြေး</th>
                    <th className="py-2 pr-2 text-right font-medium">ကောက်ခံရငွေ</th>
                    <th className="py-2 pr-2 text-right font-medium">လျော်ကြေး</th>
                    <th className="py-2 pr-2 text-right font-medium">ကြွေးကျန်</th>
                    <th className="py-2 pr-2 text-right font-medium">လက်ထဲ ဗူး</th>
                    <th className="py-2 text-right font-medium">အပေါင်</th>
                  </tr>
                </thead>
                <tbody>
                  {report.perAgent.map((a) => (
                    <tr key={a.id} className="border-b border-sky-100/80 last:border-0 dark:border-sky-300/10">
                      <td className="py-2 pr-2 font-medium">
                        {a.deleted ? (
                          <span>
                            {a.name}
                            <span className="ml-1 text-xs text-red-600 dark:text-red-400">(ဖျက်ပြီး)</span>
                          </span>
                        ) : (
                          <Link
                            to={`/agents/${a.id}`}
                            className="text-brand-700 hover:underline dark:text-brand-300"
                          >
                            {a.name}
                            {a.closed && (
                              <span className="ml-1 text-xs text-slate-500 dark:text-slate-400">
                                (ပိတ်ပြီး)
                              </span>
                            )}
                          </Link>
                        )}
                      </td>
                      <td className="py-2 pr-2 text-right tabular-nums">{formatMMK(a.sales)}</td>
                      <td className="py-2 pr-2 text-right tabular-nums">
                        {formatMMK(a.damageCharges)}
                      </td>
                      <td className="py-2 pr-2 text-right tabular-nums">{formatMMK(a.collected)}</td>
                      <td className="py-2 pr-2 text-right tabular-nums">{formatMMK(a.writeOff)}</td>
                      <td
                        className={`py-2 pr-2 text-right font-semibold tabular-nums ${
                          a.receivable > 0 ? 'text-red-600 dark:text-red-400' : ''
                        }`}
                      >
                        {formatMMK(a.receivable)}
                      </td>
                      <td className="py-2 pr-2 text-right tabular-nums">{a.bottles}</td>
                      <td className="py-2 text-right tabular-nums">{formatMMK(a.deposit)}</td>
                    </tr>
                  ))}
                  {report.perAgent.length === 0 && (
                    <tr>
                      <td colSpan={8} className="py-2 text-slate-600 dark:text-slate-400">
                        ကိုယ်စားလှယ် မရှိသေးပါ
                      </td>
                    </tr>
                  )}
                </tbody>
              </table>
            </div>
          </Card>

          <Card className="space-y-3">
            <div>
              <CardTitle>ဝန်ထမ်းအလိုက် စွမ်းဆောင်ရည်</CardTitle>
              <p className="mt-1 text-xs text-slate-600 dark:text-slate-400">
                လက်ခံသူ (received_by) အလိုက် ပေါင်းပြထားသည် · KBZPay/WavePay/ဘဏ် ငွေများသည် စက်ရုံအကောင့်ထဲ တိုက်ရိုက်ဝင်ပါသည်
              </p>
            </div>
            <div className="overflow-x-auto">
              <table className="w-full min-w-[660px] text-sm">
                <thead>
                  <tr className="border-b border-sky-200/70 text-left text-slate-600 dark:border-sky-300/15 dark:text-slate-300">
                    <th className="py-2 pr-2 font-medium">ဝန်ထမ်း</th>
                    <th className="py-2 pr-2 text-right font-medium">ပို့ဗူး</th>
                    <th className="py-2 pr-2 text-right font-medium">ပို့ချိန် ငွေသား</th>
                    <th className="py-2 pr-2 text-right font-medium">ကြွေးကောက် (ငွေသား)</th>
                    <th className="py-2 pr-2 text-right font-medium">ကြွေးကောက် (ဒစ်ဂျစ်တယ်)</th>
                    <th className="py-2 text-right font-medium">စုစုပေါင်း</th>
                  </tr>
                </thead>
                <tbody>
                  {employeePerf.map((r) => (
                    <tr key={r.id} className="border-b border-sky-100/80 last:border-0 dark:border-sky-300/10">
                      <td className="py-2 pr-2 font-medium">
                        {profileNameById.get(r.id) ?? 'အခြား ဝန်ထမ်း'}
                      </td>
                      <td className="py-2 pr-2 text-right tabular-nums">{r.bottles}</td>
                      <td className="py-2 pr-2 text-right tabular-nums">{formatMMK(r.cash)}</td>
                      <td className="py-2 pr-2 text-right tabular-nums">
                        {formatMMK(r.debtCash ?? r.debtCollected)}
                      </td>
                      <td className="py-2 pr-2 text-right tabular-nums text-slate-600 dark:text-slate-400">
                        {formatMMK(r.debtDigital ?? 0)}
                      </td>
                      <td className="py-2 text-right font-semibold tabular-nums">
                        {formatMMK(r.total)}
                      </td>
                    </tr>
                  ))}
                  {employeePerf.length === 0 && (
                    <tr>
                      <td colSpan={6} className="py-2 text-slate-600 dark:text-slate-400">
                        မှတ်တမ်း မရှိပါ
                      </td>
                    </tr>
                  )}
                </tbody>
              </table>
            </div>
          </Card>

          <Card className="space-y-3 print:hidden">
            <CardTitle>ကြွေးပယ်ဖျက် မှတ်တမ်းသစ်</CardTitle>
            {todayMonthLocked && (
              <Banner tone="red">
                {toYearMonth(today)} လ ပိတ်ထားပြီးသားပါ — စာရင်း သွင်း/ပြင်/ဖျက် လို့ မရပါ
              </Banner>
            )}
            <div className="grid grid-cols-1 gap-2.5 md:grid-cols-3">
              <Field label="ကိုယ်စားလှယ်">
                <select
                  value={woAgentId}
                  onChange={(e) => {
                    setWoAgentId(e.target.value)
                    setWoMsg(null)
                    setWoOk(null)
                    resetWoConfirm()
                  }}
                  className={inputCls}
                >
                  <option value="">ရွေးပါ</option>
                  {eligibleWriteOffAgents.map((a) => (
                    <option key={a.id} value={a.id}>
                      {a.name}
                      {!a.active ? ' (နားထားသည်)' : ''}
                    </option>
                  ))}
                </select>
              </Field>
              <Field label="ပမာဏ (ကျပ်)">
                <MoneyInput
                  value={woAmount}
                  onValueChange={(digits) => {
                    setWoAmount(digits)
                    setWoMsg(null)
                    resetWoConfirm()
                  }}
                  className={inputCls}
                />
              </Field>
              <Field label="အကြောင်းရင်း (အနည်းဆုံး ၂ လုံး)">
                <input
                  type="text"
                  value={woNote}
                  onChange={(e) => {
                    setWoNote(e.target.value)
                    setWoMsg(null)
                    resetWoConfirm()
                  }}
                  placeholder="ပယ်ဖျက်ရသည့် အကြောင်းရင်း"
                  className={inputCls}
                />
              </Field>
            </div>
            {selectedWoAgent && selectedWoDebt !== null && (
              <p className="text-sm text-slate-600 tabular-nums dark:text-slate-300">
                လက်ရှိ ကြွေးကျန်:{' '}
                <span className={selectedWoDebt > 0 ? 'font-bold text-red-600 dark:text-red-400' : 'font-semibold'}>
                  {selectedWoDebt > 0 ? formatMMK(selectedWoDebt) : 'ကြွေးကျန် မရှိပါ'}
                </span>
              </p>
            )}
            {woMsg && (
              <p className="text-sm text-red-600 dark:text-red-400" role="alert">
                {woMsg}
              </p>
            )}
            {woOk && <Banner tone="brand">{woOk}</Banner>}
            {!woConfirming ? (
              <PrimaryButton
                onClick={onStartWriteOffConfirm}
                disabled={woBusy || todayMonthLocked}
                className="w-full md:w-auto"
              >
                သိမ်းရန်
              </PrimaryButton>
            ) : (
              selectedWoAgent && (
                <div className="space-y-2 rounded-2xl border-2 border-red-400/80 bg-red-50/80 p-4 text-sm backdrop-blur-md dark:border-red-500/45 dark:bg-red-950/35">
                  <div className="flex items-center gap-2 text-base font-bold text-red-800 dark:text-red-200">
                    <AlertTriangle className="h-5 w-5 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                    <span>ကြွေးပယ်ဖျက် အတည်ပြုပါ</span>
                  </div>
                  <p className="leading-relaxed">
                    <span className="font-semibold">{selectedWoAgent.name}</span> ၏ ကြွေးကျန်ထဲမှ{' '}
                    <span className="font-bold tabular-nums">{formatMMK(woAmountNum)}</span> ကို
                    ပယ်ဖျက်ပါမည် (အကြောင်းရင်း: {woNote.trim()})။
                  </p>
                  {selectedWoDebt !== null && (
                    <p className="font-semibold tabular-nums">
                      ကြွေးကျန် ပြောင်းလဲမှု: {formatMMK(selectedWoDebt)} →{' '}
                      {formatMMK(Math.max(0, selectedWoDebt - woAmountNum))}
                    </p>
                  )}
                  <div className="flex flex-wrap gap-2 pt-1">
                    <PrimaryButton
                      onClick={() => void onConfirmWriteOff()}
                      disabled={woBusy}
                      className="flex-1 sm:flex-none"
                    >
                      {woBusy ? 'သိမ်းနေပါတယ်…' : 'အတည်ပြုမည်'}
                    </PrimaryButton>
                    <SecondaryButton
                      onClick={resetWoConfirm}
                      disabled={woBusy}
                      className="flex-1 sm:flex-none"
                    >
                      ပြန်ပြင်မည်
                    </SecondaryButton>
                  </div>
                </div>
              )
            )}
          </Card>

          <Card className="space-y-3">
            <CardTitle>ကြွေးပယ်ဖျက် မှတ်တမ်း</CardTitle>
            <div className="overflow-x-auto">
              <table className="w-full min-w-[560px] text-sm">
                <thead>
                  <tr className="border-b border-sky-200/70 text-left text-slate-600 dark:border-sky-300/15 dark:text-slate-300">
                    <th className="py-2 pr-2 font-medium">ရက်စွဲ</th>
                    <th className="py-2 pr-2 font-medium">ကိုယ်စားလှယ်</th>
                    <th className="py-2 pr-2 text-right font-medium">ပမာဏ</th>
                    <th className="py-2 pr-2 font-medium">အကြောင်းအရင်း</th>
                    <th className="py-2 text-right font-medium">လုပ်ဆောင်သူ</th>
                  </tr>
                </thead>
                <tbody>
                  {rangeWriteOffs.map((w) => (
                    <tr key={w.id} className="border-b border-sky-100/80 last:border-0 dark:border-sky-300/10">
                      <td className="py-2 pr-2 whitespace-nowrap">{w.writeoff_date}</td>
                      <td className="py-2 pr-2 font-medium">{w.agent_name ?? '—'}</td>
                      <td className="py-2 pr-2 text-right tabular-nums">{formatMMK(w.amount)}</td>
                      <td className="py-2 pr-2">{w.note}</td>
                      <td className="py-2 text-right">
                        {w.created_by ? (profileNameById.get(w.created_by) ?? 'အခြား ဝန်ထမ်း') : '—'}
                      </td>
                    </tr>
                  ))}
                  {rangeWriteOffs.length === 0 && (
                    <tr>
                      <td colSpan={5} className="py-2 text-slate-600 dark:text-slate-400">
                        ကြွေးပယ်ဖျက် မှတ်တမ်း မရှိပါ
                      </td>
                    </tr>
                  )}
                </tbody>
              </table>
            </div>
          </Card>

          <Card className="space-y-3">
            <CardTitle>
              {trendYear
                ? `${trendYear} ခုနှစ် လအလိုက် ကျသင့်ငွေ နှင့် အမြတ်`
                : `လအလိုက် ကျသင့်ငွေ နှင့် အမြတ် (${trendCount} လ)`}
            </CardTitle>
            <div className="flex flex-wrap items-center gap-2 print:hidden">
              <select
                value={trendYear}
                onChange={(e) => setTrendYear(e.target.value)}
                className={`${inputCls} w-auto min-w-[150px]`}
                aria-label="နှစ် ရွေးရန်"
              >
                <option value="">နောက်ဆုံး လများ</option>
                {yearOptions.map((y) => (
                  <option key={y} value={y}>
                    {y} ခုနှစ်
                  </option>
                ))}
              </select>
              {!trendYear &&
                ([6, 12, 24] as const).map((c) => (
                  <button
                    key={c}
                    type="button"
                    aria-pressed={trendCount === c}
                    onClick={() => setTrendCount(c)}
                    className={`inline-flex min-h-[44px] items-center rounded-full border px-3.5 text-sm font-semibold transition active:scale-[0.98] ${
                      trendCount === c
                        ? 'brand-gradient border-transparent text-white shadow-sm'
                        : 'glass-surface text-slate-700 hover:bg-sky-50/70 dark:text-slate-200 dark:hover:bg-slate-800/60'
                    }`}
                  >
                    {c} လ
                  </button>
                ))}
            </div>
            {trendYear && yearTrendErr && (
              <Banner tone="red">
                <div className="flex flex-wrap items-center justify-between gap-2">
                  <span>{yearTrendErr}</span>
                  <SecondaryButton
                    size="sm"
                    onClick={() => setYearTrendReload((n) => n + 1)}
                    disabled={yearTrendLoading}
                  >
                    ထပ်မံ ကြိုးစားမည်
                  </SecondaryButton>
                </div>
              </Banner>
            )}
            {trendYear && yearTrendLoading ? (
              <LoadingState />
            ) : trendYear && yearTrendErr ? null : (
              <>
                {!trendYear && (
                  <div className="grid grid-cols-1 gap-2.5 sm:grid-cols-3">
                    <StatCard
                      label="ယခုလ ကျသင့်ငွေ"
                      value={formatMMK(currentTrendMonth?.sales ?? 0)}
                      icon={<BarChart3 className="h-4 w-4" strokeWidth={ICON_STROKE} />}
                    />
                    <StatCard
                      label="ယခုလ အမြတ်"
                      value={formatMMK(currentTrendMonth?.profit ?? 0)}
                      icon={<TrendingUp className="h-4 w-4" strokeWidth={ICON_STROKE} />}
                      iconCls="bg-emerald-100/90 text-emerald-700 dark:bg-emerald-950/60 dark:text-emerald-300"
                      sub={
                        momProfit === null ? (
                          '—'
                        ) : momProfit >= 0 ? (
                          <span className="inline-flex items-center gap-1 font-medium text-emerald-600 dark:text-emerald-400">
                            <TrendingUp className="h-3.5 w-3.5 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                            <span>{momProfit.toFixed(1)}% ပြီးခဲ့သည့်လထက်</span>
                          </span>
                        ) : (
                          <span className="inline-flex items-center gap-1 font-medium text-red-600 dark:text-red-400">
                            <TrendingDown className="h-3.5 w-3.5 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                            <span>{Math.abs(momProfit).toFixed(1)}% ပြီးခဲ့သည့်လထက်</span>
                          </span>
                        )
                      }
                    />
                    <StatCard
                      label="အမြတ်အများဆုံးလ"
                      value={
                        bestTrendMonth
                          ? `${bestTrendMonth.month.slice(2, 4)}/${bestTrendMonth.month.slice(5, 7)} · ${bestTrendMonth.profit.toLocaleString('en-US')}`
                          : '—'
                      }
                      icon={<Banknote className="h-4 w-4" strokeWidth={ICON_STROKE} />}
                    />
                  </div>
                )}
                <Suspense
                  fallback={
                    <div className="h-[300px] animate-pulse rounded-2xl bg-sky-100/70 dark:bg-slate-800/60" />
                  }
                >
                  <MonthlyTrendChart
                    rows={displayTrend.map((t) => ({
                      label: `${t.month.slice(2, 4)}/${t.month.slice(5, 7)}`,
                      month: t.month,
                      sales: t.sales,
                      costs: t.costs,
                      profit: t.profit,
                    }))}
                  />
                </Suspense>
                <p className="text-xs text-slate-600 dark:text-slate-400">
                  ဝင်ငွေ = ကျသင့်ငွေ + ပျက်စီးကြေး + ဗူးမအပ်၍ ရငွေ · ကုန်ကျငွေ = ကုန်ကျစရိတ် + လစာ/Bonus + ပယ်ဖျက်ငွေ။
                  {!trendYear && ' နောက်ဆုံးလ = "ထိ" ရက်စွဲ ပါဝင်သည့်လ။'}
                </p>
                <div className="overflow-x-auto">
                  <table className="w-full text-sm">
                    <thead>
                      <tr className="border-b border-sky-200/70 text-left text-slate-600 dark:border-sky-300/15 dark:text-slate-300">
                        <th className="py-2 pr-2 font-medium">လ</th>
                        <th className="py-2 pr-2 text-right font-medium">ကျသင့်ငွေ</th>
                        <th className="py-2 pr-2 text-right font-medium">ကုန်ကျစရိတ်</th>
                        <th className="py-2 text-right font-medium">အမြတ်</th>
                      </tr>
                    </thead>
                    <tbody>
                      {displayTrend.map((t) => (
                        <tr key={t.month} className="border-b border-sky-100/80 last:border-0 dark:border-sky-300/10">
                          <td className="py-2 pr-2">{t.month}</td>
                          <td className="py-2 pr-2 text-right tabular-nums">{formatMMK(t.sales)}</td>
                          <td className="py-2 pr-2 text-right tabular-nums">{formatMMK(t.costs)}</td>
                          <td
                            className={`py-2 text-right font-medium tabular-nums ${
                              t.profit < 0 ? 'text-red-600 dark:text-red-400' : ''
                            }`}
                          >
                            {formatMMK(t.profit)}
                          </td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              </>
            )}
          </Card>
        </>
      )}

      {isOM && <MonthLockCard className="print:hidden" onChanged={() => void load()} />}
    </div>
  )
}
