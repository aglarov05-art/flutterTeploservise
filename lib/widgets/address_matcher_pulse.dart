import 'dart:async';

import 'package:flutter/material.dart';

import '../models/address_matcher_models.dart';
import '../utils/app_theme.dart';

typedef PulseAddressLaunch = ({
  String scope,
  int threshold,
  int maxApiCalls,
  List<int>? rowIds,
});

enum _PulseScope {
  threshold('below_100'),
  unresolved('unresolved'),
  selected('selected');

  const _PulseScope(this.apiName);
  final String apiName;
}

/// Смета и разовое подтверждение запуска на тех же условиях.
class PulseAddressDialog extends StatefulWidget {
  const PulseAddressDialog({
    super.key,
    required this.initialThreshold,
    required this.estimate,
    required this.errorText,
    this.selectedRowIds = const [],
    this.visibleSelectedRowIds = const [],
    this.resumeScope,
    this.stats,
  });

  final int initialThreshold;
  final List<int> selectedRowIds;
  final List<int> visibleSelectedRowIds;
  final String? resumeScope;
  final MatcherStats? stats;
  final Future<EnrichmentEstimate> Function(String, int, List<int>?) estimate;
  final String Function(Object) errorText;

  @override
  State<PulseAddressDialog> createState() => _PulseAddressDialogState();
}

class _PulseAddressDialogState extends State<PulseAddressDialog> {
  late _PulseScope _scope = switch (widget.resumeScope) {
    'unresolved' => _PulseScope.unresolved,
    'below_100' => _PulseScope.threshold,
    'selected' => _PulseScope.selected,
    _ =>
      widget.selectedRowIds.isNotEmpty
          ? _PulseScope.selected
          : _PulseScope.threshold,
  };
  bool get _selectedOnly => _scope == _PulseScope.selected;
  bool _includeHidden = false;
  int get _hiddenCount =>
      widget.selectedRowIds.length - widget.visibleSelectedRowIds.length;
  List<int>? get _rowIds {
    if (!_selectedOnly) return null;
    return _includeHidden
        ? widget.selectedRowIds
        : widget.visibleSelectedRowIds;
  }

  bool get _overLimit =>
      _selectedOnly && widget.selectedRowIds.length > maxPulseSelectedRows;

  late final _input = TextEditingController(
    text: widget.initialThreshold.clamp(1, 100).toString(),
  );
  int? get _threshold {
    if (_scope != _PulseScope.threshold) {
      return widget.initialThreshold.clamp(1, 100);
    }
    final n = int.tryParse(_input.text.trim(), radix: 10);
    return n != null && n >= 1 && n <= 100 ? n : null;
  }

