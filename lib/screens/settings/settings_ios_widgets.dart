import 'package:flutter/material.dart';
import '../../utils/app_theme.dart';
import 'settings_catalog.dart';

/// Фирменная iOS-иконка в скруглённом квадрате (squircle) с мягким градиентом
/// и тонким световым бликом сверху.
class SettingsSquircleIcon extends StatelessWidget {
  final IconData icon;
  final Color color;
  final Color? secondaryColor;
  final double size;
  final double? iconSize;

  const SettingsSquircleIcon({
    super.key,
    required this.icon,
    required this.color,
    this.secondaryColor,
    this.size = 32,
    this.iconSize,
  });

  @override
  Widget build(BuildContext context) {
    final topColor = Color.lerp(color, Colors.white, 0.18) ?? color;
    final bottomColor =
        secondaryColor ?? (Color.lerp(color, Colors.black, 0.14) ?? color);
    final radius = size * 0.27;

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [topColor, bottomColor],
        ),
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
          color: Colors.white.withAlpha(42),
          width: 0.6,
        ),
        boxShadow: [
          BoxShadow(
            color: color.withAlpha(55),
            blurRadius: size * 0.25,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      alignment: Alignment.center,
      child: Icon(
        icon,
        color: Colors.white,
        size: iconSize ?? size * 0.56,
      ),
    );
  }
}

/// iOS 26/27 Inset Grouped стеклянная карточка с автоматическими разделителями.
class SettingsGlassGroup extends StatelessWidget {
  final List<Widget> children;
  final double dividerIndent;
  final EdgeInsetsGeometry? margin;

  const SettingsGlassGroup({
    super.key,
    required this.children,
    this.dividerIndent = 60,
    this.margin,
  });

  @override
  Widget build(BuildContext context) {
    if (children.isEmpty) return const SizedBox.shrink();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surface = Theme.of(context).colorScheme.surface;
    final onSurface = Theme.of(context).colorScheme.onSurface;

    return Container(
      margin: margin,
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: isDark ? Colors.white.withAlpha(20) : Colors.black.withAlpha(14),
          width: 0.75,
        ),
        boxShadow: isDark
            ? null
            : [
                BoxShadow(
                  color: Colors.black.withAlpha(10),
                  blurRadius: 12,
                  offset: const Offset(0, 3),
                ),
              ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (int i = 0; i < children.length; i++) ...[
            children[i],
            if (i < children.length - 1)
              Divider(
                height: 0.75,
                thickness: 0.75,
                color: onSurface.withAlpha(isDark ? 18 : 14),
                indent: dividerIndent,
                endIndent: 16,
              ),
          ],
        ],
      ),
    );
  }
}

/// Заголовок подсекции в стиле iOS Settings.
class SettingsSectionLabel extends StatelessWidget {
  final String text;

  const SettingsSectionLabel(this.text, {super.key});

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Text(
        text.toUpperCase(),
        style: TextStyle(
          color: onSurface.withAlpha(135),
          fontSize: 12,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.6,
        ),
      ),
    );
  }
}

/// Подпись-подсказка под группой настроек.
class SettingsSectionFooter extends StatelessWidget {
  final String text;

  const SettingsSectionFooter(this.text, {super.key});

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 7, 16, 0),
      child: Text(
        text,
        style: TextStyle(
          color: onSurface.withAlpha(115),
          fontSize: 12.5,
          height: 1.35,
        ),
      ),
    );
  }
}

/// Вводная карточка раздела вверху экрана категории (фишка iOS 18/26/27 Settings):
/// новичок сразу понимает, для чего этот раздел и что в нём можно сделать.
class SettingsCategoryIntroCard extends StatelessWidget {
  final SettingsCategory category;

