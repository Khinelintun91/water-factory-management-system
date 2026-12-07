# Home Fix Pack D (`0062`) — Build Report (2026-12-05)

- **Branch:** `feat/home-fix-pack-d`
- **Base:** `main` @ `f34e0b9` (migrations `0001`–`0061`, after merged Home Packs A/B/C)
- **Migration added:** `supabase/migrations/0062_home_fix_pack_d.sql` (appended byte-identically to `supabase/apply_all.sql`, `9,131` bytes)
- **Authorized targeted test update:** `tests/sql/34_home_pack_c.sql` — ONLY assertions `5b` (`150`) and `5d` (`0`) + section-5 comment (owner + Muse explicit authorization; suites `29`–`33` and every other line of suite `34` 100% untouched)
- **Live Supabase touched:** **NO** (code only; live apply requires explicit owner approval)
- **PR merged:** **NO** (owner alone authorizes merge)

---

## 1. Exact FIFO Definition for `overdue60_amount` (D1)

Inside `public.home_attention_counts()` (`supabase/migrations/0062_home_fix_pack_d.sql`), let `v_today := (now() at time zone 'Asia/Yangon')::date` and `v_cutoff := v_today - 60`.

For each agent `a` in `public.agents`, using the exact same balance terms as `public.agent_outstanding(a.id)` / `total_receivable`:
- **`outstanding`** (unchanged from `0061` & `0058`):
  `SUM(daily_entries.delivered_qty::bigint * unit_price - amount_collected) - SUM(agent_payments.amount) - SUM(write_offs.amount) + SUM(agent_damage_charges.total)`
- **`old_charges`** (net unpaid charges strictly older than 60 days, aged by `entry_date` and `charge_date`):
  `SUM(delivered_qty::bigint * unit_price - amount_collected) FILTER (WHERE entry_date < v_cutoff)`
  `+ SUM(agent_damage_charges.total) FILTER (WHERE charge_date < v_cutoff)`
- **`fifo_credits`** (credits applied FIFO against the oldest charges first):
  `SUM(agent_payments.amount) + SUM(write_offs.amount)`
  `+ SUM(GREATEST(0, amount_collected - delivered_qty::bigint * unit_price)) FILTER (WHERE entry_date >= v_cutoff)`
- **Per-agent FIFO >60-day unpaid balance:**
  `agent_overdue60 = LEAST(GREATEST(outstanding, 0), GREATEST(old_charges - fifo_credits, 0))`
- **Factory-wide outputs:**
  - `total_receivable = COALESCE(SUM(outstanding), 0)` (exact mathematical match with `SUM(public.agent_outstanding(a.id))`)
  - `overdue60_amount = COALESCE(SUM(agent_overdue60), 0)`

Single-pass execution: adds `FILTER (WHERE entry_date < v_cutoff)` and `FILTER (WHERE charge_date < v_cutoff)` inside the existing `ent` and `dmg` CTEs — **zero extra table scans**.

---

## 2. Summary of Fixes (D1–D8)

