# Independent Review: Payments (`ငွေကောက်ခံမှုများ`) & Collections (`ကောက်ခံမှုနှင့် ကြွေးစာရင်း`)

- **Date:** 2026-12-09
- **Base commit:** `main` @ `6a4f1fa` (migrations `0001`–`0063`, after Home Fix Pack E)
- **Review branch:** `docs/payments-review-2026-12-09` (docs-only; no code changes)
- **Reviewer:** Antigravity (independent code & schema trace)
- **Scope:** `src/pages/PaymentsPage.tsx` (989 lines), `src/pages/CollectionsPage.tsx` (772 lines), `src/lib/cardFace.ts`, `src/lib/cashAllocation.ts`, `src/lib/exports.ts` (`dailySummaryCsv`), `src/lib/staffDirectory.ts`, `src/lib/i18nDict.ts`, `src/App.tsx`, `SPEC.md`, `docs/OLD-APP-INVENTORY.md`, and backing Postgres schema/RPCs/triggers/RLS in migrations `0001`–`0063` (notably `0003`, `0004`, `0005`, `0016`, `0021`, `0040`, `0042`, `0045`, `0046`, `0047`, `0049`, `0051`, `0052`, `0054`, `0055`, `0058`, `0059`, `0060`, `0063`).
- **Verification legend:** Code-verified claims carry exact `file:line` references. Anything only checkable on the live DB or a physical phone is marked **`❓`** for Muse.
- **Boundary:** The wallet-stack design language on Collections is owner-approved and not critiqued; only behavioural defects are reported. Per instructions, this report names defects, concrete failing scenarios, and severity only — no fix designs are proposed.

---

## 1. Correctness (Reconciliation, Previews vs RPCs, Totals, Boundary with Entries)

### Reconciliation & Boundary Matrix

- **Fix Pack E (`0063`) compatibility check:** Verified clean. Neither `PaymentsPage.tsx` nor `CollectionsPage.tsx` calls `create_entry_with_payment`, reads `daily_entries.client_request_id`, or relies on `app.visit_total_cash`. `agent_payments` schema and `create_standalone_payment()` were untouched by `0063`.
- **Mathematical double-count check across Home, Collections, Entries, and Payments:** Verified clean in the DB. For a `30,000` delivery with `50,000` cash paid on Entries: `daily_entries.amount_collected = 30,000` and `agent_payments` holds one linked row (`source_entry_id`, `kind = 'old_debt'`, `amount = 20,000`). Home (`daily_entries.amount_collected + agent_payments.amount = 50,000`), `agent_outstanding()`, Collections `collections_summary()` (`cash = 30,000`, `payments = 20,000`), and Pack E's Entries list (`amount_collected + linked = 50,000`) do not mathematically double-count the `20,000`. **However, visual/operational confusion exists at the Payments/Entries boundary (see P5), and Collections disagrees with `agent_outstanding()` whenever an agent has damage charges (see P1–P2).**

### Defects in Correctness

#### **P1 (HIGH) — Collections expanded ledger AND 4-box breakdown omit `agent_damage_charges`, contradicting `agent_outstanding()` on the same card**
- **Evidence:**
  - `agent_outstanding(p_agent)` (`supabase/migrations/0042_damage_charges.sql:198-203`) computes `SUM(entries: amount - amount_collected) - SUM(agent_payments.amount) - SUM(write_offs.amount) + SUM(agent_damage_charges.total)`.
  - `CollectionsPage.tsx:143-147, 248-280` (`LedgerSource` + on-demand expand fetch) loads ONLY `daily_entries`, `agent_payments`, and `write_offs` — **never `agent_damage_charges`**.
  - `CollectionsPage.tsx:308-373` (`buildLedger`) omits damage charges completely.
  - `CollectionsPage.tsx:537-570` displays 4 breakdown tiles (`sales`, `cash`, `payments`, `writeOffs`) with no damage-charges tile, directly above `t.outstanding` (from `agent_outstanding()`, which includes damage charges).
- **Failing scenario:** Agent has `sales = 100,000`, `cash = 100,000`, `payments = 0`, `writeOffs = 0`, and one broken-bottle damage charge of `5,000 MMK`.
  - Card header (`:487, 506`) and card footer (`:568`) show **`5,000 ကျပ်`** owed.
  - The 4 breakdown boxes right above the footer (`:537-562`) show `100,000 − 100,000 − 0 − 0 = 0 ကျပ်`, contradicting `5,000 ကျပ်`.
  - Opening `အသေးစိတ် စာရင်း` (`:588-609`) ends with running balance **`ကျန် 0 ကျပ်`** — off by `5,000 ကျပ်` from the card's own balance.
  - Note: For a closed/settled agent, `agent_settlements` forfeiture/refund rows are also absent from the ledger, though `agent_outstanding()` itself does not subtract `agent_settlements` (closeout requires `agent_outstanding() <= 0` first).

#### **P2 (HIGH) — `collections_summary()` omits `agent_damage_charges` in its bounded-range formula and returns no `damage_charges` column**
- **Evidence:** `supabase/migrations/0021_collections_aggregation.sql:43-99` (never updated after `0042_damage_charges.sql`).
  - Returns only `(agent_id, sales, cash, payments, write_offs, outstanding)`.
  - When `p_from` or `p_to` is non-null (`:69-70`), computes `outstanding = sales - cash - payments - write_offs`, omitting `agent_damage_charges` entirely.
  - When `p_from is null and p_to is null` (`:68`), falls back to calling `agent_outstanding(a.id)` in a per-agent scalar loop (see **P11**).
- **Failing scenario:** Calling `collections_summary('2026-12-01', '2026-12-31')` for an agent with a `10,000 MMK` damage charge in December understates range outstanding by `10,000 MMK`. And even in all-time mode, CollectionsPage cannot show why `sales - cash - payments - write_offs != outstanding`.

