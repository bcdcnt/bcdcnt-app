import 'desktop_page.dart' show isDesk;
import 'action_menu.dart';
import '../services/imgcdn.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/semantics.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import '../services/activity.dart' show logShare;
import '../services/share.dart';
import '../constants/theme.dart';
import '../services/api.dart';
import '../services/player.dart';
import '../services/auth.dart';
import '../services/offline_store.dart';
import '../services/device_export.dart';
import 'hover_effects.dart';
import 'list_search.dart' show highlightSpans;
import '../services/friendly_error.dart' show askLogin;
import 'playlist_dialog.dart';
import 'synced_video.dart';

bool _hasAudio(Map s) => (s['file']?['audio_url'] ?? s['audioUrl']) != null;

/// Tap on a song anywhere in the app: play it with [list] as the queue.
/// Video-only items have no audio track, so those open the song page.
void playOrOpen(BuildContext context, Map<String, dynamic> song, List<Map<String, dynamic>> list, [String? label]) {
  if (!_hasAudio(song)) {
    context.push('/song/${song['id']}', extra: song);
    return;
  }
  final queue = list.where(_hasAudio).map((s) {
    final m = Map<String, dynamic>.from(s);
    m['audioUrl'] ??= m['file']?['audio_url'];
    return m;
  }).toList();
  final m = Map<String, dynamic>.from(song);
  m['audioUrl'] ??= m['file']?['audio_url'];
  context.read<PlayerProvider>().playSong(m, queue.isEmpty ? [m] : queue, 'manual', label);
}

List<Map> _people(dynamic v) => (v is List ? v : (v?['data'] ?? [])).whereType<Map>().toList();

/// Names to show under a title, without the "Đang cập nhật" placeholder.
/// [orComposer]: the composer only when no performer is credited (player bar).
String songByline(Map song, {bool withComposer = false, bool orComposer = false}) {
  bool ok(dynamic n) => n != null && n.toString().isNotEmpty && n != 'Đang cập nhật';
  final artists = _people(song['artists']).map((a) => a['title'] ?? a['username']).where(ok).join(', ');
  if (!withComposer && !(orComposer && artists.isEmpty)) return artists;
  final comps = _people(song['composers']).isNotEmpty ? _people(song['composers']) : _people(song['sheet']?['composers']);
  final c = comps.map((a) => a['title']).where(ok).join(', ');
  return [c, artists].where((x) => x.isNotEmpty).join(' · ');
}

/// Generated cover for songs without artwork: brand-red gradient with the
/// title's first letter and faint record grooves, so lists never show empty
/// grey boxes.
class GeneratedCover extends StatelessWidget {
  final String title;
  final double size;
  final double radius;
  const GeneratedCover({super.key, required this.title, required this.size, this.radius = 12});

  static List<Color> get _tones => AppColors.tones;

  @override
  Widget build(BuildContext context) {
    final t = title.trim();
    final letter = t.isEmpty ? 'B' : t.characters.first.toUpperCase();
    final tone = _tones[t.hashCode.abs() % _tones.length];
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [tone, const Color(0xFF1B0909)]),
      ),
      clipBehavior: Clip.antiAlias,
      child: CustomPaint(
        painter: const _GroovesPainter(),
        child: Padding(
          padding: EdgeInsets.all(size > 90 ? 12 : 0),
          child: size > 90
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('BCĐCNT', style: body(const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, letterSpacing: 1.2, color: Color(0xCCFFFFFF)))),
                    Text(letter, style: display(TextStyle(fontSize: size * 0.3, fontWeight: FontWeight.w800, color: Colors.white, height: 1))),
                  ],
                )
              : Center(child: Text(letter, style: display(TextStyle(fontSize: size * 0.42, fontWeight: FontWeight.w800, color: Colors.white, height: 1)))),
        ),
      ),
    );
  }
}

