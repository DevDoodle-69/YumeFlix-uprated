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
