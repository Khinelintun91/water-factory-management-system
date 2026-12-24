import { useCallback, useEffect, useMemo, useRef, useState, type FormEvent } from 'react'
import { Link } from 'react-router-dom'
import { useAuth } from '../context/AuthContext'
import { supabase } from '../lib/supabase'
import { friendlyError } from '../lib/friendlyError'
import { parseMoneyInt } from '../lib/moneyInput'
import { formatMMK, personName, type Agent } from '../lib/types'
import { FACE_TIERS, cardTierForSales, type FaceTier } from '../lib/cardFace'
import {
  formatAgentsSignedStripBalance,
  getInlineNumberPendingValue,
  sortAgentsNumericByCode,
  validateAgentPhone,
} from '../lib/agentsHelpers'
import {
  AlertTriangle,
  CheckCircle2,
  ChevronDown,
  Plus,
  Search,
  XCircle,
} from 'lucide-react'
import { ICON_STROKE } from '../components/icons'
import { MoneyInput } from '../components/MoneyInput'
import {
  Banner,
  EmptyState,
  Field,
  LoadingState,
  PageHeader,
  PrimaryButton,
  SecondaryButton,
  cardCls,
  inputCls,
} from '../components/ui'

interface AgentRow extends Agent {
  phone: string | null
  held: number | null
  outstanding: number | null
  tier: FaceTier
}

/** An existing agent login account not yet linked to any agent record. */
interface LinkableProfile {
  id: string
  username: string
  display_name: string | null
}

type EditableField = 'default_unit_price' | 'deposit_per_bottle' | 'credit_limit'

/**
 * Explicit-confirm inline numeric editor (G12/A4):
 * - NEVER saves on blur.
 * - Uses caret-preserving <MoneyInput /> (>= 44px target).
 * - Shows `old -> new` diff with explicit Save / Cancel buttons.
 * - Escape or Cancel restores the stored value.
 */
function InlineNumber({
  value,
  disabled,
  tabIndex,
  formatVal,
  onSave,
}: {
  value: number
  disabled?: boolean
  tabIndex?: number
  formatVal?: (n: number) => string
  onSave: (v: number) => Promise<void>
}) {
  const [draft, setDraft] = useState(String(value))
  const [saving, setSaving] = useState(false)

  useEffect(() => {
    setDraft(String(value))
  }, [value])

  const pendingVal = getInlineNumberPendingValue(value, draft)
  const fmt = formatVal ?? formatMMK

  async function commit() {
    if (pendingVal === null || saving || disabled) return
    setSaving(true)
    try {
      await onSave(pendingVal)
    } finally {
      setSaving(false)
    }
  }

  function cancel() {
    setDraft(String(value))
  }

  return (
    <div className="flex flex-col items-end gap-1.5">
      <MoneyInput
        value={draft}
        onValueChange={setDraft}
        disabled={disabled || saving}
        tabIndex={tabIndex}
        onKeyDown={(e) => {
          if (e.key === 'Escape') {
            e.preventDefault()
            cancel()
          }
        }}
        className="min-h-[44px] w-32 rounded-xl border border-sky-200/80 bg-white/85 px-2.5 py-1.5 text-right text-sm text-slate-900 tabular-nums outline-none transition focus:border-sky-500 focus:ring-2 focus:ring-sky-400/35 dark:border-sky-300/20 dark:bg-slate-900/75 dark:text-slate-100"
      />
      {pendingVal !== null && (
        <div className="flex flex-col items-end gap-1 text-xs">
          <span className="font-medium text-amber-800 tabular-nums dark:text-amber-300">
            {fmt(value)} → {fmt(pendingVal)}
          </span>
          <div className="flex gap-1.5">
            <button
              type="button"
              disabled={saving || disabled}
              tabIndex={tabIndex}
              onClick={() => void commit()}
              className="brand-gradient inline-flex min-h-[44px] items-center gap-1 rounded-xl px-3 text-xs font-semibold text-white shadow-sm transition active:scale-[0.98] disabled:opacity-50"
            >
              {!saving && (
                <CheckCircle2 className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
              )}
              <span>{saving ? 'သိမ်းနေ…' : 'သိမ်း'}</span>
            </button>
            <button
              type="button"
              disabled={saving}
              tabIndex={tabIndex}
              onClick={cancel}
              className="glass-surface inline-flex min-h-[44px] items-center gap-1 rounded-xl border px-3 text-xs font-medium text-slate-700 transition hover:bg-sky-50/70 active:scale-[0.98] dark:text-slate-200 dark:hover:bg-slate-800/60"
            >
              <XCircle className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
              <span>မသိမ်း</span>
            </button>
          </div>
        </div>
      )}
    </div>
  )
}

