import 'package:flutter/material.dart';

import '../models/import_policy_models.dart';
import '../utils/app_theme.dart';
import 'ios_ui.dart';

/// Гранулярная панель настройки политики обновления полей (3 состояния на поле):
///   - «Перезаписать» (`overwrite`)
///   - «Если пусто» (`fill_empty`)
///   - «Не менять» (`skip`)
///
/// Поддерживает быстрые пресеты, пользовательские профили, 1-клик переключение
/// всей группы и пополевую матрицу по сущностям (Дома / ЛС / ПД).
class FieldUpdatePolicyCard extends StatelessWidget {
  final ImportPolicySchema schema;
  final String scenarioTag;
  final ImportUpdatePolicy policy;
  final ValueChanged<ImportUpdatePolicy> onChanged;
  final List<SavedPolicyProfile> savedProfiles;
  final Future<void> Function(String profileName)? onSaveProfile;
  final ValueChanged<String>? onDeleteProfile;
  final bool enabled;
  final bool initiallyExpanded;

  const FieldUpdatePolicyCard({
    super.key,
    required this.schema,
    required this.scenarioTag,
    required this.policy,
    required this.onChanged,
    this.savedProfiles = const [],
    this.onSaveProfile,
    this.onDeleteProfile,
    this.enabled = true,
    this.initiallyExpanded = false,
  });

  List<ImportPresetMeta> get _sortedPresets {
    final rec = <ImportPresetMeta>[];
    final rest = <ImportPresetMeta>[];
    for (final p in schema.presets) {
      if (p.recommendedFor.contains(scenarioTag)) {
        rec.add(p);
      } else {
        rest.add(p);
      }
    }
    return [...rec, ...rest];
  }

  void _applyPreset(ImportPresetMeta preset) {
    // Сохраняем текущие настройки missing (create_missing_houses, house_boiler_map),
    // чтобы выбор пресета полей не сбрасывал выбранную политику создания домов.
    onChanged(
      preset.policy.copyWith(
        presetId: preset.id,
        missing: policy.missing,
      ),
    );
  }

