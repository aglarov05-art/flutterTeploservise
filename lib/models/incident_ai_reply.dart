import 'package:uuid/uuid.dart';

import '../utils/pulse_ai.dart';
import 'pulse_query_result.dart';

enum IncidentAiEngine {
  browser('google_chromium', pulseAiName),
  auto('auto', 'Авто'),
  gemini('gemini_api', 'Gemini 3.8'),
  gigaChat('gigachat', 'GigaChat'),
  groq('groq', 'Groq');

  const IncidentAiEngine(this.id, this.title);
  final String id;
  final String title;

  static const engines = [browser, gemini, gigaChat, groq];

  static IncidentAiEngine? parse(Object? value) =>
      values.where((engine) => engine.id == value).firstOrNull;
}

enum IncidentAiTone {
  official('official', 'Официальный ответ директора'),
  shortResident('short_resident', 'Кратко жильцу');

  const IncidentAiTone(this.id, this.title);
  final String id;
  final String title;
}

class IncidentAiAvailability {
  const IncidentAiAvailability({
    required this.label,
    required this.available,
    required this.model,
    this.reason,
  });

  final String label;
  final bool available;
  final String model;
  final String? reason;

  factory IncidentAiAvailability.fromJson(Map json) {
    final pulse = json['id'] == IncidentAiEngine.browser.id;
    return IncidentAiAvailability(
      label: pulse ? pulseAiName : (json['label'] as String?)?.trim() ?? '',
      available: json['available'] == true,
      model: pulse ? '' : (json['model'] as String?)?.trim() ?? '',
      reason: pulseAiStatus(json['reason'] as String?),
    );
  }
}

class IncidentAiSettings {
  const IncidentAiSettings({
    required this.defaultProvider,
    required this.fallbackOrder,
    required this.geminiModel,
    required this.gigachatModel,
    this.gigachatKeyConfigured,
    required this.groqModel,
    required this.groqKeyConfigured,
    required this.maskPii,
    required this.allowUserOverride,
    required this.defaultTone,
    required this.canConfigure,
    required this.providers,
    this.letterSessions = false,
    this.directorNotes = false,
    this.queryMode,
    this.autoAppealBrief,
    this.supportsQueryChromium = false,
    this.pulseAssistant = false,
  });

  static const geminiModels = [
    'gemini-3.8-flash',
    'gemini-3.5-flash-lite',
    'gemini-4-hydrogen',
  ];
  static const groqModels = ['openai/gpt-oss-120b', 'qwen/qwen3.8-27b'];
  final IncidentAiEngine defaultProvider;
  final List<IncidentAiEngine> fallbackOrder;
  final String geminiModel;
  final String gigachatModel;
  // Старый сервер не сообщает флаг и не умеет принимать ключ организации.
  final bool? gigachatKeyConfigured;
  final String groqModel;
  final bool groqKeyConfigured;
  final bool maskPii;
  final bool allowUserOverride;
  final IncidentAiTone defaultTone;
  final bool canConfigure;
  final bool letterSessions;
  final bool directorNotes;
  final QueryMode? queryMode;
  // null — сервер не поддерживает настройку, поле не включаем в PUT.
  final bool? autoAppealBrief;
  final bool supportsQueryChromium;
  final bool pulseAssistant;
  final Map<IncidentAiEngine, IncidentAiAvailability> providers;

  factory IncidentAiSettings.fromJson(Map<String, dynamic> json) {
    final providers = <IncidentAiEngine, IncidentAiAvailability>{};
    for (final item in (json['providers'] as List).whereType<Map>()) {
      final engine = IncidentAiEngine.parse(item['id']);
      if (engine == null || engine == IncidentAiEngine.auto) continue;
      providers[engine] = IncidentAiAvailability.fromJson(item);
    }
    final order = <IncidentAiEngine>{
      for (final id in json['fallback_order'] as List)
        if (IncidentAiEngine.parse(id) case final engine?)
          if (engine != IncidentAiEngine.auto) engine,
    };
    return IncidentAiSettings(
      defaultProvider:
          IncidentAiEngine.parse(json['default_provider']) ??
          IncidentAiEngine.auto,
      fallbackOrder: order.toList(),
      geminiModel: json['gemini_model'] as String? ?? geminiModels.first,
      gigachatModel: json['gigachat_model'] as String? ?? 'GigaChat-2',
      gigachatKeyConfigured: json['gigachat_key_configured'] as bool?,
      groqModel: json['groq_model'] as String? ?? groqModels.first,
      groqKeyConfigured: json['groq_key_configured'] == true,
      maskPii: json['mask_pii'] as bool,
      allowUserOverride: json['allow_user_override'] as bool,
      defaultTone: json['default_tone'] == IncidentAiTone.shortResident.id
          ? IncidentAiTone.shortResident
          : IncidentAiTone.official,
      canConfigure: json['can_configure'] == true,
      letterSessions: json['ai_letter_sessions'] == true,
      directorNotes: json['ai_director_notes'] == true,
      queryMode: QueryMode.parse(json['pulse_query_llm_mode']),
      autoAppealBrief: json['auto_appeal_brief'] as bool?,
      supportsQueryChromium: json['pulse_query_chromium'] == true,
      pulseAssistant: json['pulse_assistant'] == true,
      providers: providers,
    );
  }

