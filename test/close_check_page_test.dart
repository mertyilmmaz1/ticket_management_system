import 'dart:async';
import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:ticket_management_system/core/providers/app_providers.dart';
import 'package:ticket_management_system/core/router/app_router.dart';
import 'package:ticket_management_system/core/theme/app_theme.dart';
import 'package:ticket_management_system/data/models/order_item_model.dart';
import 'package:ticket_management_system/data/models/order_model.dart';
import 'package:ticket_management_system/data/models/order_payment_model.dart';
import 'package:ticket_management_system/data/repositories/order_repository.dart';
import 'package:ticket_management_system/features/adisyon/presentation/close_check_page.dart';

// Hesap / tahsilat ekranı (CloseCheckPage) davranış ve yerleşim testleri.
// Firebase gerektirmez: OrderRepository sahte bir uygulama ile değiştirilir.

/// Repository çağrılarını kaydeden sahte uygulama.
class _FakeOrderRepository implements OrderRepository {
  _FakeOrderRepository(OrderModel order) : _order = order {
    _ctrl.add(order);
  }

  final OrderModel _order;
  final _ctrl = StreamController<OrderModel?>.broadcast(sync: true);

  /// Bir sonraki tahsilat çağrısında fırlatılacak hata (null: başarılı).
  Object? nextError;

  final List<Map<String, Object?>> calls = [];

  @override
  Stream<OrderModel?> streamOrder(String tenantId, String orderId) async* {
    yield _order;
    yield* _ctrl.stream;
  }

  Future<PartialPaymentResult> _answer(PartialPaymentResult ok) {
    final e = nextError;
    nextError = null;
    if (e != null) return Future.error(e);
    return Future.value(ok);
  }

  @override
  Future<PartialPaymentResult> closeOrder(
    String tenantId,
    String orderId,
    PaymentType paymentType, {
    double? expectedAmount,
  }) {
    calls.add({
      'op': 'closeOrder',
      'type': paymentType,
      'expectedAmount': expectedAmount,
    });
    return _answer(const PartialPaymentResult(amount: 0, orderClosed: true));
  }

