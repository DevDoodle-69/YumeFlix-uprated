import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../core/config/tmdb_config.dart';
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
  return _canonicalTmdbSize(url);
}

/// One size per artwork kind, whatever size the source used.
///
/// The same poster arrived as w500 from a rail, w780 from details
/// (TV profile), w342 from a plugin — three cache keys for one
/// image, so navigating re-downloaded and swapped it (the flicker).
/// Poster-ish sizes canonicalise to [TmdbConfig.posterSizeUrl]'s
/// size, backdrop sizes to [TmdbConfig.backdropSizeUrl]'s, profile
/// sizes to [TmdbConfig.profileSizeUrl]'s, so every surface asks
/// for byte-identical URLs for the same artwork. The fallback
/// ladder in [artworkUrlCandidates] still walks down on error.
String _canonicalTmdbSize(String url) {
  final match = RegExp(
    r'^(https://image\.tmdb\.org/t/p/)(w185|w342|w500|w780|w1280|h632|original)(/.*)$',
  ).firstMatch(url);
  if (match == null) return url;
  final size = match.group(2)!;
  final canonical = switch (size) {
    'w342' || 'w500' || 'w780' => TmdbConfig.posterSizeUrl.split('/').last,
    'w1280' || 'original' => TmdbConfig.backdropSizeUrl.split('/').last,
    _ => TmdbConfig.profileSizeUrl.split('/').last,
  };
  if (canonical == size) return url;
  return '${match.group(1)}$canonical${match.group(3)}';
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
  // https first: a plain-http poster is refused outright by cleartext
  // policy on some networks/devices while the same host serves https
  // fine — trying http first burned the primary attempt and, when the
  // failure was cached, left list posters as placeholders for good
  // even though hero backdrops (already https) loaded.
  final candidates = <String>[];
  if (url.startsWith('http://')) {
    candidates.add('https://${url.substring('http://'.length)}');
  }
  candidates.add(url);
  // TMDB size ladder: a size the CDN/network refuses or that times
  // out (original/w1280 backdrops, w500 posters on a throttled or
  // partially-blocked host) often succeeds one rung down. Walk down
  // to w185 before giving up — a small poster beats a placeholder.
  const ladder = ['original', 'w1280', 'w780', 'w500', 'w342', 'w185'];
  for (var i = 0; i < ladder.length - 1; i++) {
    if (url.contains('image.tmdb.org/t/p/${ladder[i]}/')) {
      for (var j = i + 1; j < ladder.length; j++) {
        candidates.add(
          url.replaceFirst('/t/p/${ladder[i]}/', '/t/p/${ladder[j]}/'),
        );
      }
      break;
    }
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
  final int? memCacheHeight;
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
    this.memCacheHeight,
    this.placeholder,
    this.errorWidget,
    this.alignment = Alignment.center,
  });

  /// Per-attempt stall deadline; see _ArtworkImageState.
  static const Duration attemptTimeout = Duration(seconds: 6);

  static const Map<String, String> headers = {
    'User-Agent': kDefaultBrowserUserAgent,
    'Accept': 'image/avif,image/webp,image/png,image/jpeg,*/*',
  };

  @override
  State<ArtworkImage> createState() => _ArtworkImageState();
}

