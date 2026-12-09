import { describe, expect, it } from 'vitest'
import {
  formatAgentsSignedStripBalance,
  getInlineNumberPendingValue,
  sortAgentsNumericByCode,
  summarizeAgentAuditRow,
  validateAgentPhone,
} from '../../src/lib/agentsHelpers'
import { toEnglish } from '../../src/lib/i18n'

describe('Fix Pack G — validateAgentPhone (G4 / A14)', () => {
  it('accepts blank or valid Myanmar phone formats (7-15 digits)', () => {
    expect(validateAgentPhone('')).toBeNull()
    expect(validateAgentPhone('   ')).toBeNull()
    expect(validateAgentPhone('0912345678')).toBeNull()
    expect(validateAgentPhone('+95 9-1234-5678')).toBeNull()
    expect(validateAgentPhone('09 777 888 999')).toBeNull()
  })

  it('rejects letters/symbols and too-short/too-long digit counts', () => {
    expect(validateAgentPhone('abc-1234567')).not.toBeNull()
    expect(validateAgentPhone('091234')).not.toBeNull()
    expect(validateAgentPhone('0912345678901234')).not.toBeNull()
  })
})

describe('Fix Pack G — sortAgentsNumericByCode (G16 / A13)', () => {
  it('sorts numeric codes numerically, empty codes last, tie-breaking by name', () => {
    const sorted = sortAgentsNumericByCode([
      { code: '10', name: 'Ten' },
      { code: null, name: 'No Code B' },
      { code: '2', name: 'Two' },
      { code: '1', name: 'One' },
      { code: '', name: 'No Code A' },
    ])
    expect(sorted.map((a) => `${a.code ?? ''}:${a.name}`)).toEqual([
      '1:One',
      '2:Two',
      '10:Ten',
      ':No Code A',
      ':No Code B',
    ])
  })
})

describe('Fix Pack G — formatAgentsSignedStripBalance (G16 / A15)', () => {
  it('prefixes credit with + ပိုပေး and renders debt/zero plainly', () => {
    expect(formatAgentsSignedStripBalance(-5000)).toBe('+ ပိုပေး 5,000 ကျပ်')
    expect(formatAgentsSignedStripBalance(0)).toBe('0 ကျပ်')
    expect(formatAgentsSignedStripBalance(30000)).toBe('30,000 ကျပ်')
  })
})

describe('Fix Pack G — getInlineNumberPendingValue (G12 / A4)', () => {
  it('returns null when unchanged and candidate number when edited', () => {
    expect(getInlineNumberPendingValue(1000, '1000')).toBeNull()
    expect(getInlineNumberPendingValue(0, '')).toBeNull()
    expect(getInlineNumberPendingValue(1000, '1200')).toBe(1200)
    expect(getInlineNumberPendingValue(1000, '0')).toBe(0)
  })
})

describe('Fix Pack G — summarizeAgentAuditRow (G16)', () => {
  it('summarizes agents update diffs including pause/resume and money fields', () => {
    const res = summarizeAgentAuditRow({
      id: '1',
      table_name: 'agents',
      action: 'update',
      old_data: { default_unit_price: 1000, active: true, code: '01' },
      new_data: { default_unit_price: 1200, active: false, code: '02' },
      created_at: '2026-12-09T04:00:00Z',
    })
    expect(res.title).toBe('ကိုယ်စားလှယ် ပြင်ဆင်')
    expect(res.changes).toEqual([
      'ကုဒ်: 01 → 02',
      'ဈေးနှုန်း/ဗူး: 1,000 ကျပ် → 1,200 ကျပ်',
      'အခြေအနေ: သုံးနေဆဲ → နားထားသည်',
    ])
  })
})

describe('Fix Pack G — i18nDict coverage (G17)', () => {
  const MM = /[\u1000-\u109F\uAA60-\uAA7F]/
  it('translates key Fix Pack G Burmese strings with zero raw Myanmar left', () => {
    const samples = [
      'ပိုပေးငွေ ပြန်အမ်း',
      'ချိတ်ဆက်ပြီးရင် ပြန်ပြင်၍ မရပါ',
      'နားထားသည်',
      '✓ သိမ်း',
      '✗ မသိမ်း',
      'ကြွေးဟောင်းကောက်ငွေ မှတ်တမ်း (နောက်ဆုံး ၅၀)',
      'ပြောင်းလဲမှု မှတ်တမ်း (နောက်ဆုံး ၃၀)',
      'အပေါင်ဗူး မရှိပါ — ဈေးနှုန်း 0 ကျပ်ဖြင့် ပိတ်နိုင်ပါသည်',
    ]
    for (const s of samples) {
      expect(MM.test(toEnglish(s))).toBe(false)
    }
  })
})
