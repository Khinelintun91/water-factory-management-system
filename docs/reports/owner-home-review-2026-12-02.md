# Independent Review — Owner Home Page (`ပင်မ` / `HomePage.tsx`)

- **Date:** 2026-12-02
- **Reviewer Role:** Independent code & architecture review (docs-only opinion — no code changes, no migration, no PR for code)
- **Branch:** `docs/owner-home-review-2026-12-02`
- **Base Verified:** `main @ 4715a8c` (migrations `0001`–`0059`, including Pack 1 `0058` & Pack 2 `0059`)
- **Scope:** What the **primary owner** (`owner`) and **co-owners / managers** (`co_owner` / `manager`, i.e., `isOM`) see on `src/pages/HomePage.tsx` and its supporting chrome (`src/App.tsx`, `src/components/NotificationBell.tsx`, `src/components/MonthLockCard.tsx`, `src/lib/backup.ts`) plus every backing SQL query/RPC. Staff/agent impacts are noted only where a shared component is affected.
- **Verification Boundary:** All findings below are grounded in static code and SQL inspection (`file:line`). Items that require the live app, live Supabase database, or real phone inspection are explicitly marked **❓**.

---

## Executive Snapshot

The Owner Home page currently works as a **basic daily delivery-and-cash scoreboard**, but it does **not** yet work as an **owner decision-and-safety cockpit**:

1. **One real accuracy conflict today:** The per-employee summary card (`ဝန်ထမ်းအလိုက် အကျဉ်းချုပ်`) groups cash by **`created_by` (who typed the record)** instead of **`coalesce(received_by, created_by)` (who physically holds the cash)** — contradicting both `HandoverPage` and the 18:30 `send_daily_digest()`!
2. **Silent failure modes:** `BottleStockSummaryCard` vanishes completely on RPC error, `BackupCard` treats a transient read error as "never backed up", and `MonthLockCard` silently hides locked months on error.
3. **Blind spots on Home:** Total receivable (`ရရန်ကျန်ငွေ`), open agent disputes, unhanded-over evening cash, Agent Monitor RED / URGENT-Silence flags, same-day edits/deletes, and an overdue backup warning (buried off-screen at the bottom) all force the owner to dig across 5–6 different pages — or miss human mistakes until after the same-day edit window closes at midnight Yangon.
4. **Two multi-year performance landmines already present:** `daily_entries` and `agent_payments` have **no date-leading indexes** even though `HomePage` queries both by date **every 30 seconds**, and `bottle_stock_summary()` runs `agent_held(a.id)` in a per-agent loop plus an unindexed `daily_entries.created_at` scan on every Home mount.

---

## 1. WORKS / DOESN'T — Card-by-Card Audit

Every card and shell element visible to the owner (`owner` / `co_owner`), traced end-to-end to its data source:

### 1.1 Page Header (`src/pages/HomePage.tsx:952-959`)
- **Verdict:** **Partially works — subtitle overpromises and goes stale on past dates.**
- **Evidence:**
  - `src/pages/HomePage.tsx:957`: Subtitle reads `'ယနေ့ ကျသင့်ငွေ၊ လက်ခံငွေနှင့် လုပ်ရန်အလုပ်များ'` ("Today's charges, receipts, and to-dos"), yet Home has **zero to-dos / decision items** anywhere on the page.
  - The subtitle is static `"ယနေ့ …"` even when the owner changes the date picker inside `Dashboard` (`HomePage.tsx:330`) to a past date.
- **Recommendation:** Either earn the `"လုပ်ရန်အလုပ်များ"` promise by adding a compact "Needs Attention" strip (Section 3, Rank 1), or trim the subtitle so it honestly describes what is on screen. Show the selected date when not viewing today.

### 1.2 Bottle Stock Summary Card (`BottleStockSummaryCard`, `src/pages/HomePage.tsx:886-944`, rendered for `isOM` at `:961`)
- **Verdict:** **Numbers are canonical when loaded, but error handling, freshness, and status signalling are weak.**
- **Data source & prior decision:** Calls `supabase.rpc('bottle_stock_summary')` (`supabase/migrations/0053_bottle_stock.sql:568-674`), gated by `is_owner_manager()`. Introduced in migration `0053` as a one-row OM bridge (`docs/reports/bottle-stock-0053-2026-11-29.md:25`). `fleet_total`, `with_agents` (sum of `agent_held(a.id)`), and `at_factory` (`fleet_total - with_agents`) are mathematically consistent with `InventoryPage`.
- **What DOESN'T work:**
  1. **Silently disappears on error (`HomePage.tsx:892-906`):** If `bottle_stock_summary()` returns an error (timeout, network drop), `summary` stays `null` and line `906` returns `null` — the entire card vanishes with zero error message.
  2. **Never refreshes after mount (`HomePage.tsx:890-904`):** `useEffect(..., [])` runs once. Unlike `Dashboard` (30s timer) and `NotificationBell` (`visibilitychange` + Realtime), stock numbers go stale if the owner keeps the app open across deliveries.
  3. **Cryptic 10px amber dot (`HomePage.tsx:908, 919-924`):** Collapses three very different states — uninitialized Day-1 setup, 3-day-stale count, and an **active open discrepancy (`open_discrepancy`)** — into one tiny dot with no label. Even when bottles are actively missing (`open_diff < 0`), the owner gets no hint without tapping into `/inventory`. Meanwhile `paused_holding` (paused agents still holding factory bottles, already computed by `bottle_stock_summary()` at `0053:636-650`) is completely ignored here.
- **Recommendation:** Keep the one-row card compact, but: (a) show a small inline error + retry button instead of returning `null`, (b) replace the bare amber dot with a short status pill (`ကွာဟချက် -N ဗူး` in red, or `၃ ရက်ကျော် မရေတွက်ရသေး` in amber), and (c) refresh on tab `visibilitychange` / manual refresh (not every 30s — see Section 5).

