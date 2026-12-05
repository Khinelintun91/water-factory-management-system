# Home Pack C — Build Report (2026-12-05)

- **Branch:** `feat/home-pack-c`
- **Base:** `main` @ `9f2ecd2` (migrations `0001`–`0060`, after Pack A `0060` + Pack B PR #48)
- **Migration added:** `supabase/migrations/0061_home_pack_c.sql` (appended byte-identically to `supabase/apply_all.sql`, `8,112` bytes)
- **Live Supabase touched:** **NO** (code only; live apply requires explicit owner approval)
- **PR merged:** **NO** (owner alone authorizes merge)

---

## 1. Deliverables Summary

### 1.1 Migration `0061_home_pack_c.sql` (`public.home_attention_counts()`)
- Read-only `SECURITY DEFINER` RPC (`stable`, `set search_path = public`), `REVOKE ALL FROM public, anon`, `GRANT EXECUTE TO authenticated`.
- Gate: `if not public.is_owner_manager() then raise exception ... using errcode = '42501';`
- Returns ONE row:
  - `unhanded_count integer` — staff/manager/co_owner (NEVER primary `owner`) with today's (`Asia/Yangon`) expected cash `> 0` and no `cash_handovers` row OR `received <> expected`, using `coalesce(received_by, created_by)` across `daily_entries.amount_collected` + `agent_payments.amount` (mirrors `HandoverPage` and `0058` `send_daily_digest()`).
  - `open_disputes integer` — `count(*) from public.disputes where status = 'open'`.
  - `today_events integer` — today (`Asia/Yangon`) count of `audit_log` `update`/`delete` on `daily_entries`, `agent_payments`, `expenses` + `audit_log` `delete` on `month_locks` + `write_offs` created today.
  - `total_receivable bigint` — factory-wide receivable across `public.agents`, computed in a single set-based pass over `daily_entries`, `agent_payments`, `write_offs`, and `agent_damage_charges` (exact mathematical equivalent of `SUM(agent_outstanding(a.id))` and `0058` `send_daily_digest()`).
  - `overdue60_amount bigint` — sum of `outstanding` for agents with `outstanding > 0` and `min(entry_date) filter (where delivered_qty::bigint * unit_price > amount_collected) < v_today - 60` (`send_daily_digest()` in `0058` does not compute a >60-day split, so the exact fallback definition is used).
- **Never calls** `data_quality_scan()` or `agent_bottle_monitor()`.
- **Untouched:** `agent_outstanding()`, `bottle_stock_summary()`, `agent_bottle_monitor()`, `audit_log` (remains strictly insert-only), and SQL suites `29`–`33`.

### 1.2 Expected Query Plan of `home_attention_counts()`
1. **`unhanded_count`:**
   - `daily_entries` filtered by `entry_date = v_today` → Index Scan on `daily_entries_date_created_idx (entry_date desc, created_at desc)` (added in `0060`).
   - `agent_payments` filtered by `payment_date = v_today` → Index Scan on `agent_payments_date_created_idx (payment_date desc, created_at desc)` (added in `0060`).
   - `cash_handovers` filtered by `handover_date = v_today` → Index Scan on `handover_date_idx (handover_date desc)` / `unique (handover_date, employee_id)`.
   - Small `FULL OUTER JOIN` (at most a handful of staff rows per day) joined by PK to `public.profiles`.
2. **`open_disputes`:**
   - `public.disputes where status = 'open'` → Index-Only Scan on partial unique index `disputes_one_open_per_record (... ) where status = 'open'` (or tiny Seq Scan when table is small).
3. **`today_events`:**
   - `public.audit_log` bounded with explicit Yangon half-open `timestamptz` range `created_at >= v_day_start AND created_at < v_day_end` → Index Scan on `audit_log_created_idx (created_at desc)` (avoids full `audit_log` scan).
   - `public.write_offs` filtered by `[v_day_start, v_day_end)` → tiny scan (write-offs are rare).
4. **`total_receivable` + `overdue60_amount`:**
   - Four independent single-pass `GROUP BY agent_id` HashAggregates over `daily_entries`, `agent_payments`, `write_offs`, and `agent_damage_charges`, left-joined once onto `public.agents`. Zero per-agent scalar subqueries / zero `agent_outstanding()` row-by-row calls.
   - Runs **ONLY on Home mount + `visibilitychange` (visible)** for OM viewers — NEVER inside the 30s dashboard interval.

### 1.3 Frontend & Terminology Rider Changes
- **[`src/lib/homeAttention.ts`](../../src/lib/homeAttention.ts):** Pure helpers (`parseHomeAttentionCounts`, `deriveBottleStockPill`, `buildAttentionChips`, `homeSubtitleForDate`).
- **[`src/components/HomeAttentionStrip.tsx`](../../src/components/HomeAttentionStrip.tsx):** OM-only attention strip above `BottleStockSummaryCard`; renders 1-tap chips for non-zero items (`unhanded`, `disputes`, `stock`, `monitor`, `events`, primary-owner `backup` smooth-scroll to `#backup-card`), collapses to calm line `"ဒီနေ့ အရာအားလုံး ပုံမှန်ပါ"` when clean, and renders error + retry if `home_attention_counts()` fails.
- **[`src/lib/homeDashboard.ts`](../../src/lib/homeDashboard.ts):** Extended `DayPaymentInput` with `method?: string | null` and `DayTotals` / `summarizeDayTotals()` with `paymentCash` (`cash`/null) and `paymentDigital` (non-cash `KBZPay`/`WavePay`/`bank`).
- **[`src/pages/HomePage.tsx`](../../src/pages/HomePage.tsx):**
  - Lifted OM fetches (`home_attention_counts`, `bottle_stock_summary`, `agent_bottle_monitor`) and primary-owner `getLastBackupAt()` into `HomePage()` so there are zero duplicate fetches. All three OM RPCs run on mount + `visibilitychange` (visible) ONLY — NEVER inside `setInterval`.
  - Rendered `HomeAttentionStrip` above `BottleStockSummaryCard`; replaced the bare 10px amber dot in `BottleStockSummaryCard` with the shared labelled pill (`deriveBottleStockPill`: red for open discrepancy, amber for uninitialized or stale >3 days).
  - Added `id="backup-card"` wrapper around `BackupCard` for smooth scroll from the backup chip.
  - Regrouped Dashboard `StatCard`s into two labelled bands: **`ငွေ`** (6 OM tiles in `grid-cols-2 md:grid-cols-3` / 4 Staff tiles in `grid-cols-2 md:grid-cols-4`, symmetrical on phone and desktop, zero OM-only tiles/links for Staff) and **`ဗူး`** (2 tiles in `grid-cols-2`).
  - Made key tiles tappable (`>=44px`, `→`): `ကြွေးကောက်ငွေ →` (`/payments`), `အသုံးစရိတ် →` (`/expenses`, OM), `စုစုပေါင်း ရရန်ကျန်ငွေ →` (`/collections`, OM, with `ရက် ၆၀ ကျော်` sub-line), `ပို့ဗူး →` (`/entries`, with `ပို့ဆောင်မှု N ခု` sub-line).
  - Added `method` to `agent_payments` day query and `ငွေသား X · ဒစ်ဂျစ်တယ် Y` sub-line under `ကြွေးကောက်ငွေ`.
  - Synced Dashboard `date` up to `HomePage` so `PageHeader` subtitle updates when viewing non-today dates (`YYYY-MM-DD — ကျသင့်ငွေ၊ လက်ခံငွေနှင့် လုပ်ရန်အလုပ်များ`).
- **Terminology rider (`ဘူး` → `ဗူး` in bottle contexts):** Updated all 39 remaining bottle-context `ဘူး` literals across `src/lib/exports.ts`, `src/pages/AgentDetailPage.tsx`, `src/pages/AgentsPage.tsx`, `src/pages/CloseoutPage.tsx`, `src/pages/EntriesPage.tsx`, and `src/pages/ReportsPage.tsx`.
  - Audit command: `rg -n "ဘူး" src/ --glob '!src/lib/i18nDict.ts'` → **0 matches**.
- **[`src/lib/i18nDict.ts`](../../src/lib/i18nDict.ts):** Added 27 new entries in the same commit covering every new Pack C UI string and every updated `ဗူး` string. Verified with `toEnglish()` across 40 rendered samples (`BAD_COUNT: 0`, `DUPLICATES: 0`).
- **Tests added/updated:**
  - `tests/sql/34_home_pack_c.sql` — proves grants, OM gate (`42501` for staff/agent/NULL; manager/owner allowed), `unhanded_count` (baseline 0, owner receipt never counted, staff `received_by` cash counted, matched handover clears, short handover re-counts), `open_disputes`, `today_events` (update + write-off + `unlock_month`), and `total_receivable == SUM(agent_outstanding())` + `overdue60_amount` before/after damage charge + write-off.
  - `tests/unit/homeAttention.test.ts` — 9 tests covering `parseHomeAttentionCounts`, `deriveBottleStockPill`, `buildAttentionChips`, and `homeSubtitleForDate`.
  - `tests/unit/homeDashboard.test.ts` — updated + added cash vs digital payment method split test.

---

## 2. Static & Hygiene Checks

```text
APPLY_ALL_BYTE_IDENTICAL: 8112 bytes
ZERO_BOTTLE_BHU_IN_SRC
ZERO_FORBIDDEN_TERMS
SUITES_29_33_UNTOUCHED
BAD_COUNT: 0 DUPLICATES: 0 []
```

---

## 3. Gate Evidence (Verbatim)

### 3.1 Gate 1 — SQL Rules Suite (`tests/run-sql-tests.sh`, PG 17.12 + `pg_cron` 1.6, 34/34 ALL PASS)

```text
SQL target: in-place throwaway 127.0.0.1:55435/postgres (database is not dropped)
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
SUITE RESULT: ALL PASS
```

### 3.2 Gate 2 — Unit Tests (`npm test`, 18 files / 212 tests ALL PASS)

```text
 RUN  v5.1.0 /home/antigravity/Khinelintun91/water-factory-management-system

 ✓ tests/unit/offlineQueue.test.ts (8 tests) 17ms
 ✓ tests/unit/authRoles.test.ts (11 tests) 14ms
 ✓ tests/unit/entryMode.test.ts (20 tests) 20ms
 ✓ tests/unit/friendlyError.test.ts (20 tests) 47ms
 ✓ tests/unit/entrySafety.test.ts (14 tests) 49ms
 ✓ tests/unit/bottleCount.test.ts (12 tests) 1ms
 ✓ tests/unit/cashAllocation.test.ts (21 tests) 15ms
 ✓ tests/unit/agentMonitor.test.ts (9 tests) 60ms
 ✓ tests/unit/homeAttention.test.ts (9 tests) 52ms
 ✓ tests/unit/backupOverdue.test.ts (6 tests) 12ms
 ✓ tests/unit/closeoutGuard.test.ts (7 tests) 9ms
 ✓ tests/unit/profileFetch.test.ts (13 tests) 12ms
 ✓ tests/unit/homeDashboard.test.ts (10 tests) 20ms
 ✓ tests/unit/cardFace.test.ts (4 tests) 7ms
 ✓ tests/unit/handoverCount.test.ts (27 tests) 11ms
 ✓ tests/unit/moneyInput.test.ts (3 tests) 8ms
 ✓ tests/unit/pack2Guards.test.ts (14 tests) 13ms
 ✓ tests/unit/themeToggle.test.ts (4 tests) 8ms

 Test Files  18 passed (18)
      Tests  212 passed (212)
   Start at  05:43:36
   Duration  5.33s (transform 36%, import 34%, tests 24%, worker 6%)
```

### 3.3 Gate 3 — Production Build (`npm run build`, PASS)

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
✓ 527 modules transformed.
rendering chunks...
computing gzip size...
dist/index.html                                0.89 kB │ gzip:   0.46 kB
dist/assets/index-CvE1kGtk.css                68.94 kB │ gzip:  11.24 kB
dist/assets/MonthlyTrendChart-Df_EgGlr.js    410.94 kB │ gzip: 118.46 kB
dist/assets/xlsx-DYas4hFQ.js                 429.18 kB │ gzip: 142.94 kB
dist/assets/index-P1vRhU-j.js              1,060.92 kB │ gzip: 267.46 kB
✓ built in 10.80s
```

---

## 4. Security Checklist

- [x] **New table?** None.
- [x] **New query path?** `public.home_attention_counts()` is strictly gated by `public.is_owner_manager()` (`42501` for staff, agent, and NULL); `REVOKE ALL FROM public, anon`, `GRANT EXECUTE TO authenticated`. Staff and Agent views never call `home_attention_counts()`, `bottle_stock_summary()`, `agent_bottle_monitor()`, or `getLastBackupAt()`, and Staff sees zero OM-only tiles/links. Staff still cannot read `agent_contacts`; Agent still sees only their own rows.
- [x] **Edit/delete path?** Untouched; same-day trigger and month-lock trigger still apply to all roles.
- [x] **`audit_log`?** Read-only count query only; `audit_log` remains strictly insert-only for everyone.
- [x] **Polling hygiene?** `home_attention_counts()`, `bottle_stock_summary()`, and `agent_bottle_monitor()` fire on mount + `visibilitychange` (visible) ONLY — NEVER inside `setInterval`.
- [x] **Untouched contracts?** `agent_bottle_monitor`, `bottle_stock_summary`, `agent_outstanding`, and SQL suites `29`–`33` are 100% untouched.
