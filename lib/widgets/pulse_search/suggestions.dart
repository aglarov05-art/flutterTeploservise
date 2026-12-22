import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/pulse_suggestion.dart';

/// Tapping the question runs it. Editing is entirely local until confirmation.
class PulseSuggestions extends StatefulWidget {
  const PulseSuggestions({
    super.key,
    required this.items,
    required this.onRun,
    this.enabled = true,
    this.maxLength = PulseSuggestion.maxLength,
  });

  final List<PulseSuggestion> items;
  final Future<void> Function(String) onRun;
  final bool enabled;
  final int maxLength;

  @override
  State<PulseSuggestions> createState() => _PulseSuggestionsState();
}

class _PulseSuggestionsState extends State<PulseSuggestions> {
  bool _busy = false;
  ModalRoute<String>? _editor;

  @override
  void dispose() {
    // A standalone report can expire while its editor is still on top.
    final editor = _editor;
    if (editor != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (editor.isActive) editor.navigator?.removeRoute(editor);
      });
    }
    super.dispose();
  }

  Future<void> _select(PulseSuggestion item, {bool edit = false}) async {
    if (_busy || !widget.enabled || ModalRoute.isCurrentOf(context) == false) {
      return;
    }
    setState(() => _busy = true);
    FocusScope.of(context).unfocus();
    try {
      String? question = item.question;
      if (edit || question.runes.length > widget.maxLength) {
        final editor = DialogRoute<String>(
          context: context,
          builder: (_) => _Editor(item, widget.maxLength),
        );
        _editor = editor;
        question = await Navigator.of(context).push(editor);
        _editor = null;
      }
      if (!mounted ||
          !widget.enabled ||
          question == null ||
          !widget.items.contains(item) ||
          ModalRoute.isCurrentOf(context) == false) {
        return;
      }
      await widget.onRun(question);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final enabled = widget.enabled && !_busy;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(
              'Возможно, вы имели в виду…',
              style: theme.textTheme.titleMedium,
            ),
          ),
          for (final item in widget.items)
            Card.outlined(
              margin: const EdgeInsets.only(top: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextButton(
                    onPressed: enabled ? () => _select(item) : null,
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                    ),
                    child: Row(
                      children: [
                        Expanded(child: Text(item.question)),
                        const SizedBox(width: 8),
                        const Icon(Icons.arrow_forward_rounded, size: 20),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  TextButton.icon(
                    onPressed: enabled ? () => _select(item, edit: true) : null,
                    icon: const Icon(Icons.tune, size: 18),
                    label: Text(
                      item.parameters.isEmpty
                          ? 'Изменить вопрос'
                          : 'Изменить параметры',
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _Editor extends StatefulWidget {
  const _Editor(this.item, this.maxLength);
  final PulseSuggestion item;
  final int maxLength;

  @override
  State<_Editor> createState() => _EditorState();
}

class _EditorState extends State<_Editor> {
  late final _values = [for (final p in widget.item.parameters) p.value];
  late final _text = TextEditingController(text: widget.item.question);
  bool _manual = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _update() {
    _manual = false;
    _text.text = widget.item.render(_values);
  }

  void _close([String? value]) {
    if (ModalRoute.isCurrentOf(context) == true) {
      Navigator.pop(context, value);
    }
  }

  Widget _parameter(int index, SuggestionParameter field) {
    void change(String? value) {
      if (value == null) return;
      setState(() {
        _values[index] = value;
        _update();
      });
    }

    final decoration = InputDecoration(
      labelText: field.label,
      border: const OutlineInputBorder(),
      errorText: _manual ? null : field.error(_values[index]),
    );
    final key = ValueKey('pulse_parameter_$index');
    if (field.kind == 'choice' && field.choices.length > 1) {
      return DropdownButtonFormField<String>(
        key: key,
        initialValue: _values[index],
        isExpanded: true,
        isDense: false,
        itemHeight: null,
        decoration: decoration,
        items: [
          for (final option in field.choices)
            DropdownMenuItem(value: option, child: Text(option)),
        ],
        onChanged: _manual ? null : change,
      );
    }
    return TextFormField(
      key: key,
      initialValue: field.value,
      enabled: !_manual,
      maxLength: widget.maxLength,
      keyboardType: field.kind == 'number'
          ? TextInputType.numberWithOptions(
              decimal: field.decimals != 0,
              signed: (field.minimum ?? -1) < 0,
            )
          : TextInputType.text,
      decoration: decoration.copyWith(counterText: ''),
      onChanged: change,
    );
  }

  @override
  Widget build(BuildContext context) {
    final fields = widget.item.parameters;
    final value = _text.text.trim();
    final tooLong = value.runes.length > widget.maxLength;
    final valid =
        value.isNotEmpty &&
        !tooLong &&
        (_manual ||
            fields.indexed.every((e) => e.$2.error(_values[e.$1]) == null));
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      title: Text(fields.isEmpty ? 'Изменить вопрос' : 'Параметры вопроса'),
      content: SizedBox(
        width: 440,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (index, field) in fields.indexed) ...[
              _parameter(index, field),
              const SizedBox(height: 16),
            ],
            TextField(
              key: const ValueKey('pulse_suggestion_question'),
              controller: _text,
              minLines: 2,
              maxLines: 6,
              maxLength: widget.maxLength,
              maxLengthEnforcement: MaxLengthEnforcement.none,
              decoration: InputDecoration(
                labelText: 'Вопрос',
                border: const OutlineInputBorder(),
                errorText: tooLong ? 'Сократите вопрос' : null,
              ),
              onChanged: (value) => setState(() {
                _manual = value != widget.item.render(_values);
              }),
            ),
            if (_manual && fields.isNotEmpty)
              TextButton(
                onPressed: () => setState(_update),
                child: const Text('Восстановить вопрос из параметров'),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => _close(), child: const Text('Отмена')),
        FilledButton(
          onPressed: valid ? () => _close(value) : null,
          child: const Text('Получить ответ'),
        ),
      ],
    );
  }
}
