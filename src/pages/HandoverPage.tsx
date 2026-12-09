import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { useAuth } from '../context/AuthContext'
import { supabase } from '../lib/supabase'
import { friendlyError } from '../lib/friendlyError'
import { fetchAll } from '../lib/fetchAll'
import { dailySummaryCsv } from '../lib/exports'
import { formatTime12hYangon } from '../lib/entrySafety'
import { normalizeDateInput, resolveDateOnResume } from '../lib/homeDashboard'
import { formatMMK, isTodayYangon, personName, todayYangon, type Role } from '../lib/types'
import {
  aggregateHandoverDayCash,
  collectOtherReceivers,
  evaluateHandoverRow,
  initialReceivedInput,
  parseReceivedInput,
  selectHandoverEmployees,
  sortHandoverEmployees,
  summarizeHandoverTotals,
  type HandoverDayEntryInput,
  type HandoverDayPaymentInput,
  type OtherReceiver,
  type SettleableHandoverEmployee,
} from '../lib/handoverCount'
import { MoneyInput } from '../components/MoneyInput'
import {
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

interface HandoverRow {
  id: string
  handover_date: string
  employee_id: string
  expected: number
  received: number
  note: string | null
  change_reason: string | null
  received_by: string | null
  created_at: string
  updated_at: string
}

type EmployeeLite = SettleableHandoverEmployee

/** Paginated fetch past the 1,000-row cap for one day's rows, with stable id tie-breaker (H-O). */
async function fetchDay<T>(
  table: string,
  columns: string,
  dateCol: string,
  date: string,
): Promise<T[]> {
  return fetchAll<T>((from, to) =>
    supabase
      .from(table)
      .select(columns)
      .eq(dateCol, date)
      .order('created_at', { ascending: true })
      .order('id', { ascending: true })
      .range(from, to),
  )
}

function addDaysYmd(ymd: string, delta: number): string {
  const [y, m, d] = ymd.split('-').map(Number)
  const dt = new Date(Date.UTC(y, m - 1, d + delta))
  return dt.toISOString().slice(0, 10)
}

export default function HandoverPage() {
  const { profile, isPrimaryOwner } = useAuth()

  // Live Yangon today + followingToday refreshed on visibilitychange (H-L).
  const [todayYmd, setTodayYmd] = useState(() => todayYangon())
  const [date, setDate] = useState(() => todayYangon())
  const [followingToday, setFollowingToday] = useState(true)
  const dateRef = useRef(date)
  dateRef.current = date
  const followingTodayRef = useRef(followingToday)
  followingTodayRef.current = followingToday
  const loadSeqRef = useRef(0)

  const [employees, setEmployees] = useState<EmployeeLite[]>([])
  const [otherReceivers, setOtherReceivers] = useState<OtherReceiver[]>([])
  const [namesById, setNamesById] = useState<Map<string, string>>(new Map())
  const [expected, setExpected] = useState<Map<string, number>>(new Map())
  const [entryCashByEmp, setEntryCashByEmp] = useState<Map<string, number>>(new Map())
  const [payCashByEmp, setPayCashByEmp] = useState<Map<string, number>>(new Map())
  const [digitalByEmp, setDigitalByEmp] = useState<Map<string, number>>(new Map())
  const [digitalTotal, setDigitalTotal] = useState(0)
  const [saved, setSaved] = useState<Map<string, HandoverRow>>(new Map())
  const [monthLocked, setMonthLocked] = useState(false)

  const [receivedIn, setReceivedIn] = useState<Record<string, string>>({})
  const [noteIn, setNoteIn] = useState<Record<string, string>>({})
  const [reasonIn, setReasonIn] = useState<Record<string, string>>({})

  // Inline save confirmation (H-H) & primary-owner expected re-sync (H-M).
  const [confirmEmpId, setConfirmEmpId] = useState<string | null>(null)
  const [resyncEmpId, setResyncEmpId] = useState<string | null>(null)
  const [resyncReason, setResyncReason] = useState('')

  // Lazy per-employee 14-day history (H-K).
  const [openHistoryId, setOpenHistoryId] = useState<string | null>(null)
  const [historyByEmp, setHistoryByEmp] = useState<Record<string, HandoverRow[]>>({})
  const [historyLoadingId, setHistoryLoadingId] = useState<string | null>(null)
  const [historyErrorByEmp, setHistoryErrorByEmp] = useState<Record<string, string>>({})

  const [loading, setLoading] = useState(true)
  const [loadError, setLoadError] = useState<string | null>(null)
  const [csvBusy, setCsvBusy] = useState(false)
  const [csvMsg, setCsvMsg] = useState<string | null>(null)
  const [savingId, setSavingId] = useState<string | null>(null)
  const [rowMsg, setRowMsg] = useState<Record<string, string>>({})
  const [rowErr, setRowErr] = useState<Record<string, string>>({})

  // Refresh Yangon today & advance date across midnight when following today (H-L).
  useEffect(() => {
    const onVis = () => {
      if (document.visibilityState !== 'visible') return
      const nextToday = todayYangon()
      setTodayYmd(nextToday)
      const resolved = resolveDateOnResume({
        date: dateRef.current,
        today: nextToday,
        followingToday: followingTodayRef.current,
      })
      if (resolved !== dateRef.current) {
        setDate(resolved)
      }
    }
    document.addEventListener('visibilitychange', onVis)
    return () => document.removeEventListener('visibilitychange', onVis)
  }, [])

  const load = useCallback(async (targetDate: string) => {
    const seq = ++loadSeqRef.current
    setLoading(true)
    setLoadError(null)
    setConfirmEmpId(null)
    setResyncEmpId(null)
    try {
      const monthFirst = `${targetDate.slice(0, 7)}-01`
      const [allProfs, entryRows, paymentRows, handoverRows, lockRes] = await Promise.all([
        fetchAll<{
          id: string
          username: string
          display_name?: string | null
          role: Role
          active: boolean
        }>((from, to) =>
          supabase
            .from('profiles')
            .select('id, username, display_name, role, active')
            .neq('role', 'agent')
            .order('username', { ascending: true })
            .order('id', { ascending: true })
            .range(from, to),
        ),
        fetchDay<HandoverDayEntryInput>(
          'daily_entries',
          'created_by, received_by, amount_collected',
          'entry_date',
          targetDate,
        ),
        fetchDay<HandoverDayPaymentInput>(
          'agent_payments',
          'created_by, received_by, amount, method',
          'payment_date',
          targetDate,
        ),
        fetchDay<HandoverRow>(
          'cash_handovers',
          'id, handover_date, employee_id, expected, received, note, change_reason, received_by, created_at, updated_at',
          'handover_date',
          targetDate,
        ),
        supabase
          .from('month_locks')
          .select('month')
          .eq('month', monthFirst)
          .maybeSingle(),
      ])
      if (lockRes.error) throw new Error(lockRes.error.message)
      if (seq !== loadSeqRef.current) return

      const agg = aggregateHandoverDayCash(entryRows, paymentRows)
      setExpected(agg.expectedCash)
      setEntryCashByEmp(agg.entryCashByEmp)
      setPayCashByEmp(agg.payCashByEmp)
      setDigitalByEmp(agg.digitalByEmp)
      setDigitalTotal(agg.digitalTotal)

      const savedMap = new Map(handoverRows.map((h) => [h.employee_id, h]))
      setSaved(savedMap)
      setMonthLocked(Boolean(lockRes.data))

      const profileItems = allProfs.map((p) => ({
        id: p.id,
        name: personName(p),
        role: p.role,
        active: p.active,
      }))
      setNamesById(new Map(profileItems.map((p) => [p.id, p.name])))

      const savedIds = new Set(savedMap.keys())
      const selected = selectHandoverEmployees(profileItems, agg.expectedCash, savedIds)
      const ordered = sortHandoverEmployees(selected, agg.expectedCash, savedIds)
      setEmployees(ordered)

      const empIds = new Set(ordered.map((e) => e.id))
      setOtherReceivers(collectOtherReceivers(agg.expectedCash, empIds, profileItems))

      // True blind count: saved handovers keep their recorded received amount;
      // unsaved rows start empty and never reveal expected until confirmation/save.
      const recInit: Record<string, string> = {}
      for (const e of ordered) {
        const h = savedMap.get(e.id)
        recInit[e.id] = initialReceivedInput(h ? Number(h.received) : null)
      }
      setReceivedIn(recInit)
      setNoteIn(Object.fromEntries(handoverRows.map((h) => [h.employee_id, h.note ?? ''])))
      setReasonIn({})
      setRowMsg({})
      setRowErr({})
      setHistoryByEmp({})
      setOpenHistoryId(null)
    } catch (err) {
      if (seq !== loadSeqRef.current) return
      // H-L error honesty: clear stale previous-date cards on load failure.
      setEmployees([])
      setOtherReceivers([])
      setExpected(new Map())
      setEntryCashByEmp(new Map())
      setPayCashByEmp(new Map())
      setDigitalByEmp(new Map())
      setDigitalTotal(0)
      setSaved(new Map())
      setMonthLocked(false)
      setLoadError(friendlyError(err))
    }
    if (seq === loadSeqRef.current) setLoading(false)
  }, [])

  useEffect(() => {
    void load(date)
  }, [load, date])

  function onDateChange(raw: string) {
    const next = normalizeDateInput(raw, todayYmd)
    setDate(next.date)
    setFollowingToday(next.followingToday)
  }

  async function onDailyCsv() {
    setCsvBusy(true)
    setCsvMsg(null)
    try {
      const filename = await dailySummaryCsv(date)
      setCsvMsg(`${filename} ကို ဒေါင်းလုပ် လုပ်ပြီးပါပြီ`)
    } catch (e) {
      setCsvMsg(e instanceof Error ? friendlyError(e) : 'CSV ထုတ်၍ မရပါ')
    }
    setCsvBusy(false)
  }

  function onStartConfirm(emp: EmployeeLite) {
    setRowErr((m) => ({ ...m, [emp.id]: '' }))
    setRowMsg((m) => ({ ...m, [emp.id]: '' }))
    const received = parseReceivedInput(receivedIn[emp.id] ?? '')
    if (received === null) {
      setRowErr((m) => ({ ...m, [emp.id]: 'လက်ခံရငွေ မှန်ကန်စွာ ထည့်ပါ' }))
      return
    }
    setResyncEmpId(null)
    setConfirmEmpId(emp.id)
  }

  async function onConfirmSave(emp: EmployeeLite) {
    if (!profile || savingId) return
    const received = parseReceivedInput(receivedIn[emp.id] ?? '')
    if (received === null) {
      setRowErr((m) => ({ ...m, [emp.id]: 'လက်ခံရငွေ မှန်ကန်စွာ ထည့်ပါ' }))
      return
    }
    const exp = expected.get(emp.id) ?? 0
    const savedRow = saved.get(emp.id)
    const noteTrim = (noteIn[emp.id] ?? '').trim()
    const reasonTrim = (reasonIn[emp.id] ?? '').trim()

    if (received !== exp && noteTrim.length < 2) {
      setRowErr((m) => ({
        ...m,
        [emp.id]: 'ငွေပမာဏ ကွာဟနေသဖြင့် မှတ်ချက် (အနည်းဆုံး ၂ လုံး) ထည့်ပါ',
      }))
      return
    }
    if (savedRow && reasonTrim.length < 2) {
      setRowErr((m) => ({
        ...m,
        [emp.id]: 'ပြင်ဆင်ရသည့် အကြောင်းပြချက် (အနည်းဆုံး ၂ လုံး) ထည့်ပါ',
      }))
      return
    }

    setSavingId(emp.id)
    setRowErr((m) => ({ ...m, [emp.id]: '' }))
    setRowMsg((m) => ({ ...m, [emp.id]: '' }))

    const { error } = await supabase.rpc('record_handover', {
      p_employee_id: emp.id,
      p_handover_date: date,
      p_received: received,
      p_note: noteTrim || null,
      p_change_reason: savedRow ? reasonTrim : null,
    })

    setSavingId(null)
    if (error) {
      setRowErr((m) => ({ ...m, [emp.id]: friendlyError(error) }))
      return
    }
    setConfirmEmpId(null)
    setRowMsg((m) => ({ ...m, [emp.id]: 'သိမ်းပြီးပါပြီ ✓' }))
    await load(date)
  }

  async function onConfirmResync(emp: EmployeeLite, savedRow: HandoverRow) {
    if (!isPrimaryOwner || savingId) return
    const reasonTrim = resyncReason.trim()
    if (reasonTrim.length < 2) {
      setRowErr((m) => ({
        ...m,
        [emp.id]: 'ပြင်ဆင်ရသည့် အကြောင်းပြချက် (အနည်းဆုံး ၂ လုံး) ထည့်ပါ',
      }))
      return
    }
    setSavingId(emp.id)
    setRowErr((m) => ({ ...m, [emp.id]: '' }))
    const { error } = await supabase.rpc('record_handover', {
      p_employee_id: emp.id,
      p_handover_date: date,
      p_received: Number(savedRow.received),
      p_note: savedRow.note,
      p_change_reason: reasonTrim,
    })
    setSavingId(null)
    if (error) {
      setRowErr((m) => ({ ...m, [emp.id]: friendlyError(error) }))
      return
    }
    setResyncEmpId(null)
    setResyncReason('')
    setRowMsg((m) => ({ ...m, [emp.id]: 'မျှော်မှန်းငွေ ပြန်ညှိပြီးပါပြီ ✓' }))
    await load(date)
  }

  async function toggleHistory(empId: string) {
    if (openHistoryId === empId) {
      setOpenHistoryId(null)
      return
    }
    setOpenHistoryId(empId)
    if (historyByEmp[empId]) return
    setHistoryLoadingId(empId)
    setHistoryErrorByEmp((m) => ({ ...m, [empId]: '' }))
    const fromDate = addDaysYmd(todayYmd, -13)
    const { data, error } = await supabase
      .from('cash_handovers')
      .select(
        'id, handover_date, employee_id, expected, received, note, change_reason, received_by, created_at, updated_at',
      )
      .eq('employee_id', empId)
      .gte('handover_date', fromDate)
      .lte('handover_date', todayYmd)
      .order('handover_date', { ascending: false })
      .order('id', { ascending: false })
    setHistoryLoadingId(null)
    if (error) {
      setHistoryErrorByEmp((m) => ({ ...m, [empId]: friendlyError(error) }))
      return
    }
    setHistoryByEmp((m) => ({ ...m, [empId]: (data ?? []) as HandoverRow[] }))
  }

  // H-G: Top summary aggregates SAVED rows ONLY + H-O unhandedCount.
  const totals = useMemo(
    () =>
      summarizeHandoverTotals(
        employees.map((e) => ({
          rawInput: saved.has(e.id) ? String(saved.get(e.id)!.received) : '',
          expected: expected.get(e.id) ?? 0,
          isSaved: saved.has(e.id),
        })),
      ),
    [employees, expected, saved],
  )

  function diffBadge(diff: number) {
    if (diff === 0)
      return (
        <span className="rounded-full bg-brand-100 px-2.5 py-1 text-xs font-semibold text-brand-800 dark:bg-brand-950 dark:text-brand-200">
          ကိုက်ညီပါတယ်
        </span>
      )
    if (diff < 0)
      return (
        <span className="rounded-full bg-red-100 px-2.5 py-1 text-xs font-semibold text-red-700 dark:bg-red-950 dark:text-red-300">
          လိုနေပါတယ် {formatMMK(-diff)}
        </span>
      )
    return (
      <span className="rounded-full bg-accent-100 px-2.5 py-1 text-xs font-semibold text-accent-800 dark:bg-amber-900 dark:text-amber-200">
        ပိုနေပါတယ် {formatMMK(diff)}
      </span>
    )
  }

  const isPastDate = date < todayYmd
  const pastDateBlockedForCaller = isPastDate && !isPrimaryOwner

  return (
    <div className="space-y-4 lg:space-y-6">
      <PageHeader
        title="ငွေလွှဲအပ်ခြင်း"
        subtitle="မျှော်မှန်းငွေနှင့် လက်ခံရငွေ အမှန် တိုက်စစ်ရန်"
      />
      <p className="text-sm text-stone-500 dark:text-neutral-400">
        မျှော်မှန်းငွေ = ထိုနေ့ ဝန်ထမ်း ကောက်ခံခဲ့သော ပို့ချိန်ငွေသား + ကြွေးကောက်ငွေသား
        (KBZPay/WavePay/ဘဏ် မပါ)။ လက်ခံရငွေ အမှန်ကို အရင် ရိုက်ထည့်ပြီး အတည်ပြုပါ။
      </p>

      <div className="flex flex-wrap items-end gap-3">
        <Field label="ရက်စွဲ" className="w-full max-w-xs">
          <input
            type="date"
            value={date}
            max={todayYmd}
            onChange={(e) => onDateChange(e.target.value)}
            className={inputCls}
          />
        </Field>
        <SecondaryButton onClick={onDailyCsv} disabled={csvBusy}>
          {csvBusy ? 'ထုတ်နေပါတယ်…' : 'နေ့စဉ် CSV ထုတ်မည်'}
        </SecondaryButton>
      </div>
      {csvMsg && <p className="text-sm">{csvMsg}</p>}

      {monthLocked && !loading && !loadError && (
        <div
          role="status"
          className="rounded-xl border border-amber-300 bg-amber-50 px-3.5 py-2.5 text-sm font-medium text-amber-900 dark:border-amber-800 dark:bg-amber-950/40 dark:text-amber-200"
        >
          🔒 ဤလကို ပိတ်ထားပြီးဖြစ်၍ ငွေလွှဲအပ် မှတ်တမ်း ထည့်သွင်း/ပြင်ဆင် ၍ မရပါ
        </div>
      )}

      {pastDateBlockedForCaller && !monthLocked && !loading && !loadError && (
        <div
          role="status"
          className="rounded-xl border border-stone-200 bg-stone-50 px-3.5 py-2.5 text-sm text-stone-700 dark:border-neutral-800 dark:bg-neutral-900 dark:text-neutral-300"
        >
          ယခင်ရက် မှတ်တမ်းများကို ကြည့်ရှုရန်သာ ဖြစ်ပါသည် (ပိုင်ရှင်သာ ယခင်ရက် ငွေအပ် ထည့်နိုင်ပါသည်)
        </div>
      )}

      {loadError && (
        <div
          role="alert"
          className="flex flex-wrap items-center justify-between gap-2 rounded-xl border border-red-200 bg-red-50 px-3.5 py-2.5 text-sm text-red-700 dark:border-red-900/60 dark:bg-red-950/40 dark:text-red-300"
        >
          <span>အချက်အလက် ဖတ်လို့မရပါ — {loadError}</span>
          <SecondaryButton size="sm" onClick={() => void load(date)}>
            ပြန်စမ်းပါ
          </SecondaryButton>
        </div>
      )}

      {loading ? (
        <LoadingState />
      ) : loadError ? null : (
        <>
          {/* H-G + H-O: Responsive 2-col phone / 4-col desktop summary (SAVED rows only) */}
          <div className="grid grid-cols-2 gap-2.5 lg:grid-cols-4">
            <StatCard
              label="မျှော်မှန်း စုစုပေါင်း"
              value={totals.counted > 0 ? formatMMK(totals.exp) : '—'}
              sub={`သိမ်းပြီး ${totals.counted} ဦး`}
            />
            <StatCard
              label="လက်ခံ စုစုပေါင်း"
              value={totals.counted > 0 ? formatMMK(totals.rec) : '—'}
            />
            <StatCard
              label="ကွာခြားချက်"
              value={totals.counted > 0 ? diffBadge(totals.diff) : '—'}
            />
            <StatCard
              label="မအပ်ရသေး"
              tone={totals.unhandedCount > 0 ? 'amber' : 'default'}
              value={`${totals.unhandedCount.toLocaleString('en-US')} ဦး`}
            />
          </div>

          {/* H-I (H3): Daily bank/wallet digital reconciliation total */}
          <Card className="border-brand-200/70 bg-brand-50/40 dark:border-brand-900/50 dark:bg-brand-950/20">
            <div className="flex flex-wrap items-center justify-between gap-2 text-sm">
              <div>
                <div className="font-semibold text-brand-900 dark:text-brand-200">
                  ယနေ့ ဒစ်ဂျစ်တယ် စုစုပေါင်း: {formatMMK(digitalTotal)}
                </div>
                <div className="text-xs text-stone-600 dark:text-neutral-400">
                  ဘဏ်/KPay/Wave တိုက်စစ်ရန် — ငွေသားအပ် စာရင်းထဲ မပါဝင်ပါ
                </div>
              </div>
              <span className="text-base font-bold tabular-nums text-brand-800 dark:text-brand-300">
                {formatMMK(digitalTotal)}
              </span>
            </div>
          </Card>

          <div className="space-y-3 lg:grid lg:grid-cols-2 lg:items-start lg:gap-4 lg:space-y-0">
            {employees.map((emp) => {
              const exp = expected.get(emp.id) ?? 0
              const entCash = entryCashByEmp.get(emp.id) ?? 0
              const pCash = payCashByEmp.get(emp.id) ?? 0
              const digAmt = digitalByEmp.get(emp.id) ?? 0
              const savedRow = saved.get(emp.id)
              const isSaved = savedRow !== undefined
              const rowState = evaluateHandoverRow(
                receivedIn[emp.id] ?? '',
                exp,
                isSaved,
              )
              const expectedChanged = isSaved && Number(savedRow.expected) !== exp
              const isSelfRow = isSaved && savedRow.employee_id === savedRow.received_by
              const selfEditBlocked =
                isSelfRow && profile !== null && profile.id === savedRow.received_by
              const sameDayEditable = !isSaved || isTodayYangon(savedRow.created_at)
              const canEditRow =
                !monthLocked &&
                !selfEditBlocked &&
                (isSaved ? sameDayEditable : !pastDateBlockedForCaller)
              const canOwnerResync =
                isPrimaryOwner && !monthLocked && isSaved && !sameDayEditable && expectedChanged

              const draftReceived = parseReceivedInput(receivedIn[emp.id] ?? '')
              const confirmDiff = draftReceived !== null ? draftReceived - exp : 0
              const isConfirming = confirmEmpId === emp.id
              const isResyncing = resyncEmpId === emp.id
              const receiverLabel = savedRow?.received_by
                ? (namesById.get(savedRow.received_by) ?? '—')
                : '—'
              const savedTime = savedRow
                ? formatTime12hYangon(savedRow.updated_at || savedRow.created_at)
                : ''
              const empHist = historyByEmp[emp.id]
              const historyOpen = openHistoryId === emp.id

              return (
                <Card key={emp.id}>
                  <div className="flex flex-wrap items-center justify-between gap-2">
                    <div className="flex min-w-0 flex-wrap items-center gap-1.5 font-semibold">
                      <span className="truncate">{emp.name}</span>
                      {!emp.active && (
                        <span className="shrink-0 rounded-full bg-amber-100 px-2 py-0.5 text-xs font-medium text-amber-800 dark:bg-amber-950/60 dark:text-amber-300">
                          နားထားသည်
                        </span>
                      )}
                      {isSelfRow && (
                        <span className="shrink-0 rounded-full bg-amber-100 px-2 py-0.5 text-xs font-semibold text-amber-900 dark:bg-amber-900/60 dark:text-amber-200">
                          ကိုယ်တိုင် အပ်/လက်ခံ
                        </span>
                      )}
                    </div>
                    {rowState.revealed && rowState.diff !== null ? (
                      diffBadge(rowState.diff)
                    ) : (
                      <span className="rounded-full bg-stone-100 px-2.5 py-1 text-xs font-medium text-stone-600 dark:bg-neutral-800 dark:text-neutral-300">
                        မစစ်ရသေး
                      </span>
                    )}
                  </div>

                  {/* H-K: Saved provenance (receiver + 12h AM/PM time) */}
                  {isSaved && (
                    <div className="mt-1.5 text-xs text-stone-500 dark:text-neutral-400">
                      လက်ခံသူ: <span className="font-medium text-stone-700 dark:text-neutral-200">{receiverLabel}</span>
                      {savedTime ? ` · ${savedTime}` : ''}
                    </div>
                  )}

                  <div className="mt-3">
                    <Field label="လက်ခံရငွေ (ကျပ်)">
                      <MoneyInput
                        value={receivedIn[emp.id] ?? ''}
                        onValueChange={(digits) => {
                          setReceivedIn((m) => ({ ...m, [emp.id]: digits }))
                          if (confirmEmpId === emp.id) setConfirmEmpId(null)
                        }}
                        disabled={!canEditRow}
                        className={`${inputCls} disabled:cursor-not-allowed disabled:opacity-60`}
                        placeholder="ရေတွက်ရငွေ ထည့်ပါ"
                      />
                    </Field>
                  </div>

                  {/* H-G: Revealed ONLY when saved (true blind count!) */}
                  {rowState.revealed && (
                    <div
                      className={`mt-2.5 space-y-1 rounded-xl px-3 py-2 text-sm ${
                        rowState.status === 'short'
                          ? 'border border-red-200 bg-red-50 text-red-700 dark:border-red-900 dark:bg-red-950/40 dark:text-red-300'
                          : rowState.status === 'over'
                            ? 'border border-amber-300 bg-amber-50 text-amber-800 dark:border-amber-800 dark:bg-amber-950/40 dark:text-amber-200'
                            : 'bg-stone-50 text-stone-700 dark:bg-neutral-800/60 dark:text-neutral-200'
                      }`}
                    >
                      <div className="flex flex-wrap items-center justify-between gap-2">
                        <span className="tabular-nums">
                          မျှော်မှန်းငွေ: <span className="font-semibold">{formatMMK(exp)}</span>
                        </span>
                        {rowState.diff !== null && (
                          <span className="font-semibold tabular-nums">
                            {rowState.diff === 0
                              ? 'ကိုက်ညီပါတယ်'
                              : rowState.diff < 0
                                ? `လိုနေပါတယ် ${formatMMK(-rowState.diff)}`
                                : `ပိုနေပါတယ် ${formatMMK(rowState.diff)}`}
                          </span>
                        )}
                      </div>
                      {/* H-O: Post-reveal delivery cash vs collection cash breakdown */}
                      <div className="text-xs opacity-80 tabular-nums">
                        ပို့ချိန်ငွေသား: {formatMMK(entCash)} · ကြွေးကောက်ငွေသား: {formatMMK(pCash)}
                      </div>
                    </div>
                  )}

                  {/* H-I: Separate informational digital line (shown after reveal or when saved) */}
                  {rowState.revealed && digAmt > 0 && (
                    <p className="mt-1.5 text-xs text-stone-500 dark:text-neutral-400">
                      ဒစ်ဂျစ်တယ် လက်ခံထားငွေ: {formatMMK(digAmt)} (ငွေသား အပ်ရန် မလို)
                    </p>
                  )}

                  <input
                    type="text"
                    value={noteIn[emp.id] ?? ''}
                    onChange={(e) => setNoteIn((m) => ({ ...m, [emp.id]: e.target.value }))}
                    disabled={!canEditRow}
                    className={`${inputCls} mt-2.5 disabled:cursor-not-allowed disabled:opacity-60`}
                    placeholder="မှတ်ချက် (ကွာဟလျှင် မဖြစ်မနေ ထည့်ပါ)"
                  />

                  {/* H-M: Expected drift warning + primary-owner re-sync */}
                  {expectedChanged && (
                    <div className="mt-2.5 space-y-2 rounded-xl border border-amber-300 bg-amber-50/70 p-2.5 text-sm dark:border-amber-800 dark:bg-amber-950/30">
                      <p className="font-medium text-amber-900 dark:text-amber-200">
                        ⚠️ သိမ်းထားစဉ် မျှော်မှန်းငွေ {formatMMK(Number(savedRow.expected))} — ယခု
                        မှတ်တမ်းများ ပြောင်းလဲ၍ {formatMMK(exp)} ဖြစ်သွားပါပြီ
                      </p>
                      {canOwnerResync && !isResyncing && (
                        <SecondaryButton
                          size="sm"
                          onClick={() => {
                            setConfirmEmpId(null)
                            setResyncEmpId(emp.id)
                            setResyncReason('')
                          }}
                        >
                          ပြန်ညှိမည်
                        </SecondaryButton>
                      )}
                      {canOwnerResync && isResyncing && (
                        <div className="space-y-2 pt-1">
                          <input
                            type="text"
                            value={resyncReason}
                            onChange={(e) => setResyncReason(e.target.value)}
                            placeholder="ပြန်ညှိရသည့် အကြောင်းပြချက် (အနည်းဆုံး ၂ လုံး)"
                            className={inputCls}
                          />
                          <div className="flex flex-wrap gap-2">
                            <PrimaryButton
                              size="sm"
                              disabled={savingId !== null}
                              onClick={() => void onConfirmResync(emp, savedRow)}
                            >
                              {savingId === emp.id ? 'သိမ်းနေပါတယ်…' : 'သေချာပါတယ်, ပြန်ညှိမည်'}
                            </PrimaryButton>
                            <SecondaryButton
                              size="sm"
                              disabled={savingId !== null}
                              onClick={() => {
                                setResyncEmpId(null)
                                setResyncReason('')
                              }}
                            >
                              မလုပ်တော့ပါ
                            </SecondaryButton>
                          </div>
                        </div>
                      )}
                    </div>
                  )}

                  {/* H-J: Self-handover edit lock note */}
                  {selfEditBlocked && (
                    <p className="mt-2 text-xs font-medium text-amber-800 dark:text-amber-300">
                      ကိုယ်တိုင် ပြင်၍ မရပါ — အခြား OM တစ်ဦး ပြင်ပေးရန်
                    </p>
                  )}

                  {/* H-L: Same-day lock note on saved past-day rows */}
                  {isSaved && !sameDayEditable && !monthLocked && !selfEditBlocked && (
                    <p className="mt-2 text-xs text-stone-500 dark:text-neutral-400">
                      🔒 ယခင်ရက် သိမ်းပြီးသား မှတ်တမ်းဖြစ်၍ ပြင်ဆင်၍ မရပါ
                    </p>
                  )}

                  {/* H-H: Inline confirmation panel (reveals expected/diff ONLY here before save!) */}
                  {isConfirming && canEditRow && draftReceived !== null && (
                    <div className="mt-3 space-y-2.5 rounded-xl border border-brand-600 bg-brand-50/40 p-3 dark:border-brand-800 dark:bg-brand-950/20">
                      <div className="text-sm font-semibold">
                        ငွေလွှဲအပ် အတည်ပြုချက် — {emp.name}
                      </div>
                      <dl className="space-y-1 text-sm">
                        <div className="flex items-center justify-between gap-2">
                          <dt className="text-stone-600 dark:text-neutral-400">ရေတွက်ရငွေ</dt>
                          <dd className="font-bold tabular-nums">{formatMMK(draftReceived)}</dd>
                        </div>
                        <div className="flex items-center justify-between gap-2">
                          <dt className="text-stone-600 dark:text-neutral-400">မျှော်မှန်းငွေ (ငွေသား)</dt>
                          <dd className="font-semibold tabular-nums">{formatMMK(exp)}</dd>
                        </div>
                        <div className="flex items-center justify-between gap-2">
                          <dt className="text-stone-600 dark:text-neutral-400">ကွာခြားချက်</dt>
                          <dd>{diffBadge(confirmDiff)}</dd>
                        </div>
                      </dl>
                      <div className="text-xs text-stone-600 dark:text-neutral-400 tabular-nums">
                        ပို့ချိန်ငွေသား: {formatMMK(entCash)} · ကြွေးကောက်ငွေသား: {formatMMK(pCash)}
                      </div>
                      {digAmt > 0 && (
                        <div className="text-xs text-stone-600 dark:text-neutral-400">
                          ဒစ်ဂျစ်တယ် လက်ခံထားငွေ: {formatMMK(digAmt)} (ငွေသား အပ်ရန် မလို)
                        </div>
                      )}
                      {confirmDiff !== 0 && (
                        <Field label="ကွာဟချက် မှတ်ချက် (မဖြစ်မနေ ထည့်ပါ)">
                          <input
                            type="text"
                            value={noteIn[emp.id] ?? ''}
                            onChange={(e) => setNoteIn((m) => ({ ...m, [emp.id]: e.target.value }))}
                            placeholder="ကွာဟရသည့် အကြောင်းရင်း (အနည်းဆုံး ၂ လုံး)"
                            className={inputCls}
                          />
                        </Field>
                      )}
                      {isSaved && (
                        <Field label="ပြင်ဆင်ရသည့် အကြောင်းပြချက် (မဖြစ်မနေ ထည့်ပါ)">
                          <input
                            type="text"
                            value={reasonIn[emp.id] ?? ''}
                            onChange={(e) => setReasonIn((m) => ({ ...m, [emp.id]: e.target.value }))}
                            placeholder="ပြင်ဆင်ရသည့် အကြောင်းပြချက် (အနည်းဆုံး ၂ လုံး)"
                            className={inputCls}
                          />
                        </Field>
                      )}
                      <div className="flex flex-wrap gap-2 pt-1">
                        <PrimaryButton
                          onClick={() => void onConfirmSave(emp)}
                          disabled={savingId !== null}
                          className="flex-1"
                        >
                          {savingId === emp.id ? 'သိမ်းနေပါတယ်…' : 'သေချာပါတယ်, သိမ်းမည်'}
                        </PrimaryButton>
                        <SecondaryButton
                          onClick={() => setConfirmEmpId(null)}
                          disabled={savingId !== null}
                          className="flex-1"
                        >
                          မလုပ်တော့ပါ
                        </SecondaryButton>
                      </div>
                    </div>
                  )}

                  {rowErr[emp.id] && (
                    <p className="mt-2 text-sm text-red-600 dark:text-red-400" role="alert">
                      {rowErr[emp.id]}
                    </p>
                  )}

                  <div className="mt-3 flex flex-wrap items-center justify-between gap-2">
                    <div className="flex items-center gap-3">
                      {canEditRow && !isConfirming && (
                        <PrimaryButton
                          onClick={() => onStartConfirm(emp)}
                          disabled={savingId !== null}
                        >
                          {isSaved ? 'ပြင်မည်' : 'လက်ခံမည်'}
                        </PrimaryButton>
                      )}
                      {rowMsg[emp.id] && (
                        <span className="text-sm font-medium text-brand-700 dark:text-brand-300">
                          {rowMsg[emp.id]}
                        </span>
                      )}
                    </div>
                    <SecondaryButton size="sm" onClick={() => void toggleHistory(emp.id)}>
                      {historyOpen ? 'မှတ်တမ်း ပိတ်ရန်' : 'မှတ်တမ်း (၁၄ ရက်)'}
                    </SecondaryButton>
                  </div>

                  {/* H-K: Expandable 14-day per-employee handover history */}
                  {historyOpen && (
                    <div className="mt-3 border-t border-stone-100 pt-3 text-xs dark:border-neutral-800">
                      {historyLoadingId === emp.id ? (
                        <p className="text-stone-500 dark:text-neutral-400">ဖတ်နေပါတယ်…</p>
                      ) : historyErrorByEmp[emp.id] ? (
                        <p className="text-red-600 dark:text-red-400">{historyErrorByEmp[emp.id]}</p>
                      ) : !empHist || empHist.length === 0 ? (
                        <p className="text-stone-500 dark:text-neutral-400">
                          ပြီးခဲ့သည့် ၁၄ ရက်အတွင်း မှတ်တမ်း မရှိပါ
                        </p>
                      ) : (
                        <ul className="divide-y divide-stone-100 dark:divide-neutral-800">
                          {empHist.map((h) => {
                            const hDiff = Number(h.received) - Number(h.expected)
                            const hRec = h.received_by ? (namesById.get(h.received_by) ?? '—') : '—'
                            return (
                              <li key={h.id} className="space-y-0.5 py-2">
                                <div className="flex flex-wrap items-center justify-between gap-2">
                                  <span className="font-semibold">{h.handover_date}</span>
                                  <span
                                    className={`font-semibold tabular-nums ${
                                      hDiff < 0
                                        ? 'text-red-600 dark:text-red-400'
                                        : hDiff > 0
                                          ? 'text-amber-700 dark:text-amber-300'
                                          : 'text-brand-700 dark:text-brand-300'
                                    }`}
                                  >
                                    {hDiff === 0
                                      ? 'ကိုက်ညီ'
                                      : hDiff < 0
                                        ? `လို ${formatMMK(-hDiff)}`
                                        : `ပို ${formatMMK(hDiff)}`}
                                  </span>
                                </div>
                                <div className="text-stone-600 dark:text-neutral-400 tabular-nums">
                                  မျှော်မှန်း {formatMMK(Number(h.expected))} · လက်ခံ{' '}
                                  {formatMMK(Number(h.received))} · လက်ခံသူ {hRec}
                                </div>
                                {h.note && (
                                  <div className="text-stone-500 dark:text-neutral-400">
                                    မှတ်ချက်: {h.note}
                                  </div>
                                )}
                              </li>
                            )
                          })}
                        </ul>
                      )}
                    </div>
                  )}
                </Card>
              )
            })}
            {employees.length === 0 && (
              <div className="lg:col-span-2">
                <EmptyState text="ဝန်ထမ်း မရှိသေးပါ" />
              </div>
            )}
          </div>

          {otherReceivers.length > 0 && (
            <Card className="border-dashed">
              <CardTitle>အခြား လက်ခံသူများ (ငွေအပ်စာရင်း မပါ)</CardTitle>
              <p className="mt-1 text-xs text-stone-500 dark:text-neutral-400">
                ပိုင်ရှင် တိုက်ရိုက်လက်ခံသော ငွေသား (ကြည့်ရန်သာ — ငွေအပ်စာရင်း မလိုပါ)
              </p>
              <ul className="mt-3 divide-y divide-stone-100 text-sm dark:divide-neutral-800/70">
                {otherReceivers.map((r) => (
                  <li key={r.id} className="flex items-center justify-between gap-2 py-2">
                    <span className="flex min-w-0 items-center gap-2">
                      <span className="truncate font-medium">{r.name}</span>
                      {r.kind === 'owner' && (
                        <span className="shrink-0 rounded-full bg-brand-50 px-2 py-0.5 text-xs font-medium text-brand-700 dark:bg-brand-950/60 dark:text-brand-300">
                          ပိုင်ရှင်
                        </span>
                      )}
                      {r.kind === 'inactive' && (
                        <span className="shrink-0 rounded-full bg-amber-100 px-2 py-0.5 text-xs font-medium text-amber-800 dark:bg-amber-950/60 dark:text-amber-300">
                          နားထားသည်
                        </span>
                      )}
                    </span>
                    <span className="shrink-0 font-semibold tabular-nums">
                      {formatMMK(r.amount)}
                    </span>
                  </li>
                ))}
              </ul>
              <div className="mt-2 flex items-center justify-between border-t border-stone-200/80 pt-2 text-sm font-semibold dark:border-neutral-800">
                <span>စုစုပေါင်း</span>
                <span className="tabular-nums">
                  {formatMMK(otherReceivers.reduce((s, r) => s + r.amount, 0))}
                </span>
              </div>
            </Card>
          )}
        </>
      )}
    </div>
  )
}
