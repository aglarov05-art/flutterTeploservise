import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/incident_ai_reply.dart';
import '../models/pulse_query_result.dart';
import '../services/incident_ai_reply_service.dart';
import '../services/permission_service.dart';
import '../utils/app_theme.dart';
import '../widgets/incident_ai_controls.dart';
import '../widgets/ios_ui.dart';

class IncidentAiSettingsScreen extends ConsumerStatefulWidget {
  const IncidentAiSettingsScreen({super.key});
  static const title = 'Ответы с ИИ';

  @override
  ConsumerState<IncidentAiSettingsScreen> createState() => _SettingsState();
}

enum _KeyAction { keep, replace, remove }

class _KeyEdit {
  _KeyEdit(this.engine);

  final IncidentAiEngine engine;
  final controller = TextEditingController();
  _KeyAction action = _KeyAction.keep;

  String? get change => switch (action) {
    _KeyAction.keep => null,
    _KeyAction.replace => controller.text.trim(),
    _KeyAction.remove => '',
  };

  void clear() {
    controller.clear();
    action = _KeyAction.keep;
  }

  void dispose() {
    clear();
    controller.dispose();
  }
}

class _SettingsState extends IncidentAiState<IncidentAiSettingsScreen> {
  static const _custom = 'custom';
  static final _modelName = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$');
  static final _groqKeyFormat = RegExp(r'^gsk_[A-Za-z0-9_-]{32,150}$');
  final _form = GlobalKey<FormState>();
  final _gemini = TextEditingController();
  final _gigachat = TextEditingController();
  final _gigachatKey = _KeyEdit(IncidentAiEngine.gigaChat);
  final _groqKey = _KeyEdit(IncidentAiEngine.groq);
  late IncidentAiEngine _default;
  late IncidentAiTone _tone;
  late List<IncidentAiEngine> _order;
  late String _geminiModel;
  late String _groqModel;
  late bool _mask;
  late bool _override;
  bool? _autoAppealBrief;
  QueryMode? _queryMode;

  // В режиме «Авто» резервный браузер не даёт разрешения на фоновый запрос.
  bool get _briefAllowed => _override || _default == IncidentAiEngine.browser;

  @override
  bool allowed(PermissionSnapshot rights) => rights.canConfigureIncidentAi;

  @override
  void initialize(IncidentAiSettings value) {
    _default = value.defaultProvider;
    _tone = value.defaultTone;
    _order = [...value.fallbackOrder];
    _mask = value.maskPii;
    _override = value.allowUserOverride;
    _autoAppealBrief = value.autoAppealBrief;
    _queryMode = value.queryMode;
    _geminiModel = IncidentAiSettings.geminiModels.contains(value.geminiModel)
        ? value.geminiModel
        : _custom;
    _gemini.text = _geminiModel == _custom ? value.geminiModel : '';
    _gigachat.text = value.gigachatModel;
    _groqModel = value.groqModel;
  }

  void _clearKeys() {
    _gigachatKey.clear();
    _groqKey.clear();
  }

  @override
  void onAccessLost() => _clearKeys();

  @override
  void dispose() {
    _gigachatKey.dispose();
    _groqKey.dispose();
    _gemini.dispose();
    _gigachat.dispose();
    super.dispose();
  }

  String? _validateModel(String? raw) {
    final name = raw?.trim() ?? '';
    if (!_modelName.hasMatch(name) || name.contains('..')) {
      return 'От 1 до 64 символов. Используйте латинские буквы, цифры, точку, дефис или подчёркивание. Начните с буквы или цифры, без двух точек подряд.';
    }
    return null;
  }

