import 'package:flutter/material.dart';

/// Каталог типов инцидентов, разделённый по зоне ответственности.
///
/// ЗАЧЕМ ДВЕ КОЛОНКИ
///     Прежний список был один и целиком про ресурсоснабжение: авария
///     котла, прорыв трубопровода, опрессовка. Инциденты управляющей
///     компании (подъезд, лифт, кровля, уборка) в него не попадали, и
///     диспетчер УК каждый раз писал тип руками через «Другое».
///     Теперь типы разделены: РСО — то, что на сетях и источнике, УК —
///     то, что в доме и на его territории.
///
/// ПОЧЕМУ НЕ ЖЁСТКИЙ ВЫБОР ОДНОЙ ЗОНЫ
///     Организация может быть и УК, и РСО одновременно (своя котельная
///     плюс дома в управлении). Поэтому обе группы доступны всегда, а
///     колонки — способ быстро найти нужное, а не ограничение.
class IncidentTypeCatalog {
  const IncidentTypeCatalog._();

  /// Типы ресурсоснабжающей организации: источник и сети.
  static const List<IncidentTypeGroup> resourceGroups = [
    IncidentTypeGroup(
      title: 'Авария',
      icon: Icons.warning_amber_rounded,
      types: [
        'Авария котла',
        'Прорыв трубопровода',
        'Утечка газа',
        'Авария на теплотрассе',
        'Авария насосного оборудования',
        'Замерзание трубопровода',
      ],
    ),
    IncidentTypeGroup(
      title: 'Отключения',
      icon: Icons.power_off,
      types: [
        'Отключение водоснабжения',
        'Отключение электричества',
        'Отключение газоснабжения',
        'Отключение канализации',
        'Низкое давление в сети',
        'Перебои с водоснабжением',
      ],
    ),
    IncidentTypeGroup(
      title: 'Работы на сетях',
      icon: Icons.build_outlined,
      types: [
        'Плановые работы',
        'Ремонт труб',
        'Замена оборудования',
        'Промывка системы отопления',
        'Опрессовка системы',
        'Ремонт запорной арматуры',
      ],
    ),
  ];

  /// Типы управляющей компании: дом, подъезд, территория.
  static const List<IncidentTypeGroup> managementGroups = [
    IncidentTypeGroup(
      title: 'Дом и подъезд',
      icon: Icons.apartment,
      types: [
        'Протечка кровли',
        'Засор канализации в доме',
        'Неисправность лифта',
        'Нет освещения в подъезде',
        'Повреждение входной двери',
        'Разбито окно в подъезде',
        'Неисправность домофона',
      ],
    ),
    IncidentTypeGroup(
      title: 'Внутридомовые системы',
      icon: Icons.plumbing,
      types: [
        'Течь в подвале',
        'Не греют радиаторы в квартирах',
        'Воздух в системе отопления',
        'Неисправность общедомового счётчика',
        'Авария внутридомовой электросети',
      ],
    ),
    IncidentTypeGroup(
      title: 'Содержание и территория',
      icon: Icons.cleaning_services_outlined,
      types: [
        'Проблемы с уборкой подъезда',
        'Не вывезен мусор',
        'Уборка снега и наледи',
        'Повреждение детской площадки',
        'Аварийное дерево',
      ],
    ),
    IncidentTypeGroup(
      title: 'Прочее',
      icon: Icons.description_outlined,
      types: [
        'Долг за коммунальные услуги',
        'Предписание надзорного органа',
        'Обращение жильца',
        'Стихийное бедствие',
      ],
    ),
  ];

  /// Все типы одним списком — для проверки «это известный тип?».
  static List<String> get allTypes => [
        for (final g in resourceGroups) ...g.types,
        for (final g in managementGroups) ...g.types,
      ];

  /// Известен ли тип каталогу: если нет — он введён вручную.
  static bool isKnown(String? value) =>
      value != null && value.isNotEmpty && allTypes.contains(value);

  /// Принадлежит ли тип зоне ответственности управляющей компании (УК).
  /// Для типов УК котельные и котлы не относятся к инциденту.
  static bool isManagementType(String? value) {
    if (value == null || value.isEmpty) return false;
    return managementGroups.any((g) => g.types.contains(value));
  }

  /// Принадлежит ли тип зоне ресурсоснабжающей организации (РСО).
  static bool isResourceType(String? value) {
    if (value == null || value.isEmpty) return false;
    return resourceGroups.any((g) => g.types.contains(value));
  }

  /// Подсказка по серьёзности. Диспетчер часто ставит её наугад, а от
  /// неё зависит и цвет в журнале, и приоритет в работе.
  static String? suggestedSeverity(String type) {
    const critical = {
      'Авария котла',
      'Утечка газа',
      'Прорыв трубопровода',
      'Авария на теплотрассе',
      'Замерзание трубопровода',
      'Авария внутридомовой электросети',
      'Стихийное бедствие',
    };
    const high = {
      'Отключение водоснабжения',
      'Отключение электричества',
      'Отключение газоснабжения',
      'Отключение канализации',
      'Авария насосного оборудования',
      'Неисправность лифта',
      'Течь в подвале',
      'Протечка кровли',
      'Не греют радиаторы в квартирах',
      'Засор канализации в доме',
    };
    const low = {
      'Плановые работы',
      'Промывка системы отопления',
      'Опрессовка системы',
      'Проблемы с уборкой подъезда',
      'Не вывезен мусор',
      'Уборка снега и наледи',
      'Обращение жильца',
      'Долг за коммунальные услуги',
    };
    if (critical.contains(type)) return 'critical';
    if (high.contains(type)) return 'high';
    if (low.contains(type)) return 'low';
    return 'medium';
  }

  /// Остановленные ресурсы по типу: подсказка для тумблеров формы.
  /// Возвращает (отопление, горячая вода).
  static (bool, bool) suggestedResources(String type) {
    const heatingAndWater = {
      'Авария котла',
      'Авария на теплотрассе',
      'Авария насосного оборудования',
      'Опрессовка системы',
      'Промывка системы отопления',
    };
    const heatingOnly = {
      'Не греют радиаторы в квартирах',
      'Воздух в системе отопления',
      'Замерзание трубопровода',
    };
    const waterOnly = {
      'Отключение водоснабжения',
      'Перебои с водоснабжением',
      'Низкое давление в сети',
    };
    if (heatingAndWater.contains(type)) return (true, true);
    if (heatingOnly.contains(type)) return (true, false);
    if (waterOnly.contains(type)) return (false, true);
    return (false, false);
  }
}

/// Группа типов внутри колонки.
class IncidentTypeGroup {
  final String title;
  final IconData icon;
  final List<String> types;

  const IncidentTypeGroup({
    required this.title,
    required this.icon,
    required this.types,
  });
}
