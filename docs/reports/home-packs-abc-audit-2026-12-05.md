# Independent Audit — Merged Home Fix Packs A / B / C (2026-12-05)

- **Audit branch (docs-only):** `docs/home-packs-abc-audit-2026-12-05`
- **Audited base:** `main` @ `f34e0b9` (migrations `0001`–`0061`, covering Pack A PR #47 / `0060`, Pack B PR #48, Pack C PR #49 / `0061`)
- **Pre-programme baseline compared:** `main` @ `4715a8c` (migrations `0001`–`0059`)
- **Methodology:** Re-derived directly from code at `f34e0b9` and git history (`4715a8c..f34e0b9`). Prior build reports and Muse's merge reviews were treated as unreviewed claims. Anything requiring live database metrics, production data, or physical phone testing is marked `❓` for Muse.

---

## 1. Pack A Equivalence & Indexes (`0060_home_perf_pack_a.sql`, PR #47)

**Overall Verdict: CONFIRMED FIXED**

### 1.1 Set-Based `bottle_stock_summary()` (`0060:40-198`) vs Original (`0053:568-674`) & `agent_held()` (`0053:168-201`)

| Data Shape / Edge Case | `0053` + `agent_held()` | `0060` Set-Based Rewrite | Equivalent? |
|---|---|---|---|
| Agents with 0 rows in some/all source tables | `from public.agents a`, each scalar subquery wrapped in `coalesce(..., 0)` (`0053:175-196, 612`) | `from public.agents a left join ent/dmg/stl/waiv`, each term wrapped in `coalesce(..., 0)` (`0060:125-141`); empty `agents` → `coalesce(sum, 0) = 0`, `paused_holding = '[]'` (`:142-149`) | **Exact match** |
| `NULL agent_id` rows | `where *.agent_id = p_agent` excludes `NULL`; `since_count_*` explicitly filters `e.agent_id is not null` (`0053:632`) | All 4 CTEs filter `*.agent_id is not null` + join on PK `a.id` (`0060:99, 106, 114, 121`); `since_count_*` filters `e.agent_id is not null` (`:172`) | **Exact match** |
| Negative `held` (`returned > delivered`) | Included signed in `sum(agent_held(a.id))` (`0053:612`), excluded from `paused_holding` via `agent_held(a.id) > 0` (`:649`) | Included signed in `sum(pa.held)` (`0060:142`), excluded from `paused_holding` via `filter (where ... and pa.held > 0)` (`:147`) | **Exact match** |
| Damage charges with `destroys_bottle = false` | Filtered out by `and dc.destroys_bottle` (`0053:184`) | Filtered out by `and dc.destroys_bottle` (`0060:107`) | **Exact match** |
| Settlements on closed agents | Subtracted via `sum(s.returned_bottles + s.missing_bottles)` (`0053:187-189`); closed agents excluded from `paused_holding` via `closed_at is null` (`:648`) | Identical `stl` CTE (`0060:110-116`) and `pa.closed_at is null` filter (`:147`) | **Exact match** |
| `fleet_events` kinds other than `agent_loss_waived`/`opening` (`purchase`, `factory_loss`, `agent_damage_loss`, `closeout_missing`, `count_writeoff`, `count_surplus`) | `v_init` checks `exists (... where kind = 'opening')` (`0053:610`); `v_fleet` sums all `fe.qty` (`:611`); `agent_held` filters `kind = 'agent_loss_waived'` (`:195`) | Single scan `coalesce(bool_or(fe.kind = 'opening'), false)` + `coalesce(sum(fe.qty), 0)::integer` (`0060:83-86`); `waiv` CTE filters `kind = 'agent_loss_waived'` (`:122`). Empty table yields `false, 0` in both. | **Exact match** |
| `bottle_counts` ties on `counted_at` | `order by counted_at desc, id desc limit 1` for both `v_last` and `v_open` (`0053:616, 623`) | Identical `order by counted_at desc, id desc limit 1` (`0060:155, 162`), backed by `bottle_counts_counted_at_idx` (`0053:73-74`) | **Exact match** |
| Integer cast / overflow boundary | Per-agent `::integer` inside `agent_held`, then `sum(...)::integer` (`0053:197, 612`) | Per-agent `::integer as held`, then `sum(pa.held)::integer` (`0060:135, 142`) | **Exact match** |

### 1.2 Do the 3 New Indexes (`0060:27-34`) Actually Serve Their Target Queries?
- `daily_entries_date_created_idx (entry_date desc, created_at asc, id asc)` & `agent_payments_date_created_idx (payment_date desc, created_at asc, id asc)`:
  - **Exact prefix + sort-order match** for `HomePage.tsx:246-248` (`eq(dateCol, date).order('created_at', asc).order('id', asc)`) and `HandoverPage.tsx:63` (`eq(dateCol, date).order('created_at', asc)`): zero sort node required.
  - Also serves `0061` `home_attention_counts()`'s today-only `unhanded_count` lookups (`entry_date = v_today`, `payment_date = v_today`).
  - *Minor non-Home note:* `CollectionsPage.tsx:107-109` orders `(payment_date desc, created_at desc, id desc)` (both DESC), so mixed-direction `(payment_date desc, created_at asc)` serves date equality/range lookups there but still sorts within a date. Not a Pack A defect (Home was the explicit target).
- `daily_entries_created_idx (created_at desc)`:
  - Directly serves `bottle_stock_summary()`'s since-count flow query (`0060:171-173`, `where e.agent_id is not null and e.created_at > v_last.counted_at`).
- `❓` **Live check for Muse:** Verify via `EXPLAIN (ANALYZE, BUFFERS)` on the live DB that `bottle_stock_summary()` latency dropped from ~273 ms and that `daily_entries_date_created_idx` / `agent_payments_date_created_idx` are chosen by the planner at current live table sizes.

---

## 2. Pack B Correctness (`homeDashboard.ts`, `HomePage.tsx`, `MonthLockCard.tsx`, `backup.ts`, PR #48)

### 2(a) `homeDashboard.ts` Cash Attribution vs `HandoverPage` & `send_daily_digest()`
**Verdict: CONFIRMED FIXED**
- `src/lib/homeDashboard.ts:196-217`: `trips`, `bottleOnlyTrips`, `out`, `in`, and `debt` are attributed to `e.created_by ?? 'unknown'` (`:197-203`), while `cash` (`e.amount_collected > 0`) and `payments` (`p.amount`) are attributed to `coalesce(received_by, created_by)` (`:207, :214`).
- Matches `HandoverPage.tsx:133-142` (`e.received_by ?? e.created_by`, `p.received_by ?? p.created_by`, all payment methods included) and `send_daily_digest()` (`0058:166-177, 214-225`).
- Legacy rows where both `received_by` and `created_by` are `NULL` are bucketed under `'unknown'` (`'—'`) with handover forced `'none'` (`:229`), whereas `HandoverPage` and `send_daily_digest()` drop `holder is null` — intentional UI visibility without triggering false handover alerts.

### 2(b) Handover-Status Badge vs `HandoverPage` (incl. Owner Exclusion)
**Verdict: PARTIALLY FIXED — NEW DEFECT INTRODUCED (same-day-deactivated staff mismatch)**
- Evidence:
  - `HomePage.tsx:318` selects `profiles (id, username, display_name, role)` — **omits `active`**.
  - `homeDashboard.ts:146`: `if (totalCash > 0 && role !== 'owner') return { kind: 'pending', ... }` flags ANY non-`owner` with `totalCash > 0` and no handover row (including **deactivated** staff, or `role === null` if a profile row is missing).
  - `HandoverPage.tsx:106-109, 145-157, 394-429` filters handover cards to **`p.active && STAFF_ROLES.includes(p.role)`** (`['staff', 'manager', 'co_owner']`). Deactivated staff who collected cash earlier that day are pushed into the read-only `otherReceivers` section (`"အခြား လက်ခံသူများ (ငွေအပ်စာရင်း မပါ)"`) with **no input field and no Save button**.
- **Concrete failing scenario:** Staff `Mg Aung` collects 50,000 MMK at 9 AM (`received_by = mg_aung`), then the owner deactivates `Mg Aung` at 11 AM (`profiles.active = false`). On Home, `Mg Aung`'s row shows an amber `မအပ်ရသေး` badge linking to `/handover`. Tapping it lands on `/handover`, where `Mg Aung` has only a read-only `ပိတ်ထားသည်` line and **no way to record a handover** without temporarily reactivating the deactivated account.
- Primary `owner` exclusion (`role !== 'owner'`) and `co_owner`/`manager` inclusion match `HandoverPage` (`STAFF_ROLES`) and `0058` `send_daily_digest()`. Saved-row comparison (`Number(handover.received) - totalCash`, `homeDashboard.ts:141`) also matches `HandoverPage`'s live `exp` (`HandoverPage.tsx:307-312`, even when `savedRow.expected` has drifted after a later edit/entry).

### 2(c) Freshness Lifecycle (Midnight Rollover, Past Date, Background/Foreground)
**Verdict: PARTIALLY FIXED — NEW DEFECTS INTRODUCED**
- What works: `shouldPollDashboard()` (`homeDashboard.ts:245-251`) pauses the 30s interval when hidden or viewing a past date; `resolveDateOnResume()` (`:258-267`) advances to the new Yangon day across midnight only when `followingToday` is true and preserves a chosen past date.
- **Concrete failing scenarios found in `HomePage.tsx`:**
  1. **Double-firing `Dashboard.load()` on every tab/app resume (`HomePage.tsx:430-431`):** `syncOnResume` is registered on **both** `document.addEventListener('visibilitychange', syncOnResume)` **and** `window.addEventListener('focus', syncOnResume)` with no debounce or in-flight lock. Returning to the browser/PWA tab fires both events back-to-back within milliseconds, triggering **two simultaneous 5-query bursts (10 HTTP requests)** for OM every time the owner switches back to the app. Switching focus from another window while already visible also triggers a full reload on every click back into the window.
  2. **Stale `<input type="date" max={todayYangon()}>` after midnight while viewing a past date (`HomePage.tsx:473`):** Open Home at 23:55 on `2026-12-05`, select `2026-12-04` (`followingToday = false`), keep the tab open past midnight into `2026-12-06`. Because neither `syncOnResume` nor the interval triggers a React state update while on a past date, `Dashboard` never re-renders — so `max={todayYangon()}` on the date input remains stuck at `'2026-12-05'` and the owner cannot select `'2026-12-06'` until picking another date or reloading.
  3. **No in-flight race guard on rapid date switches (`HomePage.tsx:285-365`):** `load(d)` has no request counter or cancellation flag. Switching `2026-12-05` → `2026-12-01` → `2026-12-02` on a slow phone connection allows a late `2026-12-01` response to overwrite state while the date input displays `2026-12-02`.
  4. **Clearing the date picker (`e.target.value === ''`) fires invalid SQL (`HomePage.tsx:474-478`):** Clicking a browser's native date-input "Clear" button calls `setDate('')` and `load('')`, sending `entry_date=eq.` → Postgres `22P02` error banner (and flips `followingToday = false`).
  5. **Backup status not refreshed on `visibilitychange` (`HomePage.tsx:1393-1396`):** `loadLastBackup` runs on mount only, so an app kept open across the 7-day threshold (or after taking a backup on another device) keeps stale overdue state until full reload.

### 2(d) Staff View — Visibility & Privilege Check
**Verdict: CONFIRMED FIXED (no unauthorized leakage)**
- RLS (`0046_staff_own_visibility.sql:58-74`) scopes `daily_entries` and `agent_payments` for `role = 'staff'` strictly to `created_by = auth.uid() or received_by = auth.uid()`.
- In `HomePage.tsx`: `canSeeExpenses = isOM` (`:280`) skips `expenses`; `cash_handovers` is skipped (`:310-316`); `includeHandover: isOM` (`:449`) hides all handover badges and `/handover` links; `staff_directory()` (`:324`) only returns active staff/OM names (already callable by staff on `EntriesPage`/`PaymentsPage`).
- *Verified edge case:* If Staff A enters a delivery naming Staff B as `received_by`, Staff A can read that row under `0046` RLS (`created_by = Staff A`) and now sees Staff B's display name with **only** the cash from Staff A's own created/received rows — never Staff B's private rows or total day cash. No unauthorized figure is exposed.

### 2(e) Error Honesty — Any Remaining Silent-`0`/Silent-Empty Paths?
**Verdict: PARTIALLY FIXED — NEW SILENT-ERROR PATH IN PACK C + PRE-EXISTING PATH IN `AgentHome`**
- **Fixed in Pack B:** `Dashboard` initial load failure (`HomePage.tsx:464, 487-504`), `Dashboard` refresh failure (`:507-516`), `BackupCard` / `getLastBackupAt()` (`backup.ts:132-152`, `HomePage.tsx:100-112`), `BottleStockSummaryCard` (`HomePage.tsx:1203-1217, 1255-1269`), and `MonthLockCard` (`MonthLockCard.tsx:45-56, 235-242`).
- **NEW Defect (Pack C) — Silent monitor failure + contradictory green strip (`HomePage.tsx:1337-1345`, `HomeAttentionStrip.tsx:47-71`):**
  - `loadMonitor()` does `if (error) return` (`HomePage.tsx:1340`) with **zero error state**.
  - `HomeAttentionStrip` receives only `countsError`, **not** `bottleStockError`, `monitorError`, or `lastBackupStatus === 'error'`.
  - **Concrete failing scenario:** `home_attention_counts()` returns all zeros, while `agent_bottle_monitor()` fails (timeout/network error) OR `bottle_stock_summary()` fails. `HomeAttentionStrip` renders the green calm bar **`"ဒီနေ့ အရာအားလုံး ပုံမှန်ပါ"`** ("Everything looks normal today") — even when RED/URGENT-silence agents exist (unloaded) or directly above a red `BottleStockSummaryCard` error box!
- **Pre-existing (untouched by Pack B) — `AgentHome` (`HomePage.tsx:878-918, 1039-1060`):** `ag.error`, `out.error`, `ct.error`, `di.error`, and `detailStats.error` are never checked (`out.data` null → silently renders `0 ကျပ်` outstanding!), and when `fetchAll` throws, `AgentHome` still renders `0 ဗူး` / `0 ကျပ်` stat cards below `msg`.

---

## 3. Pack C Correctness (`0061_home_pack_c.sql`, `HomeAttentionStrip.tsx`, `HomePage.tsx`, PR #49)

### 3(a) `0061` `home_attention_counts().unhanded_count` vs `HandoverPage`
**Verdict: PARTIALLY FIXED — NEW DEFECT INTRODUCED (inactive staff divergence + minor label conflation)**
- **Defect 1 (Inactive staff — same root cause as 2b):** `0061:108` filters `pr.role in ('staff', 'manager', 'co_owner')` without `and pr.active`. Mirrors `0058` `send_daily_digest()` (`:260`), **NOT** `HandoverPage.tsx:107` (`p.active && STAFF_ROLES.includes(p.role)`). A same-day-deactivated employee with cash > 0 pins `unhanded_count >= 1` all day, and tapping the chip opens `/handover` where OM cannot submit a handover for them.
- **Minor UX gap (Partial/over handover label):** `0061:111` counts saved rows where `received <> expected` (short OR over) inside `unhanded_count`. Catching shortages/overages is desirable, but the chip text `ငွေ မအပ်ရသေး: N ယောက်` ("Cash unhanded: N people") says "not handed over" even when the employee handed over cash and came up short/over.
- **Verified correct:** Handover recorded by any OM user (`cash_handovers.received_by`) matches via `(handover_date, employee_id)` uniqueness (`0009:73`); `co_owner` is included; primary `owner` is excluded; same-day deletion after a saved handover (`exp_cash = 0, rec_cash > 0`) is caught via `FULL OUTER JOIN` (`0061:102`); a saved 0/0 row (`exp_cash = 0, rec_cash = 0`) is not counted.

### 3(b) `total_receivable` vs `send_daily_digest()` & `SUM(agent_outstanding())`
**Verdict: CONFIRMED FIXED (exact mathematical equivalence)**
- Term-by-term comparison of `0061:144-199`, `send_daily_digest()` (`0058:147-160`), and `SUM(agent_outstanding(a.id))` (`0042:198-203`):
  - All three compute `sum(delivered_qty::bigint * unit_price - amount_collected) - sum(agent_payments.amount) - sum(write_offs.amount) + sum(agent_damage_charges.total)` across all `public.agents`.
  - No agent state (write-offs, damage charges, settlements, advances/overpayments) causes `0061` to diverge from `send_daily_digest()` or `SUM(agent_outstanding())`.
- *Accounting nuance (shared by all three, not a Pack C regression):* Because `total_receivable` is a signed sum (not `greatest(outstanding, 0)`), an overpaid/advance agent (`outstanding = -50,000`) nets down another agent's positive debt (`+100,000` → `50,000`), and `finalize_closeout()` (`0058:1278`) allows closing with `agent_outstanding < 0` without zeroing the negative balance.

### 3(c) `overdue60_amount` — Is the >60-Day Definition Sound?
**Verdict: NEW DEFECT INTRODUCED (HIGH — broken aging heuristic)**
- Evidence: `0061_home_pack_c.sql:147-149, 192-195`:
  ```sql
  min(e.entry_date) filter (
    where e.delivered_qty::bigint * e.unit_price > e.amount_collected
  ) as min_unpaid_date
  ...
  sum(pa.outstanding) filter (
    where pa.outstanding > 0
      and pa.min_unpaid_date < (v_today - 60)
  )
  ```
- **Why this fails:** In this ledger, subsequent debt payments are inserted into `agent_payments` (and write-offs into `write_offs`) — they **NEVER** update historical `daily_entries.amount_collected`. Therefore `min_unpaid_date` is simply **the date of the agent's very first historical credit delivery ever**, permanently frozen in the past regardless of how many times they paid their balance to zero!
- **Concrete failing scenario 1 (Severe false positive — inflates `overdue60_amount` toward ~100% of `total_receivable`):**
  - Agent A took a 100,000 MMK credit delivery on `2025-01-05` (`amount_collected = 0`).
  - On `2025-01-06`, Agent A paid 100,000 MMK via `agent_payments` (`outstanding = 0` for nearly 2 years).
  - On `2026-12-05` (today), Agent A takes a normal 30,000 MMK credit delivery (`amount_collected = 0`, **0 days old**).
  - `min_unpaid_date = 2025-01-05 < (2026-12-05 - 60)` is **TRUE** and `outstanding = 30,000 > 0` → `0061` counts the brand-new 30,000 MMK delivery in `overdue60_amount` (`"ရက် ၆၀ ကျော်: 30,000 ကျပ်"`).
  - After 60 days of factory operation, **every repeat credit agent's entire current balance** is falsely reported as >60 days overdue!
- **Concrete failing scenario 2 (False negative — damage-charge-only overdue debt missed):**
  - Agent B always pays full cash on delivery (`delivered_qty * unit_price = amount_collected` on every `daily_entries` row → `min_unpaid_date IS NULL`), and has a 90-day-old unpaid 50,000 MMK `agent_damage_charges` row (`outstanding = 50,000`).
  - `min_unpaid_date < v_today - 60` evaluates to `NULL` → `0` counted in `overdue60_amount`.
- **Sound replacement (FIFO aging):** For each agent, the balance strictly attributable to charges older than 60 days is:
  `greatest(0, (charges_before_60d - entry_cash_before_60d + damage_before_60d) - all_time_payments - all_time_writeoffs)` (capped at `greatest(0, pa.outstanding)`). That requires zero extra table scans (just `filter (where entry_date < v_today - 60)` inside the existing `ent` and `dmg` CTEs!).
- `❓` **Live check for Muse:** Run `select * from public.home_attention_counts()` on live DB and compare `overdue60_amount` vs `total_receivable` — expect `overdue60_amount` to already be falsely near `total_receivable` if agents have >60 days of credit history.

### 3(d) `today_events` vs `HistoryPage.tsx`
**Verdict: PARTIALLY FIXED (mismatch in destination filtering & same-day deleted write-offs)**
- `0061:123-138` counts:
  1. `audit_log` rows in Yangon today for `daily_entries`/`agent_payments`/`expenses` (`update`/`delete`) and `month_locks` (`delete`, written by `locks_audit` / `audit_month_lock_change()` in `0059:560-574`), PLUS
  2. Live `write_offs` rows with `created_at` in Yangon today.
- **Concrete failing scenarios vs `HistoryPage.tsx:26-49`:**
  1. **Unfiltered 100-row firehose:** `HistoryPage` fetches the latest 100 rows of `audit_log` across ALL tables and ALL actions (`insert`, `update`, `delete`) with no date/action/table filter. On a day with >100 total inserts across entries/payments/handovers, tapping `ယနေ့ ပြင်/ဖျက်/လျော့ချ: 2` opens `/history` where the 2 flagged events are buried past row 100 and indistinguishable from normal `daily_entries · အသစ်ထည့်` rows.
  2. **Same-day deleted write-off drift:** `write_offs` has an audit trigger (`writeoffs_audit`, `0006:489`). If a write-off is created today and then deleted today (`writeoffs_same_day` allows it), `0061`'s query against live `public.write_offs` drops to `0`, whereas `HistoryPage` still shows both `write_offs · အသစ်ထည့်` and `write_offs · ဖျက်`.

### 3(e) Attention Strip Edge Cases & Home Mount Load
**Verdict: PARTIALLY FIXED — NEW DEFECTS INTRODUCED (false-green on partial failure + heavy `agent_bottle_monitor()` on mount & every `visibilitychange`)**
- **Chip derivation edge cases (`HomeAttentionStrip.tsx:29-71`, `HomePage.tsx:1299-1398`):**
  - `monitor` RPC fails → silently ignored (`HomePage.tsx:1340`), strip can show green `"ဒီနေ့ အရာအားလုံး ပုံမှန်ပါ"`.
  - `bottle_stock_summary` fails while `home_attention_counts` returns zeros → strip shows green `"ဒီနေ့ အရာအားလုံး ပုံမှန်ပါ"` directly above the red `BottleStockSummaryCard` error box.
  - `lastBackupStatus === 'loading'` or `'error'` → `backupOverdue` evaluates `false` (`HomePage.tsx:1398-1399`), so the chip stays hidden without indicating backup status failed (though `BackupCard` below shows the error).
  - `countsLoaded === false && chips.length === 0` (`HomeAttentionStrip.tsx:37`) returns `null`, then renders once `attentionLoaded` flips `true`; if `bottleStock` or `monitor` resolves first with a problem chip, the strip renders immediately even before `counts` finishes (good), and if `countsError` later occurs alongside an active chip, a small `ပြန်စမ်းပါ` button appears in the strip header (`:82-90`, good).
- **Home Mount Load:** Calling `agent_bottle_monitor()` directly on **every OM mount AND every `visibilitychange`** (`HomePage.tsx:1375-1389`) adds the heaviest analytical RPC in the repo (full-history materialized series, per-agent `agent_held()` scalar loops in `0057:187, 191, 215`, 12-week `weeks` JSONB arrays per agent, duplicated `paused_holding` JSONB per row) purely to extract two integers (`red`, `urgentSilence`). See Section 5 for full request counts.

### 3(f) Staff / Agent Exclusion (Strip & Receivable Tile)
**Verdict: CONFIRMED FIXED**
- Verified in `HomePage.tsx`: `HomeAttentionStrip` (`:1409`), `BottleStockSummaryCard` (`:1422`), receivable tile (`:522-571`), and all three OM RPC loaders (`:1300, :1318, :1338, :1363`) are gated by `isOM`. `role === 'agent'` renders `<AgentHome />` (`:1431`), never `<Dashboard />`.
- Verified in DB: `0061:64-67` raises SQLSTATE `42501` if `not public.is_owner_manager()`, with `revoke all from public, anon`.

### 3(g) Two-Band Regrouping & Grid Symmetry
**Verdict: PARTIALLY FIXED (grid symmetry & no lost figures confirmed; minor temporal-scope clarity defect)**
- **Tile audit (Pre-C 9 OM / 7 Staff → Post-C 8 OM / 6 Staff):**
  - No metric lost: pre-C `ပို့ဆောင်မှု အရေအတွက်` moved into `ပို့ဗူး →` sub-line (`ပို့ဆောင်မှု N ခု`) and `ဗူးခွံပြန်` sub-line (`ဗူးခွံသီးသန့် M ခရီး`); OM's pre-C `ပို့ချိန် လက်ခံငွေ` moved into `လက်ခံငွေ စုစုပေါင်း` sub-line (`ပို့ချိန် X` when `> 0`); Staff retains standalone `ပို့ချိန် လက်ခံငွေ`.
  - Grid symmetry: OM Money = 6 tiles (`grid-cols-2 md:grid-cols-3`, symmetrical 3×2 / 2×3); Staff Money = 4 tiles (`grid-cols-2 md:grid-cols-4`, symmetrical 2×2 / 1×4); Bottles = 2 tiles (`grid-cols-2`, symmetrical 1×2). All tappable tile links use `min-h-[44px]` (`HomePage.tsx:455-456`).
- **Minor UX defect (Temporal-scope mixing):** `စုစုပေါင်း ရရန်ကျန်ငွေ →` (`HomePage.tsx:555-568`) sits inside the `နေ့စဉ် မြင်ကွင်း` ("Daily View") card directly below the date picker. When OM picks a past date (e.g. `2026-11-15`), the other 5 Money tiles update to `2026-11-15` while `စုစုပေါင်း ရရန်ကျန်ငွေ →` stays at today's all-time receivable with no `"လက်ရှိ"` / all-time qualifier.

---

## 4. Cross-Cutting Audit (i18nDict, `ဘူး`→`ဗူး` Sweep, Out-of-Scope Diffs)

### 4.1 `i18nDict.ts` Completeness & Substring Overlap (PRs #47–#49)
**Verdict: PARTIALLY FIXED (0 untranslated new UI strings & 0 short-word regressions; minor English-label awkwardness on band headings)**
- Programmatic scan of every added/modified Burmese line across `git diff 4715a8c..f34e0b9 -- src/` (excluding `i18nDict.ts`):
  - **0 untranslated DOM UI strings** across `HomePage.tsx`, `HomeAttentionStrip.tsx`, `homeAttention.ts`, `homeDashboard.ts`, `MonthLockCard.tsx`, and the 5 rider pages. (The only 3 untranslated added tokens in the diff are `တစ်ဗူးဈေး` keys inside `src/lib/exports.ts` CSV/XLSX headers, which never enter the DOM translator.)
  - **0 duplicate keys** in `src/lib/i18nDict.ts`.
  - **0 short-word overlap regressions** in other pages: `i18n.ts:60-61`'s Myanmar-letter boundary lookarounds `(?<!L)...(?!L)` prevent new short keys (`"လို": "Short"`, `"ပို": "Over"`, `"ခရီး": "trips"`) from firing inside compound words. Scanning all files in `src/` comparing `4715a8c` vs `f34e0b9` dictionaries showed zero broken sentences on external pages (`ReportsPage.tsx:483`'s standalone `ခရီး` now translates to `trips`).
