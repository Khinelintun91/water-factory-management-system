# Independent System-Design Advice — Agent Monitor Simulation Findings

- **Date:** 2026-11-29
- **Branch:** `docs/agent-monitor-sim-advice-2026-11-29` (from `origin/main @ 85205c7`, migrations `0001`–`0055` live)
- **Type:** Independent design advice only — **no code, no migration, no PR**
- **Input:** Results of Muse's deterministic 2-year simulation (20 agents, 6 staff, `2024-12-01` → `2026-11-29`, 13,492 entries, 10,404 payments, 637 damage charges) evaluating our prior design + 7-item delta (`docs/reports/agent-monitor-design-review-2026-11-29.md`).

---

## Executive Takeaway

The simulation validated the core architecture (**0 false accusations at final date across all 12 honest agents + 2.6× grower A18 + seasonal pauser A20 + new agent A19**, while catching **A14**, **A17**, **A16**, and catching **A13 early in Jun 2025**) — and exposed **three genuine design flaws** that must be fixed before writing a build spec:

1. **Finding 1 (A13 escaped as GREEN 100):** Two compounding design bugs: (a) `S_quiet = 100` was allowed to produce **GREEN** when `S_drift` and `S_float` were gated off, and (b) `D_28 < 100` wrongly shut off **`S_float`** even though `D_28` sits in `S_float`'s **numerator**, not its denominator. **Fix both — no 4th sub-score needed:** A13 immediately scores **`~4% RED`** instead of `GREEN 100`.
2. **Finding 2 (A15 frozen leak GREEN 100):** **BOTH** a real design hole (**P25 baseline poisoning**: 18 months of non-Red post-leak windows outvoted 2–3 clean pre-leak windows, dragging `P25` from `3.79` up to `4.81`) **AND** a likely simulation accounting quirk (`H_floor = 111` with `84` lost leaves only `27` working bottles = `1.13 days` at `23.8/day`, incompatible with a `3–7 day` pipeline — `UNVERIFIED` without simulator source). Fix the real hole by replacing `P25` with **`Min3Avg`** (average of the lowest 3 clean non-overlapping 28-day windows) plus a `1.10×` seasonal cushion.
3. **Finding 3 (33% brief Yellows among honest agents):** Driven by `S_drift` during Feb–Apr and Oct–Nov ramps because `D_28` lags sharp sales ramps and Yellow required only 1 weekly trigger. Fix by switching `S_drift`'s growth guard to **14-day pace (`d_bar_14`)** and requiring **2 consecutive weekly evaluations** before displaying Yellow.

---

## 1. Finding 1 — Volume-Collapsed, Cap-Saturated Agent (A13) Escaping as GREEN 100

### Root-Cause Diagnosis: Two Distinct Bugs (Not a Missing 4th Signal)

A13 lost `382` bottles, collapsed from `D_28 = 688 → 206 → 89 → 72`, and sat at `held = 349 / 400` (`87%` of deposit). Turning him **GREEN 100** violated the owner's #1 rule (*never show false reassurance*). Two exact bugs caused it:

1. **Bug 1 — `S_quiet = 100` was allowed to manufacture GREEN:**
   When `D_28 < 100` switched `S_drift` and `S_float` off, `min(active sub-scores)` became `min(S_quiet) = 100%` → **GREEN 100**. Returning 2–3 bottles last week only proves *"the agent is not completely silent"* — it can **never** prove *"bottle circulation is healthy"*.
   - **Hard Invariant:** `S_quiet` is a **downgrade / veto signal only**. It may turn a card Yellow or Red, but **can NEVER produce GREEN**. Whenever both circulation signals (`S_drift` and `S_float`) are inactive, the best possible state is **GREY (`—`)**, never GREEN.

