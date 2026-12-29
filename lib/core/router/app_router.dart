import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:go_router/go_router.dart';
import 'package:yumeflix/features/first_run/first_run.dart';
import 'package:yumeflix/features/update/forced_update_gate.dart';
import 'package:yumeflix/features/home/presentation/home_screen.dart';

import '../providers/device_info_provider.dart';

import 'package:yumeflix/features/search/presentation/search_screen.dart';
import 'package:yumeflix/features/library/presentation/library_screen.dart';
import 'package:yumeflix/features/addons/presentation/addons_screen.dart';
import 'package:yumeflix/features/addons/presentation/addon_detail_screen.dart';
import 'package:yumeflix/features/addons/presentation/addon_catalog_screen.dart';
import 'package:yumeflix/features/settings/presentation/settings_screen.dart';
import 'package:yumeflix/features/player/presentation/vlc/vlc_player_screen.dart';

import '../../features/extensions/screens/extensions_screen.dart';
import '../../features/nuvio/presentation/nuvio_plugins_screen.dart';
import '../../features/settings/presentation/player_settings_screen.dart';
import '../../features/settings/presentation/account_settings_screen.dart';
import '../../features/settings/presentation/developer_options_screen.dart';
import '../../features/details/presentation/details_screen.dart';
import '../../features/details/presentation/tmdb_movie_details_screen.dart';
import '../../features/explore/presentation/view_all_screen.dart';
import '../domain/entity/multimedia_item.dart';

import 'package:yumeflix/shared/widgets/app_scaffold.dart';

import '../../core/storage/settings_repository.dart';

import 'package:talker_flutter/talker_flutter.dart';
import 'package:flutter/foundation.dart';

import '../logger/app_logger.dart';

part 'app_router.g.dart';

// --- Route Data Classes ---

@TypedStatefulShellRoute<AppShellRouteData>(
  branches: [
    TypedStatefulShellBranch<HomeBranchData>(
      routes: [TypedGoRoute<HomeRoute>(path: '/home')],
    ),
    TypedStatefulShellBranch<SearchBranchData>(
      routes: [TypedGoRoute<SearchRoute>(path: '/search')],
    ),
    TypedStatefulShellBranch<LibraryBranchData>(
      routes: [TypedGoRoute<LibraryRoute>(path: '/library')],
    ),
    TypedStatefulShellBranch<SettingsBranchData>(
      routes: [
        TypedGoRoute<SettingsRoute>(
          path: '/settings',
          routes: [
            TypedGoRoute<PlayerSettingsRoute>(path: 'player'),
            TypedGoRoute<AccountSettingsRoute>(path: 'accounts'),
            TypedGoRoute<ExtensionsRoute>(path: 'extensions'),
            TypedGoRoute<NuvioPluginsRoute>(path: 'nuvio'),
            TypedGoRoute<AddonsRoute>(path: 'stremio'),
            TypedGoRoute<DeveloperOptionsRoute>(path: 'developer'),
          ],
        ),
      ],
    ),
  ],
)
class AppShellRouteData extends StatefulShellRouteData {
  const AppShellRouteData();

  @override
  Widget builder(
    BuildContext context,
    GoRouterState state,
    StatefulNavigationShell navigationShell,
  ) {
    return AppScaffold(navigationShell: navigationShell);
  }
}

class HomeBranchData extends StatefulShellBranchData {
  const HomeBranchData();
}

class HomeRoute extends GoRouteData with $HomeRoute {
  const HomeRoute();
  @override
  Widget build(BuildContext context, GoRouterState state) => Consumer(
    builder: (context, ref, _) => HomeScreen(
      // First open (phone + TV): auto-download plugins/extensions behind
      // the live-progress glass popup. Post-frame inside HomeScreen, so
      // the first frame never waits on it; silent for existing users.
      onFirstRunSetup: () {
        final profile = ref.read(deviceProfileProvider).asData?.value;
        final useBlur = profile != null && !profile.isTv && !profile.isLowEnd;
        unawaited(showFirstRunSetupIfNeeded(context, ref, useBlur: useBlur));
      },
    ),
  );
}

class SearchBranchData extends StatefulShellBranchData {
  const SearchBranchData();
}

class SearchRoute extends GoRouteData with $SearchRoute {
  const SearchRoute();
  @override
  Widget build(BuildContext context, GoRouterState state) =>
      const SearchScreen();
}

class LibraryBranchData extends StatefulShellBranchData {
  const LibraryBranchData();
}

class LibraryRoute extends GoRouteData with $LibraryRoute {
  final int? tab;
  const LibraryRoute({this.tab});

  @override
  Widget build(BuildContext context, GoRouterState state) =>
      LibraryScreen(initialTab: tab ?? 0);
}

class SettingsBranchData extends StatefulShellBranchData {
  const SettingsBranchData();
}

