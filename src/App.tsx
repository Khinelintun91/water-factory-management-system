import { useEffect, useState, type ReactNode } from 'react'
import { Link, Navigate, Route, Routes, useLocation } from 'react-router-dom'
import { LogOut, X } from 'lucide-react'
import { useAuth } from './context/AuthContext'
import { supabase } from './lib/supabase'
import { personName, ROLE_LABELS, type Role } from './lib/types'
import LoginPage from './pages/LoginPage'
import HomePage from './pages/HomePage'
import AgentsPage from './pages/AgentsPage'
import AgentDetailPage from './pages/AgentDetailPage'
import CloseoutPage from './pages/CloseoutPage'
import EntriesPage from './pages/EntriesPage'
import PaymentsPage from './pages/PaymentsPage'
import CollectionsPage from './pages/CollectionsPage'
import InventoryPage from './pages/InventoryPage'
import AgentMonitorPage from './pages/AgentMonitorPage'
import ExpensesPage from './pages/ExpensesPage'
import HistoryPage from './pages/HistoryPage'
import UsersPage from './pages/UsersPage'
import MyPage from './pages/MyPage'
import DisputesPage from './pages/DisputesPage'
import PayrollPage from './pages/PayrollPage'
import ReportsPage from './pages/ReportsPage'
import HandoverPage from './pages/HandoverPage'
import DataQualityPage from './pages/DataQualityPage'
import DamageItemsPage from './pages/DamageItemsPage'
import SettingsPage from './pages/SettingsPage'
import NotificationBell from './components/NotificationBell'
import ThemeToggle from './components/ThemeToggle'
import ScrollNav from './components/ScrollNav'
import { DropIcon, ICON_STROKE, MoreIcon, NavIcon } from './components/icons'
import { Card, LoadingState, PrimaryButton, SecondaryButton } from './components/ui'
import { applyStoredTheme } from './lib/theme'
import { applyLanguage } from './lib/i18n'
import { FACTORY_NAME_EVENT } from './lib/settings'
import { canAccessRoute } from './lib/roles'
import {
  getGroupedNav,
  getPhoneTabs,
  getVisibleNavItems,
  isNavActive,
} from './lib/navConfig'

applyStoredTheme()
applyLanguage()

function useFactoryName(): string {
  const [name, setName] = useState('ရေသန့်စက်ရုံ')
  useEffect(() => {
    let active = true
    supabase
      .from('app_settings')
      .select('value')
      .eq('key', 'factory_name')
      .maybeSingle()
      .then(({ data }) => {
        if (!active) return
        const v = (data as { value: unknown } | null)?.value
        if (typeof v === 'string' && v.trim()) setName(v.trim())
      })
    const onChanged = (e: Event) => {
      const next = (e as CustomEvent<unknown>).detail
      if (typeof next === 'string' && next.trim()) setName(next.trim())
    }
    window.addEventListener(FACTORY_NAME_EVENT, onChanged)
    return () => {
      active = false
      window.removeEventListener(FACTORY_NAME_EVENT, onChanged)
    }
  }, [])
  return name
}

/** Route-level role gate (defense in depth; RLS remains the real boundary).
 *  Uses canonical primary-role permissions (primaryOwnerOnly matches DB
 *  `app_role() = 'owner'`). */
function Guard({
  roles: allowed,
  primaryOwnerOnly,
  children,
}: {
  roles: string[]
  primaryOwnerOnly?: boolean
  children: ReactNode
}) {
  const { profile, roles, isPrimaryOwner } = useAuth()
  if (!profile) return null
  return canAccessRoute(
    { roles: allowed, primaryOwnerOnly },
    { roles: roles as never, isPrimaryOwner },
  ) ? (
    <>{children}</>
  ) : (
    <Navigate to="/" replace />
  )
}

