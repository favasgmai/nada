# What one Nada valve costs

Prices are single-unit retail prices on Amazon.ae, checked on 19 December 2026, VAT included, delivery not included. Buying in bulk or from local wholesalers would lower them.

## One valve box (the one in our demo video)

| Part | What it does | Amazon.ae listing | AED |
|---|---|---|---|
| ESP32-S3 development board | Wi-Fi controller, talks to the Nada server | WANGCL ESP32-S3-DevKitC-1 | 39.90 |
| 1-channel 5 V relay module | Switches the valve | 5 V relay module, 1 channel | 14.50 |
| 12 V solenoid valve, ½ inch, normally closed | Opens and closes the water | Brass electric solenoid valve ½" DC 12 V NC | 42.06 |
| YF-S201 flow meter, ½ inch, 1–30 L/min | Counts the litres | Besomi Electronics YF-S201 | 19.25 |
| LM2596 step-down converter | 12 V to 5 V for the board | LM2596 DC-DC buck converter | 16.00 |
| 12 V 2 A power adapter | Powers valve and board | B.L.A. DC 12 V 2 A adapter | 16.00 |
| IP65 waterproof box, 100 × 100 × 70 mm | Protects the electronics outdoors | IP65 ABS junction box | 18.95 |
| Small parts: BC547 transistor, 1N4007 diode, 1k/10k/20k resistors, wires, connectors | Relay driver, valve protection, flow-signal divider | Estimate | about 15.00 |
| **Total** | | | **about 182** |

The app and the server are free to run at this size (Supabase free tier, free weather data from Open-Meteo).

## Big farms: one 24 V, 1-inch valve per zone

Big farms already use 1-inch irrigation valves. Nada switches them with the same relay, one box per zone:

| Part | AED |
|---|---|
| Hunter 1-inch 24 V AC irrigation valve (Amazon.ae) | 72 to 87 |
| Rain Bird 100-HV 1-inch 24 V irrigation valve (Amazon.ae) | 98 to 120 |
| Nada controller box without the ½-inch valve (board, relay, flow meter, power, box, small parts) | about 140 |

For 1-inch lines the ½-inch YF-S201 flow meter is replaced with a 1-inch pulse flow meter; the firmware only needs its pulses-per-litre number. A 24 V AC transformer replaces the 12 V adapter. These parts are not priced here yet.

## Who pays and who benefits

- **Farm owner:** buys one box per zone, about AED 182 in parts. On the farm we followed (90 minutes a day, basins full after 15), the water saved is worth far more than the box.
- **Farm worker:** uses the app in Arabic or English; nothing to calculate.
- **Manufacturing and installation:** Recall, a UAE business founded by team member Ajmal Ashraf, will support manufacturing, installation and distribution. Any local irrigation technician can also fit the box on an existing valve; no new pipes are needed.
