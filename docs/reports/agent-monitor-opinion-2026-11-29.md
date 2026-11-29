# Independent Design Opinion — Dedicated "Agent Monitor" Page (Traffic-Light Bottle Health %)

- **Date:** 2026-11-29
- **Branch:** `docs/agent-monitor-opinion-2026-11-29` (from `origin/main @ 85205c7`, migrations `0001`–`0055` live)
- **Type:** Opinion & design analysis only — **no code, no migration, no feature PR**
- **Builds on:** `docs/reports/bottle-leak-detection-opinion-2026-11-29.md` (branch `docs/bottle-leak-opinion-2026-11-29`)
- **Verified Live Facts (treated as given from reviewer DB checks):**
  - Only **2 active unclosed agents** currently exist.
  - `daily_entries` history starts **`2026-11-16`** (~13 days of data as of 2026-11-29).
  - **Both** active agents have `deposit_per_bottle > 0`.
  - **Zero** closeouts/settlements exist yet (no historical backtest data).

---

## Executive Summary

1. **A dedicated Agent Monitor page (`/agent-monitor`, Owner/Manager-only) IS better as the primary monitoring hub** than scattering traffic-light badges across `AgentsPage` and `CollectionsPage` — it keeps `AgentsPage` (shared with Staff) clean and sorts agents by urgency instead of code.
2. **Do NOT use raw `returned ÷ delivered` OR a weighted average for the percentage.** Raw return rate fails the frozen-leak test (`100%` Green in July despite 80 lost bottles) and makes a devastating 5%/month leak look like `"95%"`; weighted averages let one good axis hide a fatal failure.
3. **Use a `MIN()` (weakest-link) Bottle Health % across the 3 signals**, where the frozen-leak sub-score is literally **`expected_working_float ÷ actual_H_floor`** — turning the percentage into a real physical-bottle statement (`43% 🔴` in the April→July frozen-leak test) AND anchoring the baseline to the agent's **lower quartile (P25)** so an ignored leak never poisons the baseline.
4. **Honesty on Day 13 / 2 agents:** Today, show a **Grey warm-up pill (`စုဆောင်းနေဆဲ` — no fake `%`)** paired with 100% factual live figures (held vs. deposit bottles, 13-day delivered/returned, days since last return). Activate Drift % at Day 42 and full Float baseline at Day 84; keep peer-median normalization OFF until active agents $N \ge 5$.
5. **Strict scope discipline:** Keep money debt, credit limits, sales revenue, and write actions OFF this page — one screen, one job: bottle circulation health.

---

## 1. Dedicated Agent Monitor Page vs. Badges on Existing Pages

### Verdict: **Complementary — and BETTER as the single primary monitoring hub (drop the scattered list badges from the earlier proposal).**

In the earlier opinion, we suggested badges on `AgentsPage`, `CollectionsPage`, `InventoryPage`, and a detail card on `AgentDetailPage`. Evaluating the owner's dedicated-page proposal against the actual codebase (`src/App.tsx:53–70`) reveals three strong reasons why **one dedicated `/agent-monitor` page** is cleaner:

1. **Clean role boundary (`SPEC.md` Rule 1):** `AgentsPage` (`/agents`) is shared with **Staff** (`roles: ['owner', 'manager', 'staff']` in `src/App.tsx:57`) and is a directory/settings CRUD screen. Putting management-only traffic lights on `/agents` mixes staff administration with owner surveillance. A dedicated `/agent-monitor` route is cleanly **Owner/Manager-only** (`is_owner_manager()`).
2. **Sorted by urgency, not agent code:** `AgentsPage` orders alphabetically by `code` (`src/pages/AgentsPage.tsx:125`). Today there are 2 agents, but as the fleet grows to 15–30 agents, the owner needs **Red at the top → Yellow → Warm-up → Green**, scannable in 5 seconds on a phone.
3. **One mental bookmark, zero duplication:** Instead of repeating the same signal on 3 list pages, every list-level monitoring decision lives in ONE place.

### Honest trade-off to note
`src/App.tsx:53–70` already has **16 nav items** for Owner. Adding a 17th nav item (`ကိုယ်စားလှယ် စောင့်ကြည့်ရန်`) is justified **only if** it replaces duplicated badges elsewhere and stays laser-focused on one job.

