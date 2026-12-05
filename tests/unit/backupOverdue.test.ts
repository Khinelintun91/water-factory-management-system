import { afterEach, describe, expect, it, vi } from 'vitest'
import { getLastBackupAt, isBackupOverdue } from '../../src/lib/backup'
import { supabase } from '../../src/lib/supabase'

const DAY = 24 * 60 * 60 * 1000
const ago = (ms: number) => new Date(Date.now() - ms).toISOString()

describe('isBackupOverdue', () => {
  it('is overdue when no backup has ever been taken', () => {
    expect(isBackupOverdue(null)).toBe(true)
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
