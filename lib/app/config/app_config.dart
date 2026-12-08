import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';

enum Environment { development, staging, production }

class AppConfig {
  AppConfig._();

  static const String appName = 'CarrierDirect Driver';
  static String _appVersion = '1.0.0';

  /// Runtime app version read from the platform (pubspec `version:`), so
  /// force-update checks never drift from the actual build.
  static String get appVersion => _appVersion;

  static Future<void> loadAppVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (info.version.trim().isNotEmpty) {
        _appVersion = info.version.trim();
      }
    } catch (_) {
      // Keep the fallback version if platform info is unavailable.
    }
  }

  static const String _envOverride = String.fromEnvironment('ENV');

  static Environment get environment {
    final normalized = _envOverride.trim().toLowerCase();
    switch (normalized) {
      case 'prod':
      case 'production':
        return Environment.production;
      case 'staging':
      case 'stage':
        return Environment.staging;
      case 'dev':
      case 'development':
        return Environment.development;
      default:
        return kReleaseMode ? Environment.production : Environment.development;
    }
  }

  static bool get isDev => environment == Environment.development;
  static bool get isStaging => environment == Environment.staging;
  static bool get isProd => environment == Environment.production;

  static String get environmentName {
    switch (environment) {
      case Environment.development:
        return 'development';
      case Environment.staging:
        return 'staging';
      case Environment.production:
        return 'production';
    }
  }

  static String get defaultApiBaseUrl {
    switch (environment) {
      case Environment.development:
      case Environment.staging:
      case Environment.production:
        return 'https://admin.carrierdirect.io/api/v1';
    }
  }

  /// Verbose logging is disabled in production and release builds.
  static bool get enableVerboseLogging => kDebugMode && !isProd;

  /// Logs diagnostic messages only in non-production debug builds.
  static void debugLog(String message) {
    if (enableVerboseLogging) {
      debugPrint(message);
    }
  }

  /// Dev-only HTTP headers (e.g. local ngrok tunneling); never sent in release/prod.
  static Map<String, String> get devHeaders {
    if (!kReleaseMode && isDev) {
      return const {'ngrok-skip-browser-warning': 'true'};
    }
    return const {};
  }

  /// Merges dev-only headers onto [headers] only in non-release development builds.
  static Map<String, String> withDevHeaders(Map<String, String> headers) {
    final merged = Map<String, String>.from(headers);
    if (!kReleaseMode && isDev) {
      merged.addAll(devHeaders);
    }
    return merged;
  }
}
