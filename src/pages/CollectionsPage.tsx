import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { Link } from 'react-router-dom'
import { supabase } from '../lib/supabase'
import { friendlyError } from '../lib/friendlyError'
import { dailySummaryCsv } from '../lib/exports'
import { formatMMK, personName, todayYangon, type Agent, type Profile } from '../lib/types'
import { FACE_TIERS, cardTierForSales } from '../lib/cardFace'
import { formatTime12hYangon } from '../lib/entrySafety'
import {
  PAYMENT_METHOD_LABELS,
  buildCollectionsLedger,
  computeCollectionsGrandTotals,
  computeCollectionsReportStats,
  filterWalletAgents,
  formatSignedStripBalance,
  matchesCashHolder,
  monthDateBounds,
  type AgentSummaryTotals,
  type CollectionsDamageChargeLite,
  type CollectionsEntryLite,
  type CollectionsLedgerSource,
  type CollectionsPaymentLite,
  type CollectionsWriteOffLite,
} from '../lib/paymentsHelpers'
import { Banknote, ChevronDown, Download, Search, Wallet } from 'lucide-react'
import { ICON_STROKE } from '../components/icons'
import {
  Banner,
  Card,
  CardTitle,
  EmptyState,
  Field,
  LoadingState,
  PageHeader,
  SecondaryButton,
  StatCard,
  cardCls,
  inputCls,
} from '../components/ui'

const detailBtnCls =
  'inline-flex min-h-[44px] shrink-0 items-center rounded-xl border border-sky-200/80 bg-sky-50/80 px-3.5 text-sm font-medium text-sky-700 transition hover:bg-sky-100/80 active:scale-[0.98] dark:border-sky-400/20 dark:bg-sky-950/40 dark:text-sky-300 dark:hover:bg-sky-900/50'

const linkBtnCls =
  'glass-surface inline-flex min-h-[44px] shrink-0 items-center rounded-xl border px-3 text-sm font-medium text-slate-700 transition hover:bg-sky-50/70 active:scale-[0.98] dark:text-slate-200 dark:hover:bg-slate-800/60'

const PAGE_SIZE = 1000
const LEDGER_PAGE_STEP = 300

/**
 * Fetch agent_payments with report filters applied server-side, paging past
 * the 1,000-row cap. Uses coalesce(received_by, created_by) cash-holder
 * attribution for the `by` filter (U2/P3) and matches the new M8 descending
 * index `(payment_date desc, created_at desc, id desc)`.
 */
async function fetchPaymentsFiltered(f: {
  agent: string
  from: string
  to: string
  by: string
}): Promise<CollectionsPaymentLite[]> {
  const out: CollectionsPaymentLite[] = []
  for (let start = 0; ; start += PAGE_SIZE) {
    let q = supabase
      .from('agent_payments')
      .select(
        'id, agent_id, agent_name, payment_date, amount, method, kind, notes, created_by, received_by, source_entry_id, created_at',
      )
      .order('payment_date', { ascending: false })
      .order('created_at', { ascending: false })
      .order('id', { ascending: false })
    if (f.agent) q = q.eq('agent_id', f.agent)
    if (f.from) q = q.gte('payment_date', f.from)
    if (f.to) q = q.lte('payment_date', f.to)
    if (f.by) {
      // U2 (P3): coalesce(received_by, created_by) = f.by
      q = q.or(`received_by.eq.${f.by},and(received_by.is.null,created_by.eq.${f.by})`)
    }
    const { data, error } = await q.range(start, start + PAGE_SIZE - 1)
    if (error) throw new Error(error.message)
    const page = (data ?? []) as CollectionsPaymentLite[]
    out.push(...page)
    if (page.length < PAGE_SIZE) break
  }
  return f.by ? out.filter((r) => matchesCashHolder(r, f.by)) : out
}

/** Fetch one agent's rows from a table, paging past the 1,000-row cap. */
async function fetchAgentRows<T>(table: string, columns: string, agentId: string): Promise<T[]> {
  const out: T[] = []
  for (let start = 0; ; start += PAGE_SIZE) {
    const { data, error } = await supabase
      .from(table)
      .select(columns)
      .eq('agent_id', agentId)
      .order('created_at', { ascending: true })
      .order('id', { ascending: true })
      .range(start, start + PAGE_SIZE - 1)
    if (error) throw new Error(error.message)
    const page = (data ?? []) as T[]
    out.push(...page)
    if (page.length < PAGE_SIZE) break
  }
  return out
}

const EMPTY_TOTALS: AgentSummaryTotals = {
  sales: 0,
  cash: 0,
  payments: 0,
  writeOffs: 0,
  damageCharges: 0,
  outstanding: 0,
}

