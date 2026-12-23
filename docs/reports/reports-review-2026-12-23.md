# Fix Pack J — Reports Page Audit & Live Review (Docs-Only)

- **Date:** 2026-12-23
- **Branch:** `docs/reports-review-2026-12-23` (docs-only — zero app code, zero migrations, zero live DB mutations)
- **Base:** `main` @ `e45bf4b` (migrations `0001`–`0067`, Fix Packs A–I merged and live)
- **Live Supabase Target:** `water-factory` (`mliiwrwbbxzhjegyivfz`, `ap-northeast-2`, Postgres `17.11`, `ACTIVE_HEALTHY`) — **read-only verified**
- **Contract:** `SPEC.md` + `AGENTS.md` + owner policies (360px one-handed human-error protection; digital money goes directly to factory bank account; no live apply or PR merge without explicit owner approval)

---

## 1. ပိုင်ရှင်အတွက် အကျဉ်းချုပ် (Plain-Burmese Summary)

**ဘာကြောင့် Reports မှာ အမှားကြီးတွေ ရှိနေတာလဲ?**
Reports ရဲ့ core SQL RPC ၄ ခု (`_report_aging_rows`, `report_range`, `report_months`, `report_aging`) ဟာ **migration `0020` ကတည်းက တစ်ခါမှ မပြင်ရသေးပါဘူး**။ အဲဒီနောက်ပိုင်း ထည့်ခဲ့တဲ့ ပျက်စီးဗူး/ပစ္စည်းကြေး (`0042`), `received_by` ငွေလက်ခံသူ (`0052`), `agent_held` ဗူးလက်ကျန် (`0053`), `credit_refund` + closed agent စည်းမျဉ်း (`0065`), ငွေသား/ဒစ်ဂျစ်တယ် ခွဲခြားမှု (`0066`) တစ်ခုမှ Reports ထဲ မပါသေးပါဘူး။

