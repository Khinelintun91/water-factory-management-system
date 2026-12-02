import { useCallback, useEffect, useState, type FormEvent } from 'react'
import { useNavigate } from 'react-router-dom'
import { supabase } from '../lib/supabase'
import { friendlyError } from '../lib/friendlyError'
import { useAuth } from '../context/AuthContext'
import { validateOwnerOwnPinReset } from '../lib/pack2Guards'
import {
  formatMMK,
  personName,
  ROLE_LABELS,
  type Agent,
  type Profile,
  type Role,
} from '../lib/types'
import { fmtTime12, todayYangon } from '../lib/types'
import {
  Card,
  CardTitle,
  Field,
  LoadingState,
  PageHeader,
  PrimaryButton,
  SecondaryButton,
  cardCls,
  inputCls,
} from '../components/ui'

/**
 * Map an admin RPC error code (raised by admin_create_user / admin_reset_pin,
 * surfaced inside error.message) to a Burmese message. Null = unmapped code.
 */
function rpcCodeMessage(message: string): string | null {
  if (message.includes('username_taken')) return 'ဒီ username ဖြင့် အကောင့် ရှိပြီးသားပါ'
  if (message.includes('invalid_username'))
    return 'username သည် အင်္ဂလိပ် အသေး စာလုံး, ဂဏန်း, _ . - သာ ဖြစ်ရပါမယ် (၃–၃၂ လုံး)'
  if (message.includes('pin_must_be_4_to_12_digits')) return 'PIN သည် ဂဏန်း ၄–၁၂ လုံး ဖြစ်ရပါမယ်'
  if (message.includes('pin_must_be_6_to_12_digits'))
    return 'တွဲဖက်ပိုင်ရှင်/မန်နေဂျာ PIN သည် ဂဏန်း ၆–၁၂ လုံး ဖြစ်ရပါမယ်'
  if (message.includes('pin_must_be_8_to_12_digits'))
    return 'ပိုင်ရှင် PIN သည် ဂဏန်း ၈–၁၂ လုံး ဖြစ်ရပါမယ်'
  if (message.includes('current_pin_required')) return 'လက်ရှိ PIN ထည့်ပါ'
  if (message.includes('current_pin_incorrect')) return 'လက်ရှိ PIN မှားယွင်းနေပါသည်'
  if (message.includes('agent_id_required')) return 'ကိုယ်စားလှယ် အကောင့်အတွက် agent ရွေးပါ'
  if (message.includes('single_owner_only')) return 'ပိုင်ရှင် အကောင့် တစ်ခုသာ ခွင့်ပြုထားပါသည်'
  return null
}

/** One row of the owner-only login history (login_logs, read-only). */
type LoginLogRow = {
  id: string
  username: string
  success: boolean
  user_agent: string | null
  created_at: string
}

/** Display order for the account-list role groups (by primary role). */
const ROLE_GROUP_ORDER: Role[] = ['owner', 'co_owner', 'manager', 'staff', 'agent']

/** Roles allowed when creating a new account (sole primary owner enforced in 0058). */
const CREATABLE_ROLES: Role[] = ['co_owner', 'manager', 'staff', 'agent']

