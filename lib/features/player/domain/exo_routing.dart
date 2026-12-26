/// YumeFlix 3.4.3 — SkyStream player backend, ExoPlayer as fallback.
///
/// SkyStream latest (akashdh11/skystream f5523ae, GPL-3.0) plays
/// everything on its vendored libVLC player: origin URL direct,
/// ~3-minute bitrate-sized prefetch read-ahead, ~1 s to first
/// picture, adaptive rendition stepping down before a stall.
/// YumeFlix 3.4.3 adopts that as the primary backend for every
/// stream, HLS included — no chunk-proxy playlist rewrite (the
/// 3.3.x racing cause) and no ExoPlayer-first routing (the 3.4.1
/// "nothing is working" cause).
///
/// Media3 ExoPlayer stays only as the same-source fallback for an
/// HLS stream libVLC cannot start or starts racing on: its HLS
/// stack handles discontinuous playlists differently, so it is the
/// right second engine, not the first.
library;

import 'chunk_engine.dart';

/// True only when this attempt is the ExoPlayer fallback retry of
/// an HLS stream. Primary attempts always return false: libVLC
/// (SkyStream's player) owns them.
bool exoEngineApplies({
  required SourceKind kind,
  required Uri uri,
  required bool isTorrent,
  required bool hasClearKey,
  bool exoFallback = false,
}) {
  if (!exoFallback || isTorrent || hasClearKey) return false;
  if (kind == SourceKind.hls) return true;
  // Live HLS classifies as live; the playlist extension is the tell.
  final path = uri.path.toLowerCase();
  return path.endsWith('.m3u8') || path.endsWith('.m3u');
}

/// Media-option marker the Android plugin routes on. Kept beside
/// the routing rule so the two can never drift apart.
const String kExoEngineOption = ':yumeflix-engine=exoplayer';
