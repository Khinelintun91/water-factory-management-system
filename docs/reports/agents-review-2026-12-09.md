# Independent Review — Agents Pages (`ကိုယ်စားလှယ်များ`, `အသေးစိတ်`, `စာရင်းပိတ်ခြင်း`)

- **Date:** 2026-12-09
- **Base:** `main` @ `a15a030` (`a15a0304c8075bd7ba3964788e10840fca8e01aa`, migrations `0001`–`0064`)
- **Branch:** `docs/agents-review-2026-12-09` (docs-only review; zero code changes, no code PR)
- **Scope:** `src/pages/AgentsPage.tsx` (`/agents`), `src/pages/AgentDetailPage.tsx` (`/agents/:id`), `src/pages/CloseoutPage.tsx` (`/closeout/:id`) + `src/lib/closeoutGuard.ts`; bounded `src/pages/MyPage.tsx` check (`my_card_tier()` parity & agent RLS isolation only). All DB objects traced at their **latest** definitions in `supabase/apply_all.sql` (`0001`–`0064`).
- **Constraints:** `SPEC.md` wins. The wallet-stack design and top add-agent form placement are owner-approved decisions (judged on behaviour only, not layout redesign). Live-DB / real-phone checks are marked **❓ for Muse**. No fix designs proposed here — defects and severities only.

---

## Executive Snapshot: Staff-Role Audit, `MyPage` Boundary, & Fix Pack E/F Compatibility

### Staff Role on `/agents` (`App.tsx:320-325`)
1. **`agent_contacts` phone isolation (SPEC Rule 2) — CONFIRMED ENFORCED IN DB:** `contacts_select` (`0002_rls.sql:61-62`) allows `is_owner_manager() or agent_id = app_agent_id()`. Staff receive `0` rows from `supabase.from('agent_contacts').select('agent_id, phone')` (`AgentsPage.tsx:132`) and see `ဖုန်း: —` (`AgentsPage.tsx:417`). No leak.
2. **`collections_summary()` called unconditionally for Staff — DEFECT (A7):** `AgentsPage.tsx:134` calls `supabase.rpc('collections_summary')` for every viewer including `staff`. `collections_summary()` (`0064_payments_fix_pack_f.sql:95-98`) enforces `is_owner_manager()` and raises `42501` (`forbidden`). Because `load()` discards `{ error }`, `salesByAgent` stays empty (`0` for all agents) and **every agent's wallet card renders black** for staff (wrong tier), while firing a failing HTTP RPC on every page load.
3. **Write restrictions across the 3 pages — CONFIRMED ENFORCED IN DB (with route/UI parity):**
   - `/agents/:id` and `/closeout/:id` are route-guarded to `['owner', 'manager']` (`App.tsx:328-341`).
   - DB RLS enforces `is_owner_manager()` on `agents` INSERT/UPDATE (`0002:49-52`), `agent_contacts` INSERT/UPDATE (`0002:63-67`), `agent_deposits` INSERT/UPDATE/DELETE (`0006:191-196`), `write_offs` INSERT/UPDATE/DELETE (`0006:200-205`), and `finalize_closeout()` (`0058:1262`).
   - Primary-owner-only writes are DB-enforced on `agent_damage_charges` INSERT/DELETE (`0042:177-180`), `profiles` UPDATE (`0002:37-38` + `0058:918-933`), `hard_delete_agent()` (`0058:1013`), and missing-bottle `finalize_closeout()` (`0058:1289`).

