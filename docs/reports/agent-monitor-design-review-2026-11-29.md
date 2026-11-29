# Design Stress-Test & Independent Review — Agent Monitor Proposal

- **Date:** 2026-11-29
- **Branch:** `docs/agent-monitor-review-2026-11-29` (from `origin/main @ 85205c7`, migrations `0001`–`0055` live)
- **Type:** Pre-spec design review only — **no code, no migration, no feature PR**
- **Reviewed against:**
  - `SPEC.md` & `AGENTS.md`
  - Prior Opinion 1: `docs/reports/bottle-leak-detection-opinion-2026-11-29.md` (`docs/bottle-leak-opinion-2026-11-29`)
  - Prior Opinion 2: `docs/reports/agent-monitor-opinion-2026-11-29.md` (`docs/agent-monitor-opinion-2026-11-29`)
- **Verified Live Facts (treated as given):**
  - 2 active unclosed agents; `daily_entries` starts `2026-11-16` (13 days).
  - **Both** agents' first entries were opening lumps of **`200 delivered / 0 returned`**.
  - Real average delivery pace: **`~35 bottles/day`** (`D_28 ≈ 920–950`), not `200/day`.
  - **Nai Ko Lin:** `held = 280`, `deposit = 400` bottles.
  - **U Aye Myint:** `held = 200`, `deposit = 200` bottles (**exactly at deposit cap**).
  - Zero closeouts/settlements ever (no historical backtest data yet).

---

## Executive Verdict Summary

| # | Area | Verdict | Core Finding |
|---|---|---|---|
| 1 | Accuracy vs. prior opinions | **`FIX`** | Owner summary drops 5 rules that matter: active-drain cap on `S_float`, permanent low-volume Grey gate, `S_quiet` Yellow band & materiality floors, `InventoryPage` bridge link, and paused-agent footer. |
| 2 | 7-day floor primitive | **`FIX`** | Growth guard (`1.05×`) is too tight for a 4-week hot-season sales ramp (`D_28` lags `H_floor`); and a leak pinned at a deposit cap with flat sales is mathematically invisible to any ledger metric (must be stated honestly). |
| 3 | Thresholds at `~35/day` | **`FIX`** | Earlier `2.5%` Yellow start (`24` bottles at `D_28 = 950`) is `< 1` day of deliveries — too twitchy for a 6–8 day float; `S_quiet` 21-day Red is too slow for daily routes. Re-tune with a `1.5%` deadband (`-10` pts/% above) and `5`-day `gap_base` floor. |
| 4 | `200/0` opening lumps | **`FIX`** | **Critical bug catch:** Naive `D_28` and P25 baseline include `2026-11-16`'s fake `200` delivery, inflating pace by `+21%` and permanently poisoning P25 `FloatDays_base` too low. Exclude Days 1–14 from all flow/baseline windows and push `S_float` activation to Day 70 / Day 98. |
| 5 | Deposit-cap proximity (`200/200`) | **`FIX`** | Do **NOT** add as a 4th sub-score in `BottleHealth%` (cap utilization ≠ bottle leak). Show a separate factual capacity chip (`အပေါင်ပြည့်နေ 200/200`) at `>= 90%`. |
| 6 | Simplification pressure-test | **`SIMPLIFY`** | Cut peer-median (`N >= 5`), provisional Day-42 `S_float`, and Sunday digest edit from v1 — zero practical loss for 2 agents today and much cleaner to verify. |
| 7 | Build readiness | **`FIX`** | **Ready for a v1 build spec ONLY after applying the 7-item numbered delta** in Section 7. Both live agents remain Grey until `2026-12-28` (Day 42), so there is no urgency to rush before reviewing the delta. |

---

## 1. Accuracy — Does the Owner's Summary Match Our Two Earlier Opinions?

**Verdict: `FIX`** — The owner's summary captures the core concept accurately, but drops **5 concrete rules** that materially affect false positives and UI completeness:

