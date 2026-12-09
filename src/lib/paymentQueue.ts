// Per-user offline standalone-payment queue (Fix Pack F, U5/P9).
//
// Mirrors src/lib/offlineQueue.ts for PaymentsPage:
//   - Scoped strictly per signed-in user: `wfms-payment-queue-<auth uid>`.
//   - Stores the exact `create_standalone_payment` RPC payload including a
//     draft UUID `client_request_id` (M2/P9) so reconnect replays are
//     idempotent in Postgres.
//   - Server rule errors (same_day_only, month_locked, agent_closed, etc.)
//     move an item to `blocked` with a translated Burmese reason so the user
//     can inspect, retry, or dismiss it. Network failures pause flush cleanly.

import { generateClientRequestId, isNetworkError } from './offlineQueue'

export interface PaymentInsertPayload {
  payment_date: string
  agent_id: string
  amount: number
  method: string
  received_by: string | null
  notes: string | null
  created_by: string | null
  client_request_id: string
}

export type QueuedPaymentStatus = 'pending' | 'blocked'
export type PaymentBlockedCode = 'duplicate_suspected' | null

export interface QueuedPayment {
  id: string
  payload: PaymentInsertPayload
  queued_at: string
  agent_name?: string
  status: QueuedPaymentStatus
  blocked_code?: PaymentBlockedCode
  blocked_reason: string | null
  blocked_at: string | null
  force_duplicate?: boolean
}

export interface CreatePaymentRpcArgs {
  p_agent_id: string
  p_amount: number
  p_method: string
  p_received_by: string | null
  p_notes: string | null
  p_payment_date: string
  p_client_request_id: string
}

export interface FlushPaymentQueueResult {
  sent: number
  blocked: number
  pending: number
  networkStopped: boolean
}

export const PAYMENT_QUEUE_PREFIX = 'wfms-payment-queue'

export function paymentQueueStorageKey(userId: string): string {
  return `${PAYMENT_QUEUE_PREFIX}-${userId}`
}

function normalizePayment(raw: unknown, idx: number): QueuedPayment | null {
  if (!raw || typeof raw !== 'object') return null
  const r = raw as Record<string, unknown>
  if (!r.payload || typeof r.payload !== 'object') return null
  const p = r.payload as Record<string, unknown>
  if (typeof p.agent_id !== 'string' || typeof p.amount !== 'number') return null
  const status: QueuedPaymentStatus = r.status === 'blocked' ? 'blocked' : 'pending'
  const blocked_code: PaymentBlockedCode =
    r.blocked_code === 'duplicate_suspected' ? 'duplicate_suspected' : null
  return {
    id: typeof r.id === 'string' && r.id ? r.id : `pay-q-${idx}-${String(r.queued_at ?? '')}`,
    payload: {
      payment_date: typeof p.payment_date === 'string' ? p.payment_date : '',
      agent_id: p.agent_id,
      amount: p.amount,
      method: typeof p.method === 'string' ? p.method : 'cash',
      received_by: typeof p.received_by === 'string' ? p.received_by : null,
      notes: typeof p.notes === 'string' ? p.notes : null,
      created_by: typeof p.created_by === 'string' ? p.created_by : null,
      client_request_id:
        typeof p.client_request_id === 'string' && p.client_request_id
          ? p.client_request_id
          : generateClientRequestId(),
    },
    queued_at: typeof r.queued_at === 'string' ? r.queued_at : new Date().toISOString(),
    agent_name: typeof r.agent_name === 'string' ? r.agent_name : undefined,
    status,
    blocked_code,
    blocked_reason: typeof r.blocked_reason === 'string' ? r.blocked_reason : null,
    blocked_at: typeof r.blocked_at === 'string' ? r.blocked_at : null,
    force_duplicate: r.force_duplicate === true,
  }
}

function readKey(key: string): QueuedPayment[] {
  try {
    const raw = localStorage.getItem(key)
    if (!raw) return []
    const parsed: unknown = JSON.parse(raw)
    if (!Array.isArray(parsed)) return []
    const out: QueuedPayment[] = []
    for (let i = 0; i < parsed.length; i++) {
      const item = normalizePayment(parsed[i], i)
      if (item) out.push(item)
    }
    return out
  } catch {
    return []
  }
}

function writeKey(key: string, items: QueuedPayment[]): void {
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

export function peekAllPayments(userId: string | null | undefined): QueuedPayment[] {
  if (!userId) return []
  return readKey(paymentQueueStorageKey(userId))
}

export function enqueuePayment(
  payload: Omit<PaymentInsertPayload, 'client_request_id'> & { client_request_id?: string | null },
  meta: { agent_name?: string } | undefined,
  userId: string,
): QueuedPayment {
  const key = paymentQueueStorageKey(userId)
  const item: QueuedPayment = {
    id: generateClientRequestId(),
    payload: {
      ...payload,
      client_request_id: payload.client_request_id || generateClientRequestId(),
    },
    queued_at: new Date().toISOString(),
    agent_name: meta?.agent_name,
    status: 'pending',
    blocked_code: null,
    blocked_reason: null,
    blocked_at: null,
    force_duplicate: false,
  }
  writeKey(key, [...readKey(key), item])
  return item
}

export function dismissBlockedPayment(id: string, userId: string): void {
  const key = paymentQueueStorageKey(userId)
  writeKey(
    key,
    readKey(key).filter((item) => item.id !== id),
  )
}

export function markPaymentPending(id: string, userId: string): void {
  const key = paymentQueueStorageKey(userId)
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

export function markPaymentForceRetry(id: string, userId: string): void {
  const key = paymentQueueStorageKey(userId)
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

export function toCreatePaymentRpcArgs(item: QueuedPayment): CreatePaymentRpcArgs {
  return {
    p_agent_id: item.payload.agent_id,
    p_amount: item.payload.amount,
    p_method: item.payload.method,
    p_received_by: item.payload.received_by ?? item.payload.created_by ?? null,
    p_notes: item.payload.notes ?? null,
    p_payment_date: item.payload.payment_date,
    p_client_request_id: item.payload.client_request_id,
  }
}

export async function flushPaymentQueueWithRpc(
  callRpc: (args: CreatePaymentRpcArgs) => Promise<{ error: unknown | null }>,
  translateError: (err: unknown) => string,
  options: {
    userId: string
    retryBlocked?: boolean
    checkDuplicate?: (item: QueuedPayment) => Promise<string | null>
  },
): Promise<FlushPaymentQueueResult> {
  const key = paymentQueueStorageKey(options.userId)
  const retryBlocked = options.retryBlocked ?? false
  const checkDuplicate = options.checkDuplicate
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
      const res = await callRpc(toCreatePaymentRpcArgs(item))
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
