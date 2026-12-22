import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/meter_models.dart';
import '../models/permission_key.dart';
import '../providers/connectivity_provider.dart';
import '../services/base_api_service.dart';
import '../services/permission_service.dart';
import '../services/resource_billing_service.dart';
import '../services/tenant_service.dart';
import '../utils/app_theme.dart';
import '../utils/error_message_mapper.dart';
import '../utils/meter_number.dart';
import '../widgets/house_selection_dialog.dart';
import '../widgets/ios_ui.dart';
import '../widgets/month_year_picker_dialog.dart';
import 'accountant_help_screen.dart';

const resourceRuleKinds = {
  'tariff': 'Ресурсный тариф',
  'normative': 'Норматив',
  'policy': 'Режим начисления',
};
const ownerRuleLabels = {
  'inherit': 'Наследовать правило',
  'strict': 'Требовать уточнение данных',
  'zero': 'Только при нуле проживающих',
  'zero_or_unknown': 'При нуле или отсутствии данных',
};
const currentGapLabels = {
  'inherit': 'Наследовать срок',
  '0': 'Только контрольное показание',
  '1': 'Пропуск до 1 месяца',
  '2': 'Пропуск до 2 месяцев',
  '3': 'Пропуск до 3 месяцев',
};

const _fixedResources = {
  'heating': 'heat',
  'hot_water': 'hot_water',
  'waste': 'waste',
  'odn_electricity': 'electricity',
  'odn_water': 'cold_water',
};
const _extraResources = {'cold_water', 'gas', 'electricity', 'wastewater'};
const _bases = {
  'residents': 'Количество проживающих',
  'area': 'Общая площадь помещения',
  'heated_area': 'Отапливаемая площадь',
  'common_area': 'Площадь общего имущества',
};
const houseModeLabels = {
  'individual': 'Индивидуальный расчёт',
  'odpu': 'По ОДПУ в отопительный сезон',
  'soi_actual': 'СОИ по факту ОДПУ',
  'soi_norm': 'СОИ по нормативу',
};

String billingUnit(String resource) =>
    resource == 'waste' ? 'м³' : MeterUiHelper.defaultUnitLabel(resource);

/// Форма создаёт новую версию. История нужна для проверки конкурентных
/// изменений на сервере и для выбора ресурса динамической услуги.
class ResourceRuleForm extends ConsumerStatefulWidget {
  final String kind;
  final int? accountId;
  final Map<String, String> services;
  final List<BillingRow> history;
  const ResourceRuleForm({
    super.key,
    required this.kind,
    required this.services,
    required this.history,
    this.accountId,
  });

  @override
  ConsumerState<ResourceRuleForm> createState() => _ResourceRuleFormState();
}

class _ResourceRuleFormState extends ConsumerState<ResourceRuleForm> {
  final _form = GlobalKey<FormState>();
  final _session = TenantService.sessionGeneration;
  final _values = <String, String>{};
  final _months = <int>{};
  DateTime _from = DateTime.now().copyWith(day: 1);
  DateTime? _to;
  int? _location;
  String _locationName = 'Все дома';
  String _service = 'heating', _resource = 'heat';
  String _houseMode = 'individual', _basis = 'area', _policy = 'auto';
  String _ownersMode = 'inherit', _currentGap = 'inherit';
  bool _withDirectVolume = false;
  int _zones = 1;
  bool _twoPart = false,
      _noTechnical = false,
      _coldOnly = false,
      _saving = false;
  String? _error;

  bool get _tariff => widget.kind == 'tariff';
  bool get _norm => widget.kind == 'normative';
  bool get _soi => _service == 'odn_water' || _service == 'odn_electricity';
  String get _unit => billingUnit(_resource);
  bool get _ownersEligible =>
      !_soi && _resource != 'heat' && _policy != 'exempt';
  bool get _gapEligible => !_soi && _resource != 'waste' && _policy != 'exempt';
  bool get _directEligible =>
      widget.accountId != null &&
      _policy == 'exempt' &&
      !_soi &&
      const {'cold_water', 'electricity'}.contains(_mappedResource(_service));
  bool get _direct => _directEligible && _withDirectVolume;
  bool get _allowCoefficient =>
      !_soi &&
      const {'cold_water', 'hot_water', 'electricity'}.contains(_resource);
  List<String> get _basesForService => _soi
      ? ['common_area']
      : switch (_resource) {
          'heat' => ['area', 'heated_area'],
          'waste' => ['area', 'residents'],
          _ => ['residents'],
        };

  String? _mappedResource(String service) {
    if (_fixedResources.containsKey(service)) return _fixedResources[service];
    if (_extraResources.contains(service)) return service;
    return widget.history
        .where((r) => r['service'] == service && r['resource'] != null)
        .firstOrNull?['resource'];
  }

