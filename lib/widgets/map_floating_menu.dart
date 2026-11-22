import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../utils/app_theme.dart';

/// Описание одного пункта выпадающего меню карты.
///
/// Если задан непустой список [children], пункт работает как раскрываемое
/// подменю: нажатие на него раскрывает/сворачивает вложенные пункты,
/// не закрывая само меню.
class MapMenuEntry {
  final IconData icon;
  final String label;
  final Color accentColor;
  final VoidCallback? onTap;
  final bool showChevron;
  final bool sectionBreakBefore;
  final List<MapMenuEntry> children;

  const MapMenuEntry({
    required this.icon,
    required this.label,
    required this.accentColor,
    this.onTap,
    this.showChevron = true,
    this.sectionBreakBefore = false,
    this.children = const [],
  });

  bool get hasChildren => children.isNotEmpty;
}

/// Компактная кнопка меню в правом верхнем углу карты и выпадающая панель.
///
/// Все пункты выровнены по левому краю, шевроны прижаты к правому краю,
/// появление/скрытие анимировано scale + fade от правого верхнего угла.
class MapFloatingMenu extends StatefulWidget {
  final bool isOpen;
  final VoidCallback onToggle;
  final VoidCallback onClose;
  final List<MapMenuEntry> entries;

  const MapFloatingMenu({
    super.key,
    required this.isOpen,
    required this.onToggle,
    required this.onClose,
    required this.entries,
  });

  @override
  State<MapFloatingMenu> createState() => _MapFloatingMenuState();
}

