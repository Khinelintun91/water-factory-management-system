import { useCallback, useEffect, useMemo, useRef, useState, type FormEvent } from 'react'
import { useNavigate } from 'react-router-dom'
import {
  AlertTriangle,
  CheckCircle2,
  ChevronDown,
  Eye,
  EyeOff,
  History,
  KeyRound,
  Lock,
  Pencil,
  RefreshCw,
  Search,
  Shield,
  Store,
  Unlock,
  UserPlus,
  Users,
  X,
} from 'lucide-react'
import { supabase } from '../lib/supabase'
import { friendlyError } from '../lib/friendlyError'
import { fetchAll } from '../lib/fetchAll'
import { useAuth } from '../context/AuthContext'
import { validateOwnerOwnPinReset } from '../lib/pack2Guards'
import { ICON_STROKE } from '../components/icons'
import {
  CREATABLE_ROLES,
  agentReactivationBlocker,
  canDeactivateProfile,
  filterProfiles,
  groupProfilesBySection,
  isSalariedRole,
  needsDeactivateOperationalReminder,
  selectableAgentsForLogin,
  validateNewUserForm,
  validateOtherUserPinReset,
} from '../lib/users'
import {
  fmtTime12,
  formatMMK,
  personName,
  ROLE_LABELS,
  todayYangon,
  type Agent,
  type Profile,
  type Role,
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
  inputCls,
} from '../components/ui'

/** One row of the owner-only login history (login_logs, read-only). */
type LoginLogRow = {
  id: string
  username: string
  success: boolean
  user_agent: string | null
  created_at: string
}

function fmtNum(n: number): string {
  return n.toLocaleString('en-US')
}

