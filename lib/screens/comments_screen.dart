import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import '../constants/theme.dart';
import 'package:provider/provider.dart';
import '../services/api.dart';
import '../services/auth.dart';
import '../widgets/comment_actions.dart' show requestBadge, RequestHandIcon;
import '../widgets/song_row.dart' show playOrOpen;
import '../widgets/top_members_rail.dart';
import '../widgets/ui.dart';
import '../main.dart' show TabReselect;
import '../widgets/focus_tap.dart';

const _objFields = '''
          __typename
          ... on Song { id title slug sticky_comment thumbnail { url } file { audio_url } }
          ... on Folk { id title slug thumbnail { url } file { audio_url } }
          ... on Instrumental { id title slug thumbnail { url } file { audio_url } }
          ... on Poem { id title slug thumbnail { url } file { audio_url } }
          ... on Karaoke { id title slug thumbnail { url } file { audio_url } }
          ... on Artist { id title slug avatar { url } }
          ... on Composer { id title slug avatar { url } }
          ... on Poet { id title slug avatar { url } }
          ... on Recomposer { id title slug avatar { url } }
          ... on Sheet { id title slug }
          ... on Document { id title slug thumbnail { url } }
          ... on Discussion { id title slug sticky_comment }
          ... on Playlist { id title slug thumbnail { url } }
          ... on Page { id title slug sticky_comment }
          ... on Upload { id title slug status result user_id }
          ... on Ticket { id title slug }
          ... on Role { id name slug alias }''';

/// No paginatorInfo on purpose: without it Lighthouse skips the COUNT(*)
/// over the whole comment table (about half the time of a cache miss).
/// A full page means there may be more.
const _latestPage = 20;
const _latestQuery = '''query(\$page: Int, \$where: WhereConditions) {
    latestComments(first: $_latestPage, orderBy: [{column: "created_at", order: DESC}], page: \$page, where: \$where) {
      data { id content likes created_at is_request request_status processRequestUser { username } is_featured user { id username avatar { url } } object { $_objFields } }
    }
  }''';

/// Every cảm nhận hay, most-loved first, [_featuredPage] at a time.
const _featuredPage = 20;
const _featuredQuery = r'query($n: Int, $o: Int) { featuredComments(limit: $n, ordered: true, offset: $o) { id snippet likes created_at user_id username user_avatar song_id song_title song_slug song_image audio_url file_type } }';

const _fileTypes = {'Song': 'song', 'Folk': 'folk', 'Instrumental': 'instrumental', 'Poem': 'poem', 'Karaoke': 'karaoke'};

String _stripHtml(String? html) {
  if (html == null || html.isEmpty) return '';
  return html
      .replaceAll(RegExp(r'<br\s*/?>|</p>', caseSensitive: false), '\n')
      .replaceAll(RegExp(r'<[^>]+>'), '')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&')
      .replaceAll('&gt;', '>')
      .replaceAll('&lt;', '<')
      .replaceAll('&quot;', '"')
      .replaceAll(RegExp(r'[ \t]+'), ' ')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .trim();
}

/// Bình luận route (desktop sidebar link and old deep links). On phones the
/// same feed lives in the Cộng đồng tab.
class CommentsScreen extends StatelessWidget {
  const CommentsScreen({super.key});
  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: AppColors.bg,
        body: const SafeArea(bottom: false, child: CommentsFeed(showTitle: true)),
      );
}

/// "Cảm nhận" feed: Nổi bật (featuredComments), Mới nhất (comments that are
/// not requests) and Yêu cầu bổ sung (is_request = 1), split by the API's
/// own flag so requests to BQT no longer bury listener stories.
class CommentsFeed extends StatefulWidget {
  final bool showTitle;
  /// Desktop Cộng đồng: members move to the page's side column and
  /// "Yêu cầu bổ sung" (work for BQT) shows only to who can handle it.
  final bool desktop;
  const CommentsFeed({super.key, this.showTitle = false, this.desktop = false});
  @override
  State<CommentsFeed> createState() => _CommentsFeedState();
}

