import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/router/app_router.dart';
import '../../../core/services/external_player_service.dart';
import '../../../core/extensions/extension_manager.dart';
import '../../../core/extensions/base_provider.dart';
import '../../../core/extensions/providers.dart';
import '../../settings/presentation/player_settings_provider.dart';
import '../../player/domain/playback_prewarm.dart';
import '../../player/domain/stream_resolver.dart' show pluginFor, probeSource;

import 'package:collection/collection.dart';

import 'details_controller.dart';
import '../../../core/services/download_service.dart';
import '../../../shared/widgets/loading_dialog.dart';
import '../../../core/utils/app_utils.dart';

import 'package:yumeflix/l10n/generated/app_localizations.dart';

import '../../../core/services/notification_service.dart';

part 'playback_launcher.g.dart';

@Riverpod(keepAlive: true)
PlaybackLauncher playbackLauncher(Ref ref) {
  return PlaybackLauncher(ref);
}

class PlaybackLauncher {
  final Ref _ref;

  PlaybackLauncher(this._ref);

  /// Whether a player route opened through here is still on the stack.
  ///
  /// The launcher is keepAlive, so this outlives every caller. A repeated
  /// Play press - remote OK repeat, double tap, an echoed key - used to
  /// push a second player route with a second libVLC instance behind it;
  /// on a 1-2 GB Fire Stick that is an out-of-memory kill, and Back from
  /// the top player revealed the other one still playing. One player at a
  /// time, cleared when its route pops.
  bool _playerOpen = false;

  /// Pre-resolves the title the viewer is looking at, so Play does not
  /// start with a plugin round trip. Fire-and-forget and best-effort: see
  /// playback_prewarm.dart for what is warmed (candidate list plus one-byte
  /// probes of the top hosts) and what deliberately is not (media bytes).
  ///
  /// Skipped when an external player is preferred - that path resolves for
  /// itself and shows a picker, so warming would only double the plugin
  /// calls - and when a player is already open. Single-flight and bounded
  /// inside the coordinator, so calling this on every details rebuild is
  /// safe; the details screen calls it once when details land.
  void prewarm({required MultimediaItem item, required String videoUrl}) {
    if (_playerOpen || videoUrl.isEmpty) return;
    final settings = _ref.read(playerSettingsProvider).value;
    if (settings?.preferredPlayer != null) return;
    final provider = pluginFor(_ref.read, item, videoUrl);
    if (provider == null) return;
    unawaited(
      sharedPrewarmCoordinator.warm(
        key: prewarmKey(itemUrl: item.url, videoUrl: videoUrl),
        load: () => provider.loadStreams(videoUrl),
        // Shorter than the race's probe: nobody is waiting on this, and a
        // host that cannot answer a byte in 1.5s has told us enough for
        // ranking. The race re-measures anything stale or missing.
        probe: (stream) =>
            probeSource(stream, timeout: const Duration(milliseconds: 1500)),
      ),
    );
  }

  /// [prewarm] for the episode Play would open from this details screen,
  /// mirroring `DetailsController.handlePlayPress`'s choice: the movie's
  /// sole episode, the resume target, or the first episode of the first
  /// season. No-ops until details have landed.
  void prewarmForDetails(String itemUrl) {
    final state = _ref.read(detailsControllerProvider(itemUrl));
    final details = state.details.value;
    if (details == null) return;
    final String? videoUrl;
    if (state.isMovie) {
      videoUrl = details.episodes?.firstOrNull?.url;
    } else if (state.targetEpisode != null) {
      videoUrl = state.targetEpisode!.url;
    } else {
      final firstSeason = state.seasonMap.keys.toList()..sort();
      videoUrl = firstSeason.isEmpty
          ? null
          : state.seasonMap[firstSeason.first]?.firstOrNull?.url;
    }
    if (videoUrl == null) return;
    prewarm(item: details, videoUrl: videoUrl);
  }

  Future<void> play(
    BuildContext context,
    String url, {
    required MultimediaItem baseItem,
    MultimediaItem? detailedItem,
    Episode? episode,
  }) async {
    final settings = await _ref.read(playerSettingsProvider.future);
    if (!context.mounted) return;

    // Smart Intercept: Check if this item/episode is downloaded
    final itemToCheck = detailedItem ?? baseItem;
    final resolvedEpisode =
        episode ?? itemToCheck.episodes?.firstWhereOrNull((e) => e.url == url);
    final downloadService = _ref.read(downloadServiceProvider);
    final localFile = await downloadService.getDownloadedFile(
      itemToCheck,
      episode: resolvedEpisode,
    );
    if (!context.mounted) return;

    final String finalUrl = AppUtils.normalizeUrl(localFile?.path ?? url);

    if (settings.preferredPlayer != null) {
      if (baseItem.url.isNotEmpty) {
        _ref
            .read(detailsControllerProvider(baseItem.url).notifier)
            .setLaunching(true);
      }
      await _launchExternal(
        context,
        finalUrl,
        detailedItem ?? baseItem,
        settings.preferredPlayer!,
      ).whenComplete(() {
        if (baseItem.url.isNotEmpty) {
          _ref
              .read(detailsControllerProvider(baseItem.url).notifier)
              .setLaunching(false);
        }
      });
    } else {
      await _openInternal(
        context,
        detailedItem ?? baseItem,
        finalUrl,
        episode: resolvedEpisode,
      );
    }
  }

