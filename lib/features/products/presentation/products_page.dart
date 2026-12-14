import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants.dart';
import '../../../core/errors/user_message.dart';
import '../../../core/format/money.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/responsive/responsive.dart';
import '../../../core/shell/app_shell.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/models/category_model.dart';
import '../../../data/models/order_model.dart';
import '../../../data/models/product_model.dart';
import '../../../data/models/table_model.dart';
import '../../../data/repositories/product_repository.dart';
import '../../../data/repositories/seed_repository.dart';

/// Ürün, kategori ve masa yönetimi (web yönetim paneli; çoğunlukla
/// telefondan, bazen masaüstü / tabletten kullanılır).
///
/// - Telefon (< 760): arama + kategori çipleri + ürün listesi, "Ürün ekle" FAB.
/// - Tablet / masaüstü: solda kategori listesi, sağda ürün tablosu.
///
/// Tüm yazmalar repository üzerinden yapılır; hatalar `userMessage` ile
/// Türkçe gösterilir; tutarlar `formatTL` ile yazılır.
class ProductsPage extends ConsumerStatefulWidget {
  const ProductsPage({super.key});

  @override
  ConsumerState<ProductsPage> createState() => _ProductsPageState();
}

class _ProductsPageState extends ConsumerState<ProductsPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController = TabController(
    length: 3,
    vsync: this,
  );

  /// Hızlı kurulum sürerken butonlar pasif (çift tıklama koruması).
  bool _seeding = false;

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tenantId = ref.watch(tenantIdProvider);
    final isPhone = screenClassOf(context).isPhone;

    final productsAsync = ref.watch(productsStreamProvider);
    final categoriesAsync = ref.watch(categoriesStreamProvider);
    final tablesAsync = ref.watch(tablesStreamProvider);

    // Yalnızca SEÇİLİ şubenin listeleri. Şube değişiminden sonra yeni
    // şubenin ilk verisi gelene kadar (ya da yeni stream hata verip eski
    // liste asılı kaldıysa) null → sekmede yükleniyor / hata; önceki şubenin
    // masaları / ürünleri gösterilmez, silme/ekleme onlara göre yapılmaz.
    final products = tenantScoped(productsAsync, tenantId);
    final categories = tenantScoped(categoriesAsync, tenantId);
    final tables = tenantScoped(tablesAsync, tenantId);

    // Hızlı kurulum yalnızca bu şubenin listesi gerçekten gelmiş ve boşsa
    // gösterilir; yüklenirken yanlışlıkla görünüp tıklanmasın.
    final canQuickSetup =
        tenantId != null &&
        products != null &&
        categories != null &&
        !productsAsync.isLoading &&
        products.isEmpty;

    return AppShell(
      section: AppSection.products,
      title: 'Ürün Yönetimi',
      actions: [
        if (canQuickSetup)
          isPhone
              ? IconButton(
                tooltip: 'Hızlı kurulum',
                onPressed: _seeding ? null : () => _seedMenu(tenantId),
                icon: const Icon(Icons.auto_awesome),
              )
              : Padding(
                padding: const EdgeInsets.only(left: 8),
                child: OutlinedButton.icon(
                  onPressed: _seeding ? null : () => _seedMenu(tenantId),
                  icon: const Icon(Icons.auto_awesome),
                  label: const Text('Hızlı kurulum'),
                ),
              ),
      ],
      child:
          tenantId == null
              ? const SizedBox.shrink()
              : Column(
                children: [
                  _SectionTabs(
                    controller: _tabController,
                    compact: isPhone,
                    productCount: products?.length,
                    categoryCount: categories?.length,
                    tableCount: tables?.length,
                  ),
                  Expanded(
                    child: TabBarView(
                      controller: _tabController,
                      children: [
                        _AsyncGate(
                          values: [productsAsync, categoriesAsync],
                          scoped: [products, categories],
                          onRetry: _retryCatalog,
                          builder:
                              () => _ProductsTab(
                                tenantId: tenantId,
                                products: products!,
                                categories: categories!,
                              ),
                        ),
                        _AsyncGate(
                          values: [categoriesAsync, productsAsync],
                          scoped: [categories, products],
                          onRetry: _retryCatalog,
                          builder:
                              () => _CategoriesTab(
                                tenantId: tenantId,
                                categories: categories!,
                                products: products!,
                                seeding: _seeding,
                                onSeedMenu: () => _seedMenu(tenantId),
                              ),
                        ),
                        _AsyncGate(
                          values: [tablesAsync],
                          scoped: [tables],
                          onRetry: () => ref.invalidate(tablesStreamProvider),
                          builder:
                              () => _TablesTab(
                                tenantId: tenantId,
                                tables: tables!,
                                seeding: _seeding,
                                onSeedTables: () => _seedTables(tenantId),
                              ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
    );
  }

  void _retryCatalog() {
    ref.invalidate(productsStreamProvider);
    ref.invalidate(categoriesStreamProvider);
  }

  Future<void> _seedMenu(String tenantId) async {
    if (_seeding) return;
    final ok = await _confirm(
      context,
      title: 'Hızlı kurulum',
      message:
          'Hazır tantunici menüsü '
          '(${SeedRepository.defaultCategories.length} kategori, '
          '${SeedRepository.defaultProducts.length} ürün) eklenecek. '
          'Aynı isimde mevcut ürünler atlanır.\n\nDevam edilsin mi?',
      confirmLabel: 'Menüyü yükle',
    );
    if (!ok || !mounted) return;
    final repo = ref.read(seedRepositoryProvider);
    setState(() => _seeding = true);
    try {
      final r = await repo.seedDefaultMenu(tenantId);
      if (!mounted) return;
      _toast(
        context,
        r.categories == 0 && r.products == 0
            ? 'Menüdeki ürünlerin hepsi zaten var; yeni kayıt eklenmedi.'
            : '${r.categories} kategori, ${r.products} ürün eklendi.',
      );
    } catch (e) {
      if (mounted) _toast(context, userMessage(e));
    } finally {
      if (mounted) setState(() => _seeding = false);
    }
  }

  Future<void> _seedTables(String tenantId) async {
    if (_seeding) return;
    final repo = ref.read(seedRepositoryProvider);
    setState(() => _seeding = true);
    try {
      final added = await repo.seedDefaultTables(tenantId);
      if (!mounted) return;
      _toast(
        context,
        added == 0
            ? 'Sunucuda zaten masa var; yeni masa eklenmedi.'
            : '$added masa oluşturuldu.',
      );
    } catch (e) {
      if (mounted) _toast(context, userMessage(e));
    } finally {
      if (mounted) setState(() => _seeding = false);
    }
  }
}

// =====================================================================
// SEKMELER + YÜKLENİYOR / HATA KAPISI
// =====================================================================

class _SectionTabs extends StatelessWidget {
  const _SectionTabs({
    required this.controller,
    required this.compact,
    required this.productCount,
    required this.categoryCount,
    required this.tableCount,
  });

  final TabController controller;

  /// Telefon: üç sekme ekrana sığsın diye eşit genişlik, sayı rozeti yok
  /// (sayılar kategori çiplerinde zaten görünüyor).
  final bool compact;

  /// null: seçili şubenin listesi henüz yok (yükleniyor / hata) → rozet
  /// gösterilmez (önceki şubenin sayısı görünmesin).
  final int? productCount;
  final int? categoryCount;
  final int? tableCount;

  @override
  Widget build(BuildContext context) {
    Tab tab(String label, int? count) => Tab(
      height: AppConstants.minTouchTarget,
      child:
          compact || count == null
              ? Text(label, maxLines: 1, overflow: TextOverflow.ellipsis)
              : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(label),
                  const SizedBox(width: 8),
                  _CountPill(count: count),
                ],
              ),
    );

    return DecoratedBox(
      decoration: const BoxDecoration(
        color: AppColors.surface,
        border: Border(bottom: BorderSide(color: AppColors.outlineSoft)),
      ),
      child: TabBar(
        controller: controller,
        isScrollable: !compact,
        tabAlignment: compact ? TabAlignment.fill : TabAlignment.start,
        padding: EdgeInsets.symmetric(horizontal: compact ? 4 : 8),
        labelPadding: EdgeInsets.symmetric(horizontal: compact ? 6 : 16),
        labelColor: AppColors.textPrimary,
        unselectedLabelColor: AppColors.textSecondary,
        indicatorColor: AppColors.primary,
        indicatorWeight: 3,
        indicatorSize: TabBarIndicatorSize.tab,
        dividerColor: AppColors.transparent,
        labelStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
        unselectedLabelStyle: const TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w600,
        ),
        tabs: [
          tab('Ürünler', productCount),
          tab('Kategoriler', categoryCount),
          tab('Masalar', tableCount),
        ],
      ),
    );
  }
}

/// Seçili şubenin verisi gelene kadar spinner; o veri gelmeden hata olursa
/// (ilk yüklemede ya da şube değişiminden sonra yeni stream hata verip eski
/// şubenin listesi asılı kaldıysa) tam ekran hata + "Tekrar dene"; veri
/// varken bağlantı koparsa üstte uyarı bandı.
///
/// [builder] YALNIZCA [scoped] listelerinin hepsi null değilken çağrılır.
class _AsyncGate extends StatelessWidget {
  const _AsyncGate({
    required this.values,
    required this.scoped,
    required this.onRetry,
    required this.builder,
  }) : assert(values.length == scoped.length);

  final List<AsyncValue<Object?>> values;

  /// [values] ile aynı sırada, [tenantScoped] sonucu: null ise seçili
  /// şubenin listesi henüz yok.
  final List<Object?> scoped;
  final VoidCallback onRetry;
  final Widget Function() builder;

  @override
  Widget build(BuildContext context) {
    if (scoped.any((s) => s == null)) {
      // Sıra önemli: hata, spinner'dan önce kontrol edilir; aksi halde yeni
      // şubenin stream'i hata verdiğinde (eski liste asılıyken) ekran
      // "Tekrar dene" olmadan sonsuz spinner'da kalırdı. Yeniden deneme /
      // şube değişimi sürerken (isLoading) spinner gösterilir.
      for (var i = 0; i < values.length; i++) {
        final v = values[i];
        if (scoped[i] == null && v.hasError && !v.isLoading) {
          return _ErrorView(message: userMessage(v.error!), onRetry: onRetry);
        }
      }
      return const Center(child: CircularProgressIndicator());
    }
    final child = builder();
    if (!values.any((v) => v.hasError)) return child;
    return Column(
      children: [_StaleBanner(onRetry: onRetry), Expanded(child: child)],
    );
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.cloud_off_outlined,
              size: 48,
              color: AppColors.textMuted,
            ),
            const SizedBox(height: 12),
            Text('Liste yüklenemedi', style: theme.textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh),
              label: const Text('Tekrar dene'),
            ),
          ],
        ),
      ),
    );
  }
}

