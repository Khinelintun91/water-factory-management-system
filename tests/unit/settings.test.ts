import { describe, expect, it } from 'vitest'
import { friendlyError } from '../../src/lib/friendlyError'
import {
  FACTORY_NAME_EVENT,
  dispatchFactoryNameChanged,
  parseAppSettingsRows,
  validateFactorySettings,
  type FactorySettingsForm,
} from '../../src/lib/settings'

const VALID_FORM: FactorySettingsForm = {
  factoryName: '  ရေသန့်စက်ရုံ  ',
  factoryPhone: '09-123456789',
  factoryAddress: 'ရန်ကုန်မြို့',
  defaultPrice: '1000',
  defaultDeposit: '5000',
  debtAlertDays: '30',
  refreshSeconds: '30',
}

describe('parseAppSettingsRows', () => {
  it('parses settings rows with safe defaults and decodes legacy double-encoded last_backup_at', () => {
    const parsed = parseAppSettingsRows([
      { key: 'factory_name', value: 'My Factory' },
      { key: 'default_price_per_bottle', value: 1200 },
      { key: 'default_deposit_per_bottle', value: 0 },
      { key: 'last_backup_at', value: JSON.stringify('2026-12-20T05:00:00.000Z') },
    ])
    expect(parsed).toEqual({
      factoryName: 'My Factory',
      factoryPhone: '',
      factoryAddress: '',
      defaultPrice: '1200',
      defaultDeposit: '0',
      debtAlertDays: '30',
      refreshSeconds: '30',
      lastBackupAt: '2026-12-20T05:00:00.000Z',
    })
  })
})

describe('validateFactorySettings', () => {
  it('accepts valid values, trims strings, and parses integer MMK/days/seconds', () => {
    const res = validateFactorySettings(VALID_FORM)
    expect(res.ok).toBe(true)
    if (!res.ok) return
    expect(res.factoryName).toBe('ရေသန့်စက်ရုံ')
    expect(res.rows).toEqual([
      { key: 'factory_name', value: 'ရေသန့်စက်ရုံ' },
      { key: 'factory_phone', value: '09-123456789' },
      { key: 'factory_address', value: 'ရန်ကုန်မြို့' },
      { key: 'default_price_per_bottle', value: 1000 },
      { key: 'default_deposit_per_bottle', value: 5000 },
      { key: 'debt_alert_days', value: 30 },
      { key: 'refresh_seconds', value: 30 },
    ])
  })

  it('rejects blank and overlong factory_name', () => {
    expect(validateFactorySettings({ ...VALID_FORM, factoryName: '   ' }).ok).toBe(false)
    expect(
      validateFactorySettings({ ...VALID_FORM, factoryName: 'က'.repeat(121) }).ok,
    ).toBe(false)
  })

  it('rejects overlong phone/address and invalid money/days/refresh', () => {
    expect(
      validateFactorySettings({ ...VALID_FORM, factoryPhone: '9'.repeat(121) }).ok,
    ).toBe(false)
    expect(
      validateFactorySettings({ ...VALID_FORM, factoryAddress: 'A'.repeat(301) }).ok,
    ).toBe(false)
    expect(validateFactorySettings({ ...VALID_FORM, defaultPrice: '-1' }).ok).toBe(false)
    expect(validateFactorySettings({ ...VALID_FORM, defaultDeposit: '10000001' }).ok).toBe(false)
    expect(validateFactorySettings({ ...VALID_FORM, debtAlertDays: '0' }).ok).toBe(false)
    expect(validateFactorySettings({ ...VALID_FORM, debtAlertDays: '3651' }).ok).toBe(false)
    expect(validateFactorySettings({ ...VALID_FORM, refreshSeconds: '4' }).ok).toBe(false)
    expect(validateFactorySettings({ ...VALID_FORM, refreshSeconds: '3601' }).ok).toBe(false)
  })

  it('treats blank defaultPrice / defaultDeposit as 0', () => {
    const res = validateFactorySettings({
      ...VALID_FORM,
      defaultPrice: '',
      defaultDeposit: '',
    })
    expect(res.ok).toBe(true)
    if (!res.ok) return
    expect(res.rows.find((r) => r.key === 'default_price_per_bottle')?.value).toBe(0)
    expect(res.rows.find((r) => r.key === 'default_deposit_per_bottle')?.value).toBe(0)
  })
})

describe('dispatchFactoryNameChanged', () => {
  it('is safe in Node environments without window and uses expected event name', () => {
    expect(FACTORY_NAME_EVENT).toBe('wfms:factory-name-changed')
    expect(() => dispatchFactoryNameChanged('Test Factory')).not.toThrow()
  })
})

describe('friendlyError migration 0073 mappings', () => {
  it('maps every 0073 app_settings validation error code to Burmese', () => {
    expect(friendlyError('factory_name_blank: factory_name cannot be blank')).toBe(
      'စက်ရုံ အမည် ထည့်ပါ',
    )
    expect(friendlyError('factory_name_too_long: max 120')).toBe(
      'စက်ရုံ အမည် ၁၂၀ လုံးထက် မကျော်ရပါ',
    )
    expect(friendlyError('setting_invalid_phone: too long')).toBe(
      'ဖုန်းနံပါတ် ၁၂၀ လုံးထက် မကျော်ရပါ',
    )
    expect(friendlyError('setting_invalid_address: too long')).toBe(
      'လိပ်စာ ၃၀၀ လုံးထက် မကျော်ရပါ',
    )
    expect(friendlyError('setting_invalid_money: bad')).toBe(
      'ပုံမှန် ဈေး/အပေါင် ပမာဏ မှန်ကန်စွာ ထည့်ပါ',
    )
    expect(friendlyError('setting_invalid_days: bad')).toBe(
      'ကြွေးသတိပေးရက် — ၁ မှ ၃၆၅၀ အတွင်း ထည့်ပါ',
    )
    expect(friendlyError('setting_invalid_refresh: bad')).toBe(
      'အလိုအလျောက် ပြန်ဖွင့် စက္ကန့် — ၅ မှ ၃၆၀၀ အတွင်း ထည့်ပါ',
    )
    expect(friendlyError('setting_invalid_timestamp: bad')).toBe(
      'Backup အချိန် ပုံစံ မမှန်ပါ',
    )
  })
})
