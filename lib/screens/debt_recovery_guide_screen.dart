import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/permission_key.dart';
import '../services/permission_service.dart';
import '../utils/app_theme.dart';
import '../widgets/ios_ui.dart';
import 'announcements_management_screen.dart';
import 'dossier_review_queue_screen.dart';
import 'org_requisites_screen.dart';
import 'payment_documents_screen.dart';
import 'reports_screen.dart';

/// Подробное пошаговое руководство для новичка по взысканию задолженности за ЖКУ:
/// от досудебной работы до вынесения судебного приказа, исполнения через банк/ФССП,
/// актуальной судебной практики 2024–2026 гг. и карты разделов приложения.
class DebtRecoveryGuideScreen extends ConsumerStatefulWidget {
  const DebtRecoveryGuideScreen({super.key});

  @override
  ConsumerState<DebtRecoveryGuideScreen> createState() =>
      _DebtRecoveryGuideScreenState();
}

class _DebtRecoveryGuideScreenState
    extends ConsumerState<DebtRecoveryGuideScreen> {
  final Set<int> _checkedDocs = {};

  static const _roadmapSteps = [
    '1. Подготовка',
    '2. Досудебная',
    '3. Приказ DOCX',
    '4. Отправка должнику',
    '5. Госпошлина',
    '6. Подача в суд',
    '7. Банк / ФССП',
  ];

  static const _checklistItems = <(String, String, bool)>[
    (
      'Заявление о вынесении судебного приказа (подписано, с печатью)',
      'Из приложения: Платёжные документы → Экспорт → Судебный приказ (DOCX)',
      true,
    ),
    (
      'Расчёт основного долга и пеней (помесячная ведомость)',
      'Уже встроен в DOCX приказа; при необходимости — Excel/PDF из Платёжных документов',
      true,
    ),
    (
      'Платёжное поручение об уплате госпошлины с синей отметкой банка',
      'Оплачивает ваша организация авансом по реквизитам судебного участка (ч. 4 ст. 124 ГПК РФ)',
      false,
    ),
    (
      'Почтовая квитанция (чек + опись) об отправке копии заявления должнику',
      'Обязательно ДО подачи в суд с 01.09.2024 (ч. 4 ст. 124 ГПК РФ, ФЗ № 135-ФЗ)',
      false,
    ),
    (
      'Выписка из ЕГРН (или документ о праве собственности / лицевой счёт)',
      'Если есть у жильца — в «Досье и документы жильцов»; иначе суд запросит по ходатайству в тексте',
      false,
    ),
    (
      'Заверенная копия договора управления МКД / ресурсоснабжения и протокола ОСС',
      'Подтверждает полномочия вашей организации начислять плату по данному дому',
      false,
    ),
    (
      'Выписка из ЕГРЮЛ (с ЭЦП ФНС), копия Устава и приказ о назначении директора',
      'Выписка ЕГРЮЛ бесплатно скачивается за 1 минуту на egrul.nalog.ru',
      false,
    ),
    (
      'Доверенность на представителя (только если подаёт не руководитель)',
      'Диплом о юр. образовании в мировом суде НЕ требуется (ч. 2 ст. 49 ГПК РФ)',
      false,
    ),
    (
      'Копия досудебного уведомления (если направлялось должнику)',
      'Из приложения: Платёжные документы → Досудебное (личное) или PDF из «Уведомлений»',
      true,
    ),
  ];

  void _open(Widget screen) {
    Navigator.push(context, MaterialPageRoute(builder: (_) => screen));
  }

  @override
  Widget build(BuildContext context) {
    final perms = ref.watch(permissionStateProvider);
    final canAccountRead = perms.hasPermission(PermissionKey.accountRead);
    final canDossierRead = perms.hasPermission(PermissionKey.residentDossierRead);
    final canAnnRead = perms.hasPermission(PermissionKey.announcementRead);
    final canReportRead = perms.hasPermission(PermissionKey.reportRead);

    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Как взыскать долг: инструкция'),
      ),
      body: Center(
        child: IosAdaptiveBody(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 36),
            children: [
              _heroCard(context),
              const SizedBox(height: 18),
              const IosSectionHeader('Пошаговый порядок (от долга до денег на счёте)'),
              _section(
                context,
                icon: Icons.tune_rounded,
                title: 'Шаг 1. Подготовка данных в приложении',
                subtitle: 'Реквизиты организации, досье жильцов и сверка оплат',
                color: accent,
                initiallyExpanded: true,
                children: [
                  _step(
                    context,
                    '1',
                    'Заполните реквизиты вашей организации (ИНН, ОГРН, юр. адрес, банк, БИК, Р/с, К/с, руководитель). Они автоматически подставятся во все досудебные и судебные приказы — без них суд вернёт заявление (п. 2 ч. 2 ст. 124, ст. 127 ГПК РФ).',
                  ),
                  _pathChip(
                    context,
                    'Настройки → Биллинг и начисления → Реквизиты организаций',
                    actionLabel: canAccountRead ? 'Открыть' : null,
                    onAction: canAccountRead
                        ? () => _open(const OrgRequisitesScreen())
                        : null,
                  ),
                  _step(
                    context,
                    '2',
                    'Проверьте досье должников: паспорт, СНИЛС, ИНН, дату/место рождения и долю собственности. Приложение подтянет их в шапку судебного приказа автоматически.',
                  ),
                  _pathChip(
                    context,
                    'Настройки → Люди и справочники → Досье и документы жильцов',
                    actionLabel: canDossierRead ? 'Открыть' : null,
                    onAction: canDossierRead
                        ? () => _open(const DossierReviewQueueScreen())
                        : null,
                  ),
                  _step(
                    context,
                    '3',
                    'Загрузите последние банковские реестры и оплаты кассы, чтобы не подать в суд на жильца, который уже оплатил долг.',
                  ),
                  _callout(
                    context,
                    'Если паспорта, СНИЛС или ИНН жильца нет — подать в суд всё равно можно! Для организаций ЖКХ п. 3 ч. 2 ст. 124 ГПК РФ разрешает указать, что идентификаторы неизвестны, и попросить суд запросить их в СФР, ФНС и МВД. Наше приложение вставляет эту формулировку автоматически. Но с заполненным досье приказ выносят в 3–5 раз быстрее (без ожидания ответов ведомств 1–3 месяца).',
                    color: accent,
                    icon: Icons.lightbulb_outline_rounded,
                  ),
                ],
              ),
              _section(
                context,
                icon: Icons.campaign_rounded,
                title: 'Шаг 2. Досудебная работа (часто платят без суда)',
                subtitle: 'Объявления в приложение жильца, бумажные PDF и WhatsApp',
                color: orange,
                children: [
                  _step(
                    context,
                    '1',
                    'По закону досудебная претензия физлицу по ЖКУ не обязательна, но на практике 30–50% должников платят именно после досудебного предупреждения — вы экономите время и 2 000 ₽ госпошлины.',
                  ),
                  _step(
                    context,
                    '2',
                    'В этом экране («Уведомления о задолженности») нажмите молнию ⚡ «Массовое формирование», выберите период, минимальную сумму долга и тип «Досудебная».',
                  ),
                  _step(
                    context,
                    '3',
                    'Нажмите кнопку рупора 📣 сверху — жильцы получат досудебное уведомление прямо на экран своего мобильного приложения (через систему объявлений).',
                  ),
                  _pathChip(
                    context,
                    'Настройки → Люди и справочники → Объявления жильцам',
                    actionLabel: canAnnRead ? 'Открыть' : null,
                    onAction: canAnnRead
                        ? () => _open(const AnnouncementsManagementScreen())
                        : null,
                  ),
                  _step(
                    context,
                    '4',
                    'Для печати на бумаге (в почтовый ящик или на подъезд) откройте «Платёжные документы → Экспорт (↑)»: выберите «Досудебное (личное)» (с отметкой этапа воронки) или «Досудебное (общее)» (с маскировкой ФИО по 152-ФЗ). Также из списка здесь можно выгрузить PDF или отправить в WhatsApp.',
                  ),
                  _step(
                    context,
                    '5',
                    'Дайте жильцу 10–15 дней на оплату или соглашение о рассрочке. Кто не отреагировал — переходит к Шагу 3.',
                  ),
                ],
              ),
              _section(
                context,
                icon: Icons.description_rounded,
                title: 'Шаг 3. Скачать готовый Судебный приказ (DOCX)',
                subtitle: 'Где скачать в приложении и какие настройки выбрать',
                color: AppTheme.systemIndigo,
                children: [
                  _step(
                    context,
                    '1',
                    'Откройте «Платёжные документы», отфильтруйте нужный дом / должников (фильтр «Есть долг», при желании «Исключить плательщиков» и «Исключить обещания») и нажмите кнопку «Экспорт» (↑) → «Судебный приказ (DOCX)».',
                  ),
                  _pathChip(
                    context,
                    'Настройки → Документы и оплаты → Платёжные документы → Экспорт (↑)',
                    actionLabel: canAccountRead ? 'Открыть' : null,
                    onAction: canAccountRead
                        ? () => _open(const PaymentDocumentsScreen())
                        : null,
                  ),
                  _step(
                    context,
                    '2',
                    'Укажите номер судебного участка и адрес мирового судьи по месту жительства должника (ст. 28, ч. 2 ст. 123 ГПК РФ). Узнать участок по адресу дома можно на сайте sudrf.ru или на портале мировых судей вашего региона.',
                  ),
                  _step(
                    context,
                    '3',
                    'Оставьте включённым пресет «По ст. 155 ч. 14 ЖК РФ»: он сам считает 30 льготных дней, 1/300 → 1/130 с 91-го дня, ограничение ставки ЦБ 9,5% (ПП РФ № 329 до 31.12.2026) и помесячный FIFO.',
                  ),
                  _step(
                    context,
                    '4',
                    'Приложение автоматически сформирует готовый Word (A4) или ZIP-архив на всех должников: с помесячной ведомостью долга без разрывов (сходится до 0,01 ₽), таблицей пеней, расчётом госпошлины и перечнем приложений.',
                  ),
                  _callout(
                    context,
                    'ВАЖНО про поле «Период по»: по ч. 1 ст. 155 ЖК РФ срок оплаты за месяц наступает до 10-го числа СЛЕДУЮЩЕГО месяца. Не включайте месяц, срок оплаты которого ещё не истёк! Например, 5 декабря нельзя взыскивать декабрь — ставьте «Период по» по 31 октября (а после 10 декабря — по 30 ноября).',
                    color: red,
                    icon: Icons.event_busy_rounded,
                  ),
                ],
              ),
              _section(
                context,
                icon: Icons.mark_email_read_rounded,
                title: 'Шаг 4. Отправить копию должнику ДО суда (обязательно!)',
                subtitle: 'Новое правило ФЗ № 135-ФЗ (ч. 4 ст. 124 ГПК РФ)',
                color: red,
                children: [
                  _step(
                    context,
                    '1',
                    'С 1 сентября 2024 года нельзя подавать заявление в суд, предварительно не отправив его копию самому должнику. Без подтверждения отправки мировой судья гарантированно вернёт заявление (ст. 125 ГПК РФ).',
                  ),
                  _step(
                    context,
                    '2',
                    'Распечатайте 2 полных комплекта: один — должнику, второй — в суд. Подпишите заявление у директора (или представителя по доверенности) и поставьте печать.',
                  ),
                  _step(
                    context,
                    '3',
                    'Отправьте комплект должнику через Почту России заказным письмом с описью вложения (по адресу регистрации / квартиры).',
                  ),
                  _step(
                    context,
                    '4',
                    'Сохраните почтовый чек (квитанцию с трек-номером) и второй экземпляр описи со штампом почты — приложите их к пакету для суда. Ждать, пока жилец заберёт письмо, НЕ нужно — достаточно факта отправки.',
                  ),
                ],
              ),
              _section(
                context,
                icon: Icons.payments_rounded,
                title: 'Шаг 5. Оплата государственной пошлины',
                subtitle: 'Кто платит, сколько и как деньги вернутся к вам',
                color: green,
                children: [
                  _step(
                    context,
                    '1',
                    'Госпошлину платит НЕ жилец, а ваша организация авансом со своего расчётного счёта! Суд затем взыщет эту сумму с должника обратно в вашу пользу вместе с долгом и пенями (ст. 98 ГПК РФ).',
                  ),
                  _step(
                    context,
                    '2',
                    'Размер пошлины за судебный приказ — 50% от исковой (пп. 1–2 п. 1 ст. 333.19 НК РФ в ред. ФЗ № 259-ФЗ), точная цифра уже посчитана в шапке Word-документа:\n'
                    '• Цена заявления (долг + пени) до 100 000 ₽ → 2 000 ₽;\n'
                    '• 100 001 – 300 000 ₽ → 50% от (4 000 + 3% свыше 100 000 ₽);\n'
                    '• 300 001 – 500 000 ₽ → 50% от (10 000 + 2,5% свыше 300 000 ₽).',
                  ),
                  _step(
                    context,
                    '3',
                    'Реквизиты для уплаты (КБК, ОКТМО, реквизиты Казначейства) возьмите на сайте именно того судебного участка, куда подаёте заявление (раздел «Госпошлина»). В назначении платежа укажите ФИО должника и номер Л/С.',
                  ),
                  _step(
                    context,
                    '4',
                    'Распечатайте платёжное поручение и заверьте его в банке синей отметкой об исполнении — оригинал приложите к заявлению в суд.',
                  ),
                  _callout(
                    context,
                    'Если должник потом отменит судебный приказ, госпошлина НЕ сгорает: по пп. 13 п. 1 ст. 333.20 НК РФ она полностью засчитывается при подаче искового заявления (нужно лишь доплатить оставшиеся 50% и приложить старую платёжку + определение об отмене). А если заявление вернули по ст. 125 ГПК — пошлину можно вернуть из бюджета по справке суда (ст. 333.40 НК РФ).',
                    color: green,
                    icon: Icons.verified_rounded,
                  ),
                ],
              ),
              _section(
                context,
                icon: Icons.fact_check_rounded,
                title: 'Чек-лист документов в суд (${_checkedDocs.length}/${_checklistItems.length})',
                subtitle: 'Что даёт приложение, а что собрать организации (можно отмечать)',
                color: AppTheme.systemPurple,
                children: [
                  for (var i = 0; i < _checklistItems.length; i++)
                    _checklistRow(context, i, _checklistItems[i]),
                  const SizedBox(height: 6),
                  _callout(
                    context,
                    'Все копии документов (устав, договор управления, протокол ОСС, приказ) нужно заверить: «Копия верна», должность, подпись, ФИО, дата и печать организации.',
                    color: AppTheme.systemPurple,
                    icon: Icons.draw_rounded,
                  ),
                ],
              ),
              _section(
                context,
                icon: Icons.account_balance_rounded,
                title: 'Шаг 6. Подача в суд, сроки и отмена приказа',
                subtitle: 'Куда нести, сколько ждать и что делать, если приказ отменили',
                color: accent,
                children: [
                  _step(
                    context,
                    '1',
                    'Подайте пакет мировому судье одним из 3 способов (ч. 1 ст. 124 ГПК РФ): лично в канцелярию (попросите штамп о принятии на вашем экземпляре), Почтой России заказным письмом с описью, или электронно через ГАС «Правосудие» (ej.sudrf.ru) с УКЭП.',
                  ),
                  _step(
                    context,
                    '2',
                    'Отметьте прогресс в приложении: откройте карточку уведомления здесь (или Л/С в Платёжных документах) → нажмите на значок судебного дела → выберите этап «В суд направлен материал», укажите дату и номер дела.',
                  ),
                  _step(
                    context,
                    '3',
                    'Судья выносит судебный приказ за 10 дней БЕЗ заседаний и вызова сторон (ст. 126 ГПК РФ) и отправляет копию должнику. Если суд запрашивает СФР/ФНС/МВД, 10 дней отсчитываются после получения ответов.',
                  ),
                  _step(
                    context,
                    '4',
                    'У должника есть 10 дней со дня получения копии приказа (или возврата письма в суд), чтобы подать возражения (ст. 128–129 ГПК РФ).',
                  ),
                  _step(
                    context,
                    '5',
                    'Если возражений нет — приказ вступает в силу. Заберите в канцелярии 2-й экземпляр судебного приказа с гербовой печатью (он сам является исполнительным документом, отдельный исполнительный лист не нужен!). В приложении переведите статус в «Есть судебное решение» и прикрепите скан.',
                  ),
                  _step(
                    context,
                    '6',
                    'Если должник подал возражение — судья обязан отменить приказ (это обычная практика). Тогда подавайте обычное исковое заявление (до 50 000 ₽ — мировому судье, свыше 50 000 ₽ — в районный суд) с зачётом уже оплаченной госпошлины.',
                  ),
                ],
              ),
              _section(
                context,
                icon: Icons.savings_rounded,
                title: 'Шаг 7. Как реально получить деньги (Банк быстрее ФССП!)',
                subtitle: 'Списание через банк за 3 дня (ст. 8 229-ФЗ) или через приставов',
                color: green,
                children: [
                  _step(
                    context,
                    '1',
                    'Срок предъявления судебного приказа к исполнению — 3 года (ст. 21 ФЗ № 229-ФЗ). Есть 2 способа реально взыскать деньги:',
                  ),
                  _step(
                    context,
                    '2',
                    'БЫСТРЫЙ СПОСОБ — напрямую через банк (ст. 8 ФЗ № 229-ФЗ): сначала подайте в любую налоговую (ФНС) запрос о счетах должника с заверенной копией приказа (ст. 69 229-ФЗ, ответ за ~7 рабочих дней). Затем отнесите ОРИГИНАЛ приказа и заявление с вашими реквизитами прямо в банк должника (Сбер, ВТБ, Т-Банк и др.). Банк спишет деньги за 3 рабочих дня — в разы быстрее приставов!',
                  ),
                  _step(
                    context,
                    '3',
                    'ЧЕРЕЗ ПРИСТАВОВ (ФССП) — если на счетах пусто или нужна опись имущества / удержание из зарплаты и пенсии: подайте оригинал приказа и заявление в отдел ФССП по адресу должника (либо попросите суд направить приказ приставам электронно, ч. 1 ст. 130 ГПК РФ).',
                  ),
                  _step(
                    context,
                    '4',
                    'Как только деньги пришли на счёт — проведите оплату в «Платёжных документах»: статус взыскания в судебной карточке закроется автоматически при погашении долга.',
                  ),
                ],
              ),
              const SizedBox(height: 14),
              const IosSectionHeader('Судебная практика и карта приложения'),
              _section(
                context,
                icon: Icons.gavel_rounded,
                title: 'За что суды чаще всего возвращают заявления (практика 2024–2026)',
                subtitle: 'ПП ВС РФ № 62, ПП ВС РФ № 22 и ст. 125 ГПК РФ',
                color: red,
                children: [
                  _step(
                    context,
                    '!',
                    'Нет квитанции об отправке копии должнику (ч. 4 ст. 124 ГПК РФ) — причина № 1 возвратов с сентября 2024 года.',
                  ),
                  _step(
                    context,
                    '!',
                    'Сумма «долг + пени» выше 500 000 ₽ (ч. 1 ст. 121 ГПК РФ) — приказное производство запрещено, подавайте сразу иск в районный суд. (Госпошлина в 500 000 ₽ не входит.)',
                  ),
                  _step(
                    context,
                    '!',
                    'Включён текущий месяц, по которому срок оплаты (10-е число следующего месяца) ещё не наступил — судья расценивает это как спор о праве (п. 3 ч. 3 ст. 125 ГПК РФ).',
                  ),
                  _step(
                    context,
                    '!',
                    'Несколько собственников в квартире (долевая собственность): по п. 27–28 ПП ВС РФ № 22 долг взыскивается ПРОПОРЦИОНАЛЬНО долям, а не солидарно! За несовершеннолетних отвечают их родители (законные представители). Такие Л/С проверяйте вручную.',
                  ),
                  _step(
                    context,
                    '!',
                    'Долг старше 3 лет (срок исковой давности, ст. 196 ГК РФ): при вынесении приказа судья давность сам не применяет (ПП ВС № 62), но жилец почти наверняка отменит приказ и в иске спишет всё старше 3 лет. Оптимально взыскивать период до 3 лет.',
                  ),
                  _step(
                    context,
                    '!',
                    'Завышена ставка пеней: в 2025–2026 гг. действует ограничение ключевой ставки ЦБ не выше 9,5% (ПП РФ № 329 до 01.01.2027). Не отключайте кап 9,5% в диалоге выгрузки приказа.',
                  ),
                ],
              ),
              _section(
                context,
                icon: Icons.map_rounded,
                title: 'Где и что скачать в приложении (шпаргалка)',
                subtitle: 'Точные разделы меню и быстрый переход',
                color: AppTheme.systemTeal,
                children: [
                  _shortcutRow(
                    context,
                    title: 'Реквизиты вашей организации (ИНН, ОГРН, БИК, Р/с)',
                    path: 'Настройки → Биллинг и начисления → Реквизиты организаций',
                    onOpen: canAccountRead
                        ? () => _open(const OrgRequisitesScreen())
                        : null,
                  ),
                  _shortcutRow(
                    context,
                    title: 'Паспорта, СНИЛС, ИНН, ЕГРН и доли жильцов',
                    path: 'Настройки → Люди и справочники → Досье и документы жильцов',
                    onOpen: canDossierRead
                        ? () => _open(const DossierReviewQueueScreen())
                        : null,
                  ),
                  _shortcutRow(
                    context,
                    title: 'Судебный приказ (DOCX/ZIP), Досудебные PDF, Excel/PDF сверки',
                    path: 'Настройки → Документы и оплаты → Платёжные документы → Экспорт (↑)',
                    onOpen: canAccountRead
                        ? () => _open(const PaymentDocumentsScreen())
                        : null,
                  ),
                  _shortcutRow(
                    context,
                    title: 'Массовые досудебные объявления в мобильное приложение жильца',
                    path: 'Этот экран → кнопка 📣 сверху  •  история: Люди и справочники → Объявления жильцам',
                    onOpen: canAnnRead
                        ? () => _open(const AnnouncementsManagementScreen())
                        : null,
                  ),
                  _shortcutRow(
                    context,
                    title: 'Оборотные ведомости, списки неплательщиков, старение долга',
                    path: 'Настройки → Отчёты и аналитика → Реестры и отчёты',
                    onOpen: canReportRead
                        ? () => _open(const ReportsScreen())
                        : null,
                  ),
                  _shortcutRow(
                    context,
                    title: 'Судебная воронка по Л/С (досудебное → суд → решение → взыскано)',
                    path: 'Нажмите на бейдж этапа (или иконку весов) в карточке уведомления или Л/С',
                    onOpen: null,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _heroCard(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final indigo = AppTheme.systemIndigo;
    return IosGlassCard(
      tintColor: indigo,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              IosSquircleIcon(
                icon: Icons.balance_rounded,
                color: indigo,
                size: 42,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Взыскание долгов по ЖКУ с нуля',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.25,
                        color: cs.onSurface,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      'Судебный приказ выносится мировым судьёй за 10 дней БЕЗ заседаний '
                      'и вызовов сторон (ст. 126 ГПК РФ), если сумма «долг + пени» до 500 000 ₽ '
                      'и пакет документов собран без ошибок. Ниже — весь путь по шагам.',
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.42,
                        color: cs.onSurface.withAlpha(195),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: _roadmapSteps
                .map(
                  (label) => Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: indigo.withAlpha(24),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: indigo.withAlpha(60)),
                    ),
                    child: Text(
                      label,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: cs.onSurface.withAlpha(220),
                      ),
                    ),
                  ),
                )
                .toList(),
          ),
        ],
      ),
    );
  }

  Widget _section(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String subtitle,
    required Color color,
    required List<Widget> children,
    bool initiallyExpanded = false,
  }) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 10),
      child: Theme(
        data: theme.copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          initiallyExpanded: initiallyExpanded,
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
          subtitle: Text(
            subtitle,
            style: TextStyle(
              fontSize: 12,
              color: cs.onSurface.withAlpha(155),
            ),
          ),
          children: children,
        ),
      ),
    );
  }

  Widget _step(BuildContext context, String num, String text) {
    final cs = Theme.of(context).colorScheme;
    final isWarn = num == '!';
    final badgeColor = isWarn ? AppTheme.red(context) : AppTheme.accent(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 9),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 22,
            height: 22,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: badgeColor.withAlpha(26),
              borderRadius: BorderRadius.circular(7),
            ),
            child: Text(
              num,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
                color: badgeColor,
              ),
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 13,
                height: 1.42,
                color: cs.onSurface.withAlpha(225),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _pathChip(
    BuildContext context,
    String path, {
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    return Container(
      margin: const EdgeInsets.only(left: 31, bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: AppTheme.subtleFill(context),
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: cs.outlineVariant.withAlpha(110)),
      ),
      child: Row(
        children: [
          Icon(Icons.near_me_rounded, size: 15, color: accent),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              path,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: cs.onSurface.withAlpha(210),
              ),
            ),
          ),
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(width: 8),
            TextButton(
              onPressed: onAction,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(actionLabel, style: const TextStyle(fontSize: 12)),
            ),
          ],
        ],
      ),
    );
  }

  Widget _callout(
    BuildContext context,
    String text, {
    required Color color,
    required IconData icon,
  }) {
    return Container(
      margin: const EdgeInsets.only(top: 4),
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: color.withAlpha(18),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withAlpha(70)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(fontSize: 12.5, height: 1.4),
            ),
          ),
        ],
      ),
    );
  }

  Widget _checklistRow(
    BuildContext context,
    int index,
    (String, String, bool) item,
  ) {
    final (title, hint, fromApp) = item;
    final checked = _checkedDocs.contains(index);
    final cs = Theme.of(context).colorScheme;
    final tagColor = fromApp ? AppTheme.green(context) : AppTheme.orange(context);

    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () => setState(() {
        if (checked) {
          _checkedDocs.remove(index);
        } else {
          _checkedDocs.add(index);
        }
      }),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              checked
                  ? Icons.check_box_rounded
                  : Icons.check_box_outline_blank_rounded,
              size: 21,
              color: checked ? AppTheme.green(context) : cs.onSurface.withAlpha(130),
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          decoration:
                              checked ? TextDecoration.lineThrough : null,
                          color: checked
                              ? cs.onSurface.withAlpha(130)
                              : cs.onSurface,
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: tagColor.withAlpha(24),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          fromApp ? 'Из приложения' : 'Собрать организации',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            color: tagColor,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    hint,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.35,
                      color: cs.onSurface.withAlpha(165),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _shortcutRow(
    BuildContext context, {
    required String title,
    required String path,
    required VoidCallback? onOpen,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppTheme.subtleFill(context),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: cs.outlineVariant.withAlpha(100)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurface,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  path,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: cs.onSurface.withAlpha(165),
                  ),
                ),
              ],
            ),
          ),
          if (onOpen != null) ...[
            const SizedBox(width: 8),
            OutlinedButton(
              onPressed: onOpen,
              style: OutlinedButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              ),
              child: const Text('Открыть', style: TextStyle(fontSize: 12)),
            ),
          ],
        ],
      ),
    );
  }
}
