# Nada (ندى): the right water for every farm in Al Dhafra

**Tatweer Hackathon Edition 2 · Track 1: Environment**

Nada is a free Arabic and English app with a low-cost valve box. Every day it calculates how much water each zone of a farm needs, opens the farm's own valve, counts the litres with a flow meter, and closes it when the plan is delivered.

- **Watch the demo (8 min, uncut hardware tests):** https://youtu.be/6bGvfH1Q7qg
- **Try the app:** https://favasgmai.github.io/nada/app/ (works on any phone; install it from the browser menu)
- **No hardware?** `app/valve-sim.html` is a virtual valve that runs the same logic.
- **Proof:** [docs/PROOF.md](docs/PROOF.md) (hardware tests and real users)

## The problem

Al Dhafra's farms run on groundwater that is falling fast and getting saltier. Most farms water by habit, the same minutes every day all year.

- Abu Dhabi pumped **1,870 million m³** of groundwater in 2023, about **20 times** what nature puts back. Farms use **84%** of it.
- Date palms usually get about **300 L a day** all year. Measured need is **60–80 L in winter** and about **180 L in summer**.
- On the Liwa farm we followed, the worker waters **45 minutes twice a day**, and his videos show the basins **full after 15 minutes**. The rest sinks past the roots.
- Across Al Dhafra this is about **560,000 m³ a day** more than crops need, about **75,000 L per farm per day** (our estimate).

Details and sources: [docs/water-research.md](docs/water-research.md) and [docs/EVIDENCE.md](docs/EVIDENCE.md).

## How Nada works

**1. Set up a plot once.** Crop (palms, lawn, vegetables, trees), number of plants or area, and plant age. Nada assumes drip; the flow meter measures the real flow.

**2. Nada calculates today's water.** FAO-56 evaporation from live weather (Open-Meteo) × crop factor × area ÷ efficiency, adjusted for plant age, rain and well salinity (extra water to flush salt). If the farmer feels it isn't enough, one tap adds **+10%**.

**3. Automatic watering.** Nada suggests the **3 best times** to water (least evaporation, outside the hottest hours). The farmer picks one, and every day at that time the server opens the valve. The box counts the litres and closes the valve when today's amount is delivered.

**4. Manual, if the farmer prefers.** A big Start/Stop button on the first screen, with live litres. The valve closes by itself at today's planned litres, so a forgotten valve can't flood the farm.

**5. Alerts on the phone, even with the app closed.**
- **No water:** valve open but nothing flowing (pump off, well empty, pipe blocked). Nada closes the valve. Tested.
- **Water passing while the valve is closed.**
- **Valve offline.**

**Fits any farm.** One box per zone, on the valve the farm already has. Small lines use a 12 V ½-inch valve; big farms use their 24 V 1-inch valves, one relay per zone. Parts cost about **AED 182** per valve ([docs/cost.md](docs/cost.md)).

**If Wi-Fi drops,** the box keeps the last plan and waters once by itself at the start time (built in the firmware, not yet field-tested).

The app also has a **Waste** tab: how to dispose of palm fronds and farm waste instead of burning them, with the Tadweer pickup number.

## Proof it works

Tested on 15 December (home tap and a 15 m drip line: 3.0 L delivered against a 3 L plan, automatic start at 5:20 PM, no-water alert) and again on 18 December with the live server, filmed uncut in the demo video ([details](docs/PROOF.md)):

| Test | Result |
|---|---|
| Automatic watering at the chosen time | 7 L of 7 L planned, valve closed by itself |
| Manual watering | 7 L, valve closed by itself at the plan |
| No water (we folded the pipe) | Valve closed, "No water" alert on the phone (3 of 3) |
| Broken drip line | Built in, but needs several waterings to learn the line's normal flow first. Not tested yet, so not claimed |

Real users on 15 December: a worker on a Liwa date farm ("very useful; if it is low-cost the owner would surely install it") and a ranch holder in Dhaharat Al Teeb with 5,600 m² of lawns ("Very easy and useful").

## Changes since Milestone 3

