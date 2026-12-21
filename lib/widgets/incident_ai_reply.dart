import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../database/offline_identity.dart';
import '../models/incident_ai_reply.dart';
import '../providers/connectivity_provider.dart';
import '../services/incident_ai_reply_service.dart';
import '../services/permission_service.dart';
import '../services/tenant_service.dart';
import '../utils/app_theme.dart';
import 'google_verification_pane.dart';
import 'incident_ai_controls.dart';
import 'incident_ai_dictation.dart';
import 'incident_ai_letter.dart';
import 'incident_text_editor.dart';
import 'ios_ui.dart';

enum _Insertion { replace, append }

typedef _ChosenDraft = ({
  String text,
  String provider,
  List<String>? draftWarnings,
});
typedef WhatsappReplySource = ({
  int conversationId,
  int messageId,
  String text,
});

const _changedQuestion =
    'Сообщение жильца изменилось. Откройте подготовку ответа заново.';
const _changedIncident =
    'Инцидент изменился. Откройте подготовку ответа заново.';
const _whatsappLimit = 4000;
const _shortenReply = 'Сократите ответ до $_whatsappLimit символов.';

/// Общий вход из ГИС, комментариев инцидента и диалога WhatsApp.
/// Намеренно нет ссылки на методы сохранения и отправки сообщений.
class IncidentAiReplyButton extends ConsumerStatefulWidget {
  const IncidentAiReplyButton({
    super.key,
    required int this.incidentId,
    required this.controller,
    this.gis = false,
    this.onGisDraftInserted,
    this.enabled = true,
  }) : whatsapp = null;

  const IncidentAiReplyButton.whatsapp({
    super.key,
    required WhatsappReplySource source,
    required this.controller,
    this.enabled = true,
  }) : whatsapp = source,
       onGisDraftInserted = null,
       incidentId = null,
       gis = false;

  final int? incidentId;
  final WhatsappReplySource? whatsapp;
  final TextEditingController controller;
  final bool gis;
  final ValueChanged<List<String>>? onGisDraftInserted;
  final bool enabled;

  bool allowed(PermissionSnapshot rights) => whatsapp != null
      ? rights.canDraftWhatsappReply
      : rights.canDraftIncidentReply(gis: gis);

  @override
  ConsumerState<IncidentAiReplyButton> createState() =>
      _IncidentAiReplyButtonState();
}

class _IncidentAiReplyButtonState extends ConsumerState<IncidentAiReplyButton> {
  bool _opened = false;
  Completer<void>? _questionChanged;

  void _invalidateQuestion() {
    _questionChanged?.complete();
    _questionChanged = null;
  }

  @override
  void didUpdateWidget(IncidentAiReplyButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.whatsapp != oldWidget.whatsapp ||
        widget.incidentId != oldWidget.incidentId ||
        widget.controller != oldWidget.controller ||
        widget.gis != oldWidget.gis ||
        !widget.enabled) {
      _invalidateQuestion();
    }
  }

  @override
  void dispose() {
    _invalidateQuestion();
    super.dispose();
  }

  Future<void> _open() async {
    if (_opened || !widget.enabled) return;
    final source = widget.whatsapp;
    final gis = widget.gis;
    if (ref.read(isOfflineProvider) ||
        (widget.incidentId ?? source!.conversationId) <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            source == null
                ? 'Для работы с ИИ подключитесь к серверу и синхронизируйте инцидент.'
                : 'Для подготовки ответа подключитесь к серверу.',
          ),
        ),
      );
      return;
    }
    final id = widget.incidentId;
    final target = widget.controller;
    final identity = ref.read(offlineIdentityProvider);
    final organization = ref.read(currentOrganizationProvider);
    final service = ref.read(incidentAiReplyServiceProvider);
    final session = TenantService.sessionGeneration;
    final changed = Completer<void>();
    bool valid() =>
        mounted &&
        widget.enabled &&
        widget.incidentId == id &&
        widget.whatsapp == source &&
        !changed.isCompleted &&
        widget.controller == target &&
        session == TenantService.sessionGeneration &&
        ref.read(offlineIdentityProvider) == identity &&
        ref.read(currentOrganizationProvider) == organization &&
        ref.read(incidentAiReplyServiceProvider) == service &&
        widget.allowed(ref.read(permissionStateProvider));
    if (!valid()) return;
    _opened = true;
    _questionChanged = changed;
    try {
      final result = await showModalBottomSheet<_ChosenDraft>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        constraints: const BoxConstraints(maxWidth: 600),
        builder: (_) => _IncidentAiReplySheet(
          incidentId: id,
          gis: gis,
          source: source,
          questionChanged: changed.future,
        ),
      );
      if (result == null || !mounted || !valid()) return;
      final existing = target.text;
      var text = result.text;
      if (existing.trim().isNotEmpty) {
        final appended = '$existing\n\n$text';
        final canAppend =
            source == null || appended.runes.length <= _whatsappLimit;
        final action = await showDialog<_Insertion>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('В поле уже есть текст'),
            content: Text(
              canAppend
                  ? 'Как вставить черновик?'
                  : 'Два текста вместе превышают лимит WhatsApp в $_whatsappLimit символов. Можно заменить текст или отменить вставку.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Отмена'),
              ),
              TextButton(
                onPressed: canAppend
                    ? () => Navigator.pop(ctx, _Insertion.append)
                    : null,
                child: const Text('Добавить ниже'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, _Insertion.replace),
                child: const Text('Заменить'),
              ),
            ],
          ),
        );
        if (action == null || !mounted) return;
        if (changed.isCompleted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                source == null ? _changedIncident : _changedQuestion,
              ),
            ),
          );
          return;
        }
        if (!valid()) return;
        // Пока оператор выбирал действие, поле мог обновить другой сотрудник.
        if (target.text != existing) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Текст изменился. Проверьте его перед вставкой.'),
            ),
          );
          return;
        }
        if (action == _Insertion.append) text = appended;
      }

      if (result.draftWarnings != null && widget.onGisDraftInserted == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Откройте редактор ответа ГИС ЖКХ.')),
        );
        return;
      }
      target.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
      if (result.draftWarnings case final warnings?) {
        widget.onGisDraftInserted?.call(warnings);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Черновик вставлен. Проверьте текст перед сохранением.'),
          ),
        );
        return;
      }
      final next = widget.gis ? 'Сохранить ответ' : 'Отправить';
      final ready = result.provider.contains('(')
          ? 'Черновик от ${result.provider} готов'
          : 'Черновик готов (${result.provider})';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('$ready — проверьте и нажмите „$next“')),
      );
    } finally {
      _questionChanged = null;
      _opened = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.allowed(ref.watch(permissionStateProvider))) {
      return const SizedBox.shrink();
    }
    if (widget.whatsapp != null) {
      return TextButton.icon(
        key: const ValueKey('wa_dialog_ai_reply_btn'),
        onPressed: widget.enabled ? _open : null,
        icon: const Icon(Icons.auto_awesome_rounded, size: 17),
        label: const Text('Сформировать ответ (ИИ)'),
        style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
      );
    }
    return TextButton.icon(
      key: ValueKey(
        widget.gis ? 'incident_ai_reply_gis' : 'incident_ai_reply_chat',
      ),
      onPressed: widget.enabled ? _open : null,
      icon: const Icon(Icons.auto_awesome_rounded, size: 17),
      label: const Text('Сформировать ответ (ИИ)'),
    );
  }
}

