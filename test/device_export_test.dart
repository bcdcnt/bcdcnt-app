import 'package:bcdcnt/services/device_export.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('tên file: tên bài - người trình bày', () {
    expect(deviceFileName({'title': 'Mùa xuân đầu tiên', 'artists': {'data': [{'title': 'Thanh Thúy'}]}}), 'Mùa xuân đầu tiên - Thanh Thúy.mp3');
  });
  test('bỏ ký tự không hợp lệ', () {
    expect(deviceFileName({'title': 'Ai/Hỏi: "vậy"?', 'artists': []}), 'Ai Hỏi vậy.mp3');
  });
  test('thiếu tên thì dùng id', () {
    expect(deviceFileName({'id': 7}), 'bai-hat-7.mp3');
  });
  test('thành viên hát: username', () {
    expect(deviceFileName({'title': 'A', 'artists': {'data': [{'username': 'phong'}]}}), 'A - phong.mp3');
  });
}