class _CommentsFeedState extends State<CommentsFeed> {
  static const _filters = ['Nổi bật', 'Mới nhất', 'Yêu cầu bổ sung'];
  // Chip order on screen: what members wrote this week comes first; the
  // all-time featured essays are one tap away.
  static const _chipOrder = [1, 0, 2];
  final _scrollCtl = ScrollController();
  int _filter = 1;
  List<Map<String, dynamic>> _items = [];
  int _page = 1;
  int _lastPage = 1;
  bool _loading = true;
  bool _loadingMore = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _scrollCtl.addListener(_onScroll);
    TabReselect.tick.addListener(_onReselect);
    _fetch(1);
  }

  void _onReselect() {
    // Only the Cộng đồng pane on screen (IndexedStack mutes hidden ones).
    if (TabReselect.tick.value.$1 == 2 && _scrollCtl.hasClients && TickerMode.valuesOf(context).enabled) {
      _scrollCtl.animateTo(0, duration: const Duration(milliseconds: 400), curve: Curves.easeOutCubic);
    }
  }

  @override
  void dispose() {
    TabReselect.tick.removeListener(_onReselect);
    _scrollCtl.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_loadingMore || _loading || _page >= _lastPage) return;
    if (_scrollCtl.position.pixels > _scrollCtl.position.maxScrollExtent - 600) _fetch(_page + 1);
  }

  int _gen = 0;

  /// [chain] counts automatic follow-up loads: the client-side filter can
  /// leave a page (nearly) empty, so we pull a few more pages until there's
  /// enough to read instead of showing "Chưa có bình luận".
  static const _minVisible = 8, _maxChain = 3;

  Future<void> _fetch(int page, {int chain = 0}) async {
    final filter = _filter;
    // A page-1 load (filter change, pull-to-refresh) supersedes any
    // load-more still in flight, so old pages can't be appended to it.
    if (page == 1) _gen++;
    final gen = _gen;
    int newPage = page, newLast = 1;
    setState(() {
      _failed = false;
      if (page == 1) {
        _loading = true;
      } else {
        _loadingMore = true;
      }
    });
    try {
      List<Map<String, dynamic>> list;
      if (filter == 0) {
        final d = await ApiClient.query(_featuredQuery, {'n': _featuredPage, 'o': (page - 1) * _featuredPage});
        list = ((d['featuredComments'] ?? []) as List).whereType<Map>().map((c) {
          final m = Map<String, dynamic>.from(c);
          return <String, dynamic>{
            'id': m['id'],
            'text': m['snippet'],
            'likes': m['likes'],
            'created_at': m['created_at'],
            'user': {'id': m['user_id'], 'username': m['username'], 'avatar': {'url': m['user_avatar']}},
            'object': {
              '__typename': 'Song',
              'id': m['song_id'],
              'title': m['song_title'],
              'slug': m['song_slug'],
              'file_type': m['file_type'] ?? 'song',
              if (m['song_image'] != null) 'thumbnail': {'url': m['song_image']},
              if (m['audio_url'] != null) 'file': {'audio_url': m['audio_url']},
            },
          };
        }).toList();
        newPage = page;
        // No total from the API: a full page means there may be more.
        newLast = list.length < _featuredPage ? page : page + 1;
      } else {
        // "Mới nhất" is every new comment, requests included (tagged in the
        // row); "Yêu cầu bổ sung" is the requests alone.
        final d = await ApiClient.query(_latestQuery, {
          'page': page,
          if (filter == 2) 'where': {'AND': [{'column': 'is_request', 'value': 1}]},
        });
        final raw = (d['latestComments']?['data'] ?? []) as List;
        list = raw.whereType<Map>().map((e) {
          final m = Map<String, dynamic>.from(e);
          m['text'] = _stripHtml(m['content']?.toString());
          return m;
        }).where((m) => (m['text'] as String).isNotEmpty).toList();
        newPage = page;
        newLast = raw.length < _latestPage ? page : page + 1;
      }
      // A late answer for a filter the user already left must not touch
      // the paging of the one on screen.
      if (!mounted || filter != _filter || gen != _gen) return;
      setState(() {
        _page = newPage;
        _lastPage = newLast;
        if (page == 1) {
          _items = list;
        } else {
          _items.addAll(list);
        }
        _loading = false;
        _loadingMore = false;
      });
      final added = page == 1 ? _items.length : list.length;
      if (filter != 0 && added < _minVisible && newPage < newLast && chain < _maxChain) {
        _fetch(newPage + 1, chain: chain + 1);
      }
    } catch (_) {
      if (mounted && filter == _filter && gen == _gen) setState(() { _loading = false; _loadingMore = false; _failed = _items.isEmpty; });
    }
  }

  void _openObject(Map<String, dynamic> obj, {String? commentId}) {
    final tn = obj['__typename']?.toString();
    final id = obj['id']?.toString();
    final slug = obj['slug']?.toString();
    if (id == null) return;
    if (_fileTypes.containsKey(tn)) {
      // From a comment: land on the song's comments, that comment lit up.
      context.push(commentId != null ? '/song/$id?binh-luan=1' : '/song/$id', extra: {
        ...obj,
        'file_type': obj['file_type'] ?? _fileTypes[tn],
        'highlightCommentId': ?commentId,
      });
      return;
    }
    if (tn == 'Upload') {
      final r = context.read<AuthProvider>().uploadRoute(obj);
      if (r != null) context.push(r.path, extra: r.extra);
      return;
    }
    switch (tn) {
      case 'Artist': context.push('/nghe-si/$slug'); break;
      case 'Composer': context.push('/nhac-si/$slug'); break;
      case 'Poet': context.push('/nha-tho/$slug'); break;
      case 'Recomposer': context.push('/soan-gia/$slug'); break;
      case 'Document': context.push('/tu-lieu/chi-tiet/$id'); break;
      case 'Sheet': context.push('/sheet/$id'); break;
      case 'Discussion': context.push('/thao-luan/$id'); break;
      case 'Playlist': context.push('/playlist/$id'); break;
      case 'Page': context.push('/p/$slug'); break;
      case 'Ticket': context.push('/ho-tro/$id'); break;
      case 'Role': launchUrl(Uri.parse('$siteUrl/nhom/${obj['alias'] ?? slug}'), mode: LaunchMode.externalApplication); break;
    }
  }

  List<int> get _chips => widget.desktop && !context.read<AuthProvider>().hasPermission('manage_comment') ? _chipOrder.where((f) => f != 2).toList() : _chipOrder;

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      color: AppColors.accent,
      onRefresh: () => _fetch(1),
      child: CustomScrollView(
        controller: _scrollCtl,
        slivers: [
          if (widget.showTitle) const SliverToBoxAdapter(child: Padding(padding: EdgeInsets.only(bottom: 14), child: PageTitle('Bình luận'))),
          // Moved here from the home page: who keeps the archive going.
          if (!widget.showTitle && !widget.desktop) const SliverToBoxAdapter(child: TopMembersRail()),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(top: 14, bottom: 6),
              child: ChipStrip(
                labels: [for (final f in _chips) _filters[f]],
                selected: _chips.indexOf(_filter),
                onSelect: (i) {
                  setState(() {
                    _filter = _chips[i];
                    _items = [];
                  });
                  _fetch(1);
                },
              ),
            ),
          ),
          if ((_loading || _loadingMore) && _items.isEmpty)
            SliverList(delegate: SliverChildBuilderDelegate((_, __) => const _CommentSkeleton(), childCount: 5))
          else if (_failed)
            SliverToBoxAdapter(child: EmptyBlock(icon: Icons.wifi_off_rounded, title: 'Chưa tải được bình luận', message: 'Kiểm tra kết nối mạng rồi thử lại.', action: 'Tải lại', onAction: () => _fetch(1)))
          else if (_items.isEmpty && _filter != 0 && _page < _lastPage)
            // Only filtered-out pages so far — there is more further back.
            SliverToBoxAdapter(child: EmptyBlock(icon: Icons.chat_bubble_outline_rounded, title: 'Chưa có cảm nhận mới', message: 'Các bình luận gần đây chủ yếu là câu ngắn. Xem thêm bình luận cũ hơn?', action: 'Xem thêm', onAction: () => _fetch(_page + 1)))
          else if (_items.isEmpty)
            const SliverToBoxAdapter(child: EmptyBlock(icon: Icons.chat_bubble_outline_rounded, title: 'Chưa có bình luận', message: 'Cảm nhận mới của cộng đồng sẽ hiện ở đây.'))
          else
            SliverList(
              delegate: SliverChildBuilderDelegate(
                (ctx, i) {
                  if (i.isOdd) return Divider(height: 1, indent: 20, endIndent: 20, color: AppColors.border);
                  return CommentTile(comment: _items[i ~/ 2], onOpenObject: _openObject);
                },
                childCount: _items.length * 2 - 1,
              ),
            ),
          SliverToBoxAdapter(
            child: _loadingMore
                ? Padding(padding: const EdgeInsets.all(20), child: Center(child: CircularProgressIndicator(color: AppColors.accent, strokeWidth: 2)))
                : const SizedBox(height: 24),
          ),
        ],
      ),
    );
  }
}

