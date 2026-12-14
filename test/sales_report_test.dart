import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ticket_management_system/data/models/order_model.dart';
import 'package:ticket_management_system/data/models/sales_report.dart';
import 'package:ticket_management_system/data/repositories/order_mutations.dart';
import 'package:ticket_management_system/features/reports/presentation/widgets/reconciliation_card.dart';
import 'package:ticket_management_system/features/reports/presentation/widgets/z_report_dialog.dart';

/// Karışık filo (data-r3-05): yeni tablette 1 adet ₺100'den kartla alınır;
/// eski APK aynı satırı productId ile bulup adedi 3, fiyatı ₺120 yapar
/// (ödenmiş adedin fiyatı da ezilir); yeni tablet kalan PARAYI
/// (360 − 100 = 260) nakit alıp kapatır. Kayıtlar dengede, fiyat değişmiş.
OrderModel _priceOverwrittenOrder(String id, DateTime closedAt) {
  final openedMs = closedAt.subtract(const Duration(minutes: 40));
  Map<String, dynamic> d = {
    'status': 'open',
    'isPackage': false,
    'tableId': 't1',
    'createdAt': openedMs.millisecondsSinceEpoch,
    'items': [
      {
        'id': 'a',
        'productId': 'pT',
        'productName': 'Tantuni',
        'unitPrice': 100,
        'quantity': 2,
        'paidQuantity': 0,
      },
    ],
    'payments': <Map<String, dynamic>>[],
  };
  final pay = OrderMutations.payItems(
    d,
    type: PaymentType.card,
    selections: {'a': 1},
    expectedKurus: 10000,
    paymentId: 'p1',
    nowMs: openedMs.millisecondsSinceEpoch + 1,
  );
  // Grup gövdesinde (test dışında) çağrıldığı için expect yerine StateError.
  if (pay.closed || pay.chargedKurus != 10000) {
    throw StateError('kısmi tahsilat beklenmedik: ${pay.chargedKurus}');
  }
  d = {...d, ...pay.update};

  // Eski APK (incrementProduct): fiyat ezilir, adet artar.
  final items = [
    for (final m in OrderMutations.readItems(d))
      {...m, 'quantity': 3, 'unitPrice': 120},
  ];
  d = {...d, 'items': items};

  final close = OrderMutations.closeRemaining(
    d,
    type: PaymentType.cash,
    expectedKurus: 26000,
    paymentId: 'p2',
    nowMs: closedAt.millisecondsSinceEpoch,
  );
  if (close.chargedKurus != 26000) {
    throw StateError('kalan beklenmedik: ${close.chargedKurus}');
  }
  d = {...d, ...close.update};
  return OrderModel.fromMap(d, id);
}

OrderModel _o({
  required String id,
  required DateTime closedAt,
  required List<Map<String, dynamic>> items,
  List<Map<String, dynamic>> payments = const [],
  String? paymentType,
  bool isPackage = false,
  String status = 'closed',
  String? tableId = 't1',
  DateTime? createdAt,
}) => OrderModel.fromMap({
  'status': status,
  'isPackage': isPackage,
  'tableId': tableId,
  'createdAt':
      (createdAt ?? closedAt.subtract(const Duration(minutes: 30)))
          .millisecondsSinceEpoch,
  'closedAt': closedAt.millisecondsSinceEpoch,
  'items': items,
  'payments': payments,
  if (paymentType != null) 'paymentType': paymentType,
}, id);

Map<String, dynamic> _item(String id, String name, num price, int qty) => {
  'id': id,
  'productId': 'p-$name',
  'productName': name,
  'unitPrice': price,
  'quantity': qty,
  'paidQuantity': qty,
};

Map<String, dynamic> _pay(
  String type,
  num amount,
  int at, {
  bool withLines = false,
}) => {
  'id': 'pay$at',
  'type': type,
  'amount': amount,
  'paidAt': at,
  'lines':
      withLines
          ? [
            {'itemId': 'x', 'quantity': 1, 'unitPrice': amount},
          ]
          : [],
};

