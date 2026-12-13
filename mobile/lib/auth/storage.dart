import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Where the session token is kept. Reading must never throw: an unreadable token is no token.
abstract class TokenStore {
  Future<String?> read();
  Future<void> write(String token);
  Future<void> delete();
}

/// Small device-local preferences: the chosen server URL and the theme override.
abstract class Prefs {
  Future<String?> read(String key);
  Future<void> write(String key, String value);

  static const serverUrl = 'server_url';
  static const themeMode = 'theme_mode';
}

/// The app's secure storage. On iOS, items are readable after the first unlock (so a request
/// right after the phone locks still finds the token) and never leave this device, in
/// backups or transfers: the same rule as the Android backup exclusions.
const secureStorage = FlutterSecureStorage(
  iOptions: IOSOptions(
    accessibility: KeychainAccessibility.first_unlock_this_device,
  ),
);

/// Keychain (iOS) or Keystore-backed preferences (Android), through flutter_secure_storage.
/// Both stores share one plugin so the app needs no second storage package.
class SecureTokenStore implements TokenStore {
  SecureTokenStore([FlutterSecureStorage? storage])
    : _storage = storage ?? secureStorage;

  static const _key = 'session_token';
  final FlutterSecureStorage _storage;

  @override
  Future<String?> read() async {
    try {
      final token = await _storage.read(key: _key);
      return (token == null || token.isEmpty) ? null : token;
    } on Exception {
      return null; // corrupt or unreadable: logged out
    }
  }

  @override
  Future<void> write(String token) => _storage.write(key: _key, value: token);

  @override
  Future<void> delete() async {
    try {
      await _storage.delete(key: _key);
    } on Exception {
      // Nothing more to do; the token is unreadable anyway.
    }
  }
}

class SecurePrefs implements Prefs {
  SecurePrefs([FlutterSecureStorage? storage])
    : _storage = storage ?? secureStorage;

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) async {
    try {
      return await _storage.read(key: 'pref_$key');
    } on Exception {
      return null;
    }
  }

  @override
  Future<void> write(String key, String value) async {
    try {
      await _storage.write(key: 'pref_$key', value: value);
    } on Exception {
      // A preference that fails to save falls back to its default next launch.
    }
  }
}