#### **P3 (HIGH) — Collections report "ထည့်သွင်းသူ" filter (`fBy`) filters by `created_by` only, ignoring `received_by` cash attribution**
- **Evidence:** `CollectionsPage.tsx:113` (`if (f.by) q = q.eq('created_by', f.by)`), `:644-657` (`Field label="ထည့်သွင်းသူ"`), `:411, 688-691` (`reportTotal`).
- **Failing scenario:** Staff A records a `100,000 MMK` collection where Staff B physically received the cash (`created_by = Staff A, received_by = Staff B`). Owner filters the Collections report by Staff B to check Staff B's collected cash → row is missing from Staff B's total and summed into Staff A's `reportTotal`, disagreeing with Home, Handover, and the `0041` cash-holder rule.

#### **P4 (HIGH) — Payments preview allows blind confirmation when `agentBalance === null`, misstates debt-clearing on zero/credit balances, and mislabels advance credit in toast**
- **Evidence:**
  - `PaymentsPage.tsx:257-270`: `agent_outstanding` RPC failure is silently swallowed into `agentBalance = null` (no error, no retry).
  - `PaymentsPage.tsx:796, 845, 859`: while `agentBalance === null`, both inline and confirmation balance lines disappear silently, yet `အတည်ပြုမည်` remains enabled — staff confirms blind.
  - `PaymentsPage.tsx:853-855` vs `:805-807`: confirmation omits the `agentBalance > 0` check that the inline line has. When an agent has `0` debt (or already holds `-50,000` credit) and pays `30,000`, `paySplit.resultingBalance < 0` and confirmation falsely displays **`"လက်ကျန်: ကြွေးရှင်းပြီး ပိုပေးထားငွေ 30,000 ကျပ် ဖြစ်ပါမယ်"`** ("Debt cleared, overpaid will be 30,000") even though `debt_part = 0`.
  - `PaymentsPage.tsx:333`: when `debtPart === 0 && restPart > 0`, the post-save toast displays **`ပုံမှန် ကောက်ငွေ`** ("Regular collection") instead of **`ပိုပေးထားငွေ`**, contradicting the preview and `EntriesPage` (Pack E U16).
- **Failing scenario:** On a slow mobile network, staff selects an agent who owes `100,000`, types `150,000`, and taps `သိမ်းရန်` → `အတည်ပြုမည်` before `agent_outstanding` returns: zero balance/split preview is ever shown, and `create_standalone_payment` splits it into two rows (`100k old_debt` + `50k regular`) unexpectedly. Separately, taking a `50,000` advance from a `0`-debt agent tells the user `"ကြွေးရှင်းပြီး"` in confirm and `"ပုံမှန် ကောက်ငွေ"` in the toast.

#### **P5 (HIGH) — Entry-linked payments (`source_entry_id`) create visual confusion on both staff and agent Payments views**
- **Evidence:**
  - Staff/OM view (`PaymentsPage.tsx:189-195, 447-461`): lists ALL `agent_payments` (both standalone and entry-spawned `source_entry_id != null`) together with no standalone-vs-linked filter or badge. On same-day rows, `rowButtons()` prints `"ရေပို့မှတ်တမ်းနှင့် တွဲထားသည် — ပို့ဆောင်မှု မှတ်တမ်းမှ ပြင်/ဖျက်ပါ"` (`:458`), **but on past-day rows (`!isTodayYangon`, `:447`), `rowButtons()` returns `null` so the entry-linked indicator disappears completely**. Meanwhile EntriesPage (Pack E U3) now shows the full visit cash (`50k`), so visually comparing Entries (`50k`) + Payments (`20k`) without distinguishing linked rows invites manual double-counting by staff/managers.
  - Agent view (`PaymentsPage.tsx:200-244`): synthesizes `entry:${e.id}` rows with `notes: 'ရေပို့မှတ်တမ်းနှင့်အတူ ပေးချေသည်'` (`:228`) alongside real entry-spawned `agent_payments` rows whose DB note is the **exact same string** (`'ရေပို့မှတ်တမ်းနှင့်အတူ ပေးချေသည်'`, `0054:491`).
- **Failing scenario:** Agent hands over `50,000` on a `30,000` delivery (clearing `20,000` old debt). On `/payments`, the agent sees two separate rows on the same date both saying `"ရေပို့မှတ်တမ်းနှင့်အတူ ပေးချေသည်"` (`30,000` and `20,000`) with no visit grouping; and tomorrow, a manager browsing `/payments` sees the `20,000` row with zero indication it came from a delivery entry.

#### **P6 (MEDIUM) — `PaymentsPage.onDelete()` is two non-atomic client calls (`UPDATE change_reason` then `DELETE`), corrupting live rows when `DELETE` is rejected**
- **Evidence:** `PaymentsPage.tsx:405-437` executes `UPDATE agent_payments SET change_reason = reason` (`:416-419`), then `DELETE FROM agent_payments` (`:425`).
- **Failing scenario:** Staff tries to delete a same-day standalone payment whose removal would push the agent above `credit_limit` (`payments_before_delete`, `0051:329-341`):
  1. Step 1 (`UPDATE change_reason`) **succeeds** (stamp-only update passes `payments_before_write`), writing a spurious `update` row to `audit_log` and stamping the delete reason onto the live row.
  2. Step 2 (`DELETE`) **fails** with `credit_limit`. The live payment row remains permanently stamped with `change_reason` for a delete that never happened. Same partial-failure occurs if mobile signal drops between the two requests.

#### **P7 (MEDIUM) — `PaymentsPage.load()` has no error handling and ignores `r.agent_name` snapshots; `CollectionsPage` caches expanded ledgers forever with no refresh**
- **Evidence:**
  - `PaymentsPage.tsx:185-249`: `ag` `.error` is ignored; `fetchAll()` throws an unhandled rejection on error leaving `loading = true` forever with no retry button.
  - `PaymentsPage.tsx:156-159, 909, 949`: displays `agentName(r.agent_id)` only — ignoring `r.agent_name` snapshot! If an agent was hard-deleted (`agent_id = null`) or `agents` fetch failed, the row renders **`—`** instead of the agent's historical name (unlike `CollectionsPage.tsx:703` which uses `p.agent_name ?? agentName(p.agent_id)`).
  - `CollectionsPage.tsx:249`: `if (!expandedId || ledger[expandedId]) return` caches each agent's ledger forever in component state with no Refresh button on the page.
