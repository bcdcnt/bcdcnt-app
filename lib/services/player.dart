import 'dart:async';
import 'dart:convert';
import 'dart:io' show File, FileMode, Platform;
import 'dart:math';
import 'dart:ui' show Offset;
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'offline_store.dart';
import 'play_tracker.dart';
import 'analytics.dart';

enum PlayerRepeatMode { off, all, one }

typedef FetchMoreFn = Future<List<Map<String, dynamic>>> Function(List<Map<String, dynamic>> currentQueue);

/// Optional callback invoked when shuffle/repeat changes so the host app
/// can persist the change (e.g. via the updateMe GraphQL mutation).
typedef OnPlayerSettingChanged = Future<void> Function(String key, Object value);

const _songKinds = {'song', 'folk', 'instrumental', 'poem', 'karaoke'};
const _typenameKinds = {'Song': 'song', 'Folk': 'folk', 'Instrumental': 'instrumental', 'Poem': 'poem', 'Karaoke': 'karaoke'};

/// Which table a song row comes from: song (tân nhạc) / folk / instrumental /
/// poem / karaoke. The API's own `file_type` field means the media kind
/// ("audio"/"video"), so screens stamp the real kind into `file_type`; when
/// they didn't, fall back to `__typename`. IDs repeat across tables, so a
/// wrong kind loads a different song with the same id.
String songKind(Map? song, [String fallback = 'song']) {
  final ft = song?['file_type']?.toString();
  if (_songKinds.contains(ft)) return ft!;
  return _typenameKinds[song?['__typename']?.toString()] ?? fallback;
}

/// Same song = same id *and* same table: song 12 and folk 12 are different.
bool sameSong(Map? a, Map? b) =>
    a != null && b != null && a['id']?.toString() == b['id']?.toString() && songKind(a) == songKind(b);

/// BCDCNT_PLAYER_LOG=1: append player state changes to
/// <temp>/bcdcnt_player.log (desktop debugging of auto-advance).
final File? _traceFile = (!kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS) && Platform.environment['BCDCNT_PLAYER_LOG'] == '1')
    ? File('${Platform.environment['TEMP'] ?? Platform.environment['TMPDIR'] ?? '/tmp'}/bcdcnt_player.log')
    : null;
void _trace(String m) {
  try {
    _traceFile?.writeAsStringSync('${DateTime.now().toIso8601String()} $m\n', mode: FileMode.append);
  } catch (_) {}
}

class PlayerProvider extends ChangeNotifier {
  final AudioPlayer _player = AudioPlayer();
  Map<String, dynamic>? _currentSong;
  List<Map<String, dynamic>> _queue = [];
  /// Shuffle plays every song once before any repeats: songs already heard
  /// this round (kind-id). Cleared when a new queue starts.
  final Set<String> _shuffleHeard = {};
  static String _songKey(Map<String, dynamic> s) => '${songKind(s)}-${s['id']}';
  int _currentIndex = 0;
  bool _isPlaying = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  bool _shuffle = false;
  PlayerRepeatMode _repeat = PlayerRepeatMode.off;
  double _volume = 1.0;
  bool _muted = false;
  double _playbackRate = 1.0;
  FetchMoreFn? _fetchMore;
  bool _isFetchingMore = false;
  OnPlayerSettingChanged? _onSettingChanged;
  // Track which user's settings we've already applied so we don't re-apply
  // (and re-trigger sync to server) on every notifyListeners.
  String? _appliedForUserId;
  PlayTracker? _tracker;
  // ignore: unused_field
  late final AppLifecycleListener _life;
  // Sleep timer — either a fixed duration timer (5/10/15/30/60 min) or the
  // sentinel "end of current song" mode (we wait for natural song completion
  // and pause instead of advancing). UI binds to these getters.
  Timer? _sleepTimer;
  DateTime? _sleepFiresAt;
  bool _sleepEndOfSong = false;
  // Human-readable source label — e.g. "Gợi ý cho bạn", "Daily Mix",
  // "Playlist: X". Surfaces in the FullPlayer header so the user
  // remembers where the current queue came from. Caller passes it
  // through `playSong(..., sourceLabel: ...)`.
  String? _sourceLabel;
  // Who started the current queue (e.g. "song-folk-12" for a song page's
  // [song + suggestions]). Lets that screen extend its own queue later
  // without clobbering a queue someone else started meanwhile.
  String? _contextId;
  // Songs played before the current one (kind-id), for "Bài trước" while
  // shuffling: back to what was actually heard, not to index - 1.
  final List<String> _history = [];