  @override
  Future<PartialPaymentResult> recordPartialPayment(
    String tenantId,
    String orderId, {
    required PaymentType paymentType,
    required Map<String, int> selections,
    double? expectedAmount,
    double? expectedRemaining,
  }) {
    calls.add({
      'op': 'recordPartialPayment',
      'selections': selections,
      'expectedAmount': expectedAmount,
      'expectedRemaining': expectedRemaining,
    });
    return _answer(
      PartialPaymentResult(amount: expectedAmount ?? 0, orderClosed: false),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _t0 = DateTime(2026, 12, 13, 12, 30);

OrderItemModel _item(String id, String name, double price, int qty) =>
    OrderItemModel(
      id: id,
      productId: 'p_$id',
      productName: name,
      unitPrice: price,
      quantity: qty,
    );

OrderPaymentModel _payment(double amount, PaymentType type) =>
    OrderPaymentModel(id: 'pay1', type: type, amount: amount, paidAt: _t0);

/// Gerçek yazı ölçüleri için Flutter SDK'daki Roboto yüklenir (bulunursa);
/// bulunamazsa test fontu (her karakter 1em, daha geniş) kullanılır.
Future<void> _loadRobotoIfAvailable() async {
  Directory? dir = File(Platform.resolvedExecutable).parent;
  for (var i = 0; i < 6 && dir != null; i++) {
    final fonts = Directory('${dir.path}/material_fonts');
    if (fonts.existsSync()) {
      final loader = FontLoader('Roboto');
      for (final f in fonts.listSync().whereType<File>()) {
        final name = f.uri.pathSegments.last;
        if (name.startsWith('Roboto-') &&
            name.endsWith('.ttf') &&
            !name.contains('Italic')) {
          final bytes = f.readAsBytesSync();
          loader.addFont(Future.value(ByteData.view(bytes.buffer)));
        }
      }
      await loader.load();
      return;
    }
    final parent = dir.parent;
    dir = parent.path == dir.path ? null : parent;
  }
}

Future<_FakeOrderRepository> _pumpPage(
  WidgetTester tester,
  OrderModel order, {
  Size size = const Size(1024, 768),
  double textScale = 1.0,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final repo = _FakeOrderRepository(order);
  final router = GoRouter(
    initialLocation: AppRouter.closeCheck,
    routes: [
      GoRoute(
        path: AppRouter.home,
        builder: (_, _) => const Scaffold(body: Text('MASALAR')),
      ),
      GoRoute(
        path: AppRouter.closeCheck,
        builder:
            (_, _) => CloseCheckPage(
              orderId: order.id,
              total: order.total,
              tableName: 'Masa 4',
            ),
      ),
    ],
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        tenantIdProvider.overrideWith((ref) => 'tenant1'),
        orderRepositoryProvider.overrideWithValue(repo),
      ],
      child: MaterialApp.router(
        theme: AppTheme.light,
        routerConfig: router,
        builder:
            (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!,
            ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return repo;
}

/// '₺' içeren ya da ödeme yöntemini gösteren hiçbir yazı "…" ile kesilmemiş
/// ve yatayda kırpılmamış olmalı.
void _expectMoneyNotTruncated(WidgetTester tester) {
  final paragraphs = tester.renderObjectList<RenderParagraph>(
    find.byType(RichText),
  );
  var checked = 0;
  for (final p in paragraphs) {
    final text = p.text.toPlainText();
    final isMoney =
        text.contains('₺') || text.contains('Nakit') || text.contains('Kart');
    if (!isMoney || !p.hasSize) continue;
    checked++;
    expect(p.didExceedMaxLines, isFalse, reason: 'kesildi: "$text"');
    expect(
      p.textSize.width,
      lessThanOrEqualTo(p.size.width + 0.5),
      reason: 'yatayda kırpıldı: "$text"',
    );
  }
  expect(checked, greaterThan(0));
}

void main() {
  setUpAll(_loadRobotoIfAvailable);

  group('Kalemsiz ama tahsilatlı eski adisyon', () {
    final leftover = OrderModel(
      id: 'o1',
      tableId: 't4',
      status: OrderStatus.open,
      createdAt: _t0,
      payments: [_payment(200, PaymentType.card)],
    );

    for (final size in const [Size(1024, 768), Size(375, 812)]) {
      testWidgets('çökmez, Kalan ₺0 + açıklama + tek "Adisyonu Kapat" '
          '(${size.width.toInt()}x${size.height.toInt()})', (tester) async {
        final repo = await _pumpPage(tester, leftover, size: size);
        expect(tester.takeException(), isNull);

        expect(find.text('Adisyonu Kapat'), findsOneWidget);
        expect(
          find.textContaining(
            'Önceki tahsilat: ₺200. Yeni tahsilat alınmadan kapatılacak; '
            'tutar raporda Mutabakat altında görünür.',
          ),
          findsOneWidget,
        );
        // Kalan hücresi ₺0.
        expect(find.text('Kalan'), findsWidgets);
        expect(find.text('₺0'), findsWidgets);
        // Ödeme yöntemi / manuel tutar / ürün ekleyin paneli yok.
        expect(find.text('Ödeme Yöntemi'), findsNothing);
        expect(find.text('Nakit'), findsNothing);
        expect(find.text('Manuel Tutar'), findsNothing);
        expect(find.textContaining('önce adisyona ürün ekleyin'), findsNothing);
        expect(find.textContaining('Tüm Hesabı Kapat'), findsNothing);

        await tester.tap(find.text('Adisyonu Kapat'));
        await tester.pumpAndSettle();
        expect(repo.calls, hasLength(1));
        expect(repo.calls.single['op'], 'closeOrder');
        expect(repo.calls.single['expectedAmount'], 0.0);
        // Kapandı → masalara dönüldü.
        expect(find.text('MASALAR'), findsOneWidget);
      });
    }

    testWidgets('kalemsiz ve tahsilatsız adisyonda kapatma sunulmaz', (
      tester,
    ) async {
      final empty = OrderModel(
        id: 'o2',
        status: OrderStatus.open,
        createdAt: _t0,
      );
      await _pumpPage(tester, empty);
      expect(find.text('Adisyonu Kapat'), findsNothing);
      expect(find.textContaining('önce adisyona ürün ekleyin'), findsWidgets);
    });
  });

  group('Kalan ₺0 olan açık adisyonda bant doğru durumu anlatır', () {
    const stuckPaid = 'tahsil edilmiş ama hesap açık kalmış';

    Future<void> expectClosesWithoutPayment(
      WidgetTester tester,
      _FakeOrderRepository repo,
      String label,
    ) async {
      // Ödeme yöntemi / manuel tutar yok; tek kapatma butonu.
      expect(find.text('Ödeme Yöntemi'), findsNothing);
      expect(find.text('Manuel Tutar'), findsNothing);
      expect(find.textContaining('Tüm Hesabı Kapat'), findsNothing);
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      expect(repo.calls, hasLength(1));
      expect(repo.calls.single['op'], 'closeOrder');
      expect(repo.calls.single['expectedAmount'], 0.0);
      expect(find.text('MASALAR'), findsOneWidget);
    }

    for (final size in const [Size(1024, 768), Size(375, 812)]) {
      final tag = '${size.width.toInt()}x${size.height.toInt()}';

      testWidgets('₺0 ikram, tahsilat yok ($tag)', (tester) async {
        final order = OrderModel(
          id: 'z1',
          tableId: 't4',
          status: OrderStatus.open,
          createdAt: _t0,
          items: [_item('c', 'Çay', 0, 2)],
        );
        final repo = await _pumpPage(tester, order, size: size);
        expect(tester.takeException(), isNull);
        expect(
          find.text(
            'Adisyon tutarı ₺0 (ikram). Tahsilat alınmadan kapatılacak.',
          ),
          findsOneWidget,
        );
        expect(find.textContaining(stuckPaid), findsNothing);
        expect(find.text('Adisyonu Kapat'), findsOneWidget);
        expect(find.text('Hesabı Kapat'), findsNothing);
        await expectClosesWithoutPayment(tester, repo, 'Adisyonu Kapat');
      });

      testWidgets('kalemli, tahsilat toplamı aşıyor ($tag)', (tester) async {
        final order = OrderModel(
          id: 'z2',
          tableId: 't4',
          status: OrderStatus.open,
          createdAt: _t0,
          items: [_item('a', 'Tantuni', 100, 2)], // ₺200
          payments: [_payment(250, PaymentType.card)],
        );
        final repo = await _pumpPage(tester, order, size: size);
        expect(tester.takeException(), isNull);
        expect(
          find.text(
            'Bu adisyonda tahsilat hesap toplamını ₺50 aşıyor (eski sürüm '
            'kaydı). Yeni tahsilat alınmadan kapatılacak; fark raporda '
            'Mutabakat altında görünür.',
          ),
          findsOneWidget,
        );
        expect(find.textContaining(stuckPaid), findsNothing);
        expect(find.text('Adisyonu Kapat'), findsOneWidget);
        await expectClosesWithoutPayment(tester, repo, 'Adisyonu Kapat');
      });

      testWidgets('tamamı tahsil edilmiş ama açık ($tag)', (tester) async {
        final order = OrderModel(
          id: 'z3',
          tableId: 't4',
          status: OrderStatus.open,
          createdAt: _t0,
          items: [_item('a', 'Tantuni', 100, 2)], // ₺200
          payments: [_payment(200, PaymentType.cash)],
        );
        final repo = await _pumpPage(tester, order, size: size);
        expect(tester.takeException(), isNull);
        expect(
          find.textContaining('Bu adisyonun tamamı (₺200) $stuckPaid'),
          findsOneWidget,
        );
        expect(find.textContaining('(ikram)'), findsNothing);
        expect(find.text('Hesabı Kapat'), findsOneWidget);
        await expectClosesWithoutPayment(tester, repo, 'Hesabı Kapat');
      });
    }
  });

  group('Seçili kalem tahsilatı (money-02)', () {
    final order = OrderModel(
      id: 'o3',
      tableId: 't4',
      status: OrderStatus.open,
      createdAt: _t0,
      items: [_item('a', 'Tantuni', 320, 4)],
    );

    Future<void> select2(WidgetTester tester) async {
      await tester.tap(find.byTooltip('Artır'));
      await tester.pump();
      await tester.tap(find.byTooltip('Artır'));
      await tester.pump();
      expect(find.text('2/4'), findsOneWidget);
    }

    testWidgets('ekranda görülen kalan expectedRemaining olarak gönderilir', (
      tester,
    ) async {
      final repo = await _pumpPage(tester, order);
      await select2(tester);
      await tester.tap(find.text('Seçilenleri Al · Nakit'));
      await tester.pumpAndSettle();
      final call = repo.calls.single;
      expect(call['op'], 'recordPartialPayment');
      expect(call['selections'], {'a': 2});
      expect(call['expectedAmount'], 640.0);
      expect(call['expectedRemaining'], 1280.0);
    });

    testWidgets('sonucu belirsiz hatada seçimler temizlenir ve uyarılır', (
      tester,
    ) async {
      final repo = await _pumpPage(tester, order);
      await select2(tester);
      repo.nextError = FirebaseException(
        plugin: 'cloud_firestore',
        code: 'unavailable',
      );
      await tester.tap(find.text('Seçilenleri Al · Nakit'));
      await tester.pumpAndSettle();

      expect(find.text('Tahsilat sonucu doğrulanamadı'), findsOneWidget);
      expect(find.textContaining('kaydedilmiş olabilir'), findsOneWidget);
      await tester.tap(find.text('Anladım, kontrol edeceğim'));
      await tester.pumpAndSettle();

      expect(find.text('0/4'), findsOneWidget);
      expect(find.text('Seçilenleri Al · Nakit'), findsNothing);
      expect(find.text('Hesabı Nakit ile Kapat'), findsOneWidget);
    });

    testWidgets('bilinmeyen hata da belirsiz sayılır', (tester) async {
      final repo = await _pumpPage(tester, order);
      await select2(tester);
      repo.nextError = TimeoutException('zaman aşımı');
      await tester.tap(find.text('Seçilenleri Al · Nakit'));
      await tester.pumpAndSettle();
      expect(find.text('Tahsilat sonucu doğrulanamadı'), findsOneWidget);
      await tester.tap(find.text('Anladım, kontrol edeceğim'));
      await tester.pumpAndSettle();
      expect(find.text('0/4'), findsOneWidget);
    });

    testWidgets('iş kuralı reddinde seçimler korunur', (tester) async {
      final repo = await _pumpPage(tester, order);
      await select2(tester);
      repo.nextError = const OrderException(
        '"Tantuni" için en fazla 1 adet tahsil edilebilir.',
      );
      await tester.tap(find.text('Seçilenleri Al · Nakit'));
      await tester.pumpAndSettle();
      expect(find.text('Tahsilat sonucu doğrulanamadı'), findsNothing);
      expect(find.textContaining('en fazla 1 adet'), findsOneWidget);
      expect(find.text('2/4'), findsOneWidget);
    });

    testWidgets('hesap başka cihazda değiştiyse uyarı + seçim sıfırlanır', (
      tester,
    ) async {
      final repo = await _pumpPage(tester, order);
      await select2(tester);
      repo.nextError = const OrderException(
        'Hesap başka bir cihazda değişti. Güncel kalan tutar ₺640. '
        'Lütfen tutarı kontrol edip tekrar deneyin.',
      );
      await tester.tap(find.text('Seçilenleri Al · Nakit'));
      await tester.pumpAndSettle();
      expect(find.text('Hesap başka bir cihazda değişti'), findsOneWidget);
      await tester.tap(find.text('Anladım, kontrol edeceğim'));
      await tester.pumpAndSettle();
      expect(find.text('0/4'), findsOneWidget);
    });
  });

  group('Tutarlar kesilmez (ui-2)', () {
    // Kalan ₺13.130,44; seçili kalemler kalanı aşar → "Önceki tahsilat
    // düşüldü" bandı + "Seçilenleri Al" + "Tüm Hesabı Kapat".
    final big = OrderModel(
      id: 'o4',
      tableId: 't4',
      status: OrderStatus.open,
      createdAt: _t0,
      items: [_item('a', 'Tantuni Dürüm Porsiyon', 3283.11, 4)],
      payments: [_payment(2, PaymentType.cash)],
    );

    const cases = <(Size, double)>[
      (Size(1024, 768), 1.0),
      (Size(1024, 768), 1.3),
      (Size(1280, 800), 1.3),
      (Size(1366, 1024), 1.0),
      // Telefon yatay (uygulama yataya kilitli) ve dikey.
      (Size(812, 375), 1.0),
      (Size(740, 360), 1.0),
      (Size(375, 812), 1.0),
      (Size(360, 740), 1.3),
    ];
    for (final (size, scale) in cases) {
      testWidgets('${size.width.toInt()}x${size.height.toInt()} '
          'yazı ${scale}x', (tester) async {
        await _pumpPage(tester, big, size: size, textScale: scale);
        expect(tester.takeException(), isNull);

        // Kapatma butonu (seçim yokken).
        expect(find.text('Hesabı Nakit ile Kapat'), findsOneWidget);
        expect(find.text('₺13.130,44'), findsWidgets);
        _expectMoneyNotTruncated(tester);

        // Tümünü seç → kalanı aşan seçim.
        await tester.tap(find.text('Tümünü Seç'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('Önceki tahsilat düşüldü, alınacak:'), findsOneWidget);
        expect(find.text('Seçilenleri Al · Nakit'), findsOneWidget);
        expect(find.text('Tüm Hesabı Kapat · Nakit'), findsOneWidget);
        // Bant + iki buton + şerit: tutar tam metin olarak çizilir.
        expect(find.text('₺13.130,44'), findsAtLeastNWidgets(3));
        _expectMoneyNotTruncated(tester);

        // Butonların dokunma hedefi küçülmedi.
        final primary = tester.getSize(
          find.ancestor(
            of: find.text('Seçilenleri Al · Nakit'),
            matching: find.byType(ElevatedButton),
          ),
        );
        expect(primary.height, greaterThanOrEqualTo(72));
        final outlined = tester.getSize(
          find.ancestor(
            of: find.text('Tüm Hesabı Kapat · Nakit'),
            matching: find.byType(OutlinedButton),
          ),
        );
        expect(outlined.height, greaterThanOrEqualTo(56));
      });
    }
  });
}
