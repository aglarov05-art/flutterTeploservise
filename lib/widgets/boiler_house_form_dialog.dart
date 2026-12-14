import 'offline_photo_image.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:latlong2/latlong.dart';
import '../models/boiler_house_models.dart';
import '../models/incident_models.dart';
import '../models/user_role.dart';
import '../providers/connectivity_provider.dart';
import '../providers/map_providers.dart';
import '../providers/offline_edit_permission.dart';
import '../repositories/sync_repository.dart';
import '../services/boiler_house_service.dart';
import '../services/realtime_event_bus.dart';
import '../services/user_service.dart';
import '../utils/app_theme.dart';
import '../utils/heating_network_geometry.dart';
import '../utils/heating_network_styles.dart';
import '../utils/media_permission_helper.dart';
import '../utils/network_errors.dart';
import '../utils/realtime_screen_mixin.dart';
import 'fullscreen_image_viewer.dart';
import 'ios_ui.dart';
import 'live_conflict_guard.dart';

class BoilerHouseFormDialog extends ConsumerStatefulWidget {
  final LatLng position;
  final BoilerHouseResponse? initialBoilerHouse;
  final Map<String, dynamic>? initialAdditionalData;

  const BoilerHouseFormDialog({
    super.key,
    required this.position,
    this.initialBoilerHouse,
    this.initialAdditionalData,
  });

  @override
  ConsumerState<BoilerHouseFormDialog> createState() => _BoilerHouseFormDialogState();
}