/// Concentric record grooves fanning out of the bottom-right corner.
class _GroovesPainter extends CustomPainter {
  const _GroovesPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final k = size.width / 148;
    final c = Offset(size.width + 2 * k, size.height + 2 * k);
    final ring = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2 * k
      ..color = const Color(0x1AFFFFFF);
    for (var r = 20.0; r <= 140; r += 12) {
      canvas.drawCircle(c, r * k, ring);
    }
    canvas.drawCircle(c, 9 * k, Paint()..color = const Color(0x24FFFFFF));
  }

  @override
  bool shouldRepaint(covariant _GroovesPainter oldDelegate) => false;
}

/// Song artwork with the generated cover as fallback.
class SongCover extends StatelessWidget {
  final Map song;
  final double size;
  final double radius;
  const SongCover({super.key, required this.song, this.size = 52, this.radius = 12});

  @override
  Widget build(BuildContext context) {
    final thumb = song['thumbnail']?['url']?.toString();
    final fallback = GeneratedCover(title: (song['title'] ?? '').toString(), size: size, radius: radius);
    if (thumb == null || thumb.isEmpty) return fallback;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: ExcludeSemantics(child: CachedNetworkImage(
        imageUrl: cdnImgFor(thumb, size),
        width: size,
        height: size,
        memCacheWidth: (size * 3).round(),
        fit: BoxFit.cover,
        placeholder: (_, __) => Container(width: size, height: size, color: AppColors.surfaceLight),
        errorWidget: (_, __, ___) => fallback,
      )),
    );
  }
}

/// Animated equalizer bars for the row that is playing.
class NowPlayingBars extends StatefulWidget {
  final Color color;
  final bool animate;
  const NowPlayingBars({super.key, required this.color, this.animate = true});
  @override
  State<NowPlayingBars> createState() => _NowPlayingBarsState();
}

class _NowPlayingBarsState extends State<NowPlayingBars> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 900));
  @override
  void initState() {
    super.initState();
    if (widget.animate) _c.repeat(reverse: true);
  }
  @override
  void didUpdateWidget(NowPlayingBars old) {
    super.didUpdateWidget(old);
    if (widget.animate && !_c.isAnimating) _c.repeat(reverse: true);
    if (!widget.animate && _c.isAnimating) _c.stop();
  }
  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _c,
        builder: (_, __) {
          final v = _c.value;
          final hs = [0.45 + 0.55 * v, 1 - 0.6 * v, 0.6 + 0.4 * (1 - v)];
          return SizedBox(
            width: 14,
            height: 12,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [for (final h in hs) Container(width: 3, height: 12 * h, decoration: BoxDecoration(color: widget.color, borderRadius: BorderRadius.circular(1)))],
            ),
          );
        },
      );
}

class SongRow extends StatelessWidget {
  final Map<String, dynamic> song;
  final int? index;
  final bool showIndex;
  /// Forces the playing style; otherwise the row checks the player itself.
  final bool isPlaying;
  /// Overrides the default tap (play with [queue]). Kept for the few
  /// surfaces that need something else.
  final VoidCallback? onTap;
  /// The list this row belongs to — becomes the play queue on tap.
  final List<Map<String, dynamic>>? queue;
  /// Shown in the player header ("Đang phát từ …").
  final String? sourceLabel;
  // Drives the metric appended to the subtitle. Defaults to listens.
  // Set to 'likes' / 'downloads' / 'time' to mirror the active sort tab.
  final String metricKey;
  /// Chart movement: previous rank (from `prev_rank`). With [index] it
  /// draws ▲n / ▼n, or "MỚI" when [chartNew] (not charted last period).
  final int? prevRank;
  final bool chartNew;
  /// Replaces the byline + metric line.
  final String? subtitle;
  /// The list's search words: matching letters in the title turn bold red.
  final String? highlight;
  /// The reader's own playlist: the ⋮ sheet gets "Bỏ khỏi playlist".
  final VoidCallback? onRemove;

  const SongRow({
    super.key,
    required this.song,
    this.index,
    this.showIndex = false,
    this.isPlaying = false,
    this.onTap,
    this.queue,
    this.sourceLabel,
    this.metricKey = 'views',
    this.prevRank,
    this.chartNew = false,
    this.subtitle,
    this.highlight,
    this.onRemove,
  });

