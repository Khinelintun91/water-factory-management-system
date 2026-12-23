# Fix Pack I — Expenses Page Build Report (Migration `0067`)

- **Date:** 2026-12-23
- **Branch:** `feat/expenses-fix-pack-i`
- **Base:** `main` @ `6f8722f` (migrations `0001`–`0066`)
- **Source review:** `docs/reports/expenses-review-2026-12-23.md` (branch `docs/expenses-review-2026-12-23` @ `6533c81`, findings `I1–I20`)
- **Live DB status:** **NOT APPLIED** (code + PR only; explicit owner approval required before merge or live Supabase apply)

## Owner Decisions Implemented
1. **Category (`category_id`):** Required on app entry (`create_expense` RPC + UI add/edit forms), while keeping `expenses.category_id` nullable on the raw table so existing SQL suites (`31_pre_pilot_hardening.sql`) and close-out flows stay 100% compatible.
2. **Atomic Delete (`I2`):** Implemented `public.delete_expense(p_expense_id, p_reason)` mirroring `0064 M3` `delete_agent_payment()` (single-transaction stamp + delete; `audit_log` stays untouched and immutable per SPEC Rule 5, preserving 1:1 parity between Home `today_events` and `/history?filter=today-events`).
3. **Payment Method:** Kept simple (no `method` column added to `expenses`), preserving fast one-handed 360px entry and clean separation from staff physical-cash handover.
4. **Full Scope (`I-A`–`I-L`):** All 12 DB + UI + export + test items implemented.

---

## Per-Item Implementation Matrix (`I-A`–`I-L`)

| Item | Review Ref | Status | Implementation (`file:line`) |
|---|---|---|---|
| **I-A** | I2 | DONE | `supabase/migrations/0067_expenses_fix_pack_i.sql:331-394` (`public.delete_expense(uuid,text)` SECURITY DEFINER, OM gate, explicit `settlement_expense_immutable`, same-day Yangon, `month_locked`, `reason >= 2`, atomic stamp + delete); `src/pages/ExpensesPage.tsx:375-404`; `src/lib/friendlyError.ts:252` |
| **I-B** | I3 | DONE | `supabase/migrations/0067_expenses_fix_pack_i.sql:115-184` (`expense_categories_name_nonblank`, `categories_guard_reserved` blocking rename/delete of `'ဗူးအပေါင် ဈေးကွာ'`, `expenses_guard_auto_category` blocking manual `source_settlement_id IS NULL` usage); `src/lib/friendlyError.ts:52-53,238-239` |
| **I-C** | I6 | DONE | `supabase/migrations/0067_expenses_fix_pack_i.sql:57-113` (`VALIDATE CONSTRAINT expenses_amount_positive`, drop redundant `expenses_amount_check`, add `expenses_title_nonblank`, extend `z_expenses_immutable_columns` with `client_request_id`, tighten `guard_expense_change_reason()` to `>= 2` chars + include `notes`) |
| **I-D** | I5 | DONE | `supabase/migrations/0067_expenses_fix_pack_i.sql:46-55,186-329` (`expenses.client_request_id` + unique partial index, idempotent `public.create_expense(...)`, cross-OM 15-min `public.check_recent_duplicate_expense_any(...)`); `src/pages/ExpensesPage.tsx:251-318` |
| **I-E** | I15 | DONE | `supabase/migrations/0067_expenses_fix_pack_i.sql:396-468` (`notify_on_expense_change()` adds category name diff and notes-edited indicator while preserving pure pre-delete stamp skip) |
| **I-F** | I9 | DONE | `supabase/migrations/0067_expenses_fix_pack_i.sql:36-44` (`expenses_date_created_desc_idx (expense_date desc, created_at desc, id desc)` and `expenses_created_desc_idx (created_at desc, id desc)`) |
| **I-G** | I1, I4, I9 | DONE | `src/pages/ExpensesPage.tsx:96-143` (`try/catch/finally`, `catRes.error` + `lockRes.error` checks, `loadSeqRef` race guard, deterministic `.order('expense_date', desc).order('created_at', desc).order('id', desc)`), `:633-642` (error banner + Retry button), `:892-898` (`နောက်ထပ် ၂၀၀ ကြည့်ရန်` Load More button with remaining count) |
| **I-H** | I8, I10, I7 | DONE | `src/lib/expensesHelpers.ts:144-166,177-191` (`summarizeExpenseBreakdown` over `filteredRows`, `buildExpenseCsvData` with `ထည့်သူ`); `src/pages/ExpensesPage.tsx:212-233,777-832` (dynamic breakdown + period total + filtered CSV `expenses-${monthFilter}.csv`); `src/lib/exports.ts:162-166,410-419` (`categoryNames()` error check + `ခေါင်းစဉ်` column in monthly backup) |
| **I-I** | I11, I12, I17 | DONE | `src/pages/ExpensesPage.tsx:114-140` (loads `month_locks` + `profiles`), `:149-167` (`visibilitychange` / `focus` midnight Yangon rollover), `:411-432` (locked-month badge), `:644` (`okMsg` success banner), `:662-666` (locked-month form banner), `:835-890` (creator display on mobile cards & desktop table) |
| **I-J** | I5, I13, I14 | DONE | `src/pages/ExpensesPage.tsx:251-318,487-513,667-768` (`<MoneyInput>` on add/edit, `grid-cols-1 sm:grid-cols-2` for 360px phone, `min-h-[44px]` edit/delete buttons, `normalizeExpenseDateInput`, selected-date running total on backdate confirm, 15-min duplicate warning banner, `>= 500,000` MMK large-amount sanity cue) |
| **I-K** | I16, I18, I19, I20 | DONE | `src/lib/expensesHelpers.ts` (new pure helper module; `buildExpenseMonthOptions` starts at current month), `src/pages/ExpensesPage.tsx:769-808` (category + search filters, `"မှတ်တမ်း"` spelling fixes), `src/lib/i18nDict.ts:1804-1830` (`0` duplicates, `0` untranslated) |
| **I-L** | Tests | DONE | `tests/sql/40_expenses_pack_i.sql` (new), `tests/unit/expensesHelpers.test.ts` (new), `tests/unit/friendlyError.test.ts` (updated) |

