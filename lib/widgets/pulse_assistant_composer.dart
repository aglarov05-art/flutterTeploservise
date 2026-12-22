import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/ai_analytics.dart';
import '../models/ai_report.dart';
import '../models/pulse_query_result.dart';
import '../models/pulse_search.dart';
import '../services/incident_ai_reply_service.dart';
import '../services/pulse_intent.dart';
import '../services/pulse_voice_service.dart';
import 'pulse_voice_input.dart';
import 'pulse_search/notice.dart';
import 'ios_ui.dart';

/// Подбор темы выполняется на устройстве. Загрузку записи для распознавания
/// и последующую отправку вопроса пользователь подтверждает отдельно.
class PulseAssistantComposer extends ConsumerStatefulWidget {
  const PulseAssistantComposer({
    super.key,
    this.voice = false,
    this.allOrganizations = false,
    this.organizationChoice,
    this.recordSearch = false,
    this.queryEngine = false,
    this.queryMode,
    this.recordSources = const [],
    this.searchCatalog,
    this.onSearch,
    this.searchTools,
    this.pickVoice = PulseVoiceService.pick,
    required this.topics,
    required this.onContinue,
    this.onDirect,
    this.onHouseCoordinates,
    this.onHouseCoordinateIntent,
  });

  final PulseSearchCatalog? searchCatalog;
  final Future<void> Function(AssistantTask task, String? source)? onSearch;
  final Widget? searchTools;
  final bool voice;
  final bool allOrganizations;
  final Widget? organizationChoice;
  final bool recordSearch;
  final bool queryEngine;
  final QueryMode? queryMode;
  final List<String> recordSources;
  final Future<PlatformFile?> Function() pickVoice;
  final List<AnalysisType> topics;
  final VoidCallback? onHouseCoordinates;
  final Future<HouseCoordinateIntent?> Function(String, CancelToken)?
  onHouseCoordinateIntent;
  final void Function(AnalysisType, AssistantTask) onContinue;
  final Future<void> Function(
    List<AnalysisType>,
    AssistantTask,
    bool,
    CancelToken,
  )?
  onDirect;

  @override
  ConsumerState<PulseAssistantComposer> createState() =>
      _PulseAssistantComposerState();
}

