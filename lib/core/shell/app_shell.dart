import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../features/adisyon/presentation/pending_writes_sign_out.dart';
import '../app_version.dart';
import '../constants.dart';
import '../errors/user_message.dart';
import '../platform_mode.dart';
import '../providers/app_providers.dart';
import '../responsive/responsive.dart';
import '../router/app_router.dart';
import '../theme/app_theme.dart';

/// Kabuktaki menü bölümleri. [liveTables]: web yönetim panelinde salt-okunur
/// "Canlı Masalar" (patron telefondan izler).
enum AppSection { tables, liveTables, products, reports }

/// Durum çubuğu stilleri (yalnızca Android/iOS'ta etkili; web'de no-op).
/// AppBar'sız sayfalar bunu AnnotatedRegion ile verir; yoksa önceki sayfanın
/// (ör. siyah splash'in açık ikonları) stili açık zeminde kalır.
class ShellOverlayStyles {
  ShellOverlayStyles._();

  /// Açık zemin: koyu ikonlar.
  static const SystemUiOverlayStyle onLight = SystemUiOverlayStyle(
    statusBarColor: AppColors.transparent,
    statusBarIconBrightness: Brightness.dark,
    statusBarBrightness: Brightness.light,
  );

  /// Siyah zemin: açık ikonlar.
  static const SystemUiOverlayStyle onDark = SystemUiOverlayStyle(
    statusBarColor: AppColors.transparent,
    statusBarIconBrightness: Brightness.light,
    statusBarBrightness: Brightness.dark,
  );
}

/// Tablet/web kabuğu: solda marka siyahı sidebar, sağda beyaz üst bar +
/// içerik. Telefon genişliğinde sidebar gizlenir; beyaz AppBar + koyu drawer.
///
/// Tek menü öğesi varsa (native tablet: yalnız "Masalar") geniş ekranda da
/// 96 px dar rail kullanılır; genişlik masa ızgarasına kalır. 248 px'lik
/// sidebar yalnızca 2+ öğe varken yatay geniş ekranda açılır.
class AppShell extends ConsumerWidget {
  const AppShell({
    super.key,
    required this.section,
    required this.title,
    required this.child,
    this.actions,
    this.titleWidget,
  });

  final AppSection section;
  final String title;
  final Widget child;
  final List<Widget>? actions;
  final Widget? titleWidget;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final screenClass = screenClassOf(context);
    final tenantName = ref.watch(tenantNameProvider) ?? 'İşletme';
    final entries = _navEntries();

