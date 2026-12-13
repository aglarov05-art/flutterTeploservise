/// Функция организации (тенанта) в системе:
/// - [uk]   — только управляющая компания (скрыты котельные, теплосети, ГВС/отопление, Двойник)
/// - [rso]  — только ресурсоснабжающая организация (скрыты УК-типы инцидентов при создании)
/// - [both] — УК + РСО (полный функционал; значение по умолчанию)
enum OrganizationFunction {
  uk('uk'),
  rso('rso'),
  both('both');

  final String apiValue;
  const OrganizationFunction(this.apiValue);

  /// Есть ли у организации функции РСО (котельные, котлы, теплосети, ГВС/отопление, Двойник).
  bool get hasRso => this == rso || this == both;

  /// Есть ли у организации функции УК (жилищный фонд / УК-типы инцидентов).
  bool get hasUk => this == uk || this == both;

  /// Режим «Только УК» — скрыты все РСО-модули, слои карты и поля инцидентов.
  bool get isUkOnly => this == uk;

  /// Режим «Только РСО» — скрыты УК-типы инцидентов при создании.
  bool get isRsoOnly => this == rso;

  String get title => switch (this) {
        OrganizationFunction.uk => 'Управляющая компания',
        OrganizationFunction.rso => 'Ресурсоснабжающая организация',
        OrganizationFunction.both => 'УК + РСО',
      };

  String get shortLabel => switch (this) {
        OrganizationFunction.uk => 'Только УК',
        OrganizationFunction.rso => 'Только РСО',
        OrganizationFunction.both => 'УК + РСО',
      };

  String get description => switch (this) {
        OrganizationFunction.uk =>
          'Только дома (МКД) и инциденты УК. Котельные, теплосети, '
              'котлы, ГВС/отопление и Цифровой двойник скрыты.',
        OrganizationFunction.rso =>
          'Котельные, теплосети, ГВС/отопление и Цифровой двойник. '
              'При создании инцидента доступны только типы РСО.',
        OrganizationFunction.both =>
          'Полный функционал: управляющая компания и ресурсоснабжение '
              '(дома, котельные, теплосети, ГВС/отопление и Двойник).',
      };

  static OrganizationFunction fromApi(dynamic raw) {
    final normalized = raw?.toString().trim().toLowerCase() ?? '';
    return switch (normalized) {
      'uk' => OrganizationFunction.uk,
      'rso' => OrganizationFunction.rso,
      'both' => OrganizationFunction.both,
      _ => OrganizationFunction.both,
    };
  }
}

/// Организации (multi-tenancy). Доступно суперадмину (список/создание/правка)
/// и админу организации (просмотр/переключение функции своей организации).
///
/// JSON пишется руками, без json_serializable: модель небольшая, а запуск
/// build_runner перегенерировал бы все *.g.dart проекта.
class OrganizationResponse {
  final int id;
  final String name;
  final String? inn;
  final String? ogrn;
  final String? requisites;
  final OrganizationFunction organizationFunction;
  final bool isActive;
  final int usersCount;
  final String? updatedAt;

  const OrganizationResponse({
    required this.id,
    required this.name,
    this.inn,
    this.ogrn,
    this.requisites,
    this.organizationFunction = OrganizationFunction.both,
    required this.isActive,
    required this.usersCount,
    this.updatedAt,
  });

  factory OrganizationResponse.fromJson(Map<String, dynamic> json) {
    return OrganizationResponse(
      id: (json['id'] as num).toInt(),
      name: json['name'] as String? ?? '',
      inn: json['inn'] as String?,
      ogrn: json['ogrn'] as String?,
      requisites: json['requisites'] as String?,
      organizationFunction:
          OrganizationFunction.fromApi(json['organization_function']),
      isActive: json['is_active'] as bool? ?? true,
      usersCount: (json['users_count'] as num?)?.toInt() ?? 0,
      updatedAt: json['updated_at']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'inn': inn,
        'ogrn': ogrn,
        'requisites': requisites,
        'organization_function': organizationFunction.apiValue,
        'is_active': isActive,
        'users_count': usersCount,
        if (updatedAt != null) 'updated_at': updatedAt,
      };
}

/// Организация вместе с её первым администратором — сервер создаёт их
/// одной транзакцией, поэтому и в форме это один шаг.
class OrganizationCreate {
  final String name;
  final String? inn;
  final String? ogrn;
  final String? requisites;
  final OrganizationFunction organizationFunction;

  final String adminUsername;
  final String adminPassword;
  final String adminEmail;
  final String? adminFullName;

  const OrganizationCreate({
    required this.name,
    this.inn,
    this.ogrn,
    this.requisites,
    this.organizationFunction = OrganizationFunction.both,
    required this.adminUsername,
    required this.adminPassword,
    required this.adminEmail,
    this.adminFullName,
  });

  Map<String, dynamic> toJson() {
    final map = <String, dynamic>{
      'name': name,
      'organization_function': organizationFunction.apiValue,
      'admin_username': adminUsername,
      'admin_password': adminPassword,
      'admin_email': adminEmail,
    };
    // Пустые необязательные поля не отправляем: сервер валидирует длину
    // ИНН/ОГРН, и пустая строка дала бы ошибку вместо «не указано».
    if (inn != null && inn!.isNotEmpty) map['inn'] = inn;
    if (ogrn != null && ogrn!.isNotEmpty) map['ogrn'] = ogrn;
    if (requisites != null && requisites!.isNotEmpty) map['requisites'] = requisites;
    if (adminFullName != null && adminFullName!.isNotEmpty) {
      map['admin_full_name'] = adminFullName;
    }
    return map;
  }
}

class OrganizationUpdate {
  final String? name;
  final String? inn;
  final String? ogrn;
  final String? requisites;
  final OrganizationFunction? organizationFunction;
  final bool? isActive;

  const OrganizationUpdate({
    this.name,
    this.inn,
    this.ogrn,
    this.requisites,
    this.organizationFunction,
    this.isActive,
  });

  Map<String, dynamic> toJson() {
    final map = <String, dynamic>{};
    if (name != null) map['name'] = name;
    if (inn != null) map['inn'] = inn;
    if (ogrn != null) map['ogrn'] = ogrn;
    if (requisites != null) map['requisites'] = requisites;
    if (organizationFunction != null) {
      map['organization_function'] = organizationFunction!.apiValue;
    }
    if (isActive != null) map['is_active'] = isActive;
    return map;
  }
}
