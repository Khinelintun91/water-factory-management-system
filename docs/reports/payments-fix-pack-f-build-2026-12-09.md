# Fix Pack F — Payments & Collections (`P1–P22`, migration `0064`) Build Report

- **Date:** 2026-12-09
- **Base commit:** `main` @ `6a4f1fa` (`6a4f1fa16cb8ea71c35f51d2cb1e908875241978`, migrations `0001`–`0063`)
- **Branch:** `feat/payments-fix-pack-f`
- **Migration:** `supabase/migrations/0064_payments_fix_pack_f.sql` (byte-identically appended to `supabase/apply_all.sql`)
- **SQL test suite:** `tests/sql/37_payments_fix_pack_f.sql` (`tests/sql/29_*.sql` – `36_*.sql` byte-untouched)
- **Live Supabase:** NOT touched (code-only PR; live apply requires explicit owner approval)

---

## 1. Per-Item Fix Evidence (`P1–P22` / `M1–M8` + `U1–U16`)

### Database / Migration `0064` (`M1–M8`)

| Item | Review ID | Summary | Evidence (`file:line`) |
|---|---|---|---|
| **M1** | P2, P18 | Set-based rewrite of `public.collections_summary(p_from, p_to)` (4 single-pass `GROUP BY` CTEs over `daily_entries`, `agent_payments`, `write_offs`, `agent_damage_charges`; zero per-agent `agent_outstanding()` loops). Adds `damage_charges bigint`; bounded-range includes damage by `charge_date`; all-time matches `agent_outstanding()` term-for-term. OM gate (`42501`) + `authenticated`-only grant. | `supabase/migrations/0064_payments_fix_pack_f.sql:74-169`, `tests/sql/37_payments_fix_pack_f.sql:16-119` |
| **M2** | P9 | `agent_payments.client_request_id uuid` + UNIQUE partial index; 7-arg `create_standalone_payment(..., p_client_request_id uuid default null)` with ownership-guarded idempotent replay (single + split pairs) and `unique_violation` race recovery; new `check_recent_duplicate_payment_any(p_agent_id, p_amount, p_payment_date)` (15-min cross-staff window matching both single rows & split pairs via `coalesce(pair_id, id)`). | `supabase/migrations/0064_payments_fix_pack_f.sql:57-67,177-473`, `tests/sql/37_payments_fix_pack_f.sql:125-275` |
| **M3** | P6 | Atomic `public.delete_agent_payment(p_payment_id uuid, p_reason text)` RPC enforcing `is_staff_plus()`, `linked_payment_immutable`, Rule A (`42501`), same-day Yangon (all roles), month-lock (all roles), `reason >= 2`, and non-OM `credit_limit`, then stamping `change_reason` and deleting in one transaction. | `supabase/migrations/0064_payments_fix_pack_f.sql:482-568`, `src/pages/PaymentsPage.tsx:757-774`, `tests/sql/37_payments_fix_pack_f.sql:281-415` |
| **M4** | P12 | `agent_payments.pair_id uuid` + partial index; `create_standalone_payment()` assigns one shared `pair_id` on both rows when splitting `old_debt` + `regular` and leaves `pair_id = NULL` on single-kind payments. | `supabase/migrations/0064_payments_fix_pack_f.sql:57-67,264-294`, `tests/sql/37_payments_fix_pack_f.sql:145-206` |
| **M5** | P13 | `payments_before_write()` enforces `kind_immutable`, `client_request_id_immutable`, and `pair_id_immutable` on `UPDATE`, preserving all `0059` checks verbatim. | `supabase/migrations/0064_payments_fix_pack_f.sql:575-668`, `tests/sql/37_payments_fix_pack_f.sql:421-462` |
| **M6** | P14 | `guard_payment_change_reason()` (`zzz_payments_change_reason`) requires `char_length(btrim(...)) >= 2` on both `UPDATE` (business columns) and `DELETE`, keeping `edit_daily_entry` and `ON DELETE CASCADE` exemptions. | `supabase/migrations/0064_payments_fix_pack_f.sql:675-726`, `tests/sql/37_payments_fix_pack_f.sql:464-496` |
| **M7** | P16 | `notify_on_payment_change()` sends agent-side `'receipt'` notifications (`/my`) on standalone payment `UPDATE` (`before→after` amount + `format_balance_mmk`) and `DELETE` (cancellation + `format_balance_mmk`) while keeping OM `payment_edit`/`payment_delete` alerts intact. | `supabase/migrations/0064_payments_fix_pack_f.sql:733-871`, `tests/sql/37_payments_fix_pack_f.sql:502-563` |
| **M8** | P17, P18 | Added `agent_payments_created_desc_idx (created_at desc, id desc)` and `agent_payments_date_created_desc_idx (payment_date desc, created_at desc, id desc)` alongside `0060`'s `agent_payments_date_created_idx`. | `supabase/migrations/0064_payments_fix_pack_f.sql:47-51`, `tests/sql/37_payments_fix_pack_f.sql:569-584` |

