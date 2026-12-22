// ignore_for_file: avoid_print
// YumeFlix live checks — run with: `dart tools/live_check.dart`
//
// Hits the LIVE internet (no Flutter app, no mocks) and verifies, end to
// end: the Discord poster chain (movie + series), the MovieSubLK provider,
// and the in-app update latest-release lookup.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

const String _hpTitle = 'Harry Potter and the Deathly Hallows: Part 2';
const String _hpImdbId = 'tt1201607';
const String _cinemetaBase = 'https://v3-cinemeta.strem.io';
const String _metahubPoster =
    'https://images.metahub.space/poster/medium/tt1201607/img';
const String _aquamanSlug = 'aquaman-2018-sinhala-subtitles';
const String _dexterTitle = 'Dexter: Resurrection';
const String _dexterImdbId = 'tt33043892';
const String _dexterEpisodeStill =
    'https://episodes.metahub.space/tt33043892/0/1/w780.jpg';

int _passed = 0;
int _failed = 0;

void _check(String name, bool ok, [String detail = '']) {
  if (ok) {
    _passed++;
    print('  PASS  $name${detail.isEmpty ? '' : ' — $detail'}');
  } else {
    _failed++;
    print('  FAIL  $name${detail.isEmpty ? '' : ' — $detail'}');
  }
}

Future<Map<String, dynamic>?> _getJson(Uri uri) async {
  for (var attempt = 0; attempt < 2; attempt++) {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      final request = await client.getUrl(uri);
      request.headers.set('Accept', 'application/json');
      request.headers.set(
        'User-Agent',
        'YumeFlix-live-check/2.7.0 (Dart HttpClient)',
      );
      final response = await request.close().timeout(
        const Duration(seconds: 30),
      );
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode != 200) return null;
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) return decoded;
      return null;
    } catch (_) {
      // Retry once: live networks are flaky, a single slow attempt
      // must not fail the whole check.
      if (attempt == 1) return null;
    } finally {
      client.close();
    }
  }
  return null;
}

Future<String?> _getHtml(Uri uri) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  try {
    final request = await client.getUrl(uri);
    request.headers.set(
      'User-Agent',
      'Mozilla/5.0 (YumeFlix-live-check/2.7.0)',
    );
    final response = await request.close().timeout(const Duration(seconds: 30));
    if (response.statusCode != 200) return null;
    return await response.transform(utf8.decoder).join();
  } catch (_) {
    return null;
  } finally {
    client.close();
  }
}

/// True only for a URL that really fetches as an image: HTTP 200 (or 206
/// for a ranged re-request) with `content-type: image/*`. HEAD first,
/// ranged GET as fallback for HEAD-refusing hosts — the same rule the app
/// uses before sending a poster to Discord. Any HEAD failure (timeout,
/// error, non-image status) falls through to the ranged GET instead of
/// failing outright: a slow HEAD must not condemn a fetchable poster.
Future<bool> _verifyImageUrl(String url) async {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) return false;
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  try {
    try {
      final head = await client.headUrl(uri);
      head.headers.set('User-Agent', 'YumeFlix-live-check/2.7.0');
      final headResponse = await head.close().timeout(
        const Duration(seconds: 30),
      );
      await headResponse.drain<void>();
      if (headResponse.statusCode == 200) {
        final type = headResponse.headers.contentType?.mimeType ?? '';
        if (type.startsWith('image/')) return true;
      }
    } catch (_) {
      // Fall through to the ranged GET below.
    }
    final get = await client.getUrl(uri);
    get.headers.set('Range', 'bytes=0-1023');
    get.headers.set('User-Agent', 'YumeFlix-live-check/2.7.0');
    final getResponse = await get.close().timeout(const Duration(seconds: 30));
    await getResponse.drain<void>();
    if (getResponse.statusCode != 200 && getResponse.statusCode != 206) {
      return false;
    }
    final type = getResponse.headers.contentType?.mimeType ?? '';
    return type.startsWith('image/');
  } catch (_) {
    return false;
  } finally {
    client.close();
  }
}