| Date | Change | Why |
|---|---|---|
| 16 Dec | **+10% water** option on each plot and valve, sent to the server | Farmers used to heavy watering can trust the plan and still adjust it |
| 17 Dec | **First screen is the watering control:** one card per valve with a ring, next watering, big Start/Stop, Automatic/Manual, Change time and Skip today | Fewer taps for the main job |
| 18 Dec | **Firmware 3.1:** ignores flow-meter noise (false litres and false leak alerts) | Found during hardware tests |
| 18 Dec | **Firmware 3.2:** closes the valve and alerts if the supply stops in the middle of a run | Found during hardware tests |
| 18 Dec | **Full hardware test** of automatic, manual and no-water, filmed | Proof |
| 19 Dec | **Parts cost** from Amazon.ae, **water research** for all crops in Al Dhafra, **competitor comparison** including AI Falaj | Feasibility and novelty |

## Who runs it and what it costs

- **Farm owner:** buys one box per zone, about AED 182 in parts. A 50-palm zone could save about 12,000 L a day in winter.
- **Farm worker:** uses the app in Arabic; nothing to calculate.
- **Manufacturing and installation:** Recall, a UAE business founded by team member Ajmal Ashraf. Any irrigation technician can fit the box on an existing valve.
- **Server:** Supabase free tier and free weather data at this size.

## Next steps

- A pilot on an Al Dhafra date farm, one box per zone, measuring litres before and after.
- Test broken drip line alerts once the box has learned a farm line's normal flow.
- A dashboard for owners with several farms.
- Field-test watering when Wi-Fi is down.

## Run it

The app is one static page in `app/`, with no build step.

1. **Host it:** drag the `app` folder onto [Netlify Drop](https://app.netlify.com/drop), GitHub Pages or any static host. HTTPS is needed for install and offline use.
2. **Database:** create a Supabase project, run `supabase/schema.sql` in the SQL editor, and deploy `supabase/functions/nada-daily` for the WhatsApp message. Then put your project URL and publishable key in `app/index.html` (search for `const DB=`).
3. **WhatsApp (optional):** set the `WA_TOKEN` and `WA_PHONE_ID` secrets on the function. Without them, messages are stored as previews.

## Architecture

```
Phone browser (PWA, offline shell)
  ├── Open-Meteo ............ weather, evaporation (ET0), air quality, dust
  ├── OpenStreetMap ......... map tiles, drinking-water points
  ├── iNaturalist ........... nature sightings
  └── Supabase (Postgres) ... reports, water points, points, impact logs, feedback
        ├── Row-level security on every table; writes go through checked functions
        ├── Edge function nada-daily (hourly) → WhatsApp Cloud API
        └── Edge function nada-valves (every minute) → plans + open commands for every valve

ESP32 valve box (optional) ── Open-Meteo (ET0, rain) + Supabase (pairing, commands, run reports)
  └── relay → 12 V normally-closed solenoid valve, flow meter
```

## Repository

| Path | What it is |
|---|---|
| `app/` | The whole app: `index.html`, `valve-sim.html` (virtual valve), `manifest.webmanifest`, `sw.js`, `icons/` |
| `hardware/` | ESP32 valve firmware (`nada_valve/nada_valve.ino`), parts list, wiring and setup |
| `supabase/schema.sql` | Database tables, security rules and functions |
| `supabase/functions/nada-daily/` | Daily WhatsApp watering message |
| `supabase/functions/nada-valves/` | Server control of every valve: daily plan from the weather, open commands at the start hour |
| `docs/PROOF.md` | Hardware test log and real users, and what we changed |
| `docs/water-research.md` | How much water Al Dhafra farms waste, and what Nada can save |
| `docs/cost.md` | Parts cost per valve (Amazon.ae prices) and the big-farm option |
| `docs/EXISTING_SOLUTIONS.md` | What already exists and how Nada is different |
| `docs/EVIDENCE.md` | Sources for every claim |
| `docs/TESTING.md` | How we test with real people and measure the results |
| `docs/PRIVACY.md` | What data we collect and why |
| `docs/AI_TOOLS.md` | AI tools used |

## Team

| Name | Role |
|---|---|
| Muhammad Favas | Team lead. Air traffic control engineer (Abu Dhabi). App, server and firmware |
| Ajmal Ashraf | Founder of Recall. Idea, pitch and valve design |
| Salman Ul Faris | IT specialist. On-site testing and design |
| Shaibu Rahees | Business development manager. Partnerships and farmer outreach |

## License

MIT. See [LICENSE](LICENSE).
