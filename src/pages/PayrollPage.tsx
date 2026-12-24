import { useCallback, useEffect, useMemo, useRef, useState, type FormEvent } from 'react'
import {
  AlertTriangle,
  Banknote,
  CheckCircle2,
  Gift,
  HandCoins,
  Lock,
  Plus,
  RefreshCw,
  Trash2,
  UserX,
  Wallet,
} from 'lucide-react'
import { useAuth } from '../context/AuthContext'
import { supabase } from '../lib/supabase'
import { friendlyError } from '../lib/friendlyError'
import { fetchAll } from '../lib/fetchAll'
import { generateClientRequestId } from '../lib/offlineQueue'
import { canEditPayrollRow } from '../lib/pack2Guards'
import {
  PAYROLL_MONTH_NAMES,
  buildPayrollMonthOptions,
  computePayrollRows,
  summarizeMonthPayroll,
  type AdvanceView,
  type UserPayroll,
} from '../lib/payroll'
import {
  ROLE_LABELS,
  formatMMK,
  isTodayYangon,
  personName,
  todayYangon,
  type Advance,
  type AdvanceRepayment,
  type Bonus,
  type PayrollRun,
  type Profile,
  type SalarySetting,
} from '../lib/types'
import { ICON_STROKE } from '../components/icons'
import { MoneyInput } from '../components/MoneyInput'
import {
  Banner,
  Card,
  DangerButton,
  EmptyState,
  Field,
  LoadingState,
  PageHeader,
  PrimaryButton,
  SecondaryButton,
  StatCard,
  inputCls,
} from '../components/ui'

/** Turn pay_month RPC errors into a readable Burmese message. */
function readablePayError(message: string, month: string): string {
  if (message.startsWith('already_paid:')) return message.slice('already_paid:'.length).trim()
  if (message.startsWith('month_locked:')) {
    const [y, m] = month.split('-').map(Number)
    return `${PAYROLL_MONTH_NAMES[m - 1]} ${y} လ ပိတ်ထားပြီး ဖြစ်လို့ လစာ ပေးလို့ မရပါ`
  }
  if (message.startsWith('forbidden')) return 'ပိုင်ရှင် / မန်နေဂျာ သာ လစာ ပေးနိုင်ပါတယ်'
  return friendlyError(message)
}

