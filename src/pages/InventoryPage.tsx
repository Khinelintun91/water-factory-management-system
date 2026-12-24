import { useCallback, useEffect, useMemo, useRef, useState, type FormEvent } from 'react'
import { createPortal } from 'react-dom'
import { Link } from 'react-router-dom'
import {
  AlertTriangle,
  ArrowDown,
  CheckCircle2,
  ChevronRight,
  ClipboardCheck,
  Clock,
  Eye,
  Plus,
  RefreshCw,
  Store,
  Trash2,
  X,
} from 'lucide-react'
import { useAuth } from '../context/AuthContext'
import { supabase } from '../lib/supabase'
import { friendlyError } from '../lib/friendlyError'
import { fetchAll } from '../lib/fetchAll'
import { generateClientRequestId } from '../lib/offlineQueue'
import {
  shouldResetInitStockConfirm,
  shouldResetResolveCountConfirm,
} from '../lib/pack2Guards'
import {
  FLEET_EVENT_KIND_LABELS,
  bottleCountStatusLabel,
  canDeleteFleetEventKind,
  filterFleetEvents,
  isPreOpeningFleetEvent,
  parseNonNegativeInt,
  previewFleetEventImpact,
  previewOpeningFleet,
  summarizePausedHolding,
  type FleetEventFilter,
} from '../lib/bottleCount'
import {
  parseMonitorRows,
  summarizeMonitorCounts,
  summarizeSilenceAlerts,
} from '../lib/agentMonitor'
import {
  fmtDateTime12,
  isTodayYangon,
  todayYangon,
  type BottleCount,
  type BottleCountStatus,
  type BottleStockSummary,
  type FleetEvent,
} from '../lib/types'
import { ICON_STROKE, WaterBottle20LIcon } from '../components/icons'
import { MoneyInput } from '../components/MoneyInput'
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

const EVENTS_PAGE_SIZE = 100
const COUNTS_PAGE_SIZE = 50

const EVENT_FILTER_OPTIONS: { key: FleetEventFilter; label: string }[] = [
  { key: 'all', label: 'အားလုံး' },
  { key: 'purchase', label: 'ဝယ်ယူ' },
  { key: 'factory_loss', label: 'စက်ရုံပျက်စီး' },
  { key: 'agent_damage_loss', label: 'ကိုယ်စားလှယ်' },
  { key: 'count_adjust', label: 'ရေတွက်/စတင်' },
]

function statusChipCls(status: BottleCountStatus, diff: number): string {
  switch (status) {
    case 'matched':
      return 'bg-emerald-100 text-emerald-800 dark:bg-emerald-950/60 dark:text-emerald-200'
    case 'open':
      return diff < 0
        ? 'bg-red-100 text-red-700 dark:bg-red-950/60 dark:text-red-200'
        : 'bg-amber-100 text-amber-800 dark:bg-amber-950/60 dark:text-amber-200'
    case 'resolved_recount':
    case 'resolved_writeoff':
      return 'bg-sky-100 text-sky-800 dark:bg-sky-950/60 dark:text-sky-200'
    case 'superseded':
      return 'bg-slate-100 text-slate-600 dark:bg-slate-800/80 dark:text-sky-200/75'
  }
}

