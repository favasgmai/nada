# Nada (ندى) – protecting Al Dhafra's water and nature

**Tatweer Hackathon Edition 2 · Track 1: Environment (Ma Hawa Environment Award)**

Nada is a free Arabic and English web app that works on any phone, with an optional low-cost ESP32 box that turns a farm's drip line on and off automatically. It helps Liwa farms use less groundwater, keep salt out of the soil and keep farm waste out of the fire.

| | |
|---|---|
| **What we protect** | Liwa's groundwater and farm soil, and the air and coast of Al Dhafra |
| **What threatens it** | Watering by habit rather than by need, hidden leaks, rising salinity, palm waste burned instead of collected, and litter and oil on beaches |
| **How Nada reduces the harm** | It calculates each plot's water every day, opens and closes the drip valve automatically, alerts on leaks and bursts, tracks well salinity, and guides and rewards safe disposal of farm waste instead of burning |
| **How we prove it** | Litres saved, leaks fixed, waste loads not burned, reports cleared and tester ratings are all counted live in the app (*My impact → Nada's impact in Al Dhafra*) |

## The problem

- Liwa is the largest oasis on the Arabian Peninsula. Its farms run on groundwater, and irrigation expansion, drought and falling rainfall have caused rapid drops in groundwater levels. Rising salinity has already put some wells out of use. *(UNEP GRID Hotspots: Liwa)*
- Groundwater supplies 94% of the water used for agriculture in Abu Dhabi, and date palms use about a third of it. *(EAD, reported by Gulf News)*
- One Liwa farmer measured his well at 4,000 ppm salinity in 2004 and 8,000 ppm in 2009. *(Gulf News)*
- Abu Dhabi produces more than 290,000 tonnes of green waste a year, about 200,000 tonnes of it from date palms. Burning agricultural waste in Al Dhafra has been the target of official inspection campaigns, and improper disposal of farm waste can be fined up to AED 10,000. *(The National; Khaleej Times)*

All sources are listed in [docs/EVIDENCE.md](docs/EVIDENCE.md).

## What Nada does

Nada is built for **farmers**: four tabs, each with one job.

**🏠 Today**
- Each plot's watering for today: litres, minutes and start time, with the reason (evaporation and rain).
- Valve status per plot: watering, closed, offline or waiting to pair.
- Alerts from the valve's flow meter: burst or big leak (valve closed automatically), blockage, no water, water passing while closed, and valve offline.
- A small field-work card: heat and dust warnings, and the best time to work outside.

**💧 Water**
- **Plots:** register each plot in 2 steps (crop, then number of palms or area). Most Al Dhafra farms already use drip, so Nada assumes drip; the valve's flow meter measures the real flow.
- **⚙️ Automatic drip valve (low-cost ESP32 box):** this is the only way to water in Nada.
  - **🤖 Automatic:** Nada shows the 3 best watering times for the farm's weather (least evaporation over a 2-hour watering, outside the hot middle of the day). The farmer picks one, and Nada waters at that time every day until the farmer chooses Manual. Each day the server calculates the litres from the weather (FAO-56 evaporation), rain and well salinity, opens the valve and the box closes it when its flow meter has counted the litres. The farmer can Skip today or Water now.
  - **✋ Manual:** big Turn water on / Turn water off buttons. The valve closes itself after 3 hours if the farmer forgets.
  - **No flow to type in:** the valve's flow meter measures the line flow at the first watering and keeps it up to date.
  - **🔔 Leak alerts on the phone,** even when the app is closed: water passing while the valve is closed, a leak in the drip line while watering, a burst pipe (valve closed at once), a blockage, no water, or the valve offline.
  - No hardware yet? `valve-sim.html` is a virtual valve that runs the same logic. See [hardware/README.md](hardware/README.md).

**🌴 Waste**
- What to do with each farm waste: palm fronds, pesticide containers, old drip pipes, plastic sheets and manure.
- Tadweer pickup (tadweer.ae or 800555), the Liwa Compost Plant, and mulching.
- Log each load not burned, with a photo.
- One button to report burning or dumping near the farm, with a photo and location, then call 800555.

**👤 My farm**
- The farm's totals: litres saved, leaks fixed, waste loads not burned, reports sent.
- Green points for good practice (no public leaderboard).
- Nada's public impact numbers for Al Dhafra, the daily WhatsApp watering message, and the tester feedback form.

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
        └── Edge function nada-valves (every 5 min) → plans + open commands for every valve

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