class SettingsRoute extends GoRouteData with $SettingsRoute {
  final String? category;
  const SettingsRoute({this.category});

  @override
  Widget build(BuildContext context, GoRouterState state) =>
      SettingsScreen(initialCategory: category);
}

// --- Sub-routes of Settings ---

class PlayerSettingsRoute extends GoRouteData with $PlayerSettingsRoute {
  const PlayerSettingsRoute();
  @override
  Widget build(BuildContext context, GoRouterState state) =>
      const PlayerSettingsScreen();
}

class AccountSettingsRoute extends GoRouteData with $AccountSettingsRoute {
  const AccountSettingsRoute();
  @override
  Widget build(BuildContext context, GoRouterState state) =>
      const AccountSettingsScreen();
}

class ExtensionsRoute extends GoRouteData with $ExtensionsRoute {
  const ExtensionsRoute();
  @override
  Widget build(BuildContext context, GoRouterState state) =>
      const ExtensionsScreen();
}

class NuvioPluginsRoute extends GoRouteData with $NuvioPluginsRoute {
  const NuvioPluginsRoute();
  @override
  Widget build(BuildContext context, GoRouterState state) =>
      const NuvioPluginsScreen();
}

class AddonsRoute extends GoRouteData with $AddonsRoute {
  final int? initialTab;
  const AddonsRoute({this.initialTab});

  @override
  Widget build(BuildContext context, GoRouterState state) =>
      AddonsScreen(initialTab: initialTab ?? 0);
}

class DeveloperOptionsRoute extends GoRouteData with $DeveloperOptionsRoute {
  const DeveloperOptionsRoute();
  @override
  Widget build(BuildContext context, GoRouterState state) =>
      const DeveloperOptionsScreen();
}

@TypedGoRoute<AppLogsRoute>(path: '/logs')
class AppLogsRoute extends GoRouteData with $AppLogsRoute {
  const AppLogsRoute();
  @override
  Widget build(BuildContext context, GoRouterState state) {
    return TalkerScreen(
      talker: talker,
      theme: TalkerScreenTheme(
        backgroundColor: Theme.of(context).colorScheme.surface,
        textColor: Theme.of(context).colorScheme.onSurface,
        cardColor: Theme.of(context).colorScheme.surface,
      ),
    );
  }
}

// --- Typed Extras ---

class DetailsRouteExtra {
  const DetailsRouteExtra({required this.item, this.autoPlay = false});
  final MultimediaItem item;
  final bool autoPlay;
}

class PlayerRouteExtra {
  const PlayerRouteExtra({
    required this.item,
    required this.videoUrl,
    this.episode,
    this.preloadedStreams,
  });
  final MultimediaItem item;
  final String videoUrl;
  final Episode? episode;

  /// Cross-plugin stream links aggregated before opening the player. When
  /// present, the player does not call loadStreams again for this item/episode.
  final List<StreamResult>? preloadedStreams;
}

class ViewAllRouteExtra {
  const ViewAllRouteExtra({
    required this.title,
    required this.initialMediaList,
    required this.category,
    this.onTap,
  });
  final String title;
  final List<MultimediaItem> initialMediaList;
  final ViewAllCategory category;
  final void Function(MultimediaItem item)? onTap;
}

// --- Route Extra Codec ---

/// Serializes/deserializes route extras so Android can restore routes after
/// process death without losing the pushed data.
class RouteExtraCodec extends Codec<Object?, Object?> {
  const RouteExtraCodec();

  @override
  Converter<Object?, Object?> get encoder => const _RouteExtraEncoder();

  @override
  Converter<Object?, Object?> get decoder => const _RouteExtraDecoder();
}

class _RouteExtraEncoder extends Converter<Object?, Object?> {
  const _RouteExtraEncoder();

  @override
  Object? convert(Object? input) {
    if (input == null) return null;
    if (input is DetailsRouteExtra) {
      return <String, dynamic>{
        '_type': 'DetailsRouteExtra',
        'item': input.item.toJson(),
        'autoPlay': input.autoPlay,
      };
    }
    if (input is PlayerRouteExtra) {
      return <String, dynamic>{
        '_type': 'PlayerRouteExtra',
        'item': input.item.toJson(),
        'videoUrl': input.videoUrl,
        if (input.episode != null) 'episode': input.episode!.toJson(),
        if (input.preloadedStreams != null)
          'preloadedStreams': input.preloadedStreams!
              .map((s) => s.toJson())
              .toList(),
      };
    }
    if (input is ViewAllRouteExtra) {
      return <String, dynamic>{
        '_type': 'ViewAllRouteExtra',
        'title': input.title,
        'initialMediaList': input.initialMediaList
            .map((e) => e.toJson())
            .toList(),
        'category': input.category.name,
        // onTap is a callback — cannot be serialized; will be null on restore.
      };
    }
    return input;
  }
}