    if (screenClass.isPhone) {
      final theme = Theme.of(context);
      return Scaffold(
        appBar: AppBar(
          shape: const Border(bottom: BorderSide(color: AppColors.outlineSoft)),
          title:
              titleWidget ??
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
                  Text(
                    tenantName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              ),
          actions: actions,
        ),
        drawer: Drawer(
          backgroundColor: AppColors.ink,
          surfaceTintColor: AppColors.transparent,
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.horizontal(right: Radius.circular(20)),
          ),
          child: SafeArea(
            child: _ShellNavPanel(
              entries: entries,
              section: section,
              tenantName: tenantName,
              extended: true,
              inDrawer: true,
              onSelect: (s) => _navigate(context, s),
              onTenantChange: () => _changeTenant(context),
              onSignOut: () => confirmSignOut(context, ref),
            ),
          ),
        ),
        body: child,
      );
    }

    final extended = screenClass.isTabletLandscape && entries.length > 1;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: ShellOverlayStyles.onLight,
      child: Scaffold(
        body: SafeArea(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                width: extended ? 248 : 96,
                color: AppColors.ink,
                child: _ShellNavPanel(
                  entries: entries,
                  section: section,
                  tenantName: tenantName,
                  extended: extended,
                  inDrawer: false,
                  onSelect: (s) => _navigate(context, s),
                  onTenantChange: () => _changeTenant(context),
                  onSignOut: () => confirmSignOut(context, ref),
                ),
              ),
              Expanded(
                child: Column(
                  children: [
                    _ShellTopBar(
                      title: title,
                      titleWidget: titleWidget,
                      // Dar rail'de işletme adı görünmüyor → başlık altında.
                      subtitle: extended ? null : tenantName,
                      actions: actions,
                    ),
                    Expanded(child: child),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Hangi menü öğelerinin görüneceğine PlatformMode karar verir.
  List<_NavEntry> _navEntries() => [
    // Native (tablet): sadece Masalar. Adisyon ve raporlama yok.
    if (PlatformMode.tabletFlows)
      const _NavEntry(
        section: AppSection.tables,
        icon: Icons.table_restaurant_outlined,
        selectedIcon: Icons.table_restaurant,
        label: 'Masalar',
      ),
    // Web (yönetim paneli): Raporlar + Canlı Masalar (salt-okunur) + Ürünler.
    if (PlatformMode.adminPages) ...[
      const _NavEntry(
        section: AppSection.reports,
        icon: Icons.bar_chart_rounded,
        selectedIcon: Icons.bar_chart_rounded,
        label: 'Raporlar',
      ),
      const _NavEntry(
        section: AppSection.liveTables,
        icon: Icons.table_bar_outlined,
        selectedIcon: Icons.table_bar,
        label: 'Canlı Masalar',
        compactLabel: 'Canlı',
      ),
      const _NavEntry(
        section: AppSection.products,
        icon: Icons.inventory_2_outlined,
        selectedIcon: Icons.inventory_2,
        label: 'Ürünler',
      ),
    ],
  ];

  void _navigate(BuildContext context, AppSection s) {
    if (s == section) return;
    switch (s) {
      case AppSection.tables:
        // Native landing (Masalar)
        context.go(AppRouter.home);
        break;
      case AppSection.liveTables:
        context.go(AppRouter.liveTables);
        break;
      case AppSection.products:
        context.go(AppRouter.products);
        break;
      case AppSection.reports:
        // Web landing (Raporlar) — web'de home zaten Raporlar.
        context.go(
          PlatformMode.homeIsReports ? AppRouter.home : AppRouter.reports,
        );
        break;
    }
  }

  Future<void> _changeTenant(BuildContext context) async {
    // Kayıt silinmeden sayfa açılırsa seçim ekranı eski şubeyi geri yükler.
    await TenantSelectionStore.clear();
    if (context.mounted) context.go(AppRouter.tenantSelect);
  }
}

/// "Çıkış" akışı: onay → kayıtlı işletme seçimini sil → oturumu kapat →
/// giriş ekranı. Kabuk ve işletme seçim ekranı ortak kullanır.
///
/// Adisyon ekranından çıkılmış ama yazılması (yeniden denemesi) süren ürün
/// varsa onay ürün adlarıyla uyarır ve beklemeyi önerir: oturum kapanınca
/// denemeler reddedilir, ürün kaydedilmeyebilir (bkz.
/// [confirmSignOutWithPendingWrites]).
Future<void> confirmSignOut(BuildContext context, WidgetRef ref) async {
  // Kayıt yalnızca oluşturulmuşsa okunur (yoksa bekleyen yazım da yoktur;
  // çıkışta yeni dinleyici açılmasın).
  final writes =
      ref.exists(pendingOrderWritesProvider)
          ? ref.read(pendingOrderWritesProvider)
          : null;
  final decision = await confirmSignOutWithPendingWrites(context, writes);
  if (decision == SignOutDecision.cancel || !context.mounted) return;
  // "Yine de çık": hâlâ yazılmakta olanlar çıkıştan sonra bildirilir.
  final unsure =
      decision == SignOutDecision.proceedAnyway && writes != null
          ? pendingWriteLabels(writes.running)
          : '';
  final messenger = ScaffoldMessenger.maybeOf(context);

  try {
    await TenantSelectionStore.clear();
    await FirebaseAuth.instance.signOut();
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(userMessage(e))));
    }
    return;
  }
  if (!context.mounted) return;
  context.go(AppRouter.login);
  // Bir sonraki kullanıcı eski şubenin stream'lerini devralmasın.
  ref.read(tenantIdProvider.notifier).state = null;
  ref.read(tenantNameProvider.notifier).state = null;
  if (unsure.isNotEmpty && messenger != null && messenger.mounted) {
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          '$unsure kaydı doğrulanamayabilir; tekrar giriş yapınca masayı '
          'açıp kontrol edin — görünmüyorsa ekleyin.',
        ),
      ),
    );
  }
}

