import 'package:universal_io/universal_io.dart';
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';

import '../models/boiler_house_models.dart';
import '../models/incident_models.dart';
import '../models/location_models.dart';
import '../utils/platform_info.dart';
import '../utils/safe_filename.dart';
import 'file_export_helper.dart';

/// Поля инцидента, доступные для включения в PDF-выгрузку по дому.
enum HouseIncidentPdfField {
  number,
  title,
  description,
  status,
  severity,
  createdAt,
  resolvedAt,
  stoppedResources,
  assignee,
  reporter,
  boilerHouse,
  affectedHouses;

  /// Полная подпись поля (для UI-переключателей).
  String get label {
    return switch (this) {
      HouseIncidentPdfField.number => 'Номер (#ID)',
      HouseIncidentPdfField.title => 'Название (титул)',
      HouseIncidentPdfField.description => 'Описание',
      HouseIncidentPdfField.status => 'Статус',
      HouseIncidentPdfField.severity => 'Серьёзность',
      HouseIncidentPdfField.createdAt => 'Дата создания / начала',
      HouseIncidentPdfField.resolvedAt => 'Дата завершения / решения',
      HouseIncidentPdfField.stoppedResources =>
        'Остановленные ресурсы (ГВС/Отопл.)',
      HouseIncidentPdfField.assignee => 'Ответственный',
      HouseIncidentPdfField.reporter => 'Автор (кто сообщил)',
      HouseIncidentPdfField.boilerHouse => 'Котельная',
      HouseIncidentPdfField.affectedHouses => 'Затронутые дома',
    };
  }

  /// Короткая подпись поля (для меток внутри PDF).
  String get shortLabel {
    return switch (this) {
      HouseIncidentPdfField.number => '№',
      HouseIncidentPdfField.title => 'Название',
      HouseIncidentPdfField.description => 'Описание',
      HouseIncidentPdfField.status => 'Статус',
      HouseIncidentPdfField.severity => 'Серьёзность',
      HouseIncidentPdfField.createdAt => 'Создан / начало',
      HouseIncidentPdfField.resolvedAt => 'Завершён',
      HouseIncidentPdfField.stoppedResources => 'Остановленные ресурсы',
      HouseIncidentPdfField.assignee => 'Ответственный',
      HouseIncidentPdfField.reporter => 'Автор',
      HouseIncidentPdfField.boilerHouse => 'Котельная',
      HouseIncidentPdfField.affectedHouses => 'Затронутые дома',
    };
  }

  /// Включено ли поле по умолчанию.
  bool get defaultSelected {
    return switch (this) {
      HouseIncidentPdfField.number ||
      HouseIncidentPdfField.title ||
      HouseIncidentPdfField.description ||
      HouseIncidentPdfField.status ||
      HouseIncidentPdfField.severity ||
      HouseIncidentPdfField.createdAt ||
      HouseIncidentPdfField.resolvedAt ||
      HouseIncidentPdfField.stoppedResources ||
      HouseIncidentPdfField.assignee =>
        true,
      HouseIncidentPdfField.reporter ||
      HouseIncidentPdfField.boilerHouse ||
      HouseIncidentPdfField.affectedHouses =>
        false,
    };
  }

  /// Компактный пресет: ключевые сведения без лишних деталей.
  static const Set<HouseIncidentPdfField> compactFields = {
    HouseIncidentPdfField.number,
    HouseIncidentPdfField.title,
    HouseIncidentPdfField.status,
    HouseIncidentPdfField.createdAt,
    HouseIncidentPdfField.stoppedResources,
  };

  /// Стандартный пресет: все поля с [defaultSelected] == true.
  static const Set<HouseIncidentPdfField> standardFields = {
    HouseIncidentPdfField.number,
    HouseIncidentPdfField.title,
    HouseIncidentPdfField.description,
    HouseIncidentPdfField.status,
    HouseIncidentPdfField.severity,
    HouseIncidentPdfField.createdAt,
    HouseIncidentPdfField.resolvedAt,
    HouseIncidentPdfField.stoppedResources,
    HouseIncidentPdfField.assignee,
  };

