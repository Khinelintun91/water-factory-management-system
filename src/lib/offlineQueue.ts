// Offline delivery-entry queue (hardened in Package B, migration 0054).
//
// When a save cannot reach the server (offline or network error), EntriesPage
// stores the exact entry payload including the FULL confirmed cash amount and
// entry_date. On reconnect, replay runs through the atomic RPC
// `create_entry_with_payment` so the server recomputes the live cash split
// (today -> old debt -> overpayment) in a single transaction.
//
// Safety invariant (M7): a queued item is NEVER silently dropped on server
// rejection (e.g. same_day_only after midnight, agent_inactive, month_locked).
// Rejected items stay in storage marked status='blocked' with the Burmese
// friendlyError reason so the user sees them and must either retry or
// explicitly dismiss them. Items are deleted ONLY on successful RPC replay
// or explicit user dismissal (dismissBlockedItem / clear).

/** The entry payload stored for offline replay via create_entry_with_payment. */
export interface EntryInsert {
  entry_date: string
  agent_id: string
  delivered_qty: number
  returned_qty: number
  /** Full confirmed cash amount for this visit (0 for bottle-only). */
  amount_collected: number
  notes: string | null
  created_by: string | null
  /** Who physically received the cash (0041). */
  received_by?: string | null
}

export type QueuedEntryStatus = 'pending' | 'blocked'
export type BlockedReasonCode = 'duplicate_suspected' | null

export interface QueuedEntry {
  id: string
  payload: EntryInsert
  queued_at: string
  agent_name?: string
  unit_price?: number
  status: QueuedEntryStatus
  blocked_code?: BlockedReasonCode
  blocked_reason: string | null
  blocked_at: string | null
  force_duplicate?: boolean
}

export interface CreateEntryRpcArgs {
  p_agent_id: string
  p_delivered_qty: number
  p_returned_qty: number
  p_unit_price: number
  p_total_cash: number
  p_received_by: string | null
  p_notes: string | null
  p_entry_date: string
}

export interface FlushQueueResult {
  sent: number
  blocked: number
  pending: number
  networkStopped: boolean
}

const QUEUE_KEY = 'wfms-entry-queue'

function makeQueueId(): string {
  if (typeof crypto !== 'undefined' && typeof crypto.randomUUID === 'function') {
    return crypto.randomUUID()
  }
  return `q-${Date.now()}-${Math.random().toString(36).slice(2, 10)}`
}

function normalizeEntry(raw: unknown, idx: number): QueuedEntry | null {
  if (!raw || typeof raw !== 'object') return null
  const r = raw as Record<string, unknown>
  if (!r.payload || typeof r.payload !== 'object') return null
  const status: QueuedEntryStatus = r.status === 'blocked' ? 'blocked' : 'pending'
  const blocked_code: BlockedReasonCode =
    r.blocked_code === 'duplicate_suspected' ? 'duplicate_suspected' : null
  return {
    id: typeof r.id === 'string' && r.id ? r.id : `legacy-${idx}-${String(r.queued_at ?? '')}`,
    payload: r.payload as EntryInsert,
    queued_at: typeof r.queued_at === 'string' ? r.queued_at : new Date().toISOString(),
    agent_name: typeof r.agent_name === 'string' ? r.agent_name : undefined,
    unit_price: typeof r.unit_price === 'number' ? r.unit_price : undefined,
    status,
    blocked_code,
    blocked_reason: typeof r.blocked_reason === 'string' ? r.blocked_reason : null,
    blocked_at: typeof r.blocked_at === 'string' ? r.blocked_at : null,
    force_duplicate: r.force_duplicate === true,
  }
}

export function peekAll(): QueuedEntry[] {
  try {
    const raw = localStorage.getItem(QUEUE_KEY)
    if (!raw) return []
    const parsed: unknown = JSON.parse(raw)
    if (!Array.isArray(parsed)) return []
    const out: QueuedEntry[] = []
    for (let i = 0; i < parsed.length; i++) {
      const item = normalizeEntry(parsed[i], i)
      if (item) out.push(item)
    }
    return out
  } catch {
    return []
  }
}

function writeAll(items: QueuedEntry[]): void {
  localStorage.setItem(QUEUE_KEY, JSON.stringify(items))
}

export function enqueue(
  payload: EntryInsert,
  meta?: { agent_name?: string; unit_price?: number },
): QueuedEntry {
  const entry: QueuedEntry = {
    id: makeQueueId(),
    payload,
    queued_at: new Date().toISOString(),
    agent_name: meta?.agent_name,
    unit_price: meta?.unit_price,
    status: 'pending',
    blocked_code: null,
    blocked_reason: null,
    blocked_at: null,
    force_duplicate: false,
  }
  writeAll([...peekAll(), entry])
  return entry
}

/** Explicit removal by index (kept for backward compatibility / manual actions). */
export function removeAt(index: number): void {
  const items = peekAll()
  if (index < 0 || index >= items.length) return
  items.splice(index, 1)
  writeAll(items)
}

/** Explicit user dismissal of a blocked queue item by id. */
export function dismissBlockedItem(id: string): void {
  writeAll(peekAll().filter((item) => item.id !== id))
}

