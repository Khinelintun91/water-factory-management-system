import { useCallback, useEffect, useRef, useState, type ReactNode } from 'react'
import {
  AlertTriangle,
  Bell,
  Building2,
  Globe,
  HardDriveDownload,
  LogOut,
  Palette,
  RefreshCw,
  Smartphone,
  User,
} from 'lucide-react'
import { useAuth } from '../context/AuthContext'
import { supabase } from '../lib/supabase'
import { friendlyError } from '../lib/friendlyError'
import { exportBackup, isBackupOverdue } from '../lib/backup'
import {
  dispatchFactoryNameChanged,
  parseAppSettingsRows,
  validateFactorySettings,
  type AppSettingRow,
} from '../lib/settings'
import { applyStoredTheme, applyTheme, getStoredTheme, type ThemeChoice } from '../lib/theme'
import { setLang as setAppLang } from '../lib/i18n'
import { fmtDateTime12, personName, ROLE_LABELS } from '../lib/types'
import { ICON_STROKE } from '../components/icons'
import { MoneyInput } from '../components/MoneyInput'
import MonthLockCard from '../components/MonthLockCard'
import {
  Banner,
  Card,
  CardTitle,
  DangerButton,
  Field,
  LoadingState,
  PageHeader,
  PrimaryButton,
  SecondaryButton,
  inputCls,
} from '../components/ui'

// Settings page (Fix Pack O):
// - Factory info (primary owner): backed by app_settings with load-failure
//   clobber protection (O1), client+DB validation (O2), <MoneyInput> (O6), and
//   live header/sidebar factory_name sync (O5).
// - Data Backup (primary owner) & Month Lock (OM): direct Settings access (O5).
// - Notification prefs (all roles): own-row notify_prefs RLS; OM-only alert
//   toggles shown only to OM roles and legacy unused alert_stock removed (O6).
// - Push status, per-device theme & language, and 2-step Sign-Out confirm (O6).

function SectionHeading({
  icon,
  title,
  iconTone = 'brand',
}: {
  icon: ReactNode
  title: string
  iconTone?: 'brand' | 'amber' | 'slate'
}) {
  const toneCls =
    iconTone === 'amber'
      ? 'bg-amber-100/90 text-amber-700 dark:bg-amber-950/60 dark:text-amber-300'
      : iconTone === 'slate'
        ? 'bg-slate-200/80 text-slate-700 dark:bg-sky-950/60 dark:text-sky-200'
        : 'bg-sky-100/90 text-brand-700 dark:bg-sky-950/60 dark:text-sky-300'
  return (
    <div className="flex items-center gap-2.5">
      <span
        className={`inline-flex h-9 w-9 shrink-0 items-center justify-center rounded-xl ${toneCls}`}
        aria-hidden="true"
      >
        {icon}
      </span>
      <CardTitle>{title}</CardTitle>
    </div>
  )
}

/** One full-width >=44px labelled on/off switch row in the notification prefs card. */
function ToggleRow({
  label,
  sub,
  checked,
  disabled = false,
  onToggle,
}: {
  label: string
  sub: string
  checked: boolean
  disabled?: boolean
  onToggle: () => void
}) {
  return (
    <button
      type="button"
      role="switch"
      aria-checked={checked}
      disabled={disabled}
      onClick={onToggle}
      className="flex min-h-[44px] w-full items-center justify-between gap-3 rounded-xl px-2 py-2 text-left transition hover:bg-slate-100/60 active:scale-[0.99] disabled:opacity-60 dark:hover:bg-sky-950/35"
    >
      <span className="min-w-0 flex-1 space-y-1">
        <span className="block text-sm font-medium text-[#0c2338] dark:text-sky-50">
          {label}
        </span>
        <span className="block text-xs text-slate-500 dark:text-sky-200/70">
          {sub}
        </span>
      </span>
      <span
        aria-hidden="true"
        className={`relative inline-flex h-7 w-12 shrink-0 items-center rounded-full transition-colors ${
          checked ? 'bg-brand-700 dark:bg-sky-500' : 'bg-slate-300 dark:bg-slate-700'
        }`}
      >
        <span
          className={`inline-block h-6 w-6 rounded-full bg-white shadow-sm transition-transform ${
            checked ? 'translate-x-5' : 'translate-x-1'
          }`}
        />
      </span>
    </button>
  )
}