- **Minor defect (English-mode band headings):** `<h3>ငွေ</h3>` (`HomePage.tsx:519`) and `<h3>ဗူး</h3>` (`:588`) inherit pre-existing single-word keys `"ငွေ": "Cash"` and `"ဗူး": "pcs"`, rendering the two Dashboard band titles in English mode as **`"Cash"`** (above `"Amount due"` and `"Expenses"`) and **`"pcs"`** (above `"Delivered"` and `"Empties returned"`) instead of `"Money"` and `"Bottles"`.
- *Pre-existing leftovers spotted during scan (not introduced by Packs A–C):* `HomePage.tsx:1007` has typo `'ကျန်ကြွေ'` (missing `း`, stays untranslated in English mode); `MonthLockCard.tsx:145-146, 253` has partial Myanmar in English mode from Pack 2.

### 4.2 The `ဘူး` → `ဗူး` Sweep Across `src/`
**Verdict: CONFIRMED FIXED**
- Independent grep `rg -n "ဘူး" src/ --glob '!src/lib/i18nDict.ts'` at `f34e0b9` returns **0 matches** (zero bottle-context `ဘူး` left anywhere in `src/`).
- Every single `ဘူး`→`ဗူး` diff line across `4715a8c..f34e0b9` was manually inspected: **100% were genuine bottle terms** (`ပို့ဘူး`, `ဘူးခွံပြန်`, `တစ်ဘူးဈေး`, `ဘူး`, `ကိုင်ထားဘူး`, `ပြန်အပ်ဘူး`, `ပျောက်ဘူး`, `အပေါင်ဘူး`, `ဆက်ပို့နိုင်ဘူး`, `ထပ်ယူနိုင်သောဘူး`, `လက်ထဲ ဘူး`, `ဘူးရေတွက်`). **0 non-bottle words** (such as negation `မ...ဘူး` or `ဖူး`) were altered.
- Legacy `ဘူး` keys inside `i18nDict.ts` remain intact so historical server-raised error strings (e.g. `0058:1275` `'bad_returned: ပြန်အပ်ဘူး အရေအတွက် မမှန်ပါ'`) still translate cleanly.