**Live Supabase (`water-factory`) ပေါ်မှာ တကယ်တိုင်းတာတွေ့ရှိတဲ့ ကိန်းဂဏန်း ကွာဟချက်များ (Live Proof):**
1. **ကြွေးကျန် (`receivable`) မှာ 4,700,500 ကျပ် လွဲနေပါတယ် (`J1`):** Live မှာ `agent_damage_charges` **655 ခု = 4,700,500 ကျပ်** ရှိပေမဲ့ Reports (`0020`) က လုံးဝ မထည့်တွက်လို့ Canonical ledger (`agent_outstanding` / Home / Collections) နဲ့ 4,700,500 ကျပ် ကွာနေပြီး Aging (`d30`/`d60`/`d60p`) နဲ့ အမြတ် (`profit`) ထဲမှာလည်း ပျောက်နေပါတယ်။
2. **ကိုယ်စားလှယ် လက်ထဲဗူး (`bottles`) မှာ +1,343 ဗူး ပိုတွက်နေပါတယ် (`J2`):** Canonical `agent_held()` (`0053`) က **3,254 ဗူး** ဖြစ်ပေမဲ့ Reports (`0020`) က **4,597 ဗူး** ပြနေပါတယ် (ပျက်စီးပျောက်ဆုံးဗူး `destroys_bottle` နဲ့ `agent_loss_waived` တွေကို မနုတ်ထားလို့ပါ)။
3. **ဝန်ထမ်း စွမ်းဆောင်ရည် (`employeePerf`) မှာ 99.9% လူမှားတပ်နေပါတယ် (`J3`):** Live မှာ `daily_entries` **13,244 / 13,256 ခု** နဲ့ `agent_payments` **10,208 / 10,212 ခု** က `received_by <> created_by` ဖြစ်နေပေမဲ့ Reports က ငွေလက်ခံသူ (`received_by`) မဟုတ်ဘဲ စာရိုက်သူ (`created_by`) နာမည်နဲ့ပဲ ပေါင်းပြနေပြီး၊ ငွေသားနဲ့ ဒစ်ဂျစ်တယ် (`KBZPay`/`WavePay`/`Bank` 18 ခု) လည်း မခွဲထားပါ။
4. **နှစ်အလိုက် ၁၂ လ အမြတ်/အရှုံး (`trendYear`) မှာ ရှုံးငွေအတု ပြနိုင်တဲ့ Bug (`J4`):** ပိုင်ရှင်က အပေါ်က ရက်စွဲကို ဥပမာ ဇန်နဝါရီလ ပဲ ကြည့်ထားပြီး အောက်က နှစ်အလိုက် ၁၂ လ (`SPEC.md` requirement) ကို ဖွင့်လိုက်ရင် `p_cap` က ဇန်နဝါရီ ၃၁ မှာ ပြတ်နေလို့ ဖေဖော်ဝါရီ–ဒီဇင်ဘာ အရောင်းတွေ `0` ဖြစ်ပြီး စရိတ်/လစာချည်းပဲ တွက်ကာ **အရှုံးအတု** ပြပါမယ်။ Network error တက်ရင်လည်း error မပြဘဲ ၁၂ လလုံး `0` တွေ အတုပြထားပါတယ် (`J7`)။
5. **ကြွေးပယ်ဖျက် (`write_offs`) Form မှာ လူမှားနိုင်ခြေ အမြင့်ဆုံး (`J6`):**
   - **အတည်ပြုချက် (Confirmation panel) လုံးဝ မပါပါ** — `"သိမ်းရန်"` တစ်ချက် မှားနှိပ်မိတာနဲ့ ငွေပယ်ဖျက်မှု တိုက်ရိုက်ဝင်သွားမယ်။
   - ကိုယ်စားလှယ်ရဲ့ **လက်ရှိ ကြွေးကျန် ဘယ်လောက်လဲ မပြထား**လို့ ကြွေးထက်ပိုပြီး ပယ်ဖျက်မိနိုင်ပါတယ်။
   - **ခဏရပ်ထားတဲ့ (`active = false`) ကိုယ်စားလှယ်တွေကို dropdown ထဲက ဖျောက်ထား**လို့ တကယ် ကြွေးပယ်ဖျက်ရလေ့ရှိတဲ့ ရပ်ထားသူတွေကို ရွေးလို့ မရပါ။
   - `<MoneyInput>` မသုံးထား၊ `client_request_id` idempotency မရှိ၊ `month_locks` ကြိုမပြထားပါ။
6. **Closed Agent Credit Ghost Liability + 360px ဖုန်း UX + စာလုံးထပ်/ဘာသာပြန် (`J5`, `J8`–`J20`):**
   - `0065` နောက်ပိုင်း စာရင်းပိတ်ပြီး advance credit ပြန်အမ်းပြီးသား agent တွေကို Reports က `receivable_raw` / `"ပိုပေးထားငွေ"` ထဲ ပြန်ပေါင်းမိနေမယ် (`J5`)။
   - ဖျက်ပြီးသား agent နာမည်မှာ `(ဖျက်ပြီး) (ဖျက်ပြီး)` ၂ ခါထပ်ပြနေ (`J14`)၊ 360px ဖုန်းမှာ Aging `grid-cols-3` နဲ့ Date `grid-cols-2` ကျဉ်းလွန်း (`J13`)၊ `ပါဝင်သည်လ` သတ်ပုံမှား + English mode မှာ မြန်မာစာကျန် (`J18`)။

---

## 2. Live Supabase Read-Only Verification (`mliiwrwbbxzhjegyivfz`)

### 2.1 Live Data Snapshot & Exact Measured Drift
Measured via read-only `execute_sql` on `2026-12-23`:

