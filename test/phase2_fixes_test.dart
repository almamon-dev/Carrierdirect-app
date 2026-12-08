import 'package:driver_app/core/routes/app_routes.dart';
import 'package:driver_app/features/notifications/data/datasources/notifications_mock_data_source.dart';
import 'package:driver_app/features/notifications/presentation/screens/notifications_screen.dart';
import 'package:driver_app/features/profile/presentation/widgets/dispatch_support_modal.dart';
import 'package:driver_app/features/trips/data/models/shipment_item_model.dart';
import 'package:driver_app/features/trips/presentation/screens/route_overview_screen.dart';
import 'package:driver_app/services/order_gps_tracker_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    OrderGpsTrackerService().stopTracking(clearQueue: true);
  });

  testWidgets('RouteOverviewScreen shows empty/error state when shipment ID is empty', (
    WidgetTester tester,
  ) async {
    const emptyShipment = ShipmentItem(
      id: '',
      originTitle: '',
      originAddress: '',
      destTitle: '',
      destAddress: '',
      distanceKm: 0,
      cargoType: '',
      status: ShipmentFilter.inProgress,
      statusLabel: '',
      time: '',
      date: '',
    );

    await tester.pumpWidget(
      const MaterialApp(home: RouteOverviewScreen(shipment: emptyShipment)),
    );
    await tester.pumpAndSettle();

    expect(find.text('Shipment Not Found'), findsOneWidget);
    expect(find.textContaining('ORD-2026-10001'), findsNothing);
  });

  testWidgets('DispatchSupportModal shows NO ACTIVE TRIP when driver has no active shipment', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: DispatchSupportModal())),
    );
    await tester.pumpAndSettle();

    expect(find.text('NO ACTIVE TRIP'), findsOneWidget);
    expect(
      find.text('No active shipment — start a trip to message dispatch'),
      findsOneWidget,
    );
  });

  testWidgets('NotificationsScreen redirects to login when auth token is absent', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        routes: {
          AppRoutes.login: (_) => const Scaffold(body: Text('LOGIN_ROUTE')),
        },
        home: const NotificationsScreen(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('LOGIN_ROUTE'), findsOneWidget);
    // Mock notifications must never be shown when unauthenticated
    expect(find.textContaining('Dock Door #4 Assigned'), findsNothing);
    expect(NotificationsMockDataSource.getNotifications(), isNotEmpty);
  });
}
