import 'package:flutter/material.dart';
import '../constants/theme.dart';
import 'ui.dart' show PillButton;

/// Desktop list pages (canvas "Desktop · danh sách"): no phone title bar
/// (the shell's top bar has Back), a page title with its count and actions
/// on one row instead of the colour banner, content capped in width.
bool isDesk(BuildContext context) => MediaQuery.sizeOf(context).width >= 900;

/// Widest a desktop page's content gets; past it the page stays centred
/// with even margins (same frame as the home page, 3/12).
const kDeskMax = 1600.0;

/// Side margin of a desktop page for a content area [w] wide: roomier as
/// the window grows (same as the home page).
double deskSide(double w) => w < 900 ? 48 : w < 1300 ? 88 : 144; // canvas B (3/12)

/// Fallback padding outside a [DeskFrame]; inside one use [deskPadOf].
const deskPad = EdgeInsets.fromLTRB(40, 28, 40, 48);

/// Padding of a desktop page: [deskSide] either side of the [DeskFrame].
EdgeInsets deskPadOf(BuildContext context) {
  final s = deskSideOf(context);
  return EdgeInsets.fromLTRB(s, deskPad.top, s, deskPad.bottom);
}

/// Side margin for the page under this context ([deskSide] of the shell's
/// page area).
double deskSideOf(BuildContext context) => context.dependOnInheritedWidgetOfExactType<_DeskScope>()?.side ?? deskPad.left;

/// Put by the desktop shell around the page area so pages can read their
/// margin ([deskPadOf], [deskSideOf]) while building.
class DeskScope extends StatelessWidget {
  final Widget child;
  const DeskScope({super.key, required this.child});
  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, c) => _DeskScope(side: deskSide(c.maxWidth), child: child));
}

class _DeskScope extends InheritedWidget {
  final double side;
  const _DeskScope({required this.side, required super.child});
  @override
  bool updateShouldNotify(_DeskScope old) => old.side != side;
}

/// Frames a desktop page like the home page: fills the width, [deskSide]
/// margins (the page pads itself with [deskPadOf]), centred past
/// [maxWidth]. With an infinite [maxWidth] (phone) it adds nothing.
class DeskFrame extends StatelessWidget {
  final Widget child;
  final double maxWidth;
  const DeskFrame({super.key, required this.child, this.maxWidth = kDeskMax});
  @override
  Widget build(BuildContext context) {
    if (!maxWidth.isFinite) return child;
    final side = deskSideOf(context);
    return Align(alignment: Alignment.topCenter, child: ConstrainedBox(constraints: BoxConstraints(maxWidth: maxWidth + side * 2), child: child));
  }
}

/// Side inset of a desktop page [width] wide: the shell's margin, more once
/// the content would pass [kDeskMax] so it stays centred.
double deskInset(BuildContext context, double width) {
  final side = deskSideOf(context);
  final centred = (width - kDeskMax) / 2;
  return centred > side ? centred : side;
}

/// For pages whose content already pads itself by [inner] on each side
/// (hero cards, list rows): adds the rest of the page frame around it.
/// Nothing on a phone.
class DeskInset extends StatelessWidget {
  final Widget child;
  final double inner;
  const DeskInset({super.key, required this.child, this.inner = 0});
  @override
  Widget build(BuildContext context) => !isDesk(context) ? child : LayoutBuilder(builder: (context, c) {
        final h = (deskInset(context, c.maxWidth) - inner).clamp(0.0, double.infinity);
        return Padding(padding: EdgeInsets.symmetric(horizontal: h), child: child);
      });
}

/// Title · count on the left, actions on the right.
class DeskHead extends StatelessWidget {
  final String title;
  final String? subtitle;
  final String? eyebrow;
  final List<Widget> actions;
  const DeskHead({super.key, required this.title, this.subtitle, this.eyebrow, this.actions = const []});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 22),
        child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (eyebrow != null) Padding(padding: const EdgeInsets.only(bottom: 4), child: Text(eyebrow!.toUpperCase(), style: AppText.eyebrow)),
              Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: display(TextStyle(fontSize: 34, height: 1.15, fontWeight: FontWeight.w800, letterSpacing: -0.7, color: AppColors.text))),
              if (subtitle != null && subtitle!.isNotEmpty)
                Padding(padding: const EdgeInsets.only(top: 4), child: Text(subtitle!, style: body(TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: AppColors.textMuted)))),
            ]),
          ),
          for (var i = 0; i < actions.length; i++) ...[if (i > 0) const SizedBox(width: 10) else const SizedBox(width: 16), actions[i]],
        ]),
      );
}

/// "Phát tất cả" / "Ngẫu nhiên" as normal-size buttons for [DeskHead].
List<Widget> deskPlayButtons({VoidCallback? play, VoidCallback? shuffle, String playLabel = 'Phát tất cả'}) => [
      if (play != null) PillButton(label: playLabel, icon: Icons.play_arrow_rounded, height: 48, onTap: play),
      if (shuffle != null) PillButton(label: 'Ngẫu nhiên', icon: Icons.shuffle_rounded, height: 48, primary: false, onTap: shuffle),
    ];
