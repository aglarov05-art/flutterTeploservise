import '../models/incident_models.dart';

final _spaces = RegExp(r'\s+');

String incidentTopicLabel(String? value) =>
    (value ?? '').trim().replaceAll(_spaces, ' ');

String incidentTopicKey(String? value) =>
    incidentTopicLabel(value).toLowerCase().replaceAll('ё', 'е');

/// Одна проверка текста для журнала и быстрого поиска. Ищем прямо в исходных
/// строках, без копирования полного текста каждого обращения в нижний регистр.
class IncidentTextSearch {
  IncidentTextSearch(String query)
    : _pattern = RegExp(
        incidentTopicKey(query)
            .split(' ')
            .map(RegExp.escape)
            .join(r'\s+')
            .replaceAll('е', '[её]'),
        caseSensitive: false,
      );

  final RegExp _pattern;

  bool contains(String? value) => value != null && _pattern.hasMatch(value);

  bool matches(IncidentResponse item) =>
      contains(item.title) ||
      contains(item.gisAppealNumber) ||
      contains(item.gisAddress) ||
      contains(item.gisTopic) ||
      contains(item.gisSummary) ||
      contains(item.description) ||
      contains(item.gisText);
}
