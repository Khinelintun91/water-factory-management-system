// Pure helpers for Fix Pack G (Agents, AgentDetail, Closeout pages).

import { formatMMK } from './types'
import { parseMoneyInt } from './moneyInput'

/**
 * Loose Myanmar phone validation mirroring `create_agent_full()` (G4/A14):
 * blank is allowed; otherwise only digits, +, -, space with 7–15 digits total.
 * Returns null when valid, or a Burmese error message when invalid.
 */
export function validateAgentPhone(raw: string): string | null {
  const trimmed = raw.trim()
  if (!trimmed) return null
  if (!/^[0-9+\- ]+$/.test(trimmed)) {
    return 'ဖုန်းနံပါတ်တွင် ဂဏန်းနှင့် + - သာ ပါဝင်ရပါမည်'
  }
  const digits = trimmed.replace(/[^0-9]/g, '').length
  if (digits < 7 || digits > 15) {
    return 'ဖုန်းနံပါတ်သည် ဂဏန်း ၇ လုံးမှ ၁၅ လုံးအတွင်း ဖြစ်ရပါမည်'
  }
  return null
}

/**
 * Numeric-aware sort by `code` (null/empty codes last), tie-breaking by name (G16/A13).
 */
export function sortAgentsNumericByCode<T extends { code: string | null; name: string }>(
  agents: readonly T[],
): T[] {
  return [...agents].sort((a, b) => {
    const ca = (a.code ?? '').trim()
    const cb = (b.code ?? '').trim()
    if (ca && !cb) return -1
    if (!ca && cb) return 1
    if (ca && cb) {
      const cmp = ca.localeCompare(cb, undefined, { numeric: true, sensitivity: 'base' })
      if (cmp !== 0) return cmp
    }
    return a.name.localeCompare(b.name, undefined, { sensitivity: 'base' })
  })
}

/**
 * Explicit non-colour-only collapsed-strip balance label for AgentsPage (G16/A15):
 * `+ ပိုပေး X ကျပ်` for credit (outstanding < 0), plain `formatMMK(outstanding)` for debt/zero.
 */
export function formatAgentsSignedStripBalance(outstanding: number): string {
  if (outstanding < 0) return `+ ပိုပေး ${formatMMK(-outstanding)}`
  return formatMMK(outstanding)
}

/**
 * InlineNumber explicit-confirm state helper (G12/A4):
 * Returns parsed candidate value when the draft differs from the stored value,
 * or null when unchanged.
 */
export function getInlineNumberPendingValue(
  storedValue: number,
  draftDigits: string,
): number | null {
  const parsed = parseMoneyInt(draftDigits)
  return parsed !== storedValue ? parsed : null
}

export interface AgentAuditRowLite {
  id: string
  table_name: string
  action: string
  old_data: Record<string, unknown> | null
  new_data: Record<string, unknown> | null
  created_at: string
}

const AUDIT_FIELD_LABELS: Record<string, string> = {
  name: 'အမည်',
  code: 'ကုဒ်',
  phone: 'ဖုန်း',
  address: 'လိပ်စာ',
  notes: 'မှတ်ချက်',
  default_unit_price: 'ဈေးနှုန်း/ဗူး',
  deposit_per_bottle: 'အပေါင်ငွေ/ဗူး',
  credit_limit: 'ကြွေး ကန့်သတ်',
  active: 'အခြေအနေ',
  closed_at: 'စာရင်းပိတ်',
  archived_at: 'မှတ်တမ်းသိမ်း',
}

const AUDIT_MONEY_FIELDS = new Set(['default_unit_price', 'deposit_per_bottle', 'credit_limit'])

/**
 * Summarize an `audit_log` row for AgentDetailPage's `ပြောင်းလဲမှု မှတ်တမ်း` (G16).
 */
export function summarizeAgentAuditRow(row: AgentAuditRowLite): {
  title: string
  changes: string[]
} {
  const actionLabel =
    row.action === 'insert'
      ? 'အသစ်ထည့်'
      : row.action === 'delete'
        ? 'ဖျက်သိမ်း'
        : 'ပြင်ဆင်'
  const tableLabel =
    row.table_name === 'agent_contacts'
      ? 'ဖုန်းနံပါတ်'
      : row.table_name === 'agent_deposits'
        ? 'အပေါင်'
        : 'ကိုယ်စားလှယ်'

  const changes: string[] = []
  if (row.action === 'update' && row.old_data && row.new_data) {
    for (const [key, label] of Object.entries(AUDIT_FIELD_LABELS)) {
      const ov = row.old_data[key]
      const nv = row.new_data[key]
      if (ov === nv || (ov == null && nv == null)) continue
      if (key === 'active') {
        changes.push(`${label}: ${ov ? 'သုံးနေဆဲ' : 'နားထားသည်'} → ${nv ? 'သုံးနေဆဲ' : 'နားထားသည်'}`)
      } else if (AUDIT_MONEY_FIELDS.has(key)) {
        changes.push(`${label}: ${formatMMK(Number(ov) || 0)} → ${formatMMK(Number(nv) || 0)}`)
      } else {
        changes.push(`${label}: ${String(ov ?? '—')} → ${String(nv ?? '—')}`)
      }
    }
  } else if (row.table_name === 'agent_contacts' && row.new_data?.phone) {
    changes.push(`ဖုန်း: ${String(row.new_data.phone)}`)
  } else if (row.table_name === 'agent_deposits') {
    const d = row.action === 'delete' ? row.old_data : row.new_data
    if (d) {
      const btls = Number(d.bottles) || 0
      const amt = Number(d.amount) || 0
      changes.push(`${btls.toLocaleString('en-US')} ဗူး · ${formatMMK(amt)}`)
    }
  }

  return { title: `${tableLabel} ${actionLabel}`, changes }
}
