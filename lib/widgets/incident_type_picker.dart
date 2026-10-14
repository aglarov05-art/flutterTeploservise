import 'package:flutter/material.dart';

import '../utils/app_theme.dart';
import '../utils/incident_types.dart';

/// Выбор типа инцидента: две колонки — УК и ресурсоснабжение.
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

  const IncidentTypePicker({super.key, this.selected});

  /// Показывает селектор. Возвращает тип или `null`.
  static Future<String?> show(BuildContext context, {String? selected}) {
    return showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => IncidentTypePicker(selected: selected),
    );
  }

  @override
  State<IncidentTypePicker> createState() => _IncidentTypePickerState();
}

class _IncidentTypePickerState extends State<IncidentTypePicker>
    with SingleTickerProviderStateMixin {
  late TabController _tabs;
  final _search = TextEditingController();
  String _query = '';

  @override
  void initState() {
    super.initState();
    // Открываем на той вкладке, откуда пришёл уже выбранный тип: иначе
    // при правке инцидента УК оператор попадал бы на чужую колонку.
    final isManagement = IncidentTypeCatalog.managementGroups
        .any((g) => g.types.contains(widget.selected));
    _tabs = TabController(
      length: 2,
      initialIndex: isManagement ? 1 : 0,
      vsync: this,
    );
    _search.addListener(() => setState(() => _query = _search.text.trim()));
  }

  @override
  void dispose() {
    _tabs.dispose();
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // 85% экрана: список длинный, но лист не должен закрывать всё.
    final height = MediaQuery.of(context).size.height * 0.85;

    return SafeArea(
      child: SizedBox(
        height: height,
        child: Column(
          children: [
            // Полоска-ручка: лист тянется и закрывается свайпом.
            Container(
              margin: const EdgeInsets.only(top: 10, bottom: 6),
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: theme.colorScheme.onSurface.withAlpha(50),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(children: [
                Text('Тип инцидента',
                    style: theme.textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.bold)),
                const Spacer(),
                TextButton.icon(
                  onPressed: _askCustom,
                  icon: const Icon(Icons.edit_outlined, size: 16),
                  label: const Text('Свой вариант'),
                ),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: TextField(
                controller: _search,
                decoration: InputDecoration(
                  hintText: 'Поиск по типам',
                  prefixIcon: const Icon(Icons.search, size: 20),
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: () => _search.clear(),
                        ),
                  isDense: true,
                  border: const OutlineInputBorder(),
                ),
              ),
            ),
            // При поиске вкладки не нужны: ищем сразу по обеим зонам,
            // иначе оператор не найдёт тип, набрав его в «не той» колонке.
            if (_query.isEmpty) ...[
              TabBar(
                controller: _tabs,
                labelColor: AppTheme.primaryBlue,
                indicatorColor: AppTheme.primaryBlue,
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
    final found = IncidentTypeCatalog.allTypes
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
    return ListTile(
      dense: true,
      leading: Icon(
        selected ? Icons.radio_button_checked : Icons.radio_button_off,
        size: 20,
        color: selected ? AppTheme.primaryBlue : Colors.grey.shade400,
      ),
      title: Text(type,
          style: TextStyle(
            fontSize: 14,
            fontWeight: selected ? FontWeight.bold : FontWeight.normal,
            color: selected
                ? AppTheme.primaryBlue
                : Theme.of(context).colorScheme.onSurface,
          )),
      // Метка серьёзности: показывает, что форма подставит сама.
      trailing: severity == null ? null : _severityChip(severity),
      onTap: () => Navigator.pop(context, type),
    );
  }

  Widget _severityChip(String severity) {
    final (label, color) = switch (severity) {
      'critical' => ('критичный', Colors.red),
      'high' => ('высокий', Colors.orange),
      'low' => ('низкий', Colors.green),
      _ => ('средний', Colors.blue),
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
    final ctrl = TextEditingController(text: initial ?? '');
    final value = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Свой тип инцидента'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLines: 3,
          decoration: const InputDecoration(
            hintText: 'Коротко: что случилось',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Отмена')),
          FilledButton(
            onPressed: () {
              final text = ctrl.text.trim();
              if (text.isNotEmpty) Navigator.pop(ctx, text);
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
