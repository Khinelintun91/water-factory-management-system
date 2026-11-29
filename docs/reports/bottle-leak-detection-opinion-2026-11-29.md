# Independent Design Opinion — Early Detection of Slowly-Leaking Bottles

- **Date:** 2026-11-29
- **Branch:** `docs/bottle-leak-opinion-2026-11-29` (from `origin/main @ 85205c7`, migrations `0001`–`0055` live)
- **Type:** Opinion & design analysis only — **no code, no migration, no feature PR**
- **Scope:** Answering the owner's 7 questions on detecting slowly-leaking delivery agents in weeks rather than at closeout months later, grounded in the current `ရေသန့်စက်ရုံ` schema and UI.

---

## Executive Summary

1. **Yes, this is a real gap.** Canonical `agent_held(uuid)` (`0053`) measures **current stock**, not **directional drift**. Daily return swings of 20–180 bottles easily drown out a slow leak of 5–15 bottles/week until closeout.
2. **Use the 7-day rolling *minimum* (floor) of `agent_held`, not today's raw balance**, combined with **3 agent-relative signals**: (a) 28-day Floor Drift Rate + 2-fortnight persistence, (b) Days of Circulation (`FloatDays`) vs. the agent's own baseline & factory peer median, and (c) Quiet/Stalled Active Holder.
3. **No hard-coded Myanmar season calendar.** Comparing each agent's `FloatDays` shift to the **active-agent peer median** + an **active-drain exemption** (`H_floor` decreasing) lets the factory's own collective data adapt automatically across hot, rainy, and cold seasons.
4. **No new business tables or weekly snapshots needed.** All four ledger inputs (`daily_entries`, `agent_damage_charges`, `agent_settlements`, `fleet_events`) are already dated, indexed, and live. One read-only server RPC suffices if/when built.
5. **Avoid alert fatigue.** Surface calmly in the UI (`AgentsPage`, `AgentDetailPage`, `InventoryPage` link, subtle `CollectionsPage` badge) and push at most **once weekly** (never daily in the 7:00 PM digest and never as a high-priority 6:30 PM same-day alert).

---

## 1. Is This a Real Detection Problem — and What Might Be Missing?

### Verdict: Yes — `agent_held()` alone is necessary, not sufficient.

In our own words: **bottle leakage is a slow, persistent flow imbalance hidden inside high-variance daily circulation.**

- `agent_held(p_agent)` (`supabase/migrations/0053_bottle_stock.sql:168`) gives a **point-in-time balance** (`delivered − returned − destroyed damage − closeout settlements − waived loss`).
- A single balance number cannot distinguish between:
  - **Agent A:** delivers 200 bottles/day, holds 220 bottles (= **1.1 days** of working float, healthy fast rotation), and
  - **Agent B:** delivers 25 bottles/day, holds 220 bottles (= **8.8 days** of float, severe hoarding or silent loss), or
  - **Agent C:** delivered 200/day in hot season with a steady 180-bottle float, quietly leaked 5 bottles every other day (`+60` bottles/month), and now sits at 300 while daily returns still bounce unpredictably between 40 and 220.
- Because legitimate day-to-day return swings (±50 to ±180 bottles) are **5× to 30× larger** than a slow leak (+5 to +15 bottles/week), the human eye looking at daily entries or a raw `ကိုင်ထားဘူး` number cannot separate drift from normal noise until months of drift pile up at closeout.

### Five blind spots the owner may be missing

1. **The "frozen floor / dead stock" leak (past leak with a clean present return rate):**
   Suppose an agent loses 80 bottles during peak hot season (April, when they take 200/day). By rainy season (July), their volume drops to 60/day and they now honestly deliver 60 and return 60 every day (**100% return rate**). A metric that only watches *recent return ratio* will say they are completely healthy — yet 80 missing bottles remain permanently baked into the bottom of their `held` count. You must monitor **both active drift AND excess float relative to current delivery pace**.
