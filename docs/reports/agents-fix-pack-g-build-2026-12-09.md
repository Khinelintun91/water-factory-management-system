# Fix Pack G — Agents Pages Build Report (Migration `0065`)

- **Date:** 2026-12-09
- **Branch:** `feat/agents-fix-pack-g`
- **Base:** `main` @ `a15a030` (`a15a0304c8075bd7ba3964788e10840fca8e01aa`, migrations `0001`–`0064`)
- **Source review:** `docs/reports/agents-review-2026-12-09.md` (branch `docs/agents-review-2026-12-09` @ `38d4e95`, findings `A1–A17`, 17/17 verified by Muse)
- **Live DB status:** **NOT APPLIED** (code + PR only; owner authorization required before any live apply or merge)

## Owner Authorizations Applied During Build
1. **G15 `kind` value (`2026-12-09`):** Confirmed `kind = 'old_debt'` (the prompt's `'debt_collection'` was a typo; `agent_payments.kind` allows only `'regular' | 'old_debt'`).
2. **`tests/sql/15_agent_close_columns.sql` lines 129–139 ONLY (`2026-12-09`):** Because G5(b) locks business columns (`default_unit_price`, etc.) on closed/archived agents, lines 129–139 were updated under explicit owner authorization so write-back of the same `closed_at`/`closed_by` plus a non-business column (`notes`) succeeds without disturbing close columns, while a `default_unit_price` edit on the closed row raises `agent_closed`. Every other line of suite 15 and all of suites `29–37` are byte-untouched (`0` diff lines).

---

## Per-Item Implementation Matrix (`G1–G17`)

| Item | Review Ref | Status | Implementation (`file:line`) |
|---|---|---|---|
| **G1** | A1 | DONE | `supabase/migrations/0065_agents_fix_pack_g.sql:45-206` (`agent_settlements.credit_refund`, `finalize_closeout` adds `-outstanding` credit to `net_refund` and records `credit_refund` distinctly); `:209-394` (`home_attention_counts()` adds `where a.closed_at is null` in `per_agent`); `src/lib/types.ts` (`AgentSettlement.credit_refund`); `src/lib/closeoutGuard.ts:78-134`; `src/pages/AgentDetailPage.tsx:66-102` (`SettlementSummary`); `src/pages/CloseoutPage.tsx:450-476, 540-564, 816-862` |
| **G2** | A2, A17 | DONE | `supabase/migrations/0065_agents_fix_pack_g.sql:56-206` (`v_eff_held := greatest(v_held, 0)`, `p_returned <= v_eff_held`, `bad_returned: ပြန်အပ်ဗူး`); `src/lib/closeoutGuard.ts:86-88`; `src/pages/CloseoutPage.tsx:266-290, 513-536` |
| **G3** | A10a | DONE | `supabase/migrations/0065_agents_fix_pack_g.sql:124-160` (`p_current_price > 0` required only when `v_dep_btls > 0`; 0 deposit accepts price 0); `src/lib/closeoutGuard.ts:32-43, 91-106`; `src/pages/CloseoutPage.tsx:238-246, 421-432, 756-771` |
| **G4** | A5, A14 | DONE | `supabase/migrations/0065_agents_fix_pack_g.sql:550-677` (`public.create_agent_full(...)` SECURITY DEFINER, OM gate + primary-owner gate for link, single transaction, trimmed case-insensitive unique code, loose phone sanity 7–15 digits `[0-9+\- ]`, server-computed opening deposit, unlinked `role='agent'` check); `src/lib/friendlyError.ts`; `src/lib/agentsHelpers.ts:11-22` |
| **G5** | A6 | DONE | `supabase/migrations/0065_agents_fix_pack_g.sql:397-548` — CHECK non-negative constraints on `agents` (`NOT VALID`), extended `guard_agent_close_columns()` blocking business-field edits on closed/archived agents while keeping `hard_delete_agent` archiving intact, `deposits_before_write_trg` (blocks closed/archived + recomputes `amount := bottles * price_per_bottle`), `writeoffs_before_write_trg` (blocks closed/archived) |
| **G6** | A7 | DONE | `supabase/migrations/0065_agents_fix_pack_g.sql:679-716` (`public.agent_card_basics()` returns `TABLE(agent_id uuid, tier text)` only, `is_staff_plus()` gate, 20M gold / 10M white / black / closed→black, zero money columns; `collections_summary()` stays OM-only) |
| **G7** | A12 | DONE | `supabase/migrations/0065_agents_fix_pack_g.sql:718-862` (`entries_before_write()` allows bottle-only returns `delivered_qty = 0 and returned_qty > 0 and amount_collected = 0` for paused `active = false` agents; deliveries & money stay `agent_inactive`; closed/archived unchanged) |
| **G8** | A11 | DONE | `supabase/migrations/0065_agents_fix_pack_g.sql:864-924` (`agent_detail_stats(uuid)` adds `write_offs_total` and `damage_total`, preserving all existing keys and gate) |
| **G9** | A7, perf | DONE | `src/pages/AgentsPage.tsx:196-310` — deleted per-agent `agent_outstanding()` N+1 loop completely; OM reads `collections_summary()` + `agent_held_totals()`; staff never calls `collections_summary()`, calls `agent_card_basics()` + `agent_held_totals()` only, renders outstanding as `'—'` |
| **G10** | A5, A3, A14 | DONE | `src/pages/AgentsPage.tsx:355-425, 920-1035` — `create_agent_full()` with busy guard, pre-save confirmation panel (name, code, phone, opening deposit bottles × price = total, credit limit, unit price, linked login with `ချိတ်ဆက်ပြီးရင် ပြန်ပြင်၍ မရပါ` warning), login picker auto-fills blank name, form preserved on error |
| **G11** | A3-detail | DONE | `src/pages/AgentDetailPage.tsx:280-303, 523-544, 982-1065` — read-only linked login card when linked; primary-owner unlinked `role='agent'` picker + irreversibility confirmation when unlinked |
| **G12** | A4 | DONE | `src/pages/AgentsPage.tsx:51-139, 683-726` — `InlineNumber` rewritten with `<MoneyInput>`, explicit `✓ သိမ်း` / `✗ မသိမ်း` / Escape, zero silent blur-save, `'သိမ်းပြီးပါပြီ'` toast; `src/lib/agentsHelpers.ts:57-63` |
| **G13** | A8 | DONE | Confirmations + busy locks across: `AgentsPage.tsx:428-460, 589-630` (pause/resume confirm + `နားထား`/`ပြန်ဖွင့်`/`နားထားသည်` wording), `AgentDetailPage.tsx:546-718, 1296-1606, 1650-1680` (deposit, destructive write-off, damage add/delete, archive), `CloseoutPage.tsx:293-372, 570-715, 816-880` (Step-2 payment switched to `create_standalone_payment()` + method picker + `client_request_id` + confirm; Step-2 write-off destructive confirm; Step-4 confirm repeats `agent.name` + `agent.code`) |
| **G14** | A9 | DONE | Error honesty + retry banners + `'—'` fallbacks across `AgentsPage.tsx:196-310`, `AgentDetailPage.tsx:235-430, 745-830, 1068-1085` (deleted `.limit(50)` fallback stat calculation; stats come solely from `agent_detail_stats()`), and `CloseoutPage.tsx:177-270, 493-506` (`loadFailed` disables finalize fail-closed) |
| **G15** | A10b/c, A11 | DONE | `CloseoutPage.tsx:238-246` (prefill latches ONLY after 100% clean load); `AgentDetailPage.tsx:270-276, 355-372, 745-792, 1088-1190` (linked payment trip debt `ဒီခရီး ကျန်ကြွေး`, `ကြွေးပယ်ဖျက်` & `ပျက်စီးမှု စုစုပေါင်း` stat cards, dedicated `kind = 'old_debt'` latest-50 query) |
| **G16** | A13–A16 | DONE | `AgentDetailPage.tsx:194-233, 305-353, 452-521, 584-601, 868-978, 1192-1295, 1614-1643` (`fetchAll` for deposits/write-offs/charges, once-per-mount `damage_items`, post-create OM profile editing with old→new code confirmation, same-day deposit delete, `ပြောင်းလဲမှု မှတ်တမ်း` audit history, phone-stacked deposit grid, `<MoneyInput>`, 44px tap targets, `visibilitychange` date refresh); `AgentsPage.tsx:520-660` (signed strip balance, truncation, `inert`, `scrollIntoView`, 44px links + quick closeout link, numeric code sort, full-width credit limit); `CloseoutPage.tsx:157-175, 258-263` (`visibilitychange` date refresh, `<MoneyInput>`, confirm card `scrollIntoView`) |
| **G17** | A17 | DONE | Fixed all 5 `မှတ်တမ်` → `မှတ်တမ်း` typos on `AgentDetailPage.tsx`; added `formatTime12hYangon()` times across all record lists on `AgentDetailPage.tsx` and `CloseoutPage.tsx`; updated `src/lib/i18nDict.ts` in the same commit (`I18N_DUPLICATES: 0`, `UNTRANSLATED_COUNT: 0`) |

---

## Files Changed

- **DB / Migrations:**
  - `supabase/migrations/0065_agents_fix_pack_g.sql` (new)
  - `supabase/apply_all.sql` (byte-identical `0065` block appended)
- **SQL Tests:**
  - `tests/sql/38_agents_pack_g.sql` (new)
  - `tests/sql/15_agent_close_columns.sql` (owner-authorized lines 129–139 ONLY)
- **UI & Libs:**
  - `src/lib/types.ts`
  - `src/lib/friendlyError.ts`
  - `src/lib/closeoutGuard.ts`
  - `src/lib/agentsHelpers.ts` (new)
  - `src/lib/i18nDict.ts`
  - `src/pages/AgentsPage.tsx`
  - `src/pages/AgentDetailPage.tsx`
  - `src/pages/CloseoutPage.tsx`
- **Unit Tests:**
  - `tests/unit/closeoutGuard.test.ts`
  - `tests/unit/agentsPackG.test.ts` (new)
- **Docs:**
  - `docs/reports/agents-fix-pack-g-build-2026-12-09.md` (this report)

---

## Verification & Verbatim Gate Outputs

### 1. `apply_all.sql` Byte-Identity & Untouched Suites Check

```text
APPLY_ALL_0065_BYTE_IDENTICAL: PASS
MIG_BYTES: 36524 SLICE_BYTES: 36524
SHA256: d30960112e162424efd7f1bea71b20ccff7e0cf02fb4b22260975ab87f759d12
SUITES_29_37_DIFF_LINES: 0
I18N_DUPLICATES: 0
UNTRANSLATED_COUNT: 0
STRAY_CONTAINERS: 0
```

### 2. SQL Rules Suite Gate (`tests/run-sql-tests.sh` on PG 17.12 + `pg_cron` 1.6)

```text
=== SQL SUITE GATE ===
SQL target: in-place throwaway 127.0.0.1:54399/postgres (database is not dropped)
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
SUITE RESULT: ALL PASS
```

### 3. Unit Tests Gate (`npm test`)

```text
 RUN  v5.1.0 /home/antigravity/Khinelintun91/water-factory-management-system

  ✓ tests/unit/paymentsPackF.test.ts (15 tests) 82ms
  ✓ tests/unit/entriesPackE.test.ts (12 tests) 67ms
  ✓ tests/unit/entrySafety.test.ts (14 tests) 49ms
  ✓ tests/unit/friendlyError.test.ts (20 tests) 46ms
  ✓ tests/unit/profileFetch.test.ts (13 tests) 14ms
  ✓ tests/unit/homeDashboard.test.ts (12 tests) 30ms
  ✓ tests/unit/homeAttention.test.ts (15 tests) 84ms
  ✓ tests/unit/agentMonitor.test.ts (9 tests) 42ms
  ✓ tests/unit/offlineQueue.test.ts (8 tests) 24ms
  ✓ tests/unit/bottleCount.test.ts (12 tests) 14ms
  ✓ tests/unit/handoverCount.test.ts (28 tests) 38ms
  ✓ tests/unit/backupOverdue.test.ts (6 tests) 18ms
  ✓ tests/unit/entryMode.test.ts (20 tests) 41ms
  ✓ tests/unit/pack2Guards.test.ts (14 tests) 29ms
  ✓ tests/unit/cashAllocation.test.ts (21 tests) 38ms
  ✓ tests/unit/historyFilter.test.ts (2 tests) 31ms
  ✓ tests/unit/authRoles.test.ts (11 tests) 66ms
  ✓ tests/unit/closeoutGuard.test.ts (13 tests) 41ms
  ✓ tests/unit/agentsPackG.test.ts (7 tests) 123ms
  ✓ tests/unit/moneyInput.test.ts (3 tests) 8ms
  ✓ tests/unit/themeToggle.test.ts (4 tests) 16ms
  ✓ tests/unit/cardFace.test.ts (4 tests) 7ms

 Test Files  22 passed (22)
      Tests  263 passed (263)
   Start at  05:39:58
   Duration  10.07s (import 37%, tests 29%, transform 29%, worker 6%)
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
dist/assets/index-DuThb2fi.css                70.64 kB │ gzip:  11.47 kB
dist/assets/MonthlyTrendChart-CTAl05x6.js    410.94 kB │ gzip: 118.46 kB
dist/assets/xlsx-DYas4hFQ.js                 429.18 kB │ gzip: 142.94 kB
dist/assets/index-BwjaNF_x.js              1,166.78 kB │ gzip: 291.83 kB
✓ built in 11.32s
```

---

## Synthetic VM Timings (25 agents, 13,000 entries, 10,000 payments, 650 damage charges)

Measured on the same throwaway PG 17.12 container after `ANALYZE`:

| Query / Path | Rows | VM Time | Notes |
|---|---:|---:|---|
| Staff: `public.agent_card_basics()` | 25 | **8.587 ms** | Single set-based aggregation, zero money columns |
| Staff: `public.agent_held_totals()` | 25 | **7.659 ms** | Set-based (0063) |
| OM: `public.collections_summary(null, null)` | 25 | **11.013 ms** | Set-based (0064); replaces N+1 `agent_outstanding()` loop |
| OM: `public.agent_held_totals()` | 25 | **5.094 ms** | Set-based (0063) |
| Baseline (old N+1): `agent_outstanding(id)` × 25 | 25 | **16.507 ms** | SQL-only; previously also incurred **25 separate HTTP RPC calls** on live network |

---

## Live-Only Verification Items for Muse (`❓`)

- ❓ Live execution timing of `public.agent_card_basics()` and `AgentsPage` OM/staff load on live Supabase after migration `0065` is approved & applied.
- ❓ Existing live `agents` rows check against the 3 `NOT VALID` non-negative CHECK constraints (`default_unit_price >= 0`, `deposit_per_bottle >= 0`, `credit_limit >= 0`) — confirm 0 violating historical rows so `VALIDATE CONSTRAINT` is safe later if desired.
- ❓ Live `home_attention_counts().total_receivable` before/after `0065` on any live closed agents carrying negative balances.
- ❓ 360px physical phone verification of `AgentsPage` wallet stack signed strip + `AgentDetailPage` stacked deposit form + `CloseoutPage` confirm card `scrollIntoView`.