export default function PayrollPage() {
  const [todayYmd, setTodayYmd] = useState<string>(() => todayYangon())
  const [month, setMonth] = useState<string>(() => todayYangon().slice(0, 7))
  const [profiles, setProfiles] = useState<Profile[]>([])
  const [salaries, setSalaries] = useState<SalarySetting[]>([])
  const [bonuses, setBonuses] = useState<Bonus[]>([])
  const [advances, setAdvances] = useState<Advance[]>([])
  const [repayments, setRepayments] = useState<AdvanceRepayment[]>([])
  const [runs, setRuns] = useState<PayrollRun[]>([])
  const [lockedMonths, setLockedMonths] = useState<Set<string>>(new Set())
  const [loading, setLoading] = useState(true)
  const [loadedOnce, setLoadedOnce] = useState(false)
  const [loadError, setLoadError] = useState<string | null>(null)
  const [msg, setMsg] = useState<string | null>(null)
  const [okMsg, setOkMsg] = useState<string | null>(null)

  const loadSeqRef = useRef(0)

  // Yangon midnight / month-end rollover on focus & visibility restore
  useEffect(() => {
    function checkRollover() {
      const next = todayYangon()
      setTodayYmd((prev) => (prev === next ? prev : next))
    }
    function onVis() {
      if (document.visibilityState === 'visible') checkRollover()
    }
    window.addEventListener('focus', checkRollover)
    document.addEventListener('visibilitychange', onVis)
    return () => {
      window.removeEventListener('focus', checkRollover)
      document.removeEventListener('visibilitychange', onVis)
    }
  }, [])

  const load = useCallback(async () => {
    const seq = ++loadSeqRef.current
    setLoading(true)
    setLoadError(null)
    try {
      const [pfRows, salRows, bonRows, advRows, repRows, runRows, lockRes] = await Promise.all([
        fetchAll<Profile>((a, b) =>
          supabase
            .from('profiles')
            .select('id, username, display_name, role, agent_id, active')
            .in('role', ['staff', 'manager'])
            .order('username')
            .order('id')
            .range(a, b),
        ),
        fetchAll<SalarySetting>((a, b) =>
          supabase.from('salary_settings').select('*').order('user_id').range(a, b),
        ),
        fetchAll<Bonus>((a, b) =>
          supabase
            .from('bonuses')
            .select('*')
            .eq('month', month)
            .order('created_at')
            .order('id')
            .range(a, b),
        ),
        fetchAll<Advance>((a, b) =>
          supabase
            .from('advances')
            .select('*')
            .order('advance_date')
            .order('created_at')
            .order('id')
            .range(a, b),
        ),
        fetchAll<AdvanceRepayment>((a, b) =>
          supabase.from('advance_repayments').select('*').order('id').range(a, b),
        ),
        fetchAll<PayrollRun>((a, b) =>
          supabase
            .from('payroll_runs')
            .select('*')
            .eq('month', month)
            .order('id')
            .range(a, b),
        ),
        supabase.from('month_locks').select('month'),
      ])
      if (seq !== loadSeqRef.current) return
      if (lockRes.error) throw new Error(lockRes.error.message)

      setProfiles(pfRows)
      setSalaries(salRows)
      setBonuses(bonRows)
      setAdvances(advRows)
      setRepayments(repRows)
      setRuns(runRows)
      setLockedMonths(
        new Set(((lockRes.data ?? []) as { month: string }[]).map((r) => r.month.slice(0, 7))),
      )
      setLoadedOnce(true)
    } catch (err) {
      if (seq !== loadSeqRef.current) return
      setLoadError(friendlyError(err))
    }
    if (seq === loadSeqRef.current) {
      setLoading(false)
    }
  }, [month])

  useEffect(() => {
    void load()
  }, [load])

  const rows = useMemo<UserPayroll[]>(
    () =>
      computePayrollRows({
        profiles,
        salaries,
        bonuses,
        advances,
        repayments,
        runs,
        month,
      }),
    [profiles, salaries, bonuses, advances, repayments, runs, month],
  )

  const monthSummary = useMemo(() => summarizeMonthPayroll(rows), [rows])
  const options = useMemo(() => buildPayrollMonthOptions(todayYmd), [todayYmd])
  const isMonthLocked = lockedMonths.has(month)
  const salaryByUser = useMemo(
    () => new Map(salaries.map((s) => [s.user_id, s.monthly_salary])),
    [salaries],
  )

  return (
    <div className="space-y-4 lg:space-y-6">
      <PageHeader
        title="လစာ စီမံခန့်ခွဲမှု"
        subtitle="ဝန်ထမ်းများ၏ လစဉ် လစာ၊ အပိုဆုနှင့် ကြိုတင်ငွေ စီမံရန်"
      />

      {/* Month picker */}
      <Card>
        <div className="flex flex-wrap items-end justify-between gap-3">
          <Field label="လ ရွေးရန်" className="w-full sm:max-w-xs">
            <select
              value={month}
              onChange={(e) => {
                setMonth(e.target.value)
                setMsg(null)
                setOkMsg(null)
              }}
              className={inputCls}
            >
              {options.map((o) => (
                <option key={o.value} value={o.value}>
                  {o.label}
                </option>
              ))}
            </select>
          </Field>
          {isMonthLocked && (
            <span className="inline-flex items-center gap-1.5 rounded-full bg-amber-100/90 px-3 py-1.5 text-xs font-semibold text-amber-900 dark:bg-amber-950/60 dark:text-amber-200">
              <Lock className="h-3.5 w-3.5 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
              <span>ပိတ်ထားသော လ</span>
            </span>
          )}
        </div>
      </Card>

      {isMonthLocked && (
        <Banner tone="amber">
          {month} လ ပိတ်ထားပြီးသားပါ — ဤလအတွက် အပိုဆု၊ ကြိုတင်ငွေနှင့် လစာပေးမှု ပြောင်းလဲ၍ မရပါ
        </Banner>
      )}

      {loadError && (
        <Banner
          tone="red"
          action={
            <SecondaryButton
              size="sm"
              onClick={() => void load()}
              className="min-h-[44px] shrink-0"
            >
              <RefreshCw className="mr-1.5 h-4 w-4" strokeWidth={ICON_STROKE} aria-hidden="true" />
              ထပ်ကြိုးစားမည်
            </SecondaryButton>
          }
        >
          {loadError}
        </Banner>
      )}

      {msg && <Banner tone="red">{msg}</Banner>}
      {okMsg && <Banner tone="brand">{okMsg}</Banner>}

      {loading && !loadedOnce ? (
        <LoadingState />
      ) : !loadedOnce ? (
        <EmptyState text="လစာ အချက်အလက် ဖတ်မရပါ — အပေါ်မှ ထပ်ကြိုးစားမည် ခလုတ်ကို နှိပ်ပါ" />
      ) : (
        <>
          {/* Month KPI Summary Strip */}
          {rows.length > 0 && (
            <div className="grid grid-cols-1 gap-2.5 sm:grid-cols-3 lg:gap-3">
              <StatCard
                label="စုစုပေါင်း လစာ (ဒီလ)"
                value={formatMMK(monthSummary.totalNet)}
                sub={`ဝန်ထမ်း ${monthSummary.employeeCount.toLocaleString('en-US')} ဦး`}
                tone="brand"
                icon={<HandCoins className="h-4 w-4" strokeWidth={ICON_STROKE} aria-hidden="true" />}
                iconCls="bg-sky-500/15 text-sky-700 dark:bg-sky-400/20 dark:text-sky-200"
              />
              <StatCard
                label="ပေးပြီး / ကျန်"
                value={`${monthSummary.paidCount} / ${monthSummary.unpaidCount} ဦး`}
                sub={`ပေးပြီး ${formatMMK(monthSummary.paidNet)} · ကျန် ${formatMMK(monthSummary.unpaidNet)}`}
                icon={<CheckCircle2 className="h-4 w-4" strokeWidth={ICON_STROKE} aria-hidden="true" />}
                iconCls="bg-emerald-500/15 text-emerald-700 dark:bg-emerald-400/20 dark:text-emerald-200"
              />
              <StatCard
                label="ကြိုတင်ငွေ ကျန်ရှိ စုစုပေါင်း"
                value={formatMMK(monthSummary.totalOutstanding)}
                tone={monthSummary.totalOutstanding > 0 ? 'amber' : 'default'}
                icon={<Wallet className="h-4 w-4" strokeWidth={ICON_STROKE} aria-hidden="true" />}
                iconCls="bg-amber-500/15 text-amber-700 dark:bg-amber-400/20 dark:text-amber-200"
              />
            </div>
          )}

          <div className="space-y-3 lg:space-y-4">
            {rows.map((row) => (
              <PayrollCard
                key={row.user.id}
                row={row}
                month={month}
                todayYmd={todayYmd}
                isMonthLocked={isMonthLocked}
                lockedMonths={lockedMonths}
                salarySetting={salaryByUser.get(row.user.id) ?? 0}
                onChanged={load}
                onError={(m) => {
                  setMsg(m)
                  if (m) setOkMsg(null)
                }}
                onOk={(m) => {
                  setMsg(null)
                  setOkMsg(m)
                }}
                onPaid={(name) => {
                  setMsg(null)
                  setOkMsg(`${name} ၏ လစာ ပေးပြီးပါပြီ`)
                  void load()
                }}
              />
            ))}
            {rows.length === 0 && <EmptyState text="လစာ ရမည့် ဝန်ထမ်း မရှိသေးပါ" />}
          </div>
        </>
      )}
    </div>
  )
}

