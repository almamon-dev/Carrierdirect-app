import '../../../../core/utils/driver_verification_guard.dart';

enum VerificationStepState { completed, inProgress, alert, locked }

class VerificationPipelineStep {
  final int stepNumber;
  final String title;
  final String subtitle;
  final VerificationStepState state;
  final String? badgeText;

  const VerificationPipelineStep({
    required this.stepNumber,
    required this.title,
    required this.subtitle,
    required this.state,
    this.badgeText,
  });
}

class VerificationDocumentItem {
  final String title;
  final String subtitle;
  final bool isUploaded;
  final bool isVerified;
  final bool isRejected;
  final bool isRequired;
  final String statusLabel;
  final String? note;
  final String? url;

  const VerificationDocumentItem({
    required this.title,
    required this.subtitle,
    required this.isUploaded,
    required this.isVerified,
    required this.isRejected,
    required this.isRequired,
    required this.statusLabel,
    this.note,
    this.url,
  });
}

/// Parses and normalizes dynamic verification state from `/driver/verification-status`
/// and `/driver/profile` payloads so mobile matches the live web verification portal.
class DriverVerificationInfo {
  final bool isVerified;
  final String status;
  final String badgeLabel;
  final String headline;
  final String description;
  final String? rejectionReason;
  final String driverName;
  final String driverMode;
  final String licenseClass;
  final String? avatarUrl;
  final String? submittedAt;
  final String slaTitle;
  final String slaMessage;
  final List<VerificationPipelineStep> steps;
  final List<VerificationDocumentItem> documents;
  final String miniStatusLabel;

  const DriverVerificationInfo({
    required this.isVerified,
    required this.status,
    required this.badgeLabel,
    required this.headline,
    required this.description,
    required this.rejectionReason,
    required this.driverName,
    required this.driverMode,
    required this.licenseClass,
    required this.avatarUrl,
    required this.submittedAt,
    required this.slaTitle,
    required this.slaMessage,
    required this.steps,
    required this.documents,
    required this.miniStatusLabel,
  });

  bool get isRejected =>
      status == 'rejected' ||
      status == 'needs_revision' ||
      status == 'declined' ||
      status == 'resubmit_required';

  bool get isSetupRequired =>
      status == 'pending_setup' ||
      status == 'not_submitted' ||
      status == 'incomplete' ||
      status == 'unsubmitted';

  String get stepProgressLabel {
    if (steps.isEmpty) return '';
    final total = steps.length;
    final activeIdx = steps.indexWhere(
      (s) =>
          s.state == VerificationStepState.inProgress ||
          s.state == VerificationStepState.alert,
    );
    if (activeIdx != -1) {
      return 'Step ${activeIdx + 1} of $total';
    }
    final completedCount =
        steps.where((s) => s.state == VerificationStepState.completed).length;
    if (completedCount >= total) {
      return 'Step $total of $total';
    }
    return 'Step ${completedCount + 1} of $total';
  }

  String get subtitleSummary {
    final parts = <String>[
      if (licenseClass.isNotEmpty) licenseClass,
      if (driverMode.isNotEmpty) driverMode,
    ];
    return parts.join(' • ');
  }

