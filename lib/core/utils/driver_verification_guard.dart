import 'dart:convert';

import '../constants/app_constants.dart';
import '../storage/local_storage.dart';

/// Central gatekeeper ensuring drivers cannot access operational screens
/// until an administrator verifies their account.
class DriverVerificationGuard {
  DriverVerificationGuard._();

  /// Returns `true` only when [isVerified] is `true` AND [status] is
  /// `'verified'` or `'approved'`.
  static bool isAdminVerified({
    required bool isVerified,
    required String? status,
  }) {
    final normalized = (status ?? '').trim().toLowerCase();
    return isVerified &&
        (normalized == 'verified' || normalized == 'approved');
  }

  /// Evaluates a `/driver/profile` `data` payload or user map for admin approval.
  static bool isProfileMapVerified(Map<String, dynamic> data) {
    final verificationMap = data['verification'] is Map
        ? Map<String, dynamic>.from(data['verification'] as Map)
        : const <String, dynamic>{};
    final isVerified =
        data['is_verified'] == true ||
        data['is_verified'] == 1 ||
        verificationMap['is_verified'] == true ||
        verificationMap['is_verified'] == 1;
    final status =
        (data['verification_status'] ?? verificationMap['status'] ?? '')
            .toString();
    return isAdminVerified(isVerified: isVerified, status: status);
  }

  /// Checks cached user JSON in [LocalStorage] for offline/fallback validation.
  static Future<bool> isCachedUserVerified() async {
    try {
      final raw = await LocalStorage().getString(AppConstants.keyUserData);
      if (raw == null || raw.isEmpty) return false;
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return isProfileMapVerified(decoded);
      }
      if (decoded is Map) {
        return isProfileMapVerified(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {}
    return false;
  }

  /// Persists the latest admin verification status in cached user JSON.
  static Future<void> syncCachedVerification({
    required bool isVerified,
    required String? status,
  }) async {
    try {
      final raw = await LocalStorage().getString(AppConstants.keyUserData);
      final map = (raw != null && raw.isNotEmpty)
          ? Map<String, dynamic>.from(jsonDecode(raw) as Map)
          : <String, dynamic>{};
      map['is_verified'] = isVerified;
      if (status != null) {
        map['verification_status'] = status;
      }
      await LocalStorage().setString(
        AppConstants.keyUserData,
        jsonEncode(map),
      );
    } catch (_) {}
  }
}