2. **Bug 2 — Putting the `D_28 < 100` low-volume gate on `S_float` was mathematically backwards:**
   Look at the actual algebra of `S_float`:
   $$S_{\text{float}} = \text{clamp}_{0..100}\!\left(\text{round}\!\left(100 \times \frac{\text{FloatDays}_{\text{base}} \times (D_{28} / 28)}{H_{\text{floor}}(T)}\right)\right)$$
   - Notice where `D_28` lives: in the **NUMERATOR**, NOT the denominator! The denominator is `H_floor(T)`, which for A13 is **`349` bottles** (huge and rock-solid!).
   - `D_28 < 100` makes sense for **`S_drift`** (which divides by `D_28`), **NOT** for `S_float` when an agent is holding `>= 20` bottles!
   - Re-run A13 at `D_28 = 72` (`2.57/day`), `H_floor = 349`, assuming a normal `FloatDays_base ≈ 5.5` days:
     - `H_expected = 5.5 × (72 / 28) = 14.1` bottles.
     - **`S_float = round(100 × 14.1 / 349) = 4%` → SCREAMING RED (`~335` bottles stuck)!**
   - Now verify **A20 (honest seasonal pauser)** under the exact same rule (no `D_28 < 100` gate on `S_float`):
     - A20 drains returns *first* before pausing: while draining (`H_floor(T) < H_floor(T - 14)`), the active-drain cap prevents Red; once drained below `H_floor < 20`, `S_float` passes cleanly (or card goes **Grey** because `D_28 < 100` AND `H_floor < 20`: dormant with virtually zero bottles!).
     - Conversely, if an agent "pauses" while still holding `200` bottles and stops draining, `S_float` drops to `0%` → **RED** (exactly what the owner wants!).

### Should Deposit-Cap Saturation or Volume-Collapse Become a 4th Sub-Score?

**Verdict: NO — keep deposit-cap proximity as a factual chip, and do NOT add a 4th sub-score.**
- **Why no "volume-collapse" 4th score is needed:** Once you stop disabling `S_float` at `D_28 < 100`, **`S_float` IS the exact physical detector for "volume collapsed while held stayed high"** — when `D_28` falls 90% and `H_floor` stays pinned at `349`, `S_float` naturally drops to `4% RED`! Meanwhile, if an honest agent's volume drops 90% and they return their bottles (`H_floor` also drops 90%), `S_float` stays `100%` (no false alarm on honest downsizing!).
- **Why deposit-cap proximity (`>= 90%`) stays a factual chip (`အပေါင်ပြည့်နေ`), not a leak score:** An honest agent rotating `200/200` at normal volume (`D_28 = 950`) is utilizing his deposit, not leaking. Keeping the capacity chip separate avoids falsely condemning honest full-utilization agents while still flagging capacity risk prominently.
- **One narrow edge case (Days 42–97, before `S_float` activates):** If an agent collapses to `D_28 < 100` *before* `S_float` activates while still holding `>= 20` bottles, **Bug 1's fix** guarantees the card shows **GREY (`—`, `"ပို့အားနည်းနေ · ကိုင်ထား X ဗူး"`)** plus the factual capacity chip — **never GREEN 100**.

---

## 2. Finding 2 — A15 Frozen Leak (`lost 84`, Permanent Pace Drop to 62%): Artefact or Real Hole?

### Verdict: **BOTH** — One Proven Real Design Hole (P25 Baseline Poisoning) + One Likely Simulator Discrepancy (`UNVERIFIED`)

#### Part A — The Arithmetic Check (Flagged `UNVERIFIED` for Muse to Inspect in Simulator Code)
Check the exact numbers reported for A15 at `2026-11-29`:
- `H_floor = 111` bottles and `FloatDays = 4.67` days → current pace `d_bar_28 = 111 / 4.67 = 23.8 bottles/day`.
- If **`84` permanently lost bottles** are still sitting inside `H_floor = 111`, then A15's **real working bottle pool** is only:
  $$111 - 84 = \mathbf{27\text{ bottles}} \implies \frac{27}{23.8} = \mathbf{1.13\text{ days of real working float}}$$