### Clear Division of Labor (Zero Signal Duplication)

| Page | Role in the System | Bottle-Monitoring Element |
|---|---|---|
| **`/agent-monitor`** *(NEW, OM-only)* | **Single monitoring hub** | The **ONLY** list view showing the traffic-light `%`, ranked Red → Yellow → Warm-up → Green, with expandable 4-week bottle breakdown. |
| **`/inventory`** (`InventoryPage`) | Factory fleet overview (`0053`) | Keep `with_agents` + `paused_holding`; add **one tap-through link** `"ကိုယ်စားလှယ်အလိုက် စောင့်ကြည့်ရန် →"` (showing `"🔴 N · 🟡 M"` only when > 0). |
| **`/agents/:id`** (`AgentDetailPage`) | Single-agent dossier & actions | Keep phone (`agent_contacts`), ledger, damage charges, deposits, closeout. Optionally mirror a compact 1-line status pill linking back to `/agent-monitor` — no rival scoring widget. |
| **`/agents`** (`AgentsPage`) | Directory & price/deposit settings | **No traffic-light badges.** Raw `ကိုင်ထားဘူး` only (same clean screen for Staff & OM). |
| **`/collections`** (`CollectionsPage`) | Cash & debt ledger | **No bottle-health badges.** Keeps money monitoring cleanly separated from bottle monitoring. |

---

## 2. THE PERCENTAGE — What Exactly Should It Measure?

### Honest Evaluation of the Three Options

#### Option (a): Single flow ratio (`28-day returned ÷ delivered`) — **REJECT**
- **Looks intuitive, but actively misleads the owner in two fatal ways:**
  1. **Completely fails the Frozen-Leak Test (Section 3):** An agent who lost 80 bottles in April and returns 60/60 every day in July shows **`100%` (GREEN)** while 80 bottles are gone forever.
  2. **The "95% sounds like an A+" trap:** If an agent delivers 200 bottles/day (4,800/month) and steadily loses 10 bottles/day, their return ratio is **`95%`** — which looks reassuringly green to any human, yet bleeds **240 bottles/month**! Worse, during rainy-season drawdown, returning more empties than delivered yields `120%`, breaking 0–100% traffic-light intuition.

#### Option (b): Weighted composite health score (e.g., `40% drift + 40% float + 20% quiet`) — **REJECT**
- **Averaging masks a single fatal problem.** An agent who has 80 frozen missing bottles (`Float` score = 43%) but returned 60/60 yesterday (`Drift` = 100%, `Quiet` = 100%) averages out to **`77%` (nearly Green!)**.
- **Unexplainable on a phone call:** Nobody can translate "73% composite index" into concrete bottles when talking to an agent.

#### Option (c) — **RECOMMENDED: Weakest-Link (`MIN`) Bottle Health %, Built from Real-Bottle Sub-Scores**

**Plain honesty first:** No single percentage can capture active drift, frozen past leaks, and silent holders without compression. The **least-misleading** way to deliver the owner's traffic-light `%` is:
1. Express each of the 3 failure modes as a **0%–100% score anchored in real bottles**.
2. Set the headline percentage to the **minimum (worst) of the 3** — so a bad score on ANY axis immediately pulls the card to Yellow or Red and **cannot be averaged away**.
3. **Always print the limiting driver in plain Burmese right beside the `%`** so the number is never a black box.

#### Exact Formulas (in plain terms an owner can verify)

Using the canonical historical held $H(a, d)$ and **7-day rolling minimum floor** $H_{\text{floor}}(a, d) = \min_{k \in [d-6, d]} H(a, k)$ from our earlier opinion (which cancels daily 180-vs-20 return swings and accounts for `agent_damage_charges (destroys_bottle)` and `agent_loss_waived`):

