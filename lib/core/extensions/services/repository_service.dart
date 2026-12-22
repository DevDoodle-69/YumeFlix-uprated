import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart'; // kDebugMode, visibleForTesting

import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'dart:math';

import '../models/extension_repository.dart';
import '../models/extension_plugin.dart';

/// The default plugin repository, addressed directly.
///
/// The manifest used to be reached only through the `cutt.ly/sky-universe`
/// short link. When that shortener is unreachable (blocked, reset, or down)
/// first-run setup found no plugins at all and the Repositories tab stayed
/// empty, even though the manifest itself was fine. The direct URL is now
/// primary everywhere — first-run discovery, default seeding, and the
/// `yumeflix` / `universe` manual aliases all resolve to it with no
/// shortener in the path. The short link remains only as a legacy input
/// form that canonicalises to [directUrl].
abstract final class DefaultRepository {
  /// Direct manifest URL. Verified live: `cutt.ly/sky-universe` redirects
  /// here, and the manifest is a container (`repos`) of sub-repositories.
  static const String directUrl =
      'https://raw.githubusercontent.com/akashdh11/sky-universe/'
      'refs/heads/main/mega_repo.json';

  /// Branded manual-entry alias (the Add Repository dialog pre-fills this).
  static const String alias = 'yumeflix';

  /// Legacy shortcode the alias used to expand to.
  static const String shortcode = 'universe';

  /// Legacy short link. Never fetched for the default repository any more;
  /// recognised as input and canonicalised to [directUrl].
  static const String shortLink = 'https://cutt.ly/sky-universe';

  /// Display name from the manifest itself, for the seeded placeholder
  /// entry shown before the manifest has ever been fetched.
  static const String name = 'SkyStream Universe Repository';

  /// Inputs that mean "the default repository", compared lower-cased with
  /// any trailing slash removed.
  static const Set<String> _inputs = {
    alias,
    shortcode,
    'sky-universe',
    'sky-yumeflix',
    'cutt.ly/sky-universe',
    'cutt.ly/sky-yumeflix',
    'https://cutt.ly/sky-universe',
    'http://cutt.ly/sky-universe',
    'https://cutt.ly/sky-yumeflix',
    'http://cutt.ly/sky-yumeflix',
    directUrl,
  };

  /// True when [input] names the default repository in any of its forms.
  static bool isDefaultInput(String input) {
    var key = input.trim().toLowerCase();
    while (key.endsWith('/')) {
      key = key.substring(0, key.length - 1);
    }
    return _inputs.contains(key);
  }

  /// [directUrl] when [input] names the default repository, else null.
  static String? canonicalUrl(String input) =>
      isDefaultInput(input) ? directUrl : null;
}

/// Why a repository operation failed, in terms a user can act on.
///
/// Raw transport text ("Connection reset by peer (0x0)", Dio internals,
/// socket errnos) must never reach the UI; failures are classified into
/// one of these categories and paired with a friendly message instead.
enum RepositoryErrorCategory {
  /// No usable connection (DNS, reset, refused, TLS, airplane mode).
  offline,

  /// The server took too long to answer.
  timeout,

  /// The code/link does not exist (404/410).
  notFound,

  /// The server answered with an error (5xx).
  server,

  /// The input, or what it points at, is not a valid repository.
  invalid,

  /// Anything else. Still shown friendly, never raw.
  unknown,
}

/// A repository failure that is safe to show to the user as-is.
///
/// [message] is the complete user-facing text; [toString] returns it
/// unchanged (no `Exception: ` prefix, no transport detail), so existing
/// `e.toString()` UI paths stay clean even before they learn about
/// [category].
class RepositoryException implements Exception {
  const RepositoryException(this.category, this.message);

  final RepositoryErrorCategory category;
  final String message;

  @override
  String toString() => message;

