import 'package:flutter/material.dart';

import '../../../../core/theme/design_tokens.dart';
import '../../../../shared/focus/app_focus.dart';
import '../../../../shared/widgets/glass_card.dart';

/// Settings building blocks: grouped glass cards, one row language, and
/// the inline segmented control.
///
/// Layout contract (the 3.0.1 phone bug this file now guards against):
/// a row is icon chip + [Expanded] label column + a *small* trailing
/// control (switch / chevron / swatch). Wide controls — the theme
/// System/Dark/Light choice above all — never sit in the trailing slot:
/// they get their own full-width line under the label
/// ([SettingsThemeTile]). The old theme row put three pills in a
/// [ListTile] trailing slot; ListTile gave the pills their intrinsic
/// ~260 dp and squeezed the title into the ~1 character that was left,
/// so "App Theme" rendered vertically, letter by letter, under the
/// pills. Nothing in this file uses [ListTile] any more, the label
/// column is always [Expanded], and the trailing slot is width-capped,
/// so no future trailing widget can starve the label again.

/// Horizontal inset of a group (header + card) at phone widths; wider
/// screens (TV, desktop, tablet) breathe a little more.
double _groupInset(double width) => width >= 700 ? 24 : 16;

/// Scrolls the currently focused descendant into the middle of its
/// scrollable. D-pad only in practice: touch never moves focus here.
void _ensureFocusedVisible() {
  WidgetsBinding.instance.addPostFrameCallback((_) {
    final ctx = FocusManager.instance.primaryFocus?.context;
    final ro = ctx?.findRenderObject();
    if (ctx != null && ctx.mounted && ro != null) {
      Scrollable.maybeOf(ctx)?.position.ensureVisible(
        ro,
        alignment: 0.5,
        duration: const Duration(milliseconds: 380),
        curve: Curves.fastOutSlowIn,
      );
    }
  });
}

/// The 40 dp rounded icon well every settings row starts with.
class _SettingsIconChip extends StatelessWidget {
  final IconData icon;
  const _SettingsIconChip(this.icon);

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final colors = Theme.of(context).colorScheme;
    return Container(
      width: 40,
      height: 40,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: dark
            ? YumeDesign.accentContainer
            : colors.primaryContainer.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(YumeDesign.radiusControl),
        border: Border.all(
          color: dark ? YumeDesign.hairline : Colors.transparent,
        ),
      ),
      child: Icon(
        icon,
        size: 20,
        color: dark ? YumeDesign.accentLight : colors.primary,
      ),
    );
  }
}

/// Label + subtitle column. Always the [Expanded] half of a row, so the
/// text wraps at word boundaries and can never collapse to one
/// character per line.
class _SettingsLabels extends StatelessWidget {
  final String title;
  final String? subtitle;
  final bool isBeta;
  const _SettingsLabels({
    required this.title,
    this.subtitle,
    this.isBeta = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Flexible(
              child: Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  height: 1.25,
                  color: theme.colorScheme.onSurface,
                ),
              ),
            ),
            if (isBeta) ...[const SizedBox(width: 8), GlassChip.accent('BETA')],
          ],
        ),
        if (subtitle != null && subtitle!.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(
            subtitle!,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              fontSize: 12.5,
              height: 1.35,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }
}

/// Hairline between rows, inset to the label column. Always present
/// between rows (never removed on focus), so focusing a row cannot
/// shift the rows below it.
class _SettingsDivider extends StatelessWidget {
  const _SettingsDivider();

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Divider(
      height: 1,
      thickness: 1,
      // 16 row padding + 40 icon chip + 12 gap = label column start.
      indent: 68,
      endIndent: 16,
      color: dark
          ? YumeDesign.hairline
          : Theme.of(context).dividerColor.withValues(alpha: 0.7),
    );
  }
}

class SettingsGroup extends StatelessWidget {
  final String title;

  /// One quiet line under the category title saying what lives here.
  final String? description;
  final List<Widget> children;

  /// Whether the rows sit on a card of their own.
  ///
  /// True on the Settings page, where the card is what separates a group
  /// from the scaffold behind it. False inside a dialog, where the rows
  /// stay bare on the dialog surface and their dividers do the grouping.
  final bool filled;

