import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import '../providers/auth_providers.dart';
import '../services/installer_downloads.dart';
import '../services/server_manager.dart';
import '../services/saved_credentials_service.dart';
import '../utils/app_legal_config.dart';
import '../utils/app_theme.dart';
import '../widgets/ios_ui.dart';
import '../widgets/native_update_panel.dart';
import 'legal_info_screen.dart';
import 'server_list_screen.dart';
import 'add_server_screen.dart';

class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen>
    with SingleTickerProviderStateMixin {
  final _formKey = GlobalKey<FormState>();
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _firstBuild = true;
  bool _obscurePassword = true;
  bool _rememberMe = false;
  List<SavedCredential> _savedCredentials = [];

  late final AnimationController _pulseController;
  late final Animation<double> _pulseAnimation;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 3),
    )..repeat(reverse: true);

    _pulseAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _pulseController, curve: Curves.easeInOut),
    );
    _loadSavedCredentials();
  }

  Future<void> _loadSavedCredentials() async {
    final svc = ref.read(savedCredentialsServiceProvider);
    final creds = await svc.getAll();
    if (mounted) setState(() => _savedCredentials = creds);
  }

  @override
  void dispose() {
    _pulseController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _handleLogin() async {
    if (_formKey.currentState!.validate()) {
      await ref.read(authProvider.notifier).login(
            _usernameController.text.trim(),
            _passwordController.text,
          );

      final state = ref.read(authProvider);
      // Сохраняем credentials если пользователь выбрал «Запомнить»
      if (state.status == AuthStatus.authenticated && _rememberMe) {
        final serverState = ref.read(serverStateProvider).value ??
            ref.read(serverManagerProvider).state;
        final server = serverState.activeServer;
        if (server != null) {
          final svc = ref.read(savedCredentialsServiceProvider);
          await svc.save(SavedCredential(
            serverId: server.id,
            serverName: state.organizationName ?? server.name,
            username: _usernameController.text.trim(),
            password: _passwordController.text,
          ));
          _loadSavedCredentials();
        }
      }
      if (state.errorMessage != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(state.errorMessage!),
            backgroundColor: AppTheme.red(context),
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
        );
      }
    }
  }

  void _openServerList() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const ServerPickerSheet(),
    );
  }

  void _openAddServerScreen() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const AddServerScreen()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final authState = ref.watch(authProvider);
    final serverState = ref.watch(serverStateProvider).value ??
        ref.read(serverManagerProvider).state;
    final activeServer = serverState.activeServer;

    if (_firstBuild && serverState.servers.isEmpty) {
      _firstBuild = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _openAddServerScreen();
      });
    } else {
      _firstBuild = false;
    }

    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final screenSize = MediaQuery.of(context).size;

    // Цвета в стилистике Pulse (в светлой теме — контрастный тёмный бирюзовый ≥ 4.5:1)
    const accentCyan = Color(0xFF00BCD4);
    final linkAccent = isDark ? accentCyan : const Color(0xFF005F6B);
    const deepNavy = Color(0xFF0D2137);

    return Scaffold(
      body: Stack(
        children: [
          // ═══ Background gradient ═══
          Container(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: isDark
                    ? [deepNavy, const Color(0xFF0A1A2E), const Color(0xFF071320)]
                    : [const Color(0xFFE8F5F7), const Color(0xFFE0F0F5), const Color(0xFFF5F9FA)],
              ),
            ),
          ),

          // ═══ Subtle grid pattern ═══
          if (isDark)
            CustomPaint(
              size: screenSize,
              painter: _GridPainter(opacity: 0.04),
            ),

          // ═══ Animated pulse line across background ═══
          AnimatedBuilder(
            animation: _pulseAnimation,
            builder: (context, _) => CustomPaint(
              size: screenSize,
              painter: _PulseLinePainter(
                progress: _pulseAnimation.value,
                color: accentCyan.withValues(alpha: isDark ? 0.12 : 0.08),
              ),
            ),
          ),

          // ═══ Decorative glow orbs ═══
          Positioned(
            top: screenSize.height * 0.12,
            right: -60,
            child: AnimatedBuilder(
              animation: _pulseAnimation,
              builder: (context, _) => Container(
                width: 200 + _pulseAnimation.value * 20,
                height: 200 + _pulseAnimation.value * 20,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      accentCyan.withValues(alpha: isDark ? 0.08 : 0.05),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            bottom: screenSize.height * 0.15,
            left: -80,
            child: AnimatedBuilder(
              animation: _pulseAnimation,
              builder: (context, _) => Container(
                width: 250 + (1 - _pulseAnimation.value) * 30,
                height: 250 + (1 - _pulseAnimation.value) * 30,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      AppTheme.accent(context).withValues(alpha: isDark ? 0.06 : 0.04),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),

          // ═══ Main content ═══
          SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 28.0),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: Form(
                    key: _formKey,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const SizedBox(height: 40),

                        // ── Logo: пульс + дом ──
                        _buildLogo(isDark, accentCyan),
                        const SizedBox(height: 20),

                        // ── Title ──
                        Text(
                          'Pulse',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: colorScheme.onSurface,
                            fontSize: 32,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 1.5,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Управление ЖКХ',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: colorScheme.onSurface.withValues(alpha: 0.5),
                            fontSize: 14,
                            fontWeight: FontWeight.w400,
                            letterSpacing: 0.5,
                          ),
                        ),
                        const SizedBox(height: 40),

                        // ── Server indicator ──
                        _buildServerIndicator(
                          activeServer, colorScheme, accentCyan,
                        ),
                        const SizedBox(height: 24),

                        // ── Login field ──
                        _buildTextField(
                          controller: _usernameController,
                          label: 'Логин',
                          icon: Icons.person_outline_rounded,
                          colorScheme: colorScheme,
                          isDark: isDark,
                          accentCyan: accentCyan,
                          validator: (v) =>
                              v == null || v.isEmpty ? 'Введите логин' : null,
                          textInputAction: TextInputAction.next,
                        ),
                        const SizedBox(height: 16),

                        // ── Password field ──
                        _buildTextField(
                          controller: _passwordController,
                          label: 'Пароль',
                          icon: Icons.lock_outline_rounded,
                          colorScheme: colorScheme,
                          isDark: isDark,
                          accentCyan: accentCyan,
                          obscureText: _obscurePassword,
                          suffixIcon: IconButton(
                            icon: Icon(
                              _obscurePassword
                                  ? Icons.visibility_off_outlined
                                  : Icons.visibility_outlined,
                              color: colorScheme.onSurface.withValues(alpha: 0.4),
                              size: 20,
                            ),
                            onPressed: () =>
                                setState(() => _obscurePassword = !_obscurePassword),
                          ),
                          validator: (v) =>
                              v == null || v.isEmpty ? 'Введите пароль' : null,
                          textInputAction: TextInputAction.done,
                          onFieldSubmitted: (_) => _handleLogin(),
                        ),
                        const SizedBox(height: 32),

                        // ── Запомнить меня ──
                        _buildRememberMe(colorScheme, accentCyan),
                        const SizedBox(height: 24),

                        // ── Login button ──
                        _buildLoginButton(authState, isDark, accentCyan),
                        if (kIsWeb) ...[
                          const SizedBox(height: 12),
                          LoginInstallerButtons(
                            accent: linkAccent,
                            onDownload: _openInstallerDownload,
                          ),
                        ],
                        if (NativeUpdatePanel.supported)
                          const NativeUpdatePanel(onlyWhenAvailable: true),
                        const SizedBox(height: 16),

                        // ── B2B access note & legal links (Guidelines 1.5, 5.1.1(i)) ──
                        Text(
                          AppLegalConfig.b2bAccessNote,
                          key: const ValueKey('login_b2b_access_note'),
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: colorScheme.onSurface.withValues(alpha: 0.55),
                            fontSize: 12,
                            height: 1.35,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          alignment: WrapAlignment.center,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 4,
                          children: [
                            TextButton(
                              key: const ValueKey('login_privacy_link'),
                              style: TextButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 4,
                                ),
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              onPressed: () {
                                Navigator.of(context).push(
                                  MaterialPageRoute(
                                    builder: (_) => const LegalInfoScreen(
                                      mode: LegalInfoMode.privacy,
                                    ),
                                  ),
                                );
                              },
                              child: Text(
                                'Политика конфиденциальности',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w500,
                                  color: linkAccent,
                                ),
                              ),
                            ),
                            Text(
                              '·',
                              style: TextStyle(
                                color: colorScheme.onSurface.withValues(alpha: 0.35),
                              ),
                            ),
                            TextButton(
                              key: const ValueKey('login_terms_link'),
                              style: TextButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 4,
                                ),
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              onPressed: () {
                                Navigator.of(context).push(
                                  MaterialPageRoute(
                                    builder: (_) => const LegalInfoScreen(
                                      mode: LegalInfoMode.terms,
                                    ),
                                  ),
                                );
                              },
                              child: Text(
                                'Условия использования',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w500,
                                  color: linkAccent,
                                ),
                              ),
                            ),
                            Text(
                              '·',
                              style: TextStyle(
                                color: colorScheme.onSurface.withValues(alpha: 0.35),
                              ),
                            ),
                            TextButton(
                              key: const ValueKey('login_support_link'),
                              style: TextButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 4,
                                ),
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              onPressed: () {
                                Navigator.of(context).push(
                                  MaterialPageRoute(
                                    builder: (_) => const LegalInfoScreen(
                                      mode: LegalInfoMode.support,
                                    ),
                                  ),
                                );
                              },
                              child: Text(
                                'Поддержка',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w500,
                                  color: linkAccent,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),

                        // ── Сохранённые аккаунты ──
                        if (_savedCredentials.isNotEmpty)
                          _buildSavedAccountsList(accentCyan, colorScheme),
                        const SizedBox(height: 40),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openInstallerDownload(Uri uri, String platformLabel) async {
    try {
      final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!opened && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Не удалось открыть загрузку для $platformLabel. Попробуйте из раздела «Настройки → Скачать приложение».',
            ),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Не удалось запустить загрузку установщика $platformLabel'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
    }
  }

  Widget _buildLogo(bool isDark, Color accentCyan) {
    return AnimatedBuilder(
      animation: _pulseAnimation,
      builder: (context, _) {
        final glowOpacity = 0.15 + _pulseAnimation.value * 0.15;
        return Center(
          child: Container(
            width: 90,
            height: 90,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: (isDark ? const Color(0xFF0D2137) : Colors.white)
                  .withValues(alpha: 0.8),
              boxShadow: [
                BoxShadow(
                  color: accentCyan.withValues(alpha: glowOpacity),
                  blurRadius: 30 + _pulseAnimation.value * 10,
                  spreadRadius: 2,
                ),
              ],
            ),
            child: Stack(
              alignment: Alignment.center,
              children: [
                // Дом
                Icon(
                  Icons.home_rounded,
                  size: 40,
                  color: isDark
                      ? Colors.white.withValues(alpha: 0.85)
                      : const Color(0xFF0D2137).withValues(alpha: 0.85),
                ),
                // Пульс поверх
                Positioned(
                  bottom: 24,
                  child: Icon(
                    Icons.monitor_heart_outlined,
                    size: 28,
                    color: accentCyan,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildServerIndicator(
    ServerEntry? activeServer,
    ColorScheme colorScheme,
    Color accentCyan,
  ) {
    return IosGlassCard(
      onTap: _openServerList,
      borderRadius: 18,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          IosSquircleIcon(
            icon: Icons.dns_rounded,
            color: accentCyan,
            size: 36,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  activeServer?.name ?? 'Сервер не выбран',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colorScheme.onSurface,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.2,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  activeServer?.displayURL ?? 'Нажмите для настройки',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colorScheme.onSurface.withValues(alpha: 0.5),
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          Icon(
            Icons.chevron_right_rounded,
            color: colorScheme.onSurface.withValues(alpha: 0.35),
            size: 20,
          ),
        ],
      ),
    );
  }

  Widget _buildTextField({
    required TextEditingController controller,
    required String label,
    required IconData icon,
    required ColorScheme colorScheme,
    required bool isDark,
    required Color accentCyan,
    bool obscureText = false,
    Widget? suffixIcon,
    String? Function(String?)? validator,
    TextInputAction? textInputAction,
    void Function(String)? onFieldSubmitted,
  }) {
    final red = AppTheme.red(context);
    return TextFormField(
      controller: controller,
      obscureText: obscureText,
      style: TextStyle(
        color: colorScheme.onSurface,
        fontSize: 15.5,
      ),
      decoration: InputDecoration(
        labelText: label,
        prefixIcon: Icon(icon, color: accentCyan.withValues(alpha: 0.8), size: 21),
        suffixIcon: suffixIcon,
        filled: true,
        fillColor: isDark
            ? AppTheme.secondaryDarkBackground.withValues(alpha: 0.85)
            : Colors.white.withValues(alpha: 0.9),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(
            color: isDark
                ? Colors.white.withAlpha(24)
                : Colors.black.withAlpha(18),
          ),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: accentCyan, width: 1.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: red.withValues(alpha: 0.6)),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: red, width: 1.5),
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
      ),
      validator: validator,
      textInputAction: textInputAction,
      onFieldSubmitted: onFieldSubmitted,
    );
  }

  Widget _buildRememberMe(ColorScheme colorScheme, Color accentCyan) {
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: () => setState(() => _rememberMe = !_rememberMe),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: Row(
          children: [
            Expanded(
              child: Text(
                'Запомнить логин и пароль',
                style: TextStyle(
                  color: colorScheme.onSurface.withValues(alpha: 0.78),
                  fontSize: 14.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            Switch.adaptive(
              value: _rememberMe,
              onChanged: (v) => setState(() => _rememberMe = v),
              activeThumbColor: Colors.white,
              activeTrackColor: accentCyan,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSavedAccountsList(Color accentCyan, ColorScheme colorScheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            children: [
              Text(
                'СОХРАНЁННЫЕ АККАУНТЫ',
                style: TextStyle(
                  color: colorScheme.onSurface.withAlpha(140),
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.6,
                ),
              ),
              const Spacer(),
              TextButton(
                onPressed: _confirmDeleteAll,
                style: TextButton.styleFrom(
                  foregroundColor: AppTheme.red(context),
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text('Очистить', style: TextStyle(fontSize: 12.5)),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        IosGroupedSection(
          dividerIndent: 58,
          children: [
            for (final cred in _savedCredentials)
              InkWell(
                onTap: () => _loginWithSaved(cred),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                  child: Row(
                    children: [
                      IosSquircleIcon(
                        icon: Icons.person_rounded,
                        color: accentCyan,
                        size: 32,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              cred.username,
                              style: TextStyle(
                                color: colorScheme.onSurface,
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              cred.serverName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: colorScheme.onSurface.withAlpha(135),
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IosCircleIconButton(
                        icon: Icons.close_rounded,
                        tooltip: 'Удалить',
                        size: 28,
                        iconSize: 15,
                        onPressed: () => _deleteSavedCredential(cred),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }

  Future<void> _loginWithSaved(SavedCredential cred) async {
    // Переключаемся на нужный сервер
    final serverManager = ref.read(serverManagerProvider);
    final serverState = serverManager.state;
    final server = serverState.servers.cast<ServerEntry?>().firstWhere(
          (s) => s!.id == cred.serverId,
          orElse: () => null,
        );
    if (server == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Сервер «${cred.serverName}» удалён'),
            backgroundColor: AppTheme.orange(context),
          ),
        );
      }
      // Удаляем credential для несуществующего сервера
      final svc = ref.read(savedCredentialsServiceProvider);
      await svc.delete(cred.serverId, cred.username);
      _loadSavedCredentials();
      return;
    }
    if (serverState.activeServerId != cred.serverId) {
      await serverManager.selectServer(cred.serverId);
    }
    // Заполняем поля и логинимся
    _usernameController.text = cred.username;
    _passwordController.text = cred.password;
    _rememberMe = true;
    _handleLogin();
  }

  Future<void> _deleteSavedCredential(SavedCredential cred) async {
    final svc = ref.read(savedCredentialsServiceProvider);
    await svc.delete(cred.serverId, cred.username);
    _loadSavedCredentials();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Удалён: ${cred.username} @ ${cred.serverName}'),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  Future<void> _confirmDeleteAll() async {
    final confirmed = await showIosConfirmDialog(
      context,
      title: 'Удалить все сохранённые?',
      message: 'Все сохранённые логины и пароли будут удалены. '
          'При следующем входе потребуется ввести их заново.',
      confirmLabel: 'Удалить все',
      isDestructive: true,
      icon: Icons.delete_forever_rounded,
    );
    if (!confirmed) return;
    final svc = ref.read(savedCredentialsServiceProvider);
    await svc.deleteAll();
    _loadSavedCredentials();
  }

    Widget _buildLoginButton(dynamic authState, bool isDark, Color accentCyan) {
    final gradientColors = isDark
        ? const [Color(0xFF00838F), Color(0xFF006064)]
        : const [Color(0xFF00796B), Color(0xFF005F6B)];
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        gradient: LinearGradient(
          colors: gradientColors,
        ),
        boxShadow: [
          BoxShadow(
            color: gradientColors.first.withValues(alpha: isDark ? 0.35 : 0.25),
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: ElevatedButton(
        onPressed: authState.isLoading ? null : _handleLogin,
        style: ElevatedButton.styleFrom(
          backgroundColor: Colors.transparent,
          shadowColor: Colors.transparent,
          foregroundColor: Colors.white,
          padding: const EdgeInsets.symmetric(vertical: 16),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          disabledBackgroundColor: Colors.transparent,
        ),
        child: authState.isLoading
            ? const SizedBox(
                height: 22,
                width: 22,
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
                ),
              )
            : const Text(
                'ВОЙТИ',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.2,
                ),
              ),
      ),
    );
  }
}

class LoginInstallerButtons extends ConsumerWidget {
  const LoginInstallerButtons({
    super.key,
    required this.accent,
    required this.onDownload,
  });

  final Color accent;
  final void Function(Uri, String) onDownload;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final downloads = ref.watch(installerDownloadsProvider);
    final style = OutlinedButton.styleFrom(
      foregroundColor: accent,
      minimumSize: const Size(0, 48),
      visualDensity: VisualDensity.standard,
      side: BorderSide(color: accent.withValues(alpha: 0.6)),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
    );

    Widget button(InstallerDownload file, String platform, IconData icon) {
      final uri = file.uri;
      return OutlinedButton.icon(
        key: ValueKey('login_download_${platform.toLowerCase()}_button'),
        onPressed: uri == null ? null : () => onDownload(uri, platform),
        style: style,
        icon: Icon(icon, size: 18),
        label: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Скачать $platform',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
            Text(
              file.label,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w400),
            ),
          ],
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, box) {
        const gap = 10.0;
        final half = (box.maxWidth - gap) / 2;
        final minWidth = 44 + MediaQuery.textScalerOf(context).scale(13) * 10;
        final width = half >= minWidth
            ? half
            : box.maxWidth;
        return Wrap(
          spacing: gap,
          runSpacing: 6,
          alignment: WrapAlignment.center,
          children: [
            SizedBox(
              width: width,
              child: button(
                downloads.windows, 'Windows', Icons.desktop_windows_rounded,
              ),
            ),
            SizedBox(
              width: width,
              child: button(downloads.android, 'Android', Icons.android_rounded),
            ),
            if (downloads.hasError)
              TextButton.icon(
                onPressed: () => ref.invalidate(installerDownloadsProvider),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Проверить версии ещё раз'),
              ),
          ],
        );
      },
    );
  }
}

// ══════════════════════════════════════════
// Custom painters
// ══════════════════════════════════════════

class _GridPainter extends CustomPainter {
  final double opacity;
  _GridPainter({required this.opacity});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = const Color(0xFF00BCD4).withValues(alpha: opacity)
      ..strokeWidth = 0.5;

    const step = 80.0;
    for (double x = 0; x < size.width; x += step) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
    }
    for (double y = 0; y < size.height; y += step) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _GridPainter oldDelegate) =>
      oldDelegate.opacity != opacity;
}

class _PulseLinePainter extends CustomPainter {
  final double progress;
  final Color color;
  _PulseLinePainter({required this.progress, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2.5
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    // Верхняя пульс-линия
    _drawPulseLine(canvas, size, paint, size.height * 0.22, progress);
    // Нижняя пульс-линия
    _drawPulseLine(canvas, size, paint, size.height * 0.82, 1 - progress);
  }

  void _drawPulseLine(Canvas canvas, Size size, Paint paint, double y, double p) {
    final path = Path();
    final w = size.width;
    final offset = p * 40;

    path.moveTo(-20, y + offset);
    path.lineTo(w * 0.25, y + offset);
    path.lineTo(w * 0.32, y - 25 + offset);
    path.lineTo(w * 0.38, y + 30 + offset);
    path.lineTo(w * 0.42, y - 40 + offset);
    path.lineTo(w * 0.48, y + 35 + offset);
    path.lineTo(w * 0.54, y - 20 + offset);
    path.lineTo(w * 0.60, y + offset);
    path.lineTo(w + 20, y + offset);

    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _PulseLinePainter oldDelegate) =>
      oldDelegate.progress != progress;
}
