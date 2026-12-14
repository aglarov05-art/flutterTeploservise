import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/gis_details_models.dart';
import '../services/base_api_service.dart';
import '../utils/app_theme.dart';
import '../utils/realtime_screen_mixin.dart';
import '../widgets/ios_ui.dart';

/// Распределение помещений дома по подъездам.
///
/// Подъезд помещения — колонка C листа «Жилые помещения» шаблона импорта
/// сведений о МКД. Портал связывает помещение с листом «Подъезды»
/// ДОСЛОВНО по номеру, а пустой подъезд понимает как помещение с
/// отдельным входом.
///
/// Руками в доме на сотню квартир это не заполнить, поэтому экран
/// работает диапазонами номеров: кв. 1-40 — первый подъезд, 41-80 —
/// второй. Так подъезды и устроены в жизни.
class EntranceAssignmentScreen extends ConsumerStatefulWidget {
  final int locationId;
  final String houseName;

  /// Подъезды дома — из них собираются строки по умолчанию.
  final List<Entrance> entrances;

  const EntranceAssignmentScreen({
    super.key,
    required this.locationId,
    required this.houseName,
    required this.entrances,
  });

  @override
  ConsumerState<EntranceAssignmentScreen> createState() =>
      _EntranceAssignmentScreenState();
}

/// Строка распределения: подъезд и диапазон номеров помещений.
class _Row {
  final TextEditingController entrance;
  final TextEditingController from;
  final TextEditingController to;

  _Row(String entranceNumber, {String from = '', String to = ''})
      : entrance = TextEditingController(text: entranceNumber),
        from = TextEditingController(text: from),
        to = TextEditingController(text: to);

  void dispose() {
    entrance.dispose();
    from.dispose();
    to.dispose();
  }
}

