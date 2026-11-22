import 'package:flutter/material.dart';
import '../utils/app_theme.dart';
import '../widgets/ios_ui.dart';

/// Экран-инструкция для кассира
class CashierHelpScreen extends StatelessWidget {
  const CashierHelpScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Инструкция кассира'),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
            children: [
              _intro(context),
              const SizedBox(height: 18),
              const IosSectionHeader('Руководство по разделам'),
              _section(
                context,
                Icons.calendar_month_rounded,
                'Как начать работу с новым месяцем',
                AppTheme.systemIndigo,
                _startMonth(context),
              ),
              _section(
                context,
                Icons.payments_rounded,
                'Как внести оплату',
                green,
                _paymentInstructions(context),
              ),
              _section(
                context,
                Icons.autorenew_rounded,
                'Как сделать авто-оплату',
                AppTheme.systemMint,
                _autoPayInstructions(context),
              ),
              _section(
                context,
                Icons.calculate_rounded,
                'Как сделать перерасчёт',
                accent,
                _recalcInstructions(context),
              ),
              _section(
                context,
                Icons.receipt_long_rounded,
                'Как начислить вручную',
                orange,
                _chargeInstructions(context),
              ),
              _section(
                context,
                Icons.edit_note_rounded,
                'Как скорректировать значение',
                orange,
                _correctionInstructions(context),
              ),
              _section(
                context,
                Icons.undo_rounded,
                'Как отменить действие',
                AppTheme.systemIndigo,
                _undoInstructions(context),
              ),
              _section(
                context,
                Icons.history_rounded,
                'Как посмотреть историю',
                AppTheme.systemPurple,
                _historyInstructions(context),
              ),
              _section(
                context,
                Icons.warning_amber_rounded,
                'Важные правила',
                red,
                _rules(context),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _intro(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    return IosGlassCard(
      tintColor: accent,
      padding: const EdgeInsets.all(16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          IosSquircleIcon(
            icon: Icons.menu_book_rounded,
            color: accent,
            size: 42,
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Добро пожаловать!',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.25,
                    color: cs.onSurface,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Это рабочее место кассира для работы с платёжными документами жильцов. '
                  'Здесь вы можете вносить оплату, делать перерасчёты и начисления, '
                  'а также закрывать отчётные периоды.',
                  style: TextStyle(
                    fontSize: 13.5,
                    height: 1.45,
                    color: cs.onSurface.withAlpha(190),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _section(
    BuildContext context,
    IconData icon,
    String title,
    Color color,
    List<Widget> children,
  ) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 10),
      child: Theme(
        data: theme.copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          childrenPadding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
          leading: IosSquircleIcon(icon: icon, color: color, size: 34),
          title: Text(
            title,
            style: TextStyle(
              fontWeight: FontWeight.w600,
              fontSize: 15,
              color: cs.onSurface,
              letterSpacing: -0.15,
            ),
          ),
          children: children,
        ),
      ),
    );
  }

  // ═══ Контент секций ═══

  List<Widget> _startMonth(BuildContext context) => [
        _step(context, '1', 'Откройте раздел «Платёжные документы» в нижнем меню.'),
        _step(context, '2', 'Убедитесь, что документы за прошлый месяц введены корректно (все оплаты разнесены).'),
        _step(context, '3', 'Зайдите в «Настройки» → «Закрытие периода» (или попросите администратора).'),
        _step(context, '4', 'Укажите прошедший месяц и нажмите «Закрыть период».'),
        _step(context, '5', 'Система автоматически создаст документы на следующий месяц, перенеся долги.'),
        _note(context, 'Закрытие периода можно сделать только один раз. Если документы на новый месяц уже есть — они не будут дублироваться.'),
      ];

  List<Widget> _paymentInstructions(BuildContext context) => [
        _step(context, '1', 'Найдите жильца в списке по фамилии, адресу или номеру лицевого счёта.'),
        _step(context, '2', 'Нажмите на строку — откроется карточка документа.'),
        _step(context, '3', 'Нажмите кнопку «Оплата».'),
        _step(context, '4', 'Введите суммы оплаты по каждой услуге отдельно:'),
        _indent(context, '• Отопление\n• Горячая вода\n• Техобслуживание\n• ТБО\n• ОДН Электричество\n• ОДН Вода'),
        _step(context, '5', 'Необязательно заполнять все поля — введите только те услуги, за которые платит жилец.'),
        _step(context, '6', 'Нажмите «Оплатить». Долг пересчитается автоматически.'),
        _note(context, 'Суммы оплаты ДОБАВЛЯЮТСЯ к уже введённым. Нельзя ввести отрицательную оплату — для этого используйте Корректировку.'),
      ];

  List<Widget> _autoPayInstructions(BuildContext context) => [
        _step(context, '1', 'Нажмите «Авто-оплата» на карточке документа.'),
        _step(context, '2', 'Введите ОБЩУЮ сумму, которую жилец принёс в кассу (например, 3000 ₽).'),
        _step(context, '3', 'Нажмите «Оплатить».'),
        _step(context, '4', 'Система сама распределит сумму пропорционально долгам по каждой услуге.'),
        _example(
          context,
          'Пример: долг 20 650 ₽\n'
          '  Отопление 11 420₽ (55%) → 1 650₽\n'
          '  ГВС 5 800₽ (28%)        → 840₽\n'
          '  ТО 2 500₽ (12%)         → 360₽\n'
          '  ... и т.д.',
        ),
        _note(context, 'Авто-оплата удобна, когда жилец платит одной суммой без разбивки по услугам.'),
      ];

  List<Widget> _recalcInstructions(BuildContext context) => [
        _step(context, '1', 'Нажмите «Перерасчёт» на карточке документа.'),
        _step(context, '2', 'Выберите услугу, по которой нужен перерасчёт.'),
        _step(context, '3', 'Введите сумму перерасчёта:'),
        _indent(context, '• Если жильцу надо снизить долг (льгота, ошибка, переплата) — введите отрицательное число (например −500).'),
        _indent(context, '• Если надо доначислить — введите положительное число.'),
        _step(context, '4', 'Введите комментарий (причину).'),
        _step(context, '5', 'Нажмите «Применить». Долг пересчитается.'),
        _example(
          context,
          'Пример: жилец переплатил за отопление.\n'
          '  Перерасчёт Отопление: −500₽\n'
          '  Долг был: 11 420₽ → стал: 10 920₽',
        ),
      ];

  List<Widget> _chargeInstructions(BuildContext context) => [
        _step(context, '1', 'Нажмите «Начисление» на карточке документа.'),
        _step(context, '2', 'Выберите услугу.'),
        _step(context, '3', 'Введите сумму начисления (всегда положительная).'),
        _step(context, '4', 'Нажмите «Применить».'),
        _note(
          context,
          'Начисление увеличивает сумму «Начислено» и пересчитывает долг.\n\n'
          'Обычно начисления делаются автоматически при массовом начислении по тарифам. '
          'Ручное начисление — для разовых случаев (перерасход, индивидуальный расчёт).',
        ),
      ];

  List<Widget> _correctionInstructions(BuildContext context) => [
        _step(context, '1', 'Нажмите «Корректировка» — это самая мощная функция.'),
        _step(context, '2', 'Выберите услугу.'),
        _step(context, '3', 'Выберите поле для изменения:'),
        _indent(
          context,
          '• Долг на начало — если нужно исправить сальдо\n'
          '• Начислено — если начислена неправильная сумма\n'
          '• Оплачено — если оплата введена неверно\n'
          '• Перерасчёт — если перерасчёт введён неверно\n'
          '• Долг на конец — прямая установка итогового долга',
        ),
        _step(context, '4', 'Введите НОВОЕ точное значение (не дельту, а готовую цифру).'),
        _step(context, '5', 'ОБЯЗАТЕЛЬНО укажите причину — без причины корректировка не сохранится.'),
        _step(context, '6', 'Нажмите «Применить».'),
        _warning(
          context,
          'Корректировка — это прямое изменение данных. Она записывается в историю операций с указанием вашего имени. '
          'Используйте только при реальных ошибках.',
        ),
      ];

  List<Widget> _undoInstructions(BuildContext context) => [
        _step(context, '1', 'Нажмите «Отменить последнее действие» внизу карточки документа.'),
        _step(context, '2', 'Появится подтверждение — нажмите «Да, отменить».'),
        _step(context, '3', 'Система найдёт последнюю выполненную операцию и откатит её:'),
        _indent(
          context,
          '• Если последняя операция была оплата 500₽ → оплата уменьшится на 500₽\n'
          '• Если перерасчёт −200₽ → перерасчёт вернётся на 200₽\n'
          '• Если начисление 1420₽ → начисление уменьшится на 1420₽',
        ),
        _step(context, '4', 'Долг автоматически пересчитается.'),
        _step(context, '5', 'В истории отменённая операция будет зачёркнута, а рядом появится запись «Отмена».'),
        _note(context, 'Можно нажать «Отмена» несколько раз — каждый раз отменяется предыдущая операция. Максимум 10 отмен подряд.'),
        _example(
          context,
          'Пример:\n'
          '  1-я отмена → отменяет последнюю оплату\n'
          '  2-я отмена → отменяет перерасчёт (который был до оплаты)\n'
          '  3-я отмена → отменяет начисление (которое было до перерасчёта)\n'
          '  ... и так до 10 раз',
        ),
        _note(context, 'Если вы отменили операцию по ошибке — нажмите «Вернуть» чтобы восстановить её. Работает как Ctrl+Z / Ctrl+Y.'),
        _example(
          context,
          'Пример:\n'
          '  Отменить → отменяет оплату 500₽ (долг вырос)\n'
          '  Вернуть  → восстанавливает оплату 500₽ (долг снова уменьшился)\n'
          '  Отменить → снова отменяет (если передумали)',
        ),
      ];

  List<Widget> _historyInstructions(BuildContext context) => [
        _step(context, '1', 'Нажмите «История» на карточке документа.'),
        _step(context, '2', 'Откроется список всех операций по этому документу в обратном хронологическом порядке.'),
        _step(context, '3', 'Каждая запись показывает:'),
        _indent(
          context,
          '• Тип операции (Оплата / Перерасчёт / Начисление / Корректировка)\n'
          '• Услугу\n'
          '• Сумму операции\n'
          '• Долг ДО и ПОСЛЕ операции\n'
          '• Кто и когда выполнил',
        ),
        _note(context, 'История — для контроля ошибок и разбора спорных ситуаций. Записи нельзя удалить.'),
      ];

  List<Widget> _rules(BuildContext context) => [
        _warning(context, '1. Нельзя вносить отрицательную оплату. Если жилец вернул переплату — используйте Корректировку поля «Оплачено».'),
        _warning(context, '2. Закрытие периода необратимо — убедитесь, что все данные за месяц введены.'),
        _warning(context, '3. Корректировка всегда требует причины — это обязательное поле.'),
        _info(context, '4. При любых сомнениях используйте вкладку «История» — там видно, кто и что менял.'),
        _info(context, '5. Долг на конец считается автоматически по формуле:\n    Долг_нач + Начислено − Оплачено + Перерасчёт = Долг_кон'),
        _info(context, '6. Авто-оплата — самый быстрый способ при приёме наличных. Указывайте сумму квитанции целиком.'),
      ];

  // ═══ Вспомогательные виджеты (адаптивные Dark & Light) ═══

  Widget _step(BuildContext context, String number, String text) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 9),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 24,
            height: 24,
            margin: const EdgeInsets.only(right: 10, top: 1),
            decoration: BoxDecoration(
              color: accent.withAlpha(isDark ? 48 : 28),
              shape: BoxShape.circle,
            ),
            child: Center(
              child: Text(
                number,
                style: TextStyle(
                  color: accent,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 14,
                height: 1.45,
                color: cs.onSurface.withAlpha(225),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _indent(BuildContext context, String text) {
    final cs = Theme.of(context).colorScheme;
    return IosGlassCard(
      margin: const EdgeInsets.only(left: 34, bottom: 9),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      borderRadius: 12,
      child: SizedBox(
        width: double.infinity,
        child: Text(
          text,
          style: TextStyle(
            fontSize: 13,
            height: 1.55,
            fontFamily: 'monospace',
            color: cs.onSurface.withAlpha(215),
          ),
        ),
      ),
    );
  }

  Widget _callout(BuildContext context, String text, IconData icon, Color color) {
    final cs = Theme.of(context).colorScheme;
    return IosGlassCard(
      tintColor: color,
      margin: const EdgeInsets.only(bottom: 9),
      padding: const EdgeInsets.all(12),
      borderRadius: 14,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(icon, size: 18, color: color),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 13,
                height: 1.5,
                color: cs.onSurface.withAlpha(230),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _example(BuildContext context, String text) =>
      _callout(context, text, Icons.lightbulb_outline_rounded, AppTheme.accent(context));

  Widget _note(BuildContext context, String text) =>
      _callout(context, text, Icons.push_pin_outlined, AppTheme.orange(context));

  Widget _warning(BuildContext context, String text) =>
      _callout(context, text, Icons.report_problem_outlined, AppTheme.red(context));

  Widget _info(BuildContext context, String text) =>
      _callout(context, text, Icons.check_circle_outline_rounded, AppTheme.green(context));
}