/// Marka işareti: turuncu yuvarlak kare içinde siyah restoran ikonu +
/// "Adisyon" yazısı (açık zeminde siyah, koyu zeminde beyaz).
///
/// Yatay kullanımda genişliği sınırlı bir ebeveyn içinde olmalı.
class BrandMark extends StatelessWidget {
  const BrandMark({
    super.key,
    this.size = 44,
    this.onDark = false,
    this.showWordmark = true,
    this.vertical = false,
    this.subtitle,
    this.wordmarkSize,
  });

  /// Turuncu karonun kenar uzunluğu.
  final double size;

  /// Koyu (siyah) zeminde mi? Yazı rengi buna göre seçilir.
  final bool onDark;

  /// false → yalnızca turuncu karo.
  final bool showWordmark;

  /// true → karo üstte, yazı altta (splash).
  final bool vertical;

  /// Yazının altında küçük ikinci satır (ör. işletme adı).
  final String? subtitle;

  final double? wordmarkSize;

  static const String brandName = 'Adisyon';

  @override
  Widget build(BuildContext context) {
    final tile = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: AppColors.brandOrange,
        borderRadius: BorderRadius.circular(size * 0.28),
      ),
      child: Icon(
        Icons.restaurant_menu,
        color: AppColors.ink,
        size: size * 0.56,
      ),
    );

    if (!showWordmark) {
      return Semantics(label: brandName, image: true, child: tile);
    }

    final word = Text(
      brandName,
      maxLines: 1,
      style: TextStyle(
        fontSize: wordmarkSize ?? (vertical ? size * 0.38 : size * 0.5),
        fontWeight: FontWeight.w800,
        letterSpacing: -0.3,
        height: 1.1,
        color: onDark ? AppColors.onDark : AppColors.textPrimary,
      ),
    );
    final sub =
        subtitle == null
            ? null
            : Text(
              subtitle!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: vertical ? TextAlign.center : TextAlign.start,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                height: 1.3,
                color: onDark ? AppColors.onDarkMuted : AppColors.textSecondary,
              ),
            );

    if (vertical) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          tile,
          SizedBox(height: size * 0.24),
          word,
          if (sub != null) ...[const SizedBox(height: 4), sub],
        ],
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        tile,
        SizedBox(width: size * 0.3),
        Flexible(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              word,
              if (sub != null) ...[const SizedBox(height: 2), sub],
            ],
          ),
        ),
      ],
    );
  }
}

class _NavEntry {
  const _NavEntry({
    required this.section,
    required this.icon,
    required this.selectedIcon,
    required this.label,
    this.compactLabel,
  });

  final AppSection section;
  final IconData icon;
  final IconData selectedIcon;
  final String label;

  /// Dar rail'de (96 px) sığmayan uzun etiketler için kısa hâli.
  final String? compactLabel;
}

class _ShellTopBar extends StatelessWidget {
  const _ShellTopBar({
    required this.title,
    this.titleWidget,
    this.subtitle,
    this.actions,
  });

  final String title;
  final Widget? titleWidget;
  final String? subtitle;
  final List<Widget>? actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final titleStyle = theme.textTheme.headlineMedium!.copyWith(
      fontSize: 24,
      color: AppColors.textPrimary,
    );