- **Failing scenario:** (a) Transient network failure on `/payments` mount freezes the page on `<LoadingState />` permanently. (b) Hard-deleted agent's historical payment shows `—` on `/payments`. (c) Owner opens an agent's ledger on `/collections`, records a payment in another tab/device, returns — ledger stays stale until full page reload.

#### **P8 (MEDIUM) — `PaymentsPage` confirmation prints the amount twice (`"50,000 ကျပ် (50,000 ကျပ်)"`) and `payDate`/`max` go stale past midnight**
- **Evidence:**
  - `PaymentsPage.tsx:837-838`: `{formatMMK(amountNum)} ({amountNum.toLocaleString('en-US')} ကျပ်)` — because `formatMMK()` (`types.ts:307`) already appends ` ကျပ်`, the sentence literally renders **`50,000 ကျပ် (50,000 ကျပ်)`**.
  - `PaymentsPage.tsx:153, 711, 843`: `payDate` initialized once with `useState(todayYangon())` and `max={todayYangon()}` stays stale past Yangon midnight; clearing the Owner date input shows blank `"ရက်စွဲ: "` in confirmation while saving under `todayYangon()`.

---

## 2. Human-Error Protection (Mistakes & Highest-Cost Failure)

### Which Single Uncaught Mistake Costs the Most Money?

**Double-recording a standalone payment (KBZPay/WavePay screenshot entered by two people, or network-drop retry on a committed RPC) OR typing an extra zero on a payment amount (`500,000` instead of `50,000`).** Both are completely unguarded on `/payments`: either mistake silently erases hundreds of thousands of MMK of real customer receivable and creates an immediate cash/digital handover discrepancy — and if noticed after Yangon midnight, SPEC rule 4 locks the record permanently.

### Human-Error Protection Defects

#### **P9 (HIGH) — Zero duplicate protection, zero idempotency key (`client_request_id`), and zero offline queue on `PaymentsPage`**
- **Evidence:** `PaymentsPage.tsx:295-352` calls `supabase.rpc('create_standalone_payment', ...)` directly with no same-user or cross-staff duplicate check, no idempotency UUID, and no offline queue.
- **Failing scenario:** (a) Agent sends a `200,000 MMK` KBZPay transfer screenshot; Staff A and Manager B both enter it 4 minutes apart → zero warning, agent credited `400,000 MMK` (erasing `200,000` of real debt). (b) Staff taps `အတည်ပြုမည်` on shaky signal; Postgres commits, HTTP response drops; staff sees an error and taps again → `200,000 MMK` recorded twice. (c) Staff collecting old debt offline cannot queue the payment at all and falls back to paper.

#### **P10 (HIGH) — Zero abnormal-amount or large-overpayment warning on `PaymentsPage` (create or edit)**
- **Evidence:** `PaymentsPage.tsx:766-867` (create) and `:574-671` (edit) never check `>= 500,000 MMK`, multiples of debt, or overpayment creation.
- **Failing scenario:** Agent owes `50,000 MMK`. Tired staff accidentally types `500,000` instead of `50,000`. Confirmation shows no amber warning callout, and saving silently creates two rows (`50,000 old_debt` + `450,000 regular` overpayment).

#### **P11 (HIGH) — `received_by` persists silently across saves with no visual callout, and no guard against recording delivery cash on Payments by habit**
- **Evidence:**
  - `PaymentsPage.tsx:343-348`: explicitly keeps `receivedBy` unchanged after save (`keep received_by as-is`), and `:749-764` has no amber highlight or `"(သင် မဟုတ်ပါ)"` warning when `chosenReceiverId !== profile.id`.
  - `PaymentsPage.tsx:703-793`: no reminder that delivery cash belongs on `/entries`, and no soft alert when the selected agent already has a delivery entry recorded today.
- **Failing scenario:** (a) Staff A logs one payment received by Staff B, then logs 5 more payments received by Staff A → all 5 wrongly attributed to Staff B on Home and Handover. (b) Staff records a `60,000` delivery on `/entries` (with auto-filled `60,000` cash) AND out of habit also records `60,000` on `/payments` → zero warning, agent double-credited `60,000`.

#### **P12 (MEDIUM) — Payments agent `<select>` omits `code` and search; inline edit lacks balance preview & confirmation; split standalone payments create unlinked paired rows**
- **Evidence:**
  - `PaymentsPage.tsx:188, 721-737`: active agents sorted by `created_at` with no `code` shown and no text filter.
  - `PaymentsPage.tsx:529-672`: inline edit shows no resulting balance preview, no abnormal-amount warning, and saves on a single tap.
  - `0054:597-619` + `PaymentsPage.tsx:354-437`: a standalone payment crossing debt into overpayment inserts two unlinked `agent_payments` rows (`old_debt` + `regular`). Editing or deleting one row does not warn about or update its sibling row.
- **Failing scenario:** Staff enters `80,000` for an agent owing `50,000` (meant `30,000`), creating two rows (`50,000 old_debt` + `30,000 regular`). Staff deletes the `50,000` row thinking the mistaken payment is gone — leaving the `30,000` sibling row silently in place.

---

## 3. Rules Enforcement (DB vs UI-Only)