  Timer? _timer;
  int _revision = 0;
  bool _extendLimit = false;
  EnrichmentEstimate? _estimate;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load(_threshold!, _revision);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _input.dispose();
    super.dispose();
  }

  void _changed({bool immediate = false}) {
    _timer?.cancel();
    final revision = ++_revision;
    final n = _threshold;
    setState(() {
      _estimate = null;
      _error = null;
      _extendLimit = false;
    });
    if (n == null) return;
    if (immediate) {
      _load(n, revision);
    } else {
      _timer = Timer(
        const Duration(milliseconds: 300),
        () => _load(n, revision),
      );
    }
  }

  Future<void> _load(int threshold, int revision) async {
    final ids = _rowIds;
    if (_overLimit || ids?.isEmpty == true) return;
    try {
      final result = await widget.estimate(_scope.apiName, threshold, ids);
      if (!mounted || revision != _revision) return;
      final confirmed = result.rowIds;
      final stats = widget.stats;
      final sameParameters = switch (_scope) {
        _PulseScope.threshold =>
          result.pulseThreshold == threshold &&
              (confirmed == null || confirmed.isEmpty),
        _PulseScope.unresolved =>
          confirmed == null &&
              result.selectedCount == null &&
              (stats == null ||
                  result.grayZoneTotal <=
                      stats.disputedRemaining + stats.notFound),
        _PulseScope.selected =>
          ids != null &&
              result.selectedCount == ids.length &&
              confirmed != null &&
              confirmed.length == ids.length &&
              confirmed.toSet().containsAll(ids) &&
              result.grayZoneTotal <= ids.length,
      };
      if (result.provider != 'pulse' ||
          result.scope != _scope.apiName ||
          result.grayZoneTotal < 0 ||
          !sameParameters) {
        setState(
          () => _error = switch (_scope) {
            _PulseScope.threshold =>
              'Сервер не подтвердил выбранный порог Pulse AI.',
            _PulseScope.selected =>
              'Сервер не подтвердил выбор отмеченных строк. Проверка не запущена.',
            _PulseScope.unresolved =>
              'Сервер не подтвердил проверку только спорных и ненайденных адресов. Проверка не запущена.',
          },
        );
        return;
      }
      setState(() => _estimate = result);
    } catch (e) {
      if (!mounted || revision != _revision) return;
      setState(() => _error = widget.errorText(e));
    }
  }

  Widget _choice(_PulseScope scope, String key, String label) => ChoiceChip(
    key: ValueKey(key),
    label: Text(label),
    selected: _scope == scope,
    onSelected: (active) {
      if (!active) return;
      _scope = scope;
      _includeHidden = false;
      _changed(immediate: true);
    },
  );

  @override
  Widget build(BuildContext context) {
    final n = _threshold;
    final est = _estimate;
    final ids = _rowIds;
    final canStart =
        n != null &&
        est != null &&
        est.grayZoneTotal > 0 &&
        (est.estimatedRequests == 0 || est.maxApiCalls >= 2 || _extendLimit);
    final theme = Theme.of(context);
    return AlertDialog(
      title: const Text('Проверка адресов с Pulse AI'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (widget.resumeScope == 'selected')
                Text(
                  'Продолжить проверку ранее отмеченных строк (${widget.selectedRowIds.length})',
                  style: theme.textTheme.titleMedium,
                )
              else if (widget.resumeScope == 'unresolved')
                Text(
                  'Продолжить проверку спорных и ненайденных адресов',
                  style: theme.textTheme.titleMedium,
                )
              else
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    _choice(
                      _PulseScope.threshold,
                      'pulse_by_threshold',
                      'По порогу',
                    ),
                    _choice(
                      _PulseScope.unresolved,
                      'pulse_unresolved',
                      'Спорные и ненайденные',
                    ),
                    if (widget.selectedRowIds.isNotEmpty)
                      _choice(
                        _PulseScope.selected,
                        'pulse_selected_only',
                        'Только отмеченные строки (${widget.selectedRowIds.length})',
                      ),
                  ],
                ),
              const SizedBox(height: 8),
              if (ids != null) ...[
                const Text(
                  'Порог не применяется. Проверим отмеченные адреса даже при совпадении 100%.',
                ),
                if (_overLimit)
                  Text(
                    'За один запуск можно проверить до $maxPulseSelectedRows отмеченных строк. Снимите часть отметок и повторите.',
                    style: TextStyle(color: theme.colorScheme.error),
                  )
                else if (_hiddenCount > 0) ...[
                  Text(
                    'Отмечено на текущей странице — ${widget.visibleSelectedRowIds.length}',
                  ),
                  CheckboxListTile(
                    key: const ValueKey('pulse_include_hidden'),
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      'Включить также скрытые отмеченные строки ($_hiddenCount)',
                    ),
                    subtitle: const Text(
                      'Отметки из таблицы, которые сейчас не видны. '
                      'В том числе на других страницах и вне результатов поиска.',
                    ),
                    value: _includeHidden,
                    onChanged: (value) {
                      _includeHidden = value == true;
                      _changed(immediate: true);
                    },
                  ),
                  if (ids.isEmpty)
                    const Text('Сейчас на странице нет отмеченных строк.'),
                ],
              ] else if (_scope == _PulseScope.unresolved) ...[
                const Text(
                  'Проверим спорные и ненайденные адреса на всех страницах реестра. '
                  'Порог сходства, поиск и отметки в таблице не применяются.',
                ),
                if (widget.stats case final stats?)
                  Text(
                    'Спорные — ${stats.disputedRemaining} · Не найдено — ${stats.notFound}',
                  ),
              ] else ...[
                const Text(
                  'Проверить все адреса реестра, у которых сходство с лучшим вариантом ниже порога.',
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    SizedBox(
                      width: 90,
                      child: TextField(
                        key: const ValueKey('pulse_threshold'),
                        controller: _input,
                        onChanged: (_) => _changed(),
                        onTap: () => _input.selection = TextSelection(
                          baseOffset: 0,
                          extentOffset: _input.text.length,
                        ),
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: 'Порог',
                          suffixText: '%',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    Expanded(
                      child: Slider(
                        key: const ValueKey('pulse_threshold_slider'),
                        value: (n ?? 100).toDouble(),
                        min: 1,
                        max: 100,
                        divisions: 99,
                        label: n == null ? null : '$n%',
                        onChanged: (value) {
                          if (n == value.round()) return;
                          _input.text = value.round().toString();
                          _changed();
                        },
                      ),
                    ),
                  ],
                ),
                if (n == null)
                  Text(
                    'Введите целое число от 1 до 100.',
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
              ],
              const SizedBox(height: 8),
              Text(
                _scope != _PulseScope.threshold
                    ? 'Строки без адреса и ручные решения пропускаются.'
                    : 'Если вариантов нет, сходство равно 0%. Строки без адреса и ручные решения пропускаются.',
                style: theme.textTheme.bodySmall,
              ),
              const Divider(height: 24),
              if (_error != null) ...[
                Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
                TextButton.icon(
                  onPressed: _changed,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Повторить расчёт'),
                ),
              ] else if (est != null) ...[
                Text(switch (_scope) {
                  _PulseScope.selected =>
                    'К проверке — ${est.grayZoneTotal} из ${est.selectedCount} отмеченных',
                  _PulseScope.unresolved =>
                    est.grayZoneTotal == 0
                        ? 'Нет новых спорных или ненайденных адресов.'
                        : 'К проверке по всему реестру — ${est.grayZoneTotal}',
                  _PulseScope.threshold =>
                    est.grayZoneTotal == 0
                        ? 'Нет новых адресов со сходством ниже $n%.'
                        : 'Ниже $n% · к проверке ${est.grayZoneTotal}',
                }, style: theme.textTheme.titleMedium),
                if (est.alreadyChecked > 0)
                  Text('Уже проверено ранее — ${est.alreadyChecked}'),
                if (est.cachedCount > 0) Text('Из кэша — ${est.cachedCount}'),
                if (est.localOnlyCount > 0)
                  Text('Только локально — ${est.localOnlyCount}'),
                if (est.estimatedRequests > 0) ...[
                  Text('До ${est.estimatedRequests} запросов к Google'),
                  if (est.estimatedMinutesMax > 0)
                    Text(
                      est.estimatedMinutesMin == est.estimatedMinutesMax
                          ? 'На все адреса примерно ${est.estimatedMinutesMax} мин.'
                          : 'На все адреса примерно ${est.estimatedMinutesMin}–${est.estimatedMinutesMax} мин.',
                    ),
                ] else if (est.grayZoneTotal > 0)
                  const Text('По текущей оценке запросы к Google не нужны'),
                if (est.exceedsLimit) ...[
                  Text(
                    est.maxApiCalls < 2
                        ? 'Для поиска нужны как минимум два запроса. Увеличьте лимит на этот запуск.'
                        : 'Лимит запросов за запуск — ${est.maxApiCalls}. Проверку можно продолжить позже.',
                    style: TextStyle(color: AppTheme.orange(context)),
                  ),
                  if (est.maxApiCalls < 10000)
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      value: _extendLimit,
                      title: Text(
                        'Разрешить до ${est.estimatedRequests.clamp(2, 10000)} запросов только для этого запуска',
                      ),
                      onChanged: (value) =>
                          setState(() => _extendLimit = value == true),
                    ),
                ],
              ] else if (n != null && !_overLimit && ids?.isEmpty != true)
                const LinearProgressIndicator(),
              const SizedBox(height: 12),
              Text(
                'Рекомендации появятся в результатах сверки. Спорные привязки подтверждаете вы.',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 8),
              Text(
                'При запуске вы разрешаете локальной модели Pulse AI проверять дома в режиме ИИ Google через Chromium. '
                'В Google передаются только город, улица и дом. Если город пропущен, берём его из реквизитов организации. '
                'Номера квартир и лицевые счета остаются на сервере.',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        FilledButton(
          key: const ValueKey('pulse_start'),
          onPressed: canStart
              ? () => Navigator.pop<PulseAddressLaunch>(context, (
                  scope: _scope.apiName,
                  threshold: n,
                  rowIds: ids,
                  maxApiCalls: _extendLimit
                      ? est.estimatedRequests.clamp(2, 10000)
                      : est.maxApiCalls,
                ))
              : null,
          child: const Text('Разрешить и проверить'),
        ),
      ],
    );
  }
}