- **That is mathematically impossible for a `3–7 day` pipeline** (even at the minimum `3.0` day cycle plus `45–85%` daily return fraction, `23.8/day` requires at least **`~85–95` real working bottles**, so `H_floor` with `84` lost bottles would be **`~169–179`**, giving `FloatDays ≈ 7.1–7.5` — NOT `4.67`!).
- **Why does `111` sit only `~21` bottles above `min = 3.79` (`3.79 × 23.8 = 90`) instead of `~84` bottles above?**
  - **Hypothesis (UNVERIFIED without simulator source):** In the real factory, if an agent genuinely loses 84 bottles, those 84 bottles are *additive* to working float, so **a permanent pace drop makes a frozen leak MORE visible, not less** (because working float shrinks by `0.62×` while the `84` lost bottles stay `1.0×`!). In the simulation, either (i) `agent_damage_charges` (~5% of return days × 1–3 bottles over 2 years ≈ ~60–70 bottles!) reduced `agent_held` without shrinking the simulator's returnable pool by the same amount, OR (ii) A15's recorded `84` "leaked" bottles were partially offset by damage charges or opening-lump drain. Muse should inspect `A15`'s exact `working_pool` vs `agent_held` at `2026-11-29` to confirm whether `84` bottles are truly still unaccounted for in `held = 111`.

#### Part B — The Proven REAL Design Hole: **P25 Baseline Poisoning!**
Even setting the simulator arithmetic aside, Muse's numbers **prove a real, fatal bug in our P25 baseline**:
- Look at A15's own metrics: **`min = 3.79`**, **`P25 = 4.81`** (`+27%` higher than his clean pre-leak cycle!).
- **Why did `P25` drift from `3.79` up to `4.81`?**
  - A15 was honest for only **~2–3 clean 28-day windows** (`Dec 2024 – Feb 2025`, `FloatDays ≈ 3.79`) before leaking in Mar–May 2025.
  - Then A15 ran **18+ months (~19 windows)** post-leak!
  - Because our rule only excluded **Red** windows from the baseline pool, **every non-Red post-leak window (`4.67–6.5`) entered the pool**. With `~20` non-Red windows total, `P25` (the 5th lowest window) marched completely past the 2–3 clean windows (`3.79`) straight into the post-leak windows (`4.81`)!
  - **This happens in the real world too:** any agent who works honestly for 2–4 months, suffers a moderate Yellow-level leak that goes unaddressed for a year, will see those Yellow/borderline-Green months become `> 75%` of history and **drag P25 upward until the leak looks Green**.

#### The Fix & Its Honest False-Positive Cost
- **Do NOT use raw `min` (single best-ever window):** One freak hot-season holiday crunch or bottle-sweep month creates a low outlier (e.g. `2.9` vs normal `4.2`) that permanently brands an honest agent Yellow.
- **DO replace `P25` with `Min3Avg` (average of the lowest 3 clean non-overlapping 28-day windows across all history post-Day-14, excluding any window flagged Yellow or Red at evaluation time)** — plus a **`1.10×` seasonal cushion** when peer-median is off ($N < 5$):
  $$H_{\text{expected}}(T) = \big(1.10 \times \text{Min3Avg}(a)\big) \times \frac{D_{28}}{28}$$