  Future<void> _promptSaveProfile(BuildContext context) async {
    if (onSaveProfile == null) return;
    final name = await showDialog<String>(
      context: context,
      builder: (_) => const _SaveProfileDialog(),
    );
    if (name != null && name.isNotEmpty) {
      await onSaveProfile!(name);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final orange = AppTheme.orange(context);
    final entities = schema.entitiesForScenario(scenarioTag);
    final counts = policy.countModes(entities);

    final summaryText =
        'Перезаписать: ${counts.overwrite} · Если пусто: ${counts.fillEmpty} · Не менять: ${counts.skip}';

    return IosGlassCard(
      tintColor: counts.overwrite > 0 ? orange : null,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IosSquircleIcon(
                icon: Icons.tune_rounded,
                color: counts.overwrite > 0 ? orange : accent,
                size: 32,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Политика обновления полей',
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      summaryText,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: cs.onSurface.withAlpha(155),
                      ),
                    ),
                  ],
                ),
              ),
              if (onSaveProfile != null)
                IconButton(
                  key: const ValueKey('policy_save_profile_btn'),
                  tooltip: 'Сохранить профиль',
                  onPressed: enabled ? () => _promptSaveProfile(context) : null,
                  icon: Icon(Icons.bookmark_add_outlined,
                      size: 20, color: accent),
                ),
            ],
          ),
          const SizedBox(height: 10),
          // Пресеты + сохранённые профили
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final preset in _sortedPresets)
                ChoiceChip(
                  key: ValueKey('policy_preset_${preset.id}'),
                  selected: policy.presetId == preset.id,
                  label: Text(
                    preset.label,
                    style: const TextStyle(fontSize: 12),
                  ),
                  visualDensity: VisualDensity.compact,
                  onSelected: enabled ? (_) => _applyPreset(preset) : null,
                ),
              for (final profile in savedProfiles)
                InputChip(
                  key: ValueKey('policy_saved_${profile.id}'),
                  avatar: const Icon(Icons.bookmark_rounded, size: 15),
                  label: Text(
                    profile.name,
                    style: const TextStyle(fontSize: 12),
                  ),
                  visualDensity: VisualDensity.compact,
                  onPressed: enabled
                      ? () => onChanged(
                            profile.policy.copyWith(missing: policy.missing),
                          )
                      : null,
                  onDeleted: (enabled && onDeleteProfile != null)
                      ? () => onDeleteProfile!(profile.id)
                      : null,
                ),
            ],
          ),
          if (policy.presetId != null) ...[
            Builder(
              builder: (_) {
                final activePreset = schema.presetById(policy.presetId!);
                if (activePreset == null) return const SizedBox.shrink();
                return Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    activePreset.description,
                    style: TextStyle(
                      fontSize: 11.5,
                      height: 1.35,
                      color: cs.onSurface.withAlpha(160),
                    ),
                  ),
                );
              },
            ),
          ],
          const SizedBox(height: 6),
          // Раскрываемая пополевая матрица
          Theme(
            data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              key: const ValueKey('policy_matrix_expansion'),
              initiallyExpanded: initiallyExpanded,
              tilePadding: EdgeInsets.zero,
              childrenPadding: const EdgeInsets.only(top: 4, bottom: 4),
              title: Text(
                'Настроить по каждому полю',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: accent,
                ),
              ),
              subtitle: Text(
                'Пустые ячейки из файла никогда не стирают значения в базе',
                style: TextStyle(
                  fontSize: 11,
                  color: cs.onSurface.withAlpha(135),
                ),
              ),
              children: [
                for (final entity in entities)
                  _EntityPolicySection(
                    entity: entity,
                    entityPolicy: policy.entityPolicy(entity.key),
                    enabled: enabled,
                    onEntityChanged: (nextEntityPolicy) => onChanged(
                      policy.withEntityPolicy(entity.key, nextEntityPolicy),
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

class _EntityPolicySection extends StatelessWidget {
  final ImportEntityCatalog entity;
  final EntityFieldPolicy entityPolicy;
  final bool enabled;
  final ValueChanged<EntityFieldPolicy> onEntityChanged;

  const _EntityPolicySection({
    required this.entity,
    required this.entityPolicy,
    required this.enabled,
    required this.onEntityChanged,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      key: ValueKey('policy_entity_${entity.key}'),
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withAlpha(70),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: cs.outlineVariant.withAlpha(80)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  entity.label,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface,
                  ),
                ),
              ),
              _ModeTriToggle(
                activeMode: _uniformMode(entity.allFields.map((f) => f.key)),
                enabled: enabled,
                compact: true,
                keyPrefix: 'policy_entity_all_${entity.key}',
                onSelected: (mode) => onEntityChanged(
                  EntityFieldPolicy(defaultMode: mode, fields: const {}),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          for (final group in entity.groups) ...[
            _GroupPolicyBlock(
              entityKey: entity.key,
              group: group,
              entityPolicy: entityPolicy,
              enabled: enabled,
              onEntityChanged: onEntityChanged,
            ),
          ],
        ],
      ),
    );
  }

  FieldUpdateMode? _uniformMode(Iterable<String> keys) {
    FieldUpdateMode? first;
    for (final k in keys) {
      final m = entityPolicy.modeFor(k);
      if (first == null) {
        first = m;
      } else if (first != m) {
        return null;
      }
    }
    return first;
  }
}

class _GroupPolicyBlock extends StatelessWidget {
  final String entityKey;
  final ImportFieldGroupMeta group;
  final EntityFieldPolicy entityPolicy;
  final bool enabled;
  final ValueChanged<EntityFieldPolicy> onEntityChanged;

  const _GroupPolicyBlock({
    required this.entityKey,
    required this.group,
    required this.entityPolicy,
    required this.enabled,
    required this.onEntityChanged,
  });

  FieldUpdateMode? get _groupUniformMode {
    FieldUpdateMode? first;
    for (final f in group.fields) {
      final m = entityPolicy.modeFor(f.key);
      if (first == null) {
        first = m;
      } else if (first != m) {
        return null;
      }
    }
    return first;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  group.label.toUpperCase(),
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.4,
                    color: cs.onSurface.withAlpha(135),
                  ),
                ),
              ),
              _ModeTriToggle(
                activeMode: _groupUniformMode,
                enabled: enabled,
                compact: true,
                keyPrefix: 'policy_group_${entityKey}_${group.key}',
                onSelected: (mode) => onEntityChanged(
                  entityPolicy.withGroupMode(
                    group.fields.map((f) => f.key),
                    mode,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          for (final field in group.fields)
            _FieldPolicyRow(
              entityKey: entityKey,
              field: field,
              mode: entityPolicy.modeFor(field.key),
              enabled: enabled,
              onModeChanged: (m) =>
                  onEntityChanged(entityPolicy.withFieldMode(field.key, m)),
            ),
        ],
      ),
    );
  }
}

