import 'dart:math' show Random;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import '../constants/theme.dart';
import '../services/api.dart';
import '../services/auth.dart';
import '../services/friendly_error.dart' show askLogin, friendlyError;
import '../services/player.dart';
import 'anniversary_rail.dart';
import 'song_row.dart' show SongCover, playOrOpen, songByline;
import 'ui.dart';

// Five more blocks for Trang chủ, phone and desktop alike (canvas
// Main_ThemKhoi / Desktop_TrangChu_ThemKhoi, chốt 25/11): Mọi người đang
// nghe · Tuyển tập · Ngày này năm xưa · Nghe theo nhạc sĩ · Nghe theo chủ
// đề. Each loads on its own and hides itself when it has nothing to show,
// so a slow or failing query never leaves an empty title on the page.

const _songFields = 'id slug title play_type empty_file thumbnail { url } file { audio_url video_url duration } artists(first: 2) { data { id slug title } } sheet { composers(first: 2) { data { id slug title } } }';

List<Map<String, dynamic>> _maps(dynamic list) => ((list ?? []) as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
bool _playable(Map s) => s['empty_file'] != 1 && (s['file']?['audio_url'] != null || s['file']?['video_url'] != null);
List<Map<String, dynamic>> _songs(dynamic list) => _maps(list).map((s) => {...s, 'file_type': s['file_type'] ?? 'song'}).where(_playable).toList();

/// Title (+ grey line under it) and an optional "Tất cả ›" at the end.
class _Head extends StatelessWidget {
  final bool mobile;
  final String title;
  final String? sub, action;
  final VoidCallback? onAction;
  final Widget? trailing;
  const _Head({required this.mobile, required this.title, this.sub, this.action, this.onAction, this.trailing});

  @override
  Widget build(BuildContext context) => Padding(
        padding: mobile ? const EdgeInsets.fromLTRB(20, 32, 20, 14) : const EdgeInsets.only(top: 48, bottom: 18),
        child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: display(TextStyle(fontSize: 24, fontWeight: FontWeight.w800, letterSpacing: -0.4, color: AppColors.text))),
              if (sub != null) ...[
                const SizedBox(height: 3),
                Text(sub!, style: body(TextStyle(fontSize: mobile ? 13 : 14, fontWeight: FontWeight.w600, color: AppColors.textMuted))),
              ],
            ]),
          ),
          if (action != null)
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: onAction,
              child: Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: Text('$action ›', style: body(TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: AppColors.accentFg)))),
            ),
          if (trailing != null) ...[const SizedBox(width: 12), trailing!],
        ]),
      );
}

/// Desktop: [n] equal columns across the width.
Widget _grid(int n, double gap, List<Widget> children, {double runGap = 18}) => LayoutBuilder(builder: (context, c) {
      final w = (c.maxWidth - gap * (n - 1)) / n;
      return Wrap(spacing: gap, runSpacing: runGap, children: [for (final x in children) SizedBox(width: w, child: x)]);
    });

/// Height of [n] lines of text at [fs] / line height [h], with the
/// member's text size: room kept so a short name and a long one take the
/// same space and the block doesn't jump (rà soát 3/12).
double _lines(BuildContext context, double fs, double h, int n) => MediaQuery.textScalerOf(context).scale(fs) * h * n + 1;

/// A block still loading: its real title and a pulsing box about its size,
/// so the page doesn't jump when it arrives (rà soát 3/12). A block that
/// comes back empty then folds away as before.
class _Pending extends StatelessWidget {
  final bool mobile;
  final String title;
  final String? sub;
  final double Function(double width) height;
  const _Pending({required this.mobile, required this.title, this.sub, required this.height});

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _Head(mobile: mobile, title: title, sub: sub),
        Padding(
          padding: mobile ? const EdgeInsets.symmetric(horizontal: 20) : EdgeInsets.zero,
          child: LayoutBuilder(builder: (context, c) => Skeleton(height: height(c.maxWidth), radius: 18)),
        ),
      ]);
}

/// Pull-to-refresh on the phone home: the pair / versions blocks draw again
/// in place (old content dimmed) instead of being rebuilt from nothing.
final homeRedraw = ValueNotifier<int>(0);

/// Round white ▶ (or a spinner while the list loads).
class _PlayDot extends StatelessWidget {
  final double size;
  final bool busy;
  final VoidCallback onTap;
  const _PlayDot({required this.size, required this.busy, required this.onTap});

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: 'Phát',
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            width: size,
            height: size,
            decoration: BoxDecoration(color: Colors.white, shape: BoxShape.circle, boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: .25), blurRadius: 10, offset: const Offset(0, 2))]),
            alignment: Alignment.center,
            child: busy
                ? SizedBox(width: size * .42, height: size * .42, child: const CircularProgressIndicator(strokeWidth: 2.4, color: Color(0xFF711313)))
                : Icon(Icons.play_arrow_rounded, size: size * .6, color: const Color(0xFF711313)),
          ),
        ),
      );
}

mixin _Starter<T extends StatefulWidget> on State<T> {
  String? starting;

  /// Load a list, then play it; [key] shows the spinner meanwhile.
  Future<void> start(String key, String label, Future<List<Map<String, dynamic>>> Function() load) async {
    if (starting != null) return;
    setState(() => starting = key);
    try {
      final list = await load();
      if (mounted && list.isNotEmpty) playOrOpen(context, list.first, list, label);
    } catch (_) {
    } finally {
      if (mounted) setState(() => starting = null);
    }
  }
}

// ---------------------------------------------------------------- 1

/// Mọi người đang nghe: songs being played right now, with how many people.
class HomeLiveBlock extends StatefulWidget {
  final bool mobile;
  const HomeLiveBlock({super.key, required this.mobile});
  @override
  State<HomeLiveBlock> createState() => _HomeLiveBlockState();
}

class _HomeLiveBlockState extends State<HomeLiveBlock> {
  bool _done = false;
  List<(Map<String, dynamic>, int)> _items = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await ApiClient.query('query HomeNowListening { nowListening(limit: 12) { listeners song { $_songFields } } }');
      final out = <(Map<String, dynamic>, int)>[];
      for (final x in _maps(d['nowListening'])) {
        final s = x['song'];
        if (s is! Map) continue;
        final song = <String, dynamic>{...Map<String, dynamic>.from(s), 'file_type': 'song'};
        if (_playable(song)) out.add((song, (x['listeners'] as num?)?.toInt() ?? 1));
      }
      if (mounted) setState(() => _items = out);
    } catch (_) {
    } finally {
      if (mounted && !_done) setState(() => _done = true);
    }
  }

  Widget _cover(Map<String, dynamic> s, int n, double size) => Stack(children: [
        SongCover(song: s, size: size, radius: 16),
        Positioned(
          left: 8,
          top: 8,
          child: Container(
            height: 24,
            padding: const EdgeInsets.symmetric(horizontal: 9),
            decoration: BoxDecoration(color: const Color(0xC7161112), borderRadius: BorderRadius.circular(12)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Container(width: 6, height: 6, decoration: const BoxDecoration(color: Color(0xFFFF6B5E), shape: BoxShape.circle)),
              const SizedBox(width: 5),
              Text('$n người', style: body(const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: Colors.white))),
            ]),
          ),
        ),
      ]);

  @override
  Widget build(BuildContext context) {
    if (!_done) return _Pending(mobile: widget.mobile, title: 'Mọi người đang nghe', sub: 'Cập nhật liên tục, chạm là nghe cùng', height: (w) => widget.mobile ? 226 : (w - 18 * 5) / 6 + 52);
    if (_items.length < 3) return const SizedBox.shrink();
    final queue = [for (final x in _items) x.$1];
    const label = 'Mọi người đang nghe';
    final head = _Head(mobile: widget.mobile, title: label, sub: 'Cập nhật liên tục, chạm là nghe cùng');
    if (widget.mobile) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        head,
        Rail(
          height: 226,
          count: _items.length,
          builder: (_, i) => RailCard(
            cover: _cover(_items[i].$1, _items[i].$2, 148),
            title: '${_items[i].$1['title'] ?? ''}',
            subtitle: songByline(_items[i].$1),
            onTap: () => playOrOpen(context, _items[i].$1, queue, label),
          ),
        ),
      ]);
    }
    final shown = _items.take(6).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      head,
      _grid(6, 18, [
        for (final (s, n) in shown)
          LayoutBuilder(builder: (context, c) => RailCard(
                width: c.maxWidth,
                cover: _cover(s, n, c.maxWidth),
                title: '${s['title'] ?? ''}',
                subtitle: songByline(s),
                onTap: () => playOrOpen(context, s, queue, label),
              )),
      ]),
    ]);
  }
}

