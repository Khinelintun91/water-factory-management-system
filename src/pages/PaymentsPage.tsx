import {
  Fragment,
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  type FormEvent,
} from 'react'
import { useSearchParams } from 'react-router-dom'
import { useAuth } from '../context/AuthContext'
import { supabase } from '../lib/supabase'
import { friendlyError } from '../lib/friendlyError'
import { fetchAll } from '../lib/fetchAll'
import {
  formatMMK,
  isTodayYangon,
  personName,
  todayYangon,
  type Agent,
  type AgentPayment,
  type DailyEntry,
} from '../lib/types'
import {
  fetchStaffDirectory,
  receiverName,
  type StaffDirectory,
} from '../lib/staffDirectory'
import { splitStandalonePayment } from '../lib/cashAllocation'
import { parseMoneyInt } from '../lib/moneyInput'
import {
  buildEditDiff,
  formatBackdateBanner,
  formatTime12hYangon,
} from '../lib/entrySafety'
import { generateClientRequestId, isNetworkError } from '../lib/offlineQueue'
import {
  dismissBlockedPayment,
  enqueuePayment,
  flushPaymentQueueWithRpc,
  markPaymentForceRetry,
  markPaymentPending,
  peekAllPayments,
  type QueuedPayment,
} from '../lib/paymentQueue'
import {
  PAYMENT_METHOD_LABELS,
  buildPaymentMonthOptions,
  checkAbnormalPayment,
  computePaymentEditResultingBalance,
  computePaymentsListTotals,
  filterPaymentAgents,
  findPairSibling,
  formatAgentVisitSplit,
  formatCrossStaffPaymentDuplicateWarning,
  formatPaymentAgentOptionLabel,
  formatPaymentResultSentence,
  formatPaymentSplitSummary,
  formatSiblingWarning,
  getPaymentLockReason,
  mergeAgentVisitRows,
  monthDateBounds,
  type AgentVisitSplit,
} from '../lib/paymentsHelpers'
import {
  AlertTriangle,
  Banknote,
  CheckCircle2,
  Clock,
  Landmark,
  Lock,
  Pencil,
  Plus,
  Search,
  Smartphone,
  Trash2,
} from 'lucide-react'
import { ICON_STROKE } from '../components/icons'
import { MoneyInput } from '../components/MoneyInput'
import {
  Banner,
  DangerButton,
  EmptyState,
  Field,
  LoadingState,
  PageHeader,
  PrimaryButton,
  SecondaryButton,
  cardCls,
  inputCls,
} from '../components/ui'

type PaymentKind = 'regular' | 'old_debt'

interface PaymentRow extends AgentPayment {
  kind: PaymentKind | null
  pair_id?: string | null
  visitSplit?: AgentVisitSplit | null
}

const PAYMENT_SELECT_COLS =
  'id, payment_date, agent_id, agent_name, amount, method, kind, notes, change_reason, created_by, received_by, source_entry_id, pair_id, created_at, updated_at'

const AGENT_ENTRY_SELECT_COLS =
  'id, entry_date, agent_id, agent_name, amount_collected, created_by, received_by, created_at, updated_at'

function kindChip(r: PaymentRow) {
  if (r.kind !== 'old_debt') return null
  return (
    <span className="ml-2 inline-flex items-center rounded-full border border-amber-300/80 bg-amber-100/80 px-2 py-0.5 align-middle text-xs font-semibold text-amber-800 dark:border-amber-700/60 dark:bg-amber-900/50 dark:text-amber-200">
      ကြွေးဟောင်း
    </span>
  )
}

function linkedBadge(r: PaymentRow) {
  if (!r.source_entry_id) return null
  return (
    <span className="ml-2 inline-flex items-center rounded-full border border-sky-200/80 bg-sky-50/80 px-2 py-0.5 align-middle text-xs font-medium text-slate-700 dark:border-sky-300/20 dark:bg-slate-800/70 dark:text-slate-200">
      ရေပို့မှတ်တမ်းမှ
    </span>
  )
}

function methodBadge(method: string) {
  const label = PAYMENT_METHOD_LABELS[method] ?? method
  if (method === 'cash') {
    return (
      <span className="inline-flex items-center gap-1 rounded-full border border-emerald-200/90 bg-emerald-50/90 px-2.5 py-0.5 text-xs font-semibold text-emerald-700 dark:border-emerald-500/30 dark:bg-emerald-950/40 dark:text-emerald-300">
        <Banknote className="h-3.5 w-3.5 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
        <span>{label}</span>
      </span>
    )
  }
  if (method === 'bank') {
    return (
      <span className="inline-flex items-center gap-1 rounded-full border border-indigo-200/90 bg-indigo-50/90 px-2.5 py-0.5 text-xs font-semibold text-indigo-700 dark:border-indigo-500/30 dark:bg-indigo-950/40 dark:text-indigo-300">
        <Landmark className="h-3.5 w-3.5 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
        <span>{label}</span>
      </span>
    )
  }
  return (
    <span className="inline-flex items-center gap-1 rounded-full border border-sky-200/90 bg-sky-50/90 px-2.5 py-0.5 text-xs font-semibold text-sky-700 dark:border-sky-500/30 dark:bg-sky-950/40 dark:text-sky-300">
      <Smartphone className="h-3.5 w-3.5 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
      <span>{label}</span>
    </span>
  )
}

