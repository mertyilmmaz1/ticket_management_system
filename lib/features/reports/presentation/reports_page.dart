import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/constants.dart';
import '../../../core/errors/user_message.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/responsive/responsive.dart';
import '../../../core/router/app_router.dart';
import '../../../core/shell/app_shell.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/models/category_model.dart';
import '../../../data/models/product_model.dart';
import '../../../data/models/sales_report.dart';
import '../../../data/models/table_model.dart';
import 'widgets/distribution_card.dart';
import 'widgets/heatmap_card.dart';
import 'widgets/hero_section.dart';
import 'widgets/live_now_card.dart';
import 'widgets/period_toolbar.dart';
import 'widgets/ranking_cards.dart';
import 'widgets/reconciliation_card.dart';
import 'widgets/report_card.dart';
import 'widgets/report_formatting.dart';
import 'widgets/report_period.dart';
import 'widgets/tr_date_picker.dart';
import 'widgets/trend_card.dart';
import 'widgets/z_report_dialog.dart';

/// Raporlar (web yönetim paneli; çoğunlukla telefondan okunur).
///
/// TÜM rakamlar SalesReport'tan gelir (ciro = nakit + kart = masa + paket =
/// Σ ürün = grafikler = Z raporu). Arayüz OrderModel üzerinden toplam
/// hesaplamaz; tek istisna "Şu an" kartındaki açık adisyon özetidir.
class ReportsPage extends ConsumerStatefulWidget {
  const ReportsPage({super.key});

  @override
  ConsumerState<ReportsPage> createState() => _ReportsPageState();
}

/// Bir aralık ve o aralığın raporu (veri hangi aralığa aitse onunla tutulur:
/// money-11 — dönem değişince eski veri yeni başlık altında basılmasın).
class _Snapshot {
  const _Snapshot(this.range, this.report);
  final ReportRange range;
  final SalesReport report;
}

class _ReportsPageState extends ConsumerState<ReportsPage> {
  ReportPeriod _period = ReportPeriod.daily;
  DateTime _anchor = DateTime.now();

  _Snapshot? _current;
  _Snapshot? _previous;
  Object? _error;
  bool _previousFailed = false;

  StreamSubscription<SalesReport>? _currentSub;
  StreamSubscription<SalesReport>? _previousSub;
  String? _subscribedTenant;
  ReportRange? _subscribedRange;
  int _generation = 0;

  /// Son görülen raporlar: önceki/sonraki gezinmede anında gösterim.
  final Map<ReportRange, SalesReport> _cache = {};

  Timer? _clock;
  final GlobalKey _issuesKey = GlobalKey();

  // Hafızaya alınmış türetilmiş veriler (her build'de yeniden hesaplanmasın).
  SalesReport? _cmpSource;
  DateTime? _cmpCutoff;
  SalesReport? _cmpResult;

  List<ProductModel>? _mapProducts;
  List<CategoryModel>? _mapCategories;
  Map<String, String>? _productCategory;

  List<TableModel>? _mapTables;
  Map<String, String>? _tableNames;

  SalesReport? _catSource;
  Map<String, String>? _catMap;
  List<ProductSale>? _catResult;

  ReportRange get _range => ReportRange.of(_period, _anchor);

  @override
  void initState() {
    super.initState();
    ref.listenManual<String?>(tenantIdProvider, (prev, next) {
      if (prev != next) _subscribe();
    });
    _subscribe(initial: true);
    // "Bugün", "dünün aynı saatine göre" gibi zamana bağlı metinler için.
    _clock = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _clock?.cancel();
    _cancelSubscriptions();
    super.dispose();
  }

  void _cancelSubscriptions() {
    _currentSub?.cancel();
    _previousSub?.cancel();
    _currentSub = null;
    _previousSub = null;
  }

  void _remember(ReportRange range, SalesReport report) {
    _cache.remove(range);
    _cache[range] = report;
    while (_cache.length > 8) {
      _cache.remove(_cache.keys.first);
    }
  }