  const SettingsCategoryIntroCard({super.key, required this.category});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final surface = Theme.of(context).colorScheme.surface;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 18),
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
          color: isDark ? Colors.white.withAlpha(20) : Colors.black.withAlpha(14),
          width: 0.75,
        ),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            category.color.withAlpha(isDark ? 34 : 20),
            surface,
          ],
          stops: const [0.0, 0.58],
        ),
      ),
      child: Column(
        children: [
          SettingsSquircleIcon(
            icon: category.icon,
            color: category.color,
            secondaryColor: category.secondaryColor,
            size: 56,
            iconSize: 30,
          ),
          const SizedBox(height: 12),
          Text(
            category.title,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: onSurface,
              fontSize: 20,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.3,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            category.introDescription,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: onSurface.withAlpha(155),
              fontSize: 13.5,
              height: 1.38,
            ),
          ),
        ],
      ),
    );
  }
}

/// Навигационная строка настроек в стиле iOS 26/27.
class SettingsNavTile extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final Color? secondaryIconColor;
  final String title;
  final String? subtitle;
  final String? trailingText;
  final int badgeCount;
  final bool badgeIsError;
  final bool showChevron;
  final bool isDestructive;
  final bool isSelected;
  final VoidCallback? onTap;

  const SettingsNavTile({
    super.key,
    required this.icon,
    required this.iconColor,
    this.secondaryIconColor,
    required this.title,
    this.subtitle,
    this.trailingText,
    this.badgeCount = 0,
    this.badgeIsError = false,
    this.showChevron = true,
    this.isDestructive = false,
    this.isSelected = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final accent = isDark ? AppTheme.primaryBlue : AppTheme.primaryBlueLight;

    return Material(
      color: isSelected ? accent.withAlpha(isDark ? 36 : 22) : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          child: Row(
            children: [
              SettingsSquircleIcon(
                icon: icon,
                color: iconColor,
                secondaryColor: secondaryIconColor,
                size: 32,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        color: isDestructive
                            ? (isDark ? AppTheme.errorRed : AppTheme.errorRedLight)
                            : onSurface,
                        fontSize: 15.5,
                        fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                        letterSpacing: -0.15,
                      ),
                    ),
                    if (subtitle != null && subtitle!.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: onSurface.withAlpha(135),
                          fontSize: 12.5,
                          height: 1.25,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (badgeCount > 0) ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: badgeIsError
                        ? (isDark ? AppTheme.errorRed : AppTheme.errorRedLight)
                        : accent,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    badgeCount > 99 ? '99+' : '$badgeCount',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ] else if (trailingText != null && trailingText!.isNotEmpty) ...[
                const SizedBox(width: 8),
                Text(
                  trailingText!,
                  style: TextStyle(
                    color: onSurface.withAlpha(125),
                    fontSize: 13.5,
                  ),
                ),
              ],
              if (showChevron) ...[
                const SizedBox(width: 4),
                Icon(
                  Icons.chevron_right_rounded,
                  color: onSurface.withAlpha(90),
                  size: 20,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Капсульная стеклянная строка поиска в стиле iOS 26/27.
class SettingsSearchBar extends StatelessWidget {
  final TextEditingController controller;
  final FocusNode focusNode;
  final bool isSearching;
  final ValueChanged<String> onChanged;
  final VoidCallback onCancel;

  const SettingsSearchBar({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.isSearching,
    required this.onChanged,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final accent = isDark ? AppTheme.primaryBlue : AppTheme.primaryBlueLight;
    final hasText = controller.text.isNotEmpty;

    return Row(
      children: [
        Expanded(
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            height: 44,
            decoration: BoxDecoration(
              color: isDark
                  ? const Color(0xFF1C1C1E)
                  : Colors.white,
              borderRadius: BorderRadius.circular(22),
              border: Border.all(
                color: isSearching
                    ? accent.withAlpha(180)
                    : (isDark
                        ? Colors.white.withAlpha(24)
                        : Colors.black.withAlpha(18)),
                width: isSearching ? 1.3 : 0.8,
              ),
              boxShadow: isDark
                  ? null
                  : [
                      BoxShadow(
                        color: Colors.black.withAlpha(10),
                        blurRadius: 10,
                        offset: const Offset(0, 2),
                      ),
                    ],
            ),
            child: TextField(
              controller: controller,
              focusNode: focusNode,
              onChanged: onChanged,
              textInputAction: TextInputAction.search,
              style: TextStyle(color: onSurface, fontSize: 15.5),
              decoration: InputDecoration(
                filled: false,
                hintText: 'Поиск по настройкам...',
                hintStyle: TextStyle(
                  color: onSurface.withAlpha(110),
                  fontSize: 15,
                ),
                prefixIcon: Icon(
                  Icons.search_rounded,
                  color: isSearching ? accent : onSurface.withAlpha(120),
                  size: 21,
                ),
                suffixIcon: hasText
                    ? IconButton(
                        tooltip: 'Очистить',
                        icon: Icon(
                          Icons.cancel_rounded,
                          color: onSurface.withAlpha(115),
                          size: 19,
                        ),
                        onPressed: () {
                          controller.clear();
                          onChanged('');
                        },
                      )
                    : null,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 11,
                ),
                isDense: true,
              ),
            ),
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          child: isSearching
              ? Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: TextButton(
                    onPressed: onCancel,
                    style: TextButton.styleFrom(
                      foregroundColor: accent,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: const Size(0, 40),
                    ),
                    child: const Text(
                      'Отмена',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }
}

/// Текст с мягкой подсветкой совпавших токенов поиска (учитывает `ё` ↔ `е`).
class HighlightedText extends StatelessWidget {
  final String text;
  final String query;
  final TextStyle style;
  final int maxLines;

  const HighlightedText({
    super.key,
    required this.text,
    required this.query,
    required this.style,
    this.maxLines = 1,
  });

  @override
  Widget build(BuildContext context) {
    final normalizedQuery = normalizeSettingsQuery(query);
    if (normalizedQuery.isEmpty) {
      return Text(
        text,
        style: style,
        maxLines: maxLines,
        overflow: TextOverflow.ellipsis,
      );
    }

    final tokens = normalizedQuery
        .split(' ')
        .where((t) => t.isNotEmpty)
        .toList();
    if (tokens.isEmpty) {
      return Text(
        text,
        style: style,
        maxLines: maxLines,
        overflow: TextOverflow.ellipsis,
      );
    }

    // Посимвольная нормализация гарантирует совпадение индексов с исходным text.
    final normalizedChars = StringBuffer();
    for (int i = 0; i < text.length; i++) {
      final ch = text[i].toLowerCase();
      normalizedChars.write(ch == 'ё' ? 'е' : ch);
    }
    final normalizedText = normalizedChars.toString();

    final highlighted = List<bool>.filled(text.length, false);
    for (final token in tokens) {
      int start = 0;
      while (true) {
        final idx = normalizedText.indexOf(token, start);
        if (idx == -1) break;
        for (int i = idx; i < idx + token.length && i < text.length; i++) {
          highlighted[i] = true;
        }
        start = idx + token.length;
      }
    }

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = isDark ? AppTheme.primaryBlue : AppTheme.primaryBlueLight;
    final spans = <TextSpan>[];

    int i = 0;
    while (i < text.length) {
      final isHit = highlighted[i];
      int j = i + 1;
      while (j < text.length && highlighted[j] == isHit) {
        j++;
      }
      final chunk = text.substring(i, j);
      spans.add(
        TextSpan(
          text: chunk,
          style: isHit
              ? style.copyWith(
                  color: accent,
                  fontWeight: FontWeight.w700,
                  backgroundColor: accent.withAlpha(isDark ? 42 : 28),
                )
              : style,
        ),
      );
      i = j;
    }

    return RichText(
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
      text: TextSpan(children: spans),
    );
  }
}