  const SettingsGroup({
    super.key,
    required this.title,
    this.description,
    required this.children,
    this.filled = true,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    return LayoutBuilder(
      builder: (context, constraints) {
        final inset = _groupInset(constraints.maxWidth);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(inset + 2, 2, inset, 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Small accent tick beside the small-caps header.
                  Container(
                    width: 3,
                    height: description == null ? 16 : 30,
                    margin: const EdgeInsets.only(top: 1),
                    decoration: BoxDecoration(
                      color: YumeDesign.accent,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title.toUpperCase(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontSize: 12,
                            // accentFill is too dark for small text on the
                            // canvas; the light sage is its readable form.
                            color: dark
                                ? YumeDesign.accentLight
                                : theme.colorScheme.primary,
                            fontWeight: FontWeight.w800,
                            letterSpacing: YumeDesign.overlineTracking,
                            height: 1.2,
                          ),
                        ),
                        if (description != null) ...[
                          const SizedBox(height: 2),
                          Text(
                            description!,
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontSize: 12.5,
                              height: 1.3,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: inset),
              child: filled
                  // Fake glass on purpose, on every form factor: a real
                  // BackdropFilter per group re-blurs on every scroll
                  // frame and ghosts the rows moving under it (the
                  // smeared/overlapping rows in the 3.0.1 screenshots).
                  // A translucent fill + hairline + soft black shadow
                  // reads the same over the settings gradient, costs no
                  // saveLayer, and is the TV/low-end path everywhere.
                  ? GlassSurface(
                      quality: GlassQuality.fake,
                      borderRadius: YumeDesign.panelRadius,
                      fakeFill: dark
                          ? YumeDesign.surface.withValues(alpha: 0.82)
                          : theme.colorScheme.surfaceContainerLow,
                      borderColor: dark
                          ? YumeDesign.glassBorder
                          : theme.colorScheme.outlineVariant,
                      child: ClipRRect(
                        borderRadius: YumeDesign.panelRadius,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: children,
                        ),
                      ),
                    )
                  : Column(mainAxisSize: MainAxisSize.min, children: children),
            ),
          ],
        );
      },
    );
  }
}

/// One settings row: icon chip, expanded label + subtitle, and a small
/// trailing control (or a chevron when the row opens something).
///
/// D-pad: the row's [InkWell] is the single focus target (an externally
/// supplied [focusNode] is handed to it directly, so `requestFocus()`
/// lands on the row and OK activates it). Switches are excluded from
/// traversal — the row itself toggles them.
class SettingsTile extends StatefulWidget {
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool isLast;
  final bool isBeta;
  final FocusNode? focusNode;

  const SettingsTile({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.trailing,
    this.onTap,
    this.isLast = false,
    this.isBeta = false,
    this.focusNode,
  });

  @override
  State<SettingsTile> createState() => _SettingsTileState();
}

class _SettingsTileState extends State<SettingsTile> {
  bool _isFocused = false;

  @override
  Widget build(BuildContext context) {
    final showFocus = showFocusIndicator(context, _isFocused);
    final trailing = widget.trailing;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Focus(
          // Passive observer: the InkWell below is the focus target;
          // hasFocus here reflects any focused descendant.
          canRequestFocus: false,
          skipTraversal: true,
          onFocusChange: (f) {
            setState(() => _isFocused = f);
            if (f) _ensureFocusedVisible();
          },
          child: AnimatedContainer(
            duration: AppFocus.duration,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              // Neutral wash + neutral ring, keyboard/D-pad only (see
              // app_focus.dart). The border is always present at full
              // width — transparent when unfocused — so focus never
              // changes the row's size.
              color: AppFocus.rowTint(context, focused: showFocus),
              border: Border.all(
                color: showFocus
                    ? AppFocus.ringColor(context)
                    : Colors.transparent,
                width: AppFocus.ringWidth,
              ),
            ),
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                focusNode: widget.focusNode,
                borderRadius: BorderRadius.circular(20),
                focusColor: Colors.transparent,
                hoverColor: Theme.of(context).colorScheme.onSurface
                    .withValues(alpha: 0.05),
                onTap: widget.onTap,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 13,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      _SettingsIconChip(widget.icon),
                      const SizedBox(width: 12),
                      Expanded(
                        child: _SettingsLabels(
                          title: widget.title,
                          subtitle: widget.subtitle,
                          isBeta: widget.isBeta,
                        ),
                      ),
                      const SizedBox(width: 12),
                      if (trailing != null)
                        // Width-capped by construction: even a wide
                        // trailing widget can never squeeze the label
                        // column below a readable width. Wide controls
                        // belong under the label (SettingsThemeTile).
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 132),
                          child: ExcludeFocus(
                            excluding: trailing is Switch,
                            child: trailing,
                          ),
                        )
                      else
                        Icon(
                          Icons.chevron_right_rounded,
                          size: 20,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        if (!widget.isLast) const _SettingsDivider(),
      ],
    );
  }
}

/// The App Theme row: label on top, full-width segmented control below
/// it. There is deliberately no row tap and no dialog — the three
/// segments are the whole interaction, each one D-pad focusable.
class SettingsThemeTile extends StatelessWidget {
  final ThemeMode selected;
  final ValueChanged<ThemeMode> onChanged;
  final String title;
  final String? subtitle;
  final String systemLabel;
  final String darkLabel;
  final String lightLabel;
  final bool isLast;

  const SettingsThemeTile({
    super.key,
    required this.selected,
    required this.onChanged,
    this.title = 'App Theme',
    this.subtitle,
    this.systemLabel = 'System',
    this.darkLabel = 'Dark',
    this.lightLabel = 'Light',
    this.isLast = false,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  const _SettingsIconChip(Icons.dark_mode_rounded),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _SettingsLabels(title: title, subtitle: subtitle),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              SettingsSegmentedPills<ThemeMode>(
                selected: selected,
                onChanged: onChanged,
                options: [
                  (
                    value: ThemeMode.system,
                    label: systemLabel,
                    icon: Icons.brightness_auto_rounded,
                  ),
                  (
                    value: ThemeMode.dark,
                    label: darkLabel,
                    icon: Icons.dark_mode_rounded,
                  ),
                  (
                    value: ThemeMode.light,
                    label: lightLabel,
                    icon: Icons.light_mode_rounded,
                  ),
                ],
              ),
            ],
          ),
        ),
        if (!isLast) const _SettingsDivider(),
      ],
    );
  }
}

