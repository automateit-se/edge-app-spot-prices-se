# Spot prices SE1-SE4 for IoT Open

An edge app that fetches the day-ahead electricity spot prices of the Swedish price areas and stores them in
IoT Open, for today and, once they are published (about 13:00), for tomorrow.

<a href="https://commons.wikimedia.org/wiki/File:Hou710_ElectricityPriceArea.svg"><img align="right" width="220"
src="https://commons.wikimedia.org/wiki/Special:FilePath/Hou710_ElectricityPriceArea.svg?width=440"
alt="Map of the Nordic electricity price areas, with Sweden's SE1-SE4"></a>

| Area | Region      |
|------|-------------|
| SE1  | Luleå       |
| SE2  | Sundsvall   |
| SE3  | Stockholm   |
| SE4  | Malmö       |

<sub>Map: [Hou710](https://commons.wikimedia.org/wiki/File:Hou710_ElectricityPriceArea.svg), Wikimedia Commons,
[CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/). The Nordic price areas; the Swedish
borders have not changed since 2011.</sub>

<br clear="right">

## Sources

| Source | Resolution | Notes |
|--------|------------|-------|
| [elprisetjustnu.se](https://www.elprisetjustnu.se/elpris-api) (default) | 15 minutes | One request per area and day. |
| [mgrey.se](https://mgrey.se/espot) | 1 hour | One request per day for all areas. Since the move to 15-minute prices (1 October 2025) these are hourly averages. |

Both take the prices from ENTSO-E and agree: the hourly averages of the quarters differ by less than 0.1 öre.
When the chosen source has an error (no answer, not 200, not JSON), the day is fetched from the other one,
unless that is turned off. Prices that are simply not published yet are not looked for elsewhere.

## Settings

| Setting | Values | Default |
|---------|--------|---------|
| SE1, SE2, SE3, SE4 | include the area or not | - |
| Source | `elprisetjustnu` or `mgrey` | `elprisetjustnu` |
| Use the other source on errors | yes / no | yes |
| Publish the price right now | yes / no | yes |

## What is stored

The app creates one device, *Spotprices* (`device_type` = `Spotprice electricity`), and per chosen area:

| Function type | Topic | What |
|---------------|-------|------|
| `spot price` | `obj/spot/<area>/sek` | Every price of today and tomorrow, each with the start of its period as timestamp. Tomorrow's prices are stored ahead, with future timestamps. |
| `spot price now` | `obj/spot/<area>/sek/now` | The price of the current period, sent when a new period starts (only when *Publish the price right now* is on). |

The values are in SEK/kWh, without VAT, fees and taxes. Each function has the metadata `spot_market_area`
(`SE1`-`SE4`), `unit` (`SEK/kWh`), `spot_source` (the source's name) and `spot_resolution` (`15` or `60`, minutes).
Functions made by the first version of the app (same type, area and topic) are kept and get the new metadata.

### No duplicates

IoT Open keeps one point per function and timestamp: a point with exactly the same timestamp replaces the old one,
while one that differs by the smallest amount is stored as a second point. So the app:

- uses the exact start of each period as timestamp, worked out the same way every time (from the source's own
  times for elprisetjustnu.se, and local midnight plus whole hours for mgrey.se), whatever the time zone of the
  edge client;
- only sends a price again when it is new or has changed, while it runs;
- handles the days summer time starts and ends (92 and 100 quarters, 23 and 25 hours).

A restart sends today's and tomorrow's prices again, with the same timestamps, so they replace the stored ones.
Switching the source between 15 minutes and 1 hour does give points at other times: the hourly points and the
quarters then both remain for the days fetched with each.

### Fetching

The prices are fetched at start, then every hour. When today is missing, a source has an error, or tomorrow is not
out yet after 12:00, the next try is in 15 minutes. Prices older than two days are dropped from memory.

## Development

```sh
lua5.3 tests/test_app.lua
```

The tests run `app.lua` in a simulated edge client, with real answers of both sources in `tests/fixtures`,
including the days summer time starts and ends in 2026.

## Credits

Originally written by [mrejas](https://github.com/mrejas/edge-app-spot-prices-se) (MIT). Prices from
[elprisetjustnu.se](https://www.elprisetjustnu.se) and [mgrey.se](https://mgrey.se), data from ENTSO-E.
