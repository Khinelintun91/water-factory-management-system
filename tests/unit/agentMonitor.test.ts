import { describe, expect, it } from 'vitest'
import {
  capacityChip,
  colourLabel,
  daysSinceDateYmd,
  depositBarPct,
  filterMonitorRows,
  parseMonitorRows,
  parsePausedHolders,
  silenceChip,
  sortMonitorRows,
  summarizeMonitorCounts,
  summarizeSilenceAlerts,
  totalHeldWithPaused,
  type AgentMonitorRow,
} from '../../src/lib/agentMonitor'
import { friendlyError, NO_PERMISSION } from '../../src/lib/friendlyError'

function makeRow(overrides: Partial<AgentMonitorRow>): AgentMonitorRow {
  return {
    agent_id: 'a-1',
    code: '01',
    name: 'Agent One',
    active: true,
    first_entry_date: '2026-01-01',
    age_days: 120,
    held: 100,
    dep_bottles: 200,
    capacity_pct: 0.5,
    d_28: 900,
    h_floor: 100,
    s_drift: 100,
    s_float: 100,
    s_quiet: 100,
    eff_pct: 100,
    colour: 'GREEN',
    driver: '',
    days_quiet: 1,
    last_return_date: '2026-11-28',
    clean_buckets: 4,
    weeks: [],
    paused_holding: [],
    total_delivered: 3000,
    total_returned: 2900,
    op_days_silent: 0,
    del_gap_28: 1,
    silence_level: 'NONE',
    silence_text: '',
    ...overrides,
  }
}

