# Home Fix Pack E (`0063` + Entries UI/Lib) — Build Report (2026-12-07)

- **Branch:** `feat/entries-fix-pack-e`
- **Base:** `main` @ `43fcbf2` (migrations `0001`–`0062`)
- **Migration added:** `supabase/migrations/0063_entries_fix_pack_e.sql` (appended byte-identically to `supabase/apply_all.sql`, `26,978` bytes)
- **New SQL suite:** `tests/sql/36_entries_fix_pack_e.sql` (suites `29`–`35` 100% byte-untouched)
- **New unit suite:** `tests/unit/entriesPackE.test.ts` (12 tests; all 19 existing unit suites untouched and green)
- **Live Supabase touched:** **NO** (code only; live apply requires explicit owner approval)
- **PR merged:** **NO** (owner alone authorizes merge)

---

## 1. Per-Item Implementation Evidence (`M1–M8`, `U1–U19` / `E1–E15, E17–E27`)

*(Note: `E16` was refuted by Muse because `user_roles` was dropped in `0058` — no action taken.)*

### Database / Migration `0063_entries_fix_pack_e.sql`

| Item | Defect | Implementation & Evidence |
|---|---|---|
| **M1** | **E18** | Rewrote `public.agent_held_totals()` as a single-pass set-based `GROUP BY agent_id` query over `daily_entries`, `agent_damage_charges` (`destroys_bottle`), `agent_settlements`, and `fleet_events` (`agent_loss_waived`), mirroring `0053` `agent_held(a.id)` and `0060` `bottle_stock_summary()`. Preserved the exact signature `returns table(agent_id uuid, held bigint)` and the existing `is_staff_plus()` gate from `0053:927` (required by suite 22 and `EntriesPage` staff callers). `supabase/migrations/0063_entries_fix_pack_e.sql:46-103`, `tests/sql/36_entries_fix_pack_e.sql:19-90`. |
| **M2** | **E10b** | Added `daily_entries.client_request_id uuid` + partial unique index `daily_entries_client_request_id_uidx` (`WHERE client_request_id IS NOT NULL`) + UPDATE immutability in `entries_before_write()`. Replaced 8-arg `create_entry_with_payment` with 9-arg signature adding `p_client_request_id uuid default null`: replaying the same UUID returns the existing entry's result JSONB without inserting again or doubling linked payments (with `42501` check preventing cross-user replay). `EntriesPage` generates one UUID per form draft (`draftRequestIdRef`) and attaches it online and offline. `0063:37-43, 152-155, 223-391`, `src/lib/offlineQueue.ts:78-89, 275-290`, `src/pages/EntriesPage.tsx:194, 626, 658, 709`, `tests/sql/36_entries_fix_pack_e.sql:92-141`. |
| **M3** | **E4** | Added `SECURITY DEFINER` RPC `public.entry_edit_context(p_entry_id uuid)` returning `(linked_payments_sum bigint, agent_balance bigint)`. Enforces `is_staff_plus()`, entry existence, Rule A (`is_owner_manager() or created_by = auth.uid()`), same-day Yangon (all roles), and unlocked month — raising `SQLSTATE 42501` otherwise. `startEdit()` now calls `entry_edit_context` and fails closed on error. `0063:395-451`, `src/pages/EntriesPage.tsx:817-835`, `tests/sql/36_entries_fix_pack_e.sql:143-233`. |
| **M4** | **E10a** | Added `SECURITY DEFINER` RPC `public.check_recent_duplicate_any(p_agent_id, p_entry_date, p_delivered, p_returned)` returning `(found boolean, created_at timestamptz, creator_display text)` across all staff within 15 minutes (returns no amounts, no entry id; gated by `is_staff_plus()` to preserve agent isolation per `SPEC.md`). Wired into `EntriesPage.checkRecentDuplicate`. `0063:455-499`, `src/pages/EntriesPage.tsx:434-465`, `src/lib/entrySafety.ts:424-439`, `tests/sql/36_entries_fix_pack_e.sql:235-296`. |
| **M5** | **E5** | Added atomic `SECURITY DEFINER` RPC `public.delete_daily_entry(p_entry_id uuid, p_reason text)` enforcing `is_staff_plus()`, Rule A, same-day Yangon (all roles), month lock (all roles), and trimmed reason ≥ 2 chars, stamping `change_reason` and deleting in one transaction. `EntriesPage.onDelete()` switched to this RPC (removed two-step client UPDATE+DELETE). `0063:503-569`, `src/pages/EntriesPage.tsx:940-978`, `tests/sql/36_entries_fix_pack_e.sql:298-383`. |
| **M6** | **E17** | `create_entry_with_payment` sets `set_config('app.visit_total_cash', p_total_cash::text, true)` around `daily_entries` INSERT and clears it immediately after. `entries_before_write()` computes `v_visit_cash := coalesce(nullif(current_setting('app.visit_total_cash', true), '')::bigint, new.amount_collected)` and `v_due := new.delivered_qty * new.unit_price - v_visit_cash` (so `projected = agent_outstanding - v_old_due + v_due`, accounting for full visit cash without double-subtracting `amount_collected`). Suite 36 pins limit `50,000`, outstanding `60,000`, due `30,000`: cash `50,000` succeeds (projected `40,000`), cash `0` and `20,000` and direct INSERT remain blocked (`credit_limit`). `0063:197-215, 294-337`, `tests/sql/36_entries_fix_pack_e.sql:385-445`. |
| **M7** | **E15** | Tightened `guard_entry_change_reason()` (`zzz_entries_change_reason`) on `DELETE` to require `char_length(btrim(coalesce(old.change_reason, ''))) >= 2`, while preserving the deliberate `0055` notes-only `UPDATE` exemption. `0063:573-607`, `tests/sql/36_entries_fix_pack_e.sql:447-481`. |
| **M8** | **E19** | Added `daily_entries_date_created_desc_idx` on `(entry_date desc, created_at desc, id desc)` while keeping `0060`'s `daily_entries_date_created_idx`. `0063:29-33`, `tests/sql/36_entries_fix_pack_e.sql:483-506`. |

