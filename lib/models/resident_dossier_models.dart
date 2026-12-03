import 'package:flutter/material.dart';

class DossierCodeLabel {
  final String code;
  final String label;
  const DossierCodeLabel(this.code, this.label);

  factory DossierCodeLabel.fromJson(Map<String, dynamic> j) => DossierCodeLabel(
        '${j['code'] ?? ''}',
        '${j['label'] ?? j['code'] ?? ''}',
      );
}

const List<DossierCodeLabel> kDefaultDocTypes = [
  DossierCodeLabel('passport_main', 'Паспорт (разворот с фото)'),
  DossierCodeLabel('passport_reg', 'Паспорт (страница прописки)'),
  DossierCodeLabel('egrn', 'Выписка ЕГРН / право собственности'),
  DossierCodeLabel('snils', 'СНИЛС'),
  DossierCodeLabel('inn', 'ИНН'),
  DossierCodeLabel('meter_passport', 'Паспорт / поверка ИПУ'),
  DossierCodeLabel('family_cert', 'Справка о составе семьи / льготы'),
  DossierCodeLabel('power_of_attorney', 'Доверенность'),
  DossierCodeLabel('other', 'Прочее'),
];

const List<DossierCodeLabel> kDefaultOwnershipTypes = [
  DossierCodeLabel('sole', 'Собственность'),
  DossierCodeLabel('shared', 'Долевая собственность'),
  DossierCodeLabel('social_rent', 'Социальный найм'),
  DossierCodeLabel('other', 'Иное'),
];

String dossierReviewStatusLabel(String status) {
  switch (status) {
    case 'verified':
      return 'Подтверждена';
    case 'pending_review':
      return 'На проверке';
    case 'needs_correction':
      return 'На доработке';
    default:
      return 'Черновик';
  }
}

Color dossierReviewStatusColor(String status) {
  switch (status) {
    case 'verified':
      return const Color(0xFF34C759);
    case 'pending_review':
      return const Color(0xFFFF9500);
    case 'needs_correction':
      return const Color(0xFFFF3B30);
    default:
      return const Color(0xFF8E8E93);
  }
}

String docStatusLabel(String status) {
  switch (status) {
    case 'verified':
      return 'Принят';
    case 'rejected':
      return 'Отклонён';
    default:
      return 'На проверке';
  }
}

Color docStatusColor(String status) {
  switch (status) {
    case 'verified':
      return const Color(0xFF34C759);
    case 'rejected':
      return const Color(0xFFFF3B30);
    default:
      return const Color(0xFFFF9500);
  }
}

class DossierAccountBrief {
  final int id;
  final String accountNumber;
  final String? fio;
  final String? address;
  final int? locationId;
  final String? locationName;
  final double? area;

  const DossierAccountBrief({
    required this.id,
    required this.accountNumber,
    this.fio,
    this.address,
    this.locationId,
    this.locationName,
    this.area,
  });

  factory DossierAccountBrief.fromJson(Map<String, dynamic> j) =>
      DossierAccountBrief(
        id: (j['id'] as num).toInt(),
        accountNumber: '${j['account_number'] ?? ''}',
        fio: j['fio'] as String?,
        address: j['address'] as String?,
        locationId: (j['location_id'] as num?)?.toInt(),
        locationName: j['location_name'] as String?,
        area: (j['area'] as num?)?.toDouble(),
      );
}

