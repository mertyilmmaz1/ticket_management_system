import 'dart:async';

import 'package:firebase_core/firebase_core.dart' show FirebaseException;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:ticket_management_system/core/providers/app_providers.dart';
import 'package:ticket_management_system/core/router/app_router.dart';
import 'package:ticket_management_system/core/theme/app_theme.dart';
import 'package:ticket_management_system/data/models/category_model.dart';
import 'package:ticket_management_system/data/models/order_item_model.dart';
import 'package:ticket_management_system/data/models/order_model.dart';
import 'package:ticket_management_system/data/models/order_payment_model.dart';
import 'package:ticket_management_system/data/models/product_model.dart';
import 'package:ticket_management_system/data/repositories/order_repository.dart';
import 'package:ticket_management_system/features/adisyon/application/pending_order_writes.dart';
import 'package:ticket_management_system/features/adisyon/presentation/adisyon_page.dart';

// Adisyon ekranı (AdisyonPage) bekleyen işlem kuyruğu testleri.
// Firebase gerektirmez: OrderRepository sahte bir uygulama ile değiştirilir;
// canlı snapshot'lar ve "sunucu okuması" test tarafından elle verilir.

final _t0 = DateTime(2026, 12, 13, 12, 30);

const _tantuni = ProductModel(
  id: 'p_tantuni',
  name: 'Tantuni',
  categoryId: 'c1',
  price: 320,
);
const _ayran = ProductModel(
  id: 'p_ayran',
  name: 'Ayran',
  categoryId: 'c2',
  price: 40,
);
const _kola = ProductModel(
  id: 'p_kola',
  name: 'Kola',
  categoryId: 'c2',
  price: 60,
);

OrderItemModel _line(ProductModel p, int qty, {String? id}) => OrderItemModel(
  id: id ?? 'line_${p.id}',
  productId: p.id,
  productName: p.name,
  unitPrice: p.price,
  quantity: qty,
);

OrderModel _order({
  String id = 'o1',
  List<OrderItemModel> items = const [],
  List<OrderPaymentModel> payments = const [],
  List<String> appliedOps = const [],
  int rev = 1,
  OrderStatus status = OrderStatus.open,
  String? cancelReason,
}) => OrderModel(
  id: id,
  tableId: 't5',
  status: status,
  items: items,
  payments: payments,
  createdAt: _t0,
  updatedAt: _t0.add(Duration(seconds: rev)),
  rev: rev,
  appliedOps: appliedOps,
  cancelReason: cancelReason,
);

/// Repository çağrılarını kaydeden, snapshot'ları elle yayınlanan sahte
/// uygulama. Adisyonlar id ile tutulur (masaya yeni adisyon açılabilir).
class _FakeOrderRepository implements OrderRepository {
  _FakeOrderRepository(OrderModel initial) : _currentId = initial.id {
    docs[initial.id] = initial;
  }

  /// Sunucudaki belgeler (adisyon id → durum).
  final Map<String, OrderModel> docs = {};
  String _currentId;

  /// Sunucudaki (ve dinleyicinin gördüğü) son durum: en son yazılan belge.
  OrderModel get current => docs[_currentId]!;
  set current(OrderModel order) {
    docs[order.id] = order;
    _currentId = order.id;
  }

  final Map<String, StreamController<OrderModel?>> _streams = {};
  StreamController<OrderModel?> _streamOf(String id) => _streams.putIfAbsent(
    id,
    () => StreamController<OrderModel?>.broadcast(sync: true),
  );

  /// Verilirse sunucu okuması (getOrder) bu hatayla biter (bağlantı yok).
  Object? getOrderError;

  /// Verilirse masaya adisyon açma (ensureOpenOrder) bu tamamlanana kadar
  /// sürer.
  Completer<void>? ensureGate;

  /// Masada açık adisyon yoksa ensureOpenOrder bu id ile yenisini açar.
  String newOrderId = 'o2';

  /// Verilirse ürün ekleme bu tamamlanana kadar sürer ("çalışan" işlem).
  Completer<void>? addGate;

  /// Sıradaki ürün ekleme çağrılarının sonuçları (null: başarılı). Boşsa
  /// başarılı.
  final List<Object?> addErrors = [];

  /// Sıradaki adet değiştirme çağrılarının sonuçları (null: başarılı).
  final List<Object?> changeErrors = [];

  final List<Map<String, Object?>> calls = [];

  /// Canlı dinleyiciye yeni durum gönderir.
  void emit(OrderModel order) {
    current = order;
    _streamOf(order.id).add(order);
  }

  /// Belge silindi (canlı dinleyiciye null).
  void emitDeleted(String id) {
    docs.remove(id);
    _streamOf(id).add(null);
  }

  /// `adisyon:işlemKimliği` (ürün ekleme çağrıları, sırasıyla).
  List<String> get addTargets => [
    for (final c in calls)
      if (c['op'] == 'addProduct') '${c['orderId']}:${c['opId']}',
  ];

  int get ensureCalls =>
      calls.where((c) => c['op'] == 'ensureOpenOrder').length;

  List<String> opIdsOf(String op) => [
    for (final c in calls)
      if (c['op'] == op) c['opId'] as String,
  ];

  @override
  Stream<OrderModel?> streamOrder(String tenantId, String orderId) async* {
    yield docs[orderId];
    yield* _streamOf(orderId).stream;
  }

  @override
  Stream<List<OrderModel>> streamOpenOrders(String tenantId) async* {
    yield [
      for (final o in docs.values)
        if (o.isOpen) o,
    ];
  }

  @override
  Future<OrderModel?> getOpenOrder(
    String tenantId, {
    String? tableId,
    required bool isPackage,
    bool serverOnly = false,
  }) async => docs.values.where((o) => o.isOpen).firstOrNull;

  /// Aktif dinleyici varken "sunucu okuması" dinleyicinin görünümünü
  /// döndürür: yazılmış ama henüz yayınlanmamış işlemleri İÇERMEZ.
  @override
  Future<OrderModel?> getOrder(
    String tenantId,
    String orderId, {
    bool serverOnly = false,
  }) async {
    calls.add({'op': 'getOrder', 'orderId': orderId, 'serverOnly': serverOnly});
    final err = getOrderError;
    if (err != null) throw err;
    return docs[orderId];
  }

  /// Masadaki açık adisyonu döner; yoksa [newOrderId] ile açar.
  @override
  Future<String> ensureOpenOrder(
    String tenantId, {
    String? tableId,
    required bool isPackage,
  }) async {
    calls.add({'op': 'ensureOpenOrder'});
    final gate = ensureGate;
    if (gate != null) await gate.future;
    final open = docs.values.where((o) => o.isOpen).firstOrNull;
    if (open != null) return open.id;
    current = _order(id: newOrderId, rev: 1);
    return newOrderId;
  }

  @override
  Future<int> addProduct(
    String tenantId,
    String orderId, {
    required String productId,
    required String productName,
    required double unitPrice,
    int quantity = 1,
    String? opId,
    String? lineId,
  }) async {
    calls.add({
      'op': 'addProduct',
      'orderId': orderId,
      'productId': productId,
      'quantity': quantity,
      'opId': opId,
      'lineId': lineId,
    });
    final gate = addGate;
    if (gate != null) await gate.future;
    if (addErrors.isNotEmpty) {
      final err = addErrors.removeAt(0);
      if (err != null) throw err;
    }
    return 0;
  }

  @override
  Future<int> changeItemQuantity(
    String tenantId,
    String orderId, {
    String? itemId,
    String? productId,
    double? unitPrice,
    required int delta,
    String? opId,
  }) async {
    calls.add({
      'op': 'changeItemQuantity',
      'itemId': itemId,
      'productId': productId,
      'unitPrice': unitPrice,
      'delta': delta,
      'opId': opId,
    });
    if (changeErrors.isNotEmpty) {
      final err = changeErrors.removeAt(0);
      if (err != null) throw err;
    }
    return 0;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<_FakeOrderRepository> _pumpPage(
  WidgetTester tester,
  OrderModel order, {
  void Function(_FakeOrderRepository repo)? setup,
}) async {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final repo = _FakeOrderRepository(order);
  setup?.call(repo);
  final router = GoRouter(
    initialLocation: AppRouter.home,
    routes: [
      GoRoute(
        path: AppRouter.home,
        builder: (_, _) => const Scaffold(body: Text('MASALAR')),
      ),
      GoRoute(
        path: AppRouter.adisyon,
        builder:
            (_, _) => const AdisyonPage(tableId: 't5', tableName: 'Masa 5'),
      ),
      GoRoute(
        path: AppRouter.closeCheck,
        builder: (_, state) {
          final extra = state.extra as Map<String, dynamic>;
          return Scaffold(body: Text('HESAP ${extra['total']}'));
        },
      ),
    ],
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        tenantIdProvider.overrideWith((ref) => 'tenant1'),
        orderRepositoryProvider.overrideWithValue(repo),
        categoriesStreamProvider.overrideWith(
          (ref) => Stream.value(const [
            CategoryModel(id: 'c1', name: 'Yemek'),
            CategoryModel(id: 'c2', name: 'İçecek', sortOrder: 1),
          ]),
        ),
        productsStreamProvider.overrideWith(
          (ref) => Stream.value(const [_tantuni, _ayran, _kola]),
        ),
      ],
      child: MaterialApp.router(theme: AppTheme.light, routerConfig: router),
    ),
  );
  await tester.pump();
  unawaited(router.push(AppRouter.adisyon));
  await _settle(tester);
  return repo;
}