  /// Opens an already-resolved link in whichever player the user chose.
  ///
  /// [play] is for a URL that still has to go through a provider; this is for
  /// the source sheets, which have done that themselves. [streams] is the
  /// picker's list with the tapped row first: an external player only ever
  /// receives that first entry, the internal one keeps the rest as failover
  /// candidates. Callers with nothing resolved — a livestream whose item URL
  /// is the link — pass an empty list and a playable [videoUrl].
  Future<void> playResolved(
    BuildContext context, {
    required MultimediaItem item,
    required String videoUrl,
    Episode? episode,
    List<StreamResult> streams = const <StreamResult>[],
  }) async {
    // Capture the router before any await: callers pop themselves before
    // handing over, so [context] is on its way out and may be defunct by
    // the time settings resolve. The router outlives the sheet, and the
    // internal player needs nothing else from the context - dropping the
    // tap because the sheet finished closing first was a silent dead end.
    final router = GoRouter.of(context);
    // Read through the snapshot when the provider is already warm.
    final PlayerSettings settings =
        _ref.read(playerSettingsProvider).value ??
        await _ref.read(playerSettingsProvider.future);

    final playerId = settings.preferredPlayer;
    if (playerId == null) {
      // Safe across the await: _openInternal pushes through the GoRouter
      // captured above and only touches [context] when no router was
      // captured — the caller's sheet may legitimately be gone by now.
      await _openInternal(
        // ignore: use_build_context_synchronously
        context,
        item,
        videoUrl,
        episode: episode,
        preloadedStreams: streams,
        router: router,
      );
      return;
    }
    if (!context.mounted) return;

    await _launchStream(
      context,
      streams.isEmpty
          ? StreamResult(url: videoUrl, source: 'Direct')
          : streams.first,
      item,
      videoUrl,
      playerId,
      episode: episode,
      preloadedStreams: streams,
    );
  }

  /// Hands [videoUrl] to the built-in player.
  ///
  /// Every fallback in this class ends here, so a stream list resolved once is
  /// not thrown away when the external hand-off is the thing that failed.
  Future<void> _openInternal(
    BuildContext context,
    MultimediaItem item,
    String videoUrl, {
    Episode? episode,
    List<StreamResult> preloadedStreams = const <StreamResult>[],
    GoRouter? router,
  }) async {
    if (_playerOpen) return;
    _playerOpen = true;
    try {
      await (router ?? GoRouter.of(context)).push<void>(
        kPlayerRoutePath,
        extra: PlayerRouteExtra(
          item: item,
          videoUrl: videoUrl,
          episode: episode,
          preloadedStreams: preloadedStreams.isEmpty ? null : preloadedStreams,
        ),
      );
    } finally {
      _playerOpen = false;
    }
  }

  Future<void> _launchExternal(
    BuildContext context,
    String episodeDataUrl,
    MultimediaItem item,
    String playerId,
  ) async {
    // If it's a local file, we can skip stream resolution
    if (AppUtils.isLocalFile(episodeDataUrl)) {
      final stream = StreamResult(url: episodeDataUrl, source: 'Local');
      await _launchStream(context, stream, item, episodeDataUrl, playerId);
      return;
    }

    bool isCanceled = false;
    bool dialogDismissed = false;
    unawaited(
      LoadingDialog.show(
        context,
        message: AppLocalizations.of(context)!.resolving,
        onCancel: () {
          isCanceled = true;
          dialogDismissed = true;
        },
      ).whenComplete(() => dialogDismissed = true),
    );

    try {
      final manager = _ref.read(extensionManagerProvider.notifier);
      NovaFlixProvider? provider;
      if (item.provider != null) {
        try {
          final val = item.provider!;
          provider = manager.getAllProviders().firstWhere(
            (p) => p.packageName == val || p.name == val,
          );
        } catch (e) {
          if (kDebugMode) debugPrint('PlaybackLauncher.launch: $e');
        }
      }
      provider ??= _ref.read(activeProviderProvider);
      if (provider == null) throw Exception('No active provider');

      final streams = await provider.loadStreams(episodeDataUrl);
      if (isCanceled || !context.mounted) return;

      if (!dialogDismissed) {
        Navigator.of(context).pop(); // Dismiss loading dialog
        dialogDismissed = true;
      }

      if (streams.isEmpty) {
        final playerName =
            ExternalPlayerService.instance
                .getPlayerById(playerId)
                ?.displayName ??
            playerId;
        _ref
            .read(notificationServiceProvider)
            .showError(
              AppLocalizations.of(context)!.playerNotDetected(playerName),
              title: playerName,
              icon: Icons.play_circle_outline_rounded,
            );
        unawaited(_openInternal(context, item, episodeDataUrl));
        return;
      }

      if (streams.length == 1) {
        await _launchStream(
          context,
          streams.first,
          item,
          episodeDataUrl,
          playerId,
        );
      } else {
        if (item.url.isNotEmpty) {
          _ref
              .read(detailsControllerProvider(item.url).notifier)
              .setLaunching(false);
        }
        _showSourcePicker(context, streams, item, episodeDataUrl, playerId);
      }
    } catch (e) {
      if (!context.mounted) return;
      if (!isCanceled && !dialogDismissed) {
        Navigator.of(context).pop(); // Dismiss if still there
        dialogDismissed = true;
      }
      _ref
          .read(notificationServiceProvider)
          .showError(
            AppLocalizations.of(context)!
                .usingInternalPlayerError(e.toString()),
            title: 'Playback Fallback',
            icon: Icons.play_circle_outline_rounded,
          );
      unawaited(_openInternal(context, item, episodeDataUrl));
    }
  }

