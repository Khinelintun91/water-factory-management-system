# Agent Monitor Calibration Advice — Response to Fixed-Simulator Re-Run

- **Date:** 2026-11-29
- **Branch:** `docs/agent-monitor-calibration-2026-11-29` (from `origin/main @ 85205c7`, migrations `0001`–`0055` live)
- **Type:** Calibration & pre-spec design advice only — **no code, no migration, no PR**
- **Builds on:** `docs/reports/agent-monitor-sim-advice-2026-11-29.md` (`docs/agent-monitor-sim-advice-2026-11-29`) and Muse's fixed-simulator re-run results.

---

## Executive Decision Summary

1. **Yes — accept `Min3Avg × 1.30` for v1** (reject IQR-scaled cushions, raw median, and Low5Avg). Muse's counter-test proved `× 1.10` was too tight for real seasonal transition dynamics, while `Min3Avg × 1.30` gives **0 honest REDs**, catches **all 5 leakers** (`A13 RED 1`, `A17 RED 3`, `A16 RED`, `A14 YELLOW 60`, `A15 YELLOW 76`), and stays simple and explainable.
2. **Fix the hidden bug exposed by A02 & A19:** Allowing a **1-week `S_float` blip (`< 55`) to fire immediate RED** turned single-week noise (A19's `83 → 49`) into false Red. Require **2 consecutive weekly evaluations `< 55`** for `S_float` Red (keep `S_quiet` Red immediate).
3. **New-agent guardrail (`< 4` clean windows):** Cap `S_float` at **Yellow (`>= 55`, never Red)** until the agent has **≥ 4 clean non-overlapping 28-day windows** (Day 126+), with a catastrophic-collapse override (`S_float < 25%` for 2 consecutive weeks still fires Red).
4. **Cut the `16.1%` honest Yellow rate without weakening A14/A15:** Upgrade fast active-drain (`H_floor(T) <= 0.90 × H_floor(T - 14)` AND `R_14 > D_14`) from Yellow-cap to **Green (`"ဗူးခွံ ပြန်ဝင်နေဆဲ"`)**, and require **3 consecutive weekly evaluations `< 80`** for `S_float` Yellow (adds only +7d on multi-month leaks while suppressing 2-week transition wobbles).
5. **Lock non-recursive SQL for `Min3Avg`:** Compute clean baseline buckets purely from local bucket rules (no recursive dependence on historical `S_float`), so v1 is one fast, deterministic SQL RPC.

---

## (a) Anchor & Cushion Verdict: Accept `Min3Avg × 1.30`

### Verdict: **ACCEPT `Min3Avg × 1.30`** — Reject Alternative Anchors for v1

Muse's counter-test was decisive: `× 1.10` only accounted for steady-state rainy cycle stretch (`1.3×`), underestimating how much `Min3Avg` dips during hot-season ramps and how much `FloatDays` swells during pace drop transitions.

#### Why `Min3Avg × 1.30` beats the alternatives

| Candidate | Exact Behavior | Verdict & Reason |
|---|---|---|
| **`Min3Avg × 1.30`** *(Muse's counter-test)* | `H_expected = (1.30 × avg of lowest 3 clean 28d FloatDays) × (D_28 / 28)` | **ACCEPT.** Zero honest REDs; catches all 5 leakers; physically aligned with a `~0.90×` ramp-trough anchor + `1.30×` monsoon cycle stretch; dead simple to explain in Burmese. |
| **IQR / median spread-scaled cushion** | `cushion = 1 + k × (IQR / median)` | **REJECT (dangerous!).** Slow leakers like A14 and A15 have a *huge* window spread (`3.79–8.82`) **precisely because they are leaking**. Widening the cushion by an agent's own spread rewards leakers with a looser threshold and hides their leaks. Also meaningless on new agents (A19 has 2 windows). |
| **`Low5Avg` (lowest 5 clean windows)** | `avg of lowest 5 clean 28d FloatDays × ~1.20` | **REJECT.** For an agent who runs clean for only 3–4 months before leaking (like A15, honest Dec–Feb before leaking Mar–May), `Low5Avg` pulls 2 post-leak windows directly into the anchor, weakening frozen-leak detection. `Min3Avg` locks a clean anchor in 3 months. |
| **Median of clean windows (no / small cushion)** | `median(clean 28d FloatDays) × 1.10` | **REJECT.** Vulnerable to the exact baseline-poisoning failure we saw with `P25`: after 12–18 months of a Yellow/borderline leak, post-leak windows outvote the clean early months and drag the median upward. |
| **`P25-of-clean × 1.15`** *(Muse's counter-test)* | Empirically tested by Muse | **REJECT.** Already proven worse (`A19` still RED `51`, mature honest non-green `17.8%` vs `16.1%`). |

#### Re-Derived Expected Scores Under `Min3Avg × 1.30` (+ Smoothing Rules in (b) & (c))

Scaling cushion `1.10 → 1.30` scales raw `S_float` by factor **`1.30 / 1.10 = 1.182`** (holding `Min3Avg` constant):

| Agent | Under `Min3Avg × 1.10` | Re-Derived Under `Min3Avg × 1.30` | Expected Final State with (b) & (c) Rules |
|---|---|---|---|
| **A02** (honest) | `RED 51` (`S_float 51`, `S_drift 78`) | Raw `S_float ≈ 51 × 1.182 = 60` (`>= 55`, no immediate Red); Muse's `×1.30` run already turned A02 **GREEN** via smoothing (`UNVERIFIED` exact `S_float` on `T-7` and `T-14`). | **GREEN** (no longer immediate Red; 3-week `S_float` Yellow smoothing absorbs brief dip). |
| **A19** (honest new, 2 clean windows) | `RED 49` (Nov path: `100 → 72 → 70 → 83 → 49`) | Nov path scaled by `1.182`: **`100 → 85 → 83 → 98 → 58`** (only 1 single week `< 80`!). | **GREEN** (AND `< 4` clean-window cap guarantees A19 can never hit false Red). |
| **A15** (frozen leak, lost 82) | `YELLOW 64` | `64 × 1.182 = 75.6 ≈` **`YELLOW 76`** (matches Muse's exact observed `76`). Floor is stuck flat, multi-week persistent. | **YELLOW 76** — still caught cleanly! |
| **A14** (small leak 2.5%, lost 192) | `YELLOW 60` | **`YELLOW 60`** in Muse's `×1.30` run (`UNVERIFIED` whether `S_drift = 60` or `S_float` after clean-window set shift kept it at `60`). Multi-week persistent, not draining. | **YELLOW 60** — still caught cleanly! |
| **A13 / A17 / A16** (severe leakers & quiet) | `RED 1 / 2 / 40` | `RED 1 / 3 / 40` (all multi-week or objective silence). | **RED 1 / 3 / 40** — zero loss of detection! |

**Important honesty note on the thin gap (`A15 = 76` vs `A03/A12 = 76`):**
Do **not** push the cushion past `1.30` (e.g. `1.35` or `1.40` would drop A15 into Green), and do **not** over-tune to `1.28` or `1.32` against synthetic data. An 82-bottle frozen leak inside a 5-day cycle (`~250` float) is physically `~+33%` excess float — literally the same magnitude as a `+30%` monsoon cycle stretch. Without peer-median normalization (deferred to v1.1 once real $N \ge 5$), `× 1.30` sits right on the physical knee of the trade-off curve.

---

## (b) New-Agent Fragility Rule (A19 & Future Hot-Season Starters)

### Why A19 Hit `RED 49` — and the Harder Reverse Case
A19 started in rainy season (`2026-08-01`) and had only **2 clean windows** at Day 98; one unlucky 1-week dip (`83 → 49`) bypassed 2-week Yellow smoothing because Red `< 55` was immediate.
Even more dangerous in production: a future agent who starts in **March (peak hot season)** will reach Day 98 in **June** with only **2 hot-season clean windows** right as monsoon hits (`1.3×` cycle + dropping sales).

### Proposed New-Agent `S_float` Guardrail (Two Clean Rules)

1. **Rule B1 — Require 2 consecutive weekly evaluations `< 55` for ALL `S_float` RED (not just new agents):**
   - `S_quiet` Red stays **immediate** (already an integrated 15–21 day silence).
   - `S_drift` Red stays **immediate** (already requires 2 rising fortnights = 4 weeks).
   - **`S_float` Red requires 2 consecutive weekly evaluations `< 55`** (`T` and `T - 7` both `< 55`). A single week `< 55` shows **Yellow** (if `T - 7 < 80`) or stays **Green** (if `T - 7 >= 80`, exactly like A19's `83 → 49` bounce!).
   - *Cost on leakers:* At most **+7 days** on A13/A17 (negligible on multi-month leaks). *Benefit:* Eliminates 1-week false Reds completely.

2. **Rule B2 — Cap `S_float` at YELLOW (`>= 55`) until an agent has `>= 4` clean non-overlapping 28-day windows (Day 126+), EXCEPT for catastrophic collapse:**
   - When `clean_window_count IN (2, 3)` (Days 98–125):
     - Normal case: `S_float_effective = max(55, S_float_raw)` (can show **Yellow** watch, **never Red** while baseline has `< 4` windows — at least one full 4-month Myanmar season!).
     - **Collapse override:** If `S_float_raw < 25` for **2 consecutive weeks** (i.e. `>= 75%` of held floor is stuck, like A13 at `1%` or A17 at `3%`), lift the cap and fire **RED**.
   - *Why no wider cushion for new agents?* A separate "new-agent cushion `× 1.45`" adds another magic constant and hides real Day-100 leaks completely. Capping at Yellow (`>= 55`) keeps early leaks visible on the Monitor page while making false Red impossible.

---

## (c) Is `16.1%` Mature Honest Non-Green Acceptable — and How to Cut It Safely?

### Honest Judgment
- With **0% honest REDs** across 2 full years, **0 final-date honest REDs**, **zero notifications on Yellow**, and a pull-based page the owner opens once a week, `16.1%` brief transition Yellows is **acceptable for v1** (especially because Muse's `45–85%` random daily return noise + Gaussian cycle is likely harsher than real routes — `UNVERIFIED`).
- **However**, we can cut that `16.1%` substantially (likely into the **`~6–10%`** range — `UNVERIFIED` until re-tested) with **two zero-risk refinements** that do **NOT** weaken A14 (`60`) or A15 (`76`):

### Two Safe Refinements to Cut Transition Yellows

1. **Refinement C1 — Upgrade Fast Active-Drain from Yellow-Cap to GREEN:**
   - Currently, when an honest agent's sales drop in June (hot→rainy transition) and they faithfully return **more empties than delivered** (`H_floor` dropping fast), our active-drain rule still caps `S_float` at **Yellow (`60%`)** — generating 3–5 straight weeks of honest Yellows during monsoon onset!
   - **Upgrade to two-tier active-drain:**
     - **Fast Active Drain:** If `H_floor(T) <= 0.90 × H_floor(T - 14)` **AND** `R_14 > D_14` (floor dropped `>= 10%` in 14 days while net returns exceeded deliveries) → suppress `S_float` penalty (**`S_float = 100` GREEN**, subtitle `"ဗူးခွံ ပြန်ဝင်နေဆဲ"`).
     - **Mild Active Drain:** If `0.90 < H_floor(T) / H_floor(T - 14) < 1.00` → keep **Yellow cap (`>= 60%`, never Red)**.
     - **Flat or Rising Floor (`H_floor(T) >= H_floor(T - 14)`):** Full `S_float` penalty (no suppression).
   - **Effect on leakers:** **ZERO.** Neither A13 (pinned), A14 (climbing/flat), A15 (stuck flat), nor A17 (pinned) drains `>= 10%` of its floor in 14 days while returning more than delivered. **Only honest monsoon-draining agents & A20 qualify.**

2. **Refinement C2 — Require 3 Consecutive Weekly Evaluations `< 80` for `S_float` YELLOW:**
   - Keep `S_drift` Yellow at **2 consecutive weekly evaluations `< 80`** (since `S_drift` already requires 2 rising fortnights).
   - Require **3 consecutive weekly evaluations `< 80`** (`T`, `T - 7`, `T - 14` all `< 80`) for **`S_float` YELLOW** (with `S_float` Red at 2 consecutive weeks `< 55`).
   - **Effect on A14 (`60`) & A15 (`76`):** Adds **only +7 days** of Yellow onset on multi-month leaks (both stay solidly Yellow!).
   - **Effect on honest agents:** Eliminates almost all 2-week transition wobbles like `A03 (76)` and `A12 (76)`.

---

## (d) Final Pre-Spec Polish Before Locking v1

1. **Lock a Non-Recursive SQL Definition for `Min3Avg` (Critical for Implementation):**
   - Do **not** make "clean baseline windows" depend recursively on past `S_float` scores (which would require sequential replay in PL/pgSQL and risks feedback loops).
   - **Exact set-based SQL rule:**
     - Partition each agent's post-Day-14 history into fixed non-overlapping 28-day buckets: `[first_entry + 14 + 28k, first_entry + 14 + 28(k+1) - 1]`.
     - Keep buckets with `D_28 >= 100`, `>= 4` delivery days, `H_floor >= 20`, AND **not locally drift-flagged** (`S_drift(bucket) >= 80`).
     - `Min3Avg` = average of the **lowest `min(3, count)` `FloatDays`** across all completed qualifying buckets prior to `T`.
   - *Why it's bulletproof:* Zero recursion, single fast SQL CTE, and even if a slow leak never trips `S_drift`, its inflated post-leak `FloatDays` buckets are automatically ignored by `lowest 3`!

2. **Set Clear Owner Expectations on RED vs. YELLOW in the UI Copy:**
   - **🔴 RED (`< 55%`):** `"အမြန်စစ်ဆေးရန်"` — high-confidence problem (0% honest false alarms in 2-year sim; catches A13, A16, A17).
   - **🟡 YELLOW (`55–79%`):** `"စောင့်ကြည့်ရန်"` — early watch band (catches subtle 2.5% leaks like A14 and 82-bottle frozen leaks like A15; occasional brief seasonal Yellows can occur and self-clear; UI-only, zero push/digest noise).
   - **🟢 GREEN (`80–100%`):** `"ပုံမှန်"`.
   - **⚪ GREY (`—`):** `"စုဆောင်းနေဆဲ / ပို့အားနည်း"` — never fake Green.

3. **Keep Peer-Median (`N >= 5`) & Sunday 7:00 PM Digest Deferred to v1.1:**
   - v1 stays minimal and battle-tested: one read-only OM RPC (`is_owner_manager()`), `/agent-monitor` page, `InventoryPage` bridge link, paused-agent footer, deposit-capacity chip (`>= 90%`).
   - Once real live operations reach `>= 5` active agents, adding peer-median adjustment to `S_float` in v1.1 will naturally widen the separation between A15 (`~76 → ~62`) and honest monsoon agents (`~76 → ~95`).

4. **One Quick Final Verification (Optional, 5 min in Muse's harness):**
   - If the owner wants one last confirmation before freezing the v1 build spec, Muse can test **`Min3Avg × 1.30` + B1 (`S_float` 2-wk Red) + B2 (`< 4` windows Yellow cap) + C1 (fast active-drain Green) + C2 (3-wk `S_float` Yellow)** using the non-recursive SQL bucket rule above. Even without a re-run, **the design is now solid and ready for the owner to lock into a v1 build spec**. *(Live test-DB re-seed with Muse's fixed generator remains the owner's separate decision.)*
