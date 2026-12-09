# Fix Pack H — Handover Page Build Report (Migration `0066`)

- **Date:** 2026-12-09
- **Branch:** `feat/handover-fix-pack-h`
- **Base:** `main` @ `5ffd0fc` (`5ffd0fc980dd1d8da4fc559a182714b0815a704d`, migrations `0001`–`0065`)
- **Source review:** `docs/reports/handover-review-2026-12-09.md` (branch `docs/handover-review-2026-12-09` @ `170f789`, findings `H1–H17`, 17/17 verified by Muse)
- **Live DB status:** **NOT APPLIED** (code + PR only; owner authorization required before any live apply or merge)

## Owner Policies & Amendments Implemented
1. **H3 (Digital Payments):** Non-cash `agent_payments` (`KBZPay`/`WavePay`/`Bank`) go directly to the factory bank account and are excluded from physical-cash `expected` on all 4 surfaces (`HandoverPage`, `HomePage` `empRows` badge math, `home_attention_counts()`, `send_daily_digest()`). Each employee's digital total displays separately as informational, and a daily bank-reconciliation digital total renders on `HandoverPage` and inside `send_daily_digest()`.
2. **H4 ("Middle+" Self-Handover):** Self-handover `INSERT` stays allowed, firing an immediate `priority = 'high'` DB notification (`handover_self`) to the primary owner and other OMs (excluding actor) with expected/received/diff; self-edit/self-delete raises `self_handover_locked` in DB (another OM may same-day edit); `cash_handovers` `DELETE` RLS is restricted to primary owner only; self-handovers are counted in `home_attention_counts().today_events`, flagged in `send_daily_digest()`, and badged `ကိုယ်တိုင် အပ်/လက်ခံ` on `HandoverPage`.
3. **H-B Option 1 Amendment (confirmed 2026-12-09):** `z_handovers_immutable_columns` remains `('created_at','handover_date','employee_id')` (preserving suite 32 OA-2 cross-OM upsert unchanged), paired with `BEFORE INSERT OR UPDATE` trigger `b_handovers_force_received_by` forcing `NEW.received_by := auth.uid()` on all direct and RPC writes — except `record_handover()`'s narrow H-E primary-owner expected re-sync path, which preserves `OLD.received_by`.

---

## Per-Item Implementation Matrix (`H-A`–`H-O`)