  factory DriverVerificationInfo.fromPayloads({
    Map<String, dynamic>? verificationPayload,
    Map<String, dynamic>? profilePayload,
  }) {
    final vRaw = verificationPayload ?? const <String, dynamic>{};
    final pRaw = profilePayload ?? const <String, dynamic>{};
    final vNested = _asMap(pRaw['verification']);
    final merged = <String, dynamic>{
      ...pRaw,
      ...vNested,
      ...vRaw,
    };

    final details = _asMap(merged['driver_details']);
    final creds = _asMap(merged['credentials']);

    final isVerifiedFlag =
        _parseBool(vRaw['is_verified']) ||
        _parseBool(pRaw['is_verified']) ||
        _parseBool(vNested['is_verified']);

    final rawStatus =
        _firstNonEmpty([
          vRaw['verification_status'],
          vRaw['status'],
          pRaw['verification_status'],
          vNested['status'],
        ]).toLowerCase();

    final status = rawStatus.isNotEmpty
        ? rawStatus
        : (isVerifiedFlag ? 'verified' : 'pending_setup');

    final isAdminVerified = DriverVerificationGuard.isAdminVerified(
      isVerified: isVerifiedFlag,
      status: status,
    );

    final rejectionReason = _nullableNonEmpty([
      vRaw['rejection_reason'],
      vRaw['reason'],
      vRaw['feedback'],
      vRaw['admin_note'],
      vNested['rejection_reason'],
      pRaw['rejection_reason'],
    ]);

    final driverName = _firstNonEmpty([
      pRaw['name'],
      pRaw['full_name'],
      vRaw['driver_name'],
      vRaw['name'],
    ]);

    final driverMode = _firstNonEmpty([
      details['driver_mode'],
      merged['driver_mode'],
    ]);
    final licenseClass = _firstNonEmpty([
      details['license_class'],
      merged['license_class'],
    ]);

    final avatarUrl = _nullableNonEmpty([
      pRaw['profile_picture'],
      pRaw['avatar'],
      vRaw['profile_picture'],
    ]);

    final submittedAt = _nullableNonEmpty([
      vRaw['submitted_at'],
      vNested['submitted_at'],
      pRaw['verification_submitted_at'],
      pRaw['submitted_at'],
    ]);

    final documents = _parseDocuments(
      merged: merged,
      creds: creds,
      isAccountVerified: isAdminVerified,
      status: status,
    );

    final hasProfileIdentity =
        _parseBool(merged['profile_completed']) ||
        (driverName.isNotEmpty &&
            (_firstNonEmpty([pRaw['phone'], pRaw['phone_number']]).isNotEmpty ||
                _firstNonEmpty([pRaw['current_location']]).isNotEmpty));

    final hasRequiredDocs = documents.any((d) => d.isRequired)
        ? documents.where((d) => d.isRequired).every((d) => d.isUploaded)
        : documents.any((d) => d.isUploaded);

    final steps = _parseSteps(
      merged: merged,
      status: status,
      isVerified: isAdminVerified,
      hasProfileIdentity: hasProfileIdentity,
      hasRequiredDocs: hasRequiredDocs,
      licenseClass: licenseClass,
    );

    final isRejected =
        status == 'rejected' ||
        status == 'needs_revision' ||
        status == 'declined' ||
        status == 'resubmit_required';
    final isSetupRequired =
        status == 'pending_setup' ||
        status == 'not_submitted' ||
        status == 'incomplete' ||
        status == 'unsubmitted';

    final badgeLabel = _firstNonEmpty([
      vRaw['badge_label'],
      vRaw['status_label'],
      if (isAdminVerified) 'ADMIN VERIFIED',
      if (isRejected) 'ACTION REQUIRED',
      if (isSetupRequired) 'SETUP PENDING',
      if (status == 'pending' || status == 'submitted') 'PENDING REVIEW',
      'UNDER ADMIN REVIEW',
    ]).toUpperCase();

    final headline = _firstNonEmpty([
      vRaw['headline'],
      vRaw['title'],
      if (isAdminVerified) 'Verification Approved',
      if (isRejected) 'Application Needs Revision',
      if (isSetupRequired) 'Complete Profile & Verification',
      if (status == 'pending' || status == 'submitted')
        'Submission Pending Review',
      'Verification Under Review',
    ]);

    final description = _firstNonEmpty([
      vRaw['message'],
      vRaw['description'],
      vRaw['subtitle'],
      if (isAdminVerified)
        'Your compliance credentials are verified and active for live dispatch.',
      if (isRejected)
        'Admin compliance team requested revisions for your submitted documents. Please update and re-submit.',
      if (isSetupRequired)
        'Submit your driver profile details and required compliance documents to start admin verification.',
      'Your driver credentials & compliance files have been received. Our safety team is verifying your records before activating live dispatch access.',
    ]);

    final miniStatusLabel = _firstNonEmpty([
      vRaw['short_status'],
      if (isAdminVerified) 'Verified',
      if (isRejected) 'Needs Fix',
      if (isSetupRequired) 'Setup Pending',
      if (status == 'under_review') 'In Review',
      'Pending',
    ]);

    final slaTitle = _firstNonEmpty([
      vRaw['sla_title'],
      if (isRejected) 'Revision Instructions',
      if (isSetupRequired) 'Next Step',
      'Review Status & Turnaround',
    ]);

    final slaMessage = _firstNonEmpty([
      vRaw['sla_message'],
      vRaw['estimated_review_time'],
      vRaw['review_note'],
      if (isRejected)
        'Update the flagged fields or documents below and re-submit to return to the review queue.',
      if (isSetupRequired)
        'Tap "Update Documents / Profile" below to submit your commercial credentials.',
      'Applications are reviewed in order of submission. This screen updates automatically as soon as an administrator updates your status.',
    ]);

    return DriverVerificationInfo(
      isVerified: isAdminVerified,
      status: status,
      badgeLabel: badgeLabel,
      headline: headline,
      description: description,
      rejectionReason: rejectionReason,
      driverName: driverName,
      driverMode: driverMode,
      licenseClass: licenseClass,
      avatarUrl: avatarUrl,
      submittedAt: submittedAt,
      slaTitle: slaTitle,
      slaMessage: slaMessage,
      steps: steps,
      documents: documents,
      miniStatusLabel: miniStatusLabel,
    );
  }