class _StaleBanner extends StatelessWidget {
  const _StaleBanner({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.warningContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
        child: Row(
          children: [
            const Icon(
              Icons.wifi_off_rounded,
              color: AppColors.onWarningContainer,
              size: 20,
            ),
            const SizedBox(width: 10),
            const Expanded(
              child: Text(
                'Canlı bağlantıda sorun var; liste güncel olmayabilir.',
                style: TextStyle(
                  color: AppColors.onWarningContainer,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            TextButton(onPressed: onRetry, child: const Text('Yenile')),
          ],
        ),
      ),
    );
  }
}

// =====================================================================
// ÜRÜNLER
// =====================================================================

/// "Kategorisiz" filtresi (kategorisi silinmiş / bulunamayan ürünler).
const String _orphanFilter = '__kategorisiz__';

class _FilterItem {
  const _FilterItem({
    required this.id,
    required this.label,
    required this.count,
    this.warning = false,
  });

  final String? id;
  final String label;
  final int count;
  final bool warning;
}

class _ProductsTab extends ConsumerStatefulWidget {
  const _ProductsTab({
    required this.tenantId,
    required this.products,
    required this.categories,
  });

  final String tenantId;
  final List<ProductModel> products;
  final List<CategoryModel> categories;

  @override
  ConsumerState<_ProductsTab> createState() => _ProductsTabState();
}

class _ProductsTabState extends ConsumerState<_ProductsTab> {
  final _searchCtrl = TextEditingController();
  String _query = '';

  /// null = tüm ürünler; [_orphanFilter] = kategorisiz; aksi halde kategori id.
  String? _filter;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final categories = widget.categories;
    final products = widget.products;
    final screen = screenClassOf(context);

    final catIndex = <String, int>{
      for (var i = 0; i < categories.length; i++) categories[i].id: i,
    };
    final catName = <String, String>{for (final c in categories) c.id: c.name};

    final counts = <String, int>{};
    var orphanCount = 0;
    for (final p in products) {
      if (catIndex.containsKey(p.categoryId)) {
        counts.update(p.categoryId, (v) => v + 1, ifAbsent: () => 1);
      } else {
        orphanCount++;
      }
    }

    // Seçili filtre artık geçerli değilse (kategori silindi vb.) "Tümü".
    var filter = _filter;
    if (filter == _orphanFilter && orphanCount == 0) filter = null;
    if (filter != null &&
        filter != _orphanFilter &&
        !catIndex.containsKey(filter)) {
      filter = null;
    }

    final q = _fold(_query.trim());
    const last = 1 << 30;
    final visible =
        products.where((p) {
            final isOrphan = !catIndex.containsKey(p.categoryId);
            if (filter == _orphanFilter && !isOrphan) return false;
            if (filter != null &&
                filter != _orphanFilter &&
                p.categoryId != filter) {
              return false;
            }
            return q.isEmpty || _fold(p.name).contains(q);
          }).toList()
          ..sort((a, b) {
            final ca = catIndex[a.categoryId] ?? last;
            final cb = catIndex[b.categoryId] ?? last;
            if (ca != cb) return ca.compareTo(cb);
            return _fold(a.name).compareTo(_fold(b.name));
          });

    final filterItems = <_FilterItem>[
      _FilterItem(id: null, label: 'Tüm ürünler', count: products.length),
      for (final c in categories)
        _FilterItem(id: c.id, label: c.name, count: counts[c.id] ?? 0),
      if (orphanCount > 0)
        _FilterItem(
          id: _orphanFilter,
          label: 'Kategorisiz',
          count: orphanCount,
          warning: true,
        ),
    ];

    final String emptyMessage;
    if (products.isEmpty) {
      emptyMessage =
          categories.isEmpty
              ? 'Henüz ürün yok. Önce "Kategoriler" sekmesinden kategori ekleyin '
                  'ya da "Hızlı kurulum" ile hazır menüyü yükleyin.'
              : 'Henüz ürün yok. "Ürün ekle" ile başlayın.';
    } else if (q.isNotEmpty) {
      emptyMessage = 'Aramanızla eşleşen ürün yok.';
    } else {
      emptyMessage = 'Bu kategoride ürün yok.';
    }

    final realFilter =
        (filter != null && filter != _orphanFilter) ? filter : null;

    void addProduct() => _openProductForm(
      context,
      tenantId: widget.tenantId,
      categories: categories,
      initialCategoryId: realFilter,
    );
    void editProduct(ProductModel p) => _openProductForm(
      context,
      tenantId: widget.tenantId,
      categories: categories,
      product: p,
    );
    void deleteProduct(ProductModel p) =>
        _deleteProduct(context, ref, widget.tenantId, p);

    final search = _SearchField(
      controller: _searchCtrl,
      hint: 'Ürün ara',
      onChanged: (v) => setState(() => _query = v),
    );

    if (screen.isPhone) {
      return Stack(
        children: [
          Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: search,
              ),
              SizedBox(
                height: 60,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  itemCount: filterItems.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 8),
                  itemBuilder: (_, i) {
                    final f = filterItems[i];
                    return Center(
                      child: _FilterChip(
                        item: f,
                        selected: f.id == filter,
                        onTap: () => setState(() => _filter = f.id),
                      ),
                    );
                  },
                ),
              ),
              Expanded(
                child:
                    visible.isEmpty
                        ? _EmptyHint(
                          icon: Icons.restaurant_menu,
                          message: emptyMessage,
                        )
                        : ListView.separated(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 104),
                          itemCount: visible.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 8),
                          itemBuilder: (_, i) {
                            final p = visible[i];
                            return _ProductTile(
                              product: p,
                              categoryName: catName[p.categoryId],
                              showCategory: filter == null,
                              onEdit: () => editProduct(p),
                              onDelete: () => deleteProduct(p),
                            );
                          },
                        ),
              ),
            ],
          ),
          Positioned(
            right: 16,
            bottom: 16,
            child: SafeArea(
              child: FloatingActionButton.extended(
                onPressed: addProduct,
                backgroundColor: AppColors.primary,
                foregroundColor: AppColors.white,
                icon: const Icon(Icons.add),
                label: const Text(
                  'Ürün ekle',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                ),
              ),
            ),
          ),
        ],
      );
    }

    final selectedLabel =
        filterItems
            .where((f) => f.id == filter)
            .map((f) => f.label)
            .firstOrNull ??
        'Tüm ürünler';

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: screen.isTabletPortrait ? 220 : 264,
          child: _CategorySidebar(
            items: filterItems,
            selected: filter,
            onSelect: (id) => setState(() => _filter = id),
            onAddCategory:
                () => _addCategory(context, ref, widget.tenantId, categories),
          ),
        ),
        const VerticalDivider(
          width: 1,
          thickness: 1,
          color: AppColors.outlineSoft,
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 440),
                          child: search,
                        ),
                      ),
                    ),
                    const SizedBox(width: 16),
                    FilledButton.icon(
                      onPressed: addProduct,
                      icon: const Icon(Icons.add),
                      label: const Text('Ürün ekle'),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: selectedLabel,
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          color: AppColors.textPrimary,
                        ),
                      ),
                      TextSpan(text: '  ·  ${visible.length} ürün'),
                    ],
                  ),
                  style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 10),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      // Dar panelde (dikey tablet) tablo sütunları sıkışır;
                      // telefon satırları kullanılır.
                      if (constraints.maxWidth >= 560) {
                        return _ProductTable(
                          rows: visible,
                          categoryName: catName,
                          emptyMessage: emptyMessage,
                          onEdit: editProduct,
                          onDelete: deleteProduct,
                        );
                      }
                      if (visible.isEmpty) {
                        return _EmptyHint(
                          icon: Icons.restaurant_menu,
                          message: emptyMessage,
                        );
                      }
                      return ListView.separated(
                        itemCount: visible.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (_, i) {
                          final p = visible[i];
                          return _ProductTile(
                            product: p,
                            categoryName: catName[p.categoryId],
                            showCategory: filter == null,
                            onEdit: () => editProduct(p),
                            onDelete: () => deleteProduct(p),
                          );
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.item,
    required this.selected,
    required this.onTap,
  });

  final _FilterItem item;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final fg =
        selected
            ? AppColors.onDark
            : item.warning
            ? AppColors.warning
            : AppColors.textPrimary;
    return ChoiceChip(
      label: Text('${item.label} (${item.count})'),
      selected: selected,
      showCheckmark: false,
      onSelected: (_) => onTap(),
      selectedColor: AppColors.brandBlack,
      backgroundColor: AppColors.surface,
      side: BorderSide(
        color: selected ? AppColors.brandBlack : AppColors.outline,
      ),
      labelStyle: TextStyle(
        color: fg,
        fontSize: 15,
        fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
      ),
    );
  }
}

