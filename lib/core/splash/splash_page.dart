import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../providers/app_providers.dart';
import '../router/app_router.dart';
import '../shell/app_shell.dart';
import '../theme/app_theme.dart';

/// İlk açılış: auth çözülünce yönlendirir.
///  - Oturum yok → giriş.
///  - Oturum var + cihazda kayıtlı işletme var + kullanıcı hâlâ üye →
///    doğrudan ana sayfa (şube tekrar sorulmaz).
///  - Aksi halde → işletme seçimi.
///
/// Görsel: marka siyahı zemin, turuncu marka işareti, turuncu ilerleme.
/// web/index.html yükleme ekranıyla aynı görünür (geçişte sıçrama olmaz).
class SplashPage extends ConsumerStatefulWidget {
  const SplashPage({super.key});

  @override
  ConsumerState<SplashPage> createState() => _SplashPageState();
}

class _SplashPageState extends ConsumerState<SplashPage> {
  bool _didNavigate = false;

  @override
  void initState() {
    super.initState();
    // FirebaseAuth.currentUser web/mobile'de IndexedDB/Keychain önbelleğinden
    // çoğu zaman anında gelir; varsa stream'i beklemeden devam et.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (FirebaseAuth.instance.currentUser != null) _routeSignedIn();
    });
  }

  void _goLogin() {
    if (_didNavigate || !mounted) return;
    _didNavigate = true;
    context.go(AppRouter.login);
  }

  Future<void> _routeSignedIn() async {
    if (_didNavigate || !mounted) return;
    _didNavigate = true;

    final tenant = await TenantSelectionStore.restore(
      ref.read(tenantRepositoryProvider),
    );
    if (!mounted) return;
    if (tenant != null) {
      ref.read(tenantIdProvider.notifier).state = tenant.id;
      ref.read(tenantNameProvider.notifier).state = tenant.name;
      context.go(AppRouter.home);
    } else {
      context.go(AppRouter.tenantSelect);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Henüz yönlendirmediysek auth stream'ini dinle.
    final auth = ref.watch(currentUserProvider);
    if (!_didNavigate && !auth.isLoading) {
      final signedIn = auth.valueOrNull != null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (signedIn) {
          _routeSignedIn();
        } else {
          _goLogin();
        }
      });
    }

    return AnnotatedRegion<SystemUiOverlayStyle>(
      // Siyah zeminde durum çubuğu ikonları açık renk olsun. Sonraki
      // sayfalar (AppBar / AppShell / AuthLayout) koyu ikonlara geri döner.
      value: ShellOverlayStyles.onDark,
      child: Scaffold(
        backgroundColor: AppColors.ink,
        body: Stack(
          children: [
            Center(
              child: Semantics(
                label: 'Adisyon yükleniyor',
                child: const Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    BrandMark(
                      size: 88,
                      onDark: true,
                      vertical: true,
                      wordmarkSize: 32,
                    ),
                    SizedBox(height: 36),
                    SizedBox(
                      width: 34,
                      height: 34,
                      child: CircularProgressIndicator(
                        strokeWidth: 3,
                        color: AppColors.brandOrange,
                        backgroundColor: AppColors.inkRaised,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            // Küçük sürüm alt bilgisi (önbellekte eski build var mı?).
            const Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: EdgeInsets.only(bottom: 16),
                  child: AppVersionText(onDark: true),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
