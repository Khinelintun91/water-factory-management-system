import { formatMMK } from './types'
import { isNetworkError } from './offlineQueue'

/**
 * Translate a raw database / PostgREST error into a Burmese message a staff
 * member can act on. DB functions raise coded English errors (raised in the
 * migrations as `raise exception 'code: detail'`); those strings used to be
 * shown to users verbatim. This is the single place that maps them.
 *
 * Rules:
 *  - Known codes map to fixed Burmese text; numbers embedded in the raw
 *    message (deposit shortfall, locked month, PIN minimum) are parsed out
 *    and reused.
 *  - Codes whose detail is already Burmese in the DB (already_closed,
 *    already_paid, …) surface just that Burmese detail.
 *  - A message that already contains Myanmar script and matches no known
 *    code is shown as-is — it is already in the user's language.
 *  - Anything else is logged to the console for diagnosis and replaced with
 *    a generic Burmese retry message. Raw English never reaches the screen.
 */

export const NO_PERMISSION = 'ဒီ လုပ်ဆောင်ချက်ကို လုပ်ခွင့် မရှိပါ'
export const NOT_FOUND = 'ရှာမတွေ့ပါ — မှတ်တမ်း မရှိပါ'
export const NETWORK_ERROR =
  'အင်တာနက် ချိတ်ဆက်မှု ပြဿနာ ဖြစ်နေပါတယ် — ခဏနေ ထပ်မံ ကြိုးစားပါ'
export const GENERIC_ERROR =
  'သိမ်းဆည်းရာတွင် ပြဿနာ တစ်ခု ဖြစ်ပွားခဲ့ပါတယ် — ထပ်မံ ကြိုးစားကြည့်ပါ'

const MYANMAR = /[\u1000-\u109F]/

/** Codes whose DB detail (after `code: `) is already Burmese — show the detail. */
const BURMESE_BODY_CODES = [
  'already_closed',
  'already_paid',
  'not_settled',
  'receivable_open',
  'bad_price',
  'bad_returned',
  'invalid_name',
  'duplicate_code',
  'invalid_phone',
  'invalid_link_profile',
  'self_handover_locked',
  'note_required',
  'invalid_received',
  'invalid_employee',
  'invalid_employee_role',
  'invalid_date',
  'invalid_title',
  'category_required',
  'invalid_category',
  'auto_category_reserved',
  'reserved_category_immutable',
  'writeoff_exceeds_debt',
  'invalid_date_range',
  'agent_required',
  'pre_opening_delete_blocked',
  'invalid_fleet_kind',
  'invalid_qty',
  'payroll_already_paid',
  'advance_has_repayments',
  'invalid_installment',
] as const

function rawMessage(err: unknown): string {
  if (typeof err === 'string') return err
  if (err instanceof Error) return err.message
  const m = (err as { message?: unknown } | null | undefined)?.message
  return typeof m === 'string' ? m : String(err ?? '')
}

function errorCode(err: unknown): string | null {
  const c = (err as { code?: unknown } | null | undefined)?.code
  return typeof c === 'string' ? c : null
}

