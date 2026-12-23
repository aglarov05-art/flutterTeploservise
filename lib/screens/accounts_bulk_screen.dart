import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/gis_details_models.dart';
import '../models/import_policy_models.dart';
import '../models/permission_key.dart';
import '../services/accounts_bulk_service.dart';
import '../services/base_api_service.dart';
import '../services/gis_details_service.dart';
import '../services/permission_service.dart';
import '../services/realtime_event_bus.dart';
import '../utils/app_theme.dart';
import '../utils/realtime_screen_mixin.dart';
import '../utils/gis_dictionaries.dart';
import '../utils/gis_validators.dart';
import '../utils/upload_file.dart';
import '../utils/offline_write.dart';
import '../widgets/copyable_reasons.dart';
import '../widgets/field_update_policy_card.dart';
import '../widgets/ios_ui.dart';
import '../widgets/registry_name_field.dart';

/// Откуда брать номера квартир.
enum _Source { range, list, file }

/// Подписи пустого выбора: «ничего не выбрано» в списке должно быть
/// обычным пунктом, иначе снять выбранное значение нельзя.
const _entranceNotSet = 'не указывать';
const _characteristicAuto = 'определяется автоматически';

/// Массовое создание лицевых счетов по номерам квартир.
///
/// Нужно, чтобы не придумывать номер для каждой квартиры вручную: в доме
/// их десятки. Поля заполняются по правилам шаблонов ГИС ЖКХ, поэтому
/// выгрузка сразу проходит проверку портала.
class AccountsBulkScreen extends ConsumerStatefulWidget {
  final int locationId;
  final String? locationName;

  const AccountsBulkScreen({
    super.key,
    required this.locationId,
    this.locationName,
  });

  @override
  ConsumerState<AccountsBulkScreen> createState() => _AccountsBulkScreenState();
}

