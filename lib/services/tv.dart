import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';

/// Android TV / Google TV (góp ý: app cho Android TV). The TV gets the
/// desktop layout (it is ≥ 900 wide); what differs is the remote: every
/// tappable thing must take focus and show it clearly (see FocusTap).
class Tv {
  static bool isTv = false;

  /// Asks Android once, before the first frame. Everywhere else: false.
  static Future<void> init() async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      isTv = await const MethodChannel('bcdcnt/device').invokeMethod<bool>('isTv') ?? false;
    } catch (_) {}
  }
}
