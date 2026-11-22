import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../providers/incident_providers.dart';
import '../models/incident_models.dart';
import '../models/permission_key.dart';
import '../services/incident_service.dart';
import '../services/permission_service.dart';
import '../repositories/sync_repository.dart';
import '../widgets/incident_detail/incident_header_card.dart';
import '../widgets/incident_detail/boiler_house_info_card.dart';
import '../widgets/incident_detail/affected_houses_card.dart';
import '../widgets/incident_detail/incident_description_card.dart';
import '../widgets/incident_detail/gis_appeal_card.dart';
import '../widgets/incident_detail/incident_attachments_card.dart';
import '../widgets/incident_detail/incident_chat_card.dart';
import '../widgets/incident_detail/incident_activity_card.dart';
import '../widgets/incident_detail/incident_photos_card.dart';
import '../providers/offline_edit_permission.dart';
import '../providers/connectivity_provider.dart';
import '../utils/offline_write.dart';
import '../services/chat_read_service.dart';
import '../utils/app_theme.dart';
import '../widgets/ios_ui.dart';
import 'incident_form_screen.dart';

class IncidentDetailScreen extends ConsumerStatefulWidget {
  final int incidentId;

  const IncidentDetailScreen({super.key, required this.incidentId});

  @override
  ConsumerState<IncidentDetailScreen> createState() => _IncidentDetailScreenState();
}

class _IncidentDetailScreenState extends ConsumerState<IncidentDetailScreen> {
  @override
  void initState() {
    super.initState();
    // Помечаем чат как прочитанный когда пользователь открыл детали инцидента
    Future.microtask(() {
      ref.read(unreadCountsProvider.notifier).markAsRead(widget.incidentId);
    });
  }

  @override
  Widget build(BuildContext context) {
    final incidentAsync = ref.watch(singleIncidentProvider(widget.incidentId));

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        title: const Text('Инцидент'),
      ),
      body: incidentAsync.when(
        data: (incident) => RefreshIndicator(
          onRefresh: () async {
            // Перезагрузить данные инцидента с сервера
            try {
              final service = ref.read(incidentServiceProvider);
              await service.getIncident(widget.incidentId);
            } catch (_) {}
          },
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16.0),
            physics: const AlwaysScrollableScrollPhysics(),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: incident == null
                    ? const IosEmptyState(
                        icon: Icons.warning_amber_rounded,
                        iconColor: Colors.orange,
                        title: 'Инцидент не найден',
                      )
                    : Column(
              children: [
                IncidentHeaderCard(
                  incident: incident,
                  onStatusToggle: () async {
                    if (!ref.read(permissionStateProvider).hasPermission(PermissionKey.incidentUpdate)) {
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Нет прав на редактирование инцидентов'), backgroundColor: Colors.red),
                        );
                      }
                      return;
                    }
                    final canWrite = ref.read(writeAccessProvider);
                    if (!canWrite) {
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text(offlineNotPermittedMessage), backgroundColor: Colors.red),
                        );
                      }
                      return;
                    }
                    final service = ref.read(incidentServiceProvider);
                    final syncRepo = ref.read(syncRepositoryProvider);
                    final isClosed = incident.status == IncidentStatus.resolved || incident.status == IncidentStatus.closed;
                    final newStatus = isClosed ? IncidentStatus.open : IncidentStatus.resolved;

                    try {
                      final outcome = await offlineAwareWrite(
                        isOffline: ref.read(isOfflineProvider),
                        canEditOffline: ref.read(canEditOfflineProvider),
                        online: () async {
                          if (isClosed) {
                            // КРИТИЧНО: При возобновлении используем resumeIncident,
                            // чтобы отправить finishedAt=null и autoResolveOnFinish=false.
                            await service.resumeIncident(widget.incidentId);
                          } else {
                            await service.updateIncident(widget.incidentId, IncidentUpdate(id: widget.incidentId, status: newStatus));
                          }
                        },
                        // Нет сети — сохраняем оффлайн для синхронизации позже.
                        // Отправляется только смена статуса: остальные поля
                        // инцидента не трогаем, чтобы не затереть чужие правки.
                        offline: () => syncRepo.updateIncidentOffline(
                          IncidentUpdate(
                            id: widget.incidentId,
                            status: newStatus,
                            resolvedAt: newStatus == IncidentStatus.resolved
                                ? DateTime.now().toUtc().toIso8601String() : null,
                          ),
                          resume: isClosed,
                        ),
                      );
                      if (outcome == WriteOutcome.queued && context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text(offlineSavedMessage),
                            backgroundColor: Colors.orange,
                          ),
                        );
                      }
                    } catch (e) {
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Ошибка обновления статуса: $e')));
                      }
                    }
                  },
                  onEdit: () {
                    if (!ref.read(permissionStateProvider).hasPermission(PermissionKey.incidentUpdate)) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Нет прав на редактирование инцидентов'), backgroundColor: Colors.red),
                      );
                      return;
                    }
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (context) => IncidentFormScreen(initialIncident: incident),
                      ),
                    );
                  },
                ),
                const SizedBox(height: 16),
                if (incident.boilerHouse != null) ...[
                  BoilerHouseInfoCard(boilerHouse: incident.boilerHouse!),
                  const SizedBox(height: 16),
                ],
                if (incident.affectedHouseIds != null) ...[
                  AffectedHousesCard(
                    houseIds: incident.affectedHouseIds!,
                    houseDetails: incident.affectedHouseDetails,
                    onShowAll: () {
                      // TODO: Show list of affected houses
                    },
                  ),
                  const SizedBox(height: 16),
                ],
                if (incident.description != null) ...[
                  IncidentDescriptionCard(description: incident.description!),
                  const SizedBox(height: 16),
                ],
                // Обращение ГИС ЖКХ — только у загруженных из портала.
                if (incident.isGisAppeal) ...[
                  GisAppealCard(incident: incident),
                  const SizedBox(height: 16),
                ],
                IncidentChatCard(incidentId: widget.incidentId),
                const SizedBox(height: 16),
                // Документы инцидента — рядом с фото: для оператора это
                // один раздел вложений. Уезжают в ZIP ответа ГИС.
                IncidentAttachmentsCard(incidentId: widget.incidentId),
                const SizedBox(height: 16),
                IncidentPhotosCard(
                  incidentId: widget.incidentId,
                  photos: incident.photos ?? [],
                ),
                const SizedBox(height: 16),
                IncidentActivityCard(incidentId: widget.incidentId),
                const SizedBox(height: 32), // Bottom padding
              ],
            ),
              ),
            ),
          ),
        ),
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, stack) => IosEmptyState(
          icon: Icons.error_outline_rounded,
          iconColor: AppTheme.red(context),
          title: 'Ошибка загрузки',
          subtitle: '$err',
          action: FilledButton(
            onPressed: () => ref.refresh(singleIncidentProvider(widget.incidentId)),
            child: const Text('Повторить'),
          ),
        ),
      ),
    );
  }
}
