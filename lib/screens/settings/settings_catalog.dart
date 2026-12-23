import 'package:flutter/material.dart';

/// Один пункт настроек внутри подкатегории.
///
/// Может быть либо навигационным/действием ([onTap]), либо встроенным
/// интерактивным виджетом ([customBuilder] — например, переключатель труб,
/// выбор темы или подложки карты).
class SettingsEntry {
  final String id;
  final String title;
  final String subtitle;
  final IconData icon;
  final Color iconColor;

  /// Дополнительные ключевые слова и синонимы для умного поиска.
  final List<String> keywords;

  /// Только навигация. Палитра никогда не запускает служебные действия
  /// (синхронизацию, экспорт или удаление) по совпадению текста.
  final Widget? page;

  VoidCallback? action(BuildContext context) {
    final destination = page;
    if (destination == null) return onTap;
    return () => Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => destination),
    );
  }

  /// Действие при нажатии (если null — при выборе из поиска открывается категория
  /// с подсветкой этого элемента).
  final VoidCallback? onTap;

  /// Кастомный встроенный виджет (переключатель, выбор темы, выбор карты).
  final Widget Function(BuildContext context)? customBuilder;

  final bool isDestructive;
  final bool showChevron;
  final String? trailingText;
  final int badgeCount;
  final bool badgeIsError;

  /// Показывать пункт только в поиске по настройкам (не дублировать внутри
  /// списка категории, когда он уже находится внутри дочернего экрана).
  final bool searchOnly;

  const SettingsEntry({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.iconColor,
    this.keywords = const [],
    this.page,
    this.onTap,
    this.customBuilder,
    this.isDestructive = false,
    this.showChevron = true,
    this.trailingText,
    this.badgeCount = 0,
    this.badgeIsError = false,
    this.searchOnly = false,
  });

  bool get isInlineWidget => customBuilder != null;
}

/// Подкатегория внутри раздела настроек (отдельная iOS-группа карточек).
class SettingsSubgroup {
  final String? title;
  final String? footer;
  final List<SettingsEntry> entries;

  const SettingsSubgroup({
    this.title,
    this.footer,
    required this.entries,
  });

  bool get isNotEmpty => entries.isNotEmpty;

  List<SettingsEntry> get visibleEntries =>
      entries.where((e) => !e.searchOnly).toList(growable: false);

  bool get hasVisibleEntries => entries.any((e) => !e.searchOnly);
}

/// Категория верхнего уровня на главном экране настроек.
class SettingsCategory {
  final String id;
  final String title;

  /// Короткий перечень содержимого (2–4 слова) для главного экрана.
  final String shortSummary;

  /// Подробное дружелюбное описание вверху экрана категории (в стиле iOS).
  final String introDescription;

  final IconData icon;
  final Color color;
  final Color? secondaryColor;

  /// Номер визуальной группы на главном экране (0, 1, 2...).
  final int groupIndex;

  final String? trailingLabel;
  final int badgeCount;
  final bool badgeIsError;
  final List<SettingsSubgroup> subgroups;

  const SettingsCategory({
    required this.id,
    required this.title,
    required this.shortSummary,
    required this.introDescription,
    required this.icon,
    required this.color,
    this.secondaryColor,
    required this.groupIndex,
    this.trailingLabel,
    this.badgeCount = 0,
    this.badgeIsError = false,
    required this.subgroups,
  });

  List<SettingsEntry> get allEntries =>
      [for (final g in subgroups) ...g.entries];

  bool get isNotEmpty => subgroups.any((g) => g.isNotEmpty);
}

/// Отдельный раздел веб-версии, доступный и через общий поиск настроек.
SettingsCategory settingsDownloadsCategory({
  required VoidCallback? onWindows,
  required VoidCallback? onAndroid,
  String? summary,
  String windowsStatus = 'Версия неизвестна',
  String androidStatus = 'Версия неизвестна',
  VoidCallback? onRetry,
}) {
  const installation = ['скачать', 'установить', 'установка', 'установщик', 'приложение', 'релиз'];
  return SettingsCategory(
    id: 'downloads',
    title: 'Скачать приложение',
    shortSummary: summary ?? 'Последние версии для ваших устройств',
    introDescription: 'Выберите установочный файл для вашего устройства.',
    icon: Icons.download_rounded,
    color: Colors.blue,
    groupIndex: 2,
    subgroups: [
      SettingsSubgroup(
        title: 'Установка',
        entries: [
          SettingsEntry(
            id: 'download_windows_app',
            title: 'Скачать для Windows',
            subtitle: '$windowsStatus · .exe',
            icon: Icons.desktop_windows_rounded,
            iconColor: Colors.blue,
            keywords: const [...installation, 'windows', 'виндовс', 'exe', 'десктоп', 'компьютер'],
            showChevron: onWindows != null,
            onTap: onWindows,
          ),
          SettingsEntry(
            id: 'download_android_app',
            title: 'Скачать для Android',
            subtitle: '$androidStatus · .apk',
            icon: Icons.android_rounded,
            iconColor: Colors.green,
            keywords: const [...installation, 'android', 'андроид', 'apk', 'телефон'],
            showChevron: onAndroid != null,
            onTap: onAndroid,
          ),
          if (onRetry != null)
            SettingsEntry(
              id: 'check_installer_versions',
              title: 'Проверить версии ещё раз',
              subtitle: 'Сейчас можно скачать файлы без проверки версии.',
              icon: Icons.refresh_rounded,
              iconColor: Colors.blue,
              showChevron: false,
              onTap: onRetry,
            ),
        ],
      ),
    ],
  );
}

