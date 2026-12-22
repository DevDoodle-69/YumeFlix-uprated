import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 2.12.0 no-emoji audit: the app's own UI contains zero emoji
/// characters — in string literals AND in comments.
///
/// Scans every `.dart` file under `lib/`, excluding the generated
/// localizations (`lib/l10n/generated/`, Indic-script text with
/// zero-width joiners that naive emoji regexes flag). No other
/// exceptions.
void main() {
  group('no-emoji audit (lib)', () {
    test('no emoji code points in lib', () {
      final emoji = RegExp(
        r'[\u{1F000}-\u{1FAFF}\u{2600}-\u{27BF}\u{2B00}-\u{2BFF}\u{FE0F}\u{1F1E6}-\u{1F1FF}]',
        unicode: true,
      );
      final lib = Directory('lib');
      final offenders = <String>[];
      for (final entity in lib.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final path = entity.path.replaceAll('\\', '/');
        if (path.contains('lib/l10n/generated/')) continue;
        final content = entity.readAsStringSync();
        for (final match in emoji.allMatches(content)) {
          final line = content.substring(0, match.start).split('\n').length;
          offenders.add('$path:$line: ${match.group(0)}');
        }
      }
      expect(
        offenders,
        isEmpty,
        reason: 'Emoji in app UI strings/comments:\n${offenders.join('\n')}',
      );
    });
  });
}
