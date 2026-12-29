import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/app_flavor.dart';
import '../../../core/router/app_router.dart';
import '../../../core/utils/layout_constants.dart';
import '../../../core/utils/responsive_breakpoints.dart';
import '../../../shared/widgets/no_results_state.dart';
import '../../../shared/widgets/shimmer_placeholder.dart';
import 'search_history_provider.dart';
import 'search_provider.dart';
import '../../../l10n/generated/app_localizations.dart';
import 'widgets/search_failure_state.dart';
import 'widgets/search_result_section.dart';
import 'widgets/search_header_bar.dart';
import 'widgets/search_suggestion_row.dart';
import 'widgets/bouncy_entry_animation.dart';
import '../../../shared/widgets/loading_indicator.dart';
import '../../../core/theme/design_tokens.dart';
import '../../../shared/widgets/glass_card.dart';
import '../../../shared/widgets/section_header.dart';
import '../../../shared/widgets/custom_bottom_nav.dart';

class SearchScreen extends ConsumerStatefulWidget {
  const SearchScreen({super.key});

  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  final FocusNode _clearButtonFocusNode = FocusNode();
  final FocusNode _moviesShowsFocusNode = FocusNode();
  final FocusNode _liveTvFocusNode = FocusNode();
  final FocusNode _firstSuggestionFocusNode = FocusNode();
  final FocusNode _firstResultFocusNode = FocusNode();

  /// Whether the recents-and-suggestions panel is covering the results.
  ///
  /// Tracked explicitly rather than read off [_focusNode], because on a
  /// television focus moves *into* the panel's own rows - a focus-driven gate
  /// would close the panel the moment the user pressed down into it.
  ///
  /// Opens when the field takes focus or the text changes; closes on submit.
  bool _isPanelOpen = false;

  @override
  void initState() {
    super.initState();
    // Restore any previously committed query into the text field.
    _controller.text = ref.read(searchQueryProvider);
    _controller.addListener(_onTextChanged);
    _focusNode.addListener(_onSearchFieldFocusChanged);

    // The bar reads left to right now - field, clear, then the scope pill -
    // with the panel and the results underneath it. It used to be a column,
    // so down from the field meant "into the pill"; down now means "into the
    // list", and the pill is reached by going right.
    _focusNode.onKeyEvent = (node, event) {
      if (event is KeyDownEvent) {
        if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
          // Only once the caret is at the end, so arrow-right still walks
          // the text the user is editing.
          if (_controller.selection.extentOffset == _controller.text.length) {
            if (_controller.text.isNotEmpty) {
              _clearButtonFocusNode.requestFocus();
            } else {
              _focusScopePill();
            }
            return KeyEventResult.handled;
          }
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
          return _focusBelowBar();
        }
      }
      return KeyEventResult.ignored;
    };

