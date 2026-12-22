import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../help/accountant_guide.dart';
import '../models/permission_key.dart';
import '../services/permission_service.dart';
import '../utils/app_theme.dart';
import '../utils/meter_number.dart';
import '../widgets/ios_ui.dart';
import '../widgets/offline_guard.dart';
import 'billing_screen.dart';
import 'gis_screen.dart';
import 'meters/meter_bulk_readings_screen.dart';
import 'receipt_generation_screen.dart';
import 'resource_rules_screen.dart';

export '../help/accountant_guide.dart' show AccountantTopic;

Future<void> openAccountantHelp(
  BuildContext context, {
  AccountantTopic topic = AccountantTopic.start,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute<void>(
    settings: RouteSettings(name: '/help/accountant/${topic.name}'),
    builder: (_) => AccountantHelpScreen(initialTopic: topic),
  ),
);

class AccountantHelpButton extends StatelessWidget {
  final AccountantTopic topic;

  const AccountantHelpButton(this.topic, {super.key});

  @override
  Widget build(BuildContext context) => IconButton(
    key: const ValueKey('accountant_help_button'),
    tooltip: 'Инструкция бухгалтера',
    icon: Icon(Icons.help_outline_rounded, color: AppTheme.accent(context)),
    onPressed: () => openAccountantHelp(context, topic: topic),
  );
}

class AccountantHelpScreen extends StatefulWidget {
  final AccountantTopic initialTopic;

  const AccountantHelpScreen({
    super.key,
    this.initialTopic = AccountantTopic.start,
  });

  @override
  State<AccountantHelpScreen> createState() => _AccountantHelpScreenState();
}

class _AccountantHelpScreenState extends State<AccountantHelpScreen> {
  late AccountantTopic _topic = widget.initialTopic;
  final _query = TextEditingController();
  final _searchAnchor = GlobalKey();
  final _done = <int>{};
  final _scroll = ScrollController(keepScrollOffset: false);
  final _target = GlobalKey();
  GuideArticle? _jumpTo;
  String _search = '';

  @override
  void dispose() {
    _scroll.dispose();
    _query.dispose();
    super.dispose();
  }

  void _changed(String value) {
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() {
      _search = value.trim();
      _jumpTo = null;
    });
  }

  void _select(AccountantTopic topic, [GuideArticle? target]) {
    FocusScope.of(context).unfocus();
    _query.clear();
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() {
      _search = '';
      _topic = topic;
      _jumpTo = target;
    });
    if (target != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !identical(target, _jumpTo)) return;
        final anchor = _target.currentContext;
        if (anchor != null) Scrollable.ensureVisible(anchor);
      });
    }
  }

  // Для чтения справки сессия и подключение не нужны. Права проверяем
  // только при переходе из инструкции к рабочему разделу.
  void _open(GuideDestination destination) {
    FocusScope.of(context).unfocus();
    final permissions = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(permissionStateProvider);
    final allowed = switch (destination) {
      GuideDestination.readings => permissions.hasPermission(
        PermissionKey.meterRead,
      ),
      GuideDestination.gis =>
        permissions.hasPermission(PermissionKey.dataExport) ||
            permissions.hasPermission(PermissionKey.dataImport),
      _ => permissions.hasPermission(PermissionKey.accountRead),
    };
    if (!allowed) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Нет доступа к разделу. Проверьте права в выбранной организации.',
          ),
        ),
      );
      return;
    }
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        settings: RouteSettings(name: '/accountant/${destination.name}'),
        builder: (_) => switch (destination) {
          GuideDestination.rules => const ResourceRulesScreen(),
          GuideDestination.readings => const MeterBulkReadingsScreen(),
          GuideDestination.billing => const BillingScreen(),
          GuideDestination.receipts => const ReceiptGenerationScreen(),
          GuideDestination.gis => const OfflineGuard(
            feature: 'ГИС ЖКХ',
            child: GisScreen(),
          ),
        },
      ),
    );
  }

  Future<void> _contents() async {
    FocusScope.of(context).unfocus();
    final selection = await showModalBottomSheet<Object>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => FractionallySizedBox(
        heightFactor: .84,
        child: SafeArea(
          top: false,
          child: _Directory(
            selected: _topic,
            onSelect: (topic) => Navigator.pop(context, topic),
            onOpen: (page) => Navigator.pop(context, page),
          ),
        ),
      ),
    );
    if (!mounted) return;
    if (selection is AccountantTopic) _select(selection);
    if (selection is GuideDestination) _open(selection);
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 960;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          wide ? 'Инструкция бухгалтера УК и РСО' : 'Инструкция бухгалтера',
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          if (!wide)
            IconButton(
              key: const ValueKey('accountant_contents'),
              onPressed: _contents,
              icon: const Icon(Icons.menu_book_rounded),
              tooltip: 'Разделы и быстрые переходы',
            ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: IosAdaptiveBody(
          maxWidth: 1180,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (wide)
                SizedBox(
                  width: 300,
                  child: _Directory(
                    selected: _topic,
                    onSelect: _select,
                    onOpen: _open,
                  ),
                ),
              Expanded(
                child: Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 820),
                    child: LayoutBuilder(
                      builder: (context, box) =>
                          _readingPane(context, wide, box.maxHeight),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _readingPane(BuildContext context, bool wide, double height) {
    final colors = Theme.of(context).colorScheme;
    final searching = _search.isNotEmpty;
    final matches = searching
        ? findAccountantHelp(_search)
        : const <GuideMatch>[];
    final search = Padding(
      key: _searchAnchor,
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: TextField(
        key: const ValueKey('accountant_search'),
        controller: _query,
        onChanged: _changed,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          hintText: 'Тема или текст ошибки',
          hintMaxLines: 1,
          prefixIcon: const Icon(Icons.search_rounded),
          suffixIcon: _query.text.isEmpty
              ? null
              : IconButton(
                  tooltip: 'Очистить поиск',
                  icon: const Icon(Icons.cancel_outlined),
                  onPressed: () => _select(_topic),
                ),
          filled: true,
          fillColor: colors.surface,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)),
        ),
      ),
    );
    final pinSearch = height >= 158;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: wide ? 18 : 12),
      child: Column(
        children: [
          if (pinSearch) search,
          Expanded(
            child: CustomScrollView(
              controller: _scroll,
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              slivers: [
                if (!pinSearch) SliverToBoxAdapter(child: search),
                if (searching && matches.isEmpty)
                  SliverToBoxAdapter(
                    child: IosGlassCard(
                      padding: const EdgeInsets.all(18),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Совпадений нет',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          const SizedBox(height: 8),
                          const Text(
                            'Сократите запрос или введите код ошибки, например PD_COMPONENT_MAPPING.',
                          ),
                          TextButton(
                            onPressed: () => _select(AccountantTopic.errors),
                            child: const Text('Все ошибки и предупреждения'),
                          ),
                        ],
                      ),
                    ),
                  )
                else if (searching) ...[
                  SliverToBoxAdapter(
                    child: IosSectionHeader(
                      'Найдено материалов · ${matches.length}',
                    ),
                  ),
                  // Короткий запрос может совпасть почти со всей инструкцией.
                  SliverList.builder(
                    itemCount: matches.length,
                    itemBuilder: (context, index) {
                      final match = matches[index];
                      return _article(
                        context,
                        match.article,
                        result: match.topic,
                      );
                    },
                  ),
                ] else
                  SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _header(context, wide),
                        for (final article in accountantGuide[_topic]!)
                          _article(context, article),
                        if (!wide)
                          TextButton.icon(
                            onPressed: _contents,
                            icon: const Icon(Icons.menu_book_outlined),
                            label: const Text('Разделы и быстрые переходы'),
                          ),
                        if (_topic != AccountantTopic.values.last)
                          OutlinedButton(
                            onPressed: () => _select(
                              AccountantTopic.values[_topic.index + 1],
                            ),
                            child: Text(
                              'Далее · ${AccountantTopic.values[_topic.index + 1].label}',
                            ),
                          ),
                      ],
                    ),
                  ),
                const SliverToBoxAdapter(child: SizedBox(height: 28)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _header(BuildContext context, bool wide) {
    final accent = AppTheme.accent(context);
    final chapter =
        'Раздел ${_topic.index + 1} из ${AccountantTopic.values.length}';
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (wide)
            Text(
              chapter,
              style: TextStyle(color: accent, fontWeight: FontWeight.w600),
            )
          else
            TextButton.icon(
              onPressed: _contents,
              icon: const Icon(Icons.toc_rounded),
              label: Text('$chapter · Содержание'),
            ),
          Semantics(
            header: true,
            child: Text(
              _topic.title,
              style: Theme.of(context).textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w700,
                height: 1.22,
              ),
            ),
          ),
          if (_topic == AccountantTopic.start)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text(
                'Для УК и РСО. Инструкция и учебные примеры работают без интернета. '
                'Все суммы условные. Для начисления сверяйтесь с действующими ставками и основаниями.',
              ),
            ),
          if (_topic == AccountantTopic.billing) ...[
            const SizedBox(height: 10),
            const Text(
              'Отмечайте выполненные шаги. Отметки действуют до выхода из инструкции и не меняют начисления.',
            ),
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              children: [
                Text('Выполнено ${_done.length} из 7'),
                TextButton(
                  onPressed: _done.isEmpty ? null : () => setState(_done.clear),
                  child: const Text('Сбросить отметки'),
                ),
              ],
            ),
            LinearProgressIndicator(value: _done.length / 7),
          ],
        ],
      ),
    );
  }

  Widget _article(
    BuildContext context,
    GuideArticle article, {
    AccountantTopic? result,
  }) {
    final cs = Theme.of(context).colorScheme;
    final style = Theme.of(context).textTheme;
    final accent = AppTheme.accent(context);
    final step = article.step;
    final problem = article.fix != null;
    return IosGlassCard(
      key: result == null && identical(_jumpTo, article)
          ? _target
          : ObjectKey(article),
      padding: const EdgeInsets.all(16),
      margin: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (result != null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => _select(result, article),
                icon: const Icon(Icons.arrow_forward_rounded, size: 18),
                label: Text('В раздел «${result.label}»'),
              ),
            ),
          if (step != null)
            CheckboxListTile(
              key: ValueKey('accountant_step_$step'),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: _done.contains(step),
              onChanged: (v) => setState(() {
                if (v == true) {
                  _done.add(step);
                } else {
                  _done.remove(step);
                }
              }),
              title: Text(
                '$step. ${article.title}',
                style: style.titleMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
            )
          else
            Text(
              article.title,
              style: style.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
                color: problem ? cs.error : cs.onSurface,
              ),
            ),
          const SizedBox(height: 8),
          if (problem)
            Text(
              'Причина',
              style: style.labelLarge?.copyWith(color: cs.onSurfaceVariant),
            ),
          Text(article.text, style: style.bodyLarge?.copyWith(height: 1.42)),
          if (article.fix case final fix?) ...[
            const SizedBox(height: 10),
            Text(
              'Что сделать',
              style: style.labelLarge?.copyWith(color: accent),
            ),
            Text(fix, style: style.bodyLarge?.copyWith(height: 1.42)),
          ],
          if (article.example case final example?)
            IosGlassCard(
              tintColor: accent,
              margin: const EdgeInsets.only(top: 12),
              padding: const EdgeInsets.all(12),
              child: Text(
                example,
                style: style.bodyMedium?.copyWith(height: 1.45),
              ),
            ),
          if (article.hotWaterDemo) const _HotWaterExample(),
          if (article.destination case final destination?)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                icon: const Icon(Icons.arrow_outward_rounded, size: 18),
                label: Text(destination.label),
                onPressed: () => _open(destination),
              ),
            ),
        ],
      ),
    );
  }
}

