import { useEffect, useState } from 'react'
import { applyTheme, getStoredTheme, nextToggleChoice } from '../lib/theme'
import { MoonIcon, SunIcon } from './icons'

// Header light/dark toggle (owner-approved 2026-11-23). Sits next to the
// notification bell in the shared App header, so it shows on every
// signed-in page for every role.
//
// The icon pictures what a tap switches TO: moon while light is showing
// (tap → dark), sun while dark is showing (tap → light). The component
// tracks only the RESOLVED appearance — the `dark` class on <html> — via
// a MutationObserver, so it stays correct no matter who changed the
// theme: this button, the Settings page control, or the OS while the
// stored choice is 'system'. The tap itself re-reads the stored choice
// and applies the explicit opposite of the current appearance through
// the same applyTheme() the Settings page uses (lib/theme.ts), so the
// two controls can never disagree about persistence.
export default function ThemeToggle() {
  const [dark, setDark] = useState<boolean>(
    () =>
      typeof document !== 'undefined' &&
      document.documentElement.classList.contains('dark'),
  )

  useEffect(() => {
    const el = document.documentElement
    const update = () => setDark(el.classList.contains('dark'))
    update()
    const observer = new MutationObserver(update)
    observer.observe(el, { attributes: true, attributeFilter: ['class'] })
    return () => observer.disconnect()
  }, [])

  function toggle() {
    const systemDark =
      typeof window !== 'undefined' &&
      typeof window.matchMedia === 'function' &&
      window.matchMedia('(prefers-color-scheme: dark)').matches
    applyTheme(nextToggleChoice(getStoredTheme(), systemDark))
  }

  return (
    <button
      type="button"
      aria-label="အလင်း/အမှောင် ပြောင်းရန်"
      title="အလင်း/အမှောင် ပြောင်းရန်"
      onClick={toggle}
      className="relative flex h-11 w-11 items-center justify-center rounded-full border border-slate-200/90 bg-white/80 text-[#0c2338] shadow-sm transition hover:bg-white active:scale-95 dark:border-sky-300/20 dark:bg-slate-900/70 dark:text-sky-100 dark:hover:bg-slate-800/80"
    >
      {dark ? (
        <SunIcon className="h-5 w-5 text-amber-300" />
      ) : (
        <MoonIcon className="h-5 w-5 text-brand-700" />
      )}
    </button>
  )
}
