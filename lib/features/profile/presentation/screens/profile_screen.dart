import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';

import '../../../../app/config/app_config.dart';
import '../../../../core/constants/api_constants.dart';
import '../../../../core/constants/app_constants.dart';
import '../../../../core/storage/local_storage.dart';
import '../../../../core/storage/secure_storage.dart';
import '../../../../services/notification_service.dart';
import '../../../../shared/utils/app_toast.dart';
import '../../../../shared/utils/file_upload_helper.dart';
import '../../../../shared/utils/logout_helper.dart';
import '../../../auth/presentation/screens/terms_conditions_screen.dart';
import '../../../onboarding/presentation/widgets/document_verification_modal.dart';
import '../../../settings/presentation/screens/settings_screen.dart';
import '../widgets/dispatch_support_modal.dart';
import 'edit_profile_screen.dart';

class ProfileScreen extends StatefulWidget {
  final bool showBackButton;
  final Future<http.Response> Function(Uri, {Map<String, String>? headers})?
      httpGet;

  const ProfileScreen({
    super.key,
    this.showBackButton = false,
    this.httpGet,
  });

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen>
    with SingleTickerProviderStateMixin {
  int _selectedTabIndex = 0; // 0: Personal Info, 1: Documents

  // Loading state & Shimmer animation
  bool _isLoading = true;
  late final AnimationController _shimmerController;
  late final Animation<double> _shimmerAnimation;

  // Driver Status state
  bool _isOnline = true;
  String _driverStatus = 'Online';

  // Notification state
  bool _pushNotifications = true;
  bool _isUpdatingPush = false;

  // Driver info
  String _driverName = 'Driver';
  String _driverRole = 'Commercial Driver';
  String _phoneNumber = '';
  String _emailAddress = '';
  String _physicalAddress = '';
  String? _profilePictureUrl;
  String? _cdlNumber;
  String? _dotMedNumber;
  String? _insuranceNumber;
  String? _emergencyContact;

  // Backend-fetched documents state
  bool _isLoadingDocuments = true;
  String? _documentsError;
  List<Map<String, dynamic>> _documentsList = [];

  @override
  void initState() {
    super.initState();
    _shimmerController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..repeat();
    _shimmerAnimation = Tween<double>(begin: -1.0, end: 2.0).animate(
      CurvedAnimation(parent: _shimmerController, curve: Curves.easeInOutSine),
    );
    _loadProfileData();
  }

  @override
  void dispose() {
    _shimmerController.dispose();
    super.dispose();
  }

  Future<String?> _getAuthToken() async {
    final token = await SecureStorage().read(AppConstants.keyAuthToken);
    if (token != null && token.isNotEmpty) return token;
    final localToken = await LocalStorage().getString(
      AppConstants.keyAuthToken,
    );
    if (localToken != null && localToken.isNotEmpty) return localToken;
    return null;
  }

  Future<void> _loadProfileData() async {
    if (mounted) {
      setState(() {
        _isLoadingDocuments = true;
        _documentsError = null;
      });
    }
    try {
      final token = await _getAuthToken();
      if (token == null) {
        if (mounted) {
          setState(() {
            _isLoading = false;
            _isLoadingDocuments = false;
            _documentsList = [];
            _documentsError = 'Please sign in to load your documents.';
          });
        }
        return;
      }

      final uri = Uri.parse(
        '${ApiConstants.baseUrl}${ApiConstants.driverProfile}',
      );
      final res = await (widget.httpGet ?? http.get)(
        uri,
        headers: {
          'Accept': 'application/json',
          'Authorization': 'Bearer $token',
        },
      ).timeout(const Duration(seconds: 8));

      if (res.statusCode == 200) {
        final body = jsonDecode(res.body);
        Map<String, dynamic> asMap(dynamic v) =>
            v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
        final data = asMap(body is Map ? body['data'] : null);
        final userMap = asMap(data['user']);

        final name =
            data['name']?.toString() ?? data['full_name']?.toString() ?? '';
        final email = data['email']?.toString() ?? '';
        final details = asMap(data['driver_details']);
        final creds = asMap(data['credentials']);
        final personal = asMap(data['personal']);
        final verification = asMap(data['verification']);
        final phone =
            (data['phone'] ??
                    data['phone_number'] ??
                    data['mobile'] ??
                    userMap['phone'] ??
                    userMap['phone_number'] ??
                    personal['phone'] ??
                    personal['phone_number'] ??
                    details['phone'] ??
                    details['phone_number'])
                ?.toString() ??
            '';
        final profilePic = data['profile_picture']?.toString();
        final role = data['role_name']?.toString() ?? 'Commercial Driver';
        final ratingRaw =
            data['rating'] ??
            data['average_rating'] ??
            details['rating'] ??
            details['average_rating'] ??
            userMap['rating'];
        final ratingValue = double.tryParse(ratingRaw?.toString() ?? '');

        final stats = asMap(data['stats']);
        final totalTripsRaw =
            data['total_trips'] ??
            data['trips_count'] ??
            data['completed_trips'] ??
            details['total_trips'] ??
            details['trips_count'] ??
            details['completed_trips'] ??
            stats['total_trips'] ??
            stats['completed_trips'];
        final totalTripsValue = int.tryParse(totalTripsRaw?.toString() ?? '');
        final yearsRaw =
            details['years_of_experience'] ??
            details['experience_years'] ??
            data['years_of_experience'] ??
            stats['years'];
        final yearsValue = num.tryParse(yearsRaw?.toString() ?? '');
        final completionRaw =
            data['completion_rate'] ??
            details['completion_rate'] ??
            stats['completion_rate'];
        final completionValue = num.tryParse(
          completionRaw?.toString().replaceAll('%', '').trim() ?? '',
        );

        final loc =
            details['current_location']?.toString() ??
            personal['current_location']?.toString() ??
            personal['address']?.toString() ??
            '';

        final status =
            (verification['status'] ?? data['verification_status'] ?? '')
                .toString();
        final osPushGranted = await NotificationService().checkPermission();
        final serverPush = data['push_notifications_enabled'] != false;

        final fetchedDocs = _parseDocumentsFromProfile(
          data: data,
          details: details,
          creds: creds,
          verificationStatus: status,
        );

        if (mounted) {
          setState(() {
            if (name.isNotEmpty) _driverName = name;
            if (email.isNotEmpty) _emailAddress = email;
            if (phone.isNotEmpty) _phoneNumber = _cleanPhoneNumber(phone);
            if (loc.isNotEmpty) _physicalAddress = loc;
            if (role.isNotEmpty) _driverRole = role;
            _totalTrips = (totalTripsValue != null && totalTripsValue >= 0)
                ? '$totalTripsValue'
                : '0';
            _rating = (ratingValue != null && ratingValue > 0)
                ? ratingValue.toStringAsFixed(ratingValue % 1 == 0 ? 1 : 2)
                : '0';
            _yearsExp = (yearsValue != null && yearsValue > 0)
                ? '$yearsValue'
                : '0';
            _completionRate =
                (completionValue != null && completionValue >= 0)
                ? '${completionValue % 1 == 0 ? completionValue.toInt() : completionValue}%'
                : '0%';
            _cdlNumber =
                (creds['license_number'] ?? details['license_number'])
                    ?.toString();
            _dotMedNumber =
                (creds['medical_card_number'] ??
                        details['medical_card_number'])
                    ?.toString();
            _insuranceNumber =
                (creds['insurance_number'] ?? details['insurance_number'])
                    ?.toString();
            _emergencyContact =
                (details['emergency_contact'] ??
                        personal['emergency_contact'] ??
                        data['emergency_contact'])
                    ?.toString();
            _pushNotifications = serverPush && osPushGranted;
            if (profilePic != null && profilePic.isNotEmpty) {
              _profilePictureUrl = profilePic;
            }
            _documentsList = fetchedDocs;
            _isLoadingDocuments = false;
            _documentsError = null;
            _isLoading = false;
          });
        }
      } else {
        if (mounted) {
          setState(() {
            _isLoading = false;
            _isLoadingDocuments = false;
            _documentsList = [];
            _documentsError =
                'Failed to load documents (HTTP ${res.statusCode}).';
          });
        }
      }
    } on TimeoutException {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _isLoadingDocuments = false;
          _documentsList = [];
          _documentsError = 'Request timed out while loading documents.';
        });
      }
    } on SocketException {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _isLoadingDocuments = false;
          _documentsList = [];
          _documentsError = 'No internet connection. Please check your network.';
        });
      }
    } catch (e) {
      AppConfig.debugLog('Error loading profile in ProfileScreen: $e');
      if (mounted) {
        setState(() {
          _isLoading = false;
          _isLoadingDocuments = false;
          _documentsList = [];
          _documentsError = 'Unable to load documents. Please try again.';
        });
      }
    }
  }

  List<Map<String, dynamic>> _parseDocumentsFromProfile({
    required Map<String, dynamic> data,
    required Map<String, dynamic> details,
    required Map<String, dynamic> creds,
    required String verificationStatus,
  }) {
    final bool isAccountVerified = verificationStatus == 'verified';

    String licenseUrl =
        (creds['license_front'] ??
                creds['license_document'] ??
                details['license_document'] ??
                '')
            .toString()
            .trim();
    String licenseBackUrl =
        (creds['license_back'] ??
                creds['license_back_document'] ??
                details['license_back_document'] ??
                '')
            .toString()
            .trim();
    String medUrl =
        (creds['medical_card'] ??
                creds['medical_card_document'] ??
                details['medical_card_document'] ??
                '')
            .toString()
            .trim();
    String insUrl =
        (creds['insurance'] ??
                creds['insurance_document'] ??
                details['insurance_document'] ??
                '')
            .toString()
            .trim();

    String licenseNumber =
        (creds['license_number'] ?? details['license_number'] ?? '').toString();
    String licenseExpiry =
        (creds['license_expiry'] ?? details['license_expiry'] ?? 'On file')
            .toString();
    String medNumber =
        (creds['medical_card_number'] ??
                details['medical_card_number'] ??
                '')
            .toString();
    String medExpiry =
        (creds['medical_card_expiry'] ??
                details['medical_card_expiry'] ??
                'On file')
            .toString();
    String insNumber =
        (creds['insurance_number'] ?? details['insurance_number'] ?? '')
            .toString();
    String insExpiry =
        (creds['insurance_expiry'] ?? details['insurance_expiry'] ?? 'On file')
            .toString();

    if (data['documents'] is List) {
      for (final item in data['documents'] as List<dynamic>) {
        if (item is! Map) continue;
        final docMap = Map<String, dynamic>.from(item);
        final keyText =
            '${docMap['type'] ?? ''} ${docMap['key'] ?? ''} ${docMap['title'] ?? ''} ${docMap['name'] ?? ''}'
                .toLowerCase();
        final url =
            (docMap['url'] ?? docMap['file_url'] ?? docMap['path'] ?? '')
                .toString()
                .trim();
        final backUrl =
            (docMap['back_url'] ?? docMap['back_file_url'] ?? '')
                .toString()
                .trim();
        final numVal =
            (docMap['number'] ?? docMap['document_number'] ?? '').toString();
        final expVal =
            (docMap['expiry'] ?? docMap['expires_at'] ?? '').toString();

        if (keyText.contains('back') &&
            (keyText.contains('license') || keyText.contains('cdl'))) {
          if (licenseBackUrl.isEmpty && url.isNotEmpty) licenseBackUrl = url;
        } else if (keyText.contains('license') || keyText.contains('cdl')) {
          if (licenseUrl.isEmpty && url.isNotEmpty) licenseUrl = url;
          if (licenseBackUrl.isEmpty && backUrl.isNotEmpty) {
            licenseBackUrl = backUrl;
          }
          if (licenseNumber.isEmpty && numVal.isNotEmpty) licenseNumber = numVal;
          if ((licenseExpiry == 'On file' || licenseExpiry.isEmpty) &&
              expVal.isNotEmpty) {
            licenseExpiry = expVal;
          }
        } else if (keyText.contains('medical')) {
          if (medUrl.isEmpty && url.isNotEmpty) medUrl = url;
          if (medNumber.isEmpty && numVal.isNotEmpty) medNumber = numVal;
          if ((medExpiry == 'On file' || medExpiry.isEmpty) &&
              expVal.isNotEmpty) {
            medExpiry = expVal;
          }
        } else if (keyText.contains('insurance')) {
          if (insUrl.isEmpty && url.isNotEmpty) insUrl = url;
          if (insNumber.isEmpty && numVal.isNotEmpty) insNumber = numVal;
          if ((insExpiry == 'On file' || insExpiry.isEmpty) &&
              expVal.isNotEmpty) {
            insExpiry = expVal;
          }
        }
      }
    }

    final List<Map<String, dynamic>> docs = [];

    Map<String, dynamic> buildDocEntry({
      required String title,
      required String fullTitle,
      required String subtitleWhenMissing,
      required bool isRequired,
      required IconData icon,
      required Color iconBg,
      required Color iconBorder,
      required Color iconColor,
      required String url,
      String backUrl = '',
      String number = '',
      String expiry = 'On file',
    }) {
      final hasFile = url.isNotEmpty;
      final isDocVerified = hasFile && isAccountVerified;
    final String status = !hasFile
        ? 'Pending'
        : (isDocVerified ? 'Verified' : 'Under Review');
      return {
        'title': title,
        'fullTitle': fullTitle,
        'subtitle': hasFile
            ? (isDocVerified ? 'Verified on file' : 'Uploaded • Under review')
            : subtitleWhenMissing,
        'icon': icon,
        'iconBg': iconBg,
        'iconBorder': iconBorder,
        'iconColor': iconColor,
        'isUploaded': hasFile,
        'isVerified': isDocVerified,
        'isRequired': isRequired,
        'status': status,
        'number': number,
        'expiry': expiry,
        'hasFrontBack': backUrl.isNotEmpty,
        'url': url,
        'backUrl': backUrl,
      };
    }

    docs.add(
      buildDocEntry(
        title: 'Driving License (Front)',
        fullTitle: 'Commercial Driver License (Front)',
        subtitleWhenMissing: 'Pending upload • Front side required',
        isRequired: true,
        icon: Icons.badge_outlined,
        iconBg: const Color(0xFFEFF6FF),
        iconBorder: const Color(0xFFBFDBFE),
        iconColor: const Color(0xFF2563EB),
        url: licenseUrl,
        backUrl: licenseBackUrl,
        number: licenseNumber,
        expiry: licenseExpiry,
      ),
    );
    docs.add(
      buildDocEntry(
        title: 'Driving License (Back)',
        fullTitle: 'Commercial Driver License (Back)',
        subtitleWhenMissing: 'Pending upload • Back side required',
        isRequired: true,
        icon: Icons.credit_card_outlined,
        iconBg: const Color(0xFFFFF7ED),
        iconBorder: const Color(0xFFFED7AA),
        iconColor: const Color(0xFFEA580C),
        url: licenseBackUrl,
        number: licenseNumber,
        expiry: licenseExpiry,
      ),
    );
    docs.add(
      buildDocEntry(
        title: 'Medical Certificate',
        fullTitle: 'DOT Medical Examiner Certificate',
        subtitleWhenMissing: 'Pending upload • Optional',
        isRequired: false,
        icon: Icons.medical_services_outlined,
        iconBg: const Color(0xFFECFDF5),
        iconBorder: const Color(0xFFA7F3D0),
        iconColor: const Color(0xFF059669),
        url: medUrl,
        number: medNumber,
        expiry: medExpiry,
      ),
    );
    docs.add(
      buildDocEntry(
        title: 'Insurance Document',
        fullTitle: 'Commercial Carrier Insurance',
        subtitleWhenMissing: 'Pending upload • Optional',
        isRequired: false,
        icon: Icons.shield_outlined,
        iconBg: const Color(0xFFF5F3FF),
        iconBorder: const Color(0xFFDDD6FE),
        iconColor: const Color(0xFF7C3AED),
        url: insUrl,
        number: insNumber,
        expiry: insExpiry,
      ),
    );

    return docs;
  }

  // Clean country code from phone number so it displays purely as a local phone number (e.g. 017xxxxxxxx or 555xxxxxxx)
  String _cleanPhoneNumber(String rawPhone) {
    if (rawPhone.isEmpty) return '';

    // Remove spaces, hyphens, parentheses, dots
    String digits = rawPhone.replaceAll(RegExp(r'[\s\-\(\)\.]'), '');

    // Clean multiple leading '+' if any
    while (digits.startsWith('+')) {
      digits = digits.substring(1);
    }

    // Handle repeated country codes (e.g. 880880... or 880+880...)
    while (digits.startsWith('880880')) {
      digits = digits.substring(3);
    }
    while (digits.startsWith('11') && digits.length > 11) {
      digits = digits.substring(1);
    }

    // 1. Bangladesh: starts with 880
    if (digits.startsWith('880')) {
      digits = digits.substring(3);
      // In BD, local number starts with 0 (e.g. 017xxxxxxxx)
      if (!digits.startsWith('0')) {
        digits = '0$digits';
      }
      return digits;
    }

    // 2. US/Canada: 11 digits starting with 1 (e.g. +1 555 234 8901 -> 5552348901)
    if (digits.length == 11 && digits.startsWith('1')) {
      return digits.substring(1);
    }

    // 3. India: starts with 91 and length == 12
    if (digits.startsWith('91') && digits.length == 12) {
      return digits.substring(2);
    }

    // 4. UK: starts with 44 and length >= 12
    if (digits.startsWith('44') && digits.length >= 12) {
      digits = digits.substring(2);
      if (!digits.startsWith('0')) digits = '0$digits';
      return digits;
    }

    // 5. UAE: starts with 971
    if (digits.startsWith('971')) {
      digits = digits.substring(3);
      if (!digits.startsWith('0')) digits = '0$digits';
      return digits;
    }

    // 6. Saudi: starts with 966
    if (digits.startsWith('966')) {
      digits = digits.substring(3);
      if (!digits.startsWith('0')) digits = '0$digits';
      return digits;
    }

    // If local BD number missing leading 0 (10 digits starting with 1):
    if (digits.length == 10 &&
        digits.startsWith('1') &&
        !digits.startsWith('10')) {
      if (rawPhone.contains('880') || rawPhone.startsWith('+88')) {
        return '0$digits';
      }
      return digits;
    }

    return digits;
  }

  // Stats
  String _totalTrips = '0';
  // Driver rating from backend profile (`rating` / `average_rating`).
  // Shows '0' until the backend returns a real rating.
  String _rating = '0';
  String _yearsExp = '0';
  String _completionRate = '0%';

  // Design Tokens (exact match to user mockup)
  static const Color primaryOrange = Color(0xFFFF5722);
  static const Color orangeLightBg = Color(0xFFFFF7ED);
  static const Color orangeLightBorder = Color(0xFFFFEDD5);

  static const Color slate900 = Color(0xFF0F172A);
  static const Color slate800 = Color(0xFF1E293B);
  static const Color slate700 = Color(0xFF334155);
  static const Color slate600 = Color(0xFF475569);
  static const Color slate500 = Color(0xFF64748B);
  static const Color slate400 = Color(0xFF94A3B8);
  static const Color slate200 = Color(0xFFE2E8F0);
  static const Color slate100 = Color(0xFFF1F5F9);
  static const Color slate50 = Color(0xFFF8FAFC);

  static const Color successGreen = Color(0xFF059669);
  static const Color successGreenLight = Color(0xFFECFDF5);
  static const Color successGreenBorder = Color(0xFFA7F3D0);

  // Backend-fetched documents list is populated in _loadProfileData().

  void _openDocumentSidePreview({required String title, required String side}) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        return Container(
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
          child: SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: slate200,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: const Color(0xFFEFF6FF),
                        borderRadius: BorderRadius.circular(6.0),
                        border: Border.all(color: const Color(0xFFBFDBFE)),
                      ),
                      child: const Icon(
                        Icons.credit_card_outlined,
                        color: Color(0xFF2563EB),
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '$title ($side Side)',
                            style: const TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                              color: slate900,
                            ),
                          ),
                          const SizedBox(height: 2),
                          const Text(
                            'Verified & active on record',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: successGreen,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: const Icon(
                        Icons.close_rounded,
                        size: 20,
                        color: slate500,
                      ),
                      onPressed: () => Navigator.pop(ctx),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Container(
                  height: 180,
                  width: double.infinity,
                  decoration: BoxDecoration(
                    color: slate50,
                    borderRadius: BorderRadius.circular(6.0),
                    border: Border.all(color: slate200),
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(
                        Icons.badge_outlined,
                        size: 52,
                        color: Color(0xFF2563EB),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        'CDL Document ($side Side Preview)',
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: slate700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      const Text(
                        'Resolution: High Definition • Verified Clear',
                        style: TextStyle(fontSize: 11, color: slate500),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: () => Navigator.pop(ctx),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: primaryOrange,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(6.0),
                      ),
                    ),
                    child: const Text('Close'),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _openDocumentPreview(Map<String, dynamic> doc) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        return Container(
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
          child: SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: slate200,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: orangeLightBg,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(
                        doc['icon'] as IconData,
                        color: primaryOrange,
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            (doc['fullTitle'] ?? doc['title']) as String,
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: slate900,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            doc['isVerified'] == true
                                ? 'Document Verified'
                                : (doc['status']?.toString() ?? 'Pending'),
                            style: TextStyle(
                              fontSize: 12,
                              color: doc['isVerified'] == true
                                  ? successGreen
                                  : slate500,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: doc['isVerified'] == true
                            ? successGreenLight
                            : const Color(0xFFFFFBEB),
                        borderRadius: BorderRadius.circular(4.0),
                        border: Border.all(
                          color: doc['isVerified'] == true
                              ? successGreenBorder
                              : const Color(0xFFFDE68A),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            doc['isVerified'] == true
                                ? Icons.check
                                : Icons.access_time_rounded,
                            size: 12,
                            color: doc['isVerified'] == true
                                ? successGreen
                                : const Color(0xFFD97706),
                          ),
                          const SizedBox(width: 4),
                          Text(
                            (doc['status'] ?? 'Pending').toString(),
                            style: TextStyle(
                              color: doc['isVerified'] == true
                                  ? successGreen
                                  : const Color(0xFFD97706),
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: slate50,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: slate200),
                  ),
                  child: Column(
                    children: [
                      _buildModalInfoRow(
                        'Document Status',
                        (doc['status'] ?? 'Pending').toString(),
                      ),
                      const Divider(height: 16, color: slate200),
                      _buildModalInfoRow(
                        'Expiration / Validity',
                        (doc['expiry'] ?? 'N/A').toString(),
                      ),
                      const Divider(height: 16, color: slate200),
                      _buildModalInfoRow(
                        'Verification Authority',
                        'CarrierDirect Fleet Compliance',
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                Row(
                  children: [
                    if ((doc['url'] ?? '').toString().trim().isNotEmpty) ...[
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () {
                            Navigator.pop(ctx);
                            _downloadAndOpenDocument(doc);
                          },
                          icon: const Icon(Icons.download_rounded, size: 16),
                          label: const Text('Download'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: successGreen,
                            side: const BorderSide(color: successGreen),
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                    ],
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () {
                          Navigator.pop(ctx);
                          DocumentVerificationModal.show(
                            context,
                            onVerificationComplete: () {
                              AppToast.success(context, 'Compliance updated!');
                              _loadProfileData();
                            },
                          );
                        },
                        icon: const Icon(Icons.file_upload_outlined, size: 16),
                        label: const Text('Update'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: primaryOrange,
                          side: const BorderSide(color: primaryOrange),
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: ElevatedButton(
                        onPressed: () => Navigator.pop(ctx),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: primaryOrange,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                        child: const Text('Close'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildModalInfoRow(String label, String value) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(label, style: const TextStyle(fontSize: 12.5, color: slate500)),
        Text(
          value,
          style: const TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: slate900,
          ),
        ),
      ],
    );
  }

  void _showStatusBottomSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(
              vertical: 16.0,
              horizontal: 20.0,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: slate200,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                const Text(
                  'Change Driver Status',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: slate900,
                  ),
                ),
                const SizedBox(height: 14),
                _buildStatusOption(
                  title: 'Online',
                  subtitle:
                      'Available to receive new dispatch loads and orders',
                  color: const Color(0xFF10B981),
                  isSelected: _isOnline && _driverStatus == 'Online',
                  onTap: () {
                    setState(() {
                      _isOnline = true;
                      _driverStatus = 'Online';
                    });
                    Navigator.pop(ctx);
                  },
                ),
                const SizedBox(height: 8),
                _buildStatusOption(
                  title: 'Busy / On Trip',
                  subtitle: 'Currently delivering an active shipment',
                  color: const Color(0xFFF59E0B),
                  isSelected: _isOnline && _driverStatus == 'Busy / On Trip',
                  onTap: () {
                    setState(() {
                      _isOnline = true;
                      _driverStatus = 'Busy / On Trip';
                    });
                    Navigator.pop(ctx);
                  },
                ),
                const SizedBox(height: 8),
                _buildStatusOption(
                  title: 'Offline',
                  subtitle: 'Unavailable for new trips or notifications',
                  color: slate400,
                  isSelected: !_isOnline,
                  onTap: () {
                    setState(() {
                      _isOnline = false;
                      _driverStatus = 'Offline';
                    });
                    Navigator.pop(ctx);
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildStatusOption({
    required String title,
    required String subtitle,
    required Color color,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: isSelected
              ? color.withValues(alpha: 0.08)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: isSelected ? color.withValues(alpha: 0.4) : slate200,
            width: isSelected ? 1.5 : 1,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: isSelected ? slate900 : slate700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: const TextStyle(fontSize: 11.5, color: slate500),
                  ),
                ],
              ),
            ),
            if (isSelected)
              Icon(Icons.check_circle_rounded, color: color, size: 20),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      body: SafeArea(
        child: Column(
          children: [
            // 1. Top App Bar
            _buildTopAppBar(),

            // 2. Scrollable Body (Skeleton Loader while fetching API)
            Expanded(
              child: _isLoading
                  ? _buildSkeletonBody()
                  : RefreshIndicator(
                      color: primaryOrange,
                      onRefresh: _loadProfileData,
                      child: SingleChildScrollView(
                        physics: const AlwaysScrollableScrollPhysics(
                          parent: BouncingScrollPhysics(),
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14.0,
                          vertical: 6.0,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // Driver Profile Header Card
                            _buildProfileHeaderCard(),
                            const SizedBox(height: 8),

                            // 4-Column Stat Bar
                            _buildStatBar(),
                            const SizedBox(height: 10),

                            // Tab Segmented Selector (Personal Info & Documents)
                            _buildSegmentedTabBar(),
                            const SizedBox(height: 10),

                            // Content View based on Tab
                            if (_selectedTabIndex == 0) ...[
                              // Card 1: Personal Information
                              _buildPersonalInfoCard(),
                              const SizedBox(height: 10),

                              // Card 2: Driver Status
                              _buildDriverStatusCard(),
                              const SizedBox(height: 10),

                              // Card 3: Account & Preferences
                              _buildAccountPreferencesCard(),
                              const SizedBox(height: 10),

                              // Card 4: Support Section
                              _buildSupportCard(),
                              const SizedBox(height: 12),
                            ] else ...[
                              // Dedicated Documents Tab View
                              _buildFullDocumentsView(),
                              const SizedBox(height: 12),
                            ],

                            // Log Out Action Button
                            _buildLogoutButton(),
                            const SizedBox(height: 18),
                          ],
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  // =========================================================================
  // SKELETON SHIMMER LOADER HELPERS
  // =========================================================================
  Widget _buildShimmerBox({
    required double width,
    required double height,
    BorderRadius? borderRadius,
  }) {
    return AnimatedBuilder(
      animation: _shimmerAnimation,
      builder: (context, child) {
        final val = _shimmerAnimation.value;
        return Container(
          width: width,
          height: height,
          decoration: BoxDecoration(
            color: const Color(0xFFE2E8F0),
            borderRadius: borderRadius ?? BorderRadius.circular(5.0),
            gradient: LinearGradient(
              begin: Alignment(val - 1.0, 0),
              end: Alignment(val + 1.0, 0),
              colors: const [
                Color(0xFFE2E8F0),
                Color(0xFFF8FAFC),
                Color(0xFFE2E8F0),
              ],
              stops: const [0.1, 0.5, 0.9],
            ),
          ),
        );
      },
    );
  }

  Widget _buildSkeletonBody() {
    return SingleChildScrollView(
      physics: const NeverScrollableScrollPhysics(),
      padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 1. Driver Profile Header Card Skeleton (1:1 with _buildProfileHeaderCard)
          Container(
            padding: const EdgeInsets.all(14.0),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(5.0),
              border: Border.all(color: slate200, width: 1.0),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.02),
                  blurRadius: 8,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                // Avatar Circle with Camera Badge
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    _buildShimmerBox(
                      width: 66,
                      height: 66,
                      borderRadius: BorderRadius.circular(33),
                    ),
                    Positioned(
                      right: -2,
                      bottom: -2,
                      child: _buildShimmerBox(
                        width: 24,
                        height: 24,
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ],
                ),
                const SizedBox(width: 14),

                // Name, Role & Status Dropdown
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _buildShimmerBox(width: 135, height: 17),
                      const SizedBox(height: 5),
                      _buildShimmerBox(width: 105, height: 13),
                      const SizedBox(height: 7),
                      _buildShimmerBox(
                        width: 78,
                        height: 22,
                        borderRadius: BorderRadius.circular(16),
                      ),
                    ],
                  ),
                ),

                // Edit Profile Button
                _buildShimmerBox(
                  width: 86,
                  height: 30,
                  borderRadius: BorderRadius.circular(5.0),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),

          // 2. 4-Column Stat Bar Skeleton (1:1 with _buildStatBar)
          Container(
            padding: const EdgeInsets.symmetric(
              vertical: 12.0,
              horizontal: 8.0,
            ),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(5.0),
              border: Border.all(color: slate200, width: 1.0),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.02),
                  blurRadius: 6,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Row(
              children: [
                for (int i = 0; i < 4; i++) ...[
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            _buildShimmerBox(
                              width: 24,
                              height: 24,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            const SizedBox(width: 5),
                            _buildShimmerBox(width: 32, height: 15),
                          ],
                        ),
                        const SizedBox(height: 5),
                        _buildShimmerBox(width: 44, height: 10),
                      ],
                    ),
                  ),
                  if (i < 3)
                    Container(
                      width: 1,
                      height: 28,
                      color: slate100,
                      margin: const EdgeInsets.symmetric(horizontal: 2),
                    ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 16),

          // 3. Tab Segmented Selector Skeleton (1:1 with _buildSegmentedTabBar)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10.0),
            child: Row(
              children: [
                Expanded(
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      _buildShimmerBox(
                        width: 18,
                        height: 18,
                        borderRadius: BorderRadius.circular(4),
                      ),
                      const SizedBox(width: 7),
                      _buildShimmerBox(
                        width: 78,
                        height: 14,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      _buildShimmerBox(
                        width: 18,
                        height: 18,
                        borderRadius: BorderRadius.circular(4),
                      ),
                      const SizedBox(width: 7),
                      _buildShimmerBox(
                        width: 70,
                        height: 14,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // 4. Card 1: Personal Information Skeleton (1:1 with _buildPersonalInfoCard)
          Container(
            padding: const EdgeInsets.all(16.0),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(5.0),
              border: Border.all(color: slate200, width: 1.0),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.02),
                  blurRadius: 6,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        _buildShimmerBox(width: 18, height: 18),
                        const SizedBox(width: 8),
                        _buildShimmerBox(width: 140, height: 16),
                      ],
                    ),
                    _buildShimmerBox(
                      width: 48,
                      height: 24,
                      borderRadius: BorderRadius.circular(5.0),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                for (final item in [
                  (60.0, 130.0),
                  (50.0, 110.0),
                  (40.0, 160.0),
                  (55.0, 190.0),
                ]) ...[
                  Row(
                    children: [
                      _buildShimmerBox(width: 16, height: 16),
                      const SizedBox(width: 8),
                      _buildShimmerBox(width: item.$1, height: 13),
                      const SizedBox(width: 12),
                      _buildShimmerBox(width: item.$2, height: 13),
                    ],
                  ),
                  const SizedBox(height: 13),
                ],
              ],
            ),
          ),
          const SizedBox(height: 14),

          // 5. Card 2: Driver Status Skeleton (1:1 with _buildDriverStatusCard)
          Container(
            padding: const EdgeInsets.all(16.0),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(5.0),
              border: Border.all(color: slate200, width: 1.0),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.02),
                  blurRadius: 6,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        _buildShimmerBox(width: 18, height: 18),
                        const SizedBox(width: 8),
                        _buildShimmerBox(width: 95, height: 16),
                      ],
                    ),
                    _buildShimmerBox(
                      width: 80,
                      height: 24,
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: slate50,
                    borderRadius: BorderRadius.circular(5.0),
                    border: Border.all(color: slate200),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _buildShimmerBox(
                        width: 8,
                        height: 8,
                        borderRadius: BorderRadius.circular(5),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _buildShimmerBox(width: 220, height: 13),
                            const SizedBox(height: 4),
                            _buildShimmerBox(width: 160, height: 11),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),

          // 6. Card 3: Documents & Verification Skeleton (1:1 with _buildDocumentsCard)
          Container(
            padding: const EdgeInsets.all(16.0),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(5.0),
              border: Border.all(color: slate200, width: 1.0),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.02),
                  blurRadius: 6,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        _buildShimmerBox(width: 18, height: 18),
                        const SizedBox(width: 8),
                        _buildShimmerBox(width: 165, height: 16),
                      ],
                    ),
                    _buildShimmerBox(width: 55, height: 14),
                  ],
                ),
                const SizedBox(height: 14),
                for (final docWidth in [150.0, 175.0, 140.0]) ...[
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12.0),
                    child: Row(
                      children: [
                        _buildShimmerBox(
                          width: 28,
                          height: 28,
                          borderRadius: BorderRadius.circular(5.0),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _buildShimmerBox(width: docWidth, height: 13),
                        ),
                        const SizedBox(width: 8),
                        _buildShimmerBox(
                          width: 60,
                          height: 20,
                          borderRadius: BorderRadius.circular(4.0),
                        ),
                        const SizedBox(width: 6),
                        _buildShimmerBox(width: 14, height: 14),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 14),

          // 7. Card 4: Account & Preferences Skeleton (1:1 with _buildAccountPreferencesCard)
          Container(
            padding: const EdgeInsets.all(16.0),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(5.0),
              border: Border.all(color: slate200, width: 1.0),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.02),
                  blurRadius: 6,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        _buildShimmerBox(width: 18, height: 18),
                        const SizedBox(width: 8),
                        _buildShimmerBox(width: 155, height: 16),
                      ],
                    ),
                    _buildShimmerBox(width: 18, height: 18),
                  ],
                ),
                const SizedBox(height: 14),
                for (final prefWidth in [120.0, 110.0]) ...[
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        children: [
                          _buildShimmerBox(width: 18, height: 18),
                          const SizedBox(width: 12),
                          _buildShimmerBox(width: prefWidth, height: 13.5),
                        ],
                      ),
                      _buildShimmerBox(
                        width: 40,
                        height: 22,
                        borderRadius: BorderRadius.circular(11),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                ],
              ],
            ),
          ),
          const SizedBox(height: 14),

          // 8. Card 5: 24/7 Support Section Skeleton (1:1 with _buildSupportCard)
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: 14.0,
              vertical: 12.0,
            ),
            decoration: BoxDecoration(
              color: orangeLightBg,
              borderRadius: BorderRadius.circular(5.0),
              border: Border.all(color: orangeLightBorder, width: 1.0),
            ),
            child: Row(
              children: [
                _buildShimmerBox(
                  width: 36,
                  height: 36,
                  borderRadius: BorderRadius.circular(5.0),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _buildShimmerBox(width: 130, height: 14),
                      const SizedBox(height: 4),
                      _buildShimmerBox(width: 190, height: 11),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                _buildShimmerBox(
                  width: 76,
                  height: 28,
                  borderRadius: BorderRadius.circular(5.0),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),

          // 9. Log Out Action Button Skeleton (1:1 with _buildLogoutButton)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(
              horizontal: 16.0,
              vertical: 14.0,
            ),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(5.0),
              border: Border.all(color: const Color(0xFFFEE2E2), width: 1.0),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _buildShimmerBox(width: 18, height: 18),
                const SizedBox(width: 8),
                _buildShimmerBox(width: 60, height: 14),
              ],
            ),
          ),
          const SizedBox(height: 28),
        ],
      ),
    );
  }

  // =========================================================================
  // 1. TOP APP BAR
  // =========================================================================
  Widget _buildTopAppBar() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 12.0),
      color: Colors.transparent,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              if (widget.showBackButton)
                GestureDetector(
                  onTap: () {
                    if (Navigator.of(context).canPop()) {
                      Navigator.of(context).pop();
                    }
                  },
                  child: const Padding(
                    padding: EdgeInsets.only(right: 14.0),
                    child: Icon(Icons.arrow_back, size: 22, color: slate900),
                  ),
                ),
              const Text(
                'Driver Profile',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  color: slate900,
                  letterSpacing: -0.3,
                ),
              ),
            ],
          ),
          Row(
            children: [
              IconButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const SettingsScreen()),
                  );
                },
                icon: const Icon(
                  Icons.settings_outlined,
                  size: 22,
                  color: slate900,
                ),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(),
                tooltip: 'Settings',
              ),
              const SizedBox(width: 12),
              IconButton(
                onPressed: () => LogoutHelper.showLogoutDialog(context),
                icon: const Icon(
                  Icons.logout_rounded,
                  size: 21,
                  color: Color(0xFFDC2626),
                ),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(),
                tooltip: 'Log Out',
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// Full-width Log Out Button (Clean, Red/Rose Accent)
  Widget _buildLogoutButton() {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(4.0),
        border: Border.all(color: const Color(0xFFFEE2E2), width: 1.0),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.02),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => LogoutHelper.showLogoutDialog(context),
          borderRadius: BorderRadius.circular(4.0),
          splashColor: const Color(0xFFFEE2E2),
          child: const Padding(
            padding: EdgeInsets.symmetric(horizontal: 14.0, vertical: 11.0),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.logout_rounded, color: Color(0xFFDC2626), size: 18),
                SizedBox(width: 6),
                Text(
                  'Log Out',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFFDC2626),
                    letterSpacing: -0.2,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // =========================================================================
  // 2. DRIVER PROFILE HEADER CARD
  // =========================================================================
  BoxDecoration _cardDecoration({
    Color color = Colors.white,
    Color borderColor = slate200,
    double radius = 4.0,
  }) {
    return BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(color: borderColor, width: 1.0),
      boxShadow: [
        BoxShadow(
          color: Colors.black.withValues(alpha: 0.02),
          blurRadius: 3,
          offset: const Offset(0, 1),
        ),
      ],
    );
  }

  Widget _buildProfileHeaderCard() {
    return Container(
      padding: const EdgeInsets.all(12.0),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Colors.white, Color(0xFFFFF9F5)],
        ),
        borderRadius: BorderRadius.circular(4.0),
        border: Border.all(color: slate200, width: 1.0),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.02),
            blurRadius: 3,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          // Avatar with Camera Badge
          Stack(
            clipBehavior: Clip.none,
            children: [
              Container(
                width: 54,
                height: 54,
                padding: const EdgeInsets.all(2),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: primaryOrange.withValues(alpha: 0.45),
                    width: 1.8,
                  ),
                  color: orangeLightBg,
                ),
                child: ClipOval(
                  child:
                      (_profilePictureUrl != null &&
                          _profilePictureUrl!.isNotEmpty)
                      ? Image.network(
                          _profilePictureUrl!,
                          width: 50,
                          height: 50,
                          fit: BoxFit.cover,
                          errorBuilder: (context, error, stackTrace) {
                            return const Center(
                              child: Icon(
                                Icons.person_rounded,
                                size: 28,
                                color: primaryOrange,
                              ),
                            );
                          },
                        )
                      : const Center(
                          child: Icon(
                            Icons.person_rounded,
                            size: 28,
                            color: primaryOrange,
                          ),
                        ),
                ),
              ),
              Positioned(
                right: -2,
                bottom: -2,
                child: GestureDetector(
                  onTap: () async {
                    final file = await FileUploadHelper.pickFileOrPhoto(
                      context,
                      title: 'Update Profile Photo',
                    );
                    if (file != null && mounted) {
                      AppToast.success(
                        context,
                        'Profile photo updated: ${file.name}',
                      );
                    }
                  },
                  child: Container(
                    width: 20,
                    height: 20,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      shape: BoxShape.circle,
                      border: Border.all(color: slate200, width: 1.2),
                      boxShadow: const [
                        BoxShadow(
                          color: Colors.black12,
                          blurRadius: 2,
                          offset: Offset(0, 1),
                        ),
                      ],
                    ),
                    child: const Center(
                      child: Icon(
                        Icons.camera_alt_outlined,
                        size: 11,
                        color: slate600,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(width: 11),

          // Name, Subtitle and Status Pill
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  _driverName,
                  style: const TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w800,
                    color: slate900,
                    letterSpacing: -0.2,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 1),
                Text(
                  _driverRole,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: slate500,
                  ),
                ),
                const SizedBox(height: 5),

                // Status Pill Dropdown
                GestureDetector(
                  onTap: _showStatusBottomSheet,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2.5,
                    ),
                    decoration: BoxDecoration(
                      color: _isOnline ? successGreenLight : slate100,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: _isOnline ? successGreenBorder : slate200,
                        width: 1,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 6,
                          height: 6,
                          decoration: BoxDecoration(
                            color: _isOnline
                                ? const Color(0xFF10B981)
                                : slate400,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 4),
                        Text(
                          _isOnline ? _driverStatus : 'Offline',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: _isOnline ? successGreen : slate600,
                          ),
                        ),
                        const SizedBox(width: 2),
                        Icon(
                          Icons.keyboard_arrow_down_rounded,
                          size: 13,
                          color: _isOnline ? successGreen : slate600,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),

          // Edit Profile Action Button
          GestureDetector(
            onTap: () {
              Navigator.of(context)
                  .push(
                    MaterialPageRoute(
                      builder: (_) => EditProfileScreen(
                        initialName: _driverName,
                        initialPhone: _cleanPhoneNumber(_phoneNumber),
                        initialEmail: _emailAddress,
                        initialAddress: _physicalAddress,
                        initialCdlNumber: _cdlNumber,
                        initialDotMedNumber: _dotMedNumber,
                        initialInsuranceNumber: _insuranceNumber,
                        initialEmergencyContact: _emergencyContact,
                      ),
                    ),
                  )
                  .then((_) => _loadProfileData());
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: orangeLightBg,
                borderRadius: BorderRadius.circular(16.0),
                border: Border.all(color: orangeLightBorder, width: 1),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.edit_outlined, size: 12.5, color: primaryOrange),
                  SizedBox(width: 4),
                  Text(
                    'Edit',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: primaryOrange,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // =========================================================================
  // 3. STAT BAR (4 Metrics)
  // =========================================================================
  Widget _buildStatBar() {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10.0, horizontal: 6.0),
      decoration: _cardDecoration(),
      child: Row(
        children: [
          // Total Trips
          Expanded(
            child: _buildStatItem(
              icon: Icons.local_shipping_outlined,
              iconColor: const Color(0xFFEA580C),
              iconBg: const Color(0xFFFFF7ED),
              value: _totalTrips,
              label: 'Total Trips',
            ),
          ),
          _buildVerticalStatDivider(),

          // Rating
          Expanded(
            child: _buildStatItem(
              icon: Icons.star_outline_rounded,
              iconColor: const Color(0xFFEAB308),
              iconBg: const Color(0xFFFEFCE8),
              value: _rating,
              label: 'Rating',
            ),
          ),
          _buildVerticalStatDivider(),

          // Years
          Expanded(
            child: _buildStatItem(
              icon: Icons.access_time_rounded,
              iconColor: const Color(0xFF2563EB),
              iconBg: const Color(0xFFEFF6FF),
              value: _yearsExp,
              label: 'Years',
            ),
          ),
          _buildVerticalStatDivider(),

          // Completion
          Expanded(
            child: _buildStatItem(
              icon: Icons.verified_user_outlined,
              iconColor: successGreen,
              iconBg: successGreenLight,
              value: _completionRate,
              label: 'Completion',
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatItem({
    required IconData icon,
    required Color iconColor,
    required Color iconBg,
    required String value,
    required String label,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 26,
              height: 26,
              decoration: BoxDecoration(color: iconBg, shape: BoxShape.circle),
              child: Center(child: Icon(icon, size: 14, color: iconColor)),
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: slate900,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 3),
        Text(
          label,
          style: const TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w500,
            color: slate500,
          ),
        ),
      ],
    );
  }

  Widget _buildVerticalStatDivider() {
    return Container(
      width: 1,
      height: 28,
      color: slate100,
      margin: const EdgeInsets.symmetric(horizontal: 2),
    );
  }

  // =========================================================================
  // 4. SEGMENTED TAB BAR
  // =========================================================================
  Widget _buildSegmentedTabBar() {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: slate100,
        borderRadius: BorderRadius.circular(4.0),
        border: Border.all(color: slate200),
      ),
      child: Row(
        children: [
          // Tab 1: Personal Info
          Expanded(
            child: GestureDetector(
              onTap: () => setState(() => _selectedTabIndex = 0),
              behavior: HitTestBehavior.opaque,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                padding: const EdgeInsets.symmetric(vertical: 7.0),
                decoration: BoxDecoration(
                  color: _selectedTabIndex == 0
                      ? Colors.white
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(4.0),
                  boxShadow: _selectedTabIndex == 0
                      ? [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.05),
                            blurRadius: 4,
                            offset: const Offset(0, 1),
                          ),
                        ]
                      : null,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.person_outline_rounded,
                      size: 15.5,
                      color: _selectedTabIndex == 0 ? primaryOrange : slate500,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      'Personal Info',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: _selectedTabIndex == 0
                            ? FontWeight.w700
                            : FontWeight.w600,
                        color: _selectedTabIndex == 0 ? slate900 : slate500,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),

          // Tab 2: Documents
          Expanded(
            child: GestureDetector(
              onTap: () => setState(() => _selectedTabIndex = 1),
              behavior: HitTestBehavior.opaque,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                padding: const EdgeInsets.symmetric(vertical: 7.0),
                decoration: BoxDecoration(
                  color: _selectedTabIndex == 1
                      ? Colors.white
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(4.0),
                  boxShadow: _selectedTabIndex == 1
                      ? [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.05),
                            blurRadius: 4,
                            offset: const Offset(0, 1),
                          ),
                        ]
                      : null,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.description_outlined,
                      size: 15.5,
                      color: _selectedTabIndex == 1 ? primaryOrange : slate500,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      'Documents',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: _selectedTabIndex == 1
                            ? FontWeight.w700
                            : FontWeight.w600,
                        color: _selectedTabIndex == 1 ? slate900 : slate500,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // =========================================================================
  // 5. CARD 1: PERSONAL INFORMATION
  // =========================================================================
  Widget _buildPersonalInfoCard() {
    return Container(
      padding: const EdgeInsets.all(12.0),
      decoration: _cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header Row
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Row(
                children: [
                  Icon(Icons.person, color: primaryOrange, size: 17),
                  SizedBox(width: 6),
                  Text(
                    'Personal Information',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      color: slate900,
                    ),
                  ),
                ],
              ),
              GestureDetector(
                onTap: () {
                  Navigator.of(context)
                      .push(
                        MaterialPageRoute(
                          builder: (_) => EditProfileScreen(
                            initialName: _driverName,
                            initialPhone: _cleanPhoneNumber(_phoneNumber),
                            initialEmail: _emailAddress,
                            initialAddress: _physicalAddress,
                            initialCdlNumber: _cdlNumber,
                            initialDotMedNumber: _dotMedNumber,
                            initialInsuranceNumber: _insuranceNumber,
                            initialEmergencyContact: _emergencyContact,
                          ),
                        ),
                      )
                      .then((_) => _loadProfileData());
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: slate50,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: slate200),
                  ),
                  child: const Row(
                    children: [
                      Icon(Icons.edit_outlined, size: 12, color: slate600),
                      SizedBox(width: 4),
                      Text(
                        'Edit',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: slate600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),

          // Detail Rows
          _buildInfoRow(
            icon: Icons.person_outline,
            label: 'Full Name',
            value: _driverName,
          ),
          const SizedBox(height: 8),
          _buildInfoRow(
            icon: Icons.phone_outlined,
            label: 'Number',
            value: _cleanPhoneNumber(_phoneNumber),
          ),
          const SizedBox(height: 8),
          _buildInfoRow(
            icon: Icons.mail_outline,
            label: 'Email',
            value: _emailAddress,
          ),
          const SizedBox(height: 8),
          _buildInfoRow(
            icon: Icons.location_on_outlined,
            label: 'Address',
            value: _physicalAddress,
          ),
        ],
      ),
    );
  }

  Widget _buildInfoRow({
    required IconData icon,
    required String label,
    required String value,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 15, color: slate500),
        const SizedBox(width: 7),
        SizedBox(
          width: 68,
          child: Text(
            label,
            maxLines: 1,
            style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w500,
              color: slate500,
            ),
          ),
        ),
        const Text(
          ':  ',
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
            color: slate700,
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: slate900,
              height: 1.3,
            ),
            softWrap: true,
          ),
        ),
      ],
    );
  }

  // =========================================================================
  // 6. CARD 2: DRIVER STATUS
  // =========================================================================
  Widget _buildDriverStatusCard() {
    return Container(
      padding: const EdgeInsets.all(12.0),
      decoration: _cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header Row with Toggle Switch
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Row(
                children: [
                  Icon(Icons.shield_outlined, color: successGreen, size: 17),
                  SizedBox(width: 6),
                  Text(
                    'Driver Status',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      color: slate900,
                    ),
                  ),
                ],
              ),
              Row(
                children: [
                  Transform.scale(
                    scale: 0.8,
                    child: Switch(
                      value: _isOnline,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      onChanged: (val) {
                        setState(() {
                          _isOnline = val;
                          _driverStatus = val ? 'Online' : 'Offline';
                        });
                      },
                      activeThumbColor: const Color(0xFF10B981),
                      activeTrackColor: successGreenBorder,
                      inactiveThumbColor: slate400,
                      inactiveTrackColor: slate200,
                    ),
                  ),
                  const SizedBox(width: 2),
                  Text(
                    _isOnline ? 'Online' : 'Offline',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: _isOnline ? successGreen : slate500,
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 8),

          // Informational Status Box
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: _isOnline ? successGreenLight : slate50,
              borderRadius: BorderRadius.circular(4.0),
              border: Border.all(
                color: _isOnline ? successGreenBorder : slate200,
                width: 1,
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: _isOnline ? const Color(0xFF10B981) : slate400,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _isOnline
                        ? 'Online and available for new loads'
                        : 'Currently offline — turn on to accept trips',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: slate800,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // =========================================================================
  // 7. DOCUMENTS LIST & STATUS HELPERS
  // =========================================================================
  Widget _buildDocumentsStateList({required bool isDetailed}) {
    if (_isLoadingDocuments) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 20),
        child: Center(
          child: CircularProgressIndicator(
            strokeWidth: 2.2,
            color: primaryOrange,
          ),
        ),
      );
    }

    if (_documentsError != null) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: const Color(0xFFFEF2F2),
          borderRadius: BorderRadius.circular(6.0),
          border: Border.all(color: const Color(0xFFFECACA)),
        ),
        child: Column(
          children: [
            Text(
              _documentsError!,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 12.5, color: Color(0xFFB91C1C)),
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: _loadProfileData,
              icon: const Icon(Icons.refresh_rounded, size: 16),
              label: const Text('Retry'),
              style: OutlinedButton.styleFrom(
                foregroundColor: primaryOrange,
                side: const BorderSide(color: primaryOrange),
              ),
            ),
          ],
        ),
      );
    }

    if (_documentsList.isEmpty) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 20),
        decoration: BoxDecoration(
          color: slate50,
          borderRadius: BorderRadius.circular(6.0),
          border: Border.all(color: slate200),
        ),
        child: const Column(
          children: [
            Icon(Icons.folder_open_outlined, size: 28, color: slate400),
            SizedBox(height: 8),
            Text(
              'No documents uploaded yet',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: slate700,
              ),
            ),
            SizedBox(height: 2),
            Text(
              'Upload your CDL, medical certificate, or insurance to verify.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11.5, color: slate500),
            ),
          ],
        ),
      );
    }

    return Column(
      children: _documentsList
          .map(
            (doc) => isDetailed
                ? _buildScreenshotDocumentRow(doc)
                : _buildDocumentItem(doc),
          )
          .toList(),
    );
  }

  Widget _buildDocumentStatusBadge(Map<String, dynamic> doc) {
    final bool isVerified = doc['isVerified'] == true;
    final bool isUploaded = doc['isUploaded'] == true;

    if (isVerified) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
          color: successGreenLight,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: successGreenBorder),
        ),
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.check_circle_rounded, size: 11, color: successGreen),
            SizedBox(width: 3),
            Text(
              'Verified',
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: successGreen,
              ),
            ),
          ],
        ),
      );
    }

    if (isUploaded) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
          color: const Color(0xFFFFFBEB),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: const Color(0xFFFDE68A)),
        ),
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.access_time_rounded,
              size: 11,
              color: Color(0xFFD97706),
            ),
            SizedBox(width: 3),
            Text(
              'Under Review',
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: Color(0xFFD97706),
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: orangeLightBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: orangeLightBorder),
      ),
      child: const Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.hourglass_empty_rounded,
            size: 11,
            color: primaryOrange,
          ),
          SizedBox(width: 3),
          Text(
            'Pending',
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w700,
              color: primaryOrange,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDocumentItem(Map<String, dynamic> doc) {
    final bool isVerified = doc['isVerified'] == true;
    final bool isUploaded = doc['isUploaded'] == true;

    return Padding(
      padding: const EdgeInsets.only(bottom: 10.0),
      child: InkWell(
        onTap: () {
          if (isUploaded) {
            _openDocumentPreview(doc);
          } else {
            DocumentVerificationModal.show(
              context,
              onVerificationComplete: _loadProfileData,
            );
          }
        },
        borderRadius: BorderRadius.circular(12.0),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 11.0),
          decoration: BoxDecoration(
            color: isVerified ? const Color(0xFFF8FFFB) : slate50,
            borderRadius: BorderRadius.circular(12.0),
            border: Border.all(
              color: isVerified ? successGreenBorder : slate200,
              width: 1,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: doc['iconBg'] as Color,
                  borderRadius: BorderRadius.circular(10.0),
                  border: Border.all(
                    color: doc['iconBorder'] as Color,
                    width: 1,
                  ),
                ),
                child: Center(
                  child: Icon(
                    doc['icon'] as IconData,
                    size: 18,
                    color: doc['iconColor'] as Color,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      doc['title'] as String,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: slate900,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      (doc['subtitle'] ?? '').toString(),
                      style: TextStyle(
                        fontSize: 11.5,
                        color: isVerified ? successGreen : slate500,
                        fontWeight:
                            isVerified ? FontWeight.w600 : FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              _buildDocumentStatusBadge(doc),
              const SizedBox(width: 4),
              const Icon(
                Icons.chevron_right_rounded,
                size: 16,
                color: slate400,
              ),
            ],
          ),
        ),
      ),
    );
  }

  // =========================================================================
  // 8. CARD 4: APP SETTINGS & SECURITY
  // =========================================================================
  Future<void> _openSettingsScreen() async {
    await Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => const SettingsScreen()));
    if (mounted) {
      _loadProfileData();
    }
  }

  Future<void> _togglePushPreference(bool enable) async {
    if (_isUpdatingPush) return;
    setState(() => _isUpdatingPush = true);

    try {
      if (enable) {
        final granted = await NotificationService().requestPermissions();
        if (!granted) {
          if (!mounted) return;
          setState(() {
            _pushNotifications = false;
            _isUpdatingPush = false;
          });
          AppToast.info(
            context,
            'Please enable notification permission in device settings.',
          );
          return;
        }
      }

      setState(() => _pushNotifications = enable);
      await LocalStorage().setBool(
        AppConstants.keyPushNotificationsEnabled,
        enable,
      );

      final token = await _getAuthToken();
      if (token != null) {
        final uri = Uri.parse(
          '${ApiConstants.baseUrl}${ApiConstants.notificationSettings}',
        );
        await http
            .post(
              uri,
              headers: {
                'Accept': 'application/json',
                'Content-Type': 'application/json',
                'Authorization': 'Bearer $token',
              },
              body: jsonEncode({'push_notifications_enabled': enable}),
            )
            .timeout(const Duration(seconds: 8));
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _isUpdatingPush = false);
    }
  }

  Widget _buildAccountPreferencesCard() {
    return Container(
      padding: const EdgeInsets.all(12.0),
      decoration: _cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header Row
          InkWell(
            onTap: _openSettingsScreen,
            child: const Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.settings_outlined,
                      color: primaryOrange,
                      size: 17,
                    ),
                    SizedBox(width: 6),
                    Text(
                      'App Settings & Security',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: slate900,
                      ),
                    ),
                  ],
                ),
                Icon(Icons.chevron_right_rounded, size: 18, color: slate600),
              ],
            ),
          ),
          const SizedBox(height: 8),

          // Push Notifications
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Row(
                children: [
                  Icon(
                    Icons.notifications_none_rounded,
                    size: 19,
                    color: slate600,
                  ),
                  SizedBox(width: 12),
                  Text(
                    'Push Notifications',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w500,
                      color: slate700,
                    ),
                  ),
                ],
              ),
              Transform.scale(
                scale: 0.85,
                child: Switch(
                  value: _pushNotifications,
                  onChanged: _isUpdatingPush ? null : _togglePushPreference,
                  activeThumbColor: primaryOrange,
                  activeTrackColor: primaryOrange.withValues(alpha: 0.4),
                  inactiveThumbColor: slate400,
                  inactiveTrackColor: slate200,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),

          // Change App Password
          InkWell(
            onTap: _openSettingsScreen,
            borderRadius: BorderRadius.circular(6),
            child: const Padding(
              padding: EdgeInsets.symmetric(vertical: 4),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.lock_outline_rounded,
                        size: 19,
                        color: slate600,
                      ),
                      SizedBox(width: 12),
                      Text(
                        'Change App Password',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                          color: slate700,
                        ),
                      ),
                    ],
                  ),
                  Icon(Icons.chevron_right_rounded, size: 18, color: slate400),
                ],
              ),
            ),
          ),
          const SizedBox(height: 4),

          // Terms & Conditions
          InkWell(
            onTap: () => TermsConditionsScreen.showModal(
              context,
              initialTabIndex: 0,
            ),
            borderRadius: BorderRadius.circular(6),
            child: const Padding(
              padding: EdgeInsets.symmetric(vertical: 6),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.gavel_rounded,
                        size: 19,
                        color: slate600,
                      ),
                      SizedBox(width: 12),
                      Text(
                        'Terms & Conditions',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                          color: slate700,
                        ),
                      ),
                    ],
                  ),
                  Icon(Icons.chevron_right_rounded, size: 18, color: slate400),
                ],
              ),
            ),
          ),

          // Privacy Policy
          InkWell(
            onTap: () => TermsConditionsScreen.showModal(
              context,
              initialTabIndex: 1,
            ),
            borderRadius: BorderRadius.circular(6),
            child: const Padding(
              padding: EdgeInsets.symmetric(vertical: 6),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.privacy_tip_outlined,
                        size: 19,
                        color: slate600,
                      ),
                      SizedBox(width: 12),
                      Text(
                        'Privacy Policy',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                          color: slate700,
                        ),
                      ),
                    ],
                  ),
                  Icon(Icons.chevron_right_rounded, size: 18, color: slate400),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // =========================================================================
  // 9. SUPPORT CARD (Minimal & Professional)
  // =========================================================================
  Widget _buildSupportCard() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 10.0),
      decoration: BoxDecoration(
        color: orangeLightBg,
        borderRadius: BorderRadius.circular(4.0),
        border: Border.all(color: orangeLightBorder, width: 1.0),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(7),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(4.0),
              border: Border.all(color: orangeLightBorder),
            ),
            child: const Icon(
              Icons.headset_mic_rounded,
              size: 18,
              color: primaryOrange,
            ),
          ),
          const SizedBox(width: 10),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '24/7 Driver Support',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: slate900,
                  ),
                ),
                SizedBox(height: 1),
                Text(
                  'Reach dispatch anytime for assistance',
                  style: TextStyle(
                    fontSize: 11,
                    color: slate500,
                    fontWeight: FontWeight.w400,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          GestureDetector(
            onTap: () => DispatchSupportModal.show(context),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: primaryOrange,
                borderRadius: BorderRadius.circular(4.0),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Get Help',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                    ),
                  ),
                  SizedBox(width: 4),
                  Icon(
                    Icons.arrow_forward_rounded,
                    size: 12.5,
                    color: Colors.white,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // =========================================================================
  // 10. DEDICATED DOCUMENTS TAB VIEW
  // =========================================================================
  Widget _buildFullDocumentsView() {
    final int totalCount = _documentsList.length;
    final int verifiedCount =
        _documentsList.where((d) => d['isVerified'] == true).length;
    final String bannerTitle = _isLoadingDocuments
        ? 'Loading compliance documents...'
        : (_documentsError != null
              ? 'Unable to load compliance status'
              : (totalCount == 0
                    ? 'No compliance documents on file'
                    : 'Driver Compliance Status: $verifiedCount/$totalCount Verified'));
    final String bannerSubtitle = _isLoadingDocuments
        ? 'Fetching your latest documents from server.'
        : (_documentsError ??
              (totalCount == 0
                  ? 'Upload your required documents to start verification.'
                  : (verifiedCount == totalCount
                        ? 'All uploaded documents are verified and active.'
                        : 'Some documents are still under review or pending verification.')));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Compliance Overview Banner
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: const Color(0xFFEFF6FF),
            borderRadius: BorderRadius.circular(4.0),
            border: Border.all(color: const Color(0xFFBFDBFE)),
          ),
          child: Row(
            children: [
              const Icon(
                Icons.verified_user_outlined,
                color: Color(0xFF2563EB),
                size: 18,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      bannerTitle,
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: slate900,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      bannerSubtitle,
                      style: const TextStyle(fontSize: 10.5, color: slate600),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),

        _buildDocumentsStateList(isDetailed: true),

        const SizedBox(height: 8),
        // Update / Upload Button
        SizedBox(
          width: double.infinity,
          height: 38,
          child: ElevatedButton.icon(
            onPressed: () {
              DocumentVerificationModal.show(
                context,
                onVerificationComplete: () {
                  AppToast.success(
                    context,
                    'Compliance documentation refreshed!',
                  );
                  _loadProfileData();
                },
              );
            },
            icon: const Icon(Icons.upload_file_outlined, size: 16),
            label: const Text(
              'Upload Missing Documents',
              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: primaryOrange,
              foregroundColor: Colors.white,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(4.0),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildScreenshotDocumentRow(Map<String, dynamic> doc) {
    final bool isVerified = doc['isVerified'] == true;
    final bool isUploaded = doc['isUploaded'] == true;
    final bool hasFrontBack = doc['hasFrontBack'] as bool? ?? false;
    final bool isRequired = doc['isRequired'] == true;
    final String subtitleText = isUploaded
        ? (isVerified
            ? 'Verified on Server'
            : 'Uploaded on Server • Under Review')
        : ((doc['subtitle'] as String?) ?? 'Pending upload');

    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(4.0),
          onTap: () {
            if (isUploaded) {
              _openDocumentPreview(doc);
            } else {
              DocumentVerificationModal.show(
                context,
                onVerificationComplete: () {
                  AppToast.success(context, 'Document verification updated!');
                  _loadProfileData();
                },
              );
            }
          },
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(4.0),
              border: Border.all(
                color: isUploaded ? const Color(0xFF86EFAC) : slate200,
                width: 1,
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.02),
                  blurRadius: 3,
                  offset: const Offset(0, 1),
                ),
              ],
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                // Left Icon Box (matches EditProfileScreen)
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: isUploaded
                        ? const Color(0xFFECFDF5)
                        : primaryOrange.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(4.0),
                  ),
                  child: Icon(
                    isUploaded
                        ? Icons.verified_rounded
                        : (doc['icon'] as IconData),
                    size: 17,
                    color: isUploaded
                        ? const Color(0xFF059669)
                        : primaryOrange,
                  ),
                ),
                const SizedBox(width: 10),

                // Document Title, Optional Pill & Subtitle Info
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Wrap(
                        spacing: 5,
                        runSpacing: 2,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            doc['title'] as String,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: slate900,
                            ),
                          ),
                          if (!isRequired)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                                vertical: 1.5,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xFFF1F5F9),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: const Text(
                                'Optional',
                                style: TextStyle(
                                  color: slate500,
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 1),
                      Text(
                        subtitleText,
                        style: TextStyle(
                          fontSize: 11,
                          color: isUploaded
                              ? const Color(0xFF059669)
                              : slate500,
                          fontWeight: isUploaded
                              ? FontWeight.w600
                              : FontWeight.w400,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),

                // Status Badge
                _buildDocumentStatusBadge(doc),
                const SizedBox(width: 2),

                // Three-Dot Popup Menu
          PopupMenuButton<String>(
            icon: const Icon(
              Icons.more_vert_rounded,
              size: 18,
              color: slate600,
            ),
            tooltip: 'Options',
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(),
            elevation: 3,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(6.0),
            ),
            onSelected: (action) {
              if (action == 'view') {
                _openDocumentPreview(doc);
              } else if (action == 'front') {
                _openDocumentSidePreview(
                  title: doc['title'] as String,
                  side: 'Front',
                );
              } else if (action == 'back') {
                _openDocumentSidePreview(
                  title: doc['title'] as String,
                  side: 'Back',
                );
              } else if (action == 'upload') {
                DocumentVerificationModal.show(
                  context,
                  onVerificationComplete: () {
                    AppToast.success(context, 'Document verification updated!');
                    _loadProfileData();
                  },
                );
              } else if (action == 'download') {
                _downloadAndOpenDocument(doc);
              }
            },
            itemBuilder: (context) => [
              const PopupMenuItem<String>(
                value: 'view',
                child: Row(
                  children: [
                    Icon(Icons.visibility_outlined, size: 16, color: slate700),
                    SizedBox(width: 10),
                    Text(
                      'View Document',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: slate900,
                      ),
                    ),
                  ],
                ),
              ),
              if (hasFrontBack) ...[
                const PopupMenuItem<String>(
                  value: 'front',
                  child: Row(
                    children: [
                      Icon(
                        Icons.remove_red_eye_outlined,
                        size: 16,
                        color: primaryOrange,
                      ),
                      SizedBox(width: 10),
                      Text(
                        'View Front Side',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: slate900,
                        ),
                      ),
                    ],
                  ),
                ),
                const PopupMenuItem<String>(
                  value: 'back',
                  child: Row(
                    children: [
                      Icon(
                        Icons.remove_red_eye_outlined,
                        size: 16,
                        color: primaryOrange,
                      ),
                      SizedBox(width: 10),
                      Text(
                        'View Back Side',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: slate900,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const PopupMenuItem<String>(
                value: 'upload',
                child: Row(
                  children: [
                    Icon(
                      Icons.upload_file_outlined,
                      size: 16,
                      color: Color(0xFF0284C7),
                    ),
                    SizedBox(width: 10),
                    Text(
                      'Upload / Re-verify',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: slate900,
                      ),
                    ),
                  ],
                ),
              ),
              const PopupMenuItem<String>(
                value: 'download',
                child: Row(
                  children: [
                    Icon(Icons.download_rounded, size: 16, color: successGreen),
                    SizedBox(width: 10),
                    Text(
                      'Download Copy',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: slate900,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
          ),
        ),
      ),
    );
  }

  Future<void> _downloadAndOpenDocument(Map<String, dynamic> doc) async {
    final rawUrl = (doc['url'] ?? '').toString().trim();
    if (rawUrl.isEmpty) {
      AppToast.info(context, 'No document file uploaded yet to download.');
      return;
    }

    Uri? uri;
    try {
      final parsed = Uri.parse(rawUrl);
      if (parsed.hasScheme && parsed.host.isNotEmpty) {
        uri = parsed;
      } else {
        final baseUri = Uri.parse(ApiConstants.baseUrl);
        uri = baseUri.resolve(rawUrl);
      }
    } catch (_) {
      AppToast.error(context, 'Invalid document URL.');
      return;
    }

    final progressNotifier = ValueNotifier<double?>(null);
    BuildContext? dialogContext;

    if (!mounted) return;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        dialogContext = ctx;
        return AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          content: ValueListenableBuilder<double?>(
            valueListenable: progressNotifier,
            builder: (_, progress, _) {
              final percent = progress != null
                  ? '${(progress * 100).clamp(0, 100).toStringAsFixed(0)}%'
                  : 'Downloading...';
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  LinearProgressIndicator(
                    value: progress,
                    color: primaryOrange,
                    backgroundColor: slate200,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Downloading ${doc['title'] ?? 'document'} ($percent)',
                    style: const TextStyle(fontSize: 13, color: slate900),
                  ),
                ],
              );
            },
          ),
        );
      },
    );

    final client = http.Client();
    try {
      final token = await _getAuthToken();
      final request = http.Request('GET', uri);
      if (token != null && token.isNotEmpty) {
        request.headers['Authorization'] = 'Bearer $token';
      }
      request.headers['Accept'] = '*/*';

      final streamed = await client
          .send(request)
          .timeout(const Duration(seconds: 30));

      if (streamed.statusCode == 404) {
        throw const HttpException('Document file not found on server (404).');
      }
      if (streamed.statusCode < 200 || streamed.statusCode >= 300) {
        throw HttpException(
          'Download failed with HTTP ${streamed.statusCode}.',
        );
      }

      final totalBytes = streamed.contentLength;
      final List<int> bytes = [];
      int received = 0;

      await for (final chunk in streamed.stream) {
        bytes.addAll(chunk);
        received += chunk.length;
        if (totalBytes != null && totalBytes > 0) {
          progressNotifier.value = received / totalBytes;
        }
      }

      if (bytes.isEmpty) {
        throw const HttpException('Downloaded file is empty.');
      }

      final docsDir = await getApplicationDocumentsDirectory();
      final targetDir = Directory('${docsDir.path}/documents');
      if (!await targetDir.exists()) {
        await targetDir.create(recursive: true);
      }

      final ext = _resolveFileExtension(
        uri,
        streamed.headers['content-type'],
      );
      final safeBase = (doc['title'] ?? 'document')
          .toString()
          .toLowerCase()
          .replaceAll(RegExp(r'[^a-z0-9]+'), '_');
      final file = File('${targetDir.path}/$safeBase$ext');
      await file.writeAsBytes(bytes, flush: true);

      if (dialogContext != null && dialogContext!.mounted) {
        Navigator.of(dialogContext!).pop();
        dialogContext = null;
      }

      final openResult = await OpenFilex.open(file.path);
      if (!mounted) return;
      if (openResult.type == ResultType.permissionDenied) {
        AppToast.error(
          context,
          'Storage or file permission denied while opening document.',
        );
      } else if (openResult.type == ResultType.noAppToOpen) {
        AppToast.info(
          context,
          'Saved to ${file.path}, but no app is available to open it.',
        );
      } else if (openResult.type == ResultType.fileNotFound) {
        AppToast.error(context, 'Saved document file could not be found.');
      } else if (openResult.type != ResultType.done) {
        AppToast.error(
          context,
          'Failed to open document: ${openResult.message}',
        );
      }
    } on SocketException {
      if (mounted) {
        AppToast.error(
          context,
          'No internet connection. Please check your network and try again.',
        );
      }
    } on TimeoutException {
      if (mounted) {
        AppToast.error(context, 'Download timed out. Please try again.');
      }
    } on FileSystemException catch (e) {
      if (mounted) {
        AppToast.error(context, 'File storage error: ${e.message}');
      }
    } on HttpException catch (e) {
      if (mounted) {
        AppToast.error(context, e.message);
      }
    } catch (e) {
      if (mounted) {
        AppToast.error(context, 'Failed to download document: $e');
      }
    } finally {
      client.close();
      progressNotifier.dispose();
      if (dialogContext != null && dialogContext!.mounted) {
        Navigator.of(dialogContext!).pop();
      }
    }
  }

  String _resolveFileExtension(Uri uri, String? contentType) {
    final path = uri.path.toLowerCase();
    for (final ext in ['.pdf', '.png', '.jpg', '.jpeg', '.webp']) {
      if (path.endsWith(ext)) return ext;
    }
    final ct = (contentType ?? '').toLowerCase();
    if (ct.contains('pdf')) return '.pdf';
    if (ct.contains('png')) return '.png';
    if (ct.contains('jpeg') || ct.contains('jpg')) return '.jpg';
    if (ct.contains('webp')) return '.webp';
    return '.pdf';
  }
}
