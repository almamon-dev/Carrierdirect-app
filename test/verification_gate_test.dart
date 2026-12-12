import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:driver_app/core/constants/app_constants.dart';
import 'package:driver_app/core/routes/app_routes.dart';
import 'package:driver_app/core/routes/route_generator.dart';
import 'package:driver_app/core/storage/local_storage.dart';
import 'package:driver_app/core/storage/secure_storage.dart';
import 'package:driver_app/core/theme/app_theme.dart';
import 'package:driver_app/core/utils/driver_verification_guard.dart';
import 'package:driver_app/features/dashboard/presentation/screens/dashboard_screen.dart';
import 'package:driver_app/features/onboarding/data/models/driver_verification_info.dart';
import 'package:driver_app/features/onboarding/presentation/screens/admin_approval_screen.dart';
import 'package:driver_app/features/onboarding/presentation/widgets/document_verification_modal.dart';
import 'package:driver_app/features/profile/presentation/screens/edit_profile_screen.dart';
import 'package:driver_app/features/profile/presentation/screens/profile_screen.dart';
import 'package:driver_app/services/location_service.dart';
import 'package:driver_app/shared/utils/app_toast.dart';
import 'package:driver_app/shared/utils/file_upload_helper.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    await LocalStorage().clear();
    await SecureStorage().deleteAll();
  });

  group('DriverVerificationGuard', () {
    test('requires BOTH isVerified=true AND verified/approved status', () {
      expect(
        DriverVerificationGuard.isAdminVerified(
          isVerified: true,
          status: 'verified',
        ),
        isTrue,
      );
      expect(
        DriverVerificationGuard.isAdminVerified(
          isVerified: true,
          status: 'approved',
        ),
        isTrue,
      );

      // Email/phone verified but not approved by admin -> MUST block
      expect(
        DriverVerificationGuard.isAdminVerified(
          isVerified: true,
          status: 'pending_setup',
        ),
        isFalse,
      );
      expect(
        DriverVerificationGuard.isAdminVerified(
          isVerified: true,
          status: 'under_review',
        ),
        isFalse,
      );
      expect(
        DriverVerificationGuard.isAdminVerified(
          isVerified: true,
          status: 'rejected',
        ),
        isFalse,
      );

      // Status approved/verified without isVerified flag -> MUST block
      expect(
        DriverVerificationGuard.isAdminVerified(
          isVerified: false,
          status: 'verified',
        ),
        isFalse,
      );
    });

    test('isCachedUserVerified blocks unverified cached users', () async {
      expect(await DriverVerificationGuard.isCachedUserVerified(), isFalse);

      await LocalStorage().setString(
        AppConstants.keyUserData,
        jsonEncode({'is_verified': true, 'verification_status': 'under_review'}),
      );
      expect(await DriverVerificationGuard.isCachedUserVerified(), isFalse);

      await DriverVerificationGuard.syncCachedVerification(
        isVerified: true,
        status: 'verified',
      );
      expect(await DriverVerificationGuard.isCachedUserVerified(), isTrue);
    });
  });

  testWidgets('RouteGenerator routes profileSetup to AdminApprovalScreen, not Dashboard', (
    WidgetTester tester,
  ) async {
    final route = RouteGenerator.generateRoute(
      const RouteSettings(name: AppRoutes.profileSetup),
    ) as MaterialPageRoute<dynamic>;

    await tester.pumpWidget(MaterialApp(onGenerateRoute: (_) => route));
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.byType(AdminApprovalScreen), findsOneWidget);
    expect(find.byType(DashboardScreen), findsNothing);
  });

  testWidgets('DashboardScreen redirects unverified driver to AdminApprovalScreen', (
    WidgetTester tester,
  ) async {
    await SecureStorage().write(AppConstants.keyAuthToken, 'unverified-token');
    await LocalStorage().setString(
      AppConstants.keyUserData,
      jsonEncode({'is_verified': false, 'verification_status': 'under_review'}),
    );

    await tester.pumpWidget(
      const MaterialApp(
        onGenerateRoute: RouteGenerator.generateRoute,
        home: DashboardScreen(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(AdminApprovalScreen), findsOneWidget);
  });

  group('Dynamic DriverVerificationInfo & AdminApprovalScreen', () {
    test('parses pending_setup cleanly without hardcoded CDL or Received flags', () {
      final info = DriverVerificationInfo.fromPayloads(
        profilePayload: {
          'name': 'Rahim Uddin',
          'is_verified': false,
          'verification_status': 'pending_setup',
        },
      );

      expect(info.isVerified, isFalse);
      expect(info.isSetupRequired, isTrue);
      expect(info.driverName, 'Rahim Uddin');
      expect(info.subtitleSummary, isEmpty);
      expect(info.badgeLabel, 'SETUP PENDING');
      expect(info.miniStatusLabel, 'Setup Pending');
      expect(info.documents, isEmpty);
      expect(info.stepProgressLabel, 'Step 1 of 4');
    });

    testWidgets(
      'AdminApprovalScreen renders live /driver/verification-status and /driver/profile payloads',
      (WidgetTester tester) async {
        await SecureStorage().write(AppConstants.keyAuthToken, 'live-token');

        await tester.pumpWidget(
          MaterialApp(
            home: AdminApprovalScreen(
              httpGet: (uri, headers) async {
                if (uri.path.endsWith('/driver/verification-status')) {
                  return http.Response(
                    jsonEncode({
                      'success': true,
                      'data': {
                        'is_verified': false,
                        'status': 'rejected',
                        'badge_label': 'RESUBMISSION NEEDED',
                        'headline': 'Document Clarity Issue',
                        'message': 'Please re-upload a clear rear CDL photo.',
                        'rejection_reason': 'Back barcode was blurry',
                        'submitted_at': '2026-12-08 00:10 UTC',
                        'sla_title': 'Priority Re-Review',
                        'sla_message': 'Resubmissions are reviewed within 30 minutes.',
                        'steps': [
                          {
                            'step': 1,
                            'title': 'Profile Submitted',
                            'subtitle': 'Basic info verified',
                            'status': 'completed',
                          },
                          {
                            'step': 2,
                            'title': 'Compliance Re-check',
                            'subtitle': 'Awaiting updated CDL back image',
                            'status': 'rejected',
                            'badge': 'Action Needed',
                          },
                        ],
                        'documents': [
                          {
                            'title': 'Commercial License Back',
                            'subtitle': 'Barcode side',
                            'status': 'rejected',
                            'required': true,
                            'rejection_reason': 'Blurry photo',
                          },
                        ],
                      },
                    }),
                    200,
                  );
                }
                return http.Response(
                  jsonEncode({
                    'success': true,
                    'data': {
                      'name': 'Tariq Rahman',
                      'is_verified': false,
                      'verification_status': 'rejected',
                      'driver_details': {
                        'driver_mode': 'Owner Operator',
                        'license_class': 'Class A CDL',
                      },
                    },
                  }),
                  200,
                );
              },
            ),
          ),
        );

        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.text('RESUBMISSION NEEDED'), findsOneWidget);
        expect(find.text('Document Clarity Issue'), findsOneWidget);
        expect(find.text('Tariq Rahman'), findsOneWidget);
        expect(find.text('Class A CDL • Owner Operator'), findsOneWidget);
        expect(find.text('Back barcode was blurry'), findsOneWidget);
        expect(find.text('Step 2 of 2'), findsOneWidget);
        expect(find.text('Compliance Re-check'), findsOneWidget);
        expect(find.text('Commercial License Back'), findsOneWidget);
        expect(find.text('Blurry photo'), findsOneWidget);
        expect(find.text('Submitted: 2026-12-08 00:10 UTC'), findsOneWidget);
      },
    );

    testWidgets(
      'tapping Update Documents / Profile opens DocumentVerificationModal cleanly',
      (WidgetTester tester) async {
        await SecureStorage().write(AppConstants.keyAuthToken, 'live-token');

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme,
            home: AdminApprovalScreen(
              httpGet: (uri, headers) async {
                return http.Response(
                  jsonEncode({
                    'success': true,
                    'data': {
                      'name': 'Tariq Rahman',
                      'is_verified': false,
                      'verification_status': 'under_review',
                    },
                  }),
                  200,
                );
              },
            ),
          ),
        );

        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        final updateBtn = find.text('Update Documents / Profile');
        expect(updateBtn, findsOneWidget);
        await tester.ensureVisible(updateBtn);
        await tester.pump();
        await tester.tap(updateBtn);
        await tester.pumpAndSettle();

        expect(find.text('Personal Information'), findsOneWidget);
      },
    );

    testWidgets(
      'tapping Complete Verification Setup opens modal immediately even while status refresh is in progress',
      (WidgetTester tester) async {
        await SecureStorage().write(AppConstants.keyAuthToken, 'live-token');
        await LocalStorage().setString(
          AppConstants.keyUserData,
          jsonEncode({
            'name': 'Rahim Uddin',
            'is_verified': false,
            'verification_status': 'pending_setup',
          }),
        );

        final completer = Completer<http.Response>();
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme,
            home: AdminApprovalScreen(
              httpGet: (uri, headers) => completer.future,
            ),
          ),
        );

        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        final setupBtn = find.text('Complete Verification Setup');
        expect(setupBtn, findsOneWidget);
        await tester.ensureVisible(setupBtn);
        await tester.pump();
        await tester.tap(setupBtn);
        await tester.pumpAndSettle();

        expect(find.text('Personal Information'), findsOneWidget);

        // Complete pending HTTP call and dispose screen cleanly so no timers remain
        completer.complete(
          http.Response(
            jsonEncode({
              'success': true,
              'data': {
                'name': 'Rahim Uddin',
                'is_verified': false,
                'verification_status': 'pending_setup',
              },
            }),
            200,
          ),
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    test('DocumentVerificationModal.formatListOrText leaves [] empty for placeholders and formats lists cleanly', () {
      expect(DocumentVerificationModal.formatListOrText([]), '');
      expect(DocumentVerificationModal.formatListOrText('[]'), '');
      expect(DocumentVerificationModal.formatListOrText(null), '');
      expect(DocumentVerificationModal.formatListOrText('null'), '');
      expect(
        DocumentVerificationModal.formatListOrText(['Tanker (N)', 'HazMat (H)']),
        'Tanker (N), HazMat (H)',
      );
      expect(
        DocumentVerificationModal.formatListOrText('["Semi-trailer", "Flatbed"]'),
        'Semi-trailer, Flatbed',
      );
      expect(
        DocumentVerificationModal.formatListOrText('Box truck'),
        'Box truck',
      );
    });

    testWidgets('DocumentVerificationModal stepper renders full step labels responsively without ellipsis on 360px mobile width', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: DocumentVerificationModal(onVerificationComplete: () {}),
          ),
        ),
      );
      await tester.pumpAndSettle();

      for (final label in ['Personal Info', 'Driver Details', 'Documents']) {
        final textFinder = find.text(label);
        expect(textFinder, findsOneWidget);
        final textWidget = tester.widget<Text>(textFinder);
        expect(textWidget.maxLines, isNull);
        expect(textWidget.overflow, isNull);
      }
    });

    test('DocumentVerificationModal.extractCurrentLocation resolves flat and nested locations cleanly', () {
      expect(
        DocumentVerificationModal.extractCurrentLocation({
          'current_location': 'Houston, TX',
        }),
        'Houston, TX',
      );
      expect(
        DocumentVerificationModal.extractCurrentLocation({
          'current_location': null,
          'driver_details': {'current_location': 'Chicago, IL'},
        }),
        'Chicago, IL',
      );
      expect(
        DocumentVerificationModal.extractCurrentLocation({
          'personal': {'address': 'Miami, FL'},
        }),
        'Miami, FL',
      );
      expect(
        DocumentVerificationModal.extractCurrentLocation({
          'current_location': '[]',
        }),
        '',
      );
    });

    testWidgets('DocumentVerificationModal pre-fills Current Location from cached LocalStorage user data', (
      WidgetTester tester,
    ) async {
      await LocalStorage().setString(
        AppConstants.keyUserData,
        jsonEncode({
          'name': 'Karim Mia',
          'driver_details': {'current_location': 'Austin, TX'},
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: DocumentVerificationModal(onVerificationComplete: () {}),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Austin, TX'), findsOneWidget);
    });

    testWidgets('DocumentVerificationModal GPS button uses reverse-geocoded address or coordinates fallback instead of hardcoded Dallas text', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: DocumentVerificationModal(
              onVerificationComplete: () {},
              locationFetcher: () async => LocationData(
                latitude: 23.8103,
                longitude: 90.4125,
                timestamp: DateTime(2026),
              ),
              reverseGeocoder: (lat, lng) async => 'Dhaka, Bangladesh',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Google Map'));
      await tester.pumpAndSettle();

      expect(find.text('Dhaka, Bangladesh'), findsOneWidget);
      expect(
        find.text('Dallas, TX, United States (GPS Verified)'),
        findsNothing,
      );
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      // Verify coordinates fallback when reverse geocoding returns null.
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: DocumentVerificationModal(
              onVerificationComplete: () {},
              locationFetcher: () async => LocationData(
                latitude: 23.8103,
                longitude: 90.4125,
                timestamp: DateTime(2026),
              ),
              reverseGeocoder: (lat, lng) async => null,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Google Map'));
      await tester.pumpAndSettle();

      expect(find.text('23.81030, 90.41250'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });

    test('DocumentVerificationModal.parseSubmissionError prioritizes field validation errors and 413 payload errors', () {
      expect(
        DocumentVerificationModal.parseSubmissionError(
          422,
          jsonEncode({
            'message': 'Validation failed',
            'errors': {
              'medical_card_document': [
                'The medical card document must be a file of type: pdf, jpg, jpeg, png.',
              ],
            },
          }),
        ),
        'The medical card document must be a file of type: pdf, jpg, jpeg, png.',
      );

      expect(
        DocumentVerificationModal.parseSubmissionError(
          413,
          '<html>413 Request Entity Too Large</html>',
        ),
        'Uploaded file is too large for the server. Please select a smaller photo or PDF.',
      );

      expect(
        DocumentVerificationModal.parseSubmissionError(
          500,
          '<html>Internal Server Error</html>',
        ),
        'Failed to submit profile (HTTP 500)',
      );
    });

    test('FileUploadHelper.toMultipartFile infers MIME types and falls back to bytes for SAF/missing paths', () async {
      final pdfInfo = UploadedFileInfo(
        name: 'medical_card.pdf',
        path: null,
        bytes: Uint8List.fromList([0x25, 0x50, 0x44, 0x46]),
        sizeBytes: 4,
        isImage: false,
      );
      final pdfPart = await FileUploadHelper.toMultipartFile(
        'medical_card_document',
        pdfInfo,
      );
      expect(pdfPart, isNotNull);
      expect(pdfPart!.filename, 'medical_card.pdf');
      expect(pdfPart.contentType.mimeType, 'application/pdf');
      expect(pdfPart.length, 4);

      final imgInfo = UploadedFileInfo(
        name: 'dot_photo.JPG',
        path: '/nonexistent/content_uri_path/photo',
        bytes: Uint8List.fromList([0xFF, 0xD8, 0xFF]),
        sizeBytes: 3,
        isImage: true,
      );
      final imgPart = await FileUploadHelper.toMultipartFile(
        'medical_card_document',
        imgInfo,
      );
      expect(imgPart, isNotNull);
      expect(imgPart!.contentType.mimeType, 'image/jpeg');
    });

    testWidgets('DocumentVerificationModal detects pending camera recovery and restores saved step & draft fields', (
      WidgetTester tester,
    ) async {
      expect(
        await DocumentVerificationModal.hasPendingCameraRecovery(),
        isFalse,
      );

      await LocalStorage().setString(
        'verification_modal_draft',
        jsonEncode({
          'step': 3,
          'pending_slot': 'medical_card',
          'full_name': 'Karim Driver',
          'location': 'Dallas, TX',
          'license_class': 'Class A CDL',
          'experience_years': '3-5 years',
        }),
      );

      expect(
        await DocumentVerificationModal.hasPendingCameraRecovery(),
        isTrue,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: DocumentVerificationModal(onVerificationComplete: () {}),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Restored directly to Step 3 (Documents) and cleared pending_slot.
      expect(find.text('Medical Certificate'), findsOneWidget);
      expect(
        await DocumentVerificationModal.hasPendingCameraRecovery(),
        isFalse,
      );
    });

    testWidgets('EditProfileScreen strips international dial code and allows saving without re-entering optional compliance fields', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: const EditProfileScreen(
            initialName: 'Aidan Moroney',
            initialPhone: '+353868774433',
            initialEmail: 'aidan@example.com',
            initialAddress: 'Dublin, Ireland',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('+353'), findsOneWidget);
      expect(find.text('868774433'), findsOneWidget);
      expect(find.text('353868774433'), findsNothing);
      expect(
        find.text('CarrierDirect ID: #DRV-84920 • Level 1 Verified Driver'),
        findsNothing,
      );

      // Email field must be disabled / read-only.
      final emailField = tester.widget<TextFormField>(
        find.widgetWithText(TextFormField, 'aidan@example.com'),
      );
      expect(emailField.enabled, isFalse);

      // Step 2 & Step 3 aligned fields are present instead of old static inputs.
      expect(find.text('Driver Details & Qualifications'), findsOneWidget);
      expect(find.text('License Class'), findsOneWidget);
      expect(find.text('Years of Experience'), findsOneWidget);
      expect(find.text('Endorsements'), findsOneWidget);
      expect(find.text('Vehicle Types'), findsOneWidget);
      expect(find.text('Driving License (Front)'), findsOneWidget);
      expect(find.text('Driving License (Back)'), findsOneWidget);
      expect(find.text('Medical Certificate'), findsOneWidget);
      expect(find.text('Insurance Document'), findsOneWidget);

      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });

    test('DocumentVerificationModal.normalizeExperienceOption maps backend integers to dropdown labels', () {
      expect(
        DocumentVerificationModal.normalizeExperienceOption(3),
        '3-5 years',
      );
      expect(
        DocumentVerificationModal.normalizeExperienceOption('1'),
        '1-2 years',
      );
      expect(
        DocumentVerificationModal.normalizeExperienceOption(5),
        '5-10 years',
      );
      expect(
        DocumentVerificationModal.normalizeExperienceOption(10),
        '10+ years',
      );
      expect(
        DocumentVerificationModal.normalizeExperienceOption(0, allowZero: true),
        'Less than 1 year',
      );
      expect(
        DocumentVerificationModal.normalizeExperienceOption(0, allowZero: false),
        isNull,
      );
    });

    testWidgets(
      'ProfileScreen hides documents on Personal Info tab and shows all 4 documents with Pending badges on Documents tab',
      (tester) async {
        await SecureStorage().write(AppConstants.keyAuthToken, 'live-token');

        await tester.pumpWidget(
          MaterialApp(
            home: ProfileScreen(
              httpGet: (uri, {headers}) async {
                return http.Response(
                  jsonEncode({
                    'success': true,
                    'data': {
                      'id': 1,
                      'name': 'Aidan Moroney',
                      'email': 'aidan@example.com',
                      'phone': '+353868774433',
                      'verification': {'status': 'pending'},
                      'documents': [
                        {
                          'title': 'Driving License',
                          'url': 'https://example.com/license-front.jpg',
                          'status': 'Uploaded',
                        },
                      ],
                    },
                  }),
                  200,
                );
              },
            ),
          ),
        );
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump();

        // Personal Info tab must NOT render the old Documents & Verification card.
        expect(find.text('Documents & Verification'), findsNothing);
        expect(find.text('Personal Information'), findsOneWidget);

        // Switch to Documents tab.
        await tester.tap(find.text('Documents'));
        await tester.pump();
        for (int i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }

        expect(find.text('Driving License (Front)'), findsOneWidget);
        expect(find.text('Driving License (Back)'), findsOneWidget);
        expect(find.text('Medical Certificate'), findsOneWidget);
        expect(find.text('Insurance Document'), findsOneWidget);

        // Uploaded doc shows Under Review; 3 missing docs show Pending.
        expect(find.text('Under Review'), findsOneWidget);
        expect(find.text('Pending'), findsNWidgets(3));
      },
    );

    testWidgets(
      'AppToast.success handles Navigator context safely without throwing No Overlay widget found',
      (tester) async {
        late BuildContext navContext;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (ctx) {
                navContext = Navigator.of(ctx, rootNavigator: true).context;
                return const Scaffold(body: SizedBox.shrink());
              },
            ),
          ),
        );

        AppToast.success(navContext, 'Submitted successfully!');
        await tester.pump();
        expect(find.text('Submitted successfully!'), findsOneWidget);

        // Let the toast timer complete so no pending timers remain.
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
      },
    );
  });
}