export default function UsersPage() {
  const { profile: me, isPrimaryOwner } = useAuth()
  const [rows, setRows] = useState<Profile[]>([])
  const [loginLogs, setLoginLogs] = useState<LoginLogRow[]>([])
  const [logsOpen, setLogsOpen] = useState(false)
  // Account-list accordion: key of the one expanded role group, or null
  // when all groups are collapsed (the page-load default).
  const [openSection, setOpenSection] = useState<string | null>(null)
  const [logFilter, setLogFilter] = useState<'all' | 'ok' | 'fail'>('all')
  const [logShown, setLogShown] = useState(20)
  const [agents, setAgents] = useState<Agent[]>([])
  const [salaries, setSalaries] = useState<Record<string, number>>({})
  const [loading, setLoading] = useState(true)
  const [msg, setMsg] = useState<string | null>(null)
  const [okMsg, setOkMsg] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)

  const [username, setUsername] = useState('')
  const [displayName, setDisplayName] = useState('')
  const [pin, setPin] = useState('')
  const [role, setRole] = useState<Role>('staff')
  const [agentId, setAgentId] = useState('')

  const load = useCallback(async () => {
    setLoading(true)
    const [{ data: p }, { data: a }, { data: ss }, { data: ll }] =
      await Promise.all([
        supabase
          .from('profiles')
          .select('id, username, display_name, role, agent_id, active')
          .order('created_at', { ascending: true }),
        supabase.from('agents').select('*').order('created_at', { ascending: true }),
        supabase.from('salary_settings').select('user_id, monthly_salary'),
        supabase
          .from('login_logs')
          .select('id, username, success, user_agent, created_at')
          .order('created_at', { ascending: false })
          .limit(500),
      ])
    setRows((p ?? []) as Profile[])
    setLoginLogs((ll ?? []) as LoginLogRow[])
    setAgents((a ?? []) as Agent[])
    const salMap: Record<string, number> = {}
    for (const s of (ss ?? []) as { user_id: string; monthly_salary: number }[]) {
      salMap[s.user_id] = s.monthly_salary
    }
    setSalaries(salMap)
    setLoading(false)
  }, [])

  useEffect(() => {
    load()
  }, [load])

  function showMsg(m: string | null) {
    setMsg(m)
    if (m) setOkMsg(null)
  }

  function showOk(m: string) {
    setOkMsg(m)
    setMsg(null)
  }

  async function toggleActive(p: Profile) {
    setMsg(null)
    if (p.role === 'owner' && p.active) {
      setMsg('Owner အကောင့်ကို ပိတ်၍ မရပါ')
      return
    }
    if (p.active && !confirm(`${p.username} အကောင့်ကို ပိတ်မှာ သေချာပါသလား?`)) return
    const { error } = await supabase.from('profiles').update({ active: !p.active }).eq('id', p.id)
    if (error) setMsg(friendlyError(error))
    await load()
  }

  async function onCreate(e: FormEvent) {
    e.preventDefault()
    setMsg(null)
    setOkMsg(null)
    if (role === 'agent' && !agentId) {
      setMsg('ကိုယ်စားလှယ် အကောင့်အတွက် agent ရွေးပါ')
      return
    }
    setBusy(true)
    const { error } = await supabase.rpc('admin_create_user', {
      p_username: username.trim(),
      p_pin: pin,
      p_role: role,
      p_agent_id: role === 'agent' ? agentId : null,
      p_display_name: displayName.trim() ? displayName.trim() : null,
    })
    setBusy(false)
    if (error) {
      setMsg(rpcCodeMessage(error.message) ?? `အကောင့် ဆောက်၍ မရပါ: ${friendlyError(error)}`)
      return
    }
    setUsername('')
    setDisplayName('')
    setPin('')
    await load()
  }

  // Login-history views: Yangon day keys for grouping, the collapsed
  // card's summary counts, and the filtered, paged, day-grouped rows.
  const ymdOf = (ts: string) =>
    new Date(ts).toLocaleDateString('en-CA', { timeZone: 'Asia/Yangon' })
  const todayKey = todayYangon()
  const yesterdayKey = new Date(Date.parse(`${todayKey}T00:00:00Z`) - 86_400_000)
    .toISOString()
    .slice(0, 10)
  const dayLabel = (key: string) =>
    key === todayKey
      ? 'ဒီနေ့'
      : key === yesterdayKey
        ? 'မနေ့က'
        : `${Number(key.slice(8, 10))}/${Number(key.slice(5, 7))}/${key.slice(0, 4)}`
  const logsTodayCount = loginLogs.filter((r) => ymdOf(r.created_at) === todayKey).length
  const logsTodayFailCount = loginLogs.filter(
    (r) => !r.success && ymdOf(r.created_at) === todayKey,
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

  // Display-only grouping for the account list: active accounts are grouped
  // by primary role in a fixed order and name-sorted inside each group;
  // deactivated accounts (profiles.active = false, set by the ပိတ် button)
  // are pulled out of their role groups into one section at the bottom.
  // Each section is a collapsible accordion group (owner request — the
  // always-expanded list was too long): all groups start collapsed and at
  // most one is open at a time, tracked by openSection.
  const byDisplayName = (a: Profile, b: Profile) =>
    personName(a).localeCompare(personName(b), 'my')
  const deactivatedRows = rows.filter((p) => !p.active).sort(byDisplayName)
  const accountSections: { key: string; label: string; members: Profile[] }[] = [
    ...ROLE_GROUP_ORDER.map((r) => ({
      key: r as string,
      label: ROLE_LABELS[r],
      members: rows.filter((p) => p.active && p.role === r).sort(byDisplayName),
    })).filter((s) => s.members.length > 0),
    ...(deactivatedRows.length > 0
      ? [{ key: 'deactivated', label: 'ပိတ်ထားသော အကောင့်များ', members: deactivatedRows }]
      : []),
  ]

  function renderAccountRow(p: Profile) {
    return (
      <li key={p.id} className="p-3.5">
        <div className="flex items-center justify-between gap-2">
          <div>
            <div className="font-medium">
              {personName(p)}
              {!p.active && <span className="ml-2 text-xs text-red-500">ပိတ်ထားသည်</span>}
            </div>
            {p.display_name?.trim() && (
              <div className="text-xs text-stone-500 dark:text-neutral-400">{p.username}</div>
            )}
            <div className="text-sm text-stone-500 dark:text-neutral-400">
              {ROLE_LABELS[p.role]}
            </div>
            <div className="text-sm text-stone-500 dark:text-neutral-400">
              လစာ: {salaries[p.id] != null ? formatMMK(salaries[p.id]) : '—'}
            </div>
          </div>
          <SecondaryButton size="sm" onClick={() => toggleActive(p)} className="shrink-0">
            {p.active ? 'ပိတ်' : 'ဖွင့်'}
          </SecondaryButton>
        </div>
        <DisplayNameEditor profile={p} onMsg={showMsg} onChanged={load} />
        <PinResetEditor profile={p} isSelf={p.id === me?.id} onMsg={showMsg} onOk={showOk} />
      </li>
    )
  }

  return (
    <div className="space-y-4 lg:space-y-6">
      <PageHeader
        title="အသုံးပြုသူများ"
        subtitle="အကောင့်အသစ် ဆောက်ရန်နှင့် အခန်းကဏ္ဍများ စီမံရန်"
      />

      {okMsg && <p className="text-sm font-medium text-brand-700 dark:text-brand-400">{okMsg}</p>}

      <Card>
        <form onSubmit={onCreate} className="space-y-3">
          <CardTitle>အကောင့်အသစ် ဆောက်ရန်</CardTitle>
          <div className="grid grid-cols-1 gap-2.5 sm:grid-cols-2">
            <input
              value={username}
              onChange={(e) => setUsername(e.target.value.toLowerCase().replace(/[^a-z0-9_.-]/g, ''))}
              required
              placeholder="အသုံးပြုသူအမည် (a-z, 0-9)"
              className={inputCls}
            />
            <input
              value={pin}
              onChange={(e) => setPin(e.target.value.replace(/\D/g, '').slice(0, 12))}
              required
              inputMode="numeric"
              placeholder="PIN ဂဏန်း (ဝန်ထမ်း/ကိုယ်စားလှယ် ၄ လုံး+, ပိုင်ရှင်/မန်နေဂျာ ၆ လုံး+)"
              className={inputCls}
            />
          </div>
          <Field label="အမည်">
            <input
              value={displayName}
              onChange={(e) => setDisplayName(e.target.value)}
              placeholder="မြန်မာလို ရိုက်နိုင်ပါတယ်"
              className={inputCls}
            />
          </Field>
          <div className="grid grid-cols-1 gap-2.5 sm:grid-cols-2">
            <select
              value={role}
              onChange={(e) => setRole(e.target.value as Role)}
              className={inputCls}
            >
              {CREATABLE_ROLES.map((r) => (
                <option key={r} value={r}>
                  {ROLE_LABELS[r]}
                </option>
              ))}
            </select>
            {role === 'agent' && (
              <select
                value={agentId}
                onChange={(e) => setAgentId(e.target.value)}
                required
                className={inputCls}
              >
                <option value="">agent ရွေးပါ</option>
                {agents.filter((a) => !a.archived_at).map((a) => (
                  <option key={a.id} value={a.id}>
                    {a.name}
                  </option>
                ))}
              </select>
            )}
          </div>
          {msg && <p className="text-sm text-red-600">{msg}</p>}
          <PrimaryButton type="submit" disabled={busy} className="w-full">
            {busy ? 'ဆောက်နေပါတယ်…' : 'ဆောက်ရန်'}
          </PrimaryButton>
        </form>
      </Card>

      {loading ? (
        <LoadingState />
      ) : rows.length === 0 ? (
        <ul className={`${cardCls} divide-y divide-stone-100 overflow-hidden dark:divide-neutral-800/70`}>
          <li className="p-3.5 text-sm text-stone-500 dark:text-neutral-400">မရှိသေးပါ</li>
        </ul>
      ) : (
        <div className="space-y-3 lg:space-y-4">
          {accountSections.map((s) => {
            const open = openSection === s.key
            return (
              <section key={s.key}>
                <button
                  type="button"
                  onClick={() => setOpenSection(open ? null : s.key)}
                  aria-expanded={open}
                  className={`${cardCls} flex w-full items-center justify-between gap-2 px-3.5 py-3 text-left`}
                >
                  <span className="text-base font-bold">
                    {s.label} · {s.members.length} ယောက်
                  </span>
                  <svg
                    viewBox="0 0 24 24"
                    fill="none"
                    stroke="currentColor"
                    strokeWidth="2.2"
                    strokeLinecap="round"
                    strokeLinejoin="round"
                    className={`h-5 w-5 shrink-0 opacity-70 transition-transform ${open ? 'rotate-180' : ''}`}
                    aria-hidden="true"
                  >
                    <path d="m6 9 6 6 6-6" />
                  </svg>
                </button>
                <div
                  className={`grid transition-[grid-template-rows] duration-300 ease-out motion-reduce:transition-none ${open ? '[grid-template-rows:1fr]' : '[grid-template-rows:0fr]'}`}
                >
                  <div className="min-h-0 overflow-hidden">
                    <ul
                      className={`${cardCls} mt-2 divide-y divide-stone-100 overflow-hidden dark:divide-neutral-800/70`}
                    >
                      {s.members.map((p) => renderAccountRow(p))}
                    </ul>
                  </div>
                </div>
              </section>
            )
          })}
        </div>
      )}

      {/* Login history — owner only (this page is already behind the
          owner route guard; the role check keeps the card owner-only
          even if the page is ever reused elsewhere). Read-only. The card
          is collapsed to a one-line summary by default (owner request —
          the flat 100-row list was too long to scan); expanding shows
          day-grouped rows with a success filter and 20-at-a-time paging. */}
      {!loading && isPrimaryOwner && (
        <Card className="space-y-1">
          {loginLogs.length === 0 ? (
            <>
              <CardTitle>Login မှတ်တမ်း</CardTitle>
              <p className="text-sm text-stone-500 dark:text-neutral-400">မရှိသေးပါ</p>
            </>
          ) : (
            <>
              <button
                type="button"
                onClick={() => setLogsOpen((o) => !o)}
                aria-expanded={logsOpen}
                className="flex w-full items-center justify-between gap-2 text-left"
              >
                <span className="text-base font-bold">
                  Login မှတ်တမ်း{' '}
                  <span className="text-sm font-medium text-stone-500 dark:text-neutral-400">
                    · ဒီနေ့ {logsTodayCount} ခု
                    {logsTodayFailCount > 0 && ` · မအောင်မြင် ${logsTodayFailCount} ခု`}
                  </span>
                </span>
                <svg
                  viewBox="0 0 24 24"
                  fill="none"
                  stroke="currentColor"
                  strokeWidth="2.2"
                  strokeLinecap="round"
                  strokeLinejoin="round"
                  className={`h-5 w-5 shrink-0 opacity-70 transition-transform ${logsOpen ? 'rotate-180' : ''}`}
                  aria-hidden="true"
                >
                  <path d="m6 9 6 6 6-6" />
                </svg>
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
                        className={`inline-flex min-h-[36px] items-center rounded-full px-3.5 text-sm font-semibold ${
                          logFilter === c.k
                            ? 'bg-brand-700 text-white'
                            : 'bg-stone-200 text-stone-700 dark:bg-neutral-800 dark:text-neutral-300'
                        }`}
                      >
                        {c.label}
                      </button>
                    ))}
                  </div>
                  {filteredLogs.length === 0 ? (
                    <p className="pt-2 text-sm text-stone-500 dark:text-neutral-400">မရှိသေးပါ</p>
                  ) : (
                    logGroups.map((g) => (
                      <div key={g.key} className="mt-1">
                        <div className="pt-2 text-xs font-semibold text-stone-500 dark:text-neutral-400">
                          {dayLabel(g.key)}
                        </div>
                        <ul className="divide-y divide-stone-100 dark:divide-neutral-800/70">
                          {g.rows.map((r) => (
                            <li key={r.id} className="flex items-center gap-2 py-2 text-sm">
                              <span className="shrink-0 text-xs tabular-nums text-stone-500 dark:text-neutral-400">
                                {fmtTime12(r.created_at)}
                              </span>
                              <span className="min-w-0 flex-1">
                                <span className="block truncate font-medium">{r.username}</span>
                                {r.user_agent && (
                                  <span className="block truncate text-xs text-stone-500 dark:text-neutral-400">
                                    {r.user_agent.length > 40
                                      ? `${r.user_agent.slice(0, 40)}…`
                                      : r.user_agent}
                                  </span>
                                )}
                              </span>
                              <span
                                className={`shrink-0 rounded-full px-2.5 py-0.5 text-xs font-medium ${
                                  r.success
                                    ? 'bg-brand-100 text-brand-800 dark:bg-brand-950 dark:text-brand-200'
                                    : 'bg-red-100 text-red-700 dark:bg-red-950 dark:text-red-300'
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
  onChanged,
}: {
  profile: Profile
  onMsg: (m: string | null) => void
  onChanged: () => Promise<void>
}) {
  const [editing, setEditing] = useState(false)
  const [value, setValue] = useState('')
  const [busy, setBusy] = useState(false)

  function start() {
    setValue(profile.display_name ?? '')
    setEditing(true)
  }

  async function save() {
    setBusy(true)
    onMsg(null)
    const trimmed = value.trim()
    const { error } = await supabase
      .from('profiles')
      .update({ display_name: trimmed ? trimmed : null })
      .eq('id', profile.id)
    setBusy(false)
    if (error) {
      onMsg(friendlyError(error))
      return
    }
    setEditing(false)
    await onChanged()
  }

  if (!editing) {
    return (
      <button
        onClick={start}
        className="mt-1.5 min-h-[32px] text-xs font-medium text-brand-700 underline-offset-2 hover:underline dark:text-brand-400"
      >
        အမည် ပြင်ရန်
      </button>
    )
  }

  return (
    <div className="mt-2 flex items-end gap-2">
      <Field label="အမည်" className="flex-1">
        <input
          value={value}
          onChange={(e) => setValue(e.target.value)}
          placeholder="မြန်မာလို ရိုက်နိုင်ပါတယ်"
          className={inputCls}
          autoFocus
        />
      </Field>
      <PrimaryButton size="sm" onClick={save} disabled={busy} className="shrink-0">
        သိမ်းရန်
      </PrimaryButton>
      <SecondaryButton
        size="sm"
        onClick={() => setEditing(false)}
        disabled={busy}
        className="shrink-0"
      >
        မလုပ်တော့ပါ
      </SecondaryButton>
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
  const [busy, setBusy] = useState(false)

  function resetFields() {
    setCurrentPin('')
    setValue('')
    setConfirmPin('')
  }

  async function save() {
    onMsg(null)
    if (isSelf) {
      const check = validateOwnerOwnPinReset({
        currentPin,
        newPin: value,
        confirmPin,
      })
      if (!check.ok) {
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
      onMsg(rpcCodeMessage(error.message) ?? `PIN အသစ် သတ်မှတ်၍ မရပါ: ${friendlyError(error)}`)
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
        onClick={() => setOpen(true)}
        className="ml-3 mt-1.5 min-h-[32px] text-xs font-medium text-brand-700 underline-offset-2 hover:underline dark:text-brand-400"
      >
        PIN အသစ် သတ်မှတ်ရန်
      </button>
    )
  }

  if (isSelf) {
    return (
      <div className="mt-2 space-y-2 rounded-xl border border-stone-200 bg-stone-50/70 p-3 dark:border-neutral-800 dark:bg-neutral-800/40">
        <Field label="လက်ရှိ PIN">
          <input
            type="password"
            value={currentPin}
            onChange={(e) => setCurrentPin(e.target.value.replace(/\D/g, '').slice(0, 12))}
            inputMode="numeric"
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
            placeholder="PIN အသစ် ထပ်ရိုက်ပါ"
            className={inputCls}
          />
        </Field>
        <p className="text-xs text-stone-500 dark:text-neutral-400">
          ကိုယ်တိုင် PIN ပြောင်းပြီးပါက စက်အားလုံးမှ ထွက်သွားမည်ဖြစ်ပြီး PIN အသစ်ဖြင့် ပြန်ဝင်ရပါမည်။
        </p>
        <div className="flex gap-2">
          <PrimaryButton size="sm" onClick={save} disabled={busy} className="flex-1">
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
    <div className="mt-2">
      <div className="flex items-end gap-2">
        <Field label="PIN အသစ်" className="flex-1">
          <input
            value={value}
            onChange={(e) => setValue(e.target.value.replace(/\D/g, '').slice(0, 12))}
            inputMode="numeric"
            placeholder="PIN ဂဏန်း"
            className={inputCls}
            autoFocus
          />
        </Field>
        <PrimaryButton size="sm" onClick={save} disabled={busy} className="shrink-0">
          သတ်မှတ်ရန်
        </PrimaryButton>
        <SecondaryButton
          size="sm"
          onClick={() => {
            setOpen(false)
            resetFields()
          }}
          disabled={busy}
          className="shrink-0"
        >
          မလုပ်တော့ပါ
        </SecondaryButton>
      </div>
      <p className="mt-1 text-xs text-stone-500 dark:text-neutral-400">
        ဝန်ထမ်း/ကိုယ်စားလှယ် ၄ လုံး+, တွဲဖက်ပိုင်ရှင်/မန်နေဂျာ ၆ လုံး+, ပိုင်ရှင် ၈ လုံး+
      </p>
    </div>
  )
}
