import '../models/location_models.dart';
import 'directory_search.dart';

/// Only for complete local menus. A page cannot describe the available kinds.
class HouseRowSearch {
  HouseRowSearch(this.all);

  final List<DirectoryRow> all;
  late final _byKind = _group();
  late final kinds = _byKind.keys.toSet();

  Map<HouseBuildingKind, List<DirectoryRow>> _group() {
    final groups = <HouseBuildingKind, List<DirectoryRow>>{};
    for (final row in all) {
      final kind = HouseBuildingKind.fromGis(row['gis_house_kind']);
      (groups[kind] ??= []).add(row);
    }
    return groups;
  }

  List<DirectoryRow> search(
    String text,
    HouseBuildingKind? kind, {
    Map<int, String>? boilers,
  }) {
    final rows = kind == null ? all : _byKind[kind] ?? const <DirectoryRow>[];
    if (text.trim().isEmpty) return rows;
    return AddressSearchQuery(text).houseRows(rows, boilers: boilers);
  }
}
