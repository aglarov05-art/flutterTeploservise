import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/gis_details_models.dart';
import '../services/gis_details_service.dart';
import '../widgets/select_with_custom_input.dart';

/// Расширенные сведения ГИС ЖКХ для одного объекта.
///
/// Форма строится ПО КАТАЛОГУ с сервера, а не по захардкоженному
/// списку: параметров 123, и их состав меняется вместе с версией
/// шаблона ГИС. Так обновление шаблона на сервере не требует новой
/// версии приложения.
///
/// Соответствует листам «Информация о МКД», «Конструктивные элементы»,
/// «Внутридомовые сети», «Информация о лифтах», «Информация о жилых
/// (нежилых) помещениях», «Информация о комнатах».
///
/// ПОЧЕМУ ПАРАМЕТРЫ СГРУППИРОВАНЫ
///     У внутридомовых сетей 56 параметров, у конструктива 32, и
///     названия у них длинные, с общим началом: «Внутридомовая
///     инженерная система горячего водоснабжения. Стояки. Материал».
///     Простым списком это нечитаемая простыня, поэтому параметры
///     собираются в карточки по первому сегменту названия (до точки) —
///     то есть по системе или элементу дома.
class GisParamsScreen extends ConsumerStatefulWidget {
  /// Группа параметров = лист шаблона (house_info, house_structure, …).
  final String groupKey;

  /// house / lift / premises / room.
  final String ownerType;
  final int ownerId;

  /// Что правим — показывается в подзаголовке.
  final String ownerTitle;

  const GisParamsScreen({
    super.key,
    required this.groupKey,
    required this.ownerType,
    required this.ownerId,
    required this.ownerTitle,
  });

  @override
  ConsumerState<GisParamsScreen> createState() => _GisParamsScreenState();
}

class _GisParamsScreenState extends ConsumerState<GisParamsScreen> {
  /// Текущее значение каждого параметра по его названию.
  final Map<String, String> _values = {};

  /// Значения, как они пришли с сервера — чтобы знать, есть ли правки.
  Map<String, String> _initial = {};

  bool _loading = true;
  bool _saving = false;
  String? _error;
  String _search = '';

  /// Показывать только заполненные параметры.
  bool _onlyFilled = false;

  /// Раскрытые карточки — по названию секции.
  final Set<String> _expanded = {};

  /// Позиция скролла сохраняется при сохранении формы: оператор
  /// заполняет десятки полей и терять место было бы мучительно.
  final _scroll = ScrollController();

