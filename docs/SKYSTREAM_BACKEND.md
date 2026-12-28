# SkyStream backend (3.4.3)

YumeFlix's streaming backend follows SkyStream
(https://github.com/akashdh11/skystream), analyzed at its latest
`master` HEAD `f5523ae07d729b579be30976df8783a0b98c4559`
(2026-10-17, version 2.9.0). SkyStream is licensed under the
GNU General Public License v3.0; YumeFlix is a GPL-3.0 work and
keeps the same license. No SkyStream user interface or branding
is used — the UI is entirely YumeFlix's.

What was adopted from SkyStream's player (techniques and
parameters, implemented in YumeFlix's own code):

- libVLC (`packages/vlc_player`) is the primary player for every
  stream, HLS included, playing the origin URL direct — no
  chunk-proxy playlist rewriting.
- Read-ahead sized to about three minutes of video from the
  bitrate (one minute on mobile data, six for very high-bitrate
  files), capped by device memory tier
  (`skyStreamReadAheadMb` in
  `lib/features/player/domain/network_buffer.dart`).
- Playback starts once about a second has loaded
  (`kNetworkCachingMs = 1000`, `kBufferForPlayback = 1s`); the
  read-ahead fills silently in the background.
- Adaptive HLS rendition (`--adaptive-logic=rate`) steps down
  before a stall, not after.
- Streams recover by themselves: `--http-reconnect`, same-source
  retry, and a slow start is not abandoned early.

YumeFlix addition kept as fallback only: Media3 ExoPlayer
retries an HLS source once, at the resume point, if libVLC
cannot start it or its timestamps race (auto fast-forward).

## 3.4.4 player replacement (2026-12-29)
Device verdict 3.4.3: still fast-forwarding/skipping + lag. Full
SkyStream clone verified (master f5523ae, GPL-3.0) and compared
line-by-line. Divergences found in YumeFlix that SkyStream does
not have: double prefetch stream-filter (buffer reserved twice),
adaptive-logic=rate (SkyStream: predictive), no per-media
:adaptive-maxbuffer for HLS/DASH (SkyStream: ~180s), chunk cache
for direct files, ExoPlayer fallback + racing-detector engine
switch, prebuffer gate pausing playback, --clock-jitter/
--clock-synchro/--http-reconnect instance options,
drop-late-frames disabled. 3.4.4 removes/disables all of those:
libVLC only, origin-direct, SkyStream media options per media
(network-caching 1000 VOD/1500 live, adaptive-livedelay 8000,
adaptive-maxbuffer, prefetch ring direct files), predictive
adaptive, audiotrack aout. UI unchanged, no SkyStream UI/branding.
GPL-3.0: source available at DevDoodle-69/YumeFlix-uprated.

## 3.4.4 research pass (2026-12-29)
Applied: gentle recovery ladder matching SkyStream playback_recovery.dart
(nudge 10 s, recover 25 s; HLS/DASH never nudged — nudge seek discards
read-ahead and lands early, SkyStream 2026-10-15 research).
Verified already-correct: network-caching 1000 ms VOD / 1500 ms live
(SkyStream media_options.dart; HLS/DASH ignore it, libVLC fixes 1 s),
adaptive predictive + adaptive-maxbuffer, HW decode default on,
no BackdropFilter over video, 250 ms event throttle.
Rejected: network-caching 3000-5000 ms (delays start/track switch,
no HLS effect, contradicts SkyStream measured values);
Media3 LoadControl tuning (Exo removed, libVLC only);
vendoring SkyStream vlc_player fork wholesale (newer native surface/
picture-hold/start-gate machinery untested here — next pass only if
3.4.4 device test still skips).
