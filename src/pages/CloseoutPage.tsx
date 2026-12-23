import { useCallback, useEffect, useMemo, useRef, useState, type FormEvent } from 'react'
import { Link, useParams } from 'react-router-dom'
import { useAuth } from '../context/AuthContext'
import { supabase } from '../lib/supabase'
import { friendlyError } from '../lib/friendlyError'
import {
  computeSettlementPreview,
  evaluateCloseoutGate,
  shouldResetCloseoutConfirm,
} from '../lib/closeoutGuard'
import { formatTime12hYangon } from '../lib/entrySafety'
import { generateClientRequestId } from '../lib/offlineQueue'
import { PAYMENT_METHOD_LABELS } from '../lib/paymentsHelpers'
import {
  formatMMK,
  todayYangon,
  PRICE_DIFF_KIND_LABELS,
  type Agent,
  type AgentPayment,
  type AgentSettlement,
  type WriteOff,
} from '../lib/types'
import { SettlementSummary } from './AgentDetailPage'
import { MoneyInput } from '../components/MoneyInput'
import {
  Banner,
  Card,
  DangerButton,
  Field,
  LoadingState,
  PageHeader,
  PrimaryButton,
  SecondaryButton,
  btnSecondaryCls,
  cardCls,
  inputCls,
} from '../components/ui'

type StepState = 'done' | 'current' | 'todo' | 'locked'

/** Wizard progress header: numbered steps with the current one ringed,
 *  finished ones checked, and not-yet-open ones (3–4 before the debt is
 *  cleared) visibly dimmed/locked. Pure presentation of the step logic. */
function StepProgress({ steps }: { steps: { num: string; label: string; state: StepState }[] }) {
  const circleCls = (s: StepState) =>
    s === 'done'
      ? 'bg-brand-700 text-white'
      : s === 'current'
        ? 'bg-brand-50 text-brand-700 ring-2 ring-brand-600 dark:bg-brand-950/50 dark:text-brand-300'
        : s === 'locked'
          ? 'bg-stone-100 text-stone-400 dark:bg-neutral-800 dark:text-neutral-500'
          : 'bg-stone-100 text-stone-500 dark:bg-neutral-800 dark:text-neutral-400'
  const labelCls = (s: StepState) =>
    s === 'done' || s === 'current'
      ? 'font-semibold text-stone-800 dark:text-neutral-100'
      : s === 'locked'
        ? 'text-stone-400 dark:text-neutral-500'
        : 'text-stone-500 dark:text-neutral-400'
  return (
    <div className={`${cardCls} px-4 py-3.5`}>
      <ol className="flex items-start">
        {steps.map((s, i) => (
          <li key={s.num} className="flex flex-1 items-start last:flex-none">
            <div className="flex w-14 flex-col items-center">
              <span
                className={`flex h-9 w-9 items-center justify-center rounded-full text-sm font-bold ${circleCls(s.state)}`}
              >
                {s.state === 'done' ? '✓' : s.num}
              </span>
              <span className={`mt-1.5 text-center text-xs leading-tight ${labelCls(s.state)}`}>
                {s.label}
                {s.state === 'locked' ? ' 🔒' : ''}
              </span>
            </div>
            {i < steps.length - 1 && (
              <span
                className={`mx-1 mt-4 h-0.5 min-w-3 flex-1 rounded ${
                  s.state === 'done'
                    ? 'bg-brand-300 dark:bg-brand-700'
                    : 'bg-stone-200 dark:bg-neutral-800'
                }`}
              />
            )}
          </li>
        ))}
      </ol>
    </div>
  )
}

/** Section heading: numbered badge + the step's existing title text. */
function StepHeading({ num, title }: { num: string; title: string }) {
  return (
    <div className="flex items-center gap-2.5">
      <span className="flex h-7 w-7 shrink-0 items-center justify-center rounded-full bg-brand-700 text-sm font-bold text-white">
        {num}
      </span>
      <h2 className="text-base font-semibold">{title}</h2>
    </div>
  )
}

