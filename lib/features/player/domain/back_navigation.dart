/// One press, one pop.
///
/// On a television a single Back press does not reliably arrive once. Some
/// sets deliver it as a key event *and* as a `popRoute`; a held or bouncing
/// remote button repeats; and the viewer, seeing a slow exit transition on a
/// weak stick, presses again. Every route in the details -> sources ->
/// player chain stays in the tree for the whole of its exit transition, so
/// an unguarded `Navigator.pop()` in a back handler runs once per delivery
/// and pops one route per delivery: player, then details, then the shell
/// itself - which closes the app and reads to the viewer as a crash.
///
/// [LeaveOnceGuard] is the latch every one of those handlers shares: the
/// first delivery claims the leave, every later one is dropped. It is pure
/// logic with no Flutter dependency so the rule can be tested without a
/// navigator, a remote, or a native player.
library;

/// Latches the first "leave this route" claim and refuses the rest.
class LeaveOnceGuard {
  bool _leaving = false;

  /// Whether a leave has already been claimed.
  bool get isLeaving => _leaving;

  /// Claims the leave. Returns true exactly once - for the first caller -
  /// and false for every caller after that, however the press was delivered.
  bool tryLeave() {
    if (_leaving) return false;
    _leaving = true;
    return true;
  }

  /// Hands the claim back, for a leave that did not happen after all (a
  /// download that failed to start, a sheet that stays open). Never call
  /// this once a pop has actually been issued: the route is on its way out
  /// and a second claim would pop whatever is underneath it.
  void reset() => _leaving = false;
}
