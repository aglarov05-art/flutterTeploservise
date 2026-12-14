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

/// Decimal amounts are encoded as either JSON numbers or strings. Receipt
/// imports also contain localized decimal commas and grouped thousands.
double? asDoubleOrNull(Object? value) {
  final double? parsed;
  if (value is num) {
    parsed = value.toDouble();
  } else if (value is String) {
    final raw = value
        .trim()
        .replaceAll(RegExp(r'[ \u00A0\u202F]'), '')
        .replaceAll(',', '.');
    parsed = double.tryParse(raw);
  } else {
    return null;
  }
  return parsed != null && parsed.isFinite ? parsed : null;
}

/// Never truncate fractional IDs. Parse integer strings without a double
/// round-trip so large primary keys retain their precision on native builds.
int? asIntOrNull(Object? value) {
  if (value is int) return value;
  if (value is String) {
    final raw = value.trim();
    if (!RegExp(r'^[+-]?\d+(?:[.,]0+)?$').hasMatch(raw)) return null;
    return int.tryParse(raw.split(RegExp('[.,]')).first);
  }
  if (value is double && value.isFinite && value.toInt() == value) {
    return value.toInt();
  }
  return null;
}

int requireApiInt(Object? value, String field) =>
    asIntOrNull(value) ?? (throw FormatException('Invalid integer for $field'));
