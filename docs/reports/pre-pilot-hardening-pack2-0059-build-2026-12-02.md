# Build Report — Pre-Pilot Hardening Pack 2 (`0059`)

- **Date:** 2026-12-02
- **Branch:** `feat/pre-pilot-hardening-pack2-0059`
- **Base:** `origin/main @ 813d159` (verified `supabase/migrations/0058_pre_pilot_hardening.sql` / PR #45 merged at `813d159` before branching)
- **Migration:** `supabase/migrations/0059_pre_pilot_hardening_pack2.sql` + byte-identical append to `supabase/apply_all.sql` (`41,384` bytes verified)
- **Live Supabase:** **NOT touched.** Migration is repo code only; applying to live Supabase requires separate explicit owner approval.
- **PR Merge:** **NOT merged.** Ready for independent review by Muse and owner decision.

---

## 1. Scope Delivered (Migration Internal Order + UI)

### 1) OA-2 — Immutable Identity / Date / Creator Columns on `UPDATE`
- Added shared `BEFORE UPDATE` trigger function `public.guard_immutable_columns()` (`SECURITY INVOKER`) attached with `z_` prefix so every table's `*_same_day` trigger still fires first (keeping `tests/sql/24_pack1_staff_holes.sql` green) while `z_expenses_immutable_columns` still sorts before `zzz_expenses_change_reason` (`0055`):
  - `z_expenses_immutable_columns` on `public.expenses`: freezes `expense_date`, `created_by`.
  - `z_deposits_immutable_columns` on `public.agent_deposits`: freezes `agent_id`, `deposit_date`, `created_by`.
  - `z_writeoffs_immutable_columns` on `public.write_offs`: freezes `agent_id`, `writeoff_date`, `created_by`.
  - `z_advances_immutable_columns` on `public.advances`: freezes `user_id`, `advance_date`, `created_by`.
  - `z_bonuses_immutable_columns` on `public.bonuses`: freezes `user_id`, `month`, `created_by`.
  - `z_handovers_immutable_columns` on `public.cash_handovers`: freezes `employee_id`, `handover_date` (no `created_by` column on `cash_handovers`; `received_by` intentionally remains mutable).
  - `z_inventory_immutable_columns` on `public.inventory_moves`: freezes `move_date`, `created_by`.
- Extended `public.entries_before_write()` and `public.payments_before_write()` to also freeze `created_by` (`created_by_immutable`) on `UPDATE` (preserving existing `entry_date`/`payment_date`/`agent_id` immutability and `edit_daily_entry` behaviour).

### 2) OA-7A — Future-Date & Future-Month Caps (Yangon Calendar)
- Extended `public.guard_insert_today()` (covers `daily_entries`, `agent_payments`, `expenses`, `agent_deposits`, `write_offs`, `advances`, `cash_handovers`, `inventory_moves`) to reject `date_val > today_yangon()` for ALL roles (including primary owner) with `future_date_not_allowed` before owner backdate bypass.
- Extended `public.damage_charge_snapshot()` (`agent_damage_charges`) and `public.fleet_events_before_insert()` (`fleet_events`) to reject future `charge_date` / `event_date` with `future_date_not_allowed`.
- Added `month_locks_first_of_month` `CHECK` constraint (`month = date_trunc('month', month)::date`) and `BEFORE INSERT` trigger `month_locks_no_future` (`future_month_not_allowed`) on `public.month_locks`.
- Added `BEFORE INSERT` trigger `bonuses_no_future_month` (`future_month_not_allowed`) on `public.bonuses` (rejecting `month > to_char(today_yangon(), 'YYYY-MM')`).
- UI date pickers: verified/added `max={todayYangon()}` across transaction date forms (`HandoverPage.tsx`, `InventoryPage.tsx`, `PayrollPage.tsx`, plus existing `EntriesPage`, `PaymentsPage`, `ExpensesPage`, `AgentDetailPage`, `CloseoutPage`), and started `PayrollPage.tsx`'s `monthOptions()` at the current Yangon month instead of +1 month.

### 3) OA-7B — Audited, Reason-Required `unlock_month` RPC
- Dropped direct client `DELETE` policy `locks_delete` on `public.month_locks` (direct client `DELETE` now fails with RLS).
- Replaced `public.audit_month_lock_change()` trigger to capture transaction-local `current_setting('wf.month_unlock_reason', true)` on `DELETE`, writing a single `audit_log` row (`action = 'delete'`, `old_data = to_jsonb(old)`, `new_data = jsonb_build_object('unlock_reason', ...)`).
- Added `public.unlock_month(p_month date, p_reason text)` (`SECURITY DEFINER`, `GRANT EXECUTE TO authenticated`, `REVOKE FROM public, anon`):
  - Null-safe primary-owner gate: `public.app_role() is distinct from 'owner'` → `forbidden: owner only`.
  - Validates `p_month` is non-null 1st of month (`invalid_month`) and `length(trim(p_reason)) >= 2` (`unlock_reason_required`).
  - Sets `wf.month_unlock_reason`, deletes `month_locks` row (`RETURNING * INTO v_deleted`), clears `wf.month_unlock_reason`, and checks `v_deleted.month is null` (`month_not_locked`).
  - Sends high-priority `month_unlock` notification to `public.om_recipients(v_caller)`.
- Built shared `src/components/MonthLockCard.tsx` wired into **both** `HomePage.tsx` (`collapsible`) and `ReportsPage.tsx` (`className="print:hidden"`):
  - Two-step inline confirmation for locking a month with an extra red warning banner when locking the current Yangon month (OA-11) and blocking future months (`max={currentYm}`).
  - Inline mandatory-reason unlock panel calling `supabase.rpc('unlock_month', ...)` (primary owner only; no `window.confirm`, no direct `DELETE`).
- Added `month_unlock` badge styling to `src/components/NotificationBell.tsx`.

### 4) `write_offs` — Mandatory Note & High-Priority OM Alert (Q2)
- Kept existing OM `write_offs` write policies as decided (`Q2`).
- Added `BEFORE INSERT OR UPDATE` trigger `writeoffs_note_required` calling `public.guard_writeoff_note()` (`length(trim(coalesce(new.note, ''))) < 2` → `writeoff_note_required`).
- Added `AFTER INSERT OR UPDATE OR DELETE` trigger `writeoffs_notify_om` calling `public.notify_on_writeoff()` sending a high-priority `write_off` notification to `public.om_recipients(auth.uid())` (detailing agent name, amount, date, action, and note).
- Added `write_off` badge styling to `src/components/NotificationBell.tsx`.

### 5) Payroll — Block Self-Payroll & Exclude `owner`/`co_owner` (Q3a + 2026-12-02 Owner Fact)
- Owner fact (2026-12-02): the three brothers take NO salaries (they split net profit equally), so `owner` and `co_owner` are never payroll targets.
- Added `BEFORE INSERT OR UPDATE OR DELETE` trigger `guard_no_self_payroll()` on `public.salary_settings`, `public.bonuses`, and `public.advances`:
  - Rejects any write where `target_user_id = auth.uid()` (`self_payroll_forbidden`).
  - Rejects any write where target's `profiles.role IN ('owner', 'co_owner', 'agent')` (`invalid_payroll_target`).
- Updated `public.pay_month(p_user uuid, p_month text)` to reject:
  - Self-pay (`p_user = auth.uid()` → `self_payroll_forbidden`).
  - Future month (`p_month > to_char(today_yangon(), 'YYYY-MM')` → `future_month_not_allowed`).
  - Inactive or non-salaried target (`role NOT IN ('staff', 'manager')` → `invalid_payroll_target`).
- Updated `src/pages/PayrollPage.tsx`:
  - Excludes `owner` and `co_owner` from the payroll population list (salaried staff & hired managers only).
  - Read-only notice (`ကိုယ်တိုင်၏ လစာ/အပိုဆု/ကြိုတင်ငွေကို ပြင်ဆင်၍ မရပါ`) and disabled/hidden edit/add/delete/pay controls when viewing own row (`canEditPayrollRow` in `src/lib/pack2Guards.ts`).
  - Non-primary-owner `advance_date` input clamped to `todayYangon()` and disabled; primary owner input capped with `max={todayYangon()}`.

### 6) OA-3 Remainder — Owner PIN Floor 8–12, Current-PIN Self-Reset Verification & Self-Session Revocation (Q7)
- Raised `'owner'` PIN minimum from 6 to 8 digits (`8–12`, raising `pin_must_be_8_to_12_digits`) in both `public.admin_create_user` and `public.admin_reset_pin` (`co_owner`/`manager` stay `6–12`, `staff`/`agent` stay `4–12`).
- Dropped 2-arg `public.admin_reset_pin(uuid, text)` and created 3-arg `public.admin_reset_pin(p_user_id uuid, p_new_pin text, p_current_pin text default null)`:
  - Validates caller (`app_role() is distinct from 'owner'`) and new PIN length first.
  - On self-reset (`p_user_id = v_caller`): requires non-empty `p_current_pin` (`current_pin_required`; accepts legacy 6-digit owner PIN so existing owner can upgrade cleanly) and verifies against `auth.users.encrypted_password` via `extensions.crypt(p_current_pin, v_enc)` (`current_pin_incorrect`).
  - Deletes ALL `auth.sessions` for `p_user_id` on **both** non-self AND self reset.
  - **Postgres transaction rollback note:** Because `RAISE EXCEPTION 'current_pin_incorrect'` rolls back any DML executed inside the same SQL function invocation, `UsersPage.tsx` also calls `supabase.rpc('log_failed_login', { p_username, p_user_agent: 'own_pin_reset' })` when `current_pin_incorrect` is returned so the failed attempt is durably logged in `pin_attempts`/`login_logs`.
- Updated `public.guard_auth_password_change()` (from `0035`) to check `'public.admin_reset_pin(uuid,text,text)'::regprocedure` instead of the dropped 2-arg signature.
- Updated `src/pages/UsersPage.tsx`:
  - Detects `isSelf={p.id === me?.id}` in `PinResetEditor`; renders 3-field form (current PIN, new PIN 8–12 digits, confirm new PIN) validated via `validateOwnerOwnPinReset` (`src/lib/pack2Guards.ts`), calls 3-arg `admin_reset_pin`, then signs out (`supabase.auth.signOut()`) and navigates to `/login`.
  - Updated PIN hint copy to reflect owner `8+` digits.

### 7) OA-11 — Two-Step Confirmations on High-Blast-Radius Owner Actions
- `MonthLockCard.tsx`: two-step lock confirmation with extra red warning when locking the current Yangon month (used on both `HomePage` and `ReportsPage`).
- `InventoryPage.tsx`:
  - Two-step confirmation for `initialize_bottle_stock` showing filled, empty, with-agents, opening fleet total, and irreversibility notice; automatically resets when filled or empty inputs change (`shouldResetInitStockConfirm`).
  - Shared two-step confirmation for **both** `resolve_bottle_count` call sites (inline open-discrepancy card AND blind-count modal) showing mode (`writeoff`/`surplus`), signed delta, typed reason, and same-day undo/permanent notice; automatically resets when reason or mode changes (`shouldResetResolveCountConfirm`) or when closing/recounting.

### 8) Error Messages, i18n & Unit Tests
- Added Burmese mappings for all 0059 error codes in `src/lib/friendlyError.ts` (and excluded `unlock_reason_required` from the generic `reason_required` branch so it surfaces its specific unlock-reason copy).
- Added all 49 new Burmese UI strings and error messages to `src/lib/i18nDict.ts` (verified 0 duplicate keys, 0 forbidden Burmese terms `ပုလင်း`/`ရောင်းရငွေ`/`ရောင်းအား`).
- Created `tests/unit/pack2Guards.test.ts` (14 tests) and extended `tests/unit/friendlyError.test.ts` for every 0059 error code.

---

## 2. Authorized Updates to Existing SQL Test Suites (Item 7)

Only the exact lines superseded by 0059 behavior were updated, as explicitly authorized by the owner (2026-12-02):

1. `tests/sql/10_api_gap_fixes.sql`:
   - Lines 171–174: replaced direct `DELETE FROM month_locks` with `SELECT unlock_month(..., 'test unlock')` (superseded by OA-7B dropping `locks_delete`).
   - Lines 228–231: updated owner PIN error expectation from `pin_must_be_6_to_12_digits` to `pin_must_be_8_to_12_digits` and passed current PIN `'123456'` to 3-arg `admin_reset_pin` for owner self-reset (superseded by OA-3).
   - Lines 516 & 528: updated `admin_reset_pin(uuid,text)` signature check to `admin_reset_pin(uuid,text,text)` (superseded by OA-3).
2. `tests/sql/14_admin_create_co_owner.sql`:
   - Line 68: updated owner PIN length expectation from `pin_must_be_6_to_12_digits` to `pin_must_be_8_to_12_digits` (superseded by OA-3).
3. `tests/sql/31_pre_pilot_hardening.sql`:
   - Line 342: updated `admin_create_user` owner test PIN from `'123456'` to `'12345678'` so it reaches `single_owner_only` after the new 8-digit floor.
   - Lines 400–426: seeded bcrypt hash for owner fixture, passed current PIN `'123456'` to 3-arg `admin_reset_pin`, and asserted `auth.sessions` count = `0` on self-reset (superseded by OA-3).
4. **Protected suites 100% untouched:** `tests/sql/29_agent_monitor.sql` and `tests/sql/30_agent_monitor_silence.sql` have zero diff and both PASS.

---

## 3. Explicitly Out of Scope & Untouched Surfaces

- **Out of scope (not built):** `OA-6` remainder, `OA-8`, `OA-12`, `OA-13` remainder, `OA-14`, `Q3b`, `Q4`, `Q6`, `Q8`, `Q9`, any profit-split feature, any ownership-transfer RPC.
- **Untouched RPCs confirmed:** `agent_bottle_monitor`, `agent_bottle_monitor_silence`, `record_bottle_count`, `finalize_closeout`, `edit_daily_entry`, `save_entry_with_payment`, `login_check`, `record_login_attempt`, and same-day / month-lock clock logic were NOT modified.

---

## 4. Security Checklist (`AGENTS.md`)

- [x] **New tables / triggers:** No new table added; new triggers attached to `expenses`, `agent_deposits`, `write_offs`, `advances`, `bonuses`, `cash_handovers`, `inventory_moves`, `month_locks`, `salary_settings`.
- [x] **Query paths:** Agent isolation (`04_agent_isolation.sql`) and Staff `agent_contacts` restriction (`31_pre_pilot_hardening.sql`) remain intact and PASS.
- [x] **Edit/delete paths:** Same-day trigger (`01_same_day_guard.sql`, `24_pack1_staff_holes.sql`) and month-lock trigger (`02_month_lock.sql`) still apply to ALL roles; immutable-column triggers fire after same-day guards.
- [x] **`audit_log`:** Strictly insert-only (`31_pre_pilot_hardening.sql` PASS); `unlock_month` writes a single `audit_log` delete entry carrying `unlock_reason`.
- [x] **Function grants:** Internal/trigger functions (`guard_immutable_columns`, `guard_month_lock_future`, `guard_bonus_future_month`, `audit_month_lock_change`, `guard_writeoff_note`, `notify_on_writeoff`, `guard_no_self_payroll`, `guard_auth_password_change`) revoked from `public, anon, authenticated`; `unlock_month(date, text)` and `admin_reset_pin(uuid, text, text)` granted to `authenticated` only (verified in `32_pre_pilot_hardening_pack2.sql`).
- [x] **i18n & terminology:** All 49 new Burmese strings added to `src/lib/i18nDict.ts` (`1,471` unique keys, `0` duplicates); zero forbidden terms (`ပုလင်း`, `ရောင်းရငွေ`, `ရောင်းအား`).

---

## 5. Actual Verification Gate Outputs

### Gate 1 — SQL Database Rules Suite (`tests/run-sql-tests.sh` on Docker `postgres:17` + `postgresql-17-cron`, matching CI)

Command:
```bash
WF_SQL_IN_PLACE=1 DATABASE_URL=postgresql://postgres:postgres@127.0.0.1:55432/postgres bash tests/run-sql-tests.sh
```

Actual output (exit code `0`):
```text
SQL target: in-place throwaway 127.0.0.1:55432/postgres (database is not dropped)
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
SUITE RESULT: ALL PASS
```

### Gate 2 — Unit Tests (`npm test`)

Actual output (exit code `0`):
```text
npm notice run water-factory-management-system@0.1.0 test
npm notice run vitest run

 RUN  v5.1.0 /home/antigravity/Khinelintun91/water-factory-management-system

  ✓ tests/unit/friendlyError.test.ts (20 tests) 50ms
  ✓ tests/unit/handoverCount.test.ts (27 tests) 24ms
  ✓ tests/unit/entryMode.test.ts (20 tests) 20ms
  ✓ tests/unit/agentMonitor.test.ts (9 tests) 39ms
  ✓ tests/unit/offlineQueue.test.ts (8 tests) 37ms
  ✓ tests/unit/entrySafety.test.ts (14 tests) 94ms
  ✓ tests/unit/cashAllocation.test.ts (21 tests) 20ms
  ✓ tests/unit/bottleCount.test.ts (12 tests) 20ms
  ✓ tests/unit/pack2Guards.test.ts (14 tests) 16ms
  ✓ tests/unit/profileFetch.test.ts (13 tests) 12ms
  ✓ tests/unit/authRoles.test.ts (11 tests) 18ms
  ✓ tests/unit/cardFace.test.ts (4 tests) 8ms
  ✓ tests/unit/themeToggle.test.ts (4 tests) 12ms
  ✓ tests/unit/closeoutGuard.test.ts (7 tests) 8ms
  ✓ tests/unit/backupOverdue.test.ts (3 tests) 8ms
  ✓ tests/unit/moneyInput.test.ts (3 tests) 16ms

 Test Files  16 passed (16)
      Tests  190 passed (190)
   Start at  03:59:07
   Duration  5.18s (import 40%, tests 30%, transform 20%, worker 9%, environment 1%)
```

### Gate 3 — TypeScript & Production Build (`npm run build`)

Actual output (exit code `0`):
```text
npm notice run water-factory-management-system@0.1.0 build
npm notice run node scripts/gen-icons.mjs && tsc --noEmit && vite build
icon: public/icons/icon-192.png 1782 bytes
icon: public/icons/icon-512.png 5504 bytes
icon: public/icons/maskable-512.png 3724 bytes
icon: public/apple-touch-icon.png 1182 bytes
icon: public/favicon.png 606 bytes
vite v7.3.7 building client environment for production...
transforming...
✓ 524 modules transformed.
rendering chunks...
computing gzip size...
dist/index.html                                0.89 kB │ gzip:   0.46 kB
dist/assets/index-CA1HGbug.css                67.20 kB │ gzip:  11.00 kB
dist/assets/MonthlyTrendChart-Bo8BuNj6.js    410.94 kB │ gzip: 118.46 kB
dist/assets/xlsx-DYas4hFQ.js                 429.18 kB │ gzip: 142.94 kB
dist/assets/index-954b6adZ.js              1,040.28 kB │ gzip: 262.58 kB
✓ built in 12.20s
```