### UI & Library (`U1–U19`)

| Item | Defect | Implementation & Evidence |
|---|---|---|
| **U1** | **E1** | `computeDeliveryAutoFill()` adjusts delivery auto-fill to `max(due + min(outstandingBefore, 0), 0)` when advance credit exists; `getZeroCashDebtWarningAmount()` fires the red zero-cash warning ONLY when `alloc.resultingBalance > 0` and displays `resultingBalance` (never `totalDue`); inline & confirmation show credit-applied line `ပိုပေးထားငွေ မှ X ခုနှိမ်သုံးပါမည်`. `src/lib/entrySafety.ts:241-268`, `src/pages/EntriesPage.tsx:562-583, 1909-1914, 2063-2101`. |
| **U2** | **E2** | Added `balanceState` (`idle`/`loading`/`ready`/`error`). While `agentBalance === null`, confirmation renders loading or error + `ပြန်စမ်းပါ` retry button, hides all allocation figures, and disables confirm. `src/pages/EntriesPage.tsx:197-199, 402-432, 2042-2060, 2112-2126`. |
| **U3** | **E3** | `loadEntries()` fetches linked `agent_payments` (`source_entry_id, amount, kind`) via grouped `.in()` query; `summarizeLinkedPayments()` computes per-entry total + split (`ဒီနေ့ X · ကြွေးဟောင်း Y · ပိုပေးထားငွေ Z`) rendered on both mobile cards and desktop table. `src/lib/entrySafety.ts:312-330`, `src/pages/EntriesPage.tsx:362-377, 1369-1382, 2295-2308, 2394-2405`. |
| **U4** | **E8** | `checkOverReturn()` runs non-blocking over-return check in BOTH `delivery` and `bottle_only` modes across create form, confirmation panel, and inline edit. `src/lib/entrySafety.ts:276-300`, `src/pages/EntriesPage.tsx:554-559, 1080-1087, 1241-1248, 1831-1839, 2034-2039`. |
| **U5** | **E9** | `resetDraftForm()` resets `receivedBy` to `profile?.id ?? ''` after every save/enqueue; `receiverDiffersFromSelf` highlights the receiver `<select>` and renders `⚠️ လက်ခံသူ: <name> (သင် မဟုတ်ပါ)` in both form and confirmation. `src/pages/EntriesPage.tsx:537-538, 622, 1744-1769, 1951-1956`. |
| **U6** | **E11** | `offlineQueue.ts` scopes active storage under `wfms-entry-queue-<uid>` and flushes only the signed-in user's queue; pre-Pack-E legacy global-key items surface via `peekLegacyItems()` as blocked items with warning label and manual adopt/dismiss buttons (never auto-flushed). `src/lib/offlineQueue.ts:69-192, 296-378`, `src/pages/EntriesPage.tsx:216-240, 470-514, 1503-1556`. |
| **U7** | **E12** | Active agents sorted numerically by `code` (`sortAgentsByCode`), formatted `code · name` (`formatAgentOptionLabel`), with a search input filtering by code/name (`filterAgentsByQuery`). Selected agent displays context chips for held bottles (`လက်ရှိ ကိုင်ထားသော ဗူး`), deposit remaining (`စပေါ် ကျန်ခွင့်`), and live balance. `src/lib/entrySafety.ts:385-419`, `src/pages/EntriesPage.tsx:254-266, 1650-1738`. |
| **U8** | **E13** | `transitionEntryMode()` clears `delivered`, `cash`, and `cashTouched` when entering `bottle_only` and clears nothing else when leaving; auto-fill never runs in `bottle_only`; cash field shows `· အလိုအလျောက်` hint while untouched. `src/lib/entryMode.ts:22-39`, `src/pages/EntriesPage.tsx:562-569, 1592-1627, 1858-1864`. |
| **U9** | **E14** | Inline edit panel runs `checkAbnormalCash`, `getZeroCashDebtWarningAmount`, and `checkOverReturn`, renders warning banners, and requires confirmation (`editConfirming`) when any warning fires; normal edits stay one-tap. `src/pages/EntriesPage.tsx:864-905, 1080-1102, 1241-1350`. |
| **U10** | **E6** | `loadEntries()` wrapped in `try/catch/finally` with `loadError` banner + `ပြန်စမ်းပါ` retry button (never stuck spinning) and monotonic `entriesSeqRef` stale-response guard. `src/pages/EntriesPage.tsx:168-171, 337-391, 2232-2241`. |
| **U11** | **E20** | Split into `loadReference()` (mount + explicit `ပြန်စစ်မည်` refresh) and `loadEntries()` (filter change + post-save/edit/delete with optimistic `heldByAgent` delta). `src/pages/EntriesPage.tsx:276-399, 771-786, 919-937, 962-978, 1397-1409`. |
| **U12** | **E19** | `daily_entries` fetches explicit `ENTRY_COLUMNS` (no `select('*')`) while keeping `fetchAll` paging; `agents` fetches explicit `AGENT_COLUMNS`. `src/pages/EntriesPage.tsx:77-82, 281, 343`. |
| **U13** | **E21** | Cash input (`လက်ခံရရှိငွေ (ကျပ်)`) moved onto its own full-width row beside `ငွေမရ (0)` (both `min-h-[48px]`, `flex-1 min-w-0`), while bottles remain paired. `src/pages/EntriesPage.tsx:1797-1895`. |
| **U14** | **E22/E27** | Added `ယနေ့` today-only toggle, agent filter `<select>`, 12-hour AM/PM `created_at` timestamps via `formatTime12hYangon()` on every card and table row, filtered list totals strip (count, delivered, returned, total cash incl. linked sums), non-editable row `ပိတ်ထား · <reason>` badge (`လ ပိတ်ထားသည်` / `မနေ့က မှတ်တမ်း` / `အခြားသူ၏ မှတ်တမ်း`), and removed the unusable next-month slot from `monthOptions()` while keeping back to `2020-01`. `src/pages/EntriesPage.tsx:98-115, 982-1010, 2147-2230, 2274-2412`. |
| **U15** | **E23** | Row `ပြင်ရန်`/`ဖျက်ရန်` buttons raised to `min-h-[44px]`; caret-preserving `<MoneyInput>` (`computeFormattedCaretPos`) used on all numeric inputs; confirmation panel scrolls smoothly into view on open (`confirmRef`). `src/lib/moneyInput.ts:55-86`, `src/components/MoneyInput.tsx:1-51`, `src/pages/EntriesPage.tsx:207-214, 1015-1035`. |
| **U16** | **E25** | Factory-viewpoint labels for staff/OM: form/confirmation `ကျသင့်ငွေ စုစုပေါင်း (ဒီနေ့ + ကြွေးဟောင်း)`, list per-trip `ဒီခရီး ကျသင့်ငွေ` / `ဒီခရီး ကျန်ကြွေး`; agent view keeps agent-side wording; advance terminology unified to `ပိုပေးထားငွေ` everywhere. `src/pages/EntriesPage.tsx:761-767, 1252-1270, 1378, 1915-1927, 2021-2085, 2302, 2338-2346`. |
| **U17** | **E26** | Updated `src/lib/i18nDict.ts`: `"ဗူး": "bottles"`, `"ယနေ့ ကျသင့်ငွေ": "Today's amount due"`, and added all Pack E Entries/safety/offlineQueue entries. Programmatic `toEnglish()` scan across `EntriesPage.tsx`, `entryMode.ts`, `entrySafety.ts`, `offlineQueue.ts` confirmed `0` leftover Burmese, `0` `"pcs"`, `0` `"My amount due today"`, and `0` duplicate keys. `src/lib/i18nDict.ts:202, 1159, 1607-1648`. |
| **U18** | **E7** | Confirmation renders `effectiveEntryDate = entryDate || todayStr`; live `todayStr` refreshes on `visibilitychange` and `focus` for Owner `<input type="date" max={todayStr}>`. `src/pages/EntriesPage.tsx:136-152, 591, 1637, 1962, 1995`. |
| **U19** | **E24** | Fixed `မှတ်တမ်` → `မှတ်တမ်း` in form heading and empty states (`မှတ်တမ်းအသစ်`, `ယနေ့ မှတ်တမ်းအသစ်`, `မှတ်တမ်း မရှိသေးပါ`, `ရွေးထားသော လတွင် မှတ်တမ်း မရှိပါ`). `src/pages/EntriesPage.tsx:1580, 2253-2257`. |