  bool available(IncidentAiEngine engine, {List<IncidentAiEngine>? order}) =>
      engine == IncidentAiEngine.auto
      ? (order ?? fallbackOrder).any(
          (item) => providers[item]?.available == true,
        )
      : providers[engine]?.available == true;

  Iterable<IncidentAiEngine> get autoCandidates =>
      fallbackOrder.where(available).take(2);

  // Настройка организации остаётся неизменной. Личный выбор применяется
  // только к новым черновикам и только при разрешённой смене сервиса.
  IncidentAiEngine initialEngine([IncidentAiEngine? preferred]) {
    if (!allowUserOverride) return defaultProvider;
    if (preferred != null && available(preferred)) return preferred;
    if (available(IncidentAiEngine.browser)) return IncidentAiEngine.browser;
    return defaultProvider;
  }

  bool usesBrowser(IncidentAiEngine engine) =>
      engine == IncidentAiEngine.browser ||
      (engine == IncidentAiEngine.auto &&
          autoCandidates.contains(IncidentAiEngine.browser));

  // Эти режимы работают только с Google, без резервного провайдера.
  bool get canDraftFromNotes => directorNotes && _canSelectGoogle;
  bool get canUsePulse => pulseAssistant && _canSelectGoogle;

  bool get _canSelectGoogle =>
      letterSessions &&
      available(IncidentAiEngine.browser) &&
      (allowUserOverride ||
          defaultProvider == IncidentAiEngine.browser ||
          (defaultProvider == IncidentAiEngine.auto &&
              autoCandidates.singleOrNull == IncidentAiEngine.browser));

  String engineTitle(IncidentAiEngine engine) =>
      engine == IncidentAiEngine.gemini && geminiModel != geminiModels.first
      ? 'Gemini'
      : engine.title;

  String? modelFor(IncidentAiEngine engine) => switch (engine) {
    IncidentAiEngine.gemini => geminiModel,
    IncidentAiEngine.gigaChat => gigachatModel,
    IncidentAiEngine.groq => groqModel,
    IncidentAiEngine.auto || IncidentAiEngine.browser => null,
  };

  String reason(IncidentAiEngine engine) {
    final details = providers[engine]?.reason;
    if (details != null && details.isNotEmpty) return details;
    return engine == IncidentAiEngine.auto
        ? 'В режиме «Авто» нет доступных сервисов. Обратитесь к администратору.'
        : '${engineTitle(engine)} сейчас недоступен.';
  }

  Map<String, dynamic> toJson() => {
    'default_provider': defaultProvider.id,
    'fallback_order': fallbackOrder.map((e) => e.id).toList(),
    'gemini_model': geminiModel.trim(),
    'gigachat_model': gigachatModel.trim(),
    'groq_model': groqModel.trim(),
    'mask_pii': maskPii,
    'allow_user_override': allowUserOverride,
    'default_tone': defaultTone.id,
    'pulse_query_llm_mode': ?queryMode?.name,
    'auto_appeal_brief': ?autoAppealBrief,
  };
}

class IncidentAiLetterVersion {
  final int version;
  final bool? aiMode;
  final String instruction;
  final String text;
  final String comment;
  final List<String> suggestions;
  final bool rawFallback;
  final bool manuallyEdited;
  final String? currentLetterText;
  final List<String> warnings;

