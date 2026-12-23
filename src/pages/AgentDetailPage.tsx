import { useCallback, useEffect, useMemo, useRef, useState, type FormEvent } from 'react'
import { Link, useNavigate, useParams } from 'react-router-dom'
import { useAuth } from '../context/AuthContext'
import { supabase } from '../lib/supabase'
import { friendlyError } from '../lib/friendlyError'
import { fetchAll } from '../lib/fetchAll'
import { formatTime12hYangon, summarizeLinkedPayments, type LinkedPaymentSplit } from '../lib/entrySafety'
import {
  summarizeAgentAuditRow,
  validateAgentPhone,
  type AgentAuditRowLite,
} from '../lib/agentsHelpers'
import {
  formatMMK,
  isTodayYangon,
  todayYangon,
  PRICE_DIFF_KIND_LABELS,
  type Agent,
  type AgentDamageCharge,
  type AgentDeposit,
  type AgentPayment,
  type AgentSettlement,
  type DailyEntry,
  type DamageItem,
  type WriteOff,
} from '../lib/types'
import { MoneyInput } from '../components/MoneyInput'
import {
  Card,
  CardTitle,
  DangerButton,
  Field,
  LoadingState,
  PageHeader,
  PrimaryButton,
  SecondaryButton,
  StatCard,
  btnPrimaryCls,
  cardCls,
  inputCls,
} from '../components/ui'

/** agents.notes is not on the shared Agent type yet. */
type AgentFull = Agent & { notes: string | null }

/** agent_payments.kind is not on the shared AgentPayment type yet. */
type PaymentFull = AgentPayment & { kind: 'regular' | 'old_debt' | null }

interface LinkedProfile {
  id: string
  username: string
  display_name: string | null
}

interface AgentDetailServerStats {
  held: number
  sales: number
  collectedEntries: number
  paymentsTotal: number
  depBottles: number
  depAmount: number
  write_offs_total: number
  damage_total: number
}

export function SettlementSummary({ s }: { s: AgentSettlement }) {
  const creditRefund = s.credit_refund ?? 0
  const rows: [string, string][] = [
    ['စာရင်းပိတ်ရက်', s.settle_date],
    ['ကိုင်ထားဗူး', `${s.held_bottles.toLocaleString('en-US')} ဗူး`],
    ['ပြန်အပ်ဗူး', `${s.returned_bottles.toLocaleString('en-US')} ဗူး`],
    ['ပျောက်ဗူး', `${s.missing_bottles.toLocaleString('en-US')} ဗူး`],
    ['ယနေ့ ပေါက်ဈေး', `${formatMMK(s.current_price)}/ဗူး`],
    ['မူလ အပေါင် စုစုပေါင်း', formatMMK(s.deposit_original)],
    ['အပေါင် ပြန်အမ်းငွေ', formatMMK(s.refund_amount)],
    ['ဈေးကွာ', `${formatMMK(s.price_diff)} (${PRICE_DIFF_KIND_LABELS[s.price_diff_kind]})`],
    ['ပျောက်ဗူး ကောက်ငွေ', formatMMK(s.forfeiture_income)],
    ...(creditRefund > 0 ? [['ပိုပေးငွေ ပြန်အမ်း', formatMMK(creditRefund)] as [string, string]] : []),
    ['အမှန် ပြန်အမ်းငွေ', formatMMK(s.net_refund)],
    ['ကိုယ်စားလှယ် ပေးရန်ကျန်', formatMMK(s.agent_owes)],
  ]
  return (
    <Card>
      <CardTitle>စာရင်းပိတ် အကျဉ်းချုပ်</CardTitle>
      <dl className="mt-2 text-sm">
        {rows.map(([k, v]) => (
          <div
            key={k}
            className="flex items-center justify-between gap-2 border-b border-stone-100 py-1.5 last:border-0 dark:border-neutral-800/70"
          >
            <dt className="opacity-75">{k}</dt>
            <dd className="font-medium tabular-nums">{v}</dd>
          </div>
        ))}
        {s.note && (
          <div className="flex items-center justify-between gap-2 py-1.5">
            <dt className="opacity-75">မှတ်ချက်</dt>
            <dd className="font-medium">{s.note}</dd>
          </div>
        )}
      </dl>
    </Card>
  )
}

const METHOD_LABELS: Record<string, string> = {
  cash: 'ငွေသား',
  kpay: 'KBZPay',
  wave: 'WavePay',
  kbzpay: 'KBZPay',
  wavepay: 'WavePay',
  bank: 'ဘဏ်',
}

