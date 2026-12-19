import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/offline_identity.dart';
import '../models/incident_ai_reply.dart';
import '../models/permission_key.dart';
import '../providers/connectivity_provider.dart';
import '../services/incident_ai_reply_service.dart';
import '../services/permission_service.dart';
import '../services/tenant_service.dart';
import '../utils/app_theme.dart';

String incidentAiPulseNotice(bool maskPii) => maskPii
    ? 'Поиск Pulse AI передаёт запрос внешнему сервису.'
    : 'Поиск Pulse AI передаёт запрос внешнему сервису без маскировки персональных данных.';

const incidentAiGroqNotice =
    'Groq использует текущий прокси WhatsApp вашей организации.';

class IncidentAiDot extends StatelessWidget {
  const IncidentAiDot({super.key, required this.available});
  final bool available;

  @override
  Widget build(BuildContext context) => Semantics(
    label: available ? 'Доступен' : 'Недоступен',
    child: DecoratedBox(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: available ? AppTheme.green(context) : Colors.grey,
      ),
      child: const SizedBox.square(dimension: 10),
    ),
  );
}

class IncidentAiEnginePicker extends StatelessWidget {
  const IncidentAiEnginePicker({
    super.key,
    required this.settings,
    required this.value,
    required this.onSelected,
    this.onUnavailable,
    this.fallbackOrder,
    this.locked = false,
  });
  final IncidentAiSettings settings;
  final IncidentAiEngine value;
  final ValueChanged<IncidentAiEngine>? onSelected;
  final ValueChanged<String>? onUnavailable;
  final bool locked;
  final List<IncidentAiEngine>? fallbackOrder;

  bool _available(IncidentAiEngine engine) =>
      settings.available(engine, order: fallbackOrder);

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Wrap(
      spacing: 8,
      runSpacing: 4,
      children: [
        for (final engine in IncidentAiEngine.values)
          ChoiceChip(
            key: ValueKey('incident_ai_engine_${engine.id}'),
            selected: value == engine,
            showCheckmark: false,
            avatar: Center(child: IncidentAiDot(available: _available(engine))),
            label: Text(settings.engineTitle(engine)),
            labelStyle: TextStyle(
              color: _available(engine) ? null : colors.onSurfaceVariant,
            ),
            onSelected: onSelected == null || (locked && _available(engine))
                ? null
                : (_) {
                    if (!_available(engine) && onUnavailable != null) {
                      onUnavailable!(settings.reason(engine));
                    } else if (!locked) {
                      onSelected!(engine);
                    }
                  },
          ),
      ],
    );
  }
}

class IncidentAiTonePicker extends StatelessWidget {
  const IncidentAiTonePicker({
    super.key,
    required this.value,
    required this.onSelected,
  });
  final IncidentAiTone value;
  final ValueChanged<IncidentAiTone>? onSelected;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 8,
    runSpacing: 4,
    children: [
      for (final tone in IncidentAiTone.values)
        ChoiceChip(
          key: ValueKey('incident_ai_tone_${tone.id}'),
          label: Text(tone.title),
          selected: value == tone,
          showCheckmark: false,
          onSelected: onSelected == null
              ? null
              : (selected) {
                  if (selected) onSelected!(tone);
                },
        ),
      if (value == IncidentAiTone.official)
        Text(
          'ИИ подготовит ответ заявителю от имени директора. '
          'Проверьте черновик перед отправкой.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
    ],
  );
}

extension IncidentAiPermissions on PermissionSnapshot {
  bool get canConfigureIncidentAi => isLoaded && isAdmin;

  bool get canDraftWhatsappReply =>
      isLoaded &&
      hasPermission(PermissionKey.announcementRead) &&
      hasPermission(PermissionKey.announcementCreate);

  bool canDraftIncidentReply({required bool gis}) =>
      isLoaded &&
      hasPermission(PermissionKey.incidentRead) &&
      (gis
          ? hasPermission(PermissionKey.incidentUpdate)
          : hasPermission(PermissionKey.incidentCommentRead) &&
                hasPermission(PermissionKey.incidentCommentCreate));
}