### 1.3 Daily Overview Card (`Dashboard`, `src/pages/HomePage.tsx:206-400`)
- **Verdict:** **Core charge & receipt totals do not double-count, but 6 subtle accuracy, freshness, and UX defects exist.**
- **Data source & double-counting check:**
  - Fetches `daily_entries` (`:225`), `agent_payments` (`:226`), `expenses` (`:228`, OM-only per Package C L3 — `docs/reports/package-c-2026-11-29.md:109`), and `profiles` (`:230`).
  - **Double-count verification:** **CLEAN.** `daily_entries.amount_collected` records cash applied to that delivery's charge; `agent_payments` (including `source_entry_id`-linked rows from `0047_entry_payment_link.sql:5-21`) records separate old-debt collections. `netCash = figs.entryCash + figs.payments` (`:288`) matches `send_daily_digest()` (`0058_pre_pilot_hardening.sql:138`).
- **What DOESN'T work:**
  1. **`ပို့ဆောင်မှု အရေအတွက်` (`figs.trips = entries.length`, `HomePage.tsx:281, 342`) overcounts deliveries:** Since migration `0049_bottle_only_collection.sql`, bottle-only empty pickups (`delivered_qty = 0, returned_qty > 0`) live in `daily_entries`. Counting `entries.length` lumps empty-bottle pickups into delivery trips.
  2. **`အသားတင် ငွေ` (`netCashAfterExpenses = netCash - expenseTotal`, `HomePage.tsx:289, 378`) is misleading as cash-in-hand:**
     - `expenses` includes **close-out price-difference rows** auto-booked with `source_settlement_id IS NOT NULL` (`0058_pre_pilot_hardening.sql:1328`) — those reduce deposit refunds on paper rather than paying extra cash out of today's delivery drawer.
     - Conversely, `netCashAfterExpenses` **excludes** real cash movements on the same day: new bottle deposits received (`agent_deposits`), close-out refunds paid out (`agent_settlements.net_refund`), staff cash advances (`advances`), and salaries paid (`payroll_runs` — `pay_month()` writes only `payroll_runs`, not `expenses`, per `0059_pre_pilot_hardening_pack2.sql:837-840`).
     - `agent_payments.method` is not fetched (`HomePage.tsx:226`), so physical cash (`ငွေသား`) is mixed indistinguishably with `KBZPay`/`WavePay`/`ဘဏ်`.
  3. **Error silently renders `0 ကျပ်` tiles (`HomePage.tsx:243-245, 335-384`):** On initial-load error, `loading` flips `false` while `entries`/`payments`/`expenseTotal` stay `0`, rendering all 9 tiles as `0` under a single small red line (`:335`). On a phone scroll, it looks like a zero-sales day.
  4. **Silent `profiles` error (`HomePage.tsx:230, 235-241`):** `profs.error` is never checked; if `profiles` fails, `names` becomes an empty `Map` and every worker in the summary below silently displays as `'အခြား ဝန်ထမ်း'` (`:295`).
  5. **No midnight Yangon rollover (`HomePage.tsx:208, 270-276`):** `date` initializes once via `useState(todayYangon())`. If the owner leaves the phone PWA open overnight, the 30s timer keeps polling yesterday's date forever.
  6. **Date picker allows future dates (`HomePage.tsx:330`):** Missing `max={todayYangon()}`; picking tomorrow silently displays all zeros.
  7. **Terminology slip — `ဘူး` instead of `ဗူး` (`HomePage.tsx:350, 353, 358, 361`):** Writes `ပို့ဘူး စုစုပေါင်း`, `ဘူး`, `ဘူးခွံပြန် စုစုပေါင်း` right below `BottleStockSummaryCard` which correctly uses `ဗူး`. *(Same slip also exists in `AgentHome` at `:742, 743, 760, 768`.)*
- **Recommendation:** Separate delivery trips (`delivered_qty > 0`) from bottle-only pickups; label `အသားတင် ငွေ` honestly (or show `ငွေသား / ဒစ်ဂျစ်တယ်` split and flag settlement auto-expenses); suppress zeroed tiles when initial load fails; check `profs.error`; add `max={todayYangon()}`; auto-rollover midnight when following today; fix `ဘူး` → `ဗူး`.

### 1.4 Per-Employee Summary Card (`ဝန်ထမ်းအလိုက် အကျဉ်းချုပ်`, `src/pages/HomePage.tsx:291-320, 402-488`)
- **Verdict:** **DOESN'T MATCH HANDOVER / DIGEST — material attribution bug.**
- **Evidence:**
  - `HomePage.tsx:225-226, 304, 314` groups both `daily_entries` and `agent_payments` strictly by **`created_by` (the typist)**. It does **not** select `received_by`!
  - By contrast, `HandoverPage.tsx:29-33, 134, 139` and `send_daily_digest()` (`0058_pre_pilot_hardening.sql:166, 172, 214, 220`) both attribute cash to **`coalesce(received_by, created_by)`** (the physical cash holder, introduced in migration `0041`).
  - **Concrete mismatch:** If Staff A collects 300,000 MMK from an agent and Owner (or Staff B) types the entry with `received_by = Staff A`, Home attributes the 300,000 MMK to **Owner / Staff B**, while Handover and the 18:30 Digest expect **Staff A** to hand over 300,000 MMK!
  - **Secondary defects:**
    - Splits delivery cash (`လက်ခံငွေ`) and debt collections (`ကောက်ခံငွေ`) without showing their **combined total** (`စုစုပေါင်း လက်ခံငွေ`) or whether the employee has **handed it over** (`cash_handovers`).
    - Labels `r.debt` (`amount - amount_collected`, `:310`) as **`ကျန်ကြွေး`** (`:441, 464`), which is the exact label used app-wide for lifetime agent outstanding balance, even though here it only means *unpaid portion of today's deliveries*.
    - Counts bottle-only pickups (`delivered_qty = 0`) in `r.trips` (`:306`).
