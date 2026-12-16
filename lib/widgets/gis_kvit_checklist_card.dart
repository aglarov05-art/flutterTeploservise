import 'package:flutter/material.dart';

import '../utils/app_theme.dart';
import 'ios_ui.dart';

/// Один шаг обязательного порядка «ПД → результат → извещения → квитирование».
class GisKvitStep {
  final String title;
  final String detail;
  final IconData icon;

  const GisKvitStep({
    required this.title,
    required this.detail,
    required this.icon,
  });
}

/// Обязательный порядок работы, без которого квитирование не пройдёт.
///
/// Шаг 2 (загрузка «…_Результат.xlsx» обратно) критичен: только из него
/// приложение узнаёт идентификаторы ПД, присвоенные порталом. Без них
/// оплата, которую касса отнесла к месяцу, отсутствующему в ГИС ЖКХ, не
/// перенаправится на размещённый ПД, и портал вернёт SRV012008.
const List<GisKvitStep> gisKvitSteps = [
  GisKvitStep(
    title: 'Выгрузите ПД и загрузите их на портал',
    detail: 'Раздел «2. Начисления (ПД)» → выберите месяц → «Выгрузить». '
        'На сайте ГИС ЖКХ: «Оплата ЖКУ» → «Платежные документы» → '
        '«Загрузить данные» → выберите скачанный файл. Дождитесь, пока '
        'портал обработает файл. Проверьте статус каждого ПД. Для статуса '
        '«Проект» выберите «Разместить информацию о начислениях» и убедитесь, '
        'что документы размещены.',
    icon: Icons.upload_file_rounded,
  ),
  GisKvitStep(
    title: 'Загрузите результат («…_Результат.xlsx») обратно в приложение',
    detail: 'На сайте в «Реестре статусов обработки файлов» скачайте файл '
        '«Платежные документы …_Результат.xlsx» (или «Выгрузку платежных '
        'документов» за месяц) и загрузите его в приложение: карточка '
        '«Платежные документы» → «Загрузить» или кнопка «Загрузить все '
        'выгрузки ПД с сайта ГИС ЖКХ». Так у ПД появятся идентификаторы, '
        'присвоенные порталом.',
    icon: Icons.download_done_rounded,
  ),
  GisKvitStep(
    title: 'Выгрузите из портала «Извещения о принятии к исполнению распоряжений»',
    detail: 'Если оплаты принимались в кассе, сначала разместите их через '
        '«Информацию о внесении платы» и дождитесь статуса «Обработан». '
        'Затем на сайте: «Оплата ЖКУ» → «Реестр извещений о принятии к '
        'исполнению распоряжений» → «Выгрузить информацию» → «Шаблон '
        'выгрузки информации о внесении платы (без оферты)». Готовый файл '
        'заберите в «Реестре статусов обработки файлов».',
    icon: Icons.receipt_long_rounded,
  ),
  GisKvitStep(
    title: 'Выгрузите квитирование, приложив эти извещения',
    detail: 'Раздел «3. Оплаты и квитирование» → карточка «Квитирование» → '
        '«Выгрузить» → прикрепите файл извещений из шага 3. Полученный '
        'файл загрузите на сайт: «Оплата ЖКУ» → «Квитирование» → '
        '«Загрузить данные».',
    icon: Icons.fact_check_rounded,
  ),
];

/// Текст предупреждения о пропуске шага 2 — выводится и в карточке, и в тестах.
const String gisKvitStep2Warning =
    'Без шага 2 оплата по месяцу, которого нет на портале, не перенаправится '
    'на размещённый ПД, и такие строки снова вернутся с ошибкой SRV012008.';

/// Карточка с пошаговой инструкцией «ПД → результат → извещения → квитирование».
class GisKvitChecklistCard extends StatelessWidget {
  const GisKvitChecklistCard({super.key});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final red = AppTheme.red(context);
    return IosGlassCard(
      key: const ValueKey('gis_kvit_checklist_card'),
      tintColor: accent,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IosSquircleIcon(
                icon: Icons.checklist_rounded,
                color: accent,
                size: 36,
                soft: true,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Порядок работы: ПД → результат → извещения → квитирование',
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Выполняйте строго по порядку, не пропуская шаги',
                      style: TextStyle(
                        fontSize: 12,
                        color: cs.onSurface.withAlpha(165),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          for (var i = 0; i < gisKvitSteps.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 26,
                    height: 26,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: i == 1 ? red : accent,
                      shape: BoxShape.circle,
                    ),
                    child: Text(
                      '${i + 1}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              gisKvitSteps[i].icon,
                              size: 16,
                              color: i == 1 ? red : accent,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                gisKvitSteps[i].title,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: cs.onSurface,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          gisKvitSteps[i].detail,
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.35,
                            color: cs.onSurface.withAlpha(175),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: red.withAlpha(28),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: red.withAlpha(90)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.warning_amber_rounded, size: 18, color: red),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    gisKvitStep2Warning,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.35,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurface,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
