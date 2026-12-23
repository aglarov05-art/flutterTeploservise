import 'package:flutter/material.dart';
import '../utils/app_theme.dart';
import '../widgets/ios_ui.dart';

/// Актуальная инструкция кассира (Карточка документа, предпросмотр «Было → Стало»,
/// 7 форматов печати чеков с выбором сектора, массовые квитанции N-up 1/2/4/6/8 и офлайн).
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
        child: IosAdaptiveBody(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
            children: [
              _intro(context),
              const SizedBox(height: 18),
              const IosSectionHeader('Руководство по разделам'),
              _section(
                context,
                Icons.payments_rounded,
                'Приём оплаты (Одной суммой / По услуге / Вручную)',
                green,
                _paymentInstructions(context),
              ),
              _section(
                context,
                Icons.compare_arrows_rounded,
                'Предпросмотр «Было → Стало» и архивные периоды',
                accent,
                _previewInstructions(context),
              ),
              _section(
                context,
                Icons.receipt_long_rounded,
                'Печать чеков: 7 шаблонов, сектора А4 и принтер',
                AppTheme.systemMint,
                _receiptPrintingInstructions(context),
              ),
              _section(
                context,
                Icons.grid_view_rounded,
                'Массовые квитанции (1 / 2 / 4 / 6 / 8 на лист А4)',
                AppTheme.systemIndigo,
                _batchReceiptsInstructions(context),
              ),
              _section(
                context,
                Icons.tune_rounded,
                'Перерасчёт, начисление и корректировка',
                orange,
                _adjustmentsInstructions(context),
              ),
              _section(
                context,
                Icons.undo_rounded,
                'Отмена (Undo) и восстановление (Redo)',
                AppTheme.systemIndigo,
                _undoInstructions(context),
              ),
              _section(
                context,
                Icons.timeline_rounded,
                'Единая история: События, По месяцам и Журнал кассира',
                AppTheme.systemPurple,
                _historyInstructions(context),
              ),
              _section(
                context,
                Icons.cloud_off_rounded,
                'Офлайн-работа и очередь отправки',
                orange,
                _offlineInstructions(context),
              ),
              _section(
                context,
                Icons.warning_amber_rounded,
                'Важные правила безопасности',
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
                  'Рабочее место кассира',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.25,
                    color: cs.onSurface,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'На широком экране карточка документа разделена на две колонки: '
                  'слева данные ЛС, таблица услуг и история, справа — панель операций с '
                  'мгновенным предпросмотром «Было → Стало». На телефоне панель открывается '
                  'снизу по нажатию на кнопку или на любую строку услуги.',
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
              fontSize: 14.5,
              color: cs.onSurface,
            ),
          ),
          children: children,
        ),
      ),
    );
  }

  List<Widget> _paymentInstructions(BuildContext context) => [
        _step(context, '1', 'Одной суммой (по умолчанию): введите общую сумму от жильца — система пропорционально разнесёт её по услугам до копейки (методом Гамильтона).'),
        _step(context, '2', 'Переплата: по умолчанию остаток сверх долга зачисляется в аванс на следующий месяц. При необходимости включите переключатель «Ограничить суммой долга».'),
        _step(context, '3', 'По услуге: нажмите на нужную строку в таблице услуг или выберите вкладку «По услуге» для целевой оплаты.'),
        _step(context, '4', 'Вручную: укажите точные суммы по каждой услуге (включая дополнительные услуги с бейджем «Доп.»).'),
        _note(context, 'Сразу после проведения оплаты в уведомлении появляется кнопка «Чек» для печати чека именно по этой операции.'),
      ];

  List<Widget> _previewInstructions(BuildContext context) => [
        _step(context, '1', 'Перед подтверждением любой операции (оплата, перерасчёт, начисление, корректировка, отмена) отображается блок «Было → Стало».'),
        _step(context, '2', 'Если открыт прошлый (архивный) месяц, вверху карточки горит оранжевый баннер с кнопкой «Открыть актуальный».'),
        _step(context, '3', 'При изменении архивного периода система использует безопасный дельтовый каскад: будущие месяцы обновляются на величину изменения без затирания ручных правок.'),
      ];

  List<Widget> _receiptPrintingInstructions(BuildContext context) => [
        _step(context, '1', 'В чеке явно расписаны все оплаченные месяцы с суммами, отдельная строка «Аванс / переплата» (с указанием будущего месяца) и итоговое сальдо после оплаты.'),
        _step(context, '2', 'Доступны 7 форматов печати: «1/4 А4» (по умолчанию), «1/2 А4», «2 копии (1/2 А4)», «2 копии (А4)», «Полный А4», «Термо 80 мм» и «Термо 58 мм».'),
        _step(context, '3', 'Для «1/4 А4» выбирайте сектор 1/2/3/4 (для «1/2 А4» — верх/низ) на визуальной схеме листа. Остальная часть листа остаётся чистой для повторного прогона!'),
        _step(context, '4', 'Включите «Автосдвиг сектора после печати», чтобы каждый следующий чек автоматически печатался в следующем секторе (1 → 2 → 3 → 4 → 1).'),
        _note(context, 'На компьютере (macOS/Windows) доступен прямой выбор принтера. На iPhone/iPad используется AirPrint, в браузере — системный диалог печати.'),
      ];

  List<Widget> _batchReceiptsInstructions(BuildContext context) => [
        _step(context, '1', 'Откройте «Настройки → Биллинг и начисления → Квитанции».'),
        _step(context, '2', 'Выберите дом (или конкретный Л/С), период, организацию и раскладку N-up: 1, 2, 4, 6 или 8 квитанций на 1 лист А4.'),
        _step(context, '3', 'В правой панели сразу виден расчёт расхода бумаги («42 квитанции → 11 листов А4») и интерактивный предпросмотр страниц с зумом.'),
        _step(context, '4', 'Включите «Печатать диапазон листов», если нужно допечатать только конкретные страницы (например, с 5 по 8) — QR и PDF соберутся только для них.'),
      ];

  List<Widget> _adjustmentsInstructions(BuildContext context) => [
        _step(context, '1', 'Перерасчёт: выберите «− Списание» или «+ Доначисление», услугу и сумму (≠ 0).'),
        _step(context, '2', 'Начисление: добавляет положительную сумму (> 0) к начислениям выбранной услуги.'),
        _step(context, '3', 'Корректировка (право account.update): прямое изменение поля услуги с обязательным указанием причины (не менее 3 символов).'),
      ];

  List<Widget> _undoInstructions(BuildContext context) => [
        _step(context, '1', '«Отменить» (Undo) атомарно откатывает всю последнюю операцию целиком — включая мульти-услуговые чеки одной транзакцией.'),
        _step(context, '2', '«Повторить» (Redo) восстанавливает отменённую операцию, если после отмены не проводились новые операции.'),
        _note(context, 'Ограничение безопасности — не более 5 отмен подряд. В офлайн-режиме отмена серверных операций недоступна.'),
      ];

  List<Widget> _historyInstructions(BuildContext context) => [
        _step(context, '1', 'Вкладка «События» — выписка с бегущим остатком, фильтрами по типам и поиском. Локальные офлайн-платежи закреплены сверху.'),
        _step(context, '2', 'На вкладке «Месяцы» нажмите на текущий месяц, чтобы увидеть разбивку по услугам. Для другого месяца нажмите «Открыть документ».'),
        _step(context, '3', 'Вкладка «Журнал» — все операции документа с автором, значениями «было → стало», группировкой по чеку и кнопкой «Чек» у каждой активной оплаты.'),
      ];

  List<Widget> _offlineInstructions(BuildContext context) => [
        _step(context, '1', 'При обрыве интернета оплата, перерасчёт, начисление и корректировка сохраняются в локальную очередь отправки (`offline_outbox`).'),
        _step(context, '2', 'Карточка сразу обновляет строки услуг, итоги и ленту событий с пометкой «Ожидает отправки».'),
        _step(context, '3', 'Удалить ещё не отправленный платёж можно локально кнопкой «Отменить» на оранжевой карточке очереди — без вызова серверного Undo.'),
      ];

  List<Widget> _rules(BuildContext context) => [
        _step(context, '!', 'Перед закрытием смены или сменой организации дождитесь синхронизации очереди офлайн-платежей.'),
        _step(context, '!', 'Пени (`PdPenalty`) отображаются отдельным чипом и в квитанции справочно — они не смешиваются с основным сальдо ЖКУ.'),
        _step(context, '!', 'Удаление платёжного документа доступно только пользователям с правом `account.delete`.'),
      ];

  Widget _step(BuildContext context, String num, String text) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 22,
            height: 22,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: accent.withAlpha(26),
              borderRadius: BorderRadius.circular(7),
            ),
            child: Text(
              num,
              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: accent),
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 13, height: 1.4, color: cs.onSurface.withAlpha(220)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _note(BuildContext context, String text) {
    final accent = AppTheme.accent(context);
    return Container(
      margin: const EdgeInsets.only(top: 4),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: accent.withAlpha(18),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: accent.withAlpha(65)),
      ),
      child: Text(text, style: const TextStyle(fontSize: 12.5, height: 1.35)),
    );
  }
}
