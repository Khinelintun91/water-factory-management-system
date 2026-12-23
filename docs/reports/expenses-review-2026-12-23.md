# Fix Pack I — Expenses Page Audit & Live Review (Docs-Only)

- **Date:** 2026-12-23
- **Branch:** `docs/expenses-review-2026-12-23` (docs-only — zero app code, zero migrations, zero live DB mutations)
- **Base:** `main` @ `6f8722f` (migrations `0001`–`0066`, Fix Packs A–H merged)
- **Live Supabase Target:** `water-factory` (`mliiwrwbbxzhjegyivfz`, `ap-northeast-2`, Postgres `17.11`, `ACTIVE_HEALTHY`) — **read-only verified**
- **Contract:** `SPEC.md` + `AGENTS.md` + owner policies (360px one-handed human-error protection; digital money goes directly to factory bank account; no live apply or PR merge without explicit owner approval)

---

## 1. ပိုင်ရှင်အတွက် အကျဉ်းချုပ် (Plain-Burmese Summary)

**လက်ရှိ အခြေအနေ (Live DB + Code):**
- Live Supabase (`water-factory`) မှာ `0066` အထိ schema/trigger/function တွေ အပြည့်အစုံ ရှိနေပြီး `expenses` table မှာ လက်ရှိ **0 rows** (pre-pilot သန့်ရှင်းနေဆဲ)၊ `expense_categories` **9 ခု** သန့်သန့်ရှင်းရှင်း ရှိပါတယ်။
- `SPEC.md` အခြေခံ လုံခြုံရေးစည်းမျဉ်းတွေ (`is_owner_manager()` RLS၊ Staff/Agent ဖတ်/ရေး ပိတ်ထားမှု၊ Same-Day edit/delete၊ Month Lock၊ Immutable Audit Log၊ Close-out auto-expense lock) အားလုံး live DB မှာ ချိတ်ထားပြီးသားပါ။

**အဓိက ပြင်သင့်တဲ့ အချက်ကြီးများ (လူမှားတတ်တာကို ကာကွယ်ဖို့ + စာရင်းမလွဲဖို့):**
1. **Row 200 ကျော်ရင် ကြည့်မရတော့တဲ့ UI Bug (`I1`):** UI က row 200 မှာ ဖြတ်ပြထားပေမဲ့ "နောက်ထပ် ၂၀၀ ကြည့်ရန်" ခလုတ် မထည့်ထားလို့ "အားလုံး" ရွေးရင် သို့မဟုတ် တစ်လ ၂၀၀ ကျော်ရင် ကျန်စရိတ်တွေ ပျောက်နေပါမယ်။
2. **ဖျက်တဲ့အခါ 2-Step Non-Atomic + Audit/Home Count မှားတက်ခြင်း (`I2`):** အသုံးစရိတ် ၁ ခု ဖျက်တိုင်း client က UPDATE + DELETE ၂ ခါ ခေါ်နေလို့ network ပြတ်ရင် စာရင်းတစ်ဝက်တစ်ပျက် ကျန်နိုင်သလို၊ အောင်မြင်ရင်တောင် `audit_log` မှာ `update` + `delete` ၂ ကြောင်း ဝင်ပြီး Home "ယနေ့ ပြင်/ဖျက်" နဲ့ Daily Digest မှာ +1 မှားတက်နေပါတယ်။ Payments (`0064`) လို single atomic `delete_expense()` RPC လုပ်ရပါမယ်။
3. **Auto-booked Category (`ဗူးအပေါင် ဈေးကွာ`) ကို DB မှာ မကာကွယ်ထားခြင်း (`I3`):** UI မှာပဲ ဖျောက်ထားတာဖြစ်လို့ DB/API ဘက်ကနေ နာမည်ပြောင်းမိရင် `finalize_closeout()` ပျက်သွားနိုင်ပြီး၊ manual စရိတ်မှာ အဲဒီ category မှားထည့်လို့ ရနေပါတယ်။
4. **Network ပြတ်ရင်/လိုင်းနှေးရင် ၂ ခါထပ်ဝင်နိုင်မှု + Loading/Busy ပိတ်မိနိုင်မှု (`I4`, `I5`):** `expenses` မှာ Entries (`0063`) / Payments (`0064`) လို `client_request_id` idempotency နဲ့ 15-min duplicate warning မရှိသေးသလို၊ `load()` မှာ `try/catch` မရှိလို့ လိုင်းပြတ်ရင် spinner/busy တစ်သက်လုံး ပိတ်မိသွားနိုင်ပါတယ်။
5. **Category Breakdown Card + CSV Export + Monthly Backup မှားယွင်းနေမှု (`I6`, `I7`, `I8`):**
   - လရွေးတဲ့ dropdown ကို အရင်လ/"အားလုံး" ပြောင်းလိုက်ပေမဲ့ အပေါ်က အမျိုးအစားအလိုက် ခွဲခြမ်းစိတ်ဖြာကတ်က "ယခုလ" တစ်ခုတည်းမှာ ပိတ်နေပြီး ရွေးထားတဲ့ကာလ စုစုပေါင်းလည်း မပြထားပါ။
   - CSV ထုတ်ရင် ရွေးထားတဲ့လ မဟုတ်ဘဲ တစ်သက်လုံးစာ ထွက်နေပါတယ်။
   - လစဉ် Excel/CSV Backup (`exports.ts`) ထဲက `ကုန်ကျစရိတ်` sheet မှာ အမျိုးအစားရွေးထားရင် **ခေါင်းစဉ် (`title`) ပျောက်သွား**ပါတယ် (ဥပမာ "ကားဆီဖိုး" ပဲ ကျန်ပြီး "ကား ၃A ဒီဇယ်" ပျောက်သွား)။