class _ArtworkImageState extends State<ArtworkImage>
    with WidgetsBindingObserver {
  /// Index into the candidate list currently being tried via the
  /// uncached path; -1 = still on the cached primary.
  int _fallbackIndex = -1;

  /// Whole-chain retry rounds. A host that is briefly unreachable
  /// (emulator network settling, CDN hiccup, ISP block lifting)
  /// used to leave the placeholder up for the life of the widget —
  /// list posters stayed broken for minutes while hero art, loaded
  /// later or from cache, was fine. The chain now retries with
  /// backoff, and again when the app resumes, before the error
  /// placeholder is allowed to settle.
  int _round = 0;
  static const int _maxRounds = 3;
  Timer? _retryTimer;
  bool _exhausted = false;

  /// Per-attempt load deadline (3.2.2). The chain only advanced on
  /// an *error*; a CDN/emulator network that accepts and then
  /// stalls produced neither image nor error, so search/details/
  /// fan posters sat on the placeholder forever while smaller
  /// cast art and some backdrops loaded. A stalled attempt now
  /// times out and walks to the next candidate (smaller TMDB
  /// rung), exactly like a failed one.
  static const Duration attemptTimeout = ArtworkImage.attemptTimeout;
  Timer? _attemptTimer;
  bool _attemptLoaded = false;
  String? _attemptKey;

  /// Dedupe for error callbacks: Image.network's errorBuilder runs
  /// on every rebuild while the error stands, and each rebuild
  /// (search streaming, scroll) scheduled another advance —
  /// burning candidates and retry rounds in seconds and settling
  /// on the fallback tile even on a merely slow network.
  String? _advanceScheduledFor;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    _retryTimer?.cancel();
    _attemptTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Coming back to the app is a natural retry point: network may
    // have changed while backgrounded.
    if (state == AppLifecycleState.resumed && _exhausted) {
      _restart();
    }
  }

  void _restart() {
    _retryTimer?.cancel();
    _attemptTimer?.cancel();
    _attemptKey = null;
    _advanceScheduledFor = null;
    if (!mounted) return;
    setState(() {
      _fallbackIndex = -1;
      _round = 0;
      _exhausted = false;
    });
  }

  /// Arms the stall deadline for the attempt identified by [key]
  /// (round + candidate). Called from build; a no-op while the
  /// same attempt is already armed or has loaded.
  void _armAttemptTimeout(String key, int candidateCount) {
    if (_attemptKey == key) return;
    _attemptKey = key;
    _attemptLoaded = false;
    _advanceScheduledFor = null;
    _attemptTimer?.cancel();
    _attemptTimer = Timer(attemptTimeout, () {
      if (!mounted || _attemptLoaded || _attemptKey != key) return;
      _advance(candidateCount);
    });
  }

  void _markLoaded() {
    _attemptLoaded = true;
    _attemptTimer?.cancel();
  }

  /// Schedules one advance for attempt [key]; repeat error
  /// callbacks for the same attempt are ignored.
  void _scheduleAdvance(String key, int candidateCount) {
    if (_advanceScheduledFor == key) return;
    _advanceScheduledFor = key;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _attemptKey == key) _advance(candidateCount);
    });
  }

  /// One candidate failed: advance, or schedule the next round.
  void _advance(int candidateCount) {
    if (!mounted) return;
    if (_fallbackIndex + 1 < candidateCount) {
      setState(() => _fallbackIndex++);
      return;
    }
    if (_round + 1 < _maxRounds) {
      _round++;
      // Placeholder (shimmer) while waiting, not the error tile:
      // we have not given up yet.
      setState(() => _exhausted = false);
      _retryTimer?.cancel();
      _retryTimer = Timer(Duration(seconds: 2 * _round), () {
        if (mounted) setState(() => _fallbackIndex = -1);
      });
      // Park past the end so build shows the placeholder meanwhile.
      _fallbackIndex = candidateCount;
    } else {
      setState(() => _exhausted = true);
    }
  }

  @override
  void didUpdateWidget(covariant ArtworkImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.imageUrl != widget.imageUrl) {
      _retryTimer?.cancel();
      _attemptTimer?.cancel();
      _attemptKey = null;
      _advanceScheduledFor = null;
      _fallbackIndex = -1;
      _round = 0;
      _exhausted = false;
    }
  }

  Widget _error(BuildContext context) =>
      widget.errorWidget?.call(context) ??
      Container(
        width: widget.width,
        height: widget.height,
        decoration: BoxDecoration(
          color: const Color(0xFF161A22),
          border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
        ),
        child: const Center(
          child: Icon(Icons.movie_outlined, color: Colors.white38, size: 32),
        ),
      );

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
      if (_fallbackIndex >= candidates.length) {
        // Between retry rounds show the loading placeholder; the
        // error tile only once every round is exhausted.
        return _exhausted
            ? _error(context)
            : (widget.placeholder?.call(context) ?? _error(context));
      }
      final attemptKey = '$_round-$_fallbackIndex';
      _armAttemptTimeout(attemptKey, candidates.length);
      return Image.network(
        candidates[_fallbackIndex],
        // Keyed by round so a retry really re-requests instead of
        // reusing the failed image stream.
        key: ValueKey('artwork-$_round-$_fallbackIndex'),
        headers: ArtworkImage.headers,
        fit: widget.fit,
        width: widget.width,
        height: widget.height,
        alignment: widget.alignment,
        cacheWidth: widget.memCacheWidth,
        cacheHeight: widget.memCacheHeight,
        // Keep the last decoded frame while a retry candidate loads:
        // without this every fallback switch flickers through the
        // placeholder even when a picture was already on screen.
        gaplessPlayback: true,
        frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
          if (frame != null || wasSynchronouslyLoaded) _markLoaded();
          return child;
        },
        errorBuilder: (context, _, _) {
          _scheduleAdvance(attemptKey, candidates.length);
          return widget.placeholder?.call(context) ?? _error(context);
        },
      );
    }

    final attemptKey = '$_round-cached';
    _armAttemptTimeout(attemptKey, candidates.length);
    return CachedNetworkImage(
      key: ValueKey('artwork-cached-$_round'),
      imageUrl: candidates.first,
      httpHeaders: ArtworkImage.headers,
      fit: widget.fit,
      width: widget.width,
      height: widget.height,
      alignment: widget.alignment,
      memCacheWidth: widget.memCacheWidth,
      memCacheHeight: widget.memCacheHeight,
      maxWidthDiskCache: widget.memCacheWidth,
      maxHeightDiskCache: widget.memCacheHeight,
      // No flicker through the placeholder when the URL/candidate changes.
      useOldImageOnUrlChange: true,
      fadeInDuration: const Duration(milliseconds: 120),
      imageBuilder: (context, imageProvider) {
        _markLoaded();
        return Image(
          image: imageProvider,
          fit: widget.fit,
          width: widget.width,
          height: widget.height,
          alignment: widget.alignment,
        );
      },
      placeholder: widget.placeholder == null
          ? null
          : (context, _) => widget.placeholder!(context),
      errorWidget: (context, _, _) {
        if (_advanceScheduledFor == attemptKey) {
          return widget.placeholder?.call(context) ?? _error(context);
        }
        _advanceScheduledFor = attemptKey;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || _fallbackIndex >= 0) return;
          // Evict the failed entry so the retry round re-requests
          // instead of replaying the cached failure.
          PaintingBinding.instance.imageCache.evict(
            CachedNetworkImageProvider(
              candidates.first,
              headers: ArtworkImage.headers,
            ),
          );
          setState(() => _fallbackIndex = 0);
        });
        return widget.placeholder?.call(context) ?? _error(context);
      },
    );
  }
}