### UI & Library (`U1–U16`)

| Item | Review ID | Summary | Evidence (`file:line`) |
|---|---|---|---|
| **U1** | P1 | Collections expanded ledger fetches `agent_damage_charges` and renders `ပျက်စီးမှု ဒဏ်ကြေး` (`balance += total`, dated `charge_date`) via `buildCollectionsLedger()`; card breakdown adds 5th damage tile; final running balance matches `agent_outstanding()` exactly. | `src/lib/paymentsHelpers.ts:87-182`, `src/pages/CollectionsPage.tsx:276-304,365-369,647-654`, `tests/unit/paymentsPackF.test.ts:57-143` |
| **U2** | P3 | Collections report `ထည့်သွင်းသူ` filter matches `coalesce(received_by, created_by)` via PostgREST `.or('received_by.eq.X,and(received_by.is.null,created_by.eq.X)')` + client guard `matchesCashHolder`; `reportStats`/`reportTotal` follow the same attribution. | `src/lib/paymentsHelpers.ts:188-202`, `src/pages/CollectionsPage.tsx:72-83,404-406`, `tests/unit/paymentsPackF.test.ts:145-156` |
| **U3** | P4 | Payments form fails closed while `agentBalance === null` (loading/error + retry, confirm button disabled, no null-balance numbers); `"ကြွေးရှင်းပြီး"` only shown when `debtPart > 0`; toast split uses unified `ပိုပေးထားငွေ` (never `ပုံမှန် ကောက်ငွေ`). | `src/lib/paymentsHelpers.ts:208-237`, `src/pages/PaymentsPage.tsx:446-468,620-629,1400-1413,1473-1511`, `tests/unit/paymentsPackF.test.ts:158-198` |
| **U4** | P5 | Staff/OM Payments list shows persistent `"ရေပို့မှတ်တမ်းမှ"` badge on `source_entry_id` rows for all dates. Agent view merges synthetic `entry:` + linked `agent_payments` into ONE visit row with total once + split sub-line (`ဒီနေ့ X · ကြွေးဟောင်း Y · ပိုပေးထားငွေ Z`). | `src/lib/paymentsHelpers.ts:243-318`, `src/pages/PaymentsPage.tsx:96-103,346-352,1608-1618,1656-1666`, `tests/unit/paymentsPackF.test.ts:200-245` |
| **U5** | P9 | Per-user offline payment queue `wfms-payment-queue-<uid>` (`src/lib/paymentQueue.ts`) with pending banner + blocked panel + `client_request_id` online & offline; cross-staff duplicate check via `check_recent_duplicate_payment_any` before confirm (warn-not-block). | `src/lib/paymentQueue.ts:1-294`, `src/pages/PaymentsPage.tsx:369-443,522-546,569-610,1171-1265`, `tests/unit/paymentsPackF.test.ts:247-340` |
| **U6** | P10, P12 | Abnormal-amount guard (`>= 500,000` MMK or `>= 3× debt` when `debt > 0`) on Payments create AND edit (edit requires confirmation step when triggered); edit panel shows resulting-balance preview; edit/delete dialogs name split-pair `pair_id` sibling and state it is NOT changed. | `src/lib/paymentsHelpers.ts:324-390`, `src/pages/PaymentsPage.tsx:493-496,718-731,864-872,920-935,1013-1039,1076-1097,1468-1472`, `tests/unit/paymentsPackF.test.ts:342-366` |
| **U7** | P11 | Receiver resets to logged-in user after every save; highlight + `"လက်ခံသူ: <name> (သင် မဟုတ်ပါ)"` in form & confirmation when different; soft delivery-cash guard banner when selected agent already has a delivery entry on the effective date. | `src/pages/PaymentsPage.tsx:249-251,470-489,636,1335-1367,1454-1458` |
| **U8** | P7 | Payments `loadPayments()` wrapped in `try/catch` with error banner + retry and monotonic `reqIdRef`; rows show `r.agent_name` snapshot first; Collections expanded ledger has `"ပြန်ဖတ်ရန်"` refresh button and `loadSummary(true)` invalidates cached ledgers. | `src/pages/PaymentsPage.tsx:287-365,786-788,1574-1584`, `src/pages/CollectionsPage.tsx:194-196,318-323,672-680` |
| **U9** | P8 | Confirmation prints amount ONCE (`formatMMK` only); Yangon `todayYmd` refreshes on `visibilitychange` so owner `max` & default `payDate` roll cleanly across midnight; confirmation shows `effectivePayDate`. | `src/pages/PaymentsPage.tsx:199-214,1445-1453` |
| **U10** | P15 | Payments agent dropdown uses `filterPaymentAgents()` — includes paused agents labelled `(နားထား)`, sorted by code as `code · name`, with search input above select; closed/archived excluded. | `src/lib/paymentsHelpers.ts:409-431`, `src/pages/PaymentsPage.tsx:222-235,1294-1315`, `tests/unit/paymentsPackF.test.ts:368-383` |
| **U11** | P17 | Payments fetch applies server-side `payment_date` range filter + explicit column list (no `select('*')`); reference data (`agents`, directory, `month_locks`) loads once on mount while mutations refetch payments only. | `src/pages/PaymentsPage.tsx:81-86,257-365,640,752,782` |
| **U12** | P18 | Collections mount fetches ONLY `collections_summary()` + `agents`; bottom report payments + profiles load lazily on scroll (`IntersectionObserver`), button tap, or filter interaction; expanded ledger paginates 300 rows + `"ထပ်ပြမည်"` (+300 each tap). | `src/pages/CollectionsPage.tsx:45,161-271,687-700` |
| **U13** | P19 | Wallet stack behaviour fixes (NO redesign): explicit signed strip text (`"+ ပိုပေး"` / `"−"`), `min-h-[44px]` detail button, stack search + `"ကြွေးရှိသူများသာ"` toggle, scroll opened card into view, unmount expanded ledger on close, `inert={!open}` + `tabIndex={-1}` on collapsed bodies, code always visible with ellipsis truncation on name. | `src/lib/paymentsHelpers.ts:482-509`, `src/pages/CollectionsPage.tsx:31-36,326-333,408-418,468-492,516-615`, `tests/unit/paymentsPackF.test.ts:385-412` |
| **U14** | P20 | Payments create + edit amount fields use caret-preserving `<MoneyInput />`; create amount gets full-width row; row `ပြင်ရန်`/`ဖျက်ရန်` buttons `min-h-[44px]`; confirmation scrolls into view; `buildPaymentMonthOptions()` drops next-month slot. | `src/lib/paymentsHelpers.ts:452-472`, `src/pages/PaymentsPage.tsx:485-490,822-841,992-999,1369-1379`, `tests/unit/paymentsPackF.test.ts:414-424` |
| **U15** | P21 | Fixed `ကျန်ကြွေ → ကျန်ကြွေး`, `မှတ်တမ် → မှတ်တမ်း`, `ရက်စ → ရက်စွဲ`, staff/OM `ကျန်ပေးရန် → ကြွေးကျန်`, Collections ledger `old_debt → ကြွေးကောက်` / `regular → ပိုပေးထားငွေ`; 12h AM/PM timestamps (`formatTime12hYangon`) on both pages; `src/lib/i18nDict.ts` updated same commit (0 duplicate keys, 0 untranslated Myanmar chars via `toEnglish()`). | `src/lib/i18nDict.ts:1649-1695`, `src/lib/friendlyError.ts:226-237`, `src/pages/PaymentsPage.tsx:1603,1652`, `src/pages/CollectionsPage.tsx:558,660,705,803,814,870,908`, `tests/unit/paymentsPackF.test.ts:466-483` |
| **U16** | P22 | Collections grand-total header (total owed + overpaid), report defaults to current Yangon month with count/total/agent-count/cash-vs-digital stats, open-card links to `/agents/:id` and `/payments?agent=:id`; Payments `"ယနေ့"` toggle, totals strip (count + total + cash/digital), and `"ပိတ်ထား"` reason labels on non-editable rows. | `src/lib/paymentsHelpers.ts:515-610`, `src/pages/CollectionsPage.tsx:135-138,448-466,588-602,836-845`, `src/pages/PaymentsPage.tsx:808-820,1524-1567`, `tests/unit/paymentsPackF.test.ts:426-464` |