| Metric | Live Canonical (`0042`/`0053`/`0062`/`0066`) | Live Reports (`0020`) | Measured Drift |
|---|---:|---:|---:|
| Open-agent raw receivable (`SUM(agent_outstanding)`) | `-250,586,060` MMK | `-255,286,560` MMK | **`+4,700,500` MMK** (missing 655 damage charges) |
| Open-agent floored receivable (`SUM(max(0, out))`) | `30,000` MMK | `30,000` MMK (test data only; diverges whenever any indebted agent has damage charges) | Depends on indebted agent damage charges |
| Open-agent held bottles (`SUM(agent_held)`) | `3,254` ဗူး | `4,597` ဗူး | **`+1,343` ဗူး overcount** |
| Delivery entries with `received_by <> created_by` | `13,244 / 13,256` (99.91%) | Attributed to `created_by` | **99.91% misattributed in `employeePerf`** |
| Payments with `received_by <> created_by` | `10,208 / 10,212` (99.96%) | Attributed to `created_by` | **99.96% misattributed in `employeePerf`** |
| Digital payments (`method <> 'cash'`) | `18` rows | Lumped with physical cash | Not separated in `collected` or `employeePerf` |
| `expenses` / `write_offs` / `payroll_runs` / `agent_settlements` | `0` / `0` / `0` / `0` | `0` | Clean test state |
| `agents` (`total` / `closed` / `archived`) | `22` / `0` / `0` | `22` | Healthy |

### 2.2 Live RPC ACLs & `write_offs` Security Check
- `_report_aging_rows`: `postgres=X/postgres; service_role=X/postgres` (properly revoked from `authenticated`/`anon`).
- `report_range`, `report_months`, `report_aging`: granted to `authenticated`, revoked from `anon`/`public`; all enforce `is_owner_manager()`.
- `public.write_offs`: RLS enabled (`is_owner_manager()` for write/delete, OM or own `agent_id` for select); has `writeoffs_attribution`, `writeoffs_audit`, `writeoffs_before_write_trg` (blocks closed/archived agents from `0065`), `writeoffs_fill_name`, `writeoffs_insert_today`, `writeoffs_month_lock`, `writeoffs_note_required` (`>= 2` chars), `writeoffs_notify`, `writeoffs_same_day`, `z_writeoffs_immutable_columns('created_at','created_by','writeoff_date','agent_id')`, `CHECK (amount > 0)`. **Missing:** `client_request_id` idempotency, optional cap/warning against over-write-off (`amount > agent_outstanding`).

---

## 3. Ranked Defect List (`J1`–`J20`) with `file:line` Evidence

### P0 — Critical (Confirmed Live Financial / Inventory Drift)

#### `J1` — `agent_damage_charges` Completely Missing from `report_range()`, `_report_aging_rows()`, and `report_months()` (**Live Drift: `4,700,500` MMK**)
- **Evidence:** `supabase/migrations/0020_report_aggregation.sql:46-96` (`_report_aging_rows`), `:148-228` (`report_range` `per_agent` & `totals`), `:352` (`profit`), `:415-473` (`report_months`). Zero references to `agent_damage_charges` (added in `0042`).
- **Impact:**
  1. `receivable`, `receivableRaw`, and `perAgent.receivable` disagree with `agent_outstanding()`, `collections_summary()` (`0064`), and `home_attention_counts()` (`0066`) by **4,700,500 MMK** on live data.
  2. `_report_aging_rows()` omits damage charges from both `bal.recv` AND the charge-date `walk` — an agent owing only damage charges shows `aging = 0` while owing money, and `report_aging(today).d60p` can disagree with `HomePage` `overdue60_amount`.
  3. Range summary & monthly trend have no `damageCharges` line / revenue accounting.

#### `J2` — `perAgent.bottles` Ignores Canonical `agent_held()` Bottle Deductions (**Live Drift: `+1,343 ဗူး`**)
- **Evidence:** `supabase/migrations/0020_report_aggregation.sql:152` (`sum(e.delivered_qty - e.returned_qty) as bottles`) vs canonical `public.agent_held()` in `supabase/migrations/0053_bottle_stock.sql:168-198` (subtracts `agent_damage_charges.qty WHERE destroys_bottle`, `agent_settlements (returned_bottles + missing_bottles)`, and `fleet_events WHERE kind = 'agent_loss_waived'`).
- **Impact:** Reports overstates bottles held by agents by **+1,343 ဗူး** (`4,597` vs canonical `3,254 ဗူး`) compared to Agents, Inventory, and Agent Monitor pages.

