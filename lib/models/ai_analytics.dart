import 'organization_models.dart';

/// Метаданные выдаёт сервер с учётом прав текущей организации.
class AiAnalyticsCatalog {
  AiAnalyticsCatalog.fromJson(Map<String, dynamic> data)
    : today = DateTime.parse(data['today'] as String),
      assistant = data['assistant'] == true,
      direct = data['direct'] == true,
      voice = data['voice'] == true,
      function = OrganizationFunction.fromApi(data['organization_function']),
      reports = (data['reports'] as List)
          .cast<Map<String, dynamic>>()
          .map(AnalysisType.fromJson)
          .toList(growable: false);

  final DateTime today;
  final bool assistant;
  final bool direct;
  final bool voice;
  final OrganizationFunction function;
  final List<AnalysisType> reports;
}

class AnalysisType {
  AnalysisType.fromJson(Map<String, dynamic> data)
    : kind = data['kind'] as String,
      title = data['title'] as String,
      description = data['description'] as String,
      monthly = data['monthly'] as bool,
      canFilter = data['can_filter'] as bool,
      requiresObject = data['requires_object'] == true,
      boilersOnly = data['scope'] == 'boilers',
      _rights = (data['rights'] as List)
          .map((group) => List<String>.from(group as List))
          .toList(growable: false) {
    if (!RegExp(r'^[a-z_]+$').hasMatch(kind) || _rights.isEmpty) {
      throw const FormatException();
    }
  }

  final String kind;
  final String title;
  final String description;
  final bool monthly;
  final bool canFilter;
  final bool requiresObject;
  final bool boilersOnly;
  final List<List<String>> _rights;

  bool get forecast => kind == 'debt_forecast' || kind == 'heat_forecast';

  bool allows(bool Function(String) has) =>
      _rights.every((alternatives) => alternatives.any(has));
}