---

## 2. Synthetic VM Timing Benchmark — `collections_summary()` (BEFORE vs AFTER)

> **Label: SYNTHETIC VM BENCHMARK** (local Docker `postgres:17.12`, rolled-back transaction seeded with 25 agents, 13,000 `daily_entries`, 10,000 `agent_payments`, 655 `agent_damage_charges`, 100 `write_offs`; `ANALYZE` run on all tables, 1 warm-up call each, 3 timed runs via `EXPLAIN ANALYZE`, exact equivalence `mismatch_count = 0`).

- **BEFORE (`0021` per-agent `agent_outstanding(a.id)` loop):**
  - Run 1: `28.353 ms`
  - Run 2: `30.276 ms`
  - Run 3: `27.915 ms`
  - **Median:** **`28.353 ms`** (reference live timing before 0064: `1,121.9 ms`)
- **AFTER (`0064` single-pass set-based CTEs):**
  - Run 1: `9.075 ms`
  - Run 2: `9.195 ms`
  - Run 3: `9.140 ms`
  - **Median:** **`9.140 ms`** (**3.1× faster** on synthetic VM; eliminates all per-agent PL/pgSQL `agent_outstanding()` loops)

---

## 3. `supabase/apply_all.sql` Byte-Identity & Suites `29–36` Untouched Verification

