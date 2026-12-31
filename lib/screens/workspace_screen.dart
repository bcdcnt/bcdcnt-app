import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../constants/theme.dart';
import '../services/api.dart';
import '../services/auth.dart';
import '../services/friendly_error.dart';
import '../services/player.dart';
import '../services/upload_types.dart';
import '../widgets/desktop_page.dart' show DeskInset, isDesk;
import '../widgets/ui.dart';
import '../widgets/waveform_player.dart';
import '../widgets/same_recordings.dart';
import '../widgets/replace_compare.dart';
import '../widgets/same_sheets.dart';
import '../widgets/upload_thread.dart';
import '../widgets/upload_video_frame.dart';

/// "Bàn làm việc" (BQT: manage_upload, or manage_username for renames): what BQT has to do,
/// in one place — queues with counts | list | detail. Uploads get the
/// recording, the details sent checked against the archive, a possible-
/// duplicate warning and the decision (A duyệt, N chưa chắc, R từ chối);
/// the other queues (bản nhạc thiếu, tag, yêu cầu, bình luận, mất file)
/// point at the page to fix. J/K: next/previous everywhere.
/// On a phone (< 900 wide) the three columns become three steps: queues →
/// list → one item, with the same decisions (góp ý: duyệt bài trên mobile).
class WorkspaceScreen extends StatefulWidget {
  /// Queue (and sort) to open on (`/ban-lam-viec?q=no_tag&s=new`), e.g. from the home strip.
  final String? queue;
  final String? sort;
  /// Item of [queue] to open straight away (`?q=pending&id=123`), e.g. from
  /// a notification; told if it was already dealt with.
  final String? item;
  const WorkspaceScreen({super.key, this.queue, this.sort, this.item});
  @override
  State<WorkspaceScreen> createState() => _WorkspaceScreenState();
}

/// (key, label, list title). The first group is the work; "Đã xử lý" keeps
/// the decided uploads at hand.
const _todo = [
  ('pending', 'Bài gửi chờ duyệt', 'Bài gửi'),
  ('doc_request', 'Xử lý yêu cầu', 'Yêu cầu'),
  ('comment_pending', 'Bình luận chờ duyệt', 'Bình luận'),
  ('username', 'Đổi tên tài khoản', 'Yêu cầu đổi tên'),
  ('no_year', 'Thiếu năm sáng tác', 'Bản nhạc'),
  ('no_score', 'Thiếu bản nhạc', 'Bản nhạc'),
  ('no_tag', 'Thiếu tag', 'Bản nhạc'),
  ('no_image', 'Thiếu ảnh minh hoạ', 'Bài hát'),
  ('no_lyric', 'Thiếu lời', 'Bài hát'),
  ('lost_file', 'Mất dữ liệu', 'Bài hát'),
];
const _done = [
  ('not_sure', 'Chưa chắc chắn', 'Bài gửi'),
  ('rejected', 'Đã từ chối', 'Bài gửi'),
  ('approved', 'Đã duyệt', 'Bài gửi'),
];
const _uploadQueues = {'pending', 'not_sure', 'rejected', 'approved'};

/// Server filter / list query per queue (not uploads).
/// The song's year of composition lives on its sheet.
const _noYearWhere = '{OR: [{column: "year", operator: IS_NULL}, {column: "year", value: 0}]}';
const _noScoreWhere = '{OR: [{column: "content", operator: IS_NULL}, {column: "content", value: ""}]}';
const _requestWhere = '{AND: [{column: "is_request", value: 1}, {OR: [{column: "request_status", operator: IS_NULL}, {column: "request_status", operator: IN, value: ["processing", "need_more_info"]}]}]}';
/// Songs still without a picture / lyrics, whole catalogue (the home
/// "Nhờ bạn giúp sức" strip shows the same totals).
const _noImageWhere = '{column: "image_id", operator: IS_NULL}';
const _noLyricWhere = '{OR: [{column: "content", operator: IS_NULL}, {column: "content", value: ""}]}';
const _usernameWhere = '{column: "status", value: "pending"}';
const _commentObj = '__typename ... on Song { id title } ... on Folk { id title } ... on Instrumental { id title } ... on Poem { id title } ... on Karaoke { id title } ... on Sheet { id title }'
    ' ... on Composer { id title slug } ... on Artist { id title slug } ... on Poet { id title slug } ... on Recomposer { id title slug }'
    ' ... on Document { id title } ... on Discussion { id title } ... on Playlist { id title }';
/// Pages other than recordings/sheets that carry comments → their app route.
const _personPaths = {'Composer': 'nhac-si', 'Artist': 'nghe-si', 'Poet': 'nha-tho', 'Recomposer': 'soan-gia'};
const _idPaths = {'Document': 'tu-lieu/chi-tiet', 'Discussion': 'thao-luan', 'Playlist': 'playlist'};
const _fileTypes = {'Song': 'song', 'Folk': 'folk', 'Instrumental': 'instrumental', 'Poem': 'poem', 'Karaoke': 'karaoke'};

class _WorkspaceScreenState extends State<WorkspaceScreen> {
  // A link to a queue not listed lands on the uploads.
  late String _queue = [..._todo, ..._done].any((q) => q.$1 == widget.queue && _allowed(q.$1))
      ? widget.queue!
      : (_auth.hasPermission('manage_upload') ? 'pending' : 'username');
  final Map<String, int> _counts = {};
  List<Map<String, dynamic>> _items = [];
  int _sel = 0;
  bool _loading = true;
  bool _busy = false;
  int? _dupes;
  /// Newest first; the sheet queues also offer "Xem nhiều nhất".
  late String _sort = widget.sort ?? ((widget.queue == 'no_score' || widget.queue == 'no_tag' || widget.queue == 'no_year') ? 'views' : 'new');
  /// Upload detail: name → found in the archive (null while asking).
  final Map<String, bool> _inKho = {};
  final _focus = FocusNode();
  /// Trao đổi column: the member's choice (saved), else open from 1600px.
  bool? _threadPref;
  /// Lời gửi kèm: long lyrics start folded to [_lyricsFold] lines.
  bool _lyricsOpen = false;
  static const _lyricsFold = 8;

  bool get _isUpload => _uploadQueues.contains(_queue);
  bool get _isSheet => _queue == 'no_score' || _queue == 'no_tag' || _queue == 'no_year';
  bool get _isSong => _queue == 'lost_file' || _queue == 'no_image' || _queue == 'no_lyric';
  bool get _isComment => _queue == 'doc_request' || _queue == 'comment_pending';
  /// Held comments are approved by those with manage_comment (API @can).
  bool get _canComments => _auth.hasPermission('manage_comment');
  /// Rename requests are decided by those with manage_username (API @can).
  bool get _canUsername => _auth.hasPermission('manage_username');
  bool get _isUsername => _queue == 'username';
  /// Whether this member may work [k].
  bool _allowed(String k) => switch (k) {
        'comment_pending' => _canComments,
        'username' => _canUsername,
        _ => _auth.hasPermission('manage_upload'),
      };

  /// Phone layout: 0 the queues, 1 a queue's list, 2 one item. A link to a
  /// queue (`?q=username`) opens on its list.
  late int _step = widget.queue != null && _queue == widget.queue ? 1 : 0;
  bool get _phone => !isDesk(context);
  double get _titleSize => _phone ? 23 : 30;
  double get _labelW => _phone ? 96 : 130;
  /// Button label with its shortcut, which a phone has no keyboard for.
  String _k(String label, String key) => _phone ? label : '$label ($key)';
  /// "Bỏ kiểm duyệt tài khoản này khi duyệt" (per comment on screen).
  bool _unmoderate = false;

  static const _fields = 'id title content note source type composers artists poets recomposers accompanists accompaniment_instrument year record_year link status reason created_at user { id username avatar { url } } thumbnail { url } file { id audio_url video_url duration bitrate is_hq } talk: comments(first: 1, orderBy: [{column: "id", order: DESC}], where: {column: "status", operator: NEQ, value: 2}) { paginatorInfo { total } data { user { id } } } object { __typename ... on Song { id title slug artists(first: 3) { data { title } } file { id audio_url duration bitrate is_hq user { username } } sheet { composers(first: 3) { data { title } } } } }';


  @override
  void initState() {
    super.initState();
    // Shortcuts listen app-wide while this page is on top, so they keep
    // working when the keyboard focus fell out of the page (a closed panel).
    HardwareKeyboard.instance.addHandler(_onHardwareKey);
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
    SharedPreferences.getInstance().then((p) {
      final v = p.getBool('workspace_thread_open');
      if (v != null && mounted) setState(() => _threadPref = v);
    });
  }

  @override
  void dispose() {
    // Leaving within the "Hoàn tác" window: the approval still goes through.
    final h = _held;
    if (h != null) {
      h.timer.cancel();
      h.auth.authedMutate(_approveMutation, {'id': '${h.u['id']}', 'action': 'approve'}).catchError((_) => <String, dynamic>{});
    }
    HardwareKeyboard.instance.removeHandler(_onHardwareKey);
    _focus.dispose();
    super.dispose();
  }

  AuthProvider get _auth => context.read<AuthProvider>();

