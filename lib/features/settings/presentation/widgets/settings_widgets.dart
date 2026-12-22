import 'package:flutter/material.dart';

import '../../../../core/theme/design_tokens.dart';
import '../../../../core/utils/layout_constants.dart';
import '../../../../shared/focus/app_focus.dart';
import '../../../../shared/widgets/glass_card.dart';

class SettingsGroup extends StatelessWidget {
  final String title;
  final List<Widget> children;

  /// Whether the rows sit on a card of their own.
  ///
  /// True on the Settings page, where the card is what separates a group from
  /// the scaffold behind it. False inside a dialog: the card fills with
  /// [ColorScheme.surface], which the dark theme pins to pure black, so on a
  /// dialog's own surface it reads as a black box floating in a grey panel
  /// rather than as a group. The tiles keep their dividers either way, which
  /// is what actually groups them.
  final bool filled;

  const SettingsGroup({
    super.key,
    required this.title,
    required this.children,
    this.filled = true,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: LayoutConstants.spacingMd,
            vertical: LayoutConstants.spacingSm,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title.toUpperCase(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                  // accentFill is too dark for small text on the canvas;
                  // the light sage is the readable form of the accent.
                  color: Theme.of(context).brightness == Brightness.dark
                      ? YumeDesign.accentLight
                      : Theme.of(context).colorScheme.primary,
                  fontWeight: FontWeight.w800,
                  letterSpacing: YumeDesign.overlineTracking,
                ),
              ),
              const SizedBox(height: 6),
              Container(
                width: 30,
                height: 3,
                decoration: BoxDecoration(
                  color: YumeDesign.accent,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: LayoutConstants.spacingMd,
          ),
          // 3.0: rows sit in one glass panel (panel radius, hairline,
          // soft black shadow) rather than a canvas-coloured box that
          // only a border separated from the page. Inside a dialog
          // ([filled] false) the rows stay bare on the dialog surface.
          child: filled
              ? GlassSurface(
                  borderRadius: YumeDesign.panelRadius,
                  fill: Theme.of(context).brightness == Brightness.dark
                      ? YumeDesign.glassFill
                      : Theme.of(context).colorScheme.surfaceContainerLow,
                  fakeFill: Theme.of(context).brightness == Brightness.dark
                      ? YumeDesign.surface
                      : Theme.of(context).colorScheme.surfaceContainerLow,
                  borderColor: Theme.of(context).brightness == Brightness.dark
                      ? YumeDesign.glassBorder
                      : Theme.of(context).colorScheme.outlineVariant,
                  child: ClipRRect(
                    borderRadius: YumeDesign.panelRadius,
                    child: Column(children: children),
                  ),
                )
              : Column(children: children),
        ),
      ],
    );
  }
}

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
    final primary = Theme.of(context).colorScheme.primary;
    final showFocus = showFocusIndicator(context, _isFocused);
    return Column(
      children: [
        Focus(
          // Passive observer — we want the inner ListTile's InkWell to remain
          // the actual focus target (it's what handles onTap when OK is
          // pressed). hasFocus on this node reflects "any descendant focused"
          // so onFocusChange still fires when the tile is reached.
          focusNode: widget.focusNode,
          canRequestFocus: false,
          skipTraversal: true,
          onFocusChange: (f) {
            setState(() => _isFocused = f);
            if (f) {
              // Center the focused setting row in the viewport.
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
          },
          child: AnimatedContainer(
            duration: AppFocus.duration,
            decoration: BoxDecoration(
              borderRadius: YumeDesign.panelRadius,
              // A neutral wash and a neutral ring, and only for whoever is
              // driving the app without a pointer. What was here was a 22 %
              // accent fill and a 2 dp accent border that stayed on screen
              // after a tap on a phone, where nothing about the interaction
              // called for a focus indicator at all.
              color: AppFocus.rowTint(context, focused: showFocus),
              border:
                  AppFocus.border(context, focused: showFocus) ??
                  Border.all(
                    color: Colors.transparent,
                    width: AppFocus.ringWidth,
                  ),
            ),
            child: Material(
              type: MaterialType.transparency,
              child: ListTile(
                focusColor: Colors.transparent,
                hoverColor: Theme.of(context).colorScheme.onSurface
                    .withValues(alpha: 0.06),
                leading: Container(
                  padding: const EdgeInsets.all(LayoutConstants.spacingXs),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.primaryContainer,
                    borderRadius: BorderRadius.circular(
                      YumeDesign.radiusControl,
                    ),
                    border: Border.all(
                      color: Theme.of(context).brightness == Brightness.dark
                          ? YumeDesign.hairline
                          : Colors.transparent,
                    ),
                  ),
                  child: Icon(
                    widget.icon,
                    color: Theme.of(context).brightness == Brightness.dark
                        ? YumeDesign.accentLight
                        : primary,
                    size: 20,
                  ),
                ),
                title: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        widget.title,
                        style: const TextStyle(fontWeight: FontWeight.w500),
                      ),
                    ),
                    if (widget.isBeta) ...[
                      const SizedBox(width: 8),
                      GlassChip.accent('BETA'),
                    ],
                  ],
                ),
                subtitle: widget.subtitle != null
                    ? Text(
                        widget.subtitle!,
                        style: TextStyle(
                          color: Theme.of(context).textTheme.bodySmall?.color,
                        ),
                      )
                    : null,
                trailing: widget.trailing != null
                    ? ExcludeFocus(
                        excluding: true,
                        child: showFocus
                            ? SwitchTheme(
                                data: SwitchThemeData(
                                  thumbIcon:
                                      WidgetStateProperty.resolveWith<Icon?>((
                                        states,
                                      ) {
                                        if (states.contains(
                                          WidgetState.selected,
                                        )) {
                                          return const Icon(
                                            Icons.check_rounded,
                                            size: 14,
                                          );
                                        } else {
                                          return const Icon(
                                            Icons.close_rounded,
                                            size: 14,
                                          );
                                        }
                                      }),
                                ),
                                child: widget.trailing!,
                              )
                            : widget.trailing!,
                      )
                    : const Icon(Icons.chevron_right_rounded, size: 20),
                onTap: widget.onTap,
                shape: const RoundedRectangleBorder(
                  borderRadius: YumeDesign.panelRadius,
                ),
              ),
            ),
          ),
        ),
        if (!widget.isLast && !showFocus)
          Divider(
            height: 1,
            indent: 56,
            endIndent: 16,
            color: Theme.of(context).brightness == Brightness.dark
                ? YumeDesign.hairline
                : Theme.of(context).dividerColor.withValues(alpha: 0.8),
          ),
      ],
    );
  }
}
