# Independent Review: Entries Page (`ပို့ဆောင်မှုများ`)

- **Date:** 2026-12-07
- **Base commit:** `main` @ `43fcbf2` (migrations `0001`–`0062`)
- **Review branch:** `docs/entries-review-2026-12-07` (docs-only; no code changes)
- **Reviewer:** Antigravity (independent code & schema trace)
- **Scope:** `src/pages/EntriesPage.tsx` (1,774 lines), `src/lib/cashAllocation.ts`, `src/lib/entryMode.ts`, `src/lib/entrySafety.ts`, `src/lib/offlineQueue.ts`, `src/lib/moneyInput.ts`, `src/lib/staffDirectory.ts`, `src/lib/i18nDict.ts`, `SPEC.md`, `docs/OLD-APP-INVENTORY.md`, and the backing Postgres schema/RPCs/triggers/RLS in migrations `0001`–`0062` (notably `0003`, `0004`, `0005`, `0045`, `0046`, `0047`, `0048`, `0049`, `0051`, `0052`, `0053`, `0054`, `0055`, `0058`, `0059`, `0060`).
- **Verification legend:** Code-verified claims carry exact `file:line` references. Anything that can only be verified against live production data, Postgres query plans, or a physical phone is marked **`❓`** for Muse.
- **Boundary:** Per instructions, this report names defects, concrete failing scenarios, and severity only — no fix designs are proposed.

---

## 1. Correctness (Form, Preview, List, Totals vs DB)

### Allocation Matrix: UI Preview vs `create_entry_with_payment()` / DB

Traced `allocateCash()` (`src/lib/cashAllocation.ts:28-43`) + `EntriesPage.tsx:388-396, 1384-1396, 1475-1524` against `create_entry_with_payment()` (`supabase/migrations/0054_package_b.sql:464-525`):

| Scenario | DB (`create_entry_with_payment`) | UI Preview (`EntriesPage.tsx`) | Verdict |
|---|---|---|---|
| Partial cash (old debt = 0, due = 30k, cash = 10k) | `to_today=10k, to_old=0, adv=0, out=+20k` | Matches | OK |
| Zero cash (old debt = 0, due = 30k, cash = 0) | `to_today=0, to_old=0, adv=0, out=+30k` | Matches | OK |
| Overpayment into old debt (old = +20k, due = 30k, cash = 50k) | `to_today=30k, to_old=20k, adv=0, out=0` | Preview matches; **list hides the 20k linked payment** (see **E3**) | **DEFECT (list)** |
| Overpayment past old debt (old = +10k, due = 30k, cash = 50k) | `to_today=30k, to_old=10k, adv=10k, out=-10k` | Preview matches; **list hides the 20k linked payments** (see **E3**) | **DEFECT (list)** |
| Bottle-only (`delivered=0, returned>0, cash=0`) | `amount=0, amount_collected=0`, no payments | Matches | OK |
| **Advance credit (`agentBalance < 0`) + zero cash** | `to_today=0, out = -50k + 30k = -20k` (still credit) | **`totalDue` ignores credit (shows 30k), auto-fills cash to 30k, AND red warning falsely says "30,000 MMK will remain as full debt"** (see **E1**) | **BROKEN** |
| **`agent_outstanding` RPC still loading or failed (`agentBalance === null`)** | Computes against real DB balance (e.g. +200k) | Confirmation panel silently substitutes `0` for `null`, previewing wrong split and wrong resulting balance (see **E2**) | **BROKEN** |
| **Staff edits own entry after OM edited its linked payment with another receiver** | `edit_daily_entry` takes `p_total_cash` as authoritative visit total | `startEdit()` queries `agent_payments` under Staff RLS (`0046`), gets `[]` with `error = null`, opens cash shrunk by linked payment, saving wipes linked cash (see **E4**) | **DATA LOSS** |

### Defects in Correctness

#### **E1 (HIGH) — Advance-credit (`agentBalance < 0`) preview contradicts itself and auto-fills full cash**
- **Evidence:** `src/pages/EntriesPage.tsx:388-396` (`const totalDue = due + Math.max(outstandingBefore, 0)`), `:381` (auto-fills `cash = due`), `:1385`, `:1475-1524`.
- **Failing scenario:** Agent holds `50,000 MMK` advance credit (`agentBalance = -50,000`). Today's delivery is 10 bottles (`due = 30,000`).
  1. Form immediately auto-fills `လက်ခံရရှိငွေ = 30,000` and displays `ပေးရန် စုစုပေါင်း: 30,000 ကျပ်`, ignoring the 50,000 credit.
  2. Staff knows the agent already prepaid and taps `ငွေမရ (0)`.
  3. On the confirmation screen (`:1475-1524`), line `:1508` displays **`ပိုပေးထားငွေ 20,000 ကျပ် ဖြစ်ပါမယ်`** (correct — agent still has 20,000 credit), **and two lines below (`:1519-1523`) a bold red warning prints:**
     > `သတိ: ငွေ လုံးဝ မကောက်ရသေးပါ — 30,000 ကျပ် အပြည့် ကြွေး အဖြစ် ကျန်ပါမည်`
     ("Warning: zero cash collected — 30,000 MMK will remain as full debt") — directly false and contradictory.

