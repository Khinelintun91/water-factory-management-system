import { supabase } from './supabase'
import { todayYangon } from './types'

/**
 * Owner-only full backup export (SPEC: Backups and data safety).
 * Reads every business table through the owner's RLS access and downloads
 * one JSON file. The owner stores 2 copies in 2 places (phone + Drive).
 * Rhythm: weekly minimum. `last_backup_at` is stamped in app_settings so
 * the home screen can warn when a backup is overdue.
 *
 * Tables are fetched with .range() pagination: PostgREST caps a single
 * response at 1,000 rows, and a silently truncated backup would be worse
 * than no backup. Ordering uses each table's unique key so pages are
 * stable. `audit_log` is included: it is the before-image store the SPEC
 * relies on for restoring mistakes. Auth accounts (PINs live in Supabase
 * Auth) are NOT in this file and must be recreated after a restore.
 */
export const BACKUP_TABLES: readonly { table: string; orderBy: string }[] = [
  { table: 'agents', orderBy: 'id' },
  { table: 'agent_contacts', orderBy: 'agent_id' },
  { table: 'daily_entries', orderBy: 'id' },
  { table: 'agent_payments', orderBy: 'id' },
  { table: 'expenses', orderBy: 'id' },
  { table: 'expense_categories', orderBy: 'id' },
  { table: 'disputes', orderBy: 'id' },
  { table: 'month_locks', orderBy: 'month' },
  { table: 'profiles', orderBy: 'id' },
  // Phase A–C tables (migrations 0006/0009/0011; user_roles dropped in 0058),
  // placed after the tables they reference: salary_settings, advances,
  // bonuses, payroll_runs, cash_handovers, notifications, notify_prefs and
  // push_tokens hang off profiles; agent_deposits, write_offs and
  // agent_settlements hang off agents (+ profiles via created_by);
  // advance_repayments hangs off advances.
  { table: 'agent_deposits', orderBy: 'id' },
  { table: 'write_offs', orderBy: 'id' },
  { table: 'agent_settlements', orderBy: 'id' },
  // Damage charges (migration 0042): the price list hangs off profiles;
  // charges hang off agents + damage_items.
  { table: 'damage_items', orderBy: 'id' },
  { table: 'agent_damage_charges', orderBy: 'id' },
  // Bottle stock (migration 0053): bottle_counts precedes fleet_events so
  // source_count_id and source_damage_charge_id FKs restore cleanly.
  // Ordered by unique PK `id` so 1,000-row pagination never drops/duplicates rows.
  { table: 'bottle_counts', orderBy: 'id' },
  { table: 'fleet_events', orderBy: 'id' },
  { table: 'salary_settings', orderBy: 'user_id' },
  { table: 'advances', orderBy: 'id' },
  { table: 'bonuses', orderBy: 'id' },
  { table: 'payroll_runs', orderBy: 'id' },
  { table: 'advance_repayments', orderBy: 'id' },
  { table: 'cash_handovers', orderBy: 'id' },
  // Own-row RLS: notifications, notify_prefs and push_tokens export only
  // the rows visible to the exporting user (the owner) under RLS — other
  // users' rows in these tables are not included in this file.
  { table: 'notifications', orderBy: 'id' },
  { table: 'notify_prefs', orderBy: 'user_id' },
  { table: 'push_tokens', orderBy: 'id' },
  { table: 'app_settings', orderBy: 'key' },
  { table: 'login_logs', orderBy: 'id' },
  { table: 'pin_attempts', orderBy: 'username' },
  { table: 'audit_log', orderBy: 'id' },
]

const PAGE_SIZE = 1000
const REVOKE_DELAY_MS = 10_000

async function fetchAllRows(table: string, orderBy: string): Promise<unknown[]> {
  const rows: unknown[] = []
  for (let from = 0; ; from += PAGE_SIZE) {
    const { data, error } = await supabase
      .from(table)
      .select('*')
      .order(orderBy, { ascending: true })
      .range(from, from + PAGE_SIZE - 1)
    if (error) throw new Error(`${table}: ${error.message}`)
    const page = data ?? []
    rows.push(...page)
    if (page.length < PAGE_SIZE) break
  }
  return rows
}

export interface BackupFile {
  app: string
  version: 1
  exported_at: string
  tables: Record<string, unknown[]>
}

export async function exportBackup(): Promise<{ filename: string; rowCounts: Record<string, number> }> {
  const tables: Record<string, unknown[]> = {}
  const rowCounts: Record<string, number> = {}

  for (const { table, orderBy } of BACKUP_TABLES) {
    const rows = await fetchAllRows(table, orderBy)
    tables[table] = rows
    rowCounts[table] = rows.length
  }

  const payload: BackupFile = {
    app: 'water-factory-management-system',
    version: 1,
    exported_at: new Date().toISOString(),
    tables,
  }

  // SPEC file naming uses the Yangon calendar date, not UTC.
  const filename = `backup-${todayYangon()}.json`
  const blob = new Blob([JSON.stringify(payload, null, 2)], { type: 'application/json' })
  const url = URL.createObjectURL(blob)
  const a = document.createElement('a')
  a.href = url
  a.download = filename
  a.click()
  // Delay revoking the object URL so mobile Safari/Chrome PWAs finish reading
  // the blob before it is freed (synchronous revoke can produce 0-byte files).
  globalThis.setTimeout(() => URL.revokeObjectURL(url), REVOKE_DELAY_MS)

  // Stamp the backup time via upsert so a missing row (e.g. after a wipe) is
  // created instead of silently updating 0 rows. `value` is jsonb: pass the
  // raw ISO string; updated_at is stamped server-side by migration 0073.
  const { error: stampError } = await supabase
    .from('app_settings')
    .upsert(
      { key: 'last_backup_at', value: payload.exported_at },
      { onConflict: 'key' },
    )
  if (stampError) throw new Error(`last_backup_at: ${stampError.message}`)

  return { filename, rowCounts }
}

export type LastBackupResult =
  | { ok: true; value: string | null }
  | { ok: false; error: string }

export async function getLastBackupAt(): Promise<LastBackupResult> {
  const { data, error } = await supabase
    .from('app_settings')
    .select('value')
    .eq('key', 'last_backup_at')
    .maybeSingle()
  if (error) return { ok: false, error: error.message }
  const v = (data as { value: unknown } | null)?.value
  if (typeof v !== 'string') return { ok: true, value: null }
  // Tolerate values double-encoded by an older build (a JSON string
  // containing a quoted ISO string).
  if (v.startsWith('"')) {
    try {
      const parsed: unknown = JSON.parse(v)
      return { ok: true, value: typeof parsed === 'string' ? parsed : v }
    } catch {
      return { ok: true, value: v }
    }
  }
  return { ok: true, value: v }
}

/**
 * Backup is overdue when none exists, the timestamp is blank/unparseable
 * (fail-safe true), or the last backup is 7+ days old.
 */
export function isBackupOverdue(lastBackupAt: string | null): boolean {
  if (!lastBackupAt || !lastBackupAt.trim()) return true
  const ts = new Date(lastBackupAt).getTime()
  if (Number.isNaN(ts)) return true
  const ageMs = Date.now() - ts
  return ageMs >= 7 * 24 * 60 * 60 * 1000
}
