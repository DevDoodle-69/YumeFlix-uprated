# YumeFlix TV — ANR / watchdog / focus / player notes

Research applied (2026-12-29):
- Android ANR: input dispatch timeout is main-thread blocking (~5 s).
  No blocking I/O, lock waits, or heavy rendering on main. libVLC media
  swap/stop/release run on a serial background executor; Media3 stays
  on main per its threading contract; Dart resolve/probe work is async
  with timeouts and cancellation generations.
- TV focus is explicit state, not default search: rail restore,
  hero UP to extension dropdown, dropdown BACK restore, first-open
  Continue autofocus, stable card keys so async reloads do not lose
  or jump focus.
- Player: Media3 primary on TV for HLS/direct/live, libVLC same-source
  fallback pre-frame, then next server. Pending-play until surface
  attach, idempotent detach, ordered release (pause/detach main,
  stop/release background), HW decode with software fallback,
  network-caching 1500 ms TV, image cache cleared before decode,
  no full-screen blur on low-RAM TV.
- Watchdogs: getting-links 12 s soft refresh (clear flow cache/state,
  retry in same window, never kick user out, max 2 then in-app error),
  first-frame/stall/frozen-frame ladders with recovery ceiling.
- Motion: little fade only on TV (hero 250 ms crossfade, focus ring/
  label fade); no stagger, magnification, or Ken Burns.
