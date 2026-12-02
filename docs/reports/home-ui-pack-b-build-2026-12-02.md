# Build Report — Home UI Pack B (UI Correctness Fixes)

- **Date:** 2026-12-02
- **Branch:** `feat/home-ui-pack-b`
- **Base:** `origin/main @ a04fa6b` (Pack A / migration `0060` verified merged at `a04fa6b` before branching)
- **Database / Migrations:** **ZERO DB changes.** `supabase/` and `tests/sql/` are 100% untouched.
- **Live Supabase:** **NOT touched.**
- **PR Merge:** **NOT merged.** Ready for independent review by Muse and owner decision.

---

## 1. Files Changed

| File | Purpose |
|---|---|
| `src/lib/homeDashboard.ts` *(new)* | Pure Pack B helpers: `summarizeDayTotals()` (delivery vs bottle-only trips), `evaluateEmpHandoverStatus()`, `buildEmployeeSummaries()` (`received_by ?? created_by` cash attribution + combined cash + OM handover status), `shouldPollDashboard()`, and `resolveDateOnResume()`. |
| `src/pages/HomePage.tsx` | Wired Items 1–7 across `Dashboard`, `BackupCard`, `BottleStockSummaryCard`, `AgentHome`, and `HomePage` export. |
| `src/lib/backup.ts` | Changed `getLastBackupAt()` to return discriminated `LastBackupResult` (`{ ok: true; value }` vs `{ ok: false; error }`) so read errors never masquerade as "never backed up". |
| `src/components/MonthLockCard.tsx` | Checked `error` from `month_locks` load query and rendered an inline red error + `ပြန်စမ်းပါ` retry button instead of silently clearing locks to `[]`. |
| `src/lib/i18nDict.ts` | Added all 16 new/changed Burmese UI strings in the same commit (`1,487` unique keys, `0` duplicates, `0` forbidden terms). |
| `tests/unit/homeDashboard.test.ts` *(new)* | 9 unit tests covering trips split, `received_by ?? created_by` attribution, OM handover badges (`pending`/`match`/`short`/`over`/`none`), staff view (`includeHandover: false`), name fallback, and freshness lifecycle helpers. |
| `tests/unit/backupOverdue.test.ts` | Extended with 3 unit tests covering `getLastBackupAt()` error vs `null` vs plain & legacy double-encoded ISO strings. |

---

## 2. Item-by-Item Implementation Map (`file:line`)

### Item 1 — Employee Cash Attribution, Combined Cash, OM Handover Status & Label Fix
- **Queries (`src/pages/HomePage.tsx:287-339`):**
  - `daily_entries` selects `received_by` alongside `created_by` (`:288-293`), paginated with deterministic `.order('created_at', { ascending: true }).order('id', { ascending: true })` (`:248-249`, aligned with `0060` indexes).
  - `agent_payments` selects `received_by` alongside `created_by` (`:294-299`).
  - `cash_handovers` (`employee_id, expected, received`) fetched for `isOM` only (`:303-310`).
  - `profiles` selects `id, username, display_name, role` (`:311`); non-OM (`staff`) also merges `staff_directory()` RPC (`:312-327`) so staff resolve display names accurately on rows where `received_by` differs from `created_by` under `0046` RLS.
- **Pure helpers (`src/lib/homeDashboard.ts:116-226`):**
  - `buildEmployeeSummaries()` attributes ALL cash (`daily_entries.amount_collected` and `agent_payments.amount`) to `coalesce(received_by, created_by)` (`:189`, `:196`), matching `HandoverPage` and `send_daily_digest()`, while delivery trip counts/volumes/today's unpaid balance stay on `created_by` (`:180-186`).
  - Computes combined cash `totalCash = cash + payments` (`:211`).
  - `evaluateEmpHandoverStatus()` (`:116-135`) evaluates `cash_handovers` for OM viewers (`မအပ်ရသေး` / `ကိုက်ညီ` / `လို` / `ပို`, and `'none'` for primary `owner` with no handover row or `0` cash).
- **UI (`src/pages/HomePage.tsx:206-237, 563-715`):**
  - Renders combined cash `လက်ခံငွေ စုစုပေါင်း` on both mobile cards (`:641-646`) and desktop table (`:665, 699-701`).
  - Renders `HandoverBadge` (`:221-237`) and links card header / employee name / badge to `/handover` for `isOM` only (`:567-576, 591-606, 666, 673-681, 702-708`).
  - Renamed `ကျန်ကြွေး` → `ဒီနေ့ ကြွေးကျန်` on both mobile (`:630`) and desktop table (`:663`).

