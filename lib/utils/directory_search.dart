import '../models/location_models.dart';
import 'address_search_helper.dart';

export 'address_search_helper.dart' show AddressSearchQuery;

typedef DirectoryRow = Map<String, dynamic>;

/// Some invoices store only the apartment in the address, with the
/// building separately. Keep the two together for a query such as 25а.10.
String accountAddress(String? location, String? address) {
  final house = location?.trim() ?? '';
  final unit = address?.trim() ?? '';
  if (unit.isEmpty) return house;
  if (house.isEmpty || unit.contains(house)) return unit;
  return '$house, $unit';
}

/// Use the same searchable fields for a local picker, a real-time update,
/// and an offline result. Compile the query once, outside the row loop.
extension DirectorySearch on AddressSearchQuery {
  double houseScore(SavedLocationResponse house) => score(
    house.name,
    extra: [house.managementCompanyName],
    identifiers: [house.cadastralNumber, house.fiasHouseGuid, house.gisUniqueNumber],
  );

  List<SavedLocationResponse> houses(
    Iterable<SavedLocationResponse> rows, {
    Map<int, String>? boilers,
  }) => ranked(
    rows,
    (h) => h.name,
    extra: (h) => [h.managementCompanyName, boilers?[h.boilerHouseId]],
    identifiers: (h) => [h.cadastralNumber, h.fiasHouseGuid, h.gisUniqueNumber],
  );

  List<DirectoryRow> houseRows(
    Iterable<DirectoryRow> rows, {
    Map<int, String>? boilers,
  }) => ranked(
    rows,
    (h) => (h['name'] ?? h['address'] ?? '').toString(),
    extra: (h) => [
      h['address']?.toString(),
      h['management_company_name']?.toString(),
      boilers?[h['boiler_house_id']],
    ],
    identifiers: (h) => [
      h['cadastral_number']?.toString(),
      h['fias_house_guid']?.toString(),
      h['gis_unique_number']?.toString(),
    ],
  );

  List<DirectoryRow> accounts(Iterable<DirectoryRow> rows) =>
      ranked(rows, _address, extra: _names, identifiers: _numbers);

  bool matchesAccount(DirectoryRow row) =>
      isEmpty ||
      matches(_address(row), extra: _names(row), identifiers: _numbers(row));

  static String _address(DirectoryRow row) => accountAddress(
    row['location_name']?.toString(),
    (row['address_with_apt'] ?? row['address'])?.toString(),
  );

  static Iterable<String?> _names(DirectoryRow row) => [
    row['fio']?.toString(),
    row['location_name']?.toString(),
    if (row['address_with_apt'] != null) row['address']?.toString(),
  ];

  static Iterable<String?> _numbers(DirectoryRow row) => [
    row['account_number']?.toString(),
    row['jku_identifier']?.toString(),
    row['gis_els']?.toString(),
    row['gis_premises_number']?.toString(),
    row['gis_premise_unique_number']?.toString(),
  ];
}
