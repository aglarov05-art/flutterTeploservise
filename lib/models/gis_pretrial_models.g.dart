// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'gis_pretrial_models.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

GisPretrialAccount _$GisPretrialAccountFromJson(Map<String, dynamic> json) =>
    GisPretrialAccount(
      id: (json['id'] as num).toInt(),
      accountNumber: json['account_number'] as String,
      fio: json['fio'] as String? ?? '',
      address: json['address'] as String? ?? '',
    );

GisPretrialWarning _$GisPretrialWarningFromJson(Map<String, dynamic> json) =>
    GisPretrialWarning(
      code: json['code'] as String,
      severity: json['severity'] as String,
      message: json['message'] as String,
    );

GisPretrialServiceItem _$GisPretrialServiceItemFromJson(
  Map<String, dynamic> json,
) => GisPretrialServiceItem(
  service: json['service'] as String,
  amount: _amount(json['amount']),
);

GisPretrialPreview _$GisPretrialPreviewFromJson(
  Map<String, dynamic> json,
) => GisPretrialPreview(
  eligible: json['eligible'] as bool,
  stale: json['stale'] as bool? ?? false,
  reason: json['reason'] as String?,
  accountSummary: json['account_summary'] == null
      ? null
      : GisPretrialAccount.fromJson(
          json['account_summary'] as Map<String, dynamic>,
        ),
  candidates:
      (json['candidates'] as List<dynamic>?)
          ?.map((e) => GisPretrialAccount.fromJson(e as Map<String, dynamic>))
          .toList() ??
      const [],
  debtAmount: json['debt_amount'] == null ? 0 : _amount(json['debt_amount']),
  periodDate: json['period_date'] as String?,
  serviceBreakdown:
      (json['service_breakdown'] as List<dynamic>?)
          ?.map(
            (e) => GisPretrialServiceItem.fromJson(e as Map<String, dynamic>),
          )
          .toList() ??
      const [],
  noticeDate: json['notice_date'] as String? ?? '',
  defaultDeadline: json['default_deadline'] as String? ?? '',
  deadline: json['deadline'] as String?,
  includeBreakdown: json['include_breakdown'] as bool? ?? true,
  pretrialTextPreview: json['pretrial_text_preview'] as String?,
  pretrialTextLength: (json['pretrial_text_length'] as num?)?.toInt() ?? 0,
  maxAnswerLen: (json['max_answer_len'] as num?)?.toInt() ?? 10000,
  reviewAnswerLen: (json['review_answer_len'] as num?)?.toInt() ?? 4000,
  remainingCharsForOperator:
      (json['remaining_chars_for_operator'] as num?)?.toInt() ?? 10000,
  warnings:
      (json['warnings'] as List<dynamic>?)
          ?.map((e) => GisPretrialWarning.fromJson(e as Map<String, dynamic>))
          .toList() ??
      const [],
  answerSeparator: json['answer_separator'] as String? ?? gisAnswerSeparator,
  attachment: json['attachment'] as Map<String, dynamic>?,
);