class _BoilerHouseFormDialogState extends ConsumerState<BoilerHouseFormDialog>
    with RealtimeScreenMixin<BoilerHouseFormDialog> {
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
  LiveConflictController? _conflictCtrl;
  Map<String, dynamic> _baselineValues = const {};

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
    _latController.addListener(_onCoordFieldChanged);
    _lngController.addListener(_onCoordFieldChanged);
    _siteNumberController = TextEditingController(text: initial?.siteNumber ?? '');
    _selectedSiteManager = initial?.siteManager;
    _selectedSiteManagerId = initial?.siteManagerId;
    _totalBoilersCount = initial?.totalBoilersCount ?? 1;
    _initialSnapshot = _snapshot();
    if (initial != null) {
      _baselineValues = _readCurrentValuesRaw();
      _conflictCtrl = LiveConflictController(
        entityType: 'boiler_house',
        entityId: initial.id,
        initialVersion: initial.updatedAt,
        readCurrentValues: _readCurrentAndSyncDirty,
        onSilentPatchCleanField: _applySilentPatchField,
        onAcceptServerData: _applyFullServerData,
      )..attach(ref.read(realtimeEventBusProvider), ref: ref, initialValues: _baselineValues);
      _loadPhotos();
      // Фотографии котельной реактивно приходят из Drift (`boilerPhotosProvider` / `watchBoilerPhotos`);
      // на `system.reload` тихо синхронизируем их с сервером.
      subscribeRealtime(
        {'boiler_house_photo'},
        onEvents: (_) => _loadPhotos(),
        where: (e) => e.isBulkReload,
      );
    }
  }

  static double? _parseCoord(String raw) =>
      double.tryParse(raw.trim().replaceAll(',', '.'));

  void _onCoordFieldChanged() {
    if (mounted) setState(() {});
  }

  Map<String, dynamic> _readCurrentValuesRaw() => {
        'name': _addressController.text,
        'address': _addressController.text,
        'latitude': _parseCoord(_latController.text),
        'longitude': _parseCoord(_lngController.text),
        'site_number': _siteNumberController.text.isEmpty ? null : _siteNumberController.text,
        'site_manager': _selectedSiteManager,
        'site_manager_id': _selectedSiteManagerId,
        'total_boilers_count': _totalBoilersCount,
      };

  static bool _valsEq(dynamic a, dynamic b) {
    if (a == b) return true;
    if (a == null || b == null) return false;
    return a.toString().trim() == b.toString().trim();
  }

  Map<String, dynamic> _readCurrentAndSyncDirty() {
    final current = _readCurrentValuesRaw();
    final ctrl = _conflictCtrl;
    if (ctrl != null) {
      for (final entry in current.entries) {
        if (!_valsEq(entry.value, _baselineValues[entry.key])) {
          ctrl.markDirty(entry.key);
        }
      }
    }
    return current;
  }

  void _applySilentPatchField(String key, dynamic val) {
    if (!mounted) return;
    final wasCleanForm = _snapshot() == _initialSnapshot;
    setState(() {
      switch (key) {
        case 'name':
        case 'address':
          if (val != null) {
            _addressController.text = val.toString();
            _baselineValues['name'] = _addressController.text;
            _baselineValues['address'] = _addressController.text;
          }
          break;
        case 'latitude':
          final v = val is num ? val.toDouble() : double.tryParse('$val');
          if (v != null) {
            _latController.text = v.toStringAsFixed(6);
            _baselineValues['latitude'] = v;
          }
          break;
        case 'longitude':
          final v = val is num ? val.toDouble() : double.tryParse('$val');
          if (v != null) {
            _lngController.text = v.toStringAsFixed(6);
            _baselineValues['longitude'] = v;
          }
          break;
        case 'site_number':
          _siteNumberController.text = val?.toString() ?? '';
          _baselineValues['site_number'] =
              _siteNumberController.text.isEmpty ? null : _siteNumberController.text;
          break;
        case 'site_manager':
          _selectedSiteManager = val?.toString();
          _baselineValues['site_manager'] = _selectedSiteManager;
          break;
        case 'site_manager_id':
          _selectedSiteManagerId = val is int ? val : int.tryParse('${val ?? ''}');
          _baselineValues['site_manager_id'] = _selectedSiteManagerId;
          break;
        case 'total_boilers_count':
          final c = val is int ? val : int.tryParse('${val ?? ''}');
          if (c != null && c >= 1) {
            _totalBoilersCount = c;
            _baselineValues['total_boilers_count'] = c;
          }
          break;
      }
      if (wasCleanForm) _initialSnapshot = _snapshot();
    });
  }

  void _applyFullServerData(Map<String, dynamic> data) {
    for (final entry in data.entries) {
      _applySilentPatchField(entry.key, entry.value);
    }
    _baselineValues = _readCurrentValuesRaw();
    _initialSnapshot = _snapshot();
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
        SnackBar(
          content: const Text('Загрузка фото котельной доступна только при связи с сервером'),
          backgroundColor: AppTheme.orange(context),
        ),
      );
      return;
    }

    if (kIsWeb) {
      try {
        final image = await ImagePicker().pickImage(
          source: ImageSource.gallery,
          imageQuality: 75,
        );
        if (image == null || !mounted) return;
        setState(() => _uploadingPhoto = true);
        final bytes = await image.readAsBytes();
        final photo = await ref
            .read(boilerHouseServiceProvider)
            .uploadBoilerHousePhotoBytes(
              bh.id,
              bytes,
              filename: image.name.isNotEmpty ? image.name : 'photo.jpg',
            );
        if (mounted) {
          setState(() {
            _photos = [..._photos, photo];
            _uploadingPhoto = false;
          });
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(photo.id < 0 ? 'Фото сохранено на устройстве' : 'Фото котельной загружено'),
              backgroundColor: AppTheme.green(context),
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          setState(() => _uploadingPhoto = false);
          handleMediaPickerError(context, e, fallbackPrefix: 'Ошибка загрузки фото');
        }
      }
      return;
    }

    final accent = AppTheme.accent(context);
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            IosSheetHeader(
              title: 'Добавить фото',
              icon: Icons.add_a_photo_rounded,
              iconColor: accent,
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: IosGroupedSection(
                children: [
                  IosNavTile(
                    icon: Icons.photo_library_rounded,
                    iconColor: accent,
                    title: 'Галерея',
                    onTap: () => Navigator.pop(ctx, ImageSource.gallery),
                  ),
                  IosNavTile(
                    icon: Icons.camera_alt_rounded,
                    iconColor: AppTheme.systemMint,
                    title: 'Камера',
                    onTap: () => Navigator.pop(ctx, ImageSource.camera),
                  ),
                ],
              ),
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
          SnackBar(content: Text(photo.id < 0 ? 'Фото сохранено на устройстве' : 'Фото котельной загружено'), backgroundColor: AppTheme.green(context)),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _uploadingPhoto = false);
        handleMediaPickerError(context, e, fallbackPrefix: 'Ошибка загрузки фото');
      }
    }
  }

  Future<void> _deletePhoto(int photoId) async {
    final bh = widget.initialBoilerHouse;
    if (bh == null) return;
    final ok = await showIosConfirmDialog(
      context,
      title: 'Удалить фото?',
      message: 'Фотография котельной будет удалена безвозвратно.',
      confirmLabel: 'Удалить',
      isDestructive: true,
      icon: Icons.delete_outline_rounded,
    );
    if (!ok || !mounted) return;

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
          SnackBar(content: Text('Ошибка удаления фото: $e'), backgroundColor: AppTheme.red(context)),
        );
      }
    }
  }

  void _openFullscreenPhoto(List<PhotoInfo> photos, int index) {
    final id = widget.initialBoilerHouse?.id;
    final changes = id == null ? null : ref.read(syncRepositoryProvider).watchBoilerPhotos(id);
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => FullscreenImageViewer(
          photos: photos,
          changes: changes,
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
    return showIosConfirmDialog(
      context,
      title: 'Выйти без сохранения?',
      message: isEdit
          ? 'Изменения котельной не сохранятся.'
          : 'Котельная не будет добавлена.',
      cancelLabel: 'Продолжить правку',
      confirmLabel: 'Выйти',
      isDestructive: true,
      barrierDismissible: false,
      icon: Icons.warning_amber_rounded,
    );
  }

  @override
  void dispose() {
    _conflictCtrl?.dispose();
    _latController.removeListener(_onCoordFieldChanged);
    _lngController.removeListener(_onCoordFieldChanged);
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
          SnackBar(
            content: const Text('Нет интернета и у вас нет прав на редактирование без сети'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
      return;
    }

    final parsedLat = _parseCoord(_latController.text);
    final parsedLng = _parseCoord(_lngController.text);
    if (parsedLat == null ||
        parsedLng == null ||
        parsedLat < -90 ||
        parsedLat > 90 ||
        parsedLng < -180 ||
        parsedLng > 180) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Проверьте формат широты и долготы'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
      return;
    }

    setState(() => _isSaving = true);

    try {
      final isEditing = widget.initialBoilerHouse != null;
      final mergedAdditionalData = _buildMergedAdditionalData();

      // OFFLINE: связь пропала в момент сохранения — не теряем введённое,
      // а кладём в очередь так же, как без сети.
      var saveOffline = isOffline;
      if (!saveOffline) {
        try {
          dynamic result;
          if (isEditing) {
            final update = BoilerHouseUpdate(
              address: _addressController.text,
              latitude: parsedLat,
              longitude: parsedLng,
              siteNumber: _siteNumberController.text.isNotEmpty ? _siteNumberController.text : null,
              siteManager: _selectedSiteManager,
              siteManagerId: _selectedSiteManagerId,
              totalBoilersCount: _totalBoilersCount,
              additionalData: mergedAdditionalData,
            );
            result = await ref.read(boilerHouseServiceProvider).updateBoilerHouse(
              widget.initialBoilerHouse!.id,
              update,
              ifUnmodifiedSince: _conflictCtrl?.baseVersion,
            );
          } else {
            final boilerHouse = BoilerHouseCreate(
              address: _addressController.text,
              latitude: parsedLat,
              longitude: parsedLng,
              siteNumber: _siteNumberController.text.isNotEmpty ? _siteNumberController.text : null,
              siteManager: _selectedSiteManager,
              siteManagerId: _selectedSiteManagerId,
              totalBoilersCount: _totalBoilersCount,
              additionalData: mergedAdditionalData,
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
          'latitude': parsedLat,
          'longitude': parsedLng,
          'site_number': _siteNumberController.text.isNotEmpty ? _siteNumberController.text : null,
          'site_manager': _selectedSiteManager,
          'site_manager_id': _selectedSiteManagerId,
          'total_boilers_count': _totalBoilersCount,
          'additional_data': ?mergedAdditionalData,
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
              latitude: parsedLat,
              longitude: parsedLng,
              siteNumber: _siteNumberController.text.isNotEmpty ? _siteNumberController.text : null,
              siteManager: _selectedSiteManager,
              siteManagerId: _selectedSiteManagerId,
              boilerHouseUUID: bh.boilerHouseUUID,
              additionalData: mergedAdditionalData,
              createdAt: bh.createdAt,
              updatedAt: DateTime.now().toIso8601String(),
              totalBoilersCount: _totalBoilersCount,
            ),
          ]);
        }

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Text('Сохранено локально. Синхронизация при восстановлении сети.'),
              backgroundColor: AppTheme.orange(context),
            ),
          );
          Navigator.of(context).pop(widget.initialBoilerHouse);
        }
      }
    } catch (e) {
      if (_conflictCtrl?.handleHttpConflict(e) == true) {
        return;
      }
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
    return IosDialogShell(
      maxWidth: 620,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildHeader(),
          Divider(height: 0.75, thickness: 0.75, color: AppTheme.glassBorder(context)),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_conflictCtrl != null)
                    LiveConflictBanner(
                      controller: _conflictCtrl!,
                      entityLabel: 'Котельная',
                      onCloseDeleted: () => Navigator.of(context).pop(),
                    ),
                  Form(
                    key: _formKey,
                    child: IosGlassCard(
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
                  if (_build3DBuildingPreviewBanner() case final banner?) ...[
                    const SizedBox(height: 12),
                    banner,
                  ],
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
    );
  }

  Map<String, dynamic>? _buildMergedAdditionalData() {
    final initial = widget.initialBoilerHouse;
    final existing = initial?.additionalData;
    final incoming = widget.initialAdditionalData;
    if ((existing == null || existing.isEmpty) && (incoming == null || incoming.isEmpty)) {
      return null;
    }
    final merged = <String, dynamic>{
      if (existing != null) ...existing,
      if (incoming != null) ...incoming,
    };

    // Если при редактировании котельной пользователь изменил координаты (lat/lon >= 1 м)
    // ИЛИ существующий полигон уже оторван от точки (> 20 м до ближайшей стены),
    // синхронизируем 3D-полигон с актуальными координатами:
    // - автоподобранный OSM-полигон сбрасываем, чтобы на новом месте подобрался новый дом;
    // - вручную нарисованный 3D-контур переносим вслед за объектом.
    final hasExplicitIncomingPoly =
        incoming != null && incoming.containsKey(kBoilerBuildingPolygonKey);
    if (initial != null && !hasExplicitIncomingPoly) {
      final newLat = _parseCoord(_latController.text);
      final newLon = _parseCoord(_lngController.text);
      if (newLat != null && newLon != null) {
        final newPos = LatLng(newLat, newLon);
        final movedM = haversineDistanceM(
          LatLng(initial.latitude, initial.longitude),
          newPos,
        );
        final poly = parseBoilerBuildingPolygon(merged);
        final isDetached =
            poly != null && minDistanceToGeoRingM(newPos, poly) > 20.0;
        if (movedM >= 1.0 || isDetached) {
          if (poly != null) {
            final source = (merged['building_footprint_source'] ?? '').toString();
            if (source == 'osm_map_api' || source == 'osm_nominatim') {
              merged.remove(kBoilerBuildingPolygonKey);
              merged.remove(kBoilerBuildingHeightMKey);
              merged.remove('building_footprint_source');
              merged.remove('building_footprint_checked');
            } else {
              final dLat = isDetached
                  ? newLat - polygonCentroid(poly).latitude
                  : newLat - initial.latitude;
              final dLon = isDetached
                  ? newLon - polygonCentroid(poly).longitude
                  : newLon - initial.longitude;
              final shifted = [
                for (final p in poly) LatLng(p.latitude + dLat, p.longitude + dLon),
              ];
              merged[kBoilerBuildingPolygonKey] = serializeBoilerBuildingPolygon(shifted);
            }
          } else if (movedM >= 1.0) {
            merged.remove('building_footprint_checked');
          }
        }
      }
    }

    return merged.isEmpty ? null : merged;
  }

  Widget? _build3DBuildingPreviewBanner() {
    final merged = _buildMergedAdditionalData();
    final poly = parseBoilerBuildingPolygon(merged);
    if (poly == null) return null;
    final areaM2 = polygonAreaM2(poly);
    final heightM = parseBoilerBuildingHeightM(merged);
    return Container(
      key: const ValueKey('boiler_form_3d_contour_banner'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: HeatingNetworkPalette.boiler3dNormal.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: HeatingNetworkPalette.boiler3dNormal.withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.view_in_ar_rounded,
            size: 19,
            color: HeatingNetworkPalette.boiler3dNormal,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '3D-контур котельной: ${poly.length} углов · ${areaM2.round()} м² · высота ${heightM.toStringAsFixed(heightM % 1 == 0 ? 0 : 1)} м',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 14),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          IosCircleIconButton(
            icon: Icons.close_rounded,
            tooltip: 'Закрыть',
            onPressed: () => Navigator.pop(context),
          ),
          Expanded(
            child: Text(
              widget.initialBoilerHouse != null ? 'Редактировать котельную' : 'Новая котельная',
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurface,
                fontSize: 17,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.25,
              ),
            ),
          ),
          _isSaving 
            ? const SizedBox(width: 80, height: 36, child: Center(child: CircularProgressIndicator(strokeWidth: 2)))
            : (_conflictCtrl == null
                ? FilledButton(
                    onPressed: _save,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(80, 36),
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
                    ),
                    child: const Text('Сохранить', style: TextStyle(fontWeight: FontWeight.w600)),
                  )
                : ListenableBuilder(
                    listenable: _conflictCtrl!,
                    builder: (context, _) => FilledButton(
                      onPressed: _conflictCtrl!.canSave ? _save : null,
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(80, 36),
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
                      ),
                      child: const Text('Сохранить', style: TextStyle(fontWeight: FontWeight.w600)),
                    ),
                  )),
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
                  Expanded(
                    flex: 2,
                    child: Text(
                      'Начальник участка',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurface.withAlpha(180),
                        fontSize: 16,
                      ),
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
    final bhId = widget.initialBoilerHouse?.id;
    final driftPhotos = bhId != null
        ? ref.watch(boilerPhotosProvider(bhId)).asData?.value
        : null;
    final photos = driftPhotos ?? _photos;
    return IosGlassCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.photo_library_outlined, size: 18, color: cs.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Фотографии котельной (${photos.length})',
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
          if (_loadingPhotos && photos.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))),
            )
          else if (photos.isEmpty)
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
                itemCount: photos.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (_, idx) {
                  final photo = photos[idx];
                  final isDeleting = _deletingPhotoIds.contains(photo.id);
                  final imgUrl = (photo.thumbnailUrl != null && photo.thumbnailUrl!.isNotEmpty)
                      ? photo.thumbnailUrl!
                      : photo.url;
                  return Stack(
                    children: [
                      InkWell(
                        onTap: () => _openFullscreenPhoto(photos, idx),
                        borderRadius: BorderRadius.circular(10),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: OfflinePhotoImage(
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
