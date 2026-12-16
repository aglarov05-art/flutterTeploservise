import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/gis_details_models.dart';
import '../models/permission_key.dart';
import '../providers/connectivity_provider.dart';
import '../providers/offline_edit_permission.dart';
import '../services/gis_details_service.dart';
import '../services/permission_service.dart';
import '../services/realtime_event_bus.dart';
import '../utils/app_theme.dart';
import '../utils/error_message_mapper.dart';
import '../utils/network_errors.dart';
import '../utils/offline_write.dart';
import '../utils/realtime_screen_mixin.dart';
import '../widgets/ios_ui.dart';
import '../widgets/live_conflict_guard.dart';
import '../widgets/month_year_picker_dialog.dart';

const _reasonKey = 'gis_recalc_reason';
const _reasonTitle = 'Основание перерасчёта ЖКУ';
const _reasonHint = 'Если оставить поле пустым, при перерасчёте в раздел 5 '
    'попадёт «Корректировка начислений за ЖКУ».';

/// Дополнительные листы платёжного документа: «Неустойки и судебные
/// расходы», «ДПД», «Составляющие стоимости ЭЭ», «Платежные реквизиты».
///
/// Эти листы шаблона ПД выгружались пустыми: таких данных в приложении
/// не было. Основные начисления по услугам сюда не входят — они берутся
/// из самого платёжного документа.
class PdExtraScreen extends ConsumerStatefulWidget {
  final int documentId;
  final String documentTitle;

  /// Тип ПД: лист «ДПД» портал принимает только у документа с типом
  /// «Долговой», поэтому для «Текущего» раздел скрыт.
  final String? pdType;
  final Map<String, dynamic> initialDocument;

  const PdExtraScreen({
    super.key,
    required this.documentId,
    required this.documentTitle,
    this.pdType,
    this.initialDocument = const {},
  });

  @override
  ConsumerState<PdExtraScreen> createState() => _PdExtraScreenState();
}

/// Вид начисления — из выпадающего списка шаблона.
const _penaltyKinds = <String>[
  'Пени',
  'Штрафы',
  'Государственные пошлины',
  'Судебные издержки',
];

/// Составляющие стоимости электроэнергии — из выпадающего списка шаблона.
const _energyNames = <String>[
  'Стоимость электрической энергии (мощности)',
  'Услуги по передаче электрической энергии',
  'Сбытовая надбавка гарантирующего поставщика',
  'Иные услуги, являющиеся неотъемлемой частью процесса поставки '
      'электрической энергии потребителям',
];

/// Услуги приложения — ключ и русское название.
const _services = <String, String>{
  'heating': 'Отопление',
  'hot_water': 'Горячая вода',
  'maintenance': 'Содержание жилья',
  'waste': 'ТКО',
  'odn_water': 'ОДН вода',
  'odn_electricity': 'ОДН электричество',
};

