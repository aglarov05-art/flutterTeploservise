import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/gis_details_models.dart';
import '../services/gis_details_service.dart';
import '../widgets/select_with_custom_input.dart';
import 'entrance_assignment_screen.dart';
import 'gis_params_screen.dart';

/// Подъезды и лифты дома — листы «Подъезды», «Лифты» и «Информация о
/// лифтах» шаблона ГИС ЖКХ.
///
/// До этого экрана подъезды существовали только числом в карточке дома,
/// а лифтов не было вовсе, поэтому соответствующие листы шаблона
/// выгружались пустыми.
///
/// СВЯЗЬ ЛИСТОВ
///     Лифт портал привязывает к подъезду по НОМЕРУ подъезда (колонка B
///     обоих листов), а «Информация о лифтах» — ещё и по заводскому
///     номеру. Поэтому номер подъезда у лифта обязателен, и экран об
///     этом предупреждает прямо в карточке, а не после выгрузки.
class HouseStructureScreen extends ConsumerStatefulWidget {
  final int locationId;
  final String houseName;

  /// Этажность дома — подставляется новому подъезду: у подъездов
  /// многоквартирного дома она почти всегда одна и та же.
  final int? houseFloors;

  /// Год постройки дома. Портал отклоняет подъезд с годом МЕНЬШЕ года
  /// дома (SRV004047), поэтому экран предупреждает об этом при вводе.
  final int? houseYearBuilt;

  const HouseStructureScreen({
    super.key,
    required this.locationId,
    required this.houseName,
    this.houseFloors,
    this.houseYearBuilt,
  });

  @override
  ConsumerState<HouseStructureScreen> createState() =>
      _HouseStructureScreenState();
}

