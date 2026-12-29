/// Happy New Year notification (3.5.16): Jan 1 only, no popup.
/// Five messages rotate yearly — 2027 uses the first, each following
/// year the next, after the fifth it restarts from the first.
/// The year is always dynamic.
library;

const List<String> newYearMessages = [
  'A brand new year, a brand new story. Start {year} with a movie '
      'that stays with you — YumeFlix is ready when you are.',
  'New year, new watchlist. Pick the first film of {year} and let '
      'the year begin beautifully.',
  'The calendar changed, the magic did not. Celebrate {year} with '
      'a story worth remembering tonight.',
  'Here is to {year}: more laughter, more tears, more unforgettable '
      'scenes. Your next favourite is waiting.',
  'First day of {year}, first movie of the year. Make it a great '
      'one — press play and begin.',
];

/// Message for [year]: rotates through the five, restarting after.
String newYearMessageForYear(int year) {
  final index = (year - 2027) % newYearMessages.length;
  return newYearMessages[index].replaceAll('{year}', '$year');
}

String newYearTitleForYear(int year) => 'Happy New Year $year \u2744\uFE0F';

/// Only on Jan 1.
bool isNewYearDay(DateTime now) => now.month == 1 && now.day == 1;
