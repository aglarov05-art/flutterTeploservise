import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb, mapEquals;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../database/offline_identity.dart';
import '../../models/location_models.dart' show HouseBuildingKind;
import '../../models/permission_key.dart';
import '../../providers/connectivity_provider.dart';
import '../../services/incident_ai_reply_service.dart';
import '../../services/permission_service.dart';
import '../../services/pulse_query_export.dart';
import '../../services/tenant_service.dart';
import '../../utils/web_download.dart';

class HouseExportScreen extends ConsumerStatefulWidget {
  const HouseExportScreen({super.key});
  static const title = 'Выгрузка домов в Excel';

  @override
  ConsumerState<HouseExportScreen> createState() => _HouseExportScreenState();
}

class _HouseExportScreenState extends ConsumerState<HouseExportScreen> {
  static const _kinds = {
    HouseBuildingKind.mkd: 'МКД',
    HouseBuildingKind.privateHouse: 'ИЖС',
    HouseBuildingKind.block: 'Дома блокированной застройки',
    HouseBuildingKind.unknown: 'Без типа',
  };
  final _selected = _kinds.keys.toSet();
  final _session = TenantService.sessionGeneration;
  CancelToken? _request;
  bool _expired = false;
  bool _saving = false;
  int? _percent;
  String? _message;

  bool _allowed(PermissionSnapshot rights) =>
      rights.isLoaded &&
      rights.hasPermission(PermissionKey.dataExport) &&
      rights.hasPermission(PermissionKey.savedLocationRead);

  @override
  void initState() {
    super.initState();
    ref.listenManual(tenantSessionProvider, (_, _) => _expire());
    ref.listenManual(currentOrganizationProvider, (_, _) => _expire());
    ref.listenManual(offlineIdentityProvider, (_, _) => _expire());
    ref.listenManual(incidentAiReplyServiceProvider, (_, _) => _expire());
    ref.listenManual(permissionStateProvider, (previous, next) {
      if (!_allowed(next) ||
          previous?.version != next.version ||
          !mapEquals(previous?.permissions, next.permissions)) {
        _expire();
      }
    });
  }

  void _expire() {
    if (!mounted || _expired) return;
    _request?.cancel();
    setState(() {
      _request = null;
      _selected.clear();
      _expired = true;
      _message = null;
    });
  }

  @override
  void dispose() {
    _request?.cancel();
    super.dispose();
  }

  void _cancel() {
    _request?.cancel();
    setState(() => _request = null);
  }

  bool _active(CancelToken token) =>
      mounted &&
      !token.isCancelled &&
      _request == token &&
      !_expired &&
      _session == TenantService.sessionGeneration &&
      _allowed(ref.read(permissionStateProvider)) &&
      ModalRoute.isCurrentOf(context) == true;