    _clearButtonFocusNode.onKeyEvent = (node, event) {
      if (event is KeyDownEvent) {
        if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
          _focusNode.requestFocus();
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
          _focusScopePill();
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
          return _focusBelowBar();
        }
      }
      return KeyEventResult.ignored;
    };

    _moviesShowsFocusNode.onKeyEvent = (node, event) {
      if (event is KeyDownEvent) {
        if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
          // Back into the bar, at the control the pill actually sits next
          // to: the clear button when there is one, else the field.
          if (_controller.text.isNotEmpty) {
            _clearButtonFocusNode.requestFocus();
          } else {
            _focusNode.requestFocus();
          }
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
          _liveTvFocusNode.requestFocus();
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
          return _focusBelowBar();
        }
      }
      return KeyEventResult.ignored;
    };

    _liveTvFocusNode.onKeyEvent = (node, event) {
      if (event is KeyDownEvent) {
        if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
          _moviesShowsFocusNode.requestFocus();
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
          return _focusBelowBar();
        }
      }
      return KeyEventResult.ignored;
    };

    _firstResultFocusNode.onKeyEvent = (node, event) {
      if (event is KeyDownEvent &&
          event.logicalKey == LogicalKeyboardKey.arrowUp) {
        _focusNode.requestFocus();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    };
  }

  /// The selected half of the scope pill, which is where a walk rightwards
  /// out of the bar should land.
  void _focusScopePill() {
    if (ref.read(searchFilterProvider) == SearchFilter.live) {
      _liveTvFocusNode.requestFocus();
    } else {
      _moviesShowsFocusNode.requestFocus();
    }
  }

  /// Leaves the bar downwards: into the panel if it has rows, else into the
  /// results. Reports whether there was anywhere to go, so a press with
  /// nothing below it falls through rather than being swallowed.
  KeyEventResult _focusBelowBar() {
    // Recents count as panel rows, so down lands on one whether the field is
    // empty or mid-query.
    if (_panelHasRows()) {
      _firstSuggestionFocusNode.requestFocus();
      return KeyEventResult.handled;
    }
    final resultsState = ref.read(searchResultsProvider).asData?.value;
    final hasResults =
        resultsState != null &&
        resultsState.results.any((r) => r.results.isNotEmpty);
    if (hasResults) {
      _firstResultFocusNode.requestFocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _onTextChanged() {
    if (!mounted) return;
    // Typing always reopens the panel: a user editing a committed query is
    // starting a new search, and wants the recents and suggestions back.
    setState(() => _isPanelOpen = true);
  }

  /// Reopens the panel when the user returns to the field.
  ///
  /// Also re-runs the suggestion fetch for text that is already in the field.
  /// Submitting clears the suggestion controller, so without this a tap back
  /// into a committed query would show recents and nothing else until the
  /// next keystroke - which is not how the field behaved a moment earlier.
  void _onSearchFieldFocusChanged() {
    if (!mounted || !_focusNode.hasFocus) return;
    setState(() => _isPanelOpen = true);

    final text = _controller.text.trim();
    if (text.isEmpty) return;
    final controller = ref.read(searchSuggestionControllerProvider.notifier);
    if (ref.read(searchSuggestionControllerProvider).query == text) return;
    controller.onQueryChanged(text);
  }

  /// The recents to show, given the text in the field.
  ///
  /// Empty while the panel is closed, so the key handlers and the body agree
  /// on what is on screen.
  List<String> _recentsFor(List<String> history) {
    if (!_isPanelOpen) return const [];
    final trimmed = _controller.text.trim();
    return matchingSearchHistory(
      history,
      trimmed,
      limit: trimmed.isEmpty
          ? kSearchHistoryEmptyFieldLimit
          : kSearchHistoryTypingLimit,
    );
  }

  /// Whether the panel currently has anything focusable in it.
  ///
  /// Read by the D-pad handlers to decide whether pressing down should land
  /// in the panel or skip past it to the results grid.
  bool _panelHasRows() {
    if (!_isPanelOpen) return false;
    final suggestionState = ref.read(searchSuggestionControllerProvider);
    if (suggestionState.isLoading || suggestionState.suggestions.isNotEmpty) {
      return true;
    }
    return _recentsFor(ref.read(searchHistoryProvider)).isNotEmpty;
  }

  @override
  void dispose() {
    _controller.removeListener(_onTextChanged);
    _focusNode.removeListener(_onSearchFieldFocusChanged);
    _controller.dispose();
    _focusNode.dispose();
    _clearButtonFocusNode.dispose();
    _moviesShowsFocusNode.dispose();
    _liveTvFocusNode.dispose();
    _firstSuggestionFocusNode.dispose();
    _firstResultFocusNode.dispose();
    super.dispose();
  }

  void _submitSearch(String val) {
    final trimmed = val.trim();
    _controller.value = TextEditingValue(
      text: trimmed,
      selection: TextSelection.collapsed(offset: trimmed.length),
    );
    // Recorded on the way into the search, not on the way out: a query that
    // returned nothing is still one the user made and may want back.
    unawaited(ref.read(searchHistoryProvider.notifier).add(trimmed));
    ref.read(searchSuggestionControllerProvider.notifier).clear();
    ref.read(searchQueryProvider.notifier).set(trimmed);
    // Dismiss keyboard after submitting, just like YouTube / browser.
    _focusNode.unfocus();
    // _onTextChanged reopened the panel as the value above was written; the
    // submit is what closes it, so this has to come after.
    if (mounted) setState(() => _isPanelOpen = false);
  }

  /// Re-runs the current query after a failure. Setting the same
  /// query text again would not rebuild the results stream, so the
  /// provider is invalidated explicitly — Retry must actually hit
  /// the providers again, not just repaint the failure.
  void _retrySearch() {
    final text = _controller.text.trim();
    final query = text.isNotEmpty ? text : ref.read(searchQueryProvider);
    if (query.isEmpty) return;
    ref.read(searchQueryProvider.notifier).set(query);
    ref.invalidate(searchResultsProvider);
    if (mounted) setState(() => _isPanelOpen = false);
  }

  void _fillSuggestion(String suggestion) {
    _controller.value = TextEditingValue(
      text: suggestion,
      selection: TextSelection.collapsed(offset: suggestion.length),
    );
    ref
        .read(searchSuggestionControllerProvider.notifier)
        .onQueryChanged(suggestion);
    _focusNode.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    // Size question, asked of the size: a 960 dp television clears the
    // tablet breakpoint like any other big window.
    final isWidescreen = context.isTabletOrLarger;

    final theme = Theme.of(context);

    if (isWidescreen) {
      // No backdrop photograph, no stage lighting, no Stack. The screen was
      // a cinema still under four blending gradients and a focus spotlight,
      // all of it there to make one JPEG sit on the background - and all of
      // it behind a search field and a list of text. What the user reads is
      // now what the screen paints.
      return Scaffold(
        backgroundColor: theme.scaffoldBackgroundColor,
        body: Padding(
          padding: EdgeInsets.only(
            right: kTvOnly ? LayoutConstants.tvOverscanHorizontal : 0,
            bottom: kTvOnly ? LayoutConstants.tvOverscanVertical : 0,
          ),
          child: Column(
            children: [
              SizedBox(
                height: kTvOnly ? LayoutConstants.tvOverscanVertical : 24,
              ),
              SearchHeaderBar(
                textController: _controller,
                searchFocusNode: _focusNode,
                clearButtonFocusNode: _clearButtonFocusNode,
                moviesShowsFocusNode: _moviesShowsFocusNode,
                liveTvFocusNode: _liveTvFocusNode,
                isCompact: false,
                // The recents and suggestions hang under the field as a
                // flyout here rather than covering the results, which on a
                // desktop-sized window would blank most of the screen to show
                // four rows of text.
                flyout: _buildFlyout(context),
                onDismissFlyout: () {
                  if (mounted) setState(() => _isPanelOpen = false);
                },
                onSubmitted: _submitSearch,
                onChanged: (val) {
                  ref
                      .read(searchSuggestionControllerProvider.notifier)
                      .onQueryChanged(val);
                },
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(top: 24.0),
                  child: _buildResultsView(context),
                ),
              ),
            ],
          ),
        ),
      );
    }

    // Mobile layout: existing AppBar
    return _buildMobileLayout(context);
  }

  Widget _buildMobileLayout(BuildContext context) {
    final searchResultsAsync = ref.watch(searchResultsProvider);
    final filter = ref.watch(searchFilterProvider);
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final isLive = filter == SearchFilter.live;

    return Scaffold(
      appBar: AppBar(
        // No top band: canvas shows through, glass lives only on the
        // search pill and the scope button.
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        shadowColor: Colors.transparent,
        titleSpacing: 16,
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 16),
            child: PopupMenuButton<SearchFilter>(
              tooltip: 'Search scope',
              onSelected: (value) {
                ref.read(searchFilterProvider.notifier).set(value);
                // Sync current text to search query instantly on scope switch
                final text = _controller.text.trim();
                ref.read(searchQueryProvider.notifier).set(text);
              },
              offset: const Offset(0, 48),
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: SearchFilter.content,
                  child: Row(
                    children: [
                      const Icon(Icons.movie_rounded, size: 18),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Text(
                          'Non Livestreams',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      // Reserve the check column on both rows so the
                      // labels keep the same measure either way.
                      if (!isLive)
                        Icon(
                          Icons.check,
                          size: 18,
                          color: theme.colorScheme.primary,
                        )
                      else
                        const SizedBox(width: 18),
                    ],
                  ),
                ),
                PopupMenuItem(
                  value: SearchFilter.live,
                  child: Row(
                    children: [
                      const SizedBox(
                        width: 18,
                        height: 18,
                        child: Center(child: LiveTvIndicator(isActive: true)),
                      ),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Text(
                          'Livestreams',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (isLive)
                        Icon(
                          Icons.check,
                          size: 18,
                          color: theme.colorScheme.primary,
                        )
                      else
                        const SizedBox(width: 18),
                    ],
                  ),
                ),
              ],
              child: Container(
                // Matches the 42dp search field beside it.
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.07),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: theme.brightness == Brightness.dark
                        ? YumeDesign.glassBorder
                        : theme.colorScheme.outlineVariant,
                  ),
                ),
                alignment: Alignment.center,
                child: isLive
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: Center(child: LiveTvIndicator(isActive: true)),
                      )
                    : const Icon(Icons.movie_rounded, size: 18),
              ),
            ),
          ),
        ],
        title: GestureDetector(
          onTap: () => _focusNode.requestFocus(),
          behavior: HitTestBehavior.opaque,
          child: SizedBox(
            height: 42,
            child: ValueListenableBuilder<TextEditingValue>(
              valueListenable: _controller,
              builder: (context, value, child) {
                final isSearching = searchResultsAsync.maybeWhen(
                  data: (state) => state.isLoading,
                  loading: () => true,
                  orElse: () => false,
                );

                Widget? suffix;
                if (isSearching) {
                  suffix = Padding(
                    padding: const EdgeInsets.all(12),
                    child: AppLoadingIndicator(
                      color: theme.colorScheme.primary,
                      constraints: BoxConstraints.tight(const Size(18, 18)),
                    ),
                  );
                } else if (value.text.isNotEmpty) {
                  suffix = IconButton(
                    icon: const Icon(Icons.clear, size: 18),
                    style: IconButton.styleFrom(
                      minimumSize: const Size(40, 40),
                      padding: EdgeInsets.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: () {
                      _controller.clear();
                      ref
                          .read(searchSuggestionControllerProvider.notifier)
                          .clear();
                      ref.read(searchQueryProvider.notifier).set('');
                    },
                  );
                }

                return TextField(
                  controller: _controller,
                  focusNode: _focusNode,
                  autofocus: false,
                  style: TextStyle(
                    fontSize: 14,
                    color: theme.colorScheme.onSurface,
                  ),
                  textAlignVertical: TextAlignVertical.center,
                  textInputAction: TextInputAction.search,
                  onChanged: (val) {
                    ref
                        .read(searchSuggestionControllerProvider.notifier)
                        .onQueryChanged(val);
                  },
                  onSubmitted: _submitSearch,
                  decoration: InputDecoration(
                    hintText: l10n.searchHint,
                    border: OutlineInputBorder(
                      borderRadius: YumeDesign.pillRadius,
                      borderSide: BorderSide(
                        color: theme.brightness == Brightness.dark
                            ? YumeDesign.glassBorder
                            : theme.colorScheme.outlineVariant,
                      ),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: YumeDesign.pillRadius,
                      borderSide: BorderSide(
                        color: theme.brightness == Brightness.dark
                            ? YumeDesign.accentLight
                            : theme.colorScheme.primary,
                        width: 1.5,
                      ),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: YumeDesign.pillRadius,
                      borderSide: BorderSide(
                        color: theme.brightness == Brightness.dark
                            ? YumeDesign.glassBorder
                            : theme.colorScheme.outlineVariant,
                      ),
                    ),
                    filled: true,
                    fillColor: theme.colorScheme.onSurface.withValues(
                      alpha: 0.06,
                    ),
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                    hintStyle: TextStyle(
                      fontSize: 13,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    prefixIcon: Icon(
                      Icons.search,
                      size: 18,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    prefixIconConstraints: const BoxConstraints(
                      minWidth: 44,
                      minHeight: 42,
                    ),
                    suffixIcon: suffix,
                    suffixIconConstraints: const BoxConstraints(
                      minWidth: 42,
                      minHeight: 42,
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
      body: _buildBody(context),
    );
  }

  /// What belongs in the panel right now, or null when it stays shut.
  ///
  /// One answer for both surfaces: on a phone the panel takes over the body,
  /// on a desktop it is a flyout under the field, and neither may disagree
  /// with the other about whether there is anything to show.
  ({List<String> recents, List<String> suggestions, bool isLoading})?
  _panelData() {
    final suggestionState = ref.watch(searchSuggestionControllerProvider);
    final recents = _recentsFor(ref.watch(searchHistoryProvider));
    final suggestions = withoutDuplicatedHistory(
      suggestionState.suggestions,
      recents,
    );
    final typedLongEnough = suggestionState.query.trim().length >= 2;
    final hasSuggestionContent =
        typedLongEnough &&
        (suggestionState.isLoading || suggestions.isNotEmpty);

    // With nothing to put in it the panel stays shut, so an empty field and
    // an empty history still get the "search for your favourite content"
    // prompt rather than a blank screen.
    if (!_isPanelOpen || (recents.isEmpty && !hasSuggestionContent)) {
      return null;
    }
    return (
      recents: recents,
      suggestions: suggestions,
      isLoading: suggestionState.isLoading,
    );
  }

  /// The desktop flyout's contents, or null when there is no flyout.
  Widget? _buildFlyout(BuildContext context) {
    final panel = _panelData();
    if (panel == null) return null;
    return _buildSuggestionsView(
      context,
      recents: panel.recents,
      suggestions: panel.suggestions,
      isLoadingSuggestions: panel.isLoading,
      isFlyout: true,
    );
  }

  /// The phone body, where the panel covers the results outright.
  Widget _buildBody(BuildContext context) {
    final panel = _panelData();
    if (panel == null) return _buildResultsView(context);
    return _buildSuggestionsView(
      context,
      recents: panel.recents,
      suggestions: panel.suggestions,
      isLoadingSuggestions: panel.isLoading,
    );
  }

  Widget _buildResultsView(BuildContext context) {
    final searchResultsAsync = ref.watch(searchResultsProvider);

    return searchResultsAsync.when(
      data: (state) {
        final allResults = state.results.expand((e) => e.results).toList();

        if (allResults.isEmpty && !state.isLoading) {
          // A finished search with no results is only "no results"
          // when providers actually answered. Failures (offline,
          // provider errors, nothing installed to search) get their
          // own state with Retry — never the no-results artwork.
          final failureKind = searchFailureKindFor(state);
          final query = ref.watch(searchQueryProvider);
          if (failureKind != null && query.trim().isNotEmpty) {
            return SearchFailureState(
              kind: failureKind,
              failedProviderCount: state.failedProviderCount,
              totalProviderCount: state.totalProviderCount,
              answeredProviderCount: state.answeredProviderCount,
              onRetry: _retrySearch,
              onSetupExtensions: () =>
                  const ExtensionsRoute().push<void>(context),
              bottomPadding: CustomBottomNavBar.contentBottomPadding(context),
            );
          }
          return _buildEmptyState(context);
        } else if (allResults.isEmpty && state.isLoading) {
          // Skeleton in the results' own shape, never a bare spinner on a
          // blank screen: the viewer sees where results will land, and
          // the progress line proves providers are answering (or
          // failing) instead of the search hanging.
          return _buildResultsSkeleton(state: state);
        }

        // Results that arrived always win the screen. Failures — and
        // providers still answering — are a secondary banner above
        // them, never a replacement for them.
        final showStatusBanner =
            state.failedProviderCount > 0 || state.isLoading;

        // RepaintBoundary isolates list repaints from the rest of the
        // screen (app bar, background) so each incremental result update
        // only repaints the list — not the entire scaffold.
        return RepaintBoundary(
          child: ListView.builder(
            scrollCacheExtent: const ScrollCacheExtent.pixels(800),
            padding: EdgeInsets.only(
              bottom: CustomBottomNavBar.contentBottomPadding(context),
            ),
            itemCount: state.results.length + (showStatusBanner ? 1 : 0),
            itemBuilder: (context, index) {
              if (showStatusBanner && index == 0) {
                return SearchPartialFailureBanner(
                  failedProviderCount: state.failedProviderCount,
                  totalProviderCount: state.totalProviderCount,
                  completedProviderCount: state.completedProviderCount,
                  isLoading: state.isLoading,
                  onRetry: _retrySearch,
                );
              }
              final resultIndex = showStatusBanner ? index - 1 : index;
              final pResult = state.results[resultIndex];
              return StaggeredEntrance(
                index: resultIndex,
                child: SearchResultSection(
                  key: ValueKey(pResult.providerId),
                  providerName: pResult.providerName,
                  providerId: pResult.providerId,
                  results: pResult.results,
                  firstCardFocusNode: resultIndex == 0
                      ? _firstResultFocusNode
                      : null,
                ),
              );
            },
          ),
        );
      },
      loading: () => _buildResultsSkeleton(),
      // Short and honest, never the raw exception: the viewer gets what
      // happened and a way back, not a stack trace. Offline-looking
      // failures say so; Retry re-runs the query for real.
      error: (err, stack) => SearchFailureState(
        kind: searchErrorLooksOffline(err)
            ? SearchFailureKind.offline
            : SearchFailureKind.error,
        onRetry: _retrySearch,
        onSetupExtensions: () => const ExtensionsRoute().push<void>(context),
        bottomPadding: CustomBottomNavBar.contentBottomPadding(context),
      ),
    );
  }

  /// Skeleton rows in the results' own shape (poster + two text lines),
  /// in the same neutral shimmer the home and explore rails use.
  Widget _buildResultsSkeleton({SearchAggregateState? state}) {
    final showProgress =
        state != null && state.isLoading && state.totalProviderCount > 0;
    return ListView.builder(
      padding: EdgeInsets.only(
        bottom: CustomBottomNavBar.contentBottomPadding(context),
      ),
      itemCount: 6 + (showProgress ? 1 : 0),
      itemBuilder: (context, index) {
        if (showProgress && index == 0) {
          final theme = Theme.of(context);
          return Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
            child: Text(
              'Searching ${state.totalProviderCount} provider sources — '
              '${state.completedProviderCount} answered'
              '${state.failedProviderCount > 0 ? ', ${state.failedProviderCount} failed' : ''}…',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          );
        }
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ShimmerPlaceholder.rectangular(
                width: 56,
                height: 84,
                borderRadius: YumeDesign.radiusCardSmall,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(height: 4),
                    ShimmerPlaceholder.rectangular(
                      width: MediaQuery.sizeOf(context).width * 0.5,
                      height: 14,
                      borderRadius: YumeDesign.radiusPill,
                    ),
                    const SizedBox(height: 8),
                    ShimmerPlaceholder.rectangular(
                      width: 120,
                      height: 12,
                      borderRadius: YumeDesign.radiusPill,
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// The recents and suggestions the user picks from.
  ///
  /// One list rather than two so the entry animation staggers across the
  /// whole panel and D-pad travel runs uninterrupted from the last recent
  /// into the first suggestion.
  Widget _buildSuggestionsView(
    BuildContext context, {
    required List<String> recents,
    required List<String> suggestions,
    required bool isLoadingSuggestions,
    bool isFlyout = false,
  }) {
    final l10n = AppLocalizations.of(context)!;

    // Up from the first row returns to the field, which is what sits
    // directly above the panel.
    void focusSearchField() => _focusNode.requestFocus();

    var index = 0;
    final rows = <Widget>[];

    Widget staggered(int position, Widget row) {
      return BouncyEntryAnimation(
        delay: Duration(milliseconds: position * 40),
        child: row,
      );
    }

    for (final query in recents) {
      final isFirst = index == 0;
      rows.add(
        staggered(
          index,
          SearchSuggestionRow(
            key: ValueKey('search-history-$query'),
            text: query,
            icon: Icons.history_rounded,
            focusNode: isFirst ? _firstSuggestionFocusNode : null,
            isFirst: isFirst,
            onFocusUp: focusSearchField,
            trailingIcon: Icons.close_rounded,
            trailingSemanticLabel: l10n.removeFromSearchHistory(query),
            onTap: () => _submitSearch(query),
            onTrailingTap: () =>
                ref.read(searchHistoryProvider.notifier).remove(query),
          ),
        ),
      );
      index++;
    }

    for (final suggestion in suggestions) {
      final isFirst = index == 0;
      rows.add(
        staggered(
          index,
          SearchSuggestionRow(
            key: ValueKey('search-suggestion-$suggestion'),
            text: suggestion,
            icon: Icons.search_rounded,
            focusNode: isFirst ? _firstSuggestionFocusNode : null,
            isFirst: isFirst,
            onFocusUp: focusSearchField,
            trailingIcon: Icons.north_west_rounded,
            onTap: () => _submitSearch(suggestion),
            onTrailingTap: () => _fillSuggestion(suggestion),
          ),
        ),
      );
      index++;
    }

    if (isLoadingSuggestions) {
      rows.add(
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 24),
          child: Center(child: AppLoadingIndicator()),
        ),
      );
    }

    return ListView(
      // Wrapped to its contents in the flyout so three recents make a small
      // panel and a full list makes one that scrolls at its ceiling - a
      // fixed-height box with three rows in it is a hole, not a flyout.
      shrinkWrap: isFlyout,
      padding: isFlyout
          ? const EdgeInsets.symmetric(horizontal: 8, vertical: 8)
          : EdgeInsets.only(
              left: 8,
              right: 8,
              bottom: CustomBottomNavBar.contentBottomPadding(context),
            ),
      children: [
        if (recents.isNotEmpty)
          Semantics(
            container: true,
            explicitChildNodes: true,
            label: l10n.recentSearches,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: rows.take(recents.length).toList(),
            ),
          ),
        ...rows.skip(recents.length),
      ],
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final query = ref.watch(searchQueryProvider);
    final isInputEmpty = _controller.text.trim().isEmpty;

    if (query.isEmpty || isInputEmpty) {
      return Center(
        child: Padding(
          // Centre above the floating dock, not under it.
          padding: EdgeInsets.fromLTRB(
            24,
            24,
            24,
            CustomBottomNavBar.contentBottomPadding(context),
          ),
          child: GlassCard(
            // Theme-aware panel (3.2.3): the default dark fake-glass
            // fill under light-theme brown secondary text was barely
            // readable on Undroid. Light gets a white glass panel,
            // dark keeps the neutral glass; subtitle below uses
            // near-full onSurface in both themes.
            fill: Theme.of(context).brightness == Brightness.light
                ? Colors.white.withValues(alpha: 0.72)
                : null,
            fakeFill: Theme.of(context).brightness == Brightness.light
                ? Colors.white.withValues(alpha: 0.88)
                : null,
            borderRadius: YumeDesign.panelRadius,
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.primaryContainer,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: Theme.of(context).brightness == Brightness.dark
                          ? YumeDesign.hairline
                          : Colors.transparent,
                    ),
                  ),
                  child: Icon(
                    Icons.movie_filter_rounded,
                    size: 36,
                    color: Theme.of(context).brightness == Brightness.dark
                        ? YumeDesign.accentLight
                        : Theme.of(context).colorScheme.primary,
                  ),
                ),
                const SizedBox(height: LayoutConstants.spacingMd),
                Text(
                  l10n.searchFavoriteContent,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 8),
                Text(
                  l10n.pressSearchOrEnter,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context).colorScheme.onSurface
                        .withValues(alpha: 0.8),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }
    // Genuine zero results (providers answered, nothing matched).
    // Padded so the artwork centres above the floating dock.
    return Padding(
      padding: EdgeInsets.only(
        bottom: CustomBottomNavBar.contentBottomPadding(context),
      ),
      child: const NoResultsState(),
    );
  }
}
