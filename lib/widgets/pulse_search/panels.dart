part of 'workspace.dart';

class _Panel extends StatefulWidget {
  const _Panel(this.session, this.panel, {this.back});
  final _Session session;
  final SearchPanel panel;
  final Widget? back;
  @override
  State<_Panel> createState() => _PanelState();
}

class _PanelState extends State<_Panel> {
  SearchPanel get panel => widget.panel;
  _Session get session => widget.session;
  PulseSearchService get api => session.api;
  late Future<Map> _data = _load();
  bool _busy = false;

  Future<Map> _load() async {
    if (!panel.visible(session.catalog)) throw const FormatException();
    final data = await api.panel(panel);
    if (panel == SearchPanel.dashboard && data['items'] == null) {
      final saved = await api.panel(SearchPanel.saved);
      return {...data, 'items': saved['items']};
    }
    return data;
  }

  void _reload() => setState(() => _data = _load());

  Future<void> _perform(
    Future<void> Function() action, {
    bool reload = true,
  }) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
      if (mounted && reload) _reload();
    } catch (error) {
      if (mounted) _notice(context, pulseSearchError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete(Map item) async {
    final ok = await _confirm(
      context,
      'Удалить запись?',
      item['name'] as String,
      'Удалить',
    );
    if (!mounted || !ok) return;
    await _perform(() => api.remove(panel, item['id'] as int));
  }

  Future<void> _edit(Map item) async {
    final share =
        session.catalog.allows(PermissionKey.pulseSearchShare) &&
        (item['can_share'] == true || item['shared'] == true);
    final value = await showDialog<({String name, bool shared})>(
      context: context,
      useRootNavigator: false,
      builder: (_) => _SaveDialog(
        share,
        name: item['name'] as String,
        shared: item['shared'] == true,
      ),
    );
    if (value == null || !mounted) return;
    await _perform(
      () => api.update(panel, item['id'] as int, {
        'name': value.name,
        if (share) 'shared': value.shared,
      }),
    );
  }

  Future<void> _clearHistory() async {
    final ok = await _confirm(
      context,
      'Очистить историю?',
      'Все записи вашей истории поиска будут удалены. Избранные запросы сохранятся.',
      'Очистить',
    );
    if (!ok || !mounted) return;
    await _perform(api.clearHistory);
  }

  Future<void> _changeGoogle(bool enabled) async {
    if (enabled) {
      final ok = await _confirm(
        context,
        'Включить передачу исходного вопроса?',
        'Если поиск не распознает вопрос, Google Поиск в режиме ИИ автоматически получит его дословно. Текст может включать адреса, номера счетов и другие личные данные. Настройка действует на сотрудников с отдельным правом передачи.',
        'Включить',
      );
      if (!mounted || !ok) return;
    }
    await _perform(() async {
      await api.put(SearchPanel.settings, {'google_raw': enabled});
      if (!mounted) return;
      _notice(context, 'Настройки поиска сохранены');
      session.reload();
    }, reload: false);
  }

  Future<void> _schedule(SearchPanel target, Map item) async {
    final options = await showDialog<Map<String, dynamic>>(
      context: context,
      useRootNavigator: false,
      builder: (_) => _ScheduleDialog(target == SearchPanel.alerts),
    );
    if (options == null || !mounted) return;
    await _perform(() async {
      await api.add(target, {'saved_id': item['id'], ...options});
      if (mounted) {
        _notice(
          context,
          target == SearchPanel.alerts
              ? 'Условие добавлено'
              : 'Расписание добавлено',
        );
      }
    }, reload: false);
  }

  Future<void> _open(Map item) async {
    final id = item['id'] as int;
    final notification = panel == SearchPanel.notifications;
    if (notification && item['read'] != true) {
      await _perform(() => api.markRead(id), reload: false);
      if (!mounted) return;
    }
    final key = switch (panel) {
      SearchPanel.history => 'history_id',
      SearchPanel.notifications => 'notification_id',
      _ => 'saved_id',
    };
    await session.open(context, {
      key: id,
    }, heading: (notification ? item['title'] : item['name']) as String);
    if (mounted) _reload();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      leading: widget.back,
      title: Text(panel.title),
      actions: [
        IconButton(
          onPressed: _busy ? null : _reload,
          tooltip: 'Обновить',
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: !panel.visible(session.catalog)
        ? const Center(child: Text('Нет доступа к разделу.'))
        : FutureBuilder(
            future: _data,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const Center(child: CircularProgressIndicator());
              }
              final data = snapshot.data;
              if (data == null) return _Failure(snapshot.error, _reload);
              if (panel == SearchPanel.settings) {
                return _settings(data['google_raw'] == true);
              }
              final items = (data['items'] as List).cast<Map>();
              if (panel == SearchPanel.dashboard) {
                return _dashboard(items, List<int>.from(data['ids'] as List));
              }
              return _Body([
                if (_busy) const LinearProgressIndicator(),
                if (panel == SearchPanel.history && items.isNotEmpty)
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: _busy ? null : _clearHistory,
                      icon: const Icon(Icons.delete_sweep_outlined),
                      label: const Text('Очистить историю'),
                    ),
                  ),
                if (panel == SearchPanel.history || panel == SearchPanel.saved)
                  const Text(
                    'Выберите запрос, чтобы выполнить его заново с текущими правами.',
                  ),
                if (panel == SearchPanel.schedules ||
                    panel == SearchPanel.alerts) ...[
                  const Text(
                    'Добавляйте задания из избранных запросов. Время указано по Москве.',
                  ),
                  TextButton.icon(
                    onPressed: () async {
                      await session.openPanel(context, SearchPanel.saved);
                      if (mounted) _reload();
                    },
                    icon: const Icon(Icons.star_outline),
                    label: const Text('Выбрать из избранного'),
                  ),
                ],
                if (items.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 30),
                    child: Center(
                      child: Text(switch (panel) {
                        SearchPanel.notifications => 'Пока нет уведомлений',
                        SearchPanel.saved =>
                          'Добавьте запрос в избранное на экране результата.',
                        _ => 'Пока нет записей',
                      }),
                    ),
                  ),
                for (final item in items) ...[
                  if (panel == SearchPanel.notifications)
                    _notification(item)
                  else if (panel == SearchPanel.alerts ||
                      panel == SearchPanel.schedules)
                    _scheduleItem(item)
                  else
                    _savedOrHistory(item),
                  const Divider(height: 1),
                ],
              ]);
            },
          ),
  );

  Widget _settings(bool raw) => _Body([
    SwitchListTile.adaptive(
      contentPadding: EdgeInsets.zero,
      title: const Text('Передавать исходный вопрос в Google'),
      subtitle: const Text(
        'Для всей организации · только с правом передачи исходного текста',
      ),
      value: raw,
      onChanged: _busy ? null : _changeGoogle,
    ),
    if (_busy) const LinearProgressIndicator(),
    const SizedBox(height: 8),
    const Text(
      'Если Pulse не поймёт вопрос, Google Поиск в режиме ИИ автоматически получит его без маскировки. В тексте могут быть цифры, ФИО, адреса и номера лицевых счетов.',
    ),
    const SizedBox(height: 8),
    const Text(
      'Google помогает переформулировать вопрос. Поиск и расчёты выполняются на сервере организации. Записи из базы и результаты расчётов в Google не передаются.',
    ),
    const SizedBox(height: 8),
    const Text(
      'По умолчанию передача исходного текста выключена. Обработка вопросов после маскировки настраивается отдельно в разделе «Ответы с ИИ».',
    ),
  ]);

  Widget _savedOrHistory(Map item) {
    final saved = panel == SearchPanel.saved;
    final schedule = SearchPanel.schedules.visible(session.catalog);
    final alert = SearchPanel.alerts.visible(session.catalog);
    final edit =
        session.catalog.canSave && (item['can_edit'] ?? item['owned']) == true;
    final delete = !saved || (edit && item['can_delete'] != false);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(item['name'] as String),
      subtitle: item['shared'] == true
          ? const Text('Общий запрос')
          : _dateLabel(item['created_at']),
      onTap: _busy ? null : () => _open(item),
      trailing: saved && (schedule || alert || edit)
          ? PopupMenuButton<String>(
              tooltip: 'Действия с запросом',
              enabled: !_busy,
              itemBuilder: (_) => [
                if (edit)
                  const PopupMenuItem(
                    value: 'edit',
                    child: Text('Изменить запрос'),
                  ),
                if (schedule)
                  const PopupMenuItem(
                    value: 'schedule',
                    child: Text('Запускать по расписанию'),
                  ),
                if (alert)
                  const PopupMenuItem(
                    value: 'alert',
                    child: Text('Уведомлять при изменении'),
                  ),
                if (delete)
                  const PopupMenuItem(value: 'delete', child: Text('Удалить')),
              ],
              onSelected: (action) {
                if (action == 'edit') {
                  _edit(item);
                } else if (action == 'delete') {
                  _delete(item);
                } else {
                  _schedule(
                    action == 'schedule'
                        ? SearchPanel.schedules
                        : SearchPanel.alerts,
                    item,
                  );
                }
              },
            )
          : delete
          ? _removeButton(item)
          : null,
    );
  }

  Widget _removeButton(Map item) => IconButton(
    tooltip: 'Удалить',
    icon: const Icon(Icons.delete_outline),
    onPressed: _busy ? null : () => _delete(item),
  );

  String? _moscowTime(Object? value) {
    if (value is! String) return null;
    final timestamp = DateTime.tryParse(value);
    if (timestamp == null) return null;
    final time = timestamp.isUtc
        ? timestamp.add(const Duration(hours: 3))
        : timestamp;
    return '${DateFormat("dd.MM.yyyy HH:mm").format(time)} МСК';
  }

  Widget? _dateLabel(Object? value) {
    final time = _moscowTime(value);
    return time == null ? null : Text(time);
  }

  Widget _notification(Map item) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        item['read'] == true
            ? Icons.notifications_none
            : Icons.notifications_active,
      ),
      title: Text(item['title'] as String),
      subtitle: _dateLabel(item['created_at']),
      onTap: _busy ? null : () => _open(item),
      trailing: const Icon(Icons.chevron_right),
    );
  }

  Widget _scheduleItem(Map item) {
    final frequency = switch (item['frequency']) {
      'weekly' => 'Каждую неделю · ${_weekdays[(item['weekday'] as int) - 1]}',
      'monthly' => 'Каждый месяц · ${item['day']}-го числа',
      _ => 'Ежедневно',
    };
    final time = [
      item['hour'],
      item['minute'],
    ].map((n) => '$n'.padLeft(2, '0')).join(':');
    final condition = _comparisons[item['comparison']];
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(item['name'] as String),
      subtitle: Text(
        [
          '$frequency · $time МСК',
          if (condition != null) '$condition ${item['threshold']}',
          if (item['enabled'] == false)
            'Отключено'
          else if (_moscowTime(item['next_at']) case final next?)
            'Следующий запуск · $next',
        ].join('\n'),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: item['enabled'] == true ? 'Приостановить' : 'Возобновить',
            icon: Icon(
              item['enabled'] == true
                  ? Icons.pause_circle_outline
                  : Icons.play_circle_outline,
            ),
            onPressed: _busy
                ? null
                : () => _perform(
                    () => api.update(panel, item['id'] as int, {
                      'enabled': item['enabled'] != true,
                    }),
                  ),
          ),
          _removeButton(item),
        ],
      ),
    );
  }

  Widget _dashboard(List<Map> items, List<int> ids) {
    final byId = {for (final item in items) item['id']: item};
    final available = ids.where(byId.containsKey).toList();
    return _Body([
      const Text(
        'Показатели рассчитываются заново при открытии и обновлении панели.',
      ),
      if (_busy) const LinearProgressIndicator(),
      if (items.isEmpty)
        const Text('Добавьте запрос в избранное на экране результата.'),
      if (items.isNotEmpty)
        ExpansionTile(
          initiallyExpanded: available.isEmpty,
          title: const Text('Выбрать показатели'),
          subtitle: Text('Выбрано ${available.length} из 12'),
          tilePadding: EdgeInsets.zero,
          children: [
            for (final item in items)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(item['name'] as String),
                value: available.contains(item['id']),
                onChanged:
                    _busy ||
                        (!available.contains(item['id']) &&
                            available.length >= 12)
                    ? null
                    : (checked) {
                        final id = item['id'] as int;
                        final next = List<int>.from(available);
                        if (checked == true) {
                          next.add(id);
                        } else {
                          next.remove(id);
                        }
                        _perform(
                          () => api.put(SearchPanel.dashboard, {'ids': next}),
                        );
                      },
              ),
          ],
        ),
      for (final id in available)
        _Metric(key: ValueKey((_data, id)), session: session, item: byId[id]!),
    ]);
  }
}