// ---------------------------------------------------------------- 2

/// Tuyển tập: the site's own themed playlists, a different few each day.
/// Cover = the first four songs' pictures, as playlists show elsewhere.
class HomeCollectionsBlock extends StatefulWidget {
  final bool mobile;
  const HomeCollectionsBlock({super.key, required this.mobile});
  @override
  State<HomeCollectionsBlock> createState() => _HomeCollectionsBlockState();
}

class _HomeCollectionsBlockState extends State<HomeCollectionsBlock> with _Starter {
  bool _done = false;
  List<Map<String, dynamic>> _lists = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await ApiClient.query(r'''query HomeCollections($w: WhereConditions) { playlists(first: 40, orderBy: [{column: "views", order: DESC}], where: $w) { data { id title thumbnail { url } items(first: 1) { paginatorInfo { total } } songs(first: 4) { data { id title thumbnail { url } } } } } }''', {
        'w': {'AND': [
          {'column': 'is_system', 'value': '1'},
          {'column': 'is_public', 'value': '1'},
        ]},
      });
      int total(Map p) => ((p['items']?['paginatorInfo']?['total'] as num?) ?? 0).toInt();
      final all = _maps(d['playlists']?['data']).where((p) => total(p) >= 5).toList();
      if (all.isEmpty) return;
      // A different window of the best-loved each day, so the row moves.
      final now = DateTime.now();
      final day = DateTime(now.year, now.month, now.day).difference(DateTime(2026)).inDays;
      final start = (day * 3) % all.length;
      final pick = [for (var i = 0; i < all.length && i < 8; i++) all[(start + i) % all.length]];
      if (mounted) setState(() => _lists = pick);
    } catch (_) {
    } finally {
      if (mounted && !_done) setState(() => _done = true);
    }
  }

  Future<List<Map<String, dynamic>>> _songsOf(Map p) async {
    final d = await ApiClient.query('query(\$id: ID!) { playlist(id: \$id) { songs(first: 100) { data { $_songFields } } } }', {'id': '${p['id']}'});
    return _songs(d['playlist']?['songs']?['data']);
  }

  Widget _mosaic(Map p, double size) {
    final pics = [for (final s in _maps(p['songs']?['data'])) s['thumbnail']?['url']?.toString()].whereType<String>().where((u) => u.isNotEmpty).toList();
    final own = p['thumbnail']?['url']?.toString();
    if (pics.length < 4) {
      // Too few pictures for a grid: the playlist's own picture, or the first song's.
      final one = (own != null && own.isNotEmpty) ? own : (pics.isNotEmpty ? pics.first : null);
      return NetImage(url: one, width: size, height: size, fallback: Container(width: size, height: size, color: AppColors.accentSoft, child: Icon(Icons.queue_music_rounded, size: size * .4, color: AppColors.accentLight)));
    }
    final half = (size - 2) / 2;
    Widget tile(int i) => NetImage(url: pics[i], width: half, height: half);
    return Container(
      width: size,
      height: size,
      color: AppColors.bg,
      child: Column(children: [
        Row(children: [tile(0), const SizedBox(width: 2), tile(1)]),
        const SizedBox(height: 2),
        Row(children: [tile(2), const SizedBox(width: 2), tile(3)]),
      ]),
    );
  }

  Widget _card(Map<String, dynamic> p, double size) {
    final n = ((p['items']?['paginatorInfo']?['total'] as num?) ?? 0).toInt();
    final title = '${p['title'] ?? ''}';
    return RailCard(
      width: size,
      cover: Stack(children: [
        _mosaic(p, size),
        Positioned(right: 10, bottom: 10, child: _PlayDot(size: widget.mobile ? 40 : 48, busy: starting == 'pl${p['id']}', onTap: () => start('pl${p['id']}', title, () => _songsOf(p)))),
      ]),
      title: title,
      subtitle: '$n bài',
      onTap: () => context.push('/playlist/${p['id']}'),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_done) return _Pending(mobile: widget.mobile, title: 'Tuyển tập', sub: 'Nghe liền mạch theo từng chủ đề', height: (w) => widget.mobile ? 246 : (w - 20 * 4) / 5 + 56);
    if (_lists.isEmpty) return const SizedBox.shrink();
    final head = _Head(mobile: widget.mobile, title: 'Tuyển tập', sub: 'Nghe liền mạch theo từng chủ đề', action: 'Xem tất cả', onAction: () => context.push('/playlist'));
    if (widget.mobile) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        head,
        Rail(height: 246, count: _lists.length, builder: (_, i) => _card(_lists[i], 168)),
      ]);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      head,
      _grid(5, 20, [for (final p in _lists.take(5)) LayoutBuilder(builder: (context, c) => _card(p, c.maxWidth))]),
    ]);
  }
}

// ---------------------------------------------------------------- 3

/// Ngày này năm xưa: birthdays and death days of composers and singers in
/// the coming week, "Kỷ niệm N năm ngày sinh/mất"; today's in red.
class HomeAnnivBlock extends StatefulWidget {
  final bool mobile;
  const HomeAnnivBlock({super.key, required this.mobile});
  @override
  State<HomeAnnivBlock> createState() => _HomeAnnivBlockState();
}

class _HomeAnnivBlockState extends State<HomeAnnivBlock> with _Starter {
  List<Anniv> _items = [];
  bool _done = false;

  @override
  void initState() {
    super.initState();
    loadAnniversaries(window: 7).whenComplete(() {
      if (mounted && !_done) setState(() => _done = true);
    }).then((a) {
      if (!mounted) return;
      // By date, as promised by the title; the loader puts round years first.
      final list = [...a]..sort((x, y) => x.inDays.compareTo(y.inDays));
      setState(() => _items = list.take(widget.mobile ? 3 : 4).toList());
    });
  }

  String _date(Anniv a) {
    final p = a.person;
    final y = '${p[a.birth ? 'yob' : 'yod'] ?? ''}'.trim();
    return '${a.birth ? 'Sinh' : 'Mất'} ${a.date.day}/${a.date.month}${y.isNotEmpty && y != '0' ? '/$y' : ''}';
  }

  String _years(Anniv a) => a.years > 0 ? 'Kỷ niệm ${a.years} năm ngày ${a.birth ? 'sinh' : 'mất'}' : (a.birth ? 'Ngày sinh' : 'Ngày mất');

  Widget _row(Anniv a) {
    final key = 'an${a.route}${a.person['id']}${a.birth}';
    final today = a.inDays == 0;
    return Material(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => context.push('${a.route}${a.person['slug']}'),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(children: [
            NetImage(url: a.person['avatar']?['url']?.toString(), width: widget.mobile ? 56 : 60, height: widget.mobile ? 56 : 60, circle: true, tint: true),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${a.person['title'] ?? ''}', maxLines: 1, overflow: TextOverflow.ellipsis, style: body(TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: AppColors.text))),
                const SizedBox(height: 2),
                Text.rich(
                  TextSpan(style: body(TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.textMuted)), children: [
                    TextSpan(text: '${_date(a)} · '),
                    TextSpan(text: _years(a), style: TextStyle(fontWeight: FontWeight.w800, color: today ? AppColors.accentFg : AppColors.textMuted)),
                  ]),
                ),
              ]),
            ),
            const SizedBox(width: 8),
            Material(
              color: AppColors.accent,
              borderRadius: BorderRadius.circular(19),
              child: InkWell(
                borderRadius: BorderRadius.circular(19),
                onTap: () => start(key, '${a.person['title'] ?? ''}', () => annivSongs(a)),
                child: Container(
                  height: 38,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  alignment: Alignment.center,
                  child: starting == key
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : Row(mainAxisSize: MainAxisSize.min, children: [
                          const Icon(Icons.play_arrow_rounded, size: 18, color: Colors.white),
                          const SizedBox(width: 2),
                          Text('Nghe', style: body(const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: Colors.white))),
                        ]),
                ),
              ),
            ),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_done) return _Pending(mobile: widget.mobile, title: 'Ngày này năm xưa', sub: 'Sinh nhật, ngày mất của nhạc sĩ, nghệ sĩ', height: (_) => widget.mobile ? 3 * 76 + 20 : 4 * 76 + 30);
    if (_items.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _Head(mobile: widget.mobile, title: 'Ngày này năm xưa', sub: 'Sinh nhật, ngày mất của nhạc sĩ, nghệ sĩ'),
      Padding(
        padding: widget.mobile ? const EdgeInsets.symmetric(horizontal: 20) : EdgeInsets.zero,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (final (i, a) in _items.indexed) ...[if (i > 0) const SizedBox(height: 10), _row(a)],
        ]),
      ),
    ]);
  }
}

