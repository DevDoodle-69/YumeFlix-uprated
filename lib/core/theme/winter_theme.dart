/// Winter theme season logic (3.4.5).
///
/// Auto-active every year from 10 December through 25 January inclusive,
/// then it stops by itself and returns the next 10 December. The viewer
/// can override in Settings: auto (season), on (always), off (never).
library;

enum WinterThemeMode { auto, on, off }

WinterThemeMode winterThemeModeFromName(String? name) => WinterThemeMode.values
    .firstWhere((m) => m.name == name, orElse: () => WinterThemeMode.auto);

/// Whether [date] is inside the winter window: Dec 10–31 or Jan 1–25.
bool isWinterSeason(DateTime date) =>
    (date.month == 12 && date.day >= 10) || (date.month == 1 && date.day <= 25);

bool winterThemeActive(WinterThemeMode mode, DateTime now) => switch (mode) {
  WinterThemeMode.on => true,
  WinterThemeMode.off => false,
  WinterThemeMode.auto => isWinterSeason(now),
};

/// Flake count by device capability. Light on purpose — researched
/// packages default to 150–200 flakes, which is a GPU tax on a TV stick
/// for decoration. This is a whisper of snow, everything stays visible.
int winterFlakeCount({required bool isTv, required bool isLowEnd}) =>
    (isTv || isLowEnd) ? 16 : 36;