  String? _metric() {
    switch (metricKey) {
      case 'none':
        return null;
      case 'likes': {
        final n = song['likes'];
        return n is num && n > 0 ? '${formatViews(n.toInt())} lượt thích' : null;
      }
      case 'downloads': {
        final n = song['downloads'];
        return n is num && n > 0 ? '${formatViews(n.toInt())} lượt tải' : null;
      }
      case 'time':
      case 'newest': {
        final s = timeago(song['created_at']?.toString());
        return s.isEmpty ? null : s;
      }
      case 'views':
      default: {
        final v = song['weeklyListens'] ?? song['views'] ?? 0;
        return v is num && v > 0 ? '${formatViews(v.toInt())} lượt nghe' : null;
      }
    }
  }

  void _tap(BuildContext context) {
    HapticFeedback.selectionClick();
    if (onTap != null) {
      onTap!();
      return;
    }
    playOrOpen(context, song, queue ?? [song], sourceLabel);
  }

  @override
  Widget build(BuildContext context) {
    final id = song['id']?.toString();
    // id + kind: tân nhạc 12 and dân ca 12 are different songs.
    final current = context.select<PlayerProvider, String?>((p) => p.currentSong == null ? null : OfflineStore.keyOf(p.currentSong!));
    final playerPlaying = context.select<PlayerProvider, bool>((p) => p.isPlaying);
    final playing = isPlaying || (id != null && OfflineStore.keyOf(song) == current);
    final byline = songByline(song);
    final metric = _metric();
    final sub = subtitle ?? [byline, if (metric != null) metric].where((s) => s.isNotEmpty).join(' · ');
    final hi = AppColors.accentLight;

    return draggableSong(context, song, Semantics(
      // VoiceOver/TalkBack read the row as one item instead of title,
      // byline and a nameless button separately.
      label: [song['title'] ?? '', sub, if (playing) 'đang phát'].where((e) => '$e'.isNotEmpty).join(', '),
      hint: 'Chạm để nghe',
      button: true,
      // Read once as a single item; the ⋮ menu stays reachable as an action.
      excludeSemantics: true,
      onTap: () => _tap(context),
      customSemanticsActions: {
        const CustomSemanticsAction(label: 'Tuỳ chọn'): () => showSongActions(context, song, onRemove: onRemove),
      },
      child: HoverHighlight(
      borderRadius: BorderRadius.circular(12),
      child: GestureDetector(
        onSecondaryTapDown: (d) => showSongActions(context, song, onRemove: onRemove),
        onLongPress: () {
          HapticFeedback.mediumImpact();
          showSongActions(context, song, onRemove: onRemove);
        },
        child: InkWell(
          onTap: () => _tap(context),
          borderRadius: BorderRadius.circular(12),
          // HoverHighlight already paints the hover fill; suppress the Material
          // ink overlay so the two don't stack into a too-dark band.
          hoverColor: Colors.transparent,
          highlightColor: Colors.transparent,
          child: LayoutBuilder(builder: (context, c) => c.maxWidth >= 760
              ? _tableRow(context, playing, playerPlaying, byline, metric)
              : ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 68),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(0, 8, 0, 8),
              child: Row(
                children: [
                  if (showIndex) ...[
                    SizedBox(
                      width: 40,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '${(index ?? 0) + 1}',
                            textAlign: TextAlign.center,
                            style: display(TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: hi, fontFeatures: const [FontFeature.tabularFigures()])),
                          ),
                          if (chartNew)
                            Text('MỚI', style: body(const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: AppColors.success)))
                          else if (prevRank != null && prevRank != (index ?? 0) + 1)
                            Builder(builder: (_) {
                              final move = prevRank! - ((index ?? 0) + 1);
                              // One line, shrunk to fit the rank column ("▲99+" used
                              // to wrap its "+" onto a second line).
                              return FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  '${move > 0 ? '▲' : '▼'}${move.abs() > 99 ? '99+' : move.abs()}',
                                  maxLines: 1,
                                  softWrap: false,
                                  style: body(TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: move > 0 ? AppColors.success : AppColors.error)),
                                ),
                              );
                            }),
                        ],
                      ),
                    ),
                    const SizedBox(width: 10),
                  ],
                  Stack(children: [
                    SongCover(song: song, size: 52),
                    if (isVideoSong(song))
                      const Positioned(left: 3, bottom: 3, child: Icon(Icons.play_circle_fill_rounded, size: 16, color: Colors.white, shadows: [Shadow(color: Colors.black54, blurRadius: 4)])),
                  ]),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            if (playing) ...[NowPlayingBars(color: hi, animate: playerPlaying), const SizedBox(width: 7)],
                            Expanded(
                              child: Text.rich(
                                TextSpan(children: highlightSpans('${song['title'] ?? ''}', highlight, TextStyle(fontWeight: FontWeight.w800, color: AppColors.accentLight))),
                                style: body(TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: playing ? hi : AppColors.text)),
                                // Large text: let long titles wrap rather than
                                // cut to "Bài ca cho…".
                                maxLines: MediaQuery.textScalerOf(context).scale(10) > 11 ? 2 : 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                        if (sub.isNotEmpty) ...[
                          const SizedBox(height: 3),
                          // The count never gets cut mid-word: the byline
                          // gives way first, and long bylines drop the count.
                          Builder(builder: (_) {
                            final st = body(TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.textMuted));
                            final listens = metricKey == 'views' && subtitle == null && metric != null;
                            if (listens) {
                              // Listens: a headphones icon and the number at the
                              // right edge; the performers get the rest.
                              final n = song['weeklyListens'] ?? song['views'];
                              return Row(children: [
                                Expanded(child: Text(byline, style: st, maxLines: 1, overflow: TextOverflow.ellipsis)),
                                const SizedBox(width: 8),
                                Icon(Icons.headphones_rounded, size: 14, color: AppColors.textMuted, semanticLabel: 'lượt nghe'),
                                const SizedBox(width: 4),
                                Text(formatViews((n as num).toInt()), style: st, maxLines: 1, softWrap: false),
                              ]);
                            }
                            if (subtitle != null || metric == null || byline.isEmpty) return Text(sub, style: st, maxLines: 1, overflow: TextOverflow.ellipsis);
                            if (byline.length > 28) return Text(byline, style: st, maxLines: 1, overflow: TextOverflow.ellipsis);
                            return Row(children: [
                              Flexible(child: Text(byline, style: st, maxLines: 1, overflow: TextOverflow.ellipsis)),
                              Text(' · $metric', style: st, maxLines: 1, softWrap: false),
                            ]);
                          }),
                        ],
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Tuỳ chọn cho ${song['title'] ?? 'bài hát'}',
                    onPressed: () => showSongActions(context, song, onRemove: onRemove),
                    icon: Icon(Icons.more_vert_rounded, color: AppColors.textMuted, size: 22),
                  ),
                ],
              ),
            ),
          )),
        ),
      ),
    ),
    ));
  }

  /// Wide lists (desktop): a table row — # · cover · title / performers ·
  /// composer · year · the sort's number · ⋯ — under [SongTableHead].
  Widget _tableRow(BuildContext context, bool playing, bool playerPlaying, String byline, String? metric) {
    final hi = AppColors.accentLight;
    final muted = body(TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.textMuted));
    final comps = songComposers(song);
    final year = '${song['sheet']?['year'] ?? song['year'] ?? ''}';
    final n = song['weeklyListens'] ?? song['views'];
    final count = metricKey == 'views' || metricKey == 'none' ? (n is num && n > 0 ? formatViews(n.toInt()) : '') : (metric ?? '');
    return Container(
      height: 64,
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.borderSubtle))),
      child: Row(children: [
        SizedBox(
          width: 44,
          child: showIndex
              ? Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Text('${(index ?? 0) + 1}', style: display(TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: hi, fontFeatures: const [FontFeature.tabularFigures()]))),
                  if (chartNew)
                    Text('MỚI', style: body(const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: AppColors.success)))
                  else if (prevRank != null && prevRank != (index ?? 0) + 1)
                    Builder(builder: (_) {
                      final move = prevRank! - ((index ?? 0) + 1);
                      return Text('${move > 0 ? '▲' : '▼'}${move.abs() > 99 ? '99+' : move.abs()}', style: body(TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: move > 0 ? AppColors.success : AppColors.error)));
                    }),
                ])
              : (playing ? Center(child: NowPlayingBars(color: hi, animate: playerPlaying)) : null),
        ),
        Stack(children: [
          SongCover(song: song, size: 46, radius: 10),
          if (isVideoSong(song))
            const Positioned(left: 3, bottom: 3, child: Icon(Icons.play_circle_fill_rounded, size: 14, color: Colors.white, shadows: [Shadow(color: Colors.black54, blurRadius: 4)])),
        ]),
        const SizedBox(width: 14),
        Expanded(
          child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text.rich(
              TextSpan(children: highlightSpans('${song['title'] ?? ''}', highlight, TextStyle(fontWeight: FontWeight.w800, color: AppColors.accentLight))),
              style: body(TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: playing ? hi : AppColors.text)),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            if ((subtitle ?? byline).isNotEmpty) Text(subtitle ?? byline, maxLines: 1, overflow: TextOverflow.ellipsis, style: muted),
          ]),
        ),
        const SizedBox(width: 12),
        SizedBox(width: 170, child: Text(comps, maxLines: 1, overflow: TextOverflow.ellipsis, style: body(TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.textSecondary)))),
        const SizedBox(width: 12),
        SizedBox(width: 56, child: Text(year, style: muted)),
        SizedBox(width: 110, child: Text(count, textAlign: TextAlign.right, maxLines: 1, overflow: TextOverflow.ellipsis, style: muted)),
        IconButton(
          tooltip: 'Tuỳ chọn cho ${song['title'] ?? 'bài hát'}',
          onPressed: () => showSongActions(context, song, onRemove: onRemove),
          icon: Icon(Icons.more_horiz_rounded, color: AppColors.textMuted, size: 22),
        ),
      ]),
    );
  }
}