class _RouteExtraDecoder extends Converter<Object?, Object?> {
  const _RouteExtraDecoder();

  @override
  Object? convert(Object? input) {
    if (input == null) return null;
    if (input is! Map) return input;
    final map = Map<String, dynamic>.from(input);
    switch (map['_type']) {
      case 'DetailsRouteExtra':
        return DetailsRouteExtra(
          item: MultimediaItem.fromJson(
            Map<String, dynamic>.from(map['item'] as Map),
          ),
          autoPlay: map['autoPlay'] as bool? ?? false,
        );
      case 'PlayerRouteExtra':
        return PlayerRouteExtra(
          item: MultimediaItem.fromJson(
            Map<String, dynamic>.from(map['item'] as Map),
          ),
          videoUrl: map['videoUrl'] as String,
          episode: map['episode'] != null
              ? Episode.fromJson(
                  Map<String, dynamic>.from(map['episode'] as Map),
                )
              : null,
          preloadedStreams: map['preloadedStreams'] != null
              ? (map['preloadedStreams'] as List)
                    .map(
                      (s) => StreamResult.fromJson(
                        Map<String, dynamic>.from(s as Map),
                      ),
                    )
                    .toList()
              : null,
        );
      case 'ViewAllRouteExtra':
        return ViewAllRouteExtra(
          title: map['title'] as String,
          initialMediaList: (map['initialMediaList'] as List)
              .map(
                (e) => MultimediaItem.fromJson(
                  Map<String, dynamic>.from(e as Map),
                ),
              )
              .toList(),
          category: ViewAllCategory.values.firstWhere(
            (c) => c.name == map['category'],
            orElse: () => ViewAllCategory.trending,
          ),
          // onTap cannot be restored — callers must handle null.
        );
      default:
        return input;
    }
  }
}

// --- Full Screen Routes ---

@TypedGoRoute<DetailsRoute>(path: '/details')
class DetailsRoute extends GoRouteData with $DetailsRoute {
  const DetailsRoute({required this.$extra});
  final DetailsRouteExtra $extra;

  @override
  Widget build(BuildContext context, GoRouterState state) {
    return DetailsScreen(item: $extra.item, autoPlay: $extra.autoPlay);
  }
}

@TypedGoRoute<TmdbDetailsRoute>(path: '/tmdb-details')
class TmdbDetailsRoute extends GoRouteData with $TmdbDetailsRoute {
  const TmdbDetailsRoute({
    required this.movieId,
    this.mediaType = 'movie',
    this.heroTag,
    this.placeholderPoster,
    this.source,
  });
  final int movieId;
  final String mediaType;
  final String? heroTag;
  final String? placeholderPoster;
  final String? source;

  @override
  Widget build(BuildContext context, GoRouterState state) {
    return TmdbMovieDetailsScreen(
      movieId: movieId,
      mediaType: mediaType,
      heroTag: heroTag,
      placeholderPoster: placeholderPoster,
      source: source,
    );
  }
}

@TypedGoRoute<ViewAllRoute>(path: '/view-all')
class ViewAllRoute extends GoRouteData with $ViewAllRoute {
  const ViewAllRoute({required this.$extra});
  final ViewAllRouteExtra $extra;

  @override
  Widget build(BuildContext context, GoRouterState state) {
    return ViewAllScreen(
      title: $extra.title,
      initialMediaList: $extra.initialMediaList,
      category: $extra.category,
      onTap: $extra.onTap,
    );
  }
}

/// Location of [PlayerRoute], as a value other layers can compare against.
///
/// The player is a *top-level* route, not a shell child, so the root Navigator
/// builds it underneath everything `MaterialApp.router`'s builder wraps around
/// the router - the global toast overlay included. Anything that has to stand
/// down while a full-screen video is on needs to recognise this location, and
/// `@TypedGoRoute` only accepts a literal, so the literal is mirrored here and
/// pinned to `PlayerRoute.location` by a test rather than left to drift.
const String kPlayerRoutePath = '/player';

/// Whether the route on top of the root Navigator is the player.
///
/// The single copy of that question. The global toast layer stands down over
/// full-screen video and so does the update prompt; two hand-rolled answers
/// would eventually disagree about a transition frame or an empty match list,
/// and only one of them would get fixed.
///
/// Every entry point *pushes* [kPlayerRoutePath]
/// (`PlayerRoute(...).push(context)`), and go_router deliberately leaves
/// `RouteMatchList.uri` on the location that did the pushing - so the pushed
/// location has to be read off the top match's state rather than off the
/// match list.
bool playerRouteIsOnTop(GoRouter router) {
  // `state` reads `currentConfiguration.last`, which throws on the empty match
  // list the delegate starts life with.
  if (router.routerDelegate.currentConfiguration.isEmpty) return false;
  return router.state.uri.path == kPlayerRoutePath;
}