- **Staff role impact:** `Dashboard` is shared with `staff` (`HomePage.tsx:963`). Under RLS (`0046_staff_own_visibility.sql`), staff only read their own entries/payments (`created_by = auth.uid()` or `received_by = auth.uid()`), so switching cash attribution to `received_by ?? created_by` keeps RLS intact; verify staff can still resolve the display name via `fetchStaffDirectory()` (`src/lib/staffDirectory.ts`) if another person entered a row with `received_by = staff`.
- **Recommendation:** Fetch `received_by` (and `cash_handovers` for OM), attribute cash columns to `received_by ?? created_by`, display combined cash + handover status badge, and rename `ကျန်ကြွေး` → `ဒီနေ့ ကြွေးကျန်`.

### 1.5 Management Section — Backup Card (`BackupCard`, `src/pages/HomePage.tsx:39-119`, rendered at `:972`)
- **Verdict:** **Export works, but error handling is silent and placement violates `SPEC.md` visibility when overdue.**
- **Evidence:**
  - **Silent error → false alarm (`src/lib/backup.ts:128-147`):** `getLastBackupAt()` ignores `{ error }` from `app_settings`. On transient network error it returns `null`, so `BackupCard` renders `'တစ်ခါမှ မလုပ်ရသေးပါ'` + amber overdue warning (`HomePage.tsx:80, 86-92`) even if the owner backed up an hour ago.
  - **Off-screen when overdue (`HomePage.tsx:965-976`):** `SPEC.md:47` requires that the app *"visibly reminds the Owner when a backup is overdue."* Today, `BackupCard` sits at the very bottom below `BottleStockSummaryCard`, 9 stat tiles, 2 action buttons, and all employee cards — easily 2–3 phone screenfuls down.
  - **Monthly Excel/CSV confusion (`HomePage.tsx:52, 100-115` + `src/lib/exports.ts:312-348`):** No `max={todayYangon().slice(0, 7)}` on `bkMonth`; success text calls it `'လစဉ် backup'`, yet it does NOT include `agent_damage_charges`, `fleet_events`, `bottle_counts`, or `cash_handovers` and does NOT update `last_backup_at` (cannot be used to restore the database).
  - **Minor consistency:** `HomePage.tsx:972` checks `role === 'owner'` instead of canonical `isPrimaryOwner` from `useAuth()` (equivalent since `0058` because `AuthContext` guards `active`, but inconsistent with `MonthLockCard.tsx:30`).
- **Recommendation:** Surface a compact overdue banner in the top Attention strip (primary owner only) when `isBackupOverdue(last)` is true, surface read errors distinctly from "never backed up", add `max` on `bkMonth`, and call the Excel/CSV export `'လစဉ် မှတ်တမ်း'` (not `'backup'`).

### 1.6 Management Section — Month Lock Card (`MonthLockCard`, `src/components/MonthLockCard.tsx:23-265`, rendered at `HomePage.tsx:973`)
- **Verdict:** **Strong safety after Pack 2 (`0059`), one silent-load gap.**
- **Evidence:** Pack 2 (`docs/reports/pre-pilot-hardening-pack2-0059-build-2026-12-02.md:40`) unified `HomePage` and `ReportsPage` onto one `MonthLockCard` with two-step lock confirm, red current-month warning, `max={currentYm}`, and primary-owner `unlock_month(p_month, p_reason)` RPC.
- **What DOESN'T work:** `MonthLockCard.tsx:44-50` ignores `{ error }` on `supabase.from('month_locks').select('month')`; on network failure it silently renders `locks = []` (hiding the collapsible locked-months list with no error message). Also gives no gentle prompt when last month is still unlocked in the first week of a new month.
- **Recommendation:** Check `error` in `MonthLockCard.load()` and display an inline error message instead of pretending 0 months are locked.

### 1.7 Top Chrome — `NotificationBell` (`src/components/NotificationBell.tsx`, rendered in `src/App.tsx:291`)
- **Verdict:** **Fast and realtime, but high-priority alerts get drowned by routine deliveries.**
- **Evidence:** `NotificationBell.tsx:86-152` uses Realtime + `visibilitychange` + 30s fallback and styles `high` priority items (`dispute`, `entry_delete`, `payment_delete`, `expense_delete`, `write_off`, `month_unlock`, `data_quality` anomalies). However, `unread` (`:93-96`) counts ALL unread notifications equally — including every routine `delivery` and `collection` row (`0011_phase_c_notifications.sql:95-145`). During a busy day with 30+ deliveries, a red badge showing `34` gives zero signal that 1 of those 34 is an urgent `entry_delete` or `dispute`.

---

## 2. COMPLETE? — Owner's Real Daily Questions vs. Current Home

For context, on phones (`src/App.tsx:228-235`), the owner's 4 bottom tabs are: **ပင်မ (`/`)**, **ပို့ဆောင်မှုများ (`/entries`)**, **ကိုယ်စားလှယ်များ (`/agents`)**, and **ကောက်ခံမှုနှင့် ကြွေးစာရင်း (`/collections`)**, plus **နောက်ထပ် (More)** containing the other 13 pages.