/// Composer names of a song for list columns (soạn giả for dân ca, nhà thơ
/// for tiếng thơ when there is no composer).
String songComposers(Map song) {
  List names(dynamic v) => ((v is Map ? v['data'] : v) as List?)?.whereType<Map>().map((e) => '${e['title'] ?? ''}').where((t) => t.isNotEmpty).toList() ?? const [];
  for (final v in [song['sheet']?['composers'], song['composers'], song['recomposers'], song['poets']]) {
    final l = names(v);
    if (l.isNotEmpty) return l.take(2).join(', ');
  }
  return '';
}

/// Table column title for a [SongRow.metricKey].
String songMetricLabel(String key) => const {'likes': 'LƯỢT THÍCH', 'downloads': 'LƯỢT TẢI', 'time': 'CẬP NHẬT', 'newest': 'CẬP NHẬT', 'none': ''}[key] ?? 'LƯỢT NGHE';

/// Column titles over [SongRow]s in a wide list.
class SongTableHead extends StatelessWidget {
  /// The last column follows the sort ("LƯỢT NGHE", "LƯỢT THÍCH", "NGÀY THÍCH"…).
  final String metric;
  const SongTableHead({super.key, this.metric = 'LƯỢT NGHE'});

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, c) {
        if (c.maxWidth < 760) return const SizedBox.shrink();
        final st = body(TextStyle(fontSize: 12, letterSpacing: 0.8, fontWeight: FontWeight.w800, color: AppColors.textMuted));
        return Container(
          height: 34,
          decoration: BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.border))),
          child: Row(children: [
            const SizedBox(width: 104),
            Expanded(child: Text('BÀI HÁT · TRÌNH BÀY', style: st)),
            const SizedBox(width: 12),
            SizedBox(width: 170, child: Text('SÁNG TÁC', style: st)),
            const SizedBox(width: 12),
            SizedBox(width: 56, child: Text('NĂM', style: st)),
            SizedBox(width: 110, child: Text(metric, textAlign: TextAlign.right, style: st)),
            const SizedBox(width: 48),
          ]),
        );
      });
}

