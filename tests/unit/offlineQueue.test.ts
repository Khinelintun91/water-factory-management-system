import { beforeEach, describe, expect, it, vi } from 'vitest'
import {
  clear,
  count,
  countBlocked,
  countPending,
  dismissBlockedItem,
  enqueue,
  flushQueueWithRpc,
  isNetworkError,
  markItemForceRetry,
  markItemPending,
  peekAll,
  removeAt,
  toCreateEntryRpcArgs,
  type CreateEntryRpcArgs,
  type EntryInsert,
} from '../../src/lib/offlineQueue'
import { friendlyError } from '../../src/lib/friendlyError'

// Minimal in-memory localStorage (the module reads the global at call
// time, so a plain stub is enough — no DOM needed).
class FakeStorage {
  private m = new Map<string, string>()
  getItem(k: string) { return this.m.has(k) ? this.m.get(k)! : null }
  setItem(k: string, v: string) { this.m.set(k, String(v)) }
  removeItem(k: string) { this.m.delete(k) }
}
const storage = new FakeStorage()
Object.defineProperty(globalThis, 'localStorage', { value: storage, configurable: true })

const payload = (agent: string, overrides?: Partial<EntryInsert>): EntryInsert => ({
  entry_date: '2026-11-29',
  agent_id: agent,
  delivered_qty: 5,
  returned_qty: 1,
  amount_collected: 2500,
  notes: 'test note',
  created_by: 'staff-1',
  received_by: 'staff-1',
  ...overrides,
})

beforeEach(() => clear())