  /// Полный пресет: все 12 полей.
  static const Set<HouseIncidentPdfField> allFields = {
    HouseIncidentPdfField.number,
    HouseIncidentPdfField.title,
    HouseIncidentPdfField.description,
    HouseIncidentPdfField.status,
    HouseIncidentPdfField.severity,
    HouseIncidentPdfField.createdAt,
    HouseIncidentPdfField.resolvedAt,
    HouseIncidentPdfField.stoppedResources,
    HouseIncidentPdfField.assignee,
    HouseIncidentPdfField.reporter,
    HouseIncidentPdfField.boilerHouse,
    HouseIncidentPdfField.affectedHouses,
  };
}

/// Фильтр выборки инцидентов дома для PDF.
enum HouseIncidentsPdfScope {
  all,
  active,
  resolved;

  String get label {
    return switch (this) {
      HouseIncidentsPdfScope.all => 'Все',
      HouseIncidentsPdfScope.active => 'Активные',
      HouseIncidentsPdfScope.resolved => 'Завершённые',
    };
  }
}

/// Сервис генерации, сохранения и отправки PDF со списком инцидентов дома.
class HouseIncidentsPdfService {
  HouseIncidentsPdfService._();

  static const _fontAssetPath = 'assets/fonts/Roboto-Regular.ttf';

  // Палитра документа (контрастная, аккуратная для экрана и печати).
  static final _inkPrimary = PdfColor.fromInt(0xFF1C1C1E);
  static final _inkSecondary = PdfColor.fromInt(0xFF5A5A62);
  static final _inkMuted = PdfColor.fromInt(0xFF8E8E93);
  static final _borderLight = PdfColor.fromInt(0xFFDCDCE2);
  static final _surfaceSoft = PdfColor.fromInt(0xFFF5F6FA);
  static final _descSurface = PdfColor.fromInt(0xFFFAFAFC);

  static final _accentActive = PdfColor.fromInt(0xFFD9382E);
  static final _bgActive = PdfColor.fromInt(0xFFFDECEC);

  static final _accentScheduled = PdfColor.fromInt(0xFF4F5BD5);
  static final _bgScheduled = PdfColor.fromInt(0xFFEEF0FC);

  static final _accentResolved = PdfColor.fromInt(0xFF28994B);
  static final _bgResolved = PdfColor.fromInt(0xFFEAF7EE);

  static final _accentOrange = PdfColor.fromInt(0xFFD97706);
  static final _bgOrange = PdfColor.fromInt(0xFFFEF3C7);

  static final _accentBlue = PdfColor.fromInt(0xFF007AFF);
  static final _bgBlue = PdfColor.fromInt(0xFFEAF3FF);

  /// Проверяет, завершён ли инцидент.
  static bool isResolved(IncidentResponse incident) {
    return incident.status == IncidentStatus.resolved ||
        incident.status == IncidentStatus.closed;
  }

  /// Фильтрует список инцидентов по [scope].
  ///
  /// Активные — все незавершённые (`status != resolved && status != closed`),
  /// завершённые — `resolved || closed`. Так сумма активных и завершённых
  /// всегда совпадает с общим количеством.
  static List<IncidentResponse> filterByScope(
    List<IncidentResponse> incidents,
    HouseIncidentsPdfScope scope,
  ) {
    return switch (scope) {
      HouseIncidentsPdfScope.all => List<IncidentResponse>.from(incidents),
      HouseIncidentsPdfScope.active =>
        incidents.where((inc) => !isResolved(inc)).toList(),
      HouseIncidentsPdfScope.resolved =>
        incidents.where(isResolved).toList(),
    };
  }

  /// Собирает безопасное имя PDF-файла с датой `dd.MM.yyyy`.
  static String buildFileName(String houseName, {DateTime? date}) {
    final now = (date ?? DateTime.now()).toLocal();
    final dd = now.day.toString().padLeft(2, '0');
    final mm = now.month.toString().padLeft(2, '0');
    final yyyy = now.year.toString().padLeft(4, '0');
    return safeFileName(
      'Инциденты_${houseName}_$dd.$mm.$yyyy.pdf',
      fallback: 'incidents_$dd.$mm.$yyyy.pdf',
    );
  }

