import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

/// Локальный fallback справочника типов документов (совпадает с backend DOCUMENT_TYPES).
const List<Map<String, String>> kDefaultHouseDocumentTypes = [
  {'code': 'commissioning', 'label': 'Ввод в эксплуатацию'},
  {'code': 'tech_passport', 'label': 'Технический паспорт'},
  {'code': 'permit', 'label': 'Разрешение на строительство'},
  {'code': 'cadastral', 'label': 'Кадастровый паспорт'},
  {'code': 'act', 'label': 'Акт'},
  {'code': 'contract', 'label': 'Договор'},
  {'code': 'other', 'label': 'Другой документ'},
];

/// Загружает справочник типов документов дома (GET /house-documents/types).
Future<List<Map<String, String>>> fetchHouseDocumentTypes(Dio dio) async {
  try {
    final resp = await dio.get('/house-documents/types');
    if (resp.data is List) {
      final parsed = (resp.data as List)
          .whereType<Map>()
          .map((e) => {
                'code': e['code']?.toString() ?? '',
                'label': e['label']?.toString() ?? '',
              })
          .where((e) => e['code']!.isNotEmpty)
          .toList();
      if (parsed.isNotEmpty) return parsed;
    }
  } catch (_) {}
  return kDefaultHouseDocumentTypes;
}

/// Диалог выбора типа, названия и описания перед загрузкой документа дома.
Future<Map<String, String>?> showHouseDocumentUploadDialog(
  BuildContext context,
  Dio dio, {
  required String initialTitle,
}) async {
  final types = await fetchHouseDocumentTypes(dio);
  if (!context.mounted) return null;

  var selectedType = types.first['code'] ?? 'other';
  final titleCtrl = TextEditingController(text: initialTitle);
  final descCtrl = TextEditingController();

  final result = await showDialog<Map<String, String>>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDlgState) => AlertDialog(
        title: const Text('Параметры документа'),
        content: SizedBox(
          width: 400,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  initialValue: selectedType,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Тип документа',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: types
                      .map((t) => DropdownMenuItem<String>(
                            value: t['code'],
                            child: Text(t['label'] ?? t['code'] ?? ''),
                          ))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setDlgState(() => selectedType = v);
                  },
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: titleCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Название документа',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: descCtrl,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    labelText: 'Описание (необязательно)',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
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
            onPressed: () {
              final title = titleCtrl.text.trim();
              Navigator.pop(ctx, {
                'document_type': selectedType,
                'title': title.isNotEmpty ? title : initialTitle,
                'description': descCtrl.text.trim(),
              });
            },
            child: const Text('Загрузить'),
          ),
        ],
      ),
    ),
  );

  titleCtrl.dispose();
  descCtrl.dispose();
  return result;
}
