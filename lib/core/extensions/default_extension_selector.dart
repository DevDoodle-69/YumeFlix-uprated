import '../curation/curated_core.dart'
    show detectLanguages, normalizeLanguageCode;

/// A provider identity used when choosing a first-run default.
typedef ExtensionProviderIdentity = ({
  String packageName,
  String name,
  bool isDebug,
});

/// Normalized names of the providers known to return home rows on a
/// fresh install, most preferred first. `All-in-one` aggregates many
/// sources, so it is the likeliest to have content; `4K HD` (the old
/// first-run default) can answer with no home rows at all, which left
/// a fresh install on an empty home until the user switched by hand.
const List<String> _preferredProviderNames = ['allinone', '4khd'];

/// Returns the stable ID of the installed, non-debug provider named
/// `4K HD`.
///
/// This chooses a provider, not a stream resolution: an extension cannot
/// guarantee that every title or device has a 4K source. No extension is
/// downloaded or installed by this helper.
String? preferred4kHdProviderId(
  Iterable<ExtensionProviderIdentity> providers, {
  bool hasSavedSelection = false,
}) {
  if (hasSavedSelection) return null;
  return _preferredNamedProviderId(providers, '4khd');
}

/// First-run default: the installed provider most likely to return
/// home content (`All-in-one` first, then `4K HD`), or null when
/// neither is installed / the user already has a saved selection
/// (including an explicit None, which is never overridden).
String? preferredFirstRunProviderId(
  Iterable<ExtensionProviderIdentity> providers, {
  bool hasSavedSelection = false,
}) {
  if (hasSavedSelection) return null;
  final list = providers.toList(growable: false);
  for (final name in _preferredProviderNames) {
    final id = _preferredNamedProviderId(list, name);
    if (id != null) return id;
  }
  return null;
}

/// Ordered fallback candidates to try when the automatically chosen
/// provider returns no home rows: preferred names first (`All-in-one`,
/// then `4K HD`), then the remaining installed providers in their
/// given order. Excludes the current provider, debug providers,
/// blank IDs and duplicates, and is bounded by [maxAttempts] so a
/// home load can never walk the whole extension list.
List<String> homeFallbackProviderIds(
  Iterable<ExtensionProviderIdentity> providers, {
  required String currentProviderId,
  int maxAttempts = 3,
}) {
  if (maxAttempts <= 0) return const [];
  final eligible = providers
      .where((provider) => !provider.isDebug)
      .map(
        (provider) => (
          packageName: provider.packageName.trim(),
          name: provider.name,
          isDebug: provider.isDebug,
        ),
      )
      .where(
        (provider) =>
            provider.packageName.isNotEmpty &&
            provider.packageName != currentProviderId,
      )
      .toList(growable: false);

  final ordered = <String>[];
  void add(String? id) {
    if (id != null && !ordered.contains(id)) ordered.add(id);
  }

  for (final name in _preferredProviderNames) {
    add(_preferredNamedProviderId(eligible, name));
  }
  for (final provider in eligible) {
    add(provider.packageName);
  }
  return ordered.take(maxAttempts).toList(growable: false);
}

/// True when a provider's home answer carries no title in any row
/// (empty map, or only empty rails) — the shape that used to strand
/// a fresh install on a blank home.
bool homeContentIsEmpty<T>(Map<String, List<T>> data) =>
    data.values.every((row) => row.isEmpty);

/// Whether an empty home answer may switch providers on its own.
/// Only an automatic (first-run / previous fallback) selection may be
/// replaced: a provider the user picked by hand keeps its honest
/// empty state, however empty it is.
bool shouldAutoFallbackHome({
  required bool selectionIsAutomatic,
  required bool contentIsEmpty,
}) => selectionIsAutomatic && contentIsEmpty;

/// Preference rank of a provider name for automatic selection:
/// lower is more preferred (`All-in-one` 0, `4K HD` 1, anything
/// else 2). Used to upgrade an automatic pick made from a partial
/// provider list (first-run installs still landing) once a more
/// preferred provider appears, so the settled default is
/// deterministic instead of whichever plugin synced first.
int automaticProviderPreferenceRank(String providerName) {
  final index = _preferredProviderNames.indexOf(
    _normalizeProviderName(providerName),
  );
  return index == -1 ? _preferredProviderNames.length : index;
}

/// Language-aware first-run default (3.4.5): a provider declaring the
/// viewer's language (Hindi by default) wins, then one naming it, then
/// the aggregator order in [preferredFirstRunProviderId]. Null when no
/// provider advertises the language — the caller falls back as before.
String? preferredLanguageProviderId(
  Iterable<
    ({String packageName, String name, bool isDebug, List<String> languages})
  >
  providers, {
  String language = 'hi',
  bool hasSavedSelection = false,
}) {
  if (hasSavedSelection) return null;
  final code = normalizeLanguageCode(language);
  if (code.isEmpty || code == 'all') return null;
  ({String packageName, String name, bool isDebug, List<String> languages})?
  best;
  var bestScore = 0;
  for (final provider in providers) {
    if (provider.isDebug || provider.packageName.trim().isEmpty) continue;
    var score = 0;
    if (provider.languages.any((l) => normalizeLanguageCode(l) == code)) {
      score += 40;
    }
    if (detectLanguages(provider.name).contains(code)) score += 25;
    final normalized = _normalizeProviderName(provider.name);
    if (normalized.contains('allinone')) score += 18;
    if (normalized == '4khd') score += 10;
    // Only a real language signal counts; aggregator bonus alone must
    // not outrank the existing deterministic default order.
    if (score < 25) continue;
    if (score > bestScore ||
        (score == bestScore &&
            best != null &&
            provider.packageName.compareTo(best.packageName) < 0)) {
      best = provider;
      bestScore = score;
    }
  }
  return best?.packageName.trim();
}

String? _preferredNamedProviderId(
  Iterable<ExtensionProviderIdentity> providers,
  String normalizedName,
) {
  final matches =
      providers
          .where(
            (provider) =>
                !provider.isDebug &&
                _normalizeProviderName(provider.name) == normalizedName,
          )
          .map((provider) => provider.packageName.trim())
          .where((id) => id.isNotEmpty)
          .toList(growable: false)
        ..sort();

  return matches.isEmpty ? null : matches.first;
}

String _normalizeProviderName(String name) =>
    name.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