  Future<void> _launchStream(
    BuildContext context,
    StreamResult stream,
    MultimediaItem item,
    String episodeDataUrl,
    String playerId, {
    Episode? episode,
    List<StreamResult> preloadedStreams = const <StreamResult>[],
  }) async {
    final service = ExternalPlayerService.instance;
    final player = service.getPlayerById(playerId);
    final playerName = player?.displayName ?? playerId;

    // A scraped link that only answers to its Referer, User-Agent or Cookie
    // reaches the other app as a bare URL and dies there as a 403 or a black
    // screen, with nothing on screen to say NovaFlix dropped them. Say it
    // here, before the hand-off, and play the source in the one player that
    // can send them.
    final dropped = player == null
        ? const <String>[]
        : service.unsupportedHeaders(player, stream.headers);
    if (dropped.isNotEmpty) {
      _ref
          .read(notificationServiceProvider)
          .showError(
            AppLocalizations.of(
              context,
            )!.externalPlayerCannotSendHeaders(playerName, dropped.join(', ')),
            title: playerName,
            icon: Icons.play_circle_outline_rounded,
          );
      unawaited(
        _openInternal(
          context,
          item,
          episodeDataUrl,
          episode: episode,
          preloadedStreams: preloadedStreams,
        ),
      );
      return;
    }

    String playUrl = stream.url;
    if (stream.url.startsWith("magnet:") ||
        stream.url.endsWith(".torrent") ||
        (stream.url.startsWith("/") && stream.source.contains("Torrent"))) {
      final torrentUrl = await _ref
          .read(torrentServiceProvider)
          .getStreamUrl(stream.url);
      if (torrentUrl != null) {
        playUrl = torrentUrl;
      }
    }

    final success = await service.launch(
      playUrl,
      headers: stream.headers,
      playerId: playerId,
      title: item.title,
    );

    if (!success && context.mounted) {
      _ref
          .read(notificationServiceProvider)
          .showError(
            AppLocalizations.of(context)!.playerNotDetected(playerName),
            title: playerName,
            icon: Icons.play_circle_outline_rounded,
          );
      unawaited(
        _openInternal(
          context,
          item,
          episodeDataUrl,
          episode: episode,
          preloadedStreams: preloadedStreams,
        ),
      );
    }
  }

  void _showSourcePicker(
    BuildContext context,
    List<StreamResult> streams,
    MultimediaItem item,
    String episodeDataUrl,
    String playerId,
  ) {
    final playerName =
        ExternalPlayerService.instance.getPlayerById(playerId)?.displayName ??
        playerId;

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.5,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.all(16.0),
                child: Text(
                  AppLocalizations.of(context)!
                      .selectSourceForPlayer(playerName),
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleLarge
                      ?.copyWith(fontWeight: FontWeight.bold),
                ),
              ),
              const Divider(height: 1),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: streams.length,
                  itemBuilder: (context, index) {
                    final stream = streams[index];
                    final label = stream.source != 'Auto'
                        ? stream.source
                        : 'Source ${index + 1}';
                    final host = Uri.tryParse(stream.url)?.host ?? '';

                    return ListTile(
                      leading: const Icon(Icons.play_circle_outline),
                      title: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: host.isNotEmpty
                          ? Text(
                              host,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            )
                          : null,
                      onTap: () {
                        Navigator.pop(ctx);
                        _launchStream(
                          context,
                          stream,
                          item,
                          episodeDataUrl,
                          playerId,
                        );
                      },
                    );
                  },
                ),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }
}
