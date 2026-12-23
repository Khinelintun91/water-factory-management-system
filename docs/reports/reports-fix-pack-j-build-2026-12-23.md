# Fix Pack J — Reports Page & Write-Off Hardening Build Report (Migration `0068`)

- **Date:** 2026-12-23
- **Branch:** `feat/reports-fix-pack-j`
- **Base:** `main` @ `e45bf4b` (migrations `0001`–`0067`)
- **Source review:** `docs/reports/reports-review-2026-12-23.md` (branch `docs/reports-review-2026-12-23` @ `05f490e`, findings `J1–J20`)
- **Live DB status:** **NOT APPLIED** (code + PR only; explicit owner approval required before merge or live Supabase apply)

## Owner Decisions Implemented (All 3 = Option A + Cross-Page Write-Off Requirement)
1. **Damage Charges in Profit (Option A):** `agent_damage_charges` are included in `receivable`, `receivableRaw`, `_report_aging_rows()`, `report_aging()`, `perAgent.damageCharges`, `totals.damageCharges`, `hasData`, AND `profit` (`sales + forfeitureIncome + damageCharges - expenses - payroll - writeOffs`) in both `report_range()` and `report_months()`.
2. **Over-Debt Write-Off Block (Option A + Owner Extra Requirement):** `public.create_write_off(p_agent_id, p_amount, p_note, p_client_request_id)` locks the agent row `FOR UPDATE` and rejects `p_amount > greatest(agent_outstanding(p_agent_id), 0)` with `writeoff_exceeds_debt`. **All 3 UI write-off sites** (`ReportsPage.tsx`, `AgentDetailPage.tsx`, `CloseoutPage.tsx`) now call `create_write_off()` RPC, keeping untouched SQL suite `32_pre_pilot_hardening_pack2.sql` 100% green.
3. **`employeePerf` Attribution (Option A):** `bottles`, delivery `cash`, and `debtCash`/`debtDigital` are all attributed to `coalesce(received_by, created_by)` (`0052`/`0066`), with physical cash vs direct-to-bank digital (`KBZPay`/`WavePay`/`Bank`) separated in both `totals` and `employeePerf`.

---

## Per-Item Implementation Matrix (`J-A`–`J-I`)

