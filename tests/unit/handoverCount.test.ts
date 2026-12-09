import { describe, expect, it } from 'vitest'
import {
  aggregateHandoverDayCash,
  buildDailyHandoverCsvRows,
  collectOtherReceivers,
  evaluateHandoverRow,
  initialReceivedInput,
  isPhysicalCashMethod,
  parseReceivedInput,
  selectHandoverEmployees,
  sortHandoverEmployees,
  summarizeHandoverTotals,
} from '../../src/lib/handoverCount'
import { toEnglish } from '../../src/lib/i18n'

describe('initialReceivedInput', () => {
  it('starts empty for unsaved handovers (blind count)', () => {
    expect(initialReceivedInput(null)).toBe('')
    expect(initialReceivedInput(undefined)).toBe('')
  })

  it('keeps saved received amount for existing handovers', () => {
    expect(initialReceivedInput(0)).toBe('0')
    expect(initialReceivedInput(320000)).toBe('320000')
  })
})

describe('parseReceivedInput', () => {
  it('returns null for blank or invalid strings rather than coercing blank to 0', () => {
    expect(parseReceivedInput('')).toBeNull()
    expect(parseReceivedInput('   ')).toBeNull()
    expect(parseReceivedInput('-100')).toBeNull()
    expect(parseReceivedInput('abc')).toBeNull()
  })

  it('parses valid non-negative numeric counts including explicit 0', () => {
    expect(parseReceivedInput('0')).toBe(0)
    expect(parseReceivedInput('320000')).toBe(320000)
  })
})

describe('evaluateHandoverRow (H-G true blind count)', () => {
  it('keeps expected hidden while unsaved and blank', () => {
    expect(evaluateHandoverRow('', 500000, false)).toEqual({
      hasInput: false,
      revealed: false,
      received: null,
      diff: null,
      status: 'uncounted',
    })
  })

  it('NEVER reveals expected or diff on typed-but-unsaved input (true blind count)', () => {
    expect(evaluateHandoverRow('1', 500000, false)).toEqual({
      hasInput: true,
      revealed: false,
      received: 1,
      diff: null,
      status: 'uncounted',
    })
    expect(evaluateHandoverRow('520000', 500000, false)).toEqual({
      hasInput: true,
      revealed: false,
      received: 520000,
      diff: null,
      status: 'uncounted',
    })
    expect(evaluateHandoverRow('0', 500000, false)).toEqual({
      hasInput: true,
      revealed: false,
      received: 0,
      diff: null,
      status: 'uncounted',
    })
  })

  it('reveals expected and match/short/over ONLY when saved', () => {
    expect(evaluateHandoverRow('300000', 300000, true)).toEqual({
      hasInput: true,
      revealed: true,
      received: 300000,
      diff: 0,
      status: 'match',
    })
    expect(evaluateHandoverRow('280000', 300000, true)).toEqual({
      hasInput: true,
      revealed: true,
      received: 280000,
      diff: -20000,
      status: 'short',
    })
    expect(evaluateHandoverRow('310000', 300000, true)).toEqual({
      hasInput: true,
      revealed: true,
      received: 310000,
      diff: 10000,
      status: 'over',
    })
  })
})

describe('summarizeHandoverTotals (H-G saved-only + H-O unhandedCount)', () => {
  it('excludes BOTH blank and typed-but-unsaved rows from totals while counting unhanded cash holders', () => {
    expect(
      summarizeHandoverTotals([
        { rawInput: '520000', expected: 500000, isSaved: false },
        { rawInput: '', expected: 200000, isSaved: false },
        { rawInput: '', expected: 0, isSaved: false },
      ]),
    ).toEqual({ exp: 0, rec: 0, diff: 0, counted: 0, total: 3, unhandedCount: 2 })

    expect(
      summarizeHandoverTotals([
        { rawInput: '520000', expected: 500000, isSaved: true },
        { rawInput: '100', expected: 200000, isSaved: false },
      ]),
    ).toEqual({ exp: 500000, rec: 520000, diff: 20000, counted: 1, total: 2, unhandedCount: 1 })
  })
})