export default function UsersPage() {
  const { profile: me, isPrimaryOwner } = useAuth()
  const [todayYmd, setTodayYmd] = useState<string>(() => todayYangon())
  const [rows, setRows] = useState<Profile[]>([])
  const [loginLogs, setLoginLogs] = useState<LoginLogRow[]>([])
  const [logsOpen, setLogsOpen] = useState(false)
  // Account-list accordion: key of the one expanded role group, or null
  // when all groups are collapsed (the page-load default).
  const [openSection, setOpenSection] = useState<string | null>(null)
  const [searchQuery, setSearchQuery] = useState('')
  const [logFilter, setLogFilter] = useState<'all' | 'ok' | 'fail'>('all')
  const [logShown, setLogShown] = useState(20)
  const [agents, setAgents] = useState<Agent[]>([])
  const [salaries, setSalaries] = useState<Record<string, number>>({})
  const [loading, setLoading] = useState(true)
  const [refreshing, setRefreshing] = useState(false)
  const [hasLoadedOnce, setHasLoadedOnce] = useState(false)
  const [loadError, setLoadError] = useState<string | null>(null)
  const [loadWarning, setLoadWarning] = useState<string | null>(null)
  const [msg, setMsg] = useState<string | null>(null)
  const [okMsg, setOkMsg] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)

  // In-page 2-step confirmation state for deactivate/reactivate (replaces window.confirm)
  const [confirmToggleId, setConfirmToggleId] = useState<string | null>(null)
  const [toggleBusyId, setToggleBusyId] = useState<string | null>(null)

  const [username, setUsername] = useState('')
  const [displayName, setDisplayName] = useState('')
  const [pin, setPin] = useState('')
  const [showCreatePin, setShowCreatePin] = useState(false)
  const [role, setRole] = useState<Role>('staff')
  const [agentId, setAgentId] = useState('')

  const loadSeqRef = useRef(0)
  const mountedRef = useRef(true)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  const load = useCallback(async (isRefresh = false) => {
    const seq = ++loadSeqRef.current
    if (isRefresh) setRefreshing(true)
    else setLoading(true)
    setLoadError(null)
    setLoadWarning(null)
    try {
      const [pRows, aRows, ssRows, logRes] = await Promise.all([
        fetchAll<Profile>((from, to) =>
          supabase
            .from('profiles')
            .select('id, username, display_name, role, agent_id, active')
            .order('created_at', { ascending: true })
            .order('id', { ascending: true })
            .range(from, to),
        ),
        fetchAll<Agent>((from, to) =>
          supabase
            .from('agents')
            .select('*')
            .order('created_at', { ascending: true })
            .order('id', { ascending: true })
            .range(from, to),
        ),
        fetchAll<{ user_id: string; monthly_salary: number }>((from, to) =>
          supabase
            .from('salary_settings')
            .select('user_id, monthly_salary')
            .order('user_id', { ascending: true })
            .range(from, to),
        ).catch((err) => ({ __error: err as Error })),
        supabase
          .from('login_logs')
          .select('id, username, success, user_agent, created_at')
          .order('created_at', { ascending: false })
          .limit(500),
      ])
      if (!mountedRef.current || seq !== loadSeqRef.current) return

      setRows(pRows)
      setAgents(aRows)

      const warnings: string[] = []
      if (Array.isArray(ssRows)) {
        const salMap: Record<string, number> = {}
        for (const s of ssRows) salMap[s.user_id] = s.monthly_salary
        setSalaries(salMap)
      } else {
        warnings.push('လစာ စာရင်း')
      }

      if (!logRes.error) {
        setLoginLogs((logRes.data ?? []) as LoginLogRow[])
      } else {
        warnings.push('Login မှတ်တမ်း')
      }

      if (warnings.length > 0) {
        setLoadWarning(warnings.join(' · '))
      }
      setHasLoadedOnce(true)
    } catch (err) {
      if (!mountedRef.current || seq !== loadSeqRef.current) return
      setLoadError(friendlyError(err))
    }
    if (mountedRef.current && seq === loadSeqRef.current) {
      setLoading(false)
      setRefreshing(false)
    }
  }, [])

  useEffect(() => {
    void load(false)
  }, [load])

  // Yangon midnight rollover for login-history day labels ("ဒီနေ့" / "မနေ့က")
  useEffect(() => {
    const checkRollover = () => {
      if (document.visibilityState === 'hidden') return
      const next = todayYangon()
      if (next !== todayYmd) {
        setTodayYmd(next)
        void load(true)
      }
    }
    window.addEventListener('focus', checkRollover)
    document.addEventListener('visibilitychange', checkRollover)
    return () => {
      window.removeEventListener('focus', checkRollover)
      document.removeEventListener('visibilitychange', checkRollover)
    }
  }, [todayYmd, load])

  function showMsg(m: string | null) {
    setMsg(m)
    if (m) setOkMsg(null)
  }

  function showOk(m: string) {
    setOkMsg(m)
    setMsg(null)
  }

  const agentsById = useMemo(() => new Map(agents.map((a) => [a.id, a])), [agents])
  const agentNameById = useMemo(() => new Map(agents.map((a) => [a.id, a.name])), [agents])
  const selectableAgents = useMemo(() => selectableAgentsForLogin(agents, rows), [agents, rows])

  async function confirmToggleActive(p: Profile) {
    showMsg(null)
    if (!canDeactivateProfile(p)) {
      showMsg('ပင်မပိုင်ရှင် အကောင့်ကို ပိတ်၍ မရပါ')
      setConfirmToggleId(null)
      return
    }
    setToggleBusyId(p.id)
    const nextActive = !p.active
    const { error } = await supabase
      .from('profiles')
      .update({ active: nextActive })
      .eq('id', p.id)
    setToggleBusyId(null)
    if (error) {
      showMsg(friendlyError(error))
      return
    }
    setConfirmToggleId(null)
    showOk(
      nextActive
        ? 'အကောင့်ကို ပြန်လည် ဖွင့်ပြီးပါပြီ'
        : 'အကောင့်ကို ပိတ်ပြီး စက်အားလုံးမှ ထွက်စေပြီးပါပြီ',
    )
    await load(true)
  }

  async function onCreate(e: FormEvent) {
    e.preventDefault()
    showMsg(null)
    const check = validateNewUserForm({ username, pin, role, agentId })
    if (!check.ok) {
      showMsg(check.error)
      return
    }
    setBusy(true)
    const { error } = await supabase.rpc('admin_create_user', {
      p_username: username.trim().toLowerCase(),
      p_pin: pin,
      p_role: role,
      p_agent_id: role === 'agent' ? agentId : null,
      p_display_name: displayName.trim() ? displayName.trim() : null,
    })
    setBusy(false)
    if (error) {
      showMsg(friendlyError(error))
      return
    }
    setUsername('')
    setDisplayName('')
    setPin('')
    setShowCreatePin(false)
    setAgentId('')
    showOk('အကောင့်အသစ် ဆောက်ပြီးပါပြီ')
    await load(true)
  }

  // Login-history views: Yangon day keys for grouping, the collapsed
  // card's summary counts, and the filtered, paged, day-grouped rows.
  const ymdOf = (ts: string) =>
    new Date(ts).toLocaleDateString('en-CA', { timeZone: 'Asia/Yangon' })
  const yesterdayKey = new Date(Date.parse(`${todayYmd}T00:00:00Z`) - 86_400_000)
    .toISOString()
    .slice(0, 10)
  const dayLabel = (key: string) =>
    key === todayYmd
      ? 'ဒီနေ့'
      : key === yesterdayKey
        ? 'မနေ့က'
        : `${Number(key.slice(8, 10))}/${Number(key.slice(5, 7))}/${key.slice(0, 4)}`
  const logsTodayCount = loginLogs.filter((r) => ymdOf(r.created_at) === todayYmd).length
  const logsTodayFailCount = loginLogs.filter(
    (r) => !r.success && ymdOf(r.created_at) === todayYmd,
  ).length
  const filteredLogs = loginLogs.filter((r) =>
    logFilter === 'all' ? true : logFilter === 'ok' ? r.success : !r.success,
  )
  const logGroups: { key: string; rows: LoginLogRow[] }[] = []
  for (const r of filteredLogs.slice(0, logShown)) {
    const k = ymdOf(r.created_at)
    const g = logGroups[logGroups.length - 1]
    if (g && g.key === k) g.rows.push(r)
    else logGroups.push({ key: k, rows: [r] })
  }

  const filteredRows = useMemo(
    () => filterProfiles(rows, searchQuery, agentNameById),
    [rows, searchQuery, agentNameById],
  )
  const accountSections = useMemo(() => groupProfilesBySection(filteredRows), [filteredRows])
  const isSearching = searchQuery.trim().length > 0

  function renderAccountRow(p: Profile) {
    const isOwnerAccount = !canDeactivateProfile(p)
    const linkedAgentName = p.agent_id ? agentNameById.get(p.agent_id) ?? null : null
    const isConfirmOpen = confirmToggleId === p.id
    const isRowBusy = toggleBusyId === p.id
    const reactivateBlocker = agentReactivationBlocker(p, agentsById, rows)

    return (
      <li key={p.id} className="space-y-2.5 p-4">
        <div className="flex flex-wrap items-start justify-between gap-2.5">
          <div className="min-w-0 flex-1 space-y-1">
            <div className="flex flex-wrap items-center gap-2">
              <span className="font-semibold text-slate-900 dark:text-sky-50">
                {personName(p)}
              </span>
              {!p.active && (
                <span className="inline-flex items-center rounded-full bg-red-100 px-2.5 py-0.5 text-xs font-semibold text-red-700 dark:bg-red-950/60 dark:text-red-200">
                  ပိတ်ထားသည်
                </span>
              )}
              {isOwnerAccount && (
                <span className="inline-flex items-center gap-1 rounded-full bg-sky-100 px-2.5 py-0.5 text-xs font-semibold text-sky-800 dark:bg-sky-900/60 dark:text-sky-200">
                  <Shield className="h-3.5 w-3.5 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                  <span>ပင်မပိုင်ရှင်</span>
                </span>
              )}
            </div>

            <div className="flex flex-wrap items-center gap-x-2 gap-y-1 text-xs text-slate-500 dark:text-sky-200/75">
              <span className="font-mono">@{p.username}</span>
              <span>·</span>
              <span>{ROLE_LABELS[p.role]}</span>
            </div>

            {linkedAgentName && (
              <div className="inline-flex items-center gap-1.5 rounded-full border border-sky-200/80 bg-sky-50/80 px-2.5 py-0.5 text-xs font-medium text-sky-800 dark:border-sky-400/25 dark:bg-sky-950/50 dark:text-sky-200">
                <Store className="h-3.5 w-3.5 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                <span>{linkedAgentName}</span>
              </div>
            )}

            {isSalariedRole(p.role) && (
              <div className="text-xs text-slate-600 dark:text-sky-200/80">
                <span>လစာ:</span>{' '}
                <span className="font-semibold tabular-nums text-slate-900 dark:text-sky-50">
                  {salaries[p.id] != null ? formatMMK(salaries[p.id]) : '—'}
                </span>
              </div>
            )}
          </div>

          {!isOwnerAccount && (
            <SecondaryButton
              size="sm"
              onClick={() => setConfirmToggleId(isConfirmOpen ? null : p.id)}
              disabled={isRowBusy}
              className="shrink-0"
            >
              {p.active ? (
                <>
                  <Lock className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                  <span>ပိတ်</span>
                </>
              ) : (
                <>
                  <Unlock className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                  <span>ဖွင့်</span>
                </>
              )}
            </SecondaryButton>
          )}
        </div>

        {/* N5: In-page 2-step confirmation panel for deactivate / reactivate */}
        {isConfirmOpen && !isOwnerAccount && (
          <div
            className={`space-y-2.5 rounded-2xl border p-3.5 text-xs ${
              p.active
                ? 'border-red-300/85 bg-red-50/85 text-red-950 dark:border-red-500/40 dark:bg-red-950/45 dark:text-red-100'
                : 'border-sky-300/85 bg-sky-50/85 text-slate-900 dark:border-sky-400/35 dark:bg-sky-950/45 dark:text-sky-50'
            }`}
          >
            {p.active ? (
              <>
                <div className="flex items-start gap-2">
                  <AlertTriangle
                    className="mt-1 h-4 w-4 shrink-0 text-red-600 dark:text-red-400"
                    strokeWidth={ICON_STROKE}
                    aria-hidden="true"
                  />
                  <div className="space-y-1">
                    <p className="text-sm font-semibold">
                      <span>အကောင့် ပိတ်ရန် အတည်ပြုပါ</span> ({p.username})
                    </p>
                    <p>
                      ပိတ်လိုက်သည်နှင့် ဤအကောင့်သည် စက်အားလုံးမှ ချက်ချင်း ထွက်သွားမည်ဖြစ်ပြီး
                      ပြန်ဝင်၍ မရတော့ပါ။
                    </p>
                    {needsDeactivateOperationalReminder(p.role) && (
                      <p className="font-medium text-amber-900 dark:text-amber-200">
                        သတိပြုရန် — မပိတ်မီ ယနေ့ ငွေလွှဲအပ်ရန် ကျန်ငွေနှင့် မပေးရသေးသော လစာ/ကြိုတင်ငွေ
                        ရှိမရှိ စစ်ဆေးပါ။
                      </p>
                    )}
                  </div>
                </div>
                <div className="flex flex-wrap gap-2">
                  <DangerButton
                    size="sm"
                    onClick={() => void confirmToggleActive(p)}
                    disabled={isRowBusy}
                    className="flex-1"
                  >
                    {isRowBusy ? 'ပိတ်နေပါတယ်…' : 'သေချာပါတယ် — အကောင့် ပိတ်မည်'}
                  </DangerButton>
                  <SecondaryButton
                    size="sm"
                    onClick={() => setConfirmToggleId(null)}
                    disabled={isRowBusy}
                    className="flex-1"
                  >
                    မလုပ်တော့ပါ
                  </SecondaryButton>
                </div>
              </>
            ) : reactivateBlocker ? (
              <div className="space-y-2">
                <div className="flex items-start gap-2 text-amber-950 dark:text-amber-100">
                  <AlertTriangle
                    className="mt-1 h-4 w-4 shrink-0 text-amber-600 dark:text-amber-400"
                    strokeWidth={ICON_STROKE}
                    aria-hidden="true"
                  />
                  <p>
                    {reactivateBlocker === 'closed_or_archived'
                      ? 'စာရင်းပိတ်ပြီး သို့မဟုတ် သိမ်းထားသော ကိုယ်စားလှယ်အတွက် အကောင့် ဖွင့်၍ မရပါ'
                      : 'ဒီ ကိုယ်စားလှယ်အတွက် အသုံးပြုနေသော အကောင့် ရှိပြီးသားပါ'}
                  </p>
                </div>
                <SecondaryButton
                  size="sm"
                  onClick={() => setConfirmToggleId(null)}
                  className="w-full"
                >
                  ပိတ်ရန်
                </SecondaryButton>
              </div>
            ) : (
              <>
                <div className="space-y-1">
                  <p className="text-sm font-semibold">
                    <span>အကောင့် ပြန်ဖွင့်ရန် အတည်ပြုပါ</span> ({p.username})
                  </p>
                  <p>
                    ပြန်ဖွင့်လိုက်ပါက ဤအကောင့်ဖြင့် စနစ်ထဲသို့ ပြန်လည် ဝင်ရောက်နိုင်မည်ဖြစ်ပါသည်။
                  </p>
                </div>
                <div className="flex flex-wrap gap-2">
                  <PrimaryButton
                    size="sm"
                    onClick={() => void confirmToggleActive(p)}
                    disabled={isRowBusy}
                    className="flex-1"
                  >
                    {isRowBusy ? 'ဖွင့်နေပါတယ်…' : 'သေချာပါတယ် — အကောင့် ပြန်ဖွင့်မည်'}
                  </PrimaryButton>
                  <SecondaryButton
                    size="sm"
                    onClick={() => setConfirmToggleId(null)}
                    disabled={isRowBusy}
                    className="flex-1"
                  >
                    မလုပ်တော့ပါ
                  </SecondaryButton>
                </div>
              </>
            )}
          </div>
        )}

        <div className="flex flex-wrap items-center gap-2">
          <DisplayNameEditor profile={p} onMsg={showMsg} onOk={showOk} onChanged={() => load(true)} />
          <PinResetEditor profile={p} isSelf={p.id === me?.id} onMsg={showMsg} onOk={showOk} />
        </div>
      </li>
    )
  }

  return (
    <div className="space-y-4 lg:space-y-6">
      <PageHeader
        title="အသုံးပြုသူများ"
        subtitle="အကောင့်အသစ် ဆောက်ရန်နှင့် အခန်းကဏ္ဍများ စီမံရန်"
        action={
          <SecondaryButton
            size="sm"
            onClick={() => void load(true)}
            disabled={loading || refreshing}
          >
            <RefreshCw
              className={`h-4 w-4 shrink-0 ${refreshing ? 'animate-spin' : ''}`}
              strokeWidth={ICON_STROKE}
              aria-hidden="true"
            />
            <span>{refreshing ? 'ဖတ်နေပါတယ်…' : 'ပြန်လည်ဖတ်ရန်'}</span>
          </SecondaryButton>
        }
      />

      {/* Top feedback banners — always visible on 360px phones regardless of which accordion acted */}
      {okMsg && (
        <Banner tone="brand">
          <div className="flex items-start gap-2">
            <CheckCircle2
              className="mt-1 h-4 w-4 shrink-0"
              strokeWidth={ICON_STROKE}
              aria-hidden="true"
            />
            <span>{okMsg}</span>
          </div>
        </Banner>
      )}
      {msg && (
        <Banner tone="red">
          <div className="flex items-start gap-2">
            <AlertTriangle
              className="mt-1 h-4 w-4 shrink-0"
              strokeWidth={ICON_STROKE}
              aria-hidden="true"
            />
            <span>{msg}</span>
          </div>
        </Banner>
      )}
      {loadWarning && (
        <Banner tone="amber">
          <div className="flex flex-wrap items-center justify-between gap-2">
            <div className="flex items-start gap-2 text-xs">
              <AlertTriangle
                className="mt-1 h-4 w-4 shrink-0"
                strokeWidth={ICON_STROKE}
                aria-hidden="true"
              />
              <span>
                <span>တချို့ အချက်အလက်များ ဖတ်မရပါ</span> ({loadWarning})
              </span>
            </div>
            <SecondaryButton size="sm" onClick={() => void load(true)} disabled={refreshing}>
              ပြန်စမ်းမည်
            </SecondaryButton>
          </div>
        </Banner>
      )}
      {loadError && hasLoadedOnce && (
        <Banner tone="red">
          <div className="flex flex-wrap items-center justify-between gap-2">
            <div className="flex items-start gap-2">
              <AlertTriangle
                className="mt-1 h-4 w-4 shrink-0"
                strokeWidth={ICON_STROKE}
                aria-hidden="true"
              />
              <span>{loadError}</span>
            </div>
            <SecondaryButton size="sm" onClick={() => void load(true)} disabled={refreshing}>
              ပြန်စမ်းမည်
            </SecondaryButton>
          </div>
        </Banner>
      )}

      {/* Create account card */}
      <Card>
        <form onSubmit={onCreate} className="space-y-3">
          <div className="flex items-center gap-2">
            <span className="flex h-8 w-8 shrink-0 items-center justify-center rounded-xl bg-sky-500/12 text-sky-700 dark:bg-sky-400/15 dark:text-sky-300">
              <UserPlus className="h-4 w-4" strokeWidth={ICON_STROKE} aria-hidden="true" />
            </span>
            <CardTitle>အကောင့်အသစ် ဆောက်ရန်</CardTitle>
          </div>

          <div className="grid grid-cols-1 gap-2.5 sm:grid-cols-2">
            <Field label="အသုံးပြုသူအမည်">
              <input
                value={username}
                onChange={(e) =>
                  setUsername(e.target.value.toLowerCase().replace(/[^a-z0-9_.-]/g, ''))
                }
                required
                autoComplete="off"
                placeholder="အသုံးပြုသူအမည် (a-z, 0-9)"
                className={inputCls}
              />
            </Field>
            <Field label="PIN ဂဏန်း">
              <div className="relative">
                <input
                  type={showCreatePin ? 'text' : 'password'}
                  value={pin}
                  onChange={(e) => setPin(e.target.value.replace(/\D/g, '').slice(0, 12))}
                  required
                  inputMode="numeric"
                  autoComplete="new-password"
                  placeholder={
                    role === 'co_owner' || role === 'manager'
                      ? 'PIN ဂဏန်း (၆–၁၂ လုံး)'
                      : 'PIN ဂဏန်း (၄–၁၂ လုံး)'
                  }
                  className={`${inputCls} pr-12`}
                />
                <button
                  type="button"
                  onClick={() => setShowCreatePin((v) => !v)}
                  aria-label={showCreatePin ? 'PIN ဖုံးရန်' : 'PIN ပြရန်'}
                  className="absolute right-1 top-1/2 flex h-11 w-11 -translate-y-1/2 items-center justify-center rounded-xl text-slate-500 transition hover:bg-slate-200/60 hover:text-slate-800 dark:text-sky-200/75 dark:hover:bg-slate-700/60 dark:hover:text-sky-50"
                >
                  {showCreatePin ? (
                    <EyeOff className="h-4 w-4" strokeWidth={ICON_STROKE} aria-hidden="true" />
                  ) : (
                    <Eye className="h-4 w-4" strokeWidth={ICON_STROKE} aria-hidden="true" />
                  )}
                </button>
              </div>
            </Field>
          </div>
          <p className="text-xs text-slate-500 dark:text-sky-200/75">
            ဝန်ထမ်း/ကိုယ်စားလှယ် ၄–၁၂ လုံး၊ တွဲဖက်ပိုင်ရှင်/မန်နေဂျာ ၆–၁၂ လုံး
          </p>

          <Field label="အမည်">
            <input
              value={displayName}
              onChange={(e) => setDisplayName(e.target.value)}
              placeholder="မြန်မာလို ရိုက်နိုင်ပါတယ်"
              className={inputCls}
            />
          </Field>

          <div className="grid grid-cols-1 gap-2.5 sm:grid-cols-2">
            <Field label="အခန်းကဏ္ဍ">
              <select
                value={role}
                onChange={(e) => {
                  const nextRole = e.target.value as Role
                  setRole(nextRole)
                  if (nextRole !== 'agent') setAgentId('')
                }}
                className={inputCls}
              >
                {CREATABLE_ROLES.map((r) => (
                  <option key={r} value={r}>
                    {ROLE_LABELS[r]}
                  </option>
                ))}
              </select>
            </Field>

            {role === 'agent' && (
              <Field label="ကိုယ်စားလှယ်">
                <select
                  value={agentId}
                  onChange={(e) => setAgentId(e.target.value)}
                  required
                  className={inputCls}
                >
                  <option value="">ကိုယ်စားလှယ် ရွေးပါ</option>
                  {selectableAgents.map((a) => (
                    <option key={a.id} value={a.id}>
                      {a.name}
                      {a.code ? ` (${a.code})` : ''}
                    </option>
                  ))}
                </select>
              </Field>
            )}
          </div>

          {role === 'agent' && !loading && selectableAgents.length === 0 && (
            <p className="text-xs font-medium text-amber-800 dark:text-amber-300">
              ချိတ်ဆက်ရန် လွတ်နေသော ကိုယ်စားလှယ် မရှိသေးပါ
            </p>
          )}

          <PrimaryButton
            type="submit"
            disabled={busy || (role === 'agent' && selectableAgents.length === 0)}
            className="w-full"
          >
            {busy ? 'ဆောက်နေပါတယ်…' : 'ဆောက်ရန်'}
          </PrimaryButton>
        </form>
      </Card>

      {loading ? (
        <LoadingState />
      ) : loadError && !hasLoadedOnce ? (
        <Card className="border-red-300/85 bg-red-50/80 dark:border-red-500/40 dark:bg-red-950/40">
          <div className="flex flex-col items-start gap-3 sm:flex-row sm:items-center sm:justify-between">
            <div className="flex items-start gap-2.5 text-sm text-red-900 dark:text-red-100">
              <AlertTriangle
                className="mt-1 h-5 w-5 shrink-0 text-red-600 dark:text-red-400"
                strokeWidth={ICON_STROKE}
                aria-hidden="true"
              />
              <div className="space-y-1">
                <p className="font-semibold">အသုံးပြုသူ စာရင်း ဖတ်လို့မရပါ</p>
                <p className="text-xs text-red-800/90 dark:text-red-200/90">{loadError}</p>
              </div>
            </div>
            <SecondaryButton size="sm" onClick={() => void load(false)}>
              ပြန်စမ်းမည်
            </SecondaryButton>
          </div>
        </Card>
      ) : rows.length === 0 ? (
        <Card>
          <EmptyState text="မရှိသေးပါ" />
        </Card>
      ) : (
        <div className="space-y-3 lg:space-y-4">
          {/* N7: Account search bar */}
          <Card>
            <div className="space-y-2.5">
              <div className="flex items-center justify-between gap-2 text-xs font-medium text-slate-600 dark:text-sky-200/75">
                <span className="inline-flex items-center gap-1.5">
                  <Users className="h-4 w-4 shrink-0 text-sky-600 dark:text-sky-400" strokeWidth={ICON_STROKE} aria-hidden="true" />
                  <span>စုစုပေါင်း အကောင့်</span>
                </span>
                <span className="font-bold tabular-nums text-slate-900 dark:text-sky-50">
                  {fmtNum(rows.length)} <span>ယောက်</span>
                </span>
              </div>
              <div className="relative">
                <Search
                  className="pointer-events-none absolute left-3.5 top-1/2 h-4 w-4 -translate-y-1/2 text-slate-400 dark:text-sky-300/60"
                  strokeWidth={ICON_STROKE}
                  aria-hidden="true"
                />
                <input
                  type="search"
                  value={searchQuery}
                  onChange={(e) => setSearchQuery(e.target.value)}
                  placeholder="အမည် သို့မဟုတ် username ဖြင့် ရှာရန်…"
                  aria-label="အသုံးပြုသူ ရှာရန်"
                  className={`${inputCls} min-h-[44px] pl-10 pr-12`}
                />
                {searchQuery && (
                  <button
                    type="button"
                    onClick={() => setSearchQuery('')}
                    aria-label="ရှာဖွေမှု ရှင်းရန်"
                    className="absolute right-1 top-1/2 flex h-11 w-11 -translate-y-1/2 items-center justify-center rounded-xl text-slate-500 transition hover:bg-slate-200/60 hover:text-slate-800 dark:text-sky-200/75 dark:hover:bg-slate-700/60 dark:hover:text-sky-50"
                  >
                    <X className="h-4 w-4" strokeWidth={ICON_STROKE} aria-hidden="true" />
                  </button>
                )}
              </div>
            </div>
          </Card>

          {accountSections.length === 0 ? (
            <Card>
              <div className="flex flex-col items-center gap-3 py-4 text-center">
                <p className="text-sm text-slate-600 dark:text-sky-200/75">
                  ရှာဖွေမှုနှင့် ကိုက်ညီသော အသုံးပြုသူ မတွေ့ပါ
                </p>
                <SecondaryButton size="sm" onClick={() => setSearchQuery('')}>
                  ရှာဖွေမှု ရှင်းရန်
                </SecondaryButton>
              </div>
            </Card>
          ) : (
            accountSections.map((s) => {
              const open = isSearching || openSection === s.key
              return (
                <section key={s.key}>
                  <button
                    type="button"
                    onClick={() => setOpenSection(openSection === s.key ? null : s.key)}
                    aria-expanded={open}
                    className="glass-surface flex min-h-[48px] w-full items-center justify-between gap-2 rounded-2xl px-4 py-3 text-left transition hover:bg-white/85 dark:hover:bg-slate-800/75"
                  >
                    <span className="text-base font-bold text-slate-900 dark:text-sky-50">
                      <span>{s.label}</span> ·{' '}
                      <span className="tabular-nums">{fmtNum(s.members.length)}</span>{' '}
                      <span>ယောက်</span>
                    </span>
                    <ChevronDown
                      className={`h-5 w-5 shrink-0 text-slate-500 transition-transform dark:text-sky-300/75 ${open ? 'rotate-180' : ''}`}
                      strokeWidth={ICON_STROKE}
                      aria-hidden="true"
                    />
                  </button>
                  <div
                    className={`grid transition-[grid-template-rows] duration-300 ease-out motion-reduce:transition-none ${open ? '[grid-template-rows:1fr]' : '[grid-template-rows:0fr]'}`}
                  >
                    <div className="min-h-0 overflow-hidden">
                      <ul className="glass-surface mt-2 divide-y divide-slate-200/75 overflow-hidden rounded-2xl dark:divide-sky-300/15">
                        {s.members.map((p) => renderAccountRow(p))}
                      </ul>
                    </div>
                  </div>
                </section>
              )
            })
          )}
        </div>
      )}

      {/* Login history — primary owner only, read-only */}
      {!loading && hasLoadedOnce && isPrimaryOwner && (
        <Card className="space-y-2">
          {loginLogs.length === 0 ? (
            <>
              <div className="flex items-center gap-2">
                <History className="h-4 w-4 shrink-0 text-sky-600 dark:text-sky-400" strokeWidth={ICON_STROKE} aria-hidden="true" />
                <CardTitle>Login မှတ်တမ်း</CardTitle>
              </div>
              <p className="text-sm text-slate-500 dark:text-sky-200/75">မရှိသေးပါ</p>
            </>
          ) : (
            <>
              <button
                type="button"
                onClick={() => setLogsOpen((o) => !o)}
                aria-expanded={logsOpen}
                className="flex min-h-[44px] w-full items-center justify-between gap-2 text-left"
              >
                <span className="flex flex-wrap items-center gap-x-1.5 gap-y-1 text-base font-bold text-slate-900 dark:text-sky-50">
                  <History className="h-4 w-4 shrink-0 text-sky-600 dark:text-sky-400" strokeWidth={ICON_STROKE} aria-hidden="true" />
                  <span>Login မှတ်တမ်း</span>
                  <span className="text-xs font-medium text-slate-500 dark:text-sky-200/75">
                    · <span>ဒီနေ့</span> <span className="tabular-nums">{fmtNum(logsTodayCount)}</span>{' '}
                    <span>ခု</span>
                    {logsTodayFailCount > 0 && (
                      <>
                        {' '}
                        · <span>မအောင်မြင်</span>{' '}
                        <span className="tabular-nums text-red-600 dark:text-red-300">
                          {fmtNum(logsTodayFailCount)}
                        </span>{' '}
                        <span>ခု</span>
                      </>
                    )}
                  </span>
                </span>
                <ChevronDown
                  className={`h-5 w-5 shrink-0 text-slate-500 transition-transform dark:text-sky-300/75 ${logsOpen ? 'rotate-180' : ''}`}
                  strokeWidth={ICON_STROKE}
                  aria-hidden="true"
                />
              </button>
              <div
                className={`grid transition-[grid-template-rows] duration-300 ease-out motion-reduce:transition-none ${logsOpen ? '[grid-template-rows:1fr]' : '[grid-template-rows:0fr]'}`}
              >
                <div className="min-h-0 overflow-hidden">
                  <div className="flex flex-wrap gap-2 pt-2">
                    {(
                      [
                        { k: 'all', label: 'အားလုံး' },
                        { k: 'ok', label: 'အောင်မြင်' },
                        { k: 'fail', label: 'မအောင်မြင်' },
                      ] as const
                    ).map((c) => (
                      <button
                        key={c.k}
                        type="button"
                        onClick={() => {
                          setLogFilter(c.k)
                          setLogShown(20)
                        }}
                        aria-pressed={logFilter === c.k}
                        className={`inline-flex min-h-[44px] items-center rounded-full border px-4 text-xs font-semibold transition ${
                          logFilter === c.k
                            ? 'brand-gradient border-transparent text-white shadow-sm'
                            : 'border-slate-200/90 bg-white/75 text-slate-700 hover:bg-white dark:border-sky-300/20 dark:bg-slate-900/50 dark:text-sky-100'
                        }`}
                      >
                        {c.label}
                      </button>
                    ))}
                  </div>
                  {filteredLogs.length === 0 ? (
                    <p className="pt-2 text-sm text-slate-500 dark:text-sky-200/75">မရှိသေးပါ</p>
                  ) : (
                    logGroups.map((g) => (
                      <div key={g.key} className="mt-2">
                        <div className="pt-1 text-xs font-semibold text-slate-500 dark:text-sky-200/75">
                          {dayLabel(g.key)}
                        </div>
                        <ul className="divide-y divide-slate-200/75 dark:divide-sky-300/15">
                          {g.rows.map((r) => (
                            <li key={r.id} className="flex items-center gap-2.5 py-2.5 text-sm">
                              <span className="shrink-0 text-xs tabular-nums text-slate-500 dark:text-sky-200/75">
                                {fmtTime12(r.created_at)}
                              </span>
                              <span className="min-w-0 flex-1">
                                <span className="block truncate font-medium text-slate-900 dark:text-sky-50">
                                  {r.username}
                                </span>
                                {r.user_agent && (
                                  <span className="block truncate text-xs text-slate-500 dark:text-sky-200/70">
                                    {r.user_agent.length > 40
                                      ? `${r.user_agent.slice(0, 40)}…`
                                      : r.user_agent}
                                  </span>
                                )}
                              </span>
                              <span
                                className={`shrink-0 rounded-full px-2.5 py-0.5 text-xs font-medium ${
                                  r.success
                                    ? 'bg-emerald-100 text-emerald-800 dark:bg-emerald-950/60 dark:text-emerald-200'
                                    : 'bg-red-100 text-red-700 dark:bg-red-950/60 dark:text-red-300'
                                }`}
                              >
                                {r.success ? 'အောင်မြင်' : 'မအောင်မြင်'}
                              </span>
                            </li>
                          ))}
                        </ul>
                      </div>
                    ))
                  )}
                  {filteredLogs.length > logShown && (
                    <div className="pt-3 text-center">
                      <SecondaryButton size="sm" onClick={() => setLogShown((n) => n + 20)}>
                        ထပ်ပြမည်
                      </SecondaryButton>
                    </div>
                  )}
                </div>
              </div>
            </>
          )}
        </Card>
      )}
    </div>
  )
}