### `MyPage.tsx` Bounded Check (`my_card_tier()` Parity & Agent RLS Isolation)
- **Tier parity — CONFIRMED MATCH:** `public.my_card_tier()` (`0040_card_tier_thresholds.sql:28-58`) reads only `auth.uid()`'s active `profiles.agent_id`, sums `daily_entries.amount` for that agent alone, and applies the exact fixed thresholds (`>= 20,000,000` gold, `>= 10,000,000` white, else black) matching `cardTierForSales()` (`src/lib/cardFace.ts:51-62`). `MyPage.tsx:238` overrides closed agents to `'black'`, matching `AgentsPage.tsx:346` and `CollectionsPage.tsx:506`.
- **Agent RLS isolation — CONFIRMED:** `agents_select`, `contacts_select`, `entries_select`, `payments_select`, `deposits_select`, `writeoffs_select`, `damage_charges_select`, `agent_outstanding()`, `agent_detail_stats()`, and `my_card_tier()` all restrict `agent` role callers strictly to `app_agent_id()`. (`agent_settlements` has OM-only `settlements_select`, so an agent cannot view another agent's settlement either.)
- *(Out-of-scope footnote: `MyPage.tsx:420` still has the `ကျန်ကြွေ` typo noted for a future MyPage review.)*

### Fix Pack E / F Neighbour Compatibility
- **`agent_held_totals()` (`0063`, set-based):** Same `(agent_id, held)` return signature and `is_staff_plus()` gate → `AgentsPage.tsx:133, 145` works cleanly for OM and staff.
- **`collections_summary()` (`0064`, set-based + `damage_charges` column):** `AgentsPage.tsx:134, 141` reads `agent_id` and `sales` → no breakage for OM from the extra column (but `AgentsPage` still wastes an N+1 `agent_outstanding()` loop instead of using `collections_summary().outstanding` — see **A7**).
- **`agent_payments.pair_id` / `client_request_id` (`0064`):** Read queries on `AgentDetailPage.tsx:154` and `CloseoutPage.tsx:188` are unaffected, but `CloseoutPage.tsx:262` bypasses `create_standalone_payment()` entirely (see **A8**).

---

## Detailed Findings by Question (Q1–Q7)

### 1. Correctness

- **A1 (HIGH) — Overpaid / advance-credit balance (`outstanding < 0`) is silently orphaned and never refunded at closeout.**
  - *Evidence:* `CloseoutPage.tsx:340` (`const step2Done = outstanding <= 0`), `CloseoutPage.tsx:433-437`, `supabase/migrations/0058_pre_pilot_hardening.sql:1280` (`if agent_outstanding(p_agent) > 0`), `0058:1305-1315`.
  - *Failing scenario:* An agent has `-50,000 MMK` advance credit (`agent_outstanding = -50,000`), 10 held bottles, and 10 deposit bottles @ 3,000 MMK (`30,000 MMK`). On `/closeout/:id`, Step 2 immediately shows `✅ ကြွေးရှင်းပြီးပါပြီ` alongside `ရရန်ကျန်: -50,000 ကျပ်`. `finalize_closeout()` calculates `net_refund = 30,000` (bottle deposit only), ignores the `50,000 MMK` advance credit, closes the agent (`closed_at = now()`), and leaves `agent_outstanding()` at `-50,000` forever. `MyPage.tsx:237` zeroes closed balances (so the agent's screen shows 0), while `CollectionsPage` and `home_attention_counts().total_receivable` (`0058:147-160`, `0062`) still carry the ghost `-50,000` forever.
  - *❓ for Muse:* Check live DB for any open agents with `agent_outstanding(id) < 0` or already-closed agents carrying non-zero `agent_outstanding(id)`.

- **A2 (HIGH) — Negative `agent_held(p_agent)` permanently deadlocks `finalize_closeout()`.**
  - *Evidence:* `supabase/migrations/0058_pre_pilot_hardening.sql:1272, 1277-1279` (`if p_returned is null or p_returned < 0 or p_returned > v_held then raise exception 'bad_returned...'`), `CloseoutPage.tsx:224, 246-250`.
  - *Failing scenario:* Because over-return on `EntriesPage` is warn-only (no DB lower bound), an agent can legitimately reach `agent_held = -2`. On `/closeout/:id`, `returned` pre-fills to `"-2"`, `returnedValid` is `false` (`returnedNum >= 0 && returnedNum <= -2` is impossible), and calling `finalize_closeout()` directly fails for every possible integer `p_returned`. The agent can never be closed out without recording a fake delivery or DB intervention.
  - *❓ for Muse:* Check live DB for any open agent with `agent_held(id) < 0`.

- **A5 (HIGH) — Non-atomic 4-step agent create (`AgentsPage.tsx:192-274`) leaves unrepairable partial records and allows duplicate-submit.**
  - *Evidence:* `AgentsPage.tsx:196-253` (4 separate sequential writes: `agents` → `agent_contacts` → `agent_deposits` → `profiles`), `AgentsPage.tsx:223, 240, 251` (`setMsg` overwrites earlier partial-failure errors), `AgentsPage.tsx:261-271` (clears the entire form regardless of partial failure), no `busy` state guard on `onAdd`.
  - *Failing scenario:* Owner fills out name, phone, opening deposit (20 bottles × 3,000), and links an agent login, then taps `ထည့်ရန်` on a shaky connection. Step 1 (`agents`) succeeds; step 2 (`agent_contacts`) fails with a network error and step 4 (`profiles`) fails. Only step 4's error shows (`setMsg` overwrote step 2's), the form resets, and the created agent now has no phone number and no login link — **neither of which can be added afterwards anywhere in the Agents UI**. Separately, tapping `ထည့်ရန်` twice quickly when `code` is blank creates two identical agents.

- **A9 (MED-HIGH) — Silent error masking across all three pages renders plausible-looking zeroes or wrong totals.**
  - *Evidence:*
    - `AgentsPage.tsx:120-167`: zero `.error` checks on all 4+N queries (`agents`, `agent_contacts`, `agent_held_totals`, `collections_summary`, `agent_outstanding`). Any failure silently shows `0 ဗူး`, `0 ကျပ်`, `—` phone, or `မရှိသေးပါ` with no retry button.
    - `AgentDetailPage.tsx:139-208`: zero `.error` checks on 10 of 11 queries. If `agent_outstanding` fails, `outstanding` silently shows `0 ကျပ်` (`line 192`). If `agent_detail_stats` fails, `stats` (`lines 228-237`) silently falls back to reducing over `entries` and `payments` that were fetched with **`.limit(50)`** (`lines 151, 157`) — grossly understating lifetime sales, collected cash, and held bottles (and ignoring `agent_settlements` and `fleet_events` waivers!).
    - `CloseoutPage.tsx:180-228`: zero `.error` checks on all 6 queries. If `agent_outstanding` errors, `outstanding` becomes `0`, falsely marking Step 2 complete and unlocking Steps 3–4; if `agent_detail_stats` errors, `held` becomes `0` and pre-fills `returned = '0'`, hiding missing-bottle forfeiture in the preview.

- **A10 (MEDIUM) — Closeout edge cases: zero-bottle/zero-deposit agents blocked by `bad_price`, stale `initialized` prefill, and trip-only entry debt display on `AgentDetailPage`.**
  - *Evidence:* `supabase/migrations/0058_pre_pilot_hardening.sql:1283-1285`, `CloseoutPage.tsx:221-227, 251`, `src/lib/closeoutGuard.ts:25`, `AgentDetailPage.tsx:468-469`.
  - *Failing scenario:* (a) An agent with `0` held bottles and `0` deposit bottles (`deposit_per_bottle = 0`) cannot be closed out unless the owner types a dummy positive price in `ယနေ့ အပေါင် ပေါက်ဈေး` (both `canFinalize` and `finalize_closeout()` reject `price <= 0`). (b) On `CloseoutPage`, `initialized.current` latches on the first `load()` — if a delivery or damage charge happens before finalize or `agent_detail_stats` initially failed, `returned` stays stale. (c) On `AgentDetailPage.tsx:468-469`, each entry row displays `ကျန်ကြွေး = r.amount - r.amount_collected` without linked `source_entry_id` visit payments or trip-scoped wording (`ဒီခရီး ကျန်ကြွေး`).

- **A11 (MEDIUM) — `AgentDetailPage` stat grid omits write-offs & damage totals, and the `ကြွေးဟောင်းကောက်ငွေ` section silently truncates at 50 total payments.**
  - *Evidence:* `AgentDetailPage.tsx:152-157, 362-372, 498-519`.
  - *Failing scenario:* (a) An agent has `sales = 1,000,000`, `collected = 900,000`, `write_offs = 50,000`, `damage_charges = 120,000` → `outstanding = 170,000`. The 6 top stat cards show `1,000,000` sales, `900,000` collected, and `170,000` receivable with no write-off or damage card — making the math look broken (`1,000,000 - 900,000 ≠ 170,000`) until the user scrolls to the bottom cards. (b) `ကြွေးဟောင်းကောက်ငွေ မှတ်တမ်း` (`line 499`, no "(နောက်ဆုံး ၅၀)" label) filters the 50-row `payments` slice (`line 501-502`); if an agent's last 50 payments were `regular`, this section falsely states `ကြွေးဟောင်းကောက်ငွေ မှတ်တမ်း မရှိပါ`.

---

### 2. Human-Error Protection

- **A3 (HIGH) — Account link on create has zero confirmation despite being permanently irreversible in DB (`profile_agent_link_immutable`), and no post-create link UI exists.**
  - *Evidence:* `AgentsPage.tsx:244-253, 581-596`, `supabase/migrations/0058_pre_pilot_hardening.sql:918-933`, `AgentDetailPage.tsx` (no link UI anywhere).
  - *Failing scenario:* Owner selects the wrong unlinked login account in `ချိတ်ဆက်မည့် အကောင့်` on create and taps `ထည့်ရန်`. There is no confirmation showing which login will be permanently bound to which agent. `profiles.agent_id` is written immediately and `0058` blocks any later unlink or re-link (`profile_agent_link_immutable`). The wrong user now sees this agent's records, and the only recovery is deactivating the login and creating a fresh account. Conversely, if the owner creates the agent first and the login later (or step 4 fails), `AgentDetailPage` has no UI to link the account.
  - *❓ for Muse:* Check live DB for any unlinked `role = 'agent'` profiles (`agent_id IS NULL`).

- **A4 (HIGH) — `InlineNumber` on `AgentsPage` saves `default_unit_price`, `deposit_per_bottle`, and `credit_limit` silently on blur with zero confirmation or feedback.**
  - *Evidence:* `AgentsPage.tsx:37-61` (`onBlur={() => { const v = parseMoneyInt(draft); ... if (v !== value) onSave(v) }}`), `AgentsPage.tsx:284-299, 454-478`.
  - *Failing scenario:* Owner opens a card on a phone, accidentally taps `ဈေးနှုန်း/ဗူး` (1,000 MMK) while scrolling, types or deletes one digit (`100` or `10,000`), and taps outside to close the keyboard. `onBlur` silently updates `agents.default_unit_price` with no confirmation, no toast (`setOkMsg` is never called in `saveField`), and no undo. Every subsequent delivery entry snapshots the wrong price server-side. Worse, clearing `deposit_per_bottle` to `0` silently turns off deposit-limit protection for that agent.

- **A8 (MED-HIGH) — One-tap money-moving writes with zero confirmation and zero `busy` lock across `AgentDetailPage`, `CloseoutPage`, and `AgentsPage`; `CloseoutPage` payment bypasses `create_standalone_payment()`.**
  - *Evidence:*
    - `AgentDetailPage.tsx:249-331` (`onAddDeposit`, `onAddWriteOff`, `onAddCharge` — no confirm dialog, no `busy` disable; double-tap inserts duplicate rows; write-off has no destructive confirm unlike the old app).
    - `AgentDetailPage.tsx:333-356` (`onDeleteCharge`, `onHardDelete` — no `busy` disable on confirm buttons).
    - `CloseoutPage.tsx:258-297` (`onAddPayment`, `onAddWriteOff` — no confirm, no `busy` disable).
    - `CloseoutPage.tsx:262-267`: `onAddPayment` inserts directly into `agent_payments` without `create_standalone_payment()`, omitting `kind` (defaults to `'regular'` per `0016_live_parity_schema.sql:17`, mislabelling final debt clearance as `'regular'`/`ပိုပေးထားငွေ` in Collections ledger!), omitting `received_by`, omitting `method` picker (hard-defaults `'cash'`), and omitting `client_request_id` idempotency.
    - `AgentsPage.tsx:276-282, 421-425`: `toggleActive` pauses/resumes an agent on a single tap with no confirmation, no `busy` guard, and uses the ambiguous label `ပိတ်` (same verb as permanent closeout).
    - `CloseoutPage.tsx:588-633`: The closeout confirmation box names bottles and refund figures, **but does NOT repeat the agent's name** inside the confirmation box (high risk if the owner navigated to the wrong agent).

---

### 3. Rules Enforcement (Lifecycle: Pause vs. Close vs. Archive)

- **A6 (HIGH) — Key closed/archived/non-negative agent guards are UI-only, not DB-enforced.**
  - *Evidence:*
    - **Closed/archived `agents` row mutation:** `agents_update` RLS (`0002:51-52`) allows OM to update any column on any agent; `guard_agent_close_columns` (`0031:41-63`) only locks `closed_at`/`closed_by`, and `guard_agent_archive_columns` (`0032:62-84`) only locks `archived_at`/`archived_by`. Nothing in Postgres blocks setting `active = true` or mutating `default_unit_price` / `deposit_per_bottle` / `credit_limit` on a closed or archived agent (`AgentsPage.tsx:421, 456` hides controls in UI only).
    - **Closed/archived `agent_deposits` & `write_offs` inserts:** `deposits_insert` (`0006:191`) and `writeoffs_insert` (`0006:200`) have **no trigger checking `agents.closed_at IS NULL AND archived_at IS NULL`** (unlike `daily_entries`, `agent_payments`, and `agent_damage_charges`, which all enforce `agent_closed`/`agent_archived` in `0059`). `AgentDetailPage.tsx:545, 608` hides the forms with `{!closed && ...}` in UI only.
    - **`agent_deposits.amount` integrity:** `0006:142-144` only checks `bottles > 0`, `price_per_bottle >= 0`, `amount >= 0` — Postgres does not enforce `amount = bottles * price_per_bottle` (client-computed at `AgentsPage.tsx:235` and `AgentDetailPage.tsx:260`).
    - **Negative settings on `agents`:** `0001_schema.sql:30-31` and `0006:130` have **no `CHECK (>= 0)`** on `default_unit_price`, `deposit_per_bottle`, or `credit_limit`.
  - *Failing scenario:* Any direct PostgREST call (or stale tab left open before closeout) by an OM user can insert a deposit or write-off onto an already-settled agent — altering `agent_outstanding()` and `agent_detail_stats()` after closeout — or flip `active = true` on a closed agent.

- **A12 (MEDIUM) — Lifecycle semantics clash across neighbour pages: paused agents cannot return empty bottles, archived agents stay in Collections stack, and pause uses the same word as close.**
  - *Evidence:*
    - `EntriesPage.tsx:258` (`agents.filter((a) => a.active)`) and `entries_before_write()` (`0063:199-202`: `if tg_op = 'INSERT' and not v_agent.active then raise exception 'agent_inactive'`) block **all** entries for paused agents, **including bottle-only empty returns (`delivered_qty = 0, returned_qty > 0`)**.
      - *Failing scenario:* Owner pauses an agent (`active = false`) who still holds 20 bottles (`HomePage` and `AgentMonitorPage` even track paused agents holding bottles!). Staff collects 20 empty bottles from them and tries to record a bottle-only return on `EntriesPage`: blocked in both UI and DB (`agent_inactive`), forcing the owner to temporarily reactivate the paused agent.
    - `PaymentsPage.tsx:220` (Fix Pack F U10) allows paused agents `(နားထား)` and excludes closed/archived — consistent with `payments_before_write()` (`0059:262-269`).
    - `AgentsPage.tsx:310` hides `archived_at IS NOT NULL`, whereas `CollectionsPage.tsx:373-388` does **not** filter out `archived_at` (any archived agent with historical sales ≠ 0 stays in the Collections wallet stack forever).
    - `AgentsPage.tsx:366, 423` and `AgentDetailPage.tsx:426` label paused (`active = false`) as `(ပိတ်ထားသည်)` and button `ပိတ်`, colliding visually with `စာရင်းပိတ်ပြီး` (closed), whereas `PaymentsPage` uses `(နားထား)`.

---

### 4. Performance

- **A7 (HIGH) — `AgentsPage.load()` fires an N+1 `agent_outstanding()` RPC loop (22+ calls on every load/save) AND calls OM-only `collections_summary()` for Staff.**
  - *Evidence:* `AgentsPage.tsx:120-167` — 1 `agents` query + 3 parallel calls (`agent_contacts`, `agent_held_totals`, `collections_summary`) + `Promise.all(list.map(a => supabase.rpc('agent_outstanding', { p_agent: a.id })))` (`lines 151-156`). Re-runs in full after every `onAdd`, `toggleActive`, and `InlineNumber` blur save (`lines 272, 281, 298`).
  - *Failing scenario:* At 22 agents (26 HTTP requests per load/save; 54 requests at 50 agents), each `InlineNumber` blur triggers 26+ round-trips over mobile data. Worse, `collections_summary()` (`0064`) ALREADY computed exact `outstanding` for every agent in 1 set-based query (9.14 ms synthetic VM) for OM viewers! For `staff`, `collections_summary()` errors with `42501` every load, leaving all cards black.
  - *❓ for Muse:* Measure live `AgentsPage` mount wall-clock time at 22 agents (both OM and staff logins).

- **A13 (MEDIUM) — `AgentDetailPage` fires 11 parallel queries with `select('*')` and unbounded non-paginated fetches on deposits, write-offs, and damage charges; lexicographic code sort on `AgentsPage`.**
  - *Evidence:* `AgentDetailPage.tsx:142-180` (11 queries on every mount and every deposit/write-off/damage mutation; `agent_deposits`, `write_offs`, `agent_damage_charges` use no `fetchAll` pagination, silently truncating at PostgREST's 1,000-row cap if an agent ever exceeds 1,000 rows in any of those tables; `damage_items` refetched on every mutation). `AgentsPage.tsx:125` sorts `.order('code', { ascending: true })` lexicographically (`"10"` before `"2"`), disagreeing with numeric code sort on Entries and Payments.
  - *❓ for Muse:* Measure live `AgentDetailPage` (11-query batch) and `CloseoutPage` (6-query batch) load times on the busiest agent, and check max row counts per agent in `agent_deposits`, `write_offs`, `agent_damage_charges`.

---

### 5. Phone UX (360px, One Hand, Sunlight — Wallet Stack & Top Add-Form Preserved)

- **A15 (MEDIUM) — `AgentsPage` wallet-stack & form-control behavioural defects (same stack issues fixed on Collections in Pack F, still unfixed here).**
  - *Evidence:*
    - `AgentsPage.tsx:370-374`: Collapsed strip balance shows unsigned `formatMMK(Math.abs(a.outstanding))`, relying solely on colour (red vs emerald) — unreadable in bright sunlight and for colour-blind users (no `+ ပိုပေး` / `−` prefix).
    - `AgentsPage.tsx:362-368`: Strip agent name does not truncate (`truncate` missing), so long names + `(code)` + `(ပိတ်ထားသည်)` wrap behind the overlapping card below (`marginTop: -108`).
    - `AgentsPage.tsx:409-481`: Collapsed card bodies have `aria-hidden={!open}` without `inert={!open}` / `tabIndex={-1}`, trapping keyboard/screen-reader focus inside hidden `InlineNumber` inputs and buttons.
    - `AgentsPage.tsx:356`: Opening a card does not scroll it into view.
    - `AgentsPage.tsx:429-434`: `အသေးစိတ် စာမျက်နှာ` is a bare text link (~20px tall, well below 44px touch target).
    - `AgentsPage.tsx:58`: `InlineNumber` is `min-h-[40px]` (< 44px) and uses raw `<input value={formatMoneyInput(...)}>` instead of caret-preserving `<MoneyInput />` (same on lines `538-578` of the add-agent form — editing middle digits jumps the caret to the end).
    - `AgentsPage.tsx:536-561`: 3 fields in `grid-cols-2` leaves `ကြွေးကန့်သတ်ချက်` as an awkward half-width orphan on phone.
  - *❓ for Muse:* Verify 360px phone scroll behaviour from the top add-agent form down into the wallet stack and tap ergonomics on `InlineNumber` + `အသေးစိတ် စာမျက်နှာ`.

- **A16 (LOW-MED) — `AgentDetailPage` & `CloseoutPage` 360px phone layout, tap targets, caret jumps, and stale midnight date max.**
  - *Evidence:*
    - `AgentDetailPage.tsx:547-577`: Deposit form squeezes 3 inputs (`ရက်စွဲ`, `ဗူး`, `ဈေးနှုန်း/ဗူး`) into `grid-cols-3` — at 360px width each field is ~95px wide, clipping the date picker and comma-formatted numbers.
    - `AgentDetailPage.tsx:382` (`min-h-[40px]`) and `line 670` (`min-h-[36px]` delete charge button) fall below the 44px phone tap target floor.
    - `AgentDetailPage.tsx:560, 569, 612, 715` and `CloseoutPage.tsx:416, 455, 479, 536`: All numeric/money inputs use raw `<input>` instead of caret-preserving `<MoneyInput />`.
    - `AgentDetailPage.tsx:109, 134, 553, 730` and `CloseoutPage.tsx:174, 447`: `depDate`, `dmgDate`, `payDate`, and `max={todayYangon()}` never refresh across midnight (`visibilitychange`).
    - `CloseoutPage.tsx:588`: Confirm card does not scroll into view on open.
  - *❓ for Muse:* Verify 360px phone rendering of `AgentDetailPage`'s 3-column deposit form and `CloseoutPage`'s 4-step progress bar.

---

### 6. Terminology, Format, & i18n Coverage

- **A17 (LOW) — Remaining `ဘူး` in closeout DB error, 5 `မှတ်တမ်` typos, missing 12-hour AM/PM times, and 5 untranslated English strings.**
  - *Evidence:*
    - **Bottle spelling (`ဘူး`):** Zero occurrences in `AgentsPage.tsx`, `AgentDetailPage.tsx`, `CloseoutPage.tsx`, `closeoutGuard.ts`. **One remaining `ဘူး` in DB:** `supabase/migrations/0058_pre_pilot_hardening.sql:1278` (`bad_returned: ပြန်အပ်ဘူး အရေအတွက် မမှန်ပါ`), which `friendlyError.ts:38, 186-192` surfaces verbatim to users.
    - **Typos (`မှတ်တမ်` missing `း`):** 5 occurrences in `AgentDetailPage.tsx:475, 494, 536, 606, 677`.
    - **12-hour AM/PM timestamps:** None of the record lists on `AgentDetailPage.tsx` (entries `line 450/463`, payments `485`, old_debt `506`, deposits `528`, write-offs `600`, damage charges `648`) or `CloseoutPage.tsx` (step-2 payments `506`, write-offs `514`) display `created_at` time via `formatTime12hYangon()`.
    - **Programmatic `toEnglish()` AST scan (5 untranslated Burmese strings on these 3 pages):**
      1. `AgentsPage.tsx:251`: `"Agent ဆောက်ပြီးပါပြီ၊ အကောင့် ချိတ်ဆက်၍ မရပါ: ..."`
      2. `AgentsPage.tsx:433`: `"အသေးစိတ် စာမျက်နှာ"` → `"Details စာမျက်နှာ"`
      3. `AgentsPage.tsx:628-630`: `"ဖုန်းနံပါတ်များကို ပိုင်ရှင်နှင့် မန်နေဂျာသာ မြင်ရပါတယ် (ဝန်ထမ်းများ မမြင်ရပါ)။ ကန့်သတ်ချက် ၀ ဆိုသည်မှာ မကန့်သတ်ပါ။"`
      4. `AgentDetailPage.tsx:681-682`: `"(ရရန်ကျန်ထဲ ပါဝင်ပြီး)"`
      5. `CloseoutPage.tsx:647-649`: `"အတည်ပြုလိုက်ရင် ကိုယ်စားလှယ်ကို ပိတ်ပြီး စာရင်းပိတ် မှတ်တမ်း သိမ်းပါမယ်။ ဈေးကွာ ရှိရင် (ဈေးကွာ ၀ ထက် များရင်) အသုံးစရိတ်ထဲမှာ «ဗူးအပေါင် ဈေးကွာ» မှတ်တမ်း အလိုအလျောက် ထည့်ပေးပါမယ်။"`
    - **Viewpoint wording:** Factory-side wording (`ရရန်ကျန်`, `ငွေကောက်`, `ကိုယ်စားလှယ် ပေးရန်ကျန်`, `အမှန် ပြန်အမ်းငွေ`) is consistent across all OM/staff surfaces on all 3 pages.

---

### 7. What's Missing (Old App Parity & Operational Gaps)

- **A14 (MEDIUM) — Missing post-create agent profile editing, duplicate/phone sanity checks, same-day deposit correction/audit visibility, and old-app parity helpers.**
  - *Evidence:*
    - **Cannot edit `name`, `code`, `phone`, `address`, or `notes` after creation:** Neither `AgentsPage.tsx` nor `AgentDetailPage.tsx` provides an edit path for core identity/contact fields — even though `0002_rls.sql:51, 65` already permits OM updates on `agents` and `agent_contacts`.
    - **Duplicate-name / case-insensitive code / phone sanity:** `agents.code` is nullable and case-sensitive unique (`0001_schema.sql:27`), allowing duplicate names (with blank code) and `'a01'` vs `'A01'`; `phone` accepts any free text without format sanity check.
    - **Same-day deposit correction & change-audit visibility:** `AgentDetailPage.tsx:521-592` has no same-day delete/edit UI for a mistyped deposit row (even though `deposits_same_day` + `deposits_delete` RLS exist), and `InlineNumber` edits to price/deposit/credit_limit leave no visible change note on the agent's detail page (only in `/history`).
    - **Old Lovable app parity gaps (`docs/OLD-APP-INVENTORY.md:127-158`):**
      1. Opening deposit confirmation dialog showing `bottles × price = total` on agent create (`OLD-APP-INVENTORY.md:128`).
      2. Auto-filling `name` when picking an existing login in the account-link dropdown (`OLD-APP-INVENTORY.md:131`).
      3. Direct quick links from each agent card to `#deposit` and `/closeout/:id` (`OLD-APP-INVENTORY.md:134`).
      4. "Today" activity strip (today's out/in/cash) and entered-by staff name on `AgentDetailPage`'s recent entries (`OLD-APP-INVENTORY.md:140, 145`).
      5. Destructive confirmation dialog on write-off submission (`OLD-APP-INVENTORY.md:154, 200`).
  - *❓ for Muse:* Check live DB for duplicate agent names, `code IS NULL` rows, and phone number formats currently stored in `agent_contacts`.

---

## (1) Defect List Ranked by Severity

| ID | Severity | Area | Short Summary | Primary `file:line` |
|---|---|---|---|---|
| **A1** | **HIGH** | Correctness / Closeout | Overpaid advance credit (`outstanding < 0`) is ignored at closeout, never refunded, and left as ghost negative balance forever | `CloseoutPage.tsx:340, 433-438`; `0058:1280, 1305-1315` |
| **A2** | **HIGH** | Correctness / Closeout | Negative `agent_held` (allowed by warn-only over-return) deadlocks `finalize_closeout()` (`p_returned >= 0` & `<= v_held` impossible) | `0058:1277-1279`; `CloseoutPage.tsx:246-250` |
| **A3** | **HIGH** | Human-Error / Account Link | Create-time account link has zero confirmation despite `0058` `profile_agent_link_immutable` making mistakes permanent; no post-create link UI on `AgentDetailPage` | `AgentsPage.tsx:244-253, 581-596`; `0058:918-933` |
| **A4** | **HIGH** | Human-Error / Inline Edit | `InlineNumber` saves price, deposit/bottle, and credit limit silently on blur with zero confirmation, toast, or undo | `AgentsPage.tsx:37-61, 284-299, 454-478` |
| **A5** | **HIGH** | Correctness / Create | Non-atomic 4-step create (`agents` → `agent_contacts` → `agent_deposits` → `profiles`) has no `busy` guard, overwrites partial errors, clears form, and leaves unrepairable missing phone/link | `AgentsPage.tsx:192-274` |
| **A6** | **HIGH** | Rules Enforcement (DB) | UI-only lifecycle guards: DB allows reactivating/mutating closed/archived `agents`, inserting `agent_deposits`/`write_offs` on closed/archived agents, mismatched `deposit.amount`, and negative `agents` price/deposit/credit_limit | `0001:30-31`; `0002:51`; `0006:130, 142-144, 191, 200`; `0031`; `0032` |
| **A7** | **HIGH** | Perf & Staff Role | `AgentsPage.load()` fires N+1 `agent_outstanding()` RPC loop (22+ calls per load/save) AND calls OM-only `collections_summary()` for staff (42501 error → all cards render black) | `AgentsPage.tsx:131-156` |
| **A8** | **MED-HIGH** | Human-Error / Writes | Zero confirmation & zero `busy` lock on deposit, write-off, damage-charge, pause toggle, and closeout Step-2 writes; `CloseoutPage.onAddPayment` bypasses `create_standalone_payment()` (mislabelling debt recovery as `'regular'`, no `received_by`/method/idempotency); closeout confirm omits agent name | `AgentDetailPage.tsx:249-356`; `CloseoutPage.tsx:258-297, 588-633`; `AgentsPage.tsx:276-282` |
| **A9** | **MED-HIGH** | Error Honesty | Unchecked `.error` fields across `AgentsPage`, `AgentDetailPage` (10/11 queries; `.limit(50)` fallback corrupts lifetime totals), and `CloseoutPage` (all 6 queries; failed outstanding unlocks Steps 3–4) | `AgentsPage.tsx:120-167`; `AgentDetailPage.tsx:139-237`; `CloseoutPage.tsx:180-228` |
| **A10** | **MEDIUM** | Correctness / Closeout | Zero-bottle/zero-deposit agents blocked by `bad_price` unless typing a fake price; stale `initialized` prefill on `CloseoutPage`; `AgentDetailPage` entry debt ignores linked visit payments | `0058:1283`; `CloseoutPage.tsx:221-227`; `AgentDetailPage.tsx:468-469` |
| **A11** | **MEDIUM** | Correctness / Detail | `AgentDetailPage` top stat grid omits write-offs & damage charges (visual reconciliation gap); `ကြွေးဟောင်းကောက်ငွေ` section silently truncates at 50 total payments | `AgentDetailPage.tsx:152-157, 362-372, 498-519` |
| **A12** | **MEDIUM** | Lifecycle Consistency | Paused agents blocked from bottle-only empty returns in Entries UI & DB (`agent_inactive`); archived agents still appear in Collections stack; pause labelled `ပိတ်ထားသည်`/`ပိတ်` (collides with closed) | `EntriesPage.tsx:258`; `0063:199`; `CollectionsPage.tsx:373-388`; `AgentsPage.tsx:366, 423` |
| **A13** | **MEDIUM** | Performance / Queries | `AgentDetailPage` fires 11 parallel `select('*')` queries per mutation with unbounded non-paginated fetches on deposits/write-offs/damage; `AgentsPage` sorts codes lexicographically (`"10"` before `"2"`) | `AgentDetailPage.tsx:142-180`; `AgentsPage.tsx:125` |
| **A14** | **MEDIUM** | Missing Features / Parity | No post-create edit UI for name/code/phone/address/notes; no duplicate-name/phone sanity; no same-day deposit correction UI; missing old-app opening-deposit confirm, link auto-fill, quick links, and Today strip | `AgentsPage.tsx`; `AgentDetailPage.tsx`; `docs/OLD-APP-INVENTORY.md:127-158` |
| **A15** | **MEDIUM** | Phone UX (Wallet Stack) | `AgentsPage` wallet stack still lacks `+ ပိုပေး`/`−` strip prefix, ellipsis name truncation, `inert` on collapsed bodies, scroll-into-view, `<MoneyInput />`, 44px detail link / `InlineNumber`, and balanced grid | `AgentsPage.tsx:58, 356-482, 536-579` |
| **A16** | **LOW-MED** | Phone UX (Detail/Closeout) | 3-column deposit form cramps 360px phones; <44px back & damage-delete targets; raw `<input>` instead of `<MoneyInput />`; stale midnight `todayYangon()` max dates; closeout confirm doesn't scroll into view | `AgentDetailPage.tsx:382, 547-577, 670, 730`; `CloseoutPage.tsx:174, 416-542, 588` |
| **A17** | **LOW** | Terminology / Format / i18n | 1 remaining `ဘူး` in `finalize_closeout` error (`0058:1278`); 5 `မှတ်တမ်` typos on `AgentDetailPage`; missing 12h AM/PM times on all detail/closeout lists; 5 untranslated English strings via `toEnglish()` | `0058:1278`; `AgentDetailPage.tsx:475-677`; `AgentsPage.tsx:251, 433, 628`; `CloseoutPage.tsx:647` |

---

## (2) What Genuinely Works Well

1. **`agent_contacts` phone isolation (SPEC Rule 2):** Separate table with strict RLS (`0002_rls.sql:61-62`) keeps agent phone numbers completely invisible to `staff` at the database layer; `AgentsPage` gracefully falls back to `—`.
2. **Hardened closeout & archive column locks (`0031`, `0032`, `0058`):** `agents_close_columns`, `agents_archive_columns`, `agents_never_delete`, and `guard_settlement_expense` ensure business history is never physically deleted, closeout/archive timestamps can only be stamped by their SECURITY DEFINER RPCs, and missing-bottle closeouts are strictly primary-owner only in both `closeoutGuard.ts` and `finalize_closeout()`.
3. **Closeout confirmation input-reset guard (`src/lib/closeoutGuard.ts`):** `shouldResetCloseoutConfirm()` resets the inline closeout confirmation card automatically whenever `returned` or `price` is edited, and `computeSettlementPreview()` matches `finalize_closeout()`'s exact refund/price-diff/forfeiture arithmetic.
4. **Damage-charge server snapshot & fleet link (`0053`, `0059`):** `damage_charge_snapshot()` snapshots `item_name`, `unit_price`, `destroys_bottle`, and `total` server-side from active `damage_items`, blocks future dates and closed/archived agents, caps destroyed quantity at `agent_held()`, and automatically syncs `fleet_events` (with a clear Burmese notice telling the owner not to double-deduct on Inventory).
5. **Card-tier parity & agent isolation (`0040`, `cardFace.ts`, `MyPage.tsx`):** `my_card_tier()` and `cardTierForSales()` share identical fixed thresholds (`20M` gold / `10M` white / black) with closed-agent black override across `AgentsPage`, `CollectionsPage`, and `MyPage`, and all agent-facing queries and RPCs enforce strict own-agent isolation.
6. **Month-lock protection on agent pricing (`0039` `guard_agent_money_settings`) and write-off alerts (`0059` `writeoffs_note_required` + `notify_on_writeoff`):** Changing price/deposit/credit_limit is blocked in a locked month, and every write-off requires a ≥2-char reason in DB and alerts OM at high priority.

---

## (3) Owner Summary (Plain Burmese)

ကိုယ်စားလှယ် စာမျက်နှာ ၃ ခု (စာရင်း၊ အသေးစိတ်၊ စာရင်းပိတ်) ကို အစအဆုံး စစ်ဆေးကြည့်ရာမှာ ဖုန်းနံပါတ် လုံခြုံရေး (ဝန်ထမ်း မမြင်ရခြင်း)၊ ကိုယ်စားလှယ် မှတ်တမ်း မဖျက်ဘဲ သိမ်းထားခြင်း၊ ပျောက်ဗူး စာရင်းပိတ်ကို ပိုင်ရှင်သာ လုပ်နိုင်ခြင်းနဲ့ ဗူးပျက်စီးမှု စာရင်း အလိုအလျောက် ချိတ်ဆက်ခြင်းတို့က ကောင်းကောင်း အလုပ်လုပ်နေပါတယ်။ ဒါပေမဲ့ လူအမှားကြောင့် ငွေနစ်နာနိုင်တဲ့ အရေးကြီးချက်တွေ တွေ့ရပါတယ် — ပိုပေးထားငွေ ရှိနေတဲ့ ကိုယ်စားလှယ်ကို စာရင်းပိတ်ရင် အဲဒီ ပိုပေးငွေ ပြန်မအမ်းဘဲ ကျန်နေခဲ့တာ (A1)၊ ကိုင်ထားဗူး အနုတ်ဖြစ်နေရင် စာရင်းပိတ်လို့ လုံးဝမရတော့တာ (A2)၊ ကိုယ်စားလှယ်အသစ် ထည့်ချိန် အကောင့်ချိတ်တာ မှားရွေးမိရင် အတည်ပြုချက်မမေးဘဲ တစ်သက်လုံး ပြန်ပြင်မရတော့တာ (A3)၊ ဈေးနှုန်း/အပေါင်/ကြွေးကန့်သတ်ကို ဖုန်းပေါ်မှာ မတော်တဆ ထိမိရုံနဲ့ အတည်ပြုချက်မမေးဘဲ တန်းသိမ်းသွားတာ (A4)၊ အသစ်ထည့်ပြီးနောက် ဖုန်းနံပါတ်/အမည်/လိပ်စာ ပြင်စရာနေရာ မရှိသေးတာ (A5/A14)၊ ပြီးတော့ ကိုယ်စားလှယ် စာရင်းဖွင့်တိုင်း တစ်ယောက်ချင်းစီ ကြွေးလက်ကျန်ကို ၂၂ ကြိမ်ကျော် ခွဲဖတ်နေလို့ နှေးပြီး ဝန်ထမ်းဖွင့်ရင် ကတ်အရောင် အကုန်အနက် ဖြစ်နေတာ (A7) တို့ကို နောက်တစ်ဆင့် Fix Pack မှာ ပြင်ဆင်ဖို့ အကြံပြုပါတယ်။