describe('aggregateHandoverDayCash (H-I cash vs digital split + H-O breakdown)', () => {
  it('identifies physical cash methods canonically', () => {
    expect(isPhysicalCashMethod('cash')).toBe(true)
    expect(isPhysicalCashMethod(' Cash ')).toBe(true)
    expect(isPhysicalCashMethod('')).toBe(true)
    expect(isPhysicalCashMethod(null)).toBe(true)
    expect(isPhysicalCashMethod(undefined)).toBe(true)
    expect(isPhysicalCashMethod('kbzpay')).toBe(false)
    expect(isPhysicalCashMethod('wavepay')).toBe(false)
    expect(isPhysicalCashMethod('bank')).toBe(false)
  })

  it('excludes non-cash payments from expectedCash while tracking digitalByEmp and digitalTotal', () => {
    const res = aggregateHandoverDayCash(
      [
        { created_by: 'u1', received_by: null, amount_collected: 30000 },
        { created_by: 'u1', received_by: 'u2', amount_collected: 10000 },
      ],
      [
        { created_by: 'u1', received_by: 'u1', amount: 15000, method: 'cash' },
        { created_by: 'u1', received_by: 'u1', amount: 50000, method: 'kbzpay' },
        { created_by: 'u2', received_by: 'u2', amount: 25000, method: 'wavepay' },
        { created_by: null, received_by: null, amount: 40000, method: 'bank' },
      ],
    )
    expect(res.expectedCash.get('u1')).toBe(45000)
    expect(res.entryCashByEmp.get('u1')).toBe(30000)
    expect(res.payCashByEmp.get('u1')).toBe(15000)
    expect(res.digitalByEmp.get('u1')).toBe(50000)

    expect(res.expectedCash.get('u2')).toBe(10000)
    expect(res.digitalByEmp.get('u2')).toBe(25000)
    expect(res.digitalTotal).toBe(115000)
  })
})

describe('sortHandoverEmployees (H-O counter ordering)', () => {
  it('orders unhanded-with-cash first, then unsaved-zero, then saved (alphabetical inside)', () => {
    const emps = [
      { id: 'saved-a', name: 'A Saved', active: true },
      { id: 'zero-b', name: 'B Zero', active: true },
      { id: 'cash-z', name: 'Z Cash', active: true },
      { id: 'cash-a', name: 'A Cash', active: true },
      { id: 'zero-a', name: 'A Zero', active: true },
    ]
    const exp = new Map([
      ['cash-z', 5000],
      ['cash-a', 10000],
      ['saved-a', 20000],
    ])
    const savedIds = new Set(['saved-a'])
    expect(sortHandoverEmployees(emps, exp, savedIds).map((e) => e.id)).toEqual([
      'cash-a',
      'cash-z',
      'zero-a',
      'zero-b',
      'saved-a',
    ])
  })
})

describe('buildDailyHandoverCsvRows (H-N / H11)', () => {
  it('formats handover rows with employee, expected, received, signed diff, receiver, and note', () => {
    const names = new Map([
      ['u-owner', 'Ko Owner'],
      ['u-staff-b', 'Mg Ba'],
      ['u-staff-a', 'Mg Aung'],
    ])
    const rows = buildDailyHandoverCsvRows(
      [
        {
          employee_id: 'u-staff-b',
          expected: 50000,
          received: 48000,
          received_by: 'u-owner',
          note: 'short 2k',
        },
        {
          employee_id: 'u-staff-a',
          expected: 30000,
          received: 30000,
          received_by: 'u-owner',
          note: null,
        },
      ],
      names,
    )
    expect(rows).toEqual([
      {
        ဝန်ထမ်း: 'Mg Aung',
        မျှော်မှန်းငွေ: 30000,
        လက်ခံရငွေ: 30000,
        ကွာခြားချက်: 0,
        လက်ခံသူ: 'Ko Owner',
        မှတ်ချက်: '',
      },
      {
        ဝန်ထမ်း: 'Mg Ba',
        မျှော်မှန်းငွေ: 50000,
        လက်ခံရငွေ: 48000,
        ကွာခြားချက်: -2000,
        လက်ခံသူ: 'Ko Owner',
        မှတ်ချက်: 'short 2k',
      },
    ])
  })
})

