import 'dart:math' as math;
import 'dart:ui' as ui;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../utils/app_theme.dart';

/// Единая библиотека UI-компонентов в стиле **iOS 27.2.1** (Liquid Glass,
/// Inset Grouped, Squircle Icons, Capsule Controls, Sheet Headers).
///
/// Используется по всему приложению, чтобы каждый экран, модалка и карточка
/// ощущались как часть одной цельной системы.

/// Фирменная iOS-иконка в скруглённом квадрате (squircle) с мягким градиентом
/// и тонким световым бликом сверху.
class IosSquircleIcon extends StatelessWidget {
  final IconData icon;
  final Color color;
  final Color? secondaryColor;
  final double size;
  final double? iconSize;
  final bool soft;

  const IosSquircleIcon({
    super.key,
    required this.icon,
    required this.color,
    this.secondaryColor,
    this.size = 32,
    this.iconSize,
    this.soft = false,
  });

  @override
  Widget build(BuildContext context) {
    final radius = size * 0.28;
    if (soft) {
      final isDark = Theme.of(context).brightness == Brightness.dark;
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: color.withValues(alpha: isDark ? 0.18 : 0.14),
          borderRadius: BorderRadius.circular(radius),
        ),
        alignment: Alignment.center,
        child: Icon(
          icon,
          color: color,
          size: iconSize ?? size * 0.50,
        ),
      );
    }

    final topColor = Color.lerp(color, Colors.white, 0.18) ?? color;
    final bottomColor =
        secondaryColor ?? (Color.lerp(color, Colors.black, 0.14) ?? color);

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
            color: color.withAlpha(50),
            blurRadius: size * 0.24,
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

/// Одиночная карточка в стиле iOS 27.2.1 (скругление 20, тонкая стеклянная кромка).
class IosGlassCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final Color? tintColor;
  final double borderRadius;

  const IosGlassCard({
    super.key,
    required this.child,
    this.padding,
    this.margin,
    this.onTap,
    this.onLongPress,
    this.tintColor,
    this.borderRadius = AppTheme.cardCornerRadius,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surface = Theme.of(context).colorScheme.surface;
    final bgColor = tintColor != null
        ? Color.alphaBlend(
            tintColor!.withAlpha(isDark ? 26 : 16),
            surface,
          )
        : surface;

    final inner = padding != null ? Padding(padding: padding!, child: child) : child;

    return Container(
      margin: margin,
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(borderRadius),
        border: Border.all(
          color: tintColor != null
              ? tintColor!.withAlpha(isDark ? 65 : 50)
              : AppTheme.glassBorder(context),
          width: AppTheme.cardBorderWidth,
        ),
        boxShadow: AppTheme.cardShadow(context),
      ),
      clipBehavior: Clip.antiAlias,
      child: (onTap != null || onLongPress != null)
          ? Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: onTap,
                onLongPress: onLongPress,
                borderRadius: BorderRadius.circular(borderRadius),
                child: inner,
              ),
            )
          : inner,
    );
  }
}

/// Inset Grouped секция iOS с опциональным заголовком, авто-разделителями и футером.
class IosGroupedSection extends StatelessWidget {
  final String? header;
  final String? footer;
  final List<Widget> children;
  final double dividerIndent;
  final EdgeInsetsGeometry? margin;

  const IosGroupedSection({
    super.key,
    this.header,
    this.footer,
    required this.children,
    this.dividerIndent = 60,
    this.margin,
  });

  @override
  Widget build(BuildContext context) {
    if (children.isEmpty) return const SizedBox.shrink();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;

    return Padding(
      padding: margin ?? EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (header != null && header!.isNotEmpty) IosSectionHeader(header!),
          IosGlassCard(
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
          ),
          if (footer != null && footer!.isNotEmpty) IosSectionFooter(footer!),
        ],
      ),
    );
  }
}

/// Заголовок группы в стиле iOS Settings.
class IosSectionHeader extends StatelessWidget {
  final String text;
  final EdgeInsetsGeometry padding;