class ResidentDossierProfile {
  final int? id;
  final int accountId;
  final bool exists;
  final String? lastName;
  final String? firstName;
  final String? middleName;
  final String? fullName;
  final String? birthDate;
  final String? birthPlace;
  final String? registrationAddress;
  final String? actualAddress;
  final bool actualSameAsRegistration;
  final String? passportSeries;
  final String? passportNumber;
  final String? passportIssuedBy;
  final String? passportIssueDate;
  final String? passportDepartmentCode;
  final String? snils;
  final String? inn;
  final String? phone;
  final String? email;
  final String? ownershipType;
  final String? ownershipShareText;
  final String? ownershipStartDate;
  final String? egrnNumber;
  final String? cadastralNumber;
  final int? registeredCount;
  final int? residingCount;
  final bool pdConsentAccepted;
  final String? pdConsentAt;
  final String? pdConsentVersion;
  final String reviewStatus;
  final String? adminComment;
  final String? reviewedAt;
  final String? updatedAt;
  final String? updatedByResidentAt;
  final String? updatedByStaffAt;

  const ResidentDossierProfile({
    this.id,
    required this.accountId,
    required this.exists,
    this.lastName,
    this.firstName,
    this.middleName,
    this.fullName,
    this.birthDate,
    this.birthPlace,
    this.registrationAddress,
    this.actualAddress,
    this.actualSameAsRegistration = true,
    this.passportSeries,
    this.passportNumber,
    this.passportIssuedBy,
    this.passportIssueDate,
    this.passportDepartmentCode,
    this.snils,
    this.inn,
    this.phone,
    this.email,
    this.ownershipType,
    this.ownershipShareText,
    this.ownershipStartDate,
    this.egrnNumber,
    this.cadastralNumber,
    this.registeredCount,
    this.residingCount,
    this.pdConsentAccepted = false,
    this.pdConsentAt,
    this.pdConsentVersion,
    this.reviewStatus = 'draft',
    this.adminComment,
    this.reviewedAt,
    this.updatedAt,
    this.updatedByResidentAt,
    this.updatedByStaffAt,
  });

  factory ResidentDossierProfile.fromJson(Map<String, dynamic> j) =>
      ResidentDossierProfile(
        id: (j['id'] as num?)?.toInt(),
        accountId: (j['account_id'] as num).toInt(),
        exists: j['exists'] == true,
        lastName: j['last_name'] as String?,
        firstName: j['first_name'] as String?,
        middleName: j['middle_name'] as String?,
        fullName: j['full_name'] as String?,
        birthDate: j['birth_date'] as String?,
        birthPlace: j['birth_place'] as String?,
        registrationAddress: j['registration_address'] as String?,
        actualAddress: j['actual_address'] as String?,
        actualSameAsRegistration: j['actual_same_as_registration'] != false,
        passportSeries: j['passport_series'] as String?,
        passportNumber: j['passport_number'] as String?,
        passportIssuedBy: j['passport_issued_by'] as String?,
        passportIssueDate: j['passport_issue_date'] as String?,
        passportDepartmentCode: j['passport_department_code'] as String?,
        snils: j['snils'] as String?,
        inn: j['inn'] as String?,
        phone: j['phone'] as String?,
        email: j['email'] as String?,
        ownershipType: j['ownership_type'] as String?,
        ownershipShareText: j['ownership_share_text'] as String?,
        ownershipStartDate: j['ownership_start_date'] as String?,
        egrnNumber: j['egrn_number'] as String?,
        cadastralNumber: j['cadastral_number'] as String?,
        registeredCount: (j['registered_count'] as num?)?.toInt(),
        residingCount: (j['residing_count'] as num?)?.toInt(),
        pdConsentAccepted: j['pd_consent_accepted'] == true,
        pdConsentAt: j['pd_consent_at'] as String?,
        pdConsentVersion: j['pd_consent_version'] as String?,
        reviewStatus: '${j['review_status'] ?? 'draft'}',
        adminComment: j['admin_comment'] as String?,
        reviewedAt: j['reviewed_at'] as String?,
        updatedAt: j['updated_at'] as String? ??
            j['updated_by_staff_at'] as String? ??
            j['updated_by_resident_at'] as String?,
        updatedByResidentAt: j['updated_by_resident_at'] as String?,
        updatedByStaffAt: j['updated_by_staff_at'] as String?,
      );
}

