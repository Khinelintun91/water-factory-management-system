# Independent Design Opinion — Mapping Three Co-Owning Brothers to System Roles

- **Date:** 2026-11-30
- **Repo / Base:** `Khinelintun91/water-factory-management-system` @ `origin/main` (`af6f5b1`, migrations `0001`–`0056`)
- **Branch:** `docs/owner-roles-opinion-2026-11-30` (docs only — no code, no migration, no PR)
- **Context:** The water business is co-owned by **three brothers** — the user (who runs all technical work and currently holds the sole active `owner` account) and his two elder brothers (no accounts created yet; pilot not yet started). Answers **Q1** from `docs/reports/owner-authority-audit-2026-11-29.md` (Section D).

---

## 1. Recommendation: **Option B** — Sole `owner` (user) + Two `co_owner` (`ပူးတွဲပိုင်ရှင်`) Accounts (elder brothers)

Keep the user as the **sole primary `owner` (`ပိုင်ရှင်`)**, give both elder brothers **primary `co_owner` (`ပူးတွဲပိုင်ရှင်`)** accounts (`src/lib/types.ts:300`), and solve catastrophic unavailability via an **offline break-glass recovery sheet** (not extra everyday `owner` accounts on phones).

### Why Option B beats Option A and Option C — Point by Point

#### 1.1 Blast Radius of One Compromised / Lost / Unlocked Phone