  bool get _dirty {
    if (_values.length != _initial.length) return true;
    for (final entry in _values.entries) {
      if (_initial[entry.key] != entry.value) return true;
    }
    return false;
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final service = ref.read(gisDetailsServiceProvider);
      final saved = await service.getParams(
        ownerType: widget.ownerType,
        ownerId: widget.ownerId,
        groupKey: widget.groupKey,
      );
      final loaded = <String, String>{
        for (final e in saved)
          if ((e.value ?? '').isNotEmpty) e.paramName: e.value!,
      };
      _values
        ..clear()
        ..addAll(loaded);
      _initial = Map.of(loaded);
    } on DioException catch (e) {
      _error = _message(e);
    } catch (e) {
      _error = '$e';
    }
    if (mounted) setState(() => _loading = false);
  }

  String _message(Object error) {
    if (error is DioException) {
      final data = error.response?.data;
      if (data is Map && data['detail'] != null) return '${data['detail']}';
      return error.message ?? 'Ошибка сети';
    }
    return '$error';
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      final result = await ref.read(gisDetailsServiceProvider).saveParams(
            groupKey: widget.groupKey,
            ownerType: widget.ownerType,
            ownerId: widget.ownerId,
            // Передаём ВСЕ заполненные параметры: сервер заменяет
            // группу целиком, поэтому снятое значение исчезнет и из
            // выгрузки.
            params: _values.entries
                .map((e) => GisParamValue(paramName: e.key, value: e.value))
                .toList(),
          );
      if (!mounted) return;
      // Сервер мог нормализовать значения («12,5» → «12.5»,
      // «ленточный» → «Ленточный»): показываем то, что в базе, иначе
      // форма расходилась бы с выгрузкой.
      final applied = <String, String>{
        for (final e in result.params)
          if ((e.value ?? '').isNotEmpty) e.paramName: e.value!,
      };
      setState(() {
        _values
          ..clear()
          ..addAll(applied);
        _initial = Map.of(applied);
        _saving = false;
      });
      // Экран НЕ закрывается: раздел большой, и оператор обычно
      // продолжает заполнение. Раньше успешное сохранение выкидывало
      // его назад вместе с позицией скролла.
      _showSaved(result.warnings);
    } on DioException catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        _showError(_message(e));
      }
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        _showError('$e');
      }
    }
  }

  void _showSaved(List<String> warnings) {
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    if (warnings.isEmpty) {
      messenger.showSnackBar(const SnackBar(
        content: Text('Сведения сохранены'),
        backgroundColor: Colors.green,
        duration: Duration(seconds: 2),
      ));
      return;
    }
    // Предупреждения — это значения вне справочника шаблона: сохранить
    // их можно, но портал способен отклонить, и оператор должен знать.
    messenger.showSnackBar(SnackBar(
      backgroundColor: Colors.orange.shade800,
      duration: const Duration(seconds: 8),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('Сохранено, но ${warnings.length} '
              '${_plural(warnings.length, "значение", "значения", "значений")} '
              'портал может отклонить:'),
          const SizedBox(height: 4),
          ...warnings.take(3).map((w) => Text('• $w',
              style: const TextStyle(fontSize: 12))),
          if (warnings.length > 3)
            Text('…и ещё ${warnings.length - 3}',
                style: const TextStyle(fontSize: 12)),
        ],
      ),
    ));
  }

  String _plural(int n, String one, String few, String many) {
    final mod100 = n % 100;
    if (mod100 >= 11 && mod100 <= 14) return many;
    switch (n % 10) {
      case 1:
        return one;
      case 2:
      case 3:
      case 4:
        return few;
      default:
        return many;
    }
  }

  void _showError(String text) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(text),
      backgroundColor: Colors.red,
      duration: const Duration(seconds: 6),
    ));
  }

  /// Подтверждение выхода с несохранёнными правками: заполнение этих
  /// форм занимает десятки минут, и потерять их по случайному «назад»
  /// недопустимо.
  Future<bool> _confirmLeave() async {
    if (!_dirty) return true;
    final leave = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Выйти без сохранения?'),
        content: const Text('Внесённые изменения не сохранены.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Остаться')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Выйти', style: TextStyle(color: Colors.red)),
          ),
          FilledButton(
            onPressed: () {
              Navigator.pop(ctx, false);
              _save();
            },
            child: const Text('Сохранить'),
          ),
        ],
      ),
    );
    return leave == true;
  }

  @override
  Widget build(BuildContext context) {
    final catalog = ref.watch(gisCatalogProvider);

    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        // Navigator берём ДО await: после него context может быть уже
        // отвязан, и анализатор справедливо на это ругается.
        final navigator = Navigator.of(context);
        if (await _confirmLeave()) navigator.pop(true);
      },
      child: Scaffold(
        backgroundColor: Theme.of(context).colorScheme.surface,
        appBar: AppBar(
          title: catalog.maybeWhen(
            data: (groups) {
              final group =
                  groups.where((g) => g.key == widget.groupKey).firstOrNull;
              return Text(group?.title ?? 'Сведения ГИС');
            },
            orElse: () => const Text('Сведения ГИС'),
          ),
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(18),
            child: Padding(
              padding: const EdgeInsets.only(bottom: 6, left: 16, right: 16),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  widget.ownerTitle,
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
        body: catalog.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => _buildError('Не удалось получить каталог: $e'),
          data: (groups) {
            final group =
                groups.where((g) => g.key == widget.groupKey).firstOrNull;
            if (group == null) {
              return _buildError(
                  'Группа «${widget.groupKey}» отсутствует в шаблоне на сервере');
            }
            if (_loading) {
              return const Center(child: CircularProgressIndicator());
            }
            if (_error != null) return _buildError(_error!);
            return _buildForm(group);
          },
        ),
        floatingActionButton: catalog.maybeWhen(
          data: (_) => _loading || _error != null
              ? null
              : FloatingActionButton.extended(
                  onPressed: _saving ? null : _save,
                  backgroundColor: _dirty ? null : Colors.grey,
                  icon: _saving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white),
                        )
                      : const Icon(Icons.check),
                  label: Text(_saving
                      ? 'Сохранение…'
                      : (_dirty ? 'Сохранить' : 'Сохранено')),
                ),
          orElse: () => null,
        ),
      ),
    );
  }

  Widget _buildError(String message) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.error_outline, size: 48, color: Colors.orange),
              const SizedBox(height: 12),
              Text(message, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              OutlinedButton(onPressed: _load, child: const Text('Повторить')),
            ],
          ),
        ),
      );

  /// Название секции = первый сегмент названия параметра.
  ///
  /// «Крыша. Кровля. Тип кровли (перечислимый)» → «Крыша». Параметры
  /// без точки («Площадь отмостки») попадают в «Прочее»: отдельная
  /// карточка на каждый такой параметр была бы хуже списка.
  String _sectionOf(GisParamDef param) {
    final name = param.name;
    final cut = name.indexOf('.');
    if (cut <= 0) return 'Прочее';
    var head = name.substring(0, cut).trim();
    // «Внутридомовая инженерная система горячего водоснабжения» —
    // слишком длинный заголовок; общий префикс убираем, он есть у всех
    // параметров листа.
    for (final prefix in const [
      'Внутридомовая инженерная система ',
      'Внутридомовая система ',
    ]) {
      if (head.startsWith(prefix)) {
        head = head.substring(prefix.length).trim();
        break;
      }
    }
    if (head.isEmpty) return 'Прочее';
    return head[0].toUpperCase() + head.substring(1);
  }

  Widget _buildForm(GisParamGroup group) {
    final query = _search.trim().toLowerCase();
    var params = group.params;
    if (query.isNotEmpty) {
      params = params
          .where((p) => p.name.toLowerCase().contains(query))
          .toList();
    }
    if (_onlyFilled) {
      params = params
          .where((p) => (_values[p.name] ?? '').isNotEmpty)
          .toList();
    }

    final filled = group.params
        .where((p) => (_values[p.name] ?? '').isNotEmpty)
        .length;

    // Секции в порядке первого появления параметра: так же, как они
    // идут в шаблоне.
    final sections = <String, List<GisParamDef>>{};
    for (final param in params) {
      sections.putIfAbsent(_sectionOf(param), () => []).add(param);
    }

    return Column(
      children: [
        _buildToolbar(group, filled),
        Expanded(
          child: params.isEmpty
              ? Center(
                  child: Text(_onlyFilled
                      ? 'Заполненных параметров нет'
                      : 'Ничего не найдено'),
                )
              : ListView(
                  controller: _scroll,
                  padding: const EdgeInsets.only(bottom: 96),
                  children: [
                    for (final entry in sections.entries)
                      _buildSection(entry.key, entry.value,
                          // При поиске и фильтре раскрываем всё: иначе
                          // оператор видел бы заголовки без найденного.
                          forceOpen: query.isNotEmpty || _onlyFilled),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _buildToolbar(GisParamGroup group, int filled) {
    final total = group.params.length;
    final progress = total == 0 ? 0.0 : filled / total;
    return Container(
      // От темы, а не Colors.white: на тёмной теме белая плашка
      // делала подпись и счётчик нечитаемыми.
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Заполнено $filled из $total',
                  style: const TextStyle(
                      fontWeight: FontWeight.w600, fontSize: 13),
                ),
              ),
              // Фильтр «только заполненные» — чтобы проверить перед
              // выгрузкой, что именно уйдёт в портал.
              FilterChip(
                label: const Text('заполненные',
                    style: TextStyle(fontSize: 12)),
                selected: _onlyFilled,
                visualDensity: VisualDensity.compact,
                onSelected: (v) => setState(() => _onlyFilled = v),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: progress,
              minHeight: 5,
              color: filled == total && total > 0 ? Colors.green : null,
            ),
          ),
          const SizedBox(height: 8),
          // Поиск: у внутридомовых сетей 56 параметров, листать их
          // ради одного — неудобно.
          TextField(
            decoration: InputDecoration(
              isDense: true,
              hintText: 'Поиск параметра',
              prefixIcon: const Icon(Icons.search, size: 20),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            onChanged: (v) => setState(() => _search = v),
          ),
        ],
      ),
    );
  }

  Widget _buildSection(
    String title,
    List<GisParamDef> params, {
    bool forceOpen = false,
  }) {
    final filled =
        params.where((p) => (_values[p.name] ?? '').isNotEmpty).length;
    final open = forceOpen || _expanded.contains(title);

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          InkWell(
            onTap: forceOpen
                ? null
                : () => setState(() {
                      if (!_expanded.remove(title)) _expanded.add(title);
                    }),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      style: const TextStyle(
                          fontSize: 15, fontWeight: FontWeight.w600),
                    ),
                  ),
                  _countBadge(filled, params.length),
                  if (!forceOpen)
                    Icon(open ? Icons.expand_less : Icons.expand_more,
                        size: 22),
                ],
              ),
            ),
          ),
          if (open) ...[
            const Divider(height: 1),
            const SizedBox(height: 4),
            for (final param in params) _buildParamField(param),
            const SizedBox(height: 8),
          ],
        ],
      ),
    );
  }

  Widget _countBadge(int filled, int total) {
    final complete = filled == total && total > 0;
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(right: 6),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: complete
            ? Colors.green.withValues(alpha: 0.15)
            : (filled > 0
                ? scheme.primary.withValues(alpha: 0.12)
                : scheme.onSurface.withValues(alpha: 0.07)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        '$filled/$total',
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: complete
              ? Colors.green.shade700
              : scheme.onSurface.withValues(alpha: 0.7),
        ),
      ),
    );
  }

  /// Короткая подпись параметра внутри секции.
  ///
  /// В заголовке карточки уже стоит первый сегмент («Крыша»), поэтому в
  /// подписи он лишний: «Крыша. Кровля. Тип кровли» → «Кровля. Тип».
  String _fieldLabel(GisParamDef param) {
    final label = param.label;
    final cut = label.indexOf('.');
    if (cut <= 0) return label;
    final tail = label.substring(cut + 1).trim();
    return tail.isEmpty ? label : tail;
  }

  void _setValue(String name, String? value) {
    setState(() {
      if (value == null || value.isEmpty) {
        _values.remove(name);
      } else {
        _values[name] = value;
      }
    });
  }

  Widget _buildParamField(GisParamDef param) {
    final value = _values[param.name];

    // Перечислимые и логические — выбором из справочника портала: он
    // сверяет значение дословно, и опечатка приводит к отказу файла.
    // «Свой вариант» внутри компонента на случай, когда шаблон на
    // сервере старше, чем справочник портала.
    if (param.values.isNotEmpty) {
      return SelectWithCustomInput(
        label: _fieldLabel(param),
        value: value,
        values: param.values,
        multiple: param.multiple,
        hint: _hintFor(param),
        unit: param.unit,
        onChanged: (v) => _setValue(param.name, v),
      );
    }

    if (param.valueType == 'bool') {
      // Три состояния: «Да», «Нет» и «не заполнено» — пустое поле
      // портал трактует как отсутствие сведений, это не то же, что «Нет».
      return SelectWithCustomInput(
        label: _fieldLabel(param),
        value: value,
        values: const ['Да', 'Нет'],
        emptyLabel: 'не заполнено',
        hint: _hintFor(param),
        onChanged: (v) => _setValue(param.name, v),
      );
    }

    return GisValueField(
      label: _fieldLabel(param),
      value: value,
      valueType: param.valueType,
      unit: param.unit,
      hint: _hintFor(param),
      onChanged: (v) => _setValue(param.name, v),
    );
  }

  /// Подсказка по правилам портала.
  ///
  /// Берётся из самого названия параметра: в шаблоне в скобках указан
  /// тип данных, а полное название портал сверяет посимвольно — его
  /// полезно видеть целиком, потому что в подписи оно обрезано.
  String? _hintFor(GisParamDef param) {
    final parts = <String>[param.name];
    switch (param.valueType) {
      case 'year':
        parts.add('Год в формате ГГГГ (1600–2215)');
        break;
      case 'date':
        parts.add('Дата в формате ДД.ММ.ГГГГ');
        break;
      case 'integer':
        parts.add('Целое число, до 9 цифр');
        break;
      case 'number':
        parts.add('Число, разделитель — точка или запятая');
        break;
    }
    if (param.multiple) {
      parts.add('Можно указать несколько значений — в файл уйдут '
          'отдельными строками');
    }
    return parts.join('\n');
  }
}
