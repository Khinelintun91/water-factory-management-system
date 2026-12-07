import { describe, expect, it } from 'vitest'
import {
  isTodayEventAuditRow,
  TODAY_EVENTS_POSTGREST_OR,
  yangonDayBoundsIso,
} from '../../src/lib/historyFilter'

describe('historyFilter (Home Fix Pack D — D5)', () => {
  it('computes half-open Yangon (+06:30) day bounds including month/year rollovers', () => {
    expect(yangonDayBoundsIso('2026-12-05')).toEqual({
      startIso: '2026-12-05T00:00:00+06:30',
      endIso: '2026-12-06T00:00:00+06:30',
    })
    expect(yangonDayBoundsIso('2026-12-31')).toEqual({
      startIso: '2026-12-31T00:00:00+06:30',
      endIso: '2027-01-01T00:00:00+06:30',
    })
  })

  it('matches the exact 0062 today_events table/action predicate', () => {
    expect(isTodayEventAuditRow({ table_name: 'daily_entries', action: 'update' })).toBe(true)
    expect(isTodayEventAuditRow({ table_name: 'daily_entries', action: 'delete' })).toBe(true)
    expect(isTodayEventAuditRow({ table_name: 'daily_entries', action: 'insert' })).toBe(false)

    expect(isTodayEventAuditRow({ table_name: 'agent_payments', action: 'update' })).toBe(true)
    expect(isTodayEventAuditRow({ table_name: 'agent_payments', action: 'insert' })).toBe(false)

    expect(isTodayEventAuditRow({ table_name: 'expenses', action: 'delete' })).toBe(true)
    expect(isTodayEventAuditRow({ table_name: 'expenses', action: 'insert' })).toBe(false)

    expect(isTodayEventAuditRow({ table_name: 'month_locks', action: 'delete' })).toBe(true)
    expect(isTodayEventAuditRow({ table_name: 'month_locks', action: 'insert' })).toBe(false)

    expect(isTodayEventAuditRow({ table_name: 'write_offs', action: 'insert' })).toBe(true)
    expect(isTodayEventAuditRow({ table_name: 'write_offs', action: 'update' })).toBe(true)
    expect(isTodayEventAuditRow({ table_name: 'write_offs', action: 'delete' })).toBe(true)

    expect(isTodayEventAuditRow({ table_name: 'agents', action: 'update' })).toBe(false)
    expect(isTodayEventAuditRow({ table_name: 'cash_handovers', action: 'insert' })).toBe(false)

    expect(TODAY_EVENTS_POSTGREST_OR).toContain('write_offs')
    expect(TODAY_EVENTS_POSTGREST_OR).toContain('month_locks')
  })
})