---

## 2. Synthetic VM Benchmark Timings (`agent_held_totals()`, PG 17.12)

*(Labelled **synthetic** — measured on throwaway PG 17.12 container inside a rolled-back transaction seeded with 28 benchmark agents + 3 fixture agents = 31 agents, 13,000 `daily_entries`, and 250 whole-bottle `agent_damage_charges`, after `ANALYZE`.)*

| Query | BEFORE (`0053` per-agent `agent_held(a.id)` loop) | AFTER (`0063` set-based CTEs) | Speedup |
|---|---:|---:|---:|
| `EXPLAIN ANALYZE SELECT * FROM public.agent_held_totals();` | `25.828 ms` | **`1.763 ms`** | **14.6× faster** |
| EntriesPage month query (`daily_entries_date_created_desc_idx`) | — | **`8.001 ms`** (`Bitmap Index Scan on daily_entries_date_created_desc_idx`) | Index-backed |

*(Live production `agent_held_totals()` timing before 0063 was measured by Muse at `481.9 ms`; post-apply live timing will be confirmed by Muse after owner authorizes live apply.)*

---

## 3. Static & Hygiene Checks (Verbatim)

```text
0063_APPLY_ALL_BYTE_IDENTICAL: true (26978 bytes)
SUITES_29_35_UNTOUCHED: true
I18N_DUPLICATES: 0
ENTRIES_I18N_ISSUES: 0
ZERO_BHU_IN_ENTRIES_SRC: true
```