---

## Files Changed

- **DB / Migrations:**
  - `supabase/migrations/0067_expenses_fix_pack_i.sql` (new)
  - `supabase/apply_all.sql` (byte-identical `0067` block appended)
- **SQL Tests:**
  - `tests/sql/40_expenses_pack_i.sql` (new)
- **UI & Libs:**
  - `src/lib/expensesHelpers.ts` (new)
  - `src/lib/exports.ts`
  - `src/lib/friendlyError.ts`
  - `src/lib/i18nDict.ts`
  - `src/pages/ExpensesPage.tsx`
- **Unit Tests:**
  - `tests/unit/expensesHelpers.test.ts` (new)
  - `tests/unit/friendlyError.test.ts`
- **Docs:**
  - `docs/reports/expenses-fix-pack-i-build-2026-12-23.md` (this report)

---

## Verification & Verbatim Gate Outputs

### 1. `apply_all.sql` Byte-Identity, i18n & Untouched Suites Check

```text
APPLY_ALL_0067_BYTE_IDENTICAL: PASS
MIG_BYTES: 20071 SLICE_BYTES: 20071
SHA256: 99910d97dd0766dede324d7be7e1656250eb8629c6aaef1fc76449b27b127a23
I18N_DUPLICATES: 0
UNTRANSLATED_COUNT: 0
UNTOUCHED_SUITES_01_39_DIFF_FILES: 0
STRAY_CONTAINERS: 0
```

### 2. SQL Rules Suite Gate (`tests/run-sql-tests.sh` on PG 17.12 + `pg_cron` 1.6)

