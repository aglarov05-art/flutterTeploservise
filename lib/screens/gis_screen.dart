import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/boiler_house_models.dart';
import '../models/permission_key.dart';
import '../services/base_api_service.dart';
import '../services/boiler_house_service.dart';
import '../services/file_export_helper.dart';
import '../services/gis_service.dart';
import '../services/permission_service.dart';
import '../services/tenant_service.dart';
import '../utils/app_theme.dart';
import 'gis_transfer_screen.dart';
import 'gis_executors_screen.dart';

final gisTemplatesProvider = FutureProvider<List<GisTemplateInfo>>((ref) async {
  return ref.watch(gisServiceProvider).getTemplates();
});

/// Котельные для выбора при загрузке шаблонов МКД и ЛС.
final gisBoilerHousesProvider =
    FutureProvider<List<BoilerHouseResponse>>((ref) async {
  ref.watch(currentOrganizationProvider); // сброс кэша при смене организации
  return ref.watch(boilerHouseServiceProvider).getAllBoilerHouses();
});

/// Ответ диалога загрузки: режим заполнения и выбранная котельная.
class _ImportOptions {
  final bool fillEmptyOnly;
  final int? boilerHouseId;

  const _ImportOptions(this.fillEmptyOnly, this.boilerHouseId);
}

/// Период выгрузки ответов на обращения: «с какого по какой месяц».
class _AnswersRange {
  final DateTime from;
  final DateTime to;
  final bool onlyUnsent;

  const _AnswersRange(this.from, this.to, this.onlyUnsent);
}

/// Период выгрузки: месяц или всё время (оба поля пусты).
class _PeriodRange {
  final DateTime? from;
  final DateTime? to;

  const _PeriodRange({this.from, this.to});
}

/// Параметры выгрузки квитирования: период и ОБЯЗАТЕЛЬНАЯ выгрузка
/// извещений из портала — из неё берутся уникальные номера платежей.
class _AcknowledgmentOptions {
  final DateTime? from;
  final DateTime? to;
  final String noticesFile;

  const _AcknowledgmentOptions({
    required this.noticesFile,
    this.from,
    this.to,
  });
}

/// Интеграция с ГИС ЖКХ: выгрузка данных в официальные шаблоны и загрузка
/// заполненных файлов обратно.
class GisScreen extends ConsumerStatefulWidget {
  const GisScreen({super.key});

  @override
  ConsumerState<GisScreen> createState() => _GisScreenState();
}

class _GisScreenState extends ConsumerState<GisScreen> {
  String? _busyKind;
  DateTime? _pdPeriod;

  static const _mime =
      'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';

  bool get _busy => _busyKind != null;

  // ─────────────────────────── экспорт ───────────────────────────

  Future<void> _export(String kind, String title) async {
    setState(() => _busyKind = 'export_$kind');
    try {
      final service = ref.read(gisServiceProvider);
      final GisExportResult result;
      switch (kind) {
        case 'mkd':
          result = await service.exportHouses();
          break;
        case 'ls':
          result = await service.exportAccounts();
          break;
        case 'pd':
          result = await service.exportPaymentDocuments(period: _pdPeriod);
          break;
        case 'payments':
          // Период необязателен: организация может разместить плату за
          // месяц или за всё, что накопилось.
          final payRange = await _pickPaymentsRange();
          if (payRange == null) {
            setState(() => _busyKind = null);
            return;
          }
          result = await service.exportPayments(
            from: payRange.from, to: payRange.to,
          );
          break;
        case 'kvit':
          // Квитирование требует выгрузку извещений: без неё портал не
          // опознает платёж и вернёт файл с FMT001308 на всех строках.
          final kvitOptions = await _pickAcknowledgmentOptions();
          if (kvitOptions == null) {
            setState(() => _busyKind = null);
            return;
          }
          result = await service.exportAcknowledgments(
            from: kvitOptions.from,
            to: kvitOptions.to,
            noticesFile: kvitOptions.noticesFile,
          );
          break;
        case 'appeals':
          // Период обязателен: оператор выгружает ответы «с какого по
          // какой месяц», как и просит портал.
          final range = await _pickAnswersRange();
          if (range == null) {
            setState(() => _busyKind = null);
            return;
          }
          result = await service.exportAnswers(
            from: range.from,
            to: range.to,
            onlyUnsent: range.onlyUnsent,
          );
          break;
        case 'works':
          result = await service.exportWorks();
          break;
        case 'work_plans':
          result = await service.exportWorkPlans();
          break;
        case 'work_reports':
          result = await service.exportWorkReports();
          break;
        default:
          return;
      }

      await FileExportHelper.exportFile(
        sourceFile: result.file,
        fileName: result.file.uri.pathSegments.last,
        mimeType: _mime,
        subject: title,
      );
      if (mounted) await _showExportResult(title, result);
    } catch (e) {
      _toast(_errorText(e), AppTheme.errorRed);
    } finally {
      if (mounted) setState(() => _busyKind = null);
    }
  }

