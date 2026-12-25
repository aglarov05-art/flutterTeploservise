import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/address_matcher_models.dart';
import '../utils/app_theme.dart';
import 'address_matcher_pulse.dart';
import '../widgets/ios_ui.dart';
import 'review_common_widgets.dart';

/// Человекочитаемые подписи, цвета статусов и очистка технического жаргона
/// для модуля «Сравнение адресов».
class AddressMatcherLabels {
  AddressMatcherLabels._();

  /// Дробные оценки должны оставаться по ту же сторону выбранного порога.
  static String score(double value) => value == value.truncateToDouble()
      ? '${value.toInt()}%'
      : '${value.toString().replaceFirst('.', ',')}%';

  static String statusLabel(String status) => switch (status) {
        'AUTO' => 'Совпало автоматически',
        'DISPUTED' || 'REVIEW' => 'Требует проверки',
        'MANUAL' => 'Исправлено вручную',
        'CUSTOM_TEXT' => 'Вписано вручную',
        'NOT_FOUND' => 'Не найдено',
        'NO_ADDRESS_DATA' => 'Не похоже на адрес',
        'SKIPPED' => 'Пропущено',
        _ => 'Требует проверки',
      };

  static String statusShortLabel(String status) => switch (status) {
        'AUTO' => 'Автоматически',
        'DISPUTED' || 'REVIEW' => 'Требует проверки',
        'MANUAL' => 'Исправлено вручную',
        'CUSTOM_TEXT' => 'Вписано вручную',
        'NOT_FOUND' => 'Не найдено',
        'NO_ADDRESS_DATA' => 'Не похоже на адрес',
        'SKIPPED' => 'Пропущено',
        _ => 'Требует проверки',
      };

  static Color statusColor(BuildContext context, String status) =>
      switch (status) {
        'AUTO' => AppTheme.green(context),
        'DISPUTED' || 'REVIEW' => AppTheme.orange(context),
        'MANUAL' || 'CUSTOM_TEXT' => AppTheme.accent(context),
        'NOT_FOUND' => AppTheme.red(context),
        _ => Theme.of(context).colorScheme.onSurfaceVariant,
      };

  static IconData statusIcon(String status) => switch (status) {
        'AUTO' => Icons.check_circle_outline_rounded,
        'DISPUTED' || 'REVIEW' => Icons.help_outline_rounded,
        'MANUAL' => Icons.edit_outlined,
        'CUSTOM_TEXT' => Icons.drive_file_rename_outline_rounded,
        'NOT_FOUND' => Icons.highlight_off_rounded,
        'NO_ADDRESS_DATA' => Icons.notes_rounded,
        'SKIPPED' => Icons.skip_next_rounded,
        _ => Icons.help_outline_rounded,
      };

  static String stageLabel(String stage) => switch (stage.toLowerCase()) {
        'pending' || 'init' => 'Запускаем сравнение…',
        'queued' => 'В очереди',
        'loading' => 'Загружаем данные…',
        'parsing' => 'Разбираем адреса…',
        'indexing' => 'Подготавливаем справочник...',
        'snapshot' => 'Сохраняем эталонные адреса…',
        'scoring' || 'matching' => 'Ищем совпадения...',
        'llm' => 'Уточняем спорные адреса через ИИ...',
        'pulse' => 'Pulse AI проверяет адреса…',
        'dadata' => 'Проверяем адреса через DaData...',
        'saving' => 'Сохраняем результаты...',
        'done' => 'Готово!',
        'failed' => 'Ошибка сравнения',
        'interrupted' || 'cancelled' => 'Остановлено',
        _ => 'Выполняем сравнение...',
      };

  static String relationLabel(String relation) => switch (relation) {
        'exact_match' => 'Точное совпадение',
        'typo_or_alias_match' => 'Опечатка или другое название',
        'diff_corpus_or_letter' => 'Отличается корпус или литера',
        'org_at_same_address' => 'Организация по этому адресу',
        'different_address' => 'Другой адрес',
        _ => 'Требует проверки',
      };

  /// Убирает технический жаргон из текстовых пояснений бэкенда.
  static String humanizeReason(String raw) {
    if (raw.trim().isEmpty) return '';
    var s = raw.trim();
    s = s.replaceAll(
      RegExp(r'margin\s*[<≤]\s*\d+(\.\d+)?', caseSensitive: false),
      'Есть два очень похожих варианта',
    );
    s = s.replaceAll(
      RegExp(r'отрыв\s*[<≤]\s*\d+(\.\d+)?%?', caseSensitive: false),
      'Есть два очень похожих варианта',
    );
    s = s.replaceAll(
      RegExp(r'малый отрыв[^;·.]*', caseSensitive: false),
      'Есть два очень похожих варианта',
    );
    s = s.replaceAll('sub_code', 'корпус/литера');
    s = s.replaceAll('street_kind', 'тип улицы');
    s = s.replaceAll('apartment', 'квартира');
    s = s.replaceAll('NO_ADDRESS_DATA', 'Не похоже на адрес');
    s = s.replaceAll('CUSTOM_TEXT', 'Вписано вручную');
    s = s.replaceAll('DISPUTED', 'Требует проверки');
    s = s.replaceAll('REVIEW', 'Требует проверки');
    s = s.replaceAll('Коллизии N-к-1', 'Несколько строк на один адрес');
    return s;
  }
}

