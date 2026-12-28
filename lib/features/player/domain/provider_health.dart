/// Session health for stream providers (3.4.6).
///
/// A provider that answers a title with no streams — or throws instead of
/// answering — used to cost the viewer the whole title: the empty answer
/// won the resolve race, cross-provider fallback was cut off by its grace
/// window, and the next title asked the same provider first again. This
/// registry is the memory that was missing: empty/failed answers demote a
/// provider for the rest of the session, a real answer restores it, and
/// aggregation asks healthy providers before demoted ones.
///
/// Session-only on purpose. Provider quality changes with their sites, and
/// a demotion persisted across launches would punish a provider for one
/// bad evening forever. Pure logic, no Flutter, so the ordering rule is
/// unit-testable without plugins.
library;

/// How long a demotion lasts before it is forgiven on its own. A provider
/// whose site was down for ten minutes should not stay last all evening;
/// the next success also clears it immediately.
const Duration kProviderDemotionTtl = Duration(minutes: 30);

class ProviderHealthRegistry {
  ProviderHealthRegistry({this.ttl = kProviderDemotionTtl});

  final Duration ttl;

  /// Consecutive empty/failed answers per provider package, with when the
  /// latest one landed (for TTL forgiveness).
  final Map<String, ({int strikes, DateTime at})> _strikes = {};

  /// The provider answered a title with zero streams. That is a health
  /// signal, not a neutral result: it claimed the title and had nothing
  /// playable behind it.
  void recordEmpty(String packageName, {DateTime? now}) =>
      _strike(packageName, now: now);

  /// The provider threw / timed out instead of answering.
  void recordFailure(String packageName, {DateTime? now}) =>
      _strike(packageName, now: now);

  /// The provider produced streams: full restoration, however many strikes
  /// it had. One working answer outweighs the failures before it.
  void recordSuccess(String packageName) => _strikes.remove(packageName);

  void _strike(String packageName, {DateTime? now}) {
    if (packageName.isEmpty) return;
    final at = now ?? DateTime.now();
    final previous = _liveStrikes(packageName, at);
    _strikes[packageName] = (strikes: previous + 1, at: at);
  }

  int _liveStrikes(String packageName, DateTime now) {
    final entry = _strikes[packageName];
    if (entry == null) return 0;
    if (now.difference(entry.at) > ttl) {
      _strikes.remove(packageName);
      return 0;
    }
    return entry.strikes;
  }

  /// Consecutive strikes still counting against [packageName].
  int strikesOf(String packageName, {DateTime? now}) =>
      _liveStrikes(packageName, now ?? DateTime.now());

  bool isDemoted(String packageName, {DateTime? now}) =>
      strikesOf(packageName, now: now) > 0;

  /// [providers] reordered healthy-first, demoted last (most strikes
  /// last), original order preserved inside each band. Nobody is dropped:
  /// a demoted provider is still asked when it is the only one left, it
  /// just stops going first.
  List<T> order<T>(
    List<T> providers,
    String Function(T provider) packageOf, {
    DateTime? now,
  }) {
    final at = now ?? DateTime.now();
    final indexed = <({int index, int strikes, T provider})>[
      for (var i = 0; i < providers.length; i++)
        (
          index: i,
          strikes: _liveStrikes(packageOf(providers[i]), at),
          provider: providers[i],
        ),
    ];
    indexed.sort((a, b) {
      final byStrikes = a.strikes.compareTo(b.strikes);
      return byStrikes != 0 ? byStrikes : a.index.compareTo(b.index);
    });
    return [for (final entry in indexed) entry.provider];
  }

  void clear() => _strikes.clear();
}

/// The one registry the resolver and aggregation share for the session.
final ProviderHealthRegistry sharedProviderHealth = ProviderHealthRegistry();
