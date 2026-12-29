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

/// Flake count by device capability (3.5.0): clearly visible snowfall
/// balanced against readability — 90 phone / 72 TV (larger screen,
/// bigger flakes) / 48 low-end. Still one ticker + cached sprites,
/// capped well under the 150–200 researched packages default to.
int winterFlakeCount({required bool isTv, required bool isLowEnd}) =>
    isLowEnd ? 48 : (isTv ? 72 : 90);

/// Flake size multiplier: TV flakes read at 10 feet, so they are
/// drawn larger; low-end slightly smaller to save fill rate.
double winterFlakeScale({required bool isTv, required bool isLowEnd}) =>
    isTv ? 1.55 : (isLowEnd ? 0.9 : 1.15);