// ---------------------------------------------------------------- 4

/// Nghe theo nhạc sĩ: composers people listened to most in 30 days.
class HomeComposersBlock extends StatefulWidget {
  final bool mobile;
  const HomeComposersBlock({super.key, required this.mobile});
  @override
  State<HomeComposersBlock> createState() => _HomeComposersBlockState();
}

class _HomeComposersBlockState extends State<HomeComposersBlock> {
  List<Map<String, dynamic>> _people = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await ApiClient.query('query HomeTopComposers { topComposers(days: 30, limit: 12) { id slug title avatar { url } songs(first: 1) { paginatorInfo { total } } } }');
      final list = _maps(d['topComposers']).where((p) => (p['avatar']?['url']?.toString() ?? '').isNotEmpty).toList();
      if (mounted) setState(() => _people = list);
    } catch (_) {}
  }

  Widget _person(Map p, double size) {
    final n = ((p['songs']?['paginatorInfo']?['total'] as num?) ?? 0).toInt();
    return Column(mainAxisSize: MainAxisSize.min, children: [
      PersonBubble(name: '${p['title'] ?? ''}', image: p['avatar']?['url']?.toString(), size: size, onTap: () => context.push('/nhac-si/${p['slug']}')),
      if (n > 0) Text('$n bài', style: body(TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.textMuted))),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    if (_people.length < 3) return const SizedBox.shrink();
    final head = _Head(mobile: widget.mobile, title: 'Nghe theo nhạc sĩ', sub: 'Được nghe nhiều trong 30 ngày qua', action: 'Tất cả', onAction: () => context.push('/nhac-si'));
    if (widget.mobile) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        head,
        Rail(height: 176, textHeight: 76, gap: 14, count: _people.length, builder: (_, i) => _person(_people[i], 92)),
      ]);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      head,
      _grid(3, 14, [for (final p in _people.take(6)) Center(child: _person(p, 96))]),
    ]);
  }
}

// ---------------------------------------------------------------- 5

/// Nghe theo chủ đề: the most listened tags as coloured tiles; ▶ plays the
/// tag's songs, the tile opens its page.
class HomeTopicsBlock extends StatefulWidget {
  final bool mobile;
  const HomeTopicsBlock({super.key, required this.mobile});
  @override
  State<HomeTopicsBlock> createState() => _HomeTopicsBlockState();
}

/// Each tile: a diagonal from a bright tone to a deep one, with two faint
/// circles in the corner (canvas Desktop_ChuDe_Mau A, chốt 3/12).
const _topicColors = [
  [Color(0xFFC27A2C), Color(0xFF4A2A12)],
  [Color(0xFF5E9A3A), Color(0xFF1E3A1C)],
  [Color(0xFFD2452F), Color(0xFF5E1414)],
  [Color(0xFF3F7BC4), Color(0xFF1C2B4A)],
  [Color(0xFFC2588C), Color(0xFF4A2240)],
  [Color(0xFF2E9AA0), Color(0xFF123E47)],
];

class _HomeTopicsBlockState extends State<HomeTopicsBlock> with _Starter {
  List<Map<String, dynamic>> _tags = [];
  bool _done = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await ApiClient.query('query HomeTopics { tags(first: 30, orderBy: [{column: "listens", order: DESC}]) { data { id name slug } } }');
      // Periods ("Kháng chiến chống Pháp (1945 - 1954)") already have Theo
      // năm tháng; long names don't fit a tile.
      final list = _maps(d['tags']?['data']).where((t) {
        final n = '${t['name'] ?? ''}';
        return n.isNotEmpty && n.length <= 22 && !RegExp(r'\d').hasMatch(n);
      }).take(6).toList();
      if (mounted) setState(() => _tags = list);
    } catch (_) {
    } finally {
      if (mounted && !_done) setState(() => _done = true);
    }
  }

  Future<List<Map<String, dynamic>>> _songsOf(Map t) async {
    final d = await ApiClient.query('query(\$tag: String!) { songsByTag(first: 50, page: 1, tag: \$tag, orderBy: [{column: "views", order: DESC}]) { data { $_songFields } } }', {'tag': '${t['name']}'});
    return _songs(d['songsByTag']?['data']);
  }

  Widget _tile(int i, Map t) {
    final name = '${t['name'] ?? ''}';
    final key = 'tag${t['id']}';
    final radius = BorderRadius.circular(widget.mobile ? 16 : 18);
    final c = _topicColors[i % _topicColors.length];
    Widget ring(double size, double alpha) => IgnorePointer(child: Container(width: size, height: size, decoration: BoxDecoration(shape: BoxShape.circle, color: Colors.white.withValues(alpha: alpha))));
    return Material(
      borderRadius: radius,
      clipBehavior: Clip.antiAlias,
      child: Ink(
        decoration: BoxDecoration(gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: c)),
        child: InkWell(
        onTap: () => context.push('/tag/${t['slug']}'),
        child: Stack(children: [
          Positioned(right: -30, top: -40, child: ring(130, .10)),
          Positioned(right: 30, bottom: -60, child: ring(110, .06)),
          Container(
          height: widget.mobile ? 64 : 84,
          padding: const EdgeInsets.only(left: 14, right: 10),
          child: Row(children: [
            Expanded(child: Text(name, maxLines: 2, overflow: TextOverflow.ellipsis, style: body(TextStyle(fontSize: widget.mobile ? 16 : 17, height: 1.2, fontWeight: FontWeight.w800, color: Colors.white, shadows: const [Shadow(color: Color(0x59000000), blurRadius: 6, offset: Offset(0, 1))])))),
            Semantics(
              button: true,
              label: 'Phát $name',
              child: GestureDetector(
                onTap: () => start(key, name, () => _songsOf(t)),
                child: Container(
                  width: widget.mobile ? 34 : 38,
                  height: widget.mobile ? 34 : 38,
                  decoration: BoxDecoration(color: Colors.white.withValues(alpha: .18), shape: BoxShape.circle),
                  alignment: Alignment.center,
                  child: starting == key
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : const Icon(Icons.play_arrow_rounded, size: 20, color: Colors.white),
                ),
              ),
            ),
          ]),
          ),
        ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_done) return _Pending(mobile: widget.mobile, title: 'Nghe theo chủ đề', height: (_) => widget.mobile ? 3 * 64 + 20 : 84);
    if (_tags.length < 2) return const SizedBox.shrink();
    final head = _Head(mobile: widget.mobile, title: 'Nghe theo chủ đề', action: 'Tất cả', onAction: () => context.push('/tag'));
    final tiles = [for (final (i, t) in _tags.indexed) _tile(i, t)];
    if (widget.mobile) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        head,
        Padding(padding: const EdgeInsets.symmetric(horizontal: 20), child: _grid(2, 10, tiles, runGap: 10)),
      ]);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [head, _grid(6, 14, tiles)]);
  }
}

// ------------------------------------------------- Thay Nghe theo nhạc sĩ
// Canvas "Trang chủ — Thay khối Nghe theo nhạc sĩ" (chốt 2/12): Cặp bài
// trùng · Một bài, nhiều giọng · Tri âm. The API picks the pairs (new each
// ISO week) and the song (new each day) over the whole catalogue.

const _person = 'id slug title avatar { url }';

/// Cặp song ca, Một bài nhiều giọng and Tri âm draw anew on each visit: a
/// random seed from a small range, so the CDN still serves repeats.
int _seed() => Random().nextInt(40);

/// The ↻ on a block (canvas Desktop_NutDoiKhoi, chốt 3/12): draws again with
/// another seed; the old content stays, dimmed, until the new one arrives.
mixin _Redraw<T extends StatefulWidget> on State<T> {
  bool redrawing = false;
  int _lastSeed = -1;

  /// A seed other than the one on screen.
  int nextSeed() {
    var s = _seed();
    while (s == _lastSeed) {
      s = _seed();
    }
    return _lastSeed = s;
  }

  Future<void> redraw(Future<void> Function() load) async {
    if (redrawing) return;
    setState(() => redrawing = true);
    try {
      await load();
    } finally {
      if (mounted) setState(() => redrawing = false);
    }
  }

  Widget dimmed(Widget child) => AnimatedOpacity(opacity: redrawing ? .45 : 1, duration: const Duration(milliseconds: 200), child: IgnorePointer(ignoring: redrawing, child: child));
}

/// Round ↻ in a block's head; spins while the new draw loads.
class _RefreshButton extends StatefulWidget {
  final bool mobile, busy;
  final String tip;
  final VoidCallback onTap;
  const _RefreshButton({required this.mobile, required this.busy, required this.tip, required this.onTap});
  @override
  State<_RefreshButton> createState() => _RefreshButtonState();
}