class _PulseAssistantComposerState
    extends ConsumerState<PulseAssistantComposer> {
  final _question = TextEditingController();
  bool _recording = false;
  bool _manual = false;
  late bool _searchOnly =
      (widget.searchCatalog != null || widget.allOrganizations) &&
      widget.topics.isNotEmpty;
  PulseQueryView _view = PulseQueryView.auto;
  String? _source;
  Set<String>? _chosen;
  CancelToken? _active;
  bool _checkingIntent = false;
  String? _intentMessage;
  AnalysisType? _manualTopic;
  AssistantFormat? _manualFormat;

  @override
  void dispose() {
    _active?.cancel();
    _question.dispose();
    super.dispose();
  }

  Future<void> _ask(
    List<AnalysisType> topics,
    AssistantTask task,
    bool send,
  ) async {
    if (_active != null || _recording) return;
    FocusScope.of(context).unfocus();
    final token = CancelToken();
    setState(() => _active = token);
    try {
      if (topics.isEmpty && widget.onSearch != null) {
        final selected = _searchOnly || widget.topics.isEmpty ? _source : null;
        await widget.onSearch!(task, selected);
      } else {
        await widget.onDirect!(topics, task, send, token);
      }
    } finally {
      if (mounted) setState(() => _active = null);
    }
  }

  Future<void> _understand(String question) async {
    if (_active != null || _recording || _question.text.trim() != question) {
      return;
    }
    FocusScope.of(context).unfocus();
    final token = CancelToken();
    bool current() =>
        mounted &&
        !token.isCancelled &&
        _active == token &&
        _question.text.trim() == question &&
        ModalRoute.of(context)?.isCurrent == true;
    setState(() {
      _checkingIntent = true;
      _active = token;
      _intentMessage = null;
    });
    try {
      final intent = await widget.onHouseCoordinateIntent!(question, token);
      if (!current() || intent == null) return;
      switch (intent) {
        case HouseCoordinateIntent.houseCoordinates:
          widget.onHouseCoordinates!();
        case HouseCoordinateIntent.other:
          _intentMessage =
              'Pulse AI не распознал запрос на заполнение координат домов.';
        case HouseCoordinateIntent.clarify:
          _intentMessage =
              'Уточните, хотите ли вы отметить на карте все дома организации и записать их местоположение в карточки.';
      }
    } catch (error) {
      if (current()) {
        _intentMessage = IncidentAiReplyService.errorMessage(error);
      }
    } finally {
      if (mounted && _active == token) {
        setState(() {
          _checkingIntent = false;
          _active = null;
        });
      }
    }
  }

  void _cancelIntent() {
    if (!_checkingIntent) return;
    _active?.cancel();
    setState(() {
      _active = null;
      _checkingIntent = false;
    });
  }

  Future<void> _pickSource() async {
    FocusScope.of(context).unfocus();
    final available =
        widget.searchCatalog?.sources ??
        [for (final name in widget.recordSources) (id: name, title: name)];
    String normalized(String text) =>
        text.trim().toLowerCase().replaceAll('ё', 'е');
    var filter = '';
    final selected = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: const BoxConstraints(maxWidth: 660),
      builder: (context) => StatefulBuilder(
        builder: (context, update) {
          final matches = [
            if (filter.isEmpty) (id: '', title: 'Все доступные разделы'),
            for (final source in available)
              if (normalized(source.title).contains(filter)) source,
          ];
          return Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.viewInsetsOf(context).bottom,
            ),
            child: FractionallySizedBox(
              heightFactor: 0.8,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: TextField(
                      decoration: const InputDecoration(
                        prefixIcon: Icon(Icons.search),
                        labelText: 'Найти раздел',
                        border: OutlineInputBorder(),
                      ),
                      onChanged: (value) =>
                          update(() => filter = normalized(value)),
                    ),
                  ),
                  Expanded(
                    child: matches.isEmpty
                        ? const Center(child: Text('Раздел не найден'))
                        : ListView.builder(
                            itemCount: matches.length,
                            itemBuilder: (context, index) {
                              final value = matches[index];
                              return ListTile(
                                title: Text(value.title),
                                selected: value.id == (_source ?? ''),
                                onTap: () => Navigator.pop(context, value.id),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
    if (mounted && selected != null) {
      setState(() => _source = selected.isEmpty ? null : selected);
    }
  }

  static final _category = RegExp(
    r'(^|[^а-яё])(?:ижс|мкд|блокированн[а-яё]*|многоквартирн[а-яё]*|частн[а-яё]*\s+дом[а-яё]*|без\s+типа)(?![а-яё])',
    caseSensitive: false,
  );

  List<String> _categoryExamples(String? source) {
    final catalog = widget.searchCatalog;
    bool available(String key, String name) {
      if (catalog != null) {
        return catalog.titleOf(key) != null &&
            (source == null || source == key);
      }
      bool matches(String value) => value.toLowerCase().contains(name);
      return source != null
          ? matches(source)
          : widget.recordSources.isEmpty || widget.recordSources.any(matches);
    }

    return [
      if (available('houses', 'дом')) ...[
        'Все данные по ИЖС',
        'Сколько домов МКД?',
        'Покажи дома блокированной застройки',
        'Покажи дома без типа',
      ],
      if (available('accounts', 'лицев')) ...[
        'Покажи лицевые счета в МКД',
        'Все данные по ЛС домов блокированной застройки',
        'Покажи ЛС по ИЖС',
      ],
    ];
  }

  void _example(String text) => setState(() {
    _question.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  });

  AnalysisType? _suggest(String question) {
    if (question.isEmpty) return null;
    final kind = predictPulseIntent(question);
    return widget.topics.where((topic) => topic.kind == kind).firstOrNull;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    final question = _question.text.trim();
    final direct = widget.onDirect != null && !_manual;
    final topic = direct ? null : _manualTopic ?? _suggest(question);
    final canSearch = direct && widget.recordSearch;
    final byCategory =
        canSearch && (_chosen?.isEmpty ?? true) && _category.hasMatch(question);
    final format = widget.allOrganizations || byCategory
        ? AssistantFormat.answer
        : _manualFormat ?? predictPulseFormat(question);
    final missing = question.isEmpty && format == AssistantFormat.answer;
    final busy = _recording || _active != null;
    final searchOnly = canSearch && (_searchOnly || widget.topics.isEmpty);
    final coordinatesOnly =
        widget.onHouseCoordinates != null &&
        widget.topics.isEmpty &&
        !canSearch;
    final coordinates =
        coordinatesOnly ||
        (widget.onHouseCoordinates != null &&
            !_manual &&
            !_searchOnly &&
            _chosen == null &&
            isPulseHouseCoordinates(question));
    final source = searchOnly ? _source : null;
    final offerIntent =
        direct &&
        widget.onHouseCoordinateIntent != null &&
        widget.onHouseCoordinates != null &&
        !_searchOnly &&
        source == null &&
        _chosen == null &&
        question.isNotEmpty;
    final v2 = widget.searchCatalog;
    final requestText = v2 != null
        ? (question.isEmpty && source != null ? 'Покажи все записи' : question)
        : source == null
        ? question
        : 'Раздел: $source. $question'.trimRight();
    final overLimit = requestText.runes.length > AssistantTask.limit;
    final predict = canSearch ? predictPulseDirectorTopics : predictPulseTopics;
    final examples = canSearch && question.isEmpty && (_chosen?.isEmpty ?? true)
        ? _categoryExamples(source)
        : const <String>[];
    final kinds = searchOnly || byCategory || !direct
        ? <String>{}
        : _chosen ??
              predict(question, widget.topics.map((e) => e.kind)).toSet();
    final topics = widget.topics.where((e) => kinds.contains(e.kind)).toList();
    final search =
        canSearch &&
        (searchOnly || byCategory || (_chosen == null && topics.isEmpty));
    final querySearch =
        search && (v2 != null || (source == null && widget.queryEngine));
    final query = querySearch && searchOnly;
    final autoRephrase =
        v2 == null && querySearch && widget.queryMode == QueryMode.chromium;
    final task = AssistantTask(
      requestText,
      v2 != null && search ? AssistantFormat.answer : format,
      view: query ? _view : PulseQueryView.auto,
    );
    final localAnswer =
        search && (v2 != null || format == AssistantFormat.answer || query);
    final promises =
        canSearch &&
        (source == 'Обещания оплаты' ||
            source == 'promises' ||
            (source == null && isPulsePaymentPromise(question)));
    final ask =
        !busy &&
        requestText.isNotEmpty &&
        !overLimit &&
        (topics.isNotEmpty || search);
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 660),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ?widget.organizationChoice,
              Text(
                coordinatesOnly ? 'Координаты домов' : 'Что нужно узнать?',
                style: theme.headlineSmall,
              ),
              const SizedBox(height: 8),
              Text(
                widget.allOrganizations
                    ? 'Поиск по активным организациям в пределах ваших прав. Вопрос и результаты остаются в Pulse.'
                    : coordinates
                    ? 'Pulse может заполнить широту и долготу в карточках домов организации.'
                    : query || autoRephrase
                    ? 'Найдите запись или задайте вопрос о данных организации.'
                    : searchOnly
                    ? 'Например, «Покажи телефоны сотрудников» или «Найди жильца по ЛС 12345».'
                    : canSearch
                    ? 'Например, кто обещал заплатить и не заплатил? Покажи ФИО, адреса и телефоны.'
                    : direct
                    ? 'Например, покажи дома с ростом расхода тепла больше 20 % за последний месяц, проверь обращения и составь отчёт директору.'
                    : 'Выберите одну тему. Для документов вопрос можно оставить пустым.',
                style: theme.bodyMedium,
              ),
              const SizedBox(height: 18),
              if (widget.onHouseCoordinates != null &&
                  !coordinates &&
                  question.isEmpty &&
                  !_manual &&
                  !_searchOnly) ...[
                OutlinedButton.icon(
                  onPressed: busy ? null : widget.onHouseCoordinates,
                  icon: const Icon(Icons.pin_drop_outlined),
                  label: const Text('Координаты домов'),
                ),
                const SizedBox(height: 12),
              ],
              if (canSearch && widget.topics.isNotEmpty) ...[
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(value: false, label: Text('Автоподбор')),
                    ButtonSegment(value: true, label: Text('Поиск по базе')),
                  ],
                  selected: {searchOnly},
                  showSelectedIcon: false,
                  onSelectionChanged: busy
                      ? null
                      : (selection) => setState(() {
                          _searchOnly = selection.single;
                          _chosen = null;
                          _intentMessage = null;
                        }),
                ),
                const SizedBox(height: 12),
              ],
              if (searchOnly &&
                  (v2?.sources.isNotEmpty ??
                      widget.recordSources.isNotEmpty)) ...[
                OutlinedButton.icon(
                  onPressed: busy ? null : _pickSource,
                  icon: const Icon(Icons.filter_list),
                  label: Text(
                    v2?.titleOf(source) ?? source ?? 'Все доступные разделы',
                  ),
                ),
                const SizedBox(height: 12),
              ],
              if (v2 != null && canSearch && !coordinates) ...[
                ?widget.searchTools,
                SearchNotice(v2),
              ],
              if (widget.allOrganizations)
                TextField(
                  key: const ValueKey('pulse_question'),
                  controller: _question,
                  minLines: 2,
                  maxLines: 5,
                  maxLength: AssistantTask.limit,
                  autocorrect: false,
                  enableSuggestions: false,
                  enabled: !busy,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    labelText: 'Вопрос',
                    hintText: 'Например, сколько домов в каждой организации?',
                    border: OutlineInputBorder(),
                  ),
                )
              else
                PulseVoiceInput(
                  key: const ValueKey('pulse_input'),
                  controller: _question,
                  serverVoice: widget.voice,
                  guidance: v2?.raw == true && search
                      ? 'Проверьте вопрос перед отправкой.'
                      : coordinates
                      ? 'Адреса берём из карточек. На следующем экране выберите параметры и запустите поиск.'
                      : searchOnly
                      ? source == null
                            ? 'Введите вопрос или выберите раздел, чтобы увидеть его записи.'
                            : 'Оставьте поле пустым, чтобы увидеть все записи раздела.'
                      : autoRephrase
                      ? 'Введите вопрос без личных данных. В «Поиске по базе» можно выбрать раздел.'
                      : search
                      ? 'Можно указать ФИО, адрес или лицевой счёт. В «Поиске по базе» можно выбрать раздел.'
                      : null,
                  enabled: _active == null,
                  pickVoice: widget.pickVoice,
                  onRecording: (value) => setState(() => _recording = value),
                  onChanged: () => setState(() => _intentMessage = null),
                ),
              if (examples.isNotEmpty)
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: const Text('Примеры по типу дома'),
                  children: [
                    for (final example in examples)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(example),
                        trailing: const Icon(
                          Icons.north_west_rounded,
                          size: 18,
                        ),
                        onTap: busy ? null : () => _example(example),
                      ),
                  ],
                ),
              if (query && question.isEmpty)
                Wrap(
                  spacing: 6,
                  children: [
                    for (final example in [
                      if (v2?.titleOf('houses') != null)
                        'Какие дома без кадастровых номеров?',
                      'Общая площадь квартир',
                      'Средний долг по домам',
                      'Динамика оплат за год по месяцам',
                    ])
                      ActionChip(
                        label: Text(example),
                        onPressed: busy ? null : () => _example(example),
                      ),
                  ],
                ),
              if (offerIntent) ...[
                const SizedBox(height: 12),
                if (_checkingIntent) ...[
                  const Text('Pulse AI разбирает поручение…'),
                  OutlinedButton.icon(
                    onPressed: _cancelIntent,
                    icon: const Icon(Icons.cancel_outlined),
                    label: const Text('Отменить запрос'),
                  ),
                ] else ...[
                  FilledButton.tonalIcon(
                    onPressed: busy || overLimit
                        ? null
                        : () => _understand(question),
                    icon: const Icon(Icons.auto_awesome_outlined),
                    label: const Text('Понять поручение с Pulse AI'),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Pulse AI отправит фразу после маскировки во внешний сервис, '
                    'чтобы понять, нужно ли заполнить координаты домов. '
                    'Уберите личные данные перед отправкой. Карточки останутся без изменений.',
                    style: theme.bodySmall,
                  ),
                  if (_intentMessage case final message?)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(message, style: theme.bodyMedium),
                    ),
                ],
              ],
              if (overLimit && source != null)
                Text(
                  'Сократите запрос на ${requestText.runes.length - AssistantTask.limit} симв. В лимит входит название раздела.',
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              const SizedBox(height: 20),
              if (coordinates)
                FilledButton.icon(
                  onPressed: busy ? null : widget.onHouseCoordinates,
                  icon: const Icon(Icons.pin_drop_outlined),
                  label: const Text('Настроить поиск координат'),
                )
              else if (direct) ...[
                if (!searchOnly)
                  ExpansionTile(
                    key: const ValueKey('pulse_topic_selector'),
                    tilePadding: EdgeInsets.zero,
                    title: Text(
                      search && question.isNotEmpty
                          ? widget.allOrganizations
                                ? 'Поиск по всем организациям'
                                : 'Поиск по записям организации'
                          : topics.isEmpty
                          ? 'Выбрать темы'
                          : topics.map((e) => e.title).join(' · '),
                    ),
                    subtitle: Text(
                      _chosen == null
                          ? 'Автоподбор по вопросу · до трёх доступных тем'
                          : 'Темы выбраны вручную',
                    ),
                    children: [
                      Wrap(
                        spacing: 6,
                        children: [
                          for (final item in widget.topics)
                            FilterChip(
                              label: Text(item.title),
                              selected: kinds.contains(item.kind),
                              onSelected:
                                  busy ||
                                      (kinds.length == 3 &&
                                          !kinds.contains(item.kind))
                                  ? null
                                  : (selected) => setState(() {
                                      final next = kinds.toSet();
                                      if (selected) {
                                        next.add(item.kind);
                                      } else {
                                        next.remove(item.kind);
                                      }
                                      _chosen = next;
                                      _intentMessage = null;
                                    }),
                            ),
                        ],
                      ),
                      TextButton(
                        onPressed: busy
                            ? null
                            : () => setState(() => _chosen = null),
                        child: const Text('Подобрать по вопросу'),
                      ),
                    ],
                  ),
                if (question.isNotEmpty &&
                    topics.isEmpty &&
                    !search &&
                    !offerIntent)
                  const Text('Уточните вопрос или выберите доступные темы.'),
                Text(
                  promises
                      ? 'Без даты проверим обещания за всё время. Можно указать месяц.'
                      : search
                      ? widget.allOrganizations
                            ? 'Без периода ищем за всё время.'
                            : 'Без периода ищем за всё время в доступных вам разделах организации.'
                      : 'Без даты берём текущий месяц. «За последний месяц» означает прошлый календарный месяц.',
                  style: theme.bodySmall,
                ),
              ] else ...[
                DropdownButtonFormField<AnalysisType>(
                  key: ValueKey(topic?.kind),
                  initialValue: topic,
                  isExpanded: true,
                  itemHeight: null,
                  decoration: InputDecoration(
                    labelText: _manualTopic == null && topic != null
                        ? 'Предложенная тема'
                        : 'Тема',
                    border: const OutlineInputBorder(),
                  ),
                  hint: const Text('Выберите тему'),
                  items: [
                    for (final item in widget.topics)
                      DropdownMenuItem(value: item, child: Text(item.title)),
                  ],
                  onChanged: _recording
                      ? null
                      : (value) => setState(() => _manualTopic = value),
                ),
                if (topic != null) ...[
                  const SizedBox(height: 6),
                  Text(topic.description, style: theme.bodySmall),
                ],
                if (_manualTopic != null)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      onPressed: () => setState(() => _manualTopic = null),
                      child: const Text('Подобрать тему по вопросу'),
                    ),
                  ),
              ],
              if (!coordinates) ...[
                const SizedBox(height: 20),
                if (v2 != null && query)
                  DropdownButtonFormField<PulseQueryView>(
                    initialValue: _view,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Вид результата',
                    ),
                    items: [
                      for (final option in PulseQueryView.values)
                        DropdownMenuItem(
                          value: option,
                          child: Text(option.label),
                        ),
                    ],
                    onChanged: busy
                        ? null
                        : (value) => setState(() => _view = value!),
                  )
                else if (query) ...[
                  const IosSectionHeader('Вид'),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final option in PulseQueryView.values)
                        ChoiceChip(
                          selected: _view == option,
                          label: Text(option.label),
                          onSelected: busy
                              ? null
                              : (_) => setState(() => _view = option),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                ],
                if (!widget.allOrganizations &&
                    !byCategory &&
                    (v2 == null || !search)) ...[
                  const IosSectionHeader('Формат'),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final item in AssistantFormat.values)
                        ChoiceChip(
                          selected: format == item,
                          label: Text(item.label),
                          onSelected: busy
                              ? null
                              : (_) => setState(() => _manualFormat = item),
                        ),
                    ],
                  ),
                  const SizedBox(height: 18),
                ],
              ],
              if (widget.allOrganizations)
                FilledButton.icon(
                  onPressed: ask ? () => _ask(topics, task, false) : null,
                  icon: const Icon(Icons.search),
                  label: const Text('Показать результат'),
                )
              else if (!coordinates && direct) ...[
                if (autoRephrase) ...[
                  Text(
                    'Если Pulse не поймёт вопрос, он автоматически отправит его в Google Поиск в режиме ИИ для переформулировки. '
                    'Google получит вопрос после маскировки, без цифр и записей из базы. Уберите личные данные перед отправкой.',
                    style: theme.bodySmall,
                  ),
                  const SizedBox(height: 8),
                ],
                if (v2 != null && search)
                  const SizedBox(height: 8)
                else if (querySearch && localAnswer)
                  Text(
                    widget.queryMode?.manual == true
                        ? 'Сервер организации выполняет расчёты и готовит документы. Для разбора сложного вопроса можно отдельно вызвать модель.'
                        : 'Сервер организации выполняет расчёты и готовит документы.',
                    style: theme.bodySmall,
                  )
                else
                  Text(
                    localAnswer
                        ? 'Поиск выполняется в базе организации. После поиска можно отдельно отправить во внешний сервис только обезличенную сводку.'
                        : autoRephrase
                        ? 'По кнопке «Спросить Pulse AI» для комментария по найденным записям внешний сервис также получит описание задачи и обезличенную сводку.'
                        : search
                        ? 'По кнопке «Спросить Pulse AI» во внешний сервис уйдут только описание задачи и сводка. Текст поиска и сами записи останутся в Pulse.'
                        : 'По кнопке «Спросить Pulse AI» во внешний сервис уйдут вопрос после маскировки и сводные показатели.',
                    style: theme.bodySmall,
                  ),
                const SizedBox(height: 8),
                FilledButton.icon(
                  onPressed: ask
                      ? () => _ask(topics, task, !localAnswer)
                      : null,
                  icon: Icon(
                    localAnswer ? Icons.search : Icons.auto_awesome_rounded,
                  ),
                  label: Text(
                    localAnswer ? 'Найти в базе' : 'Спросить Pulse AI',
                  ),
                ),
                if (!localAnswer)
                  OutlinedButton.icon(
                    onPressed: ask ? () => _ask(topics, task, false) : null,
                    icon: Icon(
                      search || promises
                          ? Icons.search
                          : Icons.preview_outlined,
                    ),
                    label: Text(
                      search || promises
                          ? 'Найти в базе'
                          : 'Сначала посмотреть показатели',
                    ),
                  ),
                if (_active != null &&
                    !_checkingIntent &&
                    topics.any((t) => t.requiresObject))
                  const Text('Проверяем доступ к объектам…'),
              ] else if (!coordinates) ...[
                FilledButton.icon(
                  onPressed: _recording || topic == null || missing || overLimit
                      ? null
                      : () {
                          FocusScope.of(context).unfocus();
                          widget.onContinue(
                            topic,
                            AssistantTask(question, format),
                          );
                        },
                  icon: const Icon(Icons.tune_rounded),
                  label: const Text('Уточнить параметры'),
                ),
                const SizedBox(height: 10),
                Text(
                  'Pulse AI передаст запрос во внешний сервис только после проверки показателей и вашего подтверждения.',
                  textAlign: TextAlign.center,
                  style: theme.bodySmall,
                ),
              ],
              if (!widget.allOrganizations &&
                  widget.onDirect != null &&
                  widget.topics.isNotEmpty)
                TextButton(
                  onPressed: busy
                      ? null
                      : () => setState(() {
                          _manual = !_manual;
                          _intentMessage = null;
                        }),
                  child: Text(
                    direct
                        ? 'Одна тема с ручным выбором дат и объекта'
                        : 'Вернуться к прямому запросу',
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
