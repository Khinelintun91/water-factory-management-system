import { describe, expect, it } from 'vitest'
import { NAV_ICON_MAP, NAV_ICON_NAMES } from '../../src/components/icons'
import {
  NOTIFICATION_KIND_STYLE,
  splitNotificationBody,
} from '../../src/components/NotificationBell'
import {
  getGroupedNav,
  getPhoneTabs,
  getVisibleNavItems,
  isNavActive,
  NAV_GROUPS,
  NAV_ITEMS,
} from '../../src/lib/navConfig'
import { toEnglish } from '../../src/lib/i18n'

const MYANMAR_RE = /[\u1000-\u109F]/

describe('Phase 1 icon registry', () => {
  it('maps every nav route to an explicit, distinct icon with zero fallbacks', () => {
    const iconNames = new Set<string>()
    for (const item of NAV_ITEMS) {
      expect(NAV_ICON_MAP[item.to], `missing icon for ${item.to}`).toBeDefined()
      const name = NAV_ICON_NAMES[item.to]
      expect(name, `missing icon name for ${item.to}`).toBeTruthy()
      expect(iconNames.has(name), `duplicate icon ${name} on ${item.to}`).toBe(false)
      iconNames.add(name)
    }
    expect(iconNames.size).toBe(NAV_ITEMS.length)
  })

  it('matches the owner-specified unmistakable icon mapping', () => {
    expect(NAV_ICON_NAMES).toEqual({
      '/': 'Home',
      '/entries': 'Truck',
      '/payments': 'Banknote',
      '/agents': 'Store',
      '/collections': 'Wallet',
      '/inventory': 'WaterBottle20LIcon',
      '/agent-monitor': 'Eye',
      '/expenses': 'ReceiptText',
      '/payroll': 'HandCoins',
      '/reports': 'BarChart3',
      '/handover': 'ArrowLeftRight',
      '/data-quality': 'ShieldCheck',
      '/history': 'History',
      '/disputes': 'MessageSquareWarning',
      '/damage-items': 'Tag',
      '/users': 'UserCog',
      '/my': 'CircleUser',
      '/settings': 'Settings',
    })
  })

  it('uses Lucide icon components (no raw emojis) for all 18 notification kinds', () => {
    const kinds = Object.keys(NOTIFICATION_KIND_STYLE)
    expect(kinds).toHaveLength(18)
    for (const kind of kinds) {
      const style = NOTIFICATION_KIND_STYLE[kind]
      expect(style.Icon).toBeDefined()
      expect(typeof style.Icon === 'function' || typeof style.Icon === 'object').toBe(true)
      expect(style.chip).toBeTruthy()
    }
  })
})

describe('Phase 1 grouped navigation & role gates', () => {
  it('organizes all 18 routes into the exact 4 groups', () => {
    expect(NAV_GROUPS.map((g) => g.label)).toEqual([
      'နေ့စဉ်လုပ်ငန်း',
      'ငွေစာရင်းနှင့် အစီရင်ခံစာ',
      'ဗူးနှင့် ကိုယ်စားလှယ်',
      'စီမံခန့်ခွဲမှု',
    ])
    const byGroup = Object.fromEntries(
      NAV_GROUPS.map((g) => [g.id, NAV_ITEMS.filter((i) => i.group === g.id).map((i) => i.to)]),
    )
    expect(byGroup).toEqual({
      daily: ['/', '/entries', '/payments', '/handover', '/expenses'],
      finance: ['/collections', '/reports', '/payroll'],
      bottles: ['/agents', '/inventory', '/agent-monitor', '/disputes', '/my'],
      admin: ['/data-quality', '/history', '/damage-items', '/users', '/settings'],
    })
  })

  it('shows primary owner all 4 groups including owner-only routes and excluding /my', () => {
    const groups = getGroupedNav({ roles: ['owner'], isPrimaryOwner: true }, 'owner')
    expect(groups.map((g) => g.id)).toEqual(['daily', 'finance', 'bottles', 'admin'])
    const paths = groups.flatMap((g) => g.items.map((i) => i.to))
    expect(paths).toContain('/users')
    expect(paths).toContain('/damage-items')
    expect(paths).not.toContain('/my')
  })

  it('hides primary-owner-only routes from manager', () => {
    const groups = getGroupedNav({ roles: ['manager'], isPrimaryOwner: false }, 'manager')
    expect(groups.map((g) => g.id)).toEqual(['daily', 'finance', 'bottles', 'admin'])
    const paths = groups.flatMap((g) => g.items.map((i) => i.to))
    expect(paths).not.toContain('/users')
    expect(paths).not.toContain('/damage-items')
    expect(paths).not.toContain('/my')
  })

  it('omits empty groups for staff and keeps settings accessible', () => {
    const groups = getGroupedNav({ roles: ['staff'], isPrimaryOwner: false }, 'staff')
    expect(groups.map((g) => g.id)).toEqual(['daily', 'bottles', 'admin'])
    expect(groups.flatMap((g) => g.items.map((i) => i.to))).toEqual([
      '/',
      '/entries',
      '/payments',
      '/agents',
      '/settings',
    ])
  })

  it('omits empty groups for agent and resolves agent-side payment labels', () => {
    const groups = getGroupedNav({ roles: ['agent'], isPrimaryOwner: false }, 'agent')
    expect(groups.map((g) => g.id)).toEqual(['daily', 'bottles', 'admin'])
    const payments = groups
      .flatMap((g) => g.items)
      .find((i) => i.to === '/payments')
    expect(payments?.displayLabel).toBe('ငွေပေးချေမှုများ')
    expect(payments?.displayTabLabel).toBe('ငွေပေး')
  })
})

