import 'package:flutter_test/flutter_test.dart';
import 'package:bcdcnt/services/web_links.dart';

String? r(String url) => webLinkRedirect(Uri.parse(url));

void main() {
  test('song kinds carry their type', () {
    expect(r('https://bcdcnt.net/bai-hat/theo-dang-ta-di-1889.html'), '/song/1889?type=song');
    expect(r('https://bcdcnt.net/dan-ca/ly-cay-da-12.html'), '/song/12?type=folk');
    expect(r('https://bcdcnt.net/thanh-vien-hat/x-7.html'), '/song/7?type=karaoke');
  });

  test('comment anchor', () {
    expect(r('https://bcdcnt.net/bai-hat/theo-dang-ta-di-1889.html#comment-77843'), '/song/1889?type=song&comment=77843');
    expect(r('https://bcdcnt.net/thao-luan/abc-5.html#comment-9'), '/thao-luan/5?binh-luan=9');
  });

  test('other detail pages', () {
    expect(r('https://bcdcnt.net/tu-lieu/anh-cu-1747.html'), '/tu-lieu/chi-tiet/1747');
    expect(r('https://bcdcnt.net/sheet/abc-3.html'), '/sheet/3');
    expect(r('https://bcdcnt.net/playlist/nhac-xua-44.html'), '/playlist/44');
    expect(r('https://bcdcnt.net/dien-dan/tin-tuc-8'), '/dien-dan/8');
  });

  test('renamed pages', () {
    expect(r('https://bcdcnt.net/thu-vien'), '/library');
    expect(r('https://bcdcnt.net/tim-kiem?q=Trịnh'), '/search?q=Tr%E1%BB%8Bnh');
    expect(r('https://bcdcnt.net/tu-lieu'), '/tu-lieu/hinh-anh');
  });

  test('app routes pass through', () {
    for (final p in ['/', '/song/12', '/nghe-si/thanh-huyen', '/dan-ca/quan-ho', '/tu-lieu/video', '/dien-dan/8', '/playlist/44/sua', '/thao-luan/5', '/user/9']) {
      expect(r(p), isNull, reason: p);
    }
    expect(r('/nghe-si/'), '/nghe-si');
  });
}
