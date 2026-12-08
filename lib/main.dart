import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_maps_flutter_android/google_maps_flutter_android.dart';
import 'package:google_maps_flutter_platform_interface/google_maps_flutter_platform_interface.dart';
import 'package:http/http.dart' as http;

import 'app/app.dart';
import 'app/config/app_config.dart';
import 'core/network/auth_aware_http_client.dart';
import 'core/network/auth_session.dart';
import 'core/storage/local_storage.dart';
import 'services/app_config_service.dart';
import 'services/notification_service.dart';

void main() {
  runZonedGuarded<Future<void>>(
    () => http.runWithClient(
      _bootstrap,
      () => AuthAwareHttpClient(http.Client()),
    ),
    _reportError,
  );
}

Future<void> _bootstrap() async {
  WidgetsFlutterBinding.ensureInitialized();
  await _initCrashReporting();

  await LocalStorage().init();
  await AppConfig.loadAppVersion();
  await AuthSession.migrateLegacyToken();
  await AppConfigService().loadEnvAsset();

  // Initialize high-performance Google Maps Vector Renderer (60-120fps hardware accelerated)
  final GoogleMapsFlutterPlatform mapsImplementation =
      GoogleMapsFlutterPlatform.instance;
  if (mapsImplementation is GoogleMapsFlutterAndroid) {
    mapsImplementation.useAndroidViewSurface = true;
    try {
      await mapsImplementation.initializeWithRenderer(
        AndroidMapRenderer.latest,
      );
    } catch (_) {}
  }

  // Ensure status bar icons (time, battery, wifi, network) are dark on light backgrounds
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.dark,
      statusBarBrightness: Brightness.light,
      systemNavigationBarColor: Colors.white,
      systemNavigationBarIconBrightness: Brightness.dark,
    ),
  );

  // Initialize core background services
  await NotificationService().initialize();

  runApp(const App());
}

bool _crashlyticsReady = false;

/// Initializes Firebase Crashlytics (when Firebase native config exists) and
/// routes all uncaught Flutter / platform errors to it.
Future<void> _initCrashReporting() async {
  try {
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp();
    }
    await FirebaseCrashlytics.instance.setCrashlyticsCollectionEnabled(
      !kDebugMode,
    );
    _crashlyticsReady = true;
  } catch (e) {
    // Missing google-services.json / GoogleService-Info.plist: keep running.
    AppConfig.debugLog('Crash reporting unavailable: $e');
  }

  FlutterError.onError = (details) {
    if (_crashlyticsReady) {
      FirebaseCrashlytics.instance.recordFlutterFatalError(details);
    } else {
      FlutterError.presentError(details);
    }
  };

  PlatformDispatcher.instance.onError = (error, stack) {
    _reportError(error, stack, fatal: true);
    return true;
  };
}

void _reportError(Object error, StackTrace stack, {bool fatal = false}) {
  if (_crashlyticsReady) {
    FirebaseCrashlytics.instance.recordError(error, stack, fatal: fatal);
  } else {
    AppConfig.debugLog('Uncaught error: $error\n$stack');
  }
}
