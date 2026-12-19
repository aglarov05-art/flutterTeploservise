import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/ai_report.dart';
import 'package:teploservice_flutter/models/incident_ai_reply.dart';
import 'package:teploservice_flutter/models/pulse_review.dart';
import 'package:teploservice_flutter/services/pulse_review_service.dart';
import 'package:teploservice_flutter/services/realtime_scopes.dart';

const _canonicalContracts = <String, dynamic>{
  'ai_report_ai': {
    'text': 'Собираемость за март 2026 года составила 91,4 %.',
    'style': 'analysis',
    'provider': 'google_chromium',
    'result_source': 'ai',
    'analysis_available': true,
    'warnings': <String>[],
  },
  'ai_report_local_fallback': {
    'text':
        'Текстовый анализ недоступен. Показаны локальные показатели отчёта.\n\nСобираемость — 91,4 %',
    'style': 'analysis',
    'provider': 'local',
    'result_source': 'local_fallback',
    'analysis_available': false,
    'warnings': [
      'Текстовый анализ недоступен. Показаны локальные показатели отчёта.',
    ],
  },
  'letter_gis_v2': {
    'session_id': 'c4a4f6c1-3b73-47db-8f91-88874f3c08fe',
    'version': 1,
    'ai_mode': true,
    'pulse_assistant': false,
    'can_refine': true,
    'can_refine_paragraph': true,
    'provider': 'google_chromium',
    'provider_used': 'google_chromium',
    'tone': 'official',
    'letter_text':
        'Уважаемый заявитель!\n\nОтвет по существу.\n\nС уважением,\nДиректор',
    'history': [
      {
        'version': 1,
        'ai_mode': true,
        'instruction': 'Сформировать ответ',
        'letter_text':
            'Уважаемый заявитель!\n\nОтвет по существу.\n\nС уважением,\nДиректор',
        'ai_comment': 'Черновик готов.',
        'suggested_actions': ['Короче'],
        'raw_fallback': false,
        'manually_edited': false,
        'warnings': <String>[],
      },
    ],
  },
  'letter_manual_starter': {
    'session_id': 'c4a4f6c1-3b73-47db-8f91-88874f3c08fe',
    'version': 1,
    'ai_mode': true,
    'pulse_assistant': false,
    'can_refine': false,
    'can_refine_paragraph': false,
    'provider': 'google_chromium',
    'provider_used': 'google_chromium',
    'model_used': 'pulse-v2-local',
    'tone': 'official',
    'letter_text': 'Заготовка для ручного ответа.',
    'history': [
      {
        'version': 1,
        'ai_mode': true,
        'instruction': 'Ручная подготовка ответа',
        'letter_text': 'Заготовка для ручного ответа.',
        'ai_comment': 'Превышен тайм-аут ИИ.',
        'suggested_actions': <String>[],
        'raw_fallback': false,
        'manually_edited': false,
        'warnings': ['Текстовый анализ недоступен.'],
      },
    ],
  },
  'pulse_review_queue': {
    'items': [
      {
        'id': 1,
        'organization_id': 7,
        'channel': 'dm',
        'conversation_id': 42,
        'group_chat_id': null,
        'message_ids': [101, 102],
        'decision_id': '0123456789abcdef01234567',
        'status': 'REGISTERED_PENDING',
        'reason': 'early_urgent_signal',
        'technical_error': null,
        'priority': 'P0',
        'accepted_by': null,
        'required_at': '2026-12-19T12:00:00Z',
        'registered_at': '2026-12-19T12:00:00Z',
        'available_at': '2026-12-19T12:00:00Z',
        'accepted_at': null,
        'completed_at': null,
        'age_seconds': 360,
        'sla_limit_seconds': 300,
        'sla_breached': true,
        'is_mine': false,
        'milestones': [
          {'state': 'REQUIRED', 'at': '2026-12-19T12:00:00Z'},
          {'state': 'REGISTERED', 'at': '2026-12-19T12:00:00Z'},
          {'state': 'AVAILABLE', 'at': '2026-12-19T12:00:00Z'},
        ],
      },
    ],
    'has_more': false,
  },
  'pulse_review_summary': {
    'open_count': 3,
    'pending_count': 2,
    'accepted_count': 1,
    'p0_count': 1,
    'p1_count': 1,
    'sla_breached_count': 1,
  },
};