class _HouseStructureScreenState extends ConsumerState<HouseStructureScreen> {
  List<Entrance> _entrances = [];
  List<Lift> _lifts = [];
  bool _loading = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final service = ref.read(gisDetailsServiceProvider);
      final results = await Future.wait([
        service.getEntrances(widget.locationId),
        service.getLifts(widget.locationId),
      ]);
      _entrances = results[0] as List<Entrance>;
      _lifts = results[1] as List<Lift>;
    } catch (e) {
      _error = _message(e);
    }
    if (mounted) setState(() => _loading = false);
  }

  String _message(Object error) {
    if (error is DioException) {
      final data = error.response?.data;
      if (data is Map && data['detail'] != null) {
        final detail = data['detail'];
        // 422 от Pydantic приходит списком объектов — показываем текст,
        // а не «[{loc: ...}]», который оператору ничего не говорит.
        if (detail is List) {
          return detail
              .map((e) => e is Map ? '${e['msg'] ?? e}' : '$e')
              .join('; ');
        }
        return '$detail';
      }
      return error.message ?? 'Ошибка сети';
    }
    return '$error';
  }

  void _toast(String text, {bool error = false}) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(
      content: Text(text),
      backgroundColor: error ? Colors.red : Colors.green,
      duration: Duration(seconds: error ? 6 : 2),
    ));
  }

  /// Следующий свободный номер подъезда: номер уникален внутри дома,
  /// и подставлять занятый — значит гарантированно получить 409.
  String _nextEntranceNumber() {
    final used = _entrances.map((e) => e.number.trim()).toSet();
    for (var i = 1; i <= used.length + 1; i++) {
      if (!used.contains('$i')) return '$i';
    }
    return '${used.length + 1}';
  }

  @override
  Widget build(BuildContext context) {
    final liftsWithoutEntrance =
        _lifts.where((l) => l.entranceId == null).length;

    return Scaffold(
      backgroundColor: Theme.of(context).colorScheme.surface,
      appBar: AppBar(
        title: const Text('Подъезды и лифты'),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(20),
          child: Padding(
            padding: const EdgeInsets.only(bottom: 6, left: 16, right: 16),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                widget.houseName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context)
                      .appBarTheme
                      .foregroundColor
                      ?.withValues(alpha: 0.7),
                ),
              ),
            ),
          ),
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(Icons.error_outline,
                            size: 48, color: Colors.orange),
                        const SizedBox(height: 12),
                        Text(_error!, textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        OutlinedButton(
                            onPressed: _load, child: const Text('Повторить')),
                      ],
                    ),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    padding: const EdgeInsets.only(bottom: 96),
                    children: [
                      if (liftsWithoutEntrance > 0)
                        _warningBanner(
                          'Лифтов без подъезда: $liftsWithoutEntrance. '
                          'Портал требует номер подъезда — такие строки он '
                          'не примет.',
                        ),
                      _header('Подъезды', _entrances.length,
                          'лист «Подъезды» шаблона'),
                      if (_entrances.isEmpty)
                        _empty('Подъезды не заведены. В выгрузку попадёт '
                            'нумерация 1..N по количеству из карточки дома.'),
                      ..._entrances.map(_entranceCard),
                      _addButton('Добавить подъезд', () => _editEntrance()),
                      // Подъезд КАЖДОЙ квартиры — отдельная колонка
                      // листа «Жилые помещения»: без неё портал считает
                      // квартиру помещением с отдельным входом. В доме
                      // их сотня, поэтому распределяем диапазонами.
                      _addButton(
                        'Квартиры по подъездам',
                        _openAssignment,
                        icon: Icons.format_list_numbered,
                      ),
                      const SizedBox(height: 12),
                      _header('Лифты', _lifts.length,
                          'листы «Лифты» и «Информация о лифтах»'),
                      if (_lifts.isEmpty)
                        _empty('Лифтов нет — лист «Лифты» останется пустым.'),
                      ..._lifts.map(_liftCard),
                      _addButton('Добавить лифт', () => _editLift()),
                    ],
                  ),
                ),
    );
  }

  Widget _warningBanner(String text) => Container(
        margin: const EdgeInsets.fromLTRB(12, 12, 12, 0),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.orange.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Colors.orange.withValues(alpha: 0.4)),
        ),
        child: Row(
          children: [
            const Icon(Icons.warning_amber, color: Colors.orange, size: 20),
            const SizedBox(width: 10),
            Expanded(child: Text(text, style: const TextStyle(fontSize: 13))),
          ],
        ),
      );

  Widget _header(String title, int count, String subtitle) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(title,
                    style: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.w600)),
                const SizedBox(width: 8),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: Theme.of(context)
                        .colorScheme
                        .primary
                        .withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text('$count',
                      style: const TextStyle(
                          fontSize: 12, fontWeight: FontWeight.w600)),
                ),
              ],
            ),
            Text(subtitle,
                style: TextStyle(fontSize: 11, color: Colors.grey[600])),
          ],
        ),
      );

  Widget _empty(String text) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: Text(text,
            style: TextStyle(fontSize: 12, color: Colors.grey[600])),
      );

  /// Экран распределения квартир по подъездам.
  void _openAssignment() {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => EntranceAssignmentScreen(
        locationId: widget.locationId,
        houseName: widget.houseName,
        entrances: _entrances,
      ),
    ));
  }

  Widget _addButton(String label, VoidCallback onTap,
          {IconData icon = Icons.add}) =>
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: OutlinedButton.icon(
          icon: Icon(icon),
          label: Text(label),
          onPressed: _busy ? null : onTap,
        ),
      );

  /// Кнопки карточки: «Дублировать» и «Удалить».
  ///
  /// Дублирование нужно, когда подъезды отличаются одним-двумя полями:
  /// в доме их бывает восемь, и заполнять каждый с нуля — лишняя работа.
  Widget _cardActions({
    required VoidCallback onDuplicate,
    required VoidCallback onDelete,
    VoidCallback? onParams,
  }) =>
      Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (onParams != null)
            IconButton(
              icon: const Icon(Icons.tune, size: 20),
              tooltip: 'Расширенные сведения',
              onPressed: _busy ? null : onParams,
            ),
          IconButton(
            icon: const Icon(Icons.copy_all_outlined, size: 20),
            tooltip: 'Дублировать',
            onPressed: _busy ? null : onDuplicate,
          ),
          IconButton(
            icon: const Icon(Icons.delete_outline, size: 20, color: Colors.red),
            tooltip: 'Удалить',
            onPressed: _busy ? null : onDelete,
          ),
        ],
      );

  Widget _entranceCard(Entrance item) {
    final yearBelowHouse = item.yearBuilt != null &&
        widget.houseYearBuilt != null &&
        item.yearBuilt! < widget.houseYearBuilt!;

    final chips = <Widget>[
      if (item.floors != null) _chip('${item.floors} эт.', Icons.layers),
      if (item.yearBuilt != null)
        _chip('${item.yearBuilt} г.', Icons.calendar_month,
            warning: yearBelowHouse),
      if (!item.confirmed)
        _chip('не подтверждено', Icons.help_outline, warning: true),
      _chip('лифтов ${_lifts.where((l) => l.entranceId == item.id).length}',
          Icons.elevator),
    ];

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      child: InkWell(
        onTap: _busy ? null : () => _editEntrance(item),
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 4, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.door_front_door,
                      color: Colors.brown, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text('Подъезд №${item.number}',
                        style: const TextStyle(
                            fontSize: 15, fontWeight: FontWeight.w600)),
                  ),
                  _cardActions(
                    onDuplicate: () => _duplicateEntrance(item),
                    onDelete: () => _deleteEntrance(item),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.only(left: 30, right: 10),
                child: Wrap(spacing: 6, runSpacing: 6, children: chips),
              ),
              if (yearBelowHouse)
                Padding(
                  padding: const EdgeInsets.only(left: 30, top: 6, right: 10),
                  child: Text(
                    'Год подъезда меньше года дома (${widget.houseYearBuilt}) '
                    '— портал такую строку отклоняет, год не выгрузится.',
                    style:
                        TextStyle(fontSize: 11, color: Colors.orange.shade800),
                  ),
                ),
              if (item.gisStatus != null && item.gisStatus!.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(left: 30, top: 6, right: 10),
                  child: Text('Статус портала: ${item.gisStatus}',
                      style: TextStyle(
                          fontSize: 11, color: Colors.grey.shade600)),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _liftCard(Lift item) {
    final entrance =
        _entrances.where((e) => e.id == item.entranceId).firstOrNull;
    final chips = <Widget>[
      if ((item.liftType ?? '').isNotEmpty)
        _chip(item.liftType!, Icons.category),
      entrance != null
          ? _chip('подъезд ${entrance.number}', Icons.door_front_door)
          : _chip('подъезд не указан', Icons.door_front_door, warning: true),
      if (item.serviceLifeUntil != null)
        _chip('до ${item.serviceLifeUntil} г.', Icons.event_busy),
    ];

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      child: InkWell(
        onTap: _busy ? null : () => _editLift(item),
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 4, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.elevator, color: Colors.indigo, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text('№ ${item.factoryNumber}',
                        style: const TextStyle(
                            fontSize: 15, fontWeight: FontWeight.w600)),
                  ),
                  _cardActions(
                    onDuplicate: () => _duplicateLift(item),
                    onDelete: () => _deleteLift(item),
                    onParams: () => _openLiftParams(item),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.only(left: 30, right: 10),
                child: Wrap(spacing: 6, runSpacing: 6, children: chips),
              ),
              if (item.gisStatus != null && item.gisStatus!.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(left: 30, top: 6, right: 10),
                  child: Text('Статус портала: ${item.gisStatus}',
                      style: TextStyle(
                          fontSize: 11, color: Colors.grey.shade600)),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _chip(String text, IconData icon, {bool warning = false}) {
    final scheme = Theme.of(context).colorScheme;
    final color = warning ? Colors.orange.shade800 : scheme.onSurface;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: warning
            ? Colors.orange.withValues(alpha: 0.12)
            : scheme.onSurface.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: color.withValues(alpha: 0.8)),
          const SizedBox(width: 4),
          Text(text, style: TextStyle(fontSize: 11.5, color: color)),
        ],
      ),
    );
  }

  void _openLiftParams(Lift item) {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => GisParamsScreen(
        groupKey: 'lift_info',
        ownerType: 'lift',
        ownerId: item.id!,
        ownerTitle: 'Лифт ${item.factoryNumber}',
      ),
    ));
  }

  // ─────────────────────────── подъезды ───────────────────────────

  Future<void> _editEntrance([Entrance? item]) async {
    final result = await showDialog<Entrance>(
      context: context,
      builder: (ctx) => _EntranceDialog(
        initial: item,
        locationId: widget.locationId,
        defaultNumber: item == null ? _nextEntranceNumber() : null,
        defaultFloors: item == null ? widget.houseFloors : null,
        houseYearBuilt: widget.houseYearBuilt,
      ),
    );
    if (result == null) return;
    await _submit(() async {
      final service = ref.read(gisDetailsServiceProvider);
      if (item?.id == null) {
        await service.createEntrance(result);
      } else {
        await service.updateEntrance(item!.id!, result);
      }
    }, 'Подъезд сохранён');
  }

  /// Копия подъезда со следующим свободным номером.
  Future<void> _duplicateEntrance(Entrance item) async {
    final copy = Entrance(
      locationId: widget.locationId,
      number: _nextEntranceNumber(),
      floors: item.floors,
      yearBuilt: item.yearBuilt,
      confirmed: item.confirmed,
    );
    final result = await showDialog<Entrance>(
      context: context,
      builder: (ctx) => _EntranceDialog(
        initial: copy,
        locationId: widget.locationId,
        isCopy: true,
        houseYearBuilt: widget.houseYearBuilt,
      ),
    );
    if (result == null) return;
    await _submit(
      () => ref.read(gisDetailsServiceProvider).createEntrance(result),
      'Подъезд добавлен',
    );
  }

  Future<void> _deleteEntrance(Entrance item) async {
    final lifts = _lifts.where((l) => l.entranceId == item.id).length;
    final ok = await _confirm(
      'Удалить подъезд №${item.number}?',
      lifts > 0
          ? 'Вместе с ним удалятся лифты этого подъезда ($lifts) и их '
              'расширенные сведения.'
          : 'Подъезд исчезнет из листа «Подъезды» выгрузки.',
    );
    if (!ok) return;
    await _submit(
      () => ref.read(gisDetailsServiceProvider).deleteEntrance(item.id!),
      'Подъезд удалён',
    );
  }

  // ─────────────────────────── лифты ───────────────────────────

  Future<void> _editLift([Lift? item]) async {
    final result = await showDialog<Lift>(
      context: context,
      builder: (ctx) => _LiftDialog(
        initial: item,
        locationId: widget.locationId,
        entrances: _entrances,
      ),
    );
    if (result == null) return;
    await _submit(() async {
      final service = ref.read(gisDetailsServiceProvider);
      if (item?.id == null) {
        await service.createLift(result);
      } else {
        await service.updateLift(item!.id!, result);
      }
    }, 'Лифт сохранён');
  }

  /// Копия лифта. Заводской номер уникален в доме, поэтому он
  /// ОЧИЩАЕТСЯ: подставить «ЛФ-00123 (копия)» значило бы отправить в
  /// портал выдуманный номер.
  Future<void> _duplicateLift(Lift item) async {
    final copy = Lift(
      locationId: widget.locationId,
      entranceId: item.entranceId,
      factoryNumber: '',
      liftType: item.liftType,
      serviceLifeUntil: item.serviceLifeUntil,
    );
    final result = await showDialog<Lift>(
      context: context,
      builder: (ctx) => _LiftDialog(
        initial: copy,
        locationId: widget.locationId,
        entrances: _entrances,
        isCopy: true,
      ),
    );
    if (result == null) return;
    await _submit(
      () => ref.read(gisDetailsServiceProvider).createLift(result),
      'Лифт добавлен',
    );
  }

  Future<void> _deleteLift(Lift item) async {
    if (!await _confirm('Удалить лифт № ${item.factoryNumber}?',
        'Вместе с ним удалятся его расширенные сведения.')) {
      return;
    }
    await _submit(
      () => ref.read(gisDetailsServiceProvider).deleteLift(item.id!),
      'Лифт удалён',
    );
  }

  /// Общая обёртка над запросом: блокировка кнопок, перезагрузка списка
  /// и понятная ошибка вместо «[{loc: ...}]».
  Future<void> _submit(Future<void> Function() action, String success) async {
    setState(() => _busy = true);
    try {
      await action();
      await _load();
      _toast(success);
    } catch (e) {
      _toast(_message(e), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _confirm(String title, String? detail) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: detail == null ? null : Text(detail),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Отмена')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    return result == true;
  }
}

/// Диалог подъезда. Возвращает заполненный [Entrance] или null.
///
/// Отдельным виджетом, а не набором контроллеров в состоянии экрана:
/// так поля гарантированно освобождаются при закрытии, а проверка
/// обязательных значений живёт рядом с самими полями.
class _EntranceDialog extends StatefulWidget {
  final Entrance? initial;
  final int locationId;
  final String? defaultNumber;
  final int? defaultFloors;
  final int? houseYearBuilt;
  final bool isCopy;

  const _EntranceDialog({
    required this.initial,
    required this.locationId,
    this.defaultNumber,
    this.defaultFloors,
    this.houseYearBuilt,
    this.isCopy = false,
  });

  @override
  State<_EntranceDialog> createState() => _EntranceDialogState();
}

class _EntranceDialogState extends State<_EntranceDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _number;
  late final TextEditingController _floors;
  late final TextEditingController _year;
  late bool _confirmed;

  @override
  void initState() {
    super.initState();
    _number = TextEditingController(
        text: widget.initial?.number ?? widget.defaultNumber ?? '');
    _floors = TextEditingController(
        text: (widget.initial?.floors ?? widget.defaultFloors)?.toString() ??
            '');
    _year =
        TextEditingController(text: widget.initial?.yearBuilt?.toString() ?? '');
    _confirmed = widget.initial?.confirmed ?? true;
  }

  @override
  void dispose() {
    _number.dispose();
    _floors.dispose();
    _year.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final yearValue = int.tryParse(_year.text);
    final yearBelowHouse = yearValue != null &&
        widget.houseYearBuilt != null &&
        yearValue < widget.houseYearBuilt!;

    return AlertDialog(
      title: Text(widget.isCopy
          ? 'Копия подъезда'
          : (widget.initial?.id == null ? 'Новый подъезд' : 'Подъезд')),
      content: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: _number,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Номер подъезда *',
                  helperText: 'Обязательное поле портала. По нему к подъезду '
                      'привязываются лифты',
                  helperMaxLines: 3,
                ),
                validator: (v) => (v ?? '').trim().isEmpty
                    ? 'Укажите номер подъезда'
                    : null,
              ),
              const SizedBox(height: 10),
              TextFormField(
                controller: _floors,
                keyboardType: TextInputType.number,
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(3),
                ],
                decoration: const InputDecoration(
                  labelText: 'Этажность',
                  suffixText: 'эт.',
                ),
              ),
              const SizedBox(height: 10),
              TextFormField(
                controller: _year,
                keyboardType: TextInputType.number,
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(4),
                ],
                decoration: InputDecoration(
                  labelText: 'Год постройки',
                  suffixText: 'год',
                  helperMaxLines: 3,
                  helperText: widget.houseYearBuilt == null
                      ? 'Необязательное поле'
                      : 'Не меньше года дома (${widget.houseYearBuilt})',
                  helperStyle: yearBelowHouse
                      ? TextStyle(color: Colors.orange.shade800)
                      : null,
                ),
                onChanged: (_) => setState(() {}),
                validator: (v) {
                  final year = int.tryParse((v ?? '').trim());
                  if (year == null) return null;
                  if (year < 1600 || year > 2200) {
                    return 'Год от 1600 до 2200';
                  }
                  return null;
                },
              ),
              if (yearBelowHouse)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    'Портал отклоняет подъезд с годом меньше года дома '
                    '(SRV004047). Такой год в выгрузку не попадёт.',
                    style:
                        TextStyle(fontSize: 11, color: Colors.orange.shade800),
                  ),
                ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Информация подтверждена'),
                subtitle: const Text(
                    'Обязательное поле портала (колонка E листа «Подъезды»)',
                    style: TextStyle(fontSize: 11)),
                value: _confirmed,
                onChanged: (v) => setState(() => _confirmed = v),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Отмена')),
        FilledButton(
          onPressed: () {
            if (!(_formKey.currentState?.validate() ?? false)) return;
            Navigator.of(context).pop(Entrance(
              locationId: widget.locationId,
              number: _number.text.trim(),
              floors: int.tryParse(_floors.text.trim()),
              yearBuilt: int.tryParse(_year.text.trim()),
              confirmed: _confirmed,
            ));
          },
          child: const Text('Сохранить'),
        ),
      ],
    );
  }
}

