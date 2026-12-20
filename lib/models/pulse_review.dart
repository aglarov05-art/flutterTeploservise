enum PulseReviewPriority {
  p0('P0', 'Критический'),
  p1('P1', 'Срочный'),
  p2('P2', 'Высокий'),
  p3('P3', 'Обычный'),
  p4('P4', 'Низкий');

  const PulseReviewPriority(this.apiValue, this.label);

  final String apiValue;
  final String label;

  int get rank => index;

  int get defaultSlaLimitSeconds => switch (this) {
    PulseReviewPriority.p0 => 300,
    PulseReviewPriority.p1 => 900,
    PulseReviewPriority.p2 => 3600,
    PulseReviewPriority.p3 || PulseReviewPriority.p4 => 14400,
  };

  static PulseReviewPriority? parse(Object? raw) {
    if (raw == null) return null;
    final normalized = raw.toString().trim().toUpperCase();
    for (final value in values) {
      if (value.apiValue == normalized) return value;
    }
    return null;
  }
}

enum PulseReviewStatus {
  registeredPending('REGISTERED_PENDING', 'Ожидает'),
  accepted('ACCEPTED', 'В работе'),
  completed('COMPLETED', 'Завершено');

  const PulseReviewStatus(this.apiValue, this.label);

  final String apiValue;
  final String label;

  static PulseReviewStatus parse(Object? raw) {
    final normalized = raw?.toString().trim().toUpperCase();
    if (normalized == 'ACCEPTED_IN_PROGRESS') {
      return PulseReviewStatus.accepted;
    }
    for (final value in values) {
      if (value.apiValue == normalized) return value;
    }
    throw FormatException('Unsupported PulseReview status: $raw');
  }
}

class PulseReviewMilestone {
  const PulseReviewMilestone({required this.state, required this.at});

  final String state;
  final DateTime at;

  factory PulseReviewMilestone.fromJson(Map<String, dynamic> json) {
    final state = (json['state'] as String? ?? '').trim();
    final rawAt = json['at'] as String?;
    if (state.isEmpty || rawAt == null || rawAt.trim().isEmpty) {
      throw const FormatException('Invalid PulseReviewMilestone');
    }
    return PulseReviewMilestone(
      state: state,
      at: DateTime.parse(rawAt).toUtc(),
    );
  }
}

enum HazardResult {
  inspection('not_confirmed', 'Проверили на месте, угроза не подтвердилась'),
  repair('eliminated', 'Устранили неисправность и проверили результат'),
  isolation('secured', 'Изолировали опасный участок и проверили защиту'),
  evacuation('people_safe', 'Людей вывели из опасной зоны и проверили их безопасность');

  const HazardResult(this.outcome, this.label);
  final String outcome;
  final String label;
}

class PulseHazard {
  PulseHazard.fromJson(Map<String, dynamic> data)
      : id = data['id'] as int,
        sourceId = data['source_id'] as int,
        ordinal = data['ordinal'] as int,
        revision = data['revision'] as int,
        previousId = data['previous_id'] as int?,
        canReopen = data['can_reopen'] == true,
        state = data['state'] as String,
        mechanism = data['mechanism'] as String,
        choices = List.unmodifiable((data['choices'] as List)
            .map((key) => HazardResult.values.byName(key as String))) {
    if (id < 1 || revision < 1 || sourceId < 1 || ordinal < 1 ||
        (!isOpen && !HazardResult.values.any((v) => v.outcome == state)) ||
        isOpen != choices.isNotEmpty) {
      throw const FormatException('Invalid safety event');
    }
  }

  final int id, sourceId, ordinal, revision;
  final int? previousId;
  final bool canReopen;
  final String state, mechanism;
  final List<HazardResult> choices;

