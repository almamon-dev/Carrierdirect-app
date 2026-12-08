import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../../../../core/constants/api_constants.dart';
import '../../../../core/constants/app_constants.dart';
import '../../../../core/routes/app_routes.dart';
import '../../../../core/storage/local_storage.dart';
import '../../../../core/storage/secure_storage.dart';
import '../../../../core/utils/driver_verification_guard.dart';
import '../../../../shared/utils/app_toast.dart';
import '../../../../shared/utils/logout_helper.dart';
import '../../data/models/driver_verification_info.dart';
import '../widgets/document_verification_modal.dart';

typedef VerificationHttpGet =
    Future<http.Response> Function(Uri uri, Map<String, String> headers);

class AdminApprovalScreen extends StatefulWidget {
  @visibleForTesting
  final VerificationHttpGet? httpGet;

  const AdminApprovalScreen({super.key, this.httpGet});

  @override
  State<AdminApprovalScreen> createState() => _AdminApprovalScreenState();
}

class _AdminApprovalScreenState extends State<AdminApprovalScreen> {
  static const Color primaryOrange = Color(0xFFFF4A1F);

  static const Color slate900 = Color(0xFF0F172A);
  static const Color slate800 = Color(0xFF1E293B);
  static const Color slate600 = Color(0xFF475569);
  static const Color slate500 = Color(0xFF64748B);
  static const Color slate400 = Color(0xFF94A3B8);

  bool _isInitialLoading = true;
  bool _isCheckingStatus = false;
  String? _loadError;
  DriverVerificationInfo? _info;
  Timer? _approvalPollTimer;

  VerificationHttpGet get _httpGet =>
      widget.httpGet ?? (uri, headers) => http.get(uri, headers: headers);

  @override
  void initState() {
    super.initState();
    SystemChrome.setSystemUIOverlayStyle(
      const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.dark,
        statusBarBrightness: Brightness.light,
        systemNavigationBarColor: Colors.white,
        systemNavigationBarIconBrightness: Brightness.dark,
      ),
    );

