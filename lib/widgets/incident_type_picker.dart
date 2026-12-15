import 'package:flutter/material.dart';

import '../models/organization_models.dart';
import '../utils/app_theme.dart';
import '../utils/incident_types.dart';
import 'ios_ui.dart';

/// Выбор типа инцидента: две колонки — УК и ресурсоснабжение (или одна колонка
/// в зависимости от функции организации: Только УК / Только РСО / УК + РСО).
///
/// Прежний селектор был одним плоским списком из 22 строк, целиком про
/// ресурсоснабжение: типы УК (подъезд, лифт, кровля, уборка) в него не
/// попадали, и диспетчер УК каждый раз писал тип руками.
///
/// Открывается как лист снизу: [show] возвращает выбранный тип или
/// `null`, если оператор закрыл окно. «Свой вариант» тоже возвращается
/// строкой — вызывающему не нужно знать, откуда взялся тип.
class IncidentTypePicker extends StatefulWidget {
  /// Уже выбранный тип — подсвечивается в списке.
  final String? selected;

  /// Функция текущей организации — определяет видимые колонки каталога:
  /// - [OrganizationFunction.uk]   → только типы УК;
  /// - [OrganizationFunction.rso]  → только типы РСО;
  /// - [OrganizationFunction.both] → обе колонки.
  final OrganizationFunction organizationFunction;

  const IncidentTypePicker({
    super.key,
    this.selected,
    this.organizationFunction = OrganizationFunction.both,
  });

  /// Показывает селектор. Возвращает тип или `null`.
  static Future<String?> show(
    BuildContext context, {
    String? selected,
    OrganizationFunction organizationFunction = OrganizationFunction.both,
  }) {
    return showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppTheme.sheetCornerRadius)),
      ),
      builder: (_) => IncidentTypePicker(
        selected: selected,
        organizationFunction: organizationFunction,
      ),
    );
  }

  @override
  State<IncidentTypePicker> createState() => _IncidentTypePickerState();
}

