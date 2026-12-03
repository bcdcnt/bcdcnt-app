import 'dart:math' as math;
import 'dart:ui' as ui;
import '../services/imgcdn.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:provider/provider.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_html/flutter_html.dart';
import '../services/share.dart';
import '../widgets/desktop_page.dart' show deskInset;
import '../widgets/share_card.dart';
import '../constants/theme.dart';
import '../widgets/ui.dart';
import '../widgets/lyrics_text.dart';
import '../widgets/synced_video.dart';
import '../services/offline_store.dart';
import '../services/api.dart';
import '../services/auth.dart';
import '../services/friendly_error.dart';
import '../services/activity.dart';
import '../services/player.dart';
import 'package:url_launcher/url_launcher.dart';
import '../widgets/song_row.dart';
import '../widgets/song_info_sheet.dart';
import '../widgets/mini_player.dart';
import '../widgets/action_menu.dart';
import '../widgets/song_admin_actions.dart';
import '../widgets/desktop_player_bar.dart' show desktopPanelTab;
import '../widgets/desktop_shell.dart' show desktopPanelOpen;
import '../widgets/comment_section.dart';
import '../widgets/sheet_lightbox.dart';
import '../widgets/playlist_dialog.dart';
import '../widgets/shimmer.dart';
import '../widgets/timed_lyrics.dart';
import '../widgets/section_header.dart';
import '../widgets/file_history_dialog.dart';
import '../widgets/lyric_history_dialog.dart';

class SongDetailScreen extends StatefulWidget {
  final String songId;
  final String fileType;
  final Map<String, dynamic>? initialSong;
  /// Optional comment id to deep-link to. CommentSection paginates
  /// until it surfaces, then scrolls + flashes a highlight on it.
  final String? highlightCommentId;
  /// Open scrolled to the comment box ("Góp tay": write what you know).
  final bool scrollToComments;
  /// False when the page is re-opened by a tab switch: no autoplay.
  final bool autoplay;
  const SongDetailScreen({super.key, required this.songId, this.fileType = 'song', this.initialSong, this.highlightCommentId, this.scrollToComments = false, this.autoplay = true});

  @override
  State<SongDetailScreen> createState() => _SongDetailScreenState();
}

class _SongDetailScreenState extends State<SongDetailScreen> {
  Map<String, dynamic>? _song;
  List<dynamic> _suggestions = [];
  List<dynamic> _sameSheet = [];
  List<dynamic> _artistSongs = [];
  List<dynamic> _composerSongs = [];
  List<dynamic> _lyricEditors = [];
  List<String> _sheetImages = [];
  /// Per-image credit caption (e.g. "Bản nhạc: ten-user"). Aligned 1:1 with
  /// [_sheetImages] — empty string means "no credit available".
  List<String?> _sheetCaptions = [];
  bool _isLoved = false;
  // Real number of likes (paginatorInfo.total): the list itself stops at 100.
  int _loveTotal = 0;
  int _shareTotal = 0;
  bool _loveBusy = false;
  bool _loading = true;
  // Drives the sticky-title appbar — flips to true once the user has
  // scrolled past the hero so the appbar can swap "CHI TIẾT" for the
  // song title. Listened on the main scroll controller.
  bool _showStickyTitle = false;
  final ScrollController _scrollCtl = ScrollController();
  bool _descExpanded = false;
  bool _storyExpanded = false;
  // Best long comment, shown as the song's story while it has none.
  Map<String, dynamic>? _memberStory;
  bool _lyricsExpanded = false;
  bool _sameSheetExpanded = false;
  bool _karaokeExpanded = false;

  @override
  void initState() {
    super.initState();
    _song = widget.initialSong != null ? Map<String, dynamic>.from(widget.initialSong!) : null;
    _scrollCtl.addListener(_onScroll);
    _fetch();
  }

  @override
  void dispose() {
    _scrollCtl.removeListener(_onScroll);
    _scrollCtl.dispose();
    super.dispose();
  }

  /// True khi bài hiện tại là video và đã có URL video để phát.
  bool get _isVideoSong =>
      _song?['play_type']?.toString() == 'video' &&
      (_song?['file']?['video_url']?.toString().isNotEmpty ?? false);

  void _onScroll() {
    // Hero is ~280-380px tall on desktop / square on mobile. Flip the
    // sticky title once the hero is roughly half-scrolled out so the
    // header doesn't fight with the inline song title.
    final shouldShow = _scrollCtl.offset > 220;
    if (shouldShow != _showStickyTitle) {
      setState(() => _showStickyTitle = shouldShow);
    }
  }

  /// Same id *and* kind: folk #3256 and tân nhạc #3256 are different songs.
  bool _isThisSong(Map? current) =>
      current != null && current['id']?.toString() == widget.songId && songKind(current) == _resolvedType;

  String get _resolvedType {
    // Priority: fetched song > navigation extras > widget default. The
    // fetched value is authoritative once data lands, so the UI matches
    // what the API returned even if extras were missing/stale.
    // `file_type` straight from the API is "audio"/"video", not a kind —
    // skip such values instead of letting them hide the next candidate.
    const kinds = ['song', 'folk', 'instrumental', 'poem', 'karaoke'];
    for (final c in [_song?['file_type'], widget.initialSong?['file_type'], widget.initialSong?['__typename']?.toString().toLowerCase(), widget.fileType]) {
      if (kinds.contains(c?.toString())) return c.toString();
    }
    return 'song';
  }

  /// Build the per-type GraphQL query for a song detail. Returned tuple
  /// is (queryString, dataKey).
  (String, String) _queryForType(String type) {
    String query; String dataKey;
    switch (type) {
        case 'folk':
          dataKey = 'folk';
          query = r'''query($id: ID!) { folk(id: $id) {
            id title subtitle slug content description views downloads shares file_type play_type record_year empty_file created_at
            thumbnail { id url caption }
            imageCreditor { id username }
            file { id is_hq bitrate source audio_url video_url duration created_at user { id username avatar { url } } }
            uploader { id username avatar { url } }
            accompaniment_instrument accompanists(first: 20) { data { id title slug avatar { url } } }
            uploads(orderBy: [{column: "id", order: DESC}], where: {AND: [{column: "status", value: "approved"}]}) { id file { id audio_url is_hq created_at user { id username avatar { url } } } }
            sheet { id slug title year lyric_type content description }
            composers(first: 20) { data { id slug title avatar { url } } }
            recomposers(first: 20) { data { id slug title avatar { url } } }
            fcats(first: 10) { data { id slug title } }
            melodies(first: 10) { data { id slug title } }
            tags { id name slug }
            artists(first: 100) { data { id title slug avatar { url } } }
            loves(first: 100) { data { user_id user { id username avatar { url } } } paginatorInfo { total } }
          } }''';
          break;
        case 'instrumental':
          dataKey = 'instrumental';
          query = r'''query($id: ID!) { instrumental(id: $id) {
            id title subtitle slug content description views downloads shares file_type play_type record_year empty_file created_at
            thumbnail { id url caption }
            imageCreditor { id username }
            file { id is_hq bitrate source audio_url video_url duration created_at user { id username avatar { url } } }
            uploader { id username avatar { url } }
            accompaniment_instrument accompanists(first: 20) { data { id title slug avatar { url } } }
            uploads(orderBy: [{column: "id", order: DESC}], where: {AND: [{column: "status", value: "approved"}]}) { id file { id audio_url is_hq created_at user { id username avatar { url } } } }
            sheet { id slug title year lyric_type content description composers(first: 20) { data { id slug title avatar { url } } } }
            composers(first: 20) { data { id slug title avatar { url } } }
            tags { id name slug }
            artists(first: 100) { data { id title slug avatar { url } } }
            loves(first: 100) { data { user_id user { id username avatar { url } } } paginatorInfo { total } }
          } }''';
          break;
        case 'poem':
          dataKey = 'poem';
          query = r'''query($id: ID!) { poem(id: $id) {
            id title subtitle slug content description views downloads shares file_type play_type record_year empty_file created_at
            thumbnail { id url caption }
            imageCreditor { id username }
            file { id is_hq bitrate source audio_url video_url duration created_at user { id username avatar { url } } }
            uploader { id username avatar { url } }
            accompaniment_instrument accompanists(first: 20) { data { id title slug avatar { url } } }
            sheet { id slug title year lyric_type content description }
            poets(first: 20) { data { id slug title avatar { url } } }
            tags { id name slug }
            artists(first: 100) { data { id title slug avatar { url } } }
            loves(first: 100) { data { user_id user { id username avatar { url } } } paginatorInfo { total } }
          } }''';
          break;
        case 'karaoke':
          dataKey = 'karaoke';
          query = r'''query($id: ID!) { karaoke(id: $id) {
            id title subtitle slug content description views downloads shares file_type play_type record_year empty_file created_at
            thumbnail { id url caption }
            imageCreditor { id username }
            file { id is_hq bitrate source audio_url video_url duration created_at user { id username avatar { url } } }
            uploader { id username avatar { url } }
            accompaniment_instrument accompanists(first: 20) { data { id title slug avatar { url } } }
            sheet { id slug title year lyric_type content description tags { id name slug } composers(first: 20) { data { id slug title avatar { url } } } poets(first: 20) { data { id slug title avatar { url } } } }
            song { id slug title }
            users(first: 100) { data { id username avatar { url } } }
            loves(first: 100) { data { user_id user { id username avatar { url } } } paginatorInfo { total } }
          } }''';
          break;
        default:
          dataKey = 'song';
          query = r'''query($id: ID!) { song(id: $id) {
            id title subtitle slug content description views downloads shares file_type play_type record_year empty_file created_at
            thumbnail { id url caption }
            imageCreditor { id username }
            file { id is_hq bitrate source audio_url video_url duration created_at user { id username avatar { url } } }
            uploader { id username avatar { url } }
            accompaniment_instrument accompanists(first: 20) { data { id title slug avatar { url } } }
            uploads(orderBy: [{column: "id", order: DESC}], where: {AND: [{column: "status", value: "approved"}]}) { id file { id audio_url is_hq created_at user { id username avatar { url } } } }
            sheet { id slug title year lyric_type content description tags { id name slug } composers(first: 20) { data { id slug title avatar { url } } } poets(first: 20) { data { id slug title avatar { url } } } }
            artists(first: 100) { data { id title slug avatar { url } } }
            loves(first: 100) { data { user_id user { id username avatar { url } } } paginatorInfo { total } }
          } }''';
    }
    return (query, dataKey);
  }