### Item 2 — Terminology (`ဘူး` → `ဗူး`) on HomePage & AgentHome + Remaining Repo Audit
- **Fixed in `src/pages/HomePage.tsx` (0 occurrences of `ဘူး` remain in `HomePage.tsx`):**
  - Dashboard StatCards: `ပို့ဗူး စုစုပေါင်း` (`:510`), `<AnimCount value={figs.out} /> ဗူး` (`:513`), `ဗူးခွံပြန် စုစုပေါင်း` (`:518`), `<AnimCount value={figs.in} /> ဗူး` (`:521`).
  - AgentHome StatCards: `ယနေ့ ပို့ဗူး` (`:971`), `ယနေ့ ဗူးခွံပြန်` (`:972`), `ကိုင်ထားဗူး` (`:989`), `ထပ်ယူနိုင်သောဗူး` (`:997`).
- **Dictionary updated same commit:** `src/lib/i18nDict.ts:1548-1565`.
- **Remaining bottle-`ဘူး` occurrences in `src/` (outside `HomePage.tsx` and `i18nDict.ts`, intentionally untouched per scope):**
  - `src/lib/exports.ts`: lines `200, 201, 202, 357, 358, 359, 390, 391, 401, 402, 403` (CSV/Excel column headers)
  - `src/pages/AgentDetailPage.tsx`: lines `45, 46, 47, 52, 366, 367, 371, 559`
  - `src/pages/AgentsPage.tsx`: lines `395, 439, 488`
  - `src/pages/CloseoutPage.tsx`: lines `329, 352, 373, 374, 379, 396, 410, 412, 415, 424, 427`
  - `src/pages/EntriesPage.tsx`: lines `1024, 1025`
  - `src/pages/ReportsPage.tsx`: lines `608, 886, 934`

### Item 3 — Silent-Error Fixes
- **(a) `BottleStockSummaryCard` (`src/pages/HomePage.tsx:1115-1221`):** Never returns `null` after load on RPC error — renders a compact red error card with `ပြန်စမ်းပါ` retry button (`:1152-1167`), and if a later visibility refresh fails while data is already displayed, renders a small inline refresh-error strip below the card (`:1205-1219`). Keeps mount-only initial fetch + refetches on `visibilitychange` when `document.visibilityState === 'visible'` (`:1139-1148`).
- **(b) `getLastBackupAt()` & `BackupCard` (`src/lib/backup.ts:128-153`, `src/pages/HomePage.tsx:50-156`):** `getLastBackupAt()` returns `{ ok: false, error }` on DB/network error and `{ ok: true, value }` otherwise. `BackupCard` tracks `lastStatus: 'loading' | 'ready' | 'error'`, shows `'Backup အချိန် ဖတ်လို့မရပါ — …'` + `ပြန်စမ်းပါ` retry button on error without tripping the false overdue warning (`overdue = lastStatus === 'ready' && isBackupOverdue(last)` at `:98`), and preserves the existing `'တစ်ခါမှ မလုပ်ရသေးပါ'` + amber warning when `ok: true, value: null`.
- **(c) `MonthLockCard` (`src/components/MonthLockCard.tsx:39, 45-56, 235-242`):** Checks `{ error }` on `month_locks` load, retains existing state instead of silently wiping to `[]`, and displays an inline red error strip with `ပြန်စမ်းပါ` retry button.

### Item 4 — Dashboard Honesty
- `src/pages/HomePage.tsx:269, 319-320, 344-354, 441, 463-496`:
  - Checks `profs.error` (and `staffDir.error` for non-OM) inside `Dashboard.load()` so profile fetch failure surfaces as a load error rather than silently relabelling workers `'အခြား ဝန်ထမ်း'`.
  - Tracks `hasLoaded`; when `initialLoadFailed` (`!loading && !hasLoaded && msg !== null`), renders an error panel with `ပြန်စမ်းပါ` retry button instead of rendering 9 tiles as `0 ကျပ်` and hides the empty employee summary card (`:563`).

### Item 5 — Freshness Lifecycle & Date/Month Picker Caps
- `src/lib/homeDashboard.ts:231-252` & `src/pages/HomePage.tsx:261, 369-423`:
  - Tracks `followingToday` (`true` initially; updated whenever the user changes the date picker at `:452-456`).
  - 30-second timer checks `shouldPollDashboard()` — pauses when `document.visibilityState !== 'visible'` OR when `date !== todayYangon()`.
  - `visibilitychange` and `window` `focus` listeners invoke `resolveDateOnResume()`: if midnight Yangon rolled over while `followingToday`, advances `date` to the new Yangon day; otherwise refreshes immediately when viewing today.
  - Added `max={todayYangon()}` on Dashboard date input (`HomePage.tsx:451`) and `max={todayYangon().slice(0, 7)}` on `BackupCard` monthly picker (`HomePage.tsx:146`).

### Item 6 — Delivery Trips vs. Bottle-Only Pickups Split
- `src/lib/homeDashboard.ts:77-109` (`summarizeDayTotals`) & `:182-183` (`buildEmployeeSummaries`):
  - `figs.trips` and `empRows[].trips` count ONLY delivery trips (`delivered_qty > 0`).
  - Bottle-only pickups (`delivered_qty === 0 && returned_qty > 0`) are counted separately as `bottleOnlyTrips` and rendered as a sub-caption (`ဗူးခွံသီးသန့် N ခရီး`) on the existing standalone `ပို့ဆောင်မှု အရေအတွက်` StatCard (`HomePage.tsx:503-507`) and per-employee trips cells (`:614-618, 686-690`). Standalone tile layout preserved unchanged.

