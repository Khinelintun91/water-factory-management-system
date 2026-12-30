/**
 * Pure validation, parsing, and live factory-name sync helpers for SettingsPage
 * (Fix Pack O — mirrors migration 0073 guard_app_settings_write rules).
 */

export const FACTORY_NAME_EVENT = 'wfms:factory-name-changed'
export const MAX_FACTORY_NAME_LEN = 120
export const MAX_FACTORY_PHONE_LEN = 120
export const MAX_FACTORY_ADDRESS_LEN = 300
export const MAX_BOTTLE_MONEY_MMK = 10_000_000
export const MIN_DEBT_ALERT_DAYS = 1
export const MAX_DEBT_ALERT_DAYS = 3650
export const MIN_REFRESH_SECONDS = 5
export const MAX_REFRESH_SECONDS = 3600

export interface AppSettingRow {
  key: string
  value: unknown
}

export interface FactorySettingsForm {
  factoryName: string
  factoryPhone: string
  factoryAddress: string
  defaultPrice: string
  defaultDeposit: string
  debtAlertDays: string
  refreshSeconds: string
}

export interface ParsedAppSettings extends FactorySettingsForm {
  lastBackupAt: string | null
}

function asString(v: unknown): string {
  return typeof v === 'string' ? v : v == null ? '' : String(v)
}

function asNumberString(v: unknown): string {
  if (typeof v === 'number' && Number.isFinite(v)) return String(v)
  if (typeof v === 'string' && v.trim() !== '' && Number.isFinite(Number(v))) return v.trim()
  return ''
}

function parseLastBackupValue(v: unknown): string | null {
  if (typeof v !== 'string') return null
  if (v.startsWith('"')) {
    try {
      const parsed: unknown = JSON.parse(v)
      return typeof parsed === 'string' ? parsed : v
    } catch {
      return v
    }
  }
  return v
}

export function parseAppSettingsRows(rows: readonly AppSettingRow[]): ParsedAppSettings {
  const map = new Map(rows.map((r) => [r.key, r.value]))
  return {
    factoryName: asString(map.get('factory_name')),
    factoryPhone: asString(map.get('factory_phone')),
    factoryAddress: asString(map.get('factory_address')),
    defaultPrice: asNumberString(map.get('default_price_per_bottle')),
    defaultDeposit: asNumberString(map.get('default_deposit_per_bottle')),
    debtAlertDays: asNumberString(map.get('debt_alert_days')) || '30',
    refreshSeconds: asNumberString(map.get('refresh_seconds')) || '30',
    lastBackupAt: parseLastBackupValue(map.get('last_backup_at')),
  }
}

export type FactorySettingsValidation =
  | {
      ok: true
      factoryName: string
      rows: { key: string; value: string | number }[]
    }
  | {
      ok: false
      error: string
    }

function parseNonNegInt(raw: string): number | null {
  const trimmed = raw.trim()
  if (trimmed === '') return 0
  if (!/^\d+$/.test(trimmed)) return null
  const n = Number(trimmed)
  if (!Number.isSafeInteger(n) || n < 0) return null
  return n
}

function parseStrictPositiveInt(raw: string): number | null {
  const trimmed = raw.trim()
  if (!/^\d+$/.test(trimmed)) return null
  const n = Number(trimmed)
  if (!Number.isSafeInteger(n)) return null
  return n
}

export function validateFactorySettings(form: FactorySettingsForm): FactorySettingsValidation {
  const name = form.factoryName.trim()
  if (!name) {
    return { ok: false, error: 'စက်ရုံ အမည် ထည့်ပါ' }
  }
  if (name.length > MAX_FACTORY_NAME_LEN) {
    return { ok: false, error: 'စက်ရုံ အမည် ၁၂၀ လုံးထက် မကျော်ရပါ' }
  }

  const phone = form.factoryPhone.trim()
  if (phone.length > MAX_FACTORY_PHONE_LEN) {
    return { ok: false, error: 'ဖုန်းနံပါတ် ၁၂၀ လုံးထက် မကျော်ရပါ' }
  }

  const address = form.factoryAddress.trim()
  if (address.length > MAX_FACTORY_ADDRESS_LEN) {
    return { ok: false, error: 'လိပ်စာ ၃၀၀ လုံးထက် မကျော်ရပါ' }
  }

  const price = parseNonNegInt(form.defaultPrice)
  if (price === null || price > MAX_BOTTLE_MONEY_MMK) {
    return { ok: false, error: 'ပုံမှန် ရေဈေး ပမာဏ မှန်ကန်စွာ ထည့်ပါ' }
  }

  const deposit = parseNonNegInt(form.defaultDeposit)
  if (deposit === null || deposit > MAX_BOTTLE_MONEY_MMK) {
    return { ok: false, error: 'ပုံမှန် အပေါင် ပမာဏ မှန်ကန်စွာ ထည့်ပါ' }
  }

  const days = parseStrictPositiveInt(form.debtAlertDays)
  if (days === null || days < MIN_DEBT_ALERT_DAYS || days > MAX_DEBT_ALERT_DAYS) {
    return { ok: false, error: 'ကြွေးသတိပေးရက် — ၁ မှ ၃၆၅၀ အတွင်း ထည့်ပါ' }
  }

  const secs = parseStrictPositiveInt(form.refreshSeconds)
  if (secs === null || secs < MIN_REFRESH_SECONDS || secs > MAX_REFRESH_SECONDS) {
    return { ok: false, error: 'အလိုအလျောက် ပြန်ဖွင့် စက္ကန့် — ၅ မှ ၃၆၀၀ အတွင်း ထည့်ပါ' }
  }

  return {
    ok: true,
    factoryName: name,
    rows: [
      { key: 'factory_name', value: name },
      { key: 'factory_phone', value: phone },
      { key: 'factory_address', value: address },
      { key: 'default_price_per_bottle', value: price },
      { key: 'default_deposit_per_bottle', value: deposit },
      { key: 'debt_alert_days', value: days },
      { key: 'refresh_seconds', value: secs },
    ],
  }
}

/** Notify App shell (`useFactoryName`) immediately when factory_name is saved. */
export function dispatchFactoryNameChanged(name: string): void {
  if (typeof window === 'undefined') return
  window.dispatchEvent(new CustomEvent<string>(FACTORY_NAME_EVENT, { detail: name }))
}