### 4.3 Changes Outside the Home Scope Across PRs #47–#49
**Verdict: CONFIRMED CLEAN (purely terminology or shared-card error-honesty)**
- `AgentDetailPage.tsx`, `AgentsPage.tsx`, `CloseoutPage.tsx`, `EntriesPage.tsx`, `ReportsPage.tsx` (table headers): **pure display-text terminology (`ဘူး`→`ဗူး`)**, zero logic/query/state changes.
- `src/lib/exports.ts` (`:200-202, :357-359, :390-391, :401-403`) & `ReportsPage.tsx:608`: **changes exported CSV/XLSX Burmese column header strings** from `ဘူး` to `ဗူး` (does NOT affect JSON backup restore, which uses SQL column names). `❓` Confirm with owner/accountant whether any external Excel formula/macro matches the old Burmese column header text.
- `src/components/MonthLockCard.tsx` (shared with `ReportsPage`): added `loadError` banner + Retry button — strictly beneficial error-honesty improvement on both Home and Reports.
- `src/lib/backup.ts`: changed `getLastBackupAt()` return type to `LastBackupResult` (`HomePage.tsx` is the only caller in `src/`).

---

## 5. Performance & Multi-Year Scaling Analysis

### 5.1 Home-Mount & Resume Request Count (Primary Owner, Excluding `App.tsx` Shell / `NotificationBell`)