| Time of Day | Owner's Real Operational Question | Answered on Home? | Taps (Phone) | What Forces Digging or Guessing |
|---|---|---|---|---|
| **Morning** | 1. Is bottle stock counted recently (<3 days) and discrepancy-free? | **Partial** (dot only) | 0 for dot, **1 tap** → `/inventory` | 10px amber dot doesn't distinguish stale count vs active missing bottles; hides `paused_holding`. |
| **Morning** | 2. Are any agents flagged RED or URGENT-silent by Agent Monitor (bottle leak / stopped buying)? | **NO** | **2 taps** (More → `/agent-monitor`) | Monitor deliberately sends no notifications (`0056`/`0057`), and Home has no Monitor signal at all. |
| **Morning** | 3. Are there open agent disputes waiting for my reply? | **NO** | **2 taps** (More → `/disputes`) | Open-dispute count is computed in `ReportsPage`'s Daily Brief (`ReportsPage.tsx:456`), NOT on Home! |
| **Morning** | 4. Is my weekly database backup overdue? | **Hidden at bottom** | 0 taps + **heavy scroll** | Sits below 9 stat tiles + employee cards; easy to miss for weeks. |
| **Morning (1st–7th)** | 5. Did I lock last month's books (and finish payroll)? | **No prompt** | Scroll + expand lock list (or More → `/payroll`) | Easy to leave a closed month unlocked accidentally. |
| **Midday** | 6. How many bottles went out & came back today? | **YES** | **0 taps** | Minor: `ဘူး` typo, and bottle-only pickups inflate `ပို့ဆောင်မှု အရေအတွက်`. |
| **Midday** | 7. How much was billed (`ကျသင့်ငွေ`) vs collected today? | **YES** | **0 taps** | Must mentally subtract `ကျသင့်ငွေ − ပို့ချိန် လက်ခံငွေ` to see today's new credit. |
| **Midday** | 8. How much came in as physical cash vs KBZPay / WavePay / Bank? | **NO** | **2 taps** (`/collections` or More → `/payments`) | `HomePage.tsx:226` doesn't fetch `agent_payments.method`. |
| **Midday** | 9. Did any staff edit/delete a record, post a write-off, or trigger a same-day mistake alert today? | **NO** | **1–2 taps** (Bell scroll, or More → `/history` / `/data-quality`) | Routine deliveries bury high-priority alerts inside one undifferentiated bell badge. |
| **Midday** | 10. How much total debt (`ရရန်ကျန်ငွေ`) is owed to the factory right now, and who is >60d overdue? | **NO** | **1 tap** (`/collections`) or **2 taps** (More → `/reports`) | Total receivable is in the 18:30 Digest (`0058:147-160`) and Reports, but absent from Home. |
| **Midday** | 11. Are there unsynced offline entries stuck on this phone? | **NO** | **1 tap** (`/entries`) | `offlineQueue` warning only renders inside `EntriesPage.tsx`. |
| **Evening** | 12. How much cash should EACH worker hand me tonight, and who still hasn't handed over? | **MISLEADING / NO** | **2 taps** (More → `/handover`) | Home groups by `created_by` (wrong when `received_by` differs), omits combined total, and shows no `cash_handovers` status. |
| **Evening** | 13. What were today's expenses, and why is net cash what it is? | **Total only** | **2 taps** (More → `/expenses`) | `အသုံးစရိတ်` tile is not tappable; mixes close-out paper expense; omits deposits/refunds/advances/payroll. |
| **Evening** | 14. Did any agent close out or pay a bottle deposit today? | **NO** | **2+ taps** (More → `/history` or `/agents`) | Not summarized on Home. |

*(❓ Note: Real-world frequency of `received_by <> created_by`, bottle-only pickups, and digital payment share on live data cannot be verified from code alone.)*

---

## 3. MISSING — What Belongs on Owner Home (Ranked)

Guiding principle: **keep Home calm and scannable on a phone.** Never add 6 permanent noisy boxes. Instead, consolidate exceptions into **one conditional "Needs Attention" strip** that disappears (or collapses to a single calm status line) when everything is clean.

