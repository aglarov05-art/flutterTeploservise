import '../utils/pulse_ai.dart';
import 'organization_models.dart';
import 'pulse_query_result.dart';

/// Метаданные выдаёт сервер с учётом прав текущей организации.
class AiAnalyticsCatalog {
  AiAnalyticsCatalog.fromJson(Map<String, dynamic> data)
    : today = DateTime.parse(data['today'] as String),
      canQueryAllOrganizations = data['can_query_all_organizations'] == true,
      allOrganizations = data['all_organizations'] == true,
      assistant = data['assistant'] == true,
      direct = data['direct'] == true,
      houseCoordinates = data['house_coordinates'] == true,
      houseCoordinateIntent = data['house_coordinate_intent'] == true,
      queryEngine = data['query_engine'] == true,
      searchV2 = data['search_v2'] == true,
      queryMode = QueryMode.parse(data['pulse_query_llm_mode']),
      recordSearch = data['record_search'] == true,
      recordSources = List<String>.unmodifiable(
        data['record_sources'] as List? ?? const [],
      ),
      voice = data['voice'] == true,
      function = OrganizationFunction.fromApi(data['organization_function']),
      reports = (data['reports'] as List)
          .cast<Map<String, dynamic>>()
          .map(AnalysisType.fromJson)
          .toList(growable: false);

  final DateTime today;
  final bool canQueryAllOrganizations;
  final bool allOrganizations;
  final bool assistant;
  final bool direct;
  final bool houseCoordinates;
  final bool houseCoordinateIntent;
  final bool recordSearch;
  final bool searchV2;
  final bool queryEngine;
  final QueryMode? queryMode;
  final List<String> recordSources;
  final bool voice;
  final OrganizationFunction function;
  final List<AnalysisType> reports;
}

enum HouseCoordinateIntent { houseCoordinates, other, clarify }

enum HouseCoordinatesStatus { running, completed, cancelled, failed }

class HouseCoordinatesJob {
  HouseCoordinatesJob.fromJson(Map<String, dynamic> data)
    : id = data['id'] as String,
      status = HouseCoordinatesStatus.values.byName(data['status'] as String),
      city = data['city'] as String,
      overwrite = data['overwrite'] as bool,
      total = data['total'] as int,
      processed = data['processed'] as int,
      saved = data['saved'] as int,
      skipped = data['skipped'] as int,
      errors = data['errors'] as int,
      message = pulseAiStatus(data['message'] as String?),
      lastSaved = switch (data['last_saved']) {
        {
          'name': String name,
          'latitude': num latitude,
          'longitude': num longitude,
        } =>
          (
            name: name,
            latitude: latitude.toDouble(),
            longitude: longitude.toDouble(),
          ),
        _ => null,
      },
      issues = [
        for (final item in data['issues'] as List)
          (
            name: item['name'] as String,
            reason: pulseAiMessage(item['reason'] as String),
          ),
      ] {
    if (!RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(id) ||
        processed > total ||
        [processed, saved, skipped, errors].any((count) => count < 0)) {
      throw const FormatException();
    }
  }

  final String id;
  final HouseCoordinatesStatus status;
  final String city;
  final bool overwrite;
  final int total;
  final int processed;
  final int saved;
  final int skipped;
  final int errors;
  final String? message;
  final ({String name, double latitude, double longitude})? lastSaved;
  final List<({String name, String reason})> issues;

  bool get running => status == HouseCoordinatesStatus.running;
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