  /// Classifies a transport/other error into a friendly
  /// [RepositoryException]. [what] names the thing being reached, e.g.
  /// "the plugin repository" or "that repository code".
  factory RepositoryException.fromError(Object error, {required String what}) {
    if (error is RepositoryException) return error;
    if (error is TimeoutException) {
      return RepositoryException(
        RepositoryErrorCategory.timeout,
        'Reaching $what took too long. '
        'Check your connection and try again.',
      );
    }
    if (error is DioException) {
      final status = error.response?.statusCode;
      switch (error.type) {
        case DioExceptionType.connectionTimeout:
        case DioExceptionType.sendTimeout:
        case DioExceptionType.receiveTimeout:
        case DioExceptionType.transformTimeout:
          return RepositoryException(
            RepositoryErrorCategory.timeout,
            'Reaching $what took too long. '
            'Check your connection and try again.',
          );
        case DioExceptionType.badResponse:
          if (status == 404 || status == 410) {
            return RepositoryException(
              RepositoryErrorCategory.notFound,
              'Could not find $what. Check the link or code and try again.',
            );
          }
          if (status != null && status >= 500) {
            return RepositoryException(
              RepositoryErrorCategory.server,
              'The server for $what is having trouble right now. '
              'Try again in a little while.',
            );
          }
          return RepositoryException(
            RepositoryErrorCategory.server,
            'The server for $what refused the request. '
            'Try again in a little while.',
          );
        case DioExceptionType.connectionError:
        case DioExceptionType.badCertificate:
          return RepositoryException(
            RepositoryErrorCategory.offline,
            'Could not reach $what. '
            'Check your connection and try again.',
          );
        case DioExceptionType.cancel:
        case DioExceptionType.unknown:
          // Dio wraps socket failures as `unknown` with a SocketException
          // inside on some platforms; both mean "no usable connection"
          // for repository purposes, and neither may leak raw text.
          return RepositoryException(
            RepositoryErrorCategory.offline,
            'Could not reach $what. '
            'Check your connection and try again.',
          );
      }
    }
    if (error is SocketException || error is HandshakeException) {
      return RepositoryException(
        RepositoryErrorCategory.offline,
        'Could not reach $what. Check your connection and try again.',
      );
    }
    return RepositoryException(
      RepositoryErrorCategory.unknown,
      'Something went wrong reaching $what. Try again.',
    );
  }
}

class RepositoryService {
  final Dio _dio;
  final bool enableGithubProxy;

  RepositoryService(this._dio, {this.enableGithubProxy = false});

  /// Resolves the actual URL from shortcodes, bare hosts or custom schemes.
  ///
  /// Resolution order:
  /// 1. The default repository in any form (`yumeflix`, `universe`, the
  ///    legacy `cutt.ly/sky-universe` link, the direct URL itself) resolves
  ///    to [DefaultRepository.directUrl] with **no network call** — the
  ///    shortener is never in the default path. This lives here, not only
  ///    in the extensions controller, so every caller (manual add, first
  ///    run, persisted legacy entries) gets the alias.
  /// 2. Full URLs, custom schemes, and bare hosts/paths pass through.
  /// 3. Any other bare code is a third-party shortcode, looked up as
  ///    `cutt.ly/sky-CODE` then `cutt.ly/CODE` (manual entry only).
  ///
  /// Failures throw [RepositoryException] with a friendly, categorised
  /// message; raw transport text never escapes.
  Future<String?> parseRepoUrl(String url) async {
    final fixedUrl = url.trim();
    if (fixedUrl.isEmpty) {
      throw const RepositoryException(
        RepositoryErrorCategory.invalid,
        'Enter a repository URL or code.',
      );
    }

    // Default repository: direct URL first, no shortener, no network.
    final canonical = DefaultRepository.canonicalUrl(fixedUrl);
    if (canonical != null) return canonical;

    // Standard HTTP/HTTPS.
    if (RegExp(r'^https?://').hasMatch(fixedUrl)) {
      return fixedUrl;
    }

    // YumeFlix and legacy share-link schemes: scheme://host/path.
    final scheme = RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://(.+)$')
        .firstMatch(fixedUrl);
    if (scheme != null) {
      return 'https://${scheme.group(1)}';
    }

    // Anything that looks like a host or a path is a URL missing its scheme.
    if (fixedUrl.contains('/') ||
        RegExp(r'^[a-zA-Z0-9-]+(\.[a-zA-Z0-9-]+)+').hasMatch(fixedUrl)) {
      return 'https://$fixedUrl';
    }

    // Shortcode: try the NovaFlix namespace first, then the bare code.
    // (The default repository's codes never reach here — see above.)
    if (RegExp(r'^[a-zA-Z0-9!_-]+$').hasMatch(fixedUrl)) {
      Object? lastError;
      for (final candidate in [
        'https://cutt.ly/sky-$fixedUrl',
        'https://cutt.ly/$fixedUrl',
      ]) {
        try {
          final resolved = await resolveShortLink(candidate);
          if (resolved != null) {
            // A third-party code may still point at the default
            // repository's short link; canonicalise that hop too.
            return DefaultRepository.canonicalUrl(resolved) ?? resolved;
          }
        } catch (error) {
          lastError = error;
        }
      }
      if (lastError != null) {
        // Both lookups failed at transport level: say so honestly instead
        // of claiming the code does not exist, and never show raw text.
        throw RepositoryException.fromError(
          lastError,
          what: 'the repository code service',
        );
      }
      throw const RepositoryException(
        RepositoryErrorCategory.notFound,
        "That repository code doesn't exist. "
        'Check the code and try again.',
      );
    }

    throw const RepositoryException(
      RepositoryErrorCategory.invalid,
      "That doesn't look like a repository URL or code.",
    );
  }