  // Collapse the floating mini-player into a thumbnail-only pill.
  // Shared across screens so toggling on one route persists when
  // the user navigates — local widget state would reset on each
  // mount (mini-player is hosted per-screen).
  bool _miniCollapsed = false;
  // Where the user dragged the collapsed pill last. Null means
  // "default anchor" (bottom-right). When non-null the value is the
  // top-left offset in screen coordinates of the pill's container.
  Offset? _miniOffset;
  // FullPlayer mounts itself via initState and clears on dispose so
  // the root-level pill can self-hide while the full-screen player is
  // visible (otherwise the pill floats on top of it).
  bool _fullPlayerOpen = false;
  // Buffering/loading flag for the spinner on play buttons, and a one-shot
  // error signal the shell turns into a "Không phát được bài này" toast.
  bool _isLoading = false;
  final ValueNotifier<int> playErrorTick = ValueNotifier(0);
  // The last song comes back on launch, paused where it stopped (no "Nghe
  // tiếp" card needed): [_restored] until ▶ loads it, then [_resumeAt] seeks.
  bool _restored = false;
  Duration? _resumeAt;
  DateTime _lastSave = DateTime.fromMillisecondsSinceEpoch(0);

  Map<String, dynamic>? get currentSong => _currentSong;
  List<Map<String, dynamic>> get queue => _queue;
  int get currentIndex => _currentIndex;
  bool get isPlaying => _isPlaying;
  bool get isLoading => _isLoading;
  Duration get position => _position;
  final ValueNotifier<Duration> positionNotifier = ValueNotifier(Duration.zero);
  Duration get duration => _duration;
  double get progress => _duration.inMilliseconds > 0 ? _position.inMilliseconds / _duration.inMilliseconds : 0;
  bool get shuffle => _shuffle;
  PlayerRepeatMode get repeat => _repeat;
  double get volume => _volume;
  bool get muted => _muted;
  double get playbackRate => _playbackRate;
  bool get hasSleepTimer => _sleepTimer != null || _sleepEndOfSong;
  bool get sleepEndOfSong => _sleepEndOfSong;
  String? get sourceLabel => _sourceLabel;
  String? get contextId => _contextId;

  /// Position of [song] in the queue, or -1.
  int indexOf(Map? song) => _queue.indexWhere((s) => sameSong(s, song));
  bool get miniCollapsed => _miniCollapsed;
  Offset? get miniOffset => _miniOffset;
  void toggleMiniCollapsed() {
    _miniCollapsed = !_miniCollapsed;
    // Reset position when re-expanding so toggling collapse twice in
    // a row doesn't strand the pill where the user previously
    // dragged it.
    if (!_miniCollapsed) _miniOffset = null;
    notifyListeners();
  }
  void setMiniOffset(Offset offset) {
    _miniOffset = offset;
    notifyListeners();
  }
  bool get fullPlayerOpen => _fullPlayerOpen;
  void setFullPlayerOpen(bool open) {
    if (_fullPlayerOpen == open) return;
    _fullPlayerOpen = open;
    notifyListeners();
  }
  // Remaining time on the fixed-duration sleep timer (null when no timer or
  // when in end-of-song mode). UI uses this for the live countdown label.
  Duration? get sleepRemaining {
    if (_sleepFiresAt == null) return null;
    final r = _sleepFiresAt!.difference(DateTime.now());
    return r.isNegative ? Duration.zero : r;
  }

  AudioPlayer get audioPlayer => _player;