---

## 4. Gate Outputs (Verbatim)

### 4.1 Gate 1 — SQL Rules Suite (`tests/run-sql-tests.sh`, PG 17.12 + `pg_cron` 1.6, 36/36 ALL PASS)

```text
SQL target: in-place throwaway 127.0.0.1:55438/postgres (database is not dropped)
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
SUITE RESULT: ALL PASS
```

### 4.2 Gate 2 — Unit Tests (`npm test`, 20/20 files, 235/235 tests PASS)

```text
 RUN  v5.1.0 /home/antigravity/Khinelintun91/water-factory-management-system

 ✓ tests/unit/entriesPackE.test.ts (12 tests) 78ms
 ✓ tests/unit/entrySafety.test.ts (14 tests) 46ms
 ✓ tests/unit/homeAttention.test.ts (15 tests) 51ms
 ✓ tests/unit/friendlyError.test.ts (20 tests) 47ms
 ✓ tests/unit/handoverCount.test.ts (28 tests) 21ms
 ✓ tests/unit/agentMonitor.test.ts (9 tests) 36ms
 ✓ tests/unit/offlineQueue.test.ts (8 tests) 12ms
 ✓ tests/unit/entryMode.test.ts (20 tests) 20ms
 ✓ tests/unit/cardFace.test.ts (4 tests) 4ms
 ✓ tests/unit/homeDashboard.test.ts (12 tests) 32ms
 ✓ tests/unit/profileFetch.test.ts (13 tests) 0ms
 ✓ tests/unit/cashAllocation.test.ts (21 tests) 16ms
 ✓ tests/unit/closeoutGuard.test.ts (7 tests) 0ms
 ✓ tests/unit/authRoles.test.ts (11 tests) 14ms
 ✓ tests/unit/pack2Guards.test.ts (14 tests) 13ms
 ✓ tests/unit/backupOverdue.test.ts (6 tests) 13ms
 ✓ tests/unit/historyFilter.test.ts (2 tests) 1ms
 ✓ tests/unit/themeToggle.test.ts (4 tests) 8ms
 ✓ tests/unit/bottleCount.test.ts (12 tests) 16ms
 ✓ tests/unit/moneyInput.test.ts (3 tests) 7ms

 Test Files  20 passed (20)
      Tests  235 passed (235)
   Start at  17:36:18
   Duration  5.18s
```