| Defect | Summary of Implementation | Files |
|---|---|---|
| **D1 (HIGH)** | Replaced `0061`'s `min(entry_date)` heuristic with single-pass FIFO aging over `daily_entries` (`entry_date < today - 60`) and `agent_damage_charges` (`charge_date < today - 60`). Paid-off historical credit no longer ages new deliveries; damage-charge-only overdue debt is aged by `charge_date`. `total_receivable` formula unchanged. | `supabase/migrations/0062_home_fix_pack_d.sql`, `supabase/apply_all.sql`, `tests/sql/34_home_pack_c.sql` (5b/5d only), `tests/sql/35_home_fix_pack_d.sql` |
| **D2 (MED-HIGH)** | `HomeAttentionStrip` uses strict state machine `evaluateAttentionStripState()`: shows calm green `"ဒီနေ့ အရာအားလုံး ပုံမှန်ပါ"` ONLY when ALL 4 sources (`home_attention_counts`, `bottle_stock_summary`, `agent_bottle_monitor`, primary-owner backup) loaded OK with 0 errors and 0 chips. Any failed source renders its own error + `ပြန်စမ်းပါ` retry button (never calm green, never silently hidden). Moved `agent_bottle_monitor()` to **mount-only (OM only)** — never called on `visibilitychange`/focus return. | `src/lib/homeAttention.ts`, `src/components/HomeAttentionStrip.tsx`, `src/pages/HomePage.tsx`, `tests/unit/homeAttention.test.ts` |
| **D3 (MEDIUM)** | Option (b): `HandoverPage` uses `selectHandoverEmployees()` so deactivated-today `staff`/`manager`/`co_owner` with expected cash > 0 OR a saved `cash_handovers` row receive a settleable handover card (tagged `ပိတ်ထားသည်`), matching `0062` `unhanded_count` 1:1 while primary `owner` stays excluded in read-only `otherReceivers`. `homeDashboard.ts` tightened pending badge check strictly to `staff`/`manager`/`co_owner`. | `src/lib/handoverCount.ts`, `src/pages/HandoverPage.tsx`, `src/lib/homeDashboard.ts`, `tests/sql/35_home_fix_pack_d.sql`, `tests/unit/handoverCount.test.ts`, `tests/unit/homeDashboard.test.ts` |
| **D4 (MEDIUM)** | Removed duplicate `window.focus` listener in `Dashboard` (single `visibilitychange` listener only). Refreshed `loadLastBackup()` on `visibilitychange` (primary owner). Added `loadSeqRef` in-flight race guard on `Dashboard.load()`, `normalizeDateInput()` clear-date fallback to `todayYangon()`, and live `todayStr` state for `<input type="date" max={todayStr}>` across midnight. | `src/pages/HomePage.tsx`, `src/lib/homeDashboard.ts`, `tests/unit/homeDashboard.test.ts` |
| **D5 (LOW-MED)** | `0062` counts `write_offs` via `audit_log` (`table_name = 'write_offs' and action in ('insert', 'update', 'delete')`) in one indexed range scan on `audit_log_created_idx` — same-day-deleted write-offs remain visible and counted. Attention chip links to `/history?filter=today-events`; `HistoryPage` applies the exact matching Yangon day bounds + table/action filter server-side with a filter banner + `"မှတ်တမ်းအားလုံး ပြရန်"` clear button and honest load error state. | `supabase/migrations/0062_home_fix_pack_d.sql`, `src/lib/historyFilter.ts`, `src/lib/homeAttention.ts`, `src/pages/HistoryPage.tsx`, `tests/sql/35_home_fix_pack_d.sql`, `tests/unit/historyFilter.test.ts` |
| **D6 (LOW-MED)** | Relabelled OM receivable tile to `"လက်ရှိ စုစုပေါင်း ရရန်ကျန်ငွေ →"` (`"Current total receivable →"`) so it clearly reads as a live all-time factory figure inside the daily card. | `src/pages/HomePage.tsx`, `src/lib/i18nDict.ts` |
| **D7 (LOW)** | Replaced reused single-word `"ငွေ"`/`"ဗူး"` Dashboard band headings with dedicated keys `"ငွေစာရင်း"` (`"Finance"`) and `"ဗူးစာရင်း"` (`"Bottles"`), eliminating `"Cash"`/`"pcs"` in English mode. | `src/pages/HomePage.tsx`, `src/lib/i18nDict.ts`, `tests/unit/homeAttention.test.ts` |
| **D8 (LOW)** | Checked `.error` on all 5 direct Supabase queries/RPCs in `AgentHome.load()` (`ag`, `out`, `ct`, `di`, `detailStats`), added `hasLoaded` + honest error/retry card on initial failure instead of fake `0 ကျပ်`/`0 ဗူး`, and fixed `'ကျန်ကြွေ'` → `'ကျန်ကြွေး'` typo at `HomePage.tsx:1007`. | `src/pages/HomePage.tsx`, `tests/unit/homeAttention.test.ts` |

---

## 3. Measured RPC Timings (PG 17.12 + `pg_cron` 1.6 VM)

Measured via `psql \timing on` as authenticated owner inside rolled-back transactions on the throwaway PG 17.12 container:

| RPC | Fixture DB (3 agents) | Multi-Year Synthetic Benchmark (28 agents, 12,500+ entries, 2,500+ payments, 250+ damage charges) |
|---|---|---|
| `public.home_attention_counts()` (0062 FIFO) | **12.001 ms** (cold) | **10.750 ms** |
| `public.bottle_stock_summary()` (0060, untouched) | **4.000 ms** | **5.669 ms** |
| `public.agent_bottle_monitor()` (0057, untouched; now mount-only) | **32.003 ms** | **262.826 ms** |

---

## 4. Static & Hygiene Checks

