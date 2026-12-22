import 'dart:async';

import 'first_run_setup_state.dart';

/// Result of one install attempt, as reported by an installer seam.
class FirstRunInstallOutcome {
  const FirstRunInstallOutcome.success() : success = true, error = null;
  const FirstRunInstallOutcome.failure(this.error) : success = false;

  final bool success;

  /// Short, user-safe reason when [success] is false.
  final String? error;
}

/// Installs one item. [reportStatus] moves the row through
/// downloading -> installing; the engine owns pending/done/failed.
///
/// Implementations must not throw for ordinary failures (return
/// [FirstRunInstallOutcome.failure]); the engine still guards throws and
/// timeouts so a misbehaving installer can only fail its own row.
typedef FirstRunInstaller = Future<FirstRunInstallOutcome> Function(
  FirstRunItem item,
  void Function(FirstRunItemStatus status) reportStatus,
);

/// Runs setup items with limited parallelism, one automatic retry per item,
/// and a per-attempt timeout.
///
/// Why limited parallelism: a TV box decoding the home screen while twenty
/// plugin zips download and unzip at once is how first launch turns into a
/// slideshow (or an OOM kill). Three at a time keeps the pipe busy without
/// choking low-end hardware; the popup stays live because every status
/// change is reported through [onItemChanged] synchronously.
///
/// Crash-proofing contract: [run] never throws. Every item ends `done` or
/// `failed`; a throw, a timeout, or a hung installer only fails its row.
class FirstRunSetupEngine {
  FirstRunSetupEngine({
    required this.installer,
    this.concurrency = 3,
    this.maxAttempts = 2,
    this.perAttemptTimeout = const Duration(seconds: 90),
    this.retryDelay = const Duration(seconds: 2),
    this.onItemChanged,
  }) : assert(concurrency >= 1),
       assert(maxAttempts >= 1);

  final FirstRunInstaller installer;

  /// Maximum items installing at once.
  final int concurrency;

  /// Total attempts per item, including the first. 2 = one automatic retry.
  final int maxAttempts;

  /// Hard cap per attempt. A timed-out attempt may still finish in the
  /// background (the download layer is cancel-token aware, so in practice
  /// it aborts); its late status reports are ignored via an attempt token.
  final Duration perAttemptTimeout;

  /// Pause before the automatic retry, so a flaky network gets a breath.
  final Duration retryDelay;

  /// Called synchronously on every item status/attempt change.
  final void Function(FirstRunItem item)? onItemChanged;

  /// Runs [items] to completion and returns the final item list, in the
  /// original order. Items already terminal (done/skipped/failed from a
  /// resume snapshot) are left untouched unless [retryFailed] resets the
  /// failed ones to pending first.
  Future<List<FirstRunItem>> run(
    List<FirstRunItem> items, {
    bool retryFailed = false,
  }) async {
    final current = <String, FirstRunItem>{
      for (final item in items)
        item.id: (retryFailed && item.status == FirstRunItemStatus.failed)
            ? item.copyWith(
                status: FirstRunItemStatus.pending,
                attempts: 0,
                clearError: true,
              )
            : item,
    };
    if (retryFailed) {
      for (final item in current.values) {
        if (item.status == FirstRunItemStatus.pending) _emit(item);
      }
    }

    final queue = current.values
        .where((i) => i.status == FirstRunItemStatus.pending)
        .map((i) => i.id)
        .toList();
    var nextIndex = 0;

    void update(FirstRunItem item) {
      current[item.id] = item;
      _emit(item);
    }

    Future<void> worker() async {
      while (nextIndex < queue.length) {
        final id = queue[nextIndex++];
        await _runItem(current[id]!, update);
      }
    }

    final workerCount = concurrency.clamp(1, queue.isEmpty ? 1 : queue.length);
    await Future.wait([for (var i = 0; i < workerCount; i++) worker()]);

    return [for (final item in items) current[item.id]!];
  }

  Future<void> _runItem(
    FirstRunItem initial,
    void Function(FirstRunItem item) update,
  ) async {
    var item = initial;
    String? lastError;

    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      if (attempt > 1 && retryDelay > Duration.zero) {
        await Future<void>.delayed(retryDelay);
      }
      item = item.copyWith(
        status: FirstRunItemStatus.downloading,
        attempts: attempt,
        clearError: true,
      );
      update(item);

      // Attempt token: status reports from a timed-out attempt that later
      // wakes up must not repaint a row the retry already owns.
      var attemptLive = true;
      void reportStatus(FirstRunItemStatus status) {
        if (!attemptLive) return;
        if (status != FirstRunItemStatus.downloading &&
            status != FirstRunItemStatus.installing) {
          return; // The engine owns terminal states.
        }
        item = item.copyWith(status: status);
        update(item);
      }

      try {
        // `.then<FirstRunInstallOutcome>` normalises the future's runtime
        // type: an installer that only ever throws returns a
        // `Future<Never>` at runtime, and `.timeout` on that throws a
        // TypeError before subscribing — leaving the installer's real
        // error unhandled in the zone. The engine's contract is that a
        // misbehaving installer can only fail its own row.
        final outcome = await installer(item, reportStatus)
            .then<FirstRunInstallOutcome>((value) => value)
            .timeout(
              perAttemptTimeout,
              onTimeout: () => const FirstRunInstallOutcome.failure(
                'Timed out. Check your connection.',
              ),
            );
        attemptLive = false;
        if (outcome.success) {
          update(
            item.copyWith(status: FirstRunItemStatus.done, clearError: true),
          );
          return;
        }
        lastError = outcome.error ?? 'Download failed.';
      } catch (e) {
        attemptLive = false;
        lastError = _shortError(e);
      }
    }

    update(item.copyWith(status: FirstRunItemStatus.failed, error: lastError));
  }

  void _emit(FirstRunItem item) {
    try {
      onItemChanged?.call(item);
    } catch (_) {
      // A broken listener must never take the setup run down with it.
    }
  }

  /// Turns a thrown installer error into a short, user-safe row message.
  ///
  /// Installers are expected to return friendly failures, so a throw is
  /// already off-contract; raw transport text ("Connection reset by peer
  /// (0x0)", Dio/socket internals, URLs) must never reach the popup.
  /// Recognised transport failures map to a connection message, anything
  /// carrying raw-looking detail collapses to a generic line, and only a
  /// short plain message passes through.
  static String _shortError(Object error) {
    final text = error.toString().replaceFirst('Exception: ', '').trim();
    if (text.isEmpty) return 'Something went wrong.';
    final lower = text.toLowerCase();
    const transportMarkers = [
      'socketexception',
      'dioexception',
      'handshakeexception',
      'connection reset',
      'connection refused',
      'connection closed',
      'connection terminated',
      'failed host lookup',
      'network is unreachable',
      'errno',
      '0x',
      'http://',
      'https://',
    ];
    if (transportMarkers.any(lower.contains)) {
      return 'Download failed. Check your connection.';
    }
    if (lower.contains('timed out') || lower.contains('timeout')) {
      return 'Timed out. Check your connection.';
    }
    // Long or multi-line text is a stack/diagnostic dump, not a message.
    if (text.length > 120 || text.contains('\n')) {
      return 'Install failed.';
    }
    return text;
  }
}
