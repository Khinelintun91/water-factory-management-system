# Build Report — Home Performance Pack A (`0060`)

- **Date:** 2026-12-02
- **Branch:** `feat/home-perf-pack-a-0060`
- **Base:** `origin/main @ 4715a8c` (migrations `0001`–`0059` verified before branching)
- **Migration:** `supabase/migrations/0060_home_perf_pack_a.sql` + byte-identical append to `supabase/apply_all.sql` (`7,360` bytes verified programmatically between `BEGIN/END MIGRATION` markers)
- **Live Supabase:** **NOT touched.** Migration is repo code only; applying to live Supabase requires separate explicit owner approval.
- **PR Merge:** **NOT merged.** Ready for independent review by Muse and owner decision.

---

## 1. Scope Delivered (DB-Only — Zero UI Changes)

Addresses Landmines 1 & 2 from `docs/reports/owner-home-review-2026-12-02.md` §5.2 (verified by Muse in code and live DB on 2026-12-02):

### A. Three Performance Indexes
1. `daily_entries_date_created_idx` on `public.daily_entries (entry_date desc, created_at asc, id asc)` — eliminates full sequential scans on HomePage's 30-second daily query (`WHERE entry_date = $1 ORDER BY created_at`).
2. `agent_payments_date_created_idx` on `public.agent_payments (payment_date desc, created_at asc, id asc)` — eliminates full sequential scans on HomePage's 30-second daily payments query (`WHERE payment_date = $1 ORDER BY created_at`).
3. `daily_entries_created_idx` on `public.daily_entries (created_at desc)` — gives `bottle_stock_summary()`'s since-last-count flow query (`WHERE agent_id IS NOT NULL AND created_at > v_last.counted_at`) an indexed access path.

### B. Set-Based Rewrite of `public.bottle_stock_summary()` Internals Only
- **Exact contract preserved (verified programmatically against `0053`):** identical function signature, all 17 return columns and types, `STABLE SECURITY DEFINER SET search_path = public`, `is_owner_manager()` gate raising `'bottle_stock_summary: not allowed'` with SQLSTATE `42501`, and `REVOKE ALL FROM public, anon` / `GRANT EXECUTE TO authenticated`.
- **Single-pass set-based aggregation:**
  - Single scan of `public.fleet_events` computing both `v_init` (`bool_or(kind = 'opening')`) and `v_fleet` (`sum(qty)`).
  - Replaced N+1 per-agent `public.agent_held(a.id)` scalar loops (plus 2 extra scalar calls per paused agent) with 4 single-pass `GROUP BY agent_id` CTEs (`daily_entries`, `agent_damage_charges WHERE destroys_bottle`, `agent_settlements`, `fleet_events WHERE kind = 'agent_loss_waived'`) joined once onto `public.agents`, computing both `v_with_agents` and `v_paused` (`paused_holding`) in one query.
  - Mirrors `public.agent_held(p_agent)` (`0053_bottle_stock.sql:168-198`) term for term.
- **Since-last-count flow query:** Uses `daily_entries_created_idx` (`created_at > v_last.counted_at`).

### C. New SQL Test Suite (`tests/sql/33_home_perf_pack_a.sql`)
- Verifies all 3 indexes exist in `pg_indexes` with expected tables and key definitions.
- Verifies `bottle_stock_summary()` grants (`authenticated` only; `public`/`anon` revoked) and OM role gate (staff blocked with exact SQLSTATE `42501`, agent blocked, NULL-role blocked, manager & owner allowed).
- Proves **exact 17-field equivalence** between rewritten `bottle_stock_summary()` and an inline reference computation built from the old `0053` per-agent scalar `public.agent_held(a.id)` calls across:
  1. Uninitialized baseline state (no `fleet_events`, no `bottle_counts`).
  2. Rich operational state combining: initialization, purchase (`+25`), factory loss (`-3`), damage-destroyed bottles (`destroys_bottle = true`, qty `2`), non-destroying parts charge (`destroys_bottle = false`, qty `4`), waived loss (`agent_loss_waived`, `-1`), closed-out agent settlement (`returned_bottles + missing_bottles`), paused agents (`held > 0` ordered `held desc, name` + paused agent with `held = 0` excluded), open `bottle_counts` discrepancy (`diff = -6`), and post-count delivery/return flow (`since_count_delivered > 0`, `since_count_returned = 2`).
  3. Stale-count state (`counted_at < now() - interval '3 days'` → `counts_stale = true`).

