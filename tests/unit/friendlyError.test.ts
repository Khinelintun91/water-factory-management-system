import { afterEach, describe, expect, it, vi } from 'vitest'
import {
  friendlyError,
  GENERIC_ERROR,
  NETWORK_ERROR,
  NO_PERMISSION,
  NOT_FOUND,
} from '../../src/lib/friendlyError'

// DB functions raise coded English errors (`raise exception 'code: detail'`
// in the migrations); PostgREST surfaces them as { message, code } objects.
// friendlyError is the only thing standing between those strings and staff
// who cannot read English, so every mapping is pinned here.
describe('friendlyError', () => {
  afterEach(() => {
    vi.restoreAllMocks()
  })

  it('translates the deposit limit, reusing both numbers', () => {
    expect(
      friendlyError({
        message: 'deposit_limit: exceeds deposit bottles by 5 — top-up 100000 MMK needed',
      }),
    ).toBe('အပေါင် ဗူး မလောက်ပါ — နောက်ထပ် 5 ဗူး အတွက် 100,000 ကျပ် ထပ်တင်ရန် လိုပါတယ်')
    expect(
      friendlyError(
        new Error('deposit_limit: exceeds deposit bottles by 12 — top-up 240000 MMK needed'),
      ),
    ).toBe('အပေါင် ဗူး မလောက်ပါ — နောက်ထပ် 12 ဗူး အတွက် 240,000 ကျပ် ထပ်တင်ရန် လိုပါတယ်')
  })

  it('translates the credit limit', () => {
    expect(friendlyError({ message: 'credit_limit: agent debt would exceed the credit limit' })).toBe(
      'ဒီ ကိုယ်စားလှယ်ရဲ့ ကြွေးကန့်သတ်ချက် ကျော်သွားပါမယ် — ဒီစာရင်း သွင်းလို့ မရပါ',
    )
  })

  it('translates a locked month, reusing the month from the message', () => {
    expect(friendlyError({ message: 'month_locked: 2026-10 is locked' })).toBe(
      '2026-10 လ ပိတ်ထားပြီးသားပါ — စာရင်း သွင်း/ပြင်/ဖျက် လို့ မရပါ',
    )
  })

  it('translates both same_day_only variants', () => {
    expect(
      friendlyError({ message: 'same_day_only: records can only be edited or deleted on the day they were created' }),
    ).toBe('ဒီနေ့ ဖန်တီးတဲ့ စာရင်းကိုပဲ ဒီနေ့ ပြင်/ဖျက် လို့ ရပါတယ်')
    expect(friendlyError({ message: 'same_day_only: entry_date must be today (Asia/Yangon)' })).toBe(
      'ဒီနေ့ ဖန်တီးတဲ့ စာရင်းကိုပဲ ဒီနေ့ ပြင်/ဖျက် လို့ ရပါတယ်',
    )
  })

  it('translates agent_closed and the legacy bottle_limit', () => {
    expect(friendlyError({ message: 'agent_closed: this agent has been closed out' })).toBe(
      'ဒီ ကိုယ်စားလှယ်က စာရင်း ပိတ်ပြီးသား ဖြစ်ပါတယ်',
    )
    expect(friendlyError({ message: 'bottle_limit: exceeds the bottle limit by 3 bottles' })).toBe(
      'ဗူး ကန့်သတ်ချက် ကျော်သွားပါတယ်',
    )
  })

  it('translates the admin user RPC codes', () => {
    expect(friendlyError('username_taken')).toBe('ဒီ username ကို တခြားသူ သုံးပြီးသား ဖြစ်ပါတယ်')
    expect(friendlyError('invalid_username')).toBe('username ပုံစံ မမှန်ပါ')
    expect(friendlyError('invalid_role')).toBe('ရာထူး ရွေးချယ်မှု မမှန်ပါ')
    expect(friendlyError({ message: 'agent_not_found' })).toBe(NOT_FOUND)
    expect(friendlyError({ message: 'user_not_found' })).toBe(NOT_FOUND)
  })

  it('translates the PIN length code, reusing the minimum from the code', () => {
    expect(friendlyError({ message: 'pin_must_be_4_to_12_digits' })).toBe(
      'PIN က 4 လုံးကနေ 12 လုံး အတွင်း ဖြစ်ရပါမယ်',
    )
    expect(friendlyError({ message: 'pin_must_be_6_to_12_digits' })).toBe(
      'PIN က 6 လုံးကနေ 12 လုံး အတွင်း ဖြစ်ရပါမယ်',
    )
  })

  it('maps the whole permission family to the no-permission text', () => {
    const cases = [
      'pin_change_owner_only: only the owner can set a PIN, through admin_reset_pin',
      'forbidden',
      'forbidden: owner only',
      'forbidden: owner/manager only',
      'owner_only',
      'owner_manager_only',
      'agent_detail_stats: not allowed',
      'inventory_totals: not allowed',
      'data_quality_scan: owner/manager only',
      'new row violates row-level security policy for table "daily_entries"',
    ]
    for (const message of cases) {
      expect(friendlyError({ message }), message).toBe(NO_PERMISSION)
    }
  })

  it('surfaces just the Burmese body of already-Burmese codes', () => {
    expect(friendlyError({ message: 'already_closed: စာရင်းပိတ်ပြီးသားပါ' })).toBe('စာရင်းပိတ်ပြီးသားပါ')
    expect(friendlyError({ message: 'already_paid: ဒီလအတွက် ပေးပြီးသားပါ' })).toBe('ဒီလအတွက် ပေးပြီးသားပါ')
    expect(friendlyError({ message: 'not_settled: စာရင်းမပိတ်ရသေးပါ' })).toBe('စာရင်းမပိတ်ရသေးပါ')
    expect(friendlyError({ message: 'receivable_open: ရရန်ကျန်ငွေ မရှင်းရသေးပါ' })).toBe(
      'ရရန်ကျန်ငွေ မရှင်းရသေးပါ',
    )
    expect(friendlyError({ message: 'bad_price: ယနေ့ ပေါက်ဈေး ထည့်ပါ' })).toBe('ယနေ့ ပေါက်ဈေး ထည့်ပါ')
    expect(friendlyError({ message: 'bad_returned: ပြန်အပ်ဘူး အရေအတွက် မမှန်ပါ' })).toBe(
      'ပြန်အပ်ဘူး အရေအတွက် မမှန်ပါ',
    )
  })

  it('still finds a coded error behind a table prefix (backup/export throws)', () => {
    expect(friendlyError(new Error('daily_entries: month_locked: 2026-09 is locked'))).toBe(
      '2026-09 လ ပိတ်ထားပြီးသားပါ — စာရင်း သွင်း/ပြင်/ဖျက် လို့ မရပါ',
    )
  })

  it('translates bottle-only collection DB error codes (migration 0049)', () => {
    expect(friendlyError({ message: 'entry_type_immutable: bottle-only entry cannot be changed to a delivery' })).toBe(
      'ရေပို့ မှတ်တမ်းနှင့် ဗူးခွံသီးသန့် မှတ်တမ်း အမျိုးအစား ပြောင်းလဲ၍ မရပါ — ဖျက်ပြီး အသစ်ထည့်ပါ',
    )
    expect(friendlyError({ message: 'bottle_only_no_cash: bottle-only entries cannot carry cash' })).toBe(
      'ဗူးခွံသီးသန့် ပြန်ယူ မှတ်တမ်းတွင် ငွေပမာဏ ထည့်၍ မရပါ',
    )
    expect(friendlyError({ message: 'invalid_entry_qty: delivered_qty or returned_qty must be positive' })).toBe(
      'ပို့သည့် ဗူး သို့မဟုတ် ပြန်အပ်သည့် ဗူး အရေအတွက် ထည့်ပါ',
    )
  })

  it('translates uniqueness violations by message and by SQLSTATE', () => {
    expect(
      friendlyError({
        message: 'duplicate key value violates unique constraint "disputes_open_unique"',
      }),
    ).toBe('ရှိပြီးသား မှတ်တမ်း ဖြစ်နေပါတယ်')
    expect(friendlyError({ message: 'some pg wording', code: '23505' })).toBe(
      'ရှိပြီးသား မှတ်တမ်း ဖြစ်နေပါတယ်',
    )
  })

  it('translates network failures', () => {
    expect(friendlyError(new TypeError('Failed to fetch'))).toBe(NETWORK_ERROR)
    expect(friendlyError('Failed to fetch')).toBe(NETWORK_ERROR)
    expect(friendlyError({ message: 'NetworkError when attempting to fetch resource.' })).toBe(
      NETWORK_ERROR,
    )
  })

  it('maps the damage-charge errors (migration 0042)', () => {
    expect(
      friendlyError({ message: 'damage_item_inactive: this damage item is not active' }),
    ).toBe('ဒီ ပစ္စည်းကို ပိတ်ထားပြီးသားပါ — စရိတ် မှတ်တမ်းတင်၍ မရပါ')
    expect(friendlyError({ message: 'damage_item_not_found' })).toBe(NOT_FOUND)
  })

  it('maps the edit-entry RPC and agent-immutable errors (migration 0048)', () => {
    expect(
      friendlyError({ message: 'agent_immutable: agent cannot be changed when editing an entry' }),
    ).toBe('မှတ်တမ်း ပြင်ဆင်ရာတွင် ကိုယ်စားလှယ်ကို ပြောင်းလဲ၍ မရပါ')
    expect(
      friendlyError({ message: 'change_reason_required: change reason must be at least 2 characters' }),
    ).toBe('ပြင်ရသည့် အကြောင်းအရင်း (အနည်းဆုံး ၂ လုံး) ရေးပါ')
    expect(friendlyError({ message: 'invalid_delivered_qty: delivered_qty must be positive' })).toBe(
      'ပို့သည့် ဗူး အရေအတွက် ထည့်ပါ',
    )
    expect(
      friendlyError({ message: 'invalid_returned_qty: returned_qty cannot be negative' }),
    ).toBe('ပြန်အပ်သည့် ဗူး အရေအတွက် မှန်ကန်စွာ ထည့်ပါ')
    expect(friendlyError({ message: 'invalid_cash: total cash cannot be negative' })).toBe(
      'လက်ခံရရှိငွေ ပမာဏ မှန်ကန်စွာ ထည့်ပါ',
    )
    expect(friendlyError({ message: 'entry_not_found' })).toBe(NOT_FOUND)
  })

  it('translates bottle stock and damage guard error codes (migration 0053)', () => {
    expect(
      friendlyError({ message: 'damage_qty_exceeds_held: qty 12 exceeds held bottles 5' }),
    ).toBe('ကိုယ်စားလှယ် ကိုင်ထားဗူး (5 ဗူး) ထက် ပိုများနေပါတယ်')
    expect(friendlyError({ message: 'closeout_missing_owner_only: ပျောက်ဗူးရှိသော စာရင်းပိတ်ခြင်းကို ပိုင်ရှင်သာ လုပ်ဆောင်နိုင်ပါသည်' })).toBe(
      'ပျောက်ဗူးရှိသော စာရင်းပိတ်ခြင်းကို ပိုင်ရှင်သာ လုပ်ဆောင်နိုင်ပါသည်',
    )
    expect(friendlyError({ message: 'already_initialized: bottle stock opening already exists' })).toBe(
      'ဗူးစတော့ စတင်သတ်မှတ်ပြီးသား ဖြစ်ပါတယ်',
    )
    expect(friendlyError({ message: 'opening_delete_blocked: cannot delete opening' })).toBe(
      'နောက်ဆက်တွဲ မှတ်တမ်းများ ရှိနေပြီဖြစ်၍ စတင်သတ်မှတ်ချက်ကို ဖျက်၍ မရပါ',
    )
    expect(friendlyError({ message: 'reason_required: reason must be at least 2 characters' })).toBe(
      'အကြောင်းရင်း (အနည်းဆုံး ၂ လုံး) ရေးပါ',
    )
    expect(friendlyError({ message: 'agent_archived: cannot charge' })).toBe(
      'ဒီ ကိုယ်စားလှယ်ကို သိမ်းဆည်းထားပြီးသား ဖြစ်ပါတယ်',
    )
  })

  it('translates Package C error codes (method CHECK, expenses > 0, invalid_receiver, agent_inactive)', () => {
    expect(
      friendlyError({
        message: 'new row for relation "agent_payments" violates check constraint "agent_payments_method_check"',
      }),
    ).toBe('ငွေပေးချေမှု နည်းလမ်း မမှန်ပါ — ငွေသား / KBZPay / WavePay / ဘဏ် ရွေးပါ')
    expect(
      friendlyError({
        message: 'new row for relation "expenses" violates check constraint "expenses_amount_positive"',
      }),
    ).toBe('ပမာဏ 0 ထက် ကြီးရပါမယ်')
    expect(
      friendlyError({ message: 'invalid_receiver: receiver must be an active staff, manager, or owner profile' }),
    ).toBe('လက်ခံသူ ရွေးချယ်မှု မမှန်ပါ — ဝန်ထမ်း/စီမံသူ အကောင့် ရွေးပါ')
    expect(
      friendlyError({ message: 'agent_inactive: cannot record entry for an inactive agent' }),
    ).toBe('ဒီ ကိုယ်စားလှယ်ကို ခဏရပ်ထားပါတယ် — စာရင်း သွင်း၍ မရပါ')
  })

  it('translates Pre-Pilot Hardening Pack 2 error codes (migration 0059)', () => {
    expect(friendlyError({ message: 'pin_must_be_8_to_12_digits' })).toBe(
      'PIN က 8 လုံးကနေ 12 လုံး အတွင်း ဖြစ်ရပါမယ်',
    )
    expect(friendlyError({ message: 'future_date_not_allowed: expense_date cannot be in the future' })).toBe(
      'အနာဂတ် ရက်စွဲဖြင့် မှတ်တမ်း ထည့်သွင်း၍ မရပါ',
    )
    expect(friendlyError({ message: 'future_month_not_allowed: cannot lock a future month' })).toBe(
      'အနာဂတ် လအတွက် လုပ်ဆောင်၍ မရပါ',
    )
    expect(friendlyError({ message: 'invalid_month: month must be first day of month' })).toBe(
      'လ ရွေးချယ်မှု မမှန်ပါ',
    )
    expect(friendlyError({ message: 'unlock_reason_required: reason must be at least 2 characters' })).toBe(
      'ပြန်ဖွင့်ရသည့် အကြောင်းရင်း (အနည်းဆုံး ၂ လုံး) ရေးပါ',
    )
    expect(friendlyError({ message: 'month_not_locked: 2026-10 is not locked' })).toBe(
      'ဒီလကို ပိတ်မထားပါ',
    )
    expect(friendlyError({ message: 'writeoff_note_required: note must be at least 2 characters' })).toBe(
      'ကြွေးပယ်ဖျက် အကြောင်းရင်း (အနည်းဆုံး ၂ လုံး) ရေးပါ',
    )
    expect(friendlyError({ message: 'self_payroll_forbidden: cannot edit or pay own payroll' })).toBe(
      'ကိုယ်တိုင်၏ လစာ/အပိုဆု/ကြိုတင်ငွေကို ပြင်ဆင်၍ မရပါ',
    )
    expect(friendlyError({ message: 'invalid_payroll_target: owner/co_owner/agent are not payroll targets' })).toBe(
      'ဒီအကောင့်သည် လစာပေးမည့် ဝန်ထမ်း မဟုတ်ပါ',
    )
    expect(friendlyError({ message: 'current_pin_required: current PIN is required to change own PIN' })).toBe(
      'လက်ရှိ PIN ထည့်ပါ',
    )
    expect(friendlyError({ message: 'current_pin_incorrect: current PIN does not match' })).toBe(
      'လက်ရှိ PIN မှားယွင်းနေပါသည်',
    )
    expect(friendlyError({ message: 'created_by_immutable: created_by cannot be changed' })).toBe(
      'မှတ်တမ်း ထည့်သွင်းသူကို ပြောင်းလဲ၍ မရပါ',
    )
    for (const code of [
      'expense_date_immutable',
      'deposit_date_immutable',
      'writeoff_date_immutable',
      'advance_date_immutable',
      'handover_date_immutable',
      'move_date_immutable',
      'month_immutable',
    ]) {
      expect(friendlyError({ message: `${code}: cannot change date/month` }), code).toBe(
        'မှတ်တမ်း ပြင်ဆင်ရာတွင် ရက်စွဲ/လ ကို ပြောင်းလဲ၍ မရပါ',
      )
    }
    for (const code of ['agent_id_immutable', 'user_id_immutable', 'employee_id_immutable']) {
      expect(friendlyError({ message: `${code}: cannot change subject` }), code).toBe(
        'မှတ်တမ်း ပြင်ဆင်ရာတွင် သက်ဆိုင်သူကို ပြောင်းလဲ၍ မရပါ',
      )
    }
  })

  it('passes through a message that is already Burmese', () => {
    expect(friendlyError({ message: 'တစ်ခုခု မှားနေပါတယ်' })).toBe('တစ်ခုခု မှားနေပါတယ်')
  })

  it('falls back to the generic message for unknown errors and logs the raw error', () => {
    const spy = vi.spyOn(console, 'error').mockImplementation(() => {})
    const raw = { message: 'canceling statement due to statement timeout', code: '57014' }
    expect(friendlyError(raw)).toBe(GENERIC_ERROR)
    expect(spy).toHaveBeenCalledWith('[friendlyError] unmapped error:', raw)
    expect(friendlyError(null)).toBe(GENERIC_ERROR)
    expect(friendlyError(undefined)).toBe(GENERIC_ERROR)
  })

  it('translates Fix Pack I Expenses error codes (migration 0067)', () => {
    expect(friendlyError({ message: 'invalid_title: အကြောင်းအရာ ထည့်ပါ' })).toBe(
      'အကြောင်းအရာ ထည့်ပါ',
    )
    expect(friendlyError({ message: 'category_required: အမျိုးအစား ရွေးပါ' })).toBe(
      'အမျိုးအစား ရွေးပါ',
    )
    expect(friendlyError({ message: 'invalid_category: အမျိုးအစား မတွေ့ပါ' })).toBe(
      'အမျိုးအစား မတွေ့ပါ',
    )
    expect(
      friendlyError({
        message: 'auto_category_reserved: စာရင်းပိတ် ဈေးကွာ အမျိုးအစားကို ကိုယ်တိုင် ရွေးချယ်၍ မရပါ',
      }),
    ).toBe('စာရင်းပိတ် ဈေးကွာ အမျိုးအစားကို ကိုယ်တိုင် ရွေးချယ်၍ မရပါ')
    expect(
      friendlyError({
        message: 'reserved_category_immutable: စာရင်းပိတ် ဈေးကွာ အမျိုးအစား အမည်ကို ပြောင်းလဲ၍ မရပါ',
      }),
    ).toBe('စာရင်းပိတ် ဈေးကွာ အမျိုးအစား အမည်ကို ပြောင်းလဲ၍ မရပါ')
    expect(
      friendlyError({
        message: 'new row for relation "expenses" violates check constraint "expenses_title_nonblank"',
      }),
    ).toBe('အကြောင်းအရာ ထည့်ပါ')
    expect(
      friendlyError({
        message:
          'new row for relation "expense_categories" violates check constraint "expense_categories_name_nonblank"',
      }),
    ).toBe('အမျိုးအစား အမည် ထည့်ပါ')
    expect(friendlyError({ message: 'expense_not_found' })).toBe(NOT_FOUND)
  })

  it('translates Fix Pack J Reports & Write-off error codes (migration 0068)', () => {
    expect(
      friendlyError({
        message: 'writeoff_exceeds_debt: ပယ်ဖျက်ပမာဏသည် ကိုယ်စားလှယ် လက်ရှိကြွေးကျန် (10,000 ကျပ်) ထက် ကျော်လွန်နေပါသည်',
      }),
    ).toBe('ပယ်ဖျက်ပမာဏသည် ကိုယ်စားလှယ် လက်ရှိကြွေးကျန် (10,000 ကျပ်) ထက် ကျော်လွန်နေပါသည်')
    expect(friendlyError({ message: 'invalid_date_range: ရက်စွဲ အပိုင်းအခြား မမှန်ပါ' })).toBe(
      'ရက်စွဲ အပိုင်းအခြား မမှန်ပါ',
    )
    expect(friendlyError({ message: 'agent_required: ကိုယ်စားလှယ် ရွေးပါ' })).toBe(
      'ကိုယ်စားလှယ် ရွေးပါ',
    )
  })

  it('translates Fix Pack K Inventory & Bottle Stock error codes (migration 0069)', () => {
    expect(
      friendlyError({
        message:
          'pre_opening_delete_blocked: ဗူးစတော့ စတင်သတ်မှတ်ချက် မတိုင်မီ ဗူးပျက်စီး မှတ်တမ်းကို ဖျက်၍ မရပါ',
      }),
    ).toBe('ဗူးစတော့ စတင်သတ်မှတ်ချက် မတိုင်မီ ဗူးပျက်စီး မှတ်တမ်းကို ဖျက်၍ မရပါ')
    expect(
      friendlyError({
        message: 'invalid_fleet_kind: ဝယ်ယူ သို့မဟုတ် စက်ရုံပျက်စီး အမျိုးအစား ရွေးပါ',
      }),
    ).toBe('ဝယ်ယူ သို့မဟုတ် စက်ရုံပျက်စီး အမျိုးအစား ရွေးပါ')
    expect(
      friendlyError({ message: 'invalid_qty: ဗူး အရေအတွက် 0 ထက် ကြီးရပါမယ်' }),
    ).toBe('ဗူး အရေအတွက် 0 ထက် ကြီးရပါမယ်')
    expect(friendlyError({ message: 'invalid_count: filled and empty counts must be >= 0' })).toBe(
      'အပြည့် နှင့် ဗူးခွံ အရေအတွက် မှန်ကန်စွာ ထည့်ပါ',
    )
    expect(friendlyError({ message: 'invalid_opening_qty: total fleet must be positive' })).toBe(
      'စက်ရုံပိုင် စုစုပေါင်း ဗူးအရေအတွက် 0 ထက် ကြီးရပါမယ်',
    )
    expect(friendlyError({ message: 'count_not_found' })).toBe(NOT_FOUND)
    expect(friendlyError({ message: 'fleet_event_not_found' })).toBe(NOT_FOUND)
    expect(friendlyError({ message: 'count_not_resolvable' })).toBe(
      'ဒီ ရေတွက်မှု မှတ်တမ်းကို ဖြေရှင်း၍ မရပါ',
    )
    expect(friendlyError({ message: 'count_diff_not_negative' })).toBe(
      'လျော့ဗူး မဟုတ်သဖြင့် စာရင်းလျှော့၍ မရပါ',
    )
    expect(friendlyError({ message: 'count_diff_not_positive' })).toBe(
      'ပိုဗူး မဟုတ်သဖြင့် အပိုစာရင်းညှိ၍ မရပါ',
    )
    expect(friendlyError({ message: 'fleet_opening_rpc_only' })).toBe(
      'စတင်သတ်မှတ်ချက်ကို ဗူးလက်ကျန် စာမျက်နှာမှသာ ထည့်သွင်းနိုင်ပါသည်',
    )
    expect(friendlyError({ message: 'fleet_damage_trigger_only' })).toBe(
      'ကိုယ်စားလှယ် ဗူးပျက်စီး မှတ်တမ်းကို ကိုယ်စားလှယ် ပျက်စီးမှု စာမျက်နှာမှသာ ထည့်သွင်းနိုင်ပါသည်',
    )
    expect(friendlyError({ message: 'fleet_closeout_only' })).toBe(
      'လုပ်ငန်းပိတ် ပျောက်ဗူး မှတ်တမ်းကို စာရင်းပိတ် လုပ်ငန်းစဉ်မှသာ ထည့်သွင်းနိုင်ပါသည်',
    )
    expect(friendlyError({ message: 'fleet_count_resolve_only' })).toBe(
      'ရေတွက်မှု ကွာဟချက် ဖြေရှင်းမှုကို ရေတွက်မှု စာမျက်နှာမှသာ လုပ်ဆောင်နိုင်ပါသည်',
    )
  })

  it('translates Fix Pack L Payroll error codes (migration 0070)', () => {
    expect(
      friendlyError({
        message:
          'payroll_already_paid: ဒီလအတွက် လစာ ပေးပြီးသားဖြစ်၍ အပိုဆု ထည့်/ပြင်/ဖျက် ၍ မရပါ',
      }),
    ).toBe('ဒီလအတွက် လစာ ပေးပြီးသားဖြစ်၍ အပိုဆု ထည့်/ပြင်/ဖျက် ၍ မရပါ')
    expect(
      friendlyError({
        message:
          'advance_has_repayments: ဤကြိုတင်ငွေကို လစာမှ ပြန်ဖြတ်ပြီးသား ရှိနေသဖြင့် ပြင်/ဖျက် ၍ မရပါ',
      }),
    ).toBe('ဤကြိုတင်ငွေကို လစာမှ ပြန်ဖြတ်ပြီးသား ရှိနေသဖြင့် ပြင်/ဖျက် ၍ မရပါ')
    expect(
      friendlyError({
        message: 'invalid_installment: လစဉ် ဖြတ်မည့် ပမာဏသည် ကြိုတင်ငွေ ပမာဏထက် မကျော်ရပါ',
      }),
    ).toBe('လစဉ် ဖြတ်မည့် ပမာဏသည် ကြိုတင်ငွေ ပမာဏထက် မကျော်ရပါ')
    expect(
      friendlyError({
        message: 'new row for relation "advances" violates check constraint "advances_installment_lte_amount"',
      }),
    ).toBe('လစဉ် ဖြတ်မည့် ပမာဏသည် ကြိုတင်ငွေ ပမာဏထက် မကျော်ရပါ')
    expect(friendlyError({ message: 'bonus_not_found' })).toBe(NOT_FOUND)
    expect(friendlyError({ message: 'advance_not_found' })).toBe(NOT_FOUND)
  })

  it('translates Fix Pack N UsersPage error codes (migration 0072)', () => {
    expect(
      friendlyError({ message: 'agent_closed_or_archived: target agent is closed or archived' }),
    ).toBe('စာရင်းပိတ်ပြီး သို့မဟုတ် သိမ်းထားသော ကိုယ်စားလှယ်အတွက် အကောင့် ဖွင့်၍ မရပါ')
    expect(
      friendlyError({ message: 'agent_login_exists: an active login already exists for this agent' }),
    ).toBe('ဒီ ကိုယ်စားလှယ်အတွက် အသုံးပြုနေသော အကောင့် ရှိပြီးသားပါ')
    expect(
      friendlyError({
        message: 'duplicate key value violates unique constraint "profiles_one_active_agent_login"',
      }),
    ).toBe('ဒီ ကိုယ်စားလှယ်အတွက် အသုံးပြုနေသော အကောင့် ရှိပြီးသားပါ')
    expect(
      friendlyError({ message: 'account_locked: account is temporarily locked due to failed attempts' }),
    ).toBe('PIN အကြိမ်များစွာ မှားထားသဖြင့် အကောင့် ခေတ္တပိတ်ထားပါသည် — ၁၅ မိနစ်ကြာမှ ပြန်စမ်းပါ')
    expect(friendlyError({ message: 'agent_id_required' })).toBe(
      'ကိုယ်စားလှယ် အကောင့်အတွက် ကိုယ်စားလှယ် ရွေးပါ',
    )
    expect(friendlyError({ message: 'last_owner: the final active owner account cannot be deactivated' })).toBe(
      'ပင်မပိုင်ရှင် အကောင့်ကို ပိတ်၍ မရပါ',
    )
  })
})
