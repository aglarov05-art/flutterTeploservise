import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/incident_models.dart';
import '../../models/permission_key.dart';
import '../../services/gis_executor_service.dart';
import '../../services/incident_service.dart';
import '../../screens/gis_executors_screen.dart';
import '../../services/permission_service.dart';
import '../../utils/app_theme.dart';

/// Обращение ГИС ЖКХ и ответ оператора.
///
/// Показывается ТОЛЬКО у инцидентов, загруженных из выгрузки обращений
/// (`incident.isGisAppeal`). У инцидента, созданного в приложении,
/// карточки нет вовсе: поля портала там пустые, и показывать их значило
/// бы превращать обычный инцидент в заполнение реквизитов ГИС.
///
/// Ответ, написанный здесь, уезжает в портал через
/// «Настройки → ГИС ЖКХ → Ответы на обращения».
class GisAppealCard extends ConsumerStatefulWidget {
  final IncidentResponse incident;

  const GisAppealCard({super.key, required this.incident});

  @override
  ConsumerState<GisAppealCard> createState() => _GisAppealCardState();
}

class _GisAppealCardState extends ConsumerState<GisAppealCard> {
  late TextEditingController _answer;
  late TextEditingController _execName;
  late TextEditingController _execGuid;
  late bool _markDone;
  late bool _autoSend;
  bool _saving = false;
  bool _dirty = false;

  @override
  void initState() {
    super.initState();
    _answer = TextEditingController(text: widget.incident.gisAnswerText ?? '');
    _execName = TextEditingController(
        text: widget.incident.gisAnswerExecutorName ?? '');
    _execGuid = TextEditingController(
        text: widget.incident.gisAnswerExecutorGuid ?? '');
    for (final c in [_execName, _execGuid]) {
      c.addListener(() {
        if (!_dirty) setState(() => _dirty = true);
      });
    }
    _markDone = widget.incident.gisAnswerMarkDone ?? false;
    _autoSend = widget.incident.gisAnswerAutoSend ?? true;
    _answer.addListener(() {
      final changed = _answer.text != (widget.incident.gisAnswerText ?? '');
      if (changed != _dirty) setState(() => _dirty = changed);
    });
  }

