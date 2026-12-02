import { useCallback, useEffect, useMemo, useRef, useState, type FormEvent } from 'react'
import { Link } from 'react-router-dom'
import { useAuth } from '../context/AuthContext'
import { supabase } from '../lib/supabase'
import { friendlyError } from '../lib/friendlyError'
import { formatMoneyInput, parseMoneyDigits } from '../lib/moneyInput'
import { fetchAll } from '../lib/fetchAll'
import {
  shouldResetInitStockConfirm,
  shouldResetResolveCountConfirm,
} from '../lib/pack2Guards'
import {
  FLEET_EVENT_KIND_LABELS,
  bottleCountStatusLabel,
  canDeleteFleetEventKind,
  parseNonNegativeInt,
  previewOpeningFleet,
  summarizePausedHolding,
} from '../lib/bottleCount'
import { parseMonitorRows, summarizeMonitorCounts } from '../lib/agentMonitor'
import {
  fmtDateTime12,
  isTodayYangon,
  todayYangon,
  type BottleCount,
  type BottleCountStatus,
  type BottleStockSummary,
  type FleetEvent,
} from '../lib/types'
import {
  Banner,
  Card,
  CardTitle,
  DangerButton,
  EmptyState,
  Field,
  LoadingState,
  PageHeader,
  PrimaryButton,
  SecondaryButton,
  StatCard,
  btnSecondaryCls,
  cardCls,
  inputCls,
} from '../components/ui'

const fmtQty = (n: number) => `${n.toLocaleString('en-US')} ဗူး`
const fmtSignedQty = (n: number) => `${n > 0 ? '+' : ''}${n.toLocaleString('en-US')} ဗူး`

function statusChipCls(status: BottleCountStatus, diff: number): string {
  switch (status) {
    case 'matched':
      return 'bg-emerald-100 text-emerald-800 dark:bg-emerald-950/50 dark:text-emerald-200'
    case 'open':
      return diff < 0
        ? 'bg-red-100 text-red-700 dark:bg-red-950/50 dark:text-red-200'
        : 'bg-amber-100 text-amber-800 dark:bg-amber-950/50 dark:text-amber-200'
    case 'resolved_recount':
    case 'resolved_writeoff':
      return 'bg-brand-100 text-brand-800 dark:bg-brand-950/50 dark:text-brand-200'
    case 'superseded':
      return 'bg-stone-100 text-stone-600 dark:bg-neutral-800 dark:text-neutral-300'
  }
}