### Rank 1 (CRITICAL) — Conditional "Needs Owner Attention" Strip (`အာရုံစိုက်ရန်`)
- **Why it matters (human-error risk):** *"Humans make mistakes; the system must catch them."* Under SPEC Rule 4 (`same_day_only`), any entry/payment/expense mistake can ONLY be corrected **before midnight Yangon**. Waiting for the 18:30 digest notification (which can be missed in a crowded bell) or hoping the owner remembers to open `/handover`, `/disputes`, `/inventory`, `/agent-monitor`, and `/history` every evening guarantees mistakes slip past midnight.
- **Exact items (each 1 tap to its action page; hidden when count = 0):**
  1. **Evening cash handover gaps today** (`expected > 0` with no `cash_handovers` row for `staff`/`manager`/`co_owner`, or `received <> expected`) → `/handover`. *(Note: aligns with Package A `0050` / `0058:208-262` settled rule that owner-only personal receipts do not trigger missing-handover warnings.)*
  2. **Open agent disputes (`status = 'open'`)** → `/disputes`. *(Moves an urgent daily decision out of `ReportsPage`'s buried Daily Brief onto Home.)*
  3. **Bottle stock alert** (uninitialized, open discrepancy with exact `open_diff`, or count > 3 days old) → `/inventory`. *(Replaces the cryptic 10px amber dot.)*
  4. **Agent Monitor RED & URGENT-Silence count** → `/agent-monitor`. *(Acknowledge prior decision: `0056`/`0057` intentionally kept Monitor read-only with zero notifications — surfacing a compact `RED / URGENT` pill on Home respects that zero-spam design while ensuring a silent 30-bottle agent isn't invisible for weeks.)*
  5. **Today's edits, deletes, write-offs, or month unlocks** (count of today's `audit_log` updates/deletes on `daily_entries`/`agent_payments`/`expenses` + `write_offs` + `month_locks` deletes, or unread `priority = 'high'` notifications) → `/history`. *(Lets the owner spot an accidental or unauthorized cancellation the same afternoon.)*
  6. **Backup overdue (primary owner only, ≥7 days or never)** → jumps to `BackupCard` / triggers backup. *(Restores `SPEC.md:47` prominence without taking space when backup is current.)*
- **Role boundary:** Primary owner sees all 6; `co_owner` / `manager` see items 1–5 (no backup item); `staff` sees none (enforced server-side by RLS/RPC gate).

### Rank 2 (HIGH) — Factory-Wide Receivable (`စုစုပေါင်း ရရန်ကျန်ငွေ`) + Overdue Cue
- **Why it matters:** Today's numbers look healthy even while cumulative agent debt quietly grows. Showing total receivable (with a subtle `ရက် ၆၀ ကျော်: X` sub-caption if > 0) as a single tappable tile → `/collections` gives the owner an instant pulse on working capital every time he opens the app.
- **Note:** Formula must match `send_daily_digest()` (`0058:147-160`: entries − payments − write-offs + damage charges, across all agents) so Home and the 18:30 Digest never disagree by 1 kyat.

### Rank 3 (HIGH) — Per-Employee Cash Reconciliation & Handover Status
- **Why it matters:** Reconciling who holds how much cash at 5–7 PM is one of the highest-loss operational moments in a cash water business. Fixing `created_by` → `coalesce(received_by, created_by)`, showing **combined cash (`လက်ခံငွေ စုစုပေါင်း`)**, and attaching each employee's **`cash_handovers` status badge** (`မအပ်ရသေး` / `ကိုက်ညီ` / `လို` / `ပို`) with 1 tap → `/handover` closes the gap between Home and Handover.

### Rank 4 (MEDIUM) — Cash vs. Digital (`ငွေသား` vs `KBZPay/WavePay/ဘဏ်`) Sub-Line on Today's Receipts
- **Why it matters:** When counting banknotes in the factory drawer at closing time, an owner whose `လက်ခံငွေ စုစုပေါင်း` includes 250,000 MMK of KBZPay transfers thinks the drawer is 250,000 MMK short until he digs into `/payments` or `/collections`. Selecting `method` on `agent_payments` (a 1-column addition) lets Home show `ငွေသား X · ဘဏ်/Pay Y` right under total receipts.

### Rank 5 (MEDIUM) — Previous-Month Unlock Prompt & Local Offline-Queue Warning
- **Why it matters:**
  - Days 1–7 of a new month: if the previous month is not yet in `month_locks`, a gentle reminder inside `MonthLockCard` (or the Attention strip) prevents months from staying accidentally editable.
  - Local device offline queue (`src/lib/offlineQueue.ts`): if `getQueue().length > 0`, a small banner on Home linking to `/entries` prevents an owner or staff member from forgetting an unsynced delivery after regaining signal.

---

## 4. IMPROVE — Layout, Wording, Numbers, Tap Distance & Visual Priority

| # | Area & Current Evidence | What Changes | Why It Is Better | What It Risks Breaking |
|---|---|---|---|---|
| 1 | **Burmese spelling (`HomePage.tsx:350, 353, 358, 361`; `AgentHome` `:742, 743, 760, 768`)** | Change `ပို့ဘူး` / `ဘူး` / `ဘူးခွံပြန်` → `ပို့ဗူး` / `ဗူး` / `ဗူးခွံပြန်` | Matches project-wide canonical word **`ဗူး`** (already used in `BottleStockSummaryCard` right above it). | Must update `src/lib/i18nDict.ts` in the same commit so English dictionary translation still matches. |
| 2 | **9 equal-weight StatCards competing for attention (`HomePage.tsx:340-384`)** | Group into 2 clear visual bands: **Money** (`ကျသင့်ငွေ`, `လက်ခံငွေ စုစုပေါင်း` with cash/digital sub-line, `အသုံးစရိတ်`, `အသားတင် ငွေ` + `စုစုပေါင်း ရရန်ကျန်ငွေ`) and **Bottles** (`ပို့ဗူး` with delivery-trip count in `sub`, `ဗူးခွံပြန်` with bottle-only count in `sub`). Drop standalone `ပို့ဆောင်မှု အရေအတွက်` tile. | Cuts vertical scroll by ~1 row on phones, stops bottle-only pickups from inflating delivery trip count, and creates clear visual hierarchy without any glassmorphism or color-theme change. | Staff view also uses `Dashboard`: verify `canSeeExpenses = false` grid stays symmetrical (2-column phone / 3-column tablet) without orphan gaps! |
| 3 | **One tap too far for key checks (`HomePage.tsx:341-383, 403-488`)** | Make key tiles tap-through links: `အသုံးစရိတ်` → `/expenses`, `ကြွေးကောက်ငွေ` → `/payments`, `ပို့ဗူး` → `/entries`, receivable → `/collections`, employee card header/CTA → `/handover`. | Cuts 1–2 taps (no opening "More" sheet just to inspect today's expenses or handovers). | Ensure `StatCard` link variant preserves `>=44px` tap target, focus ring, and subtle `→` cue; keep `Staff` from seeing OM-only links (`/expenses`, `/handover`, `/collections`). |
| 4 | **Ambiguous labels (`HomePage.tsx:378, 441, 464, 52, 100`)** | (a) Rename `empRows` `ကျန်ကြွေး` → `ဒီနေ့ ကြွေးကျန်`. (b) Clarify `အသားတင် ငွေ` sub-text (`လက်ခံငွေ − အသုံးစရိတ်`) and show a note if close-out auto-expenses are included today. (c) Rename monthly Excel/CSV success text (`:52`) from `'လစဉ် backup'` to `'လစဉ် မှတ်တမ်း'`. | Eliminates confusion between daily unpaid delivery balance vs lifetime debt, between drawer cash vs accounting net, and between Excel exports vs restore backups. | Add all new strings to `src/lib/i18nDict.ts` in the same commit. |
| 5 | **Freshness & error honesty (`HomePage.tsx:208, 243-245, 272-278, 892-906`)** | Show compact 12-hour AM/PM `နောက်ဆုံးအသစ်တင်ချိန်` + tap-to-refresh icon in `နေ့စဉ် မြင်ကွင်း` header; pause 30s timer when tab is hidden; refresh on `visibilitychange` / `focus`; auto-advance `date` at midnight Yangon if user hasn't picked a past date; never show `0 ကျပ်` tiles on initial-load error or hide `BottleStockSummaryCard` silently. | Owner always knows whether numbers are fresh or failed; saves phone battery and database queries in background tabs. | Track `followingToday` carefully so an owner inspecting yesterday's numbers isn't unexpectedly jumped back to today on focus. |
| 6 | **Future-date guard on pickers (`HomePage.tsx:102-107, 330`)** | Add `max={todayYangon()}` on Dashboard date input and `max={todayYangon().slice(0, 7)}` on `BackupCard` monthly export input. | Prevents picking future dates/months that return misleading zero screens or empty Excel files. | None (migration `0059` OA-7A already blocks future-dated records in DB). |
| 7 | **Canonical role gate (`HomePage.tsx:972`)** | Replace `role === 'owner'` with `isPrimaryOwner` from `useAuth()`. | Consistent with `MonthLockCard`, `UsersPage`, `InventoryPage`, and Pack 1 (`0058` OA-10). | None (`isPrimaryOwner` is identical for active primary owner and safer if inactive). |

---

## 5. PERFORMANCE — Query Inventory & Multi-Year Scaling Analysis

### 5.1 What Owner Home Fires Today

**On initial mount of `/` (Primary Owner):**

| # | Component | Query / RPC | `file:line` | Frequency |
|---|---|---|---|---|
| 1 | `AuthContext` | `profiles` (own row) | `src/context/AuthContext.tsx:68-72` | Once per session |
| 2 | `App.tsx` | `app_settings` (`key = 'factory_name'`) | `src/App.tsx:42-46` | Once on shell mount |
| 3 | `NotificationBell` | `notifications` (latest 30) | `src/components/NotificationBell.tsx:88-92` | Mount + Realtime + focus + **every 30s** |
| 4 | `NotificationBell` | `notifications` (unread `count=exact`) | `src/components/NotificationBell.tsx:93-96` | Mount + Realtime + focus + **every 30s** |
| 5 | `BottleStockSummaryCard` | `rpc('bottle_stock_summary')` | `src/pages/HomePage.tsx:892` | Mount only (stale after) |
| 6 | `Dashboard` | `daily_entries` (`entry_date = d`, paginated 1000) | `src/pages/HomePage.tsx:225` | Mount + date change + **every 30s** |
| 7 | `Dashboard` | `agent_payments` (`payment_date = d`, paginated 1000) | `src/pages/HomePage.tsx:226` | Mount + date change + **every 30s** |
| 8 | `Dashboard` | `expenses` (`expense_date = d`, paginated 1000) | `src/pages/HomePage.tsx:228` | Mount + date change + **every 30s** |
| 9 | `Dashboard` | `profiles` (all rows) | `src/pages/HomePage.tsx:230` | Mount + date change + **every 30s** |
| 10 | `Dashboard` | `app_settings` (`key = 'refresh_seconds'`) | `src/pages/HomePage.tsx:256-260` | Mount of HomePage |
| 11 | `BackupCard` | `app_settings` (`key = 'last_backup_at'`) | `src/lib/backup.ts:129-133` | Mount of HomePage |
| 12 | `MonthLockCard` | `month_locks` (all rows) | `src/components/MonthLockCard.tsx:45-48` | Mount of HomePage |

**Observations:**
- **11–12 HTTP requests on first open** (including **3 separate round-trips to `app_settings`** for `factory_name`, `refresh_seconds`, and `last_backup_at`!).
- **6 queries every 30 seconds** (`daily_entries`, `agent_payments`, `expenses`, `profiles`, + 2 `notifications` queries), even when the tab is hidden or when viewing a locked past date from 2 years ago!

### 5.2 Multi-Year Scaling Landmines (Will Slow Down at Real Volume)

#### Landmine 1 (CRITICAL) — Full Sequential Scans on `daily_entries` & `agent_payments` Every 30 Seconds
- **Evidence:** Exhaustive `CREATE INDEX` audit across migrations `0001`–`0059` shows ONLY:
  - `daily_entries_agent_date_idx on daily_entries (agent_id, entry_date desc)` (`0001_schema.sql:171`)
  - `agent_payments_agent_date_idx on agent_payments (agent_id, payment_date desc)` (`0001_schema.sql:172`)
  - `expenses_date_idx on expenses (expense_date desc)` (`0001_schema.sql:173` — has a date-leading index!)
- **Problem:** Because `agent_id` is the leading column of both indexes, `HomePage.tsx:225-226` (`WHERE entry_date = $1 ORDER BY created_at` and `WHERE payment_date = $1 ORDER BY created_at`) **cannot use an index range scan** — Postgres must do a full sequential scan of ALL historical `daily_entries` and ALL historical `agent_payments` **every 30 seconds for every open owner/co-owner/staff phone**!
- *(Also minor correctness risk at `HomePage.tsx:196`: `fetchDay` paginates with `.order('created_at', { ascending: true })` without an `id` tiebreaker, unlike `DataQualityPage.tsx:70`.)*
- **Fix:** Add two B-tree indexes in a migration:
  - `CREATE INDEX daily_entries_date_created_idx ON public.daily_entries (entry_date DESC, created_at ASC, id ASC);`
  - `CREATE INDEX agent_payments_date_created_idx ON public.agent_payments (payment_date DESC, created_at ASC, id ASC);`
  *(These also speed up `HandoverPage`, `EntriesPage`, `PaymentsPage`, `ReportsPage` Daily Brief, and `send_daily_digest()`!)*

#### Landmine 2 (CRITICAL) — `bottle_stock_summary()` N+1 Scalar Loops + Unindexed `daily_entries.created_at` Scan
- **Evidence (`supabase/migrations/0053_bottle_stock.sql:610-650`):**
  - Line `612`: `select coalesce(sum(public.agent_held(a.id)), 0) from public.agents a` executes `agent_held(a.id)` — which runs **4 separate subqueries** (`daily_entries`, `agent_damage_charges`, `agent_settlements`, `fleet_events`, `0053:168-198`) — once for **every** agent (active, paused, and closed).
  - Lines `645` & `649`: Calls `public.agent_held(a.id)` **twice more** per paused agent inside the `v_paused` subquery.
  - Lines `631-633`: `from public.daily_entries e where e.agent_id is not null and e.created_at > v_last.counted_at` — **no index exists on `daily_entries(created_at)`**, forcing a full sequential scan of the entire multi-year `daily_entries` table on every Home load!
- **Fix:**
  1. Rewrite `bottle_stock_summary()` internally using single-pass `GROUP BY agent_id` CTEs (identical formula to `agent_held()`, zero N+1 loops).
  2. Add an index on `daily_entries (created_at DESC)` (or bound the `since_count` query with `entry_date >= (v_last.counted_at at time zone 'Asia/Yangon')::date - 1` using the new `entry_date` index).
- **❓ Unverified:** Exact live runtime of `bottle_stock_summary()` on the owner's Supabase database could not be measured from this VM.

#### Landmine 3 (MODERATE) — Redundant Polling & Client-Side Aggregation (and Guardrails for New Signals)
- **Evidence:**
  - `HomePage.tsx:230` re-fetches all `profiles` every 30s (static metadata).
  - `HomePage.tsx:274-276` polls even when `document.visibilityState === 'hidden'` and even when `date !== todayYangon()`.
  - **Crucial guardrail when adding Section 3 signals:**
    - **NEVER** call `data_quality_scan()` on Home — `DataQualityPage.tsx:21, 100` confirms it scans full history and can emit 10k+ issues.
    - **NEVER** put `agent_bottle_monitor()` inside the 30-second interval — even after `0057`'s `ROWS 1` optimization it takes `~240ms` on 12.5k entries (`docs/reports/agent-monitor-silence-v1-1-build-2026-11-29.md:52-59`) and scans per-agent history. Call it **at most once on Home mount** (or via a lightweight summary path / manual refresh).
    - **Best long-term pattern:** Consolidate Dashboard's 4 per-day queries + handover status + total receivable + lightweight today-only attention counts into **one server-side RPC** (`owner_home_summary(p_date date)` or `dashboard_day_summary(p_date date)` respecting RLS/role gates) backed by the new date indexes. That drops the 30-second refresh from 4 paginated table downloads to **1 sub-10ms JSON response**!

#### Landmine 4 (LOW–MODERATE, Long-Term) — `BackupCard` Full-DB JSON Export in Phone Browser RAM
- **Evidence (`src/lib/backup.ts:65-113`):** Sequentially downloads all 27 tables (including all historical `audit_log` rows) into browser memory and runs `JSON.stringify(payload, null, 2)`. Already warned at `HomePage.tsx:97`, and `SPEC.md:52` notes archiving old `audit_log` years later if needed. At 3+ years of volume, pretty-printing (`null, 2`) adds ~30–40% memory/size overhead on low-RAM phones — compact `JSON.stringify(payload)` is an easy future win.

---

## 6. Ranked Top-5 Change List (Impact vs. Effort)

| Rank | Change | Impact | Effort | Key Files / DB Touch |
|---|---|---|---|---|
| **1** | **Add date-leading indexes + fix `bottle_stock_summary()` N+1 & `created_at` scan** (`daily_entries(entry_date, created_at, id)`, `agent_payments(payment_date, created_at, id)`, set-based `bottle_stock_summary()`). | **Very High** (protects every page + Home 30s refresh at multi-year scale) | **Small–Medium** (1 focused migration + benchmark) | New migration + `apply_all.sql` |
| **2** | **Fix per-employee cash attribution (`received_by ?? created_by`) + combined cash + `cash_handovers` status badge + rename `ကျန်ကြွေး` → `ဒီနေ့ ကြွေးကျန်`.** | **Very High** (eliminates active Home vs Handover/Digest cash discrepancy; catches evening shortages) | **Small–Medium** (UI + handover fetch + i18n) | `HomePage.tsx`, `i18nDict.ts` |
| **3** | **Add conditional top "Needs Attention" strip (`အာရုံစိုက်ရန်`)** covering: unhanded cash today, open disputes, bottle stock discrepancy/stale reason, Monitor RED/URGENT-Silence count (mount-only), today's edits/deletes/write-offs, and overdue backup (primary owner only). | **Very High** (turns Home into a real mistake-catcher before midnight Yangon; restores `SPEC.md:47` backup prominence) | **Medium** (1 compact summary RPC + 1 Home component + i18n) | New RPC migration, `HomePage.tsx`, `i18nDict.ts` |
| **4** | **Fix silent errors, freshness lifecycle, terminology & pickers:** never vanish `BottleStockSummaryCard` or fake "never backed up" on error; pause 30s timer when hidden/past-date + `visibilitychange` refresh + midnight rollover; `ဘူး` → `ဗူး`; separate bottle-only pickups from delivery trips; `max={todayYangon()}` on date/month pickers; `isPrimaryOwner`. | **High** (removes 7 real UX/trust traps with zero schema risk) | **Small** (frontend-only + unit tests + i18n) | `HomePage.tsx`, `MonthLockCard.tsx`, `backup.ts`, `i18nDict.ts` |
| **5** | **Add Factory Total Receivable tile + Cash/Digital receipt sub-line + tappable StatCards** (tap `အသုံးစရိတ်` → `/expenses`, receivable → `/collections`, etc., and regroup 9 flat tiles into clear Money vs Bottles hierarchy). | **High** (answers top midday & drawer-closing questions in 0–1 taps) | **Medium** (pairs cleanly with Rank 3's summary RPC) | `HomePage.tsx`, `ui.tsx`, `i18nDict.ts` |

---

## 7. Unverified Items From Code Alone (`❓`)

- ❓ **Live database row counts and actual query latencies** on the owner's Supabase Free project (no live DB access).
- ❓ **Actual rendered phone layout, Burmese font wrapping, and scroll height** on the owner's physical phone (no live browser/device session).
- ❓ **Actual `app_settings` (`refresh_seconds`, `last_backup_at`) and `notify_prefs`** configured in production.
- ❓ **Live execution time of `bottle_stock_summary()`** under real data volume (only `agent_bottle_monitor()` was benchmarked on a 12.5k-row VM dataset in `0057`).
- ❓ **Real-world operational mix** (how frequently `received_by <> created_by`, bottle-only pickups, KBZPay/WavePay payments, and same-day edits occur at the factory).

---

## ပိုင်ရှင်အတွက် အကျဉ်းချုပ် (၁ မိနစ် ဖတ်ရန်)

လက်ရှိ **ပင်မ (Home)** စာမျက်နှာသည် နေ့စဉ် ရေပို့ဗူးနှင့် ငွေဝင်/အသုံးစရိတ် အခြေခံဂဏန်းများကို မှန်မှန်ကန်ကန် ပြပေးနိုင်သော်လည်း **“လူမှားရင် စနစ်က ချက်ချင်းဖမ်းပေးရမယ်”** ဆိုသည့် စံနှုန်းနှင့် ယှဉ်လျှင် အရေးကြီးသော ဟာကွက် (၄) ခု တွေ့ရပါသည် —

၁။ **ဝန်ထမ်းအလိုက် ငွေစာရင်း ကွဲလွဲမှု:** ပင်မစာမျက်နှာက ငွေကို **စာရင်းရိုက်သူ (`created_by`)** နာမည်အောက်တွင် ပြနေပြီး၊ ငွေလွှဲအပ်စာမျက်နှာနှင့် ညနေ ၆:၃၀ အကျဉ်းချုပ်က **တကယ်ငွေကိုင်သူ (`received_by`)** နာမည်အောက်တွင် တွက်ပါသည်။ တစ်ယောက်က ငွေယူပြီး နောက်တစ်ယောက်က စာရင်းသွင်းပေးသည့်အခါ ဂဏန်းလွဲနိုင်ပြီး ငွေအပ်ပြီး/မအပ်ရသေးကိုလည်း ပင်မမှာ မမြင်ရပါ။
၂။ **အရေးကြီးသတိပေးချက်များ ပင်မမှာ မပေါ်ခြင်း:** ဖြေရှင်းရန်ကျန်နေသော အငြင်းပွားမှုများ၊ ညနေ ငွေမအပ်ရသေးသူများ၊ ဗူးစောင့်ကြည့်စနစ် (Monitor) မှ အနီရောင်/ရေမယူ/ဗူးမအပ် သတိပေးချက်များ၊ ယနေ့ ပြင်/ဖျက်မှုများ၊ စုစုပေါင်း ရရန်ကျန်ကြွေးနှင့် Backup နောက်ကျသတိပေးချက် (အောက်ဆုံးမှာ ပုန်းနေ) တို့ကို ပင်မဖွင့်လိုက်ရုံနှင့် တန်းမမြင်ရသဖြင့် ညသန်းခေါင်ကျော်သွားမှ အမှားသိရနိုင်ခြေ ရှိပါသည်။
၃။ **Error ဖြစ်လျှင် တိတ်တဆိတ် ပျောက်/မှားပြခြင်း နှင့် စကားလုံးအမှား:** အင်တာနက်ခဏပြတ်လျှင် ဗူးလက်ကျန်ကတ် ပျောက်သွားခြင်း၊ Backup ကို “တစ်ခါမှ မလုပ်ရသေး” ဟု မှားပြခြင်းများ ရှိနေပြီး၊ နေ့စဉ်မြင်ကွင်းထဲတွင် “ဗူး” အစား “ဘူး” ဟု ရောနေပါသည်။
၄။ **ဒေတာများလာလျှင် နှေးလာမည့် အန္တရာယ်:** `daily_entries` နှင့် `agent_payments` တွင် ရက်စွဲအလိုက် Index မပါသေးဘဲ စက္ကန့် ၃၀ တစ်ခါ ပြန်ဖတ်နေခြင်း၊ `bottle_stock_summary()` သည် ကိုယ်စားလှယ်တစ်ဦးချင်းစီအလိုက် ထပ်ခါတလဲလဲ တွက်နေခြင်းတို့ကြောင့် နှစ်ချီဒေတာများလာလျှင် စာမျက်နှာ နှေးလာပါမည်။

**အကြံပြုချက်:** အပေါ်ဆုံးတွင် ပြဿနာရှိမှသာ ပေါ်မည့် ကျစ်လျစ်သော **“အာရုံစိုက်ရန်”** ဘားတစ်ခု ထည့်ပြီး၊ ဝန်ထမ်းငွေကို `received_by` + ငွေအပ်အခြေအနေနှင့် ကိုက်အောင်ပြင်ကာ၊ ရက်စွဲ Index များနှင့် `bottle_stock_summary()` ကိုပါ တစ်ခါတည်း မြန်အောင် ပြင်လိုက်လျှင် ပင်မစာမျက်နှာသည် ဖုန်းဖွင့်လိုက်သည်နှင့် စက်ရုံတစ်ခုလုံး၏ အခြေအနေကို ၅ စက္ကန့်အတွင်း မြင်နိုင်သော အားကိုးရသည့် စာမျက်နှာ ဖြစ်လာပါမည်။