  /// Opened straight from a link at launch, the session may still be
  /// loading: wait for it, or the permissions (and every ask) come up empty.
  Future<void> _start() async {
    final auth = _auth;
    if (auth.loading) {
      final done = Completer<void>();
      void check() { if (!auth.loading && !done.isCompleted) done.complete(); }
      auth.addListener(check);
      await done.future;
      auth.removeListener(check);
    }
    if (!mounted) return;
    _loadCounts();
    _load();
  }

  Future<void> _loadCounts() async {
    int n(dynamic v) => (v?['paginatorInfo']?['total'] as num?)?.toInt() ?? 0;
    final canUploads = _auth.hasPermission('manage_upload');
    final uploads = [for (final k in _uploadQueues) '$k: uploads(first: 1, where: {column: "status", value: "$k"}) { paginatorInfo { total } }'];
    // Two asks: an API without one of the newer filters must not cost the
    // upload counts.
    final others = {
      if (canUploads) ...{
        'no_year': 'sheets(first: 1, where: $_noYearWhere)',
        'no_score': 'sheets(first: 1, where: $_noScoreWhere)',
        'no_tag': 'sheets(first: 1, untagged: true)',
        'doc_request': 'comments(first: 1, where: $_requestWhere)',
        'lost_file': 'songs(first: 1, where: {column: "empty_file", value: 1})',
        'no_image': 'songs(first: 1, where: $_noImageWhere)',
        'no_lyric': 'songs(first: 1, where: $_noLyricWhere)',
      },
      if (_canComments) 'comment_pending': 'pendingComments(first: 1)',
      if (_canUsername) 'username': 'changeUsernameRequests(first: 1, where: $_usernameWhere)',
    };
    Future<void> ask(Iterable<String> keys, String q) async {
      try {
        final d = await _auth.authedQuery('query { $q }', null, true);
        if (mounted) setState(() { for (final k in keys) { _counts[k] = n(d[k]); } });
        // The side menu badge: uploads + held comments, as the menu counts them.
        if (keys.contains('pending') || keys.contains('comment_pending')) pendingUploads.value = (_counts['pending'] ?? 0) + (_counts['comment_pending'] ?? 0);
      } catch (_) {}
    }
    await Future.wait([
      if (canUploads) ask(_uploadQueues, uploads.join(' ')),
      for (final e in others.entries) ask([e.key], '${e.key}: ${e.value} { paginatorInfo { total } }'),
    ]);
  }

