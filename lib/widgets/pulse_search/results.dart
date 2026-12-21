part of 'workspace.dart';

class _Results extends StatefulWidget {
  const _Results(this.session, this.request, this.heading, this.action);
  final _Session session;
  final Map<String, dynamic> request;
  final String? heading;
  final String action;
  @override
  State<_Results> createState() => _ResultsState();
}

class _ResultsState extends State<_Results> {
  final _cancel = CancelToken();
  final _question = TextEditingController();
  final List<PulseSearchResult> _pages = [];
  bool _loading = false;
  bool _saving = false;
  Object? _error;
  _Session get session => widget.session;
  PulseSearchCatalog get catalog => session.catalog;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _cancel.cancel();
    _question.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_loading) return;
    final page = _pages.lastOrNull;
    final offset = page?.nextOffset;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await session.api.run(
        page == null
            ? widget.request
            : {'continuation': page.continuation, 'offset': offset},
        action: page == null ? widget.action : 'preview',
        cancel: _cancel,
      );
      if (result.nextOffset != null && result.nextOffset! <= (offset ?? 0)) {
        throw const FormatException();
      }
      if (mounted) _pages.add(result);
    } catch (e) {
      _error = e;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _save(String token) async {
    final value = await showDialog<({String name, bool shared})>(
      context: context,
      useRootNavigator: false,
      builder: (_) => _SaveDialog(
        catalog.allows(PermissionKey.pulseSearchShare) && _pages.first.canShare,
      ),
    );
    if (value == null || !mounted || _saving) return;
    setState(() => _saving = true);
    try {
      await session.api.add(SearchPanel.saved, {
        'name': value.name,
        'continuation': token,
        'shared': value.shared,
      });
      if (mounted) _notice(context, 'Запрос добавлен в избранное');
    } catch (e) {
      if (mounted) _notice(context, pulseSearchError(e));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _export(String token, QueryFile format) async {
    if (!catalog.canExport(_pages.first) || _saving) return;
    final ok = await _confirm(
      context,
      'Сохранить ${format.label}?',
      'В выгрузке могут быть личные данные. Выберите защищённую папку.',
      'Сохранить',
    );
    if (!ok || !mounted) return;
    setState(() => _saving = true);
    try {
      final bytes = await session.api.export(token, format.name);
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
      final name =
          'Pulse_${DateTime.now().millisecondsSinceEpoch}.${format.name}';
      if (kIsWeb) {
        await triggerWebDownload(bytes, name, mimeType: format.mimeType);
      } else {
        await FilePicker.saveFile(
          dialogTitle: 'Сохранить результат',
          fileName: name,
          type: FileType.custom,
          allowedExtensions: [format.name],
          bytes: bytes,
        );
      }
    } catch (e) {
      if (mounted) {
        _notice(
          context,
          e is DioException
              ? pulseSearchError(e)
              : 'Не удалось сохранить ${format.label}.',
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _ask(String text) {
    final question = text.trim();
    if (question.isEmpty || question.runes.length > AssistantTask.limit) return;
    FocusScope.of(context).unfocus();
    session.open(context, {
      'question': question,
      'continuation': ?_pages.first.continuation,
      'google_raw': catalog.raw,
    }, heading: question);
  }

  Future<void> _drill(int? row) async {
    final query = _pages.first.query!;
    if (row == null && query.rows.length > 1) {
      row = await showModalBottomSheet<int>(
        context: context,
        useSafeArea: true,
        isScrollControlled: true,
        constraints: const BoxConstraints(maxWidth: 740),
        builder: (context) => FractionallySizedBox(
          heightFactor: 0.72,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(18),
                child: Text(
                  'Выберите строку расчёта',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              Expanded(
                child: ListView.builder(
                  itemCount: query.displayRows.length,
                  itemBuilder: (_, index) => ListTile(
                    title: Text(query.displayRows[index].join(' · ')),
                    onTap: () => Navigator.pop(context, index),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
      if (row == null || !mounted) return;
    }
    session.open(
      context,
      {'continuation': _pages.first.continuation, 'row': ?row},
      action: 'drilldown',
      heading: 'Записи для расчёта',
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Результат'), actions: [_Menu(session)]),
    body: _pages.isEmpty
        ? _loading
              ? const Center(child: CircularProgressIndicator())
              : _Failure(_error, _load)
        : _content(_pages.first),
  );

  Widget _content(PulseSearchResult result) {
    final theme = Theme.of(context).textTheme;
    final token = result.continuation;
    final query = result.query;
    final drill = query != null && result.aggregate!.hasData && token != null;
    final choices = {
      ...result.options,
      ...?query?.clarify?.options,
      ...?query?.followups,
    };
    final short = result.total <= 8 || query != null;
    final followUp = <Widget>[
      const SizedBox(height: 10),
      SearchNotice(catalog),
      if (choices.isNotEmpty)
        Wrap(
          spacing: 6,
          children: [
            for (final option in choices)
              ActionChip(label: Text(option), onPressed: () => _ask(option)),
          ],
        ),
      TextField(
        key: const ValueKey('pulse_search_follow_up'),
        controller: _question,
        textInputAction: TextInputAction.send,
        maxLength: AssistantTask.limit,
        maxLines: 3,
        minLines: 1,
        onSubmitted: _ask,
        decoration: InputDecoration(
          labelText: token == null
              ? 'Задайте вопрос точнее'
              : 'Уточнить запрос',
          border: const OutlineInputBorder(),
          counterText: '',
          suffixIcon: IconButton(
            tooltip: 'Найти в базе',
            onPressed: () => _ask(_question.text),
            icon: const Icon(Icons.arrow_forward_rounded),
          ),
        ),
      ),
      const SizedBox(height: 8),
    ];
    return _Body([
      if (widget.heading case final text?) ...[
        Text(text, style: theme.titleMedium),
        const SizedBox(height: 8),
      ],
      if (result.source == 'chromium' && query?.reformulation == null) ...[
        if (result.reformulation case final text? when text.isNotEmpty) ...[
          Text('Понял вопрос так', style: theme.labelMedium),
          Text(text, style: theme.bodyMedium),
        ] else
          Text(
            'Формулировка уточнена в Google Поиске в режиме ИИ.',
            style: theme.bodySmall,
          ),
        const SizedBox(height: 8),
      ],
      if (result.aggregate == null)
        Text(result.answer, style: theme.bodyLarge)
      else if (query?.kind == PulseQueryKind.table && result.aggregate!.hasData)
        Text(result.answer.split('\n').first, style: theme.bodyLarge),
      for (final warning in result.warnings)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(warning, style: theme.bodyMedium),
        ),
      if (token != null)
        Wrap(
          spacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (catalog.canSave)
              TextButton.icon(
                onPressed: _saving ? null : () => _save(token),
                icon: const Icon(Icons.star_outline_rounded),
                label: const Text('В избранное'),
              ),
            if (catalog.canExport(result) &&
                (result.total > 0 || result.aggregate?.hasData == true))
              PopupMenuButton<QueryFile>(
                enabled: !_saving,
                tooltip: 'Экспорт результата',
                icon: const Icon(Icons.file_download_outlined),
                onSelected: (format) => _export(token, format),
                itemBuilder: (_) => [
                  for (final file in [QueryFile.xlsx, QueryFile.csv])
                    PopupMenuItem(value: file, child: Text(file.label)),
                ],
              ),
            if (drill)
              TextButton.icon(
                onPressed: () => _drill(null),
                icon: const Icon(Icons.manage_search),
                label: const Text('Показать записи'),
              ),
            if (_saving) const CircularProgressIndicator.adaptive(),
          ],
        ),
      if (result.aggregate case final preview?)
        PulseQueryResultView.search(
          preview: preview,
          onDrill: drill && query.kind != PulseQueryKind.scalar ? _drill : null,
        ),
      if (!short) ...followUp,
      for (final page in _pages)
        for (final group in page.groups)
          if (group.items.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.only(top: 14, bottom: 6),
              child: Text(
                '${group.title} · ${group.total}',
                style: theme.titleMedium,
              ),
            ),
            for (final item in group.items)
              Card(
                child: ListTile(
                  title: Text(item.title),
                  subtitle: _Fields(item, contacts: catalog.contacts),
                  trailing: item.ref == null
                      ? null
                      : const Icon(Icons.chevron_right),
                  onTap: item.ref == null
                      ? null
                      : () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => _Record(
                              session,
                              item.ref!,
                              page.continuation ?? token,
                            ),
                          ),
                        ),
                ),
              ),
          ],
      if (_loading)
        const LinearProgressIndicator()
      else if (_error != null)
        _Failure(_error, _load)
      else if (_pages.last.nextOffset != null)
        OutlinedButton(onPressed: _load, child: const Text('Показать ещё')),
      if (short) ...followUp,
    ]);
  }
}

class _Fields extends StatelessWidget {
  const _Fields(this.item, {required this.contacts, this.actions = false});
  final PulseSearchItem item;
  final bool contacts;
  final bool actions;
  static final _private = RegExp(
    r'телефон|контакт|почт|phone|e-?mail|whatsapp',
    caseSensitive: false,
  );
  static final _phone = RegExp(r'^[+0-9][0-9 ()-]{5,22}$');

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      if (item.matchType == 'duplicate')
        Text(
          'Значение повторяется',
          style: Theme.of(context).textTheme.labelMedium,
        ),
      if (item.matchType == 'prefix')
        Text(
          'Совпадение по началу значения',
          style: Theme.of(context).textTheme.labelMedium,
        ),
      for (final field in item.fields.entries)
        if (field.value.trim().isNotEmpty &&
            (contacts || !_private.hasMatch(field.key))) ...[
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              '${field.key} · ${field.value}',
              style: item.matchLabel == field.key
                  ? const TextStyle(fontWeight: FontWeight.w700)
                  : null,
            ),
          ),
          if (actions &&
              contacts &&
              _private.hasMatch(field.key) &&
              _phone.hasMatch(field.value.trim()))
            Wrap(
              children: [
                TextButton.icon(
                  onPressed: () async {
                    final number = field.value.replaceAll(
                      RegExp(r'[^+0-9]'),
                      '',
                    );
                    try {
                      if (await launchUrl(Uri(scheme: 'tel', path: number))) {
                        return;
                      }
                    } catch (_) {}
                    if (context.mounted) {
                      _notice(
                        context,
                        'Не удалось открыть приложение для звонков.',
                      );
                    }
                  },
                  icon: const Icon(Icons.phone_outlined),
                  label: const Text('Позвонить'),
                ),
                TextButton.icon(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: field.value));
                    if (context.mounted) _notice(context, 'Номер скопирован');
                  },
                  icon: const Icon(Icons.copy_rounded),
                  label: const Text('Скопировать номер'),
                ),
              ],
            ),
        ],
    ],
  );
}

class _Record extends ConsumerStatefulWidget {
  const _Record(this.session, this.reference, this.token);
  final _Session session;
  final SearchRef reference;
  final String? token;
  @override
  ConsumerState<_Record> createState() => _RecordState();
}

class _RecordState extends ConsumerState<_Record> {
  late Future<PulseSearchItem> _item = widget.session.api.record(
    widget.reference,
  );
  @override
  Widget build(BuildContext context) {
    final has = ref.watch(permissionStateProvider).hasPermission;
    final session = widget.session;
    final reference = widget.reference;
    final title = session.catalog.titleOf(reference.kind) ?? 'Карточка';
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: FutureBuilder(
        future: _item,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          final item = snapshot.data;
          if (item == null) {
            return _Failure(
              snapshot.error,
              () => setState(() => _item = session.api.record(reference)),
            );
          }
          final full = switch (reference.kind) {
            'houses' when has(PermissionKey.savedLocationRead) => _HouseInfo(
              widget.session.api,
              reference.id,
            ),
            'meters' when has(PermissionKey.meterRead) => MeterDetailScreen(
              meterId: reference.id,
            ),
            'boilers' when has(PermissionKey.boilerHouseRead) =>
              BoilerDigitalTwinScreen(
                boilerHouseId: reference.id,
                initialTitle: item.title,
              ),
            'accounts' when has(PermissionKey.accountRead) =>
              AccountDetailsScreen(
                accountId: reference.id,
                accountTitle: item.title,
              ),
            'incidents' when has(PermissionKey.incidentRead) =>
              IncidentDetailScreen(incidentId: reference.id),
            _ => null,
          };
          return _Body([
            Text(item.title, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 10),
            _Fields(item, contacts: session.catalog.contacts, actions: true),
            if (full != null)
              OutlinedButton.icon(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(builder: (_) => full),
                ),
                icon: const Icon(Icons.open_in_new),
                label: Text(switch (reference.kind) {
                  'houses' => 'Информация о доме',
                  'boilers' => 'Цифровой двойник',
                  _ => 'Открыть полную карточку',
                }),
              ),
            if (widget.token != null && item.related.isNotEmpty) ...[
              const Divider(height: 30),
              Text(
                'Связанные записи',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              for (final link in item.related)
                if (link.id != 'phones' || session.catalog.contacts)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(link.title),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => session.open(
                      context,
                      {
                        'continuation': widget.token,
                        'kind': reference.kind,
                        'id': reference.id,
                        'source': link.id,
                      },
                      heading: link.title,
                      action: 'related',
                    ),
                  ),
            ],
          ]);
        },
      ),
    );
  }
}