  /// [fresh]: reload after a CTV edit — authed POST (skips the CDN cache),
  /// no autoplay, no extra view log.
  Future<void> _fetch({bool fresh = false}) async {
    try {
      final type = _resolvedType;
      // IDs are NOT unique across song/folk/instrumental/poem/karaoke
      // tables — falling through to other types when one returns null
      // would silently load the wrong record. Trust the preferred type
      // strictly; fix the upstream extras instead.
      final pair = _queryForType(type);
      final data = fresh
          ? await context.read<AuthProvider>().authedQuery(pair.$1, {'id': widget.songId})
          : await ApiClient.query(pair.$1, {'id': widget.songId});
      if (!mounted) return;
      final raw = data[pair.$2];
      Map<String, dynamic>? s = raw == null ? null : Map<String, dynamic>.from(raw as Map);
      if (s != null) {
        final auth = context.read<AuthProvider>();
        final userId = auth.user?['id'];
        final loves = s['loves']?['data'] ?? [];
        // Normalize: copy type-specific fields into sheet/artists shape used by render
        final normalized = Map<String, dynamic>.from(s);
        normalized['file_type'] = type;
        // Ensure sheet has the meta fields render expects
        final sheet = normalized['sheet'] != null ? Map<String, dynamic>.from(normalized['sheet'] as Map) : <String, dynamic>{};
        // For folk/instrumental/poem, composers/poets/tags live at root level
        // Newer instrumentals keep their composers on the sheet only (the
        // root list is empty); older ones the other way round.
        if (normalized['composers'] != null && ((sheet['composers']?['data'] ?? []) as List).isEmpty) sheet['composers'] = normalized['composers'];
        if (normalized['poets'] != null && sheet['poets'] == null) sheet['poets'] = normalized['poets'];
        if (normalized['tags'] != null && sheet['tags'] == null) {
          // Folk/Instrumental/Poem return `tags` as a plain list at root.
          // Karaoke/Song nest it under sheet (already handled). Both shapes
          // are normalised into a List on sheet['tags'].
          final t = normalized['tags'];
          sheet['tags'] = t is List ? t : (t is Map ? (t['data'] ?? []) : []);
        }
        if (normalized['recomposers'] != null) sheet['recomposers'] = normalized['recomposers'];
        if (normalized['fcats'] != null) sheet['fcats'] = normalized['fcats'];
        if (normalized['melodies'] != null) sheet['melodies'] = normalized['melodies'];
        normalized['sheet'] = sheet;
        // Karaoke: convert users -> artists shape so existing render shows performers
        if (type == 'karaoke' && normalized['users']?['data'] != null && (normalized['artists']?['data'] ?? []).isEmpty) {
          normalized['artists'] = {
            'data': ((normalized['users']['data']) as List).map((u) => {
              'id': u['id'], 'title': u['username'], 'slug': u['username'], 'avatar': u['avatar'],
            }).toList(),
          };
        }
        if (widget.scrollToComments && !fresh) {
          Future.delayed(const Duration(milliseconds: 700), () {
            final ctx = _commentsKey.currentContext;
            if (ctx != null && ctx.mounted) Scrollable.ensureVisible(ctx, duration: const Duration(milliseconds: 600), curve: Curves.easeOutCubic);
          });
        }
        final loveList = loves as List;
        final loveTotal = ((s['loves']?['paginatorInfo']?['total'] ?? loveList.length) as num).toInt();
        final lovedInList = userId != null && loveList.any((l) => l['user_id'].toString() == userId.toString());
        setState(() {
          _song = normalized;
          _loveTotal = loveTotal;
          _shareTotal = (s['shares'] as num?)?.toInt() ?? 0;
          if (userId != null) _isLoved = lovedInList;
        });
        // The list holds only the first 100 likes: past that, ask directly
        // whether this listener is one of them.
        if (userId != null && !lovedInList && loveTotal > loveList.length) _fetchMyLove(type, userId);

        final sheetId = sheet['id'];
        if (sheetId != null) {
          _fetchSameSheet(sheetId);
          _fetchSheetImages(sheetId, sheet['content']);
        }

        // These lists append, so a CTV reload (fresh) leaves them as they are.
        if (!fresh) {
          if (_plainEmpty(normalized['description']) && _plainEmpty(sheet['description'])) _fetchMemberStory(type);
          // Karaoke "artists" are members (user ids), not artists: looking
          // them up with artistByID would show some other artist's songs.
          if (type != 'karaoke') {
            final artists = (normalized['artists']?['data'] ?? []) as List;
            for (final a in artists) {
              if (a['id'] != null) _fetchArtistSongs(a['id']);
            }
          }

          final composers = (sheet['composers']?['data'] ?? []) as List;
          for (final c in composers) {
            _fetchComposerSongs(c['id']);
          }

          _fetchLyricEditors(type);
        }
      }
      if (!fresh) _fetchSuggestions();

      // Log view activity — mirrors web's SongDetailClient. Uses the
      // resolved type so folk/karaoke/etc. log to the right object_type.
      if (fresh) return;
      logActivity(context.read<AuthProvider>(), 'view', _resolvedType, _song?['id']);

      // Auto-play on detail visit. Source is read from the route's extra
      // map so callers can decide whether the navigation should count as
      // an intentional listen:
      //   * default `manual`  — song row tap, "Phát" button, recent
      //     listens etc. — counts in Nghe gần đây
      //   * `autoplay`        — search hit, "Bài gốc" karaoke link,
      //     suggestion click — plays so the user hears it but does NOT
      //     log to recentListens (PlayTracker filters by source)
      if (_song != null && mounted) {
        final player = context.read<PlayerProvider>();
        final isCurrent = _isThisSong(player.currentSong);
        // A song whose file is gone would only raise "Không phát được".
        final playable = _song!['empty_file'] != 1 && (_song!['file']?['audio_url'] != null || _song!['file']?['video_url'] != null);
        if (!isCurrent && playable && widget.autoplay) _play();
      }
      _failed = false;
    } catch (_) {
      _failed = true;
    }
    if (mounted) setState(() => _loading = false);
  }

  bool _failed = false;

  List<String> _extractImages(String? html) {
    if (html == null) return [];
    final re = RegExp(r'<img[^>]+src="([^"]+)"', caseSensitive: false);
    return re.allMatches(html).map((m) => m.group(1)!).toList();
  }

  Future<void> _fetchSheetImages(dynamic sheetId, String? mainContent) async {
    final images = <String>[];
    final captions = <String?>[];
    try {
      final data = await ApiClient.query(
        r'''query($id: ID!) { sheet(id: $id) {
          uploader { id username }
          revisions(first: 20) { data { content uploader { id username } } }
        } }''',
        {'id': sheetId.toString()},
      );
      final sheetData = data['sheet'];
      final mainUploader = sheetData?['uploader']?['username'] as String?;
      final mainCaption = mainUploader == null ? null : 'Bản nhạc: $mainUploader';
      // Main content images use the sheet's primary uploader.
      for (final url in _extractImages(mainContent)) {
        images.add(url);
        captions.add(mainCaption);
      }
      // Each revision's images are credited to that revision's uploader.
      final revs = (sheetData?['revisions']?['data'] ?? []) as List;
      for (final rev in revs) {
        final revUser = rev['uploader']?['username'] as String?;
        final revCaption = revUser == null ? null : 'Bản nhạc: $revUser';
        for (final url in _extractImages(rev['content'])) {
          images.add(url);
          captions.add(revCaption);
        }
      }
    } catch (_) {
      // Fallback — if the credit query fails, still show images without captions.
      images.addAll(_extractImages(mainContent));
      captions.addAll(List.filled(images.length, null));
    }
    if (mounted) setState(() {
      _sheetImages = images;
      _sheetCaptions = captions;
    });
  }

  Future<void> _fetchSameSheet(dynamic sheetId) async {
    try {
      final data = await ApiClient.query(
        r'''query($id: ID!) { sheet(id: $id) {
          songs(first: 20) { data { id slug title subtitle views play_type thumbnail { url } file { audio_url video_url duration } artists(first: 5) { data { id slug title avatar { url } } } } }
          karaokes(first: 20) { data { id slug title subtitle views play_type thumbnail { url } file { audio_url video_url duration } users(first: 5) { data { id username avatar { url } } } } }
          instrumentals(first: 20) { data { id slug title subtitle views play_type thumbnail { url } file { audio_url video_url duration } artists(first: 5) { data { id slug title avatar { url } } } } }
        } }''',
        {'id': sheetId.toString()},
      );
      final sheet = data['sheet'];
      if (sheet != null) {
        final allSongs = <Map<String, dynamic>>[];
        for (final s in (sheet['songs']?['data'] ?? []) as List) {
          final m = Map<String, dynamic>.from(s);
          m['file_type'] = 'song';
          if (!_isThisSong(m)) allSongs.add(m);
        }
        for (final s in (sheet['karaokes']?['data'] ?? []) as List) {
          final m = Map<String, dynamic>.from(s);
          m['file_type'] = 'karaoke';
          // Karaoke API exposes performers as `users` (id+username+avatar);
          // SongRow + downstream UI read `artists`. Map shape so member
          // names render in "Bản thu của thành viên" rows.
          if (m['users']?['data'] != null && m['artists'] == null) {
            m['artists'] = {
              'data': ((m['users']['data']) as List).map((u) => {
                'id': u['id'],
                'title': u['username'],
                'slug': u['username'],
                'avatar': u['avatar'],
              }).toList(),
            };
          }
          if (!_isThisSong(m)) allSongs.add(m);
        }
        for (final s in (sheet['instrumentals']?['data'] ?? []) as List) {
          final m = Map<String, dynamic>.from(s);
          m['file_type'] = 'instrumental';
          if (!_isThisSong(m)) allSongs.add(m);
        }
        if (mounted) setState(() => _sameSheet = allSongs);
      }
    } catch (_) {}
  }

  Future<void> _fetchArtistSongs(dynamic artistId) async {
    try {
      final data = await ApiClient.query(
        r'''query($id: ID!) { artistByID(id: $id) { songs(first: 6, orderBy: [{column: "views", order: DESC}]) { data { id slug title views play_type thumbnail { url } file { audio_url video_url duration } artists(first: 5) { data { id slug title avatar { url } } } } } } }''',
        {'id': artistId.toString()},
      );
      final songs = ((data['artistByID']?['songs']?['data'] ?? []) as List).where((x) => x['id'].toString() != widget.songId).toList();
      if (songs.isNotEmpty && mounted) setState(() {
        _artistSongs = [..._artistSongs, {'artistId': artistId, 'songs': songs}];
      });
    } catch (_) {}
  }

  Future<void> _fetchComposerSongs(dynamic composerId) async {
    try {
      final data = await ApiClient.query(
        r'''query($id: ID!) { composerByID(id: $id) { songs(first: 6, orderBy: [{column: "views", order: DESC}]) { data { id slug title views play_type thumbnail { url } file { audio_url video_url duration } artists(first: 5) { data { id slug title avatar { url } } } } } } }''',
        {'id': composerId.toString()},
      );
      final songs = ((data['composerByID']?['songs']?['data'] ?? []) as List).where((x) => x['id'].toString() != widget.songId).toList();
      if (songs.isNotEmpty && mounted) setState(() {
        _composerSongs = [..._composerSongs, {'composerId': composerId, 'songs': songs}];
      });
    } catch (_) {}
  }

  Future<void> _fetchLyricEditors(String type) async {
    try {
      final data = await ApiClient.query(
        r'''query($where: WhereConditions) { activities(first: 20, orderBy: [{column: "id", order: DESC}], where: $where) { edges { node { user { id username avatar { url } } } } } }''',
        {'where': {'AND': [{'column': 'action', 'value': 'update_lyric'}, {'column': 'object_type', 'value': type}, {'column': 'object_id', 'value': widget.songId}]}},
      );
      final edges = (data['activities']?['edges'] ?? []) as List;
      final editors = <Map<String, dynamic>>[];
      final seen = <String>{};
      for (final e in edges) {
        final u = e['node']?['user'];
        if (u != null && !seen.contains(u['id'].toString())) {
          seen.add(u['id'].toString());
          editors.add(Map<String, dynamic>.from(u));
        }
      }
      if (mounted) setState(() => _lyricEditors = editors);
    } catch (_) {}
  }

  Future<void> _fetchMyLove(String type, dynamic userId) async {
    final uid = int.tryParse(userId.toString());
    if (uid == null) return;
    try {
      final d = await ApiClient.query(
        'query(\$id: ID!) { $type(id: \$id) { loves(first: 1, where: {column: "user_id", value: $uid}) { paginatorInfo { total } } } }',
        {'id': widget.songId},
      );
      final n = ((d[type]?['loves']?['paginatorInfo']?['total'] ?? 0) as num).toInt();
      if (mounted && n > 0 && !_loveBusy) setState(() => _isLoved = true);
    } catch (_) {}
  }

  Future<void> _fetchSuggestions() async {
    try {
      final data = await ApiClient.query(
        r'''query($id: ID!, $type: String!) {
          suggestSongs(first: 5, id: $id, type: $type) {
            __typename id title slug views file_type play_type
            thumbnail { url }
            file { audio_url video_url duration }
            ... on Song { subtitle artists(first: 100) { data { id title slug avatar { url } } } }
            ... on Folk { subtitle artists(first: 100) { data { id title slug avatar { url } } } }
            ... on Instrumental { subtitle artists(first: 100) { data { id title slug avatar { url } } } }
            ... on Poem { subtitle artists(first: 100) { data { id title slug avatar { url } } } }
            ... on Karaoke { subtitle users(first: 100) { data { id username avatar { url } } } }
          }
        }''',
        // Use resolved type so suggestions match the actual song type
        // (folk/instrumental/poem/karaoke), not the constructor default.
        {'id': widget.songId, 'type': _resolvedType},
      );
      // Stamp each suggestion's kind: the API's file_type is "audio", and an
      // unstamped folk/poem/karaoke row would play as the tân nhạc with the
      // same id.
      final list = ((data['suggestSongs'] ?? []) as List)
          .map((x) {
            final m = Map<String, dynamic>.from(x as Map);
            m['file_type'] = songKind(m, _resolvedType);
            return m;
          })
          .toList();
      if (!mounted) return;
      setState(() => _suggestions = list);
      // This page started the queue before its suggestions arrived: add
      // them now. A queue started anywhere else is left untouched — opening
      // a song page must never replace what the user is listening to.
      context.read<PlayerProvider>().extendOwnQueue(_queueId, _suggestionQueue(), fetchMore: _fetchMoreSuggestions);
    } catch (_) {}
  }

  /// Names the queue this page starts, for [PlayerProvider.extendOwnQueue].
  String get _queueId => 'song-$_resolvedType-${widget.songId}';

  List<Map<String, dynamic>> _suggestionQueue() => [
        for (final x in _suggestions) Map<String, dynamic>.from(x)..['audioUrl'] = x['file']?['audio_url'],
      ];

  Future<List<Map<String, dynamic>>> _fetchMoreSuggestions(List<Map<String, dynamic>> currentQueue) async {
    try {
      final exceptIds = currentQueue.map((s) => s['id']).whereType<Object>().toList();
      final data = await ApiClient.query(
        r'''query($id: ID!, $type: String!, $exceptIds: Mixed) {
          suggestSongs(first: 5, id: $id, type: $type, exceptIds: $exceptIds) {
            __typename id title slug views file_type play_type
            thumbnail { url }
            file { audio_url video_url duration }
            ... on Song { subtitle artists(first: 100) { data { id title slug avatar { url } } } }
            ... on Folk { subtitle artists(first: 100) { data { id title slug avatar { url } } } }
            ... on Instrumental { subtitle artists(first: 100) { data { id title slug avatar { url } } } }
            ... on Poem { subtitle artists(first: 100) { data { id title slug avatar { url } } } }
            ... on Karaoke { subtitle users(first: 100) { data { id username avatar { url } } } }
          }
        }''',
        {'id': widget.songId, 'type': _resolvedType, 'exceptIds': exceptIds},
      );
      final list = ((data['suggestSongs'] ?? []) as List)
          .map((x) {
            final m = Map<String, dynamic>.from(x as Map);
            m['audioUrl'] = m['file']?['audio_url'];
            m['file_type'] = songKind(m, _resolvedType);
            return m;
          })
          .where((m) => m['audioUrl'] != null)
          .toList();
      return list;
    } catch (_) { return []; }
  }