---

## 2. Explicitly Out of Scope & Untouched Surfaces

- **Zero UI changes:** `src/` is 100% untouched (`git diff src/` is empty); no new i18n strings.
- **Untouched DB functions:** `public.agent_held(uuid)` (13 other call sites depend on it) and `public.agent_bottle_monitor()` are 100% untouched.
- **Protected SQL test suites:** `tests/sql/29_agent_monitor.sql`, `tests/sql/30_agent_monitor_silence.sql`, `tests/sql/31_pre_pilot_hardening.sql`, and `tests/sql/32_pre_pilot_hardening_pack2.sql` are 100% untouched and all PASS.

---

## 3. Security Checklist (`AGENTS.md`)

- [x] **New tables / triggers:** None. Three B-tree indexes added; one existing read-only RPC's internal query plan rewritten.
- [x] **Query paths:** `bottle_stock_summary()` keeps exact `is_owner_manager()` gate (`42501`), `REVOKE ALL FROM public, anon`, `GRANT EXECUTE TO authenticated` (verified in `33_home_perf_pack_a.sql` §2). Agent isolation (`04_agent_isolation.sql`) and Staff `agent_contacts` restriction (`31_pre_pilot_hardening.sql`) unaffected.
- [x] **Edit/delete paths:** Untouched (same-day and month-lock guards unaffected).
- [x] **`audit_log`:** Untouched (strictly insert-only).
- [x] **Byte-identity:** `0060_home_perf_pack_a.sql` inside `supabase/apply_all.sql` verified byte-identical (`7,360` bytes).

---

## 4. Local Rig `EXPLAIN` & Volume Benchmark (Throwaway PG 17.12 — NOT Live DB)

Seeded inside the local throwaway Docker container (`25` agents, `12,500` `daily_entries` over 730 days, `5,000` `agent_payments` over 730 days, `ANALYZE` run on all touched tables):

### EXPLAIN 1 — HomePage `daily_entries` Day Query
```text
                                                QUERY PLAN                                                
----------------------------------------------------------------------------------------------------------
 Limit  (cost=65.91..65.96 rows=20 width=48)
   ->  Sort  (cost=65.91..65.96 rows=20 width=48)
         Sort Key: created_at
         ->  Bitmap Heap Scan on daily_entries  (cost=4.45..65.48 rows=20 width=48)
               Recheck Cond: (entry_date = ((now() AT TIME ZONE 'Asia/Yangon'::text))::date)
               ->  Bitmap Index Scan on daily_entries_date_created_idx  (cost=0.00..4.44 rows=20 width=0)
                     Index Cond: (entry_date = ((now() AT TIME ZONE 'Asia/Yangon'::text))::date)
(7 rows)
```

### EXPLAIN 2 — HomePage `agent_payments` Day Query
```text
                                                QUERY PLAN                                                
----------------------------------------------------------------------------------------------------------
 Limit  (cost=26.03..26.05 rows=7 width=32)
   ->  Sort  (cost=26.03..26.05 rows=7 width=32)
         Sort Key: created_at
         ->  Bitmap Heap Scan on agent_payments  (cost=4.34..25.94 rows=7 width=32)
               Recheck Cond: (payment_date = ((now() AT TIME ZONE 'Asia/Yangon'::text))::date)
               ->  Bitmap Index Scan on agent_payments_date_created_idx  (cost=0.00..4.34 rows=7 width=0)
                     Index Cond: (payment_date = ((now() AT TIME ZONE 'Asia/Yangon'::text))::date)
(7 rows)
```

