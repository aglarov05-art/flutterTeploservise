import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/offline_identity.dart';
import 'tenant_service.dart';

/// Снимок именно того файла, по которому оператор сопоставил услуги.
/// На диске файл может поменяться между предпросмотром и выгрузкой.
class GisPdTemplate {
  final String name;
  final Uint8List bytes;

  GisPdTemplate._(this.name, this.bytes);

  factory GisPdTemplate(String name, Uint8List? bytes) {
    if (!name.toLowerCase().endsWith('.xlsx')) {
      throw const FormatException('Выберите шаблон ПД в формате XLSX.');
    }
    if (bytes == null || bytes.isEmpty) {
      throw const FormatException(
        'Не удалось прочитать файл. Выберите его заново.',
      );
    }
    if (bytes.length > 8 * 1024 * 1024) {
      throw const FormatException('Размер шаблона не должен превышать 8 МиБ.');
    }
    return GisPdTemplate._(
      name,
      Uint8List.fromList(bytes).asUnmodifiableView(),
    );
  }

  /// MultipartFile одноразовый. Каждому запросу передаём отдельный поток.
  FormData form([Map<String, String>? mapping]) => FormData.fromMap({
    'file': MultipartFile.fromBytes(bytes, filename: name),
    if (mapping != null) 'mapping': jsonEncode(mapping),
  });
}

class GisPdCatalog {
  final GisPdTemplate template;
  final Map<String, String> entries;
  final Map<String, Set<String>> _resources;

  GisPdCatalog._(this.template, this.entries, this._resources);

  // Группу определяет каталог сервера. Цифры в коде не определяют зону.
  bool accepts(String role, String code) {
    final resource = role.startsWith('electricity_')
        ? 'electricity'
        : 'hot_water';
    return entries.containsKey(code) &&
        (_resources[code]?.contains(resource) ?? true);
  }

  factory GisPdCatalog.fromApi(GisPdTemplate template, Object? items) {
    if (items is! List || items.isEmpty) {
      throw const FormatException('В шаблоне нет доступных позиций НСИ 51.');
    }
    final entries = <String, String>{};
    final resources = <String, Set<String>>{};
    for (final item in items) {
      if (item is! Map || item['code'] is! String || item['name'] is! String) {
        throw const FormatException('Неверный формат позиций НСИ 51.');
      }
      final code = (item['code'] as String).trim();
      final name = (item['name'] as String).trim();
      if (code.isEmpty || name.isEmpty || entries.containsKey(code)) {
        throw const FormatException(
          'Проверьте пустые или повторяющиеся коды НСИ 51 в шаблоне.',
        );
      }
      if (item.containsKey('resources')) {
        final allowed = item['resources'];
        if (allowed is! List || allowed.any((e) => e is! String)) {
          throw const FormatException(
            'Проверьте виды услуг в справочнике НСИ 51.',
          );
        }
        resources[code] = allowed.cast<String>().toSet();
      }
      entries[code] = name;
    }
    return GisPdCatalog._(template, Map.unmodifiable(entries), resources);
  }
}

class GisPdComponents {
  static const roles = {
    'hot_water_water': 'ГВС · вода или теплоноситель',
    'hot_water_heat': 'ГВС · тепловая энергия',
    'electricity_t1': 'Электроэнергия · Т1',
    'electricity_t2': 'Электроэнергия · Т2',
    'electricity_t3': 'Электроэнергия · Т3 (по необходимости)',
  };
  final GisPdCatalog catalog;
  final Map<String, String> mapping;

  GisPdComponents._(this.catalog, this.mapping);

  static String? problem(GisPdCatalog catalog, Map<String, String> codes) {
    if (codes.isEmpty) return 'Укажите компоненты ГВС или зоны электроэнергии.';
    if (!codes.keys.every(roles.containsKey) ||
        !codes.entries.every((e) => catalog.accepts(e.key, e.value))) {
      return 'Выберите позиции для нужной услуги из загруженного шаблона.';
    }
    if (codes.values.toSet().length != codes.length) {
      return 'Выберите отдельный код для каждого компонента.';
    }
    if (codes.containsKey('hot_water_water') !=
        codes.containsKey('hot_water_heat')) {
      return 'Для ГВС укажите оба компонента.';
    }
    final t1 = codes.containsKey('electricity_t1');
    final t2 = codes.containsKey('electricity_t2');
    if (t1 != t2 || !t1 && codes.containsKey('electricity_t3')) {
      return 'Для электроэнергии укажите Т1 и Т2. Т3 можно добавить к ним.';
    }
    return null;
  }

  factory GisPdComponents.confirmed(
    GisPdCatalog catalog,
    Map<String, String> codes,
  ) {
    final error = problem(catalog, codes);
    if (error != null) throw FormatException(error);
    return GisPdComponents._(catalog, Map.unmodifiable(codes));
  }

  String get description => [
    if (mapping.containsKey('hot_water_water')) 'ГВС',
    if (mapping.containsKey('electricity_t1'))
      mapping.containsKey('electricity_t3')
          ? 'Электроэнергия Т1–Т3'
          : 'Электроэнергия Т1–Т2',
  ].join(' · ');
}

// Тот же оператор после повторного входа должен снова сверить справочник.
final gisPdSessionProvider = Provider<Object>((ref) {
  ref.watch(tenantSessionProvider);
  ref.watch(currentOrganizationProvider);
  ref.watch(offlineIdentityProvider);
  return Object();
});

final gisPdComponentsProvider =
    NotifierProvider<GisPdComponentsState, GisPdComponents?>(
      GisPdComponentsState.new,
    );

class GisPdComponentsState extends Notifier<GisPdComponents?> {
  @override
  GisPdComponents? build() {
    ref.watch(gisPdSessionProvider);
    return null;
  }

  void confirm(GisPdComponents selection) => state = selection;
  void clear() => state = null;
}
