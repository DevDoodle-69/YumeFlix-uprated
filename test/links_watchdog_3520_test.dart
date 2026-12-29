import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('getting-links watchdog soft-refreshes in-app, never kicks out', () {
    final player = File(
      'lib/features/player/presentation/vlc/vlc_player_screen.dart',
    ).readAsStringSync();
    expect(player.contains('_linksWatchdog'), isTrue);
    expect(player.contains('Duration(seconds: 12)'), isTrue);
    expect(player.contains('_linksSoftRetries < 2'), isTrue);
    expect(player.contains('sharedPrewarmCoordinator.cache.remove'), isTrue);
    expect(player.contains('Refreshing links'), isTrue);
    expect(player.contains('SystemNavigator.pop'), isFalse);
  });
}
