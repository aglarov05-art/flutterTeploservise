import 'ai_report.dart';
import 'permission_key.dart';
import 'pulse_query_result.dart';
import 'pulse_suggestion.dart';

typedef SearchRef = ({String kind, int id});
typedef SearchSource = ({String id, String title});

class PulseSearchCatalog {
  PulseSearchCatalog.fromJson(Map data, Map<String, bool> rights)
    : sources = [
        for (final item in data['sources'] as List)
          (id: item['id'] as String, title: item['title'] as String),
      ],
      _rights = Map.unmodifiable(rights),
      _permissions = Set<String>.from(data['permissions'] as List)
        ..removeWhere((key) => rights[key] == false),
      googleEnabled = data['google_enabled'] == true,
      googleRaw = data['google_raw'] == true,
      canManage =
          data['can_manage'] == true &&
          rights[PermissionKey.pulseSearchManage] != false;

  final List<SearchSource> sources;
  final Set<String> _permissions;
  final Map<String, bool> _rights;
  final bool googleEnabled;
  final bool googleRaw;
  final bool canManage;

  bool allows(String permission) => _permissions.contains(permission);
  bool get raw =>
      googleEnabled &&
      googleRaw &&
      allows(PermissionKey.pulseSearchExternalRaw);
  bool canExport(PulseSearchResult result) {
    if (!allows(PermissionKey.pulseSearchExport) ||
        result.status == 'partial') {
      return false;
    }
    final sources = {
      for (final group in result.groups)
        if (group.total > 0) group.entity,
      ?result.measureEntity,
    };
    return sources.isNotEmpty &&
        sources.every((entity) {
          final permission = switch (entity) {
            'employees' => PermissionKey.userExport,
            'boilers' => PermissionKey.boilerHouseExport,
            'companies' => PermissionKey.managementCompanyExport,
            'accounts' ||
            'phones' ||
            'residents' ||
            'profiles' ||
            'rooms' ||
            'debts' ||
            'billing' ||
            'cash' ||
            'bank' ||
            'payments' ||
            'promises' => PermissionKey.accountExport,
            _ => PermissionKey.dataExport,
          };
          return _rights[permission] == true;
        });
  }

  bool get canSave => allows(PermissionKey.pulseSearchSave);
  bool get contacts => allows(PermissionKey.pulseSearchContacts);

  String? titleOf(String? id) =>
      sources.where((s) => s.id == id).firstOrNull?.title;
}

class PulseSearchItem {
  PulseSearchItem.fromJson(Map data)
    : title = data['title'] as String,
      fields = Map<String, String>.unmodifiable(data['fields'] as Map),
      ref = switch (data['ref']) {
        {'kind': String kind, 'id': int id}
            when id > 0 && RegExp(r'^[a-z_0-9]+$').hasMatch(kind) =>
          (kind: kind, id: id),
        _ => null,
      },
      match = data['match']?['field'] as String?,
      matchType = data['match']?['type'] as String?,
      related = [
        for (final item in data['related'] as List? ?? const [])
          (id: item['id'] as String, title: item['title'] as String),
      ];

  final SearchRef? ref;
  final String title;
  final Map<String, String> fields;
  final String? match;
  final String? matchType;

  String? get matchLabel => switch (match) {
    'cadastre' => 'Кадастровый номер',
    'phone' => 'Телефон',
    'email' => 'Email',
    'address' => 'Адрес',
    'name' => 'ФИО',
    'account' => 'ЛС',
    'id' => 'ID',
    'unit' => 'Помещение',
    'room' => 'Комната',
    'els' => 'ЕЛС',
    'jku' => 'Идентификатор ЖКУ',
    'fias' => 'ФИАС',
    'gis' => 'Номер в ГИС',
    'serial' => 'Заводской номер',
    _ => match,
  };

  final List<SearchSource> related;
}

class PulseSearchGroup {
  PulseSearchGroup.fromJson(Map json)
    : entity = json['entity'] as String,
      title = json['title'] as String,
      total = json['total'] as int,
      items = (json['items'] as List)
          .cast<Map>()
          .map(PulseSearchItem.fromJson)
          .toList();

  final String entity;
  final String title;
  final int total;
  final List<PulseSearchItem> items;
}

class PulseSearchResult {
  PulseSearchResult.fromJson(Map json)
    : answer = json['answer'] as String,
      status = json['status'] as String,
      source = json['source'] as String?,
      measureEntity = json['evidence']?['entity'] as String?,
      canShare = json['can_share'] == true,
      reformulation = json['source'] == 'chromium'
          ? (json['reformulation'] as String?)?.trim()
          : null,
      total = json['total'] as int,
      groups = (json['groups'] as List)
          .cast<Map>()
          .map(PulseSearchGroup.fromJson)
          .toList(),
      nextOffset = json['next_offset'] as int?,
      continuation = json['continuation'] as String?,
      warnings = List<String>.from(json['warnings'] as List? ?? const []),
      suggestions = PulseSuggestion.parse(json),
      aggregate = json['local_result'] == null
          ? null
          : AiReportPreview.fromSearch(json) {
    if (json['version'] != 2 ||
        total < 0 ||
        (nextOffset != null && (nextOffset! <= 0 || continuation == null)) ||
        continuation?.isEmpty == true) {
      throw const FormatException();
    }
  }

  final String answer;
  final String status;
  final String? source;
  final String? measureEntity;
  final bool canShare;
  final String? reformulation;
  final int total;
  final List<PulseSearchGroup> groups;
  final int? nextOffset;
  final String? continuation;
  final List<String> warnings;
  final List<PulseSuggestion> suggestions;
  final AiReportPreview? aggregate;
  PulseQueryResult? get query => aggregate?.queryResult;
}

enum SearchPanel {
  history('История', 'search/history'),
  saved('Избранное', 'search/saved'),
  dashboard(
    'Моя панель',
    'analytics/dashboard',
    PermissionKey.pulseAnalyticsDashboard,
  ),
  schedules(
    'Расписания',
    'analytics/schedules',
    PermissionKey.pulseAnalyticsSchedule,
  ),
  alerts(
    'Условия уведомлений',
    'analytics/alerts',
    PermissionKey.pulseAnalyticsAlerts,
  ),
  notifications('Уведомления', 'analytics/notifications'),
  settings('Настройки поиска', 'search/settings');

  const SearchPanel(this.title, this.path, [this.permission]);
  final String title;
  final String path;
  final String? permission;

  bool visible(PulseSearchCatalog catalog) => switch (this) {
    settings => catalog.canManage,
    history => true,
    _ when !catalog.canSave => false,
    notifications =>
      catalog.allows(PermissionKey.pulseAnalyticsSchedule) ||
          catalog.allows(PermissionKey.pulseAnalyticsAlerts),
    _ => permission == null || catalog.allows(permission!),
  };
}