class _Metric extends StatefulWidget {
  const _Metric({
    required super.key,
    required this.session,
    required this.item,
  });
  final _Session session;
  final Map item;
  @override
  State<_Metric> createState() => _MetricState();
}

class _MetricState extends State<_Metric> {
  late final _request = {'saved_id': widget.item['id']};
  late Future<PulseSearchResult> _future = widget.session.api.run(_request);
  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.item['name'] as String,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 10),
          FutureBuilder(
            future: _future,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const LinearProgressIndicator();
              }
              final result = snapshot.data;
              if (result == null) {
                return _Failure(
                  snapshot.error,
                  () => setState(
                    () => _future = widget.session.api.run(_request),
                  ),
                );
              }
              final query = result.query;
              if (query != null && result.aggregate!.hasData) {
                if (query.kind == PulseQueryKind.scalar) {
                  return QueryNumberCard(query);
                }
                final chart = [
                  query.view,
                  PulseQueryView.bar,
                  PulseQueryView.line,
                ].where((view) => QueryChart.supports(query, view)).firstOrNull;
                if (chart != null) return QueryChart(query, chart);
              }
              return Text(result.answer);
            },
          ),
          TextButton(
            onPressed: () => widget.session.open(
              context,
              _request,
              heading: widget.item['name'] as String,
            ),
            child: const Text('Открыть результат'),
          ),
        ],
      ),
    ),
  );
}

