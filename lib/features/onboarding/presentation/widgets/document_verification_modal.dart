import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:intl_phone_field/countries.dart';

import '../../../../core/constants/api_constants.dart';
import '../../../../core/constants/app_constants.dart';
import '../../../../core/storage/local_storage.dart';
import '../../../../core/storage/secure_storage.dart';
import '../../../../services/location_service.dart';
import '../../../../services/place_autocomplete_service.dart';
import '../../../../shared/utils/app_toast.dart';
import '../../../../shared/utils/file_upload_helper.dart';

class DocumentVerificationModal extends StatefulWidget {
  final VoidCallback onVerificationComplete;
  final Future<LocationData?> Function()? locationFetcher;
  final Future<String?> Function(double lat, double lng)? reverseGeocoder;

  const DocumentVerificationModal({
    super.key,
    required this.onVerificationComplete,
    this.locationFetcher,
    this.reverseGeocoder,
  });

  static Future<void> show(
    BuildContext context, {
    required VoidCallback onVerificationComplete,
  }) {
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      useRootNavigator: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => DocumentVerificationModal(
        onVerificationComplete: onVerificationComplete,
      ),
    );
  }

  /// Formats array/JSON-array/string backend values cleanly for text inputs so
  /// empty `[]` responses leave the field blank and show its placeholder.
  static String formatListOrText(dynamic raw) {
    if (raw == null) return '';
    if (raw is List) {
      return raw
          .map((e) => e?.toString().trim() ?? '')
          .where((s) => s.isNotEmpty && s.toLowerCase() != 'null')
          .join(', ');
    }
    final text = raw.toString().trim();
    if (text.isEmpty || text == '[]' || text.toLowerCase() == 'null') {
      return '';
    }
    if (text.startsWith('[') && text.endsWith(']')) {
      try {
        final decoded = jsonDecode(text);
        if (decoded is List) {
          return formatListOrText(decoded);
        }
      } catch (_) {}
    }
    return text;
  }

  /// Extracts the most specific backend error message from a submission response.
  @visibleForTesting
  static String parseSubmissionError(int statusCode, String responseBody) {
    if (statusCode == 413) {
      return 'Uploaded file is too large for the server. Please select a smaller photo or PDF.';
    }
    String errorMsg = 'Failed to submit profile (HTTP $statusCode)';
    try {
      final errBody = jsonDecode(responseBody);
      if (errBody is Map) {
        final errs = errBody['errors'];
        if (errs is Map && errs.isNotEmpty) {
          final firstVal = errs.values.first;
          if (firstVal is List && firstVal.isNotEmpty) {
            return firstVal.first.toString();
          }
          if (firstVal != null && firstVal.toString().trim().isNotEmpty) {
            return firstVal.toString().trim();
          }
        }
        if (errBody['message'] != null &&
            errBody['message'].toString().trim().isNotEmpty) {
          return errBody['message'].toString().trim();
        }
      }
    } catch (_) {}
    return errorMsg;
  }

  static const String _draftStorageKey = 'verification_modal_draft';

  /// Returns true when Android killed the app mid-camera capture inside this
  /// modal so the host screen can reopen the modal and recover the photo.
  static Future<bool> hasPendingCameraRecovery() async {
    try {
      final raw = await LocalStorage().getString(_draftStorageKey);
      if (raw == null || raw.isEmpty) return false;
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final slot = decoded['pending_slot']?.toString().trim() ?? '';
        return slot.isNotEmpty;
      }
    } catch (_) {}
    return false;
  }

  /// Maps backend integer or string experience values (`0`, `1`, `3`, `5`, `10`,
  /// `'3-5 years'`) to the dropdown option strings used in the app.
  static String? normalizeExperienceOption(
    dynamic raw, {
    bool allowZero = true,
  }) {
    final text = formatListOrText(raw);
    if (text.isEmpty) return null;
    if (_DocumentVerificationModalState.experienceOptions.contains(text)) {
      return text;
    }
    final numVal = int.tryParse(text);
    if (numVal == null) return null;
    if (numVal <= 0) return allowZero ? 'Less than 1 year' : null;
    if (numVal <= 2) return '1-2 years';
    if (numVal <= 4) return '3-5 years';
    if (numVal <= 9) return '5-10 years';
    return '10+ years';
  }

  /// Resolves a driver's saved location across flat and nested profile payloads.
  static String extractCurrentLocation(Map<String, dynamic> data) {
    final userMap = _DocumentVerificationModalState._asMap(data['user']);
    final personalMap = _DocumentVerificationModalState._asMap(
      data['personal'],
    );
    final details = _DocumentVerificationModalState._asMap(
      data['driver_details'],
    );
    for (final candidate in [
      data['current_location'],
      details['current_location'],
      personalMap['current_location'],
      userMap['current_location'],
      data['location'],
      details['location'],
      personalMap['location'],
      data['address'],
      personalMap['address'],
      userMap['address'],
    ]) {
      final text = formatListOrText(candidate);
      if (text.isNotEmpty) return text;
    }
    return '';
  }

  @override
  State<DocumentVerificationModal> createState() =>
      _DocumentVerificationModalState();
}

class _DocumentVerificationModalState extends State<DocumentVerificationModal> {
  int _currentStep =
      1; // 1: Personal Info, 2: Driver Details, 3: Documents & Submit

  // Color Tokens
  static const Color primaryOrange = Color(0xFFFF4A1F);
  static const Color primaryOrangeLight = Color(0xFFFFF7ED);
  static const Color primaryOrangeBorder = Color(0xFFFFEDD5);

  static const Color slate900 = Color(0xFF0F172A);
  static const Color slate700 = Color(0xFF334155);
  static const Color slate600 = Color(0xFF475569);
  static const Color slate500 = Color(0xFF64748B);
  static const Color slate400 = Color(0xFF94A3B8);
  static const Color slate200 = Color(0xFFE2E8F0);
  static const Color slate100 = Color(0xFFF1F5F9);
  static const Color slate50 = Color(0xFFF8FAFC);
  static const Color successGreen = Color(0xFF059669);

  // --- Step 1: Personal Information ---
  UploadedFileInfo? _avatarFile;
  final _fullNameController = TextEditingController();
  final _phoneController = TextEditingController();
  Country _selectedCountry = countries.firstWhere(
    (c) => c.code == 'BD',
    orElse: () => countries.first,
  );
  bool _isCountryDropdownOpen = false;
  final _countrySearchController = TextEditingController();
  final _countryScrollController = ScrollController();
  final _locationController = TextEditingController();
  bool _isDetectingLocation = false;
  final FocusNode _locationFocusNode = FocusNode();
  List<PlaceSuggestion> _locationSuggestions = [];
  bool _isLoadingSuggestions = false;
  Timer? _locationDebounceTimer;

  // --- Step 2: Driver Details ---
  String? _driverMode;

  static const List<String> licenseClassOptions = [
    'Class A CDL',
    'Class B CDL',
    'Class C CDL',
    'Class D',
    'Class E',
  ];
  String? _licenseClass;

  static const List<String> experienceOptions = [
    'Less than 1 year',
    '1-2 years',
    '3-5 years',
    '5-10 years',
    '10+ years',
  ];
  String? _experienceYears;

  final _endorsementsController = TextEditingController();
  final _vehicleTypesController = TextEditingController();

  // --- Step 3: Verification Documents ---
  UploadedFileInfo? _licenseFrontFile;
  UploadedFileInfo? _licenseBackFile;
  UploadedFileInfo? _medicalCardFile;
  UploadedFileInfo? _insuranceFile;

  bool _isSubmitting = false;

  // Server profile & verification status
  bool _isLoadingProfile = true;
  bool _hasExistingServerProfile = false;
  String? _serverVerificationStatus;
  String? _serverRejectionReason;

  // Existing uploaded document URLs from server
  String? _existingAvatarUrl;
  String? _existingLicenseFrontUrl;
  String? _existingLicenseBackUrl;
  String? _existingMedicalCardUrl;
  String? _existingInsuranceUrl;

  // Inline Field Validation Errors (Inline UI validation, no toast)
  String? _fullNameError;
  String? _phoneError;
  String? _locationError;
  String? _licenseClassError;
  String? _experienceYearsError;
  String? _documentsError;
  bool _locationEditedByUser = false;

  @override
  void initState() {
    super.initState();
    _restoreDraftAndLoad();
  }

  Future<void> _restoreDraftAndLoad() async {
    await _restoreDraftAndLostPhoto();
    await _loadExistingProfileData();
  }

