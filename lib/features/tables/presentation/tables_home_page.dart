import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/constants.dart';
import '../../../core/errors/user_message.dart';
import '../../../core/format/money.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/responsive/responsive.dart';
import '../../../core/router/app_router.dart';
import '../../../core/shell/app_shell.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/models/order_item_model.dart';
import '../../../data/models/order_model.dart';
import '../../../data/models/order_payment_model.dart';
import '../../../data/models/table_model.dart';

/// Açık ama içinde ne ürün ne tahsilat olan adisyon "Boş" sayılır
/// (ör. yalnızca paket notu yazılmış ya da kalemleri silinmiş eski kayıt).
/// Tanım app_providers.dart'ta (Raporlar "Şu an" kartı da aynısını kullanır).
bool _isEmptyOrder(OrderModel o) => isEmptyOpenOrder(o);

bool _isOccupied(OrderModel? o) => o != null && !_isEmptyOrder(o);

/// Kısa uyarı etiketi: kalemsiz ama tahsilatlı ya da fazla tahsilatlı açık
/// adisyon ([orderNeedsClosing]). "Kalan ₺0" gibi görünüp yeni müşterinin
/// hesabına karışmasın diye ayrı işaretlenir.
const String _needsClosingLabel = 'Kapatılmalı';

/// Sorunlu adisyonun neden kapatılması gerektiğini söyleyen kısa açıklama.
String _needsClosingDetail(OrderModel o) =>
    o.items.isEmpty
        ? 'Ürünsüz · Alınan ${formatKurus(o.paidKurus)}'
        : 'Fazla tahsilat ${formatKurus(excessPaidKurus(o))}';

/// Adisyonun açık kaldığı süre: "Yeni", "42 dk", "1 sa 5 dk".
String _elapsedLabel(DateTime createdAt, DateTime now) {
  if (createdAt.millisecondsSinceEpoch <= 0) return '';
  final d = now.difference(createdAt);
  if (d.isNegative || d.inMinutes < 1) return 'Yeni';
  if (d.inMinutes < 60) return '${d.inMinutes} dk';
  final h = d.inHours;
  final m = d.inMinutes % 60;
  return m == 0 ? '$h sa' : '$h sa $m dk';
}

/// Kartta gösterilecek ana tutar: tahsilat varsa kalan, yoksa toplam.
/// Kapatılması gereken sorunlu adisyonda tutar yerine uyarı etiketi.
String _primaryAmount(OrderModel o) {
  if (orderNeedsClosing(o)) return _needsClosingLabel;
  return o.hasPayments
      ? 'Kalan ${formatKurus(openRemainingKurus(o))}'
      : formatKurus(o.totalKurus);
}

String _two(int v) => v.toString().padLeft(2, '0');

/// Bugünse "14:05", değilse "12.12 23:10". Geçersiz zaman → ''.
String _timeLabel(DateTime t, DateTime now) {
  if (t.millisecondsSinceEpoch <= 0) return '';
  final clock = '${_two(t.hour)}:${_two(t.minute)}';
  final sameDay =
      t.year == now.year && t.month == now.month && t.day == now.day;
  return sameDay ? clock : '${_two(t.day)}.${_two(t.month)} $clock';
}

String _paymentTypeLabel(PaymentType t) => switch (t) {
  PaymentType.cash => 'Nakit',
  PaymentType.card => 'Kart',
};

/// Masa planında / paket slotlarında görünmeyen açık adisyon.
class _OtherOrder {
  const _OtherOrder(this.order, this.label);
  final OrderModel order;
  final String label;
}

/// Stream verisinden bir kez hesaplanan masa planı (kart, satır, özet ve
/// salt-okunur görünüm aynı kaynaktan beslenir).
class _Board {
  const _Board({
    required this.tables,
    required this.tableOrders,
    required this.tableExtra,
    required this.slotOrders,
    required this.others,
    required this.summary,
  });

  final List<TableModel> tables;
  final Map<String, OrderModel?> tableOrders;
  final Map<String, int> tableExtra;
  final Map<String, OrderModel?> slotOrders;
  final List<_OtherOrder> others;

  /// Özet sayılar — Raporlar "Şu an" kartıyla AYNI hesap
  /// ([OpenOrdersSummary.of]).
  final OpenOrdersSummary summary;

  int get occupiedTables => summary.occupiedTables;
  int get openPackages => summary.openPackages;

  /// "Açık tutar": tahsil edilecek kalan toplamı (Σ max(0, kalem − tahsilat)).
  int get openAmountKurus => summary.openAmountKurus;
}

class TablesHomePage extends ConsumerStatefulWidget {
  const TablesHomePage({super.key, this.readOnly = false});

  /// true → web yönetim panelindeki "Canlı Masalar": yalnızca izleme.
  /// Adisyon açılmaz, hiçbir yazma aksiyonu yoktur; dolu masaya / pakete
  /// dokununca salt-okunur detay açılır (telefonda alt sayfa, genişte pencere).
  final bool readOnly;

  @override
  ConsumerState<TablesHomePage> createState() => _TablesHomePageState();
}

class _TablesHomePageState extends ConsumerState<TablesHomePage> {
  // Kartlardaki "42 dk" süreleri için periyodik yenileme.
  Timer? _clock;
  DateTime _now = DateTime.now();

