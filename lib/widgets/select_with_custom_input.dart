/// Выбор значения из справочника ГИС ЖКХ с возможностью ввести своё.
///
/// ЗАЧЕМ
///     Требования портала оператор наизусть не знает: в справочниках до
///     42 значений, и формулировки портал сверяет посимвольно
///     («Эксплуатация», а не «Эксплуатируется»). Поэтому везде, где у
///     поля есть справочник, значение ВЫБИРАЕТСЯ, а не печатается.
///
/// ПОЧЕМУ ВСЁ-ТАКИ ЕСТЬ РУЧНОЙ ВВОД
///     Справочник в приложении — копия из шаблона на сервере. Если
///     портал добавил значение в новой версии, а шаблон ещё не обновлён,
///     без ручного ввода оператор оказался бы заперт. Такое значение
///     сохраняется, но сервер отвечает предупреждением: портал может его
///     отклонить, и это видно в «Статусе обработки» файла-результата.
///
/// ОБРАТНАЯ СОВМЕСТИМОСТЬ
///     Если с сервера пришло значение, которого в справочнике нет (его
///     мог записать импорт из портала), поле само переходит в режим
///     «Свой вариант» и показывает это значение. Молча сбросить его
///     нельзя: оператор потерял бы данные, не заметив этого.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../utils/app_theme.dart';
import '../utils/gis_validators.dart';
import 'ios_ui.dart';

/// Одиночный выбор из списка с пунктом «Свой вариант».
///
/// [values] — справочник портала. [value] — текущее значение (может
/// отсутствовать в справочнике). [onChanged] получает null, когда
/// значение снято.
class SelectWithCustomInput extends StatefulWidget {
  final String label;
  final String? value;
  final List<String> values;
  final ValueChanged<String?> onChanged;

  /// Что показать, когда значение не задано.
  final String emptyLabel;

  /// Подсказка по правилам портала — иконкой «?» рядом с подписью.
  final String? hint;

  /// Единица измерения — показывается в поле ручного ввода.
  final String? unit;

  /// Разрешить несколько значений (портал принимает их отдельными
  /// строками файла, склейка и разбор — на сервере).
  final bool multiple;

  /// Поле только для чтения: статус обработки от портала править нельзя.
  final bool readOnly;
  final bool allowCustom;

  const SelectWithCustomInput({
    super.key,
    required this.label,
    required this.value,
    required this.values,
    required this.onChanged,
    this.emptyLabel = 'Не указано',
    this.hint,
    this.unit,
    this.multiple = false,
    this.readOnly = false,
    this.allowCustom = true,
  });

  @override
  State<SelectWithCustomInput> createState() => _SelectWithCustomInputState();
}

/// Разделитель множественных значений внутри одного поля.
///
/// В файл они уходят отдельными строками — так требует портал; склейку
/// и разбор делает сервер, клиент лишь показывает их одной строкой.
const String kMultiSeparator = '; ';

List<String> splitMulti(String? value) {
  if (value == null || value.trim().isEmpty) return const [];
  return value
      .split(';')
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();
}

String? joinMulti(Iterable<String> values) {
  final unique = <String>[];
  for (final item in values) {
    final text = item.trim();
    if (text.isNotEmpty && !unique.contains(text)) unique.add(text);
  }
  return unique.isEmpty ? null : unique.join(kMultiSeparator);
}

