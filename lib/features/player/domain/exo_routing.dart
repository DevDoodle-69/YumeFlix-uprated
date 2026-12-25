/// YumeFlix 3.4.0 — which engine owns an attempt.
///
/// HLS (live or VOD) plays on native Media3 ExoPlayer: libVLC 3.0
/// races on discontinuous playlists however much is buffered ahead
/// (3.3.3 device video: 149-299 s ahead, still fast-forwarding,
/// timeline jumping backwards, stream ending early). ExoPlayer's
/// load control downloads the next moments silently in the
/// background and adapts the variant to the network, so no Dart
/// buffer gate or buffering popup applies to those attempts.
///
/// Everything else — direct files (parallel chunk cache), torrents,
/// local files, DASH, ClearKey-proxied streams — stays on libVLC.
library;

import 'chunk_engine.dart';

/// True when this attempt must open on ExoPlayer origin-direct.
bool exoEngineApplies({
  required SourceKind kind,
  required Uri uri,
  required bool isTorrent,
  required bool hasClearKey,
}) {
  if (isTorrent || hasClearKey) return false;
  if (kind == SourceKind.hls) return true;
  // Live HLS classifies as live; the playlist extension is the tell.
  final path = uri.path.toLowerCase();
  return path.endsWith('.m3u8') || path.endsWith('.m3u');
}

/// Media-option marker the Android plugin routes on. Kept beside
/// the routing rule so the two can never drift apart.
const String kExoEngineOption = ':yumeflix-engine=exoplayer';