- **Why `Min3Avg` wins:**
  - **Immune to long-term poisoning:** Even after 5 years of an unaddressed leak, an agent's 3 cleanest historical months never get outvoted by polluted later years (so A15's anchor stays at `~3.85`, never drifting to `4.81`!).
  - **Immune to 1-month flukes:** Requires 3 separate non-overlapping months to establish a fast baseline.
  - **Honest false-positive cost:** Because `Min3Avg` naturally selects an agent's **hot-season** months (when cycle is `1.0×`), during peak **rainy season** (when Muse's simulation stretches cycle to `1.30×`), an honest agent without peer-median normalization sees `1.10 / 1.30 = 85%` (**still GREEN!** — and even a `1.45×` rainy slowdown gives `76%` mild Yellow, **never Red**). Meanwhile, a real frozen leak at `2.0×–2.5×` baseline scores **`44%–55%` RED**!
  - *(Note: Once $N \ge 5$ active agents exist in v1.1, peer-median adjustment replaces the fixed `1.10×` cushion and handles rainy-season `1.3×` shifts with zero Yellow bleed.)*
  - *(Check the alternative suggested in the prompt — "absolute floor never returned to historical low": **REJECT**. An honest grower like A18 whose volume grew `2.6×` legitimately never returns to their old absolute bottle floor; `Min3Avg` of `FloatDays` scales cleanly with volume while resisting poisoning.)*

---

## 3. Finding 3 — Cutting the 33% Honest Brief-Yellow Rate Without Weakening Leak Detection

### Root Cause
Muse pinpointed the exact culprit: **brief Yellows from `S_drift` during the Feb–Apr hot-season ramp (`1.0× → 1.55×`) and Oct–Nov post-monsoon recovery (`0.78× → 1.0×`)**. Two specific mechanics caused it:
1. **`D_28` trailing-window lag inside `S_drift`'s growth guard:** During a 4-week ramp, `H_floor(T)` reflects Week 4's high volume while `D_28 / 28` averages Weeks 1–4 (lower). Combined with `45–85%` daily return noise, `FloatDays(T) / FloatDays(T - 28)` temporarily jumps `1.18×–1.28×`, piercing the `1.15×` growth guard even for honest agents.
2. **No persistence gate on Yellow:** We required 2-fortnight climb (`H_floor(T) > H_floor(T-14) > H_floor(T-28)`) only for **Red**, letting a single noisy week flash **Yellow** and immediately disappear the next week.

### Recommended Two-Part Fix (Ranked by Impact)

1. **Fix 3A (Biggest win, zero latency cost) — Switch `S_drift`'s growth guard to 14-day pace (`d_bar_14`):**
   - Compare recent float-to-recent-pace:
     $$\text{GuardRatio} = \frac{H_{\text{floor}}(T) / (D_{14}(T) / 14)}{H_{\text{floor}}(T - 28) / (D_{14}(T - 28) / 14)}$$
   - If `GuardRatio < 1.15`, suppress `S_drift` (`100%`).
   - **Why it works without weakening leak detection:** During a Feb–Apr or Oct–Nov sales ramp, `H_floor(T)` and `D_14(T)` rise *together* in sync (`GuardRatio ≈ 1.00–1.05` → suppressed!). During a real leak, `H_floor(T)` rises while `D_14(T)` stays flat (`GuardRatio` rises cleanly above `1.15` → caught!).

2. **Fix 3B (Eliminates 1-week noise blips, only +7 days Yellow latency) — Require 2 consecutive weekly evaluations for Yellow (and 2-fortnight climb for ALL `S_drift` penalties):**
   - Apply `H_floor(T) > H_floor(T - 14) > H_floor(T - 28)` (two rising fortnights, not just one bumpy fortnight!) as a precondition for **any** `S_drift` Yellow/Red penalty, **AND** require **2 consecutive weekly evaluations `< 80%`** (i.e., both `T` and `T - 7` evaluate `< 80%`) before turning the card Yellow (while allowing an extreme Red `< 55%` on `S_quiet` or `S_float` to show immediately).
   - **Cost vs. Benefit:** Adds at most **7 days** to a Yellow warning on a multi-month leak, while cutting transient 1-week seasonal/return-jitter Yellows across honest agents dramatically (target: `< 5–8%` mature-period non-green rate instead of `33%` — `UNVERIFIED` until re-simulated by Muse).

*(Note: In a 20-agent fleet, turning on peer-median normalization when $N \ge 5$ will reduce seasonal transition Yellows even further — see Section 4.)*

---

## 4. Whole-Design Audit — What to Simplify, Change, or Drop Before the v1 Build Spec