### 4.3 Gate 3 — Production Build (`npm run build`, PASS)

```text
icon: public/icons/icon-192.png 1782 bytes
icon: public/icons/icon-512.png 5504 bytes
icon: public/icons/maskable-512.png 3724 bytes
icon: public/apple-touch-icon.png 1182 bytes
icon: public/favicon.png 606 bytes
vite v7.3.7 building client environment for production...
transforming...
✓ 529 modules transformed.
rendering chunks...
computing gzip size...
dist/index.html                                0.89 kB │ gzip:   0.46 kB
dist/assets/index-D9PECSKW.css                69.69 kB │ gzip:  11.35 kB
dist/assets/MonthlyTrendChart-Ho43cQod.js    410.94 kB │ gzip: 118.46 kB
dist/assets/xlsx-DYas4hFQ.js                 429.18 kB │ gzip: 142.94 kB
dist/assets/index-Yd6Blfgk.js              1,090.99 kB │ gzip: 275.02 kB
✓ built in 11.97s
```

---

## 5. Security Checklist

- [x] No new tables added; `daily_entries.client_request_id` inherits existing RLS, audit triggers, and immutability guards.
- [x] New query/RPC paths (`entry_edit_context`, `check_recent_duplicate_any`, `delete_daily_entry`, `create_entry_with_payment`, `agent_held_totals`) are `SECURITY DEFINER` with `SET search_path = public`, `is_staff_plus()` / Rule A gates, and `EXECUTE` revoked from `public`/`anon` (granted to `authenticated` only). Agent role still cannot read other agents' rows, and staff still cannot read `agent_contacts`.
- [x] Same-day trigger and month-lock trigger still bind ALL roles including Owner (verified in `delete_daily_entry` and `entry_edit_context` in suite 36).
- [x] `audit_log` stays strictly insert-only; `delete_daily_entry` records the delete audit row with `change_reason`.