  PlayerProvider() {
    // Backgrounded: the app may be killed there, so send the current play now.
    _life = AppLifecycleListener(onPause: () => _tracker?.flush(), onDetach: () => _tracker?.flush());
    _player.playingStream.listen((playing) {
      _isPlaying = playing;
      // Hand pause/resume signals to the play tracker so accumulated time
      // reflects only foreground listening.
      if (playing) {
        _tracker?.onResume();
      } else {
        _tracker?.onPause();
        _saveLast();
      }
      notifyListeners();
    });
    // Position ticks several times a second. Publishing them through
    // notifyListeners() rebuilt every widget watching the player (20+
    // screens) on each tick, which is what made scrolling stutter while
    // music played. Only progress bars/timestamps listen to [positionNotifier].
    _player.positionStream.listen((pos) {
      _position = pos;
      // Only once this load is ready: media_kit still reports the previous
      // song's position for a moment after the next one starts loading.
      if (pos > Duration.zero && _readySeen) _lastGoodPosition = pos;
      positionNotifier.value = pos;
      _tracker?.onTimeUpdate();
      if (_isPlaying && DateTime.now().difference(_lastSave) > const Duration(seconds: 15)) _saveLast();
    });
    _player.durationStream.listen((dur) {
      _duration = dur ?? Duration.zero;
      notifyListeners();
    });
    _player.playerStateStream.listen((state) {
      final loading = state.processingState == ProcessingState.loading || state.processingState == ProcessingState.buffering;
      if (loading != _isLoading) {
        _isLoading = loading;
        notifyListeners();
      }
      // Network dropping mid-song leaves the player buffering forever with
      // no sound. Give it 20s, then surface the "Thử lại / Bài tiếp" bar.
      _stallTimer?.cancel();
      if (state.processingState == ProcessingState.ready) {
        _readySeen = true;
        // Playback came back on its own: take the error bar down.
        if (state.playing) playRecovered.value++;
      }
      // Only a stall *after* the song started counts (a slow first load on
      // 3G is not an error).
      if (loading && state.playing && _readySeen) {
        final gen = _loadGen;
        _stallTimer = Timer(const Duration(seconds: 20), () {
          if (_isLoading && gen == _loadGen) _reportPlayError();
        });
      }
      // One end per load. media_kit (Windows/Linux) reports "completed"
      // more than once for one song: the state bounces completed →
      // buffering → completed, and the old song's completion can land
      // after the next song has started loading. Each of those advanced the
      // queue again, so every other song was skipped (5 → 7). Count an end
      // only once per load, and only after this song actually played (a
      // completion arriving while the next one is still at 0:00 is stale).
      final ended = state.processingState == ProcessingState.completed &&
          _lastProcessing != ProcessingState.completed &&
          _endedGen != _loadGen &&
          _lastGoodPosition > const Duration(seconds: 1);
      if (_traceFile != null && (state.processingState != _lastProcessing || state.processingState == ProcessingState.completed)) {
        _trace('state ${state.processingState.name} playing=${state.playing} gen=$_loadGen endedGen=$_endedGen pos=${_lastGoodPosition.inSeconds}s idx=$_currentIndex ended=$ended');
      }
      _lastProcessing = state.processingState;
      if (ended) {
        _endedGen = _loadGen;
        _tracker?.endSession(reason: 'completed');
        _onSongEnded();
      }
    }, onError: (Object e, StackTrace __) => _onStreamError(e));
    _player.playbackEventStream.listen((_) {}, onError: (Object e, StackTrace __) => _onStreamError(e));
    _restoreLast();
  }

  static const _lastKey = 'player_last';

  /// Song, part of the queue and position, for [_restoreLast] next launch.
  Future<void> _saveLast() async {
    final song = _currentSong;
    if (song == null || _restored) return;
    _lastSave = DateTime.now();
    try {
      final from = (_currentIndex - 50).clamp(0, _queue.length);
      final p = await SharedPreferences.getInstance();
      await p.setString(_lastKey, jsonEncode({
        'song': song,
        'queue': _queue.skip(from).take(300).toList(),
        'index': _currentIndex - from,
        'label': _sourceLabel,
        'pos': _position.inMilliseconds,
      }));
    } catch (_) {}
  }