  Future<void> _saveDraft({String? pendingSlot}) async {
    try {
      final draft = <String, dynamic>{
        'step': _currentStep,
        'pending_slot': pendingSlot ?? '',
        'full_name': _fullNameController.text,
        'phone': _phoneController.text,
        'country_code': _selectedCountry.code,
        'location': _locationController.text,
        'driver_mode': _driverMode,
        'license_class': _licenseClass,
        'experience_years': _experienceYears,
        'endorsements': _endorsementsController.text,
        'vehicle_types': _vehicleTypesController.text,
        'avatar_path': _avatarFile?.path,
        'avatar_name': _avatarFile?.name,
        'license_front_path': _licenseFrontFile?.path,
        'license_front_name': _licenseFrontFile?.name,
        'license_back_path': _licenseBackFile?.path,
        'license_back_name': _licenseBackFile?.name,
        'medical_card_path': _medicalCardFile?.path,
        'medical_card_name': _medicalCardFile?.name,
        'insurance_path': _insuranceFile?.path,
        'insurance_name': _insuranceFile?.name,
      };
      await LocalStorage().setString(
        DocumentVerificationModal._draftStorageKey,
        jsonEncode(draft),
      );
    } catch (_) {}
  }

  Future<void> _clearDraft() async {
    try {
      await LocalStorage().remove(DocumentVerificationModal._draftStorageKey);
    } catch (_) {}
  }

  UploadedFileInfo? _restoreLocalFile(String? path, String? name) {
    if (path == null || path.isEmpty) return null;
    if (!File(path).existsSync()) return null;
    final cleanName = (name != null && name.isNotEmpty)
        ? name
        : path.split('/').last;
    return UploadedFileInfo(
      name: cleanName,
      path: path,
      isImage: !cleanName.toLowerCase().endsWith('.pdf'),
    );
  }

  Future<void> _restoreDraftAndLostPhoto() async {
    try {
      final raw = await LocalStorage().getString(
        DocumentVerificationModal._draftStorageKey,
      );
      if (raw == null || raw.isEmpty) return;
      final draft = _asMap(jsonDecode(raw));
      if (draft.isEmpty) return;

      final pendingSlot = draft['pending_slot']?.toString().trim() ?? '';
      final recovered = pendingSlot.isNotEmpty
          ? await FileUploadHelper.recoverLostImage()
          : null;

      if (!mounted) return;
      setState(() {
        final step = int.tryParse(draft['step']?.toString() ?? '');
        if (step != null && step >= 1 && step <= 3) {
          _currentStep = step;
        }
        final countryCode = draft['country_code']?.toString();
        if (countryCode != null && countryCode.isNotEmpty) {
          _selectedCountry = countries.firstWhere(
            (c) => c.code == countryCode,
            orElse: () => _selectedCountry,
          );
        }
        final fullName = draft['full_name']?.toString() ?? '';
        if (fullName.isNotEmpty) _fullNameController.text = fullName;
        final phone = draft['phone']?.toString() ?? '';
        if (phone.isNotEmpty) _phoneController.text = phone;
        final loc = draft['location']?.toString() ?? '';
        if (loc.isNotEmpty) {
          _locationController.text = loc;
          _locationEditedByUser = true;
        }
        _driverMode = draft['driver_mode']?.toString() ?? _driverMode;
        _licenseClass = draft['license_class']?.toString() ?? _licenseClass;
        _experienceYears =
            draft['experience_years']?.toString() ?? _experienceYears;
        final endorsements = draft['endorsements']?.toString() ?? '';
        if (endorsements.isNotEmpty) {
          _endorsementsController.text = endorsements;
        }
        final vehicles = draft['vehicle_types']?.toString() ?? '';
        if (vehicles.isNotEmpty) {
          _vehicleTypesController.text = vehicles;
        }

        _avatarFile = _restoreLocalFile(
          draft['avatar_path']?.toString(),
          draft['avatar_name']?.toString(),
        );
        _licenseFrontFile = _restoreLocalFile(
          draft['license_front_path']?.toString(),
          draft['license_front_name']?.toString(),
        );
        _licenseBackFile = _restoreLocalFile(
          draft['license_back_path']?.toString(),
          draft['license_back_name']?.toString(),
        );
        _medicalCardFile = _restoreLocalFile(
          draft['medical_card_path']?.toString(),
          draft['medical_card_name']?.toString(),
        );
        _insuranceFile = _restoreLocalFile(
          draft['insurance_path']?.toString(),
          draft['insurance_name']?.toString(),
        );

        if (recovered != null) {
          switch (pendingSlot) {
            case 'avatar':
              _avatarFile = recovered;
              break;
            case 'license_front':
              _licenseFrontFile = recovered;
              break;
            case 'license_back':
              _licenseBackFile = recovered;
              break;
            case 'medical_card':
              _medicalCardFile = recovered;
              break;
            case 'insurance':
              _insuranceFile = recovered;
              break;
          }
        }
      });

      if (pendingSlot.isNotEmpty) {
        await _saveDraft(pendingSlot: '');
        if (recovered != null && mounted) {
          AppToast.success(
            context,
            'Photo restored cleanly.',
            icon: Icons.check_circle_outline,
          );
        }
      }
    } catch (_) {}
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

  static Map<String, dynamic> _asMap(dynamic value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) return Map<String, dynamic>.from(value);
    return const <String, dynamic>{};
  }

  static String formatListOrText(dynamic raw) =>
      DocumentVerificationModal.formatListOrText(raw);

  static String? _nullableText(dynamic raw) {
    final s = DocumentVerificationModal.formatListOrText(raw);
    return s.isEmpty ? null : s;
  }

  void _applyProfilePayload(
    Map<String, dynamic> data, {
    bool markServerProfile = false,
  }) {
    final userMap = _asMap(data['user']);
    final personalMap = _asMap(data['personal']);
    final details = _asMap(data['driver_details']);
    final creds = _asMap(data['credentials']);

    final name =
        data['name']?.toString() ??
        data['full_name']?.toString() ??
        personalMap['name']?.toString() ??
        userMap['name']?.toString() ??
        '';
    final phone =
        (data['phone'] ??
                data['phone_number'] ??
                data['mobile'] ??
                userMap['phone'] ??
                userMap['phone_number'] ??
                personalMap['phone'] ??
                personalMap['phone_number'] ??
                details['phone'] ??
                details['phone_number'])
            ?.toString() ??
        '';
    final location = DocumentVerificationModal.extractCurrentLocation(data);
    final profilePic = _nullableText(data['profile_picture']);
    final status = _nullableText(data['verification_status']);
    final reason = _nullableText(data['rejection_reason']);

    if (!mounted) return;
    setState(() {
      if (markServerProfile) {
        _hasExistingServerProfile =
            name.isNotEmpty || creds.isNotEmpty || details.isNotEmpty;
      }
      if (name.isNotEmpty && _fullNameController.text.isEmpty) {
        _fullNameController.text = name;
      }
      if (phone.isNotEmpty &&
          (_phoneController.text.isEmpty ||
              _phoneController.text.startsWith('+') ||
              _phoneController.text.startsWith('880'))) {
        String cleaned = phone.trim();
        if (cleaned.startsWith('+880') || cleaned.startsWith('880')) {
          final bd = countries.firstWhere(
            (c) => c.code == 'BD',
            orElse: () => _selectedCountry,
          );
          _selectedCountry = bd;
          cleaned = cleaned.replaceAll(RegExp(r'^\+?880'), '');
          if (!cleaned.startsWith('0') && cleaned.length == 10) {
            cleaned = '0$cleaned';
          }
        } else if (cleaned.startsWith('+1') ||
            (cleaned.startsWith('1') && cleaned.length == 11)) {
          final us = countries.firstWhere(
            (c) => c.code == 'US',
            orElse: () => _selectedCountry,
          );
          _selectedCountry = us;
          cleaned = cleaned.replaceAll(RegExp(r'^\+?1'), '');
        } else if (cleaned.startsWith('+')) {
          cleaned = cleaned.replaceFirst(RegExp(r'^\+\d{1,4}\s*'), '');
        }
        _phoneController.text = cleaned.replaceAll(RegExp(r'[\s\-\(\)]'), '');
      }
      if (location.isNotEmpty &&
          (!_locationEditedByUser || _locationController.text.trim().isEmpty)) {
        _locationController.text = location;
      }

      if (profilePic != null) _existingAvatarUrl = profilePic;
      if (status != null) _serverVerificationStatus = status;
      if (reason != null) _serverRejectionReason = reason;

      _existingLicenseFrontUrl =
          _nullableText(creds['license_front']) ??
          _nullableText(creds['license_document']) ??
          _existingLicenseFrontUrl;
      _existingLicenseBackUrl =
          _nullableText(creds['license_back']) ??
          _nullableText(creds['license_back_document']) ??
          _existingLicenseBackUrl;
      _existingMedicalCardUrl =
          _nullableText(creds['medical_card']) ??
          _nullableText(creds['medical_card_document']) ??
          _existingMedicalCardUrl;
      _existingInsuranceUrl =
          _nullableText(creds['insurance']) ??
          _nullableText(creds['insurance_document']) ??
          _existingInsuranceUrl;

      final mode = _nullableText(details['driver_mode']);
      if (mode != null) {
        _driverMode = mode;
      }
      final license = _nullableText(details['license_class']);
      if (license != null && licenseClassOptions.contains(license)) {
        _licenseClass = license;
      }
      final exp = DocumentVerificationModal.normalizeExperienceOption(
        details['experience_years'],
        allowZero: _hasExistingServerProfile || license != null,
      );
      if (exp != null) {
        _experienceYears = exp;
      }
      final endorsements = formatListOrText(details['endorsements']);
      if (endorsements.isNotEmpty && _endorsementsController.text.isEmpty) {
        _endorsementsController.text = endorsements;
      }
      final vehicles = formatListOrText(details['vehicle_types']);
      if (vehicles.isNotEmpty && _vehicleTypesController.text.isEmpty) {
        _vehicleTypesController.text = vehicles;
      }
    });
  }