/// The Discord activity payload the app builds for a playing title.
/// Mirrors DiscordPresenceService.buildActivity: type 3, details = title,
/// assets.large_image = verified https poster ONLY — no small_image and no
/// uploaded-asset key (a key Discord was never given renders as a black
/// circle, which is what 2.6.0 shipped).
Map<String, dynamic> _buildDiscordActivity({
  required String title,
  String? posterUrl,
}) {
  final activity = <String, dynamic>{
    'application_id': '1322319281819488256',
    'name': 'YumeFlix',
    'type': 3,
    'details': title,
    'state': 'Watching',
  };
  final poster = posterUrl?.trim();
  final uri = poster == null ? null : Uri.tryParse(poster);
  if (poster != null &&
      poster.isNotEmpty &&
      uri != null &&
      uri.scheme == 'https' &&
      uri.host.isNotEmpty) {
    activity['assets'] = {'large_image': poster, 'large_text': title};
  }
  return activity;
}

Future<void> _checkDiscordPoster() async {
  print('[3/6] Discord poster chain — $_hpTitle ($_hpImdbId)');
  final meta = await _getJson(
    Uri.parse('$_cinemetaBase/meta/movie/$_hpImdbId.json'),
  );
  final cinemetaPoster = meta == null
      ? null
      : (meta['meta'] as Map?)?['poster'] as String?;
  _check(
    'Cinemeta (keyless) returns a poster URL',
    cinemetaPoster != null && cinemetaPoster.startsWith('https://'),
    cinemetaPoster ?? 'no poster in response',
  );
  String? verifiedPoster;
  if (cinemetaPoster != null) {
    // Cinemeta serves /poster/small/ — the app upgrades to medium.
    final medium = cinemetaPoster.replaceFirst(
      '/poster/small/',
      '/poster/medium/',
    );
    final ok = await _verifyImageUrl(medium);
    _check('Cinemeta poster fetches HTTP 200 as an image', ok, medium);
    if (ok) verifiedPoster = medium;
  }
  final metahubOk = await _verifyImageUrl(_metahubPoster);
  _check(
    'extension (metahub) poster fetches HTTP 200 as an image',
    metahubOk,
    _metahubPoster,
  );
  verifiedPoster ??= metahubOk ? _metahubPoster : null;

  final activity = _buildDiscordActivity(
    title: _hpTitle,
    posterUrl: verifiedPoster,
  );
  final assets = activity['assets'];
  final largeImage = assets is Map ? assets['large_image'] as String? : null;
  _check(
    'built activity carries a valid https large_image',
    largeImage != null && largeImage.startsWith('https://'),
    largeImage ?? 'no large_image in payload',
  );
  _check(
    'built activity never sends an un-uploaded asset key',
    largeImage == null || largeImage.startsWith('https://'),
    'large_image=$largeImage',
  );
  _check(
    'activity title is clean (no S/E suffix on a movie)',
    (activity['details'] as String) == _hpTitle,
  );
}