  void _switchService(String service) {
    _service = service;
    _resource = _mappedResource(service) ?? 'cold_water';
    _houseMode = _soi ? 'soi_actual' : 'individual';
    _policy = 'auto';
    _resetInputs();
  }

  void _resetInputs() {
    _basis = _basesForService.first;
    _zones = 1;
    _twoPart = _noTechnical = _coldOnly = _withDirectVolume = false;
    _ownersMode = _currentGap = 'inherit';
    _error = null;
    _months.clear();
    _values.clear();
  }

  Future<void> _month(bool end) async {
    final picked = await showMonthYearPickerDialog(
      context: context,
      initialDate: end ? _to ?? _from : _from,
      title: end ? 'Последний месяц действия' : 'Начало действия',
    );
    if (!mounted || picked == null) return;
    setState(() {
      if (end) {
        _to = DateTime(picked.year, picked.month + 1, 0);
      } else {
        _from = picked;
      }
    });
  }

  Widget _choice(
    String label,
    String selected,
    Map<String, String> labels,
    ValueChanged<String> change,
  ) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: DropdownButtonFormField<String>(
      key: ValueKey((label, selected)),
      initialValue: selected,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
      ),
      items: [
        for (final e in labels.entries)
          DropdownMenuItem(
            value: e.key,
            child: Text(e.value, overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: (v) {
        if (v != null) setState(() => change(v));
      },
    ),
  );

  Widget _input(
    String key,
    String label, {
    String? initial,
    bool optional = false,
  }) {
    final text = key == 'reason' || key == 'category';
    final integer = key == 'owners_count';
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextFormField(
        key: ValueKey(key),
        initialValue: initial,
        maxLines: key == 'reason' ? 3 : 1,
        keyboardType: text
            ? TextInputType.text
            : TextInputType.numberWithOptions(decimal: !integer),
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
          errorMaxLines: 2,
        ),
        validator: (raw) {
          final s = raw?.trim() ?? '';
          if (s.isEmpty) return optional ? null : 'Заполните поле';
          if (text) {
            final limit = key == 'reason' ? 2000 : 100;
            return s.length > limit ? 'Не больше $limit символов' : null;
          }
          if (!RegExp(
            r'^(?:\d+|\d{1,3}(?:[ \u00a0\u202f]\d{3})+)(?:[.,]\d{1,7})?$',
          ).hasMatch(s)) {
            return 'Введите число с точностью до 7 знаков после запятой';
          }
          final n = MeterNumber.tryParse(s);
          if (n == null ||
              (key == 'direct_volume' ? n.isNegative : !n.isPositive) ||
              integer && !RegExp(r'^[1-9][0-9]*$').hasMatch(s)) {
            return integer
                ? 'Укажите целое число больше нуля'
                : 'Укажите положительное число до 7 знаков после запятой';
          }
          if (integer && int.parse(s) > 2147483647) {
            return 'Слишком большое число';
          }
          if (key == 'coefficient' && n < MeterNumber.one) {
            return 'Коэффициент не может быть меньше 1';
          }
          return null;
        },
        onSaved: (raw) {
          final s = raw?.trim() ?? '';
          if (s.isNotEmpty) {
            _values[key] = text ? s : MeterNumber.parse(s).toApiString();
          }
        },
      ),
    );
  }

  List<Widget> _tariffFields() => [
    if (_soi || _resource == 'heat')
      _choice('Способ начисления', _houseMode, {
        for (final k
            in _soi ? ['soi_actual', 'soi_norm'] : ['individual', 'odpu'])
          k: houseModeLabels[k]!,
      }, (v) => _houseMode = v),
    if (_resource == 'electricity' && !_soi)
      _choice('Тарифные зоны', '$_zones', const {
        '1': 'Одна зона',
        '2': 'Т1 и Т2',
        '3': 'Т1, Т2 и Т3',
      }, (v) => _zones = int.parse(v)),
    if (_resource == 'hot_water')
      SwitchListTile.adaptive(
        contentPadding: EdgeInsets.zero,
        title: const Text('Два компонента ГВС'),
        value: _twoPart,
        onChanged: (v) => setState(() => _twoPart = v),
      ),
    _input(
      'rate',
      '${_twoPart
          ? 'Вода'
          : _zones > 1
          ? 'Т1'
          : 'Цена'}, ₽/$_unit',
    ),
    if (_zones > 1) ...[
      _input('rate_t2', 'Т2, ₽/$_unit'),
      if (_zones > 2) _input('rate_t3', 'Т3, ₽/$_unit'),
      _input('single_rate', 'Без зон для норматива, ₽/$_unit'),
    ],
    if (_twoPart) ...[
      _input('heat_rate', 'Тепловая энергия, ₽/Гкал'),
      _input('heat_norm', 'Подогрев, Гкал/м³'),
    ],
  ];

  List<Widget> _normFields() => [
    _choice('База норматива', _basis, {
      for (final k in _basesForService) k: _bases[k]!,
    }, (v) => _basis = v),
    _input(
      'value',
      'Норматив, $_unit/${_basis == 'residents' ? 'чел.' : 'м²'} в месяц',
    ),
    if (_soi) _input('common_area', 'Площадь общего имущества, м²'),
    if (_allowCoefficient)
      _input('coefficient', 'Повышающий коэффициент', initial: '1'),
    if (_resource == 'heat') ...[
      const Text(
        'Месяцы отопительного сезона',
        style: TextStyle(fontWeight: FontWeight.w600),
      ),
      const Text(
        'Оставьте выбор пустым для равномерной оплаты. Введите утверждённый месячный норматив.',
      ),
      Wrap(
        spacing: 6,
        children: [
          for (var m = 1; m <= 12; m++)
            FilterChip(
              label: Text(kRussianMonthsShort[m - 1]),
              selected: _months.contains(m),
              onSelected: (on) => setState(() {
                if (on) {
                  _months.add(m);
                } else {
                  _months.remove(m);
                }
              }),
            ),
        ],
      ),
    ],
  ];

  List<Widget> _policyFields() => [
    _choice(
      'Режим расчёта',
      _policy,
      {
        for (final e in billingPolicyLabels.entries)
          if ((!_soi || e.key == 'auto' || e.key == 'exempt') &&
              (e.key != 'forced_meter' ||
                  widget.accountId != null && _resource != 'waste'))
            e.key: e.value,
      },
      (v) {
        _policy = v;
        _withDirectVolume = false;
      },
    ),
    if (_gapEligible) ...[
      _choice(
        'Текущие показания после пропуска',
        _currentGap,
        currentGapLabels,
        (v) => _currentGap = v,
      ),
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Text(
          _currentGap == 'inherit' || _currentGap == '0'
              ? 'Без явного разрешения зачёт среднего возможен только по контрольному показанию.'
              : 'При коротком пропуске сервер проверит текущее показание и зачтёт ранее начисленное среднее. При расхождениях потребуется проверка.',
        ),
      ),
    ],
    if (_ownersEligible) ...[
      _choice(
        'Расчёт по собственникам',
        _ownersMode,
        ownerRuleLabels,
        (v) => _ownersMode = v,
      ),
      if (_ownersMode == 'zero' || _ownersMode == 'zero_or_unknown') ...[
        _input('owners_count', 'Число собственников'),
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text(
            _ownersMode == 'zero_or_unknown'
                ? 'Применяется и к жилым помещениям с неизвестным числом проживающих. Проверьте основание для всех выбранных счетов.'
                : 'Используется для жилых помещений при нуле проживающих. Неизвестное число требует уточнения.',
          ),
        ),
      ],
    ],
    if (_directEligible) ...[
      SwitchListTile.adaptive(
        contentPadding: EdgeInsets.zero,
        title: const Text('Прямой договор с РСО'),
        subtitle: const Text(
          'Передать физический объём ХВС или электроэнергии для баланса дома без начисления по этому ЛС.',
        ),
        value: _withDirectVolume,
        onChanged: (v) => setState(() => _withDirectVolume = v),
      ),
      if (_direct) ...[
        _input('direct_volume', 'Объём по договору, $_unit'),
        Text(
          'Действует только за ${formatMonthYearRu(_from)}. Нулевой расход укажите явно.',
        ),
      ],
    ],
    if (_allowCoefficient)
      SwitchListTile.adaptive(
        contentPadding: EdgeInsets.zero,
        title: const Text('Есть акт о невозможности установки ИПУ'),
        subtitle: const Text('Повышающий коэффициент не применяется'),
        value: _noTechnical,
        onChanged: (v) => setState(() => _noTechnical = v),
      ),
    if (_resource == 'wastewater')
      SwitchListTile.adaptive(
        contentPadding: EdgeInsets.zero,
        title: const Text('Только холодное водоснабжение'),
        value: _coldOnly,
        onChanged: (v) => setState(() => _coldOnly = v),
      ),
    _input('reason', 'Основание и реквизиты документа'),
  ];

  Future<void> _save() async {
    if (_saving || !_form.currentState!.validate()) return;
    if (!_direct && _to != null && _to!.isBefore(_from)) {
      setState(() => _error = 'Последний месяц раньше начала действия');
      return;
    }
    if (_soi && _norm && _location == null) {
      setState(() => _error = 'Выберите дом для норматива СОИ');
      return;
    }
    _values.clear();
    _form.currentState!.save();
    final command = <String, dynamic>{
      'kind': widget.kind,
      'service': _service,
      'location_id': ?_location,
      'account_id': ?widget.accountId,
      'effective_from': billingDate(_from),
      if (_direct)
        'effective_to': billingDate(DateTime(_from.year, _from.month + 1, 0))
      else if (_to != null)
        'effective_to': billingDate(_to!),
      if (_norm || _tariff) 'resource': _resource,
      if (_tariff) 'house_mode': _houseMode,
      if (_norm) ...{
        'basis': _basis,
        'coefficient': _values['coefficient'] ?? '1',
        if (_months.isNotEmpty) 'months': _months.toList()..sort(),
      } else if (!_tariff) ...{
        'mode': _policy,
        if (_ownersEligible && _ownersMode != 'inherit')
          'owners_mode': _ownersMode,
        if (_gapEligible && _currentGap != 'inherit')
          'current_gap_months': int.parse(_currentGap),
        'no_technical_possibility': _noTechnical,
        'cold_only': _coldOnly,
      },
      ..._values,
      if (_values.containsKey('owners_count'))
        'owners_count': int.parse(_values['owners_count']!),
    };
    setState(() {
      _error = null;
      _saving = true;
    });
    try {
      if (TenantService.sessionGeneration != _session) {
        throw const FormatException();
      }
      await ResourceBillingService(
        ref.read(dioProvider),
      ).addRule(command, widget.history);
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = ErrorMessageMapper.map(e);
          _saving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final canWrite = ref
        .watch(permissionStateProvider)
        .hasPermission(PermissionKey.accountCreate);
    final offline = ref.watch(isOfflineProvider);
    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        appBar: AppBar(
          title: Text(resourceRuleKinds[widget.kind]!),
          actions: [
            if (!_saving) const AccountantHelpButton(AccountantTopic.tariffs),
          ],
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(14),
              child: IosGlassCard(
                padding: const EdgeInsets.all(14),
                child: AbsorbPointer(
                  absorbing: _saving,
                  child: Form(
                    key: _form,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _choice(
                          'Услуга в квитанции',
                          _service,
                          widget.services,
                          _switchService,
                        ),
                        if (!_fixedResources.containsKey(_service)) ...[
                          if (_tariff || _norm)
                            _choice(
                              'Ресурс',
                              _resource,
                              {
                                for (final r
                                    in _mappedResource(_service) != null
                                        ? [_resource]
                                        : _extraResources.toList())
                                  r: MeterUiHelper.resourceLabel(r),
                              },
                              (v) {
                                _resource = v;
                                _resetInputs();
                              },
                            ),
                          const Text(
                            'Дополнительная услуга начисляется только подключённым лицевым счетам.',
                          ),
                        ],
                        if (widget.accountId == null)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(_locationName),
                            leading: const Icon(Icons.apartment),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () => showPagedHouseFilter(
                              context,
                              selectedId: _location,
                              onSelect: (id, name) => setState(() {
                                _location = id;
                                _locationName = name;
                              }),
                            ),
                          )
                        else
                          Text('Только для ЛС №${widget.accountId}'),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            '${_direct ? 'Только за' : 'С'} ${formatMonthYearRu(_from)}',
                          ),
                          leading: const Icon(Icons.date_range),
                          onTap: () => _month(false),
                        ),
                        if (!_direct)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                              _to == null
                                  ? 'Без срока окончания'
                                  : 'По ${formatMonthYearRu(_to!)}',
                            ),
                            leading: const Icon(Icons.event),
                            onTap: () => _month(true),
                            trailing: _to == null
                                ? null
                                : IconButton(
                                    icon: const Icon(Icons.clear),
                                    onPressed: () => setState(() => _to = null),
                                  ),
                          ),
                        const Divider(height: 24),
                        KeyedSubtree(
                          key: ValueKey((_service, _resource)),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (_tariff)
                                ..._tariffFields()
                              else if (_norm)
                                ..._normFields()
                              else
                                ..._policyFields(),
                              if (!_tariff)
                                _input(
                                  'category',
                                  'Категория благоустройства',
                                  optional: true,
                                ),
                            ],
                          ),
                        ),
                        const Text(
                          'Создаётся новая версия. Текущие платёжные документы изменятся после повторного расчёта.',
                        ),
                        if (_error != null || offline)
                          Text(
                            offline ? ErrorMessageMapper.noInternet : _error!,
                            style: TextStyle(color: AppTheme.red(context)),
                          ),
                        const SizedBox(height: 12),
                        FilledButton(
                          onPressed: _saving || offline || !canWrite
                              ? null
                              : _save,
                          child: Text(
                            _saving ? 'Сохранение…' : 'Сохранить версию',
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
