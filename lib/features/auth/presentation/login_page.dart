import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/constants.dart';
import '../../../core/errors/user_message.dart';
import '../../../core/logger.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/router/app_router.dart';
import '../../../core/shell/app_shell.dart';
import '../../../core/theme/app_theme.dart';

class LoginPage extends ConsumerStatefulWidget {
  const LoginPage({super.key});

  @override
  ConsumerState<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends ConsumerState<LoginPage> {
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _loading = false;
  bool _obscurePassword = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _redirectIfLoggedIn());
  }

  void _redirectIfLoggedIn() {
    final user = ref.read(currentUserProvider).valueOrNull;
    if (user != null && mounted) context.go(AppRouter.tenantSelect);
  }

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _signIn() async {
    // Enter + buton aynı anda → çift istek olmasın.
    if (_loading) return;
    final email = _emailController.text.trim();
    final password = _passwordController.text;
    if (email.isEmpty || password.isEmpty) {
      setState(() => _error = 'E-posta ve şifre girin');
      return;
    }

    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await FirebaseAuth.instance.signInWithEmailAndPassword(
        email: email,
        password: password,
      );
      if (!mounted) return;
      setState(() => _loading = false);
      context.go(AppRouter.tenantSelect);
    } on FirebaseAuthException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = _mapAuthError(e);
        _loading = false;
      });
    } catch (e, st) {
      AppLogger.error('Login failed', error: e, stackTrace: st, tag: 'Auth');
      if (!mounted) return;
      setState(() {
        _error = userMessage(e);
        _loading = false;
      });
    }
  }

  String _mapAuthError(FirebaseAuthException e) {
    switch (e.code) {
      case 'invalid-email':
        return 'Geçersiz e-posta adresi';
      case 'user-disabled':
        return 'Bu kullanıcı devre dışı bırakılmış';
      case 'user-not-found':
      case 'wrong-password':
      case 'invalid-credential':
        return 'E-posta veya şifre hatalı';
      case 'too-many-requests':
        return 'Çok fazla deneme yapıldı, lütfen daha sonra tekrar deneyin';
      case 'network-request-failed':
        return 'İnternet bağlantınızı kontrol edin';
      default:
        return userMessage(e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return AuthLayout(
      child: AutofillGroup(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Giriş Yap', style: theme.textTheme.headlineMedium),
            const SizedBox(height: 6),
            Text(
              'Sipariş ve masa yönetim paneline giriş yapın.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(height: 28),
            TextField(
              controller: _emailController,
              decoration: const InputDecoration(
                labelText: 'E-posta',
                prefixIcon: Icon(Icons.alternate_email),
              ),
              keyboardType: TextInputType.emailAddress,
              textInputAction: TextInputAction.next,
              autofillHints: const [AutofillHints.email],
              enabled: !_loading,
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _passwordController,
              decoration: InputDecoration(
                labelText: 'Şifre',
                prefixIcon: const Icon(Icons.lock_outline),
                suffixIcon: IconButton(
                  tooltip:
                      _obscurePassword ? 'Şifreyi göster' : 'Şifreyi gizle',
                  icon: Icon(
                    _obscurePassword ? Icons.visibility_off : Icons.visibility,
                  ),
                  onPressed:
                      () =>
                          setState(() => _obscurePassword = !_obscurePassword),
                ),
              ),
              obscureText: _obscurePassword,
              textInputAction: TextInputAction.done,
              autofillHints: const [AutofillHints.password],
              enabled: !_loading,
              onSubmitted: (_) => _signIn(),
            ),
            if (_error != null) ...[
              const SizedBox(height: 16),
              AuthErrorBox(message: _error!),
            ],
            const SizedBox(height: 24),
            AuthSubmitButton(
              loading: _loading,
              onPressed: _signIn,
              icon: Icons.login,
              label: 'Giriş Yap',
              loadingLabel: 'Giriş yapılıyor…',
            ),
          ],
        ),
      ),
    );
  }
}

// ============================================================================
// Giriş / kayıt ekranlarının ortak marka düzeni (register_page de kullanır).
// ============================================================================

/// Geniş ekranda (tablet/masaüstü): solda siyah marka paneli, sağda beyaz
/// form kartı. Telefonda: marka işareti formun üstünde, hero panel yok.
class AuthLayout extends StatelessWidget {
  const AuthLayout({super.key, required this.child});