  bool get isOpen => state == 'reported' || state == 'suspected';
  String get label => switch (mechanism) {
    'fire' => 'Признаки возгорания',
    'gas' || 'possible_leak' => 'Возможная утечка газа',
    'entrapment' || 'trapped' || 'lift_entrapment' => 'Блокировка людей',
    'occupant_distress' || 'request_for_rescue' => 'Возможна необходимость спасения',
    'injury' || 'injured' || 'personal_injury' || 'breathing' ||
    'unresponsive' || 'personal_danger' => 'Угроза человеку',
    'arc' || 'electric_contact' || 'unbound_contact' ||
    'unbound_arc' => 'Опасность поражения током',
    'fall' || 'instability' || 'unbound_motion' => 'Опасность падения',
    'scalding' || 'heat_exposure' => 'Опасность ожога',
    'opening' => 'Открытый проём',
    'access' => 'Перекрытый проход',
    _ => 'Требуется проверка угрозы',
  };
}

class PulseOperatorDraft {
  const PulseOperatorDraft({
    this.body,
    required this.urgent,
    this.issues = const [],
    this.unknowns = const [],
  });

  final String? body;
  final bool urgent;
  final List<String> issues;
  final List<String> unknowns;

  factory PulseOperatorDraft.fromJson(Map<String, dynamic> json) {
    final urgent = json['urgent'] == true;
    if (json['status'] != 'draft') return PulseOperatorDraft(urgent: urgent);
    final body = (json['draft'] as String).trim();
    if (body.isEmpty) throw const FormatException('Пустой черновик');
    return PulseOperatorDraft(
      body: body,
      urgent: urgent,
      issues: List<String>.from(json['issues'] as List),
      unknowns: List<String>.from(json['unknowns'] as List),
    );
  }
}

class PulseReviewTask {
  PulseReviewTask({
    required this.id,
    this.organizationId,
    required this.channel,
    this.conversationId,
    this.groupChatId,
    int? chatId,
    required List<int> messageIds,
    this.decisionId,
    this.priority,
    required this.reason,
    this.technicalError,
    required this.status,
    this.acceptedBy,
    this.requiredAt,
    this.registeredAt,
    this.availableAt,
    this.acceptedAt,
    this.completedAt,
    required this.ageSeconds,
    this.slaLimitSeconds,
    required this.slaBreached,
    required this.isMine,
    this.canDraft = false,
    this.canResumeBot = true,
    List<PulseHazard> hazards = const [],
    List<PulseReviewMilestone> milestones = const [],
  }) : chatId = chatId ?? conversationId ?? groupChatId,
       hazards = List.unmodifiable(hazards),
       messageIds = List<int>.unmodifiable(messageIds),
       milestones = List<PulseReviewMilestone>.unmodifiable(milestones);

  final int id;
  final int? organizationId;
  final String channel;
  final int? conversationId;
  final int? groupChatId;
  final int? chatId;
  final List<int> messageIds;
  final String? decisionId;
  final PulseReviewPriority? priority;
  final String reason;
  final String? technicalError;
  final PulseReviewStatus status;
  final int? acceptedBy;
  final DateTime? requiredAt;
  final DateTime? registeredAt;
  final DateTime? availableAt;
  final DateTime? acceptedAt;
  final DateTime? completedAt;
  final int ageSeconds;
  final int? slaLimitSeconds;
  final bool slaBreached;
  final bool isMine;
  final bool canDraft;
  final bool canResumeBot;
  final List<PulseHazard> hazards;
  final List<PulseReviewMilestone> milestones;

  bool get isOpen => status != PulseReviewStatus.completed;
  bool get isPending => status == PulseReviewStatus.registeredPending;
  bool get isAccepted => status == PulseReviewStatus.accepted;
  bool get isCompleted => status == PulseReviewStatus.completed;
  String? get priorityCode => priority?.apiValue;

  String get channelLabel => switch (channel) {
    'dm' => 'Личный чат',
    'direct' => 'Ответ в группе',
    'digest' => 'Сводка группы',
    _ => channel,
  };