export default function CloseoutPage() {
  const { id } = useParams<{ id: string }>()
  const { profile, isPrimaryOwner } = useAuth()

  // Live Yangon date refreshed on visibilitychange (G16).
  const [todayYmd, setTodayYmd] = useState(() => todayYangon())
  const todayRef = useRef(todayYmd)
  todayRef.current = todayYmd

  const [agent, setAgent] = useState<Agent | null>(null)
  const [held, setHeld] = useState<number | null>(null)
  const [depBottles, setDepBottles] = useState<number | null>(null)
  const [depAmount, setDepAmount] = useState<number | null>(null)
  const [outstanding, setOutstanding] = useState<number | null>(null)
  const [payments, setPayments] = useState<AgentPayment[]>([])
  const [writeOffs, setWriteOffs] = useState<WriteOff[]>([])
  const [existing, setExisting] = useState<AgentSettlement | null>(null)
  const [loading, setLoading] = useState(true)
  const [loadError, setLoadError] = useState<string | null>(null)
  const [msg, setMsg] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  const [step2Busy, setStep2Busy] = useState<'payment' | 'writeoff' | null>(null)

  // Step inputs
  const [returned, setReturned] = useState('')
  const [price, setPrice] = useState('')
  const [note, setNote] = useState('')
  const [confirmCloseout, setConfirmCloseout] = useState(false)
  const [result, setResult] = useState<AgentSettlement | null>(null)
  const initialized = useRef(false)
  const confirmInputsRef = useRef({ returned: '', price: '' })
  const confirmCardRef = useRef<HTMLDivElement | null>(null)
  const reqIdRef = useRef(0)

  // Step 2 forms (G13: payment via create_standalone_payment + method + idempotency)
  const [payDate, setPayDate] = useState(() => todayYangon())
  const [payAmount, setPayAmount] = useState('')
  const [payMethod, setPayMethod] = useState('cash')
  const [payNote, setPayNote] = useState('')
  const [payClientReqId, setPayClientReqId] = useState(() => generateClientRequestId())
  const [confirmPay, setConfirmPay] = useState(false)

  const [woAmount, setWoAmount] = useState('')
  const [woNote, setWoNote] = useState('')
  const [confirmWo, setConfirmWo] = useState(false)

  // Refresh Yangon date on tab return (G16).
  useEffect(() => {
    const onVis = () => {
      if (document.visibilityState !== 'visible') return
      const next = todayYangon()
      if (next !== todayRef.current) {
        const prev = todayRef.current
        todayRef.current = next
        setTodayYmd(next)
        setPayDate((d) => (d === prev ? next : d))
      }
    }
    document.addEventListener('visibilitychange', onVis)
    return () => document.removeEventListener('visibilitychange', onVis)
  }, [])

  const load = useCallback(async () => {
    if (!id) return
    const reqId = ++reqIdRef.current
    setLoading(true)
    setLoadError(null)
    const [agRes, pmRes, woRes, stRes, outRes, statsRes] = await Promise.all([
      supabase.from('agents').select('*').eq('id', id).maybeSingle(),
      supabase
        .from('agent_payments')
        .select('id, payment_date, agent_id, amount, method, notes, created_at')
        .eq('agent_id', id)
        .order('created_at', { ascending: false })
        .limit(20),
      supabase
        .from('write_offs')
        .select('id, writeoff_date, agent_id, amount, note, created_at')
        .eq('agent_id', id)
        .order('created_at', { ascending: false })
        .limit(20),
      supabase.from('agent_settlements').select('*').eq('agent_id', id).maybeSingle(),
      supabase.rpc('agent_outstanding', { p_agent: id }),
      supabase.rpc('agent_detail_stats', { p_agent: id }),
    ])

    if (reqId !== reqIdRef.current) return

    const errors: string[] = []
    if (agRes.error) errors.push(friendlyError(agRes.error))
    if (pmRes.error) errors.push(friendlyError(pmRes.error))
    if (woRes.error) errors.push(friendlyError(woRes.error))
    if (stRes.error) errors.push(friendlyError(stRes.error))
    if (outRes.error) errors.push(friendlyError(outRes.error))
    if (statsRes.error || !statsRes.data) {
      errors.push(statsRes.error ? friendlyError(statsRes.error) : 'စာရင်းအချုပ် ဖတ်မရပါ')
    }

    const a = (agRes.data as Agent | null) ?? null
    setAgent(a)
    setPayments((pmRes.data ?? []) as AgentPayment[])
    setWriteOffs((woRes.data ?? []) as WriteOff[])
    setExisting((stRes.data as AgentSettlement | null) ?? null)

    if (outRes.error || typeof outRes.data !== 'number') {
      setOutstanding(null)
    } else {
      setOutstanding(outRes.data)
    }

    if (statsRes.error || !statsRes.data) {
      setHeld(null)
      setDepBottles(null)
      setDepAmount(null)
    } else {
      const sStats = statsRes.data as {
        held: number
        depBottles: number
        depAmount: number
      }
      setHeld(Number(sStats.held ?? 0))
      setDepBottles(Number(sStats.depBottles ?? 0))
      setDepAmount(Number(sStats.depAmount ?? 0))

      // G15: Prefill ONLY after a 100% error-free load so a failed first load
      // never latches returned='0' and misstates missing bottles on retry.
      if (errors.length === 0 && a && !initialized.current) {
        const effHeld = Math.max(Number(sStats.held ?? 0), 0)
        const depB = Number(sStats.depBottles ?? 0)
        setReturned(String(effHeld))
        setPrice(depB > 0 ? String(a.deposit_per_bottle || '') : '0')
        initialized.current = true
      }
    }

    if (errors.length > 0) {
      setLoadError(errors[0])
    }
    setLoading(false)
  }, [id])

  useEffect(() => {
    void load()
  }, [load])

  // Reset inline confirmation whenever returned-bottle count or price changes.
  useEffect(() => {
    if (
      confirmCloseout &&
      shouldResetCloseoutConfirm(confirmInputsRef.current, { returned, price })
    ) {
      setConfirmCloseout(false)
    }
  }, [confirmCloseout, returned, price])

  // Scroll closeout confirm card into view when opened (G16).
  useEffect(() => {
    if (confirmCloseout && confirmCardRef.current) {
      confirmCardRef.current.scrollIntoView({ behavior: 'smooth', block: 'nearest' })
    }
  }, [confirmCloseout])

  const loadFailed = loadError !== null || held === null || depBottles === null || depAmount === null || outstanding === null
  const effectiveHeld = Math.max(held ?? 0, 0)
  const returnedNum = Number(returned) || 0
  const returnedValid =
    !loadFailed &&
    returned !== '' &&
    Number.isInteger(returnedNum) &&
    returnedNum >= 0 &&
    returnedNum <= effectiveHeld
  const priceNum = Number(price) || 0
  const depBottlesSafe = depBottles ?? 0
  const depAmountSafe = depAmount ?? 0
  const outstandingSafe = outstanding ?? 0

  const preview = useMemo(
    () =>
      computeSettlementPreview(
        held ?? 0,
        returnedValid ? returnedNum : effectiveHeld,
        depBottlesSafe,
        depAmountSafe,
        priceNum,
        outstandingSafe,
      ),
    [held, returnedValid, returnedNum, effectiveHeld, depBottlesSafe, depAmountSafe, priceNum, outstandingSafe],
  )

  function onSubmitPayment(e: FormEvent) {
    e.preventDefault()
    setMsg(null)
    const amt = Number(payAmount) || 0
    if (amt <= 0) {
      setMsg('ပမာဏ မှန်ကန်စွာ ထည့်ပါ')
      return
    }
    setConfirmPay(true)
  }

  async function performAddPayment() {
    if (!id || step2Busy) return
    setMsg(null)
    setStep2Busy('payment')
    const { error } = await supabase.rpc('create_standalone_payment', {
      p_agent_id: id,
      p_amount: Number(payAmount) || 0,
      p_method: payMethod,
      p_received_by: profile?.id ?? null,
      p_notes: payNote.trim() || null,
      p_payment_date: isPrimaryOwner ? payDate : todayYmd,
      p_client_request_id: payClientReqId,
    })
    setStep2Busy(null)
    setConfirmPay(false)
    if (error) {
      setMsg(friendlyError(error))
      return
    }
    setPayAmount('')
    setPayNote('')
    setPayClientReqId(generateClientRequestId())
    await load()
  }

  function onSubmitWriteOff(e: FormEvent) {
    e.preventDefault()
    setMsg(null)
    const amt = Number(woAmount) || 0
    if (amt <= 0) {
      setMsg('ပမာဏ မှန်ကန်စွာ ထည့်ပါ')
      return
    }
    if (woNote.trim().length < 2) {
      setMsg('ကြွေးပယ်ဖျက် အကြောင်းရင်း (အနည်းဆုံး ၂ လုံး) ရေးပါ')
      return
    }
    setConfirmWo(true)
  }

  async function performAddWriteOff() {
    if (!id || step2Busy) return
    setMsg(null)
    setStep2Busy('writeoff')
    try {
      const reqId =
        typeof crypto !== 'undefined' && typeof crypto.randomUUID === 'function'
          ? crypto.randomUUID()
          : undefined
      const { error } = await supabase.rpc('create_write_off', {
        p_agent_id: id,
        p_amount: Number(woAmount) || 0,
        p_note: woNote.trim(),
        p_client_request_id: reqId ?? null,
      })
      setConfirmWo(false)
      if (error) {
        setMsg(friendlyError(error))
        return
      }
      setWoAmount('')
      setWoNote('')
      await load()
    } catch (err) {
      setMsg(friendlyError(err))
    } finally {
      setStep2Busy(null)
    }
  }

  async function onFinalize() {
    if (!id || busy || loadFailed) return
    setMsg(null)
    setBusy(true)
    const { data, error } = await supabase.rpc('finalize_closeout', {
      p_agent: id,
      p_returned: returnedNum,
      p_current_price: depBottlesSafe > 0 ? priceNum : 0,
      p_note: note.trim() || null,
    })
    setBusy(false)
    if (error) {
      setConfirmCloseout(false)
      setMsg(friendlyError(error))
      return
    }
    setConfirmCloseout(false)
    setResult(data as AgentSettlement)
    await load()
  }

  if (loading) return <LoadingState />
  if (!agent) {
    return (
      <div className="space-y-3">
        <p className="text-sm text-red-600" role="alert">
          {loadError ?? 'ကိုယ်စားလှယ် မတွေ့ပါ'}
        </p>
        {loadError && (
          <SecondaryButton size="sm" onClick={() => void load()}>
            ပြန်စမ်းပါ
          </SecondaryButton>
        )}
      </div>
    )
  }

  if (result || existing) {
    const s = result ?? existing
    return (
      <div className="space-y-4 lg:space-y-6">
        <PageHeader
          title={`စာရင်းပိတ်ခြင်း — ${agent.name}`}
          subtitle="ဗူးရေတွက်၊ ကြွေးရှင်းပြီး အပေါင် ပြန်အမ်း၍ စာရင်းပိတ်ရန်"
        />
        <Banner tone="brand">✅ စာရင်းပိတ်ပြီးပါပြီ</Banner>
        {s && <SettlementSummary s={s} />}
        <Link to="/agents" className={`${btnSecondaryCls} min-h-[44px]`}>
          ကိုယ်စားလှယ်များသို့ ပြန်သွားရန်
        </Link>
      </div>
    )
  }

  const step2Done = !loadFailed && outstandingSafe <= 0
  const priceReady = depBottlesSafe > 0 ? priceNum > 0 : priceNum >= 0
  const { missingOwnerBlocked, canFinalize } = evaluateCloseoutGate({
    returnedValid,
    step2Done,
    priceNum,
    missing: preview.missing,
    isPrimaryOwner,
    depBottles: depBottlesSafe,
    loadFailed,
  })

  const steps: { num: string; label: string; state: StepState }[] = [
    {
      num: '၁',
      label: 'ဗူးရေတွက်',
      state: returnedValid ? 'done' : 'current',
    },
    {
      num: '၂',
      label: 'ကြွေးရှင်း',
      state: step2Done ? 'done' : returnedValid ? 'current' : 'todo',
    },
    {
      num: '၃',
      label: 'အပေါင် ပြန်အမ်း',
      state: !step2Done ? 'locked' : priceReady ? 'done' : 'current',
    },
    {
      num: '၄',
      label: 'အတည်ပြု',
      state: !step2Done ? 'locked' : canFinalize ? 'current' : 'todo',
    },
  ]

  const previewRows: [string, string][] = loadFailed
    ? [['စာရင်းတွက်ချက်မှု', '—']]
    : [
        [
          'အပေါင်ဗူး စုစုပေါင်း',
          `${depBottlesSafe.toLocaleString('en-US')} ဗူး (ပျမ်းမျှ ${formatMMK(Math.round(preview.avg))}/ဗူး)`,
        ],
        ['ပျောက်ဗူး', `${preview.missing.toLocaleString('en-US')} ဗူး`],
        ['မူလတန်ဖိုးဖြင့် ပြန်အမ်း', formatMMK(Math.round(preview.origRet))],
        ['ယနေ့ဈေးဖြင့် ပြန်အမ်း', formatMMK(Math.round(preview.currRet))],
        ['အပေါင် ပြန်အမ်းငွေ (ပိုများရာ)', formatMMK(preview.refund)],
        ['ဈေးကွာ', `${formatMMK(preview.priceDiff)} (${PRICE_DIFF_KIND_LABELS[preview.kind]})`],
        ['ပျောက်ဗူး ကောက်ငွေ', formatMMK(preview.forfeiture)],
        ...(preview.creditRefund > 0
          ? [['ပိုပေးငွေ ပြန်အမ်း', formatMMK(preview.creditRefund)] as [string, string]]
          : []),
        ['အမှန် ပြန်အမ်းငွေ', formatMMK(preview.netRefund)],
        ['ကိုယ်စားလှယ် ပေးရန်ကျန်', formatMMK(preview.agentOwes)],
      ]

  return (
    <div className="space-y-4 lg:space-y-6">
      <div>
        <Link
          to={`/agents/${agent.id}`}
          className="inline-flex min-h-[44px] items-center text-sm font-medium text-brand-700 underline dark:text-brand-300"
        >
          ← {agent.name} အသေးစိတ်
        </Link>
        <div className="mt-1">
          <PageHeader
            title={
              <>
                စာရင်းပိတ်ခြင်း — {agent.name}
                {agent.code ? ` (${agent.code})` : ''}
              </>
            }
            subtitle="ဗူးရေတွက်၊ ကြွေးရှင်းပြီး အပေါင် ပြန်အမ်း၍ စာရင်းပိတ်ရန်"
          />
        </div>
      </div>

      {loadError && (
        <div
          role="alert"
          className="flex flex-wrap items-center justify-between gap-2 rounded-xl border border-red-200 bg-red-50 px-3.5 py-2.5 text-sm text-red-700 dark:border-red-900/60 dark:bg-red-950/40 dark:text-red-300"
        >
          <span>အချက်အလက်အချို့ ဖတ်လို့မရပါ — စာရင်းပိတ်ခွင့် ပိတ်ထားပါသည် ({loadError})</span>
          <SecondaryButton size="sm" onClick={() => void load()}>
            ပြန်စမ်းပါ
          </SecondaryButton>
        </div>
      )}

      {msg && (
        <p className="text-sm text-red-600" role="alert">
          {msg}
        </p>
      )}

      <StepProgress steps={steps} />

      <Card className="space-y-3">
        <StepHeading num="၁" title="အဆင့် ၁ — ဗူးရေတွက်" />
        <div className="rounded-xl bg-brand-50 px-3.5 py-2.5 text-sm dark:bg-brand-950/40">
          ကိုင်ထားဗူး:{' '}
          <span className="font-bold tabular-nums">
            {held === null ? '—' : `${effectiveHeld.toLocaleString('en-US')} ဗူး`}
          </span>
          {held !== null && held < 0 && (
            <div className="mt-1 text-xs text-stone-600 dark:text-neutral-300">
              စာရင်းလက်ကျန် {held.toLocaleString('en-US')} ဗူး → 0 ဗူး ဟု သတ်မှတ်သည်
            </div>
          )}
        </div>
        <Field label={`ပြန်အပ်ဗူး (၀ မှ ${effectiveHeld.toLocaleString('en-US')} အတွင်း)`}>
          <MoneyInput
            value={returned}
            onValueChange={setReturned}
            disabled={loadFailed}
            className={`${inputCls} disabled:cursor-not-allowed disabled:opacity-60`}
          />
        </Field>
        {!loadFailed && returned !== '' && !returnedValid && (
          <p className="text-sm text-red-600">ပြန်အပ်ဗူး အရေအတွက် မမှန်ပါ</p>
        )}
        <p className="text-sm text-stone-500 dark:text-neutral-400">
          ပျောက်ဗူး: {loadFailed ? '—' : `${preview.missing.toLocaleString('en-US')} ဗူး`}
        </p>
      </Card>

      <Card className="space-y-3">
        <StepHeading num="၂" title="အဆင့် ၂ — ကြွေးရှင်း" />
        <div className="rounded-xl bg-accent-50 px-3.5 py-2.5 text-sm dark:bg-amber-950/30">
          {outstanding === null ? (
            <>
              ရရန်ကျန်: <span className="font-bold tabular-nums">—</span>
            </>
          ) : outstanding < 0 ? (
            <>
              ပိုပေးထားငွေ:{' '}
              <span className="font-bold tabular-nums text-emerald-700 dark:text-emerald-400">
                {formatMMK(-outstanding)}
              </span>{' '}
              (စာရင်းပိတ်ချိန် ပြန်အမ်းငွေထဲ ပေါင်းပေးပါမည်)
            </>
          ) : (
            <>
              ရရန်ကျန်: <span className="font-bold tabular-nums">{formatMMK(outstanding)}</span>
            </>
          )}
        </div>
        {step2Done ? (
          <Banner tone="brand">✅ ကြွေးရှင်းပြီးပါပြီ — နောက်အဆင့်များ ဆက်လုပ်နိုင်ပါပြီ</Banner>
        ) : !loadFailed ? (
          <>
            <form onSubmit={onSubmitPayment} className="space-y-2.5">
              <div className="text-sm font-semibold">ငွေကောက် ထည့်ရန်</div>
              <div className="grid grid-cols-1 gap-2.5 sm:grid-cols-3">
                <Field label="ရက်စွဲ">
                  <input
                    type="date"
                    value={isPrimaryOwner ? payDate : todayYmd}
                    max={todayYmd}
                    disabled={!isPrimaryOwner}
                    onChange={(e) => {
                      setPayDate(e.target.value)
                      setConfirmPay(false)
                    }}
                    required
                    className={`${inputCls} disabled:cursor-not-allowed disabled:opacity-60`}
                  />
                </Field>
                <Field label="ပမာဏ (ကျပ်)">
                  <MoneyInput
                    value={payAmount}
                    onValueChange={(v) => {
                      setPayAmount(v)
                      setConfirmPay(false)
                      setPayClientReqId(generateClientRequestId())
                    }}
                    required
                    className={inputCls}
                  />
                </Field>
                <Field label="ငွေပေးချေနည်း">
                  <select
                    value={payMethod}
                    onChange={(e) => {
                      setPayMethod(e.target.value)
                      setConfirmPay(false)
                    }}
                    className={inputCls}
                  >
                    <option value="cash">ငွေသား</option>
                    <option value="kbzpay">KBZPay</option>
                    <option value="wavepay">WavePay</option>
                    <option value="bank">ဘဏ်</option>
                  </select>
                </Field>
              </div>
              <input
                value={payNote}
                onChange={(e) => setPayNote(e.target.value)}
                placeholder="မှတ်ချက် (ရှိလျှင်)"
                className={inputCls}
              />
              {confirmPay ? (
                <div className="space-y-2 rounded-xl border border-brand-600 p-3 dark:border-brand-800">
                  <div className="text-sm font-semibold">ငွေကောက် အတည်ပြုချက်</div>
                  <p className="text-sm">
                    {agent.name} ·{' '}
                    <span className="font-bold tabular-nums">{formatMMK(Number(payAmount) || 0)}</span> ·{' '}
                    {PAYMENT_METHOD_LABELS[payMethod] ?? payMethod}
                  </p>
                  <div className="flex flex-wrap gap-2">
                    <PrimaryButton
                      type="button"
                      disabled={step2Busy !== null}
                      onClick={() => void performAddPayment()}
                      className="min-h-[44px] flex-1"
                    >
                      {step2Busy === 'payment' ? 'သိမ်းနေပါတယ်…' : 'သေချာပါတယ်, သိမ်းမည်'}
                    </PrimaryButton>
                    <SecondaryButton
                      type="button"
                      disabled={step2Busy !== null}
                      onClick={() => setConfirmPay(false)}
                      className="min-h-[44px] flex-1"
                    >
                      မလုပ်တော့ပါ
                    </SecondaryButton>
                  </div>
                </div>
              ) : (
                <PrimaryButton type="submit" disabled={step2Busy !== null} className="min-h-[44px] w-full">
                  ငွေကောက် သိမ်းရန်
                </PrimaryButton>
              )}
            </form>

            <form onSubmit={onSubmitWriteOff} className="space-y-2.5">
              <div className="text-sm font-semibold">ကြွေးဖျက် ထည့်ရန် (Write-off)</div>
              <div className="grid grid-cols-1 gap-2.5 sm:grid-cols-2">
                <Field label="ပမာဏ (ကျပ်)">
                  <MoneyInput
                    value={woAmount}
                    onValueChange={(v) => {
                      setWoAmount(v)
                      setConfirmWo(false)
                    }}
                    required
                    className={inputCls}
                  />
                </Field>
                <Field label="အကြောင်းပြချက် (လိုအပ်)">
                  <input
                    value={woNote}
                    onChange={(e) => {
                      setWoNote(e.target.value)
                      setConfirmWo(false)
                    }}
                    required
                    className={inputCls}
                  />
                </Field>
              </div>
              {confirmWo ? (
                <div className="space-y-2 rounded-xl border border-red-300 bg-red-50/70 p-3 dark:border-red-800 dark:bg-red-950/30">
                  <div className="text-sm font-semibold text-red-700 dark:text-red-300">
                    ကြွေးဖျက် အတည်ပြုချက်
                  </div>
                  <p className="text-sm">
                    {agent.name} ၏ ကြွေးထဲမှ{' '}
                    <span className="font-bold tabular-nums">{formatMMK(Number(woAmount) || 0)}</span>{' '}
                    ပယ်ဖျက်မည် ({woNote.trim()})
                  </p>
                  <div className="flex flex-wrap gap-2">
                    <DangerButton
                      type="button"
                      disabled={step2Busy !== null}
                      onClick={() => void performAddWriteOff()}
                      className="min-h-[44px] flex-1"
                    >
                      {step2Busy === 'writeoff' ? 'သိမ်းနေပါတယ်…' : 'သေချာပါတယ်, ကြွေးဖျက်မည်'}
                    </DangerButton>
                    <SecondaryButton
                      type="button"
                      disabled={step2Busy !== null}
                      onClick={() => setConfirmWo(false)}
                      className="min-h-[44px] flex-1"
                    >
                      မလုပ်တော့ပါ
                    </SecondaryButton>
                  </div>
                </div>
              ) : (
                <SecondaryButton type="submit" disabled={step2Busy !== null} className="min-h-[44px] w-full">
                  ကြွေးဖျက် သိမ်းရန်
                </SecondaryButton>
              )}
            </form>

            {(payments.length > 0 || writeOffs.length > 0) && (
              <ul className="divide-y divide-stone-100 text-sm dark:divide-neutral-800">
                {payments.map((p) => {
                  const timeStr = formatTime12hYangon(p.created_at)
                  return (
                    <li key={p.id} className="flex items-baseline justify-between gap-2 py-2">
                      <span>
                        {p.payment_date}
                        {timeStr && <span className="ml-1 text-xs opacity-60">{timeStr}</span>} · ငွေကောက်
                        {p.notes ? ` · ${p.notes}` : ''}
                      </span>
                      <span className="font-medium tabular-nums">{formatMMK(p.amount)}</span>
                    </li>
                  )
                })}
                {writeOffs.map((w) => {
                  const timeStr = formatTime12hYangon(w.created_at)
                  return (
                    <li key={w.id} className="flex items-baseline justify-between gap-2 py-2">
                      <span>
                        {w.writeoff_date}
                        {timeStr && <span className="ml-1 text-xs opacity-60">{timeStr}</span>} · ကြွေးဖျက် ·{' '}
                        {w.note}
                      </span>
                      <span className="font-medium tabular-nums">{formatMMK(w.amount)}</span>
                    </li>
                  )
                })}
              </ul>
            )}
          </>
        ) : null}
      </Card>

      {/* Steps 3–4 stay visible from the start so the user can see the whole
          flow; they render locked (dimmed, disabled) until the debt in
          step 2 is cleared, then unlock live on the next load. */}
      <Card className={`space-y-3 ${step2Done ? '' : 'opacity-50'}`}>
        <StepHeading num="၃" title="အဆင့် ၃ — အပေါင် ပြန်အမ်း" />
        {!step2Done && (
          <p className="text-sm font-medium text-accent-700 dark:text-amber-500">
            🔒 ကြွေး အရင် ရှင်းပြီးမှ ဒီ အဆင့် ဖွင့်ပါမယ်
          </p>
        )}
        {!loadFailed && depBottlesSafe === 0 ? (
          <p className="rounded-xl bg-stone-50 px-3 py-2 text-sm text-stone-600 dark:bg-neutral-900 dark:text-neutral-300">
            အပေါင်ဗူး မရှိပါ — ဈေးနှုန်း 0 ကျပ်ဖြင့် ပိတ်နိုင်ပါသည်
          </p>
        ) : (
          <Field label="ယနေ့ အပေါင် ပေါက်ဈေး (၁ ဗူး)">
            <MoneyInput
              value={price}
              onValueChange={setPrice}
              disabled={!step2Done}
              className={`${inputCls} disabled:cursor-not-allowed disabled:opacity-60`}
            />
          </Field>
        )}
        <dl className="text-sm">
          {previewRows.map(([k, v]) => (
            <div
              key={k}
              className="flex items-baseline justify-between gap-3 border-b border-stone-100 py-1.5 last:border-0 dark:border-neutral-800/70"
            >
              <dt className="text-stone-500 dark:text-neutral-400">{k}</dt>
              <dd
                className={`tabular-nums ${
                  k === 'အမှန် ပြန်အမ်းငွေ' || k === 'ကိုယ်စားလှယ် ပေးရန်ကျန်'
                    ? 'font-bold'
                    : 'font-medium'
                }`}
              >
                {v}
              </dd>
            </div>
          ))}
        </dl>
      </Card>

      <Card className={`space-y-3 ${step2Done ? '' : 'opacity-50'}`}>
        <StepHeading num="၄" title="အဆင့် ၄ — အတည်ပြု" />
        {!step2Done && (
          <p className="text-sm font-medium text-accent-700 dark:text-amber-500">
            🔒 ကြွေး အရင် ရှင်းပြီးမှ ဒီ အဆင့် ဖွင့်ပါမယ်
          </p>
        )}
        {missingOwnerBlocked && (
          <p
            className="rounded-xl border border-amber-300 bg-amber-50 px-3 py-2 text-sm font-medium text-amber-900 dark:border-amber-800 dark:bg-amber-950/40 dark:text-amber-200"
            role="alert"
          >
            ပျောက်ဗူးရှိသော စာရင်းပိတ်ခြင်းကို ပိုင်ရှင်သာ လုပ်ဆောင်နိုင်ပါသည်
          </p>
        )}
        <input
          value={note}
          onChange={(e) => setNote(e.target.value)}
          placeholder="မှတ်ချက် (ရှိလျှင်)"
          disabled={!step2Done}
          className={`${inputCls} disabled:cursor-not-allowed disabled:opacity-60`}
        />
        {confirmCloseout && canFinalize ? (
          <div
            ref={confirmCardRef}
            className="space-y-2.5 rounded-xl border border-brand-600 p-3 dark:border-brand-800"
          >
            <div className="text-sm font-semibold">စာရင်းပိတ် အတည်ပြုချက်</div>
            <div className="rounded-lg bg-stone-50 px-3 py-2 text-sm font-bold dark:bg-neutral-900">
              ကိုယ်စားလှယ်: {agent.name}
              {agent.code ? ` (${agent.code})` : ''}
            </div>
            <dl className="space-y-1 text-sm">
              <div className="flex items-baseline justify-between gap-2">
                <dt className="text-stone-500 dark:text-neutral-400">ပြန်အပ်ဗူး</dt>
                <dd className="font-medium tabular-nums">{returnedNum.toLocaleString('en-US')} ဗူး</dd>
              </div>
              <div className="flex items-baseline justify-between gap-2">
                <dt className="text-stone-500 dark:text-neutral-400">ပျောက်ဗူး</dt>
                <dd className="font-medium tabular-nums">{preview.missing.toLocaleString('en-US')} ဗူး</dd>
              </div>
              {preview.refund > 0 && (
                <div className="flex items-baseline justify-between gap-2">
                  <dt className="text-stone-500 dark:text-neutral-400">အပေါင် ပြန်အမ်းငွေ</dt>
                  <dd className="font-medium tabular-nums">{formatMMK(preview.refund)}</dd>
                </div>
              )}
              {preview.creditRefund > 0 && (
                <div className="flex items-baseline justify-between gap-2">
                  <dt className="text-stone-500 dark:text-neutral-400">ပိုပေးငွေ ပြန်အမ်း</dt>
                  <dd className="font-medium tabular-nums">{formatMMK(preview.creditRefund)}</dd>
                </div>
              )}
              {preview.netRefund > 0 && (
                <div className="flex items-baseline justify-between gap-2">
                  <dt className="text-stone-500 dark:text-neutral-400">အမှန် ပြန်အမ်းငွေ</dt>
                  <dd className="font-bold tabular-nums">{formatMMK(preview.netRefund)}</dd>
                </div>
              )}
              {preview.agentOwes > 0 && (
                <div className="flex items-baseline justify-between gap-2">
                  <dt className="text-stone-500 dark:text-neutral-400">ကိုယ်စားလှယ် ပေးရန်ကျန်</dt>
                  <dd className="font-bold tabular-nums">{formatMMK(preview.agentOwes)}</dd>
                </div>
              )}
              {preview.netRefund === 0 && preview.agentOwes === 0 && (
                <div className="flex items-baseline justify-between gap-2">
                  <dt className="text-stone-500 dark:text-neutral-400">အမှန် ပြန်အမ်းငွေ</dt>
                  <dd className="font-bold tabular-nums">{formatMMK(0)}</dd>
                </div>
              )}
            </dl>
            <p className="text-xs font-medium text-red-600 dark:text-red-400">
              စာရင်းပိတ်ပြီးရင် ပြန်ပြင်လို့ မရပါ။
            </p>
            <div className="flex gap-2">
              <PrimaryButton
                onClick={onFinalize}
                disabled={!canFinalize || busy}
                className="min-h-[44px] flex-1"
              >
                {busy ? 'ပိတ်နေပါတယ်…' : 'သေချာပါတယ်, စာရင်းပိတ်မည်'}
              </PrimaryButton>
              <SecondaryButton
                onClick={() => setConfirmCloseout(false)}
                disabled={busy}
                className="min-h-[44px] flex-1"
              >
                မပိတ်တော့ပါ
              </SecondaryButton>
            </div>
          </div>
        ) : (
          <PrimaryButton
            onClick={() => {
              confirmInputsRef.current = { returned, price }
              setConfirmCloseout(true)
            }}
            disabled={!canFinalize || busy}
            className="min-h-[44px] w-full"
          >
            {busy ? 'ပိတ်နေပါတယ်…' : 'စာရင်းပိတ် အတည်ပြုရန်'}
          </PrimaryButton>
        )}
        <p className="text-xs text-stone-500 dark:text-neutral-400">
          အတည်ပြုလိုက်ရင် ကိုယ်စားလှယ်ကို ပိတ်ပြီး စာရင်းပိတ် မှတ်တမ်း သိမ်းပါမယ်။ ဈေးကွာ
          ရှိရင် (ဈေးကွာ ၀ ထက် များရင်) အသုံးစရိတ်ထဲမှာ «ဗူးအပေါင် ဈေးကွာ» မှတ်တမ်း
          အလိုအလျောက် ထည့်ပေးပါမယ်။
        </p>
      </Card>
    </div>
  )
}