#### `J3` — `employeePerf` Attributes 99.9% of Live Collections to Wrong Person (`created_by` Instead of `received_by`) & Ignores Cash/Digital Split
- **Evidence:** `supabase/migrations/0020_report_aggregation.sql:290-300` (`e.created_by`, `p.created_by`), `src/pages/ReportsPage.tsx:927-966`.
- **Impact:** On live data, 13,244/13,256 entries and 10,208/10,212 payments have `received_by <> created_by`. Attributing cash & debt collections to `created_by` credits the office typist instead of the staff who actually received the money, contradicting `HandoverPage` (`0066`) and `HomePage` (`0066`). Furthermore, digital payments (`KBZPay`/`WavePay`/`Bank`, 18 live rows) are mixed into employee cash totals without separation (Owner Rule #3).

#### `J4` — Per-Year 12-Month Trend (`SPEC.md:30`) Caps Sales at `applied.to`, Producing Fake Losses for Later Months
- **Evidence:** `src/pages/ReportsPage.tsx:399-404`:
  ```ts
  supabase.rpc('report_months', {
    p_from_month: `${trendYear}-01`,
    p_months: 12,
    p_cap: applied.to,
    p_exp_cap: `${trendYear}-12-31`,
  })
  ```
- **Impact:** When Owner inspects e.g. January 2026 in the date range (`applied.to = 2026-01-31`) and opens the 2026 per-year 12-month view, `sales`/`write_offs`/`forfeiture` are cut off at `2026-01-31` while `expenses` (capped at `2026-12-31`) and `payroll` (uncapped!) show the full year — rendering fake massive losses for Feb–Dec. Per-year mode MUST pass `p_cap: ${trendYear}-12-31` (all 12 months of that year).

---

### P1 — High (Ledger Accuracy, Human-Error Safety, Error Honesty)

#### `J5` — Closed Agents (`closed_at IS NOT NULL`) & `credit_refund` (`0065 G1`) Corrupt `receivable`, `receivableRaw` ("ပိုပေးထားငွေ"), and Aging
- **Evidence:** `supabase/migrations/0020_report_aggregation.sql:46-66` (`_report_aging_rows` does not exclude settled agents), `:192-217` (`per_agent` zeroes `bottles`/`deposit` when `s.gkey is not null` but leaves `receivable` & `receivable_raw` non-zero!). Compare `0065`/`0066` `home_attention_counts()` (`where a.closed_at is null`).
- **Impact:** When an agent closes out with advance credit refunded via `agent_settlements.credit_refund` (`0065 G1`), their raw balance stays negative forever. `report_range()` then permanently counts already-refunded credit inside `receivableRaw` and `"ပိုပေးထားငွေ"` (`receivable - receivableRaw`), overstating factory liability! Once `s.gkey IS NOT NULL` (`settle_date <= p_to`), `receivable` and `receivable_raw` as of `p_to` must be `0`, and `_report_aging_rows(p_as_of)` must exclude agents settled `<= p_as_of`.

#### `J6` — Write-Off Form Has Zero Human-Error Guards (1-Tap Permanent Money Loss, Hides Paused Agents, No Balance Display, No `<MoneyInput>`, No Idempotency)
- **Evidence:** `src/pages/ReportsPage.tsx:538-576, 968-1016`:
  1. **No confirmation step**: 1 accidental tap on `"သိမ်းရန်"` immediately writes a permanent bad-debt write-off (cannot be deleted after today).
  2. **No selected-agent balance preview**: OM cannot see how much the agent actually owes (`agent_outstanding`), risking writing off MORE than the debt (turning bad debt into fake advance credit!).
  3. **Hides paused agents** (`:983`: `a.active && !a.closed_at`): paused (`active = false`) agents with unpaid debt — the exact agents most often needing write-offs — cannot be selected! (Should be `!a.closed_at && !a.archived_at`.)
  4. **Raw `<input>` instead of `<MoneyInput>`** (`:992-998`): caret jumps when editing comma-formatted amounts on 360px phone.
  5. **1-char note mismatch**: UI checks `!woNote.trim()` (`:551`), while DB `guard_writeoff_note` (`0059:646`) requires `>= 2` chars.
  6. **No `month_locks` warning**, **no `client_request_id` idempotency** (double-tap on flaky mobile can double write-off!), and **no `try/finally`** around `await load()` (`:573-575` can stick `woBusy = true` forever).

#### `J7` — Per-Year Trend Silently Swallows Errors and Displays Fake All-Zero Months (Error Honesty)
- **Evidence:** `src/pages/ReportsPage.tsx:407-419`: `catch` block silently fills all 12 months with `{ sales: 0, costs: 0, profit: 0 }` with zero error message and no Retry button.

#### `J8` — `load()` Missing Race Guard, Unpaginated `agents`/`profiles`, Stale `today`, and Silent Partial-Failure Behavior
- **Evidence:** `src/pages/ReportsPage.tsx:213, 261-319`:
  - No `loadSeqRef` race guard when changing date ranges rapidly.
  - `agents` (`select('*')`) and `profiles` (`select(...)`) do not use `fetchAll()` (silent 1,000-row cap) and have no `.order('id')` tie-breaker (`:272-273`); `bEn` and `dsp` lack `.order('id')` tie-breakers (`:280, 290`).
  - `today = todayYangon()` is evaluated on render with no midnight `visibilitychange`/`focus` rollover, and `load`'s `useCallback` deps omit `today` (`:319`).
  - If `load()` fails after initial load, stale `reportData` remains displayed below the error message without clearly marking it stale or offering a Retry button.

---

### P2 — Medium (Performance, Policy Alignment, Usability, Completeness)

#### `J9` — Cash vs Digital Breakdown Missing on Reports (`collected` Card & `employeePerf`) (Owner Rule #3)
- **Evidence:** `supabase/migrations/0020_report_aggregation.sql:167-174, 198, 290-328`, `src/pages/ReportsPage.tsx:644, 927-966`.
- **Impact:** Reports lumps physical cash (`daily_entries.amount_collected` + cash `agent_payments`) and direct-to-bank digital payments (`KBZPay`/`WavePay`/`Bank`) into one number. Adding `collectedCash` / `collectedDigital` on the `ကောက်ခံရငွေ` card (matching `HomePage` `0066`) and splitting cash vs digital in `employeePerf` keeps all money screens consistent with Owner Rule #3.

#### `J10` — `report_months()` Uses Non-Sargable `to_char(...) IN (...)` Forcing Full Table Scans
- **Evidence:** `supabase/migrations/0020_report_aggregation.sql:424, 431, 444, 451` (`and to_char(e.entry_date, 'YYYY-MM') in (select m from months)`).
- **Impact:** Prevents Postgres from using `daily_entries(entry_date)`, `expenses(expense_date)`, `write_offs(writeoff_date)`, `agent_settlements(settle_date)` indexes. Replacing with date-range bounds `>= v_start_date AND <= least(p_cap, v_end_date)` enables index scans across multi-year history (`SPEC.md:52` — business data is never deleted).

#### `J11` — `earliestYear` Truncated by `p_to` & Ignores Non-Entry Tables
- **Evidence:** `supabase/migrations/0020_report_aggregation.sql:373-377` (`select extract(year from min(entry_date)) from daily_entries where entry_date <= p_to`).
- **Impact:** Selecting an older range shrinks `yearOptions`; expenses/deposits/settlements earlier than first delivery are missed. Should compute global minimum year across business tables (independent of `p_to`), honoring `SPEC.md:30` ("open any past year at any time").

#### `J12` — Date Range Validation Missing (`from > to`, Blank Date) & No Quick Range Presets
- **Evidence:** `src/pages/ReportsPage.tsx:739-760`.
- **Impact:** Empty date input triggers an ugly DB cast error; `from > to` silently returns an empty report without telling the user the dates are inverted. Adding validation + 1-tap presets (`ဒီနေ့`, `ဒီလ`, `ပြီးခဲ့သည့်လ`, `ဒီနှစ်`) saves significant typing on 360px phones.

#### `J13` — 360px Phone Layout Overflow (Aging `grid-cols-3`, Date `grid-cols-2`, Unlinked Tables)
- **Evidence:** `src/pages/ReportsPage.tsx:739` (`grid-cols-2` date inputs), `:826` (`grid-cols-3` aging `StatCard`s — ~98px per card on 360px phone, causing MMK figures to wrap/clip). Should be `grid-cols-1 sm:grid-cols-2` and `grid-cols-1 sm:grid-cols-3`.

#### `J14` — Duplicate `(ဖျက်ပြီး) (ဖျက်ပြီး)` Badge on Deleted Agents
- **Evidence:** `supabase/migrations/0020_report_aggregation.sql:122` appends `' (ဖျက်ပြီး)'` into `gname`, AND `src/pages/ReportsPage.tsx:894-896` renders `<span ...>(ဖျက်ပြီး)</span>` a second time right after `{a.name}`!

#### `J15` — Daily Brief `unpaidTrips` Ignores Entry-Linked Payments (`source_entry_id`) & Aging Can Disagree with Home
- **Evidence:** `src/pages/ReportsPage.tsx:478` (`e.amount > e.amount_collected`) ignores `agent_payments.source_entry_id` (unlike `EntriesPage` / `exports.ts:225` fixed in Pack H `H11`); `report_aging(today)` omits `agent_damage_charges` so `briefAging.d60p` can diverge from `HomePage` `overdue60_amount`.

#### `J16` — Excel Export Incomplete (Omits Damage Charges, Employee Performance, Aging Detail, Write-Offs, and Monthly Trend)
- **Evidence:** `src/pages/ReportsPage.tsx:580-640` only exports 3 sheets (`အကျဉ်းချုပ်`, `ကိုယ်စားလှယ်အလိုက်`, `စရိတ်အမျိုးအစား`). Adding `ဝန်ထမ်းစွမ်းဆောင်ရည်`, `ကြွေးသက်တမ်း`, `ကြွေးပယ်ဖျက်`, and `လအလိုက်` (plus damage charges & cash/digital lines) makes the exported Excel workbook match the full screen.

---

### P3 — Low (Polish, i18n, Navigation)

#### `J17` — Per-Agent Rows Don't Link to `/agents/:id` & Don't Show Advance Credit Clearly
- **Evidence:** `src/pages/ReportsPage.tsx:891-914` — tapping an agent with high debt doesn't navigate to `/agents/:id`, and `perAgent` only shows floored `receivable` (hiding individual agent credit/overpayment and individual `damageCharges`).

#### `J18` — Burmese Typo (`ပါဝင်သည်လ`) & Untranslated English Mode Leak
- **Evidence:** `src/pages/ReportsPage.tsx:1140`: `' နောက်ဆုံးလ = "ထိ" ရက်စွဲ ပါဝင်သည်လ။'` → should be `ပါဝင်သည့်လ` and translated cleanly in `src/lib/i18nDict.ts` (currently renders broken mixed text `" Date ပါဝင်isMonth။"` in English mode!).

#### `J19` — `MonthLockCard` on Reports Doesn't Refresh `ReportsPage` Lock State & Lacks Success Message
- **Evidence:** `src/components/MonthLockCard.tsx:80-118` — locking/unlocking a month shows no success confirmation banner (`okMsg`) and doesn't notify parent `ReportsPage` (needed once write-off form reads `month_locks`).

#### `J20` — `report_range` `hasData` Flag Omits `agent_damage_charges`
- **Evidence:** `supabase/migrations/0020_report_aggregation.sql:363-372` — if a period has only damage charges, `hasData` returns `false` and hides the entire report behind `EmptyState`.

---

## 4. Cash vs Digital Policy Check (Owner Rule #3)

- `daily_entries.amount_collected` = physical cash collected at delivery.
- `agent_payments.amount` with `coalesce(nullif(lower(btrim(method)), ''), 'cash') = 'cash'` = physical cash debt collection; all other methods (`kbzpay`, `wavepay`, `bank`) go directly into the factory bank account (18 rows live).
- **Current gap on Reports:** Neither `report_range()` nor `ReportsPage` splits `collected` or `employeePerf` into cash vs digital (`J3`, `J9`). Fixing this brings Reports into 100% alignment with `HomePage` and `HandoverPage` (`0066`).

---

## 5. Proposed Fix Pack J Blueprint (`0068_reports_fix_pack_j.sql` + UI + Tests)

| Item | Defects | Summary |
|---|---|---|
| **J-A** | J1, J5, J20 | Update `_report_aging_rows(p_as_of)` & `report_range(p_from, p_to)`: include `agent_damage_charges` (`charge_date <= p_as_of` / `[p_from, p_to]`) in receivable, aging walk, `perAgent.damageCharges`, `totals.damageCharges`, and `hasData`; exclude agents settled `<= p_as_of` / `p_to` from receivable, `receivableRaw`, and aging (matching `0065`/`0066`). |
| **J-B** | J2 | Fix `perAgent.bottles` in `report_range()` to match canonical `agent_held()` (`0053`): subtract `agent_damage_charges.qty WHERE destroys_bottle` (`charge_date <= p_to`) and `fleet_events WHERE kind = 'agent_loss_waived'` (`event_date <= p_to`), and zero out when settled `<= p_to`. |
| **J-C** | J3, J9 | Fix `employeePerf` in `report_range()` to attribute delivery cash & payment collections to `coalesce(received_by, created_by)` (`0052`/`0066`) while keeping `bottles` attributed properly; split cash vs digital in both `totals` (`collectedCash`, `collectedDigital`) and `employeePerf` (`debtCash`, `debtDigital`). |
| **J-D** | J1, J4, J10, J11 | Rewrite `report_months()` with index-friendly date bounds (no `to_char(...) IN (...)`), include `agent_damage_charges` per Owner Decision #1, fix `earliestYear` to be global across business tables, and fix `ReportsPage` per-year mode to pass `p_cap: ${trendYear}-12-31`. |
| **J-E** | J6 | Add `write_offs.client_request_id` + unique partial index + idempotent `public.create_write_off(p_agent_id, p_amount, p_note, p_client_request_id)` RPC (OM gate, active/paused non-closed/non-archived agent check, `note >= 2` chars, optional over-debt guard per Owner Decision #2, month-lock/same-day respected). |
| **J-F** | J6, J19 | Upgrade Reports write-off UI: include paused (`!closed_at && !archived_at`) agents, display selected agent's live receivable balance, `<MoneyInput>`, 2-step inline confirmation panel (with over-debt warning), `month_locks` awareness + `MonthLockCard` `onChanged` callback + `okMsg`, `try/finally` busy safety. |
| **J-G** | J7, J8, J12, J15 | Error honesty on both main `load()` and `yearTrendRows` (Retry banners, zero fake zeros), `loadSeqRef` race guard, `fetchAll` for `agents`/`profiles` with `.order('id')` tie-breakers, midnight `visibilitychange` rollover, date validation (`from <= to`, non-empty) + 1-tap quick range presets, fix Daily Brief `unpaidTrips` with entry-linked payments. |
| **J-H** | J13, J14, J16, J17, J18 | 360px phone layout (`grid-cols-1 sm:grid-cols-2` dates, `grid-cols-1 sm:grid-cols-3` aging), fix duplicate `(ဖျက်ပြီး)` badge, link agent names to `/agents/:id`, expand Excel export sheets (`အကျဉ်းချုပ်`, `ကိုယ်စားလှယ်အလိုက်`, `စရိတ်အမျိုးအစား`, `ဝန်ထမ်းစွမ်းဆောင်ရည်`, `ကြွေးသက်တမ်း`, `ကြွေးပယ်ဖျက်`, `လအလိုက်`), fix `ပါဝင်သည့်လ` typo & `i18nDict.ts` (`0` duplicates, `0` untranslated). |
| **J-I** | Tests | Add `tests/sql/41_reports_pack_j.sql`, `tests/unit/reportsHelpers.test.ts`, update `friendlyError.test.ts`; run full SQL suite + `npm test` + `npm run build` + `apply_all.sql` SHA-256 verification. |

---

### Open Owner Decisions Before Coding Fix Pack J (၃ ချက်)

1. **ပျက်စီးကြေး (`agent_damage_charges`) ကို အမြတ် (`profit`) ထဲ ထည့်ပေါင်းမလား?**
   - **Option A (အကြံပြု):** `profit = sales + forfeitureIncome + damageCharges - expenses - payroll - writeOffs` (ဗူးမအပ်၍ ရငွေ `forfeitureIncome` လိုပဲ ပျက်စီးကြေးကို ဝင်ငွေအဖြစ် အမြတ်ထဲ ပေါင်းပြီး သီးသန့် card တစ်ခုပါ ပြမယ် — `report_range` နဲ့ `report_months` ၂ ခုလုံး တူညီမယ်)။
   - **Option B:** `receivable` နဲ့ `aging` ထဲမှာပဲ ထည့်ပြီး `profit` ထဲ မပေါင်းဘဲ `ပျက်စီးကြေး` card သီးသန့်ပဲ ပြမယ်။
2. **ကြွေးပယ်ဖျက် (`create_write_off`) မှာ လက်ရှိ ကြွေးကျန်ထက် ပိုပြီး ပယ်ဖျက်တာကို ပိတ်မလား / သတိပေးမလား?**
   - **Option A (အကြံပြု — အမှားကြိုတား):** DB မှာ `p_amount > greatest(agent_outstanding(p_agent_id), 0)` ဆိုရင် **reject (`writeoff_exceeds_debt`)** လုပ်မယ် — ကြွေး 50,000 ပဲရှိသူကို 500,000 မှားရိုက်မိလို့ ကြိုပေးငွေအတု (450,000 credit) ဖြစ်သွားမယ့် အန္တရာယ်ကို DB ကနေ လုံးဝ တားပေးပါမယ်။
   - **Option B:** UI မှာ warning ပဲ ပြပြီး DB မှာ allow ထားမယ်။
3. **`employeePerf` မှာ `bottles` (ပို့ဗူး) ကို ဘယ်သူ့နာမည်နဲ့ ရေတွက်မလဲ?**
   - **Option A (အကြံပြု):** `coalesce(received_by, created_by)` — live data မှာ 99.9% (`13,244/13,256`) က ရုံးစာရိုက်သူက `created_by` ဖြစ်ပြီး တကယ်ရေပို့+ငွေကောက်တဲ့ ဝန်ထမ်းက `received_by` ဖြစ်နေလို့ ပို့ဗူးရော ကောက်ငွေရော `coalesce(received_by, created_by)` နဲ့ တူညီအောင် တွက်တာ အမှန်ကန်ဆုံးပါ။
   - **Option B:** `bottles` ကို `created_by` အတိုင်းထားပြီး `cash`/`debt` ကိုပဲ `coalesce(received_by, created_by)` ပြောင်းမယ်။