6. **ဖုန်း 360px နေပူထဲ လက်တစ်ဖက်တည်း သုံးသူအတွက် UX/အမှားကာကွယ်မှု (`I11`, `I12`, `I13`, `I14`, `I17`):**
   - Amount + Category ၂ ကော်လံ ဘေးချင်းကပ် (`grid-cols-2`) ဖြစ်နေလို့ 360px ဖုန်းပေါ်မှာ စာ/ဂဏန်း ပြတ်ပါတယ်။
   - `<MoneyInput>` မသုံးဘဲ raw `<input>` သုံးထားလို့ ဂဏန်းအလယ် ပြန်ပြင်ရင် cursor ခုန်ပြီး 0 ပို/လို မှားရိုက်မိနိုင်ပါတယ်။
   - Locked month တွေကို UI မှာ ကြိုမပြထားပါ၊ ထည့်သူ (`created_by`) မပြထားပါ၊ ပြင်/ဖျက် ခလုတ်က `40px` (44px အောက်) ဖြစ်နေပါတယ်၊ "မှတ်တမ်" သတ်ပုံမှား + English `i18nDict` ကျန်နေတဲ့ စာသားတွေ ရှိပါတယ်။

**ငွေသား/ဒစ်ဂျစ်တယ် မူဝါဒ စစ်ဆေးချက် (Rule #3):**
- Expenses က OM-only ဖြစ်ပြီး ဝန်ထမ်း `cash_handovers.expected` ထဲ မထိခိုက်ပါ (မှန်ကန်)။
- လက်ရှိ `expenses` table မှာ payment method (`cash` vs `kbzpay`/`wavepay`/`bank`) column မရှိပါ — ရိုးရိုးပဲ ဆက်ထားမလား၊ method ခွဲချင်လားဆိုတာ ပိုင်ရှင် ဆုံးဖြတ်ချက် တောင်းထားပါတယ် (အပိုင်း ၅)။

---

## 2. Live Supabase Read-Only Verification (`mliiwrwbbxzhjegyivfz`)

### 2.1 Live Schema, Constraints, Indexes, RLS & Triggers
Verified via read-only `execute_sql` on `2026-12-23`:

| Surface | Live State | Notes |
|---|---|---|
| `public.expenses` RLS | `enabled = true` | `SELECT`, `INSERT`, `UPDATE`, `DELETE` all gated by `is_owner_manager()` (`0052` Item 9). Staff/Agent fully blocked. |
| `public.expense_categories` RLS | `enabled = true` | `SELECT`, `INSERT`, `UPDATE` gated by `is_owner_manager()`. No `DELETE` policy (delete blocked for all authenticated). |
| Columns on `expenses` | 11 columns | `id`, `expense_date` (Yangon today default), `category_id` (nullable FK), `title` (`NOT NULL`, no non-blank CHECK), `amount` (`bigint NOT NULL`), `notes`, `created_by`, `created_at`, `updated_at`, `change_reason`, `source_settlement_id` (`UNIQUE`, FK `ON DELETE RESTRICT`). **No `client_request_id`.** |
| Constraints on `expenses` | 7 constraints | `expenses_amount_check` (`amount >= 0`, redundant legacy), `expenses_amount_positive` (`CHECK (amount > 0) NOT VALID` — still `NOT VALID`!), no `btrim(title) <> ''` check. |
| Indexes on `expenses` | 3 indexes | `expenses_pkey (id)`, `expenses_date_idx (expense_date DESC)`, `expenses_source_settlement_id_key (source_settlement_id)`. **No `(expense_date DESC, created_at DESC, id DESC)` or `(created_at DESC, id DESC)` index.** |
| Triggers on `expenses` (10) | Active & ordered | `BEFORE INSERT`: `expenses_attribution`, `expenses_guard_settlement`, `expenses_insert_today('expense_date')`, `expenses_month_lock('expense_date')`. `BEFORE UPDATE`: `expenses_guard_settlement`, `expenses_month_lock`, `expenses_same_day`, `expenses_updated`, `z_expenses_immutable_columns('created_at','created_by','expense_date')`, `zzz_expenses_change_reason`. `BEFORE DELETE`: `expenses_guard_settlement`, `expenses_month_lock`, `expenses_same_day`, `zzz_expenses_change_reason`. `AFTER I/U/D`: `expenses_audit`. `AFTER U/D`: `expenses_notify_change`. |
| Triggers on `expense_categories` (1) | Active | `categories_audit` (`AFTER I/U/D`). **No guard protecting `'ဗူးအပေါင် ဈေးကွာ'` from rename.** |
| Function ACLs | Tight | `guard_settlement_expense`, `guard_expense_change_reason`, `notify_on_expense_change` all `postgres=X/postgres; service_role=X/postgres` (revoked from `public/anon/authenticated`). |
| `schema_migrations` tracking | 7 rows (`0032`–`0038`) | `0039`–`0066` were applied via direct SQL (all `0063`–`0066` objects verified live). Keep in mind when applying `0067` after owner approval. |

### 2.2 Live Data Health Check
| Check | Live Result | Status |
|---|---:|---|
| Active `expenses` rows | `0` (`sum = 0`) | Clean (pre-pilot) |
| `amount <= 0` / blank `title` / future `expense_date` / `null created_by` | `0` / `0` / `0` / `0` | Clean |
| Manual rows using `'ဗူးအပေါင် ဈေးကွာ'` | `0` | Clean |
| `expense_categories` rows | `9` (`ကား`, `ကားဆီဖိုး`, `စက်ရုံ`, `ဆက်သွယ်ရေး`, `ပြုပြင်ထိန်းသိမ်းမှု`, `ဗူးအပေါင် ဈေးကွာ`, `ရေသန့်စက်`, `အခြား`, `အထွေထွေ`) | Clean |
| Active profiles | `owner: 1`, `co_owner: 2`, `staff: 8`, `agent: 2` | Healthy |
| `month_locks` | `[]` (0 locked months) | Clean |
| `audit_log` for `expenses` | `409 insert`, `0 update`, `409 delete` (pre-pilot cleanup history) | Clean |
| `notifications` (`kind like 'expense%'`) | `0` | Clean |

---

## 3. Ranked Defect List (`I1`–`I20`) with `file:line` Evidence

### P1 — High (Data Integrity, Visibility Loss, Security / Guard Bypass, Error Honesty)

#### `I1` — Dead 200-Row Slice: Rows 201+ Permanently Unreachable in UI
- **Evidence:** `src/pages/ExpensesPage.tsx:88` (`useState(200)`), `:119` (`const visibleRows = filteredRows.slice(0, shown)`), `:640` (`setShown(200)`), `:691-750` (no button anywhere calls `setShown((n) => n + 200)`).
- **Impact:** `fetchAll()` downloads all rows, `filteredRows.length` shows e.g. `450 ခု`, yet the UI silently stops rendering at row 200 with zero "Load more" button. Selecting `"အားလုံး"` or a high-volume month hides historical records from the owner.
- **Comparison:** `EntriesPage.tsx:2443` and `PaymentsPage.tsx:1703` both render a `"နောက်ထပ် ၂၀၀ ကြည့်ရန်"` button with remaining count.

#### `I2` — Non-Atomic 2-Step Client Delete Pollutes `audit_log`, `home_attention_counts()`, and `send_daily_digest()`
- **Evidence:** `src/pages/ExpensesPage.tsx:287-296` (separate client `.update({ change_reason: reason })` followed by `.delete()`), `supabase/migrations/0066_handover_fix_pack_h.sql:560-561` (`home_attention_counts()` counts `expenses` `update` AND `delete`), `:785-786` (`send_daily_digest()` counts `expenses` `update` separately from `delete`).
- **Impact:**
  1. If the second call fails (mobile signal drop, midnight crossing, concurrent month-lock), the expense stays alive with a bogus `change_reason` and a stray `audit_log` UPDATE row.
  2. Even on normal success, every delete writes **2 audit rows** (`update` + `delete`), falsely inflating Home's `"ယနေ့ ပြင်/ဖျက်/လျော့ချ"` counter and Daily Digest's edit count by `+1`.
- **Fix direction:** Add atomic `SECURITY DEFINER` RPC `public.delete_expense(p_expense_id uuid, p_reason text)` (mirroring `0064 M3` `delete_agent_payment()`), explicitly enforcing `is_owner_manager()`, `source_settlement_id IS NULL`, same-day (Asia/Yangon), month-lock, and `char_length(btrim(p_reason)) >= 2` in one transaction. Also handle audit-noise cleanly (see Owner Decision #2 below).

#### `I3` — Auto-Booked Close-out Category (`ဗူးအပေါင် ဈေးကွာ`) Unprotected in DB
- **Evidence:** `src/pages/ExpensesPage.tsx:42, 146` (UI-only filter `c.name !== AUTO_CATEGORY`), `supabase/migrations/0065_agents_fix_pack_g.sql:181` (`finalize_closeout()` looks up `where name = 'ဗူးအပေါင် ဈေးကွာ'`), live `expense_categories` policies (`categories_update` allows any OM to rename any category), live `expenses` triggers (no check blocking `category_id` of `'ဗူးအပေါင် ဈေးကွာ'` on manual inserts/updates).
- **Impact:** Violates `SPEC.md` ("Server-side enforcement is mandatory... A UI-only restriction is a bug"). Renaming `'ဗူးအပေါင် ဈေးကွာ'` breaks `finalize_closeout()` category linking (`category_id` becomes `NULL`); direct API calls can book manual expenses into the reserved close-out price-difference category.
- **Fix direction:** (a) `BEFORE UPDATE OR DELETE` trigger on `expense_categories` blocking rename/delete of `'ဗူးအပေါင် ဈေးကွာ'` (and requiring `btrim(name) <> ''`); (b) `BEFORE INSERT OR UPDATE` trigger on `expenses` rejecting `'ဗူးအပေါင် ဈေးကွာ'` when `source_settlement_id IS NULL` (for `authenticated`/`anon`).

#### `I4` — Missing `load()` Error Handling & Stuck `loading`/`busy` States (Error Honesty)
- **Evidence:** `src/pages/ExpensesPage.tsx:121-137` (`load()` has no `try/catch`, ignores `ct.error` from `expense_categories`, no `loadSeqRef` race guard), `:220`, `:272`, `:305` (`await load()` before `setBusy(false)` with no `finally`).
- **Impact:** On a flaky 3G/4G connection:
  - If `fetchAll('expenses')` rejects, `setLoading(false)` never runs (infinite spinner, no error banner, no Retry button) and stale/empty data looks misleading.
  - If `expense_categories` fails, `cats` silently becomes `[]` and every row's category label disappears without warning.
  - If `await load()` fails after insert/edit/delete, `setBusy(false)` never runs, permanently locking all buttons on the page until full browser reload.

#### `I5` — No Idempotency (`client_request_id`) and No Cross-OM 15-Min Duplicate Check
- **Evidence:** `src/pages/ExpensesPage.tsx:198-222` (direct `.from('expenses').insert(...)`, no request UUID, no duplicate check), live `expenses` schema (no `client_request_id` column).
- **Impact:** Under core design principle #2 ("လူတွေက မှားတတ်တယ်"), on mobile data in sunlight: (a) a slow-network retry or back-navigation retry can double-insert the exact same expense; (b) if Owner and Co-owner/Manager both record the same diesel/repair bill within 15 minutes, nothing warns them.
- **Comparison:** `EntriesPage` (`0063` `client_request_id` + `check_recent_duplicate_any`) and `PaymentsPage` (`0064` `client_request_id` + `check_recent_duplicate_payment_any`) both close this exact gap.

#### `I6` — DB Input & Change-Reason Validation Gaps
- **Evidence:**
  - Live `expenses` table: `title text NOT NULL` has **no** `CHECK (btrim(title) <> '')` constraint; `expenses_amount_positive` is `CHECK ((amount > 0)) NOT VALID` alongside redundant `expenses_amount_check (amount >= 0)`.
  - `supabase/migrations/0055_package_c.sql:121-150` (`guard_expense_change_reason()`):
    1. Only checks `btrim(coalesce(..., '')) = ''` (a 1-character `'x'` passes DB, whereas UI `ExpensesPage.tsx:249,279` and `0064`/`0066` require `>= 2` chars).
    2. Omits `new.notes is distinct from old.notes` from `v_changed` (even though `notify_on_expense_change()` treats `notes` changes as high-priority edits).
    3. On a 2nd same-day direct API UPDATE omitting `change_reason`, `NEW.change_reason` inherits `OLD.change_reason` and passes without a fresh reason (though an identical string typed deliberately in UI on a 2nd edit is fine if explicitly supplied; at minimum `char_length >= 2` + `notes` coverage should match `0064 M6`).
- **Fix direction:** `VALIDATE CONSTRAINT expenses_amount_positive` (safe: 0 rows live), drop redundant `expenses_amount_check`, add `CHECK (btrim(title) <> '')`, tighten `guard_expense_change_reason()` to `char_length(btrim(...)) < 2` and include `notes` in `v_changed`.

#### `I7` — Monthly Backup (`exports.ts`) Silently Drops Expense `title` When Category Is Set
- **Evidence:** `src/lib/exports.ts:409-416` (`monthlyBackupSheets` `ကုန်ကျစရိတ်` sheet):
  ```ts
  အမျိုးအစား: (r.category_id ? cats.get(r.category_id) : undefined) ?? r.title,
  ```
  There is **no `ခေါင်းစဉ်`/`အကြောင်းအရာ` column** (unlike `dailySummaryCsv` at `:248-253` which has both `အမျိုးအစား` and `ခေါင်းစဉ်`).
- **Impact:** In monthly `.xlsx` / `.csv` backups, every categorized expense loses its description (`title`) completely — e.g. `"ကား ၃A ဒီဇယ်"` disappears, leaving only `"ကားဆီဖိုး"`. Also `exports.ts:162-165` (`categoryNames()`) does not check `{ error }`.

---

### P2 — Medium (Correctness, Operational Clarity, 360px Phone Usability, Performance)

#### `I8` — Category Breakdown Card Ignores `monthFilter` & Missing Period Total
- **Evidence:** `src/pages/ExpensesPage.tsx:159-171` (`const thisMonth = todayStr.slice(0, 7)` hardcoded, loops over `rows` instead of `filteredRows`), `:658-685` (title hardcoded `"ဤလအတွက် အမျိုးအစားအလိုက် ခွဲခြမ်းစိတ်ဖြာမှု"`, never shows total MMK for the selected month / filtered set).
- **Impact:** Selecting last month or `"အားလုံး"` updates the list below, while the breakdown card stays frozen on the current calendar month — causing immediate misreading of past-month spending.

#### `I9` — Non-Deterministic Query Ordering & Backdated Row Misordering + Missing Indexes
- **Evidence:** `src/pages/ExpensesPage.tsx:125-131` (`.order('created_at', { ascending: false }).range(from, to)` — no `id` tie-breaker, not ordered by `expense_date desc`), live indexes (only `expenses_date_idx (expense_date DESC)`).
- **Impact:** (a) PostgREST `.range()` pagination without a unique tie-breaker (`id`) can skip/duplicate rows sharing a timestamp; (b) Owner-backdated expenses appear out of chronological date order at the top of the list.
- **Fix direction:** Add indexes `(expense_date DESC, created_at DESC, id DESC)` and `(created_at DESC, id DESC)` in `0067` (matching `0064 M8`), and order UI fetch by `expense_date DESC, created_at DESC, id DESC`.

#### `I10` — Page CSV Export Ignores `monthFilter` & Omits Creator
- **Evidence:** `src/pages/ExpensesPage.tsx:173-181` (`onExportCsv` maps `rows` instead of `filteredRows`, uses filename `expenses-${todayYangon()}.csv`, omits `ထည့်သူ`).
- **Impact:** Owner filters to `နိုဝင်ဘာ 2026` and taps `"CSV ထုတ်မည်"`, expecting November expenses, but gets every expense ever recorded.

#### `I11` — No `month_locks` Awareness in UI
- **Evidence:** `src/pages/ExpensesPage.tsx:121-137` never queries `month_locks`; `:320, 349` check `isTodayYangon(r.created_at)` only; `:517-531` lets Owner pick a locked backdate and complete the confirmation flow before failing on server submit.
- **Impact:** Violates proactive error prevention — locked months should show an inline amber banner immediately (on date selection and on locked rows) and hide/disable Edit/Delete buttons (while DB `expenses_month_lock` remains the authoritative gate).

#### `I12` — Creator (`created_by`) Not Displayed Anywhere on `ExpensesPage`
- **Evidence:** `src/pages/ExpensesPage.tsx:121-137, 691-750` (never loads `profiles`; neither mobile cards nor desktop table show who entered an expense).
- **Impact:** Live DB has 1 Owner + 2 Co-owners (3 active OM accounts). Without showing who recorded each expense, the owner has to leave Expenses and dig into `/history` to see who spent the money.

#### `I13` — 360px Phone Layout & One-Handed Input Ergonomics (`MoneyInput`, `grid-cols-2`, Touch Targets)
- **Evidence:**
  - `src/pages/ExpensesPage.tsx:419, 547`: Uses raw `<input value={formatMoneyInput(...)}>` instead of `<MoneyInput>` (`src/components/MoneyInput.tsx`), so editing a digit in the middle of a comma-formatted amount jumps the caret to the end (high risk of extra-zero typos on mobile).
  - `src/pages/ExpensesPage.tsx:416, 544`: `grid-cols-2` even at `360px` width (~140px per field), truncating Burmese category labels (`"ပြုပြင်ထိန်းသိမ်းမှု"`) and large amounts. Should be `grid-cols-1 sm:grid-cols-2`.
  - `src/pages/ExpensesPage.tsx:328, 340`: Hand-rolled `min-h-[40px]` on `"ပြင်ရန်"` / `"ဖျက်ရန်"` instead of standard `min-h-[44px]` (`src/components/ui.tsx:119-120`).

#### `I14` — Confirmation Panel Backdate Summary Bug & Empty Date Edge Case
- **Evidence:** `src/pages/ExpensesPage.tsx:606-616`
  - When Owner backdates `expDate` to yesterday, confirmation still prints `"ယနေ့ အသုံးစရိတ် စုစုပေါင်း: 50,000 → 50,000"` (unchanged!) instead of showing the selected date's running total (`X → X + amount`).
  - If Owner clears the native `<input type="date">` (`expDate === ''`), `:607` displays `"ရက်စွဲ: "` blank while `:203` silently falls back to `todayYangon()`. Should normalize date input (like `HandoverPage` `normalizeDateInput`).
  - High-amount sanity highlight (e.g. `>= 500,000` MMK warning cue inside confirm box) would further catch extra-zero typos in sunlight.

#### `I15` — `notify_on_expense_change()` Omits Category & Notes Diff Details
- **Evidence:** `supabase/migrations/0054_package_b.sql:1369-1384` — `v_changes` only appends diffs for `amount` and `title`. Editing `category_id` or `notes` triggers a `priority = 'high'` alert with an empty diff section (no mention of what changed).

---

### P3 — Low (Polish, Maintainability, i18n, QoL)

#### `I16` — `monthOptions()` Includes Impossible Next Month (`m + 1`)
- **Evidence:** `src/pages/ExpensesPage.tsx:58-62` (`let mm = m + 1`). `guard_insert_today` forbids future dates, so next month can never hold rows (`PayrollPage.tsx:45` already starts at current month `m`).

#### `I17` — Missing Success Feedback (`okMsg`) & Midnight Rollover Refresh
- **Evidence:** `src/pages/ExpensesPage.tsx:91-92, 215-221, 270-273, 302-306` (no success banner after save/edit/delete; `todayStr = todayYangon()` computed on render with no `visibilitychange`/focus rollover check, so an app left open overnight shows stale edit/delete buttons and yesterday's default `expDate`).

#### `I18` — Burmese Spelling Typos (`မှတ်တမ်`) & Missing `i18nDict.ts` Entries
- **Evidence:**
  - `src/pages/ExpensesPage.tsx:632, 663, 689`: `"မှတ်တမ်"` instead of `"မှတ်တမ်း"`.
  - `src/lib/i18nDict.ts`: Missing translations for `"အကြောင်းအရာ (ဥပမာ - ဒီဇယ်)"` (`ExpensesPage.tsx:540`) and `"ရက်စွဲ:"` (`ExpensesPage.tsx:607`), which stay Burmese in English mode.

#### `I19` — No Category Filter or Quick Search in Expense List
- **Evidence:** `src/pages/ExpensesPage.tsx:635-654` only provides `monthFilter`. Adding a compact category dropdown + search input (title/notes) makes checking diesel/maintenance spending fast on phone and desktop.

#### `I20` — `expenses_updated` Trigger / `canEditRow` Minor Cleanup
- **Evidence:** `src/pages/ExpensesPage.tsx:84-85`: `canEditRow` checks `(isOM || r.created_by === profile?.id)` even though `expenses` is strictly OM-only in RLS (`0052`). Harmless, but adding explicit comment/helper in `src/lib/expensesHelpers.ts` keeps ownership semantics crystal clear.

---

## 4. Cash vs Digital Policy Check (Owner Rule #3)

- **Handover isolation (Verified OK):** `record_handover()` (`0066:377-393`), `home_attention_counts()` (`0066:500-518`), and `send_daily_digest()` (`0066:742-760`) compute staff physical-cash expected strictly from `daily_entries.amount_collected` + `agent_payments.amount (method = 'cash')`. `expenses` never deduct from staff handover expected — matching the rule that only OM enters expenses and staff only hand over collected physical cash.
- **Factory daily net (`HomePage.tsx:551-565` & `exports.ts:267`):** `netCashAfterExpenses = totalReceived - expenseTotal` (all received money minus all expenses).
- **Observation:** `public.expenses` currently has **no `method` column** (no cash vs KBZPay/WavePay/Bank distinction for outgoing expenses). We should **not** add a `method` column unless the owner specifically wants outgoing expense payment methods tracked.

---

## 5. Proposed Fix Pack I Blueprint (Awaiting Owner Approval)

Once approved, implement on branch `feat/expenses-fix-pack-i` with migration `0067_expenses_fix_pack_i.sql` (mirroring Fix Packs E–H standards):

| Item | Defects | Summary |
|---|---|---|
| **I-A** | I2 | Atomic `public.delete_expense(p_expense_id, p_reason)` RPC (OM gate, settlement lock, same-day, month-lock, `reason >= 2`). |
| **I-B** | I3 | Protect `'ဗူးအပေါင် ဈေးကွာ'` in DB: block rename/delete on `expense_categories` + block manual (`source_settlement_id IS NULL`) usage on `expenses` + non-blank category name check. |
| **I-C** | I6 | `VALIDATE CONSTRAINT expenses_amount_positive`, drop redundant `expenses_amount_check`, add `expenses_title_nonblank` CHECK, tighten `guard_expense_change_reason()` (`>= 2 chars`, include `notes`). |
| **I-D** | I5 | Add `expenses.client_request_id` + unique partial index + idempotent `public.create_expense(...)` RPC + `public.check_recent_duplicate_expense_any(p_title, p_amount, p_expense_date)` (15-min cross-OM check). |
| **I-E** | I15 | Enrich `notify_on_expense_change()` to include category name & notes diff details. |
| **I-F** | I9 | Add `expenses_date_created_desc_idx (expense_date desc, created_at desc, id desc)` and `expenses_created_desc_idx (created_at desc, id desc)`. |
| **I-G** | I1, I4, I9 | `ExpensesPage.tsx`: add `"နောက်ထပ် ၂၀၀ ကြည့်ရန်"` button; `try/catch` + `finally` + `ct.error` check + `loadSeqRef` race guard + retry banner; deterministic `expense_date desc, created_at desc, id desc` fetch. |
| **I-H** | I8, I10, I7 | Dynamic category breakdown + period total following `monthFilter`; filtered CSV export with `ထည့်သူ` + `expenses-${monthFilter}.csv`; add `ခေါင်းစဉ်` column to `monthlyBackupSheets` in `src/lib/exports.ts` + check `categoryNames()` error. |
| **I-I** | I11, I12, I17 | Fetch `month_locks` & `profiles` (display creator name, locked-month banner & read-only gating); add `okMsg` banners + midnight `visibilitychange` date rollover. |
| **I-J** | I5, I13, I14 | Wire `create_expense` (`client_request_id`) + 15-min duplicate warning banner; upgrade to `<MoneyInput>`, `grid-cols-1 sm:grid-cols-2`, `min-h-[44px]` buttons; fix backdate confirm running total, empty date guard, and large-amount visual cue. |
| **I-K** | I16, I18, I19, I20 | Fix `monthOptions()` to start at current month; fix `"မှတ်တမ်"` → `"မှတ်တမ်း"`; add category/search filter; sync `src/lib/i18nDict.ts` & `src/lib/friendlyError.ts`; extract pure logic to `src/lib/expensesHelpers.ts`. |
| **I-L** | Tests | Add `tests/sql/40_expenses_pack_i.sql`, `tests/unit/expensesHelpers.test.ts`, update `friendlyError.test.ts`; run full `tests/run-sql-tests.sh`, `npm test`, `npm run build` and attach verbatim output. |

### Open Owner Decisions Before Coding
1. **Category (`category_id`):** လက်ရှိအတိုင်း **optional** ပဲ ဆက်ထားမလား၊ ဒါမှမဟုတ် **မဖြစ်မနေ ရွေးရမယ် (required)** လုပ်ချင်လား?
2. **Audit log on `delete_expense()` (`I2`):** `delete_agent_payment()` (`0064 M3`) လို single-transaction stamp-then-delete လုပ်ရင် `audit_log` မှာ `update` + `delete` ၂ ကြောင်း ဝင်နေဆဲဖြစ်လို့ (က) `home_attention_counts()` / `send_daily_digest()` မှာ stamp-only update ကို မရေတွက်အောင် filter လုပ်ပေးရမလား၊ ဒါမှမဟုတ် (ခ) `delete_agent_payment()` ပုံစံအတိုင်းပဲ ထားမလား? *(အကြံပြု: `audit_log` က SPEC အရ append-only/full before-image အတိုင်း မပြောင်းဘဲ `home_attention_counts()` + `send_daily_digest()` မှာ pure `change_reason`-only pre-delete stamp ကို edit count ထဲ မဖောင်းပွအောင် ချန်ထားတာ အသန့်ဆုံးပါ)*။
3. **Expense payment method (`cash` vs `bank/KBZPay/WavePay`):** လက်ရှိအတိုင်း method မခွဲဘဲ ရိုးရိုးပဲ ဆက်ထားမလား?
4. **Scope confirmation:** `I-A` မှ `I-L` အကုန်လုံး Fix Pack I ထဲ တစ်ခါတည်း ထည့်လုပ်ပေးရမလား?
