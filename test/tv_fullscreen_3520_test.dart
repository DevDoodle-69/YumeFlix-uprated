import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
void main() {
  String read(String p) => File(p).readAsStringSync();
  test('TV fullscreen pinned wordmark no duplicate footer', () {
    final scaffold = read('lib/shared/widgets/app_scaffold.dart');
    expect(scaffold.contains('EdgeInsets.fromLTRB(22, 14, 22, 14)'), isFalse);
    expect(scaffold.contains('currentIndex == 3'), isFalse);
    final home = read('lib/features/home/presentation/home_screen.dart');
    expect(home.contains('wordmarkVisible: true'), isTrue);
    final player = read('lib/features/player/presentation/vlc/vlc_player_screen.dart');
    expect(player.contains('SystemNavigator.pop'), isFalse);
    expect(player.contains("context.go('/home')"), isTrue);
  });
}