/** Inline editor for a user's display name (profiles.display_name; empty clears to null). */
function DisplayNameEditor({
  profile,
  onMsg,
  onOk,
  onChanged,
}: {
  profile: Profile
  onMsg: (m: string | null) => void
  onOk: (m: string) => void
  onChanged: () => Promise<void>
}) {
  const [editing, setEditing] = useState(false)
  const [value, setValue] = useState('')
  const [localErr, setLocalErr] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)

  function start() {
    setValue(profile.display_name ?? '')
    setLocalErr(null)
    setEditing(true)
  }

  async function save() {
    setBusy(true)
    setLocalErr(null)
    onMsg(null)
    const trimmed = value.trim()
    const { error } = await supabase
      .from('profiles')
      .update({ display_name: trimmed ? trimmed : null })
      .eq('id', profile.id)
    setBusy(false)
    if (error) {
      const m = friendlyError(error)
      setLocalErr(m)
      onMsg(m)
      return
    }
    setEditing(false)
    onOk('အမည် ပြင်ဆင်ပြီးပါပြီ')
    await onChanged()
  }

  if (!editing) {
    return (
      <button
        type="button"
        onClick={start}
        className="inline-flex min-h-[44px] items-center gap-1.5 rounded-xl border border-slate-200/80 bg-white/70 px-3 py-2 text-xs font-medium text-sky-700 transition hover:bg-white dark:border-sky-300/20 dark:bg-slate-900/50 dark:text-sky-300 dark:hover:bg-slate-800/75"
      >
        <Pencil className="h-3.5 w-3.5 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
        <span>အမည် ပြင်ရန်</span>
      </button>
    )
  }

  return (
    <div className="w-full space-y-2 rounded-2xl border border-slate-200/80 bg-white/65 p-3 dark:border-sky-300/18 dark:bg-slate-900/55">
      <Field label="အမည်">
        <input
          value={value}
          onChange={(e) => setValue(e.target.value)}
          placeholder="မြန်မာလို ရိုက်နိုင်ပါတယ်"
          className={inputCls}
          autoFocus
        />
      </Field>
      {localErr && <p className="text-xs font-medium text-red-600 dark:text-red-300">{localErr}</p>}
      <div className="flex flex-wrap gap-2">
        <PrimaryButton size="sm" onClick={() => void save()} disabled={busy} className="flex-1">
          သိမ်းရန်
        </PrimaryButton>
        <SecondaryButton
          size="sm"
          onClick={() => {
            setEditing(false)
            setLocalErr(null)
          }}
          disabled={busy}
          className="flex-1"
        >
          မလုပ်တော့ပါ
        </SecondaryButton>
      </div>
    </div>
  )
}