class _FieldPolicyRow extends StatelessWidget {
  final String entityKey;
  final ImportFieldMeta field;
  final FieldUpdateMode mode;
  final bool enabled;
  final ValueChanged<FieldUpdateMode> onModeChanged;

  const _FieldPolicyRow({
    required this.entityKey,
    required this.field,
    required this.mode,
    required this.enabled,
    required this.onModeChanged,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final toggle = _ModeTriToggle(
      activeMode: mode,
      enabled: enabled,
      compact: false,
      keyPrefix: 'policy_field_${entityKey}_${field.key}',
      onSelected: onModeChanged,
    );

    final labelCol = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          field.label,
          style: TextStyle(fontSize: 12.5, color: cs.onSurface),
        ),
        if (field.description != null && field.description!.isNotEmpty)
          Text(
            field.description!,
            style: TextStyle(
              fontSize: 10.5,
              color: cs.onSurface.withAlpha(130),
            ),
          ),
      ],
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final narrow = constraints.maxWidth < 430;
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: narrow
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    labelCol,
                    const SizedBox(height: 4),
                    toggle,
                  ],
                )
              : Row(
                  children: [
                    Expanded(child: labelCol),
                    const SizedBox(width: 8),
                    toggle,
                  ],
                ),
        );
      },
    );
  }
}

class _ModeTriToggle extends StatelessWidget {
  final FieldUpdateMode? activeMode;
  final bool enabled;
  final bool compact;
  final String keyPrefix;
  final ValueChanged<FieldUpdateMode> onSelected;

  const _ModeTriToggle({
    required this.activeMode,
    required this.enabled,
    required this.compact,
    required this.keyPrefix,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final orange = AppTheme.orange(context);
    final accent = AppTheme.accent(context);

    Color colorFor(FieldUpdateMode m) => switch (m) {
          FieldUpdateMode.overwrite => orange,
          FieldUpdateMode.fillEmpty => accent,
          FieldUpdateMode.skip => cs.onSurface.withAlpha(155),
        };

    return Container(
      decoration: BoxDecoration(
        color: cs.surface.withAlpha(180),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: cs.outlineVariant.withAlpha(110)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final m in const [
            FieldUpdateMode.overwrite,
            FieldUpdateMode.fillEmpty,
            FieldUpdateMode.skip,
          ])
            _pill(
              context: context,
              mode: m,
              selected: activeMode == m,
              tint: colorFor(m),
            ),
        ],
      ),
    );
  }

  Widget _pill({
    required BuildContext context,
    required FieldUpdateMode mode,
    required bool selected,
    required Color tint,
  }) {
    final cs = Theme.of(context).colorScheme;
    return InkWell(
      key: ValueKey('${keyPrefix}_${mode.apiValue}'),
      onTap: enabled ? () => onSelected(mode) : null,
      borderRadius: BorderRadius.circular(7),
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 6 : 8,
          vertical: compact ? 3 : 5,
        ),
        decoration: BoxDecoration(
          color: selected ? tint.withAlpha(38) : Colors.transparent,
          borderRadius: BorderRadius.circular(7),
          border: selected ? Border.all(color: tint.withAlpha(140)) : null,
        ),
        child: Text(
          compact ? mode.shortLabel : mode.label,
          style: TextStyle(
            fontSize: compact ? 10.5 : 11,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? tint : cs.onSurface.withAlpha(155),
          ),
        ),
      ),
    );
  }
}

class _SaveProfileDialog extends StatefulWidget {
  const _SaveProfileDialog();

  @override
  State<_SaveProfileDialog> createState() => _SaveProfileDialogState();
}

class _SaveProfileDialogState extends State<_SaveProfileDialog> {
  final _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Сохранить профиль полей'),
      content: TextField(
        key: const ValueKey('policy_profile_name_input'),
        controller: _ctrl,
        autofocus: true,
        decoration: const InputDecoration(
          labelText: 'Название профиля',
          hintText: 'Например: Ежемесячный XLS + ФИО',
        ),
        onSubmitted: (v) => Navigator.pop(context, v.trim()),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        FilledButton(
          key: const ValueKey('policy_profile_save_confirm_btn'),
          onPressed: () => Navigator.pop(context, _ctrl.text.trim()),
          child: const Text('Сохранить'),
        ),
      ],
    );
  }
}