2. **The deposit-cap false sense of security:**
   `entries_before_write()` (`0053_bottle_stock.sql:1113–1121`) blocks deliveries when `v_held > dep_bottles` *only if* `deposit_per_bottle > 0` (and `data_quality_scan()` section 6b flags `cval > db`). Two gaps remain:
   - Agents with `deposit_per_bottle = 0` have **no DB cap** on `agent_held` at all (**UNVERIFIED**: how many live agents have `deposit_per_bottle = 0` vs `> 0`, and how much headroom sits between typical `held` and `dep_bottles`).
   - Even when a deposit exists, an agent who deposited for 300 bottles but only needs 150 to operate can leak 150 bottles before the cap ever fires — and as `finalize_closeout()` (`0053`) already anticipates, historical deposit amounts often fall short of current bottle replacement cost, while the factory loses scarce physical bottles during hot season.
3. **Slow drift ≠ automatically theft or negligence:**
   Unrecorded cracked/destroyed bottles (staff forgot `agent_damage_charges`), forgotten bottle-only return entries, or a staff member consistently miscounting 1–2 empty crates per trip produce the **exact same upward curve** in `agent_held()` as an agent losing bottles at shops. Any alert must therefore trigger a **verification/reconciliation check**, not an accusation.
4. **The "quiet active holder" blind spot:**
   `bottle_stock_summary()` (`0053_bottle_stock.sql:645–650`) already lists `paused_holding` — agents with `active = false AND closed_at IS NULL AND agent_held > 0`. However, an agent who stays marked **`active = true`** and simply stops ordering (or drops to zero returns for 3+ weeks while holding 100 bottles) never appears in `paused_holding` and generates no daily entries to trigger entry-based checks.
5. **Early detection protects good agents too:**
   When a delivery agent's leak comes from one of *their* retail shops closing or hoarding empties, catching the drift at week 3–4 gives the agent a realistic chance to recover those bottles from the shop before the shop disappears. Waiting until closeout turns a recoverable shop issue into an unpayable closeout shortage.

---

## 2. Metrics to Detect a Slowly-Leaking Agent Early (Weeks, Not Months)

### Why agent-relative metrics beat fixed factory-wide thresholds

Fixed factory-wide numbers (e.g., "flag if `held > 150`" or "flag if net unreturned > 30 in a month") fail in both directions simultaneously:
- A high-volume agent taking 200 bottles/day holds 180–250 bottles in normal 1-day circulation and would false-alarm constantly.
- A low-volume agent taking 20 bottles/day who loses 30 bottles has lost 1.5 full days of deliveries and would pass unnoticed beneath a fixed threshold.

Normalizing by **each agent's own delivery volume** converts raw bottles into **drift percentage** and **days of circulation**, putting a 20-bottle/day agent and a 200-bottle/day agent on the same scale.

### Common Canonical Inputs (all from existing tables)

For any agent $a$ and Yangon calendar date $d$, define **canonical historical held** $H(a, d)$ matching `public.agent_held(a)` (`0053_bottle_stock.sql:168–198`):

$$H(a, d) = \sum_{\substack{e \in \text{daily\_entries} \\ e.\text{agent\_id}=a,\; e.\text{entry\_date} \le d}} (e.\text{delivered\_qty} - e.\text{returned\_qty}) - \sum_{\substack{dc \in \text{agent\_damage\_charges} \\ dc.\text{agent\_id}=a,\; dc.\text{destroys\_bottle},\; dc.\text{charge\_date} \le d}} dc.\text{qty} - \sum_{\substack{s \in \text{agent\_settlements} \\ s.\text{agent\_id}=a,\; s.\text{settle\_date} \le d}} (s.\text{returned\_bottles} + s.\text{missing\_bottles}) - \sum_{\substack{fe \in \text{fleet\_events} \\ fe.\text{agent\_id}=a,\; fe.\text{kind}=\text{'agent\_loss\_waived'},\; fe.\text{event\_date} \le d}} (-fe.\text{qty})$$

At reference date $T$ (`todayYangon()`), $H(a, T) \equiv \text{agent\_held}(a)$.

**Key noise-cancelling primitive — the 7-day rolling floor $H_{\text{floor}}(a, d)$:**

$$H_{\text{floor}}(a, d) = \min_{k \in [d-6,\; d]} H(a, k)$$

