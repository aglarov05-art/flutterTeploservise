import 'package:flutter/material.dart';
import '../utils/app_theme.dart';

/// Диалог отправки жалобы на сообщение в чате инцидента администратору УК
/// (App Store Review Guideline 1.2 — модерация пользовательского контента).
Future<String?> showChatReportDialog(
  BuildContext context, {
  required String authorName,
}) async {
  const presets = <String>[
    'Некорректный тон или оскорбления',
    'Спам или нерелевантное сообщение',
    'Разглашение персональных данных',
    'Недостоверная информация по заявке',
  ];

  final reasonCtrl = TextEditingController();
  String? selectedPreset;
  String? errorText;

  final result = await showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDlgState) {
        final red = AppTheme.red(ctx);
        return AlertDialog(
          key: const ValueKey('chat_report_dialog'),
          icon: Icon(Icons.flag_outlined, color: red, size: 28),
          title: const Text('Пожаловаться администратору'),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Жалоба на сообщение пользователя «$authorName» будет передана администратору вашей организации для проверки.',
                    style: TextStyle(
                      fontSize: 13,
                      color: Theme.of(ctx).colorScheme.onSurface.withAlpha(175),
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final preset in presets)
                        ChoiceChip(
                          label: Text(
                            preset,
                            style: const TextStyle(fontSize: 12),
                          ),
                          selected: selectedPreset == preset,
                          onSelected: (selected) {
                            setDlgState(() {
                              selectedPreset = selected ? preset : null;
                              if (selected) {
                                reasonCtrl.text = preset;
                                errorText = null;
                              }
                            });
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    key: const ValueKey('chat_report_reason_field'),
                    controller: reasonCtrl,
                    maxLines: 3,
                    maxLength: 500,
                    decoration: InputDecoration(
                      labelText: 'Причина жалобы',
                      hintText: 'Опишите нарушение...',
                      errorText: errorText,
                      isDense: true,
                    ),
                    onChanged: (_) {
                      if (errorText != null) {
                        setDlgState(() => errorText = null);
                      }
                    },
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
              key: const ValueKey('chat_report_submit_btn'),
              style: FilledButton.styleFrom(
                backgroundColor: red,
                foregroundColor: Colors.white,
              ),
              onPressed: () {
                final text = reasonCtrl.text.trim();
                if (text.length < 2) {
                  setDlgState(() {
                    errorText = 'Укажите причину жалобы (минимум 2 символа)';
                  });
                  return;
                }
                Navigator.pop(ctx, text);
              },
              child: const Text('Отправить жалобу'),
            ),
          ],
        );
      },
    ),
  );
  reasonCtrl.dispose();
  return result;
}