class _HouseInfo extends ConsumerStatefulWidget {
  const _HouseInfo(this.api, this.id);
  final PulseSearchService api;
  final int id;
  @override
  ConsumerState<_HouseInfo> createState() => _HouseInfoState();
}

class _HouseInfoState extends ConsumerState<_HouseInfo> {
  late Future<SavedLocationResponse> _location = widget.api.house(widget.id);
  @override
  Widget build(BuildContext context) {
    final hasRso = ref.watch(currentOrganizationFunctionProvider).hasRso;
    return Scaffold(
      appBar: AppBar(title: const Text('Дом')),
      body: FutureBuilder(
        future: _location,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          final location = snapshot.data;
          if (location == null) {
            return _Failure(
              snapshot.error,
              () => setState(() => _location = widget.api.house(widget.id)),
            );
          }
          return _Body([
            HouseInfoCard(location: location, showThermalServices: hasRso),
          ]);
        },
      ),
    );
  }
}

class _SaveDialog extends StatefulWidget {
  const _SaveDialog(this.canShare, {this.name, this.shared = false});
  final String? name;
  final bool shared;
  final bool canShare;
  @override
  State<_SaveDialog> createState() => _SaveDialogState();
}

class _SaveDialogState extends State<_SaveDialog> {
  late String _name = widget.name ?? '';
  late bool _shared = widget.shared;
  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.name == null ? 'Сохранить запрос' : 'Изменить запрос'),
    scrollable: true,
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextFormField(
          initialValue: widget.name,
          maxLength: 100,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Название',
            helperText: 'Не указывайте личные данные',
          ),
          onChanged: (s) => setState(() => _name = s.trim()),
        ),
        if (widget.canShare)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Поделиться с организацией'),
            subtitle: const Text(
              'Коллеги увидят результаты в рамках своих прав.',
            ),
            value: _shared,
            onChanged: (v) => setState(() => _shared = v ?? false),
          ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed: _name.isEmpty
            ? null
            : () => Navigator.pop(context, (name: _name, shared: _shared)),
        child: const Text('Сохранить'),
      ),
    ],
  );
}
