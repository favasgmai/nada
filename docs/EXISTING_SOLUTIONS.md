# What already exists, and how Nada is different

We looked for tools that already help Al Dhafra's farms and environment. Several good ones exist. Nada does not replace them: it covers the gaps between them.

| Existing solution | What it does | The gap Nada fills |
|---|---|---|
| **My FarmWell** (University of Sharjah and IBM) | Mobile app with an irrigation and water-consumption calculator, climate data, a wells map and a chatbot, with guidance supported by ADAFSA | Calculates water needs, but doesn't ring a timer to stop, find leaks with a meter check, check salt tolerance per crop, or send a daily WhatsApp message |
| **ADAFSA Agriculture 4.0** and the **Smart Meter Project** (Al Wathba, about 80 farms) | Sensors, smart meters and AI to optimise irrigation | Needs installed hardware and currently covers selected farms. Nada needs only a phone and works for any farm in Liwa today |
| **AI-powered "Falaj"** irrigation controller and commercial smart controllers | Automated irrigation control with a mobile app | Commercial hardware. Nada's valve is an open-source DIY box built from common parts. Its schedule also adds water to flush salt from Liwa's brackish wells and reports the litres saved to a public impact count. It's optional: the same advice works by phone and timer for farms with no device |
| **Smart garden controllers** (Hunter Hydrawise, Rain Bird), sold in the UAE | Wi-Fi controllers that adjust watering from local weather | Built for villa lawns and landscapes, about AED 1,300–2,950, 24 V AC zone valves, no salinity or farm crops. Nada's valve box costs about AED 182 in parts ([cost.md](cost.md)) and plans water for date palms and brackish wells |
| **SupPlant** (with Mawarid on date palms) | AI irrigation using plant sensors; reported 35% water saving on palms | Sensors and an enterprise service for large growers. Nada needs no plant or soil sensors: one box per zone on the valves farms already have |
| **ADAFSA Ghars platform** and **ICBA's "Dr. Tarifa"** | Online training and coaching for farmers | Teaches good practice, but doesn't give a daily number for each plot or measure what was saved |
| **Silal app** | A digital platform for farmers in Abu Dhabi | Farm services and market access, not daily water, leak, salt or waste tools |
| **Tadweer** ("Our Sustainable Farms", "Al Dhafra Deserves", tadweer.ae e-services, Liwa Compost Plant) | Farm-waste collection, composting, awareness visits, fines | Campaigns are seasonal visits. Nada gives farms a year-round reminder, a one-tap route to Tadweer, and a reward and a record for every load not burned |
| **Abu Dhabi Government Contact Centre 800555 / EAD** | Where the public should report marine pollution, spills and injured marine life | A phone line with no shared map. Nada adds photo, location and a public map, shows who to call, and lets the community confirm and clean up |
| **Litter-reporting apps** (for example Litterati, OpenLitterMap) | Global litter photo logging | Not Arabic-first, not focused on Al Dhafra, and with no link to farms, water or UAE authorities |

## What is new in Nada

1. **One free app for the whole water cycle of a Liwa farm, with optional automation:** a low-cost open-source valve that waters by weather and salinity, watering by need, a stop timer, a 15-minute leak test with before and after proof, salt tolerance per crop, and not burning waste.
2. **Proof built in:** every litre saved, leak fixed, load not burned and report cleared is counted, so the impact on Al Dhafra can be measured, not just claimed.
3. **Community action with rewards:** green points, double points for clearing what you report, location-checked clean-ups and shareable badges turn residents and visitors into protectors of the coast and the oasis.
4. **It meets farmers where they already are:** WhatsApp, Arabic first, works offline, installs from a link or QR code.

Sources for this table are in [EVIDENCE.md](EVIDENCE.md).

## The AI "Falaj" controller (Liwa)

Falaj combines soil moisture, temperature, pH and EC sensors, smart valves, AI, solar power, pump (VFD) control and LoRa, 4G or Wi-Fi. It reads the soil directly, which Nada does not.

Nada takes the opposite path: no probes in the ground (salty Liwa soil wears them out and they need calibration), a daily calculation from live weather, crop, plant age and well salinity, and a flow meter that counts every litre delivered. That keeps the cost at about AED 182 in parts per zone, fits the valves farms already have, and makes the saving something the farmer can check in litres. Soil sensor readings could be added later as an optional input.