/// Диалог лифта.
class _LiftDialog extends StatefulWidget {
  final Lift? initial;
  final int locationId;
  final List<Entrance> entrances;
  final bool isCopy;

  const _LiftDialog({
    required this.initial,
    required this.locationId,
    required this.entrances,
    this.isCopy = false,
  });

  @override
  State<_LiftDialog> createState() => _LiftDialogState();
}

class _LiftDialogState extends State<_LiftDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _factory;
  late final TextEditingController _life;
  String? _liftType;
  int? _entranceId;

  /// Тип лифта — лист «Тип лифта» шаблона МКД (НСИ_ТипЛифта).
  static const _liftTypes = ['Пассажирский', 'Грузовой', 'Грузопассажирский'];

  @override
  void initState() {
    super.initState();
    _factory =
        TextEditingController(text: widget.initial?.factoryNumber ?? '');
    _life = TextEditingController(
        text: widget.initial?.serviceLifeUntil?.toString() ?? '');
    _liftType = widget.initial?.liftType;
    _entranceId = widget.initial?.entranceId ??
        // Единственный подъезд подставляем сам: номер подъезда у лифта
        // обязателен, и в доме с одним подъездом выбор очевиден.
        (widget.entrances.length == 1 ? widget.entrances.first.id : null);
  }

  @override
  void dispose() {
    _factory.dispose();
    _life.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.isCopy
          ? 'Копия лифта'
          : (widget.initial?.id == null ? 'Новый лифт' : 'Лифт')),
      content: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: _factory,
                autofocus: true,
                decoration: InputDecoration(
                  labelText: 'Заводской номер *',
                  helperMaxLines: 3,
                  helperText: widget.isCopy
                      ? 'У копии номер пустой: он уникален в доме, и '
                          'выдумывать его нельзя'
                      : 'Обязательное поле портала. По нему к лифту '
                          'привязываются расширенные сведения',
                ),
                validator: (v) => (v ?? '').trim().isEmpty
                    ? 'Укажите заводской номер'
                    : null,
              ),
              const SizedBox(height: 4),
              // Тип лифта — строго из списка портала; «Свой вариант»
              // внутри компонента на случай, если портал добавил новый
              // тип раньше, чем обновился шаблон на сервере.
              SelectWithCustomInput(
                label: 'Тип лифта',
                value: _liftType,
                values: _liftTypes,
                hint: 'Лист «Тип лифта» шаблона МКД',
                onChanged: (v) => setState(() => _liftType = v),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: DropdownButtonFormField<int?>(
                  initialValue: _entranceId,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: 'Подъезд',
                    isDense: true,
                    border: const OutlineInputBorder(),
                    helperMaxLines: 3,
                    helperText: widget.entrances.isEmpty
                        ? 'Подъезды не заведены — сначала добавьте подъезд'
                        : 'Портал связывает лифт с подъездом по его номеру',
                    helperStyle: _entranceId == null
                        ? TextStyle(color: Colors.orange.shade800)
                        : null,
                  ),
                  items: [
                    const DropdownMenuItem(
                        value: null, child: Text('не указан')),
                    for (final e in widget.entrances)
                      DropdownMenuItem(
                          value: e.id, child: Text('Подъезд №${e.number}')),
                  ],
                  onChanged: (v) => setState(() => _entranceId = v),
                ),
              ),
              const SizedBox(height: 10),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: TextFormField(
                  controller: _life,
                  keyboardType: TextInputType.number,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(4),
                  ],
                  decoration: const InputDecoration(
                    labelText: 'Предельный срок эксплуатации',
                    suffixText: 'год',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  validator: (v) {
                    final year = int.tryParse((v ?? '').trim());
                    if (year == null) return null;
                    if (year < 1600 || year > 2200) {
                      return 'Год от 1600 до 2200';
                    }
                    return null;
                  },
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Отмена')),
        FilledButton(
          onPressed: () {
            if (!(_formKey.currentState?.validate() ?? false)) return;
            Navigator.of(context).pop(Lift(
              locationId: widget.locationId,
              entranceId: _entranceId,
              factoryNumber: _factory.text.trim(),
              liftType: _liftType,
              serviceLifeUntil: int.tryParse(_life.text.trim()),
            ));
          },
          child: const Text('Сохранить'),
        ),
      ],
    );
  }
}