  /// Beyaz kartın içeriği.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: ShellOverlayStyles.onLight,
      child: Scaffold(
        backgroundColor: AppColors.background,
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              // Yatay telefonda (geniş ama kısa) hero sığmaz → dar düzen.
              final isWide =
                  constraints.maxWidth >= 900 && constraints.maxHeight >= 560;

              final card = Card(
                margin: EdgeInsets.zero,
                color: AppColors.surface,
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: isWide ? 36 : 24,
                    vertical: isWide ? 36 : 28,
                  ),
                  child: child,
                ),
              );

              if (!isWide) {
                return Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: AppConstants.screenPadding,
                    ),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 460),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const Center(child: BrandMark(size: 48)),
                          const SizedBox(height: 24),
                          card,
                          const SizedBox(height: 16),
                          const AppVersionText(),
                        ],
                      ),
                    ),
                  ),
                );
              }

              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Expanded(flex: 5, child: _AuthHeroPanel()),
                  Expanded(
                    flex: 6,
                    child: Center(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(
                          AppConstants.screenPadding,
                        ),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 480),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              card,
                              const SizedBox(height: 16),
                              const AppVersionText(),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Form içi hata kutusu (açık kırmızı zemin, koyu kırmızı yazı).
class AuthErrorBox extends StatelessWidget {
  const AuthErrorBox({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.errorContainer,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.error.withValues(alpha: 0.35)),
        ),
        child: Row(
          children: [
            const Icon(Icons.error_outline, color: AppColors.error, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message,
                style: const TextStyle(
                  color: AppColors.onErrorContainer,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Turuncu birincil buton; yüklenirken pasif + görünür spinner.
class AuthSubmitButton extends StatelessWidget {
  const AuthSubmitButton({
    super.key,
    required this.loading,
    required this.onPressed,
    required this.icon,
    required this.label,
    required this.loadingLabel,
  });

  final bool loading;
  final VoidCallback onPressed;
  final IconData icon;
  final String label;
  final String loadingLabel;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: AppConstants.minTouchTarget + 4,
      child: ElevatedButton.icon(
        onPressed: loading ? null : onPressed,
        icon:
            loading
                ? const SizedBox(
                  height: 20,
                  width: 20,
                  // Pasif buton zemini açık gri → spinner turuncu (görünür).
                  child: CircularProgressIndicator(
                    strokeWidth: 2.5,
                    color: AppColors.primary,
                  ),
                )
                : Icon(icon),
        label: Text(loading ? loadingLabel : label),
      ),
    );
  }
}

class _AuthHeroPanel extends StatelessWidget {
  const _AuthHeroPanel();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final headline = theme.textTheme.headlineMedium?.copyWith(
      color: AppColors.onDark,
      fontSize: 36,
      height: 1.18,
      letterSpacing: -0.5,
    );

    return ColoredBox(
      color: AppColors.ink,
      child: Stack(
        clipBehavior: Clip.hardEdge,
        children: [
          // Hafif turuncu ışıltılar.
          const Positioned(
            top: -160,
            right: -140,
            child: _Glow(size: 420, alpha: 0.30),
          ),
          const Positioned(
            bottom: -120,
            left: -120,
            child: _Glow(size: 300, alpha: 0.16),
          ),
          Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 56, vertical: 40),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const BrandMark(size: 52, onDark: true, wordmarkSize: 28),
                    const SizedBox(height: 40),
                    Text.rich(
                      TextSpan(
                        children: [
                          const TextSpan(text: 'Restoranınızı '),
                          TextSpan(
                            text: 'tek panelden',
                            style: headline?.copyWith(
                              color: AppColors.brandOrange,
                            ),
                          ),
                          const TextSpan(text: ' yönetin.'),
                        ],
                      ),
                      style: headline,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Masalar, paket siparişler, ürünler ve ciro takibi '
                      'tek bir dokunuşta.',
                      style: theme.textTheme.bodyLarge?.copyWith(
                        color: AppColors.onDarkMuted,
                        fontSize: 17,
                        height: 1.5,
                      ),
                    ),
                    const SizedBox(height: 36),
                    const _FeatureRow(
                      icon: Icons.table_restaurant_outlined,
                      title: 'Masa Yönetimi',
                      subtitle: 'Açık ve boş masaları anında görün',
                    ),
                    const SizedBox(height: 16),
                    const _FeatureRow(
                      icon: Icons.takeout_dining_outlined,
                      title: 'Paket Siparişler',
                      subtitle: 'Dışarıya servis takibi',
                    ),
                    const SizedBox(height: 16),
                    const _FeatureRow(
                      icon: Icons.bar_chart_rounded,
                      title: 'Anlık Raporlar',
                      subtitle: 'Günlük, haftalık ve aylık ciro',
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Glow extends StatelessWidget {
  const _Glow({required this.size, required this.alpha});

  final double size;
  final double alpha;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(
            colors: [
              AppColors.brandOrange.withValues(alpha: alpha),
              AppColors.brandOrange.withValues(alpha: 0),
            ],
          ),
        ),
      ),
    );
  }
}

class _FeatureRow extends StatelessWidget {
  const _FeatureRow({
    required this.icon,
    required this.title,
    required this.subtitle,
  });

  final IconData icon;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          width: 44,
          height: 44,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: AppColors.inkRaised,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.inkBorder),
          ),
          child: Icon(icon, color: AppColors.brandOrange, size: 22),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  color: AppColors.onDark,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: const TextStyle(
                  color: AppColors.onDarkMuted,
                  fontSize: 14,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
