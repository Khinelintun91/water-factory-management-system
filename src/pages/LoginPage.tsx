import { useEffect, useState, type FormEvent } from 'react'
import { Eye, EyeOff } from 'lucide-react'
import { useAuth } from '../context/AuthContext'
import { supabase } from '../lib/supabase'
import { getLang, setLang as setAppLang, type Lang } from '../lib/i18n'
import { DropIcon, ICON_STROKE } from '../components/icons'
import { Banner, Card, Field, PrimaryButton, inputCls } from '../components/ui'

export default function LoginPage({ factoryName }: { factoryName: string }) {
  const { signIn } = useAuth()
  const [username, setUsername] = useState('')
  const [pin, setPin] = useState('')
  const [showPin, setShowPin] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)

  // The app_settings table is not readable before sign-in, so the card
  // title comes from the public_factory_name RPC (owner-set name, with a
  // server-side default). Until it resolves — or if it fails — the static
  // fallback name passed in by App is shown.
  const [rpcName, setRpcName] = useState<string | null>(null)
  useEffect(() => {
    let cancelled = false
    supabase.rpc('public_factory_name').then(({ data }) => {
      if (!cancelled && typeof data === 'string' && data.trim()) setRpcName(data)
    })
    return () => {
      cancelled = true
    }
  }, [])
  const shownName = rpcName ?? factoryName

  // Language on the login card — same mechanism as SettingsPage: the
  // choice is stored by the i18n engine and applied immediately.
  const [lang, setLangState] = useState<Lang>(() => getLang())
  function chooseLang(next: Lang) {
    setLangState(next)
    setAppLang(next)
  }

  async function onSubmit(e: FormEvent) {
    e.preventDefault()
    setBusy(true)
    setError(null)
    const res = await signIn(username, pin)
    if (res.error) setError(res.error)
    setBusy(false)
  }

  return (
    <div className="mx-auto flex min-h-dvh w-full max-w-md flex-col justify-center p-5 sm:p-6">
      <div className="flex flex-col items-center text-center">
        <span className="brand-gradient flex h-16 w-16 items-center justify-center rounded-3xl text-white shadow-pop shadow-sky-500/35 ring-4 ring-white/60 dark:ring-sky-300/15">
          <DropIcon className="h-8 w-8" />
        </span>
        <h1 className="mt-4 text-2xl font-bold tracking-tight text-[#0c2338] dark:text-sky-50">
          {shownName}
        </h1>
        <p className="mt-1 text-sm text-slate-600 dark:text-sky-200/80">
          စီမံခန့်ခွဲမှု စနစ်သို့ ဝင်ရောက်ပါ
        </p>
      </div>

      <Card className="mt-7 p-5 sm:p-6">
        <div
          className="mb-5 flex gap-1.5 rounded-2xl border border-slate-200/80 bg-white/65 p-1 dark:border-sky-300/15 dark:bg-slate-900/55"
          role="group"
          aria-label="ဘာသာစကား"
        >
          {(
            [
              { value: 'my', label: 'မြန်မာ' },
              { value: 'en', label: 'English' },
            ] as { value: Lang; label: string }[]
          ).map((o) => (
            <button
              key={o.value}
              type="button"
              onClick={() => chooseLang(o.value)}
              className={`min-h-[44px] flex-1 rounded-xl px-3 py-2 text-sm transition active:scale-[0.98] ${
                lang === o.value
                  ? 'brand-gradient font-semibold text-white shadow-sm shadow-brand-600/25'
                  : 'text-slate-700 hover:bg-white/80 dark:text-sky-100/80 dark:hover:bg-slate-800/60'
              }`}
            >
              {o.label}
            </button>
          ))}
        </div>

        <form onSubmit={onSubmit} className="space-y-4">
          <Field label="အသုံးပြုသူ အမည်">
            <input
              value={username}
              onChange={(e) => setUsername(e.target.value)}
              autoComplete="username"
              required
              className={inputCls}
              placeholder="ဥပမာ - owner"
            />
          </Field>
          <Field label="PIN">
            <div className="relative">
              <input
                value={pin}
                onChange={(e) => setPin(e.target.value.replace(/\D/g, '').slice(0, 12))}
                type={showPin ? 'text' : 'password'}
                inputMode="numeric"
                autoComplete="current-password"
                required
                className={`${inputCls} pr-24`}
                placeholder="••••••"
              />
              <button
                type="button"
                onClick={() => setShowPin((s) => !s)}
                aria-label={showPin ? 'ဖျောက်' : 'ပြ'}
                className="absolute right-1.5 top-1/2 flex min-h-[44px] -translate-y-1/2 items-center gap-1 rounded-lg px-2.5 text-sm font-medium text-slate-600 transition hover:bg-sky-50 hover:text-brand-700 dark:text-sky-200/80 dark:hover:bg-sky-900/40 dark:hover:text-sky-100"
              >
                {showPin ? (
                  <EyeOff className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                ) : (
                  <Eye className="h-4 w-4 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                )}
                <span>{showPin ? 'ဖျောက်' : 'ပြ'}</span>
              </button>
            </div>
          </Field>

          {error && <Banner tone="red">{error}</Banner>}

          <PrimaryButton type="submit" disabled={busy} className="w-full py-3">
            {busy ? 'ဝင်နေပါတယ်…' : 'ဝင်ရောက်ရန်'}
          </PrimaryButton>
          <p className="text-center text-xs text-slate-500 dark:text-sky-200/70">
            ဝင်ရောက်ထားမှုကို ဒီစက်မှာ မှတ်ထားပေးပါတယ်။
          </p>
        </form>
      </Card>
    </div>
  )
}