void main() {
  final day = DateTime(2026, 12, 8);
  final start = day;
  final end = day.add(const Duration(days: 1));

  group('OrderSettlement', () {
    test('canlı hata kaydı: 200 nakit + 500 kart (satış 500) → 200/300', () {
      final o = _o(
        id: 'o1',
        closedAt: day.add(const Duration(hours: 13)),
        items: [_item('a', 'Tavuk', 200, 1), _item('b', 'Et', 150, 2)],
        payments: [_pay('cash', 200, 1), _pay('card', 500, 2, withLines: true)],
        paymentType: 'card',
      );
      final s = OrderSettlement.of(o);
      expect(s.totalKurus, 50000);
      expect(s.recordedKurus, 70000);
      expect(s.differenceKurus, 20000);
      expect(s.cashKurus, 20000);
      expect(s.cardKurus, 30000);
      expect(s.issue, SettlementIssue.overpaid);
    });

    test(
      'fiyat ezilmesi kaydı: tahsilat satıştan az → fark kapanış tipine',
      () {
        final o = _o(
          id: 'o2',
          closedAt: day.add(const Duration(hours: 14)),
          items: [_item('a', 'Tavuk', 120, 2)], // 240
          payments: [_pay('cash', 100, 1), _pay('card', 120, 2)], // 220
          paymentType: 'card',
        );
        final s = OrderSettlement.of(o);
        expect(s.cashKurus + s.cardKurus, s.totalKurus);
        expect(s.cashKurus, 10000);
        expect(s.cardKurus, 14000);
        expect(s.issue, SettlementIssue.underpaid);
      },
    );

    test('eski şema: payments yok, paymentType=card', () {
      final o = _o(
        id: 'o3',
        closedAt: day.add(const Duration(hours: 15)),
        items: [_item('a', 'Kola', 80, 2)],
        paymentType: 'card',
      );
      final s = OrderSettlement.of(o);
      expect(s.cardKurus, 16000);
      expect(s.cashKurus, 0);
      expect(s.hasIssue, isFalse);
    });

    test('tutarlı kayıt işaretlenmez', () {
      final o = _o(
        id: 'o4',
        closedAt: day.add(const Duration(hours: 15)),
        items: [_item('a', 'Kola', 80, 2)],
        payments: [_pay('cash', 60, 1), _pay('card', 100, 2)],
        paymentType: 'card',
      );
      final s = OrderSettlement.of(o);
      expect(s.hasIssue, isFalse);
      expect(s.cashKurus, 6000);
      expect(s.cardKurus, 10000);
    });
  });

  group('OrderSettlement ek kurallar', () {
    test(
      'fazlalık belgedeki SON kayıttan düşülür (cihaz saati kayık olsa da)',
      () {
        // Kart kaydı sonra yazıldı ama o cihazın saati geride.
        final o = _o(
          id: 'o5',
          closedAt: day.add(const Duration(hours: 16)),
          items: [_item('a', 'Tantuni', 270, 2)], // 540
          payments: [_pay('cash', 200, 9), _pay('card', 540, 1)],
          paymentType: 'card',
        );
        final s = OrderSettlement.of(o);
        expect(s.cashKurus, 20000);
        expect(s.cardKurus, 34000);
        expect(s.issue, SettlementIssue.overpaid);
      },
    );

    test('ödenmiş kalemin fiyatı sonradan değiştiyse işaretlenir', () {
      final o = _o(
        id: 'o6',
        closedAt: day.add(const Duration(hours: 17)),
        items: [_item('a', 'Tantuni', 120, 2)],
        payments: [
          {
            'id': 'p1',
            'type': 'cash',
            'amount': 100,
            'paidAt': 1,
            'lines': [
              {'itemId': 'a', 'quantity': 1, 'unitPrice': 100},
            ],
          },
          _pay('card', 120, 2),
        ],
        paymentType: 'card',
      );
      final s = OrderSettlement.of(o);
      expect(s.priceChanged, isTrue);
      expect(s.cashKurus + s.cardKurus, s.totalKurus);
      expect(
        OrderSettlement.of(
          _o(
            id: 'o7',
            closedAt: day.add(const Duration(hours: 17)),
            items: [_item('a', 'Kola', 80, 1)],
            payments: [
              {
                'id': 'p1',
                'type': 'cash',
                'amount': 80,
                'paidAt': 1,
                'lines': [
                  {'itemId': 'a', 'quantity': 1, 'unitPrice': 80},
                ],
              },
            ],
            paymentType: 'cash',
          ),
        ).priceChanged,
        isFalse,
      );
    });
  });

  group('SalesReport değişmezleri', () {
    final orders = <OrderModel>[
      _o(
        id: 'o1',
        closedAt: day.add(const Duration(hours: 12, minutes: 5)),
        items: [_item('a', 'Tavuk', 200, 1), _item('b', 'Et', 150, 2)],
        payments: [_pay('cash', 200, 1), _pay('card', 500, 2, withLines: true)],
        paymentType: 'card',
      ),
      _o(
        id: 'o2',
        closedAt: day.add(const Duration(hours: 19, minutes: 40)),
        items: [_item('c', 'tavuk ', 200, 3), _item('d', 'Ayran', 32.5, 2)],
        payments: [_pay('cash', 665, 3)],
        paymentType: 'cash',
        isPackage: true,
        tableId: '__package_1__',
      ),
      _o(
        id: 'o3',
        closedAt: day.add(const Duration(hours: 21)),
        items: [_item('e', 'Et', 150, 1)],
        paymentType: 'card',
      ),
      _o(
        id: 'o4',
        closedAt: day.add(const Duration(hours: 22)),
        items: [_item('f', 'Kola', 80, 2)],
        payments: [_pay('card', 100, 4)], // eksik kayıt
        paymentType: 'card',
      ),
      // Aralık dışı, açık, iptal ve tekrar eden belge: rapora girmemeli.
      _o(
        id: 'out',
        closedAt: end.add(const Duration(minutes: 1)),
        items: [_item('g', 'Et', 999, 1)],
        paymentType: 'cash',
      ),
      _o(
        id: 'open',
        status: 'open',
        closedAt: day.add(const Duration(hours: 10)),
        items: [_item('h', 'Et', 999, 1)],
      ),
      _o(
        id: 'cancel',
        status: 'cancelled',
        closedAt: day.add(const Duration(hours: 10)),
        items: [_item('i', 'Et', 999, 1)],
      ),
    ];
    orders.add(orders.first); // aynı belge iki kez

    final r = SalesReport.build(orders: orders, start: start, end: end);

    test('yalnızca aralıktaki kapalı ve tekil siparişler', () {
      expect(r.orderCount, 4);
    });

    test('Ciro = Nakit + Kart', () {
      expect(r.revenueKurus, 50000 + 66500 + 15000 + 16000);
      expect(r.cashKurus + r.cardKurus, r.revenueKurus);
    });

    test('Ciro = Masa + Paket', () {
      expect(r.tableKurus + r.packageKurus, r.revenueKurus);
      expect(r.packageKurus, 66500);
    });

    test('Ciro = Σ ürün tutarları ve adet = Σ ürün adetleri', () {
      expect(
        r.products.fold<int>(0, (s, p) => s + p.amountKurus),
        r.revenueKurus,
      );
      expect(r.products.fold<int>(0, (s, p) => s + p.quantity), r.itemCount);
      expect(r.itemCount, 1 + 2 + 3 + 2 + 1 + 2);
    });

    test('ürün adı büyük/küçük harf ve boşluktan bağımsız gruplanır', () {
      final tavuk = r.products.firstWhere(
        (p) => p.name.toLowerCase() == 'tavuk',
      );
      expect(tavuk.quantity, 4);
    });

    test('Ciro = Σ saatlik = Σ gün-içi = Σ günlük', () {
      expect(r.hourlyKurus.fold<int>(0, (s, v) => s + v), r.revenueKurus);
      expect(r.weekdayKurus.fold<int>(0, (s, v) => s + v), r.revenueKurus);
      expect(r.daily.fold<int>(0, (s, d) => s + d.amountKurus), r.revenueKurus);
      expect(r.daily.length, 1);
      expect(
        r.heatOrders.expand((e) => e).fold<int>(0, (s, v) => s + v),
        r.orderCount,
      );
    });

    test('mutabakat listesi hatalı kayıtları gösterir', () {
      expect(r.issues.map((s) => s.order.id).toSet(), {'o1', 'o4'});
      expect(r.recordedKurus - r.revenueKurus, 20000 - 6000);
    });

    test('masa bazlı toplam = ciro', () {
      expect(
        r.tables.fold<int>(0, (s, t) => s + t.amountKurus),
        r.revenueKurus,
      );
    });
  });

  group('Fiyatı değişmiş ama kayıtları tutarlı adisyon (data-r3-05)', () {
    final pc = _priceOverwrittenOrder(
      'pc1',
      day.add(const Duration(hours: 13)),
    );
    // Hem kayıt hatası hem fiyat değişikliği olan adisyon: issues'ta kalır.
    final overpaid = _o(
      id: 'ov1',
      closedAt: day.add(const Duration(hours: 14)),
      items: [_item('a', 'Tantuni', 120, 2)], // 240
      payments: [
        {
          'id': 'q1',
          'type': 'cash',
          'amount': 100,
          'paidAt': 1,
          'lines': [
            {'itemId': 'a', 'quantity': 1, 'unitPrice': 100},
          ],
        },
        _pay('card', 240, 2), // 340 kayıtlı
      ],
      paymentType: 'card',
    );
    final normal = _o(
      id: 'n1',
      closedAt: day.add(const Duration(hours: 15)),
      items: [_item('k', 'Kola', 80, 2)],
      payments: [_pay('cash', 160, 3)],
      paymentType: 'cash',
    );

    test('bayrak var, kayıt düzeltmesi yok; nakit/kart kayıtla aynı', () {
      final s = OrderSettlement.of(pc);
      expect(s.totalKurus, 36000);
      expect(s.recordedKurus, 36000);
      expect(s.priceChanged, isTrue);
      expect(s.hasIssue, isFalse);
      expect(s.cardKurus, 10000);
      expect(s.cashKurus, 26000);
      expect(s.cardKurus, s.recordedCardKurus);
      expect(s.cashKurus, s.recordedCashKurus);
    });

    test('priceChangedOnly yalnızca dengedeki adisyonları içerir', () {
      final r = SalesReport.build(
        orders: [pc, overpaid, normal],
        start: start,
        end: end,
      );
      expect(r.priceChangedOnly.map((s) => s.order.id).toList(), ['pc1']);
      expect(r.hasPriceChangedOnly, isTrue);
      // Kayıt düzeltmesi sayısı şişmez.
      expect(r.issues.map((s) => s.order.id).toList(), ['ov1']);
      expect(r.issues.single.priceChanged, isTrue);

      // Ciro / nakit / kart hesapları değişmez.
      expect(r.revenueKurus, 36000 + 24000 + 16000);
      expect(r.cashKurus + r.cardKurus, r.revenueKurus);
      expect(r.cardKurus, 10000 + 14000);
      expect(r.cashKurus, 26000 + 10000 + 16000);
      expect(
        r.products.fold<int>(0, (s, p) => s + p.amountKurus),
        r.revenueKurus,
      );
      final tantuni = r.products.firstWhere((p) => p.name == 'Tantuni');
      expect(tantuni.quantity, 3 + 2);
    });

    test('sorunsuz raporda iki liste de boş', () {
      final r = SalesReport.build(orders: [normal], start: start, end: end);
      expect(r.priceChangedOnly, isEmpty);
      expect(r.hasPriceChangedOnly, isFalse);
      expect(r.hasIssues, isFalse);
    });

    test('Z raporu metni: ayrı kısa not, "Kayıt düzeltmesi" yok', () {
      final r = SalesReport.build(orders: [pc, normal], start: start, end: end);
      final text =
          ZReportDialog(
            report: r,
            day: day,
            generatedAt: end.add(const Duration(hours: 1)),
          ).buildPlainText();
      expect(text, contains('NOT — Fiyat değişikliği: 1 adisyon'));
      expect(text, contains(priceChangedOnlyExplanation(1)));
      expect(text, isNot(contains('Kayıt düzeltmesi')));
      expect(text, isNot(contains(reconciliationExplanation)));

      final both = SalesReport.build(
        orders: [pc, overpaid, normal],
        start: start,
        end: end,
      );
      final bothText =
          ZReportDialog(
            report: both,
            day: day,
            generatedAt: end.add(const Duration(hours: 1)),
          ).buildPlainText();
      expect(bothText, contains('NOT — Kayıt düzeltmesi: 1 adisyon'));
      expect(bothText, contains(priceChangedExplanation(1)));
      expect(bothText, contains('NOT — Fiyat değişikliği: 1 adisyon'));
    });

    Future<void> pumpCard(WidgetTester tester, SalesReport r) {
      return tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ReconciliationCard(
                report: r,
                multiDay: false,
                tableName: (_, _) => 'Masa 1',
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('Mutabakat kartı: yalnızca fiyat değişikliği grubu', (
      tester,
    ) async {
      final r = SalesReport.build(orders: [pc, normal], start: start, end: end);
      await pumpCard(tester, r);
      expect(find.textContaining('Kayıt düzeltmesi'), findsNothing);
      expect(find.text(reconciliationExplanation), findsNothing);
      expect(find.text('Fiyat değişikliği: 1 adisyon'), findsOneWidget);
      expect(find.text(priceChangedOnlyExplanation(1)), findsOneWidget);

      await tester.tap(find.text('Adisyonları göster (1)'));
      await tester.pump();
      expect(find.text('Fiyat değişti'), findsOneWidget);
      expect(
        find.text('Tantuni: tahsilatta ₺100 → şimdi ₺120'),
        findsOneWidget,
      );
      // Dengedeki adisyonda "Gösterilen" / "Fark" / "Uyumlu" yazılmaz.
      expect(find.text('Gösterilen'), findsNothing);
      expect(find.text('Fark'), findsNothing);
      expect(find.text('Uyumlu'), findsNothing);
    });

    testWidgets('Mutabakat kartı: iki grup ayrı başlıklarla', (tester) async {
      final r = SalesReport.build(
        orders: [pc, overpaid, normal],
        start: start,
        end: end,
      );
      await pumpCard(tester, r);
      expect(find.text('Kayıt düzeltmesi: 1 adisyon'), findsOneWidget);
      expect(find.text(reconciliationExplanation), findsOneWidget);
      expect(find.text(priceChangedExplanation(1)), findsOneWidget);
      expect(find.text('Fiyat değişikliği: 1 adisyon'), findsOneWidget);
      expect(find.text('Adisyonları göster (1)'), findsNWidgets(2));
    });
  });

  test('ay boyunca günlük seri boş günleri de içerir', () {
    final mStart = DateTime(2026, 12, 1);
    final mEnd = DateTime(2027, 1, 1);
    final r = SalesReport.build(orders: const [], start: mStart, end: mEnd);
    expect(r.daily.length, 31);
    expect(r.revenueKurus, 0);
    expect(r.averageTicketKurus, 0);
  });

  test('openOrderFor: birden çok açık sipariş → en eski seçilir', () {
    final a = OrderModel.fromMap({
      'status': 'open',
      'tableId': 't1',
      'createdAt': 200,
    }, 'z');
    final b = OrderModel.fromMap({
      'status': 'open',
      'tableId': 't1',
      'createdAt': 100,
    }, 'y');
    final c = OrderModel.fromMap({
      'status': 'open',
      'tableId': 't2',
      'createdAt': 50,
    }, 'x');
    expect(
      OrderModel.openOrderFor([a, b, c], tableId: 't1', isPackage: false)?.id,
      'y',
    );
  });

  test(
    'asıl adisyon: sunucu açılış zamanı (openedAt) cihaz saatinden önce gelir',
    () {
      OrderModel open(String id, int createdAt, int? openedAt) =>
          OrderModel.fromMap({
            'status': 'open',
            'tableId': 't1',
            'isPackage': false,
            'createdAt': createdAt,
            if (openedAt != null) 'openedAt': openedAt,
            'items': <Map<String, dynamic>>[],
            'payments': <Map<String, dynamic>>[],
          }, id);
      // Y'nin cihaz saati geride (createdAt küçük) ama sunucuya SONRA yazıldı.
      final x = open('x', 1000, 5000);
      final y = open('y', 990, 5400);
      expect(
        OrderModel.openOrderFor([y, x], tableId: 't1', isPackage: false)!.id,
        'x',
      );
      // openedAt yoksa (eski kayıt) createdAt kullanılır.
      final a = open('a', 2000, null);
      final b = open('b', 1500, null);
      expect(
        OrderModel.openOrderFor([a, b], tableId: 't1', isPackage: false)!.id,
        'b',
      );
    },
  );

  test('iptal statüsü okunurken çökmez', () {
    final o = OrderModel.fromMap({'status': 'cancelled'}, 'c');
    expect(o.status, OrderStatus.cancelled);
  });
}