1. **Active-drain exemption on `S_float` is missing:**
   Our design capped `S_float` at **Yellow (`>= 60%`, never Red)** whenever $H_{\text{floor}}(T) < H_{\text{floor}}(T - 14)$ (empties returning faster than deliveries during a June hot→rainy transition). Without this rule in the spec, an honest agent draining hot-season bottles in June will turn **RED**.
2. **Permanent low-volume Grey gate is missing:**
   Summary items 3 & 5 treat Grey purely as an age/warm-up state (`< 42 days`). Our design also keeps an established agent in **Grey** (for `S_drift`/`S_float`, while keeping `S_quiet` active) whenever `D_28 < 100` or `< 4` delivery days in 28 days — preventing 3-bottle rainy-season noise from creating wild percentages.
3. **Materiality floors & `S_quiet` Yellow band are omitted:**
   Summary item 2 omits the minimum bottle floors (`ΔH_floor_28 >= 15` on `S_drift`, `H_floor >= 20` on `S_float`) and the Yellow watch ramp (`10–20` days) on `S_quiet`. All three are essential guards against small-number false alarms.
4. **Provisional `S_float` during Days 42–83 was dropped in the summary:**
   Our second opinion had a provisional Weeks 1–4 `S_float` (capped at Yellow) on Days 42–83. **Good news:** as Section 4 proves below, dropping provisional `S_float` is actually *better* because Weeks 1–4 contain the `200/0` opening lump — keep the owner's simpler staging here and push clean `S_float` to Day 70 / Day 98.