/// A full-width segmented control for a small, closed choice: equal
/// segments in one track, the selected pill sliding between them.
/// Each segment is its own D-pad focus target with the shared neutral
/// focus ring — no accent glow, no dialog behind it.
class SettingsSegmentedPills<T> extends StatelessWidget {
  final List<({T value, String label, IconData icon})> options;
  final T selected;
  final ValueChanged<T> onChanged;

  const SettingsSegmentedPills({
    super.key,
    required this.options,
    required this.selected,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final colors = theme.colorScheme;
    final selectedIndex = options.indexWhere((o) => o.value == selected);
    // Grow with text scaling (capped) so large-text labels are not
    // clipped by the fixed track height. 56 dp at default scale:
    // 3 dp track padding + 1 dp track border top/bottom leaves
    // each segment a full 48 dp touch height (it was 40).
    final textScale = MediaQuery.textScalerOf(context).scale(1);
    return Container(
      height: (56 * textScale.clamp(1.0, 1.35)).toDouble(),
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: dark
            ? Colors.white.withValues(alpha: 0.05)
            : colors.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: YumeDesign.pillRadius,
        border: Border.all(
          color: dark ? YumeDesign.hairline : colors.outlineVariant,
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final segmentWidth = constraints.maxWidth / options.length;
          return Stack(
            children: [
              if (selectedIndex >= 0)
                AnimatedPositioned(
                  duration: YumeDesign.durationMedium,
                  curve: YumeDesign.curveEmphasized,
                  left: selectedIndex * segmentWidth,
                  top: 0,
                  bottom: 0,
                  width: segmentWidth,
                  child: Container(
                    decoration: BoxDecoration(
                      color: dark
                          ? YumeDesign.accentContainer
                          : colors.primaryContainer,
                      borderRadius: YumeDesign.pillRadius,
                      border: Border.all(
                        color: dark ? YumeDesign.accent : colors.primary,
                        width: 1,
                      ),
                    ),
                  ),
                ),
              Row(
                children: [
                  for (final option in options)
                    Expanded(
                      child: _Segment<T>(
                        option: option,
                        selected: option.value == selected,
                        dark: dark,
                        onTap: () => onChanged(option.value),
                      ),
                    ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}

class _Segment<T> extends StatefulWidget {
  final ({T value, String label, IconData icon}) option;
  final bool selected;
  final bool dark;
  final VoidCallback onTap;
  const _Segment({
    required this.option,
    required this.selected,
    required this.dark,
    required this.onTap,
  });

  @override
  State<_Segment<T>> createState() => _SegmentState<T>();
}

class _SegmentState<T> extends State<_Segment<T>> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final showFocus = showFocusIndicator(context, _focused);
    final selected = widget.selected;
    final foreground = selected
        ? (widget.dark ? YumeDesign.textPrimary : colors.onPrimaryContainer)
        : colors.onSurfaceVariant;
    return Focus(
      // Observer only — the InkWell is the one focus target, so D-pad
      // traversal stops exactly once per segment.
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (f) {
        setState(() => _focused = f);
        if (f) _ensureFocusedVisible();
      },
      child: AnimatedContainer(
        duration: AppFocus.duration,
        // Foreground, so the ring paints over the segment edge
        // instead of insetting the InkWell below 48 dp.
        foregroundDecoration: BoxDecoration(
          borderRadius: YumeDesign.pillRadius,
          border: Border.all(
            color: showFocus ? AppFocus.ringColor(context) : Colors.transparent,
            width: AppFocus.ringWidth,
          ),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: Semantics(
            button: true,
            selected: selected,
            label: widget.option.label,
            child: InkWell(
              borderRadius: YumeDesign.pillRadius,
              focusColor: Colors.transparent,
              hoverColor: colors.onSurface.withValues(alpha: 0.06),
              onTap: widget.onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                // The Semantics node above already carries the label.
                // Centre the icon+label group as one unit: a plain
                // Row with a Flexible label stretches to the full
                // segment width and left-aligns the group, so short
                // labels ("Dark") sat off-centre. Min-size row inside
                // a Center, label loose-flex so long labels still
                // ellipsise instead of overflowing.
                child: ExcludeSemantics(
                  child: Center(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Icon(
                          widget.option.icon,
                          size: 16,
                          color: selected
                              ? (widget.dark
                                    ? YumeDesign.accentLight
                                    : colors.onPrimaryContainer)
                              : colors.onSurfaceVariant,
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          fit: FlexFit.loose,
                          child: Text(
                            widget.option.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 13,
                              height: 1.1,
                              fontWeight: selected
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                              color: foreground,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