  Future<void> _save() async {
    if (busy ||
        settings?.canConfigure != true ||
        !_form.currentState!.validate()) {
      return;
    }
    FocusScope.of(context).unfocus();
    final next = IncidentAiSettings(
      defaultProvider: _default,
      fallbackOrder: _order,
      geminiModel: _geminiModel == _custom ? _gemini.text : _geminiModel,
      gigachatModel: _gigachat.text,
      gigachatKeyConfigured: settings!.gigachatKeyConfigured,
      groqModel: _groqModel,
      groqKeyConfigured: settings!.groqKeyConfigured,
      maskPii: _mask,
      allowUserOverride: _override,
      autoAppealBrief: _autoAppealBrief == null
          ? null
          : _briefAllowed && _autoAppealBrief == true,
      queryMode: _queryMode,
      defaultTone: _tone,
      canConfigure: true,
      providers: settings!.providers,
    );
    final gigachat = _gigachatKey.change;
    final groq = _groqKey.change;
    setState(_clearKeys);
    await request<IncidentAiSettings>(
      (api, token) => api.saveSettings(
        next,
        token,
        groqApiKey: groq,
        gigachatAuthKey: gigachat,
      ),
      (value) {
        settings = value;
        initialize(value);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Настройки ИИ сохранены')));
      },
    );
  }

  Future<void> _confirmKeyRemoval(_KeyEdit edit) async {
    final service = edit.engine.title;
    final confirmed = await showIosConfirmDialog(
      context,
      title: 'Удалить ключ $service?',
      message:
          'После сохранения настроек сотрудники этой организации не смогут использовать $service, пока вы не добавите новый ключ.',
      confirmLabel: 'Удалить',
      isDestructive: true,
    );
    if (!confirmed || !mounted || settings?.canConfigure != true || busy) {
      return;
    }
    setState(() => edit.action = _KeyAction.remove);
  }

