# Independent Review — Handover Page (`ငွေလွှဲအပ်ခြင်း`)

- **Date:** 2026-12-09
- **Base:** `main` @ `5ffd0fc` (`5ffd0fc980dd1d8da4fc559a182714b0815a704d`, migrations `0001`–`0065`)
- **Branch:** `docs/handover-review-2026-12-09` (docs-only, zero code changes)
- **Scope audited:**
  - `src/pages/HandoverPage.tsx` (`/handover`), `src/lib/handoverCount.ts`, `src/lib/exports.ts` (`dailySummaryCsv`)
  - Four-way parity surfaces: `HandoverPage` ↔ `home_attention_counts()` (`0065`) + `src/lib/homeDashboard.ts` / `src/pages/HomePage.tsx` ↔ `send_daily_digest()` (`0058`) ↔ Entries/Payments `received_by` cash custody
  - DB surface at latest state in `supabase/apply_all.sql`: migrations `0009`, `0027`, `0041`, `0050`, `0058`, `0059`, `0062`, `0065`
  - Reference contracts: `SPEC.md`, `docs/OLD-APP-INVENTORY.md`
- **Legend:** `❓` = requires live DB / physical phone check by Muse · `❓ OWNER` = business policy decision for the owner (trade-off stated, not decided here)

---

## Architecture Verified at `5ffd0fc`

- **Access & route:** `/handover` is OM-only (`roles: ['owner', 'manager']` in `src/App.tsx:391-397`; `co_owner` is included via `isOM` / `is_owner_manager()`). `cash_handovers` RLS (`0009_phase_b_payroll_handover.sql:81, 104-107`) restricts `SELECT / INSERT / UPDATE / DELETE` strictly to `is_owner_manager()`. Staff and agents cannot open `/handover` or read/write `cash_handovers`.
- **Write path:** There is **no handover RPC** and **no handover dispute flow**. `HandoverPage.tsx:195-205` performs a direct client `supabase.from('cash_handovers').upsert(..., { onConflict: 'handover_date,employee_id' })` sending client-computed `expected`, `received`, `note`, and `received_by: profile.id`.
- **Triggers on `cash_handovers` (latest in `apply_all.sql`):**
  - `handovers_month_lock` (`0009`, BEFORE INSERT/UPDATE/DELETE) → `guard_month_lock('handover_date')`
  - `handovers_attribution` (`0009`, BEFORE INSERT) → `force_insert_attribution()` (`apply_all.sql:6509-6519`)
  - `handovers_same_day` (`0027`, BEFORE UPDATE/DELETE) → `guard_same_day_edit()` (`apply_all.sql:6532-6556`)
  - `handovers_insert_today` (`0027`, BEFORE INSERT) → `guard_insert_today('handover_date')` (`apply_all.sql:17883-17903`: blocks future dates for all; blocks past dates for non-owner)
  - `z_handovers_immutable_columns` (`0059`, BEFORE UPDATE) → `guard_immutable_columns('created_at', 'handover_date', 'employee_id')`
  - `handovers_updated` (`0009`, BEFORE UPDATE) → `set_updated_at()`
  - `handovers_audit` (`0009`, AFTER INSERT/UPDATE/DELETE) → `audit_row_change()`
- **No triggers / constraints present on `cash_handovers`:** No `CHECK` constraints (`expected >= 0`, `received >= 0`), no server recomputation of `expected`, no `received_by = auth.uid()` enforcement, no `employee_id` role check, no `change_reason` requirement, and no notification trigger.

---

## 1. Correctness & Four-Way Parity

### Four-Way Comparison Table