5. **UI bridges omitted from Summary item 4:**
   Our second opinion included (a) a single tap-through link from `InventoryPage` (`with_agents` card) to `/agent-monitor`, and (b) a collapsed footer on `/agent-monitor` for paused agents still holding bottles (`active = false AND closed_at IS NULL AND held > 0`, matching `0053`'s `paused_holding`). *(Also: Summary item 6 usefully tightens the Sunday 7:00 PM digest rollup to **RED only** rather than Yellow+Red — keep that improvement!)*

---

## 2. Stress-Testing the 7-Day Floor Primitive (`H_floor`)

**Verdict: `FIX`** — The 7-day rolling floor is still the right core primitive, but stress-testing reveals **one fixable false-positive trap** and **one unavoidable physical blind spot** we must state honestly.

### Adversarial Case A — Floor RISES 4+ Weeks for a Completely Innocent Agent
**Scenario (Hot-Season Ramp + Route Expansion, Feb–Mar):**
- An agent normally delivers `35 bottles/day` (`245/week`) in January with `H_floor = 200` (`5.7 days` of shop stock).
- Over 6 straight weeks of rising heat and 3–4 newly onboarded tea shops, weekly deliveries climb steadily: `245 → 280 → 315 → 350 → 385 → 420/week` (`~60/day` by Week 6).
- Even on their best empty-return day each week, shop buffer stock grows proportionally: `H_floor` climbs for 4+ straight weeks (`200 → 218 → 236 → 255 → 275`, rising in BOTH 14-day halves).

**How the current design reacts (BUG FOUND):**
- `H_floor` (`275`) reflects **Week 6's** `60/day` shop stock (`+37.5%`), while `D_28 / 28` averages **Weeks 3–6** (`~47.5/day`, `+35.7%` — lagging the latest pace!).
- That trailing-window lag causes `FloatDays = H_floor / (D_28 / 28)` to temporarily expand by **`+10%`** (`5.7 → 6.3 days`), **piercing our tight `1.05×` growth guard** and falsely penalizing `S_drift`!
- **Fix:** Widen the `S_drift` growth guard tolerance from `1.05×` to **`1.15×`** (or compare `H_floor(T)` against the more recent 14-day pace `d_bar_14` inside the growth guard). That preserves protection against real leaks while letting legitimate 4-week hot-season ramps pass cleanly.

### Adversarial Case B — Real Leak Happens, Yet `H_floor` NEVER Rises
There are **two** realistic versions of this in a Myanmar water factory:

1. **Slowing-season masking leak ("walking down the escalator"):**
   An agent's deliveries drop from `60/day` (hot season) to `35/day` (rainy season). Their `H_floor` *should* drain from `280 → 165`, but because they lost 80 bottles, their floor gently *falls* from `280 → 250` (`-30` bottles). `H_floor` never rose once → `S_drift = 100%`!
   - **How the design survives:** **`S_float` catches it** once the drain flattens (`H_expected = 165`, `H_floor = 250` → `66% 🟡`, and Red if pace slows further or more bottles leak).
2. **Deposit-cap ceiling leak at flat volume (literally U Aye Myint's situation at `200/200`!):**
   Because `entries_before_write()` (`0053_bottle_stock.sql:1116`) hard-blocks `held > 200`, U Aye Myint's `H_floor` **can never rise above 200**. If 60 of his 200 bottles vanish and he keeps exchanging `35 out / 35 back` every day using his remaining 140 bottles, his ledger is `held = 200, delivered = 35, returned = 35` indefinitely.
   - **Honest concession:** **No ledger-based metric can detect a constant-volume leak pinned under a hard cap.** The daily numbers are mathematically identical to an honest agent holding 200 bottles. It becomes visible ONLY when (a) his deliveries later drop in a slower season and `200` refuses to drain (`S_float` catches it then!), or (b) the owner conducts a periodic physical/route check, or (c) peer comparison once $N \ge 5$ shows his `FloatDays` is abnormally high. State this boundary plainly so the owner never assumes the Monitor replaces occasional physical verification.

---

## 3. Threshold Sanity at Real Volumes (`~35 bottles/day`, `D_28 ≈ 920–950`)

**Verdict: `FIX`** — Real live volume (`~35/day`, `D_28 ≈ 950`, `held = 200–280` → **`FloatDays = 5.7–8.0 days`**, NOT `1.0 day`) exposes two miscalibrated thresholds from our earlier `200/day` example:

### Re-running Every Threshold at `D_28 = 950`, `H_floor = 200–280`

| Parameter | Earlier Formula (Tuned near 200/day) | Actual Behaviour at `D_28 = 950` (`35/day`) | Verdict & Fix |
|---|---|---|---|
| **`S_drift` Yellow start (`80%`)** | `2.5%` drift (`slope ×8`, no deadband) | **`24` bottles** = **< 1 single day's delivery** (`35`) and only `8.5%` of a `280`-bottle float. A single 2-day rain delay shifts `H_floor` by 20–25 bottles → **too twitchy!** | **FIX:** Add a **`1.5%` deadband** and slope **`-10` pts per `1%` above `1.5%`**. Yellow (`80%`) moves to **`3.5%` (~33 bottles ≈ 1 full day's route)**; Red (`55%`) sits at **`6.0%` (~57 bottles ≈ 1.6 days' route)**. |
| **`S_drift` materiality floor** | `15` bottles | `< 0.5` day's delivery (`1.6%` of `D_28`, `5%` of `280` held) — functionally too small. | **FIX:** **`ΔH_floor_28 >= max(20, round(0.03 × D_28))`** (at `950` → `29` bottles; at `500` → `20` bottles). |
| **`S_drift` Red (`55%`)** | `5.6%` (`53` bottles) | `~53–57` bottles/month = losing `~20–28%` of a `200–280` bottle route float in 4 weeks. | **SOUND** — `6.0%` (`~57` bottles with the deadband formula) is right on target. |
| **`S_float` (`H_expected / H_floor`)** | Green `>= 80%`, Yellow `55–79%`, Red `< 55%` | **Scale-invariant!** Works identically at `FloatDays = 6–8 days` as at `1 day`: Yellow = `+25%` excess float (`+50–70` bottles on `200–280`), Red = `+82%` excess (`45%+` of floor stuck). | **SOUND** — keep `80 / 55` colour bands. |
| **`D_28` minimum gate** | `D_28 >= 100` & `>= 4` delivery days | Real `D_28 ≈ 950` (`9.5×` above gate); even a 70% rainy-season slump (`285`) stays well above `100`. | **SOUND** — keep as-is. |
| **`S_quiet` (`days_since_return`)** | `gap_base = max(7, median_gap)` → Yellow `11d`, Red `21d` | For a daily-delivery route (`median_gap = 1–2d`) holding `200–280` bottles, waiting **21 full days** before Red is too slow! | **FIX:** Lower `gap_base` floor to **`max(5, median_return_gap_90d)`** → daily routes hit Yellow at **`8` days**, Red at **`15` days**; weekly routes (`gap = 7d`) still get `11d` Yellow / `21d` Red. |

---

## 4. The `200/0` Opening Lumps — Impact on Floors, Baselines & Staging

**Verdict: `FIX` (Critical Catch)** — Both Nai Ko Lin and U Aye Myint started `2026-11-16` with `200 delivered / 0 returned`. Without an explicit opening-period rule, **four concrete bugs occur immediately**:

1. **Days 1–6 `H_floor` collapses to `0`:** If `H_floor(d) = min_{k in [d-6, d]} H(a, k)` reads dates before `first_entry_date` (`Nov 15` = `0`), then `H_floor` reads `0` for the entire first week.
   - **Fix:** Clamp `H_floor(a, d)` to `k >= first_entry_date(a)` (undefined until `first_entry_date(a) + 6`).
2. **Weeks 1–4 `D_28` is falsely inflated by `+200` bottles (`+21%`):** The `200` on `2026-11-16` were pre-existing bottles already out at shops, NOT deliveries made during Nov 16–Dec 13. Including them turns `~945` real deliveries into `1,145` (`40.9/day` instead of `35/day`), making Weeks 1–4 `FloatDays` artificially **`17%` too low** (`4.9` vs `5.9` days for U Aye Myint).
3. **Permanent P25 Baseline Poisoning:** Once `2026-11-16` rolls out of `D_28` on **Dec 14 (Day 29)**, U Aye Myint's `FloatDays` suddenly jumps `+21%` (`4.9 → 5.9`) even at 100% returns — and because P25 picks the *lowest* historical window, that polluted `4.9`-day Window 1 would stay locked as his anchor for months!
4. **Day-84 `S_float` timing is slightly early once Days 1–14 are excluded:**
   - Excluding **Days 1–14** (`first_entry_date` through `first_entry_date + 13`) from all flow/baseline windows (while keeping them in cumulative `H(a, d)` so `agent_held` remains 100% canonical!) gives exact, lump-free calendar dates for the two live agents:

| Milestone | Exact Date (from `2026-11-16`) | Clean Windows Available | What Activates |
|---|---|---|---|
| **Days 0–13** | `2026-11-16` – `2026-11-29` *(today)* | Opening/settling period — excluded from all flow baselines | **⚪ Grey factual card only** (`held`, deposit bar, since-start totals, days since return). |
| **Day 14+** | `2026-11-30` | Clean daily tracking starts (`Nov 30` onward has zero opening lumps) | **`S_quiet`** activates (objective silence check); card stays Grey otherwise. |
| **Day 42+** | **`2026-12-28`** | First clean `D_28` (`Dec 1 – Dec 28`) AND clean `H_floor(T-28)` (`Nov 25 – Dec 1`) | **`S_drift`** activates cleanly (zero opening-lump contamination!). **No provisional `S_float` yet.** |
| **Day 70+** | **`2027-01-25`** | 1 full clean prior 28-day window (`Dec 1 – Dec 28`) available as anchor | **`S_float` (provisional)** may activate, capped at Yellow max (`>= 60%`). |
| **Day 98+** | **`2027-02-22`** | 2+ clean prior 28-day windows (`Dec 1–28`, `Dec 29–Jan 25`) feed P25 | **Full `S_float` (Red-capable)** + full `BottleHealth%`. |

*(Note: Why Nai Ko Lin moved from `200` on Nov 16 to `280` on Nov 29 — incomplete opening lump vs. real growth vs. early unreturned empties — is **UNVERIFIED**; excluding Days 1–14 from baseline windows protects against all three cases while the owner can simply verify his `280` count directly.)*

---

## 5. U Aye Myint at His Deposit Cap (`200/200`) — Should Cap Proximity Be a 4th Signal?

**Verdict: `FIX` — Show it prominently as a separate factual capacity chip, NOT as a 4th sub-score inside `BottleHealth%`.**

- **Argument FOR making it a signal:** At `200/200`, U Aye Myint has **0 bottles** of headroom — the next delivery where he returns fewer empties than he takes will be blocked by `entries_before_write()` (`0053_bottle_stock.sql:1116`). Worse, as noted in Section 2, being pinned at the cap prevents `S_drift` from ever firing. Highlighting `200/200` warns the owner to check whether he needs a deposit top-up or a physical bottle check.
- **Argument AGAINST folding it into `BottleHealth%`:** Deposit utilization is a **capacity / credit limit**, NOT a **bottle leak**. An honest agent who deposited for 200 bottles and cleanly cycles 200 bottles every day is using exactly what he paid for — turning his `BottleHealth%` Red (`0%`) falsely equates "full capacity" with "missing bottles" and destroys the meaning of the traffic light.
- **Commitment:**
  1. **Keep `BottleHealth%` strictly about bottle circulation (`S_drift`, `S_float`, `S_quiet`).**
  2. **Add a visually distinct factual capacity chip** on the card whenever `dep_bottles > 0` and `held / dep_bottles >= 90%`: **`အပေါင်ပြည့်နေ (200/200)`** (or `အပေါင်နီးနေ 190/200`).
  3. On Day 13 today, U Aye Myint's card stays honestly **Grey (`စုဆောင်းနေဆဲ`)** for leak health while immediately surfacing **`အပေါင်ပြည့်နေ (200/200)`** so the owner has actionable visibility on Day 1 without a false leak alarm.

---

## 6. Simplification Pressure-Test — Simplest Version That Catches BOTH Core Leaks

**Verdict: `SIMPLIFY`** — We can strip ~40% of the complexity for v1 while keeping 100% detection of **(a) active slow leak** and **(b) April→July frozen leak**.

### What SURVIVES the Cut (Irreducible v1 Core)
1. **7-day rolling floor (`H_floor`)** clamped to `k >= first_entry_date`.
2. **Opening-period exclusion (Days 1–14)** so `200/0` lumps never corrupt baselines.
3. **`S_drift` (28-day Floor Drift)** with `1.5%` deadband, `1.15×` growth guard, materiality `max(20, 3% × D_28)`, and 2-fortnight persistence for Red.
4. **`S_float` (`H_expected / H_floor`)** with clean P25 own-history baseline + active-drain Yellow cap (`H_floor(T) < H_floor(T - 14)`).
5. **Read-only OM-only `/agent-monitor` page** with `MIN()` traffic-light `%`, evidence lines, 4-week table on tap, and factual deposit-capacity chip (`>= 90%`).

### What Gets CUT in v1 (and Exact Protection Lost)
- **Cut 1 — Peer-median seasonal normalization (`N >= 5`):** Completely inert today (`N = 2`). *Protection lost:* If a future fleet of 5+ agents enters rainy season and shops genuinely hold bottles 30% longer *after* draining stops, honest agents may briefly show **Yellow (~75%)** until peer-median is added in v1.1.
- **Cut 2 — Provisional `S_float` on Days 42–83:** Eliminates an entire intermediate tier and avoids opening-lump risk. *Protection lost:* Between Day 42 and Day 70, only `S_drift` runs (a frozen leak hidden by falling volume waits until Day 70/98).
- **Cut 3 — `S_quiet` linear decay curve inside `%` (OPTIONAL simplification):** Replacing the linear `S_quiet` percentage formula with a simple discrete badge/rule (`>= 10d` Yellow `"၁၀ ရက် ပြန်မဝင်"`, `>= 15d` Red `"၁၅ ရက် ပြန်မဝင်"`, scaled to `21d` if `median_gap >= 7d`) removes math complexity with **zero loss in detection**. *(Keeping `S_quiet` as a simple discrete `100 / 65 / 40` step instead of a linear ramp is cleaner than dropping it completely!)*
- **Cut 4 — Sunday 7:00 PM digest edit (`send_daily_digest()`):** Zero changes to cron jobs in v1; validate the Monitor UI live first after `2026-12-28` (Day 42), then add the 1-line Sunday digest rollup in v1.1. *Protection lost:* Owner must open `/agent-monitor` manually once a week until v1.1.

---

## 7. Final Verdict & Numbered Pre-Spec Delta

**Verdict: `FIX` — Ready to become a v1 build spec ONLY AFTER applying these 7 exact fixes:**

1. **Opening-period exclusion & exact staging:** Clamp `H_floor` to `k >= first_entry_date`; exclude **Days 1–14** from all `D_28` baseline/P25 windows (keep in cumulative `H`); drop provisional Day-42 `S_float`. Activate `S_quiet` at Day 14 (`Nov 30`), `S_drift` at **Day 42 (`2026-12-28`)**, provisional `S_float` (Yellow cap) at **Day 70 (`2027-01-25`)**, and full P25 `S_float` at **Day 98 (`2027-02-22`)**.
2. **Re-calibrate `S_drift` for `~35/day` routes:** Apply **`1.5%` deadband** + **`-10` pts per `1%` above `1.5%`** and materiality **`ΔH_floor_28 >= max(20, round(0.03 × D_28))`** (Yellow at `3.5% ≈ 33` bottles; Red at `6.0% ≈ 57` bottles on `D_28 = 950`).
3. **Widen `S_drift` growth guard:** Raise `FloatDays(T) < 1.05 × FloatDays(T - 28)` to **`1.15×`** (or compare against 14-day pace `d_bar_14`) so 4-week hot-season ramps do not false-alarm from `D_28` lag.
4. **Restore two missing guards into the spec:** (a) **Active-drain Yellow cap** on `S_float` when `H_floor(T) < H_floor(T - 14)`, and (b) **permanent low-volume Grey gate** (`D_28 < 100` or `< 4` delivery days).
5. **Tighten `S_quiet` for daily routes:** Set `gap_base = max(5, median_return_gap_90d)` (daily routes: Yellow at ~`8–10d`, Red at **`15d`**; weekly routes: Red at `21d`), using clean discrete steps (`100 / 65 / 40`) rather than a continuous curve.
6. **Add a separate deposit-capacity chip (not a 4th health score):** Show **`အပေါင်ပြည့်နေ (200/200)`** when `dep_bottles > 0` and `held / dep_bottles >= 90%`, visually distinct from `BottleHealth%`.
7. **Defer peer-median (`N >= 5`) and Sunday digest edit to v1.1:** Ship v1 as one read-only OM RPC + `/agent-monitor` page + `InventoryPage` tap-through link + paused-agent footer; add Sunday digest rollup and peer-median after validating real numbers past `2026-12-28`.

### Timing & Unverified Reality Note
- Even if v1 ships tomorrow, both live agents stay honestly **Grey (`စုဆောင်းနေဆဲ`)** until **`2026-12-28`** (Day 42) and full `S_float` activates **`2027-02-22`** (Day 98) — though shipping v1 now still immediately gives the owner a clean daily bottle-status view (including U Aye Myint's `200/200` capacity chip and Nai Ko Lin's `280/400` count).
- **UNVERIFIED live detail worth checking directly:** The cause of Nai Ko Lin's `+80` held increase (`200 → 280`) between `2026-11-16` and `2026-11-29` (incomplete opening lump vs. route growth vs. lagging empties) is unverified from ledger facts alone.