class _CategorySidebar extends StatelessWidget {
  const _CategorySidebar({
    required this.items,
    required this.selected,
    required this.onSelect,
    required this.onAddCategory,
  });

  final List<_FilterItem> items;
  final String? selected;
  final ValueChanged<String?> onSelect;
  final VoidCallback onAddCategory;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: AppColors.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(22, 20, 20, 10),
            child: Text(
              'KATEGORİLER',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.8,
                color: AppColors.textMuted,
              ),
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                for (final item in items)
                  _SideItem(
                    item: item,
                    selected: item.id == selected,
                    onTap: () => onSelect(item.id),
                  ),
              ],
            ),
          ),
          const Divider(height: 1, color: AppColors.outlineSoft),
          Padding(
            padding: const EdgeInsets.all(12),
            child: TextButton.icon(
              onPressed: onAddCategory,
              style: TextButton.styleFrom(alignment: Alignment.centerLeft),
              icon: const Icon(Icons.add),
              label: const Text('Kategori ekle'),
            ),
          ),
        ],
      ),
    );
  }
}

class _SideItem extends StatelessWidget {
  const _SideItem({
    required this.item,
    required this.selected,
    required this.onTap,
  });

  final _FilterItem item;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final fg =
        selected
            ? AppColors.onDark
            : item.warning
            ? AppColors.warning
            : AppColors.textPrimary;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Material(
        color: selected ? AppColors.brandBlack : AppColors.transparent,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: AppConstants.minTouchTarget - 4,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      item.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: fg,
                        fontSize: 16,
                        fontWeight:
                            selected ? FontWeight.w800 : FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  _CountPill(count: item.count, onDark: selected),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Telefon: ürün satırı (ad, kategori, fiyat, "⋮" menüsü).
class _ProductTile extends StatelessWidget {
  const _ProductTile({
    required this.product,
    required this.categoryName,
    required this.showCategory,
    required this.onEdit,
    required this.onDelete,
  });

  final ProductModel product;
  final String? categoryName;
  final bool showCategory;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isOrphan = categoryName == null;
    return Material(
      color: AppColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: AppColors.outlineSoft),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onEdit,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 64),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 0, 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        product.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontSize: 16,
                        ),
                      ),
                      if (isOrphan)
                        const Text(
                          'Kategorisiz · kategori seçmek için dokunun',
                          style: TextStyle(
                            color: AppColors.warning,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        )
                      else if (showCategory)
                        Text(
                          categoryName!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: AppColors.textSecondary,
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  formatTL(product.price),
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                    color: AppColors.primaryText,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
                _RowMenu(
                  editLabel: 'Düzenle',
                  onEdit: onEdit,
                  onDelete: onDelete,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Tablet / masaüstü: siyah başlıklı ürün tablosu.
class _ProductTable extends StatelessWidget {
  const _ProductTable({
    required this.rows,
    required this.categoryName,
    required this.emptyMessage,
    required this.onEdit,
    required this.onDelete,
  });

  final List<ProductModel> rows;
  final Map<String, String> categoryName;
  final String emptyMessage;
  final ValueChanged<ProductModel> onEdit;
  final ValueChanged<ProductModel> onDelete;

  static const double _priceWidth = 128;
  static const double _actionsWidth = 124;

  @override
  Widget build(BuildContext context) {
    const headerStyle = TextStyle(
      color: AppColors.onDarkMuted,
      fontSize: 12.5,
      fontWeight: FontWeight.w800,
      letterSpacing: 0.8,
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.outlineSoft),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: Column(
          children: [
            Container(
              height: 48,
              color: AppColors.ink,
              padding: const EdgeInsets.only(left: 20, right: 8),
              child: const Row(
                children: [
                  Expanded(flex: 5, child: Text('ÜRÜN', style: headerStyle)),
                  Expanded(
                    flex: 3,
                    child: Text('KATEGORİ', style: headerStyle),
                  ),
                  SizedBox(
                    width: _priceWidth,
                    child: Text(
                      'FİYAT',
                      textAlign: TextAlign.right,
                      style: headerStyle,
                    ),
                  ),
                  SizedBox(width: _actionsWidth),
                ],
              ),
            ),
            Expanded(
              child:
                  rows.isEmpty
                      ? _EmptyHint(
                        icon: Icons.restaurant_menu,
                        message: emptyMessage,
                      )
                      : ListView.builder(
                        itemCount: rows.length,
                        itemBuilder: (context, i) {
                          final p = rows[i];
                          return _ProductRow(
                            product: p,
                            categoryName: categoryName[p.categoryId],
                            priceWidth: _priceWidth,
                            actionsWidth: _actionsWidth,
                            onEdit: () => onEdit(p),
                            onDelete: () => onDelete(p),
                          );
                        },
                      ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ProductRow extends StatelessWidget {
  const _ProductRow({
    required this.product,
    required this.categoryName,
    required this.priceWidth,
    required this.actionsWidth,
    required this.onEdit,
    required this.onDelete,
  });

  final ProductModel product;
  final String? categoryName;
  final double priceWidth;
  final double actionsWidth;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.surface,
      child: InkWell(
        onTap: onEdit,
        child: Container(
          constraints: const BoxConstraints(minHeight: 64),
          padding: const EdgeInsets.only(left: 20, right: 8),
          decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: AppColors.outlineSoft)),
          ),
          child: Row(
            children: [
              Expanded(
                flex: 5,
                child: Text(
                  product.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
              Expanded(
                flex: 3,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child:
                      categoryName == null
                          ? const _Pill(
                            text: 'Kategorisiz',
                            background: AppColors.warningContainer,
                            foreground: AppColors.onWarningContainer,
                          )
                          : Text(
                            categoryName!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 15,
                              color: AppColors.textSecondary,
                            ),
                          ),
                ),
              ),
              SizedBox(
                width: priceWidth,
                child: Text(
                  formatTL(product.price),
                  textAlign: TextAlign.right,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: AppColors.textPrimary,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              SizedBox(
                width: actionsWidth,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    IconButton(
                      tooltip: 'Düzenle',
                      color: AppColors.textSecondary,
                      icon: const Icon(Icons.edit_outlined),
                      onPressed: onEdit,
                    ),
                    IconButton(
                      tooltip: 'Sil',
                      color: AppColors.error,
                      icon: const Icon(Icons.delete_outline),
                      onPressed: onDelete,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// =====================================================================
// KATEGORİLER
// =====================================================================

class _CategoriesTab extends ConsumerWidget {
  const _CategoriesTab({
    required this.tenantId,
    required this.categories,
    required this.products,
    required this.seeding,
    required this.onSeedMenu,
  });

  final String tenantId;
  final List<CategoryModel> categories;
  final List<ProductModel> products;
  final bool seeding;
  final VoidCallback onSeedMenu;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final compact = screenClassOf(context).isPhone;
    final counts = <String, int>{};
    for (final p in products) {
      counts.update(p.categoryId, (v) => v + 1, ifAbsent: () => 1);
    }

    return _CenteredList(
      children: [
        _SectionHeader(
          title: 'Kategoriler',
          subtitle:
              'Tablet adisyon ekranındaki sekmeler bu sırayla görünür. '
              'İçinde ürün olan kategori silinemez.',
          actions: [
            FilledButton.icon(
              onPressed: () => _addCategory(context, ref, tenantId, categories),
              icon: const Icon(Icons.add),
              label: const Text('Kategori ekle'),
            ),
            if (categories.isEmpty)
              OutlinedButton.icon(
                onPressed: seeding ? null : onSeedMenu,
                icon: const Icon(Icons.auto_awesome),
                label: const Text('Hazır menüyü yükle'),
              ),
          ],
        ),
        const SizedBox(height: 16),
        if (categories.isEmpty)
          const _EmptyHint(
            icon: Icons.folder_open_outlined,
            message:
                'Henüz kategori yok. "Kategori ekle" ile başlayın ya da '
                'hazır menüyü yükleyin.',
          )
        else
          for (final c in categories)
            _ManageRow(
              compact: compact,
              icon: Icons.folder_outlined,
              title: c.name,
              subtitle:
                  (counts[c.id] ?? 0) == 0
                      ? 'Ürün yok'
                      : '${counts[c.id]} ürün',
              onRename:
                  () => _renameCategory(context, ref, tenantId, c, categories),
              onDelete:
                  () => _deleteCategory(
                    context,
                    ref,
                    tenantId,
                    c,
                    categories,
                    products,
                  ),
            ),
      ],
    );
  }
}

// =====================================================================
// MASALAR
// =====================================================================

class _TablesTab extends ConsumerWidget {
  const _TablesTab({
    required this.tenantId,
    required this.tables,
    required this.seeding,
    required this.onSeedTables,
  });

  final String tenantId;
  final List<TableModel> tables;
  final bool seeding;
  final VoidCallback onSeedTables;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final compact = screenClassOf(context).isPhone;
    // Yalnızca seçili şubenin açık adisyonları (silme kontrolü ayrıca
    // sunucuda yapılır: TableRepository.deleteTable).
    final openOrders =
        tenantScoped(ref.watch(openOrdersStreamProvider), tenantId) ??
        const <OrderModel>[];
    const seedCount = SeedRepository.defaultTableCount;

    return _CenteredList(
      children: [
        _SectionHeader(
          title: 'Masalar',
          subtitle:
              'Tablet ana ekranında görünen masalar. '
              'Açık adisyonu olan masa silinemez.',
          actions: [
            FilledButton.icon(
              onPressed: () => _addTable(context, ref, tenantId, tables),
              icon: const Icon(Icons.add),
              label: const Text('Masa ekle'),
            ),
            OutlinedButton.icon(
              onPressed: () => _bulkAddTables(context, tenantId, tables),
              icon: const Icon(Icons.playlist_add),
              label: const Text('Toplu ekle'),
            ),
            if (tables.isEmpty)
              OutlinedButton.icon(
                onPressed: seeding ? null : onSeedTables,
                icon: const Icon(Icons.auto_awesome),
                label: const Text('$seedCount masa oluştur'),
              ),
          ],
        ),
        const SizedBox(height: 16),
        if (tables.isEmpty)
          const _EmptyHint(
            icon: Icons.table_restaurant_outlined,
            message:
                'Henüz masa yok. "Masa ekle" ya da '
                '"$seedCount masa oluştur" ile başlayın.',
          )
        else
          for (final t in tables)
            Builder(
              builder: (context) {
                final order = _activeOrderFor(openOrders, t.id);
                return _ManageRow(
                  compact: compact,
                  icon: Icons.table_restaurant_outlined,
                  title: t.name,
                  badge:
                      order == null
                          ? null
                          : _Pill(
                            text: 'Açık · ${formatKurus(order.totalKurus)}',
                            background: AppColors.primaryContainer,
                            foreground: AppColors.onPrimaryContainer,
                          ),
                  onRename:
                      () => _renameTable(context, ref, tenantId, t, tables),
                  onDelete:
                      () => _deleteTable(context, ref, tenantId, t, openOrders),
                );
              },
            ),
      ],
    );
  }
}

/// Masadaki kalemli ya da tahsilatlı açık adisyon (yoksa null).
OrderModel? _activeOrderFor(List<OrderModel> openOrders, String tableId) {
  final order = OrderModel.openOrderFor(
    openOrders,
    tableId: tableId,
    isPackage: false,
  );
  if (order == null) return null;
  if (order.items.isEmpty && order.payments.isEmpty) return null;
  return order;
}

// =====================================================================
// AKSİYONLAR
// =====================================================================

Future<void> _openProductForm(
  BuildContext context, {
  required String tenantId,
  required List<CategoryModel> categories,
  ProductModel? product,
  String? initialCategoryId,
}) async {
  if (product == null && categories.isEmpty) {
    _toast(context, 'Önce "Kategoriler" sekmesinden bir kategori ekleyin.');
    return;
  }
  final savedName = await showDialog<String>(
    context: context,
    builder:
        (_) => _ProductFormDialog(
          tenantId: tenantId,
          categories: categories,
          product: product,
          initialCategoryId: initialCategoryId,
        ),
  );
  if (savedName != null && product != null && context.mounted) {
    _toast(context, '"$savedName" güncellendi.');
  }
}

Future<void> _deleteProduct(
  BuildContext context,
  WidgetRef ref,
  String tenantId,
  ProductModel p,
) async {
  final repo = ref.read(productRepositoryProvider);
  final ok = await _confirm(
    context,
    title: 'Ürünü sil',
    message:
        '"${p.name}" menüden kaldırılsın mı?\n'
        'Açık adisyonlar ve geçmiş raporlar etkilenmez.',
    confirmLabel: 'Sil',
    destructive: true,
  );
  if (!ok || !context.mounted) return;
  try {
    await repo.deleteProduct(tenantId, p.id);
    if (context.mounted) _toast(context, '"${p.name}" silindi.');
  } catch (e) {
    if (context.mounted) _toast(context, userMessage(e));
  }
}

Future<void> _addCategory(
  BuildContext context,
  WidgetRef ref,
  String tenantId,
  List<CategoryModel> categories,
) async {
  final repo = ref.read(categoryRepositoryProvider);
  final names = {for (final c in categories) _fold(c.name.trim())};
  final nextSort = _nextSortOrder(categories.map((c) => c.sortOrder));
  final added = await showDialog<String>(
    context: context,
    builder:
        (_) => _TextPromptDialog(
          title: 'Yeni kategori',
          label: 'Kategori adı',
          hint: 'örn. Tatlılar',
          confirmLabel: 'Ekle',
          validate:
              (v) =>
                  names.contains(_fold(v))
                      ? 'Bu isimde bir kategori zaten var.'
                      : null,
          onSubmit:
              (v) => repo.addCategory(
                tenantId,
                CategoryModel(id: '', name: v, sortOrder: nextSort),
              ),
        ),
  );
  if (added != null && context.mounted) {
    _toast(context, '"$added" kategorisi eklendi.');
  }
}

Future<void> _renameCategory(
  BuildContext context,
  WidgetRef ref,
  String tenantId,
  CategoryModel c,
  List<CategoryModel> categories,
) async {
  final repo = ref.read(categoryRepositoryProvider);
  final others = {
    for (final x in categories)
      if (x.id != c.id) _fold(x.name.trim()),
  };
  await showDialog<String>(
    context: context,
    builder:
        (_) => _TextPromptDialog(
          title: 'Kategori adını değiştir',
          label: 'Kategori adı',
          initialText: c.name,
          confirmLabel: 'Kaydet',
          validate:
              (v) =>
                  others.contains(_fold(v))
                      ? 'Bu isimde bir kategori zaten var.'
                      : null,
          onSubmit: (v) async {
            if (v == c.name) return;
            await repo.renameCategory(tenantId, c.id, v);
          },
        ),
  );
}

Future<void> _deleteCategory(
  BuildContext context,
  WidgetRef ref,
  String tenantId,
  CategoryModel c,
  List<CategoryModel> categories,
  List<ProductModel> products,
) async {
  final repo = ref.read(categoryRepositoryProvider);
  final linked = products.where((p) => p.categoryId == c.id).length;
  if (linked > 0) {
    // İçinde ürün var: silme engellenir; istenirse ürünler taşınır.
    final msg = await showDialog<String>(
      context: context,
      builder:
          (_) => _CategoryBlockedDialog(
            tenantId: tenantId,
            category: c,
            productCount: linked,
            others: categories.where((x) => x.id != c.id).toList(),
          ),
    );
    if (msg != null && context.mounted) _toast(context, msg);
    return;
  }
  final ok = await _confirm(
    context,
    title: 'Kategoriyi sil',
    message: '"${c.name}" kategorisi silinsin mi?',
    confirmLabel: 'Sil',
    destructive: true,
  );
  if (!ok || !context.mounted) return;
  try {
    // Repository sunucudan tekrar sayar; bu cihazın listesi eskiyse engeller.
    await repo.deleteCategory(tenantId, c.id);
    if (context.mounted) _toast(context, '"${c.name}" silindi.');
  } catch (e) {
    if (context.mounted) _toast(context, userMessage(e));
  }
}

Future<void> _addTable(
  BuildContext context,
  WidgetRef ref,
  String tenantId,
  List<TableModel> tables,
) async {
  final repo = ref.read(tableRepositoryProvider);
  final names = {for (final t in tables) _fold(t.name.trim())};
  final nextSort = _nextSortOrder(tables.map((t) => t.sortOrder));
  final nextNo = _nextNumber(tables.map((t) => t.name), 'Masa');
  final added = await showDialog<String>(
    context: context,
    builder:
        (_) => _TextPromptDialog(
          title: 'Yeni masa',
          label: 'Masa adı',
          initialText: 'Masa $nextNo',
          confirmLabel: 'Ekle',
          validate:
              (v) =>
                  names.contains(_fold(v))
                      ? 'Bu isimde bir masa zaten var.'
                      : null,
          onSubmit:
              (v) => repo.addTable(
                tenantId,
                TableModel(id: '', name: v, sortOrder: nextSort),
              ),
        ),
  );
  if (added != null && context.mounted) _toast(context, '"$added" eklendi.');
}

Future<void> _bulkAddTables(
  BuildContext context,
  String tenantId,
  List<TableModel> tables,
) async {
  final count = await showDialog<int>(
    context: context,
    builder: (_) => _BulkTablesDialog(tenantId: tenantId, tables: tables),
  );
  if (count != null && context.mounted) _toast(context, '$count masa eklendi.');
}

Future<void> _renameTable(
  BuildContext context,
  WidgetRef ref,
  String tenantId,
  TableModel t,
  List<TableModel> tables,
) async {
  final repo = ref.read(tableRepositoryProvider);
  final others = {
    for (final x in tables)
      if (x.id != t.id) _fold(x.name.trim()),
  };
  await showDialog<String>(
    context: context,
    builder:
        (_) => _TextPromptDialog(
          title: 'Masayı yeniden adlandır',
          label: 'Masa adı',
          initialText: t.name,
          confirmLabel: 'Kaydet',
          validate:
              (v) =>
                  others.contains(_fold(v))
                      ? 'Bu isimde bir masa zaten var.'
                      : null,
          onSubmit: (v) async {
            if (v == t.name) return;
            await repo.renameTable(tenantId, t.id, v);
          },
        ),
  );
}

Future<void> _deleteTable(
  BuildContext context,
  WidgetRef ref,
  String tenantId,
  TableModel t,
  List<OrderModel> openOrders,
) async {
  final repo = ref.read(tableRepositoryProvider);
  final order = _activeOrderFor(openOrders, t.id);
  if (order != null) {
    final paid =
        order.paidKurus > 0
            ? ', ${formatKurus(order.paidKurus)} tahsil edildi'
            : '';
    await _info(
      context,
      title: 'Masa silinemez',
      message:
          '"${t.name}" masasında açık adisyon var '
          '(${formatKurus(order.totalKurus)}$paid).\n\n'
          'Önce tablette hesabı kapatın, sonra masayı silin.',
    );
    return;
  }
  final ok = await _confirm(
    context,
    title: 'Masayı sil',
    message: '"${t.name}" silinsin mi? Tablet ana ekranından kaldırılır.',
    confirmLabel: 'Sil',
    destructive: true,
  );
  if (!ok || !context.mounted) return;
  try {
    // Repository açık adisyonu SUNUCUDAN tekrar kontrol eder.
    await repo.deleteTable(tenantId, t.id);
    if (context.mounted) _toast(context, '"${t.name}" silindi.');
  } catch (e) {
    if (context.mounted) _toast(context, userMessage(e));
  }
}

// =====================================================================
// DİYALOGLAR
// =====================================================================

/// Ürün ekleme ("Ekle ve devam et") ve düzenleme formu.
///
/// - Çift gönderim (Enter + tık, çift tık) `_submitting` ile engellenir.
/// - Fiyat Türkçe biçimde gösterilir ("12,50") ve `parseTL` ile okunur.
/// - Düzenlemede yalnızca değişen alanlar yazılır; fiyat alanına
///   dokunulmadıysa kayıtlı fiyat aynen korunur.
class _ProductFormDialog extends ConsumerStatefulWidget {
  const _ProductFormDialog({
    required this.tenantId,
    required this.categories,
    this.product,
    this.initialCategoryId,
  });

  final String tenantId;
  final List<CategoryModel> categories;
  final ProductModel? product;
  final String? initialCategoryId;

  @override
  ConsumerState<_ProductFormDialog> createState() => _ProductFormDialogState();
}

class _ProductFormDialogState extends ConsumerState<_ProductFormDialog> {
  late final TextEditingController _name;
  late final TextEditingController _price;
  late final String _initialPriceText;
  final _nameFocus = FocusNode();

  String? _categoryId;
  bool _submitting = false;
  String? _nameError;
  String? _priceError;
  String? _categoryError;
  String? _formError;

  int _added = 0;
  String? _lastAdded;

  bool get _isEdit => widget.product != null;

  @override
  void initState() {
    super.initState();
    final p = widget.product;
    _name = TextEditingController(text: p?.name ?? '');
    _initialPriceText = p == null ? '' : _priceInputText(p.price);
    _price = TextEditingController(text: _initialPriceText);

    final ids = widget.categories.map((c) => c.id).toSet();
    final wanted = p?.categoryId ?? widget.initialCategoryId;
    if (wanted != null && ids.contains(wanted)) {
      _categoryId = wanted;
    } else if (p == null && widget.categories.isNotEmpty) {
      _categoryId = widget.categories.first.id;
    }
    // Kategorisi silinmiş üründe kategori boş kalır; kayıtta seçtirilir.
  }

  @override
  void dispose() {
    _name.dispose();
    _price.dispose();
    _nameFocus.dispose();
    super.dispose();
  }

  String? get _pricePreview {
    final check = _checkPrice(_price.text);
    if (check.value == null) return null;
    final shown = formatTL(check.value!, alwaysDecimals: true);
    return check.value == 0
        ? 'Kaydedilecek fiyat: $shown (ücretsiz)'
        : 'Kaydedilecek fiyat: $shown';
  }

  Future<void> _submit() async {
    if (_submitting) return;
    final name = _name.text.trim();
    final priceText = _price.text.trim();
    final price = _checkPrice(priceText);

    String? nameError;
    if (name.isEmpty) {
      nameError = 'Ürün adı boş olamaz.';
    } else {
      final key = _fold(name);
      final live =
          tenantScoped(
            ref.read(productsStreamProvider),
            ref.read(tenantIdProvider),
          ) ??
          const <ProductModel>[];
      final duplicate = live.any(
        (p) => p.id != widget.product?.id && _fold(p.name.trim()) == key,
      );
      if (duplicate) nameError = 'Bu isimde bir ürün zaten var.';
    }
    final categoryError = _categoryId == null ? 'Bir kategori seçin.' : null;

    if (nameError != null || price.error != null || categoryError != null) {
      setState(() {
        _nameError = nameError;
        _priceError = price.error;
        _categoryError = categoryError;
        _formError = null;
      });
      return;
    }

    setState(() {
      _submitting = true;
      _nameError = null;
      _priceError = null;
      _categoryError = null;
      _formError = null;
    });

    final repo = ref.read(productRepositoryProvider);
    try {
      final p = widget.product;
      if (p == null) {
        await repo.addProduct(
          widget.tenantId,
          ProductModel(
            id: '',
            name: name,
            categoryId: _categoryId!,
            price: price.value!,
          ),
        );
        if (!mounted) return;
        setState(() {
          _submitting = false;
          _added++;
          _lastAdded = name;
        });
        _name.clear();
        _price.clear();
        _nameFocus.requestFocus();
      } else {
        final priceChanged =
            priceText != _initialPriceText &&
            toKurus(price.value!) != toKurus(p.price);
        await repo.updateProduct(
          widget.tenantId,
          p.id,
          name: name != p.name ? name : null,
          categoryId: _categoryId != p.categoryId ? _categoryId : null,
          price: priceChanged ? price.value : null,
        );
        if (mounted) _popOnce(context, name);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _formError = userMessage(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final categoryIds = widget.categories.map((c) => c.id).toSet();
    final dropdownValue =
        categoryIds.contains(_categoryId) ? _categoryId : null;

    return AlertDialog(
      title: Text(_isEdit ? 'Ürünü düzenle' : 'Ürün ekle'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_added > 0)
                Container(
                  margin: const EdgeInsets.only(bottom: 14),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.successContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.check_circle,
                        color: AppColors.success,
                        size: 22,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          _added == 1
                              ? '"$_lastAdded" eklendi.'
                              : '$_added ürün eklendi · son: "$_lastAdded"',
                          style: const TextStyle(
                            color: AppColors.onSuccessContainer,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              TextField(
                controller: _name,
                focusNode: _nameFocus,
                autofocus: true,
                readOnly: _submitting,
                textCapitalization: TextCapitalization.sentences,
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(
                  labelText: 'Ürün adı',
                  errorText: _nameError,
                ),
                onChanged: (_) {
                  if (_nameError != null) setState(() => _nameError = null);
                },
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _price,
                readOnly: _submitting,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[0-9.,\-₺ ]')),
                ],
                textInputAction: TextInputAction.done,
                decoration: InputDecoration(
                  labelText: 'Fiyat',
                  // Tabletlerdeki eski sürüm tutarları tam liraya yuvarlayıp
                  // gösteriyor; kuruşlu fiyata davet etmeyelim.
                  hintText: 'örn. 320',
                  prefixText: '₺ ',
                  errorText: _priceError,
                  helperText: _priceError == null ? _pricePreview : null,
                ),
                onChanged: (_) => setState(() => _priceError = null),
                onSubmitted: (_) => _submit(),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: dropdownValue,
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: 'Kategori',
                  errorText: _categoryError,
                ),
                items: [
                  for (final c in widget.categories)
                    DropdownMenuItem(value: c.id, child: Text(c.name)),
                ],
                onChanged:
                    _submitting
                        ? null
                        : (v) => setState(() {
                          _categoryId = v;
                          _categoryError = null;
                        }),
              ),
              if (_formError != null) ...[
                const SizedBox(height: 12),
                Text(
                  _formError!,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: AppColors.error,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => _popOnce<String>(context, null),
          child: Text(_isEdit ? 'Vazgeç' : 'Kapat'),
        ),
        FilledButton.icon(
          onPressed: _submitting ? null : _submit,
          icon:
              _submitting
                  ? const _ButtonSpinner()
                  : Icon(_isEdit ? Icons.check : Icons.add),
          label: Text(_isEdit ? 'Kaydet' : 'Ekle ve devam et'),
        ),
      ],
    );
  }
}

/// Tek alanlı ekle / yeniden adlandır diyaloğu. Başarılıysa girilen değeri
/// döner. Gönderim sürerken buton pasif; Enter + tık çift kayıt açmaz.
class _TextPromptDialog extends StatefulWidget {
  const _TextPromptDialog({
    required this.title,
    required this.label,
    required this.confirmLabel,
    required this.onSubmit,
    this.initialText = '',
    this.hint,
    this.validate,
  });

  final String title;
  final String label;
  final String confirmLabel;
  final String initialText;
  final String? hint;
  final String? Function(String value)? validate;
  final Future<void> Function(String value) onSubmit;

  @override
  State<_TextPromptDialog> createState() => _TextPromptDialogState();
}

class _TextPromptDialogState extends State<_TextPromptDialog> {
  late final TextEditingController _ctrl = TextEditingController(
      text: widget.initialText,
    )
    ..selection = TextSelection(
      baseOffset: 0,
      extentOffset: widget.initialText.length,
    );
  bool _submitting = false;
  String? _error;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting) return;
    final value = _ctrl.text.trim();
    final error =
        value.isEmpty ? 'Bu alan boş olamaz.' : widget.validate?.call(value);
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await widget.onSubmit(value);
      if (mounted) _popOnce(context, value);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = userMessage(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 420,
        child: TextField(
          controller: _ctrl,
          autofocus: true,
          readOnly: _submitting,
          textCapitalization: TextCapitalization.sentences,
          textInputAction: TextInputAction.done,
          decoration: InputDecoration(
            labelText: widget.label,
            hintText: widget.hint,
            errorText: _error,
            errorMaxLines: 3,
          ),
          onChanged: (_) {
            if (_error != null) setState(() => _error = null);
          },
          onSubmitted: (_) => _submit(),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => _popOnce<String>(context, null),
          child: const Text('Vazgeç'),
        ),
        FilledButton(
          onPressed: _submitting ? null : _submit,
          child:
              _submitting ? const _ButtonSpinner() : Text(widget.confirmLabel),
        ),
      ],
    );
  }
}

/// Toplu masa ekleme: ön ek + adet; numaralar mevcut en büyük numaradan
/// devam eder, sıralama max(sortOrder)+1'den başlar. Tek batch ile yazılır.
class _BulkTablesDialog extends ConsumerStatefulWidget {
  const _BulkTablesDialog({required this.tenantId, required this.tables});

  final String tenantId;
  final List<TableModel> tables;

  @override
  ConsumerState<_BulkTablesDialog> createState() => _BulkTablesDialogState();
}

class _BulkTablesDialogState extends ConsumerState<_BulkTablesDialog> {
  static const int _maxCount = 50;

  final _prefix = TextEditingController(text: 'Masa');
  final _count = TextEditingController(text: '5');
  bool _submitting = false;
  String? _error;

  @override
  void dispose() {
    _prefix.dispose();
    _count.dispose();
    super.dispose();
  }

  ({String? error, List<TableModel> tables}) _plan() {
    final prefix = _prefix.text.trim();
    final count = int.tryParse(_count.text.trim()) ?? 0;
    if (prefix.isEmpty) {
      return (error: 'Ön ek girin (örn. Masa).', tables: const []);
    }
    if (count < 1) return (error: 'En az 1 masa girin.', tables: const []);
    if (count > _maxCount) {
      return (
        error: 'Tek seferde en fazla $_maxCount masa eklenebilir.',
        tables: const [],
      );
    }
    final start = _nextNumber(widget.tables.map((t) => t.name), prefix);
    final sort = _nextSortOrder(widget.tables.map((t) => t.sortOrder));
    return (
      error: null,
      tables: [
        for (var i = 0; i < count; i++)
          TableModel(id: '', name: '$prefix ${start + i}', sortOrder: sort + i),
      ],
    );
  }

  Future<void> _submit() async {
    if (_submitting) return;
    final plan = _plan();
    if (plan.error != null) {
      setState(() => _error = plan.error);
      return;
    }
    final repo = ref.read(tableRepositoryProvider);
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await repo.addTables(widget.tenantId, plan.tables);
      if (mounted) _popOnce(context, plan.tables.length);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = userMessage(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final plan = _plan();
    final String? preview;
    if (plan.error != null) {
      preview = null;
    } else if (plan.tables.length == 1) {
      preview = '"${plan.tables.first.name}" eklenecek.';
    } else {
      preview =
          '"${plan.tables.first.name}" – "${plan.tables.last.name}" '
          'eklenecek (${plan.tables.length} masa).';
    }

    return AlertDialog(
      title: const Text('Toplu masa ekle'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _prefix,
              readOnly: _submitting,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(labelText: 'Ön ek (örn. Masa)'),
              onChanged: (_) => setState(() => _error = null),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _count,
              readOnly: _submitting,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: const InputDecoration(labelText: 'Kaç masa?'),
              onChanged: (_) => setState(() => _error = null),
              onSubmitted: (_) => _submit(),
            ),
            const SizedBox(height: 12),
            if (_error != null || plan.error != null)
              Text(
                _error ?? plan.error!,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: AppColors.error,
                  fontWeight: FontWeight.w600,
                ),
              )
            else if (preview != null)
              Text(
                preview,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => _popOnce<int>(context, null),
          child: const Text('Vazgeç'),
        ),
        FilledButton(
          onPressed: _submitting || plan.error != null ? null : _submit,
          child: _submitting ? const _ButtonSpinner() : const Text('Ekle'),
        ),
      ],
    );
  }
}

/// Ürünü olan kategori silinemez; istenirse ürünler başka kategoriye taşınıp
/// kategori silinir. Başarılıysa gösterilecek mesajı döner.
class _CategoryBlockedDialog extends ConsumerStatefulWidget {
  const _CategoryBlockedDialog({
    required this.tenantId,
    required this.category,
    required this.productCount,
    required this.others,
  });

  final String tenantId;
  final CategoryModel category;
  final int productCount;
  final List<CategoryModel> others;

  @override
  ConsumerState<_CategoryBlockedDialog> createState() =>
      _CategoryBlockedDialogState();
}

class _CategoryBlockedDialogState
    extends ConsumerState<_CategoryBlockedDialog> {
  late String? _target = widget.others.firstOrNull?.id;
  bool _submitting = false;
  String? _error;

  Future<void> _moveAndDelete() async {
    final target = _target;
    if (_submitting || target == null) return;
    final productRepo = ref.read(productRepositoryProvider);
    final categoryRepo = ref.read(categoryRepositoryProvider);
    final targetName = widget.others.firstWhere((c) => c.id == target).name;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final moved = await productRepo.moveProducts(
        widget.tenantId,
        fromCategoryId: widget.category.id,
        toCategoryId: target,
      );
      await categoryRepo.deleteCategory(widget.tenantId, widget.category.id);
      if (!mounted) return;
      _popOnce(
        context,
        '$moved ürün "$targetName" kategorisine taşındı; '
        '"${widget.category.name}" silindi.',
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = userMessage(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hasTargets = widget.others.isNotEmpty;
    return AlertDialog(
      title: const Text('Kategori silinemez'),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Bu kategoride ${widget.productCount} ürün var; önce ürünleri '
              'taşıyın veya silin.',
              style: theme.textTheme.bodyLarge,
            ),
            if (hasTargets) ...[
              const SizedBox(height: 16),
              DropdownButtonFormField<String>(
                initialValue: _target,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Ürünleri şu kategoriye taşı',
                ),
                items: [
                  for (final c in widget.others)
                    DropdownMenuItem(value: c.id, child: Text(c.name)),
                ],
                onChanged:
                    _submitting ? null : (v) => setState(() => _target = v),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: AppColors.error,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => _popOnce<String>(context, null),
          child: const Text('Kapat'),
        ),
        if (hasTargets)
          FilledButton(
            onPressed: _submitting || _target == null ? null : _moveAndDelete,
            child:
                _submitting
                    ? const _ButtonSpinner()
                    : const Text('Taşı ve kategoriyi sil'),
          ),
      ],
    );
  }
}

Future<bool> _confirm(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
  bool destructive = false,
}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder:
        (ctx) => AlertDialog(
          title: Text(title),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => _popOnce(ctx, false),
              child: const Text('Vazgeç'),
            ),
            FilledButton(
              onPressed: () => _popOnce(ctx, true),
              style:
                  destructive
                      ? FilledButton.styleFrom(
                        backgroundColor: AppColors.error,
                        foregroundColor: AppColors.white,
                      )
                      : null,
              child: Text(confirmLabel),
            ),
          ],
        ),
  );
  return ok == true;
}

Future<void> _info(
  BuildContext context, {
  required String title,
  required String message,
}) {
  return showDialog<void>(
    context: context,
    builder:
        (ctx) => AlertDialog(
          title: Text(title),
          content: Text(message),
          actions: [
            FilledButton(
              onPressed: () => _popOnce<void>(ctx, null),
              child: const Text('Tamam'),
            ),
          ],
        ),
  );
}

/// Diyaloğu yalnızca hâlâ en üstteyse kapatır. Hızlı çift tıklamada ikinci
/// `pop` alttaki sayfayı kapatmasın.
void _popOnce<T>(BuildContext context, T? value) {
  final route = ModalRoute.of(context);
  if (route == null || !route.isCurrent) return;
  Navigator.of(context).pop<T>(value);
}

void _toast(BuildContext context, String message) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

// =====================================================================
// KÜÇÜK BİLEŞENLER
// =====================================================================

enum _RowAction { edit, delete }

class _RowMenu extends StatelessWidget {
  const _RowMenu({
    required this.editLabel,
    required this.onEdit,
    required this.onDelete,
  });

  final String editLabel;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<_RowAction>(
      tooltip: 'İşlemler',
      icon: const Icon(Icons.more_vert, color: AppColors.textSecondary),
      onSelected: (a) => a == _RowAction.edit ? onEdit() : onDelete(),
      itemBuilder:
          (_) => [
            PopupMenuItem(
              value: _RowAction.edit,
              height: AppConstants.minTouchTarget,
              child: Row(
                children: [
                  const Icon(
                    Icons.edit_outlined,
                    color: AppColors.textSecondary,
                  ),
                  const SizedBox(width: 12),
                  Text(editLabel),
                ],
              ),
            ),
            const PopupMenuItem(
              value: _RowAction.delete,
              height: AppConstants.minTouchTarget,
              child: Row(
                children: [
                  Icon(Icons.delete_outline, color: AppColors.error),
                  SizedBox(width: 12),
                  Text('Sil', style: TextStyle(color: AppColors.error)),
                ],
              ),
            ),
          ],
    );
  }
}

/// Kategori / masa satırı: ikon, ad, alt bilgi, rozet, düzenle / sil.
class _ManageRow extends StatelessWidget {
  const _ManageRow({
    required this.compact,
    required this.icon,
    required this.title,
    required this.onRename,
    required this.onDelete,
    this.subtitle,
    this.badge,
  });

  final bool compact;
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? badge;
  final VoidCallback onRename;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: AppColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: AppColors.outlineSoft),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onRename,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 64),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 8, 4, 8),
              child: Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: AppColors.primarySoft,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(icon, color: AppColors.primaryText, size: 22),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontSize: 16,
                          ),
                        ),
                        if (subtitle != null)
                          Text(
                            subtitle!,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: AppColors.textSecondary,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (badge != null) ...[const SizedBox(width: 8), badge!],
                  if (compact)
                    _RowMenu(
                      editLabel: 'Yeniden adlandır',
                      onEdit: onRename,
                      onDelete: onDelete,
                    )
                  else ...[
                    const SizedBox(width: 8),
                    IconButton(
                      tooltip: 'Yeniden adlandır',
                      color: AppColors.textSecondary,
                      icon: const Icon(Icons.edit_outlined),
                      onPressed: onRename,
                    ),
                    IconButton(
                      tooltip: 'Sil',
                      color: AppColors.error,
                      icon: const Icon(Icons.delete_outline),
                      onPressed: onDelete,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Geniş ekranda içeriği ortada en fazla [maxWidth] genişlikte tutar;
/// kaydırma tüm alanda çalışır.
class _CenteredList extends StatelessWidget {
  const _CenteredList({required this.children});

  final List<Widget> children;
  static const double maxWidth = 880;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final base =
            constraints.maxWidth < AppConstants.phoneBreakpoint
                ? 16.0
                : AppConstants.screenPadding;
        final side = math.max(base, (constraints.maxWidth - maxWidth) / 2);
        return ListView(
          padding: EdgeInsets.fromLTRB(side, base, side, base + 24),
          children: children,
        );
      },
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({
    required this.title,
    required this.subtitle,
    required this.actions,
  });

  final String title;
  final String subtitle;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: theme.textTheme.titleLarge),
        const SizedBox(height: 4),
        Text(
          subtitle,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: AppColors.textSecondary,
          ),
        ),
      ],
    );
    final buttons = Wrap(spacing: 10, runSpacing: 10, children: actions);
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 640) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [text, const SizedBox(height: 14), buttons],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [Expanded(child: text), const SizedBox(width: 16), buttons],
        );
      },
    );
  }
}