1. **Sub-score 1 — Active Cycle Health (`S_drift`, catches ongoing leaks in 3–4 weeks):**
   - Compute 28-day floor climb $\Delta H_{\text{floor}, 28} = H_{\text{floor}}(T) - H_{\text{floor}}(T - 28)$ and rate $\text{FloorDriftRate}_{28} = \Delta H_{\text{floor}, 28} / D_{28}$.
   - **Growth guard:** If $\Delta H_{\text{floor}, 28} < 15$ bottles **or** the agent's `FloatDays` did not expand (`FloatDays(T) < 1.05 × FloatDays(T - 28)` — meaning held only grew because sales grew), then `S_drift = 100%`.
   - **Persistence gate:** Require floor climb in **both** 14-day halves ($H_{\text{floor}}(T) > H_{\text{floor}}(T-14) > H_{\text{floor}}(T-28)$) for Red; a single-fortnight rise caps penalty at Yellow (`>= 60%`).
   - **Plain-terms formula (every 1% sustained floor leak = −8 percentage points):**
     $$S_{\text{drift}} = \text{clamp}_{0..100}\!\big(100 - 8 \times (100 \cdot \text{FloorDriftRate}_{28})\big)$$
   - *Why `× 8`?* Because a **5% sustained leak** on a 200-bottle/day route is 240 bottles/month — it should read **60% (Yellow/Red edge)**, not "95%".

