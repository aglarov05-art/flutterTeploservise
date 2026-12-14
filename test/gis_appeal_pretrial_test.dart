import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/offline_identity.dart';
import 'package:teploservice_flutter/models/gis_pretrial_models.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/screens/payment_documents_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/gis_executor_service.dart';
import 'package:teploservice_flutter/services/incident_service.dart';
import 'package:teploservice_flutter/services/outbox_sync_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/services/server_reachability_service.dart';
import 'package:teploservice_flutter/widgets/incident_detail/gis_appeal_card.dart';
import 'package:teploservice_flutter/widgets/incident_detail/gis_pretrial_panel.dart';

const account = GisPretrialAccount(
  id: 10,
  accountNumber: '009314',
  fio: 'Сомова Анна',
  address: 'ул. Тестовая, д. 3, кв. 4',
);
const version = '2026-12-14T00:00:00Z';
const version2 = '2026-12-14T01:00:00Z';
const _pdfSha =
    '70d7a4a010b0591aecc04107abff8730ce41d1b4f5f1e797d8909af07681ca96';
const notice = 'Досудебное уведомление. Оплата до 03.01.2027 📄';
const stored = 'Сохранённый текст уведомления';
const toggle = ValueKey('gis_pretrial_switch');

class _Service extends Fake implements IncidentService {
  bool linked = true;
  bool stale = false;
  bool conflict = false;
  double amount = 45230.50;
  int previews = 0;
  Completer<void>? pendingPreview;
  String? warning;
  String? updateVersion;
  String? search;
  String? deadline;
  String text = notice;
  String? pdfRequest;
  final List<IncidentUpdate> updates = [];
  final List<String> records = [];

  @override
  Future<IncidentResponse> confirmGisPretrial(
    int incidentId, {
    required String status,
    required DateTime eventDate,
    required String evidence,
    required String pdfSha256,
    required int debtNoticeId,
    String? ifUnmodifiedSince,
  }) async {
    records.add(
      '$status/$eventDate/$evidence/$pdfSha256/$debtNoticeId/$ifUnmodifiedSince',
    );
    return IncidentResponse(
      id: incidentId,
      accountId: account.id,
      updatedAt: version2,
      gisAppealGuid: 'guid',
      gisAnswerText: 'Ответ',
      gisAnswerPretrialEnabled: true,
      gisAnswerPretrialStatus: status,
      gisAnswerPretrialPdfSha256: pdfSha256,
      gisAnswerPretrialAttachmentId: 111,
      gisAnswerPretrialDebtNoticeId: debtNoticeId,
      gisAnswerPretrialText: stored,
    );
  }

  @override
  Future<Uint8List> downloadGisPretrialPdfPreview(
    int incidentId, {
    DateTime? deadline,
    bool includeBreakdown = true,
  }) {
    pdfRequest =
        'preview/$incidentId/${deadline?.toIso8601String().split('T').first}/$includeBreakdown';
    return Completer<Uint8List>().future;
  }

  @override
  Future<Uint8List> downloadGisPretrialAttachment(
    int incidentId,
    int attachmentId,
    String? expectedSha256,
  ) {
    pdfRequest = 'original/$incidentId/$attachmentId/$expectedSha256';
    return Completer<Uint8List>().future;
  }

  @override
  Future<GisPretrialPreview> getGisPretrialPreview(
    int incidentId, {
    DateTime? deadline,
    bool includeBreakdown = true,
  }) async {
    previews++;
    if (pendingPreview != null) await pendingPreview!.future;
    this.deadline = deadline?.toIso8601String().split('T').first;
    final code = !linked
        ? 'no_account'
        : amount <= 0
        ? 'zero_debt'
        : warning;
    return GisPretrialPreview(
      eligible: code == null || code == 'fio_mismatch',
      reason: code,
      accountSummary: linked ? account : null,
      candidates: linked ? const [] : [account],
      debtAmount: amount,
      periodDate: '2026-11-01',
      noticeDate: '2026-12-14',
      defaultDeadline: this.deadline ?? '2027-01-03',
      pretrialTextPreview: includeBreakdown ? text : 'Без детализации',
      stale: stale,
      warnings: [
        if (code != null)
          GisPretrialWarning(
            code: code,
            severity: 'high',
            message: 'Проверка $code',
          ),
        if (stale)
          const GisPretrialWarning(
            code: 'stale_amount',
            severity: 'warning',
            message: 'Долг изменился',
          ),
      ],
    );
  }

