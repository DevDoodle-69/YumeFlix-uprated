import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Retained for API compatibility only. Since 2.7.0 — and still in
/// 3.0 — artwork is never sampled for colour: no colour wash, no
/// surface tinting, no accent derived from poster art. The canvas is
/// always the single charcoal-navy [YumeDesign.background], the only
/// accent is the muted sage green in [YumeDesign.accent], and glass
/// stays neutral over whatever artwork is behind it. Nothing in the
/// app sets this provider any more, and [extractArtworkAccent] always
/// returns null.
class ArtworkAccentNotifier extends Notifier<Color?> {
  @override
  Color? build() => null;

  void setAccent(Color? accent) => state = accent;
}

final artworkAccentProvider = NotifierProvider<ArtworkAccentNotifier, Color?>(
  ArtworkAccentNotifier.new,
);

/// Artwork is never sampled for colour. Kept so existing call sites
/// keep compiling; always resolves to null.
Future<Color?> extractArtworkAccent(String url) async => null;