| Dimension | `HandoverPage` (`HandoverPage.tsx` + `handoverCount.ts`) | `HomePage` badge (`HomePage.tsx` + `homeDashboard.ts`) | `home_attention_counts()` (`0065:242-283`) | `send_daily_digest()` (`0058` / `apply_all.sql:16414-16465`) |
|---|---|---|---|---|
| **Entries included** | `daily_entries.amount_collected` on `entry_date = date` | Same (`HomePage.tsx:299-304`) | Same (`entry_date = v_today`, `> 0`) | Same (`entry_date = v_today`, `> 0`) |
| **Payments included** | ALL `agent_payments.amount` on `payment_date = date` (incl. entry-linked + standalone, **all methods**) | Same (`homeDashboard.ts:214-218`; top tile splits digital, empRow does not) | Same (**all methods**) | Same (**all methods**) |
| **Attribution** | `coalesce(received_by, created_by)` (`HandoverPage.tsx:125, 130`) | Same (`homeDashboard.ts:208, 215`) | Same (`0065:246, 252`) | Same (`apply_all.sql:16417, 16423`) |
| **NULL holder rows** | Ignored (`if (!holder) continue`, `:126, 131`) | Bucketed under `'unknown'` (no handover badge, `:208, 230`) | Ignored (`where x.holder_id is not null`, `:258`) | Ignored (`where holder_id is not null`, `:16429`) |
| **Deactivated-today with cash** | Settleable card (`handoverCount.ts:148-149`) | Included in `empRows` with badge | Counted (`0065:277`, no `active` filter) | Counted (`apply_all.sql:16463`, no `active` filter) |
| **Primary `owner` with NO handover** | Excluded from cards → shown read-only in `otherReceivers` | Badge `'none'` (`homeDashboard.ts:146-150`) | Excluded (`pr.role in ('staff','manager','co_owner')`) | Excluded (`pr.role in ('staff','manager','co_owner')`) |
| **Saved handover exists on `owner`/`agent` row** | **HIDDEN** from cards (`handoverCount.ts:148` rejects `owner`/`agent` even if `savedIds.has(id)`) | **SHOWN** as `ကိုက်ညီ/လို/ပို` (`homeDashboard.ts:140-145` ignores `role` when `handover` exists) | **IGNORED** (`0065:277` filters role outside both branches) | **REPORTED** (`apply_all.sql:16465` omits role filter on the `j.rec_cash is not null` branch) |
| **Stale `saved.expected ≠ live expected`** | Warning banner on card only (`HandoverPage.tsx:302, 367-372`) | Not checked (compares `received` vs live `totalCash`) | Not checked (compares `received` vs live `exp_cash`) | Not checked (compares `received` vs live `exp_cash`) |

### Findings

- **H2 (HIGH) — Client-trusted `expected`, spoofable `received_by`, missing DB `CHECK` constraints, and zero `employee_id` role guard:**
  - *Evidence:* `src/pages/HandoverPage.tsx:195-205`, `supabase/migrations/0009_phase_b_payroll_handover.sql:63-74`, `supabase/apply_all.sql:6509-6519`, `supabase/migrations/0059_pre_pilot_hardening_pack2.sql:96-104`.
  - *Why:* `force_insert_attribution()` populates `created_at` and `created_by` via `jsonb_populate_record` — because `cash_handovers` has **no `created_by` column**, `received_by` is **never forced to `auth.uid()`** on `INSERT` (nor on `UPDATE`, since `0059` intentionally omitted `received_by` from `z_handovers_immutable_columns`). Likewise, `cash_handovers.expected` is trusted directly from the client browser, `expected` and `received` have no `>= 0` `CHECK` constraints, and `employee_id` only references `profiles(id)` (allowing `owner` or `agent` UUIDs).
  - *Failing scenarios:* (1) Stale-tab race: OM opens `/handover` at 5:00 PM (`expected = 100,000`); at 5:02 PM staff saves a 50,000 MMK delivery; at 5:03 PM OM clicks `လက်ခံမည်` → DB permanently stores `expected = 100,000` (stale). (2) Direct API call by an OM account inserts `received = -50000`, `expected = 0`, `employee_id = <owner_id>`, or `received_by = <primary_owner_id>` (forging who accepted the cash); all succeed.

- **H3 (HIGH · ❓ OWNER POLICY) — Non-cash payment methods (`KBZPay`, `WavePay`, `Bank`) are included in physical cash `expected` across all 4 surfaces:**
  - *Evidence:* `src/pages/HandoverPage.tsx:101-106, 129-133` (does not even select `agent_payments.method`), `supabase/migrations/0065_agents_fix_pack_g.sql:252-256`, `supabase/apply_all.sql:16423-16427`, `src/lib/homeDashboard.ts:106-112, 214-218`.
  - *Failing scenario:* An agent transfers 300,000 MMK via `KBZPay` to the factory account and a staff member logs the payment on `/payments` (where `received_by` defaults to the logged-in staff). At evening handover, `HandoverPage` demands 300,000 MMK of physical cash from that staff member (`လိုနေပါတယ် 300,000 ကျပ်`), and `home_attention_counts()` / `send_daily_digest()` flag an unresolved handover shortage even though zero banknotes were touched.
  - *Policy trade-off (`❓ OWNER`):* If digital payments go directly to the owner's bank/wallet, including them creates systematic false shortages; if staff receive transfers into personal wallets and settle them at handover, including them (with a visible cash vs digital split) is intended. ❓ Muse to check live `agent_payments` method mix and `received_by` distribution on digital rows.

