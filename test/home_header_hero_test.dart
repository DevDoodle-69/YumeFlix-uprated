import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/features/home/presentation/home_screen.dart';

/// Home header/hero regressions:
///  * the wordmark hides on scroll down and returns on scroll up,
///    with hysteresis so it cannot flicker, and is always shown
///    near the top;
///  * hero titles wrap on word boundaries with auto-shrink — never
///    a mid-word break like "UNACCUSTOME / D EARTH".
void main() {
  group('WordmarkScrollVisibility', () {
    test('always visible near the top', () {
      final logic = WordmarkScrollVisibility();
      expect(logic.update(0), isTrue);
      expect(logic.update(40), isTrue);
      expect(logic.update(80), isTrue);
    });

    test('hides only after 48 dp of accumulated downward travel', () {
      final logic = WordmarkScrollVisibility();
      logic.update(60);
      expect(logic.update(100), isTrue); // +40: still shown
      expect(logic.update(109), isFalse); // +49 total: hidden
    });

    test('accumulates small deltas and ignores jitter', () {
      final logic = WordmarkScrollVisibility();
      logic.update(60);
      expect(logic.update(100), isTrue); // +40 accumulated
      expect(logic.update(120), isFalse); // +60 total: hidden
      // Jitter around the resting point must not flicker it back.
      expect(logic.update(115), isFalse);
      expect(logic.update(118), isFalse);
      expect(logic.update(114), isFalse);
    });

    test('returns after 32 dp of accumulated upward travel', () {
      final logic = WordmarkScrollVisibility();
      logic.update(60);
      logic.update(140); // +80: hidden
      expect(logic.visible, isFalse);
      expect(logic.update(112), isFalse); // -28: not yet
      expect(logic.update(106), isTrue); // -34 total: shown
    });

    test('returning near the top always shows it', () {
      final logic = WordmarkScrollVisibility();
      logic.update(60);
      logic.update(300);
      expect(logic.visible, isFalse);
      expect(logic.update(50), isTrue);
    });
  });

  group('layoutHeroTitle', () {
    const style = TextStyle(
      fontWeight: FontWeight.w800,
      letterSpacing: -0.5,
      height: 1.04,
    );

    ({double fontSize, List<String> lines}) layout(
      String title, {
      double maxWidth = 343,
    }) {
      return layoutHeroTitle(
        title: title,
        maxWidth: maxWidth,
        baseFontSize: 42,
        minFontSize: 24,
        style: style,
        textScaler: TextScaler.noScaling,
      );
    }

    test('UNACCUSTOMED EARTH wraps on the word boundary', () {
      final result = layout('UNACCUSTOMED EARTH', maxWidth: 300);
      expect(result.lines.join(' '), 'UNACCUSTOMED EARTH');
      for (final line in result.lines) {
        // No line is a fragment of a word.
        expect(
          ['UNACCUSTOMED', 'EARTH', 'UNACCUSTOMED EARTH'].contains(line),
          isTrue,
        );
      }
      expect(result.lines.length, lessThanOrEqualTo(2));
    });

    test('auto-shrinks when a single word is too wide', () {
      final result = layout('UNACCUSTOMED EARTH', maxWidth: 300);
      expect(result.fontSize, lessThan(42));
      expect(result.fontSize, greaterThanOrEqualTo(24));
    });

    test('short title keeps the base size on one line', () {
      final result = layout('TANTARA');
      expect(result.fontSize, 42);
      expect(result.lines, ['TANTARA']);
    });

    test('long title wraps to three lines, never truncated', () {
      final result = layout(
        'THE QUICK BROWN FOX JUMPS OVER THE LAZY DOG AGAIN TONIGHT',
        maxWidth: 280,
      );
      expect(result.lines.length, lessThanOrEqualTo(3));
      expect(
        result.lines.join(' '),
        'THE QUICK BROWN FOX JUMPS OVER THE LAZY DOG AGAIN TONIGHT',
      );
    });

    test('Spider-Man long title keeps every word', () {
      final result = layout(
        'SPIDER-MAN ACROSS THE SPIDER-VERSE PART TWO',
        maxWidth: 300,
      );
      expect(result.lines.length, lessThanOrEqualTo(3));
      expect(
        result.lines.join(' '),
        'SPIDER-MAN ACROSS THE SPIDER-VERSE PART TWO',
      );
    });

    test('single over-long word stops at the floor, unbroken', () {
      final result = layout(
        'SUPERCALIFRAGILISTICEXPIALIDOCIOUS',
        maxWidth: 200,
      );
      expect(result.fontSize, 24);
      // The word itself is never split; the single-line Text
      // ellipsizes it at render time.
      expect(result.lines, ['SUPERCALIFRAGILISTICEXPIALIDOCIOUS']);
    });
  });
}