class _IncidentAiReplySheet extends ConsumerStatefulWidget {
  const _IncidentAiReplySheet({
    required this.incidentId,
    required this.gis,
    required this.source,
    required this.questionChanged,
  });

  final int? incidentId;
  final bool gis;
  final WhatsappReplySource? source;
  final Future<void> questionChanged;

  @override
  ConsumerState<_IncidentAiReplySheet> createState() =>
      _IncidentAiReplySheetState();
}

class _IncidentAiReplySheetState
    extends IncidentAiState<_IncidentAiReplySheet> {
  final _instruction = TextEditingController();
  final _reply = TextEditingController();
  final _followUp = TextEditingController();
  final _edits = <Object, TextEditingValue>{};
  final _resultStart = GlobalKey();
  final _reviewStart = GlobalKey();
  IncidentDraftReview? _review;
  late IncidentAiEngine _engine;
  late IncidentAiTone _tone;
  IncidentAiDraft? _draft;
  String? _selectedVariant;
  final _session = TenantService.sessionGeneration;
  late final IncidentAiReplyService _api;
  String? _bookmarkKey;
  String? _modeKey;
  String? _engineKey;
  IncidentAiEngine? _preferredEngine;
  bool _loadingPreferences = false;
  bool _defaultAiMode = true;
  bool _aiMode = true;
  bool _pulse = false;
  IncidentAiEngine get _draftEngine =>
      _pulse ? IncidentAiEngine.browser : _engine;
  String? _recentId;
  int? _version;
  bool _restoring = false;
  ({Record input, String id})? _attempt;
  ({int index, String text})? _paragraphTarget;

  bool get _paragraphStale =>
      _paragraphTarget != null && _paragraphTarget!.text != _reply.text;

  bool _canTargetParagraph(IncidentAiLetter letter) =>
      !whatsapp &&
      widget.gis &&
      (_aiMode || letter.requiresAiMode) &&
      letter.canRefine &&
      letter.canRefineParagraph;
  IncidentAiVerificationFrame? _verification;
  String? _reason;
  String? _dictationText;

  @override
  bool get whatsapp => widget.source != null;

  bool _recording = false;
  bool get _locked => busy || _recording;

  void _onRecording(bool value) {
    if (mounted && settings != null) setState(() => _recording = value);
  }

  late final _target = widget.source == null
      ? AiReplyTarget.incident(widget.incidentId!)
      : AiReplyTarget.whatsapp(widget.source!.conversationId);

  bool _tooLong(String text) => whatsapp && text.runes.length > _whatsappLimit;

  @override
  void initState() {
    super.initState();
    _api = ref.read(incidentAiReplyServiceProvider);
    if (widget.gis) {
      for (final field in [_reply, _followUp]) {
        var text = field.text;
        field.addListener(() {
          if (field.text == text) return;
          text = field.text;
          _discardReview();
        });
      }
    }
    widget.questionChanged.then((_) {
      if (mounted) expire(whatsapp ? _changedQuestion : _changedIncident);
    });
  }

  @override
  bool allowed(PermissionSnapshot rights) => whatsapp
      ? rights.canDraftWhatsappReply
      : rights.canDraftIncidentReply(gis: widget.gis);

  @override
  void initialize(IncidentAiSettings value) {
    _engine = value.initialEngine();
    _tone = whatsapp ? IncidentAiTone.shortResident : value.defaultTone;
    final identity = ref.read(offlineIdentityProvider);
    if (identity.user == null) return;
    if (value.allowUserOverride) {
      _engineKey = 'ai_reply_engine_${identity.folder}';
    }
    if (value.letterSessions) {
      final source = widget.source;
      final scope = source == null
          ? '${widget.incidentId}_${widget.gis ? "gis" : "chat"}'
          : 'whatsapp_${source.conversationId}_${source.messageId}';
      _bookmarkKey = 'ai_letter_${identity.folder}_$scope';
      _modeKey = 'google_ai_mode_${identity.folder}';
    }
    if (_engineKey != null || _bookmarkKey != null) {
      _loadingPreferences = true;
      unawaited(_readPreferences());
    }
  }

  // Сервис и режим общие для инцидентов и WhatsApp сотрудника.
  // UUID относится к полю ответа, текст и историю загружаем заново.
  Future<void> _readPreferences() async {
    String? id;
    IncidentAiEngine? preferred;
    var mode = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_engineKey case final key?) {
        preferred = IncidentAiEngine.parse(prefs.getString(key));
      }
      if (_modeKey case final key?) mode = prefs.getBool(key) ?? true;
      if (_bookmarkKey case final key?) id = prefs.getString(key);
    } catch (_) {
      // Недоступное хранилище не должно блокировать создание нового письма.
    }
    if (!mounted || settings == null) return;
    if (_session != TenantService.sessionGeneration) return expire();
    setState(() {
      _loadingPreferences = false;
      _preferredEngine = preferred;
      _engine = settings!.initialEngine(preferred);
      _defaultAiMode = _aiMode = mode;
      if (id != null && Uuid.isValidUUID(fromString: id)) _recentId = id;
    });
  }

  Future<void> _selectEngine(IncidentAiEngine engine) async {
    if (_locked || settings?.allowUserOverride != true) return;
    setState(() {
      _reason = null;
      _preferredEngine = engine;
      if (_engine == engine) return;
      _engine = engine;
      _setDraft();
    });
    final key = _engineKey;
    if (key == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_session == TenantService.sessionGeneration &&
          _preferredEngine == engine) {
        await prefs.setString(key, engine.id);
      }
    } catch (_) {
      // Текущий выбор действует и при недоступном локальном хранилище.
    }
  }

  Future<void> _changeMode(bool value) async {
    if (busy ||
        _loadingPreferences ||
        _draft?.letter?.requiresAiMode == true ||
        _session != TenantService.sessionGeneration) {
      return;
    }
    setState(() {
      _defaultAiMode = _aiMode = value;
      _review = null;
      error = null;
    });
    final key = _modeKey;
    if (key == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_session == TenantService.sessionGeneration &&
          _defaultAiMode == value) {
        await prefs.setBool(key, value);
      }
    } catch (_) {
      // Текущий выбор действует и при недоступном локальном хранилище.
    }
  }

  Future<void> _writeBookmark(String? id) async {
    final key = _bookmarkKey;
    if (key == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (id != _recentId || _session != TenantService.sessionGeneration) {
        return;
      }
      if (id == null) {
        await prefs.remove(key);
      } else {
        await prefs.setString(key, id);
      }
    } catch (_) {
      // Хранение ссылки необязательно для работы с текущей вкладкой.
    }
  }

  void _releaseLetter() {
    final letter = _draft?.letter;
    if (letter != null && _session == TenantService.sessionGeneration) {
      unawaited(_api.closeLetter(_target, letter.id));
    }
  }

  @override
  void dispose() {
    cancel();
    _releaseLetter();
    _followUp.dispose();
    _instruction.dispose();
    _reply.dispose();
    super.dispose();
  }

  void _close() {
    cancel();
    Navigator.pop(context);
  }

  void _stop() => setState(() {
    cancel();
    error = 'Запрос отменён.';
  });

  @override
  void cancel() {
    _review = null;
    _verification = null;
    super.cancel();
  }

  void _showVerification(IncidentAiVerificationFrame? frame) {
    if (mounted && busy) setState(() => _verification = frame);
  }

  @override
  void onAccessLost() {
    _recording = false;
    _pulse = false;
    _recentId = null;
    _instruction.clear();
    _setDraft();
  }

  void _setDraft([IncidentAiDraft? draft]) {
    _review = null;
    _dictationText = null;
    _paragraphTarget = null;
    final letter = draft?.letter;
    final previousLetter = _draft?.letter;
    final same = letter != null && previousLetter?.id == letter.id;
    if (!same) {
      _releaseLetter();
      _edits.clear();
      _followUp.clear();
    }
    _draft = draft;
    _selectedVariant = null;
    _version = letter?.history.last.version;
    _attempt = null;
    if (letter != null) {
      _pulse = whatsapp && letter.pulseAssistant;
      _engine = settings!.allowUserOverride
          ? letter.provider
          : settings!.defaultProvider;
      _tone = letter.tone;
      _aiMode = letter.requiresAiMode
          ? true
          : (letter.aiMode ?? letter.history.last.aiMode ?? _aiMode);
      if (_recentId != letter.id) {
        _recentId = letter.id;
        unawaited(_writeBookmark(letter.id));
      }
      _reply.value =
          _edits[_version] ?? TextEditingValue(text: letter.history.last.text);
    } else {
      // Контекст переписки включается отдельно для каждого нового ответа.
      if (previousLetter != null && settings != null) {
        _pulse = false;
        _engine = settings!.initialEngine(_preferredEngine);
      }
      _aiMode = _defaultAiMode;
      _reply.text = draft == null || draft.hasVariants ? '' : draft.text;
    }
    _reason = null;
    error = null;
  }

  void _selectVersion(int next) {
    if (busy || next == _version) return;
    setState(() {
      _review = null;
      _edits[_version!] = _reply.value.copyWith(composing: TextRange.empty);
      _version = next;
      _paragraphTarget = null;
      _reply.value =
          _edits[next] ??
          TextEditingValue(text: _draft!.letter!.history[next - 1].text);
      error = null;
    });
  }

  // Повтор после обрыва связи должен получить тот же результат. Изменение
  // режима, инструкции, версии или текста начинает отдельную операцию.
  String _requestId(Record input) {
    _review = null;
    if (_attempt?.input != input) {
      _attempt = (input: input, id: const Uuid().v4());
    }
    return _attempt!.id;
  }

  void _discardReview() {
    if (_review == null) return;
    setState(() {
      _review = null;
      error = null;
    });
  }

  String _letterError(Object failure, {String? originalText}) {
    if (failure is IncidentDraftReview) {
      if (widget.gis && (originalText == null || originalText == _reply.text)) {
        _review = failure;
      }
      return failure.message;
    }
    return originalText == null
        ? IncidentAiReplyService.generationErrorMessage(failure)
        : IncidentAiReplyService.errorMessage(failure);
  }

  Future<void> _openReviewDraft() async {
    final review = _review;
    if (_locked || review == null || !widget.gis) return;
    FocusScope.of(context).unfocus();
    _restoring = false;
    final previous = _draft?.letter;
    await request<IncidentAiDraft>(
      (api, token) => api.openReviewDraft(
        incidentId: widget.incidentId!,
        review: review,
        cancelToken: token,
        onVerification: _showVerification,
      ),
      (draft) {
        if (_review != review) return;
        if (previous != null && previous.id == draft.letter!.id) {
          if (draft.letter!.history.length <= previous.history.length) {
            throw const FormatException();
          }
          _edits[_version!] = _reply.value.copyWith(composing: TextRange.empty);
        }
        _setDraft(draft);
        _followUp.clear();
      },
      describeError: (failure) {
        // Ручной повтор при временном сбое сохраняет токен и номер запроса.
        const transient = {408, 429, 502, 503, 504};
        final retry = failure is TimeoutException ||
            (failure is DioException &&
                (failure.response == null ||
                    transient.contains(failure.response!.statusCode)));
        if (!retry) _review = null;
        return IncidentAiReplyService.generationErrorMessage(failure);
      },
    );
    if (mounted) _showResult();
  }

  Widget? _reviewAction() {
    if (_review == null || error == null || _locked) return null;
    return Column(
      key: _reviewStart,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 8),
        FilledButton.tonal(
          key: const ValueKey('incident_ai_draft_override'),
          onPressed: _openReviewDraft,
          child: const Text('Обойти блокировку', textAlign: TextAlign.center),
        ),
        const SizedBox(height: 4),
        Text(
          'Проверьте факты перед вставкой. Письмо не отправится автоматически.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }

  Future<void> _resume() async {
    final id = _recentId;
    if (id == null || busy) return;
    _review = null;
    _restoring = true;
    await request<IncidentAiDraft>(
      (api, token) async {
        try {
          final draft = await api.getLetter(_target, id, token);
          if (_draft?.letter?.draftOnly == true && !draft.letter!.draftOnly) {
            throw const FormatException();
          }
          return draft;
        } on DioException catch (e) {
          if (!token.isCancelled &&
              (e.response?.statusCode == 404 ||
                  (whatsapp &&
                      IncidentAiReplyService.whatsappQuestionChanged(e)))) {
            _recentId = null;
            unawaited(_writeBookmark(null));
          }
          rethrow;
        }
      },
      (draft) {
        // Пока сервер обрабатывает исходную правку, GET ещё может вернуть
        // прежнюю версию. Сохраняем локальный текст, выбор и ключ повтора.
        if (_draft?.letter?.id == id &&
            _draft!.letter!.history.length == draft.letter!.history.length) {
          // Право на доработку и предупреждения могут измениться без
          // новой версии текста. Ручную правку в редакторе не заменяем.
          _draft = draft;
          if (!_canTargetParagraph(draft.letter!)) _paragraphTarget = null;
          if (!draft.letter!.canRefine) _attempt = null;
          return;
        }
        if (_version case final version?) {
          _edits[version] = _reply.value.copyWith(composing: TextRange.empty);
        }
        _setDraft(draft);
      },
    );
    if (mounted) _showResult();
  }

  void _openDictation() {
    if (_locked ||
        !showIncidentDictation ||
        _draft?.letter?.canRefine == false) {
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _review = null;
      error = null;
      _dictationText = _draft == null ? _instruction.text : _followUp.text;
    });
  }

  void _cancelDictation() {
    setState(() {
      _review = null;
      _dictationText = null;
      error = null;
    });
  }

  Future<void> _submitDictation(String text) async {
    final config = settings;
    if (busy || config == null || _dictationText == null || text.isEmpty) {
      return;
    }
    if (_draft?.letter != null) {
      if (!_draft!.letter!.canRefine) {
        setState(() => _dictationText = null);
        return;
      }
      // Тот же маршрут, версия и ручные правки, что и при вводе с клавиатуры.
      setState(() {
        _dictationText = null;
        _followUp.text = text;
      });
      await _refine(text);
      return;
    }
    if (whatsapp || !config.canDraftFromNotes) return;
    _dictationText = text;
    _restoring = false;
    final id = _requestId((
      directorNotes: text,
      override: config.allowUserOverride,
    ));
    await request<IncidentAiDraft>(
      (api, token) => api.generateFromNotes(
        incidentId: widget.incidentId!,
        gis: widget.gis,
        notes: text,
        allowUserOverride: config.allowUserOverride,
        requestId: id,
        cancelToken: token,
        onVerification: _showVerification,
      ),
      _setDraft,
      describeError: _letterError,
    );
    if (mounted && (error == null || _review != null)) _showResult();
  }

  Future<void> _refine(String instruction) async {
    final letter = _draft?.letter;
    final text = _reply.text;
    final prompt = instruction.trim();
    if (_locked ||
        letter == null ||
        !letter.canRefine ||
        _paragraphStale ||
        prompt.isEmpty ||
        _tooLong(text)) {
      return;
    }
    if (prompt.runes.length > 1000 ||
        text.trim().isEmpty ||
        text.runes.length > 34000) {
      setState(
        () => error = prompt.runes.length > 1000
            ? 'Сократите указания до 1000 символов.'
            : whatsapp
            ? 'Укажите текст ответа.'
            : 'В письме должно быть от 1 до 34 000 символов.',
      );
      return;
    }
    final effectiveAiMode = letter.requiresAiMode ? true : _aiMode;
    final paragraph = _canTargetParagraph(letter)
        ? _paragraphTarget?.index
        : null;
    FocusScope.of(context).unfocus();
    _restoring = false;
    _followUp.text = prompt;
    final id = _requestId((
      letter.id,
      letter.history.last.version,
      text,
      prompt,
      effectiveAiMode,
      paragraph,
    ));
    await request<IncidentAiDraft>(
      (api, token) => api.refineLetter(
        target: _target,
        gis: widget.gis,
        letter: letter,
        instruction: prompt,
        currentLetterText: text,
        paragraphIndex: paragraph,
        aiMode: effectiveAiMode,
        requestId: id,
        cancelToken: token,
        onVerification: _showVerification,
      ),
      (draft) {
        final previous = _version!;
        final edited = _reply.value.copyWith(composing: TextRange.empty);
        _edits[previous] = edited;
        _setDraft(draft);
        _followUp.clear();
        if (edited.text != text) {
          // Не затираем правки, сделанные во время генерации.
          _version = previous;
          _reply.value = edited;
        }
      },
      describeError: (failure) => _letterError(failure, originalText: text),
    );
    if (mounted && (error == null || _review != null)) _showResult();
  }

  void _selectVariant(String? value) {
    if (_locked || value == null || value == _selectedVariant) return;
    setState(() {
      if (_selectedVariant case final previous?) {
        _edits[previous] = _reply.value.copyWith(composing: TextRange.empty);
      }
      _selectedVariant = value;
      _reply.value = _edits[value] ?? TextEditingValue(text: value);
    });
  }

  Future<void> _generate() async {
    final config = settings!;
    if (_locked || _loadingPreferences || !config.available(_draftEngine)) {
      return;
    }
    if (_pulse && (!whatsapp || !config.canUsePulse)) return;
    // Проверка длины, ключ повтора и тело запроса используют один снимок.
    final instruction = _instruction.text.trim();
    if (instruction.runes.length > 1000) {
      setState(() => error = 'Сократите указания до 1000 символов.');
      return;
    }
    FocusScope.of(context).unfocus();
    _reason = null;
    final source = widget.source;
    final provider = config.allowUserOverride ? _draftEngine : null;
    final verify = config.usesBrowser(_draftEngine) ? _showVerification : null;
    _restoring = false;
    final letterRequestId = config.letterSessions && verify != null
        ? _requestId((
            provider,
            _tone,
            instruction,
            _draft != null,
            _pulse || _aiMode,
            _pulse,
          ))
        : null;
    await request<IncidentAiDraft>(
      (api, token) => source != null
          ? api.generateWhatsapp(
              conversationId: source.conversationId,
              messageId: source.messageId,
              letterRequestId: letterRequestId,
              aiMode: _pulse || _aiMode,
              pulseAssistant: _pulse,
              provider: provider,
              extraInstruction: instruction,
              forceRegenerate: _draft != null,
              cancelToken: token,
              onVerification: verify,
            )
          : api.generate(
              incidentId: widget.incidentId!,
              gis: widget.gis,
              letterRequestId: letterRequestId,
              aiMode: _aiMode,
              provider: provider,
              tone: _tone,
              extraInstruction: instruction,
              forceRegenerate: _draft != null,
              cancelToken: token,
              onVerification: verify,
            ),
      _setDraft,
      describeError: _letterError,
    );
    if (mounted) _showResult();
  }

  void _showResult() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final action = _reviewStart.currentContext;
      final start = action ?? _resultStart.currentContext;
      if (mounted && start != null) {
        // Длинный ответ начинаем с предупреждений и первой строки.
        Scrollable.ensureVisible(
          start,
          alignment: action == null ? 0 : .5,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
    });
  }

  List<String> _warnings(IncidentAiDraft draft, IncidentAiLetter letter) => {
    ...letter.history[_version! - 1].warnings,
    if (_version == letter.history.last.version) ...draft.warnings,
  }.toList(growable: false);

  void _insert(IncidentAiDraft draft) {
    final text = _reply.text;
    if (_locked || draft != _draft || text.trim().isEmpty || _tooLong(text)) {
      return;
    }
    final letter = draft.letter;
    if (letter?.draftOnly == true && !widget.gis) {
      setState(() => error = 'Вставьте черновик в поле ответа ГИС ЖКХ.');
      return;
    }
    Navigator.pop<_ChosenDraft>(context, (
      text: text,
      provider: draft.providerLabel(settings!),
      draftWarnings: letter != null && letter.draftOnly
          ? _warnings(draft, letter)
          : null,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final draft = _draft;
    final pendingLetter = busy && (_restoring || _attempt != null);
    final waitingForGoogle =
        busy &&
        !_restoring &&
        (_attempt != null || settings?.usesBrowser(_engine) == true);
    final dictating = _dictationText != null && !busy;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              IosSheetHeader(
                title: dictating
                    ? (draft == null ? 'Набросок письма' : 'Правки голосом')
                    : 'Черновик ответа',
                icon: dictating
                    ? Icons.mic_rounded
                    : Icons.auto_awesome_rounded,
                onClose: dictating ? _cancelDictation : _close,
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 14, 18, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (initialStatus case final status?)
                      status
                    else if (_loadingPreferences)
                      const LinearProgressIndicator()
                    else if (_verification case final frame?)
                      GoogleVerificationPane(frame)
                    else if (busy && _review != null) ...[
                      const Text('Открываем черновик для ручной проверки…'),
                      const LinearProgressIndicator(),
                    ] else if (_dictationText case final notes?)
                      if (busy) ...[
                        const Text('ИИ готовит письмо по вашему наброску…'),
                        const LinearProgressIndicator(),
                      ] else
                        IncidentAiDictation(
                          key: const ValueKey('incident_ai_dictation_panel'),
                          initialText: notes,
                          refining: draft != null,
                          whatsapp: whatsapp,
                          requestError: error,
                          requestAction: _reviewAction(),
                          onChanged: _discardReview,
                          onCancel: _cancelDictation,
                          onSubmit: _submitDictation,
                        )
                    else if (draft?.letter case final letter?)
                      ..._letterForm(theme, letter)
                    else
                      ..._form(theme, settings!),
                    const SizedBox(height: 8),
                    if (!dictating)
                      Align(
                        alignment: Alignment.centerRight,
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          alignment: WrapAlignment.end,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (pendingLetter)
                              TextButton(
                                onPressed: _stop,
                                child: const Text('Остановить'),
                              ),
                            if (waitingForGoogle || !pendingLetter)
                              TextButton(
                                onPressed: _close,
                                child: Text(
                                  waitingForGoogle ? 'Выйти' : 'Отмена',
                                ),
                              ),
                            if (busy && settings != null)
                              const SizedBox.square(
                                dimension: 22,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.5,
                                ),
                              ),
                            if (settings != null &&
                                !_locked &&
                                !_loadingPreferences) ...[
                              if (draft == null)
                                FilledButton(
                                  onPressed: settings!.available(_draftEngine)
                                      ? _generate
                                      : null,
                                  child: Text(
                                    _attempt == null || error == null
                                        ? 'Сформировать'
                                        : 'Повторить',
                                  ),
                                )
                              else ...[
                                if (draft.letter == null)
                                  OutlinedButton(
                                    onPressed: _generate,
                                    child: const Text('Новый вариант'),
                                  ),
                                ValueListenableBuilder(
                                  valueListenable: _reply,
                                  builder: (context, value, _) => FilledButton(
                                    onPressed:
                                        value.text.trim().isEmpty ||
                                            _tooLong(value.text)
                                        ? null
                                        : () => _insert(draft),
                                    child: Text(
                                      draft.letter == null
                                          ? 'Вставить'
                                          : whatsapp
                                          ? 'Принять и использовать ответ'
                                          : 'Принять и использовать письмо',
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _modeSwitch() {
    final requiresAiMode = _draft?.letter?.requiresAiMode == true;
    return SwitchListTile.adaptive(
      key: const ValueKey('incident_ai_google_mode'),
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: const Text('Режим ИИ'),
      subtitle: Text(
        requiresAiMode
            ? 'Для правок в этом режиме Pulse AI всегда используется режим ИИ.'
            : [
                if (_draft?.letter != null)
                  'Выбор применяется к следующей правке в Pulse AI.'
                else if (_aiMode)
                  'Если отключить режим ИИ, Pulse AI выполнит обычный поиск.',
                if (!_aiMode)
                  'При обычном поиске ответ ИИ доступен не всегда.',
              ].join(' '),
      ),
      value: requiresAiMode ? true : _aiMode,
      onChanged: _locked || _paragraphTarget != null || requiresAiMode
          ? null
          : _changeMode,
    );
  }

  // Keep the full editor index even though obvious letter envelope blocks
  // are not shown as choices. The server independently validates the body.
  static final _paragraphBreak = RegExp(r'\r?\n[ \t]*\r?\n');
  static final _letterEnvelope = RegExp(
    r'^(?:адресат:|уважаем[а-яё]+ |здравствуйте[!,]|с уважением[,!]|'
    r'телефон\s+аварийной\s+службы:|телефон\s+офиса\s+ук:|адрес\s+офиса\s+ук:)',
    caseSensitive: false,
  );

  Widget _paragraphPicker() => ValueListenableBuilder(
    valueListenable: _reply,
    builder: (context, value, _) {
      final blocks = value.text
          .split(_paragraphBreak)
          .map((text) => text.trim())
          .where((text) => text.isNotEmpty)
          .indexed
          .where((entry) => !_letterEnvelope.hasMatch(entry.$2));
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DropdownButton<int>(
            key: const ValueKey('incident_ai_refine_scope'),
            isExpanded: true,
            value: _paragraphStale ? null : _paragraphTarget?.index ?? 0,
            hint: const Text('Выберите область правки заново'),
            items: [
              const DropdownMenuItem(value: 0, child: Text('Всё письмо')),
              for (final (index, text) in blocks)
                DropdownMenuItem(
                  value: index + 1,
                  child: Text(
                    '${index + 1}. ${text.replaceAll(RegExp(r'\s+'), ' ')}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: _locked
                ? null
                : (index) {
                    if (index == null) return;
                    setState(() {
                      _paragraphTarget = index == 0
                          ? null
                          : (index: index, text: value.text);
                      _attempt = null;
                      _review = null;
                      error = null;
                    });
                  },
          ),
          if (_paragraphStale)
            const Text('Текст изменился. Выберите нужный абзац заново.')
          else if (_paragraphTarget != null)
            const Text(
              'ИИ изменит только выбранный абзац. Остальной текст сохранится.',
            ),
        ],
      );
    },
  );

  List<Widget> _letterForm(ThemeData theme, IncidentAiLetter letter) {
    final selected = letter.history[_version! - 1];
    return [
      SizedBox(key: _resultStart),
      Wrap(
        spacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            '${whatsapp ? "Ответ" : "Письмо"} · ${_draft!.previewLabel(settings!)}',
            style: theme.textTheme.titleMedium,
          ),
          TextButton(
            onPressed: _locked ? null : () => setState(_setDraft),
            child: const Text('Новый черновик'),
          ),
        ],
      ),
      SingleChildScrollView(
        key: ValueKey(letter.history.length),
        scrollDirection: Axis.horizontal,
        reverse: true,
        child: Row(
          spacing: 6,
          children: [
            for (final item in letter.history)
              ChoiceChip(
                label: Text('v${item.version}'),
                selected: item.version == _version,
                showCheckmark: false,
                onSelected: _locked
                    ? null
                    : (_) => _selectVersion(item.version),
              ),
          ],
        ),
      ),
      if (_version != letter.history.last.version)
        Text(
          'В редакторе v$_version. Последняя версия — v${letter.history.last.version}.',
        ),
      if (selected.rawFallback)
        Text(
          'ИИ не отделил ${whatsapp ? "ответ" : "письмо"} от пояснений. Проверьте текст перед вставкой.',
          style: TextStyle(color: AppTheme.orange(context)),
        ),
      if (letter.draftOnly)
        const Text('Черновик ГИС ЖКХ. Проверьте письмо перед сохранением.'),
      for (final warning in _warnings(_draft!, letter))
        Text(warning, style: TextStyle(color: AppTheme.orange(context))),
      const SizedBox(height: 8),
      _replyEditor(),
      ValueListenableBuilder(
        valueListenable: _reply,
        builder: (_, value, _) => Wrap(
          children: [
            if (selected.currentLetterText case final original?
                when original.trim().isNotEmpty && value.text != original)
              TextButton(
                onPressed: _recording ? null : () => _reply.text = original,
                child: const Text('До правки ИИ'),
              ),
            if (value.text != selected.text)
              TextButton(
                onPressed: _recording
                    ? null
                    : () => _reply.text = selected.text,
                child: Text('Вернуть v$_version без ручных правок'),
              ),
          ],
        ),
      ),
      if (selected.version > 1)
        ExpansionTile(
          key: ValueKey(('diff', selected.version)),
          dense: true,
          tilePadding: EdgeInsets.zero,
          title: Text(
            'Сравнить v${selected.version} с v${selected.version - 1}',
          ),
          children: [
            IncidentAiLetterDiff(
              previous: letter.history[selected.version - 2].text,
              current: selected.text,
            ),
          ],
        ),
      const Divider(height: 24),
      if (letter.canRefine) ...[
        if (letter.requiresAiMode)
          Text(
            letter.pulseAssistant
                ? 'Pulse AI · правки по переписке'
                : 'Pulse AI · правки в режиме ИИ',
          )
        else
          _modeSwitch(),
        if (_canTargetParagraph(letter)) _paragraphPicker(),
        ValueListenableBuilder(
          valueListenable: _reply,
          builder: (_, _, _) => IncidentAiLetterDialog(
            letter: letter,
            selected: selected,
            instruction: _followUp,
            onRefine: _refine,
            onDictate: showIncidentDictation ? _openDictation : null,
            recording: _recording,
            onRecording: _onRecording,
            busy: busy || _paragraphStale,
            retry: error != null && _attempt != null,
          ),
        ),
      ] else ...[
        Text(
          widget.gis
              ? 'Этот текст доступен только для ручной правки. Чтобы снова попробовать ИИ, создайте новый черновик.'
              : 'Эта заготовка доступна только для ручной правки. Чтобы снова попробовать ИИ, создайте новый черновик.',
        ),
        if (selected.comment.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(selected.comment),
        ],
        const SizedBox(height: 10),
        FilledButton.tonalIcon(
          key: const ValueKey('incident_ai_new_draft_from_manual'),
          onPressed: _locked ? null : () => setState(_setDraft),
          icon: const Icon(Icons.auto_awesome_rounded, size: 18),
          label: const Text('Создать новый черновик с ИИ'),
        ),
      ],
      if (busy) ...[
        Text(
          _restoring
              ? 'Загружаем историю…'
              : 'ИИ дорабатывает ${whatsapp ? "ответ" : "письмо"}…',
        ),
        const LinearProgressIndicator(),
      ],
      if (error != null) ...[
        Text(error!, style: TextStyle(color: theme.colorScheme.error)),
        ?_reviewAction(),
        if (_recentId != null)
          TextButton(
            onPressed: _locked ? null : _resume,
            child: const Text('Обновить историю'),
          ),
      ],
      const SizedBox(height: 8),
      Text(
        'Проверьте факты. Черновик не отправится автоматически.',
        style: theme.textTheme.bodySmall,
      ),
    ];
  }

  List<Widget> _form(ThemeData theme, IncidentAiSettings config) {
    final note =
        _reason ?? (config.available(_engine) ? null : config.reason(_engine));
    final active = config.autoCandidates;
    final googleLetter =
        config.letterSessions && config.usesBrowser(_draftEngine);
    final maskPii =
        whatsapp ||
        config.maskPii ||
        (googleLetter && _engine == IncidentAiEngine.browser);
    return [
      if (!whatsapp &&
          _draft == null &&
          showIncidentDictation &&
          config.canDraftFromNotes) ...[
        ListTile(
          key: const ValueKey('incident_ai_dictate_letter'),
          enabled: !_locked,
          onTap: _openDictation,
          contentPadding: const EdgeInsets.symmetric(horizontal: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          tileColor: theme.colorScheme.primary.withValues(alpha: .09),
          iconColor: theme.colorScheme.primary,
          leading: const Icon(Icons.mic_rounded),
          title: Text('Надиктовать письмо', style: theme.textTheme.titleSmall),
          subtitle: Text(
            'Деловой ответ · Pulse AI',
            style: theme.textTheme.bodySmall,
          ),
          trailing: const Icon(Icons.chevron_right_rounded),
        ),
        const SizedBox(height: 12),
      ],
      if (_recentId != null && _draft == null)
        OutlinedButton.icon(
          onPressed: _locked ? null : _resume,
          icon: const Icon(Icons.history_rounded),
          label: const Text('Продолжить диалог с ИИ'),
        ),
      if (widget.source case final source?) ...[
        Text('Последнее сообщение жильца', style: theme.textTheme.titleSmall),
        const SizedBox(height: 4),
        Text(
          source.text,
          maxLines: 4,
          overflow: TextOverflow.ellipsis,
          key: const ValueKey('wa_dialog_ai_question'),
        ),
        const SizedBox(height: 12),
      ],
      if (whatsapp && config.canUsePulse && _draft == null)
        SwitchListTile.adaptive(
          key: const ValueKey('wa_pulse_assistant'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Pulse AI по переписке'),
          subtitle: const Text(
            'Pulse AI сначала составит запрос, затем подготовит ответ. '
            'В оба запроса войдут указания, вопрос и до шести предыдущих сообщений после маскировки. '
            'Маскировка может пропустить личные данные. Проверьте переписку и указания до передачи.',
          ),
          value: _pulse,
          onChanged: _locked
              ? null
              : (value) => setState(() {
                  _pulse = value;
                  _reason = null;
                  error = null;
                  _attempt = null;
                }),
        ),
      if (!_pulse) ...[
        Text('Сервис ИИ', style: theme.textTheme.titleSmall),
        IncidentAiEnginePicker(
          settings: config,
          value: _engine,
          locked: !config.allowUserOverride,
          onUnavailable: (reason) => setState(() => _reason = reason),
          onSelected: _locked ? null : _selectEngine,
        ),
        if (!config.allowUserOverride)
          Text(
            'Сервис выбран администратором.',
            style: theme.textTheme.bodySmall,
          )
        else if (_engineKey != null)
          Text(
            'Выбор сохранится для инцидентов и WhatsApp на этом устройстве.',
            style: theme.textTheme.bodySmall,
          ),
        if (note != null)
          Text(note, style: TextStyle(color: AppTheme.orange(context)))
        else if (_engine == IncidentAiEngine.auto)
          Text(
            active.length == 1
                ? 'Доступен только ${config.engineTitle(active.first)}'
                : 'Сначала ${config.engineTitle(active.first)}, при сбое — ${config.engineTitle(active.last)}',
            style: theme.textTheme.bodySmall,
          )
        else if (config.modelFor(_engine) case final model?)
          Text(model, style: theme.textTheme.bodySmall),
        if (googleLetter) _modeSwitch(),
        if ((_engine == IncidentAiEngine.groq && note == null) ||
            (_engine == IncidentAiEngine.auto &&
                active.contains(IncidentAiEngine.groq)))
          Text(incidentAiGroqNotice, style: theme.textTheme.bodySmall),
      ],
      if (!whatsapp) ...[
        const SizedBox(height: 10),
        Text('Стиль', style: theme.textTheme.titleSmall),
        IncidentAiTonePicker(
          value: _tone,
          onSelected: _locked
              ? null
              : (tone) => setState(() {
                  _tone = tone;
                  _setDraft();
                }),
        ),
      ],
      const SizedBox(height: 12),
      IncidentAiDictation.inline(
        fieldId: whatsapp
            ? 'wa_dialog_ai_instruction'
            : 'incident_ai_instruction',
        controller: _instruction,
        // При вставке длинного текста предлагаем сократить его вручную,
        // чтобы не отправить обрезанные указания с потерянной последней фразой.
        preserveOverLimit: !whatsapp,
        enabled: !busy,
        onRecording: _onRecording,
        onChanged: () {
          if (_draft != null || error != null) setState(_setDraft);
        },
      ),
      if (!googleLetter || !maskPii)
        Text(
          maskPii
              ? 'Сервер маскирует персональные данные. Не добавляйте их в указания.'
              : 'Маскировка персональных данных отключена. Перед генерацией проверьте, что текст инцидента и указания можно передать сервису ИИ.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: maskPii ? null : AppTheme.orange(context),
          ),
        ),
      if (_draftEngine == IncidentAiEngine.browser ||
          (_engine == IncidentAiEngine.auto &&
              config.fallbackOrder.contains(IncidentAiEngine.browser)))
        Text(
          googleLetter
              ? 'Сервер маскирует персональные данные перед передачей внешнему сервису и сохраняет историю ${whatsapp ? "ответа" : "письма"}. Не добавляйте личные данные в указания.'
              : incidentAiPulseNotice(maskPii),
          style: theme.textTheme.bodySmall?.copyWith(
            color: maskPii ? null : AppTheme.orange(context),
          ),
        ),
      if (config.usesBrowser(_draftEngine) && (!widget.gis || error == null))
        Text(
          widget.gis
              ? 'Если Google попросит подтвердить, что вы человек, задание появится здесь.'
              : 'Если Pulse AI запросит проверку, пройдите её в этом окне.',
          style: theme.textTheme.bodySmall,
        ),
      if (busy && (_attempt != null || _restoring))
        Text(
          _restoring
              ? 'Загружаем историю…'
              : _pulse
              ? 'Pulse AI разбирает переписку и готовит ответ…'
              : 'ИИ готовит ${whatsapp ? "ответ" : "письмо"}…',
        ),
      if (busy) const LinearProgressIndicator(),
      SizedBox(key: _resultStart),
      if (error != null)
        Text(error!, style: TextStyle(color: theme.colorScheme.error)),
      ?_reviewAction(),
      if (_draft case final draft?) ...[
        const Divider(height: 24),
        Text(
          [
            draft.previewLabel(config),
            if (draft.cached) 'из кэша',
            if (draft.fallbackFrom != null) 'резервный сервис',
          ].join(' · '),
          style: theme.textTheme.titleSmall,
        ),
        for (final warning in draft.warnings)
          Text(warning, style: TextStyle(color: AppTheme.orange(context))),
        const SizedBox(height: 8),
        if (draft.hasVariants)
          _variantPicker(theme, draft.variants)
        else
          _replyEditor(),
        const SizedBox(height: 8),
        Text(
          'Проверьте факты. Черновик не отправится автоматически.',
          style: theme.textTheme.bodySmall,
        ),
      ],
    ];
  }

  Widget _replyEditor() => Column(
    // При смене варианта не переносим прокрутку, фокус и историю отмены.
    key: ValueKey((_draft?.letter?.id ?? _draft, _selectedVariant, _version)),
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      TextField(
        key: const ValueKey('incident_ai_reply_text'),
        controller: _reply,
        enabled: !_recording && (!busy || _version != null),
        keyboardType: TextInputType.multiline,
        textInputAction: TextInputAction.newline,
        style: const TextStyle(fontSize: 16, height: 1.45),
        textCapitalization: TextCapitalization.sentences,
        minLines: 5,
        maxLines: MediaQuery.sizeOf(context).width < 600 ? 14 : 18,
        decoration: const InputDecoration(
          labelText: 'Текст ответа',
          alignLabelWithHint: true,
        ),
      ),
      if (whatsapp)
        ValueListenableBuilder(
          valueListenable: _reply,
          builder: (context, value, _) => _tooLong(value.text)
              ? Text(
                  _shortenReply,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                )
              : const SizedBox.shrink(),
        ),
      IncidentTextActions(
        controller: _reply,
        title: 'Редактировать ответ',
        enabled: !_locked,
        characterLimit: whatsapp ? _whatsappLimit : null,
      ),
    ],
  );

  Widget _variantPicker(ThemeData theme, List<String> variants) =>
      RadioGroup<String>(
        groupValue: _selectedVariant,
        onChanged: _selectVariant,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: [
            Text('Выберите вариант ответа', style: theme.textTheme.titleMedium),
            for (final (index, text) in variants.indexed)
              _variantCard(theme, index, text),
          ],
        ),
      );

  Widget _variantCard(ThemeData theme, int index, String text) {
    final selected = text == _selectedVariant;
    final colors = theme.colorScheme;
    final preview = _edits[text]?.text ?? text;
    return Material(
      color: selected
          ? colors.primary.withValues(alpha: 0.08)
          : Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: selected ? colors.primary : colors.outline),
      ),
      child: Column(
        children: [
          RadioListTile<String>(
            value: text,
            enabled: !_locked,
            selected: selected,
            activeColor: colors.primary,
            titleAlignment: ListTileTitleAlignment.top,
            contentPadding: const EdgeInsets.only(left: 4, right: 12),
            horizontalTitleGap: 4,
            minVerticalPadding: 12,
            title: Text(
              'Вариант ${index + 1}',
              style: theme.textTheme.titleSmall,
            ),
            subtitle: selected
                ? null
                : Text(
                    preview.trim().isEmpty ? 'Нет текста' : preview,
                    style: theme.textTheme.bodyMedium,
                    maxLines: 5,
                    overflow: TextOverflow.ellipsis,
                  ),
          ),
          if (selected)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: _replyEditor(),
            ),
        ],
      ),
    );
  }
}
