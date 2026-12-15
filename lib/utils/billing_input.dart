import 'package:flutter/material.dart';

import 'money_format.dart';

/// Accept Russian thousands separators only in complete groups. In particular,
/// a typo such as "1 2,5" must not silently become 12.5.
final _decimal = RegExp(
  r'^(?:\d+|\d{1,3}(?:[ \u00a0\u202f]\d{3})+)(?:[.,]\d+)?$',
);
final _integer = RegExp(r'^\d+$');

double? billingDecimal(String? input) {
  final text = input?.trim() ?? '';
  if (!_decimal.hasMatch(text)) return null;
  return parseMoneyInput(text.replaceAll('\u202f', ''));
}

int? billingPositiveInt(String? input) {
  final text = input?.trim() ?? '';
  if (!_integer.hasMatch(text)) return null;
  final value = int.tryParse(text);
  return value != null && value > 0 && value <= 2147483647 ? value : null;
}

String? validateBillingCount(String? input) =>
    billingPositiveInt(input) == null ? 'Введите целое число от 1' : null;

String? validateBillingAmount(String? input) => billingDecimal(input) == null
    ? 'Введите сумму от 0, например 123,45'
    : null;

String? validateBillingPercent(String? input) {
  final value = billingDecimal(input);
  return value == null || value > 100 ? 'Введите процент от 0 до 100' : null;
}

String? validateBillingDates(String start, String? end) {
  if (end == null || end.isEmpty) return null;
  return end.compareTo(start) < 0 ? 'Конец периода раньше начала' : null;
}

/// Long forms keep all fields mounted, including those outside the viewport.
bool validateBillingForm(GlobalKey<FormState> key) {
  final errors = key.currentState!.validateGranularly();
  if (errors.isEmpty) return true;
  final first = errors.first;
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (first.mounted) {
      Scrollable.ensureVisible(first.context, alignment: 0.3);
    }
  });
  return false;
}
