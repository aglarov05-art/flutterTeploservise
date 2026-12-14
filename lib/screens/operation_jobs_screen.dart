import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../services/base_api_service.dart';
import '../services/tenant_service.dart';
import '../utils/error_message_mapper.dart';
import '../utils/realtime_screen_mixin.dart';

/// Results are private to the authenticated employee, also after a reconnect.
class OperationJobsScreen extends ConsumerStatefulWidget {
  const OperationJobsScreen({super.key});

  @override
  ConsumerState<OperationJobsScreen> createState() =>
      _OperationJobsScreenState();
}

class _OperationJobsScreenState extends ConsumerState<OperationJobsScreen>
    with RealtimeScreenMixin<OperationJobsScreen> {
  static const _labels = {
    'xls_import': 'Импорт Excel',
    'gis_import': 'Импорт из ГИС ЖКХ',
    'gis_export': 'Выгрузка в ГИС ЖКХ',
    'meter_import': 'Импорт приборов учёта',
    'meter_export': 'Выгрузка приборов учёта',
    'database_import': 'Импорт базы',
    'backup_create': 'Создание резервной копии',
    'backup_restore': 'Восстановление копии',
    'full_dump': 'Выгрузка базы',
    'payment_export': 'Выгрузка платежей',
    'template_upload': 'Загрузка шаблона',
    'receipt_reconcile': 'Сверка чеков',
    'archive': 'Архив',
  };
  static const _status = {
    'running': 'Выполняется',
    'completed': 'Завершено',
    'failed': 'Ошибка',
    'interrupted': 'Прервано',
  };
  static const _metrics = {
    'created': 'Создано',
    'updated': 'Обновлено',
    'skipped': 'Пропущено',
    'deleted': 'Удалено',
    'errors': 'Ошибок',
    'total': 'Всего',
    'count': 'Записей',
    'processed': 'Обработано',
    'matched': 'Сопоставлено',
    'imported': 'Загружено',
    'inserted': 'Добавлено',
    'failed': 'Не удалось',
    'success': 'Успешно',
  };
  int _offset = 0;
  int _total = 0;
  int _generation = 0;
  static const _size = 50;
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _rows = const [];

  @override
  void initState() {
    super.initState();
    _load();
    subscribeRealtime(const {'operation_job'}, readsFromServer: true, onEvents: (_) => _load());
  }

  Future<void> _load({int? offset}) async {
    if (!mounted) return;
    final generation = ++_generation;
    final start = offset ?? _offset;
    try {
      final response = await ref
          .read(dioProvider)
          .get(
            '/operation-jobs/',
            queryParameters: {'offset': start, 'limit': _size},
          );
      if (!mounted || _generation != generation) return;
      final data = response.data as Map;
      final rows = (data['items'] as List).cast<Map<String, dynamic>>();
      final total = data['total'] as int;
      if (start > 0 && rows.isEmpty) {
        await _load(offset: 0);
        return;
      }
      setState(() {
        _total = total;
        _offset = start;
        _rows = rows;
        _loading = false;
        _error = null;
      });
    } catch (error) {
      if (mounted && _generation == generation) {
        setState(() {
          _error = ErrorMessageMapper.map(error);
          _loading = false;
        });
      }
    }
  }

  Widget _row(Map<String, dynamic> item) {
    final time = DateTime.tryParse(
      item['created_at']?.toString() ?? '',
    )?.toLocal();
    final started = time == null
        ? ''
        : DateFormat('dd.MM.yyyy HH:mm:ss').format(time);
    final status = item['status'];
    final total = (item['progress_total'] as num?) ?? 0;
    final done = (item['progress_current'] as num?) ?? 0;
    final running = status == 'running';
    final result = item['result'] as Map? ?? const {};
    return ListTile(
      key: ValueKey(item['id']),
      leading: Icon(
        running
            ? Icons.hourglass_top_rounded
            : status == 'completed'
            ? Icons.check_circle_outline
            : Icons.error_outline,
        color: running || status == 'completed'
            ? null
            : Theme.of(context).colorScheme.error,
      ),
      title: Text(_labels[item['kind']] ?? 'Обработка данных'),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('$started · ${_status[status] ?? 'Неизвестный статус'}'),
          if (running)
            LinearProgressIndicator(
              value: total > 0 ? (done / total).clamp(0, 1) : null,
            ),
          if (total > 1) Text('$done из $total'),
          if (result.isNotEmpty)
            Text(
              result.entries
                  .map((e) => '${_metrics[e.key] ?? e.key} ${e.value}')
                  .join(' · '),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<int?>(currentOrganizationProvider, (before, after) {
      if (before == after) return;
      setState(() {
        _rows = const [];
        _total = 0;
        _loading = true;
        _error = null;
      });
      _load(offset: 0);
    });
    return Scaffold(
      appBar: AppBar(
        title: const Text('Мои задания'),
        actions: [
          IconButton(
            onPressed: _load,
            icon: const Icon(Icons.refresh),
            tooltip: 'Обновить',
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                children: [
                  if (_error != null)
                    ListTile(
                      title: Text(_error!),
                      trailing: TextButton(
                        onPressed: _load,
                        child: const Text('Повторить'),
                      ),
                    ),
                  if (_rows.isEmpty && _error == null)
                    const Padding(
                      padding: EdgeInsets.all(28),
                      child: Text(
                        'Здесь появятся результаты ваших импортов, выгрузок и других длительных операций.',
                      ),
                    ),
                  for (final item in _rows) _row(item),
                  if (_total > _size)
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        IconButton(
                          onPressed: _offset > 0
                              ? () => _load(offset: _offset - _size)
                              : null,
                          icon: const Icon(Icons.chevron_left),
                          tooltip: 'Назад',
                        ),
                        Text(
                          '${_offset + 1}–${_offset + _rows.length} из $_total',
                        ),
                        IconButton(
                          onPressed: _offset + _size < _total
                              ? () => _load(offset: _offset + _size)
                              : null,
                          icon: const Icon(Icons.chevron_right),
                          tooltip: 'Далее',
                        ),
                      ],
                    ),
                ],
              ),
            ),
    );
  }
}