  Future<void> _loadExistingProfileData() async {
    try {
      // Hydrate cached user/profile data first so saved fields like Current
      // Location appear immediately even before the network response returns.
      final rawCached = await LocalStorage().getString(
        AppConstants.keyUserData,
      );
      if (rawCached != null && rawCached.isNotEmpty) {
        try {
          final decoded = _asMap(jsonDecode(rawCached));
          final cachedData = _asMap(decoded['data']).isNotEmpty
              ? _asMap(decoded['data'])
              : decoded;
          _applyProfilePayload(cachedData);
        } catch (_) {}
      }

      final token = await _getAuthToken();
      if (token == null || token.isEmpty) {
        if (mounted) setState(() => _isLoadingProfile = false);
        return;
      }

      final uri = Uri.parse(
        '${ApiConstants.baseUrl}${ApiConstants.driverProfile}',
      );
      final res = await http
          .get(
            uri,
            headers: {
              'Accept': 'application/json',
              'Authorization': 'Bearer $token',
            },
          )
          .timeout(const Duration(seconds: 10));

      if (res.statusCode == 200) {
        final body = _asMap(jsonDecode(res.body));
        final data = _asMap(body['data']);
        _applyProfilePayload(data, markServerProfile: true);
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _isLoadingProfile = false);
    }
  }

  @override
  void dispose() {
    _fullNameController.dispose();
    _phoneController.dispose();
    _countrySearchController.dispose();
    _countryScrollController.dispose();
    _locationDebounceTimer?.cancel();
    _locationFocusNode.dispose();
    _locationController.dispose();
    _endorsementsController.dispose();
    _vehicleTypesController.dispose();
    super.dispose();
  }

  void _nextStep() {
    setState(() {
      _fullNameError = null;
      _phoneError = null;
      _locationError = null;
      _licenseClassError = null;
      _experienceYearsError = null;
      _documentsError = null;
    });

    // Inline Validation
    if (_currentStep == 1) {
      bool hasError = false;
      if (_fullNameController.text.trim().isEmpty) {
        _fullNameError = 'Please enter your full name';
        hasError = true;
      }
      if (_phoneController.text.trim().isEmpty) {
        _phoneError = 'Please enter your phone number';
        hasError = true;
      }
      if (_locationController.text.trim().isEmpty) {
        _locationError = 'Please enter your current location';
        hasError = true;
      }
      if (hasError) {
        setState(() {});
        return;
      }
      setState(() {
        _isCountryDropdownOpen = false;
        _currentStep = 2;
      });
    } else if (_currentStep == 2) {
      bool hasError = false;
      if (_licenseClass == null || _licenseClass!.isEmpty) {
        _licenseClassError = 'Please select your license class';
        hasError = true;
      }
      if (_experienceYears == null || _experienceYears!.isEmpty) {
        _experienceYearsError = 'Please select your years of experience';
        hasError = true;
      }
      if (hasError) {
        setState(() {});
        return;
      }
      setState(() => _currentStep = 3);
    } else if (_currentStep == 3) {
      final hasFront =
          _licenseFrontFile != null ||
          (_existingLicenseFrontUrl != null &&
              _existingLicenseFrontUrl!.isNotEmpty);
      final hasBack =
          _licenseBackFile != null ||
          (_existingLicenseBackUrl != null &&
              _existingLicenseBackUrl!.isNotEmpty);
      if (!hasFront || !hasBack) {
        setState(() {
          _documentsError =
              'Driving License (Front & Back) are required for verification.';
        });
        return;
      }
      _submitAllDocuments();
    }
  }

  void _previousStep() {
    if (_currentStep > 1) {
      setState(() => _currentStep--);
    }
  }

  void _submitAllDocuments() async {
    setState(() => _isSubmitting = true);

    try {
      final token = await _getAuthToken();
      final uri = Uri.parse(
        '${ApiConstants.baseUrl}${ApiConstants.completeProfileSetup}',
      );

      final request = http.MultipartRequest('POST', uri);
      request.headers['Accept'] = 'application/json';
      if (token != null && token.isNotEmpty) {
        request.headers['Authorization'] = 'Bearer $token';
      }

      // 1. Form Fields
      request.fields['full_name'] = _fullNameController.text.trim();
      String num = _phoneController.text.trim();
      if (num.startsWith('+${_selectedCountry.dialCode}')) {
        num = num.substring(_selectedCountry.dialCode.length + 1);
      } else if (num.startsWith(_selectedCountry.dialCode)) {
        num = num.substring(_selectedCountry.dialCode.length);
      }
      request.fields['phone'] = '+${_selectedCountry.dialCode}$num';
      request.fields['current_location'] = _locationController.text.trim();
      if (_driverMode != null && _driverMode!.isNotEmpty) {
        request.fields['driver_mode'] = _driverMode!;
      }
      if (_licenseClass != null && _licenseClass!.isNotEmpty) {
        request.fields['license_class'] = _licenseClass!;
      }
      if (_experienceYears != null && _experienceYears!.isNotEmpty) {
        request.fields['experience_years'] = _experienceYears!;
      }
      if (_endorsementsController.text.trim().isNotEmpty) {
        request.fields['endorsements'] = _endorsementsController.text.trim();
      }
      if (_vehicleTypesController.text.trim().isNotEmpty) {
        request.fields['vehicle_types'] = _vehicleTypesController.text.trim();
      }

      // 2. File Uploads (handles both disk paths and Android SAF bytes fallback,
      // with explicit MIME content-type headers).
      final uploadMap = <String, UploadedFileInfo?>{
        'profile_picture': _avatarFile,
        'license_document': _licenseFrontFile,
        'license_back_document': _licenseBackFile,
        'medical_card_document': _medicalCardFile,
        'insurance_document': _insuranceFile,
      };
      for (final entry in uploadMap.entries) {
        final info = entry.value;
        if (info == null) continue;
        final part = await FileUploadHelper.toMultipartFile(entry.key, info);
        if (part != null) {
          request.files.add(part);
        }
      }

      final streamedRes = await request.send().timeout(
        const Duration(seconds: 90),
      );
      final res = await http.Response.fromStream(streamedRes);

      if (res.statusCode == 200 || res.statusCode == 201) {
        await _persistSubmittedProfileCache(res.body);
        await _clearDraft();
        if (mounted) {
          setState(() => _isSubmitting = false);
          final rootOverlay =
              Overlay.maybeOf(context, rootOverlay: true) ??
              Navigator.maybeOf(context, rootNavigator: true)?.overlay;
          Navigator.pop(context);
          widget.onVerificationComplete();
          if (rootOverlay != null && rootOverlay.mounted) {
            AppToast.success(
              rootOverlay.context,
              'Driver profile & compliance documents submitted for Admin review!',
              icon: Icons.hourglass_top_rounded,
              overlayState: rootOverlay,
            );
          }
        }
      } else {
        final errorMsg = DocumentVerificationModal.parseSubmissionError(
          res.statusCode,
          res.body,
        );

        if (mounted) {
          setState(() => _isSubmitting = false);
          AppToast.error(context, errorMsg);
        }
      }
    } on TimeoutException {
      if (mounted) {
        setState(() => _isSubmitting = false);
        AppToast.error(
          context,
          'Upload timed out. Please check your internet connection or use smaller files.',
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isSubmitting = false);
        AppToast.error(context, 'Submission error: ${e.toString()}');
      }
    }
  }

