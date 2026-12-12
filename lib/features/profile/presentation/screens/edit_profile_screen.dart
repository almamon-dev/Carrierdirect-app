import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:country_picker/country_picker.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../../../../app/theme/app_colors.dart';
import '../../../../core/constants/api_constants.dart';
import '../../../../core/constants/app_constants.dart';
import '../../../../core/storage/local_storage.dart';
import '../../../../core/storage/secure_storage.dart';
import '../../../../shared/utils/app_toast.dart';
import '../../../../shared/utils/file_upload_helper.dart';
import '../../../onboarding/presentation/widgets/document_verification_modal.dart';

class EditProfileScreen extends StatefulWidget {
  final String? initialName;
  final String? initialPhone;
  final String? initialEmail;
  final String? initialAddress;
  final String? initialCdlNumber;
  final String? initialDotMedNumber;
  final String? initialInsuranceNumber;
  final String? initialEmergencyContact;

  const EditProfileScreen({
    super.key,
    this.initialName,
    this.initialPhone,
    this.initialEmail,
    this.initialAddress,
    this.initialCdlNumber,
    this.initialDotMedNumber,
    this.initialInsuranceNumber,
    this.initialEmergencyContact,
  });

  @override
  State<EditProfileScreen> createState() => _EditProfileScreenState();
}