export default function PaymentsPage() {
  const { profile, isPrimaryOwner, isOM, isStaffPlus } = useAuth()
  const [searchParams] = useSearchParams()
  const canWrite = isStaffPlus
  const isAgent = !canWrite && profile?.role === 'agent'
  const myAgentId = profile?.agent_id ?? null
  const userId = profile?.id ?? null
  const isOwner = isPrimaryOwner

  // Rule A (migration 0045, enforced in RLS): OM may edit/delete any row,
  // staff only rows they created.
  const canEditRow = useCallback(
    (r: PaymentRow) => isOM || r.created_by === userId,
    [isOM, userId],
  )

  // Live Yangon date state refreshed on visibility return (U9/P8).
  const [todayYmd, setTodayYmd] = useState(() => todayYangon())
  const todayRef = useRef(todayYmd)
  todayRef.current = todayYmd

  // Reference data (loaded once on mount / explicit retry — U11/P17).
  const [agents, setAgents] = useState<Agent[]>([])
  const [directory, setDirectory] = useState<StaffDirectory | null>(null)
  const [lockedMonths, setLockedMonths] = useState<Set<string>>(new Set())
  const [refError, setRefError] = useState<string | null>(null)

  // Payments list state + server-side filter (U8/U11/U16).
  const [rows, setRows] = useState<PaymentRow[]>([])
  const [mobileTab, setMobileTab] = useState<'new' | 'list'>('new')
  const [monthFilter, setMonthFilter] = useState(() => todayYangon().slice(0, 7))
  const [todayOnly, setTodayOnly] = useState(false)
  const [shown, setShown] = useState(200)
  const [loading, setLoading] = useState(true)
  const [loadError, setLoadError] = useState<string | null>(null)
  const reqIdRef = useRef(0)

  const [msg, setMsg] = useState<string | null>(null)
  const [saveNotice, setSaveNotice] = useState<string | null>(null)
  const [rowMsg, setRowMsg] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)

  // Delete dialog state + sibling pair info (M3, U6/P12).
  const [confirmId, setConfirmId] = useState<string | null>(null)
  const [deleteReason, setDeleteReason] = useState('')

  // Inline edit state + balance & abnormal-amount confirmation (U6/P10/P12).
  const [editId, setEditId] = useState<string | null>(null)
  const [eAmount, setEAmount] = useState('')
  const [eMethod, setEMethod] = useState('cash')
  const [eKind, setEKind] = useState<PaymentKind>('regular')
  const [eReceivedBy, setEReceivedBy] = useState('')
  const [eNotes, setENotes] = useState('')
  const [eReason, setEReason] = useState('')
  const [editBalance, setEditBalance] = useState<number | null>(null)
  const [editBalanceLoading, setEditBalanceLoading] = useState(false)
  const [editConfirming, setEditConfirming] = useState(false)

  // Add form state.
  const initialAgentParam = searchParams.get('agent') ?? ''
  const [agentId, setAgentId] = useState(initialAgentParam)
  const [agentQuery, setAgentQuery] = useState('')
  const [amount, setAmount] = useState('')
  const [method, setMethod] = useState('cash')
  const [agentBalance, setAgentBalance] = useState<number | null>(null)
  const [balanceState, setBalanceState] = useState<'idle' | 'loading' | 'loaded' | 'error'>('idle')
  const [balanceTick, setBalanceTick] = useState(0)
  const [hasDeliveryToday, setHasDeliveryToday] = useState(false)
  const [receivedBy, setReceivedBy] = useState('')
  const [notes, setNotes] = useState('')
  const [payDate, setPayDate] = useState(() => todayYangon())
  const [confirming, setConfirming] = useState(false)
  const [dupWarning, setDupWarning] = useState<string | null>(null)
  const [dupChecking, setDupChecking] = useState(false)
  const [draftRequestId, setDraftRequestId] = useState(() => generateClientRequestId())
  const confirmPanelRef = useRef<HTMLDivElement | null>(null)

  // Per-user offline payment queue (U5/P9).
  const [queuedItems, setQueuedItems] = useState<QueuedPayment[]>([])
  const [flushingQueue, setFlushingQueue] = useState(false)

  const refreshQueue = useCallback(() => {
    setQueuedItems(peekAllPayments(userId))
  }, [userId])

  useEffect(() => {
    refreshQueue()
  }, [refreshQueue])

  // Refresh Yangon date on resume (visibilitychange) so owner max-date &
  // default payDate never go stale across midnight (U9/P8).
  useEffect(() => {
    function onVis() {
      if (document.visibilityState !== 'visible') return
      const nowYmd = todayYangon()
      if (nowYmd !== todayRef.current) {
        const prevToday = todayRef.current
        setTodayYmd(nowYmd)
        setPayDate((cur) => (cur === prevToday || !cur ? nowYmd : cur))
      }
    }
    document.addEventListener('visibilitychange', onVis)
    return () => document.removeEventListener('visibilitychange', onVis)
  }, [])

  const agentName = useMemo(() => {
    const m = new Map(agents.map((a) => [a.id, a.name]))
    return (id: string) => m.get(id) ?? '—'
  }, [agents])

  // U10 (P15): Agent picker includes active + paused (နားထား), sorted by code,
  // excluding closed/archived agents, with search filter.
  const pickerAgents = useMemo(
    () => filterPaymentAgents(agents, agentQuery),
    [agents, agentQuery],
  )
  const selectedAgent = useMemo(
    () => agents.find((a) => a.id === agentId) ?? null,
    [agents, agentId],
  )
  const pickerAgentsWithSelected = useMemo(() => {
    if (!selectedAgent) return pickerAgents
    if (pickerAgents.some((a) => a.id === selectedAgent.id)) return pickerAgents
    if (selectedAgent.closed_at || selectedAgent.archived_at) return pickerAgents
    return [selectedAgent, ...pickerAgents]
  }, [pickerAgents, selectedAgent])

  const receiverOptions = useMemo(() => {
    const opts = directory?.active ?? []
    if (profile && !opts.some((o) => o.id === profile.id)) {
      return [{ id: profile.id, name: personName(profile), active: true }, ...opts]
    }
    return opts
  }, [directory, profile])

  const chosenReceiverId = receivedBy || userId || ''
  const chosenReceiverName =
    receiverOptions.find((o) => o.id === chosenReceiverId)?.name ??
    (profile ? personName(profile) : '—')
  const receiverDiffersFromMe = Boolean(
    chosenReceiverId && userId && chosenReceiverId !== userId,
  )

  const monthOpts = useMemo(
    () => buildPaymentMonthOptions(todayYmd.slice(0, 7)),
    [todayYmd],
  )

  // Split loading (U11/P17): reference data loads once on mount (or retry).
  const loadRefs = useCallback(async () => {
    setRefError(null)
    try {
      const [{ data: ag, error: agErr }, dir, { data: locks, error: lockErr }] =
        await Promise.all([
          supabase
            .from('agents')
            .select('id, code, name, active, closed_at, archived_at, created_at')
            .order('created_at'),
          fetchStaffDirectory(),
          supabase.from('month_locks').select('month'),
        ])
      if (agErr) throw new Error(agErr.message)
      if (lockErr) throw new Error(lockErr.message)
      setAgents((ag ?? []) as Agent[])
      setDirectory(dir)
      setLockedMonths(
        new Set(((locks ?? []) as { month: string }[]).map((l) => l.month.slice(0, 7))),
      )
    } catch (err) {
      setRefError(friendlyError(err))
    }
  }, [])

  useEffect(() => {
    loadRefs()
  }, [loadRefs])

  // Payments list fetch (U8/U11/U16): server-side date filter + explicit columns
  // + try/catch + monotonic request-sequence guard.
  const loadPayments = useCallback(async () => {
    const myReq = ++reqIdRef.current
    setLoading(true)
    setLoadError(null)
    try {
      const dateBounds = todayOnly
        ? { from: todayYmd, to: todayYmd }
        : monthFilter !== 'all'
          ? monthDateBounds(monthFilter)
          : null

      const pm = await fetchAll<PaymentRow>((from, to) => {
        let q = supabase
          .from('agent_payments')
          .select(PAYMENT_SELECT_COLS)
          .order('payment_date', { ascending: false })
          .order('created_at', { ascending: false })
          .order('id', { ascending: false })
        if (dateBounds) {
          q = q.gte('payment_date', dateBounds.from).lte('payment_date', dateBounds.to)
        }
        return q.range(from, to)
      })

      if (isAgent && myAgentId) {
        const entries = await fetchAll<DailyEntry>((from, to) => {
          let q = supabase
            .from('daily_entries')
            .select(AGENT_ENTRY_SELECT_COLS)
            .eq('agent_id', myAgentId)
            .gt('amount_collected', 0)
            .order('entry_date', { ascending: false })
            .order('created_at', { ascending: false })
            .order('id', { ascending: false })
          if (dateBounds) {
            q = q.gte('entry_date', dateBounds.from).lte('entry_date', dateBounds.to)
          }
          return q.range(from, to)
        })
        if (myReq !== reqIdRef.current) return
        const entryRows: PaymentRow[] = entries.map((e) => ({
          id: `entry:${e.id}`,
          payment_date: e.entry_date,
          agent_id: e.agent_id,
          agent_name: e.agent_name,
          amount: e.amount_collected,
          method: 'cash',
          change_reason: null,
          notes: 'ရေပို့မှတ်တမ်းနှင့်အတူ ပေးချေသည်',
          created_by: e.created_by,
          received_by: e.received_by,
          source_entry_id: e.id,
          pair_id: null,
          created_at: e.created_at,
          updated_at: e.updated_at,
          kind: null,
        }))
        // U4 (P5): Merge each delivery visit's synthetic entry row with its
        // linked agent_payments rows into ONE display row + split sub-line.
        const merged = mergeAgentVisitRows([...pm, ...entryRows]).map(
          ({ row, visitSplit }) => ({ ...row, visitSplit }),
        )
        setRows(merged)
      } else {
        if (myReq !== reqIdRef.current) return
        setRows(pm)
      }
    } catch (err) {
      if (myReq !== reqIdRef.current) return
      setLoadError(friendlyError(err))
    } finally {
      if (myReq === reqIdRef.current) {
        setLoading(false)
      }
    }
  }, [isAgent, myAgentId, monthFilter, todayOnly, todayYmd])

  useEffect(() => {
    loadPayments()
  }, [loadPayments])

  // Flush current user's offline payment queue on mount & reconnect (U5/P9).
  const flushQueue = useCallback(
    async (retryBlocked = false) => {
      if (!canWrite || !userId || flushingQueue) return
      const pendingOrBlocked = peekAllPayments(userId)
      if (pendingOrBlocked.length === 0) return
      if (!retryBlocked && !pendingOrBlocked.some((q) => q.status === 'pending')) return
      setFlushingQueue(true)
      try {
        const res = await flushPaymentQueueWithRpc(
          async (args) => {
            const { error } = await supabase.rpc('create_standalone_payment', args)
            return { error }
          },
          friendlyError,
          {
            userId,
            retryBlocked,
            checkDuplicate: async (item) => {
              const { data, error } = await supabase.rpc(
                'check_recent_duplicate_payment_any',
                {
                  p_agent_id: item.payload.agent_id,
                  p_amount: item.payload.amount,
                  p_payment_date: item.payload.payment_date,
                },
              )
              if (error) return null
              const first = (Array.isArray(data) ? data[0] : data) as
                | { found?: boolean; created_at?: string; creator_display?: string | null }
                | null
              if (first?.found && first.created_at) {
                return formatCrossStaffPaymentDuplicateWarning(
                  { created_at: first.created_at, creator_display: first.creator_display },
                  item.agent_name ?? agentName(item.payload.agent_id),
                  item.payload.amount,
                )
              }
              return null
            },
          },
        )
        refreshQueue()
        if (res.sent > 0) {
          setSaveNotice(`အော့ဖ်လိုင်း ငွေကောက်ခံမှု ${res.sent} ခု တင်ပြီးပါပြီ`)
          setBalanceTick((t) => t + 1)
          await loadPayments()
        }
      } finally {
        setFlushingQueue(false)
      }
    },
    [canWrite, userId, flushingQueue, agentName, refreshQueue, loadPayments],
  )

  useEffect(() => {
    if (!canWrite || !userId) return
    flushQueue(false)
    const onOnline = () => flushQueue(false)
    window.addEventListener('online', onOnline)
    return () => window.removeEventListener('online', onOnline)
  }, [canWrite, userId, flushQueue])

  // Selected agent's balance (fail-closed — U3/P4).
  useEffect(() => {
    if (!agentId) {
      setAgentBalance(null)
      setBalanceState('idle')
      return
    }
    let cancelled = false
    setAgentBalance(null)
    setBalanceState('loading')
    supabase.rpc('agent_outstanding', { p_agent: agentId }).then(({ data, error }) => {
      if (cancelled) return
      if (!error && typeof data === 'number') {
        setAgentBalance(data)
        setBalanceState('loaded')
      } else {
        setAgentBalance(null)
        setBalanceState('error')
      }
    })
    return () => {
      cancelled = true
    }
  }, [agentId, balanceTick])

  // U7 (P11): Soft delivery-cash guard — check if selected agent already has a
  // delivery entry on the effective date (warn-not-block).
  const effectivePayDate = isOwner ? payDate || todayYmd : todayYmd
  useEffect(() => {
    if (!canWrite || !agentId || !effectivePayDate) {
      setHasDeliveryToday(false)
      return
    }
    let cancelled = false
    supabase
      .from('daily_entries')
      .select('id')
      .eq('agent_id', agentId)
      .eq('entry_date', effectivePayDate)
      .gt('delivered_qty', 0)
      .limit(1)
      .then(({ data, error }) => {
        if (cancelled) return
        setHasDeliveryToday(!error && Array.isArray(data) && data.length > 0)
      })
    return () => {
      cancelled = true
    }
  }, [canWrite, agentId, effectivePayDate, balanceTick])

  // Scroll confirmation panel into view when opened (U14/P20).
  useEffect(() => {
    if (confirming && confirmPanelRef.current) {
      confirmPanelRef.current.scrollIntoView({ behavior: 'smooth', block: 'nearest' })
    }
  }, [confirming])

  const amountNum = parseMoneyInt(amount)
  const paySplit =
    agentBalance !== null ? splitStandalonePayment(amountNum, agentBalance) : null
  const abnormalCreate = useMemo(
    () => checkAbnormalPayment({ amount: amountNum, currentDebt: agentBalance }),
    [amountNum, agentBalance],
  )
  const backdateBanner = isOwner ? formatBackdateBanner(effectivePayDate, todayYmd) : null

  const visibleRows = rows.slice(0, shown)
  const listTotals = useMemo(() => computePaymentsListTotals(rows), [rows])

  function resetDraftKey() {
    setDraftRequestId(generateClientRequestId())
    setDupWarning(null)
  }

  async function onAdd(e: FormEvent) {
    e.preventDefault()
    if (busy) return
    setMsg(null)
    setSaveNotice(null)
    if (!agentId) {
      setMsg('ကိုယ်စားလှယ် ရွေးပါ')
      return
    }
    if (amountNum <= 0) {
      setMsg('ပမာဏ ထည့်ပါ')
      return
    }
    setDupWarning(null)
    setConfirming(true)

    // U5/M2: Cross-staff 15-min duplicate check (warn-not-block).
    setDupChecking(true)
    try {
      const { data, error } = await supabase.rpc('check_recent_duplicate_payment_any', {
        p_agent_id: agentId,
        p_amount: amountNum,
        p_payment_date: effectivePayDate,
      })
      if (!error) {
        const first = (Array.isArray(data) ? data[0] : data) as
          | { found?: boolean; created_at?: string; creator_display?: string | null }
          | null
        if (first?.found && first.created_at) {
          setDupWarning(
            formatCrossStaffPaymentDuplicateWarning(
              { created_at: first.created_at, creator_display: first.creator_display },
              agentName(agentId),
              amountNum,
            ),
          )
        }
      }
    } catch {
      /* offline or transient error — do not block confirmation */
    } finally {
      setDupChecking(false)
    }
  }

  async function doInsert() {
    if (busy) return
    if (agentBalance === null) return
    setBusy(true)
    setMsg(null)
    setSaveNotice(null)
    const date = effectivePayDate
    const receiverId = receivedBy || userId || null
    const cleanNotes = notes.trim() || null
    const savedAgentName = agentName(agentId)

    try {
      const { data, error } = await supabase.rpc('create_standalone_payment', {
        p_agent_id: agentId,
        p_amount: amountNum,
        p_method: method,
        p_received_by: receiverId,
        p_notes: cleanNotes,
        p_payment_date: date,
        p_client_request_id: draftRequestId,
      })
      if (error) {
        if (isNetworkError(error) && userId) {
          enqueuePayment(
            {
              payment_date: date,
              agent_id: agentId,
              amount: amountNum,
              method,
              received_by: receiverId,
              notes: cleanNotes,
              created_by: userId,
              client_request_id: draftRequestId,
            },
            { agent_name: savedAgentName },
            userId,
          )
          refreshQueue()
          setSaveNotice(
            `အင်တာနက် မရှိသဖြင့် ယာယီသိမ်းထားပါပြီ — ${savedAgentName} · ${formatMMK(amountNum)} (လိုင်းပြန်ရလျှင် အလိုအလျောက် တင်ပါမည်)`,
          )
          setAgentId('')
          setAgentQuery('')
          setAmount('')
          setNotes('')
          setReceivedBy(userId ?? '')
          setPayDate(todayYangon())
          setConfirming(false)
          resetDraftKey()
          setBusy(false)
          return
        }
        setMsg(friendlyError(error))
        setConfirming(false)
        setBusy(false)
        return
      }

      const res = (data ?? {}) as {
        amount?: number
        debt_part?: number
        rest_part?: number
        new_outstanding?: number
      }
      const savedAmt = Number(res.amount ?? amountNum)
      const debtPart = Number(res.debt_part ?? 0)
      const restPart = Number(res.rest_part ?? 0)
      const newOut = Number(res.new_outstanding ?? 0)
      const splitSummary = formatPaymentSplitSummary(debtPart, restPart)
      const balSummary =
        newOut > 0
          ? `ကြွေးကျန် ${formatMMK(newOut)}`
          : newOut < 0
            ? `ကျန် 0 ကျပ် (ပိုပေးထားငွေ ${formatMMK(-newOut)})`
            : 'ကျန် 0 ကျပ်'
      setSaveNotice(
        `သိမ်းပြီးပါပြီ — ${savedAgentName} · ${formatMMK(savedAmt)} (${splitSummary}) · ${balSummary}`,
      )
      // U7 (P11): Reset receiver back to logged-in user after every successful save.
      setAgentId('')
      setAgentQuery('')
      setAmount('')
      setNotes('')
      setReceivedBy(userId ?? '')
      setPayDate(todayYangon())
      setConfirming(false)
      resetDraftKey()
      setBalanceTick((t) => t + 1)
      await loadPayments()
    } catch (err) {
      if (isNetworkError(err) && userId) {
        enqueuePayment(
          {
            payment_date: date,
            agent_id: agentId,
            amount: amountNum,
            method,
            received_by: receiverId,
            notes: cleanNotes,
            created_by: userId,
            client_request_id: draftRequestId,
          },
          { agent_name: savedAgentName },
          userId,
        )
        refreshQueue()
        setSaveNotice(
          `အင်တာနက် မရှိသဖြင့် ယာယီသိမ်းထားပါပြီ — ${savedAgentName} · ${formatMMK(amountNum)} (လိုင်းပြန်ရလျှင် အလိုအလျောက် တင်ပါမည်)`,
        )
        setAgentId('')
        setAgentQuery('')
        setAmount('')
        setNotes('')
        setReceivedBy(userId ?? '')
        setPayDate(todayYangon())
        setConfirming(false)
        resetDraftKey()
      } else {
        setMsg(friendlyError(err))
        setConfirming(false)
      }
    } finally {
      setBusy(false)
    }
  }

  function startEdit(row: PaymentRow) {
    setConfirmId(null)
    setDeleteReason('')
    setMsg(null)
    setRowMsg(null)
    setEditId(row.id)
    setEAmount(String(row.amount))
    setEMethod(row.method)
    setEKind(row.kind === 'old_debt' ? 'old_debt' : 'regular')
    setEReceivedBy(row.received_by ?? row.created_by ?? userId ?? '')
    setENotes(row.notes ?? '')
    setEReason('')
    setEditConfirming(false)
    setEditBalance(null)
    if (row.agent_id) {
      setEditBalanceLoading(true)
      supabase
        .rpc('agent_outstanding', { p_agent: row.agent_id })
        .then(({ data, error }) => {
          setEditBalance(!error && typeof data === 'number' ? data : null)
          setEditBalanceLoading(false)
        })
    } else {
      setEditBalanceLoading(false)
    }
  }

  async function saveEdit(row: PaymentRow, bypassAbnormalGate = false) {
    if (busy) return
    const reason = eReason.trim()
    if (reason.length < 2) {
      setRowMsg('ပြင်ရသည့် အကြောင်းအရင်း (အနည်းဆုံး ၂ လုံး) ရေးပါ')
      return
    }
    const newAmount = parseMoneyInt(eAmount)
    if (newAmount <= 0) {
      setRowMsg('ပမာဏ ထည့်ပါ')
      return
    }
    // U6 (P10): Abnormal-amount guard on edit requires explicit confirmation step.
    const editDebtBeforeRow =
      editBalance !== null ? editBalance + row.amount : null
    const abnormalEdit = checkAbnormalPayment({
      amount: newAmount,
      currentDebt: editDebtBeforeRow,
    })
    if (abnormalEdit.abnormal && !bypassAbnormalGate) {
      setRowMsg(null)
      setEditConfirming(true)
      return
    }

    setBusy(true)
    setRowMsg(null)
    const { error } = await supabase
      .from('agent_payments')
      .update({
        amount: newAmount,
        method: eMethod,
        kind: eKind,
        received_by: eReceivedBy || null,
        notes: eNotes.trim() || null,
        change_reason: reason,
      })
      .eq('id', row.id)
    if (error) {
      setRowMsg(friendlyError(error))
      setEditConfirming(false)
      setBusy(false)
      return
    }
    setEditId(null)
    setEditConfirming(false)
    setRowMsg(null)
    setBalanceTick((t) => t + 1)
    await loadPayments()
    setBusy(false)
  }

  // M3 (P6): Atomic single-RPC delete via delete_agent_payment().
  async function onDelete(row: PaymentRow) {
    if (busy) return
    const reason = deleteReason.trim()
    if (reason.length < 2) {
      setRowMsg('ဖျက်ရသည့် အကြောင်းအရင်း (အနည်းဆုံး ၂ လုံး) ရေးပါ')
      return
    }
    setBusy(true)
    setRowMsg(null)
    const { error } = await supabase.rpc('delete_agent_payment', {
      p_payment_id: row.id,
      p_reason: reason,
    })
    if (error) {
      setRowMsg(friendlyError(error))
      setBusy(false)
      return
    }
    setConfirmId(null)
    setDeleteReason('')
    setRowMsg(null)
    setBalanceTick((t) => t + 1)
    await loadPayments()
    setBusy(false)
  }

  function displayAgent(r: PaymentRow): string {
    return r.agent_name || agentName(r.agent_id)
  }

  // --- Row pieces shared by card list (phone/tablet) and table (desktop). ---

  function rowButtons(r: PaymentRow) {
    if (!canWrite || r.id.startsWith('entry:') || editId === r.id || confirmId === r.id) {
      return null
    }
    if (r.source_entry_id) {
      if (isTodayYangon(r.created_at) && canEditRow(r)) {
        return (
          <span className="text-xs text-slate-600 dark:text-slate-400">
            ရေပို့မှတ်တမ်းနှင့် တွဲထားသည် — ပို့ဆောင်မှု မှတ်တမ်းမှ ပြင်/ဖျက်ပါ
          </span>
        )
      }
      return (
        <span className="inline-flex items-center gap-1.5 rounded-full border border-sky-200/70 bg-sky-50/80 px-2.5 py-1 text-xs text-slate-600 dark:border-sky-300/15 dark:bg-slate-800/70 dark:text-slate-400">
          <Lock className="h-3.5 w-3.5 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
          <span>ပိတ်ထား · ရေပို့မှတ်တမ်းမှ</span>
        </span>
      )
    }
    const lockReason = getPaymentLockReason({
      canWrite,
      isOwnerManager: isOM,
      userId,
      rowCreatedBy: r.created_by,
      rowCreatedYmdYangon: new Intl.DateTimeFormat('en-CA', {
        timeZone: 'Asia/Yangon',
      }).format(new Date(r.created_at)),
      rowPaymentDate: r.payment_date,
      rowSourceEntryId: r.source_entry_id ?? null,
      lockedMonths,
      todayYmd,
    })
    if (lockReason) {
      return (
        <span className="inline-flex items-center gap-1.5 rounded-full border border-sky-200/70 bg-sky-50/80 px-2.5 py-1 text-xs text-slate-600 dark:border-sky-300/15 dark:bg-slate-800/70 dark:text-slate-400">
          <Lock className="h-3.5 w-3.5 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
          <span>ပိတ်ထား · {lockReason}</span>
        </span>
      )
    }
    return (
      <div className="flex gap-2">
        <button
          type="button"
          onClick={() => startEdit(r)}
          className="inline-flex min-h-[44px] items-center gap-1.5 rounded-xl border border-sky-200/80 bg-sky-50/80 px-3.5 font-medium text-sky-700 transition hover:bg-sky-100/80 active:scale-[0.98] dark:border-sky-400/20 dark:bg-sky-950/40 dark:text-sky-300 dark:hover:bg-sky-900/50"
        >
          <Pencil className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
          <span>ပြင်ရန်</span>
        </button>
        <button
          type="button"
          onClick={() => {
            setEditId(null)
            setEditConfirming(false)
            setConfirmId(r.id)
            setDeleteReason('')
            setRowMsg(null)
          }}
          className="inline-flex min-h-[44px] items-center gap-1.5 rounded-xl border border-red-200/80 bg-red-50/80 px-3.5 font-medium text-red-600 transition hover:bg-red-100/80 active:scale-[0.98] dark:border-red-500/25 dark:bg-red-950/40 dark:text-red-400 dark:hover:bg-red-900/50"
        >
          <Trash2 className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
          <span>ဖျက်ရန်</span>
        </button>
      </div>
    )
  }

  function rowPanel(r: PaymentRow) {
    if (
      !canWrite ||
      r.id.startsWith('entry:') ||
      r.source_entry_id ||
      !canEditRow(r) ||
      !isTodayYangon(r.created_at)
    ) {
      return null
    }
    const sibling = findPairSibling(rows, r)

    if (confirmId === r.id) {
      return (
        <div className="space-y-2 rounded-2xl border border-red-200/90 bg-red-50/75 p-3.5 backdrop-blur-md dark:border-red-500/30 dark:bg-red-950/30">
          {sibling && (
            <p className="flex items-start gap-2 rounded-xl border border-amber-300/80 bg-amber-50/90 px-2.5 py-2 text-xs font-medium text-amber-900 dark:border-amber-500/35 dark:bg-amber-950/45 dark:text-amber-200">
              <AlertTriangle className="mt-1 h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
              <span>{formatSiblingWarning(sibling)}</span>
            </p>
          )}
          <input
            value={deleteReason}
            onChange={(e) => setDeleteReason(e.target.value)}
            placeholder="ဖျက်ရသည့် အကြောင်းအရင်း (လိုအပ်)"
            className={inputCls}
          />
          {rowMsg && (
            <p className="text-sm text-red-600 dark:text-red-400" role="alert">
              {rowMsg}
            </p>
          )}
          <div className="flex flex-wrap gap-2">
            <DangerButton size="sm" onClick={() => onDelete(r)} disabled={busy}>
              သေချာပါတယ်, ဖျက်မည်
            </DangerButton>
            <SecondaryButton
              size="sm"
              onClick={() => {
                setConfirmId(null)
                setDeleteReason('')
                setRowMsg(null)
              }}
            >
              မဖျက်တော့ပါ
            </SecondaryButton>
          </div>
        </div>
      )
    }

    if (editId === r.id) {
      const editReceiverOptions =
        eReceivedBy && !receiverOptions.some((o) => o.id === eReceivedBy)
          ? [
              ...receiverOptions,
              {
                id: eReceivedBy,
                name: directory?.nameOf.get(eReceivedBy) ?? 'အခြား ဝန်ထမ်း',
                active: false,
              },
            ]
          : receiverOptions
      const receiverLabel = (id: string | null) =>
        id
          ? (editReceiverOptions.find((o) => o.id === id)?.name ??
            directory?.nameOf.get(id) ??
            'အခြား ဝန်ထမ်း')
          : '—'
      const origRecId = r.received_by ?? r.created_by ?? ''
      const eAmountNum = parseMoneyInt(eAmount)
      const editResultingBal = computePaymentEditResultingBalance(
        editBalance,
        r.amount,
        eAmountNum,
      )
      const editDebtBeforeRow =
        editBalance !== null ? editBalance + r.amount : null
      const abnormalEdit = checkAbnormalPayment({
        amount: eAmountNum,
        currentDebt: editDebtBeforeRow,
      })
      const editDiff = buildEditDiff([
        {
          label: 'လက်ခံသူ',
          before: origRecId,
          after: eReceivedBy,
          format: (v) => receiverLabel(String(v || '') || null),
        },
        {
          label: 'ပမာဏ',
          before: r.amount,
          after: eAmountNum,
          format: (v) => formatMMK(Number(v) || 0),
        },
        {
          label: 'နည်းလမ်း',
          before: r.method,
          after: eMethod,
          format: (v) => PAYMENT_METHOD_LABELS[String(v)] ?? String(v ?? '—'),
        },
        {
          label: 'မှတ်ချက်',
          before: r.notes ?? '',
          after: eNotes.trim(),
        },
      ])
      return (
        <div className="glass-surface space-y-2.5 rounded-2xl border p-3.5">
          <div className="flex flex-wrap items-baseline justify-between gap-1">
            <div className="font-semibold">
              မှတ်တမ်း ပြင်ရန်
              {kindChip(r)}
            </div>
            <div className="text-xs text-slate-600 dark:text-slate-400">
              ကိုယ်စားလှယ်: {displayAgent(r)} (ပြောင်း၍ မရပါ)
            </div>
          </div>
          {sibling && (
            <p className="flex items-start gap-2 rounded-xl border border-amber-300/80 bg-amber-50/90 px-2.5 py-2 text-xs font-medium text-amber-900 dark:border-amber-500/35 dark:bg-amber-950/45 dark:text-amber-200">
              <AlertTriangle className="mt-1 h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
              <span>{formatSiblingWarning(sibling)}</span>
            </p>
          )}
          <Field label="လက်ခံသူ">
            <select
              value={eReceivedBy}
              onChange={(e) => {
                setEReceivedBy(e.target.value)
                setEditConfirming(false)
              }}
              className={inputCls}
            >
              {editReceiverOptions.map((o) => (
                <option key={o.id} value={o.id}>
                  {o.name}
                </option>
              ))}
            </select>
          </Field>
          <Field label="ပမာဏ (ကျပ်)">
            <MoneyInput
              value={eAmount}
              onValueChange={(digits) => {
                setEAmount(digits)
                setEditConfirming(false)
              }}
              className={inputCls}
            />
          </Field>
          <Field label="နည်းလမ်း">
            <select
              value={eMethod}
              onChange={(e) => {
                setEMethod(e.target.value)
                setEditConfirming(false)
              }}
              className={inputCls}
            >
              <option value="cash">ငွေသား</option>
              <option value="kbzpay">KBZPay</option>
              <option value="wavepay">WavePay</option>
              <option value="bank">ဘဏ်</option>
            </select>
          </Field>
          {/* U6 (P10): Resulting-balance preview on edit */}
          {editBalanceLoading ? (
            <p className="text-xs text-slate-600 dark:text-slate-400">
              လက်ကျန် စစ်ဆေးနေပါတယ်…
            </p>
          ) : editResultingBal !== null && eAmountNum > 0 ? (
            <p
              className={`text-xs font-medium tabular-nums ${
                editResultingBal > 0 ? 'text-red-600 dark:text-red-400' : ''
              }`}
            >
              {editResultingBal > 0
                ? `ပြင်ပြီးရင်: ကြွေးကျန် ${formatMMK(editResultingBal)} ကျန်ပါမယ်`
                : editResultingBal < 0
                  ? `ပြင်ပြီးရင်: ပိုပေးထားငွေ ${formatMMK(-editResultingBal)} ဖြစ်ပါမယ်`
                  : 'ပြင်ပြီးရင်: ကြွေးဟောင်း အကုန် ရှင်းပါမယ်'}
            </p>
          ) : null}
          {abnormalEdit.abnormal && abnormalEdit.message && (
            <p className="flex items-start gap-2 rounded-xl border border-amber-300/80 bg-amber-50/90 px-2.5 py-2 text-xs font-medium text-amber-900 dark:border-amber-500/35 dark:bg-amber-950/45 dark:text-amber-200">
              <AlertTriangle className="mt-1 h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
              <span>{abnormalEdit.message}</span>
            </p>
          )}
          <input
            value={eNotes}
            onChange={(e) => {
              setENotes(e.target.value)
              setEditConfirming(false)
            }}
            placeholder="မှတ်ချက် (ရှိလျှင်)"
            className={inputCls}
          />
          <Field label="ပြင်ရသည့် အကြောင်းရင်း">
            <input
              value={eReason}
              onChange={(e) => {
                setEReason(e.target.value)
                setEditConfirming(false)
              }}
              placeholder="ပြင်ရသည့် အကြောင်းအရင်း (လိုအပ်)"
              className={inputCls}
            />
          </Field>
          <div className="rounded-xl border border-sky-200/70 bg-white/80 px-3 py-2 text-xs dark:border-sky-300/15 dark:bg-slate-900/70">
            {editDiff.length === 0 ? (
              <span className="text-slate-600 dark:text-slate-400">ပြောင်းလဲမှု မရှိပါ</span>
            ) : (
              <ul className="space-y-1.5 tabular-nums">
                {editDiff.map((d) => (
                  <li key={d.label}>
                    <span className="font-medium">{d.label}:</span> {d.before} → {d.after}
                  </li>
                ))}
              </ul>
            )}
          </div>
          {rowMsg && (
            <p className="text-sm text-red-600 dark:text-red-400" role="alert">
              {rowMsg}
            </p>
          )}
          {editConfirming ? (
            <div className="glass-amber space-y-2 rounded-2xl border-2 border-amber-400/80 p-3.5 text-xs dark:border-amber-500/50">
              <div className="flex items-start gap-2 font-bold">
                <AlertTriangle className="mt-1 h-4 w-4 shrink-0 text-amber-700 dark:text-amber-300" strokeWidth={ICON_STROKE} aria-hidden="true" />
                <span>ပုံမှန်မဟုတ်သော ပမာဏ ဖြစ်နေပါသည် — သေချာပါသလား?</span>
              </div>
              {abnormalEdit.message && <p>{abnormalEdit.message}</p>}
              <div className="flex flex-wrap gap-2">
                <PrimaryButton
                  size="sm"
                  onClick={() => saveEdit(r, true)}
                  disabled={busy}
                >
                  အတည်ပြုပြီး သိမ်းမည်
                </PrimaryButton>
                <SecondaryButton
                  size="sm"
                  onClick={() => setEditConfirming(false)}
                >
                  ပြန်ပြင်မည်
                </SecondaryButton>
              </div>
            </div>
          ) : (
            <div className="flex flex-wrap gap-2">
              <PrimaryButton
                size="sm"
                onClick={() => saveEdit(r)}
                disabled={busy || editDiff.length === 0}
              >
                သိမ်းမည်
              </PrimaryButton>
              <SecondaryButton
                size="sm"
                onClick={() => {
                  setEditId(null)
                  setEditConfirming(false)
                  setRowMsg(null)
                }}
              >
                မလုပ်တော့ပါ
              </SecondaryButton>
            </div>
          )}
        </div>
      )
    }
    return null
  }

  const pendingQueueCount = queuedItems.filter((q) => q.status === 'pending').length
  const blockedQueueItems = queuedItems.filter((q) => q.status === 'blocked')

  const thCls = 'px-3 py-3 font-medium'
  const tdCls = 'px-3 py-3 tabular-nums'

  return (
    <div className="space-y-4 lg:space-y-6">
      <PageHeader
        title={isAgent ? 'ငွေပေးချေမှုများ' : 'ငွေကောက်ခံမှုများ'}
        subtitle={
          isAgent
            ? 'ကျွန်ုပ်၏ ပေးချေငွေ မှတ်တမ်းများ'
            : 'ကိုယ်စားလှယ်များထံမှ ကြွေးကောက် လက်ခံငွေ မှတ်ရန်'
        }
      />

      {refError && (
        <Banner
          tone="red"
          action={
            <SecondaryButton size="sm" onClick={loadRefs}>
              ပြန်စမ်းပါ
            </SecondaryButton>
          }
        >
          <span role="alert">{refError}</span>
        </Banner>
      )}

      {canWrite && pendingQueueCount > 0 && (
        <Banner
          tone="amber"
          action={
            <SecondaryButton
              size="sm"
              disabled={flushingQueue}
              onClick={() => flushQueue(false)}
            >
              {flushingQueue ? 'တင်နေပါတယ်…' : 'အခု တင်မည်'}
            </SecondaryButton>
          }
        >
          <span className="inline-flex items-start gap-2">
            <Clock className="mt-1 h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
            <span>အော့ဖ်လိုင်း ငွေကောက်ခံမှု {pendingQueueCount} ခု တင်ရန် ကျန်နေပါတယ်</span>
          </span>
        </Banner>
      )}

      {canWrite && blockedQueueItems.length > 0 && (
        <div className="space-y-2 rounded-2xl border border-red-200/90 bg-red-50/75 p-3.5 text-sm backdrop-blur-md dark:border-red-500/30 dark:bg-red-950/30">
          <div className="flex items-center gap-2 font-semibold text-red-700 dark:text-red-300">
            <AlertTriangle className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
            <span>တင်မရသေးသော ငွေကောက်ခံမှုများ ({blockedQueueItems.length})</span>
          </div>
          <ul className="space-y-2">
            {blockedQueueItems.map((q) => (
              <li
                key={q.id}
                className="glass-surface rounded-xl border border-red-200/80 p-3 dark:border-red-500/30"
              >
                <div className="flex flex-wrap items-center justify-between gap-2">
                  <span className="font-semibold">
                    {q.agent_name ?? agentName(q.payload.agent_id)}
                  </span>
                  <span className="font-bold tabular-nums">
                    {formatMMK(q.payload.amount)}
                  </span>
                </div>
                <div className="mt-1 text-xs text-slate-600 dark:text-slate-400">
                  {q.payload.payment_date} ·{' '}
                  {PAYMENT_METHOD_LABELS[q.payload.method] ?? q.payload.method}
                </div>
                {q.blocked_reason && (
                  <p className="mt-1 text-xs text-red-600 dark:text-red-400">
                    {q.blocked_reason}
                  </p>
                )}
                <div className="mt-2 flex flex-wrap gap-2">
                  {q.blocked_code === 'duplicate_suspected' ? (
                    <PrimaryButton
                      size="sm"
                      disabled={flushingQueue}
                      onClick={() => {
                        if (!userId) return
                        markPaymentForceRetry(q.id, userId)
                        refreshQueue()
                        flushQueue(false)
                      }}
                    >
                      ထပ်ထည့်မည်
                    </PrimaryButton>
                  ) : (
                    <SecondaryButton
                      size="sm"
                      disabled={flushingQueue}
                      onClick={() => {
                        if (!userId) return
                        markPaymentPending(q.id, userId)
                        refreshQueue()
                        flushQueue(false)
                      }}
                    >
                      ပြန်တင်မည်
                    </SecondaryButton>
                  )}
                  <DangerButton
                    size="sm"
                    disabled={flushingQueue}
                    onClick={() => {
                      if (!userId) return
                      dismissBlockedPayment(q.id, userId)
                      refreshQueue()
                    }}
                  >
                    ဖယ်ရှားမည်
                  </DangerButton>
                </div>
              </li>
            ))}
          </ul>
        </div>
      )}

      {canWrite && saveNotice && (
        <Banner
          tone="brand"
          action={
            <SecondaryButton size="sm" onClick={() => setSaveNotice(null)} className="shrink-0">
              ပိတ်မည်
            </SecondaryButton>
          }
        >
          <span className="inline-flex items-start gap-2">
            <CheckCircle2 className="mt-1 h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
            <span>{saveNotice}</span>
          </span>
        </Banner>
      )}

      {canWrite && (
        <div
          role="tablist"
          aria-label="မြင်ကွင်း ရွေးရန်"
          className="glass-surface grid grid-cols-2 gap-1 rounded-2xl border p-1 md:hidden"
        >
          <button
            type="button"
            role="tab"
            aria-selected={mobileTab === 'new'}
            onClick={() => setMobileTab('new')}
            className={`inline-flex min-h-[44px] items-center justify-center gap-1.5 rounded-xl px-3 text-sm font-semibold transition active:scale-[0.98] ${
              mobileTab === 'new'
                ? 'brand-gradient text-white shadow-sm'
                : 'text-slate-700 hover:bg-sky-50/70 dark:text-slate-200 dark:hover:bg-slate-800/60'
            }`}
          >
            <Plus className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
            <span>အသစ်သွင်း</span>
          </button>
          <button
            type="button"
            role="tab"
            aria-selected={mobileTab === 'list'}
            onClick={() => setMobileTab('list')}
            className={`inline-flex min-h-[44px] items-center justify-center gap-1.5 rounded-xl px-3 text-sm font-semibold transition active:scale-[0.98] ${
              mobileTab === 'list'
                ? 'brand-gradient text-white shadow-sm'
                : 'text-slate-700 hover:bg-sky-50/70 dark:text-slate-200 dark:hover:bg-slate-800/60'
            }`}
          >
            <Clock className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
            <span className="tabular-nums">မှတ်တမ်း ({rows.length.toLocaleString('en-US')})</span>
          </button>
        </div>
      )}

      {canWrite && (
        <form
          onSubmit={onAdd}
          className={`${cardCls} space-y-3 p-4 lg:p-5 ${mobileTab === 'new' ? '' : 'hidden md:block'}`}
        >
          <div className="flex items-center gap-2 text-base font-semibold">
            <Banknote className="h-5 w-5 shrink-0 text-sky-600 dark:text-sky-400" strokeWidth={ICON_STROKE} aria-hidden="true" />
            <span>ကောက်ခံမှုအသစ်</span>
          </div>
          {isOwner && (
            <Field label="ရက်စွဲ">
              <input
                type="date"
                value={payDate}
                max={todayYmd}
                onChange={(e) => {
                  setPayDate(e.target.value)
                  setConfirming(false)
                  resetDraftKey()
                }}
                className={inputCls}
              />
            </Field>
          )}
          {backdateBanner && (
            <Banner tone="amber">
              <span className="inline-flex items-start gap-2">
                <AlertTriangle className="mt-1 h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                <span>{backdateBanner}</span>
              </span>
            </Banner>
          )}

          {/* U10 (P15): Agent filter + sorted code · name dropdown incl. paused (နားထား) */}
          <Field label="ကိုယ်စားလှယ်">
            <div className="relative mb-2">
              <Search
                className="pointer-events-none absolute top-1/2 left-3.5 h-4 w-4 -translate-y-1/2 text-slate-400 dark:text-slate-500"
                strokeWidth={ICON_STROKE}
                aria-hidden="true"
              />
              <input
                type="search"
                value={agentQuery}
                onChange={(e) => setAgentQuery(e.target.value)}
                placeholder="ကုဒ် သို့မဟုတ် အမည် ရှာရန်…"
                className={`${inputCls} pl-10`}
              />
            </div>
            <select
              value={agentId}
              onChange={(e) => {
                setAgentId(e.target.value)
                setConfirming(false)
                resetDraftKey()
              }}
              required
              className={inputCls}
            >
              <option value="">ကိုယ်စားလှယ် ရွေးပါ</option>
              {pickerAgentsWithSelected.map((a) => (
                <option key={a.id} value={a.id}>
                  {formatPaymentAgentOptionLabel(a)}
                </option>
              ))}
            </select>
            {agentId && balanceState === 'loading' && (
              <span className="mt-1 block text-xs text-slate-600 dark:text-slate-400">
                လက်ကျန် စစ်ဆေးနေပါတယ်…
              </span>
            )}
            {agentId && balanceState === 'error' && (
              <div className="mt-1 flex items-center gap-2 text-xs text-red-600 dark:text-red-400">
                <span>လက်ကျန် ဖတ်မရပါ</span>
                <button
                  type="button"
                  onClick={() => setBalanceTick((t) => t + 1)}
                  className="underline font-medium"
                >
                  ပြန်စမ်းပါ
                </button>
              </div>
            )}
            {agentBalance !== null && agentBalance > 0 && (
              <span className="mt-1 block text-xs font-medium text-red-600 dark:text-red-400">
                ကြွေးဟောင်း: {formatMMK(agentBalance)} ရှိပါတယ်
              </span>
            )}
            {agentBalance !== null && agentBalance < 0 && (
              <span className="mt-1 block text-xs font-medium">
                ပိုပေးထားငွေ: {formatMMK(-agentBalance)} ရှိပါတယ်
              </span>
            )}
          </Field>

          {/* U7 (P11): Soft delivery-cash guard when agent already has delivery today */}
          {hasDeliveryToday && (
            <Banner tone="amber">
              <span className="inline-flex items-start gap-2">
                <AlertTriangle className="mt-1 h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                <span>ဒီနေ့ ရေပို့ မှတ်တမ်း ရှိပါတယ် — ရေဖိုး ငွေကို ပို့ဆောင်မှုများ မှာပဲ ထည့်ပါ</span>
              </span>
            </Banner>
          )}

          {/* U7 (P11): Receiver highlight + explicit non-self warning */}
          <Field label="လက်ခံသူ">
            <select
              value={chosenReceiverId}
              onChange={(e) => {
                setReceivedBy(e.target.value)
                setConfirming(false)
                resetDraftKey()
              }}
              className={`${inputCls} ${
                receiverDiffersFromMe
                  ? 'border-amber-500 bg-amber-50/70 ring-1 ring-amber-400 dark:border-amber-600 dark:bg-amber-950/30'
                  : ''
              }`}
            >
              {receiverOptions.map((o) => (
                <option key={o.id} value={o.id}>
                  {o.name}
                </option>
              ))}
            </select>
            {receiverDiffersFromMe && (
              <span className="mt-1 block text-xs font-semibold text-amber-800 dark:text-amber-300">
                လက်ခံသူ: {chosenReceiverName} (သင် မဟုတ်ပါ)
              </span>
            )}
          </Field>

          {/* U14 (P20): Amount gets its own full-width row with caret-preserving MoneyInput */}
          <Field label="ပမာဏ (ကျပ်)">
            <MoneyInput
              value={amount}
              onValueChange={(digits) => {
                setAmount(digits)
                setConfirming(false)
                resetDraftKey()
              }}
              required
              className={inputCls}
            />
          </Field>
          <Field label="နည်းလမ်း">
            <select
              value={method}
              onChange={(e) => {
                setMethod(e.target.value)
                setConfirming(false)
                resetDraftKey()
              }}
              className={inputCls}
            >
              <option value="cash">ငွေသား</option>
              <option value="kbzpay">KBZPay</option>
              <option value="wavepay">WavePay</option>
              <option value="bank">ဘဏ်</option>
            </select>
          </Field>

          {/* Live result sentence (U3/P4 + U15/P21) */}
          {agentId !== '' && amountNum > 0 && paySplit !== null && (
            <p
              className={`text-sm font-medium tabular-nums ${
                paySplit.resultingBalance > 0 ? 'text-red-600 dark:text-red-400' : ''
              }`}
            >
              {formatPaymentResultSentence({
                prefix: 'သိမ်းပြီးရင်',
                debtPart: paySplit.debtPart,
                resultingBalance: paySplit.resultingBalance,
              })}
            </p>
          )}

          <input
            value={notes}
            onChange={(e) => {
              setNotes(e.target.value)
              setConfirming(false)
              resetDraftKey()
            }}
            placeholder="မှတ်ချက် (ရှိလျှင်)"
            className={inputCls}
          />

          {msg && (
            <p className="text-sm text-red-600 dark:text-red-400" role="alert">
              {msg}
            </p>
          )}

          {!confirming && (
            <div className="max-md:sticky max-md:bottom-[calc(5.25rem_+_env(safe-area-inset-bottom))] max-md:z-10">
              <div className="glass-surface-strong rounded-2xl border p-2 shadow-pop md:contents">
                <PrimaryButton type="submit" disabled={busy || amountNum <= 0} className="w-full">
                  သိမ်းရန်
                </PrimaryButton>
              </div>
            </div>
          )}

          {confirming && agentId && amountNum > 0 && (
            <div
              ref={confirmPanelRef}
              className="glass-amber space-y-2 rounded-2xl border-2 border-amber-400/80 p-4 text-sm dark:border-amber-500/50"
            >
              <div className="text-base font-bold">သိမ်းမည့် အချက်အလက် စစ်ဆေးပါ</div>
              {/* U9 (P8): Print amount ONCE (formatMMK only) + effective date */}
              <p className="leading-relaxed">
                <span className="font-semibold">{agentName(agentId)}</span> ထံမှ{' '}
                <span className="font-bold tabular-nums">{formatMMK(amountNum)}</span> ကို{' '}
                {PAYMENT_METHOD_LABELS[method] ?? method} ဖြင့်{' '}
                <span className="font-semibold">{chosenReceiverName}</span>{' '}
                လက်ခံမှတ်တမ်းတင်ပါမည်။
              </p>
              <p className="text-xs opacity-80 tabular-nums">ရက်စွဲ: {effectivePayDate}</p>
              {receiverDiffersFromMe && (
                <p className="rounded-xl border border-amber-400/80 bg-amber-100/80 px-2.5 py-2 text-xs font-semibold text-amber-900 dark:border-amber-600/60 dark:bg-amber-950/60 dark:text-amber-200">
                  လက်ခံသူ: {chosenReceiverName} (သင် မဟုတ်ပါ)
                </p>
              )}
              {dupChecking && (
                <p className="text-xs text-slate-600 dark:text-slate-400">
                  ထပ်နေခြင်း ရှိမရှိ စစ်ဆေးနေပါတယ်…
                </p>
              )}
              {dupWarning && (
                <p className="flex items-start gap-2 rounded-xl border border-amber-400/80 bg-amber-100/80 px-2.5 py-2 text-xs font-semibold text-amber-900 dark:border-amber-600/60 dark:bg-amber-950/60 dark:text-amber-200">
                  <AlertTriangle className="mt-1 h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                  <span>{dupWarning}</span>
                </p>
              )}
              {abnormalCreate.abnormal && abnormalCreate.message && (
                <p className="flex items-start gap-2 rounded-xl border border-red-300/90 bg-red-50/90 px-2.5 py-2 text-xs font-semibold text-red-700 dark:border-red-500/40 dark:bg-red-950/50 dark:text-red-300">
                  <AlertTriangle className="mt-1 h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                  <span>{abnormalCreate.message}</span>
                </p>
              )}
              {/* U3 (P4): Fail-closed when agentBalance === null */}
              {agentBalance === null ? (
                <div className="flex flex-wrap items-center justify-between gap-2 rounded-xl border border-red-300/90 bg-red-50/90 px-3 py-2 text-xs text-red-700 dark:border-red-500/40 dark:bg-red-950/40 dark:text-red-300">
                  <span>
                    {balanceState === 'loading'
                      ? 'လက်ကျန် စစ်ဆေးနေပါတယ်… ခဏစောင့်ပါ'
                      : 'ကိုယ်စားလှယ် လက်ကျန် ဖတ်မရပါ — အတည်ပြု၍ မရသေးပါ'}
                  </span>
                  {balanceState === 'error' && (
                    <SecondaryButton
                      size="sm"
                      onClick={() => setBalanceTick((t) => t + 1)}
                    >
                      ပြန်စမ်းပါ
                    </SecondaryButton>
                  )}
                </div>
              ) : (
                paySplit && (
                  <p
                    className={`font-semibold tabular-nums ${
                      paySplit.resultingBalance > 0 ? 'text-red-600 dark:text-red-400' : ''
                    }`}
                  >
                    {formatPaymentResultSentence({
                      prefix: 'လက်ကျန်',
                      debtPart: paySplit.debtPart,
                      resultingBalance: paySplit.resultingBalance,
                    })}
                  </p>
                )
              )}
              <div className="flex gap-2 pt-1">
                <PrimaryButton
                  disabled={busy || agentBalance === null}
                  onClick={doInsert}
                  className="flex-1"
                >
                  အတည်ပြုမည်
                </PrimaryButton>
                <SecondaryButton onClick={() => setConfirming(false)}>
                  ပြန်ပြင်မည်
                </SecondaryButton>
              </div>
            </div>
          )}
        </form>
      )}

      <div className={`space-y-4 ${canWrite && mobileTab === 'new' ? 'hidden md:block' : ''}`}>
        {/* U14 / U16: Today toggle + Month filter (no next-month slot) */}
        <div className="flex flex-wrap items-center gap-2">
          <button
            type="button"
            onClick={() => {
              setTodayOnly((v) => !v)
              setShown(200)
            }}
            aria-pressed={todayOnly}
            className={`inline-flex min-h-[44px] items-center gap-1.5 rounded-xl border px-3.5 text-sm font-medium transition active:scale-[0.98] ${
              todayOnly
                ? 'brand-gradient border-transparent text-white shadow-sm'
                : 'glass-surface text-slate-700 hover:bg-sky-50/70 dark:text-slate-200 dark:hover:bg-slate-800/60'
            }`}
          >
            <Clock className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
            <span>ယနေ့</span>
          </button>
          <select
            value={monthFilter}
            onChange={(e) => {
              setTodayOnly(false)
              setMonthFilter(e.target.value)
              setShown(200)
            }}
            className={`${inputCls} w-auto`}
            aria-label="လ ရွေးရန်"
          >
            {monthOpts.map((o) => (
              <option key={o.value} value={o.value}>
                {o.label}
              </option>
            ))}
          </select>
          <span className="text-sm text-slate-600 dark:text-slate-400">{rows.length} ခု</span>
        </div>

        {/* U16 (P22): Totals strip for the current filter */}
        {!loading && !loadError && rows.length > 0 && (
          <div className="glass-brand flex flex-wrap items-center gap-x-2 gap-y-1 rounded-2xl border px-4 py-3 text-sm font-medium tabular-nums">
            <Banknote className="h-4 w-4 shrink-0 text-sky-600 dark:text-sky-400" strokeWidth={ICON_STROKE} aria-hidden="true" />
            <span>
              စုစုပေါင်း {listTotals.count} ခု · {formatMMK(listTotals.total)}
            </span>
            <span className="text-xs font-normal text-slate-700 dark:text-slate-300">
              (ငွေသား {formatMMK(listTotals.cash)} · ဒစ်ဂျစ်တယ် {formatMMK(listTotals.digital)})
            </span>
          </div>
        )}

        {canWrite && (
          <p className="text-xs text-slate-600 dark:text-slate-400">
            ပြင်/ဖျက် လုပ်ခွင့်က ထည့်သွင်းသည့် နေ့ တစ်နေ့တည်းသာ ရပါမယ် (ပိုင်ရှင် အပါအဝင် အားလုံး)။
          </p>
        )}

        {loadError ? (
          <Banner
            tone="red"
            action={
              <SecondaryButton size="sm" onClick={loadPayments}>
                ပြန်စမ်းပါ
              </SecondaryButton>
            }
          >
            <span role="alert">{loadError}</span>
          </Banner>
        ) : loading ? (
          <LoadingState />
        ) : rows.length === 0 ? (
          <EmptyState
            text={
              todayOnly
                ? 'ယနေ့ မှတ်တမ်း မရှိသေးပါ'
                : monthFilter === 'all'
                  ? 'မှတ်တမ်း မရှိသေးပါ'
                  : 'ရွေးထားသော လတွင် မှတ်တမ်း မရှိပါ'
            }
          />
        ) : (
          <>
            {/* Phone / tablet: one card per record. */}
            <ul className="space-y-3 lg:hidden">
              {visibleRows.map((r) => {
                const timeStr = formatTime12hYangon(r.created_at)
                return (
                  <li key={r.id} className={`${cardCls} p-3.5`}>
                    <div className="flex items-start justify-between gap-2">
                      <div className="font-semibold">
                        {displayAgent(r)}
                        {kindChip(r)}
                        {!isAgent && linkedBadge(r)}
                      </div>
                      <div className="shrink-0 font-bold tabular-nums">{formatMMK(r.amount)}</div>
                    </div>
                    {isAgent && r.visitSplit && (
                      <div className="mt-1 text-xs font-medium text-brand-700 tabular-nums dark:text-brand-300">
                        {formatAgentVisitSplit(r.visitSplit)}
                      </div>
                    )}
                    <div className="mt-1.5 flex flex-wrap items-center gap-x-2 gap-y-1 text-sm text-slate-600 dark:text-slate-400">
                      {methodBadge(r.method)}
                      <span className="tabular-nums">
                        {r.payment_date}
                        {timeStr ? ` · ${timeStr}` : ''}
                        {directory && receiverName(directory, r)
                          ? ` · လက်ခံသူ: ${receiverName(directory, r)}`
                          : ''}
                        {r.notes ? ` · ${r.notes}` : ''}
                      </span>
                    </div>
                    <div className="mt-2.5 empty:hidden">{rowButtons(r)}</div>
                    <div className="mt-2.5 empty:hidden">{rowPanel(r)}</div>
                  </li>
                )
              })}
            </ul>

            {/* Desktop: table. */}
            <div className={`${cardCls} hidden overflow-x-auto lg:block`}>
              <table className="w-full min-w-[760px] text-sm">
                <thead>
                  <tr className="border-b border-sky-200/70 bg-sky-50/70 text-left text-slate-600 dark:border-sky-300/15 dark:bg-slate-800/55 dark:text-slate-300">
                    <th className={`${thCls} pl-4`}>ကိုယ်စားလှယ်</th>
                    <th className={thCls}>ရက်စွဲ</th>
                    <th className={thCls}>နည်းလမ်း</th>
                    <th className={`${thCls} text-right`}>ပမာဏ (ကျပ်)</th>
                    <th className={`${thCls} pr-4`}>
                      <span className="sr-only">လုပ်ဆောင်ချက်</span>
                    </th>
                  </tr>
                </thead>
                <tbody>
                  {visibleRows.map((r) => {
                    const panel = rowPanel(r)
                    const timeStr = formatTime12hYangon(r.created_at)
                    return (
                      <Fragment key={r.id}>
                        <tr className="border-b border-sky-100/80 align-top last:border-0 dark:border-sky-300/10">
                          <td className="px-3 py-3 pl-4">
                            <div className="font-medium">
                              {displayAgent(r)}
                              {kindChip(r)}
                              {!isAgent && linkedBadge(r)}
                            </div>
                            {isAgent && r.visitSplit && (
                              <div className="mt-1 text-xs font-medium text-brand-700 tabular-nums dark:text-brand-300">
                                {formatAgentVisitSplit(r.visitSplit)}
                              </div>
                            )}
                            {directory && receiverName(directory, r) && (
                              <div className="mt-1 text-xs text-slate-600 dark:text-slate-400">
                                လက်ခံသူ: {receiverName(directory, r)}
                              </div>
                            )}
                            {r.notes && (
                              <div className="mt-1 text-xs text-slate-600 dark:text-slate-400">
                                {r.notes}
                              </div>
                            )}
                          </td>
                          <td className={`${tdCls} whitespace-nowrap`}>
                            <div>{r.payment_date}</div>
                            {timeStr && (
                              <div className="mt-1 text-xs text-slate-600 dark:text-slate-400">
                                {timeStr}
                              </div>
                            )}
                          </td>
                          <td className="px-3 py-3">{methodBadge(r.method)}</td>
                          <td className={`${tdCls} text-right font-semibold`}>
                            {formatMMK(r.amount)}
                          </td>
                          <td className="px-3 py-2 pr-4">{rowButtons(r)}</td>
                        </tr>
                        {panel && (
                          <tr className="border-b border-sky-100/80 last:border-0 dark:border-sky-300/10">
                            <td colSpan={5} className="px-4 pb-3">
                              {panel}
                            </td>
                          </tr>
                        )}
                      </Fragment>
                    )
                  })}
                </tbody>
              </table>
            </div>
            {rows.length > shown && (
              <div className="pt-1 text-center">
                <SecondaryButton size="sm" onClick={() => setShown((n) => n + 200)}>
                  ထပ်ပြမည် ({shown}/{rows.length})
                </SecondaryButton>
              </div>
            )}
          </>
        )}
      </div>
    </div>
  )
}
