# Build Report — Agent Monitor v1 (Migration 0056)

- **Date:** 2026-11-29
- **Branch:** `feat/agent-monitor-v1` (from `origin/main @ 85205c7`, migrations `0001`–`0055` live)
- **Migration:** `supabase/migrations/0056_agent_monitor.sql` (appended once to `supabase/apply_all.sql`, lines `14718`–`15483`, byte-identical — 764 lines, 31,784 bytes)
- **Live DB Status:** NOT applied (code + PR + test evidence only; owner authorizes merge and live apply separately)
- **Authoritative Spec:** `docs/reports/agent-monitor-lock-advice-2026-11-29.md` Section 2.1 + build prompt

---

## 1. Files Changed

| File | Purpose |
|---|---|
| `supabase/migrations/0056_agent_monitor.sql` | Adds ONE read-only `SECURITY DEFINER` RPC `public.agent_bottle_monitor()` (`STABLE`, `is_owner_manager()` gate raising `not_authorized`). Zero new tables, zero triggers, zero cron changes. |
| `supabase/apply_all.sql` | Appended `0056_agent_monitor.sql` once (`14718`–`15483`), verified byte-identical (`APPLY_ALL_0056_IDENTICAL_OK`). |
| `src/lib/agentMonitor.ts` | Pure client helpers: `sortMonitorRows`, `colourLabel`, `capacityChip`, `summarizeMonitorCounts`, `depositBarPct`, `parseMonitorRows`. |
| `src/lib/friendlyError.ts` | Added `not_authorized` to the `NO_PERMISSION` error mapping family. |
| `src/lib/i18nDict.ts` | Added 38 new English dictionary entries covering all new Burmese UI & RPC driver strings (0 duplicate keys). |
| `src/components/icons.tsx` | Added stroke nav icon for `/agent-monitor`. |
| `src/App.tsx` | Added OM-only route `/agent-monitor` (`roles: ['owner', 'manager']`) and nav item `ဗူးစောင့်ကြည့်` directly below `ဗူးလက်ကျန်` (`/inventory`). |
| `src/pages/AgentMonitorPage.tsx` | New read-only OM monitoring page: summary strip, sorted traffic-light cards (`RED → YELLOW → GREY → GREEN`), factual lines, separate deposit-capacity chips (`>= 90%`), GREY factual deposit bar & since-start totals, tap-to-expand 4-week breakdown (`weeks jsonb`) + raw sub-scores + `AgentDetailPage` drill-down link, and collapsed paused-agent footer. |
| `src/pages/InventoryPage.tsx` | Added one compact bridge row below the KPI cards (`ကိုယ်စားလှယ် ဗူးစောင့်ကြည့်ရန် →`) with `🔴 N · 🟡 M` count pills shown only when `N + M > 0`. |
| `tests/sql/29_agent_monitor.sql` | New SQL rules suite testing all 8 required scenarios + zero-entry GREY, paused footer, closed-agent exclusion, and role gates. Zero existing SQL suites modified. |
| `tests/unit/agentMonitor.test.ts` | New Vitest suite covering sorting, labels, capacity chip thresholds, summary counts, deposit bar clamping, RPC payload parsing, and `not_authorized` error mapping. |

---

## 2. Implementation Notes

