import { afterEach, describe, expect, it, vi } from 'vitest'
import { BACKUP_TABLES, exportBackup, getLastBackupAt, isBackupOverdue } from '../../src/lib/backup'
import { supabase } from '../../src/lib/supabase'

const DAY = 24 * 60 * 60 * 1000
const ago = (ms: number) => new Date(Date.now() - ms).toISOString()

describe('isBackupOverdue', () => {
  it('is overdue when no backup has ever been taken or string is blank', () => {
    expect(isBackupOverdue(null)).toBe(true)
    expect(isBackupOverdue('')).toBe(true)
    expect(isBackupOverdue('   ')).toBe(true)
  })

  it('is fail-safe overdue when last_backup_at is unparseable / corrupted (O3)', () => {
    expect(isBackupOverdue('not-a-valid-date')).toBe(true)
    expect(isBackupOverdue('2026-99-99T99:99:99Z')).toBe(true)
  })

  it('is not overdue for a fresh or recent backup', () => {
    expect(isBackupOverdue(ago(0))).toBe(false)
    expect(isBackupOverdue(ago(6 * DAY))).toBe(false)
  })

  it('is overdue at and beyond 7 days', () => {
    expect(isBackupOverdue(ago(7 * DAY))).toBe(true)
    expect(isBackupOverdue(ago(30 * DAY))).toBe(true)
  })
})

describe('BACKUP_TABLES pagination keys (O3)', () => {
  it('orders every exported table by a unique key (never non-unique created_at)', () => {
    expect(BACKUP_TABLES.length).toBeGreaterThanOrEqual(29)
    for (const entry of BACKUP_TABLES) {
      expect(entry.orderBy).not.toBe('created_at')
    }
    const bottleCounts = BACKUP_TABLES.find((t) => t.table === 'bottle_counts')
    const fleetEvents = BACKUP_TABLES.find((t) => t.table === 'fleet_events')
    expect(bottleCounts?.orderBy).toBe('id')
    expect(fleetEvents?.orderBy).toBe('id')
  })
})

describe('exportBackup stamp and blob cleanup (O3)', () => {
  afterEach(() => {
    vi.useRealTimers()
    vi.restoreAllMocks()
  })

  it('upserts last_backup_at and delays URL.revokeObjectURL for mobile download safety', async () => {
    vi.useFakeTimers()

    const upsert = vi.fn().mockResolvedValue({ error: null })
    const range = vi.fn().mockResolvedValue({ data: [], error: null })
    const order = vi.fn().mockReturnValue({ range })
    const select = vi.fn().mockReturnValue({ order })
    vi.spyOn(supabase, 'from').mockImplementation((table: string) => {
      if (table === 'app_settings') {
        return { select, upsert } as never
      }
      return { select } as never
    })

    const createObjectURL = vi.fn().mockReturnValue('blob:mock-backup')
    const revokeObjectURL = vi.fn()
    vi.stubGlobal('URL', { createObjectURL, revokeObjectURL })

    const click = vi.fn()
    const fakeAnchor = { href: '', download: '', click }
    vi.stubGlobal('document', {
      createElement: vi.fn().mockReturnValue(fakeAnchor),
    })

    const res = await exportBackup()
    expect(res.filename).toMatch(/^backup-\d{4}-\d{2}-\d{2}\.json$/)
    expect(click).toHaveBeenCalledTimes(1)

    // Delayed revoke: NOT revoked synchronously right after click.
    expect(revokeObjectURL).not.toHaveBeenCalled()
    vi.advanceTimersByTime(10_000)
    expect(revokeObjectURL).toHaveBeenCalledWith('blob:mock-backup')

    // Stamped with upsert (onConflict: 'key'), not update.
    expect(upsert).toHaveBeenCalledTimes(1)
    expect(upsert).toHaveBeenCalledWith(
      expect.objectContaining({ key: 'last_backup_at', value: expect.any(String) }),
      { onConflict: 'key' },
    )

    vi.unstubAllGlobals()
  })
})

describe('getLastBackupAt', () => {
  afterEach(() => {
    vi.restoreAllMocks()
  })

  function mockAppSettingsResponse(result: { data: unknown; error: { message: string } | null }) {
    const maybeSingle = vi.fn().mockResolvedValue(result)
    const eq = vi.fn().mockReturnValue({ maybeSingle })
    const select = vi.fn().mockReturnValue({ eq })
    vi.spyOn(supabase, 'from').mockReturnValue({ select } as never)
  }

  it('returns { ok: false, error } on database/network error instead of null', async () => {
    mockAppSettingsResponse({ data: null, error: { message: 'Failed to fetch' } })
    expect(await getLastBackupAt()).toEqual({ ok: false, error: 'Failed to fetch' })
  })

  it('returns { ok: true, value: null } when app_settings value is null (never backed up)', async () => {
    mockAppSettingsResponse({ data: { value: null }, error: null })
    expect(await getLastBackupAt()).toEqual({ ok: true, value: null })
  })

  it('returns { ok: true, value } for plain and legacy double-encoded ISO strings', async () => {
    const iso = '2026-12-01T10:00:00.000Z'
    mockAppSettingsResponse({ data: { value: iso }, error: null })
    expect(await getLastBackupAt()).toEqual({ ok: true, value: iso })

    mockAppSettingsResponse({ data: { value: JSON.stringify(iso) }, error: null })
    expect(await getLastBackupAt()).toEqual({ ok: true, value: iso })
  })
})