  @override
  Future<List<GisPretrialAccount>> searchGisPretrialAccounts(
    int incidentId,
    String search,
  ) async {
    this.search = search;
    return [account];
  }

  @override
  Future<IncidentResponse> linkIncidentAccount(
    int incidentId,
    int? accountId, {
    String? ifUnmodifiedSince,
  }) async {
    expect(ifUnmodifiedSince, version);
    expect(accountId, account.id);
    linked = true;
    return IncidentResponse(
      id: incidentId,
      accountId: accountId,
      updatedAt: version2,
      gisAppealGuid: 'guid',
      gisAnswerText: 'Ответ',
    );
  }

  @override
  Future<IncidentResponse> updateIncident(
    int id,
    IncidentUpdate update, {
    String? ifUnmodifiedSince,
    String? idempotencyKey,
  }) async {
    updateVersion = ifUnmodifiedSince;
    updates.add(update);
    if (conflict) {
      final options = RequestOptions(path: '/incidents/$id');
      throw DioException(
        requestOptions: options,
        response: Response(
          requestOptions: options,
          statusCode: 409,
          data: {
            'code': 'version_conflict',
            'updated_at': version2,
            'current_entity': {'gis_answer_pretrial_deadline': '2027-01-05'},
          },
        ),
      );
    }
    return IncidentResponse(
      id: id,
      updatedAt: version2,
      accountId: account.id,
      gisAppealGuid: 'guid',
      gisAnswerText: update.gisAnswerText,
      gisAnswerPretrialDeadline: update.gisAnswerPretrialDeadline,
      gisAnswerPretrialEnabled: update.gisAnswerPretrialEnabled ?? false,
      gisAnswerPretrialIncludeBreakdown:
          update.gisAnswerPretrialIncludeBreakdown ?? true,
      gisAnswerPretrialStatus: update.gisAnswerPretrialEnabled == true
          ? 'draft'
          : null,
    );
  }
}

Future<_Service> _open(
  WidgetTester t, {
  _Service? service,
  Dio? paymentApi,
  bool canRead = true,
  bool canEdit = true,
  bool canConfirm = false,
  String? portalStatus,
  bool offline = false,
  String? status,
  double width = 420,
}) async {
  final api = service ?? _Service();
  t.view.physicalSize = Size(width, 1800);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  final inc = IncidentResponse(
    id: 21,
    accountId: api.linked ? account.id : null,
    updatedAt: version,
    gisAppealGuid: 'guid',
    gisAnswerText: 'Ответ',
    gisApplicantLastName: 'Сомова',
    gisAppealStatus: portalStatus,
    gisAnswerPretrialDebtNoticeId: status == null ? null : 52,
    gisAnswerPretrialStatus: status,
    gisAnswerPretrialDeadline: status == null ? null : '2027-01-03',
    gisAnswerPretrialEnabled: status != null,
    gisAnswerPretrialText: status == null ? null : stored,
    gisAnswerPretrialAttachmentId: status == null ? null : 111,
    gisAnswerPretrialPdfSha256: status == null ? null : _pdfSha,
  );
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        incidentServiceProvider.overrideWithValue(api),
        if (paymentApi != null) ...[
          dioProvider.overrideWithValue(paymentApi),
          serverReachabilityProvider.overrideWithBuild(
            (_, _) => ServerReachability.reachable,
          ),
          outboxSummaryProvider.overrideWith(
            (_) => Stream.value(const OutboxSummary()),
          ),
          outboxActiveItemsProvider.overrideWith((_) => Stream.value(const [])),
          outboxSyncActivityProvider.overrideWith((_) => const Stream.empty()),
        ],
        isOfflineProvider.overrideWithValue(offline),
        permissionStateProvider.overrideWithBuild(
          (_, _) => PermissionSnapshot(
            isLoaded: true,
            permissions: {
              PermissionKey.accountRead: canRead,
              PermissionKey.incidentUpdate: canEdit,
              PermissionKey.incidentRead: true,
              PermissionKey.legalCaseUpdate: canConfirm,
            },
          ),
        ),
        gisExecutorsProvider.overrideWith((_) async => <GisExecutor>[]),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: GisAppealCard(incident: inc)),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  return api;
}

