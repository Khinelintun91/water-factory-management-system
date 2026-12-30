import { useCallback, useEffect, useRef, useState } from 'react'
import { AlertTriangle, ChevronDown, Lock } from 'lucide-react'
import { useAuth } from '../context/AuthContext'
import { supabase } from '../lib/supabase'
import { friendlyError } from '../lib/friendlyError'
import { todayYangon } from '../lib/types'
import { evaluateMonthLockWarning } from '../lib/pack2Guards'
import { ICON_STROKE } from './icons'
import {
  Card,
  CardTitle,
  DangerButton,
  PrimaryButton,
  SecondaryButton,
  inputCls,
} from './ui'

/**
 * Shared Month Lock panel used by HomePage, ReportsPage, and SettingsPage
 * (OA-7B + OA-11 + Fix Pack O):
 *  - Lock: two-step inline confirmation showing target YYYY-MM, blocking future
 *    months, with an extra red warning when locking the CURRENT Yangon month.
 *  - Unlock (primary owner only): inline mandatory-reason panel calling the
 *    `unlock_month(p_month, p_reason)` RPC (no window.confirm, no direct DELETE).
 */
export default function MonthLockCard({
  collapsible = false,
  className = '',
  onChanged,
}: {
  collapsible?: boolean
  className?: string
  onChanged?: () => void
}) {
  const { profile, isPrimaryOwner } = useAuth()
  const [locks, setLocks] = useState<string[]>([])
  const [showLocks, setShowLocks] = useState(!collapsible)
  const [month, setMonth] = useState('')
  const [confirmLock, setConfirmLock] = useState(false)
  const [unlockMonth, setUnlockMonth] = useState<string | null>(null)
  const [unlockReason, setUnlockReason] = useState('')
  const [busy, setBusy] = useState(false)
  const [msg, setMsg] = useState<string | null>(null)
  const [okMsg, setOkMsg] = useState<string | null>(null)
  const [loadError, setLoadError] = useState<string | null>(null)
  const [today, setToday] = useState(() => todayYangon())

  const loadSeqRef = useRef(0)
  const mountedRef = useRef(true)

  const currentYm = today.slice(0, 7)
  const lockEval = evaluateMonthLockWarning(month, today)

  const load = useCallback(async () => {
    const seq = ++loadSeqRef.current
    const { data, error } = await supabase
      .from('month_locks')
      .select('month')
      .order('month', { ascending: false })
    if (!mountedRef.current || seq !== loadSeqRef.current) return
    if (error) {
      setLoadError(friendlyError(error))
      return
    }
    setLoadError(null)
    setLocks(((data ?? []) as { month: string }[]).map((r) => r.month))
  }, [])

  useEffect(() => {
    mountedRef.current = true
    void load()
    return () => {
      mountedRef.current = false
    }
  }, [load])

  // Yangon midnight / month-end rollover: keep max selectable month and
  // current-month warning fresh if the tab stays open past 00:00 Yangon.
  useEffect(() => {
    const syncDay = () => {
      const next = todayYangon()
      setToday((prev) => (prev === next ? prev : next))
    }
    const onVis = () => {
      if (document.visibilityState === 'visible') syncDay()
    }
    window.addEventListener('focus', syncDay)
    document.addEventListener('visibilitychange', onVis)
    const timer = window.setInterval(syncDay, 60_000)
    return () => {
      window.removeEventListener('focus', syncDay)
      document.removeEventListener('visibilitychange', onVis)
      window.clearInterval(timer)
    }
  }, [])

  // Reset pending lock confirmation whenever the selected month changes.
  useEffect(() => {
    setConfirmLock(false)
  }, [month])

  function startLockConfirm() {
    setMsg(null)
    if (!lockEval.isValid) {
      setMsg('လ ရွေးပါ')
      return
    }
    if (lockEval.isFuture) {
      setMsg('အနာဂတ် လကို ပိတ်၍ မရပါ')
      return
    }
    setConfirmLock(true)
  }

  async function doLock() {
    if (busy || !lockEval.isValid || lockEval.isFuture) return
    setBusy(true)
    setMsg(null)
    setOkMsg(null)
    const target = month
    try {
      const { error } = await supabase
        .from('month_locks')
        .insert({ month: `${target}-01`, locked_by: profile?.id ?? null })
      setConfirmLock(false)
      if (error) {
        setMsg(friendlyError(error))
        return
      }
      setMonth('')
      setOkMsg(`${target} လ ပိတ်ပြီးပါပြီ`)
      await load()
      onChanged?.()
    } finally {
      setBusy(false)
    }
  }

  async function doUnlock(m: string) {
    if (busy) return
    const trimmed = unlockReason.trim()
    if (trimmed.length < 2) {
      setMsg('ပြန်ဖွင့်ရသည့် အကြောင်းရင်း (အနည်းဆုံး ၂ လုံး) ရေးပါ')
      return
    }
    setBusy(true)
    setMsg(null)
    setOkMsg(null)
    try {
      const { error } = await supabase.rpc('unlock_month', {
        p_month: m,
        p_reason: trimmed,
      })
      if (error) {
        setMsg(friendlyError(error))
        return
      }
      setUnlockMonth(null)
      setUnlockReason('')
      setOkMsg(`${m.slice(0, 7)} လ ပြန်ဖွင့်ပြီးပါပြီ`)
      await load()
      onChanged?.()
    } finally {
      setBusy(false)
    }
  }

  const lockList = (
    <ul className={`space-y-2 text-sm ${collapsible ? 'pt-2.5' : 'mt-3'}`}>
      {locks.map((m) => {
        const ym = m.slice(0, 7)
        const unlocking = unlockMonth === m
        return (
          <li key={m} className="space-y-2">
            <div className="flex items-center justify-between gap-2">
              <span className="inline-flex items-center gap-1.5 font-medium tabular-nums">
                <Lock className="h-4 w-4 shrink-0 text-brand-600 dark:text-sky-400" strokeWidth={ICON_STROKE} aria-hidden="true" />
                <span>{ym}</span>
              </span>
              {isPrimaryOwner && !unlocking && (
                <SecondaryButton
                  size="sm"
                  onClick={() => {
                    setMsg(null)
                    setUnlockMonth(m)
                    setUnlockReason('')
                  }}
                >
                  ပြန်ဖွင့်ရန်
                </SecondaryButton>
              )}
            </div>
            {isPrimaryOwner && unlocking && (
              <div className="space-y-2 rounded-xl border border-amber-300 bg-amber-50/70 p-3 dark:border-amber-800 dark:bg-amber-950/30">
                <p className="text-xs font-medium text-amber-900 dark:text-amber-200">
                  {ym} လကို ပြန်ဖွင့်ရန် အကြောင်းရင်း ရေးပါ (အခြား ပိုင်ရှင်/မန်နေဂျာများထံ
                  အသိပေးချက် ပို့ပါမည်)။
                </p>
                <input
                  value={unlockReason}
                  onChange={(e) => setUnlockReason(e.target.value)}
                  placeholder="ပြန်ဖွင့်ရသည့် အကြောင်းရင်း (အနည်းဆုံး ၂ လုံး)"
                  className={inputCls}
                />
                <div className="flex gap-2">
                  <DangerButton
                    size="sm"
                    onClick={() => void doUnlock(m)}
                    disabled={busy}
                    className="flex-1"
                  >
                    {busy ? 'ဖွင့်နေပါတယ်…' : 'သေချာပါတယ်, ပြန်ဖွင့်မည်'}
                  </DangerButton>
                  <SecondaryButton
                    size="sm"
                    onClick={() => {
                      setUnlockMonth(null)
                      setUnlockReason('')
                      setMsg(null)
                    }}
                    disabled={busy}
                    className="flex-1"
                  >
                    မဖွင့်တော့ပါ
                  </SecondaryButton>
                </div>
              </div>
            )}
          </li>
        )
      })}
    </ul>
  )

  return (
    <Card className={className}>
      <CardTitle>လ ပိတ်ခြင်း (Month Lock)</CardTitle>
      <p className="mt-1 text-sm opacity-80">
        ပိတ်ထားသော လအတွင်း မည်သည့် မှတ်တမ်းကိုမှ ပြင်/ဖျက်/ထည့် လုပ်၍ မရပါ (ပိုင်ရှင် အပါအဝင်)။
      </p>
      <div className="mt-3 flex gap-2">
        <input
          type="month"
          value={month}
          max={currentYm}
          onChange={(e) => setMonth(e.target.value)}
          className={`${inputCls} min-w-0 flex-1`}
        />
        {!confirmLock && (
          <PrimaryButton onClick={startLockConfirm} disabled={busy} className="shrink-0">
            ပိတ်ရန်
          </PrimaryButton>
        )}
      </div>

      {confirmLock && lockEval.isValid && (
        <div className="mt-3 space-y-2 rounded-xl border border-brand-600 p-3 dark:border-brand-800">
          <p className="text-sm font-semibold">{month} လကို ပိတ်မှာ သေချာပါသလား?</p>
          {lockEval.isCurrentMonth && (
            <p className="flex items-start gap-2 rounded-lg border border-red-300 bg-red-50 px-2.5 py-2 text-xs font-semibold text-red-700 dark:border-red-800 dark:bg-red-950/40 dark:text-red-300">
              <AlertTriangle className="mt-1 h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
              <span>လက်ရှိလ ({month}) ကို ပိတ်လိုက်ရင် ယနေ့ မှတ်တမ်းအသစ်များ ထည့်သွင်း၍ မရတော့ပါ။</span>
            </p>
          )}
          <div className="flex gap-2">
            <PrimaryButton size="sm" onClick={() => void doLock()} disabled={busy} className="flex-1">
              {busy ? 'ပိတ်နေပါတယ်…' : 'သေချာပါတယ်, ပိတ်မည်'}
            </PrimaryButton>
            <SecondaryButton
              size="sm"
              onClick={() => setConfirmLock(false)}
              disabled={busy}
              className="flex-1"
            >
              မပိတ်တော့ပါ
            </SecondaryButton>
          </div>
        </div>
      )}

      {msg && (
        <p className="mt-2 text-sm text-red-600" role="alert">
          {msg}
        </p>
      )}
      {okMsg && (
        <p className="mt-2 text-sm font-medium text-brand-700 dark:text-brand-400">
          {okMsg}
        </p>
      )}

      {loadError && (
        <div className="mt-2 flex flex-wrap items-center justify-between gap-2 rounded-xl border border-red-200 bg-red-50/70 px-3 py-2 text-sm text-red-700 dark:border-red-900 dark:bg-red-950/30 dark:text-red-300" role="alert">
          <span>ပိတ်ထားသော လစာရင်း ဖတ်လို့မရပါ — {loadError}</span>
          <SecondaryButton size="sm" onClick={() => void load()}>
            ပြန်စမ်းပါ
          </SecondaryButton>
        </div>
      )}

      {locks.length > 0 &&
        (collapsible ? (
          <>
            <button
              type="button"
              onClick={() => setShowLocks((v) => !v)}
              aria-expanded={showLocks}
              className="mt-3 flex min-h-[44px] w-full items-center justify-between gap-2 rounded-xl border border-slate-200/80 bg-white/70 px-3 py-2 text-left text-sm font-medium transition hover:bg-white/90 active:scale-[0.99] dark:border-sky-300/15 dark:bg-slate-900/55 dark:hover:bg-slate-800/70"
            >
              <span className="inline-flex items-center gap-2">
                <Lock className="h-4 w-4 shrink-0 text-brand-600 dark:text-sky-400" strokeWidth={ICON_STROKE} aria-hidden="true" />
                <span>ပိတ်ထားသော လ: {locks.length} လ</span>
              </span>
              <ChevronDown
                className={`h-5 w-5 shrink-0 opacity-70 transition-transform ${showLocks ? 'rotate-180' : ''}`}
                strokeWidth={ICON_STROKE}
                aria-hidden="true"
              />
            </button>
            <div
              aria-hidden={!showLocks}
              className={`grid transition-[grid-template-rows] duration-300 ease-out motion-reduce:transition-none ${showLocks ? '[grid-template-rows:1fr]' : '[grid-template-rows:0fr]'}`}
            >
              <div className="min-h-0 overflow-hidden">{lockList}</div>
            </div>
          </>
        ) : (
          lockList
        ))}
    </Card>
  )
}