describe('Package A + Pack H UI strings translate cleanly to English', () => {
  const MYANMAR = /[\u1000-\u109F]/
  const strings = [
    'မစစ်ရသေး',
    'ရေတွက်ရငွေ ထည့်ပါ',
    'လိုနေပါတယ် 20,000 ကျပ်',
    'ပိုနေပါတယ် 20,000 ကျပ်',
    'မျှော်မှန်းငွေ: 500,000 ကျပ်',
    'ကိုယ်တိုင် အပ်/လက်ခံ',
    'ကိုယ်တိုင် ပြင်၍ မရပါ — အခြား OM တစ်ဦး ပြင်ပေးရန်',
    '⚠️ သိမ်းထားစဉ် မျှော်မှန်းငွေ 50,000 ကျပ် — ယခု မှတ်တမ်းများ ပြောင်းလဲ၍ 80,000 ကျပ် ဖြစ်သွားပါပြီ',
    'ဒစ်ဂျစ်တယ် လက်ခံထားငွေ: 50,000 ကျပ် (ငွေသား အပ်ရန် မလို)',
    'ယနေ့ ဒစ်ဂျစ်တယ် စုစုပေါင်း: 100,000 ကျပ်',
    'ပြန်ညှိမည်',
    'မှတ်တမ်း (၁၄ ရက်)',
  ]
  for (const s of strings) {
    it(`translates "${s}" with no leftover Myanmar script`, () => {
      expect(MYANMAR.test(toEnglish(s))).toBe(false)
    })
  }
})

describe('collectOtherReceivers (Pack 2 M5 HandoverPage)', () => {
  const profiles = [
    { id: 'u-owner', name: 'Owner', role: 'owner', active: true },
    { id: 'u-staff1', name: 'Staff 1', role: 'staff', active: true },
    { id: 'u-staff-off', name: 'Staff Off', role: 'staff', active: false },
  ]

  it('collects Owner-received cash and deactivated-today staff outside active employee cards', () => {
    const expected = new Map([
      ['u-staff1', 500000],
      ['u-owner', 200000],
      ['u-staff-off', 350000],
    ])
    const employeeIds = new Set(['u-staff1'])
    expect(collectOtherReceivers(expected, employeeIds, profiles)).toEqual([
      { id: 'u-staff-off', name: 'Staff Off', amount: 350000, kind: 'inactive' },
      { id: 'u-owner', name: 'Owner', amount: 200000, kind: 'owner' },
    ])
  })

  it('ignores zero-expected holders and active employee card holders', () => {
    const expected = new Map([
      ['u-staff1', 500000],
      ['u-owner', 0],
    ])
    const employeeIds = new Set(['u-staff1'])
    expect(collectOtherReceivers(expected, employeeIds, profiles)).toEqual([])
  })

  it('falls back cleanly for an unknown holder id', () => {
    const expected = new Map([['u-ghost', 10000]])
    expect(collectOtherReceivers(expected, new Set(), profiles)).toEqual([
      { id: 'u-ghost', name: '—', amount: 10000, kind: 'other' },
    ])
  })
})

describe('selectHandoverEmployees (D3 option b + H-F saved-row role parity)', () => {
  const profiles = [
    { id: 'u-owner', name: 'Owner', role: 'owner', active: true },
    { id: 'u-owner-saved', name: 'Promoted Owner', role: 'owner', active: true },
    { id: 'u-co', name: 'Co-Owner', role: 'co_owner', active: true },
    { id: 'u-staff-on', name: 'Active Staff', role: 'staff', active: true },
    { id: 'u-staff-off-cash', name: 'Deactivated Cash Holder', role: 'staff', active: false },
    { id: 'u-staff-off-saved', name: 'Deactivated Saved Handover', role: 'staff', active: false },
    { id: 'u-staff-off-zero', name: 'Deactivated Idle', role: 'staff', active: false },
    { id: 'u-agent', name: 'Agent', role: 'agent', active: true },
  ]

  it('includes deactivated staff with cash/saved AND any existing saved row regardless of current role (H-F)', () => {
    const expected = new Map([
      ['u-owner', 250000],
      ['u-staff-off-cash', 90000],
      ['u-staff-off-zero', 0],
    ])
    const savedIds = new Set(['u-staff-off-saved', 'u-owner-saved'])
    const selected = selectHandoverEmployees(profiles, expected, savedIds)

    expect(selected).toEqual([
      { id: 'u-owner-saved', name: 'Promoted Owner', active: true },
      { id: 'u-co', name: 'Co-Owner', active: true },
      { id: 'u-staff-on', name: 'Active Staff', active: true },
      { id: 'u-staff-off-cash', name: 'Deactivated Cash Holder', active: false },
      { id: 'u-staff-off-saved', name: 'Deactivated Saved Handover', active: false },
    ])

    const other = collectOtherReceivers(
      expected,
      new Set(selected.map((e) => e.id)),
      profiles,
    )
    expect(other).toEqual([{ id: 'u-owner', name: 'Owner', amount: 250000, kind: 'owner' }])
  })
})
