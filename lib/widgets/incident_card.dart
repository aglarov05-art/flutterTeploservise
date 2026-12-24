import 'package:flutter/material.dart';
import '../models/incident_models.dart';
import '../utils/app_theme.dart';
import 'gis_appeal_deadline.dart';
import 'incident_detail/appeal_topic.dart';
import 'ios_ui.dart';

class IncidentCard extends StatefulWidget {
  final String title;
  final IncidentResponse? gisAppeal;
  final String location;
  final String timestamp;
  final String statusText;
  final bool isStatusActive;
  final Color? statusColor; // Optional override for badge/accent color
  /// colorStatus от сервера: "normal" | "partial" | "full"
  /// Используется для цвета левой полоски и бейджа: partial=оранжевый, full=красный
  final String? colorStatus;
  final String? assigneeName;
  final String? stoppedServicesText;
  final int affectedPopulationCount;
  final String? affectedPopulationLabel;
  final String? workingServicesLabel;
  final String? boilerHouseDetail;
  final String? broadcastText;
  final String? boilersInfoText; // fallback текст
  final List<int> inactiveBoilerNumbers;
  final int totalBoilersCount;
  final bool supplyFullyStopped;
  final bool isUnsynced;
  final bool isOverdue;
  final int unreadChatCount;
  final int incidentId;
  final String? affectedHousesText;
  final String? description;
  final String? lastChatMessageText;
  final String? lastChatMessageAuthor;
  final String? lastChatMessageTime;
  /// Результат сопоставления с телеметрией: "confirmed" | "not_confirmed" | "insufficient_data"
  final String? telemetryVerdict;
  /// Статус пост-контроля: "verified" | "relapse" | "pending" | "not_started"
  final String? telemetryRecoveryStatus;

  /// Какие поля показывать — ключи из `kIncidentCardFields`.
  /// Отсутствующий ключ = показывать: скрыто только то, что пользователь
  /// скрыл осознанно.
  final Map<String, bool> fieldVisibility;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry? margin;
  final Widget? trailingMenu;

  const IncidentCard({
    super.key,
    required this.title,
    this.gisAppeal,
    required this.location,
    required this.timestamp,
    required this.statusText,
    required this.isStatusActive,
    this.statusColor,
    this.colorStatus,
    this.assigneeName,
    this.stoppedServicesText,
    required this.affectedPopulationCount,
    this.affectedPopulationLabel,
    this.workingServicesLabel,
    this.boilerHouseDetail,
    this.broadcastText,
    this.boilersInfoText,
    this.inactiveBoilerNumbers = const [],
    this.totalBoilersCount = 0,
    this.supplyFullyStopped = false,
    this.isUnsynced = false,
    this.isOverdue = false,
    this.unreadChatCount = 0,
    this.incidentId = 0,
    this.affectedHousesText,
    this.description,
    this.lastChatMessageText,
    this.lastChatMessageAuthor,
    this.lastChatMessageTime,
    this.telemetryVerdict,
    this.telemetryRecoveryStatus,
    this.fieldVisibility = const {},
    this.onTap,
    this.margin,
    this.trailingMenu,
  });

  @override
  State<IncidentCard> createState() => _IncidentCardState();
}

class _IncidentCardState extends State<IncidentCard> with TickerProviderStateMixin {
  bool _motionAllowed = false;
  bool get _animateCard => _motionAllowed && widget.gisAppeal == null;

  late AnimationController _pulseController;
  late Animation<double> _pulseAnimation;

  // Непрерывная анимация подёргивания просроченных (через Ticker repeat, без Timer)
  late AnimationController _shakeController;
  late Animation<double> _shakeAnimation;