  /// Seçili aralık + bir önceki eşdeğer aralık için canlı rapora abone olur.
  /// Yeni aralık yüklenirken eski veri soluk gösterilir (tam ekran spinner yok).
  void _subscribe({bool initial = false, bool force = false}) {
    final tenantId = ref.read(tenantIdProvider);
    if (tenantId == null) {
      _cancelSubscriptions();
      _subscribedTenant = null;
      _subscribedRange = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && ref.read(tenantIdProvider) == null) {
          context.go(AppRouter.tenantSelect);
        }
      });
      return;
    }

    final range = _range;
    if (!force && tenantId == _subscribedTenant && range == _subscribedRange) {
      return;
    }

    if (tenantId != _subscribedTenant) {
      _cache.clear();
      _current = null;
      _previous = null;
    }
    _subscribedTenant = tenantId;
    _subscribedRange = range;
    _error = null;
    _previousFailed = false;

    final prevRange = range.previous;
    final cachedCurrent = _cache[range];
    if (cachedCurrent != null) _current = _Snapshot(range, cachedCurrent);
    final cachedPrevious = _cache[prevRange];
    if (cachedPrevious != null) {
      _previous = _Snapshot(prevRange, cachedPrevious);
    }

    _cancelSubscriptions();
    final gen = ++_generation;
    final repo = ref.read(orderRepositoryProvider);

    _currentSub = repo
        .streamSalesReport(tenantId, start: range.start, end: range.end)
        .listen(
          (report) {
            if (!mounted || gen != _generation) return;
            setState(() {
              _remember(range, report);
              _current = _Snapshot(range, report);
              _error = null;
            });
          },
          onError: (Object e) {
            if (!mounted || gen != _generation) return;
            setState(() => _error = e);
          },
        );

    _previousSub = repo
        .streamSalesReport(tenantId, start: prevRange.start, end: prevRange.end)
        .listen(
          (report) {
            if (!mounted || gen != _generation) return;
            setState(() {
              _remember(prevRange, report);
              _previous = _Snapshot(prevRange, report);
              _previousFailed = false;
            });
          },
          // Karşılaştırma isteğe bağlı: hatası ana raporu engellemez.
          onError: (Object _) {
            if (!mounted || gen != _generation) return;
            setState(() => _previousFailed = true);
          },
        );

    if (!initial && mounted) setState(() {});
  }

  void _setPeriod(ReportPeriod p) {
    if (p == _period) return;
    _period = p;
    _subscribe();
  }

  void _shift(int direction) {
    _anchor = _range.shift(direction).start;
    _subscribe();
  }

  void _goToday() {
    _anchor = DateTime.now();
    _subscribe();
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showTrDatePicker(
      context,
      initial: _anchor.isAfter(now) ? now : _anchor,
      period: _period,
      first: DateTime(2020),
      last: now,
    );
    if (picked == null || !mounted) return;
    _anchor = picked;
    _subscribe();
  }

  void _scrollToIssues() {
    final ctx = _issuesKey.currentContext;
    if (ctx == null) return;
    Scrollable.ensureVisible(
      ctx,
      duration: const Duration(milliseconds: 350),
      curve: Curves.easeOutCubic,
      alignment: 0.05,
    );
  }

  // ── Türetilmiş veriler ───────────────────────────────────────────────

  /// Önceki dönemin karşılaştırılabilir raporu. Dönem sürüyorsa önceki
  /// dönemin AYNI ANINA kadar olan kısmı (ör. bugün 15:00 ↔ dün 15:00).
  /// Yeni bir hesap değil: aynı SalesReport.build, daha kısa aralıkla.
  SalesReport? _comparableFor(_Snapshot cur, DateTime now) {
    final prev = _previous;
    if (prev == null || prev.range != cur.range.previous) return null;
    if (!cur.range.isInProgress(now)) return prev.report;

    final elapsed = now.difference(cur.range.start);
    var cutoff = prev.range.start.add(elapsed);
    if (cutoff.isAfter(prev.range.end)) cutoff = prev.range.end;
    cutoff = DateTime(
      cutoff.year,
      cutoff.month,
      cutoff.day,
      cutoff.hour,
      cutoff.minute,
    );
    if (identical(_cmpSource, prev.report) && _cmpCutoff == cutoff) {
      return _cmpResult;
    }
    final result = SalesReport.build(
      orders: [for (final s in prev.report.settlements) s.order],
      start: prev.range.start,
      end: cutoff,
    );
    _cmpSource = prev.report;
    _cmpCutoff = cutoff;
    _cmpResult = result;
    return result;
  }

  Map<String, String>? _productCategoryMap(
    List<ProductModel>? products,
    List<CategoryModel>? categories,
  ) {
    if (products == null || categories == null) return null;
    if (identical(products, _mapProducts) &&
        identical(categories, _mapCategories) &&
        _productCategory != null) {
      return _productCategory;
    }
    final catName = {for (final c in categories) c.id: c.name};
    final map = <String, String>{};
    for (final p in products) {
      final name = catName[p.categoryId];
      if (name != null) map[p.id] = name;
    }
    _mapProducts = products;
    _mapCategories = categories;
    _productCategory = map;
    return map;
  }

  Map<String, String>? _tableNameMap(List<TableModel>? tables) {
    if (tables == null) return null;
    if (identical(tables, _mapTables) && _tableNames != null) {
      return _tableNames;
    }
    _mapTables = tables;
    _tableNames = {for (final t in tables) t.id: t.name};
    return _tableNames;
  }

  List<ProductSale>? _categoriesFor(SalesReport report, ReportNames names) {
    final map = names.productCategory;
    if (map == null) return null;
    if (identical(report, _catSource) && identical(map, _catMap)) {
      return _catResult;
    }
    final result = report.categoryBreakdown(names.categoryOf);
    _catSource = report;
    _catMap = map;
    _catResult = result;
    return result;
  }

  // ── Arayüz ───────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final tenantId = ref.watch(tenantIdProvider);
    // Yalnızca seçili şubenin listeleri (şube değişiminden hemen sonra
    // önceki şubenin masa / ürün adları kullanılmasın).
    final names = ReportNames(
      tableNames: _tableNameMap(
        tenantScoped(ref.watch(tablesStreamProvider), tenantId),
      ),
      productCategory: _productCategoryMap(
        tenantScoped(ref.watch(productsStreamProvider), tenantId),
        tenantScoped(ref.watch(categoriesStreamProvider), tenantId),
      ),
    );

    final now = DateTime.now();
    final range = _range;
    final cur = _current;
    final stale = cur == null || cur.range != range;
    final zSnapshot =
        (!stale && cur.range.period == ReportPeriod.daily) ? cur : null;
    final phoneScreen = screenClassOf(context).isPhone;

    return AppShell(
      section: AppSection.reports,
      title: 'Raporlar',
      actions: [
        if (range.period == ReportPeriod.daily)
          phoneScreen
              ? IconButton(
                tooltip: 'Z Raporu',
                onPressed: zSnapshot == null ? null : () => _openZ(zSnapshot),
                icon: const Icon(Icons.receipt_long),
              )
              : Padding(
                padding: const EdgeInsets.only(left: 8),
                child: FilledButton.tonalIcon(
                  onPressed: zSnapshot == null ? null : () => _openZ(zSnapshot),
                  icon: const Icon(Icons.receipt_long),
                  label: const Text('Z Raporu'),
                ),
              ),
      ],
      child:
          tenantId == null
              ? const SizedBox.shrink()
              : Column(
                children: [
                  SizedBox(
                    height: 3,
                    child:
                        stale && _error == null
                            ? const LinearProgressIndicator(minHeight: 3)
                            : null,
                  ),
                  Expanded(
                    child: LayoutBuilder(
                      builder:
                          (context, c) => _buildBody(
                            context,
                            c,
                            now: now,
                            range: range,
                            stale: stale,
                            names: names,
                          ),
                    ),
                  ),
                ],
              ),
    );
  }

  Future<void> _openZ(_Snapshot snapshot) {
    return showZReportDialog(
      context,
      report: snapshot.report,
      day: snapshot.range.start,
    );
  }

  Widget _buildBody(
    BuildContext context,
    BoxConstraints c, {
    required DateTime now,
    required ReportRange range,
    required bool stale,
    required ReportNames names,
  }) {
    final phone = c.maxWidth < AppConstants.phoneBreakpoint;
    final pad = phone ? 16.0 : AppConstants.screenPadding;
    final contentWidth = math.min(c.maxWidth - pad * 2, 1280.0);
    final wide = contentWidth >= 900;
    const gap = SizedBox(height: AppConstants.sectionGap);

    final children = <Widget>[
      PeriodToolbar(
        range: range,
        now: now,
        compact: contentWidth < 780,
        onPeriodChanged: _setPeriod,
        onShift: _shift,
        onPickDate: _pickDate,
        onToday: _goToday,
      ),
      gap,
      if (_error != null) ...[
        _ErrorBanner(
          message:
              isPermissionDenied(_error!)
                  ? 'Bu şubenin üyesi değilsiniz ya da şube silinmiş.'
                  : userMessage(_error!),
          onRetry: () => _subscribe(force: true),
          // Şube yetkisi yok: kayıtlı seçimi sil, işletme seçimine dön
          // (aksi halde her açılışta aynı yetkisiz şube geri yüklenir).
          onChangeTenant:
              isPermissionDenied(_error!)
                  ? () async {
                    await TenantSelectionStore.clear();
                    if (context.mounted) context.go(AppRouter.tenantSelect);
                  }
                  : null,
        ),
        gap,
      ],
    ];

    final cur = _current;
    if (cur == null) {
      if (_error == null) children.add(const _FirstLoad());
    } else {
      children.add(
        AnimatedOpacity(
          opacity: stale ? 0.45 : 1,
          duration: const Duration(milliseconds: 180),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: _sections(
              cur,
              now: now,
              showLive: range.isInProgress(now),
              wide: wide,
              names: names,
            ),
          ),
        ),
      );
    }

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(pad, pad, pad, pad + 24),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1280),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      ),
    );
  }

  List<Widget> _sections(
    _Snapshot cur, {
    required DateTime now,
    required bool showLive,
    required bool wide,
    required ReportNames names,
  }) {
    final report = cur.report;
    final r = cur.range;
    const gap = SizedBox(height: AppConstants.sectionGap);
    const hGap = SizedBox(width: AppConstants.sectionGap);

    final comparable = _comparableFor(cur, now);
    final previousFull =
        (_previous != null && _previous!.range == r.previous)
            ? _previous!.report
            : null;
    final comparing = comparable == null && !_previousFailed;

    final hero = RevenueHero(
      report: report,
      rangeTitle: r.title,
      comparable: comparable,
      comparing: comparing,
      comparisonLabel: r.comparisonLabel(partial: r.isInProgress(now)),
      compact: !wide,
    );
    final kpis = KpiGrid(report: report, comparable: comparable);

    // Mutabakat kartı: kayıt düzeltmesi VEYA (kayıtları tutarlı) fiyat
    // değişikliği notu varsa. Dağılım kartındaki "eşitlendi" uyarısı yalnızca
    // kayıt düzeltmesi içindir (fiyat değişikliği nakit/kartı değiştirmez).
    final issues =
        report.hasIssues || report.hasPriceChangedOnly
            ? KeyedSubtree(
              key: _issuesKey,
              child: ReconciliationCard(
                report: report,
                multiDay: r.period != ReportPeriod.daily,
                tableName:
                    (id, isPackage) =>
                        names.tableName(id, isPackage: isPackage),
              ),
            )
            : null;

    final out = <Widget>[];

    // 2. Kahraman + KPI (+ Şu an)
    if (wide && showLive) {
      out.add(
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(flex: 3, child: hero),
              hGap,
              const Expanded(flex: 2, child: LiveNowCard()),
            ],
          ),
        ),
      );
    } else {
      out.add(hero);
    }
    out
      ..add(gap)
      ..add(kpis);
    if (showLive && !wide) {
      out
        ..add(gap)
        ..add(const LiveNowCard());
    }

    if (report.orderCount == 0) {
      out
        ..add(gap)
        ..add(
          DecoratedBox(
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: AppColors.outlineSoft),
            ),
            child: ReportEmpty(
              message:
                  showLive
                      ? 'Bu dönemde henüz kapanan adisyon yok.'
                      : 'Bu dönemde kapanan adisyon yok.',
              icon: Icons.receipt_long_outlined,
            ),
          ),
        );
      return out;
    }

    final distribution = DistributionCard(
      report: report,
      onShowIssues: report.hasIssues ? _scrollToIssues : null,
    );
    final trend = TrendCard(
      report: report,
      range: r,
      previous: previousFull,
      compact: !wide,
      inProgress: r.isInProgress(now),
    );
    final heat =
        r.period == ReportPeriod.daily
            ? null
            : HeatmapCard(report: report, range: r);
    final products = ProductsCard(report: report);
    final categories = CategoryCard(
      report: report,
      categories: _categoriesFor(report, names),
    );
    final tables = TablesCard(report: report, names: names);

    Widget stack(List<Widget> cards) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < cards.length; i++) ...[if (i > 0) gap, cards[i]],
      ],
    );

    if (wide) {
      // İki bağımsız sütun (masonry): kartlar satır satır eşlenmez, her sütun
      // kendi içinde alt alta dizilir → farklı yükseklikteki kartlar arasında
      // büyük boşluk kalmaz. Dağılım, tipik veriyle (10 ürün, 8+ masa,
      // 3–5 kategori) iki sütunu yaklaşık eşit boyda tutacak şekilde seçildi:
      //  - Günlük:          sol trend + ürünler | sağ dağılım + kategori + masa
      //  - Haftalık/aylık:  sol trend + yoğun saatler + masa
      //                     | sağ dağılım + ürünler + kategori
      final List<Widget> left;
      final List<Widget> right;
      if (heat != null) {
        left = [trend, heat, tables];
        right = [distribution, products, categories];
      } else {
        left = [trend, products];
        right = [distribution, categories, tables];
      }
      out
        ..add(gap)
        ..add(
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: 3, child: stack(left)),
              hGap,
              Expanded(flex: 2, child: stack(right)),
            ],
          ),
        );
    } else {
      // Telefon sırası: dağılım, trend, yoğun saatler, ürünler, kategori, masa.
      out
        ..add(gap)
        ..add(distribution)
        ..add(gap)
        ..add(trend);
      if (heat != null) {
        out
          ..add(gap)
          ..add(heat);
      }
      out
        ..add(gap)
        ..add(products)
        ..add(gap)
        ..add(categories)
        ..add(gap)
        ..add(tables);
    }

    if (issues != null) {
      out
        ..add(gap)
        ..add(issues);
    }
    return out;
  }
}