class PulseAddressAdvice extends StatelessWidget {
  const PulseAddressAdvice({
    super.key,
    required this.item,
    this.compact = false,
    this.onAccept,
  });

  final MatcherRowItem item;
  final bool compact;
  final VoidCallback? onAccept;

  @override
  Widget build(BuildContext context) {
    final result = item.pulseResult;
    if (result == null) return const SizedBox.shrink();
    // После выбора адреса исчезает только действие. Результат проверки
    // дома и помещения по-прежнему относится к исходной строке.
    final suggestion = item.pulseSuggestion;
    final theme = Theme.of(context);
    final accent = result.hasError
        ? AppTheme.orange(context)
        : result.browserChecked == false
        ? theme.colorScheme.onSurfaceVariant
        : AppTheme.accent(context);
    final title = switch (suggestion) {
      _ when result.hasError =>
        'Pulse AI не завершил проверку · ${result.statusRu}',
      _ when result.statusRu.isNotEmpty => 'Pulse AI · ${result.statusRu}',
      null => 'Pulse AI',
      (rank: final int rank, address: _, refIndex: _) =>
        'Pulse AI предлагает вариант № $rank',
      _ => 'Pulse AI предлагает адрес из эталона',
    };
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                result.hasError
                    ? Icons.warning_amber_rounded
                    : Icons.auto_awesome_rounded,
                size: 15,
                color: accent,
              ),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    color: accent,
                    fontWeight: FontWeight.w700,
                    fontSize: 12,
                  ),
                ),
              ),
            ],
          ),
          if (suggestion != null) ...[
            if (result.statusRu.isNotEmpty)
              Text(
                suggestion.rank == null
                    ? 'Предложенный адрес'
                    : 'Вариант № ${suggestion.rank}',
                style: theme.textTheme.bodySmall,
              ),
            Text(
              suggestion.address,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ] else if (item.hasManualOverride &&
              result.suggestedAddress.isNotEmpty)
            Text(
              'Ранее Pulse AI предлагал адрес · ${result.suggestedAddress}',
              style: theme.textTheme.bodySmall,
            ),
          _PulseComments(result: result, compact: compact),
          if (suggestion != null && onAccept != null)
            FilledButton.tonal(
              key: ValueKey('pulse_accept_${item.rowIndex}'),
              onPressed: onAccept,
              child: const Text('Принять подсказку'),
            ),
        ],
      ),
    );
  }
}

