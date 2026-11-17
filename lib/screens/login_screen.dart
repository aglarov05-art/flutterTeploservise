import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../providers/auth_providers.dart';
import '../services/server_manager.dart';
import '../services/saved_credentials_service.dart';
import '../utils/app_theme.dart';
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
            backgroundColor: Colors.red.shade700,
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
      builder: (_) => DraggableScrollableSheet(
        initialChildSize: 0.55,
        minChildSize: 0.35,
        maxChildSize: 0.85,
        builder: (_, controller) => ClipRRect(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
          child: const ServerListScreen(),
        ),
      ),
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

    // Цвета в стилистике Pulse
    const accentCyan = Color(0xFF00BCD4);
    const deepNavy = Color(0xFF0D2137);
    const mediumNavy = Color(0xFF142D4A);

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
                      AppTheme.primaryBlue.withValues(alpha: isDark ? 0.06 : 0.04),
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
                          activeServer, colorScheme, isDark, accentCyan, mediumNavy,
                        ),
                        const SizedBox(height: 24),

                        // ── Login field ──
                        _buildTextField(
                          controller: _usernameController,
                          label: 'Логин',
                          icon: Icons.person_outline_rounded,
                          colorScheme: colorScheme,
                          isDark: isDark,
                          mediumNavy: mediumNavy,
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
                          mediumNavy: mediumNavy,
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
                        _buildRememberMe(colorScheme, isDark, accentCyan),
                        const SizedBox(height: 24),

                        // ── Login button ──
                        _buildLoginButton(authState, isDark, accentCyan),
                        const SizedBox(height: 20),

                        // ── Сохранённые аккаунты ──
                        if (_savedCredentials.isNotEmpty)
                          _buildSavedAccountsList(isDark, accentCyan, colorScheme),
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
    bool isDark,
    Color accentCyan,
    Color mediumNavy,
  ) {
    return GestureDetector(
      onTap: _openServerList,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          color: isDark
              ? mediumNavy.withValues(alpha: 0.5)
              : Colors.white.withValues(alpha: 0.7),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: isDark
                ? accentCyan.withValues(alpha: 0.12)
                : accentCyan.withValues(alpha: 0.15),
          ),
          boxShadow: [
            if (!isDark)
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.04),
                blurRadius: 10,
                offset: const Offset(0, 2),
              ),
          ],
        ),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: accentCyan.withValues(alpha: isDark ? 0.15 : 0.1),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                Icons.dns_outlined,
                size: 18,
                color: accentCyan,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    activeServer?.name ?? 'Сервер не выбран',
                    style: TextStyle(
                      color: colorScheme.onSurface,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    activeServer?.displayURL ?? 'Нажмите для настройки',
                    style: TextStyle(
                      color: colorScheme.onSurface.withValues(alpha: 0.45),
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              Icons.chevron_right_rounded,
              color: colorScheme.onSurface.withValues(alpha: 0.25),
              size: 22,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTextField({
    required TextEditingController controller,
    required String label,
    required IconData icon,
    required ColorScheme colorScheme,
    required bool isDark,
    required Color mediumNavy,
    required Color accentCyan,
    bool obscureText = false,
    Widget? suffixIcon,
    String? Function(String?)? validator,
    TextInputAction? textInputAction,
    void Function(String)? onFieldSubmitted,
  }) {
    return TextFormField(
      controller: controller,
      obscureText: obscureText,
      style: TextStyle(
        color: colorScheme.onSurface,
        fontSize: 15,
      ),
      decoration: InputDecoration(
        labelText: label,
        prefixIcon: Icon(icon, color: accentCyan.withValues(alpha: 0.7), size: 22),
        suffixIcon: suffixIcon,
        labelStyle: TextStyle(
          color: colorScheme.onSurface.withValues(alpha: 0.5),
          fontSize: 14,
        ),
        filled: true,
        fillColor: isDark
            ? mediumNavy.withValues(alpha: 0.4)
            : Colors.white.withValues(alpha: 0.7),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(
            color: isDark
                ? Colors.white.withValues(alpha: 0.06)
                : Colors.black.withValues(alpha: 0.08),
          ),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: accentCyan, width: 1.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: AppTheme.errorRed.withValues(alpha: 0.5)),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: AppTheme.errorRed, width: 1.5),
        ),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      ),
      validator: validator,
      textInputAction: textInputAction,
      onFieldSubmitted: onFieldSubmitted,
    );
  }

  Widget _buildRememberMe(ColorScheme colorScheme, bool isDark, Color accentCyan) {
    return Row(
      children: [
        SizedBox(
          width: 24,
          height: 24,
          child: Checkbox(
            value: _rememberMe,
            onChanged: (v) => setState(() => _rememberMe = v ?? false),
            activeColor: accentCyan,
            side: BorderSide(
              color: colorScheme.onSurface.withValues(alpha: 0.3),
            ),
          ),
        ),
        const SizedBox(width: 8),
        GestureDetector(
          onTap: () => setState(() => _rememberMe = !_rememberMe),
          child: Text(
            'Запомнить логин и пароль',
            style: TextStyle(
              color: colorScheme.onSurface.withValues(alpha: 0.7),
              fontSize: 14,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSavedAccountsList(bool isDark, Color accentCyan, ColorScheme colorScheme) {
    const mediumNavy = Color(0xFF142D4A);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.people_outline, size: 18, color: accentCyan.withValues(alpha: 0.7)),
            const SizedBox(width: 8),
            Text(
              'Сохранённые аккаунты',
              style: TextStyle(
                color: colorScheme.onSurface.withValues(alpha: 0.6),
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
            const Spacer(),
            TextButton.icon(
              onPressed: _confirmDeleteAll,
              icon: Icon(Icons.delete_outline, size: 16,
                  color: Colors.red.withValues(alpha: 0.7)),
              label: Text('Очистить',
                  style: TextStyle(fontSize: 12,
                      color: Colors.red.withValues(alpha: 0.7))),
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ..._savedCredentials.map((cred) => _buildSavedAccountTile(
              cred, isDark, accentCyan, colorScheme, mediumNavy)),
      ],
    );
  }

  Widget _buildSavedAccountTile(
    SavedCredential cred,
    bool isDark,
    Color accentCyan,
    ColorScheme colorScheme,
    Color mediumNavy,
  ) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: isDark
            ? mediumNavy.withValues(alpha: 0.4)
            : Colors.white.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => _loginWithSaved(cred),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: accentCyan.withValues(alpha: isDark ? 0.15 : 0.1),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(Icons.person, size: 20, color: accentCyan),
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
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        cred.serverName,
                        style: TextStyle(
                          color: colorScheme.onSurface.withValues(alpha: 0.5),
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: Icon(Icons.close, size: 18,
                      color: colorScheme.onSurface.withValues(alpha: 0.3)),
                  onPressed: () => _deleteSavedCredential(cred),
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                ),
              ],
            ),
          ),
        ),
      ),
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
            backgroundColor: Colors.orange,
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

  void _confirmDeleteAll() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        icon: const Icon(Icons.delete_forever, size: 40, color: Colors.red),
        title: const Text('Удалить все сохранённые?'),
        content: const Text(
          'Все сохранённые логины и пароли будут удалены. '
          'При следующем входе потребуется ввести их заново.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () async {
              Navigator.pop(ctx);
              final svc = ref.read(savedCredentialsServiceProvider);
              await svc.deleteAll();
              _loadSavedCredentials();
            },
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            child: const Text('Удалить все'),
          ),
        ],
      ),
    );
  }

    Widget _buildLoginButton(dynamic authState, bool isDark, Color accentCyan) {
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        gradient: LinearGradient(
          colors: [accentCyan, const Color(0xFF0097A7)],
        ),
        boxShadow: [
          BoxShadow(
            color: accentCyan.withValues(alpha: isDark ? 0.3 : 0.2),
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
