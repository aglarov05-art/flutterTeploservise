import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/tenant_service.dart';
import '../utils/app_theme.dart';

/// Keep the text tools on the same row as the AI action, including narrow chats.
class IncidentComposerBar extends StatelessWidget {
  const IncidentComposerBar({
    super.key,
    required this.controller,
    required this.enabled,
    required this.child,
    this.characterLimit,
  });

  final TextEditingController controller;
  final bool enabled;
  final Widget child;
  final int? characterLimit;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => Row(
      children: [
        Expanded(
          child: Align(alignment: Alignment.centerLeft, child: child),
        ),
        IncidentTextActions(
          controller: controller,
          title: 'Редактировать ответ',
          enabled: enabled,
          characterLimit: characterLimit,
          compact: box.maxWidth < MediaQuery.textScalerOf(context).scale(540),
          keyPrefix: 'incident_composer',
        ),
      ],
    ),
  );
}

Future<void> _copyText(
  BuildContext context,
  String text, {
  bool inEditor = false,
}) async {
  if (text.isEmpty) return;
  final session = TenantService.sessionGeneration;
  var message = 'Текст скопирован';
  try {
    await Clipboard.setData(ClipboardData(text: text));
  } catch (_) {
    message = 'Не удалось скопировать текст. Проверьте доступ к буферу обмена.';
  }
  if (context.mounted && session == TenantService.sessionGeneration) {
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          duration: const Duration(milliseconds: 1500),
          behavior: inEditor ? SnackBarBehavior.floating : null,
          margin: inEditor ? const EdgeInsets.fromLTRB(12, 0, 12, 68) : null,
        ),
      );
  }
}

/// Editing a separate buffer keeps Cancel safe even for an autosaved chat draft.
class IncidentTextActions extends StatefulWidget {
  const IncidentTextActions({
    super.key,
    required this.controller,
    required this.title,
    this.enabled = true,
    this.characterLimit,
    this.compact = false,
    this.keyPrefix = 'incident_text',
  });

  final TextEditingController controller;
  final String title;
  final bool enabled;
  final int? characterLimit;
  final bool compact;
  final String keyPrefix;

  @override
  State<IncidentTextActions> createState() => _IncidentTextActionsState();
}

class _IncidentTextActionsState extends State<IncidentTextActions> {
  DialogRoute<TextEditingValue>? _route;

  void _dismiss() {
    final route = _route;
    _route = null;
    if (route == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route.isActive) route.navigator?.removeRoute(route);
    });
  }

  @override
  void didUpdateWidget(IncidentTextActions oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller || !widget.enabled) {
      _dismiss();
    }
  }

  @override
  void dispose() {
    _dismiss();
    super.dispose();
  }

  Future<void> _expand() async {
    if (_route != null || !widget.enabled) return;
    final controller = widget.controller;
    final original = controller.value;
    final session = TenantService.sessionGeneration;
    final title = widget.title;
    final limit = widget.characterLimit;
    FocusScope.of(context).unfocus();
    final route = DialogRoute<TextEditingValue>(
      context: context,
      barrierDismissible: false,
      builder: (context) => ScaffoldMessenger(
        child: _Editor(
          title: title,
          initial: original,
          limit: limit,
          isCurrent: () =>
              mounted &&
              _route != null &&
              session == TenantService.sessionGeneration &&
              controller == widget.controller &&
              widget.enabled &&
              controller.text == original.text,
        ),
      ),
    );
    _route = route;
    final result = await Navigator.of(context).push(route);
    if (!mounted || route != _route) return;
    _route = null;
    if (result == null ||
        !widget.enabled ||
        session != TenantService.sessionGeneration ||
        controller != widget.controller ||
        controller.text != original.text ||
        result.text == original.text) {
      return;
    }
    controller.value = result.copyWith(composing: TextRange.empty);
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: widget.controller,
      builder: (context, value, _) {
        Widget action(
          String label,
          String key,
          IconData icon,
          VoidCallback? handler,
        ) {
          if (widget.compact) {
            return IconButton(
              key: Key(key),
              icon: Icon(icon, size: 20),
              tooltip: label,
              onPressed: handler,
              visualDensity: VisualDensity.compact,
            );
          }
          return TextButton.icon(
            key: Key(key),
            onPressed: handler,
            icon: Icon(icon, size: 17),
            label: Text(label),
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              visualDensity: VisualDensity.compact,
            ),
          );
        }

        return Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            action(
              'Развернуть',
              '${widget.keyPrefix}_expand',
              Icons.open_in_full_rounded,
              widget.enabled ? _expand : null,
            ),
            action(
              'Копировать всё',
              '${widget.keyPrefix}_copy',
              Icons.copy_all_rounded,
              widget.enabled && value.text.isNotEmpty
                  ? () => _copyText(context, widget.controller.text)
                  : null,
            ),
          ],
        );
      },
    );
  }
}

class _Editor extends StatefulWidget {
  const _Editor({
    required this.initial,
    required this.title,
    required this.limit,
    required this.isCurrent,
  });
  final TextEditingValue initial;
  final String title;
  final int? limit;
  final bool Function() isCurrent;

