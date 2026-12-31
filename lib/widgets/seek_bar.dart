import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/player.dart';

/// Touch-first seek bar for the phone players.
///
/// A Material [Slider] only gets a drag once the finger has moved
/// horizontally past the touch slop. In the full player it sits inside a
/// vertical scroll view that closes on pull-down, so a thumb that wobbled
/// down a few pixels first lost the gesture to the scroll (the page bounced
/// or closed instead of seeking) — on a touch screen the bar seemed not to
/// drag at all. With [eager] the bar claims the pointer the moment it lands:
/// what starts on the bar is a seek.
///
/// The mini player uses it non-eager without tap-to-seek, so tapping the
/// bar still opens the full player and only a sideways drag seeks.
class SeekBar extends StatefulWidget {
  final PlayerProvider player;
  /// Claim the pointer on touch-down (full player).
  final bool eager;
  /// A tap jumps there; off where a tap means something else (mini player).
  /// With [eager] a tap always seeks: the drag starts on touch-down.
  final bool tapToSeek;
  /// Touch target height; the track is drawn centred in it, or at the
  /// bottom with [alignBottom].
  final double hitHeight;
  final double trackHeight;
  /// Track height while dragging (feedback under a thumb that hides it).
  final double activeTrackHeight;
  /// 0: no thumb.
  final double thumbRadius;
  final bool alignBottom;
  final Color activeColor;
  final Color inactiveColor;
  final Color thumbColor;
  /// Times under the bar; gets the dragged position while dragging.
  final Widget Function(Duration pos, Duration total)? timeBuilder;
  /// Told when a drag starts / ends.
  final ValueChanged<Duration?>? onScrub;
  /// While dragging, a small "1:23 / 4:56" pill above the finger (the mini
  /// player has no time labels).
  final bool timeBubble;

  const SeekBar({
    super.key,
    required this.player,
    this.eager = true,
    this.tapToSeek = true,
    this.hitHeight = 40,
    this.trackHeight = 5,
    this.activeTrackHeight = 7,
    this.thumbRadius = 7,
    this.alignBottom = false,
    this.activeColor = Colors.white,
    this.inactiveColor = const Color(0x33FFFFFF),
    this.thumbColor = Colors.white,
    this.timeBuilder,
    this.onScrub,
    this.timeBubble = false,
  });

  @override
  State<SeekBar> createState() => _SeekBarState();
}

class _SeekBarState extends State<SeekBar> {
  double? _dragMs;
  double _width = 1;

  double get _inset => widget.thumbRadius;

  double _msAt(double dx, double maxMs) {
    final usable = (_width - 2 * _inset).clamp(1.0, double.infinity);
    return (((dx - _inset) / usable).clamp(0.0, 1.0)) * maxMs;
  }

  void _start(double dx, double maxMs) {
    HapticFeedback.selectionClick();
    setState(() => _dragMs = _msAt(dx, maxMs));
    widget.onScrub?.call(Duration(milliseconds: _dragMs!.toInt()));
  }

  void _move(double dx, double maxMs) {
    setState(() => _dragMs = _msAt(dx, maxMs));
    widget.onScrub?.call(Duration(milliseconds: _dragMs!.toInt()));
  }

  void _end() {
    final ms = _dragMs;
    setState(() => _dragMs = null);
    widget.onScrub?.call(null);
    if (ms != null) widget.player.seek(Duration(milliseconds: ms.toInt()));
  }

  void _cancel() {
    setState(() => _dragMs = null);
    widget.onScrub?.call(null);
  }