class _EntranceAssignmentScreenState
    extends ConsumerState<EntranceAssignmentScreen>
    with RealtimeScreenMixin<EntranceAssignmentScreen> {
  late List<_Row> _rows;

  /// Квартир в доме — для кнопки «Разбить поровну».
  ///
  /// Заполняется САМО по размещённым помещениям: вводить число руками
  /// бессмысленно, приложение знает его точнее — это количество жилых
  /// лицевых счетов дома.
  final _total = TextEditingController();

  /// Сколько помещений посчитал сервер; null — ещё не ответил.
  int? _placedCount;

  bool _overwrite = false;
  bool _busy = false;
  String? _error;
  Map<String, dynamic>? _result;

  /// Предпросмотр это или уже сохранение — итог показывается по-разному.
  bool _resultIsPreview = true;

  /// Чем считали в последний раз: автоматически или по диапазонам.
  /// От этого зависит, что повторять кнопкой «с перезаписью».
  bool _lastWasAuto = false;

  @override
  void initState() {
    super.initState();
    final numbers = widget.entrances
        .map((e) => e.number.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    _rows = (numbers.isEmpty ? <String>['1'] : numbers)
        .map((n) => _Row(n))
        .toList();
    _loadPlaced();
    subscribeRealtime(
      const {'account', 'gis_entrance'},
      where: (e) => e.isBulkReload || e.locationId == widget.locationId,
      readsFromServer: true,
      onEvents: (_) => _loadPlaced(),
    );
  }

  /// Количество размещённых помещений — с сервера.
  ///
  /// Ошибку глушим: без числа поле просто остаётся пустым и его можно
  /// заполнить руками.
  Future<void> _loadPlaced() async {
    try {
      final response = await ref
          .read(dioProvider)
          .get('/locations/${widget.locationId}/computed-stats');
      final data = (response.data as Map).cast<String, dynamic>();
      final count = (data['living_count'] as num?)?.toInt() ?? 0;
      if (!mounted || count <= 0) return;
      setState(() {
        _placedCount = count;
        if (_total.text.trim().isEmpty) _total.text = count.toString();
      });
    } catch (_) {
      // число впишут руками
    }
  }

  @override
  void dispose() {
    for (final row in _rows) {
      row.dispose();
    }
    _total.dispose();
    super.dispose();
  }

  /// Раскидывает квартиры по подъездам поровну.
  ///
  /// Остаток отдаём первым подъездам: в доме с 45 квартирами и двумя
  /// подъездами это 1-23 и 24-45, а не 1-22 и 23-44 с потерянной
  /// квартирой.
  void _splitEvenly() {
    final total = int.tryParse(_total.text.trim()) ?? 0;
    if (total <= 0 || _rows.isEmpty) {
      setState(() => _error = 'Укажите, сколько в доме квартир');
      return;
    }
    final base = total ~/ _rows.length;
    var extra = total % _rows.length;
    var start = 1;
    for (final row in _rows) {
      var size = base;
      if (extra > 0) {
        size += 1;
        extra -= 1;
      }
      if (size <= 0) {
        row.from.text = '';
        row.to.text = '';
        continue;
      }
      row.from.text = '$start';
      row.to.text = '${start + size - 1}';
      start += size;
    }
    setState(() => _error = null);
  }

  /// Автоматическое распределение — решает сервер.
  ///
  /// Оператор часто не знает, какие квартиры в каком подъезде: в
  /// документах этого нет. Зато известно число подъездов и список
  /// помещений — приложение раскидывает их подряд и поровну, как они и
  /// пронумерованы в доме.
  Future<void> _auto({required bool dryRun}) async {
    setState(() {
      _busy = true;
      _error = null;
      _result = null;
    });
    try {
      final response = await ref.read(dioProvider).post(
            '/accounts/assign-entrances',
            data: {
              'location_id': widget.locationId,
              'auto': true,
              'overwrite': _overwrite,
              'dry_run': dryRun,
            },
            options: Options(receiveTimeout: const Duration(minutes: 5)),
          );
      setState(() {
        _result = (response.data as Map).cast<String, dynamic>();
        _resultIsPreview = dryRun;
        _lastWasAuto = true;
      });
    } catch (e) {
      setState(() => _error = _message(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  List<Map<String, dynamic>> _groups() {
    final groups = <Map<String, dynamic>>[];
    for (final row in _rows) {
      final entrance = row.entrance.text.trim();
      final from = int.tryParse(row.from.text.trim());
      final to = int.tryParse(row.to.text.trim());
      if (entrance.isEmpty || from == null || to == null) continue;
      groups.add({
        'entrance': entrance,
        'range_from': from,
        'range_to': to,
      });
    }
    return groups;
  }

  Future<void> _send({required bool dryRun}) async {
    final groups = _groups();
    if (groups.isEmpty) {
      setState(() => _error = 'Заполните подъезд и диапазон хотя бы в '
          'одной строке');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _result = null;
    });
    try {
      final response = await ref.read(dioProvider).post(
            '/accounts/assign-entrances',
            data: {
              'location_id': widget.locationId,
              'groups': groups,
              'overwrite': _overwrite,
              'dry_run': dryRun,
            },
            options: Options(receiveTimeout: const Duration(minutes: 5)),
          );
      setState(() {
        _result = (response.data as Map).cast<String, dynamic>();
        _resultIsPreview = dryRun;
        _lastWasAuto = false;
      });
    } catch (e) {
      setState(() => _error = _message(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _message(Object error) {
    if (error is DioException) {
      final data = error.response?.data;
      if (data is Map && data['detail'] != null) {
        final detail = data['detail'];
        if (detail is List) {
          return detail
              .map((e) => e is Map ? '${e['msg'] ?? e}' : '$e')
              .join('; ');
        }
        return '$detail';
      }
      return error.message ?? 'Ошибка сети';
    }
    return '$error';
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        title: const Text('Квартиры по подъездам'),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(20),
          child: Padding(
            padding: const EdgeInsets.only(bottom: 6, left: 16, right: 16),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                widget.houseName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  color: cs.onSurface.withAlpha(140),
                ),
              ),
            ),
          ),
        ),
      ),
      body: Center(
        child: IosAdaptiveBody(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
            children: [
              Text(
                'Подъезд проставляется лицевым счетам по номеру помещения. '
                'В выгрузке это колонка C листа «Жилые помещения» шаблона '
                'сведений о МКД: по ней портал связывает квартиру с '
                'подъездом.',
                style: TextStyle(fontSize: 12.5, color: cs.onSurface.withAlpha(155), height: 1.35),
              ),
              const SizedBox(height: 16),

              // Главная кнопка: ничего заполнять не нужно, приложение само
              // считает подъезды и помещения.
              IosGlassCard(
                tintColor: accent,
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        IosSquircleIcon(
                          icon: Icons.auto_awesome_rounded,
                          color: accent,
                          size: 32,
                        ),
                        const SizedBox(width: 12),
                        const Expanded(
                          child: Text(
                            'Не знаете, какие квартиры в каком подъезде?',
                            style: TextStyle(
                                fontSize: 14.5, fontWeight: FontWeight.w700),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Приложение возьмёт подъезды дома (или их количество из '
                      'карточки) и раскинет помещения подряд и поровну — так '
                      'они и пронумерованы в доме. Нежилые помещения не '
                      'трогает: у них своя нумерация.',
                      style: TextStyle(
                          fontSize: 12, color: cs.onSurface.withAlpha(170), height: 1.35),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: _busy ? null : () => _auto(dryRun: true),
                            child: const Text('Посчитать'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: FilledButton(
                            onPressed: _busy ? null : () => _auto(dryRun: false),
                            child: const Text('Распределить'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              const IosSectionHeader('Или задайте диапазоны вручную',
                  padding: EdgeInsets.fromLTRB(4, 0, 4, 8)),

              IosGlassCard(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _total,
                            keyboardType: TextInputType.number,
                            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                            decoration: InputDecoration(
                              labelText: 'Всего квартир в доме',
                              helperText: _placedCount == null
                                  ? null
                                  : 'размещено помещений: $_placedCount',
                              helperMaxLines: 2,
                              isDense: true,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        OutlinedButton(
                          onPressed: _busy ? null : _splitEvenly,
                          child: const Text('Разбить поровну'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    for (var i = 0; i < _rows.length; i++) _rowEditor(i),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: _busy
                            ? null
                            : () => setState(() => _rows.add(_Row(''))),
                        icon: const Icon(Icons.add_rounded, size: 18),
                        label: const Text('Ещё подъезд'),
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 12),
              IosGlassCard(
                child: SwitchListTile.adaptive(
                  value: _overwrite,
                  onChanged: _busy
                      ? null
                      : (v) => setState(() => _overwrite = v),
                  title: const Text('Перезаписывать заполненный подъезд',
                      style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w500)),
                  subtitle: Text(
                    'По умолчанию счёт с уже указанным подъездом не трогаем: '
                    'его могли поправить вручную.',
                    style: TextStyle(fontSize: 12, color: cs.onSurface.withAlpha(145)),
                  ),
                ),
              ),

              if (_error != null) ...[
                const SizedBox(height: 12),
                IosGlassCard(
                  tintColor: AppTheme.red(context),
                  padding: const EdgeInsets.all(14),
                  child: Text(_error!,
                      style: TextStyle(fontSize: 13, color: AppTheme.red(context))),
                ),
              ],

              if (_result != null) ...[
                const SizedBox(height: 16),
                _resultCard(cs),
              ],

              const SizedBox(height: 20),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _busy ? null : () => _send(dryRun: true),
                      child: const Text('Проверить'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton(
                      onPressed: _busy ? null : () => _send(dryRun: false),
                      child: Text(_busy ? 'Подождите…' : 'Проставить'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _rowEditor(int index) {
    final row = _rows[index];
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SizedBox(
            width: 92,
            child: TextField(
              controller: row.entrance,
              decoration: const InputDecoration(
                labelText: 'Подъезд',
                isDense: true,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: row.from,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: const InputDecoration(
                labelText: 'с кв.',
                isDense: true,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: row.to,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: const InputDecoration(
                labelText: 'по кв.',
                isDense: true,
              ),
            ),
          ),
          IconButton(
            tooltip: 'Убрать строку',
            onPressed: _busy || _rows.length == 1
                ? null
                : () => setState(() {
                      _rows.removeAt(index).dispose();
                    }),
            icon: const Icon(Icons.close_rounded, size: 18),
          ),
        ],
      ),
    );
  }

  Widget _resultCard(ColorScheme cs) {
    final result = _result!;
    final byEntrance = (result['by_entrance'] as List?) ?? const [];
    final warnings = (result['warnings'] as List?) ?? const [];
    final updated = result['updated'] ?? 0;
    final kept = result['kept'] ?? 0;
    final without = result['without_entrance'] ?? 0;
    final blocked = (result['blocked_by_filled'] as num?)?.toInt() ?? 0;
    final same = (result['already_same'] as num?)?.toInt() ?? 0;

    return IosGlassCard(
      tintColor: AppTheme.accent(context),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _resultIsPreview ? 'Предпросмотр — ничего не сохранено' : 'Готово',
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          Text(
            _resultIsPreview
                ? 'Подъезд будет проставлен: $updated. Оставлено как есть: '
                    '$kept. Останутся без подъезда: $without.'
                : 'Подъезд проставлен: $updated. Оставлено как есть: $kept. '
                    'Без подъезда: $without.',
            style: TextStyle(fontSize: 12.5, color: cs.onSurface.withAlpha(185)),
          ),
          // ПОЧЕМУ НИЧЕГО НЕ ИЗМЕНИЛОСЬ — сразу под числами.
          //
          // «Проставлено 0, оставлено 165» выглядит поломкой, хотя
          // причина обычная: подъезд уже стоит, а перезапись выключена.
          // Здесь же и кнопка, которая повторяет расчёт с перезаписью —
          // иначе оператору надо догадаться вернуться к галочке.
          if (blocked > 0) ...[
            const SizedBox(height: 8),
            Text(
              'У $blocked помещений подъезд уже заполнен другим значением, '
              'а перезапись выключена.',
              style: TextStyle(fontSize: 12, color: AppTheme.orange(context)),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 32),
                ),
                onPressed: _busy
                    ? null
                    : () {
                        setState(() => _overwrite = true);
                        _lastWasAuto
                            ? _auto(dryRun: _resultIsPreview)
                            : _send(dryRun: _resultIsPreview);
                      },
                icon: const Icon(Icons.autorenew, size: 16),
                label: const Text('Повторить с перезаписью',
                    style: TextStyle(fontSize: 12)),
              ),
            ),
          ] else if (same > 0 && updated == 0) ...[
            const SizedBox(height: 6),
            Text(
              'У всех $same помещений подъезд уже совпадает с расчётом — '
              'менять нечего.',
              style: TextStyle(
                  fontSize: 12, color: cs.onSurface.withAlpha(165)),
            ),
          ],
          if (byEntrance.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final item in byEntrance)
                  Chip(
                    visualDensity: VisualDensity.compact,
                    label: Text(
                      'подъезд ${item['entrance']}: ${item['count']}',
                      style: const TextStyle(fontSize: 11.5),
                    ),
                  ),
              ],
            ),
          ],
          if (warnings.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text('Замечания (${warnings.length})',
                style: const TextStyle(
                    fontSize: 12.5, fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            for (final w in warnings.take(20))
              Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: Text('• $w',
                    style: TextStyle(
                        fontSize: 11.5, color: cs.onSurface.withAlpha(170))),
              ),
          ],
        ],
      ),
    );
  }
}
