import 'package:flutter/foundation.dart';

/// Platforma göre hangi akışların açık olduğu + YALNIZCA geliştirme/test
/// için derleme bayrakları.
///
/// Üretim derlemelerinde (`flutter build web` / `flutter build apk`) bu
/// bayraklar set EDİLMEZ; davranış eskisiyle aynıdır:
///  - Native (Android tablet): Masalar → Adisyon → Hesap.
///  - Web (yönetim paneli, telefondan takip): Raporlar + Ürünler.
///
/// Test için (canlı veriye dokunmadan):
///   firebase emulators:start --only firestore,auth
///   flutter run -d chrome --web-port 5300 \
///     --dart-define=USE_EMULATOR=true --dart-define=TABLET_ON_WEB=true
class PlatformMode {
  PlatformMode._();

  /// Firestore + Auth yerel emülatöre bağlanır (canlı Firebase'e HİÇ gitmez).
  static const bool useEmulator = bool.fromEnvironment('USE_EMULATOR');

  /// Web'de tablet akışlarını da aç (yalnızca test; emülatörle birlikte).
  /// Emülatör olmadan açılamaz: canlı veride web'den adisyon açılmasın.
  static const bool forceTabletOnWeb =
      bool.fromEnvironment('TABLET_ON_WEB') && useEmulator;

  /// Masalar / adisyon / hesap kapatma akışları.
  static bool get tabletFlows => !kIsWeb || forceTabletOnWeb;

  /// Raporlar / ürün yönetimi (web yönetim paneli).
  static bool get adminPages => kIsWeb;

  /// '/' açılış sayfası Raporlar mı (web) yoksa Masalar mı (tablet)?
  static bool get homeIsReports => kIsWeb && !forceTabletOnWeb;
}