| Dimension | Option A (3 `owner` phones) | **Option B (1 `owner` + 2 `co_owner` phones)** | Option C1 (2 `owner` + 1 `co_owner`) |
|---|---|---|---|
| **Attack surface for system-admin powers** | **3 everyday phones** | **1 phone** (the technical custodian's) | 2 everyday phones |
| **Can 1 lost/unlocked phone take over the OTHER brothers' accounts?** | **YES.** Any `owner` can call `admin_reset_pin` on the other 2 owners (`0030:115-136`) AND deactivate the other 2 owners via API — `guard_last_owner` (`0037:156-159`) only blocks removing the *final* active owner, so the attacker's own compromised owner account stays alive as sole owner! | **NO.** A lost `co_owner` phone cannot call `admin_reset_pin`, `admin_create_user`, `profiles_update`, or `user_roles_insert` (`0002:35-38`, `0006:29-32`, `0030:39-44, 115-120`). | **YES** (either of the 2 owners can lock out the other via PIN reset or API deactivation). |
| **Can the lost phone be killed immediately from the app on `main` today?** | **NO — COMPLETE TRAP!** `UsersPage.tsx:144-147` refuses to deactivate *any* `owner` account (`Owner အကောင့်ကို ပိတ်၍ မရပါ`), AND `admin_reset_pin` (`0030:133-140`) does **not** delete `auth.sessions`. A stolen `owner` phone stays logged in with full power until JWT/session expiry! | **YES — killed in 5 seconds.** User opens `UsersPage` → taps **ပိတ်** on the brother's `co_owner` row → `sync_profile_active_to_auth` (`0052:782-807`) immediately sets `auth.users.banned_until = '2999-12-31'` AND runs `delete from auth.sessions`. | Same trap as Option A if the 2nd owner loses their phone. |
| **What a lost `co_owner` phone still cannot touch before deactivation** | Nothing is protected (full admin access). | Cannot touch accounts/PINs, cannot unlock locked months (`0002:163`), cannot alter `app_settings` (`0002:194`), cannot change `damage_items` or record `agent_damage_charges` (`0042:169-180`), cannot write `fleet_events` / `initialize_bottle_stock` / `resolve_bottle_count` (`0053:147-156, 709, 801`), cannot close an agent with `missing > 0` (`0053:1201`), cannot archive agents (`0032:39`), cannot backdate records (`0018:22`, `0037:136`). | Only the 3rd brother's phone is bounded. |

**Key takeaway:** Under Option A, tripling the number of `owner` phones does not just triple exposure — because `owner` accounts have **zero mutual isolation** (`admin_reset_pin` + `guard_last_owner`), **one compromised brother's phone compromises all three brothers' accounts**. Under Option B, the two elder brothers' phones are fully containable in one tap.

#### 1.2 Mistake Risk on Phones ("လူဆိုတာ မှားတက်တယ် — လူ့အမှားကို စနစ်က ကာကွယ်ပေးရမယ်")

Every irreversible or system-wide admin switch in this codebase currently sits behind `app_role() = 'owner'` — and several of them currently have **zero confirmation dialogs** on phones:
- `initialize_bottle_stock` (`InventoryPage.tsx:425-427`) — one-time bootstrap, no confirm; permanently locked once any 2nd `fleet_events` row exists (`0053:270-274`).
- `resolve_bottle_count` (`InventoryPage.tsx:627-635`) — modifies factory bottle fleet, no confirm; irreversible after midnight Yangon.
- `user_roles` `+ အခန်းကဏ္ဍ ထည့်ရန်` dropdown (`UsersPage.tsx:274-290`) — immediately grants roles on `<select onChange>` with no confirm.
- `PinResetEditor` (`UsersPage.tsx:638-695`) — single input, no confirm, no current-PIN check; a typo on an owner's own row can lock them out permanently.
- `damage_items` (`DamageItemsPage.tsx:86-102`) — flipping `destroys_bottle` silently changes whether future charges deduct factory bottles.
- Unrestricted `0018` backdating (and currently unbounded future-dating, `0037:136`) on 10 tables, plus `DELETE FROM month_locks` (`HomePage.tsx:149-155`) with no reason and no notification.

The two elder brothers do not run technical administration. Putting all of those live system switches on **three phones instead of one** multiplies accidental phone-tap risk by 3× for switches they rarely or never need day-to-day. Even under **Option C2 ("all 3 owners after guardrails land")**, guardrails reduce tap mistakes — they do *not* eliminate 3× lost-phone risk or uncoordinated admin edits (e.g., one brother unlocking a month or changing `damage_items` prices while another is reconciling reports).

Meanwhile, **Option C1 (2 owners + 1 co_owner)** is the worst option: it still carries the multi-owner blast radius AND creates an unnecessary status split between the two elder brothers. Under **Option B**, both elder brothers have the exact same respectful role — **`ပူးတွဲပိုင်ရှင်` (`co_owner`)** — while the technical brother holds the single system-custodian key (`owner`).

#### 1.3 Unavailability & Lockout Risk (If the User Is Traveling, Ill, or Locked Out)

Let's test Option B honestly against two distinct unavailability scenarios:

- **Scenario 1 — Short-to-medium unavailability (user traveling, busy, or ill for a few days to 2 weeks):**
  - **What keeps running with ZERO stall (all daily business):**
    - All deliveries & bottle-only returns (`EntriesPage`), all collections & payments (`PaymentsPage`), all expenses (`ExpensesPage`), daily cash handovers (`HandoverPage`).
    - All blind physical bottle counts (`record_bottle_count`, `0053:762`) and bottle stock monitoring (`BottleStockSummaryCard`, `AgentMonitorPage`).
    - All financial reports, aging, profit/loss, collections, Data Quality, and full `audit_log` / change-history inspection (`HistoryPage`).
    - All payroll management (`salary_settings`, `bonuses`, `advances`, `pay_month`), `write_offs`, `agent_deposits`, clean agent closeouts (`missing = 0`), locking completed months (`INSERT month_locks`), and — **once `OA-10` UI bugs are fixed** — adding/editing agents (prices, deposits, credit limits, pause/resume) and replying to disputes.
  - **What genuinely stalls while the user is completely unreachable:**
    1. **Account/PIN emergencies (the only operationally urgent item):** Deactivating a fired or lost-phone staff member (`profiles.active = false`) and resetting a forgotten/locked-out staff PIN (`admin_reset_pin`).
    2. **Damage charges & factory bottle fleet writes:** Recording `agent_damage_charges`, editing `damage_items`, recording `fleet_events` (`purchase`, `factory_loss`), `resolve_bottle_count` (counts still record cleanly; only the final writeoff/surplus waits), and `finalize_closeout` when `missing > 0`. *(All of these can safely wait a few days or be noted on paper/chat and entered backdated by the user on return.)*
    3. **Backdating missed entries (`0018`), unlocking a locked month, editing `app_settings`, archiving settled agents (`hard_delete_agent`), and weekly `<BackupCard />` download.** *(None of these halt daily water delivery; a missed yesterday entry can be entered on today's date with a note, or wait for the user.)*
  - **Assessment:** The water factory **does NOT stop** under Option B during travel or illness. The only item that can feel urgent during a multi-day absence is **deactivating a staff account or resetting a forgotten staff PIN** — and even that can usually be handled by the user in 30 seconds from any phone with mobile data, without giving every brother permanent `owner` power.

- **Scenario 2 — Catastrophic unavailability (user hospitalized long-term) or sole-owner PIN lockout:**
  - Do **not** rely on everyday multi-owner phones *or* on an AI reviewer ("Muse resets DB") as your family business's continuity plan.
  - Instead, keep **one sealed physical break-glass envelope** (in the family safe / trusted home location, never on a daily phone) containing the **Supabase project owner login + short step-by-step recovery instructions** (or, if preferred later, a dedicated emergency recovery procedure documented in `docs/RESTORE-RUNBOOK.md`). Because the owner holds the Supabase project (`SPEC.md:6`), the SQL Editor (`postgres` role) is already the authoritative break-glass path (`0035_owner_only_pin_reset.sql:28-30`).

---

## 2. Guardrail Fixes Required BEFORE Creating the Brothers' Accounts vs Optional Later

### 2.1 Required BEFORE Creating the Two Brothers' `co_owner` Accounts

**A. From `OA-4` (directly governs role/owner boundaries):**
1. **Lock Option B in the database — enforce single active `owner` + protect `profiles` sensitive columns:** Block `admin_create_user(..., 'owner')` when an active owner already exists, and add a `BEFORE UPDATE` trigger on `profiles` preventing direct client edits to `username` (which would desync `auth.users.email`), `role`, and `agent_id`.
2. **Disallow `'owner'` inside `user_roles` (`CHECK (role <> 'owner')` + remove from `UsersPage` "+ Role" dropdown):** `user_roles.role = 'owner'` is never honoured by `app_role()` (`0005:16-19`), yet tricks `App.tsx:86-94` and `SettingsPage.tsx:79` into unlocking Owner UI that fails with RLS errors.
3. **Compute `admin_reset_pin`'s 6-digit PIN floor from effective roles (primary + `user_roles`):** In `0030_co_owner_create_user.sql:128`, `v_min_pin` checks only `profiles.role`. *(Note: creating the two brothers directly with primary role `co_owner` already enforces 6–12 digits at `0030:52`, so this fix prevents any future staff account promoted via `user_roles` from keeping a 4-digit PIN.)*
4. **Add confirmation before granting/revoking extra roles in `UsersPage.tsx:265-290`:** Currently `<select onChange>` immediately inserts into `user_roles` on a single phone tap/scroll.

**B. Non-`OA-4` blockers that MUST also land BEFORE handing `co_owner` accounts to the brothers (see Section 3):**
1. **Fix `OA-10` UI `co_owner` lockout bugs (`AgentsPage.tsx:65`, `DisputesPage.tsx:48`, `ReportsPage.tsx:1250`) — HARD BLOCKER:** Without this fix, the two elder brothers' `co_owner` accounts literally **cannot create/edit agents, change agent prices/deposits/credit limits, or reply to disputes in the UI**!
2. **Fix `OA-1` (`NULL <> 'owner'` bypass in `hard_delete_agent`, `initialize_bottle_stock`, `resolve_bottle_count`) — HARD BLOCKER:** Critical authorization bug (`0032:39`, `0053:709, 801`) that must be fixed before any real pilot accounts exist.
3. **Fix `OA-5` (add two-step confirmation to `CloseoutPage.tsx:554`) — STRONGLY REQUIRED before brothers use the app:** `co_owner` CAN run `finalize_closeout` when `missing = 0`, and today one accidental thumb tap on `CloseoutPage` permanently closes an agent with zero confirmation.

### 2.2 Optional / Can Follow After the Brothers' Accounts Are Active

- **`UsersPage.tsx:144` owner-deactivation mismatch (`OA-4`):** Under single-owner Option B, keeping the UI block against deactivating the sole `owner` is actually *correct* and aligned with `guard_last_owner` (`0037:147-170`) — no urgent change needed.
- **Revoking `auth.sessions` inside `admin_reset_pin` (`OA-3`) & raising Owner PIN minimum to 8 digits:** High-value hardening (land in the next security batch; note that deactivating a `co_owner` already kills `auth.sessions` immediately via `0052:797-798`).
- **Same-day `created_at`/date immutability on 6 OM tables (`OA-2`), future-date DB cap & month-unlock reason/alert (`OA-7`), backup pagination/table fixes (`OA-8`), `audit_log` `REVOKE TRUNCATE` (`OA-9`), `app_settings` validation (`OA-12`), `pay_month` bounds (`OA-13`):** Important system hardening to batch right after the pilot-blocker pack, not blockers to choosing Option B.
- **Narrowing `co_owner` vs `manager` (`OA-6`):** Currently `co_owner` and `manager` are identical in `is_owner_manager()` (`SPEC.md:11`). For two trusted co-owning brothers, full `write_offs`, payroll, and agent price-setting may be completely intended; only if you later hire a **non-family `manager`** will you need to decide whether `manager` should be narrower than `co_owner`.

---

## 3. What Is Wrong or Missing in the Prompt's Framing (Code Evidence)

Four material gaps in the question's summary change the real-world picture:

1. **`co_owner` does NOT currently get full `is_owner_manager()` powers in the UI on `main` (`af6f5b1`)!**
   The prompt states *"co_owner = full is_owner_manager() powers ... covers ... agent price/deposit/credit-limit edits."* That is true in **Postgres RLS**, but **FALSE in 3 UI pages on `main`**:
   - `src/pages/AgentsPage.tsx:65`: `const canManage = profile?.role === 'owner' || profile?.role === 'manager'` → hides add-agent, inline price/deposit/credit-limit editing, and active/pause toggles from primary `co_owner`!
   - `src/pages/DisputesPage.tsx:48`: `const canManage = profile?.role === 'owner' || profile?.role === 'manager'` → hides dispute reply/close controls from primary `co_owner`!
   - `src/pages/ReportsPage.tsx:1250`: `{(profile?.role === 'owner' || profile?.role === 'manager') && <MonthLockSection />}` → hides Month Lock on ReportsPage from primary `co_owner` (though `HomePage.tsx:1057-1085` shows it).
   Handing the brothers `co_owner` accounts without fixing those 3 lines first would give them a visibly broken app on Day 1.

2. **Six Owner-only powers were omitted from the prompt's bullet list** — and two of them directly affect the "user unavailable" analysis:
   - **Deactivating a fired/lost-phone staff account (`profiles_update`, `0002:37`)** — `co_owner` cannot disable a staff login in an emergency.
   - **Backdating new records (`0018_owner_backdate_exception.sql:13-24`, `0037:136`)** — `co_owner` is explicitly excluded from `guard_insert_today()`'s Owner bypass across all 8 date-guarded tables.
   - **Factory bottle fleet events (`fleet_events_insert`/`delete`, `0053:147-156`)** — logging `purchase` or `factory_loss` is Owner-only.
   - **Backup UI (`HomePage.tsx:1083`)** — not just `last_backup_at` stamping; the entire `<BackupCard />` (full JSON backup AND monthly accountant Excel/CSV) is hidden from `co_owner`.
   - **`app_settings` writes (`0002:194-197`)** and **`login_logs` read (`0002:184-185`)** are Owner-only.

3. **Option A has an acute "un-killable lost owner phone" trap on `main` that the prompt did not mention:**
   Because `UsersPage.tsx:144-147` hard-blocks deactivating *any* `owner` account AND `admin_reset_pin` (`0030:133-140`) does **not** delete `auth.sessions`, under Option A **there is no way in the app to terminate a stolen brother's `owner` phone session**. Under Option B, tapping **ပိတ်** on a brother's `co_owner` account kills `auth.sessions` and bans the account immediately (`0052:782-807`).

4. **"Recovery is a direct DB reset by Muse" is NOT a safe continuity assumption for a family business:**
   Per `SPEC.md:6` and `AGENTS.md`, the Supabase project belongs to the owner, and an AI reviewer is neither a permanent on-call custodian nor allowed to touch live DB without explicit owner approval. True continuity for sole-owner Option B is an **offline sealed recovery sheet** for the family's own Supabase project login (SQL Editor as `postgres`, `0035:28-30`), not relying on Muse and not putting live admin switches on 3 daily phones.

---

## 4. Plain-Language Note to Tell Your Two Elder Brothers (One Paragraph)

> အစ်ကိုတို့နှစ်ယောက်ရဲ့ အကောင့်တွေကို **ပူးတွဲပိုင်ရှင် (Co-owner)** အနေနဲ့ အတူတူ ဖွင့်ပေးထားပါတယ် — စက်ရုံရဲ့ နေ့စဉ်အလုပ်အားလုံး (ရေပို့မှတ်တမ်း၊ ငွေကောက်၊ အသုံးစရိတ်၊ ဝန်ထမ်းငွေလွှဲအပ်၊ လစာ၊ ကိုယ်စားလှယ် ဖုန်းနံပါတ်နဲ့ ဈေးနှုန်း/အပေါင် ပြင်တာ၊ ဗူးရေတွက်တာ၊ အစီရင်ခံစာနဲ့ ကျသင့်ငွေ စာရင်းအားလုံး၊ ပြောင်းလဲမှုမှတ်တမ်းအားလုံး) ကို အစ်ကိုတို့အပြည့်အဝ ကြည့်နိုင်၊ လုပ်နိုင်ပါတယ်၊ ဘာစာရင်းမှ ဖုံးထားတာ မရှိပါဘူး။ စနစ်အတွင်းက မှားနှိပ်မိရင် ပြန်ပြင်လို့မရတဲ့ နည်းပညာပိုင်းဆိုင်ရာ ခလုတ်တချို့ (အကောင့်အသစ်ဖွင့်တာနဲ့ PIN ပြန်ချတာ၊ ပိတ်ပြီးသားလကို ပြန်ဖွင့်တာ၊ ရက်စွဲနောက်ပြန်ထည့်တာ၊ ပျက်စီးမှုဈေးနှုန်းနဲ့ စက်ရုံဗူးစာရင်းအကြီးစားညှိတာ၊ ပျောက်ဗူးပါတဲ့ စာရင်းပိတ်တာနဲ့ Backup ထုတ်တာ) ကိုပဲ ဖုန်းပျောက်ရင်ဖြစ်ဖြစ် လက်မှားနှိပ်မိရင်ဖြစ်ဖြစ် စာရင်းမပျက်အောင် ညီလေးရဲ့ စနစ်ထိန်းအကောင့်တစ်ခုတည်းမှာပဲ စုထားလိုက်တာပါ — အဲဒါတွေလိုလာရင် ပြောလိုက်တာနဲ့ ညီလေးဘက်က ချက်ချင်းလုပ်ပေးပါမယ်၊ ပြီးတော့ ညီလေး ဘာပဲပြင်ပြင် ပြောင်းလဲမှုမှတ်တမ်းထဲမှာ အစ်ကိုတို့ အချိန်မရွေး ဝင်စစ်လို့ရနေပါတယ်။