class _PdExtraScreenState extends ConsumerState<PdExtraScreen>
    with RealtimeScreenMixin<PdExtraScreen> {
  final Map<String, List<PdExtraRow>> _rows = {};
  bool _loading = true;
  String? _error;
  final _missing = <String, String>{};
  int _request = 0;
  late Map<String, dynamic> _document = widget.initialDocument;

  bool get _isDebtDoc =>
      (_document['gis_pd_type'] ?? widget.pdType) == 'Долговой';

  Map<String, String> get _debtServices {
    final services = _document['gis_debt_services'];
    return services is Map && services.isNotEmpty
        ? Map<String, String>.from(services)
        : _services;
  }

  bool _allowed(String kind) => switch (kind) {
        'debts' => _isDebtDoc,
        'penalties' => !_isDebtDoc,
        'energy' => !_isDebtDoc && _document['gis_energy_allowed'] == true,
        'requisites' => true,
        _ => false,
      };

  // Старые несовместимые записи должны оставаться доступными для удаления.
  Iterable<String> get _kinds => _titles.keys.where(
      (kind) => _allowed(kind) || (_rows[kind]?.isNotEmpty ?? false));

  static const _titles = {
    'penalties': 'Неустойки и судебные расходы',
    'debts': 'Задолженность по периодам (ДПД)',
    'energy': 'Составляющие стоимости электроэнергии',
    'requisites': 'Платёжные реквизиты',
  };

  static const _icons = {
    'penalties': Icons.gavel_rounded,
    'debts': Icons.history_rounded,
    'energy': Icons.bolt_rounded,
    'requisites': Icons.account_balance_rounded,
  };

  Color _kindColor(BuildContext context, String kind) => switch (kind) {
        'penalties' => AppTheme.red(context),
        'debts' => AppTheme.orange(context),
        'energy' => AppTheme.systemIndigo,
        _ => AppTheme.accent(context),
      };

  bool _closedOnDelete = false;

  @override
  void initState() {
    super.initState();
    _load();
    subscribeRealtime(
      const {
        'gis_pd_penalty',
        'gis_pd_debt',
        'gis_pd_energy',
        'gis_pd_requisite',
        'gis_pd_service_status',
        'gis_pd_payment_notice',
        'payment_document',
      },
      where: (e) {
        if (e.isBulkReload) return true;
        if (e.affectsId(widget.documentId) || e.parentId == widget.documentId) {
          return true;
        }
        final docIdFromData =
            e.entityData?['payment_document_id'] ?? e.entityData?['document_id'];
        return docIdFromData == widget.documentId ||
            docIdFromData?.toString() == '${widget.documentId}';
      },
      readsFromServer: true,
      onEvents: (events) {
        final docDeleted = events.any(
          (e) =>
              e.entityType == 'payment_document' &&
              e.action == RealtimeAction.delete &&
              e.affectsId(widget.documentId),
        );
        if (docDeleted) {
          if (_closedOnDelete || !mounted) return;
          _closedOnDelete = true;
          _toast('Платёжный документ удалён на другом устройстве', error: true);
          if (Navigator.of(context).canPop()) Navigator.of(context).pop();
          return;
        }
        _load(silent: true);
      },
    );
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    if (!ref.read(permissionStateProvider).hasPermission(PermissionKey.accountRead)) {
      return;
    }
    final request = ++_request;
    final service = ref.read(gisDetailsServiceProvider);
    final rows = <String, List<PdExtraRow>>{};
    final missing = <String, String>{};
    // Если сеть прервалась посреди первого прогрева, остальные листы
    // документа всё равно можно открыть.
    Future<void> loadKind(String kind) async {
      try {
        rows[kind] = await service.getPdRows(kind, widget.documentId);
      } catch (e) {
        missing[kind] = isNetworkError(e)
            ? 'Лист ещё не загружен. Обновите данные при подключении.'
            : _message(e);
      }
    }
    var document = _document;
    Future<void> loadDocument() async {
      try {
        document = {...document, ...await service.getPdDocument(widget.documentId)};
      } catch (_) {
        // При потере связи оставляем последнюю версию из карточки ПД.
      }
    }
    await Future.wait([
      ..._titles.keys.map(loadKind),
      if (!ref.read(isOfflineProvider) &&
          (request > 1 || !document.containsKey(_reasonKey) ||
              !document.containsKey('gis_energy_allowed') ||
              serverVersionOf(document) == null))
        loadDocument(),
    ]);
    if (!mounted || request != _request) return;
    setState(() {
      _document = document;
      _rows
        ..clear()
        ..addAll(rows);
      _missing
        ..clear()
        ..addAll(missing);
      _error = rows.isEmpty && !document.containsKey(_reasonKey)
          ? missing.values.firstOrNull
          : null;
      _loading = false;
    });
  }

  String _message(Object error) {
    if (error is DioException) {
      final data = error.response?.data;
      if (data is Map && data['detail'] != null) return '${data['detail']}';
      return error.message ?? 'Ошибка сети';
    }
    return '$error';
  }

  void _toast(String text, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(text),
      backgroundColor: error ? AppTheme.red(context) : AppTheme.green(context),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final permissions = ref.watch(permissionStateProvider);
    if (!permissions.hasPermission(PermissionKey.accountRead)) {
      return Scaffold(
        appBar: AppBar(title: const Text('Дополнительные сведения ПД')),
        body: const Center(child: Text('Нет доступа к сведениям ПД')),
      );
    }
    final offline = ref.watch(isOfflineProvider);
    final canEdit = permissions.hasPermission(PermissionKey.accountUpdate) &&
        ref.watch(writeAccessProvider);
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Дополнительные сведения ПД'),
            Text(
              widget.documentTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w400,
                color: cs.onSurface.withAlpha(140),
              ),
            ),
          ],
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: IosCircleIconButton(
              icon: Icons.refresh_rounded,
              tooltip: 'Обновить',
              onPressed: _load,
            ),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? IosEmptyState(
                  icon: Icons.error_outline_rounded,
                  iconColor: AppTheme.red(context),
                  title: 'Ошибка загрузки',
                  subtitle: _error!,
                  action: FilledButton.icon(
                    onPressed: _load,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('Повторить'),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _load,
                  child: Center(
                    child: IosAdaptiveBody(
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 80),
                        children: [
                          if (!_isDebtDoc) _reasonCard(canEdit && !offline, offline),
                          IosGlassCard(
                              tintColor: AppTheme.accent(context),
                              margin: const EdgeInsets.only(bottom: 16),
                              padding: const EdgeInsets.all(14),
                              child: Row(
                                children: [
                                  IosSquircleIcon(
                                    icon: Icons.info_outline_rounded,
                                    color: AppTheme.accent(context),
                                    size: 32,
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Text(
                                      _isDebtDoc
                                          ? 'Долговой ПД принимает задолженность за 36 предыдущих месяцев. '
                                            'Пени и составляющие стоимости электроэнергии не выгружаются.'
                                          : 'ДПД доступен для долгового документа. '
                                            'Составляющие стоимости электроэнергии доступны для ЛС РСО '
                                            'с начислениями за электроснабжение.',
                                      style: TextStyle(
                                        fontSize: 13,
                                        height: 1.35,
                                        color: cs.onSurface.withAlpha(200),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          for (final kind in _kinds) ...[
                            _header(kind),
                            const SizedBox(height: 8),
                            if (!_allowed(kind))
                              Text('Эти записи несовместимы с ПД. Удалите их перед выгрузкой.',
                                  style: TextStyle(color: AppTheme.red(context))),
                            if (kind == 'requisites')
                              Text(_isDebtDoc
                                  ? 'Если получателей несколько, укажите номер реквизита в каждой строке ДПД.'
                                  : 'При нескольких получателях укажите номер реквизита для каждой '
                                    'неустойки и взноса. Приложение может направить текущие услуги '
                                    'одному получателю. Для передачи долга или аванса по нескольким '
                                    'реквизитам нужна форма 13.1.0.1 или новее.'),
                            const SizedBox(height: 8),
                            if (_missing.containsKey(kind))
                              Padding(
                                padding: const EdgeInsets.only(bottom: 16),
                                child: Text(_missing[kind]!),
                              )
                            else if ((_rows[kind] ?? []).isEmpty)
                              IosGlassCard(
                                margin: const EdgeInsets.only(bottom: 8),
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 16, vertical: 14),
                                child: Text(
                                  'Записей нет',
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    color: cs.onSurface.withAlpha(125),
                                  ),
                                ),
                              )
                            else
                              ...(_rows[kind] ?? [])
                                  .map((r) => _tile(kind, r, canEdit: canEdit, offline: offline)),
                            if (canEdit && _allowed(kind) && !_missing.containsKey(kind))
                              Padding(
                                padding: const EdgeInsets.only(top: 4, bottom: 18),
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: OutlinedButton.icon(
                                    icon: const Icon(Icons.add_rounded, size: 18),
                                    label: const Text('Добавить'),
                                    onPressed: () => _edit(kind),
                                  ),
                                ),
                              ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
    );
  }

  Widget _reasonCard(bool canEdit, bool offline) {
    final reason = _document[_reasonKey]?.toString().trim() ?? '';
    final known = _document.containsKey(_reasonKey);
    final version = serverVersionOf(_document);
    final editable = canEdit && known && version != null;
    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 16),
      child: ListTile(
        title: const Text(_reasonTitle, style: TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text([
          if (!known)
            'Обновите документ при подключении к серверу.'
          else if (reason.isEmpty)
            _reasonHint
          else
            reason,
          if (offline && known) 'Без сети доступен только просмотр.',
          if (canEdit && known && version == null)
            'Для изменения обновите документ.',
        ].join('\n')),
        trailing: editable ? const Icon(Icons.edit_outlined) : null,
        onTap: editable ? () => _editReason(reason, version) : null,
      ),
    );
  }

  Future<void> _editReason(String reason, String version) async {
    final saved = await showDialog<Map<String, dynamic>>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _RecalcReasonDialog(
        id: widget.documentId,
        initial: reason,
        version: version,
      ),
    );
    if (!mounted || saved == null) return;
    setState(() {
      ++_request;
      _document = {..._document, ...saved};
    });
    _toast('Основание перерасчёта сохранено');
    await _load(silent: true);
  }

  Widget _header(String kind) {
    final cs = Theme.of(context).colorScheme;
    final color = _kindColor(context, kind);
    final count = (_rows[kind] ?? []).length;
    return Row(
      children: [
        IosSquircleIcon(icon: _icons[kind]!, color: color, size: 30),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            _titles[kind]!,
            style: TextStyle(
              fontSize: 15.5,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.2,
              color: cs.onSurface,
            ),
          ),
        ),
        IosStatusPill(label: '$count', color: color),
      ],
    );
  }

  Widget _tile(String kind, PdExtraRow row, {required bool canEdit, required bool offline}) {
    final cs = Theme.of(context).colorScheme;
    final subtitle = <String>[];
    if (kind == 'penalties' && (row.data['reason'] ?? '').toString().isNotEmpty) {
      subtitle.add('${row.data['reason']}');
    }
    if (kind == 'debts' && row.data['period_date'] != null) {
      final period = '${row.data['period_date']}'.split('-');
      if (period.length >= 2) subtitle.add('${period[1]}.${period[0]}');
    }
    if (kind == 'requisites') {
      if (_document['gis_has_capital'] == true &&
          row.data['number'] == _document['gis_capital_requisite']) {
        subtitle.add('Взнос на капитальный ремонт');
      }
      if ((row.data['bik'] ?? '').toString().isNotEmpty) {
        subtitle.add('БИК ${row.data['bik']}');
      }
      if ((row.data['account_number'] ?? '').toString().isNotEmpty) {
        subtitle.add('счёт ${row.data['account_number']}');
      }
    }
    if (row.data['requisite_number'] != null) {
      subtitle.add('Реквизит ${row.data['requisite_number']}');
    }
    final pending = row.data['_local_pending'] == true;
    if (pending) subtitle.add('Ожидает отправки');
    final title = kind == 'debts'
        ? (_debtServices[row.title] ?? row.title)
        : row.title;

    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 8),
      onTap: canEdit && _allowed(kind) ? () => _edit(kind, row) : null,
      padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurface,
                  ),
                ),
                if (subtitle.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    subtitle.join(' · '),
                    style: TextStyle(
                      fontSize: 12.5,
                      color: cs.onSurface.withAlpha(140),
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (row.amount != null) ...[
            const SizedBox(width: 8),
            Text(
              '${row.amount!.toStringAsFixed(2)} ₽',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 14.5,
                color: _kindColor(context, kind),
              ),
            ),
          ],
          if (canEdit && (_allowed(kind) || (!offline && !pending && (row.id ?? 0) > 0)))
            PopupMenuButton<String>(
              icon: Icon(Icons.more_horiz_rounded, color: cs.onSurface.withAlpha(150)),
              onSelected: (value) {
                if (value == 'edit') _edit(kind, row);
                if (value == 'delete') _delete(kind, row);
              },
              itemBuilder: (_) => [
                if (_allowed(kind))
                  const PopupMenuItem(value: 'edit', child: Text('Изменить')),
                if (!offline && !pending && (row.id ?? 0) > 0)
                  const PopupMenuItem(value: 'delete', child: Text('Удалить')),
              ],
            ),
        ],
      ),
    );
  }

  Future<void> _edit(String kind, [PdExtraRow? row]) async {
    final amount = TextEditingController(
        text: row?.amount?.toString() ?? '');
    final reason =
        TextEditingController(text: '${row?.data['reason'] ?? ''}');
    final requisite = TextEditingController(
        text: '${row?.data['requisite_number'] ?? ''}');
    final number = TextEditingController(text: '${row?.data['number'] ?? ''}');
    final hasCapital = _document['gis_has_capital'] == true;
    var forCapital = row != null && row.data['number'] == _document['gis_capital_requisite'];
    final bik = TextEditingController(text: '${row?.data['bik'] ?? ''}');
    final account =
        TextEditingController(text: '${row?.data['account_number'] ?? ''}');
    var penaltyKind = '${row?.data['kind'] ?? _penaltyKinds.first}';
    var energyName = '${row?.data['name'] ?? _energyNames.first}';
    final services = _debtServices;
    var service = '${row?.data['service'] ?? services.keys.first}';
    DateTime? period = row?.data['period_date'] == null
        ? null
        : DateTime.tryParse('${row!.data['period_date']}');

    final month = DateTime.tryParse('${_document['period_date']}');
    String? error;
    String? validate() {
      if (!_allowed(kind)) return 'Эта запись несовместима с ПД';
      if (kind == 'penalties') {
        if (!_penaltyKinds.contains(penaltyKind)) return 'Выберите вид начисления';
        if (reason.text.trim().isEmpty) return 'Укажите основание начислений';
        if (reason.text.trim().runes.length > 1000) {
          return 'Основание начислений не должно превышать 1000 символов';
        }
      }
      if (kind == 'debts') {
        if (!services.containsKey(service)) return 'Выберите услугу ДПД';
        if (period == null) return 'Укажите период задолженности';
        if (month == null) return 'Обновите документ для проверки расчётного месяца';
        final months = (month.year - period!.year) * 12 + month.month - period!.month;
        if (months < 1 || months > 36) {
          return 'Выберите один из 36 месяцев до расчётного месяца ПД';
        }
      }
      if (kind == 'energy' && !_energyNames.contains(energyName)) {
        return 'Выберите составляющую стоимости ЭЭ';
      }
      if (kind == 'requisites') {
        if (number.text.trim().isEmpty) return 'Укажите номер реквизита';
        if (number.text.trim().runes.length > 255) return 'Номер реквизита слишком длинный';
        if ((_rows['requisites'] ?? []).any(
            (r) => r.id != row?.id && r.data['number'] == number.text.trim())) {
          return 'Номер реквизита уже используется в этом ПД';
        }
        if (bik.text.trim().isEmpty != account.text.trim().isEmpty) {
          return 'Заполните БИК и расчётный счёт вместе или оставьте оба поля пустыми';
        }
        if (bik.text.trim().isNotEmpty && !RegExp(r'^[0-9]{9}$').hasMatch(bik.text.trim())) {
          return 'БИК должен содержать 9 цифр';
        }
        if (account.text.trim().isNotEmpty && !RegExp(r'^[0-9]{20}$').hasMatch(account.text.trim())) {
          return 'Расчётный счёт должен содержать 20 цифр';
        }
      }
      if ((kind == 'penalties' || kind == 'debts') &&
          (_rows['requisites']?.length ?? 0) > 1 && requisite.text.trim().isEmpty) {
        return 'При нескольких реквизитах укажите номер получателя';
      }
      if (requisite.text.trim().isNotEmpty &&
          !(_rows['requisites'] ?? []).any((r) => r.data['number'] == requisite.text.trim())) {
        return 'Реквизит с таким номером не найден в этом ПД';
      }
      if (amount.text.trim().isEmpty) return 'Укажите сумму';
      if (!RegExp(r'^-?[0-9]{1,8}(?:[.,][0-9]{1,2})?$').hasMatch(amount.text.trim())) {
        return 'Укажите сумму с точностью до копеек, до 8 цифр до запятой';
      }
      return null;
    }

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) => AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppTheme.dialogCornerRadius),
          ),
          title: Text(_titles[kind]!, style: const TextStyle(fontSize: 16)),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (kind == 'penalties') ...[
                  DropdownButtonFormField<String>(
                    initialValue: _penaltyKinds.contains(penaltyKind) ? penaltyKind : null,
                    isExpanded: true,
                    decoration:
                        const InputDecoration(labelText: 'Вид начисления *'),
                    items: [
                      for (final k in _penaltyKinds)
                        DropdownMenuItem(value: k, child: Text(k)),
                    ],
                    onChanged: (v) => setDialog(() => penaltyKind = v!),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: reason,
                    maxLines: 2,
                    decoration: const InputDecoration(
                        labelText: 'Основания начислений *'),
                  ),
                ],
                if (kind == 'debts') ...[
                  DropdownButtonFormField<String>(
                    initialValue: services.containsKey(service) ? service : null,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Услуга *'),
                    items: [
                      for (final e in services.entries)
                        DropdownMenuItem(value: e.key, child: Text(e.value)),
                    ],
                    onChanged: (v) => setDialog(() => service = v!),
                  ),
                  const SizedBox(height: 8),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Период задолженности *',
                        style: TextStyle(fontSize: 14)),
                    subtitle: Text(period == null
                        ? 'не указан'
                        : '${period!.month.toString().padLeft(2, '0')}.'
                            '${period!.year}'),
                    trailing: const Icon(Icons.calendar_today_rounded, size: 18),
                    onTap: () async {
                      final picked = await showMonthYearPickerDialog(
                        context: ctx,
                        initialDate: period ?? (month == null
                            ? DateTime.now() : DateTime(month.year, month.month - 1)),
                        firstYear: 2000,
                        lastYear: 2100,
                        title: 'Период задолженности',
                      );
                      if (picked != null) {
                        // Период — всегда первое число месяца.
                        setDialog(() =>
                            period = DateTime(picked.year, picked.month, 1));
                      }
                    },
                  ),
                ],
                if (kind == 'energy')
                  DropdownButtonFormField<String>(
                    initialValue: _energyNames.contains(energyName) ? energyName : null,
                    isExpanded: true,
                    decoration: const InputDecoration(
                        labelText: 'Наименование составляющей *'),
                    items: [
                      for (final n in _energyNames)
                        DropdownMenuItem(
                          value: n,
                          child:
                              Text(n, style: const TextStyle(fontSize: 12)),
                        ),
                    ],
                    onChanged: (v) => setDialog(() => energyName = v!),
                  ),
                if (kind == 'requisites') ...[
                  TextField(
                    controller: number,
                    decoration: const InputDecoration(
                      labelText: 'Номер реквизита *',
                      helperText: 'БИК и счёт по умолчанию берутся у организации',
                      helperMaxLines: 2,
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: bik,
                    decoration: const InputDecoration(labelText: 'БИК банка'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: account,
                    decoration:
                        const InputDecoration(labelText: 'Расчётный счёт'),
                  ),
                  if (hasCapital)
                    CheckboxListTile(
                      value: forCapital,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Получатель взноса на капитальный ремонт'),
                      onChanged: (value) => setDialog(() => forCapital = value == true),
                    ),
                ],
                const SizedBox(height: 10),
                TextField(
                  controller: amount,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: kind == 'requisites'
                        ? 'Сумма к оплате, ₽ *'
                        : 'Сумма, ₽ *',
                  ),
                ),
                if (kind != 'requisites' && kind != 'energy') ...[
                  const SizedBox(height: 10),
                  TextField(
                    controller: requisite,
                    decoration: const InputDecoration(
                        labelText: 'Номер платёжного реквизита',
                        helperText: 'Обязателен при нескольких получателях',
                        helperMaxLines: 2),
                  ),
                ],
                if (error != null)
                  Text(error!, style: TextStyle(color: AppTheme.red(context))),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('Отмена')),
            FilledButton(
                onPressed: () {
                  final message = validate();
                  if (message != null) {
                    setDialog(() => error = message);
                    return;
                  }
                  Navigator.of(ctx).pop(true);
                },
                child: const Text('Сохранить')),
          ],
        ),
      ),
    );
    if (saved != true || !mounted) return;
    if (!ref.read(permissionStateProvider).hasPermission(PermissionKey.accountUpdate) ||
        !ref.read(writeAccessProvider)) {
      _toast('Нет доступа к изменению документа', error: true);
      return;
    }

    final value = double.parse(amount.text.trim().replaceAll(',', '.'));
    String? optional(String raw) => raw.trim().isEmpty ? null : raw.trim();
    final data = <String, dynamic>{
      if (kind == 'penalties') ...{
        'kind': penaltyKind,
        'reason': reason.text.trim(),
        'amount': value,
      },
      if (kind == 'debts') ...{
        'service': service,
        'period_date': period!.toIso8601String().split('T').first,
        'amount': value,
      },
      if (kind == 'energy') ...{'name': energyName, 'amount': value},
      if (kind == 'requisites') ...{
        'number': number.text.trim(),
        if (hasCapital) 'for_capital': forCapital,
        'bik': optional(bik.text),
        'account_number': optional(account.text),
        'amount': value,
      },
      if (kind == 'penalties' || kind == 'debts')
        'requisite_number': optional(requisite.text),
    };

    try {
      final api = ref.read(gisDetailsServiceProvider);
      final result = row?.id == null
          ? await api.createPdRow(kind, widget.documentId, data)
          : await api.updatePdRow(kind, row!.id!, data);
      if (!mounted) return;
      await _load();
      _toast(result.data['_local_pending'] == true ? offlineSavedMessage : 'Сохранено');
    } catch (e) {
      _toast(_message(e), error: true);
    }
  }

  Future<void> _delete(String kind, PdExtraRow row) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTheme.dialogCornerRadius),
        ),
        title: Text('Удалить «${row.title}»?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Отмена')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.red(ctx)),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    if (ref.read(isOfflineProvider) || row.data['_local_pending'] == true ||
        !ref.read(permissionStateProvider).hasPermission(PermissionKey.accountUpdate)) {
      return;
    }
    try {
      await ref.read(gisDetailsServiceProvider).deletePdRow(kind, row.id!);
      if (!mounted) return;
      await _load();
      _toast('Удалено');
    } catch (e) {
      _toast(_message(e), error: true);
    }
  }
}

