import 'dart:convert';
import 'cp1251.dart';

/// Результат локальной сборки банковского QR-кода по ГОСТ Р 56042-2014 (ST00011).
class OfflineQrResult {
  final String? qrString;
  final String? qrBytesBase64;
  final String? error;

  const OfflineQrResult({this.qrString, this.qrBytesBase64, this.error});

  bool get isValid => qrString != null && qrString!.isNotEmpty;
}

/// Локальный генератор QR-строки оплаты (ГОСТ Р 56042-2014, ST00011, CP1251).
///
/// Полностью повторяет серверный `build_qr_payload` из `_calc.py`, чтобы касса
/// могла формировать банковский QR-код на оплату даже при полном отсутствии сети
/// на основании кэшированных реквизитов организации.
class GostQrBuilder {
  GostQrBuilder._();

  static const _monthsRu = [
    '',
    'Январь',
    'Февраль',
    'Март',
    'Апрель',
    'Май',
    'Июнь',
    'Июль',
    'Август',
    'Сентябрь',
    'Октябрь',
    'Ноябрь',
    'Декабрь',
  ];

  static String _clean(Object? v) {
    if (v == null) return '';
    return v
        .toString()
        .replaceAll('|', ' ')
        .replaceAll('\r', '')
        .replaceAll('\n', ' ')
        .trim();
  }

  static OfflineQrResult build({
    required Map<String, dynamic>? orgRequisites,
    required String accountNumber,
    required double amountRub,
    String? periodDateIso,
  }) {
    if (orgRequisites == null || orgRequisites.isEmpty) {
      return const OfflineQrResult(
        error: 'Реквизиты организации не загружены в кэш — QR-код недоступен без сети',
      );
    }

    final orgName = _clean(orgRequisites['org_name'] ?? orgRequisites['name']);
    final personalAcc = _clean(orgRequisites['account_number']);
    final bankName = _clean(orgRequisites['bank_name']);
    final bic = _clean(orgRequisites['bik']);
    final corrAcc = _clean(orgRequisites['corr_account']);
    final inn = _clean(orgRequisites['inn']);
    final kpp = _clean(orgRequisites['kpp']);

    final missing = <String>[];
    if (orgName.isEmpty) missing.add('Наименование организации');
    if (personalAcc.isEmpty) missing.add('Расчётный счёт');
    if (bankName.isEmpty) missing.add('Наименование банка');
    if (bic.isEmpty) missing.add('БИК');
    if (corrAcc.isEmpty) missing.add('Корр. счёт');

    if (missing.isNotEmpty) {
      return OfflineQrResult(
        error: 'В реквизитах организации не заполнено: ${missing.join(', ')}',
      );
    }

    var periodStr = '';
    var periodMmYyyy = '';
    if (periodDateIso != null && periodDateIso.isNotEmpty) {
      final dt = DateTime.tryParse(periodDateIso);
      if (dt != null) {
        periodStr = '${_monthsRu[dt.month]} ${dt.year}';
        periodMmYyyy = '${dt.month.toString().padLeft(2, '0')}.${dt.year}';
      }
    }

    final sumKopecks = (amountRub <= 0 ? 0 : (amountRub * 100).round());
    final cleanAcc = _clean(accountNumber);

    final parts = <String>[
      'ST00011',
      'Name=$orgName',
      'PersonalAcc=$personalAcc',
      'BankName=$bankName',
      'BIC=$bic',
      'CorrespAcc=$corrAcc',
      if (inn.isNotEmpty) 'PayeeINN=$inn',
      if (kpp.isNotEmpty) 'KPP=$kpp',
      if (cleanAcc.isNotEmpty) 'PersAcc=$cleanAcc',
      if (periodMmYyyy.isNotEmpty) 'PaymPeriod=$periodMmYyyy',
      'Sum=$sumKopecks',
      'Purpose=${_clean('Оплата ЖКУ л/с $cleanAcc${periodStr.isNotEmpty ? ' за $periodStr' : ''}')}',
    ];

    final qrString = parts.join('|');
    final bytes = cp1251Encode(qrString);
    return OfflineQrResult(
      qrString: qrString,
      qrBytesBase64: base64Encode(bytes),
    );
  }
}
