import 'package:flutter/material.dart';
import '../constants.dart';

/// Marka renk paleti: TURUNCU + SİYAH.
///
/// Kural (CLAUDE.md): widget'larda hardcoded `Color(...)` / `Colors.x`
/// kullanılmaz; tüm renkler buradan gelir.
///
/// Kontrast notları (WCAG 2.x, hesaplanmış):
///  - [primary] (#C2410C) üstünde beyaz yazı 5.18:1 → AA (≥4.5:1) geçer;
///    15-17px buton yazıları ve 12-13px sayaç rozetleri için yeterli.
///    (Önceki #D9480F beyazla 4.30:1 idi, AA'nın altında kalıyordu.)
///  - [primaryText] (#C2410C) beyaz zeminde 5.18:1, [primarySoft] üstünde
///    4.88:1, [primaryContainer] üstünde 4.52:1 → turuncu metin için.
///  - [brandOrange] (#FF6B00) siyah zeminde 6.45:1 → koyu yüzeyde vurgu, logo.
///    Beyaz zeminde 2.86:1 olduğu için açık zeminde METİN rengi olmaz.
///  - [chartPrimary] (#EA580C) beyaz zeminde 3.56:1 → grafik çubukları
///    (metin dışı öğe, ≥3:1). Grafik serileri ayrı token'dır; [primary]
///    değişikliğinden etkilenmez.
class AppColors {
  AppColors._();

  // ── Marka ────────────────────────────────────────────────────────────
  /// Canlı marka turuncusu: logo, koyu zeminde vurgu, seçili gösterge.
  static const Color brandOrange = Color(0xFFFF6B00);

  /// Marka siyahı: sidebar, hero kartlar, seçili segment.
  static const Color brandBlack = Color(0xFF141414);

  /// Açık zeminde birincil aksiyon dolgusu (beyaz yazı ile, 5.18:1).
  /// Üstünde beyaz metin taşıyan her yüzey (buton, rozet, sayaç) bunu
  /// kullanır; daha açık bir turuncu ([chartPrimary], [brandOrange]) beyaz
  /// metin zemini OLMAZ (AA'yı geçmez).
  static const Color primary = Color(0xFFC2410C);

  /// Açık zeminde (beyaz / [primarySoft] / [primaryContainer]) turuncu
  /// metin ve ikon. Şu an [primary] ile aynı ton; ayrı tutuluyor ki dolgu
  /// rengi ileride değişirse metin kontrastı kendiliğinden bozulmasın.
  static const Color primaryText = Color(0xFFC2410C);

  /// Açık turuncu kap (seçili kalem, rozet zemini).
  static const Color primaryContainer = Color(0xFFFFEDD5);
  static const Color onPrimaryContainer = Color(0xFF9A3412);

  /// Çok açık turuncu zemin (vurgu bandı).
  static const Color primarySoft = Color(0xFFFFF7ED);

  // ── Koyu yüzeyler (siyah) ───────────────────────────────────────────
  static const Color ink = Color(0xFF141414);
  static const Color inkRaised = Color(0xFF262321);
  static const Color inkBorder = Color(0xFF3A3532);
  static const Color charcoal = Color(0xFF3F3F46);
  static const Color onDark = Color(0xFFFFFFFF);
  static const Color onDarkMuted = Color(0xFFA8A29E);

  // ── Nötrler (sıcak gri) ─────────────────────────────────────────────
  static const Color background = Color(0xFFF7F5F2);
  static const Color surface = Color(0xFFFFFFFF);
  static const Color surfaceMuted = Color(0xFFF1EDE9);
  static const Color outline = Color(0xFFD9D2CA);
  static const Color outlineSoft = Color(0xFFEAE5DF);
  static const Color textPrimary = ink;
  static const Color textSecondary = Color(0xFF57534E);
  static const Color textMuted = Color(0xFF78716C);
  static const Color white = Color(0xFFFFFFFF);
  static const Color transparent = Color(0x00000000);
  static const Color scrim = Color(0x8C000000);

