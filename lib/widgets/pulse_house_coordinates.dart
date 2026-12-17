import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import '../models/ai_analytics.dart';
import '../services/incident_ai_reply_service.dart';
import '../services/tenant_service.dart';
import '../services/user_cache_service.dart';
import '../utils/app_theme.dart';
import 'ios_ui.dart';

enum _Action { status, start, cancel }

/// Поиск выполняет сервер. При открытии, в том числе после потери связи,
/// запрашиваем состояние задачи без повторного запуска.
class PulseHouseCoordinates extends StatefulWidget {
  const PulseHouseCoordinates({super.key, required this.api});

  final IncidentAiReplyService api;

  @override
  State<PulseHouseCoordinates> createState() => _PulseHouseCoordinatesState();
}

class _PulseHouseCoordinatesState extends State<PulseHouseCoordinates> {
  final _session = TenantService.sessionGeneration;
  final _city = TextEditingController();
  String _defaultCity = '';
  bool _overwrite = false;
  bool _loaded = false;
  String? _error;
  Timer? _timer;
  CancelToken? _request;
  HouseCoordinatesJob? _job;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _request?.cancel();
    _city.dispose();
    super.dispose();
  }

  bool _active() {
    if (!mounted) return false;
    if (_session == TenantService.sessionGeneration) return true;
    setState(() {
      _job = null;
      _city.clear();
      _error = 'Откройте каталог заново.';
    });
    return false;
  }

  Future<void> _load([_Action action = _Action.status]) async {
    if (_request != null || !_active()) return;
    _timer?.cancel();
    final token = CancelToken();
    setState(() => _request = token);
    final api = widget.api;
    try {
      HouseCoordinatesJob? job;
      if (action == _Action.start) {
        try {
          job = await api.startHouseCoordinates(
            token,
            city: _city.text.trim(),
            overwrite: _overwrite,
          );
        } on DioException catch (error) {
          if (error.response?.statusCode != 409 || !_active()) rethrow;
          // Пока были открыты настройки, поиск мог начать другой сотрудник.
          job = (await api.houseCoordinates(token)).job;
        }
      } else if (action == _Action.cancel) {
        job = await api.cancelHouseCoordinates(token, _job!);
      } else {
        final status = await api.houseCoordinates(token);
        if (!_active()) return;
        if (!_loaded) _city.text = status.defaultCity;
        _defaultCity = status.defaultCity;
        job = status.job;
      }
      if (!_active()) return;
      setState(() {
        _loaded = true;
        _job = job;
        _error = null;
        _overwrite = false;
      });
      if (job?.running == true) {
        _timer = Timer(const Duration(seconds: 4), _load);
      }
    } catch (error) {
      if (!_active()) return;
      // После неясного результата POST разрешаем только проверку статуса.
      setState(() {
        _job = null;
        _error = IncidentAiReplyService.errorMessage(error);
      });
    } finally {
      if (mounted) setState(() => _request = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final busy = _request != null;
    final job = _job;
    final theme = Theme.of(context);
    final user = UserCacheService.current;
    final organization =
        user?.organizationId == TenantService.currentOrganizationId
        ? user?.organizationName?.trim()
        : null;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 660),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                organization == null || organization.isEmpty
                    ? 'Дома текущей организации'
                    : organization,
                style: theme.textTheme.titleLarge,
              ),
              const SizedBox(height: 16),
              if (_error case final error?) ...[
                Text(error, style: TextStyle(color: theme.colorScheme.error)),
                if (_session == TenantService.sessionGeneration)
                  OutlinedButton.icon(
                    onPressed: busy ? null : _load,
                    icon: const Icon(Icons.refresh),
                    label: const Text('Обновить статус'),
                  ),
              ] else if (!_loaded)
                const LinearProgressIndicator()
              else ...[
                if (job != null) ...[
                  _Progress(job: job),
                  const SizedBox(height: 18),
                ],
                if (job?.running == true) ...[
                  const Text(
                    'Можно закрыть экран. Поиск продолжится на сервере. '
                    'При остановке уже сохранённые координаты останутся в карточках.',
                  ),
                  const SizedBox(height: 14),
                  OutlinedButton.icon(
                    onPressed: busy ? null : () => _load(_Action.cancel),
                    icon: const Icon(Icons.stop_circle_outlined),
                    label: const Text('Остановить поиск'),
                  ),
                ] else ...[
                  Text(
                    job == null ? 'Поиск координат' : 'Новый поиск',
                    style: theme.textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Поиск охватывает дома организации, включая снятые с баланса. '
                    'Pulse AI передаст во внешний сервис только адреса домов. '
                    'Сначала попросит найти дом на карте 2ГИС, затем проверит точку отдельным запросом. '
                    'Прямого подключения к API 2ГИС нет.\n\n'
                    'Если адрес записан по-разному, Pulse AI дополнительно проверит, один ли это дом. '
                    'При сомнениях координаты не изменятся.\n\n'
                    'Если оба ответа подтверждают адрес и точки расходятся не более чем на 30 м, '
                    'Pulse сразу запишет широту и долготу в карточку. ИИ может ошибаться.',
                  ),
                  const SizedBox(height: 20),
                  TextField(
                    controller: _city,
                    enabled: !busy,
                    maxLength: 100,
                    textCapitalization: TextCapitalization.words,
                    decoration: InputDecoration(
                      border: const OutlineInputBorder(),
                      labelText: 'Город для коротких адресов',
                      hintText: 'Например, Махачкала',
                      helperText: _defaultCity.isEmpty
                          ? 'Если город не указан ни здесь, ни в адресе, Pulse пропустит дом.'
                          : 'Без города в этом поле используем город из реквизитов ($_defaultCity). Город из карточки имеет приоритет.',
                      helperMaxLines: 5,
                    ),
                  ),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Заменить имеющиеся координаты'),
                    subtitle: Text(
                      _overwrite
                          ? 'Pulse заменит даже точки, установленные вручную.'
                          : 'Только дома без координат. Пару нулей, недопустимые значения и стандартную точку импорта ГИС считаем пустыми.',
                      style: _overwrite
                          ? TextStyle(color: theme.colorScheme.error)
                          : null,
                    ),
                    value: _overwrite,
                    onChanged: busy
                        ? null
                        : (value) => setState(() => _overwrite = value),
                  ),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed: busy ? null : () => _load(_Action.start),
                    style: _overwrite
                        ? FilledButton.styleFrom(
                            backgroundColor: theme.colorScheme.error,
                            foregroundColor: theme.colorScheme.onError,
                          )
                        : null,
                    icon: const Icon(Icons.pin_drop_outlined),
                    label: Text(
                      _overwrite
                          ? 'Обновить координаты всех домов'
                          : 'Найти и записать координаты',
                    ),
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _Progress extends StatelessWidget {
  const _Progress({required this.job});

  final HouseCoordinatesJob job;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final unit = job.total % 10 == 1 && job.total % 100 != 11
        ? 'дома'
        : 'домов';
    return IosGlassCard(
      tintColor: AppTheme.accent(context),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(switch (job.status) {
            HouseCoordinatesStatus.running => 'Идёт поиск',
            HouseCoordinatesStatus.completed => 'Поиск завершён',
            HouseCoordinatesStatus.cancelled => 'Поиск остановлен',
            HouseCoordinatesStatus.failed => 'Не удалось завершить поиск',
          }, style: text.titleMedium),
          Text(
            [
              if (job.city.isNotEmpty) job.city,
              job.overwrite ? 'Все дома' : 'Дома без координат',
            ].join(' · '),
            style: text.bodySmall,
          ),
          const SizedBox(height: 12),
          Text('Обработано ${job.processed} из ${job.total} $unit'),
          if (job.total > 0) ...[
            const SizedBox(height: 8),
            LinearProgressIndicator(value: job.processed / job.total),
          ],
          const SizedBox(height: 8),
          Text(
            'Записано ${job.saved} · Пропущено ${job.skipped} · Ошибок ${job.errors}',
          ),
          if (job.lastSaved case final house?) ...[
            const Divider(height: 24),
            Text('Последний обновлённый дом', style: text.titleSmall),
            const SizedBox(height: 4),
            SelectableText(
              '${house.name}\n'
              'Широта ${house.latitude.toStringAsFixed(6)}\n'
              'Долгота ${house.longitude.toStringAsFixed(6)}',
            ),
          ],
          if (job.message case final message? when message.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(message),
            ),
          if (job.issues.isNotEmpty)
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('Последние проблемы'),
              subtitle: const Text('До 10 адресов'),
              children: [
                for (final issue in job.issues)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(issue.name),
                    subtitle: Text(issue.reason),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}
