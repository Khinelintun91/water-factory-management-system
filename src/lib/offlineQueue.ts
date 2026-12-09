// Offline delivery-entry queue (hardened in Package B 0054; per-user scoping
// + client_request_id idempotency in Home Fix Pack E 0063).
//
// When a save cannot reach the server (offline or network error), EntriesPage
// stores the exact entry payload including the FULL confirmed cash amount,
// entry_date, and a draft UUID client_request_id. On reconnect, replay runs
// through the atomic idempotent RPC `create_entry_with_payment`.
//
// Per-user isolation (U6/E11):
//   - Active queues live under `wfms-entry-queue-<auth uid>`.
//   - Flushing only ever sends the currently signed-in user's own queue.
//   - Any pre-Pack-E entries left in the legacy global key `wfms-entry-queue`
//     are NEVER auto-flushed; they are surfaced as blocked items with a warning
//     label for manual review/dismissal.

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
  /** Draft UUID for idempotent replay in create_entry_with_payment (0063). */
  client_request_id?: string | null
}

export type QueuedEntryStatus = 'pending' | 'blocked'
export type BlockedReasonCode = 'duplicate_suspected' | 'legacy_global_queue' | null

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
  /** True when read from the legacy pre-Pack-E global key (never auto-flushed). */
  is_legacy?: boolean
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
  p_client_request_id?: string | null
}

export interface FlushQueueResult {
  sent: number
  blocked: number
  pending: number
  networkStopped: boolean
}

export const LEGACY_QUEUE_KEY = 'wfms-entry-queue'
export const LEGACY_QUEUE_WARNING =
  'ယခင် ဗားရှင်း/စက်မျှဝေ မှတ်တမ်း ဖြစ်နိုင်ပါသည် — အလိုအလျောက် မတင်ပါ။ စစ်ဆေးပြီးမှ ပြန်တင်ပါ သို့မဟုတ် ဖယ်ရှားပါ'

export function queueStorageKey(userId?: string | null): string {
  return userId ? `${LEGACY_QUEUE_KEY}-${userId}` : LEGACY_QUEUE_KEY
}

/** Generate a RFC 4122 v4 UUID for entry draft idempotency (M2/E10b). */
export function generateClientRequestId(): string {
  if (typeof crypto !== 'undefined' && typeof crypto.randomUUID === 'function') {
    return crypto.randomUUID()
  }
  // RFC 4122 v4 fallback when crypto.randomUUID is unavailable.
  return 'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'.replace(/[xy]/g, (c) => {
    const r = (Math.random() * 16) | 0
    const v = c === 'x' ? r : (r & 0x3) | 0x8
    return v.toString(16)
  })
}

function makeQueueId(): string {
  return generateClientRequestId()
}

