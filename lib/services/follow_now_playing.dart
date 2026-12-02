import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';

import 'player.dart';
import 'theme_provider.dart';

/// Cài đặt → "Trang bài hát đi theo bài đang nghe" (off by default).
///
/// When the player moves on to another song while the page on screen is the
/// song that was playing, that page is swapped for the new song's page —
/// replaced in place, so ← (back) still leads to wherever the user came from
/// rather than stepping through every song heard ("Bài trước" on the player
/// is the way back through songs). Nothing happens when another page is on
/// screen (home, an artist…) or while the user is typing (a comment draft).
class FollowNowPlaying {
  FollowNowPlaying._();

  static Map<String, dynamic>? _last;

  static void bind(PlayerProvider player, ThemeProvider theme, GoRouter router) {
    _last = player.currentSong;
    player.addListener(() {
      final cur = player.currentSong;
      final prev = _last;
      if (cur == null || sameSong(cur, prev)) {
        if (cur != null) _last = cur;
        return;
      }
      _last = cur;
      if (prev == null || !theme.followNowPlaying) return;
      final config = router.routerDelegate.currentConfiguration;
      if (config.isEmpty) return;
      final (uri, extra) = _topPage(config);
      final segs = uri.pathSegments;
      if (segs.length != 2 || segs[0] != 'song' || segs[1] != '${prev['id']}') return;
      // Same id in another table (folk 12 vs song 12) is another song.
      if (extra is Map && songKind(extra, songKind(prev)) != songKind(prev)) return;
      if (_typing()) return;
      router.pushReplacement('/song/${cur['id']}', extra: Map<String, dynamic>.from(cur));
    });
  }

  /// The page on screen. Pages opened with push() sit inside the
  /// ShellRouteMatch as ImperativeRouteMatch; `config.uri` is only the go()'d
  /// base (the tab root), so read the last pushed page when there is one.
  static (Uri, Object?) _topPage(RouteMatchList config) {
    (Uri, Object?) top = (config.uri, config.extra);
    void visit(List<RouteMatchBase> ms) {
      for (final m in ms) {
        if (m is ShellRouteMatch) {
          visit(m.matches);
        } else if (m is ImperativeRouteMatch) {
          top = (m.matches.uri, m.matches.extra);
        }
      }
    }
    visit(config.matches);
    return top;
  }

  /// A text field has focus (a comment being written): don't pull the page
  /// out from under it.
  static bool _typing() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    return ctx != null && ctx.findAncestorStateOfType<EditableTextState>() != null;
  }
}
