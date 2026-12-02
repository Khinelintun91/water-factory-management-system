# Build Report — Pre-Pilot Hardening Pack 1 (`0058`)

- **Date:** 2026-12-01
- **Branch:** `feat/pre-pilot-hardening-0058`
- **Base:** `origin/main @ bd4afcc` (verified `supabase/migrations/0057_agent_monitor_silence.sql` / PR #44 merged before branching)
- **Migration:** `supabase/migrations/0058_pre_pilot_hardening.sql` + byte-identical append to `supabase/apply_all.sql` (`50,194` bytes verified)
- **Live Supabase:** **NOT touched.** Migration is repo code only; applying to live Supabase requires separate explicit owner approval.
- **PR Merge:** **NOT merged.** Ready for independent review by Muse and owner decision.

---

## 1. Scope Delivered (Items 1–8)

### 1) OA-1 — NULL-role `app_role()` bypass closed
- Replaced `app_role() <> 'owner'` with `public.app_role() is distinct from 'owner'` in:
  - `public.hard_delete_agent(uuid)`
  - `public.initialize_bottle_stock(integer, integer, text)`
  - `public.resolve_bottle_count(uuid, text, text)`
  - `public.finalize_closeout(uuid, integer, integer, text)` (defensively on the `missing > 0` branch)
- Verified in `tests/sql/31_pre_pilot_hardening.sql` against deactivated (`active = false`) and profile-less (`auth.users` only) callers (`app_role() IS NULL`), active `co_owner`, active `staff`, and active `owner`.

### 2) OA-9 — `audit_log` grant hygiene & immutability trigger
- `REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.audit_log FROM public, anon, authenticated;` (`authenticated` keeps `SELECT`; RLS policy `audit_select` continues restricting reads to `is_owner_manager()`).
- Added statement-level trigger `audit_log_immutable` (`BEFORE UPDATE OR DELETE OR TRUNCATE ON public.audit_log FOR EACH STATEMENT`) calling `public.guard_audit_log_immutable()` (`RAISE EXCEPTION 'audit_log_immutable'`), enforced even against privileged roles, while ordinary `audit_row_change()` `INSERT`s continue working unaffected.
- Updated `tests/post-grants.sql` to re-apply the `audit_log` `REVOKE` after its blanket test grant so test privileges match production.

### 3) Remove `user_roles` (one user = one primary role)
- Rewired all 6 SQL functions referencing `public.user_roles` to read `public.profiles` primary role only (`co_owner` counts as `manager`):
  1. `public.has_role(public.user_role)`
  2. `public.om_recipients(uuid)`
  3. `public.send_daily_digest()`
  4. `public.guard_received_by()`
  5. `public.staff_directory()`
  6. `public.edit_daily_entry(...)`
- Dropped `public.user_roles` table, its RLS policies, and its audit trigger.
- Removed all `user_roles` queries and extra-role UI/export/import code across:
  - `src/context/AuthContext.tsx`
  - `src/pages/UsersPage.tsx`
  - `src/pages/PayrollPage.tsx`
  - `src/pages/HandoverPage.tsx`
  - `src/lib/backup.ts`
  - `scripts/restore-import.mjs`
  - `SPEC.md`
  - `tests/sql/10_api_gap_fixes.sql` & `tests/sql/25_pack2_receiver_deactivated.sql` (reworked to primary `co_owner` / `staff` fixtures while preserving all original assertion intents)

### 4) OA-4 lock-in — Sole active primary owner & immutable profile columns
- Added partial unique index `public.profiles_one_active_owner ON public.profiles (role) WHERE role = 'owner' AND active`.
- Updated `public.admin_create_user(...)` to reject creating a second active `'owner'` with `single_owner_only` **after** the PIN-length check (preserving `tests/sql/14_admin_create_co_owner.sql` untouched).
- Added `BEFORE UPDATE` trigger `zzz_profiles_immutable_columns` on `public.profiles` (sorts **after** `profiles_last_owner` so `tests/sql/06_last_owner_guard.sql` stays untouched; `SECURITY INVOKER`; enforced for `authenticated` and `anon`):
  - Blocks changing `username` (`profile_username_immutable`).
  - Blocks changing `role` (`profile_role_immutable`).
  - Blocks changing `agent_id` (`profile_agent_link_immutable`), except `AgentsPage`'s one-time `old.role = 'agent' AND old.agent_id IS NULL AND new.agent_id IS NOT NULL` link to an open, unarchived agent (second change blocked).
  - Allows `display_name` and `active` updates as before.
- `UsersPage.tsx` removes `'owner'` from the account-creation role dropdown (`CREATABLE_ROLES`) and maps `single_owner_only`.

### 5) OA-3 subset — Session revocation on non-self PIN reset
- Updated `public.admin_reset_pin(uuid, text)` to delete `auth.sessions WHERE user_id = p_user_id` when `p_user_id IS DISTINCT FROM v_caller`.
- Self-reset (`p_user_id = v_caller`) preserves caller sessions so the primary owner is not logged out while rotating their own PIN.

### 6) OA-5 — Close-out price-difference expense immutability & two-step confirmation
- Preserved `public.finalize_closeout(uuid, integer, integer, text)` exact 4-argument signature (`0031`/`0034`).
- Added `public.expenses.source_settlement_id uuid UNIQUE REFERENCES public.agent_settlements(id) ON DELETE RESTRICT`, stamped inside `finalize_closeout`.
- Added `BEFORE INSERT OR UPDATE OR DELETE` trigger `expenses_guard_settlement` (sorts **before** `zzz_expenses_change_reason`; `SECURITY INVOKER`; client roles only) raising `settlement_expense_rpc_only` on direct client `INSERT` with non-null `source_settlement_id` and `settlement_expense_immutable` on `UPDATE`/`DELETE` of any settlement-linked expense.
- `ExpensesPage.tsx`: hides Edit/Delete buttons on settlement-linked rows and shows read-only badge `စာရင်းပိတ် အလိုအလျောက်`.
- `CloseoutPage.tsx` + `src/lib/closeoutGuard.ts`: two-step inline confirmation panel showing returned bottles, missing bottles, net refund / agent owes, and irreversibility notice (`စာရင်းပိတ်ပြီးရင် ပြန်ပြင်လို့ မရပါ။`), resetting automatically whenever `returned` or `price` inputs change.

### 7) OA-10 — Canonical auth role derivation & co-owner UI lockout fixes
- Added pure `src/lib/roles.ts` (`deriveAuthRoles`, `canAccessRoute`), exported `isPrimaryOwner`, `isOM`, `isStaffPlus` from `AuthContext.tsx`.
- `App.tsx`: `/users` and `/damage-items` enforce `primaryOwnerOnly` in **both** `<Guard>` and `NAV.filter` via shared `canAccessRoute`.
- Fixed `co_owner` UI lockouts:
  - `AgentsPage.tsx`: `canManage = isOM`; `loadLinkable`, account-link picker, and `profiles.update({ agent_id })` gated on `isPrimaryOwner`.
  - `DisputesPage.tsx`: `canManage = isOM`, `isAgent = !isStaffPlus && profile?.role === 'agent'`.
  - `ReportsPage.tsx`: `MonthLockSection` rendered for `isOM`; unlock button gated on `isPrimaryOwner`.
  - `SettingsPage.tsx`: `isOwner = isPrimaryOwner`.
  - `CloseoutPage.tsx`: `missing > 0 && !isPrimaryOwner` disables finalize and shows `ပျောက်ဗူးရှိသော စာရင်းပိတ်ခြင်းကို ပိုင်ရှင်သာ လုပ်ဆောင်နိုင်ပါသည်`; Step 2 payment date input disabled (`max={todayYangon()}`) for non-owners.
- Consolidated remaining hand-rolled role checks onto canonical booleans with zero unintended behaviour change across `HomePage.tsx`, `EntriesPage.tsx`, `PaymentsPage.tsx`, `ExpensesPage.tsx`, `InventoryPage.tsx`, `AgentDetailPage.tsx`, and `UsersPage.tsx`.
- Added every new Burmese UI string and `friendlyError.ts` message to `src/lib/i18nDict.ts` in the same commit.

### 8) Break-glass recovery & ownership transfer runbook
- Updated `docs/RESTORE-RUNBOOK.md` (§10) with:
  - Sealed offline copy checklist (family safe).
  - Emergency primary owner PIN reset via Supabase Dashboard SQL Editor (`postgres`).
  - Atomic primary ownership transfer transaction keeping `guard_last_owner` active (dropping `profiles_one_active_owner` inside `BEGIN ... COMMIT`, promoting the new owner first, demoting the old owner second, recreating the unique index, verifying `count(*) = 1`, revoking both accounts' sessions). No ownership-transfer RPC added.

---

## 2. Explicitly Out of Scope (Pack 2 — Not Built)

- `OA-2`, `OA-3` remainder (8-digit owner PIN minimum, own-PIN confirmation, self-reset session kill), `OA-7`, `OA-11`, self-payroll block, `write_offs` OM alert, and `OA-6` / `OA-8` / `OA-12` / `OA-13` / `OA-14`.
- **Timing-sensitive RPCs:** No timing-sensitive RPCs were touched (`login_check`, `record_login_attempt`, `pay_month`, `agent_monitor`, `agent_monitor_silence`, and same-day / month-lock clock logic are untouched).
- **Protected test suites:** `tests/sql/06_last_owner_guard.sql`, `tests/sql/14_admin_create_co_owner.sql`, `tests/sql/29_agent_monitor.sql`, and `tests/sql/30_agent_monitor_silence.sql` were NOT modified and all pass.

---

## 3. Security Checklist (`AGENTS.md`)

- [x] **New tables / columns:** No new table added; `user_roles` dropped; `expenses.source_settlement_id` protected by `expenses_guard_settlement` trigger + FK `ON DELETE RESTRICT` + unique constraint.
- [x] **Query paths:** Agent role still sees only own rows (`04_agent_isolation.sql` PASS); Staff still cannot read `agent_contacts` (`31_pre_pilot_hardening.sql` PASS).
- [x] **Edit/delete paths:** Same-day trigger (`01_same_day_guard.sql`) and month-lock trigger (`02_month_lock.sql`) still apply to ALL roles; settlement-linked expenses are immutable even on the same day.
- [x] **`audit_log`:** Strictly insert-only for all roles (`REVOKE INSERT/UPDATE/DELETE/TRUNCATE` from `public, anon, authenticated` + statement-level `BEFORE UPDATE OR DELETE OR TRUNCATE` immutability trigger).
- [x] **Function grants:** Internal/trigger functions (`guard_audit_log_immutable`, `guard_profile_columns`, `guard_settlement_expense`, `om_recipients`, `send_daily_digest`, `guard_received_by`) revoked from `public, anon, authenticated`; client RPCs granted to `authenticated` only (verified in `31_pre_pilot_hardening.sql`).
- [x] **i18n & terminology:** All new Burmese strings added to `src/lib/i18nDict.ts`; zero occurrences of forbidden terms (`ပုလင်း`, `ရောင်းရငွေ`, `ရောင်းအား`).

---

## 4. Actual Verification Gate Outputs

### Gate 1 — SQL Database Rules Suite (`tests/run-sql-tests.sh` on Docker `postgres:17` + `postgresql-17-cron`, matching CI)

Command:
```bash
DATABASE_URL=postgres://postgres@127.0.0.1:5432/postgres WF_SQL_IN_PLACE=1 bash tests/run-sql-tests.sh
```

Actual output (exit code `0`):
```text
SQL target: in-place throwaway 127.0.0.1:5432/postgres (database is not dropped)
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
SUITE RESULT: ALL PASS
```

### Gate 2 — Unit Tests (`npm test`)

Actual output (exit code `0`):
```text
npm notice run water-factory-management-system@0.1.0 test
npm notice run vitest run

 RUN  v5.1.0 /home/antigravity/Khinelintun91/water-factory-management-system

 ✓ tests/unit/authRoles.test.ts (11 tests) 16ms
 ✓ tests/unit/offlineQueue.test.ts (8 tests) 24ms
 ✓ tests/unit/cashAllocation.test.ts (21 tests) 15ms
 ✓ tests/unit/agentMonitor.test.ts (9 tests) 110ms
 ✓ tests/unit/themeToggle.test.ts (4 tests) 10ms
 ✓ tests/unit/closeoutGuard.test.ts (7 tests) 18ms
 ✓ tests/unit/friendlyError.test.ts (19 tests) 112ms
 ✓ tests/unit/entrySafety.test.ts (14 tests) 68ms
 ✓ tests/unit/bottleCount.test.ts (12 tests) 25ms
 ✓ tests/unit/moneyInput.test.ts (3 tests) 10ms
 ✓ tests/unit/handoverCount.test.ts (27 tests) 35ms
 ✓ tests/unit/entryMode.test.ts (20 tests) 29ms
 ✓ tests/unit/backupOverdue.test.ts (3 tests) 12ms
 ✓ tests/unit/profileFetch.test.ts (13 tests) 20ms
 ✓ tests/unit/cardFace.test.ts (4 tests) 16ms

 Test Files  15 passed (15)
      Tests  175 passed (175)
   Start at  16:30:44
   Duration  6.12s (import 34%, transform 34%, tests 25%, worker 6%, environment 1%)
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
✓ 522 modules transformed.
rendering chunks...
computing gzip size...
dist/index.html                                0.89 kB │ gzip:   0.46 kB
dist/assets/index-CjWqt5CR.css                66.55 kB │ gzip:  10.91 kB
dist/assets/MonthlyTrendChart-BI_51ize.js    410.94 kB │ gzip: 118.46 kB
dist/assets/xlsx-DYas4hFQ.js                 429.18 kB │ gzip: 142.94 kB
dist/assets/index-Bb0h_hjP.js              1,021.97 kB │ gzip: 259.01 kB

✓ built in 10.47s
```