Why the **7-day minimum** instead of $H(a, T)$?
- If an agent takes 200 bottles today and returns 180–200 empties tomorrow (the owner's exact scenario), their end-of-day $H(a, d)$ jumps wildly between 180 and 380 — **but their 7-day lowest point $H_{\text{floor}}$ stays flat near 180.**
- If they are leaking 10 bottles/week, their weekly trough cannot get back down to 180: $H_{\text{floor}}$ marches steadily upward (`180 → 190 → 200 → 210 → 220`).
- Using $H_{\text{floor}}$ eliminates boundary-day spikes (e.g., checking right after a 200-bottle delivery before tomorrow's empty pickup) AND automatically cancels out any constant legacy opening-balance offset when taking differences.

Also define for rolling window $W$ days ending on $T$ (dates in $(T - W, T]$):
- $D_W(a) = \sum \text{delivered\_qty}$ from `daily_entries`
- $R_W(a) = \sum \text{returned\_qty}$ from `daily_entries`
- $L_W(a) = \sum dc.\text{qty}\;(\text{destroys\_bottle}) + \sum (-fe.\text{qty})\;(\text{kind}=\text{'agent\_loss\_waived'})$ (legitimately accounted bottle reductions in the window so agents who pay for broken bottles are not penalized)
- $\bar{d}_W(a) = D_W(a) / W$ (calendar-day average delivery pace)

---

### The 3 Core Signals (Complementary by Design)

#### Signal 1 — 28-Day Floor Drift Rate (catches *active* slow leaks in 3–4 weeks)

- **Inputs:** $H_{\text{floor}}(a, T)$, $H_{\text{floor}}(a, T-14)$, $H_{\text{floor}}(a, T-28)$, and $D_{28}(a)$ over rolling 28 days (4 full weekly cycles).
- **Formulas:**
  $$\Delta H_{\text{floor}, 28}(a) = H_{\text{floor}}(a, T) - H_{\text{floor}}(a, T - 28)$$
  $$\text{FloorDriftRate}_{28}(a) = \frac{\Delta H_{\text{floor}, 28}(a)}{D_{28}(a)} \quad (\text{when } D_{28}(a) > 0)$$
- **Companion persistence check:** Both 14-day halves climbed:
  $$H_{\text{floor}}(a, T) > H_{\text{floor}}(a, T - 14) > H_{\text{floor}}(a, T - 28)$$
- **Companion non-growth check (crucial — see Section 3):** `FloatDays(a, T)` (Signal 2) is **not shrinking** compared to 28 days ago (`FloatDays(T) >= 1.10 × FloatDays(T − 28)`).
- **Worked example (owner's 200-bottle/day agent):**
  Suppose an agent takes ~200 bottles × 6 days/week ($D_{28} \approx 4{,}800$) and leaks just 8–10 bottles/day (~5% of volume, totally invisible when daily returns bounce between 20 and 220). Over 4 weeks, $\Delta H_{\text{floor}, 28} \approx +220$ bottles, $\text{FloorDriftRate}_{28} \approx 4.6\text{–}5\%$, and both fortnights rose (+110, +110) while `FloatDays` expanded by ~1.1 full days → **caught in 4 weeks instead of at closeout.**
- **Starting candidate threshold (calibrate against live data — UNVERIFIED):**
  - Activity gate: $D_{28}(a) \ge 100$ and $\ge 4$ delivery days in last 28 days; agent active $\ge 42$ days since first entry.
  - Materiality floor: $\Delta H_{\text{floor}, 28}(a) \ge 15$ bottles (prevents micro-noise on small routes).
  - Drift rate: $\text{FloorDriftRate}_{28}(a) \ge 5\%$ (Watch at 3–5%, Attention at $\ge 5\%$ with 2-fortnight persistence + expanding `FloatDays`).

#### Signal 2 — Days of Circulation (`FloatDays`) & Peer-Adjusted Float Expansion (catches *frozen/past* leaks and very slow multi-month creep)

- **Inputs:** $H_{\text{floor}}(a, T)$ and $\bar{d}_{28}(a) = D_{28}(a) / 28$; plus the agent's own prior baseline over the preceding 84 days $(T - 112, T - 28]$:
  - $\text{FloatDays}(a, T) = \dfrac{H_{\text{floor}}(a, T)}{\bar{d}_{28}(a)} = \dfrac{28 \cdot H_{\text{floor}}(a, T)}{D_{28}(a)}$
  - $\text{FloatDays}_{\text{base}}(a) = \text{median of } \text{FloatDays}(a, T - 28),\; \text{FloatDays}(a, T - 56),\; \text{FloatDays}(a, T - 84)$ (using available prior 28-day windows with $D_{28} \ge 100$)
  - $\text{FloatRatio}(a, T) = \dfrac{\text{FloatDays}(a, T)}{\text{FloatDays}_{\text{base}}(a)}$
  - $\text{PeerAdjustedFloatRatio}(a, T) = \dfrac{\text{FloatRatio}(a, T)}{\text{median}_{j \in \text{active\_cohort}}(\text{FloatRatio}(j, T))}$ (see Section 5 for small-$N$ fallback)
- **Active-drain exemption:** Suppress if $H_{\text{floor}}(a, T) < H_{\text{floor}}(a, T - 14)$ (the agent is actively returning more empties than they take — e.g., draining hot-season stock as rainy season begins).
- **Why Signal 2 is essential alongside Signal 1:**
  - Catches an agent who leaked 2% per month for 4 months (each individual 28-day window stayed below 5%, yet `FloatDays` climbed to 1.6×–2.0× their own normal cycle).
  - Catches an agent who leaked 80 bottles in April and now returns 100% of a smaller July volume — their `FloorDriftRate_28` is 0%, **but their `FloatDays` stays abnormally elevated compared to both their own history and peer agents, and their floor is not draining.**
- **Starting candidate threshold (UNVERIFIED against live data):**
  - Materiality: $H_{\text{floor}}(a, T) \ge 20$ bottles and $D_{28}(a) \ge 60$.
  - Watch: $\text{PeerAdjustedFloatRatio} \ge 1.35$ (and floor not draining).
  - Attention: $\text{PeerAdjustedFloatRatio} \ge 1.60$ AND floor flat/rising over last 14 days ($H_{\text{floor}}(T) \ge H_{\text{floor}}(T - 14)$).

#### Signal 3 — Quiet / Stalled Active Holder (catches agents going dark with bottles)

- **Inputs:** `agents.active = true AND agents.closed_at IS NULL`, `H(a, T) = agent_held(a)`, `last_return_date = MAX(entry_date WHERE returned_qty > 0)`, and agent's own median gap between return visits over the last 90 days (`median_return_gap`).
- **Formula:**
  $$\text{DaysSinceReturn}(a, T) = T - \text{last\_return\_date}(a)$$
  Triggered when `H(a, T) >= 20` AND $\text{DaysSinceReturn}(a, T) \ge \max(21,\; 3 \times \text{median\_return\_gap}(a))$ (Watch at 14 days; Attention at 21+ days).
- **Why it matters:** Complements `0053`'s `paused_holding` (`active = false`) by catching active agents who quietly stop returning empties without anyone formally pausing or closing them out.

*(Contextual risk modifier — display only, not a trigger: show `agent_held / dep_bottles` when deposits exist, or `အပေါင် မရှိ` when `dep_bottles = 0`, so the owner immediately sees financial exposure alongside the leak signal.)*

---

## 3. False Positives — How to Protect Good Agents

| Legitimate Reason Held Grows / Returns Lag | Why a Naive Metric False-Alarms | How This Design Prevents False Accusation |
|---|---|---|
| **Daily return lumpiness** (180 back today, 20 tomorrow) | Point-in-time `held` or 3–7 day ratio swings wildly | **7-day rolling floor ($H_{\text{floor}}$)** + **28-day window** measure only the trough that refuses to come back down. |
| **Legitimate route growth** (agent adds 5 new shops, each keeping 15 bottles) | Raw `held` and $\Delta H_{28}$ both jump by +75 bottles | **Coupling Signal 1 to Signal 2:** when sales grow proportionally, `FloatDays = H_floor / d_bar_28` stays flat or drops → Signal 1 is suppressed! |
| **Hot → Rainy slowdown** (sales drop 50% in June while May bottles are still at shops) | `FloatDays` doubles because denominator $D_{28}$ shrinks | Two layers: (1) **Active-drain exemption** suppresses alerts whenever $H_{\text{floor}}$ is dropping over the last 14 days; (2) **Peer-median normalization** cancels factory-wide slowdown. |
| **Thingyan / festival / heatwave pre-stocking** (1–2 week surge before holidays) | Short-window return rate drops sharply | **2-fortnight persistence** requires drift in *both* halves of the 28-day window, and **peer-median adjustment** absorbs factory-wide holiday spikes. |
| **New agent ramp-up** (first month building shop float from 0 → 120 bottles) | 100% of first-month float looks like "drift" | **42-day warm-up exclusion** from Drift & FloatRatio alerts (raw `held` and deposit cap still apply). |
| **Illness, truck repair, or brief personal pause** (5–10 days off route) | No returns for a week looks stalled | **Quiet Holder** waits until $\ge 21$ days (or $3\times$ their own return gap) for Attention; formally paused agents already live in `paused_holding`. |
| **Recorded broken/lost bottles** | `delivered − returned` stays high | Canonical `H(a, d)` already subtracts `agent_damage_charges (destroys_bottle = true)` and `fleet_events (agent_loss_waived)` — honest reporting is never penalized. |
| **Unrecorded damage or staff counting typo** | Indistinguishable from an agent leak in the ledger | **Neutral Burmese wording** (e.g., `"ဗူးခွံ ပြန်ဝင်နှုန်း နှေးနေသည် — စစ်ဆေးရန်"`) + showing exact 28-day delivered/returned numbers so the owner checks records before blaming the agent. |

### When does a signal become worth the owner's attention?

Use a **two-tier threshold** so single-week noise never reaches the owner's notifications:

- **Tier 1 — Watch (UI pill only, zero notifications):** Single unconfirmed condition — e.g., 28-day drift 3–5%, OR single-fortnight rise, OR `PeerAdjustedFloatRatio` 1.35–1.59, OR active holder with no returns for 14–20 days. Visible only when the owner browses the agent list.
- **Tier 2 — Attention (worth the owner's time — surfaces in weekly nudge & top filter):** Requires **compound confirmation**:
  1. **Confirmed Active Leak:** 28-day `FloorDriftRate` $\ge 5\%$ AND $\Delta H_{\text{floor}, 28} \ge 15$ bottles AND 2 consecutive rising fortnights AND `FloatDays` expanded ($\ge 1.10\times$ vs 28 days prior) AND agent tenure $\ge 42$ days; **OR**
  2. **Confirmed Frozen/Excess Float:** `PeerAdjustedFloatRatio` $\ge 1.60$ AND $H_{\text{floor}} \ge 20$ AND floor NOT draining over last 14 days; **OR**
  3. **Confirmed Quiet Holder:** Active unclosed agent, $H(T) \ge 20$, no returns for $\ge \max(21, 3 \times \text{median\_return\_gap})$ days.

---

## 4. Where Should This Surface, and How Often? (Controlling Alert Fatigue)

### Evaluation of the Options

| Surface | Verdict | Why |
|---|---|---|
| **Daily 7:00 PM (19:00) Evening Digest** (`send_daily_digest`, `0050`) | **NO for daily; YES for once-a-week Sunday 1-line rollup (optional)** | The 7:00 PM digest is a daily cash & handover reconciliation check. Slow bottle leaks change over *weeks*, not days — repeating the same 2 agent names every single evening guarantees banner blindness and bloats the daily message. Showing a single line **only on Sunday evening** (and only when Tier-2 Attention count > 0, e.g., `"\| ဗူးခွံ စစ်ဆေးရန်: ၂ ဦး"`) gives guaranteed weekly visibility with zero daily noise. |
| **6:30 PM (18:30) / 8:30 AM (08:30) Data-Quality Scan** (`run_data_quality_alerts`, `0050`/`0053`) | **NO for 6:30 PM high-priority alerts** | The 6:30 PM scan was added specifically to catch **same-day data-entry errors** before the midnight Yangon edit cutoff (duplicates, negative held, >2000 qty). Mixing multi-week operational trends into high-priority same-day alerts dilutes urgency. If a standalone notification is desired instead of the Sunday digest line, fire a **`normal`-priority weekly check** (e.g., Monday 8:30 AM) with a **14-day per-agent cooldown** via `dq_seen` and its own `notify_prefs` toggle. |
| **`AgentsPage`** (`src/pages/AgentsPage.tsx`) | **YES — Primary list surface** | Owner/Manager already check per-agent `ကိုင်ထားဘူး` here (`agent_held_totals`). Add a compact filter chip (`ဗူးခွံ စစ်ရန်`) + small amber badge (`Watch` / `Attention`) + 1-line summary (`28ရက် ကြမ်းခင်း +45 · 3.8 ရက်စာ`). Phone-first, scannable in 5 seconds. |
| **`AgentDetailPage`** (`src/pages/AgentDetailPage.tsx`) | **YES — Primary drill-down surface** | When the owner taps a flagged agent before calling them, show a compact **Bottle Cycle Card**: current `held`, 7-day floor now vs. 4 weeks ago, 28-day delivered / returned / damage, `FloatDays` vs. baseline, and a compact 4-week row breakdown (`Wk-4 → Wk-1`). Gives the owner concrete numbers for the phone call. |
| **`InventoryPage`** (`src/pages/InventoryPage.tsx`) | **YES — Light bridge link** | Right inside/below the existing `"ကိုယ်စားလှယ်များလက်ထဲ"` (`with_agents`) card (`0053`), show a single tap-through row when Attention count > 0 (`"ဗူးခွံ ပြန်ဝင်နှုန်း နှေးနေသူ N ဦး →"` linking to `AgentsPage` filtered). Connects total bottles out with agents to the exact agents driving it. |
| **`CollectionsPage`** (`src/pages/CollectionsPage.tsx`) | **Optional light badge only** | `CollectionsPage` is cash/debt-focused. A tiny amber dot/pill next to an Attention agent's name is helpful when the owner is already calling them about money, without cluttering the ledger. |

### Recommended Combination

1. **Always-on, calm UI (Owner/Manager only — never shown to Staff or Agent roles per SPEC rule 1):** `AgentsPage` badge + filter, `AgentDetailPage` 4-week breakdown card, `InventoryPage` 1-line count link, subtle dot on `CollectionsPage`.
2. **One weekly nudge (choose ONE, not both):** Either a **Sunday 7:00 PM digest 1-line rollup** (only when Tier-2 count > 0) **or** a **Monday 8:30 AM `normal`-priority weekly summary notification** with 14-day per-agent cooldown. **Recommendation:** Sunday 7:00 PM digest 1-line rollup — the owner already reads the digest religiously, it adds zero extra notification popups, and appearing once a week keeps it sharp and actionable.

---

## 5. Seasonality — Adapting Across Hot, Rainy, and Cold Seasons Without Fragile Calendar Rules

### Why NOT hard-code Myanmar season dates (mid-Feb / mid-Jun / mid-Oct)

- Monsoon arrival and retreat shift by 2–4 weeks from year to year; unseasonal rain in May or warm spells in November are normal.
- Thingyan (mid-April) creates a sharp 1–2 week discontinuity right inside peak hot season.
- Hard-coded date rules create artificial threshold cliffs on fixed dates (alerting or silencing agents overnight because the calendar flipped).

### How expectations shift naturally — and 3 calendar-free adaptations

| Season | Operational Reality | Automatic Adaptation (Zero Hard-Coded Dates) |
|---|---|---|
| **Hot season** (peak sales, fast rotation) | High $D_{28}$, low `FloatDays` (bottles turn over in days); a 5% leak loses many bottles fast. | **1. Volume-scaled materiality** ($\Delta H_{\text{floor}, 28} \ge \max(15, 5\% \times D_{28})$) scales directly with volume; fast rotation makes rising $H_{\text{floor}}$ stand out within 3–4 weeks. |
| **Hot → Rainy transition** (sudden slowdown) | $D_{28}$ drops 40–60% while hot-season bottles take 2–3 weeks to trickle back; everyone's `FloatDays` spikes temporarily. | **2. Peer-cohort median normalization** ($\text{PeerAdjustedFloatRatio}$) absorbs factory-wide slowdowns automatically — **the factory's active agents ARE the live weather sensor.** Plus **3. Active-drain exemption** suppresses `FloatDays` alerts while $H_{\text{floor}}$ is dropping. |
| **Rainy & Cold seasons** (slow sales, slower rotation) | Lower $D_{28}$, longer normal `FloatDays`, higher % noise from a few bottles. | Peer median shifts upward naturally with slow sales; the **15-bottle / 20-bottle absolute floor** prevents tiny 3-bottle rainy-season fluctuations from triggering false alarms. |

### Two honest caveats on peer-median normalization

1. **Small-cohort guard (UNVERIFIED live active agent count):** Peer-median normalization works reliably when at least **5–6 active agents** are delivering in the same 28-day window. If the live factory has fewer than 5 active agents (or if 1 mega-agent dominates 60% of volume while 3 tiny agents behave differently), the cohort median becomes noisy. **Fallback rule:** when active cohort size $N < 5$, fall back to raw agent-vs-own-baseline `FloatRatio` (with a slightly more conservative threshold, e.g. `1.8×`, plus the active-drain exemption).
2. **Optional Phase-2 seasonal upgrade (once > 13 months of data exist — UNVERIFIED live history depth):** Because `SPEC.md` guarantees business data is never deleted, once an agent has $\ge 13$ months of history, `FloatDays(T)` can optionally be compared against the agent's own **same 28-day window 1 year earlier** (`T − 365`) as a second baseline alongside the peer median.

---

## 6. Data Model — Does the Current Schema Suffice?

### Plain Answer: **Yes — the current schema (`0001`–`0055`) already has everything needed. Do NOT add a weekly snapshot table.**

Verified existing tables and indexes in this repo:
- `daily_entries` (`0001_schema.sql:52,171`): `agent_id`, `entry_date`, `delivered_qty`, `returned_qty`, indexed on `(agent_id, entry_date desc)`.
- `agent_damage_charges` (`0042_damage_charges.sql:66,81` + `0053`): `agent_id`, `charge_date`, `qty`, `destroys_bottle`, indexed on `(agent_id, charge_date desc)`.
- `fleet_events` (`0053_bottle_stock.sql:95,135`): `agent_id`, `event_date`, `kind = 'agent_loss_waived'`, `qty`, indexed on `(agent_id)`.
- `agent_settlements` (`0006_phase_a_parity.sql:163,215`): `agent_id`, `settle_date`, `returned_bottles`, `missing_bottles`, indexed on `(agent_id)`.
- `agents` (`0001` + `0006`): `active`, `closed_at`, `deposit_per_bottle`; `agent_deposits`: `bottles`.
- `dq_seen` (`0015`) and `notify_prefs` (`0011`/`0016`) already exist for dedupe and user preferences.

### Why NOT to store weekly `agent_held` snapshots

1. **Backdate & edit inconsistency:** The Owner can backdate entries (`entry_date < today`), same-day edits/deletes modify `daily_entries`, and damage charges or waivers can be logged or undone on the same day. Persisted weekly snapshots would silently go stale unless maintained by rebuild triggers across 4 tables — reintroducing the exact divergence problem `0053` just eliminated with canonical `agent_held()`.
2. **No performance bottleneck:** At water-factory scale (even 50 agents × 5 years ≈ 90k rows; actual live row counts are **UNVERIFIED**), a single SQL window-function query over daily net deltas computes exact daily $H(a, d)$, 7-day floors, 28-day drift, and 112-day baseline for all active agents in milliseconds on Postgres 17.
3. **Zero extra RLS / audit / backup surface:** No new business table to wire into RLS, audit triggers, month-lock checks, or the Owner's one-tap backup export (`SPEC.md`).

### Minimal DB surface if/when implemented

- **One read-only SQL RPC** (e.g., `agent_bottle_cycle_health()` returning one row per active unclosed agent with `held`, `floor_now`, `floor_14d_ago`, `floor_28d_ago`, `delivered_28d`, `returned_28d`, `damage_waived_28d`, `drift_rate_28d`, `float_days`, `float_ratio`, `peer_adjusted_ratio`, `days_since_return`, `dep_bottles`, `tier`, `reasons[]`), gated by `is_owner_manager()` (preserving SPEC Rule 1 agent isolation and bypassing PostgREST's 1,000-row client fetch cap).
- **One optional detail RPC** (e.g., `agent_bottle_cycle_weeks(p_agent uuid)` returning the last 8 weekly buckets for `AgentDetailPage`).
- **One tiny edit** to `send_daily_digest()` (Sunday-only 1-line rollup when Tier-2 count > 0) — zero new cron jobs required!

---

## 7. What We Would NOT Build Here (and Why)

1. **No automatic delivery blocking on leak signals:** Statistical heuristics will occasionally misfire on an honest agent during an unusual week. Hard blocks belong only to deterministic contracts (`deposit_limit`, `credit_limit`, `agent_inactive`). Leak detection must stay **advisory**.
2. **No per-bottle QR / barcode / RFID tracking:** Wet 20L bottles moving at speed off a truck make per-bottle scanning operationally unworkable; skipped scans would corrupt the data worse than aggregate counts. Flow-vs-floor analytics extracts most of the early-warning value with **zero extra staff taps**.
3. **No shop-level (sub-agent) inventory module:** The factory does not control or verify its agents' downstream retail shops; tracking them inside the factory ledger creates unmaintained data.
4. **No black-box ML / statistical forecasting (ARIMA, Prophet, z-scores):** An opaque score like `"Risk 0.84"` gives the owner nothing concrete to say on a phone call. Plain Burmese numbers (`28 ရက် ပို့ 1,200 · ပြန် 1,080 · ကြမ်းခင်း +95 ဗူး`) are immediately checkable and fair.
5. **No hard-coded Myanmar season calendar or multi-season settings UI:** Brittle cliff dates and extra settings knobs no one updates. Self-calibrating peer-median normalization + active-drain exemption handles all three seasons automatically.
6. **No daily alerts or 6:30 PM high-priority notifications:** Multi-week drift is not a same-day edit emergency; daily repetition causes alert fatigue and undermines Packages A/B/C.
7. **No weekly snapshot table:** Redundant state that drifts on backdates/edits and bloats backup/RLS/audit scope for no real performance gain.
8. **No agent-facing "leak" or "suspicious" badges:** Keeps the relationship constructive and avoids falsely accusing an agent when the cause may be unrecorded damage or a staff counting mistake.
9. **No snooze / case-management workflow in v1:** Let the owner use the read-only indicator + Sunday digest line for 1–2 months first; real follow-up (collecting empties or recording damage) naturally resolves the signal without adding dismissal tables.

---

## 8. UNVERIFIED Live-Data Items (Check Before Writing Any Future Spec)

Before turning this opinion into an implementation spec, the reviewer or owner should verify 5 quick facts on the live database so the candidate thresholds (`5%`, `15–20 bottles`, `1.60×`, `21 days`) are calibrated to reality rather than guessed:

1. **Active agent count (`UNVERIFIED`):** How many agents have `active = true AND closed_at IS NULL`? (Determines whether peer-median normalization has $N \ge 5$ or needs the small-$N$ fallback.)
2. **Daily & 28-day volume distribution (`UNVERIFIED`):** Min, median, and max `D_28` and typical `agent_held` across active agents (calibrates the `15–20` bottle materiality floor and `D_28 >= 100` gate).
3. **Historical depth & legacy opening entries (`UNVERIFIED`):** Earliest `entry_date` in `daily_entries` and whether any agents started with bulk opening entries (determines whether 112-day baseline and YoY comparisons have data immediately).
4. **Deposit-cap coverage (`UNVERIFIED`):** How many active agents currently have `deposit_per_bottle > 0` with `agent_deposits` vs `deposit_per_bottle = 0`.
5. **Backtest on known past closeouts (`UNVERIFIED`):** Running the proposed Signal 1 + Signal 2 SQL query retrospectively against any closed-out agents who actually had `missing_bottles > 0` in `agent_settlements` (and against known-good active agents) will immediately show how many weeks earlier these formulas would have fired and what false-positive rate they produce on real factory data.