class _SearchField extends StatelessWidget {
  const _SearchField({
    required this.controller,
    required this.hint,
    required this.onChanged,
  });

  final TextEditingController controller;
  final String hint;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      onChanged: onChanged,
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        hintText: hint,
        prefixIcon: const Icon(Icons.search),
        suffixIcon:
            controller.text.isEmpty
                ? null
                : IconButton(
                  tooltip: 'Aramayı temizle',
                  icon: const Icon(Icons.close),
                  onPressed: () {
                    controller.clear();
                    onChanged('');
                  },
                ),
      ),
    );
  }
}

class _EmptyHint extends StatelessWidget {
  const _EmptyHint({required this.icon, required this.message});

  final IconData icon;
  final String message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 44, color: AppColors.textMuted),
            const SizedBox(height: 12),
            Text(
              message,
              textAlign: TextAlign.center,
              style: Theme.of(
                context,
              ).textTheme.bodyLarge?.copyWith(color: AppColors.textSecondary),
            ),
          ],
        ),
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({
    required this.text,
    required this.background,
    required this.foreground,
  });

  final String text;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        text,
        maxLines: 1,
        style: TextStyle(
          color: foreground,
          fontSize: 13,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _CountPill extends StatelessWidget {
  const _CountPill({required this.count, this.onDark = false});

  final int count;
  final bool onDark;

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minWidth: 28),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: onDark ? AppColors.brandOrange : AppColors.surfaceMuted,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        formatInt(count),
        style: TextStyle(
          color: onDark ? AppColors.ink : AppColors.textSecondary,
          fontSize: 13,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

class _ButtonSpinner extends StatelessWidget {
  const _ButtonSpinner();

  @override
  Widget build(BuildContext context) {
    return const SizedBox(
      width: 20,
      height: 20,
      child: CircularProgressIndicator(
        strokeWidth: 2.5,
        color: AppColors.textMuted,
      ),
    );
  }
}

// =====================================================================
// YARDIMCILAR
// =====================================================================

/// Fiyat kontrolü (Türkçe giriş). Geçerliyse kuruşa yuvarlanmış değer.
({double? value, String? error}) _checkPrice(String text) {
  final t = text.trim();
  if (t.isEmpty) return (value: null, error: 'Fiyat girin.');
  if (t.contains('-')) return (value: null, error: 'Fiyat negatif olamaz.');
  final v = parseTL(t);
  if (v == null) {
    return (value: null, error: 'Geçerli bir fiyat girin (örn. 320).');
  }
  if (v > ProductRepository.maxPrice) {
    return (
      value: null,
      error:
          'Fiyat çok yüksek görünüyor '
          '(en fazla ${formatTL(ProductRepository.maxPrice)}).',
    );
  }
  return (value: v, error: null);
}

/// Düzenleme alanı için fiyatı Türkçe ve kuruşu kaybetmeden yazar:
/// 320 → "320", 12.5 → "12,50". (Binlik ayırıcı yok; parseTL ikisini de okur.)
String _priceInputText(double price) {
  final kurus = toKurus(price);
  final sign = kurus < 0 ? '-' : '';
  final abs = kurus.abs();
  final lira = abs ~/ 100;
  final cents = abs % 100;
  return cents == 0
      ? '$sign$lira'
      : '$sign$lira,${cents.toString().padLeft(2, '0')}';
}

/// max(sortOrder) + 1 (liste boşsa 0). Silme sonrası çakışma olmaz.
int _nextSortOrder(Iterable<int> orders) => orders.fold<int>(-1, math.max) + 1;

/// "<önek> N" adlarındaki en büyük N + 1 (yoksa 1).
int _nextNumber(Iterable<String> names, String prefix) {
  final re = RegExp('^${RegExp.escape(_fold(prefix.trim()))}\\s*(\\d+)\$');
  var maxN = 0;
  for (final n in names) {
    final m = re.firstMatch(_fold(n.trim()));
    if (m == null) continue;
    final v = int.tryParse(m.group(1)!) ?? 0;
    if (v > maxN) maxN = v;
  }
  return maxN + 1;
}

/// Türkçe arama / karşılaştırma için sadeleştirme: büyük-küçük harf ve
/// Türkçe karakter farkını yok sayar ("ŞİŞ" == "sis").
String _fold(String s) {
  final b = StringBuffer();
  for (final rune in s.runes) {
    final ch = String.fromCharCode(rune);
    b.write(_foldMap[ch] ?? ch.toLowerCase());
  }
  return b.toString();
}

const Map<String, String> _foldMap = {
  'İ': 'i',
  'I': 'i',
  'ı': 'i',
  'Ç': 'c',
  'ç': 'c',
  'Ğ': 'g',
  'ğ': 'g',
  'Ö': 'o',
  'ö': 'o',
  'Ş': 's',
  'ş': 's',
  'Ü': 'u',
  'ü': 'u',
  'Â': 'a',
  'â': 'a',
  'Î': 'i',
  'î': 'i',
  'Û': 'u',
  'û': 'u',
};
