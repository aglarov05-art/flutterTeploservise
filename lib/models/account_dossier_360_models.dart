import '../utils/api_json.dart';
import 'whatsapp_broadcast_models.dart';

class AccountDossier360Response {
  final Account360Header account;
  final Account360ResidentProfile residentProfile;
  final Account360PaymentDiscipline paymentDiscipline;
  final Account360AppealsSummary appealsSummary;
  final List<Account360AppealItem> appeals;
  final Account360OrgActions orgActions;

  const AccountDossier360Response({
    required this.account,
    required this.residentProfile,
    required this.paymentDiscipline,
    required this.appealsSummary,
    required this.appeals,
    required this.orgActions,
  });

  factory AccountDossier360Response.fromJson(Map<String, dynamic> json) {
    return AccountDossier360Response(
      account: Account360Header.fromJson(
        (json['account'] as Map?)?.cast<String, dynamic>() ?? const {},
      ),
      residentProfile: Account360ResidentProfile.fromJson(
        (json['resident_profile'] as Map?)?.cast<String, dynamic>() ?? const {},
      ),
      paymentDiscipline: Account360PaymentDiscipline.fromJson(
        (json['payment_discipline'] as Map?)?.cast<String, dynamic>() ??
            const {},
      ),
      appealsSummary: Account360AppealsSummary.fromJson(
        (json['appeals_summary'] as Map?)?.cast<String, dynamic>() ?? const {},
      ),
      appeals: ((json['appeals'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => Account360AppealItem.fromJson(e.cast<String, dynamic>()))
          .toList(),
      orgActions: Account360OrgActions.fromJson(
        (json['org_actions'] as Map?)?.cast<String, dynamic>() ?? const {},
      ),
    );
  }
}

class PossibleOtherResidentItem {
  final String fio;
  final String? phone;
  final String? email;
  final String? source;
  final int appealsCount;
  final String? firstSeenAt;
  final String? lastSeenAt;
  final String? note;

  const PossibleOtherResidentItem({
    required this.fio,
    this.phone,
    this.email,
    this.source,
    this.appealsCount = 1,
    this.firstSeenAt,
    this.lastSeenAt,
    this.note,
  });

  factory PossibleOtherResidentItem.fromJson(Map<String, dynamic> json) {
    return PossibleOtherResidentItem(
      fio: json['fio']?.toString() ?? '',
      phone: json['phone']?.toString(),
      email: json['email']?.toString(),
      source: json['source']?.toString(),
      appealsCount: asIntOrNull(json['appeals_count']) ?? 1,
      firstSeenAt: json['first_seen_at']?.toString(),
      lastSeenAt: json['last_seen_at']?.toString(),
      note: json['note']?.toString(),
    );
  }
}

class Account360Header {
  final int id;
  final String accountNumber;
  final String? fio;
  final String? address;
  final int? locationId;
  final String? locationName;
  final String? phone;
  final String? phoneDisplay;
  final String? email;
  final double? area;
  final double? livingArea;
  final double? heatedArea;
  final int? residentsCount;
  final String? serviceType;
  final String? status;
  final String? jkuIdentifier;
  final String? gisEls;
  final String? cadastralNumber;
  final String? gisPremisesNumber;
  final String? gisEntranceNumber;
  final List<AccountPhoneItem> extraPhones;
  final List<PossibleOtherResidentItem> possibleOtherResidents;

  const Account360Header({
    required this.id,
    required this.accountNumber,
    this.fio,
    this.address,
    this.locationId,
    this.locationName,
    this.phone,
    this.phoneDisplay,
    this.email,
    this.area,
    this.livingArea,
    this.heatedArea,
    this.residentsCount,
    this.serviceType,
    this.status,
    this.jkuIdentifier,
    this.gisEls,
    this.cadastralNumber,
    this.gisPremisesNumber,
    this.gisEntranceNumber,
    this.extraPhones = const [],
    this.possibleOtherResidents = const [],
  });

  factory Account360Header.fromJson(Map<String, dynamic> json) {
    return Account360Header(
      id: asIntOrNull(json['id']) ?? 0,
      accountNumber: json['account_number']?.toString() ?? '—',
      fio: json['fio']?.toString(),
      address: json['address']?.toString(),
      locationId: asIntOrNull(json['location_id']),
      locationName: json['location_name']?.toString(),
      phone: json['phone']?.toString(),
      phoneDisplay: json['phone_display']?.toString(),
      email: json['email']?.toString(),
      area: asDoubleOrNull(json['area']),
      livingArea: asDoubleOrNull(json['living_area']),
      heatedArea: asDoubleOrNull(json['heated_area']),
      residentsCount: asIntOrNull(json['residents_count']),
      serviceType: json['service_type']?.toString(),
      status: json['status']?.toString(),
      jkuIdentifier: json['jku_identifier']?.toString(),
      gisEls: json['gis_els']?.toString(),
      cadastralNumber: json['cadastral_number']?.toString(),
      gisPremisesNumber: json['gis_premises_number']?.toString(),
      gisEntranceNumber: json['gis_entrance_number']?.toString(),
      extraPhones: ((json['extra_phones'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => AccountPhoneItem.fromJson(e.cast<String, dynamic>()))
          .toList(),
      possibleOtherResidents:
          ((json['possible_other_residents'] as List?) ?? const [])
              .whereType<Map>()
              .map(
                (e) => PossibleOtherResidentItem.fromJson(
                  e.cast<String, dynamic>(),
                ),
              )
              .where((e) => e.fio.isNotEmpty)
              .toList(),
    );
  }
}

class Account360ResidentProfile {
  final bool exists;
  final String? reviewStatus;
  final String? fullName;
  final String? birthDate;
  final String? birthPlace;
  final String? passportSeries;
  final String? passportNumber;
  final String? passportIssuedBy;
  final String? passportIssueDate;
  final String? passportDepartmentCode;
  final String? snils;
  final String? inn;
  final String? phone;
  final String? email;
  final String? registrationAddress;
  final String? actualAddress;
  final String? cadastralNumber;
  final String? egrnNumber;
  final int documentsCount;
  final bool courtReady;
  final List<String> missingCourtFields;
  final List<String> missingCourtLabels;

  const Account360ResidentProfile({
    this.exists = false,
    this.reviewStatus,
    this.fullName,
    this.birthDate,
    this.birthPlace,
    this.passportSeries,
    this.passportNumber,
    this.passportIssuedBy,
    this.passportIssueDate,
    this.passportDepartmentCode,
    this.snils,
    this.inn,
    this.phone,
    this.email,
    this.registrationAddress,
    this.actualAddress,
    this.cadastralNumber,
    this.egrnNumber,
    this.documentsCount = 0,
    this.courtReady = false,
    this.missingCourtFields = const [],
    this.missingCourtLabels = const [],
  });

  factory Account360ResidentProfile.fromJson(Map<String, dynamic> json) {
    return Account360ResidentProfile(
      exists: json['exists'] == true,
      reviewStatus: json['review_status']?.toString(),
      fullName: json['full_name']?.toString(),
      birthDate: json['birth_date']?.toString(),
      birthPlace: json['birth_place']?.toString(),
      passportSeries: json['passport_series']?.toString(),
      passportNumber: json['passport_number']?.toString(),
      passportIssuedBy: json['passport_issued_by']?.toString(),
      passportIssueDate: json['passport_issue_date']?.toString(),
      passportDepartmentCode: json['passport_department_code']?.toString(),
      snils: json['snils']?.toString(),
      inn: json['inn']?.toString(),
      phone: json['phone']?.toString(),
      email: json['email']?.toString(),
      registrationAddress: json['registration_address']?.toString(),
      actualAddress: json['actual_address']?.toString(),
      cadastralNumber: json['cadastral_number']?.toString(),
      egrnNumber: json['egrn_number']?.toString(),
      documentsCount: asIntOrNull(json['documents_count']) ?? 0,
      courtReady: json['court_ready'] == true,
      missingCourtFields: ((json['missing_court_fields'] as List?) ?? const [])
          .map((e) => e.toString())
          .toList(),
      missingCourtLabels: ((json['missing_court_labels'] as List?) ?? const [])
          .map((e) => e.toString())
          .toList(),
    );
  }
}

class Account360MonthRow {
  final int id;
  final String? periodDate;
  final String? periodLabel;
  final double debtStart;
  final double charged;
  final double paid;
  final double recalc;
  final double debtEnd;

  const Account360MonthRow({
    required this.id,
    this.periodDate,
    this.periodLabel,
    required this.debtStart,
    required this.charged,
    required this.paid,
    required this.recalc,
    required this.debtEnd,
  });

  factory Account360MonthRow.fromJson(Map<String, dynamic> json) {
    return Account360MonthRow(
      id: asIntOrNull(json['id']) ?? 0,
      periodDate: json['period_date']?.toString(),
      periodLabel: json['period_label']?.toString(),
      debtStart: asDoubleOrNull(json['debt_start']) ?? 0.0,
      charged: asDoubleOrNull(json['charged']) ?? 0.0,
      paid: asDoubleOrNull(json['paid']) ?? 0.0,
      recalc: asDoubleOrNull(json['recalc']) ?? 0.0,
      debtEnd: asDoubleOrNull(json['debt_end']) ?? 0.0,
    );
  }
}

class Account360PaymentItem {
  final String? date;
  final double amount;
  final String source;
  final String sourceLabel;
  final String? service;
  final String? note;

  const Account360PaymentItem({
    this.date,
    required this.amount,
    required this.source,
    required this.sourceLabel,
    this.service,
    this.note,
  });

  factory Account360PaymentItem.fromJson(Map<String, dynamic> json) {
    return Account360PaymentItem(
      date: json['date']?.toString(),
      amount: asDoubleOrNull(json['amount']) ?? 0.0,
      source: json['source']?.toString() ?? 'cashier',
      sourceLabel: json['source_label']?.toString() ?? 'Оплата',
      service: json['service']?.toString(),
      note: json['note']?.toString(),
    );
  }
}

class Account360PaymentDiscipline {
  final String statusCode;
  final String statusLabel;
  final double currentDebt;
  final String? latestPeriod;
  final double totalCharged12m;
  final double totalPaid12m;
  final double collectionRate12m;
  final int monthsAnalyzed;
  final int monthsWithPayment12m;
  final int consecutiveUnpaidMonths;
  final String? lastPaymentDate;
  final double? lastPaymentAmount;
  final List<Account360MonthRow> monthlyHistory;
  final List<Account360PaymentItem> recentPayments;

  const Account360PaymentDiscipline({
    required this.statusCode,
    required this.statusLabel,
    required this.currentDebt,
    this.latestPeriod,
    required this.totalCharged12m,
    required this.totalPaid12m,
    required this.collectionRate12m,
    required this.monthsAnalyzed,
    required this.monthsWithPayment12m,
    required this.consecutiveUnpaidMonths,
    this.lastPaymentDate,
    this.lastPaymentAmount,
    this.monthlyHistory = const [],
    this.recentPayments = const [],
  });

  factory Account360PaymentDiscipline.fromJson(Map<String, dynamic> json) {
    return Account360PaymentDiscipline(
      statusCode: json['status_code']?.toString() ?? 'no_data',
      statusLabel: json['status_label']?.toString() ?? 'Нет данных',
      currentDebt: asDoubleOrNull(json['current_debt']) ?? 0.0,
      latestPeriod: json['latest_period']?.toString(),
      totalCharged12m: asDoubleOrNull(json['total_charged_12m']) ?? 0.0,
      totalPaid12m: asDoubleOrNull(json['total_paid_12m']) ?? 0.0,
      collectionRate12m:
          asDoubleOrNull(json['collection_rate_12m']) ?? 0.0,
      monthsAnalyzed: asIntOrNull(json['months_analyzed']) ?? 0,
      monthsWithPayment12m:
          asIntOrNull(json['months_with_payment_12m']) ?? 0,
      consecutiveUnpaidMonths:
          asIntOrNull(json['consecutive_unpaid_months']) ?? 0,
      lastPaymentDate: json['last_payment_date']?.toString(),
      lastPaymentAmount: asDoubleOrNull(json['last_payment_amount']),
      monthlyHistory: ((json['monthly_history'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => Account360MonthRow.fromJson(e.cast<String, dynamic>()))
          .toList(),
      recentPayments: ((json['recent_payments'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => Account360PaymentItem.fromJson(e.cast<String, dynamic>()))
          .toList(),
    );
  }
}

class Account360ThemeCount {
  final String theme;
  final int count;

  const Account360ThemeCount({required this.theme, required this.count});

  factory Account360ThemeCount.fromJson(Map<String, dynamic> json) {
    return Account360ThemeCount(
      theme: json['theme']?.toString() ?? 'Без темы',
      count: asIntOrNull(json['count']) ?? 0,
    );
  }
}

class Account360AppealsSummary {
  final int totalCount;
  final int last12mCount;
  final int last90dCount;
  final int openCount;
  final int resolvedCount;
  final int answeredCount;
  final int collectiveCount;
  final double avgPerMonth;
  final double? avgDaysBetween;
  final String activityLevel;
  final String activityLabel;
  final String? firstAppealDate;
  final String? lastAppealDate;
  final List<Account360ThemeCount> topThemes;

  const Account360AppealsSummary({
    required this.totalCount,
    required this.last12mCount,
    required this.last90dCount,
    required this.openCount,
    required this.resolvedCount,
    required this.answeredCount,
    required this.collectiveCount,
    required this.avgPerMonth,
    this.avgDaysBetween,
    required this.activityLevel,
    required this.activityLabel,
    this.firstAppealDate,
    this.lastAppealDate,
    this.topThemes = const [],
  });

  factory Account360AppealsSummary.fromJson(Map<String, dynamic> json) {
    return Account360AppealsSummary(
      totalCount: asIntOrNull(json['total_count']) ?? 0,
      last12mCount: asIntOrNull(json['last_12m_count']) ?? 0,
      last90dCount: asIntOrNull(json['last_90d_count']) ?? 0,
      openCount: asIntOrNull(json['open_count']) ?? 0,
      resolvedCount: asIntOrNull(json['resolved_count']) ?? 0,
      answeredCount: asIntOrNull(json['answered_count']) ?? 0,
      collectiveCount: asIntOrNull(json['collective_count']) ?? 0,
      avgPerMonth: asDoubleOrNull(json['avg_per_month']) ?? 0.0,
      avgDaysBetween: asDoubleOrNull(json['avg_days_between']),
      activityLevel: json['activity_level']?.toString() ?? 'none',
      activityLabel: json['activity_label']?.toString() ?? 'Жалоб нет',
      firstAppealDate: json['first_appeal_date']?.toString(),
      lastAppealDate: json['last_appeal_date']?.toString(),
      topThemes: ((json['top_themes'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => Account360ThemeCount.fromJson(e.cast<String, dynamic>()))
          .toList(),
    );
  }
}

class Account360AppealItem {
  final int id;
  final String? gisAppealGuid;
  final String? gisAppealNumber;
  final String? appealDate;
  final String? createdAt;
  final String title;
  final String theme;
  final String? themeName;
  final String? themeOther;
  final String status;
  final String? gisAppealStatus;
  final String? dueDate;
  final bool collective;
  final String? address;
  final String? premisesNumber;
  final String? applicantFio;
  final String? applicantOrg;
  final String? applicantPhone;
  final String? applicantPhoneDisplay;
  final String? applicantEmail;
  final String? applicantInn;
  final String? applicantAddress;
  final String text;
  final String? answerText;
  final String? answerAt;
  final String? answerExecutorName;

  const Account360AppealItem({
    required this.id,
    this.gisAppealGuid,
    this.gisAppealNumber,
    this.appealDate,
    this.createdAt,
    required this.title,
    required this.theme,
    this.themeName,
    this.themeOther,
    required this.status,
    this.gisAppealStatus,
    this.dueDate,
    this.collective = false,
    this.address,
    this.premisesNumber,
    this.applicantFio,
    this.applicantOrg,
    this.applicantPhone,
    this.applicantPhoneDisplay,
    this.applicantEmail,
    this.applicantInn,
    this.applicantAddress,
    required this.text,
    this.answerText,
    this.answerAt,
    this.answerExecutorName,
  });

  factory Account360AppealItem.fromJson(Map<String, dynamic> json) {
    return Account360AppealItem(
      id: asIntOrNull(json['id']) ?? 0,
      gisAppealGuid: json['gis_appeal_guid']?.toString(),
      gisAppealNumber: json['gis_appeal_number']?.toString(),
      appealDate: json['appeal_date']?.toString(),
      createdAt: json['created_at']?.toString(),
      title: json['title']?.toString() ?? 'Обращение ГИС ЖКХ',
      theme: json['theme']?.toString() ?? 'Без темы',
      themeName: json['theme_name']?.toString(),
      themeOther: json['theme_other']?.toString(),
      status: json['status']?.toString() ?? 'open',
      gisAppealStatus: json['gis_appeal_status']?.toString(),
      dueDate: json['due_date']?.toString(),
      collective: json['collective'] == true,
      address: json['address']?.toString(),
      premisesNumber: json['premises_number']?.toString(),
      applicantFio: json['applicant_fio']?.toString(),
      applicantOrg: json['applicant_org']?.toString(),
      applicantPhone: json['applicant_phone']?.toString(),
      applicantPhoneDisplay: json['applicant_phone_display']?.toString(),
      applicantEmail: json['applicant_email']?.toString(),
      applicantInn: json['applicant_inn']?.toString(),
      applicantAddress: json['applicant_address']?.toString(),
      text: json['text']?.toString() ?? '',
      answerText: json['answer_text']?.toString(),
      answerAt: json['answer_at']?.toString(),
      answerExecutorName: json['answer_executor_name']?.toString(),
    );
  }
}

class Account360TimelineItem {
  final String type;
  final String? date;
  final String title;
  final String subtitle;
  final String? badge;
  final int? refId;

  const Account360TimelineItem({
    required this.type,
    this.date,
    required this.title,
    required this.subtitle,
    this.badge,
    this.refId,
  });

  factory Account360TimelineItem.fromJson(Map<String, dynamic> json) {
    return Account360TimelineItem(
      type: json['type']?.toString() ?? 'event',
      date: json['date']?.toString(),
      title: json['title']?.toString() ?? '',
      subtitle: json['subtitle']?.toString() ?? '',
      badge: json['badge']?.toString(),
      refId: asIntOrNull(json['ref_id']),
    );
  }
}

class Account360OrgActions {
  final Map<String, dynamic>? legalCase;
  final Map<String, dynamic> promisesSummary;
  final List<Map<String, dynamic>> promises;
  final int debtNoticesCount;
  final List<Map<String, dynamic>> debtNotices;
  final List<Map<String, dynamic>> whatsappDialogs;
  final List<Map<String, dynamic>> recalcs;
  final List<Account360TimelineItem> timeline;

  const Account360OrgActions({
    this.legalCase,
    this.promisesSummary = const {},
    this.promises = const [],
    this.debtNoticesCount = 0,
    this.debtNotices = const [],
    this.whatsappDialogs = const [],
    this.recalcs = const [],
    this.timeline = const [],
  });

  factory Account360OrgActions.fromJson(Map<String, dynamic> json) {
    return Account360OrgActions(
      legalCase: (json['legal_case'] as Map?)?.cast<String, dynamic>(),
      promisesSummary:
          (json['promises_summary'] as Map?)?.cast<String, dynamic>() ??
              const {},
      promises: ((json['promises'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .toList(),
      debtNoticesCount: asIntOrNull(json['debt_notices_count']) ?? 0,
      debtNotices: ((json['debt_notices'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .toList(),
      whatsappDialogs: ((json['whatsapp_dialogs'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .toList(),
      recalcs: ((json['recalcs'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .toList(),
      timeline: ((json['timeline'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => Account360TimelineItem.fromJson(e.cast<String, dynamic>()))
          .toList(),
    );
  }
}

class GisAppealsEnrichResult {
  final int scanned;
  final int accountsMatched;
  final int accountsEnriched;
  final Map<String, int> fieldsFilled;

  const GisAppealsEnrichResult({
    required this.scanned,
    required this.accountsMatched,
    required this.accountsEnriched,
    required this.fieldsFilled,
  });

  String get summary => scanned == 0
      ? 'В журнале нет обращений ГИС ЖКХ для разбора. Сначала загрузите обращения из файла.'
      : 'Проверено обращений: $scanned · привязано к Л/С: $accountsMatched · обновлено Л/С: $accountsEnriched';

  factory GisAppealsEnrichResult.fromJson(Map<String, dynamic> json) {
    final rawFields = (json['fields_filled'] as Map?) ?? const {};
    return GisAppealsEnrichResult(
      scanned: asIntOrNull(json['scanned']) ?? 0,
      accountsMatched: asIntOrNull(json['accounts_matched']) ?? 0,
      accountsEnriched: asIntOrNull(json['accounts_enriched']) ?? 0,
      fieldsFilled: {
        for (final entry in rawFields.entries)
          entry.key.toString(): asIntOrNull(entry.value) ?? 0,
      },
    );
  }
}
