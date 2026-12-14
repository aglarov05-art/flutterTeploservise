import 'package:universal_io/universal_io.dart';

import 'package:flutter/foundation.dart' show kIsWeb, setEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MissingPluginException, Uint8List;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/boiler_house_models.dart';
import '../../models/incident_models.dart';
import '../../models/location_models.dart';
import '../../services/file_export_helper.dart';
import '../../services/house_incidents_pdf_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/platform_info.dart';
import '../ios_ui.dart';

/// Открывает окно настройки и экспорта PDF со списком инцидентов дома
/// в стиле iOS 27.2.1 Liquid Glass.
Future<void> showHouseIncidentsPdfSheet(
  BuildContext context, {
  required SavedLocationResponse location,
  required List<IncidentResponse> incidents,
  BoilerHouseResponse? boilerHouse,
  Map<int, String> userNames = const {},
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    constraints: const BoxConstraints(maxWidth: 680),
    builder: (sheetCtx) => _HouseIncidentsPdfSheet(
      location: location,
      incidents: incidents,
      boilerHouse: boilerHouse,
      userNames: userNames,
    ),
  );
}

enum _ExportAction { save, share }

class _HouseIncidentsPdfSheet extends StatefulWidget {
  final SavedLocationResponse location;
  final List<IncidentResponse> incidents;
  final BoilerHouseResponse? boilerHouse;
  final Map<int, String> userNames;

  const _HouseIncidentsPdfSheet({
    required this.location,
    required this.incidents,
    this.boilerHouse,
    this.userNames = const {},
  });

  @override
  State<_HouseIncidentsPdfSheet> createState() =>
      _HouseIncidentsPdfSheetState();
}

class _HouseIncidentsPdfSheetState extends State<_HouseIncidentsPdfSheet> {
  static const _prefsKey = 'house_incidents_pdf_fields_v1';

  late HouseIncidentsPdfScope _scope;
  late Set<HouseIncidentPdfField> _selectedFields;
  _ExportAction? _activeAction;

  bool get _isExporting => _activeAction != null;

  @override
  void initState() {
    super.initState();
    final hasActive = HouseIncidentsPdfService.filterByScope(
      widget.incidents,
      HouseIncidentsPdfScope.active,
    ).isNotEmpty;
    _scope = hasActive
        ? HouseIncidentsPdfScope.active
        : HouseIncidentsPdfScope.all;
    _selectedFields = Set<HouseIncidentPdfField>.from(
      HouseIncidentPdfField.standardFields,
    );
    _restoreSavedFields();
  }

  Future<void> _restoreSavedFields() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedNames = prefs.getStringList(_prefsKey);
      if (savedNames == null || !mounted) return;

