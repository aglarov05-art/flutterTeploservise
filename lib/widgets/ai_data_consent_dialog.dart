import 'package:flutter/material.dart';
import '../utils/app_theme.dart';

/// Диалог явного согласия перед первой передачей спорных адресов
/// во внешний сервис ИИ (LLM) или DaData (App Store Review Guideline 5.1.2(i)).
///
/// Возвращает `true` только если пользователь нажал «Разрешить».
/// При нажатии «Отказаться» или закрытии диалога возвращает `false` —
/// при этом базовое локальное сопоставление адресов продолжает работать без ограничений.
Future<bool> showAiDataConsentDialog(
  BuildContext context, {
  required String provider,
  required String endpointDisplay,
  String? modelName,
}) async {
  final isLlm = provider == 'llm';
  final providerTitle = isLlm ? 'внешней нейросети (LLM)' : 'сервису DaData';
  final destinationLabel = isLlm
      ? (endpointDisplay.trim().isNotEmpty
          ? endpointDisplay.trim()
          : 'Сервер нейросети вашей организации')
      : 'DaData API (cleaner.dadata.ru / suggestions.dadata.ru)';

  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: true,
    builder: (ctx) {
      final colorScheme = Theme.of(ctx).colorScheme;
      final accent = AppTheme.accent(ctx);
      final muted = colorScheme.onSurface.withAlpha(170);

      return AlertDialog(
        key: const ValueKey('ai_data_consent_dialog'),
        icon: Icon(
          Icons.privacy_tip_outlined,
          color: accent,
          size: 32,
        ),
        title: Text(
          isLlm
              ? 'Согласие на передачу адресов в ИИ'
              : 'Согласие на передачу адресов в DaData',
          textAlign: TextAlign.center,
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Перед первой отправкой спорных адресов $providerTitle подтвердите передачу данных:',
                  style: TextStyle(
                    fontSize: 13.5,
                    color: colorScheme.onSurface,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 12),
                _ConsentInfoItem(
                  icon: Icons.text_snippet_outlined,
                  title: 'Какие данные передаются',
                  body:
                      'Только текст спорных адресов и список вариантов для сверки. Пароли, ФИО сотрудников, лицевые счета, платёжные реквизиты и прочие персональные данные не передаются.',
                  accent: accent,
                  muted: muted,
                ),
                const SizedBox(height: 10),
                _ConsentInfoItem(
                  icon: Icons.cloud_upload_outlined,
                  title: 'Кому передаются',
                  body: isLlm && modelName != null && modelName.trim().isNotEmpty
                      ? '$destinationLabel (модель: ${modelName.trim()})'
                      : destinationLabel,
                  accent: accent,
                  muted: muted,
                ),
                const SizedBox(height: 10),
                _ConsentInfoItem(
                  icon: Icons.auto_fix_high_rounded,
                  title: 'Цель передачи',
                  body:
                      'Помощь в сопоставлении спорных и нестандартных адресов из загружаемых таблиц.',
                  accent: accent,
                  muted: muted,
                ),
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: accent.withAlpha(18),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: accent.withAlpha(60)),
                  ),
                  child: Text(
                    'Вы можете отказаться — локальная сверка адресов и выгрузка Excel продолжат работать в полном объёме. Согласие можно отозвать в любой момент в меню «Настройки и словарь».',
                    style: TextStyle(
                      fontSize: 12,
                      color: colorScheme.onSurface.withAlpha(205),
                      height: 1.35,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            key: const ValueKey('ai_consent_decline_btn'),
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отказаться'),
          ),
          FilledButton(
            key: const ValueKey('ai_consent_allow_btn'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Разрешить'),
          ),
        ],
      );
    },
  );
  return result == true;
}

class _ConsentInfoItem extends StatelessWidget {
  final IconData icon;
  final String title;
  final String body;
  final Color accent;
  final Color muted;

  const _ConsentInfoItem({
    required this.icon,
    required this.title,
    required this.body,
    required this.accent,
    required this.muted,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(icon, size: 18, color: accent),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                body,
                style: TextStyle(
                  fontSize: 12.5,
                  color: muted,
                  height: 1.32,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