  // ── Durum renkleri ──────────────────────────────────────────────────
  static const Color success = Color(0xFF15803D);
  static const Color successContainer = Color(0xFFDCFCE7);
  static const Color onSuccessContainer = Color(0xFF14532D);
  static const Color warning = Color(0xFFB45309);
  static const Color warningContainer = Color(0xFFFEF3C7);
  static const Color onWarningContainer = Color(0xFF78350F);
  static const Color error = Color(0xFFB91C1C);
  static const Color errorContainer = Color(0xFFFEE2E2);
  static const Color onErrorContainer = Color(0xFF7F1D1D);

  // ── Grafik ──────────────────────────────────────────────────────────
  /// Ana seri (ciro, nakit, masa): turuncu.
  static const Color chartPrimary = Color(0xFFEA580C);

  /// İkinci seri (kart, paket): koyu pas turuncu.
  /// Kömür grisi denendi; renk körlüğü doğrulayıcısında "gri okunuyor"
  /// (kroma tabanı) ve açıklık bandı kontrollerinden kaldı. #EA580C + #9A3412
  /// çifti tüm kontrolleri geçer (CVD ΔE 15.8, kontrast ≥ 3:1).
  static const Color chartSecondary = Color(0xFF9A3412);

  /// Karşılaştırma / önceki dönem: açık nötr.
  static const Color chartMuted = Color(0xFFD6D3D1);

  /// Izgara çizgileri.
  static const Color chartGrid = Color(0xFFEDE9E4);

  /// Yoğunluk (heatmap) skalası: boştan yoğuna turuncu.
  static const List<Color> heatScale = [
    Color(0xFFF5F5F4),
    Color(0xFFFFEDD5),
    Color(0xFFFED7AA),
    Color(0xFFFDBA74),
    Color(0xFFFB923C),
    Color(0xFFEA580C),
    Color(0xFFC2410C),
  ];

  static const Color cash = chartPrimary;
  static const Color card = chartSecondary;
  static const Color table = chartPrimary;
  static const Color package = chartSecondary;
}

/// Tablet (garson/kasa) ve telefon (takip) için tek açık tema.
class AppTheme {
  AppTheme._();

  static const _radius = 14.0;