  /// Показывает, что попало в файл и чего не хватило.
  ///
  /// Раньше шаблон выгружался молча, и пустой файл выглядел как
  /// неработающая выгрузка. На деле запись без ключевого идентификатора
  /// (ФИАС у дома, идентификатор ЖКУ у лицевого счёта) портал не примет,
  /// и её нужно сначала дозаполнить.
  Future<void> _showExportResult(String title, GisExportResult r) async {
    if (!r.hasStats) {
      _toast('Файл готов. Загрузите его в личном кабинете ГИС ЖКХ.',
          AppTheme.successGreen);
      return;
    }

    if (r.skipped == 0) {
      _toast('Файл готов: ${r.exported} записей. '
          'Загрузите его в личном кабинете ГИС ЖКХ.', AppTheme.successGreen);
      return;
    }

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (r.notInWork > 0) ...[
                // Главная причина отказов портала по обращениям:
                // ответ принимается только у взятых в работу.
                Container(
                  padding: const EdgeInsets.all(10),
                  margin: const EdgeInsets.only(bottom: 10),
                  decoration: BoxDecoration(
                    color: Colors.orange.withAlpha(30),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    'Не включено обращений: ${r.notInWork} — они не в '
                    'статусе «В работе», и портал ответ по ним не примет. '
                    'Возьмите их в работу в личном кабинете ГИС ЖКХ, '
                    'заново загрузите выгрузку обращений и повторите.',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ],
              Text('Выгружено записей: ${r.exported}',
                  style: const TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              Text('Пропущено: ${r.skipped}',
                  style: const TextStyle(color: AppTheme.warningOrange)),
              if (r.problems > 0) ...[
                const SizedBox(height: 4),
                // Документы без ЖКУ, тарифа или услуг портал отклонил бы
                // (INT008207, INT008051), поэтому они вынесены в отдельный
                // файл с причиной и подсказкой.
                Text('В файле проблем: ${r.problems}',
                    style: const TextStyle(color: AppTheme.errorRed)),
              ],
              const SizedBox(height: 10),
              const Text(
                'Портал сопоставляет записи по идентификаторам. Без них '
                'строка не принимается, поэтому такие записи в файл не '
                'попали — заполните их в карточке и выгрузите снова.',
                style: TextStyle(fontSize: 12),
              ),
              if (r.warnings.isNotEmpty) ...[
                const SizedBox(height: 10),
                ...r.warnings.map((w) => Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text('• $w', style: const TextStyle(fontSize: 11.5)),
                    )),
                // В заголовок ответа влезает только часть замечаний:
                // без этой строки показанные выглядели бы как все.
                if (r.warningsHidden > 0)
                  Text(
                    'и ещё ${r.warningsHidden} — полный список в журнале '
                    'сервера',
                    style: const TextStyle(
                        fontSize: 11.5, fontStyle: FontStyle.italic),
                  ),
              ],
            ],
          ),
        ),
        actions: [
          if (r.problems > 0)
            TextButton(
              onPressed: () {
                Navigator.pop(ctx);
                _downloadPdProblems();
              },
              child: const Text('Скачать файл проблем'),
            ),
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Понятно')),
        ],
      ),
    );
  }

  /// Файл «Проблемные платежные документы» за выбранный период.
  Future<void> _downloadPdProblems() async {
    setState(() => _busyKind = 'export_pd_problems');
    try {
      final result = await ref
          .read(gisServiceProvider)
          .exportPaymentDocumentsProblems(period: _pdPeriod);
      await FileExportHelper.exportFile(
        sourceFile: result.file,
        fileName: result.file.uri.pathSegments.last,
        mimeType: _mime,
        subject: 'Проблемные платежные документы',
      );
    } catch (e) {
      _toast(_errorText(e), AppTheme.errorRed);
    } finally {
      if (mounted) setState(() => _busyKind = null);
    }
  }

  Future<void> _downloadBlank(String kind, String title) async {
    setState(() => _busyKind = 'blank_$kind');
    try {
      final result = await ref.read(gisServiceProvider).downloadBlank(kind);
      await FileExportHelper.exportFile(
        sourceFile: result.file,
        fileName: result.file.uri.pathSegments.last,
        mimeType: _mime,
        subject: title,
      );
      _toast('Пустой шаблон сохранён', AppTheme.successGreen);
    } catch (e) {
      _toast(_errorText(e), AppTheme.errorRed);
    } finally {
      if (mounted) setState(() => _busyKind = null);
    }
  }

  // ─────────────────────────── импорт ───────────────────────────

  Future<void> _import(String kind, String title) async {
    final picked = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['xlsx', 'xlsm'],
    );
    final path = picked?.files.single.path;
    if (path == null) return;

    // Режим спрашиваем ПОСЛЕ выбора файла: до него вопрос непонятен, а
    // отменить выбор файла всё равно можно кнопкой «Отмена».
    // Котельную — только у шаблонов, которые создают дома.
    final options = await _askImportMode(
      title,
      withBoilerHouse: kind == 'mkd' || kind == 'ls' || kind == 'appeals',
      boilerHouseRequired: kind == 'appeals',
    );
    if (options == null) return;

    setState(() => _busyKind = 'import_$kind');
    try {
      final result = await ref.read(gisServiceProvider).import(
            kind,
            path,
            fillEmptyOnly: options.fillEmptyOnly,
            boilerHouseId: options.boilerHouseId,
          );
      if (mounted) await _showResult(title, result);
    } catch (e) {
      _toast(_errorText(e), AppTheme.errorRed);
    } finally {
      if (mounted) setState(() => _busyKind = null);
    }
  }

  /// Период выгрузки ответов: месяц «с» и месяц «по».
  ///
  /// Фильтр по дате ОБРАЩЕНИЯ, а не ответа: оператор мыслит периодом
  /// обращений, как и на портале. По умолчанию — текущий месяц.
  Future<_AnswersRange?> _pickAnswersRange() async {
    final now = DateTime.now();
    var from = DateTime(now.year, now.month, 1);
    var to = DateTime(now.year, now.month + 1, 0); // последний день месяца
    var onlyUnsent = false;

    Future<DateTime?> pickMonth(DateTime initial, String label) =>
        showDatePicker(
          context: context,
          initialDate: initial,
          firstDate: DateTime(2020),
          lastDate: DateTime(now.year + 2, 12, 31),
          helpText: label,
        );

    return showDialog<_AnswersRange>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) => AlertDialog(
          title: const Text('Ответы на обращения'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'За какой период выгрузить ответы? Период считается по '
                'дате обращения.',
                style: TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 12),
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                leading: const Icon(Icons.event, size: 20),
                title: const Text('С', style: TextStyle(fontSize: 13)),
                subtitle: Text(_dmy(from),
                    style: const TextStyle(fontWeight: FontWeight.bold)),
                onTap: () async {
                  final d = await pickMonth(from, 'Начало периода');
                  if (d != null) setDialog(() => from = d);
                },
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                leading: const Icon(Icons.event_available, size: 20),
                title: const Text('По', style: TextStyle(fontSize: 13)),
                subtitle: Text(_dmy(to),
                    style: const TextStyle(fontWeight: FontWeight.bold)),
                onTap: () async {
                  final d = await pickMonth(to, 'Конец периода');
                  if (d != null) setDialog(() => to = d);
                },
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: onlyUnsent,
                onChanged: (v) => setDialog(() => onlyUnsent = v ?? false),
                title: const Text('Только не выгруженные ранее',
                    style: TextStyle(fontSize: 13)),
                subtitle: const Text(
                    'чтобы не отправлять в портал повторно',
                    style: TextStyle(fontSize: 11)),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx)
                  .pop(_AnswersRange(from, to, onlyUnsent)),
              child: const Text('Выгрузить'),
            ),
          ],
        ),
      ),
    );
  }

  String _dmy(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}.'
      '${d.month.toString().padLeft(2, '0')}.${d.year}';

  /// Что делать с полями, которые уже заполнены в приложении.
  ///
  /// Возвращает `true` — только дополнять пустые, `false` — обновить
  /// всё из файла, `null` — оператор отменил загрузку.
  ///
  /// По умолчанию выбрано обновление: шаблон правят именно для того,
  /// чтобы массово поменять данные, и «дополнять пустые» в этом случае
  /// выглядело бы как будто загрузка ничего не сделала.
  /// [withBoilerHouse] — показать выбор котельной: он нужен шаблонам
  /// МКД и ЛС, которые могут создавать дома. Для ПД и квитирования
  /// домов не появляется, и поле было бы лишним.
  Future<_ImportOptions?> _askImportMode(
    String title, {
    bool withBoilerHouse = false,
    // Для обращений котельная ОБЯЗАТЕЛЬНА: у инцидента она обязательное
    // поле, а портал о котельных не знает. Без неё загружать некуда.
    bool boilerHouseRequired = false,
  }) async {
    var fillEmptyOnly = false;
    int? boilerHouseId;
    return showDialog<_ImportOptions>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) => AlertDialog(
          title: Text(title),
          content: SingleChildScrollView(
            child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (withBoilerHouse) ...[
                Text(
                  boilerHouseRequired
                      ? 'В какую котельную отнести обращения?'
                      : 'В какую котельную добавить дома из файла?',
                  style: const TextStyle(fontSize: 13),
                ),
                const SizedBox(height: 8),
                // Дом из файла, которого ещё нет в приложении, без
                // котельной не попадёт ни в её список, ни в выгрузку
                // для портала — поэтому выбор здесь, а не потом в
                // карточке каждого дома.
                Consumer(
                  builder: (ctx, ref2, _) {
                    final houses = ref2.watch(gisBoilerHousesProvider);
                    return houses.when(
                      loading: () => const Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: LinearProgressIndicator(),
                      ),
                      error: (e, _) => Text(
                        'Не удалось загрузить котельные: $e',
                        style: const TextStyle(
                            fontSize: 12, color: AppTheme.errorRed),
                      ),
                      data: (list) => DropdownButtonFormField<int?>(
                        initialValue: boilerHouseId,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Котельная',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        items: [
                          // Для обращений варианта «не привязывать» нет:
                          // инцидент без котельной создать нельзя.
                          if (!boilerHouseRequired)
                            const DropdownMenuItem<int?>(
                              value: null,
                              child: Text('Не привязывать',
                                  style: TextStyle(fontSize: 13)),
                            ),
                          for (final h in list)
                            DropdownMenuItem<int?>(
                              value: h.id,
                              child: Text(h.address,
                                  style: const TextStyle(fontSize: 13),
                                  overflow: TextOverflow.ellipsis),
                            ),
                        ],
                        onChanged: (v) => setDialog(() => boilerHouseId = v),
                      ),
                    );
                  },
                ),
                const SizedBox(height: 6),
                Text(
                  'Новый дом создаётся с координатами по умолчанию — '
                  'поправьте его место на карте.',
                  style: TextStyle(
                    fontSize: 11,
                    color: Theme.of(ctx).colorScheme.onSurface.withAlpha(140),
                  ),
                ),
                const Divider(height: 20),
              ],
              const Text(
                'Как поступить с полями, которые уже заполнены в приложении?',
                style: TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 8),
              RadioGroup<bool>(
                groupValue: fillEmptyOnly,
                onChanged: (v) => setDialog(() => fillEmptyOnly = v ?? false),
                child: const Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    RadioListTile<bool>(
                      contentPadding: EdgeInsets.zero,
                      value: false,
                      title: Text('Обновить все данные из файла'),
                      subtitle: Text(
                        'файл — источник истины: заполненные поля заменяются',
                        style: TextStyle(fontSize: 12),
                      ),
                    ),
                    RadioListTile<bool>(
                      contentPadding: EdgeInsets.zero,
                      value: true,
                      title: Text('Только дополнить пустые'),
                      subtitle: Text(
                        'введённое в приложении остаётся как есть',
                        style: TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Пустая ячейка в файле не очищает поле ни в одном режиме.',
                style: TextStyle(
                  fontSize: 11,
                  color: Theme.of(ctx).colorScheme.onSurface.withAlpha(140),
                ),
              ),
            ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: (boilerHouseRequired && boilerHouseId == null)
                  ? null
                  : () => Navigator.of(ctx)
                      .pop(_ImportOptions(fillEmptyOnly, boilerHouseId)),
              child: const Text('Загрузить'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showResult(String title, GisImportResult r) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              _stat('Создано', r.created, AppTheme.successGreen),
              _stat('Обновлено', r.updated, AppTheme.primaryBlue),
              if (r.skipped > 0)
                _stat('Пропущено', r.skipped, AppTheme.warningOrange),
              if (r.errorsTotal > 0)
                _stat('Ошибок', r.errorsTotal, AppTheme.errorRed),
              if (r.warnings.isNotEmpty) ...[
                const SizedBox(height: 12),
                const Text('Замечания:',
                    style: TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 4),
                ...r.warnings.take(20).map(
                      (w) => Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Text('• $w', style: const TextStyle(fontSize: 12)),
                      ),
                    ),
              ],
              if (r.errors.isNotEmpty) ...[
                const SizedBox(height: 12),
                const Text('Ошибки:',
                    style: TextStyle(
                        fontWeight: FontWeight.w600, color: AppTheme.errorRed)),
                const SizedBox(height: 4),
                ...r.errors.take(20).map(
                      (e) => Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Text('• $e', style: const TextStyle(fontSize: 12)),
                      ),
                    ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Закрыть')),
        ],
      ),
    );
  }

  Widget _stat(String label, int value, Color color) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(
          children: [
            Container(width: 8, height: 8,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
            const SizedBox(width: 8),
            Text('$label: ', style: const TextStyle(fontSize: 13)),
            Text('$value',
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          ],
        ),
      );

  /// Пояснение под заголовком карточки шаблона.
  String? _templateHint(String kind) {
    switch (kind) {
      case 'payments':
        return 'Шаг 1 квитирования: размещает в портале ваши оплаты. '
            'Загрузите готовый файл на портал — он создаст извещения о '
            'принятии к исполнению распоряжений.';
      case 'kvit':
        return 'Шаг 2: при выгрузке приложите выгрузку «Извещения о '
            'принятии к исполнению распоряжений без оферты» из портала — '
            'из неё берутся уникальные номера платежей, без них портал '
            'отклоняет файл целиком.';
      default:
        return null;
    }
  }

  /// Период для «Информации о внесении платы»: месяц или всё сразу.
  Future<_PeriodRange?> _pickPaymentsRange() async {
    return _pickMonthOrAll(
      title: 'Информация о внесении платы',
      explanation:
          'Этим файлом вы размещаете в ГИС ЖКХ собственные оплаты — '
          'кассовые и загруженные дампом. Портал создаст по ним '
          'извещения о принятии к исполнению распоряжений, без которых '
          'квитирование невозможно.',
      actionLabel: 'Выгрузить',
    );
  }

  /// Период и ОБЯЗАТЕЛЬНЫЙ файл извещений для квитирования.
  ///
  /// Портал опознаёт оплату только по извещению о принятии к исполнению
  /// распоряжения либо по номеру платежа, присвоенному при размещении
  /// платы. Номер, который присваивает касса, в ГИС не существует —
  /// поэтому файл выгрузки обязателен, иначе смысла в выгрузке нет.
  Future<_AcknowledgmentOptions?> _pickAcknowledgmentOptions() async {
    final now = DateTime.now();
    DateTime? from;
    DateTime? to;
    String? noticesFile;
    String? noticesName;

    return showDialog<_AcknowledgmentOptions>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) => AlertDialog(
          title: const Text('Выгрузка квитирования'),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Порядок такой:\n'
                    '1. выгрузите «Информация о внесении платы» и '
                    'загрузите её на портал;\n'
                    '2. выгрузите из портала «Извещения о принятии к '
                    'исполнению распоряжений без оферты»;\n'
                    '3. приложите эту выгрузку здесь — из неё возьмутся '
                    'уникальные номера платежей.',
                    style: TextStyle(fontSize: 13, height: 1.4),
                  ),
                  const SizedBox(height: 16),
                  const Text('Период оплат',
                      style: TextStyle(fontWeight: FontWeight.w600,
                          fontSize: 13)),
                  const SizedBox(height: 4),
                  Text(
                    from == null && to == null
                        ? 'За всё время'
                        : '${from == null ? '…' : _dmy(from!)} — '
                          '${to == null ? '…' : _dmy(to!)}',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  Row(
                    children: [
                      TextButton.icon(
                        icon: const Icon(Icons.event, size: 18),
                        label: const Text('Выбрать месяц'),
                        onPressed: () async {
                          final picked = await showDatePicker(
                            context: ctx,
                            initialDate: DateTime(now.year, now.month),
                            firstDate: DateTime(2020),
                            lastDate: DateTime(now.year + 2, 12, 31),
                            helpText: 'Месяц оплат',
                          );
                          if (picked != null) {
                            setDialog(() {
                              from = DateTime(picked.year, picked.month, 1);
                              to = DateTime(picked.year, picked.month + 1, 0);
                            });
                          }
                        },
                      ),
                      if (from != null || to != null)
                        TextButton(
                          onPressed: () => setDialog(() {
                            from = null;
                            to = null;
                          }),
                          child: const Text('За всё время'),
                        ),
                    ],
                  ),
                  const Divider(height: 24),
                  const Text('Выгрузка извещений из портала',
                      style: TextStyle(fontWeight: FontWeight.w600,
                          fontSize: 13)),
                  const SizedBox(height: 4),
                  Text(
                    noticesName ??
                        'Файл не выбран — без него портал отклонит файл '
                        'целиком',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: noticesName == null ? Colors.red.shade700 : null,
                      fontWeight: noticesName == null
                          ? FontWeight.w600 : FontWeight.normal,
                    ),
                  ),
                  const SizedBox(height: 6),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.attach_file, size: 18),
                    label: Text(noticesName == null
                        ? 'Выбрать файл извещений'
                        : 'Выбрать другой файл'),
                    onPressed: () async {
                      final picked = await FilePicker.pickFiles(
                        type: FileType.custom,
                        allowedExtensions: const ['xlsx', 'xlsm'],
                      );
                      final path = picked?.files.single.path;
                      if (path != null) {
                        setDialog(() {
                          noticesFile = path;
                          noticesName = picked!.files.single.name;
                        });
                      }
                    },
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: noticesFile == null
                  ? null
                  : () => Navigator.pop(
                        ctx,
                        _AcknowledgmentOptions(
                          from: from,
                          to: to,
                          noticesFile: noticesFile!,
                        ),
                      ),
              child: const Text('Выгрузить'),
            ),
          ],
        ),
      ),
    );
  }

  /// Общий диалог «месяц или всё время» для выгрузок без своих правил.
  Future<_PeriodRange?> _pickMonthOrAll({
    required String title,
    required String explanation,
    required String actionLabel,
  }) async {
    final now = DateTime.now();
    DateTime? from;
    DateTime? to;

    return showDialog<_PeriodRange>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) => AlertDialog(
          title: Text(title),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(explanation,
                    style: const TextStyle(fontSize: 13, height: 1.4)),
                const SizedBox(height: 16),
                Text(
                  from == null && to == null
                      ? 'За всё время'
                      : '${_dmy(from!)} — ${_dmy(to!)}',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                Row(
                  children: [
                    TextButton.icon(
                      icon: const Icon(Icons.event, size: 18),
                      label: const Text('Выбрать месяц'),
                      onPressed: () async {
                        final picked = await showDatePicker(
                          context: ctx,
                          initialDate: DateTime(now.year, now.month),
                          firstDate: DateTime(2020),
                          lastDate: DateTime(now.year + 2, 12, 31),
                          helpText: 'Месяц оплат',
                        );
                        if (picked != null) {
                          setDialog(() {
                            from = DateTime(picked.year, picked.month, 1);
                            to = DateTime(picked.year, picked.month + 1, 0);
                          });
                        }
                      },
                    ),
                    if (from != null)
                      TextButton(
                        onPressed: () => setDialog(() {
                          from = null;
                          to = null;
                        }),
                        child: const Text('За всё время'),
                      ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () =>
                  Navigator.pop(ctx, _PeriodRange(from: from, to: to)),
              child: Text(actionLabel),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pickPeriod() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _pdPeriod ?? DateTime(now.year, now.month),
      firstDate: DateTime(2020),
      lastDate: DateTime(now.year + 2, 12),
      helpText: 'Расчётный период платёжных документов',
    );
    if (picked != null) {
      setState(() => _pdPeriod = DateTime(picked.year, picked.month));
    }
  }

  void _toast(String text, Color color) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(text),
        backgroundColor: color,
        duration: const Duration(seconds: 4),
      ),
    );
  }

  String _errorText(Object e) {
    if (e is DioException) {
      var data = e.response?.data;
      // Выгрузки идут с ResponseType.bytes — тело ошибки приходит байтами.
      // Без разбора пользователь видел только «status code of 400».
      if (data is List<int>) {
        try {
          data = jsonDecode(utf8.decode(data));
        } catch (_) {
          data = null;
        }
      } else if (data is String) {
        try {
          data = jsonDecode(data);
        } catch (_) {}
      }
      final detail = data is Map ? data['detail']?.toString() : null;
      if (detail != null && detail.startsWith('permission_denied')) {
        return 'Нет прав на обмен данными с ГИС';
      }
      if (e.response?.statusCode == 503) {
        return detail ?? 'Шаблоны ГИС не установлены на сервере';
      }
      return detail ?? e.message ?? 'Ошибка сети';
    }
    return e.toString();
  }

  // ─────────────────────────── интерфейс ───────────────────────────

  @override
  Widget build(BuildContext context) {
    final templates = ref.watch(gisTemplatesProvider);
    final perms = ref.watch(permissionStateProvider);
    final canExport = perms.hasPermission(PermissionKey.dataExport);
    final canImport = perms.hasPermission(PermissionKey.dataImport);

    return Scaffold(
      appBar: AppBar(
        title: const Text('ГИС ЖКХ'),
        actions: [
          // Справочник исполнителей: от кого уходят ответы на обращения.
          IconButton(
            icon: const Icon(Icons.people_outline),
            tooltip: 'Исполнители ГИС ЖКХ',
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(
                  builder: (_) => const GisExecutorsScreen()),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _busy ? null : () => ref.invalidate(gisTemplatesProvider),
          ),
        ],
      ),
      body: templates.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.cloud_off, size: 44, color: AppTheme.errorRed),
                const SizedBox(height: 12),
                Text(_errorText(e), textAlign: TextAlign.center),
                const SizedBox(height: 16),
                OutlinedButton(
                  onPressed: () => ref.invalidate(gisTemplatesProvider),
                  child: const Text('Повторить'),
                ),
              ],
            ),
          ),
        ),
        data: (list) => ListView(
          padding: const EdgeInsets.all(16),
          children: [
            _intro(),
            const SizedBox(height: 16),
            // Справочник исполнителей — заметной карточкой, а не только
            // иконкой в заголовке: его заполняют ДО первого ответа на
            // обращение, и в иконке его просто не находят.
            _executorsEntry(),
            const SizedBox(height: 12),
            // Перенос из выгрузок личного кабинета — рядом с шаблонами,
            // но отдельной карточкой: это не шаблон портала, а
            // заполнение приложения тем, что в портале уже есть.
            if (canImport) ...[
              _transferEntry(),
              const SizedBox(height: 12),
              // Сведения о внесённой плате: без них квитирование уходит
              // с «квитирование возможно? = Нет» — портал опознаёт
              // платёж только по идентификатору извещения или по
              // номеру платежа, присвоенному при его размещении.
              _noticesEntry(),
              const SizedBox(height: 16),
            ],
            for (final t in list)
              _TemplateCard(
                info: t,
                busyKind: _busyKind,
                canExport: canExport,
                canImport: canImport,
                // «Информация о внесении платы» едет только В портал:
                // обратно её не загружают, оттуда приходит выгрузка
                // извещений (её просит сама выгрузка квитирования).
                importable: t.kind != 'payments',
                hint: _templateHint(t.kind),
                period: t.kind == 'pd' ? _pdPeriod : null,
                onPickPeriod: t.kind == 'pd' ? _pickPeriod : null,
                onClearPeriod: t.kind == 'pd' && _pdPeriod != null
                    ? () => setState(() => _pdPeriod = null)
                    : null,
                onExport: () => _export(t.kind, t.title),
                onImport: () => _import(t.kind, t.title),
                onBlank: () => _downloadBlank(t.kind, t.title),
              ),
            // Перечень работ и услуг: шаблон собирается из данных домов,
            // а не из /gis/templates, поэтому отдельной карточкой.
            if (canExport) ...[
              const SizedBox(height: 12),
              _worksExportEntry(),
              const SizedBox(height: 12),
              _workPlansExportEntry(),
              const SizedBox(height: 12),
              _workReportsExportEntry(),
            ],
          ],
        ),
      ),
    );
  }

  /// Сводка заполненности перечней работ по домам (GET /house-works/summary).
  Future<void> _showWorksSummary() async {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SizedBox(
        height: MediaQuery.of(ctx).size.height * 0.72,
        child: FutureBuilder<Response>(
          future: ref.read(dioProvider).get('/house-works/summary'),
          builder: (ctx, snap) {
            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 8, 8),
                  child: Row(
                    children: [
                      const Icon(Icons.checklist, color: Colors.deepPurple),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          'Сводка перечней работ по домам',
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: snap.connectionState == ConnectionState.waiting
                      ? const Center(child: CircularProgressIndicator())
                      : snap.hasError
                          ? Center(child: Text('Ошибка: ${snap.error}'))
                          : Builder(builder: (_) {
                              final data = snap.data?.data as Map<String, dynamic>? ?? {};
                              final items = (data['items'] as List? ?? [])
                                  .cast<Map<String, dynamic>>();
                              if (items.isEmpty) {
                                return const Center(
                                  child: Text('Перечни работ пока не заполнены ни у одного дома',
                                      style: TextStyle(color: Colors.grey)),
                                );
                              }
                              return ListView.separated(
                                padding: const EdgeInsets.all(12),
                                itemCount: items.length,
                                separatorBuilder: (_, _) => const Divider(height: 1),
                                itemBuilder: (_, i) {
                                  final h = items[i];
                                  final hasFias = h['has_fias'] == true;
                                  final worksCount = h['works'] ?? 0;
                                  return ListTile(
                                    dense: true,
                                    leading: Icon(
                                      hasFias ? Icons.verified : Icons.warning_amber,
                                      color: hasFias ? Colors.green : Colors.orange,
                                      size: 20,
                                    ),
                                    title: Text(h['name']?.toString() ?? 'Дом #${h['location_id']}'),
                                    subtitle: Text(
                                      hasFias ? 'ФИАС заполнен' : 'Нет GUID ФИАС',
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: hasFias ? Colors.green : Colors.orange,
                                      ),
                                    ),
                                    trailing: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                      decoration: BoxDecoration(
                                        color: Colors.deepPurple.withAlpha(25),
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Text(
                                        '$worksCount работ',
                                        style: const TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                          color: Colors.deepPurple,
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              );
                            }),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _worksExportEntry() {
    final isBusy = _busyKind == 'export_works';
    final isUploading = _busyKind == 'upload_works_templates';
    final cs = Theme.of(context).colorScheme;
    final service = ref.read(gisServiceProvider);
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.deepPurple.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(Icons.checklist, size: 24, color: Colors.deepPurple),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Перечень работ и услуг',
                          style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600,
                              color: cs.onSurface)),
                      const SizedBox(height: 2),
                      Text('Экспорт перечня работ по всем домам',
                          style: TextStyle(fontSize: 12,
                              color: cs.onSurface.withAlpha(150))),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  icon: const Icon(Icons.summarize_outlined, color: Colors.deepPurple),
                  tooltip: 'Сводка по домам',
                  onPressed: _showWorksSummary,
                ),
                isBusy
                    ? const SizedBox(
                        width: 36, height: 36,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : IconButton(
                        icon: const Icon(Icons.file_download_outlined),
                        tooltip: 'Выгрузить',
                        onPressed: _busy
                            ? null
                            : () => _export('works', 'Перечень работ и услуг'),
                      ),
              ],
            ),
            const SizedBox(height: 8),
            // Кнопка загрузки пустых шаблонов с портала.
            SizedBox(
              width: double.infinity,
              child: isUploading
                  ? const Center(
                      child: Padding(
                        padding: EdgeInsets.all(8),
                        child: SizedBox(
                            width: 24, height: 24,
                            child: CircularProgressIndicator(strokeWidth: 2)),
                      ))
                  : OutlinedButton.icon(
                      onPressed: _busy ? null : _uploadWorksTemplates,
                      icon: const Icon(Icons.upload_file, size: 18),
                      label: const Text('Загрузить шаблоны с портала'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.deepPurple,
                        side: BorderSide(color: Colors.deepPurple.withAlpha(80)),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10)),
                      ),
                    ),
            ),
            // Список привязанных шаблонов перечня работ
            FutureBuilder<Map<String, dynamic>>(
              future: service.worksTemplatesStatus(),
              builder: (ctx, snap) {
                if (snap.connectionState != ConnectionState.done) {
                  return const SizedBox.shrink();
                }
                if (snap.hasError || snap.data == null) {
                  return const SizedBox.shrink();
                }
                final templates =
                    (snap.data!['templates'] as List? ?? const [])
                        .map((e) => (e as Map).cast<String, dynamic>())
                        .toList();
                if (templates.isEmpty) return const SizedBox.shrink();
                final bound =
                    templates.where((t) => t['location_id'] != null).toList();
                final unbound =
                    templates.where((t) => t['location_id'] == null).toList();
                return Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Шаблонов: ${templates.length} '
                        '(привязано: ${bound.length})',
                        style: TextStyle(
                            fontSize: 12,
                            color: cs.onSurface.withAlpha(150)),
                      ),
                      if (bound.isNotEmpty)
                        for (final t in bound)
                          Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: Row(
                              children: [
                                const Icon(Icons.check_circle,
                                    size: 14, color: Colors.green),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    '${t['house_name']}',
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                ),
                                InkWell(
                                  onTap: _busy
                                      ? null
                                      : () => _deleteWorksTemplate(
                                          t['house_guid'] ?? ''),
                                  child: const Icon(Icons.close,
                                      size: 16, color: Colors.grey),
                                ),
                              ],
                            ),
                          ),
                      if (unbound.isNotEmpty)
                        for (final t in unbound)
                          Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: Row(
                              children: [
                                const Icon(Icons.warning_amber,
                                    size: 14, color: Colors.orange),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    '${t['file']} — не привязан',
                                    style: const TextStyle(
                                        fontSize: 12, color: Colors.orange),
                                  ),
                                ),
                                TextButton(
                                  onPressed: _busy
                                      ? null
                                      : () => _bindWorksTemplate(
                                          t['house_guid'] ?? '', t['file'] ?? ''),
                                  child: const Text('Привязать',
                                      style: TextStyle(fontSize: 11)),
                                ),
                                InkWell(
                                  onTap: _busy
                                      ? null
                                      : () => _deleteWorksTemplate(
                                          t['house_guid'] ?? ''),
                                  child: const Icon(Icons.close,
                                      size: 16, color: Colors.grey),
                                ),
                              ],
                            ),
                          ),
                    ],
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _bindWorksTemplate(String houseGuid, String fileName) async {
    final house = await _pickTemplateHouse(fileName);
    if (house == null) return;
    setState(() => _busyKind = 'upload_works_templates');
    try {
      final service = ref.read(gisServiceProvider);
      await service.bindWorksTemplate(houseGuid, house['id'] as int);
      _toast('Привязано к ${house['name']}', Colors.green);
      setState(() {}); // пересборка FutureBuilder
    } catch (e) {
      _toast(_errorText(e), AppTheme.errorRed);
    } finally {
      if (mounted) setState(() => _busyKind = null);
    }
  }

  Widget _workPlansExportEntry() {
    final isBusy = _busyKind == 'export_work_plans';
    final isUploading = _busyKind == 'upload_plan_templates';
    final cs = Theme.of(context).colorScheme;
    final service = ref.read(gisServiceProvider);
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.indigo.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(Icons.calendar_month,
                      size: 24, color: Colors.indigo),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('План работ и услуг',
                          style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: cs.onSurface)),
                      const SizedBox(height: 2),
                      Text('Экспорт плана работ по домам',
                          style: TextStyle(
                              fontSize: 12,
                              color: cs.onSurface.withAlpha(150))),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                isBusy
                    ? const SizedBox(
                        width: 36,
                        height: 36,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : IconButton(
                        icon: const Icon(Icons.file_download_outlined),
                        tooltip: 'Выгрузить',
                        onPressed: _busy
                            ? null
                            : () =>
                                _export('work_plans', 'План работ и услуг'),
                      ),
              ],
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: isUploading
                  ? const Center(
                      child: Padding(
                        padding: EdgeInsets.all(8),
                        child: SizedBox(
                            width: 24,
                            height: 24,
                            child:
                                CircularProgressIndicator(strokeWidth: 2)),
                      ))
                  : OutlinedButton.icon(
                      onPressed: _busy ? null : _uploadPlanTemplates,
                      icon: const Icon(Icons.upload_file, size: 18),
                      label:
                          const Text('Загрузить шаблоны с портала'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.indigo,
                        side: BorderSide(
                            color: Colors.indigo.withAlpha(80)),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10)),
                      ),
                    ),
            ),
            // Список привязанных шаблонов
            FutureBuilder<Map<String, dynamic>>(
              future: service.planTemplatesStatus(),
              builder: (ctx, snap) {
                if (snap.connectionState != ConnectionState.done) {
                  return const SizedBox.shrink();
                }
                if (snap.hasError || snap.data == null) {
                  return const SizedBox.shrink();
                }
                final templates =
                    (snap.data!['templates'] as List? ?? const [])
                        .map((e) => (e as Map).cast<String, dynamic>())
                        .toList();
                if (templates.isEmpty) return const SizedBox.shrink();
                final bound =
                    templates.where((t) => t['location_id'] != null).toList();
                final unbound =
                    templates.where((t) => t['location_id'] == null).toList();
                return Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Шаблонов: ${templates.length} '
                        '(привязано: ${bound.length})',
                        style: TextStyle(
                            fontSize: 12,
                            color: cs.onSurface.withAlpha(150)),
                      ),
                      if (bound.isNotEmpty)
                        for (final t in bound)
                          Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: Row(
                              children: [
                                const Icon(Icons.check_circle,
                                    size: 14, color: Colors.green),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    '${t['house_name']} (${t['year'] ?? ''})',
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                ),
                                InkWell(
                                  onTap: _busy
                                      ? null
                                      : () => _deletePlanTemplate(
                                          t['work_list_guid'] ?? ''),
                                  child: const Icon(Icons.close,
                                      size: 16, color: Colors.grey),
                                ),
                              ],
                            ),
                          ),
                      if (unbound.isNotEmpty)
                        for (final t in unbound)
                          Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: Row(
                              children: [
                                const Icon(Icons.warning_amber,
                                    size: 14, color: Colors.orange),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    '${t['file']} — не привязан',
                                    style: const TextStyle(
                                        fontSize: 12, color: Colors.orange),
                                  ),
                                ),
                                TextButton(
                                  onPressed: _busy
                                      ? null
                                      : () => _bindPlanTemplate(
                                          t['work_list_guid'] ?? '', t['file'] ?? ''),
                                  child: const Text('Привязать',
                                      style: TextStyle(fontSize: 11)),
                                ),
                                InkWell(
                                  onTap: _busy
                                      ? null
                                      : () => _deletePlanTemplate(
                                          t['work_list_guid'] ?? ''),
                                  child: const Icon(Icons.close,
                                      size: 16, color: Colors.grey),
                                ),
                              ],
                            ),
                          ),
                    ],
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _bindPlanTemplate(String workListGuid, String fileName) async {
    final house = await _pickPlanTemplateHouse(fileName);
    if (house == null) return;
    setState(() => _busyKind = 'upload_plan_templates');
    try {
      final service = ref.read(gisServiceProvider);
      await service.bindPlanTemplate(workListGuid, house['id'] as int);
      _toast('Привязано к ${house['name']}', Colors.green);
      setState(() {});
    } catch (e) {
      _toast(_errorText(e), AppTheme.errorRed);
    } finally {
      if (mounted) setState(() => _busyKind = null);
    }
  }

  Future<void> _deleteWorksTemplate(String houseGuid) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Удалить шаблон?'),
        content: const Text('Шаблон перечня работ будет удалён.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Отмена')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Удалить',
                  style: TextStyle(color: Colors.red))),
        ],
      ),
    );
    if (confirm != true) return;
    try {
      final service = ref.read(gisServiceProvider);
      await service.deleteWorksTemplate(houseGuid);
      _toast('Шаблон удалён', Colors.green);
      setState(() {});
    } catch (e) {
      _toast(_errorText(e), AppTheme.errorRed);
    }
  }

  Future<void> _deletePlanTemplate(String workListGuid) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Удалить шаблон?'),
        content: const Text('Шаблон плана работ будет удалён.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Отмена')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Удалить',
                  style: TextStyle(color: Colors.red))),
        ],
      ),
    );
    if (confirm != true) return;
    try {
      final service = ref.read(gisServiceProvider);
      await service.deletePlanTemplate(workListGuid);
      _toast('Шаблон удалён', Colors.green);
      setState(() {});
    } catch (e) {
      _toast(_errorText(e), AppTheme.errorRed);
    }
  }

  Future<void> _uploadPlanTemplates() async {
    final result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['xlsx', 'zip'],
      allowMultiple: true,
      dialogTitle: 'Выберите шаблоны плана (.xlsx) или архив (.zip)',
    );
    if (result == null || result.files.isEmpty) return;
    final paths = result.files
        .where((f) => f.path != null)
        .map((f) => f.path!)
        .toList();
    if (paths.isEmpty) return;

    setState(() => _busyKind = 'upload_plan_templates');
    try {
      final service = ref.read(gisServiceProvider);
      final data = await service.uploadPlanTemplates(paths);
      final total = data['total'] as int? ?? 0;
      final parsed = (data['parsed'] as List? ?? const [])
          .map((e) => (e as Map).cast<String, dynamic>())
          .toList();
      final errors = (data['errors'] as List? ?? const [])
          .map((e) => (e as Map).cast<String, dynamic>())
          .toList();
      // Разделяем на привязанные и непривязанные
      final matched = parsed.where((p) => p['location_id'] != null).toList();
      final notFound = parsed.where((p) => p['location_id'] == null).toList();

      if (!mounted) return;
      await showDialog(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setLocal) {
            final boundNow = matched.length;
            return AlertDialog(
              title: const Text('Загрузка шаблонов плана'),
              content: SizedBox(
                width: 520,
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('Загружено: ${parsed.length} из $total'),
                      if (errors.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text('Ошибки: ${errors.length}',
                            style: const TextStyle(color: Colors.red)),
                        for (final e in errors)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text('• ${e['file']}: ${e['error']}',
                                style: const TextStyle(
                                    fontSize: 12, color: Colors.red)),
                          ),
                      ],
                      const SizedBox(height: 4),
                      Text('Привязано к домам: $boundNow из ${parsed.length}'),
                      if (matched.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        const Text('Привязаны:',
                            style: TextStyle(fontWeight: FontWeight.w600)),
                        for (final m in matched)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                                '• ${m['house_name'] ?? '?'} (${m['file']})'),
                          ),
                      ],
                      if (notFound.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        const Text(
                          'Дом не определён — укажите вручную:',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                        for (final nf in List.of(notFound))
                          ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: Text('${nf['file']}',
                                style: const TextStyle(fontSize: 13)),
                            subtitle: Text(
                                'workListGuid: ${nf['work_list_guid'] ?? nf['house_guid'] ?? '—'}',
                                style: const TextStyle(fontSize: 11)),
                            trailing: TextButton(
                              child: const Text('Привязать'),
                              onPressed: () async {
                                final house = await _pickPlanTemplateHouse(
                                    '${nf['file']}');
                                if (house == null) return;
                                try {
                                  final guid = '${nf['work_list_guid'] ?? nf['house_guid'] ?? ''}';
                                  final r = await service.bindPlanTemplate(
                                      guid, house['id'] as int);
                                  setLocal(() {
                                    notFound.remove(nf);
                                    matched.add({
                                      ...nf,
                                      'location_id': house['id'],
                                      'house_name':
                                          r['house_name'] ?? house['name'],
                                    });
                                  });
                                } catch (e) {
                                  _toast(_errorText(e), AppTheme.errorRed);
                                }
                              },
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('OK')),
              ],
            );
          },
        ),
      );
    } catch (e) {
      _toast(_errorText(e), AppTheme.errorRed);
    } finally {
      if (mounted) setState(() => _busyKind = null);
    }
  }

  /// Выбор дома для привязки шаблона плана работ.
  Future<Map<String, dynamic>?> _pickPlanTemplateHouse(String fileName) {
    final service = ref.read(gisServiceProvider);
    final controller = TextEditingController();
    Future<List<Map<String, dynamic>>> future = service.searchPlanHouses('');
    return showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text('Дом для «$fileName»',
              style: const TextStyle(fontSize: 16)),
          content: SizedBox(
            width: 480,
            height: 420,
            child: Column(
              children: [
                TextField(
                  controller: controller,
                  autofocus: true,
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search),
                    hintText: 'Улица, номер дома',
                  ),
                  onChanged: (v) => setLocal(() {
                    future = service.searchPlanHouses(v.trim());
                  }),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: FutureBuilder<List<Map<String, dynamic>>>(
                    future: future,
                    builder: (ctx, snap) {
                      if (snap.connectionState != ConnectionState.done) {
                        return const Center(
                            child: CircularProgressIndicator(strokeWidth: 2));
                      }
                      if (snap.hasError) {
                        return Center(child: Text(_errorText(snap.error!)));
                      }
                      final items = snap.data ?? const [];
                      if (items.isEmpty) {
                        return const Center(child: Text('Ничего не найдено'));
                      }
                      return ListView.builder(
                        itemCount: items.length,
                        itemBuilder: (ctx, i) => ListTile(
                          dense: true,
                          title: Text('${items[i]['name']}'),
                          onTap: () => Navigator.pop(ctx, items[i]),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Отмена')),
          ],
        ),
      ),
    );
  }

  // ───────── Фиксация работ и услуг (PFRCOMP_v2) ─────────

  Widget _workReportsExportEntry() {
    final isBusy = _busyKind == 'export_work_reports';
    final isUploading = _busyKind == 'upload_report_templates';
    final cs = Theme.of(context).colorScheme;
    final service = ref.read(gisServiceProvider);
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.teal.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(Icons.assignment_turned_in,
                      size: 24, color: Colors.teal),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Фиксация работ и услуг',
                          style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: cs.onSurface)),
                      const SizedBox(height: 2),
                      Text('Экспорт отчёта о работах по домам',
                          style: TextStyle(
                              fontSize: 12,
                              color: cs.onSurface.withAlpha(150))),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                isBusy
                    ? const SizedBox(
                        width: 36,
                        height: 36,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : IconButton(
                        icon: const Icon(Icons.file_download_outlined),
                        tooltip: 'Выгрузить',
                        onPressed: _busy
                            ? null
                            : () =>
                                _export('work_reports', 'Фиксация работ и услуг'),
                      ),
              ],
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: isUploading
                  ? const Center(
                      child: Padding(
                        padding: EdgeInsets.all(8),
                        child: SizedBox(
                            width: 24,
                            height: 24,
                            child:
                                CircularProgressIndicator(strokeWidth: 2)),
                      ))
                  : OutlinedButton.icon(
                      onPressed: _busy ? null : _uploadReportTemplates,
                      icon: const Icon(Icons.upload_file, size: 18),
                      label:
                          const Text('Загрузить шаблоны с портала'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.teal,
                        side: BorderSide(
                            color: Colors.teal.withAlpha(80)),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10)),
                      ),
                    ),
            ),
            // Список привязанных шаблонов
            FutureBuilder<Map<String, dynamic>>(
              future: service.reportTemplatesStatus(),
              builder: (ctx, snap) {
                if (snap.connectionState != ConnectionState.done) {
                  return const SizedBox.shrink();
                }
                if (snap.hasError || snap.data == null) {
                  return const SizedBox.shrink();
                }
                final templates =
                    (snap.data!['templates'] as List? ?? const [])
                        .map((e) => (e as Map).cast<String, dynamic>())
                        .toList();
                if (templates.isEmpty) return const SizedBox.shrink();
                final bound =
                    templates.where((t) => t['location_id'] != null).toList();
                final unbound =
                    templates.where((t) => t['location_id'] == null).toList();
                return Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Шаблонов: ${templates.length} '
                        '(привязано: ${bound.length})',
                        style: TextStyle(
                            fontSize: 12,
                            color: cs.onSurface.withAlpha(150)),
                      ),
                      if (bound.isNotEmpty)
                        for (final t in bound)
                          Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: Row(
                              children: [
                                const Icon(Icons.check_circle,
                                    size: 14, color: Colors.green),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    '${t['house_name']} (${t['period_label'] ?? ''})',
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                ),
                                InkWell(
                                  onTap: _busy
                                      ? null
                                      : () => _deleteReportTemplate(
                                          t['reporting_period_guid'] ?? ''),
                                  child: const Icon(Icons.close,
                                      size: 16, color: Colors.grey),
                                ),
                              ],
                            ),
                          ),
                      if (unbound.isNotEmpty)
                        for (final t in unbound)
                          Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: Row(
                              children: [
                                const Icon(Icons.warning_amber,
                                    size: 14, color: Colors.orange),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    '${t['file']} — не привязан',
                                    style: const TextStyle(
                                        fontSize: 12, color: Colors.orange),
                                  ),
                                ),
                                TextButton(
                                  onPressed: _busy
                                      ? null
                                      : () => _bindReportTemplate(
                                          t['reporting_period_guid'] ?? '', t['file'] ?? ''),
                                  child: const Text('Привязать',
                                      style: TextStyle(fontSize: 11)),
                                ),
                                InkWell(
                                  onTap: _busy
                                      ? null
                                      : () => _deleteReportTemplate(
                                          t['reporting_period_guid'] ?? ''),
                                  child: const Icon(Icons.close,
                                      size: 16, color: Colors.grey),
                                ),
                              ],
                            ),
                          ),
                    ],
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _bindReportTemplate(String reportingPeriodGuid, String fileName) async {
    final house = await _pickReportTemplateHouse(fileName);
    if (house == null) return;
    setState(() => _busyKind = 'upload_report_templates');
    try {
      final service = ref.read(gisServiceProvider);
      await service.bindReportTemplate(reportingPeriodGuid, house['id'] as int);
      _toast('Привязано к ${house['name']}', Colors.green);
      setState(() {});
    } catch (e) {
      _toast(_errorText(e), AppTheme.errorRed);
    } finally {
      if (mounted) setState(() => _busyKind = null);
    }
  }

  Future<void> _deleteReportTemplate(String reportingPeriodGuid) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Удалить шаблон?'),
        content: const Text('Шаблон фиксации работ будет удалён.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Отмена')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Удалить',
                  style: TextStyle(color: Colors.red))),
        ],
      ),
    );
    if (confirm != true) return;
    try {
      final service = ref.read(gisServiceProvider);
      await service.deleteReportTemplate(reportingPeriodGuid);
      _toast('Шаблон удалён', Colors.green);
      setState(() {});
    } catch (e) {
      _toast(_errorText(e), AppTheme.errorRed);
    }
  }

  Future<void> _uploadReportTemplates() async {
    final result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['xlsx', 'zip'],
      allowMultiple: true,
      dialogTitle: 'Выберите шаблоны фиксации (.xlsx) или архив (.zip)',
    );
    if (result == null || result.files.isEmpty) return;
    final paths = result.files
        .where((f) => f.path != null)
        .map((f) => f.path!)
        .toList();
    if (paths.isEmpty) return;

    setState(() => _busyKind = 'upload_report_templates');
    try {
      final service = ref.read(gisServiceProvider);
      final data = await service.uploadReportTemplates(paths);
      final total = data['total'] as int? ?? 0;
      final parsed = (data['parsed'] as List? ?? const [])
          .map((e) => (e as Map).cast<String, dynamic>())
          .toList();
      final errors = (data['errors'] as List? ?? const [])
          .map((e) => (e as Map).cast<String, dynamic>())
          .toList();
      final matched = parsed.where((p) => p['location_id'] != null).toList();
      final notFound = parsed.where((p) => p['location_id'] == null).toList();

      if (!mounted) return;
      await showDialog(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setLocal) {
            final boundNow = matched.length;
            return AlertDialog(
              title: const Text('Загрузка шаблонов фиксации'),
              content: SizedBox(
                width: 520,
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('Загружено: ${parsed.length} из $total'),
                      if (errors.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text('Ошибки: ${errors.length}',
                            style: const TextStyle(color: Colors.red)),
                        for (final e in errors)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text('• ${e['file']}: ${e['error']}',
                                style: const TextStyle(
                                    fontSize: 12, color: Colors.red)),
                          ),
                      ],
                      const SizedBox(height: 4),
                      Text('Привязано к домам: $boundNow из ${parsed.length}'),
                      if (matched.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        const Text('Привязаны:',
                            style: TextStyle(fontWeight: FontWeight.w600)),
                        for (final m in matched)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                                '• ${m['house_name'] ?? '?'} (${m['file']})'),
                          ),
                      ],
                      if (notFound.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        const Text(
                          'Дом не определён — укажите вручную:',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                        for (final nf in List.of(notFound))
                          ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: Text('${nf['file']}',
                                style: const TextStyle(fontSize: 13)),
                            subtitle: Text(
                                'Период: ${nf['period_label'] ?? '—'}',
                                style: const TextStyle(fontSize: 11)),
                            trailing: TextButton(
                              child: const Text('Привязать'),
                              onPressed: () async {
                                final house = await _pickReportTemplateHouse(
                                    '${nf['file']}');
                                if (house == null) return;
                                try {
                                  final guid = '${nf['reporting_period_guid'] ?? ''}';
                                  final r = await service.bindReportTemplate(
                                      guid, house['id'] as int);
                                  setLocal(() {
                                    notFound.remove(nf);
                                    matched.add({
                                      ...nf,
                                      'location_id': house['id'],
                                      'house_name':
                                          r['house_name'] ?? house['name'],
                                    });
                                  });
                                } catch (e) {
                                  _toast(_errorText(e), AppTheme.errorRed);
                                }
                              },
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('OK')),
              ],
            );
          },
        ),
      );
    } catch (e) {
      _toast(_errorText(e), AppTheme.errorRed);
    } finally {
      if (mounted) setState(() => _busyKind = null);
    }
  }

  Future<Map<String, dynamic>?> _pickReportTemplateHouse(String fileName) {
    final service = ref.read(gisServiceProvider);
    final controller = TextEditingController();
    Future<List<Map<String, dynamic>>> future = service.searchReportHouses('');
    return showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text('Дом для «$fileName»',
              style: const TextStyle(fontSize: 16)),
          content: SizedBox(
            width: 480,
            height: 420,
            child: Column(
              children: [
                TextField(
                  controller: controller,
                  autofocus: true,
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search),
                    hintText: 'Улица, номер дома',
                  ),
                  onChanged: (v) => setLocal(() {
                    future = service.searchReportHouses(v.trim());
                  }),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: FutureBuilder<List<Map<String, dynamic>>>(
                    future: future,
                    builder: (ctx, snap) {
                      if (snap.connectionState != ConnectionState.done) {
                        return const Center(
                            child: CircularProgressIndicator(strokeWidth: 2));
                      }
                      if (snap.hasError) {
                        return Center(child: Text(_errorText(snap.error!)));
                      }
                      final items = snap.data ?? const [];
                      if (items.isEmpty) {
                        return const Center(child: Text('Ничего не найдено'));
                      }
                      return ListView.builder(
                        itemCount: items.length,
                        itemBuilder: (ctx, i) => ListTile(
                          dense: true,
                          title: Text('${items[i]['name']}'),
                          onTap: () => Navigator.pop(ctx, items[i]),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Отмена')),
          ],
        ),
      ),
    );
  }

  Future<void> _uploadWorksTemplates() async {
    final result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['xlsx', 'zip'],
      allowMultiple: true,
      dialogTitle: 'Выберите шаблоны (.xlsx) или архив (.zip)',
    );
    if (result == null || result.files.isEmpty) return;
    final paths = result.files
        .where((f) => f.path != null)
        .map((f) => f.path!)
        .toList();
    if (paths.isEmpty) return;

    setState(() => _busyKind = 'upload_works_templates');
    try {
      final service = ref.read(gisServiceProvider);
      final data = await service.uploadWorksTemplates(paths);
      final saved = data['saved'] as int? ?? 0;
      final total = data['total'] as int? ?? 0;
      final notFound = (data['not_found'] as List? ?? const [])
          .map((e) => (e as Map).cast<String, dynamic>())
          .toList();
      final noGuid = (data['no_guid'] as List?)?.length ?? 0;
      final matched = (data['matched'] as List? ?? const [])
          .map((e) => (e as Map).cast<String, dynamic>())
          .toList();

      if (!mounted) return;
      await showDialog(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setLocal) {
            final boundNow = matched.length;
            return AlertDialog(
              title: const Text('Загрузка шаблонов'),
              content: SizedBox(
                width: 520,
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('Привязано к домам: $boundNow из $total'
                          '${saved != boundNow ? '' : ''}'),
                      if (noGuid > 0) Text('Без houseGuid: $noGuid'),
                      if (matched.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        const Text('Привязаны:',
                            style: TextStyle(fontWeight: FontWeight.w600)),
                        for (final m in matched)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text('• ${m['house_name']}'),
                          ),
                      ],
                      if (notFound.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        const Text(
                          'Дом не найден в вашей организации — укажите вручную:',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                        for (final nf in List.of(notFound))
                          ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: Text('${nf['file']}',
                                style: const TextStyle(fontSize: 13)),
                            subtitle: Text('houseGuid: ${nf['house_guid']}',
                                style: const TextStyle(fontSize: 11)),
                            trailing: TextButton(
                              child: const Text('Привязать'),
                              onPressed: () async {
                                final house = await _pickTemplateHouse(
                                    '${nf['file']}');
                                if (house == null) return;
                                try {
                                  final r = await service.bindWorksTemplate(
                                      '${nf['house_guid']}',
                                      house['id'] as int);
                                  setLocal(() {
                                    notFound.remove(nf);
                                    matched.add({
                                      ...nf,
                                      'location_id': house['id'],
                                      'house_name':
                                          r['house_name'] ?? house['name'],
                                    });
                                  });
                                } catch (e) {
                                  _toast(_errorText(e), AppTheme.errorRed);
                                }
                              },
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('OK')),
              ],
            );
          },
        ),
      );
    } catch (e) {
      _toast(_errorText(e), AppTheme.errorRed);
    } finally {
      if (mounted) setState(() => _busyKind = null);
    }
  }

  /// Выбор дома своей организации для привязки шаблона.
  Future<Map<String, dynamic>?> _pickTemplateHouse(String fileName) {
    final service = ref.read(gisServiceProvider);
    final controller = TextEditingController();
    Future<List<Map<String, dynamic>>> future = service.searchTemplateHouses('');
    return showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text('Дом для «$fileName»',
              style: const TextStyle(fontSize: 16)),
          content: SizedBox(
            width: 480,
            height: 420,
            child: Column(
              children: [
                TextField(
                  controller: controller,
                  autofocus: true,
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search),
                    hintText: 'Улица, номер дома',
                  ),
                  onChanged: (v) => setLocal(() {
                    future = service.searchTemplateHouses(v.trim());
                  }),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: FutureBuilder<List<Map<String, dynamic>>>(
                    future: future,
                    builder: (ctx, snap) {
                      if (snap.connectionState != ConnectionState.done) {
                        return const Center(
                            child: CircularProgressIndicator(strokeWidth: 2));
                      }
                      if (snap.hasError) {
                        return Center(child: Text(_errorText(snap.error!)));
                      }
                      final items = snap.data ?? const [];
                      if (items.isEmpty) {
                        return const Center(child: Text('Ничего не найдено'));
                      }
                      return ListView.builder(
                        itemCount: items.length,
                        itemBuilder: (ctx, i) => ListTile(
                          dense: true,
                          title: Text('${items[i]['name']}'),
                          onTap: () => Navigator.pop(ctx, items[i]),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Отмена')),
          ],
        ),
      ),
    );
  }

  /// Вход в массовое заполнение данных из выгрузок портала.
  Widget _transferEntry() {
    final cs = Theme.of(context).colorScheme;
    return Card(
      elevation: 1,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: Colors.teal.withValues(alpha: 0.15),
          child: const Icon(Icons.sync_alt, color: Colors.teal),
        ),
        title: const Text('Массовое заполнение данных',
            style: TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(
          'Три выгрузки личного кабинета — объекты жилищного фонда, ЕЛС и '
          'лицевые счета — заполняют поля приложения за вас',
          style: TextStyle(fontSize: 12, color: cs.onSurface.withAlpha(160)),
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: _busy
            ? null
            : () => Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => const GisTransferScreen(),
                )),
      ),
    );
  }

  /// Загрузка выгрузки «Информация о внесении платы».
  ///
  /// Квитирование сопоставляет наши оплаты с фактами оплаты, УЖЕ
  /// размещёнными в ГИС ЖКХ, и опознаёт их только по идентификатору
  /// извещения о принятии к исполнению распоряжения либо по номеру
  /// платежа, присвоенному при размещении. Касса присваивает платежу
  /// свой номер, которого в портале нет, — поэтому без этой загрузки
  /// портал отвечает «FMT001308 Неверный формат полей: Уникальный
  /// номер платежа…».
  Widget _noticesEntry() {
    final cs = Theme.of(context).colorScheme;
    final busy = _busyKind == 'import_notices';
    return Card(
      elevation: 1,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: Colors.indigo.withValues(alpha: 0.15),
          child: busy
              ? const SizedBox(
                  width: 18, height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.receipt_long_outlined, color: Colors.indigo),
        ),
        title: const Text('Сведения о внесённой плате',
            style: TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(
          'Выгрузка из «Реестра извещений о принятии к исполнению '
          'распоряжений». Без неё квитирование уходит с «квитирование '
          'возможно? = Нет»: портал не опознаёт платёж по номеру кассы',
          style: TextStyle(fontSize: 12, color: cs.onSurface.withAlpha(160)),
        ),
        trailing: const Icon(Icons.upload_file),
        onTap: busy || _busy
            ? null
            : () => _import('notices', 'Сведения о внесённой плате'),
      ),
    );
  }

  /// Вход в справочник исполнителей ГИС ЖКХ.
  Widget _executorsEntry() {
    final cs = Theme.of(context).colorScheme;
    return Card(
      elevation: 1,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: AppTheme.primaryBlue.withAlpha(35),
          child: const Icon(Icons.badge_outlined,
              color: AppTheme.primaryBlue, size: 20),
        ),
        title: const Text('Исполнители ГИС ЖКХ',
            style: TextStyle(fontWeight: FontWeight.bold)),
        subtitle: Text(
          'От кого уходят ответы на обращения. Заполните до первого '
          'ответа — дальше исполнитель выбирается из списка.',
          style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const GisExecutorsScreen()),
        ),
      ),
    );
  }

  Widget _intro() {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.info_outline, size: 18, color: AppTheme.primaryBlue),
              const SizedBox(width: 8),
              Text('Как это работает',
                  style: TextStyle(
                      fontWeight: FontWeight.w600, color: cs.onSurface)),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'Выгрузка собирает данные в официальный шаблон ГИС — со всеми '
            'списками и проверками портала, без изменения формата файла. '
            'Полученный файл загружается в личном кабинете ГИС ЖКХ.\n\n'
            'Загрузка читает заполненный шаблон и обновляет записи по '
            'идентификаторам ГИС (ЖКУ, ЕЛС, ФИАС). Пустые ячейки ничего '
            'не затирают.',
            style: TextStyle(fontSize: 12, color: cs.onSurface.withAlpha(165)),
          ),
        ],
      ),
    );
  }
}

