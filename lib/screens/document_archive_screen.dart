import '../services/imgcdn.dart';
import 'package:flutter/material.dart';
import '../widgets/ui.dart' show goBack, OfflineBlock, EmptyBlock;
import 'package:provider/provider.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:go_router/go_router.dart';
import '../constants/theme.dart';
import '../services/api.dart';
import '../services/player.dart';
import '../widgets/mini_player.dart';
import '../widgets/gallery_lightbox.dart';
import '../widgets/video_poster.dart';
import '../widgets/desktop_page.dart';

enum ArchiveType { image, audio, video, news }

class _Cfg {
  final String label;
  final String docType;
  final IconData icon;
  final Color tint;
  const _Cfg({required this.label, required this.docType, required this.icon, required this.tint});
}

// Tints follow the colour set's hue.
Map<ArchiveType, _Cfg> get _cfg => {
  ArchiveType.image: _Cfg(label: 'Thư viện ảnh', docType: 'image', icon: Icons.image_outlined, tint: AppColors.tones[0]),
  ArchiveType.audio: _Cfg(label: 'Tư liệu âm thanh', docType: 'audio', icon: Icons.audiotrack, tint: AppColors.tones[1]),
  ArchiveType.video: _Cfg(label: 'Tư liệu video', docType: 'video', icon: Icons.video_library_outlined, tint: AppColors.tones[2]),
  ArchiveType.news: _Cfg(label: 'Tư liệu bài viết', docType: 'news', icon: Icons.article_outlined, tint: AppColors.tones[3]),
};

const _slugMap = <String, ArchiveType>{
  'hinh-anh': ArchiveType.image,
  'am-thanh': ArchiveType.audio,
  'video': ArchiveType.video,
  'bai-viet': ArchiveType.news,
};

ArchiveType? archiveTypeFromSlug(String slug) => _slugMap[slug];

class DocumentArchiveScreen extends StatefulWidget {
  final ArchiveType type;
  const DocumentArchiveScreen({super.key, required this.type});

  @override
  State<DocumentArchiveScreen> createState() => _DocumentArchiveScreenState();
}

class _DocumentArchiveScreenState extends State<DocumentArchiveScreen> {
  static const _perPage = 24;
  final _scrollCtl = ScrollController();
  List<dynamic> _items = [];
  int _page = 1;
  int _lastPage = 1;
  int _total = 0;
  bool _loading = true;
  bool _loadingMore = false;
  bool _failed = false;
  /// The load-more in flight, shared by scroll and the lightbox so the same
  /// page is never requested (and appended) twice.
  Future<List<dynamic>>? _moreInFlight;

  _Cfg get _cf => _cfg[widget.type]!;

  @override
  void initState() {
    super.initState();
    _scrollCtl.addListener(_onScroll);
    _fetch(1);
  }