class _FirstLoad extends StatelessWidget {
  const _FirstLoad();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: 48),
      child: Column(
        children: [
          SizedBox(
            width: 28,
            height: 28,
            child: CircularProgressIndicator(strokeWidth: 3),
          ),
          SizedBox(height: 12),
          Text(
            'Rapor yükleniyor…',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: AppColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({
    required this.message,
    required this.onRetry,
    this.onChangeTenant,
  });

  final String message;
  final VoidCallback onRetry;

  /// Şube yetkisi yoksa "İşletme seç" eylemi (null → gösterilmez).
  final VoidCallback? onChangeTenant;

  /// Bu genişliğin altında (ya da iki eylem varken) butonlar mesajın altına
  /// iner; aksi halde dar telefonlarda mesaj birkaç piksellik sütuna sıkışır
  /// veya satır taşar.
  static const double _inlineMinWidth = 520;

  @override
  Widget build(BuildContext context) {
    final buttonStyle = TextButton.styleFrom(
      foregroundColor: AppColors.onErrorContainer,
    );
    final actions = <Widget>[
      if (onChangeTenant != null)
        TextButton(
          onPressed: onChangeTenant,
          style: buttonStyle,
          child: const Text('İşletme seç'),
        ),
      TextButton(
        onPressed: onRetry,
        style: buttonStyle,
        child: const Text('Tekrar dene'),
      ),
    ];
    final messageRow = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(Icons.error_outline, color: AppColors.onErrorContainer),
        const SizedBox(width: 10),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              'Rapor yüklenemedi. $message',
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: AppColors.onErrorContainer,
              ),
            ),
          ),
        ),
      ],
    );

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
      decoration: BoxDecoration(
        color: AppColors.errorContainer,
        borderRadius: BorderRadius.circular(14),
      ),
      child: LayoutBuilder(
        builder: (context, c) {
          final stacked = actions.length > 1 || c.maxWidth < _inlineMinWidth;
          if (!stacked) {
            return Row(children: [Expanded(child: messageRow), ...actions]);
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: messageRow,
              ),
              const SizedBox(height: 4),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 4,
                children: actions,
              ),
            ],
          );
        },
      ),
    );
  }
}