  void _play({String? source}) {
    if (_song == null) return;
    final player = context.read<PlayerProvider>();
    final s = Map<String, dynamic>.from(_song!);
    s['audioUrl'] = _song!['file']?['audio_url'];
    // Already in the queue (opened from it, or queued earlier): play it
    // there and keep the queue the user built.
    final at = player.indexOf(s);
    if (at >= 0) {
      player.jumpToIndex(at);
      return;
    }
    // Caller's source falls back to the navigation `extra._source` (set
    // when the route was pushed) and finally to 'manual' if nothing set.
    final effectiveSource = source ?? (widget.initialSong?['_source']?.toString()) ?? 'manual';
    player.playFrom([s, ..._suggestionQueue()], 0, source: effectiveSource, contextId: _queueId);
    if (_suggestions.isNotEmpty) player.setFetchMore(_fetchMoreSuggestions);
  }

  /// Play a section's song list as the active queue. Used by the Phát tất
  /// cả CTA on related-section headers and artist banners.
  void _playList(List songs) {
    if (songs.isEmpty) return;
    final queue = <Map<String, dynamic>>[];
    for (final x in songs) {
      final m = Map<String, dynamic>.from(x as Map);
      m['audioUrl'] = m['file']?['audio_url'];
      queue.add(m);
    }
    context.read<PlayerProvider>().playSong(queue.first, queue);
  }

  Future<void> _share() async {
    if (_song == null) return;
    final memory = _memberStory?['plain']?.toString();
    final hook = firstLyricLine(_song!['content']) ??
        (memory == null ? null : (memory.length > 140 ? '${memory.substring(0, 138)}…' : memory));
    await showSongShareSheet(context, _song!, hook: hook, kind: _resolvedType, onCount: (n) {
      if (mounted) setState(() => _shareTotal = n);
    });
  }

