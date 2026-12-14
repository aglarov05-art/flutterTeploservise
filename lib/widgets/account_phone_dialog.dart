import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/whatsapp_broadcast_models.dart';
import '../services/whatsapp_broadcast_service.dart';
import '../utils/app_theme.dart';
import '../utils/ru_phone_formatter.dart';
import 'ios_ui.dart';

export '../utils/ru_phone_formatter.dart' show formatRuPhoneDisplay;

/// Общая подсказка для карточки, досье и диалога телефонов счёта.
const gisApplicantPhoneHint =
    'ФИО заявителя из ГИС ЖКХ не подтверждает, кому принадлежит номер.';
const gisOwnerMatchHint =
    'Номер остаётся дополнительным. Совпадение не даёт доступа к личному кабинету или боту и не заменяет согласие на рассылку.\n'
    'Менять роль не нужно. Для согласия жилец сам отправляет с этого номера в WhatsApp текущей организации «Согласен на рассылку» или «Согласна на рассылку». '
    'В «Рассылках WhatsApp» администратор задаёт общий режим для организации. При создании отдельной рассылки можно выбрать прямую отправку для таких номеров без согласия и ответа. '
    '«Стоп» имеет приоритет. Повторное согласие не отменяет отписку.';

/// Результат редактирования телефона лицевого счёта.
class AccountPhoneEditResult {
  final String? phone;
  final String? phoneDisplay;
  final bool extraPhonesChanged;

  const AccountPhoneEditResult({
    this.phone,
    this.phoneDisplay,
    this.extraPhonesChanged = false,
  });
}

/// Диалог добавления / редактирования одного дополнительного контакта Л/С
/// (мать, отец, брат, сестра, родственник, квартирант и т.д.).
Future<AccountPhoneItem?> showAccountExtraPhoneEditorDialog({
  required BuildContext context,
  required WidgetRef ref,
  required int accountId,
  AccountPhoneItem? existing,
}) {
  return showDialog<AccountPhoneItem>(
    context: context,
    builder: (ctx) => _AccountExtraPhoneEditorDialog(
      ref: ref,
      accountId: accountId,
      existing: existing,
    ),
  );
}

class _AccountExtraPhoneEditorDialog extends StatefulWidget {
  final WidgetRef ref;
  final int accountId;
  final AccountPhoneItem? existing;

  const _AccountExtraPhoneEditorDialog({
    required this.ref,
    required this.accountId,
    this.existing,
  });

  @override
  State<_AccountExtraPhoneEditorDialog> createState() =>
      _AccountExtraPhoneEditorDialogState();
}

