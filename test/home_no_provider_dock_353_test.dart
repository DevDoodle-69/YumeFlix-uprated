import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('3.5.3 first Home actions clear the floating dock', () {
    final home = File('lib/features/home/presentation/home_screen.dart')
        .readAsStringSync();
    final pubspec = File('pubspec.yaml').readAsStringSync();

    expect(pubspec, contains('version: 3.5.3+3503'));
    // Exact dock reserve + breathing room; never the shell padding
    // (which already contains system inset + dock reserve).
    expect(
      home,
      contains('CustomBottomNavBar.reservedHeightFor(context) + 24'),
    );
    expect(
      home,
      isNot(contains('CustomBottomNavBar.contentBottomPadding(context) + 24')),
    );
    // Short phones compact artwork/spacing and keep Finish setup +
    // Select provider in one side-by-side row above the pill.
    expect(home, contains('constraints.maxHeight < 720'));
    expect(
      home,
      contains('_FannedGlassPlaceholders(height: compact ? 132 : 196)'),
    );
    expect(home, contains("ValueKey('home-no-provider-finish-setup')"));
    expect(home, contains("ValueKey('home-no-provider-select')"));
    expect(home, contains('Expanded(child: finishButton)'));
    expect(home, contains('Expanded(child: selectButton)'));
  });
}