  static ThemeData get light {
    const scheme = ColorScheme.light(
      primary: AppColors.primary,
      onPrimary: AppColors.white,
      primaryContainer: AppColors.primaryContainer,
      onPrimaryContainer: AppColors.onPrimaryContainer,
      secondary: AppColors.brandBlack,
      onSecondary: AppColors.white,
      secondaryContainer: AppColors.surfaceMuted,
      onSecondaryContainer: AppColors.ink,
      tertiary: AppColors.charcoal,
      onTertiary: AppColors.white,
      surface: AppColors.surface,
      onSurface: AppColors.textPrimary,
      onSurfaceVariant: AppColors.textSecondary,
      surfaceContainerHighest: AppColors.surfaceMuted,
      outline: AppColors.outline,
      outlineVariant: AppColors.outlineSoft,
      error: AppColors.error,
      onError: AppColors.white,
      errorContainer: AppColors.errorContainer,
      onErrorContainer: AppColors.onErrorContainer,
      inverseSurface: AppColors.ink,
      onInverseSurface: AppColors.white,
      inversePrimary: AppColors.brandOrange,
    );

    return ThemeData(
      useMaterial3: true,
      visualDensity: VisualDensity.standard,
      colorScheme: scheme,
      scaffoldBackgroundColor: AppColors.background,
      dividerColor: AppColors.outlineSoft,
      appBarTheme: const AppBarTheme(
        centerTitle: false,
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: AppColors.surface,
        foregroundColor: AppColors.textPrimary,
        surfaceTintColor: AppColors.transparent,
        titleTextStyle: TextStyle(
          fontSize: 22,
          fontWeight: FontWeight.w800,
          color: AppColors.textPrimary,
        ),
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: const BorderSide(color: AppColors.outlineSoft),
        ),
        margin: const EdgeInsets.all(6),
        color: AppColors.surface,
        surfaceTintColor: AppColors.transparent,
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: AppColors.primary,
          foregroundColor: AppColors.white,
          disabledBackgroundColor: AppColors.surfaceMuted,
          disabledForegroundColor: AppColors.textMuted,
          elevation: 0,
          minimumSize: const Size(
            AppConstants.minTouchTarget,
            AppConstants.minTouchTarget,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 18),
          textStyle: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(_radius),
          ),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: AppColors.primary,
          foregroundColor: AppColors.white,
          disabledBackgroundColor: AppColors.surfaceMuted,
          disabledForegroundColor: AppColors.textMuted,
          minimumSize: const Size(
            AppConstants.minTouchTarget,
            AppConstants.minTouchTarget,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
          textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(_radius),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.textPrimary,
          minimumSize: const Size(
            AppConstants.minTouchTarget,
            AppConstants.minTouchTarget,
          ),
          side: const BorderSide(color: AppColors.outline),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(_radius),
          ),
          textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: AppColors.primaryText,
          minimumSize: const Size(
            AppConstants.minTouchTarget,
            AppConstants.minTouchTarget,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        ),
      ),
      chipTheme: ChipThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        side: const BorderSide(color: AppColors.outline),
        selectedColor: AppColors.primaryContainer,
        backgroundColor: AppColors.surface,
        labelStyle: const TextStyle(
          color: AppColors.textPrimary,
          fontSize: 15,
          fontWeight: FontWeight.w600,
        ),
        secondaryLabelStyle: const TextStyle(
          color: AppColors.onPrimaryContainer,
          fontSize: 15,
          fontWeight: FontWeight.w700,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      ),
      // Seçili segment marka siyahı, yazı beyaz; seçili olmayan beyaz.
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          minimumSize: WidgetStateProperty.all(
            const Size(
              AppConstants.minTouchTarget,
              AppConstants.minTouchTarget,
            ),
          ),
          textStyle: WidgetStateProperty.all(
            const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
          ),
          backgroundColor: WidgetStateProperty.resolveWith(
            (s) =>
                s.contains(WidgetState.selected)
                    ? AppColors.brandBlack
                    : AppColors.surface,
          ),
          foregroundColor: WidgetStateProperty.resolveWith(
            (s) =>
                s.contains(WidgetState.selected)
                    ? AppColors.white
                    : AppColors.textPrimary,
          ),
          side: WidgetStateProperty.all(
            const BorderSide(color: AppColors.outline),
          ),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          minimumSize: const Size(
            AppConstants.minTouchTarget,
            AppConstants.minTouchTarget,
          ),
          padding: const EdgeInsets.all(12),
        ),
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: AppColors.primary,
      ),
      snackBarTheme: const SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: AppColors.ink,
        contentTextStyle: TextStyle(
          color: AppColors.white,
          fontSize: 15,
          fontWeight: FontWeight.w600,
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: AppColors.surface,
        surfaceTintColor: AppColors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      ),
      textTheme: const TextTheme(
        headlineMedium: TextStyle(
          fontSize: 30,
          fontWeight: FontWeight.w800,
          height: 1.15,
        ),
        titleLarge: TextStyle(
          fontSize: 22,
          fontWeight: FontWeight.w800,
          height: 1.2,
        ),
        titleMedium: TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.w700,
          height: 1.3,
        ),
        bodyLarge: TextStyle(fontSize: 16, height: 1.35),
        bodyMedium: TextStyle(fontSize: 15, height: 1.35),
        labelLarge: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: AppColors.surface,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 18,
          vertical: 16,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(_radius),
          borderSide: const BorderSide(color: AppColors.outline),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(_radius),
          borderSide: const BorderSide(color: AppColors.outline),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(_radius),
          borderSide: const BorderSide(color: AppColors.primary, width: 2),
        ),
        hintStyle: const TextStyle(fontSize: 16, color: AppColors.textMuted),
      ),
    );
  }
}
