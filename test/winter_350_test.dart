import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/core/theme/winter_theme.dart';

void main() {
  test('3.5.0 snow visible counts + TV scale', () {
    expect(winterFlakeCount(isTv: false, isLowEnd: false), 90);
    expect(winterFlakeCount(isTv: true, isLowEnd: false), 72);
    expect(winterFlakeCount(isTv: false, isLowEnd: true), 48);
    expect(winterFlakeScale(isTv: true, isLowEnd: false), greaterThan(1.4));
  });
  test('season auto Dec10-Jan25', () {
    expect(isWinterSeason(DateTime(2026, 12, 10)), isTrue);
    expect(isWinterSeason(DateTime(2027, 1, 25)), isTrue);
    expect(isWinterSeason(DateTime(2027, 1, 26)), isFalse);
    expect(isWinterSeason(DateTime(2026, 12, 9)), isFalse);
  });
}
