# Independent Opinion — Pre-Pilot Hardening Pack 2 (`0059`)

- **Date:** 2026-12-02
- **Branch:** `docs/pre-pilot-pack2-opinion-2026-12-02`
- **Base Verified:** `origin/main @ 813d159` (PR #45 / `0058_pre_pilot_hardening.sql` merged `2026-12-02T03:13:26Z`; migrations `0001`–`0058` present).
- **Type:** Independent design & risk critique (DOCS ONLY — no code, no migration, no PR).
- **Contract:** `SPEC.md` wins on any conflict; every access/integrity rule must be enforced in Postgres (RLS/triggers/RPCs), never UI-only; Q3b/Q4/Q6/Q8/Q9 stay out of scope.

---

## Executive Verdict

**Pack 2's 6-item composition is fundamentally sound and worth landing before the two brothers' `co_owner` accounts are created**, *provided five concrete framing traps uncovered in the codebase are resolved before coding starts*:

1. **OA-3 vs "keep suite `31` untouched" is a direct contradiction.** `tests/sql/31_pre_pilot_hardening.sql:341-342, 417-421` (plus `10_api_gap_fixes.sql:226-229, 514` and `14_admin_create_co_owner.sql:68-69`) explicitly assert the *old* 6-digit owner PIN floor, 2-arg `admin_reset_pin(uuid, text)` self-reset without `p_current_pin`, and session preservation on self-reset. Keeping `31` untouched would force either a UI-only check or an unguarded 2-arg RPC backdoor — both violate `SPEC.md:12`.
2. **OA-2 covers 7 `UPDATE`-able same-day ledger tables, not 6** (missing `inventory_movements`), and has a schema trap on `cash_handovers` (no `created_by` column; `received_by` is legitimately re-written on same-day upsert).
3. **Self-payroll block as phrased ("create/edit their own salary/bonus") omits 2 of the 4 payroll write surfaces:** `advances` (insert/update/delete) and `pay_month()` (irreversible payroll execution), plus `bonuses` `DELETE`.
4. **OA-7's direct `DELETE FROM month_locks` removal breaks `tests/sql/10_api_gap_fixes.sql:171-172`**, and the audit's future-date gap spans **10 date-column tables + 3 month-keyed surfaces** (`month_locks`, `bonuses`, `pay_month`, plus `PayrollPage.tsx:44` still offers *next month* as the top option).
5. **OA-11 has TWO separate single-tap `resolve_bottle_count` buttons** in `InventoryPage.tsx` (inline card + blind-count modal) and **TWO separate Month Lock UIs** (`HomePage.tsx` + `ReportsPage.tsx`).

---

## Q1. Composition, Ordering, Missing Items & Deferrals

### 1.1 Is this the right composition?
**Yes**, with the scope corrections above. Every item in Pack 2 implements an already-locked owner decision (`Q2`, `Q3a`, `Q5`, `Q7`) or closes a verified DB/UX gap (`OA-2`, `OA-11`) before non-owner OM accounts (`co_owner`) go live:

| # | Item | Verdict | Key Refinement Required |
|---|------|---------|-------------------------|
| 1 | `OA-2` `created_at`/date immutability | **KEEP (#1)** | Cover all **7** missing `UPDATE`-able tables (`expenses`, `agent_deposits`, `write_offs`, `advances`, `bonuses`, `cash_handovers`, `inventory_movements`) + add `created_by` lock on `daily_entries` & `agent_payments`. |
| 2 | `OA-3` Owner PIN ≥ 8 + own-PIN confirm + self-reset sessions | **KEEP (#2)** | Require explicit owner approval to update the superseded assertions in suites `10`, `14`, and `31` (see Q3 & Q7). |
| 3 | `OA-7` Future-date DB cap + `unlock_month` RPC | **KEEP (#3)** | Cover all **10** date tables + `month_locks` 1st-of-month / non-future check + `bonuses`/`pay_month` non-future month; drop `locks_delete` RLS policy (update `10:171`). |
| 4 | `write_offs` OM alert | **KEEP (#4)** | DB trigger on `INSERT`/`UPDATE`/`DELETE` (covers all 3 UI pages + direct API) + DB non-blank `note` check (`char_length(btrim(note)) >= 2`). |
| 5 | Self-payroll block | **KEEP (#5)** | Enforce in DB across **all 4 surfaces** (`salary_settings`, `bonuses`, `advances`, `pay_month`) + flag cross-`co_owner` policy question below. |
| 6 | `OA-11` Two-step UI confirms | **KEEP (#6)** | Cover `initialize_bottle_stock`, **both** `resolve_bottle_count` call sites (inline + modal), and **both** Month Lock lock/unlock surfaces (`HomePage` + `ReportsPage`). |

### 1.2 Anything missing that MUST land before the brothers' `co_owner` accounts exist?
Two small, high-leverage additions belong inside Pack 2's existing items (total ~10 lines of SQL):
1. **`write_offs.note` non-blank check in DB:** `0006_phase_a_parity.sql:889` declares `note text not null` with no trim/length check, so `note = ''` or `'   '` passes Postgres even though all 3 UI forms reject it. Adding `char_length(btrim(coalesce(new.note, ''))) >= 2` in `0059` guarantees every `write_offs` OM alert carries a real reason.
2. **`pay_month` target-user & month validation (non-Q4 subset of `OA-13`):** While modifying `pay_month` for the self-payroll block, also reject `p_month > current Yangon YYYY-MM` (consistent with OA-7) and reject paying inactive, `owner`, or `agent` accounts (already filtered in UI at `PayrollPage.tsx:154-156`, completely unenforced in DB). This does **not** touch Q4 (`pay_month` undo stays deferred).

**One non-SQL pre-pilot check (for Muse/owner on Supabase Dashboard):** `0059` cannot harden hosted GoTrue against direct `/auth/v1/token` brute-forcing (`OA-3`). Confirm Supabase Auth rate limits on the live project before pilot launch.

**One policy detail to confirm with the owner before coding Self-Payroll:** Under `user_id <> auth.uid()`, Brother A (`co_owner`) cannot change Brother A's own salary/bonus/advance or pay himself — **but Brother A CAN edit Brother B's (`co_owner`) salary/bonus/advance and run `pay_month` on Brother B (and vice versa).** If the owner intends for *only the primary Owner* to manage `co_owner`/`manager` payroll while brothers manage `staff` payroll, the rule is 2 extra lines: `(target_role = 'staff' OR app_role() = 'owner') AND target_id <> auth.uid()`. Worth a 1-word yes/no from the owner before build.

### 1.3 Anything here that should be deferred past the pilot?
**No.** Everything else from the audit (`OA-8` backup export cleanup, `OA-12` `app_settings` validation & `damage_items` `destroys_bottle` confirm, `OA-14` minor trigger hygiene, plus explicitly deferred Q3b/Q4/Q6/Q8/Q9) should remain deferred to post-pilot Pack 3.

### 1.4 Recommended build order inside `0059_pre_pilot_hardening_pack2.sql`
1. `OA-2` immutability triggers (zero UI dependency; pure DB invariant).
2. `OA-7` Part A: future-date DB caps (`guard_insert_today`, `damage_charge_snapshot`, `fleet_events_before_insert`, `month_locks` date check).
3. `OA-7` Part B: `unlock_month(date, text)` RPC + `locks_delete` drop + audit reason hook + OM alert.
4. `write_offs`: non-blank `note` check + `AFTER INSERT OR UPDATE OR DELETE` OM alert trigger.
5. Self-payroll block: `salary_settings` / `bonuses` / `advances` trigger + `pay_month` self-pay/month guard.
6. `OA-3`: 8-digit owner PIN floor + `p_current_pin` verification + self-reset session kill (`0035` trigger update included).
7. Frontend + `NotificationBell` `KIND_STYLE` + `friendlyError.ts` + `i18nDict.ts` + unit tests + `32_pre_pilot_hardening_pack2.sql`.

---

## Q2. OA-2 — Exact Tables, Columns & Writer Compatibility Audit

### 2.1 Complete Table-by-Table Matrix (All 13 Money/Ledger Tables)

Verified directly against `supabase/apply_all.sql` (`0001`–`0058`):

| Table | Has Client `UPDATE` RLS? | Has `guard_same_day_edit`? | Current `UPDATE` Immutability | Required in `0059` (`BEFORE UPDATE`) |
|-------|--------------------------|----------------------------|-------------------------------|--------------------------------------|
| `daily_entries` | Yes (`0045:55`) | Yes (`0003:94`) | `entry_date`, `created_at`, `unit_price`, `agent_id`, entry type (`0048`/`0051`) | Add **`created_by`** lock in `entries_before_write` |
| `agent_payments` | Yes (`0045:60`) | Yes (`0003:96`) | `payment_date`, `created_at`, `source_entry_id`, `agent_id` (`0051`) | Add **`created_by`** lock in `payments_before_write` |
| `expenses` | Yes (`0052:826`) | Yes (`0003:98`) | `source_settlement_id` only (`0058`) | Lock **`expense_date`, `created_at`, `created_by`** |
| `agent_deposits` | Yes (`0006:193`) | Yes (`0027:127`) | **None** | Lock **`deposit_date`, `created_at`, `created_by`, `agent_id`** |
| `write_offs` | Yes (`0006:202`) | Yes (`0027:129`) | **None** | Lock **`writeoff_date`, `created_at`, `created_by`, `agent_id`** |
| `advances` | Yes (`0009:89`) | Yes (`0027:131`) | **None** | Lock **`advance_date`, `created_at`, `created_by`, `user_id`** |
| `bonuses` | Yes (`0009:94`) | Yes (`0027:133`) | **None** | Lock **`month`, `created_at`, `created_by`, `user_id`** *(note: `month` is `text`, not `date`)* |
| `cash_handovers` | Yes (`0009:106`) | Yes (`0027:135`) | **None** | Lock **`handover_date`, `created_at`, `employee_id`** *(NO `created_by` column; do NOT lock `received_by`!)* |
| `inventory_movements` | Yes (`0051:366`) | Yes (`0003:100`) | `agent_id` only (`0051:107`) | Lock **`move_date`, `created_at`, `created_by`** |
| `agent_damage_charges` | **No** (`0042:180`) | Yes (`0042:156`) | No client `UPDATE` policy | Optional defense-in-depth (`charge_date`, `created_at`, `created_by`, `agent_id`) |
| `fleet_events` | **No** (`0053:147`) | Yes (`0053:335`) | No client `UPDATE` policy | Optional defense-in-depth (`event_date`, `created_at`, `created_by`) |
| `agent_settlements` | **No** (`0006:212`) | No (immutable) | No client `UPDATE` policy | No trigger needed |
| `bottle_counts` | **No** (`0053:106`) | No | RPC updates `status`/`resolved_*` only | If added, lock `counted_at`/`created_at`/`created_by` only (never `status`/`resolved_*`) |

**Do NOT attach OA-2 to `agents`:** `tests/sql/10_api_gap_fixes.sql:137-139` explicitly updates `agents.created_at` to test price-editing on older agent profiles, and `agents` is master data, not a same-day money ledger.

### 2.2 Every Writer Checked — Zero Legitimate Breakage (With 2 Trigger Traps Avoided)

1. **Owner backdated entries (`INSERT`):** Unaffected — OA-2 triggers run strictly on `BEFORE UPDATE`. On `INSERT`, `force_insert_attribution()` (`0005` / `0026:6509`) already overwrites `created_at := now()` and `created_by := auth.uid()` while leaving business date columns untouched.
2. **Same-day edits (`edit_daily_entry`, `PaymentsPage`, `ExpensesPage`):**
   - `edit_daily_entry` (`0054`/`0058`) updates `delivered_qty`, `returned_qty`, `amount_collected`, `received_by`, `notes`, `change_reason` only.
   - `ExpensesPage.tsx:259-265` updates `title`, `amount`, `category_id`, `notes`, `change_reason` only; pre-delete stamp (`ExpensesPage.tsx:289-292`) updates `change_reason` only.
   - **Trigger ordering trap on `expenses`:** Name the new trigger `expenses_immutable_columns` so it sorts alphabetically **before** `zzz_expenses_change_reason` (`0055:14693`) — an API attempt to mutate `expense_date` or `created_at` fails with `expense_date_immutable` / `created_at_immutable` immediately instead of misleadingly raising `change_reason_required`.
3. **`HandoverPage.tsx:205` (`cash_handovers.upsert`):**
   - Upserts `{ handover_date: date, employee_id: emp.id, expected, received, note, received_by: profile.id }` with `onConflict: 'handover_date,employee_id'`.
   - On conflict `DO UPDATE`, `handover_date` and `employee_id` equal the existing key, and `created_at` is not sent (stays `old.created_at`).
   - **Schema trap:** `cash_handovers` (`0009:1517-1528`) has **no `created_by` column**; its `received_by` column is the OM who counted the cash and legitimately updates if another OM re-counts today's handover. A generic trigger referencing `new.created_by` would crash on `cash_handovers`! Use either a dedicated small trigger or `tg_argv` column-name checks via `to_jsonb(old) ->> col is distinct from to_jsonb(new) ->> col`.
4. **Settlements & `finalize_closeout` (`0058`):** Only `INSERT`s into `agent_settlements`, `expenses`, `fleet_events` and `UPDATE`s `agents`. Never `UPDATE`s any OA-2 table.
5. **Restores (`scripts/restore-import.mjs:102`):** Runs inside `set local session_replication_role = 'replica'` (which disables non-`REPLICA` user triggers) and performs `INSERT`s only. Zero conflict.
6. **Privilege scope:** Unlike `zzz_profiles_immutable_columns`, OA-2 triggers should apply to **all roles** (no `current_user` exemption — matching `entries_before_write` and `payments_before_write`, since `guard_same_day_edit` applies to every role and restores use `session_replication_role = 'replica'`).

---

## Q3. OA-3 Remainder — Traps, Existing PINs, Session Handling & Test Conflict

### 3.1 Existing Owner PIN Shorter Than 8 Digits (Next Login vs Next Reset)
- **Next login:** **Works without interruption.** `AuthContext.tsx` calls `supabase.auth.signInWithPassword({ email, password: pin })` directly against GoTrue's stored bcrypt hash in `auth.users.encrypted_password`. Neither GoTrue nor `login_check`/`pin_attempts` checks PIN length on sign-in. The owner will **not** be locked out when `0059` is applied.
- **Next reset:** The owner enters their **existing** (e.g., 6-digit) PIN as `p_current_pin` and a **new 8–12 digit** PIN as `p_new_pin`.
  - **Critical rule:** Never apply the 8-digit length check to `p_current_pin`! Validate `p_current_pin` strictly against the stored hash: `extensions.crypt(p_current_pin, v_existing_hash) = v_existing_hash`. Otherwise an owner currently on a 6-digit PIN could never pass the check to upgrade to 8 digits!
  - Raise `pin_must_be_8_to_12_digits` when `v_role = 'owner'` and `p_new_pin !~ '^\d{8,12}$'`. Keep `manager`/`co_owner` at `6`–`12` digits (`pin_must_be_6_to_12_digits`) and `staff`/`agent` at `4`–`12` digits (`pin_must_be_4_to_12_digits`).

### 3.2 Own-PIN Confirmation vs Resetting Someone Else's PIN
| Scenario | Caller | `p_current_pin` Required in DB? | UI UX | `auth.sessions` Action |
|----------|--------|----------------------------------|-------|------------------------|
| **Owner resets another user's PIN** (`p_user_id <> v_caller`) | Active primary `owner` | **No** (owner does not know a forgotten staff/co-owner PIN) | Single new PIN input (4+ for staff/agent, 6+ for co-owner/manager) | `DELETE FROM auth.sessions WHERE user_id = p_user_id` (already shipped in `0058`) |
| **Owner resets OWN PIN** (`p_user_id = v_caller`) | Active primary `owner` | **YES — mandatory in DB** (`current_pin_required` / `current_pin_incorrect`, verified via `crypt` against caller's `auth.users.encrypted_password`) | 3 inputs: `လက်ရှိ PIN` + `PIN အသစ် (၈–၁၂ လုံး)` + `PIN အသစ် ထပ်ရိုက်ပါ` (must match before submit) | **Delete ALL `auth.sessions` for `v_caller`** + client calls `signOut()` and asks owner to sign back in with the new 8-digit PIN |

**Why "delete ALL `auth.sessions` + immediate sign-out" beats "keep current session" on self-reset:**
1. Boots any attacker holding a stolen refresh token on another phone with zero fragility around parsing `request.jwt.claims ->> 'session_id'` (which is absent in SQL tests and can vary across GoTrue versions).
2. Immediately confirms the owner actually knows the new 8-digit PIN they just typed (double-entry prevents typos, and `docs/RESTORE-RUNBOOK.md §10.2` is the break-glass SQL Editor recovery path).
3. **Brute-force hardening on an unlocked phone:** Inside the self-reset branch, when `p_current_pin` does not match `encrypted_password`, check/increment `pin_attempts` (or log to `login_logs` with `success = false`) so someone holding the owner's unlocked phone cannot try 10,000 guesses against `admin_reset_pin` in a loop.

### 3.3 Interaction with Single-Owner Lock (`0058`) & `0035` Trigger
1. **`0035_owner_only_pin_reset.sql:55` hard-codes `'public.admin_reset_pin(uuid,text)'::regprocedure`!**
   ```sql
   select pg_get_userbyid(p.proowner) into v_owner
     from pg_proc p
    where p.oid = 'public.admin_reset_pin(uuid,text)'::regprocedure;
   ```
   If `0059` replaces `admin_reset_pin(uuid, text)` with `admin_reset_pin(uuid, text, text default null)` and drops the old 2-arg function (which you **must** do — leaving the 2-arg overload alive creates a direct RPC bypass around `p_current_pin`!), **`0059` MUST also `CREATE OR REPLACE FUNCTION public.guard_auth_password_change()`** to look up `'public.admin_reset_pin(uuid,text,text)'::regprocedure`! Otherwise **every** PIN reset crashes with `function public.admin_reset_pin(uuid,text) does not exist`!
2. **Single-owner lock (`admin_create_user`):** Because `0058` already blocks creating a 2nd active `owner` (`single_owner_only`), updating `v_min_pin := case when p_role = 'owner' then 8 when p_role in ('manager', 'co_owner') then 6 else 4 end` in `admin_create_user` only fires during fresh-DB bootstrap (0 active owners) or validation errors.
3. **Direct contradiction with existing tests (`10`, `14`, `31`) — MUST be acknowledged upfront:**
   - `tests/sql/14_admin_create_co_owner.sql:68-69`: passes `'12345'` for `'owner'` and asserts `'pin_must_be_6_to_12_digits'`. With the 8-digit floor, it raises `'pin_must_be_8_to_12_digits'` (or `'single_owner_only'` if checked first).
   - `tests/sql/31_pre_pilot_hardening.sql:341-342`: passes `'123456'` for `'owner'` and asserts `'single_owner_only'`. If PIN length is checked first, `'123456'` raises `'pin_must_be_8_to_12_digits'` instead! *(Note: checking `single_owner_only` BEFORE PIN length would keep `31:342` green, but would then break `14:68-69`! They cannot both pass unchanged.)*
   - `tests/sql/10_api_gap_fixes.sql:226-229, 514, 526`: asserts `'pin_must_be_6_to_12_digits'` for owner PIN `'12345'`, calls 2-arg `admin_reset_pin('1111...', '91827364')` with no `p_current_pin`, and checks `has_function_privilege(..., 'public.admin_reset_pin(uuid,text)', 'EXECUTE')`.
   - `tests/sql/31_pre_pilot_hardening.sql:417-421`: calls 2-arg `admin_reset_pin('1111...', '87654321')` (with owner's `encrypted_password IS NULL` in `fixture.sql`!) and asserts `auth.sessions` count stays `= 1`.
   - **Plain recommendation:** Do **NOT** weaken DB enforcement to preserve stale assertions. When building `0059`, explicitly update those exact 5 superseded test lines in `10`, `14`, and `31` (leaving `29`, `30`, and all other assertions in `31` untouched).

---

## Q4. OA-7 — Future-Date DB Cap & `unlock_month` RPC Design

### 4.1 Exact Tables Getting the Future-Date Cap (`<= Asia/Yangon today`)

1. **All 8 tables already attached to `guard_insert_today` (one function edit in `public.guard_insert_today()`):**
   - `daily_entries(entry_date)`, `agent_payments(payment_date)`, `expenses(expense_date)`, `inventory_movements(move_date)`, `agent_deposits(deposit_date)`, `write_offs(writeoff_date)`, `advances(advance_date)`, `cash_handovers(handover_date)`.
   - Logic order inside `guard_insert_today()`:
     ```sql
     v_today := (now() at time zone 'Asia/Yangon')::date;
     v_date  := (to_jsonb(new) ->> tg_argv[0])::date;
     if v_date is null or v_date > v_today then
       raise exception 'future_date_not_allowed: % cannot be in the future (Asia/Yangon)', tg_argv[0]
         using errcode = 'P0001';
     end if;
     if public.app_role() = 'owner' then
       return new; -- 0018 backdate exception preserved (Q6: no backdate cap)
     end if;
     if v_date is distinct from v_today then
       raise exception 'same_day_only: % must be today (Asia/Yangon)', tg_argv[0]
         using errcode = 'P0001';
     end if;
     return new;
     ```
2. **2 Owner-only tables that currently have NO insert-date guard:**
   - `agent_damage_charges(charge_date)` — add `if new.charge_date > (now() at time zone 'Asia/Yangon')::date then raise exception 'future_date_not_allowed: ...'` inside `damage_charge_snapshot()` (`BEFORE INSERT`).
   - `fleet_events(event_date)` — add `if new.event_date > (now() at time zone 'Asia/Yangon')::date then raise exception 'future_date_not_allowed: ...'` inside `fleet_events_before_insert()` (`BEFORE INSERT`).
3. **3 Month-keyed surfaces (prevent future months):**
   - `month_locks(month)`: add `CHECK (month = date_trunc('month', month)::date)` + `BEFORE INSERT` trigger rejecting `new.month > date_trunc('month', (now() at time zone 'Asia/Yangon')::date)::date` (`future_month_not_allowed`).
   - `bonuses(month)` & `pay_month(p_month)`: reject `month > to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM')` (`future_month_not_allowed`), and fix `PayrollPage.tsx:44` so `monthOptions()` starts at the current month rather than `m + 1`!
4. **UI `max={todayYangon()}` cleanup (3 remaining write pickers):**
   - `src/pages/InventoryPage.tsx:706` (`evDate`)
   - `src/pages/PayrollPage.tsx:608` (`advDate` — also disable for `!isPrimaryOwner` and send `todayYangon()`, matching `CloseoutPage` in `0058`!)
   - `src/pages/HandoverPage.tsx:270` (`date`)
   - *(Note: `CloseoutPage.tsx:447` was already fixed in `0058`; `EntriesPage`, `PaymentsPage`, `ExpensesPage`, `AgentDetailPage` already have `max={todayYangon()}`.)*

### 4.2 Exact `unlock_month` RPC Design

- **Signature:** `public.unlock_month(p_month date, p_reason text) returns void` (`SECURITY DEFINER`, `SET search_path = public`; `REVOKE ALL FROM public, anon; GRANT EXECUTE TO authenticated;`).
- **Close the direct-delete bypass:** `DROP POLICY IF EXISTS locks_delete ON public.month_locks;` (so direct `DELETE FROM month_locks` is blocked by RLS for all clients, including the Owner — `SPEC.md:12`!).
  - *Test impact:* Update `tests/sql/10_api_gap_fixes.sql:171-172` from direct `delete from month_locks` to `select unlock_month(..., 'test unlock')`.
- **Who can call it:** Primary active Owner ONLY — `if public.app_role() is distinct from 'owner' then raise exception 'owner_only' using errcode = '42501'; end if;` (OA-1 null-safe pattern).
- **Validation:**
  1. `p_month is not null and p_month = date_trunc('month', p_month)::date` → else `invalid_month`.
  2. `v_reason := btrim(coalesce(p_reason, ''));` with `char_length(v_reason) >= 2` (or `>= 5` if stricter desired; `>= 2` matches `0053` `fleet_events.reason` and `0055` `change_reason`) → else `unlock_reason_required`.
  3. Set transaction-local GUC `perform set_config('wf.month_unlock_reason', v_reason, true);` then `delete from public.month_locks where month = p_month returning * into v_deleted;`. If `not found`, raise `month_not_locked`.
- **Audit row (clean, single row, no schema bloat):**
  - Update `locks_audit` (or attach a dedicated `audit_month_lock_change()` trigger on `month_locks`) so that on `DELETE`, it reads `nullif(current_setting('wf.month_unlock_reason', true), '')` and writes **one** `audit_log` row:
    - `table_name = 'month_locks'`, `row_id = old.month::text`, `action = 'delete'`, `actor = auth.uid()`
    - `old_data = to_jsonb(old)` (`{month, locked_by, locked_at}`)
    - `new_data = jsonb_build_object('unlock_reason', v_reason)`
  - This avoids writing two audit rows (an artificial update + delete) and makes the unlock reason permanently visible in `HistoryPage` / `audit_log`.
- **Who gets alerted:** Every active `co_owner` and `manager` via `om_recipients(auth.uid())`:
  - `kind = 'month_unlock'`, `priority = 'high'`, `link = '/reports'`, `tag = 'month_unlock:' || to_char(p_month, 'YYYY-MM')`
  - Title: `'လ Lock ပြန်ဖွင့်ခြင်း'`
  - Body: `to_char(p_month, 'YYYY-MM') || ' လကို ' || coalesce(public.profile_display_label(auth.uid()), 'Owner') || ' မှ ပြန်ဖွင့်လိုက်ပါတယ် — အကြောင်းရင်း: ' || v_reason`
  - Add `'month_unlock'` to `KIND_STYLE` in `src/components/NotificationBell.tsx`.

---

## Q5. OA-11 + Self-Payroll + `write_offs` — Enforcement Layers & Edge Cases

### 5.1 OA-11 (UI-only confirmations — DB access rules already enforced)
Confirmations prevent accidental phone taps (`SPEC.md:40-42`) and live in the UI (backed by pure helper logic in `src/lib/` for unit testing):
1. **`initialize_bottle_stock` (`InventoryPage.tsx:191-219, 425`):** Two-step inline confirmation panel displaying filled, empty, with-agents, computed opening fleet total, and irreversibility notice; resets whenever `initFilled` or `initEmpty` changes.
2. **`resolve_bottle_count` (`InventoryPage.tsx:246-285, 627 AND 968`):** Two-step inline confirmation on **both** call sites (inline open-discrepancy card AND blind-count modal), displaying mode (`writeoff` / `surplus`), signed bottle delta, typed reason, and same-day/irreversibility warning; resets if reason changes.
3. **`MonthLock` (`HomePage.tsx:120-219` AND `ReportsPage.tsx:215-285`):** Extract a shared `<MonthLockCard />` component (eliminating the current duplicate implementation!) with:
   - Two-step inline confirmation on **Lock**, showing the target `YYYY-MM` and an extra red warning banner whenever `month === todayYangon().slice(0, 7)` (locking the active month freezes all factory deliveries immediately).
   - Inline **Unlock** panel (owner-only, replacing `window.confirm`) with mandatory reason input + confirmation button calling `supabase.rpc('unlock_month', { p_month, p_reason })`.

### 5.2 Self-Payroll Block — Mandatory DB Enforcement + UI Mirror
- **DB enforcement (all 4 surfaces — NEVER UI-only):**
  - Add a shared `BEFORE INSERT OR UPDATE OR DELETE` trigger (`guard_no_self_payroll()`, `SECURITY INVOKER`, enforced when `current_user in ('authenticated', 'anon')`) on **`salary_settings`**, **`bonuses`**, and **`advances`**:
    ```sql
    v_target := case when tg_op = 'DELETE' then old.user_id else new.user_id end;
    if v_target = auth.uid() then
      raise exception 'self_payroll_forbidden: users cannot modify their own payroll records'
        using errcode = 'P0001';
    end if;
    ```
    *(Using a `BEFORE` trigger instead of RLS-only gives an explicit `self_payroll_forbidden` error code for `friendlyError.ts` and covers `INSERT`, `UPDATE`, and `DELETE` identically.)*
  - Inside **`pay_month(p_user uuid, p_month text)`** (`SECURITY DEFINER`):
    - Reject `p_user = auth.uid()` with `self_payroll_forbidden`.
    - Also reject `p_month > to_char(now() at time zone 'Asia/Yangon', 'YYYY-MM')` (`future_month_not_allowed`) and reject paying an inactive, `owner`, or `agent` profile (`invalid_payroll_target`).
- **UI mirror (`PayrollPage.tsx`):** When `row.user.id === profile?.id`, render the card read-only with a clear notice (`ကိုယ်တိုင်၏ လစာ/အပိုဆု/ကြိုတင်ငွေကို ပြင်ဆင်၍ မရပါ`) and hide/disable salary save, bonus/advance add & delete, and Pay buttons.
- **Edge cases:**
  - *Owner paying themself:* Blocked in DB (`p_user = auth.uid()` AND `role = 'owner'`) and already hidden on `PayrollPage`.
  - *Cross-`co_owner` payroll (Brother A editing Brother B):* Allowed under strict self-block; confirm with owner whether `co_owner`/`manager` payroll should be primary-owner-only (see Q1.2).

### 5.3 `write_offs` OM Alert — Mandatory DB Trigger
- **Why DB trigger (never UI):** `write_offs` is inserted from **3 different UI pages** (`AgentDetailPage.tsx:280`, `CloseoutPage.tsx:285`, `ReportsPage.tsx:636`) plus direct PostgREST calls.
- **Trigger design (`writeoffs_notify`, `AFTER INSERT OR UPDATE OR DELETE`, `SECURITY DEFINER`):**
  - Calls `om_recipients(auth.uid())` so every *other* active OM (`owner`, `co_owner`, `manager`) receives a `priority = 'high'` notification:
    - `INSERT`: title `'ကြွေးပယ်ဖျက် မှတ်တမ်း'`, body with agent name, formatted MMK amount, actor display name (`profile_display_label(auth.uid())`), and `new.note`; `link = '/agents/' || new.agent_id`.
    - `UPDATE` / `DELETE`: title `'ကြွေးပယ်ဖျက် ပြင်ဆင်'` / `'ကြွေးပယ်ဖျက် ဖျက်သိမ်း'` with old→new amount/note, actor name, and `priority = 'high'` (preventing silent same-day tamper/delete).
  - Add `kind = 'write_off'` to `KIND_STYLE` in `src/components/NotificationBell.tsx`.
- **Edge cases:**
  - *Manager or Co-owner records a write-off:* Primary Owner (and the other Co-owner) immediately gets a high-priority alert.
  - *Owner records a write-off:* Both Co-owners get the high-priority alert (mutual accountability).
  - *Empty `note` via direct API:* Blocked by `BEFORE INSERT OR UPDATE` `char_length(btrim(coalesce(new.note, ''))) >= 2` (`writeoff_note_required`).

---

## Q6. Test Design (SQL + Unit)

### 6.1 New SQL Suite: `tests/sql/32_pre_pilot_hardening_pack2.sql`
All scenarios wrapped in `BEGIN ... ROLLBACK`:
1. **OA-2 (Immutability):**
   - For all **7** newly guarded tables (`expenses`, `agent_deposits`, `write_offs`, `advances`, `bonuses`, `cash_handovers`, `inventory_movements`): same-day `UPDATE` mutating `created_at` → rejected (`created_at_immutable`); mutating business date/`month` → rejected (`*_date_immutable` / `month_immutable`); mutating `created_by` (6 tables with column) → rejected (`created_by_immutable`); mutating `agent_id`/`user_id`/`employee_id` → rejected.
   - `daily_entries` & `agent_payments`: same-day `UPDATE` mutating `created_by` → rejected.
   - **Positive controls:** ordinary same-day edit on `expenses` (with `change_reason`) and same-day `cash_handovers` upsert changing `received`/`received_by` (by a different OM) still **succeed**!
2. **OA-3 (Owner PIN ≥ 8 + own-PIN confirm + session revocation):**
   - `admin_reset_pin` for `owner` with 6-digit or 7-digit PIN → rejected (`pin_must_be_8_to_12_digits`); for `co_owner`/`manager` with 6-digit PIN → still succeeds; for `staff` with 4-digit PIN → still succeeds.
   - Owner self-reset with `p_current_pin = NULL` or wrong PIN → rejected (`current_pin_required` / `current_pin_incorrect`); owner's hash and `auth.sessions` remain unchanged.
   - Owner currently on a **legacy 6-digit PIN** self-resets with `p_current_pin = '123456'` and `p_new_pin = '12345678'` → **succeeds**, hash updated, and **all** owner `auth.sessions` rows deleted!
   - Non-self reset (`co_owner` / `staff`) still works without `p_current_pin` and deletes target's `auth.sessions` while preserving owner's session.
   - Grant hygiene: `public.admin_reset_pin(uuid,text)` dropped; `public.admin_reset_pin(uuid,text,text)` granted to `authenticated` only; `guard_auth_password_change()` still blocks direct `auth.users` password updates by `authenticated` / `supabase_auth_admin`.
3. **OA-7 (Future-date cap + `unlock_month` RPC):**
   - Future date (`today + 1`) rejected with `future_date_not_allowed` **even as active primary `owner`** on all **10** date tables (`daily_entries`, `agent_payments`, `expenses`, `inventory_movements`, `agent_deposits`, `write_offs`, `advances`, `cash_handovers`, `agent_damage_charges`, `fleet_events`).
   - Positive control: Owner backdating (`today - 1`) in an unlocked month still **succeeds**.
   - `month_locks`: non-1st-of-month (`2026-01-15`) rejected; future month (`current_month + 1 month`) rejected (`future_month_not_allowed`).
   - `bonuses` & `pay_month`: future month rejected (`future_month_not_allowed`).
   - `unlock_month`:
     - Direct `DELETE FROM month_locks` as Owner → rejected (RLS denies, 0 rows deleted or denied).
     - `unlock_month` as `co_owner` / `staff` / deactivated (`NULL` role) → rejected (`owner_only`).
     - `unlock_month` with empty/whitespace/1-char reason → rejected (`unlock_reason_required`).
     - `unlock_month` on an unlocked month → rejected (`month_not_locked`).
     - `unlock_month` as Owner with valid reason → deletes `month_locks` row, writes **exactly 1** `audit_log` `delete` row with `new_data ->> 'unlock_reason' = <reason>`, and inserts `priority = 'high'`, `kind = 'month_unlock'` notification for active `co_owner` & `manager` (and NOT for the owner actor).
4. **Self-payroll block:**
   - Active `co_owner` & `manager` attempting `INSERT`/`UPDATE` on own `salary_settings`, `INSERT`/`UPDATE`/`DELETE` on own `bonuses`, `INSERT`/`UPDATE`/`DELETE` on own `advances`, or `pay_month(self, current_month)` → all rejected (`self_payroll_forbidden`).
   - Active `owner` attempting `pay_month(owner, current_month)` → rejected (`self_payroll_forbidden`).
   - Positive control: active `co_owner` setting salary, adding/deleting bonus & advance, and running `pay_month` for `paystaff` (`6666...`) still **succeeds**.
5. **`write_offs` OM alert:**
   - Blank `note = '   '` → rejected (`writeoff_note_required`).
   - `co_owner` inserting a `write_offs` row → creates `priority = 'high'`, `kind = 'write_off'` notification for active `owner` (with agent name, amount, reason) and NOT for the `co_owner` actor.
   - `owner` inserting a `write_offs` row → creates `priority = 'high'` notification for active `co_owner` & `manager`.
   - Same-day `UPDATE` and `DELETE` on `write_offs` also emit high-priority OM notifications.

### 6.2 Unit Tests (`tests/unit/`)
- **`tests/unit/pack2Guards.test.ts` (new):**
  - `evaluateMonthLockWarning(month, todayYmd)` — flags current month lock warning vs past month vs future month rejection.
  - `shouldResetInitStockConfirm(prev, next)` & `shouldResetResolveCountConfirm(prev, next)` — resets confirm state on any input change.
  - `validateOwnerOwnPinReset({ currentPin, newPin, confirmPin })` — requires non-empty `currentPin` (allows legacy 6-digit!), requires `newPin` 8–12 digits, requires `newPin === confirmPin`.
  - `canEditPayrollRow(targetUserId, viewerUserId)` — returns `false` on self, `true` on others.
- **`tests/unit/friendlyError.test.ts` (extend):** Map all new `0059` codes (`created_at_immutable`, `*_date_immutable`, `future_date_not_allowed`, `future_month_not_allowed`, `unlock_reason_required`, `month_not_locked`, `self_payroll_forbidden`, `pin_must_be_8_to_12_digits`, `current_pin_required`, `current_pin_incorrect`, `writeoff_note_required`) to Burmese messages (and verify every new UI string is added to `src/lib/i18nDict.ts`).

### 6.3 Existing Suites Impact (`29`, `30`, `31`, `10`, `14`)
- **`29_agent_monitor.sql` & `30_agent_monitor_silence.sql`:** **100% untouched and green.**
- **`10_api_gap_fixes.sql`, `14_admin_create_co_owner.sql`, `31_pre_pilot_hardening.sql`:** **Will NOT stay green untouched** unless Pack 2 weakens DB security — specifically:
  - `10_api_gap_fixes.sql:171-172` (direct `DELETE FROM month_locks` → `unlock_month`)
  - `10_api_gap_fixes.sql:226-229, 514, 526` (6-digit owner PIN, 2-arg self-reset without `p_current_pin`, 2-arg signature check)
  - `14_admin_create_co_owner.sql:68-69` (6-digit owner PIN expectation)
  - `31_pre_pilot_hardening.sql:341-342, 417-421` (6-digit PIN in `single_owner_only` test; 2-arg self-reset preserving session)
- **Recommendation:** Authorize targeted updates to those exact superseded lines in `10`, `14`, and `31` (explicitly documented in the build report) rather than leaving an unguarded 2-arg `admin_reset_pin` or direct `DELETE FROM month_locks` backdoor in Postgres.

---

## Q7. Plain Statement of Everything Wrong in the Draft Framing

1. **"Existing suites 29/30/31 must stay untouched and green" conflicts with DB-enforced OA-3 (and `10` conflicts with OA-7 + OA-3).** Do not ask the builder to satisfy both simultaneously; authorize updating the 5 superseded OA-3/OA-7 lines in `10`/`14`/`31` while keeping `29`/`30` and all non-superseded assertions untouched.
2. **"OA-2 on 6 money tables" undercounts by 1** — `inventory_movements` is a 7th `UPDATE`-able same-day table (`0051:366`, `0003:100`), and `daily_entries`/`agent_payments` still leave `created_by` mutable on `UPDATE`. Also `cash_handovers` has no `created_by` column (trap for any naive shared trigger).
3. **"Self-payroll block: cannot create/edit their own salary/bonus" misses `advances`, `DELETE`s, and `pay_month()`** — a co-owner could still issue/delete their own advance or run irreversible `pay_month` on themselves unless all 4 surfaces are covered in DB.
4. **OA-11 omits the 2nd `resolve_bottle_count` button** (`InventoryPage.tsx:968` inside the blind-count modal) and treats Month Lock as one UI when it is currently duplicated in `HomePage.tsx` and `ReportsPage.tsx`.
5. **OA-7's `PayrollPage` future-month bug:** `PayrollPage.tsx:44` deliberately puts *next month* (`m + 1`) at the top of its month selector; adding a DB future-month cap on `bonuses`/`pay_month` requires fixing `monthOptions()` in `PayrollPage.tsx` at the same time.
