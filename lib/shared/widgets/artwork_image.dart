import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../core/network/http_defaults.dart';

/// Normalises an artwork URL coming from a provider plugin.
///
/// Plugins hand back whatever the source site used: protocol-relative
/// (`//image.tmdb.org/...`), plain-http links, surrounding whitespace
/// or quotes, spaces, backslashes, occasionally a bare TMDB path.
/// All of those fail or misbehave in the image stack even though the
/// artwork exists, so they are repaired here, once, for every
/// surface. This matters per-surface: home/Trending items arrive
/// TMDB-enriched with clean URLs, while search / details / library /
/// raw provider rails carry the plugin's own URL forms — which is
/// why posters could load on Trending and break in Search.
String normalizeArtworkUrl(String? raw) {
  var url = (raw ?? '').trim();
  // Plugins sometimes JSON-quote or wrap URLs.
  while (url.length >= 2 &&
      ((url.startsWith('"') && url.endsWith('"')) ||
          (url.startsWith("'") && url.endsWith("'")))) {
    url = url.substring(1, url.length - 1).trim();
  }
  if (url.isEmpty) return '';
  url = url.replaceAll('\\', '/').replaceAll(' ', '%20');
  if (url.startsWith('//')) url = 'https:$url';
  // Bare TMDB path ("/abc123.jpg", optionally with a query) — the API
  // returns poster_path like this and some plugins forward it.
  if (url.startsWith('/') && !url.startsWith('/data:')) {
    final path = url.split('?').first.toLowerCase();
    if (path.endsWith('.jpg') ||
        path.endsWith('.jpeg') ||
        path.endsWith('.png') ||
        path.endsWith('.webp')) {
      url = 'https://image.tmdb.org/t/p/w500$url';
    }
  }
  // Relative file path with no host ("posters/abc.jpg"): treat a
  // bare image filename as a TMDB path, the only host that serves
  // artwork by bare filename in this app.
  if (!url.contains('://') && !url.startsWith('data:')) {
    final path = url.split('?').first.toLowerCase();
    if ((path.endsWith('.jpg') ||
            path.endsWith('.jpeg') ||
            path.endsWith('.png') ||
            path.endsWith('.webp')) &&
        !path.contains('/')) {
      url = 'https://image.tmdb.org/t/p/w500/$url';
    }
  }
  // TMDB serves https everywhere; an http link only adds a redirect
  // (and a cleartext hop some networks refuse).
  if (url.startsWith('http://image.tmdb.org/')) {
    url = 'https://${url.substring('http://'.length)}';
  }
  return url;
}

/// Ordered fallback URLs for one artwork item: the normalised URL,
/// its https upgrade, and a smaller TMDB size. A surface that fails
/// on `original` (huge decode, CDN refusal) often succeeds on w780.
/// Whether [url] is safe to hand to the image stack at all.
///
/// Plugin artwork fields occasionally carry values that are not URLs
/// (a `data:` blob, a bare word, a string with illegal characters).
/// `CachedNetworkImage` parses its URL synchronously while building,
/// so one such value on the first hero slide threw during build and
/// the global error view replaced the hero until auto-advance moved
/// to the next slide (~6 s later — the "Restart App" flash on every
/// open). Unusable values are dropped here so the surface renders
/// its placeholder instead of an error.
@visibleForTesting
bool isLoadableArtworkUrl(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null) return false;
  if (uri.scheme != 'http' && uri.scheme != 'https') return false;
  return uri.host.isNotEmpty;
}