  /// Follows one short link. Handles a redirect header, and the increasingly
  /// common "200 + meta refresh / window.location" pages.
  @visibleForTesting
  Future<String?> resolveShortLink(String shortUrl) async {
    final response = await _dio.get<dynamic>(
      shortUrl,
      options: Options(
        followRedirects: false,
        responseType: ResponseType.plain,
        validateStatus: (status) => status != null && status < 500,
        headers: const {
          'User-Agent':
              'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
              '(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
        },
      ),
    );

    final status = response.statusCode ?? 0;
    if (status >= 300 && status < 400) {
      final location = response.headers.value('location');
      if (location != null && !isDeadEnd(location)) return location;
      return null;
    }
    if (status == 404 || status == 410) return null;

    final body = response.data is String ? response.data as String : '';
    if (body.isEmpty) return null;

    final meta = RegExp(
      r'<meta[^>]+http-equiv=["]?refresh["]?[^>]+content=["][^"]*url=([^">\s]+)',
      caseSensitive: false,
    ).firstMatch(body);
    if (meta != null) {
      final target = unescapeHtml(meta.group(1)!);
      if (!isDeadEnd(target)) return target;
    }

    final js = RegExp(
      r'(?:window\.)?location(?:\.href)?\s*=\s*["]([^"]+)["]',
      caseSensitive: false,
    ).firstMatch(body);
    if (js != null) {
      final target = unescapeHtml(js.group(1)!);
      if (!isDeadEnd(target)) return target;
    }

    final jsSingle = RegExp(
      r"(?:window\.)?location(?:\.href)?\s*=\s*'([^']+)'",
      caseSensitive: false,
    ).firstMatch(body);
    if (jsSingle != null) {
      final target = unescapeHtml(jsSingle.group(1)!);
      if (!isDeadEnd(target)) return target;
    }
    return null;
  }

  @visibleForTesting
  bool isDeadEnd(String location) {
    final trimmed = location.replaceAll(RegExp(r'/$'), '').trim();
    return trimmed.startsWith('https://cutt.ly/404') ||
        trimmed == 'https://cutt.ly' ||
        trimmed.isEmpty;
  }

  @visibleForTesting
  String unescapeHtml(String value) => value
      .replaceAll('&amp;', '&')
      .replaceAll('&#39;', "'")
      .replaceAll('&quot;', '"')
      .trim();