```text
git diff origin/main -- tests/sql/29_*.sql tests/sql/30_*.sql tests/sql/31_*.sql tests/sql/32_*.sql tests/sql/33_*.sql tests/sql/34_*.sql tests/sql/35_*.sql tests/sql/36_*.sql | wc -l
0

APPLY_ALL_0064_BYTE_IDENTICAL: PASS
BYTES: 36024
SHA256: 0945c183c3b5c0d76876959ce537f03d449f2d5e09837d66c114251177a06bea
```

Programmatic i18n check:
- `I18N_DUPLICATES: 0`
- AST `toEnglish()` scan across `PaymentsPage.tsx`, `CollectionsPage.tsx`, `paymentsHelpers.ts`, `paymentQueue.ts`: `UNTRANSLATED_COUNT: 0`

---

## 4. Security Checklist

- [x] **No new tables** added; existing `agent_payments` RLS policies unchanged.
- [x] **Every rule enforced in Postgres:** `collections_summary()` OM gate (`42501`); `create_standalone_payment()` staff+ gate + replay ownership guard (`42501`); `check_recent_duplicate_payment_any()` staff+ gate (`42501`, returns no IDs/notes/amounts); `delete_agent_payment()` enforces staff+, `linked_payment_immutable`, Rule A (`42501`), same-day Yangon (all roles), month-lock (all roles), `reason >= 2`, and non-OM `credit_limit`; `payments_before_write()` enforces `kind_immutable` / `client_request_id_immutable` / `pair_id_immutable`; `zzz_payments_change_reason` enforces `>= 2` chars on direct `UPDATE`/`DELETE`.
- [x] **RPC grants:** All 4 new/updated RPCs explicitly revoked from `public, anon` and granted only to `authenticated` (verified in suite 37 section `6b`).
- [x] **`audit_log`:** Remains insert-only; atomic `delete_agent_payment()` captures `change_reason` in `old_data` on delete (verified in suite 37 `3h`).
- [x] **No secrets / no live Supabase writes.**

