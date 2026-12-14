/// Uygulama versiyon bilgisi.
/// Her deploy öncesi [appBuildNumber] arttırılır; menünün altında ve giriş
/// ekranlarında gösterilir, böylece tarayıcıdaki cache'in eski sürümü
/// gösterip göstermediği anında anlaşılır.
class AppVersion {
  AppVersion._();

  /// Manuel artırılan derleme numarası — her `flutter build web` + deploy'da +1.
  /// web/flutter_bootstrap.js içindeki `BUILD` de aynı anda güncellenmeli
  /// (test/app_version_test.dart denetler).
  static const int appBuildNumber = 19;

  /// Semantik sürüm (büyük değişikliklerde elle güncelle).
  static const String appVersion = '1.0.0';

  /// Sol-alt rozet metni.
  static String get label => 'v$appVersion · build $appBuildNumber';
}