| Lifecycle Event | Before (`4715a8c`) | After Pack C (`f34e0b9`) | Delta & Assessment |
|---|---|---|---|
| **Initial mount** | **8 requests** (`daily_entries`, `agent_payments`, `expenses`, `profiles`, `app_settings`×2, `month_locks`, `bottle_stock_summary`) | **11 requests** (+`cash_handovers`, +`home_attention_counts`, +`agent_bottle_monitor`) | +3 requests; `bottle_stock_summary` is much faster, but `agent_bottle_monitor` adds a heavy full-history RPC on every mount |
| **Tab/app wake (`visibilitychange` + `focus`)** | 0–4 (no `visibilitychange` on Dashboard; 1 `bottle_stock_summary` only if mounted) | **13 requests** (3 OM RPCs on `visibilitychange` + **2×5 = 10** Dashboard queries from double-fired `visibilitychange` & `focus`!) | **Regression on app resume** — every switch from WhatsApp back to the app triggers 3 full-history `daily_entries` scans + duplicate day queries |
| **30s timer (visible, today)** | 4 queries (2 full Seq Scans on `daily_entries` & `agent_payments`) | 5 queries (all date-indexed; **0** when hidden or on past date) | **Major improvement** (index scans + pause when hidden/past date) |

### 5.2 `0061` `home_attention_counts()` at Multi-Year Volume
1. **`today_events` (`audit_log`, fastest-growing table):** **Indexed adequately.** `0061:126-127` uses explicit Yangon half-open `timestamptz` bounds (`created_at >= v_day_start and created_at < v_day_end`), which directly uses `audit_log_created_idx (created_at desc)` (`0001:175`) → O(today's audit rows). *(Minor note: `write_offs` at `0061:136-138` has no `created_at` index, only `writeoffs_agent_idx`, so it does a tiny Seq Scan — negligible since write-offs are rare.)*
2. **`unhanded_count` & `open_disputes`:** Indexed (`daily_entries_date_created_idx`, `agent_payments_date_created_idx`, `handover_date_idx`, `disputes_one_open_per_record` partial index where `status = 'open'`) → O(today / open rows).
3. **`total_receivable` & `overdue60_amount`:** Single-pass set-based `GROUP BY agent_id` HashAggregates over all-time `daily_entries`, `agent_payments`, `write_offs`, and `agent_damage_charges` (zero N+1 scalar calls). Linear O(all-time rows), fast at 10k–50k rows, **but combined with `bottle_stock_summary()` and `agent_bottle_monitor()` means every OM mount and every `visibilitychange` runs 3 separate full-history scans of `daily_entries`**.
4. **No new unbounded client fetch or N+1 introduced in `0060`/`0061`**, *except* `HomePage.tsx:1339` pulling the full multi-row/JSONB `agent_bottle_monitor()` RPC (which still internally executes per-agent `agent_held()` scalar loops in `0057:187, 191, 215`) on every mount + `visibilitychange`.
- `❓` **Live checks for Muse:** Measure actual live `EXPLAIN (ANALYZE, BUFFERS)` execution time of `home_attention_counts()`, `bottle_stock_summary()`, and `agent_bottle_monitor()`, plus payload size (KB) of `agent_bottle_monitor()` and end-to-end Home mount time on the owner's phone over mobile data.

---

## 6. Ranked Defect List

| # | Severity | Pack | Defect | File:Line Evidence |
|---|---|---|---|---|
| **D1** | **HIGH** | Pack C | **`overdue60_amount` formula is broken:** `min(entry_date) where amount > amount_collected` ignores `agent_payments`/`write_offs`, falsely classifying brand-new 0-day debt of any repeat credit agent (>60d history) as >60 days overdue, while missing >60-day damage-charge-only debt. | `supabase/migrations/0061_home_pack_c.sql:147-149, 192-195` |
| **D2** | **MEDIUM-HIGH** | Pack C | **Silent monitor/stock/backup failure produces false-green `"ဒီနေ့ အရာအားလုံး ပုံမှန်ပါ"`** + **heavy `agent_bottle_monitor()` full payload runs on every OM mount AND every `visibilitychange`** (3 full-history `daily_entries` scans per app switch). | `src/pages/HomePage.tsx:1337-1345, 1375-1389`; `src/components/HomeAttentionStrip.tsx:47-71`; `supabase/migrations/0057_agent_monitor_silence.sql:187-280` |
| **D3** | **MEDIUM** | Pack B + C | **Same-day-deactivated staff (`active = false`) cause an un-clearable `မအပ်ရသေး` badge & `unhanded_count >= 1` chip** pointing to `/handover`, where inactive staff are read-only (`"ငွေအပ်စာရင်း မပါ"`) with no Save form. (Also chip label `"မအပ်ရသေး"` conflates saved short/over mismatches with unhanded cash.) | `src/pages/HandoverPage.tsx:106-109, 394-429`; `supabase/migrations/0061_home_pack_c.sql:108-112`; `src/pages/HomePage.tsx:318`; `src/lib/homeDashboard.ts:146` |
| **D4** | **MEDIUM** | Pack B | **Freshness lifecycle edge bugs:** (1) `visibilitychange` + `window.focus` double-fire `Dashboard.load()` (10 queries per tab return); (2) no in-flight race cancellation on rapid date changes; (3) clearing `<input type="date">` sends `entry_date=eq.` (Postgres 22P02); (4) `max={todayYangon()}` stays stale past midnight while sitting on a past date; (5) `loadLastBackup` does not refresh on `visibilitychange`. | `src/pages/HomePage.tsx:285-365, 389-437, 471-479, 1393-1396` |
| **D5** | **LOW-MEDIUM** | Pack C | **`today_events` chip opens unfiltered `/history` (`.limit(100)` across all tables/actions)** — edits/write-offs get buried past row 100 on busy days; same-day deleted write-offs drop `0061` count to 0 while remaining in `audit_log`. | `supabase/migrations/0061_home_pack_c.sql:123-138`; `src/pages/HistoryPage.tsx:26-49` |
| **D6** | **LOW-MEDIUM** | Pack C | **Temporal-scope ambiguity:** `စုစုပေါင်း ရရန်ကျန်ငွေ →` sits inside `နေ့စဉ် မြင်ကွင်း` under the date picker, yet stays at today's all-time balance when viewing a past date with no `"လက်ရှိ"` qualifier. | `src/pages/HomePage.tsx:468-570` |
| **D7** | **LOW** | Pack C | **English-mode Dashboard band headings** `ငွေ` / `ဗူး` translate as `"Cash"` / `"pcs"` (pre-existing keys) instead of `"Money"` / `"Bottles"`. | `src/pages/HomePage.tsx:519, 588`; `src/lib/i18nDict.ts` |
| **D8** | **LOW (Pre-existing)** | Pre-A | **`AgentHome` unchecked `.error` fields** (`agent_outstanding` failure silently renders `0 ကျပ်`) and typo `'ကျန်ကြွေ'` (`HomePage.tsx:1007`, untranslated in English mode). | `src/pages/HomePage.tsx:878-918, 1007, 1039-1060` |

---

## 7. Status of Original Review (`owner-home-review-2026-12-02.md`) Rank 1–5 Items

| Original Review Rank (§6 Top-5 Change List) | Status at `f34e0b9` | Notes |
|---|---|---|
| **Rank 1:** Date-leading indexes + set-based `bottle_stock_summary()` | **FULLY CLOSED** | Pack A (`0060`) mathematically equivalent and index-aligned (`❓` live `EXPLAIN` verification for Muse). |
| **Rank 2:** Per-employee `received_by` cash attribution + combined cash + `cash_handovers` badge + `ဒီနေ့ ကြွေးကျန်` | **PARTIALLY CLOSED** | Core cash attribution, combined cash, and badges match Handover/Digest; open edge bug **D3** for same-day-deactivated staff. |
| **Rank 3:** Conditional top "Needs Attention" strip (`အာရုံစိုက်ရန်`) | **PARTIALLY CLOSED** | Strip & `0061` shipped, but **D2** (false-green on monitor/stock/backup failure + heavy `agent_bottle_monitor()` on every wake), **D3** (inactive staff stuck chip), and **D5** (unfiltered `/history`) remain. |
| **Rank 4:** Error honesty, freshness lifecycle, `ဘူး`→`ဗူး`, trips split, picker `max`, `isPrimaryOwner` | **PARTIALLY CLOSED** | `ဘူး`→`ဗူး` sweep (`0` left in `src/`), trips split, picker `max`, `isPrimaryOwner`, and OM error banners are closed; **D4** (double-fire resume, race, empty-date clear, stale `max`) and **D2/D8** remain. |
| **Rank 5:** Factory Receivable tile + Cash/Digital split + tappable StatCards + Money/Bottles regrouping | **PARTIALLY CLOSED** | Layout, symmetry, tappable links, and cash/digital split are cleanly shipped; **D1** (`overdue60_amount` false-positive aging formula), **D6** (all-time tile inside daily card), and **D7** (English `"Cash"`/`"pcs"` headings) remain. |

*(Note: Original §3 Rank 5 — Previous-Month Unlock Prompt & Local Offline-Queue Warning — was explicitly deferred out of scope of Packs A–C and remains open as planned.)*

---

## 8. ပိုင်ရှင်အတွက် အကျဉ်းချုပ် (Plain Burmese Summary)

Pack A, B, C သုံးခုလုံးကို ပြန်လည်စစ်ဆေးရာတွင် အခြေခံအရေးကြီးဆုံးအပိုင်းများဖြစ်သည့် ဒေတာဘေ့စ် အမြန်နှုန်း Index များနှင့် ဗူးစာရင်းတွက်ချက်မှု (Pack A)၊ ဝန်ထမ်းအလိုက် `received_by` ငွေကိုင်စာရင်း ကိုက်ညီမှု၊ ငွေသား/ဒစ်ဂျစ်တယ် ခွဲပြမှုနှင့် စနစ်တစ်ခုလုံး `ဘူး` မှ `ဗူး` ပြင်ဆင်မှုတို့မှာ မှန်ကန်စွာ အလုပ်လုပ်နေသည်ကို အတည်ပြုနိုင်ပါသည်။ သို့သော် လက်တွေ့အသုံးပြုရာတွင် ချက်ချင်းသတိထားပြင်သင့်သည့် အချက် (၃) ခု ကျန်နေသေးသည်ကို တွေ့ရပါသည် — (၁) **`ရက် ၆၀ ကျော်` ကြွေးကျန်ဂဏန်းတွက်နည်း မှားနေခြင်း** ကြောင့် အရင် ရက် ၆၀ ကျော်က တစ်ခါအကြွေးယူပြီး ပြန်ဆပ်ပြီးသား ကိုယ်စားလှယ်တစ်ဦး ယနေ့ အကြွေးအသစ်ယူလိုက်ရုံနှင့် ယနေ့ကြွေးအားလုံးကို ရက် ၆၀ ကျော်ဟု မှားပြနေနိုင်ပြီး ပျက်စီးမှုကြွေးသီးသန့် ရက် ၆၀ ကျော်ကိုမူ လွတ်သွားနိုင်ပါသည်၊ (၂) **ဗူးစောင့်ကြည့်စနစ် (`agent_bottle_monitor`) ကို ပင်မစာမျက်နှာ ဖွင့်တိုင်းနှင့် အခြား app မှ ပြန်ဝင်တိုင်း အပြည့်အစုံ ပြန်ဖတ်နေခြင်း** ကြောင့် ဖုန်း/အင်တာနက် ဝန်ပိုများစေသည့်အပြင် ထိုစနစ် သို့မဟုတ် ဗူးလက်ကျန်စာရင်း error ဖြစ်သွားပါကလည်း အပေါ်ဆုံးဘားက `"ဒီနေ့ အရာအားလုံး ပုံမှန်ပါ"` ဟု အစိမ်းရောင် မှားပြနိုင်ပါသည်၊ (၃) **ယနေ့ ငွေကောက်ပြီးမှ အကောင့်ပိတ်လိုက်သော ဝန်ထမ်း** ရှိပါက ပင်မတွင် `"ငွေ မအပ်ရသေး"` ဟု တစ်နေကုန် ပေါ်နေသော်လည်း ငွေလွှဲအပ်စာမျက်နှာတွင် ထိုဝန်ထမ်းအတွက် ငွေလက်ခံသိမ်းရန် နေရာမရှိဘဲ ဖြစ်နေပါသည်။ ထို့အပြင် App ပြန်ဖွင့်တိုင်း ဒေတာ ၂ ခါထပ်ဖတ်နေခြင်းနှင့် ရက်စွဲရှင်းလိုက်လျှင် error တက်ခြင်းတို့ကိုလည်း နောက်တစ်ဆင့် Fix Pack အသေးတစ်ခုဖြင့် တစ်ပါတည်း ရှင်းလိုက်ပါက ပင်မစာမျက်နှာသည် အပြည့်အဝ စိတ်ချယုံကြည်နိုင်မည်ဖြစ်ပါသည်။