```text
0062_APPLY_ALL_BYTE_IDENTICAL: 9131 bytes
I18N_DUPLICATES: 0
ZERO_BOTTLE_BHU_IN_SRC
ZERO_FORBIDDEN_TERMS
SUITES_29_33_UNTOUCHED
 tests/sql/34_home_pack_c.sql | 17 +++++++++--------
 1 file changed, 9 insertions(+), 8 deletions(-)
```

---

## 5. Gate Outputs (Verbatim)

### 5.1 Gate 1 — SQL Rules Suite (`tests/run-sql-tests.sh`, PG 17.12 + `pg_cron` 1.6, 35/35 ALL PASS)

```text
SQL target: in-place throwaway 127.0.0.1:55436/postgres (database is not dropped)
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
SUITE RESULT: ALL PASS
```

### 5.2 Gate 2 — Unit Tests (`npm test`, 19 files / 223 tests ALL PASS)

```text
 RUN  v5.1.0 /home/antigravity/Khinelintun91/water-factory-management-system

 ✓ tests/unit/agentMonitor.test.ts (9 tests) 63ms
 ✓ tests/unit/homeAttention.test.ts (15 tests) 36ms
 ✓ tests/unit/entrySafety.test.ts (14 tests) 68ms
 ✓ tests/unit/friendlyError.test.ts (20 tests) 40ms
 ✓ tests/unit/homeDashboard.test.ts (12 tests) 31ms
 ✓ tests/unit/entryMode.test.ts (20 tests) 20ms
 ✓ tests/unit/offlineQueue.test.ts (8 tests) 16ms
 ✓ tests/unit/cashAllocation.test.ts (21 tests) 0ms
 ✓ tests/unit/authRoles.test.ts (11 tests) 25ms
 ✓ tests/unit/pack2Guards.test.ts (14 tests) 4ms
 ✓ tests/unit/backupOverdue.test.ts (6 tests) 13ms
 ✓ tests/unit/profileFetch.test.ts (13 tests) 4ms
 ✓ tests/unit/handoverCount.test.ts (28 tests) 23ms
 ✓ tests/unit/closeoutGuard.test.ts (7 tests) 9ms
 ✓ tests/unit/moneyInput.test.ts (3 tests) 12ms
 ✓ tests/unit/themeToggle.test.ts (4 tests) 7ms
 ✓ tests/unit/cardFace.test.ts (4 tests) 7ms
 ✓ tests/unit/bottleCount.test.ts (12 tests) 23ms
 ✓ tests/unit/historyFilter.test.ts (2 tests) 7ms

 Test Files  19 passed (19)
      Tests  223 passed (223)
   Start at  04:18:41
   Duration  6.07s (transform 41%, import 32%, tests 22%, worker 4%)
```

### 5.3 Gate 3 — Production Build (`npm run build`, PASS)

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
✓ 528 modules transformed.
rendering chunks...
computing gzip size...
dist/index.html                                0.89 kB │ gzip:   0.46 kB
dist/assets/index-Bj9bpvUY.css                69.12 kB │ gzip:  11.25 kB
dist/assets/MonthlyTrendChart-Do_mk3Mv.js    410.94 kB │ gzip: 118.46 kB
dist/assets/xlsx-DYas4hFQ.js                 429.18 kB │ gzip: 142.94 kB
dist/assets/index-DX1zHoaD.js              1,067.42 kB │ gzip: 269.23 kB
✓ built in 14.20s
```

---

## 6. Security & Out-of-Scope Checklist

- [x] **New table?** None.
- [x] **New/updated query path?** `public.home_attention_counts()` remains strictly gated by `public.is_owner_manager()` (`42501` for staff/agent/NULL); `REVOKE ALL FROM public, anon`, `GRANT EXECUTE TO authenticated`. Staff still cannot read `agent_contacts`; Agent still sees only their own rows.
- [x] **Edit/delete path?** Untouched; same-day trigger and month-lock trigger still apply to ALL roles.
- [x] **`audit_log`?** Read-only range-indexed query only; `audit_log` remains strictly insert-only for everyone.
- [x] **Polling hygiene?** Zero new interval polling added. `agent_bottle_monitor()` moved to mount-only (never on `visibilitychange`/focus); `Dashboard` uses ONE `visibilitychange` resume listener only (removed duplicate `window.focus`).
- [x] **Out of scope preserved:** `agent_bottle_monitor()`, `bottle_stock_summary()`, `agent_outstanding()`, `NotificationBell`, suites `29`–`33`, and live Supabase are 100% untouched.
