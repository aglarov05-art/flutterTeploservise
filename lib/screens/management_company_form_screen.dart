import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/management_company_models.dart';
import '../providers/connectivity_provider.dart';
import '../providers/offline_edit_permission.dart';
import '../repositories/sync_repository.dart';
import '../services/management_company_service.dart';
import '../services/realtime_event_bus.dart';
import '../utils/app_theme.dart';
import '../utils/network_errors.dart';
import '../widgets/ios_ui.dart';
import '../widgets/live_conflict_guard.dart';

class ManagementCompanyFormScreen extends ConsumerStatefulWidget {
  /// If null — create mode; otherwise — edit mode.
  final ManagementCompanyResponse? company;

  const ManagementCompanyFormScreen({super.key, this.company});

  @override
  ConsumerState<ManagementCompanyFormScreen> createState() =>
      _ManagementCompanyFormScreenState();
}

class _ManagementCompanyFormScreenState
    extends ConsumerState<ManagementCompanyFormScreen> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late final TextEditingController _phoneController;
  late final TextEditingController _emailController;
  late final TextEditingController _addressController;
  late final TextEditingController _directorController;
  late final TextEditingController _notesController;

  bool _isSaving = false;
  LiveConflictController? _conflictCtrl;
  bool _suppressDirty = false;

  bool get _isEditing => widget.company != null;

  @override
  void initState() {
    super.initState();
    final c = widget.company;
    _nameController = TextEditingController(text: c?.name ?? '');
    _phoneController = TextEditingController(text: c?.phone ?? '');
    _emailController = TextEditingController(text: c?.email ?? '');
    _addressController = TextEditingController(text: c?.address ?? '');
    _directorController = TextEditingController(text: c?.director ?? '');
    _notesController = TextEditingController(text: c?.notes ?? '');

    if (c != null) {
      final ctrlMap = <String, TextEditingController>{
        'name': _nameController,
        'phone': _phoneController,
        'email': _emailController,
        'address': _addressController,
        'director': _directorController,
        'notes': _notesController,
      };
      _conflictCtrl = LiveConflictController(
        entityType: 'management_company',
        entityId: c.id,
        initialVersion: c.updatedAt,
        readCurrentValues: () => {
          for (final e in ctrlMap.entries) e.key: e.value.text.trim(),
        },
        onSilentPatchCleanField: (field, val) {
          final ctrl = ctrlMap[field];
          if (ctrl == null) return;
          _suppressDirty = true;
          ctrl.text = (val ?? '').toString();
          _suppressDirty = false;
        },
        onAcceptServerData: (data) {
          _suppressDirty = true;
          for (final e in ctrlMap.entries) {
            if (data.containsKey(e.key)) {
              e.value.text = (data[e.key] ?? '').toString();
            }
          }
          _suppressDirty = false;
        },
      )..attach(ref.read(realtimeEventBusProvider), ref: ref);

      for (final e in ctrlMap.entries) {
        e.value.addListener(() {
          if (!_suppressDirty) _conflictCtrl?.markDirty(e.key);
        });
      }
    }
  }

  @override
  void dispose() {
    _conflictCtrl?.dispose();
    _nameController.dispose();
    _phoneController.dispose();
    _emailController.dispose();
    _addressController.dispose();
    _directorController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_conflictCtrl != null && !_conflictCtrl!.canSave) return;
    if (!_formKey.currentState!.validate()) return;

    final isOffline = ref.read(isOfflineProvider);
    final canWrite = ref.read(writeAccessProvider);

    if (!canWrite) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Нет интернета и у вас нет прав на редактирование без сети'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
      return;
    }

    setState(() => _isSaving = true);

    try {
      // OFFLINE: связь пропала в момент сохранения — не теряем введённое,
      // а кладём в очередь так же, как без сети.
      var saveOffline = isOffline;
      if (!saveOffline) {
        try {
          final service = ref.read(managementCompanyServiceProvider);

          if (_isEditing) {
            final update = ManagementCompanyUpdate(
              name: _nameController.text.trim(),
              phone: _phoneController.text.trim().isEmpty ? null : _phoneController.text.trim(),
              email: _emailController.text.trim().isEmpty ? null : _emailController.text.trim(),
              address: _addressController.text.trim().isEmpty ? null : _addressController.text.trim(),
              director: _directorController.text.trim().isEmpty ? null : _directorController.text.trim(),
              notes: _notesController.text.trim().isEmpty ? null : _notesController.text.trim(),
            );
            await service.updateManagementCompany(
              widget.company!.id,
              update,
              ifUnmodifiedSince: _conflictCtrl?.baseVersion,
            );
          } else {
            final create = ManagementCompanyCreate(
              name: _nameController.text.trim(),
              phone: _phoneController.text.trim().isEmpty ? null : _phoneController.text.trim(),
              email: _emailController.text.trim().isEmpty ? null : _emailController.text.trim(),
              address: _addressController.text.trim().isEmpty ? null : _addressController.text.trim(),
              director: _directorController.text.trim().isEmpty ? null : _directorController.text.trim(),
              notes: _notesController.text.trim().isEmpty ? null : _notesController.text.trim(),
            );
            await service.createManagementCompany(create);
          }

          if (mounted) {
            final green = AppTheme.green(context);
            Navigator.pop(context, true);
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(_isEditing ? 'УК обновлена' : 'УК создана'),
                backgroundColor: green,
              ),
            );
          }
        } catch (e) {
          if (!ref.read(canEditOfflineProvider) || !wasNotDelivered(e)) rethrow;
          saveOffline = true;
        }
      }

      if (saveOffline) {
        // OFFLINE MODE: сохраняем в PendingChangesQueue (включая UUID в payload!)
        final payload = <String, dynamic>{
          if (_isEditing) 'company_id': widget.company!.id,
          'name': _nameController.text.trim(),
          'phone': _phoneController.text.trim().isEmpty ? null : _phoneController.text.trim(),
          'email': _emailController.text.trim().isEmpty ? null : _emailController.text.trim(),
          'address': _addressController.text.trim().isEmpty ? null : _addressController.text.trim(),
          'director': _directorController.text.trim().isEmpty ? null : _directorController.text.trim(),
          'notes': _notesController.text.trim().isEmpty ? null : _notesController.text.trim(),
        };

        final syncRepo = ref.read(syncRepositoryProvider);
        await syncRepo.enqueueChange(
          entityType: 'management_company',
          entityId: null,
          actionType: _isEditing ? 'update' : 'create',
          payload: payload,
          baseVersion: _conflictCtrl?.baseVersion,
        );

        if (mounted) {
          final orange = AppTheme.orange(context);
          Navigator.pop(context, true);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Text('Сохранено локально. Синхронизация при восстановлении сети.'),
              backgroundColor: orange,
            ),
          );
        }
      }
    } catch (e) {
      if (_conflictCtrl?.handleHttpConflict(e) == true) {
        return;
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка: $e'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isSaving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_isEditing ? 'Редактировать УК' : 'Новая УК'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton(
              onPressed: _isSaving ? null : _save,
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(18),
                ),
              ),
              child: _isSaving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Text('Сохранить'),
            ),
          ),
        ],
      ),
      body: Form(
        key: _formKey,
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Center(
            child: IosAdaptiveBody(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_conflictCtrl != null)
                    LiveConflictBanner(
                      controller: _conflictCtrl!,
                      entityLabel: 'Управляющая компания',
                      onCloseDeleted: () => Navigator.of(context).pop(false),
                    ),
                  _buildSectionHeader('Основное'),
                  _buildFieldCard([
                    _buildTextField(
                      controller: _nameController,
                      label: 'Название *',
                      icon: Icons.business_rounded,
                      validator: (v) {
                        if (v == null || v.trim().isEmpty) {
                          return 'Введите название';
                        }
                        return null;
                      },
                    ),
                  ]),

                  const SizedBox(height: 20),
                  _buildSectionHeader('Контактная информация'),
                  _buildFieldCard([
                    _buildTextField(
                      controller: _phoneController,
                      label: 'Телефон',
                      icon: Icons.phone_rounded,
                      iconColor: AppTheme.green(context),
                      keyboardType: TextInputType.phone,
                    ),
                    _buildDivider(),
                    _buildTextField(
                      controller: _emailController,
                      label: 'Email',
                      icon: Icons.email_rounded,
                      keyboardType: TextInputType.emailAddress,
                    ),
                    _buildDivider(),
                    _buildTextField(
                      controller: _addressController,
                      label: 'Адрес',
                      icon: Icons.location_on_rounded,
                      iconColor: AppTheme.red(context),
                    ),
                    _buildDivider(),
                    _buildTextField(
                      controller: _directorController,
                      label: 'Директор',
                      icon: Icons.person_rounded,
                      iconColor: Colors.indigo,
                    ),
                  ]),

                  const SizedBox(height: 20),
                  _buildSectionHeader('Дополнительно'),
                  _buildFieldCard([
                    _buildTextField(
                      controller: _notesController,
                      label: 'Заметки',
                      icon: Icons.notes_rounded,
                      iconColor: AppTheme.orange(context),
                      maxLines: 4,
                    ),
                  ]),

                  const SizedBox(height: 40),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSectionHeader(String title) {
    return IosSectionHeader(title);
  }

  Widget _buildFieldCard(List<Widget> children) {
    return IosGlassCard(
      child: Column(children: children),
    );
  }

  Widget _buildDivider() {
    return Divider(
      height: 0.75,
      thickness: 0.75,
      color: Theme.of(context).colorScheme.onSurface.withAlpha(16),
      indent: 58,
      endIndent: 16,
    );
  }

  Widget _buildTextField({
    required TextEditingController controller,
    required String label,
    required IconData icon,
    Color? iconColor,
    TextInputType keyboardType = TextInputType.text,
    int maxLines = 1,
    String? Function(String?)? validator,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      child: Row(
        crossAxisAlignment:
            maxLines > 1 ? CrossAxisAlignment.start : CrossAxisAlignment.center,
        children: [
          Padding(
            padding: EdgeInsets.only(top: maxLines > 1 ? 14 : 0),
            child: IosSquircleIcon(
              icon: icon,
              color: iconColor ?? AppTheme.accent(context),
              size: 30,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: TextFormField(
              controller: controller,
              keyboardType: keyboardType,
              maxLines: maxLines,
              validator: validator,
              style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 15),
              decoration: InputDecoration(
                filled: false,
                labelText: label,
                labelStyle: TextStyle(
                  color: Theme.of(context).colorScheme.onSurface.withAlpha(120),
                  fontSize: 14,
                ),
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                contentPadding:
                    const EdgeInsets.symmetric(vertical: 12),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