/// Спокойный цветной бейдж статуса адреса (адаптируется под светлую и тёмную тему).
class AddressStatusBadge extends StatelessWidget {
  final String status;
  final double? confidence;
  final bool compact;

  const AddressStatusBadge({
    super.key,
    required this.status,
    this.confidence,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final color = AddressMatcherLabels.statusColor(context, status);
    final label = compact
        ? AddressMatcherLabels.statusShortLabel(status)
        : AddressMatcherLabels.statusLabel(status);
    final text = confidence != null && confidence! > 0
        ? '$label · ${AddressMatcherLabels.score(confidence!)}'
        : label;

    return ReviewStatusBadge(
      label: text,
      icon: AddressMatcherLabels.statusIcon(status),
      color: color,
      compact: compact,
    );
  }
}

/// Верхняя полоса 3-шагового сценария (Stepper / Segmented Header) в стиле iOS 27.
class StepHeader extends StatelessWidget {
  /// 0 = Выбор списков, 1 = Проверка и редактирование, 2 = Скачать отчёт.
  final int currentStep;
  final bool hasSession;
  final int remainingToCheck;
  final ValueChanged<int> onStepSelected;

  const StepHeader({
    super.key,
    required this.currentStep,
    required this.hasSession,
    required this.remainingToCheck,
    required this.onStepSelected,
  });

