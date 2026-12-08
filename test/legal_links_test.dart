import 'package:driver_app/features/auth/presentation/screens/terms_conditions_screen.dart';
import 'package:driver_app/features/settings/presentation/screens/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  testWidgets('SettingsScreen exposes Terms & Conditions and Privacy Policy', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));

    final termsFinder = find.text('Terms & Conditions');
    final privacyFinder = find.text('Privacy Policy');

    await tester.drag(find.byType(ListView), const Offset(0, -400));
    await tester.pump(const Duration(milliseconds: 300));

    expect(termsFinder, findsOneWidget);
    expect(privacyFinder, findsOneWidget);

    await tester.ensureVisible(privacyFinder);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(privacyFinder);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byType(TermsConditionsScreen), findsOneWidget);
    expect(find.text('Driver Privacy & Data Policy'), findsOneWidget);
  });
}