/**
 * Owner PIN reset (admin_reset_pin). The database allows only an active
 * primary owner, including when the target is that owner's own row.
 * A reset also clears the account's login lockout. The PIN is not written
 * to the audit log.
 */
function PinResetEditor({
  profile,
  isSelf,
  onMsg,
  onOk,
}: {
  profile: Profile
  isSelf: boolean
  onMsg: (m: string | null) => void
  onOk: (m: string) => void
}) {
  const navigate = useNavigate()
  const [open, setOpen] = useState(false)
  const [currentPin, setCurrentPin] = useState('')
  const [value, setValue] = useState('')
  const [confirmPin, setConfirmPin] = useState('')
  const [showPin, setShowPin] = useState(false)
  const [localErr, setLocalErr] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)

  function resetFields() {
    setCurrentPin('')
    setValue('')
    setConfirmPin('')
    setShowPin(false)
    setLocalErr(null)
  }

  async function save() {
    setLocalErr(null)
    onMsg(null)
    if (isSelf) {
      const check = validateOwnerOwnPinReset({
        currentPin,
        newPin: value,
        confirmPin,
      })
      if (!check.ok) {
        setLocalErr(check.error)
        onMsg(check.error)
        return
      }
    } else {
      const check = validateOtherUserPinReset(profile.role, value)
      if (!check.ok) {
        setLocalErr(check.error)
        onMsg(check.error)
        return
      }
    }
    setBusy(true)
    const { error } = await supabase.rpc('admin_reset_pin', {
      p_user_id: profile.id,
      p_new_pin: value,
      ...(isSelf ? { p_current_pin: currentPin } : {}),
    })
    setBusy(false)
    if (error) {
      if (isSelf && error.message.includes('current_pin_incorrect')) {
        void supabase.rpc('log_failed_login', {
          p_username: profile.username,
          p_user_agent: 'own_pin_reset',
        })
      }
      const m = friendlyError(error)
      setLocalErr(m)
      onMsg(m)
      return
    }
    setOpen(false)
    resetFields()
    if (isSelf) {
      await supabase.auth.signOut()
      navigate('/login', { replace: true })
      return
    }
    onOk('PIN အသစ် သတ်မှတ်ပြီးပါပြီ (lockout ပါ ပယ်ဖျက်ပြီးပါပြီ)')
  }

  if (!open) {
    return (
      <button
        type="button"
        onClick={() => {
          setLocalErr(null)
          setOpen(true)
        }}
        className="inline-flex min-h-[44px] items-center gap-1.5 rounded-xl border border-slate-200/80 bg-white/70 px-3 py-2 text-xs font-medium text-sky-700 transition hover:bg-white dark:border-sky-300/20 dark:bg-slate-900/50 dark:text-sky-300 dark:hover:bg-slate-800/75"
      >
        <KeyRound className="h-3.5 w-3.5 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
        <span>PIN အသစ် သတ်မှတ်ရန်</span>
      </button>
    )
  }

  if (isSelf) {
    return (
      <div className="w-full space-y-2.5 rounded-2xl border border-slate-200/80 bg-white/65 p-3.5 dark:border-sky-300/18 dark:bg-slate-900/55">
        <Field label="လက်ရှိ PIN">
          <input
            type="password"
            value={currentPin}
            onChange={(e) => setCurrentPin(e.target.value.replace(/\D/g, '').slice(0, 12))}
            inputMode="numeric"
            autoComplete="current-password"
            placeholder="လက်ရှိ PIN ဂဏန်း"
            className={inputCls}
            autoFocus
          />
        </Field>
        <Field label="PIN အသစ် (၈–၁၂ လုံး)">
          <input
            type="password"
            value={value}
            onChange={(e) => setValue(e.target.value.replace(/\D/g, '').slice(0, 12))}
            inputMode="numeric"
            autoComplete="new-password"
            placeholder="PIN အသစ် (ဂဏန်း ၈–၁၂ လုံး)"
            className={inputCls}
          />
        </Field>
        <Field label="PIN အသစ် ထပ်ရိုက်ပါ">
          <input
            type="password"
            value={confirmPin}
            onChange={(e) => setConfirmPin(e.target.value.replace(/\D/g, '').slice(0, 12))}
            inputMode="numeric"
            autoComplete="new-password"
            placeholder="PIN အသစ် ထပ်ရိုက်ပါ"
            className={inputCls}
          />
        </Field>
        <p className="text-xs text-slate-500 dark:text-sky-200/75">
          ကိုယ်တိုင် PIN ပြောင်းပြီးပါက စက်အားလုံးမှ ထွက်သွားမည်ဖြစ်ပြီး PIN အသစ်ဖြင့် ပြန်ဝင်ရပါမည်။
        </p>
        {localErr && <p className="text-xs font-medium text-red-600 dark:text-red-300">{localErr}</p>}
        <div className="flex flex-wrap gap-2">
          <PrimaryButton size="sm" onClick={() => void save()} disabled={busy} className="flex-1">
            သတ်မှတ်ရန်
          </PrimaryButton>
          <SecondaryButton
            size="sm"
            onClick={() => {
              setOpen(false)
              resetFields()
            }}
            disabled={busy}
            className="flex-1"
          >
            မလုပ်တော့ပါ
          </SecondaryButton>
        </div>
      </div>
    )
  }

  return (
    <div className="w-full space-y-2 rounded-2xl border border-slate-200/80 bg-white/65 p-3.5 dark:border-sky-300/18 dark:bg-slate-900/55">
      <Field label="PIN အသစ်">
        <div className="relative">
          <input
            type={showPin ? 'text' : 'password'}
            value={value}
            onChange={(e) => setValue(e.target.value.replace(/\D/g, '').slice(0, 12))}
            inputMode="numeric"
            autoComplete="new-password"
            placeholder="PIN ဂဏန်း"
            className={`${inputCls} pr-12`}
            autoFocus
          />
          <button
            type="button"
            onClick={() => setShowPin((v) => !v)}
            aria-label={showPin ? 'PIN ဖုံးရန်' : 'PIN ပြရန်'}
            className="absolute right-1 top-1/2 flex h-11 w-11 -translate-y-1/2 items-center justify-center rounded-xl text-slate-500 transition hover:bg-slate-200/60 hover:text-slate-800 dark:text-sky-200/75 dark:hover:bg-slate-700/60 dark:hover:text-sky-50"
          >
            {showPin ? (
              <EyeOff className="h-4 w-4" strokeWidth={ICON_STROKE} aria-hidden="true" />
            ) : (
              <Eye className="h-4 w-4" strokeWidth={ICON_STROKE} aria-hidden="true" />
            )}
          </button>
        </div>
      </Field>
      <p className="text-xs text-slate-500 dark:text-sky-200/75">
        ဝန်ထမ်း/ကိုယ်စားလှယ် ၄ လုံး+, တွဲဖက်ပိုင်ရှင်/မန်နေဂျာ ၆ လုံး+, ပိုင်ရှင် ၈ လုံး+
      </p>
      {localErr && <p className="text-xs font-medium text-red-600 dark:text-red-300">{localErr}</p>}
      <div className="flex flex-wrap gap-2">
        <PrimaryButton size="sm" onClick={() => void save()} disabled={busy} className="flex-1">
          သတ်မှတ်ရန်
        </PrimaryButton>
        <SecondaryButton
          size="sm"
          onClick={() => {
            setOpen(false)
            resetFields()
          }}
          disabled={busy}
          className="flex-1"
        >
          မလုပ်တော့ပါ
        </SecondaryButton>
      </div>
    </div>
  )
}