#### **E2 (HIGH) — Confirmation preview silently treats `agentBalance === null` (loading or failed RPC) as `0`**
- **Evidence:** `src/pages/EntriesPage.tsx:250-263` (if `agent_outstanding` fails or hasn't resolved yet, `agentBalance` stays `null` with no error shown), `:388` (`const outstandingBefore = agentBalance ?? 0`), `:1386` (inline bar guards `agentBalance !== null`), `:1475-1510` (confirmation panel has **no** `agentBalance !== null` guard).
- **Failing scenario:** On a slow mobile network, staff picks an agent who owes `200,000 MMK` old debt, enters 10 bottles (`30,000`), collects `50,000` cash, and taps `သိမ်းရန်` before `agent_outstanding` returns (or after a transient failure). The confirmation panel asserts `ပေးရန် စုစုပေါင်း: 30,000`, `ပိုပေးငွေ 20,000 ကျပ် ကျန်ပါမယ်`, and `ပိုပေးထားငွေ 20,000 ကျပ် ဖြစ်ပါမယ်`. In Postgres, `create_entry_with_payment` actually allocates the `20,000` to `old_debt` and leaves `+180,000` debt.

#### **E3 (HIGH) — Entries list hides entry-spawned linked payments, displaying only `daily_entries.amount_collected`**
- **Evidence:** `src/pages/EntriesPage.tsx:210-225` (reads only `daily_entries`), `:1639-1650` (mobile card shows `r.amount_collected`), `:1718-1728` (desktop table shows `r.amount_collected`). Contrast with `create_entry_with_payment` (`0054:464-514`), which caps `daily_entries.amount_collected` at `charge_today` and writes excess cash to linked `agent_payments` rows (`source_entry_id`).
- **Failing scenario:** Staff delivers 10 bottles (`30,000`) and receives `50,000` cash (`30,000` today + `20,000` old debt). The green toast shows `လက်ခံငွေ 50,000`, then disappears on next action; the saved card right below says **`လက်ခံရရှိငွေ 30,000 ကျပ်`** with zero badge or hint of the linked `20,000`. Staff reviewing their day's list believes `20,000` was dropped and may double-enter `20,000` on `/payments`.

#### **E4 (HIGH) — Silent cash loss when a staff member edits their own entry after OM edited its linked payment under another receiver**
- **Evidence:** `supabase/migrations/0058_pre_pilot_hardening.sql:628-654` (`edit_daily_entry` deletes and re-inserts linked `agent_payments` with `created_by = v_uid` — the editing OM — and `received_by = v_receiver`); `supabase/migrations/0046_staff_own_visibility.sql:68-74` (`payments_select` RLS allows staff to read only rows where `created_by = auth.uid() or received_by = auth.uid()`); `src/pages/EntriesPage.tsx:614-633` (`startEdit` reads `agent_payments` via client PostgREST and checks only `if (error)`).
- **Failing scenario:**
  1. Staff A records a delivery (`daily_entries.created_by = Staff A`, `received_by = Staff B`, `due = 30,000`, `total_cash = 50,000` → linked `old_debt` payment `20,000`).
  2. Later the same day, Owner edits the entry to `total_cash = 60,000` (keeping `received_by = Staff B`). `edit_daily_entry` re-inserts the `30,000` linked payment with `created_by = Owner, received_by = Staff B`.
  3. Staff A (still allowed by Rule A because `daily_entries.created_by = Staff A`) taps `ပြင်ရန်` to fix a typo in `notes` or `returned_qty`.
  4. `startEdit()` queries `agent_payments` under Staff A's RLS: Postgres returns `data = []` with `error = null`. `linkedSum` becomes `0`, so the edit form pre-fills `eCash = 30,000` instead of `60,000`.
  5. Staff A fixes `notes` and saves → `edit_daily_entry(..., p_total_cash: 30000)` **silently deletes the 30,000 MMK linked payment**.

#### **E5 (MEDIUM) — `onDelete()` is two non-atomic client calls (`UPDATE` then `DELETE`)**
- **Evidence:** `src/pages/EntriesPage.tsx:696-710`. (`notify_on_entry_change` in `0054:1093-1101` correctly skips the pure `change_reason` stamp so no duplicate OM notification is sent, and `0055:43-48` requires `old.change_reason` on `DELETE`.)
- **Failing scenario:** Staff taps delete; `UPDATE daily_entries SET change_reason = reason` succeeds (writing an `update` row to `audit_log`), then the mobile signal drops before `DELETE` runs (or the month is locked / midnight crosses between the two requests). The entry survives with the delete reason permanently stamped into `change_reason` and an orphan `update` audit entry. Even when both succeed, every single delete writes two `audit_log` rows (`update` + `delete`).

#### **E6 (MEDIUM) — `load()` has no error handling and no stale-request cancellation**
- **Evidence:** `src/pages/EntriesPage.tsx:203-242`. `ag` `.error` is ignored (`:205`), `heldRes.error` is silently dropped (`:234`), `fetchAll()` throws on PostgREST error with no `try/catch` (leaving `loading = true` forever), and rapid month-filter switches have no request sequence guard so an older slow response (e.g. `"all"`) can overwrite a newer fast response (e.g. current month).
- **Failing scenario:** Network blips while switching from `"all"` back to the current month: either the page freezes on `"ဖတ်နေပါတယ်..."` with no retry button, or `"all"` resolves after current month and silently displays the wrong rows under the current-month dropdown label.

#### **E7 (LOW) — `entryDate` and `max={todayYangon()}` go stale across Yangon midnight; clearing Owner date shows blank date in confirmation**
- **Evidence:** `src/pages/EntriesPage.tsx:163` (`useState(todayYangon())`), `:1212` (`max={todayYangon()}`), `:1419` & `:1452` (renders raw `entryDate` without fallback, whereas `doInsert` at `:437` falls back to `entryDate || todayYangon()`).
- **Failing scenario:** Owner leaves the PWA open past midnight Yangon; the date picker stays stuck on yesterday and silently triggers backdate mode unless manually changed. Or Owner clears the date picker: confirmation displays a blank `ရက်စွဲ`, then silently saves under today's date.

---

## 2. Human-Error Protection (Tired Staff, Phone, Sunlight)

### Which Single Uncaught Mistake Costs the Most Money?

**Accepting the auto-filled 100% cash on a credit delivery — followed closely by a `returned_qty` typo in normal delivery mode (extra zero wiping bottle inventory) and a sticky wrong `received_by` attributing a whole shift's cash to the wrong person.**

1. **Auto-filled cash on credit deliveries (`EntriesPage.tsx:380-382, 1316`, `entrySafety.ts:155`):** The instant staff types `delivered = 50` at `1,000 MMK`, the cash box silently fills with `50,000`. If the agent took the water on credit (0 MMK paid) and tired staff skips the cramped `ငွေမရ (0)` button, `checkAbnormalCash()` (`entrySafety.ts:155`) explicitly returns `{ abnormal: false }` whenever `cash === charge`, so **zero warning fires** on the confirmation box. One missed tap records `50,000` phantom cash (creating a `50,000` handover shortage for the employee AND silently erasing `50,000` of real customer receivable — and if undiscovered until tomorrow, SPEC rule 4 locks the row from editing).
2. **Uncaught `returned_qty` over-return in delivery mode (`EntriesPage.tsx:376`, `0059:199-214`):** `overReturn` warning runs **only** in `bottle_only` mode (`const overReturn = isBottleOnly && isOverReturn(returnedQty, selectedHeld)`). In standard delivery mode — which is >95% of entries — typing `returned = 500` instead of `50` triggers **zero UI warning and zero DB lower-bound rejection** (`entries_before_write` checks only `v_held > v_dep_bottles`, never `v_held < 0`). One extra zero silently erases 450 bottles of agent liability (worth hundreds of thousands to millions of MMK in bottle deposits/fleet stock).

### Full List of Human-Error Protection Defects

#### **E8 (HIGH) — No over-return / negative-held guard or warning in delivery mode (create OR edit)**
- **Evidence:** `src/pages/EntriesPage.tsx:376` (`isBottleOnly && isOverReturn(...)`), `:1249-1253` (current held bottles hidden in delivery mode), `:891-932` (edit panel has neither `isOverReturn` nor `checkAbnormalCash`); `supabase/migrations/0059_pre_pilot_hardening_pack2.sql:199-214` (only upper bound `v_held > v_dep_bottles` checked).
- **Failing scenario:** Agent holds `20` bottles. Staff delivers `20` and means to enter `returned = 20`, accidentally taps `200`. Neither the form, the confirmation box, nor Postgres warns or blocks. Agent's `agent_held` drops to `-160` bottles until someone spots it later on Data Quality.

#### **E9 (HIGH) — `received_by` persists across saves with no reset or visual callout when it differs from the logged-in user**
- **Evidence:** `src/pages/EntriesPage.tsx:549-560` (comment explicitly notes `keep received_by as-is` while resetting `agentId`, `mode`, `delivered`, `returned`, `cash`, `notes`, `entryDate`); `:1265-1281` (plain `<select>` with no highlight when `chosenReceiverId !== profile.id`).
- **Failing scenario:** Staff A enters Trip 1 where Staff B collected cash (`received_by = Staff B`). Staff A saves and immediately enters the next 8 deliveries where Staff A collected the cash. Because `received_by` silently stayed on Staff B, all 8 deliveries' cash is attributed to Staff B on Home, Handover, and `home_attention_counts()`.

#### **E10 (HIGH) — Duplicate check misses cross-staff duplicates, quantity typos, and >15-minute replays; offline mid-save drops can create real duplicates**
- **Evidence:**
  - `src/pages/EntriesPage.tsx:267-295` (`checkRecentDuplicate` queries `daily_entries` under caller's RLS — for `staff`, `0046_staff_own_visibility.sql:59-65` hides other staff members' entries!) and matches only identical `(delivered_qty, returned_qty)` within 15 minutes (`entrySafety.ts:62-87`).
  - `src/pages/EntriesPage.tsx:504-511` + `src/lib/offlineQueue.ts:183-233`: on any `isNetworkError(failure)` from `create_entry_with_payment`, the client assumes `"nothing was stored on the server"` and enqueues the payload with **no idempotency key**. If the server actually committed before the response dropped and the phone reconnects >15 minutes later (or if another staff member recorded it), `flushPending` inserts a **duplicate entry and duplicate linked payment**.
- **Failing scenario:** (a) Staff A and Staff B both record the same delivery to Agent 05 within 3 minutes — Staff B's RLS hides Staff A's row, so zero duplicate warning appears. (b) Staff A taps Confirm in weak signal; Postgres commits the `50,000 MMK` delivery, response drops, app queues it; 20 minutes later the truck returns to signal and auto-flush replays it, silently doubling both bottles and cash.

#### **E11 (HIGH) — Offline queue in `localStorage` is not scoped by logged-in user**
- **Evidence:** `src/lib/offlineQueue.ts:64` (`const QUEUE_KEY = 'wfms-entry-queue'`), `src/pages/EntriesPage.tsx:314-354` (auto-flushes `peekPending()` on mount / online event for whichever user is currently signed in).
- **Failing scenario:** On a shared factory phone, Staff A saves 2 entries offline, then logs out; Staff B logs in when signal returns. `EntriesPage` automatically flushes Staff A's queued entries under **Staff B's `auth.uid()`** (wrong `created_by`, so Staff A cannot edit/delete them under Rule A, and if Staff A had `received_by = null`, cash attribution flips to Staff B). If Owner queued a backdated entry and Staff logs in next, flush hits `today_only` and stalls in Staff's blocked queue.

#### **E12 (MEDIUM) — Agent `<select>` omits agent `code`, sorts by `created_at`, has no search, and hides bottle/credit limits until server rejection**
- **Evidence:** `src/pages/EntriesPage.tsx:206` (`.order('created_at')`), `:1224-1248` (plain `<select>` showing only `{a.name}`, omitting `a.code` from `src/lib/types.ts:21`), `:1249-1263` (does not display `held` in delivery mode, nor `credit_limit` / deposit cap).
- **Failing scenario:** With 22+ agents (`❓` live count & name similarity for Muse), staff in sunlight picks the wrong similarly named agent from an unsearchable creation-order dropdown — there is no code prefix (`01`, `02`, …) to anchor recognition. And if the agent is 2 bottles from their deposit limit, staff only discovers it after completing the form and confirmation tap.

#### **E13 (MEDIUM) — Mode toggle (`delivery` ↔ `bottle_only`) retains stale `delivered` and `cash` across agent switches; auto-fill cash carries zero visual cue**
- **Evidence:** `src/pages/EntriesPage.tsx:1175-1205` (switching modes does not clear `delivered`/`cash`), `:1229-1235` (switching agent while in `bottle_only` mode still computes `resetCashAutoFill(qty * nextPrice)` using hidden `delivered`!), `:1337-1364` (no badge or distinction showing whether the cash value was auto-filled vs manually typed).
- **Failing scenario:** Staff starts a delivery for Agent A (`delivered = 20`), realizes it's a bottle-only return, switches to `ဗူးခွံသီးသန့်`, changes mind and picks Agent B then switches back to `ရေပို့ + ဗူးခွံယူ` — `delivered = 20` and auto-filled `cash = 20 × Agent B's price` silently reappear from Agent A's aborted draft.

#### **E14 (MEDIUM) — Inline edit panel has no abnormal-cash check and no confirmation step before saving**
- **Evidence:** `src/pages/EntriesPage.tsx:863-1007`. Unlike the create form (which has a two-step confirm box + `checkAbnormalCash` + zero-cash warning), inline edit saves directly on a single tap of `သိမ်းမည်` (`:992`) with no abnormal-cash or zero-cash warning.
- **Failing scenario:** Staff editing cash from `30,000` to `35,000` accidentally types `350,000` (extra zero), enters reason `"cash fix"`, and taps `သိမ်းမည်` — immediately saved and spawns a `320,000 MMK` linked payment with no abnormal-cash callout.

---

## 3. Rules Enforcement (DB vs UI-Only)

| Rule | Enforced in DB? | Enforced in UI? | Gap / Defect |
|---|---|---|---|
| **Same-day edit/delete (ALL roles incl. Owner)** | **YES** — `entries_same_day` (`0003:93`, `0051:35-62`) + `edit_daily_entry` (`0058:466-470`), Asia/Yangon calendar day | **YES** — `isTodayYangon(r.created_at)` (`EntriesPage.tsx:724, 753`) | Solid. |
| **Own-rows edit/delete (Rule A)** | **YES** — RLS `entries_update` / `entries_delete` (`0045:54-60`) + `edit_daily_entry` (`0058:461-464`) | **YES** — `canEditRow(r)` (`EntriesPage.tsx:177-180`) | Solid. |
| **Staff visibility (own created or received)** | **YES** — RLS `entries_select` / `payments_select` (`0046:58-74`) | Relies on RLS | **Side-effect:** breaks `startEdit` linked-payment fetch (**E4**) and cross-staff duplicate check (**E10**). |
| **Month lock (ALL roles incl. Owner)** | **YES** — `entries_month_lock` (`0003:129`, `0051:66-103`) + `edit_daily_entry` (`0058:472-477`) | **NO** — UI still shows `ပြင်ရန်` / `ဖျက်ရန်` buttons on today's rows even if current month is locked, failing only after submit | Minor UX lag; DB strictly blocks. |
| **Bottle-only invariants (`delivered=0`, `returned>0`, `cash=0`, type immutable, no linked payments)** | **YES** — `entries_before_write` (`0059:131-162`), `payments_guard_source_entry` (`0049:126-151`), `edit_daily_entry` (`0058:513-525`) | **YES** — `entryMode.ts` | Solid. |
| **Price authority (`unit_price` snapshot from `agents.default_unit_price`, immutable on update)** | **YES** — `entries_before_write` (`0059:149-151, 188-194`) + `create_entry_with_payment` (`0054:455-461`) ignore client `p_unit_price` | Displays agent price read-only | Solid. |
| **Backdating per role (Owner only, no future dates)** | **YES** — `entries_insert_today` (`0059:320-346`): Owner may backdate (`<= today`), everyone else `= today`; no one may future-date | **YES** — date input shown to `isOwner` only (`EntriesPage.tsx:1207`) | **UI quirk:** `monthOptions()` (`:88`) includes **next month** (`m + 1`), which can never contain entries. |
| **Delete cascade (`source_entry_id ON DELETE CASCADE`)** | **YES** — `0047:49-52`, `entries_before_delete_stash_trg` (`0054:1061`), `zzz_payments_change_reason` exemption (`0055:83-89`) | Calls `DELETE` on `daily_entries` | Solid atomicity inside Postgres; client stamp-before-delete is non-atomic (**E5**). |
| **`change_reason` required on edit/delete** | **PARTIAL** — `edit_daily_entry` requires `>= 2` chars (`0058:479`); `zzz_entries_change_reason` (`0055:35-65`) requires non-blank (`>= 1` char) on direct UPDATE/DELETE, **and exempts notes-only direct UPDATE** (`:51-58` omits `notes`) | UI requires `>= 2` chars on edit & delete (`EntriesPage.tsx:688`, `entryMode.ts`) | **E15 (LOW):** direct PostgREST `UPDATE` changing `notes` or `DELETE` with a 1-char reason passes DB trigger despite UI's 2-char rule. |
| **Receiver validation (`received_by` active staff+)** | **PARTIAL** — `entries_guard_received_by` (`0052:45-110`) checks `profiles.role` OR `user_roles`; `edit_daily_entry` (`0058:495-503`) checks `profiles.role` **only** (omits `user_roles`) | UI filters `staffDirectory` | **E16 (LOW):** `edit_daily_entry` receiver check diverges slightly from `guard_received_by` for any user whose staff+ role lives only in `user_roles`. |
| **`credit_limit` check for staff inside `create_entry_with_payment`** | **YES, WITH ORDERING BUG** — `entries_before_write` (`0059:216-226`) runs when `daily_entries` inserts (`0054:474`), **before** the linked `old_debt` payment inserts (`0054:491`) | None | **E17 (MEDIUM):** see concrete failing scenario below. |
| **`deposit_limit` check** | **YES** — `entries_before_write` (`0059:199-214`) | None pre-submit | Upper bound solid; no lower bound against negative held (**E8**). |

#### **E17 (MEDIUM) — `create_entry_with_payment()` blocks staff from saving a delivery that PAYS DOWN old debt below `credit_limit`**
- **Evidence:** `supabase/migrations/0054_package_b.sql:474-505` (inserts `daily_entries` at `:474`, then inserts `old_debt` `agent_payments` at `:491`); `supabase/migrations/0059_pre_pilot_hardening_pack2.sql:216-226` (`entries_before_write` checks `agent_outstanding(new.agent_id) + v_due > v_agent.credit_limit` during the `:474` insert, before the `:491` payment exists).
- **Failing scenario:** Agent has `credit_limit = 50,000` and current debt `60,000` (from an earlier OM-approved trip). Staff delivers 10 bottles (`30,000`) and collects **`50,000` cash** (paying today's `30,000` + `20,000` old debt, reducing total debt to `40,000`, *below* the `50,000` limit). `create_entry_with_payment` aborts with `credit_limit` at line 474 because `agent_outstanding()` is still `60,000 > 50,000` before line 491 runs.

---

## 4. Performance (Busy Day, Month View, `"all"` View at ~13k+ Rows)

#### **E18 (HIGH) — `agent_held_totals()` runs an N+1 per-agent `agent_held(a.id)` scalar loop on EVERY load, save, edit, delete, and month switch**
- **Evidence:** `supabase/migrations/0053_bottle_stock.sql:919-933`:
  ```sql
  select a.id, public.agent_held(a.id)::bigint
  from public.agents a;
  ```
  Called unconditionally by `EntriesPage.tsx:227-229` inside `load()`, which re-runs on mount (`:245`), every month change (`:242`), every new entry save (`:563`), every edit (`:681`), and every delete (`:715`). This is the exact N+1 pattern Pack A (`0060`) eliminated from `bottle_stock_summary()` (where it measured ~273ms live).
- **Failing scenario:** Every single time a delivery driver taps `အတည်ပြု သိမ်းမည်` on a phone, the post-save `load()` triggers `agent_held_totals()` scanning `daily_entries` / `agent_bottle_adjustments` / `agent_settlements` once per agent row across all agents, PLUS re-fetches all `agents`, `fetchStaffDirectory()`, and the **entire month** of `daily_entries`!
- **`❓` for Muse:** Measure live `EXPLAIN ANALYZE SELECT * FROM public.agent_held_totals();` and total post-save `load()` round-trip latency on the live DB (~13k entries).

#### **E19 (HIGH) — Default list loads the ENTIRE month via `fetchAll()` (`select('*')`) with no "Today" view, and `"all"` pulls every row in the database (~13k+ rows) into mobile RAM**
- **Evidence:** `src/pages/EntriesPage.tsx:167` (`useState<string>(currentMonthYangon())`), `:210-225` (`fetchAll` loops 1,000-row PostgREST pages with `select('*')`), `:1596` (banner explicitly acknowledges `"၅ နှစ်စာ မို့ ခဏ ကြာနိုင်ပါတယ်"` when selecting `"all"`), `:1669-1752` (renders up to `200` cards + `200` table rows simultaneously in the DOM — both `<ul>` with `lg:hidden` and `<table>` with `hidden lg:block` are mounted in React at the same time!).
- **Failing scenario:**
  1. On a busy month (e.g. 800–1,500 entries), every single save on a mobile phone re-downloads the entire month's `select('*')` rows over cellular data just to append 1 row.
  2. Tapping `"အားလုံး"` (`all`) on a phone triggers 13+ sequential 1,000-row HTTP requests (`fetchAll`), pulling ~13,000 full JSON objects into browser memory.
  3. Because the mobile `<ul>` (`:1611`) and desktop `<table>` (`:1669`) are both rendered in JSX (merely CSS-hidden), React reconciles **400 row subtrees** (`200` cards + `200` table rows) on every keystroke in the form (`delivered`, `returned`, `cash`, `notes` are all state on the same `EntriesPage` component!).
- **`❓` for Muse:** Check current-month row count and total `daily_entries` row count on live DB, plus whether Postgres uses `daily_entries_date_created_idx` `(entry_date desc, created_at asc, id asc)` (`0060:28`) with a sort step for EntriesPage's `.order('entry_date', desc).order('created_at', desc)` (`EntriesPage.tsx:222-223`, opposite `created_at` direction!).

#### **E20 (MEDIUM) — Full re-fetch of `agents` + `fetchStaffDirectory()` on every save, edit, delete, and month switch**
- **Evidence:** `src/pages/EntriesPage.tsx:205-230` bundles static reference queries (`agents`, `fetchStaffDirectory()`, `agent_held_totals()`) inside the same `load()` callback that depends on `monthFilter` (`:242`) and runs after every single mutation (`:563, 681, 715`).
- **Failing scenario:** Switching between two months fires 4+ network requests (including full `agents` table and `profiles` directory) even though neither agents nor staff changed.

---

## 5. Phone UX (First-Time Staff, One Hand, Bright Sunlight)

#### **E21 (HIGH) — Cash input and `ငွေမရ (0)` button are squeezed into ONE half-width grid cell**
- **Evidence:** `src/pages/EntriesPage.tsx:1308` (`grid grid-cols-2 gap-2.5`) places `လက်ခံရရှိငွေ (ကျပ်)` in column 1 alongside `ဈေးနှုန်း (၁ ဗူး)` in column 2; inside that half-width cell, `:1338-1364` puts both the cash `<input>` AND the `ငွေမရ (0)` button side-by-side (`flex gap-1.5`).
- **Failing scenario:** On a 360px phone screen (minus card/page padding ~304px → half column ~147px), the `ငွေမရ (0)` button takes ~72px, leaving only **~69px** for the cash input (`"100,000"` or `"1,250,000"` overflows horizontally and becomes unreadable in bright sunlight — directly increasing the risk of missed zeros or mistapping `ငွေမရ (0)`).
- **`❓` for Muse:** Confirm rendered pixel width of the cash input and sticky submit button overlap (`:1404`, `bottom-[calc(5.75rem_+_env(safe-area-inset-bottom))]`) on a 360px–390px physical phone.

#### **E22 (MEDIUM) — List lacks Today filter, agent filter/search, time-of-day display, and list totals**
- **Evidence:**
  - `src/pages/EntriesPage.tsx:1572-1584`: only control above the list is a single Month `<select>` (`all` + 13 months). No "Today" tab/toggle, no date filter, no agent filter, no search box, and no summary strip (total bottles out / returned / cash for the viewed list).
  - `src/pages/EntriesPage.tsx:1629, 1635, 1705`: cards and desktop table display only `r.entry_date` (`YYYY-MM-DD`), **never `created_at` time**.
- **Failing scenario:** (a) Staff wants to check how many bottles they delivered to Agent 08 earlier today, or distinguish Agent 08's 9:15 AM trip from their 2:40 PM trip to edit the right one — both cards show identical date `2026-12-07` with no timestamp. (b) On day 25 of the month, finding one agent's row requires scrolling through hundreds of cards, pushing staff to keep a side paper tally.

#### **E23 (MEDIUM) — Sub-44px row action buttons and unconfirmed mode/scroll traps; live comma formatting cursor jump risk**
- **Evidence:**
  - `src/pages/EntriesPage.tsx:732, 744`: `ပြင်ရန်` and `ဖျက်ရန်` buttons use `min-h-[40px]` (below the 44px mobile touch-target floor, and sit adjacent with `gap-2`).
  - `src/pages/EntriesPage.tsx:1286, 1311, 1327, 1340` + `src/lib/moneyInput.ts`: controlled `<input type="text" inputMode="numeric" value={formatMoneyInput(...)}>` inserts commas dynamically on every keystroke without cursor-position preservation (`❓` for Muse: verify cursor jump when editing a middle digit on Android Chrome / iOS Safari).
  - `src/pages/EntriesPage.tsx:1403-1411`: when tapping `သိမ်းရန်`, the sticky footer disappears and the confirmation box appears below the form; on small screens with the keyboard still open, the confirmation box can render below the fold (`❓` for Muse: verify auto-scroll visibility on a physical phone).

---

## 6. Terminology & Format

| Check | Result | Exact Evidence |
|---|---|---|
| Any `ဘူး` left? | **0 occurrences** (clean!) | Verified via `rg "ဘူး"` across `EntriesPage.tsx`, `entryMode.ts`, `entrySafety.ts`, `offlineQueue.ts`, `cashAllocation.ts`, `moneyInput.ts`, `staffDirectory.ts` — all use `ဗူး`. |
| 12-hour AM/PM times? | **Missing from list; present only in duplicate warning** | `formatTime12hYangon()` exists (`src/lib/entrySafety.ts:90-103`) and formats 12-hour AM/PM Yangon, but is called only in `formatDuplicateWarning` (`:110`) — **entries list shows no time at all** (**E22**). |
| Burmese typos | **3 typos (`မှတ်တမ်` missing `း`)** | `EntriesPage.tsx:1166` (`'မှတ်တမ်အသစ်'`, `'ယနေ့ မှတ်တမ်အသစ်'`), `:1604` (`'မှတ်တမ် မရှိသေးပါ'`), `:1605` (`'ရွေးထားသော လတွင် မှတ်တမ် မရှိပါ'`) (**E24**). |
| Factory vs agent money viewpoint | **Inconsistent / ambiguous** | See **E25** below. |
| English `i18nDict` coverage | **8 broken/untranslated strings + 1 agent-viewpoint mistranslation** | Verified programmatically by running `toEnglish()` from `src/lib/i18n.ts` on every string (**E26**). |

#### **E24 (LOW) — Burmese spelling typo `မှတ်တမ်` (missing `း`) in 4 UI strings**
- **Evidence:** `src/pages/EntriesPage.tsx:1166` (`မှတ်တမ်အသစ်` / `ယနေ့ မှတ်တမ်အသစ်`), `:1604` (`မှတ်တမ် မရှိသေးပါ`), `:1605` (`ရွေးထားသော လတွင် မှတ်တမ် မရှိပါ`).
- **Failing scenario:** Every staff member and owner sees the misspelled form heading `ယနေ့ မှတ်တမ်အသစ်` / `မှတ်တမ်အသစ်` at the top of the primary daily entry screen.

#### **E25 (MEDIUM) — Ambiguous & agent-viewpoint money labels, with the same phrase meaning two different figures on one screen**
- **Evidence:**
  - `src/pages/EntriesPage.tsx:1678-1680` & `:1640`: while `လက်ခံရရှိငွေ` switches to `ပေးချေပြီး` when `isAgent` is true, **`ပေးရန် စုစုပေါင်း`** ("Total to pay") and **`ကျန်ပေးရန်`** ("Still to pay") are **agent-viewpoint** phrases shown verbatim to staff and owners (matching neither Home's `ကျသင့်ငွေ` / `ကြွေးကျန်` nor the post-save toast's `ယနေ့ကျသင့်ငွေ` at `:534`).
  - **Double meaning on the same page:**
    - In the form/confirmation (`:1385, 1478-1481`), `ပေးရန် စုစုပေါင်း` = **today's charge + old debt** (`totalDue`), and `ကျန်ပေးရန်` (`:1390, 1506`) = **cumulative ending balance** (`alloc.resultingBalance`).
    - In the list/table (`:1640, 1678, 1680, 1716, 1736`), the exact same labels `ပေးရန် စုစုပေါင်း` and `ကျန်ပေးရန်` mean **this single trip's charge (`r.amount`)** and **this single trip's unpaid portion (`r.amount - r.amount_collected`)**!
  - Even within the create flow itself, four different terms are used for advance/overpayment: `ပိုပေးထားငွေ` (`:1261, 1392, 1508`), `ပိုပေးငွေ` (`:1498`), `ကြိုတင်ငွေ` (`:538`).
- **Failing scenario:** Staff sees `ကျန်ပေးရန် 0 ကျပ်` on a delivery card right after saving and assumes the agent's total debt is cleared, when in reality only *today's trip* was paid and the agent still owes `150,000` old debt.

#### **E26 (MEDIUM) — Incomplete & mistranslated English mode (`i18nDict.ts`) on EntriesPage and `entrySafety.ts`**
- **Evidence (verified directly via `toEnglish()` in `src/lib/i18n.ts`):**
  1. `src/lib/entrySafety.ts:172-173` (abnormal-cash alert):
     - `"ပုံမှန် မဟုတ်ပါ: ယနေ့ ကျသင့်ငွေ 123 ထက် လက်ခံငွေ 123 များနေပါတယ်"` → **`"Unusual amount: My amount due today 123 ထက် Cash received 123 is higher"`** (both **agent-viewpoint `"My amount due today"`** on a staff screen AND untranslated Burmese `ထက်` / `နှင့်`!).
  2. `src/pages/EntriesPage.tsx:1521-1522` (zero-cash red warning):
     - `"သတိ: ငွေ လုံးဝ မကောက်ရသေးပါ — ... အပြည့် ကြွေး အဖြစ် ကျန်ပါမည်"` → **`"သတိ: Cash လုံးဝ မကောက်ရသေးပါ — ... Full Debt အဖြစ် ကျန်ပါမည်"`** (mostly untranslated!).
  3. `src/pages/EntriesPage.tsx:1302-1303` & `:1441-1442` (over-return warning):
     - `"ဗူး) ထက် ပိုနေပါတယ် — ဆက်သိမ်းနိုင်ပါတယ်"` → **`"pcs) ထက် Over — ဆက်သိမ်းနိုင်ပါတယ်"`**.
  4. `src/pages/EntriesPage.tsx:875` (`"(ပြောင်း၍ မရပါ)"`) → stays raw Burmese.
  5. `src/pages/EntriesPage.tsx:1058` (`"တင်ရန် စောင့်နေသော မှတ်တမ်း"`) → **`"တင်ရန် စောင့်နေသော Records"`**.
  6. `src/pages/EntriesPage.tsx:1596` (`"မှတ်တမ်း အားလုံး ဖတ်နေပါတယ် — ၅ နှစ်စာ မို့ ခဏ ကြာနိုင်ပါတယ်"`) → **`"Records All ဖတ်နေပါတယ် — 5 နှစ်စာ မို့ ခဏ ကြာနိုင်ပါတယ်"`**.
  7. Bottle unit `ဗူး` translates across EntriesPage to **`"pcs"`** (`Price (1 pcs)`, `10 pcs`) rather than `"bottles"`.
- **Failing scenario:** Any user switching to English mode encounters broken half-Burmese warnings on the two highest-stakes safety alerts (zero-cash warning and abnormal-cash warning), plus `"My amount due today"` on a staff form.

---

## 7. What's Missing (vs Old App, `SPEC.md`, and Daily Delivery Workflow)

### Old Lovable App `/entries` Features (`docs/OLD-APP-INVENTORY.md §1.3`) vs Current Rebuild

| Old App `/entries` Feature | Status in Current App (`43fcbf2`) | Assessment |
|---|---|---|
| Delivery form + confirm dialog + zero-cash warning | Present + enhanced (auto-fill cash, bottle-only mode, receiver picker, cash-split preview, abnormal-cash alert, soft duplicate check) | Better than old app (modulo defects **E1, E2, E8–E13**). |
| Offline queue + auto-flush | Present + enhanced (server-rejected items move to blocked queue instead of silent drop) | Better than old app (modulo **E10, E11**). |
| Separate Collections section on `/entries` | **Intentionally moved** to dedicated `/payments` (`PaymentsPage.tsx`) + combined cash auto-allocation in `create_entry_with_payment` | Not missing (better separation). |
| Dispute inbox on `/entries` | **Intentionally moved** to dedicated `/disputes` (`DisputesPage.tsx`) | Not missing. |
| Change history + Audit log on `/entries` | **Intentionally moved** to dedicated `/history` (`HistoryPage.tsx`) | Not missing. |
| **Month picker range (old app: 36 months)** | Current app: **13 months** (`monthOptions()` in `EntriesPage.tsx:84-93`: `i = -1..11`, wasting 1 slot on future next month!) + `"all"` | **Gap:** viewing month 13–36 requires loading `"all"` (13k+ rows, **E19**). |
| **Entry timestamps (`HH:MM` Yangon)** | Old app showed Yangon timestamps on entries (`OLD-APP-INVENTORY.md §1.8 / §1.15`); current `/entries` shows **date only** | **Gap** (**E22**). |
| **`"ပိတ်ထား"` locked indicator on past-day/locked rows** | Old app explicitly showed `"ပိတ်ထား"` when edit/delete was locked (`OLD-APP-INVENTORY.md §1.3`); current `/entries` simply renders nothing (`rowButtons` returns `null`, `EntriesPage.tsx:724`) | **Gap:** new staff aren't told *why* edit/delete disappeared on yesterday's or another staff member's row (**E27**). |
| **Deleted-agent marker `"(ဖျက်ပြီး)"`** | Old app explicitly labeled archived/deleted agents (`OLD-APP-INVENTORY.md §3`); current `/entries` prints `r.agent_name` with no deleted/closed indicator | Minor parity gap. |

### Missing Daily Delivery Workflow Needs (`E27`)

#### **E27 (MEDIUM) — Daily workflow gaps on `/entries`**
1. **No "Today" default view or day-switcher / agent search on the list** (`EntriesPage.tsx:1572-1584`): Delivery staff work day-by-day, not month-by-month, yet cannot filter to Today, filter by Agent, or see a quick Today total strip (my trips / bottles out / empties in / cash collected today) to reconcile at the truck before driving away.
2. **No post-save visibility of linked old-debt / advance cash on the row** (`EntriesPage.tsx:1639-1650`, also **E3**): Staff cannot verify from the list how much total cash they collected on a visit when old debt was paid alongside delivery.
3. **No `"ပိတ်ထား"` / lock explanation on non-editable rows** (`EntriesPage.tsx:724`): On yesterday's rows, locked-month rows, or rows received-by-me-but-created-by-someone-else (visible under `0046`), edit/delete buttons vanish silently without telling staff why.
4. **No visible agent context before typing in delivery mode** (`EntriesPage.tsx:1249-1263`): Current held bottles, remaining deposit bottle allowance, and credit limit are absent in delivery mode, so limits are discovered only via post-confirm error messages.
5. **Month filter only reaches 12 months back** (`EntriesPage.tsx:84-93`): Viewing anything older than 11 months forces `"all"` (all 13,000+ rows).

---

## 8. Ranked Defect List (By Severity)

### HIGH (11)
1. **E4 (HIGH)** — **Silent cash loss on staff inline edit after OM edits linked payment with another receiver** (`EntriesPage.tsx:614-633`, `0058:628-654`, `0046:68-74`).
2. **E1 (HIGH)** — **Advance-credit (`agentBalance < 0`) preview ignores credit in `totalDue`, auto-fills full cash, and shows a false red "full debt" warning when cash = 0** (`EntriesPage.tsx:381, 388-396, 1475-1524`).
3. **E2 (HIGH)** — **Confirmation preview silently substitutes `0` when `agent_outstanding` is still loading or failed (`agentBalance === null`)** (`EntriesPage.tsx:250-263, 388, 1475-1510`).
4. **E3 (HIGH)** — **Entries list hides entry-spawned linked `agent_payments`, showing only capped `daily_entries.amount_collected`** (`EntriesPage.tsx:210-225, 1639-1650, 1718-1728`).
5. **E8 (HIGH)** — **No over-return / negative-held warning or DB lower bound in normal delivery mode (create or edit)** (`EntriesPage.tsx:376, 891-932`, `0059:199-214`).
6. **E9 (HIGH)** — **`received_by` silently persists across saves with no visual callout when different from logged-in user** (`EntriesPage.tsx:549-560, 1265-1281`).
7. **E10 (HIGH)** — **Duplicate protection misses cross-staff entries (due to staff RLS) and mid-save network drops replayed >15 min later (no idempotency key)** (`EntriesPage.tsx:267-295, 504-511`, `0046:59-65`, `offlineQueue.ts:183-233`).
8. **E11 (HIGH)** — **Offline queue `localStorage` key is global across accounts on shared phones (flushes under the next signed-in user)** (`offlineQueue.ts:64`, `EntriesPage.tsx:314-354`).
9. **E18 (HIGH)** — **`agent_held_totals()` N+1 per-agent `agent_held(a.id)` loop runs on every load, save, edit, delete, and month switch** (`0053:919-933`, `EntriesPage.tsx:227-229, 563, 681, 715`). *(Live timing `❓` for Muse.)*
10. **E19 (HIGH)** — **Default list fetches entire month via `fetchAll()` (`select('*')`), `"all"` pulls ~13k+ rows into mobile memory, and both mobile + desktop 200-row trees stay mounted simultaneously** (`EntriesPage.tsx:167, 210-225, 1611-1752`). *(Live counts & index sort plan `❓` for Muse.)*
11. **E21 (HIGH)** — **Cash input and `ငွေမရ (0)` button are cramped together in one half-width grid cell on phones** (`EntriesPage.tsx:1308, 1337-1364`). *(Physical-phone check `❓` for Muse.)*

### MEDIUM (12)
12. **E5 (MEDIUM)** — **`onDelete()` executes two non-atomic client calls (`UPDATE change_reason` then `DELETE`), leaving double audit rows and partial-failure state** (`EntriesPage.tsx:696-710`).
13. **E6 (MEDIUM)** — **`load()` has no error handling (can freeze on `loading = true`) and no stale-request cancellation across filter switches** (`EntriesPage.tsx:203-242`).
14. **E12 (MEDIUM)** — **Agent dropdown omits `code`, sorts by `created_at`, has no search, and hides held/limit context in delivery mode** (`EntriesPage.tsx:206, 1224-1263`, `types.ts:21`).
15. **E13 (MEDIUM)** — **Mode toggle preserves hidden `delivered`/`cash` across agent switches; no visual indicator when cash is auto-filled vs typed** (`EntriesPage.tsx:1175-1205, 1229-1235, 1337-1364`).
16. **E14 (MEDIUM)** — **Inline edit saves on one tap with no abnormal-cash or zero-cash check** (`EntriesPage.tsx:863-1007`).
17. **E17 (MEDIUM)** — **`create_entry_with_payment()` blocks staff on `credit_limit` even when the visit's cash simultaneously pays old debt down below the limit** (`0054:474-505`, `0059:216-226`).
18. **E20 (MEDIUM)** — **`agents` and `fetchStaffDirectory()` are redundantly re-fetched on every save, edit, delete, and month change** (`EntriesPage.tsx:205-230`).
19. **E22 (MEDIUM)** — **List has no Today filter, no agent search/filter, no list totals, and no 12-hour AM/PM timestamps** (`EntriesPage.tsx:1572-1584, 1629, 1635, 1705`).
20. **E23 (MEDIUM)** — **Row action buttons (`ပြင်ရန်` / `ဖျက်ရန်`) are 40px (below 44px touch target); live comma formatting cursor jump and confirmation scroll visibility unverified on device (`❓`)** (`EntriesPage.tsx:732, 744, 1286-1350, 1403-1411`).
21. **E25 (MEDIUM)** — **Agent-viewpoint money labels (`ပေးရန် စုစုပေါင်း`, `ကျန်ပေးရန်`) shown to staff/owners AND reused with two different meanings (trip-only vs cumulative) on the same page** (`EntriesPage.tsx:534, 1385, 1478, 1640, 1678-1680`).
22. **E26 (MEDIUM)** — **Broken/untranslated English mode strings on safety warnings, plus `"My amount due today"` agent-viewpoint mistranslation on staff abnormal-cash alert** (`entrySafety.ts:172-173`, `EntriesPage.tsx:875, 1058, 1302-1303, 1441-1442, 1521-1522, 1596`).
23. **E27 (MEDIUM)** — **Daily workflow gaps: no Today view/totals, no `"ပိတ်ထား"` lock reason on non-editable rows, month picker capped at 12 months back (and includes unusable next month)** (`EntriesPage.tsx:84-93, 724, 1572-1584`).

### LOW (4)
24. **E7 (LOW)** — **`entryDate` / `max={todayYangon()}` stays stale past midnight; blank owner date renders blank in confirmation** (`EntriesPage.tsx:163, 1212, 1419, 1452`).
25. **E15 (LOW)** — **Direct DB `change_reason` trigger allows 1-char reason on DELETE and exempts notes-only direct UPDATE, slightly looser than UI's 2-char rule** (`0055:35-65`).
26. **E16 (LOW)** — **`edit_daily_entry` receiver validation checks `profiles.role` only, omitting `user_roles` unlike `guard_received_by`** (`0058:495-503` vs `0052:82-99`).
27. **E24 (LOW)** — **Burmese spelling typo `မှတ်တမ်` (missing `း`) in 4 headings/empty states** (`EntriesPage.tsx:1166, 1604-1605`).

### Items Marked `❓` for Muse (Live DB & Real Phone Verification)
1. `EXPLAIN ANALYZE SELECT * FROM public.agent_held_totals();` runtime on live DB (**E18**).
2. Live row counts (total `daily_entries` + current month) and `EXPLAIN ANALYZE` for EntriesPage's `WHERE entry_date >= ... AND entry_date < ... ORDER BY entry_date DESC, created_at DESC` against `0060`'s `(entry_date DESC, created_at ASC, id ASC)` index (**E19**).
3. Current live active agent count and name-similarity / `code` usage (**E12**).
4. Physical phone check (360–390px): cash input usable width beside `ငွေမရ (0)` (**E21**), sticky `သိမ်းရန်` button overlap, confirmation panel scroll visibility when keyboard is open, and cursor-jump behavior when editing middle digits in comma-formatted inputs (**E23**).

---

## 9. What Genuinely Works Well

- **Atomic server-side money writes & edits:** `create_entry_with_payment()` (`0054`) and `edit_daily_entry()` (`0058`) execute delivery + linked old-debt / advance payments + unified OM/agent receipts inside a single Postgres transaction, eliminating the old split-write orphan bugs.
- **Database-enforced security & accounting invariants:** Same-day edit/delete (`0003`/`0051`), month locks for all roles including Owner (`0003`/`0051`), Rule A own-row edit/delete (`0045`), staff visibility (`0046`), server-authoritative `unit_price` snapshotting (`0054`/`0059`), bottle-only zero-money and type-immutability rules (`0049`/`0059`), and `ON DELETE CASCADE` for entry-linked payments (`0047`) are all enforced in Postgres triggers/RLS — not merely hidden in UI.
- **Zero legacy `ဘူး` spelling:** All Entries page files cleanly use `ဗူး`.
- **Blocked offline queue safety:** Unlike the old app (which silently discarded server-rejected offline entries), `offlineQueue.ts` moves server-rejected entries into a visible `"မတင်နိုင်သေးသော မှတ်တမ်း"` panel so staff never lose a failed record silently.
- **Rich edit diff preview & explicit reason capture:** Inline editing (`EntriesPage.tsx:971-983`) computes a clear `before → after` field diff and disables saving when nothing changed, while requiring a change reason stored in `audit_log`.
- **Owner backdating banner & post-save reset of `agentId`:** `formatBackdateBanner()` (`entrySafety.ts:182`) clearly warns the owner when entering a past date, and clearing `agentId` after every save (`EntriesPage.tsx:553`) prevents accidental double-entry against the previous customer.

---

## 10. Plain-Burmese Summary for the Owner

ပို့ဆောင်မှုများ (Entries) စာမျက်နှာရဲ့ အခြေခံ စည်းမျဉ်းအများစု (တစ်ရက်တည်းသာ ပြင်/ဖျက်ခွင့်၊ ပိတ်ပြီးလ ကာကွယ်မှု၊ ဈေးနှုန်း ဆာဗာမှ တွက်ချက်မှု၊ ဗူးခွံသီးသန့် စည်းမျဉ်း၊ ဖျက်လျှင် ဆက်စပ်ငွေပါ အတူဖျက်ပေးမှု) ကို Database ထဲမှာ ခိုင်ခိုင်မာမာ တည်ဆောက်ထားပြီးဖြစ်ပေမယ့် လက်တွေ့ နေ့စဉ် ဖုန်းနဲ့ အသုံးပြုရာမှာ ဝန်ထမ်းအမှားနဲ့ ငွေစာရင်းလွဲနိုင်တဲ့ အချက်ကြီးတွေ ရှိနေပါသေးတယ်။ အဓိကအနေနဲ့ — (၁) ကြိုတင်ငွေ ပိုပေးထားတဲ့ ကိုယ်စားလှယ်အတွက် ကြိုတင်တွက်ပြချက်က မှားယွင်းနေပြီး ငွေ ၀ ရိုက်ရင်တောင် အကြွေးကျန်မယ်လို့ မှားသတိပေးနေခြင်း၊ ကြွေးဟောင်း RPC မပြီးခင် စစ်ရင် ကြွေးဟောင်း ၀ လို့ မှားယူဆခြင်း၊ (၂) ကြွေးဟောင်းပါ တစ်ခါတည်း ကောက်လိုက်တဲ့အခါ စာရင်းထဲမှာ ဒီနေ့ရေဖိုးပဲ ပေါ်ပြီး ကြွေးဟောင်းကောက်ငွေ ပျောက်နေသလို မြင်ရခြင်းနဲ့ ပိုင်ရှင်ပြင်ထားတဲ့ စာရင်းကို ဝန်ထမ်းပြန်ဖွင့်ပြင်ရင် ဆက်စပ်ငွေ တိတ်တဆိတ် ပျောက်သွားနိုင်တဲ့ bug ရှိနေခြင်း၊ (၃) ပုံမှန်ရေပို့ချိန် ဗူးခွံပြန်အပ်ဂဏန်း မှားရိုက်မိရင် (ဥပမာ 50 အစား 500) သတိပေး/တားဆီးမှု လုံးဝမရှိခြင်း၊ အကြွေးပို့ချိန် ငွေအပြည့် အလိုအလျောက် ဖြည့်ထားပေးတာကို မဖျက်မိရင် ငွေကောက်ရသလို မှားသိမ်းနိုင်ခြင်း၊ လက်ခံသူ နာမည် မပြန်ပြောင်းမိရင် နောက်မှတ်တမ်းအကုန် လူမှားသွားခြင်း၊ ဖုန်းတစ်လုံးတည်း အကောင့်ပြောင်းသုံးရင် offline queue က နောက်ဝင်သူနာမည်နဲ့ တင်မိနိုင်ခြင်း၊ (၄) မှတ်တမ်းတစ်ခု သိမ်းတိုင်း `agent_held_totals()` loop နဲ့ တစ်လစာ စာရင်းအကုန် ပြန်ဆွဲနေလို့ နှေးနိုင်ပြီး ဖုန်းပေါ်မှာ ငွေထည့်ကွက်နဲ့ `ငွေမရ (0)` ခလုတ် ကျပ်နေခြင်း၊ "ယနေ့" စစ်ကြည့်ခလုတ်နဲ့ အချိန် (AM/PM) မပါခြင်းတို့ကို စစ်ဆေးတွေ့ရှိရပါတယ်။ Live database အမြန်နှုန်းနဲ့ ဖုန်းအစစ်ပေါ်က မြင်ကွင်းအချို့ကို Muse ဆီက အတည်ပြုချက်ယူပြီးမှ ပြင်ဆင်မယ့် အစီအစဉ်ကို အတူဆုံးဖြတ်သင့်ပါတယ်။