export default function App() {
  const {
    loading,
    configured,
    session,
    profile,
    profileStatus,
    roles,
    isPrimaryOwner,
    signOut,
    refreshProfile,
  } = useAuth()
  const factoryName = useFactoryName()
  const location = useLocation()
  const [menuOpen, setMenuOpen] = useState(false)

  // The phone "မီနူး" sheet closes whenever the route changes / on Escape.
  useEffect(() => {
    setMenuOpen(false)
  }, [location.pathname])
  useEffect(() => {
    if (!menuOpen) return
    function onKey(e: KeyboardEvent) {
      if (e.key === 'Escape') setMenuOpen(false)
    }
    document.addEventListener('keydown', onKey)
    return () => document.removeEventListener('keydown', onKey)
  }, [menuOpen])

  if (!configured) {
    return (
      <div className="mx-auto max-w-md p-6 text-center">
        <h1 className="text-xl font-bold">စနစ် မပြင်ဆင်ရသေးပါ</h1>
        <p className="mt-2 text-sm opacity-80">
          Supabase URL နှင့် publishable key သတ်မှတ်ရန် လိုအပ်ပါတယ် (.env.example ကို ကြည့်ပါ)။
        </p>
      </div>
    )
  }

  if (loading) {
    return (
      <div className="grid min-h-dvh place-items-center p-6">
        <LoadingState />
      </div>
    )
  }

  if (!session) {
    return <LoginPage factoryName={factoryName} />
  }

  if (!profile) {
    if (profileStatus === 'error') {
      // Signed in, but the profile load failed on every attempt — a
      // connection problem, NOT a missing account. Offer a retry that
      // re-runs the load (plus sign-out).
      return (
        <div className="grid min-h-dvh place-items-center p-6">
          <Card className="w-full max-w-md text-center">
            <h1 className="text-lg font-bold">ချိတ်ဆက်မှု ပြဿနာ ရှိပါတယ်</h1>
            <p className="mt-2 text-sm text-slate-600 dark:text-sky-200/80">
              အင်တာနက် ချိတ်ဆက်မှုကို စစ်ဆေးပြီး ပြန်ကြိုးစား ကြည့်ပါ
            </p>
            <PrimaryButton onClick={refreshProfile} className="mt-4 w-full">
              ပြန်ကြိုးစားရန်
            </PrimaryButton>
            <SecondaryButton onClick={signOut} className="mt-3 w-full">
              အကောင့်မှ ထွက်ရန်
            </SecondaryButton>
          </Card>
        </div>
      )
    }
    if (profileStatus === 'missing') {
      // Signed in, and the profile load SUCCEEDED with no row — the
      // account genuinely has no profile. Falling back to the login form
      // would dead-end (submitting it changes nothing), so show a plain
      // notice with a working sign-out instead.
      return (
        <div className="grid min-h-dvh place-items-center p-6">
          <Card className="w-full max-w-md text-center">
            <h1 className="text-lg font-bold">အကောင့် မှတ်တမ်း မတွေ့ပါ</h1>
            <p className="mt-2 text-sm text-slate-600 dark:text-sky-200/80">
              ဒီအကောင့်အတွက် အသုံးပြုသူ မှတ်တမ်း မရှိသေးပါ — ပိုင်ရှင်ကို ဆက်သွယ်ပါ
            </p>
            <PrimaryButton onClick={signOut} className="mt-4 w-full">
              အကောင့်မှ ထွက်ရန်
            </PrimaryButton>
          </Card>
        </div>
      )
    }
    // Profile still loading — spinner, same as the initial app load.
    return (
      <div className="grid min-h-dvh place-items-center p-6">
        <LoadingState />
      </div>
    )
  }

  const authInfo = { roles: roles as Role[], isPrimaryOwner }
  const visibleNav = getVisibleNavItems(authInfo, profile.role)
  const groupedNav = getGroupedNav(authInfo, profile.role)
  const tabs = getPhoneTabs(visibleNav)
  const menuActive =
    !tabs.some((t) => isNavActive(t.to, location.pathname)) &&
    visibleNav.some((n) => isNavActive(n.to, location.pathname))

  const tabItemCls = (active: boolean) =>
    `flex min-h-[54px] flex-col items-center justify-center gap-1 rounded-full px-1 py-1.5 text-center transition active:scale-95 ${
      active
        ? 'bg-brand-500/15 font-semibold text-brand-700 dark:bg-sky-400/20 dark:text-sky-300'
        : 'text-slate-600 hover:text-brand-700 dark:text-sky-200/75 dark:hover:text-sky-100'
    }`

  return (
    <div className="min-h-dvh">
      {/* Tablet icon rail (768–1023px) / desktop grouped sidebar (>=1024px). */}
      <aside className="glass-surface-strong fixed inset-y-0 left-0 z-30 hidden w-[76px] flex-col border-r md:flex lg:w-64 print:hidden">
        <div className="flex items-center justify-center gap-2.5 px-3 pb-3 pt-4 lg:justify-start lg:px-5">
          <span className="brand-gradient flex h-10 w-10 shrink-0 items-center justify-center rounded-2xl text-white shadow-md shadow-sky-500/30">
            <DropIcon className="h-5 w-5" />
          </span>
          <span className="hidden min-w-0 lg:block">
            <span className="block truncate py-0.5 font-bold leading-[1.85] text-[#0c2338] dark:text-sky-50">
              {factoryName}
            </span>
            <span className="block text-xs text-slate-500 dark:text-sky-200/70">
              စီမံခန့်ခွဲမှုစနစ်
            </span>
          </span>
        </div>

        <nav
          className="flex-1 space-y-4 overflow-y-auto px-2 py-2 lg:px-3"
          aria-label="မီနူး"
        >
          {groupedNav.map((group, groupIdx) => (
            <div
              key={group.id}
              className={
                groupIdx > 0
                  ? 'border-t border-slate-200/70 pt-3 dark:border-sky-300/15 lg:border-t-0 lg:pt-0'
                  : ''
              }
            >
              <div className="mb-1.5 hidden px-3 text-xs font-semibold text-slate-500 dark:text-sky-300/65 lg:block">
                {group.label}
              </div>
              <div className="space-y-1">
                {group.items.map((n) => {
                  const active = isNavActive(n.to, location.pathname)
                  return (
                    <Link
                      key={n.to}
                      to={n.to}
                      title={n.displayLabel}
                      aria-current={active ? 'page' : undefined}
                      className={`flex min-h-[44px] flex-col items-center justify-center gap-1 rounded-xl px-1 py-2 text-center transition lg:flex-row lg:justify-start lg:gap-3 lg:px-3.5 lg:text-left ${
                        active
                          ? 'brand-gradient font-semibold text-white shadow-sm shadow-brand-600/25'
                          : 'text-slate-700 hover:bg-sky-50/90 hover:text-brand-700 dark:text-sky-100/85 dark:hover:bg-sky-900/40 dark:hover:text-white'
                      }`}
                    >
                      <NavIcon to={n.to} className="h-5 w-5 shrink-0" />
                      <span className="min-w-0 text-[11px] leading-[1.9] lg:hidden">
                        {n.displayTabLabel}
                      </span>
                      <span className="hidden min-w-0 truncate text-sm leading-[1.8] lg:inline">
                        {n.displayLabel}
                      </span>
                    </Link>
                  )
                })}
              </div>
            </div>
          ))}
        </nav>

        {/* Dedicated sidebar sign-out footer (keeps header clean & prevents accidental taps). */}
        <div className="border-t border-slate-200/80 p-2 dark:border-sky-300/15 lg:p-3">
          <button
            type="button"
            onClick={signOut}
            aria-label="အကောင့်မှ ထွက်ရန်"
            title="အကောင့်မှ ထွက်ရန်"
            className="flex min-h-[44px] w-full items-center justify-center gap-2.5 rounded-xl border border-slate-200/80 bg-white/70 px-2 py-2 text-sm font-semibold text-slate-700 transition hover:border-red-200 hover:bg-red-50/80 hover:text-red-700 active:scale-[0.98] dark:border-sky-300/15 dark:bg-slate-900/50 dark:text-sky-100 dark:hover:border-red-500/35 dark:hover:bg-red-950/45 dark:hover:text-red-300 lg:justify-start lg:px-3.5"
          >
            <LogOut className="h-5 w-5 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
            <span className="hidden lg:inline">အကောင့်မှ ထွက်ရန်</span>
          </button>
        </div>
      </aside>

      <div className="flex min-h-dvh flex-col md:pl-[76px] lg:pl-64">
        {/* Clean sticky Liquid Glass header: identity + bell + theme toggle (no sign-out clutter). */}
        <header className="glass-surface-strong sticky top-0 z-20 border-b print:hidden">
          <div className="mx-auto flex w-full max-w-2xl items-center justify-between gap-2 px-4 py-2.5 md:max-w-3xl lg:max-w-6xl lg:px-6">
            <div className="flex min-w-0 items-center gap-2.5">
              <span className="brand-gradient flex h-9 w-9 shrink-0 items-center justify-center rounded-xl text-white shadow-sm shadow-sky-500/30 md:hidden">
                <DropIcon className="h-5 w-5" />
              </span>
              <div className="min-w-0">
                <div className="truncate py-0.5 font-bold leading-[1.85] text-[#0c2338] dark:text-sky-50 lg:hidden">
                  {factoryName}
                </div>
                <div className="truncate text-xs font-medium text-slate-600 dark:text-sky-200/80 lg:text-sm">
                  {personName(profile)} · {ROLE_LABELS[profile.role]}
                </div>
              </div>
            </div>
            <div className="flex shrink-0 items-center gap-2">
              <NotificationBell />
              <ThemeToggle />
            </div>
          </div>
        </header>

        <main className="mx-auto w-full max-w-2xl flex-1 px-4 pb-[calc(6.75rem_+_env(safe-area-inset-bottom))] pt-4 md:max-w-3xl md:pb-10 lg:max-w-6xl lg:px-6 lg:pt-6">
          <Routes>
            <Route path="/" element={<HomePage />} />
            <Route
              path="/entries"
              element={
                <Guard roles={['owner', 'manager', 'staff', 'agent']}>
                  <EntriesPage />
                </Guard>
              }
            />
            <Route
              path="/payments"
              element={
                <Guard roles={['owner', 'manager', 'staff', 'agent']}>
                  <PaymentsPage />
                </Guard>
              }
            />
            <Route
              path="/agents"
              element={
                <Guard roles={['owner', 'manager', 'staff']}>
                  <AgentsPage />
                </Guard>
              }
            />
            <Route
              path="/agents/:id"
              element={
                <Guard roles={['owner', 'manager']}>
                  <AgentDetailPage />
                </Guard>
              }
            />
            <Route
              path="/closeout/:id"
              element={
                <Guard roles={['owner', 'manager']}>
                  <CloseoutPage />
                </Guard>
              }
            />
            <Route
              path="/collections"
              element={
                <Guard roles={['owner', 'manager']}>
                  <CollectionsPage />
                </Guard>
              }
            />
            <Route
              path="/inventory"
              element={
                <Guard roles={['owner', 'manager']}>
                  <InventoryPage />
                </Guard>
              }
            />
            <Route
              path="/agent-monitor"
              element={
                <Guard roles={['owner', 'manager']}>
                  <AgentMonitorPage />
                </Guard>
              }
            />
            <Route
              path="/expenses"
              element={
                <Guard roles={['owner', 'manager']}>
                  <ExpensesPage />
                </Guard>
              }
            />
            <Route
              path="/payroll"
              element={
                <Guard roles={['owner', 'manager']}>
                  <PayrollPage />
                </Guard>
              }
            />
            <Route
              path="/reports"
              element={
                <Guard roles={['owner', 'manager']}>
                  <ReportsPage />
                </Guard>
              }
            />
            <Route
              path="/handover"
              element={
                <Guard roles={['owner', 'manager']}>
                  <HandoverPage />
                </Guard>
              }
            />
            <Route
              path="/data-quality"
              element={
                <Guard roles={['owner', 'manager']}>
                  <DataQualityPage />
                </Guard>
              }
            />
            <Route
              path="/history"
              element={
                <Guard roles={['owner', 'manager']}>
                  <HistoryPage />
                </Guard>
              }
            />
            <Route
              path="/disputes"
              element={
                <Guard roles={['owner', 'manager', 'agent']}>
                  <DisputesPage />
                </Guard>
              }
            />
            <Route
              path="/damage-items"
              element={
                <Guard roles={['owner']} primaryOwnerOnly>
                  <DamageItemsPage />
                </Guard>
              }
            />
            <Route
              path="/users"
              element={
                <Guard roles={['owner']} primaryOwnerOnly>
                  <UsersPage />
                </Guard>
              }
            />
            <Route
              path="/my"
              element={
                <Guard roles={['agent']}>
                  <MyPage />
                </Guard>
              }
            />
            <Route path="/settings" element={<SettingsPage />} />
            <Route path="*" element={<Navigate to="/" replace />} />
          </Routes>
        </main>

        <ScrollNav />
      </div>

      {/* Phone floating Liquid Glass pill dock: 4 concise role tabs + မီနူး. */}
      <nav
        className="fixed inset-x-3 bottom-[max(0.75rem,env(safe-area-inset-bottom))] z-30 md:hidden print:hidden"
        aria-label="မီနူး"
      >
        <div
          className="glass-surface-strong mx-auto grid max-w-md rounded-full border px-1.5 py-1 shadow-pill"
          style={{ gridTemplateColumns: `repeat(${tabs.length + 1}, minmax(0, 1fr))` }}
        >
          {tabs.map((t) => {
            const active = isNavActive(t.to, location.pathname)
            return (
              <Link
                key={t.to}
                to={t.to}
                aria-current={active ? 'page' : undefined}
                className={tabItemCls(active)}
              >
                <NavIcon to={t.to} className="h-5 w-5 shrink-0" />
                <span className="phone-nav-label">{t.displayTabLabel}</span>
              </Link>
            )
          })}
          <button
            type="button"
            onClick={() => setMenuOpen(true)}
            aria-expanded={menuOpen}
            className={tabItemCls(menuActive || menuOpen)}
          >
            <MoreIcon className="h-5 w-5 shrink-0" />
            <span className="phone-nav-label">မီနူး</span>
          </button>
        </div>
      </nav>

      {/* Phone "မီနူး" sheet: grouped 2-column Liquid Glass tiles + sign-out footer. */}
      {menuOpen && (
        <div
          className="fixed inset-0 z-40 md:hidden print:hidden"
          role="dialog"
          aria-modal="true"
          aria-label="မီနူး"
        >
          <button
            type="button"
            aria-label="ပိတ်ရန်"
            onClick={() => setMenuOpen(false)}
            className="absolute inset-0 h-full w-full bg-slate-950/45 backdrop-blur-[2px]"
          />
          <div className="glass-surface-strong absolute inset-x-0 bottom-0 flex max-h-[85dvh] flex-col rounded-t-3xl border-t p-4 pb-[calc(1rem_+_env(safe-area-inset-bottom))] shadow-pop">
            <div className="mx-auto mb-3 h-1.5 w-11 shrink-0 rounded-full bg-slate-300/90 dark:bg-sky-300/25" />
            <div className="mb-3 flex shrink-0 items-center justify-between gap-2">
              <div className="min-w-0">
                <div className="text-base font-bold text-[#0c2338] dark:text-sky-50">မီနူး</div>
                <div className="truncate text-xs text-slate-600 dark:text-sky-200/75">
                  {personName(profile)} · {ROLE_LABELS[profile.role]}
                </div>
              </div>
              <button
                type="button"
                onClick={() => setMenuOpen(false)}
                aria-label="ပိတ်ရန်"
                className="flex h-11 w-11 shrink-0 items-center justify-center rounded-full border border-slate-200/90 bg-white/80 text-slate-700 transition hover:bg-white active:scale-95 dark:border-sky-300/20 dark:bg-slate-900/70 dark:text-sky-100"
              >
                <X className="h-5 w-5" strokeWidth={ICON_STROKE} aria-hidden="true" />
              </button>
            </div>

            <div className="flex-1 space-y-4 overflow-y-auto overscroll-contain pb-2">
              {groupedNav.map((group) => (
                <section key={group.id}>
                  <h2 className="mb-2 px-1 text-xs font-semibold text-slate-600 dark:text-sky-300/75">
                    {group.label}
                  </h2>
                  <div className="grid grid-cols-2 gap-2.5">
                    {group.items.map((n) => {
                      const active = isNavActive(n.to, location.pathname)
                      return (
                        <Link
                          key={n.to}
                          to={n.to}
                          aria-current={active ? 'page' : undefined}
                          onClick={() => setMenuOpen(false)}
                          className={`flex min-h-[56px] items-center gap-2.5 rounded-2xl border px-3 py-2.5 text-left transition active:scale-[0.98] ${
                            active
                              ? 'glass-brand border-brand-500/70 font-semibold text-brand-800 dark:border-sky-400/50 dark:text-sky-100'
                              : 'border-slate-200/80 bg-white/75 text-[#0c2338] hover:bg-white dark:border-sky-300/15 dark:bg-slate-900/55 dark:text-sky-50 dark:hover:bg-slate-800/75'
                          }`}
                        >
                          <span
                            className={`flex h-9 w-9 shrink-0 items-center justify-center rounded-xl ${
                              active
                                ? 'brand-gradient text-white shadow-sm shadow-sky-500/30'
                                : n.badgeCls
                            }`}
                          >
                            <NavIcon to={n.to} className="h-5 w-5" />
                          </span>
                          <span className="min-w-0 flex-1 text-xs font-medium leading-[1.85]">
                            {n.displayLabel}
                          </span>
                        </Link>
                      )
                    })}
                  </div>
                </section>
              ))}
            </div>

            <div className="mt-3 shrink-0 border-t border-slate-200/80 pt-3 dark:border-sky-300/15">
              <button
                type="button"
                onClick={() => {
                  setMenuOpen(false)
                  signOut()
                }}
                className="flex min-h-[46px] w-full items-center justify-center gap-2 rounded-2xl border border-red-200/90 bg-red-50/85 px-4 py-2.5 text-sm font-semibold text-red-700 transition hover:bg-red-100/90 active:scale-[0.98] dark:border-red-500/35 dark:bg-red-950/50 dark:text-red-300 dark:hover:bg-red-950/70"
              >
                <LogOut className="h-5 w-5 shrink-0" strokeWidth={ICON_STROKE} aria-hidden="true" />
                <span>အကောင့်မှ ထွက်ရန်</span>
              </button>
            </div>
          </div>
        </div>
      )}
    </div>
  )
}