class _Directory extends StatelessWidget {
  final AccountantTopic selected;
  final ValueChanged<AccountantTopic> onSelect;
  final ValueChanged<GuideDestination> onOpen;
  const _Directory({
    required this.selected,
    required this.onSelect,
    required this.onOpen,
  });

  @override
  Widget build(BuildContext context) {
    final accent = AppTheme.accent(context);
    return SingleChildScrollView(
      primary: false,
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 30),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const IosSectionHeader('Содержание'),
          IosGlassCard(
            child: Column(
              children: [
                for (final topic in AccountantTopic.values)
                  Material(
                    color: topic == selected
                        ? accent.withAlpha(24)
                        : Colors.transparent,
                    child: ListTile(
                      key: ValueKey('accountant_topic_${topic.name}'),
                      selected: topic == selected,
                      selectedColor: accent,
                      leading: Text(
                        '${topic.index + 1}',
                        style: TextStyle(
                          color: accent,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      minLeadingWidth: 18,
                      horizontalTitleGap: 6,
                      title: Text(topic.label),
                      onTap: () => onSelect(topic),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 22),
          const IosSectionHeader('Быстрые переходы'),
          IosGlassCard(
            child: Material(
              color: Colors.transparent,
              child: Column(
                children: [
                  for (final page in GuideDestination.values)
                    ListTile(
                      key: ValueKey('accountant_open_${page.name}'),
                      title: Text(page.label),
                      trailing: Icon(
                        Icons.arrow_outward_rounded,
                        color: accent,
                        size: 18,
                      ),
                      onTap: () => onOpen(page),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Учебные значения из пяти месяцев тестового дома. Ничего не сохраняется.
class _HotWaterExample extends StatefulWidget {
  const _HotWaterExample();

  @override
  State<_HotWaterExample> createState() => _HotWaterExampleState();
}

class _HotWaterExampleState extends State<_HotWaterExample> {
  int _cubes = 3;

  @override
  Widget build(BuildContext context) {
    final quantity = MeterNumber.parse('$_cubes');
    final energy = quantity.multiply(MeterNumber.parse('0.058'));
    final water = quantity.multiply(MeterNumber.parse('48.51'));
    final heat = energy.multiply(MeterNumber.parse('3280'));
    String rubles(MeterNumber n) =>
        n.format(minFrac: 2, maxFrac: 2, comma: true);
    return IosGlassCard(
      tintColor: AppTheme.accent(context),
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Учебный пример. Вода стоит 48,51 ₽/м³. На подогрев 1 м³ уходит 0,058 Гкал по 3 280 ₽/Гкал.',
          ),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              IconButton(
                tooltip: 'Уменьшить расход на 1 м³',
                icon: const Icon(Icons.remove_circle_outline),
                onPressed: _cubes > 0 ? () => setState(() => _cubes--) : null,
              ),
              Text(
                '$_cubes м³',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              IconButton(
                tooltip: 'Увеличить расход на 1 м³',
                icon: const Icon(Icons.add_circle_outline),
                onPressed: _cubes < 100 ? () => setState(() => _cubes++) : null,
              ),
            ],
          ),
          Text(
            'Вода · $_cubes × 48,51 = ${rubles(water)} ₽\n'
            'Тепло · $_cubes × 0,058 = ${energy.toDisplayString()} Гкал\n'
            'Подогрев · ${energy.toDisplayString()} × 3 280 = ${rubles(heat)} ₽',
          ),
          const SizedBox(height: 6),
          Semantics(
            liveRegion: true,
            child: Text(
              'ГВС · ${rubles(water + heat)} ₽',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
        ],
      ),
    );
  }
}
