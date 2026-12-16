import 'package:flutter/material.dart';

import '../utils/app_theme.dart';

/// Полные названия месяцев на русском (индекс 0 = Январь .. 11 = Декабрь).
const List<String> kRussianMonthsFull = [
  'Январь',
  'Февраль',
  'Март',
  'Апрель',
  'Май',
  'Июнь',
  'Июль',
  'Август',
  'Сентябрь',
  'Октябрь',
  'Ноябрь',
  'Декабрь',
];

/// Краткие названия месяцев на русском (индекс 0 = Янв .. 11 = Дек).
const List<String> kRussianMonthsShort = [
  'Янв',
  'Фев',
  'Мар',
  'Апр',
  'Май',
  'Июн',
  'Июл',
  'Авг',
  'Сен',
  'Окт',
  'Ноя',
  'Дек',
];

/// Форматирует дату в «Октябрь 2026».
String formatMonthYearRu(DateTime date) =>
    '${kRussianMonthsFull[date.month - 1]} ${date.year}';

/// Диалог выбора расчётного периода (только месяц и год, без дней календаря).
///
/// Возвращает `DateTime(year, month, 1)` при выборе месяца или `null` при отмене.
Future<DateTime?> showMonthYearPickerDialog({
  required BuildContext context,
  required DateTime initialDate,
  DateTime? currentDate,
  int firstYear = 2020,
  int lastYear = 2100,
  String? title,
}) {
  final safeFirst = firstYear <= lastYear ? firstYear : lastYear;
  final safeLast = lastYear >= firstYear ? lastYear : firstYear;
  return showDialog<DateTime>(
    context: context,
    builder: (ctx) => _MonthYearPickerDialog(
      initialDate: initialDate,
      currentDate: currentDate,
      firstYear: safeFirst,
      lastYear: safeLast,
      title: title,
    ),
  );
}

class _MonthYearPickerDialog extends StatefulWidget {
  final DateTime initialDate;
  final DateTime? currentDate;
  final int firstYear;
  final int lastYear;
  final String? title;

  const _MonthYearPickerDialog({
    required this.initialDate,
    required this.currentDate,
    required this.firstYear,
    required this.lastYear,
    this.title,
  });

  @override
  State<_MonthYearPickerDialog> createState() => _MonthYearPickerDialogState();
}

class _MonthYearPickerDialogState extends State<_MonthYearPickerDialog> {
  late int _pickerYear;
  bool _pickingYear = false;
  ScrollController? _yearScrollCtrl;

  @override
  void initState() {
    super.initState();
    _pickerYear = widget.initialDate.year.clamp(
      widget.firstYear,
      widget.lastYear,
    );
  }

  @override
  void dispose() {
    _yearScrollCtrl?.dispose();
    super.dispose();
  }

  void _toggleYearGrid() {
    setState(() {
      _pickingYear = !_pickingYear;
      if (_pickingYear) {
        _yearScrollCtrl?.dispose();
        final row = ((_pickerYear - widget.firstYear) ~/ 3) - 1;
        final offset = (row > 0 ? row : 0) * 55.0;
        _yearScrollCtrl = ScrollController(initialScrollOffset: offset);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final accent = AppTheme.accent(context);
    final cs = Theme.of(context).colorScheme;
    final now = widget.currentDate ?? DateTime.now();
    final todayInRange =
        now.year >= widget.firstYear && now.year <= widget.lastYear;
    final yearCount = widget.lastYear - widget.firstYear + 1;

    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      contentPadding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      actionsPadding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
      title: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.title != null && widget.title!.trim().isNotEmpty) ...[
            Text(
              widget.title!,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: cs.onSurface.withAlpha(165),
              ),
            ),
            const SizedBox(height: 6),
          ],
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              IconButton(
                key: const ValueKey('month_picker_prev_year'),
                tooltip: 'Предыдущий год',
                onPressed: !_pickingYear && _pickerYear > widget.firstYear
                    ? () => setState(() => _pickerYear--)
                    : null,
                icon: const Icon(Icons.chevron_left_rounded),
              ),
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: InkWell(
                    key: const ValueKey('month_picker_year_toggle'),
                    borderRadius: BorderRadius.circular(10),
                    onTap: _toggleYearGrid,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '$_pickerYear',
                            style: const TextStyle(
                              fontSize: 19,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            _pickingYear
                                ? Icons.keyboard_arrow_up_rounded
                                : Icons.keyboard_arrow_down_rounded,
                            size: 20,
                            color: accent,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              IconButton(
                key: const ValueKey('month_picker_next_year'),
                tooltip: 'Следующий год',
                onPressed: !_pickingYear && _pickerYear < widget.lastYear
                    ? () => setState(() => _pickerYear++)
                    : null,
                icon: const Icon(Icons.chevron_right_rounded),
              ),
            ],
          ),
        ],
      ),
      content: SizedBox(
        width: 340,
        child: _pickingYear
            ? SizedBox(
                height: 236,
                child: GridView.builder(
                  controller: _yearScrollCtrl,
                  itemCount: yearCount,
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    mainAxisSpacing: 8,
                    crossAxisSpacing: 8,
                    childAspectRatio: 2.3,
                  ),
                  itemBuilder: (ctx, index) {
                    final year = widget.firstYear + index;
                    final isSelected = year == _pickerYear;
                    final isThisYear = year == now.year;
                    return InkWell(
                      key: ValueKey('month_picker_y_$year'),
                      borderRadius: BorderRadius.circular(10),
                      onTap: () => setState(() {
                        _pickerYear = year;
                        _pickingYear = false;
                      }),
                      child: Container(
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(10),
                          color: isSelected
                              ? accent
                              : cs.surfaceContainerHighest.withAlpha(110),
                          border: !isSelected && isThisYear
                              ? Border.all(
                                  color: accent.withAlpha(140),
                                  width: 1.2,
                                )
                              : null,
                        ),
                        child: Text(
                          '$year',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: isSelected || isThisYear
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: isSelected ? Colors.white : cs.onSurface,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              )
            : GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: 12,
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 3,
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                  childAspectRatio: 2.05,
                ),
                itemBuilder: (ctx, index) {
                  final month = index + 1;
                  final isSelected = _pickerYear == widget.initialDate.year &&
                      month == widget.initialDate.month;
                  final isTodayMonth =
                      _pickerYear == now.year && month == now.month;
                  return InkWell(
                    key: ValueKey('month_picker_m_$month'),
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => Navigator.pop(
                      ctx,
                      DateTime(_pickerYear, month, 1),
                    ),
                    child: Container(
                      alignment: Alignment.center,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(10),
                        color: isSelected
                            ? accent
                            : cs.surfaceContainerHighest.withAlpha(110),
                        border: !isSelected && isTodayMonth
                            ? Border.all(
                                color: accent.withAlpha(140),
                                width: 1.2,
                              )
                            : null,
                      ),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          kRussianMonthsFull[index],
                          maxLines: 1,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: isSelected || isTodayMonth
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: isSelected ? Colors.white : cs.onSurface,
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
      ),
      actions: [
        if (todayInRange)
          TextButton(
            onPressed: () =>
                Navigator.pop(context, DateTime(now.year, now.month, 1)),
            child: const Text('Текущий месяц'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
      ],
    );
  }
}