class _MapFloatingMenuState extends State<MapFloatingMenu>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _scaleAnim;
  late final Animation<double> _fadeAnim;
  int? _expandedIndex;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 200),
      reverseDuration: const Duration(milliseconds: 150),
      value: widget.isOpen ? 1.0 : 0.0,
    );
    _scaleAnim = Tween<double>(begin: 0.90, end: 1.0).animate(
      CurvedAnimation(
        parent: _controller,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic,
      ),
    );
    _fadeAnim = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOut,
      reverseCurve: Curves.easeIn,
    );
  }

  @override
  void didUpdateWidget(covariant MapFloatingMenu oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isOpen != oldWidget.isOpen) {
      if (widget.isOpen) {
        _controller.forward();
      } else {
        _expandedIndex = null;
        _controller.reverse();
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _toggleSubmenu(int index) {
    HapticFeedback.selectionClick();
    setState(() {
      _expandedIndex = _expandedIndex == index ? null : index;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final screenSize = MediaQuery.of(context).size;
    final menuWidth = math.min(236.0, screenSize.width - 24);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        _buildTriggerButton(isDark),
        AnimatedBuilder(
          animation: _controller,
          builder: (context, child) {
            if (_controller.isDismissed) {
              return const SizedBox.shrink();
            }
            return IgnorePointer(
              ignoring: !widget.isOpen,
              child: FadeTransition(
                opacity: _fadeAnim,
                child: ScaleTransition(
                  scale: _scaleAnim,
                  alignment: Alignment.topRight,
                  child: child,
                ),
              ),
            );
          },
          child: _buildDropdownPanel(context, isDark, menuWidth, screenSize.height),
        ),
      ],
    );
  }

  Widget _buildTriggerButton(bool isDark) {
    final activeBlue = isDark ? AppTheme.primaryBlue : AppTheme.primaryBlueLight;
    final bgColor = widget.isOpen
        ? activeBlue
        : (isDark
            ? const Color(0xFF1C1C1E).withValues(alpha: 0.88)
            : Colors.white.withValues(alpha: 0.92));
    final borderColor = widget.isOpen
        ? Colors.white.withValues(alpha: 0.22)
        : (isDark
            ? Colors.white.withValues(alpha: 0.14)
            : Colors.black.withValues(alpha: 0.08));
    final iconColor = widget.isOpen
        ? Colors.white
        : (isDark ? Colors.white : const Color(0xFF1C1C1E));

    return Semantics(
      button: true,
      label: widget.isOpen ? 'Закрыть меню' : 'Открыть меню',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: const ValueKey('map_floating_menu_button'),
          onTap: () {
            HapticFeedback.selectionClick();
            widget.onToggle();
          },
          borderRadius: BorderRadius.circular(14),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOutCubic,
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: bgColor,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: borderColor, width: 0.9),
                  boxShadow: [
                    BoxShadow(
                      color: (widget.isOpen ? activeBlue : Colors.black)
                          .withValues(alpha: widget.isOpen ? 0.35 : (isDark ? 0.35 : 0.14)),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 180),
                  transitionBuilder: (child, animation) => RotationTransition(
                    turns: Tween(begin: 0.75, end: 1.0).animate(animation),
                    child: FadeTransition(opacity: animation, child: child),
                  ),
                  child: Icon(
                    widget.isOpen ? Icons.close_rounded : Icons.menu_rounded,
                    key: ValueKey(widget.isOpen),
                    color: iconColor,
                    size: 21,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDropdownPanel(
    BuildContext context,
    bool isDark,
    double menuWidth,
    double screenHeight,
  ) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final panelColor = isDark
        ? const Color(0xFF1C1C1E).withValues(alpha: 0.92)
        : Colors.white.withValues(alpha: 0.95);
    final borderColor = isDark
        ? Colors.white.withValues(alpha: 0.12)
        : Colors.black.withValues(alpha: 0.08);

    final children = <Widget>[];
    for (int i = 0; i < widget.entries.length; i++) {
      final entry = widget.entries[i];
      if (i > 0) {
        if (entry.sectionBreakBefore) {
          children.add(
            Container(
              height: 1,
              margin: const EdgeInsets.symmetric(vertical: 3, horizontal: 10),
              color: onSurface.withValues(alpha: isDark ? 0.13 : 0.10),
            ),
          );
        } else {
          children.add(
            Divider(
              height: 1,
              thickness: 0.5,
              indent: 48,
              endIndent: 12,
              color: onSurface.withValues(alpha: isDark ? 0.08 : 0.07),
            ),
          );
        }
      }
      children.add(_buildItem(context, i, entry, isDark, onSurface));
    }

    return Container(
      key: const ValueKey('map_floating_menu_panel'),
      width: menuWidth,
      margin: const EdgeInsets.only(top: 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.42 : 0.16),
            blurRadius: 24,
            offset: const Offset(0, 8),
          ),
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.16 : 0.05),
            blurRadius: 4,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(18),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
          child: Container(
            decoration: BoxDecoration(
              color: panelColor,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: borderColor, width: 0.9),
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: screenHeight * 0.65),
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: children,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildItem(
    BuildContext context,
    int index,
    MapMenuEntry entry,
    bool isDark,
    Color onSurface,
  ) {
    final isExpanded = entry.hasChildren && _expandedIndex == index;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: () {
                if (entry.hasChildren) {
                  _toggleSubmenu(index);
                  return;
                }
                HapticFeedback.selectionClick();
                widget.onClose();
                entry.onTap?.call();
              },
              borderRadius: BorderRadius.circular(10),
              splashColor: entry.accentColor.withValues(alpha: 0.12),
              highlightColor: entry.accentColor.withValues(alpha: 0.06),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                child: Row(
                  children: [
                    Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: entry.accentColor.withValues(alpha: isDark ? 0.18 : 0.12),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Icon(entry.icon, color: entry.accentColor, size: 16),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        entry.label,
                        style: TextStyle(
                          color: onSurface,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                          letterSpacing: -0.15,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (entry.hasChildren) ...[
                      const SizedBox(width: 4),
                      AnimatedRotation(
                        turns: isExpanded ? 0.5 : 0.0,
                        duration: const Duration(milliseconds: 180),
                        curve: Curves.easeOutCubic,
                        child: Icon(
                          Icons.keyboard_arrow_down_rounded,
                          color: isExpanded
                              ? entry.accentColor
                              : onSurface.withValues(alpha: 0.45),
                          size: 18,
                        ),
                      ),
                    ] else if (entry.showChevron) ...[
                      const SizedBox(width: 4),
                      Icon(
                        Icons.chevron_right_rounded,
                        color: onSurface.withValues(alpha: 0.35),
                        size: 16,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
        if (entry.hasChildren)
          AnimatedSize(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: isExpanded
                ? _buildSubmenu(context, entry, isDark, onSurface)
                : const SizedBox.shrink(),
          ),
      ],
    );
  }

  Widget _buildSubmenu(
    BuildContext context,
    MapMenuEntry parent,
    bool isDark,
    Color onSurface,
  ) {
    final subChildren = <Widget>[];
    for (int i = 0; i < parent.children.length; i++) {
      final child = parent.children[i];
      if (i > 0) {
        subChildren.add(
          Divider(
            height: 1,
            thickness: 0.5,
            indent: 38,
            endIndent: 8,
            color: onSurface.withValues(alpha: isDark ? 0.08 : 0.07),
          ),
        );
      }
      subChildren.add(
        Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: () {
              HapticFeedback.selectionClick();
              widget.onClose();
              child.onTap?.call();
            },
            borderRadius: BorderRadius.circular(8),
            splashColor: child.accentColor.withValues(alpha: 0.12),
            highlightColor: child.accentColor.withValues(alpha: 0.06),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
              child: Row(
                children: [
                  Container(
                    width: 22,
                    height: 22,
                    decoration: BoxDecoration(
                      color: child.accentColor.withValues(alpha: isDark ? 0.18 : 0.12),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Icon(child.icon, color: child.accentColor, size: 13.5),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      child.label,
                      style: TextStyle(
                        color: onSurface.withValues(alpha: 0.92),
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                        letterSpacing: -0.1,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (child.showChevron) ...[
                    const SizedBox(width: 4),
                    Icon(
                      Icons.chevron_right_rounded,
                      color: onSurface.withValues(alpha: 0.3),
                      size: 14,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 2, 6, 4),
      padding: const EdgeInsets.symmetric(vertical: 2, horizontal: 2),
      decoration: BoxDecoration(
        color: onSurface.withValues(alpha: isDark ? 0.05 : 0.04),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: parent.accentColor.withValues(alpha: isDark ? 0.22 : 0.18),
          width: 0.8,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: subChildren,
      ),
    );
  }
}