  void _showLoversSheet(List loves) {
    if (loves.isEmpty) return;
    final total = _loveTotal > loves.length ? _loveTotal : loves.length;
    // Desktop: a dialog in the middle (a sheet from the bottom edge of a wide
    // window is easy to miss); phone: the bottom sheet.
    final desktop = MediaQuery.sizeOf(context).width >= 900;
    Widget panel(BuildContext ctx) {
        final maxH = MediaQuery.of(ctx).size.height * 0.7;
        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxH),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 12),
              child: Row(children: [
                Icon(Icons.favorite, size: 18, color: AppColors.love),
                const SizedBox(width: 8),
                Expanded(child: Text('$total người yêu thích', style: display(TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: AppColors.text)))),
                IconButton(icon: Icon(Icons.close, color: AppColors.textMuted), onPressed: () => Navigator.of(ctx).pop()),
              ]),
            ),
            Divider(height: 1, color: AppColors.border),
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(vertical: 8),
                itemCount: loves.length,
                separatorBuilder: (_, _) => Divider(height: 1, color: AppColors.borderSubtle, indent: 64),
                itemBuilder: (c, i) {
                  final l = loves[i] as Map;
                  final user = l['user'] as Map?;
                  final username = user?['username']?.toString() ?? 'Ẩn danh';
                  final avatar = user?['avatar']?['url']?.toString();
                  final id = user?['id'] ?? l['user_id'];
                  return InkWell(
                    onTap: id == null ? null : () { Navigator.of(c).pop(); context.push('/user/$id'); },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
                      child: Row(children: [
                        UserAvatar(url: avatar, name: username, size: 36),
                        const SizedBox(width: 12),
                        Expanded(child: Text(username, style: body(TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: AppColors.text)))),
                        Icon(Icons.chevron_right, size: 18, color: AppColors.textMuted),
                      ]),
                    ),
                  );
                },
              ),
            ),
          ]),
        );
    }
    if (desktop) {
      showDialog<void>(
        context: context,
        barrierColor: Colors.black54,
        builder: (ctx) => Dialog(
          backgroundColor: AppColors.surface,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          clipBehavior: Clip.antiAlias,
          child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 420), child: panel(ctx)),
        ),
      );
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surface,
      barrierColor: Colors.black54,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: panel,
    );
  }

  // Plain-text copy of the lyrics: strips HTML tags, removes [mm:ss.xx]
  // LRC timestamps so the user pastes a clean text-only version.
  Future<void> _copyLyrics(String raw) async {
    final stripped = raw
        .replaceAll(RegExp(r'\[\d{1,2}:\d{2}(?:[.:]\d{1,3})?\]'), '')
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'</p\s*>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'<[^>]+>'), '')
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
    if (stripped.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: stripped));
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Đã sao chép lời bài hát'), backgroundColor: AppColors.success, duration: Duration(seconds: 2)));
  }

  Future<void> _download() async {
    final auth = context.read<AuthProvider>();
    try {
      final data = auth.isAuthenticated
          ? await auth.authedMutate(
              r'''mutation($objectType: String!, $objectId: ID!) { download(object_type: $objectType, object_id: $objectId) { url } }''',
              {'objectType': _resolvedType, 'objectId': widget.songId},
            )
          : await ApiClient.mutate(
              r'''mutation($objectType: String!, $objectId: ID!) { download(object_type: $objectType, object_id: $objectId) { url } }''',
              {'objectType': _resolvedType, 'objectId': widget.songId},
            );
      final url = data['download']?['url'];
      if (url != null) {
        await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
      } else {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Bạn đã tải quá nhiều, thử lại sau'), backgroundColor: AppColors.error));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Chưa tải về được. ${friendlyError(e)}'), backgroundColor: AppColors.error));
    }
  }

  void _openSheetLightbox(int index) {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => SheetLightbox(images: _sheetImages, captions: _sheetCaptions, initialIndex: index)),
    );
  }

  /// Open the song's hero thumbnail in a lightbox with image credit caption.
  void _openArtworkLightbox() {
    final thumb = _song?['thumbnail']?['url'] as String?;
    if (thumb == null || thumb.isEmpty) return;
    final creditUser = _song?['imageCreditor']?['username'] as String?;
    final caption = creditUser == null ? null : 'Ảnh: $creditUser';
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => SheetLightbox(images: [thumb], captions: [caption])),
    );
  }

  void _openPlaylistDialog() {
    showDialog(
      context: context,
      builder: (_) => PlaylistDialog(songId: widget.songId, type: _resolvedType),
    );
  }

  void _openFileHistory() {
    final uploads = (_song?['uploads'] ?? []) as List;
    if (uploads.isEmpty) return;
    showDialog(
      context: context,
      builder: (_) => FileHistoryDialog(
        uploads: uploads,
        currentFileId: _song?['file']?['id']?.toString(),
        songTitle: _song?['title']?.toString(),
        uploader: _song?['uploader'] is Map ? Map<String, dynamic>.from(_song!['uploader']) : null,
        songCreatedAt: _song?['created_at']?.toString(),
      ),
    );
  }

  void _openLyricHistory() {
    showDialog(
      context: context,
      builder: (_) => LyricHistoryDialog(
        songId: widget.songId,
        songType: _resolvedType,
      ),
    );
  }

  void _applyLove(bool liked, Map? user) {
    _isLoved = liked;
    _loveTotal = (_loveTotal + (liked ? 1 : -1)).clamp(0, 1 << 30);
    final loves = ((_song?['loves']?['data'] ?? []) as List).toList();
    if (user != null) {
      loves.removeWhere((l) => l['user_id'].toString() == user['id'].toString());
      if (liked) loves.insert(0, {'user_id': user['id'], 'user': user});
    }
    _song?['loves'] = {'data': loves, 'paginatorInfo': {'total': _loveTotal}};
  }

  Future<void> _toggleLove() async {
    final auth = context.read<AuthProvider>();
    if (!auth.isAuthenticated) {
      await askLogin(context);
      return;
    }
    // A second tap while the first is still on its way would race it.
    if (_loveBusy) return;
    _loveBusy = true;
    final newLiked = !_isLoved;
    final user = auth.user;
    // Optimistic update
    setState(() => _applyLove(newLiked, user));
    try {
      await auth.authedMutate(
        newLiked
            // Folk / poem / karaoke pages must like their own record.
            ? 'mutation(\$id: ID!) { love(lovable_id: \$id, lovable_type: "$_resolvedType") { id } }'
            : 'mutation(\$id: ID!) { unlove(lovable_id: \$id, lovable_type: "$_resolvedType") { id } }',
        {'id': widget.songId},
      );
      lovesChanged.value++;
    } catch (e) {
      // Rollback, and say so: a heart that silently un-fills looks broken.
      if (mounted) {
        setState(() => _applyLove(!newLiked, user));
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('${newLiked ? 'Chưa yêu thích được' : 'Chưa bỏ yêu thích được'}. ${friendlyError(e)}'),
          backgroundColor: AppColors.error,
        ));
      }
    } finally {
      _loveBusy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _song == null) {
      return Scaffold(
        backgroundColor: AppColors.bg,
        appBar: AppBar(
          backgroundColor: AppColors.bg, elevation: 0,
          leading: IconButton(tooltip: 'Quay lại', icon: Icon(Icons.arrow_back_ios_new_rounded, size: 20, color: AppColors.text), onPressed: () => goBack(context)),
          title: Text('Chi tiết'),
          centerTitle: true,
        ),
        body: const SingleChildScrollView(child: Column(children: [
          HeroSkeleton(),
          Padding(padding: EdgeInsets.symmetric(horizontal: 20), child: SongListSkeleton(rows: 4)),
        ])),
      );
    }
    if (_song == null) {
      // A network failure is not "this song doesn't exist".
      return Scaffold(
        backgroundColor: AppColors.bg,
        appBar: AppBar(leading: IconButton(tooltip: 'Quay lại', icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20), onPressed: () => goBack(context))),
        body: Center(
          child: _failed
              ? OfflineBlock(onRetry: () { setState(() => _loading = true); _fetch(); })
              : const EmptyBlock(icon: Icons.music_off_outlined, title: 'Không tìm thấy bài hát', message: 'Bài có thể đã được gộp hoặc gỡ khỏi trang.'),
        ),
      );
    }

    final song = _song!;
    final artists = (song['artists']?['data'] ?? []) as List;
    final composers = (song['sheet']?['composers']?['data'] ?? []) as List;
    final poets = (song['sheet']?['poets']?['data'] ?? []) as List;
    final tags = (song['sheet']?['tags'] ?? []) as List;
    final loves = (song['loves']?['data'] ?? []) as List;
    final uploads = (song['uploads'] ?? []) as List;
    final thumb = song['thumbnail']?['url'];
    final lyrics = song['content'];
    final description = song['description'];
    final story = song['sheet']?['description'];
    final lyricType = song['sheet']?['lyric_type'];
    final year = (song['sheet']?['year']?.toString() ?? '').isEmpty ? null : song['sheet']['year'].toString();
    final recordYear = (song['record_year']?.toString() ?? '').isEmpty ? null : song['record_year'].toString();
    final emptyFile = song['empty_file'] == 1;
    // Nothing to play at all: the big button must not promise "Phát".
    // empty_file = 1 means BQT found the file gone (the URL 404s).
    final noMedia = emptyFile || ((song['file']?['audio_url'] ?? song['audioUrl']) == null && song['file']?['video_url'] == null);
    final player = context.watch<PlayerProvider>();
    final isCurrent = _isThisSong(player.currentSong);
    final w = MediaQuery.of(context).size.width;
    final hasPlayer = player.currentSong != null;
    final isDesktop = w >= 900;

    // Bài video → hình đồng bộ với trình phát nhạc thay ô artwork trong hero
    // (giống web). Player nhạc just_audio không render khung hình.
    // Video songs: sound always goes through the music player (keeps playing
    // with the screen off); while this song is the one playing, the hero
    // shows its picture in sync. Tap it for full screen.
    Widget? heroVideo;
    if (_isVideoSong && isCurrent) {
      heroVideo = GestureDetector(
        onTap: () => openFullScreenVideo(context, player, song),
        child: AspectRatio(
          aspectRatio: 16 / 9,
          child: Stack(fit: StackFit.expand, children: [
            SyncedVideo(player: player, song: song),
            const Positioned(right: 10, bottom: 10, child: Icon(Icons.fullscreen_rounded, color: Colors.white, size: 28)),
          ]),
        ),
      );
    }

    // Meta block — composers/poets/performers/dates/tags. On desktop these
    // sit inside the hero info column (filling the right-of-artwork dead
    // space). On mobile they stack below the hero as before.
    // Inline credits row — every artistic fact (composer, poet, folk
    // recomposer/genre/melody, record year, upload date) folded into one
    // RichText so the hero reads like editorial credits rather than a
    // stacked "Label: Value" form. Each fact has a muted tiny label and is
    // separated by mid-dots.
    // Phone credits: one line per role, muted label then red names; a role
    // with no data has no line. Desktop builds its own (desktopCredits).
    final rec = (song['sheet']?['recomposers']?['data'] ?? song['recomposers']?['data'] ?? []) as List;
    final fcatsRaw = song['sheet']?['fcats'] ?? song['fcats'];
    final fcats = (fcatsRaw is Map ? (fcatsRaw['data'] ?? []) : (fcatsRaw ?? [])) as List;
    final melRaw = song['sheet']?['melodies'] ?? song['melodies'];
    final melodies = (melRaw is Map ? (melRaw['data'] ?? []) : (melRaw ?? [])) as List;
    final accompanists = (song['accompanists']?['data'] ?? []) as List;
    final instrument = (song['accompaniment_instrument'] ?? '').toString().trim();
    final isPoem = _resolvedType == 'poem';
    Widget? line(String label, List items, void Function(Map) onTap, {String? tail}) => items.isEmpty
        ? null
        : _MetaLine(label: label, children: [
            ..._linkRow(items, 'title', onTap),
            if (tail != null) TextSpan(text: ' ($tail)', style: TextStyle(color: AppColors.textMuted)),
          ]);
    final metaItems = <Widget>[
      // Tiếng thơ: the poet is the author, so "Sáng tác" opens the poet page.
      ?line('Sáng tác', isPoem ? poets : composers, (c) => context.push('${isPoem ? '/nha-tho' : '/nhac-si'}/${c['slug']}')),
      ?line('Soạn giả', rec, (p) => context.push('/soan-gia/${p['slug']}')),
      if (!isPoem && (_resolvedType == 'song' || _resolvedType == 'karaoke'))
        ?line((lyricType ?? '').toString().trim().isNotEmpty ? lyricType.toString().trim() : 'Thơ', poets, (p) => context.push('/nha-tho/${p['slug']}')),
      ?line(_resolvedType == 'karaoke' ? 'Thể hiện' : 'Trình bày', artists, (a) {
        if (_resolvedType == 'karaoke') {
          final id = a['id'];
          if (id != null) context.push('/user/$id');
        } else {
          context.push('/nghe-si/${a['slug']}');
        }
      }, tail: recordYear),
      ?line('Đệm ${instrument.isEmpty ? 'nhạc' : instrument}', accompanists, (a) => context.push('/nghe-si/${a['slug']}')),
      ?line('Thể loại', fcats, (f) => context.push('/dan-ca/${f['slug']}')),
      ?line('Làn điệu', melodies, (m) => context.push('/lan-dieu/${m['slug']}')),
      if (_resolvedType == 'karaoke' && song['song'] != null && song['song']['id'] != null)
        _MetaLine(
          label: 'Bài gốc',
          children: [
            WidgetSpan(
              alignment: PlaceholderAlignment.baseline,
              baseline: TextBaseline.alphabetic,
              child: GestureDetector(
                onTap: () => context.push('/song/${song['song']['id']}', extra: {...?song['song'], 'file_type': 'song'}),
                behavior: HitTestBehavior.opaque,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Text(song['song']['title'] ?? '', style: body(TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: AppColors.accentLight, decoration: TextDecoration.underline, decorationColor: AppColors.accent, decorationStyle: TextDecorationStyle.dotted))),
                ),
              ),
            ),
          ],
        ),
    ];
    final tagRowH = (28 + MediaQuery.textScalerOf(context).scale(18)).clamp(48.0, 120.0);
    final mobileTags = tags.isEmpty ? null : BleedRow(height: tagRowH, builder: (pad) => SizedBox(
      height: tagRowH,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: pad,
        itemCount: tags.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (_, i) => BrandChip(prefix: '#', label: '${tags[i]['name'] ?? ''}', onTap: () => context.push('/tag/${tags[i]['slug']}')),
      ),
    ));

    // Dòng tác giả cho băng desktop (B2): mỗi vai trò một dòng, ngay dưới tên
    // bài — dùng _webCreditLine/_creditLinkRow.
    final desktopCredits = <_CreditLine>[];
    if (composers.isNotEmpty) {
      desktopCredits.add(_webCreditLine('Sáng tác', [
        ..._creditLinkRow(composers, 'title', (c) => context.push('/nhac-si/${c['slug']}')),
        // The year already heads the band and sits in Thông tin bản thu.
      ]));
    }
    {
      final rec = (song['sheet']?['recomposers']?['data'] ?? song['recomposers']?['data'] ?? []) as List;
      if (rec.isNotEmpty) desktopCredits.add(_webCreditLine('Soạn giả', _creditLinkRow(rec, 'title', (p) => context.push('/soan-gia/${p['slug']}'))));
      final fcr = song['sheet']?['fcats'] ?? song['fcats'];
      final fc = (fcr is Map ? (fcr['data'] ?? []) : (fcr ?? [])) as List;
      if (fc.isNotEmpty) desktopCredits.add(_webCreditLine('Thể loại', _creditLinkRow(fc, 'title', (f) => context.push('/dan-ca/${f['slug']}'))));
      final mr = song['sheet']?['melodies'] ?? song['melodies'];
      final mel = (mr is Map ? (mr['data'] ?? []) : (mr ?? [])) as List;
      if (mel.isNotEmpty) desktopCredits.add(_webCreditLine('Làn điệu', _creditLinkRow(mel, 'title', (m) => context.push('/lan-dieu/${m['slug']}'))));
    }
    if (poets.isNotEmpty && (_resolvedType == 'song' || _resolvedType == 'karaoke' || _resolvedType == 'poem')) {
      final poetLabel = (lyricType != null && (lyricType as String).trim().isNotEmpty) ? lyricType.trim().replaceAll(RegExp(r':\s*$'), '') : 'Thơ';
      desktopCredits.add(_webCreditLine(poetLabel, _creditLinkRow(poets, 'title', (p) => context.push('/nha-tho/${p['slug']}'))));
    }
    if (artists.isNotEmpty) {
      desktopCredits.add(_webCreditLine(
        _resolvedType == 'karaoke' ? 'Thể hiện' : 'Trình bày',
        [
          ..._creditLinkRow(artists, 'title', (a) {
            if (_resolvedType == 'karaoke') { final id = a['id']; if (id != null) context.push('/user/$id'); }
            else if (a['slug'] != null) context.push('/nghe-si/${a['slug']}');
          }),
          // Record year ghép inline sau ca sĩ, dạng "(1991)" giống web.
          if (recordYear != null) TextSpan(text: ' ($recordYear)', style: body(const TextStyle(fontSize: 16, color: _creditMuted, fontWeight: FontWeight.w600))),
        ],
      ));
    }
    // Đệm nhạc (người đệm + nhạc cụ), như dòng "Đệm …" trên điện thoại và web.
    if (accompanists.isNotEmpty) {
      desktopCredits.add(_webCreditLine('Đệm ${instrument.isEmpty ? 'nhạc' : instrument}',
          _creditLinkRow(accompanists, 'title', (a) { if (a['slug'] != null) context.push('/nghe-si/${a['slug']}'); })));
    }
    if (_resolvedType == 'karaoke' && song['song'] != null && song['song']['id'] != null) {
      desktopCredits.add(_webCreditLine('Bài gốc', [
        WidgetSpan(alignment: PlaceholderAlignment.baseline, baseline: TextBaseline.alphabetic, child: GestureDetector(
          onTap: () => context.push('/song/${song['song']['id']}', extra: {...?song['song'], 'file_type': 'song'}),
          child: Text(song['song']['title'] ?? '', style: body(const TextStyle(fontSize: 16, height: 1.5, fontWeight: FontWeight.w800, color: Colors.white))),
        )),
      ]));
    }
    final uploadDate = song['created_at'] != null ? _formatDate(song['created_at']) : null;
    // Tag = dòng "Chủ đề" cuối khối tác giả trong băng: "#tên" từng tag,
    // dấu # mờ, cách nhau khoảng trống, bấm sang trang tag.
    if (tags.isNotEmpty) {
      desktopCredits.add(_webCreditLine('Chủ đề', [
        for (int i = 0; i < tags.length; i++) ...[
          if (i > 0) const WidgetSpan(child: SizedBox(width: 14)),
          WidgetSpan(
            alignment: PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => context.push('/tag/${tags[i]['slug']}'),
                child: Text.rich(TextSpan(children: [
                  const TextSpan(text: '#', style: TextStyle(color: Color(0x80FFFFFF))),
                  TextSpan(text: '${tags[i]['name'] ?? ''}'),
                ]), style: body(const TextStyle(fontSize: 16, height: 1.5, fontWeight: FontWeight.w800, color: Colors.white))),
              ),
            ),
          ),
        ],
      ]));
    }

    final mainScroll = CustomScrollView(
            controller: _scrollCtl,
            slivers: [
              // 1. Sticky header — title swaps to the song name + artist
              // line once the user has scrolled past the hero, à la
              // Apple Music album pages.
              if (!isDesktop) SliverAppBar(
                pinned: true,
                backgroundColor: AppColors.bg,
                titleSpacing: 0,
                title: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 200),
                  child: _showStickyTitle
                      ? Column(
                          key: const ValueKey('song-title'),
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Text(song['title'] ?? '', maxLines: 1, overflow: TextOverflow.ellipsis, style: display(TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: AppColors.text))),
                            if (artists.isNotEmpty) Text(
                              artists.map((a) => a['title'] ?? a['username'] ?? '').join(', '),
                              maxLines: 1, overflow: TextOverflow.ellipsis,
                              style: body(TextStyle(fontSize: 12, color: AppColors.textMuted)),
                            ),
                          ],
                        )
                      : const SizedBox.shrink(key: ValueKey('label')),
                ),
                centerTitle: true,
                leading: IconButton(tooltip: 'Quay lại', icon: Icon(Icons.arrow_back_ios_new_rounded, size: 20, color: AppColors.text), onPressed: () => goBack(context)),
                actions: [
                  // CTV tools (same menu as the web), only for members with a CTV permission.
                  if (canUseSongAdmin(context.watch<AuthProvider>()))
                    IconButton(
                      tooltip: 'Công cụ CTV',
                      icon: Icon(Icons.edit_note_rounded, color: AppColors.text),
                      onPressed: () => showSongAdminSheet(context, song: Map<String, dynamic>.from(song), type: _resolvedType, onRefresh: () => _fetch(fresh: true)),
                    ),
                  if (MediaQuery.of(context).size.width < 900)
                    IconButton(tooltip: 'Tuỳ chọn', icon: Icon(Icons.more_horiz_rounded, color: AppColors.text), onPressed: () => showSongActions(context, Map<String, dynamic>.from(song), onPage: true, onHistory: ((_song?['uploads'] ?? []) as List).isNotEmpty ? _openFileHistory : null)),
                ],
              ),

              // Desktop: same frame as the home page (3/12) — fills the
              // width with the shell's margins, centred past kDeskMax.
              SliverLayoutBuilder(builder: (ctx, c) => SliverPadding(
                padding: isDesktop
                    ? EdgeInsets.fromLTRB(deskInset(ctx, c.crossAxisExtent), 20, deskInset(ctx, c.crossAxisExtent), 0)
                    : const EdgeInsets.symmetric(horizontal: 20),
                sliver: SliverList(
                  delegate: SliverChildListDelegate([
                    const SizedBox(height: 4),
                    // 2-3. HERO — desktop runs a horizontal Apple-Music-style
                    // split (artwork left, info column right with stats and
                    // labelled action cluster). Mobile keeps the full-bleed
                    // banner with title + play CTA stacked beneath.
                    if (isDesktop)
                      _DesktopHero(
                        song: song,
                        artists: artists,
                        resolvedType: _resolvedType,
                        isLoved: _isLoved,
                        loveCount: _loveTotal,
                        loves: loves,
                        hasUploads: uploads.isNotEmpty,
                        isCurrent: isCurrent,
                        isPlaying: player.isPlaying,
                        onPlay: () {
                          if (isCurrent) {
                            context.read<PlayerProvider>().togglePlay();
                          } else {
                            _play();
                          }
                        },
                        onLove: _toggleLove,
                        onDownload: _download,
                        onAddToPlaylist: _openPlaylistDialog,
                        onShare: _share,
                        onHistory: uploads.isNotEmpty ? _openFileHistory : null,
                        ctvItems: songAdminItems(context.watch<AuthProvider>(), Map<String, dynamic>.from(song), _resolvedType),
                        onCtv: (k) => showSongAdminSheet(context, song: Map<String, dynamic>.from(song), type: _resolvedType, onRefresh: () => _fetch(fresh: true), pick: k),
                        onShowLovers: () => _showLoversSheet(loves),
                        onArtistTap: (a) {
                          if (_resolvedType == 'karaoke') {
                            final id = a['id'];
                            if (id != null) context.push('/user/$id');
                          } else if (a['slug'] != null) {
                            context.push('/nghe-si/${a['slug']}');
                          }
                        },
                        onArtworkTap: heroVideo != null ? null : _openArtworkLightbox,
                        videoPlayer: heroVideo,
                        credits: desktopCredits.isEmpty ? null : _CreditLine.table(context, desktopCredits),
                        uploadDate: uploadDate,
                      )
                    else ...[
                      _MobileHeader(
                        song: song,
                        thumb: thumb,
                        kind: const {'song': 'Tân nhạc', 'folk': 'Dân ca', 'instrumental': 'Khí nhạc', 'poem': 'Tiếng thơ', 'karaoke': 'Bản thu'}[_resolvedType] ?? 'Bài hát',
                        year: year,
                        videoPlayer: heroVideo,
                        onArtworkTap: heroVideo != null ? null : _openArtworkLightbox,
                      ),
                      if (noMedia)
                        Container(
                          margin: const EdgeInsets.only(top: 14),
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(14)),
                          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Icon(Icons.info_outline_rounded, size: 22, color: AppColors.textSecondary),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'Bài này chưa có bản ghi âm để nghe. Bạn có bản thu? Chia sẻ trong bình luận để BQT bổ sung.',
                                style: body(TextStyle(fontSize: 15, height: 1.45, fontWeight: FontWeight.w600, color: AppColors.text)),
                              ),
                            ),
                          ]),
                        ),
                      const SizedBox(height: 14),
                      ...metaItems,
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          [
                            if ((song['views'] ?? 0) is num && (song['views'] ?? 0) > 0) '${formatViews((song['views'] as num).toInt())} lượt nghe',
                            if ((song['downloads'] ?? 0) is num && (song['downloads'] ?? 0) > 0) '${formatViews((song['downloads'] as num).toInt())} lượt tải',
                            // Source, contributor, dates…: the "Thông tin" button below.
                          ].join(' · '),
                          style: AppText.meta,
                        ),
                      ),
                      const SizedBox(height: 18),
                      if (noMedia)
                        Row(children: [
                          Expanded(
                            child: Builder(builder: (_) {
                              // Other recordings of this very song come first;
                              // only then fall back to similar songs.
                              final others = _sameSheet
                                  .where((x) => x['file_type'] == _resolvedType && x['id'].toString() != widget.songId && (x['file']?['audio_url'] != null || x['file']?['video_url'] != null))
                                  .map((x) => Map<String, dynamic>.from(x as Map))
                                  .toList();
                              return PillButton(
                                label: others.isNotEmpty ? 'Nghe bản thu khác (${others.length})' : 'Nghe bài tương tự',
                                icon: Icons.queue_music_rounded,
                                onTap: others.isNotEmpty ? () => _playList(others) : (_suggestions.isEmpty ? null : () => _playList(_suggestions)),
                              );
                            }),
                          ),
                        ])
                      else
                      Row(children: [
                        Expanded(
                          child: PillButton(
                            label: (isCurrent && player.isPlaying) ? 'Tạm dừng' : (isCurrent ? 'Tiếp tục' : 'Phát'),
                            icon: (isCurrent && player.isPlaying) ? Icons.pause_rounded : Icons.play_arrow_rounded,
                            loading: isCurrent && player.isLoading,
                            onTap: () {
                              if (isCurrent) {
                                context.read<PlayerProvider>().togglePlay();
                              } else {
                                _play();
                              }
                            },
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: PillButton(
                            label: 'Bài tương tự',
                            icon: Icons.queue_music_rounded,
                            primary: false,
                            onTap: _suggestions.isEmpty ? null : () => _playList(_suggestions),
                          ),
                        ),
                      ]),
                      const SizedBox(height: 16),
                      Row(children: [
                        // Tap = like; long-press = who liked it.
                        Expanded(child: Semantics(
                          onLongPressHint: loves.isNotEmpty ? 'xem ai đã thích' : null,
                          child: GestureDetector(
                            onLongPress: loves.isNotEmpty ? () => _showLoversSheet(loves) : null,
                            child: LabeledAction(icon: _isLoved ? Icons.favorite_rounded : Icons.favorite_border_rounded, label: _loveTotal > 0 ? '$_loveTotal thích' : 'Yêu thích', active: _isLoved, activeColor: AppColors.love, onTap: _toggleLove),
                          ),
                        )),
                        if (!noMedia) Expanded(child: Builder(builder: (ctx) {
                          // Phones: "Tải về" saves into the app for offline listening.
                          final store = ctx.watch<OfflineStore>();
                          final typed = {...Map<String, dynamic>.from(song), 'file_type': _resolvedType};
                          final saved = store.isSaved(typed);
                          final prog = store.progressOf(typed);
                          return LabeledAction(
                            icon: saved ? Icons.download_done_rounded : Icons.download_rounded,
                            label: prog != null ? '${(prog * 100).round()}%' : (saved ? 'Đã tải' : 'Tải về'),
                            active: saved,
                            onTap: saved
                                ? () => context.push('/da-tai-ve')
                                : (prog != null ? null : () => saveForOffline(context, typed)),
                          );
                        })),
                        Expanded(child: LabeledAction(icon: Icons.playlist_add_rounded, label: 'Lưu', onTap: _openPlaylistDialog)),
                        // Lịch sử bản thu lives in ⋯; this slot opens the facts sheet.
                        Expanded(child: LabeledAction(icon: Icons.info_outline_rounded, label: 'Thông tin', onTap: () => showSongInfoSheet(context, Map<String, dynamic>.from(song)))),
                        Expanded(child: LabeledAction(icon: Icons.ios_share_rounded, label: _shareTotal > 0 ? '$_shareTotal chia sẻ' : 'Chia sẻ', onTap: _share)),
                      ]),
                      if (mobileTags != null) ...[const SizedBox(height: 18), mobileTags],
                    ],
                    if (isDesktop && emptyFile)
                      Container(
                        margin: const EdgeInsets.only(top: 8),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(color: const Color(0x1FF59E0B), border: Border.all(color: const Color(0x4DF59E0B)), borderRadius: BorderRadius.circular(8)),
                        child: const Text('Thiếu dữ liệu', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Color(0xFFF59E0B))),
                      ),
                    if (!isDesktop) const SizedBox(height: 8),

                    // Contributor caption removed — uploader/file owner info
                    // is admin metadata, available via API/admin tooling. A
                    // dedicated "Đóng góp" credits section can be added
                    // later if user demand surfaces.

                    // 13-23. Body sections — desktop splits into a 2-col
                    // layout (text-heavy left + related lists right) so the
                    // page doesn't scroll a kilometre. Mobile keeps a single
                    // column for vertical reading on small screens.
                    Builder(builder: (ctx) {
                      final leftItems = <Widget>[
                        // Lyrics first (what people come for); the story
                        // and the invite to share one follow the sheet music.
                        ..._buildLyricsSection(lyrics, isCurrent),
                        ..._buildLyricEditorsRow(song),
                        ..._buildSheetSection(isDesktop),
                        ..._buildDescriptionSection(description),
                        ..._buildStorySection(story),
                        if (!isDesktop && _plainEmpty(description) && _plainEmpty(story)) ...(_memberStory != null ? _buildMemberStory() : _buildStoryInvite()),
                        // Desktop: when the side panel already shows this song's
                        // comments, the page doesn't repeat them.
                        ListenableBuilder(
                          listenable: Listenable.merge([desktopPanelOpen, desktopPanelTab]),
                          builder: (ctx, _) {
                            final inPanel = isDesktop && desktopPanelOpen.value && desktopPanelTab.value == 'comment' && isCurrent && widget.highlightCommentId == null;
                            if (inPanel) return const SizedBox.shrink();
                            return Padding(
                              padding: const EdgeInsets.only(top: 28),
                              child: CommentSection(type: _resolvedType, id: widget.songId, highlightCommentId: widget.highlightCommentId, onPageChanged: () => _fetch(fresh: true)),
                            );
                          },
                        ),
                      ];
                      final rightItems = [
                        // Desktop: the facts the phone keeps behind ⋯ stay on show.
                        if (isDesktop) ...[SongArchiveCard(song: Map<String, dynamic>.from(song)), const SizedBox(height: 28)],
                        ..._buildRelatedSections(artists, composers),
                      ];

                      if (isDesktop && rightItems.isNotEmpty) {
                        return Padding(
                          padding: EdgeInsets.zero,
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: leftItems)),
                              const SizedBox(width: 32),
                              SizedBox(
                                width: 300,
                                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: rightItems),
                              ),
                            ],
                          ),
                        );
                      }
                      // Mobile (or no related): everything stacks single-column.
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          ...leftItems.sublist(0, leftItems.length - 1), // strip trailing comments
                          ...rightItems,
                          const SizedBox(height: 28),
                          KeyedSubtree(key: _commentsKey, child: CommentSection(type: _resolvedType, id: widget.songId, highlightCommentId: widget.highlightCommentId, onPageChanged: () => _fetch(fresh: true))),
                        ],
                      );
                    }),

                    const SizedBox(height: 120),
                  ]),
                ),
              )),
            ],
          );

    return Scaffold(
      backgroundColor: AppColors.bg,
      body: Stack(
        children: [
          mainScroll,
          if (hasPlayer) const Positioned(left: 0, right: 0, bottom: 8, child: MiniPlayer()),
        ],
      ),
    );
  }

  /// Sheet music horizontal carousel (Bản nhạc).
  List<Widget> _buildSheetSection(bool isDesktop) {
    if (_sheetImages.isEmpty) return const [];
    // Sheet music is a secondary section — keep it compact (horizontal
    // scroll thumbs) so it doesn't dominate the page. Tap any thumb to
    // open the lightbox for full-size viewing.
    final thumbH = isDesktop ? 200.0 : 160.0;
    return [
      const SizedBox(height: 16),
      SectionHeader(icon: Icons.image_outlined, title: 'Bản nhạc', count: '(${_sheetImages.length})'),
      SizedBox(
        height: thumbH,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: _sheetImages.length,
          separatorBuilder: (_, _) => const SizedBox(width: 10),
          itemBuilder: (ctx, i) => InkWell(
            onTap: () => _openSheetLightbox(i),
            borderRadius: BorderRadius.circular(8),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Container(
                decoration: BoxDecoration(border: Border.all(color: AppColors.border), color: Colors.white),
                child: CachedNetworkImage(
                  imageUrl: cdnImg((_sheetImages[i]).toString(), 350),
                  height: thumbH,
                  fit: BoxFit.contain,
                  errorWidget: (ctx, url, err) => Container(width: 140, height: thumbH, color: AppColors.surfaceLight, child: Icon(Icons.broken_image, color: AppColors.textMuted)),
                ),
              ),
            ),
          ),
        ),
      ),
    ];
  }

  List<Widget> _buildDescriptionSection(dynamic description) {
    if (description == null) return const [];
    final str = description as String;
    if (str.replaceAll(RegExp(r'<[^>]+>'), '').trim().isEmpty) return const [];
    return [
      const SizedBox(height: 16),
      const SectionHeader(icon: Icons.description_outlined, title: 'Giới thiệu'),
      _ExpandCard(
        expanded: _descExpanded,
        onToggle: () => setState(() => _descExpanded = !_descExpanded),
        child: Html(data: str, style: {'body': Style(color: AppColors.text, fontSize: FontSize(16), lineHeight: const LineHeight(1.6), margin: Margins.zero, padding: HtmlPaddings.zero)}),
      ),
    ];
  }

  final _commentsKey = GlobalKey();

  /// Only ~32 of 14k songs have a written story, but many have a long,
  /// well-liked comment from someone who remembers the song. Show the best
  /// one in the story slot (credited) instead of an empty invitation.
  Future<void> _fetchMemberStory(String type) async {
    const fields = {'song': 'song', 'folk': 'folk', 'instrumental': 'instrumental', 'poem': 'poem', 'karaoke': 'karaoke'};
    final field = fields[type];
    if (field == null) return;
    try {
      final d = await ApiClient.query(
        'query(\$id: ID!) { $field(id: \$id) { comments(first: 15, orderBy: [{column: "likes", order: DESC}]) { data { id content likes created_at user { id username avatar { url } } } } } }',
        {'id': widget.songId},
      );
      String plain(Object? h) => (h ?? '').toString().replaceAll(RegExp(r'<[^>]+>'), ' ').replaceAll(RegExp(r'&nbsp;|\s+'), ' ').trim();
      final picks = ((d[field]?['comments']?['data'] as List?) ?? const []).whereType<Map>().where((c) {
        final t = plain(c['content']);
        // A memory, not a question or a link dump.
        final low = t.toLowerCase();
        const asks = ['tìm giúp', 'tìm hộ', 'xin ad', 'nhờ ad', 'admin', 'ad ơi', 'cho hỏi', 'cho em hỏi', 'cho tôi hỏi', 'ai biết', 'xin bài', 'xin lời', 'up giúp', 'link'];
        return t.length >= 160 && (c['likes'] as num? ?? 0) >= 1 && !t.contains('http') && c['user'] != null && '?'.allMatches(t).length < 2 && !asks.any(low.contains);
      }).toList();
      if (picks.isEmpty || !mounted) return;
      final c = Map<String, dynamic>.from(picks.first);
      c['plain'] = plain(c['content']);
      setState(() => _memberStory = c);
    } catch (_) {}
  }

  List<Widget> _buildMemberStory() {
    final c = _memberStory!;
    final user = c['user'] as Map?;
    final year = (c['created_at'] ?? '').toString().split('-').first;
    final text = c['plain'].toString();
    return [
      const SizedBox(height: 20),
      Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(20)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('CÂU CHUYỆN TỪ THÀNH VIÊN', style: AppText.eyebrow),
          const SizedBox(height: 10),
          Text(
            '“$text”',
            maxLines: _storyExpanded ? null : 7,
            overflow: _storyExpanded ? null : TextOverflow.fade,
            style: body(TextStyle(fontSize: 16, height: 1.6, fontWeight: FontWeight.w500, fontStyle: FontStyle.italic, color: AppColors.text)),
          ),
          if (text.length > 320)
            TextButton(
              onPressed: () => setState(() => _storyExpanded = !_storyExpanded),
              style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: const Size(44, 40), foregroundColor: AppColors.accentLight),
              child: Text(_storyExpanded ? 'Thu gọn' : 'Đọc tiếp', style: body(TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: AppColors.accentLight))),
            ),
          const SizedBox(height: 10),
          InkWell(
            onTap: user?['id'] == null ? null : () => context.push('/user/${user!['id']}'),
            child: Row(children: [
              UserAvatar(url: user?['avatar']?['url']?.toString(), name: '${user?['username'] ?? ''}', size: 32),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  [user?['username'] ?? 'Thành viên', if (year.length == 4) year, if ((c['likes'] ?? 0) > 0) '♥ ${c['likes']}'].join(' · '),
                  style: body(TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: AppColors.textSecondary)),
                ),
              ),
            ]),
          ),
          const SizedBox(height: 6),
          TextButton.icon(
            onPressed: () {
              final ctx = _commentsKey.currentContext;
              if (ctx != null) Scrollable.ensureVisible(ctx, duration: const Duration(milliseconds: 500), curve: Curves.easeOutCubic);
            },
            style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: const Size(44, 44), foregroundColor: AppColors.accentLight),
            icon: const Icon(Icons.edit_note_rounded, size: 22),
            label: Text('Bạn cũng có kỷ niệm? Chia sẻ', style: body(TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: AppColors.accentLight))),
          ),
        ]),
      ),
    ];
  }

  bool _plainEmpty(dynamic html) => html == null || html.toString().replaceAll(RegExp(r'<[^>]+>'), '').trim().isEmpty;

  /// Most songs have no story yet (32 of 14k in 2026-11). Invite listeners
  /// who know how the song came about to share it in the comments, where
  /// BQT can pick it up for the song's description.
  List<Widget> _buildStoryInvite() => [
        const SizedBox(height: 20),
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(20)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('CÂU CHUYỆN BÀI HÁT', style: AppText.eyebrow),
            const SizedBox(height: 8),
            Text('Bạn biết hoàn cảnh ra đời, hay có kỷ niệm với bài hát này?',
                style: body(TextStyle(fontSize: 15, height: 1.55, fontWeight: FontWeight.w500, color: AppColors.text))),
            const SizedBox(height: 12),
            TextButton.icon(
              onPressed: () {
                final ctx = _commentsKey.currentContext;
                if (ctx != null) Scrollable.ensureVisible(ctx, duration: const Duration(milliseconds: 500), curve: Curves.easeOutCubic);
              },
              style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: const Size(44, 44), foregroundColor: AppColors.accentLight),
              icon: const Icon(Icons.edit_note_rounded, size: 22),
              label: Text('Chia sẻ câu chuyện', style: body(TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: AppColors.accentLight))),
            ),
          ]),
        ),
      ];

  List<Widget> _buildStorySection(dynamic story) {
    if (story == null) return const [];
    final str = story as String;
    if (str.replaceAll(RegExp(r'<[^>]+>'), '').trim().isEmpty) return const [];
    return [
      const SizedBox(height: 16),
      const SectionHeader(icon: Icons.auto_stories_outlined, title: 'Hoàn cảnh ra đời'),
      _ExpandCard(
        expanded: _storyExpanded,
        onToggle: () => setState(() => _storyExpanded = !_storyExpanded),
        child: Html(data: str, style: {'body': Style(color: AppColors.text, fontSize: FontSize(16), lineHeight: const LineHeight(1.6), margin: Margins.zero, padding: HtmlPaddings.zero)}),
      ),
    ];
  }

  List<Widget> _buildLyricsSection(dynamic lyrics, bool isCurrent) {
    if (_resolvedType == 'instrumental') return const [];
    if (lyrics == null) return const [];
    final str = lyrics as String;
    if (str.isEmpty) return const [];
    return [
      SizedBox(height: MediaQuery.sizeOf(context).width >= 900 ? 0 : 16),
      SectionHeader(
        icon: Icons.article_outlined,
        title: 'Lời bài hát',
        actionIcon: Icons.copy_outlined,
        actionText: 'Sao chép lời',
        onAction: () => _copyLyrics(str),
      ),
      _ExpandCard(
        expanded: _lyricsExpanded,
        moreLabel: 'Xem toàn bộ lời',
        onToggle: () => setState(() => _lyricsExpanded = !_lyricsExpanded),
        // Use the timed scroll viewport only when the lyrics are LRC-tagged
        // (the active line needs a fixed-height frame to centre-scroll).
        // Plain lyrics render as flowing Html so the expanded mode can grow
        // naturally — fixes the "last line clipped" issue when lyrics
        // exceed the SizedBox cap.
        child: () {
          final isLrc = RegExp(r'^\s*\[\d{1,2}:\d{2}', multiLine: true).hasMatch(str);
          if (isCurrent && isLrc) {
            return SizedBox(
              height: _lyricsExpanded ? 640 : 220,
              child: TimedLyrics(
                raw: str,
                fallback: Html(data: str, style: {'body': Style(color: AppColors.text, fontSize: FontSize(16), lineHeight: const LineHeight(1.8), margin: Margins.zero, padding: HtmlPaddings.zero)}),
              ),
            );
          }
          // Desktop reads at arm's length: lighter strokes, more air between lines.
          final desk = MediaQuery.sizeOf(context).width >= 900;
          return LyricsText(html: str, color: AppColors.text, labelColor: AppColors.accentLight, weight: desk ? FontWeight.w500 : FontWeight.w600, lineHeight: desk ? 1.7 : 1.5);
        }(),
      ),
    ];
  }

  List<Widget> _buildLyricEditorsRow(Map song) {
    // "Sửa lời" for members holding update_lyric (same editor as the CTV menu).
    final canEdit = lyricTypes.contains(_resolvedType) && context.watch<AuthProvider>().hasPermission('update_lyric');
    if (_lyricEditors.isEmpty && !canEdit) return const [];
    final editBtn = Semantics(
      button: true,
      label: 'Sửa lời',
      excludeSemantics: true,
      child: InkWell(
        onTap: () => showSongAdminSheet(context, song: Map<String, dynamic>.from(song), type: _resolvedType, onRefresh: () => _fetch(fresh: true), pick: 'lyric'),
        borderRadius: BorderRadius.circular(8),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.edit_outlined, size: 18, color: AppColors.accent),
              const SizedBox(width: 6),
              Text('Sửa lời', style: body(TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.accent))),
            ]),
          ),
        ),
      ),
    );
    if (_lyricEditors.isEmpty) return [const SizedBox(height: 10), Row(children: [editBtn])];
    return [
      const SizedBox(height: 10),
      Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SizedBox(
            width: _lyricEditors.length > 5 ? 5 * 16.0 + 16 : _lyricEditors.length * 16.0 + 8,
            height: 24,
            child: Stack(
              children: [
                for (int i = 0; i < _lyricEditors.take(5).length; i++)
                  Positioned(
                    left: i * 16.0,
                    child: Container(
                      decoration: BoxDecoration(border: Border.all(color: AppColors.bg, width: 1.5), borderRadius: BorderRadius.circular(12)),
                      child: UserAvatar(url: _lyricEditors[i]['avatar']?['url']?.toString(), name: (_lyricEditors[i]['username'] ?? '').toString(), size: 24),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text('·', style: TextStyle(color: AppColors.border)),
          const SizedBox(width: 8),
          Semantics(
            button: true,
            label: 'Lịch sử sửa lời',
            excludeSemantics: true,
            child: InkWell(
              onTap: _openLyricHistory,
              borderRadius: BorderRadius.circular(8),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Row(
                    children: [
                      Icon(Icons.access_time, size: 18, color: AppColors.textSecondary),
                      const SizedBox(width: 6),
                      Text('Lịch sử sửa lời', style: body(TextStyle(fontSize: 15, color: AppColors.textSecondary, decoration: TextDecoration.underline, decorationColor: AppColors.textMuted))),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (canEdit) ...[
            const SizedBox(width: 8),
            Text('·', style: TextStyle(color: AppColors.border)),
            const SizedBox(width: 8),
            editBtn,
          ],
        ],
      ),
    ];
  }

  /// Sections shown either inline below the main content (mobile) or in a
  /// fixed right column (desktop). Order mirrors the bcdcnt-web source.
  // Danh sách SongRow kèm đường kẻ mảnh giữa các dòng (khớp web).
  List<Widget> _relatedRows(List songs) {
    final out = <Widget>[];
    for (int i = 0; i < songs.length; i++) {
      final sg = Map<String, dynamic>.from(songs[i]);
      // Lists on the song page skip the listen count: lighter, and the
      // performers get the whole line.
      out.add(SongRow(song: sg, queue: asSongList(songs), metricKey: 'none'));
      if (i < songs.length - 1) out.add(Divider(height: 1, color: AppColors.borderSubtle, indent: 60));
    }
    return out;
  }

  List<Widget> _buildRelatedSections(List artists, List composers) {
    final widgets = <Widget>[];

    // 18. Other recordings of the same composition (same type)
    if (_sameSheet.isNotEmpty) {
      final filtered = _sameSheet.where((s) => s['file_type'] == (_resolvedType == 'karaoke' ? 'song' : _resolvedType)).toList();
      if (filtered.isNotEmpty) {
        final shown = _sameSheetExpanded ? filtered : filtered.take(5).toList();
        widgets.add(Padding(
          padding: const EdgeInsets.only(top: 16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SectionHeader(
              icon: Icons.album_outlined,
              title: _resolvedType == 'karaoke' ? 'Nghệ sĩ trình bày' : 'Nghệ sĩ khác trình bày',
              count: '${filtered.length}',
            ),
            ..._relatedRows(shown),
            if (filtered.length > 5)
              _ShowMoreButton(
                expanded: _sameSheetExpanded,
                remaining: filtered.length - 5,
                onTap: () => setState(() => _sameSheetExpanded = !_sameSheetExpanded),
              ),
          ]),
        ));
      }

      // 19. Karaoke covers (when current is a song and karaoke versions exist)
      final karaokes = _sameSheet.where((s) => s['file_type'] == 'karaoke' && !_isThisSong(s)).toList();
      if (karaokes.isNotEmpty) {
        final shown = _karaokeExpanded ? karaokes : karaokes.take(5).toList();
        widgets.add(Padding(
          padding: const EdgeInsets.only(top: 16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SectionHeader(
              icon: Icons.mic_outlined,
              title: 'Bản thu của thành viên',
              count: '(${karaokes.length})',
            ),
            ..._relatedRows(shown),
            if (karaokes.length > 5)
              _ShowMoreButton(
                expanded: _karaokeExpanded,
                remaining: karaokes.length - 5,
                onTap: () => setState(() => _karaokeExpanded = !_karaokeExpanded),
              ),
          ]),
        ));
      }
    }

    // 20. Suggestions
    if (_suggestions.isNotEmpty) {
      widgets.add(Padding(
        padding: const EdgeInsets.only(top: 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SectionHeader(
            icon: Icons.auto_awesome_outlined,
            title: 'Có thể bạn muốn nghe',
          ),
          ..._relatedRows(_suggestions),
        ]),
      ));
    }

    // 21. Songs grouped by artist — banner with artist avatar + name link
    for (final ag in _artistSongs) {
      final artist = artists.firstWhere((a) => a['id'].toString() == ag['artistId'].toString(), orElse: () => {'title': ''});
      final title = (artist['title'] ?? '').toString();
      final slug = artist['slug']?.toString();
      final songs = (ag['songs'] as List);
      widgets.add(Padding(
        padding: const EdgeInsets.only(top: 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _ArtistBanner(
            name: title,
            role: 'trình bày',
            onTap: slug != null ? () => context.push('/nghe-si/$slug') : null,
          ),
          ..._relatedRows(songs),
        ]),
      ));
    }

    // 22. Songs grouped by composer
    for (final cg in _composerSongs) {
      final composer = composers.firstWhere((c) => c['id'].toString() == cg['composerId'].toString(), orElse: () => {'title': ''});
      final title = (composer['title'] ?? '').toString();
      final slug = composer['slug']?.toString();
      final routePrefix = _resolvedType == 'folk' ? '/soan-gia' : _resolvedType == 'poem' ? '/nha-tho' : '/nhac-si';
      final songs = (cg['songs'] as List);
      // "sáng tác" cho nhạc sĩ; folk = soạn giả, poem = nhà thơ.
      final role = _resolvedType == 'folk' ? 'soạn' : _resolvedType == 'poem' ? 'sáng tác' : 'sáng tác';
      widgets.add(Padding(
        padding: const EdgeInsets.only(top: 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _ArtistBanner(
            name: title,
            role: role,
            onTap: slug != null ? () => context.push('$routePrefix/$slug') : null,
          ),
          ..._relatedRows(songs),
        ]),
      ));
    }

    return widgets;
  }

  static const _creditMuted = Color(0xADFFFFFF); // white 68%

  // Dòng tác giả trên băng (phương án B2): nhãn vai trò thẳng cột bên trái
  // (chữ mờ), tên trắng đậm bên phải, mỗi vai trò một dòng.
  _CreditLine _webCreditLine(String label, List<InlineSpan> valueSpans) => _CreditLine(label, valueSpans);


  // Link tên (nhạc sĩ/ca sĩ…) kiểu web: 16px đậm màu chữ, KHÔNG gạch chân,
  // con trỏ tay khi rê. Khác _linkRow (đỏ + gạch chân dùng cho chỗ khác).
  List<InlineSpan> _creditLinkRow(List items, String key, void Function(Map) onTap) {
    final result = <InlineSpan>[];
    for (int i = 0; i < items.length; i++) {
      if (i > 0) result.add(TextSpan(text: ', ', style: body(const TextStyle(fontSize: 16, color: _creditMuted))));
      final item = items[i];
      result.add(WidgetSpan(
        alignment: PlaceholderAlignment.baseline,
        baseline: TextBaseline.alphabetic,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => onTap(Map<String, dynamic>.from(item)),
            child: Text(item[key] ?? '', style: body(const TextStyle(fontSize: 16, height: 1.5, fontWeight: FontWeight.w800, color: Colors.white))),
          ),
        ),
      ));
    }
    return result;
  }

  List<InlineSpan> _linkRow(List items, String key, void Function(Map) onTap) {
    final result = <InlineSpan>[];
    for (int i = 0; i < items.length; i++) {
      final item = items[i];
      if (i > 0) result.add(const TextSpan(text: ', '));
      result.add(WidgetSpan(
        alignment: PlaceholderAlignment.baseline,
        baseline: TextBaseline.alphabetic,
        child: Semantics(
          link: true,
          child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => onTap(Map<String, dynamic>.from(item)),
          child: Padding(
          // Taller hit area for older fingers; the line already has room.
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Text(
            item[key] ?? '',
            style: body(TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.accentFg)),
          ),
          ),
        ),
        ),
      ));
    }
    return result;
  }

  String _formatDate(String? iso) {
    if (iso == null) return '';
    final d = DateTime.tryParse(iso);
    if (d == null) return '';
    return '${d.day}/${d.month}/${d.year}';
  }
}