class _RefreshButtonState extends State<_RefreshButton> with SingleTickerProviderStateMixin {
  late final _spin = AnimationController(vsync: this, duration: const Duration(milliseconds: 800));

  @override
  void initState() {
    super.initState();
    if (widget.busy) _spin.repeat();
  }

  @override
  void didUpdateWidget(_RefreshButton old) {
    super.didUpdateWidget(old);
    if (widget.busy && !_spin.isAnimating) _spin.repeat();
    if (!widget.busy && _spin.isAnimating) {
      _spin.stop();
      _spin.value = 0;
    }
  }

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = widget.mobile ? 34.0 : 40.0;
    return Tooltip(
      message: widget.tip,
      child: Material(
        color: AppColors.surfaceLight,
        shape: CircleBorder(side: widget.busy ? BorderSide(color: AppColors.accentFg, width: 2) : BorderSide.none),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: widget.busy ? null : widget.onTap,
          child: SizedBox(
            width: size,
            height: size,
            child: RotationTransition(
              turns: _spin,
              child: Icon(Icons.refresh_rounded, size: size * .55, color: widget.busy ? AppColors.accentFg : AppColors.text),
            ),
          ),
        ),
      ),
    );
  }
}

String _vn(int n) => n.toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => '.');

String _composerOf(Map s) {
  final c = _maps(s['sheet']?['composers']?['data']);
  return c.isEmpty ? '' : '${c.first['title'] ?? ''}';
}

/// Two round portraits, the second overlapping the first.
class _PairFaces extends StatelessWidget {
  final Map a, b;
  final double size;

  /// Where tapping each face goes (e.g. '/nghe-si/'); null = not tappable.
  final String? aPath, bPath;
  const _PairFaces({required this.a, required this.b, required this.size, this.aPath, this.bPath});

  /// "Phạm Tuyên" → "PT": first and last word.
  static String _initials(String name) {
    final w = name.trim().split(RegExp(r'\s+')).where((x) => x.isNotEmpty).toList();
    if (w.isEmpty) return '?';
    final f = w.first.characters.first, l = w.length > 1 ? w.last.characters.first : '';
    return (f + l).toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    Widget face(Map p, String? path) {
      final name = '${p['title'] ?? ''}';
      final slug = '${p['slug'] ?? ''}';
      Widget w = Container(
        width: size + 6,
        height: size + 6,
        decoration: BoxDecoration(color: AppColors.bg, shape: BoxShape.circle),
        padding: const EdgeInsets.all(3),
        child: NetImage(
          url: p['avatar']?['url']?.toString(),
          width: size,
          height: size,
          circle: true,
          tint: true,
          // No photo: their initials, as on the canvas.
          fallback: Container(
            width: size,
            height: size,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: AppColors.onSoft, shape: BoxShape.circle),
            child: Text(_initials(name), style: body(TextStyle(fontSize: size * .32, fontWeight: FontWeight.w800, color: AppColors.accentFg))),
          ),
        ),
      );
      if (path != null && slug.isNotEmpty) {
        w = Semantics(
          button: true,
          label: name,
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(onTap: () => context.push('$path$slug'), child: w),
          ),
        );
      }
      return w;
    }

    return SizedBox(
      width: size * 1.75 + 6,
      height: size + 6,
      child: Stack(
        children: [
          Positioned(left: 0, child: face(a, aPath)),
          Positioned(left: size * .75, child: face(b, bPath)),
        ],
      ),
    );
  }
}

/// Tri âm faces (canvas phương án C2, chốt 2/12): the composer as an old
/// print in a cream paper mount, tilted a little like a photo stuck in an
/// album; the singer as a small round photo over its lower right corner.
/// Each opens that person's page. [scale] 1 = desktop card.
class _TriAmFaces extends StatelessWidget {
  final Map composer, artist;
  final double scale;
  const _TriAmFaces({required this.composer, required this.artist, this.scale = 1});

  Widget _tap(BuildContext context, Map p, String path, Widget child) {
    final slug = '${p['slug'] ?? ''}';
    if (slug.isEmpty) return child;
    return Semantics(
      button: true,
      label: '${p['title'] ?? ''}',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(onTap: () => context.push('$path$slug'), child: child),
      ),
    );
  }

  Widget _fallback(Map p, double w, double h, BoxShape shape, [BorderRadius? r]) => Container(
    width: w,
    height: h,
    alignment: Alignment.center,
    decoration: BoxDecoration(color: AppColors.onSoft, shape: shape, borderRadius: r),
    child: Text(_PairFaces._initials('${p['title'] ?? ''}'), style: body(TextStyle(fontSize: (w < h ? w : h) * .32, fontWeight: FontWeight.w800, color: AppColors.accentFg))),
  );

  @override
  Widget build(BuildContext context) {
    final k = scale;
    final pw = 96 * k, ph = 112 * k, cs = 62 * k, ring = (4 * k).clamp(2.0, 4.0);
    final r = BorderRadius.circular(3 * k);
    final print = Transform.rotate(
      angle: -0.052, // about -3°
      child: Container(
        padding: EdgeInsets.fromLTRB(6 * k, 6 * k, 6 * k, 14 * k),
        decoration: BoxDecoration(
          color: const Color(0xFFEFE6D2),
          borderRadius: BorderRadius.circular(6 * k),
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: .35), blurRadius: 16 * k, offset: Offset(0, 6 * k))],
        ),
        child: ClipRRect(
          borderRadius: r,
          child: NetImage(url: composer['avatar']?['url']?.toString(), width: pw, height: ph, tint: true, fallback: _fallback(composer, pw, ph, BoxShape.rectangle, r)),
        ),
      ),
    );
    final round = Container(
      padding: EdgeInsets.all(ring),
      decoration: BoxDecoration(color: AppColors.surface, shape: BoxShape.circle),
      child: NetImage(url: artist['avatar']?['url']?.toString(), width: cs, height: cs, circle: true, tint: true, fallback: _fallback(artist, cs, cs, BoxShape.circle)),
    );
    return SizedBox(
      width: 156 * k,
      height: 146 * k,
      child: Stack(children: [
        Positioned(left: 8 * k, top: 0, child: _tap(context, composer, '/nhac-si/', print)),
        Positioned(right: 0, bottom: 0, child: _tap(context, artist, '/nghe-si/', round)),
      ]),
    );
  }
}

/// Filled ▶ in the set's colour (spinner while busy).
class _FillPlay extends StatelessWidget {
  final double size;
  final bool playing;
  final VoidCallback onTap;
  const _FillPlay({required this.size, required this.onTap, this.playing = false});
  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: playing ? 'Tạm dừng' : 'Phát',
    child: InkResponse(
      onTap: onTap,
      radius: size * .7,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(color: AppColors.wine, shape: BoxShape.circle),
        child: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded, size: size * .55, color: Colors.white),
      ),
    ),
  );
}

class _Badge extends StatelessWidget {
  final String text;
  const _Badge(this.text);
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
    decoration: BoxDecoration(color: AppColors.onSoft, borderRadius: BorderRadius.circular(10)),
    child: Text(
      text,
      style: body(TextStyle(fontSize: 12, letterSpacing: .6, fontWeight: FontWeight.w800, color: AppColors.accentFg)),
    ),
  );
}

class _WideButton extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  final bool expand;
  const _WideButton({required this.label, required this.onTap, this.expand = false});
  @override
  Widget build(BuildContext context) => Material(
    color: AppColors.wine,
    borderRadius: BorderRadius.circular(23),
    child: InkWell(
      borderRadius: BorderRadius.circular(23),
      onTap: onTap,
      child: Container(
        height: 46,
        width: expand ? double.infinity : null,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: Row(
          mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.play_arrow_rounded, color: Colors.white, size: 22),
            const SizedBox(width: 6),
            Text(
              label,
              style: body(const TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: Colors.white)),
            ),
          ],
        ),
      ),
    ),
  );
}