export default function InventoryPage() {
  const { isPrimaryOwner } = useAuth()
  const isOwner = isPrimaryOwner

  const [summary, setSummary] = useState<BottleStockSummary | null>(null)
  const [events, setEvents] = useState<FleetEvent[]>([])
  const [counts, setCounts] = useState<BottleCount[]>([])
  const [agentNames, setAgentNames] = useState<Map<string, string>>(new Map())
  const [monitorCounts, setMonitorCounts] = useState<{ red: number; yellow: number }>({
    red: 0,
    yellow: 0,
  })
  const [loading, setLoading] = useState(true)
  const [msg, setMsg] = useState<string | null>(null)
  const [okMsg, setOkMsg] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)

  // One-time bootstrap form (when !summary.initialized)
  const [initFilled, setInitFilled] = useState('')
  const [initEmpty, setInitEmpty] = useState('')
  const [initNote, setInitNote] = useState('')
  const [confirmInit, setConfirmInit] = useState(false)
  const initSnapRef = useRef({ filled: '', empty: '' })

  // Blind physical count modal state
  const [countModalOpen, setCountModalOpen] = useState(false)
  const [blindFilled, setBlindFilled] = useState('')
  const [blindEmpty, setBlindEmpty] = useState('')
  const [submittedCount, setSubmittedCount] = useState<BottleCount | null>(null)
  const [modalError, setModalError] = useState<string | null>(null)
  const [modalResolveOpen, setModalResolveOpen] = useState(false)
  const [modalReason, setModalReason] = useState('')

  // Inline resolution disclosure for an existing open count
  const [inlineResolveOpen, setInlineResolveOpen] = useState(false)
  const [inlineReason, setInlineReason] = useState('')

  // Shared two-step confirmation for BOTH resolve_bottle_count call sites
  // (inline card and blind-count modal).
  const [pendingResolve, setPendingResolve] = useState<{
    count: BottleCount
    reason: string
    mode: 'writeoff' | 'surplus'
    fromModal: boolean
  } | null>(null)

  // Owner fleet event form (purchase / factory_loss only)
  const [evKind, setEvKind] = useState<'purchase' | 'factory_loss'>('purchase')
  const [evQty, setEvQty] = useState('')
  const [evReason, setEvReason] = useState('')
  const [evDate, setEvDate] = useState(todayYangon())
  const [confirmDeleteId, setConfirmDeleteId] = useState<string | null>(null)

  const load = useCallback(async () => {
    setLoading(true)
    setMsg(null)
    try {
      const [sumRes, evRows, cntRows, agRes, monRes] = await Promise.all([
        supabase.rpc('bottle_stock_summary'),
        fetchAll<FleetEvent>((from, to) =>
          supabase
            .from('fleet_events')
            .select('*')
            .order('created_at', { ascending: false })
            .order('id', { ascending: false })
            .range(from, to),
        ),
        fetchAll<BottleCount>((from, to) =>
          supabase
            .from('bottle_counts')
            .select('*')
            .order('counted_at', { ascending: false })
            .order('id', { ascending: false })
            .range(from, to),
        ),
        supabase.from('agents').select('id, name'),
        supabase.rpc('agent_bottle_monitor'),
      ])
      if (sumRes.error) throw new Error(sumRes.error.message)
      const row = Array.isArray(sumRes.data)
        ? (sumRes.data[0] as BottleStockSummary | undefined)
        : (sumRes.data as BottleStockSummary | null)
      setSummary(row ?? null)
      setEvents(evRows)
      setCounts(cntRows)
      setAgentNames(
        new Map(
          ((agRes.data ?? []) as { id: string; name: string }[]).map((a) => [a.id, a.name]),
        ),
      )
      if (!monRes.error) {
        const mc = summarizeMonitorCounts(parseMonitorRows(monRes.data))
        setMonitorCounts({ red: mc.red, yellow: mc.yellow })
      }
    } catch (err) {
      setMsg(friendlyError(err))
    }
    setLoading(false)
  }, [])

  useEffect(() => {
    void load()
  }, [load])

  const today = todayYangon()
  const todayAgentLosses = useMemo(
    () => events.filter((e) => e.kind === 'agent_damage_loss' && e.event_date === today),
    [events, today],
  )
  const openCount = useMemo(
    () => counts.find((c) => c.status === 'open') ?? null,
    [counts],
  )
  const pausedSummary = useMemo(
    () => summarizePausedHolding(summary?.paused_holding ?? []),
    [summary],
  )
  const openingPreview = useMemo(
    () => previewOpeningFleet(initFilled, initEmpty, summary?.with_agents ?? 0),
    [initFilled, initEmpty, summary],
  )

  // Reset OA-11 confirmation panels whenever underlying form inputs change.
  useEffect(() => {
    if (
      confirmInit &&
      shouldResetInitStockConfirm(initSnapRef.current, { filled: initFilled, empty: initEmpty })
    ) {
      setConfirmInit(false)
    }
  }, [confirmInit, initFilled, initEmpty])

  useEffect(() => {
    if (!pendingResolve) return
    const currentReason = pendingResolve.fromModal ? modalReason : inlineReason
    const currentMode = pendingResolve.count.diff < 0 ? 'writeoff' : 'surplus'
    if (
      shouldResetResolveCountConfirm(
        { reason: pendingResolve.reason, mode: pendingResolve.mode },
        { reason: currentReason.trim(), mode: currentMode },
      )
    ) {
      setPendingResolve(null)
    }
  }, [pendingResolve, inlineReason, modalReason])

  function openBlindModal() {
    setBlindFilled('')
    setBlindEmpty('')
    setSubmittedCount(null)
    setModalError(null)
    setModalResolveOpen(false)
    setModalReason('')
    setPendingResolve(null)
    setCountModalOpen(true)
  }

  function closeBlindModal() {
    setCountModalOpen(false)
    setSubmittedCount(null)
    setModalError(null)
    setModalResolveOpen(false)
    setModalReason('')
    setPendingResolve(null)
  }

  function onInitialize(e: FormEvent) {
    e.preventDefault()
    if (busy) return
    const f = parseNonNegativeInt(initFilled)
    const em = parseNonNegativeInt(initEmpty)
    if (f === null || em === null) {
      setMsg('အပြည့် နှင့် ဗူးခွံ အရေအတွက် မှန်ကန်စွာ ထည့်ပါ')
      return
    }
    setMsg(null)
    setOkMsg(null)
    initSnapRef.current = { filled: initFilled, empty: initEmpty }
    setConfirmInit(true)
  }

  async function doInitialize() {
    if (busy) return
    const f = parseNonNegativeInt(initFilled)
    const em = parseNonNegativeInt(initEmpty)
    if (f === null || em === null) {
      setConfirmInit(false)
      setMsg('အပြည့် နှင့် ဗူးခွံ အရေအတွက် မှန်ကန်စွာ ထည့်ပါ')
      return
    }
    setBusy(true)
    setMsg(null)
    setOkMsg(null)
    const { error } = await supabase.rpc('initialize_bottle_stock', {
      p_filled: f,
      p_empty: em,
      p_note: initNote.trim() || null,
    })
    if (error) {
      setMsg(friendlyError(error))
      setConfirmInit(false)
      setBusy(false)
      return
    }
    setConfirmInit(false)
    setInitFilled('')
    setInitEmpty('')
    setInitNote('')
    setOkMsg('ဗူးစတော့ စတင်သတ်မှတ်ပြီးပါပြီ')
    await load()
    setBusy(false)
  }

  async function onSubmitBlindCount(e: FormEvent) {
    e.preventDefault()
    if (busy) return
    const f = parseNonNegativeInt(blindFilled)
    const em = parseNonNegativeInt(blindEmpty)
    if (f === null || em === null) {
      setModalError('အပြည့် နှင့် ဗူးခွံ အရေအတွက် နှစ်ခုလုံး ထည့်ပါ')
      return
    }
    setBusy(true)
    setModalError(null)
    const { data, error } = await supabase.rpc('record_bottle_count', {
      p_filled: f,
      p_empty: em,
    })
    if (error) {
      setModalError(friendlyError(error))
      setBusy(false)
      return
    }
    setSubmittedCount(data as BottleCount)
    await load()
    setBusy(false)
  }

  function requestResolveCount(
    count: BottleCount,
    reasonText: string,
    fromModal: boolean,
  ) {
    if (busy) return
    const trimmed = reasonText.trim()
    if (trimmed.length < 2) {
      const errTxt = 'အကြောင်းရင်း (အနည်းဆုံး ၂ လုံး) ရေးပါ'
      if (fromModal) setModalError(errTxt)
      else setMsg(errTxt)
      return
    }
    if (fromModal) setModalError(null)
    else setMsg(null)
    const mode: 'writeoff' | 'surplus' = count.diff < 0 ? 'writeoff' : 'surplus'
    setPendingResolve({ count, reason: trimmed, mode, fromModal })
  }

  async function doResolveCount() {
    if (busy || !pendingResolve) return
    const { count, reason, mode, fromModal } = pendingResolve
    setBusy(true)
    if (fromModal) setModalError(null)
    else setMsg(null)
    setOkMsg(null)
    const { error } = await supabase.rpc('resolve_bottle_count', {
      p_count_id: count.id,
      p_mode: mode,
      p_reason: reason,
    })
    if (error) {
      if (fromModal) setModalError(friendlyError(error))
      else setMsg(friendlyError(error))
      setPendingResolve(null)
      setBusy(false)
      return
    }
    setPendingResolve(null)
    setInlineResolveOpen(false)
    setInlineReason('')
    if (fromModal) closeBlindModal()
    setOkMsg(
      mode === 'writeoff'
        ? 'ကွာဟချက် လျော့ဗူးကို စာရင်းလျှော့ ဖြေရှင်းပြီးပါပြီ'
        : 'ကွာဟချက် ပိုဗူးကို စာရင်းညှိ ဖြေရှင်းပြီးပါပြီ',
    )
    await load()
    setBusy(false)
  }

  async function onAddFleetEvent(e: FormEvent) {
    e.preventDefault()
    if (busy) return
    const qty = parseNonNegativeInt(evQty)
    if (qty === null || qty <= 0) {
      setMsg('ဗူး အရေအတွက် ထည့်ပါ')
      return
    }
    const reason = evReason.trim()
    if (reason.length < 2) {
      setMsg('အကြောင်းရင်း (အနည်းဆုံး ၂ လုံး) ရေးပါ')
      return
    }
    setBusy(true)
    setMsg(null)
    setOkMsg(null)
    const signedQty = evKind === 'factory_loss' ? -qty : qty
    const { error } = await supabase.from('fleet_events').insert({
      kind: evKind,
      qty: signedQty,
      reason,
      event_date: evDate || todayYangon(),
    })
    if (error) {
      setMsg(friendlyError(error))
      setBusy(false)
      return
    }
    setEvQty('')
    setEvReason('')
    setEvDate(todayYangon())
    setOkMsg('စက်ရုံ ဗူးစာရင်း မှတ်တမ်းတင်ပြီးပါပြီ')
    await load()
    setBusy(false)
  }

  async function onDeleteFleetEvent(ev: FleetEvent) {
    if (busy) return
    setBusy(true)
    setMsg(null)
    setOkMsg(null)
    const { error } = await supabase.from('fleet_events').delete().eq('id', ev.id)
    if (error) {
      setMsg(friendlyError(error))
      setConfirmDeleteId(null)
      setBusy(false)
      return
    }
    setConfirmDeleteId(null)
    setOkMsg(
      ev.kind === 'count_writeoff' || ev.kind === 'count_surplus'
        ? 'မှတ်တမ်း ဖျက်ပြီးပါပြီ — သက်ဆိုင်ရာ ရေတွက်မှု ကွာဟချက် ပြန်ဖွင့်ပြီးပါပြီ'
        : 'မှတ်တမ်း ဖျက်ပြီးပါပြီ',
    )
    await load()
    setBusy(false)
  }

  function renderResolveConfirm(fromModal: boolean) {
    if (!pendingResolve || pendingResolve.fromModal !== fromModal) return null
    const { count, reason, mode } = pendingResolve
    return (
      <div className="space-y-2.5 rounded-xl border border-red-300 bg-red-50/80 p-3 text-xs dark:border-red-900 dark:bg-red-950/30">
        <p className="font-semibold text-red-800 dark:text-red-200">
          {mode === 'writeoff'
            ? `စာရင်းလျှော့ရန် အတည်ပြုပါ (${fmtSignedQty(count.diff)})`
            : `စာရင်းညှိရန် အတည်ပြုပါ (${fmtSignedQty(count.diff)})`}
        </p>
        <div className="space-y-0.5 text-stone-700 dark:text-neutral-200">
          <div>
            အမျိုးအစား:{' '}
            <strong>
              {mode === 'writeoff'
                ? 'ကွာဟချက် စာရင်းလျှော့ (writeoff)'
                : 'ကွာဟချက် အပိုစာရင်းညှိ (surplus)'}
            </strong>
          </div>
          <div>
            ကွာဟချက်: <strong className="tabular-nums">{fmtSignedQty(count.diff)}</strong>
          </div>
          <div>
            အကြောင်းရင်း: <strong>{reason}</strong>
          </div>
        </div>
        <p className="text-red-700 dark:text-red-300">
          ဤဖြေရှင်းမှုသည် ယနေ့အတွင်းသာ ပြန်ဖျက်နိုင်ပြီး နောက်နေ့တွင် အပြီးတိုင် သတ်မှတ်သွားပါမည်။
        </p>
        <div className="flex flex-wrap gap-2">
          <DangerButton
            size="sm"
            disabled={busy}
            onClick={() => void doResolveCount()}
            className="flex-1"
          >
            {busy ? 'သိမ်းနေပါတယ်…' : 'သေချာပါတယ်, အတည်ပြုမည်'}
          </DangerButton>
          <SecondaryButton
            size="sm"
            disabled={busy}
            onClick={() => setPendingResolve(null)}
            className="flex-1"
          >
            မလုပ်တော့ပါ
          </SecondaryButton>
        </div>
      </div>
    )
  }

  return (
    <div className="space-y-4 lg:space-y-6">
      <PageHeader
        title="ဗူးလက်ကျန်စာရင်း"
        subtitle="စက်ရုံပိုင် စုစုပေါင်း၊ ကိုယ်စားလှယ်များလက်ထဲ နှင့် စက်ရုံထဲ လက်ကျန် (အပြည့်/ဗူးခွံ)"
      />

      {msg && (
        <Banner tone="red">
          {msg}
        </Banner>
      )}
      {okMsg && (
        <Banner tone="brand">
          {okMsg}
        </Banner>
      )}

      {loading || !summary ? (
        <LoadingState />
      ) : !summary.initialized ? (
        /* One-time Day-1 bootstrap card ONLY — no negative numbers anywhere. */
        <Card>
          <CardTitle>ဗူးစတော့ စတင်သတ်မှတ်ရန် (တစ်ကြိမ်သာ)</CardTitle>
          <p className="mt-1.5 text-sm text-stone-600 dark:text-neutral-300">
            ယနေ့ ပို့ပြီး/ပြန်ရပြီး မှတ်တမ်းများ အကုန်သွင်းပြီးနောက် စက်ရုံထဲရှိ အပြည့်ဗူးနှင့် ဗူးခွံကို တစ်ကြိမ် ရေတွက်ထည့်ပါ။
          </p>

          <div className="mt-3 flex flex-wrap items-center justify-between gap-2 rounded-xl border border-stone-200/80 bg-stone-50/80 px-3.5 py-3 text-sm dark:border-neutral-800 dark:bg-neutral-900/60">
            <div>
              <span className="block text-xs text-stone-500 dark:text-neutral-400">
                ကိုယ်စားလှယ်များလက်ထဲ (စာရင်းအရ)
              </span>
              <span className="text-lg font-bold tabular-nums">{fmtQty(summary.with_agents)}</span>
            </div>
            <Link to="/agents" className={`${btnSecondaryCls} min-h-[40px] px-3 py-1.5 text-xs`}>
              ကိုယ်စားလှယ် စာရင်း စစ်ရန် →
            </Link>
          </div>

          {isOwner ? (
            <form onSubmit={onInitialize} className="mt-4 space-y-3">
              <div className="grid grid-cols-2 gap-2.5">
                <Field label="စက်ရုံထဲ အပြည့် (ဗူး)">
                  <input
                    value={formatMoneyInput(initFilled)}
                    onChange={(e) => setInitFilled(parseMoneyDigits(e.target.value))}
                    inputMode="numeric"
                    placeholder="0"
                    required
                    className={inputCls}
                  />
                </Field>
                <Field label="စက်ရုံထဲ ဗူးခွံ (ဗူး)">
                  <input
                    value={formatMoneyInput(initEmpty)}
                    onChange={(e) => setInitEmpty(parseMoneyDigits(e.target.value))}
                    inputMode="numeric"
                    placeholder="0"
                    required
                    className={inputCls}
                  />
                </Field>
              </div>
              <Field label="မှတ်ချက် (ရှိလျှင်)">
                <input
                  value={initNote}
                  onChange={(e) => setInitNote(e.target.value)}
                  placeholder="ဥပမာ — စတင်ရေတွက် စာရင်းဖွင့်"
                  className={inputCls}
                />
              </Field>
              <div className="rounded-xl border border-brand-200 bg-brand-50/60 px-3.5 py-3 text-sm dark:border-brand-900 dark:bg-brand-950/30">
                <span className="block text-xs text-stone-500 dark:text-neutral-400">
                  စက်ရုံပိုင် စုစုပေါင်း (အပြည့် + ဗူးခွံ + ကိုယ်စားလှယ်လက်ထဲ)
                </span>
                <span className="text-xl font-bold tabular-nums text-brand-800 dark:text-brand-200">
                  {openingPreview !== null ? fmtQty(openingPreview) : '—'}
                </span>
              </div>
              {confirmInit && openingPreview !== null ? (
                <div className="space-y-2.5 rounded-xl border border-red-300 bg-red-50/80 p-3.5 text-sm dark:border-red-900 dark:bg-red-950/30">
                  <p className="font-semibold text-red-800 dark:text-red-200">
                    ဗူးစတော့ စတင်သတ်မှတ်ရန် အတည်ပြုပါ
                  </p>
                  <div className="grid grid-cols-2 gap-1.5 text-xs tabular-nums text-stone-700 dark:text-neutral-200">
                    <div>
                      စက်ရုံထဲ အပြည့်: <strong>{fmtQty(parseNonNegativeInt(initFilled) ?? 0)}</strong>
                    </div>
                    <div>
                      စက်ရုံထဲ ဗူးခွံ: <strong>{fmtQty(parseNonNegativeInt(initEmpty) ?? 0)}</strong>
                    </div>
                    <div>
                      ကိုယ်စားလှယ်လက်ထဲ: <strong>{fmtQty(summary.with_agents)}</strong>
                    </div>
                    <div>
                      စက်ရုံပိုင် စုစုပေါင်း: <strong>{fmtQty(openingPreview)}</strong>
                    </div>
                  </div>
                  <p className="text-xs font-medium text-red-700 dark:text-red-300">
                    တစ်ကြိမ်သာ သတ်မှတ်နိုင်ပြီး ပြန်ဖျက်/ပြန်ပြင်၍ မရပါ။ ကိန်းဂဏန်းများ မှန်ကန်ကြောင်း သေချာစစ်ဆေးပြီးမှ အတည်ပြုပါ။
                  </p>
                  <div className="flex flex-wrap gap-2">
                    <DangerButton
                      type="button"
                      disabled={busy}
                      onClick={() => void doInitialize()}
                      className="flex-1"
                    >
                      {busy ? 'သိမ်းနေပါတယ်…' : 'သေချာပါတယ်, စတင်သတ်မှတ်မည်'}
                    </DangerButton>
                    <SecondaryButton
                      type="button"
                      disabled={busy}
                      onClick={() => setConfirmInit(false)}
                      className="flex-1"
                    >
                      မလုပ်တော့ပါ
                    </SecondaryButton>
                  </div>
                </div>
              ) : (
                <PrimaryButton type="submit" disabled={busy || openingPreview === null} className="w-full">
                  {busy ? 'သိမ်းနေပါတယ်…' : 'စတင်သတ်မှတ်မည်'}
                </PrimaryButton>
              )}
            </form>
          ) : (
            <p className="mt-4 rounded-xl border border-amber-200 bg-amber-50/70 px-3.5 py-3 text-sm text-amber-900 dark:border-amber-900 dark:bg-amber-950/30 dark:text-amber-200">
              ဗူးစတော့ စတင်သတ်မှတ်ချက်ကို ပိုင်ရှင်အကောင့်မှသာ ထည့်သွင်းနိုင်ပါသည်။
            </p>
          )}
        </Card>
      ) : (
        <>
          {/* Open discrepancy top alert */}
          {summary.open_discrepancy && openCount && (
            <Banner
              tone="red"
              action={
                <a
                  href="#discrepancy-resolution"
                  className={`${btnSecondaryCls} min-h-[38px] shrink-0 px-3 py-1.5 text-xs`}
                >
                  ဖြေရှင်းရန် ↓
                </a>
              }
            >
              နောက်ဆုံး ဗူးရေတွက်မှုတွင် ကွာဟချက် {fmtSignedQty(openCount.diff)} ရှိနေပါတယ် (စာရင်း{' '}
              {fmtQty(openCount.expected_at_factory)} · ရေတွက်{' '}
              {fmtQty(openCount.filled_count + openCount.empty_count)})
            </Banner>
          )}

          {/* Paused-agent warning strip */}
          {pausedSummary.agentCount > 0 && (
            <Banner tone="amber">
              <div>
                <p className="font-medium">
                  ရပ်ထားသော ကိုယ်စားလှယ် {pausedSummary.agentCount.toLocaleString('en-US')} ဦး{' '}
                  {fmtQty(pausedSummary.totalBottles)} ကိုင်ထားဆဲ (ကိုယ်စားလှယ်များလက်ထဲ စုစုပေါင်းထဲ ပါဝင်ပြီး)
                </p>
                <p className="mt-1 text-xs opacity-90">
                  {summary.paused_holding
                    .map((p) => `${p.name} (${fmtQty(p.held)})`)
                    .join(' · ')}
                </p>
              </div>
            </Banner>
          )}

          {/* Row 1: Three live KPI cards answering the Owner's 3 questions */}
          <div className="grid grid-cols-1 gap-2.5 sm:grid-cols-3 lg:gap-3">
            <StatCard
              label="စက်ရုံပိုင် စုစုပေါင်း"
              value={fmtQty(summary.fleet_total)}
              tone="brand"
            />
            <Link to="/agents" className="block transition active:scale-[0.99]">
              <StatCard
                label="ကိုယ်စားလှယ်များလက်ထဲ →"
                value={fmtQty(summary.with_agents)}
              />
            </Link>
            <StatCard
              label="စက်ရုံထဲ လက်ကျန်"
              value={fmtQty(summary.at_factory)}
              tone={summary.at_factory < 0 ? 'danger' : 'default'}
            />
          </div>

          {/* Compact Agent Monitor bridge row (pills shown only when red + yellow > 0) */}
          <Link
            to="/agent-monitor"
            className="flex flex-wrap items-center justify-between gap-2 rounded-2xl border border-stone-200/90 bg-white px-4 py-3 text-sm font-medium text-brand-700 shadow-sm transition hover:bg-stone-50 active:scale-[0.99] dark:border-neutral-800 dark:bg-neutral-900 dark:text-brand-300 dark:hover:bg-neutral-800/80"
          >
            <span>ကိုယ်စားလှယ် ဗူးစောင့်ကြည့်ရန် →</span>
            {monitorCounts.red + monitorCounts.yellow > 0 && (
              <span className="flex items-center gap-1.5 text-xs font-semibold tabular-nums">
                <span className="inline-flex items-center gap-1 rounded-full bg-red-100 px-2 py-0.5 text-red-800 dark:bg-red-950/60 dark:text-red-200">
                  <span className="h-2 w-2 rounded-full bg-red-500" />
                  {monitorCounts.red}
                </span>
                <span className="text-stone-400">·</span>
                <span className="inline-flex items-center gap-1 rounded-full bg-amber-100 px-2 py-0.5 text-amber-900 dark:bg-amber-950/60 dark:text-amber-200">
                  <span className="h-2 w-2 rounded-full bg-amber-500" />
                  {monitorCounts.yellow}
                </span>
              </span>
            )}
          </Link>

          {/* Row 2: Honest Filled/Empty snapshot card + blind count button */}
          <Card tone={summary.counts_stale ? 'amber' : 'default'}>
            <div className="flex flex-wrap items-start justify-between gap-2">
              <div>
                <CardTitle>စက်ရုံထဲ အပြည့် / ဗူးခွံ (နောက်ဆုံး ရေတွက်ချက်)</CardTitle>
                <p className="mt-0.5 text-xs text-stone-500 dark:text-neutral-400">
                  {summary.last_count_at
                    ? `နောက်ဆုံးရေတွက်ချိန်: ${fmtDateTime12(summary.last_count_at)}`
                    : 'မရေတွက်ရသေးပါ'}
                </p>
              </div>
              {summary.last_count_status && summary.last_count_diff !== null && (
                <span
                  className={`rounded-full px-2.5 py-0.5 text-xs font-medium ${statusChipCls(summary.last_count_status, summary.last_count_diff)}`}
                >
                  {bottleCountStatusLabel(summary.last_count_status, summary.last_count_diff)}
                </span>
              )}
            </div>

            {summary.counts_stale && (
              <p className="mt-2.5 rounded-xl bg-amber-100/80 px-3 py-2 text-xs font-medium text-amber-900 dark:bg-amber-950/50 dark:text-amber-200">
                ⚠️ နောက်ဆုံး ရေတွက်ထားသည်မှာ ၃ ရက်ကျော်ပြီ — ဗူး ပြန်ရေတွက်ပေးပါ
              </p>
            )}

            <div className="mt-3 grid grid-cols-2 gap-2.5">
              <div className="rounded-xl border border-stone-200/80 bg-stone-50/70 p-3 dark:border-neutral-800 dark:bg-neutral-900/60">
                <div className="text-xs text-stone-500 dark:text-neutral-400">အပြည့်</div>
                <div className="mt-0.5 text-xl font-bold tabular-nums">
                  {summary.last_count_filled !== null ? fmtQty(summary.last_count_filled) : '—'}
                </div>
              </div>
              <div className="rounded-xl border border-stone-200/80 bg-stone-50/70 p-3 dark:border-neutral-800 dark:bg-neutral-900/60">
                <div className="text-xs text-stone-500 dark:text-neutral-400">ဗူးခွံ</div>
                <div className="mt-0.5 text-xl font-bold tabular-nums">
                  {summary.last_count_empty !== null ? fmtQty(summary.last_count_empty) : '—'}
                </div>
              </div>
            </div>

            {summary.last_count_at && (
              <p className="mt-2.5 text-xs text-stone-600 dark:text-neutral-300">
                ရေတွက်ပြီးနောက်ပိုင်း: ပို့ −{summary.since_count_delivered.toLocaleString('en-US')} ဗူး · ပြန် +
                {summary.since_count_returned.toLocaleString('en-US')} ဗူး
              </p>
            )}

            <PrimaryButton onClick={openBlindModal} className="mt-3 w-full">
              ဗူးရေတွက်မည်
            </PrimaryButton>
          </Card>

          {/* Inline Open Discrepancy Resolution Card */}
          {openCount && (
            <div id="discrepancy-resolution">
              <Card tone="amber">
                <CardTitle>မဖြေရှင်းရသေးသော ကွာဟချက်</CardTitle>
                <div className="mt-2 grid grid-cols-3 gap-2 text-sm tabular-nums">
                  <div>
                    <span className="block text-xs text-stone-500 dark:text-neutral-400">စာရင်း</span>
                    <strong>{fmtQty(openCount.expected_at_factory)}</strong>
                  </div>
                  <div>
                    <span className="block text-xs text-stone-500 dark:text-neutral-400">ရေတွက်</span>
                    <strong>{fmtQty(openCount.filled_count + openCount.empty_count)}</strong>
                  </div>
                  <div>
                    <span className="block text-xs text-stone-500 dark:text-neutral-400">ကွာဟချက်</span>
                    <strong className={openCount.diff < 0 ? 'text-red-600 dark:text-red-400' : 'text-amber-700 dark:text-amber-300'}>
                      {fmtSignedQty(openCount.diff)}
                    </strong>
                  </div>
                </div>
                <p className="mt-2 text-xs text-stone-600 dark:text-neutral-300">
                  မှား/မေ့ကျန် မှတ်တမ်းများ အရင်ပြင်ပြီး ပြန်ရေတွက်ပါ — နောက်ဆုံး ကျန်ကွာဟချက် အပြည့်ကိုသာ စာရင်းလျှော့/ညှိပါ။
                </p>
                <div className="mt-3 flex flex-wrap gap-2">
                  <Link to="/entries" className={`${btnSecondaryCls} flex-1 text-center text-sm`}>
                    ယနေ့ မှတ်တမ်းများ စစ်မည်
                  </Link>
                  <PrimaryButton onClick={openBlindModal} className="flex-1">
                    ပြန်ရေတွက်မည်
                  </PrimaryButton>
                </div>

                {isOwner && (
                  <div className="mt-3 border-t border-amber-200/80 pt-3 dark:border-amber-900/60">
                    <button
                      type="button"
                      onClick={() => {
                        setInlineResolveOpen((v) => !v)
                        setPendingResolve((p) => (p && !p.fromModal ? null : p))
                      }}
                      className="text-xs font-medium text-amber-900 underline underline-offset-2 dark:text-amber-200"
                    >
                      {inlineResolveOpen
                        ? 'ပိုင်ရှင် စာရင်းဖြေရှင်းရန် ပိတ်မည်'
                        : openCount.diff < 0
                          ? `ပိုင်ရှင်သာ — လျော့ဗူး ${fmtSignedQty(openCount.diff)} စာရင်းလျှော့မည်`
                          : `ပိုင်ရှင်သာ — ပိုဗူး ${fmtSignedQty(openCount.diff)} စာရင်းညှိမည်`}
                    </button>
                    {inlineResolveOpen && (
                      <div className="mt-2.5 space-y-2.5">
                        <Field label="အကြောင်းရင်း (အနည်းဆုံး ၂ လုံး — မဖြစ်မနေ)">
                          <input
                            value={inlineReason}
                            onChange={(e) => setInlineReason(e.target.value)}
                            placeholder={
                              openCount.diff < 0
                                ? 'ဥပမာ — ဂိုဒေါင်စစ် ဗူးကွဲ/ပျောက် အတည်ပြု'
                                : 'ဥပမာ — စာရင်းမသွင်းမိသော ဗူးအပို အတည်ပြု'
                            }
                            className={inputCls}
                          />
                        </Field>
                        {pendingResolve && !pendingResolve.fromModal ? (
                          renderResolveConfirm(false)
                        ) : (
                          <DangerButton
                            disabled={busy}
                            onClick={() => requestResolveCount(openCount, inlineReason, false)}
                            className="w-full"
                          >
                            {openCount.diff < 0
                              ? `လျော့ဗူး ${fmtSignedQty(openCount.diff)} စာရင်းလျှော့မည်`
                              : `ပိုဗူး ${fmtSignedQty(openCount.diff)} စာရင်းညှိမည်`}
                          </DangerButton>
                        )}
                      </div>
                    )}
                  </div>
                )}
              </Card>
            </div>
          )}

          {/* Owner Fleet Event Form (purchase / factory_loss ONLY) */}
          {isOwner && (
            <Card>
              <CardTitle>စက်ရုံ ဗူးစာရင်း မှတ်တမ်းအသစ် (ဝယ်ယူ / စက်ရုံပျက်စီး)</CardTitle>
              <p className="mt-1 text-xs text-stone-500 dark:text-neutral-400">
                စက်ရုံအတွင်း ဝယ်ယူခြင်းနှင့် ပျက်စီး/ပျောက်ဆုံးမှုများအတွက်သာ — ကိုယ်စားလှယ် ဗူးပျက်စီးပါက ကိုယ်စားလှယ် စာမျက်နှာ → ပျက်စီးမှု မှတ်တမ်း မှ ထည့်ပါ။
              </p>

              {todayAgentLosses.length > 0 && (
                <div className="mt-2.5 rounded-xl border border-amber-200 bg-amber-50/70 p-3 text-xs dark:border-amber-900 dark:bg-amber-950/30">
                  <p className="font-semibold text-amber-900 dark:text-amber-200">
                    ယနေ့ ကိုယ်စားလှယ် ပျက်စီးမှုမှ အလိုအလျောက် လျှော့ပြီးသား (ထပ်မထည့်ပါနှင့်):
                  </p>
                  <ul className="mt-1 space-y-0.5 text-amber-900/90 dark:text-amber-100/90">
                    {todayAgentLosses.map((e) => (
                      <li key={e.id}>
                        {e.agent_id ? (agentNames.get(e.agent_id) ?? '—') : '—'} ·{' '}
                        {fmtSignedQty(e.qty)} · {e.reason}
                      </li>
                    ))}
                  </ul>
                </div>
              )}

              <form onSubmit={onAddFleetEvent} className="mt-3 space-y-2.5">
                <div className="grid grid-cols-2 gap-2.5">
                  <Field label="အမျိုးအစား">
                    <select
                      value={evKind}
                      onChange={(e) => setEvKind(e.target.value as 'purchase' | 'factory_loss')}
                      className={inputCls}
                    >
                      <option value="purchase">ဗူးအသစ် ဝယ်ယူ (+)</option>
                      <option value="factory_loss">စက်ရုံထဲ ပျက်စီး/ပျောက် (−)</option>
                    </select>
                  </Field>
                  <Field label="ဗူး အရေအတွက်">
                    <input
                      value={formatMoneyInput(evQty)}
                      onChange={(e) => setEvQty(parseMoneyDigits(e.target.value))}
                      inputMode="numeric"
                      required
                      className={inputCls}
                    />
                  </Field>
                </div>
                <div className="grid grid-cols-1 gap-2.5 sm:grid-cols-2">
                  <Field label="အကြောင်းရင်း (မဖြစ်မနေ)">
                    <input
                      value={evReason}
                      onChange={(e) => setEvReason(e.target.value)}
                      placeholder={
                        evKind === 'purchase'
                          ? 'ဥပမာ — စက်ရုံအသစ်ဝယ် ၁၀၀ ဗူး'
                          : 'ဥပမာ — ကားတင်ချိန် ပြုတ်ကျကွဲ'
                      }
                      required
                      className={inputCls}
                    />
                  </Field>
                  <Field label="ရက်စွဲ">
                    <input
                      type="date"
                      value={evDate}
                      max={todayYangon()}
                      onChange={(e) => setEvDate(e.target.value)}
                      className={inputCls}
                    />
                  </Field>
                </div>
                <PrimaryButton type="submit" disabled={busy} className="w-full">
                  {busy ? 'သိမ်းနေပါတယ်…' : 'မှတ်တမ်းတင်ရန်'}
                </PrimaryButton>
              </form>
            </Card>
          )}

          {/* History 1: Fleet Events */}
          <section className="space-y-2">
            <h2 className="px-0.5 text-base font-bold">စက်ရုံ ဗူးစာရင်း မှတ်တမ်းများ</h2>
            {events.length === 0 ? (
              <EmptyState text="မှတ်တမ်း မရှိသေးပါ" />
            ) : (
              <ul className={`${cardCls} divide-y divide-stone-100 overflow-hidden dark:divide-neutral-800/70`}>
                {events.slice(0, 100).map((ev) => {
                  const deletable =
                    isOwner && isTodayYangon(ev.created_at) && canDeleteFleetEventKind(ev.kind)
                  return (
                    <li key={ev.id} className="p-3.5 text-sm">
                      <div className="flex items-baseline justify-between gap-2">
                        <span className="font-medium">
                          {FLEET_EVENT_KIND_LABELS[ev.kind]}
                          {ev.agent_id ? ` — ${agentNames.get(ev.agent_id) ?? '—'}` : ''}
                        </span>
                        <span
                          className={`shrink-0 font-bold tabular-nums ${
                            ev.qty < 0
                              ? 'text-red-600 dark:text-red-400'
                              : 'text-emerald-700 dark:text-emerald-300'
                          }`}
                        >
                          {fmtSignedQty(ev.qty)}
                        </span>
                      </div>
                      <div className="mt-0.5 text-stone-600 dark:text-neutral-300">{ev.reason}</div>
                      <div className="mt-0.5 text-xs text-stone-500 dark:text-neutral-400">
                        {ev.event_date} · {fmtDateTime12(ev.created_at)}
                      </div>
                      {deletable &&
                        (confirmDeleteId === ev.id ? (
                          <div className="mt-2 rounded-xl border border-red-200 bg-red-50/70 p-2.5 dark:border-red-900 dark:bg-red-950/20">
                            {(ev.kind === 'count_writeoff' || ev.kind === 'count_surplus') && (
                              <p className="mb-2 text-xs text-red-700 dark:text-red-300">
                                ဤမှတ်တမ်းကို ဖျက်ပါက သက်ဆိုင်ရာ ဗူးရေတွက်မှု ကွာဟချက် ပြန်ဖွင့်ပါမည်။
                              </p>
                            )}
                            <div className="flex flex-wrap gap-2">
                              <DangerButton
                                size="sm"
                                disabled={busy}
                                onClick={() => void onDeleteFleetEvent(ev)}
                              >
                                သေချာပါတယ်, ဖျက်မည်
                              </DangerButton>
                              <SecondaryButton size="sm" onClick={() => setConfirmDeleteId(null)}>
                                မဖျက်တော့ပါ
                              </SecondaryButton>
                            </div>
                          </div>
                        ) : (
                          <button
                            type="button"
                            onClick={() => setConfirmDeleteId(ev.id)}
                            className="mt-1.5 inline-flex min-h-[36px] items-center text-xs font-medium text-red-600 dark:text-red-400"
                          >
                            ဖျက်ရန်
                          </button>
                        ))}
                    </li>
                  )
                })}
              </ul>
            )}
          </section>

          {/* History 2: Physical Counts */}
          <section className="space-y-2">
            <h2 className="px-0.5 text-base font-bold">ဗူးရေတွက်မှု မှတ်တမ်းများ</h2>
            {counts.length === 0 ? (
              <EmptyState text="ရေတွက်မှု မှတ်တမ်း မရှိသေးပါ" />
            ) : (
              <ul className={`${cardCls} divide-y divide-stone-100 overflow-hidden dark:divide-neutral-800/70`}>
                {counts.slice(0, 50).map((c) => (
                  <li key={c.id} className="p-3.5 text-sm">
                    <div className="flex flex-wrap items-center justify-between gap-2">
                      <span className="font-medium tabular-nums">
                        အပြည့် {c.filled_count.toLocaleString('en-US')} · ဗူးခွံ{' '}
                        {c.empty_count.toLocaleString('en-US')} (ပေါင်း{' '}
                        {(c.filled_count + c.empty_count).toLocaleString('en-US')} ဗူး)
                      </span>
                      <span
                        className={`rounded-full px-2.5 py-0.5 text-xs font-medium ${statusChipCls(c.status, c.diff)}`}
                      >
                        {bottleCountStatusLabel(c.status, c.diff)}
                      </span>
                    </div>
                    <div className="mt-0.5 text-xs tabular-nums text-stone-500 dark:text-neutral-400">
                      {fmtDateTime12(c.counted_at)} · စာရင်း {fmtQty(c.expected_at_factory)} · ကွာဟချက်{' '}
                      {fmtSignedQty(c.diff)}
                    </div>
                    {c.resolution_note && (
                      <div className="mt-1 text-xs text-stone-600 dark:text-neutral-300">
                        ဖြေရှင်းချက်: {c.resolution_note}
                      </div>
                    )}
                  </li>
                ))}
              </ul>
            )}
          </section>
        </>
      )}

      {/* Blind Physical Count Modal */}
      {countModalOpen && (
        <div
          className="fixed inset-0 z-50 flex items-end justify-center bg-black/50 p-3 sm:items-center"
          role="dialog"
          aria-modal="true"
          aria-label="ဗူးရေတွက်မည်"
        >
          <div className="w-full max-w-md rounded-2xl border border-stone-200 bg-white p-4 shadow-xl dark:border-neutral-800 dark:bg-neutral-900">
            <div className="flex items-center justify-between gap-2">
              <h2 className="text-base font-bold">စက်ရုံထဲ ဗူးရေတွက်မည်</h2>
              <button
                type="button"
                onClick={closeBlindModal}
                className="min-h-[36px] rounded-lg px-2.5 text-sm text-stone-500 hover:bg-stone-100 dark:hover:bg-neutral-800"
              >
                ပိတ်မည်
              </button>
            </div>

            {modalError && (
              <p className="mt-2 rounded-xl bg-red-50 px-3 py-2 text-sm text-red-700 dark:bg-red-950/40 dark:text-red-300" role="alert">
                {modalError}
              </p>
            )}

            {!submittedCount ? (
              <form onSubmit={onSubmitBlindCount} className="mt-3 space-y-3">
                <p className="text-xs text-stone-600 dark:text-neutral-300">
                  ယနေ့ ပို့ပြီး/ပြန်ရပြီး မှတ်တမ်းများ အကုန်သွင်းပြီးမှ ရေတွက်ပါ။ စာရင်းရှိ ဗူးအရေအတွက်ကို သိမ်းပြီးမှ နှိုင်းယှဉ်ပြပါမည်။
                </p>
                <div className="grid grid-cols-2 gap-2.5">
                  <Field label="အပြည့် (ဗူး)">
                    <input
                      value={formatMoneyInput(blindFilled)}
                      onChange={(e) => setBlindFilled(parseMoneyDigits(e.target.value))}
                      inputMode="numeric"
                      placeholder="0"
                      required
                      autoFocus
                      className={inputCls}
                    />
                  </Field>
                  <Field label="ဗူးခွံ (ဗူး)">
                    <input
                      value={formatMoneyInput(blindEmpty)}
                      onChange={(e) => setBlindEmpty(parseMoneyDigits(e.target.value))}
                      inputMode="numeric"
                      placeholder="0"
                      required
                      className={inputCls}
                    />
                  </Field>
                </div>
                {parseNonNegativeInt(blindFilled) !== null &&
                  parseNonNegativeInt(blindEmpty) !== null && (
                    <div className="rounded-xl bg-stone-50 px-3 py-2 text-sm tabular-nums dark:bg-neutral-800/70">
                      ရေတွက်စုစုပေါင်း:{' '}
                      <strong>
                        {fmtQty(
                          (parseNonNegativeInt(blindFilled) ?? 0) +
                            (parseNonNegativeInt(blindEmpty) ?? 0),
                        )}
                      </strong>
                    </div>
                  )}
                <PrimaryButton type="submit" disabled={busy} className="w-full">
                  {busy ? 'စစ်ဆေးနေပါတယ်…' : 'ရေတွက်ချက် သိမ်းပြီး စစ်မည်'}
                </PrimaryButton>
              </form>
            ) : (
              <div className="mt-3 space-y-3">
                {submittedCount.diff === 0 ? (
                  <Banner tone="brand">
                    ကိုက်ညီပါတယ် — စက်ရုံထဲ စုစုပေါင်း{' '}
                    {fmtQty(submittedCount.filled_count + submittedCount.empty_count)} (အပြည့်{' '}
                    {submittedCount.filled_count.toLocaleString('en-US')} · ဗူးခွံ{' '}
                    {submittedCount.empty_count.toLocaleString('en-US')})
                  </Banner>
                ) : (
                  <>
                    <Banner tone={submittedCount.diff < 0 ? 'red' : 'amber'}>
                      <div>
                        <p className="font-semibold">
                          {submittedCount.diff < 0
                            ? `ကွာဟချက် ${fmtSignedQty(submittedCount.diff)} လျော့နေပါတယ်`
                            : `ကွာဟချက် ${fmtSignedQty(submittedCount.diff)} ပိုနေပါတယ်`}
                        </p>
                        <p className="mt-1 text-xs tabular-nums">
                          စာရင်း: {fmtQty(submittedCount.expected_at_factory)} · ရေတွက်:{' '}
                          {fmtQty(submittedCount.filled_count + submittedCount.empty_count)}
                        </p>
                      </div>
                    </Banner>
                    <p className="text-xs text-stone-600 dark:text-neutral-300">
                      မှား/မေ့ကျန် မှတ်တမ်းများ အရင်ပြင်ပြီး ပြန်ရေတွက်ပါ — နောက်ဆုံး ကျန်ကွာဟချက် အပြည့်ကိုသာ စာရင်းလျှော့/ညှိပါ။
                    </p>
                    <div className="flex flex-wrap gap-2">
                      <Link
                        to="/entries"
                        onClick={closeBlindModal}
                        className={`${btnSecondaryCls} flex-1 text-center text-sm`}
                      >
                        ယနေ့ မှတ်တမ်းများ စစ်မည်
                      </Link>
                      <PrimaryButton
                        onClick={() => {
                          setSubmittedCount(null)
                          setBlindFilled('')
                          setBlindEmpty('')
                          setModalResolveOpen(false)
                          setModalReason('')
                          setPendingResolve(null)
                        }}
                        className="flex-1"
                      >
                        ပြန်ရေတွက်မည်
                      </PrimaryButton>
                    </div>

                    {isOwner && (
                      <div className="border-t border-stone-200 pt-3 dark:border-neutral-800">
                        <button
                          type="button"
                          onClick={() => {
                            setModalResolveOpen((v) => !v)
                            setPendingResolve((p) => (p && p.fromModal ? null : p))
                          }}
                          className="text-xs font-medium text-stone-700 underline underline-offset-2 dark:text-neutral-300"
                        >
                          {modalResolveOpen
                            ? 'ပိုင်ရှင် ဖြေရှင်းရန် ပိတ်မည်'
                            : submittedCount.diff < 0
                              ? `ပိုင်ရှင်သာ — လျော့ဗူး ${fmtSignedQty(submittedCount.diff)} စာရင်းလျှော့မည်`
                              : `ပိုင်ရှင်သာ — ပိုဗူး ${fmtSignedQty(submittedCount.diff)} စာရင်းညှိမည်`}
                        </button>
                        {modalResolveOpen && (
                          <div className="mt-2.5 space-y-2.5">
                            <Field label="အကြောင်းရင်း (အနည်းဆုံး ၂ လုံး — မဖြစ်မနေ)">
                              <input
                                value={modalReason}
                                onChange={(e) => setModalReason(e.target.value)}
                                placeholder="အကြောင်းရင်း ရေးပါ"
                                className={inputCls}
                              />
                            </Field>
                            {pendingResolve && pendingResolve.fromModal ? (
                              renderResolveConfirm(true)
                            ) : (
                              <DangerButton
                                disabled={busy}
                                onClick={() => requestResolveCount(submittedCount, modalReason, true)}
                                className="w-full"
                              >
                                {submittedCount.diff < 0
                                  ? `လျော့ဗူး ${fmtSignedQty(submittedCount.diff)} စာရင်းလျှော့မည်`
                                  : `ပိုဗူး ${fmtSignedQty(submittedCount.diff)} စာရင်းညှိမည်`}
                              </DangerButton>
                            )}
                          </div>
                        )}
                      </div>
                    )}
                  </>
                )}

                <SecondaryButton onClick={closeBlindModal} className="w-full">
                  ပိတ်မည်
                </SecondaryButton>
              </div>
            )}
          </div>
        </div>
      )}
    </div>
  )
}
