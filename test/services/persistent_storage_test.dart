import 'dart:convert';

import 'package:driver_app/core/constants/app_constants.dart';
import 'package:driver_app/core/storage/local_storage.dart';
import 'package:driver_app/core/storage/secure_storage.dart';
import 'package:driver_app/features/auth/presentation/screens/login_screen.dart';
import 'package:driver_app/features/profile/presentation/screens/edit_profile_screen.dart';
import 'package:driver_app/features/trips/data/models/shipment_item_model.dart';
import 'package:driver_app/services/app_config_service.dart';
import 'package:driver_app/services/location_service.dart';
import 'package:driver_app/services/order_gps_tracker_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubLocationService extends LocationService {
  _StubLocationService() : super.testing();

  LocationData? nextLocation;

  @override
  Future<bool> isLocationServiceEnabled() async => true;

  @override
  Future<bool> checkPermission() async => true;

  @override
  Future<bool> requestPermission() async => true;

  @override
  Future<LocationData?> getCurrentLocation() async => nextLocation;

  @override
  Stream<LocationData> getLocationStream({int intervalSeconds = 10}) =>
      const Stream.empty();

  @override
  Stream<ServiceStatus> get serviceStatusStream => const Stream.empty();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    AppConfigService().resetToDefaults();
  });

  group('Persistent storage across re-instantiation', () {
    test(
      'SecureStorage persists auth token and refresh token across new instances',
      () async {
        final firstInstance = SecureStorage.testing();
        await firstInstance.write(
          AppConstants.keyAuthToken,
          'persisted_access_token_123',
        );
        await firstInstance.write(
          AppConstants.keyRefreshToken,
          'persisted_refresh_token_456',
        );

        // Simulate app restart with a brand-new SecureStorage instance
        final secondInstance = SecureStorage.testing();
        expect(
          await secondInstance.read(AppConstants.keyAuthToken),
          'persisted_access_token_123',
        );
        expect(
          await secondInstance.read(AppConstants.keyRefreshToken),
          'persisted_refresh_token_456',
        );

        await secondInstance.delete(AppConstants.keyAuthToken);
        final thirdInstance = SecureStorage.testing();
        expect(await thirdInstance.read(AppConstants.keyAuthToken), isNull);
        expect(
          await thirdInstance.read(AppConstants.keyRefreshToken),
          'persisted_refresh_token_456',
        );
      },
    );

    test(
      'LocalStorage persists onboarding status and strings across new instances',
      () async {
        final firstInstance = LocalStorage.testing();
        await firstInstance.setBool(AppConstants.keyOnboardingCompleted, true);
        await firstInstance.setString(
          AppConstants.keySavedEmail,
          'driver@carrierdirect.io',
        );

        // Simulate app restart with a fresh LocalStorage instance
        final secondInstance = LocalStorage.testing();
        expect(
          await secondInstance.getBool(AppConstants.keyOnboardingCompleted),
          isTrue,
        );
        expect(
          await secondInstance.getString(AppConstants.keySavedEmail),
          'driver@carrierdirect.io',
        );
      },
    );

    test(
      'AppConfigService restores cached runtime config from SharedPreferences when offline',
      () async {
        final onlineClient = MockClient((_) async {
          return http.Response(
            jsonEncode({
              'success': true,
              'data': {
                'google_maps_api_key': 'CACHED_MAPS_KEY',
                'driver_gps_interval_sec': 18,
                'maintenance_mode': false,
                'min_android_version': '1.0.0',
              },
            }),
            200,
          );
        });

        final loaded = await AppConfigService().loadRemoteConfig(
          client: onlineClient,
          syncGpsTracker: false,
        );
        expect(loaded, isTrue);

        // Simulate app restart by resetting in-memory fields
        AppConfigService().resetToDefaults();
        expect(AppConfigService().driverGpsIntervalSec, 30);

        // Next boot fails network fetch -> hydrates cached values from SharedPreferences
        final offlineClient = MockClient((_) async => http.Response('Err', 503));
        final remoteOk = await AppConfigService().loadRemoteConfig(
          client: offlineClient,
          syncGpsTracker: false,
        );
        expect(remoteOk, isFalse);
        expect(AppConfigService().googleMapsApiKey, 'CACHED_MAPS_KEY');
        expect(AppConfigService().driverGpsIntervalSec, 18);
      },
    );

    test(
      'OrderGpsTrackerService persists offline GPS queue in SharedPreferences across restart',
      () async {
        final secure = SecureStorage.testing();
        final local = LocalStorage.testing();
        await secure.write(AppConstants.keyAuthToken, 'driver_jwt_token');

        final stubLocation = _StubLocationService()
          ..nextLocation = LocationData(
            latitude: 32.7767,
            longitude: -96.7970,
            accuracy: 5.0,
            timestamp: DateTime.utc(2026, 12, 1, 10, 0, 0),
          );
        LocationService.instance = stubLocation;

        final firstTracker = OrderGpsTrackerService.testing(
          localStorage: local,
          secureStorage: secure,
        );
        firstTracker.httpClient = MockClient(
          (_) async => http.Response('Offline', 503),
        );

        const shipment = ShipmentItem(
          id: 'ORD-700',
          dbId: '700',
          originTitle: 'Origin',
          originAddress: 'Origin Addr',
          destTitle: 'Dest',
          destAddress: 'Dest Addr',
          distanceKm: 12.0,
          cargoType: 'Freight',
          status: ShipmentFilter.inProgress,
          statusLabel: 'In Transit',
          rawStatus: 'in_transit',
          time: '10:00 AM',
          date: 'Dec 1, 2026',
        );

        await firstTracker.startTracking(shipment);
        expect(firstTracker.offlineQueue.length, 1);
        firstTracker.stopTracking(clearQueue: false);

        // Simulate app restart with fresh LocalStorage & tracker instance
        final restartedTracker = OrderGpsTrackerService.testing(
          localStorage: LocalStorage.testing(),
          secureStorage: SecureStorage.testing(),
        );
        await restartedTracker.restoreOfflineQueueForTesting();
        expect(restartedTracker.offlineQueue.length, 1);
        expect(restartedTracker.offlineQueue.first['latitude'], 32.7767);
        expect(restartedTracker.offlineQueue.first['longitude'], -96.7970);
      },
    );
  });

  group('LoginScreen demo credential removal', () {
    testWidgets(
      'does not render Demo Fill button or hardcoded demo email',
      (WidgetTester tester) async {
        await tester.pumpWidget(const MaterialApp(home: LoginScreen()));
        await tester.pumpAndSettle();

        expect(find.text('Demo Fill'), findsNothing);
        expect(find.text('Quick Demo Fill'), findsNothing);
        expect(find.text('balbrigganconnected@gmail.com'), findsNothing);
        expect(find.text('you@example.com'), findsOneWidget);
      },
    );

    testWidgets(
      'OtpDigitInputRow renders taller Microsoft-style 64px boxes and distributes pasted 6-digit OTP',
      (WidgetTester tester) async {
        final controllers = List.generate(6, (_) => TextEditingController());
        final focusNodes = List.generate(6, (_) => FocusNode());
        addTearDown(() {
          for (final c in controllers) {
            c.dispose();
          }
          for (final f in focusNodes) {
            f.dispose();
          }
        });

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Padding(
                padding: const EdgeInsets.all(16),
                child: OtpDigitInputRow(
                  controllers: controllers,
                  focusNodes: focusNodes,
                ),
              ),
            ),
          ),
        );

        final firstFieldSize = tester.getSize(find.byType(TextFormField).first);
        expect(firstFieldSize.height, 64.0);

        await tester.enterText(find.byType(TextFormField).first, '482915');
        await tester.pump();
        expect(controllers.map((c) => c.text).join(), '482915');
      },
    );
  });

  group('EditProfileScreen dummy defaults removal', () {
    testWidgets(
      'leaves fields empty when no logged-in profile data exists',
      (WidgetTester tester) async {
        await tester.pumpWidget(const MaterialApp(home: EditProfileScreen()));
        await tester.pumpAndSettle();

        expect(find.text('Driver Captain'), findsNothing);
        expect(find.text('Sarah Jenkins • +1 555-019-3344'), findsNothing);
        expect(
          find.text('742 Evergreen Terrace, Dallas, TX 75201'),
          findsNothing,
        );
        expect(find.text('balbrigganconnected@gmail.com'), findsNothing);
      },
    );
  });
}
