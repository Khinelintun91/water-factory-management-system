# Build Report — Agent Monitor v1.1: Silence Alert (Migration 0057)

- **Date:** 2026-11-29
- **Base:** `origin/main @ af6f5b1` (PR #43 merged; migrations `0001`–`0056` live; `0057` confirmed free)
- **Branch:** `feat/agent-monitor-silence-v1-1`
- **Migration:** `supabase/migrations/0057_agent_monitor_silence.sql` (appended once to `supabase/apply_all.sql`, lines `15483`–`16201`, byte-identical — 717 lines, 28,205 bytes)
- **Live DB Status:** NOT applied (code + PR + test evidence only; owner authorizes merge and live apply separately)

---

## 1. Files Changed

| File | Purpose |
|---|---|
| `supabase/migrations/0057_agent_monitor_silence.sql` | Adds `IMMUTABLE ROWS 1` helper `public._monitor_silence_at()`, adds `ROWS 1` planner metadata to existing single-row helpers `_monitor_inputs_at` & `_monitor_quiet_at` (eliminating multi-second LLVM JIT overhead), and extends `public.agent_bottle_monitor()` with 4 new columns ONLY (`op_days_silent`, `del_gap_28`, `silence_level`, `silence_text`). All 24 v1 columns & math untouched. |
| `supabase/apply_all.sql` | Appended `0057_agent_monitor_silence.sql` once (`15483`–`16201`), verified byte-identical (`0057_APPLY_ALL_IDENTICAL_OK`). |
| `src/lib/agentMonitor.ts` | Added `SilenceLevel`, extended `AgentMonitorRow` + `parseMonitorRows`, updated `sortMonitorRows` (URGENT silence promoted above `RED → YELLOW → GREY → GREEN`; WATCH keeps normal colour order), added `summarizeSilenceAlerts` & `silenceChip`. |
| `src/pages/AgentMonitorPage.tsx` | Added top Silence Alert banner (hidden when none; lists Urgent `name (code) — N ရက်` + Watch count line) and neutral silence chips on Watch/Urgent cards (strictly outside `BottleHealth%`). No other pages modified. |
| `src/lib/i18nDict.ts` | Added 4 new Burmese UI/driver strings for v1.1 Silence Alert (0 duplicate keys). |
| `tests/sql/30_agent_monitor_silence.sql` | New SQL rules suite covering all required silence thresholds, bottle-only return reset, `held = 19` gate, paused footer, rainy pauser, `del_gap_28 = 3`, fallback `2.0`, Thingyan 7-day shutdown, role gate, and v1 `BottleHealth%` preservation. `tests/sql/29_agent_monitor.sql` untouched (`SUITE_29_UNCHANGED_OK`). |
| `tests/unit/agentMonitor.test.ts` | Expanded Vitest coverage for URGENT top sorting, WATCH normal colour order, `summarizeSilenceAlerts`, `silenceChip`, and v1.1 RPC parsing. |

---

## 2. Locked Rule Implementation & Fallback Definition

- **Activity & Operating Days:**
  - `last_act_date` = `MAX(entry_date <= T)` where `delivered_qty > 0 OR returned_qty > 0` (bottle-only returns from `0049` reset the silence counter).
  - `op_days` = sorted array of distinct `entry_date <= T` across ALL rows in `daily_entries` (factory operating days).
  - `op_days_silent` = `greatest(0, _monitor_point_idx(op_dts, T) - _monitor_point_idx(op_dts, last_act_date))` (`O(log N)` binary search). Factory-closed days (e.g., Thingyan) do not appear in `op_dts` and add `0`.
- **`del_gap_28` & Pinned Fallback:**
  - Computed as the median calendar-day gap between consecutive delivery dates (`delivered_qty > 0`) in `(last_act_date - 28, last_act_date]`, floored at `1.0` and rounded to 2 decimals.
  - **Fallback when fewer than 2 delivery dates exist in `(last_act_date - 28, last_act_date]`:** **`del_gap_28 = 2.0`** → Watch at `max(4, ceil(3 × 2.0)) = 6` operating days, Urgent at `max(7, ceil(5 × 2.0)) = 10` operating days (pinned in `tests/sql/30_agent_monitor_silence.sql` test #7). For zero-entry agents (`last_act_date IS NULL`), `op_days_silent = 0`, `del_gap_28 = NULL`, `silence_level = 'NONE'`, `silence_text = ''`.
- **Thresholds & Gate:**
  - Requires `held >= 20` (`public.agent_held(a.id)` at `T`) and `active = true AND closed_at IS NULL` (paused agents stay in `paused_holding` footer only).
  - `WATCH`: `op_days_silent >= max(4, ceil(3.0 * del_gap_28))`
  - `URGENT`: `op_days_silent >= max(7, ceil(5.0 * del_gap_28))`
  - `silence_text`: `'ရေမယူ/ဗူးမအပ်တာ ' || op_days_silent || ' ရက်'` (neutral, non-accusatory; `''` when `'NONE'`).
- **v1 Parity & Live Scoreboard Note:**
  - Diff of all v1 CTEs between `0056` and `0057` is zero-change (only additive `op_days` & `act_arrays` CTEs).
  - Verified **0 differing rows across all 24 v1 columns** between `0056` and `0057` on our 25-agent / 12,450-entry VM benchmark below (`V1_PARITY_IDENTICAL_OK`). Live DB verification against the exact 22 seeded codes (`01`–`22`) is **UNVERIFIED** from this VM (no live Supabase access per `AGENTS.md`) and will be verified by Muse on the PR preview / live test DB.

---

## 3. Live-Volume Performance Measurement & JIT Fix

- **Root-cause optimization caught during benchmarking:** Adding `ROWS 1` to `public._monitor_silence_at()` and `ALTER FUNCTION ... ROWS 1` to the existing single-row helpers `_monitor_inputs_at()` and `_monitor_quiet_at()` eliminated Postgres 17's `1000^3` cardinality blowup (which previously inflated planner cost to `82B` and triggered `5.4s` of LLVM JIT compilation when `jit = on`).
- **Measured on throwaway Postgres 17.12 with 25 active agents / 12,450 `daily_entries` spanning 2 years (730 days):**

```text
NOTICE:  BENCH_DATASET: active_agents=25, daily_entries=12450
NOTICE:  BENCH_0057_RUN_1: 25 rows in 279.9 ms
NOTICE:  BENCH_0057_RUN_2: 25 rows in 239.4 ms
NOTICE:  BENCH_0057_RUN_3: 25 rows in 237.6 ms
NOTICE:  BENCH_0056_RUN: 25 rows in 5681.7 ms
NOTICE:  V1_PARITY_IDENTICAL_OK: 0 differing rows across all 24 columns (25 agents)
```

- Steady-state runtime is **~0.24 seconds** (well under the 3.0-second owner budget, and ~24× faster than `0056` under Postgres 17 default `jit = on`).

---

## 4. Security Checklist

- [x] New table? None (zero new tables, zero triggers, zero cron changes).
- [x] New query path? `public.agent_bottle_monitor()` keeps the exact `is_owner_manager()` gate (`not_authorized`, `42501`), revoked from `public, anon`, granted to `authenticated`; `_monitor_silence_at()` revoked from `public, anon, authenticated`. Verified in `tests/sql/30_agent_monitor_silence.sql` test #9.
- [x] Edit/delete path? None (read-only RPC + read-only page).
- [x] `audit_log`? Untouched.

---

## 5. Verification & Gate Outputs (Verbatim)

### 5.1 Integrity & Terminology Checks

```text
0057_APPLY_ALL_IDENTICAL_OK: lines 15483..16201, 717 lines, 28205 bytes
SUITE_29_UNCHANGED_OK
TERMINOLOGY_CLEAN_OK
I18N_NEW_KEYS_CLEAN_OK (total keys=1407, new_dups=0)
```

### 5.2 Gate 1 — SQL Rules Suite (`tests/run-sql-tests.sh` on Throwaway Postgres 17.12 + `pg_cron` 1.6)

```text
SQL target: in-place throwaway 127.0.0.1:55433/postgres (database is not dropped)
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
SUITE RESULT: ALL PASS
```

### 5.3 Gate 2 — Unit Tests (`npm test`)

```text
 RUN  v5.1.0 /home/antigravity/Khinelintun91/water-factory-management-system

 ✓ tests/unit/friendlyError.test.ts (19 tests) 80ms
 ✓ tests/unit/entrySafety.test.ts (14 tests) 67ms
 ✓ tests/unit/handoverCount.test.ts (27 tests) 37ms
 ✓ tests/unit/agentMonitor.test.ts (9 tests) 121ms
 ✓ tests/unit/offlineQueue.test.ts (8 tests) 26ms
 ✓ tests/unit/entryMode.test.ts (20 tests) 27ms
 ✓ tests/unit/moneyInput.test.ts (3 tests) 8ms
 ✓ tests/unit/cashAllocation.test.ts (21 tests) 16ms
 ✓ tests/unit/bottleCount.test.ts (12 tests) 12ms
 ✓ tests/unit/profileFetch.test.ts (13 tests) 27ms
 ✓ tests/unit/themeToggle.test.ts (4 tests) 11ms
 ✓ tests/unit/backupOverdue.test.ts (3 tests) 15ms
 ✓ tests/unit/cardFace.test.ts (4 tests) 10ms

 Test Files  13 passed (13)
      Tests  157 passed (157)
   Duration  5.82s
```

### 5.4 Gate 3 — Production Build (`npm run build`)

```text
> water-factory-management-system@0.1.0 build
> node scripts/gen-icons.mjs && tsc --noEmit && vite build

icon: public/icons/icon-192.png 1782 bytes
icon: public/icons/icon-512.png 5504 bytes
icon: public/icons/maskable-512.png 3724 bytes
icon: public/apple-touch-icon.png 1182 bytes
icon: public/favicon.png 606 bytes
vite v7.3.7 building client environment for production...
transforming...
✓ 520 modules transformed.
rendering chunks...
computing gzip size...
dist/index.html                                0.89 kB │ gzip:   0.46 kB
dist/assets/index-CoZGQsFz.css                66.51 kB │ gzip:  10.91 kB
dist/assets/MonthlyTrendChart-BZQg0XuJ.js    410.94 kB │ gzip: 118.46 kB
dist/assets/xlsx-DYas4hFQ.js                 429.18 kB │ gzip: 142.94 kB
dist/assets/index-BanuGI8k.js              1,016.96 kB │ gzip: 258.20 kB
✓ built in 17.50s
```