  @override
  void dispose() {
    _scrollCtl.removeListener(_onScroll);
    _scrollCtl.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_loadingMore || _loading) return;
    if (_page >= _lastPage) return;
    if (_scrollCtl.position.pixels > _scrollCtl.position.maxScrollExtent - 600) {
      _fetch(_page + 1);
    }
  }

  /// Loads [page]; returns the items it actually added. Throws on failure
  /// only when [rethrowErrors] (the lightbox retries on its next swipe).
  Future<List<dynamic>> _fetch(int page, {bool rethrowErrors = false}) {
    if (page > 1) {
      return _moreInFlight ??= _doFetch(page, rethrowErrors: rethrowErrors).whenComplete(() => _moreInFlight = null);
    }
    return _doFetch(page, rethrowErrors: rethrowErrors);
  }

  Future<List<dynamic>> _doFetch(int page, {bool rethrowErrors = false}) async {
    setState(() { _failed = false; if (page == 1) { _loading = true; } else { _loadingMore = true; } });

    String fields;
    switch (widget.type) {
      case ArchiveType.image:
        fields = 'id slug title views downloads thumbnail { url } uploader { id username } comments(first: 0) { paginatorInfo { total } }';
        break;
      case ArchiveType.audio:
        fields = 'id slug title views downloads file { audio_url } uploader { id username } comments(first: 0) { paginatorInfo { total } }';
        break;
      case ArchiveType.video:
        fields = 'id slug title views downloads thumbnail { url } file { video_url } uploader { id username } comments(first: 0) { paginatorInfo { total } }';
        break;
      case ArchiveType.news:
        fields = 'id slug title thumbnail { url } content created_at uploader { id username }';
        break;
    }
    final q = '''query(\$page: Int, \$where: WhereConditions) {
      documents(first: $_perPage, page: \$page, orderBy: [{column: "id", order: DESC}], where: \$where) {
        data { $fields }
        paginatorInfo { total currentPage lastPage }
      }
    }''';
    try {
      final data = await ApiClient.query(q, {'page': page, 'where': {'AND': [{'column': 'type', 'value': _cf.docType}]}});
      final raw = data['documents'];
      final list = (raw?['data'] ?? []) as List;
      final pi = raw?['paginatorInfo'] ?? {};
      if (!mounted) return const [];
      final seen = page == 1 ? <String>{} : _items.map((d) => '${d['id']}').toSet();
      final fresh = list.where((d) => seen.add('${d['id']}')).toList();
      setState(() {
        if (page == 1) { _items = fresh; } else { _items.addAll(fresh); }
        _page = pi['currentPage'] ?? page;
        _lastPage = pi['lastPage'] ?? 1;
        _total = pi['total'] ?? _total;
        _loading = false;
        _loadingMore = false;
      });
      return fresh;
    } catch (_) {
      if (mounted) {
        setState(() { _loading = false; _loadingMore = false; _failed = page == 1 || _items.isEmpty; });
        if (page > 1 && !rethrowErrors) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Chưa tải thêm được. Kiểm tra mạng rồi thử lại.')));
        }
      }
      if (rethrowErrors) rethrow;
      return const [];
    }
  }

  String _fmt(int n) {
    final s = n.abs().toString();
    final buf = StringBuffer();
    for (int i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) buf.write('.');
      buf.write(s[i]);
    }
    return n < 0 ? '-$buf' : buf.toString();
  }

  String _plainExcerpt(String? html, {int maxLen = 120}) {
    if (html == null || html.isEmpty) return '';
    final s = html.replaceAll(RegExp(r'<(br|/p|/div|/h\d|/li)[^>]*>', caseSensitive: false), ' ').replaceAll(RegExp(r'<[^>]+>'), '').replaceAll('&nbsp;', ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    return s.length <= maxLen ? s : '${s.substring(0, maxLen)}…';
  }

  /// For the lightbox: the next page's new items. A failure throws (the
  /// lightbox keeps paging enabled and retries) instead of returning an
  /// already-seen page that would switch its paging off for good.
  Future<List<dynamic>> _loadMoreForLightbox() async {
    if (_page >= _lastPage) return [];
    final fresh = await _fetch(_page + 1, rethrowErrors: true);
    // Every item of that page was a duplicate: try the following one.
    if (fresh.isEmpty && _page < _lastPage) return _fetch(_page + 1, rethrowErrors: true);
    return fresh;
  }

  void _openLightbox(int index) {
    Widget? lb;
    switch (widget.type) {
      case ArchiveType.image:
        lb = ImageLightbox(docs: _items, initialIndex: index, onLoadMore: _loadMoreForLightbox);
        break;
      case ArchiveType.audio:
        lb = AudioLightbox(docs: _items, initialIndex: index, onLoadMore: _loadMoreForLightbox);
        break;
      case ArchiveType.video:
        lb = VideoLightbox(docs: _items, initialIndex: index, onLoadMore: _loadMoreForLightbox);
        break;
      case ArchiveType.news:
        final d = _items[index];
        context.push('/tu-lieu/chi-tiet/${d['id']}');
        return;
    }
    Navigator.of(context).push(MaterialPageRoute(fullscreenDialog: true, builder: (_) => lb!));
  }

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerProvider>();
    final desk = isDesk(context);
    final count = _total > 0 ? '${_fmt(_total)} mục' : (_loading ? 'Đang tải...' : 'Chưa có');
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: Stack(
        children: [
          DeskFrame(maxWidth: desk ? kDeskMax : double.infinity, child: CustomScrollView(
            controller: _scrollCtl,
            slivers: [
              if (!desk)
              SliverAppBar(
                pinned: true,
                backgroundColor: AppColors.bg,
                title: Text('Tư liệu'),
                centerTitle: true,
                leading: IconButton(tooltip: 'Quay lại', icon: Icon(Icons.arrow_back_ios_new_rounded, size: 20, color: AppColors.text), onPressed: () => goBack(context)),
              ),
              SliverPadding(
                padding: desk ? EdgeInsets.fromLTRB(deskPadOf(context).left, deskPadOf(context).top, deskPadOf(context).right, 0) : const EdgeInsets.fromLTRB(20, 8, 20, 16),
                sliver: SliverToBoxAdapter(child: desk
                  ? DeskHead(title: _cf.label, subtitle: count, eyebrow: 'Tư liệu')
                  : Container(
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(18),
                      gradient: LinearGradient(colors: [_cf.tint, Color.lerp(_cf.tint, Colors.black, 0.35)!], begin: Alignment.topLeft, end: Alignment.bottomRight),
                      boxShadow: [BoxShadow(color: _cf.tint.withValues(alpha: 0.3 * AppColors.shadowMul), blurRadius: 16, offset: const Offset(0, 6))],
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 56, height: 56,
                          decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(14)),
                          child: Icon(_cf.icon, color: Colors.white, size: 28),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(_cf.label, style: display(const TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: Colors.white))),
                              const SizedBox(height: 4),
                              Text(
                                count,
                                style: body(const TextStyle(fontSize: 13, color: Colors.white70)),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  )
                ),
              ),
              if (_loading && _items.isEmpty)
                SliverToBoxAdapter(child: Padding(padding: const EdgeInsets.symmetric(vertical: 60), child: Center(child: CircularProgressIndicator(color: AppColors.accent))))
              else if (_failed && _items.isEmpty)
                SliverToBoxAdapter(child: OfflineBlock(onRetry: () => _fetch(1)))
              else if (_items.isEmpty)
                SliverToBoxAdapter(child: EmptyBlock(icon: _cf.icon, title: 'Chưa có tư liệu nào'))
              else
                SliverPadding(padding: EdgeInsets.symmetric(horizontal: desk ? deskPadOf(context).left : 20), sliver: _content(desk)),
              SliverToBoxAdapter(child: Column(children: [
                if (_loadingMore) Padding(padding: const EdgeInsets.symmetric(vertical: 16), child: Center(child: CircularProgressIndicator(color: AppColors.accent, strokeWidth: 2))),
                SizedBox(height: player.currentSong != null ? 114 : 44),
              ])),
            ],
          )),
          if (player.currentSong != null)
            const Positioned(left: 0, right: 0, bottom: 8, child: MiniPlayer()),
        ],
      ),
    );
  }

  Widget _content(bool desk) {
    switch (widget.type) {
      case ArchiveType.image: return _imageGrid();
      case ArchiveType.audio: return desk ? _deskCards() : _audioList();
      case ArchiveType.video: return _videoGrid();
      case ArchiveType.news: return desk ? _deskCards() : _articleList();
    }
  }

  /// Desktop, bài viết + âm thanh: three or four cards a row (picture 16:10 on top,
  /// title, excerpt, người đăng) instead of full-width rows. Image and video
  /// are grids already.
  Widget _deskCards() {
    const gap = 24.0;
    final audio = widget.type == ArchiveType.audio;
    return SliverToBoxAdapter(child: LayoutBuilder(builder: (context, c) {
      final cols = c.maxWidth >= 1100 ? 4 : 3;
      final w = (c.maxWidth - (cols - 1) * gap) / cols;
      return Wrap(spacing: gap, runSpacing: 28, children: [
        for (var i = 0; i < _items.length; i++)
          SizedBox(width: w, child: _deskCard(_items[i], i, audio)),
      ]);
    }));
  }

  Widget _deskCard(dynamic d, int i, bool audio) {
    final thumb = d['thumbnail']?['url'];
    final excerpt = _plainExcerpt(d['content'], maxLen: 220);
    final author = d['uploader']?['username'];
    final Widget pic = thumb != null
        ? CachedNetworkImage(imageUrl: cdnImg(thumb.toString(), 640), fit: BoxFit.cover, errorWidget: (_, _, _) => Container(color: AppColors.surfaceLight))
        : Container(
            color: audio ? AppColors.accentSoft : AppColors.surfaceLight,
            child: Icon(audio ? Icons.graphic_eq : Icons.article, size: 40, color: audio ? AppColors.accentLight : AppColors.textMuted),
          );
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: () => _openLightbox(i),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: AspectRatio(
            aspectRatio: 16 / 10,
            child: Stack(fit: StackFit.expand, children: [
              pic,
              if (audio)
                Center(
                  child: Container(
                    width: 48, height: 48,
                    decoration: BoxDecoration(color: AppColors.accent, shape: BoxShape.circle),
                    child: const Icon(Icons.play_arrow, color: Colors.white, size: 28),
                  ),
                ),
            ]),
          ),
        ),
        const SizedBox(height: 10),
        Text(d['title'] ?? '', maxLines: 2, overflow: TextOverflow.ellipsis, style: body(TextStyle(fontSize: 16, height: 1.3, fontWeight: FontWeight.w800, color: AppColors.text))),
        if (excerpt.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(excerpt, maxLines: 2, overflow: TextOverflow.ellipsis, style: body(TextStyle(fontSize: 14, color: AppColors.textSecondary, height: 1.4))),
          ),
        if (author != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(author.toString(), maxLines: 1, overflow: TextOverflow.ellipsis, style: body(TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.textMuted))),
          ),
      ]),
    );
  }

  Widget _imageGrid() {
    return SliverGrid.builder(
      itemCount: _items.length,
      // Responsive: more columns on wider windows so each tile shrinks
      // instead of leaving wide gaps between rows.
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 220, crossAxisSpacing: 6, mainAxisSpacing: 6,
      ),
      itemBuilder: (ctx, i) {
        final d = _items[i];
        final thumb = d['thumbnail']?['url'];
        final title = (d['title'] ?? '').toString();
        return Semantics(
          button: true,
          image: true,
          label: title.isEmpty ? 'Ảnh tư liệu ${i + 1}' : 'Ảnh: $title',
          excludeSemantics: true,
          child: InkWell(
            onTap: () => _openLightbox(i),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: thumb != null
                  ? CachedNetworkImage(imageUrl: cdnImg((thumb).toString(), 640), fit: BoxFit.cover, errorWidget: (_, __, ___) => Container(color: AppColors.surfaceLight))
                  : Container(color: AppColors.surfaceLight, child: Icon(Icons.image, color: AppColors.textMuted)),
            ),
          ),
        );
      },
    );
  }

  Widget _audioList() {
    return SliverList.builder(
      itemCount: _items.length,
      itemBuilder: (_, i) {
        final d = _items[i];
        return InkWell(
          onTap: () => _openLightbox(i),
          child: Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: AppColors.surfaceLight,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppColors.border),
            ),
            child: Row(
              children: [
                Container(
                  width: 44, height: 44,
                  decoration: BoxDecoration(color: AppColors.accent, shape: BoxShape.circle),
                  child: const Icon(Icons.play_arrow, color: Colors.white),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(d['title'] ?? '', maxLines: 2, overflow: TextOverflow.ellipsis, style: body(TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: AppColors.text))),
                      if (d['uploader']?['username'] != null) Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(d['uploader']['username'], style: body(TextStyle(fontSize: 13, color: AppColors.textMuted))),
                      ),
                    ],
                  ),
                ),
                Icon(Icons.graphic_eq, size: 20, color: AppColors.textMuted),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _videoGrid() {
    return SliverGrid.builder(
      itemCount: _items.length,
      // Responsive: video tiles around 280px wide max so we get 2 cols on
      // mobile but 4-5 cols on a desktop window without huge whitespace.
      // Taller tiles at large text so 2-line titles (14pt) aren't clipped.
      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 320, crossAxisSpacing: 10, mainAxisSpacing: 14,
        childAspectRatio: 1.05 / MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.6),
      ),
      itemBuilder: (ctx, i) {
        final d = _items[i];
        final thumb = d['thumbnail']?['url'];
        final videoUrl = d['file']?['video_url'];
        return InkWell(
          onTap: () => _openLightbox(i),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: AspectRatio(
                  aspectRatio: 16 / 9,
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: thumb != null
                            ? CachedNetworkImage(imageUrl: cdnImg((thumb).toString(), 640), fit: BoxFit.cover, errorWidget: (_, __, ___) => Container(color: AppColors.surfaceLight))
                            : (videoUrl != null
                                ? VideoPoster(videoUrl: videoUrl)
                                : Container(color: AppColors.surfaceLight, child: Icon(Icons.movie, color: AppColors.textMuted))),
                      ),
                      Center(
                        child: Container(
                          width: 40, height: 40,
                          decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.6), shape: BoxShape.circle),
                          child: const Icon(Icons.play_arrow, color: Colors.white, size: 24),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: Text(d['title'] ?? '', maxLines: 2, overflow: TextOverflow.ellipsis, style: body(TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.text, height: 1.35))),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _articleList() {
    return SliverList.builder(
      itemCount: _items.length,
      itemBuilder: (_, i) {
        final d = _items[i];
        final excerpt = _plainExcerpt(d['content']);
        final thumb = d['thumbnail']?['url'];
        return InkWell(
          onTap: () => _openLightbox(i),
          child: Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: AppColors.surfaceLight, borderRadius: BorderRadius.circular(10)),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: thumb != null
                      ? CachedNetworkImage(imageUrl: cdnImg((thumb).toString(), 180), width: 72, height: 72, fit: BoxFit.cover)
                      : Container(width: 72, height: 72, color: AppColors.surface, child: Icon(Icons.article, color: AppColors.textMuted)),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(d['title'] ?? '', maxLines: 2, overflow: TextOverflow.ellipsis, style: body(TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.text))),
                      if (excerpt.isNotEmpty) Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(excerpt, maxLines: 2, overflow: TextOverflow.ellipsis, style: body(TextStyle(fontSize: 14, color: AppColors.textSecondary, height: 1.4))),
                      ),
                      if (d['uploader']?['username'] != null) Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(d['uploader']['username'], style: body(TextStyle(fontSize: 13, color: AppColors.textMuted))),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