class _CommentSkeleton extends StatelessWidget {
  const _CommentSkeleton();
  @override
  Widget build(BuildContext context) => const Padding(
        padding: EdgeInsets.fromLTRB(20, 16, 20, 16),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Skeleton(width: 40, height: 40, radius: 20),
          SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              FractionallySizedBox(widthFactor: 0.4, child: Skeleton(height: 13)),
              SizedBox(height: 10),
              Skeleton(height: 12),
              SizedBox(height: 6),
              FractionallySizedBox(widthFactor: 0.8, child: Skeleton(height: 12)),
              SizedBox(height: 12),
              Skeleton(height: 48, radius: 12),
            ]),
          ),
        ]),
      );
}

/// One comment: avatar, name, time, text, the song/page it belongs to (tap
/// to open, play button for songs) and the like count.
class CommentTile extends StatelessWidget {
  final Map<String, dynamic> comment;
  /// Opens what the comment is on; [commentId] set = jump to that comment.
  final void Function(Map<String, dynamic> obj, {String? commentId}) onOpenObject;
  final EdgeInsets padding;
  /// Clamp the text to this many lines (the home page grid); null = up to 320 chars.
  final int? maxLines;
  const CommentTile({super.key, required this.comment, required this.onOpenObject, this.padding = const EdgeInsets.fromLTRB(20, 16, 20, 14), this.maxLines});