/// One credit row on the phone: muted label in a fixed column, the names
/// (red, tappable) beside it, wrapping under themselves.
class _MetaLine extends StatelessWidget {
  final String label;
  final List<InlineSpan> children;
  const _MetaLine({required this.label, required this.children});

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(
          width: scaler.scale(78),
          child: Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(label, style: body(TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.textMuted))),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: RichText(
            textScaler: scaler,
            text: TextSpan(
              style: body(TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.textSecondary, height: 1.45)),
              children: children,
            ),
          ),
        ),
      ]),
    );
  }
}

/// Header nhóm bài theo nghệ sĩ/nhạc sĩ: tiêu đề mục chuẩn 20/800 "Do [tên]
/// trình bày / sáng tác" + link đỏ "Xem tất cả" mở trang người đó.
class _ArtistBanner extends StatelessWidget {
  final String name;
  final String role; // "trình bày" (ca sĩ) | "sáng tác" (nhạc sĩ)
  final VoidCallback? onTap;

  const _ArtistBanner({
    required this.name,
    required this.role,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Row(children: [
          Expanded(
            child: Text('Do $name $role', maxLines: 1, overflow: TextOverflow.ellipsis, style: display(TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: AppColors.text, height: 1.2))),
          ),
          if (onTap != null)
            Semantics(
              button: true,
              label: 'Xem tất cả bài $name $role',
              excludeSemantics: true,
              child: TextButton(
                onPressed: onTap,
                style: TextButton.styleFrom(minimumSize: const Size(48, 48), padding: const EdgeInsets.symmetric(horizontal: 8), foregroundColor: AppColors.accentLight),
                child: Text('Xem tất cả', style: body(TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: AppColors.accentLight))),
              ),
            ),
        ]),
      ),
    );
  }
}

