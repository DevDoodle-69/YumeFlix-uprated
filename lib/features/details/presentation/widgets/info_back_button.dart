import 'package:flutter/material.dart';

/// The info/details back arrow (3.4.9).
///
/// Deliberately NOT a SliverAppBar `leading` widget: on device (Undroid,
/// 3.4.8, two titles, five taps) the leading-slot arrow never received
/// the tap — the flexible-space hero / toolbar slot swallowed it — while
/// system Back (PopScope) worked, proving the pop handler itself was
/// fine. This button is a topmost [Stack] overlay with a full 48 dp
/// hit target, above the scroll view and hero, so nothing can sit
/// between the finger and [onPressed].
class InfoBackButton extends StatelessWidget {
  const InfoBackButton({super.key, required this.onPressed});

  final VoidCallback onPressed;

  static const Key buttonKey = ValueKey<String>('info-back-button');

  @override
  Widget build(BuildContext context) {
    return Positioned(
      top: MediaQuery.paddingOf(context).top + 4,
      left: 12,
      child: Material(
        color: Colors.black.withValues(alpha: 0.32),
        shape: const CircleBorder(side: BorderSide(color: Colors.white24)),
        clipBehavior: Clip.antiAlias,
        child: IconButton(
          key: buttonKey,
          icon: const Icon(Icons.arrow_back_rounded),
          tooltip: MaterialLocalizations.of(context).backButtonTooltip,
          onPressed: onPressed,
          style: IconButton.styleFrom(
            minimumSize: const Size(48, 48),
            fixedSize: const Size(48, 48),
            foregroundColor: Colors.white,
          ),
        ),
      ),
    );
  }
}
