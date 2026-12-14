import 'order_model.dart';

/// Kapalı bir siparişin ödeme mutabakatı.
///
/// Neden gerekli: Eski sürümde "manuel tutar" ile kısmi tahsilat alındıktan
/// sonra "Hesabı Kapat" denince kalan tutar yerine TÜM kalemler tekrar tahsil
/// edilmiş gibi kaydediliyordu (ör. 500 TL hesapta 200 nakit + 500 kart).
/// Ayrıca ürün fiyatı adisyon açıkken değişince ödenmiş adetlerin fiyatı da
/// geriye dönük değişiyordu. Bu kayıtlar canlı veride DURUYOR ve
/// değiştirilmiyor; raporlar okurken burada mutabık hale getiriliyor:
///
///  - Ciro (satış) = kalemlerin toplamı. Ürün adetleri ile birebir tutarlı.
///  - Nakit + Kart her zaman = Ciro.
///     * Fazla kayıt (tahsilat > satış): fazlalık SON tahsilattan geriye doğru
///       düşülür (hatalı kayıt hep son "kapat" işlemiydi). "Son", belgedeki
///       kayıt sırasıdır (yazım sırası); cihaz saatine (paidAt) güvenilmez.
///     * Eksik kayıt (tahsilat < satış): fark kapanıştaki ödeme tipine eklenir.
///  - Düzeltilen her sipariş [issue] ile işaretlenir; rapor ekranında
///    "Mutabakat" kartında kaydedilen ve gösterilen tutar yan yana listelenir.
enum SettlementIssue {
  none,

  /// Kayıtlı tahsilat satıştan fazla.
  overpaid,

  /// Kayıtlı tahsilat satıştan az.
  underpaid,

  /// Ödeme listesi ve ödeme tipi yok (çok eski kayıt) → nakit varsayıldı.
  unknownPaymentType,
}

class OrderSettlement {
  const OrderSettlement({
    required this.order,
    required this.totalKurus,
    required this.cashKurus,
    required this.cardKurus,
    required this.recordedCashKurus,
    required this.recordedCardKurus,
    required this.issue,
    this.priceChanged = false,
  });

  final OrderModel order;

  /// Satış (kalemler) toplamı.
  final int totalKurus;

  /// Mutabık nakit/kart: cashKurus + cardKurus == totalKurus (her zaman).
  final int cashKurus;
  final int cardKurus;

  /// Firestore'da kayıtlı ham tahsilat.
  final int recordedCashKurus;
  final int recordedCardKurus;

  final SettlementIssue issue;

  /// Tahsil edilmiş bir kalemin fiyatı sonradan değişmiş (eski sürüm satır
  /// fiyatını eziyordu). Bu siparişte gerçek nakit/kart tutarı POS / kasa
  /// fişiyle kontrol edilmeli; rapor yine kalem toplamını ciro sayar.
  final bool priceChanged;

  int get recordedKurus => recordedCashKurus + recordedCardKurus;

  /// + ise fazla kayıt, - ise eksik kayıt.
  int get differenceKurus => recordedKurus - totalKurus;

  bool get hasIssue => issue != SettlementIssue.none;

  /// 1 kuruşluk fark yuvarlama kabul edilir, işaretlenmez.
  static const int _toleranceKurus = 1;