/// A numbered song line: cover, title, grey line; tap plays from it.
class _NumRow extends StatelessWidget {
  final int n;
  final Map<String, dynamic> song;
  final String sub;
  final double cover;
  final VoidCallback onTap;
  const _NumRow({required this.n, required this.song, required this.sub, required this.onTap, this.cover = 48});
  @override
  Widget build(BuildContext context) => InkWell(
    borderRadius: BorderRadius.circular(10),
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: [
          SizedBox(
            width: 22,
            child: Text(
              '$n',
              style: body(TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: AppColors.textMuted)),
            ),
          ),
          SongCover(song: song, size: cover, radius: 8),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${song['title'] ?? ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: body(TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.text)),
                ),
                if (sub.isNotEmpty)
                  Text(
                    sub,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: body(TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.textMuted)),
                  ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

// --------------------------------------------------------- Cặp song ca

/// Cặp song ca: two singers who recorded songs together, a new draw on each
/// visit. The big pair's songs are listed; tapping another pair moves it
/// into the big slot, its ▶ plays it. The box keeps one height whatever the
/// names or song count, so swapping pairs never moves the page.
class HomeDuetsBlock extends StatefulWidget {
  final bool mobile;
  const HomeDuetsBlock({super.key, required this.mobile});
  @override
  State<HomeDuetsBlock> createState() => _HomeDuetsBlockState();
}

class _HomeDuetsBlockState extends State<HomeDuetsBlock> with _Redraw {
  List<Map<String, dynamic>> _pairs = [];
  int _sel = 0; // the pair in the big slot

  bool _done = false;

  @override
  void initState() {
    super.initState();
    _load();
    homeRedraw.addListener(_again);
  }

  void _again() => redraw(_load);

  @override
  void dispose() {
    homeRedraw.removeListener(_again);
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final d = await ApiClient.query('query HomeDuets { duetPairs(limit: 6, seed: ${nextSeed()}) { first { $_person } second { $_person } total songs { $_songFields } } }');
      final list = [
        for (final p in _maps(d['duetPairs'])) {...p, 'songs': _songs(p['songs'])},
      ].where((p) => (p['songs'] as List).isNotEmpty).toList();
      if (list.isEmpty && _pairs.isNotEmpty) return;
      if (mounted)
        setState(() {
          _pairs = list;
          _sel = 0;
        });
    } catch (_) {
    } finally {
      if (mounted && !_done) setState(() => _done = true);
    }
  }

  String _names(Map p) => '${p['first']?['title'] ?? ''} & ${p['second']?['title'] ?? ''}';

  void _play(Map p, [int at = 0]) {
    final songs = List<Map<String, dynamic>>.from(p['songs'] as List);
    if (songs.isEmpty) return;
    playOrOpen(context, songs[at], songs, 'Hay hát cùng nhau · ${_names(p)}');
  }

  /// Another pair: tapping it moves it into the big slot (the one there
  /// goes back to the list); its ▶ plays straight away.
  Widget _other(int i, {required bool row}) {
    final p = _pairs[i];
    final n = (p['total'] as num?)?.toInt() ?? (p['songs'] as List).length;
    void pick() => setState(() => _sel = i);
    if (!row) {
      return InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: pick,
        child: SizedBox(
          width: 136,
          child: Column(
            children: [
              _PairFaces(a: p['first'], b: p['second'], size: 52),
              const SizedBox(height: 6),
              Text(
                _names(p),
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: body(TextStyle(fontSize: 13, height: 1.25, fontWeight: FontWeight.w800, color: AppColors.text)),
              ),
              Text(
                '$n bài',
                style: body(TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.textMuted)),
              ),
            ],
          ),
        ),
      );
    }
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: pick,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            _PairFaces(a: p['first'], b: p['second'], size: 46),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _names(p),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: body(TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: AppColors.text)),
                  ),
                  Text(
                    '$n bài cùng nhau',
                    style: body(TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.textMuted)),
                  ),
                ],
              ),
            ),
            _FillPlay(size: 36, onTap: () => _play(p)),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_done) return _Pending(mobile: widget.mobile, title: 'Hay hát cùng nhau', sub: widget.mobile ? 'Hai giọng hát cùng nhau' : 'Hai giọng hát cùng nhau · bấm cặp khác để đổi', height: (_) => widget.mobile ? 600 : 340);
    if (_pairs.isEmpty) return const SizedBox.shrink();
    final sel = _sel < _pairs.length ? _sel : 0;
    final top = _pairs[sel];
    const badge = _Badge('HAY HÁT CÙNG NHAU');
    final songs = List<Map<String, dynamic>>.from(top['songs'] as List);
    final n = (top['total'] as num?)?.toInt() ?? songs.length;
    final others = [
      for (var i = 0; i < _pairs.length; i++)
        if (i != sel) i,
    ];
    final head = _Head(
      mobile: widget.mobile,
      title: 'Hay hát cùng nhau',
      sub: widget.mobile ? 'Hai giọng hát cùng nhau' : 'Hai giọng hát cùng nhau · bấm cặp khác để đổi',
      trailing: _RefreshButton(mobile: widget.mobile, busy: redrawing, tip: 'Đổi cặp khác', onTap: () => redraw(_load)),
    );
    // Always k rows tall: a pair with fewer songs keeps blank rows.
    Widget rows(int k, double cover) => Column(
      children: [
        for (var i = 0; i < k; i++)
          i < songs.length
              ? _NumRow(n: i + 1, song: songs[i], sub: _composerOf(songs[i]).isEmpty ? '' : 'Nhạc: ${_composerOf(songs[i])}', cover: cover, onTap: () => _play(top, i))
              : Visibility(visible: false, maintainSize: true, maintainAnimation: true, maintainState: true, child: _NumRow(n: i + 1, song: songs.first, sub: 'Nhạc', cover: cover, onTap: () {})),
      ],
    );
    // Room for two lines of names whatever their length.
    final ts = widget.mobile ? 20.0 : 28.0;
    final title = SizedBox(
      height: ts * 1.2 * 2 + 2,
      child: Text(
        _names(top),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: display(TextStyle(fontSize: ts, height: 1.2, fontWeight: FontWeight.w800, color: AppColors.text)),
      ),
    );
    final sub = Text(
      '$n bài hát cùng nhau${!widget.mobile && songs.isNotEmpty ? ' · nổi tiếng nhất: ${songs.first['title']}' : ''}',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: body(TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.textMuted)),
    );

    if (widget.mobile) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          head,
          dimmed(Container(
            margin: const EdgeInsets.symmetric(horizontal: 20),
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(20)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    _PairFaces(a: top['first'], b: top['second'], size: 70, aPath: '/nghe-si/', bPath: '/nghe-si/'),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [badge, const SizedBox(height: 8), title, sub]),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                rows(4, 48),
                const SizedBox(height: 8),
                _WideButton(label: 'Phát cả $n bài', expand: true, onTap: () => _play(top)),
              ],
            ),
          )),
          if (others.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
              child: Text(
                'Các cặp khác',
                style: body(TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: AppColors.textSecondary)),
              ),
            ),
            SizedBox(
              height: 128,
              child: ListView.separated(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 20), itemCount: others.length, separatorBuilder: (_, _) => const SizedBox(width: 8), itemBuilder: (_, i) => _other(others[i], row: false)),
            ),
          ],
        ],
      );
    }

    final left = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _PairFaces(a: top['first'], b: top['second'], size: 140, aPath: '/nghe-si/', bPath: '/nghe-si/'),
        const SizedBox(height: 18),
        badge,
        const SizedBox(height: 10),
        title,
        const SizedBox(height: 4),
        sub,
        const SizedBox(height: 18),
        _WideButton(label: 'Phát cả $n bài', onTap: () => _play(top)),
      ],
    );
    final mid = Container(
      padding: const EdgeInsets.fromLTRB(22, 14, 22, 10),
      decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(18)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'BÀI HÁT CÙNG NHAU',
            style: body(TextStyle(fontSize: 13, letterSpacing: .8, fontWeight: FontWeight.w800, color: AppColors.textMuted)),
          ),
          const SizedBox(height: 4),
          rows(5, 52),
        ],
      ),
    );
    final right = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'CÁC CẶP KHÁC',
          style: body(TextStyle(fontSize: 13, letterSpacing: .8, fontWeight: FontWeight.w800, color: AppColors.textMuted)),
        ),
        const SizedBox(height: 4),
        for (final p in others) _other(p, row: true),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        head,
        dimmed(LayoutBuilder(
          builder: (context, c) {
            if (c.maxWidth >= 1050) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Three near-even columns, so the pair and the other pairs
                  // get room for their names on wide windows (2/12).
                  Expanded(flex: 9, child: left),
                  const SizedBox(width: 28),
                  Expanded(flex: 10, child: mid),
                  if (others.isNotEmpty) ...[const SizedBox(width: 28), Expanded(flex: 8, child: right)],
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(width: 300, child: left),
                    const SizedBox(width: 24),
                    Expanded(child: mid),
                  ],
                ),
                if (others.isNotEmpty) ...[
                  const SizedBox(height: 18),
                  Wrap(spacing: 12, runSpacing: 12, children: [for (final p in others) _other(p, row: false)]),
                ],
              ],
            );
          },
        )),
      ],
    );
  }
}