  /// Fetch and parse a Repository from a URL or code.
  ///
  /// Throws [RepositoryException] (friendly + categorised) on every
  /// failure — unreachable, timed out, not found, server error, or a
  /// manifest that is not a valid repository. It used to swallow
  /// transport errors into a `null` return, which callers could only
  /// report as a misleading "Failed to parse repository" even when the
  /// device was simply offline; and its validation errors described the
  /// JSON schema to end users. The nullable return type is kept for
  /// caller compatibility, but a successful call always returns a repo.
  ///
  /// The returned repository's `url` is the resolved canonical URL (the
  /// direct manifest URL for the default repository), not the raw input,
  /// so identity, de-duplication, persistence, and removal all agree.
  Future<ExtensionRepository?> fetchRepository(String url) async {
    final isDefault = DefaultRepository.isDefaultInput(url);
    final what = isDefault ? 'the plugin repository' : 'that repository';
    try {
      // Resolve aliases / shortcodes / protocols (default = direct, no
      // shortener, no network).
      final resolvedUrl = await parseRepoUrl(url);
      if (resolvedUrl == null) {
        throw const RepositoryException(
          RepositoryErrorCategory.invalid,
          "That doesn't look like a repository URL or code.",
        );
      }

      // Handle raw github urls -> jsdelivr if needed
      final normalizedUrl = _normalizeUrl(resolvedUrl);

      final response = await _dio.request<String>(normalizedUrl);
      final status = response.statusCode ?? 0;
      if (status == 404 || status == 410) {
        throw RepositoryException(
          RepositoryErrorCategory.notFound,
          'Could not find $what. Check the link or code and try again.',
        );
      }
      if (status != 200 || response.data == null) {
        throw RepositoryException(
          RepositoryErrorCategory.server,
          'The server for $what is having trouble right now. '
          'Try again in a little while.',
        );
      }

      final Map<String, dynamic>? data = response.data is String
          ? _jsonDecodeSafe(response.data!) as Map<String, dynamic>?
          : response.data as Map<String, dynamic>;
      if (data == null) {
        throw const RepositoryException(
          RepositoryErrorCategory.invalid,
          "That link doesn't point to a valid plugin repository.",
        );
      }

      // Validation: a valid repository must have a name, an ID, and either
      // pluginLists or repos — but not both.
      final hasName = data.containsKey('name');
      final hasId = data.containsKey('id') || data.containsKey('packageName');
      final plugins = (data['pluginLists'] as List?) ?? <dynamic>[];
      final repos = (data['repos'] as List?) ?? <dynamic>[];
      final hasPlugins = plugins.isNotEmpty;
      final hasRepos = repos.isNotEmpty;

      if (!hasName ||
          !hasId ||
          (!hasPlugins && !hasRepos) ||
          (hasPlugins && hasRepos)) {
        if (kDebugMode) {
          debugPrint(
            'Invalid repository manifest at $resolvedUrl: '
            'name=$hasName id=$hasId pluginLists=${plugins.length} '
            'repos=${repos.length}',
          );
        }
        throw const RepositoryException(
          RepositoryErrorCategory.invalid,
          "That link doesn't point to a valid plugin repository.",
        );
      }

      return ExtensionRepository.fromJson(data, resolvedUrl);
    } on RepositoryException {
      rethrow;
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Failed to fetch repository $url: $e');
      }
      throw RepositoryException.fromError(e, what: what);
    }
  }

  /// Fetch all plugins listed in a Repository.
  Future<List<ExtensionPlugin>> getRepoPlugins(ExtensionRepository repo) async {
    return (await getRepoPluginsDetailed(repo)).plugins;
  }

  /// Like [getRepoPlugins], but reports how many plugin lists failed.
  ///
  /// A manifest can be reachable while every plugin list behind it is
  /// not; silently returning an empty list made that indistinguishable
  /// from a genuinely empty repository, and first-run setup could then
  /// declare "1 of 1 ready" and mark itself complete. Callers that care
  /// about honesty (first-run discovery) use this and treat
  /// zero-plugins-plus-failures as unreachable, not as done.
  Future<({List<ExtensionPlugin> plugins, int failedLists, int totalLists})>
  getRepoPluginsDetailed(ExtensionRepository repo) async {
    final List<ExtensionPlugin> allPlugins = <ExtensionPlugin>[];

    // Add plugins directly embedded in the repository manifest (Enterprise V2)
    allPlugins.addAll(repo.plugins);

    var failedLists = 0;
    for (final pluginListUrl in repo.pluginLists) {
      try {
        final normalizedUrl = _normalizeUrl(pluginListUrl);
        final response = await _dio.get<dynamic>(normalizedUrl);

        if (response.statusCode == 200 && response.data != null) {
          final List<dynamic>? list = response.data is String
              ? _jsonDecodeSafe(response.data as String) as List<dynamic>?
              : response.data as List<dynamic>?;

          if (list != null) {
            final plugins = list
                .map(
                  (e) => ExtensionPlugin.fromJson(
                    e as Map<String, dynamic>,
                    repo.packageName,
                  ),
                )
                .toList();
            allPlugins.addAll(plugins);
            continue;
          }
        }
        failedLists++;
      } catch (e) {
        failedLists++;
        if (kDebugMode) {
          debugPrint('Failed to fetch plugin list $pluginListUrl: $e');
        }
      }
    }

    return (
      plugins: allPlugins,
      failedLists: failedLists,
      totalLists: repo.pluginLists.length,
    );
  }

  static int _tempCounter = 0;

  /// Download a plugin file to a temporary location.
  ///
  /// [timeout] caps the whole download via a [CancelToken] (first-run setup
  /// passes one per item; existing callers pass nothing and keep the old
  /// behaviour). [onProgress] forwards dio's byte counts when the server
  /// reports a content length.
  ///
  /// The temp name carries a counter + random suffix, not just the
  /// millisecond: first-run setup downloads three plugins in parallel and
  /// same-millisecond starts used to collide on one path, corrupting each
  /// other's `.sky`.
  Future<File?> downloadPlugin(
    String url, {
    Duration? timeout,
    void Function(int received, int total)? onProgress,
  }) async {
    final tempDir = Directory.systemTemp;
    final unique =
        '${DateTime.now().microsecondsSinceEpoch}_${_tempCounter++}_'
        '${Random().nextInt(1 << 30)}';
    final tempFile = File('${tempDir.path}/temp_$unique.sky');
    CancelToken? cancelToken;
    Timer? timer;
    try {
      final normalizedUrl = _normalizeUrl(url);
      if (timeout != null) {
        cancelToken = CancelToken();
        timer = Timer(timeout, () {
          if (!cancelToken!.isCancelled) {
            cancelToken.cancel('Plugin download timed out');
          }
        });
      }

      await _dio.download(
        normalizedUrl,
        tempFile.path,
        cancelToken: cancelToken,
        onReceiveProgress: onProgress,
      );

      if (await tempFile.exists()) {
        return tempFile;
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Failed to download plugin $url: $e');
      }
      // A cancelled/failed download can leave a partial file behind; it is
      // not a valid .sky and must not be picked up by a later install.
      try {
        if (await tempFile.exists()) await tempFile.delete();
      } catch (_) {}
    } finally {
      timer?.cancel();
    }
    return null;
  }

  String _normalizeUrl(String url) {
    if (!enableGithubProxy) return url;

    // Convert raw.githubusercontent.com to jsdelivr for caching/performance
    if (url.contains('raw.githubusercontent.com')) {
      final regex = RegExp(
        r'^https://raw\.githubusercontent\.com/([A-Za-z0-9-]+)/([A-Za-z0-9_.-]+)/(.*)$',
      );
      final match = regex.firstMatch(url);
      if (match != null) {
        final user = match.group(1);
        final repo = match.group(2);
        final path = match.group(3);
        return 'https://cdn.jsdelivr.net/gh/$user/$repo@$path';
      }
    }
    return url;
  }

  dynamic _jsonDecodeSafe(String source) {
    try {
      return jsonDecode(source);
    } catch (_) {
      return null;
    }
  }
}