    Widget heading =
        titleWidget ??
        Text(title, maxLines: 1, overflow: TextOverflow.ellipsis);
    if (titleWidget == null && subtitle != null) {
      heading = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          heading,
          Text(
            subtitle!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: AppColors.textSecondary,
            ),
          ),
        ],
      );
    }

    return Container(
      height: 72,
      padding: const EdgeInsets.symmetric(horizontal: 24),
      decoration: const BoxDecoration(
        color: AppColors.surface,
        border: Border(bottom: BorderSide(color: AppColors.outlineSoft)),
      ),
      child: Row(
        children: [
          Expanded(child: DefaultTextStyle(style: titleStyle, child: heading)),
          if (actions != null) ...actions!,
        ],
      ),
    );
  }
}

/// Koyu navigasyon paneli: tablet rail'i ve telefon drawer'ı aynı içeriği
/// kullanır.
class _ShellNavPanel extends StatelessWidget {
  const _ShellNavPanel({
    required this.entries,
    required this.section,
    required this.tenantName,
    required this.extended,
    required this.inDrawer,
    required this.onSelect,
    required this.onTenantChange,
    required this.onSignOut,
  });

  final List<_NavEntry> entries;
  final AppSection section;
  final String tenantName;
  final bool extended;
  final bool inDrawer;
  final ValueChanged<AppSection> onSelect;
  final VoidCallback onTenantChange;
  final VoidCallback onSignOut;

  /// Drawer içindeysek önce drawer'ı kapat, sonra aksiyonu çalıştır.
  VoidCallback _wrap(BuildContext context, VoidCallback action) {
    return () {
      if (inDrawer) Scaffold.maybeOf(context)?.closeDrawer();
      action();
    };
  }

  @override
  Widget build(BuildContext context) {
    final brand =
        extended
            ? Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: BrandMark(size: 42, onDark: true, subtitle: tenantName),
              ),
            )
            // Center: stretch sütunda karo 96 px'e yayılmasın.
            : Center(
              child: Tooltip(
                message: tenantName,
                child: const BrandMark(size: 48, showWordmark: false),
              ),
            );

    // Kısa ekranlarda (yatay telefon / küçük pencere) taşmasın diye kaydırılabilir;
    // yeterli yükseklikte alt öğeler en alta yaslanır.
    return CustomScrollView(
      slivers: [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 20),
              brand,
              const SizedBox(height: 20),
              const _PanelDivider(),
              const SizedBox(height: 12),
              for (final e in entries)
                _NavTile(
                  icon: e.icon,
                  selectedIcon: e.selectedIcon,
                  label: e.label,
                  compactLabel: e.compactLabel,
                  selected: section == e.section,
                  extended: extended,
                  onTap: _wrap(context, () => onSelect(e.section)),
                ),
              const Spacer(),
              const SizedBox(height: 12),
              const _PanelDivider(),
              const SizedBox(height: 8),
              _NavTile(
                icon: Icons.storefront_outlined,
                label: 'İşletme Değiştir',
                compactLabel: 'İşletme',
                extended: extended,
                onTap: _wrap(context, onTenantChange),
              ),
              _NavTile(
                icon: Icons.logout_rounded,
                label: 'Çıkış',
                extended: extended,
                onTap: _wrap(context, onSignOut),
              ),
              const SizedBox(height: 10),
              _PanelVersion(extended: extended),
              const SizedBox(height: 14),
            ],
          ),
        ),
      ],
    );
  }
}

/// Nav panelinin en altında küçük, soluk sürüm metni. Dar rail'de iki satır.
class _PanelVersion extends StatelessWidget {
  const _PanelVersion({required this.extended});