```text
SQL target: in-place throwaway 127.0.0.1:54397/postgres (database is not dropped)
server_version=17.12 (Debian 17.12-1.pgdg13+1)
shared_preload_libraries=pg_cron
pg_cron available 1.6
PASS setup:scaffold
PASS setup:apply_all
PASS setup:post-grants
PASS setup:fixture
PASS setup:helpers
PASS sql/01_same_day_guard.sql — 01_same_day_guard: all assertions passed
PASS sql/02_month_lock.sql — 02_month_lock: all assertions passed
PASS sql/03_insert_today.sql — 03_insert_today: all assertions passed
PASS sql/04_agent_isolation.sql — 04_agent_isolation: all assertions passed
PASS sql/05_login_gateway.sql — 05_login_gateway: all assertions passed
PASS sql/06_last_owner_guard.sql — 06_last_owner_guard: all assertions passed
PASS sql/07_agent_outstanding_gate.sql — 07_agent_outstanding_gate: all assertions passed
PASS sql/08_payroll_golden.sql — 08_payroll_golden: all assertions passed
PASS sql/09_closeout_golden.sql — 09_closeout_golden: all assertions passed
PASS sql/10_api_gap_fixes.sql — 10_api_gap_fixes: all assertions passed
PASS sql/11_card_tier_thresholds.sql — 11_card_tier_thresholds: all assertions passed
PASS sql/12_received_by.sql — 12_received_by: all assertions passed
PASS sql/13_damage_charges.sql — 13_damage_charges: all assertions passed
PASS sql/14_admin_create_co_owner.sql — 14_admin_create_co_owner: all assertions passed
PASS sql/15_agent_close_columns.sql — 15_agent_close_columns: all assertions passed
PASS sql/16_notifications_realtime.sql
PASS sql/17_om_notify_receiver_name.sql — 17_om_notify_receiver_name: all assertions passed
PASS sql/18_edit_own_rows_only.sql — 18_edit_own_rows_only: all assertions passed
PASS sql/19_staff_own_visibility.sql — 19_staff_own_visibility: all assertions passed
PASS sql/20_entry_payment_link.sql — 20_entry_payment_link: all assertions passed
PASS sql/21_edit_entries_expenses.sql — 21_edit_entries_expenses: all assertions passed
PASS sql/22_bottle_only_collection.sql — 22_bottle_only_collection: all assertions passed
PASS sql/23_same_day_detection.sql — 23_same_day_detection: all assertions passed
PASS sql/24_pack1_staff_holes.sql — 24_pack1_staff_holes: all assertions passed
PASS sql/25_pack2_receiver_deactivated.sql — 25_pack2_receiver_deactivated: all assertions passed
PASS sql/26_bottle_stock.sql — 26_bottle_stock: all assertions passed
PASS sql/27_package_b.sql — 27_package_b: all assertions passed
PASS sql/28_package_c.sql — 28_package_c: all assertions passed
PASS sql/29_agent_monitor.sql
PASS sql/30_agent_monitor_silence.sql
PASS sql/31_pre_pilot_hardening.sql — 31_pre_pilot_hardening: all assertions passed
PASS sql/32_pre_pilot_hardening_pack2.sql — 32_pre_pilot_hardening_pack2: all assertions passed
PASS sql/33_home_perf_pack_a.sql — 33_home_perf_pack_a: all assertions passed
PASS sql/34_home_pack_c.sql — 34_home_pack_c: all assertions passed
PASS sql/35_home_fix_pack_d.sql — 35_home_fix_pack_d: all assertions passed
PASS sql/36_entries_fix_pack_e.sql — 36_entries_fix_pack_e: all assertions passed
PASS sql/37_payments_fix_pack_f.sql
PASS sql/38_agents_pack_g.sql
PASS sql/39_handover_pack_h.sql
PASS sql/40_expenses_pack_i.sql — 40_expenses_pack_i: all assertions passed
SUITE RESULT: ALL PASS
```

### 3. Unit Tests Gate (`npm test`)