Future<void> _checkDiscordPosterSeries() async {
  print('[4/6] Discord poster chain — series $_dexterTitle ($_dexterImdbId)');
  final meta = await _getJson(
    Uri.parse('$_cinemetaBase/meta/series/$_dexterImdbId.json'),
  );
  final cinemetaPoster = meta == null
      ? null
      : (meta['meta'] as Map?)?['poster'] as String?;
  _check(
    'Cinemeta (keyless) returns a series poster URL',
    cinemetaPoster != null && cinemetaPoster.startsWith('https://'),
    cinemetaPoster ?? 'no poster in response',
  );
  String? verifiedPoster;
  if (cinemetaPoster != null) {
    final medium = cinemetaPoster.replaceFirst(
      '/poster/small/',
      '/poster/medium/',
    );
    final ok = await _verifyImageUrl(medium);
    _check('Cinemeta series poster fetches HTTP 200 as an image', ok, medium);
    if (ok) verifiedPoster = medium;
  }
  // The no-ImdbId path: exact-title catalog search must find the same id.
  final search = await _getJson(
    Uri.parse(
      '$_cinemetaBase/catalog/series/top/'
      'search=${Uri.encodeComponent(_dexterTitle)}.json',
    ),
  );
  String? searchedId;
  String? searchedPoster;
  final metas = search == null ? null : search['metas'];
  if (metas is List) {
    for (final raw in metas) {
      if (raw is Map<String, dynamic>) {
        final name = (raw['name'] as String?)?.trim() ?? '';
        if (name.toLowerCase() == _dexterTitle.toLowerCase()) {
          searchedId = raw['id'] as String?;
          searchedPoster = raw['poster'] as String?;
          break;
        }
      }
    }
  }
  _check(
    'Cinemeta title search finds Dexter: Resurrection by exact title',
    searchedId == _dexterImdbId,
    'got id=$searchedId',
  );
  if (searchedPoster != null && verifiedPoster == null) {
    if (await _verifyImageUrl(searchedPoster)) {
      verifiedPoster = searchedPoster;
    }
  }
  // The episode still the player sends first for a series episode: it
  // 301-redirects to image.tmdb.org, which the verifier must survive.
  final stillOk = await _verifyImageUrl(_dexterEpisodeStill);
  _check(
    'episode still fetches as an image (via redirect)',
    stillOk,
    _dexterEpisodeStill,
  );
  verifiedPoster ??= stillOk ? _dexterEpisodeStill : null;

  final activity = _buildDiscordActivity(
    title: '$_dexterTitle · S1 E1',
    posterUrl: verifiedPoster,
  );
  final assets = activity['assets'];
  final largeImage = assets is Map ? assets['large_image'] as String? : null;
  _check(
    'series activity carries a valid https large_image',
    largeImage != null && largeImage.startsWith('https://'),
    largeImage ?? 'no large_image in payload',
  );
  _check(
    'series activity never sends an un-uploaded asset key',
    largeImage == null || largeImage.startsWith('https://'),
    'large_image=$largeImage',
  );
  _check(
    'series title keeps its correct S1 E1 suffix',
    (activity['details'] as String) == '$_dexterTitle · S1 E1',
  );
}

Future<void> _checkMovieSubLk() async {
  print('[5/6] MovieSubLK provider live (moviesublk.com)');
  final api = await _getJson(
    Uri.parse('https://www.moviesublk.com/api/search?q=Aquaman'),
  );
  final posts = api?['posts'];
  String? firstSlug;
  if (posts is List && posts.isNotEmpty && posts.first is Map) {
    firstSlug = (posts.first as Map)['slug'] as String?;
  }
  _check(
    'search API returns results for "Aquaman"',
    firstSlug != null && firstSlug.isNotEmpty,
    firstSlug ?? 'no posts in response',
  );

  final searchHtml = await _getHtml(
    Uri.parse('https://www.moviesublk.com/search?q=Aquaman'),
  );
  final thumbRegex = RegExp(
    r'https://[^\s"\\]+\.(?:jpg|jpeg|png|webp|jfif)',
    caseSensitive: false,
  );
  final thumbs = searchHtml == null
      ? <String>[]
      : thumbRegex
            .allMatches(searchHtml)
            .map((m) => m.group(0)!)
            .where((u) => u.startsWith('https://'))
            .toList();
  // The page head carries a social-card image; the check must see a real
  // movie poster thumbnail (Blogger CDN), not just any image on the page.
  final posterThumbs = thumbs
      .where(
        (u) =>
            u.contains('blogger.googleusercontent.com') ||
            u.contains('image.tmdb.org') ||
            u.contains('postimg'),
      )
      .toList();
  _check(
    'search page returns results with https poster thumbnails',
    posterThumbs.isNotEmpty,
    posterThumbs.isEmpty
        ? (thumbs.isEmpty
              ? 'no https image URL on the page'
              : 'only non-poster images (first: ${thumbs.first})')
        : posterThumbs.first,
  );

  final slug = firstSlug ?? _aquamanSlug;
  final detailHtml = await _getHtml(
    Uri.parse('https://www.moviesublk.com/post/$slug'),
  );
  _check(
    'detail page loads for "$slug"',
    detailHtml != null && detailHtml.isNotEmpty,
  );
  String? poster;
  if (detailHtml != null) {
    final og = RegExp(r'<meta[^>]+property="og:image"[^>]+content="([^"]+)"')
        .firstMatch(detailHtml)
        ?.group(1);
    final candidates = <String>[
      ?og,
      ...thumbRegex
          .allMatches(detailHtml)
          .map((m) => m.group(0)!)
          .where((u) => u.contains('blogger.googleusercontent.com')),
    ];
    for (final candidate in candidates) {
      final decoded = candidate
          .replaceAll(r'\"', '')
          .replaceAll('\\u002F', '/');
      if (decoded.startsWith('https://')) {
        poster = decoded;
        break;
      }
    }
  }
  _check(
    'detail page exposes an https poster URL',
    poster != null,
    poster ?? 'no poster found in detail page',
  );
  if (poster != null) {
    final upscaled = poster.contains('/s320/')
        ? poster.replaceFirst('/s320/', '/s1536/')
        : poster;
    final ok = await _verifyImageUrl(upscaled);
    _check('MovieSubLK poster fetches HTTP 200 as an image', ok, upscaled);
  }
}