class _ExpandCard extends StatefulWidget {
  final Widget child;
  final bool expanded;
  final VoidCallback onToggle;
  /// Button text when collapsed ("Xem toàn bộ lời", "Đọc tiếp").
  final String moreLabel;
  const _ExpandCard({required this.child, required this.expanded, required this.onToggle, this.moreLabel = 'Đọc tiếp'});

  @override
  State<_ExpandCard> createState() => _ExpandCardState();
}

class _ExpandCardState extends State<_ExpandCard> {
  static const _collapsed = 280.0;
  final _measureKey = GlobalKey();
  // Short text is shown whole: no fade, no button that hides nothing.
  bool? _fits;

  void _measure() {
    final box = _measureKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final fits = box.size.height <= _collapsed + 24;
    if (fits != _fits && mounted) setState(() => _fits = fits);
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
    final content = KeyedSubtree(key: _measureKey, child: widget.child);
    if (_fits == true) return content;
    // Text sits straight on the page; collapsed it shows the first part and
    // fades out above the button.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AnimatedSize(
          duration: const Duration(milliseconds: 300),
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: widget.expanded ? double.infinity : _collapsed),
            child: widget.expanded
                ? content
                : ShaderMask(
                    shaderCallback: (r) => const LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, stops: [0.7, 1], colors: [Colors.white, Colors.transparent]).createShader(r),
                    blendMode: BlendMode.dstIn,
                    // Lets the text lay out at its natural height (so it can
                    // be measured) and just clips it while collapsed.
                    child: SingleChildScrollView(physics: const NeverScrollableScrollPhysics(), child: content),
                  ),
          ),
        ),
        TextButton.icon(
          onPressed: () {
            final wasExpanded = widget.expanded;
            widget.onToggle();
            // Collapsing a long text: bring its start back into view.
            if (wasExpanded) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                final ctx = _measureKey.currentContext;
                if (ctx != null && ctx.mounted) Scrollable.ensureVisible(ctx, duration: const Duration(milliseconds: 300), alignment: 0.1);
              });
            }
          },
          style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: const Size(48, 48), foregroundColor: AppColors.accentLight),
          icon: Icon(widget.expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 22),
          label: Text(widget.expanded ? 'Thu gọn' : widget.moreLabel, style: body(TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: AppColors.accentLight))),
        ),
      ],
    );
  }
}