const _weekdays = ['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс'];
const _comparisons = {
  'gt': 'Больше',
  'lt': 'Меньше',
  'increase_pct': 'Рост, %',
  'decrease_pct': 'Снижение, %',
};

class _ScheduleDialog extends StatefulWidget {
  const _ScheduleDialog(this.alert);
  final bool alert;
  @override
  State<_ScheduleDialog> createState() => _ScheduleDialogState();
}

class _ScheduleDialogState extends State<_ScheduleDialog> {
  String _frequency = 'daily';
  int _weekday = 1, _day = 1;
  TimeOfDay _time = const TimeOfDay(hour: 9, minute: 0);
  String _comparison = 'gt';
  num? _threshold;
  bool get _percentage => _comparison.endsWith('_pct');
  bool get _invalidThreshold =>
      _threshold == null ||
      !_threshold!.isFinite ||
      _threshold!.abs() > 1e15 ||
      (_percentage && _threshold! < 0);

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(widget.alert ? 'Условие уведомления' : 'Расписание'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButtonFormField<String>(
          initialValue: _frequency,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Повторять'),
          items: const [
            DropdownMenuItem(value: 'daily', child: Text('Каждый день')),
            DropdownMenuItem(value: 'weekly', child: Text('Каждую неделю')),
            DropdownMenuItem(value: 'monthly', child: Text('Каждый месяц')),
          ],
          onChanged: (v) => setState(() => _frequency = v!),
        ),
        if (_frequency == 'weekly')
          DropdownButtonFormField<int>(
            initialValue: _weekday,
            decoration: const InputDecoration(labelText: 'День недели'),
            items: [
              for (final (i, day) in _weekdays.indexed)
                DropdownMenuItem(value: i + 1, child: Text(day)),
            ],
            onChanged: (v) => setState(() => _weekday = v!),
          ),
        if (_frequency == 'monthly')
          DropdownButtonFormField<int>(
            initialValue: _day,
            decoration: const InputDecoration(labelText: 'День месяца'),
            items: [
              for (int day = 1; day <= 28; day++)
                DropdownMenuItem(value: day, child: Text('$day')),
            ],
            onChanged: (v) => setState(() => _day = v!),
          ),
        TextButton.icon(
          onPressed: () async {
            final value = await showTimePicker(
              context: context,
              initialTime: _time,
              useRootNavigator: false,
            );
            if (value != null && mounted) setState(() => _time = value);
          },
          icon: const Icon(Icons.access_time),
          label: Text(
            '${_time.hour.toString().padLeft(2, '0')}:${_time.minute.toString().padLeft(2, '0')} МСК',
          ),
        ),
        if (widget.alert) ...[
          const SizedBox(height: 8),
          DropdownButtonFormField<String>(
            initialValue: _comparison,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Условие'),
            items: [
              for (final item in _comparisons.entries)
                DropdownMenuItem(value: item.key, child: Text(item.value)),
            ],
            onChanged: (v) => setState(() => _comparison = v!),
          ),
          const SizedBox(height: 16),
          TextField(
            keyboardType: const TextInputType.numberWithOptions(
              signed: true,
              decimal: true,
            ),
            decoration: InputDecoration(
              labelText: _percentage ? 'Порог, %' : 'Порог',
              helperText: _percentage
                  ? 'Сравнение с предыдущим запуском. Порог от 0 %.'
                  : 'Укажите один показатель или число записей.',
              helperMaxLines: 3,
            ),
            onChanged: (v) => setState(
              () => _threshold = num.tryParse(v.trim().replaceAll(',', '.')),
            ),
          ),
        ],
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed: widget.alert && _invalidThreshold
            ? null
            : () => Navigator.pop(context, <String, dynamic>{
                'frequency': _frequency,
                'hour': _time.hour,
                'minute': _time.minute,
                'weekday': _weekday,
                'day': _day,
                if (widget.alert) ...{
                  'comparison': _comparison,
                  'threshold': _threshold,
                },
              }),
        child: const Text('Сохранить'),
      ),
    ],
  );
}