| Item | Review Ref | Status | Implementation (`file:line`) |
|---|---|---|---|
| **H-A** | H2 | DONE | `supabase/migrations/0066_handover_fix_pack_h.sql:314-461` (`public.record_handover(uuid,date,bigint,text,text)`, SECURITY DEFINER, OM gate, no `p_expected` param, server-computed cash-only `expected`, role check on insert, `received >= 0`, `note >= 2` on diff, `change_reason >= 2` on update); `src/pages/HandoverPage.tsx:317-323`; `src/lib/friendlyError.ts:40-49` |
| **H-B** | H2 (Opt 1) | DONE | `supabase/migrations/0066_handover_fix_pack_h.sql:40-57, 111-141` (`change_reason text`, `cash_handovers_expected_nonneg`, `cash_handovers_received_nonneg`, `b_handovers_force_received_by` forcing `NEW.received_by := auth.uid()` with H-E guard-context exception; `z_handovers_immutable_columns` unchanged) |
| **H-C** | H3-DB | DONE | `supabase/migrations/0066_handover_fix_pack_h.sql:470-665` (`home_attention_counts()` payments branch cash-only), `:676-900` (`send_daily_digest()` cash-only handover expected, daily digital total line, self-handover flag line, `cash_handovers` included in edit/delete audit counts, EXECUTE stays revoked from `authenticated`) |
| **H-D** | H4, H6 | DONE | `supabase/migrations/0066_handover_fix_pack_h.sql:62-65` (owner-only `handover_delete` RLS), `:74-108` (`a_handovers_self_lock` raising `self_handover_locked`), `:184-311` (`handovers_notify` high-priority self/shortage/overage/edit/delete alerts), `:547-578` (`today_events` includes `cash_handovers` updates/deletes + today's self-handovers) |
| **H-E** | H9 | DONE | `supabase/migrations/0066_handover_fix_pack_h.sql:147-179` (`guard_handover_same_day` allowing ONLY primary-owner expected re-sync via `wf.handover_resync_write`), `:404-424` (`record_handover` past-date primary-owner expected re-sync preserving `OLD.received_by` and firing notification) |
| **H-F** | H8 | DONE | `supabase/migrations/0066_handover_fix_pack_h.sql:527-538, 829-834` (saved handover rows participate in mismatch detection regardless of current role in both `home_attention_counts()` and `send_daily_digest()`); `src/lib/handoverCount.ts:233-243` (`selectHandoverEmployees` never hides saved rows) |
| **H-G** | H1 | DONE | `src/lib/handoverCount.ts:47-93` (`evaluateHandoverRow` sets `revealed = isSaved` only; `summarizeHandoverTotals` aggregates saved rows only); `src/pages/HandoverPage.tsx:394-404, 537-542, 616-646` |
| **H-H** | H5 | DONE | `src/pages/HandoverPage.tsx:273-333, 729-796` (inline save confirmation revealing expected/diff + delivery/collection split at confirm time; mandatory note when `diff !== 0`; mandatory `change_reason` on edit; busy lock) |
| **H-I** | H3-UI | DONE | `src/lib/handoverCount.ts:131-166` (`aggregateHandoverDayCash`); `src/pages/HandoverPage.tsx:194-200, 513-528, 648-652, 750-754` (page-level digital reconciliation card + per-employee informational line); `src/lib/homeDashboard.ts:70-235` (`cashExpected` physical-cash-only handover badge math + `digitalPayments`); `src/pages/HomePage.tsx:727-790` (muted digital sub-line) |
| **H-J** | H4-UI | DONE | `src/pages/HandoverPage.tsx:543-550, 577-581, 716-720` (`ကိုယ်တိုင် အပ်/လက်ခံ` badge on self rows; edit controls disabled with `ကိုယ်တိုင် ပြင်၍ မရပါ — အခြား OM တစ်ဦး ပြင်ပေးရန်` when current user is saver) |
| **H-K** | H7 | DONE | `src/pages/HandoverPage.tsx:365-391, 591-597, 819-880` (`လက်ခံသူ` receiver display name + `formatTime12hYangon()` saved/updated time; lazy expandable 14-day per-employee handover history) |
| **H-L** | H10, H12 | DONE | `src/pages/HandoverPage.tsx:72-80, 121-139, 141-258, 456-487, 723-727` (`normalizeDateInput` ignores empty date; `loadSeqRef` race guard; load error clears stale cards + retry banner; `visibilitychange` midnight rollover; `month_locks` & past-date & same-day read-only states) |
| **H-M** | H9-UI | DONE | `src/pages/HandoverPage.tsx:335-363, 551-553, 665-713` (primary-owner-only `ပြန်ညှိမည်` confirmation + `change_reason` calling H-E re-sync path; read-only drift banner for other roles) |
| **H-N** | H11 | DONE | `src/lib/handoverCount.ts:279-302` (`buildDailyHandoverCsvRows`); `src/lib/exports.ts:133-273` (`dailySummaryCsv` appends `ငွေလွှဲအပ်` section and subtracts entry-linked `source_entry_id` payments from entry `ကျန်ကြွေး`) |
| **H-O** | H13–H17 | DONE | `src/pages/HandoverPage.tsx:48-61` (`.order('id')` tie-breaker), `:150-165` (`profiles` `neq('role','agent')` + `fetchAll`), `:490-510` (responsive 2/4-col summary grid + `မအပ်ရသေး N ဦး` 4th card), `:602` (`<MoneyInput>`), `:215` (`sortHandoverEmployees`), `:572, 903` (`နားထားသည်`), `:891` (updated `otherReceivers` subtitle), `:641-643` (post-reveal delivery/collection split); `src/lib/i18nDict.ts:1766-1804` (`0` duplicates, `0` untranslated) |

---

## Files Changed

- **DB / Migrations:**
  - `supabase/migrations/0066_handover_fix_pack_h.sql` (new)
  - `supabase/apply_all.sql` (byte-identical `0066` block appended)
- **SQL Tests:**
  - `tests/sql/39_handover_pack_h.sql` (new)
- **UI & Libs:**
  - `src/lib/friendlyError.ts`
  - `src/lib/handoverCount.ts`
  - `src/lib/homeDashboard.ts`
  - `src/lib/exports.ts`
  - `src/lib/i18nDict.ts`
  - `src/pages/HandoverPage.tsx`
  - `src/pages/HomePage.tsx`
- **Unit Tests:**
  - `tests/unit/handoverCount.test.ts`
  - `tests/unit/homeDashboard.test.ts`
- **Docs:**
  - `docs/reports/handover-fix-pack-h-build-2026-12-09.md` (this report)

---

## Verification & Verbatim Gate Outputs

### 1. `apply_all.sql` Byte-Identity, i18n & Untouched Suites Check

```text
APPLY_ALL_0066_BYTE_IDENTICAL: PASS
MIG_BYTES: 36222 SLICE_BYTES: 36222
SHA256: 470dadbcdf20f6738df28af764cec68a0f088015b650421e73ed98cc7137c8dc
I18N_DUPLICATES: 0
UNTRANSLATED_COUNT: 0
SUITES_29_38_DIFF_LINES: 0
STRAY_CONTAINERS: 0
```

### 2. SQL Rules Suite Gate (`tests/run-sql-tests.sh` on PG 17.12 + `pg_cron` 1.6)

```text
=== SQL SUITE GATE (39 suites) ===
SQL target: in-place throwaway 127.0.0.1:54396/postgres (database is not dropped)
server_version=17.12 (Debian 17.12-1.pgdg12+1)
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
SUITE RESULT: ALL PASS
```

### 3. Unit Tests Gate (`npm test`)

```text
 RUN  v5.1.0 /home/antigravity/Khinelintun91/water-factory-management-system

  ✓ tests/unit/agentsPackG.test.ts (7 tests) 110ms
  ✓ tests/unit/homeAttention.test.ts (15 tests) 157ms
  ✓ tests/unit/paymentsPackF.test.ts (15 tests) 67ms
  ✓ tests/unit/entriesPackE.test.ts (12 tests) 87ms
  ✓ tests/unit/authRoles.test.ts (11 tests) 22ms
  ✓ tests/unit/entrySafety.test.ts (14 tests) 84ms
  ✓ tests/unit/friendlyError.test.ts (20 tests) 70ms
  ✓ tests/unit/agentMonitor.test.ts (9 tests) 60ms
  ✓ tests/unit/entryMode.test.ts (20 tests) 46ms
  ✓ tests/unit/closeoutGuard.test.ts (13 tests) 25ms
  ✓ tests/unit/handoverCount.test.ts (28 tests) 54ms
  ✓ tests/unit/cashAllocation.test.ts (21 tests) 15ms
  ✓ tests/unit/historyFilter.test.ts (2 tests) 18ms
  ✓ tests/unit/homeDashboard.test.ts (13 tests) 71ms
  ✓ tests/unit/pack2Guards.test.ts (14 tests) 26ms
  ✓ tests/unit/offlineQueue.test.ts (8 tests) 29ms
  ✓ tests/unit/backupOverdue.test.ts (6 tests) 25ms
  ✓ tests/unit/themeToggle.test.ts (4 tests) 7ms
  ✓ tests/unit/bottleCount.test.ts (12 tests) 29ms
  ✓ tests/unit/profileFetch.test.ts (13 tests) 24ms
  ✓ tests/unit/moneyInput.test.ts (3 tests) 15ms
  ✓ tests/unit/cardFace.test.ts (4 tests) 11ms

 Test Files  22 passed (22)
      Tests  264 passed (264)
   Start at  06:22:09
   Duration  11.38s (transform 35%, import 34%, tests 25%, worker 6%)
```

### 4. Production Build Gate (`npm run build`)

```text
npm notice run node scripts/gen-icons.mjs && tsc --noEmit && vite build
icon: public/icons/icon-192.png 1782 bytes
icon: public/icons/icon-512.png 5504 bytes
icon: public/icons/maskable-512.png 3724 bytes
icon: public/apple-touch-icon.png 1182 bytes
icon: public/favicon.png 606 bytes
vite v7.3.7 building client environment for production...
transforming...
✓ 532 modules transformed.
rendering chunks...
computing gzip size...
dist/index.html                                0.89 kB │ gzip:   0.45 kB
dist/assets/index-BSjEd2go.css                71.72 kB │ gzip:  11.57 kB
dist/assets/MonthlyTrendChart-CHWX-Lvr.js    410.94 kB │ gzip: 118.46 kB
dist/assets/xlsx-DYas4hFQ.js                 429.18 kB │ gzip: 142.94 kB
dist/assets/index-BGsz_MgM.js              1,187.27 kB │ gzip: 295.84 kB
✓ built in 11.07s
```

---

## Synthetic VM Timings (25 agents, 13,000 entries, 10,000 payments [5% `kbzpay`], 650 damage)

Measured on the same throwaway PG 17.12 container after `ANALYZE`:

| RPC | VM Time | Notes |
|---|---:|---|
| `public.home_attention_counts()` | **18.932 ms** | Cash-only payment filter + saved-row parity + `cash_handovers` `today_events` |
| `public.record_handover(...)` | **8.285 ms** | Server-side cash-only `expected` (`322,000`, excluding 5% `kbzpay`), insert + triggers + notification |

---

## Live-Only Verification Items for Muse (`❓`)

- ❓ Live execution timing of `public.record_handover()` and redefined `public.home_attention_counts()` after owner-approved live apply of `0066`.
- ❓ Live push delivery check of `handover_self` and `handover_diff` high-priority notifications to the primary owner's phone.
- ❓ Live `send_daily_digest()` body check on a day containing both cash and `KBZPay`/`WavePay`/`Bank` payments.
- ❓ 360px physical phone verification of the new 2-column summary grid (4 cards), true blind count (no leak while typing), confirmation panel, and expandable 14-day per-employee history.
