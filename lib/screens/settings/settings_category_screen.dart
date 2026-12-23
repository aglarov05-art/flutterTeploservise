import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../utils/app_theme.dart';
import 'settings_catalog.dart';
import 'settings_ios_widgets.dart';
import '../../widgets/ios_ui.dart';

/// Экран выбранной категории настроек (для мобильного push-перехода).
///
/// Принимает [categoryBuilder] с [WidgetRef], чтобы реактивные виджеты
/// (тема, подложка карты, очередь синхронизации, права) мгновенно
/// перерисовывались прямо на экране категории.
class SettingsCategoryScreen extends ConsumerWidget {
  final SettingsCategory Function(BuildContext context, WidgetRef ref)
      categoryBuilder;
  final String? highlightedEntryId;

  const SettingsCategoryScreen({
    super.key,
    required this.categoryBuilder,
    this.highlightedEntryId,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final category = categoryBuilder(context, ref);
    final onSurface = Theme.of(context).colorScheme.onSurface;

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        surfaceTintColor: Colors.transparent,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_ios_new_rounded, color: onSurface, size: 20),
          tooltip: 'Назад',
          onPressed: () => Navigator.pop(context),
        ),
        title: Text(
          category.title,
          style: TextStyle(
            color: onSurface,
            fontWeight: FontWeight.w600,
            fontSize: 17,
          ),
        ),
        centerTitle: true,
      ),
      body: SettingsCategoryBody(
        category: category,
        highlightedEntryId: highlightedEntryId,
      ),
    );
  }
}

/// Тело категории с вводной карточкой и сгруппированными подкатегориями.
///
/// Используется как на отдельном [SettingsCategoryScreen] (мобильные),
/// так и в правой панели двухколоночного Split View на широких экранах.
class SettingsCategoryBody extends StatefulWidget {
  final SettingsCategory category;
  final String? highlightedEntryId;
  final EdgeInsetsGeometry padding;

  const SettingsCategoryBody({
    super.key,
    required this.category,
    this.highlightedEntryId,
    this.padding = const EdgeInsets.fromLTRB(16, 8, 16, 36),
  });

  @override
  State<SettingsCategoryBody> createState() => _SettingsCategoryBodyState();
}

class _SettingsCategoryBodyState extends State<SettingsCategoryBody> {
  String? _activeHighlightId;
  Timer? _highlightTimer;
  final Map<String, GlobalKey> _entryKeys = {};

  @override
  void initState() {
    super.initState();
    _triggerHighlightIfNeeded(widget.highlightedEntryId);
  }

  @override
  void didUpdateWidget(covariant SettingsCategoryBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.highlightedEntryId != oldWidget.highlightedEntryId ||
        widget.category.id != oldWidget.category.id) {
      _triggerHighlightIfNeeded(widget.highlightedEntryId);
    }
  }

  @override
  void dispose() {
    _highlightTimer?.cancel();
    super.dispose();
  }

  void _triggerHighlightIfNeeded(String? entryId) {
    _highlightTimer?.cancel();
    _activeHighlightId = entryId;
    if (entryId == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _activeHighlightId != entryId) return;
      final ctx = _entryKeys[entryId]?.currentContext;
      if (ctx != null && mounted) {
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
          alignment: 0.25,
        );
      }
      _highlightTimer = Timer(const Duration(milliseconds: 1400), () {
        if (mounted && _activeHighlightId == entryId) {
          setState(() => _activeHighlightId = null);
        }
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppTheme.accent(context);
    final visibleSubgroups =
        widget.category.subgroups.where((g) => g.hasVisibleEntries).toList();

    return Align(
      alignment: Alignment.topCenter,
      child: IosAdaptiveBody(
        child: ListView(
          padding: widget.padding,
          children: [
            SettingsCategoryIntroCard(category: widget.category),
            const SizedBox(height: 22),
            for (int gIdx = 0; gIdx < visibleSubgroups.length; gIdx++) ...[
              if (visibleSubgroups[gIdx].title != null &&
                  visibleSubgroups[gIdx].title!.isNotEmpty)
                SettingsSectionLabel(visibleSubgroups[gIdx].title!),
              SettingsGlassGroup(
                dividerIndent: visibleSubgroups[gIdx]
                        .visibleEntries
                        .any((e) => e.isInlineWidget)
                    ? 16
                    : 60,
                children: [
                  for (final entry in visibleSubgroups[gIdx].visibleEntries)
                    _wrapHighlight(
                      entry: entry,
                      isHighlighted: _activeHighlightId == entry.id,
                      accent: accent,
                      isDark: isDark,
                      child: entry.customBuilder != null
                          ? entry.customBuilder!(context)
                          : SettingsNavTile(
                              icon: entry.icon,
                              iconColor: entry.iconColor,
                              title: entry.title,
                              subtitle: entry.subtitle,
                              trailingText: entry.trailingText,
                              badgeCount: entry.badgeCount,
                              badgeIsError: entry.badgeIsError,
                              showChevron: entry.showChevron,
                              isDestructive: entry.isDestructive,
                              onTap: entry.action(context),
                            ),
                    ),
                ],
              ),
              if (visibleSubgroups[gIdx].footer != null &&
                  visibleSubgroups[gIdx].footer!.isNotEmpty)
                SettingsSectionFooter(visibleSubgroups[gIdx].footer!),
              if (gIdx < visibleSubgroups.length - 1)
                const SizedBox(height: 22),
            ],
          ],
        ),
      ),
    );
  }

  Widget _wrapHighlight({
    required SettingsEntry entry,
    required bool isHighlighted,
    required Color accent,
    required bool isDark,
    required Widget child,
  }) {
    final key = _entryKeys.putIfAbsent(entry.id, () => GlobalKey());
    return AnimatedContainer(
      key: key,
      duration: const Duration(milliseconds: 350),
      color: isHighlighted
          ? accent.withAlpha(isDark ? 45 : 28)
          : Colors.transparent,
      child: child,
    );
  }
}
