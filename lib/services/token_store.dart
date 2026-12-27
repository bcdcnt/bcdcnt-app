import 'dart:io' show Platform;
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Where the access/refresh tokens live: the platform's secure store
/// (Keychain on iOS/macOS, Keystore-backed on Android, DPAPI on Windows)
/// instead of SharedPreferences (a plain plist/XML file).
///
/// Rule: the secure store must never put a dialog in front of the user.
/// None of the stores used here ever does; where one is missing or refuses
/// (web, Linux, ad-hoc signed Mac builds) the tokens stay in
/// SharedPreferences. Tokens saved by older versions in SharedPreferences
/// move to the secure store on first read.
class TokenStore {
  static const _access = 'access_token';
  static const _refresh = 'refresh_token';

  // macOS: the data protection keychain (the plugin's default), which never
  // asks for a password. Team-signed builds (App Store / TestFlight) can use
  // it; ad-hoc signed ones (GitHub .zip, debug) get an error instead of a
  // prompt and fall back below. The old file-based keychain is avoided on
  // purpose: it asks for the login password whenever the signature changes.
  // accountName = the keychain "service" shown in Keychain Access; the
  // plugin's default ("flutter_secure_storage_service") is shared by every
  // Flutter app, so name ours.
  static const _service = 'net.bcdcnt.auth';
  // iOS: readable from the first unlock after boot. The plugin default
  // ("unlocked") refuses reads while the phone is locked, and iOS starts the
  // app in the background for a push (UIBackgroundModes remote-notification)
  // or audio exactly then: the tokens read as missing and the whole session
  // ran logged out, so users found themselves signed out when they opened it.
  static const _secure = FlutterSecureStorage(
    iOptions: IOSOptions(accountName: _service, accessibility: KeychainAccessibility.first_unlock),
    mOptions: MacOsOptions(accountName: _service),
  );

  /// Items written by 1.6.0–1.11.x with the default iOS accessibility. The
  /// plugin puts the accessibility into its queries, so these are invisible
  /// to [_secure] and are moved over on first read.
  static const _secureOld = FlutterSecureStorage(
    iOptions: IOSOptions(accountName: _service),
    mOptions: MacOsOptions(accountName: _service),
  );

  static bool get _ios => !kIsWeb && Platform.isIOS;

  /// Linux keyrings (libsecret) can pop up an "unlock keyring" dialog.
  static bool get _plain => kIsWeb || Platform.isLinux;

  /// The stored tokens. [failed] is true when the secure store could not be
  /// read at all (e.g. a locked iPhone, a Keystore hiccup): the tokens may
  /// well exist, so the caller must not treat that as "logged out" for good.
  static Future<({String? access, String? refresh, bool failed})> read() async {
    final prefs = await SharedPreferences.getInstance();
    final legacyAccess = prefs.getString(_access);
    final legacyRefresh = prefs.getString(_refresh);
    if (_plain) return (access: legacyAccess, refresh: legacyRefresh, failed: false);
    Object? error;
    for (var attempt = 0; attempt < 3; attempt++) {
      if (attempt > 0) await Future<void>.delayed(Duration(milliseconds: 300 * attempt));
      try {
        final access = await _secure.read(key: _access);
        final refresh = await _secure.read(key: _refresh);
        if (access != null || refresh != null) return (access: access, refresh: refresh, failed: false);
        if (_ios) {
          final oldAccess = await _secureOld.read(key: _access);
          final oldRefresh = await _secureOld.read(key: _refresh);
          if (oldAccess != null || oldRefresh != null) {
            // Same service + account is the same keychain item whatever its
            // accessibility, so the old one has to go before the new is added.
            await _secureOld.delete(key: _access);
            await _secureOld.delete(key: _refresh);
            await write(oldAccess, oldRefresh);
            return (access: oldAccess, refresh: oldRefresh, failed: false);
          }
        }
        if (legacyAccess != null || legacyRefresh != null) {
          await write(legacyAccess, legacyRefresh);
        }
        return (access: legacyAccess, refresh: legacyRefresh, failed: false);
      } catch (e) {
        error = e;
      }
    }
    debugPrint('TokenStore.read failed: $error');
    // Tokens a failed write left in SharedPreferences are still good.
    return (access: legacyAccess, refresh: legacyRefresh, failed: legacyAccess == null && legacyRefresh == null);
  }

  /// Saves both tokens; a null [refresh] removes the stored one.
  static Future<void> write(String? access, String? refresh) async {
    final prefs = await SharedPreferences.getInstance();
    if (!_plain) {
      try {
        await _put(access, refresh);
        await prefs.remove(_access);
        await prefs.remove(_refresh);
        return;
      } catch (_) {
        // Fall through to SharedPreferences.
      }
    }
    access == null ? await prefs.remove(_access) : await prefs.setString(_access, access);
    refresh == null ? await prefs.remove(_refresh) : await prefs.setString(_refresh, refresh);
  }

  static Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_access);
    await prefs.remove(_refresh);
    if (_plain) return;
    try {
      await _secure.delete(key: _access);
      await _secure.delete(key: _refresh);
      if (_ios) {
        await _secureOld.delete(key: _access);
        await _secureOld.delete(key: _refresh);
      }
    } catch (_) {}
  }

  static Future<void> _put(String? access, String? refresh) async {
    if (_ios) {
      // An item left with the old accessibility blocks adding the new one.
      try {
        await _secureOld.delete(key: _access);
        await _secureOld.delete(key: _refresh);
      } catch (_) {}
    }
    access == null ? await _secure.delete(key: _access) : await _secure.write(key: _access, value: access);
    refresh == null ? await _secure.delete(key: _refresh) : await _secure.write(key: _refresh, value: refresh);
  }
}
