part of 'finance_audit.dart';

const _addressKeys = {
  'account_number',
  'account_id',
  'location_id',
  'location_name',
  'address',
  'apartment',
  'apartment_number',
  'gis_premises_number',
  'gis_premises_type',
  'gis_room_number',
};

class PaymentAuditAddress {
  const PaymentAuditAddress(this.fields, this.summary, {required this.current});

  final List<JournalField> fields;
  final String? summary;
  final bool current;
}

// В старых адресах номер квартиры часто указан только в конце строки.
// Номер дома без явного обозначения квартиры за её номер не принимаем.
final _premisesSuffix = RegExp(
  r'(?:^|[,\s]+)(кв(?:артира)?|пом(?:ещение)?)\.?\s*№?\s*(\d+[\dА-Яа-яЁёA-Za-z/-]*)\s*$',
  caseSensitive: false,
);

PaymentAuditAddress? _paymentAddress(Map<String, dynamic> data) {
  final reference = data['account_reference'];
  final current =
      reference is Map &&
      !const [
        'address',
        'location_name',
        'gis_premises_number',
        'apartment_number',
        'apartment',
        'gis_room_number',
      ].any((key) => _text(data[key]) != null);
  final source = current ? reference : data;
  final account =
      _text(data['account_number']) ?? _text(source['account_number']);
  final house = _text(source['location_name']);
  final address = _text(source['address']);
  final room = _text(source['gis_room_number']);
  final suffix = address == null ? null : _premisesSuffix.firstMatch(address);
  final number =
      _text(source['gis_premises_number']) ??
      _text(source['apartment_number']) ??
      _text(source['apartment']) ??
      suffix?[2];
  final nonResidential =
      _text(source['gis_premises_type'])?.toLowerCase().contains('нежил') ==
      true;
  final premises =
      nonResidential || suffix?[1]?.toLowerCase().startsWith('пом') == true;
  final street = suffix != null && suffix[2] == number
      ? _text(address!.substring(0, suffix.start))
      : address;
  final fields = <JournalField>[
    if (account != null)
      JournalField('Лицевой счёт', account)
    else if (data['account_id'] is int)
      JournalField('Номер счёта в системе', '${data['account_id']}'),
    if (house != null)
      JournalField('Дом', house)
    else if (street == null && data['location_id'] is int)
      JournalField('Номер дома в системе', '${data['location_id']}'),
    if (street != null && street != house)
      JournalField(house == null && suffix != null ? 'Дом' : 'Адрес', street),
    if (number != null)
      JournalField(
        nonResidential
            ? 'Нежилое помещение'
            : premises
            ? 'Помещение'
            : 'Квартира',
        number,
      ),
    if (room != null) JournalField('Комната', room),
  ];
  if (fields.isEmpty) return null;
  final parts = [
    house ?? street,
    if (number != null) '${premises ? 'пом.' : 'кв.'} $number',
    if (room != null) 'комн. $room',
  ].nonNulls;
  return PaymentAuditAddress(
    fields,
    current || parts.isEmpty ? null : parts.join(', '),
    current: current,
  );
}