class ResidentDocumentItem {
  final int id;
  final int accountId;
  final String docType;
  final String docTypeLabel;
  final String originalFilename;
  final String mimeType;
  final int fileSize;
  final String uploadedByRole;
  final String status;
  final String? adminComment;
  final String? reviewedAt;
  final String? createdAt;

  const ResidentDocumentItem({
    required this.id,
    required this.accountId,
    required this.docType,
    required this.docTypeLabel,
    required this.originalFilename,
    required this.mimeType,
    required this.fileSize,
    required this.uploadedByRole,
    required this.status,
    this.adminComment,
    this.reviewedAt,
    this.createdAt,
  });

  bool get isPdf => mimeType == 'application/pdf';
  bool get isImage => mimeType.startsWith('image/');

  String get humanSize {
    if (fileSize >= 1024 * 1024) {
      return '${(fileSize / (1024 * 1024)).toStringAsFixed(1)} МБ';
    }
    if (fileSize >= 1024) {
      return '${(fileSize / 1024).toStringAsFixed(0)} КБ';
    }
    return '$fileSize Б';
  }

  factory ResidentDocumentItem.fromJson(Map<String, dynamic> j) =>
      ResidentDocumentItem(
        id: (j['id'] as num).toInt(),
        accountId: (j['account_id'] as num).toInt(),
        docType: '${j['doc_type'] ?? 'other'}',
        docTypeLabel: '${j['doc_type_label'] ?? j['doc_type'] ?? ''}',
        originalFilename: '${j['original_filename'] ?? 'document'}',
        mimeType: '${j['mime_type'] ?? 'application/octet-stream'}',
        fileSize: (j['file_size'] as num?)?.toInt() ?? 0,
        uploadedByRole: '${j['uploaded_by_role'] ?? 'resident'}',
        status: '${j['status'] ?? 'pending'}',
        adminComment: j['admin_comment'] as String?,
        reviewedAt: j['reviewed_at'] as String?,
        createdAt: j['created_at'] as String?,
      );
}

class DossierCompleteness {
  final int percent;
  final int filledCount;
  final int totalCount;
  final List<String> missingFields;
  final List<String> missingDocs;

  const DossierCompleteness({
    required this.percent,
    required this.filledCount,
    required this.totalCount,
    required this.missingFields,
    required this.missingDocs,
  });

  factory DossierCompleteness.fromJson(Map<String, dynamic> j) =>
      DossierCompleteness(
        percent: (j['percent'] as num?)?.toInt() ?? 0,
        filledCount: (j['filled_count'] as num?)?.toInt() ?? 0,
        totalCount: (j['total_count'] as num?)?.toInt() ?? 0,
        missingFields: (j['missing_fields'] as List? ?? const [])
            .map((e) => '$e')
            .toList(),
        missingDocs: (j['missing_docs'] as List? ?? const [])
            .map((e) => '$e')
            .toList(),
      );
}

class ResidentDossierBundle {
  final DossierAccountBrief account;
  final ResidentDossierProfile profile;
  final List<ResidentDocumentItem> documents;
  final DossierCompleteness completeness;
  final bool unverifiedWarning;
  final List<DossierCodeLabel> docTypes;
  final List<DossierCodeLabel> ownershipTypes;
  final int maxFileSizeBytes;
  final int maxDocsPerAccount;

  const ResidentDossierBundle({
    required this.account,
    required this.profile,
    required this.documents,
    required this.completeness,
    required this.unverifiedWarning,
    required this.docTypes,
    required this.ownershipTypes,
    this.maxFileSizeBytes = 15 * 1024 * 1024,
    this.maxDocsPerAccount = 30,
  });