  @override
  State<_Editor> createState() => _EditorState();
}

class _EditorState extends State<_Editor> {
  late final _text = TextEditingController.fromValue(
    widget.initial.copyWith(
      composing: TextRange.empty,
      selection: widget.initial.selection.isValid
          ? widget.initial.selection
          : const TextSelection.collapsed(offset: 0),
    ),
  );
  final _undo = UndoHistoryController();
  final _focus = FocusNode();
  bool _conflict = false;

  @override
  void dispose() {
    _focus.dispose();
    _undo.dispose();
    _text.dispose();
    super.dispose();
  }

  void _apply() {
    if (!widget.isCurrent()) {
      setState(() => _conflict = true);
      return;
    }
    Navigator.pop(context, _text.value);
  }

  void _selectAll() {
    _focus.requestFocus();
    _text.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _text.text.length,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final wide = MediaQuery.sizeOf(context).width >= 760;
    final showLabels = wide && MediaQuery.textScalerOf(context).scale(16) <= 21;
    final accent = AppTheme.accent(context);
    final body = Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        leading: const CloseButton(),
        centerTitle: true,
        title: Text(
          widget.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontWeight: FontWeight.w600,
            fontSize: 17,
            color: colors.onSurface,
          ),
        ),
        titleSpacing: 0,
        actions: [
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: accent,
              textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
            onPressed: _conflict ? null : _apply,
            child: const Text('Готово'),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 960),
            child: Column(
              children: [
                if (_conflict)
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: Text(
                      'Исходный ответ изменился. Скопируйте свои правки перед закрытием.',
                      style: TextStyle(color: colors.error),
                    ),
                  ),
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      wide ? 26 : 12,
                      6,
                      wide ? 26 : 12,
                      0,
                    ),
                    child: TextField(
                      key: const Key('incident_text_expanded_field'),
                      controller: _text,
                      focusNode: _focus,
                      autofocus: wide,
                      undoController: _undo,
                      expands: true,
                      minLines: null,
                      maxLines: null,
                      keyboardType: TextInputType.multiline,
                      textCapitalization: TextCapitalization.sentences,
                      textInputAction: TextInputAction.newline,
                      textAlignVertical: TextAlignVertical.top,
                      style: TextStyle(
                        color: colors.onSurface,
                        fontSize: 17,
                        height: 1.5,
                      ),
                      decoration: InputDecoration(
                        filled: true,
                        fillColor: colors.surface,
                        enabledBorder: OutlineInputBorder(
                          borderSide: BorderSide(
                            color: AppTheme.glassBorder(context),
                          ),
                          borderRadius: BorderRadius.circular(18),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderSide: BorderSide(color: accent, width: 1.4),
                          borderRadius: BorderRadius.circular(18),
                        ),
                        hintText: 'Введите текст ответа',
                        contentPadding: EdgeInsets.all(wide ? 24 : 16),
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  child: Row(
                    children: [
                      ...[true, false].map(
                        (undo) => ValueListenableBuilder(
                          valueListenable: _undo,
                          builder: (context, state, _) => IconButton(
                            tooltip: undo
                                ? 'Отменить правку'
                                : 'Повторить правку',
                            onPressed: undo
                                ? (state.canUndo ? _undo.undo : null)
                                : (state.canRedo ? _undo.redo : null),
                            icon: Icon(
                              undo ? Icons.undo_rounded : Icons.redo_rounded,
                            ),
                          ),
                        ),
                      ),
                      Expanded(
                        child: ValueListenableBuilder<TextEditingValue>(
                          valueListenable: _text,
                          builder: (context, value, _) {
                            final n = value.text.characters.length;
                            final max = widget.limit;
                            return Text(
                              max == null ? '$n' : '$n / $max',
                              style: TextStyle(
                                color: max != null && n > max
                                    ? colors.error
                                    : colors.onSurfaceVariant,
                              ),
                              textAlign: TextAlign.center,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            );
                          },
                        ),
                      ),
                      if (showLabels) ...[
                        TextButton.icon(
                          onPressed: _selectAll,
                          icon: const Icon(Icons.select_all_rounded, size: 19),
                          label: const Text('Выделить всё'),
                        ),
                        TextButton.icon(
                          key: const Key('incident_text_expanded_copy'),
                          icon: const Icon(Icons.copy_all_rounded, size: 19),
                          label: const Text('Копировать всё'),
                          onPressed: () =>
                              _copyText(context, _text.text, inEditor: true),
                        ),
                      ] else ...[
                        IconButton(
                          tooltip: 'Выделить всё',
                          icon: const Icon(Icons.select_all_rounded),
                          onPressed: _selectAll,
                        ),
                        IconButton(
                          key: const Key('incident_text_expanded_copy'),
                          tooltip: 'Копировать всё',
                          icon: const Icon(Icons.copy_all_rounded),
                          onPressed: () =>
                              _copyText(context, _text.text, inEditor: true),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (!wide) return Dialog.fullscreen(child: body);
    return Dialog(
      constraints: const BoxConstraints(maxWidth: 970, maxHeight: 940),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      clipBehavior: Clip.antiAlias,
      insetPadding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
      child: body,
    );
  }
}
