/// The list of houses is independent of the set of points on the map.
/// Legacy GIS imports used one placeholder coordinate for every address.
const gisPlaceholderLatitude = 42.956171682544;
const gisPlaceholderLongitude = 57.504220423226;

bool hasHouseCoordinates(double lat, double lon) =>
    (lat != 0 || lon != 0) &&
    ((lat - gisPlaceholderLatitude).abs() > 0.000001 ||
        (lon - gisPlaceholderLongitude).abs() > 0.000001);

class LocationDirectory {
  static const pageThreshold = 5000;
  final int activeCount;
  final Map<int, int> boilerCounts;

  const LocationDirectory(this.activeCount, this.boilerCounts);

  factory LocationDirectory.fromApi(Map<dynamic, dynamic> data) {
    final counts = data['boiler_counts'] as Map;
    return LocationDirectory(data['active_count'] as int, {
      for (final entry in counts.entries)
        int.parse(entry.key.toString()): entry.value as int,
    });
  }
}
