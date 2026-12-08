import '../../app/app.dart';
import '../constants/app_constants.dart';
import '../routes/app_routes.dart';
import '../storage/local_storage.dart';
import '../storage/secure_storage.dart';
import '../../shared/utils/app_toast.dart';

/// Centralised auth token persistence & session-expiry handling.
///
/// - Tokens are stored in [SecureStorage] (Keychain / EncryptedSharedPreferences).
///   Plain SharedPreferences is used only as a fallback when secure storage
///   is unavailable on the device.
/// - [handleUnauthorized] clears the session and returns the user to Login
///   whenever any API responds with HTTP 401.
class AuthSession {
  AuthSession._();

  static bool _isHandlingExpiry = false;

  /// Persists [token] securely; falls back to local storage only on failure.
  static Future<void> saveToken(
    String token, {
    ISecureStorage? secureStorage,
    ILocalStorage? localStorage,
  }) async {
    final secure = secureStorage ?? SecureStorage();
    final local = localStorage ?? LocalStorage();
    try {
      await secure.write(AppConstants.keyAuthToken, token);
      final readBack = await secure.read(AppConstants.keyAuthToken);
      if (readBack == token) {
        await local.remove(AppConstants.keyAuthToken);
        return;
      }
    } catch (_) {}
    await local.setString(AppConstants.keyAuthToken, token);
  }

  /// Reads the auth token (secure storage first, legacy local fallback).
  static Future<String?> readToken() async {
    try {
      final token = await SecureStorage().read(AppConstants.keyAuthToken);
      if (token != null && token.isNotEmpty) return token;
    } catch (_) {}
    final local = await LocalStorage().getString(AppConstants.keyAuthToken);
    if (local != null && local.isNotEmpty) return local;
    return null;
  }

  /// Moves a legacy plaintext token from SharedPreferences into secure storage.
  static Future<void> migrateLegacyToken() async {
    try {
      final local = await LocalStorage().getString(AppConstants.keyAuthToken);
      if (local == null || local.isEmpty) return;
      final secure = await SecureStorage().read(AppConstants.keyAuthToken);
      if (secure == null || secure.isEmpty) {
        await saveToken(local);
      } else {
        await LocalStorage().remove(AppConstants.keyAuthToken);
      }
    } catch (_) {}
  }

  /// Clears all locally stored session data.
  static Future<void> clearSession() async {
    try {
      await SecureStorage().delete(AppConstants.keyAuthToken);
      await SecureStorage().delete(AppConstants.keyRefreshToken);
    } catch (_) {}
    await LocalStorage().remove(AppConstants.keyAuthToken);
    await LocalStorage().remove(AppConstants.keyUserData);
  }

  /// Call when any API returns HTTP 401: clears the session and routes to
  /// Login once (concurrent 401s are coalesced).
  static Future<void> handleUnauthorized() async {
    if (_isHandlingExpiry) return;
    _isHandlingExpiry = true;
    try {
      await clearSession();
      final nav = App.navigatorKey.currentState;
      if (nav != null) {
        final ctx = nav.context;
        if (ctx.mounted) {
          AppToast.error(ctx, 'Session expired. Please log in again.');
        }
        nav.pushNamedAndRemoveUntil(AppRoutes.login, (route) => false);
      }
    } finally {
      _isHandlingExpiry = false;
    }
  }

  /// Convenience: returns true (and triggers logout) when [statusCode] is 401.
  static bool checkUnauthorized(int statusCode) {
    if (statusCode == 401) {
      handleUnauthorized();
      return true;
    }
    return false;
  }
}
