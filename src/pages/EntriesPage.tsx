import { Fragment, useCallback, useEffect, useMemo, useRef, useState, type FormEvent } from 'react'
import { useAuth } from '../context/AuthContext'
import { supabase } from '../lib/supabase'
import { friendlyError } from '../lib/friendlyError'
import { fetchAll } from '../lib/fetchAll'
import {
  adoptLegacyItem,
  dismissBlockedItem,
  dismissLegacyItem,
  enqueue,
  flushQueueWithRpc,
  generateClientRequestId,
  isNetworkError,
  markItemForceRetry,
  markItemPending,
  peekAll,
  peekLegacyItems,
  type EntryInsert,
  type QueuedEntry,
} from '../lib/offlineQueue'
import {
  formatMMK,
  personName,
  todayYangon,
  type Agent,
  type DailyEntry,
} from '../lib/types'
import {
  fetchStaffDirectory,
  receiverName,
  type StaffDirectory,
} from '../lib/staffDirectory'
import { allocateCash, editBaseOutstanding, syncAutoCash } from '../lib/cashAllocation'
import {
  buildEntryPayload,
  isBottleOnlyEntry,
  transitionEntryMode,
  validateEditEntry,
  validateNewEntry,
  type EntryMode,
} from '../lib/entryMode'
import { parseMoneyInt } from '../lib/moneyInput'
import {
  applyZeroCash,
  buildEditDiff,
  checkAbnormalCash,
  checkOverReturn,
  computeDeliveryAutoFill,
  computeEntriesTotals,
  filterAgentsByQuery,
  formatAgentOptionLabel,
  formatBackdateBanner,
  formatCrossStaffDuplicateWarning,
  formatTime12hYangon,
  getEntryLockReason,
  getZeroCashDebtWarningAmount,
  resetCashAutoFill,
  sortAgentsByCode,
  summarizeLinkedPayments,
  type LinkedPaymentSplit,
} from '../lib/entrySafety'
import {
  AlertTriangle,
  Banknote,
  CheckCircle2,
  Clock,
  Lock,
  Pencil,
  Plus,
  Search,
  Trash2,
  Truck,
} from 'lucide-react'
import { ICON_STROKE, WaterBottle20LIcon } from '../components/icons'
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

// Columns fetched from daily_entries (explicit list — no select('*'), U12/E19).
const ENTRY_COLUMNS =
  'id, entry_date, agent_id, agent_name, delivered_qty, returned_qty, unit_price, amount, amount_collected, notes, created_by, received_by, created_at'

const AGENT_COLUMNS =
  'id, code, name, default_unit_price, deposit_per_bottle, credit_limit, active, closed_at, archived_at'

interface EntryRow extends Omit<DailyEntry, 'agent_id'> {
  agent_id: string | null
  agent_name: string | null
  amount_collected: number
}

const MONTH_NAMES = [
  'ဇန်နဝါရီ', 'ဖေဖော်ဝါရီ', 'မတ်', 'ဧပြီ', 'မေ', 'ဇွန်',
  'ဇူလိုင်', 'ဩဂုတ်', 'စက်တင်ဘာ', 'အောက်တိုဘာ', 'နိုဝင်ဘာ', 'ဒီဇင်ဘာ',
]

/**
 * Month filter options: "all" + every month from the 2020-01 floor through
 * the current Yangon month (no unusable next-month slot — U14/E27).
 */
function monthOptions(todayYmd: string): { value: string; label: string }[] {
  const [y, m] = todayYmd.split('-').map(Number)
  const out: { value: string; label: string }[] = [{ value: 'all', label: 'အားလုံး' }]
  let yy = y
  let mm = m
  while (yy > 2020 || (yy === 2020 && mm >= 1)) {
    out.push({
      value: `${yy}-${String(mm).padStart(2, '0')}`,
      label: `${MONTH_NAMES[mm - 1]} ${yy}`,
    })
    mm -= 1
    if (mm === 0) {
      mm = 12
      yy -= 1
    }
  }
  return out
}

/** Convert an ISO timestamp to YYYY-MM-DD in Asia/Yangon. */
function isoToYangonYmd(iso: string): string {
  const d = new Date(iso)
  if (!Number.isFinite(d.getTime())) return ''
  return new Intl.DateTimeFormat('en-CA', { timeZone: 'Asia/Yangon' }).format(d)
}

/** Rows rendered at a time in the entries list; "load more" adds another page. */
const RENDER_PAGE_SIZE = 200
/** Chunk size for `.in('source_entry_id', ids)` PostgREST queries (U3/E3). */
const LINKED_PAYMENT_CHUNK_SIZE = 400

const compactSelectCls =
  'min-h-[44px] rounded-xl border border-slate-300/85 bg-white/85 px-3 py-2 text-sm text-[#0c2338] shadow-sm outline-none transition focus:border-brand-500 focus:ring-2 focus:ring-brand-500/35 dark:border-sky-300/20 dark:bg-slate-900/70 dark:text-sky-50'