  final bool extended;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: extended ? 28 : 6),
      child: Text(
        extended
            ? AppVersion.label
            : 'v${AppVersion.appVersion}\nbuild ${AppVersion.appBuildNumber}',
        textAlign: extended ? TextAlign.start : TextAlign.center,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          color: AppColors.onDarkMuted,
          fontSize: 11,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.2,
          height: 1.3,
        ),
      ),
    );
  }
}

/// Açık zeminli ekranların (giriş, işletme seçimi) ve siyah açılış ekranının
/// alt bilgisi: küçük, soluk "v1.0.0 · build 19". Tarayıcı önbelleğinin eski
/// sürümü gösterip göstermediği bir bakışta anlaşılır.
class AppVersionText extends StatelessWidget {
  const AppVersionText({super.key, this.onDark = false});

  /// Siyah zeminde mi (splash)?
  final bool onDark;

  @override
  Widget build(BuildContext context) {
    return Text(
      AppVersion.label,
      textAlign: TextAlign.center,
      maxLines: 1,
      style: TextStyle(
        color: onDark ? AppColors.onDarkMuted : AppColors.textMuted,
        fontSize: 12,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.2,
      ),
    );
  }
}

class _PanelDivider extends StatelessWidget {
  const _PanelDivider();

  @override
  Widget build(BuildContext context) {
    return const Divider(
      height: 1,
      thickness: 1,
      indent: 16,
      endIndent: 16,
      color: AppColors.inkBorder,
    );
  }
}

/// Koyu panelde tek menü öğesi. Seçili: solda turuncu çubuk, yükseltilmiş
/// koyu zemin, beyaz yazı, turuncu ikon. Diğerleri: soluk açık gri
/// (siyah zeminde ≥ 7:1 kontrast).
class _NavTile extends StatelessWidget {
  const _NavTile({
    required this.icon,
    required this.label,
    required this.extended,
    required this.onTap,
    this.selectedIcon,
    this.compactLabel,
    this.selected = false,
  });

  final IconData icon;
  final IconData? selectedIcon;
  final String label;
  final String? compactLabel;
  final bool extended;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final textColor = selected ? AppColors.onDark : AppColors.onDarkMuted;
    final iconColor = selected ? AppColors.brandOrange : AppColors.onDarkMuted;
    final iconData = selected ? (selectedIcon ?? icon) : icon;

    final Widget content =
        extended
            ? Row(
              children: [
                Icon(iconData, color: iconColor, size: 24),
                const SizedBox(width: 14),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: textColor,
                      fontSize: 16,
                      fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                    ),
                  ),
                ),
              ],
            )
            : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(iconData, color: iconColor, size: 26),
                const SizedBox(height: 4),
                Text(
                  compactLabel ?? label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: textColor,
                    fontSize: 12,
                    fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                  ),
                ),
              ],
            );

    Widget tile = Material(
      color: selected ? AppColors.inkRaised : AppColors.transparent,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        hoverColor: AppColors.inkRaised,
        highlightColor: AppColors.inkBorder,
        splashColor: AppColors.brandOrange.withValues(alpha: 0.16),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight:
                extended
                    ? AppConstants.minTouchTarget
                    : AppConstants.minTouchTarget + 10,
          ),
          child: Stack(
            alignment:
                extended
                    ? AlignmentDirectional.centerStart
                    : AlignmentDirectional.center,
            children: [
              Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: extended ? 16 : 4,
                  vertical: 8,
                ),
                child: content,
              ),
              if (selected)
                PositionedDirectional(
                  start: 0,
                  top: 12,
                  bottom: 12,
                  child: Container(
                    width: 4,
                    decoration: const BoxDecoration(
                      color: AppColors.brandOrange,
                      borderRadius: BorderRadiusDirectional.horizontal(
                        end: Radius.circular(4),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );

    if (!extended) tile = Tooltip(message: label, child: tile);

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: extended ? 12 : 10,
        vertical: 3,
      ),
      child: Semantics(button: true, selected: selected, child: tile),
    );
  }
}