  @override
  void initState() {
    super.initState();
    _clock = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() => _now = DateTime.now());
    });
  }

  @override
  void dispose() {
    _clock?.cancel();
    super.dispose();
  }

  void _reload() {
    ref.invalidate(tablesStreamProvider);
    ref.invalidate(openOrdersStreamProvider);
  }

  Future<void> _pullToRefresh() async {
    _reload();
    await Future<void>.delayed(const Duration(milliseconds: 400));
  }

  void _openAdisyon({
    String? tableId,
    required String tableName,
    bool isPackage = false,
    String? orderId,
  }) {
    // Salt-okunur görünümden adisyon ekranına asla gidilmez.
    if (widget.readOnly) return;
    context.push(
      AppRouter.adisyon,
      extra: {
        'tableId': tableId,
        'tableName': tableName,
        'isPackage': isPackage,
        if (orderId != null) 'orderId': orderId,
      },
    );
  }

  void _showDetail(OrderModel order, String title) {
    unawaited(_showOrderDetail(context, order: order, title: title));
  }

  /// Masa kartı / satırı dokunuşu. Salt-okunurda boş masa dokunulamaz (null).
  VoidCallback? _tableTap(TableModel t, OrderModel? o) {
    if (!widget.readOnly) {
      return () => _openAdisyon(tableId: t.id, tableName: t.name);
    }
    if (o == null || !_isOccupied(o)) return null;
    return () => _showDetail(o, t.name);
  }

  VoidCallback? _slotTap(({String id, String name}) slot, OrderModel? o) {
    if (!widget.readOnly) {
      return () =>
          _openAdisyon(tableId: slot.id, tableName: slot.name, isPackage: true);
    }
    if (o == null || !_isOccupied(o)) return null;
    return () => _showDetail(o, slot.name);
  }

  void _otherTap(_OtherOrder x) {
    if (widget.readOnly) {
      _showDetail(x.order, x.label);
      return;
    }
    _openAdisyon(
      tableId: x.order.tableId,
      tableName: x.label,
      isPackage: x.order.isPackage,
      orderId: x.order.id,
    );
  }

  String _otherLabel(OrderModel o, Map<String, String> tableNames) {
    final tid = o.tableId;
    if (o.isPackage) {
      if (tid == null) return 'Eski paket';
      final slot = PackageSlots.all.where((s) => s.id == tid).firstOrNull;
      if (slot != null) return '${slot.name} · ek adisyon';
      return 'Paket (eski kayıt)';
    }
    final name = tid == null ? null : tableNames[tid];
    if (name != null) return '$name · ek adisyon';
    return 'Silinmiş masa';
  }

  _Board _computeBoard(List<TableModel> tables, List<OrderModel> orders) {
    final openOrders = [
      for (final o in orders)
        if (o.isOpen) o,
    ];

    // Her masa / paket slotu için TEK kural: OrderModel.openOrderFor (en eski).
    final shown = <String>{};
    final tableOrders = <String, OrderModel?>{};
    final tableExtra = <String, int>{};
    for (final t in tables) {
      final o = OrderModel.openOrderFor(
        openOrders,
        tableId: t.id,
        isPackage: false,
      );
      tableOrders[t.id] = o;
      if (o != null) shown.add(o.id);
      tableExtra[t.id] =
          openOrders.where((x) => x.tableId == t.id && !x.isPackage).length -
          (o == null ? 0 : 1);
    }
    final slotOrders = <String, OrderModel?>{};
    for (final s in PackageSlots.all) {
      final o = OrderModel.openOrderFor(
        openOrders,
        tableId: s.id,
        isPackage: true,
      );
      slotOrders[s.id] = o;
      if (o != null) shown.add(o.id);
    }

    // Masa planında görünmeyen açık adisyonlar: silinmiş masa, eski paket
    // (tableId=null), aynı masada ikinci adisyon.
    final tableNames = {for (final t in tables) t.id: t.name};
    final others = [
      for (final o in openOrders)
        if (!shown.contains(o.id)) _OtherOrder(o, _otherLabel(o, tableNames)),
    ]..sort((a, b) => a.order.createdAt.compareTo(b.order.createdAt));

    return _Board(
      tables: tables,
      tableOrders: tableOrders,
      tableExtra: tableExtra,
      slotOrders: slotOrders,
      others: others,
      summary: OpenOrdersSummary.of(openOrders, tables: tables),
    );
  }

  @override
  Widget build(BuildContext context) {
    final auth = ref.watch(currentUserProvider);
    final tenantId = ref.watch(tenantIdProvider);

    if (auth.isLoading || auth.valueOrNull == null || tenantId == null) {
      if (!auth.isLoading) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (context.mounted) context.go(AppRouter.tenantSelect);
        });
      }
      return const SizedBox.shrink();
    }

    final tablesAsync = ref.watch(tablesStreamProvider);
    final ordersAsync = ref.watch(openOrdersStreamProvider);
    final screenClass = screenClassOf(context);

    // Yalnızca SEÇİLİ şubenin verisi: şube değiştirildikten sonra yeni
    // şubenin ilk verisi gelene kadar önceki şubenin masaları / paketleri /
    // tutarları gösterilmez (paket slot id'leri şubeler arasında ortak;
    // dokunulsa başka şubenin adisyonuna bağlanılabilirdi).
    final tables = tenantScoped(tablesAsync, tenantId);
    final orders = tenantScoped(ordersAsync, tenantId);

    _Board? board;
    final Widget body;
    if (tables == null && tablesAsync.hasError && !tablesAsync.isLoading) {
      body = _FullError(error: tablesAsync.error!, onRetry: _reload);
    } else if (orders == null &&
        ordersAsync.hasError &&
        !ordersAsync.isLoading) {
      body = _FullError(error: ordersAsync.error!, onRetry: _reload);
    } else if (tables == null || orders == null) {
      body = const Center(child: CircularProgressIndicator());
    } else {
      final b = _computeBoard(tables, orders);
      board = b;
      final stale = tablesAsync.hasError || ordersAsync.hasError;
      body =
          widget.readOnly && screenClass.isPhone
              ? _buildReadOnlyPhone(b, staleError: stale)
              : _buildBoard(context, b, staleError: stale);
    }

    return AppShell(
      section: widget.readOnly ? AppSection.liveTables : AppSection.tables,
      title: widget.readOnly ? 'Canlı Masalar' : 'Masalar',
      actions: [
        // Genişte özet üst barda (dikey alan masalara kalsın).
        if (board != null && !screenClass.isPhone) ...[
          _SummaryChips(board: board, dense: screenClass.isTabletPortrait),
          const SizedBox(width: 8),
        ],
        IconButton(
          tooltip: 'Yenile',
          icon: const Icon(Icons.refresh),
          onPressed: _reload,
        ),
      ],
      child: body,
    );
  }

  /// Tablet ızgarası (tüm genişlikler) ve tablet akışının telefon listesi.
  Widget _buildBoard(
    BuildContext context,
    _Board b, {
    required bool staleError,
  }) {
    final screenClass = screenClassOf(context);
    final isPhone = screenClass.isPhone;
    final padH = isPhone ? 16.0 : 20.0;
    const padV = 16.0;
    // 1280 yatay + 96 px rail → 6 sütun x ~180 px: 16 masa 3 satırda,
    // özet + paket şeridi ile birlikte kaydırmadan sığar.
    final maxExtent = switch (screenClass) {
      ScreenClass.phone => 190.0,
      ScreenClass.tabletPortrait => 210.0,
      ScreenClass.tabletLandscape => 210.0,
      ScreenClass.tabletUltraWide => 215.0,
    };

    return RefreshIndicator(
      onRefresh: _pullToRefresh,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverPadding(
            padding: EdgeInsets.fromLTRB(padH, padV, padH, 0),
            sliver: SliverList(
              delegate: SliverChildListDelegate([
                if (staleError) ...[
                  _StaleBanner(onRetry: _reload),
                  const SizedBox(height: 12),
                ],
                if (isPhone) ...[
                  _SummaryTiles(board: b),
                  const SizedBox(height: 12),
                ],
                Row(
                  children: [
                    for (var i = 0; i < PackageSlots.all.length; i++) ...[
                      Expanded(
                        child: _PackagePill(
                          name: PackageSlots.all[i].name,
                          order: b.slotOrders[PackageSlots.all[i].id],
                          now: _now,
                          stacked: isPhone,
                          onTap: _slotTap(
                            PackageSlots.all[i],
                            b.slotOrders[PackageSlots.all[i].id],
                          ),
                        ),
                      ),
                      if (i != PackageSlots.all.length - 1)
                        const SizedBox(width: 10),
                    ],
                  ],
                ),
                const SizedBox(height: 12),
                if (b.others.isNotEmpty) ...[
                  _OtherOrdersStrip(
                    others: b.others,
                    now: _now,
                    stacked: isPhone,
                    readOnly: widget.readOnly,
                    onTap: _otherTap,
                  ),
                  const SizedBox(height: 12),
                ],
                if (b.tables.isEmpty) _EmptyTables(readOnly: widget.readOnly),
              ]),
            ),
          ),
          if (b.tables.isNotEmpty)
            SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: padH),
              sliver:
                  isPhone
                      ? SliverList.separated(
                        itemCount: b.tables.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 8),
                        itemBuilder: (_, index) {
                          final t = b.tables[index];
                          final o = b.tableOrders[t.id];
                          return _TableRow(
                            name: t.name,
                            order: o,
                            extraOrders: b.tableExtra[t.id] ?? 0,
                            now: _now,
                            onTap: _tableTap(t, o),
                          );
                        },
                      )
                      : SliverGrid(
                        gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: maxExtent,
                          mainAxisExtent: 118,
                          mainAxisSpacing: 12,
                          crossAxisSpacing: 12,
                        ),
                        delegate: SliverChildBuilderDelegate((_, index) {
                          final t = b.tables[index];
                          final o = b.tableOrders[t.id];
                          return _TableCard(
                            name: t.name,
                            order: o,
                            extraOrders: b.tableExtra[t.id] ?? 0,
                            now: _now,
                            onTap: _tableTap(t, o),
                          );
                        }, childCount: b.tables.length),
                      ),
            ),
          const SliverToBoxAdapter(child: SizedBox(height: padV)),
        ],
      ),
    );
  }

  /// Patronun telefonu (salt-okunur): özet → diğer adisyonlar → dolu masalar
  /// → paketler (satır) → kapalı "Boş masalar (N)" bölümü.
  ///
  /// Başlık sayıları üstteki özet kutularıyla aynı kümeyi sayar: "Dolu
  /// masalar (N)" yalnızca masa planındaki dolu masalar ("Açık masa" ile
  /// aynı), paketler ayrı başlıkta.
  Widget _buildReadOnlyPhone(_Board b, {required bool staleError}) {
    final occupied = <Widget>[];
    for (final t in b.tables) {
      final o = b.tableOrders[t.id];
      if (o == null || !_isOccupied(o)) continue;
      occupied.add(
        _TableRow(
          name: t.name,
          order: o,
          extraOrders: b.tableExtra[t.id] ?? 0,
          now: _now,
          onTap: () => _showDetail(o, t.name),
        ),
      );
    }
    final packages = <Widget>[];
    for (final s in PackageSlots.all) {
      final o = b.slotOrders[s.id];
      if (o == null || !_isOccupied(o)) continue;
      packages.add(
        _TableRow(
          name: s.name,
          icon: Icons.takeout_dining,
          order: o,
          extraOrders: 0,
          now: _now,
          onTap: () => _showDetail(o, s.name),
        ),
      );
    }
    final emptyNames = [
      for (final t in b.tables)
        if (!_isOccupied(b.tableOrders[t.id])) t.name,
    ];

    return RefreshIndicator(
      onRefresh: _pullToRefresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        children: [
          if (staleError) ...[
            _StaleBanner(onRetry: _reload),
            const SizedBox(height: 12),
          ],
          _SummaryTiles(board: b),
          const SizedBox(height: 12),
          if (b.others.isNotEmpty) ...[
            _OtherOrdersStrip(
              others: b.others,
              now: _now,
              stacked: true,
              readOnly: true,
              onTap: _otherTap,
            ),
            const SizedBox(height: 12),
          ],
          _SectionTitle(text: 'Dolu masalar (${occupied.length})'),
          const SizedBox(height: 8),
          if (occupied.isEmpty && packages.isEmpty)
            const _NoOpenTables()
          else if (occupied.isEmpty)
            const _NoOpenTables(text: 'Şu an dolu masa yok.')
          else
            for (var i = 0; i < occupied.length; i++) ...[
              if (i > 0) const SizedBox(height: 8),
              occupied[i],
            ],
          if (packages.isNotEmpty) ...[
            const SizedBox(height: 16),
            _SectionTitle(text: 'Paketler (${packages.length})'),
            const SizedBox(height: 8),
            for (var i = 0; i < packages.length; i++) ...[
              if (i > 0) const SizedBox(height: 8),
              packages[i],
            ],
          ],
          const SizedBox(height: 16),
          if (b.tables.isEmpty)
            const _EmptyTables(readOnly: true)
          else if (emptyNames.isNotEmpty)
            _EmptyTablesSection(names: emptyNames),
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Durum ekranları
// ═══════════════════════════════════════════════════════════════════════════

class _FullError extends StatelessWidget {
  const _FullError({required this.error, required this.onRetry});

  final Object error;
  final VoidCallback onRetry;

  /// Şube yetkisi yok (üyelik kaldırılmış / şube silinmiş): kayıtlı şube
  /// seçimini sil ve işletme seçimine dön. Aksi halde kiosk tablet her
  /// açılışta aynı yetkisiz şubeye girip bu ekranda kalır.
  Future<void> _changeTenant(BuildContext context) async {
    await TenantSelectionStore.clear();
    if (context.mounted) context.go(AppRouter.tenantSelect);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final denied = isPermissionDenied(error);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              denied ? Icons.lock_outline : Icons.cloud_off_outlined,
              size: 48,
              color: AppColors.error,
            ),
            const SizedBox(height: 12),
            Text(
              denied ? 'Bu şubeye erişim yok' : 'Masalar yüklenemedi',
              style: theme.textTheme.titleMedium?.copyWith(
                color: AppColors.ink,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              denied
                  ? 'Bu şubenin üyesi değilsiniz ya da şube silinmiş. '
                      'Başka bir işletme seçin veya yöneticinize başvurun.'
                  : userMessage(error),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(height: 16),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 12,
              runSpacing: 8,
              children: [
                if (denied)
                  ElevatedButton(
                    onPressed: () => _changeTenant(context),
                    child: const Text('İşletme Seç'),
                  ),
                if (denied)
                  OutlinedButton(
                    onPressed: onRetry,
                    child: const Text('Tekrar Dene'),
                  )
                else
                  ElevatedButton(
                    onPressed: onRetry,
                    child: const Text('Tekrar Dene'),
                  ),
              ],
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
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 4, 6, 4),
      constraints: const BoxConstraints(minHeight: 52),
      decoration: BoxDecoration(
        color: AppColors.warningContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.wifi_off_rounded,
            color: AppColors.onWarningContainer,
            size: 22,
          ),
          const SizedBox(width: 10),
          const Expanded(
            child: Text(
              'Canlı bağlantı koptu; veriler güncel olmayabilir.',
              style: TextStyle(
                color: AppColors.onWarningContainer,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          TextButton(
            onPressed: onRetry,
            style: TextButton.styleFrom(
              foregroundColor: AppColors.onWarningContainer,
            ),
            child: const Text('Yenile'),
          ),
        ],
      ),
    );
  }
}

class _EmptyTables extends StatelessWidget {
  const _EmptyTables({required this.readOnly});

  final bool readOnly;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.outlineSoft),
      ),
      child: Column(
        children: [
          const Icon(
            Icons.table_restaurant_outlined,
            size: 40,
            color: AppColors.textMuted,
          ),
          const SizedBox(height: 10),
          const Text(
            'Henüz masa tanımlı değil.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: AppColors.ink,
              fontSize: 17,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            readOnly
                ? 'Masalar tanımlandığında burada canlı olarak görünür.'
                : 'Masaları yönetim panelinden ekleyebilirsiniz. Paket '
                    'siparişleri yukarıdaki paket alanlarından alınabilir.',
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: AppColors.textSecondary,
              fontSize: 15,
            ),
          ),
        ],
      ),
    );
  }
}