```text
 RUN  v5.1.0 /home/antigravity/Khinelintun91/water-factory-management-system

  ✓ tests/unit/agentMonitor.test.ts (9 tests) 42ms
  ✓ tests/unit/homeAttention.test.ts (15 tests) 49ms
  ✓ tests/unit/entriesPackE.test.ts (12 tests) 61ms
  ✓ tests/unit/friendlyError.test.ts (21 tests) 48ms
  ✓ tests/unit/expensesHelpers.test.ts (10 tests) 43ms
  ✓ tests/unit/paymentsPackF.test.ts (15 tests) 61ms
  ✓ tests/unit/entrySafety.test.ts (14 tests) 45ms
  ✓ tests/unit/agentsPackG.test.ts (7 tests) 54ms
  ✓ tests/unit/homeDashboard.test.ts (13 tests) 28ms
  ✓ tests/unit/handoverCount.test.ts (28 tests) 41ms
  ✓ tests/unit/entryMode.test.ts (20 tests) 19ms
  ✓ tests/unit/offlineQueue.test.ts (8 tests) 34ms
  ✓ tests/unit/cashAllocation.test.ts (21 tests) 24ms
  ✓ tests/unit/profileFetch.test.ts (13 tests) 13ms
  ✓ tests/unit/authRoles.test.ts (11 tests) 18ms
  ✓ tests/unit/pack2Guards.test.ts (14 tests) 13ms
  ✓ tests/unit/closeoutGuard.test.ts (13 tests) 12ms
  ✓ tests/unit/bottleCount.test.ts (12 tests) 13ms
  ✓ tests/unit/moneyInput.test.ts (3 tests) 7ms
  ✓ tests/unit/historyFilter.test.ts (2 tests) 7ms
  ✓ tests/unit/cardFace.test.ts (4 tests) 8ms
  ✓ tests/unit/backupOverdue.test.ts (6 tests) 12ms
  ✓ tests/unit/themeToggle.test.ts (4 tests) 6ms

 Test Files  23 passed (23)
      Tests  275 passed (275)
   Start at  15:49:20
   Duration  2.18s (tests 39%, import 38%, transform 14%, worker 8%)
```

### 4. Production Build Gate (`npm run build`)

```text
npm notice run water-factory-management-system@0.1.0 build
npm notice run node scripts/gen-icons.mjs && tsc --noEmit && vite build
icon: public/icons/icon-192.png 1782 bytes
icon: public/icons/icon-512.png 5504 bytes
icon: public/icons/maskable-512.png 3724 bytes
icon: public/apple-touch-icon.png 1182 bytes
icon: public/favicon.png 606 bytes
vite v7.3.7 building client environment for production...
transforming...
✓ 533 modules transformed.
rendering chunks...
computing gzip size...
dist/index.html                                0.89 kB │ gzip:   0.46 kB
dist/assets/index-CNfE83Cx.css                71.80 kB │ gzip:  11.58 kB
dist/assets/MonthlyTrendChart-CyMEFU4w.js    410.94 kB │ gzip: 118.46 kB
dist/assets/xlsx-DYas4hFQ.js                 429.18 kB │ gzip: 142.94 kB
dist/assets/index-CtcKf55j.js              1,197.89 kB │ gzip: 298.46 kB
✓ built in 8.30s
```

---

## Security Checklist (`AGENTS.md`)
- [x] **No new tables**; existing `expenses` & `expense_categories` remain RLS-enabled and strictly `is_owner_manager()` (Staff/Agent fully blocked on all new RPCs `42501`).
- [x] **No read widening**; Agent isolation & `agent_contacts` untouched.
- [x] **Same-day & month-lock triggers** remain enforced for ALL roles (Owner included), including inside `delete_expense()` and `create_expense()`.
- [x] **`audit_log`** stays strictly insert-only / immutable for everyone.
- [x] **Live Supabase untouched** — awaiting explicit owner approval to merge PR and apply `0067_expenses_fix_pack_i.sql`.