// ------------------------------------------------- Một bài, nhiều giọng

/// Một bài, nhiều giọng: today's song and every recording of it (up to 30,
/// most listened first) in a row that scrolls sideways (canvas
/// Desktop_MotBaiNhieuGiong_V2, header B, chốt 2/12). ▶ on a recording plays
/// it, the others queue after.
class HomeVersionsBlock extends StatefulWidget {
  final bool mobile;
  const HomeVersionsBlock({super.key, required this.mobile});
  @override
  State<HomeVersionsBlock> createState() => _HomeVersionsBlockState();
}

class _HomeVersionsBlockState extends State<HomeVersionsBlock> with _Redraw {
  Map<String, dynamic>? _sheet;
  List<Map<String, dynamic>> _all = [];
    int _total = 0;

  bool _done = false;

  @override
  void initState() {
    super.initState();
    _load();
    homeRedraw.addListener(_again);
  }

  void _again() => redraw(_load);

  @override
  void dispose() {
    homeRedraw.removeListener(_again);
    super.dispose();
  }

  /// Song ids the signed-in member has loved, among those shown.
  final Set<String> _loved = {};
  final Set<String> _loving = {};

  Future<void> _load({bool again = false}) async {
    try {
      final d = await ApiClient.query('query HomeVersions { songVersionsToday(seed: ${nextSeed()}) { total sheet { id title year composers(first: 2) { data { id slug title } } } songs { $_songFields views face: artists(first: 1) { data { avatar { url } } } } } }');
      final v = d['songVersionsToday'];
      if (v is! Map) return;
      // ↻ landed on the same song: one more draw.
      if (!again && _sheet != null && '${v['sheet']?['id']}' == '${_sheet!['id']}') return _load(again: true);
      final all = _songs(v['songs']);
      final voices = <String>{};
      for (final s in all) {
        final a = _maps(s['artists']?['data']);
        voices.add(a.isEmpty ? 's${s['id']}' : '${a.first['id']}');
        // No cover of its own: the singer's photo rather than a blank square.
        final face = _maps(s['face']?['data']).firstOrNull?['avatar']?['url'];
        if ((s['thumbnail']?['url'] ?? '').toString().isEmpty && face != null) s['thumbnail'] = {'url': face};
      }
      if (voices.length < 2) return;
      if (mounted) {
        setState(() {
          _sheet = Map<String, dynamic>.from(v['sheet'] as Map);
          _all = all;
          _total = (v['total'] as num?)?.toInt() ?? all.length;
          _loved.clear();
        });
        _loadLoved();
      }
    } catch (_) {
    } finally {
      if (mounted && !_done) setState(() => _done = true);
    }
  }

  /// Which recordings the member already loves (one authed request).
  Future<void> _loadLoved() async {
    final auth = context.read<AuthProvider>();
    final uid = auth.user?['id']?.toString();
    if (uid == null || _all.isEmpty) return;
    final songs = List<Map<String, dynamic>>.from(_all);
    final q = [
      for (var i = 0; i < songs.length; i++) 's$i: ${songKind(songs[i])}(id: "${songs[i]['id']}") { loves(first: 1, where: {column: "user_id", value: "$uid"}) { paginatorInfo { total } } }',
    ].join(' ');
    try {
      final d = await auth.authedQuery('query { $q }');
      if (!mounted || _all.isEmpty || !identical(_all.first, songs.first)) return;
      setState(() {
        for (var i = 0; i < songs.length; i++) {
          if ((((d['s$i'] as Map?)?['loves']?['paginatorInfo']?['total'] as num?) ?? 0) > 0) _loved.add('${songs[i]['id']}');
        }
      });
    } catch (_) {}
  }

  /// ♥ on a recording: love / unlove straight away, back if it fails.
  Future<void> _toggleLove(Map<String, dynamic> s) async {
    final auth = context.read<AuthProvider>();
    if (!auth.isAuthenticated) {
      askLogin(context);
      return;
    }
    final id = '${s['id']}';
    if (_loving.contains(id)) return;
    final now = !_loved.contains(id);
    setState(() {
      _loving.add(id);
      now ? _loved.add(id) : _loved.remove(id);
    });
    try {
      await auth.authedMutate('mutation(\$id: ID!) { ${now ? 'love' : 'unlove'}(lovable_id: \$id, lovable_type: "${songKind(s)}") { id } }', {'id': id});
      lovesChanged.value++;
    } catch (e) {
      if (mounted) {
        setState(() => now ? _loved.remove(id) : _loved.add(id));
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
          content: Text(friendlyError(e, fallback: now ? 'Chưa thích được bài này, vui lòng thử lại.' : 'Chưa bỏ thích được, vui lòng thử lại.')),
          backgroundColor: AppColors.error,
        ));
      }
    } finally {
      if (mounted) setState(() => _loving.remove(id));
    }
  }

  String _singer(Map s) => songByline(s).isEmpty ? 'Chưa rõ giọng' : songByline(s);
  int _views(Map s) => (s['views'] as num?)?.toInt() ?? 0;

  void _tap(PlayerProvider player, Map<String, dynamic> s, bool on) {
    if (on) {
      player.togglePlay();
      return;
    }
    playOrOpen(context, s, [s, ..._all.where((x) => x['id'] != s['id'])], 'Một bài, nhiều giọng · ${_sheet?['title'] ?? ''}');
  }

  @override
  Widget build(BuildContext context) {
    if (!_done) return _Pending(mobile: widget.mobile, title: 'Một bài, nhiều giọng', height: (_) => widget.mobile ? 254 : 288);
    if (_sheet == null) return const SizedBox.shrink();
    final m = widget.mobile;
    final player = context.watch<PlayerProvider>();
    final cur = player.currentSong;
    bool isOn(Map s) => cur != null && '${cur['id']}' == '${s['id']}' && (cur['file_type'] ?? 'song') == 'song';
    final title = '${_sheet!['title'] ?? ''}';
    final comp = _maps(_sheet!['composers']?['data']).map((c) => '${c['title'] ?? ''}').where((t) => t.isNotEmpty).join(', ');
    final year = _sheet!['year'];
    final meta = [if (comp.isNotEmpty) comp, if (year != null && '$year' != '0') '$year', '$_total bản thu'].join(' · ');
    void playAll() => playOrOpen(context, _all.first, _all, 'Một bài, nhiều giọng · $title');

    final head = Padding(
      padding: m ? const EdgeInsets.fromLTRB(20, 32, 20, 14) : const EdgeInsets.only(top: 48, bottom: 18),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Một bài, nhiều giọng',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: display(TextStyle(fontSize: 24, fontWeight: FontWeight.w800, letterSpacing: -0.4, color: AppColors.text)),
                ),
                const SizedBox(height: 3),
                Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: title,
                        style: TextStyle(fontWeight: FontWeight.w800, color: AppColors.text),
                      ),
                      TextSpan(text: ' · $meta'),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: body(TextStyle(fontSize: m ? 13 : 15, fontWeight: FontWeight.w600, color: AppColors.textMuted)),
                ),
              ],
            ),
          ),
          if (!m) ...[const SizedBox(width: 16), _WideButton(label: 'Phát cả $_total bản', onTap: playAll)],
          SizedBox(width: m ? 12 : 10),
          _RefreshButton(mobile: m, busy: redrawing, tip: 'Đổi bài khác', onTap: () => redraw(_load)),
        ],
      ),
    );

    final w = m ? 150.0 : 230.0;
    final strip = _HStrip(
      height: w + (m ? 54 : 58),
      padding: m ? const EdgeInsets.symmetric(horizontal: 20) : EdgeInsets.zero,
      gap: m ? 12 : 18,
      count: _all.length,
      item: (i) {
        final s = _all[i];
        final on = isOn(s);
        return _VoiceCard(width: w, mobile: m, song: s, name: _singer(s), views: _vn(_views(s)), on: on, playing: on && player.isPlaying, onTap: () => _tap(player, s, on), loved: _loved.contains('${s['id']}'), onLove: () => _toggleLove(s));
      },
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        head,
        dimmed(strip),
        if (m)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 6, 20, 0),
            child: _WideButton(label: 'Phát cả $_total bản', onTap: playAll, expand: true),
          ),
      ],
    );
  }
}

/// A row of cards that scrolls sideways: drag, trackpad, or a plain mouse
/// wheel (turned sideways while the pointer is over it).
class _HStrip extends StatefulWidget {
  final double height, gap;
  final EdgeInsets padding;
  final int count;
  final Widget Function(int i) item;
  const _HStrip({required this.height, required this.gap, required this.padding, required this.count, required this.item});
  @override
  State<_HStrip> createState() => _HStripState();
}

