# Independent Opinion — Peak-Season Delivery Silence Detection (Agent Monitor v1.1)

- **Date:** 2026-11-29
- **Branch:** `docs/agent-monitor-silence-opinion-2026-11-29` (from `origin/main @ 85205c7`; Agent Monitor v1 built in `0056` / PR #43)
- **Type:** Independent design opinion only — **no code, no migration, no PR**
- **Subject:** Evaluating Muse's v1.1 delivery-silence proposal for catching peak-season refilling/abandonment early without false-alarming innocent agents or polluting `BottleHealth%`.

---

## Executive Verdict (Where I Agree & Where I Challenge Muse)

| Topic | Muse's Proposal | My Independent Verdict |
|---|---|---|
| **1. Distinct from `S_quiet`?** | Add a delivery-silence signal watching both no-delivery & no-return (`held >= 20`). | **AGREE.** Total dock silence (no entry of any kind) is distinct from `S_quiet` (taking deliveries without returning empties). Do NOT crank `S_quiet` tighter. |
| **2. Season handling** | Fixed calendar seasons (hot mid-Feb–mid-Jun: 4–5d Yellow / 7d Red; rainy/cold looser). | **CHALLENGE — REJECT fixed calendar dates.** Use **personal trailing 28-day delivery gap (`del_gap_28`) counted in factory operating days (`op_days_silent`)**. Zero calendar cliffs, **zero Thingyan holiday storms**, automatically gives `4–5d / 7–8d` for hot-season daily routes and relaxes automatically in rainy season & weekly routes. |
| **3. Thresholds** | Hot season: 4–5d Yellow, 7d Red. | **AGREE on the magnitude for daily hot-season routes** (`4` operating days ≈ `5` calendar days Watch; `7` operating days ≈ `8` calendar days Urgent), expressed via `max(4, ceil(3 × del_gap_28))` and `max(7, ceil(5 × del_gap_28))`. |
| **4. Placement in `BottleHealth%`** | Fold into `BottleHealth% = min(...)` like `S_quiet`. | **CHALLENGE — DO NOT fold into `BottleHealth%`.** Keep `BottleHealth%` strictly about bottle circulation (never tell the owner a sick agent has `"40% bottle health"`). Solve visibility with a **dedicated top-of-page Silence Alert banner + card chip + Urgent sort promotion**. |
| **5. Pull-only false-alarm cost** | Faster thresholds okay on pull-only page. | **NUANCED YES.** Justifies a calm `4–5` op-day Watch prompt, **not** `2–3` days; false Reds still erode page trust and cause awkward in-person confrontations. |
| **6. Biggest shared blind spot** | Watches 100% silence (`0` deliveries, `0` returns). | **A smart bottle refiller does NOT go 100% silent** — they place small token orders every 3 days while refilling the other 180 bottles at a rival bottler! `S_float` already catches that in 3–4 weeks (and a `D_14` pace-drop check can cut it to 2 weeks). |

---

## 1. Is Delivery Silence Truly Different from `S_quiet`?

**Verdict: YES — keep `S_quiet` untouched and treat Total Dock Silence as a distinct signal.**

Look at the 2×2 matrix for any active agent holding `>= 20` bottles:

| Deliveries | Returns | Operational Meaning | Right Signal |
|---|---|---|---|
| **ON** | **ON** | Healthy active rotation | `S_drift` + `S_float` |
| **ON** | **OFF** | Visiting the factory for full bottles, not bringing empties back (hoarding / leak) | **`S_quiet` (existing v1, 8d Yellow / 15d Red)** |
| **OFF** | **ON** | Bottle-only return visits (`0049`) — honest wind-down / seasonal drain (e.g., A20) | Healthy drain (must **NOT** flag!) |
| **OFF** | **OFF** | **Total Dock Silence** — vanished from the factory while holding our deposit bottles (sick/truck, **rival refilling**, or quitting) | **New Total Dock Silence signal (4–5 op days / 7 op days)** |

**Why NOT re-tune `S_quiet` to 4–5d / 7d:**
Tightening `S_quiet` globally would flag an honest agent who is visibly at the loading dock every 2 days taking deliveries while retail shops delay empty returns for 5 days. Conversely, an agent who takes water almost daily disappearing **completely** (zero deliveries AND zero returns) for 5–7 operating days while holding 150 deposit bottles is a rare, high-signal anomaly.

---

## 2. Season Handling: Fixed Calendar vs. Personal Rhythm (Challenge to Muse)

**Verdict: REJECT fixed Myanmar calendar dates. Use each agent's own trailing 28-day delivery rhythm counted in *factory operating days*.**

### Three reasons Muse's fixed calendar (mid-Feb–mid-Jun) is fragile
1. **Thingyan Water Festival (mid-April) sits dead center in hot season:** Every April, factories and shops slow down or close for 4–10 days. Under fixed hot-season calendar days (`4–5d` Yellow, `7d` Red), **the entire honest fleet flashes Yellow/Red every Thingyan!**
2. **Hard calendar cliffs fail real weather:** Early monsoon rain in late May (or a hot spell in late October) shifts demand by 2–4 weeks; hard-coding Feb 15 / Jun 15 / Oct 15 creates overnight threshold jumps unrelated to actual demand.
3. **Breaks honest low-frequency routes:** A smaller outer-township agent who legitimately takes water once every 5–6 days even in April would be flagged every single week from February to June.

### The Season-Free Formula (Zero Calendar Rules, Zero Thingyan False Alarms)

1. **Count *factory operating days missed*, not raw calendar days:**
   - Let **`op_days_silent(a)`** = count of distinct dates `d` in `(last_activity_date(a), T]` on which **the factory recorded `SUM(delivered_qty) > 0` across ANY agent** (where `last_activity_date(a) = MAX(entry_date)` across *all* `daily_entries` for agent `a`, including bottle-only returns).
   - *Fallback:* If the factory has `< 2` active agents (so no other agent defines operating days), fall back to calendar days.
   - **Effect during Thingyan (factory closed 5 days):** `op_days_silent = 0` → **zero holiday false alarms** with zero holiday tables!
   - **Effect during normal hot week (factory runs 6 days/week):** 1 missed operating day ≈ 1.15 calendar days (`4` op days ≈ `5` calendar days; `7` op days ≈ `8` calendar days).

2. **Scale by each agent's own trailing 28-day delivery gap (`del_gap_28`):**
   - Compute gaps (in factory operating days) between consecutive delivery dates (`delivered_qty > 0`) for agent `a` over `(last_activity_date - 28, last_activity_date]` (post-Day-14; minimum 3 delivery dates, else default `del_gap_28 = 2`).
   - Floor `del_gap_28 = max(1, median_delivery_gap_28)`.
   - **Watch (Amber):** `held >= 20` AND `op_days_silent >= max(4, ceil(3.0 × del_gap_28))`
   - **Urgent (Red):** `held >= 20` AND `op_days_silent >= max(7, ceil(5.0 × del_gap_28))`

### Numeric Verification Across Seasons & Route Types (Factory Running 6 Op Days/Week)

| Agent Pattern | `del_gap_28` (op days) | Watch Trigger (op / ~cal days) | Urgent Trigger (op / ~cal days) |
|---|---|---|---|
| **Peak hot-season daily route** | `1.0` | **4 op days (~5 cal days)** | **7 op days (~8 cal days)** |
| **Moderate / cold-season route (every 2–3d)** | `2.0` | **6 op days (~7 cal days)** | **10 op days (~12 cal days)** |
| **Slow rainy-season route (2×/week)** | `3.0` | **9 op days (~11 cal days)** | **15 op days (~18 cal days)** |
| **Weekly outer route (1×/week)** | `5.0` | **15 op days (~18 cal days)** | **25 op days (~30 cal days)** |

*Result:* Automatically hits Muse's exact **4–5d / 7–8d** hot-season sensitivity for daily agents, relaxes automatically in rainy season and weekly routes, adapts within ~2 weeks of season onset, and eliminates Thingyan storms. *(Note: `del_gap_28` behavior on real post-wipe agent schedules is `UNVERIFIED` until live operations accumulate, so keep advisory-only.)*

---

## 3. Threshold Sanity & Archetype Walkthrough

- **Are 4–5d Watch / 7–8d Urgent right in hot season?** **Yes.** Most innocent hiccups (minor illness, flat tire, 1–2 day trip) resolve within 1–3 operating days. Missing **4+ operating days (~5 calendar days)** on a daily route while holding `>= 20` deposit bottles warrants a friendly check-in call; missing **7+ operating days (~8 calendar days)** warrants an in-person check.

### Walkthrough Against All Three Archetypes

1. **Rainy-Season Pauser (A20 — stops Jul–Sep, drains returns first):**
   - While draining in late June: bottle-only returns keep `last_activity_date` fresh → `op_days_silent = 0` (**no flag**).
   - Once paused Jul–Sep: bottles already drained so `held < 20` → **`held >= 20` gate suppresses completely (0 false alarms)**.
   - Even if a rainy-season agent stays active on a slow 2×/week rhythm (`del_gap_28 = 3`), Watch sits at `~11` calendar days and Urgent at `~18` calendar days (**0 false alarms**).
2. **Quiet Holder (A16 — normal until Oct 25, then zero deliveries & zero returns for 36 days):**
   - Post-monsoon `del_gap_28 ≈ 1–2` op days → triggers **Watch** at ~Day 5–7 (Oct 30–Nov 1) and **Urgent** at ~Day 8–12 (Nov 2–6), **catching A16 5–7 days earlier** than `S_quiet` (15d). From Day 15 onward, `S_quiet = 40` also turns `BottleHealth%` RED 40%.
3. **NEW Archetype — "Peak-Season Silent" (stops everything for 10 days in April, `held = 150`):**
   - Prior 28-day April pace: daily (`del_gap_28 = 1` op day); `held = 150 >= 20`.
   - **Days 1–4 calendar (1–3 op days missed):** No flag (absorbs ordinary 1–3 day sick/truck gaps).
   - **Day 5 calendar (4 op days missed):** **Amber Watch** — driver/banner text:
     `"ရေမယူ/ဗူးမအပ်တာ ၅ ရက် (ပုံမှန် ၁ ရက်ခြား)"`
   - **Day 8 calendar (7 op days missed):** **Red Urgent** — driver/banner text:
     `"ရေမယူ/ဗူးမအပ်တာ ၈ ရက် (ပုံမှန် ၁ ရက်ခြား)"`
   - **Day 10 calendar:** Still loudly flagged **Red Urgent** — **7 days earlier** than `S_quiet`'s Day-15 Red!

---

## 4. Placement: Do NOT Fold Into `BottleHealth%` — Use a Top Alert Strip + Card Chip (Challenge to Muse)

### Trade-Off Comparison

| Option | Catches Refiller 10d Early? | Innocent 6-Day Sick Agent Impact | Regression Risk to v1 Calibration? |
|---|---|---|---|
| **A. Fold into `BottleHealth% = min(...)`** *(Muse's proposal)* | Yes (sorts to top as RED `40%`) | **Bad:** Shows `"40% 🔴"` as if 60% of his bottles vanished; corrupts 4-week `weeks` history with a fake cliff | **High:** Reopens v1's calibrated `0.7%` Red / `6.0%` non-green rate |
| **B. Passive chip on `GREEN 100%` card** *(like deposit-cap chip)* | **NO** — card stays GREEN and sinks to bottom of a 20-agent phone list; owner misses it | Great (truthful) | Zero |
| **C. Dedicated Top Silence Banner + Card Chip + Urgent Sort Pin** *(Recommended)* | **YES** — pinned ABOVE all cards in a dedicated top strip (impossible to miss in 1 second!) | **Truthful:** Shows `BottleHealth% 100%` (honest) + neutral `"ရေမယူ/ဗူးမအပ်တာ ၈ ရက် · ကိုင်ထား 150 ဗူး"` | **Zero:** `BottleHealth%` & `weeks` stay 100% pure and untouched! |

### Decisive Recommendation: **Option C**
1. Keep **`BottleHealth% = min(S_drift, S_float, S_quiet)`** strictly about bottle-return/leak math (and keep `weeks jsonb` clean).
2. Add a compact **Silence Alert strip directly below the summary strip (above the agent cards)** whenever `>= 1` active agent hits Watch (`amber`) or Urgent (`red`), naming agent + silent days + `held` + normal gap, with tap-through to their card/`AgentDetailPage`.
3. Also show the amber/red silence chip on the agent's card (alongside the deposit-cap chip), and if an agent reaches **Urgent (`>= 7` op days)**, elevate their card just below confirmed RED leak cards in the list sort so it never gets buried at row #19.
4. If the agent truly abandoned our bottles and never returns, on Day 15 **`S_quiet = 40`** still turns `BottleHealth%` itself **RED 40%**.

---

## 5. False-Alarm Cost on a Pull-Only Page

**Verdict: Pull-only justifies a calm `4–5` op-day Watch prompt, NOT `2–3` days and NOT noisy false Reds.**

- **Why pull-only helps:** Zero phone notifications, zero evening-digest bloat. Seeing an amber banner `"ကိုအောင် — ၅ ရက် ရေမယူ/ဗူးမအပ် (ပုံမှန် ၁ ရက်ခြား)"` when the owner opens `/agent-monitor` triggers a polite 20-second wellness check (`"နေကောင်းရဲ့လား"`), which carries almost zero social friction.
- **Why false alarms STILL cost real trust:**
  1. **Page abandonment:** If 4–5 honest agents appear in a Red strip every time rain or a 3-day truck repair hits, the owner stops trusting and opening `/agent-monitor`.
  2. **Confrontation cost:** Investigating suspected bottle refilling in person is socially sensitive in Myanmar's wholesale agent relationships. Reserving **Red/Urgent** for **`>= 7` operating days (~8+ calendar days)** while using neutral wording (`"ရေမယူ/ဗူးမအပ်တာ N ရက်"`, never `"ခိုးဖြည့်သံသယ"`) protects good agents.
  3. **Future v1.1 digest rule:** If Sunday 7:00 PM digest rollup is added later, include **Urgent (`>= 7` op days) silence ONLY**, never `4–5` op-day Watch.

---

## 6. Five Things Both the Owner and Muse Are Missing

1. **The "Smart Partial Refiller" (Token-Order Evasion) — BIGGEST GAP:**
   A careless refiller goes 100% silent for 10 days (caught by Total Dock Silence). A **smart** refiller holding 200 of our deposit bottles avoids silence completely by taking **one tiny token order (15–20 bottles) every 3 days** while refilling the other 180 bottles at a cheap rival bottler!
   - *Total Dock Silence:* **`0` days silent — completely blind!**
   - *`S_quiet` / `S_drift`:* **`100%` — completely blind!**
   - *What catches him:* **`S_float` already catches him in 3–4 weeks** (because `D_28` collapses 75%+ while `H_floor` stays pinned at `200` → `S_float ~20%` RED!). If the owner wants to catch partial refilling even faster (in **2 weeks** instead of 4), a future v1.1/v1.2 companion check is **sudden `D_14` pace collapse** (`D_14 <= 0.35 × prior_D_14` while `H_floor` did NOT drain AND factory-wide `D_14` did NOT drop by `>= 40%`).
2. **Thingyan & Factory Shutdown Days:** Counting **factory operating days** instead of calendar days eliminates April Thingyan false alarms automatically with zero holiday configuration.
3. **Bottle-Only Returns (`0049`) Must Reset the Silence Clock:** Always measure `last_activity_date = MAX(entry_date)` across ALL `daily_entries` (deliveries + bottle-only returns), not only `delivered_qty > 0`, so honest draining agents are never flagged as silent.
4. **Existing `Pause` Toggle (`agents.active = false`) Already Solves Known Absences:** When an agent informs the factory of a 1-week trip, illness, or truck repair, toggling `active = false` moves them cleanly into the existing `paused_holding` footer (where their held bottles stay visible without triggering active-agent silence alarms). No new "snooze/vacation" table needed!
5. **Digital vs. Physical Limits:** No ledger signal can prove whether 7 silent days are dengue fever or rival refilling — the system's ceiling is triggering a timely, polite human check-in. Long-term deterrence against refilling also depends on physical measures (tamper-evident neck seals/branded caps and deposit levels close to real bottle replacement cost).
