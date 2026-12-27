import 'package:flutter_test/flutter_test.dart';
import 'package:bcdcnt/screens/playlist_detail_screen.dart';

Map<String, dynamic> s(int itemId, String title, [int? year]) =>
    {'_itemId': '$itemId', 'title': title, if (year != null) 'sheet': {'year': year}};

void main() {
  // Playlist order: position, not item id (the owner dragged them around).
  final items = [s(3, 'Đất nước', 1980), s(1, 'Bài ca Hà Nội', 1966), s(5, 'Ánh trăng'), s(2, 'Em ơi Hà Nội phố', 1984), s(4, 'đường tới ngày vinh quang', 1990)];
  List<String> titles(int mode, [String q = '']) => [for (final x in sortPlaylistItems(items, mode, q)) x['title'] as String];

  test('thứ tự playlist giữ nguyên', () {
    expect(titles(0), ['Đất nước', 'Bài ca Hà Nội', 'Ánh trăng', 'Em ơi Hà Nội phố', 'đường tới ngày vinh quang']);
  });
  test('tên A→Z / Z→A theo tiếng Việt, không phân biệt dấu và hoa thường', () {
    expect(titles(1), ['Ánh trăng', 'Bài ca Hà Nội', 'Đất nước', 'đường tới ngày vinh quang', 'Em ơi Hà Nội phố']);
    expect(titles(2), ['Em ơi Hà Nội phố', 'đường tới ngày vinh quang', 'Đất nước', 'Bài ca Hà Nội', 'Ánh trăng']);
  });
  test('mới thêm / thêm sớm nhất theo id mục', () {
    expect(titles(3).first, 'Ánh trăng');
    expect(titles(4).first, 'Bài ca Hà Nội');
  });
  test('năm sáng tác, bài không rõ năm xuống cuối', () {
    expect(titles(5), ['đường tới ngày vinh quang', 'Em ơi Hà Nội phố', 'Đất nước', 'Bài ca Hà Nội', 'Ánh trăng']);
    expect(titles(6), ['Bài ca Hà Nội', 'Đất nước', 'Em ơi Hà Nội phố', 'đường tới ngày vinh quang', 'Ánh trăng']);
  });
  test('lọc theo tên không dấu', () {
    expect(titles(1, 'ha noi'), ['Bài ca Hà Nội', 'Em ơi Hà Nội phố']);
    expect(titles(0, 'duong'), ['đường tới ngày vinh quang']);
  });
}