/// Bekleyen zamanlayıcılara takılmadan birkaç kare ilerletir.
Future<void> _settle(WidgetTester tester, [int frames = 6]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// Ürün kartına dokunur (ürünler bölmesi hesaptan önce çizilir).
Future<void> _tapProduct(WidgetTester tester, ProductModel p) async {
  await tester.tap(find.text(p.name).first);
  await tester.pump();
}

/// Kuyruğun birleştirme penceresi (120 ms) geçsin, yazma çalışsın.
Future<void> _runQueue(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 150));
  await _settle(tester, 3);
}

/// Ekranda gösterilen SnackBar metinleri.
List<String> _snackTexts(WidgetTester tester) => [
  for (final t in tester.widgetList<Text>(
    find.descendant(of: find.byType(SnackBar), matching: find.byType(Text)),
  ))
    t.data ?? '',
];

/// Sıradaki SnackBar'lar (her biri ~4 sn) gösterilene kadar saniye saniye
/// ilerler; [text] görünürse durur.
Future<void> _pumpUntilShown(WidgetTester tester, String text) async {
  for (var i = 0; i < 20 && find.text(text).evaluate().isEmpty; i++) {
    await tester.pump(const Duration(seconds: 1));
    await _settle(tester, 3);
  }
}

/// Masalar ekranından aynı masanın adisyonunu yeniden açar.
Future<void> _reopen(WidgetTester tester) async {
  final ctx = tester.element(find.text('MASALAR'));
  unawaited(GoRouter.of(ctx).push(AppRouter.adisyon));
  await _settle(tester);
}

/// Sayfadan bağımsız bekleyen yazımlar kaydı.
PendingOrderWrites _writesOf(WidgetTester tester) => ProviderScope.containerOf(
  tester.element(find.byType(Scaffold).first),
).read(pendingOrderWritesProvider);

/// Belirsiz bağlantı hatası (commit sunucuya ulaşmış olabilir).
FirebaseException _unavailable() =>
    FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');

const _closedError = OrderNotOpenException(
  'Bu adisyon kapatılmış; ürün eklenemez.',
);

const _cancelledError = OrderNotOpenException(
  'Bu adisyon iptal edilmiş; ürün eklenemez.',
);

/// [total] boyunca her [step]'te ekrandaki SnackBar metinlerini izler.
/// Dönen: metin → ekranda kaldığı toplam süre (ms), ilk görünme sırasıyla.
/// (Silinen mesaj kısa, iki kez gösterilen mesaj ~8 sn görünür.)
Future<Map<String, int>> _watchSnacks(
  WidgetTester tester,
  Duration total, {
  Duration step = const Duration(milliseconds: 100),
}) async {
  final seen = <String, int>{};
  for (var t = Duration.zero; t < total; t += step) {
    await tester.pump(step);
    for (final text in _snackTexts(tester).toSet()) {
      seen[text] = (seen[text] ?? 0) + step.inMilliseconds;
    }
  }
  return seen;
}

/// Sayfa geçişi (çıkış) bitsin: kök SnackBar alttaki ekranda görünür olur.
Future<void> _settleAfterPop(WidgetTester tester) => _settle(tester, 14);

/// Ekranda SnackBar kalmayana kadar ilerler (butonları örtmesin).
Future<void> _waitSnacksGone(WidgetTester tester) async {
  for (var i = 0; i < 40 && find.byType(SnackBar).evaluate().isNotEmpty; i++) {
    await tester.pump(const Duration(seconds: 1));
  }
  await _settle(tester);
}

/// Yeniden denemeler tükenene kadar (16 deneme ≈ 3 dk) ilerler.
Future<void> _exhaustRetries(
  WidgetTester tester,
  _FakeOrderRepository repo,
) async {
  for (var i = 0; i < 60 && repo.opIdsOf('addProduct').length < 16; i++) {
    await tester.pump(const Duration(seconds: 5));
  }
  await _settle(tester);
}

/// Ekranda olmadan yazmanın sürdüğü ilk ekran: ürün eklenir, Geri →
/// "Yine de çık" ile masalara dönülür, masa yeniden açılır.
Future<String> _addThenLeaveAndReopen(
  WidgetTester tester,
  _FakeOrderRepository repo,
  ProductModel product,
) async {
  await _tapProduct(tester, product);
  await _runQueue(tester);
  final op = repo.opIdsOf('addProduct').last;
  await tester.tap(find.byTooltip('Geri'));
  await tester.pump();
  await tester.tap(find.text('Yine de çık'));
  await _settle(tester);
  expect(find.text('MASALAR'), findsOneWidget);
  await _reopen(tester);
  return op;
}