class _SelectWithCustomInputState extends State<SelectWithCustomInput> {
  /// Режим ручного ввода. Включается выбором «Свой вариант» или сам,
  /// когда пришедшее значение отсутствует в справочнике.
  bool _manual = false;
  late final TextEditingController _controller;
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.value ?? '');
    _manual = _isCustom(widget.value);
  }

  @override
  void didUpdateWidget(SelectWithCustomInput old) {
    super.didUpdateWidget(old);
    if (old.value != widget.value) {
      // Не трогаем текст, пока оператор печатает: иначе каждый
      // onChanged возвращал бы курсор в начало строки.
      if (!_focus.hasFocus) {
        _controller.text = widget.value ?? '';
        _manual = _isCustom(widget.value);
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// Значение задано, но в справочнике его нет.
  bool _isCustom(String? value) {
    final text = (value ?? '').trim();
    if (text.isEmpty) return false;
    if (widget.values.isEmpty) return true;
    final parts = widget.multiple ? splitMulti(text) : [text];
    return parts.any((part) => !widget.values.contains(part));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final value = (widget.value ?? '').trim();

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  widget.label,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: scheme.onSurface.withValues(alpha: 0.75),
                  ),
                ),
              ),
              if (widget.hint != null)
                Tooltip(
                  message: widget.hint!,
                  triggerMode: TooltipTriggerMode.tap,
                  showDuration: const Duration(seconds: 6),
                  child: Icon(Icons.help_outline,
                      size: 15, color: scheme.onSurface.withValues(alpha: 0.4)),
                ),
              if (_manual && widget.allowCustom && !widget.readOnly && widget.values.isNotEmpty)
                TextButton.icon(
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    minimumSize: const Size(0, 28),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: const Icon(Icons.list, size: 15),
                  label: const Text('Из списка',
                      style: TextStyle(fontSize: 12)),
                  onPressed: () => setState(() => _manual = false),
                ),
            ],
          ),
          const SizedBox(height: 4),
          if (_manual && widget.allowCustom) _buildManualField() else _buildPickerField(value, scheme),
          if (!widget.allowCustom && _isCustom(value))
            Text('Значение вне справочника ГИС. Выберите значение из списка.',
                style: TextStyle(color: scheme.error)),
        ],
      ),
    );
  }

  Widget _buildManualField() => TextFormField(
        controller: _controller,
        focusNode: _focus,
        autofocus: true,
        readOnly: widget.readOnly,
        decoration: InputDecoration(
          isDense: true,
          suffixText: widget.unit,
          hintText: 'Своё значение',
          helperText: widget.values.isEmpty
              ? null
              : 'Портал сверяет текст дословно — проверьте формулировку',
          helperMaxLines: 2,
        ),
        onChanged: (text) => widget.onChanged(
            text.trim().isEmpty ? null : text.trim()),
      );

  Widget _buildPickerField(String value, ColorScheme scheme) {
    final isEmpty = value.isEmpty;
    return InkWell(
      onTap: widget.readOnly ? null : _openPicker,
      borderRadius: BorderRadius.circular(14),
      child: InputDecorator(
        isEmpty: false,
        decoration: InputDecoration(
          isDense: true,
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          suffixIcon: widget.readOnly
              ? null
              : const Icon(Icons.unfold_more_rounded, size: 18),
        ),
        child: Text(
          isEmpty ? widget.emptyLabel : value,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 14,
            color: isEmpty
                ? scheme.onSurface.withValues(alpha: 0.45)
                : scheme.onSurface,
            fontStyle: isEmpty ? FontStyle.italic : FontStyle.normal,
            fontWeight: isEmpty ? FontWeight.normal : FontWeight.w500,
          ),
        ),
      ),
    );
  }

  Future<void> _openPicker() async {
    final result = await showModalBottomSheet<_PickResult>(
      context: context,
      isScrollControlled: true,
      showDragHandle: false,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTheme.sheetCornerRadius),
        ),
      ),
      builder: (ctx) => _ValuePickerSheet(
        title: widget.label,
        values: widget.values,
        selected: widget.multiple
            ? splitMulti(widget.value).toSet()
            : {if ((widget.value ?? '').isNotEmpty) widget.value!.trim()},
        multiple: widget.multiple,
        allowCustom: widget.allowCustom,
        emptyLabel: widget.emptyLabel,
      ),
    );
    if (result == null || !mounted) return;

    if (result.manual) {
      setState(() {
        _manual = true;
        _controller.text = '';
      });
      // Значение не сбрасываем здесь: оператор ещё ничего не ввёл, а
      // стереть уже сохранённое до ввода — потеря данных.
      return;
    }
    final joined = joinMulti(result.values);
    setState(() {
      _manual = false;
      _controller.text = joined ?? '';
    });
    widget.onChanged(joined);
  }
}

/// Что вернул лист выбора: значения либо переход к ручному вводу.
class _PickResult {
  final Set<String> values;
  final bool manual;

  const _PickResult(this.values, {this.manual = false});
}

class _ValuePickerSheet extends StatefulWidget {
  final String title;
  final List<String> values;
  final Set<String> selected;
  final bool multiple;
  final bool allowCustom;
  final String emptyLabel;

  const _ValuePickerSheet({
    required this.title,
    required this.values,
    required this.selected,
    required this.multiple,
    required this.allowCustom,
    required this.emptyLabel,
  });

