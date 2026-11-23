import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import '../utils/app_theme.dart';
import 'ios_ui.dart';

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

IconData _iconForDocumentType(String code) {
  return switch (code) {
    'commissioning' => Icons.verified_rounded,
    'tech_passport' => Icons.fact_check_rounded,
    'permit' => Icons.engineering_rounded,
    'cadastral' => Icons.map_rounded,
    'act' => Icons.assignment_turned_in_rounded,
    'contract' => Icons.handshake_rounded,
    _ => Icons.insert_drive_file_rounded,
  };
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
      builder: (ctx, setDlgState) {
        final cs = Theme.of(ctx).colorScheme;
        final isDark = Theme.of(ctx).brightness == Brightness.dark;
        final accent = AppTheme.accent(ctx);
        const indigo = AppTheme.systemIndigo;
        final borderColor = AppTheme.glassBorder(ctx);

        void submit() {
          final title = titleCtrl.text.trim();
          Navigator.pop(ctx, {
            'document_type': selectedType,
            'title': title.isNotEmpty ? title : initialTitle,
            'description': descCtrl.text.trim(),
          });
        }

        InputDecoration fieldDecoration({
          required String label,
          required String hint,
          IconData? prefixIcon,
          Widget? suffixIcon,
          bool alignLabelWithHint = false,
        }) {
          final radius = BorderRadius.circular(AppTheme.fieldCornerRadius);
          return InputDecoration(
            labelText: label,
            hintText: hint,
            alignLabelWithHint: alignLabelWithHint,
            filled: true,
            fillColor: cs.surfaceContainerHighest,
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
            prefixIcon: prefixIcon != null
                ? Icon(prefixIcon, size: 19, color: cs.onSurface.withAlpha(135))
                : null,
            suffixIcon: suffixIcon,
            border: OutlineInputBorder(
              borderRadius: radius,
              borderSide: BorderSide(color: borderColor, width: 0.8),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: radius,
              borderSide: BorderSide(color: borderColor, width: 0.8),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: radius,
              borderSide: BorderSide(color: accent, width: 1.5),
            ),
          );
        }

        return IosDialogShell(
          maxWidth: 540,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              IosSheetHeader(
                title: 'Параметры документа',
                subtitle: 'Укажите тип, название и описание файла',
                icon: Icons.upload_file_rounded,
                iconColor: indigo,
                showHandle: false,
                onClose: () => Navigator.pop(ctx),
              ),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const IosSectionHeader(
                        'Тип документа',
                        padding: EdgeInsets.fromLTRB(4, 0, 4, 8),
                      ),
                      IosGlassCard(
                        padding: const EdgeInsets.all(12),
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: types.map((t) {
                            final code = t['code'] ?? 'other';
                            final label = t['label'] ?? code;
                            final isSelected = selectedType == code;
                            return Material(
                              color: Colors.transparent,
                              child: InkWell(
                                borderRadius: BorderRadius.circular(14),
                                onTap: () => setDlgState(() => selectedType = code),
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 160),
                                  curve: Curves.easeOutCubic,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 11,
                                    vertical: 8,
                                  ),
                                  decoration: BoxDecoration(
                                    color: isSelected
                                        ? indigo.withAlpha(isDark ? 52 : 28)
                                        : AppTheme.subtleFill(ctx),
                                    borderRadius: BorderRadius.circular(14),
                                    border: Border.all(
                                      color: isSelected
                                          ? indigo
                                          : borderColor,
                                      width: isSelected ? 1.2 : 0.8,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        isSelected
                                            ? Icons.check_circle_rounded
                                            : _iconForDocumentType(code),
                                        size: 16,
                                        color: isSelected
                                            ? indigo
                                            : cs.onSurface.withAlpha(145),
                                      ),
                                      const SizedBox(width: 6),
                                      Flexible(
                                        child: Text(
                                          label,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 13,
                                            fontWeight: isSelected
                                                ? FontWeight.w600
                                                : FontWeight.w500,
                                            color: isSelected
                                                ? indigo
                                                : cs.onSurface,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          }).toList(),
                        ),
                      ),
                      const SizedBox(height: 16),
                      const IosSectionHeader(
                        'Сведения о файле',
                        padding: EdgeInsets.fromLTRB(4, 0, 4, 8),
                      ),
                      IosGlassCard(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            TextField(
                              controller: titleCtrl,
                              textInputAction: TextInputAction.next,
                              onChanged: (_) => setDlgState(() {}),
                              decoration: fieldDecoration(
                                label: 'Название документа',
                                hint: initialTitle,
                                prefixIcon: Icons.description_rounded,
                                suffixIcon: titleCtrl.text.isNotEmpty
                                    ? IconButton(
                                        tooltip: 'Очистить',
                                        icon: Icon(
                                          Icons.cancel_rounded,
                                          size: 18,
                                          color: cs.onSurface.withAlpha(115),
                                        ),
                                        onPressed: () {
                                          titleCtrl.clear();
                                          setDlgState(() {});
                                        },
                                      )
                                    : null,
                              ),
                            ),
                            const SizedBox(height: 12),
                            TextField(
                              controller: descCtrl,
                              minLines: 2,
                              maxLines: 3,
                              textInputAction: TextInputAction.done,
                              onSubmitted: (_) => submit(),
                              decoration: fieldDecoration(
                                label: 'Описание (необязательно)',
                                hint: 'Краткое примечание к документу...',
                                alignLabelWithHint: true,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Divider(height: 0.75, thickness: 0.75, color: borderColor),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: const Text('Отмена'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      flex: 2,
                      child: FilledButton.icon(
                        onPressed: submit,
                        icon: const Icon(Icons.upload_rounded, size: 18),
                        label: const Text('Загрузить'),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    ),
  );

  titleCtrl.dispose();
  descCtrl.dispose();
  return result;
}