class _NoOpenTables extends StatelessWidget {
  const _NoOpenTables({this.text = 'Şu an açık masa ya da paket yok.'});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.outlineSoft),
      ),
      child: Row(
        children: [
          const Icon(Icons.check_circle_outline, color: AppColors.textMuted),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(
                color: AppColors.textSecondary,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: const TextStyle(
        color: AppColors.ink,
        fontSize: 16,
        fontWeight: FontWeight.w800,
      ),
    );
  }
}

/// Salt-okunur telefonda boş masalar: varsayılan kapalı, dokununca açılır.
/// İçerik yalnızca isimdir (boş masada gösterilecek detay yok).
class _EmptyTablesSection extends StatefulWidget {
  const _EmptyTablesSection({required this.names});

  final List<String> names;

  @override
  State<_EmptyTablesSection> createState() => _EmptyTablesSectionState();
}

class _EmptyTablesSectionState extends State<_EmptyTablesSection> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: AppColors.outlineSoft),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: () => setState(() => _expanded = !_expanded),
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minHeight: AppConstants.minTouchTarget,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Row(
                  children: [
                    const Icon(
                      Icons.table_restaurant_outlined,
                      color: AppColors.textMuted,
                      size: 22,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Boş masalar (${widget.names.length})',
                        style: const TextStyle(
                          color: AppColors.ink,
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Icon(
                      _expanded ? Icons.expand_less : Icons.expand_more,
                      color: AppColors.textMuted,
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (_expanded)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final n in widget.names)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.surfaceMuted,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        n,
                        style: const TextStyle(
                          color: AppColors.textSecondary,
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Özet: genişte üst barda çipler, telefonda tek ince satır
// ═══════════════════════════════════════════════════════════════════════════

class _SummaryChips extends StatelessWidget {
  const _SummaryChips({required this.board, this.dense = false});

  final _Board board;

  /// Dar üst barda (tablet dikey) yalnızca ikon + değer; etiket tooltip'te.
  final bool dense;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _TopChip(
          icon: Icons.table_restaurant,
          label: 'Açık masa',
          value: '${board.occupiedTables}/${board.tables.length}',
          dense: dense,
        ),
        const SizedBox(width: 8),
        _TopChip(
          icon: Icons.takeout_dining,
          label: 'Paket',
          value: '${board.openPackages}',
          dense: dense,
        ),
        const SizedBox(width: 8),
        _TopChip(
          icon: Icons.payments_outlined,
          label: 'Açık tutar',
          value: formatKurus(board.openAmountKurus),
          dense: dense,
          dark: true,
        ),
      ],
    );
  }
}

class _TopChip extends StatelessWidget {
  const _TopChip({
    required this.icon,
    required this.label,
    required this.value,
    this.dense = false,
    this.dark = false,
  });

  final IconData icon;
  final String label;
  final String value;
  final bool dense;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    final chip = Container(
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: dark ? AppColors.ink : AppColors.surfaceMuted,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            icon,
            size: 18,
            color: dark ? AppColors.brandOrange : AppColors.primaryText,
          ),
          const SizedBox(width: 6),
          if (!dense) ...[
            Text(
              label,
              style: TextStyle(
                color: dark ? AppColors.onDarkMuted : AppColors.textSecondary,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: 6),
          ],
          Text(
            value,
            style: TextStyle(
              color: dark ? AppColors.brandOrange : AppColors.ink,
              fontSize: 16,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
    return Semantics(
      label: '$label: $value',
      excludeSemantics: true,
      child: dense ? Tooltip(message: label, child: chip) : chip,
    );
  }
}

/// Telefonda üç küçük özet kutusu tek satırda.
class _SummaryTiles extends StatelessWidget {
  const _SummaryTiles({required this.board});

  final _Board board;

  @override
  Widget build(BuildContext context) {
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: _SummaryTile(
              label: 'Açık masa',
              value: '${board.occupiedTables}/${board.tables.length}',
              icon: Icons.table_restaurant,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _SummaryTile(
              label: 'Paket',
              value: '${board.openPackages}',
              icon: Icons.takeout_dining,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _SummaryTile(
              label: 'Açık tutar',
              value: formatKurus(board.openAmountKurus),
              icon: Icons.payments_outlined,
              dark: true,
            ),
          ),
        ],
      ),
    );
  }
}

class _SummaryTile extends StatelessWidget {
  const _SummaryTile({
    required this.label,
    required this.value,
    required this.icon,
    this.dark = false,
  });

  final String label;
  final String value;
  final IconData icon;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: dark ? AppColors.ink : AppColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: dark ? AppColors.ink : AppColors.outlineSoft),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(
                icon,
                size: 15,
                color: dark ? AppColors.brandOrange : AppColors.primaryText,
              ),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color:
                        dark ? AppColors.onDarkMuted : AppColors.textSecondary,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            // Tek satır: IntrinsicHeight sarmalı tutarı kırılmış sanmasın.
            child: Text(
              value,
              maxLines: 1,
              softWrap: false,
              style: TextStyle(
                color: dark ? AppColors.brandOrange : AppColors.ink,
                fontSize: 18,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Paket slotları
// ═══════════════════════════════════════════════════════════════════════════

class _PackagePill extends StatelessWidget {
  const _PackagePill({
    required this.name,
    required this.order,
    required this.now,
    required this.onTap,
    this.stacked = false,
  });

  final String name;
  final OrderModel? order;
  final DateTime now;

  /// null → dokunulamaz (salt-okunurda boş paket).
  final VoidCallback? onTap;

  /// true (telefon) → ad ve tutar alt alta; false → aynı satırda.
  final bool stacked;

  @override
  Widget build(BuildContext context) {
    final o = order;
    final occupied = o != null && !_isEmptyOrder(o);
    final attention = occupied && orderNeedsClosing(o);
    final String status;
    final String? detail;
    if (o == null) {
      status = 'Boş';
      detail = null;
    } else if (!occupied) {
      status = 'Boş';
      detail = o.customerNote != null ? 'Not var' : null;
    } else if (attention) {
      status = _needsClosingLabel;
      final elapsed = _elapsedLabel(o.createdAt, now);
      detail = [
        _needsClosingDetail(o),
        if (elapsed.isNotEmpty) elapsed,
      ].join(' · ');
    } else {
      status = _primaryAmount(o);
      final elapsed = _elapsedLabel(o.createdAt, now);
      detail = [
        '${o.itemCount} ürün',
        if (o.hasPayments) 'Ödenen ${formatKurus(o.paidKurus)}',
        if (elapsed.isNotEmpty) elapsed,
      ].join(' · ');
    }
    final accent = attention ? AppColors.warning : AppColors.primary;

    const nameStyle = TextStyle(
      color: AppColors.ink,
      fontSize: 16,
      fontWeight: FontWeight.w800,
    );
    final nameText = Text(
      name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: nameStyle,
    );
    final statusText = Text(
      status,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color:
            attention
                ? AppColors.onWarningContainer
                : (occupied ? AppColors.ink : AppColors.textMuted),
        fontSize: occupied ? 16 : 14,
        fontWeight: occupied ? FontWeight.w800 : FontWeight.w600,
      ),
    );

    return Material(
      color:
          attention
              ? AppColors.warningContainer
              : (occupied ? AppColors.primarySoft : AppColors.surface),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: occupied ? accent : AppColors.outline,
          width: occupied ? 1.5 : 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        splashColor: accent.withValues(alpha: 0.22),
        highlightColor: accent.withValues(alpha: 0.12),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 64),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: occupied ? accent : AppColors.surfaceMuted,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    attention
                        ? Icons.warning_amber_rounded
                        : Icons.takeout_dining,
                    size: 22,
                    color: occupied ? AppColors.white : AppColors.textMuted,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (stacked) ...[
                        nameText,
                        statusText,
                      ] else
                        Row(
                          children: [
                            nameText,
                            const SizedBox(width: 10),
                            Expanded(child: statusText),
                          ],
                        ),
                      if (detail != null && detail.isNotEmpty)
                        Text(
                          detail,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color:
                                attention
                                    ? AppColors.onWarningContainer
                                    : AppColors.textSecondary,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Diğer açık adisyonlar (masa planında görünmeyenler) — kompakt şerit
// ═══════════════════════════════════════════════════════════════════════════

class _OtherOrdersStrip extends StatelessWidget {
  const _OtherOrdersStrip({
    required this.others,
    required this.now,
    required this.stacked,
    required this.readOnly,
    required this.onTap,
  });

  final List<_OtherOrder> others;
  final DateTime now;

  /// true → başlık üstte, çipler altta (telefon). false → tek satır.
  final bool stacked;
  final bool readOnly;
  final void Function(_OtherOrder other) onTap;

  @override
  Widget build(BuildContext context) {
    final hint =
        readOnly
            ? 'Masa planında görünmüyor'
            : 'Açıp kapatın ya da boşsa iptal edin';
    final heading = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(
          Icons.warning_amber_rounded,
          color: AppColors.warning,
          size: 22,
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Diğer açık adisyonlar (${others.length})',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: AppColors.onWarningContainer,
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                ),
              ),
              Text(
                hint,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: AppColors.onWarningContainer,
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ],
    );

    final chips = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (var i = 0; i < others.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            _OtherOrderChip(
              label: others[i].label,
              order: others[i].order,
              now: now,
              onTap: () => onTap(others[i]),
            ),
          ],
        ],
      ),
    );

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      decoration: BoxDecoration(
        color: AppColors.warningContainer,
        borderRadius: BorderRadius.circular(14),
      ),
      child:
          stacked
              ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [heading, const SizedBox(height: 8), chips],
              )
              : Row(
                children: [
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 280),
                    child: heading,
                  ),
                  const SizedBox(width: 12),
                  Expanded(child: chips),
                ],
              ),
    );
  }
}

