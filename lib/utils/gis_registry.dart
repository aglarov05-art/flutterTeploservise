import '../models/location_models.dart';

/// Происхождение данных о помещении. Не подставляем дату импорта или
/// устройства, если в реестре дата отсутствует или некорректна.
String? gisRegistrySourceLabel(Object? source, Object? date) {
  final label = switch (source) {
    'public' => 'Открытый реестр ГИС ЖКХ',
    'export' => 'Выгрузка ГИС ЖКХ',
    _ => null,
  };
  if (label == null || date is! String || date.length != 10) return label;
  final parsed = DateTime.tryParse('${date}T00:00:00Z');
  if (parsed == null || parsed.toIso8601String().substring(0, 10) != date) {
    return label;
  }
  return '$label · ${date.split('-').reversed.join('.')}';
}

/// Для реального ЛС остаётся обычная подпись с номером. ACC-id — заглушка
/// API, которая не должна становиться платёжным реквизитом при редактировании.
String? gisPremiseTitle({
  required Object? id,
  required Object? accountNumber,
  required Object? shortNumber,
  required Object? type,
  required Object? number,
}) {
  final account = accountNumber?.toString().trim() ?? '';
  if (account.isNotEmpty && (id == null || account != 'ACC-$id')) return null;
  final uid = shortNumber?.toString().trim() ?? '';
  if (uid.isNotEmpty) return 'ГИС № помещения $uid';
  final kind = switch (type?.toString().trim().toLowerCase()) {
    'жилое помещение' || 'жилое' || 'квартира' => 'Квартира',
    'нежилое помещение' || 'нежилое' => 'Нежилое помещение',
    'блок в доме блокированной застройки' => 'Блок',
    _ => 'Помещение',
  };
  final unit = number?.toString().trim() ?? '';
  return unit.isEmpty ? '$kind без номера' : '$kind № $unit';
}

String? gisPremiseRowTitle(Map<String, dynamic> row) => gisPremiseTitle(
  id: row['id'],
  accountNumber: row['account_number'],
  shortNumber: row['gis_premise_unique_number'],
  type: row['gis_premises_type'],
  number: row['gis_premises_number'],
);

extension AccountRegistryLabels on AccountResponse {
  String? get registrySourceLabel =>
      gisRegistrySourceLabel(gisRegistrySource, gisRegistryDate);
  String? get premiseTitle => gisPremiseTitle(
    id: id,
    accountNumber: accountNumber,
    shortNumber: gisPremiseUniqueNumber,
    type: gisPremisesType,
    number: gisPremisesNumber,
  );
}