export default function AgentDetailPage() {
  const { id } = useParams<{ id: string }>()
  const { isPrimaryOwner, isOM } = useAuth()
  const navigate = useNavigate()
  const isOwner = isPrimaryOwner

  // Live Yangon date refreshed on visibilitychange (G16).
  const [todayYmd, setTodayYmd] = useState(() => todayYangon())
  const todayRef = useRef(todayYmd)
  todayRef.current = todayYmd

  const [agent, setAgent] = useState<AgentFull | null>(null)
  const [phone, setPhone] = useState<string | null>(null)
  const [entries, setEntries] = useState<DailyEntry[]>([])
  const [linkedByEntry, setLinkedByEntry] = useState<Map<string, LinkedPaymentSplit>>(new Map())
  const [payments, setPayments] = useState<PaymentFull[]>([])
  const [oldDebtPayments, setOldDebtPayments] = useState<PaymentFull[]>([])
  const [deposits, setDeposits] = useState<AgentDeposit[]>([])
  const [depShown, setDepShown] = useState(50)
  const [writeOffs, setWriteOffs] = useState<WriteOff[]>([])
  const [woShown, setWoShown] = useState(50)
  const [charges, setCharges] = useState<AgentDamageCharge[]>([])
  const [chargesShown, setChargesShown] = useState(50)
  const [settlement, setSettlement] = useState<AgentSettlement | null>(null)
  const [outstanding, setOutstanding] = useState<number | null>(null)
  const [serverStats, setServerStats] = useState<AgentDetailServerStats | null>(null)
  const [statsError, setStatsError] = useState<string | null>(null)
  const [outstandingError, setOutstandingError] = useState<string | null>(null)
  const [loadError, setLoadError] = useState<string | null>(null)

  // Account link (G11) + audit history (G16).
  const [linkedProfile, setLinkedProfile] = useState<LinkedProfile | null>(null)
  const [unlinkedProfiles, setUnlinkedProfiles] = useState<LinkedProfile[]>([])
  const [linkProfileId, setLinkProfileId] = useState('')
  const [confirmLink, setConfirmLink] = useState(false)
  const [auditRows, setAuditRows] = useState<AgentAuditRowLite[]>([])

  const [loading, setLoading] = useState(true)
  const [msg, setMsg] = useState<string | null>(null)
  const [notice, setNotice] = useState<string | null>(null)
  const [busyAction, setBusyAction] = useState<string | null>(null)
  const [confirmDelete, setConfirmDelete] = useState(false)

  // Post-create profile edit form (G16, OM only).
  const [editingInfo, setEditingInfo] = useState(false)
  const [editName, setEditName] = useState('')
  const [editCode, setEditCode] = useState('')
  const [editPhone, setEditPhone] = useState('')
  const [editAddress, setEditAddress] = useState('')
  const [editNotes, setEditNotes] = useState('')
  const [confirmCodeChange, setConfirmCodeChange] = useState(false)

  // Deposit form + confirmation + same-day delete (G13/G16).
  const [depDate, setDepDate] = useState(() => todayYangon())
  const [depBottles, setDepBottles] = useState('')
  const [depPrice, setDepPrice] = useState('')
  const [depNote, setDepNote] = useState('')
  const [confirmDeposit, setConfirmDeposit] = useState(false)
  const [confirmDepDeleteId, setConfirmDepDeleteId] = useState<string | null>(null)

  // Write-off form + destructive confirmation (G13).
  const [woAmount, setWoAmount] = useState('')
  const [woNote, setWoNote] = useState('')
  const [confirmWriteOff, setConfirmWriteOff] = useState(false)

  // Damage items fetched ONCE on mount (G16).
  const [damageItems, setDamageItems] = useState<DamageItem[]>([])
  const [damageItemsError, setDamageItemsError] = useState<string | null>(null)
  const [dmgItemId, setDmgItemId] = useState('')
  const [dmgQty, setDmgQty] = useState('')
  const [dmgDate, setDmgDate] = useState(() => todayYangon())
  const [dmgNote, setDmgNote] = useState('')
  const [confirmDamage, setConfirmDamage] = useState(false)
  const [chargeNotice, setChargeNotice] = useState<string | null>(null)
  const [confirmChargeId, setConfirmChargeId] = useState<string | null>(null)

  const reqIdRef = useRef(0)

  // Refresh Yangon date on tab return (G16).
  useEffect(() => {
    const onVis = () => {
      if (document.visibilityState !== 'visible') return
      const next = todayYangon()
      if (next !== todayRef.current) {
        const prev = todayRef.current
        todayRef.current = next
        setTodayYmd(next)
        setDepDate((d) => (d === prev ? next : d))
        setDmgDate((d) => (d === prev ? next : d))
      }
    }
    document.addEventListener('visibilitychange', onVis)
    return () => document.removeEventListener('visibilitychange', onVis)
  }, [])

  // Fetch active damage items ONCE on mount (G16).
  const loadDamageItems = useCallback(async () => {
    setDamageItemsError(null)
    const { data, error } = await supabase
      .from('damage_items')
      .select('id, name, unit_price, destroys_bottle, active, created_at')
      .eq('active', true)
      .order('created_at', { ascending: true })
    if (error) {
      setDamageItemsError(friendlyError(error))
      return
    }
    setDamageItems((data ?? []) as DamageItem[])
  }, [])

  useEffect(() => {
    void loadDamageItems()
  }, [loadDamageItems])

  const load = useCallback(async () => {
    if (!id) return
    const reqId = ++reqIdRef.current
    setLoading(true)
    setLoadError(null)
    setStatsError(null)
    setOutstandingError(null)

    const errors: string[] = []
    const recordErr = (e: { message: string } | null | undefined) => {
      if (e) errors.push(friendlyError(e))
    }

    const [
      agRes,
      ctRes,
      enRes,
      pmRes,
      oldPmRes,
      stRes,
      outRes,
      statsRes,
      linkedProfRes,
      unlinkedProfRes,
      auditRes,
    ] = await Promise.all([
      supabase.from('agents').select('*').eq('id', id).maybeSingle(),
      supabase.from('agent_contacts').select('phone').eq('agent_id', id).maybeSingle(),
      supabase
        .from('daily_entries')
        .select('id, entry_date, agent_id, delivered_qty, returned_qty, unit_price, amount, amount_collected, notes, created_at')
        .eq('agent_id', id)
        .order('created_at', { ascending: false })
        .limit(50),
      supabase
        .from('agent_payments')
        .select('id, payment_date, agent_id, amount, method, kind, notes, source_entry_id, created_at')
        .eq('agent_id', id)
        .order('created_at', { ascending: false })
        .limit(50),
      supabase
        .from('agent_payments')
        .select('id, payment_date, agent_id, amount, method, kind, notes, created_at')
        .eq('agent_id', id)
        .eq('kind', 'old_debt')
        .order('created_at', { ascending: false })
        .limit(50),
      supabase.from('agent_settlements').select('*').eq('agent_id', id).maybeSingle(),
      supabase.rpc('agent_outstanding', { p_agent: id }),
      supabase.rpc('agent_detail_stats', { p_agent: id }),
      isOM
        ? supabase
            .from('profiles')
            .select('id, username, display_name')
            .eq('agent_id', id)
            .maybeSingle()
        : Promise.resolve({ data: null, error: null }),
      isOwner
        ? supabase
            .from('profiles')
            .select('id, username, display_name')
            .eq('role', 'agent')
            .is('agent_id', null)
            .eq('active', true)
            .order('username', { ascending: true })
        : Promise.resolve({ data: null, error: null }),
      isOM
        ? supabase
            .from('audit_log')
            .select('id, table_name, action, old_data, new_data, created_at')
            .in('table_name', ['agents', 'agent_contacts'])
            .eq('row_id', id)
            .order('created_at', { ascending: false })
            .limit(30)
        : Promise.resolve({ data: null, error: null }),
    ])

    // Paginated full histories (G16 — no silent 1,000-row cap).
    let dpRows: AgentDeposit[] = []
    let woRows: WriteOff[] = []
    let dcRows: AgentDamageCharge[] = []
    const [dpRes, woRes, dcRes] = await Promise.allSettled([
      fetchAll<AgentDeposit>((from, to) =>
        supabase
          .from('agent_deposits')
          .select('id, agent_id, deposit_date, bottles, price_per_bottle, amount, note, created_at')
          .eq('agent_id', id)
          .order('deposit_date', { ascending: false })
          .order('created_at', { ascending: false })
          .order('id', { ascending: false })
          .range(from, to),
      ),
      fetchAll<WriteOff>((from, to) =>
        supabase
          .from('write_offs')
          .select('id, agent_id, writeoff_date, amount, note, created_at')
          .eq('agent_id', id)
          .order('writeoff_date', { ascending: false })
          .order('created_at', { ascending: false })
          .order('id', { ascending: false })
          .range(from, to),
      ),
      fetchAll<AgentDamageCharge>((from, to) =>
        supabase
          .from('agent_damage_charges')
          .select('id, agent_id, item_id, item_name, unit_price, qty, total, destroys_bottle, charge_date, note, created_at')
          .eq('agent_id', id)
          .order('charge_date', { ascending: false })
          .order('created_at', { ascending: false })
          .order('id', { ascending: false })
          .range(from, to),
      ),
    ])

    if (dpRes.status === 'fulfilled') dpRows = dpRes.value
    else recordErr({ message: dpRes.reason instanceof Error ? dpRes.reason.message : String(dpRes.reason) })

    if (woRes.status === 'fulfilled') woRows = woRes.value
    else recordErr({ message: woRes.reason instanceof Error ? woRes.reason.message : String(woRes.reason) })

    if (dcRes.status === 'fulfilled') dcRows = dcRes.value
    else recordErr({ message: dcRes.reason instanceof Error ? dcRes.reason.message : String(dcRes.reason) })

    // Linked payments for loaded 50 entries so trip debt matches Entries list (G15).
    const loadedEntries = (enRes.data ?? []) as DailyEntry[]
    let nextLinked = new Map<string, LinkedPaymentSplit>()
    if (!enRes.error && loadedEntries.length > 0) {
      const entryIds = loadedEntries.map((e) => e.id)
      const linkedRes = await supabase
        .from('agent_payments')
        .select('source_entry_id, amount, kind')
        .in('source_entry_id', entryIds)
      if (linkedRes.error) {
        recordErr(linkedRes.error)
      } else {
        nextLinked = summarizeLinkedPayments(
          (linkedRes.data ?? []) as { source_entry_id: string | null; amount: number; kind: string }[],
        )
      }
    }

    if (reqId !== reqIdRef.current) return

    recordErr(agRes.error)
    recordErr(ctRes.error)
    recordErr(enRes.error)
    recordErr(pmRes.error)
    recordErr(oldPmRes.error)
    recordErr(stRes.error)
    recordErr(linkedProfRes.error)
    recordErr(unlinkedProfRes.error)
    recordErr(auditRes.error)

    if (outRes.error) {
      const em = friendlyError(outRes.error)
      setOutstandingError(em)
      setOutstanding(null)
      errors.push(em)
    } else {
      setOutstanding(typeof outRes.data === 'number' ? outRes.data : null)
    }

    if (statsRes.error || !statsRes.data) {
      const em = statsRes.error ? friendlyError(statsRes.error) : 'စာရင်းအချုပ် ဖတ်မရပါ'
      setStatsError(em)
      setServerStats(null)
      errors.push(em)
    } else {
      const raw = statsRes.data as Partial<AgentDetailServerStats>
      setServerStats({
        held: Number(raw.held ?? 0),
        sales: Number(raw.sales ?? 0),
        collectedEntries: Number(raw.collectedEntries ?? 0),
        paymentsTotal: Number(raw.paymentsTotal ?? 0),
        depBottles: Number(raw.depBottles ?? 0),
        depAmount: Number(raw.depAmount ?? 0),
        write_offs_total: Number(raw.write_offs_total ?? 0),
        damage_total: Number(raw.damage_total ?? 0),
      })
    }

    const a = (agRes.data as AgentFull | null) ?? null
    setAgent(a)
    const rawPhone = (ctRes.data as { phone: string } | null)?.phone?.trim() ?? ''
    setPhone(rawPhone || null)
    setEntries(loadedEntries)
    setLinkedByEntry(nextLinked)
    setPayments((pmRes.data ?? []) as PaymentFull[])
    setOldDebtPayments((oldPmRes.data ?? []) as PaymentFull[])
    setDeposits(dpRows)
    setWriteOffs(woRows)
    setCharges(dcRows)
    setSettlement((stRes.data as AgentSettlement | null) ?? null)
    setLinkedProfile((linkedProfRes.data as LinkedProfile | null) ?? null)
    setUnlinkedProfiles((unlinkedProfRes.data ?? []) as LinkedProfile[])
    setAuditRows((auditRes.data ?? []) as AgentAuditRowLite[])

    if (errors.length > 0) {
      setLoadError(errors[0])
    }
    if (a && depPrice === '') setDepPrice(String(a.deposit_per_bottle || ''))
    setLoading(false)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [id, isOM, isOwner])

  useEffect(() => {
    void load()
  }, [load])

  const canDeliver = useMemo(() => {
    if (!agent || !serverStats) return '—'
    if (agent.deposit_per_bottle > 0) {
      return `${Math.max(0, serverStats.depBottles - serverStats.held).toLocaleString('en-US')} ဗူး`
    }
    return '—'
  }, [agent, serverStats])

  // Start editing agent info (G16).
  function openEditInfo() {
    if (!agent) return
    setMsg(null)
    setNotice(null)
    setEditName(agent.name)
    setEditCode(agent.code ?? '')
    setEditPhone(phone ?? '')
    setEditAddress(agent.address ?? '')
    setEditNotes(agent.notes ?? '')
    setConfirmCodeChange(false)
    setEditingInfo(true)
  }

  function onSubmitEditInfo(e: FormEvent) {
    e.preventDefault()
    if (!agent) return
    setMsg(null)
    if (!editName.trim()) {
      setMsg('ကိုယ်စားလှယ် အမည် ထည့်ပါ')
      return
    }
    const phoneErr = validateAgentPhone(editPhone)
    if (phoneErr) {
      setMsg(phoneErr)
      return
    }
    const oldCode = (agent.code ?? '').trim()
    const nextCode = editCode.trim()
    if (oldCode !== nextCode) {
      setConfirmCodeChange(true)
      return
    }
    void performSaveInfo()
  }

  async function performSaveInfo() {
    if (!id || !agent || busyAction) return
    setMsg(null)
    setNotice(null)
    setBusyAction('edit_info')
    const { error: agErr } = await supabase
      .from('agents')
      .update({
        name: editName.trim(),
        code: editCode.trim() || null,
        address: editAddress.trim() || null,
        notes: editNotes.trim() || null,
      })
      .eq('id', id)
    if (agErr) {
      setBusyAction(null)
      setConfirmCodeChange(false)
      setMsg(friendlyError(agErr))
      return
    }
    const trimmedPhone = editPhone.trim()
    if (trimmedPhone || phone !== null) {
      const { error: ctErr } = await supabase
        .from('agent_contacts')
        .upsert({ agent_id: id, phone: trimmedPhone }, { onConflict: 'agent_id' })
      if (ctErr) {
        setBusyAction(null)
        setConfirmCodeChange(false)
        setMsg(friendlyError(ctErr))
        await load()
        return
      }
    }
    setBusyAction(null)
    setConfirmCodeChange(false)
    setEditingInfo(false)
    setNotice('ကိုယ်စားလှယ် အချက်အလက် ပြင်ဆင်ပြီးပါပြီ')
    await load()
  }

  // Account link (G11).
  async function performLinkAccount() {
    if (!id || !linkProfileId || busyAction) return
    setMsg(null)
    setNotice(null)
    setBusyAction('link')
    const { error } = await supabase
      .from('profiles')
      .update({ agent_id: id })
      .eq('id', linkProfileId)
    setBusyAction(null)
    setConfirmLink(false)
    if (error) {
      setMsg(friendlyError(error))
      return
    }
    setLinkProfileId('')
    setNotice('အကောင့် ချိတ်ဆက်ပြီးပါပြီ')
    await load()
  }

  // Deposit add with confirmation + busy lock (G13).
  function onSubmitDeposit(e: FormEvent) {
    e.preventDefault()
    setMsg(null)
    const bottles = Number(depBottles) || 0
    const price = Number(depPrice) || 0
    if (bottles <= 0 || price <= 0) {
      setMsg('ဗူး အရေအတွက်နှင့် ဈေးနှုန်း မှန်ကန်စွာ ထည့်ပါ')
      return
    }
    setConfirmDeposit(true)
  }

  async function performAddDeposit() {
    if (!id || busyAction) return
    setMsg(null)
    setNotice(null)
    setBusyAction('deposit')
    const bottles = Number(depBottles) || 0
    const price = Number(depPrice) || 0
    const { error } = await supabase.from('agent_deposits').insert({
      agent_id: id,
      deposit_date: isOwner ? depDate : todayYmd,
      bottles,
      price_per_bottle: price,
      amount: bottles * price,
      note: depNote.trim() || null,
    })
    setBusyAction(null)
    setConfirmDeposit(false)
    if (error) {
      setMsg(friendlyError(error))
      return
    }
    setDepBottles('')
    setDepNote('')
    setNotice('အပေါင် မှတ်တမ်း ထည့်ပြီးပါပြီ')
    await load()
  }

  // Same-day deposit delete (G16).
  async function performDeleteDeposit(depositId: string) {
    if (busyAction) return
    setMsg(null)
    setNotice(null)
    setBusyAction('del_deposit')
    const { error } = await supabase.from('agent_deposits').delete().eq('id', depositId)
    setBusyAction(null)
    setConfirmDepDeleteId(null)
    if (error) {
      setMsg(friendlyError(error))
      return
    }
    setNotice('အပေါင် မှတ်တမ်း ဖျက်ပြီးပါပြီ')
    await load()
  }

  // Write-off add with destructive confirmation + busy lock (G13 + J-E).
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
    if (outstanding !== null && !outstandingError) {
      if (outstanding <= 0) {
        setMsg('ဤကိုယ်စားလှယ်တွင် ကြွေးကျန် မရှိပါ')
        return
      }
      if (amt > outstanding) {
        setMsg(
          `ပယ်ဖျက်ပမာဏသည် ကိုယ်စားလှယ် လက်ရှိကြွေးကျန် (${outstanding.toLocaleString('en-US')} ကျပ်) ထက် ကျော်လွန်နေပါသည်`,
        )
        return
      }
    }
    setConfirmWriteOff(true)
  }

  async function performAddWriteOff() {
    if (!id || busyAction) return
    setMsg(null)
    setNotice(null)
    setBusyAction('writeoff')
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
      setConfirmWriteOff(false)
      if (error) {
        setMsg(friendlyError(error))
        return
      }
      setWoAmount('')
      setWoNote('')
      setNotice('ကြွေးဖျက် မှတ်တမ်း ထည့်ပြီးပါပြီ')
      await load()
    } catch (err) {
      setMsg(friendlyError(err))
    } finally {
      setBusyAction(null)
    }
  }

  // Damage charge add with confirmation + busy lock (G13).
  function onSubmitCharge(e: FormEvent) {
    e.preventDefault()
    setMsg(null)
    setChargeNotice(null)
    const item = damageItems.find((it) => it.id === dmgItemId)
    if (!item) {
      setMsg('ပစ္စည်း ရွေးပါ')
      return
    }
    const qty = Number(dmgQty) || 0
    if (qty <= 0) {
      setMsg('အရေအတွက် မှန်ကန်စွာ ထည့်ပါ')
      return
    }
    setConfirmDamage(true)
  }

  async function performAddCharge() {
    if (!id || busyAction) return
    setMsg(null)
    setChargeNotice(null)
    const item = damageItems.find((it) => it.id === dmgItemId)
    if (!item) {
      setConfirmDamage(false)
      setMsg('ပစ္စည်း ရွေးပါ')
      return
    }
    const qty = Number(dmgQty) || 0
    setBusyAction('damage')
    const { error } = await supabase.from('agent_damage_charges').insert({
      agent_id: id,
      item_id: item.id,
      item_name: item.name,
      unit_price: item.unit_price,
      qty,
      total: qty * item.unit_price,
      charge_date: dmgDate,
      note: dmgNote.trim() || null,
    })
    setBusyAction(null)
    setConfirmDamage(false)
    if (error) {
      setMsg(friendlyError(error))
      return
    }
    setDmgQty('')
    setDmgNote('')
    if (item.destroys_bottle) {
      setChargeNotice(
        `ပျက်စီးမှု မှတ်တမ်းတင်ပြီးပါပြီ — စက်ရုံဗူးစုစုပေါင်း နှင့် ကိုယ်စားလှယ်လက်ကျန် −${qty.toLocaleString('en-US')} ဗူး အလိုအလျောက် လျှော့ပြီးပါပြီ — စတော့စာမျက်နှာတွင် ထပ်မံလျှော့ရန် မလိုပါ`,
      )
    } else {
      setChargeNotice('ပျက်စီးမှု မှတ်တမ်းတင်ပြီးပါပြီ')
    }
    await load()
  }

  async function onDeleteCharge(chargeId: string) {
    if (busyAction) return
    setMsg(null)
    setChargeNotice(null)
    setBusyAction('del_damage')
    const { error } = await supabase.from('agent_damage_charges').delete().eq('id', chargeId)
    setBusyAction(null)
    setConfirmChargeId(null)
    if (error) {
      setMsg(friendlyError(error))
      return
    }
    await load()
  }

  async function onHardDelete() {
    if (!id || busyAction) return
    setMsg(null)
    setBusyAction('archive')
    const { error } = await supabase.rpc('hard_delete_agent', { p_agent: id })
    setBusyAction(null)
    if (error) {
      setMsg(friendlyError(error))
      setConfirmDelete(false)
      return
    }
    navigate('/agents')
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

  const closed = Boolean(agent.closed_at)
  const collectedTotal = serverStats
    ? serverStats.collectedEntries + serverStats.paymentsTotal
    : null

  const statCards: { label: string; value: string; tone?: 'danger' }[] = [
    {
      label: 'ကိုင်ထားဗူး',
      value: closed
        ? '0 ဗူး'
        : serverStats
          ? `${serverStats.held.toLocaleString('en-US')} ဗူး`
          : '—',
    },
    {
      label: 'အပေါင်ဗူး',
      value: serverStats
        ? `${serverStats.depBottles.toLocaleString('en-US')} ဗူး (${formatMMK(serverStats.depAmount)})`
        : '—',
    },
    {
      label: 'စုစုပေါင်း ကျသင့်ငွေ',
      value: serverStats ? formatMMK(serverStats.sales) : '—',
    },
    {
      label: 'ကောက်ခံပြီး',
      value: collectedTotal !== null ? formatMMK(collectedTotal) : '—',
    },
    {
      label: outstanding !== null && outstanding < 0 ? 'ပိုပေးထားငွေ' : 'ရရန်ကျန်',
      value:
        outstanding !== null && !outstandingError
          ? formatMMK(Math.abs(outstanding))
          : '—',
      tone: outstanding !== null && outstanding > 0 ? 'danger' : undefined,
    },
    {
      label: 'ဆက်ပို့နိုင်ဗူး',
      value: closed ? 'စာရင်းပိတ်ပြီး' : canDeliver,
    },
    {
      label: 'ကြွေးပယ်ဖျက်',
      value: serverStats ? formatMMK(serverStats.write_offs_total) : '—',
    },
    {
      label: 'ပျက်စီးမှု စုစုပေါင်း',
      value: serverStats ? formatMMK(serverStats.damage_total) : '—',
    },
  ]

  const selectedDmgItem = damageItems.find((it) => it.id === dmgItemId) ?? null
  const selectedLinkProfile = unlinkedProfiles.find((p) => p.id === linkProfileId) ?? null

  const listItemCls = 'p-3.5'
  const listMetaCls = 'text-sm text-stone-500 dark:text-neutral-400'

  return (
    <div className="space-y-4 lg:space-y-6">
      <div>
        <Link
          to="/agents"
          className="inline-flex min-h-[44px] items-center text-sm font-medium text-brand-700 dark:text-brand-300"
        >
          ← ကိုယ်စားလှယ်များ
        </Link>
        <PageHeader
          title={
            <>
              {agent.name}{' '}
              {agent.code && <span className="text-base font-medium opacity-60">({agent.code})</span>}
            </>
          }
          subtitle="အပေါင်၊ ကြွေးနှင့် မှတ်တမ်း အသေးစိတ်"
        />
      </div>

      {loadError && (
        <div
          role="alert"
          className="flex flex-wrap items-center justify-between gap-2 rounded-xl border border-red-200 bg-red-50 px-3.5 py-2.5 text-sm text-red-700 dark:border-red-900/60 dark:bg-red-950/40 dark:text-red-300"
        >
          <span>အချက်အလက်အချို့ ဖတ်လို့မရပါ — {loadError}</span>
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
      {notice && (
        <p className="rounded-xl border border-brand-200 bg-brand-50/70 px-3 py-2 text-sm text-brand-900 dark:border-brand-900 dark:bg-brand-950/40 dark:text-brand-100">
          {notice}
        </p>
      )}

      <Card className="text-sm">
        <div className="space-y-1">
          <div>ဖုန်း: {phone ?? '—'}</div>
          {agent.address && <div>လိပ်စာ: {agent.address}</div>}
          <div>
            ဈေးနှုန်း: {formatMMK(agent.default_unit_price)}/ဗူး · အပေါင်:{' '}
            {formatMMK(agent.deposit_per_bottle)}/ဗူး
          </div>
          <div>
            ကြွေး ကန့်သတ်: {agent.credit_limit > 0 ? formatMMK(agent.credit_limit) : 'မကန့်သတ်'}
          </div>
          {agent.notes && <div>မှတ်ချက်: {agent.notes}</div>}
          <div>
            အခြေအနေ:{' '}
            {agent.archived_at ? (
              <span className="text-red-500">မှတ်တမ်းသိမ်းပြီး</span>
            ) : closed ? (
              <span className="text-red-500">
                စာရင်းပိတ်ပြီး ({agent.closed_at ? agent.closed_at.slice(0, 10) : ''})
              </span>
            ) : agent.active ? (
              'သုံးနေဆဲ'
            ) : (
              <span className="text-amber-700 dark:text-amber-400">နားထားသည်</span>
            )}
          </div>
        </div>

        {/* Post-create profile edit panel (G16, OM only, open agents) */}
        {isOM && !closed && !agent.archived_at && (
          <div className="mt-3 border-t border-stone-100 pt-3 dark:border-neutral-800">
            {!editingInfo ? (
              <SecondaryButton size="sm" onClick={openEditInfo} className="min-h-[44px]">
                အချက်အလက် ပြင်ဆင်ရန်
              </SecondaryButton>
            ) : (
              <form onSubmit={onSubmitEditInfo} className="space-y-2.5">
                <div className="grid grid-cols-1 gap-2.5 sm:grid-cols-2">
                  <Field label="အမည်">
                    <input
                      value={editName}
                      onChange={(e) => setEditName(e.target.value)}
                      required
                      className={inputCls}
                    />
                  </Field>
                  <Field label="ကုဒ်">
                    <input
                      value={editCode}
                      onChange={(e) => {
                        setEditCode(e.target.value)
                        setConfirmCodeChange(false)
                      }}
                      className={inputCls}
                    />
                  </Field>
                </div>
                <div className="grid grid-cols-1 gap-2.5 sm:grid-cols-2">
                  <Field label="ဖုန်း">
                    <input
                      value={editPhone}
                      onChange={(e) => setEditPhone(e.target.value)}
                      inputMode="tel"
                      className={inputCls}
                    />
                  </Field>
                  <Field label="လိပ်စာ">
                    <input
                      value={editAddress}
                      onChange={(e) => setEditAddress(e.target.value)}
                      className={inputCls}
                    />
                  </Field>
                </div>
                <Field label="မှတ်ချက်">
                  <input
                    value={editNotes}
                    onChange={(e) => setEditNotes(e.target.value)}
                    className={inputCls}
                  />
                </Field>
                {confirmCodeChange ? (
                  <div className="space-y-2 rounded-xl border border-amber-300 bg-amber-50/70 p-3 dark:border-amber-800 dark:bg-amber-950/30">
                    <p className="text-sm font-medium text-amber-900 dark:text-amber-200">
                      ကုဒ် ပြောင်းလဲမှု အတည်ပြုပါ: {(agent.code ?? '').trim() || '—'} →{' '}
                      {editCode.trim() || '—'}
                    </p>
                    <div className="flex flex-wrap gap-2">
                      <PrimaryButton
                        type="button"
                        size="sm"
                        disabled={busyAction !== null}
                        onClick={() => void performSaveInfo()}
                        className="min-h-[44px]"
                      >
                        {busyAction === 'edit_info' ? 'သိမ်းနေပါတယ်…' : 'သေချာပါတယ်, သိမ်းမည်'}
                      </PrimaryButton>
                      <SecondaryButton
                        type="button"
                        size="sm"
                        disabled={busyAction !== null}
                        onClick={() => setConfirmCodeChange(false)}
                        className="min-h-[44px]"
                      >
                        မလုပ်တော့ပါ
                      </SecondaryButton>
                    </div>
                  </div>
                ) : (
                  <div className="flex flex-wrap gap-2">
                    <PrimaryButton
                      type="submit"
                      size="sm"
                      disabled={busyAction !== null}
                      className="min-h-[44px]"
                    >
                      {busyAction === 'edit_info' ? 'သိမ်းနေပါတယ်…' : 'သိမ်းရန်'}
                    </PrimaryButton>
                    <SecondaryButton
                      type="button"
                      size="sm"
                      disabled={busyAction !== null}
                      onClick={() => setEditingInfo(false)}
                      className="min-h-[44px]"
                    >
                      မလုပ်တော့ပါ
                    </SecondaryButton>
                  </div>
                )}
              </form>
            )}
          </div>
        )}

        {!closed && (
          <Link to={`/closeout/${agent.id}`} className={`${btnPrimaryCls} mt-3 min-h-[44px] w-full`}>
            စာရင်းပိတ်ရန်
          </Link>
        )}
      </Card>

      {/* Account link card (G11) */}
      {isOM && (
        <Card className="space-y-2.5 text-sm">
          <CardTitle>ချိတ်ဆက်ထားသော အကောင့်</CardTitle>
          {linkedProfile ? (
            <div className="space-y-1">
              <div className="font-medium">
                {linkedProfile.display_name || linkedProfile.username} ({linkedProfile.username})
              </div>
              <p className="text-xs text-stone-500 dark:text-neutral-400">
                ချိတ်ဆက်ပြီးသား အကောင့်ကို ပြန်ပြင်၍ မရပါ
              </p>
            </div>
          ) : isOwner && !closed && !agent.archived_at ? (
            unlinkedProfiles.length === 0 ? (
              <p className="text-stone-500 dark:text-neutral-400">
                ချိတ်ဆက်ရန် ကိုယ်စားလှယ် အကောင့် အသစ် မရှိသေးပါ
              </p>
            ) : (
              <div className="space-y-2.5">
                <Field label="ချိတ်ဆက်မည့် အကောင့်">
                  <select
                    value={linkProfileId}
                    onChange={(e) => {
                      setLinkProfileId(e.target.value)
                      setConfirmLink(false)
                    }}
                    className={inputCls}
                  >
                    <option value="">ရွေးပါ</option>
                    {unlinkedProfiles.map((p) => (
                      <option key={p.id} value={p.id}>
                        {p.display_name ? `${p.display_name} (${p.username})` : p.username}
                      </option>
                    ))}
                  </select>
                </Field>
                {confirmLink && selectedLinkProfile ? (
                  <div className="space-y-2 rounded-xl border border-red-300 bg-red-50/70 p-3 dark:border-red-800 dark:bg-red-950/30">
                    <div className="font-semibold">
                      {selectedLinkProfile.display_name || selectedLinkProfile.username} (
                      {selectedLinkProfile.username}) → {agent.name}
                    </div>
                    <p className="text-xs font-semibold text-red-700 dark:text-red-300">
                      ချိတ်ဆက်ပြီးရင် ပြန်ပြင်၍ မရပါ
                    </p>
                    <div className="flex flex-wrap gap-2">
                      <PrimaryButton
                        type="button"
                        size="sm"
                        disabled={busyAction !== null}
                        onClick={() => void performLinkAccount()}
                        className="min-h-[44px]"
                      >
                        {busyAction === 'link' ? 'ချိတ်ဆက်နေပါတယ်…' : 'သေချာပါတယ်, ချိတ်ဆက်မည်'}
                      </PrimaryButton>
                      <SecondaryButton
                        type="button"
                        size="sm"
                        disabled={busyAction !== null}
                        onClick={() => setConfirmLink(false)}
                        className="min-h-[44px]"
                      >
                        မလုပ်တော့ပါ
                      </SecondaryButton>
                    </div>
                  </div>
                ) : (
                  <PrimaryButton
                    type="button"
                    size="sm"
                    disabled={!linkProfileId || busyAction !== null}
                    onClick={() => setConfirmLink(true)}
                    className="min-h-[44px]"
                  >
                    အကောင့် ချိတ်ဆက်ရန်
                  </PrimaryButton>
                )}
              </div>
            )
          ) : (
            <p className="text-stone-500 dark:text-neutral-400">ချိတ်ဆက်ထားသော အကောင့် မရှိပါ</p>
          )}
        </Card>
      )}

      {/* Stat cards (G8 + G14 — never uses limit(50) fallback) */}
      {statsError ? (
        <div
          role="alert"
          className="flex flex-wrap items-center justify-between gap-2 rounded-xl border border-red-200 bg-red-50 px-3.5 py-2.5 text-sm text-red-700 dark:border-red-900/60 dark:bg-red-950/40 dark:text-red-300"
        >
          <span>စာရင်းအချုပ် ဖတ်လို့မရပါ — {statsError}</span>
          <SecondaryButton size="sm" onClick={() => void load()}>
            ပြန်စမ်းပါ
          </SecondaryButton>
        </div>
      ) : null}
      <div className="grid grid-cols-2 gap-2.5 lg:grid-cols-4">
        {statCards.map((c) => (
          <StatCard key={c.label} label={c.label} value={c.value} tone={c.tone} />
        ))}
      </div>

      {/* Entries (last 50) with linked-payment trip debt (G15 + G17) */}
      <div className="space-y-2.5">
        <h2 className="px-0.5 font-semibold">ပို့ဆောင်မှု မှတ်တမ်းများ (နောက်ဆုံး ၅၀)</h2>
        <ul className={`${cardCls} divide-y divide-stone-100 overflow-hidden dark:divide-neutral-800`}>
          {entries.slice(0, 50).map((r) => {
            const timeStr = formatTime12hYangon(r.created_at)
            const split = linkedByEntry.get(r.id)
            const entryCash = r.amount_collected ?? 0
            const visitCash = entryCash + (split?.total ?? 0)
            const tripDebt = Math.max(0, r.amount - visitCash)
            return r.delivered_qty === 0 ? (
              <li key={r.id} className={listItemCls}>
                <div className="flex items-center justify-between gap-2">
                  <div className="font-medium">
                    {r.entry_date}
                    {timeStr && <span className="ml-1.5 text-xs opacity-60">{timeStr}</span>}
                  </div>
                  <span className="rounded-full bg-brand-50 px-2.5 py-0.5 text-xs font-semibold text-brand-700 dark:bg-brand-950/60 dark:text-brand-300">
                    ဗူးခွံသီးသန့် ပြန်ယူ
                  </span>
                </div>
                <div className={listMetaCls}>
                  ပြန်အပ် {r.returned_qty} ဗူး
                  {r.notes ? ` · ${r.notes}` : ''}
                </div>
              </li>
            ) : (
              <li key={r.id} className={listItemCls}>
                <div className="flex items-center justify-between gap-2">
                  <div className="font-medium">
                    {r.entry_date}
                    {timeStr && <span className="ml-1.5 text-xs opacity-60">{timeStr}</span>}
                  </div>
                  <div className="font-bold tabular-nums">{formatMMK(r.amount)}</div>
                </div>
                <div className={listMetaCls}>
                  ပို့ {r.delivered_qty} · ပြန် {r.returned_qty} · လက်ခံငွေ{' '}
                  {formatMMK(visitCash)} · ဒီခရီး ကျန်ကြွေး {formatMMK(tripDebt)}
                  {r.notes ? ` · ${r.notes}` : ''}
                </div>
                {split && split.total > 0 && (
                  <div className="mt-0.5 text-xs text-stone-500 dark:text-neutral-400">
                    ဒီနေ့ {formatMMK(entryCash)}
                    {split.oldDebt > 0 ? ` · ကြွေးဟောင်း ${formatMMK(split.oldDebt)}` : ''}
                    {split.advance > 0 ? ` · ပိုပေးထားငွေ ${formatMMK(split.advance)}` : ''}
                  </div>
                )}
              </li>
            )
          })}
          {entries.length === 0 && <li className={`${listItemCls} text-sm opacity-70`}>မှတ်တမ်း မရှိသေးပါ</li>}
        </ul>
      </div>

      {/* General Payments (last 50) */}
      <div className="space-y-2.5">
        <h2 className="px-0.5 font-semibold">ငွေကောက်ခံမှု မှတ်တမ်းများ (နောက်ဆုံး ၅၀)</h2>
        <ul className={`${cardCls} divide-y divide-stone-100 overflow-hidden dark:divide-neutral-800`}>
          {payments.slice(0, 50).map((p) => {
            const timeStr = formatTime12hYangon(p.created_at)
            return (
              <li key={p.id} className={listItemCls}>
                <div className="flex items-center justify-between gap-2">
                  <div className="font-medium">
                    {p.payment_date}
                    {timeStr && <span className="ml-1.5 text-xs opacity-60">{timeStr}</span>}
                  </div>
                  <div className="font-bold tabular-nums">{formatMMK(p.amount)}</div>
                </div>
                <div className={listMetaCls}>
                  {METHOD_LABELS[p.method] ?? p.method}
                  {p.notes ? ` · ${p.notes}` : ''}
                </div>
              </li>
            )
          })}
          {payments.length === 0 && <li className={`${listItemCls} text-sm opacity-70`}>မှတ်တမ်း မရှိသေးပါ</li>}
        </ul>
      </div>

      {/* Dedicated old_debt payments query (G15 — kind = 'old_debt', latest 50) */}
      <div className="space-y-2.5">
        <h2 className="px-0.5 font-semibold">ကြွေးဟောင်းကောက်ငွေ မှတ်တမ်း (နောက်ဆုံး ၅၀)</h2>
        <ul className={`${cardCls} divide-y divide-stone-100 overflow-hidden dark:divide-neutral-800`}>
          {oldDebtPayments.map((p) => {
            const timeStr = formatTime12hYangon(p.created_at)
            return (
              <li key={p.id} className={listItemCls}>
                <div className="flex items-center justify-between gap-2">
                  <div className="font-medium">
                    {p.payment_date}
                    {timeStr && <span className="ml-1.5 text-xs opacity-60">{timeStr}</span>}
                  </div>
                  <div className="font-bold tabular-nums">{formatMMK(p.amount)}</div>
                </div>
                <div className={listMetaCls}>
                  {METHOD_LABELS[p.method] ?? p.method}
                  {p.notes ? ` · ${p.notes}` : ''}
                </div>
              </li>
            )
          })}
          {oldDebtPayments.length === 0 && (
            <li className={`${listItemCls} text-sm opacity-70`}>ကြွေးဟောင်းကောက်ငွေ မှတ်တမ်း မရှိပါ</li>
          )}
        </ul>
      </div>

      {/* Deposits (paginated fetchAll + same-day delete + confirmation + phone stack) */}
      <Card>
        <CardTitle>အပေါင် မှတ်တမ်း ({deposits.length.toLocaleString('en-US')})</CardTitle>
        <ul className="divide-y divide-stone-100 dark:divide-neutral-800">
          {deposits.slice(0, depShown).map((d) => {
            const timeStr = formatTime12hYangon(d.created_at)
            return (
              <li key={d.id} className="py-2 text-sm">
                <div className="flex items-center justify-between gap-2">
                  <span>
                    {d.deposit_date}
                    {timeStr && <span className="ml-1 text-xs opacity-60">{timeStr}</span>} ·{' '}
                    {d.bottles.toLocaleString('en-US')} ဗူး × {formatMMK(d.price_per_bottle)}
                  </span>
                  <span className="font-semibold tabular-nums">{formatMMK(d.amount)}</span>
                </div>
                {d.note && <div className="opacity-75">{d.note}</div>}
                {isOM && !closed && isTodayYangon(d.created_at) && (
                  confirmDepDeleteId === d.id ? (
                    <div className="flex flex-wrap gap-2 pt-1.5">
                      <DangerButton
                        size="sm"
                        disabled={busyAction !== null}
                        onClick={() => void performDeleteDeposit(d.id)}
                        className="min-h-[44px]"
                      >
                        {busyAction === 'del_deposit' ? 'ဖျက်နေပါတယ်…' : 'သေချာပါတယ်, ဖျက်မည်'}
                      </DangerButton>
                      <SecondaryButton
                        size="sm"
                        disabled={busyAction !== null}
                        onClick={() => setConfirmDepDeleteId(null)}
                        className="min-h-[44px]"
                      >
                        မလုပ်တော့ပါ
                      </SecondaryButton>
                    </div>
                  ) : (
                    <button
                      type="button"
                      onClick={() => setConfirmDepDeleteId(d.id)}
                      className="inline-flex min-h-[44px] items-center text-sm font-medium text-red-600 dark:text-red-400"
                    >
                      ဖျက်ရန်
                    </button>
                  )
                )}
              </li>
            )
          })}
          {deposits.length === 0 && <li className="py-2 text-sm opacity-70">မှတ်တမ်း မရှိသေးပါ</li>}
        </ul>
        {deposits.length > depShown && (
          <div className="pt-2 text-center">
            <SecondaryButton size="sm" onClick={() => setDepShown((n) => n + 50)} className="min-h-[44px]">
              ထပ်ပြမည် ({depShown}/{deposits.length})
            </SecondaryButton>
          </div>
        )}
        {!closed && (
          <form onSubmit={onSubmitDeposit} className="space-y-2.5 pt-3">
            <div className="grid grid-cols-1 gap-2.5 sm:grid-cols-3">
              <Field label="ရက်စွဲ">
                <input
                  type="date"
                  value={isOwner ? depDate : todayYmd}
                  onChange={(e) => setDepDate(e.target.value)}
                  max={todayYmd}
                  disabled={!isOwner}
                  required
                  className={inputCls}
                />
              </Field>
              <Field label="ဗူး">
                <MoneyInput
                  value={depBottles}
                  onValueChange={(v) => {
                    setDepBottles(v)
                    setConfirmDeposit(false)
                  }}
                  required
                  className={inputCls}
                />
              </Field>
              <Field label="ဈေးနှုန်း/ဗူး">
                <MoneyInput
                  value={depPrice}
                  onValueChange={(v) => {
                    setDepPrice(v)
                    setConfirmDeposit(false)
                  }}
                  required
                  className={inputCls}
                />
              </Field>
            </div>
            <div className="text-sm opacity-75">
              စုစုပေါင်း: {formatMMK((Number(depBottles) || 0) * (Number(depPrice) || 0))}
            </div>
            <input
              value={depNote}
              onChange={(e) => setDepNote(e.target.value)}
              placeholder="မှတ်ချက် (ရှိလျှင်)"
              className={inputCls}
            />
            {confirmDeposit ? (
              <div className="space-y-2 rounded-xl border border-brand-600 p-3 dark:border-brand-800">
                <div className="text-sm font-semibold">အပေါင် ထည့်သွင်းမှု အတည်ပြုချက်</div>
                <p className="text-sm">
                  {agent.name} · {(Number(depBottles) || 0).toLocaleString('en-US')} ဗူး ×{' '}
                  {formatMMK(Number(depPrice) || 0)} ={' '}
                  <span className="font-bold tabular-nums">
                    {formatMMK((Number(depBottles) || 0) * (Number(depPrice) || 0))}
                  </span>
                </p>
                <div className="flex flex-wrap gap-2">
                  <PrimaryButton
                    type="button"
                    disabled={busyAction !== null}
                    onClick={() => void performAddDeposit()}
                    className="min-h-[44px] flex-1"
                  >
                    {busyAction === 'deposit' ? 'သိမ်းနေပါတယ်…' : 'သေချာပါတယ်, သိမ်းမည်'}
                  </PrimaryButton>
                  <SecondaryButton
                    type="button"
                    disabled={busyAction !== null}
                    onClick={() => setConfirmDeposit(false)}
                    className="min-h-[44px] flex-1"
                  >
                    မလုပ်တော့ပါ
                  </SecondaryButton>
                </div>
              </div>
            ) : (
              <PrimaryButton type="submit" disabled={busyAction !== null} className="min-h-[44px] w-full">
                အပေါင် ထည့်ရန်
              </PrimaryButton>
            )}
          </form>
        )}
      </Card>

      {/* Write-offs (paginated fetchAll + destructive confirm) */}
      <Card>
        <CardTitle>ကြွေးဖျက် မှတ်တမ်း (Write-off) ({writeOffs.length.toLocaleString('en-US')})</CardTitle>
        <ul className="divide-y divide-stone-100 dark:divide-neutral-800">
          {writeOffs.slice(0, woShown).map((w) => {
            const timeStr = formatTime12hYangon(w.created_at)
            return (
              <li key={w.id} className="py-2 text-sm">
                <div className="flex items-center justify-between gap-2">
                  <span>
                    {w.writeoff_date}
                    {timeStr && <span className="ml-1 text-xs opacity-60">{timeStr}</span>}
                  </span>
                  <span className="font-semibold tabular-nums">{formatMMK(w.amount)}</span>
                </div>
                <div className="opacity-75">{w.note}</div>
              </li>
            )
          })}
          {writeOffs.length === 0 && <li className="py-2 text-sm opacity-70">မှတ်တမ်း မရှိသေးပါ</li>}
        </ul>
        {writeOffs.length > woShown && (
          <div className="pt-2 text-center">
            <SecondaryButton size="sm" onClick={() => setWoShown((n) => n + 50)} className="min-h-[44px]">
              ထပ်ပြမည် ({woShown}/{writeOffs.length})
            </SecondaryButton>
          </div>
        )}
        {!closed && (
          <form onSubmit={onSubmitWriteOff} className="space-y-2.5 pt-3">
            <div className="grid grid-cols-1 gap-2.5 sm:grid-cols-2">
              <Field label="ပမာဏ (ကျပ်)">
                <MoneyInput
                  value={woAmount}
                  onValueChange={(v) => {
                    setWoAmount(v)
                    setConfirmWriteOff(false)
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
                    setConfirmWriteOff(false)
                  }}
                  required
                  className={inputCls}
                />
              </Field>
            </div>
            {confirmWriteOff ? (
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
                    disabled={busyAction !== null}
                    onClick={() => void performAddWriteOff()}
                    className="min-h-[44px] flex-1"
                  >
                    {busyAction === 'writeoff' ? 'သိမ်းနေပါတယ်…' : 'သေချာပါတယ်, ကြွေးဖျက်မည်'}
                  </DangerButton>
                  <SecondaryButton
                    type="button"
                    disabled={busyAction !== null}
                    onClick={() => setConfirmWriteOff(false)}
                    className="min-h-[44px] flex-1"
                  >
                    မလုပ်တော့ပါ
                  </SecondaryButton>
                </div>
              </div>
            ) : (
              <PrimaryButton type="submit" disabled={busyAction !== null} className="min-h-[44px] w-full">
                ကြွေးဖျက် ထည့်ရန်
              </PrimaryButton>
            )}
          </form>
        )}
      </Card>

      {/* Damage charges (paginated fetchAll + once-per-mount items + confirmation) */}
      <Card>
        <CardTitle>ပျက်စီးမှု မှတ်တမ်းများ ({charges.length.toLocaleString('en-US')})</CardTitle>
        {chargeNotice && (
          <p className="mt-2 rounded-xl border border-brand-200 bg-brand-50/70 px-3 py-2 text-sm text-brand-900 dark:border-brand-900 dark:bg-brand-950/40 dark:text-brand-100">
            {chargeNotice}
          </p>
        )}
        <ul className="divide-y divide-stone-100 dark:divide-neutral-800">
          {charges.slice(0, chargesShown).map((c) => {
            const timeStr = formatTime12hYangon(c.created_at)
            return (
              <li key={c.id} className="py-2 text-sm">
                <div className="flex items-center justify-between gap-2">
                  <span>
                    {c.charge_date}
                    {timeStr && <span className="ml-1 text-xs opacity-60">{timeStr}</span>} ·{' '}
                    {c.item_name} × {c.qty.toLocaleString('en-US')}
                  </span>
                  <span className="font-semibold tabular-nums">{formatMMK(c.total)}</span>
                </div>
                <div className="opacity-75">
                  တစ်ခုဈေး {formatMMK(c.unit_price)}
                  {c.destroys_bottle ? ' · ဗူးစာရင်းလျှော့ပြီး' : ''}
                  {c.note ? ` · ${c.note}` : ''}
                </div>
                {isOwner && !closed && isTodayYangon(c.created_at) &&
                  (confirmChargeId === c.id ? (
                    <div className="flex flex-wrap gap-2 pt-1.5">
                      <DangerButton
                        size="sm"
                        disabled={busyAction !== null}
                        onClick={() => void onDeleteCharge(c.id)}
                        className="min-h-[44px]"
                      >
                        {busyAction === 'del_damage' ? 'ဖျက်နေပါတယ်…' : 'သေချာပါတယ်, ဖျက်မည်'}
                      </DangerButton>
                      <SecondaryButton
                        size="sm"
                        disabled={busyAction !== null}
                        onClick={() => setConfirmChargeId(null)}
                        className="min-h-[44px]"
                      >
                        မလုပ်တော့ပါ
                      </SecondaryButton>
                    </div>
                  ) : (
                    <button
                      type="button"
                      onClick={() => setConfirmChargeId(c.id)}
                      className="inline-flex min-h-[44px] items-center text-sm font-medium text-red-600 dark:text-red-400"
                    >
                      ဖျက်ရန်
                    </button>
                  ))}
              </li>
            )
          })}
          {charges.length === 0 && <li className="py-2 text-sm opacity-70">မှတ်တမ်း မရှိသေးပါ</li>}
        </ul>
        {charges.length > chargesShown && (
          <div className="pt-2 text-center">
            <SecondaryButton size="sm" onClick={() => setChargesShown((n) => n + 50)} className="min-h-[44px]">
              ထပ်ပြမည် ({chargesShown}/{charges.length})
            </SecondaryButton>
          </div>
        )}
        {charges.length > 0 && (
          <div className="pt-2 text-sm opacity-75">
            ပျက်စီးမှု စုစုပေါင်း: {formatMMK(charges.reduce((s, c) => s + c.total, 0))} (ရရန်ကျန်ထဲ
            ပါဝင်ပြီး)
          </div>
        )}
        {isOwner &&
          !closed &&
          (damageItemsError ? (
            <div className="flex flex-wrap items-center justify-between gap-2 pt-3 text-sm text-red-600">
              <span>ပျက်စီးမှု ဈေးနှုန်းစာရင်း ဖတ်မရပါ — {damageItemsError}</span>
              <SecondaryButton size="sm" onClick={() => void loadDamageItems()}>
                ပြန်စမ်းပါ
              </SecondaryButton>
            </div>
          ) : damageItems.length === 0 ? (
            <p className="pt-3 text-sm opacity-75">
              ဈေးနှုန်း စာရင်းမှာ ပစ္စည်း မရှိသေးပါ —{' '}
              <Link to="/damage-items" className="font-medium text-brand-700 dark:text-brand-300">
                ပျက်စီးမှု ဈေးနှုန်းများ
              </Link>{' '}
              မှာ အရင် ထည့်ပါ
            </p>
          ) : (
            <form onSubmit={onSubmitCharge} className="space-y-2.5 pt-3">
              <div className="grid grid-cols-1 gap-2.5 sm:grid-cols-2">
                <Field label="ပစ္စည်း">
                  <select
                    value={dmgItemId}
                    onChange={(e) => {
                      setDmgItemId(e.target.value)
                      setConfirmDamage(false)
                    }}
                    required
                    className={inputCls}
                  >
                    <option value="">ရွေးပါ</option>
                    {damageItems.map((it) => (
                      <option key={it.id} value={it.id}>
                        {it.name} — {formatMMK(it.unit_price)}
                        {it.destroys_bottle ? ' (ဗူးစာရင်းလျှော့မည်)' : ''}
                      </option>
                    ))}
                  </select>
                </Field>
                <Field label="အရေအတွက်">
                  <MoneyInput
                    value={dmgQty}
                    onValueChange={(v) => {
                      setDmgQty(v)
                      setConfirmDamage(false)
                    }}
                    required
                    className={inputCls}
                  />
                </Field>
              </div>
              <div className="grid grid-cols-1 gap-2.5 sm:grid-cols-2">
                <Field label="ရက်စွဲ">
                  <input
                    type="date"
                    value={dmgDate}
                    onChange={(e) => setDmgDate(e.target.value)}
                    max={todayYmd}
                    required
                    className={inputCls}
                  />
                </Field>
                <Field label="မှတ်ချက် (ရှိလျှင်)">
                  <input
                    value={dmgNote}
                    onChange={(e) => setDmgNote(e.target.value)}
                    className={inputCls}
                  />
                </Field>
              </div>
              <div className="text-sm opacity-75">
                စုစုပေါင်း:{' '}
                {formatMMK((Number(dmgQty) || 0) * (selectedDmgItem?.unit_price ?? 0))}
              </div>
              {confirmDamage && selectedDmgItem ? (
                <div className="space-y-2 rounded-xl border border-brand-600 p-3 dark:border-brand-800">
                  <div className="text-sm font-semibold">ပျက်စီးမှု မှတ်တမ်း အတည်ပြုချက်</div>
                  <p className="text-sm">
                    {agent.name} · {selectedDmgItem.name} × {(Number(dmgQty) || 0).toLocaleString('en-US')} ={' '}
                    <span className="font-bold tabular-nums">
                      {formatMMK((Number(dmgQty) || 0) * selectedDmgItem.unit_price)}
                    </span>
                    {selectedDmgItem.destroys_bottle ? ' (ဗူးစာရင်းလျှော့မည်)' : ''}
                  </p>
                  <div className="flex flex-wrap gap-2">
                    <PrimaryButton
                      type="button"
                      disabled={busyAction !== null}
                      onClick={() => void performAddCharge()}
                      className="min-h-[44px] flex-1"
                    >
                      {busyAction === 'damage' ? 'သိမ်းနေပါတယ်…' : 'သေချာပါတယ်, သိမ်းမည်'}
                    </PrimaryButton>
                    <SecondaryButton
                      type="button"
                      disabled={busyAction !== null}
                      onClick={() => setConfirmDamage(false)}
                      className="min-h-[44px] flex-1"
                    >
                      မလုပ်တော့ပါ
                    </SecondaryButton>
                  </div>
                </div>
              ) : (
                <PrimaryButton type="submit" disabled={busyAction !== null} className="min-h-[44px] w-full">
                  စရိတ် မှတ်တမ်းတင်ရန်
                </PrimaryButton>
              )}
            </form>
          ))}
      </Card>

      {/* Audit history (G16, OM only) */}
      {isOM && (
        <Card>
          <CardTitle>ပြောင်းလဲမှု မှတ်တမ်း (နောက်ဆုံး ၃၀)</CardTitle>
          <ul className="divide-y divide-stone-100 dark:divide-neutral-800">
            {auditRows.map((a) => {
              const summary = summarizeAgentAuditRow(a)
              const timeStr = formatTime12hYangon(a.created_at)
              return (
                <li key={a.id} className="py-2 text-sm">
                  <div className="flex items-center justify-between gap-2">
                    <span className="font-medium">{summary.title}</span>
                    <span className="text-xs text-stone-500 dark:text-neutral-400">
                      {a.created_at.slice(0, 10)}
                      {timeStr ? ` · ${timeStr}` : ''}
                    </span>
                  </div>
                  {summary.changes.length > 0 && (
                    <div className="mt-0.5 text-xs text-stone-500 dark:text-neutral-400">
                      {summary.changes.join(' · ')}
                    </div>
                  )}
                </li>
              )
            })}
            {auditRows.length === 0 && (
              <li className="py-2 text-sm opacity-70">မှတ်တမ်း မရှိသေးပါ</li>
            )}
          </ul>
        </Card>
      )}

      {closed && settlement && (
        <>
          <SettlementSummary s={settlement} />
          {isOwner && !agent.archived_at &&
            (confirmDelete ? (
              <div className="space-y-2">
                <p className="text-sm text-stone-500 dark:text-neutral-400">
                  ဖုန်းနံပါတ်နှင့် စာရင်းများ ဖျက်မည်မဟုတ်ပါ။ အလုပ်စာရင်းကနေပဲ ဖယ်ပါတယ်။
                </p>
                <div className="flex flex-wrap gap-2">
                  <DangerButton
                    size="sm"
                    disabled={busyAction !== null}
                    onClick={() => void onHardDelete()}
                    className="min-h-[44px]"
                  >
                    {busyAction === 'archive' ? 'သိမ်းနေပါတယ်…' : 'သေချာပါတယ်, မှတ်တမ်းသိမ်းမည်'}
                  </DangerButton>
                  <SecondaryButton
                    size="sm"
                    disabled={busyAction !== null}
                    onClick={() => setConfirmDelete(false)}
                    className="min-h-[44px]"
                  >
                    မလုပ်တော့ပါ
                  </SecondaryButton>
                </div>
              </div>
            ) : (
              <button
                type="button"
                onClick={() => setConfirmDelete(true)}
                className="inline-flex min-h-[44px] items-center px-1 text-sm font-medium text-red-600 dark:text-red-400"
              >
                ကိုယ်စားလှယ်ကို မှတ်တမ်းသိမ်းရန် (Owner သာ)
              </button>
            ))}
        </>
      )}
    </div>
  )
}
