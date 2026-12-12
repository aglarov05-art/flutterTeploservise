import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/screens/account_dossier_360_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';

class _StubAdapter implements HttpClientAdapter {
  final dynamic Function(RequestOptions options) handler;

  _StubAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final payload = handler(options);
    return ResponseBody.fromString(
      jsonEncode(payload),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _AllowAllPermissions extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() {
    return const PermissionSnapshot(
      permissions: {
        PermissionKey.accountRead: true,
        PermissionKey.accountUpdate: true,
        PermissionKey.residentDossierRead: true,
      },
      isLoaded: true,
      isAdmin: true,
    );
  }
}

void main() {
  testWidgets(
    'AccountDossier360Screen: оплаты, доп. контакты ГИС, частота и полный текст жалоб, действия и синхронизация',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      bool enrichCalled = false;
      String? otherResidentAction;

      final adapter = _StubAdapter((opts) {
        if (opts.path.endsWith('/possible-residents/action') &&
            opts.method == 'POST') {
          otherResidentAction = (opts.data as Map)['action']?.toString();
          return {'ok': true, 'possible_other_residents': const []};
        }
        if (opts.path.endsWith('/gis/appeals/enrich-accounts') &&
            opts.method == 'POST') {
          enrichCalled = true;
          return {
            'scanned': 5,
            'accounts_matched': 4,
            'accounts_enriched': 2,
            'fields_filled': {'phone': 2, 'email': 1},
          };
        }
        if (opts.path.contains('/accounts/42/dossier-360')) {
          return {
            'account': {
              'id': 42,
              'account_number': 'ACC-042',
              'fio': 'Магомедов Мурад Магомедович',
              'address': 'ул. Ленина, д. 10, кв. 12',
              'phone': '+79281112233',
              'phone_display': '+7 (928) 111-22-33',
              'email': 'murad@example.com',
              'area': 64.0,
              'residents_count': 3,
              'extra_phones': [
                {
                  'id': 9,
                  'account_id': 42,
                  'phone': '+79882223344',
                  'phone_display': '+7 (988) 222-33-44',
                  'canonical_phone': '79882223344',
                  'relation_type': 'relative',
                  'relation_label': 'Родственник',
                  'label': 'ГИС ЖКХ: Алиева Фатима',
                  'note': 'Из обращения ГИС ЖКХ №50-2026-0002',
                },
              ],
              'possible_other_residents': [
                {
                  'fio': 'Сидорова Елена Петровна',
                  'phone': '+79285550022',
                  'appeals_count': 2,
                  'note': 'Возможно проживает другой человек',
                },
              ],
            },
            'resident_profile': {
              'exists': true,
              'review_status': 'draft',
              'snils': '112-233-445 95',
              'inn': '500100732259',
              'court_ready': false,
              'missing_court_fields': ['birth_date', 'passport'],
              'missing_court_labels': ['Дата рождения', 'Паспорт'],
            },
            'payment_discipline': {
              'status_code': 'chronic_debtor',
              'status_label': 'Хронический неплательщик',
              'current_debt': 20000.0,
              'latest_period': 'Декабрь 2026',
              'total_charged_12m': 12000.0,
              'total_paid_12m': 2000.0,
              'collection_rate_12m': 16.7,
              'months_analyzed': 6,
              'months_with_payment_12m': 1,
              'consecutive_unpaid_months': 4,
              'last_payment_date': '2026-08-15',
              'last_payment_amount': 2000.0,
              'monthly_history': [
                {
                  'id': 1,
                  'period_date': '2026-12-01',
                  'period_label': 'Декабрь 2026',
                  'debt_start': 18000.0,
                  'charged': 2000.0,
                  'paid': 0.0,
                  'recalc': 0.0,
                  'debt_end': 20000.0,
                },
              ],
              'recent_payments': [
                {
                  'date': '2026-08-15',
                  'amount': 2000.0,
                  'source': 'cashier',
                  'source_label': 'Касса',
                  'service': 'Отопление',
                },
              ],
            },
            'appeals_summary': {
              'total_count': 2,
              'last_12m_count': 2,
              'last_90d_count': 2,
              'open_count': 1,
              'resolved_count': 1,
              'answered_count': 1,
              'collective_count': 0,
              'avg_per_month': 1.0,
              'avg_days_between': 28.0,
              'activity_level': 'high',
              'activity_label': 'Частый жалобщик',
              'first_appeal_date': '2026-11-10T00:00:00+00:00',
              'last_appeal_date': '2026-12-08T00:00:00+00:00',
              'top_themes': [
                {'theme': 'Некачественное отопление', 'count': 2},
              ],
            },
            'appeals': [
              {
                'id': 101,
                'gis_appeal_number': 'ГИС-101',
                'appeal_date': '2026-12-08T00:00:00+00:00',
                'title': 'Некачественное отопление (ГИС-101)',
                'theme': 'Некачественное отопление',
                'status': 'open',
                'gis_appeal_status': 'В работе',
                'applicant_fio': 'Магомедов Мурад Магомедович',
                'applicant_phone': '+79281112233',
                'applicant_phone_display': '+7 (928) 111-22-33',
                'applicant_email': 'murad@example.com',
                'text':
                    'Полный текст жалобы жильца: батареи в квартире холодные с 1 декабря, требую комиссию и перерасчёт по ПП РФ 354.',
                'answer_text':
                    'Ответ УК: комиссия назначена на 10 декабря, выполнен перерасчёт.',
                'answer_executor_name': 'Инженер Петров',
              },
            ],
            'org_actions': {
              'legal_case': {
                'stage': 'court_filed',
                'stage_label': 'В суд направлен материал',
                'recovery_status': 'unrecovered',
                'recovery_label': 'Не взыскано',
                'court_name': 'Судебный участок № 1',
                'case_number': '2-456/2026',
                'claimed_principal': 20000.0,
              },
              'promises_summary': {
                'total': 1,
                'fulfilled': 0,
                'broken': 1,
                'pending': 0,
              },
              'promises': [
                {
                  'id': 5,
                  'promised_date': '2026-11-20',
                  'promised_amount': 10000.0,
                  'status': 'broken',
                  'note': 'Обещал после зарплаты',
                },
              ],
              'debt_notices_count': 1,
              'debt_notices': [
                {
                  'id': 3,
                  'notice_type': 'pretrial',
                  'status': 'sent',
                  'debt_amount': 18000.0,
                  'issued_date': '2026-11-01',
                  'note': 'Претензия почтой',
                },
              ],
              'whatsapp_dialogs': [
                {
                  'id': 77,
                  'phone': '+79281112233',
                  'phone_display': '+7 (928) 111-22-33',
                  'state': 'bot_active',
                  'messages_count': 4,
                  'last_message_text': 'А куда оплачивать?',
                },
              ],
              'recalcs': [
                {
                  'id': 9,
                  'date': '2026-10-05',
                  'service': 'Отопление',
                  'amount': -350.0,
                  'note': 'Недогрев',
                },
              ],
              'timeline': [
                {
                  'type': 'gis_appeal',
                  'date': '2026-12-08T00:00:00+00:00',
                  'title': 'Обращение ГИС ЖКХ: Некачественное отопление',
                  'subtitle': 'Полный текст жалобы жильца...',
                  'badge': 'В работе',
                  'ref_id': 101,
                },
              ],
            },
          };
        }
        return {};
      });

      final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'))
        ..httpClientAdapter = adapter;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            dioProvider.overrideWithValue(dio),
            permissionStateProvider.overrideWith(_AllowAllPermissions.new),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const AccountDossier360Screen(
              accountId: 42,
              accountTitle: 'Л/С ACC-042',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Вкладка «Обзор и оплаты» + карточка «Возможно проживает другой человек»
      expect(find.byKey(const Key('dossier360_hero_card')), findsOneWidget);
      expect(
        find.byKey(const Key('dossier360_possible_other_residents_card')),
        findsOneWidget,
      );
      expect(find.text('Сидорова Елена Петровна'), findsOneWidget);
      await tester.tap(
        find.byKey(
          const Key('dossier360_apply_other_fio_Сидорова Елена Петровна'),
        ),
      );
      await tester.pumpAndSettle();
      expect(otherResidentAction, 'apply_fio');
      expect(find.text('Магомедов Мурад Магомедович'), findsOneWidget);
      expect(find.text('Хронический неплательщик'), findsWidgets);
      expect(find.text('murad@example.com'), findsOneWidget);
      expect(find.textContaining('ГИС ЖКХ: Алиева Фатима'), findsOneWidget);
      expect(find.textContaining('112-233-445 95'), findsOneWidget);
      expect(find.textContaining('500100732259'), findsOneWidget);

      // 2. Переходим во вкладку «Жалобы ГИС (2)» -> видим частоту, полный текст жалобы и ответ организации
      await tester.tap(find.text('Жалобы ГИС (2)'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('dossier360_appeals_summary_card')),
        findsOneWidget,
      );
      expect(find.textContaining('раз в 28 дн.'), findsOneWidget);
      expect(
        find.textContaining(
          'Полный текст жалобы жильца: батареи в квартире холодные с 1 декабря',
        ),
        findsOneWidget,
      );
      expect(
        find.textContaining('комиссия назначена на 10 декабря'),
        findsOneWidget,
      );

      // 3. Переходим во вкладку «Действия (1)» -> видим суд, обещания (на русском), претензии, перерасчёты, WhatsApp и хронологию
      await tester.tap(find.text('Действия (1)'));
      await tester.pumpAndSettle();
      expect(find.text('2-456/2026'), findsOneWidget);
      expect(find.textContaining('Обещал после зарплаты'), findsOneWidget);
      expect(find.text('Нарушено'), findsOneWidget);
      expect(find.textContaining('Претензия почтой'), findsOneWidget);
      await tester.drag(find.byType(ListView), const Offset(0, -500));
      await tester.pumpAndSettle();
      expect(find.textContaining('Недогрев'), findsOneWidget);
      expect(find.textContaining('А куда оплачивать?'), findsOneWidget);
      expect(find.byKey(const Key('dossier360_timeline_card')), findsOneWidget);

      // 4. Кнопка «Подтянуть данные из всех обращений ГИС ЖКХ» вызывает POST /gis/appeals/enrich-accounts
      await tester.tap(find.byKey(const Key('dossier360_enrich_btn')));
      await tester.pumpAndSettle();
      expect(enrichCalled, isTrue);

      // 5. Узкий мобильный экран (360x800) — без RenderFlex overflow на всех 3 вкладках
      tester.view.physicalSize = const Size(360, 800);
      await tester.pumpAndSettle();
      final scrollable = tester.state<ScrollableState>(find.byType(Scrollable).first);
      scrollable.position.jumpTo(0);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.scrollUntilVisible(
        find.byKey(const Key('dossier360_tabs')),
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Обзор и оплаты'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Жалобы ГИС (2)'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Действия (1)'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}