/** Reset a single blocked item back to pending so the next flush retries it. */
export function markItemPending(id: string): void {
  writeAll(
    peekAll().map((item) =>
      item.id === id
        ? {
            ...item,
            status: 'pending' as const,
            blocked_code: null,
            blocked_reason: null,
            blocked_at: null,
          }
        : item,
    ),
  )
}

/**
 * Mark a duplicate_suspected blocked item as explicitly confirmed by the user
 * ("ထပ်ထည့်မည်") so the next replay sends it without re-triggering the soft
 * duplicate warning.
 */
export function markItemForceRetry(id: string): void {
  writeAll(
    peekAll().map((item) =>
      item.id === id
        ? {
            ...item,
            status: 'pending' as const,
            blocked_code: null,
            blocked_reason: null,
            blocked_at: null,
            force_duplicate: true,
          }
        : item,
    ),
  )
}

export function clear(): void {
  try {
    localStorage.removeItem(QUEUE_KEY)
  } catch {
    /* storage unavailable */
  }
}

export function count(): number {
  return peekAll().length
}

export function countPending(): number {
  return peekAll().filter((item) => item.status === 'pending').length
}

export function countBlocked(): number {
  return peekAll().filter((item) => item.status === 'blocked').length
}

/** Convert a queued entry into exact create_entry_with_payment RPC arguments. */
export function toCreateEntryRpcArgs(item: QueuedEntry): CreateEntryRpcArgs {
  return {
    p_agent_id: item.payload.agent_id,
    p_delivered_qty: item.payload.delivered_qty,
    p_returned_qty: item.payload.returned_qty,
    p_unit_price: item.unit_price ?? 0,
    p_total_cash: item.payload.amount_collected,
    p_received_by: item.payload.received_by ?? item.payload.created_by ?? null,
    p_notes: item.payload.notes ?? null,
    p_entry_date: item.payload.entry_date,
  }
}

/**
 * Replay queued entries in FIFO order through create_entry_with_payment.
 *
 * - Optional duplicate soft-check (Part 3G): if `checkDuplicate` returns a
 *   warning string and `!item.force_duplicate`, marks the item blocked with
 *   `blocked_code: 'duplicate_suspected'` instead of auto-saving.
 * - On RPC success: removes ONLY that succeeded item.
 * - On network error: keeps the item pending and halts replay.
 * - On server rule error: NEVER drops the item — marks it blocked with the
 *   translated Burmese reason and continues attempting later pending items.
 */
export async function flushQueueWithRpc(
  callRpc: (args: CreateEntryRpcArgs) => Promise<{ error: unknown | null }>,
  translateError: (err: unknown) => string,
  options?: {
    retryBlocked?: boolean
    checkDuplicate?: (item: QueuedEntry) => Promise<string | null>
  },
): Promise<FlushQueueResult> {
  const retryBlocked = options?.retryBlocked ?? false
  const checkDuplicate = options?.checkDuplicate
  const snapshot = peekAll()
  let sent = 0
  let networkStopped = false

  for (const item of snapshot) {
    if (item.status === 'blocked' && !retryBlocked) continue

    if (checkDuplicate && !item.force_duplicate) {
      let dupWarning: string | null = null
      try {
        dupWarning = await checkDuplicate(item)
      } catch (err) {
        if (isNetworkError(err)) {
          networkStopped = true
          break
        }
      }
      if (dupWarning) {
        const nowIso = new Date().toISOString()
        writeAll(
          peekAll().map((q) =>
            q.id === item.id
              ? {
                  ...q,
                  status: 'blocked' as const,
                  blocked_code: 'duplicate_suspected' as const,
                  blocked_reason: dupWarning,
                  blocked_at: nowIso,
                }
              : q,
          ),
        )
        continue
      }
    }

    let failure: unknown = null
    try {
      const res = await callRpc(toCreateEntryRpcArgs(item))
      failure = res.error ?? null
    } catch (err) {
      failure = err
    }

    if (!failure) {
      // Succeeded on the server: remove ONLY this succeeded item.
      writeAll(peekAll().filter((q) => q.id !== item.id))
      sent += 1
      continue
    }

    if (isNetworkError(failure)) {
      // Still offline: leave item pending and stop until connectivity returns.
      networkStopped = true
      break
    }

    // Server rule rejection (e.g. same_day_only, agent_inactive, month_locked):
    // retain in queue and mark blocked with the Burmese reason — never drop.
    const reason = translateError(failure)
    const nowIso = new Date().toISOString()
    writeAll(
      peekAll().map((q) =>
        q.id === item.id
          ? {
              ...q,
              status: 'blocked' as const,
              blocked_code: null,
              blocked_reason: reason,
              blocked_at: nowIso,
            }
          : q,
      ),
    )
  }

  const remaining = peekAll()
  return {
    sent,
    blocked: remaining.filter((q) => q.status === 'blocked').length,
    pending: remaining.filter((q) => q.status === 'pending').length,
    networkStopped,
  }
}

/** True for connectivity-style failures (as opposed to server rule errors). */
export function isNetworkError(err: unknown): boolean {
  const m = String((err as { message?: unknown } | null)?.message ?? err)
  return (
    err instanceof TypeError ||
    /failed to fetch|networkerror|network request failed|load failed|fetcherror/i.test(m)
  )
}