/// Bottom sheet with every secondary action for a song. Opened from the ⋮
/// button on any song row, long-press, or right-click on desktop.
/// [onPage]: opened on the song page itself, so no "Xem trang bài hát"
/// (its "Thông tin" sits in the page's own button row). [onHistory]: that
/// page's "Lịch sử bản thu", kept here as it's rarely needed.
Future<void> showSongActions(BuildContext context, Map<String, dynamic> song, {VoidCallback? onRemove, bool onPage = false, VoidCallback? onHistory}) async {
  final artists = _people(song['artists']);
  final fileType = songKind(song);
  // Author page by kind, as on the song page: dân ca → soạn giả, thơ → nhà thơ.
  final comps = fileType == 'poem' && _people(song['poets']).isNotEmpty
      ? _people(song['poets'])
      : (_people(song['composers']).isNotEmpty ? _people(song['composers']) : _people(song['sheet']?['composers']));
  final artist = artists.where((a) => a['slug'] != null && a['title'] != 'Đang cập nhật').firstOrNull;
  final composer = comps.where((a) => a['slug'] != null).firstOrNull;
  final (composerRoute, composerRole) = switch (fileType) {
    'folk' => ('/soan-gia', 'soạn giả'),
    'poem' => ('/nha-tho', 'nhà thơ'),
    _ => ('/nhac-si', 'nhạc sĩ'),
  };
  final auth = context.read<AuthProvider>();
  final player = context.read<PlayerProvider>();
  final hasAudio = _hasAudio(song);
  final m = Map<String, dynamic>.from(song);
  m['audioUrl'] ??= m['file']?['audio_url'];

  final saved = OfflineStore.instance.isSaved(song);
  // Desktop: a small menu by the ⋯ — listen · keep · go to · share.
  final choice = isDesk(context)
      ? await showDesktopMenu<String>(context, [
          if (hasAudio) const MenuEntry('next', 'Phát tiếp theo', Icons.playlist_play_rounded),
          if (hasAudio) const MenuEntry('queue', 'Thêm vào danh sách phát', Icons.queue_music_rounded),
          const MenuEntry('playlist', 'Thêm vào playlist', Icons.playlist_add_rounded),
          if (onRemove != null) const MenuEntry('remove', 'Bỏ khỏi playlist', Icons.playlist_remove_rounded),
          if (hasAudio) saved
              ? const MenuEntry('unsave', 'Xoá khỏi "Đã tải về"', Icons.download_done_rounded, group: 1)
              : const MenuEntry('save', 'Tải về để nghe offline', Icons.download_for_offline_outlined, group: 1),
          if (hasAudio) MenuEntry('device', saved ? 'Lưu file mp3 ra máy' : 'Tải file mp3 về máy', Icons.save_alt_rounded, group: 1),
          if (!onPage) const MenuEntry('detail', 'Xem trang bài hát', Icons.chevron_right_rounded, group: 2),
          if (composer != null) MenuEntry('composer', 'Đến $composerRole ${composer['title']}', Icons.music_note_outlined, group: 2),
          if (artist != null) MenuEntry('artist', 'Đến ${fileType == 'karaoke' ? 'thành viên' : 'nghệ sĩ'} ${artist['title'] ?? artist['username'] ?? ''}', Icons.mic_none_rounded, group: 2),
          const MenuEntry('share', 'Chia sẻ', Icons.ios_share_rounded, group: 3),
          if (onHistory != null) const MenuEntry('history', 'Lịch sử bản thu', Icons.history_rounded, group: 3),
        ])
      : await showModalBottomSheet<String>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    backgroundColor: AppColors.bg,
    builder: (ctx) {
      Widget item(String value, IconData icon, String label) => InkWell(
            onTap: () => Navigator.pop(ctx, value),
            child: SizedBox(
              height: 56,
              child: Row(children: [
                const SizedBox(width: 22),
                Icon(icon, size: 24, color: AppColors.textSecondary),
                const SizedBox(width: 16),
                Expanded(child: Text(label, style: body(TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: AppColors.text)), maxLines: 1, overflow: TextOverflow.ellipsis)),
                const SizedBox(width: 20),
              ]),
            ),
          );
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.only(top: 10, bottom: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(width: 40, height: 5, decoration: BoxDecoration(color: AppColors.surfaceLight, borderRadius: BorderRadius.circular(3))),
              const SizedBox(height: 12),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Row(children: [
                  SongCover(song: song, size: 52),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(song['title'] ?? '', style: body(TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: AppColors.text)), maxLines: 1, overflow: TextOverflow.ellipsis),
                      if (songByline(song, withComposer: true).isNotEmpty)
                        Text(songByline(song, withComposer: true), style: body(TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.textMuted)), maxLines: 1, overflow: TextOverflow.ellipsis),
                    ]),
                  ),
                ]),
              ),
              const SizedBox(height: 10),
              Divider(height: 1, indent: 20, endIndent: 20, color: AppColors.border),
              const SizedBox(height: 6),
              if (hasAudio) item('next', Icons.playlist_play_rounded, 'Phát tiếp theo'),
              if (hasAudio) item('queue', Icons.queue_music_rounded, 'Thêm vào danh sách phát'),
              item('playlist', Icons.playlist_add_rounded, 'Thêm vào playlist'),
              if (onRemove != null) item('remove', Icons.playlist_remove_rounded, 'Bỏ khỏi playlist'),
              if (hasAudio)
                OfflineStore.instance.isSaved(song)
                    ? item('unsave', Icons.download_done_rounded, 'Xoá khỏi "Đã tải về"')
                    : item('save', Icons.download_for_offline_outlined, 'Tải về để nghe offline'),
              if (hasAudio) item('device', Icons.save_alt_rounded, OfflineStore.instance.isSaved(song) ? 'Lưu file mp3 ra máy' : 'Tải file mp3 về máy'),
              if (!onPage) item('detail', Icons.info_outline_rounded, 'Xem trang bài hát'),
              if (composer != null) item('composer', Icons.edit_note_rounded, 'Đến $composerRole ${composer['title']}'),
              if (artist != null) item('artist', Icons.person_outline_rounded, 'Đến ${fileType == 'karaoke' ? 'thành viên' : 'nghệ sĩ'} ${artist['title'] ?? artist['username'] ?? ''}'),
              item('share', Icons.ios_share_rounded, 'Chia sẻ (Zalo, Facebook…)'),
              if (onHistory != null) item('history', Icons.history_rounded, 'Lịch sử bản thu'),
            ],
          ),
        ),
      );
    },
  );
  if (choice == null || !context.mounted) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  void toast(String s) => messenger?.showSnackBar(SnackBar(content: Text(s), duration: const Duration(seconds: 2)));
  switch (choice) {
    case 'next':
      final idle = player.currentSong == null;
      player.playNextInQueue(m);
      if (!idle) toast('Sẽ phát "${song['title']}" tiếp theo');
      break;
    case 'queue':
      final idle = player.currentSong == null;
      player.addToQueue(m);
      if (!idle) toast('Đã thêm "${song['title']}" vào danh sách phát');
      break;
    case 'playlist':
      if (!auth.isAuthenticated) {
        askLogin(context);
        break;
      }
      showDialog(context: context, builder: (_) => PlaylistDialog(songId: song['id'].toString(), type: fileType));
      break;
    case 'remove':
      onRemove?.call();
      break;
    case 'save':
      saveForOffline(context, song);
      break;
    case 'device':
      saveToDevice(context, song);
      break;
    case 'unsave':
      await OfflineStore.instance.remove(song);
      toast('Đã xoá "${song['title']}" khỏi máy');
      break;
    case 'detail':
      context.push('/song/${song['id']}', extra: Map<String, dynamic>.from(song));
      break;
    case 'history':
      onHistory?.call();
      break;
    case 'composer':
      context.push('$composerRoute/${composer!['slug']}');
      break;
    case 'artist':
      if (fileType == 'karaoke' && artist!['id'] != null) {
        context.push('/user/${artist['id']}');
      } else {
        context.push('/nghe-si/${artist!['slug']}');
      }
      break;
    case 'share':
      if (!context.mounted) break;
      final auth = context.read<AuthProvider>();
      await shareText(context, text: songShareText(song), subject: song['title']?.toString());
      logShare(auth, songKind(song), song['id'], 'link');
      break;
  }
}