      final byName = {
        for (final field in HouseIncidentPdfField.values) field.name: field,
      };
      final restored = <HouseIncidentPdfField>{
        for (final name in savedNames)
          if (byName.containsKey(name)) byName[name]!,
      };
      if (restored.isNotEmpty && mounted) {
        setState(() => _selectedFields = restored);
      }
    } catch (_) {
      // В unit/widget-тестах или при недоступности SharedPreferences
      // оставляем стандартный набор полей.
    }
  }

  Future<void> _persistSelectedFields() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(
        _prefsKey,
        _selectedFields.map((f) => f.name).toList(),
      );
    } catch (_) {
      // Игнорируем ошибку хранилища, чтобы не блокировать экспорт.
    }
  }

  void _toggleField(HouseIncidentPdfField field) {
    if (_isExporting) return;
    setState(() {
      if (_selectedFields.contains(field)) {
        _selectedFields.remove(field);
      } else {
        _selectedFields.add(field);
      }
    });
    _persistSelectedFields();
  }

  void _applyPreset(Set<HouseIncidentPdfField> preset) {
    if (_isExporting) return;
    setState(() {
      _selectedFields = Set<HouseIncidentPdfField>.from(preset);
    });
    _persistSelectedFields();
  }

  Future<Uint8List> _generatePdfBytes() {
    return HouseIncidentsPdfService.buildPdfBytes(
      location: widget.location,
      incidents: widget.incidents,
      selectedFields: _selectedFields,
      boilerHouse: widget.boilerHouse,
      userNames: widget.userNames,
      scope: _scope,
    );
  }

  Future<File> _generateTempPdf() async {
    final bytes = await _generatePdfBytes();
    return HouseIncidentsPdfService.writeTempPdf(
      bytes: bytes,
      houseName: widget.location.name,
    );
  }

  Future<void> _handleSave() async {
    if (_isExporting) return;
    setState(() => _activeAction = _ExportAction.save);
    try {
      if (kIsWeb) {
        final bytes = await _generatePdfBytes();
        final fileName = HouseIncidentsPdfService.buildFileName(widget.location.name);
        final savedPath = await FileExportHelper.exportBytes(
          bytes: bytes,
          fileName: fileName,
          mimeType: 'application/pdf',
          subject: 'Инциденты: ${widget.location.name}',
        );
        if (!mounted) return;
        if (savedPath != null && savedPath.isNotEmpty) {
          _showSavedSnackBar(savedPath, prefix: 'PDF скачан');
        }
        return;
      }
      final file = await _generateTempPdf();
      final savedPath = await HouseIncidentsPdfService.savePdf(
        file,
        houseName: widget.location.name,
      );
      if (!mounted) return;
      if (savedPath != null && savedPath.isNotEmpty) {
        _showSavedSnackBar(savedPath, prefix: 'PDF сохранён');
      }
    } catch (e) {
      if (!mounted) return;
      _showErrorSnackBar('Не удалось сохранить PDF: $e');
    } finally {
      if (mounted) setState(() => _activeAction = null);
    }
  }

  Future<void> _handleShare() async {
    if (_isExporting) return;
    setState(() => _activeAction = _ExportAction.share);
    try {
      if (kIsWeb) {
        final bytes = await _generatePdfBytes();
        final fileName = HouseIncidentsPdfService.buildFileName(widget.location.name);
        final savedPath = await FileExportHelper.exportBytes(
          bytes: bytes,
          fileName: fileName,
          mimeType: 'application/pdf',
          subject: 'Инциденты: ${widget.location.name}',
        );
        if (!mounted) return;
        if (savedPath != null && savedPath.isNotEmpty) {
          _showSavedSnackBar(savedPath, prefix: 'PDF скачан');
        }
        return;
      }
      final file = await _generateTempPdf();
      try {
        await HouseIncidentsPdfService.sharePdf(
          file,
          houseName: widget.location.name,
        );
      } on UnimplementedError {
        await _fallbackSaveAfterShareUnavailable(file);
      } on MissingPluginException {
        await _fallbackSaveAfterShareUnavailable(file);
      }
    } catch (e) {
      if (!mounted) return;
      _showErrorSnackBar('Не удалось отправить PDF: $e');
    } finally {
      if (mounted) setState(() => _activeAction = null);
    }
  }

  Future<void> _fallbackSaveAfterShareUnavailable(File file) async {
    final savedPath = await HouseIncidentsPdfService.savePdf(
      file,
      houseName: widget.location.name,
    );
    if (!mounted) return;
    if (savedPath != null && savedPath.isNotEmpty) {
      _showSavedSnackBar(
        savedPath,
        prefix: 'Системная отправка недоступна — файл сохранён',
      );
    } else {
      final messenger = ScaffoldMessenger.maybeOf(context);
      messenger?.showSnackBar(
        const SnackBar(
          content: Text(
            'Системная отправка недоступна на этой платформе. Воспользуйтесь кнопкой «Сохранить».',
          ),
        ),
      );
    }
  }

  void _showSavedSnackBar(String savedPath, {required String prefix}) {
    final savedName = savedPath.split(AppPlatform.pathSeparator).last;
    final colorScheme = Theme.of(context).colorScheme;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text('$prefix: $savedName'),
        backgroundColor: AppTheme.green(context),
        action: kIsWeb ? null : SnackBarAction(
          label: 'Открыть',
          textColor: colorScheme.onPrimary,
          onPressed: () => launchUrl(Uri.file(savedPath)),
        ),
      ),
    );
  }

  void _showErrorSnackBar(String message) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: AppTheme.red(context),
      ),
    );
  }

  (IconData, Color) _fieldVisual(
    BuildContext context,
    HouseIncidentPdfField field,
  ) {
    return switch (field) {
      HouseIncidentPdfField.number => (Icons.tag_rounded, AppTheme.accent(context)),
      HouseIncidentPdfField.title => (Icons.title_rounded, AppTheme.systemIndigo),
      HouseIncidentPdfField.description => (Icons.notes_rounded, AppTheme.systemTeal),
      HouseIncidentPdfField.status => (Icons.flag_rounded, AppTheme.green(context)),
      HouseIncidentPdfField.severity =>
        (Icons.priority_high_rounded, AppTheme.orange(context)),
      HouseIncidentPdfField.createdAt =>
        (Icons.schedule_rounded, AppTheme.accent(context)),
      HouseIncidentPdfField.resolvedAt =>
        (Icons.event_available_rounded, AppTheme.green(context)),
      HouseIncidentPdfField.stoppedResources =>
        (Icons.water_drop_rounded, AppTheme.red(context)),
      HouseIncidentPdfField.assignee =>
        (Icons.engineering_rounded, AppTheme.systemPurple),
      HouseIncidentPdfField.reporter =>
        (Icons.person_outline_rounded, AppTheme.systemMint),
      HouseIncidentPdfField.boilerHouse =>
        (Icons.local_fire_department_rounded, AppTheme.orange(context)),
      HouseIncidentPdfField.affectedHouses =>
        (Icons.apartment_rounded, AppTheme.systemPink),
    };
  }

  Widget _buildPresetCapsule(
    BuildContext context, {
    required String label,
    required Set<HouseIncidentPdfField> preset,
  }) {
    final isSelected = setEquals(_selectedFields, preset);
    final accent = AppTheme.accent(context);
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Material(
      color: isSelected
          ? accent.withAlpha(isDark ? 48 : 28)
          : AppTheme.subtleFill(context),
      borderRadius: BorderRadius.circular(AppTheme.pillCornerRadius),
      child: InkWell(
        onTap: _isExporting ? null : () => _applyPreset(preset),
        borderRadius: BorderRadius.circular(AppTheme.pillCornerRadius),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppTheme.pillCornerRadius),
            border: Border.all(
              color: isSelected
                  ? accent.withAlpha(isDark ? 140 : 120)
                  : AppTheme.glassBorder(context),
              width: isSelected ? 1.1 : 0.75,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: isSelected ? accent : colorScheme.onSurface,
              fontSize: 13,
              fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFieldRow(
    BuildContext context,
    HouseIncidentPdfField field,
  ) {
    final selected = _selectedFields.contains(field);
    final (icon, color) = _fieldVisual(context, field);
    final colorScheme = Theme.of(context).colorScheme;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: _isExporting ? null : () => _toggleField(field),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          child: Row(
            children: [
              IosSquircleIcon(
                icon: icon,
                color: color,
                size: 32,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  field.label,
                  style: TextStyle(
                    color: selected
                        ? colorScheme.onSurface
                        : colorScheme.onSurfaceVariant,
                    fontSize: 15,
                    fontWeight: selected ? FontWeight.w500 : FontWeight.w400,
                    letterSpacing: -0.15,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Switch.adaptive(
                value: selected,
                onChanged: _isExporting ? null : (_) => _toggleField(field),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final allCount = widget.incidents.length;
    final activeCount = HouseIncidentsPdfService.filterByScope(
      widget.incidents,
      HouseIncidentsPdfScope.active,
    ).length;
    final resolvedCount = HouseIncidentsPdfService.filterByScope(
      widget.incidents,
      HouseIncidentsPdfScope.resolved,
    ).length;
    final filteredCount = HouseIncidentsPdfService.filterByScope(
      widget.incidents,
      _scope,
    ).length;

    final canExport =
        !_isExporting && _selectedFields.isNotEmpty && filteredCount > 0;

    return DraggableScrollableSheet(
      initialChildSize: 0.85,
      minChildSize: 0.5,
      maxChildSize: 0.95,
      expand: false,
      builder: (sheetCtx, scrollController) {
        final glassBorder = AppTheme.glassBorder(sheetCtx);
        final colorScheme = Theme.of(sheetCtx).colorScheme;

        return Container(
          decoration: BoxDecoration(
            color: Theme.of(sheetCtx).scaffoldBackgroundColor,
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(AppTheme.sheetCornerRadius),
            ),
            border: Border(
              top: BorderSide(color: glassBorder, width: 0.8),
              left: BorderSide(color: glassBorder, width: 0.6),
              right: BorderSide(color: glassBorder, width: 0.6),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              IosSheetHeader(
                title: 'Экспорт в PDF',
                subtitle: widget.location.name,
                icon: Icons.picture_as_pdf_rounded,
                iconColor: AppTheme.red(sheetCtx),
                onClose: () => Navigator.pop(sheetCtx),
              ),
              Expanded(
                child: ListView(
                  controller: scrollController,
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
                  children: [
                    IosSegmentedControl<HouseIncidentsPdfScope>(
                      segments: {
                        HouseIncidentsPdfScope.active:
                            'Активные ($activeCount)',
                        HouseIncidentsPdfScope.all: 'Все ($allCount)',
                        HouseIncidentsPdfScope.resolved:
                            'Завершённые ($resolvedCount)',
                      },
                      selected: _scope,
                      onChanged: (next) {
                        if (_isExporting) return;
                        setState(() => _scope = next);
                      },
                    ),
                    if (filteredCount == 0) ...[
                      const SizedBox(height: 12),
                      IosGlassCard(
                        tintColor: AppTheme.orange(sheetCtx),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.info_outline_rounded,
                              size: 18,
                              color: AppTheme.orange(sheetCtx),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'В выбранной категории нет инцидентов для выгрузки.',
                                style: TextStyle(
                                  color: colorScheme.onSurface,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 14),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              _buildPresetCapsule(
                                sheetCtx,
                                label: 'Краткий',
                                preset: HouseIncidentPdfField.compactFields,
                              ),
                              _buildPresetCapsule(
                                sheetCtx,
                                label: 'Стандартный',
                                preset: HouseIncidentPdfField.standardFields,
                              ),
                              _buildPresetCapsule(
                                sheetCtx,
                                label: 'Все поля',
                                preset: HouseIncidentPdfField.allFields,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        IosStatusPill(
                          label:
                              'Выбрано: ${_selectedFields.length}/${HouseIncidentPdfField.values.length}',
                          color: _selectedFields.isEmpty
                              ? AppTheme.orange(sheetCtx)
                              : AppTheme.accent(sheetCtx),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    IosGroupedSection(
                      header: 'Поля в PDF-файле',
                      footer:
                          'Выбранный набор полей запоминается для следующих выгрузок.',
                      children: [
                        for (final field in HouseIncidentPdfField.values)
                          _buildFieldRow(sheetCtx, field),
                      ],
                    ),
                  ],
                ),
              ),
              Container(
                decoration: BoxDecoration(
                  color: colorScheme.surface,
                  border: Border(
                    top: BorderSide(color: glassBorder, width: 0.75),
                  ),
                ),
                child: SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                    child: Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: canExport ? _handleSave : null,
                            icon: _activeAction == _ExportAction.save
                                ? SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: AppTheme.accent(sheetCtx),
                                    ),
                                  )
                                : const Icon(Icons.download_rounded, size: 19),
                            label: const Text('Сохранить'),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: canExport ? _handleShare : null,
                            icon: _activeAction == _ExportAction.share
                                ? SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: colorScheme.onPrimary,
                                    ),
                                  )
                                : const Icon(Icons.ios_share_rounded, size: 19),
                            label: const Text('Отправить PDF'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