class _HStripState extends State<_HStrip> {
  final _ctrl = ScrollController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    height: widget.height,
    child: Listener(
      onPointerSignal: (e) {
        if (e is PointerScrollEvent && _ctrl.hasClients && _ctrl.position.maxScrollExtent > 0) {
          final d = e.scrollDelta.dx != 0 ? e.scrollDelta.dx : e.scrollDelta.dy;
          GestureBinding.instance.pointerSignalResolver.register(e, (_) => _ctrl.jumpTo((_ctrl.offset + d).clamp(0.0, _ctrl.position.maxScrollExtent)));
        }
      },
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false, dragDevices: {PointerDeviceKind.mouse, PointerDeviceKind.touch, PointerDeviceKind.trackpad}),
        child: ListView.separated(
          controller: _ctrl,
          scrollDirection: Axis.horizontal,
          padding: widget.padding,
          itemCount: widget.count,
          separatorBuilder: (_, _) => SizedBox(width: widget.gap),
          itemBuilder: (_, i) => widget.item(i),
        ),
      ),
    ),
  );
}

/// One recording: a square cover filling the card, listens as a badge top
/// right, ▶ floating bottom right; the one playing gets a ring and a label.
class _VoiceCard extends StatelessWidget {
  final double width;
  final bool mobile, on, playing;
  final Map<String, dynamic> song;
  final String name, views;
  final VoidCallback onTap;
  final bool loved;
  final VoidCallback onLove;
  const _VoiceCard({required this.width, required this.mobile, required this.song, required this.name, required this.views, required this.on, required this.playing, required this.onTap, required this.loved, required this.onLove});

  @override
  Widget build(BuildContext context) {
    final fs = mobile ? 11.0 : 12.0;
    Widget pill(Widget child, Color bg) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(10)),
      child: child,
    );
    final label = body(TextStyle(fontSize: fs, fontWeight: FontWeight.w800, color: Colors.white));
    return SizedBox(
      width: width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GestureDetector(
            onTap: onTap,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: Container(
                foregroundDecoration: on
                    ? BoxDecoration(
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: AppColors.accentFg, width: 3),
                      )
                    : null,
                child: Stack(
                  children: [
                    SongCover(song: song, size: width, radius: 16),
                    Positioned(
                      top: 8,
                      right: 8,
                      child: Semantics(
                        label: '$views lượt nghe',
                        excludeSemantics: true,
                        child: pill(
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.headphones_rounded, size: fs + 2, color: Colors.white),
                              const SizedBox(width: 4),
                              Text(views, style: label),
                            ],
                          ),
                          Colors.black.withValues(alpha: .58),
                        ),
                      ),
                    ),
                    if (on) Positioned(top: 8, left: 8, child: pill(Text('● Đang nghe', style: label), AppColors.wine)),
                    // ♥ bottom-left, across from ▶ (canvas Desktop_MBNG_ThaTim B).
                    Positioned(
                      left: 8,
                      bottom: 8,
                      child: Tooltip(
                        message: loved ? 'Bỏ yêu thích' : 'Yêu thích',
                        child: Material(
                          color: Colors.black.withValues(alpha: .55),
                          shape: const CircleBorder(),
                          child: InkWell(
                            customBorder: const CircleBorder(),
                            onTap: onLove,
                            child: SizedBox(
                              width: mobile ? 32 : 40,
                              height: mobile ? 32 : 40,
                              child: Icon(loved ? Icons.favorite_rounded : Icons.favorite_border_rounded, size: mobile ? 18 : 21, color: loved ? AppColors.love : Colors.white),
                            ),
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      right: 8,
                      bottom: 8,
                      child: DecoratedBox(
                        decoration: const BoxDecoration(
                          shape: BoxShape.circle,
                          boxShadow: [BoxShadow(color: Color(0x73000000), blurRadius: 12, offset: Offset(0, 4))],
                        ),
                        child: _FillPlay(size: mobile ? 36 : 46, playing: playing, onTap: onTap),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: body(TextStyle(fontSize: mobile ? 15 : 17, fontWeight: FontWeight.w800, color: on ? AppColors.accentFg : AppColors.text)),
          ),
        ],
      ),
    );
  }
}

// ------------------------------------------------------- Chuyện bài hát

/// Chuyện bài hát (canvas Desktop_ChuyenBaiHat, mẫu 1 + ↻, chốt 3/12): how
/// a song came to be, from the sheet's "Hoàn cảnh ra đời". Beside Ngày này
/// năm xưa on desktop, after it on the phone. Fixed height: the excerpt
/// fades out after a few lines; "Đọc tiếp ›" opens the song.
class HomeStoryBlock extends StatefulWidget {
  final bool mobile;
  const HomeStoryBlock({super.key, required this.mobile});
  @override
  State<HomeStoryBlock> createState() => _HomeStoryBlockState();
}

class _HomeStoryBlockState extends State<HomeStoryBlock> with _Redraw {
  Map<String, dynamic>? _story;
  bool _done = false;

  @override
  void initState() {
    super.initState();
    _load();
    homeRedraw.addListener(_again);
  }

  void _again() => redraw(_load);

  @override
  void dispose() {
    homeRedraw.removeListener(_again);
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final shown = _story?['sheet']?['id'];
      final d = await ApiClient.query('query HomeStory { songStory(seed: ${nextSeed()}${shown != null ? ', exclude: "$shown"' : ''}) { text sheet { id slug title year composers(first: 2) { data { id slug title } } } song { $_songFields } } }');
      final v = d['songStory'];
      if (v is! Map || '${v['text'] ?? ''}'.trim().isEmpty) return;
      final song = v['song'] is Map ? _songs([v['song']]) : <Map<String, dynamic>>[];
      if (mounted) setState(() => _story = {...Map<String, dynamic>.from(v), 'song': song.firstOrNull});
    } catch (_) {
    } finally {
      if (mounted && !_done) setState(() => _done = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.mobile;
    const title = 'Chuyện bài hát';
    const sub = 'Hoàn cảnh ra đời của một bài hát';
    if (!_done) return _Pending(mobile: m, title: title, sub: sub, height: (_) => m ? 370 : 420);
    if (_story == null) return const SizedBox.shrink();
    final sheet = Map<String, dynamic>.from(_story!['sheet'] as Map);
    final song = _story!['song'] as Map<String, dynamic>?;
    final comp = _maps(sheet['composers']?['data']).map((c) => '${c['title'] ?? ''}').where((t) => t.isNotEmpty).join(', ');
    final year = sheet['year'];
    final meta = [if (comp.isNotEmpty) comp, if (year != null && '$year' != '0') '$year'].join(' · ');
    // Đọc tiếp: straight to the recording's page (góp ý 3/12), else the sheet.
    void read() => song != null ? context.push('/song/${song['id']}', extra: song) : context.push('/sheet/${sheet['id']}');
    final card = Container(
      clipBehavior: Clip.antiAlias,
      padding: m ? const EdgeInsets.fromLTRB(20, 22, 20, 18) : const EdgeInsets.fromLTRB(30, 28, 30, 24),
      decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(20)),
      child: Stack(clipBehavior: Clip.none, children: [
        Positioned(
          right: 0,
          top: m ? -52 : -62,
          child: IgnorePointer(child: Text('”', style: display(TextStyle(fontSize: m ? 170 : 220, height: 1, fontWeight: FontWeight.w800, color: AppColors.text.withValues(alpha: .07))))),
        ),
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('HOÀN CẢNH RA ĐỜI', style: body(TextStyle(fontSize: 12, letterSpacing: 1, fontWeight: FontWeight.w800, color: AppColors.accentFg))),
          const SizedBox(height: 6),
          Text.rich(
            TextSpan(children: [
              TextSpan(text: '${sheet['title'] ?? ''}', style: display(TextStyle(fontSize: m ? 22 : 26, fontWeight: FontWeight.w800, color: AppColors.text))),
              if (meta.isNotEmpty) TextSpan(text: '   $meta', style: body(TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.textMuted))),
            ]),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 14),
          // A few lines, fading out; the whole story is on the sheet.
          SizedBox(
            height: _lines(context, m ? 15 : 16, 1.65, m ? 5 : 6),
            child: ShaderMask(
              blendMode: BlendMode.dstIn,
              shaderCallback: (r) => const LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Colors.black, Colors.black, Colors.transparent], stops: [0, .62, 1]).createShader(r),
              child: ClipRect(
                child: Text(
                  '${_story!['text']}',
                  overflow: TextOverflow.clip,
                  style: body(TextStyle(fontSize: m ? 15 : 16, height: 1.65, fontWeight: FontWeight.w500, color: AppColors.textSecondary)),
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerLeft,
            child: InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: read,
              child: Padding(padding: const EdgeInsets.symmetric(vertical: 2), child: Text('Đọc tiếp ›', style: body(TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: AppColors.accentFg)))),
            ),
          ),
          if (song != null) ...[
            const SizedBox(height: 16),
            Divider(height: 1, color: AppColors.border),
            const SizedBox(height: 16),
            Row(children: [
              SongCover(song: song, size: 52, radius: 12),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${song['title'] ?? ''}', maxLines: 1, overflow: TextOverflow.ellipsis, style: body(TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: AppColors.text))),
                  Text(songByline(song).isEmpty ? '' : '${songByline(song)} hát', maxLines: 1, overflow: TextOverflow.ellipsis, style: body(TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.textMuted))),
                ]),
              ),
              const SizedBox(width: 10),
              _WideButton(label: 'Nghe', onTap: () => playOrOpen(context, song, [song], 'Chuyện bài hát · ${sheet['title'] ?? ''}')),
            ]),
          ],
        ]),
      ]),
    );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _Head(mobile: m, title: title, sub: sub, trailing: _RefreshButton(mobile: m, busy: redrawing, tip: 'Đổi chuyện khác', onTap: () => redraw(_load))),
      Padding(padding: m ? const EdgeInsets.symmetric(horizontal: 20) : EdgeInsets.zero, child: dimmed(card)),
    ]);
  }
}