---

## 5. Verbatim Gate Outputs

### Gate 1: `bash tests/run-sql-tests.sh` (PG 17.12 + `pg_cron` 1.6, 37/37 ALL PASS)

```text
SQL target: in-place throwaway 127.0.0.1:54398/postgres (database is not dropped)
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
SUITE RESULT: ALL PASS
```

### Gate 2: `npm test` (21/21 files, 250/250 tests PASS)

```text
 RUN  v5.1.0 /home/antigravity/Khinelintun91/water-factory-management-system

 ✓ tests/unit/paymentsPackF.test.ts (15 tests) 116ms
 ✓ tests/unit/homeAttention.test.ts (15 tests) 63ms
 ✓ tests/unit/friendlyError.test.ts (20 tests) 73ms
 ✓ tests/unit/entriesPackE.test.ts (12 tests) 110ms
 ✓ tests/unit/entrySafety.test.ts (14 tests) 79ms
 ✓ tests/unit/homeDashboard.test.ts (12 tests) 64ms
 ✓ tests/unit/agentMonitor.test.ts (9 tests) 60ms
 ✓ tests/unit/handoverCount.test.ts (28 tests) 34ms
 ✓ tests/unit/entryMode.test.ts (20 tests) 26ms
 ✓ tests/unit/pack2Guards.test.ts (14 tests) 25ms
 ✓ tests/unit/closeoutGuard.test.ts (7 tests) 9ms
 ✓ tests/unit/offlineQueue.test.ts (8 tests) 43ms
 ✓ tests/unit/profileFetch.test.ts (13 tests) 69ms
 ✓ tests/unit/cashAllocation.test.ts (21 tests) 17ms
 ✓ tests/unit/authRoles.test.ts (11 tests) 14ms
 ✓ tests/unit/cardFace.test.ts (4 tests) 7ms
 ✓ tests/unit/bottleCount.test.ts (12 tests) 42ms
 ✓ tests/unit/backupOverdue.test.ts (6 tests) 32ms
 ✓ tests/unit/moneyInput.test.ts (3 tests) 13ms
 ✓ tests/unit/historyFilter.test.ts (2 tests) 17ms
 ✓ tests/unit/themeToggle.test.ts (4 tests) 10ms

 Test Files  21 passed (21)
      Tests  250 passed (250)
   Start at  04:17:34
   Duration  9.65s (import 47%, tests 37%, transform 9%, worker 7%)
```

### Gate 3: `npm run build` (`tsc --noEmit && vite build`, PASS)

```text
icon: public/icons/icon-192.png 1782 bytes
icon: public/icons/icon-512.png 5504 bytes
icon: public/icons/maskable-512.png 3724 bytes
icon: public/apple-touch-icon.png 1182 bytes
icon: public/favicon.png 606 bytes
vite v7.3.7 building client environment for production...
transforming...
✓ 531 modules transformed.
rendering chunks...
computing gzip size...
dist/index.html                                0.89 kB │ gzip:   0.46 kB
dist/assets/index-DCqGWYGt.css                70.57 kB │ gzip:  11.46 kB
dist/assets/MonthlyTrendChart-Dxh3qlyN.js    410.94 kB │ gzip: 118.46 kB
dist/assets/xlsx-DYas4hFQ.js                 429.18 kB │ gzip: 142.94 kB
dist/assets/index-DuwtiJ0_.js              1,123.72 kB │ gzip: 283.45 kB
✓ built in 11.35s
```

---

## 6. Files Changed

- `supabase/migrations/0064_payments_fix_pack_f.sql` (new)
- `supabase/apply_all.sql` (byte-identical append of `0064`)
- `tests/sql/37_payments_fix_pack_f.sql` (new)
- `src/lib/paymentQueue.ts` (new)
- `src/lib/paymentsHelpers.ts` (new)
- `src/lib/friendlyError.ts`
- `src/lib/i18nDict.ts`
- `src/pages/PaymentsPage.tsx`
- `src/pages/CollectionsPage.tsx`
- `tests/unit/paymentsPackF.test.ts` (new)
- `docs/reports/payments-fix-pack-f-build-2026-12-09.md` (new)