  factory OrderSettlement.of(OrderModel o) {
    final total = o.totalKurus;

    if (o.payments.isEmpty) {
      // Eski şema: tek seferde kapatılmış, tutarın tamamı paymentType ile.
      final type = o.paymentType;
      final isCash = type != PaymentType.card;
      return OrderSettlement(
        order: o,
        totalKurus: total,
        cashKurus: isCash ? total : 0,
        cardKurus: isCash ? 0 : total,
        recordedCashKurus: isCash ? total : 0,
        recordedCardKurus: isCash ? 0 : total,
        issue:
            type == null && total > 0
                ? SettlementIssue.unknownPaymentType
                : SettlementIssue.none,
      );
    }

    // Tahsilatlar belgedeki sırayla (yazım sırası). paidAt cihaz saatidir;
    // farklı cihazların saatleri kayık olabildiği için sıralamada kullanılmaz.
    final types = [for (final p in o.payments) p.type];
    final amounts = [for (final p in o.payments) p.amountKurus];

    final itemUnit = <String, int>{
      for (final it in o.items) it.id: (it.unitPrice * 100).round(),
    };
    final priceChanged = o.payments.any(
      (p) => p.lines.any((l) {
        final now = itemUnit[l.itemId];
        return now != null && now != (l.unitPrice * 100).round();
      }),
    );

    var recordedCash = 0, recordedCard = 0;
    for (var i = 0; i < amounts.length; i++) {
      if (types[i] == PaymentType.card) {
        recordedCard += amounts[i];
      } else {
        recordedCash += amounts[i];
      }
    }
    final recorded = recordedCash + recordedCard;
    final diff = recorded - total;

    var issue = SettlementIssue.none;
    final adjusted = [...amounts];

    if (diff > 0) {
      // Fazla kayıt: sondan başa doğru düş.
      var excess = diff;
      for (var i = adjusted.length - 1; i >= 0 && excess > 0; i--) {
        final cut = adjusted[i] < excess ? adjusted[i] : excess;
        adjusted[i] -= cut;
        excess -= cut;
      }
      if (diff > _toleranceKurus) issue = SettlementIssue.overpaid;
    } else if (diff < 0) {
      // Eksik kayıt: farkı kapanış ödeme tipine (yoksa son tahsilata) ekle.
      final closingType = o.paymentType ?? types.last;
      final idx = types.lastIndexOf(closingType);
      if (idx >= 0) {
        adjusted[idx] += -diff;
      } else {
        // Kapanış tipinde hiç tahsilat yok: sanal bir satır gibi ekle.
        types.add(closingType);
        adjusted.add(-diff);
      }
      if (-diff > _toleranceKurus) issue = SettlementIssue.underpaid;
    }

    var cash = 0, card = 0;
    for (var i = 0; i < adjusted.length; i++) {
      if (types[i] == PaymentType.card) {
        card += adjusted[i];
      } else {
        cash += adjusted[i];
      }
    }

    return OrderSettlement(
      order: o,
      totalKurus: total,
      cashKurus: cash,
      cardKurus: card,
      recordedCashKurus: recordedCash,
      recordedCardKurus: recordedCard,
      issue: issue,
      priceChanged: priceChanged,
    );
  }
}

/// Ürün bazlı satış satırı.
class ProductSale {
  const ProductSale({
    required this.name,
    required this.quantity,
    required this.amountKurus,
  });

  final String name;
  final int quantity;
  final int amountKurus;

  double get amount => amountKurus / 100.0;
}

/// Masa/paket slotu bazlı satış.
class TableSale {
  const TableSale({
    required this.tableId,
    required this.isPackage,
    required this.orderCount,
    required this.amountKurus,
  });

  final String? tableId;
  final bool isPackage;
  final int orderCount;
  final int amountKurus;
}

/// Bir günün toplamı (günlük trend grafiği için).
class DailyPoint {
  const DailyPoint({
    required this.day,
    required this.amountKurus,
    required this.orderCount,
  });

  final DateTime day;
  final int amountKurus;
  final int orderCount;
}

/// Seçili tarih aralığındaki kapalı siparişlerden üretilen TEK rapor.
///
/// Rapor ekranı, Z raporu ve tüm grafikler bu sınıftan beslenir; böylece
/// aşağıdaki eşitlikler HER ZAMAN sağlanır (bkz. test/sales_report_test.dart):
///
///   revenue == cash + card
///   revenue == table + package
///   revenue == Σ products.amount
///   revenue == Σ hourly == Σ weekday == Σ daily
///   itemCount == Σ products.quantity
class SalesReport {
  SalesReport._({
    required this.start,
    required this.end,
    required this.settlements,
    required this.revenueKurus,
    required this.cashKurus,
    required this.cardKurus,
    required this.recordedCashKurus,
    required this.recordedCardKurus,
    required this.tableKurus,
    required this.packageKurus,
    required this.tableOrderCount,
    required this.packageOrderCount,
    required this.itemCount,
    required this.products,
    required this.hourlyKurus,
    required this.hourlyOrders,
    required this.weekdayKurus,
    required this.weekdayOrders,
    required this.daily,
    required this.heatOrders,
    required this.tables,
    required this.medianStay,
  });

  final DateTime start;
  final DateTime end;

  /// closedAt'e göre azalan sırada.
  final List<OrderSettlement> settlements;

  final int revenueKurus;
  final int cashKurus;
  final int cardKurus;

  /// Firestore'daki ham (düzeltilmemiş) tahsilat toplamları — şeffaflık için.
  final int recordedCashKurus;
  final int recordedCardKurus;