  // Непрерывная анимация мигания + подёргивания для непрочитанных сообщений чата
  late AnimationController _unreadPulseController;
  late Animation<double> _unreadPulseAnimation;
  late AnimationController _unreadShakeController;
  late Animation<double> _unreadShakeAnimation;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
    );
    _pulseAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _pulseController, curve: Curves.easeInOut),
    );

    _shakeController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2000),
    );
    _shakeAnimation = TweenSequence<double>([
      TweenSequenceItem(tween: Tween(begin: 0, end: -4), weight: 3),
      TweenSequenceItem(tween: Tween(begin: -4, end: 4), weight: 3),
      TweenSequenceItem(tween: Tween(begin: 4, end: -3), weight: 3),
      TweenSequenceItem(tween: Tween(begin: -3, end: 3), weight: 3),
      TweenSequenceItem(tween: Tween(begin: 3, end: -1.5), weight: 3),
      TweenSequenceItem(tween: Tween(begin: -1.5, end: 0), weight: 3),
      TweenSequenceItem(tween: ConstantTween<double>(0.0), weight: 82),
    ]).animate(CurvedAnimation(parent: _shakeController, curve: Curves.linear));

    _unreadPulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 950),
    );
    _unreadPulseAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _unreadPulseController, curve: Curves.easeInOut),
    );

    // Единый цикл 1800ms: первые ~450ms — чёткое подёргивание, затем пауза ~1350ms.
    // За счёт AnimationController.repeat() анимация гарантированно не прекращается
    // сама до момента прочтения (unreadChatCount == 0).
    _unreadShakeController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    );
    _unreadShakeAnimation = TweenSequence<double>([
      TweenSequenceItem(tween: Tween(begin: 0, end: -5), weight: 4),
      TweenSequenceItem(tween: Tween(begin: -5, end: 5), weight: 4),
      TweenSequenceItem(tween: Tween(begin: 5, end: -3.5), weight: 4),
      TweenSequenceItem(tween: Tween(begin: -3.5, end: 3.5), weight: 4),
      TweenSequenceItem(tween: Tween(begin: 3.5, end: -1.5), weight: 4),
      TweenSequenceItem(tween: Tween(begin: -1.5, end: 0), weight: 4),
      TweenSequenceItem(tween: ConstantTween<double>(0.0), weight: 76),
    ]).animate(CurvedAnimation(parent: _unreadShakeController, curve: Curves.linear));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _motionAllowed = !MediaQuery.disableAnimationsOf(context) &&
        !MediaQuery.accessibleNavigationOf(context);
    _syncAnimations();
  }

  void _syncAnimations({bool bumpUnreadShake = false}) {
    if (_animateCard && widget.isOverdue) {
      if (!_pulseController.isAnimating) {
        _pulseController.repeat(reverse: true);
      }
      if (!_shakeController.isAnimating) {
        _shakeController.repeat();
      }
    } else {
      if (_pulseController.isAnimating || _pulseController.value != 0.0) {
        _pulseController.stop();
        _pulseController.reset();
      }
      if (_shakeController.isAnimating || _shakeController.value != 0.0) {
        _shakeController.stop();
        _shakeController.reset();
      }
    }

    if (_animateCard && widget.unreadChatCount > 0) {
      if (!_unreadPulseController.isAnimating) {
        _unreadPulseController.repeat(reverse: true);
      }
      if (bumpUnreadShake) {
        _unreadShakeController.reset();
        _unreadShakeController.repeat();
      } else if (!_unreadShakeController.isAnimating) {
        _unreadShakeController.repeat();
      }
    } else {
      if (_unreadPulseController.isAnimating || _unreadPulseController.value != 0.0) {
        _unreadPulseController.stop();
        _unreadPulseController.reset();
      }
      if (_unreadShakeController.isAnimating || _unreadShakeController.value != 0.0) {
        _unreadShakeController.stop();
        _unreadShakeController.reset();
      }
    }
  }

  @override
  void didUpdateWidget(covariant IncidentCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final gotMoreUnread = widget.unreadChatCount > oldWidget.unreadChatCount;
    _syncAnimations(bumpUnreadShake: gotMoreUnread);
  }

  @override
  void dispose() {
    _shakeController.dispose();
    _unreadShakeController.dispose();
    _unreadPulseController.dispose();
    _pulseController.dispose();
    super.dispose();
  }

  String _cleanLocation(String raw) =>
      raw.replaceFirst(RegExp(r'^📍\s*'), '').trim();

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = _resolvedAccentColor(context);
    final rawLocation = widget.boilerHouseDetail ?? widget.location;
    final cleanLoc = _cleanLocation(rawLocation);
    final appeal = widget.gisAppeal;
    final applicant = _shows('gisApplicant') ? appeal?.gisApplicantName : null;
    final number = appeal?.gisAppealNumber?.trim() ?? '';
    final suffix = ' ($number)';
    final title = appeal != null && number.isNotEmpty &&
            widget.title.endsWith(suffix) && widget.title.length > suffix.length
        ? widget.title.substring(0, widget.title.length - suffix.length)
        : widget.title;

    final Widget cardWidget = Container(
      margin: widget.margin ?? const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(AppTheme.cardCornerRadius),
        border: Border.all(
          color: AppTheme.glassBorder(context),
          width: AppTheme.cardBorderWidth,
        ),
        boxShadow: AppTheme.cardShadow(context),
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: widget.onTap,
          borderRadius: BorderRadius.circular(AppTheme.cardCornerRadius),
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  width: 4,
                  color: accent,
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 13, 14, 13),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // ── Верхняя строка: статус + номер + индикаторы + дата + меню ──
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Expanded(
                              child: Wrap(
                                spacing: 6,
                                runSpacing: 5,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  _buildStatusBadge(context),
                                  if (widget.incidentId > 0)
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                                      decoration: BoxDecoration(
                                        color: AppTheme.subtleFill(context),
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Text(
                                        '№${widget.incidentId}',
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w700,
                                          fontFeatures: const [FontFeature.tabularFigures()],
                                          color: cs.onSurface.withAlpha(155),
                                        ),
                                      ),
                                    ),
                                  if (widget.isOverdue && appeal == null) _buildOverdueBadge(context),
                                  if (_shows('telemetryVerification'))
                                    ..._buildTelemetryBadges(context),
                                  if (widget.isUnsynced)
                                    Tooltip(
                                      message: 'Ожидает подтверждения сервера',
                                      child: Icon(
                                        Icons.cloud_upload_outlined,
                                        size: 16,
                                        color: AppTheme.orange(context),
                                      ),
                                    ),
                                  if (widget.unreadChatCount > 0)
                                    _buildUnreadBadge(context),
                                ],
                              ),
                            ),
                            if (widget.trailingMenu != null) ...[
                              const SizedBox(width: 6),
                              widget.trailingMenu!,
                            ],
                          ],
                        ),

                        if (appeal != null) ...[
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              const IosStatusPill(
                                label: 'ГИС ЖКХ',
                                color: AppTheme.systemTeal,
                                icon: Icons.account_balance_rounded,
                              ),
                              if (appeal.gisTopic case final topic? when topic.isNotEmpty)
                                AppealTopic(topic),
                              if (appeal.gisAnswerNotRequired)
                                const Text('Ответ не требуется', style: TextStyle(fontSize: 13)),
                              if (number.isNotEmpty)
                                Text(
                                  '№ $number',
                                  style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                            ],
                          ),
                        ],

                        // ── Дата (если включена) ──
                        if (_shows('timestamp') && widget.timestamp.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              Icon(
                                Icons.schedule_rounded,
                                size: 13,
                                color: cs.onSurface.withAlpha(120),
                              ),
                              const SizedBox(width: 5),
                              Expanded(
                                child: Text(
                                  widget.timestamp,
                                  style: TextStyle(
                                    color: cs.onSurface.withAlpha(135),
                                    fontSize: 12,
                                    fontWeight: FontWeight.w500,
                                  ),
                                  maxLines: appeal == null ? 1 : null,
                                  overflow: appeal == null ? TextOverflow.ellipsis : TextOverflow.clip,
                                ),
                              ),
                            ],
                          ),
                        ],

                        const SizedBox(height: 8),

                        // ── Заголовок ──
                        Text(
                          title,
                          style: TextStyle(
                            fontSize: 16.5,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.25,
                            height: 1.25,
                            color: cs.onSurface,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),

                        if (appeal != null && appeal.needsGisReply) ...[
                          const SizedBox(height: 8),
                          GisAppealDeadline(incident: appeal),
                        ],

                        if (applicant != null) ...[
                          const SizedBox(height: 8),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(Icons.person_outline_rounded, size: 15, color: cs.onSurfaceVariant),
                              const SizedBox(width: 5),
                              Expanded(
                                child: Wrap(
                                  spacing: 6,
                                  runSpacing: 2,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Text(
                                      'Заявитель',
                                      style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                                    ),
                                    Text(
                                      applicant,
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        height: 1.24,
                                        fontWeight: FontWeight.w600,
                                        color: cs.onSurface,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ],

                        // ── Локация и затронутые дома ──
                        if (_shows('location') && cleanLoc.isNotEmpty) ...[
                          const SizedBox(height: 5),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Padding(
                                padding: const EdgeInsets.only(top: 1.5),
                                child: Icon(
                                  Icons.location_on_outlined,
                                  size: 14.5,
                                  color: cs.onSurface.withAlpha(135),
                                ),
                              ),
                              const SizedBox(width: 5),
                              Expanded(
                                child: Text(
                                  cleanLoc,
                                  softWrap: true,
                                  style: TextStyle(
                                    color: cs.onSurface.withAlpha(170),
                                    fontSize: 12.6,
                                    height: 1.24,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                        if (_shows('affectedHouses') && widget.affectedHousesText != null) ...[
                          const SizedBox(height: 4),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Padding(
                                padding: const EdgeInsets.only(top: 1.5),
                                child: Icon(
                                  Icons.home_outlined,
                                  size: 14,
                                  color: cs.onSurface.withAlpha(125),
                                ),
                              ),
                              const SizedBox(width: 5),
                              Expanded(
                                child: Text(
                                  widget.affectedHousesText!,
                                  softWrap: true,
                                  style: TextStyle(
                                    color: appeal == null ? cs.onSurface.withAlpha(145) : cs.onSurfaceVariant,
                                    fontSize: appeal == null ? 12.2 : 13,
                                    height: 1.24,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],

                        // ── Нижние секции (описание, пилюли, котлы, ответственный, чат) ──
                        ..._buildSections(context),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    final hasUnread = widget.unreadChatCount > 0;

    if (_animateCard && (widget.isOverdue || hasUnread)) {
      // Если есть непрочитанные сообщения в чате — карточка целиком подёргивается
      // и мигает синим акцентным свечением/рамкой до момента входа в карточку.
      final useUnreadHighlight = hasUnread;
      final activeShake = useUnreadHighlight ? _unreadShakeAnimation : _shakeAnimation;
      final activePulse = useUnreadHighlight ? _unreadPulseAnimation : _pulseAnimation;
      final glowColor =
          useUnreadHighlight ? AppTheme.accent(context) : AppTheme.orange(context);

      return AnimatedBuilder(
        animation: activeShake,
        builder: (context, child) {
          return Transform.translate(
            offset: Offset(activeShake.value, 0),
            child: child,
          );
        },
        child: AnimatedBuilder(
          animation: activePulse,
          builder: (context, child) {
            final v = activePulse.value;
            return Container(
              margin: const EdgeInsets.symmetric(horizontal: 1, vertical: 1),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(AppTheme.cardCornerRadius + 2),
                border: useUnreadHighlight
                    ? Border.all(
                        color: glowColor.withAlpha((85 + 160 * v).toInt()),
                        width: 2.0,
                      )
                    : null,
                boxShadow: [
                  BoxShadow(
                    color: glowColor.withAlpha(((useUnreadHighlight ? 130 : 72) * v).toInt()),
                    blurRadius: 8 + (10 * v),
                    spreadRadius: (useUnreadHighlight ? 2.0 : 1.0) * v,
                  ),
                ],
              ),
              child: child,
            );
          },
          child: cardWidget,
        ),
      );
    }

    return cardWidget;
  }

  Widget _buildUnreadBadge(BuildContext context) {
    final accent = AppTheme.accent(context);
    return AnimatedBuilder(
      animation: _unreadShakeAnimation,
      builder: (context, child) {
        return Transform.translate(
          offset: Offset(_unreadShakeAnimation.value * 0.5, 0),
          child: child,
        );
      },
      child: Container(
        key: ValueKey('incident_unread_badge_${widget.incidentId}'),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: accent,
          borderRadius: BorderRadius.circular(12),
          boxShadow: [
            BoxShadow(
              color: accent.withAlpha(105),
              blurRadius: 7,
              spreadRadius: 0.8,
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.chat_bubble_rounded, size: 11, color: Colors.white),
            const SizedBox(width: 4),
            Text(
              '${widget.unreadChatCount}',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
              ),
            ),
          ],
        ),
      ),
    );
  }

  bool _shows(String key) => widget.fieldVisibility[key] ?? true;

  bool get _hasBoilerInfo =>
      widget.totalBoilersCount > 0 ||
      widget.supplyFullyStopped ||
      widget.inactiveBoilerNumbers.isNotEmpty;

  List<Widget> _buildSections(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final out = <Widget>[];

    // 1. Описание — мягкая iOS-вставка
    if (_shows('description')) {
      final summary = widget.gisAppeal?.gisSummary?.trim() ?? '';
      final note = widget.description?.trim() ?? '';
      if (summary.isNotEmpty || note.isNotEmpty) {
        out.add(const SizedBox(height: 10));
        out.add(_buildDescriptionSection(context, summary, note));
      }
    }

    // 2. Компактные цветные пилюли: остановленные услуги + пострадавшие жильцы + оповещение
    final pills = <Widget>[];
    if (_shows('stoppedServices') && widget.stoppedServicesText != null) {
      pills.add(
        IosStatusPill(
          label: 'Остановлено: ${widget.stoppedServicesText}',
          color: AppTheme.red(context),
          icon: Icons.warning_amber_rounded,
        ),
      );
    }
    if (_shows('stoppedServices') &&
        widget.workingServicesLabel != null &&
        widget.workingServicesLabel!.isNotEmpty) {
      pills.add(
        IosStatusPill(
          label: widget.workingServicesLabel!,
          color: AppTheme.green(context),
          icon: Icons.check_circle_outline_rounded,
        ),
      );
    }
    if (_shows('population') && widget.affectedPopulationCount > 0) {
      pills.add(
        IosStatusPill(
          label: widget.affectedPopulationLabel ??
              'Без услуг: ${widget.affectedPopulationCount} чел.',
          color: AppTheme.orange(context),
          icon: Icons.people_rounded,
        ),
      );
    }
    if (_shows('broadcast') && widget.broadcastText != null) {
      pills.add(
        IosStatusPill(
          label: widget.broadcastText!,
          color: AppTheme.systemPurple,
          icon: Icons.campaign_rounded,
        ),
      );
    }
    if (pills.isNotEmpty) {
      out.add(const SizedBox(height: 10));
      out.add(Wrap(spacing: 6, runSpacing: 6, children: pills));
    }

    // 3. Состояние котлов
    if (_shows('boilerChips') && _hasBoilerInfo) {
      out.add(const SizedBox(height: 10));
      out.add(Divider(height: 0.75, thickness: 0.75, color: AppTheme.glassBorder(context)));
      out.add(_buildBoilerChipsRow(context));
    }

    // 4. Последнее сообщение чата
    if (_shows('lastChatMessage') &&
        widget.lastChatMessageText != null &&
        widget.lastChatMessageText!.trim().isNotEmpty) {
      out.add(const SizedBox(height: 10));
      out.add(_buildLastChatMessageSection(context));
    }

    // 5. Футер с ответственным (без английского «Assigned»!)
    if (_shows('assignee')) {
      final hasAssignee = widget.assigneeName != null &&
          widget.assigneeName!.trim().isNotEmpty &&
          widget.assigneeName != 'Не назначен';
      out.add(const SizedBox(height: 10));
      out.add(Divider(height: 0.75, thickness: 0.75, color: AppTheme.glassBorder(context)));
      out.add(
        Padding(
          padding: const EdgeInsets.only(top: 9),
          child: Row(
            children: [
              IosSquircleIcon(
                icon: Icons.person_rounded,
                color: hasAssignee ? AppTheme.accent(context) : Colors.blueGrey,
                size: 24,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  hasAssignee ? widget.assigneeName! : 'Не назначен',
                  style: TextStyle(
                    color: hasAssignee ? cs.onSurface : cs.onSurface.withAlpha(135),
                    fontSize: 13,
                    fontWeight: hasAssignee ? FontWeight.w600 : FontWeight.w500,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                'Ответственный',
                style: TextStyle(
                  color: cs.onSurface.withAlpha(105),
                  fontSize: 11.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return out;
  }

  /// Разрешаем цвет полоски/бейджа — идентично iOS логике окрашивания карточек:
  ///   full    → красный (errorRed)
  ///   partial → оранжевый (warningOrange)
  ///   normal  → зелёный (successGreen) / цвет по статусу
  Color _resolvedAccentColor(BuildContext context) {
    if (widget.statusColor != null) return widget.statusColor!;
    if (widget.isStatusActive) {
      return switch (widget.colorStatus) {
        'full' => AppTheme.red(context),
        'partial' => AppTheme.orange(context),
        _ => AppTheme.red(context),
      };
    }
    return AppTheme.green(context);
  }

  Widget _buildStatusBadge(BuildContext context) {
    return IosStatusPill(
      label: widget.statusText,
      color: _resolvedAccentColor(context),
      showDot: true,
    );
  }

  Widget _buildOverdueBadge(BuildContext context) {
    return IosStatusPill(
      label: 'ПРОСРОЧЕН',
      color: AppTheme.orange(context),
      icon: Icons.schedule_rounded,
    );
  }

  List<Widget> _buildTelemetryBadges(BuildContext context) {
    final badges = <Widget>[];
    if (widget.telemetryVerdict == 'confirmed') {
      badges.add(
        IosStatusPill(
          key: ValueKey('incident_card_verdict_${widget.incidentId}'),
          label: 'Подтв. телем.',
          color: AppTheme.red(context),
          icon: Icons.sensors_rounded,
        ),
      );
    } else if (widget.telemetryVerdict == 'not_confirmed') {
      badges.add(
        IosStatusPill(
          key: ValueKey('incident_card_verdict_${widget.incidentId}'),
          label: 'Норма на кот.',
          color: AppTheme.green(context),
          icon: Icons.verified_outlined,
        ),
      );
    }

    if (widget.telemetryRecoveryStatus == 'relapse') {
      badges.add(
        IosStatusPill(
          key: ValueKey('incident_card_recovery_${widget.incidentId}'),
          label: 'Рецидив!',
          color: AppTheme.red(context),
          icon: Icons.warning_amber_rounded,
        ),
      );
    } else if (widget.telemetryRecoveryStatus == 'verified') {
      badges.add(
        IosStatusPill(
          key: ValueKey('incident_card_recovery_${widget.incidentId}'),
          label: 'Пост-контроль OK',
          color: AppTheme.green(context),
          icon: Icons.verified_rounded,
        ),
      );
    } else if (widget.telemetryRecoveryStatus == 'pending') {
      badges.add(
        IosStatusPill(
          key: ValueKey('incident_card_recovery_${widget.incidentId}'),
          label: 'Пост-контроль',
          color: AppTheme.orange(context),
          icon: Icons.schedule_rounded,
        ),
      );
    }
    return badges;
  }

  Widget _buildBoilerChipsRow(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cs = Theme.of(context).colorScheme;
    final total = widget.totalBoilersCount;
    final inactive = widget.inactiveBoilerNumbers;
    final servicesOk = !widget.supplyFullyStopped;

    String? bannerTitle;
    String? bannerSubtitle;
    Color bannerColor = AppTheme.orange(context);

    if (widget.supplyFullyStopped) {
      bannerTitle = 'Полная остановка';
      bannerSubtitle = 'Подача полностью прекращена';
      bannerColor = AppTheme.red(context);
    } else if (inactive.isNotEmpty) {
      bannerTitle = 'Частичная остановка';
      bannerSubtitle = _inactiveBoilersPhrase(inactive.length, total);
      bannerColor = AppTheme.orange(context);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 10),
        Row(
          children: [
            Text(
              'Состояние котлов',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: cs.onSurface.withAlpha(135),
              ),
            ),
            const Spacer(),
            Icon(
              servicesOk ? Icons.check_circle_rounded : Icons.cancel_rounded,
              size: 15,
              color: servicesOk ? AppTheme.green(context) : AppTheme.red(context),
            ),
            const SizedBox(width: 4),
            Text(
              servicesOk ? 'Услуги поступают' : 'Услуги прекращены',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: servicesOk ? cs.onSurface.withAlpha(180) : AppTheme.red(context),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: total > 0
              ? List.generate(
                  total,
                  (i) => _boilerChip(
                    context,
                    i + 1,
                    inactive: widget.supplyFullyStopped || inactive.contains(i + 1),
                  ),
                )
              : inactive.map((n) => _boilerChip(context, n, inactive: true)).toList(),
        ),
        if (bannerTitle != null) ...[
          const SizedBox(height: 8),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: isDark ? bannerColor.withAlpha(32) : bannerColor.withAlpha(18),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: bannerColor.withAlpha(70), width: 0.7),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.circle, size: 8, color: bannerColor),
                    const SizedBox(width: 7),
                    Text(
                      bannerTitle,
                      style: TextStyle(
                        color: bannerColor,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
                if (bannerSubtitle != null) ...[
                  const SizedBox(height: 2),
                  Padding(
                    padding: const EdgeInsets.only(left: 15),
                    child: Text(
                      bannerSubtitle,
                      style: TextStyle(
                        color: cs.onSurface.withAlpha(170),
                        fontSize: 11.5,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }

  static String _inactiveBoilersPhrase(int inactive, int total) {
    final verb = _boilerVerb(inactive);
    if (total > 0) {
      return '$inactive из $total котлов $verb';
    }
    return '$inactive ${_boilerNoun(inactive)} $verb';
  }

  static String _boilerNoun(int count) {
    final mod10 = count % 10;
    final mod100 = count % 100;
    if (mod100 >= 11 && mod100 <= 14) return 'котлов';
    if (mod10 == 1) return 'котёл';
    if (mod10 >= 2 && mod10 <= 4) return 'котла';
    return 'котлов';
  }

  static String _boilerVerb(int count) {
    final mod10 = count % 10;
    final mod100 = count % 100;
    if (mod100 >= 11 && mod100 <= 14) return 'не работают';
    return mod10 == 1 ? 'не работает' : 'не работают';
  }

  Widget _boilerChip(BuildContext context, int number, {required bool inactive}) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final red = AppTheme.red(context);
    final green = AppTheme.green(context);
    final tone = inactive ? red : green;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
      decoration: BoxDecoration(
        color: tone.withAlpha(isDark ? 34 : 22),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: tone.withAlpha(isDark ? 150 : 120), width: 1),
      ),
      child: Text(
        'Котёл $number',
        style: TextStyle(color: tone, fontSize: 12, fontWeight: FontWeight.w600),
      ),
    );
  }

  Widget _buildDescriptionSection(BuildContext context, String summary, String note) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      decoration: BoxDecoration(
        color: AppTheme.subtleFill(context),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1.5),
            child: Icon(
              Icons.notes_rounded,
              size: 16,
              color: onSurface.withAlpha(130),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  summary.isNotEmpty ? summary : note,
                  style: TextStyle(color: onSurface.withAlpha(215), fontSize: 13.5, height: 1.38),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
                if (summary.isNotEmpty && note.isNotEmpty && note != summary) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Заметка · $note',
                    style: TextStyle(color: onSurface.withAlpha(175), fontSize: 12.5),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLastChatMessageSection(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final accent = AppTheme.accent(context);
    final hasUnread = widget.unreadChatCount > 0;
    final accentColor = hasUnread ? accent : onSurface.withAlpha(140);
    final hasAuthor = widget.lastChatMessageAuthor != null &&
        widget.lastChatMessageAuthor!.isNotEmpty;
    final hasTime = widget.lastChatMessageTime != null &&
        widget.lastChatMessageTime!.isNotEmpty;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      decoration: BoxDecoration(
        color: hasUnread
            ? accent.withAlpha(isDark ? 34 : 18)
            : AppTheme.subtleFill(context),
        borderRadius: BorderRadius.circular(12),
        border: hasUnread
            ? Border.all(color: accent.withAlpha(75), width: 0.7)
            : null,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2.0),
            child: Icon(
              Icons.chat_bubble_outline_rounded,
              size: 15,
              color: accentColor,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (hasAuthor || hasTime) ...[
                  Row(
                    children: [
                      if (hasAuthor)
                        Expanded(
                          child: Text(
                            widget.lastChatMessageAuthor!,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: hasUnread
                                  ? accent
                                  : onSurface.withAlpha(160),
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        )
                      else
                        const Spacer(),
                      if (hasTime) ...[
                        const SizedBox(width: 8),
                        Text(
                          widget.lastChatMessageTime!,
                          style: TextStyle(
                            fontSize: 11,
                            color: onSurface.withAlpha(115),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                ],
                Text(
                  widget.lastChatMessageText!.trim(),
                  style: TextStyle(
                    fontSize: 13,
                    color: onSurface.withAlpha(220),
                    height: 1.32,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
