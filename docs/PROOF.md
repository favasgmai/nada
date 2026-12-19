# Proof: real tests and real users

## First hardware test, 15 December 2026 (Milestone 3)

Home tap and a 15 m drip line, controlled from the live app.

| Test | Result |
|---|---|
| Water on and off from the phone, live litres in the app | Pass |
| Stops by itself at the plan | **3.0 L delivered against a 3 L plan.** Pass |
| Automatic start at an exact time (5:20 PM), nobody touching the phone | Pass |
| No water (tap closed) | Nada saw 0 L, closed the valve and sent a phone notification. Pass |

## Second hardware test, 18 December 2026

One Nada box (ESP32-S3, firmware esp32-3.2, 12 V normally-closed valve, YF-S201 flow meter) on a real water line, controlled by the live Nada server and app. Times are from the server log (UAE time). Each test is filmed uncut in the demo video.

| Time | Test | What happened | Result |
|---|---|---|---|
| 16:10 | **Automatic** watering at the time the farmer chose | Server sent the plan, valve opened by itself, flow meter counted, valve closed at the planned litres | **7 L of 7 L planned.** Pass |
| 18 Dec | **Manual** watering from the app | Farmer pressed Start watering; live litres on the phone; valve closed itself at today's plan | **7 L.** Pass |
| 15:42, 15:59, 16:02 | **No water** (we folded the pipe to block the supply, then pressed Start) | Valve open but 0.0 L flowing; Nada closed the valve and sent "No water" to the phone | **Alert received each time.** Pass |
| 16:13 | **Broken drip line** (quick try: cut line while watering) | 21.3 L delivered, no alert. Detection compares flow with the line's learned normal flow, and the board had not yet had the several waterings it needs to learn it | **Not tested properly.** Not claimed |

**What we learned and changed:**

- **Flow meter noise** (15–18 Dec): the meter counted false litres (16 L in 6 s) and sent leak alerts while the valve was closed. → Firmware 3.1 ignores pulses shorter than 3 ms and for 400 ms after the valve switches. We also added a voltage divider, common ground, a diode and a 100 nF capacitor.
- **Supply stopped in the middle of a run:** no alert at first. → Firmware 3.2 closes the valve and sends "No water" if flow stays below 0.2 L/min for 60 seconds after water was flowing.
- **Broken drip line:** detection is built in, but it needs several waterings to learn each line's normal flow first. We did not have time for that before the deadline. → Next step: run it on a farm for a few days, then test a cut line.

## Real users, 15 December 2026

| Who | Where | What they did | What they said |
|---|---|---|---|
| Worker on a Liwa date farm | Liwa | Owners don't allow visitors, so he sent videos and explained by phone: 45 minutes, twice a day. We showed him the app and valve | It would be very useful, and if it is low-cost the owner would surely install it |
| Ranch holder | Dhaharat Al Teeb, 5,600 m² of lawns | Tried the Nada app. They water with no fixed time or amount | "Very easy and useful." |

What we changed after Milestone 3:

- Farmers used to heavy watering may not trust a smaller amount at first. → The farmer can add **+10%** to Nada's amount, and Nada shows it in the plan (16 Dec).
- Our team found the app took too many taps to reach the watering. → The **first screen is now the watering control**: one card per valve with a big Start/Stop, Automatic/Manual and the next watering (17 Dec).

Names are not published, for privacy.