    _bootstrap();
  }

  Future<void> _bootstrap() async {
    await _hydrateFromCache();
    if (mounted && await DocumentVerificationModal.hasPendingCameraRecovery()) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _openUpdateModal();
        }
      });
    }
    await _fetchCurrentStatus();
    if (mounted) {
      _startApprovalPoller();
    }
  }

  Future<void> _hydrateFromCache() async {
    try {
      final raw = await LocalStorage().getString(AppConstants.keyUserData);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final cachedInfo = DriverVerificationInfo.fromPayloads(
          profilePayload: Map<String, dynamic>.from(decoded),
        );
        if (mounted && _info == null) {
          setState(() {
            _info = cachedInfo;
            _isInitialLoading = false;
          });
        }
      }
    } catch (_) {}
  }

  void _startApprovalPoller() {
    _approvalPollTimer?.cancel();
    _approvalPollTimer = Timer.periodic(const Duration(seconds: 15), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      _fetchCurrentStatus(silent: true);
    });
  }

  @override
  void dispose() {
    _approvalPollTimer?.cancel();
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

  Future<Map<String, dynamic>?> _getJsonMap(
    String endpoint,
    String token, {
    required Duration timeout,
  }) async {
    final uri = Uri.parse('${ApiConstants.baseUrl}$endpoint');
    final res = await _httpGet(uri, {
      'Accept': 'application/json',
      'Authorization': 'Bearer $token',
    }).timeout(timeout);

    if (res.statusCode == 401) {
      throw const _UnauthorizedException();
    }
    if (res.statusCode == 200 && res.body.isNotEmpty) {
      final decoded = jsonDecode(res.body);
      if (decoded is Map<String, dynamic>) {
        final inner = decoded['data'];
        if (inner is Map<String, dynamic>) return inner;
        if (inner is Map) return Map<String, dynamic>.from(inner);
        return decoded;
      }
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    }
    return null;
  }

  Future<void> _fetchCurrentStatus({
    bool showFeedbackToast = false,
    bool silent = false,
  }) async {
    if (!silent && mounted) {
      setState(() {
        _isCheckingStatus = true;
        _loadError = null;
      });
    }

    try {
      final token = await _getAuthToken();
      if (token == null) {
        if (mounted) {
          setState(() {
            _isInitialLoading = false;
            _isCheckingStatus = false;
          });
          Navigator.of(context)
              .pushNamedAndRemoveUntil(AppRoutes.login, (route) => false);
        }
        return;
      }

      final timeout = Duration(seconds: silent ? 6 : 10);
      Map<String, dynamic>? verificationPayload;
      Map<String, dynamic>? profilePayload;
      bool unauthorized = false;

      await Future.wait([
        _getJsonMap(ApiConstants.verificationStatus, token, timeout: timeout)
            .then((value) => verificationPayload = value)
            .catchError((Object err) {
              if (err is _UnauthorizedException) unauthorized = true;
              return null;
            }),
        _getJsonMap(ApiConstants.driverProfile, token, timeout: timeout)
            .then((value) => profilePayload = value)
            .catchError((Object err) {
              if (err is _UnauthorizedException) unauthorized = true;
              return null;
            }),
      ]);

      if (unauthorized) {
        _approvalPollTimer?.cancel();
        if (mounted) {
          Navigator.of(context)
              .pushNamedAndRemoveUntil(AppRoutes.login, (route) => false);
        }
        return;
      }

      if (verificationPayload == null && profilePayload == null) {
        if (mounted) {
          setState(() {
            _isInitialLoading = false;
            _isCheckingStatus = false;
            if (!silent) {
              _loadError =
                  'Unable to refresh live verification status. Pull down or tap Check Approval Status to retry.';
            }
          });
        }
        return;
      }

      final prevStatus = _info?.status;
      final nextInfo = DriverVerificationInfo.fromPayloads(
        verificationPayload: verificationPayload,
        profilePayload: profilePayload,
      );

      await DriverVerificationGuard.syncCachedVerification(
        isVerified: nextInfo.isVerified,
        status: nextInfo.status,
      );

      if (!mounted) return;
      setState(() {
        _info = nextInfo;
        _isInitialLoading = false;
        _isCheckingStatus = false;
        _loadError = null;
      });

      if (nextInfo.isVerified) {
        _approvalPollTimer?.cancel();
        Navigator.of(context)
            .pushNamedAndRemoveUntil(AppRoutes.dashboard, (route) => false);
        return;
      }

      if (silent && nextInfo.isRejected && prevStatus != nextInfo.status) {
        AppToast.error(
          context,
          nextInfo.rejectionReason ??
              'Please review and re-submit your documents.',
          title: 'Action Required',
        );
      } else if (showFeedbackToast) {
        AppToast.info(
          context,
          nextInfo.isRejected
              ? 'Verification needs attention. Please review and re-submit.'
              : nextInfo.description,
          title: 'Status Checked',
        );
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _isInitialLoading = false;
          _isCheckingStatus = false;
          if (!silent) {
            _loadError =
                'Unable to reach verification server. Please check your connection.';
          }
        });
      }
    }
  }

  Future<void> _openUpdateModal() async {
    _approvalPollTimer?.cancel();
    try {
      await DocumentVerificationModal.show(
        context,
        onVerificationComplete: () {
          _fetchCurrentStatus(showFeedbackToast: true);
        },
      );
    } finally {
      if (mounted) {
        _startApprovalPoller();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final info = _info;
    final isRejected = info?.isRejected ?? false;

    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: const Color(0xFFF8FAFC),
        appBar: AppBar(
          backgroundColor: Colors.white,
          elevation: 0,
          scrolledUnderElevation: 0,
          automaticallyImplyLeading: false,
          centerTitle: false,
          toolbarHeight: 62,
          systemOverlayStyle: const SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: Brightness.dark,
            statusBarBrightness: Brightness.light,
          ),
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(1),
            child: Container(color: const Color(0xFFE2E8F0), height: 1),
          ),
          title: Row(
            children: [
              _buildHeaderAvatar(info?.avatarUrl),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      (info?.driverName.isNotEmpty ?? false)
                          ? info!.driverName
                          : 'Driver Account',
                      style: const TextStyle(
                        color: slate900,
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.2,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 1),
                    Text(
                      (info?.subtitleSummary.isNotEmpty ?? false)
                          ? info!.subtitleSummary
                          : 'Account Verification',
                      style: const TextStyle(
                        color: slate500,
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ],
          ),
          actions: [
            IconButton(
              icon: const Icon(Icons.logout_rounded, color: slate600, size: 21),
              tooltip: 'Sign Out',
              onPressed: () => LogoutHelper.showLogoutDialog(context),
            ),
          ],
        ),
        body: SafeArea(
          child: Column(
            children: [
              if (_isCheckingStatus)
                const LinearProgressIndicator(
                  minHeight: 2.5,
                  color: primaryOrange,
                  backgroundColor: Color(0xFFFFEDD5),
                ),
              Expanded(
                child: _isInitialLoading && info == null
                    ? const Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            CircularProgressIndicator(color: primaryOrange),
                            SizedBox(height: 12),
                            Text(
                              'Loading live verification status...',
                              style: TextStyle(
                                color: slate600,
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      )
                    : RefreshIndicator(
                        color: primaryOrange,
                        onRefresh: () =>
                            _fetchCurrentStatus(showFeedbackToast: true),
                        child: SingleChildScrollView(
                          physics: const AlwaysScrollableScrollPhysics(
                            parent: BouncingScrollPhysics(),
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16.0,
                            vertical: 16.0,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (_loadError != null) ...[
                                _buildErrorBanner(_loadError!),
                                const SizedBox(height: 12),
                              ],
                              _buildHeroCard(info, isRejected),
                              if (isRejected &&
                                  info?.rejectionReason != null &&
                                  info!.rejectionReason!.isNotEmpty) ...[
                                const SizedBox(height: 14),
                                _buildRejectionNotice(info.rejectionReason!),
                              ],
                              if (info != null && info.steps.isNotEmpty) ...[
                                const SizedBox(height: 16),
                                _buildPipelineCard(info),
                              ],
                              if (info != null &&
                                  info.documents.isNotEmpty) ...[
                                const SizedBox(height: 16),
                                _buildDocumentsCard(info.documents),
                              ],
                              const SizedBox(height: 22),
                              _buildActionButtons(info),
                              const SizedBox(height: 14),
                            ],
                          ),
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeaderAvatar(String? avatarUrl) {
    final fallback = Container(
      width: 36,
      height: 36,
      decoration: BoxDecoration(
        color: primaryOrange.withValues(alpha: 0.12),
        shape: BoxShape.circle,
        border: Border.all(
          color: primaryOrange.withValues(alpha: 0.25),
          width: 1,
        ),
      ),
      child: const Icon(Icons.person_rounded, color: primaryOrange, size: 20),
    );
    if (avatarUrl == null || avatarUrl.isEmpty) {
      return fallback;
    }
    return ClipOval(
      child: Image.network(
        avatarUrl,
        width: 36,
        height: 36,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => fallback,
      ),
    );
  }

  Widget _buildErrorBanner(String message) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFFEF2F2),
        borderRadius: BorderRadius.circular(5.0),
        border: Border.all(color: const Color(0xFFFECACA)),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.wifi_off_rounded,
            color: Color(0xFFDC2626),
            size: 18,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(
                color: Color(0xFF991B1B),
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeroCard(DriverVerificationInfo? info, bool isRejected) {
    final badgeLabel = info?.badgeLabel ?? 'CHECKING STATUS';
    final headline = info?.headline ?? 'Checking Verification Status';
    final description =
        info?.description ??
        'Fetching your latest verification and compliance review status.';
    final isSetupRequired = info?.isSetupRequired ?? false;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(5.0),
        border: Border.all(color: const Color(0xFFE2E8F0), width: 1),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF0F172A).withValues(alpha: 0.05),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Stack(
            alignment: Alignment.center,
            children: [
              Container(
                width: 78,
                height: 78,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: isRejected
                      ? const Color(0xFFFEE2E2)
                      : const Color(0xFFFFF7ED),
                  border: Border.all(
                    color: isRejected
                        ? const Color(0xFFFECACA)
                        : const Color(0xFFFFEDD5),
                    width: 2,
                  ),
                ),
              ),
              Container(
                width: 60,
                height: 60,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: isRejected
                        ? [
                            const Color(0xFFEF4444),
                            const Color(0xFFDC2626),
                          ]
                        : [
                            const Color(0xFFFF6D3B),
                            const Color(0xFFFF4A1F),
                          ],
                  ),
                  boxShadow: [
                    BoxShadow(
                      color:
                          (isRejected
                                  ? const Color(0xFFDC2626)
                                  : const Color(0xFFFF4A1F))
                              .withValues(alpha: 0.28),
                      blurRadius: 10,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: Center(
                  child: Icon(
                    isRejected
                        ? Icons.warning_amber_rounded
                        : (isSetupRequired
                              ? Icons.assignment_outlined
                              : Icons.shield_outlined),
                    size: 30,
                    color: Colors.white,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 5.5),
            decoration: BoxDecoration(
              color: isRejected
                  ? const Color(0xFFFEF2F2)
                  : const Color(0xFFFFFBEB),
              borderRadius: BorderRadius.circular(5.0),
              border: Border.all(
                color: isRejected
                    ? const Color(0xFFFECACA)
                    : const Color(0xFFFDE68A),
                width: 1.2,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 7.5,
                  height: 7.5,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: isRejected
                        ? const Color(0xFFDC2626)
                        : const Color(0xFFD97706),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  badgeLabel,
                  style: TextStyle(
                    color: isRejected
                        ? const Color(0xFF991B1B)
                        : const Color(0xFF92400E),
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.7,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Text(
            headline,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: slate900,
              fontSize: 21,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.4,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            description,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: slate600,
              fontSize: 12.5,
              height: 1.5,
            ),
          ),
          if (info?.submittedAt != null && info!.submittedAt!.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              'Submitted: ${info.submittedAt}',
              style: const TextStyle(
                color: slate400,
                fontSize: 11,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildRejectionNotice(String reason) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFFEF2F2),
        borderRadius: BorderRadius.circular(5.0),
        border: Border.all(color: const Color(0xFFFECACA)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.error_outline_rounded,
            color: Color(0xFFDC2626),
            size: 20,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Feedback From Compliance Team',
                  style: TextStyle(
                    color: Color(0xFF991B1B),
                    fontSize: 12.5,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  reason,
                  style: const TextStyle(
                    color: Color(0xFFB91C1C),
                    fontSize: 12,
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPipelineCard(DriverVerificationInfo info) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(5.0),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF0F172A).withValues(alpha: 0.03),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Row(
                children: [
                  Icon(Icons.alt_route_rounded, size: 16, color: primaryOrange),
                  SizedBox(width: 6),
                  Text(
                    'Verification Pipeline',
                    style: TextStyle(
                      color: slate900,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.2,
                    ),
                  ),
                ],
              ),
              if (info.stepProgressLabel.isNotEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFF7ED),
                    borderRadius: BorderRadius.circular(5.0),
                  ),
                  child: Text(
                    info.stepProgressLabel,
                    style: const TextStyle(
                      color: primaryOrange,
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 16),
          for (int i = 0; i < info.steps.length; i++) ...[
            _buildPipelineStep(info.steps[i]),
            if (i < info.steps.length - 1)
              _buildPipelineConnector(
                isCompleted:
                    info.steps[i].state == VerificationStepState.completed,
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildPipelineStep(VerificationPipelineStep step) {
    Color badgeBg;
    Widget iconChild;

    switch (step.state) {
      case VerificationStepState.completed:
        badgeBg = const Color(0xFF10B981);
        iconChild = const Icon(
          Icons.check_rounded,
          size: 14,
          color: Colors.white,
        );
      case VerificationStepState.inProgress:
        badgeBg = const Color(0xFFF59E0B);
        iconChild = const Icon(
          Icons.hourglass_bottom_rounded,
          size: 13,
          color: Colors.white,
        );
      case VerificationStepState.alert:
        badgeBg = const Color(0xFFEF4444);
        iconChild = const Icon(
          Icons.priority_high_rounded,
          size: 14,
          color: Colors.white,
        );
      case VerificationStepState.locked:
        badgeBg = const Color(0xFFCBD5E1);
        iconChild = const Icon(
          Icons.lock_outline_rounded,
          size: 12,
          color: Color(0xFF64748B),
        );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 26,
          height: 26,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: badgeBg,
            boxShadow: step.state == VerificationStepState.inProgress
                ? [
                    BoxShadow(
                      color: const Color(0xFFF59E0B).withValues(alpha: 0.35),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ]
                : null,
          ),
          child: Center(child: iconChild),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      step.title,
                      style: TextStyle(
                        color: step.state == VerificationStepState.locked
                            ? slate400
                            : slate900,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (step.badgeText != null && step.badgeText!.isNotEmpty)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: step.state == VerificationStepState.alert
                            ? const Color(0xFFFEE2E2)
                            : const Color(0xFFFEF3C7),
                        borderRadius: BorderRadius.circular(5.0),
                      ),
                      child: Text(
                        step.badgeText!,
                        style: TextStyle(
                          color: step.state == VerificationStepState.alert
                              ? const Color(0xFF991B1B)
                              : const Color(0xFF92400E),
                          fontSize: 9.5,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                ],
              ),
              if (step.subtitle.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  step.subtitle,
                  style: TextStyle(
                    color: step.state == VerificationStepState.alert
                        ? const Color(0xFFDC2626)
                        : slate500,
                    fontSize: 11,
                    fontWeight: step.state == VerificationStepState.alert
                        ? FontWeight.w600
                        : FontWeight.normal,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildPipelineConnector({required bool isCompleted}) {
    return Container(
      width: 2,
      height: 18,
      margin: const EdgeInsets.only(left: 12, top: 2, bottom: 2),
      decoration: BoxDecoration(
        color: isCompleted ? const Color(0xFF10B981) : const Color(0xFFE2E8F0),
        borderRadius: BorderRadius.circular(1),
      ),
    );
  }

  Widget _buildDocumentsCard(List<VerificationDocumentItem> documents) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(5.0),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF0F172A).withValues(alpha: 0.03),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.folder_copy_outlined, size: 16, color: primaryOrange),
              SizedBox(width: 6),
              Text(
                'Submitted Credentials Dossier',
                style: TextStyle(
                  color: slate900,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.2,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          for (int i = 0; i < documents.length; i++) ...[
            _buildDocumentTile(documents[i]),
            if (i < documents.length - 1) const SizedBox(height: 10),
          ],
        ],
      ),
    );
  }

  Widget _buildActionButtons(DriverVerificationInfo? info) {
    final bool needsActionFirst =
        (info?.isSetupRequired ?? false) || (info?.isRejected ?? false);
    final String primaryLabel = (info?.isRejected ?? false)
        ? 'Update & Resubmit Documents'
        : ((info?.isSetupRequired ?? false)
              ? 'Complete Verification Setup'
              : 'Check Approval Status');
    final IconData primaryIcon = needsActionFirst
        ? Icons.upload_file_rounded
        : Icons.refresh_rounded;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: 50,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(5.0),
            gradient: const LinearGradient(
              colors: [Color(0xFFFF5722), Color(0xFFFF3D00)],
            ),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFFFF4A1F).withValues(alpha: 0.32),
                blurRadius: 14,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: ElevatedButton(
            onPressed: needsActionFirst
                ? _openUpdateModal
                : (_isCheckingStatus
                      ? null
                      : () => _fetchCurrentStatus(showFeedbackToast: true)),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.transparent,
              shadowColor: Colors.transparent,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(5.0),
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (!needsActionFirst && _isCheckingStatus) ...[
                  const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(width: 10),
                  const Text(
                    'Checking Live Status...',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ] else ...[
                  Icon(primaryIcon, size: 18, color: Colors.white),
                  const SizedBox(width: 8),
                  Text(
                    primaryLabel,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: 48,
          child: OutlinedButton.icon(
            onPressed: needsActionFirst
                ? (_isCheckingStatus
                      ? null
                      : () => _fetchCurrentStatus(showFeedbackToast: true))
                : _openUpdateModal,
            icon: Icon(
              needsActionFirst
                  ? Icons.refresh_rounded
                  : Icons.edit_note_rounded,
              size: 20,
              color: primaryOrange,
            ),
            label: Text(
              needsActionFirst
                  ? 'Check Approval Status'
                  : 'Update Documents / Profile',
              style: const TextStyle(
                color: slate800,
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
              ),
            ),
            style: OutlinedButton.styleFrom(
              backgroundColor: Colors.white,
              side: const BorderSide(color: Color(0xFFCBD5E1), width: 1.2),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(5.0),
              ),
              elevation: 0,
            ),
          ),
        ),
        const SizedBox(height: 16),
        Center(
          child: TextButton.icon(
            onPressed: () => LogoutHelper.showLogoutDialog(context),
            icon: const Icon(Icons.logout_rounded, size: 15, color: slate500),
            label: const Text(
              'Sign out of this account',
              style: TextStyle(
                color: slate500,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildDocumentTile(VerificationDocumentItem doc) {
    final bool isOk = doc.isUploaded && !doc.isRejected;
    final IconData icon;
    final lowerTitle = doc.title.toLowerCase();
    if (lowerTitle.contains('back') || lowerTitle.contains('barcode')) {
      icon = Icons.qr_code_scanner_rounded;
    } else if (lowerTitle.contains('medical') || lowerTitle.contains('dot')) {
      icon = Icons.medical_services_outlined;
    } else if (lowerTitle.contains('insurance')) {
      icon = Icons.shield_outlined;
    } else if (lowerTitle.contains('license') || lowerTitle.contains('cdl')) {
      icon = Icons.badge_outlined;
    } else {
      icon = Icons.description_outlined;
    }

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(5.0),
        border: Border.all(
          color: doc.isRejected
              ? const Color(0xFFFECACA)
              : const Color(0xFFF1F5F9),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: doc.isRejected
                  ? const Color(0xFFFEF2F2)
                  : (isOk ? const Color(0xFFF0FDF4) : const Color(0xFFF1F5F9)),
              borderRadius: BorderRadius.circular(5.0),
              border: Border.all(
                color: doc.isRejected
                    ? const Color(0xFFFECACA)
                    : (isOk
                          ? const Color(0xFFDCFCE7)
                          : const Color(0xFFE2E8F0)),
              ),
            ),
            child: Icon(
              icon,
              size: 18,
              color: doc.isRejected
                  ? const Color(0xFFDC2626)
                  : (isOk ? const Color(0xFF16A34A) : slate400),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        doc.title,
                        style: const TextStyle(
                          color: slate900,
                          fontSize: 12.5,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    if (doc.isRequired)
                      const Text(
                        ' *',
                        style: TextStyle(
                          color: primaryOrange,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  (doc.note != null && doc.note!.isNotEmpty)
                      ? doc.note!
                      : doc.subtitle,
                  style: TextStyle(
                    color: doc.isRejected ? const Color(0xFFDC2626) : slate500,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: doc.isRejected
                  ? const Color(0xFFFEF2F2)
                  : (isOk
                        ? const Color(0xFFDCFCE7)
                        : (doc.isRequired
                              ? const Color(0xFFFEF2F2)
                              : const Color(0xFFF1F5F9))),
              borderRadius: BorderRadius.circular(5.0),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  doc.isRejected
                      ? Icons.error_outline_rounded
                      : (isOk
                            ? Icons.check_circle_rounded
                            : (doc.isRequired
                                  ? Icons.error_outline_rounded
                                  : Icons.radio_button_unchecked_rounded)),
                  size: 12,
                  color: doc.isRejected
                      ? const Color(0xFFDC2626)
                      : (isOk
                            ? const Color(0xFF15803D)
                            : (doc.isRequired
                                  ? const Color(0xFFDC2626)
                                  : slate400)),
                ),
                const SizedBox(width: 4),
                Text(
                  doc.statusLabel,
                  style: TextStyle(
                    color: doc.isRejected
                        ? const Color(0xFF991B1B)
                        : (isOk
                              ? const Color(0xFF166534)
                              : (doc.isRequired
                                    ? const Color(0xFF991B1B)
                                    : slate500)),
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _UnauthorizedException implements Exception {
  const _UnauthorizedException();
}