  Future<void> _persistSubmittedProfileCache(String responseBody) async {
    try {
      final existingRaw = await LocalStorage().getString(
        AppConstants.keyUserData,
      );
      final cached = (existingRaw != null && existingRaw.isNotEmpty)
          ? Map<String, dynamic>.from(_asMap(jsonDecode(existingRaw)))
          : <String, dynamic>{};

      final bodyMap = _asMap(jsonDecode(responseBody));
      final serverData = _asMap(bodyMap['data']);
      if (serverData.isNotEmpty) {
        cached.addAll(serverData);
      }

      final submittedName = _fullNameController.text.trim();
      final submittedLocation = _locationController.text.trim();
      if (submittedName.isNotEmpty) {
        cached['name'] = submittedName;
        cached['full_name'] = submittedName;
      }
      if (submittedLocation.isNotEmpty) {
        cached['current_location'] = submittedLocation;
        final details = Map<String, dynamic>.from(
          _asMap(cached['driver_details']),
        );
        details['current_location'] = submittedLocation;
        cached['driver_details'] = details;
      }
      String num = _phoneController.text.trim();
      if (num.startsWith('+${_selectedCountry.dialCode}')) {
        num = num.substring(_selectedCountry.dialCode.length + 1);
      } else if (num.startsWith(_selectedCountry.dialCode)) {
        num = num.substring(_selectedCountry.dialCode.length);
      }
      if (num.isNotEmpty) {
        cached['phone'] = '+${_selectedCountry.dialCode}$num';
      }

      await LocalStorage().setString(
        AppConstants.keyUserData,
        jsonEncode(cached),
      );
    } catch (_) {}
  }

  Future<void> _detectCurrentLocation() async {
    setState(() {
      _isDetectingLocation = true;
      _locationError = null;
    });
    try {
      final pos = await (widget.locationFetcher?.call() ??
          LocationService().getCurrentLocation());
      if (!mounted) return;

      if (pos == null) {
        AppToast.error(
          context,
          'Unable to detect GPS location. Enable location permission or enter your address.',
        );
        return;
      }

      final resolved = await (widget.reverseGeocoder?.call(
            pos.latitude,
            pos.longitude,
          ) ??
          PlaceAutocompleteService().reverseGeocode(
            pos.latitude,
            pos.longitude,
          ));
      if (!mounted) return;

      final formatted = (resolved != null && resolved.trim().isNotEmpty)
          ? resolved.trim()
          : '${pos.latitude.toStringAsFixed(5)}, ${pos.longitude.toStringAsFixed(5)}';

      setState(() {
        _locationEditedByUser = true;
        _locationController.text = formatted;
        _locationError = null;
        _locationSuggestions = [];
        _isLoadingSuggestions = false;
      });
      AppToast.success(
        context,
        'Current GPS location detected',
        icon: Icons.my_location_rounded,
      );
    } catch (_) {
      if (mounted) {
        AppToast.error(
          context,
          'Could not detect current location. Please enter your address manually.',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isDetectingLocation = false);
      }
    }
  }

  void _onLocationChanged(String query) {
    _locationEditedByUser = true;
    _locationDebounceTimer?.cancel();
    final clean = query.trim();
    if (clean.isEmpty) {
      if (_locationSuggestions.isNotEmpty || _isLoadingSuggestions) {
        setState(() {
          _locationSuggestions = [];
          _isLoadingSuggestions = false;
        });
      }
      return;
    }

    setState(() => _isLoadingSuggestions = true);

    // Call Google Maps Places API directly on typing
    _locationDebounceTimer = Timer(const Duration(milliseconds: 200), () async {
      final results = await PlaceAutocompleteService().searchPlaces(clean);
      if (mounted && clean == _locationController.text.trim()) {
        setState(() {
          _locationSuggestions = results;
          _isLoadingSuggestions = false;
        });
      }
    });
  }

  Widget _buildCountryCodeDropdown() {
    final query = _countrySearchController.text.trim().toLowerCase();
    final filtered = countries.where((c) {
      if (query.isEmpty) return true;
      return c.name.toLowerCase().contains(query) ||
          c.dialCode.contains(query) ||
          c.code.toLowerCase().contains(query);
    }).toList();

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(5.0),
        border: Border.all(color: slate200),
        boxShadow: const [
          BoxShadow(
            color: Colors.black12,
            blurRadius: 10,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Search Input Header
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: const BoxDecoration(
              border: Border(bottom: BorderSide(color: slate200, width: 0.8)),
            ),
            child: Row(
              children: [
                const Icon(Icons.search_rounded, size: 16, color: slate400),
                const SizedBox(width: 6),
                Expanded(
                  child: TextField(
                    controller: _countrySearchController,
                    onChanged: (_) => setState(() {}),
                    style: const TextStyle(color: slate900, fontSize: 12.5),
                    decoration: InputDecoration(
                      hintText: 'Search country',
                      hintStyle: const TextStyle(color: slate400, fontSize: 12),
                      isDense: true,
                      filled: true,
                      fillColor: Colors.white,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 6,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(4.0),
                        borderSide: const BorderSide(
                          color: slate200,
                          width: 1.0,
                        ),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(4.0),
                        borderSide: const BorderSide(
                          color: slate200,
                          width: 1.0,
                        ),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(4.0),
                        borderSide: const BorderSide(
                          color: primaryOrange,
                          width: 1.2,
                        ),
                      ),
                    ),
                  ),
                ),
                InkWell(
                  onTap: () => setState(() => _isCountryDropdownOpen = false),
                  child: const Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 18,
                    color: slate500,
                  ),
                ),
              ],
            ),
          ),