  /// Генерирует PDF-документ со списком инцидентов дома в виде байтов.
  static Future<Uint8List> buildPdfBytes({
    required SavedLocationResponse location,
    required List<IncidentResponse> incidents,
    required Set<HouseIncidentPdfField> selectedFields,
    BoilerHouseResponse? boilerHouse,
    Map<int, String> userNames = const {},
    HouseIncidentsPdfScope scope = HouseIncidentsPdfScope.all,
    pw.Font? fontOverride,
    DateTime? generatedAt,
  }) async {
    final pw.Font font;
    if (fontOverride != null) {
      font = fontOverride;
    } else {
      final fontData = await rootBundle.load(_fontAssetPath);
      font = pw.Font.ttf(fontData);
    }

    final theme = pw.ThemeData.withFont(
      base: font,
      bold: font,
      italic: font,
      boldItalic: font,
    );

    final filtered = filterByScope(incidents, scope);
    final totalCount = incidents.length;
    final activeCount =
        filterByScope(incidents, HouseIncidentsPdfScope.active).length;
    final resolvedCount =
        filterByScope(incidents, HouseIncidentsPdfScope.resolved).length;
    final createdTimestamp = (generatedAt ?? DateTime.now()).toLocal();

    final pdf = pw.Document(
      theme: theme,
      title: 'Список инцидентов — ${location.name}',
      author: 'TeploService',
    );

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.fromLTRB(32, 28, 32, 32),
        maxPages: 200,
        theme: theme,
        header: (ctx) {
          if (ctx.pageNumber <= 1) return pw.SizedBox();
          return pw.Container(
            margin: const pw.EdgeInsets.only(bottom: 10),
            padding: const pw.EdgeInsets.only(bottom: 6),
            decoration: pw.BoxDecoration(
              border: pw.Border(
                bottom: pw.BorderSide(color: _borderLight, width: 0.6),
              ),
            ),
            child: pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Expanded(
                  child: pw.Text(
                    'Список инцидентов • ${location.name}',
                    style: pw.TextStyle(
                      font: font,
                      fontSize: 8.5,
                      color: _inkSecondary,
                    ),
                    maxLines: 1,
                  ),
                ),
                pw.SizedBox(width: 8),
                pw.Text(
                  'Фильтр: ${scope.label}',
                  style: pw.TextStyle(
                    font: font,
                    fontSize: 8.5,
                    color: _inkMuted,
                  ),
                ),
              ],
            ),
          );
        },
        footer: (ctx) => pw.Container(
          margin: const pw.EdgeInsets.only(top: 10),
          padding: const pw.EdgeInsets.only(top: 6),
          decoration: pw.BoxDecoration(
            border: pw.Border(
              top: pw.BorderSide(color: _borderLight, width: 0.6),
            ),
          ),
          child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Expanded(
                child: pw.Text(
                  'TeploService • ${location.name}',
                  style: pw.TextStyle(
                    font: font,
                    fontSize: 8,
                    color: _inkMuted,
                  ),
                  maxLines: 1,
                ),
              ),
              pw.SizedBox(width: 12),
              pw.Text(
                'Стр. ${ctx.pageNumber} / ${ctx.pagesCount}',
                style: pw.TextStyle(
                  font: font,
                  fontSize: 8,
                  color: _inkMuted,
                ),
              ),
            ],
          ),
        ),
        build: (ctx) => [
          _buildDocumentHeader(
            font: font,
            location: location,
            boilerHouse: boilerHouse,
            generatedAt: createdTimestamp,
            totalCount: totalCount,
            activeCount: activeCount,
            resolvedCount: resolvedCount,
            filteredCount: filtered.length,
            scope: scope,
          ),
          pw.SizedBox(height: 14),
          if (filtered.isEmpty)
            _buildEmptyState(font)
          else
            ...filtered.map(
              (inc) => pw.Padding(
                padding: const pw.EdgeInsets.only(bottom: 10),
                child: _buildIncidentCard(
                  font: font,
                  incident: inc,
                  selectedFields: selectedFields,
                  boilerHouse: boilerHouse,
                  userNames: userNames,
                ),
              ),
            ),
        ],
      ),
    );

    return pdf.save();
  }

  /// Сохраняет PDF во временную директорию ОС с безопасным именем файла.
  static Future<File> writeTempPdf({
    required Uint8List bytes,
    required String houseName,
    DateTime? date,
  }) async {
    final dir = await getTemporaryDirectory();
    final fileName = buildFileName(houseName, date: date);
    final file = File('${dir.path}${AppPlatform.pathSeparator}$fileName');
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  /// Отправляет PDF через системный Share Sheet.
  static Future<void> sharePdf(File file, {required String houseName}) async {
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(file.path, mimeType: 'application/pdf')],
        subject: 'Инциденты: $houseName',
        sharePositionOrigin: const Rect.fromLTWH(0, 0, 100, 100),
      ),
    );
  }

  /// Сохраняет PDF через диалог «Сохранить как» (desktop) или Share (mobile).
  static Future<String?> savePdf(File file, {required String houseName}) async {
    final segments = file.uri.pathSegments;
    final fileName = segments.isNotEmpty && segments.last.isNotEmpty
        ? segments.last
        : buildFileName(houseName);
    return FileExportHelper.exportFile(
      sourceFile: file,
      fileName: fileName,
      mimeType: 'application/pdf',
      subject: 'Инциденты: $houseName',
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // Внутренние билдеры PDF-вёрстки
  // ═══════════════════════════════════════════════════════════════════════════

  static pw.Widget _buildDocumentHeader({
    required pw.Font font,
    required SavedLocationResponse location,
    required BoilerHouseResponse? boilerHouse,
    required DateTime generatedAt,
    required int totalCount,
    required int activeCount,
    required int resolvedCount,
    required int filteredCount,
    required HouseIncidentsPdfScope scope,
  }) {
    final uk = location.managementCompanyName?.trim();
    final bhAddress = _formatBoilerHouseHeader(boilerHouse);
    final formattedDate = _formatDateTime(generatedAt);

    final filterText = scope == HouseIncidentsPdfScope.all
        ? 'Фильтр: ${scope.label}'
        : 'Фильтр: ${scope.label} ($filteredCount)';

    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.stretch,
      children: [
        pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Expanded(
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text(
                    'Список инцидентов по дому',
                    style: pw.TextStyle(
                      font: font,
                      fontSize: 18,
                      fontWeight: pw.FontWeight.bold,
                      color: _inkPrimary,
                    ),
                  ),
                  pw.SizedBox(height: 4),
                  pw.Text(
                    location.name,
                    style: pw.TextStyle(
                      font: font,
                      fontSize: 12,
                      fontWeight: pw.FontWeight.bold,
                      color: _accentBlue,
                    ),
                  ),
                ],
              ),
            ),
            pw.SizedBox(width: 12),
            pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.end,
              children: [
                pw.Text(
                  'Сформировано',
                  style: pw.TextStyle(
                    font: font,
                    fontSize: 8,
                    color: _inkMuted,
                  ),
                ),
                pw.SizedBox(height: 1),
                pw.Text(
                  formattedDate,
                  style: pw.TextStyle(
                    font: font,
                    fontSize: 9.5,
                    color: _inkPrimary,
                  ),
                ),
              ],
            ),
          ],
        ),
        if ((uk != null && uk.isNotEmpty) || bhAddress != null) ...[
          pw.SizedBox(height: 6),
          pw.Wrap(
            spacing: 14,
            runSpacing: 3,
            children: [
              if (uk != null && uk.isNotEmpty)
                _inlineMetaText(font, 'УК: ', uk),
              if (bhAddress != null)
                _inlineMetaText(font, 'Котельная: ', bhAddress),
            ],
          ),
        ],
        pw.SizedBox(height: 10),
        pw.Container(
          padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: pw.BoxDecoration(
            color: _surfaceSoft,
            borderRadius: const pw.BorderRadius.all(pw.Radius.circular(6)),
            border: pw.Border.all(color: _borderLight, width: 0.7),
          ),
          child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Expanded(
                child: pw.Text(
                  'Всего: $totalCount  •  Активных: $activeCount  •  Завершённых: $resolvedCount',
                  style: pw.TextStyle(
                    font: font,
                    fontSize: 9.5,
                    fontWeight: pw.FontWeight.bold,
                    color: _inkPrimary,
                  ),
                ),
              ),
              pw.SizedBox(width: 10),
              pw.Container(
                padding:
                    const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
                decoration: pw.BoxDecoration(
                  color: PdfColors.white,
                  borderRadius:
                      const pw.BorderRadius.all(pw.Radius.circular(4)),
                  border: pw.Border.all(color: _borderLight, width: 0.6),
                ),
                child: pw.Text(
                  filterText,
                  style: pw.TextStyle(
                    font: font,
                    fontSize: 8.5,
                    color: _inkSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  static pw.Widget _inlineMetaText(pw.Font font, String label, String value) {
    return pw.RichText(
      text: pw.TextSpan(
        style: pw.TextStyle(font: font, fontSize: 9, color: _inkSecondary),
        children: [
          pw.TextSpan(
            text: label,
            style: pw.TextStyle(font: font, color: _inkMuted),
          ),
          pw.TextSpan(
            text: value,
            style: pw.TextStyle(font: font, color: _inkPrimary),
          ),
        ],
      ),
    );
  }

  static pw.Widget _buildEmptyState(pw.Font font) {
    return pw.Container(
      width: double.infinity,
      padding: const pw.EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      decoration: pw.BoxDecoration(
        color: _surfaceSoft,
        borderRadius: const pw.BorderRadius.all(pw.Radius.circular(6)),
        border: pw.Border.all(color: _borderLight, width: 0.7),
      ),
      alignment: pw.Alignment.center,
      child: pw.Text(
        'Инциденты по выбранному фильтру отсутствуют',
        style: pw.TextStyle(
          font: font,
          fontSize: 11,
          color: _inkSecondary,
        ),
      ),
    );
  }

  static pw.Widget _buildIncidentCard({
    required pw.Font font,
    required IncidentResponse incident,
    required Set<HouseIncidentPdfField> selectedFields,
    required BoilerHouseResponse? boilerHouse,
    required Map<int, String> userNames,
  }) {
    final resolved = isResolved(incident);
    final scheduled = !resolved && incident.isScheduledLocal;
    final accentColor = resolved
        ? _accentResolved
        : (scheduled ? _accentScheduled : _accentActive);

    final showNumber = selectedFields.contains(HouseIncidentPdfField.number);
    final showTitle = selectedFields.contains(HouseIncidentPdfField.title);
    final showStatus = selectedFields.contains(HouseIncidentPdfField.status);
    final showSeverity =
        selectedFields.contains(HouseIncidentPdfField.severity);
    final showDescription =
        selectedFields.contains(HouseIncidentPdfField.description);

    final hasHeader = showNumber || showTitle || showStatus || showSeverity;

    final metaItems = _collectMetaEntries(
      incident: incident,
      selectedFields: selectedFields,
      boilerHouse: boilerHouse,
      userNames: userNames,
    );

    final sections = <pw.Widget>[];

    // 1. Шапка карточки: #ID + Название + бейджи статуса и серьёзности.
    if (hasHeader) {
      final titleSpans = <pw.InlineSpan>[];
      if (showNumber) {
        titleSpans.add(
          pw.TextSpan(
            text: '#${incident.id}',
            style: pw.TextStyle(
              font: font,
              fontSize: 10.5,
              fontWeight: pw.FontWeight.bold,
              color: accentColor,
            ),
          ),
        );
      }
      if (showNumber && showTitle) {
        titleSpans.add(const pw.TextSpan(text: '  '));
      }
      if (showTitle) {
        final rawTitle = incident.title?.trim() ?? '';
        titleSpans.add(
          pw.TextSpan(
            text: rawTitle.isNotEmpty ? rawTitle : 'Без названия',
            style: pw.TextStyle(
              font: font,
              fontSize: 11,
              fontWeight: pw.FontWeight.bold,
              color: _inkPrimary,
            ),
          ),
        );
      }

      final badges = <pw.Widget>[];
      if (showStatus) {
        final statusInfo = _statusPresentation(incident);
        badges.add(
          _buildBadge(
            font: font,
            text: statusInfo.$1,
            fg: statusInfo.$2,
            bg: statusInfo.$3,
          ),
        );
      }
      if (showSeverity) {
        final sevInfo = _severityPresentation(incident.severity);
        badges.add(
          _buildBadge(
            font: font,
            text: sevInfo.$1,
            fg: sevInfo.$2,
            bg: sevInfo.$3,
          ),
        );
      }

      sections.add(
        pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            if (titleSpans.isNotEmpty)
              pw.Expanded(
                child: pw.RichText(
                  text: pw.TextSpan(children: titleSpans),
                ),
              )
            else
              pw.Spacer(),
            if (badges.isNotEmpty) ...[
              pw.SizedBox(width: 8),
              pw.Wrap(
                spacing: 4,
                runSpacing: 4,
                children: badges,
              ),
            ],
          ],
        ),
      );
    }

    // 2. Полноширинный блок описания без обрезания в узкую колонку.
    if (showDescription) {
      final desc = incident.description?.trim() ?? '';
      if (sections.isNotEmpty) {
        sections.add(pw.SizedBox(height: 6));
      }
      sections.add(
        pw.Container(
          width: double.infinity,
          padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          decoration: pw.BoxDecoration(
            color: _descSurface,
            borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
            border: pw.Border.all(color: _borderLight, width: 0.4),
          ),
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Text(
                'Описание',
                style: pw.TextStyle(
                  font: font,
                  fontSize: 7.5,
                  color: _inkMuted,
                ),
              ),
              pw.SizedBox(height: 2),
              pw.Text(
                desc.isNotEmpty ? desc : 'Описание отсутствует',
                style: pw.TextStyle(
                  font: font,
                  fontSize: 9.2,
                  color: desc.isNotEmpty ? _inkPrimary : _inkMuted,
                  lineSpacing: 2,
                ),
              ),
            ],
          ),
        ),
      );
    }

    // 3. Двухколоночная сетка выбранных мета-полей.
    if (metaItems.isNotEmpty) {
      if (sections.isNotEmpty) {
        sections.add(pw.SizedBox(height: 7));
        sections.add(
          pw.Divider(color: _borderLight, thickness: 0.4, height: 1),
        );
        sections.add(pw.SizedBox(height: 6));
      }
      sections.add(_buildMetaGrid(font, metaItems));
    }

    // Примечание: в package:pdf нельзя задавать borderRadius вместе с
    // неравномерной рамкой (разные стороны), поэтому карточка использует
    // чёткую прямоугольную рамку с цветным левым акцентом.
    return pw.Container(
      width: double.infinity,
      padding: const pw.EdgeInsets.fromLTRB(11, 9, 11, 9),
      decoration: pw.BoxDecoration(
        color: PdfColors.white,
        border: pw.Border(
          left: pw.BorderSide(color: accentColor, width: 3.5),
          top: pw.BorderSide(color: _borderLight, width: 0.6),
          right: pw.BorderSide(color: _borderLight, width: 0.6),
          bottom: pw.BorderSide(color: _borderLight, width: 0.6),
        ),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: sections,
      ),
    );
  }

  static pw.Widget _buildBadge({
    required pw.Font font,
    required String text,
    required PdfColor fg,
    required PdfColor bg,
  }) {
    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: pw.BoxDecoration(
        color: bg,
        borderRadius: const pw.BorderRadius.all(pw.Radius.circular(3.5)),
        border: pw.Border.all(color: fg, width: 0.5),
      ),
      child: pw.Text(
        text,
        style: pw.TextStyle(
          font: font,
          fontSize: 7.8,
          fontWeight: pw.FontWeight.bold,
          color: fg,
        ),
      ),
    );
  }

  static List<_MetaEntry> _collectMetaEntries({
    required IncidentResponse incident,
    required Set<HouseIncidentPdfField> selectedFields,
    required BoilerHouseResponse? boilerHouse,
    required Map<int, String> userNames,
  }) {
    final entries = <_MetaEntry>[];

    if (selectedFields.contains(HouseIncidentPdfField.createdAt)) {
      entries.add(
        _MetaEntry(
          label: HouseIncidentPdfField.createdAt.shortLabel,
          value: _formatCreatedOrStarted(incident),
        ),
      );
    }

    if (selectedFields.contains(HouseIncidentPdfField.resolvedAt)) {
      entries.add(
        _MetaEntry(
          label: HouseIncidentPdfField.resolvedAt.shortLabel,
          value: _formatResolvedOrFinished(incident),
        ),
      );
    }

    if (selectedFields.contains(HouseIncidentPdfField.stoppedResources)) {
      entries.add(
        _MetaEntry(
          label: HouseIncidentPdfField.stoppedResources.shortLabel,
          value: _formatStoppedResources(incident),
        ),
      );
    }

    if (selectedFields.contains(HouseIncidentPdfField.assignee)) {
      entries.add(
        _MetaEntry(
          label: HouseIncidentPdfField.assignee.shortLabel,
          value: _formatUser(incident.assignedTo, userNames, empty: 'Не назначен'),
        ),
      );
    }

    if (selectedFields.contains(HouseIncidentPdfField.reporter)) {
      entries.add(
        _MetaEntry(
          label: HouseIncidentPdfField.reporter.shortLabel,
          value: _formatUser(incident.reportedBy, userNames, empty: 'Не указан'),
        ),
      );
    }

    if (selectedFields.contains(HouseIncidentPdfField.boilerHouse)) {
      entries.add(
        _MetaEntry(
          label: HouseIncidentPdfField.boilerHouse.shortLabel,
          value: _formatIncidentBoilerHouse(incident, boilerHouse),
        ),
      );
    }

    if (selectedFields.contains(HouseIncidentPdfField.affectedHouses)) {
      final value = _formatAffectedHouses(incident);
      entries.add(
        _MetaEntry(
          label: HouseIncidentPdfField.affectedHouses.shortLabel,
          value: value,
          fullWidth: value.length > 42,
        ),
      );
    }

    return entries;
  }

  static pw.Widget _buildMetaGrid(pw.Font font, List<_MetaEntry> entries) {
    final rows = <pw.Widget>[];
    final paired = <_MetaEntry>[];
    final fullWidthItems = <_MetaEntry>[];

    for (final entry in entries) {
      if (entry.fullWidth) {
        fullWidthItems.add(entry);
      } else {
        paired.add(entry);
      }
    }

    for (var i = 0; i < paired.length; i += 2) {
      final left = paired[i];
      final right = i + 1 < paired.length ? paired[i + 1] : null;

      rows.add(
        pw.Padding(
          padding: pw.EdgeInsets.only(
            bottom: (i + 2 < paired.length || fullWidthItems.isNotEmpty) ? 5 : 0,
          ),
          child: pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Expanded(child: _buildMetaCell(font, left)),
              pw.SizedBox(width: 14),
              pw.Expanded(
                child: right != null
                    ? _buildMetaCell(font, right)
                    : pw.SizedBox(),
              ),
            ],
          ),
        ),
      );
    }

    for (var i = 0; i < fullWidthItems.length; i++) {
      rows.add(
        pw.Padding(
          padding: pw.EdgeInsets.only(
            bottom: i + 1 < fullWidthItems.length ? 5 : 0,
          ),
          child: _buildMetaCell(font, fullWidthItems[i]),
        ),
      );
    }

    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.stretch,
      children: rows,
    );
  }

  static pw.Widget _buildMetaCell(pw.Font font, _MetaEntry entry) {
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Text(
          entry.label,
          style: pw.TextStyle(
            font: font,
            fontSize: 7.5,
            color: _inkMuted,
          ),
        ),
        pw.SizedBox(height: 1),
        pw.Text(
          entry.value,
          style: pw.TextStyle(
            font: font,
            fontSize: 9,
            color: _inkPrimary,
          ),
        ),
      ],
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // Форматирование значений
  // ═══════════════════════════════════════════════════════════════════════════

  static (String, PdfColor, PdfColor) _statusPresentation(
    IncidentResponse incident,
  ) {
    if (isResolved(incident)) {
      final label = incident.status == IncidentStatus.closed
          ? 'Закрыт'
          : 'Решён';
      return (label, _accentResolved, _bgResolved);
    }
    if (incident.isScheduledLocal) {
      return ('Запланирован', _accentScheduled, _bgScheduled);
    }
    if (incident.status == IncidentStatus.inProgress) {
      return ('В работе', _accentOrange, _bgOrange);
    }
    return ('Открыт', _accentActive, _bgActive);
  }

  static (String, PdfColor, PdfColor) _severityPresentation(String? raw) {
    final normalized = raw?.trim().toLowerCase() ?? '';
    return switch (normalized) {
      '1' || 'critical' => ('Критическая', _accentActive, _bgActive),
      '2' || 'high' => ('Высокая', _accentOrange, _bgOrange),
      '3' || 'medium' => ('Средняя', _accentBlue, _bgBlue),
      '4' || 'low' => ('Низкая', _accentResolved, _bgResolved),
      '' => ('Не указана', _inkSecondary, _surfaceSoft),
      _ => (raw!.trim(), _inkSecondary, _surfaceSoft),
    };
  }

  static String? _formatBoilerHouseHeader(BoilerHouseResponse? bh) {
    if (bh == null) return null;
    final addr = bh.address.trim();
    final site = bh.siteNumber?.trim();
    if (addr.isEmpty && (site == null || site.isEmpty)) return null;
    if (site != null && site.isNotEmpty && addr.isNotEmpty) {
      return 'Участок №$site • $addr';
    }
    return addr.isNotEmpty ? addr : 'Участок №$site';
  }

  static String _formatCreatedOrStarted(IncidentResponse incident) {
    final created = _parseAndFormat(incident.createdAt);
    final started = _parseAndFormat(incident.startedAt);
    if (created != null && started != null && started != created) {
      return '$created (начало: $started)';
    }
    return created ?? started ?? '—';
  }

  static String _formatResolvedOrFinished(IncidentResponse incident) {
    final resolved = _parseAndFormat(incident.resolvedAt);
    final finished = _parseAndFormat(incident.finishedAt);
    if (isResolved(incident)) {
      return resolved ?? finished ?? '—';
    }
    if (finished != null) {
      return 'План: $finished';
    }
    return resolved ?? '—';
  }

  static String _formatStoppedResources(IncidentResponse incident) {
    final parts = <String>[];
    if (incident.resourceHotWaterStopped == 1) parts.add('ГВС');
    if (incident.resourceHeatingStopped == 1) parts.add('Отопление');

    if (incident.supplyFullyStopped == true) {
      if (parts.isEmpty) return 'Полный останов подачи';
      return '${parts.join(', ')} (полный останов)';
    }
    if (parts.isEmpty) return 'Нет остановок';
    return parts.join(', ');
  }

  static String _formatUser(
    int? userId,
    Map<int, String> userNames, {
    required String empty,
  }) {
    if (userId == null) return empty;
    final name = userNames[userId]?.trim();
    if (name != null && name.isNotEmpty) return name;
    return 'ID $userId';
  }

  static String _formatIncidentBoilerHouse(
    IncidentResponse incident,
    BoilerHouseResponse? fallbackBoilerHouse,
  ) {
    final summaryAddr = incident.boilerHouse?.address.trim();
    if (summaryAddr != null && summaryAddr.isNotEmpty) {
      return summaryAddr;
    }
    if (fallbackBoilerHouse != null &&
        (incident.boilerHouseId == null ||
            incident.boilerHouseId == fallbackBoilerHouse.id)) {
      final addr = fallbackBoilerHouse.address.trim();
      if (addr.isNotEmpty) return addr;
    }
    if (incident.boilerHouseId != null) {
      return 'Котельная #${incident.boilerHouseId}';
    }
    return 'Не указана';
  }

  static String _formatAffectedHouses(IncidentResponse incident) {
    final details = incident.affectedHouseDetails;
    if (details != null && details.isNotEmpty) {
      final names = details
          .map((d) {
            final n = d.savedLocation?.name.trim();
            if (n != null && n.isNotEmpty) return n;
            return 'Дом #${d.savedLocationId}';
          })
          .toList();
      if (names.length > 20) {
        final shown = names.take(20).join(', ');
        return '$shown и ещё ${names.length - 20}';
      }
      return names.join(', ');
    }

    final ids = incident.affectedHouseIds;
    if (ids != null && ids.isNotEmpty) {
      if (ids.length > 20) {
        final shown = ids.take(20).map((id) => '#$id').join(', ');
        return 'Домов: ${ids.length} ($shown и ещё ${ids.length - 20})';
      }
      return 'Домов: ${ids.length} (${ids.map((id) => '#$id').join(', ')})';
    }

    return 'Не указаны';
  }

  static String? _parseAndFormat(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final parsed = DateTime.tryParse(raw.trim());
    if (parsed == null) return raw.trim();
    return _formatDateTime(parsed.toLocal());
  }

  static String _formatDateTime(DateTime dt) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(dt.day)}.${two(dt.month)}.${dt.year} '
        '${two(dt.hour)}:${two(dt.minute)}';
  }
}

class _MetaEntry {
  final String label;
  final String value;
  final bool fullWidth;

  const _MetaEntry({
    required this.label,
    required this.value,
    this.fullWidth = false,
  });
}
