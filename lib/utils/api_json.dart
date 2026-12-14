/// Older cached DTOs split acronyms when converting field names to snake_case.
/// Only read those keys as a fallback. New requests use the API spelling.
Object? readApiIdentifier(Map<dynamic, dynamic> json, String key) {
  if (json.containsKey(key)) return json[key];
  const legacyKeys = {
    'location_uuid': 'location_u_u_i_d',
    'boiler_house_uuid': 'boiler_house_u_u_i_d',
    'fias_ao_guid': 'fias_a_o_guid',
  };
  return json[legacyKeys[key]];
}

/// Some older servers returned a bare integer instead of a JSON object.
int parseApiCount(Object? data) {
  final value = data is Map ? data['count'] : data;
  if (value is int && value >= 0) return value;
  throw const FormatException(
    'Некорректное количество записей в ответе сервера',
  );
}