void main() {
  group('Q1: iyimser gösterim yalnızca appliedOps kanıtıyla kalkar', () {
    final base = _order(
      items: [_line(_tantuni, 2)],
      appliedOps: const ['eski-op'],
      rev: 3,
    );

    testWidgets('bayat "sunucu okuması" yazılmış ürünü düşürmez; snapshot '
        'kanıtı gelince tek kez sayılır', (tester) async {
      final repo = await _pumpPage(tester, base);
      expect(find.text('₺640'), findsWidgets);

      await _tapProduct(tester, _ayran);
      await _runQueue(tester);
      final addOps = repo.opIdsOf('addProduct');
      expect(addOps, hasLength(1));
      expect(find.text('₺680'), findsWidgets);

      // 6 sn: onay yok → sunucudan okunur; okuma dinleyicinin bayat
      // görünümünü (Ayran'sız) döndürür. Ayran ekranda KALMALI.
      await tester.pump(const Duration(seconds: 6));
      await _settle(tester);
      expect(
        repo.calls.where(
          (c) => c['op'] == 'getOrder' && c['serverOnly'] == true,
        ),
        isNotEmpty,
      );
      expect(find.text('₺680'), findsWidgets);
      expect(find.textContaining('sunucu onayı bekleniyor'), findsOneWidget);

      // Canlı snapshot Ayran'ı ve işlem kimliğini içeriyor: iki kez
      // sayılmaz (₺720 olmamalı), bant kalkar.
      repo.emit(
        _order(
          items: [_line(_tantuni, 2), _line(_ayran, 1)],
          appliedOps: ['eski-op', addOps.single],
          rev: 4,
        ),
      );
      await _settle(tester);
      expect(find.text('₺680'), findsWidgets);
      expect(find.text('₺720'), findsNothing);
      expect(find.textContaining('sunucu onayı bekleniyor'), findsNothing);
    });

    testWidgets('çalışan işlem: commit olmuş snapshot onu içeriyorsa çift '
        'sayılmaz, sonraki dokunuş ayrıca gösterilir', (tester) async {
      final repo = await _pumpPage(tester, base);
      repo.addGate = Completer<void>();

      await _tapProduct(tester, _ayran);
      await _runQueue(tester);
      final first = repo.opIdsOf('addProduct').single;
      // İlk işlem çalışırken ikinci dokunuş (ayrı işlem, sırada).
      await _tapProduct(tester, _ayran);
      expect(find.text('₺720'), findsWidgets);

      // İlk işlem sunucuda commit oldu; snapshot geldi, yanıt henüz yok.
      repo.emit(
        _order(
          items: [_line(_tantuni, 2), _line(_ayran, 1)],
          appliedOps: ['eski-op', first],
          rev: 4,
        ),
      );
      await _settle(tester);
      expect(find.text('₺720'), findsWidgets);
      expect(find.text('₺760'), findsNothing);

      repo.addGate!.complete();
      await _runQueue(tester);
      expect(repo.opIdsOf('addProduct'), hasLength(2));
      expect(find.text('₺720'), findsWidgets);
    });

    testWidgets('Hesabı Kapat: yazılmış ürün snapshot\'ta görününce toplamı '
        'onunla açılır', (tester) async {
      final repo = await _pumpPage(tester, base);
      await _tapProduct(tester, _ayran);
      await _runQueue(tester);
      final op = repo.opIdsOf('addProduct').single;

      await tester.tap(find.text('Hesabı Kapat'));
      await tester.pump(const Duration(seconds: 1));
      expect(find.textContaining('HESAP'), findsNothing);

      repo.emit(
        _order(
          items: [_line(_tantuni, 2), _line(_ayran, 1)],
          appliedOps: ['eski-op', op],
          rev: 4,
        ),
      );
      await _settle(tester);
      expect(find.text('HESAP 680.0'), findsOneWidget);
    });

    testWidgets('Hesabı Kapat: snapshot gelmezse hesap ekranı açılmaz', (
      tester,
    ) async {
      final repo = await _pumpPage(tester, base);
      await _tapProduct(tester, _ayran);
      await _runQueue(tester);
      expect(repo.opIdsOf('addProduct'), hasLength(1));

      await tester.tap(find.text('Hesabı Kapat'));
      await tester.pump(const Duration(seconds: 5));
      await _settle(tester);
      expect(find.textContaining('HESAP'), findsNothing);
      expect(
        find.textContaining('Eklenen ürünler sunucuda henüz doğrulanamadı'),
        findsOneWidget,
      );
      // Ürün ekranda kalır.
      expect(find.text('₺680'), findsWidgets);
    });
  });

  testWidgets('Q2: yeni (yerel) satırda "-" satırı ürün + fiyatla yazar, '
      'okuma yapmaz', (tester) async {
    final repo = await _pumpPage(
      tester,
      _order(items: [_line(_tantuni, 2)], rev: 3),
    );
    repo.addGate = Completer<void>();

    await _tapProduct(tester, _ayran);
    await _runQueue(tester);
    expect(find.text('₺680'), findsWidgets);

    // Ekleme çalışırken yerel Ayran satırında '-'.
    await tester.tap(find.byTooltip('Azalt').last);
    await tester.pump();
    expect(find.text('₺640'), findsWidgets);

    final readsBefore = repo.calls.where((c) => c['op'] == 'getOrder').length;
    repo.addGate!.complete();
    await _runQueue(tester);

    final change = repo.calls.where((c) => c['op'] == 'changeItemQuantity');
    expect(change, hasLength(1));
    expect(change.single['itemId'], isNull);
    expect(change.single['productId'], 'p_ayran');
    expect(change.single['unitPrice'], 40.0);
    expect(change.single['delta'], -1);
    expect(
      repo.calls.where((c) => c['op'] == 'getOrder').length,
      readsBefore,
      reason: 'satır ayrı bir okumayla çözülmemeli',
    );
    expect(find.textContaining('Kalem bulunamadı'), findsNothing);
    expect(find.text('₺640'), findsWidgets);

    // Snapshot iki işlemi de içeriyor: Ayran yok, hayalet satır yok.
    repo.emit(
      _order(
        items: [_line(_tantuni, 2)],
        appliedOps: [
          repo.opIdsOf('addProduct').single,
          change.single['opId'] as String,
        ],
        rev: 5,
      ),
    );
    await _settle(tester);
    expect(find.text('₺640'), findsWidgets);
    expect(find.byTooltip('Azalt'), findsOneWidget);
  });

  testWidgets('Q4: adisyon başka cihazda kapanınca sıradaki ürünler '
      'bildirilir, otomatik çıkış iptal edilir', (tester) async {
    final repo = await _pumpPage(
      tester,
      _order(items: [_line(_tantuni, 2)], rev: 3),
    );
    repo.addGate = Completer<void>();

    await _tapProduct(tester, _kola);
    await _runQueue(tester); // Kola çalışıyor
    await _tapProduct(tester, _ayran);
    await _tapProduct(tester, _ayran); // 2 Ayran sırada

    await tester.tap(find.byTooltip('Geri'));
    await tester.pump();
    expect(find.textContaining('Kayıt bitince otomatik çıkılacak'), findsOne);

    repo.emit(
      _order(
        items: [_line(_tantuni, 2), _line(_kola, 1)],
        appliedOps: const ['kola'],
        rev: 4,
        status: OrderStatus.closed,
      ),
    );
    await _settle(tester);
    // Yazılmakta olan Kola kayıp sayısına katılmaz ama adıyla anılır.
    expect(
      find.text(
        'Bu adisyon başka bir cihazda kapatıldı. 2 ürün kaydedilmedi. '
        'Masayı tekrar açıp ekleyin. "Kola" kaydı sürüyor; sonucu ayrıca '
        'bildirilecek.',
      ),
      findsOneWidget,
    );

    // Çalışan Kola tamamlanır (kapanan hesaptadır): sayfa kendiliğinden
    // kapanmaz, garson mesajı görür.
    repo.addGate!.complete();
    await _runQueue(tester);
    expect(find.text('MASALAR'), findsNothing);
    expect(find.textContaining('2 ürün kaydedilmedi'), findsOneWidget);
    expect(repo.opIdsOf('addProduct'), hasLength(1));
    // Sonucu (özetin ardından) ürün adıyla bildirilir.
    await tester.pump(const Duration(seconds: 5));
    await _settle(tester, 10);
    expect(
      find.textContaining('"Kola" kapanan adisyona kaydedilmişti'),
      findsOneWidget,
    );
  });

  group('screens-r3-01: tahsilatı kalemlerini aşan eski adisyon', () {
    final overpaid = _order(
      items: [_line(_tantuni, 1)],
      payments: [
        OrderPaymentModel(
          id: 'pay1',
          type: PaymentType.cash,
          amount: 420,
          paidAt: _t0,
        ),
      ],
      rev: 2,
    );

    testWidgets('bant fazlalığı anlatır; ürün ve "+" kuyruğa girmez', (
      tester,
    ) async {
      final repo = await _pumpPage(tester, overpaid);
      expect(
        find.textContaining('tahsilat, hesap toplamını ₺100 aşıyor'),
        findsOneWidget,
      );
      expect(find.textContaining('Önceki müşteriden'), findsNothing);

      await _tapProduct(tester, _ayran);
      await _runQueue(tester);
      expect(find.byType(SnackBar), findsOneWidget);
      expect(repo.opIdsOf('addProduct'), isEmpty);

      await tester.tap(find.byTooltip('Artır'));
      await _runQueue(tester);
      expect(repo.calls.where((c) => c['op'] == 'changeItemQuantity'), isEmpty);
      expect(find.text('₺320'), findsWidgets);

      // Banttaki "Hesabı Kapat" etkin: hesap ekranı açılır.
      await tester.tap(find.text('Hesabı Kapat').first);
      await _settle(tester);
      expect(find.text('HESAP 320.0'), findsOneWidget);
    });

    testWidgets('kalemsiz + tahsilatlı adisyonda eski metin korunur', (
      tester,
    ) async {
      final repo = await _pumpPage(
        tester,
        _order(
          payments: [
            OrderPaymentModel(
              id: 'pay1',
              type: PaymentType.card,
              amount: 200,
              paidAt: _t0,
            ),
          ],
          rev: 2,
        ),
      );
      expect(
        find.textContaining('Önceki müşteriden ₺200 tahsilat kalmış'),
        findsOneWidget,
      );
      await _tapProduct(tester, _ayran);
      await _runQueue(tester);
      expect(repo.opIdsOf('addProduct'), isEmpty);
    });
  });

  group('Hesabı Kapat bekleme sırasında eklenen ürünler', () {
    final base = _order(
      items: [_line(_tantuni, 2)],
      appliedOps: const ['eski-op'],
      rev: 3,
    );

    testWidgets('Hesabı Kapat beklerken eklenen (çalışan) ürün varsa hesap '
        'ekranı açılmaz', (tester) async {
      final repo = await _pumpPage(tester, base);
      await _tapProduct(tester, _ayran);
      await _runQueue(tester);
      final ayranOp = repo.opIdsOf('addProduct').single;

      await tester.tap(find.text('Hesabı Kapat'));
      await tester.pump();
      repo.addGate = Completer<void>();
      await _tapProduct(tester, _kola);
      await _runQueue(tester);
      expect(repo.opIdsOf('addProduct'), hasLength(2));

      repo.emit(
        _order(
          items: [_line(_tantuni, 2), _line(_ayran, 1)],
          appliedOps: ['eski-op', ayranOp],
          rev: 4,
        ),
      );
      await _settle(tester);
      expect(find.textContaining('HESAP'), findsNothing);
      expect(find.textContaining('Kaydediliyor, lütfen'), findsOneWidget);
      expect(find.text('₺740'), findsWidgets);

      final kolaOp = repo.opIdsOf('addProduct').last;
      repo.addGate!.complete();
      await _runQueue(tester);
      repo.emit(
        _order(
          items: [_line(_tantuni, 2), _line(_ayran, 1), _line(_kola, 1)],
          appliedOps: ['eski-op', ayranOp, kolaOp],
          rev: 5,
        ),
      );
      // Mesaj (SnackBar) butonu örtüyor: kapanmasını bekle.
      await tester.pump(const Duration(seconds: 6));
      await _settle(tester);
      expect(find.textContaining('Kaydediliyor, lütfen'), findsNothing);
      await tester.tap(find.text('Hesabı Kapat'));
      await _settle(tester);
      expect(find.text('HESAP 740.0'), findsOneWidget);
    });

    testWidgets('Hesabı Kapat beklerken eklenen ürün yazıldı ama henüz '
        'görünmedi: bağlantı uyarısı yerine "Kaydediliyor"', (tester) async {
      final repo = await _pumpPage(tester, base);
      await _tapProduct(tester, _ayran);
      await _runQueue(tester);
      final ayranOp = repo.opIdsOf('addProduct').single;

      await tester.tap(find.text('Hesabı Kapat'));
      await tester.pump();
      await _tapProduct(tester, _kola);
      await _runQueue(tester);
      expect(repo.opIdsOf('addProduct'), hasLength(2));

      // Yalnızca Ayran snapshot'ta; Kola yazıldı ama görünmüyor.
      repo.emit(
        _order(
          items: [_line(_tantuni, 2), _line(_ayran, 1)],
          appliedOps: ['eski-op', ayranOp],
          rev: 4,
        ),
      );
      await tester.pump(const Duration(seconds: 5));
      await _settle(tester);
      expect(find.textContaining('HESAP'), findsNothing);
      expect(find.textContaining('doğrulanamadı'), findsNothing);
      expect(find.textContaining('Kaydediliyor, lütfen'), findsOneWidget);
      expect(find.text('₺740'), findsWidgets);
    });

    testWidgets('Hesabı Kapat beklerken hiçbir şey eklenmezse snapshot '
        'gelince açılır', (tester) async {
      final repo = await _pumpPage(tester, base);
      await _tapProduct(tester, _ayran);
      await _runQueue(tester);
      final ayranOp = repo.opIdsOf('addProduct').single;
      await tester.tap(find.text('Hesabı Kapat'));
      await tester.pump(const Duration(milliseconds: 300));
      repo.emit(
        _order(
          items: [_line(_tantuni, 2), _line(_ayran, 1)],
          appliedOps: ['eski-op', ayranOp],
          rev: 4,
        ),
      );
      await _settle(tester);
      expect(find.text('HESAP 680.0'), findsOneWidget);
    });
  });
  group('conc-r4: tam bir kez, sayfadan bağımsız kayıt, doğru mesaj', () {
    final base = _order(
      items: [_line(_tantuni, 2)],
      appliedOps: const ['eski-op'],
      rev: 3,
    );

    testWidgets('conc-r4-01: belirsiz hatada AYNI opId / lineId / adisyonla '
        'yeniden denenir; ürün ekranda kalır, "tekrar ekleyin" denmez', (
      tester,
    ) async {
      final repo = await _pumpPage(tester, base);
      repo.addErrors.addAll([_unavailable(), _unavailable()]);
      await _tapProduct(tester, _ayran);
      await _runQueue(tester);
      expect(repo.opIdsOf('addProduct'), hasLength(1));
      // İşlem düşmedi: ekran ürünü göstermeye devam eder.
      expect(find.text('₺680'), findsWidgets);
      expect(find.text('Kaydediliyor…'), findsWidgets);
      expect(find.textContaining('tekrar ekleyin'), findsNothing);

      await tester.pump(const Duration(seconds: 1));
      await _settle(tester);
      expect(repo.opIdsOf('addProduct'), hasLength(2));
      expect(find.text('₺680'), findsWidgets);

      await tester.pump(const Duration(seconds: 2));
      await _settle(tester);
      final adds = repo.calls.where((c) => c['op'] == 'addProduct').toList();
      expect(adds, hasLength(3));
      expect(adds.map((c) => c['opId']).toSet(), hasLength(1));
      expect(adds.first['lineId'], isNotNull);
      expect(adds.map((c) => c['lineId']).toSet(), hasLength(1));
      expect(adds.map((c) => c['orderId']).toSet(), {'o1'});
      expect(find.text('Kaydediliyor…'), findsNothing);
      expect(find.text('₺680'), findsWidgets);
      expect(_snackTexts(tester), isEmpty);

      // İlk deneme de yazılmıştı: snapshot tek Ayran içerir, çift sayılmaz.
      repo.emit(
        _order(
          items: [_line(_tantuni, 2), _line(_ayran, 1)],
          appliedOps: ['eski-op', adds.first['opId'] as String],
          rev: 4,
        ),
      );
      await _settle(tester);
      expect(find.text('₺680'), findsWidgets);
      expect(find.text('₺720'), findsNothing);
      expect(_writesOf(tester).isEmpty, isTrue);
    });

    testWidgets('conc-r4-01: adet değişikliği de belirsiz hatada aynı opId '
        'ile yeniden denenir', (tester) async {
      final repo = await _pumpPage(tester, base);
      repo.changeErrors.addAll([_unavailable(), null]);
      await tester.tap(find.byTooltip('Azalt'));
      await _runQueue(tester);
      expect(find.text('₺320'), findsWidgets);

      await tester.pump(const Duration(seconds: 1));
      await _settle(tester);
      final changes =
          repo.calls.where((c) => c['op'] == 'changeItemQuantity').toList();
      expect(changes, hasLength(2));
      expect(changes[1]['opId'], changes[0]['opId']);
      expect(changes[1]['itemId'], 'line_p_tantuni');
      expect(changes[1]['delta'], -1);
      expect(find.text('₺320'), findsWidgets);
      expect(_snackTexts(tester), isEmpty);
    });

    testWidgets('I3: yeniden denemeler tükenirse "doğrulanamadı" denir, '
        'girdi belirsiz kalır; kanıt gelince sessizce düşer', (tester) async {
      final repo = await _pumpPage(tester, base);
      repo.addErrors.addAll(List<Object?>.filled(40, _unavailable()));
      await _tapProduct(tester, _ayran);
      await _runQueue(tester);
      for (var i = 0; i < 40 && repo.opIdsOf('addProduct').length < 16; i++) {
        await tester.pump(const Duration(seconds: 5));
      }
      await _settle(tester);
      final ops = repo.opIdsOf('addProduct');
      // 1 + 4 (1-2-4-8 sn) + 11 (15 sn) deneme ≈ 3 dk; hep aynı kimlik.
      expect(ops, hasLength(16));
      expect(ops.toSet(), hasLength(1));
      expect(
        _snackTexts(tester),
        contains(
          '"Ayran" kaydı doğrulanamadı; bağlantı gelince adisyonu kontrol '
          'edin — görünmüyorsa ekleyin.',
        ),
      );
      expect(find.textContaining('gerekirse tekrar ekleyin'), findsNothing);
      // Hesaba katılmaz; bantta gösterilir.
      expect(find.text('₺640'), findsWidgets);
      expect(
        find.textContaining('"Ayran" ×1 kaydı doğrulanamadı'),
        findsOneWidget,
      );
      final writes = _writesOf(tester);
      expect(writes.entry(ops.first)?.status, PendingWriteStatus.uncertain);

      // Daha fazla yeniden deneme yok.
      await tester.pump(const Duration(seconds: 30));
      expect(repo.opIdsOf('addProduct'), hasLength(16));

      // Bağlantı geldi; denemelerden biri yazılmıştı: bant sessizce kalkar.
      final before = _snackTexts(tester).length;
      repo.emit(
        _order(
          items: [_line(_tantuni, 2), _line(_ayran, 1)],
          appliedOps: ['eski-op', ops.first],
          rev: 4,
        ),
      );
      await _settle(tester);
      expect(find.text('₺680'), findsWidgets);
      expect(find.textContaining('kaydı doğrulanamadı (hesaba'), findsNothing);
      expect(_snackTexts(tester).length, lessThanOrEqualTo(before));
      expect(writes.isEmpty, isTrue);
    });

    testWidgets('conc-r4-02: onaysız yazım varken Geri ≤4 sn bekler, garson '
        'kilitlenmez; yeniden açılınca ürün görünür, yeniden yazılmaz, '
        'Hesabı Kapat onu bekler', (tester) async {
      final repo = await _pumpPage(tester, base);
      await _tapProduct(tester, _ayran);
      await _runQueue(tester);
      final op = repo.opIdsOf('addProduct').single;

      await tester.tap(find.byTooltip('Geri'));
      await _settle(tester);
      expect(find.text('MASALAR'), findsNothing);
      expect(
        find.textContaining('Onay gelince otomatik çıkılacak'),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 5));
      await _settle(tester);
      // Süre doldu, onay yok: sayfa açık ama çıkış seçeneği duruyor.
      expect(find.text('MASALAR'), findsNothing);
      expect(find.text('Yine de çık'), findsOneWidget);

      await tester.tap(find.text('Yine de çık'));
      await _settle(tester);
      expect(find.text('MASALAR'), findsOneWidget);
      expect(_writesOf(tester).entry(op)?.status, PendingWriteStatus.written);

      await _reopen(tester);
      // Canlı görünüm Ayran'ı henüz göstermiyor; kayıttaki yazma gösterilir.
      expect(find.text('₺680'), findsWidgets);
      expect(
        find.textContaining(
          'Önceki girişler kaydediliyor / doğrulanıyor: "Ayran" ×1',
        ),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 7));
      await _settle(tester);
      expect(repo.opIdsOf('addProduct'), [op], reason: 'yeniden yazılmamalı');

      // Hesabı Kapat, devralınan onaysız yazmayı bekler.
      await tester.tap(find.text('Hesabı Kapat'));
      await tester.pump(const Duration(seconds: 1));
      expect(find.textContaining('HESAP'), findsNothing);
      repo.emit(
        _order(
          items: [_line(_tantuni, 2), _line(_ayran, 1)],
          appliedOps: ['eski-op', op],
          rev: 4,
        ),
      );
      await _settle(tester);
      expect(find.text('HESAP 680.0'), findsOneWidget);
      expect(_writesOf(tester).isEmpty, isTrue);
    });

    testWidgets('conc-r4-02: Geri beklerken onay gelirse kendiliğinden '
        'çıkılır', (tester) async {
      final repo = await _pumpPage(tester, base);
      await _tapProduct(tester, _ayran);
      await _runQueue(tester);
      final op = repo.opIdsOf('addProduct').single;

      await tester.tap(find.byTooltip('Geri'));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('MASALAR'), findsNothing);
      repo.emit(
        _order(
          items: [_line(_tantuni, 2), _line(_ayran, 1)],
          appliedOps: ['eski-op', op],
          rev: 4,
        ),
      );
      await _settle(tester);
      expect(find.text('MASALAR'), findsOneWidget);
      expect(_writesOf(tester).isEmpty, isTrue);
    });

    testWidgets('I2: sayfa yeniden denerken kapanırsa deneme sürer; yeniden '
        'açılan ekran ürünü gösterir, yeniden yazmaz, yeni dokunuş sırasını '
        'bekler', (tester) async {
      final repo = await _pumpPage(tester, base);
      repo.addErrors.addAll([_unavailable(), _unavailable()]);
      await _tapProduct(tester, _ayran);
      await _runQueue(tester);
      final op = repo.opIdsOf('addProduct').single;

      await tester.tap(find.byTooltip('Geri'));
      await tester.pump();
      expect(find.textContaining('Kayıt bitince otomatik çıkılacak'), findsOne);
      await tester.tap(find.text('Yine de çık'));
      await _settle(tester);
      expect(find.text('MASALAR'), findsOneWidget);
      // Yazılmakta olan ürün "kaydedilmedi" sayılmaz.
      expect(_snackTexts(tester), isEmpty);

      await _reopen(tester);
      expect(find.text('₺680'), findsWidgets);
      expect(
        find.textContaining('Önceki girişler kaydediliyor'),
        findsOneWidget,
      );
      // Yeni dokunuş: aynı adisyona yazmalar seri; Ayran bitmeden gitmez.
      await _tapProduct(tester, _kola);
      await _runQueue(tester);
      expect(find.text('₺740'), findsWidgets);
      expect(repo.opIdsOf('addProduct').toSet(), {op});

      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 2));
      await _settle(tester);
      final ops = repo.opIdsOf('addProduct');
      expect(ops, hasLength(4));
      expect(ops.sublist(0, 3), [op, op, op]);
      final kolaOp = ops.last;
      expect(kolaOp, isNot(op));
      expect(find.text('₺740'), findsWidgets);
      expect(_snackTexts(tester), isEmpty);

      repo.emit(
        _order(
          items: [_line(_tantuni, 2), _line(_ayran, 1), _line(_kola, 1)],
          appliedOps: ['eski-op', op, kolaOp],
          rev: 5,
        ),
      );
      await _settle(tester);
      expect(find.text('₺740'), findsWidgets);
      expect(find.text('₺780'), findsNothing);
      expect(find.textContaining('Önceki girişler'), findsNothing);
      expect(_writesOf(tester).isEmpty, isTrue);
    });

    testWidgets('I3: sayfa kapalıyken gelen kalıcı hata ürün adıyla kök '
        'ScaffoldMessenger\'da gösterilir', (tester) async {
      final repo = await _pumpPage(tester, base);
      repo.addErrors.addAll([_unavailable(), _closedError]);
      await _tapProduct(tester, _ayran);
      await _runQueue(tester);
      await tester.tap(find.byTooltip('Geri'));
      await tester.pump();
      await tester.tap(find.text('Yine de çık'));
      await _settle(tester);
      expect(find.text('MASALAR'), findsOneWidget);

      await tester.pump(const Duration(seconds: 1));
      await _settle(tester);
      expect(
        _snackTexts(tester),
        contains(
          '"Ayran" kaydedilemedi: Bu adisyon kapatılmış; ürün eklenemez.',
        ),
      );
      expect(repo.opIdsOf('addProduct').toSet(), hasLength(1));
      expect(_writesOf(tester).isEmpty, isTrue);
    });

    testWidgets('conc-r4-03: kapanan adisyonda çalışan ürün reddedilirse özet '
        'onu anar; hata ürün adıyla, özeti silmeden gelir', (tester) async {
      final repo = await _pumpPage(
        tester,
        _order(items: [_line(_tantuni, 2)], rev: 3),
      );
      repo.addGate = Completer<void>();
      await _tapProduct(tester, _kola);
      await _runQueue(tester); // Kola çalışıyor
      await _tapProduct(tester, _ayran);
      await _tapProduct(tester, _ayran); // 2 Ayran sırada
      repo.emit(
        _order(items: [_line(_tantuni, 2)], rev: 4, status: OrderStatus.closed),
      );
      await _settle(tester);
      const summary =
          'Bu adisyon başka bir cihazda kapatıldı. 2 ürün kaydedilmedi. '
          'Masayı tekrar açıp ekleyin. "Kola" kaydı sürüyor; sonucu ayrıca '
          'bildirilecek.';
      expect(find.text(summary), findsOneWidget);

      repo.addErrors.add(_closedError);
      repo.addGate!.complete();
      await _runQueue(tester);
      // Özet silinmedi; Kola hatası ardından sıraya girdi.
      expect(find.text(summary), findsOneWidget);
      const kolaError =
          '"Kola" kaydedilemedi: Bu adisyon kapatılmış; ürün eklenemez.';
      await _pumpUntilShown(tester, kolaError);
      expect(find.text(kolaError), findsOneWidget);
      expect(repo.opIdsOf('addProduct'), hasLength(1));
    });

    testWidgets('conc-r4-03: "adisyon açık değil" hataları kapanış '
        'snapshot\'ından önce gelirse birbirini ve özeti silmez', (
      tester,
    ) async {
      final repo = await _pumpPage(
        tester,
        _order(items: [_line(_tantuni, 2)], rev: 3),
      );
      repo.addGate = Completer<void>();
      await _tapProduct(tester, _kola);
      await _runQueue(tester); // Kola çalışıyor
      await _tapProduct(tester, _ayran); // Ayran sırada
      // Kasiyer kapattı; canlı dinleyici henüz bildirmedi.
      repo.current = _order(
        items: [_line(_tantuni, 2)],
        rev: 4,
        status: OrderStatus.closed,
      );
      repo.addErrors.addAll([_closedError, _closedError]);
      repo.addGate!.complete();
      await _runQueue(tester);
      expect(repo.opIdsOf('addProduct'), hasLength(2));
      const kolaError =
          '"Kola" kaydedilemedi: Bu adisyon kapatılmış; ürün eklenemez.';
      const ayranError =
          '"Ayran" kaydedilemedi: Bu adisyon kapatılmış; ürün eklenemez.';
      expect(find.text(kolaError), findsOneWidget);
      expect(find.text(ayranError), findsNothing); // sırada

      repo.emit(repo.current);
      await _settle(tester);
      expect(find.text(kolaError), findsOneWidget); // özet silmedi

      // Sıra: Kola hatası → Ayran hatası → kapanış mesajı.
      await _pumpUntilShown(tester, ayranError);
      expect(find.text(ayranError), findsOneWidget);
      const gone = 'Bu adisyon başka bir cihazda kapatıldı.';
      await _pumpUntilShown(tester, gone);
      expect(find.text(gone), findsOneWidget);
    });
  });

  group('round5: gönderilmemiş işlem, devralınan sonuç, yeniden açma', () {
    final base = _order(
      items: [_line(_tantuni, 2)],
      appliedOps: const ['eski-op'],
      rev: 3,
    );
    final closedBase = _order(
      items: [_line(_tantuni, 2)],
      appliedOps: const ['eski-op'],
      rev: 4,
      status: OrderStatus.closed,
    );
    const ayranClosed =
        '"Ayran" kaydedilemedi: Bu adisyon kapatılmış; ürün eklenemez.';

    testWidgets('rv5-i2-01: boş masada adisyon açılırken "Yine de çık": ürün '
        'gönderilmez, adıyla hemen bildirilir; yeniden açılınca tek kez '
        'yazılır', (tester) async {
      // Masada açık adisyon yok (son adisyon kapanmış).
      final repo = await _pumpPage(
        tester,
        _order(status: OrderStatus.closed, rev: 3),
      );
      expect(find.textContaining('Henüz ürün eklenmedi'), findsOneWidget);
      repo.ensureGate = Completer<void>();
      await _tapProduct(tester, _ayran);
      await _runQueue(tester);
      expect(repo.ensureCalls, 1); // adisyon açılıyor (yavaş ağ)
      expect(find.text('1 ürün'), findsOneWidget);

      await tester.tap(find.byTooltip('Geri'));
      await tester.pump();
      // Bant, adisyon açılırken eklenenlerin arka planda tamamlanacağını
      // vaat etmez.
      expect(
        find.textContaining('adisyon açılırken eklenenler) kaydedilmez'),
        findsOneWidget,
      );
      await tester.tap(find.text('Yine de çık'));
      await _settleAfterPop(tester);
      expect(find.text('MASALAR'), findsOneWidget);
      expect(_snackTexts(tester), [
        'Çıkıldı; "Ayran" ×1 kaydedilmedi. Masayı tekrar açıp ekleyin.',
      ]);
      expect(_writesOf(tester).isEmpty, isTrue);

      // Garson masayı açar: ürün yok (doğru), yeniden ekler.
      await _reopen(tester);
      expect(find.textContaining('Henüz ürün eklenmedi'), findsOneWidget);
      await _tapProduct(tester, _ayran);
      await _runQueue(tester);
      expect(repo.ensureCalls, 2);
      // İki açılış da aynı adisyonda buluşur; kapanmış ilk ekranın akışı
      // hiçbir şey göndermez.
      repo.ensureGate!.complete();
      await _settle(tester, 10);
      expect(repo.addTargets, hasLength(1));
      expect(repo.addTargets.single, startsWith('o2:'));
      expect(find.text('1 ürün'), findsOneWidget);
      final snacks = await _watchSnacks(tester, const Duration(seconds: 8));
      expect(snacks.keys.where((t) => t.contains('kaydedilemedi')), isEmpty);
      expect(repo.addTargets, hasLength(1));
    });

    testWidgets('rv5-i2-01: boş kalıp iptal olan adisyondan yenisine '
        'geçilirken "Yine de çık": ürün yeni adisyona gönderilmez, adıyla '
        'bildirilir; yeniden ekleme tek kez yazılır', (tester) async {
      final repo = await _pumpPage(
        tester,
        _order(items: [_line(_tantuni, 1)], rev: 3),
      );
      // Sunucuda adisyon boş kalıp iptal oldu; canlı dinleyici bildirmedi.
      repo.current = _order(
        rev: 4,
        status: OrderStatus.cancelled,
        cancelReason: 'empty',
      );
      repo.addErrors.add(_cancelledError);
      repo.ensureGate = Completer<void>();
      await _tapProduct(tester, _ayran);
      await _runQueue(tester);
      expect(repo.addTargets, hasLength(1));
      expect(repo.ensureCalls, 1); // yeni adisyon açılıyor

      await tester.tap(find.byTooltip('Geri'));
      await tester.pump();
      await tester.tap(find.text('Yine de çık'));
      await _settleAfterPop(tester);
      expect(find.text('MASALAR'), findsOneWidget);
      expect(
        _snackTexts(tester),
        contains(
          'Çıkıldı; "Ayran" ×1 kaydedilmedi. Masayı tekrar açıp ekleyin.',
        ),
      );
      expect(_writesOf(tester).isEmpty, isTrue);

      await _reopen(tester);
      expect(find.textContaining('Önceki girişler'), findsNothing);
      await _tapProduct(tester, _ayran);
      await _runQueue(tester);
      repo.ensureGate!.complete();
      await _settle(tester, 10);
      final adds = repo.addTargets;
      expect(adds, hasLength(2));
      expect(adds[0], startsWith('o1:'));
      expect(adds[1], startsWith('o2:'));
      expect(adds[1].split(':').last, isNot(adds[0].split(':').last));
      final snacks = await _watchSnacks(tester, const Duration(seconds: 10));
      expect(snacks.keys.where((t) => t.contains('kaydedilemedi')), isEmpty);
      expect(repo.addTargets, hasLength(2));
    });

    testWidgets('lc-r5-01: devralınan yazma doğrulanamazsa bekleyen Hesabı '
        'Kapat açılmaz, bant görünür; uyarı onaylanınca açılır', (
      tester,
    ) async {
      final repo = await _pumpPage(tester, base);
      repo.addErrors.addAll(List<Object?>.filled(40, _unavailable()));
      await _addThenLeaveAndReopen(tester, repo, _ayran);
      expect(find.text('₺680'), findsWidgets);
      await tester.tap(find.text('Hesabı Kapat'));
      await tester.pump(const Duration(seconds: 1));
      expect(find.textContaining('HESAP'), findsNothing);

      await _exhaustRetries(tester, repo);
      expect(repo.opIdsOf('addProduct'), hasLength(16));
      expect(find.textContaining('HESAP'), findsNothing);
      expect(
        find.textContaining('"Ayran" ×1 kaydı doğrulanamadı (hesaba'),
        findsOneWidget,
      );
      expect(find.text('₺640'), findsWidgets);

      // Uyarı onaylanmadan tekrar basılırsa da açılmaz.
      await _waitSnacksGone(tester);
      await tester.tap(find.text('Hesabı Kapat'));
      await _settle(tester);
      expect(find.textContaining('HESAP'), findsNothing);
      expect(
        find.textContaining(
          '"Ayran" ×1 kaydı doğrulanamadı. Adisyonu kontrol edin',
        ),
        findsOneWidget,
      );

      // Garson kontrol etti, "Tamam": hesap kayıtlı toplamla açılır.
      await tester.tap(find.text('Tamam'));
      await _waitSnacksGone(tester);
      await tester.tap(find.text('Hesabı Kapat'));
      await _settle(tester);
      expect(find.text('HESAP 640.0'), findsOneWidget);
    });

    testWidgets('lc-r5-01: devralınan yazma doğrulanamazsa bekleyen Geri '
        'çıkmaz; garson kilitlenmez', (tester) async {
      final repo = await _pumpPage(tester, base);
      repo.addErrors.addAll(List<Object?>.filled(40, _unavailable()));
      await _addThenLeaveAndReopen(tester, repo, _ayran);
      await tester.tap(find.byTooltip('Geri'));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('MASALAR'), findsNothing);

      await _exhaustRetries(tester, repo);
      expect(find.text('MASALAR'), findsNothing);
      expect(
        find.textContaining('"Ayran" ×1 kaydı doğrulanamadı (hesaba'),
        findsOneWidget,
      );
      // Bandı gördü; ikinci Geri çıkar.
      await tester.tap(find.byTooltip('Geri'));
      await _settle(tester);
      expect(find.text('MASALAR'), findsOneWidget);
    });

    testWidgets('lc-r5-01 kontrol: devralınan yazma uygulanıp snapshot\'ta '
        'görününce bekleyen Hesabı Kapat açılır', (tester) async {
      final repo = await _pumpPage(tester, base);
      repo.addErrors.addAll([_unavailable(), _unavailable()]);
      final op = await _addThenLeaveAndReopen(tester, repo, _ayran);
      await tester.tap(find.text('Hesabı Kapat'));
      await tester.pump(const Duration(seconds: 1));
      expect(find.textContaining('HESAP'), findsNothing);
      // 3. deneme başarılı (aynı kimlik), canlı snapshot onu gösterir.
      await tester.pump(const Duration(seconds: 2));
      await _settle(tester);
      expect(repo.opIdsOf('addProduct'), [op, op, op]);
      repo.emit(
        _order(
          items: [_line(_tantuni, 2), _line(_ayran, 1)],
          appliedOps: ['eski-op', op],
          rev: 4,
        ),
      );
      await _settle(tester);
      expect(find.text('HESAP 680.0'), findsOneWidget);
    });

    testWidgets('lc-r5-01: devralınan yazma kalıcı hatayla reddedilirse '
        'bekleyen Hesabı Kapat açılmaz; hata ürün adıyla BİR KEZ gösterilir', (
      tester,
    ) async {
      final repo = await _pumpPage(tester, base);
      repo.addErrors.addAll([_unavailable(), _unavailable(), _closedError]);
      await _addThenLeaveAndReopen(tester, repo, _ayran);
      await tester.tap(find.text('Hesabı Kapat'));
      final snacks = await _watchSnacks(tester, const Duration(seconds: 14));
      expect(snacks.keys, contains(ayranClosed));
      // Devralan ekran bildirdi; kapanmış ilk ekran tekrarlamadı (iki mesaj
      // ~8 sn sürerdi).
      expect(snacks[ayranClosed], lessThan(6000));
      expect(find.textContaining('HESAP'), findsNothing);
      expect(find.text('₺640'), findsWidgets);
      expect(repo.opIdsOf('addProduct').toSet(), hasLength(1));
      expect(repo.ensureCalls, 0);
    });

    testWidgets('lc-r5-03: devralınan ürünün "açık değil" hatası, 250 ms sonra '
        'gelen kapanış özetiyle silinmez', (tester) async {
      final repo = await _pumpPage(tester, base);
      repo.addErrors.addAll([_unavailable(), _unavailable(), _closedError]);
      await _addThenLeaveAndReopen(tester, repo, _ayran);
      for (
        var i = 0;
        i < 100 && !_snackTexts(tester).contains(ayranClosed);
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(_snackTexts(tester), contains(ayranClosed));
      await tester.pump(const Duration(milliseconds: 250));
      repo.emit(closedBase);
      final snacks = await _watchSnacks(tester, const Duration(seconds: 12));
      expect(snacks[ayranClosed] ?? 0, greaterThan(2500));
      const gone = 'Bu adisyon başka bir cihazda kapatıldı.';
      expect(snacks.keys, contains(gone));
      expect(
        snacks.keys.toList().indexOf(ayranClosed),
        lessThan(snacks.keys.toList().indexOf(gone)),
      );
    });

    testWidgets('lc-r5-03: kapanmış ekranın "açık değil" mesajını, yazmayı '
        'devralmamış yeni ekranın kapanış özeti silmez', (tester) async {
      final repo = await _pumpPage(tester, base);
      repo.addErrors.addAll([_unavailable(), _closedError]);
      await _tapProduct(tester, _ayran);
      await _runQueue(tester);
      await tester.tap(find.byTooltip('Geri'));
      await tester.pump();
      await tester.tap(find.text('Yine de çık'));
      await _settle(tester);
      // 2. deneme "açık değil": kapanmış ekran kök mesajla bildirir.
      for (
        var i = 0;
        i < 60 && !_snackTexts(tester).contains(ayranClosed);
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(_snackTexts(tester), contains(ayranClosed));
      await _reopen(tester);
      expect(find.textContaining('Önceki girişler'), findsNothing);
      repo.emit(closedBase);
      final snacks = await _watchSnacks(tester, const Duration(seconds: 10));
      expect(snacks[ayranClosed] ?? 0, greaterThan(2000));
      expect(snacks.keys, contains('Bu adisyon başka bir cihazda kapatıldı.'));
    });

    for (final mode in const ['sayfada kal', 'Geri', 'Yine de çık']) {
      testWidgets('lc-r5-04 / reg-r5-01: başka cihaz son kalemi silince '
          '(empty) çalışan ürünün sonucu bildirilir ($mode)', (tester) async {
        final repo = await _pumpPage(tester, base);
        repo.addGate = Completer<void>();
        repo.addErrors.add(_cancelledError);
        await _tapProduct(tester, _kola);
        await _runQueue(tester); // Kola çalışıyor
        repo.emit(
          _order(
            rev: 4,
            status: OrderStatus.cancelled,
            cancelReason: 'empty',
            appliedOps: const ['eski-op', 'baska-cihaz'],
          ),
        );
        await _settle(tester);
        const summary =
            'Bu adisyon başka bir cihazda iptal edildi. "Kola" kaydı sürüyor; '
            'sonucu ayrıca bildirilecek.';
        expect(find.text(summary), findsOneWidget);
        if (mode != 'sayfada kal') {
          await tester.tap(find.byTooltip('Geri'));
          await tester.pump();
        }
        if (mode == 'Yine de çık') {
          await tester.tap(find.text('Yine de çık'));
          await _settle(tester);
          expect(find.text('MASALAR'), findsOneWidget);
        }
        // Kola'nın o1 denemesi "açık değil" ile biter.
        repo.addGate!.complete();
        repo.addGate = null;
        await _settle(tester);
        final kola = repo.opIdsOf('addProduct').first;
        if (mode == 'Yine de çık') {
          // Sayfadan çıkıldıktan sonra gelen red: kapanmış ekran yeni adisyon
          // AÇMAZ; ürün adıyla bildirilir.
          expect(repo.ensureCalls, 0);
          expect(repo.addTargets, ['o1:$kola']);
          const error =
              '"Kola" kaydedilemedi: Bu adisyon iptal edilmiş; ürün eklenemez.';
          await _pumpUntilShown(tester, error);
          expect(find.text(error), findsOneWidget);
          expect(_writesOf(tester).isEmpty, isTrue);
          return;
        }
        // Açık ekranda, dokunuştan hemen sonra gelen red: masaya yeni adisyon
        // açılır, AYNI kimlikle bir kez yazılır ve vaat edilen sonuç verilir.
        expect(repo.addTargets, ['o1:$kola', 'o2:$kola']);
        const announce =
            '"Kola" önceki adisyon iptal edildiği için masada açılan yeni '
            'adisyona kaydedildi.';
        await _pumpUntilShown(tester, announce);
        expect(find.text(announce), findsOneWidget);
        expect(
          find.textContaining('kapanan adisyona kaydedilmişti'),
          findsNothing,
        );
        repo.emit(
          _order(
            id: 'o2',
            items: [_line(_kola, 1, id: 'lk')],
            appliedOps: [kola],
            rev: 2,
          ),
        );
        await _settle(tester);
        if (mode == 'Geri') {
          expect(find.text('MASALAR'), findsOneWidget);
        } else {
          expect(find.text('1 ürün'), findsOneWidget);
        }
        expect(_writesOf(tester).isEmpty, isTrue);
      });
    }

    testWidgets('reg-r5-01: "Yine de çık" sonrası (yeniden denemelerden sonra) '
        'gelen "açık değil" reddi yeni adisyon AÇMAZ; ürün adıyla bildirilir', (
      tester,
    ) async {
      // Tablet adisyonu önbellekten açtı; sunucu okuması başarısız
      // (adisyon doğrulanmadı).
      final repo = await _pumpPage(
        tester,
        base,
        setup: (r) => r.getOrderError = _unavailable(),
      );
      repo.addErrors.addAll([_unavailable(), _unavailable(), _closedError]);
      await _tapProduct(tester, _ayran);
      await _runQueue(tester);
      await tester.tap(find.byTooltip('Geri'));
      await tester.pump();
      await tester.tap(find.text('Yine de çık'));
      await _settle(tester);
      expect(find.text('MASALAR'), findsOneWidget);
      // Kasada adisyon Ayran'sız kapatıldı; bağlantı geldi.
      repo.getOrderError = null;
      repo.current = closedBase;
      final snacks = await _watchSnacks(tester, const Duration(seconds: 10));
      expect(repo.ensureCalls, 0);
      expect(repo.addTargets, hasLength(3));
      expect(repo.addTargets.every((t) => t.startsWith('o1:')), isTrue);
      expect(snacks.keys, contains(ayranClosed));
      expect(_writesOf(tester).isEmpty, isTrue);
    });

    testWidgets('reg-r5-01: açık ekranda dakikalar sonra gelen "açık değil" '
        'reddi de yeni adisyon açmaz', (tester) async {
      final repo = await _pumpPage(
        tester,
        base,
        setup: (r) => r.getOrderError = _unavailable(),
      );
      repo.addErrors.addAll([
        for (var i = 0; i < 8; i++) _unavailable(),
        _closedError,
      ]);
      await _tapProduct(tester, _ayran);
      await _runQueue(tester);
      repo.getOrderError = null;
      repo.current = closedBase;
      final snacks = await _watchSnacks(
        tester,
        const Duration(seconds: 100),
        step: const Duration(milliseconds: 500),
      );
      expect(repo.addTargets, hasLength(9));
      expect(repo.ensureCalls, 0);
      expect(snacks.keys, contains(ayranClosed));
      expect(find.text('₺640'), findsWidgets);
    });

    testWidgets('reg-r5-02: son kalemi silip hemen Geri: adisyon boş kalıp '
        'iptal olunca sayfa kapanır', (tester) async {
      final repo = await _pumpPage(
        tester,
        _order(
          items: [_line(_ayran, 1)],
          appliedOps: const ['eski-op'],
          rev: 3,
        ),
      );
      await tester.tap(find.byTooltip('Azalt'));
      await tester.pump();
      await tester.tap(find.byTooltip('Geri'));
      await tester.pump();
      await _runQueue(tester);
      expect(find.text('MASALAR'), findsNothing);
      final op = repo.opIdsOf('changeItemQuantity').single;
      repo.emit(
        _order(
          rev: 4,
          status: OrderStatus.cancelled,
          cancelReason: 'empty',
          appliedOps: ['eski-op', op],
        ),
      );
      await _settle(tester);
      expect(find.text('MASALAR'), findsOneWidget);
      expect(_snackTexts(tester), isEmpty);
    });

    testWidgets('reg-r5-02: yazma bitti, onay beklenirken adisyon boş kalıp '
        'iptal olunca sayfa kapanır', (tester) async {
      final repo = await _pumpPage(
        tester,
        _order(
          items: [_line(_ayran, 1)],
          appliedOps: const ['eski-op'],
          rev: 3,
        ),
      );
      await tester.tap(find.byTooltip('Azalt'));
      await _runQueue(tester);
      final op = repo.opIdsOf('changeItemQuantity').single;
      await tester.tap(find.byTooltip('Geri'));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('MASALAR'), findsNothing);
      repo.emit(
        _order(
          rev: 4,
          status: OrderStatus.cancelled,
          cancelReason: 'empty',
          appliedOps: ['eski-op', op],
        ),
      );
      await _settle(tester);
      expect(find.text('MASALAR'), findsOneWidget);
    });

    testWidgets('reg-r5-02: onay beklenirken başka cihaz (kayıpsız) kapatırsa '
        'sayfa kapanır, mesaj gösterilir', (tester) async {
      final repo = await _pumpPage(tester, base);
      await _tapProduct(tester, _ayran);
      await _runQueue(tester);
      final op = repo.opIdsOf('addProduct').single;
      await tester.tap(find.byTooltip('Geri'));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('MASALAR'), findsNothing);
      repo.emit(
        _order(
          items: [_line(_tantuni, 2), _line(_ayran, 1)],
          appliedOps: ['eski-op', op],
          rev: 4,
          status: OrderStatus.closed,
        ),
      );
      await _settleAfterPop(tester);
      expect(find.text('MASALAR'), findsOneWidget);
      expect(
        _snackTexts(tester),
        contains('Bu adisyon başka bir cihazda kapatıldı.'),
      );
    });

    testWidgets('reg-r5-02: onay beklenirken masadaki BAŞKA açık adisyona '
        'geçilirse çıkış durur', (tester) async {
      final repo = await _pumpPage(
        tester,
        base,
        setup: (r) => r.docs['o3'] = _order(id: 'o3', rev: 1),
      );
      expect(find.textContaining('2 açık adisyon var'), findsOneWidget);
      await _tapProduct(tester, _ayran);
      await _runQueue(tester);
      final op = repo.opIdsOf('addProduct').single;
      await tester.tap(find.byTooltip('Geri'));
      await tester.pump(const Duration(seconds: 1));
      repo.emit(
        _order(
          items: [_line(_tantuni, 2), _line(_ayran, 1)],
          appliedOps: ['eski-op', op],
          rev: 4,
          status: OrderStatus.closed,
        ),
      );
      await _settle(tester);
      // Ekran masadaki diğer açık adisyona (o3) bağlandı: garson görsün.
      expect(find.text('MASALAR'), findsNothing);
      expect(find.textContaining('Henüz ürün eklenmedi'), findsOneWidget);
    });

    testWidgets('reg-r5-03: başka cihaz adisyonu İPTAL edince çalışan ürünün '
        'sonucu "hesapta" denmeden bildirilir', (tester) async {
      final repo = await _pumpPage(tester, base);
      repo.addGate = Completer<void>();
      await _tapProduct(tester, _kola);
      await _runQueue(tester);
      repo.emit(
        _order(
          items: [_line(_tantuni, 2)],
          rev: 9,
          status: OrderStatus.cancelled,
          cancelReason: 'manual',
        ),
      );
      await _settle(tester);
      expect(
        find.text(
          'Bu adisyon başka bir cihazda iptal edildi. "Kola" kaydı sürüyor; '
          'sonucu ayrıca bildirilecek.',
        ),
        findsOneWidget,
      );
      repo.addGate!.complete();
      await _runQueue(tester);
      const text =
          '"Kola" iptal edilen adisyona yazılmıştı; hiçbir hesapta yok. '
          'Gerekiyorsa masayı açıp yeniden ekleyin.';
      await _pumpUntilShown(tester, text);
      expect(find.text(text), findsOneWidget);
      expect(find.textContaining('hesapta yer alıyor'), findsNothing);
    });

    testWidgets('reg-r5-03: adisyon SİLİNİNCE çalışan ürünün sonucu '
        '"silinen adisyona" diye bildirilir', (tester) async {
      final repo = await _pumpPage(tester, base);
      repo.addGate = Completer<void>();
      await _tapProduct(tester, _kola);
      await _runQueue(tester);
      repo.emitDeleted('o1');
      await _settle(tester);
      expect(
        find.text(
          'Bu adisyon başka bir cihazda silindi. "Kola" kaydı sürüyor; '
          'sonucu ayrıca bildirilecek.',
        ),
        findsOneWidget,
      );
      repo.addGate!.complete();
      await _runQueue(tester);
      const text =
          '"Kola" silinen adisyona yazılmıştı; hiçbir hesapta yok. '
          'Gerekiyorsa masayı açıp yeniden ekleyin.';
      await _pumpUntilShown(tester, text);
      expect(find.text(text), findsOneWidget);
    });

    for (final closed in const [false, true]) {
      testWidgets('fc6-01: doğrulanmamış adisyon '
          '${closed ? 'KAPANINCA' : 'İPTAL edilince'} yeniden denenen ürün '
          'için "yeni adisyona yazılıyor" denmez; sonucu duruma göre '
          'bildirilir', (tester) async {
        // Tablet adisyonu önbellekten açtı; sunucu okuması başarısız
        // (adisyon doğrulanmadı).
        final repo = await _pumpPage(
          tester,
          base,
          setup: (r) => r.getOrderError = _unavailable(),
        );
        // İlk deneme belirsiz (commit aslında indi); kayıt AYNI kimlikle
        // yeniden deneyecek (ikinci deneme o1'de no-op olarak başarılı).
        repo.addErrors.add(_unavailable());
        await _tapProduct(tester, _ayran);
        await _runQueue(tester);
        final ayran = repo.opIdsOf('addProduct').single;
        repo.emit(
          _order(
            items: [_line(_tantuni, 2), _line(_ayran, 1)],
            appliedOps: ['eski-op', ayran],
            rev: 4,
            status: closed ? OrderStatus.closed : OrderStatus.cancelled,
            cancelReason: closed ? null : 'manual',
          ),
        );
        await _settle(tester);
        final snacks = _snackTexts(tester);
        expect(
          snacks.any((t) => t.contains('yeni adisyona yazılıyor')),
          isFalse,
        );
        expect(
          snacks,
          contains(
            '${closed ? 'Bu adisyon başka bir cihazda kapatıldı.' : 'Bu adisyon başka bir cihazda iptal edildi.'} '
            '"Ayran" kaydı sürüyor; sonucu ayrıca bildirilecek.',
          ),
        );
        final outcome =
            closed
                ? '"Ayran" kapanan adisyona kaydedilmişti; hesapta yer alıyor.'
                : '"Ayran" iptal edilen adisyona yazılmıştı; hiçbir hesapta '
                    'yok. Gerekiyorsa masayı açıp yeniden ekleyin.';
        await _pumpUntilShown(tester, outcome);
        expect(find.text(outcome), findsOneWidget);
        // Yeni adisyon açılmadı; aynı kimlik yalnızca o1'e gönderildi.
        expect(repo.ensureCalls, 0);
        expect(repo.addTargets, ['o1:$ayran', 'o1:$ayran']);
        expect(_writesOf(tester).isEmpty, isTrue);
      });
    }
  });
}