| Rule | Enforced in DB? | Enforced in UI? | Gap / Defect |
|---|---|---|---|
| **Same-day edit/delete (ALL roles incl. Owner)** | **YES** — `payments_same_day` (`0003:95`, `0051:35-62`) | **YES** — `isTodayYangon` (`PaymentsPage.tsx:447, 493`) | Solid. |
| **Own-rows edit/delete (Rule A)** | **YES** — RLS `payments_update` / `payments_delete` (`0045:62-68`) | **YES** — `canEditRow` (`PaymentsPage.tsx:104`) | Solid. |
| **Staff visibility (own created or received)** | **YES** — RLS `payments_select` (`0046:67-74`) | Relies on RLS | Solid. |
| **Month lock (ALL roles incl. Owner)** | **YES** — `payments_month_lock` (`0003:131`, `0051:66-103`) | **NO** — buttons still show on today's rows in a locked month until submit fails | Minor UX lag; DB strictly blocks. |
| **Entry-linked payment immutability (`source_entry_id != null`)** | **YES** — `payments_before_write` (`0059:295-299`) + `payments_before_delete` (`0051:321-325`) block direct client UPDATE/DELETE | **YES** — `PaymentsPage.tsx:455-461, 491` | Solid — cannot delete a payment an entry depends on. |
| **Receiver must be active staff+** | **YES** — `payments_guard_received_by` (`0052:45-115`, updated `0058`) | Filters `directory.active` | Solid. |
| **Payment `method` allow-list** | **YES** — `agent_payments_method_check` (`0055:172-176`) | `<select>` fixed 4 options | Solid. |
| **Credit-limit on non-OM payment reduction/delete** | **YES** — `payments_before_write` (`0059:303-314`) + `payments_before_delete` (`0051:329-341`) | None pre-submit | Solid in DB; triggers non-atomic stamp corruption on delete (**P6**). |
| **Backdating per role (Owner only, no future dates)** | **YES** — `payments_insert_today` (`0004:26`, `0059:326-346`) | Date field shown to `isOwner` only (`PaymentsPage.tsx:706`) | Solid in DB; `monthOptions()` still includes unusable next month (`:79`). |
| **`kind` immutability on edit** | **NO (UI-ONLY!)** — `payments_before_write` (`0059:273-290`) does NOT check `new.kind is distinct from old.kind` | **YES** (`PaymentsPage.tsx:120-124, 387`) | **P13 (MEDIUM):** direct PostgREST `UPDATE` can freely flip `kind` (`regular` ↔ `old_debt`). |
| **`change_reason >= 2` chars on edit/delete** | **PARTIAL** — `zzz_payments_change_reason` (`0055:91, 111`) checks non-blank (`>= 1` char), not `>= 2` | **YES** (`PaymentsPage.tsx:371, 408` requires `>= 2`) | **P14 (LOW):** direct PostgREST `UPDATE`/`DELETE` accepts a 1-char reason `'x'`. |
| **Paused (inactive) agent payment policy** | **ALLOWED** — `payments_before_write` (`0059:251-270`) blocks `closed_at`/`archived_at`, allows `active = false` | **BLOCKED** — `PaymentsPage.tsx:732` filters `agents.filter((a) => a.active)` | **P15 (MEDIUM):** UI prevents collecting old debt from paused (inactive) agents even though DB permits it and debt remains owed. |
| **Agent edit/delete notifications for standalone payments** | **OM ONLY** — `notify_on_payment_change` (`0054:1251-1343`) never notifies the agent | — | **P16 (MEDIUM):** agent gets a receipt on payment create (`0054:650-669`), but **zero** update/cancellation notice if that payment is later shrunk or deleted! |

#### **P13 (MEDIUM) — `agent_payments.kind` immutability is UI-only (not enforced in Postgres)**
- **Evidence:** `PaymentsPage.tsx:120-124` documents `kind` as immutable after creation; `payments_before_write()` (`0059:273-290`) enforces immutability on `payment_date`, `created_at`, `created_by`, and `source_entry_id`, but omits `kind`.
- **Failing scenario:** Any staff user (on own same-day payment) or OM sending a direct PostgREST `PATCH` to `agent_payments` can change `kind` from `'old_debt'` to `'regular'` (or vice versa), bypassing the UI rule.

#### **P14 (LOW) — `zzz_payments_change_reason` allows 1-char reasons on direct `UPDATE`/`DELETE`**
- **Evidence:** `supabase/migrations/0055_package_c.sql:91, 111` checks `btrim(coalesce(..., '')) = ''` (1 char passes), unlike `PaymentsPage.tsx:371, 408` (`>= 2` chars) and `daily_entries` after Pack E M7 (`0063:582`).
- **Failing scenario:** Direct PostgREST `UPDATE` or stamped `DELETE` on `agent_payments` with `change_reason = 'a'` succeeds in DB.

#### **P15 (MEDIUM) — `PaymentsPage` hides paused (`active = false`) agents from the dropdown, blocking old-debt collection even though DB allows it**
- **Evidence:** `PaymentsPage.tsx:732` (`agents.filter((a) => a.active)`) vs `payments_before_write()` (`0059:262-269`, which blocks only `closed_at` / `archived_at`, intentionally allowing payments from paused agents).
- **Failing scenario:** Owner pauses an agent (`active = false`) who still owes `300,000 MMK` and stops deliveries; when the agent comes to pay off `100,000 MMK`, staff/owner cannot select the agent on `/payments` without temporarily reactivating them.