/// Desktop: a song can be dragged with the mouse onto one of the member's
/// playlists in the side menu. Phones keep long-press for the ⋮ menu.
Widget draggableSong(BuildContext context, Map<String, dynamic> song, Widget child) {
  if (MediaQuery.sizeOf(context).width < 900) return child;
  return Draggable<Map<String, dynamic>>(
    data: song,
    dragAnchorStrategy: pointerDragAnchorStrategy,
    feedback: Material(
      color: Colors.transparent,
      child: Transform.rotate(
        angle: -0.03,
        child: Container(
          height: 46,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(color: AppColors.wine, borderRadius: BorderRadius.circular(12), boxShadow: const [BoxShadow(color: Color(0x592E080A), blurRadius: 24, offset: Offset(0, 10))]),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.music_note_rounded, size: 20, color: Colors.white),
            const SizedBox(width: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 320),
              child: Text('${song['title'] ?? ''} · thả vào một playlist', maxLines: 1, overflow: TextOverflow.ellipsis, style: body(const TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: Colors.white))),
            ),
          ]),
        ),
      ),
    ),
    child: child,
  );
}

/// Normalises a raw GraphQL list into song maps for [SongRow.queue].
List<Map<String, dynamic>> asSongList(dynamic list) =>
    ((list ?? []) as Iterable).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();


