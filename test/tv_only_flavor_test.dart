import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
void main() {
  test('TV flavor is separate and leanback only', () {
    final gradle = File('android/app/build.gradle.kts').readAsStringSync();
    final manifest = File('android/app/src/tv/AndroidManifest.xml').readAsStringSync();
    expect(gradle, contains('yume.flix.tv.by.nzr'));
    expect(manifest, contains('android.software.leanback'));
    expect(manifest, contains('LEANBACK_LAUNCHER'));
    expect(manifest, isNot(contains('category.LAUNCHER')));
    expect(File('lib/main.dart').readAsStringSync(), contains('if (!kTvOnly) result = WinterSnowOverlay'));
  });
}
