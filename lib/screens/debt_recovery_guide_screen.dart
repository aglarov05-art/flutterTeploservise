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
import 'reports_screen.dart' if (dart.library.js_interop) 'web_modules.dart' show ReportsScreen;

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
      'Заявление о вынесении судебного приказа с подписью взыскателя или представителя',
      'Платёжные документы → Экспорт → Заявление на судебный приказ (DOCX)',
      true,
    ),
    (
      'Расчёт основного долга и пеней (помесячная ведомость)',
      'Проверьте расчёт в DOCX заявления. Если ведомости нет, приложите отдельный расчёт.',
      true,
    ),
    (
      'Документ, подтверждающий уплату госпошлины',
      'Оплачивает ваша организация авансом по реквизитам судебного участка (ч. 4 ст. 124 ГПК РФ)',
      false,
    ),
    (
      'Подтверждение направления должнику копий заявления и приложений',
      'Обязательно ДО подачи в суд с 01.09.2024 (ч. 4 ст. 124 ГПК РФ, ФЗ № 135-ФЗ)',
      false,
    ),
    (
      'Выписка из ЕГРН (или документ о праве собственности / лицевой счёт)',
      'Проверьте право на помещение и период владения по подтверждающим документам.',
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
                    'Заполните реквизиты организации. В заявлении проверьте наименование, адрес и ИНН взыскателя по п. 2 ч. 2 ст. 124 ГПК РФ. Отдельно сверьте банковские реквизиты и подписанта.',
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
                    'Проверьте досье должников: паспорт, СНИЛС, ИНН, дату/место рождения и долю собственности. Сверьте сведения в заявлении с документами.',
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
                    'Если дата, место рождения или идентификатор гражданина неизвестны, укажите это в заявлении. Суд может запросить сведения в порядке п. 3 ч. 2 ст. 124 ГПК РФ. Сверьте автоматически подставленные данные.',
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
                    'До обращения в суд можно предложить жильцу сверить начисления и погасить задолженность. Уведомление о долге не заменяет направление копии заявления и приложений должнику.',
                  ),
                  _step(
                    context,
                    '2',
                    'На экране «Уведомления о задолженности» нажмите молнию ⚡ «Массовое формирование», выберите период, минимальную сумму долга и тип «Досудебная».',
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
                    'В меню «Платёжные документы → Экспорт» выберите «Досудебное (личное)» для конкретного адресата или «Досудебное (общее)» для внутренней сверки. Даже после маскировки ФИО в общем списке остаются адреса и суммы долга. Не вывешивайте его в подъезде.',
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
                title: 'Шаг 3. Подготовить заявление о вынесении судебного приказа',
                subtitle: 'Где скачать в приложении и какие настройки выбрать',
                color: AppTheme.systemIndigo,
                children: [
                  _step(
                    context,
                    '1',
                    'Откройте «Платёжные документы», отфильтруйте нужный дом / должников (фильтр «Есть долг», при желании «Исключить плательщиков» и «Исключить обещания») и нажмите кнопку «Экспорт» (↑) → «Заявление на судебный приказ (DOCX)».',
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
                    'Укажите судебный участок и адрес мирового судьи. По общему правилу подсудность определяют по месту жительства должника (ст. 28, 123 ГПК РФ). Адрес квартиры и место жительства могут различаться.',
                  ),
                  _step(
                    context,
                    '3',
                    'В режиме ЖКУ программа рассчитывает пени помесячно. С 31-го по 90-й день просрочки применяется 1/300 ставки, с 91-го дня — 1/130. Для оплаченной части учитывается ставка на дату платежа, для остатка — на дату расчёта. До конца 2026 года действует ограничение 9,5% по ПП РФ № 329.',
                  ),
                  _step(
                    context,
                    '4',
                    'Откройте сформированный DOCX или ZIP. Проверьте ведомость, даты платежей, пени и госпошлину. Пометка «ПРОЕКТ» указывает, что перед подачей нужно уточнить данные. Приложения по списку соберите отдельно.',
                  ),
                  _callout(
                    context,
                    'В поле «Период по» укажите последний месяц с истёкшим сроком оплаты. С 1 марта 2026 года плата вносится до 15-го числа следующего месяца, ранее по общему правилу до 10-го (ч. 1 ст. 155 ЖК РФ). Если срок выпадает на нерабочий день, он переносится на ближайший рабочий день (ст. 193 ГК РФ). Сверьте все последующие оплаты.',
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
                    'Приложите уведомление о вручении или другое подтверждение направления должнику копий заявления и приложений (ч. 4 ст. 124 ГПК РФ).',
                  ),
                  _step(
                    context,
                    '2',
                    'Распечатайте 2 полных комплекта: один — должнику, второй — в суд. Заявление подписывает руководитель или уполномоченный представитель.',
                  ),
                  _step(
                    context,
                    '3',
                    'Направьте должнику копию заявления с копиями приложений. Выберите способ отправки, который позволит подтвердить адресата, дату и состав отправления.',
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
                    'Проверьте размер госпошлины и реквизиты суда. В заявлении можно просить взыскать с должника расходы по её уплате.',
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
                    'Для безналичной оплаты приложите платёжное поручение с отметкой об исполнении. Учитывайте способ подачи и подтверждение оплаты в ГИС ГМП (п. 3 ст. 333.18 НК РФ).',
                  ),
                  _callout(
                    context,
                    'При отмене приказа учтите ранее уплаченную пошлину при подаче иска по тем же требованиям (подп. 13 п. 1 ст. 333.20 НК РФ). Размер доплаты проверьте по цене иска. Приложите подтверждение оплаты и определение об отмене.',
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
                    'Проверьте комплект и заверение копий с учётом способа подачи заявления.',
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
                    'Срок для возражений должника — 10 дней со дня получения копии приказа. При неполучении письма проверьте дату окончания срока хранения и обстоятельства доставки (ст. 128–129 ГПК РФ, п. 32–34 постановления Пленума ВС РФ № 62).',
                  ),
                  _step(
                    context,
                    '5',
                    'Если возражений нет — приказ вступает в силу. Заберите в канцелярии 2-й экземпляр судебного приказа с гербовой печатью (он сам является исполнительным документом, отдельный исполнительный лист не нужен!). В приложении переведите статус в «Есть судебное решение» и прикрепите скан.',
                  ),
                  _step(
                    context,
                    '6',
                    'При своевременных возражениях судья отменяет приказ. Требование можно предъявить в исковом порядке. Снова проверьте подсудность и сумму госпошлины.',
                  ),
                ],
              ),
              _section(
                context,
                icon: Icons.savings_rounded,
                title: 'Шаг 7. Предъявить приказ к исполнению',
                subtitle: 'Через банк должника или службу судебных приставов',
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
                    'В банк должника можно подать исполнительный документ и заявление с реквизитами взыскателя (ст. 8 и 70 ФЗ № 229-ФЗ). Срок получения денег зависит в том числе от доступного остатка и ограничений по счёту.',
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
                title: 'Что проверить перед подачей заявления',
                subtitle: 'ПП ВС РФ № 62, ПП ВС РФ № 22 и ст. 125 ГПК РФ',
                color: red,
                children: [
                  _step(
                    context,
                    '!',
                    'К заявлению нужно приложить подтверждение направления должнику копий заявления и приложений (ч. 4 ст. 124 ГПК РФ).',
                  ),
                  _step(
                    context,
                    '!',
                    'Если сумма долга и пеней превышает 500 000 ₽, приказное производство по ГПК РФ неприменимо (ч. 1 ст. 121). Уточните подсудность и подготовьте иск. Госпошлина в этот лимит не входит.',
                  ),
                  _step(
                    context,
                    '!',
                    'Если срок оплаты за месяц ещё не истёк, исключите начисления за этот месяц из требования и сверьте остаток с последующими платежами.',
                  ),
                  _step(
                    context,
                    '!',
                    'Несколько собственников в квартире (долевая собственность): по п. 27–28 ПП ВС РФ № 22 долг взыскивается ПРОПОРЦИОНАЛЬНО долям, а не солидарно! За несовершеннолетних отвечают их родители (законные представители). Такие Л/С проверяйте вручную.',
                  ),
                  _step(
                    context,
                    '!',
                    'Общий срок исковой давности — три года. Проверяйте его отдельно по каждому ежемесячному платежу с учётом истории взыскания (ст. 196, 200 ГК РФ, п. 41 постановления Пленума ВС РФ № 22).',
                  ),
                  _step(
                    context,
                    '!',
                    'Проверьте ограничение ставки при расчёте пеней за ЖКУ. В 2025–2026 годах она не должна превышать 9,5% (постановление Правительства РФ № 329).',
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
                    title: 'Заявление о вынесении судебного приказа (DOCX/ZIP), Досудебные PDF, Excel/PDF сверки',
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