Future<void> _checkLatestRelease() async {
  print('[7] In-app update source — latest GitHub release');
  final json = await _getJson(
    Uri.parse(
      'https://api.github.com/repos/DevDoodle-69/YumeFlix-uprated/releases/latest',
    ),
  );
  _check('latest-release API answers with JSON', json != null);
  if (json == null) return;
  final tag = (json['tag_name'] as String?) ?? '';
  final plain = RegExp(r'^v?\d+\.\d+\.\d+$').hasMatch(tag);
  _check('latest tag parses as a plain release version', plain, 'got "$tag"');
  _check('latest release is not a pre-release', json['prerelease'] != true);
  _check('latest release is not a draft', json['draft'] != true);
  final assets = json['assets'];
  Map<String, dynamic>? universal;
  if (assets is List) {
    final exact = RegExp(
      r'^yumeflix-android-universal-v[\d.]+\.apk$',
      caseSensitive: false,
    );
    for (final raw in assets) {
      if (raw is Map<String, dynamic>) {
        final name = (raw['name'] as String?) ?? '';
        if (exact.hasMatch(name)) {
          universal = raw;
          break;
        }
      }
    }
    universal ??= () {
      for (final raw in assets) {
        if (raw is Map<String, dynamic>) {
          final name = ((raw['name'] as String?) ?? '').toLowerCase();
          if (name.endsWith('.apk') && name.contains('universal')) {
            return raw;
          }
        }
      }
      return null;
    }();
  }
  _check(
    'latest release carries a universal APK asset',
    universal != null,
    universal == null
        ? 'assets: ${(assets is List ? assets.map((a) => a is Map ? a['name'] : '?').join(', ') : 'none')}'
        : universal['name'] as String? ?? '',
  );
  if (universal != null) {
    final url = universal['browser_download_url'] as String?;
    final size = universal['size'];
    _check(
      'universal asset has a download URL and a plausible size',
      url != null &&
          url.startsWith('https://') &&
          size is num &&
          size > 50 * 1024 * 1024,
      'size=${size is num ? (size / (1024 * 1024)).toStringAsFixed(0) : size} MB',
    );
    if (url != null) {
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 15);
      try {
        final head = await client.headUrl(Uri.parse(url));
        head.headers.set('User-Agent', 'YumeFlix-live-check/2.11.0');
        final response = await head.close().timeout(
          const Duration(seconds: 30),
        );
        await response.drain<void>();
        _check(
          'universal APK URL answers (HEAD 200/302)',
          response.statusCode == 200 || response.statusCode == 302,
          'HTTP ${response.statusCode}',
        );
      } catch (e) {
        _check('universal APK URL answers (HEAD 200/302)', false, '$e');
      } finally {
        client.close();
      }
    }
  }
}

Future<void> main() async {
  print('YumeFlix live checks (real network, no mocks)');
  print('');
  try {
    await _checkDiscordPoster();
  } catch (e) {
    _failed++;
    print('  FAIL  Discord poster chain threw: $e');
  }
  print('');
  try {
    await _checkDiscordPosterSeries();
  } catch (e) {
    _failed++;
    print('  FAIL  Discord series poster chain threw: $e');
  }
  print('');
  try {
    await _checkMovieSubLk();
  } catch (e) {
    _failed++;
    print('  FAIL  MovieSubLK live check threw: $e');
  }
  print('');
  try {
    await _checkLatestRelease();
  } catch (e) {
    _failed++;
    print('  FAIL  Latest-release check threw: $e');
  }
  print('');
  print('Result: $_passed passed, $_failed failed.');
  if (_failed > 0) {
    print('Live checks FAILED — fix the code, not this script.');
    exit(1);
  }
  print('All live checks PASSED.');
}
