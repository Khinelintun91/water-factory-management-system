import { canAccessRoute } from './roles'
import type { Role } from './types'

// ---------------------------------------------------------------------------
// Grouped Navigation Configuration — Phase 1.
// Shared by Desktop sidebar, Tablet icon rail, Phone floating pill dock,
// and Phone 2-column "မီနူး" sheet, filtered through canonical role gates.
// ---------------------------------------------------------------------------

export type NavGroupId = 'daily' | 'finance' | 'bottles' | 'admin'

export interface NavGroupDef {
  id: NavGroupId
  label: string
}

export interface NavItemDef {
  to: string
  label: string
  agentLabel?: string
  tabLabel: string
  agentTabLabel?: string
  group: NavGroupId
  roles: Role[]
  primaryOwnerOnly?: boolean
  badgeCls: string
}

export interface ResolvedNavItem extends NavItemDef {
  /** Resolved full label for the signed-in role (agent sees own-side wording). */
  displayLabel: string
  /** Resolved short 1-word label for the phone floating pill dock. */
  displayTabLabel: string
}

export interface ResolvedNavGroup {
  id: NavGroupId
  label: string
  items: ResolvedNavItem[]
}

export const NAV_GROUPS: NavGroupDef[] = [
  { id: 'daily', label: 'နေ့စဉ်လုပ်ငန်း' },
  { id: 'finance', label: 'ငွေစာရင်းနှင့် အစီရင်ခံစာ' },
  { id: 'bottles', label: 'ဗူးနှင့် ကိုယ်စားလှယ်' },
  { id: 'admin', label: 'စီမံခန့်ခွဲမှု' },
]

export const NAV_ITEMS: NavItemDef[] = [
  // 1. နေ့စဉ်လုပ်ငန်း
  {
    to: '/',
    label: 'ပင်မ',
    tabLabel: 'ပင်မ',
    group: 'daily',
    roles: ['owner', 'manager', 'staff', 'agent'],
    badgeCls: 'bg-sky-100/90 text-sky-700 dark:bg-sky-900/55 dark:text-sky-300',
  },
  {
    to: '/entries',
    label: 'ပို့ဆောင်မှုများ',
    tabLabel: 'ပို့ဆောင်',
    group: 'daily',
    roles: ['owner', 'manager', 'staff', 'agent'],
    badgeCls: 'bg-cyan-100/90 text-cyan-700 dark:bg-cyan-900/55 dark:text-cyan-300',
  },
  {
    to: '/payments',
    label: 'ငွေကောက်ခံမှုများ',
    agentLabel: 'ငွေပေးချေမှုများ',
    tabLabel: 'ငွေကောက်',
    agentTabLabel: 'ငွေပေး',
    group: 'daily',
    roles: ['owner', 'manager', 'staff', 'agent'],
    badgeCls: 'bg-emerald-100/90 text-emerald-700 dark:bg-emerald-900/55 dark:text-emerald-300',
  },
  {
    to: '/handover',
    label: 'ငွေလွှဲအပ်',
    tabLabel: 'ငွေလွှဲ',
    group: 'daily',
    roles: ['owner', 'manager'],
    badgeCls: 'bg-teal-100/90 text-teal-700 dark:bg-teal-900/55 dark:text-teal-300',
  },
  {
    to: '/expenses',
    label: 'အသုံးစရိတ်များ',
    tabLabel: 'စရိတ်',
    group: 'daily',
    roles: ['owner', 'manager'],
    badgeCls: 'bg-amber-100/90 text-amber-700 dark:bg-amber-900/55 dark:text-amber-300',
  },

  // 2. ငွေစာရင်းနှင့် အစီရင်ခံစာ
  {
    to: '/collections',
    label: 'ကောက်ခံမှုနှင့် ကြွေးစာရင်း',
    tabLabel: 'ကြွေး',
    group: 'finance',
    roles: ['owner', 'manager'],
    badgeCls: 'bg-orange-100/90 text-orange-700 dark:bg-orange-900/55 dark:text-orange-300',
  },
  {
    to: '/reports',
    label: 'အစီရင်ခံစာ',
    tabLabel: 'အစီရင်ခံစာ',
    group: 'finance',
    roles: ['owner', 'manager'],
    badgeCls: 'bg-indigo-100/90 text-indigo-700 dark:bg-indigo-900/55 dark:text-indigo-300',
  },
  {
    to: '/payroll',
    label: 'လစာ',
    tabLabel: 'လစာ',
    group: 'finance',
    roles: ['owner', 'manager'],
    badgeCls: 'bg-violet-100/90 text-violet-700 dark:bg-violet-900/55 dark:text-violet-300',
  },

  // 3. ဗူးနှင့် ကိုယ်စားလှယ်
  {
    to: '/agents',
    label: 'ကိုယ်စားလှယ်များ',
    tabLabel: 'ကိုယ်စားလှယ်',
    group: 'bottles',
    roles: ['owner', 'manager', 'staff'],
    badgeCls: 'bg-blue-100/90 text-blue-700 dark:bg-blue-900/55 dark:text-blue-300',
  },
  {
    to: '/inventory',
    label: 'ဗူးလက်ကျန်',
    tabLabel: 'ဗူး',
    group: 'bottles',
    roles: ['owner', 'manager'],
    badgeCls: 'bg-sky-100/90 text-sky-700 dark:bg-sky-900/55 dark:text-sky-300',
  },
  {
    to: '/agent-monitor',
    label: 'ဗူးစောင့်ကြည့်',
    tabLabel: 'စောင့်ကြည့်',
    group: 'bottles',
    roles: ['owner', 'manager'],
    badgeCls: 'bg-cyan-100/90 text-cyan-700 dark:bg-cyan-900/55 dark:text-cyan-300',
  },
  {
    to: '/disputes',
    label: 'အငြင်းပွားမှုများ',
    tabLabel: 'အငြင်းပွား',
    group: 'bottles',
    roles: ['owner', 'manager', 'agent'],
    badgeCls: 'bg-rose-100/90 text-rose-700 dark:bg-rose-900/55 dark:text-rose-300',
  },
  {
    to: '/my',
    label: 'ကျွန်ုပ်၏ စာရင်း',
    tabLabel: 'ကျွန်ုပ်',
    group: 'bottles',
    roles: ['agent'],
    badgeCls: 'bg-sky-100/90 text-sky-700 dark:bg-sky-900/55 dark:text-sky-300',
  },

  // 4. စီမံခန့်ခွဲမှု
  {
    to: '/data-quality',
    label: 'ဒေတာ စစ်ဆေးမှု',
    tabLabel: 'စစ်ဆေးမှု',
    group: 'admin',
    roles: ['owner', 'manager'],
    badgeCls: 'bg-emerald-100/90 text-emerald-700 dark:bg-emerald-900/55 dark:text-emerald-300',
  },
  {
    to: '/history',
    label: 'ပြောင်းလဲမှုမှတ်တမ်း',
    tabLabel: 'မှတ်တမ်း',
    group: 'admin',
    roles: ['owner', 'manager'],
    badgeCls: 'bg-slate-100/90 text-slate-700 dark:bg-slate-800/80 dark:text-slate-200',
  },
  {
    to: '/damage-items',
    label: 'ပျက်စီးမှု ဈေးနှုန်းများ',
    tabLabel: 'ဈေးနှုန်း',
    group: 'admin',
    roles: ['owner'],
    primaryOwnerOnly: true,
    badgeCls: 'bg-amber-100/90 text-amber-700 dark:bg-amber-900/55 dark:text-amber-300',
  },
  {
    to: '/users',
    label: 'အသုံးပြုသူများ',
    tabLabel: 'အသုံးပြုသူ',
    group: 'admin',
    roles: ['owner'],
    primaryOwnerOnly: true,
    badgeCls: 'bg-indigo-100/90 text-indigo-700 dark:bg-indigo-900/55 dark:text-indigo-300',
  },
  {
    to: '/settings',
    label: 'ဆက်တင်',
    tabLabel: 'ဆက်တင်',
    group: 'admin',
    roles: ['owner', 'manager', 'staff', 'agent'],
    badgeCls: 'bg-slate-100/90 text-slate-700 dark:bg-slate-800/80 dark:text-slate-200',
  },
]