List<String> artworkUrlCandidates(String? raw) {
  final url = normalizeArtworkUrl(raw);
  if (url.isEmpty || !isLoadableArtworkUrl(url)) return const [];
  final candidates = <String>[url];
  if (url.startsWith('http://')) {
    candidates.add('https://${url.substring('http://'.length)}');
  }
  if (url.contains('image.tmdb.org/t/p/original/')) {
    candidates.add(url.replaceFirst('/t/p/original/', '/t/p/w780/'));
  } else if (url.contains('image.tmdb.org/t/p/w1280/')) {
    candidates.add(url.replaceFirst('/t/p/w1280/', '/t/p/w780/'));
  }
  return candidates.toSet().toList();
}

/// The one artwork loader for poster/backdrop/cast surfaces.
///
/// Primary path is [CachedNetworkImage] with the app-wide browser
/// User-Agent (several artwork CDNs refuse Dart's default UA, which
/// is how metadata can load while every poster 403s). On error it
/// walks [artworkUrlCandidates] through plain [Image.network] —
/// which needs no cache database (emulator images where sqflite
/// cannot open otherwise break *every* image at once) — before
/// giving up to [errorWidget]. Every surface (hero, fan, rails,
/// search, details, library) goes through this one loader so URL
/// forms and headers can never diverge per screen again.
class ArtworkImage extends StatefulWidget {
  final String? imageUrl;
  final BoxFit fit;
  final double? width;
  final double? height;
  final int? memCacheWidth;
  final Widget Function(BuildContext context)? placeholder;
  final Widget Function(BuildContext context)? errorWidget;
  final Alignment alignment;

  const ArtworkImage({
    super.key,
    required this.imageUrl,
    this.fit = BoxFit.cover,
    this.width,
    this.height,
    this.memCacheWidth,
    this.placeholder,
    this.errorWidget,
    this.alignment = Alignment.center,
  });

  static const Map<String, String> headers = {
    'User-Agent': kDefaultBrowserUserAgent,
    'Accept': 'image/avif,image/webp,image/png,image/jpeg,*/*',
  };

  @override
  State<ArtworkImage> createState() => _ArtworkImageState();
}

class _ArtworkImageState extends State<ArtworkImage> {
  /// Index into the candidate list currently being tried via the
  /// uncached path; -1 = still on the cached primary.
  int _fallbackIndex = -1;

  @override
  void didUpdateWidget(covariant ArtworkImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.imageUrl != widget.imageUrl) _fallbackIndex = -1;
  }

  Widget _error(BuildContext context) =>
      widget.errorWidget?.call(context) ??
      SizedBox(width: widget.width, height: widget.height);

  @override
  Widget build(BuildContext context) {
    // Artwork must never throw into the tree: a bad plugin URL once
    // turned the whole hero into the global error view on startup.
    // Any synchronous failure in the image stack degrades to the
    // surface's placeholder.
    try {
      return _build(context);
    } catch (_) {
      return _error(context);
    }
  }

  Widget _build(BuildContext context) {
    final candidates = artworkUrlCandidates(widget.imageUrl);
    if (candidates.isEmpty) return _error(context);

    if (_fallbackIndex >= 0) {
      if (_fallbackIndex >= candidates.length) return _error(context);
      return Image.network(
        candidates[_fallbackIndex],
        headers: ArtworkImage.headers,
        fit: widget.fit,
        width: widget.width,
        height: widget.height,
        alignment: widget.alignment,
        cacheWidth: widget.memCacheWidth,
        errorBuilder: (context, _, _) {
          // Advance to the next candidate after this frame; calling
          // setState during build is illegal.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) setState(() => _fallbackIndex++);
          });
          return widget.placeholder?.call(context) ?? _error(context);
        },
      );
    }

    return CachedNetworkImage(
      imageUrl: candidates.first,
      httpHeaders: ArtworkImage.headers,
      fit: widget.fit,
      width: widget.width,
      height: widget.height,
      alignment: widget.alignment,
      memCacheWidth: widget.memCacheWidth,
      fadeInDuration: const Duration(milliseconds: 180),
      placeholder: widget.placeholder == null
          ? null
          : (context, _) => widget.placeholder!(context),
      errorWidget: (context, _, _) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _fallbackIndex < 0) {
            setState(() => _fallbackIndex = 0);
          }
        });
        return widget.placeholder?.call(context) ?? _error(context);
      },
    );
  }
}