describe('Phase 1 phone floating pill dock tabs', () => {
  it('picks concise 1-word tabs for owner/manager', () => {
    const visible = getVisibleNavItems({ roles: ['owner'], isPrimaryOwner: true }, 'owner')
    const tabs = getPhoneTabs(visible)
    expect(tabs.map((t) => t.to)).toEqual(['/', '/entries', '/agents', '/collections'])
    expect(tabs.map((t) => t.displayTabLabel)).toEqual([
      'ပင်မ',
      'ပို့ဆောင်',
      'ဆိုင်',
      'ကြွေး',
    ])
  })

  it('picks concise 1-word tabs for staff', () => {
    const visible = getVisibleNavItems({ roles: ['staff'], isPrimaryOwner: false }, 'staff')
    const tabs = getPhoneTabs(visible)
    expect(tabs.map((t) => t.to)).toEqual(['/', '/entries', '/agents', '/payments'])
    expect(tabs.map((t) => t.displayTabLabel)).toEqual([
      'ပင်မ',
      'ပို့ဆောင်',
      'ဆိုင်',
      'ငွေကောက်',
    ])
  })

  it('picks concise 1-word tabs for agent', () => {
    const visible = getVisibleNavItems({ roles: ['agent'], isPrimaryOwner: false }, 'agent')
    const tabs = getPhoneTabs(visible)
    expect(tabs.map((t) => t.to)).toEqual(['/', '/entries', '/payments', '/my'])
    expect(tabs.map((t) => t.displayTabLabel)).toEqual(['ပင်မ', 'ပို့ဆောင်', 'ငွေပေး', 'ကျွန်ုပ်'])
  })

  it('highlights parent nav sections on detail and close-out routes', () => {
    expect(isNavActive('/', '/')).toBe(true)
    expect(isNavActive('/', '/entries')).toBe(false)
    expect(isNavActive('/agents', '/agents/123')).toBe(true)
    expect(isNavActive('/agents', '/closeout/123')).toBe(true)
    expect(isNavActive('/reports', '/reports')).toBe(true)
  })
})

describe('Phase 1 i18n coverage for all nav and shell labels', () => {
  it('translates every group, nav, tab, menu, and sign-out string with zero remaining Myanmar chars', () => {
    const strings = new Set<string>([
      'မီနူး',
      'အကောင့်မှ ထွက်ရန်',
      'အကောင့်',
      'ပိတ်ထားသော လ',
      ...NAV_GROUPS.map((g) => g.label),
      ...NAV_ITEMS.flatMap((i) => [
        i.label,
        i.tabLabel,
        ...(i.agentLabel ? [i.agentLabel] : []),
        ...(i.agentTabLabel ? [i.agentTabLabel] : []),
      ]),
    ])

    for (const s of strings) {
      const translated = toEnglish(s)
      expect(MYANMAR_RE.test(translated), `untranslated Myanmar in "${s}" -> "${translated}"`).toBe(
        false,
      )
    }
  })
})

describe('Notification sheet helpers & i18n', () => {
  it('splits pipe-delimited digest bodies into trimmed non-empty parts', () => {
    expect(splitNotificationBody('')).toEqual([])
    expect(splitNotificationBody('   ')).toEqual([])
    expect(splitNotificationBody('ပို့ဗူး ၁၀ ဗူး')).toEqual(['ပို့ဗူး ၁၀ ဗူး'])
    expect(
      splitNotificationBody('ပို့ ၁၂၀ ဗူး | ကောက်ခံ ၂၄၀,၀၀၀ ကျပ် |  | စရိတ် ၁၅,၀၀၀ ကျပ်'),
    ).toEqual(['ပို့ ၁၂၀ ဗူး', 'ကောက်ခံ ၂၄၀,၀၀၀ ကျပ်', 'စရိတ် ၁၅,၀၀၀ ကျပ်'])
  })

  it('translates all notification sheet labels with zero remaining Myanmar chars', () => {
    const labels = [
      'အသိပေးချက်များ',
      'အားလုံး ဖတ်ပြီး',
      'ပိတ်မည်',
      'အသိပေးချက် စစ်ရန်',
      'အားလုံး (12)',
      'မဖတ်ရသေး (3)',
      'မဖတ်ရသေးသော အသိပေးချက် မရှိပါ',
      'အသိပေးချက် မရှိသေးပါ',
      'အရေးကြီး',
    ]
    for (const s of labels) {
      const translated = toEnglish(s)
      expect(MYANMAR_RE.test(translated), `untranslated Myanmar in "${s}" -> "${translated}"`).toBe(
        false,
      )
    }
  })
})