### EXPLAIN 3 — `bottle_stock_summary()` Since-Last-Count Query
```text
                                          QUERY PLAN                                           
-----------------------------------------------------------------------------------------------
 Aggregate  (cost=65.56..65.58 rows=1 width=8)
   ->  Bitmap Heap Scan on daily_entries e  (cost=4.45..65.46 rows=21 width=8)
         Recheck Cond: (created_at > (now() - '1 day'::interval))
         Filter: (agent_id IS NOT NULL)
         ->  Bitmap Index Scan on daily_entries_created_idx  (cost=0.00..4.45 rows=21 width=0)
               Index Cond: (created_at > (now() - '1 day'::interval))
(6 rows)
```

### Local Timing — `bottle_stock_summary()` on 25 Agents / 12,500 Entries
```text
NOTICE:  BENCH_0060_RUN_1: 8.66 ms (with_agents=12518, paused=3, since_del=185)
NOTICE:  BENCH_0060_RUN_2: 4.16 ms (with_agents=12518, paused=3, since_del=185)
NOTICE:  BENCH_0060_RUN_3: 4.04 ms (with_agents=12518, paused=3, since_del=185)
```

---

## 5. Actual Verification Gate Outputs (Verbatim)

### Gate 1 — SQL Database Rules Suite (`tests/run-sql-tests.sh`, PG 17.12 + `pg_cron` 1.6)

Command:
```bash
WF_SQL_IN_PLACE=1 DATABASE_URL=postgresql://postgres:postgres@127.0.0.1:55433/postgres bash tests/run-sql-tests.sh
```

Actual output (exit code `0`):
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

  ✓ tests/unit/entrySafety.test.ts (14 tests) 74ms
  ✓ tests/unit/friendlyError.test.ts (20 tests) 142ms
  ✓ tests/unit/agentMonitor.test.ts (9 tests) 135ms
  ✓ tests/unit/offlineQueue.test.ts (8 tests) 51ms
  ✓ tests/unit/handoverCount.test.ts (27 tests) 70ms
  ✓ tests/unit/cashAllocation.test.ts (21 tests) 52ms
  ✓ tests/unit/bottleCount.test.ts (12 tests) 28ms
  ✓ tests/unit/entryMode.test.ts (20 tests) 141ms
  ✓ tests/unit/authRoles.test.ts (11 tests) 88ms
  ✓ tests/unit/pack2Guards.test.ts (14 tests) 106ms
  ✓ tests/unit/moneyInput.test.ts (3 tests) 60ms
  ✓ tests/unit/profileFetch.test.ts (13 tests) 92ms
  ✓ tests/unit/themeToggle.test.ts (4 tests) 12ms
  ✓ tests/unit/closeoutGuard.test.ts (7 tests) 25ms
  ✓ tests/unit/cardFace.test.ts (4 tests) 12ms
  ✓ tests/unit/backupOverdue.test.ts (3 tests) 12ms

 Test Files  16 passed (16)
      Tests  190 passed (190)
   Start at  05:55:26
   Duration  13.04s (import 45%, tests 34%, transform 12%, worker 9%)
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
✓ 524 modules transformed.
rendering chunks...
computing gzip size...
dist/index.html                                0.89 kB │ gzip:   0.46 kB
dist/assets/index-CA1HGbug.css                67.20 kB │ gzip:  11.00 kB
dist/assets/MonthlyTrendChart-Bo8BuNj6.js    410.94 kB │ gzip: 118.46 kB
dist/assets/xlsx-DYas4hFQ.js                 429.18 kB │ gzip: 142.94 kB
dist/assets/index-954b6adZ.js              1,040.32 kB │ gzip: 262.58 kB
✓ built in 12.50s
```
