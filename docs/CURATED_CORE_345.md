# YumeFlix 3.4.5 — Curated Hindi core + winter theme

Player engine unchanged from 3.4.4 (SkyStream-style libVLC origin-direct,
no chunk pre-download). UI style unchanged (glass, no neon).

## Curated first open
- First open installs a curated core (max 16 providers) instead of all
  ~66 repository extensions. Hindi/dual-audio providers for the picked
  language rank first; down providers and anime/live-only providers do
  not take core slots while alternatives exist.
- First-open language pick (Hindi first, then English/Bengali/Urdu/
  Tamil/Telugu/Malayalam/Kannada/Marathi/Punjabi/All), persisted; it
  becomes the preferred audio language.
- Extension packs are opt-in only: Anime, Live TV, Regional, Everything.
  Toggle during setup or install later from Settings > Extension packs.

## Health, dedup, ranking
- Health probe gate policy (`health_probe_gate.dart`, unit-tested):
  bounded concurrency (5), per-source timeout 2.5 s, overall deadline
  5 s, fail-open (proven-dead sources are held back only when a
  live/unmeasured source remains). The live paths apply the same policy
  without double-probing: the resolver's existing probe race gates
  playback, and the sources sheet probes gate what is shown.
- Health scoring 0–100 (latency + throughput) feeds source ranking;
  fastest healthy wins within the existing quality-priority penalty.
- Sources sheet probes with a 2.5 s timeout, 45 s probe-cache TTL,
  latency measured; rows rank live > Hindi/dual fit > health > quality,
  with Hindi / Dual Audio / Multi Audio badges from advertised labels.
- Dedup: plugins (package + name, highest version), search results
  (normalised title + year + type, richest copy kept), streams
  (normalised URL, tracking params stripped, signed params kept).
- Audio/subtitle track matching shared with source ranking: declared
  language tag > name mention > dual/multi; no match leaves the engine
  default.

## Playback extras
Already present before 3.4.5: exact resume position (ms, with
near-start/near-end suppression), next-episode countdown + auto-next
(15 s card), side-car preferred-subtitle matching, mobile/Wi-Fi quality
preferences, in-session track memory across reopens.

Added in 3.4.5:
- Sleep timer in player controls: 15/30/45/60/90 min or end of episode.
- Data saver quality cap (Settings): explicit cap on any network,
  applied at-or-below in source ranking with non-empty fallback.
- Preferred subtitle language persisted (was reset to English every
  launch) and auto-selected on embedded tracks too, respecting the
  subtitles-Off default and per-series picks.
- Remember playback speed + audio/subtitle track per series, persisted
  across episodes and restarts (language+name identity, never stale ids).
  Hold-to-boost 2x is deliberately not persisted.

## Winter theme
- Auto-active 10 December – 25 January every year; stops by itself
  after 25 January, returns next 10 December. Settings > Appearance >
  Winter theme: Auto / On / Off.
- Researched Flutter snowfall packages (snow_fall_animation,
  winter_theme, atmospheric_particles, snowfall_or_anythings on
  pub.dev): all CustomPainter particle fields defaulting to 150–200
  flakes. Own implementation instead: 36 flakes phone / 16 TV-low-end,
  four shapes (round, crystal, diamond, branch), wind sway, frozen top
  edge + corner crystals + bottom drift accents, all subtle.
- Interactive: tap scatters nearby flakes, drag creates a gust and
  flakes drift from the pointer. Pointer events pass through to the UI.
- Guards: never over the player route, paused when app not resumed,
  reduced-motion renders nothing, TV/low-end half-rate physics.

## Winter theme (3.4.5)

Light interactive snow over the browsing UI, auto-active
10 December–25 January every year, Settings override Auto/On/Off
(`winter_theme_mode`). Own implementation (researched pub.dev snow
packages — `snow_fall_animation`, `winter_theme`,
`atmospheric_particles`, `simple_snowfall`; all default to 150–200
flakes, no dependency taken, no code copied):

- Physics: gravity vs drag with size/depth terminal velocity, wind
  gust waves + turbulence sway, rotation/tumble, parallax depth
  layers (far flakes smaller/slower), melt shrink/fade near the
  bottom, snow caps that grow on the top edge and glass dock then
  shed as falling clumps, finger repel + vortex, tap burst.
- Details: frost vignette corners, corner crystals, icy rim on the
  dock, breath-cold top gradient, sparkle glints, night halo glow,
  day blue-grey flakes. No footprints, no shake permission.
- Performance: single ticker, cached sprite pictures per shape,
  36 flakes phone / 16 TV-low-end (half-rate physics there), paused
  over the player route (never over player controls), in background,
  and under reduced-motion. Card-edge accumulation is approximated
  by the dock/top caps — the overlay does not know card positions.
- Verified visually: `test/winter_snow_golden_test.dart` day/night
  goldens in `test/goldens/`.

## Release notifications (3.4.5)

New movie/series/Hindi releases as local notifications with cover
image (big picture + thumbnail), description, tap opens TMDB details.

- `flutter_local_notifications` 23.2.0 + `workmanager` 0.10.11.
- Periodic WorkManager check every 6 hours (network constraint,
  exponential backoff) against TMDB now-playing / on-the-air / Hindi
  discover (last 45 days). **No server push** — Android's floor is
  15 minutes and the OS may batch/delay; a release is announced at
  the next check, not instantly. Stated in Settings copy.
- Seen-ID dedup persisted in SharedPreferences (background isolate
  cannot read the Hive settings box; the effective TMDB key is
  mirrored there at boot). First check seeds silently — no backlog
  spam. Max 3 notifications per check, most popular first.
- Settings → Notifications: master toggle (requests Android 13+
  POST_NOTIFICATIONS exactly on enable; denied = stays off with an
  explanation), categories Movies/Series/Hindi, quiet hours
  (default 11 PM–7 AM; checks defer without marking seen).
- Manifest: POST_NOTIFICATIONS, RECEIVE_BOOT_COMPLETED, WAKE_LOCK
  already present; compileSdk 37 / targetSdk 36 satisfy the plugin.
- Android only; desktop/TV no-op. Not device-tested yet.