export default function CollectionsPage() {
  const [agents, setAgents] = useState<Agent[]>([])
  // Per-agent all-time totals from the set-based collections_summary RPC (0064).
  const [totals, setTotals] = useState<Map<string, AgentSummaryTotals>>(new Map())
  // Raw rows for expanded agent ledgers, loaded on demand per agent.
  const [ledger, setLedger] = useState<Record<string, CollectionsLedgerSource>>({})
  const [ledgerBusyId, setLedgerBusyId] = useState<string | null>(null)
  const [ledgerError, setLedgerError] = useState<string | null>(null)
  const [loading, setLoading] = useState(true)
  const [msg, setMsg] = useState<string | null>(null)
  const [csvBusy, setCsvBusy] = useState(false)
  const [csvMsg, setCsvMsg] = useState<string | null>(null)
  const [expandedId, setExpandedId] = useState<string | null>(null)
  const [openId, setOpenId] = useState<string | null>(null)
  const [ledgerShown, setLedgerShown] = useState(LEDGER_PAGE_STEP)

  // U13 (P19): Wallet stack search + debt-only filter + card scroll refs.
  const [stackQuery, setStackQuery] = useState('')
  const [stackDebtOnly, setStackDebtOnly] = useState(false)
  const cardRefs = useRef<Record<string, HTMLDivElement | null>>({})

  // U12 (P18) + U16 (P22): Lazy bottom report, defaulting to current Yangon month.
  const defaultMonthBounds = useMemo(() => {
    const today = todayYangon()
    return { from: monthDateBounds(today.slice(0, 7)).from, to: today }
  }, [])
  const [reportActivated, setReportActivated] = useState(false)
  const [reportLoading, setReportLoading] = useState(false)
  const [reportError, setReportError] = useState<string | null>(null)
  const [payments, setPayments] = useState<CollectionsPaymentLite[]>([])
  const [profiles, setProfiles] = useState<Pick<Profile, 'id' | 'username' | 'display_name'>[]>([])
  const [profilesLoaded, setProfilesLoaded] = useState(false)
  const [fAgent, setFAgent] = useState('')
  const [fFrom, setFFrom] = useState(defaultMonthBounds.from)
  const [fTo, setFTo] = useState(defaultMonthBounds.to)
  const [fBy, setFBy] = useState('')
  const [reportShown, setReportShown] = useState(100)
  const reportSectionRef = useRef<HTMLDivElement | null>(null)
  const reportReqRef = useRef(0)

  useEffect(() => {
    setReportShown(100)
  }, [fAgent, fFrom, fTo, fBy])

  useEffect(() => {
    setLedgerShown(LEDGER_PAGE_STEP)
  }, [expandedId])

  // U12 (P18): Mount fetches ONLY collections_summary() + agents.
  const loadSummary = useCallback(async (clearLedgerCache = false) => {
    setLoading(true)
    setMsg(null)
    try {
      const [{ data: ag, error: agErr }, { data: sum, error: sumErr }] = await Promise.all([
        supabase.from('agents').select('*').order('created_at'),
        supabase.rpc('collections_summary'),
      ])
      if (agErr) throw new Error(agErr.message)
      if (sumErr) throw new Error(sumErr.message)
      setAgents((ag ?? []) as Agent[])
      const m = new Map<string, AgentSummaryTotals>()
      for (const r of (sum ?? []) as {
        agent_id: string
        sales: number
        cash: number
        payments: number
        write_offs: number
        damage_charges?: number
        outstanding: number
      }[]) {
        m.set(r.agent_id, {
          sales: Number(r.sales) || 0,
          cash: Number(r.cash) || 0,
          payments: Number(r.payments) || 0,
          writeOffs: Number(r.write_offs) || 0,
          damageCharges: Number(r.damage_charges) || 0,
          outstanding: Number(r.outstanding) || 0,
        })
      }
      setTotals(m)
      if (clearLedgerCache) {
        setLedger({})
      }
    } catch (err) {
      setMsg(friendlyError(err))
    }
    setLoading(false)
  }, [])

  useEffect(() => {
    loadSummary(false)
  }, [loadSummary])

  // U12 (P18): Activate lazy report when scrolled into view (or on filter/tap).
  useEffect(() => {
    if (loading || reportActivated) return
    const el = reportSectionRef.current
    if (!el || typeof IntersectionObserver === 'undefined') return
    const obs = new IntersectionObserver(
      (entries) => {
        if (entries.some((e) => e.isIntersecting)) {
          setReportActivated(true)
          obs.disconnect()
        }
      },
      { rootMargin: '120px' },
    )
    obs.observe(el)
    return () => obs.disconnect()
  }, [loading, reportActivated])

  // Load profiles lazily once the report is activated.
  useEffect(() => {
    if (!reportActivated || profilesLoaded) return
    let cancelled = false
    supabase
      .from('profiles')
      .select('id, username, display_name')
      .order('username')
      .then(({ data, error }) => {
        if (cancelled) return
        if (!error) {
          setProfiles((data ?? []) as Pick<Profile, 'id' | 'username' | 'display_name'>[])
          setProfilesLoaded(true)
        }
      })
    return () => {
      cancelled = true
    }
  }, [reportActivated, profilesLoaded])

  // Lazy report payments fetch (only once activated; refetches on filter change).
  const loadReport = useCallback(async () => {
    const req = ++reportReqRef.current
    setReportLoading(true)
    setReportError(null)
    try {
      const rows = await fetchPaymentsFiltered({
        agent: fAgent,
        from: fFrom,
        to: fTo,
        by: fBy,
      })
      if (req !== reportReqRef.current) return
      setPayments(rows)
    } catch (err) {
      if (req !== reportReqRef.current) return
      setReportError(friendlyError(err))
    } finally {
      if (req === reportReqRef.current) {
        setReportLoading(false)
      }
    }
  }, [fAgent, fFrom, fTo, fBy])

  useEffect(() => {
    if (!reportActivated) return
    loadReport()
  }, [reportActivated, loadReport])

  // U1 (P1) + U8 (P7): Fetch one agent's complete money ledger (entries +
  // payments + write_offs + agent_damage_charges), with explicit refresh helper.
  const fetchAgentLedger = useCallback(async (agentId: string) => {
    setLedgerBusyId(agentId)
    setLedgerError(null)
    try {
      const [en, pm, wo, dmg] = await Promise.all([
        fetchAgentRows<CollectionsEntryLite>(
          'daily_entries',
          'id, agent_id, entry_date, delivered_qty, returned_qty, amount, amount_collected, created_at',
          agentId,
        ),
        fetchAgentRows<CollectionsPaymentLite>(
          'agent_payments',
          'id, agent_id, agent_name, payment_date, amount, method, kind, notes, created_by, received_by, source_entry_id, created_at',
          agentId,
        ),
        fetchAgentRows<CollectionsWriteOffLite>(
          'write_offs',
          'id, agent_id, writeoff_date, amount, created_at',
          agentId,
        ),
        fetchAgentRows<CollectionsDamageChargeLite>(
          'agent_damage_charges',
          'id, agent_id, charge_date, item_name, qty, total, created_at',
          agentId,
        ),
      ])
      setLedger((prev) => ({
        ...prev,
        [agentId]: { entries: en, payments: pm, writeOffs: wo, damageCharges: dmg },
      }))
    } catch (err) {
      setLedgerError(friendlyError(err))
    } finally {
      setLedgerBusyId((cur) => (cur === agentId ? null : cur))
    }
  }, [])

  useEffect(() => {
    if (!expandedId || ledger[expandedId]) return
    fetchAgentLedger(expandedId)
  }, [expandedId, ledger, fetchAgentLedger])

  // Refresh expanded agent's ledger + summary totals (U8/P7).
  const refreshExpandedLedger = useCallback(
    async (agentId: string) => {
      await Promise.all([fetchAgentLedger(agentId), loadSummary(false)])
    },
    [fetchAgentLedger, loadSummary],
  )

  // U13 (P19): Scroll opened wallet card into view.
  useEffect(() => {
    if (!openId) return
    const el = cardRefs.current[openId]
    if (el) {
      el.scrollIntoView({ behavior: 'smooth', block: 'nearest' })
    }
  }, [openId])

  async function onDailyCsv() {
    setCsvBusy(true)
    setCsvMsg(null)
    try {
      const filename = await dailySummaryCsv(todayYangon())
      setCsvMsg(`${filename} ကို ဒေါင်းလုပ် လုပ်ပြီးပါပြီ`)
    } catch (e) {
      setCsvMsg(e instanceof Error ? friendlyError(e) : 'CSV ထုတ်၍ မရပါ')
    }
    setCsvBusy(false)
  }

  const agentName = useMemo(() => {
    const m = new Map(agents.map((a) => [a.id, a.name]))
    return (id: string | null) => (id ? (m.get(id) ?? '—') : '—')
  }, [agents])

  const usernameOf = useMemo(() => {
    const m = new Map(profiles.map((p) => [p.id, personName(p)]))
    return (id: string | null) => (id ? (m.get(id) ?? 'အခြား ဝန်ထမ်း') : '—')
  }, [profiles])

  const tierByAgent = useMemo(
    () =>
      new Map(
        agents.map((a) => [a.id, cardTierForSales(totals.get(a.id)?.sales ?? 0)] as const),
      ),
    [agents, totals],
  )

  const expandedLedger = useMemo(() => {
    if (!expandedId) return []
    const src = ledger[expandedId]
    if (!src) return []
    return buildCollectionsLedger(src, expandedId)
  }, [expandedId, ledger])
  const visibleLedger = expandedLedger.slice(-ledgerShown)

  const allVisibleAgents = useMemo(
    () =>
      agents.filter((a) => {
        if (a.active) return true
        const t = totals.get(a.id)
        return (
          t !== undefined &&
          (t.sales !== 0 ||
            t.cash !== 0 ||
            t.payments !== 0 ||
            t.writeOffs !== 0 ||
            t.damageCharges !== 0 ||
            t.outstanding !== 0)
        )
      }),
    [agents, totals],
  )

  // U16 (P22): Grand totals across all visible agents (always reflects whole factory).
  const grandTotals = useMemo(
    () => computeCollectionsGrandTotals(allVisibleAgents, totals),
    [allVisibleAgents, totals],
  )

  // U13 (P19): Stack search + debt-only filter.
  const visibleAgents = useMemo(
    () => filterWalletAgents(allVisibleAgents, totals, stackQuery, stackDebtOnly),
    [allVisibleAgents, totals, stackQuery, stackDebtOnly],
  )

  const filteredPayments = payments
  const visiblePayments = filteredPayments.slice(0, reportShown)
  const reportStats = useMemo(
    () => computeCollectionsReportStats(filteredPayments),
    [filteredPayments],
  )

  function toggleCardOpen(id: string) {
    setOpenId((cur) => {
      const next = cur === id ? null : id
      // U13 (P19): Closing a card unmounts its expanded ledger.
      if (next !== id && expandedId === id) {
        setExpandedId(null)
      }
      return next
    })
  }

  const thCls = 'px-3 py-3 font-medium'
  const tdCls = 'px-3 py-3 tabular-nums'

  return (
    <div className="space-y-4 lg:space-y-6">
      <PageHeader
        title="ကောက်ခံမှုနှင့် ကြွေးစာရင်း"
        subtitle="ကိုယ်စားလှယ်အလိုက် ကျသင့်ငွေ၊ ကောက်ခံငွေနှင့် ကျန်ကြွေး ကြည့်ရန်"
      />

      <div className="flex flex-wrap items-center gap-2">
        <SecondaryButton onClick={onDailyCsv} disabled={csvBusy}>
          <span className="inline-flex items-center gap-1.5">
            <Download className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
            <span>{csvBusy ? 'ထုတ်နေပါတယ်…' : 'နေ့စဉ် CSV ထုတ်မည်'}</span>
          </span>
        </SecondaryButton>
        {csvMsg && <p className="text-sm">{csvMsg}</p>}
      </div>

      {msg && (
        <Banner
          tone="red"
          action={
            <SecondaryButton size="sm" onClick={() => loadSummary(true)}>
              ပြန်စမ်းပါ
            </SecondaryButton>
          }
        >
          <span role="alert">{msg}</span>
        </Banner>
      )}

      {loading ? (
        <LoadingState />
      ) : (
        <>
          {/* U16 (P22): Grand-total header above the wallet stack */}
          <div className="grid grid-cols-2 gap-2.5">
            <StatCard
              label={`စုစုပေါင်း ရရန်ကြွေး (${grandTotals.owedCount} ဦး)`}
              value={formatMMK(grandTotals.totalOwed)}
              tone="danger"
              icon={<Wallet className="h-4 w-4" strokeWidth={ICON_STROKE} />}
            />
            <StatCard
              label={`စုစုပေါင်း ပိုပေးထားငွေ (${grandTotals.overpaidCount} ဦး)`}
              value={
                <span className="text-emerald-700 dark:text-emerald-400">
                  {formatMMK(grandTotals.totalOverpaid)}
                </span>
              }
              icon={<Banknote className="h-4 w-4" strokeWidth={ICON_STROKE} />}
              iconCls="bg-emerald-100/90 text-emerald-700 dark:bg-emerald-950/60 dark:text-emerald-300"
            />
          </div>

          {/* U13 (P19): Stack search + debt-only filter */}
          <div className="flex flex-wrap items-center gap-2">
            <div className="relative min-w-[200px] flex-1">
              <Search
                strokeWidth={ICON_STROKE}
                className="pointer-events-none absolute top-1/2 left-3.5 h-4 w-4 -translate-y-1/2 text-slate-400 dark:text-slate-500"
                aria-hidden="true"
              />
              <input
                type="search"
                value={stackQuery}
                onChange={(e) => setStackQuery(e.target.value)}
                placeholder="ကုဒ် သို့မဟုတ် အမည် ရှာရန်…"
                className={`${inputCls} pl-10`}
                aria-label="ကိုယ်စားလှယ် ရှာရန်"
              />
            </div>
            <button
              type="button"
              onClick={() => setStackDebtOnly((v) => !v)}
              aria-pressed={stackDebtOnly}
              className={`inline-flex min-h-[44px] items-center rounded-xl border px-3.5 text-sm font-medium transition active:scale-[0.98] ${
                stackDebtOnly
                  ? 'brand-gradient border-transparent text-white shadow-sm'
                  : 'glass-surface text-slate-700 hover:bg-sky-50/70 dark:text-slate-200 dark:hover:bg-slate-800/60'
              }`}
            >
              ကြွေးရှိသူများသာ
            </button>
          </div>

          {/* Owner-approved Wallet Stack (behaviour fixes only — U13/P19) */}
          <div>
            {visibleAgents.map((a, idx) => {
              const t = totals.get(a.id) ?? EMPTY_TOTALS
              const open = openId === a.id
              const expanded = open && expandedId === a.id
              const prevOpen = idx > 0 && openId === visibleAgents[idx - 1]?.id
              const stacked = !open && idx > 0 && !prevOpen
              const tier = FACE_TIERS[a.closed_at ? 'black' : (tierByAgent.get(a.id) ?? 'black')]
              return (
                <div
                  key={a.id}
                  ref={(el) => {
                    cardRefs.current[a.id] = el
                  }}
                  style={{ marginTop: idx === 0 ? 0 : stacked ? -108 : 12 }}
                  className="transition-all duration-300 ease-out motion-reduce:transition-none"
                >
                  <button
                    type="button"
                    onClick={() => toggleCardOpen(a.id)}
                    aria-expanded={open}
                    style={{ background: tier.bg }}
                    className={`relative flex h-[168px] w-full flex-col justify-between p-4 text-left shadow-[0_-8px_18px_rgba(0,0,0,0.35)] lg:h-[184px] ${tier.text} ${tier.extra} ${open ? 'rounded-t-2xl' : 'rounded-2xl'}`}
                  >
                    <span className="flex w-full items-center justify-between gap-2">
                      {/* U13 (P19): Code always visible, name truncates with ellipsis */}
                      <span className="flex min-w-0 flex-1 items-baseline gap-1.5 overflow-hidden">
                        {a.code && (
                          <span className={`shrink-0 text-xs font-semibold ${tier.sub}`}>
                            {a.code}
                          </span>
                        )}
                        <span className="truncate font-semibold">{a.name}</span>
                        {!a.active && (
                          <span className={`shrink-0 text-xs ${tier.sub}`}>(ပိတ်ထားသည်)</span>
                        )}
                      </span>
                      <span className="flex shrink-0 items-center gap-1.5">
                        {/* U13 (P19): Explicit sign & text prefix, not colour alone */}
                        <span
                          className={`whitespace-nowrap text-sm font-bold tabular-nums ${t.outstanding < 0 ? tier.neg : ''}`}
                        >
                          {formatSignedStripBalance(t.outstanding)}
                        </span>
                        <ChevronDown
                          strokeWidth={2.2}
                          className={`h-5 w-5 shrink-0 opacity-70 transition-transform ${open ? 'rotate-180' : ''}`}
                          aria-hidden="true"
                        />
                      </span>
                    </span>
                    <span className="block w-full space-y-1.5">
                      <span className="flex items-center justify-between gap-3">
                        <span className="min-w-0">
                          <span className={`block text-xs ${tier.faint}`}>
                            {t.outstanding < 0 ? 'ပိုပေးထားငွေ' : 'ကျန်ကြွေး'}
                          </span>
                          <span className="block text-[28px] font-bold leading-[1.3] tabular-nums">
                            {formatMMK(Math.abs(t.outstanding))}
                          </span>
                        </span>
                        <span
                          aria-hidden="true"
                          className={`pointer-events-none shrink-0 opacity-25 ${tier.text}`}
                        >
                          <svg width="52" height="36" viewBox="0 0 52 36" fill="none">
                            <circle cx="18" cy="18" r="15" stroke="currentColor" strokeWidth="2" />
                            <circle cx="34" cy="18" r="15" stroke="currentColor" strokeWidth="2" />
                          </svg>
                        </span>
                      </span>
                      <span className={`block w-full text-xs ${tier.sub}`}>
                        ကျသင့်ငွေ {formatMMK(t.sales)} · ကောက်ခံပြီး{' '}
                        {formatMMK(t.cash + t.payments)}
                      </span>
                    </span>
                  </button>
                  <div
                    aria-hidden={!open}
                    inert={!open}
                    className={`grid transition-[grid-template-rows] duration-300 ease-out motion-reduce:transition-none ${open ? '[grid-template-rows:1fr]' : '[grid-template-rows:0fr]'}`}
                  >
                    <div className="min-h-0 overflow-hidden">
                      <div className="glass-surface rounded-b-2xl border border-t-0 p-4 lg:p-5">
                        {/* U13 (P19) + U16 (P22): 44px action buttons + open-card links */}
                        <div className="flex flex-wrap items-center justify-between gap-2">
                          <div className="flex flex-wrap gap-2">
                            <Link
                              to={`/agents/${a.id}`}
                              tabIndex={open ? undefined : -1}
                              className={linkBtnCls}
                            >
                              ကိုယ်စားလှယ် စာမျက်နှာ
                            </Link>
                            <Link
                              to={`/payments?agent=${a.id}`}
                              tabIndex={open ? undefined : -1}
                              className={linkBtnCls}
                            >
                              ငွေကောက်ခံရန်
                            </Link>
                          </div>
                          <button
                            type="button"
                            tabIndex={open ? undefined : -1}
                            onClick={() => setExpandedId(expanded ? null : a.id)}
                            className={detailBtnCls}
                          >
                            {expanded ? 'ပိတ်ရန်' : 'အသေးစိတ် စာရင်း'}
                          </button>
                        </div>
                        {/* U1 (P1): 5 breakdown tiles including damage charges */}
                        <div className="mt-3 grid grid-cols-2 gap-2.5 text-sm lg:grid-cols-5">
                          <div className="rounded-xl border border-sky-200/60 bg-sky-50/55 p-2.5 dark:border-sky-300/15 dark:bg-slate-800/55">
                            <div className="text-xs font-medium text-slate-600 dark:text-slate-400">
                              စုစုပေါင်း ကျသင့်ငွေ
                            </div>
                            <div className="mt-1 font-semibold tabular-nums">
                              {formatMMK(t.sales)}
                            </div>
                          </div>
                          <div className="rounded-xl border border-sky-200/60 bg-sky-50/55 p-2.5 dark:border-sky-300/15 dark:bg-slate-800/55">
                            <div className="text-xs font-medium text-slate-600 dark:text-slate-400">
                              ပို့ချိန် လက်ခံရရှိငွေ
                            </div>
                            <div className="mt-1 font-semibold tabular-nums">
                              {formatMMK(t.cash)}
                            </div>
                          </div>
                          <div className="rounded-xl border border-sky-200/60 bg-sky-50/55 p-2.5 dark:border-sky-300/15 dark:bg-slate-800/55">
                            <div className="text-xs font-medium text-slate-600 dark:text-slate-400">
                              နောက်မှ ကောက်ခံငွေ
                            </div>
                            <div className="mt-1 font-semibold tabular-nums">
                              {formatMMK(t.payments)}
                            </div>
                          </div>
                          <div className="rounded-xl border border-sky-200/60 bg-sky-50/55 p-2.5 dark:border-sky-300/15 dark:bg-slate-800/55">
                            <div className="text-xs font-medium text-slate-600 dark:text-slate-400">
                              ကြွေးပယ်ဖျက်
                            </div>
                            <div className="mt-1 font-semibold tabular-nums">
                              {formatMMK(t.writeOffs)}
                            </div>
                          </div>
                          <div className="rounded-xl border border-sky-200/60 bg-sky-50/55 p-2.5 dark:border-sky-300/15 dark:bg-slate-800/55">
                            <div className="text-xs font-medium text-slate-600 dark:text-slate-400">
                              ပျက်စီးမှု ဒဏ်ကြေး
                            </div>
                            <div className="mt-1 font-semibold tabular-nums">
                              {formatMMK(t.damageCharges)}
                            </div>
                          </div>
                        </div>
                        <div className="mt-3 flex items-center justify-between border-t border-sky-100/80 pt-3 dark:border-sky-300/15">
                          <span className="text-sm font-semibold">
                            {t.outstanding < 0 ? 'ပိုပေးထားငွေ' : 'ကျန်ကြွေး'}
                          </span>
                          <span
                            className={`font-bold tabular-nums ${t.outstanding > 0 ? 'text-red-600 dark:text-red-400' : ''}`}
                          >
                            {formatMMK(Math.abs(t.outstanding))}
                          </span>
                        </div>
                        {/* Expanded ledger unmounts when card closes (U13/P19) */}
                        {expanded && (
                          <div className="mt-3 border-t border-sky-100/80 pt-3 dark:border-sky-300/15">
                            <div className="mb-2 flex items-center justify-between gap-2">
                              <span className="text-xs font-medium text-slate-600 dark:text-slate-400">
                                ငွေစာရင်း အသေးစိတ် ({expandedLedger.length} ခု)
                              </span>
                              <SecondaryButton
                                size="sm"
                                disabled={ledgerBusyId === a.id}
                                onClick={() => refreshExpandedLedger(a.id)}
                              >
                                {ledgerBusyId === a.id ? 'ဖတ်နေပါတယ်…' : 'ပြန်ဖတ်ရန်'}
                              </SecondaryButton>
                            </div>
                            {ledgerError && (
                              <p className="mb-2 text-xs text-red-600 dark:text-red-400" role="alert">
                                {ledgerError}
                              </p>
                            )}
                            {!ledger[a.id] ? (
                              <LoadingState />
                            ) : (
                              <>
                                {expandedLedger.length > ledgerShown && (
                                  <div className="mb-2 text-center">
                                    <SecondaryButton
                                      size="sm"
                                      onClick={() =>
                                        setLedgerShown((n) => n + LEDGER_PAGE_STEP)
                                      }
                                    >
                                      ထပ်ပြမည် ({Math.min(ledgerShown, expandedLedger.length)}/
                                      {expandedLedger.length})
                                    </SecondaryButton>
                                  </div>
                                )}
                                <ul className="divide-y divide-sky-100/80 dark:divide-sky-300/10">
                                  {visibleLedger.map(({ line, balance }) => {
                                    const timeStr = formatTime12hYangon(line.createdAt)
                                    return (
                                      <li
                                        key={line.key}
                                        className="flex items-center justify-between gap-2 py-2.5 text-sm"
                                      >
                                        <div>
                                          <span className="font-medium">{line.label}</span>{' '}
                                          <span className="text-slate-600 dark:text-slate-400">
                                            {line.date}
                                            {timeStr ? ` · ${timeStr}` : ''}
                                            {line.detail ? ` · ${line.detail}` : ''}
                                          </span>
                                        </div>
                                        <div className="text-right">
                                          {!line.bottleOnly && (
                                            <div className="font-medium tabular-nums">
                                              {line.delta >= 0 ? '+' : ''}
                                              {formatMMK(line.delta)}
                                            </div>
                                          )}
                                          <div className="text-xs text-slate-600 tabular-nums dark:text-slate-400">
                                            ကျန် {formatMMK(balance)}
                                          </div>
                                        </div>
                                      </li>
                                    )
                                  })}
                                  {expandedLedger.length === 0 && (
                                    <li className="py-2.5 text-sm text-slate-600 dark:text-slate-400">
                                      စာရင်း မရှိသေးပါ
                                    </li>
                                  )}
                                </ul>
                              </>
                            )}
                          </div>
                        )}
                      </div>
                    </div>
                  </div>
                </div>
              )
            })}
            {visibleAgents.length === 0 && <EmptyState text="ကိုယ်စားလှယ် မရှိသေးပါ" />}
          </div>

          {/* U12 (P18) + U2 (P3) + U15 (P21) + U16 (P22): Lazy Collections Report */}
          <div ref={reportSectionRef} className="space-y-3">
            <Card className="space-y-3">
              <div className="flex flex-wrap items-center justify-between gap-2">
                <CardTitle>ကောက်ခံမှု အစီရင်ခံစာ</CardTitle>
                {!reportActivated && (
                  <SecondaryButton size="sm" onClick={() => setReportActivated(true)}>
                    အစီရင်ခံစာ ဖွင့်ရန်
                  </SecondaryButton>
                )}
              </div>
              <div className="grid grid-cols-2 gap-2.5 lg:grid-cols-4">
                <Field label="ကိုယ်စားလှယ်">
                  <select
                    value={fAgent}
                    onChange={(e) => {
                      setReportActivated(true)
                      setFAgent(e.target.value)
                    }}
                    className={inputCls}
                  >
                    <option value="">အားလုံး</option>
                    {agents.map((a) => (
                      <option key={a.id} value={a.id}>
                        {a.name}
                      </option>
                    ))}
                  </select>
                </Field>
                <Field label="ထည့်သွင်းသူ">
                  <select
                    value={fBy}
                    onFocus={() => setReportActivated(true)}
                    onChange={(e) => {
                      setReportActivated(true)
                      setFBy(e.target.value)
                    }}
                    className={inputCls}
                  >
                    <option value="">အားလုံး</option>
                    {profiles.map((p) => (
                      <option key={p.id} value={p.id}>
                        {personName(p)}
                      </option>
                    ))}
                  </select>
                </Field>
                <Field label="ရက်စွဲ မှ">
                  <input
                    type="date"
                    value={fFrom}
                    onChange={(e) => {
                      setReportActivated(true)
                      setFFrom(e.target.value)
                    }}
                    className={inputCls}
                  />
                </Field>
                <Field label="ရက်စွဲ အထိ">
                  <input
                    type="date"
                    value={fTo}
                    onChange={(e) => {
                      setReportActivated(true)
                      setFTo(e.target.value)
                    }}
                    className={inputCls}
                  />
                </Field>
              </div>
              {(fFrom || fTo) && (
                <div>
                  <SecondaryButton
                    size="sm"
                    onClick={() => {
                      setReportActivated(true)
                      setFFrom('')
                      setFTo('')
                    }}
                  >
                    ရက်အပိုင်း ရှင်းရန်
                  </SecondaryButton>
                </div>
              )}
              {reportActivated && !reportLoading && !reportError && (
                <div className="glass-brand rounded-2xl border px-4 py-3 text-sm font-medium tabular-nums">
                  <div className="flex items-center gap-2">
                    <Banknote className="h-4 w-4 shrink-0 text-sky-600 dark:text-sky-400" strokeWidth={ICON_STROKE} aria-hidden="true" />
                    <span>
                      စုစုပေါင်း {reportStats.count} ခု · {formatMMK(reportStats.total)} ·
                      ကိုယ်စားလှယ် {reportStats.agentCount} ဦး
                    </span>
                  </div>
                  <span className="mt-1 block text-xs font-normal text-slate-700 dark:text-slate-300">
                    ငွေသား {formatMMK(reportStats.cash)} · ဒစ်ဂျစ်တယ်{' '}
                    {formatMMK(reportStats.digital)}
                  </span>
                </div>
              )}
            </Card>

            {reportError && (
              <Banner
                tone="red"
                action={
                  <SecondaryButton size="sm" onClick={loadReport}>
                    ပြန်စမ်းပါ
                  </SecondaryButton>
                }
              >
                <span role="alert">{reportError}</span>
              </Banner>
            )}

            {!reportActivated ? null : reportLoading ? (
              <LoadingState />
            ) : filteredPayments.length === 0 ? (
              <EmptyState text="ကောက်ခံမှု မှတ်တမ်း မရှိပါ" />
            ) : (
              <>
                {/* Phone / tablet: one card per record. */}
                <ul className="space-y-3 lg:hidden">
                  {visiblePayments.map((p) => {
                    const timeStr = formatTime12hYangon(p.created_at)
                    return (
                      <li key={p.id} className={`${cardCls} p-3.5`}>
                        <div className="flex items-center justify-between gap-2">
                          <div className="font-semibold">
                            {p.agent_name ?? agentName(p.agent_id)}
                          </div>
                          <div className="font-bold tabular-nums">{formatMMK(p.amount)}</div>
                        </div>
                        <div className="mt-1 text-sm text-slate-600 dark:text-slate-400">
                          {p.payment_date}
                          {timeStr ? ` · ${timeStr}` : ''} ·{' '}
                          {PAYMENT_METHOD_LABELS[p.method] ?? p.method} · ထည့်သွင်းသူ{' '}
                          {usernameOf(p.created_by)}
                          {p.received_by && p.received_by !== p.created_by
                            ? ` · လက်ခံသူ ${usernameOf(p.received_by)}`
                            : ''}
                          {p.notes ? ` · ${p.notes}` : ''}
                        </div>
                      </li>
                    )
                  })}
                </ul>

                {/* Desktop: table. */}
                <div className={`${cardCls} hidden overflow-x-auto lg:block`}>
                  <table className="w-full min-w-[820px] text-sm">
                    <thead>
                      <tr className="border-b border-sky-200/70 bg-sky-50/70 text-left text-slate-600 dark:border-sky-300/15 dark:bg-slate-800/55 dark:text-slate-300">
                        <th className={`${thCls} pl-4`}>ကိုယ်စားလှယ်</th>
                        <th className={thCls}>ရက်စွဲ</th>
                        <th className={thCls}>နည်းလမ်း</th>
                        <th className={thCls}>ထည့်သွင်းသူ</th>
                        <th className={`${thCls} pr-4 text-right`}>ပမာဏ (ကျပ်)</th>
                      </tr>
                    </thead>
                    <tbody>
                      {visiblePayments.map((p) => {
                        const timeStr = formatTime12hYangon(p.created_at)
                        return (
                          <tr
                            key={p.id}
                            className="border-b border-sky-100/80 align-top last:border-0 dark:border-sky-300/10"
                          >
                            <td className="px-3 py-3 pl-4">
                              <div className="font-medium">
                                {p.agent_name ?? agentName(p.agent_id)}
                              </div>
                              {p.notes && (
                                <div className="mt-1 text-xs text-slate-600 dark:text-slate-400">
                                  {p.notes}
                                </div>
                              )}
                            </td>
                            <td className={`${tdCls} whitespace-nowrap`}>
                              <div>{p.payment_date}</div>
                              {timeStr && (
                                <div className="mt-1 text-xs text-slate-600 dark:text-slate-400">
                                  {timeStr}
                                </div>
                              )}
                            </td>
                            <td className="px-3 py-3">
                              {PAYMENT_METHOD_LABELS[p.method] ?? p.method}
                            </td>
                            <td className="px-3 py-3">
                              {usernameOf(p.created_by)}
                              {p.received_by && p.received_by !== p.created_by && (
                                <div className="mt-1 text-xs text-slate-600 dark:text-slate-400">
                                  လက်ခံသူ {usernameOf(p.received_by)}
                                </div>
                              )}
                            </td>
                            <td className={`${tdCls} pr-4 text-right font-semibold`}>
                              {formatMMK(p.amount)}
                            </td>
                          </tr>
                        )
                      })}
                    </tbody>
                  </table>
                </div>
                {filteredPayments.length > reportShown && (
                  <div className="pt-1 text-center">
                    <SecondaryButton size="sm" onClick={() => setReportShown((n) => n + 100)}>
                      ထပ်ပြမည် ({reportShown}/{filteredPayments.length})
                    </SecondaryButton>
                  </div>
                )}
              </>
            )}
          </div>
        </>
      )}
    </div>
  )
}