  final int tableKurus;
  final int packageKurus;
  final int tableOrderCount;
  final int packageOrderCount;
  final int itemCount;

  /// Tutara göre azalan.
  final List<ProductSale> products;

  /// 24 saatlik dilim (0..23), closedAt saatine göre.
  final List<int> hourlyKurus;
  final List<int> hourlyOrders;

  /// Pazartesi=0 .. Pazar=6.
  final List<int> weekdayKurus;
  final List<int> weekdayOrders;

  /// Aralıktaki her gün (boş günler dahil).
  final List<DailyPoint> daily;

  /// [gün 0..6][saat 0..23] adisyon sayısı.
  final List<List<int>> heatOrders;

  /// Tutara göre azalan.
  final List<TableSale> tables;

  /// Masada kalma süresinin medyanı (açılış → kapanış). Veri yoksa null.
  final Duration? medianStay;

  int get orderCount => settlements.length;

  int get recordedKurus => recordedCashKurus + recordedCardKurus;

  /// Ortalama adisyon tutarı (kuruş).
  int get averageTicketKurus =>
      orderCount == 0 ? 0 : (revenueKurus / orderCount).round();

  List<OrderSettlement> get issues =>
      settlements.where((s) => s.hasIssue).toList();

  bool get hasIssues => settlements.any((s) => s.hasIssue);

  /// Tahsil edilmiş bir kalemin fiyatı sonradan değişmiş AMA tahsilat kaydı
  /// satışla uyumlu adisyonlar (kayıt düzeltmesi yok, yalnızca bilgi notu).
  /// Müşteriden ödenmiş adedin yeni fiyatı alınmış olabilir; POS / kasa
  /// fişiyle kontrol edilir. [issues] içindekiler burada YER ALMAZ (onların
  /// fiyat notu kendi satırlarında gösterilir). Ciro/nakit/kart hesaplarını
  /// etkilemez.
  List<OrderSettlement> get priceChangedOnly =>
      settlements.where((s) => s.priceChanged && !s.hasIssue).toList();

  bool get hasPriceChangedOnly =>
      settlements.any((s) => s.priceChanged && !s.hasIssue);

  double get revenue => revenueKurus / 100.0;