describe('offlineQueue', () => {
  it('starts empty and tolerates corrupt storage', () => {
    expect(count()).toBe(0)
    storage.setItem('wfms-entry-queue', '{not json')
    expect(peekAll()).toEqual([])
    storage.setItem('wfms-entry-queue', '{"not":"an array"}')
    expect(peekAll()).toEqual([])
  })

  it('normalizes legacy queued items without dropping them', () => {
    storage.setItem(
      'wfms-entry-queue',
      JSON.stringify([{ payload: payload('agent-legacy'), queued_at: '2026-11-28T10:00:00Z' }]),
    )
    const items = peekAll()
    expect(items).toHaveLength(1)
    expect(items[0].status).toBe('pending')
    expect(items[0].blocked_reason).toBeNull()
    expect(items[0].payload.amount_collected).toBe(2500)
  })

  it('enqueues in FIFO order and removes by index', () => {
    enqueue(payload('agent-a'), { agent_name: 'Agent A', unit_price: 300 })
    enqueue(payload('agent-b'), { agent_name: 'Agent B', unit_price: 350 })
    expect(count()).toBe(2)
    expect(peekAll().map(q => q.payload.agent_id)).toEqual(['agent-a', 'agent-b'])
    expect(typeof peekAll()[0].queued_at).toBe('string')
    removeAt(0)
    expect(peekAll().map(q => q.payload.agent_id)).toEqual(['agent-b'])
    removeAt(99) // out of range: no-op, no throw
    expect(count()).toBe(1)
    clear()
    expect(count()).toBe(0)
  })

  it('classifies network errors vs server rule errors', () => {
    expect(isNetworkError(new TypeError('Failed to fetch'))).toBe(true)
    expect(isNetworkError(new Error('Network request failed'))).toBe(true)
    expect(isNetworkError(new Error('same_day_only: entry_date must be today'))).toBe(false)
    expect(isNetworkError(new Error('permission denied'))).toBe(false)
    expect(isNetworkError(null)).toBe(false)
  })

  it('replays queued entries via create_entry_with_payment RPC preserving cash and date', async () => {
    const item = enqueue(
      payload('agent-a', {
        entry_date: '2026-11-29',
        delivered_qty: 10,
        returned_qty: 2,
        amount_collected: 5000,
      }),
      { agent_name: 'Agent A', unit_price: 300 },
    )
    expect(toCreateEntryRpcArgs(item)).toEqual({
      p_agent_id: 'agent-a',
      p_delivered_qty: 10,
      p_returned_qty: 2,
      p_unit_price: 300,
      p_total_cash: 5000,
      p_received_by: 'staff-1',
      p_notes: 'test note',
      p_entry_date: '2026-11-29',
    })

    const calls: CreateEntryRpcArgs[] = []
    const res = await flushQueueWithRpc(
      async (args) => {
        calls.push(args)
        return { error: null }
      },
      friendlyError,
    )

    expect(calls).toHaveLength(1)
    expect(calls[0].p_total_cash).toBe(5000)
    expect(calls[0].p_entry_date).toBe('2026-11-29')
    expect(res).toEqual({ sent: 1, blocked: 0, pending: 0, networkStopped: false })
    expect(count()).toBe(0)
  })

  it('NEVER silently drops rule-rejected items (same_day_only / agent_inactive / month_locked); retains them as blocked with Burmese reason while flushing later items', async () => {
    const stale = enqueue(payload('agent-stale', { entry_date: '2026-11-28' }), {
      agent_name: 'Stale Agent',
    })
    const inactive = enqueue(payload('agent-inactive'), { agent_name: 'Inactive Agent' })
    const valid = enqueue(payload('agent-ok'), { agent_name: 'OK Agent' })

    const callRpc = vi.fn(async (args: CreateEntryRpcArgs) => {
      if (args.p_agent_id === 'agent-stale') {
        return { error: { message: 'same_day_only: entry_date must be today (Asia/Yangon)' } }
      }
      if (args.p_agent_id === 'agent-inactive') {
        return { error: { message: 'agent_inactive: cannot record entry for an inactive agent' } }
      }
      return { error: null }
    })

    const res = await flushQueueWithRpc(callRpc, friendlyError)
    expect(res).toEqual({ sent: 1, blocked: 2, pending: 0, networkStopped: false })
    expect(count()).toBe(2)
    expect(countBlocked()).toBe(2)
    expect(countPending()).toBe(0)

    const remaining = peekAll()
    expect(remaining.map((q) => q.id)).toEqual([stale.id, inactive.id])
    expect(remaining[0].status).toBe('blocked')
    expect(remaining[0].blocked_reason).toBe('ဒီနေ့ ဖန်တီးတဲ့ စာရင်းကိုပဲ ဒီနေ့ ပြင်/ဖျက် လို့ ရပါတယ်')
    expect(remaining[1].status).toBe('blocked')
    expect(remaining[1].blocked_reason).toBe('ဒီ ကိုယ်စားလှယ်ကို ခဏရပ်ထားပါတယ် — စာရင်း သွင်း၍ မရပါ')
    expect(remaining.some((q) => q.id === valid.id)).toBe(false)

    // Explicit user dismissal removes ONLY the dismissed item; retry works after unblocking.
    dismissBlockedItem(stale.id)
    expect(peekAll().map((q) => q.id)).toEqual([inactive.id])

    markItemPending(inactive.id)
    expect(countPending()).toBe(1)
    expect(countBlocked()).toBe(0)
  })

  it('halts replay on network error without marking items blocked or deleting them', async () => {
    enqueue(payload('agent-1'))
    enqueue(payload('agent-2'))

    const callRpc = vi.fn(async () => {
      throw new TypeError('Failed to fetch')
    })

    const res = await flushQueueWithRpc(callRpc, friendlyError)
    expect(res).toEqual({ sent: 0, blocked: 0, pending: 2, networkStopped: true })
    expect(callRpc).toHaveBeenCalledTimes(1)
    expect(count()).toBe(2)
    expect(countBlocked()).toBe(0)
  })

  it('blocks a queued duplicate with duplicate_suspected instead of auto-saving, and sends once force-confirmed', async () => {
    const dup = enqueue(payload('agent-dup'), { agent_name: 'Dup Agent', unit_price: 300 })
    const callRpc = vi.fn(async () => ({ error: null }))
    const checkDuplicate = vi.fn(async () => 'ထပ်နေနိုင်ပါတယ်: Dup Agent')

    const first = await flushQueueWithRpc(callRpc, friendlyError, { checkDuplicate })
    expect(first).toEqual({ sent: 0, blocked: 1, pending: 0, networkStopped: false })
    expect(callRpc).not.toHaveBeenCalled()
    expect(peekAll()[0].blocked_code).toBe('duplicate_suspected')
    expect(peekAll()[0].blocked_reason).toContain('Dup Agent')

    // User clicks "ထပ်ထည့်မည်" -> marks force_duplicate=true & retries cleanly.
    markItemForceRetry(dup.id)
    const second = await flushQueueWithRpc(callRpc, friendlyError, { checkDuplicate })
    expect(second).toEqual({ sent: 1, blocked: 0, pending: 0, networkStopped: false })
    expect(callRpc).toHaveBeenCalledTimes(1)
    expect(count()).toBe(0)
  })
})