export function friendlyError(err: unknown): string {
  const msg = rawMessage(err)

  // Connectivity first — a TypeError / fetch failure carries no rule code.
  if (isNetworkError(err) || isNetworkError(msg)) return NETWORK_ERROR

  // Deposit shortfall: 'deposit_limit: exceeds deposit bottles by 5 — top-up
  // 100000 MMK needed' — reuse both numbers.
  const dep = msg.match(
    /deposit_limit:\s*exceeds deposit bottles by\s+([\d,]+)\s*—\s*top-up\s+([\d,]+)\s*MMK needed/i,
  )
  if (dep) {
    const bottles = dep[1]
    const topUp = Number(dep[2].replace(/,/g, ''))
    return `အပေါင် ဗူး မလောက်ပါ — နောက်ထပ် ${bottles} ဗူး အတွက် ${formatMMK(topUp)} ထပ်တင်ရန် လိုပါတယ်`
  }
  if (msg.includes('deposit_limit'))
    return 'အပေါင် ဗူး မလောက်ပါ — အပေါင် ထပ်တင်ရန် လိုပါတယ်'

  // Locked month: 'month_locked: 2026-10 is locked' — reuse the month.
  const lock = msg.match(/month_locked:\s*(\S+)\s+is locked/i)
  if (lock) return `${lock[1]} လ ပိတ်ထားပြီးသားပါ — စာရင်း သွင်း/ပြင်/ဖျက် လို့ မရပါ`
  if (msg.includes('month_locked'))
    return 'ဒီလ ပိတ်ထားပြီးသားပါ — စာရင်း သွင်း/ပြင်/ဖျက် လို့ မရပါ'

  if (msg.includes('credit_limit'))
    return 'ဒီ ကိုယ်စားလှယ်ရဲ့ ကြွေးကန့်သတ်ချက် ကျော်သွားပါမယ် — ဒီစာရင်း သွင်းလို့ မရပါ'

  if (msg.includes('same_day_only'))
    return 'ဒီနေ့ ဖန်တီးတဲ့ စာရင်းကိုပဲ ဒီနေ့ ပြင်/ဖျက် လို့ ရပါတယ်'

  if (msg.includes('agent_closed_or_archived'))
    return 'စာရင်းပိတ်ပြီး သို့မဟုတ် သိမ်းထားသော ကိုယ်စားလှယ်အတွက် အကောင့် ဖွင့်၍ မရပါ'
  if (msg.includes('agent_closed')) return 'ဒီ ကိုယ်စားလှယ်က စာရင်း ပိတ်ပြီးသား ဖြစ်ပါတယ်'
  if (msg.includes('agent_archived')) return 'ဒီ ကိုယ်စားလှယ်ကို သိမ်းဆည်းထားပြီးသား ဖြစ်ပါတယ်'
  if (msg.includes('agent_inactive')) return 'ဒီ ကိုယ်စားလှယ်ကို ခဏရပ်ထားပါတယ် — စာရင်း သွင်း၍ မရပါ'

  // Damage charges (migration 0042 + 0053)
  if (msg.includes('damage_item_inactive'))
    return 'ဒီ ပစ္စည်းကို ပိတ်ထားပြီးသားပါ — စရိတ် မှတ်တမ်းတင်၍ မရပါ'
  if (msg.includes('damage_item_not_found')) return NOT_FOUND
  if (msg.includes('damage_item_required')) return 'ပစ္စည်း ရွေးပါ'
  const dmgExceeds = msg.match(/damage_qty_exceeds_held:\s*qty\s+(\d+)\s+exceeds held bottles\s+(-?\d+)/i)
  if (dmgExceeds) {
    return `ကိုယ်စားလှယ် ကိုင်ထားဗူး (${Number(dmgExceeds[2]).toLocaleString('en-US')} ဗူး) ထက် ပိုများနေပါတယ်`
  }
  if (msg.includes('damage_qty_exceeds_held'))
    return 'ကိုယ်စားလှယ် ကိုင်ထားဗူးထက် ပိုများနေပါတယ်'

  // Bottle stock (migrations 0053 + 0069)
  if (msg.includes('closeout_missing_owner_only'))
    return 'ပျောက်ဗူးရှိသော စာရင်းပိတ်ခြင်းကို ပိုင်ရှင်သာ လုပ်ဆောင်နိုင်ပါသည်'
  if (msg.includes('already_initialized'))
    return 'ဗူးစတော့ စတင်သတ်မှတ်ပြီးသား ဖြစ်ပါတယ်'
  if (msg.includes('stock_not_initialized'))
    return 'ဗူးစတော့ စတင်သတ်မှတ်ချက် အရင်ထည့်ပါ'
  if (msg.includes('opening_delete_blocked') && !msg.includes('pre_opening_delete_blocked'))
    return 'နောက်ဆက်တွဲ မှတ်တမ်းများ ရှိနေပြီဖြစ်၍ စတင်သတ်မှတ်ချက်ကို ဖျက်၍ မရပါ'
  if (msg.includes('fleet_damage_cascade_only'))
    return 'ပျက်စီးမှု မှတ်တမ်းကို မူရင်းနေရာမှ ဖျက်မှသာ ဤစာရင်း ပယ်ဖျက်ပါမည်'
  if (msg.includes('fleet_closeout_immutable'))
    return 'လုပ်ငန်းပိတ် ပျောက်ဗူး မှတ်တမ်းကို ဖျက်၍ မရပါ'
  if (msg.includes('invalid_count'))
    return 'အပြည့် နှင့် ဗူးခွံ အရေအတွက် မှန်ကန်စွာ ထည့်ပါ'
  if (msg.includes('invalid_opening_qty'))
    return 'စက်ရုံပိုင် စုစုပေါင်း ဗူးအရေအတွက် 0 ထက် ကြီးရပါမယ်'
  if (msg.includes('count_not_resolvable'))
    return 'ဒီ ရေတွက်မှု မှတ်တမ်းကို ဖြေရှင်း၍ မရပါ'
  if (msg.includes('count_diff_not_negative'))
    return 'လျော့ဗူး မဟုတ်သဖြင့် စာရင်းလျှော့၍ မရပါ'
  if (msg.includes('count_diff_not_positive'))
    return 'ပိုဗူး မဟုတ်သဖြင့် အပိုစာရင်းညှိ၍ မရပါ'
  if (msg.includes('fleet_opening_rpc_only'))
    return 'စတင်သတ်မှတ်ချက်ကို ဗူးလက်ကျန် စာမျက်နှာမှသာ ထည့်သွင်းနိုင်ပါသည်'
  if (msg.includes('fleet_damage_trigger_only'))
    return 'ကိုယ်စားလှယ် ဗူးပျက်စီး မှတ်တမ်းကို ကိုယ်စားလှယ် ပျက်စီးမှု စာမျက်နှာမှသာ ထည့်သွင်းနိုင်ပါသည်'
  if (msg.includes('fleet_closeout_only'))
    return 'လုပ်ငန်းပိတ် ပျောက်ဗူး မှတ်တမ်းကို စာရင်းပိတ် လုပ်ငန်းစဉ်မှသာ ထည့်သွင်းနိုင်ပါသည်'
  if (msg.includes('fleet_count_resolve_only'))
    return 'ရေတွက်မှု ကွာဟချက် ဖြေရှင်းမှုကို ရေတွက်မှု စာမျက်နှာမှသာ လုပ်ဆောင်နိုင်ပါသည်'
  if (
    (msg.includes('reason_required') &&
      !msg.includes('change_reason_required') &&
      !msg.includes('unlock_reason_required')) ||
    msg.includes('fleet_events_reason_check')
  )
    return 'အကြောင်းရင်း (အနည်းဆုံး ၂ လုံး) ရေးပါ'
  // Pre-pilot hardening (migration 0058)
  if (msg.includes('single_owner_only') || msg.includes('profiles_one_active_owner'))
    return 'ပိုင်ရှင် အကောင့် တစ်ခု ရှိပြီးသားပါ — ပိုင်ရှင် အကောင့် ထပ်ဖွင့်၍ မရပါ'
  if (msg.includes('profile_username_immutable'))
    return 'အသုံးပြုသူ အမည် (username) ကို ပြောင်းလဲ၍ မရပါ'
  if (msg.includes('profile_role_immutable'))
    return 'အကောင့် အခန်းကဏ္ဍကို တိုက်ရိုက် ပြောင်းလဲ၍ မရပါ'
  if (msg.includes('profile_agent_link_immutable'))
    return 'ကိုယ်စားလှယ် ချိတ်ဆက်မှုကို ပြောင်းလဲ၍ မရပါ'
  if (msg.includes('settlement_expense_immutable'))
    return 'စာရင်းပိတ် ဈေးကွာ အသုံးစရိတ်ကို ပြင်ဆင်/ဖျက်သိမ်း၍ မရပါ'
  if (msg.includes('settlement_expense_rpc_only'))
    return 'စာရင်းပိတ် အသုံးစရိတ်ကို စာရင်းပိတ် လုပ်ငန်းစဉ်မှသာ ထည့်သွင်းနိုင်ပါသည်'
  if (msg.includes('audit_log_immutable'))
    return 'ပြောင်းလဲမှု မှတ်တမ်းကို ပြင်ဆင်/ဖျက်သိမ်း၍ မရပါ'

  // Pre-pilot hardening Pack 2 (migration 0059)
  if (msg.includes('future_date_not_allowed'))
    return 'အနာဂတ် ရက်စွဲဖြင့် မှတ်တမ်း ထည့်သွင်း၍ မရပါ'
  if (msg.includes('future_month_not_allowed'))
    return 'အနာဂတ် လအတွက် လုပ်ဆောင်၍ မရပါ'
  if (msg.includes('invalid_month'))
    return 'လ ရွေးချယ်မှု မမှန်ပါ'
  if (msg.includes('unlock_reason_required'))
    return 'ပြန်ဖွင့်ရသည့် အကြောင်းရင်း (အနည်းဆုံး ၂ လုံး) ရေးပါ'
  if (msg.includes('month_not_locked'))
    return 'ဒီလကို ပိတ်မထားပါ'
  if (msg.includes('writeoff_note_required'))
    return 'ကြွေးပယ်ဖျက် အကြောင်းရင်း (အနည်းဆုံး ၂ လုံး) ရေးပါ'
  if (msg.includes('self_payroll_forbidden'))
    return 'ကိုယ်တိုင်၏ လစာ/အပိုဆု/ကြိုတင်ငွေကို ပြင်ဆင်၍ မရပါ'
  if (msg.includes('invalid_payroll_target'))
    return 'ဒီအကောင့်သည် လစာပေးမည့် ဝန်ထမ်း မဟုတ်ပါ'
  if (msg.includes('current_pin_required'))
    return 'လက်ရှိ PIN ထည့်ပါ'
  if (msg.includes('current_pin_incorrect'))
    return 'လက်ရှိ PIN မှားယွင်းနေပါသည်'
  if (msg.includes('created_by_immutable'))
    return 'မှတ်တမ်း ထည့်သွင်းသူကို ပြောင်းလဲ၍ မရပါ'
  if (
    msg.includes('expense_date_immutable') ||
    msg.includes('deposit_date_immutable') ||
    msg.includes('writeoff_date_immutable') ||
    msg.includes('advance_date_immutable') ||
    msg.includes('handover_date_immutable') ||
    msg.includes('move_date_immutable') ||
    msg.includes('month_immutable')
  )
    return 'မှတ်တမ်း ပြင်ဆင်ရာတွင် ရက်စွဲ/လ ကို ပြောင်းလဲ၍ မရပါ'
  if (
    msg.includes('agent_id_immutable') ||
    msg.includes('user_id_immutable') ||
    msg.includes('employee_id_immutable')
  )
    return 'မှတ်တမ်း ပြင်ဆင်ရာတွင် သက်ဆိုင်သူကို ပြောင်းလဲ၍ မရပါ'

  if (msg.includes('recount_not_matched'))
    return 'ကိုက်ညီသော ပြန်ရေတွက်မှု မရှိသေးပါ'
  if (msg.includes('count_not_open'))
    return 'ဒီ ရေတွက်မှု မှတ်တမ်းကို ဖြေရှင်းပြီးသား ဖြစ်ပါတယ်'

  // Legacy bottle cap (superseded by the deposit rule in migration 0039,
  // but older function versions may still raise it).
  if (msg.includes('bottle_limit')) return 'ဗူး ကန့်သတ်ချက် ကျော်သွားပါတယ်'

  // Codes whose detail is already Burmese — surface just the detail.
  for (const code of BURMESE_BODY_CODES) {
    const at = msg.indexOf(`${code}:`)
    if (at >= 0) {
      const body = msg.slice(at + code.length + 1).trim()
      if (MYANMAR.test(body)) return body
    }
  }

  // Admin user RPC codes (admin_create_user / admin_reset_pin / profiles triggers).
  if (msg.includes('username_taken')) return 'ဒီ username ကို တခြားသူ သုံးပြီးသား ဖြစ်ပါတယ်'
  if (msg.includes('invalid_username')) return 'username ပုံစံ မမှန်ပါ'
  if (msg.includes('invalid_role')) return 'ရာထူး ရွေးချယ်မှု မမှန်ပါ'
  if (msg.includes('agent_id_required')) return 'ကိုယ်စားလှယ် အကောင့်အတွက် ကိုယ်စားလှယ် ရွေးပါ'
  if (msg.includes('agent_login_exists') || msg.includes('profiles_one_active_agent_login'))
    return 'ဒီ ကိုယ်စားလှယ်အတွက် အသုံးပြုနေသော အကောင့် ရှိပြီးသားပါ'
  if (msg.includes('account_locked'))
    return 'PIN အကြိမ်များစွာ မှားထားသဖြင့် အကောင့် ခေတ္တပိတ်ထားပါသည် — ၁၅ မိနစ်ကြာမှ ပြန်စမ်းပါ'
  if (msg.includes('last_owner')) return 'ပင်မပိုင်ရှင် အကောင့်ကို ပိတ်၍ မရပါ'
  const pin = msg.match(/pin_must_be_(\d+)_to_12_digits/)
  if (pin) return `PIN က ${pin[1]} လုံးကနေ 12 လုံး အတွင်း ဖြစ်ရပါမယ်`

  // Settings validation codes (migration 0073 — Fix Pack O).
  if (msg.includes('factory_name_blank')) return 'စက်ရုံ အမည် ထည့်ပါ'
  if (msg.includes('factory_name_too_long')) return 'စက်ရုံ အမည် ၁၂၀ လုံးထက် မကျော်ရပါ'
  if (msg.includes('setting_invalid_phone')) return 'ဖုန်းနံပါတ် ၁၂၀ လုံးထက် မကျော်ရပါ'
  if (msg.includes('setting_invalid_address')) return 'လိပ်စာ ၃၀၀ လုံးထက် မကျော်ရပါ'
  if (msg.includes('setting_invalid_money')) return 'ပုံမှန် ဈေး/အပေါင် ပမာဏ မှန်ကန်စွာ ထည့်ပါ'
  if (msg.includes('setting_invalid_days')) return 'ကြွေးသတိပေးရက် — ၁ မှ ၃၆၅၀ အတွင်း ထည့်ပါ'
  if (msg.includes('setting_invalid_refresh'))
    return 'အလိုအလျောက် ပြန်ဖွင့် စက္ကန့် — ၅ မှ ၃၆၀၀ အတွင်း ထည့်ပါ'
  if (msg.includes('setting_invalid_timestamp')) return 'Backup အချိန် ပုံစံ မမှန်ပါ'

  if (msg.includes('agent_immutable'))
    return 'မှတ်တမ်း ပြင်ဆင်ရာတွင် ကိုယ်စားလှယ်ကို ပြောင်းလဲ၍ မရပါ'
  if (msg.includes('entry_type_immutable'))
    return 'ရေပို့ မှတ်တမ်းနှင့် ဗူးခွံသီးသန့် မှတ်တမ်း အမျိုးအစား ပြောင်းလဲ၍ မရပါ — ဖျက်ပြီး အသစ်ထည့်ပါ'
  if (msg.includes('bottle_only_no_cash'))
    return 'ဗူးခွံသီးသန့် ပြန်ယူ မှတ်တမ်းတွင် ငွေပမာဏ ထည့်၍ မရပါ'
  if (msg.includes('invalid_entry_qty'))
    return 'ပို့သည့် ဗူး သို့မဟုတ် ပြန်အပ်သည့် ဗူး အရေအတွက် ထည့်ပါ'
  if (msg.includes('change_reason_required'))
    return 'ပြင်ရသည့် အကြောင်းအရင်း (အနည်းဆုံး ၂ လုံး) ရေးပါ'
  if (msg.includes('invalid_delivered_qty'))
    return 'ပို့သည့် ဗူး အရေအတွက် ထည့်ပါ'
  if (msg.includes('invalid_returned_qty'))
    return 'ပြန်အပ်သည့် ဗူး အရေအတွက် မှန်ကန်စွာ ထည့်ပါ'
  if (msg.includes('invalid_cash'))
    return 'လက်ခံရရှိငွေ ပမာဏ မှန်ကန်စွာ ထည့်ပါ'
  if (msg.includes('invalid_amount'))
    return 'ပမာဏ မှန်ကန်စွာ ထည့်ပါ'
  if (msg.includes('expenses_amount_positive'))
    return 'ပမာဏ 0 ထက် ကြီးရပါမယ်'
  if (msg.includes('expenses_title_nonblank'))
    return 'အကြောင်းအရာ ထည့်ပါ'
  if (msg.includes('expense_categories_name_nonblank'))
    return 'အမျိုးအစား အမည် ထည့်ပါ'
  if (msg.includes('agent_payments_method_check'))
    return 'ငွေပေးချေမှု နည်းလမ်း မမှန်ပါ — ငွေသား / KBZPay / WavePay / ဘဏ် ရွေးပါ'
  if (msg.includes('invalid_receiver'))
    return 'လက်ခံသူ ရွေးချယ်မှု မမှန်ပါ — ဝန်ထမ်း/စီမံသူ အကောင့် ရွေးပါ'

  if (msg.includes('linked_payment_immutable'))
    return 'ရေပို့မှတ်တမ်းနှင့် တွဲထားသော ငွေကို ပို့ဆောင်မှုများ စာမျက်နှာမှသာ ပြင်/ဖျက် နိုင်ပါသည်'
  if (msg.includes('kind_immutable'))
    return 'ငွေကောက်ခံမှု အမျိုးအစားကို ပြောင်းလဲ၍ မရပါ'
  if (msg.includes('client_request_id_immutable') || msg.includes('pair_id_immutable'))
    return 'မှတ်တမ်း တွဲဆက် ID ကို ပြောင်းလဲ၍ မရပါ'

  if (msg.includes('advances_installment_lte_amount'))
    return 'လစဉ် ဖြတ်မည့် ပမာဏသည် ကြိုတင်ငွေ ပမာဏထက် မကျော်ရပါ'

  if (
    msg.includes('agent_not_found') ||
    msg.includes('user_not_found') ||
    msg.includes('entry_not_found') ||
    msg.includes('payment_not_found') ||
    msg.includes('expense_not_found') ||
    msg.includes('count_not_found') ||
    msg.includes('fleet_event_not_found') ||
    msg.includes('bonus_not_found') ||
    msg.includes('advance_not_found')
  )
    return NOT_FOUND

  // Permission family: explicit owner/role guards, RPC 'not allowed'
  // rejections, and PostgREST row-level-security violations.
  if (
    msg.includes('pin_change_owner_only') ||
    msg.includes('not_authorized') ||
    msg.includes('forbidden') ||
    msg.includes('owner_only') ||
    msg.includes('owner_manager_only') ||
    msg.includes('data_quality_scan') ||
    msg.includes('not allowed') ||
    msg.includes('row-level security policy')
  )
    return NO_PERMISSION

  // Uniqueness: message text or the Postgres SQLSTATE on the error object.
  if (
    errorCode(err) === '23505' ||
    msg.includes('duplicate key value') ||
    /unique constraint/i.test(msg)
  )
    return 'ရှိပြီးသား မှတ်တမ်း ဖြစ်နေပါတယ်'

  // Already in the user's language (e.g. a Burmese raise without a known
  // code) — safe to show as-is.
  if (MYANMAR.test(msg)) return msg.trim()

  console.error('[friendlyError] unmapped error:', err)
  return GENERIC_ERROR
}
