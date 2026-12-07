/**
 * D5: Shared filter constants & Yangon calendar-day bounds for
 * `/history?filter=today-events`, mirroring `public.home_attention_counts()`
 * (migration 0062) 1:1 so tapping the Home "ယနေ့ ပြင်/ဖျက်/လျော့ချ" chip
 * opens the exact set of audit_log rows counted in `today_events`.
 */

export const TODAY_EVENTS_FILTER = 'today-events'

/**
 * PostgREST `.or(...)` predicate matching migration 0062's `today_events`:
 *  - daily_entries / agent_payments / expenses: update or delete
 *  - month_locks: delete (unlock)
 *  - write_offs: insert, update, or delete
 */
export const TODAY_EVENTS_POSTGREST_OR =
  'and(table_name.in.(daily_entries,agent_payments,expenses),action.in.(update,delete)),' +
  'and(table_name.eq.month_locks,action.eq.delete),' +
  'and(table_name.eq.write_offs,action.in.(insert,update,delete))'

/**
 * Compute half-open `[startIso, endIso)` ISO-8601 bounds in `Asia/Yangon`
 * (fixed UTC+06:30, no DST) for a `YYYY-MM-DD` date string, matching Postgres
 * `(v_today::timestamp at time zone 'Asia/Yangon')`.
 */
export function yangonDayBoundsIso(dateStr: string): { startIso: string; endIso: string } {
  const [y, m, d] = dateStr.split('-').map(Number)
  const next = new Date(Date.UTC(y, m - 1, d + 1))
  const ny = next.getUTCFullYear()
  const nm = String(next.getUTCMonth() + 1).padStart(2, '0')
  const nd = String(next.getUTCDate()).padStart(2, '0')
  return {
    startIso: `${dateStr}T00:00:00+06:30`,
    endIso: `${ny}-${nm}-${nd}T00:00:00+06:30`,
  }
}

const CORE_MONEY_TABLES = new Set(['daily_entries', 'agent_payments', 'expenses'])

/** Client-side mirror of 0062's `today_events` table/action predicate. */
export function isTodayEventAuditRow(row: { table_name: string; action: string }): boolean {
  if (CORE_MONEY_TABLES.has(row.table_name)) {
    return row.action === 'update' || row.action === 'delete'
  }
  if (row.table_name === 'month_locks') {
    return row.action === 'delete'
  }
  if (row.table_name === 'write_offs') {
    return row.action === 'insert' || row.action === 'update' || row.action === 'delete'
  }
  return false
}