class _OtherOrderChip extends StatelessWidget {
  const _OtherOrderChip({
    required this.label,
    required this.order,
    required this.now,
    required this.onTap,
  });

  final String label;
  final OrderModel order;
  final DateTime now;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final elapsed = _elapsedLabel(order.createdAt, now);
    final amount =
        _isEmptyOrder(order)
            ? 'Boş'
            : orderNeedsClosing(order)
            ? '$_needsClosingLabel · ${_needsClosingDetail(order)}'
            : _primaryAmount(order);
    return Material(
      color: AppColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: AppColors.warning),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        splashColor: AppColors.warning.withValues(alpha: 0.18),
        highlightColor: AppColors.warning.withValues(alpha: 0.10),
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: AppConstants.minTouchTarget,
            minWidth: 150,
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      label,
                      style: const TextStyle(
                        color: AppColors.ink,
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    Text(
                      [amount, if (elapsed.isNotEmpty) elapsed].join(' · '),
                      style: const TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
                const SizedBox(width: 6),
                const Icon(Icons.chevron_right, color: AppColors.textMuted),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Masa kartı (tablet) ve masa satırı (telefon)
// ═══════════════════════════════════════════════════════════════════════════

/// Kompakt masa kartı (~180 x 118). Üstte ad + (boşsa) "Boş" rozeti, ortada
/// tutar (tahsilat varsa "Kalan"), altta ürün adedi + açık kalma süresi.
/// Aynı masada ek açık adisyon varsa üstte uyarı bandı "+N adisyon".
class _TableCard extends StatelessWidget {
  const _TableCard({
    required this.name,
    required this.order,
    required this.extraOrders,
    required this.now,
    required this.onTap,
  });

  final String name;
  final OrderModel? order;
  final int extraOrders;
  final DateTime now;

  /// null → dokunulamaz (salt-okunurda boş masa).
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final o = order;
    final occupied = o != null && !_isEmptyOrder(o);
    final attention = occupied && orderNeedsClosing(o);
    final accent = attention ? AppColors.warning : AppColors.primary;
    final elapsed = occupied ? _elapsedLabel(o.createdAt, now) : '';

    final Widget topBand =
        extraOrders > 0
            ? Tooltip(
              message: 'Bu masada $extraOrders ek açık adisyon var',
              child: Container(
                height: 24,
                alignment: Alignment.center,
                color: AppColors.warning,
                child: Text(
                  '+$extraOrders adisyon',
                  maxLines: 1,
                  style: const TextStyle(
                    color: AppColors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            )
            : Container(
              height: 4,
              color: occupied ? accent : AppColors.transparent,
            );

    return Material(
      color:
          attention
              ? AppColors.warningContainer
              : (occupied ? AppColors.primarySoft : AppColors.surface),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppConstants.tableCardBorderRadius),
        side: BorderSide(
          color: occupied ? accent : AppColors.outline,
          width: occupied ? 1.5 : 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        // Açık turuncu zeminde de görünür dokunma geri bildirimi.
        splashColor: accent.withValues(alpha: 0.24),
        highlightColor: accent.withValues(alpha: 0.14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            topBand,
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 10, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: AppColors.ink,
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        if (!occupied) ...[
                          const SizedBox(width: 6),
                          const _Pill(
                            text: 'Boş',
                            background: AppColors.surfaceMuted,
                            foreground: AppColors.textSecondary,
                          ),
                        ],
                      ],
                    ),
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child:
                            attention
                                ? const FittedBox(
                                  fit: BoxFit.scaleDown,
                                  alignment: Alignment.centerLeft,
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.warning_amber_rounded,
                                        size: 24,
                                        color: AppColors.warning,
                                      ),
                                      SizedBox(width: 6),
                                      Text(
                                        _needsClosingLabel,
                                        maxLines: 1,
                                        style: TextStyle(
                                          color: AppColors.onWarningContainer,
                                          fontSize: 22,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                    ],
                                  ),
                                )
                                : occupied
                                ? FittedBox(
                                  fit: BoxFit.scaleDown,
                                  alignment: Alignment.centerLeft,
                                  child: Text(
                                    _primaryAmount(o),
                                    maxLines: 1,
                                    style: const TextStyle(
                                      color: AppColors.ink,
                                      fontSize: 24,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                )
                                : const Icon(
                                  Icons.table_restaurant_outlined,
                                  size: 26,
                                  color: AppColors.outline,
                                ),
                      ),
                    ),
                    if (occupied)
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              attention
                                  ? _needsClosingDetail(o)
                                  : '${o.itemCount} ürün',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color:
                                    attention
                                        ? AppColors.onWarningContainer
                                        : AppColors.textSecondary,
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          _Pill(
                            text: elapsed.isEmpty ? 'Açık' : elapsed,
                            background: AppColors.ink,
                            foreground: AppColors.onDark,
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TableRow extends StatelessWidget {
  const _TableRow({
    required this.name,
    required this.order,
    required this.extraOrders,
    required this.now,
    required this.onTap,
    this.icon = Icons.table_restaurant,
  });

  final String name;
  final OrderModel? order;
  final int extraOrders;
  final DateTime now;
  final IconData icon;

  /// null → dokunulamaz.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final o = order;
    final occupied = o != null && !_isEmptyOrder(o);
    final attention = occupied && orderNeedsClosing(o);
    final accent = attention ? AppColors.warning : AppColors.primary;
    final elapsed = o == null ? '' : _elapsedLabel(o.createdAt, now);
    final subtitle =
        attention
            ? [
              _needsClosingDetail(o),
              if (elapsed.isNotEmpty) elapsed,
              if (extraOrders > 0) '+$extraOrders adisyon',
            ].join(' · ')
            : occupied
            ? [
              if (elapsed.isNotEmpty) elapsed,
              '${o.itemCount} ürün',
              if (o.hasPayments) 'Ödenen ${formatKurus(o.paidKurus)}',
              if (extraOrders > 0) '+$extraOrders adisyon',
            ].join(' · ')
            : (extraOrders > 0 ? 'Boş · +$extraOrders adisyon' : 'Boş');

    return Material(
      color:
          attention
              ? AppColors.warningContainer
              : (occupied ? AppColors.primarySoft : AppColors.surface),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: occupied ? accent : AppColors.outlineSoft),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: AppConstants.compactListRowHeight,
          ),
          child: Row(
            children: [
              Container(
                width: 5,
                height: AppConstants.compactListRowHeight,
                color: occupied ? accent : AppColors.transparent,
              ),
              const SizedBox(width: 10),
              Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: occupied ? accent : AppColors.surfaceMuted,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  attention ? Icons.warning_amber_rounded : icon,
                  size: 22,
                  color: occupied ? AppColors.white : AppColors.textMuted,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: AppColors.ink,
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color:
                              attention
                                  ? AppColors.onWarningContainer
                                  : extraOrders > 0
                                  ? AppColors.warning
                                  : AppColors.textSecondary,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              if (occupied)
                Text(
                  _primaryAmount(o),
                  style: TextStyle(
                    color:
                        attention
                            ? AppColors.onWarningContainer
                            : AppColors.ink,
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                  ),
                )
              else if (onTap != null)
                const Icon(Icons.chevron_right, color: AppColors.textMuted),
              const SizedBox(width: 14),
            ],
          ),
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
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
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
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Salt-okunur adisyon detayı (Canlı Masalar)
// ═══════════════════════════════════════════════════════════════════════════

/// Telefonda sürüklenebilir alt sayfa, genişte en fazla 520 px pencere.
/// İçerik openOrdersStreamProvider'dan canlı güncellenir; hiçbir yazma
/// aksiyonu yoktur.
Future<void> _showOrderDetail(
  BuildContext context, {
  required OrderModel order,
  required String title,
}) {
  if (screenClassOf(context).isPhone) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: AppColors.surface,
      builder:
          (_) => DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.8,
            minChildSize: 0.4,
            maxChildSize: 1,
            builder:
                (_, controller) => _OrderDetailView(
                  initial: order,
                  title: title,
                  scrollController: controller,
                ),
          ),
    );
  }
  return showDialog<void>(
    context: context,
    builder:
        (ctx) => Dialog(
          backgroundColor: AppColors.surface,
          surfaceTintColor: AppColors.transparent,
          insetPadding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 520,
              maxHeight: MediaQuery.sizeOf(ctx).height * 0.88,
            ),
            child: _OrderDetailView(
              initial: order,
              title: title,
              inDialog: true,
            ),
          ),
        ),
  );
}

class _OrderDetailView extends ConsumerStatefulWidget {
  const _OrderDetailView({
    required this.initial,
    required this.title,
    this.scrollController,
    this.inDialog = false,
  });

  final OrderModel initial;
  final String title;
  final ScrollController? scrollController;
  final bool inDialog;

  @override
  ConsumerState<_OrderDetailView> createState() => _OrderDetailViewState();
}

class _OrderDetailViewState extends ConsumerState<_OrderDetailView> {
  Timer? _clock;
  DateTime _now = DateTime.now();

  @override
  void initState() {
    super.initState();
    _clock = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() => _now = DateTime.now());
    });
  }

  @override
  void dispose() {
    _clock?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Canlı: açık adisyonlar listesinden aynı id. Listede yoksa adisyon
    // kapatılmış / iptal edilmiştir → son görülen hâl + bilgi bandı.
    // Yalnızca seçili şubenin verisi (şube değişiminde eski liste değil).
    final live = tenantScoped(
      ref.watch(openOrdersStreamProvider),
      ref.watch(tenantIdProvider),
    );
    var order = widget.initial;
    var closed = false;
    if (live != null) {
      final match =
          live.where((o) => o.id == widget.initial.id && o.isOpen).firstOrNull;
      if (match != null) {
        order = match;
      } else {
        closed = true;
      }
    }

    final opened = _timeLabel(order.createdAt, _now);
    final elapsed = _elapsedLabel(order.createdAt, _now);
    final subtitle = [
      if (opened.isNotEmpty) 'Açılış $opened',
      if (elapsed.isNotEmpty) elapsed,
    ].join(' · ');
    final payments = [...order.payments]
      ..sort((a, b) => a.paidAt.compareTo(b.paidAt));
    final note = order.customerNote;

    final header = _DetailHeader(
      title: widget.title,
      subtitle: subtitle,
      isPackage: order.isPackage,
      onClose: widget.inDialog ? () => Navigator.of(context).pop() : null,
    );

    final body = <Widget>[
      if (closed) ...[
        const _DetailBanner(
          text:
              'Bu adisyon artık açık değil (kapatıldı ya da iptal edildi). '
              'Son görülen hâli gösteriliyor.',
        ),
        const SizedBox(height: 12),
      ],
      if (!closed && orderNeedsClosing(order)) ...[
        _DetailWarning(
          text:
              order.items.isEmpty
                  ? 'Ürünü olmayan bu adisyonda ${formatKurus(order.paidKurus)} '
                      'tahsilat duruyor (eski sürüm kaydı). Tabletten "Hesabı '
                      'Kapat" ile kapatılmalı; tutar raporda Mutabakat altında '
                      'görünür.'
                  : 'Tahsilat hesap toplamını '
                      '${formatKurus(excessPaidKurus(order))} aşıyor. Tabletten '
                      '"Hesabı Kapat" ile kapatılmalı; fark raporda Mutabakat '
                      'altında görünür.',
        ),
        const SizedBox(height: 12),
      ],
      if (note != null) ...[
        _DetailNote(note: note),
        const SizedBox(height: 12),
      ],
      _DetailSectionLabel(
        text:
            order.items.isEmpty
                ? 'Kalemler'
                : 'Kalemler (${order.itemCount} ürün)',
      ),
      if (order.items.isEmpty)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 10),
          child: Text(
            'Henüz ürün eklenmemiş.',
            style: TextStyle(color: AppColors.textSecondary, fontSize: 15),
          ),
        )
      else
        for (var i = 0; i < order.items.length; i++) ...[
          if (i > 0) const Divider(height: 1),
          _DetailItemRow(item: order.items[i]),
        ],
      const SizedBox(height: 12),
      _DetailTotals(order: order),
      if (payments.isNotEmpty) ...[
        const SizedBox(height: 16),
        _DetailSectionLabel(text: 'Tahsilatlar (${payments.length})'),
        for (final p in payments) _DetailPaymentRow(payment: p, now: _now),
      ],
    ];

    if (widget.inDialog) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 16, 12, 12),
            child: header,
          ),
          const Divider(height: 1),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
              children: body,
            ),
          ),
        ],
      );
    }

    return ListView(
      controller: widget.scrollController,
      padding: EdgeInsets.fromLTRB(
        20,
        0,
        20,
        24 + MediaQuery.paddingOf(context).bottom,
      ),
      children: [
        header,
        const SizedBox(height: 12),
        const Divider(height: 1),
        const SizedBox(height: 12),
        ...body,
      ],
    );
  }
}