### Item 7 — Consistency
- `src/pages/HomePage.tsx:1225, 1250`: Replaced `role === 'owner' && <BackupCard />` with canonical `isPrimaryOwner && <BackupCard />` from `useAuth()`.

---

## 3. Explicitly Out of Scope (Not Built — Reserved for Pack C)

- "အာရုံစိုက်ရန်" attention strip, total receivable tile, cash-vs-digital split, tappable-tile regrouping, header subtitle wording, any DB/SQL migration, and `agent_bottle_monitor`.

---

## 4. Security & Hygiene Checklist (`AGENTS.md`)

- [x] **No DB / RLS weakenings:** `supabase/` and `tests/sql/` have zero diffs; all 33 SQL suites pass unchanged.
- [x] **Role isolation intact:** `expenses` and `cash_handovers` queries remain gated on `isOM`; `HandoverBadge` and `/handover` links render for `isOM` only; `BackupCard` uses `isPrimaryOwner`; staff view uses RLS-scoped queries + `staff_directory()`.
- [x] **i18n & terminology:** All 16 new/changed Burmese strings added to `src/lib/i18nDict.ts` (`1,487` unique keys, `0` duplicates); verified `toEnglish()` output on new strings (no substring clobbering on `"လို"`/`"ပို"`); `0` occurrences of `ဘူး` in `HomePage.tsx`; `0` forbidden terms (`ပုလင်း`/`ရောင်းရငွေ`/`ရောင်းအား`).

---

## 5. Actual Verification Gate Outputs (Verbatim)

### Gate 1 — SQL Database Rules Suite (`tests/run-sql-tests.sh`, PG 17.12 + `pg_cron` 1.6)

Command:
```bash
WF_SQL_IN_PLACE=1 DATABASE_URL=postgresql://postgres:postgres@127.0.0.1:55434/postgres bash tests/run-sql-tests.sh
```

Actual output (exit code `0`):
```text
SQL target: in-place throwaway 127.0.0.1:55434/postgres (database is not dropped)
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
SUITE RESULT: ALL PASS
```

### Gate 2 — Unit Tests (`npm test`)

Actual output (exit code `0`):
```text
npm notice run water-factory-management-system@0.1.0 test
npm notice run vitest run

 RUN  v5.1.0 /home/antigravity/Khinelintun91/water-factory-management-system

  ✓ tests/unit/friendlyError.test.ts (20 tests) 87ms
  ✓ tests/unit/homeDashboard.test.ts (9 tests) 36ms
  ✓ tests/unit/entryMode.test.ts (20 tests) 108ms
  ✓ tests/unit/agentMonitor.test.ts (9 tests) 54ms
  ✓ tests/unit/pack2Guards.test.ts (14 tests) 20ms
  ✓ tests/unit/profileFetch.test.ts (13 tests) 36ms
  ✓ tests/unit/authRoles.test.ts (11 tests) 112ms
  ✓ tests/unit/entrySafety.test.ts (14 tests) 83ms
  ✓ tests/unit/handoverCount.test.ts (27 tests) 33ms
  ✓ tests/unit/moneyInput.test.ts (3 tests) 27ms
  ✓ tests/unit/cashAllocation.test.ts (21 tests) 55ms
  ✓ tests/unit/offlineQueue.test.ts (8 tests) 156ms
  ✓ tests/unit/bottleCount.test.ts (12 tests) 64ms
  ✓ tests/unit/closeoutGuard.test.ts (7 tests) 44ms
  ✓ tests/unit/backupOverdue.test.ts (6 tests) 44ms
  ✓ tests/unit/cardFace.test.ts (4 tests) 34ms
  ✓ tests/unit/themeToggle.test.ts (4 tests) 16ms

 Test Files  17 passed (17)
      Tests  202 passed (202)
   Start at  07:15:17
   Duration  15.89s (import 48%, transform 26%, tests 20%, worker 6%)
```

### Gate 3 — TypeScript & Production Build (`npm run build`)

Actual output (exit code `0`):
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
✓ 525 modules transformed.
rendering chunks...
computing gzip size...
dist/index.html                                0.89 kB │ gzip:   0.46 kB
dist/assets/index-B1R8-vS6.css                67.98 kB │ gzip:  11.13 kB
dist/assets/MonthlyTrendChart-FDLhflsC.js    410.94 kB │ gzip: 118.46 kB
dist/assets/xlsx-DYas4hFQ.js                 429.18 kB │ gzip: 142.94 kB
dist/assets/index-CHdML-Kt.js              1,050.31 kB │ gzip: 265.04 kB
✓ built in 13.53s
```
