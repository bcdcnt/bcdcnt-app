// Web links → app routes (Android App Links / iOS Universal Links, 12/2026).
//
// A tapped https://bcdcnt.net/... link opens the app with that URL's path;
// GoRouter's top-level redirect sends it through [webLinkRedirect] so the
// page the user meant opens, not an error. Paths the app already shares
// with the web (/nghe-si/:slug, /tag/:slug, /user/:id...) pass unchanged.
// Only web-shaped paths are rewritten, so in-app navigation is untouched.

const _songKinds = {
  'bai-hat': 'song',
  'dan-ca': 'folk',
  'khi-nhac': 'instrumental',
  'tieng-tho': 'poem',
  'thanh-vien-hat': 'karaoke',
};

// "/bai-hat/ten-bai-123.html" → prefix "bai-hat", id "123".
final _detailRe = RegExp(r'^/([a-z-]+)/(?:[^/]*-)?(\d+)\.html$');
final _forumRe = RegExp(r'^/dien-dan/.+-(\d+)$');
final _commentRe = RegExp(r'^comment-(\d+)$');

/// Same pages, different path in the app.
const _renamed = {
  '/thu-vien': '/library',
  '/ca-nhan': '/profile',
  '/dang-nhap': '/profile',
  '/dang-ky': '/profile',
  '/tim-kiem': '/search',
  '/tu-lieu': '/tu-lieu/hinh-anh',
  '/dong-gop': '/gop-tay',
  '/cong-dong/bai-gui': '/bai-gui-cua-toi',
};

/// The app route for a web [uri], or null when it needs no rewriting.
String? webLinkRedirect(Uri uri) {
  var path = uri.path;
  if (path.length > 1 && path.endsWith('/')) path = path.substring(0, path.length - 1);
  final commentId = _commentRe.firstMatch(uri.fragment)?.group(1);

  final renamed = _renamed[path];
  if (renamed != null) {
    final q = uri.queryParameters['q'];
    return (q != null && q.isNotEmpty) ? Uri(path: renamed, queryParameters: {'q': q}).toString() : renamed;
  }

  final m = _detailRe.firstMatch(path);
  if (m != null) {
    final prefix = m.group(1)!, id = m.group(2)!;
    final kind = _songKinds[prefix];
    if (kind != null) {
      return Uri(path: '/song/$id', queryParameters: {
        'type': kind,
        if (commentId != null) 'comment': commentId,
      }).toString();
    }
    switch (prefix) {
      case 'tu-lieu':
        return '/tu-lieu/chi-tiet/$id';
      case 'sheet':
        return '/sheet/$id';
      case 'playlist':
        return '/playlist/$id';
      case 'thao-luan':
        return commentId != null ? '/thao-luan/$id?binh-luan=$commentId' : '/thao-luan/$id';
    }
    return '/';
  }

  final f = _forumRe.firstMatch(path);
  if (f != null) return '/dien-dan/${f.group(1)}';

  if (path != uri.path) return path; // trailing slash
  return null;
}