/// Path of the route on top of the root Navigator, or '' before the
/// first match. Pushed locations are read off the top match (see
/// [playerRouteIsOnTop]); dialogs/sheets do not change it.
String topRoutePath(GoRouter router) {
  if (router.routerDelegate.currentConfiguration.isEmpty) return '';
  return router.state.uri.path;
}

/// Detail / title-info locations: full-screen pages where the
/// bottom dock and the winter snow must both stand down.
const Set<String> kDetailRoutePaths = {
  '/details',
  '/tmdb-details',
  '/addon-detail',
};

bool detailRouteIsOnTop(GoRouter router) =>
    kDetailRoutePaths.contains(topRoutePath(router));

/// Whether a dialog, sheet or menu (any [PopupRoute]) is currently
/// on top of the root Navigator. Dialogs do not change the router
/// location, so the snow overlay cannot see them through
/// [topRoutePath] — this observer is the one place that can.
/// Registered on the [GoRouter] below; root-navigator popups are
/// where every dialog/sheet in the app is shown.
class ModalRouteTracker extends NavigatorObserver {
  final ValueNotifier<bool> modalOnTop = ValueNotifier<bool>(false);
  final List<Route<dynamic>> _stack = [];

  void _sync() {
    final onTop = _stack.isNotEmpty && _stack.last is PopupRoute;
    if (modalOnTop.value != onTop) modalOnTop.value = onTop;
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _stack.add(route);
    _sync();
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _stack.remove(route);
    _sync();
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _stack.remove(route);
    _sync();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    final index = oldRoute == null ? -1 : _stack.indexOf(oldRoute);
    if (index >= 0 && newRoute != null) {
      _stack[index] = newRoute;
    } else if (newRoute != null) {
      _stack.add(newRoute);
    }
    _sync();
  }
}

/// The app's single [ModalRouteTracker] (see its doc).
final modalRouteTracker = ModalRouteTracker();

@TypedGoRoute<PlayerRoute>(path: '/player')
class PlayerRoute extends GoRouteData with $PlayerRoute {
  const PlayerRoute({required this.$extra});
  final PlayerRouteExtra $extra;

  @override
  Widget build(BuildContext context, GoRouterState state) {
    return VlcPlayerScreen(
      item: $extra.item,
      videoUrl: $extra.videoUrl,
      episode: $extra.episode,
      preloadedStreams: $extra.preloadedStreams,
    );
  }
}

@TypedGoRoute<AddonDetailRoute>(path: '/addon-detail')
class AddonDetailRoute extends GoRouteData with $AddonDetailRoute {
  const AddonDetailRoute({required this.type, required this.id, this.addonUrl});
  final String type;
  final String id;
  final String? addonUrl;

  @override
  Widget build(BuildContext context, GoRouterState state) {
    return AddonDetailScreen(type: type, id: id, addonUrl: addonUrl);
  }
}

@TypedGoRoute<AddonCatalogRoute>(path: '/addon-catalog')
class AddonCatalogRoute extends GoRouteData with $AddonCatalogRoute {
  const AddonCatalogRoute({
    required this.addonUrl,
    required this.type,
    required this.catalogId,
    required this.title,
  });
  final String addonUrl;
  final String type;
  final String catalogId;
  final String title;

  @override
  Widget build(BuildContext context, GoRouterState state) {
    return AddonCatalogScreen(
      addonUrl: addonUrl,
      type: type,
      catalogId: catalogId,
      title: title,
    );
  }
}

// --- GoRouter Definition ---

final rootNavigatorKey = GlobalKey<NavigatorState>();

/// Branch roots the shell can start on. `/stream` no longer exists, so a
/// preference saved by an older build has to be migrated instead of handing
/// GoRouter an unknown initial location.
const List<String> kShellBranchRoutes = [
  '/home',
  '/search',
  '/library',
  '/settings',
];

@Riverpod(keepAlive: true)
GoRouter appRouter(Ref ref) {
  final saved = ref.read(settingsRepositoryProvider).getDefaultHomeScreen();
  final initial = kShellBranchRoutes.contains(saved) ? saved : '/home';

  return GoRouter(
    initialLocation: initial,
    navigatorKey: rootNavigatorKey,
    debugLogDiagnostics: kDebugMode,
    routes: $appRoutes,
    extraCodec: const RouteExtraCodec(),
    observers: [modalRouteTracker],
    redirect: (context, state) {
      // Forced update: watching blocked until installed.
      if (forcedUpdatePending.value != null &&
          state.uri.path == kPlayerRoutePath) {
        return '/home';
      }
      return null;
    },
  );
}

// End of Routes