class _AccountsBulkScreenState extends ConsumerState<AccountsBulkScreen>
    with RealtimeScreenMixin<AccountsBulkScreen> {
  final _from = TextEditingController(text: '1');
  final _to = TextEditingController(text: '20');
  final _list = TextEditingController();
  final _numberTemplate = TextEditingController(text: '{house}-{apt}');
  // Заполнен по умолчанию: без идентификатора ЖКУ счёт не попадёт
  // в выгрузку ГИС — портал сопоставляет записи именно по нему.
  final _jkuTemplate = TextEditingController();
  final _registryName = TextEditingController();
  final _area = TextEditingController();
  /// Подъезд на всю партию — колонка C листа «Жилые помещения» шаблона
  /// МКД. Колонка «Подъезд» в файле важнее этого значения.
  ///
  /// Выбирается ИЗ ПОДЪЕЗДОВ ДОМА, а не вводится цифрами: портал
  /// связывает помещение с листом «Подъезды» дословно по номеру, и
  /// «1 подъезд» или «01» вместо «1» рвут связь. Ручной ввод остаётся
  /// только когда подъезды дома ещё не заведены.
  final _entrance = TextEditingController();
  List<String> _houseEntrances = const [];
  bool _entrancesLoaded = false;

  /// Доля внесения платы: помещение целиком за одним счётом — 100 %.
  /// Портал поле требует, поэтому заполнено по умолчанию.
  final _paymentShare = TextEditingController(text: '100');
  String? _premisesCharacteristic;

  /// Откуда брать номера квартир.
  _Source _source = _Source.range;
  String _premisesType = gisPremisesTypes.first;
  String _accountType = gisAccountTypes.first;
  bool _busy = false;
  Map<String, dynamic>? _result;
  String? _error;

  /// Гранулярная политика обновления полей существующих счетов (3 состояния на поле).
  ImportUpdatePolicy _updatePolicy =
      ImportPolicySchema.fallback().presetById('safe_fill_empty')!.policy;

  /// Из файла: полная замена ранее загруженных счетов дома. Удаляет
  /// записи — поэтому выключено и подтверждается отдельно.
  bool _replaceExisting = false;
  bool _closedOnDelete = false;

  @override
  void initState() {
    super.initState();
    _loadEntrances();
    subscribeRealtime(
      const {'gis_entrance', 'saved_location'},
      where: (e) => e.isBulkReload || e.locationId == widget.locationId || e.affectsId(widget.locationId),
      readsFromServer: true,
      onEvents: (events) {
        final houseDeleted = events.any(
          (e) =>
              e.entityType == 'saved_location' &&
              e.action == RealtimeAction.delete &&
              e.affectsId(widget.locationId),
        );
        if (houseDeleted) {
          if (_closedOnDelete || !mounted) return;
          _closedOnDelete = true;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Text('Дом удалён на другом устройстве'),
              backgroundColor: AppTheme.red(context),
            ),
          );
          if (Navigator.of(context).canPop()) Navigator.of(context).pop();
          return;
        }
        _loadEntrances();
      },
    );
  }

  /// Подъезды дома — для выбора вместо ручного ввода.
  ///
  /// Ошибку глушим: без списка поле превращается в обычный ввод, падать
  /// экрану из-за необязательной подсказки незачем.
  Future<void> _loadEntrances() async {
    try {
      final items = await ref
          .read(gisDetailsServiceProvider)
          .getEntrances(widget.locationId);
      if (!mounted) return;
      setState(() {
        _houseEntrances = items
            .map((Entrance e) => e.number.trim())
            .where((n) => n.isNotEmpty)
            .toList();
        _entrancesLoaded = true;
      });
    } catch (_) {
      if (mounted) setState(() => _entrancesLoaded = true);
    }
  }

  @override
  void dispose() {
    for (final c in [_from, _to, _list, _numberTemplate, _jkuTemplate, _area,
      _entrance, _paymentShare, _registryName]) {
      c.dispose();
    }
    super.dispose();
  }

  /// Строки предпросмотра: номер, площадь, ФИО… ПЕРВЫЕ 100.
  ///
  /// Только для показа оператору. Создание отправляет сам файл: по этим
  /// строкам из таблицы на тысячу квартир создалось бы сто счетов.
  List<Map<String, dynamic>> _fileRows = const [];
  String? _fileName;
  Map<String, String> _fileColumns = const {};

  /// Выбранный файл — его и отправляем на создание (path на IO / bytes на Web).
  UploadFile? _selectedFile;

  /// Сколько строк в файле ВСЕГО, а не показано в предпросмотре.
  int _fileTotal = 0;

  /// Замечания разбора файла: формулы без значения, повторы квартир.
  /// Это НЕ отказ — строки всё равно загрузятся, поэтому показываем их
  /// отдельно от ошибки.
  List<String> _fileWarnings = const [];

  List<String> get _apartments {
    if (_source != _Source.list) return const [];
    return _list.text
        .split(RegExp(r'[,;\n]'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
  }

  int get _plannedCount {
    // Считаем по ВСЕМУ файлу: предпросмотр обрезан до 100 строк, и по
    // нему оператор увидел бы «будет создано до 100» вместо тысячи.
    if (_source == _Source.file) return _fileTotal;
    if (_source == _Source.list) return _apartments.length;
    final a = int.tryParse(_from.text.trim());
    final b = int.tryParse(_to.text.trim());
    if (a == null || b == null || b < a) return 0;
    return b - a + 1;
  }

  /// [dryRun] — «Предварительный расчёт»: сервер считает то же самое
  /// тем же планировщиком, но ничего не записывает. Видно заранее, что
  /// создастся, что найдётся среди существующих и почему пропущено.
  Future<void> _generate({bool dryRun = false}) async {
    final issue = gisShareError(_paymentShare.text);
    if (_source != _Source.file && issue != null) {
      setState(() => _error = issue);
      return;
    }
    if (_plannedCount == 0) {
      setState(() => _error = 'Укажите диапазон или список номеров квартир');
      return;
    }
    if (_numberTemplate.text.trim().isEmpty) {
      setState(() => _error = 'Шаблон номера не может быть пустым');
      return;
    }
    // Создание отправляет сам файл, поэтому файл обязателен.
    if (_source == _Source.file && _selectedFile == null) {
      setState(() => _error = 'Выберите файл заново');
      return;
    }

    // Создание десятков записей — подтверждаем, чтобы случайное нажатие
    // не наплодило счетов, которые придётся удалять по одному. Расчёт
    // ничего не меняет — его не подтверждаем.
    final replace = _source == _Source.file && _replaceExisting;
    if (!dryRun) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(replace ? 'Заменить лицевые счета дома?' : 'Создать лицевые счета?'),
          content: Text(
            replace
                ? 'Ранее загруженные счета дома «${widget.locationName ?? ''}» '
                    'будут заменены данными файла ($_plannedCount строк): '
                    'счета, которых нет в файле, удалятся, остальные '
                    'перезапишутся. Счета с платежами не удаляются — '
                    'обновляются.\n\nСначала посмотрите «Предварительный расчёт».'
                : 'Будет создано до $_plannedCount счетов по дому '
                    '«${widget.locationName ?? ''}».\n\n'
                    'Помещения, для которых счёт уже есть, не дублируются: '
                    '${_source == _Source.file ? 'они дополняются данными файла по выбранным правилам.' : 'они пропускаются.'}',
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Отмена')),
            FilledButton(
                style: replace
                    ? FilledButton.styleFrom(backgroundColor: AppTheme.orange(ctx))
                    : null,
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(replace ? 'Заменить' : 'Создать')),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }

    setState(() {
      _busy = true;
      _error = null;
      _result = null;
    });
    try {
      // ФАЙЛ ОТПРАВЛЯЕМ ЦЕЛИКОМ, а не строки предпросмотра.
      //
      // Предпросмотр отдаёт первые 100 строк — оператор больше глазами
      // не проверит. Создание по ним из таблицы на тысячу квартир
      // молча создавало сто счетов, и о потере остальных нигде не
      // сообщалось. Сервер разбирает файл заново тем же парсером.
      //
      // `force_location_id` держит счета в этом доме: экран открыт из
      // его карточки, и колонка «Адрес дома» не должна разносить их по
      // другим домам.
      final Map<String, dynamic> data;
      if (_source == _Source.file) {
        data = await ref.read(accountsBulkServiceProvider).importUploadFileRaw(
              file: _selectedFile!,
              registryName: _registryName.text,
              forceLocationId: widget.locationId,
              numberTemplate: _numberTemplate.text.trim(),
              jkuTemplate: _jkuTemplate.text.trim().isNotEmpty
                  ? _jkuTemplate.text.trim()
                  : null,
              premisesType: _premisesType,
              accountType: _accountType,
              entranceNumber: _entrance.text.trim().isNotEmpty
                  ? _entrance.text.trim()
                  : null,
              premisesCharacteristic: _premisesCharacteristic,
              preferFileNumbers: true,
              dryRun: dryRun,
              replaceExisting: replace,
              updatePolicy: replace ? null : _updatePolicy,
            );
      } else {
        data = await ref.read(accountsBulkServiceProvider).generate({
            'location_id': widget.locationId,
            if (_source == _Source.range)
              'range_from': int.tryParse(_from.text.trim()),
            if (_source == _Source.range)
              'range_to': int.tryParse(_to.text.trim()),
            if (_source == _Source.list) 'apartments': _apartments,
            'number_template': _numberTemplate.text.trim(),
            if (_jkuTemplate.text.trim().isNotEmpty)
              'jku_template': _jkuTemplate.text.trim(),
            'premises_type': _premisesType,
            'account_type': _accountType,
            if (_entrance.text.trim().isNotEmpty)
              'entrance_number': _entrance.text.trim(),
            if (_premisesCharacteristic != null)
              'premises_characteristic': _premisesCharacteristic,
            if (_paymentShare.text.trim().isNotEmpty)
              'payment_share': double.tryParse(
                  _paymentShare.text.trim().replaceAll(',', '.')),
            if (_area.text.trim().isNotEmpty)
              'area':
                  double.tryParse(_area.text.trim().replaceAll(',', '.')),
            'dry_run': dryRun,
        });
      }
      if (!mounted) return;
      setState(() => _result = data);
      if (data['offline_queued'] == true) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text(offlineSavedMessage)));
      }
    } catch (e) {
      if (mounted) setState(() => _error = _errorText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _errorText(Object e) {
    if (e is DioException) {
      final data = e.response?.data;
      String? detail;
      if (data is Map) detail = data['detail']?.toString();
      if (detail != null && detail.startsWith('permission_denied')) {
        return 'Нет права на создание лицевых счетов';
      }
      return detail ?? e.message ?? 'Ошибка сети';
    }
    return e.toString();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(title: const Text('Создать счета по квартирам')),
      body: Center(
        child: IosAdaptiveBody(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (widget.locationName != null)
                IosGlassCard(
                  tintColor: AppTheme.accent(context),
                  margin: const EdgeInsets.only(bottom: 16),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                  child: Row(
                    children: [
                      IosSquircleIcon(
                        icon: Icons.home_rounded,
                        color: AppTheme.accent(context),
                        size: 32,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(widget.locationName!,
                            style: const TextStyle(
                                fontSize: 14, fontWeight: FontWeight.w600)),
                      ),
                    ],
                  ),
                ),

              _header('Какие помещения'),
              IosSegmentedControl<_Source>(
                segments: const {
                  _Source.range: 'Диапазон',
                  _Source.list: 'Списком',
                  _Source.file: 'Из файла',
                },
                selected: _source,
                onChanged: (s) {
                  if (_busy) return;
                  setState(() => _source = s);
                },
              ),
          const SizedBox(height: 12),
          if (_source == _Source.range)
            Row(
              children: [
                Expanded(child: _field(_from, 'С квартиры', number: true)),
                const SizedBox(width: 10),
                Expanded(child: _field(_to, 'По квартиру', number: true)),
              ],
            )
          else if (_source == _Source.list)
            _field(_list, 'Номера через запятую',
                hint: '1, 2, 3а, 4, 11/1', maxLines: 3)
          else ...[
            _filePicker(cs),
            _replaceSwitch(cs),
            if (!_replaceExisting) ...[
              const SizedBox(height: 10),
              FieldUpdatePolicyCard(
                schema: ImportPolicySchema.fallback(),
                scenarioTag: 'apartments',
                policy: _updatePolicy,
                enabled: !_busy,
                onChanged: (next) => setState(() {
                  _updatePolicy = next;
                  _result = null;
                }),
              ),
            ],
            const SizedBox(height: 12),
          ],

          if (_plannedCount > 0)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text('Будет создано до $_plannedCount счетов',
                  style: TextStyle(
                      fontSize: 11.5, color: cs.onSurface.withAlpha(150))),
            ),

          const SizedBox(height: 6),
          _header('Как нумеровать'),
          _field(_numberTemplate, 'Шаблон номера ЛС', hint: '{house}-{apt}'),
          // Предпросмотр с длиной: номер ЛС у расчётных центров
          // фиксированной длины (обычно 11 знаков), а по одному шаблону
          // этого не видно — «{house}-{apt}» даёт то 4 знака, то 6.
          _preview('Номер ЛС', _numberTemplate.text),
          // Готовые шаблоны: набирать «{house:4}{apt:4}{id:3}» руками
          // никто не станет, а именно он даёт ровно 11 знаков.
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final preset in _numberPresets)
                ActionChip(
                  label: Text(preset.label,
                      style: const TextStyle(fontSize: 11)),
                  tooltip: preset.template,
                  onPressed: _busy
                      ? null
                      : () => setState(
                          () => _numberTemplate.text = preset.template),
                ),
            ],
          ),
          const SizedBox(height: 12),
          _field(_jkuTemplate, 'Шаблон идентификатора ЖКУ',
              hint: 'Для новых счетов оставьте пустым'),
          _preview('Идентификатор ЖКУ', _jkuTemplate.text),
          if (_source == _Source.file)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text(
                'Если в файле есть своя колонка с номерами лицевых счетов, '
                'они будут взяты оттуда, а шаблон не применится.',
                style: TextStyle(
                    fontSize: 11, color: Theme.of(context).colorScheme.onSurface.withAlpha(140)),
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Text(
              '{house} — номер дома из адреса, {apt} — номер квартиры, '
              '{n} — порядковый в партии, {id} — id дома, {year}/{yy} — год.\n'
              'ШИРИНА ЧЕРЕЗ ДВОЕТОЧИЕ: {apt:4} даст 0001, {house:4} — 0027. '
              'Так собирается номер постоянной длины: {house:4}{apt:4}{id:3} '
              '— ровно 11 знаков.\n'
              'Без ширины «{house}-{apt}» для дома 27 даёт 27-1, 27-2, 27-3…',
              style: TextStyle(fontSize: 11, color: cs.onSurface.withAlpha(140)),
            ),
          ),

          _header('Данные для ГИС ЖКХ'),
          _dropdown('Тип помещения', _premisesType, gisPremisesTypes,
              (v) => setState(() => _premisesType = v!)),
          _dropdown('Тип лицевого счёта', _accountType, gisAccountTypes,
              (v) => setState(() => _accountType = v!)),
          // Подъезд — списком заведённых в доме, а не цифрами руками.
          if (_houseEntrances.isNotEmpty)
            _dropdown(
              'Подъезд (для всей партии)',
              _houseEntrances.contains(_entrance.text.trim())
                  ? _entrance.text.trim()
                  : _entranceNotSet,
              [_entranceNotSet, ..._houseEntrances],
              (v) => setState(() => _entrance.text =
                  (v == null || v == _entranceNotSet) ? '' : v),
            )
          else
            _field(_entrance, 'Подъезд (для всей партии)',
                hint: _entrancesLoaded ? 'подъезды дома не заведены' : '…'),
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Text(
              _houseEntrances.isEmpty
                  ? 'Подъезды дома не заведены — номер вписывается руками. '
                      'Заведите их в карточке дома («Подъезды и лифты»), и '
                      'здесь появится выбор: портал связывает помещение с '
                      'подъездом дословно по номеру.'
                  : 'Колонка C листа «Жилые помещения» шаблона МКД. Пусто — '
                      'помещение с отдельным входом. Если подъездов '
                      'несколько, создавайте партию на каждый или '
                      'распределите квартиры в карточке дома. Колонка '
                      '«Подъезд» в файле важнее этого значения.',
              style: TextStyle(fontSize: 11, color: cs.onSurface.withAlpha(140)),
            ),
          ),
          // Характеристика помещения обязательна, когда сведения
          // подтверждены поставщиком, — иначе портал отвечает INT004144
          // на всех строках листа «Жилые помещения».
          _dropdown(
            'Характеристика помещения',
            _premisesCharacteristic ?? _characteristicAuto,
            [_characteristicAuto, ...gisPremisesCharacteristics],
            (v) => setState(() => _premisesCharacteristic =
                (v == null || v == _characteristicAuto) ? null : v),
          ),
          _field(_paymentShare, 'Доля внесения платы, %',
              hint: '100', number: true),
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Text(
              'Характеристика «определяется автоматически» — сервер выведет '
              'её при выгрузке: общежитие по типу дома, «Квартира '
              'коммунального заселения» при наличии комнат, иначе '
              '«Отдельная квартира». Доля платы 100 % — помещение целиком '
              'за одним счётом.',
              style: TextStyle(fontSize: 11, color: cs.onSurface.withAlpha(140)),
            ),
          ),
          if (_source != _Source.file)
            _field(_area, 'Площадь по умолчанию, кв. м', number: true),
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Text(
              'Площадь и ФИО можно уточнить позже в карточке каждого счёта. '
              'Доля внесения платы ставится 100 % — как требует портал.\n'
              'Идентификатор ЖКУ обязателен для выгрузки в ГИС: без него '
              'портал запись не примет.',
              style: TextStyle(fontSize: 11, color: cs.onSurface.withAlpha(140)),
            ),
          ),

          if (_error != null)
            IosGlassCard(
              tintColor: AppTheme.red(context),
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(14),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.error_outline_rounded,
                      size: 19, color: AppTheme.red(context)),
                  const SizedBox(width: 10),
                  Expanded(
                      child: Text(_error!,
                          style: const TextStyle(fontSize: 12.5))),
                ],
              ),
            ),

          if (_busy) const LinearProgressIndicator(),

          if (_result != null) _resultBlock(),

          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 48,
                  child: OutlinedButton.icon(
                    onPressed: _busy ? null : () => _generate(dryRun: true),
                    icon: const Icon(Icons.calculate_outlined),
                    label: const Text('Предварительный расчёт'),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: SizedBox(
                  height: 48,
                  child: FilledButton.icon(
                    onPressed: _busy ? null : () => _generate(),
                    style: _source == _Source.file && _replaceExisting
                        ? FilledButton.styleFrom(
                            backgroundColor: AppTheme.orange(context))
                        : null,
                    icon: Icon(_source == _Source.file && _replaceExisting
                        ? Icons.swap_horiz_rounded
                        : Icons.playlist_add_rounded),
                    label: Text(_source == _Source.file && _replaceExisting
                        ? 'Заменить счета'
                        : 'Создать счета'),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
        ],
          ),
        ),
      ),
    );
  }

  /// Выбор файла и предпросмотр того, что в нём нашлось.
  ///
  /// Предпросмотр обязателен: колонки определяются по заголовку, а
  /// таблицы приходят от разных людей — оператор должен увидеть, что
  /// номера и площади распознаны верно, до создания счетов.
  Widget _filePicker(ColorScheme cs) {
    const names = {
      'apartment': 'номер квартиры',
      'house_address': 'адрес дома',
      'area': 'общая площадь',
      'living_area': 'жилая площадь',
      'heated_area': 'отапливаемая площадь',
      'fio': 'ФИО',
      'last_name': 'фамилия',
      'first_name': 'имя',
      'middle_name': 'отчество',
      'residents': 'проживающих',
      'rooms': 'комнат',
      'phone': 'телефон',
      'email': 'почта',
      'account_number': 'номер ЛС',
      'els': 'ЕЛС',
      'jku_identifier': 'идентификатор ЖКУ',
      'snils': 'СНИЛС',
      'doc_type': 'вид документа',
      'doc_series': 'серия документа',
      'doc_number': 'номер документа',
      'doc_date': 'дата документа',
      'ogrn': 'ОГРН',
      'kpp': 'КПП',
      'cadastral_number': 'кадастровый номер',
      'premises_type': 'тип помещения',
      'room_number': 'номер комнаты',
      'payment_share': 'доля внесения платы',
      'entrance': 'подъезд',
    };
    //: Без номера квартиры из файла не создать ни одного счёта — об
    //: этом надо сказать до нажатия «Создать», а не после.
    final missingKey = _fileColumns.isNotEmpty &&
        !_fileColumns.values.contains('apartment');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        OutlinedButton.icon(
          onPressed: _busy ? null : _pickFile,
          icon: const Icon(Icons.table_chart_outlined),
          label: Text(_fileName ?? 'Выбрать файл XLSX'),
        ),
        const SizedBox(height: 6),
        Text(
          'Подойдёт обычная таблица: колонка с номерами квартир и, если '
          'есть, площадь, ФИО, число проживающих. Заголовок распознаётся '
          'автоматически.',
          style: TextStyle(fontSize: 11, color: cs.onSurface.withAlpha(140)),
        ),
        if (_selectedFile != null) ...[
          const SizedBox(height: 12),
          RegistryNameField(
            controller: _registryName,
            fileName: _selectedFile!.name,
            enabled: !_busy,
            onChanged: () {
              if (_result != null) setState(() => _result = null);
            },
          ),
        ],
        if (missingKey) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: AppTheme.orange(context).withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              'Колонка с номерами квартир не распознана — счета создать '
              'не из чего. Назовите её «Номер квартиры» (или «№ кв.») и '
              'выберите файл заново.',
              style: TextStyle(
                  fontSize: 11.5, color: AppTheme.orange(context)),
            ),
          ),
        ],
        if (_fileWarnings.isNotEmpty) ...[
          const SizedBox(height: 6),
          CopyableReasons(
            title: 'Замечания разбора',
            items: _fileWarnings,
            accent: AppTheme.orange(context),
          ),
        ],
        if (_fileColumns.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text('Распознаны колонки:',
              style: TextStyle(
                  fontSize: 11.5, color: cs.onSurface.withAlpha(165))),
          const SizedBox(height: 4),
          Text(
            _fileColumns.entries
                .map((e) => '${e.key} — ${names[e.value] ?? e.value}')
                .join(',  '),
            style: TextStyle(fontSize: 11.5, color: cs.onSurface.withAlpha(175)),
          ),
        ],
        if (_fileRows.isNotEmpty) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: cs.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Из ВСЕГО файла, а не из обрезанного предпросмотра.
                Text('Найдено квартир: $_fileTotal',
                    style: const TextStyle(
                        fontSize: 12, fontWeight: FontWeight.w600)),
                const SizedBox(height: 6),
                ..._fileRows.take(6).map((r) {
                  final parts = <String>[
                    'кв. ${r['apartment']}',
                    if (r['area'] != null) '${r['area']} м²',
                    if (r['fio'] != null) '${r['fio']}',
                    if (r['residents'] != null) 'прож. ${r['residents']}',
                  ];
                  return Text('• ${parts.join('  ·  ')}',
                      style: TextStyle(
                          fontSize: 11, color: cs.onSurface.withAlpha(175)));
                }),
                if (_fileTotal > 6)
                  Text('…и ещё ${_fileTotal - 6}',
                      style: TextStyle(
                          fontSize: 11, color: cs.onSurface.withAlpha(140))),
              ],
            ),
          ),
        ],
        const SizedBox(height: 10),
      ],
    );
  }

  Future<void> _pickFile() async {
    final picked = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['xlsx', 'xlsm'],
      withData: kIsWeb,
    );
    final pf = picked?.files.single;
    final upload = pf != null ? UploadFile.fromPlatformFile(pf) : null;
    if (upload == null || !mounted) return;

    setState(() {
      _busy = true;
      _error = null;
      _result = null;
      // Замечания прошлого файла к новому отношения не имеют.
      _fileWarnings = const [];
      _fileName = upload.name;
      _selectedFile = null;
      _registryName.clear();
    });
    try {
      final form = FormData.fromMap({
        'file': await upload.toMultipartFile(),
      });
      if (!mounted) return;
      final response = await ref.read(dioProvider).post(
            '/accounts/import-apartments/preview',
            data: form,
            options: Options(receiveTimeout: const Duration(minutes: 3)),
          );
      final data = (response.data as Map).cast<String, dynamic>();
      if (!mounted) return;
      setState(() {
        _fileRows = ((data['rows'] as List?) ?? const [])
            .map((e) => (e as Map).cast<String, dynamic>())
            .toList();
        _selectedFile = upload;
        // `count` — строк в файле всего, `rows` — только предпросмотр.
        _fileTotal = (data['count'] as num?)?.toInt() ?? _fileRows.length;
        _fileColumns = ((data['columns'] as Map?) ?? const {})
            .map((k, v) => MapEntry(k.toString(), v.toString()));
        final warns = ((data['warnings'] as List?) ?? const [])
            .map((e) => e.toString())
            .toList();
        _fileWarnings = warns;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = _errorText(e);
        _fileRows = const [];
        _fileColumns = const {};
        _selectedFile = null;
        _fileTotal = 0;
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _resultBlock() {
    final r = _result!;
    final dry = r['dry_run'] == true;
    int n(String key) => (r[key] as num?)?.toInt() ?? 0;
    final created = dry ? n('would_create') : n('created');
    final skipped = n('skipped');
    final updated = n('updated');
    final unchanged = n('unchanged');
    final deleted = n('deleted');
    final replaced = r['replaced'] == true;
    final accounts =
        ((r['accounts'] as List?) ?? const []).cast<Map<String, dynamic>>();
    final warnings =
        ((r['warnings'] as List?) ?? const []).map((e) => e.toString()).toList();
    final warningsTotal = (r['warnings_total'] as num?)?.toInt();

    Widget line(String text, {Color? color, bool bold = false}) => Text(text,
        style: TextStyle(
            fontSize: 13,
            color: color,
            fontWeight: bold ? FontWeight.w600 : null));

    return IosGlassCard(
      tintColor: dry ? null : AppTheme.green(context),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (dry)
            line('Предварительный расчёт — ничего не изменено', bold: true),
          line(dry ? 'Будет создано: $created' : 'Создано: $created',
              color: AppTheme.green(context), bold: !dry),
          if (replaced && deleted > 0)
            line(dry ? 'Будет удалено: $deleted' : 'Удалено: $deleted',
                color: AppTheme.orange(context)),
          if (updated > 0)
            line(dry ? 'Будет обновлено: $updated' : 'Обновлено: $updated'),
          if (unchanged > 0) line('Без изменений: $unchanged'),
          if (skipped > 0)
            line('Пропущено: $skipped', color: AppTheme.orange(context)),
          if (accounts.isNotEmpty) ...[
            const SizedBox(height: 6),
            CopyableReasons(
              title: dry ? 'Номера будущих счетов' : 'Номера созданных счетов',
              items: [
                for (final a in accounts)
                  [
                    a['account_number']?.toString() ?? '',
                    if (a['apartment'] != null) 'кв. ${a['apartment']}',
                    if (a['fio'] != null) a['fio'].toString(),
                  ].join(' · '),
              ],
              total: created > accounts.length ? created : null,
            ),
          ],
          if (warnings.isNotEmpty) ...[
            const SizedBox(height: 4),
            CopyableReasons(
              title: 'Причины',
              items: warnings,
              total: warningsTotal,
              initiallyExpanded: warnings.length <= 10,
            ),
          ],
        ],
      ),
    );
  }

  /// Полная замена ранее загруженных счетов дома — единственное место
  /// экрана, которое УДАЛЯЕТ записи, поэтому оранжевым, выключено и
  /// показывается строго при наличии права `account.delete`.
  Widget _replaceSwitch(ColorScheme cs) {
    final canDelete = ref
        .watch(permissionStateProvider)
        .hasPermission(PermissionKey.accountDelete);
    if (!canDelete) return const SizedBox.shrink();
    return IosGlassCard(
      tintColor: _replaceExisting ? AppTheme.orange(context) : null,
      margin: const EdgeInsets.only(top: 6),
      child: SwitchListTile.adaptive(
        value: _replaceExisting,
        onChanged: _busy
            ? null
            : (v) => setState(() {
                  _replaceExisting = v;
                  _result = null;
                }),
        secondary: IosSquircleIcon(
          icon: _replaceExisting ? Icons.swap_horiz_rounded : Icons.playlist_add_rounded,
          color: _replaceExisting ? AppTheme.orange(context) : Colors.teal,
          size: 32,
        ),
        title: const Text('Полная замена счетов дома',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
        subtitle: Text(
          _replaceExisting
              ? 'Счета, которых нет в файле, удалятся, остальные '
                  'перезапишутся. Счета с платежами не удаляются — '
                  'обновляются. Сначала сделайте предварительный расчёт.'
              : 'Выключено: существующие счета не удаляются, а '
                  'дополняются по правилам ниже',
          style: TextStyle(fontSize: 11.5, color: cs.onSurface.withAlpha(155)),
        ),
      ),
    );
  }

  Widget _header(String text) => IosSectionHeader(
        text,
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
      );

  /// Номер дома из названия — тем же правилом, что и на сервере:
  /// последнее «д. N», иначе последнее число строки.
  String get _houseNumber {
    final name = widget.locationName ?? '';
    final dom = RegExp(
      r'(?:^|[\s,;])(?:д|дом|влд|домовладение)\.?\s*№?\s*(\d+[\w/-]*)',
      caseSensitive: false,
    ).allMatches(name).toList();
    if (dom.isNotEmpty) return dom.last.group(1) ?? '';
    final nums = RegExp(r'\d+[а-яА-Яa-zA-Z]?').allMatches(name).toList();
    return nums.isEmpty ? '' : (nums.last.group(0) ?? '');
  }

  /// Первый номер помещения партии — на нём и показываем пример.
  String get _firstApartment {
    if (_source == _Source.list) {
      return _apartments.isEmpty ? '1' : _apartments.first;
    }
    if (_source == _Source.file) {
      final first = _fileRows.isEmpty ? null : _fileRows.first['apartment'];
      return (first ?? '1').toString();
    }
    return _from.text.trim().isEmpty ? '1' : _from.text.trim();
  }

  /// Подстановка значений — те же правила, что на сервере
  /// (`_fill_template`): ширина через двоеточие, год, id дома.
  ///
  /// Считаем на клиенте, чтобы пример менялся сразу при вводе, без
  /// обращения к серверу. Источник истины — сервер: он и собирает
  /// настоящие номера.
  String _applyTemplate(String template) {
    final now = DateTime.now().year;
    final values = {
      'house': _houseNumber,
      'apt': _firstApartment,
      'n': '1',
      'id': widget.locationId.toString(),
      'year': now.toString(),
      'yy': (now % 100).toString().padLeft(2, '0'),
    };
    return template.replaceAllMapped(
      RegExp(r'\{(house|apt|n|id|year|yy)(?::(\d{1,2}))?\}'),
      (m) {
        final value = values[m.group(1)] ?? '';
        final width = m.group(2);
        return width == null ? value : value.padLeft(int.parse(width), '0');
      },
    ).trim();
  }

  /// Строка «получится: … · N знаков».
  Widget _preview(String label, String template) {
    final cs = Theme.of(context).colorScheme;
    if (template.trim().isEmpty) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Text('$label не будет заполнен',
            style: TextStyle(
                fontSize: 11.5, color: cs.onSurface.withAlpha(150))),
      );
    }
    final result = _applyTemplate(template);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          Icon(Icons.arrow_right_alt, size: 16,
              color: cs.onSurface.withAlpha(140)),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              '$label: $result  ·  ${result.length} знаков',
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: cs.onSurface.withAlpha(200)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _field(
    TextEditingController controller,
    String label, {
    String? hint,
    bool number = false,
    int maxLines = 1,
  }) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextFormField(
          controller: controller,
          maxLines: maxLines,
          keyboardType: number ? TextInputType.number : TextInputType.text,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            labelText: label,
            hintText: hint,
            isDense: true,
          ),
        ),
      );

  Widget _dropdown(String label, String value, List<String> options,
          ValueChanged<String?> onChanged) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: DropdownButtonFormField<String>(
          initialValue: value,
          isExpanded: true,
          isDense: true,
          decoration: InputDecoration(
            labelText: label,
            isDense: true,
          ),
          style: TextStyle(
            fontSize: 13.5,
            color: Theme.of(context).colorScheme.onSurface,
          ),
          items: options
              .map((o) => DropdownMenuItem(
                  value: o,
                  child: Text(o, style: const TextStyle(fontSize: 13))))
              .toList(),
          onChanged: _busy ? null : onChanged,
        ),
      );
}


/// Готовый шаблон номера ЛС.
class _NumberPreset {
  final String label;
  final String template;

  const _NumberPreset(this.label, this.template);
}

/// Чаще всего нужны два вида: короткий «дом-квартира» для своей
/// нумерации и номер постоянной длины для расчётного центра и банка.
const _numberPresets = <_NumberPreset>[
  _NumberPreset('дом-квартира', '{house}-{apt}'),
  _NumberPreset('11 знаков', '{house:4}{apt:4}{id:3}'),
  _NumberPreset('год + дом + квартира', '{yy}{house:3}{apt:4}'),
  _NumberPreset('дом + квартира, 8 знаков', '{house:4}{apt:4}'),
  _NumberPreset('по порядку', '{house}-{n:4}'),
];