class _ShowMoreButton extends StatelessWidget {
  final bool expanded;
  final int remaining;
  final VoidCallback onTap;
  const _ShowMoreButton({required this.expanded, required this.remaining, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        margin: const EdgeInsets.only(top: 6),
        constraints: const BoxConstraints(minHeight: 48),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: AppColors.surfaceLight,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AppColors.border),
        ),
        alignment: Alignment.center,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              expanded ? 'Thu gọn' : 'Xem thêm ($remaining bài)',
              style: body(TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.accentLight)),
            ),
            const SizedBox(width: 6),
            Icon(expanded ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down, size: 22, color: AppColors.accentLight),
          ],
        ),
      ),
    ),
    );
  }
}

String _formatIntStatic(dynamic v) {
  if (v == null) return '0';
  final n = (v is num) ? v.toInt() : int.tryParse(v.toString()) ?? 0;
  final s = n.abs().toString();
  final buf = StringBuffer();
  for (int i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) buf.write('.');
    buf.write(s[i]);
  }
  return n < 0 ? '-$buf' : buf.toString();
}

String _typeLabelFor(String t) {
  switch (t) {
    case 'song': return 'Tân nhạc';
    case 'folk': return 'Dân ca';
    case 'instrumental': return 'Khí nhạc';
    case 'poem': return 'Tiếng thơ';
    case 'karaoke': return 'Bản thu';
    default: return 'Bài hát';
  }
}

/// Apple-Music-style desktop hero: square artwork left, info column right
/// (type label, hero title, subtitle, artist row, stats, labelled action
/// cluster, optional meta content). Replaces the cinematic banner + stacked
/// title + standalone play CTA we used for mobile.
///
/// [metaContent] is an optional slot rendered below the action cluster —
/// caller passes composers/poets/upload date/tags etc. so they fill the
/// right-of-artwork dead space instead of stacking below the hero.
class _DesktopHero extends StatelessWidget {
  final Map<String, dynamic> song;
  final List artists;
  final String resolvedType;
  final bool isLoved;
  final int loveCount;
  final List loves;
  final bool hasUploads;
  final bool isCurrent;
  final bool isPlaying;
  final VoidCallback onPlay;
  final VoidCallback onLove;
  final VoidCallback onDownload;
  final VoidCallback onAddToPlaylist;
  final VoidCallback onShare;
  final VoidCallback? onHistory;
  final List<SongAdminItem> ctvItems;
  final void Function(String key)? onCtv;
  final VoidCallback? onShowLovers;
  final void Function(Map artist) onArtistTap;
  final VoidCallback? onArtworkTap;
  final Widget? metaContent;
  // Dòng tác giả (Sáng tác/Thơ/Trình bày…), hiện trong băng ngay dưới tên bài.
  final Widget? credits;
  // Ngày đăng — hiện trong dòng stats (khớp web).
  final String? uploadDate;
  // Bài video: thay ô artwork bằng hình đồng bộ với trình phát nhạc.
  final Widget? videoPlayer;

  const _DesktopHero({
    required this.song,
    required this.artists,
    required this.resolvedType,
    required this.isLoved,
    required this.loveCount,
    this.loves = const [],
    required this.hasUploads,
    required this.isCurrent,
    required this.isPlaying,
    required this.onPlay,
    required this.onLove,
    required this.onDownload,
    required this.onAddToPlaylist,
    required this.onShare,
    this.onHistory,
    this.ctvItems = const [],
    this.onCtv,
    this.onShowLovers,
    required this.onArtistTap,
    this.onArtworkTap,
    this.metaContent,
    this.credits,
    this.uploadDate,
    this.videoPlayer,
  });

  @override
  Widget build(BuildContext context) {
    final thumb = song['thumbnail']?['url'];
    final subtitle = song['subtitle'] as String?;
    final views = song['views'] ?? 0;
    final downloads = song['downloads'] ?? 0;
    final showPause = isCurrent && isPlaying;

    final year = '${song['sheet']?['year'] ?? ''}'.trim();
    // Same line as the phone: TÂN NHẠC · 1992 · bản 1.
    var note = (subtitle ?? '').trim();
    if (note.startsWith('(') && note.endsWith(')')) note = note.substring(1, note.length - 1).trim();
    // "Hồ sơ hiện vật": a dark band made from the song's own picture
    // (blurred, tinted) with the cover, title, credits (one role per line)
    // and the main actions on it; tags follow on the page below.
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(24),
          child: Stack(children: [
            Positioned.fill(child: Container(color: AppColors.band)),
            if (thumb != null)
              Positioned.fill(
                child: ImageFiltered(
                  imageFilter: ui.ImageFilter.blur(sigmaX: 28, sigmaY: 28),
                  child: NetImage(url: thumb.toString(), tint: true),
                ),
              ),
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [AppColors.band.withValues(alpha: 0.35), AppColors.band.withValues(alpha: 0.90)])),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(28),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (videoPlayer != null)
                  SizedBox(width: 400, child: ClipRRect(borderRadius: BorderRadius.circular(16), child: videoPlayer!))
                else
                  MouseRegion(
                    cursor: onArtworkTap != null ? SystemMouseCursors.click : MouseCursor.defer,
                    child: GestureDetector(
                      onTap: onArtworkTap,
                      child: Container(
                        width: 220, height: 220,
                        decoration: BoxDecoration(borderRadius: BorderRadius.circular(18), boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.35), blurRadius: 30, offset: const Offset(0, 14))]),
                        child: ClipRRect(borderRadius: BorderRadius.circular(18), child: SongCover(song: song, size: 220, radius: 0)),
                      ),
                    ),
                  ),
                const SizedBox(width: 28),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                    Text.rich(
                      TextSpan(children: [
                        TextSpan(text: [_typeLabelFor(resolvedType), if (year.isNotEmpty && year != '0') year].join(' · ').toUpperCase()),
                        if (note.isNotEmpty) TextSpan(text: ' · $note', style: const TextStyle(letterSpacing: 0.3)),
                      ]),
                      style: body(const TextStyle(fontSize: 13, letterSpacing: 1, fontWeight: FontWeight.w800, color: Color(0xFFF6E8DE))),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      song['title'] ?? '',
                      maxLines: 2, overflow: TextOverflow.ellipsis,
                      style: display(const TextStyle(fontSize: 44, fontWeight: FontWeight.w800, color: Colors.white, height: 1.08, letterSpacing: -0.9)),
                    ),
                    if (credits != null) ...[
                      const SizedBox(height: 10),
                      credits!,
                    ],
                    const SizedBox(height: 18),
                    // Action cluster
                    Wrap(spacing: 10, runSpacing: 10, children: [
                      _PrimaryActionPill(
                        icon: showPause ? Icons.pause : Icons.play_arrow,
                        label: showPause ? 'Tạm dừng' : (isCurrent ? 'Tiếp tục' : 'Phát'),
                        onTap: onPlay,
                        primary: true,
                      ),
                      _PrimaryActionPill(
                        icon: isLoved ? Icons.favorite : Icons.favorite_border,
                        // The count is told by the names line below.
                        label: 'Yêu thích',
                        onTap: onLove,
                        activeAccent: isLoved,
                      ),
                      _PrimaryActionPill(icon: Icons.download_for_offline_rounded, label: 'Tải về', onTap: onDownload),
                      // Overflow — Playlist + Chia sẻ + Lịch sử vào menu "..." để
                      // hàng nút gọn 4 nút giống web.
                      _OverflowActionPill(onShare: onShare, onHistory: onHistory, onAddToPlaylist: onAddToPlaylist, ctvItems: ctvItems, onCtv: onCtv),
                    ]),
                    // Who liked it, beside the Thích button it belongs to.
                    if (loves.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      InkWell(
                        onTap: onShowLovers,
                        borderRadius: BorderRadius.circular(6),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          SizedBox(
                            height: 28,
                            width: 28 + (loves.length.clamp(1, 4) - 1) * 20.0,
                            child: Stack(children: [
                              for (int i = 0; i < loves.length.clamp(0, 4); i++)
                                Positioned(
                                  left: i * 20.0,
                                  // Hover → that person's name (as drawn on the canvas).
                                  child: Tooltip(
                                    message: _LoverAvatar.nameOf(loves[i]),
                                    preferBelow: false,
                                    verticalOffset: 20,
                                    waitDuration: const Duration(milliseconds: 150),
                                    decoration: BoxDecoration(color: const Color(0xFF161112), borderRadius: BorderRadius.circular(8)),
                                    textStyle: body(const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Colors.white)),
                                    child: Container(
                                      width: 28, height: 28,
                                      decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: const Color(0xE6FFFFFF), width: 2), color: AppColors.surfaceLight),
                                      child: ClipOval(child: _LoverAvatar(love: loves[i])),
                                    ),
                                  ),
                                ),
                            ]),
                          ),
                          const SizedBox(width: 8),
                          Text.rich(_loversLine(loves, loveCount), style: body(const TextStyle(fontSize: 14, color: Color(0xD9FFFFFF)))),
                        ]),
                      ),
                    ],
                  ]),
                ),
              ]),
            ),
          ]),
        ),
        const SizedBox(height: 18),
        if (metaContent != null) ...[
          const SizedBox(height: 8),
          metaContent!,
        ],
      ]),
    );
  }
}