class _RecalcReasonDialog extends ConsumerStatefulWidget {
  final int id;
  final String initial;
  final String version;

  const _RecalcReasonDialog({
    required this.id,
    required this.initial,
    required this.version,
  });

  @override
  ConsumerState<_RecalcReasonDialog> createState() => _RecalcReasonDialogState();
}

class _RecalcReasonDialogState extends ConsumerState<_RecalcReasonDialog> {
  late final _text = TextEditingController(text: widget.initial);
  late final LiveConflictController _guard;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _guard = LiveConflictController(
      entityType: 'payment_document',
      entityId: widget.id,
      initialVersion: widget.version,
      detectChanges: true,
      readCurrentValues: () => {_reasonKey: _text.text},
      reloadSnapshot: () => ref.read(gisDetailsServiceProvider).getPdDocument(widget.id),
      onSilentPatchCleanField: (key, value) {
        if (key == _reasonKey) _text.text = value?.toString() ?? '';
      },
      onAcceptServerData: (data) {
        if (data.containsKey(_reasonKey)) {
          _text.text = data[_reasonKey]?.toString() ?? '';
        }
      },
    )..attach(ref.read(realtimeEventBusProvider));
  }

  @override
  void dispose() {
    _guard.dispose();
    _text.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final permissions = ref.read(permissionStateProvider);
    if (_saving || _guard.hasWarning || ref.read(isOfflineProvider) ||
        !ref.read(writeAccessProvider) ||
        !permissions.hasPermission(PermissionKey.accountRead) ||
        !permissions.hasPermission(PermissionKey.accountUpdate)) {
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final saved = await ref.read(gisDetailsServiceProvider).saveRecalcReason(
        widget.id,
        _text.text,
        version: _guard.baseVersion!,
      );
      if (mounted) Navigator.pop(context, saved);
    } catch (e) {
      if (!mounted) return;
      if (!_guard.handleHttpConflict(e)) {
        _error = isNetworkError(e)
            ? 'Не удалось подтвердить сохранение. Ввод сохранён в окне. '
                'Повторите после восстановления связи.'
            : ErrorMessageMapper.map(e);
      }
      setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final permissions = ref.watch(permissionStateProvider);
    final canRead = permissions.hasPermission(PermissionKey.accountRead);
    final canEdit = canRead && permissions.hasPermission(PermissionKey.accountUpdate);
    final offline = ref.watch(isOfflineProvider);
    final writable = canEdit && !offline && ref.watch(writeAccessProvider);
    return ListenableBuilder(
      listenable: _guard,
      builder: (ctx, _) => PopScope(
        canPop: !_saving && !_guard.isDirty,
        child: AlertDialog(
          title: const Text(_reasonTitle),
          scrollable: true,
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (canRead) ...[
                LiveConflictBanner(controller: _guard, entityLabel: 'Карточка ПД'),
                TextField(
                  controller: _text,
                  readOnly: !writable || _saving || _guard.isDeletedRemotely,
                  onChanged: (_) => setState(() => _guard.markDirty(_reasonKey)),
                  minLines: 2,
                  maxLines: 5,
                  decoration: const InputDecoration(hintText: 'Укажите основание'),
                ),
                const SizedBox(height: 8),
                const Text(_reasonHint, style: TextStyle(fontSize: 13)),
              ],
              if (!canEdit)
                const Text('Нет права на изменение документа.')
              else if (offline)
                const Text('Ввод останется в окне. Сохраните его при подключении.'),
              if (_error != null)
                Text(_error!, style: TextStyle(color: AppTheme.red(context))),
            ],
          ),
          actions: [
            TextButton(
              onPressed: _saving ? null : () => Navigator.pop(context),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: writable && !_saving && !_guard.hasWarning && _guard.isDirty
                  ? _save
                  : null,
              child: const Text('Сохранить'),
            ),
          ],
        ),
      ),
    );
  }
}