// --------------------------------------------------------------- Tri âm

/// Tri âm: a composer and the singer who recorded most of their songs; four
/// pairs, a new draw on each visit. Four cards across on desktop (two when
/// narrow), a list on the phone.
class HomeTriAmBlock extends StatefulWidget {
  final bool mobile;
  const HomeTriAmBlock({super.key, required this.mobile});
  @override
  State<HomeTriAmBlock> createState() => _HomeTriAmBlockState();
}

class _HomeTriAmBlockState extends State<HomeTriAmBlock> with _Redraw {
  List<Map<String, dynamic>> _pairs = [];

  bool _done = false;

  @override
  void initState() {
    super.initState();
    _load();
    homeRedraw.addListener(_again);
  }

  void _again() => redraw(_load);

  @override
  void dispose() {
    homeRedraw.removeListener(_again);
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final d = await ApiClient.query('query HomeTriAm { composerSingerPairs(limit: 4, seed: ${nextSeed()}) { composer { $_person } artist { $_person } total songs { $_songFields } } }');
      final list = [
        for (final p in _maps(d['composerSingerPairs'])) {...p, 'songs': _songs(p['songs'])},
      ].where((p) => (p['songs'] as List).isNotEmpty).toList();
      if (list.isEmpty && _pairs.isNotEmpty) return;
      if (mounted) setState(() => _pairs = list);
    } catch (_) {
    } finally {
      if (mounted && !_done) setState(() => _done = true);
    }
  }

  /// One pair: both faces (each opens that person's page), names, how many
  /// songs, two of them, ▶. Tapping the card plays too.
  Widget _card(Map<String, dynamic> p, bool m) {
    final songs = List<Map<String, dynamic>>.from(p['songs'] as List);
    final n = (p['total'] as num?)?.toInt() ?? songs.length;
    final names = '${p['composer']?['title'] ?? ''} & ${p['artist']?['title'] ?? ''}';
    void play() => playOrOpen(context, songs.first, songs, 'Giọng ca gắn bó · $names');
    return Material(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(m ? 16 : 18),
      child: InkWell(
        borderRadius: BorderRadius.circular(m ? 16 : 18),
        onTap: play,
        child: Padding(
          padding: m ? const EdgeInsets.fromLTRB(12, 16, 12, 14) : const EdgeInsets.fromLTRB(18, 22, 18, 18),
          child: Column(children: [
            _TriAmFaces(composer: p['composer'], artist: p['artist'], scale: m ? .62 : 1),
            SizedBox(height: m ? 10 : 14),
            // Two lines kept for names and for songs, whatever their length,
            // so ↻ doesn't change the row's height.
            SizedBox(
              height: _lines(context, m ? 15 : 17, 1.25, 2),
              child: Align(
                alignment: Alignment.topCenter,
                child: Text.rich(
                  TextSpan(children: [
                    TextSpan(text: '${p['composer']?['title'] ?? ''} '),
                    TextSpan(text: '&', style: TextStyle(fontWeight: FontWeight.w600, color: AppColors.textMuted)),
                    TextSpan(text: ' ${p['artist']?['title'] ?? ''}'),
                  ]),
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: body(TextStyle(fontSize: m ? 15 : 17, height: 1.25, fontWeight: FontWeight.w800, color: AppColors.text)),
                ),
              ),
            ),
            SizedBox(height: m ? 4 : 6),
            Text('$n bài cùng nhau', style: body(TextStyle(fontSize: m ? 12 : 13, fontWeight: FontWeight.w700, color: AppColors.accentFg))),
            SizedBox(height: m ? 4 : 6),
            SizedBox(
              height: _lines(context, m ? 12 : 13, 1.4, 2),
              child: Align(
                alignment: Alignment.topCenter,
                child: Text(
                  songs.take(2).map((s) => s['title']).join(' · '),
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: body(TextStyle(fontSize: m ? 12 : 13, height: 1.4, fontWeight: FontWeight.w600, color: AppColors.textMuted)),
                ),
              ),
            ),
            const Spacer(),
            const SizedBox(height: 12),
            _FillPlay(size: m ? 38 : 44, onTap: play),
          ]),
        ),
      ),
    );
  }

  Widget _row(Map<String, dynamic> p) {
    final songs = List<Map<String, dynamic>>.from(p['songs'] as List);
    final n = (p['total'] as num?)?.toInt() ?? songs.length;
    final names = '${p['composer']?['title'] ?? ''} & ${p['artist']?['title'] ?? ''}';
    void play() => playOrOpen(context, songs.first, songs, 'Giọng ca gắn bó · $names');
    return InkWell(
      onTap: play,
      child: Container(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
        decoration: BoxDecoration(border: Border(top: BorderSide(color: AppColors.border))),
        child: Row(children: [
          _TriAmFaces(composer: p['composer'], artist: p['artist'], scale: .5),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text.rich(
                TextSpan(children: [
                  TextSpan(text: '${p['composer']?['title'] ?? ''} '),
                  TextSpan(text: '&', style: TextStyle(fontWeight: FontWeight.w600, color: AppColors.textMuted)),
                  TextSpan(text: ' ${p['artist']?['title'] ?? ''}'),
                ]),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: body(TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: AppColors.text)),
              ),
              const SizedBox(height: 2),
              Text(
                '$n bài · ${songs.take(2).map((s) => s['title']).join(' · ')}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: body(TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.textMuted)),
              ),
            ]),
          ),
          const SizedBox(width: 8),
          _FillPlay(size: 40, onTap: play),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_done) return _Pending(mobile: widget.mobile, title: 'Giọng ca gắn bó', sub: 'Nhạc sĩ và giọng hát gắn bó nhất', height: (w) => widget.mobile ? 4 * 95 : (w >= 900 ? 340 : 2 * 340 + 18));
    if (_pairs.isEmpty) return const SizedBox.shrink();
    final refresh = _RefreshButton(mobile: widget.mobile, busy: redrawing, tip: 'Đổi cặp khác', onTap: () => redraw(_load));
    if (widget.mobile) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _Head(mobile: true, title: 'Giọng ca gắn bó', sub: 'Nhạc sĩ và giọng hát gắn bó nhất', trailing: refresh),
        dimmed(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [for (final p in _pairs) _row(p)])),
      ]);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _Head(mobile: false, title: 'Giọng ca gắn bó', sub: 'Nhạc sĩ và giọng hát gắn bó nhất', trailing: refresh),
      dimmed(LayoutBuilder(builder: (context, c) {
        final cols = c.maxWidth >= 900 ? 4 : 2;
        return Column(children: [
          for (var r = 0; r < _pairs.length; r += cols)
            Padding(
              padding: EdgeInsets.only(top: r == 0 ? 0 : 18),
              child: IntrinsicHeight(
                child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  for (var i = r; i < r + cols; i++) ...[
                    if (i > r) const SizedBox(width: 18),
                    Expanded(child: i < _pairs.length ? _card(_pairs[i], false) : const SizedBox.shrink()),
                  ],
                ]),
              ),
            ),
        ]);
      })),
    ]);
  }
}