  Future<void> _restoreLast() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_lastKey);
      if (raw == null || _currentSong != null) return;
      final m = jsonDecode(raw) as Map;
      final song = Map<String, dynamic>.from(m['song'] as Map);
      _queue = [for (final s in (m['queue'] as List? ?? const [])) if (s is Map) Map<String, dynamic>.from(s)];
      if (_queue.isEmpty) _queue = [song];
      _currentIndex = ((m['index'] as num?)?.toInt() ?? 0).clamp(0, _queue.length - 1);
      _currentSong = song;
      _sourceLabel = m['label']?.toString();
      _position = Duration(milliseconds: (m['pos'] as num?)?.toInt() ?? 0);
      positionNotifier.value = _position;
      final d = song['file']?['duration'];
      if (d is num) _duration = Duration(milliseconds: (d * 1000).round());
      _restored = true;
      notifyListeners();
    } catch (_) {}
  }

  void _onStreamError(Object e) {
    if (e is PlayerInterruptedException) return;
    _reportPlayError();
  }

  /// Bumped when playback recovers, so the shell can hide the error bar.
  final ValueNotifier<int> playRecovered = ValueNotifier(0);
  // One load = one generation: errors from a load the user already replaced
  // (tapped another song) are ignored, and each load reports at most once.
  int _loadGen = 0;
  int _reportedGen = -1;
  bool _readySeen = false;

  Timer? _stallTimer;
  Duration _lastGoodPosition = Duration.zero;
  ProcessingState? _lastProcessing;
  int _endedGen = -1;

  void _reportPlayError() {
    if (_reportedGen == _loadGen) return;
    _reportedGen = _loadGen;
    _stallTimer?.cancel();
    _isLoading = false;
    playErrorTick.value++;
    notifyListeners();
  }

  /// Reload the current song from where it stopped (after a network drop).
  /// Same listen session (no second play counted), resumes at the spot.
  Future<void> retryCurrent() async {
    final song = _currentSong;
    if (song == null) return;
    // just_audio may already have reset the position after the error.
    final at = _lastGoodPosition > const Duration(seconds: 2) ? _lastGoodPosition : Duration.zero;
    final url = song['audioUrl'] ?? song['file']?['audio_url'];
    final local = OfflineStore.instance.localPath(song);
    if (url == null && local == null) return;
    final gen = ++_loadGen;
    _readySeen = false;
    try {
      if (local != null) {
        await _player.setFilePath(local, initialPosition: at);
      } else {
        await _player.setUrl(url, initialPosition: at);
      }
      // play() completes only when playback stops; don't wait on it.
      unawaited(_player.play().catchError((Object e) { if (gen == _loadGen) _onStreamError(e); }));
    } on PlayerInterruptedException {
      return;
    } catch (_) {
      if (gen == _loadGen) _reportPlayError();
    }
  }

  /// Wire the listen-tracker. Called once from the auth bridge on app
  /// start. Pass `null` to disable tracking (e.g. user signed out).
  void setLogListenFn(LogListenFn? fn) {
    _tracker = fn == null ? null : PlayTracker(fn);
  }

  Future<void> _onSongEnded() async {
    // Sleep timer "end of song" mode — pause when this track finishes
    // instead of auto-advancing. Clear the flag once consumed.
    if (_sleepEndOfSong) {
      _sleepEndOfSong = false;
      notifyListeners();
      await _player.pause();
      return;
    }
    if (_repeat == PlayerRepeatMode.one) {
      // Each loop is a new listen (the finished one was sent on "completed").
      final s = _currentSong;
      final id = s?['id']?.toString();
      if (s != null && id != null) {
        final dur = (s['file']?['duration'] is num) ? (s['file']['duration'] as num).toDouble() : null;
        _tracker?.startSession(songId: id, objectType: songKind(s), songDuration: dur, source: 'repeat-one');
      }
      // Same load, next loop: let its end count again.
      _endedGen = -1;
      _lastGoodPosition = Duration.zero;
      await _player.seek(Duration.zero);
      await _player.play();
      return;
    }
    final next = _nextIndex();
    if (next != null) await playAtIndex(next, source: 'auto-next');
  }

  /// Index the queue advances to (respecting shuffle / repeat-all), or null
  /// at the end of a non-repeating queue. Shared by auto-advance and the
  /// Next button so they never disagree.
  int? _nextIndex() {
    if (_queue.isEmpty) return null;
    if (_shuffle) {
      if (_queue.length <= 1) return null;
      final cur = _currentIndex.clamp(0, _queue.length - 1);
      _shuffleHeard.add(_songKey(_queue[cur]));
      var left = [for (var i = 0; i < _queue.length; i++) if (i != cur && !_shuffleHeard.contains(_songKey(_queue[i]))) i];
      if (left.isEmpty) {
        // Everything heard once: start a fresh round and keep playing.
        _shuffleHeard
          ..clear()
          ..add(_songKey(_queue[cur]));
        left = [for (var i = 0; i < _queue.length; i++) if (i != cur) i];
      }
      return left[Random().nextInt(left.length)];
    }
    final next = _currentIndex + 1;
    if (next < _queue.length) return next;
    return _repeat == PlayerRepeatMode.all ? 0 : null;
  }

  /// Whether Next has somewhere to go (end of queue + repeat-all wraps).
  bool get hasNext {
    if (_queue.isEmpty) return false;
    if (_shuffle) return _queue.length > 1;
    return _currentIndex < _queue.length - 1 || _repeat == PlayerRepeatMode.all;
  }

  /// Start a fixed-duration sleep timer. Cancels any previous timer first.
  /// Pass [Duration.zero] / negative to clear.
  void setSleepTimer(Duration d) {
    _sleepTimer?.cancel();
    _sleepEndOfSong = false;
    if (d <= Duration.zero) {
      _sleepTimer = null;
      _sleepFiresAt = null;
      notifyListeners();
      return;
    }
    _sleepFiresAt = DateTime.now().add(d);
    _sleepTimer = Timer(d, () {
      _player.pause();
      _sleepTimer = null;
      _sleepFiresAt = null;
      notifyListeners();
    });
    notifyListeners();
  }

  /// Sleep at the end of the currently-playing song. No fixed countdown —
  /// `_onSongEnded` consumes the flag and pauses instead of advancing.
  void setSleepEndOfSong(bool on) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepFiresAt = null;
    _sleepEndOfSong = on;
    notifyListeners();
  }

  void cancelSleepTimer() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepFiresAt = null;
    _sleepEndOfSong = false;
    notifyListeners();
  }

  /// Play [song]. With [list]: that list becomes the queue (an explicit
  /// "play from here" — the only way a queue gets replaced). Without: move
  /// within the current queue (next/prev, a queue row, auto-advance).
  Future<void> playSong(Map<String, dynamic> song, [List<Map<String, dynamic>>? list, String source = 'manual', String? sourceLabel]) =>
      _start(song, list, source, sourceLabel, null, null);

  /// Play [list] from row [index] — the exact row, so a song listed twice
  /// starts where it was tapped. [contextId] names the starter (see
  /// [contextId]).
  Future<void> playFrom(List<Map<String, dynamic>> list, int index, {String source = 'manual', String? label, String? contextId}) {
    if (list.isEmpty) return Future.value();
    final i = index.clamp(0, list.length - 1);
    return _start(list[i], list, source, label, i, contextId);
  }

  Future<void> _start(Map<String, dynamic> song, List<Map<String, dynamic>>? list, String source, String? sourceLabel, int? index, String? contextId) async {
    _trace('start "${song['title']}" source=$source list=${list?.length} idx=$_currentIndex');
    if (list == null && _currentSong != null && !sameSong(_currentSong, song)) {
      _history.add(_songKey(_currentSong!));
      if (_history.length > 300) _history.removeAt(0);
    }
    _restored = false;
    _currentSong = song;
    _lastGoodPosition = Duration.zero;
    if (list != null) {
      _queue = list;
      _shuffleHeard.clear();
      _history.clear();
      _contextId = contextId;
      // A refill callback belongs to the queue that registered it (e.g. a
      // song page's suggestions); a new list must not inherit it. Callers
      // that want one set it again right after this call.
      _fetchMore = null;
      _currentIndex = index ?? list.indexWhere((s) => sameSong(s, song));
      if (_currentIndex < 0) _currentIndex = 0;
      // Refresh the label only when a fresh queue is supplied — calls
      // that inherit the existing queue (next/prev advance, reorder)
      // shouldn't blow away the previously-set context.
      _sourceLabel = sourceLabel;
    }
    notifyListeners();

    final url = song['audioUrl'] ?? song['file']?['audio_url'];
    // Songs saved in "Đã tải về" play from the phone, with or without network.
    final local = OfflineStore.instance.localPath(song);
    final gen = ++_loadGen;
    _readySeen = false;
    if (url == null && local == null) {
      // Nothing to play: stop the previous song rather than leave it
      // playing under the new title, and say so.
      await _player.stop();
      _reportPlayError();
      return;
    }

    // Begin a tracking session before audio loads so we accumulate time
    // from the very first frame. `source=manual` means the user actively
    // chose to play this song; `queue` is auto-advance; `autoplay` is the
    // (now-removed) detail-page auto-start, which never logs.
    final id = song['id']?.toString();
    final type = songKind(song);
    final dur = (song['file']?['duration'] is num) ? (song['file']['duration'] as num).toDouble() : null;
    if (id != null) {
      // Everything the Đài plays (first song and each one after) is a radio
      // listen — the Đài's "N người đang nghe cùng" counts only these.
      final src = (_sourceLabel ?? '').startsWith('Đài BCĐCNT') ? 'radio' : source;
      _tracker?.startSession(songId: id, objectType: type, songDuration: dur, source: src);
      // Fire-and-forget GA4 event so dashboards can see which sources
      // (manual click vs auto-queue) actually convert into plays.
      // Title is included so reports stay readable without joining
      // the song catalogue back in.
      Analytics.logEvent('song_play', {
        'song_id': id,
        'song_type': type,
        'source': src,
        if (song['title'] != null) 'song_title': song['title'].toString(),
      });
    }

    try {
      if (local != null) {
        await _player.setFilePath(local);
      } else {
        await _player.setUrl(url);
      }
      if (gen != _loadGen) return;
      // Resuming the song restored at launch: back to where it stopped.
      if (_resumeAt case final at?) {
        _resumeAt = null;
        await _player.seek(at);
      }
      // play() completes only when playback stops: don't await it, or the
      // queue refill below would wait until the user pauses.
      unawaited(_player.play().catchError((Object e) { if (gen == _loadGen) _onStreamError(e); }));
    } on PlayerInterruptedException {
      return;
    } catch (_) {
      if (gen == _loadGen) _reportPlayError();
    }
    _maybeRefillQueue();
    _saveLast();
  }

  /// Replace the queue without changing the currently-playing song.
  /// If the current song is in the new queue, sync currentIndex to its position;
  /// otherwise leave the player as-is.
  void setQueue(List<Map<String, dynamic>> list, {int startIndex = 0}) {
    _queue = list;
    if (_currentSong != null) {
      final idx = list.indexWhere((s) => sameSong(s, _currentSong));
      _currentIndex = idx >= 0 ? idx : startIndex.clamp(0, list.isEmpty ? 0 : list.length - 1);
    } else {
      _currentIndex = startIndex.clamp(0, list.isEmpty ? 0 : list.length - 1);
    }
    notifyListeners();
  }

  /// Append to a queue that [contextId] started (e.g. a song page adding its
  /// suggestions once they load); songs already queued are skipped, and
  /// anything the user queued meanwhile stays. Ignored when another screen
  /// has started a queue since — that one is the user's now.
  bool extendOwnQueue(String contextId, List<Map<String, dynamic>> more, {FetchMoreFn? fetchMore}) {
    if (_contextId != contextId || _currentSong == null) return false;
    final add = [for (final s in more) if (indexOf(s) < 0) s];
    if (add.isNotEmpty) _queue = [..._queue, ...add];
    if (fetchMore != null) _fetchMore = fetchMore;
    notifyListeners();
    return true;
  }

  Future<void> playAtIndex(int index, {String source = 'manual'}) async {
    if (index < 0 || index >= _queue.length) return;
    _currentIndex = index;
    await playSong(_queue[index], null, source);
    _maybeRefillQueue();
  }

  /// A tap on a queue row. The row already playing is left alone (paused:
  /// resumed) instead of reloading the song from 0:00.
  Future<void> jumpToIndex(int index) async {
    if (index == _currentIndex && index < _queue.length && _currentSong != null && sameSong(_queue[index], _currentSong!)) {
      if (!_isPlaying) await _player.play();
      return;
    }
    await playAtIndex(index);
  }

  /// Register a callback to extend the queue when we get near the end.
  /// Passing null disables auto-refill.
  void setFetchMore(FetchMoreFn? fn) {
    _fetchMore = fn;
  }

  /// If we're within 3 songs of the end, fetch more and append.
  Future<void> _maybeRefillQueue() async {
    if (_fetchMore == null || _isFetchingMore || _queue.isEmpty) return;
    if (_currentIndex < _queue.length - 3) return;
    _isFetchingMore = true;
    try {
      final more = await _fetchMore!(List<Map<String, dynamic>>.from(_queue));
      if (more.isEmpty) {
        // No more songs available; drop the callback so we stop trying.
        _fetchMore = null;
      } else {
        // Deduplicate by id + kind against current queue
        final keys = _queue.map((s) => '${songKind(s)}-${s['id']}').toSet();
        final filtered = more.where((s) => !keys.contains('${songKind(s)}-${s['id']}')).toList();
        if (filtered.isEmpty) {
          _fetchMore = null;
        } else {
          _queue = [..._queue, ...filtered];
          notifyListeners();
        }
      }
    } catch (_) {
      // Swallow errors; retry on next trigger
    } finally {
      _isFetchingMore = false;
    }
  }

  /// Stop playback and close the mini player ("Dừng phát").
  Future<void> stop() async {
    _tracker?.endSession(reason: 'skip');
    _loadGen++;
    _stallTimer?.cancel();
    _currentSong = null;
    _queue = [];
    _currentIndex = 0;
    _fetchMore = null;
    _sourceLabel = null;
    _contextId = null;
    _history.clear();
    _restored = false;
    notifyListeners();
    await _player.stop();
    SharedPreferences.getInstance().then((p) => p.remove(_lastKey)).catchError((_) => false);
  }

  /// Pause if playing (e.g. a voice/audio clip in a comment starts).
  Future<void> pause() async {
    if (_isPlaying) await _player.pause();
  }

  Future<void> togglePlay() async {
    // Restored at launch, nothing loaded yet: load it and pick up at the spot.
    if (_restored && _currentSong != null) {
      _resumeAt = _position;
      await playSong(_currentSong!, null, 'manual');
      return;
    }
    if (_player.playing) {
      await _player.pause();
    } else {
      await _player.play();
    }
  }

  Future<void> playNext() async {
    final next = _nextIndex();
    if (next != null) await playAtIndex(next);
  }

  Future<void> playPrev() async {
    // Like every music app: a few seconds in, "Previous" restarts the song.
    if (_position > const Duration(seconds: 3) || _queue.isEmpty) {
      await _player.seek(Duration.zero);
      return;
    }
    // Back to the song actually heard before this one — in order or
    // shuffled, and after a jump in the queue (row 2 → row 8: back is 2).
    while (_history.isNotEmpty) {
      final key = _history.removeLast();
      final i = _queue.indexWhere((s) => _songKey(s) == key);
      if (i >= 0 && i != _currentIndex) {
        _currentIndex = i;
        await _start(_queue[i], null, 'manual', null, null, null);
        // _start just pushed the song we left; going back must not
        // make it the next "previous".
        if (_history.isNotEmpty) _history.removeLast();
        return;
      }
    }
    // Nothing heard before in this queue: shuffled has no "before";
    // in order, the row above.
    if (_shuffle) {
      await _player.seek(Duration.zero);
      return;
    }
    final prev = _currentIndex - 1;
    if (prev >= 0) {
      await playAtIndex(prev);
    }
  }

  /// "Phát tiếp theo": [song] right after the current one (moved there if
  /// already queued). Nothing playing: it starts now, on its own.
  void playNextInQueue(Map<String, dynamic> song) {
    if (_currentSong == null) {
      playSong(song, [song]);
      return;
    }
    if (sameSong(song, _currentSong)) return;
    final i = indexOf(song);
    if (i >= 0) {
      _queue.removeAt(i);
      if (i < _currentIndex) _currentIndex--;
    }
    _queue.insert((_currentIndex + 1).clamp(0, _queue.length), song);
    _shuffleHeard.remove(_songKey(song));
    notifyListeners();
  }

  /// "Thêm vào danh sách phát": at the end, unless it is already there.
  /// Returns false when it was already queued.
  bool addToQueue(Map<String, dynamic> song) {
    if (_currentSong == null) {
      playSong(song, [song]);
      return true;
    }
    if (indexOf(song) >= 0) return false;
    _queue = [..._queue, song];
    notifyListeners();
    return true;
  }

  Future<void> seek(Duration pos) async {
    if (_restored) {
      _position = pos;
      positionNotifier.value = pos;
      return;
    }
    await _player.seek(pos);
  }

  void toggleShuffle() {
    _shuffle = !_shuffle;
    notifyListeners();
    _onSettingChanged?.call('player_shuffle', _shuffle);
  }

  void toggleRepeat() {
    _repeat = PlayerRepeatMode.values[(_repeat.index + 1) % 3];
    notifyListeners();
    _onSettingChanged?.call('player_repeat', _repeat.name);
  }

  /// Hook for the host app to persist shuffle/repeat changes (e.g. updateMe).
  void setOnSettingChanged(OnPlayerSettingChanged? fn) {
    _onSettingChanged = fn;
  }

  /// Reorder the queue, keeping the current song's playback uninterrupted.
  /// `newIndex` follows Flutter's ReorderableListView convention where it
  /// refers to the position the item will end up in after removal — it can
  /// be one past the end of the list.
  void reorderQueue(int oldIndex, int newIndex) {
    if (_queue.isEmpty) return;
    if (oldIndex < 0 || oldIndex >= _queue.length) return;
    var target = newIndex;
    if (target > oldIndex) target -= 1;
    if (target < 0) target = 0;
    if (target >= _queue.length) target = _queue.length - 1;
    if (target == oldIndex) return;

    // Remember the active song id so we can restore the index after the
    // structural shift — playback isn't interrupted because the underlying
    // AudioPlayer keeps its current source.
    final active = _currentSong;
    final item = _queue.removeAt(oldIndex);
    _queue.insert(target, item);
    if (active != null) {
      final newCur = _queue.indexWhere((s) => sameSong(s, active));
      if (newCur >= 0) _currentIndex = newCur;
    }
    notifyListeners();
  }

  /// Drop a track from the queue at [index]. If the active track is removed,
  /// jumps to whatever song now sits at that index (or stops if the queue
  /// becomes empty / the removed track was the only one). Used by the queue
  /// panel's swipe-to-remove gesture.
  void removeFromQueue(int index) {
    if (index < 0 || index >= _queue.length) return;
    final wasActive = index == _currentIndex;
    _queue.removeAt(index);
    if (_queue.isEmpty) {
      _currentIndex = 0;
      _currentSong = null;
      audioPlayer.stop();
      notifyListeners();
      return;
    }
    if (wasActive) {
      // Resume at whatever shifted into the slot — clamp so the last track
      // removal lands on the new last item instead of indexing past the end.
      final next = index.clamp(0, _queue.length - 1);
      playAtIndex(next);
    } else if (index < _currentIndex) {
      // A track before the active one was removed — keep playback unbroken
      // by sliding the index back so it still points at the same song.
      _currentIndex -= 1;
      notifyListeners();
    } else {
      notifyListeners();
    }
  }

  /// Apply persisted player settings from the authed user payload. No-op when
  /// the same user's settings have already been applied — prevents bouncing
  /// the values when AuthProvider notifies repeatedly.
  void applyUserSettings(Map<String, dynamic>? user) {
    if (user == null) {
      _appliedForUserId = null;
      return;
    }
    final uid = user['id']?.toString();
    if (uid == null || uid == _appliedForUserId) return;
    _appliedForUserId = uid;
    bool changed = false;
    final s = user['player_shuffle'];
    if (s is bool && s != _shuffle) { _shuffle = s; changed = true; }
    final r = user['player_repeat'];
    if (r is String) {
      final mode = PlayerRepeatMode.values.firstWhere(
        (m) => m.name == r,
        orElse: () => _repeat,
      );
      if (mode != _repeat) { _repeat = mode; changed = true; }
    }
    if (changed) notifyListeners();
  }

  Future<void> setVolume(double v) async {
    _volume = v.clamp(0.0, 1.0);
    _muted = _volume == 0;
    await _player.setVolume(_muted ? 0 : _volume);
    notifyListeners();
  }

  /// Phones have hardware volume keys and no mute button in the player, so
  /// a mute left over from an older build would mean silent playback with
  /// no way to undo it.
  Future<void> ensureUnmuted() async {
    if (!_muted && _volume > 0) return;
    _muted = false;
    if (_volume <= 0) _volume = 1.0;
    await _player.setVolume(_volume);
    notifyListeners();
  }

  Future<void> toggleMute() async {
    _muted = !_muted;
    await _player.setVolume(_muted ? 0 : _volume);
    notifyListeners();
  }

  Future<void> setPlaybackRate(double rate) async {
    _playbackRate = rate.clamp(0.5, 2.0);
    await _player.setSpeed(_playbackRate);
    notifyListeners();
  }

  @override
  void dispose() {
    _stallTimer?.cancel();
    _player.dispose();
    positionNotifier.dispose();
    super.dispose();
  }
}
