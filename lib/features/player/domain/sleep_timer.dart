/// Sleep timer (3.4.5): pause playback after a chosen duration, or at
/// the end of the current episode.
///
/// Pure scheduling logic with an injectable clock; the player screen owns
/// the actual pause. "End of episode" is a mode, not a duration, because
/// the remaining time changes when the viewer seeks.
library;

enum SleepTimerMode { off, duration, endOfEpisode }

class SleepTimer {
  SleepTimer({DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  SleepTimerMode _mode = SleepTimerMode.off;
  DateTime? _deadline;

  SleepTimerMode get mode => _mode;
  bool get isArmed => _mode != SleepTimerMode.off;

  /// Choices the picker offers, in minutes. 0 = off, -1 = end of episode.
  static const List<int> choicesMinutes = [0, 15, 30, 45, 60, 90, -1];

  void armMinutes(int minutes) {
    if (minutes == 0) {
      cancel();
    } else if (minutes < 0) {
      _mode = SleepTimerMode.endOfEpisode;
      _deadline = null;
    } else {
      _mode = SleepTimerMode.duration;
      _deadline = _clock().add(Duration(minutes: minutes));
    }
  }

  void cancel() {
    _mode = SleepTimerMode.off;
    _deadline = null;
  }

  /// Time left for a duration timer, or null for off/end-of-episode.
  Duration? get remaining {
    final deadline = _deadline;
    if (_mode != SleepTimerMode.duration || deadline == null) return null;
    final left = deadline.difference(_clock());
    return left.isNegative ? Duration.zero : left;
  }

  /// Whether a duration timer has fired. The caller pauses and cancels;
  /// this stays true until then so a missed tick cannot lose the firing.
  bool get durationExpired =>
      _mode == SleepTimerMode.duration &&
      _deadline != null &&
      !_clock().isBefore(_deadline!);

  /// Whether playback reaching [position] of [duration] should pause for
  /// an end-of-episode timer. Fires in the last second (or on ended),
  /// never mid-episode, and never for live/unknown durations.
  bool endOfEpisodeReached({
    required Duration position,
    required Duration duration,
    bool ended = false,
  }) {
    if (_mode != SleepTimerMode.endOfEpisode) return false;
    if (ended) return true;
    if (duration <= Duration.zero) return false;
    return duration - position <= const Duration(seconds: 1);
  }

  String get label => switch (_mode) {
    SleepTimerMode.off => 'Off',
    SleepTimerMode.endOfEpisode => 'End of episode',
    SleepTimerMode.duration => () {
      final left = remaining ?? Duration.zero;
      final minutes = (left.inSeconds / 60).ceil();
      return minutes <= 1 ? '1 min left' : '$minutes min left';
    }(),
  };
}
