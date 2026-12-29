import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('hero Watch only, tap artwork opens, shake snow, no dead toggle', () {
    final home = File(
      'lib/features/home/presentation/home_screen.dart',
    ).readAsStringSync();
    expect(home.contains('hero-watch-button'), isTrue);
    expect(home.contains('hero-info-button'), isFalse);
    expect(home.contains('onTap: _activate'), isTrue);

    final snow = File(
      'lib/shared/widgets/winter_snow_overlay.dart',
    ).readAsStringSync();
    expect(snow.contains('userAccelerometerEventStream'), isTrue);
    expect(snow.contains('_shakeImpulse'), isTrue);
    expect(snow.contains('winterThemeModeProvider'), isFalse);

    final tiles = File(
      'lib/features/settings/presentation/widgets/curation_settings_tiles.dart',
    ).readAsStringSync();
    expect(tiles.contains('WinterThemeTile'), isFalse);
  });
}
