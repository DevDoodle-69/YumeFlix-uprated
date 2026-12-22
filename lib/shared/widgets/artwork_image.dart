import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../core/network/http_defaults.dart';

/// Normalises an artwork URL coming from a provider plugin.
///
/// Plugins hand back whatever the source site used: protocol-relative
/// (`//image.tmdb.org/...`), plain-http TMDB links, surrounding
/// whitespace, occasionally a bare TMDB path. All of those fail or
/// misbehave in the image stack even though the artwork exists, so
/// they are repaired here, once, for every surface.
@visibleForTesting
String normalizeArtworkUrl(String? raw) {
  var url = (raw ?? '').trim();
  if (url.isEmpty) return '';
  if (url.startsWith('//')) url = 'https:$url';
  // Bare TMDB path ("/abc123.jpg") — the API returns poster_path like
  // this and some plugins forward it untouched.
  if (url.startsWith('/') && !url.startsWith('/data:')) {
    final lower = url.toLowerCase();
    if (lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.png') ||
        lower.endsWith('.webp')) {
      url = 'https://image.tmdb.org/t/p/w500$url';
    }
  }
  // TMDB serves https everywhere; an http link only adds a redirect
  // (and a cleartext hop some networks refuse).
  if (url.startsWith('http://image.tmdb.org/')) {
    url = 'https://${url.substring('http://'.length)}';
  }
  return url;
}

/// The one artwork loader for poster/backdrop/cast surfaces.
///
/// Primary path is [CachedNetworkImage] with the app-wide browser
/// User-Agent (several artwork CDNs refuse Dart's default UA, which
/// is how metadata can load while every poster 403s). If the cached
/// path errors — CDN refusal, or the on-disk cache itself being
/// unavailable (seen on emulator images where sqflite cannot open,
/// which otherwise breaks *every* image at once) — it retries once
/// through plain [Image.network], which needs no cache database,
/// before giving up to [errorWidget].
class ArtworkImage extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final url = normalizeArtworkUrl(imageUrl);
    if (url.isEmpty) {
      return errorWidget?.call(context) ??
          SizedBox(width: width, height: height);
    }
    return CachedNetworkImage(
      imageUrl: url,
      httpHeaders: headers,
      fit: fit,
      width: width,
      height: height,
      alignment: alignment,
      memCacheWidth: memCacheWidth,
      fadeInDuration: const Duration(milliseconds: 180),
      placeholder: placeholder == null
          ? null
          : (context, _) => placeholder!(context),
      errorWidget: (context, _, _) => Image.network(
        url,
        headers: headers,
        fit: fit,
        width: width,
        height: height,
        alignment: alignment,
        cacheWidth: memCacheWidth,
        errorBuilder: (context, _, _) =>
            errorWidget?.call(context) ??
            SizedBox(width: width, height: height),
      ),
    );
  }
}
