import 'package:flutter/material.dart';

import '../focus/app_focus.dart';

class ExpandableText extends StatefulWidget {
  final String text;
  final int maxLines;
  final TextStyle? style;
  final TextAlign? textAlign;

  const ExpandableText({
    super.key,
    required this.text,
    this.maxLines = 4,
    this.style,
    this.textAlign,
  });

  @override
  State<ExpandableText> createState() => _ExpandableTextState();
}

class _ExpandableTextState extends State<ExpandableText> {
  bool _isExpanded = false;
  bool _toggleFocused = false;

  void _toggle() => setState(() => _isExpanded = !_isExpanded);

  // Cached `TextPainter.didExceedMaxLines` result. Recomputed only when the
  // input that affects it (text, maxLines, style, max width) actually
  // changes — not on every parent rebuild. Without this, scrolling /
  // theming / locale change can re-run a full TextPainter.layout() for
  // multi-hundred-character synopses every frame.
  bool _didExceedMaxLines = false;
  String? _cachedText;
  int? _cachedMaxLines;
  double? _cachedMaxWidth;
  TextStyle? _cachedStyle;
  double? _cachedTextScale;
  TextDirection? _cachedDirection;

  bool _recomputeIfNeeded(BuildContext context, BoxConstraints constraints) {
    // The measure must match the render: at a large text scale (or
    // in RTL) an unscaled LTR measure under-counts lines, so the
    // synopsis truncated with no Read more toggle to expand it.
    final textScaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    if (_cachedText == widget.text &&
        _cachedMaxLines == widget.maxLines &&
        _cachedMaxWidth == constraints.maxWidth &&
        _cachedStyle == widget.style &&
        _cachedTextScale == textScaler.scale(1) &&
        _cachedDirection == direction) {
      return _didExceedMaxLines;
    }
    _cachedTextScale = textScaler.scale(1);
    _cachedDirection = direction;
    final textPainter = TextPainter(
      text: TextSpan(text: widget.text, style: widget.style),
      maxLines: widget.maxLines,
      textDirection: direction,
      textScaler: textScaler,
    )..layout(maxWidth: constraints.maxWidth);
    _didExceedMaxLines = textPainter.didExceedMaxLines;
    textPainter.dispose();
    _cachedText = widget.text;
    _cachedMaxLines = widget.maxLines;
    _cachedMaxWidth = constraints.maxWidth;
    _cachedStyle = widget.style;
    return _didExceedMaxLines;
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return LayoutBuilder(
      builder: (context, constraints) {
        final isTruncated = _recomputeIfNeeded(context, constraints);

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.text,
              maxLines: _isExpanded ? null : widget.maxLines,
              overflow: _isExpanded
                  ? TextOverflow.visible
                  : TextOverflow.ellipsis,
              style: widget.style,
              textAlign: widget.textAlign,
            ),
            if (isTruncated || _isExpanded) ...[
              const SizedBox(height: 4),
              // Focusable toggle with a clear keyboard/D-pad focus cue (the
              // default InkWell focus overlay is invisible over the hero image).
              // FocusableActionDetector only highlights for keyboard/remote
              // navigation — never for a touch tap — and maps Enter/Select to
              // the toggle.
              FocusableActionDetector(
                mouseCursor: SystemMouseCursors.click,
                onShowFocusHighlight: (v) => setState(() => _toggleFocused = v),
                actions: <Type, Action<Intent>>{
                  ActivateIntent: CallbackAction<ActivateIntent>(
                    onInvoke: (_) {
                      _toggle();
                      return null;
                    },
                  ),
                },
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _toggle,
                  child: AnimatedContainer(
                    duration: AppFocus.duration,
                    // A real touch target: symmetric vertical padding
                    // brings the pill to ~40 dp tall (was ~26) with the
                    // label centred in it, and the tighter horizontal
                    // padding keeps the label near the synopsis edge.
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      // What was here - a 22 % accent fill, a 2 dp accent
                      // border AND an 18 dp accent halo with 1.5 dp of spread
                      // - put a blue lamp under the word "Read more" on every
                      // details page, on every platform. One neutral ring.
                      color: AppFocus.rowTint(context, focused: _toggleFocused),
                      borderRadius: BorderRadius.circular(6),
                      border:
                          AppFocus.border(context, focused: _toggleFocused) ??
                          Border.all(
                            color: Colors.transparent,
                            width: AppFocus.ringWidth,
                          ),
                    ),
                    child: Text(
                      _isExpanded ? 'Show less' : 'Read more',
                      style: TextStyle(
                        color: colorScheme.primary,
                        fontWeight: FontWeight.bold,
                        fontSize: (widget.style?.fontSize ?? 14) * 0.9,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}
