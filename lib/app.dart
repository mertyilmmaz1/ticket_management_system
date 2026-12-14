import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'core/platform_mode.dart';
import 'core/router/app_router.dart';
import 'core/theme/app_theme.dart';

class App extends StatefulWidget {
  const App({super.key});

  @override
  State<App> createState() => _AppState();
}

class _AppState extends State<App> {
  late final GoRouter _router = AppRouter.create();

  @override
  Widget build(BuildContext context) {
    return MaterialApp.router(
      title: 'Adisyon',
      theme: AppTheme.light,
      routerConfig: _router,
      builder: (context, child) {
        // Android'de "Büyük yazı" açıkken sabit yükseklikli öğeler taşmasın:
        // yazı ölçeğini makul bir üst sınırla kırp.
        return MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.2,
          child: _RootFocusGuard(
            child: Stack(
              children: [
                child ?? const SizedBox.shrink(),
                if (PlatformMode.useEmulator) const _EmulatorBanner(),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Emülatör (test) modunda ekranın köşesinde kalıcı "TEST" bandı.
class _EmulatorBanner extends StatelessWidget {
  const _EmulatorBanner();

  @override
  Widget build(BuildContext context) {
    return const Positioned(
      top: 0,
      right: 0,
      child: IgnorePointer(
        child: Banner(
          message: 'TEST',
          location: BannerLocation.topEnd,
          color: AppColors.brandOrange,
        ),
      ),
    );
  }
}

class _RootFocusGuard extends StatefulWidget {
  const _RootFocusGuard({required this.child});

  final Widget child;

  @override
  State<_RootFocusGuard> createState() => _RootFocusGuardState();
}

class _RootFocusGuardState extends State<_RootFocusGuard>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // didChangeMetrics override'ı KASTEN yok: klavye açılınca metrics değişiyor;
  // burada unfocus çağırırsak klavye anında kapanır ve "titreşme" yaratır.
  // Sadece uygulama arkaplana / kapanmaya geçtiğinde focus temizlenir.

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      FocusManager.instance.primaryFocus?.unfocus();
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