class _PulseComments extends StatelessWidget {
  const _PulseComments({required this.result, this.compact = false});

  final MatcherPulseResult result;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    final style = compact ? theme.bodySmall : theme.bodyMedium;
    final houseLabel = switch (result.commentSource) {
      'google' => 'Дом (Google)',
      'local' => 'Дом (локально)',
      _ => 'Дом',
    };
    Widget detail(String label, String message) => Padding(
      padding: const EdgeInsets.only(top: 3),
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: '$label · ',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            TextSpan(text: message),
          ],
        ),
        style: style,
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (result.aiComment.isNotEmpty) detail(houseLabel, result.aiComment),
        if (result.unitComment.isNotEmpty)
          detail('Помещение', result.unitComment),
        if ((result.aiComment.isEmpty || result.hasError) &&
            result.reason.isNotEmpty &&
            result.reason != result.aiComment &&
            result.reason != result.unitComment)
          Text(result.reason, style: style),
      ],
    );
  }
}

Future<bool> confirmPulseAddress(
  BuildContext context,
  MatcherRowItem item,
  PulseSuggestion suggestion,
) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Принять подсказку Pulse AI?'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Проверяемая строка № ${item.rowIndex + 1}'),
            SelectableText(
              item.rawAddress,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            const Text('Адрес в эталоне'),
            SelectableText(
              suggestion.address,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            if (item.pulseResult case final result?) ...[
              const SizedBox(height: 8),
              _PulseComments(result: result),
            ],
            const SizedBox(height: 12),
            const Text(
              'Сверьте дом и помещение. Выбор сохранится вручную только для этой строки.',
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        FilledButton(
          key: const ValueKey('pulse_confirm'),
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Сопоставить'),
        ),
      ],
    ),
  );
  return confirmed == true;
}