/// Настройки и черновики существуют только на время открытого экрана.
/// При смене сессии или прав запрещаем продолжение операции в новой сессии.
abstract class IncidentAiState<T extends ConsumerStatefulWidget>
    extends ConsumerState<T> {
  IncidentAiSettings? settings;
  final _session = TenantService.sessionGeneration;
  CancelToken? _request;
  bool get busy => _request != null;
  bool _expired = false;
  String? _expiredMessage;
  String? error;

  bool get whatsapp => false;
  bool allowed(PermissionSnapshot rights);
  void initialize(IncidentAiSettings value);
  void onAccessLost() {}

  @override
  void initState() {
    super.initState();
    if (!allowed(ref.read(permissionStateProvider))) {
      _expired = true;
      return;
    }
    ref.listenManual(currentOrganizationProvider, (_, _) => expire());
    ref.listenManual(offlineIdentityProvider, (_, _) => expire());
    ref.listenManual(incidentAiReplyServiceProvider, (_, _) => expire());
    ref.listenManual(permissionStateProvider, (_, rights) {
      if (!allowed(rights)) expire();
    });
    _load();
  }

  void expire([String? message]) {
    if (!mounted || _expired) return;
    cancel();
    onAccessLost();
    setState(() {
      _expired = true;
      _expiredMessage = message;
      settings = null;
    });
  }

  void cancel() {
    _request?.cancel();
    _request = null;
  }

  @override
  void dispose() {
    cancel();
    super.dispose();
  }

  void _load() => request<IncidentAiSettings>(
    (api, token) => api.getProviders(token, whatsapp: whatsapp),
    (result) {
      settings = result;
      initialize(result);
    },
    describeError: IncidentAiReplyService.providerSettingsErrorMessage,
  );

  Future<void> request<R>(
    Future<R> Function(IncidentAiReplyService api, CancelToken token) execute,
    void Function(R) accept, {
    String Function(Object error) describeError =
        IncidentAiReplyService.errorMessage,
  }) async {
    if (_expired || busy) return;
    if (_session != TenantService.sessionGeneration ||
        !allowed(ref.read(permissionStateProvider))) {
      expire();
      return;
    }
    if (ref.read(isOfflineProvider)) {
      setState(() => error = 'Для работы с ИИ нужно подключение к серверу.');
      return;
    }
    final token = CancelToken();
    setState(() {
      _request = token;
      error = null;
    });
    try {
      final response = await execute(
        ref.read(incidentAiReplyServiceProvider),
        token,
      );
      if (_session != TenantService.sessionGeneration) expire();
      if (mounted && !token.isCancelled) setState(() => accept(response));
    } catch (e) {
      if (!mounted || token.isCancelled) return;
      if (_session != TenantService.sessionGeneration) expire();
      if (whatsapp && e is DioException) {
        final status = e.response?.statusCode;
        if (status == 401 || status == 403) {
          expire();
        } else if (IncidentAiReplyService.whatsappQuestionChanged(e)) {
          expire('Диалог изменился. Откройте подготовку ответа заново.');
        }
      }
      if (mounted && !token.isCancelled) {
        setState(() => error = describeError(e));
      }
    } finally {
      if (mounted && !token.isCancelled) setState(() => _request = null);
    }
  }

  Widget? get initialStatus {
    if (_expired) {
      return Text(
        _expiredMessage ?? 'Доступ изменился. Откройте экран заново.',
      );
    }
    if (settings != null) return null;
    if (busy) return const Center(child: CircularProgressIndicator());
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          error ??
              'Не удалось загрузить настройки ИИ. Генерация ещё не запускалась.',
        ),
        const SizedBox(height: 8),
        TextButton.icon(
          key: const ValueKey('incident_ai_retry_settings'),
          onPressed: _load,
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('Повторить загрузку настроек'),
        ),
      ],
    );
  }
}
