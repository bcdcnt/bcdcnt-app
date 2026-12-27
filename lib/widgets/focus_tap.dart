import 'package:flutter/material.dart';
import '../constants/theme.dart';

/// A [GestureDetector] the TV remote and the keyboard can reach: it takes
/// focus (arrow keys), OK / Enter / Space run [onTap], and while focused by
/// keys it draws a ring round [child] (góp ý: app cho Android TV). Touch
/// and mouse behave exactly as with the GestureDetector it replaces.
class FocusTap extends StatefulWidget {
  final Widget? child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final VoidCallback? onDoubleTap;
  final HitTestBehavior? behavior;
  final bool excludeFromSemantics;
  /// Corner of the focus ring; match the child's own rounding.
  final BorderRadius borderRadius;
  const FocusTap({
    super.key,
    this.child,
    this.onTap,
    this.onLongPress,
    this.onDoubleTap,
    this.behavior,
    this.excludeFromSemantics = false,
    this.borderRadius = const BorderRadius.all(Radius.circular(12)),
  });

  @override
  State<FocusTap> createState() => _FocusTapState();
}

class _FocusTapState extends State<FocusTap> {
  bool _ring = false;

  @override
  Widget build(BuildContext context) {
    final tap = widget.onTap;
    return FocusableActionDetector(
      enabled: tap != null,
      onShowFocusHighlight: (v) {
        if (v != _ring) setState(() => _ring = v);
      },
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) {
          tap?.call();
          return null;
        }),
      },
      child: GestureDetector(
        onTap: tap,
        onLongPress: widget.onLongPress,
        onDoubleTap: widget.onDoubleTap,
        behavior: widget.behavior,
        excludeFromSemantics: widget.excludeFromSemantics,
        // Same widget tree focused or not, so the child keeps its state.
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: _ring
              ? BoxDecoration(borderRadius: widget.borderRadius, border: Border.all(color: AppColors.accentLight, width: 3))
              : const BoxDecoration(),
          child: widget.child,
        ),
      ),
    );
  }
}
