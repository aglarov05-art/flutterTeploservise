import 'package:json_annotation/json_annotation.dart';

import '../utils/api_json.dart';

part 'gis_pretrial_models.g.dart';

const gisAnswerSeparator = '\n\n========================================\n\n';

/// Совпадает с серверным объединением ответа и уведомления для колонки B.
String composeGisAnswer(
  String operatorText,
  String? pretrialText, {
  String separator = gisAnswerSeparator,
}) => [
  operatorText.trim(),
  pretrialText?.trim() ?? '',
].where((part) => part.isNotEmpty).join(separator);

@JsonSerializable(fieldRename: FieldRename.snake, createToJson: false)
class GisPretrialAccount {
  final int id;
  final String accountNumber;
  final String fio;
  final String address;

  const GisPretrialAccount({
    required this.id,
    required this.accountNumber,
    this.fio = '',
    this.address = '',
  });

  factory GisPretrialAccount.fromJson(Map<String, dynamic> json) =>
      _$GisPretrialAccountFromJson(json);
}

@JsonSerializable(fieldRename: FieldRename.snake, createToJson: false)
class GisPretrialWarning {
  final String code;
  final String severity;
  final String message;

  const GisPretrialWarning({
    required this.code,
    required this.severity,
    required this.message,
  });

  factory GisPretrialWarning.fromJson(Map<String, dynamic> json) =>
      _$GisPretrialWarningFromJson(json);
}

double _amount(Object? raw) =>
    asDoubleOrNull(raw) ??
    (throw const FormatException('Некорректная сумма задолженности'));

@JsonSerializable(fieldRename: FieldRename.snake, createToJson: false)
class GisPretrialServiceItem {
  final String service;
  @JsonKey(fromJson: _amount)
  final double amount;

  const GisPretrialServiceItem({required this.service, required this.amount});

  factory GisPretrialServiceItem.fromJson(Map<String, dynamic> json) =>
      _$GisPretrialServiceItemFromJson(json);
}

@JsonSerializable(fieldRename: FieldRename.snake, createToJson: false)
class GisPretrialPreview {
  final bool eligible;
  final bool stale;
  final String? reason;
  final GisPretrialAccount? accountSummary;
  final List<GisPretrialAccount> candidates;
  @JsonKey(fromJson: _amount)
  final double debtAmount;
  final String? periodDate;
  final List<GisPretrialServiceItem> serviceBreakdown;
  final String noticeDate;
  final String defaultDeadline;
  final String? deadline;
  final bool includeBreakdown;
  final String? pretrialTextPreview;
  final int pretrialTextLength;
  final int maxAnswerLen;
  final int reviewAnswerLen;
  final int remainingCharsForOperator;
  final List<GisPretrialWarning> warnings;
  final String answerSeparator;
  final Map<String, dynamic>? attachment;

  const GisPretrialPreview({
    required this.eligible,
    this.stale = false,
    this.reason,
    this.accountSummary,
    this.candidates = const [],
    this.debtAmount = 0,
    this.periodDate,
    this.serviceBreakdown = const [],
    this.noticeDate = '',
    this.defaultDeadline = '',
    this.deadline,
    this.includeBreakdown = true,
    this.pretrialTextPreview,
    this.pretrialTextLength = 0,
    this.maxAnswerLen = 10000,
    this.reviewAnswerLen = 4000,
    this.remainingCharsForOperator = 10000,
    this.warnings = const [],
    this.answerSeparator = gisAnswerSeparator,
    this.attachment,
  });

  factory GisPretrialPreview.fromJson(Map<String, dynamic> json) =>
      _$GisPretrialPreviewFromJson(json);

  String composeAnswer(String operatorText) => composeGisAnswer(
    operatorText,
    pretrialTextPreview,
    separator: answerSeparator,
  );
}