- **`paused_holding` delivery choice:** Returned as a `jsonb` array (`[{id, code, name, held}]` ordered by `held desc, name asc`) attached identically to every row of `public.agent_bottle_monitor()` — keeping the migration strictly to **one read-only RPC** (`AgentMonitorPage` calls it once on load and once on Refresh). Only active unclosed agents (`active = true AND closed_at IS NULL`) appear in the main list; closed agents are excluded completely; paused unclosed agents with `held > 0` appear in `paused_holding`.
- **Canonical `H(a, d)` parity:** Uses `public.agent_held(a.id)` at `T` (`Asia/Yangon` today) and mirrors its exact 4 terms (`daily_entries`, `agent_damage_charges WHERE destroys_bottle`, `agent_settlements`, `fleet_events WHERE kind = 'agent_loss_waived'`) historically via sparse daily deltas.
- **Non-recursive clean buckets (`Min3Avg × 1.30`):** Fixed 28-day buckets `[first_entry + 14 + 28k, first_entry + 41 + 28k]` complete when `b_end < eval_date`, qualified locally by `D_28 >= 100`, `delivery_days >= 4`, `H_floor >= 20`, and standalone `S_drift(b_end) >= 80` (inactive for non-low-volume reason counts as `>= 80`).
- **Smoothing & display clamping:** Internal evaluations at `T, T-7, T-14, T-21, T-28, T-35` compute full confirmed `(eff_pct, colour)` for all 4 `weeks` entries (`T, T-7, T-14, T-21`). `S_quiet` is strictly veto-only (never produces GREEN without an active circulation score). `S_float` is ungated by `D_28` (active whenever `H_floor >= 20`, Day 98+; `< 20` scores `100` when `D_28 >= 100`, inactive otherwise). `S_drift` and `S_float` both require 2 consecutive weeks `< 55` for Red; Yellow requires 2 consecutive weeks `< 80` for `S_drift` and 3 consecutive weeks `< 80` for `S_float`. B2 cap (`clean_buckets < 4` → `>= 55`) lifts when raw `S_float < 25` at `T` and `T-7`. Effective percentage always agrees with the displayed colour band.
- **No badges on `AgentsPage` / `CollectionsPage`:** Left untouched per spec; `AgentDetailPage` is drill-down link only.
- **Out-of-scope items NOT built (v1.1):** Peer-median adjustment, Sunday digest line, snooze/dismiss, notifications, or any write path.

---

## 3. Security Checklist

- [x] New table? None (zero new tables, zero triggers, zero cron changes).
- [x] New query path? `public.agent_bottle_monitor()` enforces `public.is_owner_manager()` server-side (`not_authorized`, SQLSTATE `42501`), revoked from `public, anon`, granted to `authenticated`. Staff and Agent roles are rejected in Postgres (verified in `tests/sql/29_agent_monitor.sql` test #7). Route `/agent-monitor` is guarded to `['owner', 'manager']` in `src/App.tsx`.
- [x] Edit/delete path? None (read-only RPC + read-only page).
- [x] `audit_log`? Untouched (remains insert-only for everyone).

---

## 4. Verification & Gate Outputs (Verbatim)

### 4.1 `apply_all.sql` & Terminology / i18n Checks

```text
APPLY_ALL_0056_IDENTICAL_OK: lines 14718..15483, 764 lines, 31784 bytes
TERMINOLOGY_CLEAN_OK
I18N_NEW_KEYS_CLEAN_OK (total keys=1403, new_dups=0)
```

### 4.2 Gate 1 — SQL Rules Suite (`tests/run-sql-tests.sh` on Throwaway Postgres 17.12 + `pg_cron` 1.6)

```text
SQL target: in-place throwaway 127.0.0.1:55432/postgres (database is not dropped)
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
SUITE RESULT: ALL PASS
```

### 4.3 Gate 2 — Unit Tests (`npm test`)

```text
 RUN  v5.1.0 /home/antigravity/Khinelintun91/water-factory-management-system

 ✓ tests/unit/friendlyError.test.ts (19 tests) 67ms
 ✓ tests/unit/entrySafety.test.ts (14 tests) 45ms
 ✓ tests/unit/agentMonitor.test.ts (7 tests) 40ms
 ✓ tests/unit/handoverCount.test.ts (27 tests) 44ms
 ✓ tests/unit/offlineQueue.test.ts (8 tests) 22ms
 ✓ tests/unit/entryMode.test.ts (20 tests) 20ms
 ✓ tests/unit/bottleCount.test.ts (12 tests) 13ms
 ✓ tests/unit/cashAllocation.test.ts (21 tests) 14ms
 ✓ tests/unit/themeToggle.test.ts (4 tests) 9ms
 ✓ tests/unit/moneyInput.test.ts (3 tests) 15ms
 ✓ tests/unit/profileFetch.test.ts (13 tests) 13ms
 ✓ tests/unit/backupOverdue.test.ts (3 tests) 8ms
 ✓ tests/unit/cardFace.test.ts (4 tests) 7ms

 Test Files  13 passed (13)
      Tests  155 passed (155)
   Duration  3.87s
```

### 4.4 Gate 3 — Production Build (`npm run build`)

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
dist/assets/index-CSoGS9Sv.css                65.96 kB │ gzip:  10.82 kB
dist/assets/MonthlyTrendChart-BangMVLn.js    410.94 kB │ gzip: 118.46 kB
dist/assets/xlsx-DYas4hFQ.js                 429.18 kB │ gzip: 142.94 kB
dist/assets/index-CcO0PLxo.js              1,014.17 kB │ gzip: 257.52 kB
✓ built in 11.17s
```