function PayrollCard({
  row,
  month,
  todayYmd,
  isMonthLocked,
  lockedMonths,
  salarySetting,
  onChanged,
  onError,
  onOk,
  onPaid,
}: {
  row: UserPayroll
  month: string
  todayYmd: string
  isMonthLocked: boolean
  lockedMonths: Set<string>
  salarySetting: number
  onChanged: () => Promise<void>
  onError: (m: string | null) => void
  onOk: (m: string) => void
  onPaid: (username: string) => void
}) {
  const { profile, isPrimaryOwner } = useAuth()
  const isSelf = row.user.id === profile?.id
  const isInactive = !row.user.active
  const editable = canEditPayrollRow(row.user.id, profile?.id, row.user.role) && !isInactive
  const paid = row.run !== null

  const [busy, setBusy] = useState(false)

  // Salary setting + 2-step confirmation
  const [salaryDraft, setSalaryDraft] = useState<string | null>(null)
  const [confirmSalary, setConfirmSalary] = useState(false)

  // Bonus create (2-step + client_request_id) & delete (mandatory reason)
  const [bonusAmount, setBonusAmount] = useState('')
  const [bonusNote, setBonusNote] = useState('')
  const [bonusReqId, setBonusReqId] = useState<string>(() => generateClientRequestId())
  const [confirmBonusCreate, setConfirmBonusCreate] = useState(false)
  const [confirmBonusId, setConfirmBonusId] = useState<string | null>(null)
  const [bonusDeleteReason, setBonusDeleteReason] = useState('')

  // Advance create (2-step + client_request_id) & delete (mandatory reason)
  const [advDate, setAdvDate] = useState<string>(todayYmd)
  const [advAmount, setAdvAmount] = useState('')
  const [advMode, setAdvMode] = useState<'once' | 'monthly'>('once')
  const [advInstallment, setAdvInstallment] = useState('')
  const [advNote, setAdvNote] = useState('')
  const [advReqId, setAdvReqId] = useState<string>(() => generateClientRequestId())
  const [confirmAdvCreate, setConfirmAdvCreate] = useState(false)
  const [confirmAdvanceId, setConfirmAdvanceId] = useState<string | null>(null)
  const [advDeleteReason, setAdvDeleteReason] = useState('')

  // Pay 2-step confirmation (OA-11 auto-reset when month or figures change)
  const [confirmPay, setConfirmPay] = useState(false)
  const prevTodayRef = useRef(todayYmd)

  useEffect(() => {
    if (prevTodayRef.current !== todayYmd) {
      const prev = prevTodayRef.current
      prevTodayRef.current = todayYmd
      setAdvDate((cur) => (cur === prev ? todayYmd : cur))
    }
  }, [todayYmd])

  useEffect(() => {
    setConfirmPay(false)
    setConfirmBonusCreate(false)
    setConfirmBonusId(null)
    setBonusDeleteReason('')
  }, [month, row.base, row.bonusTotal, row.deduction, row.net])

  const salaryValue = salaryDraft ?? String(salarySetting || '')
  const nextSalaryAmount = Number(salaryValue) || 0
  const effectiveAdvDate = isPrimaryOwner ? advDate || todayYmd : todayYmd
  const advMonthKey = effectiveAdvDate.slice(0, 7)
  const isAdvDateLocked = lockedMonths.has(advMonthKey)
  const isAdvBackdated = isPrimaryOwner && Boolean(effectiveAdvDate && effectiveAdvDate < todayYmd)

  const resetBonusDraftConfirm = useCallback(() => {
    setConfirmBonusCreate(false)
    setBonusReqId(generateClientRequestId())
  }, [])

  const resetAdvDraftConfirm = useCallback(() => {
    setConfirmAdvCreate(false)
    setAdvReqId(generateClientRequestId())
  }, [])

  function onRequestSaveSalary() {
    if (busy || !editable || salaryDraft === null) return
    onError(null)
    setConfirmSalary(true)
  }

  async function doSaveSalary() {
    if (busy || !editable || salaryDraft === null) return
    setBusy(true)
    onError(null)
    const { error } = await supabase
      .from('salary_settings')
      .upsert(
        { user_id: row.user.id, monthly_salary: nextSalaryAmount },
        { onConflict: 'user_id' },
      )
    if (error) {
      onError(friendlyError(error))
      setConfirmSalary(false)
    } else {
      setSalaryDraft(null)
      setConfirmSalary(false)
      onOk(`${personName(row.user)} ၏ အခြေခံလစာ သိမ်းပြီးပါပြီ`)
      await onChanged()
    }
    setBusy(false)
  }

  function onRequestAddBonus(e: FormEvent) {
    e.preventDefault()
    if (busy || !editable || paid || isMonthLocked) return
    const amount = Number(bonusAmount) || 0
    if (amount <= 0) {
      onError('အပိုဆု ပမာဏ မှန်ကန်စွာ ထည့်ပါ')
      return
    }
    onError(null)
    setConfirmBonusCreate(true)
  }

  async function doAddBonus() {
    if (busy || !editable || paid || isMonthLocked) return
    const amount = Number(bonusAmount) || 0
    if (amount <= 0) {
      setConfirmBonusCreate(false)
      return
    }
    setBusy(true)
    onError(null)
    const { error } = await supabase.rpc('create_bonus', {
      p_user: row.user.id,
      p_month: month,
      p_amount: amount,
      p_note: bonusNote.trim() || null,
      p_client_request_id: bonusReqId,
    })
    if (error) {
      onError(friendlyError(error))
      setConfirmBonusCreate(false)
    } else {
      setBonusAmount('')
      setBonusNote('')
      setBonusReqId(generateClientRequestId())
      setConfirmBonusCreate(false)
      onOk(`${personName(row.user)} အတွက် အပိုဆု ထည့်ပြီးပါပြီ`)
      await onChanged()
    }
    setBusy(false)
  }

  async function doDeleteBonus(b: Bonus) {
    if (busy || !editable) return
    const trimmed = bonusDeleteReason.trim()
    if (trimmed.length < 2) {
      onError('ဖျက်ရသည့် အကြောင်းရင်း (အနည်းဆုံး ၂ လုံး) ရေးပါ')
      return
    }
    setBusy(true)
    onError(null)
    const { error } = await supabase.rpc('delete_bonus', {
      p_bonus_id: b.id,
      p_reason: trimmed,
    })
    if (error) {
      onError(friendlyError(error))
    } else {
      onOk('အပိုဆု မှတ်တမ်း ဖျက်ပြီးပါပြီ')
    }
    setConfirmBonusId(null)
    setBonusDeleteReason('')
    await onChanged()
    setBusy(false)
  }

  function onRequestAddAdvance(e: FormEvent) {
    e.preventDefault()
    if (busy || !editable || isAdvDateLocked) return
    const amount = Number(advAmount) || 0
    const installment = advMode === 'monthly' ? Number(advInstallment) || 0 : 0
    if (amount <= 0) {
      onError('ကြိုတင်ငွေ ပမာဏ မှန်ကန်စွာ ထည့်ပါ')
      return
    }
    if (advMode === 'monthly' && installment <= 0) {
      onError('လစဉ် ဖြတ်မည့် ပမာဏ ထည့်ပါ')
      return
    }
    if (advMode === 'monthly' && installment > amount) {
      onError('လစဉ် ဖြတ်မည့် ပမာဏသည် ကြိုတင်ငွေ ပမာဏထက် မကျော်ရပါ')
      return
    }
    onError(null)
    setConfirmAdvCreate(true)
  }

  async function doAddAdvance() {
    if (busy || !editable || isAdvDateLocked) return
    const amount = Number(advAmount) || 0
    const installment = advMode === 'monthly' ? Number(advInstallment) || 0 : 0
    if (amount <= 0 || (advMode === 'monthly' && (installment <= 0 || installment > amount))) {
      setConfirmAdvCreate(false)
      return
    }
    setBusy(true)
    onError(null)
    const { error } = await supabase.rpc('create_advance', {
      p_user: row.user.id,
      p_advance_date: effectiveAdvDate,
      p_amount: amount,
      p_installment: installment,
      p_note: advNote.trim() || null,
      p_client_request_id: advReqId,
    })
    if (error) {
      onError(friendlyError(error))
      setConfirmAdvCreate(false)
    } else {
      setAdvAmount('')
      setAdvInstallment('')
      setAdvNote('')
      setAdvDate(todayYmd)
      setAdvReqId(generateClientRequestId())
      setConfirmAdvCreate(false)
      onOk(`${personName(row.user)} အတွက် ကြိုတင်ငွေ မှတ်တမ်းတင်ပြီးပါပြီ`)
      await onChanged()
    }
    setBusy(false)
  }

  async function doDeleteAdvance(a: AdvanceView) {
    if (busy || !editable) return
    const trimmed = advDeleteReason.trim()
    if (trimmed.length < 2) {
      onError('ဖျက်ရသည့် အကြောင်းရင်း (အနည်းဆုံး ၂ လုံး) ရေးပါ')
      return
    }
    setBusy(true)
    onError(null)
    const { error } = await supabase.rpc('delete_advance', {
      p_advance_id: a.id,
      p_reason: trimmed,
    })
    if (error) {
      onError(friendlyError(error))
    } else {
      onOk('ကြိုတင်ငွေ မှတ်တမ်း ဖျက်ပြီးပါပြီ')
    }
    setConfirmAdvanceId(null)
    setAdvDeleteReason('')
    await onChanged()
    setBusy(false)
  }

  async function pay() {
    if (busy || !editable || paid || isMonthLocked) return
    setBusy(true)
    onError(null)
    const { error } = await supabase.rpc('pay_month', {
      p_user: row.user.id,
      p_month: month,
    })
    setConfirmPay(false)
    setBusy(false)
    if (error) onError(readablePayError(error.message, month))
    else onPaid(personName(row.user))
  }

  const parsedBonusAmt = Number(bonusAmount) || 0
  const parsedAdvAmt = Number(advAmount) || 0
  const parsedAdvInst = advMode === 'monthly' ? Number(advInstallment) || 0 : 0

  return (
    <Card className="space-y-3.5">
      {/* Employee header */}
      <div className="flex flex-wrap items-center justify-between gap-2">
        <div className="flex flex-wrap items-center gap-2">
          <span className="font-semibold text-slate-900 dark:text-sky-50">
            {personName(row.user)}
          </span>
          <span className="rounded-full bg-slate-100/90 px-2.5 py-0.5 text-xs font-medium text-slate-600 dark:bg-slate-800/80 dark:text-sky-200/80">
            {row.roles.map((r) => ROLE_LABELS[r]).join(' · ')}
          </span>
          {isInactive && (
            <span className="inline-flex items-center gap-1 rounded-full bg-amber-100/90 px-2.5 py-0.5 text-xs font-medium text-amber-900 dark:bg-amber-950/60 dark:text-amber-200">
              <UserX className="h-3.5 w-3.5 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
              <span>ပိတ်ထား</span>
            </span>
          )}
        </div>
        {paid && (
          <span className="inline-flex items-center gap-1 rounded-full bg-emerald-100/90 px-3 py-1 text-xs font-semibold text-emerald-800 dark:bg-emerald-950/60 dark:text-emerald-200">
            <CheckCircle2 className="h-3.5 w-3.5 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
            <span>ပေးပြီး</span>
          </span>
        )}
      </div>

      {isSelf && (
        <div className="rounded-xl border border-amber-200/80 bg-amber-50/75 px-3 py-2 text-xs text-amber-900 dark:border-amber-500/30 dark:bg-amber-950/35 dark:text-amber-200">
          ကိုယ်တိုင်၏ လစာ/အပိုဆု/ကြိုတင်ငွေကို ပြင်ဆင်၍ မရပါ
        </div>
      )}

      {isInactive && (
        <div className="rounded-xl border border-slate-200/80 bg-slate-50/75 px-3 py-2 text-xs text-slate-600 dark:border-sky-300/15 dark:bg-slate-900/50 dark:text-sky-200/80">
          ပိတ်ထားသော ဝန်ထမ်းအကောင့် (မှတ်တမ်းကြည့်ရန်သာ)
        </div>
      )}

      {/* Salary setting with 2-step confirmation */}
      {editable && (
        <div className="space-y-2.5">
          <div className="flex items-end gap-2">
            <Field label="လစဉ် အခြေခံလစာ (ကျပ်)" className="flex-1">
              <MoneyInput
                value={salaryValue}
                onValueChange={(v) => {
                  setSalaryDraft(v)
                  setConfirmSalary(false)
                }}
                placeholder="0"
                className={inputCls}
              />
            </Field>
            <SecondaryButton
              size="sm"
              onClick={onRequestSaveSalary}
              disabled={busy || salaryDraft === null}
              className="min-h-[44px] shrink-0"
            >
              သိမ်းရန်
            </SecondaryButton>
          </div>
          {confirmSalary && (
            <div className="space-y-2.5 rounded-xl border border-sky-300/80 bg-sky-50/85 p-3 text-xs dark:border-sky-400/35 dark:bg-sky-950/40">
              <p className="font-semibold text-sky-900 dark:text-sky-100">
                အခြေခံလစာ ပြောင်းလဲရန် အတည်ပြုပါ ({personName(row.user)})
              </p>
              <div className="tabular-nums text-slate-700 dark:text-sky-100/90">
                {formatMMK(salarySetting)} → <strong>{formatMMK(nextSalaryAmount)}</strong>
              </div>
              {nextSalaryAmount === 0 && (
                <p className="flex items-start gap-1.5 rounded-lg bg-amber-100/90 px-2.5 py-2 font-medium text-amber-900 dark:bg-amber-950/60 dark:text-amber-200">
                  <AlertTriangle className="mt-1 h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                  <span>သတိပြုရန်: အခြေခံလစာကို 0 ကျပ် သတ်မှတ်နေပါသည်</span>
                </p>
              )}
              <div className="flex flex-wrap gap-2">
                <PrimaryButton
                  type="button"
                  size="sm"
                  disabled={busy}
                  onClick={() => void doSaveSalary()}
                  className="min-h-[44px] flex-1"
                >
                  {busy ? 'သိမ်းနေပါတယ်…' : 'သေချာပါတယ်, သိမ်းမည်'}
                </PrimaryButton>
                <SecondaryButton
                  type="button"
                  size="sm"
                  disabled={busy}
                  onClick={() => setConfirmSalary(false)}
                  className="min-h-[44px] flex-1"
                >
                  မလုပ်တော့ပါ
                </SecondaryButton>
              </div>
            </div>
          )}
        </div>
      )}

      {/* Summary (preview or stored run figures) */}
      <div className="grid grid-cols-2 gap-2.5 rounded-xl border border-slate-200/80 bg-white/65 p-3.5 text-sm dark:border-sky-300/15 dark:bg-slate-900/50">
        <div>
          <span className="text-xs text-slate-500 dark:text-sky-200/70">အခြေခံလစာ</span>
          <div className="mt-1 font-semibold tabular-nums text-slate-900 dark:text-sky-50">
            {formatMMK(row.base)}
          </div>
        </div>
        <div>
          <span className="text-xs text-slate-500 dark:text-sky-200/70">အပိုဆု</span>
          <div className="mt-1 font-semibold tabular-nums text-emerald-700 dark:text-emerald-300">
            + {formatMMK(row.bonusTotal)}
          </div>
        </div>
        <div>
          <span className="text-xs text-slate-500 dark:text-sky-200/70">ကြိုတင်ငွေ ဖြတ်မည်</span>
          <div className="mt-1 font-semibold tabular-nums text-red-600 dark:text-red-400">
            − {formatMMK(row.deduction)}
          </div>
        </div>
        <div>
          <span className="text-xs text-slate-500 dark:text-sky-200/70">ကြိုတင်ငွေ ကျန်ရှိ</span>
          <div className="mt-1 font-semibold tabular-nums text-slate-900 dark:text-sky-50">
            {formatMMK(row.outstanding)}
          </div>
        </div>
        {!paid && row.carryOverAmount > 0 && (
          <div className="col-span-2 flex items-start gap-2 rounded-xl border border-amber-300/75 bg-amber-50/85 px-3 py-2 text-xs text-amber-900 dark:border-amber-500/30 dark:bg-amber-950/40 dark:text-amber-200">
            <AlertTriangle className="mt-1 h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
            <span>
              ကြိုတင်ငွေ ဖြတ်မည့်ပမာဏ ({formatMMK(row.uncappedDeduction)}) သည် လစာ+အပိုဆု ထက် များနေသဖြင့် ဤလ{' '}
              <strong>{formatMMK(row.deduction)}</strong> သာ ဖြတ်ပြီး ကျန်{' '}
              <strong>{formatMMK(row.carryOverAmount)}</strong> ကို နောက်လ အလိုအလျောက် သယ်သွားပါမည်။
            </span>
          </div>
        )}
        <div className="col-span-2 flex items-center justify-between border-t border-slate-200/80 pt-2.5 dark:border-sky-300/15">
          <span className="font-semibold text-slate-800 dark:text-sky-100">
            {paid ? 'ပေးခဲ့သော စုစုပေါင်း' : 'ပေးရမည့် စုစုပေါင်း'}
          </span>
          <span className="text-base font-bold tabular-nums text-sky-800 dark:text-sky-200">
            {formatMMK(row.net)}
          </span>
        </div>
      </div>

      {/* Bonuses for this month */}
      <div className="space-y-2">
        <div className="flex items-center gap-1.5 text-sm font-semibold text-slate-800 dark:text-sky-100">
          <Gift className="h-4 w-4 text-emerald-600 dark:text-emerald-300" strokeWidth={ICON_STROKE} aria-hidden="true" />
          <span>အပိုဆုများ (ဒီလ)</span>
        </div>
        <ul className="divide-y divide-slate-200/70 overflow-hidden rounded-xl border border-slate-200/80 bg-white/55 dark:divide-sky-300/12 dark:border-sky-300/15 dark:bg-slate-900/40">
          {row.bonuses.map((b) => {
            const canDelete = editable && !paid && !isMonthLocked && isTodayYangon(b.created_at)
            return (
              <li key={b.id} className="space-y-2 px-3 py-2.5 text-sm">
                <div className="flex items-center justify-between gap-2">
                  <span className="tabular-nums text-slate-900 dark:text-sky-50">
                    <strong>{formatMMK(b.amount)}</strong>
                    {b.note ? (
                      <span className="text-slate-500 dark:text-sky-200/70"> · {b.note}</span>
                    ) : null}
                  </span>
                  {canDelete && confirmBonusId !== b.id && (
                    <button
                      type="button"
                      onClick={() => {
                        setConfirmBonusId(b.id)
                        setBonusDeleteReason('')
                      }}
                      className="inline-flex min-h-[44px] items-center gap-1 rounded-lg px-2 text-xs font-medium text-red-600 dark:text-red-400"
                    >
                      <Trash2 className="h-3.5 w-3.5 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                      <span>ဖျက်ရန်</span>
                    </button>
                  )}
                </div>
                {canDelete && confirmBonusId === b.id && (
                  <div className="space-y-2.5 rounded-xl border border-red-200/80 bg-red-50/80 p-3 text-xs dark:border-red-500/30 dark:bg-red-950/30">
                    <p className="font-semibold text-red-800 dark:text-red-200">
                      ဖျက်ရန် အတည်ပြုပါ: အပိုဆု {formatMMK(b.amount)}
                      {b.note ? ` (${b.note})` : ''}
                    </p>
                    <Field label="ဖျက်ရသည့် အကြောင်းရင်း (အနည်းဆုံး ၂ လုံး — မဖြစ်မနေ)">
                      <input
                        value={bonusDeleteReason}
                        onChange={(e) => setBonusDeleteReason(e.target.value)}
                        placeholder="ဥပမာ — ပမာဏ မှားထည့်မိ၍ ပြန်ဖျက်"
                        className={inputCls}
                      />
                    </Field>
                    <div className="flex flex-wrap gap-2">
                      <DangerButton
                        type="button"
                        size="sm"
                        disabled={busy || bonusDeleteReason.trim().length < 2}
                        onClick={() => void doDeleteBonus(b)}
                        className="min-h-[44px] flex-1"
                      >
                        {busy ? 'ဖျက်နေပါတယ်…' : 'သေချာပါတယ်, ဖျက်မည်'}
                      </DangerButton>
                      <SecondaryButton
                        type="button"
                        size="sm"
                        disabled={busy}
                        onClick={() => {
                          setConfirmBonusId(null)
                          setBonusDeleteReason('')
                        }}
                        className="min-h-[44px] flex-1"
                      >
                        မဖျက်တော့ပါ
                      </SecondaryButton>
                    </div>
                  </div>
                )}
              </li>
            )
          })}
          {row.bonuses.length === 0 && (
            <li className="p-3 text-sm text-slate-500 dark:text-sky-200/70">အပိုဆု မရှိသေးပါ</li>
          )}
        </ul>
        {editable && !paid && !isMonthLocked && (
          <form onSubmit={onRequestAddBonus} className="grid grid-cols-2 gap-2.5">
            <Field label="ပမာဏ (ကျပ်)">
              <MoneyInput
                value={bonusAmount}
                onValueChange={(v) => {
                  setBonusAmount(v)
                  resetBonusDraftConfirm()
                }}
                placeholder="0"
                required
                className={inputCls}
              />
            </Field>
            <Field label="မှတ်ချက်">
              <input
                value={bonusNote}
                onChange={(e) => {
                  setBonusNote(e.target.value)
                  resetBonusDraftConfirm()
                }}
                placeholder="ဥပမာ — အချိန်ပို အပိုဆု"
                className={inputCls}
              />
            </Field>
            {confirmBonusCreate ? (
              <div className="col-span-2 space-y-2.5 rounded-xl border border-sky-300/80 bg-sky-50/85 p-3 text-xs dark:border-sky-400/35 dark:bg-sky-950/40">
                <p className="font-semibold text-sky-900 dark:text-sky-100">
                  အပိုဆု ထည့်ရန် အတည်ပြုပါ ({personName(row.user)})
                </p>
                <div className="tabular-nums text-slate-700 dark:text-sky-100/90">
                  လ: <strong>{month}</strong> · ပမာဏ: <strong>+ {formatMMK(parsedBonusAmt)}</strong>
                  {bonusNote.trim() ? ` · ${bonusNote.trim()}` : ''}
                </div>
                <div className="flex flex-wrap gap-2">
                  <PrimaryButton
                    type="button"
                    size="sm"
                    disabled={busy}
                    onClick={() => void doAddBonus()}
                    className="min-h-[44px] flex-1"
                  >
                    {busy ? 'သိမ်းနေပါတယ်…' : 'သေချာပါတယ်, ထည့်မည်'}
                  </PrimaryButton>
                  <SecondaryButton
                    type="button"
                    size="sm"
                    disabled={busy}
                    onClick={() => setConfirmBonusCreate(false)}
                    className="min-h-[44px] flex-1"
                  >
                    မလုပ်တော့ပါ
                  </SecondaryButton>
                </div>
              </div>
            ) : (
              <SecondaryButton type="submit" disabled={busy} className="col-span-2">
                <Plus className="mr-1.5 h-4 w-4" strokeWidth={ICON_STROKE} aria-hidden="true" />
                အပိုဆု ထည့်ရန်
              </SecondaryButton>
            )}
          </form>
        )}
      </div>

      {/* Advances */}
      <div className="space-y-2">
        <div className="flex items-center gap-1.5 text-sm font-semibold text-slate-800 dark:text-sky-100">
          <Banknote className="h-4 w-4 text-amber-600 dark:text-amber-300" strokeWidth={ICON_STROKE} aria-hidden="true" />
          <span>ကြိုတင်ငွေများ</span>
        </div>
        <ul className="divide-y divide-slate-200/70 overflow-hidden rounded-xl border border-slate-200/80 bg-white/55 dark:divide-sky-300/12 dark:border-sky-300/15 dark:bg-slate-900/40">
          {row.advances.map((a) => {
            const rowLocked = lockedMonths.has(a.advance_date.slice(0, 7))
            const canDelete =
              editable && !a.hasAnyRepayment && !rowLocked && isTodayYangon(a.created_at)
            return (
              <li key={a.id} className="space-y-1.5 p-3 text-sm">
                <div className="flex items-center justify-between gap-2">
                  <span className="font-semibold tabular-nums text-slate-900 dark:text-sky-50">
                    {formatMMK(a.amount)}
                  </span>
                  <span className="text-xs text-slate-500 dark:text-sky-200/70">
                    {a.advance_date}
                  </span>
                </div>
                <div className="text-xs text-slate-600 dark:text-sky-200/80">
                  {a.installment > 0
                    ? `လစဉ် ${formatMMK(a.installment)} ဖြတ်မည်`
                    : 'တစ်ခါတည်း အပြည့် ဖြတ်မည်'}
                  {` · ပြန်ဆပ်ပြီး ${formatMMK(a.repaidTotal)} · ကျန် ${formatMMK(a.remainingNow)}`}
                  {a.note ? ` · ${a.note}` : ''}
                </div>
                {!paid && a.planAmount !== null && (
                  <div className="text-xs font-medium text-sky-700 dark:text-sky-300">
                    ဒီလ ဖြတ်မည်: {formatMMK(a.planAmount)}
                    {a.deferredAmount > 0
                      ? ` (နောက်လသို့ သယ်: ${formatMMK(a.deferredAmount)})`
                      : ''}
                  </div>
                )}
                {canDelete &&
                  (confirmAdvanceId === a.id ? (
                    <div className="mt-2 space-y-2.5 rounded-xl border border-red-200/80 bg-red-50/80 p-3 text-xs dark:border-red-500/30 dark:bg-red-950/30">
                      <p className="font-semibold text-red-800 dark:text-red-200">
                        ဖျက်ရန် အတည်ပြုပါ: ကြိုတင်ငွေ {formatMMK(a.amount)} ({a.advance_date})
                      </p>
                      <Field label="ဖျက်ရသည့် အကြောင်းရင်း (အနည်းဆုံး ၂ လုံး — မဖြစ်မနေ)">
                        <input
                          value={advDeleteReason}
                          onChange={(e) => setAdvDeleteReason(e.target.value)}
                          placeholder="ဥပမာ — ပမာဏ မှားထည့်မိ၍ ပြန်ဖျက်"
                          className={inputCls}
                        />
                      </Field>
                      <div className="flex flex-wrap gap-2">
                        <DangerButton
                          type="button"
                          size="sm"
                          disabled={busy || advDeleteReason.trim().length < 2}
                          onClick={() => void doDeleteAdvance(a)}
                          className="min-h-[44px] flex-1"
                        >
                          {busy ? 'ဖျက်နေပါတယ်…' : 'သေချာပါတယ်, ဖျက်မည်'}
                        </DangerButton>
                        <SecondaryButton
                          type="button"
                          size="sm"
                          disabled={busy}
                          onClick={() => {
                            setConfirmAdvanceId(null)
                            setAdvDeleteReason('')
                          }}
                          className="min-h-[44px] flex-1"
                        >
                          မဖျက်တော့ပါ
                        </SecondaryButton>
                      </div>
                    </div>
                  ) : (
                    <button
                      type="button"
                      onClick={() => {
                        setConfirmAdvanceId(a.id)
                        setAdvDeleteReason('')
                      }}
                      className="inline-flex min-h-[44px] items-center gap-1 rounded-lg px-2 text-xs font-medium text-red-600 dark:text-red-400"
                    >
                      <Trash2 className="h-3.5 w-3.5 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                      <span>ဖျက်ရန်</span>
                    </button>
                  ))}
              </li>
            )
          })}
          {row.advances.length === 0 && (
            <li className="p-3 text-sm text-slate-500 dark:text-sky-200/70">ကြိုတင်ငွေ မရှိသေးပါ</li>
          )}
        </ul>
        {editable && (
          <form onSubmit={onRequestAddAdvance} className="grid grid-cols-2 gap-2.5">
            <Field label="ရက်စွဲ">
              <input
                type="date"
                value={effectiveAdvDate}
                max={todayYmd}
                disabled={!isPrimaryOwner}
                onChange={(e) => {
                  setAdvDate(e.target.value)
                  resetAdvDraftConfirm()
                }}
                required
                className={inputCls}
              />
            </Field>
            <Field label="ပမာဏ (ကျပ်)">
              <MoneyInput
                value={advAmount}
                onValueChange={(v) => {
                  setAdvAmount(v)
                  resetAdvDraftConfirm()
                }}
                placeholder="0"
                required
                className={inputCls}
              />
            </Field>
            <Field label="ပြန်ဆပ်ပုံ">
              <select
                value={advMode}
                onChange={(e) => {
                  setAdvMode(e.target.value as 'once' | 'monthly')
                  resetAdvDraftConfirm()
                }}
                className={inputCls}
              >
                <option value="once">တစ်ခါတည်း အပြည့် ဖြတ်မည်</option>
                <option value="monthly">လစဉ် ခွဲဖြတ်မည်</option>
              </select>
            </Field>
            {advMode === 'monthly' ? (
              <Field label="လစဉ် ဖြတ်မည့် ပမာဏ (ကျပ်)">
                <MoneyInput
                  value={advInstallment}
                  onValueChange={(v) => {
                    setAdvInstallment(v)
                    resetAdvDraftConfirm()
                  }}
                  placeholder="0"
                  required
                  className={inputCls}
                />
              </Field>
            ) : (
              <Field label="မှတ်ချက်">
                <input
                  value={advNote}
                  onChange={(e) => {
                    setAdvNote(e.target.value)
                    resetAdvDraftConfirm()
                  }}
                  placeholder="ဥပမာ — မိသားစု အရေးပေါ်"
                  className={inputCls}
                />
              </Field>
            )}
            {advMode === 'monthly' && (
              <Field label="မှတ်ချက်" className="col-span-2">
                <input
                  value={advNote}
                  onChange={(e) => {
                    setAdvNote(e.target.value)
                    resetAdvDraftConfirm()
                  }}
                  placeholder="ဥပမာ — မိသားစု အရေးပေါ်"
                  className={inputCls}
                />
              </Field>
            )}

            {isAdvDateLocked && (
              <div className="col-span-2">
                <Banner tone="red">
                  {advMonthKey} လ ပိတ်ထားပြီးသားပါ — စာရင်း သွင်း၍ မရပါ
                </Banner>
              </div>
            )}

            {!isAdvDateLocked && isAdvBackdated && (
              <div className="col-span-2">
                <Banner tone="amber">
                  ယနေ့မဟုတ်သော ရက်စွဲ ({effectiveAdvDate}) ဖြင့် မှတ်တမ်းတင်နေပါသည် — သေချာစစ်ဆေးပါ
                </Banner>
              </div>
            )}

            {confirmAdvCreate ? (
              <div className="col-span-2 space-y-2.5 rounded-xl border border-amber-300/80 bg-amber-50/85 p-3 text-xs dark:border-amber-500/35 dark:bg-amber-950/35">
                <p className="flex items-center gap-1.5 font-semibold text-amber-900 dark:text-amber-200">
                  <AlertTriangle className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                  <span>ကြိုတင်ငွေ ထုတ်ပေးရန် အတည်ပြုပါ ({personName(row.user)})</span>
                </p>
                <div className="space-y-1 tabular-nums text-slate-700 dark:text-sky-100/90">
                  <div>
                    ရက်စွဲ: <strong>{effectiveAdvDate}</strong> · ပမာဏ:{' '}
                    <strong>{formatMMK(parsedAdvAmt)}</strong>
                  </div>
                  <div>
                    ပြန်ဆပ်ပုံ:{' '}
                    <strong>
                      {advMode === 'monthly'
                        ? `လစဉ် ${formatMMK(parsedAdvInst)} ဖြတ်မည်`
                        : 'တစ်ခါတည်း အပြည့် ဖြတ်မည်'}
                    </strong>
                    {advNote.trim() ? ` · ${advNote.trim()}` : ''}
                  </div>
                </div>
                <div className="flex flex-wrap gap-2">
                  <PrimaryButton
                    type="button"
                    size="sm"
                    disabled={busy}
                    onClick={() => void doAddAdvance()}
                    className="min-h-[44px] flex-1"
                  >
                    {busy ? 'သိမ်းနေပါတယ်…' : 'သေချာပါတယ်, မှတ်တမ်းတင်မည်'}
                  </PrimaryButton>
                  <SecondaryButton
                    type="button"
                    size="sm"
                    disabled={busy}
                    onClick={() => setConfirmAdvCreate(false)}
                    className="min-h-[44px] flex-1"
                  >
                    မလုပ်တော့ပါ
                  </SecondaryButton>
                </div>
              </div>
            ) : (
              <SecondaryButton
                type="submit"
                disabled={busy || isAdvDateLocked}
                className="col-span-2"
              >
                <Plus className="mr-1.5 h-4 w-4" strokeWidth={ICON_STROKE} aria-hidden="true" />
                ကြိုတင်ငွေ ထည့်ရန်
              </SecondaryButton>
            )}
          </form>
        )}
      </div>

      {/* Pay Month */}
      {editable && !paid && !isMonthLocked &&
        (confirmPay ? (
          <div className="space-y-2.5 rounded-xl border border-sky-400/80 bg-sky-50/85 p-3.5 text-sm dark:border-sky-400/35 dark:bg-sky-950/40">
            <p className="font-semibold text-sky-900 dark:text-sky-100">
              {personName(row.user)} ကို {formatMMK(row.net)} ပေးမှာ သေချာပါသလား? ပေးပြီးရင် ပြန်ပြင်လို့ မရပါ။
            </p>
            <div className="grid grid-cols-2 gap-1.5 text-xs tabular-nums text-slate-700 dark:text-sky-100/90">
              <div>
                အခြေခံလစာ: <strong>{formatMMK(row.base)}</strong>
              </div>
              <div>
                အပိုဆု: <strong>+ {formatMMK(row.bonusTotal)}</strong>
              </div>
              <div>
                ကြိုတင်ငွေ ဖြတ်မည်: <strong>− {formatMMK(row.deduction)}</strong>
              </div>
              <div>
                ပေးရမည့် စုစုပေါင်း: <strong>{formatMMK(row.net)}</strong>
              </div>
            </div>
            {row.carryOverAmount > 0 && (
              <p className="text-xs font-medium text-amber-800 dark:text-amber-200">
                မှတ်ချက်: မဖြတ်ရသေးသော ကြိုတင်ငွေ {formatMMK(row.carryOverAmount)} ကို နောက်လသို့ အလိုအလျောက် သယ်သွားပါမည်။
              </p>
            )}
            <div className="flex flex-wrap gap-2">
              <PrimaryButton onClick={() => void pay()} disabled={busy} className="flex-1">
                {busy ? 'သိမ်းနေပါတယ်…' : 'သေချာပါတယ်, ပေးမည်'}
              </PrimaryButton>
              <SecondaryButton
                onClick={() => setConfirmPay(false)}
                disabled={busy}
                className="flex-1"
              >
                မပေးတော့ပါ
              </SecondaryButton>
            </div>
          </div>
        ) : (
          <PrimaryButton
            onClick={() => setConfirmPay(true)}
            disabled={busy}
            className="w-full"
          >
            <HandCoins className="mr-1.5 h-4 w-4" strokeWidth={ICON_STROKE} aria-hidden="true" />
            လစာ ပေးရန် — {formatMMK(row.net)}
          </PrimaryButton>
        ))}
    </Card>
  )
}