  Future<void> _export() async {
    if (_request != null ||
        _selected.isEmpty ||
        ref.read(isOfflineProvider) ||
        ref.read(currentOrganizationProvider) == null) {
      return;
    }
    final token = CancelToken();
    setState(() {
      _request = token;
      _percent = null;
      _message = null;
    });
    try {
      if (!_active(token)) return;
      final data = await ref
          .read(incidentAiReplyServiceProvider)
          .exportHouses(
            _selected,
            token,
            onProgress: (sent, total) {
              if (total <= 0 || !_active(token)) return;
              final progress = (sent * 100 ~/ total).clamp(0, 100);
              if (_percent != progress) setState(() => _percent = progress);
            },
          );
      if (!_active(token)) return;
      setState(() => _saving = true);
      final date = DateTime.now().toIso8601String().substring(0, 10);
      final name = 'Дома_$date.xlsx';
      if (kIsWeb) {
        await triggerWebDownload(data, name, mimeType: QueryFile.xlsx.mimeType);
        if (_active(token)) _message = 'Файл передан браузеру.';
      } else {
        final saved = await FilePicker.saveFile(
          dialogTitle: 'Сохранить список домов',
          fileName: name,
          type: FileType.custom,
          allowedExtensions: const ['xlsx'],
          bytes: data,
        );
        if (_active(token) && saved != null) _message = 'Файл сохранён.';
      }
    } on DioException catch (error) {
      if (!_active(token)) return;
      final status = error.response?.statusCode;
      if (status == 401 || status == 403) return _expire();
      _message = switch (status) {
        422 => 'Нет доступных домов выбранных категорий.',
        429 => 'Слишком много запросов. Повторите позже.',
        404 => 'Сервер пока не поддерживает эту выгрузку.',
        _ => 'Не удалось получить файл. Проверьте соединение и повторите.',
      };
    } catch (_) {
      if (_active(token)) {
        _message = _saving
            ? 'Не удалось сохранить файл.'
            : 'Сервер не вернул файл Excel.';
      }
    } finally {
      if (mounted && _request == token) {
        setState(() {
          _request = null;
          _saving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final offline = ref.watch(isOfflineProvider);
    final noOrganization = ref.watch(currentOrganizationProvider) == null;
    final blocked = _expired || !_allowed(ref.watch(permissionStateProvider));
    final busy = _request != null;
    final all = _selected.length == _kinds.length;
    return Scaffold(
      appBar: AppBar(
        title: const FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(HouseExportScreen.title),
        ),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            child: blocked || noOrganization
                ? Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      blocked
                          ? 'Доступ изменился. Откройте выгрузку заново.'
                          : 'Для выгрузки нужна текущая организация.',
                    ),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: ListView(
                          padding: const EdgeInsets.all(16),
                          children: [
                            const Text(
                              'В файл XLSX попадут только доступные вам дома текущей организации. Выберите одну или несколько категорий.',
                            ),
                            const SizedBox(height: 12),
                            Card(
                              margin: EdgeInsets.zero,
                              clipBehavior: Clip.antiAlias,
                              child: Column(
                                children: [
                                  CheckboxListTile(
                                    title: const Text('Все категории'),
                                    value: all
                                        ? true
                                        : _selected.isEmpty
                                        ? false
                                        : null,
                                    tristate: true,
                                    controlAffinity:
                                        ListTileControlAffinity.leading,
                                    onChanged: busy
                                        ? null
                                        : (_) => setState(() {
                                            _message = null;
                                            if (all) {
                                              _selected.clear();
                                            } else {
                                              _selected.addAll(_kinds.keys);
                                            }
                                          }),
                                  ),
                                  const Divider(height: 1),
                                  for (final entry in _kinds.entries)
                                    CheckboxListTile(
                                      title: Text(entry.value),
                                      value: _selected.contains(entry.key),
                                      controlAffinity:
                                          ListTileControlAffinity.leading,
                                      onChanged: busy
                                          ? null
                                          : (checked) => setState(() {
                                              _message = null;
                                              if (checked == true) {
                                                _selected.add(entry.key);
                                              } else {
                                                _selected.remove(entry.key);
                                              }
                                            }),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (busy) ...[
                              LinearProgressIndicator(
                                value: _percent == null
                                    ? null
                                    : _percent! / 100,
                              ),
                              const SizedBox(height: 8),
                            ],
                            Text(
                              busy
                                  ? _saving
                                        ? 'Сохранение файла…'
                                        : _percent == null
                                        ? 'Сервер готовит файл…'
                                        : 'Загружено $_percent %'
                                  : offline
                                  ? 'Для выгрузки подключитесь к сети.'
                                  : _message ??
                                        'Выбрано категорий — ${_selected.length} из ${_kinds.length}',
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 8),
                            if (busy)
                              OutlinedButton(
                                onPressed: _saving ? null : _cancel,
                                child: const Text('Отменить'),
                              )
                            else
                              FilledButton.icon(
                                icon: const Icon(Icons.download_rounded),
                                label: const Text('Сохранить Excel'),
                                onPressed: offline || _selected.isEmpty
                                    ? null
                                    : _export,
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}