  @override
  Widget build(BuildContext context) {
    final steps = [
      (0, '1. Выбор списков', true),
      (1, '2. Проверка и правка', hasSession),
      (2, '3. Скачать отчёт', hasSession),
    ];
    final isCompact = MediaQuery.sizeOf(context).width < 680;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: AppTheme.pageHorizontalPadding(MediaQuery.sizeOf(context).width),
        vertical: 8,
      ),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: AppTheme.glassBorder(context), width: 0.75),
        ),
      ),
      child: Row(
        children: [
          for (int i = 0; i < steps.length; i++) ...[
            Expanded(
              child: _StepPill(
                stepIndex: steps[i].$1,
                title: isCompact
                    ? switch (steps[i].$1) {
                        0 => '1. Списки',
                        1 => '2. Проверка',
                        _ => '3. Отчёт',
                      }
                    : steps[i].$2,
                active: currentStep == steps[i].$1,
                completed: switch (steps[i].$1) {
                  0 => currentStep > 0,
                  1 => hasSession && remainingToCheck == 0,
                  _ => false,
                },
                enabled: steps[i].$3,
                badgeCount: steps[i].$1 == 1 && hasSession && remainingToCheck > 0
                    ? remainingToCheck
                    : null,
                accent: accent,
                green: green,
                orange: orange,
                onSurface: onSurface,
                onTap: steps[i].$3 ? () => onStepSelected(steps[i].$1) : null,
              ),
            ),
            if (i < steps.length - 1)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Icon(
                  Icons.chevron_right_rounded,
                  size: 18,
                  color: onSurface.withAlpha(80),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

class _StepPill extends StatelessWidget {
  final int stepIndex;
  final String title;
  final bool active;
  final bool completed;
  final bool enabled;
  final int? badgeCount;
  final Color accent;
  final Color green;
  final Color orange;
  final Color onSurface;
  final VoidCallback? onTap;

  const _StepPill({
    required this.stepIndex,
    required this.title,
    required this.active,
    required this.completed,
    required this.enabled,
    required this.badgeCount,
    required this.accent,
    required this.green,
    required this.orange,
    required this.onSurface,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = active
        ? accent.withAlpha(isDark ? 42 : 26)
        : AppTheme.subtleFill(context);
    final border = active
        ? accent.withAlpha(150)
        : AppTheme.glassBorder(context);
    final fg = active
        ? accent
        : enabled
            ? onSurface.withAlpha(205)
            : onSurface.withAlpha(85);

    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: border, width: active ? 1.2 : 0.75),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (completed && !active) ...[
                Icon(Icons.check_circle_rounded, size: 15, color: green),
                const SizedBox(width: 5),
              ],
              Flexible(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                    color: fg,
                  ),
                ),
              ),
              if (badgeCount != null) ...[
                const SizedBox(width: 6),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                  decoration: BoxDecoration(
                    color: orange,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '$badgeCount',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Человекочитаемый тег вердикта ИИ без технического жаргона.
class LlmRelationChip extends StatelessWidget {
  final String relation;

  const LlmRelationChip({super.key, required this.relation});

  @override
  Widget build(BuildContext context) {
    final label = AddressMatcherLabels.relationLabel(relation);
    final color = switch (relation) {
      'exact_match' || 'typo_or_alias_match' => AppTheme.green(context),
      'diff_corpus_or_letter' => AppTheme.orange(context),
      'org_at_same_address' => AppTheme.systemIndigo,
      'different_address' => AppTheme.red(context),
      _ => Theme.of(context).colorScheme.onSurfaceVariant,
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withAlpha(26),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withAlpha(85)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.auto_awesome_rounded, size: 12, color: color),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: 11,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

/// Показывает совпадения и расхождения в разобранных частях адреса.
class StructuralDiffChips extends StatelessWidget {
  final Map<String, String> structDiffs;

  /// Если `true` — зелёные совпадения выводятся спокойным нейтральным фоном,
  /// а красным/оранжевым подсвечиваются только расхождения.
  final bool subtleMatches;

  const StructuralDiffChips({
    super.key,
    required this.structDiffs,
    this.subtleMatches = false,
  });

  @override
  Widget build(BuildContext context) {
    if (structDiffs.isEmpty) return const SizedBox.shrink();
    const specs = [
      ('street', 'Улица'),
      ('house', 'Дом'),
      ('sub_code', 'Корп./Литера'),
      ('apartment', 'Квартира'),
      ('street_kind', 'Тип улицы'),
      ('locality', 'Населённый пункт'),
      ('fias', 'ФИАС'),
    ];
    return Wrap(
      spacing: 6,
      runSpacing: 4,
      children: [
        for (final (key, label) in specs)
          if (structDiffs.containsKey(key))
            _chip(context, label, structDiffs[key]!),
      ],
    );
  }

  Widget _chip(BuildContext context, String label, String state) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final (color, icon) = switch (state) {
      'match' => (
          subtleMatches ? onSurface.withAlpha(155) : AppTheme.green(context),
          Icons.check_rounded
        ),
      'warn' => (AppTheme.orange(context), Icons.warning_amber_rounded),
      _ => (AppTheme.red(context), Icons.close_rounded),
    };
    final bg = state == 'match' && subtleMatches
        ? AppTheme.subtleFill(context)
        : color.withAlpha(24);
    final border = state == 'match' && subtleMatches
        ? AppTheme.glassBorder(context)
        : color.withAlpha(85);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: border, width: 0.7),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 3),
          Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

/// Посимвольная подсветка отличающихся фрагментов кандидата относительно исходного адреса.
/// Никогда не обрезает корпус в конце в 1 строку — поддерживает перенос строк (`softWrap: true`).
class AddressDiffText extends StatelessWidget {
  final String source;
  final String candidate;
  final TextStyle? style;
  final int? maxLines;

  const AddressDiffText({
    super.key,
    required this.source,
    required this.candidate,
    this.style,
    this.maxLines,
  });

  @override
  Widget build(BuildContext context) {
    final baseStyle = style ??
        TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w700,
          height: 1.3,
          color: Theme.of(context).colorScheme.onSurface,
        );
    final diffBg = AppTheme.orange(context).withAlpha(50);
    final diffColor = AppTheme.orange(context);

    final normSrc = _normForDiff(source);
    final candChars = candidate.split('');
    final normCand = _normForDiff(candidate);

    if (normSrc.isEmpty ||
        normCand.isEmpty ||
        normSrc.length > 160 ||
        normCand.length > 160) {
      return Text(
        candidate,
        style: baseStyle,
        softWrap: true,
        maxLines: maxLines,
        overflow:
            maxLines != null ? TextOverflow.ellipsis : TextOverflow.visible,
      );
    }

    final matchedCandIdx = _lcsMatchedIndices(normSrc, normCand);
    final spans = <TextSpan>[];
    final buf = StringBuffer();
    bool? curIsDiff;

    void flush() {
      if (buf.isEmpty || curIsDiff == null) return;
      final txt = buf.toString();
      buf.clear();
      if (curIsDiff) {
        spans.add(
          TextSpan(
            text: txt,
            style: baseStyle.copyWith(
              backgroundColor: diffBg,
              color: diffColor,
            ),
          ),
        );
      } else {
        spans.add(TextSpan(text: txt, style: baseStyle));
      }
    }

    for (int i = 0; i < candChars.length; i++) {
      final ch = candChars[i];
      final isSpaceOrPunct = RegExp(r'[\s,.\-()]').hasMatch(ch);
      final isDiff = !isSpaceOrPunct && !matchedCandIdx.contains(i);
      if (curIsDiff != null && curIsDiff != isDiff) {
        flush();
      }
      curIsDiff = isDiff;
      buf.write(ch);
    }
    flush();

    return RichText(
      softWrap: true,
      maxLines: maxLines,
      overflow:
          maxLines != null ? TextOverflow.ellipsis : TextOverflow.visible,
      text: TextSpan(children: spans),
    );
  }

  static String _normForDiff(String s) =>
      s.toLowerCase().replaceAll('ё', 'е');

  static Set<int> _lcsMatchedIndices(String a, String b) {
    final n = a.length;
    final m = b.length;
    final dp = List.generate(n + 1, (_) => List<int>.filled(m + 1, 0));
    for (int i = 1; i <= n; i++) {
      for (int j = 1; j <= m; j++) {
        if (a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1)) {
          dp[i][j] = dp[i - 1][j - 1] + 1;
        } else {
          dp[i][j] =
              dp[i - 1][j] >= dp[i][j - 1] ? dp[i - 1][j] : dp[i][j - 1];
        }
      }
    }
    final matched = <int>{};
    int i = n;
    int j = m;
    while (i > 0 && j > 0) {
      if (a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1)) {
        matched.add(j - 1);
        i--;
        j--;
      } else if (dp[i - 1][j] >= dp[i][j - 1]) {
        i--;
      } else {
        j--;
      }
    }
    return matched;
  }
}

/// Компактная гистограмма распределения схожести адресов над ползунками точности.
class ScoreHistogramBar extends StatelessWidget {
  final List<ScoreHistogramBucket> buckets;
  final double autoThreshold;
  final double reviewThreshold;

  const ScoreHistogramBar({
    super.key,
    required this.buckets,
    required this.autoThreshold,
    required this.reviewThreshold,
  });

  @override
  Widget build(BuildContext context) {
    if (buckets.isEmpty) return const SizedBox.shrink();
    final maxCount =
        buckets.fold<int>(1, (acc, b) => b.count > acc ? b.count : acc);

    return Container(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: AppTheme.subtleFill(context),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Распределение точности совпадений',
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: Theme.of(context).colorScheme.onSurface.withAlpha(170),
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 74,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (final b in buckets)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: _barColumn(context, b, maxCount),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _barColumn(
    BuildContext context,
    ScoreHistogramBucket b,
    int maxCount,
  ) {
    final Color barColor;
    if (b.min >= autoThreshold) {
      barColor = AppTheme.green(context);
    } else if (b.max >= reviewThreshold) {
      barColor = AppTheme.orange(context);
    } else {
      barColor = AppTheme.red(context);
    }
    final hFrac = b.count == 0 ? 0.06 : (b.count / maxCount).clamp(0.12, 1.0);

    return Column(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        Text(
          '${b.count}',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: barColor,
          ),
        ),
        const SizedBox(height: 3),
        Expanded(
          child: Align(
            alignment: Alignment.bottomCenter,
            child: FractionallySizedBox(
              heightFactor: hFrac,
              widthFactor: 0.72,
              child: Container(
                decoration: BoxDecoration(
                  color: barColor.withAlpha(185),
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(6),
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          b.bucket,
          style: TextStyle(
            fontSize: 10,
            color: Theme.of(context).colorScheme.onSurface.withAlpha(165),
          ),
        ),
      ],
    );
  }
}

/// Удобный псевдоним для панели ручного редактирования.
typedef QuickEditAddressDrawer = QuickEditRowPanel;

/// Панель ручного редактирования любого адреса (Split View справа или BottomSheet).
///
/// Чёткая вертикальная структура без перегрузки:
///   Шапка: исходный адрес (+ «Скопировать»), 4 чипа разбора, «Сейчас выбрано» + «Вернуть авто-вариант»
///   Блок 1: Похожие варианты (Top-5) с diff, пояснением, «Выбрать» и «Запомнить для всей улицы»
///   Блок 2: Найти другой адрес в эталоне (мгновенный живой поиск)
///   Блок 3: Изменить адрес вручную («Подставить из исходного» / «Подставить лучший вариант» + перепоиск)
///   Низ: Примечание + «Не найдено», «Пропустить», «← Пред. | След. →»
class QuickEditRowPanel extends StatefulWidget {
  final MatcherRowItem item;
  final VoidCallback onClose;
  final Future<void> Function()? onAcceptPulse;
  final Future<void> Function({
    required String action,
    int? refIndex,
    String? customText,
    String? comment,
    bool applyToStreet,
  }) onSaveAction;
  final Future<void> Function(String queryText) onRequery;
  final Future<List<MatcherReferenceItem>> Function(String query)
      onSearchReference;

  /// Количество похожих строк с той же улицей (если > 1, показываем число на кнопке «Для всей улицы»).
  final int streetPeersCount;

  /// Навигация по строкам без закрытия панели.
  final VoidCallback? onPrev;
  final VoidCallback? onNext;

  const QuickEditRowPanel({
    super.key,
    required this.item,
    required this.onClose,
    required this.onSaveAction,
    this.onAcceptPulse,
    required this.onRequery,
    required this.onSearchReference,
    this.streetPeersCount = 0,
    this.onPrev,
    this.onNext,
  });

  @override
  State<QuickEditRowPanel> createState() => _QuickEditRowPanelState();
}

class _QuickEditRowPanelState extends State<QuickEditRowPanel> {
  late TextEditingController _customTextCtrl;
  late TextEditingController _commentCtrl;
  late TextEditingController _requeryCtrl;
  final TextEditingController _refSearchCtrl = TextEditingController();
  List<MatcherReferenceItem> _refResults = [];
  bool _searchingRef = false;
  bool _busy = false;
  bool _copied = false;
  bool _showRequeryBox = false;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _initControllers();
  }

  @override
  void didUpdateWidget(covariant QuickEditRowPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.rowIndex != widget.item.rowIndex) {
      _customTextCtrl.dispose();
      _commentCtrl.dispose();
      _requeryCtrl.dispose();
      _refSearchCtrl.clear();
      _refResults = [];
      _copied = false;
      _showRequeryBox = false;
      _initControllers();
    } else if (oldWidget.item.effectiveRefRaw != widget.item.effectiveRefRaw ||
        oldWidget.item.manualText != widget.item.manualText) {
      _customTextCtrl.text =
          widget.item.manualText ?? widget.item.effectiveRefRaw ?? '';
    }
  }

  void _initControllers() {
    _customTextCtrl = TextEditingController(
      text: widget.item.manualText ?? widget.item.effectiveRefRaw ?? '',
    );
    _commentCtrl = TextEditingController(text: widget.item.manualComment);
    _requeryCtrl = TextEditingController(
      text: widget.item.workingQuery ?? widget.item.rawAddress,
    );
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _customTextCtrl.dispose();
    _commentCtrl.dispose();
    _requeryCtrl.dispose();
    _refSearchCtrl.dispose();
    super.dispose();
  }

  Future<void> _runAction(Future<void> Function() fn) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await fn();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _onRefQueryChanged(String q) {
    _debounce?.cancel();
    if (q.trim().isEmpty) {
      setState(() => _refResults = []);
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 220), () async {
      setState(() => _searchingRef = true);
      try {
        final hits = await widget.onSearchReference(q.trim());
        if (mounted) {
          setState(() {
            _refResults = hits;
            _searchingRef = false;
          });
        }
      } catch (_) {
        if (mounted) setState(() => _searchingRef = false);
      }
    });
  }

  Future<void> _copySource() async {
    await Clipboard.setData(ClipboardData(text: widget.item.rawAddress));
    if (!mounted) return;
    setState(() => _copied = true);
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  Widget _buildParsedHeaderChips(BuildContext context, MatcherRowItem item) {
    final topDiffs =
        item.topCandidates.isNotEmpty ? item.topCandidates.first.structDiffs : const <String, String>{};
    if (topDiffs.isNotEmpty) {
      return StructuralDiffChips(structDiffs: topDiffs, subtleMatches: true);
    }
    // Если кандидатов нет — показываем извлечённые части адреса простыми словами
    final parsed = item.parsed;
    final parts = <(String, String)>[
      if ((parsed['street'] ?? '').toString().trim().isNotEmpty)
        ('Улица', parsed['street'].toString()),
      if ((parsed['house_num'] ?? '').toString().trim().isNotEmpty)
        ('Дом', parsed['house_num'].toString()),
      if ((parsed['sub_code'] ?? '').toString().trim().isNotEmpty)
        ('Корп./Литера', parsed['sub_code'].toString()),
      if ((parsed['apartment'] ?? '').toString().trim().isNotEmpty)
        ('Квартира', parsed['apartment'].toString()),
      if ((parsed['street_kind'] ?? '').toString().trim().isNotEmpty)
        ('Тип улицы', _humanStreetKind(parsed['street_kind'].toString())),
    ];
    if (parts.isEmpty) return const SizedBox.shrink();
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Wrap(
      spacing: 6,
      runSpacing: 4,
      children: [
        for (final (label, val) in parts)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(
              color: AppTheme.subtleFill(context),
              borderRadius: BorderRadius.circular(7),
              border: Border.all(color: AppTheme.glassBorder(context), width: 0.7),
            ),
            child: Text(
              '$label: $val',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: onSurface.withAlpha(180),
              ),
            ),
          ),
      ],
    );
  }

  static String _humanStreetKind(String kind) => switch (kind) {
        'ul' => 'улица',
        'proezd' => 'проезд',
        'tupik' => 'тупик',
        'linia' => 'линия',
        'per' => 'переулок',
        'shosse' => 'шоссе',
        _ => kind,
      };

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final cands = item.topCandidates.take(5).toList();
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final red = AppTheme.red(context);
    final bestCandidateText =
        cands.isNotEmpty ? cands.first.refRaw : (item.autoRefRaw ?? '');
    final currentValueText = item.manualText?.trim().isNotEmpty == true
        ? item.manualText!
        : (item.effectiveRefRaw ?? '');
    final showStreetCount = widget.streetPeersCount > 1;

    return IosGlassCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Шапка панели ─────────────────────────────────────────────────
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Строка #${item.rowIndex + 1}',
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 15.5,
                      ),
                    ),
                    const SizedBox(height: 2),
                    AddressStatusBadge(
                      status: item.effectiveStatus,
                      confidence: item.confidence,
                      compact: true,
                    ),
                  ],
                ),
              ),
              if (_busy)
                const Padding(
                  padding: EdgeInsets.only(right: 8),
                  child: SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              IosCircleIconButton(
                icon: Icons.close_rounded,
                tooltip: 'Закрыть панель',
                onPressed: widget.onClose,
                size: 32,
                iconSize: 17,
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Исходный адрес + кнопка «Скопировать»
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppTheme.subtleFill(context),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppTheme.glassBorder(context)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Исходный адрес',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: onSurface.withAlpha(145),
                        ),
                      ),
                    ),
                    TextButton.icon(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2),
                      ),
                      onPressed: _copySource,
                      icon: Icon(
                        _copied ? Icons.check_rounded : Icons.copy_rounded,
                        size: 14,
                      ),
                      label: Text(
                        _copied ? 'Скопировано' : 'Скопировать',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                SelectableText(
                  item.rawAddress,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                    height: 1.3,
                  ),
                ),
                const SizedBox(height: 8),
                _buildParsedHeaderChips(context, item),
                if (item.llmRelation != null &&
                    item.llmRelation!.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  LlmRelationChip(relation: item.llmRelation!),
                ],
                if (item.pulseResult != null)
                  PulseAddressAdvice(
                    item: item,
                    onAccept: _busy || widget.onAcceptPulse == null
                        ? null
                        : () => _runAction(widget.onAcceptPulse!),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 10),

          // Блок «Сейчас выбрано» + кнопка «Вернуть авто-вариант»
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(11),
            decoration: BoxDecoration(
              color: (item.hasManualOverride ? accent : green).withAlpha(20),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: (item.hasManualOverride ? accent : green).withAlpha(80),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      item.hasManualOverride
                          ? Icons.edit_rounded
                          : Icons.check_circle_outline_rounded,
                      size: 15,
                      color: item.hasManualOverride ? accent : green,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Сейчас выбрано',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: item.hasManualOverride ? accent : green,
                        ),
                      ),
                    ),
                    if (item.hasManualOverride)
                      TextButton.icon(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 2),
                        ),
                        onPressed: _busy
                            ? null
                            : () => _runAction(
                                  () => widget.onSaveAction(
                                    action: 'RESET_AUTO',
                                    comment: null,
                                    applyToStreet: false,
                                  ),
                                ),
                        icon: const Icon(Icons.restore_rounded, size: 15),
                        label: const Text(
                          'Вернуть авто-вариант',
                          style: TextStyle(fontSize: 12),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  currentValueText.isNotEmpty
                      ? currentValueText
                      : AddressMatcherLabels.statusLabel(item.effectiveStatus),
                  softWrap: true,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13.5,
                    color: currentValueText.isNotEmpty
                        ? onSurface
                        : onSurface.withAlpha(155),
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 16),

          // ── Блок 1: Похожие варианты (Top-5) ────────────────────────────
          const Text(
            'Похожие варианты',
            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
          ),
          const SizedBox(height: 8),
          if (cands.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppTheme.subtleFill(context),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                'Автоматических вариантов не нашлось — найдите адрес в эталоне или впишите вручную ниже.',
                style: TextStyle(
                  fontSize: 12.5,
                  color: onSurface.withAlpha(160),
                ),
              ),
            )
          else
            for (final c in cands)
              _buildCandidateOption(
                context,
                item: item,
                cand: c,
                showStreetCount: showStreetCount,
              ),

          const SizedBox(height: 14),

          // ── Блок 2: Найти другой адрес в эталоне ─────────────────────────
          const Text(
            'Найти другой адрес в эталоне',
            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
          ),
          const SizedBox(height: 6),
          TextField(
            controller: _refSearchCtrl,
            decoration: InputDecoration(
              hintText: 'Поиск по улице или дому...',
              prefixIcon: const Icon(Icons.search_rounded, size: 19),
              suffixIcon: _searchingRef
                  ? const Padding(
                      padding: EdgeInsets.all(11),
                      child: SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  : (_refSearchCtrl.text.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.clear_rounded, size: 17),
                          onPressed: () {
                            _refSearchCtrl.clear();
                            setState(() => _refResults = []);
                          },
                        )
                      : null),
              isDense: true,
            ),
            onChanged: _onRefQueryChanged,
          ),
          if (_refResults.isNotEmpty)
            Container(
              margin: const EdgeInsets.only(top: 6),
              constraints: const BoxConstraints(maxHeight: 190),
              decoration: BoxDecoration(
                color: AppTheme.subtleFill(context),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppTheme.glassBorder(context)),
              ),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: _refResults.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (_, idx) {
                  final r = _refResults[idx];
                  return ListTile(
                    dense: true,
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                    title: Text(
                      r.refRaw,
                      softWrap: true,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    trailing: Icon(
                      Icons.check_circle_outline_rounded,
                      size: 18,
                      color: accent,
                    ),
                    onTap: _busy
                        ? null
                        : () => _runAction(
                              () => widget.onSaveAction(
                                action: 'PICK_REFERENCE',
                                refIndex: r.refIndex,
                                comment: _commentCtrl.text.trim(),
                                applyToStreet: false,
                              ),
                            ),
                  );
                },
              ),
            ),

          const SizedBox(height: 16),

          // ── Блок 3: Изменить адрес вручную ──────────────────────────────
          const Text(
            'Изменить адрес вручную',
            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              ActionChip(
                visualDensity: VisualDensity.compact,
                avatar: const Icon(Icons.content_paste_go_rounded, size: 15),
                label: const Text(
                  'Подставить из исходного',
                  style: TextStyle(fontSize: 12),
                ),
                onPressed: () {
                  setState(() {
                    _customTextCtrl.text = item.rawAddress;
                    _customTextCtrl.selection = TextSelection.collapsed(
                      offset: _customTextCtrl.text.length,
                    );
                  });
                },
              ),
              if (bestCandidateText.isNotEmpty)
                ActionChip(
                  visualDensity: VisualDensity.compact,
                  avatar: const Icon(Icons.auto_fix_high_rounded, size: 15),
                  label: const Text(
                    'Подставить лучший вариант',
                    style: TextStyle(fontSize: 12),
                  ),
                  onPressed: () {
                    setState(() {
                      _customTextCtrl.text = bestCandidateText;
                      _customTextCtrl.selection = TextSelection.collapsed(
                        offset: _customTextCtrl.text.length,
                      );
                    });
                  },
                ),
            ],
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _customTextCtrl,
            minLines: 1,
            maxLines: 3,
            decoration: const InputDecoration(
              labelText: 'Итоговый адрес для отчёта',
              hintText: 'Введите или поправьте адрес...',
              isDense: true,
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              ),
              onPressed: _busy
                  ? null
                  : () => _runAction(
                        () => widget.onSaveAction(
                          action: 'CUSTOM_TEXT',
                          customText: _customTextCtrl.text.trim(),
                          comment: _commentCtrl.text.trim(),
                          applyToStreet: false,
                        ),
                      ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.save_outlined, size: 17),
                  SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      'Сохранить свой вариант',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 6),

          // Исправить опечатку и поискать заново (requery)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
              ),
              onPressed: () =>
                  setState(() => _showRequeryBox = !_showRequeryBox),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    _showRequeryBox
                        ? Icons.expand_less_rounded
                        : Icons.manage_search_rounded,
                    size: 17,
                  ),
                  const SizedBox(width: 6),
                  const Flexible(
                    child: Text(
                      'Исправить опечатку и поискать заново',
                      softWrap: true,
                      style: TextStyle(fontSize: 12.5),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_showRequeryBox) ...[
            const SizedBox(height: 4),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppTheme.subtleFill(context),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppTheme.glassBorder(context)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _requeryCtrl,
                          decoration: const InputDecoration(
                            labelText: 'Поправить текст для поиска',
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.tonalIcon(
                        onPressed: _busy
                            ? null
                            : () => _runAction(
                                  () => widget
                                      .onRequery(_requeryCtrl.text.trim()),
                                ),
                        icon: const Icon(Icons.search_rounded, size: 16),
                        label: const Text('Искать'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Меняет только запрос для поиска. Исходный столбец в Excel останется без изменений.',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: onSurface.withAlpha(150),
                    ),
                  ),
                ],
              ),
            ),
          ],

          const SizedBox(height: 14),
          const Divider(height: 1),
          const SizedBox(height: 12),

          // ── Низ панели (закреплённые действия) ───────────────────────────
          Builder(
            builder: (_) {
              final commentDirty =
                  _commentCtrl.text.trim() != item.manualComment.trim();
              return Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _commentCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Примечание (попадёт в Excel)',
                        hintText: 'Необязательно...',
                        isDense: true,
                      ),
                      onChanged: (_) => setState(() {}),
                      onSubmitted: (_) {
                        if (!_busy) {
                          _runAction(
                            () => widget.onSaveAction(
                              action: 'COMMENT_ONLY',
                              comment: _commentCtrl.text.trim(),
                              applyToStreet: false,
                            ),
                          );
                        }
                      },
                    ),
                  ),
                  const SizedBox(width: 6),
                  Tooltip(
                    message: 'Сохранить примечание',
                    child: commentDirty
                        ? FilledButton.tonalIcon(
                            key: const ValueKey('save_comment_btn'),
                            style: FilledButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 8),
                            ),
                            onPressed: _busy
                                ? null
                                : () => _runAction(
                                      () => widget.onSaveAction(
                                        action: 'COMMENT_ONLY',
                                        comment: _commentCtrl.text.trim(),
                                        applyToStreet: false,
                                      ),
                                    ),
                            icon: const Icon(Icons.check_rounded, size: 17),
                            label: const Text('Сохранить'),
                          )
                        : IconButton(
                            key: const ValueKey('save_comment_btn'),
                            onPressed: _busy
                                ? null
                                : () => _runAction(
                                      () => widget.onSaveAction(
                                        action: 'COMMENT_ONLY',
                                        comment: _commentCtrl.text.trim(),
                                        applyToStreet: false,
                                      ),
                                    ),
                            icon: Icon(
                              Icons.check_rounded,
                              size: 20,
                              color: onSurface.withAlpha(130),
                            ),
                          ),
                  ),
                ],
              );
            },
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      side: BorderSide(color: red.withAlpha(140)),
                    ),
                    onPressed: _busy
                        ? null
                        : () => _runAction(
                              () => widget.onSaveAction(
                                action: 'MARK_NOT_FOUND',
                                comment: _commentCtrl.text.trim(),
                                applyToStreet: false,
                              ),
                            ),
                    icon: Icon(Icons.close_rounded, color: red, size: 17),
                    label: Text('Не найдено', style: TextStyle(color: red)),
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy
                        ? null
                        : () => _runAction(
                              () => widget.onSaveAction(
                                action: 'SKIPPED',
                                comment: _commentCtrl.text.trim(),
                                applyToStreet: false,
                              ),
                            ),
                    icon: const Icon(Icons.skip_next_rounded, size: 17),
                    label: const Text('Пропустить'),
                  ),
                ],
              ),
              if (widget.onPrev != null || widget.onNext != null)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 8),
                      ),
                      onPressed: widget.onPrev,
                      child: const Text('← Пред.'),
                    ),
                    const SizedBox(width: 6),
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 8),
                      ),
                      onPressed: widget.onNext,
                      child: const Text('След. →'),
                    ),
                  ],
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildCandidateOption(
    BuildContext context, {
    required MatcherRowItem item,
    required MatcherCandidate cand,
    required bool showStreetCount,
  }) {
    final isSelected = item.effectiveRefIndex == cand.refIndex;
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final scoreColor = cand.score >= 90 ? green : orange;
    final reasonText = cand.diffReasons
        .map(AddressMatcherLabels.humanizeReason)
        .where((e) => e.isNotEmpty)
        .join(' · ');

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: isSelected
            ? green.withAlpha(18)
            : AppTheme.subtleFill(context),
        borderRadius: BorderRadius.circular(13),
        border: Border.all(
          color: isSelected
              ? green.withAlpha(140)
              : AppTheme.glassBorder(context),
          width: isSelected ? 1.2 : 0.75,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: AddressDiffText(
                  source: item.workingQuery ?? item.rawAddress,
                  candidate: cand.refRaw,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    height: 1.3,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: BoxDecoration(
                  color: scoreColor.withAlpha(26),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  AddressMatcherLabels.score(cand.score),
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 12.5,
                    color: scoreColor,
                  ),
                ),
              ),
            ],
          ),
          if (reasonText.isNotEmpty) ...[
            const SizedBox(height: 5),
            Text(
              reasonText,
              style: TextStyle(
                fontSize: 11.5,
                color: orange,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
          if (cand.collisionCount > 0) ...[
            const SizedBox(height: 4),
            Text(
              'На этот адрес уже ссылаются другие строки: ${cand.collisionCount}',
              style: TextStyle(
                fontSize: 11.5,
                color: orange,
              ),
            ),
          ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              FilledButton.tonalIcon(
                onPressed: _busy
                    ? null
                    : () => _runAction(
                          () => widget.onSaveAction(
                            action: 'PICK_CANDIDATE',
                            refIndex: cand.refIndex,
                            comment: _commentCtrl.text.trim(),
                            applyToStreet: false,
                          ),
                        ),
                icon: const Icon(Icons.check_rounded, size: 16),
                label: const Text('Выбрать'),
              ),
              Tooltip(
                message: 'Применить это соответствие ко всем домам этой улицы',
                child: OutlinedButton.icon(
                  onPressed: _busy
                      ? null
                      : () => _runAction(
                            () => widget.onSaveAction(
                              action: 'PICK_CANDIDATE',
                              refIndex: cand.refIndex,
                              comment: _commentCtrl.text.trim(),
                              applyToStreet: true,
                            ),
                          ),
                  icon: const Icon(Icons.done_all_rounded, size: 16),
                  label: Text(
                    showStreetCount
                        ? 'Для всей улицы (${widget.streetPeersCount})'
                        : 'И для всей улицы',
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