/// Результат поиска с привязкой к категории и подкатегории.
class SettingsSearchMatch {
  final SettingsCategory category;
  final SettingsSubgroup subgroup;
  final SettingsEntry entry;
  final int score;

  const SettingsSearchMatch({
    required this.category,
    required this.subgroup,
    required this.entry,
    required this.score,
  });

  /// Хлебная крошка, чтобы пользователь видел, где именно находится пункт.
  String get breadcrumb {
    final sub = subgroup.title;
    if (sub == null || sub.isEmpty) return category.title;
    return '${category.title} › $sub';
  }
}

/// Нормализует строку для поиска: нижний регистр, `ё` → `е`, схлопывает пробелы.
String normalizeSettingsQuery(String raw) {
  return raw
      .trim()
      .toLowerCase()
      .replaceAll('ё', 'е')
      .replaceAll(RegExp(r'\s+'), ' ');
}

/// Умный поиск по всему дереву настроек с ранжированием релевантности.
///
/// Учитывает название, описание, синонимы ([SettingsEntry.keywords]),
/// категорию и подкатегорию. Ищет только среди переданных (уже
/// отфильтрованных по правам пользователя) категорий.
List<SettingsSearchMatch> searchSettingsCatalog(
  List<SettingsCategory> categories,
  String rawQuery,
) {
  final normalized = normalizeSettingsQuery(rawQuery);
  if (normalized.isEmpty) return const [];

  final tokens = normalized.split(' ').where((t) => t.isNotEmpty).toList();
  if (tokens.isEmpty) return const [];

  final matches = <SettingsSearchMatch>[];

  for (final cat in categories) {
    final catTitle = normalizeSettingsQuery(cat.title);
    final catSummary = normalizeSettingsQuery(cat.shortSummary);

    for (final sub in cat.subgroups) {
      final subTitle = normalizeSettingsQuery(sub.title ?? '');

      for (final entry in sub.entries) {
        final title = normalizeSettingsQuery(entry.title);
        final subtitle = normalizeSettingsQuery(entry.subtitle);
        final keywords = entry.keywords.map(normalizeSettingsQuery).toList();

        // Все слова запроса должны где-то встретиться.
        bool allTokensMatched = true;
        int score = 0;

        if (title == normalized) {
          score += 120;
        } else if (title.startsWith(normalized)) {
          score += 80;
        } else if (title.contains(normalized)) {
          score += 55;
        }

        final titleWords = title.split(RegExp(r'[\s/\-,]+'));

        for (final token in tokens) {
          int tokenBest = 0;

          if (titleWords.any((w) => w.startsWith(token))) {
            tokenBest = 40;
          } else if (title.contains(token)) {
            tokenBest = 25;
          }

          for (final kw in keywords) {
            if (kw == token) {
              if (tokenBest < 38) tokenBest = 38;
            } else if (kw.startsWith(token)) {
              if (tokenBest < 28) tokenBest = 28;
            } else if (kw.contains(token)) {
              if (tokenBest < 16) tokenBest = 16;
            }
          }

          if (subtitle.contains(token) && tokenBest < 14) {
            tokenBest = 14;
          }
          if ((catTitle.contains(token) || subTitle.contains(token)) &&
              tokenBest < 8) {
            tokenBest = 8;
          }
          if (catSummary.contains(token) && tokenBest < 6) {
            tokenBest = 6;
          }

          if (tokenBest == 0) {
            allTokensMatched = false;
            break;
          }
          score += tokenBest;
        }

        if (allTokensMatched) {
          matches.add(SettingsSearchMatch(
            category: cat,
            subgroup: sub,
            entry: entry,
            score: score,
          ));
        }
      }
    }
  }

  matches.sort((a, b) => b.score.compareTo(a.score));
  return matches;
}

/// Подсказки «Часто ищут» — отбираем только те, что дают результаты текущему
/// пользователю (с учётом его прав доступа).
List<String> availableQuickSearches(List<SettingsCategory> categories) {
  const candidates = [
    'Тарифы',
    'Квитанции',
    'Отчёты',
    'Долги',
    'Выгрузка домов',
    'Импорт XLS',
    'Сравнение адресов',
    'ГИС ЖКХ',
    'Пользователи',
    'Тема',
    'Синхронизация',
  ];
  return [
    for (final q in candidates)
      if (searchSettingsCatalog(categories, q).isNotEmpty) q,
  ];
}
