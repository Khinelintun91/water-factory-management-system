import { useCallback, useEffect, useState } from 'react'
import { useLocation } from 'react-router-dom'
import { ChevronDown, ChevronUp } from 'lucide-react'

// Floating jump-to-top / jump-to-bottom buttons for long pages. Mounted once
// in the app shell, so every authenticated page gets them. Each button only
// appears when there is somewhere to jump to: up after scrolling down a
// bit, down while the bottom is still far away; neither on short pages.
export default function ScrollNav() {
  const [showUp, setShowUp] = useState(false)
  const [showDown, setShowDown] = useState(false)
  const { pathname } = useLocation()

  const update = useCallback(() => {
    const el = document.documentElement
    const max = el.scrollHeight - window.innerHeight
    const y = window.scrollY
    setShowUp(y > 300)
    setShowDown(max - y > 300)
  }, [])

  useEffect(() => {
    update()
    window.addEventListener('scroll', update, { passive: true })
    window.addEventListener('resize', update)
    return () => {
      window.removeEventListener('scroll', update)
      window.removeEventListener('resize', update)
    }
  }, [update])

  // Pages grow after their data loads; re-check shortly after navigation.
  useEffect(() => {
    const t1 = window.setTimeout(update, 250)
    const t2 = window.setTimeout(update, 1200)
    return () => {
      window.clearTimeout(t1)
      window.clearTimeout(t2)
    }
  }, [pathname, update])

  if (!showUp && !showDown) return null

  const btnCls =
    'glass-surface-strong flex h-11 w-11 items-center justify-center rounded-full border text-brand-700 shadow-pop transition hover:scale-105 active:scale-95 dark:text-sky-300'

  return (
    <div className="fixed bottom-[calc(6.25rem_+_env(safe-area-inset-bottom))] right-3 z-30 flex flex-col gap-2 print:hidden md:bottom-6 md:right-6">
      {showUp && (
        <button
          type="button"
          className={btnCls}
          aria-label="အပေါ်ဆုံးသို့"
          title="အပေါ်ဆုံးသို့"
          onClick={() => window.scrollTo({ top: 0, behavior: 'smooth' })}
        >
          <ChevronUp className="h-5 w-5" strokeWidth={2.1} aria-hidden="true" />
        </button>
      )}
      {showDown && (
        <button
          type="button"
          className={btnCls}
          aria-label="အောက်ဆုံးသို့"
          title="အောက်ဆုံးသို့"
          onClick={() =>
            window.scrollTo({ top: document.documentElement.scrollHeight, behavior: 'smooth' })
          }
        >
          <ChevronDown className="h-5 w-5" strokeWidth={2.1} aria-hidden="true" />
        </button>
      )}
    </div>
  )
}