#### **P16 (MEDIUM) — Standalone payment edit/delete sends ZERO update or cancellation notification to the agent**
- **Evidence:** `create_standalone_payment()` (`0054:650-669`) sends the agent a receipt notification (`"ပေးချေငွေ ... လက်ခံပြီး"`), whereas `notify_on_payment_change()` (`0054:1251-1343`) notifies ONLY `om_recipients(v_actor)` and sends nothing to the agent (unlike `notify_on_entry_change()` at `0054:1151-1237`).
- **Failing scenario:** Staff records `100,000 MMK` for Agent A (agent's phone immediately receives the `100,000` receipt). Ten minutes later staff edits it down to `10,000 MMK` or deletes it → Agent A's notifications still show only the original `100,000` receipt with zero edit/cancellation notice.

---

## 4. Performance (Collections @ 22+ Agents & ~10k+ Payments; Payments List)

#### **P17 (HIGH) — `PaymentsPage.load()` downloads ALL ~10,000+ `agent_payments` (`select('*')`, unindexed `created_at desc`) on EVERY mount, save, edit, and delete, then filters by month in the browser**
- **Evidence:**
  - `PaymentsPage.tsx:185-195`: calls `fetchAll` on `agent_payments` with `select('*')` and **no date filter** (`ORDER BY created_at DESC`), then filters `monthFilter` purely in JS (`:176-182`).
  - There is **no index on `agent_payments (created_at desc)`** (`0060` added `(payment_date desc, created_at asc, id asc)`).
  - Every save (`:350`), edit (`:401`), and delete (`:435`) calls full `load()`, re-fetching all ~10,000+ `agent_payments`, all `agents` (`select('*')`), `fetchStaffDirectory()`, and (for agent role, `:211-219`) all lifetime `daily_entries` (`select('*')`).
  - Both mobile `<ul>` (`:904`) and desktop `<table>` (`:928`) mount simultaneously (up to 400 row subtrees).
- **Failing scenario:** Recording one `50,000 MMK` collection on mobile cellular triggers 10+ sequential 1,000-row PostgREST pages (`select('*')`) just to refresh the current month's list.
- **`❓` for Muse:** Measure live `agent_payments` total row count, current-month row count, and `EXPLAIN ANALYZE SELECT * FROM public.agent_payments ORDER BY created_at DESC LIMIT 1000`.

#### **P18 (HIGH) — `CollectionsPage` mount runs (a) N+1 `agent_outstanding(a.id)` loop inside `collections_summary()` AND (b) an unfiltered full-table download of ALL ~10,000+ `agent_payments`**
- **Evidence:**
  - `supabase/migrations/0021_collections_aggregation.sql:68`: `collections_summary()` executes `agent_outstanding(a.id)` per agent (4 inner queries × 22+ agents = 88+ scans on top of its 3 grouped subqueries!).
  - `CollectionsPage.tsx:169-172, 232-245`: initial filter state is `fAgent = ''`, `fFrom = ''`, `fTo = ''`, `fBy = ''` — so EVERY mount of `/collections` downloads the **entire `agent_payments` table** (~10,000+ rows across 10+ sequential pages via `fetchPaymentsFiltered`), ordered `payment_date desc, created_at desc, id desc` (`:107-109`, opposite `created_at` direction from `0060`'s index `(payment_date desc, created_at asc, id asc)`).
  - Expanding one agent's ledger (`CollectionsPage.tsx:248-280`) downloads ALL lifetime `daily_entries`, `agent_payments`, and `write_offs` for that agent (`ORDER BY created_at ASC, id ASC`, which does not match `(agent_id, *_date desc)` indexes).
  - Both mobile `<ul>` (`:699`) and desktop `<table>` (`:719`) mount simultaneously for the report list.
- **Failing scenario:** Owner taps `/collections` on a phone just to check who owes money in the wallet stack — behind the scenes the phone runs an N+1 RPC AND downloads 5 years of `agent_payments` (~10k+ rows) for the bottom report table.
- **`❓` for Muse:** Measure live `EXPLAIN ANALYZE SELECT * FROM public.collections_summary();`, live `/collections` mount payload/time for unfiltered `fetchPaymentsFiltered`, and max row count for the busiest single agent's expanded ledger.

---

## 5. Phone UX (Wallet Stack Behaviour on 360px Phone & Payments Form)

*(Wallet-stack design language preserved as owner-approved; only behavioural and legibility defects listed below.)*

#### **P19 (HIGH) — Wallet-stack behavioural & legibility defects on 360px phones in sunlight**
- **Evidence & concrete failure cases (`CollectionsPage.tsx:32, 189, 441-624`, `cardFace.ts:24-48`):**
  1. **60px stacked strip clips wrapping names (`:463, 471-502`):** On mobile, card height is `168px` and stacked `marginTop` is `-108px`, leaving `60px` (`44px` inside `p-4` padding). When an agent has a long Burmese name + `code` + `(ပိတ်ထားသည်)` beside a large figure (`12,500,000 ကျပ်`), the name wraps to 2 lines and line 2 is clipped behind the card below. (On `lg:` desktop, `h-[184px]` with `-108px` leaves `76px`, exposing the top of the card body behind the next card.)
  2. **Overpaid vs owed indistinguishable in sunlight on collapsed strip (`:484-488`):** The collapsed top-right figure displays `formatMMK(Math.abs(t.outstanding))` with **no `+`/`−` sign and no `"ပိုပေး"` label** — relying solely on a colour tint (`emerald-800` on gold, `emerald-700` on white, `emerald-300` on black) that washes out outdoors (`❓` real-phone sunlight check for Muse).
  3. **Gold-card low contrast in sunlight (`cardFace.ts:24-30`):** `tier.faint` (`text-stone-800/60`) and `tier.sub` (`text-stone-800/75`) sit directly over the darkest bottom-right band (`#C9A227` → `#9A7B1C`) of the gold gradient (`❓` real-phone sunlight check for Muse).
  4. **Open-card sliding & scroll behaviour (`:457-468, 523-536`):** Good news first — `prevOpen` sets `marginTop: 12` on the card directly below an open card, so the card below does **NOT** slide over the detail body. **However:** (a) collapsing a card (`setOpenId(null)`) or opening another card does **NOT** reset `expandedId`, leaving a 100-row ledger mounted inside the collapsed card; (b) switching from a lower open card to an upper card collapses the lower body and shifts scroll position without scrolling the newly opened card into view; (c) collapsed bodies use `aria-hidden={!open}` without `inert` or `tabIndex={-1}`, leaving the hidden `အသေးစိတ် စာရင်း` button keyboard-focusable inside every collapsed card.
  5. **Sub-44px detail button (`:32`):** `detailBtnCls` (`အသေးစိတ် စာရင်း`) is `min-h-[40px]`, below the 44px touch target floor.
  6. **Unordered, unsearchable stack (`:189, 441`):** Stack renders in `created_at` order with no search or "owes debt" filter (the `fAgent` dropdown at `:630` filters only the bottom report table, not the stack).

#### **P20 (MEDIUM) — Payments form & list phone UX gaps (touch targets, cursor jump, keyboard fold, missing filters/timestamps)**
- **Evidence:**
  - `PaymentsPage.tsx:467, 479`: row `ပြင်ရန်` / `ဖျက်ရန်` buttons are `min-h-[40px]` (below 44px).
  - `PaymentsPage.tsx:600-605, 767-776`: raw `<input value={formatMoneyInput(...)} />` instead of caret-preserving `<MoneyInput>` (`❓` real-phone cursor-jump check).
  - `PaymentsPage.tsx:765-793`: amount input shares a `grid-cols-2` row with `နည်းလမ်း` (~147px wide on a 360px phone, tight for 7-digit MMK figures).
  - `PaymentsPage.tsx:832`: confirmation panel does not scroll into view when opened (`❓` real-phone keyboard-fold check).
  - `PaymentsPage.tsx:871-985`: list has no "Today" toggle, no agent/method filter, no month totals strip, no 12-hour AM/PM timestamps (date only), no `"ပိတ်ထား"` lock explanation on non-editable rows, and `monthOptions()` (`:79`) still includes unusable next month (`m + 1`).

---

## 6. Terminology & Format

| Check | Result | Exact Evidence |
|---|---|---|
| Any `ဘူး` left? | **0 occurrences** (clean!) | Verified via `rg "ဘူး"` across `PaymentsPage.tsx`, `CollectionsPage.tsx`, `cardFace.ts`. |
| 12-hour AM/PM times? | **Missing everywhere on both pages** | `PaymentsPage.tsx:915, 959` and `CollectionsPage.tsx:593, 707, 740` display date only (`YYYY-MM-DD`), never `created_at` 12h AM/PM time. |
| Burmese typos | **5 typos** | `CollectionsPage.tsx:504, 564` (`'ကျန်ကြွေ'` missing `း`, rendered on EVERY wallet card!), `:695` (`'မှတ်တမ်'`); `PaymentsPage.tsx:899` (`'မှတ်တမ်'` ×2) (**P21**). |
| Factory vs agent viewpoint | **Mixed on Payments; Collections OK (except ledger label)** | `PaymentsPage.tsx:803, 852` shows agent-side **`ကျန်ပေးရန်`** ("Still to pay") on the staff/owner form; toast (`:330, 333`) uses `ပိုပေးငွေ`/`ပုံမှန် ကောက်ငွေ` instead of unified `ပိုပေးထားငွေ`; `CollectionsPage.tsx:343` labels ALL `agent_payments` rows `'ကြွေးကောက်'` even when `kind = 'regular'` advance; `CollectionsPage.tsx:658, 666` uses `'ရက်စ မှ'`/`'ရက်စ အထိ'`. Agent view on `/payments` properly uses `ငွေပေးချေမှုများ` / `ကျွန်ုပ်၏ ပေးချေငွေ မှတ်တမ်းများ` (`:682-685`). (**P21**) |
| English `i18nDict` coverage | **3 untranslated strings verified via `toEnglish()`** | `PaymentsPage.tsx:836-840` (`ထံမှ`, `ဖြင့်` stay Burmese in confirmation sentence!) and `CollectionsPage.tsx:504, 564` (`ကျန်ကြွေ` stays Burmese on every wallet card!) (**P21**). |

#### **P21 (MEDIUM) — Typos (`ကျန်ကြွေ`, `မှတ်တမ်`), untranslated English-mode strings (`ထံမှ`, `ဖြင့်`, `ကျန်ကြွေ`), missing 12-hour AM/PM timestamps, and mixed viewpoint labels**
- **Evidence:**
  - `toEnglish()` on `PaymentsPage.tsx:836-840` renders: `"Agent A ထံမှ 50,000 MMK (50,000 MMK) Cash ဖြင့် Mg Mg will be recorded as received."`
  - `toEnglish()` on `CollectionsPage.tsx:504, 564` renders raw Burmese **`"ကျန်ကြွေ"`** on every card face and every open card footer.
  - `PaymentsPage.tsx:803, 852` displays `"ကျန်ပေးရန်"` ("Still to pay") to staff/OM instead of factory-viewpoint `"ကြွေးကျန်"`.
  - Neither page displays 12-hour AM/PM `created_at` timestamps on any payment or ledger row.
- **Failing scenario:** In English mode, every wallet card on `/collections` displays untranslated `"ကျန်ကြွေ"`, and the confirmation box on `/payments` displays broken mixed Burmese/English with the amount printed twice. Two same-day payments for the same agent cannot be told apart by time.

---

## 7. What's Missing (vs Old Lovable App & Daily Collection Workflow)

#### **P22 (MEDIUM) — Parity & daily collection workflow gaps vs `docs/OLD-APP-INVENTORY.md §1.4`**
1. **No factory-wide grand total receivable header on `/collections`** (`OLD-APP-INVENTORY.md §1.4` had a grand total owed header above the agent list; `CollectionsPage.tsx` has none).
2. **Collections report has no default date range, no `agent count` stat, and no cash-vs-digital method breakdown** (`OLD-APP-INVENTORY.md §1.4` defaulted the report to current month with total collected, record count, and agent count; `CollectionsPage.tsx:170-171, 688-691` defaults to all-time and shows only count + single sum).
3. **No quick navigation from an open Collections card to `/agents/:id` or `/payments`** (`CollectionsPage.tsx:528-570` offers only `အသေးစိတ် စာရင်း` toggle).
4. **No Today toggle, agent/method/standalone filter, or totals strip on `/payments`** (`PaymentsPage.tsx:871-888` has only a Month dropdown + row count).
5. **No offline queue on `/payments`** (covered in **P9** — staff collecting old debt in dead zones cannot queue a payment).
6. **No way to record a payment from a paused (`active = false`) agent via `/payments`** (covered in **P15**).

---

## 8. Ranked Defect List (By Severity)

### HIGH (11)
1. **P1 (HIGH)** — **Collections expanded ledger & 4-box breakdown omit `agent_damage_charges`, disagreeing with `agent_outstanding()` on the same card** (`CollectionsPage.tsx:248-280, 308-373, 537-570`, `0042:198-203`).
2. **P2 (HIGH)** — **`collections_summary()` omits `agent_damage_charges` in bounded-range outstanding and returns no `damage_charges` column** (`0021:43-99`).
3. **P3 (HIGH)** — **Collections report `fBy` filter filters by `created_by` only, ignoring `received_by` cash attribution** (`CollectionsPage.tsx:113, 411, 644-657`).
4. **P4 (HIGH)** — **Payments allows blind confirmation when `agentBalance === null`, falsely claims `"ကြွေးရှင်းပြီး"` on 0/credit balances in confirmation, and mislabels advance as `"ပုံမှန် ကောက်ငွေ"` in toast** (`PaymentsPage.tsx:257-270, 333, 796, 845-859`).
5. **P5 (HIGH)** — **Entry-linked payments lose their linked indicator on past-day rows on staff/OM Payments view, and duplicate the exact same note text as synthetic `entry:` rows on Agent view** (`PaymentsPage.tsx:189-244, 447-461`).
6. **P9 (HIGH)** — **Zero duplicate protection, zero `client_request_id` idempotency, and zero offline queue on `PaymentsPage`** (`PaymentsPage.tsx:295-352`).
7. **P10 (HIGH)** — **Zero abnormal-amount or large-overpayment warning on `PaymentsPage` (create or edit)** (`PaymentsPage.tsx:574-671, 766-867`).
8. **P11 (HIGH)** — **`received_by` persists silently across saves with no visual callout, and no guard against recording delivery cash on Payments by habit** (`PaymentsPage.tsx:343-348, 703-793`).
9. **P17 (HIGH)** — **`PaymentsPage.load()` downloads ALL ~10k+ `agent_payments` (`select('*')`, unindexed `created_at desc`) on every mount/save/edit/delete and filters by month in the browser** (`PaymentsPage.tsx:176-249`). *(Live counts & plan `❓` for Muse.)*
10. **P18 (HIGH)** — **`CollectionsPage` mount runs N+1 `agent_outstanding(a.id)` loop inside `collections_summary()` AND downloads ALL ~10k+ `agent_payments` unfiltered** (`0021:68`, `CollectionsPage.tsx:169-172, 232-280`). *(Live timings `❓` for Muse.)*
11. **P19 (HIGH)** — **Wallet-stack phone UX defects: 60px strip clips 2-line names, collapsed strip hides overpaid sign (colour-only in sunlight), gold-tier contrast in sunlight (`❓`), stale `expandedId`/scroll jump/focusable hidden buttons, 40px detail button, unsearchable `created_at`-ordered stack** (`CollectionsPage.tsx:32, 189, 441-624`, `cardFace.ts:24-48`).

### MEDIUM (10)
12. **P6 (MEDIUM)** — **`PaymentsPage.onDelete()` uses two non-atomic client calls (`UPDATE` then `DELETE`), leaving live rows corrupted with `change_reason` if `DELETE` fails (`credit_limit` or network drop)** (`PaymentsPage.tsx:405-437`, `0051:329-341`).
13. **P7 (MEDIUM)** — **`PaymentsPage.load()` has no error handling (can freeze on `loading = true`) and ignores `r.agent_name` snapshots; `CollectionsPage` caches expanded ledgers forever** (`PaymentsPage.tsx:156-249, 909, 949`, `CollectionsPage.tsx:249`).
14. **P8 (MEDIUM)** — **`PaymentsPage` confirmation prints amount twice (`"50,000 ကျပ် (50,000 ကျပ်)"`) and `payDate`/`max` go stale past midnight** (`PaymentsPage.tsx:153, 711, 837-843`).
15. **P12 (MEDIUM)** — **Payments agent `<select>` omits `code`/search; inline edit lacks resulting-balance preview & confirmation; split standalone payments create unlinked paired rows** (`PaymentsPage.tsx:188, 529-672, 721-737`, `0054:597-619`).
16. **P13 (MEDIUM)** — **`agent_payments.kind` immutability on edit is UI-only (not enforced in `payments_before_write()`)** (`PaymentsPage.tsx:120-124`, `0059:273-290`).
17. **P15 (MEDIUM)** — **`PaymentsPage` hides paused (`active = false`) agents from dropdown even though DB allows collecting debt from them** (`PaymentsPage.tsx:732`, `0059:251-270`).
18. **P16 (MEDIUM)** — **Standalone payment edit/delete sends zero update/cancellation notification to the agent** (`0054:650-669, 1251-1343`).
19. **P20 (MEDIUM)** — **Payments form/list phone UX gaps: 40px row buttons, non-caret-preserving comma input (`❓`), half-width amount box, no confirm scroll-into-view (`❓`), next-month slot in `monthOptions()`** (`PaymentsPage.tsx:79, 467, 479, 600-605, 765-793, 832`).
20. **P21 (MEDIUM)** — **Typos (`ကျန်ကြွေ`, `မှတ်တမ်`), untranslated English strings (`ထံမှ`, `ဖြင့်`, `ကျန်ကြွေ`), missing 12h AM/PM timestamps on both pages, agent-viewpoint `ကျန်ပေးရန်` on staff Payments form, `'ကြွေးကောက်'` label on regular advance ledger lines** (`PaymentsPage.tsx:330-333, 803, 836-840, 852, 899, 915, 959`, `CollectionsPage.tsx:343, 504, 564, 593, 658-666, 695, 707, 740`).
21. **P22 (MEDIUM)** — **Daily workflow & old-app parity gaps: no grand-total receivable header on Collections, no default month / agent count / method split in Collections report, no link from Collections card to `/agents/:id` or `/payments`, no Today/agent/method filters or totals strip on Payments** (`CollectionsPage.tsx:170-171, 440, 528-570, 688-691`, `PaymentsPage.tsx:871-888`, `OLD-APP-INVENTORY.md §1.4`).

### LOW (1)
22. **P14 (LOW)** — **`zzz_payments_change_reason` accepts a 1-character reason on direct `UPDATE`/`DELETE` while UI requires ≥ 2 chars** (`0055:91, 111`, `PaymentsPage.tsx:371, 408`).

### Items Marked `❓` for Muse (Live DB & Real Phone Verification)
1. Live `EXPLAIN ANALYZE SELECT * FROM public.collections_summary();` timing (**P18**).
2. Live `agent_payments` total row count, current-month row count, and `EXPLAIN ANALYZE SELECT * FROM public.agent_payments ORDER BY created_at DESC LIMIT 1000` (**P17**, **P18**).
3. Live busiest single agent's combined `daily_entries + agent_payments + write_offs + agent_damage_charges` row count for expanded ledger (**P18**).
4. Live count of agents with non-zero `agent_damage_charges` (to see how many live Collections cards/ledgers currently diverge on **P1**).
5. Physical phone (360–390px, bright sunlight): wallet-stack 60px top-strip name wrapping/clipping, gold-tier text contrast & overpaid colour legibility without sign (**P19**), and Payments comma-input cursor jump + confirmation fold visibility (**P20**).

---

## 9. What Genuinely Works Well

- **Atomic standalone payment split (`create_standalone_payment`, `0054`):** Computing `old_debt` vs `regular` live in Postgres inside one transaction with one unified OM notice and one agent receipt eliminates partial-save and duplicate-notification bugs.
- **Entry-linked payment protection in Postgres (`0051`/`0059`):** `payments_before_write` and `payments_before_delete` strictly block direct client edits or deletes of `source_entry_id != null` rows (`linked_payment_immutable`), guaranteeing a staff member can never accidentally orphan or break a delivery entry's linked cash.
- **Strong DB-enforced payment security rules:** Same-day edit/delete for all roles including Owner (`0003`/`0051`), Rule A own-row edit/delete (`0045`), staff own-visibility (`0046`), month lock for all roles (`0051`), active-staff receiver guard (`0052`/`0058`), `method` allow-list (`0055`), and staff `credit_limit` protection on payment reduction/delete (`0051`/`0059`) are all enforced in Postgres.
- **Wallet-stack open-card spacing (`prevOpen`):** Setting `marginTop: 12` on the card immediately below an open card (`CollectionsPage.tsx:457-463`) reliably prevents the next card from sliding over the expanded detail body, and fixed lifetime-sales card tiers (`cardFace.ts` + `0040` `my_card_tier`) stay consistent across owner and agent views (with closed agents forced black).
- **Zero legacy `ဘူး` spelling:** Both pages cleanly use `ဗူး`.
- **Clean agent-side page title & edit diff preview:** `/payments` flips its title/subtitle cleanly to agent viewpoint for agent logins (`PaymentsPage.tsx:682-685`), and inline payment editing (`:549-573, 634-646`) renders a clear `before → after` field diff and disables save when nothing changed.

---

## 10. Plain-Burmese Summary for the Owner

ငွေကောက်ခံမှုများ (Payments) နဲ့ ကောက်ခံမှုနှင့် ကြွေးစာရင်း (Collections) စာမျက်နှာ နှစ်ခုလုံးမှာ တစ်ရက်တည်း ပြင်/ဖျက်ခွင့်၊ ပိတ်ပြီးလ ကာကွယ်မှု၊ ရေပို့မှတ်တမ်းနဲ့ တွဲထားတဲ့ငွေကို တိုက်ရိုက် မဖျက်နိုင်အောင် တားဆီးမှုနဲ့ wallet card အောက်က ကတ်အပေါ် ထပ်မတက်အောင် ချိန်ညှိမှုတွေ ကောင်းကောင်း အလုပ်လုပ်နေပါတယ်။ ဒါပေမဲ့ ငွေစာရင်းတိကျမှုနဲ့ ဝန်ထမ်းအမှား ကာကွယ်မှုမှာ အရေးကြီးတဲ့ အားနည်းချက်ကြီးတွေ တွေ့ရပါတယ် — (၁) Collections ရဲ့ အသေးစိတ် ledger နဲ့ ခွဲခြမ်းစာရင်း ၄ ကွက်မှာ ပျက်စီးမှုဒဏ်ကြေး (`agent_damage_charges`) မပါလို့ ကတ်ခေါင်းစဉ်က `agent_outstanding()` ကြွေးကျန်ဂဏန်းနဲ့ ledger နောက်ဆုံးလက်ကျန် မကိုက်ညီဖြစ်နေပြီး၊ Collections report ရဲ့ ဝန်ထမ်းစစ်ထုတ်မှုကလည်း `received_by` (ငွေလက်ခံသူ) အစား `created_by` (စာရင်းထည့်သူ) နဲ့ပဲ စစ်နေပါတယ်၊ (၂) Payments စာမျက်နှာမှာ ထပ်ထည့်မိတာ စစ်ပေးခြင်း (duplicate check)၊ idempotency၊ ပမာဏ မှားရိုက် (ဥပမာ 50,000 အစား 500,000) သတိပေးချက်နဲ့ offline queue လုံးဝမရှိသေးသလို၊ ငွေလက်ခံသူ နာမည် မပြန်ပြောင်းမိရင် နောက်မှတ်တမ်းအကုန် လူမှားသွားနိုင်ပြီး၊ ဖျက်တဲ့အခါ UPDATE + DELETE နှစ်ဆင့်ခွဲလုပ်ထားလို့ တစ်ဝက်ပျက်နိုင်ပါတယ်၊ (၃) စာမျက်နှာ နှစ်ခုလုံး ဖွင့်တိုင်း/သိမ်းတိုင်း နှစ်ပေါင်းများစွာစာ `agent_payments` အားလုံး (၁၀,၀၀၀ ကျော်) နဲ့ `collections_summary()` N+1 loop ကို ပြန်ဆွဲနေလို့ နှေးနိုင်ပြီး၊ ဖုန်းပေါ်က wallet card မှာ `'ကျန်ကြွေ'` စာလုံးပေါင်းမှား (English mode မှာလည်း ဘာသာမပြန်ဘဲ ပေါ်နေ)၊ ခေါင်းစဉ် 60px ထဲမှာ နာမည်ရှည်ရင် ပြတ်နိုင်မှုနဲ့ အချိန် (AM/PM) မပါမှုတွေ ရှိနေပါတယ်။ Live database အမြန်နှုန်းနဲ့ ဖုန်းအစစ်ပေါ်က မြင်ကွင်းအချို့ကို Muse ဆီက အတည်ပြုချက်ယူပြီးမှ ပြင်ဆင်မယ့် အစီအစဉ်ကို အတူဆုံးဖြတ်သင့်ပါတယ်။
