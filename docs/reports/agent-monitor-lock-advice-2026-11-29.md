# Final Lock Advice — Agent Monitor v1 Build Spec

- **Date:** 2026-11-29
- **Branch:** `docs/agent-monitor-lock-advice-2026-11-29` (from `origin/main @ 85205c7`, migrations `0001`–`0055` live)
- **Type:** Final pre-spec decision advice only — **no code, no migration, no PR**
- **Basis:** Verified fixed-simulator re-run results (`Min3Avg × 1.30`, non-recursive drift-clean buckets, B1, B2, C1, C2 + Muse's `S_drift` 2-week Red addition).

---

## Decisive Recommendations (4 Answers for the Owner)

| Question | Recommendation | Why |
|---|---|---|
| **Q1. Muse's `S_drift` 2-week Red addition** | **ACCEPT** | Cuts honest mature RED weeks **7.4×** (`5.2% → 0.7%`, 9/1278) and total mature non-green **`10.0% → 6.0%`**, with zero loss on final-date leakers and only +7d drift-Red latency. Also unifies Red rules across both circulation signals. |
| **Q2. Lock v1 build spec now?** | **YES — LOCK NOW** | Nothing material remains untested. Complete parameter table + 4 pinned implementation edge cases are locked in Section 2 below so Muse can draft the Antigravity build prompt directly. |
| **Q3. Re-seed live test DB with fixed generator?** | **YES — BEFORE THE v1 BUILD** | Takes minutes, changes zero code, and ensures the owner reviews the new `/agent-monitor` cards on real, bug-free numbers (e.g., A15 `held = 248`, not buggy `125`) matching the verified simulation 1-to-1. |
| **Q4. UI details (Inventory link, footer, cap chip, nav title)** | **APPROVE DEFAULTS IN ONE NOD** | All defaults are clean and safe (listed in Section 4); no further design round needed. |

---

## Question 1 — Muse's Proposed Addition (`S_drift` 2-Week Red Rule)

**Verdict: ACCEPT unconditionally for v1.**

1. **Massive false-Red reduction:** Honest mature RED weeks drop from **`5.2%` (66/1278) → `0.7%` (9/1278)**, and total mature honest non-green drops from **`10.0% → 6.0%`** (Yellow `3.8%`, Red `0.7%`), landing squarely inside our `< 10%` target.
2. **Negligible cost:** A fast heavy leak's drift-driven Red appears at most **+7 days later** (its `S_float` and `S_quiet` paths are untouched, and every final-date leaker — A13 `RED 1`, A17 `RED 2`, A16 `RED`, A14 `YELLOW 60` — stays identically caught).
3. **Rule symmetry:** Both circulation scores (`S_drift` and `S_float`) now share the exact same Red confirmation rule (**2 consecutive weekly evaluations `< 55`**), while only `S_quiet` (objective 15–21 day silence) fires Red immediately.
4. **Known edge acknowledged:** A15 (82-bottle frozen leak, `+~33%` excess float, raw `76`) sits at the single-agent cushion boundary (Yellow in some weeks, Green on final date under C2). Accepted for v1; **v1.1 peer-median ($N \ge 5$)** is the clean separator once real operations scale.

---

## Question 2 — LOCK v1 Build Spec Now (Authoritative Final Parameter Table)

**Verdict: YES — LOCK NOW.** All algorithmic trade-offs are empirically validated. Below is the complete, self-contained v1 specification table plus **4 small implementation edge cases pinned explicitly** so the builder does not need to guess.

### 2.1 Final Locked Parameter Table (v1)

| Area | Locked v1 Rule |
|---|---|
| **Canonical Held $H(a, d)$** | Cumulative through Yangon date $d$: `SUM(daily_entries.delivered_qty - returned_qty) - SUM(agent_damage_charges.qty WHERE destroys_bottle) - SUM(agent_settlements.returned_bottles + missing_bottles) - SUM(-fleet_events.qty WHERE kind = 'agent_loss_waived')`. At $d = T$ (`todayYangon`), equals `public.agent_held(a)`. |
| **7-Day Rolling Floor $H_{\text{floor}}(a, d)$** | `MIN(H(a, k))` for $k \in [\max(\text{first\_entry\_date}(a),\; d - 6),\; d]$. Undefined before `first_entry_date(a) + 6`. |
| **Opening-Period Exclusion** | Exclude **Days 1–14** (`first_entry_date` through `first_entry_date + 13`) from all `D_28` / `S_drift` / `Min3Avg` flow & baseline windows (keep inside cumulative $H(a, d)$ so `held` stays canonical). |
| **3 Staging Milestones (per agent)** | **Days 0–13:** Grey factual card only (`—`). **Day 14+:** `S_quiet` active (veto-only). **Day 42+:** `S_drift` active. **Day 98+:** `S_float` active (requires `>= 2` completed clean 28-day buckets post-Day-14). |
| **`S_drift` (Active Slow Leak)** | Active when tenure `>= Day 42` AND `D_28 >= 100` AND `>= 4` delivery days in `(T-28, T]`. Require **both**: (1) materiality `ΔH_floor_28 >= max(20, round(0.03 × D_28))`, (2) **2-fortnight climb** `H_floor(T) > H_floor(T-14) > H_floor(T-28)`, and (3) **14-day pace growth guard**: if `d_bar_14(T) > 0` and `d_bar_14(T-28) > 0` and `(H_floor(T)/d_bar_14(T)) < 1.15 × (H_floor(T-28)/d_bar_14(T-28))` → `S_drift = 100` (also `100` if `d_bar_14(T-28) = 0` and `d_bar_14(T) > 0`). Otherwise `rate = ΔH_floor_28 / D_28`; if `rate <= 0.015` → `100`, else `clamp_0_100(round(100 - 10 × (100 × rate - 1.5)))`. |
| **`S_float` (Frozen / Stuck / Collapsed)** | Active when tenure `>= Day 98` AND `H_floor(T) >= 20` (**NOT gated by `D_28 < 100`**!). Non-recursive clean buckets: fixed non-overlapping 28-day buckets starting at `first_entry_date + 14` with `D_28 >= 100`, `>= 4` delivery days, `H_floor >= 20`, and local `S_drift(bucket) >= 80`. `Min3Avg` = average of lowest `min(3, clean_count)` bucket `FloatDays`. `H_expected = (1.30 × Min3Avg) × (D_28 / 28)`. Raw `S_float = 100` if `H_floor(T) <= H_expected`, else `clamp_0_100(round(100 × H_expected / H_floor(T)))`. |
| **Active-Drain Protection (`S_float`)** | **C1 Fast drain:** If `H_floor(T) <= 0.90 × H_floor(T-14)` AND `R_14 > D_14` → `S_float = 100` (Green, `"ဗူးခွံ ပြန်ဝင်နေဆဲ"`). **Mild drain:** If `0.90 < H_floor(T)/H_floor(T-14) < 1.00` → `S_float = max(60, S_float_raw)` (Yellow cap). **Flat/rising:** full raw `S_float`. |
| **New-Agent Cap (`S_float`, B2)** | While `clean_count < 4` (2 or 3 buckets): cap `S_float = max(55, S_float_raw)` (Yellow max), **except collapse override:** if `S_float_raw < 25` for 2 consecutive weekly evals (`T` and `T-7`), allow full Red. |
| **`S_quiet` (Silent Holder — Veto Only)** | Active Day 14+ when `agent_held(a) >= 20`. `gap_base = max(5, coalesce(median_return_gap_90d, 5))`; `days_quiet = T - coalesce(last_return_date, first_entry_date)`. Discrete steps: `days_quiet < ceil(1.5 × gap_base)` → `100`; `< 3 × gap_base` → `65` (Yellow); `>= 3 × gap_base` → `40` (Red, **immediate**). **Veto-only invariant:** `S_quiet = 100` can **NEVER** produce GREEN when both `S_drift` and `S_float` are inactive. |
| **Weekly Confirmation / Smoothing** | Evaluate at `T`, `T - 7`, `T - 14` on the fly inside the RPC: **RED (`< 55`)** requires 2 consecutive weeks `< 55` (`T` and `T-7`) for `S_drift` AND `S_float` (immediate for `S_quiet`); single-week `< 55` demotes to Yellow if `T-7 < 80`, else Green. **YELLOW (`55–79`)** requires 2 consecutive weeks `< 80` for `S_drift`, and **3 consecutive weeks `< 80`** (`T`, `T-7`, `T-14`) for `S_float` (immediate for `S_quiet`). |
| **Colour Bands & Display Clamping** | **🔴 RED:** `0–54%` (`အမြန်စစ်ဆေးရန်`). **🟡 YELLOW:** `55–79%` (`စောင့်ကြည့်ရန်`). **🟢 GREEN:** `80–100%` (`ပုံမှန်`). **⚪ GREY:** `—` (`စုဆောင်းနေဆဲ` / `ပို့အားနည်း`). **Display invariant (pinned):** when smoothing suppresses a single-week dip to Green, clamp that sub-score's effective value to `>= 80` (or `100`); when a single-week `< 55` is demoted to Yellow, clamp effective value to `55`. Never render a contradictory colour/number (e.g., never `"🟢 49%"`). |
| **Headline & Sort Order** | If neither `S_drift` nor `S_float` is active: show `S_quiet` if `< 80`, else **GREY (`—`)**. Otherwise `BottleHealth% = min(effective S_drift, effective S_float, S_quiet)`. Card sort: **RED (lowest `%` first) → YELLOW (lowest `%` first) → GREY → GREEN (lowest `%` first)**. |
| **Scope, Security & RPC** | **Migration `0056_agent_monitor.sql`** (+ `apply_all.sql`): **zero new tables, zero triggers, zero cron edits.** One read-only RPC `agent_bottle_monitor()` (`STABLE`, `SECURITY DEFINER`, `set search_path = public`, gated by `is_owner_manager()`, revoked from `public, anon`, granted to `authenticated`) returning per-agent metrics + embedded 4-week breakdown `weeks jsonb` (instant expand on phone, 0 extra round-trips) + `paused_holding` list (or read existing `bottle_stock_summary()`). Route `/agent-monitor` in `src/App.tsx` for `roles: ['owner', 'manager']` only. All new Burmese strings added to `src/lib/i18nDict.ts` in the same commit. |

### 2.2 Four Subtle Builder Edge Cases Pinned Above (No Ambiguity Left)
1. **Score-colour display clamping:** Prevents smoothed cards from ever showing `"🟢 49%"` or `"🟡 42%"`.
2. **`S_quiet` fallback when `< 2` returns in 90d or zero returns ever:** `median_return_gap_90d` defaults to `5`; `last_return_date` defaults to `first_entry_date`.
3. **Zero-division guard in `d_bar_14` growth check:** Explicit handling when `d_bar_14(T) = 0` (do not suppress `S_drift`) vs `d_bar_14(T-28) = 0` & `d_bar_14(T) > 0` (agent restarting — suppress `S_drift`).
4. **Embedded 4-week JSONB array in one RPC:** Keeps phone tap-to-expand instant without N+1 RPC calls.

*(Deferred cleanly to v1.1 — NOT in v1 build spec: peer-median seasonal adjustment at $N \ge 5$, Sunday 7:00 PM digest 1-line rollup, any snooze/dismiss state.)*

---

## Question 3 — Re-Seed Live Test DB Before or After the v1 Build?

**Verdict: RE-SEED BEFORE THE v1 BUILD** (with the owner's explicit live-DB approval to Muse).

1. **Honest visual review during PR preview:** When the v1 PR deploys a Cloudflare Preview against the live test DB, the owner will tap through all 20 agent cards on his phone. Having the fixed dataset already live means code 17 (`A15`) shows the real `held = 248` (not buggy `125`), and A13/A17/A16/A14/A19 match the verified scoreboard 1-to-1 with zero mental disclaimers.
2. **Minutes of effort, zero code risk:** All live data is confirmed test data slated for a full wipe before production launch, and re-seeding touches no migrations or application code.
3. **Order of operations:** Owner approves Muse's re-seed → Muse re-seeds fixed 2-year test data → Muse sends the locked v1 build prompt → Builder implements `0056_agent_monitor.sql` + `/agent-monitor` on a feature branch & PR.

---

## Question 4 — Remaining UI Defaults (Approve in One Nod)

All four defaults below are safe to carry straight into the v1 build spec unless the owner asks to rename anything:

1. **Nav & page title:** Nav label **`ဗူးစောင့်ကြည့်`** (compact for phone nav, placed right below `ဗူးလက်ကျန်` `/inventory`, Owner/Manager only); page header **`ကိုယ်စားလှယ် ဗူးစောင့်ကြည့်ရန်`**; route **`/agent-monitor`**.
2. **`InventoryPage` bridge link:** One compact tap-through row inside/below the `ကိုယ်စားလှယ်များလက်ထဲ` card: `"ကိုယ်စားလှယ် ဗူးစောင့်ကြည့်ရန် →"` with `🔴 N · 🟡 M` count pills shown only when `> 0`.
3. **Deposit-cap capacity chip (`>= 90%`):** Separate neutral/amber pill outside `BottleHealth%` whenever `dep_bottles > 0` and `held / dep_bottles >= 0.90` — **`အပေါင်ပြည့်နေ (X/Y)`** at `>= 100%`, **`အပေါင်နီးနေ (X/Y)`** at `90–99%`.
4. **Paused-agent footer:** Collapsed footer at the bottom of `/agent-monitor` listing paused unclosed agents with `held > 0` (`active = false AND closed_at IS NULL`), rendered only when count `> 0`.
5. **No badges on `AgentsPage` or `CollectionsPage`:** Keeps `/agent-monitor` the single monitoring hub (zero duplication; `AgentDetailPage` remains the drill-down target via `အသေးစိတ်ကြည့်ရန် →` and `ဖုန်းခေါ်မည်` uses `agent_contacts` under SPEC Rule 2).

*(UNVERIFIED note: Real production delivery noise and route cycles after the eventual full wipe may be cleaner or different from the synthetic 20-agent simulation; v1 ships advisory-only with zero alerts so real behavior can be observed calmly before enabling v1.1 Sunday digest / peer-median.)*
