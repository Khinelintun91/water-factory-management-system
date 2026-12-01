# Independent Design Opinion — Pre-Pilot Fix Package (`0058`)

- **Date:** 2026-12-01
- **Repo / Base:** `Khinelintun91/water-factory-management-system` @ `origin/main` (`af6f5b1`, migrations `0001`–`0056`)
- **Branch:** `docs/pre-pilot-fix-pack-opinion-2026-12-01` (docs only — no code, no migration, no PR)
- **Background:** Owner locked Q1 = **Option B** (sole primary `owner` + two elder brothers as primary `co_owner`), per `docs/reports/owner-authority-audit-2026-11-29.md` and `docs/reports/owner-roles-opinion-2026-11-30.md`. This opinion stress-tests Muse's proposed pre-pilot fix package before a build spec is written.

---

## Executive Verdict

**Muse's proposed package is the right core scope — with 1 promotion (`OA-9` IN), 1 two-line addition (`admin_reset_pin` session revocation for non-self resets), and 5 hidden implementation traps caught from the repo that would otherwise break existing features or SQL tests.**

| Item | Verdict | Key Callout |
|---|---|---|
| `OA-1` (`NULL <> 'owner'`) | **IN (Required)** | Live-verified CRITICAL bypass; fix all 3 RPCs + defensive `finalize_closeout`. |
| `OA-9` (`audit_log` grants + trigger) | **IN (Promote here)** | Live-verified `TRUNCATE`/DML grants on `anon`+`authenticated`; ~15 lines SQL, zero UX impact; **must also fix `tests/post-grants.sql:7-8`**. |
| `OA-10` (`co_owner` UI + canonical booleans) | **IN (Required)** | Also fix **3 missed UI sites**: `App.tsx:191` (`NAV.filter`), `AgentsPage.tsx:176, 244` (link-profile owner gate), and `CloseoutPage.tsx` (`missing > 0` gate + `payDate` lock). |
| `OA-4` (Lock in Option B) | **IN (Required)** | **3 hidden traps caught:** `AgentsPage.tsx:244` writes `profiles.agent_id`; `10_api_gap_fixes.sql:215` inserts `'owner'` into `user_roles`; trigger/validation order vs `06_last_owner_guard.sql:13` & `14_admin_create_co_owner.sql:68`. |
| `OA-5` (`CloseoutPage` confirm + expense guard) | **IN (Required)** | UI confirm ONLY (do **not** change `finalize_closeout`'s 4-arg signature — `0031:56` & `0034:33` hardcode it!). Guard closeout expense against **both `UPDATE` and `DELETE`** via `expenses.source_settlement_id` FK + trigger. |
| `OA-3` subset (`auth.sessions` delete on PIN reset) | **ADD (2 lines)** | Already rewriting `admin_reset_pin` for `OA-4(d)`; deleting `auth.sessions` when `p_user_id <> v_caller` closes stolen-phone session survival with zero self-lockout risk. |
| `OA-2`, `OA-3` UX/8-digit, `OA-6`, `OA-7`, `OA-8`, `OA-11`–`OA-14` | **DEFER (Batch 2)** | Await owner's Q2–Q9 decisions or keep this pre-pilot PR small & reviewable (`OA-2` should be #1 in Batch 2). |

---

## Q1. Composition, Order, Missing Items & PR #44 (`0057`) Numbering

### 1.1 Is the composition right?
**Yes**, with **two crisp refinements**:
1. **Include `OA-9` in this package** (full rationale in Q2).
2. **Add one 2-line safety fix inside `admin_reset_pin` (already rewritten by `OA-4(d)`):**
   When `p_user_id is distinct from v_caller`, run `delete from auth.sessions where user_id = p_user_id;` (exact pattern from `sync_profile_active_to_auth`, `0052_pack2_receiver_deactivated.sql:797-798`). This requires zero owner policy decision, adds zero UI change, and ensures resetting a staff/co-owner's PIN actually boots any lost or stolen device. **Deliberately skip session deletion on self-reset (`p_user_id = v_caller`)** until Batch 2 adds double-entry + current-PIN confirmation (`OA-3`) — otherwise an owner who mistypes their own new PIN and gets immediately logged out would be locked out.

### 1.2 Anything else that MUST land before the brothers' `co_owner` accounts exist?
Nothing beyond the items above (`OA-1`, `OA-9`, `OA-10` with the 3 missed UI sites in Q4, `OA-4`, `OA-5`, and the 2-line `admin_reset_pin` session kill). Everything awaiting Q2–Q9 decisions (`write_offs`, payroll/self-payroll, `pay_month` undo, month-unlock procedure, future dates, backup) and `OA-2` (`created_at`/date immutability on 6 OM tables) should stay out of this PR to keep the diff tight and reviewable — with **`OA-2` queued as #1 in Batch 2** since it needs no owner policy decision.

### 1.3 Migration ordering with unmerged PR #44 (`0057_agent_monitor_silence.sql`)
- **Zero code/schema overlap:** PR #44 (`0057`) touches only `agent_bottle_monitor()` and `_monitor_*` helpers (`0056`), while this pack touches `profiles`, `user_roles`, `audit_log`, `expenses`, `admin_create_user`, `admin_reset_pin`, `hard_delete_agent`, `initialize_bottle_stock`, `resolve_bottle_count`, and `finalize_closeout`.
- **Ordering hazard to flag:** Per `AGENTS.md`, never merge `0058` onto `main` before `0057` merges (leaves a numbering gap and conflicts on `supabase/apply_all.sql`), and never branch `0058` from unmerged PR #44.
  - **Recommended path:** Merge PR #44 (`0057`) first → branch from updated `main` and ship this package cleanly as `0058_pre_pilot_hardening.sql` + `tests/sql/31_pre_pilot_hardening.sql`.
  - **Fallback:** If PR #44 stalls for any reason, do **not** let a feature PR block a live-verified CRITICAL fix (`OA-1`): ship this pack as `0057` (`30_*`) and renumber PR #44 to `0058` (`31_*`).

---

## Q2. `OA-9` (`audit_log` Table Grants + Immutability Trigger) — In This Package or Later?

**IN THIS PACKAGE (`0058`).** Four reasons:
1. **Live-verified active exposure:** Muse verified on live Supabase that both `anon` and `authenticated` hold `INSERT`, `UPDATE`, `DELETE`, and `TRUNCATE` privileges on `public.audit_log`. In PostgreSQL, **RLS does NOT govern `TRUNCATE`**. Relying on PostgREST not exposing `TRUNCATE` is not database-layer enforcement (`SPEC.md:12, 19`).
2. **Zero policy debate & zero user-visible impact:** `SPEC.md:19` already requires `audit_log` to be strictly insert-only forever for every role including Owner.
3. **Tiny, isolated change:** ~15 lines of SQL; `audit_row_change()` (`0010`) and `audit_pin_reset()` (`0035`) are `SECURITY DEFINER`, so revoking `INSERT` from `public, anon, authenticated` breaks zero audit writes.
4. **Best done before real pilot data starts flowing:** Closing `audit_log` table privileges before real operations begin prevents any gap in the foundational audit guarantee.

### Two concrete implementation traps for `OA-9`:
1. **PostgreSQL trigger syntax for `TRUNCATE`:** Postgres **forbids** `FOR EACH ROW` triggers on `TRUNCATE` (`ERROR: TRUNCATE FOR EACH ROW triggers are not supported`). Use a single **`BEFORE UPDATE OR DELETE OR TRUNCATE ON public.audit_log FOR EACH STATEMENT`** trigger raising `audit_log_immutable` (`errcode = 'P0001'`), which blocks `UPDATE`, `DELETE`, and `TRUNCATE` even for privileged sessions.
2. **`tests/post-grants.sql:7-8` will silently undo `0058`'s `REVOKE` on the test rig!**
   Look at `tests/post-grants.sql:7-8`:
   ```sql
   grant select, insert, update, delete on all tables in schema public
     to anon, authenticated, service_role;
   ```
   `tests/post-grants.sql` executes **AFTER** `apply_all.sql`! If left unchanged, it will re-grant `INSERT, UPDATE, DELETE` on `public.audit_log` to `anon, authenticated` right after `0058` revokes them, making `has_table_privilege` tests fail on the rig even though they pass on live Supabase. Fix `tests/post-grants.sql` (e.g., move table default privileges into `tests/scaffold.sql` via `ALTER DEFAULT PRIVILEGES` before migrations — matching real Supabase — or explicitly revoke `INSERT, UPDATE, DELETE, TRUNCATE ON public.audit_log` / exclude `audit_log` in `tests/post-grants.sql` so the rig faithfully tests `0058`).

---

## Q3. `OA-4` Design Traps

### Q3(a) Will the `profiles` `BEFORE UPDATE` guard trigger break any writer?
I audited **every** `profiles` writer across `supabase/migrations/0001`–`0056` and all of `src/`:

| Writer | Location | Columns Written | Impact of Guard Trigger |
|---|---|---|---|
| `admin_create_user` | `0030_co_owner_create_user.sql:92` | `INSERT` only (`SECURITY DEFINER`) | **Unaffected** (`BEFORE UPDATE` does not fire on `INSERT`). |
| `admin_reset_pin` | `0030_co_owner_create_user.sql:133` | Writes `auth.users` & `pin_attempts` only | **Unaffected**. |
| `sync_profile_active_to_auth` | `0052_pack2_receiver_deactivated.sql:782` | Trigger *on* `profiles`, writes `auth.users` & `auth.sessions` | **Unaffected**. |
| `0007_hard_delete_fix.sql:29` | Obsolete (`0032` replaced `hard_delete_agent`) | No longer exists | **Unaffected**. |
| `UsersPage` toggle active | `src/pages/UsersPage.tsx:149` | `update({ active: !p.active })` | **Unaffected** (`username`/`role`/`agent_id` unchanged). |
| `UsersPage` display name | `src/pages/UsersPage.tsx:571` | `update({ display_name: ... })` | **Unaffected**. |
| **`AgentsPage` link existing agent login** | **`src/pages/AgentsPage.tsx:244-246`** | **`update({ agent_id: newId }).eq('id', linkUserId)`** | **WILL BREAK if `agent_id` is blanket-locked!** |

**How to handle `AgentsPage.tsx:244-246` cleanly:**
- `AgentsPage.tsx:175-184` fetches `profiles` where `role = 'agent' AND agent_id IS NULL` and lets the create-agent form link one to the new agent.
- **Guard rule for `profiles` (`BEFORE UPDATE`, `SECURITY INVOKER`, checking `current_user in ('authenticated', 'anon')`):**
  1. `new.username is distinct from old.username` → **always raise** `profile_username_immutable`.
  2. `new.role is distinct from old.role` → **always raise** `profile_role_immutable`.
  3. `new.agent_id is distinct from old.agent_id` → **reject** UNLESS it is the exact one-time link transition: `old.role = 'agent' AND old.agent_id IS NULL AND new.agent_id IS NOT NULL` (and verify the target agent is not closed/archived). Any attempt to reassign an already-linked `agent_id`, clear `agent_id` to `NULL`, or attach an `agent_id` to a non-agent (`owner`/`co_owner`/`manager`/`staff`) is rejected!
  4. *(And gate `loadLinkable` + the link picker in `AgentsPage.tsx:176` on `isPrimaryOwner`, since `profiles_update` RLS at `0002:37` is `app_role() = 'owner'` only — see Q4!)*

**Two additional DB ordering traps on `OA-4(a)/(b)`:**
1. **Trigger firing order vs `tests/sql/06_last_owner_guard.sql:13-15`:**
   `06_last_owner_guard.sql:13-15` asserts that `update profiles set role = 'manager'` on the sole owner raises `'last_owner'`. Postgres runs `BEFORE UPDATE` triggers **alphabetically by name**. Existing trigger is `profiles_last_owner` (`0026:318`). Name the new trigger **`zzz_profiles_immutable_columns`** so `profiles_last_owner` fires first and `06_last_owner_guard.sql` stays green untouched.
2. **Validation order vs `tests/sql/14_admin_create_co_owner.sql:68-69`:**
   `14_admin_create_co_owner.sql:68-69` asserts `admin_create_user('t_own5', '12345', 'owner', null, null)` raises `'pin_must_be_6_to_12_digits'` (while the fixture owner already exists!). Place the single-owner check in `admin_create_user` **after** the PIN-length check (`0030:52-55`) — AND add a partial unique index `create unique index profiles_one_active_owner on public.profiles (role) where role = 'owner' and active;` as atomic race-free DB enforcement!

### Q3(b) Single-owner lock vs future ownership transfer
**Do NOT build an in-app `transfer_ownership` RPC.**
1. **Security argument:** Adding a client-callable `transfer_ownership` RPC **re-opens the unlocked-phone takeover vector (`OA-3`)** — anyone holding the owner's unlocked phone for 15 seconds could transfer sole ownership to their own account and permanently lock the owner out.
2. **Operational reality:** Transferring sole ownership of a family water factory is a once-in-a-decade event, not an everyday app workflow.
3. **Clean break-glass design (plus one important Postgres subtlety):** Because `guard_profile_columns()` checks `current_user in ('authenticated', 'anon')` (mirroring `payments_before_write` at `0051:281` and `guard_notification_update` at `0052:703`), client API sessions remain 100% locked to single-owner while the family's own Supabase SQL Editor (`postgres`, `SPEC.md:6`) stays the deliberate break-glass transfer path. **Subtlety to document in `docs/RESTORE-RUNBOOK.md`:** `guard_last_owner` (`0037:147`) enforces `>= 1` active owner row-by-row in a `BEFORE UPDATE` trigger, while `profiles_one_active_owner` enforces `<= 1` active owner via a non-deferrable partial unique index — so even a single `UPDATE` swapping two rows can hit one constraint before the other row updates! The clean SQL Editor runbook transfer is a single atomic transaction (`BEGIN; DROP INDEX public.profiles_one_active_owner; UPDATE public.profiles SET role = 'owner' WHERE id = <new>; UPDATE public.profiles SET role = 'co_owner' WHERE id = <old>; CREATE UNIQUE INDEX profiles_one_active_owner ON public.profiles (role) WHERE role = 'owner' AND active; COMMIT;`), keeping `guard_last_owner` active throughout so zero-owner states remain impossible.

### Q3(c) Does blocking `'owner'` in `user_roles` break anything?
- **Production `src/`:** **Zero breakage** once `OA-10` updates `App.tsx` (`Guard` + `NAV.filter`) and `SettingsPage.tsx:79` to `isPrimaryOwner`. Every DB `owner`-only gate (`app_role() = 'owner'`, `0005:18`) already ignored `user_roles.role = 'owner'`.
- **Existing SQL test — YES, BREAKS `tests/sql/10_api_gap_fixes.sql:215-216`:**
  ```sql
  insert into user_roles (profile_id, role) values
    ('22222222-2222-4222-8222-222222222222', 'owner');
  ```
  `10_api_gap_fixes.sql` inserts `'owner'` into `user_roles` for `t_mgr` to verify that an extra `'owner'` grant cannot call `admin_reset_pin` (`10_api_gap_fixes.sql:260-263, 280`). Adding `CHECK (role <> 'owner')` on `user_roles` will make line 215 error immediately!
  - **Resolution:** Update `10_api_gap_fixes.sql:215-216` to assert that inserting `'owner'` into `user_roles` is now rejected by the check constraint (stronger protection than before), while keeping lines 259–296 proving `t_mgr` and `t_coowner` still fail `admin_reset_pin` with `owner_only`.
  - **Live DB pre-check:** Muse should verify `select count(*) from public.user_roles where role = 'owner'` is `0` on live before applying the constraint.

---

## Q4. `OA-10` — Is Two Canonical Booleans Complete? Missed Role Expressions in `src/`

Adding `isPrimaryOwner` (`profile?.role === 'owner'`) and `isOM` (`roles.includes('owner') || roles.includes('manager')`) — plus optionally `isStaffPlus` (`isOM || roles.includes('staff')`) — to `AuthContext` is the right architecture. **Full `src/` audit found 3 functional bugs missed by the initial 5-file list**, plus 11 hand-rolled sites that should migrate to the canonical booleans so nothing drifts again:

### Functional mismatches missed in the initial list (FIX IN THIS PACK):
1. **`src/App.tsx:191-193` (`NAV.filter`):**
   ```tsx
   const nav = NAV.filter((n) => n.roles.some((r) => roles.includes(r)))
   ```
   `NAV` entries `/damage-items` (`App.tsx:69`) and `/users` (`App.tsx:70`) use `roles: ['owner']`. Fixing `Guard` (`App.tsx:86-94`) without also fixing `NAV.filter` leaves those links gated on `roles.includes('owner')` instead of `isPrimaryOwner`. Add an explicit `primaryOwnerOnly?: boolean` flag (or route helper) shared by both `NAV.filter` and `Guard`.
2. **`src/pages/AgentsPage.tsx:176-184, 242-251` (`loadLinkable` & `profiles.update({ agent_id })`):**
   `loadLinkable` is gated on `canManage` (`isOM`), yet `profiles_update` RLS (`0002:37`) is **`app_role() = 'owner'` only**. Once `OA-10` unlocks `AgentsPage` for `co_owner`, a `co_owner` who picks an unlinked agent login during agent creation will hit an RLS failure. Gate `loadLinkable` and the account-link dropdown on **`isPrimaryOwner`**.
3. **`src/pages/CloseoutPage.tsx` (imports NO `useAuth()` at all!):**
   - `CloseoutPage.tsx:554`: When `preview.missing > 0` and the caller is `co_owner`/`manager`, the page lets them fill all 4 steps and tap Confirm before failing server-side (`0053:1201`). With `isPrimaryOwner`, disable finalize and display the clear Burmese notice (`ပျောက်ဗူးရှိသော စာရင်းပိတ်ခြင်းကို ပိုင်ရှင်သာ လုပ်ဆောင်နိုင်ပါသည်`) right in Step 1 / Step 4.
   - `CloseoutPage.tsx:422`: The Step 2 payment date input has no `disabled={!isPrimaryOwner}` (non-owners are rejected by `guard_insert_today` if they pick a non-today date; compare `AgentDetailPage.tsx:554` which properly disables `depDate` for `!isOwner`).

### Hand-rolled sites to consolidate onto `isPrimaryOwner` / `isOM` / `isStaffPlus`:
- `src/pages/AgentsPage.tsx:65` (`canManage` → `isOM`) — **bug fix**
- `src/pages/DisputesPage.tsx:48` (`canManage` → `isOM`; also align line 47 `isAgent` with `!isStaffPlus && roles.includes('agent')`) — **bug fix**
- `src/pages/ReportsPage.tsx:274, 1250` (`isPrimaryOwner` for unlock; `isOM` for `<MonthLockSection />`) — **bug fix**
- `src/pages/SettingsPage.tsx:79` (`isOwner` → `isPrimaryOwner`) — **bug fix**
- `src/pages/HomePage.tsx:206, 318-328, 1056-1059, 1083` (`isPrimaryOwner`, `isOM`, `isStaffPlus`)
- `src/pages/EntriesPage.tsx:116, 122, 166`, `src/pages/PaymentsPage.tsx:101, 107, 156`, `src/pages/ExpensesPage.tsx:80, 86`
- `src/pages/InventoryPage.tsx:64`, `src/pages/AgentDetailPage.tsx:93`, `src/pages/UsersPage.tsx:425`

---

## Q5. `OA-5` — UI-Only vs RPC-Level Confirmation & Closeout-Expense Guard Design

### Q5(a) Should `finalize_closeout` add an RPC-level confirmation flag?
**NO — keep confirmation in the UI only, and preserve `finalize_closeout`'s exact 4-argument signature.**
1. **Critical signature trap:** Both `guard_agent_close_columns` (`0031_agent_close_columns.sql:56`) and `guard_settlement_insert` (`0034_settlement_insert_via_closeout.sql:33`) look up the function owner by **exact signature**:
   ```sql
   where p.oid = 'public.finalize_closeout(uuid,integer,integer,text)'::regprocedure;
   ```
   Adding a 5th parameter (even with a `DEFAULT`) changes the `regprocedure` signature and would **break both triggers** unless you also rewrite `0031` and `0034` and every existing test (`09_closeout_golden.sql`, `15_agent_close_columns.sql`, `26_bottle_stock.sql`).
2. **Zero security value:** A `p_confirmed boolean` parameter does not stop a direct API caller (they just pass `true`). Every real business invariant (`already_closed`, `receivable_open`, `bad_returned`, `bad_price`, `closeout_missing_owner_only`) is already enforced in Postgres. The real threat is an accidental thumb tap on a phone — solved cleanly by a two-step inline confirmation card on `CloseoutPage` (matching `PayrollPage.tsx:681-708` and `AgentDetailPage.tsx:761-774`).

### Q5(b) How to guard the closeout-generated `'ဗူးအပေါင် ဈေးကွာ'` expense row?
**Use a proper FK column + `BEFORE INSERT OR UPDATE OR DELETE` trigger (blocking BOTH `UPDATE` and `DELETE`!) — NOT a string check and NOT an RLS-only filter.**
1. **Why NOT string matching:** Checking `notes = 'Agent close-out price difference'` or category name `'ဗူးအပေါင် ဈေးကွာ'` is fragile (anyone could edit the category name per `OA-14`, or craft matching notes).
2. **Why NOT RLS-only:** Adding `and source_settlement_id is null` to `expenses_update`/`expenses_delete` policies causes PostgREST to silently return `0 rows affected` instead of an explicit error.
3. **Clean idiomatic design (mirrors `agent_payments.source_entry_id` from `0047`/`0051` and `fleet_events.source_damage_charge_id` from `0053`):**
   - Add `source_settlement_id uuid unique references public.agent_settlements (id) on delete restrict` to `public.expenses`.
   - Update `finalize_closeout` (`0053:1239`) to pass `v_row.id` into `expenses.source_settlement_id` when `v_diff > 0`.
   - Attach a `SECURITY INVOKER` `BEFORE INSERT OR UPDATE OR DELETE` trigger on `public.expenses` (named alphabetically before `zzz_expenses_change_reason` so the specific error fires first!):
     - On `INSERT`: reject if `new.source_settlement_id is not null and current_user in ('authenticated', 'anon')` (`settlement_expense_rpc_only`).
     - On `UPDATE` or `DELETE`: reject if `old.source_settlement_id is not null and current_user in ('authenticated', 'anon')` (`settlement_expense_immutable`). *(Crucial: blocking **`UPDATE` as well as `DELETE`** prevents an OM from same-day editing a 500,000 MMK closeout expense down to 1 MMK via `ExpensesPage.tsx:257-266`!)*
   - In `src/pages/ExpensesPage.tsx:314`, hide the Edit/Delete buttons when `r.source_settlement_id` is non-null (and show a small read-only badge, e.g. `စာရင်းပိတ် အလိုအလျောက်` — remembering `src/lib/i18nDict.ts`!).

---

## Q6. Test Design (SQL + Unit)

- **Existing suites preserved:** `29_agent_monitor.sql` (on `main`) and `30_agent_monitor_silence.sql` (from PR #44) stay completely untouched. Add **`tests/sql/31_pre_pilot_hardening.sql`**.
- **One existing SQL test requires an intentional update:** `tests/sql/10_api_gap_fixes.sql:215-216` (see Q3(c)) — update that insert to assert `user_roles` rejects `'owner'`. `06_last_owner_guard.sql` and `14_admin_create_co_owner.sql` stay green untouched when trigger/validation ordering in Q3(a) is followed.

### Required SQL Tests (`tests/sql/31_pre_pilot_hardening.sql`)
1. **`OA-1` NULL-role callers on all 4 RPCs:**
   - Deactivated `authenticated` caller (`profiles.active = false`) AND profile-less `authenticated` UUID are rejected (`42501` / `owner_only` / `forbidden`) on `hard_delete_agent`, `initialize_bottle_stock`, `resolve_bottle_count`, and `finalize_closeout(missing > 0)`.
   - Active `co_owner`, `manager`, `staff`, `agent` stay rejected; active `owner` succeeds.
2. **`OA-4(a)` Single-owner DB lock:**
   - `admin_create_user('t_own2', '123456', 'owner', null, null)` rejected (`single_owner_only`) while fixture owner is active.
   - `profiles_one_active_owner` rejects a privileged direct `INSERT` of a 2nd active `owner`.
3. **`OA-4(b)` `profiles` column guard:**
   - Active `owner` direct client `UPDATE` changing `username`, `role`, or an already-linked `agent_id` (or assigning `agent_id` to a `staff` row) is rejected.
   - Active `owner` updating `display_name` and `active` on a non-owner still succeeds.
   - One-time `agent_id` `NULL -> valid_agent_id` link on `role = 'agent'` (if retained for `AgentsPage.tsx:244`) succeeds once, and a second change to another agent or `NULL` is rejected.
4. **`OA-4(c)` `user_roles` `'owner'` rejection:**
   - Active `owner` running `INSERT INTO user_roles (profile_id, role) VALUES (<co_owner_or_mgr>, 'owner')` fails check constraint; granting `'co_owner'` / `'manager'` / `'staff'` still works.
5. **`OA-4(d)` + `OA-3` subset (`admin_reset_pin`):**
   - `staff` primary with extra `user_roles.role = 'co_owner'` (and separately `'manager'`) rejects 4- and 5-digit PIN (`pin_must_be_6_to_12_digits`) and accepts 6-digit PIN.
   - Plain `staff` (no OM extra role) still accepts 4-digit PIN.
   - Resetting another user's PIN deletes their `auth.sessions` rows; self-reset (`p_user_id = auth.uid()`) preserves the caller's `auth.sessions` row.
6. **`OA-5` Closeout price-diff expense immutability:**
   - `finalize_closeout` with `v_diff > 0` writes `expenses.source_settlement_id = v_row.id`.
   - Same-day `UPDATE` (amount, title, or `change_reason`) AND same-day `DELETE` on that row raise `settlement_expense_immutable` for both `owner` and `co_owner`.
   - Direct client `INSERT` into `expenses` with a non-null `source_settlement_id` raises `settlement_expense_rpc_only`.
   - Ordinary same-day manual expenses still update and delete normally.
7. **`OA-9` `audit_log` grants & immutability:**
   - Assert via `has_table_privilege` that neither `anon` nor `authenticated` holds `INSERT`, `UPDATE`, `DELETE`, or `TRUNCATE` on `public.audit_log`, while `authenticated` retains `SELECT`.
   - Assert `UPDATE`, `DELETE`, and `TRUNCATE` on `public.audit_log` raise `audit_log_immutable` (tested both as `authenticated` and as privileged session role!).
   - Control: inserting a normal business row still writes an `audit_log` entry via `audit_row_change()`.

### Required Unit Tests (`tests/unit/`)
1. **`tests/unit/authRoles.test.ts` (new pure helper `src/lib/roles.ts`):**
   - Test `deriveAuthRoles(profile, extraRoles)` across all 5 primary roles + `co_owner` → `isOM = true, isPrimaryOwner = false` + `staff` with extra `co_owner` → `isOM = true, isPrimaryOwner = false` + hypothetical `manager` with extra `owner` → `isPrimaryOwner = false` + null/inactive profile → all `false`.
   - Test `canAccessNavItem` / route-guard helper so `/users` and `/damage-items` require `isPrimaryOwner`, while `/agents` manage, `/disputes` reply, and `/reports` month-lock require `isOM`.
2. **`tests/unit/closeoutGuard.test.ts` (or added to existing closeout helper tests):**
   - Test that `missing > 0` disables finalize for `!isPrimaryOwner` (`co_owner`/`manager`) while enabling it for `isPrimaryOwner`, and that confirmation state resets if `returned` or `price` changes after opening the confirm panel!

---

## Q7. What Is Wrong or Incomplete in the Framing (With Code Evidence)

1. **`tests/post-grants.sql:7-8` contradicts `OA-9` testing on the rig:** The framing treats `OA-9` as a single migration file (`REVOKE` + trigger). Because `tests/post-grants.sql:7-8` runs **after** `apply_all.sql` and blindly grants `select, insert, update, delete on all tables in schema public to anon, authenticated, service_role`, `OA-9` **must** also adjust `tests/post-grants.sql` / `tests/scaffold.sql` so the SQL test rig actually verifies the `REVOKE`.
2. **Three existing SQL tests collide with naive `OA-4` implementation:**
   - `tests/sql/10_api_gap_fixes.sql:215-216` inserts `'owner'` into `user_roles` (must be updated when `OA-4(c)` lands).
   - `tests/sql/06_last_owner_guard.sql:13-15` expects `'last_owner'` on `update profiles set role = 'manager'` (trigger must be named after `profiles_last_owner`).
   - `tests/sql/14_admin_create_co_owner.sql:68-69` expects `'pin_must_be_6_to_12_digits'` on `admin_create_user('t_own5', '12345', 'owner', ...)` (single-owner check must run after PIN check).
3. **`AgentsPage.tsx:244-246` writes `profiles.agent_id` directly:** Not mentioned in the `OA-4(b)` framing; blocking all client `agent_id` updates breaks linking an existing unlinked agent login, and `AgentsPage.tsx:176` also wrongly exposes that picker to non-owner `canManage`.
4. **`OA-5` framing only mentioned closeout-expense `DELETE` — `UPDATE` is equally dangerous:** An OM can same-day `UPDATE` the closeout `'ဗူးအပေါင် ဈေးကွာ'` expense's `amount` via `ExpensesPage.tsx:257-266`, silently corrupting the settlement expense without deleting it. Guard **both `UPDATE` and `DELETE`** via `expenses.source_settlement_id`.
5. **Minor factual note on Q6 test numbering:** On `main` (`af6f5b1`), only `tests/sql/29_agent_monitor.sql` exists; `30_agent_monitor_silence.sql` lives on unmerged PR #44. This aligns with merging PR #44 first so the pre-pilot pack lands cleanly as `0058` + `31_pre_pilot_hardening.sql`.
