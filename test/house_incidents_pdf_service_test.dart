import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:teploservice_flutter/models/boiler_house_models.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/services/house_incidents_pdf_service.dart';

pw.Font _loadCyrillicFont() {
  final candidates = [
    File('assets/fonts/Roboto-Regular.ttf'),
    File('teploservice_flutter/assets/fonts/Roboto-Regular.ttf'),
  ];
  for (final file in candidates) {
    if (file.existsSync()) {
      final bytes = file.readAsBytesSync();
      return pw.Font.ttf(bytes.buffer.asByteData());
    }
  }
  return pw.Font.helvetica();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late pw.Font cyrillicFont;
  late SavedLocationResponse sampleHouse;
  late BoilerHouseResponse sampleBoiler;
  late List<IncidentResponse> sampleIncidents;
  late Map<int, String> sampleUsers;

  setUpAll(() {
    cyrillicFont = _loadCyrillicFont();

    sampleHouse = SavedLocationResponse(
      id: 101,
      name: 'ул. Ленина, д. 15',
      latitude: 42.9849,
      longitude: 47.5047,
      boilerHouseId: 7,
      managementCompanyName: 'УК «Комфорт-Сервис»',
      createdAt: '2025-01-10T08:00:00Z',
    );

    sampleBoiler = BoilerHouseResponse(
      id: 7,
      address: 'ул. Промышленная, д. 3',
      latitude: 42.9810,
      longitude: 47.5010,
      siteNumber: '4',
      createdAt: '2024-05-01T00:00:00Z',
    );

    sampleUsers = {
      10: 'Иванов Иван Иванович',
      20: 'Петров Пётр Сергеевич',
    };

    final futureStart =
        DateTime.now().toUtc().add(const Duration(days: 3)).toIso8601String();

    sampleIncidents = [
      IncidentResponse(
        id: 501,
        boilerHouseId: 7,
        title: 'Порыв магистрали отопления во дворе',
        description:
            'Обнаружена утечка теплоносителя на вводе в первый подъезд. '
            'Бригада выехала на место для локализации и замены участка трубы.',
        status: IncidentStatus.open,
        severity: '1',
        resourceHotWaterStopped: 0,
        resourceHeatingStopped: 1,
        reportedBy: 20,
        assignedTo: 10,
        createdAt: '2026-10-12T06:30:00Z',
        affectedHouseIds: [101, 102],
        affectedHouseDetails: [
          AffectedHouseDetail(
            savedLocationId: 101,
            savedLocation: SavedLocationInfo(
              id: 101,
              name: 'ул. Ленина, д. 15',
              latitude: 42.9849,
              longitude: 47.5047,
            ),
          ),
          AffectedHouseDetail(
            savedLocationId: 102,
            savedLocation: SavedLocationInfo(
              id: 102,
              name: 'ул. Ленина, д. 17',
              latitude: 42.9852,
              longitude: 47.5050,
            ),
          ),
        ],
      ),
      IncidentResponse(
        id: 502,
        boilerHouseId: 7,
        title: 'Плановая профилактика ГВС',
        description: 'Запланированная промывка теплообменника.',
        status: IncidentStatus.inProgress,
        severity: '3',
        resourceHotWaterStopped: 1,
        resourceHeatingStopped: 0,
        reportedBy: 10,
        assignedTo: 20,
        createdAt: '2026-10-13T09:00:00Z',
        startedAt: futureStart,
      ),
      IncidentResponse(
        id: 503,
        boilerHouseId: 7,
        title: 'Снижение давления в системе',
        description: 'Клапан отрегулирован, давление восстановлено.',
        status: IncidentStatus.resolved,
        severity: '2',
        resourceHotWaterStopped: 0,
        resourceHeatingStopped: 0,
        reportedBy: 20,
        assignedTo: 10,
        createdAt: '2026-10-01T10:15:00Z',
        resolvedAt: '2026-10-01T14:40:00Z',
      ),
      IncidentResponse(
        id: 504,
        boilerHouseId: 7,
        title: 'Отключение насоса №2',
        status: IncidentStatus.closed,
        severity: 'low',
        createdAt: '2026-09-20T08:00:00Z',
        resolvedAt: '2026-09-20T11:00:00Z',
      ),
    ];
  });

  group('HouseIncidentsPdfService.filterByScope', () {
    test('Отозванное обращение из старого кэша входит в завершённые', () {
      final item = IncidentResponse(
        id: 12,
        status: IncidentStatus.open,
        gisAppealGuid: 'gis-12',
        gisAppealStatus: '  ОТОЗВАНО ',
      );
      expect(item.effectiveStatus, IncidentStatus.closed);
      expect(item.isGisCompletionConfirmed, isFalse);
      expect(
        HouseIncidentsPdfService.filterByScope([item], HouseIncidentsPdfScope.active),
        isEmpty,
      );
      expect(
        HouseIncidentsPdfService.filterByScope([item], HouseIncidentsPdfScope.resolved),
        [item],
      );
    });

    test('корректно разделяет all, active и resolved', () {
      final all = HouseIncidentsPdfService.filterByScope(
        sampleIncidents,
        HouseIncidentsPdfScope.all,
      );
      final active = HouseIncidentsPdfService.filterByScope(
        sampleIncidents,
        HouseIncidentsPdfScope.active,
      );
      final resolved = HouseIncidentsPdfService.filterByScope(
        sampleIncidents,
        HouseIncidentsPdfScope.resolved,
      );

      expect(all.map((e) => e.id).toList(), [501, 502, 503, 504]);
      expect(active.map((e) => e.id).toList(), [501, 502]);
      expect(resolved.map((e) => e.id).toList(), [503, 504]);
      expect(active.length + resolved.length, all.length);
    });
  });

  group('HouseIncidentsPdfService.buildPdfBytes', () {
    test('генерирует валидный PDF (%PDF-) с кириллицей и стандартными полями',
        () async {
      final bytes = await HouseIncidentsPdfService.buildPdfBytes(
        location: sampleHouse,
        incidents: sampleIncidents,
        selectedFields: HouseIncidentPdfField.standardFields,
        boilerHouse: sampleBoiler,
        userNames: sampleUsers,
        fontOverride: cyrillicFont,
        generatedAt: DateTime.utc(2026, 10, 15, 12, 30),
      );

      expect(bytes.length, greaterThan(1000));
      expect(ascii.decode(bytes.sublist(0, 5)), '%PDF-');
    });

    test('генерирует PDF с минимальным, стандартным и полным набором полей',
        () async {
      final minimalBytes = await HouseIncidentsPdfService.buildPdfBytes(
        location: sampleHouse,
        incidents: sampleIncidents,
        selectedFields: const {HouseIncidentPdfField.title},
        boilerHouse: sampleBoiler,
        userNames: sampleUsers,
        fontOverride: cyrillicFont,
      );

      final standardBytes = await HouseIncidentsPdfService.buildPdfBytes(
        location: sampleHouse,
        incidents: sampleIncidents,
        selectedFields: HouseIncidentPdfField.standardFields,
        boilerHouse: sampleBoiler,
        userNames: sampleUsers,
        fontOverride: cyrillicFont,
      );

      final allFieldsBytes = await HouseIncidentsPdfService.buildPdfBytes(
        location: sampleHouse,
        incidents: sampleIncidents,
        selectedFields: HouseIncidentPdfField.allFields,
        boilerHouse: sampleBoiler,
        userNames: sampleUsers,
        fontOverride: cyrillicFont,
      );

      expect(ascii.decode(minimalBytes.sublist(0, 5)), '%PDF-');
      expect(ascii.decode(standardBytes.sublist(0, 5)), '%PDF-');
      expect(ascii.decode(allFieldsBytes.sublist(0, 5)), '%PDF-');
      expect(minimalBytes.length, greaterThan(500));
      expect(allFieldsBytes.length, greaterThan(minimalBytes.length));
    });

    test('не падает на пустом списке инцидентов и пустой выборке фильтра',
        () async {
      final emptyListBytes = await HouseIncidentsPdfService.buildPdfBytes(
        location: sampleHouse,
        incidents: const [],
        selectedFields: HouseIncidentPdfField.standardFields,
        boilerHouse: sampleBoiler,
        fontOverride: cyrillicFont,
      );

      final emptyFilterBytes = await HouseIncidentsPdfService.buildPdfBytes(
        location: sampleHouse,
        incidents: [sampleIncidents.first],
        selectedFields: HouseIncidentPdfField.compactFields,
        scope: HouseIncidentsPdfScope.resolved,
        fontOverride: cyrillicFont,
      );

      expect(ascii.decode(emptyListBytes.sublist(0, 5)), '%PDF-');
      expect(ascii.decode(emptyFilterBytes.sublist(0, 5)), '%PDF-');
      expect(emptyListBytes.length, greaterThan(500));
      expect(emptyFilterBytes.length, greaterThan(500));
    });

    test('формирует безопасное имя файла и консистентные пресеты полей', () {
      final fileName = HouseIncidentsPdfService.buildFileName(
        'ул. Мира: д. 1/2',
        date: DateTime(2026, 10, 5),
      );
      expect(fileName, endsWith('.pdf'));
      expect(fileName, contains('05.10.2026'));
      expect(fileName.contains('/'), isFalse);
      expect(fileName.contains(':'), isFalse);

      expect(HouseIncidentPdfField.values.length, 12);
      expect(HouseIncidentPdfField.allFields.length, 12);
      expect(
        HouseIncidentPdfField.standardFields,
        HouseIncidentPdfField.values.where((f) => f.defaultSelected).toSet(),
      );
      expect(
        HouseIncidentPdfField.compactFields
            .every(HouseIncidentPdfField.allFields.contains),
        isTrue,
      );
    });
  });
}