export default function InventoryPage() {
  const { isPrimaryOwner } = useAuth()
  const isOwner = isPrimaryOwner

  const [todayYmd, setTodayYmd] = useState<string>(() => todayYangon())
  const [summary, setSummary] = useState<BottleStockSummary | null>(null)
  const [events, setEvents] = useState<FleetEvent[]>([])
  const [counts, setCounts] = useState<BottleCount[]>([])
  const [agentNames, setAgentNames] = useState<Map<string, string>>(new Map())
  const [lockedMonths, setLockedMonths] = useState<Set<string>>(new Set())
  const [monitorCounts, setMonitorCounts] = useState<{
    red: number
    yellow: number
    urgentSilence: number
  }>({
    red: 0,
    yellow: 0,
    urgentSilence: 0,
  })
  const [loading, setLoading] = useState(true)
  const [loadError, setLoadError] = useState<string | null>(null)
  const [loadWarning, setLoadWarning] = useState<string | null>(null)
  const [msg, setMsg] = useState<string | null>(null)
  const [okMsg, setOkMsg] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)

  const loadSeqRef = useRef(0)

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

  // Owner fleet event form (purchase / factory_loss only) with idempotent
  // client_request_id + two-step impact confirmation.
  const [evKind, setEvKind] = useState<'purchase' | 'factory_loss'>('purchase')
  const [evQty, setEvQty] = useState('')
  const [evReason, setEvReason] = useState('')
  const [evDate, setEvDate] = useState<string>(() => todayYangon())
  const [evRequestId, setEvRequestId] = useState<string>(() => generateClientRequestId())
  const [confirmEvCreate, setConfirmEvCreate] = useState(false)

  // Owner same-day delete confirmation with mandatory reason (Q3 = Option A)
  const [confirmDeleteId, setConfirmDeleteId] = useState<string | null>(null)
  const [deleteReason, setDeleteReason] = useState('')

  // History filter + pagination
  const [eventFilter, setEventFilter] = useState<FleetEventFilter>('all')
  const [shownEvents, setShownEvents] = useState(EVENTS_PAGE_SIZE)
  const [shownCounts, setShownCounts] = useState(COUNTS_PAGE_SIZE)

  // Midnight Yangon calendar rollover on focus / visibility restore
  useEffect(() => {
    function checkRollover() {
      const next = todayYangon()
      setTodayYmd((prev) => {
        if (prev === next) return prev
        setEvDate((cur) => (cur === prev ? next : cur))
        return next
      })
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
    setLoadWarning(null)
    try {
      const [sumRes, evRows, cntRows, agRows, monRes, lockRes] = await Promise.all([
        supabase.rpc('bottle_stock_summary'),
        fetchAll<FleetEvent>((from, to) =>
          supabase
            .from('fleet_events')
            .select('*')
            .order('created_at', { ascending: false })
            .order('seq', { ascending: false })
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
        fetchAll<{ id: string; name: string }>((from, to) =>
          supabase.from('agents').select('id, name').order('id').range(from, to),
        ).catch((err) => ({ __error: err as Error })),
        supabase.rpc('agent_bottle_monitor'),
        supabase.from('month_locks').select('month'),
      ])
      if (seq !== loadSeqRef.current) return
      if (sumRes.error) throw new Error(sumRes.error.message)
      const row = Array.isArray(sumRes.data)
        ? (sumRes.data[0] as BottleStockSummary | undefined)
        : (sumRes.data as BottleStockSummary | null)
      if (!row) throw new Error('bottle_stock_summary returned empty')
      setSummary(row)
      setEvents(evRows)
      setCounts(cntRows)

      const warnings: string[] = []
      if (Array.isArray(agRows)) {
        setAgentNames(new Map(agRows.map((a) => [a.id, a.name])))
      } else {
        warnings.push('ကိုယ်စားလှယ် အမည်စာရင်း')
      }
      if (!monRes.error) {
        const parsedMon = parseMonitorRows(monRes.data)
        const mc = summarizeMonitorCounts(parsedMon)
        const sil = summarizeSilenceAlerts(parsedMon)
        setMonitorCounts({
          red: mc.red,
          yellow: mc.yellow,
          urgentSilence: sil.urgent.length,
        })
      } else {
        warnings.push('ကိုယ်စားလှယ် စောင့်ကြည့်မှု')
      }
      if (!lockRes.error) {
        const months = new Set(
          ((lockRes.data ?? []) as { month: string }[]).map((r) => r.month.slice(0, 7)),
        )
        setLockedMonths(months)
      } else {
        warnings.push('လပိတ်စာရင်း')
      }
      if (warnings.length > 0) {
        setLoadWarning(`တချို့ အချက်အလက်များ ဖတ်မရပါ (${warnings.join(' · ')}) — ပြန်စမ်းကြည့်ပါ`)
      }
    } catch (err) {
      if (seq !== loadSeqRef.current) return
      setLoadError(friendlyError(err))
    }
    if (seq === loadSeqRef.current) {
      setLoading(false)
    }
  }, [])

  useEffect(() => {
    void load()
  }, [load])

  const todayAgentLosses = useMemo(
    () => events.filter((e) => e.kind === 'agent_damage_loss' && e.event_date === todayYmd),
    [events, todayYmd],
  )
  const openingEvent = useMemo(
    () => events.find((e) => e.kind === 'opening') ?? null,
    [events],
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
  const filteredEvents = useMemo(
    () => filterFleetEvents(events, eventFilter),
    [events, eventFilter],
  )
  const visibleEvents = useMemo(
    () => filteredEvents.slice(0, shownEvents),
    [filteredEvents, shownEvents],
  )
  const visibleCounts = useMemo(
    () => counts.slice(0, shownCounts),
    [counts, shownCounts],
  )

  const currentMonthKey = todayYmd.slice(0, 7)
  const isCurrentMonthLocked = lockedMonths.has(currentMonthKey)
  const effectiveEvDate = evDate || todayYmd
  const evDateMonthKey = effectiveEvDate.slice(0, 7)
  const isEvDateMonthLocked = lockedMonths.has(evDateMonthKey)
  const isEvBackdated = Boolean(effectiveEvDate && effectiveEvDate < todayYmd)

  const parsedEvQty = parseNonNegativeInt(evQty)
  const evImpact = useMemo(() => {
    if (!summary || parsedEvQty === null || parsedEvQty <= 0) return null
    return previewFleetEventImpact(evKind, parsedEvQty, summary.fleet_total, summary.at_factory)
  }, [summary, evKind, parsedEvQty])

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

  // Reset fleet-event confirmation & idempotency key when inputs change.
  const resetEvDraftConfirm = useCallback(() => {
    setConfirmEvCreate(false)
    setEvRequestId(generateClientRequestId())
  }, [])

  // Portaled Blind Physical Count modal: Escape close + mobile body scroll lock.
  const closeBlindModal = useCallback(() => {
    if (busy) return
    setCountModalOpen(false)
    setSubmittedCount(null)
    setModalError(null)
    setModalResolveOpen(false)
    setModalReason('')
    setPendingResolve(null)
  }, [busy])

  useEffect(() => {
    if (!countModalOpen) return
    const prevOverflow = document.body.style.overflow
    document.body.style.overflow = 'hidden'
    function onKeyDown(e: KeyboardEvent) {
      if (e.key === 'Escape' && !busy) {
        closeBlindModal()
      }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => {
      document.body.style.overflow = prevOverflow
      window.removeEventListener('keydown', onKeyDown)
    }
  }, [countModalOpen, busy, closeBlindModal])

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
    if (isCurrentMonthLocked) {
      setModalError(`${currentMonthKey} လ ပိတ်ထားပြီးသားပါ — စာရင်း သွင်း/ပြင်/ဖျက် လို့ မရပါ`)
      return
    }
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
    if (fromModal) {
      setCountModalOpen(false)
      setSubmittedCount(null)
      setModalError(null)
      setModalResolveOpen(false)
      setModalReason('')
    }
    setOkMsg(
      mode === 'writeoff'
        ? 'ကွာဟချက် လျော့ဗူးကို စာရင်းလျှော့ ဖြေရှင်းပြီးပါပြီ'
        : 'ကွာဟချက် ပိုဗူးကို စာရင်းညှိ ဖြေရှင်းပြီးပါပြီ',
    )
    await load()
    setBusy(false)
  }

  function onRequestAddFleetEvent(e: FormEvent) {
    e.preventDefault()
    if (busy) return
    if (isEvDateMonthLocked) {
      setMsg(`${evDateMonthKey} လ ပိတ်ထားပြီးသားပါ — စာရင်း သွင်း/ပြင်/ဖျက် လို့ မရပါ`)
      return
    }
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
    setMsg(null)
    setOkMsg(null)
    setConfirmEvCreate(true)
  }

  async function doAddFleetEvent() {
    if (busy) return
    const qty = parseNonNegativeInt(evQty)
    const reason = evReason.trim()
    if (qty === null || qty <= 0 || reason.length < 2) {
      setConfirmEvCreate(false)
      return
    }
    setBusy(true)
    setMsg(null)
    setOkMsg(null)
    const { error } = await supabase.rpc('create_fleet_event', {
      p_kind: evKind,
      p_qty: qty,
      p_reason: reason,
      p_event_date: effectiveEvDate,
      p_client_request_id: evRequestId,
    })
    if (error) {
      setMsg(friendlyError(error))
      setConfirmEvCreate(false)
      setBusy(false)
      return
    }
    setConfirmEvCreate(false)
    setEvQty('')
    setEvReason('')
    setEvDate(todayYangon())
    setEvRequestId(generateClientRequestId())
    setOkMsg('စက်ရုံ ဗူးစာရင်း မှတ်တမ်းတင်ပြီးပါပြီ')
    await load()
    setBusy(false)
  }

  async function onDeleteFleetEvent(ev: FleetEvent) {
    if (busy) return
    const trimmed = deleteReason.trim()
    if (trimmed.length < 2) {
      setMsg('ဖျက်ရသည့် အကြောင်းရင်း (အနည်းဆုံး ၂ လုံး) ရေးပါ')
      return
    }
    setBusy(true)
    setMsg(null)
    setOkMsg(null)
    const { error } = await supabase.rpc('delete_fleet_event', {
      p_event_id: ev.id,
      p_reason: trimmed,
    })
    if (error) {
      setMsg(friendlyError(error))
      setConfirmDeleteId(null)
      setDeleteReason('')
      setBusy(false)
      return
    }
    setConfirmDeleteId(null)
    setDeleteReason('')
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
      <div className="space-y-2.5 rounded-xl border border-red-300/80 bg-red-50/85 p-3.5 text-xs dark:border-red-500/35 dark:bg-red-950/35">
        <p className="flex items-center gap-1.5 font-semibold text-red-800 dark:text-red-200">
          <AlertTriangle className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
          <span>
            {mode === 'writeoff'
              ? `စာရင်းလျှော့ရန် အတည်ပြုပါ (${fmtSignedQty(count.diff)})`
              : `စာရင်းညှိရန် အတည်ပြုပါ (${fmtSignedQty(count.diff)})`}
          </span>
        </p>
        <div className="space-y-1.5 text-slate-700 dark:text-sky-100/90">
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
            className="min-h-[44px] flex-1"
          >
            {busy ? 'သိမ်းနေပါတယ်…' : 'သေချာပါတယ်, အတည်ပြုမည်'}
          </DangerButton>
          <SecondaryButton
            size="sm"
            disabled={busy}
            onClick={() => setPendingResolve(null)}
            className="min-h-[44px] flex-1"
          >
            မလုပ်တော့ပါ
          </SecondaryButton>
        </div>
      </div>
    )
  }

  const blindModal =
    countModalOpen &&
    createPortal(
      <div
        className="fixed inset-0 z-50 flex items-end justify-center bg-slate-950/60 p-0 backdrop-blur-xs sm:items-center sm:p-4 print:hidden"
        role="dialog"
        aria-modal="true"
        aria-label="ဗူးရေတွက်မည်"
        onClick={(e) => {
          if (e.target === e.currentTarget && !busy) closeBlindModal()
        }}
      >
        <div className="notif-sheet-surface w-full max-w-md max-h-[88dvh] overflow-y-auto rounded-t-3xl border border-slate-200/90 bg-white/95 p-4 pb-[calc(1rem_+_env(safe-area-inset-bottom))] shadow-pop backdrop-blur-xl dark:border-sky-300/20 dark:bg-[#0b1c2e]/96 sm:rounded-2xl sm:p-5 sm:pb-5">
          <div className="mx-auto mb-3 h-1.5 w-11 rounded-full bg-slate-300/80 dark:bg-sky-300/25 sm:hidden" />
          <div className="flex items-center justify-between gap-2">
            <div className="flex items-center gap-2.5">
              <span className="flex h-9 w-9 shrink-0 items-center justify-center rounded-xl bg-sky-100/90 text-sky-700 dark:bg-sky-500/20 dark:text-sky-300">
                <ClipboardCheck className="h-5 w-5" strokeWidth={ICON_STROKE} aria-hidden="true" />
              </span>
              <h2 className="text-base font-bold text-slate-900 dark:text-sky-50">
                စက်ရုံထဲ ဗူးရေတွက်မည်
              </h2>
            </div>
            <button
              type="button"
              disabled={busy}
              onClick={closeBlindModal}
              aria-label="ပိတ်မည်"
              className="inline-flex h-11 w-11 shrink-0 items-center justify-center rounded-xl text-slate-500 transition hover:bg-slate-100/90 hover:text-slate-800 disabled:opacity-50 dark:text-sky-200/75 dark:hover:bg-sky-400/15 dark:hover:text-sky-50"
            >
              <X className="h-5 w-5" strokeWidth={ICON_STROKE} aria-hidden="true" />
            </button>
          </div>

          {modalError && (
            <div
              className="mt-3 flex items-start gap-2 rounded-xl border border-red-300/80 bg-red-50/90 px-3 py-2.5 text-sm text-red-700 dark:border-red-500/35 dark:bg-red-950/50 dark:text-red-200"
              role="alert"
            >
              <AlertTriangle className="mt-1 h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
              <span>{modalError}</span>
            </div>
          )}

          {!submittedCount ? (
            <form onSubmit={onSubmitBlindCount} className="mt-3 space-y-3">
              {isCurrentMonthLocked && (
                <Banner tone="red">
                  {currentMonthKey} လ ပိတ်ထားပြီးသားပါ — ဗူးရေတွက်မှု အသစ် သွင်း၍ မရပါ
                </Banner>
              )}
              <p className="text-xs text-slate-600 dark:text-sky-200/80">
                ယနေ့ ပို့ပြီး/ပြန်ရပြီး မှတ်တမ်းများ အကုန်သွင်းပြီးမှ ရေတွက်ပါ။ စာရင်းရှိ ဗူးအရေအတွက်ကို သိမ်းပြီးမှ နှိုင်းယှဉ်ပြပါမည်။
              </p>
              <div className="grid grid-cols-2 gap-2.5">
                <Field label="အပြည့် (ဗူး)">
                  <MoneyInput
                    value={blindFilled}
                    onValueChange={setBlindFilled}
                    placeholder="0"
                    required
                    autoFocus
                    className={inputCls}
                  />
                </Field>
                <Field label="ဗူးခွံ (ဗူး)">
                  <MoneyInput
                    value={blindEmpty}
                    onValueChange={setBlindEmpty}
                    placeholder="0"
                    required
                    className={inputCls}
                  />
                </Field>
              </div>
              {parseNonNegativeInt(blindFilled) !== null &&
                parseNonNegativeInt(blindEmpty) !== null && (
                  <div className="rounded-xl border border-sky-200/70 bg-sky-50/75 px-3.5 py-2.5 text-sm tabular-nums text-slate-800 dark:border-sky-400/20 dark:bg-sky-950/40 dark:text-sky-100">
                    ရေတွက်စုစုပေါင်း:{' '}
                    <strong>
                      {fmtQty(
                        (parseNonNegativeInt(blindFilled) ?? 0) +
                          (parseNonNegativeInt(blindEmpty) ?? 0),
                      )}
                    </strong>
                  </div>
                )}
              <PrimaryButton
                type="submit"
                disabled={busy || isCurrentMonthLocked}
                className="w-full"
              >
                {busy ? 'စစ်ဆေးနေပါတယ်…' : 'ရေတွက်ချက် သိမ်းပြီး စစ်မည်'}
              </PrimaryButton>
            </form>
          ) : (
            <div className="mt-3 space-y-3">
              {submittedCount.diff === 0 ? (
                <Banner tone="brand">
                  <span className="inline-flex items-center gap-1.5">
                    <CheckCircle2 className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                    <span>
                      ကိုက်ညီပါတယ် — စက်ရုံထဲ စုစုပေါင်း{' '}
                      {fmtQty(submittedCount.filled_count + submittedCount.empty_count)} (အပြည့်{' '}
                      {submittedCount.filled_count.toLocaleString('en-US')} · ဗူးခွံ{' '}
                      {submittedCount.empty_count.toLocaleString('en-US')})
                    </span>
                  </span>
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
                  <p className="text-xs text-slate-600 dark:text-sky-200/80">
                    မှား/မေ့ကျန် မှတ်တမ်းများ အရင်ပြင်ပြီး ပြန်ရေတွက်ပါ — နောက်ဆုံး ကျန်ကွာဟချက် အပြည့်ကိုသာ စာရင်းလျှော့/ညှိပါ။
                  </p>
                  <div className="flex flex-wrap gap-2">
                    <Link
                      to="/entries"
                      onClick={closeBlindModal}
                      className={`${btnSecondaryCls} min-h-[44px] flex-1 text-center text-sm`}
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
                    <div className="border-t border-slate-200/80 pt-3 dark:border-sky-300/15">
                      <button
                        type="button"
                        onClick={() => {
                          setModalResolveOpen((v) => !v)
                          setPendingResolve((p) => (p && p.fromModal ? null : p))
                        }}
                        className="inline-flex min-h-[44px] items-center text-xs font-medium text-slate-700 underline underline-offset-2 dark:text-sky-200"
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

              <SecondaryButton onClick={closeBlindModal} disabled={busy} className="w-full">
                ပိတ်မည်
              </SecondaryButton>
            </div>
          )}
        </div>
      </div>,
      document.body,
    )

  return (
    <div className="space-y-4 lg:space-y-6">
      <PageHeader
        title="ဗူးလက်ကျန်စာရင်း"
        subtitle="စက်ရုံပိုင် စုစုပေါင်း၊ ကိုယ်စားလှယ်များလက်ထဲ နှင့် စက်ရုံထဲ လက်ကျန် (အပြည့်/ဗူးခွံ)"
      />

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

      {loadWarning && !loadError && (
        <Banner
          tone="amber"
          action={
            <SecondaryButton
              size="sm"
              onClick={() => void load()}
              className="min-h-[44px] shrink-0"
            >
              ပြန်ဖတ်မည်
            </SecondaryButton>
          }
        >
          {loadWarning}
        </Banner>
      )}

      {msg && <Banner tone="red">{msg}</Banner>}
      {okMsg && <Banner tone="brand">{okMsg}</Banner>}

      {loading && !summary ? (
        <LoadingState />
      ) : !summary ? (
        <EmptyState text="ဗူးလက်ကျန် အချက်အလက် ဖတ်မရပါ — အပေါ်မှ ထပ်ကြိုးစားမည် ခလုတ်ကို နှိပ်ပါ" />
      ) : !summary.initialized ? (
        /* One-time Day-1 bootstrap card ONLY — no negative numbers anywhere. */
        <Card>
          <CardTitle>ဗူးစတော့ စတင်သတ်မှတ်ရန် (တစ်ကြိမ်သာ)</CardTitle>
          <p className="mt-1.5 text-sm text-slate-600 dark:text-sky-200/80">
            ယနေ့ ပို့ပြီး/ပြန်ရပြီး မှတ်တမ်းများ အကုန်သွင်းပြီးနောက် စက်ရုံထဲရှိ အပြည့်ဗူးနှင့် ဗူးခွံကို တစ်ကြိမ် ရေတွက်ထည့်ပါ။
          </p>

          <div className="mt-3 flex flex-wrap items-center justify-between gap-2 rounded-xl border border-slate-200/80 bg-white/65 px-3.5 py-3 text-sm dark:border-sky-300/15 dark:bg-slate-900/50">
            <div>
              <span className="block text-xs text-slate-500 dark:text-sky-200/70">
                ကိုယ်စားလှယ်များလက်ထဲ (စာရင်းအရ)
              </span>
              <span className="text-lg font-bold tabular-nums">{fmtQty(summary.with_agents)}</span>
            </div>
            <Link
              to="/agents"
              className={`${btnSecondaryCls} inline-flex min-h-[44px] items-center gap-1 px-3.5 py-2 text-xs`}
            >
              <span>ကိုယ်စားလှယ် စာရင်း စစ်ရန်</span>
              <ChevronRight className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
            </Link>
          </div>

          {isOwner ? (
            <form onSubmit={onInitialize} className="mt-4 space-y-3">
              <div className="grid grid-cols-2 gap-2.5">
                <Field label="စက်ရုံထဲ အပြည့် (ဗူး)">
                  <MoneyInput
                    value={initFilled}
                    onValueChange={setInitFilled}
                    placeholder="0"
                    required
                    className={inputCls}
                  />
                </Field>
                <Field label="စက်ရုံထဲ ဗူးခွံ (ဗူး)">
                  <MoneyInput
                    value={initEmpty}
                    onValueChange={setInitEmpty}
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
              <div className="rounded-xl border border-sky-200/80 bg-sky-50/75 px-3.5 py-3 text-sm dark:border-sky-400/25 dark:bg-sky-950/35">
                <span className="block text-xs text-slate-600 dark:text-sky-200/80">
                  စက်ရုံပိုင် စုစုပေါင်း (အပြည့် + ဗူးခွံ + ကိုယ်စားလှယ်လက်ထဲ)
                </span>
                <span className="text-xl font-bold tabular-nums text-sky-800 dark:text-sky-200">
                  {openingPreview !== null ? fmtQty(openingPreview) : '—'}
                </span>
              </div>
              {confirmInit && openingPreview !== null ? (
                <div className="space-y-2.5 rounded-xl border border-red-300/80 bg-red-50/85 p-3.5 text-sm dark:border-red-500/35 dark:bg-red-950/35">
                  <p className="flex items-center gap-1.5 font-semibold text-red-800 dark:text-red-200">
                    <AlertTriangle className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                    <span>ဗူးစတော့ စတင်သတ်မှတ်ရန် အတည်ပြုပါ</span>
                  </p>
                  <div className="grid grid-cols-2 gap-1.5 text-xs tabular-nums text-slate-700 dark:text-sky-100/90">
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
            <p className="mt-4 rounded-xl border border-amber-200/80 bg-amber-50/75 px-3.5 py-3 text-sm text-amber-900 dark:border-amber-500/30 dark:bg-amber-950/35 dark:text-amber-200">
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
                  className={`${btnSecondaryCls} inline-flex min-h-[44px] shrink-0 items-center gap-1 px-3.5 py-2 text-xs`}
                >
                  <span>ဖြေရှင်းရန်</span>
                  <ArrowDown className="h-3.5 w-3.5 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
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
              icon={<WaterBottle20LIcon className="h-4 w-4" strokeWidth={ICON_STROKE} />}
              iconCls="bg-sky-500/15 text-sky-700 dark:bg-sky-400/20 dark:text-sky-200"
            />
            <Link to="/agents" className="block transition active:scale-[0.99]">
              <StatCard
                label="ကိုယ်စားလှယ်များလက်ထဲ"
                value={fmtQty(summary.with_agents)}
                icon={<Store className="h-4 w-4" strokeWidth={ICON_STROKE} aria-hidden="true" />}
                iconCls="bg-indigo-500/15 text-indigo-700 dark:bg-indigo-400/20 dark:text-indigo-200"
              />
            </Link>
            <StatCard
              label="စက်ရုံထဲ လက်ကျန်"
              value={fmtQty(summary.at_factory)}
              tone={summary.at_factory < 0 ? 'danger' : 'default'}
              icon={
                summary.at_factory < 0 ? (
                  <AlertTriangle className="h-4 w-4" strokeWidth={ICON_STROKE} aria-hidden="true" />
                ) : (
                  <ClipboardCheck className="h-4 w-4" strokeWidth={ICON_STROKE} aria-hidden="true" />
                )
              }
              iconCls={
                summary.at_factory < 0
                  ? 'bg-red-500/15 text-red-700 dark:bg-red-500/25 dark:text-red-200'
                  : 'bg-emerald-500/15 text-emerald-700 dark:bg-emerald-400/20 dark:text-emerald-200'
              }
            />
          </div>

          {/* Compact Agent Monitor bridge row (pills shown when red, yellow, or urgentSilence > 0) */}
          <Link
            to="/agent-monitor"
            className="glass-surface flex min-h-[48px] flex-wrap items-center justify-between gap-2 rounded-2xl px-4 py-3 text-sm font-medium text-sky-700 transition hover:bg-white/85 active:scale-[0.99] dark:text-sky-300 dark:hover:bg-slate-800/75"
          >
            <span className="inline-flex items-center gap-2">
              <span className="flex h-8 w-8 shrink-0 items-center justify-center rounded-xl bg-sky-500/12 text-sky-700 dark:bg-sky-400/15 dark:text-sky-300">
                <Eye className="h-4 w-4" strokeWidth={ICON_STROKE} aria-hidden="true" />
              </span>
              <span>ကိုယ်စားလှယ် ဗူးစောင့်ကြည့်ရန်</span>
            </span>
            <span className="inline-flex flex-wrap items-center gap-2">
              {monitorCounts.red + monitorCounts.yellow + monitorCounts.urgentSilence > 0 && (
                <span className="flex flex-wrap items-center gap-1.5 text-xs font-semibold tabular-nums">
                  {monitorCounts.urgentSilence > 0 && (
                    <span className="inline-flex items-center gap-1 rounded-full border border-red-400/80 bg-red-100/90 px-2.5 py-0.5 text-red-900 dark:border-red-500/50 dark:bg-red-950/70 dark:text-red-200">
                      <AlertTriangle
                        className="h-3.5 w-3.5 shrink-0"
                        strokeWidth={ICON_STROKE}
                        aria-hidden="true"
                      />
                      <span>အရေးပေါ်တိတ်ဆိတ်</span>
                      <span>{monitorCounts.urgentSilence}</span>
                    </span>
                  )}
                  <span className="inline-flex items-center gap-1 rounded-full bg-red-100 px-2.5 py-0.5 text-red-800 dark:bg-red-950/60 dark:text-red-200">
                    <span className="h-2 w-2 rounded-full bg-red-500" />
                    {monitorCounts.red}
                  </span>
                  <span className="text-slate-400 dark:text-sky-300/50">·</span>
                  <span className="inline-flex items-center gap-1 rounded-full bg-amber-100 px-2.5 py-0.5 text-amber-900 dark:bg-amber-950/60 dark:text-amber-200">
                    <span className="h-2 w-2 rounded-full bg-amber-500" />
                    {monitorCounts.yellow}
                  </span>
                </span>
              )}
              <ChevronRight className="h-4 w-4 shrink-0 text-slate-400 dark:text-sky-300/60" strokeWidth={ICON_STROKE} aria-hidden="true" />
            </span>
          </Link>

          {/* Row 2: Honest Filled/Empty snapshot card + blind count button */}
          <Card tone={summary.counts_stale ? 'amber' : 'default'}>
            <div className="flex flex-wrap items-start justify-between gap-2">
              <div>
                <CardTitle>စက်ရုံထဲ အပြည့် / ဗူးခွံ (နောက်ဆုံး ရေတွက်ချက်)</CardTitle>
                <p className="mt-1 flex items-center gap-1.5 text-xs text-slate-500 dark:text-sky-200/70">
                  <Clock className="h-3.5 w-3.5 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                  <span>
                    {summary.last_count_at
                      ? `နောက်ဆုံးရေတွက်ချိန်: ${fmtDateTime12(summary.last_count_at)}`
                      : 'မရေတွက်ရသေးပါ'}
                  </span>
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
              <div className="mt-2.5 flex items-start gap-2 rounded-xl border border-amber-300/70 bg-amber-100/80 px-3 py-2 text-xs font-medium text-amber-900 dark:border-amber-500/30 dark:bg-amber-950/50 dark:text-amber-200">
                <AlertTriangle className="mt-1 h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                <span>နောက်ဆုံး ရေတွက်ထားသည်မှာ ၃ ရက်ကျော်ပြီ — ဗူး ပြန်ရေတွက်ပေးပါ</span>
              </div>
            )}

            <div className="mt-3 grid grid-cols-2 gap-2.5">
              <div className="rounded-xl border border-slate-200/80 bg-white/65 p-3 dark:border-sky-300/15 dark:bg-slate-900/50">
                <div className="text-xs text-slate-500 dark:text-sky-200/70">အပြည့်</div>
                <div className="mt-1 text-xl font-bold tabular-nums">
                  {summary.last_count_filled !== null ? fmtQty(summary.last_count_filled) : '—'}
                </div>
              </div>
              <div className="rounded-xl border border-slate-200/80 bg-white/65 p-3 dark:border-sky-300/15 dark:bg-slate-900/50">
                <div className="text-xs text-slate-500 dark:text-sky-200/70">ဗူးခွံ</div>
                <div className="mt-1 text-xl font-bold tabular-nums">
                  {summary.last_count_empty !== null ? fmtQty(summary.last_count_empty) : '—'}
                </div>
              </div>
            </div>

            {summary.last_count_at && (
              <p className="mt-2.5 text-xs text-slate-600 dark:text-sky-200/80">
                ရေတွက်ပြီးနောက်ပိုင်း: ပို့ −{summary.since_count_delivered.toLocaleString('en-US')} ဗူး · ပြန် +
                {summary.since_count_returned.toLocaleString('en-US')} ဗူး
              </p>
            )}

            <PrimaryButton onClick={openBlindModal} className="mt-3 w-full">
              <ClipboardCheck className="mr-1.5 h-4 w-4" strokeWidth={ICON_STROKE} aria-hidden="true" />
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
                    <span className="block text-xs text-slate-500 dark:text-sky-200/70">စာရင်း</span>
                    <strong>{fmtQty(openCount.expected_at_factory)}</strong>
                  </div>
                  <div>
                    <span className="block text-xs text-slate-500 dark:text-sky-200/70">ရေတွက်</span>
                    <strong>{fmtQty(openCount.filled_count + openCount.empty_count)}</strong>
                  </div>
                  <div>
                    <span className="block text-xs text-slate-500 dark:text-sky-200/70">ကွာဟချက်</span>
                    <strong className={openCount.diff < 0 ? 'text-red-600 dark:text-red-400' : 'text-amber-700 dark:text-amber-300'}>
                      {fmtSignedQty(openCount.diff)}
                    </strong>
                  </div>
                </div>
                <p className="mt-2 text-xs text-slate-600 dark:text-sky-200/80">
                  မှား/မေ့ကျန် မှတ်တမ်းများ အရင်ပြင်ပြီး ပြန်ရေတွက်ပါ — နောက်ဆုံး ကျန်ကွာဟချက် အပြည့်ကိုသာ စာရင်းလျှော့/ညှိပါ။
                </p>
                <div className="mt-3 flex flex-wrap gap-2">
                  <Link
                    to="/entries"
                    className={`${btnSecondaryCls} min-h-[44px] flex-1 text-center text-sm`}
                  >
                    ယနေ့ မှတ်တမ်းများ စစ်မည်
                  </Link>
                  <PrimaryButton onClick={openBlindModal} className="flex-1">
                    ပြန်ရေတွက်မည်
                  </PrimaryButton>
                </div>

                {isOwner && (
                  <div className="mt-3 border-t border-amber-200/80 pt-3 dark:border-amber-500/25">
                    <button
                      type="button"
                      onClick={() => {
                        setInlineResolveOpen((v) => !v)
                        setPendingResolve((p) => (p && !p.fromModal ? null : p))
                      }}
                      className="inline-flex min-h-[44px] items-center text-xs font-medium text-amber-900 underline underline-offset-2 dark:text-amber-200"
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
              <p className="mt-1 text-xs text-slate-500 dark:text-sky-200/75">
                စက်ရုံအတွင်း ဝယ်ယူခြင်းနှင့် ပျက်စီး/ပျောက်ဆုံးမှုများအတွက်သာ — ကိုယ်စားလှယ် ဗူးပျက်စီးပါက ကိုယ်စားလှယ် စာမျက်နှာ → ပျက်စီးမှု မှတ်တမ်း မှ ထည့်ပါ။
              </p>

              {todayAgentLosses.length > 0 && (
                <div className="mt-2.5 rounded-xl border border-amber-200/80 bg-amber-50/75 p-3 text-xs dark:border-amber-500/30 dark:bg-amber-950/35">
                  <p className="font-semibold text-amber-900 dark:text-amber-200">
                    ယနေ့ ကိုယ်စားလှယ် ပျက်စီးမှုမှ အလိုအလျောက် လျှော့ပြီးသား (ထပ်မထည့်ပါနှင့်):
                  </p>
                  <ul className="mt-1 space-y-1.5 text-amber-900/90 dark:text-amber-100/90">
                    {todayAgentLosses.map((e) => (
                      <li key={e.id}>
                        {e.agent_id ? (agentNames.get(e.agent_id) ?? '—') : '—'} ·{' '}
                        {fmtSignedQty(e.qty)} · {e.reason}
                      </li>
                    ))}
                  </ul>
                </div>
              )}

              <form onSubmit={onRequestAddFleetEvent} className="mt-3 space-y-2.5">
                <div className="grid grid-cols-2 gap-2.5">
                  <Field label="အမျိုးအစား">
                    <select
                      value={evKind}
                      onChange={(e) => {
                        setEvKind(e.target.value as 'purchase' | 'factory_loss')
                        resetEvDraftConfirm()
                      }}
                      className={inputCls}
                    >
                      <option value="purchase">ဗူးအသစ် ဝယ်ယူ (+)</option>
                      <option value="factory_loss">စက်ရုံထဲ ပျက်စီး/ပျောက် (−)</option>
                    </select>
                  </Field>
                  <Field label="ဗူး အရေအတွက်">
                    <MoneyInput
                      value={evQty}
                      onValueChange={(v) => {
                        setEvQty(v)
                        resetEvDraftConfirm()
                      }}
                      placeholder="0"
                      required
                      className={inputCls}
                    />
                  </Field>
                </div>
                <div className="grid grid-cols-1 gap-2.5 sm:grid-cols-2">
                  <Field label="အကြောင်းရင်း (မဖြစ်မနေ)">
                    <input
                      value={evReason}
                      onChange={(e) => {
                        setEvReason(e.target.value)
                        resetEvDraftConfirm()
                      }}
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
                      max={todayYmd}
                      onChange={(e) => {
                        setEvDate(e.target.value)
                        resetEvDraftConfirm()
                      }}
                      className={inputCls}
                    />
                  </Field>
                </div>

                {isEvDateMonthLocked && (
                  <Banner tone="red">
                    {evDateMonthKey} လ ပိတ်ထားပြီးသားပါ — စာရင်း သွင်း၍ မရပါ
                  </Banner>
                )}

                {!isEvDateMonthLocked && isEvBackdated && (
                  <Banner tone="amber">
                    ယနေ့မဟုတ်သော ရက်စွဲ ({effectiveEvDate}) ဖြင့် မှတ်တမ်းတင်နေပါသည် — သေချာစစ်ဆေးပါ
                  </Banner>
                )}

                {confirmEvCreate && evImpact ? (
                  <div
                    className={`space-y-2.5 rounded-xl border p-3.5 text-xs ${
                      evKind === 'factory_loss'
                        ? 'border-red-300/80 bg-red-50/85 dark:border-red-500/35 dark:bg-red-950/35'
                        : 'border-sky-300/80 bg-sky-50/85 dark:border-sky-400/35 dark:bg-sky-950/40'
                    }`}
                  >
                    <p
                      className={`flex items-center gap-1.5 font-semibold ${
                        evKind === 'factory_loss'
                          ? 'text-red-800 dark:text-red-200'
                          : 'text-sky-900 dark:text-sky-100'
                      }`}
                    >
                      <AlertTriangle className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                      <span>
                        {evKind === 'purchase'
                          ? `ဗူးအသစ် ဝယ်ယူမှု အတည်ပြုပါ (${fmtSignedQty(evImpact.signedQty)})`
                          : `စက်ရုံထဲ ပျက်စီး/ပျောက် အတည်ပြုပါ (${fmtSignedQty(evImpact.signedQty)})`}
                      </span>
                    </p>
                    <div className="space-y-1.5 tabular-nums text-slate-700 dark:text-sky-100/90">
                      <div>
                        ရက်စွဲ: <strong>{effectiveEvDate}</strong> · အကြောင်းရင်း:{' '}
                        <strong>{evReason.trim()}</strong>
                      </div>
                      <div>
                        စက်ရုံပိုင် စုစုပေါင်း:{' '}
                        <strong>
                          {fmtQty(summary.fleet_total)} → {fmtQty(evImpact.nextFleetTotal)}
                        </strong>
                      </div>
                      <div>
                        စက်ရုံထဲ လက်ကျန်:{' '}
                        <strong
                          className={
                            evImpact.nextAtFactory < 0 ? 'text-red-700 dark:text-red-300' : undefined
                          }
                        >
                          {fmtQty(summary.at_factory)} → {fmtQty(evImpact.nextAtFactory)}
                        </strong>
                      </div>
                    </div>
                    {evImpact.exceedsFactoryStock && (
                      <p className="rounded-lg bg-red-100/90 px-2.5 py-2 font-medium text-red-800 dark:bg-red-950/60 dark:text-red-200">
                        သတိပြုရန်: လက်ရှိ စက်ရုံထဲ လက်ကျန် ({fmtQty(summary.at_factory)}) ထက် ပိုများနေပါသည် — စက်ရုံထဲ လက်ကျန် အနုတ်ပြပါမည်
                      </p>
                    )}
                    <div className="flex flex-wrap gap-2">
                      {evKind === 'factory_loss' ? (
                        <DangerButton
                          type="button"
                          size="sm"
                          disabled={busy}
                          onClick={() => void doAddFleetEvent()}
                          className="min-h-[44px] flex-1"
                        >
                          {busy ? 'သိမ်းနေပါတယ်…' : 'သေချာပါတယ်, မှတ်တမ်းတင်မည်'}
                        </DangerButton>
                      ) : (
                        <PrimaryButton
                          type="button"
                          size="sm"
                          disabled={busy}
                          onClick={() => void doAddFleetEvent()}
                          className="min-h-[44px] flex-1"
                        >
                          {busy ? 'သိမ်းနေပါတယ်…' : 'သေချာပါတယ်, မှတ်တမ်းတင်မည်'}
                        </PrimaryButton>
                      )}
                      <SecondaryButton
                        type="button"
                        size="sm"
                        disabled={busy}
                        onClick={() => setConfirmEvCreate(false)}
                        className="min-h-[44px] flex-1"
                      >
                        မလုပ်တော့ပါ
                      </SecondaryButton>
                    </div>
                  </div>
                ) : (
                  <PrimaryButton
                    type="submit"
                    disabled={busy || isEvDateMonthLocked}
                    className="w-full"
                  >
                    <Plus className="mr-1.5 h-4 w-4" strokeWidth={ICON_STROKE} aria-hidden="true" />
                    {busy ? 'သိမ်းနေပါတယ်…' : 'မှတ်တမ်းတင်ရန်'}
                  </PrimaryButton>
                )}
              </form>
            </Card>
          )}

          {/* History 1: Fleet Events */}
          <section className="space-y-2.5">
            <div className="flex flex-wrap items-center justify-between gap-2 px-0.5">
              <h2 className="text-base font-bold text-slate-900 dark:text-sky-50">
                စက်ရုံ ဗူးစာရင်း မှတ်တမ်းများ ({filteredEvents.length.toLocaleString('en-US')})
              </h2>
            </div>

            {events.length > 0 && (
              <div className="flex flex-wrap gap-1.5">
                {EVENT_FILTER_OPTIONS.map((opt) => {
                  const active = eventFilter === opt.key
                  return (
                    <button
                      key={opt.key}
                      type="button"
                      onClick={() => {
                        setEventFilter(opt.key)
                        setShownEvents(EVENTS_PAGE_SIZE)
                      }}
                      className={`min-h-[44px] rounded-xl px-3 py-1.5 text-xs font-semibold transition ${
                        active
                          ? 'brand-gradient text-white shadow-sm'
                          : 'glass-surface text-slate-700 hover:bg-white/85 dark:text-sky-100/90 dark:hover:bg-slate-800/75'
                      }`}
                    >
                      {opt.label}
                    </button>
                  )
                })}
              </div>
            )}

            {filteredEvents.length === 0 ? (
              <EmptyState text="မှတ်တမ်း မရှိသေးပါ" />
            ) : (
              <>
                <ul className={`${cardCls} divide-y divide-slate-200/70 overflow-hidden dark:divide-sky-300/12`}>
                  {visibleEvents.map((ev) => {
                    const preOpening = isPreOpeningFleetEvent(ev, openingEvent)
                    const rowMonthLocked = lockedMonths.has(ev.event_date.slice(0, 7))
                    const deletable =
                      isOwner &&
                      !rowMonthLocked &&
                      isTodayYangon(ev.created_at) &&
                      canDeleteFleetEventKind(ev.kind)
                    return (
                      <li key={ev.id} className="p-3.5 text-sm">
                        <div className="flex items-baseline justify-between gap-2">
                          <span className="flex flex-wrap items-center gap-1.5 font-medium text-slate-900 dark:text-sky-50">
                            <span>
                              {FLEET_EVENT_KIND_LABELS[ev.kind]}
                              {ev.agent_id ? ` — ${agentNames.get(ev.agent_id) ?? '—'}` : ''}
                            </span>
                            {preOpening && (
                              <span className="rounded-full bg-slate-100 px-2 py-0.5 text-xs font-medium text-slate-600 dark:bg-slate-800/80 dark:text-sky-200/75">
                                စတော့ မဖွင့်မီ
                              </span>
                            )}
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
                        <div className="mt-1 text-slate-600 dark:text-sky-200/80">{ev.reason}</div>
                        <div className="mt-1 text-xs text-slate-500 dark:text-sky-200/65">
                          {ev.event_date} · {fmtDateTime12(ev.created_at)}
                        </div>
                        {deletable &&
                          (confirmDeleteId === ev.id ? (
                            <div className="mt-2.5 space-y-2.5 rounded-xl border border-red-200/80 bg-red-50/80 p-3 dark:border-red-500/30 dark:bg-red-950/30">
                              <p className="text-xs font-semibold text-red-800 dark:text-red-200">
                                ဖျက်ရန် အတည်ပြုပါ: {FLEET_EVENT_KIND_LABELS[ev.kind]} (
                                {fmtSignedQty(ev.qty)})
                              </p>
                              {(ev.kind === 'count_writeoff' || ev.kind === 'count_surplus') && (
                                <p className="text-xs text-red-700 dark:text-red-300">
                                  ဤမှတ်တမ်းကို ဖျက်ပါက သက်ဆိုင်ရာ ဗူးရေတွက်မှု ကွာဟချက် ပြန်ဖွင့်ပါမည်။
                                </p>
                              )}
                              <Field label="ဖျက်ရသည့် အကြောင်းရင်း (အနည်းဆုံး ၂ လုံး — မဖြစ်မနေ)">
                                <input
                                  value={deleteReason}
                                  onChange={(e) => setDeleteReason(e.target.value)}
                                  placeholder="ဥပမာ — အရေအတွက် မှားထည့်မိ၍ ပြန်ဖျက်"
                                  className={inputCls}
                                />
                              </Field>
                              <div className="flex flex-wrap gap-2">
                                <DangerButton
                                  size="sm"
                                  disabled={busy || deleteReason.trim().length < 2}
                                  onClick={() => void onDeleteFleetEvent(ev)}
                                  className="min-h-[44px] flex-1"
                                >
                                  {busy ? 'ဖျက်နေပါတယ်…' : 'သေချာပါတယ်, ဖျက်မည်'}
                                </DangerButton>
                                <SecondaryButton
                                  size="sm"
                                  disabled={busy}
                                  onClick={() => {
                                    setConfirmDeleteId(null)
                                    setDeleteReason('')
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
                                setConfirmDeleteId(ev.id)
                                setDeleteReason('')
                              }}
                              className="mt-1.5 inline-flex min-h-[44px] items-center gap-1.5 text-xs font-medium text-red-600 dark:text-red-400"
                            >
                              <Trash2 className="h-3.5 w-3.5 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                              <span>ဖျက်ရန်</span>
                            </button>
                          ))}
                      </li>
                    )
                  })}
                </ul>
                {filteredEvents.length > shownEvents && (
                  <SecondaryButton
                    onClick={() => setShownEvents((n) => n + EVENTS_PAGE_SIZE)}
                    className="w-full"
                  >
                    ထပ်ပြမည် ({visibleEvents.length.toLocaleString('en-US')}/
                    {filteredEvents.length.toLocaleString('en-US')})
                  </SecondaryButton>
                )}
              </>
            )}
          </section>

          {/* History 2: Physical Counts */}
          <section className="space-y-2.5">
            <h2 className="px-0.5 text-base font-bold text-slate-900 dark:text-sky-50">
              ဗူးရေတွက်မှု မှတ်တမ်းများ ({counts.length.toLocaleString('en-US')})
            </h2>
            {counts.length === 0 ? (
              <EmptyState text="ရေတွက်မှု မှတ်တမ်း မရှိသေးပါ" />
            ) : (
              <>
                <ul className={`${cardCls} divide-y divide-slate-200/70 overflow-hidden dark:divide-sky-300/12`}>
                  {visibleCounts.map((c) => (
                    <li key={c.id} className="p-3.5 text-sm">
                      <div className="flex flex-wrap items-center justify-between gap-2">
                        <span className="font-medium tabular-nums text-slate-900 dark:text-sky-50">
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
                      <div className="mt-1 text-xs tabular-nums text-slate-500 dark:text-sky-200/70">
                        {fmtDateTime12(c.counted_at)} · စာရင်း {fmtQty(c.expected_at_factory)} · ကွာဟချက်{' '}
                        {fmtSignedQty(c.diff)}
                      </div>
                      {c.resolution_note && (
                        <div className="mt-1 text-xs text-slate-600 dark:text-sky-200/80">
                          ဖြေရှင်းချက်: {c.resolution_note}
                        </div>
                      )}
                    </li>
                  ))}
                </ul>
                {counts.length > shownCounts && (
                  <SecondaryButton
                    onClick={() => setShownCounts((n) => n + COUNTS_PAGE_SIZE)}
                    className="w-full"
                  >
                    ထပ်ပြမည် ({visibleCounts.length.toLocaleString('en-US')}/
                    {counts.length.toLocaleString('en-US')})
                  </SecondaryButton>
                )}
              </>
            )}
          </section>
        </>
      )}

      {blindModal}
    </div>
  )
}
