import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Список причин / замечаний импорта: ВСЕ строки, поиск и копирование.
///
/// Раньше причины показывались первыми 6–50 строками, а остальное
/// терялось: при 500 помещениях оператор не мог ни прочитать их, ни
/// скопировать, чтобы разобрать вне приложения. Здесь список
/// прокручивается целиком (ленивая отрисовка выдерживает тысячи строк),
/// текст выделяется, а «Копировать» кладёт в буфер все строки — или
/// только найденные поиском.
class CopyableReasons extends StatefulWidget {
  /// Заголовок без числа: «Причины», «Ошибки».
  final String title;
  final List<String> items;

  /// Сколько строк было на сервере, если он отдал не все (предел ответа).
  final int? total;

  /// Раскрыть сразу — для коротких списков.
  final bool initiallyExpanded;
  final Color? accent;

  const CopyableReasons({
    super.key,
    required this.items,
    this.title = 'Причины',
    this.total,
    this.initiallyExpanded = false,
    this.accent,
  });

  @override
  State<CopyableReasons> createState() => _CopyableReasonsState();
}

class _CopyableReasonsState extends State<CopyableReasons> {
  final _search = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  List<String> get _visible {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return widget.items;
    return widget.items.where((e) => e.toLowerCase().contains(q)).toList();
  }

  Future<void> _copy(List<String> lines) async {
    await Clipboard.setData(ClipboardData(text: lines.join('\n')));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Скопировано строк: ${lines.length}'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();
    final cs = Theme.of(context).colorScheme;
    final visible = _visible;
    final total = widget.total ?? widget.items.length;
    final cut = total > widget.items.length;

    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      childrenPadding: EdgeInsets.zero,
      initiallyExpanded: widget.initiallyExpanded,
      title: Text(
        '${widget.title} ($total)',
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: widget.accent,
        ),
      ),
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            final search = TextField(
              controller: _search,
              style: const TextStyle(fontSize: 12.5),
              onChanged: (v) => setState(() => _query = v),
              decoration: InputDecoration(
                isDense: true,
                prefixIcon: const Icon(Icons.search_rounded, size: 18),
                hintText: 'Поиск по тексту',
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(18),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(18),
                  borderSide: BorderSide(color: cs.onSurface.withAlpha(28)),
                ),
              ),
            );
            final copy = FilledButton.tonalIcon(
              onPressed: visible.isEmpty ? null : () => _copy(visible),
              icon: const Icon(Icons.copy_all_rounded, size: 17),
              label: Text(
                _query.trim().isEmpty
                    ? 'Копировать все'
                    : 'Копировать найденные (${visible.length})',
                style: const TextStyle(fontSize: 12),
              ),
            );
            if (constraints.maxWidth < 480 ||
                MediaQuery.textScalerOf(context).scale(12) > 15) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [search, const SizedBox(height: 8), copy],
              );
            }
            return Row(
              children: [
                Expanded(child: search),
                const SizedBox(width: 8),
                copy,
              ],
            );
          },
        ),
        if (cut)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              'Показано ${widget.items.length} из $total строк.',
              style: TextStyle(fontSize: 11, color: cs.error),
            ),
          ),
        const SizedBox(height: 8),
        Container(
          constraints: const BoxConstraints(maxHeight: 340),
          decoration: BoxDecoration(
            color: cs.surfaceContainerHighest.withAlpha(90),
            border: Border.all(color: cs.onSurface.withAlpha(24)),
            borderRadius: BorderRadius.circular(14),
          ),
          child: visible.isEmpty
              ? const Padding(
                  padding: EdgeInsets.all(12),
                  child: Text(
                    'Ничего не найдено',
                    style: TextStyle(fontSize: 12),
                  ),
                )
              : ListView.builder(
                  shrinkWrap: true,
                  padding: const EdgeInsets.all(8),
                  itemCount: visible.length,
                  itemBuilder: (_, i) => Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: SelectableText(
                      visible[i],
                      style: const TextStyle(fontSize: 11.5),
                    ),
                  ),
                ),
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}