export default function AgentsPage() {
  const { isOM, isPrimaryOwner } = useAuth()
  const canManage = isOM
  const [rows, setRows] = useState<AgentRow[]>([])
  const [loading, setLoading] = useState(true)
  const [loadError, setLoadError] = useState<string | null>(null)
  const [msg, setMsg] = useState<string | null>(null)
  const [okMsg, setOkMsg] = useState<string | null>(null)
  const [query, setQuery] = useState('')
  const [openId, setOpenId] = useState<string | null>(null)
  const [confirmToggleId, setConfirmToggleId] = useState<string | null>(null)
  const [toggleBusyId, setToggleBusyId] = useState<string | null>(null)
  const reqIdRef = useRef(0)
  const cardRefs = useRef<Record<string, HTMLDivElement | null>>({})

  // Add-agent form (top of page — owner-approved placement)
  const [name, setName] = useState('')
  const [code, setCode] = useState('')
  const [phone, setPhone] = useState('')
  const [address, setAddress] = useState('')
  const [deposit, setDeposit] = useState('0')
  const [unitPrice, setUnitPrice] = useState('0')
  const [creditLimit, setCreditLimit] = useState('0')
  const [agentNotes, setAgentNotes] = useState('')
  const [initDepBottles, setInitDepBottles] = useState('')
  const [initDepPrice, setInitDepPrice] = useState('')
  const [linkUserId, setLinkUserId] = useState('')
  const [linkable, setLinkable] = useState<LinkableProfile[]>([])
  const [confirmCreate, setConfirmCreate] = useState(false)
  const [addBusy, setAddBusy] = useState(false)
  const confirmCreateRef = useRef<HTMLDivElement | null>(null)

  const [defaultPrice, setDefaultPrice] = useState('')
  const [defaultDeposit, setDefaultDeposit] = useState('')
  useEffect(() => {
    let cancelled = false
    ;(async () => {
      const { data } = await supabase
        .from('app_settings')
        .select('key, value')
        .in('key', ['default_price_per_bottle', 'default_deposit_per_bottle'])
      if (cancelled || !data) return
      const map = new Map(
        (data as { key: string; value: unknown }[]).map((r) => [r.key, r.value]),
      )
      const price = Number(map.get('default_price_per_bottle'))
      if (Number.isFinite(price) && price > 0) {
        setDefaultPrice(String(price))
        setUnitPrice((cur) => (cur === '0' ? String(price) : cur))
      }
      const dep = Number(map.get('default_deposit_per_bottle'))
      if (Number.isFinite(dep) && dep > 0) {
        setDefaultDeposit(String(dep))
        setDeposit((cur) => (cur === '0' ? String(dep) : cur))
      }
    })()
    return () => {
      cancelled = true
    }
  }, [])

  // G9 (A7) + G14 (A9): Zero per-agent agent_outstanding() loop; ZERO failing
  // RPCs for staff (staff calls agent_card_basics + agent_held_totals only).
  // Every query checks .error honestly.
  const load = useCallback(async () => {
    const req = ++reqIdRef.current
    setLoading(true)
    setLoadError(null)
    try {
      if (canManage) {
        const [agRes, ctRes, heldRes, sumRes] = await Promise.all([
          supabase.from('agents').select('*'),
          supabase.from('agent_contacts').select('agent_id, phone'),
          supabase.rpc('agent_held_totals'),
          supabase.rpc('collections_summary'),
        ])
        if (req !== reqIdRef.current) return
        if (agRes.error) throw new Error(agRes.error.message)

        const errs: string[] = []
        if (ctRes.error) errs.push(friendlyError(ctRes.error))
        if (heldRes.error) errs.push(friendlyError(heldRes.error))
        if (sumRes.error) errs.push(friendlyError(sumRes.error))
        if (errs.length > 0) setLoadError(errs[0])

        const phoneByAgent = new Map<string, string>()
        if (!ctRes.error) {
          for (const c of (ctRes.data ?? []) as { agent_id: string; phone: string }[]) {
            phoneByAgent.set(c.agent_id, c.phone)
          }
        }
        const heldByAgent = new Map<string, number>()
        if (!heldRes.error) {
          for (const h of (heldRes.data ?? []) as { agent_id: string; held: number }[]) {
            heldByAgent.set(h.agent_id, Number(h.held) || 0)
          }
        }
        const summaryByAgent = new Map<string, { sales: number; outstanding: number }>()
        if (!sumRes.error) {
          for (const r of (sumRes.data ?? []) as {
            agent_id: string | null
            sales: number
            outstanding: number
          }[]) {
            if (r.agent_id) {
              summaryByAgent.set(r.agent_id, {
                sales: Number(r.sales) || 0,
                outstanding: Number(r.outstanding) || 0,
              })
            }
          }
        }

        const sorted = sortAgentsNumericByCode((agRes.data ?? []) as Agent[])
        setRows(
          sorted.map((a) => {
            const sum = sumRes.error ? null : (summaryByAgent.get(a.id) ?? { sales: 0, outstanding: 0 })
            const tier: FaceTier = a.closed_at
              ? 'black'
              : sum
                ? cardTierForSales(sum.sales)
                : 'black'
            return {
              ...a,
              phone: ctRes.error ? null : (phoneByAgent.get(a.id) ?? null),
              held: heldRes.error ? null : (heldByAgent.get(a.id) ?? 0),
              outstanding: sum ? sum.outstanding : null,
              tier,
            }
          }),
        )
      } else {
        // Staff view: NEVER call OM-only collections_summary() or agent_contacts.
        const [agRes, heldRes, tierRes] = await Promise.all([
          supabase.from('agents').select('*'),
          supabase.rpc('agent_held_totals'),
          supabase.rpc('agent_card_basics'),
        ])
        if (req !== reqIdRef.current) return
        if (agRes.error) throw new Error(agRes.error.message)

        const errs: string[] = []
        if (heldRes.error) errs.push(friendlyError(heldRes.error))
        if (tierRes.error) errs.push(friendlyError(tierRes.error))
        if (errs.length > 0) setLoadError(errs[0])

        const heldByAgent = new Map<string, number>()
        if (!heldRes.error) {
          for (const h of (heldRes.data ?? []) as { agent_id: string; held: number }[]) {
            heldByAgent.set(h.agent_id, Number(h.held) || 0)
          }
        }
        const tierByAgent = new Map<string, FaceTier>()
        if (!tierRes.error) {
          for (const t of (tierRes.data ?? []) as { agent_id: string; tier: FaceTier }[]) {
            tierByAgent.set(t.agent_id, t.tier)
          }
        }

        const sorted = sortAgentsNumericByCode((agRes.data ?? []) as Agent[])
        setRows(
          sorted.map((a) => ({
            ...a,
            phone: null,
            held: heldRes.error ? null : (heldByAgent.get(a.id) ?? 0),
            outstanding: null,
            tier: a.closed_at ? 'black' : (tierByAgent.get(a.id) ?? 'black'),
          })),
        )
      }
    } catch (err) {
      if (req !== reqIdRef.current) return
      setLoadError(friendlyError(err))
      setRows([])
    } finally {
      if (req === reqIdRef.current) setLoading(false)
    }
  }, [canManage])

  useEffect(() => {
    void load()
  }, [load])

  const loadLinkable = useCallback(async () => {
    if (!isPrimaryOwner) return
    const { data, error } = await supabase
      .from('profiles')
      .select('id, username, display_name, role, agent_id')
      .eq('role', 'agent')
      .is('agent_id', null)
      .order('username', { ascending: true })
    if (!error) setLinkable((data ?? []) as LinkableProfile[])
  }, [isPrimaryOwner])

  useEffect(() => {
    void loadLinkable()
  }, [loadLinkable])

  // G16: Scroll opened card into view.
  useEffect(() => {
    if (!openId) return
    const el = cardRefs.current[openId]
    if (el) el.scrollIntoView({ behavior: 'smooth', block: 'nearest' })
  }, [openId])

  useEffect(() => {
    if (confirmCreate && confirmCreateRef.current) {
      confirmCreateRef.current.scrollIntoView({ behavior: 'smooth', block: 'nearest' })
    }
  }, [confirmCreate])

  const depPriceNum = parseMoneyInt(deposit)
  const unitPriceNum = parseMoneyInt(unitPrice)
  const creditLimitNum = parseMoneyInt(creditLimit)
  const initDepBottlesNum = parseMoneyInt(initDepBottles)
  const initDepPriceNum = initDepPrice !== '' ? parseMoneyInt(initDepPrice) : depPriceNum
  const selectedLinkProfile = useMemo(
    () => linkable.find((p) => p.id === linkUserId) ?? null,
    [linkable, linkUserId],
  )

  function onRequestAdd(e: FormEvent) {
    e.preventDefault()
    if (addBusy) return
    setMsg(null)
    setOkMsg(null)
    if (!name.trim()) {
      setMsg('ကိုယ်စားလှယ် အမည် ထည့်ပါ')
      return
    }
    const phoneErr = validateAgentPhone(phone)
    if (phoneErr) {
      setMsg(phoneErr)
      return
    }
    setConfirmCreate(true)
  }

  // G10 (A5/A3/A14): Atomic create via create_agent_full() RPC.
  // Form is NEVER cleared on error.
  async function doCreateAgent() {
    if (addBusy) return
    setAddBusy(true)
    setMsg(null)
    setOkMsg(null)
    try {
      const { error } = await supabase.rpc('create_agent_full', {
        p_name: name.trim(),
        p_code: code.trim() || null,
        p_phone: phone.trim() || null,
        p_address: address.trim() || null,
        p_notes: agentNotes.trim() || null,
        p_deposit_bottles: initDepBottlesNum,
        p_deposit_price: depPriceNum,
        p_credit_limit: creditLimitNum,
        p_unit_price: unitPriceNum,
        p_link_profile_id: isPrimaryOwner && linkUserId ? linkUserId : null,
        p_init_deposit_price: initDepPrice !== '' ? initDepPriceNum : null,
      })
      if (error) {
        setMsg(friendlyError(error))
        setConfirmCreate(false)
        return
      }
      let text = `‘${name.trim()}’ ကို ဆောက်ပြီးပါပြီ`
      if (initDepBottlesNum > 0) {
        text += ` — အပေါင် ${initDepBottlesNum.toLocaleString('en-US')} ဗူး ထည့်ပြီးပါပြီ`
      }
      setOkMsg(text)
      setName('')
      setCode('')
      setPhone('')
      setAddress('')
      setDeposit(defaultDeposit || '0')
      setUnitPrice(defaultPrice || '0')
      setCreditLimit('0')
      setAgentNotes('')
      setInitDepBottles('')
      setInitDepPrice('')
      setLinkUserId('')
      setConfirmCreate(false)
      await Promise.all([load(), loadLinkable()])
    } finally {
      setAddBusy(false)
    }
  }

  async function doToggleActive(a: AgentRow) {
    if (toggleBusyId) return
    setToggleBusyId(a.id)
    setMsg(null)
    setOkMsg(null)
    try {
      const nextActive = !a.active
      const { error } = await supabase
        .from('agents')
        .update({ active: nextActive })
        .eq('id', a.id)
      if (error) {
        setMsg(friendlyError(error))
        return
      }
      setConfirmToggleId(null)
      setOkMsg(
        nextActive
          ? `${a.name} ကို ပြန်ဖွင့်ပြီးပါပြီ`
          : `${a.name} ကို ခဏနားထားပြီးပါပြီ`,
      )
      await load()
    } finally {
      setToggleBusyId(null)
    }
  }

  async function saveField(a: AgentRow, field: EditableField, value: number) {
    setMsg(null)
    setOkMsg(null)
    const { error } = await supabase
      .from('agents')
      .update({ [field]: value })
      .eq('id', a.id)
    if (error) {
      setMsg(
        error.message.includes('month_locked')
          ? 'ဒီလကို ပိတ်ထားလို့ ဈေးနှုန်း၊ အပေါင်၊ ကြွေးကန့်သတ် မပြင်နိုင်ပါ'
          : friendlyError(error),
      )
      return
    }
    setOkMsg('သိမ်းပြီးပါပြီ')
    await load()
  }

  const q = query.trim().toLowerCase()
  const matches = (a: AgentRow) =>
    q === '' ||
    a.name.toLowerCase().includes(q) ||
    (a.code ?? '').toLowerCase().includes(q) ||
    (a.phone ?? '').includes(q)

  const listed = rows.filter((a) => !a.archived_at)
  const open = listed.filter((a) => !a.closed_at)
  const closed = listed.filter((a) => a.closed_at)
  const displayOpen = open.filter(matches)
  const displayClosed = closed.filter(matches)

  const chipCls =
    'rounded-full border border-red-200/80 bg-red-50/85 px-2 py-0.5 text-xs font-medium text-red-600 dark:border-red-500/30 dark:bg-red-950/40 dark:text-red-400'
  const miniLabel = 'text-xs font-medium text-slate-600 dark:text-slate-400'
  const miniValue = 'mt-1 text-sm font-bold tabular-nums'

  function renderCard(a: AgentRow, idx: number, arr: AgentRow[]) {
    const isOpen = openId === a.id
    const prevOpen = idx > 0 && openId === arr[idx - 1]?.id
    const stacked = !isOpen && idx > 0 && !prevOpen
    const tierName: FaceTier = a.closed_at ? 'black' : a.tier
    const tier = FACE_TIERS[tierName]
    const out = a.outstanding
    const heldText = a.held === null ? '—' : `${a.held.toLocaleString('en-US')} ဗူး`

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
          onClick={() => {
            setConfirmToggleId(null)
            setOpenId(isOpen ? null : a.id)
          }}
          aria-expanded={isOpen}
          style={{ background: tier.bg }}
          className={`relative flex h-[168px] w-full flex-col justify-between p-4 text-left shadow-[0_-8px_18px_rgba(0,0,0,0.35)] lg:h-[184px] ${tier.text} ${tier.extra} ${isOpen ? 'rounded-t-2xl' : 'rounded-2xl'}`}
        >
          {/* G16: Code always visible, name truncates with ellipsis, paused uses နားထားသည် */}
          <span className="flex w-full items-center justify-between gap-2">
            <span className="flex min-w-0 flex-1 items-baseline gap-1.5 overflow-hidden">
              {a.code && (
                <span className={`shrink-0 text-xs font-semibold ${tier.sub}`}>{a.code}</span>
              )}
              <span className="truncate font-semibold">{a.name}</span>
              {!a.active && !a.closed_at && (
                <span className={`shrink-0 text-xs ${tier.sub}`}>(နားထားသည်)</span>
              )}
            </span>
            <span className="flex shrink-0 items-center gap-1.5">
              {/* G16: Non-colour-only signed strip balance (+ ပိုပေး prefix for credit) */}
              <span
                className={`whitespace-nowrap text-sm font-bold tabular-nums ${
                  out !== null && out > 0
                    ? tierName === 'black'
                      ? 'text-red-400'
                      : 'text-red-600'
                    : out !== null && out < 0
                      ? tier.neg
                      : ''
                }`}
              >
                {out === null ? '—' : formatAgentsSignedStripBalance(out)}
              </span>
              <ChevronDown
                strokeWidth={2.2}
                className={`h-5 w-5 shrink-0 opacity-70 transition-transform ${isOpen ? 'rotate-180' : ''}`}
                aria-hidden="true"
              />
            </span>
          </span>
          <span className="block w-full space-y-1.5">
            <span className="flex items-center justify-between gap-3">
              <span className="min-w-0">
                <span className={`block text-xs ${tier.faint}`}>
                  {out !== null && out < 0 ? 'ပိုပေးထားငွေ' : 'ရရန်ကျန်'}
                </span>
                <span className="block text-[28px] font-bold leading-[1.3] tabular-nums">
                  {out === null ? '—' : formatMMK(Math.abs(out))}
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
              ကိုင်ထားဗူး {heldText} · အပေါင်ငွေ/ဗူး {formatMMK(a.deposit_per_bottle)}
            </span>
          </span>
        </button>

        {/* G16: inert={!isOpen} removes collapsed bodies from tab order */}
        <div
          aria-hidden={!isOpen}
          inert={!isOpen}
          className={`grid transition-[grid-template-rows] duration-300 ease-out motion-reduce:transition-none ${isOpen ? '[grid-template-rows:1fr]' : '[grid-template-rows:0fr]'}`}
        >
          <div className="min-h-0 overflow-hidden">
            <div className="glass-surface rounded-b-2xl border border-t-0 p-4">
              <div className="flex items-start justify-between gap-2">
                <div className="min-w-0 text-sm text-slate-600 dark:text-slate-400">
                  ဖုန်း: {a.phone ?? '—'}
                  {a.address ? ` · ${a.address}` : ''}
                  {a.closed_at && <span className={`ml-2 ${chipCls}`}>စာရင်းပိတ်ပြီး</span>}
                </div>
                {canManage && !a.closed_at && confirmToggleId !== a.id && (
                  <SecondaryButton
                    size="sm"
                    tabIndex={isOpen ? undefined : -1}
                    onClick={() => setConfirmToggleId(a.id)}
                    className="min-h-[44px] shrink-0"
                  >
                    {a.active ? 'နားထား' : 'ပြန်ဖွင့်'}
                  </SecondaryButton>
                )}
              </div>

              {/* G13: Explicit confirmation + busy lock for pause/resume */}
              {canManage && !a.closed_at && confirmToggleId === a.id && (
                <div className="glass-amber mt-2.5 space-y-2 rounded-2xl border border-amber-300/80 p-3.5 text-xs dark:border-amber-500/35">
                  <p className="font-medium">
                    {a.active
                      ? `${a.name} ကို ခဏနားထားမလား? (ရေပို့အသစ် ပိတ်သွားမည်၊ ဗူးခွံပြန်ယူနှင့် ငွေကောက် ဆက်လုပ်နိုင်ပါသည်)`
                      : `${a.name} ကို ပြန်ဖွင့်မလား?`}
                  </p>
                  <div className="flex flex-wrap gap-2">
                    <PrimaryButton
                      size="sm"
                      disabled={toggleBusyId === a.id}
                      tabIndex={isOpen ? undefined : -1}
                      onClick={() => void doToggleActive(a)}
                    >
                      {toggleBusyId === a.id
                        ? 'လုပ်ဆောင်နေ…'
                        : a.active
                          ? 'သေချာပါတယ်, နားထားမည်'
                          : 'သေချာပါတယ်, ပြန်ဖွင့်မည်'}
                    </PrimaryButton>
                    <SecondaryButton
                      size="sm"
                      disabled={toggleBusyId === a.id}
                      tabIndex={isOpen ? undefined : -1}
                      onClick={() => setConfirmToggleId(null)}
                    >
                      မလုပ်တော့ပါ
                    </SecondaryButton>
                  </div>
                </div>
              )}

              {/* G16: >= 44px quick links to detail & closeout (old-app parity) */}
              {canManage && (
                <div className="mt-2.5 flex flex-wrap gap-2">
                  <Link
                    to={`/agents/${a.id}`}
                    tabIndex={isOpen ? undefined : -1}
                    className="inline-flex min-h-[44px] items-center rounded-xl border border-sky-200/80 bg-sky-50/80 px-3.5 text-sm font-medium text-sky-700 transition hover:bg-sky-100/80 active:scale-[0.98] dark:border-sky-400/20 dark:bg-sky-950/40 dark:text-sky-300 dark:hover:bg-sky-900/50"
                  >
                    အသေးစိတ် စာမျက်နှာ
                  </Link>
                  {!a.closed_at && (
                    <Link
                      to={`/closeout/${a.id}`}
                      tabIndex={isOpen ? undefined : -1}
                      className="glass-surface inline-flex min-h-[44px] items-center rounded-xl border px-3.5 text-sm font-medium text-slate-700 transition hover:bg-sky-50/70 active:scale-[0.98] dark:text-slate-200 dark:hover:bg-slate-800/60"
                    >
                      စာရင်းပိတ်ရန်
                    </Link>
                  )}
                </div>
              )}

              <div className="mt-3 grid grid-cols-3 gap-2">
                <div className="rounded-xl border border-sky-200/60 bg-sky-50/55 p-2.5 dark:border-sky-300/15 dark:bg-slate-800/55">
                  <div className={miniLabel}>ကိုင်ထားဗူး</div>
                  <div className={miniValue}>{heldText}</div>
                </div>
                <div className="rounded-xl border border-sky-200/60 bg-sky-50/55 p-2.5 dark:border-sky-300/15 dark:bg-slate-800/55">
                  <div className={miniLabel}>
                    {out !== null && out < 0 ? 'ပိုပေးထားငွေ' : 'ရရန်ကျန်'}
                  </div>
                  <div
                    className={`${miniValue} ${
                      out !== null && out > 0
                        ? 'text-red-600 dark:text-red-400'
                        : out !== null && out < 0
                          ? 'text-emerald-600 dark:text-emerald-400'
                          : ''
                    }`}
                  >
                    {out === null ? '—' : formatMMK(Math.abs(out))}
                  </div>
                </div>
                <div className="rounded-xl border border-sky-200/60 bg-sky-50/55 p-2.5 dark:border-sky-300/15 dark:bg-slate-800/55">
                  <div className={miniLabel}>အပေါင်ငွေ/ဗူး</div>
                  <div className={miniValue}>{formatMMK(a.deposit_per_bottle)}</div>
                </div>
              </div>

              {/* G12: Explicit confirm InlineNumber fields (NO silent blur save) */}
              <div className="mt-3 space-y-2.5 border-t border-sky-100/80 pt-3 text-sm dark:border-sky-300/15">
                <div className="flex items-start justify-between gap-2">
                  <span className="pt-2.5 opacity-75">ဈေးနှုန်း/ဗူး</span>
                  {canManage && !a.closed_at ? (
                    <InlineNumber
                      value={a.default_unit_price}
                      tabIndex={isOpen ? undefined : -1}
                      onSave={(v) => saveField(a, 'default_unit_price', v)}
                    />
                  ) : (
                    <span className="pt-2.5 tabular-nums">{formatMMK(a.default_unit_price)}</span>
                  )}
                </div>
                <div className="flex items-start justify-between gap-2">
                  <span className="pt-2.5 opacity-75">အပေါင်ငွေ/ဗူး</span>
                  {canManage && !a.closed_at ? (
                    <InlineNumber
                      value={a.deposit_per_bottle}
                      tabIndex={isOpen ? undefined : -1}
                      onSave={(v) => saveField(a, 'deposit_per_bottle', v)}
                    />
                  ) : (
                    <span className="pt-2.5 tabular-nums">{formatMMK(a.deposit_per_bottle)}</span>
                  )}
                </div>
                <div className="flex items-start justify-between gap-2">
                  <span className="pt-2.5 opacity-75">ကြွေး ကန့်သတ်</span>
                  {canManage && !a.closed_at ? (
                    <InlineNumber
                      value={a.credit_limit}
                      tabIndex={isOpen ? undefined : -1}
                      formatVal={(n) => (n > 0 ? formatMMK(n) : 'မကန့်သတ်')}
                      onSave={(v) => saveField(a, 'credit_limit', v)}
                    />
                  ) : (
                    <span className="pt-2.5 tabular-nums">
                      {a.credit_limit > 0 ? formatMMK(a.credit_limit) : 'မကန့်သတ်'}
                    </span>
                  )}
                </div>
              </div>
            </div>
          </div>
        </div>
      </div>
    )
  }

  return (
    <div className="space-y-4 lg:space-y-6">
      <PageHeader title="ကိုယ်စားလှယ်များ" subtitle="ကိုင်ထားဗူး၊ ရရန်ကျန်နှင့် အပေါင် အခြေအနေ" />

      {loadError && (
        <Banner
          tone="red"
          action={
            <SecondaryButton size="sm" onClick={() => void load()}>
              ပြန်စမ်းပါ
            </SecondaryButton>
          }
        >
          <span role="alert">{loadError}</span>
        </Banner>
      )}

      {msg && (
        <Banner tone="red">
          <span role="alert">{msg}</span>
        </Banner>
      )}
      {okMsg && (
        <Banner
          tone="brand"
          action={
            <SecondaryButton size="sm" onClick={() => setOkMsg(null)}>
              ပိတ်မည်
            </SecondaryButton>
          }
        >
          {okMsg}
        </Banner>
      )}

      <div className="relative">
        <Search
          strokeWidth={ICON_STROKE}
          className="pointer-events-none absolute left-3.5 top-1/2 h-5 w-5 -translate-y-1/2 text-slate-400 dark:text-slate-500"
          aria-hidden="true"
        />
        <input
          value={query}
          onChange={(e) => setQuery(e.target.value)}
          placeholder="အမည်၊ ကုဒ် သို့မဟုတ် ဖုန်းဖြင့် ရှာရန်"
          aria-label="အမည်၊ ကုဒ် သို့မဟုတ် ဖုန်းဖြင့် ရှာရန်"
          className={`${inputCls} pl-11`}
        />
      </div>

      {canManage && (
        <form onSubmit={onRequestAdd} className={`${cardCls} space-y-3 p-4 lg:p-5`}>
          <div className="flex items-center gap-2 text-base font-semibold">
            <Plus className="h-5 w-5 shrink-0 text-sky-600 dark:text-sky-400" strokeWidth={ICON_STROKE} aria-hidden="true" />
            <span>ကိုယ်စားလှယ်အသစ် ထည့်ရန်</span>
          </div>
          <Field label="အမည်">
            <input
              value={name}
              onChange={(e) => {
                setName(e.target.value)
                setConfirmCreate(false)
              }}
              required
              className={inputCls}
            />
          </Field>
          <div className="grid grid-cols-2 gap-2.5">
            <Field label="ကုဒ် (ရှိလျှင်)">
              <input
                value={code}
                onChange={(e) => {
                  setCode(e.target.value)
                  setConfirmCreate(false)
                }}
                className={inputCls}
              />
            </Field>
            <Field label="ဖုန်းနံပါတ်">
              <input
                value={phone}
                onChange={(e) => {
                  setPhone(e.target.value)
                  setConfirmCreate(false)
                }}
                inputMode="tel"
                className={inputCls}
              />
            </Field>
          </div>
          <Field label="လိပ်စာ (ရှိလျှင်)">
            <input
              value={address}
              onChange={(e) => {
                setAddress(e.target.value)
                setConfirmCreate(false)
              }}
              className={inputCls}
            />
          </Field>
          <div className="grid grid-cols-2 gap-2.5">
            <Field label="ဗူးတစ်ဗူးလျှင် အပေါင်ငွေ (ကျပ်)">
              <MoneyInput
                value={deposit}
                onValueChange={(v) => {
                  setDeposit(v)
                  setConfirmCreate(false)
                }}
                className={inputCls}
              />
            </Field>
            <Field label="ဗူးတစ်ဗူး ရောင်းဈေး (ကျပ်)">
              <MoneyInput
                value={unitPrice}
                onValueChange={(v) => {
                  setUnitPrice(v)
                  setConfirmCreate(false)
                }}
                className={inputCls}
              />
            </Field>
          </div>
          {/* G16: Credit limit gets a balanced full-width row on phone */}
          <Field label="ကြွေးကန့်သတ်ချက် (ကျပ်၊ 0 = မကန့်သတ်)">
            <MoneyInput
              value={creditLimit}
              onValueChange={(v) => {
                setCreditLimit(v)
                setConfirmCreate(false)
              }}
              className={inputCls}
            />
          </Field>
          <div className="grid grid-cols-2 gap-2.5">
            <Field label="အပေါင်ယူမည့် ဗူး (မထည့်လည်းရ)">
              <MoneyInput
                value={initDepBottles}
                onValueChange={(v) => {
                  setInitDepBottles(v)
                  setConfirmCreate(false)
                }}
                className={inputCls}
              />
            </Field>
            <Field label="အပေါင် ဈေးနှုန်း (၁ ဗူး)">
              <MoneyInput
                value={initDepPrice}
                onValueChange={(v) => {
                  setInitDepPrice(v)
                  setConfirmCreate(false)
                }}
                placeholder="အပေါင်ငွေ အတိုင်း"
                className={inputCls}
              />
            </Field>
          </div>
          {isPrimaryOwner && (
            <Field label="ချိတ်ဆက်မည့် အကောင့် (ရွေးချယ်နိုင်)">
              <select
                value={linkUserId}
                onChange={(e) => {
                  const nextId = e.target.value
                  setLinkUserId(nextId)
                  setConfirmCreate(false)
                  // G10: Auto-fill name when empty (old-app parity)
                  if (nextId && !name.trim()) {
                    const picked = linkable.find((p) => p.id === nextId)
                    if (picked) {
                      setName(picked.display_name?.trim() || picked.username)
                    }
                  }
                }}
                className={inputCls}
              >
                <option value="">မချိတ်ဆက်ပါ</option>
                {linkable.map((p) => (
                  <option key={p.id} value={p.id}>
                    {p.display_name?.trim() ? `${personName(p)} (${p.username})` : p.username}
                  </option>
                ))}
              </select>
            </Field>
          )}
          <Field label="မှတ်ချက်">
            <input
              value={agentNotes}
              onChange={(e) => {
                setAgentNotes(e.target.value)
                setConfirmCreate(false)
              }}
              className={inputCls}
            />
          </Field>

          {!confirmCreate ? (
            <PrimaryButton type="submit" disabled={addBusy} className="w-full">
              ထည့်ရန်
            </PrimaryButton>
          ) : (
            <div
              ref={confirmCreateRef}
              className="glass-amber space-y-2 rounded-2xl border-2 border-amber-400/80 p-4 text-sm dark:border-amber-500/50"
            >
              <div className="text-base font-bold">သိမ်းမည့် အချက်အလက် စစ်ဆေးပါ</div>
              <dl className="space-y-1 text-xs">
                <div className="flex justify-between gap-2">
                  <dt className="opacity-75">အမည်</dt>
                  <dd className="font-semibold">{name.trim()}</dd>
                </div>
                {code.trim() && (
                  <div className="flex justify-between gap-2">
                    <dt className="opacity-75">ကုဒ်</dt>
                    <dd className="font-medium">{code.trim()}</dd>
                  </div>
                )}
                {phone.trim() && (
                  <div className="flex justify-between gap-2">
                    <dt className="opacity-75">ဖုန်းနံပါတ်</dt>
                    <dd className="font-medium tabular-nums">{phone.trim()}</dd>
                  </div>
                )}
                <div className="flex justify-between gap-2">
                  <dt className="opacity-75">ဗူးတစ်ဗူး ရောင်းဈေး</dt>
                  <dd className="font-medium tabular-nums">{formatMMK(unitPriceNum)}</dd>
                </div>
                <div className="flex justify-between gap-2">
                  <dt className="opacity-75">ဗူးတစ်ဗူးလျှင် အပေါင်ငွေ</dt>
                  <dd className="font-medium tabular-nums">{formatMMK(depPriceNum)}</dd>
                </div>
                <div className="flex justify-between gap-2">
                  <dt className="opacity-75">ကြွေး ကန့်သတ်</dt>
                  <dd className="font-medium tabular-nums">
                    {creditLimitNum > 0 ? formatMMK(creditLimitNum) : 'မကန့်သတ်'}
                  </dd>
                </div>
                {initDepBottlesNum > 0 && (
                  <div className="flex justify-between gap-2 font-semibold">
                    <dt>အစအပေါင်</dt>
                    <dd className="tabular-nums">
                      {initDepBottlesNum.toLocaleString('en-US')} ဗူး ×{' '}
                      {formatMMK(initDepPriceNum)} ={' '}
                      {formatMMK(initDepBottlesNum * initDepPriceNum)}
                    </dd>
                  </div>
                )}
                {selectedLinkProfile && (
                  <div className="flex justify-between gap-2 font-semibold">
                    <dt>ချိတ်ဆက်မည့် အကောင့်</dt>
                    <dd>
                      {selectedLinkProfile.display_name?.trim()
                        ? `${personName(selectedLinkProfile)} (${selectedLinkProfile.username})`
                        : selectedLinkProfile.username}
                    </dd>
                  </div>
                )}
              </dl>
              {selectedLinkProfile && (
                <p className="flex items-start gap-2 rounded-xl border border-red-300/90 bg-red-50/90 px-2.5 py-2 text-xs font-semibold text-red-700 dark:border-red-500/40 dark:bg-red-950/50 dark:text-red-300">
                  <AlertTriangle className="mt-1 h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                  <span>ချိတ်ဆက်ပြီးရင် ပြန်ပြင်၍ မရပါ</span>
                </p>
              )}
              <div className="flex gap-2 pt-1">
                <PrimaryButton
                  type="button"
                  disabled={addBusy}
                  onClick={() => void doCreateAgent()}
                  className="flex-1"
                >
                  {addBusy ? 'သိမ်းနေပါတယ်…' : 'အတည်ပြုမည်'}
                </PrimaryButton>
                <SecondaryButton
                  type="button"
                  disabled={addBusy}
                  onClick={() => setConfirmCreate(false)}
                >
                  ပြန်ပြင်မည်
                </SecondaryButton>
              </div>
            </div>
          )}
        </form>
      )}

      {loading ? (
        <LoadingState />
      ) : (
        <>
          {open.length === 0 ? (
            <EmptyState text={loadError ? 'ဖတ်၍ မရပါ' : 'မရှိသေးပါ'} />
          ) : displayOpen.length === 0 ? (
            <EmptyState text="ရှာတွေ့ခြင်း မရှိပါ" />
          ) : (
            <div>{displayOpen.map((a, i) => renderCard(a, i, displayOpen))}</div>
          )}

          {closed.length > 0 && displayClosed.length > 0 && (
            <div className="space-y-2.5">
              <h2 className="font-semibold opacity-80">စာရင်းပိတ်ပြီး ကိုယ်စားလှယ်များ</h2>
              <div>{displayClosed.map((a, i) => renderCard(a, i, displayClosed))}</div>
            </div>
          )}
        </>
      )}

      <p className="text-xs text-slate-600 dark:text-slate-400">
        ဖုန်းနံပါတ်များကို ပိုင်ရှင်နှင့် မန်နေဂျာသာ မြင်ရပါတယ် (ဝန်ထမ်းများ မမြင်ရပါ)။ ကန့်သတ်ချက် ၀
        ဆိုသည်မှာ မကန့်သတ်ပါ။
      </p>
    </div>
  )
}