  Future<void> _load() async {
    // A held approval must reach the server before the list is asked again.
    await _sendHeld();
    if (!mounted) return;
    final queue = _queue;
    setState(() { _loading = true; _items = []; _sel = 0; _dupes = null; });
    final order = _sort == 'views' ? '{column: "views", order: DESC}' : '{column: "id", order: ${_sort == 'old' ? 'ASC' : 'DESC'}}';
    const people = '{ data { title } }';
    final (root, q) = switch (queue) {
      'no_year' => ('sheets', 'sheets(first: 40, where: $_noYearWhere, orderBy: [$order]) { data { id title views year composers(first: 3) $people songs(first: 1) { paginatorInfo { total } } } }'),
      'no_score' => ('sheets', 'sheets(first: 40, where: $_noScoreWhere, orderBy: [$order]) { data { id title views year composers(first: 3) $people songs(first: 1) { paginatorInfo { total } } } }'),
      'no_tag' => ('sheets', 'sheets(first: 40, untagged: true, orderBy: [$order]) { data { id title views year composers(first: 3) $people songs(first: 1) { paginatorInfo { total } } } }'),
      'lost_file' => ('songs', 'songs(first: 40, where: {column: "empty_file", value: 1}, orderBy: [$order]) { data { id title views record_year thumbnail { url } artists(first: 3) $people sheet { year composers(first: 3) $people } } }'),
      'no_image' => ('songs', 'songs(first: 40, where: $_noImageWhere, orderBy: [$order]) { data { id title views record_year thumbnail { url } artists(first: 3) $people sheet { year composers(first: 3) $people } } }'),
      'no_lyric' => ('songs', 'songs(first: 40, where: $_noLyricWhere, orderBy: [$order]) { data { id title views record_year thumbnail { url } artists(first: 3) $people sheet { year composers(first: 3) $people } } }'),
      'doc_request' => ('comments', 'comments(first: 40, where: $_requestWhere, orderBy: [$order]) { data { id content created_at request_status user { id username } object { $_commentObj } } }'),
      'username' => ('changeUsernameRequests', 'changeUsernameRequests(first: 40, where: $_usernameWhere, orderBy: [$order]) { data { id old_username new_username reason status created_at user { id username created_at avatar { url } } } }'),
      'comment_pending' => ('pendingComments', 'pendingComments(first: 40, orderBy: [$order]) { data { id content created_at pending_reason user { id username created_at avatar { url } comments(first: 1) { paginatorInfo { total } } } object { $_commentObj } } }'),
      _ => ('uploads', 'uploads(first: 40, page: 1, where: {column: "status", value: "$queue"}, orderBy: [$order]) { data { $_fields } }'),
    };
    try {
      final d = await _auth.authedQuery('query { $q }', null, true);
      if (!mounted || queue != _queue) return;
      setState(() {
        _items = ((d[root]?['data'] ?? []) as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
        _loading = false;
      });
      // Screenshot/automation hook: BCDCNT_WS_ITEM=0 opens that item of the
      // list (phone step 3). No-op in normal use.
      final shot = kIsWeb || !Platform.isMacOS ? null : int.tryParse(Platform.environment['BCDCNT_WS_ITEM'] ?? '');
      if (shot != null && shot < _items.length) setState(() { _sel = shot; _step = 2; });
      _openLinkedItem();
      _checkDupes();
    } catch (e) {
      if (mounted && queue == _queue) setState(() => _loading = false);
    }
  }

  /// [WorkspaceScreen.item], once, on the first load of its queue.
  bool _itemDone = false;
  void _openLinkedItem() {
    final id = widget.item;
    if (_itemDone || id == null || id.isEmpty || _queue != widget.queue) return;
    _itemDone = true;
    final i = _items.indexWhere((e) => '${e['id']}' == id);
    if (i >= 0) {
      setState(() { _sel = i; _step = 2; _lyricsOpen = false; _unmoderate = false; });
      return;
    }
    // Not in the queue any more (decided by someone, or past the first 40).
    final upload = _isUpload;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
      content: Text(upload ? 'Bài gửi này không còn trong hàng chờ duyệt.' : 'Yêu cầu này đã được xử lý.'),
      action: upload ? SnackBarAction(label: 'Xem bài gửi', onPressed: () => context.push('/bai-gui/$id')) : null,
    ));
  }

  void _openQueue(String k) {
    setState(() { _queue = k; _step = 1; _sort = (k == 'no_score' || k == 'no_tag' || k == 'no_year') ? 'views' : 'new'; });
    _load();
    _focus.requestFocus();
  }

  /// Names sent with an upload, each looked up in the archive (exact title).
  Future<void> _checkKho(Map<String, dynamic> u) async {
    const kinds = {'composers': 'composers', 'poets': 'poets', 'recomposers': 'recomposers', 'artists': 'artists'};
    final ask = <String, (String, String)>{};
    var i = 0;
    for (final e in kinds.entries) {
      for (final name in '${u[e.key] ?? ''}'.split(RegExp(r'[,;]')).map((x) => x.trim()).where((x) => x.isNotEmpty)) {
        final key = '${e.key}|$name';
        if (_inKho.containsKey(key)) continue;
        ask['p${i++}'] = (key, '${e.value}(first: 1, where: {column: "title", value: ${jsonEncode(name)}}) { paginatorInfo { total } }');
      }
    }
    if (ask.isEmpty) return;
    try {
      final d = await ApiClient.query('query { ${[for (final e in ask.entries) '${e.key}: ${e.value.$2}'].join(' ')} }');
      if (!mounted) return;
      setState(() {
        for (final e in ask.entries) {
          _inKho[e.value.$1] = ((d[e.key]?['paginatorInfo']?['total'] as num?) ?? 0) > 0;
        }
      });
    } catch (_) {}
  }

  Map<String, dynamic>? get _cur => _items.isEmpty ? null : _items[_sel.clamp(0, _items.length - 1)];

  /// Songs already in the archive under the same title.
  Future<void> _checkDupes() async {
    final u = _cur;
    setState(() => _dupes = null);
    if (!_isUpload) return;
    if (u != null) {
      _checkKho(u);
    }
    final t = '${u?['title'] ?? ''}'.trim();
    if (t.isEmpty) return;
    try {
      final d = await ApiClient.query('query(\$q: String) { songs(first: 1, q: \$q) { paginatorInfo { total } } }', {'q': t});
      if (mounted && _cur?['id'] == u?['id']) setState(() => _dupes = (d['songs']?['paginatorInfo']?['total'] as num?)?.toInt() ?? 0);
    } catch (_) {}
  }

  void _select(int i) {
    if (i < 0 || i >= _items.length) return;
    setState(() { _sel = i; _lyricsOpen = false; _unmoderate = false; });
    _checkDupes();
  }

  static const _approveMutation = r'mutation($id: ID!, $action: String!, $reason: String) { processUpload(id: $id, action: $action, reason: $reason) { id status } }';

  /// After an item leaves the list the next one takes its place, decision
  /// buttons right under the finger: taps that soon are dropped, so a
  /// double tap can't decide the next upload unseen.
  DateTime _lockUntil = DateTime(0);
  bool get _locked => DateTime.now().isBefore(_lockUntil);

  /// Duyệt waits [_holdFor] with "Hoàn tác" before it is sent: the API has
  /// no un-approve, and on a phone a stray tap is easy.
  static const _holdFor = Duration(seconds: 4);
  ({Map<String, dynamic> u, int index, String queue, AuthProvider auth, Timer timer})? _held;

  void _holdApprove(Map<String, dynamic> u) {
    _sendHeld();
    final auth = _auth;
    final index = _sel;
    final queue = _queue;
    _afterDecision();
    _checkDupes();
    _held = (u: u, index: index, queue: queue, auth: auth, timer: Timer(_holdFor, _sendHeld));
    final m = ScaffoldMessenger.maybeOf(context);
    m?.hideCurrentSnackBar();
    m?.showSnackBar(SnackBar(
      content: Text('Đã duyệt “${u['title'] ?? ''}”'),
      duration: _holdFor,
      action: SnackBarAction(label: 'Hoàn tác', onPressed: _undoHeld),
    ));
  }

  /// Sends the held approval now (timer ran out, another decision, reload).
  Future<void> _sendHeld() async {
    final h = _held;
    if (h == null) return;
    _held = null;
    h.timer.cancel();
    try {
      await h.auth.authedMutate(_approveMutation, {'id': '${h.u['id']}', 'action': 'approve'});
      if (mounted) _loadCounts();
    } catch (e) {
      if (!mounted) return;
      // Not approved after all: put it back where it was.
      if (_queue == h.queue && !_items.any((x) => x['id'] == h.u['id'])) {
        setState(() => _items.insert(h.index.clamp(0, _items.length), h.u));
      }
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text('Chưa duyệt được “${h.u['title'] ?? ''}”: ${friendlyError(e)}'), backgroundColor: AppColors.error));
    }
  }

  void _undoHeld() {
    final h = _held;
    if (h == null) return;
    _held = null;
    h.timer.cancel();
    if (!mounted || _queue != h.queue) return;
    final i = h.index.clamp(0, _items.length);
    setState(() {
      _items.insert(i, h.u);
      if (_phone) _step = 2;
    });
    _select(i);
  }

  Future<void> _decide(String action) async {
    final u = _cur;
    if (u == null || _busy || _locked) return;
    if (action == 'approve') {
      _holdApprove(u);
      return;
    }
    await _sendHeld();
    String? reason;
    if (action == 'reject') {
      reason = await _askReason();
      if (reason == null) return;
    }
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      await _auth.authedMutate(_approveMutation, {'id': '${u['id']}', 'action': action, 'reason': ?reason});
      if (!mounted) return;
      messenger?.showSnackBar(SnackBar(content: Text('${const {'reject': 'Đã từ chối', 'not_sure': 'Đã chuyển sang Chưa chắc chắn'}[action]} “${u['title'] ?? ''}”'), duration: const Duration(seconds: 2)));
      _afterDecision();
      _checkDupes();
    } catch (e) {
      messenger?.showSnackBar(SnackBar(content: Text(friendlyError(e)), backgroundColor: AppColors.error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Bình luận chờ duyệt: A duyệt (optionally lifting the writer's
  /// moderation), R xoá after a confirm.
  Future<void> _decideComment(bool approve) async {
    final u = _cur;
    if (u == null || _busy || _locked) return;
    if (!approve) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Xoá bình luận này?'),
          content: Text('Bình luận của ${u['user']?['username'] ?? 'thành viên'} sẽ bị xoá, không hiện trong bài.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Huỷ')),
            FilledButton(autofocus: true, onPressed: () => Navigator.pop(ctx, true), child: const Text('Xoá')),
          ],
        ),
      );
      if (ok != true) return;
    }
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final unmoderate = approve && _unmoderate && u['pending_reason'] == 'moderated';
    try {
      if (approve) {
        await _auth.authedMutate(r'mutation($id: ID!, $u: Boolean) { approvePendingComment(id: $id, unmoderate: $u) { id status } }', {'id': '${u['id']}', 'u': unmoderate});
      } else {
        await _auth.authedMutate(r'mutation($ids: [ID!]) { updateBatchComment(ids: $ids, update: {delete: true}) }', {'ids': ['${u['id']}']});
      }
      if (!mounted) return;
      messenger?.showSnackBar(SnackBar(content: Text(approve ? (unmoderate ? 'Đã duyệt và bỏ kiểm duyệt ${u['user']?['username'] ?? ''}' : 'Đã duyệt bình luận') : 'Đã xoá bình luận'), duration: const Duration(seconds: 2)));
      _afterDecision();
      setState(() {
        _unmoderate = false;
        // The writer is no longer moderated: their other held comments
        // still wait here (they were held before), but say so less loudly.
        if (unmoderate) {
          for (final x in _items) {
            if ('${x['user']?['id']}' == '${u['user']?['id']}' && x['pending_reason'] == 'moderated') x['pending_reason'] = null;
          }
        }
      });
    } catch (e) {
      messenger?.showSnackBar(SnackBar(content: Text(friendlyError(e)), backgroundColor: AppColors.error));
    }
    if (mounted) setState(() => _busy = false);
  }

  /// Đổi tên tài khoản: A duyệt, R từ chối with a reason (the member gets it by mail).
  Future<void> _decideUsername(bool approve) async {
    final u = _cur;
    if (u == null || _busy || _locked) return;
    String? reason;
    if (!approve) {
      reason = await _askReason(title: 'Lý do không duyệt đổi tên', hint: 'Ví dụ: tên trùng hoặc gần giống thành viên khác, tên không phù hợp…');
      if (reason == null || !mounted) return;
    }
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      await _auth.authedMutate(
        r'mutation($id: ID!, $action: String!, $reason: String) { processChangeUsernameRequest(id: $id, action: $action, reason: $reason) { id status } }',
        {'id': '${u['id']}', 'action': approve ? 'approve' : 'reject', 'reason': reason ?? ''},
      );
      if (!mounted) return;
      messenger?.showSnackBar(SnackBar(content: Text(approve ? 'Đã đổi “${u['old_username']}” thành “${u['new_username']}”' : 'Đã từ chối đổi tên “${u['old_username']}”'), duration: const Duration(seconds: 2)));
      _afterDecision();
    } catch (e) {
      messenger?.showSnackBar(SnackBar(content: Text(friendlyError(e)), backgroundColor: AppColors.error));
    }
    if (mounted) setState(() => _busy = false);
  }

  /// The item just decided leaves the list; the next one takes its place
  /// (on a phone, back to the list when none is left).
  void _afterDecision() {
    _lockUntil = DateTime.now().add(const Duration(milliseconds: 900));
    setState(() {
      _items.removeAt(_sel);
      if (_sel >= _items.length) _sel = _items.length - 1;
      if (_sel < 0) _sel = 0;
      if (_items.isEmpty && _step == 2) _step = 1;
    });
    _loadCounts();
  }

  Widget _usernameDetail(Map<String, dynamic> u) {
    final user = u['user'] is Map ? u['user'] as Map : const {};
    final at = DateTime.tryParse('${u['created_at'] ?? ''}');
    String two(int v) => v.toString().padLeft(2, '0');
    final when = at == null ? '' : '${two(at.day)}/${two(at.month)}/${at.year} · ${two(at.hour)}:${two(at.minute)}';
    final joined = DateTime.tryParse('${user['created_at'] ?? ''}')?.year;
    Widget row(String k, String v) => v.trim().isEmpty
        ? const SizedBox.shrink()
        : Container(
            padding: const EdgeInsets.symmetric(vertical: 12),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.borderSubtle))),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(width: _labelW, child: Text(k, style: body(TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: AppColors.textMuted)))),
              Expanded(child: SelectableText(v, style: body(TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.text)))),
            ]),
          );
    return _frame([
      Text('ĐỔI TÊN TÀI KHOẢN · ${timeago(u['created_at']?.toString()).toUpperCase()}', style: AppText.eyebrow),
      const SizedBox(height: 6),
      Text('${u['old_username'] ?? ''} → ${u['new_username'] ?? ''}', style: display(TextStyle(fontSize: _titleSize, height: 1.15, letterSpacing: -0.5, fontWeight: FontWeight.w800, color: AppColors.text))),
      const SizedBox(height: 16),
      Row(children: [
        UserAvatar(url: user['avatar']?['url']?.toString(), name: '${u['old_username'] ?? ''}', size: 40),
        const SizedBox(width: 12),
        Expanded(child: Text([if (joined != null) 'Thành viên từ $joined', if (when.isNotEmpty) 'gửi $when'].join(' · '), style: body(TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.textMuted)))),
        TextButton(onPressed: user['id'] == null ? null : () => context.push('/thanh-vien/${user['id']}'), child: const Text('Trang thành viên ›')),
      ]),
      const SizedBox(height: 8),
      row('Tên hiện tại', '${u['old_username'] ?? ''}'),
      row('Tên mới', '${u['new_username'] ?? ''}'),
      row('Lý do', '${u['reason'] ?? ''}'.trim().isEmpty ? '(không ghi lý do)' : '${u['reason']}'),
      const SizedBox(height: 20),
      Wrap(spacing: 10, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
        PillButton(label: _k('Duyệt', 'A'), icon: Icons.check_rounded, loading: _busy, onTap: () => _decideUsername(true)),
        PillButton(label: _k('Từ chối', 'R'), icon: Icons.close_rounded, primary: false, onTap: _busy ? null : () => _decideUsername(false)),
        const SizedBox(width: 12),
        Row(mainAxisSize: MainAxisSize.min, children: [_kbd('J', 'yêu cầu sau'), const SizedBox(width: 12), _kbd('K', 'yêu cầu trước')]),
      ]),
    ]);
  }

  /// A detail page's scrolling body: desktop margins, or phone ones.
  Widget _frame(List<Widget> children) => _phone
      ? ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 140), children: children)
      : DeskInset(inner: 36, child: ListView(padding: const EdgeInsets.fromLTRB(36, 24, 36, 40), children: children));

  /// Detail of a held comment (canvas Desktop_BanLamViec_BinhLuan, chốt 24/11).
  Widget _pendingDetail(Map<String, dynamic> u) {
    final user = u['user'] is Map ? u['user'] as Map : const {};
    final name = '${user['username'] ?? 'Ẩn danh'}';
    final reason = switch (u['pending_reason']) {
      'moderated' => 'Vì sao chờ: tài khoản đang bị kiểm duyệt bình luận',
      'bad_words' => 'Vì sao chờ: có từ bị lọc',
      _ => null,
    };
    final approved = (user['comments']?['paginatorInfo']?['total'] as num?)?.toInt();
    final joined = DateTime.tryParse('${user['created_at'] ?? ''}')?.year;
    final others = _items.where((x) => x != u && '${x['user']?['id']}' == '${user['id']}').length;
    final at = DateTime.tryParse('${u['created_at'] ?? ''}');
    String two(int v) => v.toString().padLeft(2, '0');
    final when = at == null ? '' : '${two(at.day)}/${two(at.month)}/${at.year} · ${two(at.hour)}:${two(at.minute)}';
    Widget row(String k, String v) => Container(
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.borderSubtle))),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: _labelW, child: Text(k, style: body(TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: AppColors.textMuted)))),
            Expanded(child: Text(v, style: body(TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.text)))),
          ]),
        );
    final obj = u['object'] is Map ? u['object'] as Map : null;
    void open() {
      final tn = '${obj?['__typename'] ?? ''}';
      if (_fileTypes.containsKey(tn)) {
        context.push('/song/${obj!['id']}?binh-luan=1', extra: {...Map<String, dynamic>.from(obj), 'file_type': _fileTypes[tn]});
      } else if (tn == 'Sheet') {
        context.push('/sheet/${obj!['id']}');
      } else if (_personPaths.containsKey(tn) && '${obj!['slug'] ?? ''}'.isNotEmpty) {
        context.push('/${_personPaths[tn]}/${obj['slug']}');
      } else if (_idPaths.containsKey(tn)) {
        context.push('/${_idPaths[tn]}/${obj!['id']}');
      } else {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text('App chưa mở được trang này. Xem trên web.')));
      }
    }
    return _frame([
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(child: Text('BÌNH LUẬN CHỜ DUYỆT · ${name.toUpperCase()} · ${timeago(u['created_at']?.toString()).toUpperCase()}', style: AppText.eyebrow)),
        if (obj != null) ...[
          const SizedBox(width: 12),
          OutlinedButton(
            onPressed: open,
            style: OutlinedButton.styleFrom(foregroundColor: AppColors.accentFg, side: BorderSide(color: AppColors.accentFg, width: 1.5), shape: const StadiumBorder(), padding: const EdgeInsets.symmetric(horizontal: 14)),
            child: Text('Mở trong bài ›', style: body(const TextStyle(fontSize: 14, fontWeight: FontWeight.w800))),
          ),
        ],
      ]),
      const SizedBox(height: 6),
      Text('Trong ${obj?['title'] ?? 'bài'}', style: display(TextStyle(fontSize: _titleSize, height: 1.15, letterSpacing: -0.5, fontWeight: FontWeight.w800, color: AppColors.text))),
      if (reason != null) ...[
        const SizedBox(height: 14),
        Align(
          alignment: Alignment.centerLeft,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(color: AppColors.isLight ? const Color(0xFFFFF4DE) : const Color(0xFF3A2E14), borderRadius: BorderRadius.circular(10)),
            child: Text(reason, style: body(TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: AppColors.warningText))),
          ),
        ),
      ],
      const SizedBox(height: 16),
      Container(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
        decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16)),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          UserAvatar(url: user['avatar']?['url']?.toString(), name: name, size: 40),
          const SizedBox(width: 14),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text.rich(TextSpan(children: [
              TextSpan(text: name, style: const TextStyle(fontWeight: FontWeight.w800)),
              if (when.isNotEmpty) TextSpan(text: ' · $when', style: TextStyle(fontWeight: FontWeight.w600, color: AppColors.textMuted)),
            ]), style: body(TextStyle(fontSize: 15, color: AppColors.text))),
            const SizedBox(height: 6),
            SelectableText(_plain(u['content']).isEmpty ? '(bình luận trống)' : _plain(u['content']), style: body(TextStyle(fontSize: 17, height: 1.5, color: AppColors.text))),
          ])),
        ]),
      ),
      const SizedBox(height: 16),
      row('Người viết', [name, if (approved != null) '${formatInt(approved)} bình luận đã duyệt', if (joined != null) 'tham gia $joined'].join(' · ')),
      if (others > 0) row('Bình luận chờ khác', '$others bình luận khác của người này đang chờ'),
      if (u['pending_reason'] == 'moderated') ...[
        const SizedBox(height: 12),
        InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => setState(() => _unmoderate = !_unmoderate),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(children: [
              Checkbox(value: _unmoderate, onChanged: (v) => setState(() => _unmoderate = v ?? false)),
              Text('Bỏ kiểm duyệt tài khoản này khi duyệt', style: body(TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.text))),
              const SizedBox(width: 8),
              Flexible(child: Text('— lần sau bình luận hiện ngay', style: body(TextStyle(fontSize: 13, color: AppColors.textMuted)))),
            ]),
          ),
        ),
      ],
      const SizedBox(height: 20),
      Wrap(spacing: 10, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
        PillButton(label: _k('Duyệt', 'A'), icon: Icons.check_rounded, loading: _busy, onTap: () => _decideComment(true)),
        PillButton(label: _k('Xoá', 'R'), icon: Icons.close_rounded, primary: false, onTap: _busy ? null : () => _decideComment(false)),
        const SizedBox(width: 12),
        Row(mainAxisSize: MainAxisSize.min, children: [_kbd('J', 'bình luận sau'), const SizedBox(width: 12), _kbd('K', 'bình luận trước')]),
      ]),
    ]);
  }

  Future<String?> _askReason({String title = 'Lý do không duyệt', String hint = 'Ví dụ: trùng bản thu đã có, chất lượng kém…'}) {
    final c = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 420,
          child: TextField(controller: c, autofocus: true, maxLines: 3, decoration: InputDecoration(hintText: hint)),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Huỷ')),
          FilledButton(
            onPressed: () {
              final t = c.text.trim();
              if (t.isNotEmpty) Navigator.pop(ctx, t);
            },
            child: const Text('Từ chối'),
          ),
        ],
      ),
    );
  }

  void _listen(Map<String, dynamic> u) {
    final url = u['file']?['audio_url'];
    if (url == null) return;
    final song = <String, dynamic>{
      'id': 'upload-${u['id']}', 'title': u['title'], 'file_type': 'upload',
      'file': {'audio_url': url, 'duration': u['file']?['duration']},
      'artists': {'data': [if ('${u['artists'] ?? ''}'.isNotEmpty) {'title': u['artists']}]},
    };
    // Played now, slotted after the current song: the member's own queue stays.
    final p = context.read<PlayerProvider>();
    if (p.currentSong == null) {
      p.playSong(song, [song], 'manual', 'Bàn làm việc');
      return;
    }
    p.playNextInQueue(song);
    final i = p.indexOf(song);
    if (i >= 0) p.playAtIndex(i);
  }

  bool _onHardwareKey(KeyEvent e) {
    // Only for the page on top: not under a dialog or another page.
    if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? false)) return false;
    return _onKey(_focus, e) == KeyEventResult.handled;
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    // Typing in a field (the thread with the sender): letters are letters.
    if (typingInField()) return KeyEventResult.ignored;
    final hw = HardwareKeyboard.instance;
    if (hw.isControlPressed || hw.isMetaPressed || hw.isAltPressed) return KeyEventResult.ignored;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.keyJ) { _select(_sel + 1); return KeyEventResult.handled; }
    if (k == LogicalKeyboardKey.keyK) { _select(_sel - 1); return KeyEventResult.handled; }
    if (_isUsername) {
      if (k == LogicalKeyboardKey.keyA) { _decideUsername(true); return KeyEventResult.handled; }
      if (k == LogicalKeyboardKey.keyR) { _decideUsername(false); return KeyEventResult.handled; }
      return KeyEventResult.ignored;
    }
    if (_queue == 'comment_pending') {
      if (k == LogicalKeyboardKey.keyA) { _decideComment(true); return KeyEventResult.handled; }
      if (k == LogicalKeyboardKey.keyR) { _decideComment(false); return KeyEventResult.handled; }
      return KeyEventResult.ignored;
    }
    if (!_isUpload || _queue == 'approved') return KeyEventResult.ignored;
    if (k == LogicalKeyboardKey.keyA) { _decide('approve'); return KeyEventResult.handled; }
    if (k == LogicalKeyboardKey.keyN) { _decide('not_sure'); return KeyEventResult.handled; }
    if (k == LogicalKeyboardKey.keyR) { _decide('reject'); return KeyEventResult.handled; }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    if (auth.loading) {
      return Material(color: AppColors.bg, child: const Center(child: CircularProgressIndicator(strokeWidth: 2.4)));
    }
    if (!auth.hasPermission('manage_upload') && !auth.hasPermission('manage_username')) {
      return Material(color: AppColors.bg, child: const EmptyBlock(icon: Icons.lock_outline_rounded, title: 'Chỉ dành cho Ban quản trị', message: 'Bàn làm việc dùng để duyệt bài gửi.'));
    }
    if (_phone) return _phoneBody();
    return Material(
      color: AppColors.bg,
      child: Focus(
        focusNode: _focus,
        autofocus: true,
        child: LayoutBuilder(builder: (context, box) {
          _boxW = box.maxWidth;
          final threadOn = _threadOn;
          // Not enough room for four columns: the queues shrink to icons;
          // still too narrow for the detail (≥ 460) → Trao đổi slides over it.
          final rail = threadOn && box.maxWidth < 240 + 320 + 340 + 620;
          final overlay = threadOn && box.maxWidth - 72 - 320 - 340 < 460;
          final row = Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (rail) _rail() else _queueColumn(),
          // The list.
          Container(
            width: 320,
            decoration: BoxDecoration(border: Border(right: BorderSide(color: AppColors.borderSubtle))),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              _listHead(),
              Expanded(child: _loading
                ? const Center(child: CircularProgressIndicator(strokeWidth: 2.4))
                : _items.isEmpty
                    ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text('Không còn việc nào ở đây.', style: AppText.bodyText)))
                    : ListView.builder(
                        padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
                        itemCount: _items.length,
                        itemBuilder: (_, i) => _itemTile(i, () {
                          _select(i);
                          _focus.requestFocus();
                        }),
                      )),
            ]),
          ),
          Expanded(child: _cur == null ? const SizedBox.shrink() : _detailFor(_cur!)),
          if (threadOn && !overlay) _threadColumn(_cur!),
        ]);
          if (!overlay) return row;
          return Stack(children: [
            Positioned.fill(child: row),
            Positioned(top: 0, bottom: 0, right: 0, child: Material(elevation: 12, color: AppColors.bg, child: _threadColumn(_cur!))),
          ]);
        }),
      ),
    );
  }

  Widget _detailFor(Map<String, dynamic> u) => _isUpload
      ? _detail(u)
      : _queue == 'comment_pending'
          ? _pendingDetail(u)
          : (_isUsername ? _usernameDetail(u) : _otherDetail(u));

  /// One row of a queue's list ([i] in [_items]).
  Widget _itemTile(int i, VoidCallback onTap) {
    final u = _items[i];
    final on = !_phone && i == _sel;
    return Material(
                                  color: on ? AppColors.surface : Colors.transparent,
                                  borderRadius: BorderRadius.circular(12),
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(12),
                                    onTap: onTap,
                                    child: Container(
                                      padding: const EdgeInsets.fromLTRB(14, 10, 12, 10),
                                      decoration: BoxDecoration(border: Border(left: BorderSide(color: on ? AppColors.wine : Colors.transparent, width: 3))),
                                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                        if (!_isComment && u['type'] == 'replace')
                                          ReplaceTitle(upload: u, maxLines: 2, style: body(TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: AppColors.text)))
                                        else
                                          Text(_itemTitle(u), maxLines: 2, overflow: TextOverflow.ellipsis, style: body(TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: AppColors.text))),
                                        const SizedBox(height: 2),
                                        Text(_itemMeta(u), maxLines: 1, overflow: TextOverflow.ellipsis, style: body(TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.textMuted))),
                                      ]),
                                    ),
                                  ),
    );
  }

  /// Phone: queues → list → item, one step on screen at a time; Back goes up a step.
  Widget _phoneBody() {
    final queue = [..._todo, ..._done].firstWhere((q) => q.$1 == _queue);
    final title = switch (_step) { 0 => 'Bàn làm việc', 1 => queue.$2, _ => queue.$3 };
    final Widget content;
    if (_step == 0) {
      content = RefreshIndicator(
        onRefresh: _loadCounts,
        child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 140), children: [
          Padding(padding: const EdgeInsets.fromLTRB(12, 0, 0, 8), child: Text('VIỆC CẦN LÀM', style: body(TextStyle(fontSize: 12, letterSpacing: 0.8, fontWeight: FontWeight.w800, color: AppColors.textMuted)))),
          for (final (k, label, _) in _todo) if (_allowed(k)) _queueRow(k, label, phone: true),
          if (_auth.hasPermission('manage_upload')) ...[
            Padding(padding: const EdgeInsets.fromLTRB(12, 22, 0, 8), child: Text('ĐÃ XỬ LÝ', style: body(TextStyle(fontSize: 12, letterSpacing: 0.8, fontWeight: FontWeight.w800, color: AppColors.textMuted)))),
            for (final (k, label, _) in _done) _queueRow(k, label, phone: true),
          ],
        ]),
      );
    } else if (_step == 1) {
      content = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _listHead(),
        Expanded(child: _loading
            ? const Center(child: CircularProgressIndicator(strokeWidth: 2.4))
            : RefreshIndicator(
                onRefresh: () async { await _load(); await _loadCounts(); },
                child: _items.isEmpty
                    ? ListView(children: [Padding(padding: const EdgeInsets.all(32), child: Center(child: Text('Không còn việc nào ở đây.', style: AppText.bodyText)))])
                    : ListView.builder(
                        padding: const EdgeInsets.fromLTRB(12, 4, 12, 140),
                        itemCount: _items.length,
                        itemBuilder: (_, i) => _itemTile(i, () {
                          _select(i);
                          setState(() => _step = 2);
                        }),
                      ),
              )),
      ]);
    } else {
      content = _cur == null ? const SizedBox.shrink() : _detailFor(_cur!);
    }
    return PopScope(
      canPop: _step == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) setState(() => _step = _step == 2 ? 1 : 0);
      },
      child: Scaffold(
        backgroundColor: AppColors.bg,
        appBar: AppBar(
          backgroundColor: AppColors.bg,
          title: Text(title),
          leading: IconButton(
            tooltip: 'Quay lại',
            icon: Icon(Icons.arrow_back_ios_new_rounded, size: 20, color: AppColors.text),
            onPressed: () => _step == 0 ? goBack(context) : setState(() => _step = _step == 2 ? 1 : 0),
          ),
          actions: [
            if (_step == 2 && _items.length > 1) ...[
              IconButton(tooltip: 'Trước', onPressed: _sel > 0 ? () => _select(_sel - 1) : null, icon: const Icon(Icons.chevron_left_rounded)),
              Center(child: Text('${_sel + 1}/${_items.length}${(_counts[_queue] ?? 0) > _items.length ? '+' : ''}', style: body(TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: AppColors.textMuted)))),
              IconButton(tooltip: 'Sau', onPressed: _sel < _items.length - 1 ? () => _select(_sel + 1) : null, icon: const Icon(Icons.chevron_right_rounded)),
            ],
          ],
        ),
        body: content,
      ),
    );
  }

  /// Trao đổi with the sender, as a sheet over the item on a phone.
  void _openThreadSheet(Map<String, dynamic> u) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: AppColors.bg,
      builder: (ctx) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
        child: SizedBox(
          height: MediaQuery.sizeOf(ctx).height * 0.75,
          child: ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 24), children: [
            Text('Trao đổi · ${u['user']?['username'] ?? ''}', style: display(TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: AppColors.text))),
            const SizedBox(height: 8),
            UploadThread(
              key: ValueKey('thread-${u['id']}'),
              uploadId: '${u['id']}',
              senderId: '${u['user']?['id'] ?? ''}',
              onSent: () => setState(() {
                final n = (u['talk']?['paginatorInfo']?['total'] as num?)?.toInt() ?? 0;
                u['talk'] = {'paginatorInfo': {'total': n + 1}, 'data': [{'user': {'id': context.read<AuthProvider>().user?['id']}}]};
              }),
            ),
          ]),
        ),
      ),
    );
  }

  /// Width the workspace actually has (the app's side panel may take some).
  double _boxW = 0;
  /// Open by default only when four full columns fit.
  bool get _threadOn => _isUpload && _cur != null && (_threadPref ?? _boxW >= 240 + 320 + 340 + 620);

  void _toggleThread() {
    final next = !_threadOn;
    setState(() => _threadPref = next);
    SharedPreferences.getInstance().then((p) => p.setBool('workspace_thread_open', next));
  }

  Widget _queueColumn() => Container(
            width: 240,
            padding: const EdgeInsets.fromLTRB(16, 24, 16, 16),
            decoration: BoxDecoration(border: Border(right: BorderSide(color: AppColors.borderSubtle))),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Padding(padding: const EdgeInsets.fromLTRB(12, 0, 0, 12), child: Text('Việc cần làm', style: display(TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: AppColors.text)))),
              for (final (k, label, _) in _todo)
                if (_allowed(k)) _queueRow(k, label),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 22, 0, 8),
                child: Text('ĐÃ XỬ LÝ', style: body(TextStyle(fontSize: 12, letterSpacing: 0.8, fontWeight: FontWeight.w800, color: AppColors.textMuted))),
              ),
              for (final (k, label, _) in _done) _queueRow(k, label),
            ]),
          );

  static const _railIcons = {
    'pending': Icons.inbox_rounded, 'no_year': Icons.event_busy_outlined, 'no_score': Icons.library_music_outlined, 'doc_request': Icons.description_outlined,
    'no_tag': Icons.sell_outlined, 'comment_pending': Icons.chat_bubble_outline_rounded, 'lost_file': Icons.music_off_outlined, 'no_image': Icons.hide_image_outlined, 'no_lyric': Icons.subtitles_off_outlined,
    'not_sure': Icons.help_outline_rounded, 'rejected': Icons.close_rounded, 'approved': Icons.check_rounded,
    'username': Icons.badge_outlined,
  };

  /// The queues as a 72px strip of icons with counts (Trao đổi open on a
  /// narrow window); » closes Trao đổi and brings the full column back.
  Widget _rail() {
    String short(int? n) => n == null ? '' : (n >= 1000 ? '${n ~/ 1000}N' : '$n');
    Widget item(String k, String label) {
      final on = k == _queue;
      return Tooltip(
        message: '$label · ${formatInt(_counts[k] ?? 0)}',
        child: Material(
          color: on ? AppColors.accentSoft : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => _openQueue(k),
            child: SizedBox(
              height: 52,
              child: Stack(alignment: Alignment.center, children: [
                Icon(_railIcons[k], color: on ? AppColors.accentFg : AppColors.textSecondary),
                if (_counts[k] != null)
                  Positioned(
                    top: 4, right: 4,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 5),
                      constraints: const BoxConstraints(minWidth: 18),
                      height: 18,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(color: on ? AppColors.wine : (_doneColors(k)?.$1 ?? AppColors.surfaceLight), borderRadius: BorderRadius.circular(9)),
                      child: Text(short(_counts[k]), style: body(TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: on ? Colors.white : (_doneColors(k)?.$2 ?? AppColors.textSecondary)))),
                    ),
                  ),
              ]),
            ),
          ),
        ),
      );
    }
    return Container(
      width: 72,
      padding: const EdgeInsets.fromLTRB(8, 20, 8, 16),
      decoration: BoxDecoration(border: Border(right: BorderSide(color: AppColors.borderSubtle))),
      child: ListView(children: [
        IconButton(tooltip: 'Đóng Trao đổi, hiện đủ Việc cần làm', onPressed: _toggleThread, icon: Icon(Icons.keyboard_double_arrow_right_rounded, color: AppColors.textMuted)),
        for (final (k, label, _) in _todo) if (_allowed(k)) item(k, label),
        Padding(padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6), child: Divider(height: 1, color: AppColors.border)),
        for (final (k, label, _) in _done) item(k, label),
      ]),
    );
  }

  /// Trao đổi with the sender of the upload on screen, as a right column.
  Widget _threadColumn(Map<String, dynamic> u) => Container(
        width: 340,
        decoration: BoxDecoration(border: Border(left: BorderSide(color: AppColors.borderSubtle))),
        child: Stack(children: [
          ListView(
            padding: const EdgeInsets.fromLTRB(16, 18, 16, 24),
            children: [
              Padding(
                padding: const EdgeInsets.only(right: 36, bottom: 8),
                child: Text('${u['title'] ?? ''} · ${u['user']?['username'] ?? ''}', maxLines: 1, overflow: TextOverflow.ellipsis, style: body(TextStyle(fontSize: 12, color: AppColors.textMuted))),
              ),
              UploadThread(
                key: ValueKey('thread-${u['id']}'),
                uploadId: '${u['id']}',
                senderId: '${u['user']?['id'] ?? ''}',
                onSent: () => setState(() {
                  final n = (u['talk']?['paginatorInfo']?['total'] as num?)?.toInt() ?? 0;
                  u['talk'] = {'paginatorInfo': {'total': n + 1}, 'data': [{'user': {'id': context.read<AuthProvider>().user?['id']}}]};
                }),
              ),
            ],
          ),
          Positioned(top: 10, right: 10, child: IconButton(tooltip: 'Đóng Trao đổi', onPressed: _toggleThread, icon: const Icon(Icons.close_rounded))),
        ]),
      );

  /// "💬 Trao đổi 2 ●" — the dot when the sender wrote last.
  Widget _threadChip(Map<String, dynamic> u) {
    final n = (u['talk']?['paginatorInfo']?['total'] as num?)?.toInt() ?? 0;
    final last = ((u['talk']?['data'] ?? []) as List).whereType<Map>().firstOrNull;
    final senderLast = last != null && '${last['user']?['id']}' == '${u['user']?['id']}';
    final on = !_phone && _threadOn;
    return Material(
      color: on ? AppColors.wine : Colors.transparent,
      shape: StadiumBorder(side: BorderSide(color: AppColors.accentFg, width: 1.5)),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: _phone ? () => _openThreadSheet(u) : _toggleThread,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.chat_bubble_outline_rounded, size: 16, color: on ? Colors.white : AppColors.accentFg),
            const SizedBox(width: 6),
            Text(n > 0 ? 'Trao đổi $n' : 'Trao đổi', style: body(TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: on ? Colors.white : AppColors.accentFg))),
            if (senderLast) ...[
              const SizedBox(width: 6),
              Container(width: 7, height: 7, decoration: const BoxDecoration(color: Color(0xFFC62828), shape: BoxShape.circle)),
            ],
            const SizedBox(width: 4),
            Icon(on ? Icons.chevron_left_rounded : Icons.chevron_right_rounded, size: 18, color: on ? Colors.white : AppColors.accentFg),
          ]),
        ),
      ),
    );
  }

  /// Decided queues keep their own colour, so they read apart at a glance.
  static (Color, Color)? _doneColors(String k) => switch (k) {
        'not_sure' => (AppColors.isLight ? const Color(0xFFFFF4DE) : const Color(0xFF3A2E14), AppColors.warningText),
        'rejected' => (AppColors.isLight ? const Color(0xFFFDE8E8) : const Color(0xFF3A1818), AppColors.errorText),
        'approved' => (AppColors.isLight ? const Color(0xFFE5F3EA) : const Color(0xFF15301F), AppColors.successText),
        _ => null,
      };

  /// Waiting for a BQT decision: the count stays red until it is done.
  bool _urgent(String k) => (k == 'pending' || k == 'comment_pending' || k == 'username') && (_counts[k] ?? 0) > 0;

  Widget _queueRow(String k, String label, {bool phone = false}) => Padding(
        padding: const EdgeInsets.only(bottom: 2),
        child: Material(
          color: !phone && k == _queue ? AppColors.accentSoft : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => _openQueue(k),
            child: Container(
              constraints: const BoxConstraints(minHeight: 48),
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(children: [
                const SizedBox(width: 12),
                Expanded(child: Text(label, style: body(TextStyle(fontSize: phone ? 16 : 15, fontWeight: !phone && k == _queue ? FontWeight.w800 : FontWeight.w700, color: !phone && k == _queue ? AppColors.accentFg : AppColors.text)))),
                if (_counts[k] != null)
                  Container(
                    constraints: const BoxConstraints(minWidth: 28),
                    height: 24,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(color: ((!phone && k == _queue) || _urgent(k)) ? AppColors.wine : (_doneColors(k)?.$1 ?? AppColors.surface), borderRadius: BorderRadius.circular(12)),
                    child: Text(formatInt(_counts[k]), style: body(TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: ((!phone && k == _queue) || _urgent(k)) ? Colors.white : (_doneColors(k)?.$2 ?? AppColors.textSecondary)))),
                  ),
                const SizedBox(width: 10),
                if (phone) ...[Icon(Icons.chevron_right_rounded, color: AppColors.textMuted), const SizedBox(width: 4)],
              ]),
            ),
          ),
        ),
      );

  /// "Bài gửi · 13" and the sort over the list.
  Widget _listHead() {
    final title = [..._todo, ..._done].firstWhere((q) => q.$1 == _queue).$3;
    final sorts = [if (_isSheet || _isSong) ('views', 'Xem nhiều nhất'), ('new', 'Mới nhất'), ('old', 'Cũ nhất')];
    final label = sorts.firstWhere((x) => x.$1 == _sort, orElse: () => sorts.first).$2;
    return Padding(
      padding: const EdgeInsets.fromLTRB(26, 22, 12, 8),
      child: Row(children: [
        Expanded(child: Text('$title · ${formatInt(_counts[_queue] ?? _items.length)}', style: body(TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: AppColors.text)))),
        PopupMenuButton<String>(
          tooltip: 'Sắp xếp',
          onSelected: (v) {
            setState(() => _sort = v);
            _load();
          },
          itemBuilder: (_) => [for (final (k, t) in sorts) CheckedPopupMenuItem(value: k, checked: k == _sort, child: Text(t))],
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Text(label, style: body(TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: AppColors.textSecondary))),
              Icon(Icons.arrow_drop_down_rounded, size: 20, color: AppColors.textSecondary),
            ]),
          ),
        ),
      ]),
    );
  }

  static String _names(dynamic v) => (((v is Map ? v['data'] : v) as List?) ?? const []).whereType<Map>().map((e) => '${e['title'] ?? ''}').where((t) => t.isNotEmpty).join(', ');
  static String _plain(dynamic html) => '${html ?? ''}'.replaceAll(RegExp(r'<br\s*/?>|</p>', caseSensitive: false), ' ').replaceAll(RegExp(r'<[^>]+>'), '').replaceAll('&nbsp;', ' ').replaceAll(RegExp(r'\s+'), ' ').trim();

  String _itemTitle(Map<String, dynamic> u) {
    if (_isUsername) return '${u['old_username'] ?? ''} → ${u['new_username'] ?? ''}';
    if (_isComment) return _plain(u['content']).isEmpty ? '(bình luận trống)' : _plain(u['content']);
    return '${u['title'] ?? '(chưa có tên)'}';
  }

  String _itemMeta(Map<String, dynamic> u) {
    if (_isUsername) {
      return [timeago(u['created_at']?.toString()), if ('${u['reason'] ?? ''}'.trim().isNotEmpty) _plain(u['reason'])].join(' · ');
    }
    if (_isSheet) {
      return [_names(u['composers']), '${formatInt((u['views'] as num?)?.toInt() ?? 0)} lượt xem'].where((x) => x.isNotEmpty).join(' · ');
    }
    if (_isSong) {
      return [_names(u['artists']), '${formatInt((u['views'] as num?)?.toInt() ?? 0)} lượt nghe'].where((x) => x.isNotEmpty).join(' · ');
    }
    if (_isComment) {
      return [u['user']?['username'] ?? '', if (u['object']?['title'] != null) 'trong ${u['object']['title']}', timeago(u['created_at']?.toString())].where((x) => '$x'.isNotEmpty).join(' · ');
    }
    // Uploads with a sender ↔ BQT thread say so.
    final talk = (u['talk']?['paginatorInfo']?['total'] as num?)?.toInt() ?? 0;
    return [u['user']?['username'] ?? '', timeago(u['created_at']?.toString()), if (talk > 0) '$talk trao đổi'].join(' · ');
  }

  /// Detail for the queues that are fixed on the item's own page.
  Widget _otherDetail(Map<String, dynamic> u) {
    Widget row(String k, String v) => v.trim().isEmpty
        ? const SizedBox.shrink()
        : Container(
            padding: const EdgeInsets.symmetric(vertical: 10),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.borderSubtle))),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(width: _labelW, child: Text(k, style: body(TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: AppColors.textMuted)))),
              Expanded(child: SelectableText(v, style: body(TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.text)))),
            ]),
          );
    final (eyebrow, title, hint) = switch (_queue) {
      'no_year' => ('BẢN NHẠC · CHƯA CÓ NĂM SÁNG TÁC', '${u['title'] ?? ''}', 'Điền năm sáng tác ở trang bản nhạc (Sửa thông tin).'),
      'no_score' => ('BẢN NHẠC · CHƯA CÓ BẢN NHẠC', '${u['title'] ?? ''}', 'Thêm ảnh hoặc tệp bản nhạc ở trang bản nhạc.'),
      'no_tag' => ('BẢN NHẠC · CHƯA GẮN TAG', '${u['title'] ?? ''}', 'Gắn chủ đề (tag) ở trang bản nhạc để bài hiện trong các trang chủ đề.'),
      'lost_file' => ('BÀI HÁT · MẤT FILE', '${u['title'] ?? ''}', 'Đường dẫn file không còn mở được. Tải lại file ở trang bài hát.'),
      'no_image' => ('BÀI HÁT · CHƯA CÓ ẢNH MINH HOẠ', '${u['title'] ?? ''}', 'Thêm ảnh ở trang bài hát: ⋯ › Công cụ CTV › Ảnh minh hoạ.'),
      'no_lyric' => ('BÀI HÁT · CHƯA CÓ LỜI', '${u['title'] ?? ''}', 'Thêm lời ở trang bài hát (mục Lời bài hát).'),
      'doc_request' => ('YÊU CẦU · ${'${u['user']?['username'] ?? ''}'.toUpperCase()} · ${timeago(u['created_at']?.toString()).toUpperCase()}', 'Trong ${u['object']?['title'] ?? 'bài'}', 'Xử lý yêu cầu ở phần bình luận của bài.'),
      _ => ('BÌNH LUẬN · ${'${u['user']?['username'] ?? ''}'.toUpperCase()} · ${timeago(u['created_at']?.toString()).toUpperCase()}', 'Trong ${u['object']?['title'] ?? 'bài'}', 'Duyệt hoặc ẩn bình luận ở trang của bài.'),
    };
    final obj = u['object'] is Map ? u['object'] as Map : null;
    void open() {
      if (_isSheet) { context.push('/sheet/${u['id']}'); return; }
      if (_isSong) { context.push('/song/${u['id']}'); return; }
      final tn = '${obj?['__typename'] ?? ''}';
      if (_fileTypes.containsKey(tn)) {
        context.push('/song/${obj!['id']}?binh-luan=1', extra: {...Map<String, dynamic>.from(obj), 'file_type': _fileTypes[tn], 'highlightCommentId': '${u['id']}'});
      } else if (tn == 'Sheet') {
        context.push('/sheet/${obj!['id']}');
      } else if (_personPaths.containsKey(tn) && '${obj!['slug'] ?? ''}'.isNotEmpty) {
        context.push('/${_personPaths[tn]}/${obj['slug']}');
      } else if (_idPaths.containsKey(tn)) {
        context.push('/${_idPaths[tn]}/${obj!['id']}');
      } else {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text('App chưa mở được trang của bình luận này. Xử lý trên web.')));
      }
    }
    final songs = (u['songs']?['paginatorInfo']?['total'] as num?)?.toInt();
    return _frame([
      Text(eyebrow, style: AppText.eyebrow),
      const SizedBox(height: 6),
      Text(title, style: display(TextStyle(fontSize: _titleSize, height: 1.15, letterSpacing: -0.5, fontWeight: FontWeight.w800, color: AppColors.text))),
      const SizedBox(height: 16),
      if (_isComment)
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16)),
          child: SelectableText(_plain(u['content']), style: body(TextStyle(fontSize: 16, height: 1.55, color: AppColors.text))),
        ),
      if (_isSheet) ...[
        row('Sáng tác', _names(u['composers'])),
        row('Năm sáng tác', '${u['year'] ?? ''}' == '0' ? '' : '${u['year'] ?? ''}'),
        row('Lượt xem', formatInt((u['views'] as num?)?.toInt() ?? 0)),
        if (songs != null) row('Bản thu', songs > 0 ? '$songs bản thu trong kho' : 'chưa có bản thu'),
      ],
      if (_isSong) ...[
        row('Sáng tác', _names(u['sheet']?['composers'])),
        row('Trình bày', _names(u['artists'])),
        row('Năm thu', '${u['record_year'] ?? ''}'),
        row('Lượt nghe', formatInt((u['views'] as num?)?.toInt() ?? 0)),
      ],
      if (_queue == 'doc_request' && '${u['request_status'] ?? ''}'.isNotEmpty)
        row('Trạng thái', const {'processing': 'Đang xử lý', 'need_more_info': 'Cần thêm thông tin'}['${u['request_status']}'] ?? '${u['request_status']}'),
      const SizedBox(height: 14),
      Text(hint, style: body(TextStyle(fontSize: 14, color: AppColors.textSecondary))),
      const SizedBox(height: 18),
      Wrap(spacing: 10, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
        PillButton(label: _isSheet ? 'Mở bản nhạc' : (_isSong ? 'Mở bài hát' : 'Mở bình luận trong bài'), icon: Icons.open_in_new_rounded, onTap: open),
        const SizedBox(width: 12),
        Row(mainAxisSize: MainAxisSize.min, children: [_kbd('J', 'tiếp theo'), const SizedBox(width: 12), _kbd('K', 'trước đó')]),
      ]),
    ]);
  }

  Widget _khoTag(String t, Color c) => Text(t, style: body(TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: c)));

  Widget _kbd(String k, String t) => _phone ? const SizedBox.shrink() : Row(mainAxisSize: MainAxisSize.min, children: [
        Container(
          constraints: const BoxConstraints(minWidth: 24),
          height: 24,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          alignment: Alignment.center,
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(6), border: Border.all(color: AppColors.border)),
          child: Text(k, style: body(TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: AppColors.text))),
        ),
        const SizedBox(width: 6),
        Text(t, style: body(TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.textSecondary))),
      ]);

  Widget _detail(Map<String, dynamic> u) {
    /// [kho]: the upload column whose names are checked against the archive
    /// ("composers", "artists"…); the row then says whether each is known.
    Widget field(String k, String? v, {String? kho, Widget? status, Widget? value}) {
      final t = (v ?? '').trim();
      if (t.isEmpty) return const SizedBox.shrink();
      Widget? right = status;
      if (kho != null) {
        final names = t.split(RegExp(r'[,;]')).map((x) => x.trim()).where((x) => x.isNotEmpty).toList();
        final known = [for (final n in names) _inKho['$kho|$n']];
        if (known.every((x) => x != null)) {
          final missing = [for (var i = 0; i < names.length; i++) if (known[i] == false) names[i]];
          right = missing.isEmpty
              ? _khoTag('✓ đã khớp kho', AppColors.successText)
              : _khoTag(missing.length == names.length ? 'chưa có trong kho · tạo mới?' : 'chưa có: ${missing.join(', ')}', AppColors.warningText);
        }
      }
      return Container(
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.borderSubtle))),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: _labelW, child: Text(k, style: body(TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: AppColors.textMuted)))),
          // Phone: the archive check goes under the value, not beside it.
          Expanded(child: _phone && right != null
              ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  value ?? SelectableText(t, style: body(TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.text))),
                  const SizedBox(height: 4),
                  right,
                ])
              : (value ?? SelectableText(t, style: body(TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.text))))),
          if (right != null && !_phone) ...[const SizedBox(width: 12), right],
        ]),
      );
    }

    final file = u['file'] is Map ? u['file'] as Map : const {};
    final dur = (file['duration'] as num?)?.toDouble();
    final lyrics = u['type'] == 'sheet' ? '' : '${u['content'] ?? ''}'.replaceAll(RegExp(r'<br\s*/?>'), '\n').replaceAll(RegExp(r'<[^>]+>'), '').trim();
    final decided = _queue == 'approved';
    // Sheet scans (and other attached images) live as <img> in the content
    // HTML, plus the optional thumbnail — show them, not just the text.
    final images = <String>[
      if ('${u['thumbnail']?['url'] ?? ''}'.isNotEmpty) '${u['thumbnail']['url']}',
      ...RegExp(r'<img[^>]+src="([^"]+)"', caseSensitive: false).allMatches('${u['content'] ?? ''}').map((m) => m.group(1)!),
    ];
    final eyebrow = Text('BÀI GỬI · ${'${u['user']?['username'] ?? ''}'.toUpperCase()} · ${timeago(u['created_at']?.toString()).toUpperCase()}', style: AppText.eyebrow);
    return _frame([
      // Phone: the chip beside it squeezed the line onto two; it goes under the title.
      if (_phone) eyebrow else Row(children: [Expanded(child: eyebrow), _threadChip(u)]),
      const SizedBox(height: 6),
      if (u['type'] == 'replace')
        ReplaceTitle(upload: u, style: display(TextStyle(fontSize: _titleSize, height: 1.15, letterSpacing: -0.5, fontWeight: FontWeight.w800, color: AppColors.text)))
      else
        Text('${u['title'] ?? '(chưa có tên)'}', style: display(TextStyle(fontSize: _titleSize, height: 1.15, letterSpacing: -0.5, fontWeight: FontWeight.w800, color: AppColors.text))),
      if (_phone) ...[const SizedBox(height: 10), Align(alignment: Alignment.centerLeft, child: _threadChip(u))],
      const SizedBox(height: 16),
      // Thay thế bản thu chất lượng: the recording sent beside the one on the
      // site now, with both technical sheets.
      if (u['type'] == 'replace')
        ReplaceCompare(key: ValueKey('rc-${u['id']}'), upload: u)
      else if ('${file['video_url'] ?? ''}'.isNotEmpty) ...[
        // Bài gửi có video: khung xem video 16:9 thay sóng âm; tiếng vẫn
        // nghe được riêng trên thanh phát.
        UploadVideoFrame(
          key: ValueKey('vid-${u['id']}'),
          videoUrl: '${file['video_url']}',
          posterUrl: u['thumbnail']?['url']?.toString(),
          info: file['bitrate'] != null ? '${file['bitrate']} kbps' : null,
        ),
        if (file['audio_url'] != null)
          Align(
            alignment: Alignment.centerRight,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 880),
              child: Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(onPressed: () => _listen(u), icon: const Icon(Icons.queue_music_rounded, size: 18), label: const Text('Chỉ nghe tiếng trên thanh phát')),
              ),
            ),
          ),
      ] else if (file['audio_url'] != null) ...[
        // The recording right here, as on the upload page; keyed so a new
        // upload starts from its own waveform.
        Container(
          padding: const EdgeInsets.fromLTRB(16, 14, 20, 14),
          decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(20)),
          child: WaveformPlayer(
            key: ValueKey('wf-${u['id']}'),
            audioUrl: '${file['audio_url']}',
            seed: int.tryParse('${u['id']}') ?? 0,
            durationHint: dur,
            trailing: file['bitrate'] != null ? '${file['bitrate']} kbps' : null,
          ),
        ),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(onPressed: () => _listen(u), icon: const Icon(Icons.queue_music_rounded, size: 18), label: const Text('Nghe trên thanh phát')),
        ),
      ],
      const SizedBox(height: 10),
      // Same-title songs (any composer): the count and the way to compare,
      // for every upload type.
      // Thay thế: the original song's name, no same-title check (it is
      // that song).
      if (u['type'] == 'replace')
        field('Tên bài', '${u['title'] ?? ''}', value: ReplaceTitle(upload: u, prefix: false, style: body(TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.text))))
      else
        field('Tên bài', u['title']?.toString(), status: _dupes == null
            ? null
            : (_dupes! > 0
                ? InkWell(
                    onTap: () => context.push('/search', extra: '${u['title']}'),
                    child: Text.rich(TextSpan(children: [
                      TextSpan(text: '${formatInt(_dupes)} bài có tên giống · ', style: TextStyle(color: AppColors.warningText)),
                      TextSpan(text: 'So sánh ›', style: TextStyle(color: AppColors.accentLight)),
                    ]), style: body(const TextStyle(fontSize: 13, fontWeight: FontWeight.w800))),
                  )
                : _khoTag('bài mới', AppColors.textMuted))),
      field('Loại', uploadTypeLabel(u['type'])),
      field('Sáng tác', u['composers']?.toString(), kho: 'composers'),
      field('Lời thơ', u['poets']?.toString(), kho: 'poets'),
      field('Soạn giả', u['recomposers']?.toString(), kho: 'recomposers'),
      field('Trình bày', u['artists']?.toString(), kho: 'artists'),
      field('Đệm', [u['accompaniment_instrument'], u['accompanists']].where((x) => '${x ?? ''}'.trim().isNotEmpty).join(' · ')),
      field('Năm sáng tác', u['year']?.toString()),
      field('Năm thu', u['record_year']?.toString()),
      field('Nguồn', u['source']?.toString()),
      field('Đường dẫn', u['link']?.toString()),
      field('Ghi chú', u['note']?.toString()),
      field('Lý do', u['reason']?.toString()),
      SameRecordings(key: ValueKey('same-${u['id']}'), upload: u),
      // Bản nhạc: the scans sent vs the composer's sheet in the archive
      // (bản gốc + phiên bản), as on web /admin/gui-bai.
      if (u['type'] == 'sheet')
        SameSheets(key: ValueKey('sheets-${u['id']}'), upload: u)
      else if (images.isNotEmpty) ...[
        const SizedBox(height: 16),
        Text('ẢNH GỬI KÈM · ${images.length}', style: AppText.eyebrow),
        const SizedBox(height: 8),
        ImageStrip(urls: images),
      ],
      if (lyrics.isNotEmpty) ...[
        const SizedBox(height: 16),
        Text('LỜI GỬI KÈM', style: AppText.eyebrow),
        const SizedBox(height: 6),
        Builder(builder: (context) {
          final lines = lyrics.split('\n');
          final long = lines.length > _lyricsFold + 2;
          final shown = long && !_lyricsOpen ? lines.take(_lyricsFold).join('\n') : lyrics;
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SelectableText(shown, style: body(TextStyle(fontSize: 16, height: 1.6, color: AppColors.text))),
            if (long)
              TextButton.icon(
                style: TextButton.styleFrom(padding: EdgeInsets.zero),
                onPressed: () => setState(() => _lyricsOpen = !_lyricsOpen),
                icon: Icon(_lyricsOpen ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 20),
                label: Text(_lyricsOpen ? 'Thu gọn' : 'Xem thêm (${lines.length - _lyricsFold} dòng)'),
              ),
          ]);
        }),
      ],
      const SizedBox(height: 20),
      // Phone: one row of decisions, swiped sideways when it doesn't fit.
      // Desktop keeps the wrap with the J/K hints.
      Builder(builder: (context) {
        final buttons = <Widget>[
          if (!decided) ...[
            PillButton(label: _k('Duyệt', 'A'), icon: Icons.check_rounded, loading: _busy, onTap: () => _decide('approve')),
            PillButton(label: _k('Chưa chắc', 'N'), icon: Icons.help_outline_rounded, primary: false, onTap: _busy ? null : () => _decide('not_sure')),
            PillButton(label: _k('Từ chối', 'R'), icon: Icons.close_rounded, primary: false, danger: true, onTap: _busy ? null : () => _decide('reject')),
          ],
          PillButton(label: 'Sửa thông tin', icon: Icons.edit_outlined, primary: false, onTap: () async {
            final r = await context.push<String>('/bai-gui/${u['id']}');
            if (!mounted) return;
            // Decided or edited on the upload page: refresh this queue.
            if (r != null) { _load(); _loadCounts(); }
          }),
        ];
        if (_phone) {
          return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              // IntrinsicWidth: the pill's label is Flexible, which an
              // unbounded horizontal scroll can't lay out on its own.
              for (var i = 0; i < buttons.length; i++) ...[if (i > 0) const SizedBox(width: 10), IntrinsicWidth(child: buttons[i])],
            ]),
          );
        }
        return Wrap(spacing: 10, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
          ...buttons,
          const SizedBox(width: 12),
          // J and K wrap together, never split over two lines.
          Row(mainAxisSize: MainAxisSize.min, children: [_kbd('J', 'bài sau'), const SizedBox(width: 12), _kbd('K', 'bài trước')]),
        ]);
      }),
    ]);
  }
}