  @override
  Widget build(BuildContext context) {
    final user = comment['user'] as Map?;
    final obj = comment['object'] is Map ? Map<String, dynamic>.from(comment['object']) : null;
    final text = (comment['text'] ?? '').toString();
    final tn = obj?['__typename']?.toString();
    final isSong = _fileTypes.containsKey(tn);
    final img = (obj?['thumbnail']?['url'] ?? obj?['avatar']?['url'])?.toString();
    final likes = comment['likes'] is num ? (comment['likes'] as num).toInt() : 0;
    final name = (user?['username'] ?? '').toString();
    final userId = user?['id']?.toString();
    void openUser() => context.push('/user/$userId');
    final canOpen = obj != null && (tn != 'Upload' || context.read<AuthProvider>().uploadRoute(obj) != null);
    // Its song/topic/page is pinned (sticky_comment = 1): latestComments
    // lists that one first. Only the latest-comments query asks for the flag.
    final pinned = '${obj?['sticky_comment']}' == '1';

    return InkWell(
      // The whole tile opens the song/page at this comment.
      onTap: canOpen ? () { HapticFeedback.selectionClick(); onOpenObject(obj, commentId: comment['id']?.toString()); } : null,
      child: Padding(
      padding: padding,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            button: userId != null,
            label: userId != null ? 'Trang của $name' : null,
            excludeSemantics: userId != null,
            child: FocusTap(
              onTap: userId != null ? openUser : null,
              child: UserAvatar(url: user?['avatar']?['url']?.toString(), name: name, size: 40),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Flexible(child: FocusTap(
                    onTap: userId != null ? openUser : null,
                    child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: body(TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: AppColors.text))),
                  )),
                  if (requestBadge(comment) case final b?) ...[
                    const SizedBox(width: 6),
                    // Status of the request (canvas Desktop_CongDong_BinhLuan, 18/11):
                    // grey "Yêu cầu" until handled, then the outcome in its colour.
                    Builder(builder: (ctx) {
                      final pending = comment['request_status'] == null;
                      final who = comment['processRequestUser']?['username'];
                      final fg = pending ? AppColors.textSecondary : Color.lerp(b.color, AppColors.text, 0.35)!; // deeper, for small text
                      return Tooltip(
                        message: !pending && who != null ? '${b.label} bởi $who' : b.label,
                        triggerMode: MediaQuery.sizeOf(ctx).width < 900 ? TooltipTriggerMode.tap : null,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
                          decoration: BoxDecoration(color: pending ? AppColors.surface : b.color.withValues(alpha: 0.13), borderRadius: BorderRadius.circular(8)),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            if (!pending) ...[RequestHandIcon(size: 11, color: fg), const SizedBox(width: 4)],
                            Text(b.label, style: body(TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: fg))),
                          ]),
                        ),
                      );
                    }),
                  ],
                  if (pinned) ...[
                    const SizedBox(width: 6),
                    // canvas Desktop_CongDong_BinhLuan (21/11): "Đã ghim" in the accent colour.
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
                      decoration: BoxDecoration(color: AppColors.accent.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(6)),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(Icons.push_pin_rounded, size: 12, color: AppColors.accentFg),
                        const SizedBox(width: 4),
                        Text('Đã ghim', style: body(TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: AppColors.accentFg))),
                      ]),
                    ),
                  ],
                  const SizedBox(width: 8),
                  Text(timeago(comment['created_at']?.toString()), style: body(TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.textMuted))),
                ]),
                const SizedBox(height: 4),
                Text(text.length > 320 ? '${text.substring(0, 320)}…' : text, maxLines: maxLines, overflow: maxLines != null ? TextOverflow.ellipsis : null, style: body(TextStyle(fontSize: 15, height: 1.55, fontWeight: FontWeight.w500, color: AppColors.text))),
                if (obj != null) ...[
                  const SizedBox(height: 10),
                  Material(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(12),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: canOpen ? () {
                        HapticFeedback.selectionClick();
                        onOpenObject(obj);
                      } : null,
                      child: Padding(
                        padding: const EdgeInsets.all(8),
                        child: Row(children: [
                          if (img != null) NetImage(url: img, width: 34, height: 34, radius: 8),
                          if (img != null) const SizedBox(width: 10),
                          Expanded(child: Text((obj['title'] ?? obj['name'] ?? '').toString(), maxLines: 1, overflow: TextOverflow.ellipsis, style: body(TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: AppColors.text)))),
                          if (isSong && obj['file']?['audio_url'] != null)
                            IconButton(
                              tooltip: 'Nghe',
                              visualDensity: VisualDensity.compact,
                              icon: Icon(Icons.play_circle_fill_rounded, color: AppColors.accentLight, size: 30),
                              onPressed: () => playOrOpen(context, {...obj, 'file_type': obj['file_type'] ?? _fileTypes[tn]}, [], 'Cộng đồng'),
                            )
                          else if (canOpen)
                            Icon(Icons.chevron_right_rounded, color: AppColors.textMuted),
                        ]),
                      ),
                    ),
                  ),
                ],
                if (likes > 0) ...[
                  const SizedBox(height: 8),
                  Row(children: [
                    Icon(Icons.favorite_border_rounded, size: 16, color: AppColors.textMuted),
                    const SizedBox(width: 5),
                    Text('$likes', style: body(TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.textMuted))),
                  ]),
                ],
              ],
            ),
          ),
        ],
      ),
      ),
    );
  }
}

