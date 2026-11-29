import { describe, expect, it } from 'vitest'
import {
  capacityChip,
  colourLabel,
  depositBarPct,
  parseMonitorRows,
  sortMonitorRows,
  summarizeMonitorCounts,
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
    ...overrides,
  }
}

describe('agentMonitor helpers', () => {
  it('sorts RED (eff asc) -> YELLOW (eff asc) -> GREY -> GREEN (eff asc)', () => {
    const rows: AgentMonitorRow[] = [
      makeRow({ agent_id: 'g2', code: '08', colour: 'GREEN', eff_pct: 100 }),
      makeRow({ agent_id: 'y2', code: '05', colour: 'YELLOW', eff_pct: 76 }),
      makeRow({ agent_id: 'gr2', code: '09', colour: 'GREY', eff_pct: null }),
      makeRow({ agent_id: 'r2', code: '04', colour: 'RED', eff_pct: 40 }),
      makeRow({ agent_id: 'g1', code: '07', colour: 'GREEN', eff_pct: 92 }),
      makeRow({ agent_id: 'r1', code: '03', colour: 'RED', eff_pct: 2 }),
      makeRow({ agent_id: 'gr1', code: '02', colour: 'GREY', eff_pct: null }),
      makeRow({ agent_id: 'y1', code: '06', colour: 'YELLOW', eff_pct: 60 }),
    ]
    const ordered = sortMonitorRows(rows).map((r) => r.agent_id)
    expect(ordered).toEqual(['r1', 'r2', 'y1', 'y2', 'gr1', 'gr2', 'g1', 'g2'])
  })

  it('maps traffic-light colours to exact Burmese labels', () => {
    expect(colourLabel('RED')).toBe('အမြန်စစ်ဆေးရန်')
    expect(colourLabel('YELLOW')).toBe('စောင့်ကြည့်ရန်')
    expect(colourLabel('GREEN')).toBe('ပုံမှန်')
    expect(colourLabel('GREY')).toBe('စုဆောင်းနေဆဲ')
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

  it('parses RPC payload including numeric strings and nested weeks/paused arrays', () => {
    const parsed = parseMonitorRows([
      {
        agent_id: 'u-1',
        code: '15',
        name: 'Slow Leak',
        active: true,
        first_entry_date: '2024-12-01',
        age_days: 728,
        held: 350,
        dep_bottles: 400,
        capacity_pct: '0.8750',
        d_28: 6,
        h_floor: 350,
        s_drift: null,
        s_float: 1,
        s_quiet: 100,
        eff_pct: 1,
        colour: 'RED',
        driver: 'ကပ်ကျန်ဗူး ~348 ဗူး',
        days_quiet: 2,
        last_return_date: '2026-11-27',
        clean_buckets: 5,
        weeks: [
          { date: '2026-11-29', pct: 1, colour: 'RED' },
          { date: '2026-11-22', pct: null, colour: 'GREY' },
        ],
        paused_holding: [{ id: 'p-1', code: '22', name: 'Paused', held: 30 }],
        total_delivered: 20000,
        total_returned: 19650,
      },
    ])
    expect(parsed).toHaveLength(1)
    expect(parsed[0].capacity_pct).toBeCloseTo(0.875)
    expect(parsed[0].weeks).toEqual([
      { date: '2026-11-29', pct: 1, colour: 'RED' },
      { date: '2026-11-22', pct: null, colour: 'GREY' },
    ])
    expect(parsed[0].paused_holding).toEqual([
      { id: 'p-1', code: '22', name: 'Paused', held: 30 },
    ])
  })

  it('maps not_authorized RPC error to Burmese NO_PERMISSION', () => {
    expect(friendlyError(new Error('not_authorized'))).toBe(NO_PERMISSION)
  })
})