void main() {
  test('AiReportResult парсит канонические контракты AI и local_fallback', () {
    final ai = AiReportResult.fromJson(
      (_canonicalContracts['ai_report_ai'] as Map).cast<String, dynamic>(),
    );
    expect(ai.provider, 'google_chromium');
    expect(ai.resultSource, 'ai');
    expect(ai.analysisAvailable, isTrue);
    expect(ai.isLocalFallback, isFalse);

    final local = AiReportResult.fromJson(
      (_canonicalContracts['ai_report_local_fallback'] as Map)
          .cast<String, dynamic>(),
    );
    expect(local.provider, 'local');
    expect(local.resultSource, 'local_fallback');
    expect(local.analysisAvailable, isFalse);
    expect(local.isLocalFallback, isTrue);
  });

  test('IncidentAiLetter парсит контракты GIS Pulse v2 и ручной заготовки', () {
    final gis = IncidentAiLetter.fromJson(
      (_canonicalContracts['letter_gis_v2'] as Map).cast<String, dynamic>(),
    );
    expect(gis.canRefine, isTrue);
    expect(gis.canRefineParagraph, isTrue);
    expect(gis.requiresAiMode, isTrue);

    final manual = IncidentAiLetter.fromJson(
      (_canonicalContracts['letter_manual_starter'] as Map)
          .cast<String, dynamic>(),
    );
    expect(manual.canRefine, isFalse);
    expect(manual.canRefineParagraph, isFalse);
    expect(manual.requiresAiMode, isFalse);
  });

  test(
    'PulseReviewTask, PulseReviewQueuePage и PulseReviewSummary парсят контракт и отбрасывают невалидный JSON',
    () {
      final page = PulseReviewQueuePage.fromJson(
        (_canonicalContracts['pulse_review_queue'] as Map)
            .cast<String, dynamic>(),
      );
      expect(page.hasMore, isFalse);
      expect(page.items, hasLength(1));
      final task = page.items.single;
      expect(task.id, 1);
      expect(task.organizationId, 7);
      expect(task.channel, 'dm');
      expect(task.chatId, 42);
      expect(task.messageIds, [101, 102]);
      expect(task.priority, PulseReviewPriority.p0);
      expect(task.status, PulseReviewStatus.registeredPending);
      expect(task.ageSeconds, 360);
      expect(task.slaLimitSeconds, 300);
      expect(task.slaBreached, isTrue);
      expect(task.isMine, isFalse);
      expect(task.milestones, hasLength(3));

      final summary = PulseReviewSummary.fromJson(
        (_canonicalContracts['pulse_review_summary'] as Map)
            .cast<String, dynamic>(),
      );
      expect(summary.openCount, 3);
      expect(summary.pendingCount, 2);
      expect(summary.acceptedCount, 1);
      expect(summary.p0Count, 1);
      expect(summary.p1Count, 1);
      expect(summary.slaBreachedCount, 1);
      expect(summary.hasUrgent, isTrue);

      expect(
        PulseReviewStatus.parse('ACCEPTED_IN_PROGRESS'),
        PulseReviewStatus.accepted,
      );
      expect(PulseReviewStatus.parse('ACCEPTED'), PulseReviewStatus.accepted);
      expect(
        () => PulseReviewSummary.fromJson({'open_count': -1}),
        throwsFormatException,
      );
      expect(
        () => PulseReviewTask.fromJson({
          'id': 1,
          'channel': 'dm',
          'message_ids': [1],
          'status': 'UNKNOWN_STATE',
        }),
        throwsFormatException,
      );
    },
  );

  test(
    'Все shared backend-фикстуры из pulse_v2_contracts.json строго соответствуют Flutter-моделям',
    () {
      final shared = File(
        '../teploservice-backend/tests/contracts/pulse_v2_contracts.json',
      );
      if (!shared.existsSync()) return;
      final data =
          (jsonDecode(shared.readAsStringSync()) as Map).cast<String, dynamic>();

      // 1. AiReportResult (valid & invalid cases)
      final aiReportSection =
          (data['ai_report_result'] as Map).cast<String, dynamic>();
      for (final entry in aiReportSection.entries) {
        if (entry.key == 'invalid_payloads') {
          for (final bad in (entry.value as List).cast<Map>()) {
            final payload = (bad['payload'] as Map).cast<String, dynamic>();
            expect(
              () => AiReportResult.fromJson(payload),
              throwsFormatException,
              reason: 'Case ${bad['case']} must throw FormatException',
            );
          }
          continue;
        }
        final spec = (entry.value as Map).cast<String, dynamic>();
        final parsed = AiReportResult.fromJson(
          (spec['payload'] as Map).cast<String, dynamic>(),
        );
        final expected = (spec['expected'] as Map).cast<String, dynamic>();
        expect(parsed.isLocalFallback, expected['is_local_fallback']);
        expect(parsed.provider, expected['provider']);
        expect(parsed.resultSource, expected['result_source']);
        expect(parsed.analysisAvailable, expected['analysis_available']);
      }

      // 2. LetterResponse -> IncidentAiDraft & IncidentAiLetter
      final letterSection =
          (data['letter_response'] as Map).cast<String, dynamic>();
      for (final entry in letterSection.entries) {
        final spec = (entry.value as Map).cast<String, dynamic>();
        final payload = (spec['payload'] as Map).cast<String, dynamic>();
        final expected = (spec['expected'] as Map).cast<String, dynamic>();
        final draft = IncidentAiDraft.fromJson(payload);
        final letter = draft.letter!;
        expect(letter.canRefine, expected['can_refine'], reason: entry.key);
        expect(
          letter.canRefineParagraph,
          expected['can_refine_paragraph'],
          reason: entry.key,
        );
        expect(
          letter.requiresAiMode,
          expected['requires_ai_mode'],
          reason: entry.key,
        );
      }

      // 3. PulseReview SLA limits, queue, summary, transitions
      final reviewSection =
          (data['pulse_review'] as Map).cast<String, dynamic>();
      final slaLimits =
          (reviewSection['sla_limits_seconds'] as Map).cast<String, dynamic>();
      expect(PulseReviewPriority.p0.defaultSlaLimitSeconds, slaLimits['P0']);
      expect(PulseReviewPriority.p1.defaultSlaLimitSeconds, slaLimits['P1']);
      expect(PulseReviewPriority.p2.defaultSlaLimitSeconds, slaLimits['P2']);
      expect(PulseReviewPriority.p3.defaultSlaLimitSeconds, slaLimits['P3']);
      expect(PulseReviewPriority.p4.defaultSlaLimitSeconds, slaLimits['P4']);

      final queue = PulseReviewQueuePage.fromJson(
        (reviewSection['queue_response'] as Map).cast<String, dynamic>(),
      );
      expect(queue.items, hasLength(2));
      expect(queue.items.first.priority, PulseReviewPriority.p0);
      expect(queue.items.first.slaBreached, isTrue);
      expect(queue.items.last.status, PulseReviewStatus.accepted);
      expect(queue.items.last.isMine, isTrue);

      final summary = PulseReviewSummary.fromJson(
        (reviewSection['summary_response'] as Map).cast<String, dynamic>(),
      );
      expect(summary.openCount, 2);
      expect(summary.pendingCount, 1);
      expect(summary.acceptedCount, 1);
      expect(summary.p0Count, 1);
      expect(summary.p1Count, 1);
      expect(summary.slaBreachedCount, 1);

      final transitions =
          (reviewSection['transitions'] as Map).cast<String, dynamic>();
      final accepted = PulseReviewTask.fromJson(
        (transitions['accept_response'] as Map).cast<String, dynamic>(),
      );
      expect(accepted.status, PulseReviewStatus.accepted);
      expect(accepted.isMine, isTrue);

      final released = PulseReviewTask.fromJson(
        (transitions['release_response'] as Map).cast<String, dynamic>(),
      );
      expect(released.status, PulseReviewStatus.registeredPending);
      expect(released.acceptedBy, isNull);
      expect(released.acceptedAt, isNull);

      final completed = PulseReviewTask.fromJson(
        (transitions['complete_response'] as Map).cast<String, dynamic>(),
      );
      expect(completed.status, PulseReviewStatus.completed);
      expect(completed.slaBreached, isFalse);
      expect(completed.completedAt, isNotNull);

      // Additive Wave 4/5 complete & release-stale responses parse cleanly.
      final completedWithResume = PulseReviewTask.fromJson({
        ...(transitions['complete_response'] as Map).cast<String, dynamic>(),
        'bot_resumed': true,
      });
      expect(completedWithResume.status, PulseReviewStatus.completed);
      if (transitions.containsKey('complete_with_resume_bot_response')) {
        final resumeMap =
            (transitions['complete_with_resume_bot_response'] as Map)
                .cast<String, dynamic>();
        final parsedResume = PulseReviewTask.fromJson(resumeMap);
        expect(parsedResume.status, PulseReviewStatus.completed);
        expect(resumeMap['bot_resumed'], isTrue);
      }
      if (transitions.containsKey('release_stale_response')) {
        final staleMap = (transitions['release_stale_response'] as Map)
            .cast<String, dynamic>();
        final parsedStale = PulseReviewReleaseStaleResult.fromJson(staleMap);
        expect(parsedStale.releasedCount, staleMap['released_count']);
        expect(parsedStale.releasedIds, [101]);
      }

      final realtime = (reviewSection['realtime'] as Map)
          .cast<String, dynamic>();
      expect(
        realtimePointScope(realtime['table'] as String),
        realtime['scope'],
      );
      expect(
        realtimeHttpPrefixes(realtime['scope'] as String),
        contains('/whatsapp/pulse/reviews'),
      );
    },
  );
}
