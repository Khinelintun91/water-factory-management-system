# Owner Authority & Permission Design — Full-System Audit

- **Date:** 2026-11-29
- **Repo / Base:** `Khinelintun91/water-factory-management-system` @ `origin/main` (`af6f5b1`, PR #43 merged, migrations `0001`–`0056`)
- **Branch:** `docs/owner-authority-audit-2026-11-29` (docs only — zero code or migration changes)
- **Contract:** `SPEC.md` + `AGENTS.md` (SPEC wins on every conflict); `docs/HANDOVER.md` used for context only.
- **Scope audited:** Every migration `0001`–`0056` + `supabase/apply_all.sql` (verified 100% parity across all 56 migration blocks; 32 `public` tables, all 32 RLS-enabled; 109 active RLS policies; all triggers; all 42 `SECURITY DEFINER` non-trigger RPCs and all trigger functions) + full `src/` UI/routing/auth/export code.
- **Live DB access:** None. Every finding below is verified from repo code; items requiring live Supabase DB / Auth / UI verification are explicitly listed in **Section E** for Muse.

---

## Executive Summary

The system's core integrity spine is genuinely strong: **all 32 `public` tables have RLS enabled**, **every business and config table (25/25) writes full `old_data`/`new_data` before/after images to `audit_log`**, `co_owner` cannot escalate to `owner`, `guard_same_day_edit` and `guard_month_lock` bind the Owner as well as Staff/Manager, `agents` can never be hard-deleted (`0032`), and `auth.users.encrypted_password` is trigger-locked to `admin_reset_pin` (`0035`).

However, this full-system review uncovered **14 concrete findings** (**1 Critical, 6 High, 6 Medium, 1 Low**) where either an authorization gate fails open, a server-side invariant can be bypassed, a single accidental tap on a phone causes irreversible damage, or the Owner vs Manager/Co-owner boundary is inverted:

| Severity | IDs | Headline |
|---|---|---|
| **Critical (1)** | `OA-1` | SQL `NULL <> 'owner'` tri-valued logic bypasses the Owner-only gate in **3 `SECURITY DEFINER` RPCs** (`hard_delete_agent`, `initialize_bottle_stock`, `resolve_bottle_count`) for any deactivated user holding an unexpired JWT (or profile-less authenticated user). |
| **High (6)** | `OA-2` – `OA-7` | Mutable `created_at`/business-date on `UPDATE` across 6 money tables (`OA-2`); compromised Owner PIN / unlocked-phone blast radius + `admin_reset_pin` does not revoke `auth.sessions` + client-only lockout (`OA-3`); unrestricted `profiles_update` / `user_roles_insert` allowing silent extra owners & 4-digit PIN floor bypass (`OA-4`); **zero confirmation prompt** on irreversible `finalize_closeout` (`OA-5`); Owner vs OM boundary inversions (`write_offs`, self-payroll, agent prices vs 500 MMK damage charges, `OA-6`); unbounded future/past dates in `0018` Owner backdate + silent month-unlock loop (`OA-7`). |
| **Medium (6)** | `OA-8` – `OA-13` | Backup export is UI-only Owner-gated, omits `inventory_movements`, exports empty `pin_attempts`, and uses non-unique `created_at` pagination on `bottle_counts`/`fleet_events` (`OA-8`); `audit_log` lacks explicit table-level `REVOKE INSERT, UPDATE, DELETE, TRUNCATE` & immutability trigger (`OA-9`); UI vs DB role-gate mismatches across 5 pages (`OA-10`); missing confirmations on one-time/high-impact phone actions (`OA-11`); unvalidated `app_settings` keys/values & `damage_items` unlocked during locked months (`OA-12`); `pay_month` irreversible same-day + accepts future months / non-employees & `month_locks` accepts non-1st/future dates (`OA-13`). |
| **Low (1)** | `OA-14` | Minor DB/trigger hygiene gaps (`agents.active` re-enableable on closed/archived agents; system category `'ဗူးအပေါင် ဈေးကွာ'` mutable by OM; `guard_agent_close_columns` execute grant; `admin_create_user` allows closed/archived agent; orphan `bottle_counts` row on same-day `opening` delete). |

---

## Section A — Owner Capability Matrix

### A.1 Full Capability Matrix (Owner vs Co-owner / Manager)

> **Role distinction in Postgres:**
> - **Primary Owner (`app_role() = 'owner'`):** active `profiles.role = 'owner'` ONLY (`0005_access_hardening.sql:16-19`). `co_owner` and extra `user_roles.role = 'owner'` do **NOT** satisfy `app_role() = 'owner'`.
> - **Owner / Manager (`is_owner_manager()`):** active user with primary OR extra role in `('owner', 'manager', 'co_owner')` (`0006_phase_a_parity.sql:36-56`).

| # | Capability | Exact Scope | Who Can Do It in DB | Enforced Where | Audit-Logged w/ Before-Image? | Reversible? | SPEC Ref |
|---|---|---|---|---|---|---|---|
| 1 | Create login account (`admin_create_user`) incl. creating a **2nd `owner`** | System-wide (all 5 roles) | Primary Owner (`0030:39-44`) | **Both** (`App.tsx:403`, `0030:39`) *(UI Guard uses `roles.includes('owner')`, see `OA-10`)* | **Yes** (`profiles_audit`, `0005:76`, `new_data` only since INSERT; PIN never logged) | **No delete**; can deactivate (`active=false`), which bans in `auth.users` (`0052:792-798`). UI refuses to deactivate any `owner` (`OA-4`) | SPEC #11 (Roles), #23 (PIN) |
| 2 | Reset any user's PIN, **incl. Owner's own PIN** (`admin_reset_pin`) | Anyone's + own | Primary Owner (`0030:115-120`, `0035:43-68`) | **Both** (`UsersPage.tsx:641`, `0030:115`, `0035:66`) | **Yes (event only)** — `audit_pin_reset` (`0035:72-104`) logs `{event:'pin_reset', username}` + `actor`, never PIN/hash | **Overwritable** by another reset; **no recovery** if Owner forgets own PIN; does **NOT** revoke active `auth.sessions` (`OA-3`) | SPEC #9 (2026-11-16) |
| 3 | Edit any `profiles` column (`active`, `display_name`, `role`, `username`, `agent_id`) | Anyone's + own | Primary Owner (`0002:37-38`), bounded by `guard_last_owner` (`0037:147-170`) | **DB** (`0002:37`); UI exposes only `active` & `display_name` (`UsersPage.tsx:149, 571`) | **Yes** (`profiles_audit`, `0005:76`, full before/after) | **Yes** (except if last owner were bypassed — blocked by trigger; `username` API edit desyncs `auth.users.email`, `OA-4`) | SPEC #11 |
| 4 | Grant / revoke extra roles in `user_roles` (incl. `'owner'`, `'co_owner'`, `'manager'`) | Anyone's + own | Primary Owner (`0006:29-32`) | **Both** (`UsersPage.tsx:110-126`, `0006:29-32`) — **no UI confirm** (`OA-11`) | **Yes** (`user_roles_audit`, `0006:493`) | **Yes** (delete from `user_roles`) | SPEC #11 |
| 5 | View login history (`login_logs`) | System-wide | Primary Owner (`0002:184-185`) | **Both** (`UsersPage.tsx:425`, `0002:184`) | Read-only (no write/delete policies for any role) | N/A (read-only) | SPEC silent |
| 6 | Edit `app_settings` (`factory_name`, phone, address, default price/deposit, `debt_alert_days`, `refresh_seconds`, `last_backup_at`, or any arbitrary key) | System-wide | Primary Owner (`0002:194-197`) | **Both** (`SettingsPage.tsx:79` uses `roles.includes('owner')`, DB uses `app_role()='owner'`, `OA-10`); **value bounds UI-only** (`OA-12`) | **Yes** (`settings_audit`, `0005:78`, full before/after) | **Yes** (re-update; no DELETE policy) | SPEC #60, #47 |
| 7 | Download full JSON backup + monthly Excel/CSV + stamp `last_backup_at` | System-wide (30 tables in `backup.ts`) | **`last_backup_at` + `login_logs`: Primary Owner; 27 business tables: OM (`is_owner_manager()`)** | **UI-only** for export button (`HomePage.tsx:1083`), **DB** only for `last_backup_at` & `login_logs` (`OA-8`) | Indirectly (`settings_audit` on `last_backup_at`); raw API dump = **unlogged** | N/A (read + timestamp) | SPEC Backups |
| 8 | Lock a month (`INSERT INTO month_locks`) | System-wide (any month, incl. current/future!) | **OM** (`0002:161-162`) | **Both** (`HomePage.tsx:142`, `ReportsPage.tsx:1250` misses `co_owner`, `OA-10`) — **no UI confirm** (`OA-11`) | **Yes** (`locks_audit`, `0003:73`) | **Owner-only unlock** (`DELETE FROM month_locks`) | SPEC #6, TBD |
| 9 | Unlock a locked month (`DELETE FROM month_locks`) | System-wide (any locked month) | Primary Owner (`0002:163-164`) | **Both** (`HomePage.tsx:206`, `ReportsPage.tsx:274`, `0002:163`) | **Yes** (`locks_audit`, `0003:73`, full before-image) — **no reason, no OM notice** (`OA-7`) | **Yes** (re-lock); rows inserted while unlocked stay permanently | SPEC #6, TBD |
| 10 | Manage `damage_items` price list (`name`, `unit_price`, `destroys_bottle`, `active`) | System-wide | Primary Owner (`0042:169-172`) | **Both** (`App.tsx:395` uses `roles.includes('owner')`, DB `app_role()='owner'`, `OA-10`) | **Yes** (`damage_items_audit`, `0042:151`) | **Yes** (edit/reactivate; no DELETE policy; past charges keep snapshots) | SPEC silent (2026-11-16 decision) |
| 11 | Record / same-day delete `agent_damage_charges` (auto-linked to `fleet_events` when `destroys_bottle`) | Any non-closed/non-archived agent | Primary Owner (`0042:177-180`) | **Both** (`AgentDetailPage.tsx:657, 685`, `0042:177-180`) | **Yes** (`damage_charges_audit` + `fleet_events_audit`) | **Same-day DELETE only** (`0042:156`), blocked if month locked or agent closed; after midnight Yangon **irreversible** | SPEC #4, #6 + 0042/0053 |
| 12 | Initialize bottle stock (`initialize_bottle_stock`) | System-wide (one-time `opening` + initial `bottle_counts`) | Intended Primary Owner (`0053:709`) — **NULL bypass bug (`OA-1`)** | **Both** (`InventoryPage.tsx:385`, `0053:709`) — **no UI confirm** (`OA-11`) | **Yes** (`fleet_events_audit` + `bottle_counts_audit`) | **One-time**: deletable same-day ONLY while zero other `fleet_events` exist (`0053:270-274`), leaving orphan `bottle_counts` row (`OA-14`); **permanently irreversible** once any 2nd event exists | SPEC silent (0053) |
| 13 | Record factory `fleet_events` (`purchase`, `factory_loss`, `agent_loss_waived`) & same-day delete | System-wide / any active agent (`agent_loss_waived` API-only) | Primary Owner (`0053:147-156`) | **Both** (`InventoryPage.tsx:645, 729`, `0053:147-156`) | **Yes** (`fleet_events_audit`, `0053:347`) | **Same-day DELETE only** (`0053:332`), blocked for `agent_damage_loss` & `closeout_missing`; after midnight **irreversible** | SPEC #4, #6 + 0053 |
| 14 | Record blind physical count (`record_bottle_count` / `bottle_counts` INSERT) | System-wide | **OM** (`0053:84-86, 762`) | **Both** (`InventoryPage.tsx:232`, `0053:762`) | **Yes** (`bottle_counts_audit`, `0053:409`) | **Append-only** (no UPDATE/DELETE policies; new count auto-supersedes older open count) | SPEC silent (0053) |
| 15 | Resolve bottle count discrepancy (`resolve_bottle_count`: `recount` / `writeoff` / `surplus`) | Any open/superseded count | Intended Primary Owner (`0053:801`) — **NULL bypass bug (`OA-1`)** | **Both** (`InventoryPage.tsx:600`, `0053:801`) — **no UI confirm** (`OA-11`) | **Yes** (`bottle_counts_audit` + `fleet_events_audit`) | `writeoff`/`surplus`: **same-day undo** by deleting linked `fleet_events` row (`0053:295-312`); `recount` & post-midnight: **irreversible** | SPEC #4, #6 + 0053 |
| 16 | Finalize agent close-out (`finalize_closeout`) | Any unclosed agent with `outstanding <= 0` | **OM** if `missing = 0`; **Primary Owner** if `missing > 0` (`0053:1171, 1201`) | **DB** (`0053:1171, 1201`); UI has **no Owner gate preview & NO confirmation prompt** (`OA-5`) | **Yes** (`agent_settlements`, `agents`, `fleet_events`, `expenses` all audited) | **PERMANENTLY IRREVERSIBLE** (`guard_agent_close_columns`, no settlement delete, `closeout_missing` undeletable) | SPEC #6 + 0031/0034/0053 |
| 17 | Archive closed agent (`hard_delete_agent`) | Any settled (`agent_settlements`) agent | Intended Primary Owner (`0032:39`) — **NULL bypass bug (`OA-1`)** | **Both** (`AgentDetailPage.tsx:760`, `0032:39`) | **Yes** (`agents_audit`, full before/after; row & history kept intact) | **PERMANENTLY IRREVERSIBLE** (`guard_agent_archive_columns`, `0032:62-84`; no unarchive RPC) | SPEC Backups ("never deleted") |
| 18 | Backdate new business records on INSERT (`0018` exception) | All 8 insert-date-guarded tables + `agent_damage_charges` + `fleet_events` | Primary Owner (`0037:136-138`) | **DB** (`0037:136`); UI `max={today}` missing on 4 pages & **DB allows future dates** (`OA-7`) | **Yes** (all tables audited) | Same-day DELETE/UPDATE on creation day only (where UPDATE/DELETE exists); after midnight **irreversible** | SPEC #4, #6 + 0018 |
| 19 | Insert / same-day edit & delete `daily_entries`, `agent_payments`, `expenses` (incl. **other users' rows**) | System-wide (own + anyone's) | **OM** (`0045:55-68`, `0052:826-832`, `0054:752`) | **Both** (`EntriesPage`, `PaymentsPage`, `ExpensesPage`, `0045`, `0051`, `0054`, `0055`) | **Yes** (all audited + `change_reason` enforced in DB by `0055` + `om_recipients` & agent receipt alerts by `0054`) | **Same-day only** (`guard_same_day_edit`), **except** `expenses.created_at` is mutable on UPDATE (`OA-2`) | SPEC #3, #4, #6 + 0045/0055 |
| 20 | Bypass agent `credit_limit` on deliveries & payment edits/deletes | System-wide | **OM** (`0053:1125`, `0051:289, 330`) | **DB** (`entries_before_write`, `payments_before_write/delete`) | **Yes** (`entries_audit`/`payments_audit`) | Same-day edit/delete | SPEC silent |
| 21 | Create / edit `agents` (`name`, `code`, `default_unit_price`, `deposit_per_bottle`, `credit_limit`, `active`) & `agent_contacts` (phones) | System-wide | **OM** (`0002:49-52, 63-67`); money settings blocked if current month locked (`0039:671-693`) | **DB** (`0002:49-52`); **UI `AgentsPage.tsx:65` excludes `co_owner`** (`OA-10`) | **Yes** (`agents_audit`, `contacts_audit`) | **Yes** (in-place edit; `agents_never_delete` blocks delete, `0032:100`) | SPEC #2, #6, #7 |
| 22 | Insert / same-day edit & delete `agent_deposits` & `write_offs` (debt forgiveness) | System-wide (unlimited amount!) | **OM** (`0006:191-195, 200-204`) | **Both** (`AgentDetailPage`, `CloseoutPage`, `0006`, `0027`) | **Yes** (`deposits_audit`, `writeoffs_audit`) — **no Owner alert on `write_offs`** (`OA-6`) | **Same-day only** (`0027:127-130`), **except** `created_at`/date mutable on UPDATE (`OA-2`) | SPEC #4, #6, #7 |
| 23 | Manage payroll (`salary_settings`, `bonuses`, `advances`, `pay_month`) & `cash_handovers` | System-wide (incl. Manager's own!) | **OM** (`0009:83-107, 191`) | **Both** (`PayrollPage`, `HandoverPage`, `0009`, `0027`); **employee filter UI-only** (`OA-13`) | **Yes** (`0009:166-177`, full before/after) | `salary_settings`: editable; `bonuses`/`advances`/`handovers`: same-day (`OA-2` mutable `created_at`); **`pay_month`: PERMANENTLY IRREVERSIBLE** (`OA-13`) | SPEC #4, #6, Phase 2 TBD |
| 24 | Reply/close `disputes` | All agents' disputes | **OM** (`0005:48-49`) | **DB** (`0005:48`); **UI `DisputesPage.tsx:48` excludes `co_owner`** (`OA-10`) | **Yes** (`disputes_audit`, `0003:71`) + agent notification (`0011:191`) | **Yes** (no same-day/month-lock on `disputes` — intentional for multi-day resolution) | SPEC #8, TBD |
| 25 | Manage `expense_categories` | System-wide | **OM** (`0002:119-122`) | **DB only** (no UI page; system name `'ဗူးအပေါင် ဈေးကွာ'` unprotected, `OA-14`) | **Yes** (`categories_audit`, `0003:67`) | **Yes** (rename; no DELETE policy) | SPEC silent |
| 26 | Read `audit_log`, `reports`, `collections`, `data_quality_scan`, `agent_bottle_monitor`, `push_tokens` | System-wide | **OM** (`0002:173`, `0020`, `0021`, `0052:745`, `0053`, `0056`) | **Both** | Read-only | N/A | SPEC #5 |
| 27 | Read / edit / delete `notifications`, `notify_prefs`, `push_tokens` of **other users** | **Cannot** (own rows only; OM can SELECT `push_tokens` only) | Own user only (`0052:674-775`) | **DB** (RLS + `guard_notification_update` locks non-`read_at` columns) | N/A (not business tables) | N/A | SPEC #8 |
| 28 | Edit / delete `audit_log` rows | **Nobody** (Owner included) | **Blocked by RLS** (no write policies) — **missing table-level `REVOKE TRUNCATE`/trigger (`OA-9`)** | **DB (RLS only)** | N/A | Immutable | SPEC #5 |
| 29 | Edit / delete business rows created on an earlier Yangon day | **Nobody** (Owner included) | **Blocked by `guard_same_day_edit`** (`0051:42-55`) *(subject to `OA-2` `created_at` mutation on 6 tables)* | **Both** | Blocked | Permanent after midnight Yangon | SPEC #4 |

---

### A.2 Mistake-Impact Analysis ("Owner does this by accident on a phone")

| Accidental Action on Phone | What Happens Immediately | Can It Be Undone? | Who Finds Out? |
|---|---|---|---|
| **1. Taps "စာရင်းပိတ် အတည်ပြုရန်" on `CloseoutPage`** (zero confirm!) | Agent is permanently closed (`closed_at` set), settlement written, `closeout_missing` fleet event written (if `missing > 0`), optional price-diff expense written. | **NO — permanently irreversible**, even 1 second later (`0031`, `0034`, `0053:282`). | Only whoever views `Agents`/`History`; **no notification sent** to agent or co-owner. |
| **2. Taps `+ အခန်းကဏ္ဍ ထည့်ရန်` dropdown on `UsersPage` while scrolling** (zero confirm!) | Immediately inserts row into `user_roles` — e.g. staff/agent instantly gains `co_owner` / `manager` / `owner` effective role with a 4-digit PIN. | **Yes** (tap `×` to revoke), **after** the user already had access. | Only `audit_log`; **no notification**. |
| **3. Submits wrong numbers on `initialize_bottle_stock`** (zero confirm!) | Writes permanent `opening` fleet event + initial `bottle_counts` row. | **Same-day ONLY while zero other `fleet_events` exist** (leaves orphan `bottle_counts` row); **irreversible forever** the moment any damage charge/purchase/loss is saved. | Only `audit_log`. |
| **4. Taps `resolve_bottle_count` writeoff/surplus** (zero confirm!) | Permanently adjusts factory fleet total and closes count discrepancy. | **Same-day ONLY** (delete linked `fleet_events` row on `InventoryPage`); **irreversible after midnight Yangon**. | Only `audit_log`; **no notification to OM**. |
| **5. Mis-types own PIN in `PinResetEditor` on `UsersPage`** (single input, no confirm, no current-PIN check!) | Immediately overwrites Owner's own `auth.users.encrypted_password` with the typo'd digits. | **Only while current browser session stays open** (can reset again). If Owner signs out or session expires before noticing → **locked out permanently** (no recovery path by SPEC #9; requires Supabase SQL Editor intervention). | `audit_log` (`auth.users` pin_reset); **no notification**. |
| **6. Locks the CURRENT active month on `HomePage`** (zero confirm!) | Immediately blocks ALL deliveries, payments, expenses, deposits, handovers, and closeouts factory-wide. | **Yes** (Owner clicks Unlock on `HomePage`/`ReportsPage`), after staff calls complaining the app is broken. | Staff immediately hit `month_locked` errors; `audit_log` only. |
| **7. Unlocks a past locked month on `HomePage`** (browser `confirm()` only) | Removes lock; Owner can now insert backdated rows into that historical month. | **Yes** (re-lock), **but** any rows inserted while unlocked remain forever after midnight. | Only `audit_log`; **no notification to Co-owner/Manager**. |
| **8. Picks a future date on `InventoryPage` / `CloseoutPage` / `PayrollPage` / `HandoverPage`** | Saved to a future month (`guard_insert_today` exempts Owner without `<= today` check). | **Same-day only**; after midnight Yangon, **permanently stuck in the future month** (even Owner cannot delete it!). | Reports / Agent Monitor silently skew; `audit_log` only. |
| **9. Taps "ပေးမည်" twice on `PayrollPage` for wrong month/staff** | Writes `payroll_runs` + `advance_repayments` (has 2-step confirm in UI, good!). | **NO — permanently irreversible**, even 1 second later (`0009` has no UPDATE/DELETE policy). | Only `audit_log`. |
| **10. Taps "မှတ်တမ်းသိမ်းမည်" (`hard_delete_agent`) on `AgentDetailPage`** | Permanently sets `archived_at` (has 2-step confirm in UI, good!). | **NO — permanently irreversible** (`0032:62-84`; data stays intact in DB/backups, hidden from working list). | Only `audit_log`. |

---

### A.3 Dedicated Sub-List: One-Time or Irreversible Owner Powers

1. **`finalize_closeout()`** (`0053_bottle_stock.sql:1143-1258`) — **Strictly irreversible** even on the same second (locks `agents.closed_at` via `0031`, `agent_settlements` has no delete policy, `fleet_events(kind='closeout_missing')` blocked from delete via `0053:282-286`). *No UI confirmation (`OA-5`).*
2. **`hard_delete_agent()`** (`0032_archive_agent_instead_of_delete.sql:33-60`) — **Strictly irreversible** (`agents.archived_at` locked by `guard_agent_archive_columns`, no unarchive RPC). Data preserved in DB per SPEC. *Has UI 2-step confirm (`AgentDetailPage.tsx:761-774`).*
3. **`pay_month()`** (`0009_phase_b_payroll_handover.sql:180-238`) — **Strictly irreversible** even same-day (`payroll_runs` and `advance_repayments` have SELECT-only RLS, no undo RPC; runnable by **OM**, not Owner-only!). *Has UI 2-step confirm (`PayrollPage.tsx:681-708`).*
4. **`initialize_bottle_stock()`** (`0053_bottle_stock.sql:676-745`) — **One-time** (`fleet_events_one_opening` unique partial index). Undoable *only* same-day while zero other `fleet_events` exist (`0053:270-274`); permanently locked once any 2nd event exists or midnight passes. *No UI confirmation (`OA-11`).*
5. **`resolve_bottle_count(..., 'recount', ...)`** (`0053_bottle_stock.sql:814-838`) — **Strictly irreversible** (`bottle_counts` has no client UPDATE/DELETE policy). Modes `'writeoff'` and `'surplus'` are reversible same-day only via deleting the linked `fleet_events` row, then **irreversible after midnight Yangon**. *No UI confirmation (`OA-11`).*
6. **`record_bottle_count()`** (`0053_bottle_stock.sql:750-782`) — **Append-only** (no UPDATE/DELETE; a wrong count cannot be deleted, only superseded by recording a new count).
7. **`admin_create_user()`** (`0030_co_owner_create_user.sql:20-99`) — **Username permanently consumed** (accounts are deactivated, never deleted; no DELETE policy on `profiles`).
8. **All same-day-guarded business writes** (`daily_entries`, `agent_payments`, `expenses`, `agent_deposits`, `write_offs`, `advances`, `bonuses`, `cash_handovers`, `agent_damage_charges`, `fleet_events`) — **Irreversible after Asia/Yangon midnight** for every role including Owner (`SPEC #4`, subject to `OA-2`).
9. **Owner self-PIN reset (`admin_reset_pin(auth.uid(), ...)`) if typo'd + logged out** — **Effectively irreversible from the app** because SPEC #9 intentionally eliminates all recovery paths.

---

## Section B — Findings (`OA-1` – `OA-14`)

### `OA-1` — SQL `NULL <> 'owner'` tri-valued logic bypasses Owner-only gate in 3 `SECURITY DEFINER` RPCs
- **Severity:** **CRITICAL**
- **Evidence:**
  - `supabase/migrations/0005_access_hardening.sql:16-19`:
    ```sql
    create or replace function app_role() returns user_role
    language sql stable security definer set search_path = public as $$
      select role from profiles where id = auth.uid() and active
    $$;
    ```
  - `supabase/migrations/0032_archive_agent_instead_of_delete.sql:33-41` (`hard_delete_agent`, `SECURITY DEFINER`, `GRANT EXECUTE TO authenticated` at `0038:94`):
    ```sql
    if app_role() <> 'owner' then
      raise exception 'forbidden: owner only';
    end if;
    ```
  - `supabase/migrations/0053_bottle_stock.sql:709-712` (`initialize_bottle_stock`, `SECURITY DEFINER`, `GRANT EXECUTE TO authenticated` at `0053:748`):
    ```sql
    if public.app_role() <> 'owner' then
      raise exception 'initialize_bottle_stock: owner_only'
        using errcode = '42501';
    end if;
    ```
  - `supabase/migrations/0053_bottle_stock.sql:801-804` (`resolve_bottle_count`, `SECURITY DEFINER`, `GRANT EXECUTE TO authenticated` at `0053:905`):
    ```sql
    if public.app_role() <> 'owner' then
      raise exception 'resolve_bottle_count: owner_only'
        using errcode = '42501';
    end if;
    ```
  - *(Note: `finalize_closeout` at `0053:1201` also writes `if v_missing > 0 and app_role() <> 'owner'`, which is currently masked only because line 1171 runs `if not is_owner_manager()` first, and `is_owner_manager()` always returns non-null boolean.)*
- **SPEC reference:** `SPEC.md:11-12` ("Server-side enforcement is mandatory"); `0005_access_hardening.sql:3-5` (deactivated accounts must fail closed).
- **Concrete abuse / failure scenario:** A staff member, agent, or manager is deactivated (`profiles.active = false`). Even though `sync_profile_active_to_auth` (`0052:792-798`) bans them and deletes `auth.sessions`, their already-issued JWT remains cryptographically valid until its `exp` (typically up to 1 hour on Supabase). During that window (or for any authenticated user with no `profiles` row), `app_role()` returns `NULL`. In PostgreSQL PL/pgSQL, `IF NULL <> 'owner' THEN` evaluates to `UNKNOWN` (false), skipping the `RAISE EXCEPTION`! Because all three RPCs are `SECURITY DEFINER` (bypassing table RLS), the deactivated user can call `initialize_bottle_stock` with bogus numbers, `resolve_bottle_count` to write off/inflate the factory bottle fleet, or `hard_delete_agent` to permanently archive settled agents.
- **Fix direction:** Replace `app_role() <> 'owner'` with `public.app_role() is distinct from 'owner'` in `hard_delete_agent`, `initialize_bottle_stock`, `resolve_bottle_count`, and defensively in `finalize_closeout` (`0053:1201`), and add negative SQL tests with a deactivated caller.

---

### `OA-2` — `created_at` and business date are mutable on `UPDATE` across 6 money/ledger tables, defeating `SPEC #4` (same-day) and `0018` (Owner-only backdate)
- **Severity:** **HIGH**
- **Evidence:**
  - `supabase/migrations/0051_staff_hole_fixes.sql:42-55` (`guard_same_day_edit`):
    ```sql
    if (old.created_at at time zone 'Asia/Yangon')::date
       <> (now() at time zone 'Asia/Yangon')::date then
      raise exception 'same_day_only: ...';
    end if;
    ```
  - `daily_entries` (`0053:1058-1065`) and `agent_payments` (`0051:264-275`) lock `created_at` and their date column on `UPDATE`.
  - **Missing on 6+ tables:** `expenses` (`0052:826`), `agent_deposits` (`0006:193`), `write_offs` (`0006:202`), `advances` (`0009:89`), `bonuses` (`0009:94`), `cash_handovers` (`0009:106`), and `inventory_movements` (`0051:366`) all permit `UPDATE` by `is_owner_manager()` and have `guard_same_day_edit` (`0003:97-100`, `0027:127-136`) — **none of them have a `BEFORE UPDATE` trigger locking `created_at`, `created_by`, or their business date column (`expense_date`, `deposit_date`, `writeoff_date`, `advance_date`, `handover_date`, `move_date`)!**
- **SPEC reference:** `SPEC.md:12, 18` ("Same-day edit/delete only — for EVERY role, Owner included ... Enforced server-side by trigger").
- **Concrete abuse / mistake scenario:** (1) An Owner or Manager creates an expense/write-off/deposit today, then sends an API `UPDATE` setting `created_at = '2026-12-31T00:00:00Z'`; `old.created_at` is today so `guard_same_day_edit` passes, and the record stays editable/deletable on a future date. (2) A Manager/Co-owner (blocked from backdating on `INSERT` by `guard_insert_today`) inserts an expense/write-off/deposit/advance/handover dated today and immediately `UPDATE`s its date column to any past or future unlocked month — completely bypassing the `0018` Owner-only backdating rule.
- **Fix direction:** Attach a shared `BEFORE UPDATE` immutability trigger on `expenses`, `agent_deposits`, `write_offs`, `advances`, `bonuses`, `cash_handovers`, and `inventory_movements` rejecting any change to `created_at`, `created_by`, and the table's business date (and `agent_id`/`user_id` where applicable).

---

### `OA-3` — Compromised PIN-only Owner login & unlocked-phone blast radius: no current-PIN check on self-reset, `admin_reset_pin` leaves `auth.sessions` alive, lockout is client-cooperative only, and 6-digit PIN floor
- **Severity:** **HIGH**
- **Evidence:**
  - `supabase/migrations/0030_co_owner_create_user.sql:52-55, 128-140`:
    ```sql
    v_min_pin := case when v_role in ('owner', 'manager', 'co_owner') then 6 else 4 end;
    ...
    update auth.users
    set encrypted_password = extensions.crypt(p_new_pin, extensions.gen_salt('bf')),
        updated_at = now()
    where id = p_user_id;
    delete from public.pin_attempts where username = v_username;
    ```
    *(Compare `sync_profile_active_to_auth` at `0052_pack2_receiver_deactivated.sql:797-798`, which explicitly runs `delete from auth.sessions where user_id = new.id;` — `admin_reset_pin` does NOT.)*
  - `src/pages/UsersPage.tsx:638-695` (`PinResetEditor`): Single input box, no current-PIN prompt, no confirm-PIN field, no confirmation click when resetting the Owner's own PIN.
  - `src/context/AuthContext.tsx:184-206` & `supabase/migrations/0036_login_lockout_abuse.sql:70-117`: `login_lock_status` / `log_failed_login` run only when the browser app calls them before/after `supabase.auth.signInWithPassword({ email: '<username>@waterfactory.local', password: pin })`. Calling GoTrue's `/auth/v1/token?grant_type=password` directly skips `pin_attempts` entirely. Furthermore, `log_failed_login` (`0036:91-96, 114`) returns a non-null `locked_until` only for real usernames (username enumeration oracle + unauthenticated 15-minute UI DoS against the Owner's login).
- **SPEC reference:** `SPEC.md:23` (Owner-only PIN changes, no recovery path); `docs/HANDOVER.md:285-286` (notes lengthening owner PIN to 8–12 digits, currently un-enforced in DB).
- **Concrete abuse / mistake scenario:** (a) Owner leaves phone unlocked on a desk for 15 seconds → someone opens `/users`, resets the Owner's PIN (or creates a 2nd `owner` account) with zero re-authentication; the real owner is permanently locked out. (b) Owner suspects their PIN was seen and resets it — an attacker already signed in on another phone retains their `auth.sessions` refresh token indefinitely. (c) Owner accidentally types a wrong digit while resetting their own PIN (no second entry box), signs out, and has no in-app recovery path. (d) External attacker targets `<owner>@waterfactory.local` directly at Supabase Auth, bypassing the 5-failure app lockout.
- **Fix direction:** Delete `auth.sessions` for `p_user_id` inside `admin_reset_pin` (at least all other sessions, or force re-login); require current PIN + double-entry confirmation when resetting own PIN; raise the DB Owner PIN minimum to ≥ 8 digits; and verify Supabase Auth's native GoTrue rate-limiting settings on the live project (Section E).

---

### `OA-4` — Unrestricted `profiles_update` & `user_roles_insert`: silent creation/promotion of extra Owners, 4-digit PIN floor bypass on promotion, and `username` / `auth.users.email` desync
- **Severity:** **HIGH**
- **Evidence:**
  - `supabase/migrations/0002_rls.sql:35-38`:
    ```sql
    create policy profiles_insert on profiles for insert to authenticated
      with check (app_role() = 'owner');
    create policy profiles_update on profiles for update to authenticated
      using (app_role() = 'owner') with check (app_role() = 'owner');
    ```
  - `supabase/migrations/0006_phase_a_parity.sql:29-32`:
    ```sql
    create policy user_roles_insert on user_roles for insert to authenticated
      with check (app_role() = 'owner');
    ```
  - `supabase/migrations/0030_co_owner_create_user.sql:49, 128`: `admin_create_user` permits creating unlimited additional `owner` accounts (`UsersPage.tsx:339-344` lists `'owner'` in the dropdown with no warning); `admin_reset_pin` checks only `profiles.role` (`0030:128`), ignoring `user_roles`.
  - `src/pages/UsersPage.tsx:144-147, 232-233, 274-290`: `+ အခန်းကဏ္ဍ ထည့်ရန်` allows granting `'owner'`, `'co_owner'`, `'manager'` to any account; meanwhile `toggleActive` (`144-147`) blocks deactivating *any* `owner` account in UI even though DB `guard_last_owner` (`0037:156-163`) allows deactivating a 2nd owner.
- **SPEC reference:** `SPEC.md:11` (Roles & Owner manages accounts); `SPEC.md:23` (PIN digit rules).
- **Concrete abuse / mistake scenario:** (1) Owner grants extra role `co_owner` or `manager` (or `owner`) in `user_roles` to a `staff` account that has a **4-digit PIN** → that account now has full `is_owner_manager()` powers (`agents`, `agent_contacts` phones, `write_offs`, `payroll`, `audit_log`) with only a 4-digit PIN — and even calling `admin_reset_pin` later still allows a 4-digit PIN because `profiles.role` is `'staff'`! (2) Direct `UPDATE profiles SET role = 'owner'` promotes any 4-digit-PIN user to full primary Owner without enforcing a 6-digit PIN; `UPDATE profiles SET username = 'foo'` desyncs `profiles.username` from `auth.users.email` (breaking lockout & login tracking). (3) If the Owner accidentally creates a 2nd `owner` account on `UsersPage`, `UsersPage.tsx:144` refuses to let them deactivate it!
- **Fix direction:** Add a `BEFORE UPDATE` trigger on `profiles` locking `username` (and restricting `role`/`agent_id` changes to an RPC), disallow `'owner'` in `user_roles` (since primary-only `app_role() = 'owner'` never honors it anyway), and make `admin_reset_pin` compute `v_min_pin` from effective roles (primary + `user_roles`).

---

### `OA-5` — Irreversible `finalize_closeout` executes on a SINGLE phone tap with ZERO confirmation prompt
- **Severity:** **HIGH**
- **Evidence:**
  - `src/pages/CloseoutPage.tsx:216-222, 284-301, 323-324, 554-556`:
    ```tsx
    setReturned(String(heldNow))
    setPrice(String(a.deposit_per_bottle || ''))
    ...
    const step2Done = outstanding <= 0
    const canFinalize = returnedValid && step2Done && priceNum > 0
    ...
    <PrimaryButton onClick={onFinalize} disabled={!canFinalize || busy} className="w-full">
      {busy ? 'ပိတ်နေပါတယ်…' : 'စာရင်းပိတ် အတည်ပြုရန်'}
    </PrimaryButton>
    ```
  - `supabase/migrations/0053_bottle_stock.sql:1143-1258`, `0031_agent_close_columns.sql:41-63`, `0034_settlement_insert_via_closeout.sql:23-48`: Once called, `agents.closed_at` is locked forever, `agent_settlements` has no UPDATE/DELETE policy, and `fleet_events(kind='closeout_missing')` cannot be deleted even same-day (`0053:282-286`). Meanwhile, the auto-inserted `ဗူးအပေါင် ဈေးကွာ` row in `expenses` (`0053:1237-1249`) *is* deletable same-day (`expenses_delete`), which can orphan the expense side of an irreversible settlement.
- **SPEC reference:** SPEC silent on closeout UI, but conflicts with `SPEC.md:40-42` (phone-first usability) and the Owner's core mistake-catching principle.
- **Concrete mistake scenario:** An agent has `outstanding = 0`. Owner (or Manager) opens `/closeout/:id` on a phone just to check the deposit refund calculation. Because `returned` and `price` are auto-prefilled (`219-220`), `canFinalize` is **immediately `true`**. One stray thumb tap on the full-width button at the bottom permanently closes an active agent — irreversible even 1 second later!
- **Fix direction:** Add a mandatory two-step confirmation panel on `CloseoutPage` (matching `PayrollPage.tsx:681-708` and `AgentDetailPage.tsx:761-774`) that displays the exact returned/missing bottles, net refund/owes, and states irreversibility (plus blocks non-owners up front when `missing > 0`), and guard closeout-generated `expenses` rows from same-day deletion.

---

### `OA-6` — Severe Owner vs Manager/Co-owner boundary inversions (`write_offs`, self-payroll, `agents` prices/limits vs Owner-only `damage_items`/`damage_charges`)
- **Severity:** **HIGH**
- **Evidence:**
  - **Strictly Owner-only (`app_role() = 'owner'`):** `damage_items` (`0042:169-172`), `agent_damage_charges` (`0042:177-180`), `fleet_events` (`0053:147-156`), `resolve_bottle_count` (`0053:801`), `finalize_closeout` with `missing > 0` (`0053:1201`), `hard_delete_agent` (`0032:39`).
  - **Open to `manager` and `co_owner` (`is_owner_manager()`):**
    - `write_offs`: `writeoffs_insert`/`update`/`delete` (`0006_phase_a_parity.sql:200-204`) — unlimited cash debt forgiveness, **zero notification trigger to the Owner**, no `change_reason` guard.
    - `salary_settings` (`0009:84-85`), `bonuses` (`0009:93-95`), `advances` (`0009:88-90`), `pay_month()` (`0009:191`) — a Manager/Co-owner can edit **their own** `salary_settings`, grant **themselves** bonuses, and execute irreversible `pay_month` on **themselves**.
    - `agents`: `agents_update` (`0002:51-52`) — a Manager/Co-owner can change any agent's `default_unit_price` (even to `0`), `deposit_per_bottle` (even to `0`, disabling the deposit cap!), or `credit_limit` (to `0` = unlimited).
    - `daily_entries`, `agent_payments`, `expenses`: `0045:55-68` & `0052:826-832` — a Manager/Co-owner can edit or delete the **Owner's own** same-day entries, payments, and expenses (does notify `om_recipients`, good).
    - `finalize_closeout` with `missing = 0` (`0053:1171, 1201`): Manager can close an agent irreversibly; by pairing a `write_offs` insert + a fake bottle-only return entry in `daily_entries`, a Manager can zero out debt and bottles and close an agent without hitting the `missing > 0` Owner gate.
- **SPEC reference:** `SPEC.md:11` (Co-owner counts as Manager); specific OM vs Owner splits are largely "SPEC silent" and drifted across migrations `0002`–`0053`.
- **Concrete abuse / mistake scenario:** The system locks a 500 MMK bottle-cap damage charge behind Owner-only RLS, yet lets a Manager silently write off 5,000,000 MMK of agent debt (`write_offs`) with zero alert to the Owner, raise their own monthly salary and run irreversible payroll on themselves, or set an agent's bottle price/deposit to `0` MMK.
- **Fix direction:** Align boundaries with financial impact (see Owner intent questions in Section D): at minimum, emit high-priority `om_recipients` notifications on `write_offs` and agent money-setting changes (or make `write_offs` Owner-only), and block a caller from modifying their own `salary_settings`/`bonuses`/`advances` or calling `pay_month` on `auth.uid()` unless Owner.

---

### `OA-7` — Owner backdate exception (`0018`) permits unrestricted FUTURE dates across 10 tables, and month unlock (`DELETE FROM month_locks`) requires no reason and notifies no one
- **Severity:** **HIGH**
- **Evidence:**
  - `supabase/migrations/0037_pin_function_search_path.sql:129-145` (originally `0018_owner_backdate_exception.sql:17-31`):
    ```sql
    if app_role() = 'owner' then
      return new;
    end if;
    ```
    No `v_date <= (now() at time zone 'Asia/Yangon')::date` upper bound!
  - `agent_damage_charges` (`0042:66-79, 156-159`) and `fleet_events` (`0053:95-126, 316-349`) have **no insert-date guard at all** (any future date accepted).
  - UI `max={todayYangon()}` is missing on 4 date pickers: `src/pages/InventoryPage.tsx:706`, `src/pages/CloseoutPage.tsx:422`, `src/pages/PayrollPage.tsx:619`, and `src/pages/HandoverPage.tsx:279` (and even where present, it is UI-only).
  - `supabase/migrations/0002_rls.sql:163-164` & `src/pages/HomePage.tsx:149-155` & `src/pages/ReportsPage.tsx:243-250`: `DELETE FROM month_locks` requires only `app_role() = 'owner'`. `month_locks` has `locks_audit` (`0003:73`), **no reason column**, and **no notification trigger** to `om_recipients`. (Verified sound: unlocking does *not* bypass `guard_same_day_edit` on older existing rows — only new backdated `INSERT`s become allowed.)
- **SPEC reference:** `SPEC.md:12, 20, 36` (month-lock unlock procedure is TBD; future-dating is SPEC silent).
- **Concrete mistake scenario:** Owner mistypes a future date (e.g., next month or `2027-...`) on `InventoryPage` or via backdate picker → saved cleanly, corrupting monthly reports and Agent Monitor. After midnight Yangon, even the Owner is locked out of deleting that future-dated row by `guard_same_day_edit`! Separately, Owner unlocks a closed month, inserts backdated entries, and re-locks — Co-owner/Manager receives zero alert.
- **Fix direction:** Enforce `v_date <= (now() at time zone 'Asia/Yangon')::date` server-side for **all roles including Owner** (in `guard_insert_today`, `damage_charge_snapshot`, and `fleet_events_before_insert`), add `max={todayYangon()}` to the 4 missing UI pickers, and route month unlock through an Owner-only RPC requiring a mandatory reason and notifying `om_recipients`.

---

### `OA-8` — Backup export is UI-only Owner-gated, omits `inventory_movements`, includes permanently-empty `pin_attempts`, and paginates `bottle_counts`/`fleet_events` by non-unique `created_at`
- **Severity:** **MEDIUM**
- **Evidence:**
  - `src/pages/HomePage.tsx:1083`: `{role === 'owner' && <BackupCard />}` — UI-only gate! Both `exportBackup()` (`src/lib/backup.ts:66-97`) and `monthlyBackupXlsx`/`monthlyBackupCsv` (`src/lib/exports.ts:24-42, 244-476`) execute plain client `supabase.from(table).select('*')`.
  - Under RLS, `manager`/`co_owner` (`is_owner_manager()`) can `SELECT` **27 of the 30 tables** in `BACKUP_TABLES` (everything except `login_logs`, `pin_attempts`, and other users' `notifications`/`notify_prefs`). Only `app_settings.last_backup_at` (`backup.ts:120-124`) is Owner-only.
  - `src/lib/backup.ts:18-62`:
    ```ts
    { table: 'bottle_counts', orderBy: 'created_at' },
    { table: 'fleet_events', orderBy: 'created_at' },
    ...
    { table: 'pin_attempts', orderBy: 'username' },
    ```
    - `inventory_movements` (still live and queried by `inventory_totals()`, `0053:1006`) is **missing** from `BACKUP_TABLES`.
    - `pin_attempts` has RLS enabled with **zero client policies** (`0006:71-72`), so `exportBackup()` always writes `"pin_attempts": []`.
    - `bottle_counts` and `fleet_events` paginate by non-unique `created_at` instead of unique `id`, violating `backup.ts:13-14` ("Ordering uses each table's unique key so pages are stable").
- **SPEC reference:** `SPEC.md:47-51` (Owner-only backup export; recovery contract: latest export + migrations must rebuild the whole system).
- **Concrete mistake / gap scenario:** If two `fleet_events` or `bottle_counts` rows share a timestamp across a 1,000-row page boundary, the backup silently drops or duplicates a row; legacy `inventory_movements` rows would be lost on restore; and hiding the Backup button in UI gives a false impression that Managers cannot dump all business data + agent phone numbers via API.
- **Fix direction:** Change `bottle_counts` and `fleet_events` `orderBy` to `'id'`, remove permanently-empty `pin_attempts`, include `inventory_movements` (or drop it once verified empty), and document or RPC-gate whether full-DB export should log an audit event independently of `last_backup_at`.

---

### `OA-9` — `audit_log` immutability relies solely on RLS absence of write policies; no explicit table-level `REVOKE INSERT, UPDATE, DELETE, TRUNCATE` or immutability trigger
- **Severity:** **MEDIUM**
- **Evidence:**
  - `supabase/migrations/0001_schema.sql:132-141` & `0002_rls.sql:171-174`: `audit_log` has `enable row level security` and only one policy (`audit_select`).
  - Zero `REVOKE ... ON public.audit_log` statements exist in migrations `0001`–`0056`.
  - *(Verified positive: zero `SECURITY DEFINER` functions in `0001`–`0056` ever `UPDATE`, `DELETE`, or `TRUNCATE` `audit_log` — only `audit_row_change` and `audit_pin_reset` `INSERT`.)*
- **SPEC reference:** `SPEC.md:19` ("Audit log is immutable ... Log entries can never be edited or deleted by any role, including Owner. There is NO purge function.").
- **Concrete abuse / failure scenario:** In PostgreSQL, **RLS does NOT govern `TRUNCATE`**. Supabase's default privileges on `public` tables typically grant `ALL` (including `TRUNCATE`, `UPDATE`, `DELETE`, `INSERT`) to `anon` and `authenticated`. While PostgREST does not expose `TRUNCATE`, relying purely on RLS absence of policies means (a) table-level grants likely remain overly broad, and (b) any future accidental `DISABLE ROW LEVEL SECURITY` or stray policy would immediately expose `audit_log` to `DELETE`/`UPDATE`.
- **Fix direction:** Explicitly `REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.audit_log FROM public, anon, authenticated;` in a migration and attach a `BEFORE UPDATE OR DELETE OR TRUNCATE` trigger on `audit_log` that unconditionally raises `audit_log_immutable`. *(Muse should inspect live `role_table_grants` on `public.audit_log` — see Section E.)*

---

### `OA-10` — UI vs DB role-gate mismatches across 5 pages (`AgentsPage`, `DisputesPage`, `ReportsPage`, `SettingsPage`, `App.tsx` `Guard`)
- **Severity:** **MEDIUM**
- **Evidence:**
  - `src/pages/AgentsPage.tsx:65`: `const canManage = profile?.role === 'owner' || profile?.role === 'manager'` (excludes `co_owner` & extra `manager`, whereas DB `0002:49-52` uses `is_owner_manager()`).
  - `src/pages/DisputesPage.tsx:48`: `const canManage = profile?.role === 'owner' || profile?.role === 'manager'` (excludes `co_owner` & extra `manager`, whereas DB `0005:48-49` uses `is_owner_manager()`).
  - `src/pages/ReportsPage.tsx:1250`: `{(profile?.role === 'owner' || profile?.role === 'manager') && <MonthLockSection />}` (excludes `co_owner`, whereas `HomePage.tsx:1079` shows `MonthLockCard` to `isOM` and DB `0002:161` uses `is_owner_manager()`).
  - `src/App.tsx:86-94, 393-407` (`Guard roles={['owner']}` for `/damage-items` & `/users`) and `src/pages/SettingsPage.tsx:79` (`const isOwner = roles.includes('owner')`): checks `roles.includes('owner')` (includes extra `user_roles.role = 'owner'`), whereas DB checks **primary** `app_role() = 'owner'` (`0002:35-38, 194-197`, `0030:41, 117`, `0042:169-172`). Every other owner check in `src/` (`HomePage:206, 1083`, `ExpensesPage:80`, `PaymentsPage:156`, `EntriesPage:166`, `InventoryPage:64`, `AgentDetailPage:93`, `UsersPage:425`) checks `profile?.role === 'owner'`.
- **SPEC reference:** `SPEC.md:11` ("Co-owner (an extra granted role that counts exactly as Manager)").
- **Concrete mistake scenario:** A `co_owner` cannot create/edit agents on `/agents`, cannot reply to disputes on `/disputes`, and cannot see Month Lock on `/reports` despite having full DB permission. Conversely, an account with primary `manager` + extra `user_roles.role = 'owner'` can enter `/users`, `/damage-items`, and Settings Factory Info only to hit RLS errors on every save.
- **Fix direction:** Export two canonical booleans from `AuthContext` — `isPrimaryOwner` (`profile?.role === 'owner'`) and `isOM` (`roles.includes('owner') || roles.includes('manager')`) — and replace every ad-hoc role expression across `App.tsx` and all pages.

---

### `OA-11` — Missing confirmations on high-impact / one-time phone actions (`initialize_bottle_stock`, `resolve_bottle_count`, `grantRole`/`revokeRole`, `MonthLock` lock)
- **Severity:** **MEDIUM**
- **Evidence:**
  - `src/pages/InventoryPage.tsx:191-219, 425-427`: `initialize_bottle_stock` fires on a single submit tap with no confirmation dialog.
  - `src/pages/InventoryPage.tsx:246-285, 627-635`: `resolve_bottle_count` fires on a single tap of `DangerButton` with no second confirmation.
  - `src/pages/UsersPage.tsx:265-290`: `<select onChange={(e) => { if (e.target.value) void grantRole(...) }}>` immediately writes `user_roles` on selection change (no Save/Confirm button); `×` immediately deletes from `user_roles` with no confirm.
  - `src/pages/HomePage.tsx:136-147, 170-172` & `ReportsPage.tsx`: Locking a month (`INSERT INTO month_locks`) fires on a single tap with no confirmation — even for the currently active month!
- **SPEC reference:** `SPEC.md:40-42` (phone-first usability) + Owner's mistake-catching principle.
- **Concrete mistake scenario:** Scrolling `UsersPage` on a phone and brushing the role dropdown immediately elevates a staff user to `co_owner`/`manager`; or accidentally tapping "ပိတ်ရန်" on the current month freezes all deliveries across the factory until unlocked.
- **Fix direction:** Add a two-step inline confirmation (matching `PayrollPage` / `AgentDetailPage` delete confirm pattern) for `initialize_bottle_stock`, `resolve_bottle_count`, role grant/revoke, and locking the current month.

---

### `OA-12` — `app_settings` lacks DB validation on keys/values, and `damage_items` updates are not blocked during a locked month
- **Severity:** **MEDIUM**
- **Evidence:**
  - `supabase/migrations/0001_schema.sql:151-155` & `0002_rls.sql:193-197`: `app_settings (key text primary key, value jsonb not null)` has no `CHECK` or trigger validating key names or value types. `SettingsPage.tsx:181` checks `secs < 5` only in the browser; `last_backup_at` can be overwritten with any string (`"2099-01-01"`) to silence overdue backup reminders; `factory_name` can be set to `""`.
  - `supabase/migrations/0042_damage_charges.sql:56-64, 167-173` & `src/pages/DamageItemsPage.tsx:86-102`: `damage_items` has no `guard_month_lock` trigger (compare `agents.agents_money_settings` at `0039:671-693`), and `destroys_bottle` can be flipped inline with no confirmation. *(Historical charges remain intact via snapshot — see Section C.)*
- **SPEC reference:** `SPEC.md:12, 47` (server-side validation; reliable overdue backup reminder).
- **Concrete mistake scenario:** Owner mistypes `0` or blanks out `factory_name` / `debt_alert_days`, or accidentally flips `destroys_bottle` on "အဖုံး (cap)" to `true` — every future bottle-cap charge silently deducts whole bottles from the factory fleet!
- **Fix direction:** Add a `BEFORE INSERT OR UPDATE` validation trigger on `app_settings` constraining known keys' types/ranges (e.g., non-empty `factory_name`, `refresh_seconds >= 5`, `debt_alert_days >= 1`, `default_* >= 0`) and add a clear warning/confirm when toggling `destroys_bottle` on an existing `damage_items` row.

---

### `OA-13` — `pay_month` (`0009`) has no same-day undo, no target-user validation, and accepts future months; `month_locks` accepts non-1st-of-month and future dates
- **Severity:** **MEDIUM**
- **Evidence:**
  - `supabase/migrations/0009_phase_b_payroll_handover.sql:97-101, 180-238`: `pay_month(p_user, p_month)` checks only `is_owner_manager()`, `month_locks`, and `already_paid`. It never verifies `p_month` format/upper bound (`PayrollPage.tsx:44` even offers **next month** in the dropdown!), never verifies that `p_user` is an active employee (could pay an agent, an inactive user, or the owner — only `PayrollPage.tsx:164-168` filters them out!), and because `payroll_runs` and `advance_repayments` have **no UPDATE/DELETE policy**, even a same-day mistake is permanently irreversible.
  - `supabase/migrations/0001_schema.sql:122-126` & `0002_rls.sql:161-162`: `month_locks.month` has no `CHECK (month = date_trunc('month', month)::date)` and no upper bound preventing locking future months.
- **SPEC reference:** `SPEC.md:12, 20` (server-side enforcement; month lock).
- **Concrete mistake scenario:** Owner or Manager accidentally pays **next month's** salary from `PayrollPage` (next month is literally the top option in `monthOptions()` at `PayrollPage.tsx:44`!) before bonuses/advances are entered — the `payroll_runs` + `advance_repayments` rows are locked in permanently with no same-day undo.
- **Fix direction:** Validate inside `pay_month` that `p_month` is valid `YYYY-MM`, not in the future, and `p_user` is an active non-agent staff/manager/co_owner; enforce `month = date_trunc('month', month)::date` (and disallow future months) on `month_locks`; and consider a same-day-only Owner undo RPC for `pay_month` (Section D Q4).

---

### `OA-14` — Minor DB/trigger hygiene gaps (`agents.active` on closed/archived agents, unprotected system expense category, trigger execute grant, `admin_create_user` agent filter, orphan `bottle_counts` on `opening` delete)
- **Severity:** **LOW**
- **Evidence:**
  1. `0031_agent_close_columns.sql:49-51` & `0032_archive_agent_instead_of_delete.sql:70-73`: Neither trigger blocks setting `agents.active = true` when `closed_at IS NOT NULL` or `archived_at IS NOT NULL` (OM can flip `active = true` via `agents_update`, though entries/payments stay blocked by `closed_at is not null`).
  2. `0002_rls.sql:119-122` & `0053_bottle_stock.sql:1238`: `expense_categories` allows `is_owner_manager()` to rename `'ဗူးအပေါင် ဈေးကွာ'`, which `finalize_closeout` looks up by exact string (renaming causes `category_id = NULL` on future closeout price-diff expenses).
  3. `0031_agent_close_columns.sql:66`: `grant execute on function public.guard_agent_close_columns() to authenticated;` — inconsistent with `0028` and every other trigger function (`revoke all ... from public, anon, authenticated`).
  4. `0030_co_owner_create_user.sql:60-62`: `admin_create_user` checks `exists (select 1 from public.agents where id = p_agent_id)` without requiring `closed_at is null and archived_at is null` (`UsersPage.tsx:353` filters only `!a.archived_at`, still showing closed agents).
  5. `0053_bottle_stock.sql:270-274, 741-742`: Deleting `fleet_events(kind='opening')` same-day before any other fleet event leaves the initial `bottle_counts` row orphaned (`bottle_counts` has no DELETE policy or cascade).
  6. `0054_package_b.sql:32-45` (`format_balance_mmk`) & `0056_agent_monitor.sql:5-171` (`_monitor_*`): `SECURITY INVOKER` helpers lack explicit `SET search_path = public` (all revoked from `public, anon, authenticated`, so no client exposure).
- **SPEC reference:** SPEC silent (defense-in-depth / consistency).
- **Fix direction:** Batch these small hardening guards into the next maintenance migration (block `active = true` on closed/archived agents, protect `'ဗူးအပေါင် ဈေးကွာ'` or restrict `expense_categories` writes to Owner, revoke execute on `guard_agent_close_columns`, check `closed_at is null and archived_at is null` in `admin_create_user`, clean up initial `bottle_counts` on `opening` delete, and pin `search_path = public` on the 4 helper functions).

---

## Section C — Verified-Correct Owner Limits & Gates (Sound by Code Inspection)

Every item below was checked line-by-line in migrations `0001`–`0056` and `src/` and found **sound**:

1. **All 32 `public` tables have RLS enabled & `apply_all.sql` matches `0001`–`0056` verbatim:** Verified zero missing blocks and zero content drift between `supabase/migrations/0001`–`0056` and `supabase/apply_all.sql`.
2. **All 25 business & config tables have `audit_row_change` triggers with full `old_data`/`new_data`:** `agents`, `agent_contacts`, `daily_entries`, `agent_payments`, `expenses`, `expense_categories`, `inventory_movements`, `disputes`, `month_locks`, `profiles`, `app_settings`, `user_roles`, `agent_deposits`, `write_offs`, `agent_settlements`, `salary_settings`, `advances`, `bonuses`, `payroll_runs`, `advance_repayments`, `cash_handovers`, `damage_items`, `agent_damage_charges`, `fleet_events`, `bottle_counts` (`0003:57-74`, `0005:76-79`, `0006:487-493`, `0009:166-177`, `0042:151-154`, `0053:347-349, 409-411`). The 7 non-audited tables are system/operational (`audit_log`, `login_logs`, `pin_attempts`, `dq_seen`, `notifications`, `notify_prefs`, `push_tokens`).
3. **Zero purge/delete/update paths on `audit_log` across all 56 migrations:** No client write policies (`0002:171-174`) and zero `SECURITY DEFINER` functions ever modify or delete `audit_log` rows (subject only to table-level grant defense-in-depth in `OA-9`).
4. **Same-day edit/delete (`SPEC #4`) binds Owner on all business tables:** `guard_same_day_edit()` (`0051:42-55`) has **no** Owner exemption, and `edit_daily_entry()` (`0054:757-762`) enforces the identical Asia/Yangon calendar-day check for all roles including Owner. Legacy `agent_id -> NULL` cascade bypass was cleanly removed in `0051:42-55`.
5. **Month lock (`SPEC #6`) binds Owner on all business tables & RPCs:** `guard_month_lock()` (`0051:59-82`), `guard_month_lock_text()` (`0037:105-127`), `guard_agent_money_settings()` (`0039:671-693`), `pay_month()` (`0009:194-196`), and `edit_daily_entry()` (`0054:765-769`) all reject locked-month writes for every role, Owner included.
6. **`co_owner` / `manager` CANNOT escalate to `owner`:** `profiles_insert/update` (`0002:35-38`), `user_roles_insert/delete` (`0006:29-32`), `admin_create_user` (`0030:39-44`), and `admin_reset_pin` (`0030:115-120`) all require active primary `profiles.role = 'owner'` (`app_role() = 'owner'`). Granting `co_owner` gives `is_owner_manager()` only, never `app_role() = 'owner'`.
7. **Last active Owner cannot be deactivated, demoted, or deleted:** `guard_last_owner()` (`0037:147-170`, attached at `0026:318`) blocks deactivating, re-roling, or deleting the final active primary `owner` row in Postgres.
8. **PIN changes are Owner-only in DB (`SPEC #9`) with zero self-service / recovery path:** `guard_auth_password_change()` on `auth.users` (`0035:43-68`) rejects any `encrypted_password` update whose `current_user` is not the owner of `admin_reset_pin` (blocking GoTrue `updateUser` and email recovery on standard Supabase role split — live split still verified by Muse in Section E). `audit_pin_reset()` (`0035:72-104`) logs `{event: 'pin_reset', username}` + `actor` without ever storing the PIN or hash. No password-change UI exists on `HomePage` or `SettingsPage`.
9. **Deactivating a user immediately bans login & terminates sessions:** `sync_profile_active_to_auth()` (`0052:782-814`) sets `auth.users.banned_until = '2999-12-31'` and deletes `auth.sessions`; `AuthContext.tsx:127-131` signs out an already-loaded browser session on profile refresh; `app_role()`, `app_agent_id()`, and `has_role()` (`0005:16-24`, `0006:36-49`) all require `active = true`.
10. **Agents are archived, never deleted (`SPEC` Backups):** `agents_never_delete` (`0032:90-102`) rejects every `DELETE FROM agents`; `hard_delete_agent` (`0032:33-60`) only sets `archived_at`/`archived_by`/`active = false` after verifying an `agent_settlements` row exists, preserving `agent_contacts` and all ledger rows intact.
11. **Damage-charge snapshots & bottle-destruction linkage are tamper-proof:** `damage_charge_snapshot()` (`0053:418-476`) overwrites `item_name`, `unit_price`, `destroys_bottle`, and `total` server-side from `damage_items`, rejects inactive items, rejects closed/archived agents, and rejects `qty > agent_held`. `agent_damage_charges` has no `UPDATE` policy (`0042:181`), so later price edits never alter history. `damage_charge_after_insert` (`0053:480-507`) atomically writes `fleet_events(kind='agent_damage_loss')`, and `fleet_events_before_delete` (`0053:276-280`) ensures direct client deletion is blocked while same-day charge deletion cascades cleanly (unless agent was closed, `0053:516-530`).
12. **`fleet_events` append-only & internal-kind protection:** No `UPDATE` policy (`0053:151`). `fleet_events_before_insert` (`0053:210-259`) blocks direct client inserts of `opening`, `agent_damage_loss`, `closeout_missing`, `count_writeoff`, and `count_surplus` (requiring both non-client `current_user` and transaction-local GUC). `bottle_counts_before_insert` (`0053:356-394`) forces server `counted_at := now()` even for Owner, computes `expected_at_factory` server-side, and auto-supersedes prior open counts so a shortage cannot be written off twice.
13. **`daily_entries` & `agent_payments` money invariants hold even for Owner:** `entries_before_write` (`0053:1025-1137`) snapshots `unit_price` on INSERT, locks `unit_price`/`entry_date`/`created_at`/entry-type on UPDATE, enforces `deposit_limit` even for Owner, and blocks closed/inactive agents. `payments_before_write`/`delete` (`0051:227-351`) lock `payment_date`/`created_at`/`source_entry_id` and block direct client edits/deletes of entry-linked payments even for Owner. `zzz_*_change_reason` (`0055:35-166`) enforces non-blank `change_reason` on UPDATE/DELETE of entries, payments, and expenses even for Owner.
14. **Notifications, prefs & push tokens cannot be tampered with by Owner:** `notifications` (`0052:674-717`) has own-row SELECT/UPDATE only, no client INSERT/DELETE, and `guard_notification_update` locks all columns except `read_at`. `notify_prefs` (`0052:719-742`) is strictly own-row. `push_tokens` (`0052:744-775`) allows OM SELECT only; writes are own-row only.
15. **Internal `SECURITY DEFINER` helpers are properly revoked:** Verified `insert_notification`, `om_recipients`, `record_login_failure`, `send_daily_digest`, `run_data_quality_alerts`, `_report_aging_rows`, `send_entry_agent_receipt`, `profile_display_label`, `format_balance_mmk`, `_monitor_*`, and all trigger functions (except `guard_agent_close_columns` in `OA-14`) have `REVOKE ALL ... FROM public, anon, authenticated`.
16. **Agent isolation (`SPEC #1`) & phone isolation (`SPEC #2`) intact across all RPCs & tables:** Staff cannot read `agent_contacts`, `expenses`, `expense_categories`, `payroll_*`, `audit_log`, `login_logs`, `agent_damage_charges`, `fleet_events`, `bottle_counts`, `agent_bottle_monitor`, `data_quality_scan`, or `report_*`. Agents see only their own rows and `agent_detail_stats`/`agent_outstanding` enforce own-agent checks.

---

## Section D — Intent Questions for the Owner (Yes / No)

Where the code is internally consistent but `SPEC.md` is silent, please confirm your intent with **Yes / No** before any fixes are designed:

1. **Single Owner vs Multiple Owners (`OA-4`):** Should the system allow **only ONE active `owner` account** (blocking `admin_create_user(..., 'owner')` and `profiles.role = 'owner'` promotion), OR do you intentionally want the ability to create a second Owner account? *(Yes = allow only 1 Owner / No = allow multiple Owners)*
2. **Write-offs (`write_offs`) Owner-only (`OA-6`):** Should forgiving agent cash debt (`write_offs`) be **Owner-only** (just like `agent_damage_charges` and `missing > 0` closeout), OR should Manager/Co-owner keep write-off power with an immediate high-priority alert to the Owner? *(Yes = Owner-only / No = keep OM with Owner alert)*
3. **Manager/Co-owner Payroll & Agent Price Controls (`OA-6`):**
   - (a) Should Manager/Co-owner be **blocked from editing their own salary, adding their own bonus/advance, or running `pay_month` on themselves** (Owner-only for Manager/Co-owner payroll)? *(Yes / No)*
   - (b) Should changing an agent's water price (`default_unit_price`), bottle deposit rate (`deposit_per_bottle`), or credit limit (`credit_limit`) stay **OM**, or become **Owner-only**? *(Yes = Owner-only / No = stay OM)*
4. **Same-day Undo for `pay_month` (`OA-13`):** If payroll is paid by mistake on the same day, should the Owner have a **same-day-only undo** (delete `payroll_runs` + `advance_repayments` on creation day only, audited, reason required), OR keep `pay_month` strictly irreversible forever? *(Yes = add same-day Owner undo / No = keep irreversible)*
5. **Month Lock Unlock Procedure (`SPEC.md:36`, `OA-7`):** Should unlocking a locked month remain **Owner-only**, AND require a **mandatory reason + high-priority notification to Co-owner/Manager**? *(Yes / No)*
6. **Owner Backdating Floor (`OA-7`):** After blocking future dates (`> today`) for everyone including Owner, should Owner backdating allow **any unlocked past date** (e.g., 6 months ago if that month isn't locked), OR cap it (e.g., max 30 days back unless explicitly unlocked)? *(Yes = any unlocked past date / No = add a day cap)*
7. **Owner PIN Minimum Length (`OA-3`):** Should the database enforce a **minimum 8-digit PIN** for `owner` accounts (raising from 6 to 8, while `manager`/`co_owner` stay 6 and `staff`/`agent` stay 4)? *(Yes / No)*
8. **Manager/Co-owner Editing Owner's Own Same-Day Rows (`OA-6`):** Should Manager/Co-owner continue to be allowed to edit/delete the **Owner's own** same-day entries/payments/expenses (with high-priority alert to Owner), OR should rows created by the Owner only be editable/deletable by the Owner? *(Yes = Owner's own rows are Owner-only to edit/delete / No = keep current OM symmetry)*
9. **Backup Export Access (`OA-8`):** Is it acceptable that Manager/Co-owner can technically query all business tables (except `login_logs`) via API while only the Owner sees the Backup button & stamps `last_backup_at`, OR do you want any tables (e.g., `audit_log` or `agent_contacts` bulk export) narrowed further? *(Yes = current OM read access is fine / No = tighten)*

---

## Section E — What Could Not Be Verified (For Muse Against Live DB & Auth)

Because this audit had **repo access only** (no live Supabase DB, SQL Editor, Auth dashboard, or live browser login), Muse should verify each of the following directly against the live project:

1. **Live `public.audit_log` table-level grants (`OA-9`):** Query `information_schema.role_table_grants` / `pg_class.relacl` for `public.audit_log` — specifically check whether `anon` or `authenticated` holds `INSERT`, `UPDATE`, `DELETE`, or `TRUNCATE` table privileges on `audit_log`.
2. **Live `OA-1` reproduction check:** Confirm live definitions of `hard_delete_agent`, `initialize_bottle_stock`, and `resolve_bottle_count` match `0032` and `0053`, and verify that calling them with `app_role() IS NULL` (e.g., deactivated `authenticated` JWT) currently bypasses the `<> 'owner'` check.
3. **Live GoTrue vs function-owner role split (`0035` PIN guard):** Verify `pg_get_userbyid(proowner)` on `public.admin_reset_pin(uuid,text)` vs the role GoTrue uses for `auth.users` updates (`supabase_auth_admin` vs `postgres`/`supabase_admin`). If they are the same role, `auth_password_owner_only` (`0035:59`) cannot distinguish `supabase.auth.updateUser()` from `admin_reset_pin`.
4. **Live Supabase Auth dashboard settings (`OA-3`):**
   - Native GoTrue password-login rate limits (IP/email throttling against direct `/auth/v1/token` brute-force of 6-digit Owner PINs).
   - JWT access-token expiry (`exp` duration — governs how long a deactivated user's JWT remains valid for `OA-1` or any stale-session window).
   - Whether email password-recovery / signup / magic-link endpoints are disabled in Supabase Auth settings.
   - Owner's actual live PIN length (confirm ≥ 8–12 digits per `HANDOVER.md:285`).
5. **Live `profiles` & `user_roles` state (`OA-4`):**
   - Count of active `profiles` with `role = 'owner'` (confirm exactly 1 or intended count).
   - Check if any `user_roles` row has `role = 'owner'`, or if any `staff`/`agent` primary account holds an extra `co_owner`/`manager` role (4-digit PIN floor bypass check).
   - Confirm no `profiles.username` is desynced from `auth.users.email`.
6. **Live `pg_cron` jobs & Edge Functions:** Check scheduled jobs calling `send_daily_digest()` and `run_data_quality_alerts()`, confirm their execution role, and verify no Edge Function or service-role script bypasses Owner limits.
7. **Live `inventory_movements` row count (`OA-8`):** Check whether `public.inventory_movements` has any historical rows not currently included in `src/lib/backup.ts`.
8. **Live RLS / migration drift:** Confirm live Supabase has migrations `0001`–`0056` applied cleanly with no manual dashboard policies, disabled RLS flags, or extra functions outside the repo.