  factory SalesReport.build({
    required List<OrderModel> orders,
    required DateTime start,
    required DateTime end,
  }) {
    // Yalnızca aralıktaki kapalı siparişler. Aynı belge iki kez gelirse tekil.
    final seen = <String>{};
    final closed = <OrderModel>[];
    for (final o in orders) {
      final t = o.closedAt;
      if (!o.isClosed || t == null) continue;
      if (t.isBefore(start) || !t.isBefore(end)) continue;
      if (o.id.isNotEmpty && !seen.add(o.id)) continue;
      closed.add(o);
    }
    closed.sort((a, b) => b.closedAt!.compareTo(a.closedAt!));

    final settlements = [for (final o in closed) OrderSettlement.of(o)];

    var revenue = 0, cash = 0, card = 0, rCash = 0, rCard = 0;
    var table = 0, pkg = 0, tableCount = 0, pkgCount = 0, itemCount = 0;
    final hourly = List<int>.filled(24, 0);
    final hourlyOrders = List<int>.filled(24, 0);
    final weekday = List<int>.filled(7, 0);
    final weekdayOrders = List<int>.filled(7, 0);
    final heat = List.generate(7, (_) => List<int>.filled(24, 0));
    final byProduct = <String, ({String name, int qty, int kurus})>{};
    final byTable = <String, ({String? id, bool pkg, int count, int kurus})>{};
    final dayTotals = <int, ({int kurus, int count})>{};
    final stays = <int>[];

    for (final s in settlements) {
      final o = s.order;
      final t = o.closedAt!;
      revenue += s.totalKurus;
      cash += s.cashKurus;
      card += s.cardKurus;
      rCash += s.recordedCashKurus;
      rCard += s.recordedCardKurus;
      if (o.isPackage) {
        pkg += s.totalKurus;
        pkgCount++;
      } else {
        table += s.totalKurus;
        tableCount++;
      }

      hourly[t.hour] += s.totalKurus;
      hourlyOrders[t.hour]++;
      weekday[t.weekday - 1] += s.totalKurus;
      weekdayOrders[t.weekday - 1]++;
      heat[t.weekday - 1][t.hour]++;

      final dayKey = DateTime(t.year, t.month, t.day).millisecondsSinceEpoch;
      final prevDay = dayTotals[dayKey];
      dayTotals[dayKey] = (
        kurus: (prevDay?.kurus ?? 0) + s.totalKurus,
        count: (prevDay?.count ?? 0) + 1,
      );

      final tableKey = '${o.isPackage ? 'P' : 'T'}:${o.tableId ?? ''}';
      final prevTable = byTable[tableKey];
      byTable[tableKey] = (
        id: o.tableId,
        pkg: o.isPackage,
        count: (prevTable?.count ?? 0) + 1,
        kurus: (prevTable?.kurus ?? 0) + s.totalKurus,
      );

      for (final item in o.items) {
        itemCount += item.quantity;
        final name = item.productName.trim();
        final key = name.toLowerCase();
        final prev = byProduct[key];
        byProduct[key] = (
          name: prev?.name ?? name,
          qty: (prev?.qty ?? 0) + item.quantity,
          kurus: (prev?.kurus ?? 0) + item.subtotalKurus,
        );
      }

      if (o.createdAt.millisecondsSinceEpoch > 0) {
        final minutes = t.difference(o.createdAt).inMinutes;
        // 0 dk altı (saat hatası) ve 12 saat üstü (unutulmuş masa) hariç.
        if (minutes >= 0 && minutes <= 12 * 60) stays.add(minutes);
      }
    }

    final products = [
      for (final p in byProduct.values)
        ProductSale(name: p.name, quantity: p.qty, amountKurus: p.kurus),
    ]..sort((a, b) {
      final c = b.amountKurus.compareTo(a.amountKurus);
      return c != 0 ? c : b.quantity.compareTo(a.quantity);
    });

    final tables = [
      for (final t in byTable.values)
        TableSale(
          tableId: t.id,
          isPackage: t.pkg,
          orderCount: t.count,
          amountKurus: t.kurus,
        ),
    ]..sort((a, b) => b.amountKurus.compareTo(a.amountKurus));

    final daily = <DailyPoint>[];
    var day = DateTime(start.year, start.month, start.day);
    // Sonsuz döngü koruması: en fazla 400 gün.
    for (var i = 0; i < 400 && day.isBefore(end); i++) {
      final v = dayTotals[day.millisecondsSinceEpoch];
      daily.add(
        DailyPoint(
          day: day,
          amountKurus: v?.kurus ?? 0,
          orderCount: v?.count ?? 0,
        ),
      );
      day = DateTime(day.year, day.month, day.day + 1);
    }

    Duration? median;
    if (stays.isNotEmpty) {
      stays.sort();
      final mid = stays.length ~/ 2;
      final m =
          stays.length.isOdd
              ? stays[mid].toDouble()
              : (stays[mid - 1] + stays[mid]) / 2;
      median = Duration(minutes: m.round());
    }

    return SalesReport._(
      start: start,
      end: end,
      settlements: settlements,
      revenueKurus: revenue,
      cashKurus: cash,
      cardKurus: card,
      recordedCashKurus: rCash,
      recordedCardKurus: rCard,
      tableKurus: table,
      packageKurus: pkg,
      tableOrderCount: tableCount,
      packageOrderCount: pkgCount,
      itemCount: itemCount,
      products: products,
      hourlyKurus: hourly,
      hourlyOrders: hourlyOrders,
      weekdayKurus: weekday,
      weekdayOrders: weekdayOrders,
      daily: daily,
      heatOrders: heat,
      tables: tables,
      medianStay: median,
    );
  }

  /// Kategori bazlı satış. [categoryOf] productId → kategori adı; bulunamazsa
  /// 'Diğer'. Tutara göre azalan.
  List<ProductSale> categoryBreakdown(
    String? Function(String productId) categoryOf,
  ) {
    final map = <String, ({int qty, int kurus})>{};
    for (final s in settlements) {
      for (final item in s.order.items) {
        final name = categoryOf(item.productId) ?? 'Diğer';
        final prev = map[name];
        map[name] = (
          qty: (prev?.qty ?? 0) + item.quantity,
          kurus: (prev?.kurus ?? 0) + item.subtotalKurus,
        );
      }
    }
    return [
      for (final e in map.entries)
        ProductSale(
          name: e.key,
          quantity: e.value.qty,
          amountKurus: e.value.kurus,
        ),
    ]..sort((a, b) => b.amountKurus.compareTo(a.amountKurus));
  }
}
