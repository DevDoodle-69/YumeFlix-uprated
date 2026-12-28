import 'package:flutter/material.dart';

import '../widgets/hotstar_player_style.dart';

/// The brightness / volume indicator shown while dragging or stepping.
///
/// A compact pill, centred and identical for both controls, so brightness
/// and volume read in exactly the same place with the same alignment
/// instead of two tall rails pinned to opposite edges. Kept deliberately
/// dumb: it renders a value someone else owns.
class PlayerRail extends StatelessWidget {
  const PlayerRail({
    required this.icon,
    required this.value,
    required this.label,
    this.onLeft = true,
    super.key,
  });

  final IconData icon;

  /// 0..1 of the track, already normalised by the caller. Volume can exceed
  /// 100%, so this is the fraction of the *maximum*, not of 100%.
  final double value;

  /// Text shown at the end of the pill, e.g. `140%`.
  final String label;

  /// Retained for call-site compatibility; the pill is centred either way.
  final bool onLeft;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.center,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.68),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: HotstarPlayerStyle.primaryText, size: 20),
              const SizedBox(width: 12),
              SizedBox(
                width: 120,
                height: 5,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: FractionallySizedBox(
                      widthFactor: value.clamp(0.0, 1.0),
                      heightFactor: 1,
                      child: const ColoredBox(
                        color: HotstarPlayerStyle.primaryText,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              SizedBox(
                width: 44,
                child: Text(
                  label,
                  textAlign: TextAlign.end,
                  style: const TextStyle(
                    color: HotstarPlayerStyle.primaryText,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