  String get reasonLabel => switch (reason) {
    'early_urgent_signal' => 'Срочный сигнал (до ответа ИИ)',
    'safety_escalation' || 'urgent_safety' => 'Аварийная или опасная ситуация',
    'jkh_complaint_in_dm' => 'Критическая жалоба ЖКХ',
    'dispute_or_threat' => 'Спорная ситуация или жалоба',
    'operator_request' => 'Запрос оператора',
    'unresolved_goal' => 'Неполный ответ — нужна проверка',
    'needs_operator' => 'Требуется разбор специалистом',
    'supervised_review' => 'Требуется ответ сотрудника',
    'worker_error' => 'Ошибка автоматической обработки',
    'stale_outbox' => 'Черновик устарел до отправки',
    'delivery_unknown' =>
      'Доставка не подтверждена. Перед ответом проверьте чат.',
    'delivery_failed' || 'invalid_mentions' => 'Сбой доставки в WhatsApp',
    'downtime_catchup' => 'Пропущенные сообщения после простоя',
    'long_input' || 'input_overflow' => 'Слишком длинное обращение',
    _ => reason.isEmpty ? 'Требуется проверка' : reason,
  };

  String get ageLabel {
    if (ageSeconds < 60) return '$ageSeconds с';
    final minutes = ageSeconds ~/ 60;
    if (minutes < 60) return '$minutes мин';
    final hours = minutes ~/ 60;
    final remMinutes = minutes % 60;
    if (hours < 24) {
      return remMinutes == 0 ? '$hours ч' : '$hours ч $remMinutes мин';
    }
    final days = hours ~/ 24;
    final remHours = hours % 24;
    return remHours == 0 ? '$days д' : '$days д $remHours ч';
  }

  static DateTime? _parseDate(Object? value) {
    if (value == null) return null;
    if (value is! String || value.trim().isEmpty) {
      throw FormatException('Invalid timestamp: $value');
    }
    return DateTime.parse(value).toUtc();
  }

  static int? _parseOptionalInt(Object? value, {bool allowZero = true}) {
    if (value == null) return null;
    if (value is! int) throw FormatException('Expected int, got $value');
    if (allowZero ? value < 0 : value <= 0) {
      throw FormatException('Out-of-range int: $value');
    }
    return value;
  }

  factory PulseReviewTask.fromJson(Map<String, dynamic> json) {
    final id = _parseOptionalInt(json['id'], allowZero: false);
    final channel = (json['channel'] as String? ?? '').trim();
    if (id == null || channel.isEmpty) {
      throw const FormatException('Missing required PulseReviewTask fields');
    }
    final rawMessageIds = json['message_ids'];
    if (rawMessageIds is! List) {
      throw const FormatException('message_ids must be a list');
    }
    final messageIds = <int>[];
    for (final item in rawMessageIds) {
      if (item is! int || item <= 0) {
        throw FormatException('Invalid message_id: $item');
      }
      messageIds.add(item);
    }
    final rawPriority = json['priority'];
    final priority = PulseReviewPriority.parse(rawPriority);
    if (rawPriority != null &&
        rawPriority.toString().trim().isNotEmpty &&
        priority == null) {
      throw FormatException('Unknown priority: $rawPriority');
    }
    final status = PulseReviewStatus.parse(json['status']);
    final requiredAt = _parseDate(json['required_at']);
    final registeredAt = _parseDate(json['registered_at']);
    final availableAt = _parseDate(json['available_at']);
    final acceptedAt = _parseDate(json['accepted_at']);
    final completedAt = _parseDate(json['completed_at']);

    final rawAge = _parseOptionalInt(json['age_seconds']);
    final baseTime = registeredAt ?? requiredAt;
    final computedAge = baseTime == null
        ? 0
        : DateTime.now().toUtc().difference(baseTime).inSeconds.clamp(0, 1 << 31);
    final ageSeconds = rawAge ?? computedAge;

    final slaLimitSeconds =
        _parseOptionalInt(json['sla_limit_seconds'], allowZero: false) ??
        priority?.defaultSlaLimitSeconds ??
        14400;
    final rawBreached = json['sla_breached'];
    final slaBreached = rawBreached is bool
        ? rawBreached
        : (status != PulseReviewStatus.completed &&
              ageSeconds > slaLimitSeconds);

    final rawMilestones = json['milestones'] as List? ?? const [];
    final milestones = <PulseReviewMilestone>[
      for (final item in rawMilestones)
        if (item is Map)
          PulseReviewMilestone.fromJson(item.cast<String, dynamic>()),
    ];

    final hazards = [
      for (final item in json['hazards'] as List? ?? const [])
        PulseHazard.fromJson((item as Map).cast<String, dynamic>()),
    ];
    if (hazards.any((h) => !messageIds.contains(h.sourceId)) ||
        hazards.map((h) => h.id).toSet().length != hazards.length) {
      throw const FormatException('Invalid safety event source');
    }
    return PulseReviewTask(
      id: id,
      hazards: hazards,
      organizationId: _parseOptionalInt(json['organization_id'], allowZero: false),
      channel: channel,
      conversationId: _parseOptionalInt(json['conversation_id'], allowZero: false),
      groupChatId: _parseOptionalInt(json['group_chat_id'], allowZero: false),
      chatId: _parseOptionalInt(json['chat_id'], allowZero: false),
      messageIds: messageIds,
      decisionId: json['decision_id'] as String?,
      priority: priority,
      reason: (json['reason'] as String? ?? '').trim(),
      technicalError: (json['technical_error'] as String?)?.trim(),
      status: status,
      acceptedBy: _parseOptionalInt(json['accepted_by'], allowZero: false),
      requiredAt: requiredAt,
      registeredAt: registeredAt,
      availableAt: availableAt,
      acceptedAt: acceptedAt,
      completedAt: completedAt,
      ageSeconds: ageSeconds,
      slaLimitSeconds: slaLimitSeconds,
      slaBreached: slaBreached,
      isMine: json['is_mine'] == true,
      canDraft: json['can_draft'] == true,
      canResumeBot: json['can_resume_bot'] != false,
      milestones: milestones,
    );
  }
}

