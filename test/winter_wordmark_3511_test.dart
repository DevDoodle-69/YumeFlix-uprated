import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('3.5.11 wordmark: Santa hat only, no snow caps or flake', () {
    final src =
        File('lib/shared/widgets/winter_wordmark.dart').readAsStringSync();
    expect(src.contains('_SnowCapsPainter'), isFalse);
    expect(src.contains('CustomPaint'), isFalse);
    expect(src.contains("Image.asset"), isTrue);
    expect(src.contains('fontSize * 1.03'), isTrue);
  });
}
