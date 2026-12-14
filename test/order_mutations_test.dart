import 'package:flutter_test/flutter_test.dart';
import 'package:ticket_management_system/data/models/order_model.dart';
import 'package:ticket_management_system/data/repositories/order_mutations.dart';

/// Firestore'a hiç dokunmadan, transaction içinde çalışan para kurallarını
/// doğrular. Her test, transaction'ın okuduğu ham belgeyi taklit eder.
Map<String, dynamic> _order({
  String status = 'open',
  List<Map<String, dynamic>>? items,
  List<Map<String, dynamic>>? payments,
}) => {
  'status': status,
  'items':
      items ??
      [
        {
          'id': 'a',
          'productId': 'pA',
          'productName': 'Tavuk Dürüm',
          'unitPrice': 200,
          'quantity': 1,
          'paidQuantity': 0,
        },
        {
          'id': 'b',
          'productId': 'pB',
          'productName': 'Et Dürüm',
          'unitPrice': 150,
          'quantity': 2,
          'paidQuantity': 0,
        },
      ],
  'payments': payments ?? <Map<String, dynamic>>[],
};

/// Bir mutasyonun sonucunu belgeye uygular (tx.update taklidi).
Map<String, dynamic> _apply(
  Map<String, dynamic> data,
  Map<String, dynamic> update,
) => {...data, ...update};

int _paid(Map<String, dynamic> d) =>
    OrderMutations.paymentsTotalKurus(OrderMutations.readPayments(d));

int _total(Map<String, dynamic> d) =>
    OrderMutations.itemsTotalKurus(OrderMutations.readItems(d));