          // Scrollable List with light blue selection and scrollbar
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(context).size.height * 0.35,
            ),
            child: RawScrollbar(
              controller: _countryScrollController,
              thumbVisibility: true,
              thumbColor: const Color(0xFFCBD5E1),
              radius: const Radius.circular(2),
              thickness: 3.5,
              child: ListView.builder(
                controller: _countryScrollController,
                shrinkWrap: true,
                padding: const EdgeInsets.all(4),
                itemCount: filtered.length,
                itemBuilder: (context, index) {
                  final item = filtered[index];
                  final isSelected = item.code == _selectedCountry.code;

                  return InkWell(
                    onTap: () {
                      setState(() {
                        _selectedCountry = item;
                        _isCountryDropdownOpen = false;
                      });
                    },
                    borderRadius: BorderRadius.circular(4.0),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      margin: const EdgeInsets.symmetric(vertical: 1),
                      decoration: BoxDecoration(
                        color: isSelected
                            ? const Color(0xFFEBF5FF)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(4.0),
                      ),
                      child: Row(
                        children: [
                          Text(item.flag, style: const TextStyle(fontSize: 16)),
                          const SizedBox(width: 8),
                          SizedBox(
                            width: 48,
                            child: Text(
                              '+${item.dialCode}',
                              style: const TextStyle(
                                color: slate900,
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              item.name,
                              style: TextStyle(
                                color: isSelected ? slate900 : slate700,
                                fontSize: 12.5,
                                fontWeight: isSelected
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _pickForSlot({
    required String slot,
    required String title,
    required void Function(UploadedFileInfo file) onPicked,
  }) async {
    await _saveDraft(pendingSlot: slot);
    if (!mounted) return;
    final file = await FileUploadHelper.pickFileOrPhoto(
      context,
      title: title,
    );
    await _saveDraft(pendingSlot: '');
    if (file != null && mounted) {
      setState(() => onPicked(file));
      await _saveDraft(pendingSlot: '');
    }
  }

  Future<void> _pickProfilePhoto() async {
    await _pickForSlot(
      slot: 'avatar',
      title: 'Upload Profile Photo',
      onPicked: (file) => _avatarFile = file,
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: Container(
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          boxShadow: [
            BoxShadow(
              color: Colors.black12,
              blurRadius: 20,
              offset: Offset(0, -4),
            ),
          ],
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 10),
              // Drag Handle Pill
              Container(
                width: 44,
                height: 4.5,
                decoration: BoxDecoration(
                  color: const Color(0xFFCBD5E1),
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
              const SizedBox(height: 14),

              // 3-Step Horizontal Stepper (Personal Info -> Driver Details -> Documents & Submit)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20.0),
                child: _buildStepper(),
              ),
              const SizedBox(height: 12),
              const Divider(color: slate200, height: 1),
              if (_isLoadingProfile)
                const LinearProgressIndicator(
                  color: primaryOrange,
                  backgroundColor: primaryOrangeLight,
                  minHeight: 2.5,
                ),
              if (_serverVerificationStatus == 'under_review')
                Container(
                  margin: const EdgeInsets.fromLTRB(20, 10, 20, 0),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFEF3C7),
                    borderRadius: BorderRadius.circular(5),
                    border: Border.all(color: const Color(0xFFFDE68A)),
                  ),
                  child: const Row(
                    children: [
                      Icon(
                        Icons.hourglass_top_rounded,
                        color: Color(0xFFD97706),
                        size: 16,
                      ),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Your compliance profile is currently under review by Admin. You may update details and re-submit.',
                          style: TextStyle(
                            color: Color(0xFF92400E),
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              if (_serverVerificationStatus == 'rejected')
                Container(
                  margin: const EdgeInsets.fromLTRB(20, 10, 20, 0),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFEE2E2),
                    borderRadius: BorderRadius.circular(5),
                    border: Border.all(color: const Color(0xFFFECACA)),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.error_outline_rounded,
                        color: Color(0xFFDC2626),
                        size: 16,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Verification rejected: ${_serverRejectionReason ?? "Please check and re-submit valid documents."}',
                          style: const TextStyle(
                            color: Color(0xFF991B1B),
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

              // Dynamic Step Form Body (Responsive Scrollable without restrictive height limits)
              Flexible(
                child: SingleChildScrollView(
                  physics: const ClampingScrollPhysics(),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20.0,
                    vertical: 14.0,
                  ),
                  child: _buildCurrentStepContent(),
                ),
              ),

              // Footer Action Bar (without top border line)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20.0,
                  vertical: 14.0,
                ),
                child: _buildFooterButtons(),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // --- Responsive Horizontal Stepper (no text truncation on any screen width) ---
  Widget _buildStepper() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompact = constraints.maxWidth < 420;
        if (isCompact) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _buildCompactStepperItem(
                  step: 1,
                  title: 'Personal Info',
                  hasLeftConnector: false,
                  hasRightConnector: true,
                  leftDone: false,
                  rightDone: _currentStep > 1,
                ),
              ),
              Expanded(
                child: _buildCompactStepperItem(
                  step: 2,
                  title: 'Driver Details',
                  hasLeftConnector: true,
                  hasRightConnector: true,
                  leftDone: _currentStep > 1,
                  rightDone: _currentStep > 2,
                ),
              ),
              Expanded(
                child: _buildCompactStepperItem(
                  step: 3,
                  title: 'Documents',
                  hasLeftConnector: true,
                  hasRightConnector: false,
                  leftDone: _currentStep > 2,
                  rightDone: false,
                ),
              ),
            ],
          );
        }

        return Row(
          children: [
            Flexible(child: _buildStepperItem(step: 1, title: 'Personal Info')),
            _buildStepperConnector(isDone: _currentStep > 1),
            Flexible(child: _buildStepperItem(step: 2, title: 'Driver Details')),
            _buildStepperConnector(isDone: _currentStep > 2),
            Flexible(child: _buildStepperItem(step: 3, title: 'Documents')),
          ],
        );
      },
    );
  }

  Widget _buildStepCircle({
    required int step,
    required bool isDone,
    required bool isActive,
  }) {
    return Container(
      width: 22,
      height: 22,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: isDone
            ? successGreen
            : isActive
            ? primaryOrange
            : Colors.white,
        border: Border.all(
          color: isDone
              ? successGreen
              : isActive
              ? primaryOrange
              : slate400,
          width: 1.4,
        ),
      ),
      child: Center(
        child: isDone
            ? const Icon(Icons.check_rounded, color: Colors.white, size: 13)
            : Text(
                '$step',
                style: TextStyle(
                  color: isActive ? Colors.white : slate500,
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                ),
              ),
      ),
    );
  }

  Widget _buildCompactStepperItem({
    required int step,
    required String title,
    required bool hasLeftConnector,
    required bool hasRightConnector,
    required bool leftDone,
    required bool rightDone,
  }) {
    final isDone = _currentStep > step;
    final isActive = _currentStep == step;
    final canJump = step <= _currentStep || _hasExistingServerProfile;

    return InkWell(
      onTap: canJump
          ? () => setState(() {
                _isCountryDropdownOpen = false;
                _currentStep = step;
              })
          : null,
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Container(
                    height: 1.5,
                    color: hasLeftConnector
                        ? (leftDone ? successGreen : slate200)
                        : Colors.transparent,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: _buildStepCircle(
                    step: step,
                    isDone: isDone,
                    isActive: isActive,
                  ),
                ),
                Expanded(
                  child: Container(
                    height: 1.5,
                    color: hasRightConnector
                        ? (rightDone ? successGreen : slate200)
                        : Colors.transparent,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                title,
                textAlign: TextAlign.center,
                softWrap: true,
                style: TextStyle(
                  color: isActive
                      ? primaryOrange
                      : isDone
                      ? slate700
                      : slate400,
                  fontSize: 11,
                  fontWeight: isActive || isDone
                      ? FontWeight.bold
                      : FontWeight.w500,
                  height: 1.25,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStepperItem({required int step, required String title}) {
    final isDone = _currentStep > step;
    final isActive = _currentStep == step;
    final canJump = step <= _currentStep || _hasExistingServerProfile;

    return InkWell(
      onTap: canJump
          ? () => setState(() {
                _isCountryDropdownOpen = false;
                _currentStep = step;
              })
          : null,
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2, horizontal: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildStepCircle(step: step, isDone: isDone, isActive: isActive),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                title,
                softWrap: true,
                style: TextStyle(
                  color: isActive
                      ? primaryOrange
                      : isDone
                      ? slate700
                      : slate400,
                  fontSize: 11.5,
                  fontWeight: isActive || isDone
                      ? FontWeight.bold
                      : FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStepperConnector({required bool isDone}) {
    return Expanded(
      child: Container(
        height: 1.5,
        margin: const EdgeInsets.symmetric(horizontal: 6),
        color: isDone ? successGreen : slate200,
      ),
    );
  }

  // --- Current Step Selector ---
  Widget _buildCurrentStepContent() {
    switch (_currentStep) {
      case 1:
        return _buildStep1Personal();
      case 2:
        return _buildStep2Experience();
      case 3:
        return _buildStep3Documents();
      default:
        return const SizedBox.shrink();
    }
  }

  // =========================================================================
  // STEP 1: Personal Information
  // =========================================================================
  Widget _buildStep1Personal() {
    return Column(
      key: const ValueKey(1),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Section Header
        _buildStepHeader(
          icon: Icons.person_outline,
          title: 'Personal Information',
          subtitle:
              'Provide your basic contact information and profile details.',
        ),
        const SizedBox(height: 16),

        // Profile Image Section (matches user screenshot)
        _buildFieldLabel(label: 'Profile Image'),
        const SizedBox(height: 8),
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            // Avatar with camera badge
            GestureDetector(
              onTap: _pickProfilePhoto,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Container(
                    width: 68,
                    height: 68,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: slate100,
                      border: Border.all(color: slate200, width: 1.5),
                    ),
                    child: ClipOval(
                      child: _avatarFile != null && _avatarFile!.path != null
                          ? Image.file(
                              File(_avatarFile!.path!),
                              width: 68,
                              height: 68,
                              fit: BoxFit.cover,
                            )
                          : (_existingAvatarUrl != null &&
                                _existingAvatarUrl!.isNotEmpty)
                          ? Image.network(
                              _existingAvatarUrl!,
                              width: 68,
                              height: 68,
                              fit: BoxFit.cover,
                              errorBuilder: (context, error, stackTrace) =>
                                  const Center(
                                    child: Icon(
                                      Icons.person_rounded,
                                      size: 36,
                                      color: slate400,
                                    ),
                                  ),
                            )
                          : const Center(
                              child: Icon(
                                Icons.person_rounded,
                                size: 36,
                                color: slate400,
                              ),
                            ),
                    ),
                  ),
                  Positioned(
                    bottom: 0,
                    right: 0,
                    child: Container(
                      width: 24,
                      height: 24,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Colors.white,
                        border: Border.all(color: slate200, width: 1.5),
                        boxShadow: const [
                          BoxShadow(
                            color: Colors.black12,
                            blurRadius: 4,
                            offset: Offset(0, 1),
                          ),
                        ],
                      ),
                      child: const Center(
                        child: Icon(
                          Icons.camera_alt_rounded,
                          size: 12,
                          color: slate700,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // Vertical divider
            Container(
              width: 1,
              height: 48,
              margin: const EdgeInsets.symmetric(horizontal: 16),
              color: slate200,
            ),

            // Upload Photo Button & Subtitle
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                OutlinedButton.icon(
                  onPressed: _pickProfilePhoto,
                  icon: const Icon(
                    Icons.file_upload_outlined,
                    size: 15,
                    color: slate700,
                  ),
                  label: Text(
                    (_avatarFile != null ||
                            (_existingAvatarUrl != null &&
                                _existingAvatarUrl!.isNotEmpty))
                        ? 'Change Photo'
                        : 'Upload Photo',
                    style: const TextStyle(
                      color: slate900,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  style: OutlinedButton.styleFrom(
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    side: const BorderSide(color: slate200, width: 1),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(5.0),
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    backgroundColor: Colors.white,
                    elevation: 0,
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  'JPG, PNG (Max 5MB)',
                  style: TextStyle(
                    color: slate400,
                    fontSize: 10,
                    fontWeight: FontWeight.w400,
                  ),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 16),

        // Full Name Field
        _buildFieldLabel(label: 'Full Name', isRequired: true),
        const SizedBox(height: 5),
        _buildTextField(
          controller: _fullNameController,
          hintText: 'Enter your full name',
          errorText: _fullNameError,
          keyboardType: TextInputType.name,
          onChanged: (val) {
            if (_fullNameError != null) setState(() => _fullNameError = null);
          },
        ),
        const SizedBox(height: 14),

        // Phone Number Field with Country Code Dropdown (powered by intl_phone_field dataset)
        _buildFieldLabel(label: 'Phone Number', isRequired: true),
        const SizedBox(height: 5),
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            // Standalone Country Code Box (matching previous UI design)
            InkWell(
              onTap: () {
                setState(
                  () => _isCountryDropdownOpen = !_isCountryDropdownOpen,
                );
              },
              borderRadius: BorderRadius.circular(5.0),
              child: Container(
                height: 42,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(5.0),
                  border: Border.all(
                    color: _phoneError != null
                        ? const Color(0xFFDC2626)
                        : (_isCountryDropdownOpen ? primaryOrange : slate200),
                    width: (_phoneError != null || _isCountryDropdownOpen)
                        ? 1.4
                        : 1.0,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _selectedCountry.flag,
                      style: const TextStyle(fontSize: 16),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '+${_selectedCountry.dialCode}',
                      style: const TextStyle(
                        color: slate900,
                        fontSize: 12.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(width: 4),
                    Icon(
                      _isCountryDropdownOpen
                          ? Icons.keyboard_arrow_up_rounded
                          : Icons.keyboard_arrow_down_rounded,
                      size: 16,
                      color: slate500,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 8),

            // Standalone Phone Number Input Box
            Expanded(
              child: SizedBox(
                height: 42,
                child: TextFormField(
                  controller: _phoneController,
                  keyboardType: TextInputType.phone,
                  onChanged: (val) {
                    if (_phoneError != null) setState(() => _phoneError = null);
                  },
                  style: const TextStyle(
                    color: slate900,
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                  decoration: InputDecoration(
                    hintText: 'Enter phone number',
                    hintStyle: const TextStyle(color: slate400, fontSize: 12.5),
                    filled: true,
                    fillColor: Colors.white,
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 11,
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(5.0),
                      borderSide: BorderSide(
                        color: _phoneError != null
                            ? const Color(0xFFDC2626)
                            : slate200,
                        width: _phoneError != null ? 1.2 : 1.0,
                      ),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(5.0),
                      borderSide: BorderSide(
                        color: _phoneError != null
                            ? const Color(0xFFDC2626)
                            : primaryOrange,
                        width: 1.4,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        if (_phoneError != null) ...[
          const SizedBox(height: 4),
          Text(
            _phoneError!,
            style: const TextStyle(
              color: Color(0xFFDC2626),
              fontSize: 11,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],

        // Country Code Dropdown Menu (Preview matching previous sleek UI)
        if (_isCountryDropdownOpen) ...[
          const SizedBox(height: 6),
          _buildCountryCodeDropdown(),
        ],
        const SizedBox(height: 14),

        // Current Location with Google Map Action
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: _buildFieldLabel(
                label: 'Current Location',
                isRequired: true,
              ),
            ),
            const SizedBox(width: 8),
            InkWell(
              onTap: _isDetectingLocation ? null : _detectCurrentLocation,
              borderRadius: BorderRadius.circular(5.0),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_isDetectingLocation)
                    const SizedBox(
                      width: 10,
                      height: 10,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.5,
                        color: primaryOrange,
                      ),
                    )
                  else
                    const Icon(
                      Icons.location_on,
                      size: 12,
                      color: primaryOrange,
                    ),
                  const SizedBox(width: 3),
                  const Text(
                    'Google Map',
                    style: TextStyle(
                      color: primaryOrange,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 5),
        _buildTextField(
          controller: _locationController,
          focusNode: _locationFocusNode,
          errorText: _locationError,
          onChanged: (val) {
            if (_locationError != null) setState(() => _locationError = null);
            _onLocationChanged(val);
          },
          hintText: 'Search city, state, country or address...',
          prefixIcon: const Icon(
            Icons.location_on_outlined,
            size: 16,
            color: slate400,
          ),
          suffixIcon: _isLoadingSuggestions
              ? const Padding(
                  padding: EdgeInsets.all(12),
                  child: SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: primaryOrange,
                    ),
                  ),
                )
              : _locationController.text.isNotEmpty
              ? IconButton(
                  icon: const Icon(
                    Icons.clear_rounded,
                    size: 16,
                    color: slate400,
                  ),
                  onPressed: () {
                    setState(() {
                      _locationController.clear();
                      _locationSuggestions = [];
                      _isLoadingSuggestions = false;
                    });
                  },
                )
              : null,
          keyboardType: TextInputType.streetAddress,
        ),
        if (_locationSuggestions.isNotEmpty) ...[
          const SizedBox(height: 6),
          _buildLocationSuggestionsDropdown(),
        ],
      ],
    );
  }

  Widget _buildLocationSuggestionsDropdown() {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(6.0),
        border: Border.all(color: slate200, width: 1.0),
        boxShadow: const [
          BoxShadow(
            color: Color(0x14000000),
            blurRadius: 10,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Google Places Header
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: const BoxDecoration(
              color: Color(0xFFF8FAFC),
              borderRadius: BorderRadius.vertical(top: Radius.circular(5.0)),
              border: Border(bottom: BorderSide(color: slate200, width: 0.8)),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.travel_explore_rounded,
                  size: 14,
                  color: primaryOrange,
                ),
                const SizedBox(width: 6),
                const Text(
                  'Google Maps Suggestions',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: slate600,
                    letterSpacing: -0.1,
                  ),
                ),
                const Spacer(),
                GestureDetector(
                  onTap: () {
                    setState(() {
                      _locationSuggestions = [];
                    });
                  },
                  child: const Icon(
                    Icons.close_rounded,
                    size: 14,
                    color: slate400,
                  ),
                ),
              ],
            ),
          ),
          // Suggestions List
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(context).size.height * 0.35,
            ),
            child: ListView.separated(
              shrinkWrap: true,
              padding: EdgeInsets.zero,
              itemCount: _locationSuggestions.length,
              separatorBuilder: (context, index) =>
                  const Divider(height: 1, color: Color(0xFFF1F5F9)),
              itemBuilder: (context, index) {
                final place = _locationSuggestions[index];
                return InkWell(
                  onTap: () {
                    setState(() {
                      _locationController.text = place.fullAddress;
                      _locationSuggestions = [];
                      _isLoadingSuggestions = false;
                    });
                    _locationFocusNode.unfocus();
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8.5,
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Container(
                          width: 26,
                          height: 26,
                          decoration: BoxDecoration(
                            color: const Color(0xFFFFF1EB),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: const Center(
                            child: Icon(
                              Icons.location_on_rounded,
                              size: 15,
                              color: primaryOrange,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                place.mainText,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: slate900,
                                  letterSpacing: -0.1,
                                ),
                              ),
                              if (place.secondaryText.isNotEmpty) ...[
                                const SizedBox(height: 1.5),
                                Text(
                                  place.secondaryText,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w400,
                                    color: slate500,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(width: 6),
                        const Icon(
                          Icons.arrow_outward_rounded,
                          size: 13,
                          color: slate400,
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  // =========================================================================
  // STEP 2: Driver Experience & License Details
  // =========================================================================
  Widget _buildStep2Experience() {
    return Column(
      key: const ValueKey(2),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Section Header
        _buildStepHeader(
          icon: Icons.local_shipping_outlined,
          title: 'Driver Experience & License Details',
          subtitle:
              'Specify your driving qualifications, CDL class, and experience.',
        ),
        const SizedBox(height: 16),

        // License Class Dropdown (matches user screenshot)
        _buildFieldLabel(label: 'License Class', isRequired: true),
        const SizedBox(height: 5),
        _CustomMinimalDropdown(
          value: _licenseClass,
          hint: 'Select license class',
          items: licenseClassOptions,
          errorText: _licenseClassError,
          onChanged: (val) {
            setState(() {
              _licenseClass = val;
              _licenseClassError = null;
            });
          },
        ),
        const SizedBox(height: 14),

        // Years of Driving Experience Dropdown
        _buildFieldLabel(
          label: 'Years of Driving Experience',
          isRequired: true,
        ),
        const SizedBox(height: 5),
        _CustomMinimalDropdown(
          value: _experienceYears,
          hint: 'Select years',
          items: experienceOptions,
          errorText: _experienceYearsError,
          onChanged: (val) {
            setState(() {
              _experienceYears = val;
              _experienceYearsError = null;
            });
          },
        ),
        const SizedBox(height: 14),

        // Endorsements (Optional)
        _buildFieldLabel(label: 'Endorsements (Optional)'),
        const SizedBox(height: 5),
        _buildTextField(
          controller: _endorsementsController,
          hintText: 'e.g. Tanker (N), HazMat (H), Doubles (T)',
        ),
        const SizedBox(height: 14),

        // Vehicle Types Experienced With (Optional)
        _buildFieldLabel(label: 'Vehicle Types Experienced With (Optional)'),
        const SizedBox(height: 5),
        _buildTextField(
          controller: _vehicleTypesController,
          hintText: 'e.g. Semi-trailer, Flatbed, Box truck',
        ),
      ],
    );
  }

  // =========================================================================
  // STEP 3: Upload Verification Documents
  // =========================================================================
  Widget _buildStep3Documents() {
    return Column(
      key: const ValueKey(3),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Section Header
        _buildStepHeader(
          icon: Icons.file_present_outlined,
          title: 'Upload Verification Documents',
          subtitle: 'Please upload the required documents below. Make sure all documents are clear, readable and not expired.',
        ),
        if (_documentsError != null) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFFFEF2F2),
              borderRadius: BorderRadius.circular(5.0),
              border: Border.all(color: const Color(0xFFFECACA)),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.error_outline_rounded,
                  size: 16,
                  color: Color(0xFFDC2626),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _documentsError!,
                    style: const TextStyle(
                      color: Color(0xFFDC2626),
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 16),

        // Document Cards Grid (2x2 on mobile)
        Row(
          children: [
            Expanded(
              child: _buildDocumentUploadCard(
                title: 'Driving License (Front)',
                subtitle: 'Upload front side of license',
                icon: Icons.badge_outlined,
                iconColor: primaryOrange,
                iconBg: primaryOrangeLight,
                isRequired: true,
                file: _licenseFrontFile,
                existingUrl: _existingLicenseFrontUrl,
                uploadSubtitle: 'JPG, PNG or PDF',
                onPick: () => _pickForSlot(
                  slot: 'license_front',
                  title: 'Upload License Front Side',
                  onPicked: (f) {
                    _licenseFrontFile = f;
                    if (_licenseBackFile != null ||
                        _existingLicenseBackUrl != null) {
                      _documentsError = null;
                    }
                  },
                ),
                onRemove: () => setState(() => _licenseFrontFile = null),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _buildDocumentUploadCard(
                title: 'Driving License (Back)',
                subtitle: 'Upload back side of license',
                icon: Icons.badge_outlined,
                iconColor: primaryOrange,
                iconBg: primaryOrangeLight,
                isRequired: true,
                file: _licenseBackFile,
                existingUrl: _existingLicenseBackUrl,
                uploadSubtitle: 'JPG, PNG or PDF',
                onPick: () => _pickForSlot(
                  slot: 'license_back',
                  title: 'Upload License Back Side',
                  onPicked: (f) {
                    _licenseBackFile = f;
                    if (_licenseFrontFile != null ||
                        _existingLicenseFrontUrl != null) {
                      _documentsError = null;
                    }
                  },
                ),
                onRemove: () => setState(() => _licenseBackFile = null),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),

        Row(
          children: [
            Expanded(
              child: _buildDocumentUploadCard(
                title: 'Medical Certificate',
                subtitle: 'DOT medical card if available',
                icon: Icons.medical_services_outlined,
                iconColor: const Color(0xFF2563EB),
                iconBg: const Color(0xFFEFF6FF),
                badge: 'Optional',
                file: _medicalCardFile,
                existingUrl: _existingMedicalCardUrl,
                uploadSubtitle: 'DOT Card / PDF',
                onPick: () => _pickForSlot(
                  slot: 'medical_card',
                  title: 'Upload Medical Certificate',
                  onPicked: (f) => _medicalCardFile = f,
                ),
                onRemove: () => setState(() => _medicalCardFile = null),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _buildDocumentUploadCard(
                title: 'Insurance Document',
                subtitle: 'Insurance policy coverage',
                icon: Icons.shield_outlined,
                iconColor: const Color(0xFF2563EB),
                iconBg: const Color(0xFFEFF6FF),
                badge: 'Optional',
                file: _insuranceFile,
                existingUrl: _existingInsuranceUrl,
                uploadSubtitle: 'Insurance PDF',
                onPick: () => _pickForSlot(
                  slot: 'insurance',
                  title: 'Upload Insurance Document',
                  onPicked: (f) => _insuranceFile = f,
                ),
                onRemove: () => setState(() => _insuranceFile = null),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),

        // Informational Blue Note (matches web exactly)
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: const Color(0xFFEFF6FF),
            borderRadius: BorderRadius.circular(5.0),
            border: Border.all(color: const Color(0xFFBFDBFE)),
          ),
          child: const Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.info_outline, size: 16, color: Color(0xFF2563EB)),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Driving license (front and back) is required. Medical certificate and insurance document are optional and can also be uploaded later in your profile settings.',
                  style: TextStyle(
                    color: Color(0xFF1E40AF),
                    fontSize: 11,
                    height: 1.35,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // --- Document Upload Card with 5px radius and clean dashed dropzone ---
  Widget _buildDocumentUploadCard({
    required String title,
    required String subtitle,
    required IconData icon,
    required Color iconColor,
    required Color iconBg,
    bool isRequired = false,
    String? badge,
    required UploadedFileInfo? file,
    String? existingUrl,
    required String uploadSubtitle,
    required VoidCallback onPick,
    required VoidCallback onRemove,
  }) {
    final hasFile = file != null;
    final hasExisting = existingUrl != null && existingUrl.isNotEmpty;

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(4.0),
        border: Border.all(
          color: (hasFile || hasExisting)
              ? successGreen.withValues(alpha: 0.6)
              : slate200,
          width: 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Card Header
          Row(
            children: [
              Container(
                width: 24,
                height: 24,
                decoration: BoxDecoration(
                  color: iconBg,
                  borderRadius: BorderRadius.circular(5.0),
                ),
                child: Center(child: Icon(icon, size: 13, color: iconColor)),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            title,
                            style: const TextStyle(
                              color: slate900,
                              fontSize: 10.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        if (isRequired)
                          const Text(
                            ' *',
                            style: TextStyle(
                              color: primaryOrange,
                              fontSize: 10.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                      ],
                    ),
                    if (badge != null) ...[
                      const SizedBox(height: 2),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 0.5,
                        ),
                        decoration: BoxDecoration(
                          color: slate100,
                          borderRadius: BorderRadius.circular(3),
                        ),
                        child: Text(
                          badge,
                          style: const TextStyle(
                            color: slate500,
                            fontSize: 8,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),

          // Upload Box or Preview
          if (hasFile)
            Container(
              height: 72,
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: const Color(0xFFF0FDF4),
                borderRadius: BorderRadius.circular(5.0),
                border: Border.all(color: const Color(0xFFBBF7D0)),
              ),
              child: Stack(
                children: [
                  Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(
                          Icons.check_circle_rounded,
                          size: 22,
                          color: successGreen,
                        ),
                        const SizedBox(height: 3),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14.0),
                          child: Text(
                            file.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: slate900,
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Positioned(
                    top: 0,
                    right: 0,
                    child: InkWell(
                      onTap: onRemove,
                      child: Container(
                        padding: const EdgeInsets.all(3),
                        decoration: const BoxDecoration(
                          color: slate700,
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.close_rounded,
                          size: 10,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            )
          else if (hasExisting)
            Container(
              height: 72,
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: const Color(0xFFF0FDF4),
                borderRadius: BorderRadius.circular(5.0),
                border: Border.all(color: const Color(0xFF86EFAC)),
              ),
              child: Stack(
                children: [
                  Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(
                          Icons.verified_rounded,
                          size: 20,
                          color: successGreen,
                        ),
                        const SizedBox(height: 2),
                        const Text(
                          'Uploaded on Server',
                          style: TextStyle(
                            color: successGreen,
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10.0),
                          child: Text(
                            existingUrl.split('/').last,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: slate600,
                              fontSize: 8.5,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Positioned(
                    top: 0,
                    right: 0,
                    child: InkWell(
                      onTap: onPick,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: primaryOrange,
                          borderRadius: BorderRadius.circular(3),
                        ),
                        child: const Text(
                          'Replace',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 8,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            )
          else
            GestureDetector(
              onTap: onPick,
              child: CustomPaint(
                painter: _DashedBorderPainter(
                  color: slate400.withValues(alpha: 0.6),
                  strokeWidth: 1.2,
                  radius: 5.0,
                ),
                child: Container(
                  height: 72,
                  width: double.infinity,
                  decoration: BoxDecoration(
                    color: slate50,
                    borderRadius: BorderRadius.circular(5.0),
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(
                        Icons.cloud_upload_outlined,
                        size: 18,
                        color: slate400,
                      ),
                      const SizedBox(height: 3),
                      const Text(
                        'Upload File',
                        style: TextStyle(
                          color: slate700,
                          fontSize: 10.5,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        uploadSubtitle,
                        style: const TextStyle(color: slate400, fontSize: 8.5),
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

  // --- Step Header Block (matches web style) ---
  Widget _buildStepHeader({
    required IconData icon,
    required String title,
    required String subtitle,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: primaryOrangeLight,
            borderRadius: BorderRadius.circular(5.0),
            border: Border.all(color: primaryOrangeBorder),
          ),
          child: Center(child: Icon(icon, size: 18, color: primaryOrange)),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  color: slate900,
                  fontSize: 14.5,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: const TextStyle(color: slate500, fontSize: 11),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // --- Reusable Input Label with Red Asterisk ---
  Widget _buildFieldLabel({required String label, bool isRequired = false}) {
    return RichText(
      text: TextSpan(
        text: label,
        style: const TextStyle(
          color: slate700,
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
        children: [
          if (isRequired)
            const TextSpan(
              text: ' *',
              style: TextStyle(
                color: primaryOrange,
                fontSize: 12,
                fontWeight: FontWeight.bold,
              ),
            ),
        ],
      ),
    );
  }

  // --- Minimal TextField with 5px radius & inline error support ---
  Widget _buildTextField({
    required TextEditingController controller,
    required String hintText,
    String? errorText,
    Widget? prefixIcon,
    Widget? suffixIcon,
    ValueChanged<String>? onChanged,
    FocusNode? focusNode,
    TextInputType keyboardType = TextInputType.text,
  }) {
    return TextFormField(
      controller: controller,
      focusNode: focusNode,
      onChanged: onChanged,
      keyboardType: keyboardType,
      style: const TextStyle(
        color: slate900,
        fontSize: 13,
        fontWeight: FontWeight.w500,
      ),
      decoration: InputDecoration(
        hintText: hintText,
        hintStyle: const TextStyle(color: slate400, fontSize: 12.5),
        errorText: errorText,
        errorStyle: const TextStyle(
          color: Color(0xFFDC2626),
          fontSize: 11,
          fontWeight: FontWeight.w500,
        ),
        filled: true,
        fillColor: Colors.white,
        prefixIcon: prefixIcon,
        suffixIcon: suffixIcon,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 11,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(5.0),
          borderSide: BorderSide(
            color: errorText != null ? const Color(0xFFDC2626) : slate200,
            width: 1,
          ),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(5.0),
          borderSide: const BorderSide(color: Color(0xFFDC2626), width: 1.2),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(5.0),
          borderSide: const BorderSide(color: Color(0xFFDC2626), width: 1.4),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(5.0),
          borderSide: const BorderSide(color: primaryOrange, width: 1.4),
        ),
      ),
    );
  }

  // --- Footer Buttons (5px radius) ---
  Widget _buildFooterButtons() {
    return Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        if (_currentStep > 1) ...[
          SizedBox(
            height: 38,
            child: TextButton(
              onPressed: _previousStep,
              style: TextButton.styleFrom(
                backgroundColor: const Color(0xFFF1F5F9),
                foregroundColor: slate700,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(5.0),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 16),
              ),
              child: const Text(
                'Back',
                style: TextStyle(
                  color: slate700,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
        ],
        if (_currentStep == 1) ...[
          SizedBox(
            height: 38,
            child: TextButton(
              onPressed: () => Navigator.pop(context),
              style: TextButton.styleFrom(
                backgroundColor: const Color(0xFFF1F5F9),
                foregroundColor: slate600,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(5.0),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 16),
              ),
              child: const Text(
                'Cancel',
                style: TextStyle(
                  color: slate600,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
        ],
        SizedBox(
          height: 38,
          child: ElevatedButton(
            onPressed: _isSubmitting ? null : _nextStep,
            style: ElevatedButton.styleFrom(
              minimumSize: const Size(0, 38),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              backgroundColor: primaryOrange,
              foregroundColor: Colors.white,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(5.0),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 18),
            ),
            child: _isSubmitting
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      color: Colors.white,
                      strokeWidth: 2,
                    ),
                  )
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _currentStep < 3 ? 'Next' : 'Submit for Verification',
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      if (_currentStep < 3) ...[
                        const SizedBox(width: 4),
                        const Icon(Icons.arrow_forward_rounded, size: 14),
                      ],
                    ],
                  ),
          ),
        ),
      ],
    );
  }
}

// --- Custom Painter for Minimal Dashed Box (5px radius) ---
class _DashedBorderPainter extends CustomPainter {
  final Color color;
  final double strokeWidth;
  final double radius;

  _DashedBorderPainter({
    required this.color,
    this.strokeWidth = 1.0,
    this.radius = 5.0,
  });

  @override
  void paint(Canvas canvas, Size size) {
    const double dash = 4.0;
    const double gap = 3.0;

    final paint = Paint()
      ..color = color
      ..strokeWidth = strokeWidth
      ..style = PaintingStyle.stroke;

    final rrect = RRect.fromRectAndRadius(
      Rect.fromLTWH(
        strokeWidth / 2,
        strokeWidth / 2,
        size.width - strokeWidth,
        size.height - strokeWidth,
      ),
      Radius.circular(radius),
    );
    final path = Path()..addRRect(rrect);

    for (final metric in path.computeMetrics()) {
      double distance = 0.0;
      while (distance < metric.length) {
        final length = (distance + dash < metric.length)
            ? dash
            : metric.length - distance;
        canvas.drawPath(metric.extractPath(distance, distance + length), paint);
        distance += dash + gap;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DashedBorderPainter oldDelegate) {
    return oldDelegate.color != color ||
        oldDelegate.strokeWidth != strokeWidth ||
        oldDelegate.radius != radius;
  }
}

// =============================================================================
// Helper Models & Minimal Dropdown Widget (Matching Web / Design Aesthetic)
// =============================================================================

class _CustomMinimalDropdown extends StatefulWidget {
  final String? value;
  final String hint;
  final List<String> items;
  final ValueChanged<String> onChanged;
  final String? errorText;

  const _CustomMinimalDropdown({
    required this.value,
    required this.hint,
    required this.items,
    required this.onChanged,
    this.errorText,
  });

  @override
  State<_CustomMinimalDropdown> createState() => _CustomMinimalDropdownState();
}

class _CustomMinimalDropdownState extends State<_CustomMinimalDropdown> {
  bool _isOpen = false;
  final ScrollController _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const Color slate900 = Color(0xFF0F172A);
    const Color slate700 = Color(0xFF334155);
    const Color slate500 = Color(0xFF64748B);
    const Color slate400 = Color(0xFF94A3B8);
    const Color slate200 = Color(0xFFE2E8F0);
    const Color softBlue = Color(0xFFEBF5FF);

    if (!_isOpen) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            onTap: () => setState(() => _isOpen = true),
            borderRadius: BorderRadius.circular(5.0),
            child: Container(
              height: 42,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(5.0),
                border: Border.all(
                  color: widget.errorText != null
                      ? const Color(0xFFDC2626)
                      : slate200,
                  width: widget.errorText != null ? 1.2 : 1.0,
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      widget.value ?? widget.hint,
                      style: TextStyle(
                        color: widget.value != null ? slate900 : slate400,
                        fontSize: 12.5,
                        fontWeight: widget.value != null
                            ? FontWeight.w500
                            : FontWeight.normal,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 18,
                    color: slate500,
                  ),
                ],
              ),
            ),
          ),
          if (widget.errorText != null) ...[
            const SizedBox(height: 4),
            Text(
              widget.errorText!,
              style: const TextStyle(
                color: Color(0xFFDC2626),
                fontSize: 11,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ],
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(5.0),
        border: Border.all(color: slate200),
        boxShadow: const [
          BoxShadow(color: Colors.black12, blurRadius: 8, offset: Offset(0, 3)),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Top row (showing hint and chevron down, exactly matching screenshot)
          InkWell(
            onTap: () => setState(() => _isOpen = false),
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(5.0),
            ),
            child: Container(
              height: 42,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: const BoxDecoration(
                border: Border(bottom: BorderSide(color: slate200, width: 0.8)),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      widget.hint,
                      style: const TextStyle(color: slate400, fontSize: 12.5),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 18,
                    color: slate500,
                  ),
                ],
              ),
            ),
          ),

          // Scrollable dropdown options with soft-blue highlight and sleek scrollbar
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(context).size.height * 0.35,
            ),
            child: RawScrollbar(
              controller: _scrollController,
              thumbVisibility: true,
              thumbColor: const Color(0xFFCBD5E1),
              radius: const Radius.circular(2),
              thickness: 3.5,
              child: ListView.builder(
                controller: _scrollController,
                shrinkWrap: true,
                padding: const EdgeInsets.all(4),
                itemCount: widget.items.length,
                itemBuilder: (context, index) {
                  final item = widget.items[index];
                  final isSelected = item == widget.value;

                  return InkWell(
                    onTap: () {
                      widget.onChanged(item);
                      setState(() => _isOpen = false);
                    },
                    borderRadius: BorderRadius.circular(4.0),
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8.5,
                      ),
                      margin: const EdgeInsets.symmetric(vertical: 1),
                      decoration: BoxDecoration(
                        color: isSelected ? softBlue : Colors.transparent,
                        borderRadius: BorderRadius.circular(4.0),
                      ),
                      child: Text(
                        item,
                        style: TextStyle(
                          color: isSelected ? slate900 : slate700,
                          fontSize: 12.5,
                          fontWeight: isSelected
                              ? FontWeight.w600
                              : FontWeight.w500,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}