  @override
  State<_ValuePickerSheet> createState() => _ValuePickerSheetState();
}

class _ValuePickerSheetState extends State<_ValuePickerSheet> {
  late Set<String> _selected;
  final _searchCtrl = TextEditingController();
  String _search = '';

  @override
  void initState() {
    super.initState();
    _selected = widget.allowCustom ? {...widget.selected} : widget.selected.where(widget.values.contains).toSet();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final accent = AppTheme.accent(context);
    final query = _search.trim().toLowerCase();
    final shown = query.isEmpty
        ? widget.values
        : widget.values
            .where((v) => v.toLowerCase().contains(query))
            .toList();

    return DraggableScrollableSheet(
      expand: false,
      // Высота по числу значений, но не меньше 0.6: при 0.5 последний
      // пункт короткого списка (3-4 значения) оказывался ниже сгиба,
      // под нижней панелью с кнопками, и его приходилось доскроливать
      // вслепую — выглядело так, будто значения просто нет.
      initialChildSize: widget.values.length > 8 ? 0.8 : 0.6,
      maxChildSize: 0.92,
      builder: (_, controller) => Column(
        children: [
          IosSheetHeader(
            title: widget.title,
            icon: widget.multiple
                ? Icons.checklist_rounded
                : Icons.list_rounded,
            iconColor: accent,
            actions: [
              if (widget.multiple)
                TextButton(
                  onPressed: () =>
                      Navigator.pop(context, _PickResult(_selected)),
                  child: const Text('Готово'),
                ),
            ],
            onClose: () => Navigator.pop(context),
          ),
          // Поиск нужен не всегда: в справочнике «Состояние» три
          // значения, а в «Материал сети» — сорок два.
          if (widget.values.length > 8)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
              child: IosSearchBar(
                controller: _searchCtrl,
                hintText: 'Поиск значения',
                onChanged: (v) => setState(() => _search = v),
              ),
            ),
          if (widget.multiple)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Можно выбрать несколько значений — в файл они уйдут '
                  'отдельными строками',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: Theme.of(context).colorScheme.onSurface.withAlpha(135),
                  ),
                ),
              ),
            ),
          Expanded(
            child: ListView(
              controller: controller,
              padding: const EdgeInsets.symmetric(vertical: 4),
              children: [
                if (!widget.multiple)
                  ListTile(
                    title: Text(widget.emptyLabel,
                        style: const TextStyle(fontStyle: FontStyle.italic)),
                    trailing: _selected.isEmpty
                        ? Icon(Icons.check_rounded, color: accent)
                        : null,
                    onTap: () =>
                        Navigator.pop(context, const _PickResult(<String>{})),
                  ),
                for (final value in shown)
                  widget.multiple
                      ? SwitchListTile.adaptive(
                          value: _selected.contains(value),
                          title: Text(value),
                          onChanged: (on) => setState(() {
                            if (on) {
                              _selected.add(value);
                            } else {
                              _selected.remove(value);
                            }
                          }),
                        )
                      : ListTile(
                          title: Text(
                            value,
                            style: TextStyle(
                              fontWeight: _selected.contains(value)
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                            ),
                          ),
                          trailing: _selected.contains(value)
                              ? Icon(Icons.check_rounded, color: accent)
                              : null,
                          onTap: () => Navigator.pop(
                              context, _PickResult({value})),
                        ),
                if (shown.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: Text('Ничего не найдено')),
                  ),
              ],
            ),
          ),
          const Divider(height: 1),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  if (widget.multiple)
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(
                            context, const _PickResult(<String>{})),
                        child: const Text('Очистить'),
                      ),
                    ),
                  if (widget.multiple && widget.allowCustom) const SizedBox(width: 8),
                  if (widget.allowCustom) Expanded(
                    child: FilledButton.tonalIcon(
                      icon: const Icon(Icons.edit_rounded, size: 18),
                      label: const Text('Свой вариант'),
                      onPressed: () => Navigator.pop(
                          context, const _PickResult(<String>{}, manual: true)),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Числовое / текстовое поле параметра ГИС с единицей измерения.
///
/// Отдельным виджетом, чтобы правила ввода (цифры для целых, запятая для
/// дробных, формат даты) не повторялись в каждой форме.
class GisValueField extends StatefulWidget {
  final String label;
  final String? value;

  /// number / integer / year / date / string.
  final String valueType;
  final String? unit;
  final String? hint;
  final ValueChanged<String?> onChanged;

  const GisValueField({
    super.key,
    required this.label,
    required this.value,
    required this.valueType,
    required this.onChanged,
    this.unit,
    this.hint,
  });

  @override
  State<GisValueField> createState() => _GisValueFieldState();
}

class _GisValueFieldState extends State<GisValueField> {
  late final TextEditingController _controller;
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.value ?? '');
  }

  @override
  void didUpdateWidget(GisValueField old) {
    super.didUpdateWidget(old);
    if (old.value != widget.value && !_focus.hasFocus) {
      _controller.text = widget.value ?? '';
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// Календарь вместо ручного ввода даты.
  ///
  /// Портал принимает дату ТОЛЬКО как «ДД.ММ.ГГГГ», а набранная руками
  /// «4.5.2011» или «31.02.2024» уходила в файл как есть и отклонялась
  /// уже на портале. Поле только для чтения: формат задаёт календарь.
  Future<void> _pickDate() async {
    final current = parseGisDate(_controller.text);
    final picked = await showDatePicker(
      context: context,
      initialDate: current ?? DateTime.now(),
      // Границы как у года в описании полей: раньше 1600 портал
      // значения не принимает.
      firstDate: DateTime(gisYearMin),
      lastDate: DateTime(gisYearMax, 12, 31),
      locale: const Locale('ru'),
    );
    if (picked == null) return;
    final text = formatGisDate(picked);
    setState(() => _controller.text = text);
    widget.onChanged(text);
  }

  void _clear() {
    setState(() => _controller.clear());
    widget.onChanged(null);
  }

  @override
  Widget build(BuildContext context) {
    final isInteger =
        widget.valueType == 'integer' || widget.valueType == 'year';
    final isNumber = widget.valueType == 'number';
    final isDate = widget.valueType == 'date';

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: TextFormField(
        controller: _controller,
        focusNode: _focus,
        readOnly: isDate,
        onTap: isDate ? _pickDate : null,
        keyboardType: isNumber
            ? const TextInputType.numberWithOptions(decimal: true)
            : (isInteger ? TextInputType.number : TextInputType.text),
        inputFormatters: [
          if (isInteger) FilteringTextInputFormatter.digitsOnly,
          if (isNumber)
            // Запятая разрешена: сервер сам приведёт её к точке. Но
            // «1.2.3» и «,,» портал отклонит, поэтому разделитель
            // допускается ровно один, а знаков после него — 5, как в
            // описании полей.
            const GisDecimalFormatter(
              maxIntDigits: 20, maxFractionDigits: 5,
            ),
          if (widget.valueType == 'year') LengthLimitingTextInputFormatter(4),
          if (widget.valueType == 'integer')
            LengthLimitingTextInputFormatter(gisMaxIntDigits),
          if (widget.valueType == 'string')
            LengthLimitingTextInputFormatter(gisMaxStringLength),
        ],
        // Ошибку показываем сразу при вводе: иначе оператор узнаёт о ней
        // только из отказа портала, через сутки после загрузки файла.
        autovalidateMode: AutovalidateMode.onUserInteraction,
        validator: (value) {
          switch (widget.valueType) {
            case 'year':
              return gisYearError(value);
            case 'integer':
              return gisIntError(value);
            case 'number':
              return gisDecimalError(value,
                  maxIntDigits: 20, maxFractionDigits: 5);
            case 'date':
              return gisDateError(value);
            default:
              return null;
          }
        },
        decoration: InputDecoration(
          labelText: widget.label,
          isDense: true,
          suffixText: isDate ? null : widget.unit,
          suffixIcon: isDate
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_controller.text.isNotEmpty)
                      IconButton(
                        tooltip: 'Очистить',
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: _clear,
                      ),
                    IconButton(
                      tooltip: 'Выбрать дату',
                      icon: const Icon(Icons.calendar_today, size: 18),
                      onPressed: _pickDate,
                    ),
                  ],
                )
              : null,
          hintText: isDate ? 'ДД.ММ.ГГГГ' : null,
          helperText: widget.hint,
          helperMaxLines: 2,
        ),
        onChanged: (text) =>
            widget.onChanged(text.trim().isEmpty ? null : text.trim()),
      ),
    );
  }
}