  @override
  void dispose() {
    _answer.dispose();
    _execName.dispose();
    _execGuid.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!ref.read(permissionStateProvider)
        .hasPermission(PermissionKey.incidentUpdate)) {
      _toast('Нет прав на редактирование инцидентов', Colors.red);
      return;
    }
    setState(() => _saving = true);
    try {
      await ref.read(incidentServiceProvider).updateIncident(
            widget.incident.id,
            IncidentUpdate(
              id: widget.incident.id,
              gisAnswerText: _answer.text.trim(),
              gisAnswerExecutorName: _execName.text.trim(),
              gisAnswerExecutorGuid: _execGuid.text.trim(),
              gisAnswerMarkDone: _markDone,
              gisAnswerAutoSend: _autoSend,
            ),
          );
      if (mounted) {
        setState(() => _dirty = false);
        _toast('Ответ сохранён. Выгрузите его в «ГИС ЖКХ → Ответы на '
            'обращения»', Colors.green);
      }
    } on DioException catch (e) {
      final detail = e.response?.data;
      _toast(
        detail is Map && detail['detail'] != null
            ? detail['detail'].toString()
            : 'Не удалось сохранить ответ',
        Colors.red,
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _toast(String text, Color color) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text), backgroundColor: color),
    );
  }

  /// Можно ли отвечать: портал принимает ответ только у «В работе» и
  /// «Исполнено» (INT043021). Пустой статус не мешаем — он мог не
  /// приехать в выгрузке.
  bool _isAnswerable(String? status) {
    final value = (status ?? '').trim().toLowerCase();
    return value.isEmpty || value == 'в работе' || value == 'исполнено';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final inc = widget.incident;
    final sent = inc.gisAnswerAt != null && !_dirty;

    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Icon(Icons.mark_email_unread,
                  size: 20, color: theme.colorScheme.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text('Обращение ГИС ЖКХ',
                    style: theme.textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.bold)),
              ),
              if (inc.gisAppealStatus != null)
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primary.withAlpha(30),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(inc.gisAppealStatus!,
                      style: const TextStyle(fontSize: 11)),
                ),
            ]),
            const Divider(height: 20),

            // Реквизиты обращения — только чтение: это данные портала.
            if (inc.gisAppealNumber != null)
              _row(Icons.confirmation_number, 'Номер', inc.gisAppealNumber!),
            if (inc.gisAppealDate != null)
              _row(Icons.event, 'Дата обращения', _date(inc.gisAppealDate)),
            if (inc.gisThemeName != null)
              _row(Icons.topic, 'Тема',
                  '${inc.gisThemeName}'
                  '${inc.gisThemeCode != null ? " (код ${inc.gisThemeCode})" : ""}'),
            if (inc.gisApplicantName != null)
              _row(Icons.person, 'Заявитель', inc.gisApplicantName!),
            if (inc.gisApplicantEmail != null)
              _row(Icons.email, 'E-mail', inc.gisApplicantEmail!),
            if (inc.gisApplicantPhone != null)
              _row(Icons.phone, 'Телефон', inc.gisApplicantPhone!),
            if (inc.gisAddress != null)
              _row(Icons.location_on, 'Адрес',
                  '${inc.gisAddress}'
                  '${(inc.gisPremisesNumber ?? "").isNotEmpty ? ", пом. ${inc.gisPremisesNumber}" : ""}'),
            if (inc.gisDueDate != null && inc.gisDueDate!.isNotEmpty)
              _row(Icons.schedule, 'Срок исполнения', inc.gisDueDate!),
            if ((inc.gisCollective ?? '').toLowerCase() == 'да')
              _row(Icons.groups, 'Коллективное', 'Да'),

            if ((inc.gisText ?? '').isNotEmpty) ...[
              const SizedBox(height: 10),
              Text('Текст обращения',
                  style: TextStyle(
                      fontSize: 12, color: Colors.grey.shade600)),
              const SizedBox(height: 4),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.grey.withAlpha(25),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: SelectableText(inc.gisText!,
                    style: const TextStyle(fontSize: 13)),
              ),
            ],

            // Портал принимает ответ только у обращения в статусе
            // «В работе» или «Исполнено» (INT043021). Предупреждаем
            // здесь, а не после отказа портала.
            if (!_isAnswerable(inc.gisAppealStatus)) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.orange.withAlpha(30),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.orange.withAlpha(90)),
                ),
                child: Row(children: [
                  const Icon(Icons.info_outline,
                      size: 18, color: Colors.orange),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Обращение в статусе «${inc.gisAppealStatus}». '
                      'Портал примет ответ только после того, как его '
                      'возьмут в работу в личном кабинете ГИС ЖКХ — '
                      'в выгрузку оно пока не попадёт.',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                ]),
              ),
            ],

            const Divider(height: 24),
            _answerBlock(theme, sent),
          ],
        ),
      ),
    );
  }

  Widget _answerBlock(ThemeData theme, bool sent) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(children: [
          Text('Ответ на обращение',
              style: theme.textTheme.titleSmall
                  ?.copyWith(fontWeight: FontWeight.bold)),
          const Spacer(),
          if (sent)
            Row(children: [
              const Icon(Icons.check_circle, size: 14, color: Colors.green),
              const SizedBox(width: 4),
              Text('выгружен ${_date(widget.incident.gisAnswerAt)}',
                  style: const TextStyle(fontSize: 11, color: Colors.green)),
            ]),
        ]),
        const SizedBox(height: 8),
        TextField(
          controller: _answer,
          maxLines: 6,
          minLines: 3,
          // Портал ограничивает текст ответа 10 000 символами.
          maxLength: 10000,
          decoration: const InputDecoration(
            hintText: 'Что сделано по обращению — этот текст уйдёт заявителю',
            border: OutlineInputBorder(),
            isDense: true,
          ),
        ),
        const SizedBox(height: 10),
        // Исполнитель выбирается из справочника организации, а GUID
        // подставляется сам: в шаблон уезжает только он (колонка E), а
        // вбивать 36 символов руками в каждое обращение — верный способ
        // получить отказ портала уже после загрузки файла.
        _executorPicker(theme),
        const SizedBox(height: 4),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          value: _markDone,
          onChanged: (v) => setState(() {
            _markDone = v ?? false;
            _dirty = true;
          }),
          title: const Text('Отметить обращение исполненным',
              style: TextStyle(fontSize: 13)),
          subtitle: const Text(
              'портал закроет обращение после приёма ответа',
              style: TextStyle(fontSize: 11)),
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          value: _autoSend,
          onChanged: (v) => setState(() {
            _autoSend = v ?? false;
            _dirty = true;
          }),
          title: const Text('Отправить ответ заявителю автоматически',
              style: TextStyle(fontSize: 13)),
          subtitle: const Text(
              'иначе ответ только добавится, без отправки',
              style: TextStyle(fontSize: 11)),
        ),
        const SizedBox(height: 4),
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            onPressed: _saving || !_dirty ? null : _save,
            icon: _saving
                ? const SizedBox(
                    width: 16, height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.save, size: 18),
            label: Text(_saving ? 'Сохранение…' : 'Сохранить ответ'),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'Готовый файл для портала: Настройки → ГИС ЖКХ → '
          '«Ответы на обращения» (выберите период).',
          style: TextStyle(fontSize: 11, color: Colors.grey.shade500),
        ),
      ],
    );
  }

  /// Выбор исполнителя из справочника организации.
  ///
  /// Справочник у каждой компании свой (tenant), поэтому список приходит
  /// с сервера как есть — фильтровать на клиенте нечего.
  Widget _executorPicker(ThemeData theme) {
    final async = ref.watch(gisExecutorsProvider);
    return async.when(
      loading: () => const Padding(
        padding: EdgeInsets.symmetric(vertical: 8),
        child: LinearProgressIndicator(),
      ),
      error: (e, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Не удалось загрузить исполнителей: $e',
              style: const TextStyle(fontSize: 12, color: AppTheme.errorRed)),
          const SizedBox(height: 4),
          // Запас на случай недоступного справочника: ответ всё равно
          // можно отправить от текущего пользователя портала.
          Text('Ответ уйдёт от текущего пользователя портала',
              style: TextStyle(fontSize: 11, color: Colors.grey.shade500)),
        ],
      ),
      data: (list) {
        if (list.isEmpty) {
          return Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.orange.withAlpha(25),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Справочник исполнителей пуст',
                    style: TextStyle(
                        fontSize: 13, fontWeight: FontWeight.bold)),
                const SizedBox(height: 2),
                Text(
                  'Идентификаторы берутся из личного кабинета портала. '
                  'Без исполнителя ответ уйдёт от текущего пользователя '
                  'портала — это тоже допустимо.',
                  style: TextStyle(fontSize: 11, color: Colors.grey.shade700),
                ),
                const SizedBox(height: 6),
                // Прямой переход: иначе оператор ищет справочник по
                // меню, уже находясь в карточке обращения.
                InkWell(
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => const GisExecutorsScreen()),
                  ),
                  child: const Row(children: [
                    Icon(Icons.badge_outlined,
                        size: 15, color: AppTheme.primaryBlue),
                    SizedBox(width: 6),
                    Text('Открыть справочник исполнителей',
                        style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: AppTheme.primaryBlue)),
                  ]),
                ),
              ],
            ),
          );
        }

        // Если в обращении лежит GUID, которого нет в справочнике
        // (исполнителя удалили или ответ пришёл из прошлой выгрузки),
        // показываем его отдельным пунктом, а не теряем молча.
        final known = list.any((x) => x.gisGuid == _execGuid.text);
        final current = _execGuid.text.isEmpty ? null : _execGuid.text;

        return DropdownButtonFormField<String?>(
          initialValue: known ? current : (current == null ? null : '__kept__'),
          isExpanded: true,
          decoration: const InputDecoration(
            labelText: 'Исполнитель',
            helperText: 'Пусто — ответ уйдёт от текущего пользователя портала',
            helperMaxLines: 2,
            border: OutlineInputBorder(),
            isDense: true,
          ),
          items: [
            const DropdownMenuItem<String?>(
              value: null,
              child: Text('Не указывать', style: TextStyle(fontSize: 13)),
            ),
            if (current != null && !known)
              DropdownMenuItem<String?>(
                value: '__kept__',
                child: Text(
                  '${_execName.text.isEmpty ? "Прежний исполнитель" : _execName.text}'
                  ' (нет в справочнике)',
                  style: const TextStyle(fontSize: 13),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            for (final ex in list)
              DropdownMenuItem<String?>(
                value: ex.gisGuid,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(ex.fullName,
                        style: const TextStyle(fontSize: 13),
                        overflow: TextOverflow.ellipsis),
                    if (ex.subtitle.isNotEmpty)
                      Text(ex.subtitle,
                          style: TextStyle(
                              fontSize: 10, color: Colors.grey.shade600),
                          overflow: TextOverflow.ellipsis),
                  ],
                ),
              ),
          ],
          onChanged: (value) {
            if (value == '__kept__') return;
            setState(() {
              if (value == null) {
                _execGuid.text = '';
                _execName.text = '';
              } else {
                final picked = list.firstWhere((x) => x.gisGuid == value);
                _execGuid.text = picked.gisGuid;
                _execName.text = picked.fullName;
              }
              _dirty = true;
            });
          },
        );
      },
    );
  }

  Widget _row(IconData icon, String label, String value) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 15, color: Colors.grey.shade500),
            const SizedBox(width: 8),
            Text('$label: ',
                style: TextStyle(fontSize: 12, color: Colors.grey.shade600)),
            Expanded(
              child: Text(value, style: const TextStyle(fontSize: 13)),
            ),
          ],
        ),
      );

  /// «08.10.2026» из ISO-даты.
  String _date(String? iso) {
    if (iso == null) return '—';
    final d = DateTime.tryParse(iso);
    if (d == null) return iso;
    final l = d.toLocal();
    return '${l.day.toString().padLeft(2, '0')}.'
        '${l.month.toString().padLeft(2, '0')}.${l.year}';
  }
}