  void _move(int index, int delta) {
    setState(() {
      final item = _order.removeAt(index);
      _order.insert(index + delta, item);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final config = settings;
    return Scaffold(
      appBar: AppBar(title: const Text(IncidentAiSettingsScreen.title)),
      body: SafeArea(
        child: IosAdaptiveBody(
          maxWidth: 660,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 48),
            child: Form(
              key: _form,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (initialStatus case final status?)
                    status
                  else if (config == null || !config.canConfigure)
                    const Text(
                      'Настройки может менять только администратор организации.',
                    )
                  else ...[
                    Text(
                      'Для инцидентов и WhatsApp действуют общие настройки ИИ. '
                      'Для ответов в WhatsApp действует отдельная инструкция. '
                      'Если смена сервиса разрешена, по умолчанию выбран Pulse AI. '
                      'Приложение запоминает выбор сотрудника на этом устройстве. '
                      'Если смена запрещена, для ИИ-отчётов выберите Pulse AI по умолчанию.',
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 12),
                    _section('Сервис организации по умолчанию', [
                      IncidentAiEnginePicker(
                        settings: config,
                        value: _default,
                        fallbackOrder: _order,
                        onSelected: busy
                            ? null
                            : (e) => setState(() => _default = e),
                      ),
                      if (!config.available(_default, order: _order))
                        Text(
                          config.reason(_default),
                          style: TextStyle(color: AppTheme.orange(context)),
                        ),
                      const SizedBox(height: 12),
                      Text(
                        'Порядок резервных сервисов',
                        style: theme.textTheme.titleSmall,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'В режиме «Авто» работает первый доступный сервис. Если он временно недоступен, запрос один раз перейдёт к следующему.',
                        style: theme.textTheme.bodySmall,
                      ),
                      for (final engine in [
                        ..._order,
                        for (final item in IncidentAiEngine.engines)
                          if (!_order.contains(item)) item,
                      ])
                        _providerRow(config, engine, _order.indexOf(engine)),
                      const SizedBox(height: 8),
                      Text(
                        _mask
                            ? incidentAiPulseNotice(true)
                            : 'При подготовке ответа на инцидент данные могут передаваться внешнему сервису без маскировки.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: _mask ? null : AppTheme.orange(context),
                        ),
                      ),
                    ]),
                    _section('Модели', [
                      _modelPicker(
                        key: 'incident_ai_gemini_model',
                        label: 'Модель Gemini',
                        value: _geminiModel,
                        models: IncidentAiSettings.geminiModels,
                        allowCustom: true,
                        onChanged: (model) =>
                            setState(() => _geminiModel = model),
                      ),
                      if (_geminiModel == _custom)
                        _modelField(
                          'incident_ai_custom_gemini',
                          'Название модели Gemini',
                          _gemini,
                        ),
                      _modelField(
                        'incident_ai_gigachat',
                        'Модель GigaChat',
                        _gigachat,
                      ),
                      _modelPicker(
                        key: 'incident_ai_groq_model',
                        label: 'Модель Groq',
                        value: _groqModel,
                        models: {
                          ...IncidentAiSettings.groqModels,
                          config.groqModel,
                        },
                        onChanged: (model) =>
                            setState(() => _groqModel = model),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        incidentAiGroqNotice,
                        style: theme.textTheme.bodySmall,
                      ),
                    ]),
                    _keySection(_gigachatKey, config.gigachatKeyConfigured),
                    _keySection(_groqKey, config.groqKeyConfigured),
                    _section('Стиль ответа в инцидентах', [
                      IncidentAiTonePicker(
                        value: _tone,
                        onSelected: busy
                            ? null
                            : (t) => setState(() => _tone = t),
                      ),
                    ]),
                    if (_queryMode case final mode?)
                      _section('Поиск по базе', [
                        DropdownButtonFormField<QueryMode>(
                          key: const ValueKey('pulse_query_llm_mode'),
                          initialValue: mode,
                          isExpanded: true,
                          itemHeight: null,
                          isDense: false,
                          decoration: const InputDecoration(
                            labelText: 'Разбор сложных вопросов',
                          ),
                          items: [
                            for (final item in QueryMode.values)
                              if (item != QueryMode.chromium ||
                                  config.supportsQueryChromium ||
                                  config.queryMode == item)
                                DropdownMenuItem(
                                  value: item,
                                  child: Text(item.label),
                                ),
                          ],
                          onChanged: busy
                              ? null
                              : (next) => setState(() => _queryMode = next),
                        ),
                        const SizedBox(height: 8),
                        Text(switch (mode) {
                          QueryMode.off =>
                            'Если вопрос непонятен, Pulse предложит уточнения. Модель не используется.',
                          QueryMode.local =>
                            'По отдельной кнопке вопрос после маскировки и описание полей получит локальная модель Ollama.',
                          QueryMode.external =>
                            'По отдельной кнопке вопрос после маскировки и описание полей получит внешний сервис Gemini. Записи и результаты расчётов остаются в Pulse.',
                          QueryMode.chromium =>
                            'Если Pulse не поймёт вопрос, сервер автоматически отправит его после маскировки в Google Поиск в режиме ИИ через Chromium. '
                                'Цифры и записи из базы не передаются. Pulse повторит поиск по короткой формулировке от Google. По умолчанию этот режим выключен.',
                        }, style: theme.textTheme.bodySmall),
                      ]),
                    if (_autoAppealBrief case final enabled?)
                      _appealBriefSection(config, enabled),
                    _section('Данные и доступ', [
                      SwitchListTile.adaptive(
                        key: const ValueKey('incident_ai_mask_pii'),
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Маскировать ПДн'),
                        subtitle: Text(
                          _autoAppealBrief == null
                              ? 'Скрывать персональные данные при подготовке ответов на инциденты. В WhatsApp сервер всегда маскирует эти данные.'
                              : 'Скрывать персональные данные при подготовке ответов на инциденты. Для WhatsApp и автоматического разбора ГИС ЖКХ маскировка обязательна.',
                        ),
                        value: _mask,
                        onChanged: busy
                            ? null
                            : (v) => setState(() => _mask = v),
                      ),
                      if (!_mask)
                        Text(
                          'При подготовке ответа ФИО, телефоны и номера ЛС могут попасть во внешний сервис.',
                          style: TextStyle(color: AppTheme.orange(context)),
                        ),
                      const Divider(),
                      SwitchListTile.adaptive(
                        key: const ValueKey('incident_ai_allow_override'),
                        contentPadding: EdgeInsets.zero,
                        title: const Text(
                          'Разрешить сотрудникам менять провайдер',
                        ),
                        value: _override,
                        onChanged: busy
                            ? null
                            : (v) => setState(() => _override = v),
                      ),
                    ]),
                    if (busy) const LinearProgressIndicator(),
                    if (error != null)
                      Text(
                        error!,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    FilledButton(
                      onPressed: busy || _order.isEmpty ? null : _save,
                      child: const Text('Сохранить настройки'),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _appealBriefSection(IncidentAiSettings config, bool enabled) {
    final available = config.available(IncidentAiEngine.browser);
    final theme = Theme.of(context);
    return _section('Новые обращения ГИС ЖКХ', [
      SwitchListTile.adaptive(
        key: const ValueKey('incident_ai_auto_appeal_brief'),
        contentPadding: EdgeInsets.zero,
        title: const Text('Определять тему и суть с Pulse AI'),
        value: enabled && _briefAllowed,
        onChanged: busy || !_briefAllowed || (!available && !enabled)
            ? null
            : (value) => setState(() => _autoAppealBrief = value),
      ),
      Text(
        'Локальный разбор работает всегда, архив не отправляется. '
        'Если включить Pulse AI, сервер автоматически маскирует персональные данные '
        'и отправляет по каждому новому обращению один запрос в режим ИИ Google через Chromium.',
        style: theme.textTheme.bodySmall,
      ),
      if (!_briefAllowed || !available) ...[
        const SizedBox(height: 8),
        Text(
          !_briefAllowed
              ? '${enabled ? 'При сохранении разбор через Google отключится. ' : ''}'
                    'Чтобы включить разбор, выберите Pulse AI сервисом по умолчанию или разрешите сотрудникам менять провайдер.'
              : config.reason(IncidentAiEngine.browser),
          style: theme.textTheme.bodySmall?.copyWith(
            color: AppTheme.orange(context),
          ),
        ),
      ],
    ]);
  }

  Widget _section(String title, List<Widget> children, {Key? key}) => Padding(
    key: key,
    padding: const EdgeInsets.only(bottom: 12),
    child: IosGlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          ...children,
        ],
      ),
    ),
  );

  Widget _keySection(_KeyEdit edit, bool? configured) {
    final service = edit.engine.title;
    final giga = edit.engine == IncidentAiEngine.gigaChat;
    final title = 'Ключ API $service';
    if (configured == null) {
      return _section(title, [
        Text(
          'Для настройки ключа $service в приложении обновите сервер Teplo4.',
        ),
      ]);
    }
    return _section(title, [
      Text(
        configured
            ? 'Для этой организации ключ настроен.'
            : 'Для этой организации ключ не задан.',
      ),
      if (edit.action == _KeyAction.keep)
        Wrap(
          spacing: 8,
          children: [
            TextButton(
              onPressed: busy
                  ? null
                  : () => setState(() => edit.action = _KeyAction.replace),
              child: Text(configured ? 'Заменить ключ' : 'Добавить ключ'),
            ),
            if (configured)
              TextButton(
                onPressed: busy ? null : () => _confirmKeyRemoval(edit),
                style: TextButton.styleFrom(
                  foregroundColor: AppTheme.red(context),
                ),
                child: const Text('Удалить ключ'),
              ),
          ],
        )
      else ...[
        if (edit.action == _KeyAction.replace)
          TextFormField(
            key: ValueKey(
              giga
                  ? 'incident_ai_gigachat_auth_key'
                  : 'incident_ai_groq_api_key',
            ),
            controller: edit.controller,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            autofillHints: null,
            keyboardType: TextInputType.visiblePassword,
            decoration: InputDecoration(
              labelText: 'Новый ключ $service',
              hintText: giga ? 'Ключ авторизации в Base64' : 'gsk_…',
              helperText: giga
                  ? 'Вставьте ключ авторизации из кабинета GigaChat. После сохранения будет виден только статус ключа.'
                  : 'После сохранения ключ нельзя посмотреть в приложении.',
              helperMaxLines: 6,
              errorMaxLines: 4,
            ),
            validator: (value) {
              if (giga) {
                return IncidentAiReplyService.normalizeGigachatKey(value) !=
                        null
                    ? null
                    : 'Введите ключ авторизации GigaChat в формате Base64. Префикс Basic необязателен.';
              }
              return _groqKeyFormat.hasMatch(value?.trim() ?? '')
                  ? null
                  : 'Введите ключ Groq с префиксом gsk_ и ещё 32–150 символами.';
            },
          )
        else
          Text(
            'Ключ будет удалён при сохранении настроек.',
            style: TextStyle(color: AppTheme.red(context)),
          ),
        TextButton(
          onPressed: () => setState(edit.clear),
          child: Text(
            edit.action == _KeyAction.remove
                ? 'Отменить удаление'
                : 'Отменить ввод',
          ),
        ),
      ],
    ], key: ValueKey('incident_ai_${edit.engine.id}_credentials'));
  }

  Widget _modelPicker({
    required String key,
    required String label,
    required String value,
    required Iterable<String> models,
    required ValueChanged<String> onChanged,
    bool allowCustom = false,
  }) => DropdownButtonFormField<String>(
    key: ValueKey(key),
    initialValue: value,
    isExpanded: true,
    decoration: InputDecoration(labelText: label),
    items: [
      for (final name in models)
        DropdownMenuItem(
          value: name,
          child: Text(name, overflow: TextOverflow.ellipsis),
        ),
      if (allowCustom)
        const DropdownMenuItem(value: _custom, child: Text('Своя модель')),
    ],
    onChanged: busy
        ? null
        : (model) {
            if (model != null) onChanged(model);
          },
  );

  Widget _modelField(String key, String label, TextEditingController ctrl) =>
      TextFormField(
        key: ValueKey(key),
        controller: ctrl,
        enabled: !busy,
        autocorrect: false,
        enableSuggestions: false,
        validator: _validateModel,
        decoration: InputDecoration(labelText: label, errorMaxLines: 6),
      );

  Widget _providerRow(
    IncidentAiSettings config,
    IncidentAiEngine engine,
    int index,
  ) {
    final status = config.providers[engine];
    final label = config.engineTitle(engine);
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Checkbox(
                key: ValueKey('incident_ai_include_${engine.id}'),
                semanticLabel: 'Использовать $label в режиме Авто',
                visualDensity: VisualDensity.compact,
                value: index >= 0,
                onChanged: busy || (index >= 0 && _order.length == 1)
                    ? null
                    : (include) => setState(() {
                        if (include == true) {
                          _order.add(engine);
                        } else {
                          _order.remove(engine);
                        }
                      }),
              ),
              IncidentAiDot(available: config.available(engine)),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  index < 0
                      ? (status?.label ?? label)
                      : '${index + 1}. ${status?.label ?? label}',
                ),
              ),
              if (index >= 0)
                for (final delta in [-1, 1])
                  IconButton(
                    key: ValueKey('incident_ai_move_${engine.id}_$delta'),
                    tooltip: '$label ${delta < 0 ? 'выше' : 'ниже'}',
                    visualDensity: VisualDensity.compact,
                    onPressed:
                        busy ||
                            index + delta < 0 ||
                            index + delta >= _order.length
                        ? null
                        : () => _move(index, delta),
                    icon: Icon(
                      delta < 0 ? Icons.arrow_upward : Icons.arrow_downward,
                      size: 18,
                    ),
                  ),
            ],
          ),
          if (!config.available(engine))
            Text(
              config.reason(engine),
              style: Theme.of(context).textTheme.bodySmall,
            ),
        ],
      ),
    );
  }
}