class _AccountExtraPhoneEditorDialogState
    extends State<_AccountExtraPhoneEditorDialog> {
  late final TextEditingController _phoneCtrl;
  late final TextEditingController _labelCtrl;
  late final TextEditingController _noteCtrl;
  late String _relationType;
  late bool _isPrimary;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final ex = widget.existing;
    _phoneCtrl = TextEditingController(
      text: formatRuPhoneDisplay(ex?.phone),
    );
    _labelCtrl = TextEditingController(text: ex?.label ?? '');
    _noteCtrl = TextEditingController(text: ex?.note ?? '');
    _relationType = ex?.relationType ?? 'mother';
    _isPrimary = ex?.isPrimary ?? false;
  }

  @override
  void dispose() {
    _phoneCtrl.dispose();
    _labelCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final raw = _phoneCtrl.text.trim();
    final digits = raw.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.length < 10 || digits.length > 15) {
      setState(() {
        _error = 'Укажите корректный номер (10–11 цифр), например +7 999 123-45-67';
      });
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final svc = widget.ref.read(whatsappBroadcastServiceProvider);
      final AccountPhoneItem saved;
      if (widget.existing != null) {
        saved = await svc.updateAccountExtraPhone(
          widget.accountId,
          widget.existing!.id,
          ifUnmodifiedSince: widget.existing!.updatedAt,
          phone: raw,
          // Системный статус присваивает сервер. Сохранение подписи не
          // должно подтверждать номер вручную или сбрасывать совпадение.
          relationType: widget.existing!.isGisImport && _relationType == widget.existing!.relationType
              ? null
              : _relationType,
          label: _labelCtrl.text.trim(),
          note: _noteCtrl.text.trim(),
          isPrimary: _isPrimary,
        );
      } else {
        saved = await svc.addAccountExtraPhone(
          widget.accountId,
          phone: raw,
          relationType: _relationType,
          label: _labelCtrl.text.trim(),
          note: _noteCtrl.text.trim(),
          isPrimary: _isPrimary,
        );
      }
      if (!mounted) return;
      Navigator.pop(context, saved);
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
    const waGreen = Color(0xFF25D366);
    final isEdit = widget.existing != null;
    final imported = widget.existing?.isGisImport == true;
    final matched = widget.existing?.isGisOwnerMatch == true;
    final confirmsNumber = imported &&
        (_isPrimary || _relationType != widget.existing!.relationType);
    final losesMatch = matched && !confirmsNumber &&
        normalizeRuPhoneForApi(_phoneCtrl.text) != normalizeRuPhoneForApi(widget.existing!.phone);

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      title: Text(
        isEdit ? 'Изменить контактный номер' : 'Дополнительный номер',
        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
      ),
      content: SizedBox(
        width: 390,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (matched) ...[
                Text(widget.existing!.relationLabel, style: Theme.of(context).textTheme.titleSmall),
                if (!losesMatch && !confirmsNumber)
                  if (widget.existing!.gisWhatsappStatus case final status?)
                    Text(status, style: Theme.of(context).textTheme.labelMedium),
                const SizedBox(height: 6),
                const Text(
                  '$gisOwnerMatchHint Смена роли или назначение основным подтверждает номер вручную.',
                  style: TextStyle(fontSize: 13),
                ),
                const SizedBox(height: 12),
              ] else if (imported) ...[
                Text(
                  'Это номер из ГИС ЖКХ. Проверьте, кому он принадлежит. '
                  'При смене роли или назначении основным номер станет подтверждённым и сможет участвовать в рассылках.',
                  style: TextStyle(color: cs.error, fontSize: 13, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 12),
              ],
              Text(
                'Чей это номер:',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: cs.onSurface.withAlpha(165),
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  if (imported)
                    ChoiceChip(
                      label: Text(
                        matched && !losesMatch ? 'По адресу и ФИО' : 'Не подтверждён',
                        style: const TextStyle(fontSize: 12),
                      ),
                      selected: !confirmsNumber,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) => setState(() {
                        _relationType = widget.existing!.relationType;
                        _isPrimary = false;
                      }),
                    ),
                  for (final (key, lbl) in kAccountPhoneRelationPresets)
                    ChoiceChip(
                      key: Key('extra_phone_rel_$key'),
                      label: Text(lbl, style: const TextStyle(fontSize: 12)),
                      selected: _relationType == key,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) => setState(() => _relationType = key),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('extra_phone_number_input'),
                controller: _phoneCtrl,
                autofocus: !isEdit,
                onChanged: matched ? (_) => setState(() {}) : null,
                keyboardType: TextInputType.phone,
                inputFormatters: const [RuPhoneInputFormatter()],
                decoration: InputDecoration(
                  labelText: 'Номер телефона',
                  hintText: '+7 (999) 123-45-67',
                  prefixIcon: const Icon(Icons.phone_rounded, color: waGreen, size: 20),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ),
              if (losesMatch)
                Text(
                  'После изменения номера контакт вернётся в очередь ручной проверки.',
                  style: TextStyle(color: cs.error, fontSize: 13),
                ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('extra_phone_label_input'),
                controller: _labelCtrl,
                minLines: 1,
                maxLines: imported ? 4 : 1,
                keyboardType: TextInputType.text,
                decoration: InputDecoration(
                  labelText: 'Имя / подпись (необязательно)',
                  hintText: 'Например: Мама Аминат или Брат Руслан',
                  prefixIcon: const Icon(Icons.person_outline_rounded, size: 20),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _noteCtrl,
                decoration: InputDecoration(
                  labelText: 'Комментарий (необязательно)',
                  hintText: 'Например: звонить после 18:00',
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text(
                  'Сделать основным номером Л/С',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
                value: _isPrimary,
                onChanged: (v) => setState(() => _isPrimary = v),
              ),
              if (_error != null) ...[
                const SizedBox(height: 6),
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
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        FilledButton(
          key: const Key('extra_phone_save_btn'),
          onPressed: _saving ? null : _save,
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
              : Text(!confirmsNumber ? 'Сохранить'
                  : matched ? 'Подтвердить вручную' : 'Подтвердить номер'),
        ),
      ],
    );
  }
}

/// Быстрый iOS 26 диалог добавления / изменения основного и дополнительных телефонов Л/С.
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
  String? _currentPrimaryPhone;
  String? _accountVersion;
  bool _versionConflict = false;
  bool _saving = false;
  bool _loadingExtras = true;
  bool _extrasChanged = false;
  List<AccountPhoneItem> _extraPhones = const [];
  String? _error;

  @override
  void initState() {
    super.initState();
    _currentPrimaryPhone = widget.currentPhone;
    _ctrl = TextEditingController(
      text: formatRuPhoneDisplay(widget.currentPhone),
    );
    _loadExtras();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _loadExtras() async {
    try {
      final snapshot = await widget.ref
          .read(whatsappBroadcastServiceProvider)
          .accountPhonesSnapshot(widget.accountId);
      if (!mounted) return;
      setState(() {
        _extraPhones = snapshot.items;
        if (snapshot.updatedAt != null) {
          final initial = formatRuPhoneDisplay(_currentPrimaryPhone);
          final latest = formatRuPhoneDisplay(snapshot.primary);
          if (_ctrl.text == initial) {
            _ctrl.text = latest;
            _currentPrimaryPhone = snapshot.primary;
          } else if (initial != latest) {
            _versionConflict = true;
            _error = 'Телефон уже изменён. Откройте карточку повторно.';
            _loadingExtras = false;
            return;
          }
        }
        _accountVersion = snapshot.updatedAt;
        _loadingExtras = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingExtras = false);
    }
  }

  Future<void> _addOrEditExtra([AccountPhoneItem? existing]) async {
    final res = await showAccountExtraPhoneEditorDialog(
      context: context,
      ref: widget.ref,
      accountId: widget.accountId,
      existing: existing,
    );
    if (res != null && mounted) {
      _extrasChanged = true;
      if (res.isPrimary) {
        _currentPrimaryPhone = res.phone;
        _ctrl.text = formatRuPhoneDisplay(res.phone);
      }
      await _loadExtras();
    }
  }

  Future<void> _deleteExtra(AccountPhoneItem item) async {
    try {
      final resp = await widget.ref
          .read(whatsappBroadcastServiceProvider)
          .deleteAccountExtraPhone(widget.accountId, item.id);
      if (!mounted) return;
      _extrasChanged = true;
      if (resp['primary_phone_cleared'] == true) {
        _currentPrimaryPhone = null;
        _ctrl.text = '';
      }
      setState(() {
        _accountVersion = resp['updated_at']?.toString() ?? _accountVersion;
        _extraPhones = _extraPhones.where((e) => e.id != item.id).toList();
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = 'Не удалось удалить номер: $e');
    }
  }

  Future<void> _save({bool clear = false}) async {
    if (_loadingExtras || _saving || _versionConflict) return;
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
      final data = await svc.updateAccountPhone(
        widget.accountId, raw, ifUnmodifiedSince: _accountVersion,
      );
      if (!mounted) return;
      Navigator.pop(
        context,
        AccountPhoneEditResult(
          phone: data['phone']?.toString(),
          phoneDisplay: data['phone_display']?.toString(),
          extraPhonesChanged: _extrasChanged,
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
    const waGreen = Color(0xFF25D366);
    final hasExisting = _currentPrimaryPhone != null &&
        _currentPrimaryPhone!.trim().isNotEmpty;

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      title: Row(
        children: [
          const IosSquircleIcon(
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
                  hasExisting ? 'Телефоны абонента' : 'Добавить телефон',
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
        width: 390,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Основной номер сохранится в Л/С; ниже можно привязать сколько угодно доп. номеров (мать, отец, брат, родственники).',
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
                  labelText: 'Основной телефон (WhatsApp)',
                  hintText: '+7 (999) 123-45-67',
                  prefixIcon: const Icon(Icons.chat_rounded, color: waGreen, size: 20),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Дополнительные номера (${_extraPhones.length})',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface.withAlpha(170),
                      ),
                    ),
                  ),
                  TextButton.icon(
                    key: const Key('account_add_extra_phone_btn'),
                    onPressed: _saving ? null : () => _addOrEditExtra(),
                    icon: const Icon(Icons.add_rounded, size: 16),
                    label: const Text('Добавить', style: TextStyle(fontSize: 12)),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    ),
                  ),
                ],
              ),
              if (_extraPhones.any((ep) => ep.isGisCandidate))
                Text(gisApplicantPhoneHint, style: Theme.of(context).textTheme.bodySmall),
              if (_extraPhones.any((ep) => ep.isGisOwnerMatch))
                Text(gisOwnerMatchHint, style: Theme.of(context).textTheme.bodySmall),
              if (_loadingExtras)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 6),
                  child: LinearProgressIndicator(minHeight: 2),
                )
              else if (_extraPhones.isEmpty)
                Text(
                  'Нет доп. номеров (можно добавить номер матери, отца, брата, родственника)',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: cs.onSurface.withAlpha(125),
                  ),
                )
              else
                ..._extraPhones.map(
                  (ep) => Container(
                    margin: const EdgeInsets.only(top: 6),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerHighest.withAlpha(110),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: cs.onSurface.withAlpha(24),
                        width: 0.7,
                      ),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      ep.displayTitle,
                                      style: const TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                      ),
                                      overflow: ep.isGisImport ? TextOverflow.visible : TextOverflow.ellipsis,
                                    ),
                                  ),
                                  if (ep.isPrimary) ...[
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 5,
                                        vertical: 1,
                                      ),
                                      decoration: BoxDecoration(
                                        color: waGreen.withAlpha(32),
                                        borderRadius: BorderRadius.circular(5),
                                      ),
                                      child: const Text(
                                        'Основной',
                                        style: TextStyle(
                                          fontSize: 9.5,
                                          fontWeight: FontWeight.w700,
                                          color: waGreen,
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              Text(
                                ep.phoneDisplay ?? ep.phone,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: cs.onSurface.withAlpha(190),
                                ),
                              ),
                              if (ep.gisWhatsappStatus case final status?)
                                Text(status, style: Theme.of(context).textTheme.labelMedium),
                              if (ep.isGisImport && ep.note?.isNotEmpty == true)
                                Text(ep.note!, style: Theme.of(context).textTheme.bodySmall),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: 'Изменить',
                          icon: const Icon(Icons.edit_outlined, size: 17),
                          visualDensity: VisualDensity.compact,
                          onPressed: _saving ? null : () => _addOrEditExtra(ep),
                        ),
                        IconButton(
                          tooltip: 'Удалить',
                          icon: Icon(
                            Icons.delete_outline_rounded,
                            size: 17,
                            color: AppTheme.red(context),
                          ),
                          visualDensity: VisualDensity.compact,
                          onPressed: _saving ? null : () => _deleteExtra(ep),
                        ),
                      ],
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
      ),
      actions: [
        if (hasExisting)
          TextButton(
            onPressed: _saving || _loadingExtras || _versionConflict ? null : () => _save(clear: true),
            style: TextButton.styleFrom(foregroundColor: AppTheme.red(context)),
            child: const Text('Удалить'),
          ),
        TextButton(
          onPressed: _saving
              ? null
              : () => Navigator.pop(
                    context,
                    _extrasChanged
                        ? AccountPhoneEditResult(
                            phone: _currentPrimaryPhone,
                            phoneDisplay:
                                formatRuPhoneDisplay(_currentPrimaryPhone),
                            extraPhonesChanged: true,
                          )
                        : null,
                  ),
          child: const Text('Отмена'),
        ),
        FilledButton(
          key: const Key('account_phone_save_btn'),
          onPressed: _saving || _loadingExtras || _versionConflict ? null : () => _save(),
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