/// "Hà, Minh và 59 người khác đã thích": up to three names when that is
/// everyone, else two names and the rest as a number.
TextSpan _loversLine(List loves, int total) {
  final names = [
    for (final l in loves)
      if (l is Map && '${l['user']?['username'] ?? ''}'.trim().isNotEmpty) '${l['user']['username']}'.trim(),
  ];
  total = total < names.length ? names.length : total;
  const bold = TextStyle(fontWeight: FontWeight.w800, color: Colors.white);
  if (names.isEmpty) return const TextSpan(text: 'đã thích');
  final shown = total <= 3 ? names.take(3).toList() : names.take(2).toList();
  final rest = total - shown.length;
  final parts = <InlineSpan>[];
  for (var i = 0; i < shown.length; i++) {
    if (i > 0) parts.add(TextSpan(text: rest == 0 && i == shown.length - 1 ? ' và ' : ', '));
    parts.add(TextSpan(text: shown[i], style: bold));
  }
  if (rest > 0) {
    parts.add(const TextSpan(text: ' và '));
    // Looks like what it is: the way into the full list (the row opens it).
    parts.add(TextSpan(
      text: '${formatInt(rest)} người khác',
      style: const TextStyle(fontWeight: FontWeight.w700, color: Colors.white, decoration: TextDecoration.underline, decorationColor: Color(0x99FFFFFF)),
    ));
  }
  parts.add(const TextSpan(text: ' đã thích'));
  return TextSpan(children: parts);
}

/// Mobile fallback hero — keeps the previous full-bleed banner UX since it
/// reads better on a narrow viewport than the desktop split layout.
class _LoverAvatar extends StatelessWidget {
  final dynamic love;
  const _LoverAvatar({required this.love});
  static String nameOf(dynamic love) {
    final user = love is Map ? love['user'] as Map? : null;
    return user?['username']?.toString() ?? '';
  }

  @override
  Widget build(BuildContext context) {
    final user = love is Map ? love['user'] as Map? : null;
    final url = user?['avatar']?['url']?.toString();
    final name = user?['username']?.toString() ?? '?';
    if (url != null && url.isNotEmpty) {
      return CachedNetworkImage(imageUrl: cdnImg((url).toString(), 70), width: 28, height: 28, fit: BoxFit.cover, errorWidget: (_, _, _) => _initial(name));
    }
    return _initial(name);
  }

  // Each person keeps one colour, so neighbouring initials don't merge.
  static const _tints = [Color(0xFFB8892F), Color(0xFF1F4F6E), Color(0xFF2F8A5E), Color(0xFF8A5A34), Color(0xFF6B4E9B), Color(0xFFB0473A)];
  Widget _initial(String name) => Container(
        color: _tints[name.codeUnits.fold<int>(0, (a, c) => a + c) % _tints.length],
        alignment: Alignment.center,
        child: Text(name.isNotEmpty ? name.substring(0, 1).toUpperCase() : '?', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Colors.white)),
      );
}

class _PrimaryActionPill extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool primary;
  final bool activeAccent;

  const _PrimaryActionPill({
    required this.icon,
    required this.label,
    required this.onTap,
    this.primary = false,
    this.activeAccent = false,
  });

  @override
  Widget build(BuildContext context) {
    // On the dark band: solid wine for play, white pills for the rest.
    // The pills stay white in every colour set, so their text stays dark.
    final fg = primary ? Colors.white : (activeAccent ? AppColors.wine : const Color(0xFF161112));
    final bgColor = primary ? AppColors.wine : Colors.white;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(24),
        child: Container(
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 18),
          decoration: BoxDecoration(color: bgColor, borderRadius: BorderRadius.circular(22)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 20, color: activeAccent ? AppColors.loveOnWhite : fg),
            const SizedBox(width: 8),
            Text(label, style: body(TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: fg))),
          ]),
        ),
      ),
    );
  }
}

/// Overflow pill (...) — bundles low-priority actions (Chia sẻ, Lịch sử)
/// into a popup menu so the visible action cluster stays at 4 pills.
class _OverflowActionPill extends StatelessWidget {
  final VoidCallback onShare;
  final VoidCallback? onHistory;
  final VoidCallback? onAddToPlaylist;
  final List<SongAdminItem> ctvItems;
  final void Function(String key)? onCtv;

  const _OverflowActionPill({required this.onShare, this.onHistory, this.onAddToPlaylist, this.ctvItems = const [], this.onCtv});

  @override
  Widget build(BuildContext context) {
    Future<void> open() async {
      final v = await showDesktopMenu<String>(context, [
        if (onAddToPlaylist != null) const MenuEntry('playlist', 'Thêm vào playlist', Icons.playlist_add_rounded),
        const MenuEntry('share', 'Chia sẻ', Icons.ios_share_rounded),
        if (onHistory != null) const MenuEntry('history', 'Lịch sử bản thu', Icons.history_rounded),
        // CTV tools, only for members holding a CTV permission.
        if (onCtv != null)
          for (final (i, a) in ctvItems.indexed)
            MenuEntry('ctv:${a.key}', a.label, a.icon, color: a.danger ? AppColors.error : null, group: 1, heading: i == 0 ? 'CÔNG CỤ CTV' : null),
      ]);
      if (v == 'playlist') onAddToPlaylist?.call();
      if (v == 'share') onShare();
      if (v == 'history') onHistory?.call();
      if (v != null && v.startsWith('ctv:')) onCtv?.call(v.substring(4));
    }

    return Material(
      color: Colors.white,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: open,
        child: const SizedBox(width: 44, height: 44, child: Icon(Icons.more_horiz, size: 22, color: Color(0xFF161112))),
      ),
    );
  }
}


/// Phone header (canvas BaiHat_DauTrang_PA, 12/11): a square picture the
/// width of the page, then kind · year · note on one small line and the
/// title. No picture: a wine-red sleeve with a record's grooves, no words.
class _MobileHeader extends StatelessWidget {
  final Map<String, dynamic> song;
  final String? thumb;
  final String kind;
  final String? year;
  final Widget? videoPlayer;
  final VoidCallback? onArtworkTap;
  const _MobileHeader({required this.song, required this.thumb, required this.kind, this.year, this.videoPlayer, this.onArtworkTap});

  @override
  Widget build(BuildContext context) {
    final title = (song['title'] ?? '').toString();
    var note = (song['subtitle'] ?? '').toString().trim();
    if (note.startsWith('(') && note.endsWith(')')) note = note.substring(1, note.length - 1).trim();
    final head = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text.rich(
          TextSpan(children: [
            TextSpan(text: [kind, if (year != null) year!].join(' · ').toUpperCase()),
            if (note.isNotEmpty)
              TextSpan(text: ' · $note', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, letterSpacing: 0.2)),
          ]),
          style: body(TextStyle(fontSize: 11, height: 1.5, fontWeight: FontWeight.w800, letterSpacing: 1.1, color: AppColors.textMuted)),
        ),
        const SizedBox(height: 4),
        Text(noOrphan(title), style: display(TextStyle(fontSize: 26, height: 1.15, fontWeight: FontWeight.w800, letterSpacing: -0.4, color: AppColors.text))),
      ],
    );
    final Widget picture;
    if (videoPlayer != null) {
      picture = ClipRRect(borderRadius: BorderRadius.circular(18), child: videoPlayer!);
    } else {
      final thumb = this.thumb;
      final sleeve = const _RecordSleeve();
      picture = GestureDetector(
        onTap: thumb == null || thumb.isEmpty ? null : onArtworkTap,
        child: AspectRatio(
          aspectRatio: 1,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(18),
            child: thumb == null || thumb.isEmpty
                ? sleeve
                // Tap the picture to see it large; no ⤢ badge on it.
                : CachedNetworkImage(
                    imageUrl: cdnImg(thumb, 900),
                    fit: BoxFit.cover,
                    placeholder: (_, _) => Container(color: AppColors.surfaceLight),
                    errorWidget: (_, _, _) => sleeve,
                  ),
          ),
        ),
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      picture,
      const SizedBox(height: 16),
      head,
    ]);
  }
}

/// Stand-in for a missing picture: wine-red paper and a record's grooves
/// rising from the lower-right corner. No words — the title sits below.
class _RecordSleeve extends StatelessWidget {
  const _RecordSleeve();

  @override
  Widget build(BuildContext context) => const DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment(-0.6, -1),
            end: Alignment(0.6, 1),
            colors: [Color(0xFF9B2C27), Color(0xFF7A1A1B), Color(0xFF5A1213)],
            stops: [0, 0.5, 1],
          ),
        ),
        child: CustomPaint(painter: _GroovesPainter(), child: SizedBox.expand()),
      );
}

class _GroovesPainter extends CustomPainter {
  const _GroovesPainter();

  // (diameter as a share of the side, opacity): drawn on a 350 side first.
  static const _rings = [(1.6, .16), (1.457, .11), (1.329, .19), (1.2, .10), (1.086, .16), (.971, .09), (.857, .14), (.749, .08), (.646, .12), (.549, .07)];

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final c = Offset(size.width - s * .2, size.height - s * .2);
    for (final (d, a) in _rings) {
      canvas.drawCircle(c, s * d / 2, Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = const Color(0xFFFFECE6).withValues(alpha: a));
    }
    // A soft sheen from the top-left, like light on a paper sleeve.
    canvas.drawRect(Offset.zero & size, Paint()
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.center,
        colors: [Colors.white.withValues(alpha: .10), Colors.white.withValues(alpha: 0)],
      ).createShader(Offset.zero & size));
  }

  @override
  bool shouldRepaint(_GroovesPainter old) => false;
}

/// One "Nhãn  Giá trị" line of the desktop hero. Lines are laid out together
/// by [table] so the label column fits the longest label ("Đệm đàn đáy"),
/// never narrower than the old 96 px.
class _CreditLine extends StatelessWidget {
  final String label;
  final List<InlineSpan> valueSpans;
  const _CreditLine(this.label, this.valueSpans);

  static const _style = TextStyle(fontSize: 16, height: 1.5);

  // "Lời: phỏng thơ": nhãn "Lời", phần sau dấu ":" đứng đầu giá trị.
  String get _head { final i = label.indexOf(':'); return i < 0 ? label : label.substring(0, i).trim(); }
  String get _lead { final i = label.indexOf(':'); return i < 0 ? '' : label.substring(i + 1).trim(); }

  Widget _label() => Padding(
        padding: const EdgeInsets.only(right: 12, bottom: 2),
        child: Text(_head, maxLines: 1, softWrap: false, style: body(_style.copyWith(fontWeight: FontWeight.w600, color: _SongDetailScreenState._creditMuted))),
      );

  Widget _value(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 2),
        child: RichText(
          textScaler: MediaQuery.textScalerOf(context),
          text: TextSpan(style: body(_style.copyWith(fontWeight: FontWeight.w800, color: Colors.white)), children: [
            if (_lead.isNotEmpty) TextSpan(text: '$_lead '),
            ...valueSpans,
          ]),
        ),
      );

  static Widget table(BuildContext context, Iterable<_CreditLine> lines) => Table(
        columnWidths: const {0: MaxColumnWidth(FixedColumnWidth(96), IntrinsicColumnWidth()), 1: FlexColumnWidth()},
        defaultVerticalAlignment: TableCellVerticalAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [for (final l in lines) TableRow(children: [l._label(), l._value(context)])],
      );

  @override
  Widget build(BuildContext context) => table(context, [this]);
}