export default function EntriesPage() {
  const { profile, isPrimaryOwner, isOM, isStaffPlus } = useAuth()
  const userId = profile?.id ?? null
  const canWrite = isStaffPlus
  const isAgent = !canWrite && profile?.role === 'agent'
  const isOwner = isPrimaryOwner
  const [mobileTab, setMobileTab] = useState<'new' | 'list'>('new')

  // Live Yangon today string, refreshed on visibilitychange / focus (U18/E7).
  const [todayStr, setTodayStr] = useState(() => todayYangon())
  useEffect(() => {
    const syncToday = () => {
      const next = todayYangon()
      setTodayStr((prev) => (prev === next ? prev : next))
    }
    const onVisibility = () => {
      if (document.visibilityState === 'visible') syncToday()
    }
    document.addEventListener('visibilitychange', onVisibility)
    window.addEventListener('focus', syncToday)
    return () => {
      document.removeEventListener('visibilitychange', onVisibility)
      window.removeEventListener('focus', syncToday)
    }
  }, [])

  // Reference state (loaded on mount and explicit refresh only — U11/E20).
  const [agents, setAgents] = useState<Agent[]>([])
  const [directory, setDirectory] = useState<StaffDirectory | null>(null)
  const [heldByAgent, setHeldByAgent] = useState<Map<string, number>>(new Map())
  const [depositBottlesByAgent, setDepositBottlesByAgent] = useState<Map<string, number>>(new Map())
  const [lockedMonths, setLockedMonths] = useState<Set<string>>(new Set())
  const [refError, setRefError] = useState<string | null>(null)

  // Entries list state (entries-only refetch — U10/U11/U12).
  const [rows, setRows] = useState<EntryRow[]>([])
  const [linkedByEntry, setLinkedByEntry] = useState<Map<string, LinkedPaymentSplit>>(new Map())
  const [loading, setLoading] = useState(true)
  const [loadError, setLoadError] = useState<string | null>(null)
  const entriesSeqRef = useRef(0)

  // List filters (U14/E22/E27).
  const [todayOnly, setTodayOnly] = useState(false)
  const [monthFilter, setMonthFilter] = useState(() => todayYangon().slice(0, 7))
  const [listAgentFilter, setListAgentFilter] = useState('')
  const [renderLimit, setRenderLimit] = useState(RENDER_PAGE_SIZE)

  // Form messages & busy states.
  const [msg, setMsg] = useState<string | null>(null)
  const [rowMsg, setRowMsg] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  const [confirmId, setConfirmId] = useState<string | null>(null)
  const [deleteReason, setDeleteReason] = useState('')

  // New-entry form state.
  const [mode, setMode] = useState<EntryMode>('delivery')
  const [agentSearch, setAgentSearch] = useState('')
  const [agentId, setAgentId] = useState('')
  const [delivered, setDelivered] = useState('')
  const [returned, setReturned] = useState('')
  const [cash, setCash] = useState('')
  const [cashTouched, setCashTouched] = useState(false)
  // Draft idempotency UUID: stable across retries / offline queue, rotated after save (M2/E10b).
  const draftRequestIdRef = useRef<string>(generateClientRequestId())

  // Selected agent's live balance (U2/E2 fail-closed tracking).
  const [agentBalance, setAgentBalance] = useState<number | null>(null)
  const [balanceState, setBalanceState] = useState<'idle' | 'loading' | 'ready' | 'error'>('idle')
  const [balanceTick, setBalanceTick] = useState(0)

  // Receiver (U5/E9: resets to logged-in user after every save).
  const [receivedBy, setReceivedBy] = useState('')
  const [notes, setNotes] = useState('')
  const [confirming, setConfirming] = useState(false)
  const [dupWarning, setDupWarning] = useState<string | null>(null)
  const [entryDate, setEntryDate] = useState(() => todayYangon())
  const confirmRef = useRef<HTMLDivElement | null>(null)

  // Scroll confirmation panel into view when it opens (U15/E23).
  useEffect(() => {
    if (confirming) {
      confirmRef.current?.scrollIntoView({ behavior: 'smooth', block: 'nearest' })
    }
  }, [confirming])

  // Per-user offline queue + legacy global-key warning items (U6/E11).
  const [queuedItems, setQueuedItems] = useState<QueuedEntry[]>(() =>
    userId ? peekAll(userId) : [],
  )
  const [legacyItems, setLegacyItems] = useState<QueuedEntry[]>(() => peekLegacyItems())
  const [confirmDismissId, setConfirmDismissId] = useState<string | null>(null)
  const [saveNotice, setSaveNotice] = useState<string | null>(null)
  const [flushing, setFlushing] = useState(false)
  const flushingRef = useRef(false)

  const refreshQueueState = useCallback(() => {
    setQueuedItems(userId ? peekAll(userId) : [])
    setLegacyItems(peekLegacyItems())
  }, [userId])

  useEffect(() => {
    refreshQueueState()
  }, [refreshQueueState])

  const pendingItems = useMemo(
    () => queuedItems.filter((q) => q.status === 'pending'),
    [queuedItems],
  )
  const blockedItems = useMemo(
    () => [...queuedItems.filter((q) => q.status === 'blocked'), ...legacyItems],
    [queuedItems, legacyItems],
  )

  // Same-day inline edit state (one row at a time).
  const [editId, setEditId] = useState<string | null>(null)
  const [eDelivered, setEDelivered] = useState('')
  const [eReturned, setEReturned] = useState('')
  const [eCash, setECash] = useState('')
  const [eReceivedBy, setEReceivedBy] = useState('')
  const [eNotes, setENotes] = useState('')
  const [eReason, setEReason] = useState('')
  const [editLinkedSum, setEditLinkedSum] = useState(0)
  const [editAgentBalance, setEditAgentBalance] = useState<number | null>(null)
  const [editConfirming, setEditConfirming] = useState(false)

  // Sorted active agents for picker (U7/E12).
  const activeAgentsSorted = useMemo(
    () => sortAgentsByCode(agents.filter((a) => a.active)),
    [agents],
  )
  const filteredPickerAgents = useMemo(() => {
    const filtered = filterAgentsByQuery(activeAgentsSorted, agentSearch)
    if (agentId && !filtered.some((a) => a.id === agentId)) {
      const current = activeAgentsSorted.find((a) => a.id === agentId)
      if (current) return [current, ...filtered]
    }
    return filtered
  }, [activeAgentsSorted, agentSearch, agentId])

  const agentName = useMemo(() => {
    const m = new Map(agents.map((a) => [a.id, a.name]))
    return (id: string | null) => (id ? m.get(id) ?? '—' : '—')
  }, [agents])

  // Reference loader: mount & explicit refresh only (U11/E20).
  const loadReference = useCallback(async () => {
    setRefError(null)
    try {
      const [agRes, dir, heldRes, depRes, lockRes] = await Promise.all([
        supabase.from('agents').select(AGENT_COLUMNS).order('code').order('name'),
        fetchStaffDirectory(),
        canWrite
          ? supabase.rpc('agent_held_totals')
          : Promise.resolve({ data: null, error: null }),
        canWrite
          ? fetchAll<{ agent_id: string | null; bottles: number }>((from, to) =>
              supabase
                .from('agent_deposits')
                .select('agent_id, bottles')
                .order('id')
                .range(from, to),
            )
          : Promise.resolve([]),
        supabase.from('month_locks').select('month'),
      ])

      if (agRes.error) {
        setRefError(friendlyError(agRes.error))
      } else {
        setAgents((agRes.data ?? []) as Agent[])
      }

      setDirectory(dir)

      if (heldRes && !heldRes.error && Array.isArray(heldRes.data)) {
        const m = new Map<string, number>()
        for (const r of heldRes.data as { agent_id: string; held: number }[]) {
          m.set(r.agent_id, Number(r.held) || 0)
        }
        setHeldByAgent(m)
      } else if (heldRes?.error) {
        setRefError((prev) => prev ?? friendlyError(heldRes.error))
      }

      if (canWrite) {
        const dm = new Map<string, number>()
        for (const d of depRes) {
          if (!d.agent_id) continue
          dm.set(d.agent_id, (dm.get(d.agent_id) ?? 0) + (Number(d.bottles) || 0))
        }
        setDepositBottlesByAgent(dm)
      }

      if (!lockRes.error && Array.isArray(lockRes.data)) {
        const lm = new Set<string>()
        for (const l of lockRes.data as { month: string }[]) {
          if (l.month) lm.add(String(l.month).slice(0, 7))
        }
        setLockedMonths(lm)
      }
    } catch (err) {
      setRefError(friendlyError(err))
    }
  }, [canWrite])

  // Entries-only loader with monotonic sequence guard + error handling (U3/U10/U11/U12).
  const loadEntries = useCallback(async () => {
    const seq = ++entriesSeqRef.current
    setLoading(true)
    setLoadError(null)
    try {
      const en = await fetchAll<EntryRow>((from, to) => {
        let q = supabase.from('daily_entries').select(ENTRY_COLUMNS)
        if (todayOnly) {
          q = q.eq('entry_date', todayStr)
        } else if (monthFilter !== 'all') {
          const [y, m] = monthFilter.split('-').map(Number)
          const start = `${monthFilter}-01`
          const end =
            m === 12
              ? `${y + 1}-01-01`
              : `${y}-${String(m + 1).padStart(2, '0')}-01`
          q = q.gte('entry_date', start).lt('entry_date', end)
        }
        return q
          .order('entry_date', { ascending: false })
          .order('created_at', { ascending: false })
          .range(from, to)
      })

      if (seq !== entriesSeqRef.current) return

      // Fetch linked agent_payments in grouped .in() query (U3/E3).
      const deliveryIds = en.filter((r) => r.delivered_qty > 0).map((r) => r.id)
      const linkedRows: { source_entry_id: string | null; amount: number; kind: string }[] = []
      for (let i = 0; i < deliveryIds.length; i += LINKED_PAYMENT_CHUNK_SIZE) {
        const chunk = deliveryIds.slice(i, i + LINKED_PAYMENT_CHUNK_SIZE)
        const { data, error } = await supabase
          .from('agent_payments')
          .select('source_entry_id, amount, kind')
          .in('source_entry_id', chunk)
        if (seq !== entriesSeqRef.current) return
        if (!error && Array.isArray(data)) {
          for (const p of data) {
            linkedRows.push(p as { source_entry_id: string | null; amount: number; kind: string })
          }
        }
      }

      if (seq !== entriesSeqRef.current) return
      setRows(en)
      setLinkedByEntry(summarizeLinkedPayments(linkedRows))
    } catch (err) {
      if (seq !== entriesSeqRef.current) return
      setLoadError(friendlyError(err))
    } finally {
      if (seq === entriesSeqRef.current) {
        setLoading(false)
      }
    }
  }, [todayOnly, todayStr, monthFilter])

  useEffect(() => {
    void loadReference()
  }, [loadReference])

  useEffect(() => {
    void loadEntries()
  }, [loadEntries])

  // Keep selected agent's live balance current (fail-closed tracking — U2/E2).
  useEffect(() => {
    if (!agentId) {
      setAgentBalance(null)
      setBalanceState('idle')
      return
    }
    let cancelled = false
    setAgentBalance(null)
    setBalanceState('loading')
    void (async () => {
      try {
        const { data, error } = await supabase.rpc('agent_outstanding', { p_agent: agentId })
        if (cancelled) return
        if (!error && typeof data === 'number') {
          setAgentBalance(data)
          setBalanceState('ready')
        } else {
          setAgentBalance(null)
          setBalanceState('error')
        }
      } catch {
        if (cancelled) return
        setAgentBalance(null)
        setBalanceState('error')
      }
    })()
    return () => {
      cancelled = true
    }
  }, [agentId, balanceTick])

  // Cross-staff 15-minute duplicate check via SECURITY DEFINER RPC (M4/E10a).
  const checkRecentDuplicate = useCallback(
    async (
      candidate: {
        agent_id: string
        entry_date: string
        delivered_qty: number
        returned_qty: number
      },
      agentLabel: string,
    ): Promise<string | null> => {
      const { data, error } = await supabase.rpc('check_recent_duplicate_any', {
        p_agent_id: candidate.agent_id,
        p_entry_date: candidate.entry_date,
        p_delivered: candidate.delivered_qty,
        p_returned: candidate.returned_qty,
      })
      if (error) {
        if (isNetworkError(error)) throw error
        return null
      }
      const row = (Array.isArray(data) ? data[0] : data) as
        | { found?: boolean; created_at?: string | null; creator_display?: string | null }
        | null
        | undefined
      if (!row?.found || !row.created_at) return null
      return formatCrossStaffDuplicateWarning(
        { created_at: row.created_at, creator_display: row.creator_display ?? null },
        agentLabel,
        candidate.delivered_qty,
        candidate.returned_qty,
      )
    },
    [],
  )

  // Replay ONLY the currently signed-in user's queued entries (U6/E11).
  const flushQueue = useCallback(
    async (retryBlocked = false): Promise<void> => {
      if (!userId || flushingRef.current) return
      const current = peekAll(userId)
      const hasWork = retryBlocked
        ? current.length > 0
        : current.some((item) => item.status === 'pending')
      if (!hasWork) {
        refreshQueueState()
        return
      }
      flushingRef.current = true
      setFlushing(true)
      const res = await flushQueueWithRpc(
        async (args) => {
          const { error } = await supabase.rpc('create_entry_with_payment', args)
          return { error }
        },
        friendlyError,
        {
          userId,
          retryBlocked,
          checkDuplicate: (item) =>
            checkRecentDuplicate(
              {
                agent_id: item.payload.agent_id,
                entry_date: item.payload.entry_date,
                delivered_qty: item.payload.delivered_qty,
                returned_qty: item.payload.returned_qty,
              },
              item.agent_name || agentName(item.payload.agent_id),
            ),
        },
      )
      refreshQueueState()
      if (res.sent > 0) {
        setBalanceTick((t) => t + 1)
        await loadEntries()
      }
      flushingRef.current = false
      setFlushing(false)
    },
    [userId, refreshQueueState, loadEntries, checkRecentDuplicate, agentName],
  )

  // Auto-flush current user's queue on mount and reconnect.
  useEffect(() => {
    void flushQueue()
    const onOnline = () => {
      void flushQueue()
    }
    window.addEventListener('online', onOnline)
    return () => window.removeEventListener('online', onOnline)
  }, [flushQueue])

  // Receiver options for the form (U5/E9).
  const receiverOptions = useMemo(() => {
    const opts = directory?.active ?? []
    if (profile && !opts.some((o) => o.id === profile.id)) {
      return [{ id: profile.id, name: personName(profile), active: true }, ...opts]
    }
    return opts
  }, [directory, profile])
  const chosenReceiverId = receivedBy || profile?.id || ''
  const chosenReceiverName =
    receiverOptions.find((o) => o.id === chosenReceiverId)?.name ??
    (profile ? personName(profile) : '—')
  const receiverDiffersFromSelf =
    Boolean(userId && chosenReceiverId && chosenReceiverId !== userId)

  // Live form preview values.
  const isBottleOnly = mode === 'bottle_only'
  const selectedAgent = agents.find((a) => a.id === agentId) ?? null
  const price = selectedAgent?.default_unit_price ?? 0
  const qty = parseMoneyInt(delivered)
  const returnedQty = parseMoneyInt(returned)
  const selectedHeld = agentId ? (heldByAgent.get(agentId) ?? null) : null
  const selectedDepositBottles = agentId ? (depositBottlesByAgent.get(agentId) ?? 0) : 0
  const selectedDepositRemaining =
    selectedAgent && selectedAgent.deposit_per_bottle > 0 && selectedHeld !== null
      ? selectedDepositBottles - selectedHeld
      : null

  // Over-return warning in BOTH modes (U4/E8).
  const createOverReturn = checkOverReturn({
    currentHeld: selectedHeld,
    deliveredQty: isBottleOnly ? 0 : qty,
    returnedQty,
  })

  const due = qty * price
  // Credit-aware auto-fill (U1/E1 + U8/E13: never runs in bottle_only).
  const autoFillTarget = computeDeliveryAutoFill(due, agentBalance, mode)
  useEffect(() => {
    if (isBottleOnly) return
    setCash((prev) => syncAutoCash(prev, autoFillTarget, cashTouched))
  }, [autoFillTarget, cashTouched, isBottleOnly])

  const cashNum = parseMoneyInt(cash)
  const isCashAutoFilled = !isBottleOnly && !cashTouched && cash !== ''

  // Allocation preview ONLY when agentBalance is known (U1/E1 + U2/E2).
  const alloc =
    agentBalance !== null ? allocateCash(cashNum, due, agentBalance) : null
  const totalDue =
    agentBalance !== null ? due + Math.max(agentBalance, 0) : due
  const creditUsedToday =
    !isBottleOnly && agentBalance !== null && agentBalance < 0 && due > 0
      ? Math.min(due, -agentBalance)
      : 0
  const zeroCashDebtWarning = alloc
    ? getZeroCashDebtWarningAmount(cashNum, alloc.resultingBalance)
    : null
  const abnormalCash =
    !isBottleOnly && alloc !== null
      ? checkAbnormalCash({
          totalCash: cashNum,
          chargeToday: due,
          createsOverpayment: alloc.advance > 0,
        })
      : { abnormal: false, reasons: [], message: null }
  const effectiveEntryDate = isOwner ? entryDate || todayStr : todayStr
  const backdateBanner = isOwner ? formatBackdateBanner(effectiveEntryDate, todayStr) : null

  // Filtered rows + totals strip (U14/E22/E27).
  const visibleRows = useMemo(() => {
    if (!listAgentFilter) return rows
    return rows.filter((r) => r.agent_id === listAgentFilter)
  }, [rows, listAgentFilter])
  const displayRows = useMemo(
    () => visibleRows.slice(0, renderLimit),
    [visibleRows, renderLimit],
  )
  const listTotals = useMemo(
    () => computeEntriesTotals(visibleRows, linkedByEntry),
    [visibleRows, linkedByEntry],
  )

  const monthOpts = useMemo(() => monthOptions(todayStr), [todayStr])

  function resetDraftForm(keepNotice = true) {
    const resetCash = resetCashAutoFill(0)
    setMode('delivery')
    setAgentId('')
    setAgentSearch('')
    setDelivered('')
    setReturned('')
    setCash(resetCash.cash)
    setCashTouched(resetCash.cashTouched)
    setNotes('')
    setEntryDate(todayYangon())
    // U5/E9: always reset receiver back to the logged-in user after save.
    setReceivedBy(profile?.id ?? '')
    setConfirming(false)
    setDupWarning(null)
    // M2/E10b: rotate draft UUID only after the previous draft was saved/queued.
    draftRequestIdRef.current = generateClientRequestId()
    if (!keepNotice) setSaveNotice(null)
  }

  function onAdd(e: FormEvent) {
    e.preventDefault()
    if (busy) return
    setMsg(null)
    setDupWarning(null)
    const err = validateNewEntry({
      mode,
      agentId,
      deliveredQty: qty,
      returnedQty,
    })
    if (err) {
      setMsg(err)
      return
    }
    setConfirming(true)
  }

  async function doInsert(forceDuplicate = false) {
    if (busy) return
    // U2/E2 fail-closed guard on delivery mode.
    if (!isBottleOnly && agentBalance === null && navigator.onLine) {
      return
    }
    setBusy(true)
    setMsg(null)
    setSaveNotice(null)

    const clientReqId = draftRequestIdRef.current
    const payload: EntryInsert = buildEntryPayload({
      mode,
      entryDate: effectiveEntryDate,
      agentId,
      deliveredQty: qty,
      returnedQty,
      cashAmount: cashNum,
      notes,
      createdBy: userId,
      receivedBy: chosenReceiverId || userId,
      clientRequestId: clientReqId,
    })
    const label = selectedAgent?.name ?? agentName(payload.agent_id)
    const queueMeta = {
      agent_name: selectedAgent?.name,
      unit_price: price,
    }

    if (!navigator.onLine) {
      enqueue(payload, queueMeta, userId)
      afterQueued()
      return
    }

    if (!forceDuplicate) {
      try {
        const warning = await checkRecentDuplicate(
          {
            agent_id: payload.agent_id,
            entry_date: payload.entry_date,
            delivered_qty: payload.delivered_qty,
            returned_qty: payload.returned_qty,
          },
          label,
        )
        if (warning) {
          setDupWarning(warning)
          setBusy(false)
          return
        }
      } catch (err) {
        if (isNetworkError(err)) {
          enqueue(payload, queueMeta, userId)
          afterQueued()
          return
        }
      }
    }

    let failure: unknown = null
    let rpcData: unknown = null
    try {
      const { data, error } = await supabase.rpc('create_entry_with_payment', {
        p_agent_id: payload.agent_id,
        p_delivered_qty: payload.delivered_qty,
        p_returned_qty: payload.returned_qty,
        p_unit_price: price,
        p_total_cash: payload.amount_collected,
        p_received_by: payload.received_by ?? null,
        p_notes: payload.notes,
        p_entry_date: payload.entry_date,
        p_client_request_id: clientReqId,
      })
      failure = error
      rpcData = data
    } catch (err) {
      failure = err
    }

    if (failure) {
      if (isNetworkError(failure)) {
        // Same client_request_id is preserved in queue so server replay is idempotent (M2/E10b).
        enqueue(payload, queueMeta, userId)
        afterQueued()
        return
      }
      setMsg(friendlyError(failure))
      setConfirming(false)
      setDupWarning(null)
      setBusy(false)
      return
    }

    const res = (rpcData ?? {}) as {
      charge_today?: number
      paid_today?: number
      paid_old_debt?: number
      overpayment?: number
      new_outstanding?: number
    }
    if (isBottleOnly) {
      setSaveNotice(`သိမ်းပြီးပါပြီ — ${label} · ဗူးခွံသီးသန့် ပြန် ${returnedQty} ဗူး`)
    } else {
      const chargeToday = Number(res.charge_today ?? due)
      const paidOld = Number(res.paid_old_debt ?? 0)
      const overpay = Number(res.overpayment ?? 0)
      const newOut = Number(res.new_outstanding ?? 0)
      const parts: string[] = [
        `ယနေ့ ကျသင့်ငွေ ${formatMMK(chargeToday)}`,
        `လက်ခံငွေ ${formatMMK(cashNum)}`,
      ]
      if (paidOld > 0) parts.push(`ကြွေးဟောင်း ${formatMMK(paidOld)} ဆပ်`)
      if (overpay > 0) parts.push(`ပိုပေးထားငွေ ${formatMMK(overpay)}`)
      parts.push(
        newOut > 0
          ? `ကျန် ${formatMMK(newOut)}`
          : newOut < 0
            ? `ကျန် 0 ကျပ် (ပိုပေးထားငွေ ${formatMMK(-newOut)})`
            : 'ကျန် 0 ကျပ်',
      )
      setSaveNotice(`သိမ်းပြီးပါပြီ — ${label} · ${parts.join(' · ')}`)
    }

    // Optimistically update held bottles for this agent (avoids full reference reload — U11/E20).
    const netBottles = (isBottleOnly ? 0 : qty) - returnedQty
    if (agentId && netBottles !== 0) {
      setHeldByAgent((prev) => {
        const next = new Map(prev)
        if (next.has(agentId)) {
          next.set(agentId, (next.get(agentId) ?? 0) + netBottles)
        }
        return next
      })
    }

    resetDraftForm(true)
    setBalanceTick((t) => t + 1)
    await loadEntries()
    setBusy(false)
  }

  function afterQueued() {
    resetDraftForm(false)
    refreshQueueState()
    setMsg('အင်တာနက် မရှိသေးလို့ သိမ်းထားပါတယ် — ပြန်ချိတ်ရင် အလိုအလျောက် တင်ပေးပါမယ်')
    setBusy(false)
  }

  async function startEdit(row: EntryRow) {
    setConfirmId(null)
    setDeleteReason('')
    setMsg(null)
    setRowMsg(null)
    setEditConfirming(false)

    if (isBottleOnlyEntry(row)) {
      setEditLinkedSum(0)
      setEditAgentBalance(null)
      setEditId(row.id)
      setEDelivered('0')
      setEReturned(String(row.returned_qty))
      setECash('0')
      setEReceivedBy(row.received_by ?? row.created_by ?? userId ?? '')
      setENotes(row.notes ?? '')
      setEReason('')
      return
    }

    // M3/E4: read linked_payments_sum + agent_balance through SECURITY DEFINER
    // RPC entry_edit_context() and fail CLOSED on any error so staff can never
    // open an edit with a missing linked-cash figure.
    const { data, error } = await supabase.rpc('entry_edit_context', {
      p_entry_id: row.id,
    })
    const ctx = (Array.isArray(data) ? data[0] : data) as
      | { linked_payments_sum?: number | string; agent_balance?: number | string }
      | null
      | undefined
    if (error || !ctx) {
      setMsg(error ? friendlyError(error) : 'ပြင်ဆင်ရန် အချက်အလက် ဖတ်၍ မရပါ')
      return
    }
    const linkedSum = Number(ctx.linked_payments_sum ?? 0)
    const liveBalance = Number(ctx.agent_balance ?? 0)

    setEditLinkedSum(linkedSum)
    setEditAgentBalance(liveBalance)
    setEditId(row.id)
    setEDelivered(String(row.delivered_qty))
    setEReturned(String(row.returned_qty))
    setECash(String(row.amount_collected + linkedSum))
    setEReceivedBy(row.received_by ?? row.created_by ?? userId ?? '')
    setENotes(row.notes ?? '')
    setEReason('')
  }

  async function saveEdit(row: EntryRow, confirmed = false) {
    if (busy) return
    const bottleOnly = isBottleOnlyEntry(row)
    const reason = eReason.trim()
    const newQty = bottleOnly ? 0 : parseMoneyInt(eDelivered)
    const newReturned = parseMoneyInt(eReturned)
    const newCash = bottleOnly ? 0 : parseMoneyInt(eCash)
    const err = validateEditEntry({
      isBottleOnly: bottleOnly,
      deliveredQty: newQty,
      returnedQty: newReturned,
      reason,
    })
    if (err) {
      setRowMsg(err)
      return
    }

    // U9/E14: require confirmation when any safety warning fires on edit.
    const editHeld = row.agent_id ? (heldByAgent.get(row.agent_id) ?? null) : null
    const overRet = checkOverReturn({
      currentHeld: editHeld,
      deliveredQty: newQty,
      returnedQty: newReturned,
      prevDeliveredQty: row.delivered_qty,
      prevReturnedQty: row.returned_qty,
    })
    const newAmount = newQty * row.unit_price
    const editBase =
      !bottleOnly && editAgentBalance !== null
        ? editBaseOutstanding(editAgentBalance, row.amount, row.amount_collected, editLinkedSum)
        : null
    const editAlloc =
      editBase !== null ? allocateCash(newCash, newAmount, editBase) : null
    const editAbnormal =
      !bottleOnly && editAlloc !== null
        ? checkAbnormalCash({
            totalCash: newCash,
            chargeToday: newAmount,
            createsOverpayment: editAlloc.advance > 0,
          })
        : { abnormal: false, reasons: [], message: null }
    const editZeroCash =
      !bottleOnly && editAlloc !== null
        ? getZeroCashDebtWarningAmount(newCash, editAlloc.resultingBalance)
        : null

    const needsConfirm = overRet.over || editAbnormal.abnormal || editZeroCash !== null
    if (needsConfirm && !confirmed) {
      setRowMsg(null)
      setEditConfirming(true)
      return
    }

    setBusy(true)
    setRowMsg(null)
    const { error } = await supabase.rpc('edit_daily_entry', {
      p_entry_id: row.id,
      p_delivered_qty: newQty,
      p_returned_qty: newReturned,
      p_total_cash: newCash,
      p_received_by: eReceivedBy || null,
      p_notes: eNotes.trim() || null,
      p_change_reason: reason,
    })
    if (error) {
      setRowMsg(friendlyError(error))
      setEditConfirming(false)
      setBusy(false)
      return
    }

    // Optimistic held delta (U11/E20).
    const heldDelta = (newQty - newReturned) - (row.delivered_qty - row.returned_qty)
    if (row.agent_id && heldDelta !== 0) {
      const aid = row.agent_id
      setHeldByAgent((prev) => {
        const next = new Map(prev)
        if (next.has(aid)) {
          next.set(aid, (next.get(aid) ?? 0) + heldDelta)
        }
        return next
      })
    }

    setEditId(null)
    setEditLinkedSum(0)
    setEditAgentBalance(null)
    setEditConfirming(false)
    setRowMsg(null)
    setBalanceTick((t) => t + 1)
    await loadEntries()
    setBusy(false)
  }

  async function onDelete(row: EntryRow) {
    if (busy) return
    const reason = deleteReason.trim()
    if (reason.length < 2) {
      setRowMsg('ဖျက်ရသည့် အကြောင်းအရင်း (အနည်းဆုံး ၂ လုံး) ရေးပါ')
      return
    }
    setBusy(true)
    setRowMsg(null)
    // M5/E5: single atomic RPC stamps change_reason and deletes in one transaction.
    const { error } = await supabase.rpc('delete_daily_entry', {
      p_entry_id: row.id,
      p_reason: reason,
    })
    if (error) {
      setRowMsg(friendlyError(error))
      setBusy(false)
      return
    }

    // Optimistic held delta (U11/E20).
    const heldDelta = -(row.delivered_qty - row.returned_qty)
    if (row.agent_id && heldDelta !== 0) {
      const aid = row.agent_id
      setHeldByAgent((prev) => {
        const next = new Map(prev)
        if (next.has(aid)) {
          next.set(aid, (next.get(aid) ?? 0) + heldDelta)
        }
        return next
      })
    }

    setConfirmId(null)
    setDeleteReason('')
    setRowMsg(null)
    setBalanceTick((t) => t + 1)
    await loadEntries()
    setBusy(false)
  }

  // Compute lock reason for a row (U14/E27).
  function rowLockReason(r: EntryRow): string | null {
    return getEntryLockReason({
      canWrite,
      isOwnerManager: isOM,
      userId,
      rowCreatedBy: r.created_by,
      rowCreatedYmdYangon: isoToYangonYmd(r.created_at),
      rowEntryDate: r.entry_date,
      lockedMonths,
      todayYmd: todayStr,
    })
  }

  function rowButtons(r: EntryRow) {
    if (!canWrite) return null
    const lockReason = rowLockReason(r)
    if (lockReason) {
      return (
        <span className="inline-flex items-center gap-1.5 rounded-full border border-slate-200/80 bg-white/70 px-2.5 py-1 text-xs font-medium text-slate-600 dark:border-sky-300/15 dark:bg-slate-900/50 dark:text-sky-200/75">
          <Lock className="h-3.5 w-3.5 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
          <span>ပိတ်ထား · {lockReason}</span>
        </span>
      )
    }
    if (editId === r.id || confirmId === r.id) return null
    return (
      <div className="flex gap-2">
        <button
          type="button"
          onClick={() => void startEdit(r)}
          className="inline-flex min-h-[44px] items-center gap-1.5 rounded-xl border border-sky-200/90 bg-sky-50/85 px-3.5 text-sm font-semibold text-brand-700 transition hover:bg-sky-100/90 active:scale-[0.98] dark:border-sky-400/25 dark:bg-sky-950/50 dark:text-sky-300 dark:hover:bg-sky-900/60"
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
          className="inline-flex min-h-[44px] items-center gap-1.5 rounded-xl border border-red-200/90 bg-red-50/85 px-3.5 text-sm font-semibold text-red-700 transition hover:bg-red-100/90 active:scale-[0.98] dark:border-red-500/30 dark:bg-red-950/45 dark:text-red-300 dark:hover:bg-red-950/70"
        >
          <Trash2 className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
          <span>ဖျက်ရန်</span>
        </button>
      </div>
    )
  }

  function rowPanel(r: EntryRow) {
    if (!canWrite || rowLockReason(r) !== null) return null
    if (confirmId === r.id) {
      return (
        <div className="space-y-2 rounded-xl border border-red-300/80 bg-red-50/80 p-3.5 dark:border-red-500/35 dark:bg-red-950/40">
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
            <DangerButton
              size="sm"
              onClick={() => void onDelete(r)}
              disabled={busy}
            >
              ဖျက်မည်
            </DangerButton>
            <SecondaryButton
              size="sm"
              onClick={() => {
                setConfirmId(null)
                setDeleteReason('')
                setRowMsg(null)
              }}
            >
              မလုပ်တော့ပါ
            </SecondaryButton>
          </div>
        </div>
      )
    }

    if (editId === r.id) {
      const bottleOnlyEdit = isBottleOnlyEntry(r)
      const eQtyNum = bottleOnlyEdit ? 0 : parseMoneyInt(eDelivered)
      const eRetNum = parseMoneyInt(eReturned)
      const eCashNum = bottleOnlyEdit ? 0 : parseMoneyInt(eCash)
      const eNewAmount = eQtyNum * r.unit_price
      const editBase =
        !bottleOnlyEdit && editAgentBalance !== null
          ? editBaseOutstanding(editAgentBalance, r.amount, r.amount_collected, editLinkedSum)
          : null
      const editAlloc =
        editBase !== null ? allocateCash(eCashNum, eNewAmount, editBase) : null

      // U4/U9 warnings on inline edit.
      const editHeld = r.agent_id ? (heldByAgent.get(r.agent_id) ?? null) : null
      const editOverReturn = checkOverReturn({
        currentHeld: editHeld,
        deliveredQty: eQtyNum,
        returnedQty: eRetNum,
        prevDeliveredQty: r.delivered_qty,
        prevReturnedQty: r.returned_qty,
      })
      const editAbnormal =
        !bottleOnlyEdit && editAlloc !== null
          ? checkAbnormalCash({
              totalCash: eCashNum,
              chargeToday: eNewAmount,
              createsOverpayment: editAlloc.advance > 0,
            })
          : { abnormal: false, reasons: [], message: null }
      const editZeroCash =
        !bottleOnlyEdit && editAlloc !== null
          ? getZeroCashDebtWarningAmount(eCashNum, editAlloc.resultingBalance)
          : null

      const currentRowReceiver = r.received_by ?? r.created_by ?? ''
      const editReceiverOptions = (() => {
        const opts = [...receiverOptions]
        if (currentRowReceiver && !opts.some((o) => o.id === currentRowReceiver)) {
          const fallbackName = directory?.nameOf.get(currentRowReceiver) ?? '—'
          opts.unshift({ id: currentRowReceiver, name: fallbackName, active: false })
        }
        return opts
      })()
      const receiverLabelFor = (id: string) =>
        editReceiverOptions.find((o) => o.id === id)?.name ??
        directory?.nameOf.get(id) ??
        '—'
      const editDiff = buildEditDiff([
        ...(!bottleOnlyEdit
          ? [
              {
                label: 'ပို့သည့် ဗူး',
                before: r.delivered_qty,
                after: eQtyNum,
                format: (v: string | number | null | undefined) => `${v} ဗူး`,
              },
            ]
          : []),
        {
          label: 'ပြန်အပ်သည့် ဗူး',
          before: r.returned_qty,
          after: eRetNum,
          format: (v: string | number | null | undefined) => `${v} ဗူး`,
        },
        ...(!bottleOnlyEdit
          ? [
              {
                label: 'လက်ခံငွေ',
                before: r.amount_collected + editLinkedSum,
                after: eCashNum,
                format: (v: string | number | null | undefined) => formatMMK(Number(v ?? 0)),
              },
            ]
          : []),
        {
          label: 'လက်ခံသူ',
          before: currentRowReceiver,
          after: eReceivedBy,
          format: (v: string | number | null | undefined) => receiverLabelFor(String(v ?? '')),
        },
        {
          label: 'မှတ်ချက်',
          before: r.notes ?? '',
          after: eNotes.trim(),
        },
      ])

      return (
        <div className="space-y-2.5 rounded-2xl border border-slate-200/85 bg-white/70 p-3.5 dark:border-sky-300/15 dark:bg-slate-900/55">
          <div className="flex flex-wrap items-baseline justify-between gap-1">
            <div className="flex flex-wrap items-center gap-2">
              <span className="font-semibold text-[#0c2338] dark:text-sky-50">မှတ်တမ်း ပြင်ရန်</span>
              {bottleOnlyEdit && (
                <span className="inline-flex items-center gap-1 rounded-full bg-sky-100/90 px-2.5 py-0.5 text-xs font-semibold text-brand-700 dark:bg-sky-900/60 dark:text-sky-300">
                  <WaterBottle20LIcon className="h-3.5 w-3.5 shrink-0" strokeWidth={ICON_STROKE} />
                  <span>ဗူးခွံသီးသန့် ပြန်ယူ</span>
                </span>
              )}
            </div>
            <div className="text-xs text-slate-600 dark:text-sky-200/75">
              ကိုယ်စားလှယ်: {r.agent_name ?? agentName(r.agent_id)} (ပြောင်း၍ မရပါ)
            </div>
          </div>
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
          {bottleOnlyEdit ? (
            <Field label="ပြန်အပ်သည့် ဗူး">
              <MoneyInput
                value={eReturned}
                onValueChange={(v) => {
                  setEReturned(v)
                  setEditConfirming(false)
                }}
                className={inputCls}
              />
            </Field>
          ) : (
            <div className="space-y-2.5">
              <div className="grid grid-cols-2 gap-2">
                <Field label="ပို့သည့် ဗူး">
                  <MoneyInput
                    value={eDelivered}
                    onValueChange={(v) => {
                      setEDelivered(v)
                      setEditConfirming(false)
                    }}
                    className={inputCls}
                  />
                </Field>
                <Field label="ပြန်အပ်သည့် ဗူး">
                  <MoneyInput
                    value={eReturned}
                    onValueChange={(v) => {
                      setEReturned(v)
                      setEditConfirming(false)
                    }}
                    className={inputCls}
                  />
                </Field>
              </div>
              <Field label="လက်ခံရရှိငွေ (ကျပ်)">
                <MoneyInput
                  value={eCash}
                  onValueChange={(v) => {
                    setECash(v)
                    setEditConfirming(false)
                  }}
                  className={inputCls}
                />
              </Field>
              <div className="flex items-center justify-between rounded-xl border border-slate-200/85 bg-white/85 px-3.5 py-2 text-xs font-medium text-slate-600 dark:border-sky-300/15 dark:bg-slate-900/70 dark:text-sky-200/80">
                <span>ဈေးနှုန်း (၁ ဗူး): {formatMMK(r.unit_price)}</span>
                <span className="tabular-nums">ဒီခရီး ကျသင့်ငွေ: {formatMMK(eNewAmount)}</span>
              </div>
            </div>
          )}
          {editOverReturn.over && editHeld !== null && (
            <p
              className="flex items-start gap-2 rounded-xl border border-amber-300/90 bg-amber-50/90 px-3 py-2 text-xs font-medium text-amber-900 dark:border-amber-500/35 dark:bg-amber-950/50 dark:text-amber-200"
              role="status"
            >
              <AlertTriangle className="mt-1 h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
              <span>
                သတိ: ပြန်အပ်ဗူး ({eRetNum.toLocaleString('en-US')} ဗူး) သည် ကိုင်ထားနိုင်သည့် ဗူး ({editOverReturn.availableBottles.toLocaleString('en-US')} ဗူး) ထက် ပိုနေပါတယ် — ဆက်သိမ်းနိုင်ပါတယ်
              </span>
            </p>
          )}
          {!bottleOnlyEdit && eQtyNum > 0 && editAlloc && (
            <div className="glass-brand space-y-1.5 rounded-xl border px-3 py-2.5 text-xs">
              <div>
                ဒီခရီး ကျသင့်ငွေ: {formatMMK(eNewAmount)} · လက်ခံရရှိငွေ: {formatMMK(eCashNum)}
              </div>
              {editAlloc.toOld > 0 && (
                <div>ကြွေးဟောင်း {formatMMK(editAlloc.toOld)} ရှင်းပါမယ်</div>
              )}
              {editAlloc.advance > 0 && (
                <div>ပိုပေးထားငွေ {formatMMK(editAlloc.advance)} ကျန်ပါမယ်</div>
              )}
              <div
                className={`font-semibold ${
                  editAlloc.resultingBalance > 0 ? 'text-red-600 dark:text-red-400' : ''
                }`}
              >
                {editAlloc.resultingBalance > 0
                  ? `သိမ်းပြီးရင်: စုစုပေါင်း ကြွေးကျန် ${formatMMK(editAlloc.resultingBalance)} ကျန်ပါမယ်`
                  : editAlloc.resultingBalance < 0
                    ? `သိမ်းပြီးရင်: ပိုပေးထားငွေ ${formatMMK(-editAlloc.resultingBalance)} ဖြစ်ပါမယ်`
                    : 'သိမ်းပြီးရင်: အားလုံး ရှင်းပြီးပါပြီ'}
              </div>
            </div>
          )}
          {editAbnormal.abnormal && editAbnormal.message && (
            <p
              role="status"
              className="flex items-start gap-2 rounded-xl border border-amber-400/90 bg-amber-100/85 px-3 py-2 text-xs font-semibold text-amber-950 dark:border-amber-500/40 dark:bg-amber-950/60 dark:text-amber-200"
            >
              <AlertTriangle className="mt-1 h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
              <span>{editAbnormal.message}</span>
            </p>
          )}
          {editZeroCash !== null && (
            <p className="rounded-xl border border-red-300/90 bg-red-50/90 px-3 py-2 text-xs font-semibold text-red-700 dark:border-red-500/35 dark:bg-red-950/50 dark:text-red-300">
              သတိ: ငွေ လုံးဝ မကောက်ရသေးပါ — {formatMMK(editZeroCash)} ကြွေးကျန် အဖြစ် ကျန်ပါမည်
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
          <div className="rounded-xl border border-slate-200/85 bg-white/85 px-3 py-2 text-xs dark:border-sky-300/15 dark:bg-slate-900/70">
            {editDiff.length === 0 ? (
              <span className="text-slate-500 dark:text-sky-200/70">ပြောင်းလဲမှု မရှိပါ</span>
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
            <div className="glass-amber space-y-2 rounded-xl border-2 border-accent-400 p-3 text-xs dark:border-accent-700">
              <div className="font-bold">သတိပေးချက် ရှိနေပါသည် — ပြင်ဆင်ချက်ကို အတည်ပြု သိမ်းမလား?</div>
              <div className="flex flex-wrap gap-2">
                <PrimaryButton
                  size="sm"
                  onClick={() => void saveEdit(r, true)}
                  disabled={busy}
                >
                  အတည်ပြု သိမ်းမည်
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
                onClick={() => void saveEdit(r, false)}
                disabled={busy || editDiff.length === 0}
              >
                သိမ်းမည်
              </PrimaryButton>
              <SecondaryButton
                size="sm"
                onClick={() => {
                  setEditId(null)
                  setEditLinkedSum(0)
                  setEditAgentBalance(null)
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

  // Helper to render visit cash split sub-line (U3/E3 + U16 unified ပိုပေးထားငွေ).
  function renderCashSplitSubline(r: EntryRow, linked: LinkedPaymentSplit | undefined) {
    if (!linked || linked.total <= 0) return null
    const parts: string[] = []
    if (r.amount_collected > 0) parts.push(`ဒီနေ့ ${formatMMK(r.amount_collected)}`)
    if (linked.oldDebt > 0) parts.push(`ကြွေးဟောင်း ${formatMMK(linked.oldDebt)}`)
    if (linked.advance > 0) parts.push(`ပိုပေးထားငွေ ${formatMMK(linked.advance)}`)
    if (parts.length === 0) return null
    return (
      <div className="text-xs text-slate-600 tabular-nums dark:text-sky-200/75">
        {parts.join(' · ')}
      </div>
    )
  }

  const thCls = 'px-3 py-3 font-medium'
  const tdCls = 'px-3 py-3 tabular-nums'

  return (
    <div className="space-y-4 lg:space-y-6">
      <PageHeader
        title="ပို့ဆောင်မှု မှတ်တမ်းများ"
        subtitle={
          isAgent
            ? 'ပို့ဗူး၊ ပြန်အပ်ဗူးနှင့် ပေးချေငွေ မှတ်တမ်းများ'
            : 'ပို့ဗူး၊ ပြန်အပ်ဗူးနှင့် လက်ခံငွေ နေ့စဉ် မှတ်ရန်'
        }
        action={
          <SecondaryButton
            size="sm"
            disabled={loading}
            onClick={() => {
              void loadReference()
              void loadEntries()
            }}
          >
            ပြန်စစ်မည်
          </SecondaryButton>
        }
      />

      {refError && (
        <Banner
          tone="red"
          action={
            <SecondaryButton size="sm" onClick={() => void loadReference()} className="shrink-0">
              ပြန်စမ်းပါ
            </SecondaryButton>
          }
        >
          {refError}
        </Banner>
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
          {saveNotice}
        </Banner>
      )}

      {canWrite && pendingItems.length > 0 && (
        <Banner
          tone="amber"
          action={
            <PrimaryButton
              size="sm"
              disabled={flushing}
              onClick={() => {
                void flushQueue()
              }}
              className="shrink-0"
            >
              အခု တင်မယ်
            </PrimaryButton>
          }
        >
          <span className="inline-flex items-center gap-2">
            <Clock className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
            <span>တင်ရန် စောင့်နေသော မှတ်တမ်း {pendingItems.length} ခု</span>
          </span>
        </Banner>
      )}

      {canWrite && blockedItems.length > 0 && (
        <section
          role="alert"
          className="space-y-3 rounded-2xl border border-red-300/90 bg-red-50/90 p-4 dark:border-red-500/40 dark:bg-red-950/45"
        >
          <div className="space-y-1.5">
            <div className="flex items-center gap-2 text-sm font-bold text-red-700 dark:text-red-300">
              <AlertTriangle className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
              <span>မတင်နိုင်သေးသော မှတ်တမ်း {blockedItems.length} ခု</span>
            </div>
            <p className="text-xs text-red-700/90 dark:text-red-300/90">
              ဆာဗာ စည်းမျဉ်းကြောင့် ရပ်ထားသော မှတ်တမ်းများ ဖြစ်ပါတယ် — အလိုအလျောက် မဖျက်ပါ။ ပြန်စမ်းနိုင်သည် သို့မဟုတ် ကိုယ်တိုင် ဖယ်ရှားနိုင်ပါတယ်
            </p>
          </div>
          <ul className="space-y-2.5">
            {blockedItems.map((item) => {
              const p = item.payload
              const isBottleOnlyQueued = p.delivered_qty === 0
              const itemAgent = item.agent_name || agentName(p.agent_id)
              return (
                <li
                  key={`${item.is_legacy ? 'legacy-' : ''}${item.id}`}
                  className="space-y-2 rounded-xl border border-red-200/80 bg-white/90 p-3 text-sm dark:border-red-500/30 dark:bg-slate-900/75"
                >
                  <div className="flex flex-wrap items-baseline justify-between gap-2">
                    <span className="font-semibold text-[#0c2338] dark:text-sky-50">{itemAgent}</span>
                    <span className="text-xs text-slate-600 tabular-nums dark:text-sky-200/75">
                      {p.entry_date}
                    </span>
                  </div>
                  <div className="text-xs text-slate-700 tabular-nums dark:text-sky-100/85">
                    {isBottleOnlyQueued
                      ? `ဗူးခွံသီးသန့် · ပြန် ${p.returned_qty} ဗူး`
                      : `ပို့ ${p.delivered_qty} ဗူး · ပြန် ${p.returned_qty} ဗူး · လက်ခံငွေ ${formatMMK(p.amount_collected)}`}
                  </div>
                  {item.blocked_reason && (
                    <p className="text-xs font-medium text-red-600 dark:text-red-400">
                      အကြောင်းရင်း: {item.blocked_reason}
                    </p>
                  )}
                  {confirmDismissId === item.id ? (
                    <div className="flex flex-wrap items-center gap-2 pt-1">
                      <DangerButton
                        size="sm"
                        disabled={flushing}
                        onClick={() => {
                          if (item.is_legacy) {
                            dismissLegacyItem(item.id)
                          } else {
                            dismissBlockedItem(item.id, userId)
                          }
                          setConfirmDismissId(null)
                          refreshQueueState()
                        }}
                      >
                        သေချာပါတယ်, ဖယ်ရှားမည်
                      </DangerButton>
                      <SecondaryButton
                        size="sm"
                        onClick={() => setConfirmDismissId(null)}
                      >
                        မဖယ်ရှားတော့ပါ
                      </SecondaryButton>
                    </div>
                  ) : (
                    <div className="flex flex-wrap items-center gap-2 pt-1">
                      {item.is_legacy ? (
                        <PrimaryButton
                          size="sm"
                          disabled={flushing || !userId}
                          onClick={() => {
                            if (!userId) return
                            adoptLegacyItem(item.id, userId)
                            refreshQueueState()
                            void flushQueue()
                          }}
                        >
                          ကျွန်ုပ်အကောင့်ဖြင့် တင်မည်
                        </PrimaryButton>
                      ) : item.blocked_code === 'duplicate_suspected' ? (
                        <PrimaryButton
                          size="sm"
                          disabled={flushing}
                          onClick={() => {
                            markItemForceRetry(item.id, userId)
                            refreshQueueState()
                            void flushQueue()
                          }}
                        >
                          ထပ်ထည့်မည်
                        </PrimaryButton>
                      ) : (
                        <PrimaryButton
                          size="sm"
                          disabled={flushing}
                          onClick={() => {
                            markItemPending(item.id, userId)
                            refreshQueueState()
                            void flushQueue()
                          }}
                        >
                          ထပ်စမ်းမည်
                        </PrimaryButton>
                      )}
                      <SecondaryButton
                        size="sm"
                        disabled={flushing}
                        onClick={() => setConfirmDismissId(item.id)}
                      >
                        ဖယ်ရှားမည်
                      </SecondaryButton>
                    </div>
                  )}
                </li>
              )
            })}
          </ul>
        </section>
      )}

      {/* Mobile Liquid Glass Segmented Switch (write roles only; md+ shows full workflow) */}
      {canWrite && (
        <div
          role="tablist"
          aria-label="မြင်ကွင်း ရွေးရန်"
          className="glass-surface grid grid-cols-2 gap-1.5 rounded-2xl border p-1 md:hidden"
        >
          <button
            type="button"
            role="tab"
            aria-selected={mobileTab === 'new'}
            onClick={() => setMobileTab('new')}
            className={`flex min-h-[44px] items-center justify-center gap-1.5 rounded-xl px-3 py-2 text-sm font-semibold transition active:scale-[0.98] ${
              mobileTab === 'new'
                ? 'brand-gradient text-white shadow-sm shadow-brand-600/25'
                : 'text-slate-700 hover:bg-white/70 dark:text-sky-100/85 dark:hover:bg-slate-800/60'
            }`}
          >
            <Plus className="h-4 w-4 shrink-0" strokeWidth={2.2} aria-hidden="true" />
            <span>အသစ်သွင်း</span>
          </button>
          <button
            type="button"
            role="tab"
            aria-selected={mobileTab === 'list'}
            onClick={() => setMobileTab('list')}
            className={`flex min-h-[44px] items-center justify-center gap-1.5 rounded-xl px-3 py-2 text-sm font-semibold tabular-nums transition active:scale-[0.98] ${
              mobileTab === 'list'
                ? 'brand-gradient text-white shadow-sm shadow-brand-600/25'
                : 'text-slate-700 hover:bg-white/70 dark:text-sky-100/85 dark:hover:bg-slate-800/60'
            }`}
          >
            <Clock className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
            <span>မှတ်တမ်း ({visibleRows.length.toLocaleString('en-US')})</span>
          </button>
        </div>
      )}

      {canWrite && (
        <form
          onSubmit={onAdd}
          className={`${cardCls} space-y-3 p-4 lg:p-5 ${mobileTab === 'new' ? '' : 'hidden md:block'}`}
        >
          <div className="text-base font-semibold text-[#0c2338] dark:text-sky-50">
            {isOwner ? 'မှတ်တမ်းအသစ်' : 'ယနေ့ မှတ်တမ်းအသစ်'}
          </div>
          <div
            role="group"
            aria-label="အမျိုးအစား"
            className="grid grid-cols-2 gap-1.5 rounded-2xl border border-slate-200/80 bg-white/65 p-1 dark:border-sky-300/15 dark:bg-slate-900/55"
          >
            <button
              type="button"
              aria-pressed={!isBottleOnly}
              onClick={() => {
                const next = transitionEntryMode('delivery', { delivered, cash, cashTouched })
                setMode(next.mode)
                setDelivered(next.delivered)
                setCash(next.cash)
                setCashTouched(next.cashTouched)
                setConfirming(false)
                setDupWarning(null)
                setMsg(null)
              }}
              className={`flex min-h-[44px] items-center justify-center gap-1.5 rounded-xl px-2.5 py-2 text-sm font-semibold transition active:scale-[0.98] ${
                !isBottleOnly
                  ? 'brand-gradient text-white shadow-sm shadow-brand-600/25'
                  : 'text-slate-700 hover:bg-white/80 dark:text-sky-100/85 dark:hover:bg-slate-800/60'
              }`}
            >
              <Truck className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
              <span>ရေပို့ + ဗူးခွံယူ</span>
            </button>
            <button
              type="button"
              aria-pressed={isBottleOnly}
              onClick={() => {
                const next = transitionEntryMode('bottle_only', { delivered, cash, cashTouched })
                setMode(next.mode)
                setDelivered(next.delivered)
                setCash(next.cash)
                setCashTouched(next.cashTouched)
                setConfirming(false)
                setDupWarning(null)
                setMsg(null)
              }}
              className={`flex min-h-[44px] items-center justify-center gap-1.5 rounded-xl px-2.5 py-2 text-sm font-semibold transition active:scale-[0.98] ${
                isBottleOnly
                  ? 'brand-gradient text-white shadow-sm shadow-brand-600/25'
                  : 'text-slate-700 hover:bg-white/80 dark:text-sky-100/85 dark:hover:bg-slate-800/60'
              }`}
            >
              <WaterBottle20LIcon className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} />
              <span>ဗူးခွံသီးသန့် ပြန်ယူ</span>
            </button>
          </div>
          {isOwner && (
            <Field label="ရက်စွဲ">
              <input
                type="date"
                value={entryDate}
                max={todayStr}
                onChange={(e) => {
                  setEntryDate(e.target.value)
                  setConfirming(false)
                  setDupWarning(null)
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

          {/* Agent picker with code/name search filter + code-sorted options (U7/E12) */}
          <Field label="ကိုယ်စားလှယ်">
            <div className="space-y-1.5">
              <div className="relative">
                <Search
                  className="pointer-events-none absolute left-3.5 top-1/2 h-4 w-4 -translate-y-1/2 text-slate-400 dark:text-sky-300/60"
                  strokeWidth={ICON_STROKE}
                  aria-hidden="true"
                />
                <input
                  type="search"
                  value={agentSearch}
                  onChange={(e) => setAgentSearch(e.target.value)}
                  placeholder="ကုဒ် သို့မဟုတ် အမည် ရှာရန်..."
                  className={`${inputCls} pl-10`}
                />
              </div>
              <select
                value={agentId}
                onChange={(e) => {
                  const nextAgentId = e.target.value
                  setAgentId(nextAgentId)
                  if (nextAgentId !== agentId) {
                    const nextPrice =
                      agents.find((a) => a.id === nextAgentId)?.default_unit_price ?? 0
                    const nextTarget = isBottleOnly ? 0 : qty * nextPrice
                    const reset = resetCashAutoFill(nextTarget)
                    setCashTouched(reset.cashTouched)
                    setCash(reset.cash)
                  }
                  setConfirming(false)
                  setDupWarning(null)
                }}
                required
                className={inputCls}
              >
                <option value="">ကိုယ်စားလှယ် ရွေးပါ</option>
                {filteredPickerAgents.map((a) => (
                  <option key={a.id} value={a.id}>
                    {formatAgentOptionLabel(a)}
                  </option>
                ))}
              </select>
            </div>

            {/* Agent context chips (U7/E12 + U4/E8) */}
            {selectedAgent && (
              <div className="mt-2 flex flex-wrap gap-1.5 text-xs">
                {selectedHeld !== null && (
                  <span className="inline-flex items-center gap-1 rounded-xl border border-slate-200/80 bg-white/75 px-2.5 py-1 font-medium text-slate-700 tabular-nums dark:border-sky-300/15 dark:bg-slate-900/60 dark:text-sky-100">
                    <WaterBottle20LIcon className="h-3.5 w-3.5 shrink-0 text-brand-600 dark:text-sky-400" strokeWidth={ICON_STROKE} />
                    <span>လက်ရှိ ကိုင်ထားသော ဗူး: {selectedHeld.toLocaleString('en-US')} ဗူး</span>
                  </span>
                )}
                {!isBottleOnly && (
                  <span
                    className={`inline-flex items-center rounded-xl border px-2.5 py-1 font-medium tabular-nums ${
                      selectedDepositRemaining !== null && selectedDepositRemaining <= 0
                        ? 'border-red-200/90 bg-red-50/90 text-red-700 dark:border-red-500/35 dark:bg-red-950/50 dark:text-red-300'
                        : 'border-slate-200/80 bg-white/75 text-slate-700 dark:border-sky-300/15 dark:bg-slate-900/60 dark:text-sky-100'
                    }`}
                  >
                    {selectedDepositRemaining !== null
                      ? `စပေါ် ကျန်ခွင့်: ${selectedDepositRemaining.toLocaleString('en-US')} ဗူး`
                      : 'စပေါ် ကျန်ခွင့်: အကန့်အသတ်မရှိ'}
                  </span>
                )}
                {!isBottleOnly && balanceState === 'loading' && (
                  <span className="inline-flex items-center rounded-xl border border-slate-200/80 bg-white/70 px-2.5 py-1 font-medium text-slate-500 dark:border-sky-300/15 dark:bg-slate-900/50 dark:text-sky-200/75">
                    လက်ကျန် စစ်နေပါသည်...
                  </span>
                )}
                {!isBottleOnly && balanceState === 'error' && (
                  <button
                    type="button"
                    onClick={() => setBalanceTick((t) => t + 1)}
                    className="inline-flex min-h-[36px] items-center rounded-xl border border-red-200/90 bg-red-50/90 px-2.5 py-1 font-semibold text-red-700 underline dark:border-red-500/35 dark:bg-red-950/50 dark:text-red-300"
                  >
                    လက်ကျန် ဖတ်မရပါ — ပြန်စမ်းပါ
                  </button>
                )}
                {!isBottleOnly && agentBalance !== null && agentBalance > 0 && (
                  <span className="inline-flex items-center rounded-xl border border-red-200/90 bg-red-50/90 px-2.5 py-1 font-semibold text-red-700 tabular-nums dark:border-red-500/35 dark:bg-red-950/50 dark:text-red-300">
                    ကြွေးဟောင်း: {formatMMK(agentBalance)}
                  </span>
                )}
                {!isBottleOnly && agentBalance !== null && agentBalance < 0 && (
                  <span className="inline-flex items-center rounded-xl border border-emerald-200/90 bg-emerald-50/90 px-2.5 py-1 font-semibold text-emerald-700 tabular-nums dark:border-emerald-500/35 dark:bg-emerald-950/50 dark:text-emerald-300">
                    ပိုပေးထားငွေ: {formatMMK(-agentBalance)}
                  </span>
                )}
                {!isBottleOnly && agentBalance === 0 && (
                  <span className="inline-flex items-center gap-1 rounded-xl border border-emerald-200/80 bg-emerald-50/75 px-2.5 py-1 font-medium text-emerald-700 dark:border-emerald-500/30 dark:bg-emerald-950/40 dark:text-emerald-300">
                    <CheckCircle2 className="h-3.5 w-3.5 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                    <span>ကြွေးကျန်မရှိ</span>
                  </span>
                )}
              </div>
            )}
          </Field>

          {/* Receiver picker with visual highlight when receiver != logged-in user (U5/E9) */}
          <Field label="လက်ခံသူ">
            <select
              value={chosenReceiverId}
              onChange={(e) => {
                setReceivedBy(e.target.value)
                setConfirming(false)
                setDupWarning(null)
              }}
              className={`${inputCls} ${
                receiverDiffersFromSelf
                  ? 'border-amber-500 bg-amber-50/85 ring-2 ring-amber-400/50 dark:border-amber-500 dark:bg-amber-950/45'
                  : ''
              }`}
            >
              {receiverOptions.map((o) => (
                <option key={o.id} value={o.id}>
                  {o.name}
                </option>
              ))}
            </select>
            {receiverDiffersFromSelf && (
              <p
                role="status"
                className="mt-1.5 flex items-start gap-2 rounded-xl border border-amber-300/90 bg-amber-50/90 px-3 py-1.5 text-xs font-semibold text-amber-900 dark:border-amber-500/35 dark:bg-amber-950/50 dark:text-amber-200"
              >
                <AlertTriangle className="mt-1 h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                <span>လက်ခံသူ: {chosenReceiverName} (သင် မဟုတ်ပါ)</span>
              </p>
            )}
          </Field>

          {isBottleOnly ? (
            <>
              <Field label="ပြန်အပ်သည့် ဗူး">
                <MoneyInput
                  value={returned}
                  onValueChange={(v) => {
                    setReturned(v)
                    setConfirming(false)
                    setDupWarning(null)
                  }}
                  required
                  className={inputCls}
                />
              </Field>
              {createOverReturn.over && selectedHeld !== null && (
                <p
                  className="flex items-start gap-2 rounded-xl border border-amber-300/90 bg-amber-50/90 px-3.5 py-2 text-sm text-amber-900 dark:border-amber-500/35 dark:bg-amber-950/50 dark:text-amber-200"
                  role="status"
                >
                  <AlertTriangle className="mt-1 h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                  <span>
                    သတိ: လက်ရှိ ကိုင်ထားဗူး ({selectedHeld.toLocaleString('en-US')} ဗူး) ထက်
                    ပိုနေပါတယ် — ဆက်သိမ်းနိုင်ပါတယ်
                  </span>
                </p>
              )}
            </>
          ) : (
            <div className="space-y-3">
              {/* Bottles paired */}
              <div className="grid grid-cols-2 gap-2.5">
                <Field label="ပို့သည့် ဗူး">
                  <MoneyInput
                    value={delivered}
                    onValueChange={(nextDelivered) => {
                      const nextQty = parseMoneyInt(nextDelivered)
                      const nextTarget = computeDeliveryAutoFill(
                        nextQty * price,
                        agentBalance,
                        'delivery',
                      )
                      setDelivered(nextDelivered)
                      setCash((prev) => syncAutoCash(prev, nextTarget, cashTouched))
                      setConfirming(false)
                      setDupWarning(null)
                    }}
                    required
                    className={inputCls}
                  />
                </Field>
                <Field label="ပြန်အပ်သည့် ဗူး">
                  <MoneyInput
                    value={returned}
                    onValueChange={(v) => {
                      setReturned(v)
                      setConfirming(false)
                      setDupWarning(null)
                    }}
                    className={inputCls}
                  />
                </Field>
              </div>

              {/* Over-return warning in delivery mode too (U4/E8) */}
              {createOverReturn.over && selectedHeld !== null && (
                <p
                  className="flex items-start gap-2 rounded-xl border border-amber-300/90 bg-amber-50/90 px-3.5 py-2 text-sm text-amber-900 dark:border-amber-500/35 dark:bg-amber-950/50 dark:text-amber-200"
                  role="status"
                >
                  <AlertTriangle className="mt-1 h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                  <span>
                    သတိ: ပြန်အပ်ဗူး ({returnedQty.toLocaleString('en-US')} ဗူး) သည် ကိုင်ထားနိုင်သည့် ဗူး ({createOverReturn.availableBottles.toLocaleString('en-US')} ဗူး) ထက် ပိုနေပါတယ် — ဆက်သိမ်းနိုင်ပါတယ်
                  </span>
                </p>
              )}

              {/* Read-only unit price & today's delivery charge */}
              <div className="flex flex-wrap items-center justify-between gap-2 rounded-xl border border-slate-200/80 bg-white/70 px-3.5 py-2.5 text-sm dark:border-sky-300/15 dark:bg-slate-900/55">
                <span className="text-slate-600 dark:text-sky-200/80">
                  ဈေးနှုန်း (၁ ဗူး):{' '}
                  <strong className="font-semibold text-[#0c2338] tabular-nums dark:text-sky-50">
                    {selectedAgent ? formatMMK(price) : '—'}
                  </strong>
                </span>
                <span className="text-slate-600 dark:text-sky-200/80">
                  ဒီနေ့ ရေဖိုး:{' '}
                  <strong className="font-semibold text-[#0c2338] tabular-nums dark:text-sky-50">
                    {formatMMK(due)}
                  </strong>
                </span>
              </div>

              {/* Full-width cash row with ငွေမရ (0) beside it (U13/E21 + U8 auto-fill hint) */}
              <Field
                label={
                  isCashAutoFilled
                    ? 'လက်ခံရရှိငွေ (ကျပ်) · အလိုအလျောက်'
                    : 'လက်ခံရရှိငွေ (ကျပ်)'
                }
              >
                <div className="flex gap-2">
                  <MoneyInput
                    value={cash}
                    onValueChange={(v) => {
                      setCash(v)
                      setCashTouched(true)
                      setConfirming(false)
                      setDupWarning(null)
                    }}
                    placeholder="0"
                    className={`${inputCls} min-w-0 flex-1 text-base font-medium tabular-nums`}
                  />
                  <button
                    type="button"
                    onClick={() => {
                      const z = applyZeroCash()
                      setCash(z.cash)
                      setCashTouched(z.cashTouched)
                      setConfirming(false)
                      setDupWarning(null)
                    }}
                    className="shrink-0 min-h-[48px] rounded-xl border border-slate-300/85 bg-white/80 px-3.5 text-sm font-semibold text-[#0c2338] shadow-sm transition hover:bg-white active:scale-[0.98] dark:border-sky-300/20 dark:bg-slate-900/65 dark:text-sky-100 dark:hover:bg-slate-800/80"
                  >
                    ငွေမရ (0)
                  </button>
                </div>
              </Field>
            </div>
          )}

          <input
            value={notes}
            onChange={(e) => {
              setNotes(e.target.value)
              setConfirming(false)
              setDupWarning(null)
            }}
            placeholder="မှတ်ချက် (ရှိလျှင်)"
            className={inputCls}
          />

          {/* Credit-aware inline summary (U1/U2/U16) */}
          {!isBottleOnly && qty > 0 && (
            <div className="glass-brand space-y-1 rounded-xl border px-3.5 py-2.5 text-sm">
              {creditUsedToday > 0 && (
                <p className="font-medium text-emerald-700 dark:text-emerald-300">
                  ပိုပေးထားငွေ မှ {formatMMK(creditUsedToday)} ခုနှိမ်သုံးပါမည်
                </p>
              )}
              <p className="tabular-nums">
                {agentBalance !== null && agentBalance > 0
                  ? `ကျသင့်ငွေ စုစုပေါင်း (ဒီနေ့ + ကြွေးဟောင်း): ${formatMMK(totalDue)}`
                  : `ကျသင့်ငွေ စုစုပေါင်း: ${formatMMK(totalDue)}`}{' '}
                · လက်ခံရရှိငွေ: {formatMMK(cashNum)}
                {alloc !== null && (
                  <>
                    {' · '}
                    {alloc.resultingBalance > 0
                      ? `စုစုပေါင်း ကြွေးကျန် ${formatMMK(alloc.resultingBalance)} ကျန်ပါမယ်`
                      : alloc.resultingBalance < 0
                        ? `ပိုပေးထားငွေ ${formatMMK(-alloc.resultingBalance)} ဖြစ်ပါမယ်`
                        : 'အားလုံး ရှင်းပြီးပါပြီ'}
                  </>
                )}
              </p>
            </div>
          )}

          {msg && (
            <p className="text-sm text-red-600 dark:text-red-400" role="alert">
              {msg}
            </p>
          )}
          {!confirming && (
            <div className="max-md:sticky max-md:bottom-[calc(5.25rem_+_env(safe-area-inset-bottom))] max-md:z-10">
              <div className="glass-surface-strong rounded-2xl border p-2 shadow-pop md:contents">
                <PrimaryButton type="submit" disabled={busy} className="w-full">
                  သိမ်းရန်
                </PrimaryButton>
              </div>
            </div>
          )}

          {confirming && selectedAgent && (
            <div
              ref={confirmRef}
              className="glass-amber space-y-2 rounded-2xl border-2 border-accent-400 p-4 text-sm dark:border-accent-700"
            >
              <div className="text-base font-bold text-[#0c2338] dark:text-amber-100">
                သိမ်းမည့် အချက်အလက် စစ်ဆေးပါ
              </div>
              {receiverDiffersFromSelf && (
                <p className="flex items-start gap-2 rounded-xl border border-amber-400/90 bg-amber-100/90 px-3 py-1.5 text-xs font-bold text-amber-950 dark:border-amber-500/45 dark:bg-amber-900/55 dark:text-amber-100">
                  <AlertTriangle className="mt-1 h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                  <span>လက်ခံသူ: {chosenReceiverName} (သင် မဟုတ်ပါ)</span>
                </p>
              )}
              {isBottleOnly ? (
                <>
                  <dl className="space-y-1">
                    {isOwner && (
                      <div className="flex items-baseline justify-between gap-3">
                        <dt className="opacity-70">ရက်စွဲ</dt>
                        <dd className="font-medium tabular-nums">{effectiveEntryDate}</dd>
                      </div>
                    )}
                    <div className="flex items-baseline justify-between gap-3">
                      <dt className="opacity-70">အမျိုးအစား</dt>
                      <dd className="font-semibold">ဗူးခွံသီးသန့် ပြန်ယူ</dd>
                    </div>
                    <div className="flex items-baseline justify-between gap-3">
                      <dt className="opacity-70">ကိုယ်စားလှယ်</dt>
                      <dd className="font-semibold">{formatAgentOptionLabel(selectedAgent)}</dd>
                    </div>
                    <div className="flex items-baseline justify-between gap-3">
                      <dt className="opacity-70">ပြန်အပ်သည့် ဗူး</dt>
                      <dd className="font-bold tabular-nums">ပြန်အပ် {returnedQty} ဗူး</dd>
                    </div>
                    <div className="flex items-baseline justify-between gap-3">
                      <dt className="opacity-70">လက်ခံသူ</dt>
                      <dd className="font-medium">{chosenReceiverName}</dd>
                    </div>
                  </dl>
                  {createOverReturn.over && selectedHeld !== null && (
                    <p className="font-medium text-amber-800 dark:text-amber-200">
                      သတိ: လက်ရှိ ကိုင်ထားဗူး ({selectedHeld.toLocaleString('en-US')} ဗူး) ထက်
                      ပိုနေပါတယ် — ဆက်သိမ်းနိုင်ပါတယ်
                    </p>
                  )}
                </>
              ) : (
                <>
                  <dl className="space-y-1">
                    {isOwner && (
                      <div className="flex items-baseline justify-between gap-3">
                        <dt className="opacity-70">ရက်စွဲ</dt>
                        <dd className="font-medium tabular-nums">{effectiveEntryDate}</dd>
                      </div>
                    )}
                    <div className="flex items-baseline justify-between gap-3">
                      <dt className="opacity-70">ကိုယ်စားလှယ်</dt>
                      <dd className="font-semibold">{formatAgentOptionLabel(selectedAgent)}</dd>
                    </div>
                    <div className="flex items-baseline justify-between gap-3">
                      <dt className="opacity-70">လက်ခံသူ</dt>
                      <dd className="font-medium">{chosenReceiverName}</dd>
                    </div>
                    <div className="flex items-baseline justify-between gap-3">
                      <dt className="opacity-70">ပို့သည့် ဗူး</dt>
                      <dd className="font-medium tabular-nums">{qty} ဗူး</dd>
                    </div>
                    <div className="flex items-baseline justify-between gap-3">
                      <dt className="opacity-70">ပြန်အပ်သည့် ဗူး</dt>
                      <dd className="font-medium tabular-nums">{returnedQty} ဗူး</dd>
                    </div>
                    <div className="flex items-baseline justify-between gap-3">
                      <dt className="opacity-70">ဈေးနှုန်း (၁ ဗူး)</dt>
                      <dd className="font-medium tabular-nums">{formatMMK(price)}</dd>
                    </div>
                    {alloc !== null && (
                      <div className="flex items-baseline justify-between gap-3">
                        <dt className="opacity-70">
                          {agentBalance !== null && agentBalance > 0
                            ? 'ကျသင့်ငွေ စုစုပေါင်း (ဒီနေ့ + ကြွေးဟောင်း)'
                            : 'ကျသင့်ငွေ စုစုပေါင်း'}
                        </dt>
                        <dd className="font-bold tabular-nums">{formatMMK(totalDue)}</dd>
                      </div>
                    )}
                    <div className="flex items-baseline justify-between gap-3">
                      <dt className="opacity-70">လက်ခံရရှိငွေ (ကျပ်)</dt>
                      <dd className="font-medium tabular-nums">{formatMMK(cashNum)}</dd>
                    </div>
                  </dl>

                  {createOverReturn.over && selectedHeld !== null && (
                    <p className="rounded-xl border border-amber-300/90 bg-amber-100/85 px-3 py-2 text-xs font-medium text-amber-900 dark:border-amber-500/40 dark:bg-amber-900/45 dark:text-amber-200">
                      သတိ: ပြန်အပ်ဗူး ({returnedQty.toLocaleString('en-US')} ဗူး) သည် ကိုင်ထားနိုင်သည့် ဗူး ({createOverReturn.availableBottles.toLocaleString('en-US')} ဗူး) ထက် ပိုနေပါတယ် — ဆက်သိမ်းနိုင်ပါတယ်
                    </p>
                  )}

                  {/* Fail-closed preview while agentBalance is loading or failed (U2/E2) */}
                  {alloc === null ? (
                    <div className="space-y-2 rounded-xl border border-red-300/90 bg-white/90 p-3 text-xs dark:border-red-500/35 dark:bg-slate-900/80">
                      {balanceState === 'loading' ? (
                        <p className="font-medium text-slate-600 dark:text-sky-200/80">
                          ကိုယ်စားလှယ် လက်ကျန်ငွေ ဖတ်နေပါသည် — ခဏစောင့်ပါ...
                        </p>
                      ) : (
                        <>
                          <p className="font-semibold text-red-600 dark:text-red-400">
                            ကိုယ်စားလှယ် လက်ကျန်ငွေ ဖတ်၍ မရပါ — လက်ကျန်အတည်မပြုနိုင်သေးဘဲ မသိမ်းနိုင်ပါ
                          </p>
                          <SecondaryButton
                            size="sm"
                            onClick={() => setBalanceTick((t) => t + 1)}
                          >
                            ပြန်စမ်းပါ
                          </SecondaryButton>
                        </>
                      )}
                    </div>
                  ) : (
                    <>
                      {creditUsedToday > 0 && (
                        <p className="font-medium text-emerald-700 dark:text-emerald-300">
                          ပိုပေးထားငွေ မှ {formatMMK(creditUsedToday)} ခုနှိမ်သုံးပါမည်
                        </p>
                      )}
                      {alloc.toToday > 0 && (
                        <p>ဒီနေ့ ရေဖိုး {formatMMK(alloc.toToday)} ရှင်းပါမယ်</p>
                      )}
                      {alloc.toOld > 0 && (
                        <p>ကြွေးဟောင်း {formatMMK(alloc.toOld)} ရှင်းပါမယ်</p>
                      )}
                      {alloc.advance > 0 && (
                        <p>ပိုပေးထားငွေ {formatMMK(alloc.advance)} ကျန်ပါမယ်</p>
                      )}
                      <p
                        className={`font-bold ${
                          alloc.resultingBalance > 0 ? 'text-red-600 dark:text-red-400' : ''
                        }`}
                      >
                        {alloc.resultingBalance > 0
                          ? `စုစုပေါင်း ကြွေးကျန် ${formatMMK(alloc.resultingBalance)} ကျန်ပါမယ်`
                          : alloc.resultingBalance < 0
                            ? `ပိုပေးထားငွေ ${formatMMK(-alloc.resultingBalance)} ဖြစ်ပါမယ်`
                            : 'အားလုံး ရှင်းပြီးပါပြီ'}
                      </p>
                      {abnormalCash.abnormal && abnormalCash.message && (
                        <p
                          role="status"
                          className="flex items-start gap-2 rounded-xl border border-amber-400/90 bg-amber-100/85 px-3 py-2 font-semibold text-amber-950 dark:border-amber-500/40 dark:bg-amber-950/60 dark:text-amber-200"
                        >
                          <AlertTriangle className="mt-1 h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                          <span>{abnormalCash.message}</span>
                        </p>
                      )}
                      {zeroCashDebtWarning !== null && (
                        <p className="font-semibold text-red-600 dark:text-red-400">
                          သတိ: ငွေ လုံးဝ မကောက်ရသေးပါ — {formatMMK(zeroCashDebtWarning)} ကြွေးကျန် အဖြစ် ကျန်ပါမည်
                        </p>
                      )}
                    </>
                  )}
                </>
              )}
              {dupWarning && (
                <div
                  role="alert"
                  className="flex items-start gap-2 rounded-xl border border-amber-400/90 bg-amber-100/90 p-3 font-semibold text-amber-950 dark:border-amber-500/45 dark:bg-amber-950/60 dark:text-amber-200"
                >
                  <AlertTriangle className="mt-1 h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                  <span>{dupWarning}</span>
                </div>
              )}
              <div className="flex gap-2 pt-1.5">
                {dupWarning ? (
                  <PrimaryButton
                    disabled={busy || (!isBottleOnly && alloc === null && navigator.onLine)}
                    onClick={() => void doInsert(true)}
                    className="flex-1"
                  >
                    ထပ်ထည့်မည်
                  </PrimaryButton>
                ) : (
                  <PrimaryButton
                    disabled={busy || (!isBottleOnly && alloc === null && navigator.onLine)}
                    onClick={() => void doInsert(false)}
                    className="flex-1"
                  >
                    အတည်ပြု သိမ်းမည်
                  </PrimaryButton>
                )}
                <SecondaryButton
                  onClick={() => {
                    setConfirming(false)
                    setDupWarning(null)
                  }}
                >
                  ပြန်ပြင်မည်
                </SecondaryButton>
              </div>
            </div>
          )}
        </form>
      )}

      {/* Records list section: mobile switches via segmented tab; md+ and Agents always show */}
      <div className={`space-y-4 ${canWrite && mobileTab === 'new' ? 'hidden md:block' : ''}`}>
        {/* List controls: Today toggle, month selector, agent filter (U14/E22/E27) */}
        <div className="flex flex-wrap items-center justify-between gap-2">
          <div className="flex flex-wrap items-center gap-2">
            <button
              type="button"
              aria-pressed={todayOnly}
              onClick={() => {
                setTodayOnly((v) => !v)
                setRenderLimit(RENDER_PAGE_SIZE)
              }}
              className={`inline-flex min-h-[44px] items-center gap-1.5 rounded-xl border px-3.5 text-sm font-semibold transition active:scale-[0.98] ${
                todayOnly
                  ? 'brand-gradient border-transparent text-white shadow-sm shadow-brand-600/25'
                  : 'border-slate-300/85 bg-white/80 text-[#0c2338] hover:bg-white dark:border-sky-300/20 dark:bg-slate-900/65 dark:text-sky-100'
              }`}
            >
              <Clock className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
              <span>ယနေ့</span>
            </button>
            {!todayOnly && (
              <select
                aria-label="လ ရွေးရန်"
                value={monthFilter}
                onChange={(e) => {
                  setMonthFilter(e.target.value)
                  setRenderLimit(RENDER_PAGE_SIZE)
                }}
                className={compactSelectCls}
              >
                {monthOpts.map((o) => (
                  <option key={o.value} value={o.value}>
                    {o.label}
                  </option>
                ))}
              </select>
            )}
            {!isAgent && (
              <select
                aria-label="ကိုယ်စားလှယ် စစ်ရန်"
                value={listAgentFilter}
                onChange={(e) => {
                  setListAgentFilter(e.target.value)
                  setRenderLimit(RENDER_PAGE_SIZE)
                }}
                className={compactSelectCls}
              >
                <option value="">ကိုယ်စားလှယ် အားလုံး</option>
                {sortAgentsByCode(agents).map((a) => (
                  <option key={a.id} value={a.id}>
                    {formatAgentOptionLabel(a)}
                  </option>
                ))}
              </select>
            )}
          </div>
          <span className="text-sm text-slate-600 tabular-nums dark:text-sky-200/75">
            {visibleRows.length.toLocaleString('en-US')} ကြိမ်
          </span>
        </div>

        {/* Totals strip for currently filtered rows (U14/U3) */}
        {!loading && !loadError && visibleRows.length > 0 && (
          <div className="glass-surface grid grid-cols-2 gap-3 rounded-2xl border p-3.5 text-xs sm:grid-cols-4">
            <div>
              <div className="flex items-center gap-1 text-slate-600 dark:text-sky-200/75">
                <Clock className="h-3.5 w-3.5 shrink-0 text-slate-500 dark:text-sky-300/70" strokeWidth={ICON_STROKE} aria-hidden="true" />
                <span>မှတ်တမ်း</span>
              </div>
              <div className="mt-1 text-sm font-bold tabular-nums text-[#0c2338] dark:text-sky-50">
                {listTotals.count.toLocaleString('en-US')} ကြိမ်
              </div>
            </div>
            <div>
              <div className="flex items-center gap-1 text-slate-600 dark:text-sky-200/75">
                <Truck className="h-3.5 w-3.5 shrink-0 text-cyan-600 dark:text-cyan-400" strokeWidth={ICON_STROKE} aria-hidden="true" />
                <span>ပို့ဗူး</span>
              </div>
              <div className="mt-1 text-sm font-bold tabular-nums text-[#0c2338] dark:text-sky-50">
                {listTotals.delivered.toLocaleString('en-US')} ဗူး
              </div>
            </div>
            <div>
              <div className="flex items-center gap-1 text-slate-600 dark:text-sky-200/75">
                <WaterBottle20LIcon className="h-3.5 w-3.5 shrink-0 text-brand-600 dark:text-sky-400" strokeWidth={ICON_STROKE} />
                <span>ပြန်အပ်ဗူး</span>
              </div>
              <div className="mt-1 text-sm font-bold tabular-nums text-[#0c2338] dark:text-sky-50">
                {listTotals.returned.toLocaleString('en-US')} ဗူး
              </div>
            </div>
            <div>
              <div className="flex items-center gap-1 text-slate-600 dark:text-sky-200/75">
                <Banknote className="h-3.5 w-3.5 shrink-0 text-emerald-600 dark:text-emerald-400" strokeWidth={ICON_STROKE} aria-hidden="true" />
                <span>{isAgent ? 'စုစုပေါင်း ပေးချေငွေ' : 'စုစုပေါင်း လက်ခံငွေ'}</span>
              </div>
              <div className="mt-1 text-sm font-bold text-brand-700 tabular-nums dark:text-sky-300">
                {formatMMK(listTotals.totalCash)}
              </div>
            </div>
          </div>
        )}

        {loadError ? (
          <Banner
            tone="red"
            action={
              <SecondaryButton size="sm" onClick={() => void loadEntries()} className="shrink-0">
                ပြန်စမ်းပါ
              </SecondaryButton>
            }
          >
            {loadError}
          </Banner>
        ) : loading ? (
          <LoadingState
            text={
              !todayOnly && monthFilter === 'all'
                ? 'မှတ်တမ်း အားလုံး ဖတ်နေပါတယ် — ၅ နှစ်စာ မို့ ခဏ ကြာနိုင်ပါတယ်…'
                : undefined
            }
          />
        ) : visibleRows.length === 0 ? (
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
            {/* Mobile / tablet: cards. */}
            <ul className="space-y-2.5 lg:hidden">
              {displayRows.map((r) => {
                const bottleOnlyRow = isBottleOnlyEntry(r)
                const rec = directory ? receiverName(directory, r) : null
                const linked = linkedByEntry.get(r.id)
                const visitTotalCash = r.amount_collected + (linked?.total ?? 0)
                const time12h = formatTime12hYangon(r.created_at)
                const tripDue = Math.max(0, r.amount - r.amount_collected)
                return (
                  <li key={r.id} className={`${cardCls} p-3.5`}>
                    <div className="flex items-center justify-between gap-2">
                      <div className="font-semibold text-[#0c2338] dark:text-sky-50">
                        {r.agent_name ?? agentName(r.agent_id)}
                      </div>
                      {bottleOnlyRow ? (
                        <span className="inline-flex items-center gap-1 rounded-full bg-sky-100/90 px-2.5 py-0.5 text-xs font-semibold text-brand-700 dark:bg-sky-900/60 dark:text-sky-300">
                          <WaterBottle20LIcon className="h-3.5 w-3.5 shrink-0" strokeWidth={ICON_STROKE} />
                          <span>ဗူးခွံသီးသန့် ပြန်ယူ</span>
                        </span>
                      ) : (
                        <div className="flex items-center gap-1.5">
                          <span
                            className={`inline-flex items-center gap-1 rounded-full px-2 py-0.5 text-xs font-semibold ${
                              tripDue > 0
                                ? 'bg-red-100/90 text-red-700 dark:bg-red-950/60 dark:text-red-300'
                                : 'bg-emerald-100/90 text-emerald-700 dark:bg-emerald-950/60 dark:text-emerald-300'
                            }`}
                          >
                            {tripDue === 0 && (
                              <CheckCircle2 className="h-3.5 w-3.5 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                            )}
                            <span>{tripDue > 0 ? 'ကျန်' : 'ရှင်းပြီး'}</span>
                          </span>
                          <span className="font-bold tabular-nums text-[#0c2338] dark:text-sky-50">
                            {formatMMK(r.amount)}
                          </span>
                        </div>
                      )}
                    </div>
                    {bottleOnlyRow ? (
                      <div className="mt-1 text-sm text-slate-600 dark:text-sky-200/75">
                        {r.entry_date}
                        {time12h ? ` · ${time12h}` : ''} · ပြန်အပ် {r.returned_qty} ဗူး
                        {r.notes ? ` · ${r.notes}` : ''}
                      </div>
                    ) : (
                      <>
                        <div className="mt-1 text-sm text-slate-600 dark:text-sky-200/75">
                          {r.entry_date}
                          {time12h ? ` · ${time12h}` : ''} · ပို့ {r.delivered_qty} · ပြန် {r.returned_qty} ·{' '}
                          {formatMMK(r.unit_price)}/ဗူး
                          {r.notes ? ` · ${r.notes}` : ''}
                        </div>
                        <div className="mt-1 text-sm text-slate-600 dark:text-sky-200/75">
                          {isAgent ? 'ပေးချေပြီး' : 'လက်ခံရရှိငွေ'}{' '}
                          <span className="font-semibold text-[#0c2338] tabular-nums dark:text-sky-50">
                            {formatMMK(visitTotalCash)}
                          </span>{' '}
                          · {isAgent ? 'ကျန်ပေးရန်' : 'ဒီခရီး ကျန်ကြွေး'}{' '}
                          <span
                            className={
                              tripDue > 0
                                ? 'font-semibold text-red-600 tabular-nums dark:text-red-400'
                                : 'font-medium tabular-nums'
                            }
                          >
                            {formatMMK(tripDue)}
                          </span>
                        </div>
                        {renderCashSplitSubline(r, linked)}
                      </>
                    )}
                    {rec && (!isAgent || visitTotalCash > 0 || bottleOnlyRow) && (
                      <div className="mt-1 text-sm text-slate-600 dark:text-sky-200/75">
                        လက်ခံသူ: {rec}
                      </div>
                    )}
                    <div className="mt-2.5 empty:hidden">{rowButtons(r)}</div>
                    <div className="mt-2.5 empty:hidden">{rowPanel(r)}</div>
                  </li>
                )
              })}
            </ul>

            {/* Desktop: table. */}
            <div className={`${cardCls} hidden overflow-x-auto lg:block`}>
              <table className="w-full min-w-[940px] text-sm">
                <thead>
                  <tr className="border-b border-slate-200/80 bg-sky-50/70 text-left text-slate-600 dark:border-sky-300/15 dark:bg-slate-900/60 dark:text-sky-200/75">
                    <th className={`${thCls} pl-4`}>ကိုယ်စားလှယ်</th>
                    <th className={thCls}>ရက်စွဲ / အချိန်</th>
                    <th className={`${thCls} text-right`}>ပို့သည့် ဗူး</th>
                    <th className={`${thCls} text-right`}>ပြန်အပ်သည့် ဗူး</th>
                    <th className={`${thCls} text-right`}>ဈေးနှုန်း (၁ ဗူး)</th>
                    <th className={`${thCls} text-right`}>
                      {isAgent ? 'ပေးရန် စုစုပေါင်း' : 'ဒီခရီး ကျသင့်ငွေ'}
                    </th>
                    <th className={`${thCls} text-right`}>
                      {isAgent ? 'ပေးချေပြီး (ကျပ်)' : 'လက်ခံရရှိငွေ (ကျပ်)'}
                    </th>
                    <th className={`${thCls} text-right`}>
                      {isAgent ? 'ကျန်ပေးရန်' : 'ဒီခရီး ကျန်ကြွေး'}
                    </th>
                    <th className={`${thCls} pr-4`}>
                      <span className="sr-only">လုပ်ဆောင်ချက်</span>
                    </th>
                  </tr>
                </thead>
                <tbody>
                  {displayRows.map((r) => {
                    const panel = rowPanel(r)
                    const bottleOnlyRow = isBottleOnlyEntry(r)
                    const rec = directory ? receiverName(directory, r) : null
                    const linked = linkedByEntry.get(r.id)
                    const visitTotalCash = r.amount_collected + (linked?.total ?? 0)
                    const time12h = formatTime12hYangon(r.created_at)
                    const tripDue = Math.max(0, r.amount - r.amount_collected)
                    return (
                      <Fragment key={r.id}>
                        <tr className="border-b border-slate-200/60 align-top last:border-0 dark:border-sky-300/10">
                          <td className="px-3 py-3 pl-4">
                            <div className="flex flex-wrap items-center gap-1.5">
                              <span className="font-medium text-[#0c2338] dark:text-sky-50">
                                {r.agent_name ?? agentName(r.agent_id)}
                              </span>
                              {bottleOnlyRow && (
                                <span className="inline-flex items-center gap-1 rounded-full bg-sky-100/90 px-2 py-0.5 text-xs font-semibold text-brand-700 dark:bg-sky-900/60 dark:text-sky-300">
                                  <WaterBottle20LIcon className="h-3.5 w-3.5 shrink-0" strokeWidth={ICON_STROKE} />
                                  <span>ဗူးခွံသီးသန့် ပြန်ယူ</span>
                                </span>
                              )}
                            </div>
                            {r.notes && (
                              <div className="text-xs text-slate-500 dark:text-sky-200/65">{r.notes}</div>
                            )}
                          </td>
                          <td className={`${tdCls} whitespace-nowrap`}>
                            <div>{r.entry_date}</div>
                            {time12h && (
                              <div className="text-xs text-slate-500 dark:text-sky-200/70">
                                {time12h}
                              </div>
                            )}
                          </td>
                          <td className={`${tdCls} text-right`}>
                            {bottleOnlyRow ? '—' : r.delivered_qty}
                          </td>
                          <td className={`${tdCls} text-right`}>
                            {bottleOnlyRow ? `ပြန်အပ် ${r.returned_qty} ဗူး` : r.returned_qty}
                          </td>
                          <td className={`${tdCls} text-right`}>
                            {bottleOnlyRow ? '—' : formatMMK(r.unit_price)}
                          </td>
                          <td className={`${tdCls} text-right font-semibold`}>
                            {bottleOnlyRow ? '—' : formatMMK(r.amount)}
                          </td>
                          <td className={`${tdCls} text-right`}>
                            <div className="font-medium">
                              {bottleOnlyRow ? '—' : formatMMK(visitTotalCash)}
                            </div>
                            {!bottleOnlyRow && renderCashSplitSubline(r, linked)}
                            {rec && (!isAgent || visitTotalCash > 0 || bottleOnlyRow) && (
                              <div className="text-xs font-normal text-slate-500 dark:text-sky-200/65">
                                လက်ခံသူ: {rec}
                              </div>
                            )}
                          </td>
                          <td
                            className={`${tdCls} text-right ${
                              !bottleOnlyRow && tripDue > 0
                                ? 'font-semibold text-red-600 dark:text-red-400'
                                : ''
                            }`}
                          >
                            {bottleOnlyRow ? '—' : formatMMK(tripDue)}
                          </td>
                          <td className="px-3 py-2 pr-4">{rowButtons(r)}</td>
                        </tr>
                        {panel && (
                          <tr className="border-b border-slate-200/60 last:border-0 dark:border-sky-300/10">
                            <td colSpan={9} className="px-4 pb-3">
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

            {visibleRows.length > RENDER_PAGE_SIZE && (
              <div className="space-y-2">
                <p className="text-center text-sm text-slate-600 dark:text-sky-200/75">
                  {displayRows.length} / {visibleRows.length} မှတ်တမ်း
                </p>
                {displayRows.length < visibleRows.length && (
                  <SecondaryButton
                    onClick={() => setRenderLimit((n) => n + RENDER_PAGE_SIZE)}
                    className="w-full"
                  >
                    နောက်ထပ် ၂၀၀ ကြည့်ရန်
                  </SecondaryButton>
                )}
              </div>
            )}
          </>
        )}
      </div>
    </div>
  )
}