  static List<VerificationPipelineStep> _parseSteps({
    required Map<String, dynamic> merged,
    required String status,
    required bool isVerified,
    required bool hasProfileIdentity,
    required bool hasRequiredDocs,
    required String licenseClass,
  }) {
    final rawSteps = merged['steps'] ?? merged['pipeline'] ?? merged['stages'];
    if (rawSteps is List && rawSteps.isNotEmpty) {
      final parsed = <VerificationPipelineStep>[];
      for (int i = 0; i < rawSteps.length; i++) {
        final item = rawSteps[i];
        if (item is! Map) continue;
        final map = Map<String, dynamic>.from(item);
        final rawState =
            _firstNonEmpty([map['status'], map['state']]).toLowerCase();
        VerificationStepState state;
        if (rawState == 'completed' ||
            rawState == 'done' ||
            rawState == 'approved' ||
            rawState == 'verified' ||
            _parseBool(map['completed'])) {
          state = VerificationStepState.completed;
        } else if (rawState == 'rejected' ||
            rawState == 'alert' ||
            rawState == 'failed' ||
            rawState == 'needs_revision' ||
            rawState == 'error') {
          state = VerificationStepState.alert;
        } else if (rawState == 'in_progress' ||
            rawState == 'active' ||
            rawState == 'under_review' ||
            rawState == 'current' ||
            rawState == 'pending') {
          state = VerificationStepState.inProgress;
        } else {
          state = VerificationStepState.locked;
        }

        parsed.add(
          VerificationPipelineStep(
            stepNumber: (map['step'] is int) ? map['step'] as int : (i + 1),
            title: _firstNonEmpty([map['title'], map['label'], 'Step ${i + 1}']),
            subtitle: _firstNonEmpty([map['subtitle'], map['description']]),
            state: state,
            badgeText: _nullableNonEmpty([map['badge'], map['status_label']]),
          ),
        );
      }
      if (parsed.isNotEmpty) return parsed;
    }

    final isRejected =
        status == 'rejected' ||
        status == 'needs_revision' ||
        status == 'declined' ||
        status == 'resubmit_required';
    final isSetupRequired =
        status == 'pending_setup' ||
        status == 'not_submitted' ||
        status == 'incomplete' ||
        status == 'unsubmitted';

    final step1Done = isVerified || !isSetupRequired || hasProfileIdentity;
    final step2Done = isVerified || (!isSetupRequired && hasRequiredDocs);

    final VerificationStepState step1State = step1Done
        ? VerificationStepState.completed
        : VerificationStepState.inProgress;

    final VerificationStepState step2State;
    if (isRejected && !hasRequiredDocs) {
      step2State = VerificationStepState.alert;
    } else if (step2Done) {
      step2State = VerificationStepState.completed;
    } else if (step1Done) {
      step2State = VerificationStepState.inProgress;
    } else {
      step2State = VerificationStepState.locked;
    }

    final VerificationStepState step3State;
    if (isVerified) {
      step3State = VerificationStepState.completed;
    } else if (isRejected) {
      step3State = VerificationStepState.alert;
    } else if (step2Done) {
      step3State = VerificationStepState.inProgress;
    } else {
      step3State = VerificationStepState.locked;
    }

    final step4State = isVerified
        ? VerificationStepState.completed
        : VerificationStepState.locked;

    return [
      VerificationPipelineStep(
        stepNumber: 1,
        title: 'Driver Profile & Identity',
        subtitle: step1Done
            ? 'Personal details and contact info submitted'
            : 'Complete your name, phone, and current location',
        state: step1State,
      ),
      VerificationPipelineStep(
        stepNumber: 2,
        title: 'Commercial Credentials',
        subtitle: licenseClass.isNotEmpty
            ? '$licenseClass & compliance documents'
            : 'License details & required compliance documents',
        state: step2State,
      ),
      VerificationPipelineStep(
        stepNumber: 3,
        title: 'Admin Compliance & DOT Review',
        subtitle: isVerified
            ? 'Verified by compliance officer'
            : (isRejected
                  ? 'Attention required from driver'
                  : (step3State == VerificationStepState.inProgress
                        ? 'Under active review by safety officer'
                        : 'Waiting for required profile & documents')),
        state: step3State,
        badgeText: step3State == VerificationStepState.inProgress
            ? 'Active'
            : null,
      ),
      VerificationPipelineStep(
        stepNumber: 4,
        title: 'Dispatch Access & Load Board',
        subtitle: isVerified
            ? 'Full dispatch access unlocked'
            : 'Unlocks live loads, navigation & dispatch chat',
        state: step4State,
      ),
    ];
  }