  const IosSectionHeader(
    this.text, {
    super.key,
    this.padding = const EdgeInsets.fromLTRB(16, 0, 16, 8),
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Padding(
      padding: padding,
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

/// Пояснение под группой iOS.
class IosSectionFooter extends StatelessWidget {
  final String text;
  final EdgeInsetsGeometry padding;

  const IosSectionFooter(
    this.text, {
    super.key,
    this.padding = const EdgeInsets.fromLTRB(16, 7, 16, 0),
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Padding(
      padding: padding,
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

/// Круглая полупрозрачная стеклянная кнопка (закрытие, действия в шапке/на карте).
class IosCircleIconButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback? onPressed;
  final String? tooltip;
  final Color? iconColor;
  final double size;
  final double iconSize;

  const IosCircleIconButton({
    super.key,
    required this.icon,
    required this.onPressed,
    this.tooltip,
    this.iconColor,
    this.size = 36,
    this.iconSize = 19,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;

    final btn = Material(
      color: isDark ? Colors.white.withAlpha(18) : Colors.black.withAlpha(12),
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onPressed,
        child: SizedBox(
          width: size,
          height: size,
          child: Icon(
            icon,
            color: iconColor ?? onSurface.withAlpha(205),
            size: iconSize,
          ),
        ),
      ),
    );

    if (tooltip != null) {
      return Tooltip(message: tooltip!, child: btn);
    }
    return btn;
  }
}

/// Единая шапка для всех Bottom Sheet в стиле iOS 27.2.1:
/// grab handle + squircle-иконка + заголовок/подзаголовок + круглая кнопка закрытия.
class IosSheetHeader extends StatelessWidget {
  final String title;
  final String? subtitle;
  final int titleMaxLines;
  final int subtitleMaxLines;
  final IconData? icon;
  final Color? iconColor;
  final List<Widget> actions;
  final VoidCallback? onClose;
  final bool closeEnabled;
  final bool showHandle;

  const IosSheetHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.titleMaxLines = 1,
    this.subtitleMaxLines = 1,
    this.icon,
    this.iconColor,
    this.actions = const [],
    this.onClose,
    this.closeEnabled = true,
    this.showHandle = true,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (showHandle)
          Center(
            child: Container(
              margin: const EdgeInsets.only(top: 10, bottom: 6),
              width: 38,
              height: 4,
              decoration: BoxDecoration(
                color: onSurface.withAlpha(55),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 12, 12),
          child: Row(
            children: [
              if (icon != null) ...[
                IosSquircleIcon(
                  icon: icon!,
                  color: iconColor ?? AppTheme.accent(context),
                  size: 36,
                ),
                const SizedBox(width: 12),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: titleMaxLines,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: onSurface,
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.25,
                      ),
                    ),
                    if (subtitle != null && subtitle!.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle!,
                        maxLines: subtitleMaxLines,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: onSurface.withAlpha(140),
                          fontSize: 12.5,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              ...actions,
              const SizedBox(width: 4),
              IosCircleIconButton(
                icon: Icons.close_rounded,
                tooltip: closeEnabled ? 'Закрыть' : 'Подождите завершения',
                size: 32,
                iconSize: 18,
                onPressed: closeEnabled
                    ? (onClose ?? () => Navigator.pop(context))
                    : null,
              ),
            ],
          ),
        ),
        Divider(height: 0.75, thickness: 0.75, color: onSurface.withAlpha(18)),
      ],
    );
  }
}

/// Капсульная стеклянная строка поиска iOS 27.2.1.
class IosSearchBar extends StatelessWidget {
  final TextEditingController controller;
  final FocusNode? focusNode;
  final String hintText;
  final Color? hintColor;
  final double height;
  final ValueChanged<String>? onChanged;
  final VoidCallback? onClear;
  final VoidCallback? onSubmitted;

  const IosSearchBar({
    super.key,
    required this.controller,
    this.focusNode,
    this.hintText = 'Поиск...',
    this.hintColor,
    this.height = 44,
    this.onChanged,
    this.onClear,
    this.onSubmitted,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final hasText = controller.text.isNotEmpty;
    final fontSize = height <= 40 ? 14.0 : 15.0;

    return Container(
      height: height,
      decoration: BoxDecoration(
        color: isDark ? Theme.of(context).colorScheme.surface : Colors.white,
        borderRadius: BorderRadius.circular(AppTheme.pillCornerRadius),
        border: Border.all(
          color: AppTheme.glassBorder(context),
          width: 0.8,
        ),
        boxShadow: AppTheme.cardShadow(context),
      ),
      child: TextField(
        controller: controller,
        focusNode: focusNode,
        onChanged: onChanged,
        onSubmitted: onSubmitted != null ? (_) => onSubmitted!() : null,
        textInputAction: TextInputAction.search,
        textAlignVertical: TextAlignVertical.center,
        style: TextStyle(color: onSurface, fontSize: fontSize),
        decoration: InputDecoration(
          filled: false,
          hintText: hintText,
          hintStyle: TextStyle(color: hintColor ?? onSurface.withAlpha(110), fontSize: fontSize),
          prefixIcon: Icon(
            Icons.search_rounded,
            color: onSurface.withAlpha(125),
            size: height <= 40 ? 18 : 20,
          ),
          prefixIconConstraints: BoxConstraints(minWidth: 38, minHeight: height),
          suffixIcon: hasText
              ? IconButton(
                  tooltip: 'Очистить',
                  padding: EdgeInsets.zero,
                  constraints: BoxConstraints(minWidth: 36, minHeight: height),
                  icon: Icon(
                    Icons.cancel_rounded,
                    color: onSurface.withAlpha(115),
                    size: 18,
                  ),
                  onPressed: () {
                    controller.clear();
                    onChanged?.call('');
                    onClear?.call();
                  },
                )
              : null,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          contentPadding: const EdgeInsets.only(right: 12),
          isDense: true,
        ),
      ),
    );
  }
}

/// Нативный iOS Segmented Control (плавная таблетка-переключатель).
class IosSegmentedControl<T> extends StatefulWidget {
  final Map<T, String> segments;
  final T selected;
  final ValueChanged<T> onChanged;
  final int? columns;

  const IosSegmentedControl({
    super.key,
    required this.segments,
    required this.selected,
    required this.onChanged,
    this.columns,
  }) : assert(columns == null || columns > 0);

  @override
  State<IosSegmentedControl<T>> createState() => _IosSegmentedControlState<T>();
}

class _IosSegmentedControlState<T> extends State<IosSegmentedControl<T>> {
  final _nodes = <T, FocusNode>{};

  @override
  void didUpdateWidget(IosSegmentedControl<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    _nodes.removeWhere((key, node) {
      if (widget.segments.containsKey(key)) return false;
      node.dispose();
      return true;
    });
  }

  @override
  void dispose() {
    for (final node in _nodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final entries = widget.segments.entries.toList();
    final selectedIndex = entries.indexWhere((e) => e.key == widget.selected);
    final columns = widget.columns ?? entries.length;
    final rtl = Directionality.of(context) == TextDirection.rtl;

    void selectStep(int delta) {
      if (entries.isEmpty) return;
      final next = (selectedIndex < 0 ? 0 : selectedIndex) + delta;
      if (next < 0 || next >= entries.length) return;
      final key = entries[next].key;
      _nodes[key]!.requestFocus();
      widget.onChanged(key);
    }

    Widget segment(MapEntry<T, String> entry) {
      final isSelected = entry.key == widget.selected;
      final node = _nodes.putIfAbsent(entry.key, FocusNode.new);
      return Expanded(
        child: ExcludeFocusTraversal(
          excluding: selectedIndex >= 0 && !isSelected,
          child: Semantics(
            button: true,
            selected: isSelected,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              decoration: BoxDecoration(
                color: isSelected
                    ? (isDark ? AppTheme.quaternaryDarkBackground : Colors.white)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(9),
                border: isSelected && isDark
                    ? Border.all(color: Colors.white.withAlpha(24), width: 0.75)
                    : null,
                boxShadow: isSelected && !isDark
                    ? [
                        BoxShadow(
                          color: Colors.black.withAlpha(18),
                          blurRadius: 4,
                          offset: const Offset(0, 1),
                        ),
                      ]
                    : null,
              ),
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                  focusNode: node,
                  borderRadius: BorderRadius.circular(9),
                  focusColor: AppTheme.accent(context).withAlpha(isDark ? 65 : 42),
                  hoverColor: onSurface.withAlpha(14),
                  onTap: () {
                    node.requestFocus();
                    widget.onChanged(entry.key);
                  },
                  child: Container(
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 4),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        entry.value,
                        maxLines: 1,
                        style: TextStyle(
                          color: isSelected ? onSurface : onSurface.withAlpha(145),
                          fontSize: 13,
                          fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () => selectStep(rtl ? 1 : -1),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () => selectStep(rtl ? -1 : 1),
        if (columns < entries.length) ...{
          const SingleActivator(LogicalKeyboardKey.arrowUp): () => selectStep(-columns),
          const SingleActivator(LogicalKeyboardKey.arrowDown): () => selectStep(columns),
        },
      },
      child: Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: isDark ? Colors.white.withAlpha(13) : Colors.black.withAlpha(12),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: AppTheme.glassBorder(context),
            width: 0.7,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var start = 0; start < entries.length; start += columns)
              Row(
                children: [
                  for (final entry in entries.skip(start).take(columns))
                    segment(entry),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// Навигационная строка iOS с squircle-иконкой, подписью, бейджем и стрелкой.
class IosNavTile extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final Color? secondaryIconColor;
  final String title;
  final String? subtitle;
  final String? trailingText;
  final Widget? trailing;
  final int badgeCount;
  final bool badgeIsError;
  final bool showChevron;
  final bool isDestructive;
  final VoidCallback? onTap;

  const IosNavTile({
    super.key,
    required this.icon,
    required this.iconColor,
    this.secondaryIconColor,
    required this.title,
    this.subtitle,
    this.trailingText,
    this.trailing,
    this.badgeCount = 0,
    this.badgeIsError = false,
    this.showChevron = true,
    this.isDestructive = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final accent = AppTheme.accent(context);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          child: Row(
            children: [
              IosSquircleIcon(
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
                        color: isDestructive ? AppTheme.red(context) : onSurface,
                        fontSize: 15.5,
                        fontWeight: FontWeight.w500,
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
              if (trailing != null) ...[
                const SizedBox(width: 8),
                trailing!,
              ] else if (badgeCount > 0) ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: badgeIsError ? AppTheme.red(context) : accent,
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
                  style: TextStyle(color: onSurface.withAlpha(130), fontSize: 13.5),
                ),
              ],
              if (showChevron) ...[
                const SizedBox(width: 4),
                Icon(Icons.chevron_right_rounded, color: onSurface.withAlpha(90), size: 20),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Статусная капсула (пилюля) с цветной точкой или иконкой.
class IosStatusPill extends StatelessWidget {
  final String label;
  final Color color;
  final IconData? icon;
  final bool showDot;
  final int? maxLines;

  const IosStatusPill({
    super.key,
    required this.label,
    required this.color,
    this.icon,
    this.showDot = false,
    this.maxLines = 1,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withAlpha(isDark ? 36 : 24),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withAlpha(isDark ? 70 : 50), width: 0.7),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showDot) ...[
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 6),
          ] else if (icon != null) ...[
            Icon(icon, size: 13, color: color),
            const SizedBox(width: 5),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: maxLines,
              overflow: maxLines == null ? TextOverflow.clip : TextOverflow.ellipsis,
              style: TextStyle(
                color: color,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Дружелюбный пустой экран в стиле iOS 27.2.1.
class IosEmptyState extends StatelessWidget {
  final IconData icon;
  final Color? iconColor;
  final String title;
  final String? subtitle;
  final Color? subtitleColor;
  final Widget? action;

  const IosEmptyState({
    super.key,
    required this.icon,
    this.iconColor,
    required this.title,
    this.subtitle,
    this.subtitleColor,
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final color = iconColor ?? AppTheme.accent(context);

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              IosSquircleIcon(
                icon: icon,
                color: color,
                size: 58,
                iconSize: 30,
              ),
              const SizedBox(height: 16),
              Text(
                title,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: onSurface,
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.3,
                ),
              ),
              if (subtitle != null && subtitle!.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  subtitle!,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: subtitleColor ?? onSurface.withAlpha(140),
                    fontSize: 13.5,
                    height: 1.4,
                  ),
                ),
              ],
              if (action != null) ...[
                const SizedBox(height: 18),
                action!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Строка «Метка — Значение» для карточек деталей в стиле iOS.
class IosDetailRow extends StatelessWidget {
  final String label;
  final String value;
  final IconData? icon;
  final Color? iconColor;
  final Color? valueColor;
  final VoidCallback? onTap;

  const IosDetailRow({
    super.key,
    required this.label,
    required this.value,
    this.icon,
    this.iconColor,
    this.valueColor,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          if (icon != null) ...[
            Icon(icon, size: 18, color: iconColor ?? onSurface.withAlpha(135)),
            const SizedBox(width: 10),
          ],
          Text(
            label,
            style: TextStyle(
              color: onSurface.withAlpha(145),
              fontSize: 14.5,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: TextStyle(
                color: valueColor ?? onSurface,
                fontSize: 14.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          if (onTap != null) ...[
            const SizedBox(width: 4),
            Icon(Icons.chevron_right_rounded, size: 18, color: onSurface.withAlpha(90)),
          ],
        ],
      ),
    );

    if (onTap != null) {
      return InkWell(onTap: onTap, child: content);
    }
    return content;
  }
}

/// Круглая стеклянная кнопка для PopupMenuButton в стиле iOS 27.2.1 —
/// визуально идентична [IosCircleIconButton], чтобы все кнопки AppBar были едиными.
class IosCirclePopupMenuButton<T> extends StatelessWidget {
  final IconData icon;
  final String? tooltip;
  final bool enabled;
  final bool isLoading;
  final PopupMenuItemSelected<T>? onSelected;
  final PopupMenuItemBuilder<T> itemBuilder;
  final Color? iconColor;
  final double size;
  final double iconSize;

  const IosCirclePopupMenuButton({
    super.key,
    required this.icon,
    required this.itemBuilder,
    this.tooltip,
    this.enabled = true,
    this.isLoading = false,
    this.onSelected,
    this.iconColor,
    this.size = 36,
    this.iconSize = 19,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;

    return PopupMenuButton<T>(
      enabled: enabled && !isLoading,
      tooltip: tooltip ?? '',
      onSelected: onSelected,
      itemBuilder: itemBuilder,
      offset: const Offset(0, 42),
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: isDark ? Colors.white.withAlpha(18) : Colors.black.withAlpha(12),
          shape: BoxShape.circle,
        ),
        alignment: Alignment.center,
        child: isLoading
            ? SizedBox(
                width: iconSize - 2,
                height: iconSize - 2,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: iconColor ?? onSurface.withAlpha(205),
                ),
              )
            : Icon(
                icon,
                color: iconColor ?? onSurface.withAlpha(205),
                size: iconSize,
              ),
      ),
    );
  }
}

/// Единая стеклянная оболочка модального диалога (создание/редактирование
/// дома, котельной, инцидента, выбор объектов) в стиле iOS 27.2.1.
class IosDialogShell extends StatelessWidget {
  final Widget child;
  final double maxWidth;
  final EdgeInsets insetPadding;

  const IosDialogShell({
    super.key,
    required this.child,
    this.maxWidth = 640,
    this.insetPadding = const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
  });

  @override
  Widget build(BuildContext context) {
    final screenSize = MediaQuery.sizeOf(context);
    final width = AppTheme.dialogWidth(context, maxWidth: maxWidth);
    final maxHeight = (screenSize.height - insetPadding.vertical).clamp(320.0, 960.0);

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: insetPadding,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: width, maxHeight: maxHeight),
        child: Container(
          width: width,
          decoration: BoxDecoration(
            color: Theme.of(context).scaffoldBackgroundColor,
            borderRadius: BorderRadius.circular(AppTheme.sheetCornerRadius),
            border: Border.all(color: AppTheme.glassBorder(context), width: 0.9),
            boxShadow: AppTheme.cardShadow(context),
          ),
          clipBehavior: Clip.antiAlias,
          child: child,
        ),
      ),
    );
  }
}

/// Единый диалог подтверждения в стиле iOS 27.2.1.
Future<bool> showIosConfirmDialog(
  BuildContext context, {
  required String title,
  required String message,
  String cancelLabel = 'Отмена',
  String confirmLabel = 'Подтвердить',
  bool isDestructive = false,
  bool barrierDismissible = true,
  IconData? icon,
}) async {
  final color = isDestructive ? AppTheme.red(context) : AppTheme.accent(context);
  final answer = await showDialog<bool>(
    context: context,
    barrierDismissible: barrierDismissible,
    builder: (ctx) => AlertDialog(
      title: Row(
        children: [
          if (icon != null) ...[
            IosSquircleIcon(icon: icon, color: color, size: 32),
            const SizedBox(width: 12),
          ],
          Expanded(child: Text(title)),
        ],
      ),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: Text(cancelLabel),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: color),
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
  return answer == true;
}

/// Мягкий атмосферный фон в стиле iOS 27.2.1 / macOS Liquid Glass.
///
/// Заменяет резкую «чёрную пустоту» спокойным глубоким градиентом с еле
/// заметными световыми бликами — приятно для глаз на больших мониторах и
/// подчёркивает стеклянный объём карточек без нагрузки на GPU.
class IosAmbientBackdrop extends StatelessWidget {
  final Widget child;

  const IosAmbientBackdrop({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final baseGradient = isDark
        ? const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Color(0xFF0E1422),
              Color(0xFF141D32),
              Color(0xFF0E1421),
            ],
            stops: [0.0, 0.52, 1.0],
          )
        : const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Color(0xFFEDF1F8),
              Color(0xFFF5F7FC),
              Color(0xFFEAEFF7),
            ],
            stops: [0.0, 0.52, 1.0],
          );

    return Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: RepaintBoundary(
              child: _AmbientLayer(gradient: baseGradient, isDark: isDark),
            ),
          ),
        ),
        child,
      ],
    );
  }
}

// The backdrop contains only soft gradients. Render those once at a
// bounded resolution, leaving text, controls and list rows at native DPR.
class _AmbientLayer extends StatefulWidget {
  const _AmbientLayer({required this.gradient, required this.isDark});
  final LinearGradient gradient;
  final bool isDark;

  @override
  State<_AmbientLayer> createState() => _AmbientLayerState();
}

class _AmbientLayerState extends State<_AmbientLayer> {
  ui.Image? _image;
  bool? _dark;

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (_, constraints) {
      final size = constraints.biggest;
      if (size.isEmpty || !size.isFinite) return const SizedBox.shrink();
      final scale = math.min(1.0, 384 / size.longestSide);
      final width = math.max(1, (size.width * scale).round());
      final height = math.max(1, (size.height * scale).round());
      if (_dark != widget.isDark || _image?.width != width || _image?.height != height) {
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        final pixels = Size(width.toDouble(), height.toDouble());
        final rect = Offset.zero & pixels;
        canvas.drawRect(rect, Paint()..shader = widget.gradient.createShader(rect));
        _IosAmbientGlowPainter(isDark: widget.isDark).paint(canvas, pixels);
        final picture = recorder.endRecording();
        try {
          final next = picture.toImageSync(width, height);
          _image?.dispose();
          _image = next;
          _dark = widget.isDark;
        } finally {
          picture.dispose();
        }
      }
      return RawImage(image: _image, fit: BoxFit.fill, filterQuality: FilterQuality.none);
    });
  }
}

class _IosAmbientGlowPainter extends CustomPainter {
  final bool isDark;

  const _IosAmbientGlowPainter({required this.isDark});

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final maxDim = size.width > size.height ? size.width : size.height;

    void drawGlow(Offset center, double radius, Color color) {
      final paint = Paint()
        ..shader = RadialGradient(
          colors: [color, color.withAlpha(0)],
        ).createShader(Rect.fromCircle(center: center, radius: radius));
      canvas.drawCircle(center, radius, paint);
    }

    if (isDark) {
      drawGlow(
        Offset(size.width * 0.14, size.height * 0.08),
        maxDim * 0.50,
        AppTheme.primaryBlue.withAlpha(28),
      );
      drawGlow(
        Offset(size.width * 0.86, size.height * 0.18),
        maxDim * 0.45,
        AppTheme.systemIndigo.withAlpha(24),
      );
      drawGlow(
        Offset(size.width * 0.50, size.height * 0.92),
        maxDim * 0.48,
        AppTheme.systemTeal.withAlpha(18),
      );
    } else {
      drawGlow(
        Offset(size.width * 0.16, size.height * 0.10),
        maxDim * 0.46,
        AppTheme.primaryBlueLight.withAlpha(15),
      );
      drawGlow(
        Offset(size.width * 0.85, size.height * 0.20),
        maxDim * 0.42,
        AppTheme.systemIndigo.withAlpha(13),
      );
      drawGlow(
        Offset(size.width * 0.48, size.height * 0.92),
        maxDim * 0.44,
        AppTheme.systemMint.withAlpha(11),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _IosAmbientGlowPainter oldDelegate) =>
      oldDelegate.isDark != isDark;
}

/// Адаптивный контейнер для контента экранов.
///
/// На мобильных и на десктопах (Windows / macOS) заполняет всю ширину окна
/// с мягким атмосферным фоном iOS 27.2.1 без пустых чёрных полос по бокам.
class IosAdaptiveBody extends StatelessWidget {
  final Widget child;
  final double? maxWidth;
  final bool addDesktopPadding;
  final bool useAmbientBackdrop;

  const IosAdaptiveBody({
    super.key,
    required this.child,
    this.maxWidth,
    this.addDesktopPadding = true,
    this.useAmbientBackdrop = true,
  });

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final extraHPad = !addDesktopPadding
        ? 0.0
        : width >= 1500
            ? 20.0
            : width >= 1000
                ? 10.0
                : 0.0;

    Widget content = extraHPad > 0
        ? Padding(
            padding: EdgeInsets.symmetric(horizontal: extraHPad),
            child: child,
          )
        : child;

    if (maxWidth != null) {
      content = Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth!),
          child: content,
        ),
      );
    }

    final wrapped = SizedBox(width: double.infinity, child: content);
    if (!useAmbientBackdrop) return wrapped;
    return IosAmbientBackdrop(child: wrapped);
  }
}

/// Плавающая поверхность Apple Maps iOS 26/27 Liquid Glass для HUD-кнопок на карте:
/// нейтральное матовое стекло с размытием, верхним specular-бликом, тонкой белой
/// кромкой и опциональным мягким цветовым тинтом (без кислотных заливок и рамок).
class IosMapLiquidGlass extends StatelessWidget {
  final Widget child;
  final BorderRadius borderRadius;
  final Color? tint;
  final Color? solidColor;
  final VoidCallback? onTap;
  final Key? inkWellKey;

  const IosMapLiquidGlass({
    super.key,
    required this.child,
    required this.borderRadius,
    this.tint,
    this.solidColor,
    this.onTap,
    this.inkWellKey,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    // Filtering the map behind every floating control can dominate raster
    // time even when only the list moves. Use a denser tint for contrast.
    final blur = theme.platform != TargetPlatform.android &&
        theme.platform != TargetPlatform.windows;
    final baseBg = solidColor ??
        (isDark
            ? const Color(0xFF1A202E).withValues(alpha: blur ? 0.56 : 0.94)
            : Colors.white.withValues(alpha: blur ? 0.72 : 0.96));
    final effectiveBg = (solidColor == null && tint != null)
        ? Color.alphaBlend(
            tint!.withValues(alpha: isDark ? 0.20 : 0.13),
            baseBg,
          )
        : baseBg;
    final borderColor = solidColor != null
        ? Colors.white.withValues(alpha: 0.28)
        : Colors.white.withValues(alpha: isDark ? 0.22 : 0.78);

    Widget content = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        gradient: solidColor == null
            ? LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.white.withValues(alpha: isDark ? 0.14 : 0.34),
                  Colors.white.withValues(alpha: 0.0),
                  Colors.white.withValues(alpha: isDark ? 0.04 : 0.08),
                ],
                stops: const [0.0, 0.45, 1.0],
              )
            : null,
        border: Border.all(color: borderColor, width: 0.8),
      ),
      child: child,
    );

    if (onTap != null) {
      content = Material(
        color: Colors.transparent,
        child: InkWell(
          key: inkWellKey,
          onTap: onTap,
          borderRadius: borderRadius,
          child: content,
        ),
      );
    } else {
      content = Material(color: Colors.transparent, child: content);
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        boxShadow: [
          BoxShadow(
            color: (solidColor ?? Colors.black).withValues(
              alpha: solidColor != null ? 0.32 : (isDark ? 0.36 : 0.14),
            ),
            blurRadius: 14,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: borderRadius,
        child: BackdropFilter(
          enabled: blur,
          filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
          child: ColoredBox(
            color: effectiveBg,
            child: content,
          ),
        ),
      ),
    );
  }
}