  IncidentAiLetterVersion.fromJson(Map json)
    : version = json['version'] as int,
      aiMode = json['ai_mode'] as bool?,
      instruction = json['instruction'] as String? ?? '',
      text = json['letter_text'] as String,
      comment = (json['ai_comment'] as String? ?? '').trim(),
      suggestions = (json['suggested_actions'] as List? ?? [])
          .whereType<String>()
          .map((value) => value.trim())
          .where((value) => value.isNotEmpty && value.runes.length <= 1000)
          .toSet()
          .toList(growable: false),
      rawFallback = json['raw_fallback'] == true,
      manuallyEdited = json['manually_edited'] == true,
      currentLetterText = json['current_letter_text'] as String?,
      warnings = (json['warnings'] as List? ?? [])
          .whereType<String>()
          .map(pulseAiMessage)
          .toList() {
    if (text.trim().isEmpty) throw const FormatException();
  }
}

class IncidentAiLetter {
  final String id;
  final bool? aiMode;
  final bool pulseAssistant;
  final bool draftOnly;
  final List<IncidentAiLetterVersion> history;
  final bool? _canRefine;
  final bool canRefineParagraph;
  final bool _localModel;
  final IncidentAiEngine provider;
  final IncidentAiTone tone;

  // Older backends identify a manual-only starter by both its local model
  // and its fixed origin instruction. Other local drafts can still be refined.
  bool get canRefine =>
      _canRefine ??
      !(_localModel && history.first.instruction == 'Ручная подготовка ответа');

  bool get requiresAiMode => pulseAssistant || canRefineParagraph || draftOnly;

  IncidentAiLetter.fromJson(Map<String, dynamic> json)
    : id = json['session_id'] as String,
      aiMode = json['ai_mode'] as bool?,
      pulseAssistant = json['pulse_assistant'] == true,
      draftOnly = json['draft_only'] as bool? ?? false,
      _canRefine = json['can_refine'] as bool?,
      canRefineParagraph = json['can_refine_paragraph'] == true,
      _localModel = json['model_used'] == 'pulse-v2-local',
      history = (json['history'] as List)
          .cast<Map>()
          .map(IncidentAiLetterVersion.fromJson)
          .toList(growable: false),
      provider =
          IncidentAiEngine.parse(json['provider']) ?? IncidentAiEngine.browser,
      tone = json['tone'] == IncidentAiTone.shortResident.id
          ? IncidentAiTone.shortResident
          : IncidentAiTone.official {
    if (!Uuid.isValidUUID(fromString: id) ||
        (pulseAssistant &&
            (aiMode != true ||
                json['provider_used'] != IncidentAiEngine.browser.id)) ||
        history.isEmpty ||
        history.indexed.any((item) => item.$2.version != item.$1 + 1) ||
        history.last.version != json['version'] ||
        history.last.text != json['letter_text']) {
      throw const FormatException();
    }
  }
}

class IncidentAiDraft {
  final IncidentAiLetter? letter;
  final String text;
  final List<String> variants;
  final String providerUsed;
  final String modelUsed;
  final bool cached;
  final String? fallbackFrom;
  final int elapsedMs;
  final int piiMaskedCount;
  final List<String> warnings;

  IncidentAiDraft.fromJson(Map<String, dynamic> json)
    : letter = json['session_id'] == null
          ? null
          : IncidentAiLetter.fromJson(json),
      text = ((json['letter_text'] ?? json['draft_text']) as String).trim(),
      variants = (json['draft_variants'] as List? ?? [])
          .whereType<String>()
          .map((value) => value.trim())
          .where((value) => value.isNotEmpty)
          .toSet()
          .toList(growable: false),
      providerUsed = json['provider_used'] as String,
      modelUsed = json['model_used'] as String? ?? '',
      cached = json['cached'] == true,
      fallbackFrom = json['fallback_from'] as String?,
      elapsedMs = json['elapsed_ms'] as int? ?? 0,
      piiMaskedCount = json['pii_masked_count'] as int? ?? 0,
      warnings = (json['warnings'] as List? ?? [])
          .whereType<String>()
          .map(pulseAiMessage)
          .toList() {
    if (text.isEmpty) throw const FormatException();
  }

  bool get hasVariants => letter == null && variants.length > 1;

  String providerLabel(IncidentAiSettings settings) {
    final engine = IncidentAiEngine.parse(providerUsed);
    if (engine == null) return pulseAiMessage(providerUsed);
    final label = settings.providers[engine]?.label;
    return label != null && label.isNotEmpty
        ? label
        : settings.engineTitle(engine);
  }

  String previewLabel(IncidentAiSettings settings) {
    final label = providerLabel(settings);
    if (providerUsed == IncidentAiEngine.browser.id ||
        modelUsed.isEmpty ||
        label.contains(modelUsed)) {
      return label;
    }
    return '$label · $modelUsed';
  }
}