  @override
  Widget build(BuildContext context) {
    final player = widget.player;
    return ValueListenableBuilder<Duration>(
      valueListenable: player.positionNotifier,
      builder: (context, pos, _) {
        final total = player.duration;
        final canSeek = total.inMilliseconds > 0;
        final maxMs = canSeek ? total.inMilliseconds.toDouble() : 1.0;
        final value = (_dragMs ?? pos.inMilliseconds.toDouble()).clamp(0.0, maxMs);
        final frac = canSeek ? value / maxMs : 0.0;
        final dragging = _dragMs != null;
        final track = dragging ? widget.activeTrackHeight : widget.trackHeight;

        void setupDrag(HorizontalDragGestureRecognizer r) => r
          ..dragStartBehavior = DragStartBehavior.down
          ..onStart = ((d) { _start(d.localPosition.dx, maxMs); })
          ..onUpdate = ((d) { _move(d.localPosition.dx, maxMs); })
          ..onEnd = ((_) { _end(); })
          ..onCancel = _cancel;
        // The map key must be the factory's exact type (RawGestureDetector
        // asserts it in debug), so each recognizer gets its own entry.
        final gestures = <Type, GestureRecognizerFactory>{
          if (canSeek && widget.eager)
            _EagerHorizontalDrag: GestureRecognizerFactoryWithHandlers<_EagerHorizontalDrag>(
                _EagerHorizontalDrag.new, setupDrag),
          if (canSeek && !widget.eager)
            HorizontalDragGestureRecognizer: GestureRecognizerFactoryWithHandlers<HorizontalDragGestureRecognizer>(
                HorizontalDragGestureRecognizer.new, setupDrag),
          // Eager: the drag already starts (and seeks on lift) at the touch
          // point, so a tap is a seek without a tap recognizer.
          if (canSeek && widget.tapToSeek && !widget.eager)
            TapGestureRecognizer: GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
              TapGestureRecognizer.new,
              (r) => r.onTapUp = (d) {
                HapticFeedback.selectionClick();
                player.seek(Duration(milliseconds: _msAt(d.localPosition.dx, maxMs).toInt()));
              },
            ),
        };

        final bar = Semantics(
          slider: true,
          label: 'Tua',
          value: '${(frac * 100).round()}%',
          increasedValue: '${((frac + 0.05).clamp(0.0, 1.0) * 100).round()}%',
          decreasedValue: '${((frac - 0.05).clamp(0.0, 1.0) * 100).round()}%',
          onIncrease: canSeek ? () => player.seek(Duration(milliseconds: (value + maxMs * 0.05).clamp(0.0, maxMs).toInt())) : null,
          onDecrease: canSeek ? () => player.seek(Duration(milliseconds: (value - maxMs * 0.05).clamp(0.0, maxMs).toInt())) : null,
          child: RawGestureDetector(
            behavior: HitTestBehavior.opaque,
            gestures: gestures,
            child: LayoutBuilder(builder: (context, box) {
              _width = box.maxWidth;
              final usable = (_width - 2 * _inset).clamp(0.0, double.infinity);
              final thumbR = widget.thumbRadius == 0 ? 0.0 : widget.thumbRadius + (dragging ? 2 : 0);
              return SizedBox(
                height: widget.hitHeight,
                child: Stack(clipBehavior: Clip.none, alignment: widget.alignBottom ? Alignment.bottomLeft : Alignment.centerLeft, children: [
                  Positioned(
                    left: _inset, right: _inset,
                    top: widget.alignBottom ? null : (widget.hitHeight - track) / 2,
                    bottom: widget.alignBottom ? 0 : null,
                    height: track,
                    child: DecoratedBox(decoration: BoxDecoration(color: widget.inactiveColor, borderRadius: BorderRadius.circular(track))),
                  ),
                  Positioned(
                    left: _inset,
                    top: widget.alignBottom ? null : (widget.hitHeight - track) / 2,
                    bottom: widget.alignBottom ? 0 : null,
                    height: track,
                    width: usable * frac,
                    child: DecoratedBox(decoration: BoxDecoration(color: widget.activeColor, borderRadius: BorderRadius.circular(track))),
                  ),
                  if (thumbR > 0)
                    Positioned(
                      left: _inset + usable * frac - thumbR,
                      top: widget.alignBottom ? null : widget.hitHeight / 2 - thumbR,
                      bottom: widget.alignBottom ? track / 2 - thumbR : null,
                      width: thumbR * 2,
                      height: thumbR * 2,
                      child: DecoratedBox(decoration: BoxDecoration(color: widget.thumbColor, shape: BoxShape.circle)),
                    ),
                  if (dragging && widget.timeBubble)
                    Positioned(
                      left: (_inset + usable * frac - 44).clamp(0.0, (_width - 88).clamp(0.0, double.infinity)),
                      bottom: widget.alignBottom ? track + 6 : widget.hitHeight / 2 + track / 2 + 6,
                      width: 88,
                      child: Container(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        decoration: BoxDecoration(color: const Color(0xE6000000), borderRadius: BorderRadius.circular(10)),
                        alignment: Alignment.center,
                        child: Text('${_fmt(Duration(milliseconds: value.toInt()))} / ${_fmt(total)}',
                            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Colors.white, fontFeatures: [FontFeature.tabularFigures()])),
                      ),
                    ),
                ]),
              );
            }),
          ),
        );
        if (widget.timeBuilder == null) return bar;
        return Column(mainAxisSize: MainAxisSize.min, children: [
          bar,
          widget.timeBuilder!(Duration(milliseconds: value.toInt()), total),
        ]);
      },
    );
  }
}

String _fmt(Duration d) {
  final m = d.inMinutes;
  final s = (d.inSeconds % 60).toString().padLeft(2, '0');
  return '$m:$s';
}

/// Wins the arena on touch-down, before the scroll view's vertical drag.
class _EagerHorizontalDrag extends HorizontalDragGestureRecognizer {
  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    resolve(GestureDisposition.accepted);
  }

  @override
  String get debugDescription => 'eager horizontal drag';
}