describe('agentMonitor helpers', () => {
  it('sorts URGENT silence first (op_days_silent desc), then RED -> YELLOW -> GREY -> GREEN while WATCH keeps colour order', () => {
    const rows: AgentMonitorRow[] = [
      makeRow({ agent_id: 'g2', code: '08', colour: 'GREEN', eff_pct: 100 }),
      makeRow({
        agent_id: 'g_watch',
        code: '11',
        colour: 'GREEN',
        eff_pct: 95,
        op_days_silent: 5,
        silence_level: 'WATCH',
        silence_text: 'ရေမယူ/ဗူးမအပ်တာ 5 ရက်',
      }),
      makeRow({ agent_id: 'y2', code: '05', colour: 'YELLOW', eff_pct: 76 }),
      makeRow({ agent_id: 'gr2', code: '09', colour: 'GREY', eff_pct: null }),
      makeRow({ agent_id: 'r2', code: '04', colour: 'RED', eff_pct: 40 }),
      makeRow({
        agent_id: 'urg_green_7',
        code: '12',
        colour: 'GREEN',
        eff_pct: 100,
        op_days_silent: 7,
        silence_level: 'URGENT',
        silence_text: 'ရေမယူ/ဗူးမအပ်တာ 7 ရက်',
      }),
      makeRow({
        agent_id: 'urg_green_10',
        code: '13',
        colour: 'GREEN',
        eff_pct: 100,
        op_days_silent: 10,
        silence_level: 'URGENT',
        silence_text: 'ရေမယူ/ဗူးမအပ်တာ 10 ရက်',
      }),
      makeRow({ agent_id: 'g1', code: '07', colour: 'GREEN', eff_pct: 92 }),
      makeRow({ agent_id: 'r1', code: '03', colour: 'RED', eff_pct: 2 }),
      makeRow({ agent_id: 'gr1', code: '02', colour: 'GREY', eff_pct: null }),
      makeRow({ agent_id: 'y1', code: '06', colour: 'YELLOW', eff_pct: 60 }),
    ]
    const ordered = sortMonitorRows(rows).map((r) => r.agent_id)
    expect(ordered).toEqual([
      'urg_green_10',
      'urg_green_7',
      'r1',
      'r2',
      'y1',
      'y2',
      'gr1',
      'gr2',
      'g1',
      'g_watch',
      'g2',
    ])
  })

  it('maps traffic-light colours to exact Burmese labels', () => {
    expect(colourLabel('RED')).toBe('အမြန်စစ်ဆေးရန်')
    expect(colourLabel('YELLOW')).toBe('စောင့်ကြည့်ရန်')
    expect(colourLabel('GREEN')).toBe('ပုံမှန်')
    expect(colourLabel('GREY')).toBe('စုဆောင်းနေဆဲ')
  })

  it('summarizes silence alerts (urgent sorted by op_days_silent desc + watchCount)', () => {
    const empty = summarizeSilenceAlerts([makeRow({ agent_id: 'a' })])
    expect(empty).toEqual({ urgent: [], watchCount: 0, hasAny: false })

    const sum = summarizeSilenceAlerts([
      makeRow({ agent_id: 'u1', code: '05', op_days_silent: 8, silence_level: 'URGENT' }),
      makeRow({ agent_id: 'w1', code: '06', op_days_silent: 4, silence_level: 'WATCH' }),
      makeRow({ agent_id: 'u2', code: '07', op_days_silent: 12, silence_level: 'URGENT' }),
      makeRow({ agent_id: 'w2', code: '08', op_days_silent: 5, silence_level: 'WATCH' }),
    ])
    expect(sum.hasAny).toBe(true)
    expect(sum.watchCount).toBe(2)
    expect(sum.urgent.map((r) => r.agent_id)).toEqual(['u2', 'u1'])
  })

  it('builds silenceChip only for WATCH / URGENT with non-empty text', () => {
    expect(silenceChip('NONE', '')).toBeNull()
    expect(silenceChip('WATCH', '   ')).toBeNull()
    expect(silenceChip('WATCH', 'ရေမယူ/ဗူးမအပ်တာ 4 ရက်')).toEqual({
      level: 'WATCH',
      text: 'ရေမယူ/ဗူးမအပ်တာ 4 ရက်',
    })
    expect(silenceChip('URGENT', 'ရေမယူ/ဗူးမအပ်တာ 8 ရက်')).toEqual({
      level: 'URGENT',
      text: 'ရေမယူ/ဗူးမအပ်တာ 8 ရက်',
    })
  })

  it('builds capacityChip only when dep_bottles > 0 and capacity_pct >= 0.90', () => {
    expect(capacityChip(100, 0, null)).toBeNull()
    expect(capacityChip(179, 200, 0.895)).toBeNull()
    expect(capacityChip(180, 200, 0.9)).toEqual({
      kind: 'near',
      title: 'အပေါင်နီးနေ',
      ratioText: '(180/200)',
    })
    expect(capacityChip(200, 200, 1.0)).toEqual({
      kind: 'full',
      title: 'အပေါင်ပြည့်နေ',
      ratioText: '(200/200)',
    })
  })

  it('summarizes traffic-light counts and total held bottles', () => {
    const counts = summarizeMonitorCounts([
      makeRow({ colour: 'RED', held: 340 }),
      makeRow({ colour: 'RED', held: 180 }),
      makeRow({ colour: 'YELLOW', held: 220 }),
      makeRow({ colour: 'GREEN', held: 100 }),
      makeRow({ colour: 'GREY', eff_pct: null, held: 50 }),
    ])
    expect(counts).toEqual({
      red: 2,
      yellow: 1,
      green: 1,
      grey: 1,
      totalHeld: 890,
    })
  })

  it('clamps depositBarPct to 0..100', () => {
    expect(depositBarPct(100, 0)).toBe(0)
    expect(depositBarPct(0, 200)).toBe(0)
    expect(depositBarPct(120, 200)).toBe(60)
    expect(depositBarPct(260, 200)).toBe(100)
  })

  it('parses RPC payload including v1.1 silence columns, numeric strings, and nested arrays', () => {
    const parsed = parseMonitorRows([
      {
        agent_id: 'u-1',
        code: '18',
        name: 'Quiet Holder',
        active: true,
        first_entry_date: '2024-12-01',
        age_days: 728,
        held: 150,
        dep_bottles: 200,
        capacity_pct: '0.7500',
        d_28: 0,
        h_floor: 150,
        s_drift: null,
        s_float: 0,
        s_quiet: 40,
        eff_pct: 0,
        colour: 'RED',
        driver: 'ကပ်ကျန်ဗူး ~150 ဗူး',
        days_quiet: 35,
        last_return_date: '2026-10-25',
        clean_buckets: 5,
        weeks: [
          { date: '2026-11-29', pct: 0, colour: 'RED' },
          { date: '2026-11-22', pct: null, colour: 'GREY' },
        ],
        paused_holding: [{ id: 'p-1', code: '22', name: 'Paused', held: 30 }],
        total_delivered: 20000,
        total_returned: 19850,
        op_days_silent: 30,
        del_gap_28: '1.00',
        silence_level: 'URGENT',
        silence_text: 'ရေမယူ/ဗူးမအပ်တာ 30 ရက်',
      },
    ])
    expect(parsed).toHaveLength(1)
    expect(parsed[0].capacity_pct).toBeCloseTo(0.75)
    expect(parsed[0].op_days_silent).toBe(30)
    expect(parsed[0].del_gap_28).toBe(1)
    expect(parsed[0].silence_level).toBe('URGENT')
    expect(parsed[0].silence_text).toBe('ရေမယူ/ဗူးမအပ်တာ 30 ရက်')
  })

  it('parses paused holders from companion RPC agent_monitor_paused_holding()', () => {
    expect(parsePausedHolders(null)).toEqual([])
    expect(
      parsePausedHolders([
        { id: 'p-1', code: '22', name: 'Paused Shop', held: '45' },
        { id: 'p-2', code: null, name: 'No Code Shop', held: 12 },
      ]),
    ).toEqual([
      { id: 'p-1', code: '22', name: 'Paused Shop', held: 45 },
      { id: 'p-2', code: null, name: 'No Code Shop', held: 12 },
    ])
  })

  it('computes grand total held across active + paused agents for Inventory parity', () => {
    expect(totalHeldWithPaused(3254, [])).toEqual({
      active: 3254,
      paused: 0,
      total: 3254,
    })
    expect(
      totalHeldWithPaused(2000, [
        { id: 'p-1', code: '22', name: 'Paused A', held: 45 },
        { id: 'p-2', code: null, name: 'Paused B', held: 15 },
      ]),
    ).toEqual({
      active: 2000,
      paused: 60,
      total: 2060,
    })
    expect(
      totalHeldWithPaused(0, [{ id: 'p-1', code: '10', name: 'Only Paused', held: 80 }]),
    ).toEqual({
      active: 0,
      paused: 80,
      total: 80,
    })
  })

  it('filters monitor rows by status, URGENT_SILENCE, and case-insensitive name/code search', () => {
    const rows: AgentMonitorRow[] = [
      makeRow({ agent_id: 'r1', code: '18', name: 'ကိုမိုးကျော်', colour: 'RED', silence_level: 'URGENT' }),
      makeRow({ agent_id: 'r2', code: '03', name: 'ကိုမင်းသူ', colour: 'RED', silence_level: 'NONE' }),
      makeRow({ agent_id: 'y1', code: '02', name: 'ဦးအေးမြင့်', colour: 'YELLOW', silence_level: 'WATCH' }),
      makeRow({ agent_id: 'g1', code: 'A9', name: 'Alpha Shop', colour: 'GREEN', silence_level: 'NONE' }),
      makeRow({ agent_id: 'gr1', code: null, name: 'New Shop', colour: 'GREY', eff_pct: null }),
    ]
    expect(filterMonitorRows(rows, 'ALL', '').map((r) => r.agent_id)).toEqual([
      'r1',
      'r2',
      'y1',
      'g1',
      'gr1',
    ])
    expect(filterMonitorRows(rows, 'URGENT_SILENCE', '').map((r) => r.agent_id)).toEqual(['r1'])
    expect(filterMonitorRows(rows, 'RED', '').map((r) => r.agent_id)).toEqual(['r1', 'r2'])
    expect(filterMonitorRows(rows, 'YELLOW', '').map((r) => r.agent_id)).toEqual(['y1'])
    expect(filterMonitorRows(rows, 'GREY', '').map((r) => r.agent_id)).toEqual(['gr1'])
    expect(filterMonitorRows(rows, 'ALL', '18').map((r) => r.agent_id)).toEqual(['r1'])
    expect(filterMonitorRows(rows, 'ALL', '  alpha ').map((r) => r.agent_id)).toEqual(['g1'])
    expect(filterMonitorRows(rows, 'ALL', 'a9').map((r) => r.agent_id)).toEqual(['g1'])
    expect(filterMonitorRows(rows, 'RED', 'ကိုမင်း').map((r) => r.agent_id)).toEqual(['r2'])
    expect(filterMonitorRows(rows, 'GREEN', '18')).toEqual([])
  })

  it('computes calendar days since last factory operating date safely in UTC', () => {
    expect(daysSinceDateYmd(null, '2026-12-24')).toBeNull()
    expect(daysSinceDateYmd('invalid', '2026-12-24')).toBeNull()
    expect(daysSinceDateYmd('2026-12-24', '2026-12-24')).toBe(0)
    expect(daysSinceDateYmd('2026-11-29', '2026-12-24')).toBe(25)
    expect(daysSinceDateYmd('2026-12-30', '2026-12-24')).toBe(0)
  })

  it('maps not_authorized RPC error to Burmese NO_PERMISSION', () => {
    expect(friendlyError(new Error('not_authorized'))).toBe(NO_PERMISSION)
  })
})
