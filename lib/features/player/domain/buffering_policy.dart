/// When playback may start, and when it must wait for chunks (3.2.0).
///
/// Professional players do not start the clock the moment the first frame
/// decodes. ExoPlayer/Media3's DefaultLoadControl separates the thresholds:
/// bufferForPlayback (2.5 s by default), bufferForPlaybackAfterRebuffer
/// (5 s — higher, hysteresis, so a player that just stalled does not restart
/// on a thimbleful and stall again), and a min/max buffer band the loader
/// keeps filled ahead of the playhead. Akamai's VOD guidance is to raise
/// that band and keep it full: bursty refill is what stalls.
///
/// The viewer here asked for the deliberate version of that trade: open,
/// wait a few moments while chunks load, then play smoothly. So the start
/// threshold is larger than ExoPlayer's default (10 s of media ahead), the
/// rebuffer threshold larger still (15 s), and both are capped by a wait
/// ceiling — a source too slow to ever reach the threshold must still play
/// eventually, with the status line saying so, rather than spinner forever.
/// The read-ahead window itself (prefetch, tier-capped in network_buffer)
/// is what holds the 60-120 s ahead once playing; this policy only decides
/// when the clock may run.
///
/// 3.4.3: thresholds follow SkyStream latest — a video starts once
/// about a second of it has loaded, and the ~3-minute read-ahead
/// (network_buffer.dart) does the smoothing in the background.
/// The old 10 s/15 s pause-hold gate could not work on libVLC:
/// pausing does not fill its buffer, so the hold only froze the
/// picture while the clock ran. The gate is now a short anti-race
/// hold after a stall, nothing more.
///
/// Everything here is pure so the gate can be tested without an engine.
library;

/// Which wait the gate is in.
enum BufferGatePhase {
  /// No gate: playback may run.
  none,

  /// First picture confirmed, holding for the start threshold.
  initial,

  /// Playback stalled; holding for the (higher) rebuffer threshold.
  rebuffer,
}

/// Media that must be buffered ahead before first playback starts.
///
/// Deliberately above ExoPlayer's 2.5 s default: the explicit product
/// preference is a short chunk-loading wait over start-then-stall.
const Duration kBufferForPlayback = Duration(seconds: 1);

/// Media that must be buffered ahead before resuming after a stall.
/// Higher than [kBufferForPlayback] — hysteresis. Restarting on the same
/// amount that just ran dry guarantees the next stall seconds later.
const Duration kBufferAfterRebuffer = Duration(seconds: 3);

/// Longest the initial gate may hold, whatever the buffer says. A source
/// delivering slower than realtime will never reach 10 s ahead; past this
/// the honest move is to play and let failover judge it.
const Duration kInitialBufferCeiling = Duration(seconds: 6);

/// Longest a rebuffer gate may hold before resuming anyway.
const Duration kRebufferCeiling = Duration(seconds: 8);

/// How long the gate tolerates *unknown* buffered-ahead (stats unavailable
/// or the estimator refusing) before releasing. Unknown must never become
/// a permanent hold: some backends keep no counters at all.
const Duration kUnknownBufferGrace = Duration(seconds: 3);

/// The threshold for [phase].
Duration bufferThresholdFor(BufferGatePhase phase) => switch (phase) {
  BufferGatePhase.none => Duration.zero,
  BufferGatePhase.initial => kBufferForPlayback,
  BufferGatePhase.rebuffer => kBufferAfterRebuffer,
};

/// Whether the gate may release and let the clock run.
///
/// [ahead] is estimated media buffered ahead of the playhead, or null when
/// unknown. [waited] is how long this gate has held. [remaining] is media
/// left to play when known: near the end there may not be a threshold's
/// worth of media left in the file, and holding for chunks that do not
/// exist would hang the ending.
bool bufferGateReleases({
  required BufferGatePhase phase,
  required Duration? ahead,
  required Duration waited,
  Duration? remaining,
}) {
  if (phase == BufferGatePhase.none) return true;
  final ceiling = phase == BufferGatePhase.initial
      ? kInitialBufferCeiling
      : kRebufferCeiling;
  if (waited >= ceiling) return true;
  if (ahead == null) return waited >= kUnknownBufferGrace;
  final threshold = bufferThresholdFor(phase);
  if (ahead >= threshold) return true;
  // Everything left is already buffered: nothing more is coming.
  if (remaining != null && remaining > Duration.zero && ahead >= remaining) {
    return true;
  }
  return false;
}

/// Honest buffering progress for the status line: 0-100 toward the
/// threshold, or null when ahead is unknown (show no number rather than
/// invent one).
int? bufferGatePercent({
  required BufferGatePhase phase,
  required Duration? ahead,
}) {
  if (phase == BufferGatePhase.none || ahead == null) return null;
  final threshold = bufferThresholdFor(phase).inMilliseconds;
  if (threshold <= 0) return 100;
  return (ahead.inMilliseconds * 100 ~/ threshold).clamp(0, 100);
}

/// Whether the position is advancing faster than the clock allows — the
/// "fast forwarding automatically" signature.
///
/// After a stall, a starved decoder handed a burst of late data drops
/// frames to catch the audio clock (--drop-late-frames / --skip-frames),
/// which reads on screen as the film fast-forwarding. The cure is the
/// rebuffer gate (hold until chunks are ahead, then resume at 1x), but
/// the detector is what proves it happened and re-arms that gate.
///
/// Pure arithmetic: [positionAdvance] over [wallElapsed] at [speed].
/// Seeks are the caller's to exclude — a seek is a jump the viewer asked
/// for. A deliberate speed above 1x is also excluded: that fast-forward
/// was requested.
bool isCatchUpFastForward({
  required Duration positionAdvance,
  required Duration wallElapsed,
  required double speed,
}) {
  if (wallElapsed < const Duration(seconds: 2)) return false;
  if (speed > 1.01) return false;
  final expectedMs = wallElapsed.inMilliseconds * (speed <= 0 ? 1.0 : speed);
  if (expectedMs <= 0) return false;
  // 25% fast over a 2 s+ window is beyond timestamp wobble and the
  // position-reporting granularity of any build we ship (3.3.1: the
  // 3s/35% window let racing scenes run too long before the hold).
  return positionAdvance.inMilliseconds > expectedMs * 1.25;
}

/// Whether buffer health alone warrants stepping the adaptive ceiling
/// down a rung *before* the stall, rather than after it.
///
/// ABR practice is asymmetric: down instantly on a collapsing buffer, up
/// only after sustained health (libVLC's `rate` logic owns the up side).
/// [ahead] under [kStepDownBufferFloor] while playing, on a source old
/// enough to have filled a buffer, is a rendition the link cannot
/// sustain. The caller bounds this with a cooldown and the rung floor.
const Duration kStepDownBufferFloor = Duration(seconds: 4);

bool bufferHealthWantsStepDown({
  required Duration? ahead,
  required Duration attemptAge,
  required bool isLive,
}) {
  if (isLive || ahead == null) return false;
  // The opening seconds are the gate's business, not a verdict on the rung.
  if (attemptAge < const Duration(seconds: 10)) return false;
  return ahead < kStepDownBufferFloor;
}
