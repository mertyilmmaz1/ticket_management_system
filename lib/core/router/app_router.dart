import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../platform_mode.dart';
import '../splash/splash_page.dart';
import '../../features/auth/presentation/login_page.dart';
import '../../features/auth/presentation/register_page.dart';
import '../../features/auth/presentation/tenant_select_page.dart';
import '../../features/tables/presentation/tables_home_page.dart';
import '../../features/adisyon/presentation/adisyon_page.dart';
import '../../features/adisyon/presentation/close_check_page.dart';
import '../../features/products/presentation/products_page.dart';
import '../../features/reports/presentation/reports_page.dart';

/// Platform-bazlı routing:
///  - Native (Android tablet) → adisyon akışı: Splash, Login, Tenant, Masalar,
///    Adisyon, Hesap Kapat. Raporlar / Ürün yönetimi YOK.
///  - Web (admin paneli) → Splash, Login, Tenant, Raporlar, Canlı Masalar
///    (salt-okunur), Ürün yönetimi. Adisyon / Hesap kapatma YOK.
///
/// [home] sabiti her iki platform için farklı bir sayfa render eder.
class AppRouter {
  AppRouter._();

  static const String splash = '/splash';
  static const String login = '/login';
  static const String register = '/register';
  static const String tenantSelect = '/tenant-select';
  // Home rotası her iki platformda da `/` — landing sayfası platforma göre değişir.
  static const String home = '/';

  // Native-only rotalar
  static const String adisyon = '/adisyon';
  static const String closeCheck = '/close-check';

  // Web-only rotalar
  static const String products = '/products';
  static const String reports = '/reports';
  // Salt-okunur masa durumu (patron telefondan izler; yazma aksiyonu yok).
  static const String liveTables = '/live-tables';

  static GoRouter create() => GoRouter(
    initialLocation: splash,
    routes: [
      GoRoute(path: splash, builder: (_, __) => const SplashPage()),
      GoRoute(path: login, builder: (_, __) => const LoginPage()),
      GoRoute(path: register, builder: (_, __) => const RegisterPage()),
      GoRoute(path: tenantSelect, builder: (_, __) => const TenantSelectPage()),
      // Landing: native → masalar, web → raporlar.
      GoRoute(
        path: home,
        builder:
            (_, __) =>
                PlatformMode.homeIsReports
                    ? const ReportsPage()
                    : const TablesHomePage(),
      ),
      // ── Native-only akışlar ──────────────────────────────────────
      if (PlatformMode.tabletFlows) ...[
        GoRoute(
          path: adisyon,
          builder: (_, state) {
            final raw = state.extra;
            final extra = raw is Map ? raw : const <String, dynamic>{};
            final tableId = extra['tableId'];
            final orderId = extra['orderId'];
            final tableName = extra['tableName'];
            final isPackage = extra['isPackage'];
            final validTableId =
                tableId is String && tableId.isNotEmpty ? tableId : null;
            final validOrderId =
                orderId is String && orderId.isNotEmpty ? orderId : null;
            // Masa ya da adisyon bilgisi olmadan açılırsa hiçbir masaya
            // bağlı olmayan "görünmez" adisyon oluşabilirdi.
            if (validTableId == null && validOrderId == null) {
              return const _RouteDataMissingPage(
                title: 'Masa bilgisi bulunamadı',
                message: 'Lütfen masalar ekranına dönüp masayı yeniden seçin.',
              );
            }
            final package = isPackage is bool ? isPackage : false;
            return AdisyonPage(
              tableId: validTableId,
              tableName:
                  tableName is String && tableName.isNotEmpty
                      ? tableName
                      : (package ? 'Paket' : 'Masa'),
              isPackage: package,
              orderId: validOrderId,
            );
          },
        ),
        GoRoute(
          path: closeCheck,
          builder: (_, state) {
            // state.extra tip kontrolü olmadan cast EDİLMEZ: başka tipte
            // Map (Map<dynamic, dynamic> / Map<String, Object>), String
            // ya da web geçmişinden geri yüklenen değer TypeError ile
            // GoRouter hata sayfasına düşürüyordu.
            final raw = state.extra;
            final extra = raw is Map ? raw : const <String, dynamic>{};
            final orderId = extra['orderId'];
            final total = extra['total'];
            final tableName = extra['tableName'];
            if (orderId is! String ||
                orderId.isEmpty ||
                total is! num ||
                !total.isFinite) {
              return const _RouteDataMissingPage(
                title: 'Adisyon verisi bulunamadı',
                message: 'Lütfen hesap ekranına geri dönüp tekrar deneyin.',
              );
            }
            return CloseCheckPage(
              orderId: orderId,
              total: total.toDouble(),
              tableName: tableName is String ? tableName : '',
            );
          },
        ),
      ],
      // ── Web-only akışlar ─────────────────────────────────────────
      if (PlatformMode.adminPages) ...[
        GoRoute(path: products, builder: (_, __) => const ProductsPage()),
        GoRoute(path: reports, builder: (_, __) => const ReportsPage()),
        GoRoute(
          path: liveTables,
          builder: (_, __) => const TablesHomePage(readOnly: true),
        ),
      ],
    ],
  );
}

class _RouteDataMissingPage extends StatelessWidget {
  const _RouteDataMissingPage({required this.title, required this.message});

  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Uyarı')),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline, size: 48),
              const SizedBox(height: 12),
              Text(title, textAlign: TextAlign.center),
              const SizedBox(height: 8),
              Text(
                message,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              const SizedBox(height: 20),
              // Güvenli geri dönüş: geri yığını boş olsa bile (ör. web
              // adres çubuğundan açılış) ana ekrana dönülebilsin.
              ElevatedButton.icon(
                onPressed: () => context.go(AppRouter.home),
                icon: const Icon(Icons.home_outlined),
                label: const Text('Ana Ekrana Dön'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