2. **Sub-score 2 — Working Float Health (`S_float`, catches frozen/past leaks & slow multi-month creep):**
   - Let $\text{FloatDays}(T) = H_{\text{floor}}(T) / (D_{28} / 28)$ = how many days of current deliveries sit in the agent's weekly floor.
   - Let $\text{FloatDays}_{\text{base}}$ = the agent's **25th-percentile (P25 / "best normal") historical `FloatDays`** across prior clean 28-day windows (peer-adjusted ONLY when active cohort $N \ge 5$; raw own P25 when $N < 5$).
   - Define **Expected Working Float** at current sales pace:
     $$H_{\text{expected}}(T) = \text{FloatDays}_{\text{base}} \times \frac{D_{28}}{28}$$
   - **Plain-terms formula (literally: what `%` of the agent's held floor is actively needed for current deliveries!):**
     $$S_{\text{float}} = \begin{cases} 100\% & \text{if } H_{\text{floor}}(T) < 20 \text{ or } H_{\text{floor}}(T) \le H_{\text{expected}}(T) \\ \text{clamp}_{0..100}\!\left(\text{round}\!\left(100 \times \dfrac{H_{\text{expected}}(T)}{H_{\text{floor}}(T)}\right)\right) & \text{otherwise} \end{cases}$$
   - **Active-drain protection:** If $H_{\text{floor}}(T) < H_{\text{floor}}(T - 14)$ (empties are actively coming back faster than deliveries, e.g., June rainy-season ramp-down), floor `S_float` at **`60%` (Yellow max, never Red)** with label `"ဗူးခွံ ပြန်ဝင်နေဆဲ"`.

3. **Sub-score 3 — Return Rhythm Health (`S_quiet`, catches active agents going silent):**
   - Only applies when `agent_held(a) >= 20`. Let `gap_base = max(7, median_return_gap_90d)` and `days_quiet = T - last_return_date`.
   - `days_quiet <= max(10, 1.5 × gap_base)` → **100%**.
   - Decays linearly from **100%** down to **45% (Red)** at `max(21, 3 × gap_base)` days without a return, and **0%** at `35+` days.

4. **Headline Percentage:**
   $$\text{BottleHealth\%}(a) = \min\!\big(S_{\text{drift}}(a),\; S_{\text{float}}(a),\; S_{\text{quiet}}(a)\big)$$

#### What `100%`, `70%`, and `40%` Mean in Real Bottles

| Headline `%` | If Driven by `S_float` (Frozen / Excess Float) | If Driven by `S_drift` (Active Slow Leak) | If Driven by `S_quiet` (No Returns) |
|---|---|---|---|
| **100%** (Green) | **100% of floor bottles are actively working** (e.g., holding `120` bottles when current sales need `120`). Zero unexplained pile-up. | **~0% unexplained drift** over the last 4 weeks — every delivered bottle cycles back (or is recorded as damage/waiver). | Returning empties on normal schedule. |
| **70%** (Yellow) | **Only 70% of held floor is explained by current pace — ~30% is sitting extra** (e.g., holding `100` bottles when current pace normally needs `70` → ~`30` extra bottles unreturned). | **~3.75% of delivered bottles stayed unreturned** over 4 weeks (e.g., `~7–8` lost per `200` delivered, floor climbing steadily). | ~`15–17` days since last returned empty while holding ≥20 bottles. |
| **40%** (Red) | **Only 40% of held floor is actively working — ~60% is stuck/unaccounted for** (e.g., holding `140` bottles when current pace needs `56` → ~`84` bottles stuck/missing). | **~7.5% sustained leak rate** over 4 weeks across both fortnights (e.g., `15` lost per `200` delivered — `~360` bottles/month on a 200/day route). | `22+` days holding ≥20 bottles with zero returns. |

---

## 3. The Frozen-Leak Test (April Loss → July 100% Daily Return)

### Scenario Walkthrough

- **Normal hot-season state (March/early April):** Agent delivers `200 bottles/day` (`D_28 = 5,600`), normal working float = `1.0 day` (`H_floor = 200`, so `FloatDays_base = 1.0`).
- **April leak:** Agent loses `80 bottles` during busy season. By end of April, `H_floor = 280` (`200` working + `80` lost).
- **July (rainy season):** Sales slow to `60 bottles/day` (`D_28 = 1,680`). The agent returns **60 empties every single day** (`R_28 = 1,680`, **100% daily return rate**). The 200 working bottles have drained down to 60 working bottles, **but the 80 lost bottles never come back**, so throughout July `H_floor` stays stuck flat at `60 + 80 = 140 bottles`.

### What Each Metric Shows in July

| Approach | July Output | Verdict |
|---|---|---|
| Raw `R_28 ÷ D_28` (Option a) | `1,680 ÷ 1,680 = 100%` 🟢 | **FAILS** — completely blind to the 80 missing bottles. |
| Weighted Average (Option b) | `0.4(100) + 0.4(43) + 0.2(100) = 77%` 🟡/🟢 | **FAILS** — dilutes a major loss into a mild warning. |
| **Recommended `MIN()` Bottle Health % (Option c)** | `S_drift = 100%`, `S_quiet = 100%`, **`S_float = 43%`** → **`min = 43%` 🔴 RED** | **PASSES** — flags clearly and names the exact ~80 stuck bottles. |

Let's verify the July numbers for Option (c):
- `d_bar_28 = 60 bottles/day`; `H_expected = 1.0 × 60 = 60 bottles`; `H_floor = 140 bottles` (flat over last 14 days, so active-drain protection does NOT apply).
- `S_float = round(100 × 60 / 140) = 43%` → **RED (`< 55%`)**.
- Even if rainy season slows normal shop turnover by 20% (`FloatDays_base_adj = 1.2`, `H_expected = 72`), `S_float = round(100 × 72 / 140) = 51%` → **still RED (`< 55%`)**!
- Plain Burmese explanation shown on the card: *"43% 🔴 — လက်ရှိ ပို့နှုန်း (60 ဗူး/ရက်) နဲ့ ယှဉ်ရင် ကြမ်းခင်း 140 ဗူးထဲက ~80 ဗူး ပြန်မကျဘဲ ကပ်ကျန်နေသည်"*

### Critical Subtlety & Fix — "Baseline Poisoning"
What if the owner sees the July Red alert, does nothing until November, and we used a naive rolling 112-day median for `FloatDays_base`? By November, the inflated July–October `FloatDays` (`2.3 days`) would slide *into* the rolling baseline and turn the agent falsely **Green**!
- **Fix built into `S_float` above:** Anchor `FloatDays_base` to the **25th percentile (P25)** of all qualifying historical 28-day windows (excluding already-flagged Red windows), NOT a short rolling median. A healthy period's fast cycle remains the anchor until the missing bottles are actually returned, charged via `agent_damage_charges`, or waived via `agent_loss_waived`.
- **Honest concession:** If an agent lost 80 bottles *before the software started* (or in their very first 4 weeks, so they never had a clean historical period in the database), no historical self-baseline can detect that pre-existing shortage without an opening reconciliation or peer comparison once $N \ge 5$. That is a physics limit of any ledger, not a formula bug, and should be stated plainly.

---

## 4. Colour Thresholds, Mandatory Evidence & Phone-First Card Layout

### Traffic-Light Boundaries

| Colour | Score Band | Meaning in Real Bottles |
|---|---|---|
| **🟢 GREEN** (`ပုံမှန်`) | **`80% – 100%`** | Floor drift `< 2.5%` (or `< 15` bottles / sales growing), `FloatDays <= 1.25×` baseline (`<= 20%` excess floor), returning on normal rhythm. |
| **🟡 YELLOW** (`စောင့်ကြည့်ရန်`) | **`55% – 79%`** | Active floor drift `2.5%–5.5%`, OR `21%–45%` of held floor stuck beyond current pace (`FloatRatio 1.26×–1.81×`), OR 14–20 days without returns, OR high `FloatDays` *while actively draining* (capped at Yellow during rainy-season drawdown). |
| **🔴 RED** (`အမြန်စစ်ဆေးရန်`) | **`0% – 54%`** | Sustained 2-fortnight floor drift `>= 5.6%` (`>= 15` bottles, not sales growth), OR `> 45%` of held floor stuck (`FloatRatio >= 1.82×`, floor NOT draining, `H_floor >= 20`), OR `>= 21` days (and `>= 3×` normal gap) without returning any empties while holding ≥20 bottles. |
| **⚪ GREY** (`စုဆောင်းနေဆဲ`) | **`—` (no `%`)** | Insufficient history (`< 42` days) or volume too thin (`D_28 < 100` or `< 4` delivery days). **Never fake a traffic light.** |

### Mandatory Evidence Displayed Next to Every Colour
A naked `"43% 🔴"` without proof causes arguments. Every Yellow/Red card must show:
1. **Current held vs. deposit:** `ကိုင်ထား 140 / အပေါင် 200 ဗူး`
2. **Exact driver reason in 1 plain Burmese sentence:** naming the bottleneck (`ကပ်ကျန်နေ ~80 ဗူး` / `28 ရက် ကြမ်းခင်း +220 ဗူး` / `24 ရက်ကြာ ပြန်မဝင်သေး`).
3. **28-day delivered / returned / damage** and **4-week floor trajectory** (`4 ပတ်အရင် → ယခု`).

### Phone-First Layout (375px-first, per `SPEC.md`)

```text
┌─────────────────────────────────────────────┐
│ ကိုယ်စားလှယ် ဗူးစောင့်ကြည့်ရန်              │
│ ကိုယ်စားလှယ်များလက်ထဲ စုစုပေါင်း: 320 ဗူး   │
│ [🔴 စစ်ရန် 1] [🟡 စောင့်ကြည့် 0] [🟢 ပုံမှန် 1] │
└─────────────────────────────────────────────┘

COLLAPSED CARD (default — ~90px, 2-second scan):
┌─────────────────────────────────────────────┐
│ 🔴 43%   ကိုမောင်မောင် (AG-01)    140 ဗူး    │
│          ပုံမှန်ထက် ~80 ဗူး ကပ်ကျန်နေ      │
│          အပေါင် 200 ဗူး · နောက်ဆုံးပြန် ယမန်နေ့ │
└─────────────────────────────────────────────┘
            ▼ tap card to expand inline ▼

EXPANDED CARD (facts ready before dialing):
┌─────────────────────────────────────────────┐
│ 🔴 43%   ကိုမောင်မောင် (AG-01)    140 ဗူး    │
│ ─────────────────────────────────────────── │
│ 28 ရက် ပို့/ပြန်   │ 7 ရက်ကြမ်းခင်း │ လည်ပတ်ရက် │
│ 1,680 / 1,680    │ 140 (အရင် 140)│ 2.3 (ပုံမှန် 1.0) │
│                                             │
│ အပတ်စဉ် မှတ်တမ်း (4 ပတ်)                   │
│ ပတ် -4 │ ပို့ 420 · ပြန် 420 · ကြမ်းခင်း 140 │
│ ပတ် -3 │ ပို့ 420 · ပြန် 420 · ကြမ်းခင်း 140 │
│ ပတ် -2 │ ပို့ 420 · ပြန် 420 · ကြမ်းခင်း 140 │
│ ပတ် -1 │ ပို့ 420 · ပြန် 420 · ကြမ်းခင်း 140 │
│                                             │
│ [ ဖုန်းခေါ်မည် ]      [ အသေးစိတ်ကြည့်ရန် → ] │
└─────────────────────────────────────────────┘
```

- **Sort order:** Red (lowest `%` first) → Yellow (lowest `%` first) → Warm-up (Grey) → Green.
- **`ဖုန်းခေါ်မည်`** pulls from `agent_contacts` (Owner/Manager already authorized by `SPEC.md` Rule 2).

---

## 5. Warm-Up Honesty — What This Page Can Truthfully Show TODAY

### The Reality of Live Data Today (Verified Facts)
- **Active unclosed agents:** **2** (below the $N \ge 5$ threshold needed for peer-median normalization).
- **History length:** **`2026-11-16` → `2026-11-29` (~13 days)** — not even one full 28-day cycle yet.
- **Deposit coverage:** **Both** agents have `deposit_per_bottle > 0` (`UNVERIFIED`: their exact `dep_bottles`, current `agent_held`, and daily delivery volume `D_13`).
- **Closeouts:** **0** (no past leak cases to backtest thresholds on).

### Why We Must Refuse to Show a Health `%` Today
Computing a `"91% 🟢"` or `"58% 🟡"` on 13 days of data for 2 agents is **fake precision**:
- A brand-new ledger's first 2 weeks mix normal working-float build-up with daily noise.
- With only 2 agents, any "peer comparison" averages the two agents together — if Agent 1 leaks and Agent 2 is honest, both get distorted.

### What the Page Truthfully Shows TODAY (Useful on Day 1, Zero Fake Precision)

Instead of a blank page or a fake `%`, each of the 2 agents renders as a **Grey Warm-Up Card** with 100% factual live data:

```text
┌─────────────────────────────────────────────┐
│ ⚪ စုဆောင်းနေဆဲ  ကိုမောင်မောင်      120 ဗူး   │
│    ဒေတာ 13 / 42 ရက် (ရက် 42 ပြည့်မှ % တွက်မည်)│
│    အပေါင်ကာကွယ်မှု: 120 / 200 ဗူး (60%)      │
│    13 ရက်: ပို့ 1,800 · ပြန် 1,680 · နောက်ဆုံးပြန် ယနေ့│
└─────────────────────────────────────────────┘
```

### Staged Activation Timeline (Automatic, No Manual Switches)

| Agent Tenure in System | What Activates | Health `%` / Colour Shown |
|---|---|---|
| **Days 0 – 13** *(today)* | Factual card only: `held`, deposit bar (`held / dep_bottles`), since-start delivered/returned, days since last return. | **⚪ Grey `—`** (`ဒေတာ X / 42 ရက်`) |
| **Days 14 – 41** | **Quiet Holder (`S_quiet`)** becomes active (if an agent stops returning for ≥21 days while holding ≥20 bottles, that IS already an objective fact → Yellow/Red!). Weekly floor table appears on tap. | **⚪ Grey `—`** (unless Quiet Holder trips) |
| **Days 42 – 83** | **28-day Floor Drift (`S_drift`)** activates fully. `S_float` runs provisionally against Weeks 1–4 baseline (capped at Yellow, labeled `"ကနဦး နှိုင်းယှဉ်ချက်"`). | **🟢 / 🟡 / 🔴 `%` active** |
| **Day 84+ (3 months)** | Full **`BottleHealth% = min(S_drift, S_float, S_quiet)`** with P25 healthy baseline. Peer-median seasonal adjustment switches on **automatically only when active cohort $N \ge 5$** (stays cleanly on own-history P25 while $N = 2$). | **Full 🟢 / 🟡 / 🔴 `%`** |

*(Also apply the same Grey `—` rule permanently for any dormant/tiny-volume agent with `< 4` delivery days or `< 100` bottles in 28 days — except Quiet Holder if they hold ≥20 bottles with zero returns for ≥21 days.)*

---

## 6. Scope Discipline — What Belongs Here vs. What to Leave Off

### Allowed Beyond Raw Bottle Count (Only 2 Directly-Linked Context Fields)
1. **Days since last empty return** (`နောက်ဆုံးပြန်: ၂ ရက်အရင်`) — directly proves whether the agent is actively cycling or stalling.
2. **Deposit bottle coverage** (`အပေါင် 120 / 200 ဗူး`) — directly measures financial exposure on those exact bottles (and gives the owner real value during the 42-day warm-up period!).

### Deliberately LEFT OFF `/agent-monitor` (and Why)

| Excluded Item | Why It Does NOT Belong Here | Where It Already Lives |
|---|---|---|
| **Money outstanding / credit limit / debt aging (`ကြွေးကျန်`)** | Mixing MMK debt into a bottle monitor destroys single-purpose clarity: a cash-paying agent can still leak bottles, and an agent with normal credit debt shouldn't turn a bottle light red. | `CollectionsPage`, `AgentsPage`, `AgentDetailPage`, `data_quality_scan()` |
| **Delivery sales / revenue / unit price rankings** | Encourages ignoring small-route leaks and biases attention toward big-volume agents. | `ReportsPage`, `AgentsPage` |
| **Inline edit / damage / payment / closeout forms** | Monitoring screens must be read-only and accidental-tap-proof; write paths already have Package A/B/C guards elsewhere. | `AgentDetailPage`, `EntriesPage`, `PaymentsPage`, `CloseoutPage` |
| **Closed agents (`closed_at IS NOT NULL`)** | Historical records, not live circulation risk. (Paused agents with `held > 0` go in a tiny collapsed footer matching `InventoryPage`'s `paused_holding`, not in the traffic-light list.) | `AgentsPage`, `InventoryPage` |
| **Date-range pickers, multi-line charts, or threshold sliders** | Phone clutter that slows down a 5-second check and invites tinkering with thresholds. | — |

---

## 7. What We Would NOT Build in This Proposal (and Why)

1. **No fake `%` on thin data (< 42 days or < 4 trips / < 100 bottles in 28 days):** Showing a confident green/red percentage on 13 days of live history erodes trust the first time a normal week trips it.
2. **No raw `returned ÷ delivered` as the traffic-light `%`:** Fails the Frozen-Leak Test (`100%` Green with 80 missing bottles) and disguises a 5%/month leak as `"95%"`.
3. **No weighted-average composite score:** Lets 100% on two axes conceal a severe problem on the third. Use `MIN()` with the limiting reason spelled out.
4. **No unanchored rolling-only baseline:** Causes baseline poisoning where an unaddressed leak turns back to Green after 3–4 months. Anchor `FloatDays_base` to P25 of clean historical windows.
5. **No peer-median adjustment when active agents $N < 5$:** With 2 live agents today, peer-median math mathematically contaminates the healthy agent with the leaking agent.
6. **No Staff or Agent access to `/agent-monitor`:** Management-only (`is_owner_manager()`), honoring `SPEC.md` Rule 1 and avoiding accusatory UI toward agents or staff.
7. **No duplicated badges across `AgentsPage` and `CollectionsPage`:** If building `/agent-monitor`, make it the one monitoring home (linked from `InventoryPage`, drilling down to `AgentDetailPage`).
8. **No new database tables, weekly snapshots, daily alerts, or automatic delivery blocks:** Existing indexed tables (`0001`–`0055`) compute everything via one read-only OM RPC; keep advisory only, with at most a Sunday 7:00 PM digest 1-line rollup once agents graduate past Day 42.

---

## 8. Remaining UNVERIFIED Live Facts (Beyond the 4 Verified Facts Given)

1. **Per-agent daily & 13-day volume (`UNVERIFIED`):** Exact `D_13` and `agent_held` for each of the 2 active agents (needed to verify whether the `15–20` bottle materiality floor and `D_28 >= 100` gate fit their real route scale).
2. **Legacy opening balances (`UNVERIFIED`):** Whether either of the 2 agents began on `2026-11-16` with an opening lump-sum delivery entry representing pre-existing bottles already out at shops (if so, Days 1–7 would look like an artificial jump and should be noted before Day-42 activation).
3. **Deposit headroom (`UNVERIFIED`):** How close each agent's current `agent_held` sits to their `SUM(agent_deposits.bottles)`.
4. **Expected agent count growth (`UNVERIFIED`):** Whether the owner plans to onboard more agents soon (crossing $N \ge 5$ activates peer-median seasonal normalization automatically; if the factory stays at 2–4 agents long-term, own-history P25 + active-drain exemption remains the permanent mechanism).