class _EditProfileScreenState extends State<EditProfileScreen>
    with SingleTickerProviderStateMixin {
  final _formKey = GlobalKey<FormState>();

  // Controllers
  late final TextEditingController _nameController;
  late final TextEditingController _phoneController;
  late final TextEditingController _emailController;
  late final TextEditingController _addressController;
  late final TextEditingController _endorsementsController;
  late final TextEditingController _vehicleTypesController;

  static const List<String> _licenseClassOptions = [
    'Class A CDL',
    'Class B CDL',
    'Class C CDL',
    'Class D',
    'Class E',
  ];
  static const List<String> _experienceOptions = [
    'Less than 1 year',
    '1-2 years',
    '3-5 years',
    '5-10 years',
    '10+ years',
  ];

  String? _licenseClass;
  String? _experienceYears;
  String _selectedCountryFlag = '🇺🇸';
  String _selectedCountryCode = '+1';
  bool _isSaving = false;
  bool _isLoadingProfile = true;
  late final AnimationController _skeletonController;
  String? _existingLicenseFrontUrl;
  String? _existingLicenseBackUrl;
  String? _existingMedicalCardUrl;
  String? _existingInsuranceUrl;
  String? _profilePictureUrl;
  String _driverCode = '';
  bool _isVerified = false;
  String _verificationLabel = 'Driver Profile';
  UploadedFileInfo? _avatarFile;
  UploadedFileInfo? _licenseFrontFile;
  UploadedFileInfo? _licenseBackFile;
  UploadedFileInfo? _medicalCardFile;
  UploadedFileInfo? _insuranceFile;

  static const Color primaryColor = AppColors.primary;
  static const Color lightBg = AppColors.background;
  static const Color inputBg = Colors.white;
  static const Color inputBorder = AppColors.border;
  static const Color textLabel = AppColors.textPrimary;
  static const Color textMuted = AppColors.textSecondary;
  static const Color textMain = AppColors.textPrimary;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.initialName ?? '');
    _phoneController = TextEditingController();
    _applyPhoneInitialValue(widget.initialPhone ?? '');
    _emailController = TextEditingController(text: widget.initialEmail ?? '');
    _addressController = TextEditingController(
      text: widget.initialAddress ?? '',
    );
    _endorsementsController = TextEditingController();
    _vehicleTypesController = TextEditingController();
    _skeletonController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1000),
    )..repeat(reverse: true);

    _prefillFromLoggedInProfile();
  }

  void _applyPhoneInitialValue(String rawPhone) {
    String phone = rawPhone.trim().replaceAll(RegExp(r'[\s\-\(\)]'), '');
    if (phone.isEmpty) {
      _phoneController.text = '';
      return;
    }

    final digitsOnly = phone.startsWith('+') ? phone.substring(1) : phone;
    const preferredIsoByDialCode = <String, String>{
      '1': 'US',
      '44': 'GB',
      '880': 'BD',
      '353': 'IE',
      '91': 'IN',
    };
    final allCountries = CountryService().getAll()
      ..sort((a, b) => b.phoneCode.length.compareTo(a.phoneCode.length));

    for (final country in allCountries) {
      if (digitsOnly.startsWith(country.phoneCode) &&
          digitsOnly.length > country.phoneCode.length + 4) {
        final preferredIso = preferredIsoByDialCode[country.phoneCode];
        final resolved = preferredIso != null
            ? allCountries.firstWhere(
                (c) => c.countryCode == preferredIso,
                orElse: () => country,
              )
            : country;
        _selectedCountryCode = '+${resolved.phoneCode}';
        _selectedCountryFlag = resolved.flagEmoji;
        String local = digitsOnly.substring(resolved.phoneCode.length);
        if (resolved.phoneCode == '880' &&
            !local.startsWith('0') &&
            local.length == 10) {
          local = '0$local';
        }
        _phoneController.text = local;
        return;
      }
    }

    _phoneController.text = digitsOnly;
  }

  Future<void> _prefillFromLoggedInProfile() async {
    try {
      final rawUser = await LocalStorage().getString(AppConstants.keyUserData);
      if (rawUser != null && rawUser.isNotEmpty) {
        final decoded = jsonDecode(rawUser);
        if (decoded is Map<String, dynamic> && mounted) {
          setState(() {
            if (_nameController.text.isEmpty && decoded['name'] != null) {
              _nameController.text = decoded['name'].toString();
            }
            if (_emailController.text.isEmpty && decoded['email'] != null) {
              _emailController.text = decoded['email'].toString();
            }
            if (_phoneController.text.isEmpty && decoded['phone'] != null) {
              _applyPhoneInitialValue(decoded['phone'].toString());
            }
            if ((_profilePictureUrl == null || _profilePictureUrl!.isEmpty) &&
                decoded['profile_picture'] != null) {
              _profilePictureUrl = decoded['profile_picture'].toString();
            }
            if (_driverCode.isEmpty &&
                (decoded['driver_code'] ?? decoded['id']) != null) {
              _driverCode = (decoded['driver_code'] ?? decoded['id']).toString();
            }
            _isVerified =
                decoded['is_verified'] == true || decoded['is_verified'] == 1;
            if (_isVerified) _verificationLabel = 'Verified Driver';
          });
        }
      }

      final token =
          await SecureStorage().read(AppConstants.keyAuthToken) ??
          await LocalStorage().getString(AppConstants.keyAuthToken);
      if (token == null || token.isEmpty) return;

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
          .timeout(const Duration(seconds: 8));

      if (res.statusCode == 200 && mounted) {
        final body = jsonDecode(res.body);
        final data = body is Map<String, dynamic> && body['data'] is Map
            ? Map<String, dynamic>.from(body['data'] as Map)
            : <String, dynamic>{};
        final details = data['driver_details'] is Map
            ? Map<String, dynamic>.from(data['driver_details'] as Map)
            : <String, dynamic>{};
        final creds = data['credentials'] is Map
            ? Map<String, dynamic>.from(data['credentials'] as Map)
            : <String, dynamic>{};
        final personal = data['personal'] is Map
            ? Map<String, dynamic>.from(data['personal'] as Map)
            : <String, dynamic>{};

        setState(() {
          final name =
              (data['name'] ?? data['full_name'] ?? '').toString().trim();
          if (_nameController.text.isEmpty && name.isNotEmpty) {
            _nameController.text = name;
          }
          final email = (data['email'] ?? '').toString().trim();
          if (_emailController.text.isEmpty && email.isNotEmpty) {
            _emailController.text = email;
          }
          final phone =
              (data['phone'] ??
                      data['phone_number'] ??
                      personal['phone'] ??
                      details['phone'] ??
                      '')
                  .toString()
                  .trim();
          if (phone.isNotEmpty) {
            _applyPhoneInitialValue(phone);
          }
          final address = DocumentVerificationModal.extractCurrentLocation(data);
          if (_addressController.text.isEmpty && address.isNotEmpty) {
            _addressController.text = address;
          }
          final licenseClass = DocumentVerificationModal.formatListOrText(
            details['license_class'],
          );
          if (licenseClass.isNotEmpty &&
              _licenseClassOptions.contains(licenseClass)) {
            _licenseClass = licenseClass;
          }
          final exp = DocumentVerificationModal.normalizeExperienceOption(
            details['experience_years'],
            allowZero: licenseClass.isNotEmpty || _isVerified,
          );
          if (exp != null) {
            _experienceYears = exp;
          }
          final endorsements = DocumentVerificationModal.formatListOrText(
            details['endorsements'],
          );
          if (_endorsementsController.text.isEmpty && endorsements.isNotEmpty) {
            _endorsementsController.text = endorsements;
          }
          final vehicles = DocumentVerificationModal.formatListOrText(
            details['vehicle_types'],
          );
          if (_vehicleTypesController.text.isEmpty && vehicles.isNotEmpty) {
            _vehicleTypesController.text = vehicles;
          }

          String? nullableUrl(dynamic raw) {
            final s = DocumentVerificationModal.formatListOrText(raw);
            return s.isEmpty ? null : s;
          }

          _existingLicenseFrontUrl =
              nullableUrl(creds['license_front']) ??
              nullableUrl(creds['license_document']);
          _existingLicenseBackUrl =
              nullableUrl(creds['license_back']) ??
              nullableUrl(creds['license_back_document']);
          _existingMedicalCardUrl =
              nullableUrl(creds['medical_card']) ??
              nullableUrl(creds['medical_card_document']);
          _existingInsuranceUrl =
              nullableUrl(creds['insurance']) ??
              nullableUrl(creds['insurance_document']);

          final pic = (data['profile_picture'] ?? '').toString().trim();
          if (pic.isNotEmpty) _profilePictureUrl = pic;
          final code =
              (data['driver_code'] ?? details['driver_code'] ?? data['id'] ?? '')
                  .toString()
                  .trim();
          if (code.isNotEmpty) _driverCode = code;
          final verification = data['verification'] is Map
              ? Map<String, dynamic>.from(data['verification'] as Map)
              : <String, dynamic>{};
          final vStatus =
              (verification['status'] ?? data['verification_status'] ?? '')
                  .toString()
                  .toLowerCase();
          _isVerified =
              data['is_verified'] == true ||
              data['is_verified'] == 1 ||
              vStatus == 'verified' ||
              vStatus == 'approved';
          _verificationLabel = _isVerified
              ? 'Verified Driver'
              : (vStatus == 'under_review'
                  ? 'Under Review'
                  : 'Verification Pending');
        });
      }
    } catch (_) {
    } finally {
      _skeletonController.stop();
      if (mounted) {
        setState(() => _isLoadingProfile = false);
      }
    }
  }

  @override
  void dispose() {
    _skeletonController.dispose();
    _nameController.dispose();
    _phoneController.dispose();
    _emailController.dispose();
    _addressController.dispose();
    _endorsementsController.dispose();
    _vehicleTypesController.dispose();
    super.dispose();
  }

  Future<void> _saveProfile() async {
    if (_isSaving) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;

    setState(() => _isSaving = true);
    try {
      final token =
          await SecureStorage().read(AppConstants.keyAuthToken) ??
          await LocalStorage().getString(AppConstants.keyAuthToken);
      if (token == null || token.isEmpty) {
        if (!mounted) return;
        AppToast.error(context, 'Session expired. Please log in again.');
        return;
      }

      final name = _nameController.text.trim();
      final address = _addressController.text.trim();
      final dialDigits = _selectedCountryCode.replaceAll('+', '');
      String phoneDigits = _phoneController.text.trim().replaceAll(
        RegExp(r'[\s\-\(\)]'),
        '',
      );
      if (phoneDigits.startsWith('+$dialDigits')) {
        phoneDigits = phoneDigits.substring(dialDigits.length + 1);
      } else if (phoneDigits.startsWith(dialDigits) &&
          phoneDigits.length > dialDigits.length + 4) {
        phoneDigits = phoneDigits.substring(dialDigits.length);
      }
      final fullPhone = phoneDigits.isEmpty ? '' : '+$dialDigits$phoneDigits';

      final fields = <String, String>{
        'full_name': name,
        if (fullPhone.isNotEmpty) 'phone': fullPhone,
        if (address.isNotEmpty) 'current_location': address,
        if (_licenseClass != null && _licenseClass!.isNotEmpty)
          'license_class': _licenseClass!,
        if (_experienceYears != null && _experienceYears!.isNotEmpty)
          'experience_years': _experienceYears!,
        if (_endorsementsController.text.trim().isNotEmpty)
          'endorsements': _endorsementsController.text.trim(),
        if (_vehicleTypesController.text.trim().isNotEmpty)
          'vehicle_types': _vehicleTypesController.text.trim(),
      };

      // The backend exposes POST /driver/profile/setup as the only profile
      // write endpoint (PUT/PATCH /driver/profile return 405).
      final request = http.MultipartRequest(
        'POST',
        Uri.parse('${ApiConstants.baseUrl}${ApiConstants.completeProfileSetup}'),
      );
      request.headers.addAll({
        'Accept': 'application/json',
        'Authorization': 'Bearer $token',
      });
      request.fields.addAll(fields);

      final uploads = <String, UploadedFileInfo?>{
        'profile_picture': _avatarFile,
        'license_document': _licenseFrontFile,
        'license_back_document': _licenseBackFile,
        'medical_card_document': _medicalCardFile,
        'insurance_document': _insuranceFile,
      };
      for (final entry in uploads.entries) {
        final info = entry.value;
        if (info == null) continue;
        final part = await FileUploadHelper.toMultipartFile(entry.key, info);
        if (part != null) request.files.add(part);
      }

      final streamed = await request.send().timeout(
        const Duration(seconds: 90),
      );
      final res = await http.Response.fromStream(streamed);
      if (!mounted) return;

      if (res.statusCode == 200 || res.statusCode == 201) {
        await _updateCachedUser(fields, res.body);
        if (!mounted) return;
        AppToast.success(context, 'Profile updated successfully');
        Navigator.of(context).pop(true);
        return;
      }

      if (res.statusCode == 401) {
        AppToast.error(context, 'Session expired. Please log in again.');
        return;
      }

      String message = 'Could not update profile. Please try again.';
      try {
        final body = jsonDecode(res.body);
        if (body is Map) {
          final errors = body['errors'];
          if (errors is Map && errors.isNotEmpty) {
            final first = errors.values.first;
            message = first is List && first.isNotEmpty
                ? first.first.toString()
                : first.toString();
          } else if (body['message'] != null) {
            message = body['message'].toString();
          }
        }
      } catch (_) {}
      AppToast.error(context, message);
    } on TimeoutException {
      if (mounted) {
        AppToast.error(context, 'Request timed out. Check your connection.');
      }
    } catch (_) {
      if (mounted) {
        AppToast.error(context, 'Could not update profile. Please try again.');
      }
    } finally {
      if (mounted) {
        setState(() => _isSaving = false);
      }
    }
  }

  Future<void> _updateCachedUser(
    Map<String, String> fields,
    String responseBody,
  ) async {
    try {
      final raw = await LocalStorage().getString(AppConstants.keyUserData);
      final cached = <String, dynamic>{};
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) cached.addAll(Map<String, dynamic>.from(decoded));
      }
      try {
        final body = jsonDecode(responseBody);
        if (body is Map && body['data'] is Map) {
          cached.addAll(Map<String, dynamic>.from(body['data'] as Map));
        }
      } catch (_) {}
      final name = fields['full_name'];
      if (name != null && name.isNotEmpty) {
        cached['name'] = name;
        cached['full_name'] = name;
      }
      for (final key in ['phone', 'email', 'current_location']) {
        final value = fields[key];
        if (value != null && value.isNotEmpty) cached[key] = value;
      }
      await LocalStorage().setString(
        AppConstants.keyUserData,
        jsonEncode(cached),
      );
    } catch (_) {}
  }

  // Official Country Picker Bottom Sheet Modal
  void _openCountryPickerModal(BuildContext context) {
    showCountryPicker(
      context: context,
      showPhoneCode: true,
      countryListTheme: CountryListThemeData(
        bottomSheetHeight: MediaQuery.of(context).size.height * 0.80,
        backgroundColor: Colors.white,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        textStyle: const TextStyle(color: textMain, fontSize: 14),
        searchTextStyle: const TextStyle(color: textMain, fontSize: 14),
        inputDecoration: InputDecoration(
          hintText: 'Search country name or code...',
          hintStyle: const TextStyle(color: textMuted, fontSize: 13),
          prefixIcon: const Icon(
            Icons.search_rounded,
            color: textMuted,
            size: 20,
          ),
          filled: true,
          fillColor: const Color(0xFFF0F2F5),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 14,
            vertical: 12,
          ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: inputBorder),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: inputBorder),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: primaryColor, width: 1.5),
          ),
        ),
      ),
      onSelect: (Country country) {
        setState(() {
          _selectedCountryFlag = country.flagEmoji;
          _selectedCountryCode = '+${country.phoneCode}';
        });
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: lightBg,
      body: SafeArea(
        child: Column(
          children: [
            // Top App Bar
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: 16.0,
                vertical: 12.0,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      GestureDetector(
                        onTap: () {
                          if (Navigator.of(context).canPop()) {
                            Navigator.of(context).pop();
                          }
                        },
                        child: const Padding(
                          padding: EdgeInsets.only(right: 14.0),
                          child: Icon(
                            Icons.arrow_back,
                            size: 22,
                            color: Color(0xFF0F172A),
                          ),
                        ),
                      ),
                      const Text(
                        'Edit Profile',
                        style: TextStyle(
                          color: Color(0xFF0F172A),
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.3,
                        ),
                      ),
                    ],
                  ),
                  GestureDetector(
                    onTap: (_isSaving || _isLoadingProfile) ? null : _saveProfile,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: (_isSaving || _isLoadingProfile)
                            ? primaryColor.withValues(alpha: 0.6)
                            : primaryColor,
                        borderRadius: BorderRadius.circular(6.0),
                        boxShadow: [
                          BoxShadow(
                            color: primaryColor.withValues(alpha: 0.25),
                            blurRadius: 4,
                            offset: const Offset(0, 2),
                          ),
                        ],
                      ),
                      child: _isSaving
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Text(
                              'Save',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                    ),
                  ),
                ],
              ),
            ),

            // Form Body or Loading Skeleton
            Expanded(
              child: _isLoadingProfile
                  ? _buildLoadingSkeleton()
                  : SingleChildScrollView(
                physics: const BouncingScrollPhysics(),
                padding: const EdgeInsets.symmetric(
                  horizontal: 16.0,
                  vertical: 8.0,
                ),
                child: Form(
                  key: _formKey,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Avatar Editor with Camera Button and Verified Driver Header
                      Center(
                        child: Column(
                          children: [
                            Stack(
                              children: [
                                Container(
                                  width: 86,
                                  height: 86,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: primaryColor.withValues(alpha: 0.12),
                                    border: Border.all(
                                      color: primaryColor,
                                      width: 2.5,
                                    ),
                                  ),
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(43),
                                    child: _buildAvatarImage(),
                                  ),
                                ),
                                // Camera Edit Button
                                Positioned(
                                  bottom: 0,
                                  right: 0,
                                  child: GestureDetector(
                                    onTap: () async {
                                      final file =
                                          await FileUploadHelper.pickFileOrPhoto(
                                            context,
                                            title: 'Update Profile Photo',
                                          );
                                      if (file != null && context.mounted) {
                                        setState(() => _avatarFile = file);
                                        AppToast.success(
                                          context,
                                          'Photo selected (${file.name}). Tap Save to upload.',
                                        );
                                      }
                                    },
                                    child: Container(
                                      padding: const EdgeInsets.all(6),
                                      decoration: BoxDecoration(
                                        color: primaryColor,
                                        shape: BoxShape.circle,
                                        border: Border.all(
                                          color: Colors.white,
                                          width: 2,
                                        ),
                                      ),
                                      child: const Icon(
                                        Icons.camera_alt_rounded,
                                        size: 14,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Text(
                                  _nameController.text.trim().isNotEmpty
                                      ? _nameController.text.trim()
                                      : 'Driver',
                                  style: const TextStyle(
                                    color: textMain,
                                    fontSize: 16,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                if (_isVerified) ...[
                                  const SizedBox(width: 5),
                                  const Icon(
                                    Icons.verified_rounded,
                                    color: Color(0xFF0284C7),
                                    size: 18,
                                  ),
                                ],
                              ],
                            ),
                            const SizedBox(height: 3),
                            Text(
                              _driverCode.isNotEmpty
                                  ? 'CarrierDirect ID: #DRV-$_driverCode • $_verificationLabel'
                                  : _verificationLabel,
                              style: const TextStyle(
                                color: textMuted,
                                fontSize: 11.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 20),

                      // Section 1: Personal Details
                      const Text(
                        'Personal Information',
                        style: TextStyle(
                          color: textMain,
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 14),

                      _buildCustomInputField(
                        label: 'Full Name',
                        hintText: 'Enter your full name',
                        controller: _nameController,
                        icon: Icons.person_outline_rounded,
                      ),
                      const SizedBox(height: 16),

                      // Phone Number with Country Code Picker
                      _buildPhoneFieldWithPicker(context),
                      const SizedBox(height: 16),

                      _buildCustomInputField(
                        label: 'Email Address',
                        hintText: 'Registered email',
                        controller: _emailController,
                        icon: Icons.email_outlined,
                        keyboardType: TextInputType.emailAddress,
                        enabled: false,
                        isRequired: false,
                        suffixIcon: const Icon(
                          Icons.lock_outline_rounded,
                          size: 17,
                          color: textMuted,
                        ),
                      ),
                      const SizedBox(height: 16),

                      _buildCustomInputField(
                        label: 'Current Location',
                        hintText: 'Enter base address',
                        controller: _addressController,
                        icon: Icons.location_on_outlined,
                      ),
                      const SizedBox(height: 26),

                      // Section 2: Driver Details & Qualifications (matches verification Step 2)
                      const Text(
                        'Driver Details & Qualifications',
                        style: TextStyle(
                          color: textMain,
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 14),

                      _buildDropdownField(
                        label: 'License Class',
                        value: _licenseClass,
                        hint: 'Select license class (optional)',
                        options: _licenseClassOptions,
                        icon: Icons.badge_outlined,
                        onChanged: (v) => setState(() => _licenseClass = v),
                      ),
                      const SizedBox(height: 16),

                      _buildDropdownField(
                        label: 'Years of Experience',
                        value: _experienceYears,
                        hint: 'Select experience (optional)',
                        options: _experienceOptions,
                        icon: Icons.work_history_outlined,
                        onChanged: (v) => setState(() => _experienceYears = v),
                      ),
                      const SizedBox(height: 16),

                      _buildCustomInputField(
                        label: 'Endorsements',
                        hintText: 'e.g. Tanker (N), HazMat (H), Doubles/Triples',
                        controller: _endorsementsController,
                        icon: Icons.verified_outlined,
                        isRequired: false,
                      ),
                      const SizedBox(height: 16),

                      _buildCustomInputField(
                        label: 'Vehicle Types',
                        hintText: 'e.g. Semi-trailer, Box truck, Flatbed',
                        controller: _vehicleTypesController,
                        icon: Icons.local_shipping_outlined,
                        isRequired: false,
                      ),
                      const SizedBox(height: 26),

                      // Section 3: Compliance Documents (matches verification Step 3)
                      const Text(
                        'Compliance Documents',
                        style: TextStyle(
                          color: textMain,
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 8),

                      _buildDocumentUploadCard(
                        title: 'Driving License (Front)',
                        subtitle: 'Photo license front (JPG, PNG, PDF)',
                        icon: Icons.badge_outlined,
                        file: _licenseFrontFile,
                        existingUrl: _existingLicenseFrontUrl,
                        onPick: () async {
                          final f = await FileUploadHelper.pickFileOrPhoto(
                            context,
                            title: 'Upload License Front Side',
                          );
                          if (f != null && mounted) {
                            setState(() => _licenseFrontFile = f);
                          }
                        },
                        onRemove: () => setState(() => _licenseFrontFile = null),
                      ),
                      const SizedBox(height: 7),
                      _buildDocumentUploadCard(
                        title: 'Driving License (Back)',
                        subtitle: 'License back with barcode (JPG, PNG, PDF)',
                        icon: Icons.badge_outlined,
                        file: _licenseBackFile,
                        existingUrl: _existingLicenseBackUrl,
                        onPick: () async {
                          final f = await FileUploadHelper.pickFileOrPhoto(
                            context,
                            title: 'Upload License Back Side',
                          );
                          if (f != null && mounted) {
                            setState(() => _licenseBackFile = f);
                          }
                        },
                        onRemove: () => setState(() => _licenseBackFile = null),
                      ),
                      const SizedBox(height: 7),
                      _buildDocumentUploadCard(
                        title: 'Medical Certificate',
                        subtitle: 'DOT Medical Examiner card (JPG, PNG, PDF)',
                        badge: 'Optional',
                        icon: Icons.medical_services_outlined,
                        file: _medicalCardFile,
                        existingUrl: _existingMedicalCardUrl,
                        onPick: () async {
                          final f = await FileUploadHelper.pickFileOrPhoto(
                            context,
                            title: 'Upload Medical Certificate',
                          );
                          if (f != null && mounted) {
                            setState(() => _medicalCardFile = f);
                          }
                        },
                        onRemove: () => setState(() => _medicalCardFile = null),
                      ),
                      const SizedBox(height: 7),
                      _buildDocumentUploadCard(
                        title: 'Insurance Document',
                        subtitle: 'Carrier liability policy (JPG, PNG, PDF)',
                        badge: 'Optional',
                        icon: Icons.shield_outlined,
                        file: _insuranceFile,
                        existingUrl: _existingInsuranceUrl,
                        onPick: () async {
                          final f = await FileUploadHelper.pickFileOrPhoto(
                            context,
                            title: 'Upload Insurance Document',
                          );
                          if (f != null && mounted) {
                            setState(() => _insuranceFile = f);
                          }
                        },
                        onRemove: () => setState(() => _insuranceFile = null),
                      ),
                      const SizedBox(height: 20),

                      // Bottom Save Button
                      SizedBox(
                        width: double.infinity,
                        height: 42,
                        child: ElevatedButton(
                          onPressed: _isSaving ? null : _saveProfile,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: primaryColor,
                            foregroundColor: Colors.white,
                            elevation: 0.5,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                          child: _isSaving
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Text(
                                  'Save Changes',
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                        ),
                      ),
                      const SizedBox(height: 24),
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

  Widget _buildSkeletonBox({
    required double height,
    double width = double.infinity,
    double radius = 12,
  }) {
    return AnimatedBuilder(
      animation: _skeletonController,
      builder: (context, _) {
        final color = Color.lerp(
          const Color(0xFFE2E8F0),
          const Color(0xFFF1F5F9),
          _skeletonController.value,
        )!;
        return Container(
          width: width,
          height: height,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(radius),
          ),
        );
      },
    );
  }

  Widget _buildLoadingSkeleton() {
    return SingleChildScrollView(
      physics: const NeverScrollableScrollPhysics(),
      padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 12.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: Column(
              children: [
                _buildSkeletonBox(height: 86, width: 86, radius: 43),
                const SizedBox(height: 12),
                _buildSkeletonBox(height: 18, width: 150, radius: 6),
                const SizedBox(height: 8),
                _buildSkeletonBox(height: 12, width: 210, radius: 6),
              ],
            ),
          ),
          const SizedBox(height: 24),
          _buildSkeletonBox(height: 16, width: 160, radius: 6),
          const SizedBox(height: 14),
          for (int i = 0; i < 4; i++) ...[
            _buildSkeletonBox(height: 12, width: 110, radius: 4),
            const SizedBox(height: 8),
            _buildSkeletonBox(height: 50, radius: 12),
            const SizedBox(height: 16),
          ],
          const SizedBox(height: 10),
          _buildSkeletonBox(height: 16, width: 190, radius: 6),
          const SizedBox(height: 14),
          for (int i = 0; i < 3; i++) ...[
            _buildSkeletonBox(height: 74, radius: 12),
            const SizedBox(height: 10),
          ],
        ],
      ),
    );
  }

  Widget _buildAvatarImage() {
    if (_avatarFile?.bytes != null) {
      return Image.memory(_avatarFile!.bytes!, fit: BoxFit.cover);
    }
    if (_avatarFile?.path != null && File(_avatarFile!.path!).existsSync()) {
      return Image.file(File(_avatarFile!.path!), fit: BoxFit.cover);
    }
    if (_profilePictureUrl != null && _profilePictureUrl!.isNotEmpty) {
      return Image.network(
        _profilePictureUrl!,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => const Center(
          child: Icon(Icons.person_rounded, size: 50, color: primaryColor),
        ),
      );
    }
    return const Center(
      child: Icon(Icons.person_rounded, size: 50, color: primaryColor),
    );
  }

  Widget _buildDropdownField({
    required String label,
    required String? value,
    required String hint,
    required List<String> options,
    required IconData icon,
    required ValueChanged<String?> onChanged,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: textLabel,
          ),
        ),
        const SizedBox(height: 8),
        DropdownButtonFormField<String>(
          initialValue: (value != null && options.contains(value)) ? value : null,
          isExpanded: true,
          decoration: InputDecoration(
            hintText: hint,
            hintStyle: const TextStyle(color: textMuted, fontSize: 13.5),
            filled: true,
            fillColor: inputBg,
            prefixIcon: Icon(icon, color: primaryColor, size: 18),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 14,
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: const BorderSide(color: inputBorder, width: 1),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: const BorderSide(color: primaryColor, width: 1.5),
            ),
          ),
          items: options
              .map(
                (o) => DropdownMenuItem<String>(
                  value: o,
                  child: Text(
                    o,
                    style: const TextStyle(fontSize: 14, color: textMain),
                  ),
                ),
              )
              .toList(),
          onChanged: onChanged,
        ),
      ],
    );
  }

  Widget _buildDocumentUploadCard({
    required String title,
    required String subtitle,
    String? badge,
    required IconData icon,
    required UploadedFileInfo? file,
    required String? existingUrl,
    required VoidCallback onPick,
    required VoidCallback onRemove,
  }) {
    final hasFile = file != null;
    final hasExisting = existingUrl != null && existingUrl.isNotEmpty;
    final isReady = hasFile || hasExisting;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isReady ? const Color(0xFF86EFAC) : inputBorder,
          width: 1,
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0A0F172A),
            blurRadius: 4,
            offset: Offset(0, 1),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: isReady
                  ? const Color(0xFFECFDF5)
                  : primaryColor.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(
              isReady ? Icons.verified_rounded : icon,
              size: 17,
              color: isReady ? const Color(0xFF059669) : primaryColor,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 5,
                  runSpacing: 2,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        color: textMain,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (badge != null)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF1F5F9),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          badge,
                          style: const TextStyle(
                            color: textMuted,
                            fontSize: 9.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 1),
                if (hasFile)
                  Text(
                    'Selected: ${file.name} (Tap Save)',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Color(0xFF059669),
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  )
                else if (hasExisting)
                  const Text(
                    'Uploaded on Server',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Color(0xFF059669),
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  )
                else
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: textMuted,
                      fontSize: 11,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (hasFile)
            IconButton(
              onPressed: onRemove,
              tooltip: 'Remove selected file',
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(),
              icon: const Icon(Icons.close_rounded, size: 17, color: textMuted),
            )
          else
            OutlinedButton(
              onPressed: onPick,
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                side: BorderSide(
                  color: hasExisting ? primaryColor : inputBorder,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(6),
                ),
              ),
              child: Text(
                hasExisting ? 'Replace' : 'Upload',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: hasExisting ? primaryColor : textMain,
                ),
              ),
            ),
        ],
      ),
    );
  }

  // Input Field with white card fill and light border
  Widget _buildCustomInputField({
    required String label,
    required String hintText,
    required TextEditingController controller,
    required IconData icon,
    Widget? suffixIcon,
    TextInputType keyboardType = TextInputType.text,
    bool isRequired = true,
    bool enabled = true,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: textLabel,
          ),
        ),
        const SizedBox(height: 8),
        TextFormField(
          controller: controller,
          enabled: enabled,
          readOnly: !enabled,
          keyboardType: keyboardType,
          style: TextStyle(
            color: enabled ? textMain : textMuted,
            fontSize: 14,
            fontWeight: FontWeight.w500,
          ),
          validator: (enabled && isRequired)
              ? (val) {
                  if (val == null || val.trim().isEmpty) {
                    return 'Please enter $label';
                  }
                  return null;
                }
              : null,
          decoration: InputDecoration(
            hintText: hintText,
            hintStyle: const TextStyle(color: textMuted, fontSize: 13.5),
            filled: true,
            fillColor: enabled ? inputBg : const Color(0xFFF1F5F9),
            prefixIcon: Icon(
              icon,
              color: enabled ? primaryColor : textMuted,
              size: 18,
            ),
            suffixIcon: suffixIcon,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 15,
            ),
            disabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: const BorderSide(color: inputBorder, width: 1),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: const BorderSide(color: inputBorder, width: 1),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: const BorderSide(color: primaryColor, width: 1.5),
            ),
            errorBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: const BorderSide(color: Colors.redAccent, width: 1),
            ),
            focusedErrorBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: const BorderSide(color: Colors.redAccent, width: 1.5),
            ),
          ),
        ),
      ],
    );
  }

  // Phone Number Field with country_picker modal
  Widget _buildPhoneFieldWithPicker(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Phone Number',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: textLabel,
          ),
        ),
        const SizedBox(height: 8),
        Container(
          decoration: BoxDecoration(
            color: inputBg,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: inputBorder, width: 1),
          ),
          child: Row(
            children: [
              GestureDetector(
                onTap: () => _openCountryPickerModal(context),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 14,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _selectedCountryFlag,
                        style: const TextStyle(fontSize: 18),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        _selectedCountryCode,
                        style: const TextStyle(
                          color: textMain,
                          fontSize: 13.5,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(width: 4),
                      const Icon(
                        Icons.keyboard_arrow_down_rounded,
                        size: 16,
                        color: textMuted,
                      ),
                    ],
                  ),
                ),
              ),
              Container(height: 24, width: 1, color: inputBorder),
              Expanded(
                child: TextFormField(
                  controller: _phoneController,
                  keyboardType: TextInputType.phone,
                  style: const TextStyle(
                    color: textMain,
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                  ),
                  validator: (val) {
                    if (val == null || val.trim().isEmpty) {
                      return 'Please enter phone number';
                    }
                    return null;
                  },
                  decoration: const InputDecoration(
                    hintText: 'Enter phone number',
                    hintStyle: TextStyle(color: textMuted, fontSize: 13.5),
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 15,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
