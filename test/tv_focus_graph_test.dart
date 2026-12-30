import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/core/utils/layout_constants.dart';

String read(String path) => File(path).readAsStringSync();

void main() {
  test('TV overscan and rail geometry', () {
    expect(LayoutConstants.tvOverscanHorizontal, 48);
    expect(LayoutConstants.tvOverscanVertical, 27);
    expect(LayoutConstants.sidebarWidthCompact, 64);
    expect(LayoutConstants.tvContentLeftInset, 112);
  });

  test('TV version name stays 1.0.0, versionCode bumped', () {
    final gradle = read('android/app/build.gradle.kts');
    expect(gradle, contains('versionCode = 103'));
    expect(gradle, contains('versionName = "1.0.0"'));
  });

  test('explicit D-pad focus graph is wired', () {
    final home = read('lib/features/home/presentation/home_screen.dart');
    final header = read(
      'lib/features/home/presentation/widgets/dashboard_header_bar.dart',
    );
    final scaffold = read('lib/shared/widgets/app_scaffold.dart');
    final sidebar = read('lib/shared/widgets/app_sidebar.dart');
    expect(home, contains('_providerFocusNode'));
    expect(home, contains('hero-watch-button'));
    expect(header, contains('refreshFocusNode'));
    expect(header, contains('providerFocusNode'));
    expect(scaffold, contains('_restoreContentFocus'));
    expect(sidebar, contains('onMoveRight'));
    // No row arrows / tap copy on TV.
    final rail = read(
      'lib/features/explore/presentation/widgets/media_horizontal_list.dart',
    );
    expect(rail, contains('isDesktop && !kTvOnly'));
    expect(rail, contains('140.0'));
    expect(rail, contains('210.0'));
  });

  test('first-open Continue autofocus and OK activation', () {
    final sheet = read('lib/features/first_run/first_run_setup_sheet.dart');
    expect(sheet, contains('first-run-continue-button'));
    expect(sheet, contains('_continueFocusNode.requestFocus()'));
    expect(sheet, contains('LogicalKeyboardKey.select'));
  });

  test('no footer overlay in shell; single Settings footer', () {
    final scaffold = read('lib/shared/widgets/app_scaffold.dart');
    expect(scaffold, isNot(contains('TvFooter')));
    expect(File('lib/shared/widgets/tv_footer.dart').existsSync(), isFalse);
    final settings = read(
      'lib/features/settings/presentation/settings_screen.dart',
    );
    expect('Made With'.allMatches(settings).length, 1);
  });

  test('TV player Media3 primary with libVLC fallback marker', () {
    final player = read(
      'lib/features/player/presentation/vlc/vlc_player_screen.dart',
    );
    expect(player, contains('tvExoSuitable'));
    expect(player, contains('forceVlc: true'));
    expect(player, contains('Press OK to select'));
    final native = read(
      'packages/vlc_player/android/src/main/kotlin/com/lingjhf/vlc_player/VlcPlayerPlatformView.kt',
    );
    expect(native, contains('":yumeflix-engine=exoplayer"'));
    expect(native, contains('pendingPlayAfterAttach'));
  });
}