class _IncidentTypePickerState extends State<IncidentTypePicker>
    with SingleTickerProviderStateMixin {
  TabController? _tabs;
  final _search = TextEditingController();
  String _query = '';

  bool get _showBothTabs =>
      widget.organizationFunction == OrganizationFunction.both;

  List<IncidentTypeGroup> get _visibleGroups => switch (widget.organizationFunction) {
        OrganizationFunction.uk => IncidentTypeCatalog.managementGroups,
        OrganizationFunction.rso => IncidentTypeCatalog.resourceGroups,
        OrganizationFunction.both => [
            ...IncidentTypeCatalog.resourceGroups,
            ...IncidentTypeCatalog.managementGroups,
          ],
      };

  @override
  void initState() {
    super.initState();
    if (_showBothTabs) {
      // Открываем на той вкладке, откуда пришёл уже выбранный тип: иначе
      // при правке инцидента УК оператор попадал бы на чужую колонку.
      final isManagement = IncidentTypeCatalog.managementGroups
          .any((g) => g.types.contains(widget.selected));
      _tabs = TabController(
        length: 2,
        initialIndex: isManagement ? 1 : 0,
        vsync: this,
      );
    }
    _search.addListener(() => setState(() => _query = _search.text.trim()));
  }

  @override
  void dispose() {
    _tabs?.dispose();
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 85% экрана: список длинный, но лист не должен закрывать всё.
    final height = MediaQuery.of(context).size.height * 0.85;

    return SafeArea(
      child: SizedBox(
        height: height,
        child: Column(
          children: [
            IosSheetHeader(
              title: 'Тип инцидента',
              icon: Icons.warning_amber_rounded,
              iconColor: AppTheme.orange(context),
              actions: [
                TextButton.icon(
                  onPressed: _askCustom,
                  icon: const Icon(Icons.edit_outlined, size: 16),
                  label: const Text('Свой'),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
              child: IosSearchBar(
                controller: _search,
                hintText: 'Поиск по типам...',
              ),
            ),
            // При поиске вкладки не нужны; при режиме Только УК / Только РСО
            // сразу показываем список доступной зоны без лишней вкладки.
            if (_query.isEmpty) ...[
              if (_showBothTabs && _tabs != null) ...[
                TabBar(
                  controller: _tabs,
                  tabs: const [
                    Tab(text: 'Ресурсоснабжение'),
                    Tab(text: 'Управляющая компания'),
                  ],
                ),
                Expanded(
                  child: TabBarView(
                    controller: _tabs,
                    children: [
                      _groupList(IncidentTypeCatalog.resourceGroups),
                      _groupList(IncidentTypeCatalog.managementGroups),
                    ],
                  ),
                ),
              ] else
                Expanded(child: _groupList(_visibleGroups)),
            ] else
              Expanded(child: _searchResults()),
          ],
        ),
      ),
    );
  }

  Widget _groupList(List<IncidentTypeGroup> groups) {
    return ListView(
      padding: const EdgeInsets.only(bottom: 16),
      children: [
        for (final group in groups) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
            child: Row(children: [
              Icon(group.icon, size: 16, color: Colors.grey.shade500),
              const SizedBox(width: 8),
              Text(group.title.toUpperCase(),
                  style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 0.5,
                      color: Colors.grey.shade600)),
            ]),
          ),
          for (final type in group.types) _typeTile(type),
        ],
      ],
    );
  }

  Widget _searchResults() {
    final allowedTypes = [
      for (final g in _visibleGroups) ...g.types,
    ];
    final found = allowedTypes
        .where((t) => t.toLowerCase().contains(_query.toLowerCase()))
        .toList();
    if (found.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Ничего не найдено',
                  style: TextStyle(color: Colors.grey.shade600)),
              const SizedBox(height: 8),
              FilledButton.icon(
                // Текст поиска уже описывает, что случилось — используем
                // его как заготовку своего типа.
                onPressed: () => _askCustom(initial: _query),
                icon: const Icon(Icons.add, size: 18),
                label: Text('Добавить «$_query»'),
              ),
            ],
          ),
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.only(bottom: 16),
      children: [for (final type in found) _typeTile(type)],
    );
  }

  Widget _typeTile(String type) {
    final selected = widget.selected == type;
    final severity = IncidentTypeCatalog.suggestedSeverity(type);
    final accent = AppTheme.accent(context);
    return ListTile(
      dense: true,
      leading: Icon(
        selected ? Icons.radio_button_checked : Icons.radio_button_off,
        size: 20,
        color: selected ? accent : Colors.grey.shade400,
      ),
      title: Text(type,
          style: TextStyle(
            fontSize: 14,
            fontWeight: selected ? FontWeight.bold : FontWeight.normal,
            color: selected
                ? accent
                : Theme.of(context).colorScheme.onSurface,
          )),
      // Метка серьёзности: показывает, что форма подставит сама.
      trailing: severity == null ? null : _severityChip(severity),
      onTap: () => Navigator.pop(context, type),
    );
  }

  Widget _severityChip(String severity) {
    final (label, color) = switch (severity) {
      'critical' => ('критичный', AppTheme.red(context)),
      'high' => ('высокий', AppTheme.orange(context)),
      'low' => ('низкий', AppTheme.green(context)),
      _ => ('средний', AppTheme.accent(context)),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withAlpha(30),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(label,
          style: TextStyle(fontSize: 10, color: color)),
    );
  }

  Future<void> _askCustom({String? initial}) async {
    final field = GlobalKey<FormFieldState<String>>();
    final value = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('Свой тип инцидента'),
        content: TextFormField(
          key: field,
          initialValue: initial,
          autovalidateMode: AutovalidateMode.onUserInteraction,
          validator: (text) => (text ?? '').trim().isEmpty ? 'Укажите тип инцидента' : null,
          autofocus: true,
          maxLines: 3,
          decoration: const InputDecoration(
            hintText: 'Коротко: что случилось',
            errorMaxLines: 3,
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Отмена')),
          FilledButton(
            onPressed: () {
              final input = field.currentState;
              if (input != null && input.validate()) Navigator.pop(ctx, input.value!.trim());
            },
            child: const Text('Применить'),
          ),
        ],
      ),
    );
    if (value != null && value.isNotEmpty && mounted) {
      Navigator.pop(context, value);
    }
  }
}