class _DetailHeader extends StatelessWidget {
  const _DetailHeader({
    required this.title,
    required this.subtitle,
    required this.isPackage,
    this.onClose,
  });

  final String title;
  final String subtitle;
  final bool isPackage;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          width: 44,
          height: 44,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: AppColors.primary,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(
            isPackage ? Icons.takeout_dining : Icons.table_restaurant,
            color: AppColors.white,
            size: 24,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: AppColors.ink,
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                ),
              ),
              if (subtitle.isNotEmpty)
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
            ],
          ),
        ),
        if (onClose != null)
          IconButton(
            tooltip: 'Kapat',
            iconSize: 26,
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            icon: const Icon(Icons.close),
            onPressed: onClose,
          ),
      ],
    );
  }
}

class _DetailBanner extends StatelessWidget {
  const _DetailBanner({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.surfaceMuted,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.info_outline, color: AppColors.textSecondary),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(
                color: AppColors.textSecondary,
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DetailWarning extends StatelessWidget {
  const _DetailWarning({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.warningContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.warning_amber_rounded, color: AppColors.warning),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  _needsClosingLabel,
                  style: TextStyle(
                    color: AppColors.onWarningContainer,
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  text,
                  style: const TextStyle(
                    color: AppColors.onWarningContainer,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _DetailNote extends StatelessWidget {
  const _DetailNote({required this.note});

  final String note;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.primarySoft,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.primaryContainer),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.sticky_note_2_outlined,
            color: AppColors.primaryText,
            size: 20,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Müşteri notu',
                  style: TextStyle(
                    color: AppColors.primaryText,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  note,
                  style: const TextStyle(color: AppColors.ink, fontSize: 15),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _DetailSectionLabel extends StatelessWidget {
  const _DetailSectionLabel({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Text(
        text,
        style: const TextStyle(
          color: AppColors.textSecondary,
          fontSize: 13,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.2,
        ),
      ),
    );
  }
}

class _DetailItemRow extends StatelessWidget {
  const _DetailItemRow({required this.item});

  final OrderItemModel item;

  @override
  Widget build(BuildContext context) {
    final paid = item.paidQuantity.clamp(0, item.quantity);
    final note = item.note?.trim();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            constraints: const BoxConstraints(minWidth: 40),
            height: 30,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AppColors.surfaceMuted,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              '${item.quantity}×',
              style: const TextStyle(
                color: AppColors.ink,
                fontSize: 15,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.productName.trim().isEmpty ? 'Ürün' : item.productName,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AppColors.ink,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      '${formatKurus(item.unitPriceKurus)} / adet',
                      style: const TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 13,
                      ),
                    ),
                    if (paid > 0)
                      _Pill(
                        text: '$paid ödendi',
                        background: AppColors.successContainer,
                        foreground: AppColors.onSuccessContainer,
                      ),
                  ],
                ),
                if (note != null && note.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      note,
                      style: const TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 13,
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            formatKurus(item.subtotalKurus),
            style: const TextStyle(
              color: AppColors.ink,
              fontSize: 15,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }
}

class _DetailTotals extends StatelessWidget {
  const _DetailTotals({required this.order});

  final OrderModel order;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surfaceMuted,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        children: [
          _TotalLine(label: 'Toplam', value: formatKurus(order.totalKurus)),
          const SizedBox(height: 6),
          _TotalLine(
            label: 'Ödenen',
            value: formatKurus(order.paidKurus),
            valueColor: order.paidKurus > 0 ? AppColors.success : AppColors.ink,
          ),
          if (excessPaidKurus(order) > 0) ...[
            const SizedBox(height: 6),
            _TotalLine(
              label: 'Fazla tahsilat',
              value: formatKurus(excessPaidKurus(order)),
              valueColor: AppColors.onWarningContainer,
            ),
          ],
          const Divider(height: 18),
          _TotalLine(
            label: 'Kalan',
            value: formatKurus(openRemainingKurus(order)),
            emphasized: true,
          ),
        ],
      ),
    );
  }
}

class _TotalLine extends StatelessWidget {
  const _TotalLine({
    required this.label,
    required this.value,
    this.valueColor = AppColors.ink,
    this.emphasized = false,
  });

  final String label;
  final String value;
  final Color valueColor;
  final bool emphasized;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: TextStyle(
              color: emphasized ? AppColors.ink : AppColors.textSecondary,
              fontSize: emphasized ? 17 : 15,
              fontWeight: emphasized ? FontWeight.w800 : FontWeight.w600,
            ),
          ),
        ),
        Text(
          value,
          style: TextStyle(
            color: emphasized ? AppColors.primaryText : valueColor,
            fontSize: emphasized ? 20 : 15,
            fontWeight: FontWeight.w800,
          ),
        ),
      ],
    );
  }
}

class _DetailPaymentRow extends StatelessWidget {
  const _DetailPaymentRow({required this.payment, required this.now});

  final OrderPaymentModel payment;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final isCash = payment.type == PaymentType.cash;
    final time = _timeLabel(payment.paidAt, now);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AppColors.surfaceMuted,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              isCash ? Icons.payments_outlined : Icons.credit_card,
              size: 20,
              color: AppColors.ink,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _paymentTypeLabel(payment.type),
                  style: const TextStyle(
                    color: AppColors.ink,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (time.isNotEmpty)
                  Text(
                    time,
                    style: const TextStyle(
                      color: AppColors.textSecondary,
                      fontSize: 13,
                    ),
                  ),
              ],
            ),
          ),
          Text(
            formatKurus(payment.amountKurus),
            style: const TextStyle(
              color: AppColors.ink,
              fontSize: 15,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }
}