class _TemplateCard extends StatelessWidget {
  final GisTemplateInfo info;
  final String? busyKind;
  final bool canExport;
  final bool canImport;
  /// Шаблон, который заполняется для ПОРТАЛА и обратно в приложение не
  /// загружается: «Информация о внесении платы». Кнопка «Загрузить» у
  /// него только сбивала бы с толку.
  final bool importable;
  /// Короткое пояснение под заголовком: что это за шаблон и когда он
  /// нужен. Без него порядок действий приходится держать в голове.
  final String? hint;
  final DateTime? period;
  final VoidCallback? onPickPeriod;
  final VoidCallback? onClearPeriod;
  final VoidCallback onExport;
  final VoidCallback onImport;
  final VoidCallback onBlank;

  const _TemplateCard({
    required this.info,
    required this.busyKind,
    required this.canExport,
    required this.canImport,
    this.importable = true,
    this.hint,
    required this.period,
    required this.onPickPeriod,
    required this.onClearPeriod,
    required this.onExport,
    required this.onImport,
    required this.onBlank,
  });

  static const _months = [
    'январь', 'февраль', 'март', 'апрель', 'май', 'июнь',
    'июль', 'август', 'сентябрь', 'октябрь', 'ноябрь', 'декабрь',
  ];

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final busy = busyKind != null;
    final exporting = busyKind == 'export_${info.kind}';
    final importing = busyKind == 'import_${info.kind}';
    final blanking = busyKind == 'blank_${info.kind}';

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(info.title,
                      style: const TextStyle(
                          fontSize: 15, fontWeight: FontWeight.w600)),
                ),
                if (info.version != null)
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: cs.onSurface.withAlpha(18),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text('v${info.version}',
                        style: TextStyle(
                            fontSize: 11, color: cs.onSurface.withAlpha(160))),
                  ),
              ],
            ),
            if (!info.available) ...[
              const SizedBox(height: 8),
              Text('Шаблон не найден на сервере',
                  style: const TextStyle(
                      fontSize: 12, color: AppTheme.warningOrange)),
            ],
            if (info.kind == 'pd') ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  Icon(Icons.event, size: 16, color: cs.onSurface.withAlpha(140)),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      period == null
                          ? 'Период: все'
                          : 'Период: ${_months[period!.month - 1]} ${period!.year}',
                      style: TextStyle(
                          fontSize: 12, color: cs.onSurface.withAlpha(175)),
                    ),
                  ),
                  if (onClearPeriod != null)
                    TextButton(
                        onPressed: busy ? null : onClearPeriod,
                        child: const Text('Сбросить')),
                  TextButton(
                      onPressed: busy ? null : onPickPeriod,
                      child: const Text('Выбрать')),
                ],
              ),
            ],
            if (hint != null) ...[
              const SizedBox(height: 6),
              Text(
                hint!,
                style: TextStyle(
                    fontSize: 12, height: 1.35,
                    color: cs.onSurface.withAlpha(175)),
              ),
            ],
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed:
                      (busy || !canExport || !info.available) ? null : onExport,
                  icon: exporting
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.download, size: 18),
                  label: const Text('Выгрузить'),
                ),
                if (importable)
                  OutlinedButton.icon(
                  onPressed:
                      (busy || !canImport || !info.available) ? null : onImport,
                  icon: importing
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.upload_file, size: 18),
                  label: const Text('Загрузить'),
                ),
                TextButton.icon(
                  onPressed:
                      (busy || !canExport || !info.available) ? null : onBlank,
                  icon: blanking
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.insert_drive_file_outlined, size: 18),
                  label: const Text('Пустой'),
                ),
              ],
            ),
            if (!canExport || !canImport) ...[
              const SizedBox(height: 6),
              Text(
                !canExport && !canImport
                    ? 'Нет прав на обмен данными'
                    : (!canExport ? 'Нет права на выгрузку' : 'Нет права на загрузку'),
                style:
                    TextStyle(fontSize: 11, color: cs.onSurface.withAlpha(140)),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
