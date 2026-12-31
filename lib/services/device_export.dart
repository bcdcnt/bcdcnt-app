import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';

import 'auth.dart';
import 'offline_store.dart';

/// "Tải file mp3 về máy": the song as an ordinary file the user keeps
/// (Files / Downloads / Finder), unlike "Đã tải về", which lives inside the
/// app. The bytes come through [OfflineStore.download] — the same `download`
/// mutation, rate limit and counter as the web, with its resume-on-drop — and
/// are then handed to the system save dialog: "Lưu thành…" on desktop, the
/// document picker on Android ("Tải xuống" by default) and iOS ("Lưu vào
/// Tệp"). A song that was not in "Đã tải về" before is not left there.
///
/// Returns null when saved, '' when the user cancelled the dialog, or a
/// Vietnamese message.
Future<String?> saveSongToDevice(Map<String, dynamic> song, AuthProvider auth) async {
  final store = OfflineStore.instance;
  await store.load();
  final wasSaved = store.isSaved(song);
  if (!wasSaved) {
    final err = await store.download(song, auth);
    if (err != null) return err;
  }
  try {
    final path = store.localPath(song);
    if (path == null) return 'Không tìm thấy file vừa tải, vui lòng thử lại';
    final name = deviceFileName(song);
    if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
      // Mobile: the picker writes the bytes itself (scoped storage / Files).
      final out = await FilePicker.platform.saveFile(
        dialogTitle: 'Lưu file mp3',
        fileName: name,
        type: FileType.custom,
        allowedExtensions: const ['mp3'],
        bytes: await File(path).readAsBytes(),
      );
      return out == null ? '' : null;
    }
    // Desktop: the dialog only names the file; copy it there.
    final out = await FilePicker.platform.saveFile(
      dialogTitle: 'Lưu file mp3',
      fileName: name,
      type: FileType.custom,
      allowedExtensions: const ['mp3'],
    );
    if (out == null) return '';
    await File(path).copy(out.toLowerCase().endsWith('.mp3') ? out : '$out.mp3');
    return null;
  } catch (e) {
    debugPrint('saveSongToDevice: $e');
    return 'Không lưu được file ra máy, vui lòng thử lại';
  } finally {
    if (!wasSaved) await store.remove(song);
  }
}

/// "Tên bài - Người trình bày.mp3", without the characters Windows, Android
/// and iOS refuse in file names.
@visibleForTesting
String deviceFileName(Map song) {
  String first(dynamic list) {
    final data = list is Map ? list['data'] : list;
    if (data is List && data.isNotEmpty && data.first is Map) {
      final m = data.first as Map;
      return '${m['title'] ?? m['username'] ?? ''}'.trim();
    }
    return '';
  }
  final title = '${song['title'] ?? ''}'.trim();
  final by = first(song['artists']);
  var name = [if (title.isNotEmpty) title, if (by.isNotEmpty) by].join(' - ');
  name = name.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  if (name.length > 120) name = name.substring(0, 120).trim();
  if (name.isEmpty) name = 'bai-hat-${song['id'] ?? ''}';
  return '$name.mp3';
}