function normalizeEntry(raw: unknown, idx: number): QueuedEntry | null {
  if (!raw || typeof raw !== 'object') return null
  const r = raw as Record<string, unknown>
  if (!r.payload || typeof r.payload !== 'object') return null
  const status: QueuedEntryStatus = r.status === 'blocked' ? 'blocked' : 'pending'
  const blocked_code: BlockedReasonCode =
    r.blocked_code === 'duplicate_suspected'
      ? 'duplicate_suspected'
      : r.blocked_code === 'legacy_global_queue'
        ? 'legacy_global_queue'
        : null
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

function readKey(key: string): QueuedEntry[] {
  try {
    const raw = localStorage.getItem(key)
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

function writeKey(key: string, items: QueuedEntry[]): void {
  if (items.length === 0) {
    try {
      localStorage.removeItem(key)
    } catch {
      /* storage unavailable */
    }
    return
  }
  localStorage.setItem(key, JSON.stringify(items))
}

export function peekAll(userId?: string | null): QueuedEntry[] {
  return readKey(queueStorageKey(userId))
}

/**
 * Read any items left in the legacy pre-Pack-E global key `wfms-entry-queue`.
 * These are surfaced as blocked items with a warning label and are NEVER
 * auto-flushed under the signed-in user's account (U6/E11).
 */
export function peekLegacyItems(): QueuedEntry[] {
  return readKey(LEGACY_QUEUE_KEY).map((item) => ({
    ...item,
    status: 'blocked' as const,
    blocked_code: 'legacy_global_queue' as const,
    blocked_reason: item.blocked_reason
      ? `${LEGACY_QUEUE_WARNING} (${item.blocked_reason})`
      : LEGACY_QUEUE_WARNING,
    blocked_at: item.blocked_at ?? item.queued_at,
    is_legacy: true,
  }))
}

/** Remove one item from the legacy global queue key after manual review. */
export function dismissLegacyItem(id: string): void {
  const remaining = readKey(LEGACY_QUEUE_KEY).filter((item) => item.id !== id)
  writeKey(LEGACY_QUEUE_KEY, remaining)
}

/**
 * Explicitly adopt a legacy global-key item into the current user's queue
 * as pending (after manual user review) and remove it from the legacy key.
 */
export function adoptLegacyItem(id: string, userId: string): QueuedEntry | null {
  const legacy = readKey(LEGACY_QUEUE_KEY)
  const target = legacy.find((item) => item.id === id)
  if (!target) return null
  writeKey(
    LEGACY_QUEUE_KEY,
    legacy.filter((item) => item.id !== id),
  )
  const adopted: QueuedEntry = {
    ...target,
    payload: {
      ...target.payload,
      client_request_id: target.payload.client_request_id ?? generateClientRequestId(),
    },
    status: 'pending',
    blocked_code: null,
    blocked_reason: null,
    blocked_at: null,
    is_legacy: false,
  }
  const key = queueStorageKey(userId)
  writeKey(key, [...readKey(key), adopted])
  return adopted
}

export function enqueue(
  payload: EntryInsert,
  meta?: { agent_name?: string; unit_price?: number },
  userId?: string | null,
): QueuedEntry {
  const key = queueStorageKey(userId)
  const storedPayload: EntryInsert =
    userId && !payload.client_request_id
      ? { ...payload, client_request_id: generateClientRequestId() }
      : payload
  const entry: QueuedEntry = {
    id: makeQueueId(),
    payload: storedPayload,
    queued_at: new Date().toISOString(),
    agent_name: meta?.agent_name,
    unit_price: meta?.unit_price,
    status: 'pending',
    blocked_code: null,
    blocked_reason: null,
    blocked_at: null,
    force_duplicate: false,
  }
  writeKey(key, [...readKey(key), entry])
  return entry
}

/** Explicit removal by index (kept for backward compatibility / manual actions). */
export function removeAt(index: number, userId?: string | null): void {
  const key = queueStorageKey(userId)
  const items = readKey(key)
  if (index < 0 || index >= items.length) return
  items.splice(index, 1)
  writeKey(key, items)
}

/** Explicit user dismissal of a blocked queue item by id. */
export function dismissBlockedItem(id: string, userId?: string | null): void {
  const key = queueStorageKey(userId)
  writeKey(
    key,
    readKey(key).filter((item) => item.id !== id),
  )
}

/** Reset a single blocked item back to pending so the next flush retries it. */
export function markItemPending(id: string, userId?: string | null): void {
  const key = queueStorageKey(userId)
  writeKey(
    key,
    readKey(key).map((item) =>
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
export function markItemForceRetry(id: string, userId?: string | null): void {
  const key = queueStorageKey(userId)
  writeKey(
    key,
    readKey(key).map((item) =>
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

export function clear(userId?: string | null): void {
  try {
    localStorage.removeItem(queueStorageKey(userId))
  } catch {
    /* storage unavailable */
  }
}

export function count(userId?: string | null): number {
  return peekAll(userId).length
}

export function countPending(userId?: string | null): number {
  return peekAll(userId).filter((item) => item.status === 'pending').length
}

export function countBlocked(userId?: string | null): number {
  return peekAll(userId).filter((item) => item.status === 'blocked').length
}

/** Convert a queued entry into exact create_entry_with_payment RPC arguments. */
export function toCreateEntryRpcArgs(item: QueuedEntry): CreateEntryRpcArgs {
  const base: CreateEntryRpcArgs = {
    p_agent_id: item.payload.agent_id,
    p_delivered_qty: item.payload.delivered_qty,
    p_returned_qty: item.payload.returned_qty,
    p_unit_price: item.unit_price ?? 0,
    p_total_cash: item.payload.amount_collected,
    p_received_by: item.payload.received_by ?? item.payload.created_by ?? null,
    p_notes: item.payload.notes ?? null,
    p_entry_date: item.payload.entry_date,
  }
  if (item.payload.client_request_id) {
    base.p_client_request_id = item.payload.client_request_id
  }
  return base
}

/**
 * Replay queued entries in FIFO order through create_entry_with_payment.
 * Only ever touches the scoped user's queue (never the legacy global key).
 */
export async function flushQueueWithRpc(
  callRpc: (args: CreateEntryRpcArgs) => Promise<{ error: unknown | null }>,
  translateError: (err: unknown) => string,
  options?: {
    userId?: string | null
    retryBlocked?: boolean
    checkDuplicate?: (item: QueuedEntry) => Promise<string | null>
  },
): Promise<FlushQueueResult> {
  const userId = options?.userId
  const key = queueStorageKey(userId)
  const retryBlocked = options?.retryBlocked ?? false
  const checkDuplicate = options?.checkDuplicate
  const snapshot = readKey(key)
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
        writeKey(
          key,
          readKey(key).map((q) =>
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
      writeKey(
        key,
        readKey(key).filter((q) => q.id !== item.id),
      )
      sent += 1
      continue
    }

    if (isNetworkError(failure)) {
      networkStopped = true
      break
    }

    const reason = translateError(failure)
    const nowIso = new Date().toISOString()
    writeKey(
      key,
      readKey(key).map((q) =>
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

  const remaining = readKey(key)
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
