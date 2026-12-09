import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/whatsapp_broadcast_service.dart';
import '../utils/app_theme.dart';
import '../utils/ru_phone_formatter.dart';
import 'ios_ui.dart';

export '../utils/ru_phone_formatter.dart' show formatRuPhoneDisplay;

/// Результат редактирования телефона лицевого счёта.
class AccountPhoneEditResult {
  final String? phone;
  final String? phoneDisplay;

  const AccountPhoneEditResult({this.phone, this.phoneDisplay});
}

/// Быстрый iOS 26 диалог добавления / изменения телефона лицевого счёта.
///
/// Возвращает [AccountPhoneEditResult] при успешном сохранении или `null` при отмене.
Future<AccountPhoneEditResult?> showAccountPhoneDialog({
  required BuildContext context,
  required WidgetRef ref,
  required int accountId,
  String? currentPhone,
  String? accountLabel,
}) {
  return showDialog<AccountPhoneEditResult>(
    context: context,
    builder: (ctx) => _AccountPhoneDialog(
      ref: ref,
      accountId: accountId,
      currentPhone: currentPhone,
      accountLabel: accountLabel,
    ),
  );
}

class _AccountPhoneDialog extends StatefulWidget {
  final WidgetRef ref;
  final int accountId;
  final String? currentPhone;
  final String? accountLabel;

  const _AccountPhoneDialog({
    required this.ref,
    required this.accountId,
    this.currentPhone,
    this.accountLabel,
  });

  @override
  State<_AccountPhoneDialog> createState() => _AccountPhoneDialogState();
}

class _AccountPhoneDialogState extends State<_AccountPhoneDialog> {
  late final TextEditingController _ctrl;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(
      text: formatRuPhoneDisplay(widget.currentPhone),
    );
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _save({bool clear = false}) async {
    final raw = clear ? '' : _ctrl.text.trim();
    if (!clear && raw.isNotEmpty) {
      final digits = raw.replaceAll(RegExp(r'[^0-9]'), '');
      if (digits.length < 10 || digits.length > 15) {
        setState(() {
          _error = 'Укажите корректный номер (10–11 цифр), например +7 999 123-45-67';
        });
        return;
      }
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      final svc = widget.ref.read(whatsappBroadcastServiceProvider);
      final data = await svc.updateAccountPhone(widget.accountId, raw);
      if (!mounted) return;
      Navigator.pop(
        context,
        AccountPhoneEditResult(
          phone: data['phone']?.toString(),
          phoneDisplay: data['phone_display']?.toString(),
        ),
      );
    } on DioException catch (e) {
      final detail = e.response?.data is Map
          ? (e.response!.data as Map)['detail']?.toString()
          : null;
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = detail ?? 'Не удалось сохранить номер: ${e.message ?? e}';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = 'Ошибка сохранения: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final waGreen = const Color(0xFF25D366);
    final hasExisting =
        widget.currentPhone != null && widget.currentPhone!.trim().isNotEmpty;

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      title: Row(
        children: [
          IosSquircleIcon(
            icon: Icons.phone_rounded,
            color: waGreen,
            size: 36,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  hasExisting ? 'Телефон абонента' : 'Добавить телефон',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (widget.accountLabel != null &&
                    widget.accountLabel!.isNotEmpty)
                  Text(
                    widget.accountLabel!,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: cs.onSurface.withAlpha(155),
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
              ],
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Номер сохранится в лицевом счёте и автоматически появится в центре WhatsApp-рассылок.',
              style: TextStyle(
                fontSize: 12.5,
                color: cs.onSurface.withAlpha(175),
                height: 1.35,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('account_phone_input'),
              controller: _ctrl,
              autofocus: true,
              keyboardType: TextInputType.phone,
              inputFormatters: const [RuPhoneInputFormatter()],
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _saving ? null : _save(),
              decoration: InputDecoration(
                labelText: 'Номер телефона (WhatsApp)',
                hintText: '+7 (999) 123-45-67',
                prefixIcon: Icon(Icons.chat_rounded, color: waGreen, size: 20),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: TextStyle(
                  fontSize: 12,
                  color: AppTheme.red(context),
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        if (hasExisting)
          TextButton(
            onPressed: _saving ? null : () => _save(clear: true),
            style: TextButton.styleFrom(foregroundColor: AppTheme.red(context)),
            child: const Text('Удалить'),
          ),
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        FilledButton(
          key: const Key('account_phone_save_btn'),
          onPressed: _saving ? null : () => _save(),
          style: FilledButton.styleFrom(
            backgroundColor: waGreen,
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          child: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Text('Сохранить'),
        ),
      ],
    );
  }
}
