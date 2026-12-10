# Shared venue code (master copies)

The master copies of the code shared by the EZTiger apps for:

- venue branding
- promo slides
- the ticker feed

The apps share data through `Documents\EZTiger Venues`.

| File | What it does |
|---|---|
| `eztiger_venue.py` | Reads and saves venues, promos and the ticker. Serves `/venue/...` (`active.json`, `promos.json`, `ticker.json`, pictures). |
| `venue.js` | `EZVenue`: the branding panel, screen branding, `promoShow`, `promoPanel` and the `ticker()` strip. |

Each app keeps its own copy:

- Music Bingo: `desktop\eztiger_venue.py`, and `venue.js` in the root
- EZTiger Games: `eztiger_venue.py`, and `web\venue.js`
- EZTiger Home and Bar: `eztiger_venue.py`, and `web\venue.js`

The copies differ from the masters only in the `APP_NAMES` line. Make a change here first, then apply it to each copy, keeping that copy's own `APP_NAMES`.

EZTiger Pro Karaoke reads the same files in Dart (`app/lib/venue.dart`, `promos.dart`, `ticker.dart`).
