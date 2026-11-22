import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:latlong2/latlong.dart';
import '../models/boiler_house_models.dart';
import '../models/incident_models.dart';
import '../models/user_role.dart';
import '../providers/connectivity_provider.dart';
import '../providers/offline_edit_permission.dart';
import '../repositories/sync_repository.dart';
import '../services/boiler_house_service.dart';
import '../services/user_service.dart';
import '../utils/app_theme.dart';
import '../utils/network_errors.dart';
import 'fullscreen_image_viewer.dart';

class BoilerHouseFormDialog extends ConsumerStatefulWidget {
  final LatLng position;
  final BoilerHouseResponse? initialBoilerHouse;

  const BoilerHouseFormDialog({super.key, required this.position, this.initialBoilerHouse});

  @override
  ConsumerState<BoilerHouseFormDialog> createState() => _BoilerHouseFormDialogState();
}

class _BoilerHouseFormDialogState extends ConsumerState<BoilerHouseFormDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _addressController;
  late final TextEditingController _latController;
  late final TextEditingController _lngController;
  late final TextEditingController _siteNumberController;
  
  String? _selectedSiteManager;
  int? _selectedSiteManagerId;
  bool _isSaving = false;
  /// Снимок полей на момент открытия — см. `_snapshot`.
  String _initialSnapshot = '';
  int _totalBoilersCount = 1;

  List<PhotoInfo> _photos = [];
  bool _loadingPhotos = false;
  bool _uploadingPhoto = false;
  final Set<int> _deletingPhotoIds = {};

  @override
  void initState() {
    super.initState();
    final initial = widget.initialBoilerHouse;
    _addressController = TextEditingController(text: initial?.address ?? '');
    _latController = TextEditingController(text: initial != null ? initial.latitude.toStringAsFixed(6) : widget.position.latitude.toStringAsFixed(6));
    _lngController = TextEditingController(text: initial != null ? initial.longitude.toStringAsFixed(6) : widget.position.longitude.toStringAsFixed(6));
    _siteNumberController = TextEditingController(text: initial?.siteNumber ?? '');
    _selectedSiteManager = initial?.siteManager;
    _selectedSiteManagerId = initial?.siteManagerId;
    _totalBoilersCount = initial?.totalBoilersCount ?? 1;
    _initialSnapshot = _snapshot();
    if (initial != null) {
      _loadPhotos();
    }
  }

  Future<void> _loadPhotos() async {
    final bh = widget.initialBoilerHouse;
    if (bh == null) return;
    setState(() => _loadingPhotos = true);
    try {
      final photos = await ref.read(boilerHouseServiceProvider).getBoilerHousePhotos(bh.id);
      if (mounted) {
        setState(() {
          _photos = photos;
          _loadingPhotos = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loadingPhotos = false);
    }
  }

  Future<void> _pickAndUploadPhoto() async {
    final bh = widget.initialBoilerHouse;
    if (bh == null) return;
    if (ref.read(isOfflineProvider)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Загрузка фото котельной доступна только при связи с сервером'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library),
              title: const Text('Галерея'),
              onTap: () => Navigator.pop(ctx, ImageSource.gallery),
            ),
            ListTile(
              leading: const Icon(Icons.camera_alt),
              title: const Text('Камера'),
              onTap: () => Navigator.pop(ctx, ImageSource.camera),
            ),
          ],
        ),
      ),
    );
    if (source == null || !mounted) return;

    try {
      final image = await ImagePicker().pickImage(source: source, imageQuality: 75);
      if (image == null || !mounted) return;

      setState(() => _uploadingPhoto = true);
      final photo = await ref.read(boilerHouseServiceProvider).uploadBoilerHousePhoto(bh.id, image.path);
      if (mounted) {
        setState(() {
          _photos = [..._photos, photo];
          _uploadingPhoto = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Фото котельной загружено'), backgroundColor: Colors.green),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _uploadingPhoto = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка загрузки фото: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  Future<void> _deletePhoto(int photoId) async {
    final bh = widget.initialBoilerHouse;
    if (bh == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Удалить фото?'),
        content: const Text('Фотография котельной будет удалена безвозвратно.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    setState(() => _deletingPhotoIds.add(photoId));
    try {
      await ref.read(boilerHouseServiceProvider).deleteBoilerHousePhoto(bh.id, photoId);
      if (mounted) {
        setState(() {
          _photos.removeWhere((p) => p.id == photoId);
          _deletingPhotoIds.remove(photoId);
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _deletingPhotoIds.remove(photoId));
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка удаления фото: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  void _openFullscreenPhoto(int index) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => FullscreenImageViewer(
          photos: _photos,
          initialIndex: index,
          title: 'Фото котельной',
        ),
      ),
    );
  }

  /// Состояние полей одной строкой — для сравнения при выходе.
  String _snapshot() => [
        _addressController.text,
        _latController.text,
        _lngController.text,
        _siteNumberController.text,
        '$_selectedSiteManager',
        '$_selectedSiteManagerId',
        '$_totalBoilersCount',
      ].join('\u0001');

  /// Подтверждение выхода, если что-то введено или изменено.
  Future<bool> _confirmLeave() async {
    if (_snapshot() == _initialSnapshot) return true;
    final isEdit = widget.initialBoilerHouse != null;
    final answer = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Выйти без сохранения?'),
        content: Text(
          isEdit
              ? 'Изменения котельной не сохранятся.'
              : 'Котельная не будет добавлена.',
          style: const TextStyle(fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Продолжить правку'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Выйти'),
          ),
        ],
      ),
    );
    return answer == true;
  }

  @override
  void dispose() {
    _addressController.dispose();
    _latController.dispose();
    _lngController.dispose();
    _siteNumberController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;

    final isOffline = ref.read(isOfflineProvider);
    final canWrite = ref.read(writeAccessProvider);

    if (!canWrite) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Нет интернета и у вас нет прав на редактирование без сети'),
            backgroundColor: Colors.red,
          ),
        );
      }
      return;
    }

    setState(() => _isSaving = true);

    try {
      final isEditing = widget.initialBoilerHouse != null;

      // OFFLINE: связь пропала в момент сохранения — не теряем введённое,
      // а кладём в очередь так же, как без сети.
      var saveOffline = isOffline;
      if (!saveOffline) {
        try {
          dynamic result;
          if (isEditing) {
            final update = BoilerHouseUpdate(
              address: _addressController.text,
              latitude: double.parse(_latController.text),
              longitude: double.parse(_lngController.text),
              siteNumber: _siteNumberController.text.isNotEmpty ? _siteNumberController.text : null,
              siteManager: _selectedSiteManager,
              siteManagerId: _selectedSiteManagerId,
              totalBoilersCount: _totalBoilersCount,
            );
            result = await ref.read(boilerHouseServiceProvider).updateBoilerHouse(widget.initialBoilerHouse!.id, update);
          } else {
            final boilerHouse = BoilerHouseCreate(
              address: _addressController.text,
              latitude: double.parse(_latController.text),
              longitude: double.parse(_lngController.text),
              siteNumber: _siteNumberController.text.isNotEmpty ? _siteNumberController.text : null,
              siteManager: _selectedSiteManager,
              siteManagerId: _selectedSiteManagerId,
              totalBoilersCount: _totalBoilersCount,
            );
            result = await ref.read(boilerHouseServiceProvider).createBoilerHouse(boilerHouse);
          }

          if (mounted) {
            Navigator.of(context).pop(result);
          }
        } catch (e) {
          if (!ref.read(canEditOfflineProvider) || !wasNotDelivered(e)) rethrow;
          saveOffline = true;
        }
      }

      if (saveOffline) {
        // OFFLINE MODE: сохраняем в PendingChangesQueue
        final payload = <String, dynamic>{
          'name': _addressController.text,
          'latitude': double.parse(_latController.text),
          'longitude': double.parse(_lngController.text),
          'site_number': _siteNumberController.text.isNotEmpty ? _siteNumberController.text : null,
          'site_manager': _selectedSiteManager,
          'site_manager_id': _selectedSiteManagerId,
          'total_boilers_count': _totalBoilersCount,
        };

        final syncRepo = ref.read(syncRepositoryProvider);
        await syncRepo.enqueueChange(
          entityType: 'boiler_house',
          entityId: isEditing ? widget.initialBoilerHouse!.id : null,
          actionType: isEditing ? 'update' : 'create',
          payload: payload,
          // Версия, поверх которой правим: чужая правка за это время → 409.
          baseVersion: isEditing ? widget.initialBoilerHouse!.updatedAt : null,
        );

        // Также обновляем локальный кэш в Drift если это update
        if (isEditing) {
          final bh = widget.initialBoilerHouse!;
          await syncRepo.upsertBoilerHouses([
            BoilerHouseResponse(
              id: bh.id,
              address: _addressController.text,
              latitude: double.parse(_latController.text),
              longitude: double.parse(_lngController.text),
              siteNumber: _siteNumberController.text.isNotEmpty ? _siteNumberController.text : null,
              siteManager: _selectedSiteManager,
              siteManagerId: _selectedSiteManagerId,
              boilerHouseUUID: bh.boilerHouseUUID,
              createdAt: bh.createdAt,
              updatedAt: DateTime.now().toIso8601String(),
              totalBoilersCount: _totalBoilersCount,
            ),
          ]);
        }

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Сохранено локально. Синхронизация при восстановлении сети.'),
              backgroundColor: Colors.orange,
            ),
          );
          Navigator.of(context).pop(widget.initialBoilerHouse);
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка сохранения: $e')),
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
    return PopScope(
      // Тап по фону и «назад» не выбрасывают введённое молча.
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final navigator = Navigator.of(context);
        if (await _confirmLeave()) navigator.pop();
      },
      child: _buildDialog(context),
    );
  }

  Widget _buildDialog(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 40),
      child: Container(
        width: 500,
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          borderRadius: BorderRadius.circular(30),
          border: Border.all(color: Theme.of(context).colorScheme.onSurface.withAlpha(25)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildHeader(),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Form(
                      key: _formKey,
                      child: Container(
                        clipBehavior: Clip.antiAlias,
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.onSurface.withAlpha(13),
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Column(
                          children: [
                            _buildRow('Название', controller: _addressController, hint: 'Напр.: Котельная №1'),
                            _buildDivider(),
                            _buildRow('Широта', controller: _latController, keyboardType: const TextInputType.numberWithOptions(decimal: true)),
                            _buildDivider(),
                            _buildRow('Долгота', controller: _lngController, keyboardType: const TextInputType.numberWithOptions(decimal: true)),
                            _buildDivider(),
                            _buildRow('Номер участка', controller: _siteNumberController, hint: 'Напр.: 1'),
                            _buildDivider(),
                            _buildBoilersCountRow(),
                            _buildDivider(),
                            _buildManagerDropdown(),
                          ],
                        ),
                      ),
                    ),
                    if (widget.initialBoilerHouse != null) ...[
                      const SizedBox(height: 16),
                      _buildPhotosSection(),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader() {
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          _CircleButton(
            icon: Icons.close,
            onTap: () => Navigator.pop(context),
          ),
          Expanded(
            child: Text(
              widget.initialBoilerHouse != null ? 'Редактировать котельную' : 'Новая котельная',
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurface,
                fontSize: 17,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          _isSaving 
            ? const SizedBox(width: 80, height: 36, child: Center(child: CircularProgressIndicator(strokeWidth: 2)))
            : ElevatedButton(
                onPressed: _save,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.primaryBlue,
                  foregroundColor: Colors.white,
                  minimumSize: const Size(80, 36),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                  elevation: 0,
                ),
                child: const Text('Сохранить', style: TextStyle(fontWeight: FontWeight.bold)),
              ),
        ],
      ),
    );
  }

  /// Строка-stepper «Количество котлов» — идентично iOS EditBoilerHouseViewController
  Widget _buildBoilersCountRow() {
    final isMin = _totalBoilersCount <= 1;
    final isMax = _totalBoilersCount >= 10;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          Expanded(
            flex: 2,
            child: Text(
              'Количество котлов',
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurface.withAlpha(180),
                fontSize: 16,
              ),
            ),
          ),
          Row(
            children: [
              // Кнопка «−»
              GestureDetector(
                onTap: isMin ? null : () => setState(() => _totalBoilersCount--),
                child: Icon(
                  Icons.remove_circle,
                  size: 28,
                  color: isMin
                      ? Theme.of(context).colorScheme.onSurface.withAlpha(60)
                      : Theme.of(context).colorScheme.primary,
                ),
              ),
              // Значение
              SizedBox(
                width: 40,
                child: Text(
                  '$_totalBoilersCount',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurface,
                    fontSize: 20,
                    fontWeight: FontWeight.w600,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              // Кнопка «+»
              GestureDetector(
                onTap: isMax ? null : () => setState(() => _totalBoilersCount++),
                child: Icon(
                  Icons.add_circle,
                  size: 28,
                  color: isMax
                      ? Theme.of(context).colorScheme.onSurface.withAlpha(60)
                      : Theme.of(context).colorScheme.primary,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildRow(String label, {
    TextEditingController? controller,
    String? hint,
    TextInputType? keyboardType,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          Expanded(
            flex: 2,
            child: Text(
              label,
              style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(180), fontSize: 16),
            ),
          ),
          Expanded(
            flex: 3,
            child: TextFormField(
              controller: controller,
              keyboardType: keyboardType,
              textAlign: TextAlign.right,
              style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 16, fontWeight: FontWeight.w500),
              decoration: InputDecoration(
                hintText: hint,
                hintStyle: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(77)),
                isDense: true,
                contentPadding: EdgeInsets.zero,
                border: InputBorder.none,
              ),
            ),
          ),
        ],
      ),
    );
  }


  Widget _buildManagerDropdown() {
    return Consumer(
      builder: (context, ref, child) {
        final usersAsync = ref.watch(usersProvider);
        return usersAsync.when(
          data: (users) {
            final managers = users.where((u) => u.role == UserRole.manager).toList();
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Row(
                children: [
                  const Expanded(
                    flex: 2,
                    child: Text(
                      'Начальник участка',
                      style: TextStyle(color: Colors.grey, fontSize: 16),
                    ),
                  ),
                  Expanded(
                    flex: 3,
                    child: DropdownButtonHideUnderline(
                      child: DropdownButtonFormField<String>(
                        initialValue: _selectedSiteManager,
                        dropdownColor: Theme.of(context).colorScheme.surface,
                        icon: const SizedBox.shrink(),
                        alignment: Alignment.centerRight,
                        hint: Align(
                          alignment: Alignment.centerRight,
                          child: Text(
                            'Выберите',
                            style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(77), fontSize: 16),
                          ),
                        ),
                        isExpanded: true,
                        style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 16, fontWeight: FontWeight.w500),
                        decoration: const InputDecoration(
                          isDense: true,
                          contentPadding: EdgeInsets.zero,
                          border: InputBorder.none,
                        ),
                        items: managers.map((user) {
                          // Omit the • Role suffix for the picker to save space
                          final label = user.formattedDisplayName.split(' • ').first;
                          return DropdownMenuItem<String>(
                            value: label,
                            alignment: Alignment.centerRight,
                            child: Text(label),
                          );
                        }).toList()
                          ..addAll(
                            _selectedSiteManager != null && 
                            !managers.any((m) => m.formattedDisplayName.split(' • ').first == _selectedSiteManager)
                                ? [
                                    DropdownMenuItem<String>(
                                      value: _selectedSiteManager,
                                      alignment: Alignment.centerRight,
                                      child: Text(_selectedSiteManager!),
                                    )
                                  ]
                                : []
                          ),
                        onChanged: (value) {
                          setState(() {
                            _selectedSiteManager = value;
                            // Find the user ID for the selected manager
                            final selectedUser = managers.where((m) => m.formattedDisplayName.split(' • ').first == value).firstOrNull;
                            _selectedSiteManagerId = selectedUser?.id;
                          });
                        },
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
          loading: () => const SizedBox.shrink(),
          error: (err, stack) => const SizedBox.shrink(),
        );
      },
    );
  }

  Widget _buildPhotosSection() {
    final cs = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cs.onSurface.withAlpha(13),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.photo_library_outlined, size: 18, color: cs.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Фотографии котельной (${_photos.length})',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: cs.onSurface),
                ),
              ),
              if (_uploadingPhoto)
                const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                TextButton.icon(
                  onPressed: _pickAndUploadPhoto,
                  icon: const Icon(Icons.add_a_photo_outlined, size: 16),
                  label: const Text('Добавить', style: TextStyle(fontSize: 13)),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (_loadingPhotos)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))),
            )
          else if (_photos.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'Нет загруженных фотографий',
                style: TextStyle(fontSize: 12, color: cs.onSurface.withAlpha(120)),
              ),
            )
          else
            SizedBox(
              height: 88,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: _photos.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (_, idx) {
                  final photo = _photos[idx];
                  final isDeleting = _deletingPhotoIds.contains(photo.id);
                  final imgUrl = (photo.thumbnailUrl != null && photo.thumbnailUrl!.isNotEmpty)
                      ? photo.thumbnailUrl!
                      : photo.url;
                  return Stack(
                    children: [
                      InkWell(
                        onTap: () => _openFullscreenPhoto(idx),
                        borderRadius: BorderRadius.circular(10),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: Image.network(
                            imgUrl,
                            width: 88,
                            height: 88,
                            fit: BoxFit.cover,
                            errorBuilder: (_, _, _) => Container(
                              width: 88,
                              height: 88,
                              color: cs.onSurface.withAlpha(25),
                              child: const Icon(Icons.broken_image_outlined, color: Colors.grey),
                            ),
                          ),
                        ),
                      ),
                      if (isDeleting)
                        Positioned.fill(
                          child: Container(
                            decoration: BoxDecoration(
                              color: Colors.black45,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Center(
                              child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                            ),
                          ),
                        )
                      else
                        Positioned(
                          top: 3,
                          right: 3,
                          child: GestureDetector(
                            onTap: () => _deletePhoto(photo.id),
                            child: Container(
                              padding: const EdgeInsets.all(3),
                              decoration: const BoxDecoration(color: Colors.black54, shape: BoxShape.circle),
                              child: const Icon(Icons.close, size: 14, color: Colors.white),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildDivider() {
    return Divider(color: Theme.of(context).colorScheme.onSurface.withAlpha(25), height: 1, indent: 16);
  }
}

class _CircleButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;

  const _CircleButton({required this.icon, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.onSurface.withAlpha(25),
          shape: BoxShape.circle,
        ),
        child: Icon(icon, size: 20, color: Theme.of(context).colorScheme.onSurface),
      ),
    );
  }
}