Looking at the 2-year simulation results with fresh eyes, one pattern jumps off the page:
- **Who actually caught A13 (early), A14 (small 2.5% leak), and A17 (cap-pinned leak)?** **`S_float` caught ALL THREE.**
- **Who caught A16 (quiet holder)?** **`S_quiet`.**
- **Who caused almost all 33% honest-agent brief Yellows?** **`S_drift`.**

That tells us clearly what was **over-engineered** and how to make the v1 spec much leaner and tougher:

1. **Simplify Staging from 4 Tiers down to 3 Clean Tiers (DROP Day-70 provisional `S_float`):**
   - Having `Day 14 / Day 42 / Day 70 provisional / Day 98 full` is over-engineered.
   - Clean 3-tier staging:
     - **Days 0–13:** Grey factual card only (`held`, deposit bar/chip, since-start totals, days since return).
     - **Day 14+:** `S_quiet` active (veto-only: can flag Yellow/Red, NEVER Green).
     - **Day 42+:** `S_drift` active (clean post-Day-14 window).
     - **Day 98+:** `S_float` active (anchored to **`Min3Avg`** once 2–3 clean 28-day windows exist — wait: at Day 98 there are **3** clean 28-day windows: Days 15–42, 43–70, 71–98! Actually `Day 98` has 2 *prior* clean windows `[15..42]` and `[43..70]`; `Day 126` has 3 prior clean windows. Using `avg of lowest min(3, available)` starting at **Day 98** needs zero provisional tier!).
2. **Keep `S_drift`, but make it strictly a "fast heavy-leak detector" (calm, not hair-trigger):**
   - `S_float` already catches every slow 2–3% leak reliably over 2–4 months. `S_drift`'s ONLY job is catching a **fast/heavy leak (`>= 4–6%/month`) in 4 weeks** before it accumulates for 3 months.
   - Making `S_drift` require **2 rising fortnights + `d_bar_14` growth guard (`1.15×`) + 2-consecutive-week Yellow confirmation** aligns it cleanly with that job and stops it from harassing honest agents during seasonal ramps.
3. **Keep `S_quiet` simple & discrete (`100 / 65 / 40`) — and enforce the Veto-Only Invariant:**
   - Never let `S_quiet = 100` render GREEN if neither `S_drift` nor `S_float` ran.
4. **Re-evaluate Peer-Median (`N >= 5`) timing:**
   - Still **defer from v1** while the live factory has only 2 real agents (or once wiped and restarted with a small agent count), because `N < 5` keeps it dormant anyway. Keep the hook clean in design docs for v1.1 once the real fleet reaches `>= 5` active agents.
5. **Keep Sunday 7:00 PM digest edit deferred to v1.1** until the owner confirms the live `/agent-monitor` page feels right.

---

## 5. Updated Staging & Threshold Spec Table (Delta After Simulation)

