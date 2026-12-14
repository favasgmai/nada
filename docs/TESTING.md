# Testing with real people (Milestone 3, 15 December)

Goal: at least 2 real users in Al Dhafra, ideally 2 Liwa farms and 2 residents or visitors. Measure before and after.

## Farm test (about 1 hour per farm, spread over 2 visits)

| Step | What to do | What to record |
|---|---|---|
| 1 | Ask how long they water each plot today (minutes) and their drip line flow | "Usual minutes" per plot |
| 2 | Add the farm and plots in Nada (Water tab, 2 steps per plot) | Nada's recommended minutes and litres |
| 3 | Measure the well with a TDS pen and enter it on the valve | ppm or EC |
| 4 | Fit the valve box (or use `valve-sim.html` for the demo), pair it, pick one of the 3 suggested times and turn on leak alerts on the farmer's phone. Let it water for 2–3 days | Automatic runs, minutes, litres, the measured line flow, and any leak alerts the phone received |
| 5 | Ask about palm waste: what do they do with fronds today? Show **Don't burn it** | Their answer, plus any load logged |
| 6 | Farmer fills in **My impact → Tried Nada? Tell us** | Rating, and whether they changed anything |

**Water saved per day = (usual minutes − Nada minutes) × flow (L/min) + litres lost to leaks that the valve detected and the farmer fixed.**

## Resident or visitor test (15 minutes)

1. Install Nada from the link or QR code.
2. Report one real problem (litter, oil or burning) with a photo, or clear one and claim double points.
3. Check one other report ("still there" or "cleared").
4. Fill in the feedback form.

## Proof to put in the repository (no names)

- Screenshots of *My impact → Nada's impact in Al Dhafra* on the day of testing
- Before and after photos (no faces or car plates)
- A table of each farm's usual minutes vs Nada minutes, litres per day saved, leak result and salinity
- Feedback results (`select role,useful,changed,comment from feedback` in Supabase)
- If a farm or organisation agrees, an email or letter for the partnership bonus