/// Saves [song] as an mp3 file where the user picks (Files, Downloads,
/// Finder) with snackbar feedback. Any logged-in member.
Future<void> saveToDevice(BuildContext context, Map<String, dynamic> song) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final auth = context.read<AuthProvider>();
  if (!auth.isAuthenticated) {
    askLogin(context);
    return;
  }
  if (!OfflineStore.instance.isSaved(song)) {
    messenger?.showSnackBar(SnackBar(content: Text('Đang tải "${song['title']}"…'), duration: const Duration(seconds: 2)));
  }
  final err = await saveSongToDevice(song, auth);
  messenger?.hideCurrentSnackBar();
  if (err == '') return; // dialog cancelled
  messenger?.showSnackBar(SnackBar(content: Text(err ?? 'Đã lưu file "${song['title']}" ra máy'), duration: const Duration(seconds: 4)));
}

/// Saves [song] to "Đã tải về" with snackbar feedback.
Future<void> saveForOffline(BuildContext context, Map<String, dynamic> song) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final auth = context.read<AuthProvider>();
  if (!auth.isAuthenticated) {
    askLogin(context);
    return;
  }
  messenger?.showSnackBar(SnackBar(content: Text('Đang tải "${song['title']}"…'), duration: const Duration(seconds: 2)));
  final err = await OfflineStore.instance.download(song, auth);
  messenger?.hideCurrentSnackBar();
  messenger?.showSnackBar(SnackBar(
    content: Text(err ?? 'Đã tải xong "${song['title']}". Nghe được cả khi không có mạng.'),
    duration: const Duration(seconds: 5),
    action: err == null && context.mounted
        ? SnackBarAction(label: 'Mở Đã tải về', textColor: const Color(0xFFE0AEAC), onPressed: () => GoRouter.of(context).push('/da-tai-ve'))
        : null,
  ));
}