  factory ResidentDossierBundle.fromJson(Map<String, dynamic> j) =>
      ResidentDossierBundle(
        account: DossierAccountBrief.fromJson(
          (j['account'] as Map).cast<String, dynamic>(),
        ),
        profile: ResidentDossierProfile.fromJson(
          (j['profile'] as Map).cast<String, dynamic>(),
        ),
        documents: (j['documents'] as List? ?? const [])
            .map((e) => ResidentDocumentItem.fromJson(
                  (e as Map).cast<String, dynamic>(),
                ))
            .toList(),
        completeness: DossierCompleteness.fromJson(
          (j['completeness'] as Map? ?? const {}).cast<String, dynamic>(),
        ),
        unverifiedWarning: j['unverified_warning'] == true,
        docTypes: (j['doc_types'] as List?)
                ?.map((e) => DossierCodeLabel.fromJson(
                      (e as Map).cast<String, dynamic>(),
                    ))
                .toList() ??
            kDefaultDocTypes,
        ownershipTypes: (j['ownership_types'] as List?)
                ?.map((e) => DossierCodeLabel.fromJson(
                      (e as Map).cast<String, dynamic>(),
                    ))
                .toList() ??
            kDefaultOwnershipTypes,
        maxFileSizeBytes:
            (j['max_file_size_bytes'] as num?)?.toInt() ?? 15 * 1024 * 1024,
        maxDocsPerAccount: (j['max_docs_per_account'] as num?)?.toInt() ?? 30,
      );
}

class DossierQueueItem {
  final int accountId;
  final String accountNumber;
  final String? fio;
  final String? address;
  final String? locationName;
  final String reviewStatus;
  final bool pdConsentAccepted;
  final int completenessPercent;
  final int docsCount;
  final int pendingDocsCount;
  final String? updatedByResidentAt;

  const DossierQueueItem({
    required this.accountId,
    required this.accountNumber,
    this.fio,
    this.address,
    this.locationName,
    required this.reviewStatus,
    required this.pdConsentAccepted,
    required this.completenessPercent,
    required this.docsCount,
    required this.pendingDocsCount,
    this.updatedByResidentAt,
  });

  factory DossierQueueItem.fromJson(Map<String, dynamic> j) => DossierQueueItem(
        accountId: (j['account_id'] as num).toInt(),
        accountNumber: '${j['account_number'] ?? ''}',
        fio: j['fio'] as String?,
        address: j['address'] as String?,
        locationName: j['location_name'] as String?,
        reviewStatus: '${j['review_status'] ?? 'draft'}',
        pdConsentAccepted: j['pd_consent_accepted'] == true,
        completenessPercent: (j['completeness_percent'] as num?)?.toInt() ?? 0,
        docsCount: (j['docs_count'] as num?)?.toInt() ?? 0,
        pendingDocsCount: (j['pending_docs_count'] as num?)?.toInt() ?? 0,
        updatedByResidentAt: j['updated_by_resident_at'] as String?,
      );
}

class DossierQueuePage {
  final List<DossierQueueItem> items;
  final int total;
  final int pendingProfiles;
  final int pendingDocumentsAccounts;
  final int totalPendingAccounts;

  const DossierQueuePage({
    required this.items,
    required this.total,
    required this.pendingProfiles,
    required this.pendingDocumentsAccounts,
    required this.totalPendingAccounts,
  });

  factory DossierQueuePage.fromJson(Map<String, dynamic> j) {
    final counts = (j['counts'] as Map? ?? const {}).cast<String, dynamic>();
    return DossierQueuePage(
      items: (j['items'] as List? ?? const [])
          .map((e) =>
              DossierQueueItem.fromJson((e as Map).cast<String, dynamic>()))
          .toList(),
      total: (j['total'] as num?)?.toInt() ?? 0,
      pendingProfiles: (counts['pending_profiles'] as num?)?.toInt() ?? 0,
      pendingDocumentsAccounts:
          (counts['pending_documents_accounts'] as num?)?.toInt() ?? 0,
      totalPendingAccounts:
          (counts['total_pending_accounts'] as num?)?.toInt() ?? 0,
    );
  }
}