| Item | Review Ref | Status | Implementation (`file:line`) |
|---|---|---|---|
| **J-A** | J1, J5, J14, J20 | DONE | `supabase/migrations/0068_reports_fix_pack_j.sql:160-476,650-677` (`_report_aging_rows()`, `report_range()`, `report_aging()`: adds `agent_damage_charges` to receivable/aging/profit/hasData, excludes settled agents `<= p_as_of`/`p_to` from receivable/receivableRaw/aging, removes duplicate ` (ဖျက်ပြီး)` suffix from `perAgent.name`) |
| **J-B** | J2 | DONE | `supabase/migrations/0068_reports_fix_pack_j.sql:345-363,430-434` (`perAgent.bottles` subtracts `agent_damage_charges.qty WHERE destroys_bottle` and `fleet_events WHERE kind = 'agent_loss_waived'`, matching canonical `agent_held()` `0053`) |
| **J-C** | J3, J9 | DONE | `supabase/migrations/0068_reports_fix_pack_j.sql:375-389,500-557` (`collectedCash`/`collectedDigital`, `employeePerf` attributed to `coalesce(received_by, created_by)` with `debtCash`, `debtDigital`, `cashTotal`, `total`); `src/pages/ReportsPage.tsx:444-456,743-789` |
| **J-D** | J1, J4, J10, J11 | DONE | `supabase/migrations/0068_reports_fix_pack_j.sql:579-648` (`report_months()` rewritten with index-friendly date range bounds + `damage` in profit); `:557-568` (global `earliestYear` across business tables); `src/pages/ReportsPage.tsx:314-345` (per-year mode passes `p_cap = ${trendYear}-12-31` and shows honest error + Retry) |
| **J-E** | J6 | DONE | `supabase/migrations/0068_reports_fix_pack_j.sql:33-158` (`write_offs.client_request_id` + unique partial index + immutable trigger + idempotent `public.create_write_off(...)` enforcing OM gate, `FOR UPDATE` agent lock, `note >= 2`, `writeoff_exceeds_debt`); `src/pages/AgentDetailPage.tsx:600-645`; `src/pages/CloseoutPage.tsx:328-370` |
| **J-F** | J6, J19 | DONE | `src/pages/ReportsPage.tsx:425-483,791-902` (includes paused `!closed_at && !archived_at` agents with `(နားထားသည်)`, displays live agent debt, `<MoneyInput>`, 2-step confirmation with before→after debt preview, `month_locks` gate, idempotent `create_write_off` RPC, `try/finally`); `src/components/MonthLockCard.tsx:23-135,247-254` (`onChanged` + `okMsg`) |
| **J-G** | J7, J8, J12, J15 | DONE | `src/pages/ReportsPage.tsx:180-296,314-345,410-423,581-630` (`loadSeqRef` race guard, `fetchAll` with `.order('id')` for agents/profiles/disputes/entries/linked payments, midnight `visibilitychange`/`focus` rollover, `from <= to` validation + 1-tap presets `ဒီနေ့`/`ဒီလ`/`ပြီးခဲ့သည့်လ`/`ဒီနှစ်`, honest error + Retry banners, Daily Brief `unpaidTrips` credits entry-linked payments) |
| **J-H** | J13, J14, J16, J17, J18 | DONE | `src/pages/ReportsPage.tsx:597,678,708-741,978` (`grid-cols-1 sm:grid-cols-2` dates, `grid-cols-1 sm:grid-cols-3` aging, single `(ဖျက်ပြီး)` badge, `/agents/:id` links, `ပါဝင်သည့်လ` typo fix); `src/lib/reportsHelpers.ts:172-254` (7-sheet Excel export); `src/lib/i18nDict.ts:1831-1860` (`0` duplicates, `0` untranslated); `src/lib/friendlyError.ts:54-56` |
| **J-I** | Tests | DONE | `tests/sql/41_reports_pack_j.sql` (new), `tests/unit/reportsHelpers.test.ts` (new), `tests/unit/friendlyError.test.ts` (updated) |

---

## Files Changed

- **DB / Migrations:**
  - `supabase/migrations/0068_reports_fix_pack_j.sql` (new)
  - `supabase/apply_all.sql` (byte-identical `0068` block appended)
- **SQL Tests:**
  - `tests/sql/41_reports_pack_j.sql` (new)
- **UI & Libs:**
  - `src/lib/reportsHelpers.ts` (new)
  - `src/lib/friendlyError.ts`
  - `src/lib/i18nDict.ts`
  - `src/components/MonthLockCard.tsx`
  - `src/pages/ReportsPage.tsx`
  - `src/pages/AgentDetailPage.tsx`
  - `src/pages/CloseoutPage.tsx`
- **Unit Tests:**
  - `tests/unit/reportsHelpers.test.ts` (new)
  - `tests/unit/friendlyError.test.ts`
- **Docs:**
  - `docs/reports/reports-fix-pack-j-build-2026-12-23.md` (this report)

---

## Verification & Verbatim Gate Outputs

### 1. `apply_all.sql` Byte-Identity, i18n, Spelling & Untouched Suites Check

```text
APPLY_ALL_0068_BYTE_IDENTICAL: PASS
MIG_BYTES: 33043 SLICE_BYTES: 33043
SHA256: 39758c128b886ce9fb1ad7bf7e1508df68c91d58a8c750a026c357741086a906
I18N_DUPLICATES: 0
NEW_STRINGS_UNTRANSLATED: 0
BUU_TYPOS: 0
UNTOUCHED_SUITES_01_40_DIFF_FILES: 0
STRAY_CONTAINERS: 0
```