export default function SettingsPage() {
  const { profile, isPrimaryOwner, isOM, signOut } = useAuth()
  const isOwner = isPrimaryOwner

  const loadSeqRef = useRef(0)
  const mountedRef = useRef(true)

  // ---- Load state ----
  const [loading, setLoading] = useState(true)
  const [settingsLoaded, setSettingsLoaded] = useState(false)
  const [settingsLoadError, setSettingsLoadError] = useState<string | null>(null)
  const [prefsLoaded, setPrefsLoaded] = useState(false)
  const [prefsLoadError, setPrefsLoadError] = useState<string | null>(null)
  const [tokenLoadError, setTokenLoadError] = useState<string | null>(null)

  // ---- Factory settings (primary owner) ----
  const [factoryName, setFactoryName] = useState('')
  const [factoryPhone, setFactoryPhone] = useState('')
  const [factoryAddress, setFactoryAddress] = useState('')
  const [defaultPrice, setDefaultPrice] = useState('')
  const [defaultDeposit, setDefaultDeposit] = useState('')
  const [debtAlertDays, setDebtAlertDays] = useState('30')
  const [refreshSeconds, setRefreshSeconds] = useState('30')
  const [factoryBusy, setFactoryBusy] = useState(false)
  const [factoryMsg, setFactoryMsg] = useState<string | null>(null)
  const [factoryErr, setFactoryErr] = useState(false)

  // ---- Backup status (primary owner) ----
  const [lastBackupAt, setLastBackupAt] = useState<string | null>(null)
  const [backupBusy, setBackupBusy] = useState(false)
  const [backupMsg, setBackupMsg] = useState<string | null>(null)
  const [backupErr, setBackupErr] = useState(false)

  // ---- Notification prefs (all roles) ----
  const [mode, setMode] = useState<'all' | 'important'>('all')
  const [quietNight, setQuietNight] = useState(true)
  const [alertOldDebt, setAlertOldDebt] = useState(true)
  const [alertDigest, setAlertDigest] = useState(true)
  const [alertCollection, setAlertCollection] = useState(true)
  const [prefsBusy, setPrefsBusy] = useState(false)
  const [prefsMsg, setPrefsMsg] = useState<string | null>(null)
  const [prefsErr, setPrefsErr] = useState(false)

  // ---- Push status ----
  const [tokenCount, setTokenCount] = useState<number | null>(null)

  // ---- Appearance / language (per device) ----
  const [theme, setTheme] = useState<ThemeChoice>(() => getStoredTheme())
  const [lang, setLang] = useState<string>(() => {
    try {
      return localStorage.getItem('wfms-lang') === 'en' ? 'en' : 'my'
    } catch {
      return 'my'
    }
  })

  // ---- 2-step Sign-Out confirmation ----
  const [confirmSignOut, setConfirmSignOut] = useState(false)
  const [signOutBusy, setSignOutBusy] = useState(false)

  useEffect(() => {
    applyStoredTheme()
  }, [])

  const load = useCallback(async () => {
    if (!profile) return
    const seq = ++loadSeqRef.current
    const [settingsRes, prefsRes, tokensRes] = await Promise.all([
      supabase.from('app_settings').select('key, value'),
      supabase
        .from('notify_prefs')
        .select('mode, quiet_night, alert_old_debt, alert_digest, alert_collection')
        .eq('user_id', profile.id)
        .maybeSingle(),
      supabase
        .from('push_tokens')
        .select('id', { count: 'exact', head: true })
        .eq('profile_id', profile.id),
    ])
    if (!mountedRef.current || seq !== loadSeqRef.current) return

    if (settingsRes.error) {
      setSettingsLoaded(false)
      setSettingsLoadError(friendlyError(settingsRes.error))
    } else {
      const parsed = parseAppSettingsRows((settingsRes.data ?? []) as AppSettingRow[])
      setFactoryName(parsed.factoryName)
      setFactoryPhone(parsed.factoryPhone)
      setFactoryAddress(parsed.factoryAddress)
      setDefaultPrice(parsed.defaultPrice)
      setDefaultDeposit(parsed.defaultDeposit)
      setDebtAlertDays(parsed.debtAlertDays)
      setRefreshSeconds(parsed.refreshSeconds)
      setLastBackupAt(parsed.lastBackupAt)
      setSettingsLoaded(true)
      setSettingsLoadError(null)
    }

    if (prefsRes.error) {
      setPrefsLoaded(false)
      setPrefsLoadError(friendlyError(prefsRes.error))
    } else {
      const p = prefsRes.data as {
        mode: string
        quiet_night: boolean
        alert_old_debt: boolean | null
        alert_digest: boolean | null
        alert_collection: boolean | null
      } | null
      if (p) {
        setMode(p.mode === 'important' ? 'important' : 'all')
        setQuietNight(Boolean(p.quiet_night))
        setAlertOldDebt(p.alert_old_debt ?? true)
        setAlertDigest(p.alert_digest ?? true)
        setAlertCollection(p.alert_collection ?? true)
      }
      setPrefsLoaded(true)
      setPrefsLoadError(null)
    }

    if (tokensRes.error) {
      setTokenCount(null)
      setTokenLoadError(friendlyError(tokensRes.error))
    } else {
      setTokenCount(tokensRes.count ?? 0)
      setTokenLoadError(null)
    }

    setLoading(false)
  }, [profile])

  useEffect(() => {
    mountedRef.current = true
    void load()
    return () => {
      mountedRef.current = false
    }
  }, [load])

  async function saveFactory() {
    if (factoryBusy || !settingsLoaded) return
    const validated = validateFactorySettings({
      factoryName,
      factoryPhone,
      factoryAddress,
      defaultPrice,
      defaultDeposit,
      debtAlertDays,
      refreshSeconds,
    })
    if (!validated.ok) {
      setFactoryErr(true)
      setFactoryMsg(validated.error)
      return
    }
    setFactoryBusy(true)
    setFactoryMsg(null)
    const { error } = await supabase
      .from('app_settings')
      .upsert(validated.rows, { onConflict: 'key' })
    if (!mountedRef.current) return
    setFactoryBusy(false)
    if (error) {
      setFactoryErr(true)
      setFactoryMsg(friendlyError(error))
      return
    }
    setFactoryName(validated.factoryName)
    setFactoryErr(false)
    setFactoryMsg('သိမ်းပြီးပါပြီ')
    dispatchFactoryNameChanged(validated.factoryName)
  }

  async function onExportBackup() {
    if (backupBusy) return
    setBackupBusy(true)
    setBackupMsg(null)
    setBackupErr(false)
    try {
      const { filename } = await exportBackup()
      if (!mountedRef.current) return
      setBackupErr(false)
      setBackupMsg(
        `${filename} ကို ဒေါင်းလုပ် လုပ်ပြီးပါပြီ — ဖုန်း + Google Drive၊ ၂ နေရာ သိမ်းထားပါ`,
      )
      await load()
    } catch (e) {
      if (!mountedRef.current) return
      setBackupErr(true)
      setBackupMsg(e instanceof Error ? friendlyError(e) : 'Export မအောင်မြင်ပါ')
    } finally {
      if (mountedRef.current) setBackupBusy(false)
    }
  }

  async function savePrefs() {
    if (!profile || prefsBusy || !prefsLoaded) return
    setPrefsBusy(true)
    setPrefsMsg(null)
    const payload: Record<string, unknown> = {
      user_id: profile.id,
      mode,
      quiet_night: quietNight,
    }
    if (isOM) {
      payload.alert_old_debt = alertOldDebt
      payload.alert_digest = alertDigest
      payload.alert_collection = alertCollection
    }
    const { error } = await supabase.from('notify_prefs').upsert(payload, {
      onConflict: 'user_id',
    })
    if (!mountedRef.current) return
    setPrefsBusy(false)
    setPrefsErr(Boolean(error))
    setPrefsMsg(error ? friendlyError(error) : 'သိမ်းပြီးပါပြီ')
  }

  function chooseTheme(choice: ThemeChoice) {
    setTheme(choice)
    applyTheme(choice)
  }

  function chooseLang(next: string) {
    setLang(next)
    setAppLang(next === 'en' ? 'en' : 'my')
  }

  async function handleConfirmSignOut() {
    if (signOutBusy) return
    setSignOutBusy(true)
    try {
      await signOut()
    } finally {
      if (mountedRef.current) setSignOutBusy(false)
    }
  }

  if (loading) return <LoadingState />

  const backupOverdue = settingsLoaded && isBackupOverdue(lastBackupAt)

  return (
    <div className="space-y-4 lg:space-y-6">
      <PageHeader
        title="ဆက်တင်များ"
        subtitle="စက်ရုံ အချက်အလက်၊ အသိပေးချက်နှင့် အသွင်အပြင် ဆက်တင်များ"
      />

      {isOwner && (
        <Card className="space-y-3">
          <SectionHeading
            icon={<Building2 className="h-5 w-5" strokeWidth={ICON_STROKE} />}
            title="စက်ရုံ အချက်အလက်"
          />
          {settingsLoadError && (
            <Banner tone="red">
              <div className="flex flex-wrap items-center justify-between gap-2">
                <span>စက်ရုံ ဆက်တင် ဖတ်လို့မရပါ — {settingsLoadError}</span>
                <SecondaryButton size="sm" onClick={() => void load()}>
                  <RefreshCw className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                  <span>ပြန်စမ်းပါ</span>
                </SecondaryButton>
              </div>
            </Banner>
          )}
          <Field label="စက်ရုံ အမည်">
            <input
              value={factoryName}
              onChange={(e) => setFactoryName(e.target.value)}
              disabled={!settingsLoaded || factoryBusy}
              maxLength={120}
              className={inputCls}
            />
          </Field>
          <Field label="ဖုန်းနံပါတ်">
            <input
              value={factoryPhone}
              onChange={(e) => setFactoryPhone(e.target.value)}
              disabled={!settingsLoaded || factoryBusy}
              inputMode="tel"
              maxLength={120}
              className={inputCls}
            />
          </Field>
          <Field label="လိပ်စာ">
            <input
              value={factoryAddress}
              onChange={(e) => setFactoryAddress(e.target.value)}
              disabled={!settingsLoaded || factoryBusy}
              maxLength={300}
              className={inputCls}
            />
          </Field>
          <div className="grid grid-cols-1 gap-2.5 sm:grid-cols-2">
            <Field label="ပုံမှန် ရေဈေး (၁ ဗူး, ကျပ်)">
              <MoneyInput
                value={defaultPrice}
                onValueChange={setDefaultPrice}
                disabled={!settingsLoaded || factoryBusy}
                className={inputCls}
              />
            </Field>
            <Field label="ပုံမှန် အပေါင် (၁ ဗူး, ကျပ်)">
              <MoneyInput
                value={defaultDeposit}
                onValueChange={setDefaultDeposit}
                disabled={!settingsLoaded || factoryBusy}
                className={inputCls}
              />
            </Field>
          </div>
          <div className="grid grid-cols-1 gap-2.5 sm:grid-cols-2">
            <Field label="ကြွေးသတိပေးရက် (ရက်)">
              <input
                value={debtAlertDays}
                onChange={(e) => setDebtAlertDays(e.target.value.replace(/\D/g, ''))}
                disabled={!settingsLoaded || factoryBusy}
                inputMode="numeric"
                className={inputCls}
              />
            </Field>
            <Field label="Dashboard အလိုအလျောက် ပြန်ဖွင့် (စက္ကန့်, အနည်းဆုံး ၅)">
              <input
                value={refreshSeconds}
                onChange={(e) => setRefreshSeconds(e.target.value.replace(/\D/g, ''))}
                disabled={!settingsLoaded || factoryBusy}
                inputMode="numeric"
                className={inputCls}
              />
            </Field>
          </div>
          {factoryMsg && (
            <Banner tone={factoryErr ? 'red' : 'brand'}>{factoryMsg}</Banner>
          )}
          <PrimaryButton
            onClick={() => void saveFactory()}
            disabled={factoryBusy || !settingsLoaded}
            className="w-full sm:w-auto"
          >
            {factoryBusy ? 'သိမ်းနေပါတယ်…' : 'သိမ်းမည်'}
          </PrimaryButton>
        </Card>
      )}

      {isOwner && (
        <Card tone={backupOverdue ? 'amber' : 'default'} className="space-y-3 print:hidden">
          <SectionHeading
            icon={<HardDriveDownload className="h-5 w-5" strokeWidth={ICON_STROKE} />}
            title="ဒေတာ Backup"
            iconTone={backupOverdue ? 'amber' : 'brand'}
          />
          {settingsLoadError ? (
            <Banner tone="red">
              <div className="flex flex-wrap items-center justify-between gap-2">
                <span>Backup အချိန် ဖတ်လို့မရပါ — {settingsLoadError}</span>
                <SecondaryButton size="sm" onClick={() => void load()}>
                  ပြန်စမ်းပါ
                </SecondaryButton>
              </div>
            </Banner>
          ) : (
            <>
              <p className="text-sm text-slate-600 dark:text-sky-200/80">
                <span>နောက်ဆုံး backup:</span>{' '}
                <span className="font-medium text-[#0c2338] dark:text-sky-50">
                  {lastBackupAt ? fmtDateTime12(lastBackupAt) : 'တစ်ခါမှ မလုပ်ရသေးပါ'}
                </span>
              </p>
              {backupOverdue && (
                <div
                  className="flex items-start gap-2 rounded-xl border border-amber-300/80 bg-amber-50/90 px-3 py-2 text-sm font-semibold text-amber-900 dark:border-amber-500/35 dark:bg-amber-950/55 dark:text-amber-200"
                  role="alert"
                >
                  <AlertTriangle
                    className="mt-1 h-4 w-4 shrink-0"
                    strokeWidth={ICON_STROKE}
                    aria-hidden="true"
                  />
                  <span>Backup လုပ်ရန် ကျန်နေပါတယ် — တစ်ပတ်မှာ တစ်ကြိမ်တော့ လုပ်ပေးပါ</span>
                </div>
              )}
            </>
          )}
          {backupMsg && (
            <Banner tone={backupErr ? 'red' : 'brand'}>{backupMsg}</Banner>
          )}
          <PrimaryButton
            onClick={() => void onExportBackup()}
            disabled={backupBusy}
            className="w-full sm:w-auto"
          >
            <HardDriveDownload className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
            <span>{backupBusy ? 'ထုတ်နေပါတယ်…' : 'Backup ဒေါင်းလုပ်'}</span>
          </PrimaryButton>
          <p className="text-xs text-slate-600 dark:text-sky-200/70">
            မှတ်တမ်း များရင် ထုတ်တာ ၂–၃ မိနစ် ကြာနိုင်ပါတယ် — ပြီးတဲ့ထိ စောင့်ပေးပါ၊ စာမျက်နှာ မပိတ်ပါနဲ့။
          </p>
        </Card>
      )}

      {isOM && <MonthLockCard collapsible className="print:hidden" />}

      <Card className="space-y-3">
        <SectionHeading
          icon={<Bell className="h-5 w-5" strokeWidth={ICON_STROKE} />}
          title="အသိပေးချက် ဆက်တင်"
        />
        {prefsLoadError && (
          <Banner tone="red">
            <div className="flex flex-wrap items-center justify-between gap-2">
              <span>အသိပေးချက် ဆက်တင် ဖတ်လို့မရပါ — {prefsLoadError}</span>
              <SecondaryButton size="sm" onClick={() => void load()}>
                <RefreshCw className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                <span>ပြန်စမ်းပါ</span>
              </SecondaryButton>
            </div>
          </Banner>
        )}
        <Field label="အသိပေးမည့် ပုံစံ">
          <select
            value={mode}
            onChange={(e) => setMode(e.target.value as 'all' | 'important')}
            disabled={!prefsLoaded || prefsBusy}
            className={inputCls}
          >
            <option value="all">အားလုံး</option>
            <option value="important">အရေးကြီးတာပဲ</option>
          </select>
        </Field>
        <ToggleRow
          label="ညဘက် အသံတိတ်"
          sub="10:00 PM–6:00 AM အတွင်း ပုံမှန် အသိပေးချက်များ မပို့ပါ"
          checked={quietNight}
          disabled={!prefsLoaded || prefsBusy}
          onToggle={() => setQuietNight((q) => !q)}
        />
        {isOM && (
          <div className="space-y-1 border-t border-slate-200/80 pt-2 dark:border-sky-300/15">
            <ToggleRow
              label="ကြွေးကြာနေသတိပေးချက်"
              sub="ကြွေးကြာနေသော ကိုယ်စားလှယ်များကို သတိပေးမည်"
              checked={alertOldDebt}
              disabled={!prefsLoaded || prefsBusy}
              onToggle={() => setAlertOldDebt((v) => !v)}
            />
            <ToggleRow
              label="နေ့စဉ်အနှစ်ချုပ် သတိပေးချက်"
              sub="နေ့စဉ်အနှစ်ချုပ်ကို အသိပေးမည်"
              checked={alertDigest}
              disabled={!prefsLoaded || prefsBusy}
              onToggle={() => setAlertDigest((v) => !v)}
            />
            <ToggleRow
              label="ငွေကောက် မူမမှန်မှု သတိပေးချက်"
              sub="တစ်နေ့ ငွေကောက်ပမာဏ ပုံမှန်ထက် များလွန်းလျှင် သတိပေးမည်"
              checked={alertCollection}
              disabled={!prefsLoaded || prefsBusy}
              onToggle={() => setAlertCollection((v) => !v)}
            />
          </div>
        )}
        {prefsMsg && (
          <Banner tone={prefsErr ? 'red' : 'brand'}>{prefsMsg}</Banner>
        )}
        <PrimaryButton
          onClick={() => void savePrefs()}
          disabled={prefsBusy || !prefsLoaded}
          className="w-full sm:w-auto"
        >
          {prefsBusy ? 'သိမ်းနေပါတယ်…' : 'သိမ်းမည်'}
        </PrimaryButton>
      </Card>

      <Card className="space-y-3">
        <SectionHeading
          icon={<Smartphone className="h-5 w-5" strokeWidth={ICON_STROKE} />}
          title="ဖုန်း အသိပေးချက် (Push)"
          iconTone="slate"
        />
        <p className="text-sm text-slate-600 dark:text-sky-200/80">
          ဖုန်း push အသိပေးချက် မဖွင့်ရသေးပါ — စီမံသူ ဆက်တင် ကျန်ပါသေးတယ်။
          ဖွင့်ပြီးပါက ရေပို့/ငွေကောက် မှတ်တမ်းများ ဖုန်းပေါ် တန်း ရောက်ပါမယ်။
        </p>
        {tokenLoadError ? (
          <p className="text-sm text-red-600 dark:text-red-300" role="alert">
            {tokenLoadError}
          </p>
        ) : (
          <p className="text-sm text-slate-600 dark:text-sky-200/80">
            <span>ဒီအကောင့်အတွက် မှတ်ပုံတင်ထားသော စက်:</span>{' '}
            <span className="font-medium text-[#0c2338] dark:text-sky-50">
              {tokenCount == null ? '…' : `${tokenCount} လုံး`}
            </span>
          </p>
        )}
      </Card>

      <Card className="space-y-3">
        <SectionHeading
          icon={<Palette className="h-5 w-5" strokeWidth={ICON_STROKE} />}
          title="အသွင်အပြင်"
        />
        <div className="flex gap-2">
          {(
            [
              { value: 'light', label: 'အလင်း' },
              { value: 'dark', label: 'အမှောင်' },
              { value: 'system', label: 'စက် အတိုင်း' },
            ] as { value: ThemeChoice; label: string }[]
          ).map((o) => (
            <button
              key={o.value}
              type="button"
              onClick={() => chooseTheme(o.value)}
              className={`min-h-[44px] flex-1 rounded-xl px-3 py-2 text-sm transition active:scale-[0.98] ${
                theme === o.value
                  ? 'brand-gradient font-semibold text-white shadow-sm shadow-brand-600/25'
                  : 'border border-slate-200/80 bg-white/70 text-slate-700 hover:bg-white dark:border-sky-300/15 dark:bg-slate-900/55 dark:text-sky-100'
              }`}
            >
              {o.label}
            </button>
          ))}
        </div>
        <p className="text-xs text-slate-500 dark:text-sky-200/70">ဒီစက်မှာသာ သက်ရောက်ပါတယ်</p>
      </Card>

      <Card className="space-y-3">
        <SectionHeading
          icon={<Globe className="h-5 w-5" strokeWidth={ICON_STROKE} />}
          title="ဘာသာစကား"
        />
        <div className="flex gap-2">
          {[
            { value: 'my', label: 'မြန်မာ' },
            { value: 'en', label: 'English' },
          ].map((o) => (
            <button
              key={o.value}
              type="button"
              onClick={() => chooseLang(o.value)}
              className={`min-h-[44px] flex-1 rounded-xl px-3 py-2 text-sm transition active:scale-[0.98] ${
                lang === o.value
                  ? 'brand-gradient font-semibold text-white shadow-sm shadow-brand-600/25'
                  : 'border border-slate-200/80 bg-white/70 text-slate-700 hover:bg-white dark:border-sky-300/15 dark:bg-slate-900/55 dark:text-sky-100'
              }`}
            >
              {o.label}
            </button>
          ))}
        </div>
        {lang === 'en' && (
          <p className="text-sm text-slate-600 dark:text-sky-200/80">
            English mode is on — interface labels are shown in English. Names
            and notes you entered stay as written.
          </p>
        )}
      </Card>

      <Card className="space-y-3 print:hidden">
        <SectionHeading
          icon={<User className="h-5 w-5" strokeWidth={ICON_STROKE} />}
          title="အကောင့်"
          iconTone="slate"
        />
        {profile && (
          <p className="text-sm text-slate-600 dark:text-sky-200/80">
            {personName(profile)} · {ROLE_LABELS[profile.role]}
          </p>
        )}
        {!confirmSignOut ? (
          <button
            type="button"
            onClick={() => setConfirmSignOut(true)}
            className="flex min-h-[44px] w-full items-center justify-center gap-2 rounded-xl border border-red-200/90 bg-red-50/85 px-4 py-2.5 text-sm font-semibold text-red-700 transition hover:bg-red-100/90 active:scale-[0.98] dark:border-red-500/35 dark:bg-red-950/50 dark:text-red-300 dark:hover:bg-red-950/70 sm:w-auto"
          >
            <LogOut className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
            <span>အကောင့်မှ ထွက်ရန်</span>
          </button>
        ) : (
          <div className="space-y-3 rounded-xl border border-red-300/80 bg-red-50/80 p-3 dark:border-red-500/35 dark:bg-red-950/45">
            <p className="text-sm font-semibold text-red-800 dark:text-red-200">
              အကောင့်မှ ထွက်မှာ သေချာပါသလား?
            </p>
            <div className="flex flex-col gap-2 sm:flex-row">
              <DangerButton
                onClick={() => void handleConfirmSignOut()}
                disabled={signOutBusy}
                className="flex-1 sm:flex-none"
              >
                <LogOut className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                <span>{signOutBusy ? 'ထွက်နေပါတယ်…' : 'သေချာပါတယ်, ထွက်မည်'}</span>
              </DangerButton>
              <SecondaryButton
                onClick={() => setConfirmSignOut(false)}
                disabled={signOutBusy}
                className="flex-1 sm:flex-none"
              >
                မထွက်တော့ပါ
              </SecondaryButton>
            </div>
          </div>
        )}
      </Card>
    </div>
  )
}