SwitchListTile _switch(WidgetTester t) => t.widget(find.byKey(toggle));

bool _canSave(WidgetTester t) =>
    t
        .widget<FilledButton>(
          find.widgetWithText(FilledButton, 'Сохранить ответ'),
        )
        .onPressed !=
    null;

Future<void> _tap(WidgetTester t, String label) async {
  final target = find.text(label);
  await t.ensureVisible(target);
  await t.tap(target);
  await t.pumpAndSettle();
}

void main() {
  testWidgets('Без account.read нет финансов даже из кэша и нет запроса', (
    t,
  ) async {
    final api = await _open(t, canRead: false, status: 'draft');
    expect(find.byKey(toggle), findsNothing);
    expect(find.textContaining('009314'), findsNothing);
    expect(find.textContaining(stored), findsNothing);
    expect(api.previews, 0);
  });

  testWidgets('Без incident.update не меняет счёт и не создаёт PDF', (t) async {
    await _open(t, canEdit: false);
    expect(find.text('Сменить Л/С'), findsNothing);
    expect(_switch(t).onChanged, isNull);
    expect(_canSave(t), isFalse);
  });

  testWidgets('При погашении нельзя включить уведомление', (t) async {
    await _open(t, service: _Service()..amount = 0);
    expect(find.text('Задолженности нет (0,00 ₽)'), findsOneWidget);
    expect(_switch(t).onChanged, isNull);
    expect(
      find.byKey(const ValueKey('gis_pretrial_court_order')),
      findsNothing,
    );
  });

  testWidgets(
    'Экспорт и «Исполнено» не блокируют черновик и не означают вручение',
    (t) async {
      final api = await _open(t, status: 'exported', portalStatus: 'Исполнено');
      expect(find.textContaining('Вручение зафиксировано'), findsNothing);
      expect(
        find.textContaining('требуется отдельное подтверждение'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('gis_pretrial_confirm')), findsNothing);
      expect(
        find.byKey(const ValueKey('gis_pretrial_court_order')),
        findsOneWidget,
      );
      expect(_switch(t).onChanged, isNotNull);
      expect(api.records, isEmpty);
    },
  );

  testWidgets(
    'Из карточки ГИС открывается заявление по одному ЛС с учётом оплат и пеней',
    (t) async {
      final requests = <String, Map<String, dynamic>>{};
      final dio = Dio();
      addTearDown(dio.close);
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requests[options.path] = options.queryParameters;
            final data = switch (options.path) {
              '/payment-documents/periods' => ['2024-04-01'],
              '/payment-documents/' => {'items': [], 'total': 0},
              '/payment-documents/statistics' => <String, Object>{},
              _ => [],
            };
            handler.resolve(
              Response(requestOptions: options, statusCode: 200, data: data),
            );
          },
        ),
      );
      final api = await _open(t, status: 'sent', paymentApi: dio);
      await _tap(t, 'Подготовить заявление на судебный приказ');
      for (final path in [
        '/payment-documents/periods',
        '/payment-documents/',
        '/payment-documents/statistics',
      ]) {
        expect(requests[path]?['account_id'], account.id, reason: path);
      }
      expect(
        t
            .widget<PaymentDocumentsScreen>(find.byType(PaymentDocumentsScreen))
            .accountId,
        account.id,
      );
      expect(
        find.text('Заявление о вынесении судебного приказа'),
        findsOneWidget,
      );
      expect(find.text('Л/С 009314 · Сомова Анна'), findsOneWidget);
      expect(
        t
            .widget<SwitchListTile>(
              find.byKey(const ValueKey('court_order_exclude_payers')),
            )
            .value,
        isFalse,
      );
      expect(
        t
            .widget<SwitchListTile>(
              find.byKey(const ValueKey('court_order_monthly_jku_switch')),
            )
            .value,
        isTrue,
      );
      expect(
        t
            .widget<SwitchListTile>(
              find.widgetWithText(
                SwitchListTile,
                'Брать из базы автоматически',
              ),
            )
            .value,
        isTrue,
      );
      await _tap(t, 'Отмена');
      expect(api.records, isEmpty);
      expect(api.updates, isEmpty);
    },
  );

  testWidgets(
    'Факт отправки и вручение подтверждаются раздельно по версии и SHA-256',
    (t) async {
      final api = await _open(
        t,
        width: 320,
        status: 'exported',
        canConfirm: true,
      );
      for (final label in ['Подтвердить отправку', 'Подтвердить вручение']) {
        await _tap(t, label);
        final button = find.byKey(const ValueKey('gis_confirmation_commit'));
        expect(t.widget<FilledButton>(button).onPressed, isNull);
        await _tap(t, 'Сегодня');
        expect(t.widget<FilledButton>(button).onPressed, isNull);
        await t.enterText(
          find.byKey(const ValueKey('gis_confirmation_evidence')),
          'Квитанция № 72',
        );
        await t.pump();
        expect(t.widget<FilledButton>(button).onPressed, isNotNull);
        await _tap(t, 'Зафиксировать');
      }
      expect(api.records, [
        'sent/2026-12-14 00:00:00.000/Квитанция № 72/$_pdfSha/52/$version',
        'delivered/2026-12-14 00:00:00.000/Квитанция № 72/$_pdfSha/52/$version2',
      ]);
      expect(find.byKey(toggle), findsNothing);
      expect(find.byKey(const ValueKey('gis_pretrial_confirm')), findsNothing);
      expect(find.textContaining('Вручение зафиксировано'), findsWidgets);
    },
  );

  testWidgets(
    'При наличии несохранённых изменений нельзя подтверждать старый PDF',
    (t) async {
      await _open(t, status: 'draft', canConfirm: true);
      final button = find.byKey(const ValueKey('gis_pretrial_confirm'));
      expect(t.widget<TextButton>(button).onPressed, isNotNull);
      await _tap(t, '+30 дн.');
      expect(t.widget<TextButton>(button).onPressed, isNull);
    },
  );

  for (final code in ['applicant_is_org', 'collective_appeal']) {
    testWidgets('Блокировка отправки и пояснение для $code', (t) async {
      await _open(t, service: _Service()..warning = code);
      expect(find.text('Проверка $code'), findsOneWidget);
      expect(_switch(t).onChanged, isNull);
    });
  }

  testWidgets('Подтверждение несовпадения ФИО передаётся серверу', (t) async {
    final api = await _open(t, service: _Service()..warning = 'fio_mismatch');
    expect(find.text('Проверка fio_mismatch'), findsOneWidget);
    expect(_switch(t).onChanged, isNull);
    await t.tap(find.textContaining('Я сверил заявителя'));
    await t.pumpAndSettle();
    await _tap(t, 'Приложить уведомление к ответу');
    await _tap(t, 'Сохранить ответ');
    expect(api.updates.single.gisAnswerPretrialConfirmRecipient, isTrue);
  });

  testWidgets(
    'Превью, копирование с разделителем, срок и сохранение на 320px',
    (t) async {
      final api = await _open(t, width: 320);
      expect(find.textContaining('45 230,50 ₽'), findsOneWidget);
      await _tap(t, 'Приложить уведомление к ответу');
      expect(find.text('Предпросмотр PDF'), findsOneWidget);
      expect(find.text('Оплатить до 03.01.2027'), findsOneWidget);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      String? clipboard;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = call.arguments['text'] as String;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await _tap(t, 'Показать полный ответ');
      const full = 'Ответ$gisAnswerSeparator$notice';
      expect(find.text(full), findsOneWidget);
      await _tap(t, 'Копировать полный ответ');
      expect(clipboard, full);
      await _tap(t, '+30 дн.');
      expect(api.deadline, '2027-01-13');
      await _tap(t, 'Детализация долга по услугам');
      expect(find.textContaining('Без детализации'), findsOneWidget);
      await _tap(t, 'Сохранить ответ');
      expect(api.updateVersion, version);
      expect(api.updates.single.gisAnswerPretrialEnabled, isTrue);
      expect(api.updates.single.gisAnswerPretrialDeadline, '2027-01-13');
      expect(api.updates.single.gisAnswerPretrialIncludeBreakdown, isFalse);
      expect(
        api.updates.single.gisAnswerPretrialExpectedTextSha256,
        sha256.convert(utf8.encode('Без детализации')).toString(),
      );
      expect(api.updates.single.gisAnswerText, 'Ответ');
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('Счётчик учитывает разделитель и Unicode, предел ровно 10000', (
    t,
  ) async {
    final api = await _open(t);
    await _tap(t, 'Приложить уведомление к ответу');
    final body =
        'Я' * (10000 - notice.runes.length - gisAnswerSeparator.length);
    await t.enterText(find.byType(TextField), body);
    await t.pump();
    expect(find.textContaining('= 10000 / 10000'), findsOneWidget);
    expect(find.textContaining('Больше 4 000'), findsOneWidget);
    expect(_canSave(t), isTrue);
    await t.enterText(find.byType(TextField), '$body📌');
    await t.pump();
    expect(find.textContaining('Сократите ответ на 1 симв.'), findsOneWidget);
    expect(_canSave(t), isFalse);
    expect(api.previews, 1, reason: 'Ввод ответа не перезагружает сумму');
  });

  testWidgets('Снятие флажка снимает только уведомление', (t) async {
    final api = await _open(t, status: 'draft');
    await _tap(t, 'Приложить уведомление к ответу');
    expect(find.text('Предпросмотр PDF'), findsNothing);
    await _tap(t, 'Сохранить ответ');
    expect(api.updates.single.gisAnswerPretrialEnabled, isFalse);
    expect(api.updates.single.gisAnswerPretrialDeadline, isNull);
    expect(api.updates.single.gisAnswerPretrialExpectedTextSha256, isNull);
    expect(api.updates.single.gisAnswerText, 'Ответ');
  });

  testWidgets('Офлайн видна только сохранённая версия', (t) async {
    final api = await _open(t, status: 'draft', offline: true);
    expect(api.previews, 0);
    expect(_switch(t).onChanged, isNull);
    await _tap(t, 'Сохранённое уведомление');
    expect(find.text(stored), findsOneWidget);
    expect(find.textContaining('Нет связи'), findsOneWidget);
    expect(_canSave(t), isFalse);
  });

  testWidgets('Выгруженный оригинал нельзя заменить', (t) async {
    final api = await _open(t, status: 'delivered');
    expect(find.byKey(toggle), findsNothing);
    expect(find.text('Сменить Л/С'), findsNothing);
    expect(find.text('Открыть PDF'), findsOneWidget);
    expect(find.textContaining('не подтверждает прочтение'), findsOneWidget);
    await _tap(t, 'Сохранённое уведомление');
    expect(find.text(stored), findsOneWidget);
    await t.tap(find.text('Открыть PDF'));
    await t.pump();
    expect(api.pdfRequest, 'original/21/111/$_pdfSha');
  });

  testWidgets('Предпросмотр PDF передаёт срок и детализацию без сохранения', (
    t,
  ) async {
    final api = await _open(t);
    await _tap(t, 'Приложить уведомление к ответу');
    await _tap(t, '+15 дн.');
    await _tap(t, 'Детализация долга по услугам');
    await t.tap(find.text('Предпросмотр PDF'));
    await t.pump();
    expect(api.pdfRequest, 'preview/21/2026-12-29/false');
    expect(api.updates, isEmpty);
  });

  testWidgets('Копировать выгруженный ответ можно до изменения задолженности', (
    t,
  ) async {
    final api = await _open(
      t,
      status: 'sent',
      service: _Service()..text = stored,
    );
    final button = find.widgetWithText(TextButton, 'Копировать полный ответ');
    expect(t.widget<TextButton>(button).onPressed, isNotNull);
    api.stale = true;
    await t.tap(find.byTooltip('Обновить данные о долге'));
    await t.pumpAndSettle();
    expect(t.widget<TextButton>(button).onPressed, isNull);
  });

  testWidgets('Изменившаяся задолженность требует явного пересчёта', (t) async {
    final api = await _open(
      t,
      status: 'draft',
      service: _Service()..stale = true,
    );
    expect(_canSave(t), isFalse);
    await _tap(t, 'Обновить PDF и сумму');
    await _tap(t, 'Сохранить ответ');
    expect(api.updates.single.gisAnswerPretrialRegenerate, isTrue);
  });

  testWidgets(
    'Фоновая проверка долга сохраняет высоту и раскрытый ответ',
    (t) async {
      final api = await _open(t, status: 'draft', width: 1200);
      await t.enterText(find.byType(TextField), 'Новый ответ');
      await _tap(t, 'Показать полный ответ');
      const full = 'Новый ответ$gisAnswerSeparator$notice';
      final panel = find.byType(GisPretrialPanel);
      final size = t.getSize(panel);
      expect(_canSave(t), isTrue);
      expect(find.text(full), findsOneWidget);
      final request = api.pendingPreview = Completer<void>();
      final scope = ProviderScope.containerOf(
        t.element(find.byType(GisAppealCard)),
      );
      scope
          .read(realtimeEventBusProvider)
          .publish(
            RealtimeDomainEvent(
              entityType: 'cashier_operation',
              action: RealtimeAction.create,
              rawAction: 'create',
              receivedAt: DateTime.now(),
              entityData: {'account_id': account.id},
            ),
          );
      await t.pump();
      await t.pump(const Duration(milliseconds: 350));
      await t.pump();
      expect(api.previews, 2);
      expect(t.getSize(panel), size);
      expect(find.text(full), findsOneWidget);
      expect(find.textContaining('45 230,50 ₽'), findsOneWidget);
      expect(_canSave(t), isFalse);
      expect(_switch(t).onChanged, isNull);
      for (final label in [
        'Копировать полный ответ',
        'Предпросмотр PDF',
        'Сменить Л/С',
        'Подготовить заявление на судебный приказ',
      ]) {
        expect(
          t
              .widget<TextButton>(find.widgetWithText(TextButton, label))
              .onPressed,
          isNull,
          reason: label,
        );
      }
      request.complete();
      await t.pumpAndSettle();
      expect(t.getSize(panel), size);
      expect(find.text(full), findsOneWidget);
      expect(_canSave(t), isTrue);

      api.amount = 0;
      await t.tap(find.byTooltip('Обновить данные о долге'));
      await t.pumpAndSettle();
      expect(find.text('Задолженности нет (0,00 ₽)'), findsOneWidget);
      expect(find.text(full), findsNothing);
      expect(_canSave(t), isFalse);
      final settledSize = t.getSize(panel);
      final recheck = api.pendingPreview = Completer<void>();
      await t.tap(find.byTooltip('Обновить данные о долге'));
      await t.pump();
      await t.pump();
      expect(t.getSize(panel), settledSize);
      expect(find.text('Задолженности нет (0,00 ₽)'), findsOneWidget);
      expect(find.text('Показать полный ответ'), findsNothing);
      recheck.complete();
      await t.pumpAndSettle();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets('При смене пользователя старые данные сразу скрываются', (
    t,
  ) async {
    final api = await _open(t);
    final request = api.pendingPreview = Completer<void>();
    final scope = ProviderScope.containerOf(
      t.element(find.byType(GisAppealCard)),
    );
    scope.read(offlineIdentityProvider.notifier).state = (
      org: 20,
      user: 21,
      suffix: '_new',
      folder: 'new',
    );
    await t.pump();
    await t.pump();
    expect(api.previews, 2);
    expect(find.textContaining('009314'), findsNothing);
    expect(find.textContaining('45 230,50 ₽'), findsNothing);
    request.complete();
    await t.pumpAndSettle();
  });

  testWidgets('Ошибка проверки не запускает цикл повторных загрузок', (
    t,
  ) async {
    final api = await _open(t, status: 'draft', canConfirm: true);
    final request = api.pendingPreview = Completer<void>();
    final confirm = find.byKey(const ValueKey('gis_pretrial_confirm'));
    expect(t.widget<TextButton>(confirm).onPressed, isNotNull);
    await t.tap(find.byTooltip('Обновить данные о долге'));
    await t.pump();
    await t.pump();
    expect(t.widget<TextButton>(confirm).onPressed, isNull);
    request.completeError(Exception('Ошибка проверки'));
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 2));
    await t.pump();
    expect(api.previews, 2);
    expect(find.textContaining('Не удалось проверить долг'), findsOneWidget);
    expect(find.textContaining('009314'), findsNothing);
    expect(t.widget<TextButton>(confirm).onPressed, isNull);
    api.pendingPreview = null;
    await t.tap(find.byTooltip('Обновить данные о долге'));
    await t.pumpAndSettle();
    expect(api.previews, 3);
    expect(t.widget<TextButton>(confirm).onPressed, isNotNull);
  });

  testWidgets('После повторного изменения долга требуется новое согласование', (
    t,
  ) async {
    final api = await _open(
      t,
      status: 'draft',
      service: _Service()..stale = true,
    );
    await _tap(t, 'Обновить PDF и сумму');
    expect(_canSave(t), isTrue);
    api.text = 'Следующий расчёт с учётом новой оплаты';
    await t.tap(find.byTooltip('Обновить данные о долге'));
    await t.pumpAndSettle();
    expect(_canSave(t), isFalse);
    await _tap(t, 'Обновить PDF и сумму');
    await _tap(t, 'Сохранить ответ');
    expect(
      api.updates.single.gisAnswerPretrialExpectedTextSha256,
      sha256.convert(utf8.encode(api.text)).toString(),
    );
  });

  testWidgets('Привязка по поиску сохраняет набранный оператором ответ', (
    t,
  ) async {
    final api = await _open(t, service: _Service()..linked = false);
    await t.enterText(find.byType(TextField), 'Новый ответ');
    await t.pump();
    await _tap(t, 'Привязать Л/С');
    expect(find.textContaining('009314'), findsOneWidget);
    await t.enterText(find.byType(TextField).last, 'Сомова');
    await t.pump(const Duration(milliseconds: 400));
    await t.pumpAndSettle();
    expect(api.search, 'Сомова');
    await _tap(t, 'Л/С 009314 · Сомова Анна');
    await _tap(t, 'Привязать');
    expect(_switch(t).onChanged, isNotNull);
    await _tap(t, 'Сохранить ответ');
    expect(api.updates.single.gisAnswerText, 'Новый ответ');
    expect(api.updateVersion, version2);
  });

  testWidgets('Конфликт срока 409 не стирает местную правку', (t) async {
    final api = await _open(
      t,
      status: 'draft',
      service: _Service()..conflict = true,
    );
    await _tap(t, '+30 дн.');
    await _tap(t, 'Сохранить ответ');
    expect(find.text('Оплатить до 13.01.2027'), findsOneWidget);
    expect(_canSave(t), isFalse);
    await _tap(t, 'Оставить мой ввод');
    api.conflict = false;
    await _tap(t, 'Сохранить ответ');
    expect(api.updateVersion, version2);
    expect(api.updates.last.gisAnswerPretrialDeadline, '2027-01-13');
  });
}
