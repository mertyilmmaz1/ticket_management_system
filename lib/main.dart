import 'dart:ui';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'app.dart';
import 'core/logger.dart';
import 'core/platform_mode.dart';
import 'core/theme/app_theme.dart';
import 'firebase_options.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // KIOSK ayarları — sadece native (mobil) platformlarda anlamlı.
  if (!kIsWeb) {
    // edgeToEdge: status/nav bar şeffaf görünür ama içerik arkasına çizebilir.
    // immersiveSticky'i kullanmadık çünkü TextField focus ile klavye açılması
    // arasında bilinen bir Flutter Android bug'ı var (#22099).
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setSystemUIOverlayStyle(
      const SystemUiOverlayStyle(
        statusBarColor: AppColors.transparent,
        statusBarIconBrightness: Brightness.dark,
        systemNavigationBarColor: AppColors.transparent,
        systemNavigationBarIconBrightness: Brightness.dark,
      ),
    );
    // Sadece yatay yön — tablet POS standart yatay kullanım.
    await SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    // Tabletin ekranı operasyon boyunca asla kapanmasın.
    try {
      await WakelockPlus.enable();
    } catch (_) {}
  }

  FlutterError.onError = (details) {
    AppLogger.error(
      'FlutterError',
      error: details.exception,
      stackTrace: details.stack,
      tag: 'Flutter',
    );
    FlutterError.presentError(details);
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    AppLogger.error(
      'PlatformError',
      error: error,
      stackTrace: stack,
      tag: 'Platform',
    );
    FlutterError.reportError(
      FlutterErrorDetails(exception: error, stack: stack),
    );
    return true;
  };

  try {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );

    // Kalıcı önbellek (web: IndexedDB, mobil: SQLite). Tekrarlı okumalar
    // ağ beklemeden anında döner. Çok sekme açılırsa long-polling otomatik
    // ayarlanır.
    if (PlatformMode.useEmulator) {
      // TEST MODU: yerel emülatör. Kalıcı önbellek KAPALI — aksi halde aynı
      // tarayıcı origin'inde bekleyen test yazmaları sonradan canlıya
      // gidebilirdi.
      FirebaseFirestore.instance.settings = const Settings(
        persistenceEnabled: false,
      );
      FirebaseFirestore.instance.useFirestoreEmulator('localhost', 8080);
      await FirebaseAuth.instance.useAuthEmulator('localhost', 9099);
    } else {
      FirebaseFirestore.instance.settings = const Settings(
        persistenceEnabled: true,
        cacheSizeBytes: Settings.CACHE_SIZE_UNLIMITED,
      );
    }

    runApp(const ProviderScope(child: App()));
  } catch (e, st) {
    AppLogger.error(
      'Uygulama başlatılamadı',
      error: e,
      stackTrace: st,
      tag: 'Startup',
    );
    runApp(_StartupErrorApp(detail: _startupErrorDetail(e)));
  }
}

/// Başlangıç hatasının kısa teknik özeti (destek için; kullanıcıya ikincil
/// ve küçük gösterilir). Ham `toString()` dökümü (çok satırlı, İngilizce
/// PlatformException vb.) ana mesaj olarak gösterilmez.
String _startupErrorDetail(Object e) {
  if (e is FirebaseException) return '${e.plugin}/${e.code}';
  if (e is PlatformException) return 'platform/${e.code}';
  final type = e.runtimeType.toString();
  return type.length > 60 ? type.substring(0, 60) : type;
}

class _StartupErrorApp extends StatelessWidget {
  const _StartupErrorApp({required this.detail});

  /// Kısa teknik ayrıntı (hata kodu / tipi).
  final String detail;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      home: Scaffold(
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.error_outline,
                    size: 48,
                    color: AppColors.error,
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Uygulama başlatılamadı',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Uygulamayı kapatıp yeniden açın. Sorun sürerse internet '
                    'bağlantısını kontrol edin ve aşağıdaki hata kodunu '
                    'yöneticinize iletin.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 16,
                      height: 1.35,
                      color: AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 16),
                  SelectableText(
                    'Hata kodu: $detail',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.textMuted,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