| Component | Previous Pre-Spec Delta | Updated Recommendation (Post-Simulation) | Reason |
|---|---|---|---|
| **Headline Rule (`BottleHealth%`)** | `min(active sub-scores)` | `min(active circulation scores: S_drift, S_float)` **then vetoed by `S_quiet`**. If **both** `S_drift` and `S_float` are inactive → **GREY (`—`)** (or Yellow/Red if `S_quiet` trips), **NEVER GREEN**. | Fixes **Finding 1** (`S_quiet = 100` cannot fabricate Green). |
| **Low-Volume Gate (`D_28 < 100` or `< 4` delivery days)** | Shut off BOTH `S_drift` AND `S_float` | Shut off **`S_drift` ONLY**. Keep **`S_float` ACTIVE** whenever `H_floor >= 20` and tenure `>= Day 98`! (If `D_28 < 100` AND `H_floor < 20` → **GREY dormant**.) | Fixes **Finding 1**: A13 (`D_28 = 72`, `H_floor = 349`) drops from fake `GREEN 100` to **`~4% RED`**, while honest pauser A20 stays safe via active-drain & `H_floor < 20`. |
| **`S_float` Baseline** | Own-history **P25** (excluding Red windows) | **`Min3Avg`**: average of the lowest `min(3, count)` clean non-overlapping 28-day windows post-Day-14 (excluding Yellow & Red windows), × **`1.10` seasonal cushion** (when $N < 5$ / peer-median off). | Fixes **Finding 2** (prevents 18 months of non-Red post-leak windows from poisoning P25 upward while avoiding single-month `min` outliers). |
| **`S_float` Active-Drain Cap** | Cap at Yellow (`>= 60%`) if `H_floor(T) < H_floor(T - 14)` | **Keep as-is** (`>= 60%` Yellow max while floor actively drops). | Protects A20 and June hot→rainy drain without hiding stalled leaks. |
| **`S_drift` Growth Guard** | `FloatDays(T) < 1.15 × FloatDays(T - 28)` (using `D_28`) | Switch pace to **`D_14`**: `(H_floor(T) / d_bar_14(T)) < 1.15 × (H_floor(T-28) / d_bar_14(T-28))` | Fixes **Finding 3**: removes trailing 28-day lag during Feb–Apr & Oct–Nov ramps. |
| **`S_drift` Persistence & Yellow Smoothing** | 2-fortnight climb for Red only; 1-week Yellow | Require **2-fortnight climb** (`H_floor(T) > H_floor(T-14) > H_floor(T-28)`) for **all** `S_drift` penalties, AND require **2 consecutive weekly evaluations `< 80%`** to show Yellow on `S_drift`/`S_float` (immediate Red `< 55%` stays immediate). | Fixes **Finding 3**: cuts brief 1-week seasonal Yellows on honest agents at only +7d Yellow latency. |
| **`S_drift` Formula & Materiality** | `1.5%` deadband, `-10 pts/%`, `max(20, 3%×D_28)` | **Keep as-is** (`Yellow` at `3.5%`, `Red` at `6.0%`), re-verify on Muse's sim with Fixes 3A + 3B before tuning further. | Already cleanly scaled for `~35/day` routes. |
| **`S_quiet`** | `gap_base = max(5, median_gap)`, discrete `100 / 65 / 40` | **Keep as-is**, strictly **veto-only**. | Caught A16 (`RED 40`) cleanly with zero false alarms. |
| **Staging Milestones** | Day 14 / Day 42 / Day 70 prov / Day 98 full | Simplify to **3 milestones**: Day 14 (`S_quiet`), Day 42 (`S_drift`), **Day 98 (`S_float` with `Min3Avg`)**. Days 1–14 excluded from all flow/baseline windows. | Removes provisional tier complexity. |
| **Deposit-Cap Chip** | Separate factual chip at `>= 90%` | **Keep separate factual chip** (`အပေါင်ပြည့်နေ` at `>= 90%`, never inside `BottleHealth%`). | Preserves clean meaning of `BottleHealth%` while showing A13/A17/U Aye Myint cap status immediately. |

---

## Recommended Next Step Before Locking the Build Spec

Ask Muse to re-run the exact same 2-year simulation with **these 4 changes** (estimated 15 minutes in the existing harness):
1. Remove `D_28 < 100` from `S_float` + enforce `S_quiet` veto-only (never Green without `S_drift` or `S_float`).
2. Verify A15's simulator ledger (`held = 111` vs `84` lost bottles — check whether `agent_damage_charges` double-subtracted or shrank `held` relative to the pipeline) **and** test `Min3Avg × 1.10` vs `P25`.
3. Switch `S_drift` growth guard to `d_bar_14` + 2-fortnight persistence + 2-consecutive-week Yellow confirmation.
4. Report the updated **final-date scoreboard (A1–A20)** and **mature-period honest non-green %** (target: `< 5–10%`, zero missed active/collapsed/frozen leaks). Once that single re-run is clean, the design is **100% ready for a v1 build spec**.