  static List<VerificationDocumentItem> _parseDocuments({
    required Map<String, dynamic> merged,
    required Map<String, dynamic> creds,
    required bool isAccountVerified,
    required String status,
  }) {
    final rawList =
        merged['required_documents'] ??
        merged['documents'] ??
        merged['credentials_list'];
    if (rawList is List) {
      final parsed = <VerificationDocumentItem>[];
      for (final item in rawList) {
        if (item is! Map) continue;
        final doc = Map<String, dynamic>.from(item);
        final url = _nullableNonEmpty([
          doc['url'],
          doc['file_url'],
          doc['path'],
          doc['document_url'],
        ]);
        final rawDocStatus =
            _firstNonEmpty([doc['status'], doc['verification_status']])
                .toLowerCase();
        final isDocVerified =
            isAccountVerified ||
            rawDocStatus == 'verified' ||
            rawDocStatus == 'approved' ||
            _parseBool(doc['is_verified']);
        final isDocRejected =
            rawDocStatus == 'rejected' ||
            rawDocStatus == 'needs_revision' ||
            rawDocStatus == 'expired';
        final isUploaded =
            _parseBool(doc['uploaded']) ||
            _parseBool(doc['is_uploaded']) ||
            (url != null && url.isNotEmpty) ||
            rawDocStatus == 'uploaded' ||
            rawDocStatus == 'received' ||
            rawDocStatus == 'submitted' ||
            rawDocStatus == 'under_review' ||
            rawDocStatus == 'verified' ||
            rawDocStatus == 'approved';
        final isRequired = doc.containsKey('required')
            ? _parseBool(doc['required'])
            : (doc.containsKey('is_required')
                  ? _parseBool(doc['is_required'])
                  : true);

        final label = _firstNonEmpty([
          doc['status_label'],
          if (isDocVerified) 'Verified',
          if (isDocRejected) 'Needs Fix',
          if (isUploaded) 'Received',
          if (isRequired) 'Required',
          'Pending',
        ]);

        parsed.add(
          VerificationDocumentItem(
            title: _firstNonEmpty([
              doc['title'],
              doc['name'],
              doc['label'],
              'Document',
            ]),
            subtitle: _firstNonEmpty([
              doc['subtitle'],
              doc['description'],
              doc['type'],
              'Driver compliance document',
            ]),
            isUploaded: isUploaded,
            isVerified: isDocVerified,
            isRejected: isDocRejected,
            isRequired: isRequired,
            statusLabel: label,
            note: _nullableNonEmpty([doc['rejection_reason'], doc['note']]),
            url: url,
          ),
        );
      }
      return parsed;
    }

    // Build documents dynamically from actual non-empty backend credentials only
    final List<VerificationDocumentItem> docs = [];
    void addCredentialIfPresent({
      required String title,
      required String subtitle,
      required bool requiredDoc,
      required String? url,
      required bool flag,
    }) {
      if ((url == null || url.isEmpty) && !flag) return;
      final docVerified = isAccountVerified;
      docs.add(
        VerificationDocumentItem(
          title: title,
          subtitle: subtitle,
          isUploaded: true,
          isVerified: docVerified,
          isRejected: status == 'rejected',
          isRequired: requiredDoc,
          statusLabel: docVerified ? 'Verified' : 'Received',
          url: url,
        ),
      );
    }

    final licenseFront = _nullableNonEmpty([
      creds['license_front'],
      creds['license_document'],
      merged['license_front'],
    ]);
    final licenseBack = _nullableNonEmpty([
      creds['license_back'],
      creds['license_back_document'],
      merged['license_back'],
    ]);
    final medCard = _nullableNonEmpty([
      creds['medical_card'],
      creds['medical_card_document'],
      merged['medical_card'],
    ]);
    final insurance = _nullableNonEmpty([
      creds['insurance'],
      creds['insurance_document'],
      merged['insurance'],
    ]);

    addCredentialIfPresent(
      title: 'Driving License (Front)',
      subtitle: 'Commercial driver photo license',
      requiredDoc: true,
      url: licenseFront,
      flag: _parseBool(merged['has_license_front']),
    );
    addCredentialIfPresent(
      title: 'Driving License (Back)',
      subtitle: 'Barcode & endorsement verification',
      requiredDoc: true,
      url: licenseBack,
      flag: _parseBool(merged['has_license_back']),
    );
    addCredentialIfPresent(
      title: 'DOT Medical Certificate',
      subtitle: 'Medical Examiner card compliance',
      requiredDoc: false,
      url: medCard,
      flag: _parseBool(merged['has_medical_card']),
    );
    addCredentialIfPresent(
      title: 'Commercial Insurance',
      subtitle: 'Certificate of liability coverage',
      requiredDoc: false,
      url: insurance,
      flag: _parseBool(merged['has_insurance']),
    );

    return docs;
  }

  static Map<String, dynamic> _asMap(dynamic value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) return Map<String, dynamic>.from(value);
    return const <String, dynamic>{};
  }

  static bool _parseBool(dynamic value) {
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value is String) {
      final lower = value.trim().toLowerCase();
      return lower == 'true' || lower == '1' || lower == 'yes';
    }
    return false;
  }

  static String _firstNonEmpty(List<dynamic> candidates) {
    for (final c in candidates) {
      final s = c?.toString().trim() ?? '';
      if (s.isNotEmpty && s.toLowerCase() != 'null') {
        return s;
      }
    }
    return '';
  }

  static String? _nullableNonEmpty(List<dynamic> candidates) {
    final v = _firstNonEmpty(candidates);
    return v.isEmpty ? null : v;
  }
}