### 2. SQL Rules Suite Gate (`tests/run-sql-tests.sh` on PG 17.12 + `pg_cron` 1.6)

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
PASS sql/38_agents_pack_g.sql
PASS sql/39_handover_pack_h.sql
PASS sql/40_expenses_pack_i.sql — 40_expenses_pack_i: all assertions passed
PASS sql/41_reports_pack_j.sql — 41_reports_pack_j: all assertions passed
SUITE RESULT: ALL PASS
STRAY_CONTAINERS: 0
```

### 3. Unit Tests Gate (`npm test`)

```text
 RUN  v5.1.0 /home/antigravity/Khinelintun91/water-factory-management-system

  ✓ tests/unit/agentsPackG.test.ts (7 tests) 99ms
  ✓ tests/unit/paymentsPackF.test.ts (15 tests) 104ms
  ✓ tests/unit/entriesPackE.test.ts (12 tests) 113ms
  ✓ tests/unit/entrySafety.test.ts (14 tests) 46ms
  ✓ tests/unit/homeAttention.test.ts (15 tests) 53ms
  ✓ tests/unit/friendlyError.test.ts (22 tests) 50ms
  ✓ tests/unit/expensesHelpers.test.ts (10 tests) 47ms
  ✓ tests/unit/agentMonitor.test.ts (9 tests) 61ms
  ✓ tests/unit/offlineQueue.test.ts (8 tests) 23ms
  ✓ tests/unit/handoverCount.test.ts (28 tests) 57ms
  ✓ tests/unit/homeDashboard.test.ts (13 tests) 58ms
  ✓ tests/unit/cashAllocation.test.ts (21 tests) 28ms
  ✓ tests/unit/entryMode.test.ts (20 tests) 61ms
  ✓ tests/unit/reportsHelpers.test.ts (8 tests) 73ms
  ✓ tests/unit/authRoles.test.ts (11 tests) 40ms
  ✓ tests/unit/bottleCount.test.ts (12 tests) 34ms
  ✓ tests/unit/profileFetch.test.ts (13 tests) 18ms
  ✓ tests/unit/pack2Guards.test.ts (14 tests) 17ms
  ✓ tests/unit/closeoutGuard.test.ts (13 tests) 12ms
  ✓ tests/unit/cardFace.test.ts (4 tests) 8ms
  ✓ tests/unit/backupOverdue.test.ts (6 tests) 14ms
  ✓ tests/unit/historyFilter.test.ts (2 tests) 8ms
  ✓ tests/unit/moneyInput.test.ts (3 tests) 12ms
  ✓ tests/unit/themeToggle.test.ts (4 tests) 7ms

 Test Files  24 passed (24)
      Tests  284 passed (284)
   Start at  16:50:42
   Duration  4.08s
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
✓ 534 modules transformed.
rendering chunks...
computing gzip size...
dist/index.html                                0.89 kB │ gzip:   0.46 kB
dist/assets/index-BijG-RLo.css                71.92 kB │ gzip:  11.60 kB
dist/assets/MonthlyTrendChart-D50DJt7r.js    410.94 kB │ gzip: 118.46 kB
dist/assets/xlsx-DYas4hFQ.js                 429.18 kB │ gzip: 142.94 kB
dist/assets/index-7jJM-ELT.js              1,212.84 kB │ gzip: 301.96 kB
✓ built in 9.53s
```

---

## Security & Deploy Order Checklist (`AGENTS.md`)
- [x] **No new tables**; `write_offs` RLS, same-day, month-lock, and `audit_log` immutability untouched.
- [x] **All 3 UI write-off sites** (`ReportsPage`, `AgentDetailPage`, `CloseoutPage`) route through `public.create_write_off(...)` (enforcing `is_owner_manager()`, `FOR UPDATE` agent lock, `note >= 2`, `writeoff_exceeds_debt`, and `client_request_id` idempotency).
- [x] **`_report_aging_rows()`** remains revoked from `public`, `anon`, `authenticated`; `report_range`, `report_months`, `report_aging`, and `create_write_off` enforce `is_owner_manager()` (`42501` for Staff/Agent).
- [x] **Safe deploy order:** Apply `0068_reports_fix_pack_j.sql` to live Supabase **FIRST**, then merge PR (since UI calls new `create_write_off()` RPC and reads new `report_range()` fields).
- [x] **Live Supabase untouched** — awaiting independent Review + explicit owner approval.