export const TAB_PRIORITY = [
  '/',
  '/entries',
  '/agents',
  '/collections',
  '/payments',
  '/my',
  '/disputes',
] as const

/** Which nav item the current path belongs to (detail pages highlight
 *  their parent section, e.g. agent detail / close-out highlights Agents). */
export function isNavActive(to: string, pathname: string): boolean {
  if (to === '/') return pathname === '/'
  if (to === '/agents') return pathname.startsWith('/agents') || pathname.startsWith('/closeout')
  return pathname === to || pathname.startsWith(`${to}/`)
}

/** Filter NAV_ITEMS through canonical role access and resolve role-specific labels. */
export function getVisibleNavItems(
  auth: { roles: Role[]; isPrimaryOwner: boolean },
  primaryRole: Role,
): ResolvedNavItem[] {
  return NAV_ITEMS.filter((item) => canAccessRoute(item, auth)).map((item) => ({
    ...item,
    displayLabel: primaryRole === 'agent' && item.agentLabel ? item.agentLabel : item.label,
    displayTabLabel:
      primaryRole === 'agent' && item.agentTabLabel ? item.agentTabLabel : item.tabLabel,
  }))
}

/** Group visible nav items into the 4 canonical sections, omitting empty groups. */
export function getGroupedNav(
  auth: { roles: Role[]; isPrimaryOwner: boolean },
  primaryRole: Role,
): ResolvedNavGroup[] {
  const visible = getVisibleNavItems(auth, primaryRole)
  return NAV_GROUPS.map((g) => ({
    id: g.id,
    label: g.label,
    items: visible.filter((item) => item.group === g.id),
  })).filter((g) => g.items.length > 0)
}

/** Up to 4 primary destinations for the phone floating pill dock;
 *  the 5th slot is always the "မီနူး" sheet button. */
export function getPhoneTabs(visibleNav: ResolvedNavItem[]): ResolvedNavItem[] {
  const byPath = new Map(visibleNav.map((n) => [n.to, n]))
  const out: ResolvedNavItem[] = []
  for (const path of TAB_PRIORITY) {
    const match = byPath.get(path)
    if (match) out.push(match)
    if (out.length === 4) break
  }
  return out
}