void main() {
  group('Canlıda görülen hata: manuel tutar + hesabı kapat', () {
    test('200 nakit alındıktan sonra kartla kapat SADECE kalan 300 alır', () {
      var d = _order(); // 200 + 2x150 = 500
      expect(_total(d), 50000);

      final cash = OrderMutations.payAmount(
        d,
        type: PaymentType.cash,
        amountKurus: 20000,
        paymentId: 'p1',
        nowMs: 1,
      );
      expect(cash.closed, isFalse);
      d = _apply(d, cash.update);

      final close = OrderMutations.closeRemaining(
        d,
        type: PaymentType.card,
        expectedKurus: 30000,
        paymentId: 'p2',
        nowMs: 2,
      );
      d = _apply(d, close.update);

      expect(close.chargedKurus, 30000);
      expect(_paid(d), 50000, reason: 'Nakit + Kart = Ciro olmalı');
      expect(d['status'], 'closed');
      for (final m in OrderMutations.readItems(d)) {
        expect(m['paidQuantity'], m['quantity']);
      }
    });

    test('manuel tutardan sonra kalem seçerek ödeme kalanı aşmaz', () {
      var d = _order();
      d = _apply(
        d,
        OrderMutations.payAmount(
          d,
          type: PaymentType.cash,
          amountKurus: 20000,
          paymentId: 'p1',
          nowMs: 1,
        ).update,
      );
      // Tüm kalemleri seç (500) — kalan sadece 300.
      final r = OrderMutations.payItems(
        d,
        type: PaymentType.card,
        selections: {'a': 1, 'b': 2},
        expectedKurus: 30000,
        paymentId: 'p2',
        nowMs: 2,
      );
      d = _apply(d, r.update);
      expect(r.chargedKurus, 30000);
      expect(r.closed, isTrue);
      expect(_paid(d), _total(d));
    });

    test('ekranda gösterilen tutar değiştiyse hiçbir şey yazılmaz', () {
      final d = _order();
      expect(
        () => OrderMutations.closeRemaining(
          d,
          type: PaymentType.cash,
          expectedKurus: 45000, // ekranda eski tutar
          paymentId: 'p',
          nowMs: 1,
        ),
        throwsA(
          isA<OrderException>().having(
            (e) => e.message,
            'message',
            contains('başka bir cihazda'),
          ),
        ),
      );
    });
  });

  group('Kalem bazlı tahsilat', () {
    test('kısmi ödeme sonra kalanı kapatma', () {
      var d = _order();
      final r1 = OrderMutations.payItems(
        d,
        type: PaymentType.cash,
        selections: {'b': 1},
        expectedKurus: 15000,
        paymentId: 'p1',
        nowMs: 1,
      );
      expect(r1.closed, isFalse);
      d = _apply(d, r1.update);
      expect(_paid(d), 15000);

      final r2 = OrderMutations.closeRemaining(
        d,
        type: PaymentType.card,
        expectedKurus: 35000,
        paymentId: 'p2',
        nowMs: 2,
      );
      d = _apply(d, r2.update);
      expect(r2.chargedKurus, 35000);
      expect(_paid(d), 50000);
      expect(d['status'], 'closed');
      expect(d['paymentType'], 'card');
    });

    test('kalan adetten fazla seçilemez', () {
      final d = _order();
      expect(
        () => OrderMutations.payItems(
          d,
          type: PaymentType.cash,
          selections: {'b': 3},
          expectedKurus: null,
          paymentId: 'p',
          nowMs: 1,
        ),
        throwsA(isA<OrderException>()),
      );
    });

    test('tamamı ödenmiş hesapta yeni tahsilat alınmaz', () {
      var d = _order(
        payments: [
          {'id': 'x', 'type': 'cash', 'amount': 500, 'paidAt': 1, 'lines': []},
        ],
      );
      expect(
        () => OrderMutations.payAmount(
          d,
          type: PaymentType.cash,
          amountKurus: 100,
          paymentId: 'p',
          nowMs: 2,
        ),
        throwsA(isA<OrderException>()),
      );
      // Kapat: ek tahsilat YAZMADAN kapanır.
      final c = OrderMutations.closeRemaining(
        d,
        type: PaymentType.card,
        expectedKurus: 0,
        paymentId: 'p',
        nowMs: 3,
      );
      d = _apply(d, c.update);
      expect(c.chargedKurus, 0);
      expect(_paid(d), 50000);
      expect(d['status'], 'closed');
    });
  });

  group('Manuel tutar', () {
    test('kalanı aşan tutar reddedilir', () {
      final d = _order();
      expect(
        () => OrderMutations.payAmount(
          d,
          type: PaymentType.cash,
          amountKurus: 50001,
          paymentId: 'p',
          nowMs: 1,
        ),
        throwsA(isA<OrderException>()),
      );
    });

    test('kalan kadar tutar hesabı kapatır ve kalemleri ödendi işaretler', () {
      var d = _order();
      final r = OrderMutations.payAmount(
        d,
        type: PaymentType.card,
        amountKurus: 50000,
        paymentId: 'p',
        nowMs: 1,
      );
      d = _apply(d, r.update);
      expect(r.closed, isTrue);
      expect(d['status'], 'closed');
      expect(
        OrderMutations.readItems(
          d,
        ).every((m) => m['paidQuantity'] == m['quantity']),
        isTrue,
      );
    });

    test('kuruşlu tutarlar double hatası olmadan toplanır', () {
      var d = _order(
        items: [
          {
            'id': 'k',
            'productId': 'p',
            'productName': 'Ayran',
            'unitPrice': 0.1,
            'quantity': 3,
            'paidQuantity': 0,
          },
        ],
      );
      expect(_total(d), 30);
      d = _apply(
        d,
        OrderMutations.payAmount(
          d,
          type: PaymentType.cash,
          amountKurus: 10,
          paymentId: 'p1',
          nowMs: 1,
        ).update,
      );
      final c = OrderMutations.closeRemaining(
        d,
        type: PaymentType.cash,
        expectedKurus: 20,
        paymentId: 'p2',
        nowMs: 2,
      );
      expect(c.chargedKurus, 20);
    });
  });

  group('Ürün ekleme / adet', () {
    test('aynı ürün aynı fiyat → adet artar', () {
      final d = _order();
      final u = OrderMutations.addProduct(
        d,
        productId: 'pA',
        productName: 'Tavuk Dürüm',
        unitPrice: 200,
        newLineId: 'new',
        nowMs: 1,
      );
      final items = (u['items'] as List).cast<Map<String, dynamic>>();
      expect(items.length, 2);
      expect(items.firstWhere((m) => m['id'] == 'a')['quantity'], 2);
    });

    test('fiyat değiştiyse eski satırın fiyatı EZİLMEZ, yeni satır açılır', () {
      final d = _order(
        items: [
          {
            'id': 'a',
            'productId': 'pA',
            'productName': 'Tavuk Dürüm',
            'unitPrice': 200,
            'quantity': 1,
            'paidQuantity': 1,
          },
        ],
        payments: [
          {'id': 'x', 'type': 'cash', 'amount': 200, 'paidAt': 1, 'lines': []},
        ],
      );
      final u = OrderMutations.addProduct(
        d,
        productId: 'pA',
        productName: 'Tavuk Dürüm',
        unitPrice: 240,
        newLineId: 'new',
        nowMs: 2,
      );
      final items = (u['items'] as List).cast<Map<String, dynamic>>();
      expect(items.length, 2);
      expect(items.firstWhere((m) => m['id'] == 'a')['unitPrice'], 200);
      expect(items.firstWhere((m) => m['id'] == 'new')['unitPrice'], 240);
    });

    test('ödenmiş adedin altına düşülemez', () {
      final d = _order(
        items: [
          {
            'id': 'a',
            'productId': 'pA',
            'productName': 'Tavuk Dürüm',
            'unitPrice': 200,
            'quantity': 2,
            'paidQuantity': 2,
          },
        ],
      );
      expect(
        () => OrderMutations.changeItemQuantity(
          d,
          itemId: 'a',
          delta: -1,
          nowMs: 1,
        ),
        throwsA(isA<OrderException>()),
      );
    });

    test('tahsil edilen tutarın altına düşülemez', () {
      final d = _order(
        payments: [
          {'id': 'x', 'type': 'cash', 'amount': 400, 'paidAt': 1, 'lines': []},
        ],
      );
      // 500 → 350 olur; 400 tahsil edilmiş.
      expect(
        () => OrderMutations.changeItemQuantity(
          d,
          itemId: 'b',
          delta: -1,
          nowMs: 2,
        ),
        throwsA(isA<OrderException>()),
      );
    });

    test('0 adete inen satır silinir', () {
      final d = _order();
      final u = OrderMutations.changeItemQuantity(
        d,
        itemId: 'a',
        delta: -1,
        nowMs: 1,
      );
      final items = (u['items'] as List).cast<Map<String, dynamic>>();
      expect(items.any((m) => m['id'] == 'a'), isFalse);
    });

    test('son kalem silinen boş adisyon iz bırakarak iptal olur', () {
      final d = _order(
        items: [
          {
            'id': 'a',
            'productId': 'pA',
            'productName': 'Kola',
            'unitPrice': 80,
            'quantity': 1,
            'paidQuantity': 0,
          },
        ],
      );
      final u = OrderMutations.changeItemQuantity(
        d,
        itemId: 'a',
        delta: -1,
        nowMs: 5,
      );
      expect(u['status'], 'cancelled');
      expect(u['cancelReason'], 'empty');
    });

    test('paket notu olan boş adisyon iptal edilmez', () {
      final d = {
        ..._order(
          items: [
            {
              'id': 'a',
              'productId': 'pA',
              'productName': 'Kola',
              'unitPrice': 80,
              'quantity': 1,
              'paidQuantity': 0,
            },
          ],
        ),
        'customerNote': 'Ahmet Bey, 0555',
      };
      final u = OrderMutations.changeItemQuantity(
        d,
        itemId: 'a',
        delta: -1,
        nowMs: 5,
      );
      expect(u.containsKey('status'), isFalse);
    });

    test('kapalı/iptal adisyona ürün eklenmez', () {
      for (final status in ['closed', 'cancelled']) {
        expect(
          () => OrderMutations.addProduct(
            _order(status: status),
            productId: 'pA',
            productName: 'x',
            unitPrice: 1,
            newLineId: 'n',
            nowMs: 1,
          ),
          throwsA(isA<OrderException>()),
        );
      }
    });
  });

  group('Çift tahsilat koruması', () {
    test('aynı tahsilat kimliğiyle yeniden deneme ikinci kayıt yazmaz', () {
      var doc = _order(); // 500 TL
      final first = OrderMutations.payAmount(
        doc,
        type: PaymentType.cash,
        amountKurus: 20000,
        paymentId: 'p1',
        nowMs: 1,
      );
      doc = _apply(doc, first.update);
      final retry = OrderMutations.payAmount(
        doc,
        type: PaymentType.cash,
        amountKurus: 20000,
        paymentId: 'p1',
        nowMs: 2,
      );
      expect(retry.update, isEmpty);
      expect(retry.chargedKurus, 20000);
      expect(
        OrderMutations.paymentsTotalKurus(OrderMutations.readPayments(doc)),
        20000,
      );
    });

    test('kapanmış adisyonda aynı kimlikle kapatma tekrarı hata vermez', () {
      var doc = _order();
      final r = OrderMutations.closeRemaining(
        doc,
        type: PaymentType.card,
        expectedKurus: 50000,
        paymentId: 'c1',
        nowMs: 1,
      );
      doc = _apply(doc, r.update);
      expect(doc['status'], 'closed');
      final again = OrderMutations.closeRemaining(
        doc,
        type: PaymentType.card,
        expectedKurus: 50000,
        paymentId: 'c1',
        nowMs: 2,
      );
      expect(again.update, isEmpty);
      expect(again.chargedKurus, 50000);
    });

    test('ekrandaki kalan değiştiyse manuel tutar yazılmaz', () {
      var doc = _order(); // 500 TL
      doc = _apply(
        doc,
        OrderMutations.payAmount(
          doc,
          type: PaymentType.cash,
          amountKurus: 20000,
          paymentId: 'p1',
          nowMs: 1,
        ).update,
      );
      // Kasiyer bağlantı hatası sanıp aynı tutarı tekrar giriyor; ekranı hâlâ
      // eski kalanı (500) gösteriyor → reddedilmeli.
      expect(
        () => OrderMutations.payAmount(
          doc,
          type: PaymentType.cash,
          amountKurus: 20000,
          paymentId: 'p2',
          nowMs: 2,
          expectedRemainingKurus: 50000,
        ),
        throwsA(isA<OrderException>()),
      );
      // Güncel kalan (300) ile ise kabul edilir.
      final ok = OrderMutations.payAmount(
        doc,
        type: PaymentType.cash,
        amountKurus: 10000,
        paymentId: 'p3',
        nowMs: 3,
        expectedRemainingKurus: 30000,
      );
      expect(ok.chargedKurus, 10000);
    });
  });

  group('İptal', () {
    test('tahsilat alınmış adisyon iptal edilemez', () {
      final d = _order(
        payments: [
          {'id': 'x', 'type': 'cash', 'amount': 100, 'paidAt': 1, 'lines': []},
        ],
      );
      expect(
        () => OrderMutations.cancel(d, nowMs: 2),
        throwsA(isA<OrderException>()),
      );
    });

    test('tahsilatsız adisyon iptal edilir', () {
      final u = OrderMutations.cancel(_order(), nowMs: 2);
      expect(u['status'], 'cancelled');
    });
  });

  group('Tekrar deneme koruması (ürün / adet)', () {
    test('aynı işlem kimliğiyle ürün ekleme ikinci kez uygulanmaz', () {
      var d = _order();
      final u1 = OrderMutations.addProduct(
        d,
        productId: 'pA',
        productName: 'Tavuk Dürüm',
        unitPrice: 200,
        quantity: 2,
        newLineId: 'n1',
        nowMs: 10,
        opId: 'op-1',
      );
      d = _apply(d, u1);
      expect(OrderMutations.readItems(d).first['quantity'], 3);
      // Commit yanıtı kayboldu, SDK aynı işlemi yeniden çalıştırdı.
      final u2 = OrderMutations.addProduct(
        d,
        productId: 'pA',
        productName: 'Tavuk Dürüm',
        unitPrice: 200,
        quantity: 2,
        newLineId: 'n1',
        nowMs: 11,
        opId: 'op-1',
      );
      expect(u2, isEmpty);
      expect(OrderMutations.readItems(_apply(d, u2)).first['quantity'], 3);
    });

    test('aynı kimlikle adet azaltma tekrar uygulanmaz (iptal sonrası da)', () {
      var d = _order(
        items: [
          {
            'id': 'a',
            'productId': 'pA',
            'productName': 'Kola',
            'unitPrice': 80,
            'quantity': 1,
            'paidQuantity': 0,
          },
        ],
      );
      final u1 = OrderMutations.changeItemQuantity(
        d,
        itemId: 'a',
        delta: -1,
        nowMs: 5,
        opId: 'op-9',
      );
      d = _apply(d, u1);
      expect(d['status'], 'cancelled');
      // Yeniden deneme: hata fırlatmadan hiçbir şey yapmaz.
      final u2 = OrderMutations.changeItemQuantity(
        d,
        itemId: 'a',
        delta: -1,
        nowMs: 6,
        opId: 'op-9',
      );
      expect(u2, isEmpty);
    });

    test('farklı kimlikler ayrı ayrı uygulanır; liste sınırlı kalır', () {
      var d = _order();
      for (var i = 0; i < OrderMutations.appliedOpsLimit + 5; i++) {
        d = _apply(
          d,
          OrderMutations.changeItemQuantity(
            d,
            itemId: 'b',
            delta: 1,
            nowMs: i,
            opId: 'op-$i',
          ),
        );
      }
      final b = OrderMutations.readItems(d).firstWhere((m) => m['id'] == 'b');
      expect(b['quantity'], 2 + OrderMutations.appliedOpsLimit + 5);
      expect((d['appliedOps'] as List).length, OrderMutations.appliedOpsLimit);
      expect(
        (d['appliedOps'] as List).last,
        'op-${OrderMutations.appliedOpsLimit + 4}',
      );
    });
  });

  group('Eski kayıt: kalemleri silinmiş ama tahsilatı duran adisyon', () {
    Map<String, dynamic> leftover() => _order(
      items: [],
      payments: [
        {'id': 'x', 'type': 'card', 'amount': 200, 'paidAt': 1, 'lines': []},
      ],
    );

    test(
      'yeni ürün eklenemez (önceki müşterinin parası yeni hesaba geçmesin)',
      () {
        expect(
          () => OrderMutations.addProduct(
            leftover(),
            productId: 'pA',
            productName: 'Tavuk Dürüm',
            unitPrice: 200,
            newLineId: 'n',
            nowMs: 2,
          ),
          throwsA(isA<OrderException>()),
        );
      },
    );

    test('yeni tahsilat almadan kapatılabilir', () {
      final r = OrderMutations.closeRemaining(
        leftover(),
        type: PaymentType.cash,
        expectedKurus: 0,
        paymentId: 'c1',
        nowMs: 3,
      );
      expect(r.chargedKurus, 0);
      expect(r.update['status'], 'closed');
      expect(r.update['paymentType'], 'card');
      expect(OrderMutations.readPayments(r.update).length, 1);
    });

    test('kalemsiz VE tahsilatsız adisyon kapatılamaz', () {
      expect(
        () => OrderMutations.closeRemaining(
          _order(items: []),
          type: PaymentType.cash,
          expectedKurus: 0,
          paymentId: 'c1',
          nowMs: 3,
        ),
        throwsA(isA<OrderException>()),
      );
    });
  });

  group('Kalem bazlı tahsilat ek korumalar', () {
    test(
      'ekrandaki kalan farklıysa (yanıtı kaybolmuş tahsilat) reddedilir',
      () {
        var d = _order(); // 500
        final first = OrderMutations.payItems(
          d,
          type: PaymentType.card,
          selections: {'b': 1},
          expectedKurus: 15000,
          expectedRemainingKurus: 50000,
          paymentId: 'p1',
          nowMs: 1,
        );
        d = _apply(d, first.update);
        // Kasiyer hata gördü, aynı seçimi yeni kimlikle tekrar gönderiyor.
        expect(
          () => OrderMutations.payItems(
            d,
            type: PaymentType.card,
            selections: {'b': 1},
            expectedKurus: 15000,
            expectedRemainingKurus: 50000,
            paymentId: 'p2',
            nowMs: 2,
          ),
          throwsA(isA<OrderException>()),
        );
        expect(_paid(d), 15000);
      },
    );

    test('tüm adetler ödenmiş görünse de para eksikse adisyon kapanmaz', () {
      // Eski fiyat ezilmesi: 1 adet 100'den ödendi, fiyat 120 oldu.
      final d = _order(
        items: [
          {
            'id': 'a',
            'productId': 'pA',
            'productName': 'Tantuni',
            'unitPrice': 120,
            'quantity': 2,
            'paidQuantity': 1,
          },
        ],
        payments: [
          {
            'id': 'x',
            'type': 'cash',
            'amount': 100,
            'paidAt': 1,
            'lines': [
              {'itemId': 'a', 'quantity': 1, 'unitPrice': 100},
            ],
          },
        ],
      );
      final r = OrderMutations.payItems(
        d,
        type: PaymentType.card,
        selections: {'a': 1},
        expectedKurus: 12000,
        paymentId: 'p1',
        nowMs: 2,
      );
      expect(r.closed, isFalse);
      expect(r.update.containsKey('status'), isFalse);
      final after = _apply(d, r.update);
      expect(_total(after) - _paid(after), 2000);
    });
  });

  group('Tutar biçimi', () {
    test('hata mesajları ekranla aynı biçimde (binlik ayraç)', () {
      expect(OrderMutations.tl(500), '₺5');
      expect(OrderMutations.tl(125050), '₺1.250,50');
      expect(OrderMutations.tl(100000000), '₺1.000.000');
      expect(OrderMutations.tl(-12345), '-₺123,45');
    });
  });

  group('Son inceleme: ek korumalar', () {
    test(
      'fazla tahsilatlı (kalemli) eski adisyona ürün eklenemez / artırılamaz',
      () {
        final d = _order(
          payments: [
            {
              'id': 'x',
              'type': 'cash',
              'amount': 600,
              'paidAt': 1,
              'lines': [],
            },
          ],
        ); // kalemler 500, tahsilat 600
        expect(
          () => OrderMutations.addProduct(
            d,
            productId: 'pA',
            productName: 'Tavuk Dürüm',
            unitPrice: 200,
            newLineId: 'n',
            nowMs: 2,
          ),
          throwsA(isA<OrderException>()),
        );
        expect(
          () => OrderMutations.changeItemQuantity(
            d,
            itemId: 'b',
            delta: 1,
            nowMs: 2,
          ),
          throwsA(isA<OrderException>()),
        );
      },
    );

    test('satır id bilinmiyorsa ürün + fiyat anahtarıyla bulunur', () {
      final d = _order();
      final u = OrderMutations.changeItemQuantity(
        d,
        productId: 'pB',
        unitPrice: 150,
        delta: -1,
        nowMs: 3,
        opId: 'k1',
      );
      final b = OrderMutations.readItems(
        _apply(d, u),
      ).firstWhere((m) => m['id'] == 'b');
      expect(b['quantity'], 1);
      expect(
        () => OrderMutations.changeItemQuantity(
          d,
          productId: 'pB',
          unitPrice: 999,
          delta: -1,
          nowMs: 3,
        ),
        throwsA(isA<OrderException>()),
      );
    });

    test('tahsilatsız kapanış (kalan 0) yeniden denemede hata vermez', () {
      var d = _order(
        items: [],
        payments: [
          {'id': 'x', 'type': 'card', 'amount': 200, 'paidAt': 1, 'lines': []},
        ],
      );
      final r1 = OrderMutations.closeRemaining(
        d,
        type: PaymentType.cash,
        expectedKurus: 0,
        paymentId: 'close-1',
        nowMs: 5,
      );
      d = _apply(d, r1.update);
      expect(d['status'], 'closed');
      final r2 = OrderMutations.closeRemaining(
        d,
        type: PaymentType.cash,
        expectedKurus: 0,
        paymentId: 'close-1',
        nowMs: 6,
      );
      expect(r2.update, isEmpty);
      expect(r2.chargedKurus, 0);
    });

    test('iptal yeniden denemede hata vermez', () {
      var d = _order();
      d = _apply(d, OrderMutations.cancel(d, nowMs: 1, opId: 'c-1'));
      expect(d['status'], 'cancelled');
      expect(OrderMutations.cancel(d, nowMs: 2, opId: 'c-1'), isEmpty);
    });
  });
}