class PulseReviewSummary {
  const PulseReviewSummary({
    required this.openCount,
    required this.pendingCount,
    required this.acceptedCount,
    required this.p0Count,
    required this.p1Count,
    required this.slaBreachedCount,
  });

  static const empty = PulseReviewSummary(
    openCount: 0,
    pendingCount: 0,
    acceptedCount: 0,
    p0Count: 0,
    p1Count: 0,
    slaBreachedCount: 0,
  );

  final int openCount;
  final int pendingCount;
  final int acceptedCount;
  final int p0Count;
  final int p1Count;
  final int slaBreachedCount;

  bool get hasUrgent => p0Count > 0 || slaBreachedCount > 0;

  static int _reqInt(Map<String, dynamic> json, String key) {
    final value = json[key];
    if (value is! int || value < 0) {
      throw FormatException('Invalid summary counter $key: $value');
    }
    return value;
  }

  factory PulseReviewSummary.fromJson(Map<String, dynamic> json) =>
      PulseReviewSummary(
        openCount: _reqInt(json, 'open_count'),
        pendingCount: _reqInt(json, 'pending_count'),
        acceptedCount: _reqInt(json, 'accepted_count'),
        p0Count: _reqInt(json, 'p0_count'),
        p1Count: _reqInt(json, 'p1_count'),
        slaBreachedCount: _reqInt(json, 'sla_breached_count'),
      );
}

class PulseReviewQueuePage {
  PulseReviewQueuePage({
    required List<PulseReviewTask> items,
    required this.hasMore,
    this.total,
    this.summary,
  }) : items = List<PulseReviewTask>.unmodifiable(items);

  final List<PulseReviewTask> items;
  final bool hasMore;
  final int? total;
  final PulseReviewSummary? summary;

  factory PulseReviewQueuePage.fromJson(Map<String, dynamic> json) {
    final rawItems = json['items'];
    if (rawItems is! List) {
      throw const FormatException('PulseReview queue items must be a list');
    }
    final items = rawItems
        .map((item) {
          if (item is! Map) {
            throw const FormatException('PulseReview item must be a map');
          }
          return PulseReviewTask.fromJson(item.cast<String, dynamic>());
        })
        .toList(growable: false);
    final rawSummary = json['summary'];
    return PulseReviewQueuePage(
      items: items,
      hasMore: json['has_more'] == true,
      total: json['total'] is int ? json['total'] as int : null,
      summary: rawSummary is Map
          ? PulseReviewSummary.fromJson(rawSummary.cast<String, dynamic>())
          : null,
    );
  }
}