- **H8 (MEDIUM) — Four-way parity divergence when a `cash_handovers` row exists for an `owner` (or `agent`) profile:**
  - *Evidence:* `supabase/apply_all.sql:16460-16465` vs `0065_agents_fix_pack_g.sql:277-281` vs `src/lib/homeDashboard.ts:140-145` vs `src/lib/handoverCount.ts:145-151`.
  - *Failing scenario:* A `co_owner` records a mismatched handover today and is later promoted to `owner` (or a direct write saves a row for `owner`). `HomePage` shows a red `လို`/`ပို` badge and `send_daily_digest()` reports `ငွေအပ်ကွာဟ`, while `home_attention_counts()` returns `unhanded_count = 0` and `HandoverPage` hides the handover card completely (placing the person's cash in read-only `otherReceivers`).

- **H9 (MEDIUM) — Post-handover edits/deletes or owner backdates leave `cash_handovers.expected` permanently drifted, and backdated past-day changes can never be reconciled:**
  - *Evidence:* `src/pages/HandoverPage.tsx:302, 367-372`, `supabase/migrations/0027_guard_symmetry.sql:135-136`, `supabase/apply_all.sql:6548-6551`.
  - *Failing scenario:* Staff hands over 100,000 MMK on Day 1 (`expected = 100,000, received = 100,000`). On Day 2, the Primary Owner backdates a forgotten 30,000 MMK cash entry to Day 1 (allowed by `guard_insert_today`). Now Day 1's live cash is `130,000`, `HandoverPage` shows `⚠️ သိမ်းထားစဉ် မျှော်မှန်းငွေ 100,000 — ယခု 130,000`, yet clicking `ပြင်မည်` is permanently blocked by `handovers_same_day` (`same_day_only`) — leaving an irreconcilable `expected` in `cash_handovers` and backups.

- **H11 (MEDIUM) — `Daily CSV` button on `HandoverPage` exports zero handover data (and its entry `ကျန်ကြွေး` ignores entry-linked payments):**
  - *Evidence:* `src/pages/HandoverPage.tsx:174-184, 268-273`, `src/lib/exports.ts:181-242`.
  - *Failing scenario:* Owner taps `နေ့စဉ် CSV ထုတ်မည်` on `/handover` expecting the day's handover reconciliation sheet; the downloaded `daily-YYYY-MM-DD.csv` contains entries, payments, expenses, and totals only — zero `cash_handovers` rows, zero per-employee expected/received/diff columns, and `ကျန်ကြွေး` at `exports.ts:205` omits entry-linked payments (`source_entry_id`).

*(Note on linked visit payments: `create_entry_with_payment` splits a visit's cash into `daily_entries.amount_collected` + linked `agent_payments` rows with the same `received_by` and date. Because all 4 surfaces sum `daily_entries.amount_collected` + all `agent_payments.amount` for the date, total visit cash IS summed without double-counting — verified across `HandoverPage.tsx:124-133`, `homeDashboard.ts:206-218`, `0065:246-256`, and `0058:16417-16427`.)*

---

## 2. Blind-Count Integrity

- **H1 (HIGH) — Blind count is broken on the very first keystroke (before submitting or saving):**
  - *Evidence:* `src/lib/handoverCount.ts:39-53` (`const revealed = isSaved || hasInput`), `src/pages/HandoverPage.tsx:281-291, 297-301, 336-359`.
  - *Failing scenario:* An employee has `expected = 185,000` and no saved handover. The counter opens `/handover` and types a single digit `"1"` (or `"0"`) into `လက်ခံရငွေ` — immediately, BEFORE they finish typing or press `လက်ခံမည်`, `hasInput` flips `true`, `revealed` flips `true`, and the card renders `မျှော်မှန်းငွေ: 185,000 ကျပ် · လိုနေပါတယ် 184,999 ကျပ်` directly beneath the input (while the top `မျှော်မှန်း စုစုပေါင်း` card also adds `185,000`). A dishonest counter can type `"0"`, read the exact target, and type `185,000` without counting cash; an honest counter gets distracted by the exact expected figure flashing mid-entry.
  - *Related cross-page leak:* `HomePage.tsx:645-735` shows every employee's exact `လက်ခံငွေ စုစုပေါင်း` directly next to the `ငွေလွှဲအပ် →` link, so an OM navigating from Home to Handover has already seen the expected figures before the blind count begins.

---

## 3. Human-Error Protection & Custody Controls

- **H4 (HIGH · ❓ OWNER POLICY) — Manager / co-owner can record, edit, and delete their OWN handover (`employee_id = received_by = auth.uid()`) with zero second-pair-of-eyes:**
  - *Evidence:* `src/lib/handoverCount.ts:129-151` (`HANDOVER_ROLES` includes `manager`, `co_owner`), `supabase/migrations/0009_phase_b_payroll_handover.sql:104-107`, `src/pages/HandoverPage.tsx:186-205`.
  - *Failing scenario:* A manager takes 400,000 MMK in cash from agents during the day, opens `/handover`, enters `400,000` on their own card (saving `employee_id = manager, received_by = manager`), and hands over less or nothing — or records a shortage and overwrites it before the digest runs. Neither DB nor UI prevents self-attestation.
  - *Policy trade-off (`❓ OWNER`):* Blocking `employee_id = auth.uid()` enforces two-person custody for managers/co-owners, but requires another OM (or primary owner) to be available to count their cash.

- **H5 (MED-HIGH) — Zero confirmation and zero mandatory note on shortage, overage, zero-cash, or edit saves:**
  - *Evidence:* `src/pages/HandoverPage.tsx:186-213, 360-380`.
  - *Failing scenario:* OM accidentally types `15,000` instead of `150,000`, types an extra zero (`1,500,000`), or taps `လက်ခံမည်` on the wrong employee card. The upsert executes immediately on a single tap with no confirmation dialog, no echo of the employee name + discrepancy, and no mandatory note when `received ≠ expected`. After midnight Yangon time, `handovers_same_day` locks the mistake permanently.

- **H6 (MED-HIGH) — No real-time owner notification, no `today_events` count, and no `change_reason` on handover edits, deletes, or shortages:**
  - *Evidence:* `supabase/apply_all.sql` (zero notification triggers on `cash_handovers`; no `change_reason` column/trigger unlike `daily_entries`, `agent_payments`, `expenses` in `0055`), `supabase/migrations/0065_agents_fix_pack_g.sql:295-301` (`today_events` excludes `cash_handovers`), `supabase/apply_all.sql:16402-16409` (`send_daily_digest()` edit/delete counts exclude `cash_handovers`), `0009_phase_b_payroll_handover.sql:107` (`handover_delete` RLS allows same-day deletes by any OM).
  - *Failing scenario:* Manager records a 50,000 MMK shortage at 5:30 PM, then edits `received` to match `expected` (or deletes the row via API) at 6:00 PM. The primary owner receives zero push notification, `HomeAttentionStrip`'s `ယနေ့ ပြင်/ဖျက်/လျော့ချ` stays `0`, and `send_daily_digest()` reports zero edits/deletes and zero handover mismatches. (The change exists only buried in raw `audit_log`.)

---

## 4. Rules Enforcement

- **DB-enforced rules that work:**
  - OM-only RLS (`is_owner_manager()`) blocks staff/agents from all operations on `cash_handovers` (`0009:104-107`).
  - `handovers_month_lock` blocks insert/update/delete in locked months for ALL roles including owner (`0009:146-147`).
  - `handovers_same_day` blocks update/delete after creation calendar day (Asia/Yangon) for ALL roles (`0027:135-136`).
  - `handovers_insert_today` blocks future `handover_date` for all and past `handover_date` for non-owner (`0027:148-149`, `0059` / `apply_all.sql:17883-17903`).
  - `z_handovers_immutable_columns` prevents mutating `created_at`, `handover_date`, `employee_id` on `UPDATE` (`0059:100-104`).
  - `unique (handover_date, employee_id)` prevents duplicate rows per employee per day (`0009:73`).
  - Same-day-deactivated cash holders (`Pack D D3`): `selectHandoverEmployees()` (`handoverCount.ts:145-150`) keeps any deactivated `staff`/`manager`/`co_owner` with `expected > 0` or a saved row settleable on `HandoverPage`, matching `0065` `home_attention_counts()` (`0065:277`).
- **Gaps / UI-only or unguarded rules:**
  - **H2** (above): `expected >= 0`, `received >= 0`, `received_by = auth.uid()`, server recomputation of `expected`, and `employee_id` role validity are **not enforced in DB**.
  - **H10 (MEDIUM) — Past-date, same-day-locked, and month-locked rules are completely unreflected in the UI:**
    - *Evidence:* `src/pages/HandoverPage.tsx:258-266, 323-380` (never checks `isPrimaryOwner`, `isTodayYangon(savedRow.created_at)`, or `month_locks`).
    - *Failing scenario:* A Manager selects yesterday's date, types a count, and presses `လက်ခံမည်` → raw DB error (`same_day_only`) after doing the work. An Owner opens a saved handover from last week or a locked month → input and `ပြင်မည်` button remain fully enabled until save fails.
  - **Unused DB `DELETE` policy:** `0009:107` grants `handover_delete` to `is_owner_manager()`, while `HandoverPage.tsx` has no delete UI — creating an unmonitored API-only same-day delete path (covered under **H6**).

---

## 5. Performance

- **H13 (MED-LOW) — `fetchDay` pagination lacks a unique `id` tie-breaker, and `profiles` query is unbounded + pulls all agent accounts:**
  - *Evidence:* `src/pages/HandoverPage.tsx:54-68` (`.order('created_at', { ascending: true })` without `.order('id', { ascending: true })`, despite migration `0060` providing `(entry_date desc, created_at asc, id asc)` and `(payment_date desc, created_at asc, id asc)`), `src/pages/HandoverPage.tsx:91-94` (`profiles` queried without `.limit()` / `fetchAll` and without filtering out `role = 'agent'`).
  - *Failing scenario:* If a day's rows cross the 1,000-row page boundary where `create_entry_with_payment` or `create_standalone_payment` inserted two payment rows sharing the exact same transaction `created_at`, PostgreSQL's non-deterministic tie ordering across `.range(0, 999)` and `.range(1000, 1999)` can drop one row and duplicate another, corrupting `expected`.
- **Day-query index usage:** `daily_entries` (`entry_date = date`), `agent_payments` (`payment_date = date`), and `cash_handovers` (`handover_date = date`) all hit date-leading indexes (`0060` `daily_entries_date_created_idx`, `agent_payments_date_created_idx`, `0009` `handover_date_idx`) — zero per-employee RPC loops. `dailySummaryCsv(date)` (`exports.ts:181-187`) runs 4 parallel day-bounded queries (same date indexes).
- ❓ **Live timings for Muse:** Measure `HandoverPage.load()` query latencies and `dailySummaryCsv(today)` on live Supabase (~13k entries / ~10k payments), plus live row count of `profiles` and `cash_handovers`.

---

## 6. Phone UX & Resilience (360px Counter Screen)

- **H12 (MEDIUM) — Date input clear crash, stale `max={todayYangon()}` across midnight, missing request-sequence guard, and stale-data honesty bug on load error:**
  - *Evidence:* `src/pages/HandoverPage.tsx:72, 86-166, 258-266`.
  - *Failing scenarios:*
    1. Tapping "Clear" on a mobile date picker sends `""` to `setDate("")` → PostgREST errors with invalid date syntax.
    2. When `load()` catches an error (`HandoverPage.tsx:162-164`), it sets `msg` but **does NOT clear `employees`, `expected`, or `saved`** — so the page displays the **previous date's** employee cards and amounts under a small red error line for the newly selected date, with no retry button!
    3. Rapidly stepping dates (`today → yesterday → 2 days ago`) has no `loadSeqRef` guard, so a slower response can overwrite the currently selected date.
    4. Leaving `/handover` open overnight leaves `date` and `max={todayYangon()}` stuck on yesterday (`visibilitychange` refresh missing).

- **H14 (LOW-MED) — Cramped 3-column summary grid on 360px phones, plain `<input>` caret jump (no `<MoneyInput>`), and unsorted employee action order:**
  - *Evidence:* `src/pages/HandoverPage.tsx:281-291` (`grid-cols-3` at all widths — ~103px per card on a 360px viewport, squeezing `1,250,000 ကျပ်` and the badge `လိုနေပါတယ် 125,000 ကျပ်`), `HandoverPage.tsx:324-333` (uses raw `<input>` + `formatMoneyInput` instead of `<MoneyInput />`, so editing a middle digit jumps the caret to the end), `HandoverPage.tsx:94, 145` (ordered alphabetically by `username` only — active staff with 0 cash interleave with unhanded cash holders and already-saved cards).
  - *(Button tap targets: `PrimaryButton` and `SecondaryButton` inherit `min-h-[44px]` from `src/components/ui.tsx:119-120` — verified OK.)*
  - ❓ **Physical 360px phone check for Muse:** Confirm whether the 3-column `StatCard` row wraps/overflows horizontally when `diff` is a 6–7 digit shortage badge (`လိုနေပါတယ် 1,250,000 ကျပ်`).

---

## 7. Terminology, Format & i18n Coverage

- **Bottle spelling (`ဗူး` vs `ဘူး`):** 0 occurrences in `HandoverPage.tsx` and `handoverCount.ts` (clean).
- **Viewpoint wording:** Consistent OM/factory viewpoint (`မျှော်မှန်းငွေ`, `လက်ခံရငွေ`, `လိုနေပါတယ်`, `ပိုနေပါတယ်`).
- **12-hour AM/PM timestamps:** Absent on `HandoverPage.tsx` because `created_at`/`updated_at` of saved handovers are never fetched or rendered (tracked under **H7**).
- **H15 (LOW) — Stale `otherReceivers` subtitle, `ပိတ်ထားသည်` inactive-staff wording, and missing post-reveal delivery vs collection split:**
  - *Evidence:* `src/pages/HandoverPage.tsx:395` reads `"ပိုင်ရှင် တိုက်ရိုက်လက်ခံငွေ သို့မဟုတ် ယနေ့ ပိတ်ထားသော ဝန်ထမ်းများ၏ လက်ခံငွေ (ကြည့်ရန်သာ)"`, which contradicts `selectHandoverEmployees()` (`handoverCount.ts:145-150`, Pack D D3) — deactivated staff with cash are now settleable cards above, NOT in `otherReceivers`. Inactive badge at `HandoverPage.tsx:310, 409` uses `ပိတ်ထားသည်`. Post-reveal panel (`HandoverPage.tsx:346-358`) shows combined `မျှော်မှန်းငွေ` only, whereas the old app (`docs/OLD-APP-INVENTORY.md:110`) also showed delivery cash vs debt-collection cash so OM could see which source caused a discrepancy.
- **H16 (LOW) — 3 untranslated Burmese fragments in `HandoverPage.tsx` under English mode (`toEnglish()`):**
  - *Evidence:* AST `toEnglish()` scan of `src/pages/HandoverPage.tsx` + `src/lib/handoverCount.ts`:
    - `HandoverPage.tsx:369`: `"⚠️ သိမ်းထားစဉ် မျှော်မှန်းငွေ"` → `"⚠️ သိမ်းထားစဉ် Expected cash"`
    - `HandoverPage.tsx:369`: `"— ယခု မှတ်တမ်းများ ပြောင်းလဲ၍"` → `"— ယခု Records ပြောင်းလဲ၍"`
    - `HandoverPage.tsx:370`: `"ဖြစ်သွားပါပြီ"` → `"ဖြစ်သွားပါပြီ"`

---

## 8. What's Missing (`SPEC.md` + `docs/OLD-APP-INVENTORY.md` + Daily Cash-Custody Needs)

- **H7 (MED-HIGH) — Saved handover provenance (`received_by` + 12h timestamp) and per-employee handover / shortage history:**
  - *Evidence:* `HandoverPage.tsx:109` fetches `received_by` and never displays it; `created_at`/`updated_at` are not selected; there is no per-employee multi-day history view or shortage trend summary anywhere in the app.
- **H17 (LOW) — Missing "staff not yet handed over" summary tile (old-app parity) and no mid-day partial handover support:**
  - *Evidence:* `docs/OLD-APP-INVENTORY.md:108-109` had a 4th summary card (`မအပ်ရသေး N ဦး`) — `summarizeHandoverTotals()` (`handoverCount.ts:60-74`) already returns `counted` and `total`, yet `HandoverPage.tsx:281-291` omits it. `0009:73` (`unique (handover_date, employee_id)`) allows only a single row per employee per day, so a mid-day cash drop followed by an evening drop requires overwriting the row and summing mentally (without preserving each drop's timestamp or who took each drop).
- *(Also noted from `OLD-APP-INVENTORY.md:110-111`: server-side recomputation of `expected` — tracked in **H2**; delivery vs collection breakdown — tracked in **H15**.)*

---

## 9. Ranked Defect List (`H1`–`H17`)

| ID | Severity | Area | Short Title | Primary Evidence |
|---|---|---|---|---|
| **H1** | **HIGH** | Blind count | Expected cash & diff revealed on the very first keystroke (before save), plus HomePage pre-leak | `handoverCount.ts:39-53`, `HandoverPage.tsx:336-359`, `HomePage.tsx:645-735` |
| **H2** | **HIGH** | DB / Security | Client-trusted `expected`, spoofable `received_by` (`force_insert_attribution` ignores it), no `>= 0` CHECKs, no `employee_id` role check | `HandoverPage.tsx:195-205`, `0009:63-74`, `apply_all.sql:6509-6519`, `0059:96-104` |
| **H3** | **HIGH** (`❓ OWNER`) | Correctness / Policy | Non-cash `agent_payments` (`KBZPay`/`WavePay`/`Bank`) lumped into physical cash `expected` across all 4 surfaces | `HandoverPage.tsx:101-133`, `0065:252-256`, `apply_all.sql:16423-16427`, `homeDashboard.ts:214-218` |
| **H4** | **HIGH** (`❓ OWNER`) | Custody / Policy | Manager / co-owner can self-handover (`employee_id = received_by = auth.uid()`) and alter/delete their own row with no second pair of eyes | `handoverCount.ts:129-151`, `0009:104-107`, `HandoverPage.tsx:186-205` |
| **H5** | **MED-HIGH** | Human error | Single-tap save with zero confirmation and zero mandatory note on shortages, overages, or zero-cash entries | `HandoverPage.tsx:186-213, 360-380` |
| **H6** | **MED-HIGH** | Audit / Alerts | No owner notification, no `today_events` / digest edit-delete visibility, no `change_reason` on handover edits/deletes/shortages; unused OM `DELETE` RLS policy | `0009:107`, `0065:295-301`, `apply_all.sql:16402-16409` |
| **H7** | **MED-HIGH** | Provenance / Missing | `received_by` fetched but never rendered; no 12h AM/PM saved/updated timestamp; no per-employee handover/shortage history | `HandoverPage.tsx:40-48, 108-112, 304-382` |
| **H8** | **MEDIUM** | 4-way parity | Saved handover on `owner`/`agent` role handled inconsistently across `send_daily_digest`, `HomePage`, `home_attention_counts`, and `HandoverPage` | `apply_all.sql:16460-16465`, `0065:277-281`, `homeDashboard.ts:140-145`, `handoverCount.ts:145-151` |
| **H9** | **MEDIUM** | Correctness | Post-handover edits or next-day owner backdates leave `cash_handovers.expected` permanently drifted (`handovers_same_day` blocks later reconciliation) | `HandoverPage.tsx:302, 367-372`, `0027:135-136` |
| **H10** | **MEDIUM** | Rules UX | Past-date (non-owner), same-day-locked, and month-locked rules have no read-only/locked UI state — users type counts and hit raw trigger errors | `HandoverPage.tsx:258-266, 323-380`, `0027:135-149`, `0009:146-147` |
| **H11** | **MEDIUM** | Export | `Daily CSV` button on `/handover` exports zero handover data and omits entry-linked payments from entry `ကျန်ကြွေး` | `HandoverPage.tsx:174-184`, `exports.ts:181-242` |
| **H12** | **MEDIUM** | Resilience / Date | Clearing date picker crashes `load()`; load errors leave previous date's cards visible (no retry button); no `loadSeqRef` race guard; stale midnight `max` | `HandoverPage.tsx:72, 86-166, 258-266` |
| **H13** | **MED-LOW** | Performance / Correctness | `fetchDay` pagination orders by `created_at` without `id` tie-breaker; `profiles` fetch is unbounded and includes agent logins | `HandoverPage.tsx:54-68, 91-94` |
| **H14** | **LOW-MED** | Phone UX | 3-column summary `StatCard` grid cramps amounts/badges at 360px; plain `<input>` causes caret jump (no `<MoneyInput>`); alphabetical order mixes zero-cash & unhanded staff | `HandoverPage.tsx:94, 281-291, 324-333` |
| **H15** | **LOW** | Clarity / Parity | Stale `otherReceivers` subtitle contradicts Pack D D3; `ပိတ်ထားသည်` inactive badge wording; no post-reveal delivery vs collection cash split | `HandoverPage.tsx:310, 346-358, 395, 409` |
| **H16** | **LOW** | i18n | 3 untranslated Burmese fragments on the `expectedChanged` warning line in English mode | `HandoverPage.tsx:369-370` |
| **H17** | **LOW** | Missing | Missing "not yet handed over" counter card (old-app parity) and no multi-drop / partial handover support | `HandoverPage.tsx:281-291`, `0009:73`, `OLD-APP-INVENTORY.md:108-109` |

---

## 10. What Genuinely Works Well

1. **Consistent `coalesce(received_by, created_by)` attribution across all 4 surfaces:** `HandoverPage`, `HomePage` (`homeDashboard.ts`), `home_attention_counts()` (`0065`), and `send_daily_digest()` (`0058`) all attribute cash to the physical receiver rather than the typist, and correctly avoid double-counting entry-linked payments.
2. **Deactivated-today cash holders remain settleable (Pack D D3):** `selectHandoverEmployees()` (`handoverCount.ts:140-152`) and `home_attention_counts()` (`0065:277`) agree 1:1 on keeping a same-day-deactivated staff member's cash visible and settleable without showing idle historical ex-staff.
3. **Core DB temporal & isolation guards are rock-solid:** OM-only RLS (`0009`), `handovers_month_lock` (`0009`), `handovers_same_day` (`0027`), `handovers_insert_today` (`0027`/`0059`), `z_handovers_immutable_columns` (`0059`), and `handovers_audit` (`0009`) are all enforced in PostgreSQL regardless of client behaviour.
4. **Indexed day queries with zero N+1 RPC loops:** `HandoverPage.load()` runs 4 parallel indexed queries (`0060` date indexes + `0009` `handover_date_idx`) and aggregates per-employee totals in a single pass.
5. **Well-tested pure helper separation (`src/lib/handoverCount.ts`):** `parseReceivedInput`, `evaluateHandoverRow`, `summarizeHandoverTotals`, `collectOtherReceivers`, and `selectHandoverEmployees` are cleanly isolated and backed by 28 unit tests (`tests/unit/handoverCount.test.ts`).
6. **Clean bottle spelling & 44px button height:** Zero `ဘူး` spelling errors, clean OM viewpoint wording, and `PrimaryButton`/`SecondaryButton` meet the `44px` touch-target standard.

---

## 11. Live-Only Checks for Muse (`❓`)

- ❓ Live `agent_payments` breakdown by `method` (`cash` vs `kbzpay`/`wavepay`/`bank`) and `received_by` role — how often would **H3** trigger on live usage?
- ❓ Live `cash_handovers` rows: any negative values, any rows where `employee_id = received_by` (**H4**), any rows with `employee_id` pointing to an `owner`/`agent` (**H8**), or any `expected` drift (**H9**)?
- ❓ Live execution times of `HandoverPage.load()` and `dailySummaryCsv(today)`, plus live row counts of `profiles` and `cash_handovers`.
- ❓ 360px physical phone rendering of the 3-column summary `StatCard` row (`HandoverPage.tsx:281-291`) with 6–7 digit MMK shortage badges.

---

## 12. ပိုင်ရှင်အတွက် အကျဉ်းချုပ် (Plain Burmese Summary)

ငွေလွှဲအပ်ခြင်း (`/handover`) စာမျက်နှာ၏ အခြေခံ စည်းမျဉ်းများ (ဝန်ထမ်းများ မမြင်ရခြင်း၊ `received_by` အလိုက် ငွေကိုင်သူ တိကျစွာ တွက်ချက်ခြင်း၊ တစ်ရက်တည်း ပြင်ခွင့်နှင့် လပိတ်ကာကွယ်မှုများ) ကောင်းမွန်စွာ အလုပ်လုပ်နေသော်လည်း ငွေအမှန်နှင့် စာရင်း ကွာဟသွားနိုင်သော အဓိက အားနည်းချက် ၄ ခု တွေ့ရှိရပါသည် — (၁) ငွေမရေတွက်မီ ဂဏန်း ၁ လုံး ရိုက်လိုက်သည်နှင့် `မျှော်မှန်းငွေ` ချက်ချင်း ပေါ်လာသဖြင့် Blind Count ရည်ရွယ်ချက် ပျက်ပြယ်နေခြင်း၊ (၂) `expected` ငွေပမာဏနှင့် `received_by` ကို Server ဘက်က ပြန်မတွက်/မထိန်းထားဘဲ client မှ တိုက်ရိုက် upsert လုပ်နေပြီး `>= 0` စစ်ဆေးချက် မရှိခြင်း၊ (၃) `KBZPay/WavePay/ဘဏ်` ဖြင့် လွှဲထားသော ငွေများကိုပါ ဝန်ထမ်းလက်ထဲက ငွေသားအပ်ရမည့်ထဲ ပေါင်းထည့်နေခြင်း (ပိုင်ရှင် မူဝါဒ ဆုံးဖြတ်ရန်)၊ နှင့် (၄) မန်နေဂျာ/ပူးတွဲပိုင်ရှင်က မိမိကိုယ်ပိုင် ငွေအပ်စာရင်းကို မိမိကိုယ်တိုင် သိမ်း/ပြင်နိုင်နေပြီး လို/ပို ဖြစ်ချိန်တွင် အတည်ပြုချက်၊ မှတ်ချက်မဖြစ်မနေထည့်ရန်၊ ပိုင်ရှင်ထံ အသိပေးချက်နှင့် မည်သူ ဘယ်အချိန် လက်ခံခဲ့ကြောင်း ပြသမှုများ မပါဝင်သေးခြင်းတို့ ဖြစ်ပါသည်။ ထို့အပြင် ဤစာမျက်နှာပေါ်က `နေ့စဉ် CSV` ခလုတ်ထဲတွင် ငွေလွှဲအပ်စာရင်း လုံးဝ မပါဝင်ခြင်းနှင့် ရက်စွဲဖျက်မိလျှင်/လိုင်းကျလျှင် အရင်ရက်က ဂဏန်းဟောင်းများ ဆက်ပေါ်နေခြင်းတို့ကိုလည်း စာရင်းပြုစုထားပါသည်။
