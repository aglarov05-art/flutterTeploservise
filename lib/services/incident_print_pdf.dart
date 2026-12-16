import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../models/equipment_models.dart';
import '../models/heating_network_models.dart' show TemporaryRepairType;
import '../models/incident_models.dart';
import '../utils/gis_appeal_time.dart';
import '../utils/incident_service_impact.dart';

/// По умолчанию каждая карточка начинается с новой страницы.
/// Режим журнала выводит краткие строки в том же порядке с повтором шапки.
abstract final class IncidentPrintPdf {
  static Future<Uint8List> buildPdfBytes({
    required List<IncidentResponse> incidents,
    Map<int, List<IncidentComment>> commentsByIncident = const {},
    Map<int, String> userNames = const {},
    Map<int, String> houseNames = const {},
    Map<int, String> boilerHouseAddresses = const {},
    bool showRsoDetails = true,
    bool journal = false,
    DateTime? generatedAt,
    pw.Font? fontOverride,
  }) async {
    if (incidents.isEmpty) {
      throw ArgumentError.value(incidents, 'incidents', 'Не выбраны инциденты');
    }
    final generated = (generatedAt ?? DateTime.now()).toLocal();
    final regular =
        fontOverride ??
        pw.Font.ttf(await rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
    final bold =
        fontOverride ??
        pw.Font.ttf(await rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
    final pdf = pw.Document(
      theme: pw.ThemeData.withFont(base: regular, bold: bold),
      title: journal
          ? 'Журнал инцидентов'
          : incidents.length == 1
          ? 'Инцидент №${incidents.single.id}'
          : 'Карточки инцидентов (${incidents.length})',
      author: 'TeploService',
    );
    final generatedLabel = 'Сформировано ${_timestamp.format(generated)}';
    if (journal) {
      pdf.addPage(
        pw.MultiPage(
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.all(32),
          header: (_) => pw.Column(
            children: [
              _pageLine(
                'Журнал инцидентов',
                'Всего записей   ${incidents.length}',
                header: true,
              ),
              _journalRow(
                'Номер',
                'Дата',
                'Тема и адрес',
                'Статус',
                'Ответственный',
                header: true,
              ),
            ],
          ),
          footer: (ctx) => _pageLine(
            generatedLabel,
            'Стр. ${ctx.pageNumber} из ${ctx.pagesCount}',
          ),
          build: (_) => [
            for (final i in incidents)
              _journalRow(
                '№${i.id}',
                i.isGisAppeal
                    ? _registration(i)
                    : _brief(
                        _date(i.createdAt) ?? _date(i.startedAt) ?? '-',
                        20,
                      ),
                _brief(
                  _value(i.title) ??
                      _value(i.gisThemeName) ??
                      _value(i.description) ??
                      'Без названия',
                  88,
                ),
                _status(i, generated),
                _brief(_user(i.assignedTo, userNames) ?? 'Не назначен', 50),
                replyDeadline: i.gisReplyDeadline,
                address: _journalAddress(
                  i,
                  houseNames,
                  showRsoDetails ? boilerHouseAddresses : null,
                ),
              ),
          ],
        ),
      );
      return pdf.save(enableEventLoopBalancing: true);
    }
    final timer = Stopwatch()..start();
    for (final (index, incident) in incidents.indexed) {
      final status = _status(incident, generated);
      pdf.addPage(
        pw.MultiPage(
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.symmetric(horizontal: 40, vertical: 32),
          maxPages: 1000,
          header: (_) => _pageLine(
            'Карточка инцидента №${incident.id}',
            status,
            header: true,
          ),
          footer: (ctx) => _pageLine(
            generatedLabel,
            [
              if (incidents.length > 1)
                'Карточка ${index + 1} из ${incidents.length}',
              'Стр. ${ctx.pageNumber} из ${ctx.pagesCount}',
            ].join('   /   '),
          ),
          build: (_) => [
            _text(_value(incident.title) ?? 'Без названия', style: _title),
            pw.SizedBox(height: 8),
            ..._fields({
              'Серьёзность': switch (incidentSeverityCode(incident.severity)) {
                1 => 'Критическая',
                2 => 'Высокая',
                3 => 'Обычная',
                4 => 'Низкая',
                _ => _value(incident.severity) ?? 'Не указана',
              },
              if (incident.isGisAppeal) ...{
                'Регистрация в ГИС': _registration(incident),
                'Срок ответа': incident.gisAnswerNotRequired || incident.isGisWithdrawn
                    ? 'Ответ не требуется'
                    : switch (incident.gisReplyDeadline) {
                        final deadline? => gisAppealTime(deadline),
                        null => 'Нет даты регистрации',
                      },
                'Закрыт в приложении': _date(incident.resolvedAt),
              } else ...{
                'Создан': _date(incident.createdAt),
                'Начало': _date(incident.startedAt),
                'Плановое окончание': _date(incident.finishedAt),
                'Завершён': _date(incident.resolvedAt),
              },
              'Обновлён': _date(incident.updatedAt),
              'Автор': _user(incident.reportedBy, userNames),
              'Ответственный':
                  _user(incident.assignedTo, userNames) ?? 'Не назначен',
              if (incident.photos?.isNotEmpty ?? false)
                'Фотографии': '${incident.photos!.length}',
            }),
            if (_value(incident.description) case final description?) ...[
              ..._heading('Описание'),
              _text(description),
            ],
            ..._houses(incident, houseNames),
            if (showRsoDetails) ..._equipment(incident, boilerHouseAddresses),
            if (incident.isGisAppeal) ..._appeal(incident),
            // Отсутствие ключа означает, что чат не загружен или недоступен.
            // Нельзя подставлять lastComment в обход фильтров чата.
            if (commentsByIncident[incident.id] case final comments?)
              ..._comments(incident.id, comments, userNames),
          ],
        ),
      );
      if (index + 1 < incidents.length && timer.elapsedMilliseconds > 16) {
        await Future<void>.delayed(Duration.zero);
        timer.reset();
      }
    }
    return pdf.save(enableEventLoopBalancing: true);
  }

  // Строки журнала неделимы. Сокращения относятся только к краткой таблице.
  static String _brief(String value, int limit) {
    final text = value.replaceAll(RegExp(r'\s+'), ' ');
    if (text.length <= limit) return text;
    return '${String.fromCharCodes(text.runes.take(limit)).trimRight()}…';
  }

  static String? _journalAddress(
    IncidentResponse i,
    Map<int, String> houses,
    Map<int, String>? boilers,
  ) {
    if (_value(i.gisAddress) case final address?) return _brief(address, 68);
    final addresses = <int, String?>{
      for (final id in i.affectedHouseIds ?? <int>[]) id: _value(houses[id]),
      for (final d in i.affectedHouseDetails ?? <AffectedHouseDetail>[])
        d.savedLocationId:
            _value(d.savedLocation?.name) ?? _value(houses[d.savedLocationId]),
    };
    if (addresses.isNotEmpty) {
      final first =
          addresses.values.nonNulls.firstOrNull ??
          'Дом №${addresses.keys.first}';
      final other = addresses.length - 1;
      return _join([_brief(first, 68), if (other > 0) 'ещё $other']);
    }
    final id = i.boilerHouseId ?? i.boilerHouse?.id;
    if (boilers == null || id == null) return null;
    final address =
        _value(i.boilerHouse?.address) ?? _value(boilers[id]) ?? '№$id';
    return _brief('Котельная $address', 68);
  }

  static pw.Widget _journalRow(
    String number,
    String date,
    String title,
    String status,
    String assignee, {
    String? address,
    DateTime? replyDeadline,
    bool header = false,
  }) {
    final style = header
        ? _label
        : const pw.TextStyle(fontSize: 9.5, color: _ink, lineSpacing: 1);
    // Независимые строки позволяют MultiPage разложить большой журнал за один проход.
    return pw.Container(
      decoration: pw.BoxDecoration(
        color: header ? const PdfColor.fromInt(0xffe6f0f5) : null,
        border: const pw.Border(bottom: _rule),
      ),
      padding: const pw.EdgeInsets.all(6),
      child: pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.SizedBox(
            width: 55,
            height: 12,
            child: pw.FittedBox(
              fit: pw.BoxFit.scaleDown,
              alignment: pw.Alignment.centerLeft,
              child: pw.Text(number, style: style),
            ),
          ),
          pw.SizedBox(width: 7),
          pw.SizedBox(width: 61, child: pw.Text(date, style: style)),
          pw.Expanded(
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text(title, style: style),
                if (address != null) ...[
                  pw.SizedBox(height: 2),
                  pw.Text(address, style: _note),
                ],
                if (replyDeadline != null) ...[
                  pw.SizedBox(height: 2),
                  pw.Text(
                    'Ответ до ${gisAppealTime(replyDeadline)}',
                    style: _note,
                  ),
                ],
              ],
            ),
          ),
          pw.SizedBox(width: 9),
          pw.SizedBox(width: 82, child: pw.Text(status, style: style)),
          pw.SizedBox(width: 100, child: pw.Text(assignee, style: style)),
        ],
      ),
    );
  }

  static final _timestamp = DateFormat('dd.MM.yyyy HH:mm');
  static final _day = DateFormat('dd.MM.yyyy');

  static String _registration(IncidentResponse i) =>
      switch (i.gisRegisteredAt) {
        final date? => gisAppealTime(date),
        null => 'Нет даты',
      };

  static String? _value(String? raw) {
    final text = raw?.trim();
    return text == null || text.isEmpty ? null : text;
  }

  static String? _date(String? raw) {
    final text = _value(raw);
    if (text == null) return null;
    final parsed = DateTime.tryParse(text);
    if (parsed == null) return text;
    return (text.length == 10 ? _day : _timestamp).format(parsed.toLocal());
  }

  static String? _user(int? id, Map<int, String> names) =>
      id == null ? null : _value(names[id]) ?? 'Сотрудник №$id';

  static String _status(IncidentResponse i, DateTime now) {
    if (i.isGisAppeal) {
      if (i.isGisWithdrawn) return 'Отозвано в ГИС';
      if (i.isGisCompletionConfirmed) return 'Завершено в ГИС';
      if (i.gisAnswerNotRequired) return 'Ответ не требуется';
      final exported = _value(i.gisAnswerAt) != null;
      final overdue = i.gisReplyOverdueAt(now);
      return [
        if (i.isDoneInJournal) 'Закрыт в Teplo4',
        if (overdue) 'Ответ просрочен',
        if (exported) 'Проверьте отправку в ГИС',
        if (!overdue && !exported)
          i.isDoneInJournal ? 'Нет подтверждения ГИС' : 'В работе',
      ].join('. ');
    }
    if (i.status == IncidentStatus.resolved) return 'Решён';
    if (i.status == IncidentStatus.closed) return 'Закрыт';
    if (DateTime.tryParse(i.startedAt ?? '')?.isAfter(now) ?? false) {
      return 'Запланирован';
    }
    final status = i.status?.title ?? 'Статус не указан';
    if (DateTime.tryParse(i.finishedAt ?? '')?.isBefore(now) ?? false) {
      return '$status  /  Просрочен';
    }
    return status;
  }

  static String _join(Iterable<String?> values) =>
      values.map(_value).nonNulls.join('  ·  ');

  static Iterable<pw.Widget> _houses(
    IncidentResponse i,
    Map<int, String> names,
  ) sync* {
    final details = {
      for (final d in i.affectedHouseDetails ?? <AffectedHouseDetail>[])
        d.savedLocationId: d,
    };
    final ids = {...details.keys, ...?i.affectedHouseIds};
    if (ids.isEmpty) return;
    yield* _heading('Затронутые дома (${ids.length})');
    for (final id in ids) {
      final detail = details[id];
      final residents =
          detail?.residentsCount ?? detail?.savedLocation?.residentsCount;
      yield _text(
        _join([
          _value(detail?.savedLocation?.name) ??
              _value(names[id]) ??
              'Дом №$id',
          if (residents != null) '$residents чел.',
          if (detail?.area case final area?) '$area м²',
          detail?.notes,
        ]),
      );
    }
  }

  static String _powerLoss(double? percent, double? mw, double? gcal) => _join([
    if (percent != null) '$percent %',
    if (mw != null) '$mw МВт',
    if (gcal != null) '$gcal Гкал/ч',
  ]);

  static String? _mode(String? code) =>
      EquipmentCatalogs.boilerOperatingModeLabels[code] ?? code;

  static Iterable<pw.Widget> _equipment(
    IncidentResponse i,
    Map<int, String> addresses,
  ) sync* {
    final id = i.boilerHouseId ?? i.boilerHouse?.id;
    final stopped = [
      if (isIncidentHotWaterStopped(i)) 'ГВС',
      if (isIncidentHeatingStopped(i)) 'Отопление',
    ];
    final fields = {
      if (id != null)
        'Котельная':
            _value(i.boilerHouse?.address) ?? _value(addresses[id]) ?? '№$id',
      'Участок': i.boilerHouse?.siteNumber,
      if (stopped.isNotEmpty)
        'Отключено': stopped.join(', ')
      else if (i.resourceHotWaterStopped == 0 && i.resourceHeatingStopped == 0)
        'Отключения': 'Нет',
      if (i.pipeSegmentId case final segment?) 'Участок сети': '№$segment',
      if (i.networkNodeId case final node?) 'Узел сети': '№$node',
      if (i.defectLatitude != null && i.defectLongitude != null)
        'Место дефекта': '${i.defectLatitude}, ${i.defectLongitude}',
      if (i.isTemporaryRepair)
        'Временный ремонт':
            TemporaryRepairType.fromWireNullable(
              i.temporaryRepairType,
            )?.title ??
            _value(i.temporaryRepairType) ??
            'Да',
      'Ремонт завершён': _date(i.temporaryRepairResolvedAt),
      'Остановлены котлы': i.inactiveBoilerNumbers?.join(', '),
      'Агрегат':
          _value(i.equipmentUnit?.name) ??
          (i.equipmentUnitId == null ? null : '№${i.equipmentUnitId}'),
      'Режим': i.boilerStopped
          ? 'Котёл остановлен'
          : _mode(i.boilerOperatingMode),
      'Потеря мощности': _powerLoss(
        i.powerLossPercent,
        i.powerLossMw,
        i.powerLossGcalH,
      ),
      'Причина': i.rootCauseSummary,
    };
    if (!fields.values.any((v) => _value(v) != null) &&
        i.equipmentUnitImpacts.isEmpty &&
        i.equipmentDefects.isEmpty) {
      return;
    }
    yield* _heading('Теплоснабжение и оборудование');
    yield* _fields(fields);
    for (final unit in i.equipmentUnitImpacts) {
      yield* _fields({
        'Состояние агрегата': _join([
          unit.displayName,
          unit.isStopped ? 'Остановлен' : _mode(unit.operatingMode),
          _powerLoss(
            unit.powerLossPercent,
            unit.powerLossMw,
            unit.powerLossGcalH,
          ),
          unit.rootCause,
        ]),
      });
    }
    for (final d in i.equipmentDefects) {
      yield* _fields({
        'Дефект': _join([
          d.equipmentUnitName,
          d.displayPartName,
          EquipmentCatalogs.failureModeLabels[d.failureMode] ?? d.failureMode,
          EquipmentCatalogs.requiredActionLabels[d.requiredAction] ??
              d.requiredAction,
          d.defectNotes,
          if (d.isResolved) 'Устранён',
          _date(d.resolvedAt),
        ]),
      });
    }
  }

  static Iterable<pw.Widget> _appeal(IncidentResponse i) sync* {
    yield* _heading('Обращение ГИС ЖКХ');
    yield* _fields({
      'Номер': i.gisAppealNumber,
      'Статус обращения': i.gisAppealStatus,
      'Срок из файла ГИС': _date(i.gisDueDate),
      'Тема': _join([i.gisThemeName, i.gisThemeCode]),
      'Заявитель': i.gisApplicantName,
      'Контакты': _join([i.gisApplicantPhone, i.gisApplicantEmail]),
      'Адрес': _join([
        i.gisAddress,
        if (_value(i.gisPremisesNumber) case final number?) 'пом. $number',
      ]),
      'Коллективное': i.gisCollective,
    });
    if (_value(i.gisText) case final text?) {
      if (text != _value(i.description)) {
        yield* _heading('Текст обращения');
        yield _text(text);
      }
    }
    // Ответ из карточки без сведений о долге из досудебного уведомления.
    if (_value(i.gisAnswerText) case final answer?) {
      yield* _heading('Ответ на обращение');
      yield* _fields({
        'Исполнитель': i.gisAnswerExecutorName,
        'Выгружен': _date(i.gisAnswerAt),
      });
      yield _text(answer);
    }
  }

  static Iterable<pw.Widget> _comments(
    int id,
    List<IncidentComment> comments,
    Map<int, String> users,
  ) sync* {
    final published = comments
        .where(
          (c) => c.incidentId == id && !c.isPendingLocal && !c.isFailedLocal,
        )
        .toList();
    yield* _heading('Комментарии (${published.length})');
    if (published.isEmpty) yield _text('Нет сообщений');
    for (final c in published) {
      final name = c.isSystemMessage
          ? 'Система'
          : c.isResidentComment
          ? c.displayName
          : _value(users[c.userId]) ?? c.displayName;
      yield pw.NewPage(freeSpace: 46);
      yield pw.SizedBox(height: 5);
      yield _text(_join([name, _date(c.createdAt)]), style: _label);
      final text = _value(c.text);
      final file = _value(c.attachmentName);
      // Чат автоматически подставляет имя файла вместо пустой подписи.
      if (text != null && !(c.hasAttachment && text == '📎 $file')) {
        yield _text(text);
      }
      if (c.hasAttachment) {
        yield _text(_join(['Вложение', file]), style: _note);
      }
    }
  }

  static const _ink = PdfColor.fromInt(0xff192938);
  static const _accent = PdfColor.fromInt(0xff155474);
  static const _muted = PdfColor.fromInt(0xff475b6b);
  static const _rule = pw.BorderSide(
    color: PdfColor.fromInt(0xffb7cad5),
    width: 0.6,
  );
  static const _body = pw.TextStyle(
    fontSize: 10.5,
    lineSpacing: 2,
    color: _ink,
  );
  static final _title = pw.TextStyle(
    fontSize: 18,
    fontWeight: pw.FontWeight.bold,
    color: _ink,
  );
  static final _headingStyle = pw.TextStyle(
    fontSize: 12,
    fontWeight: pw.FontWeight.bold,
    color: _accent,
  );
  static final _label = pw.TextStyle(
    fontSize: 10,
    fontWeight: pw.FontWeight.bold,
    color: _muted,
  );
  static const _note = pw.TextStyle(fontSize: 9, color: _muted);

  static pw.Widget _pageLine(String left, String right, {bool header = false}) {
    final style = header ? _headingStyle : _note;
    return pw.Container(
      margin: pw.EdgeInsets.only(top: header ? 0 : 12, bottom: header ? 12 : 0),
      padding: const pw.EdgeInsets.symmetric(vertical: 6),
      decoration: pw.BoxDecoration(
        border: header
            ? const pw.Border(bottom: _rule)
            : const pw.Border(top: _rule),
      ),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Text(left, style: style),
          pw.Text(right, style: style),
        ],
      ),
    );
  }

  static Iterable<pw.Widget> _heading(String label) => [
    pw.NewPage(freeSpace: 84),
    pw.Container(
      margin: const pw.EdgeInsets.only(top: 12, bottom: 5),
      padding: const pw.EdgeInsets.only(bottom: 3),
      width: double.infinity,
      decoration: const pw.BoxDecoration(border: pw.Border(bottom: _rule)),
      child: pw.Text(label, style: _headingStyle),
    ),
  ];

  // TextOverflow.span работает у непосредственных детей MultiPage.
  // Большие значения выводим вне неделимой строки с подписью.
  static pw.Widget _text(String text, {pw.TextStyle style = _body}) => pw.Text(
    text.replaceAll(RegExp(r'\r\n?'), '\n'),
    style: style,
    overflow: pw.TextOverflow.span,
  );

  static Iterable<pw.Widget> _fields(Map<String, String?> values) sync* {
    for (final entry in values.entries) {
      final value = _value(entry.value);
      if (value == null) continue;
      if (value.length > 180 || value.contains(RegExp(r'[\r\n]'))) {
        yield pw.NewPage(freeSpace: 40);
        yield pw.Text(entry.key, style: _label);
        yield _text(value);
      } else {
        yield pw.Padding(
          padding: const pw.EdgeInsets.symmetric(vertical: 1.5),
          child: pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.SizedBox(width: 126, child: pw.Text(entry.key, style: _label)),
              pw.Expanded(child: pw.Text(value, style: _body)),
            ],
          ),
        );
      }
    }
  }
}
