import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart' show FieldValue;

import '../firebase/firestore_paths.dart';
import '../firebase/firestore_service.dart';
import '../models/order_model.dart';
import '../models/sales_report.dart';
import 'order_mutations.dart';

export 'order_mutations.dart' show OrderException, OrderNotOpenException;

/// Sipariş yönetimi: canlı çalışma için stream + transaction tabanlı.
/// - Aynı masada iki cihaz aynı anda düzenleme yaparsa veri kaybı olmaz.
/// - Aynı sipariş iki kere kapatılmaz (status==open kontrolü transaction içinde).
/// - Para hesapları [OrderMutations] içinde, kuruş bazında ve test edilmiş.
class OrderRepository {
  OrderRepository(this._firestore);
  final FirestoreService _firestore;

  static int _nowMs() => DateTime.now().millisecondsSinceEpoch;

  static final Random _rng = Random.secure();

  /// Satır / tahsilat / işlem id'si: zaman + rastgele ek.
  ///
  /// Rastgele ek şart: tahsilat ve işlem kimlikleri "zaten uygulanmış mı"
  /// kontrolünde kullanılır. İki cihaz aynı anda (web'de milisaniye
  /// çözünürlük) aynı kimliği üretirse ikinci işlem yanlışlıkla
  /// "uygulanmış" sayılıp YAZILMAZDI.
  static String _newId([String salt = '']) {
    final micros = DateTime.now().microsecondsSinceEpoch;
    // NOT: `1 << 32` web'de (JS 32-bit kaydırma) 0 olur ve RangeError
    // verir; üst sınır sabit yazılır.
    final rand = _rng.nextInt(0x7FFFFFFF).toRadixString(36).padLeft(6, '0');
    final tail =
        salt.isEmpty ? '' : '_${salt.length > 6 ? salt.substring(0, 6) : salt}';
    return '$micros$tail-$rand';
  }

  List<OrderModel> _toOrders(List<Map<String, dynamic>> list) =>
      list.map((m) => OrderModel.fromMap(m, m['id'] as String?)).toList();

  /// Bu masa/paket slotu için açık sipariş (birden çok varsa en eskisi).
  /// [serverOnly]: önbelleğe düşmeden sunucudan oku (karar verilecekse).
  Future<OrderModel?> getOpenOrder(
    String tenantId, {
    String? tableId,
    required bool isPackage,
    bool serverOnly = false,
  }) async {
    final filters = <QueryFilter>[
      const QueryFilter(field: 'status', value: 'open'),
      if (tableId != null)
        QueryFilter(field: 'tableId', value: tableId)
      else
        const QueryFilter(field: 'isPackage', value: true),
    ];
    final list = await _firestore.getCollection(
      FirestorePaths.orders(tenantId),
      whereFilters: filters,
      serverOnly: serverOnly,
    );
    return OrderModel.openOrderFor(
      _toOrders(list),
      tableId: tableId,
      isPackage: isPackage,
    );
  }

  /// [serverOnly]: önbellek yerine sunucudaki güncel hali (ör. yazılan bir
  /// değişikliğin canlı dinleyiciye henüz ulaşmadığı durumda doğrulamak için).
  Future<OrderModel?> getOrder(
    String tenantId,
    String orderId, {
    bool serverOnly = false,
  }) async {
    final m = await _firestore.getDocument(
      FirestorePaths.order(tenantId, orderId),
      serverOnly: serverOnly,
    );
    if (m == null) return null;
    return OrderModel.fromMap(m, m['id'] as String?);
  }

  /// Belirli bir siparişin canlı stream'i. Adisyon ekranı buna abone olur.
  Stream<OrderModel?> streamOrder(String tenantId, String orderId) {
    return _firestore
        .streamDocument(FirestorePaths.order(tenantId, orderId))
        .map(
          (m) => m == null ? null : OrderModel.fromMap(m, m['id'] as String?),
        );
  }

  /// Açık sipariş yoksa oluşturur, varsa mevcut id'yi döner.
  ///
  /// İki cihaz aynı anda boş masaya ilk ürünü eklerse iki sipariş oluşabilir
  /// (Firestore istemcisinde sorgu transaction içinde yapılamaz). Bu durumda
  /// oluşturduktan sonra tekrar sorgulanır; tüm cihazlar aynı kurala göre
  /// (en eski) tek siparişte birleşir, kendi açtığımız BOŞ fazlalık iptal
  /// edilir.
  ///
  /// Sorgular ve oluşturma SUNUCUDA yapılır: bağlantı yoksa hemen hata verir.
  /// (Eskiden `set()` çevrimdışı kuyruğa giriyor, ekran sonsuza kadar
  /// "Kaydediliyor" diye bekliyor, bağlantı gelince boş bir adisyon açılıyordu.)
  Future<String> ensureOpenOrder(
    String tenantId, {
    String? tableId,
    required bool isPackage,
  }) async {
    if (tableId == null && !isPackage) {
      throw const OrderException('Masa bilgisi eksik; adisyon açılamadı.');
    }
    final existing = await getOpenOrder(
      tenantId,
      tableId: tableId,
      isPackage: isPackage,
      serverOnly: true,
    );
    if (existing != null) return existing.id;

    final newDoc =
        _firestore.db.collection(FirestorePaths.orders(tenantId)).doc();
    final createdAt = _nowMs();
    await _firestore.runTransaction((tx) async {
      final snap = await tx.get(newDoc);
      if (snap.exists) return; // önceki deneme yazılmış
      tx.set(newDoc, {
        'tableId': tableId,
        'isPackage': isPackage,
        'status': OrderStatus.open.name,
        'items': <Map<String, dynamic>>[],
        'payments': <Map<String, dynamic>>[],
        'createdAt': createdAt,
        'updatedAt': createdAt,
        // Sunucu commit zamanı: asıl adisyon seçimi buna göre yapılır
        // (OrderModel.pickCanonical). Yalnızca transaction ile yazılır.
        'openedAt': FieldValue.serverTimestamp(),
        'rev': 0,
      });
    });

    final OrderModel? canonical;
    try {
      canonical = await getOpenOrder(
        tenantId,
        tableId: tableId,
        isPackage: isPackage,
        serverOnly: true,
      );
    } catch (_) {
      // Tekrar sorgu başarısızsa kendi siparişimizle devam ederiz.
      return newDoc.id;
    }
    if (canonical != null && canonical.id != newDoc.id) {
      try {
        await _cancelIfEmpty(tenantId, newDoc.id);
      } catch (_) {
        // İptal yazılamadı: boş kopya açık kalabilir (zararsız; tüm cihazlar
        // asıl adisyonu seçer). Asıl adisyonla devam etmek doğru olan.
      }
      return canonical.id;
    }
    return newDoc.id;
  }

  /// Yalnızca hiç kalemi ve tahsilatı olmayan açık siparişi iptal eder.
  Future<void> _cancelIfEmpty(String tenantId, String orderId) async {
    final ref = _firestore.db.doc(FirestorePaths.order(tenantId, orderId));
    await _firestore.runTransaction((tx) async {
      final snap = await tx.get(ref);
      if (!snap.exists) return;
      final data = snap.data() as Map<String, dynamic>;
      if (data['status'] != OrderStatus.open.name) return;
      if (OrderMutations.readItems(data).isNotEmpty) return;
      if (OrderMutations.readPayments(data).isNotEmpty) return;
      final now = _nowMs();
      tx.update(ref, {
        'status': OrderStatus.cancelled.name,
        'cancelledAt': now,
        'cancelReason': 'duplicate',
        'updatedAt': now,
        'rev': _nextRev(data),
      });
    });
  }

  /// Her adisyon yazımında 1 artan sayaç. Sunucu kuralı (2. aşama) bunu
  /// zorunlu kılınca, güncellenmemiş eski sürüm tabletler hatalı kayıt
  /// yazamaz (izin hatası alır). Bkz. firestore.rules.
  static int _nextRev(Map<String, dynamic> data) {
    final rev = data['rev'];
    return (rev is num ? rev.toInt() : 0) + 1;
  }

  /// Belgenin son `updatedAt` değeri (işlem zaten uygulanmışsa ekran bunu
  /// bekler).
  static int _updatedAtOf(Map<String, dynamic> data) {
    final v = data['updatedAt'];
    return v is num ? v.toInt() : 0;
  }

  /// Transaction yardımcısı: belgeyi okur, [build] ile güncellemeyi üretir.
  Future<T> _mutate<T>(
    String tenantId,
    String orderId,
    ({Map<String, dynamic> update, T result}) Function(
      Map<String, dynamic> data,
    )
    build,
  ) {
    final ref = _firestore.db.doc(FirestorePaths.order(tenantId, orderId));
    return _firestore.runTransaction((tx) async {
      final snap = await tx.get(ref);
      if (!snap.exists) {
        throw const OrderException('Adisyon bulunamadı.');
      }
      final data = Map<String, dynamic>.from(snap.data() as Map);
      final out = build(data);
      // Boş güncelleme: işlem zaten uygulanmış (aynı tahsilat / işlem
      // kimliği) → hiçbir şey yazılmaz.
      if (out.update.isNotEmpty) {
        tx.update(ref, {...out.update, 'rev': _nextRev(data)});
      }
      return out.result;
    });
  }

  /// Ürün ekler (aynı ürün + aynı fiyat satırı varsa adedini artırır).
  /// Dönen değer: belgeye yazılan `updatedAt` (ms); işlem zaten uygulanmışsa
  /// belgenin mevcut `updatedAt` değeri. Ekran bunu, bekleyen iyimser
  /// değişikliğin hangi snapshot ile kapsandığını anlamak için kullanır.
  ///
  /// [opId] / [lineId]: çağıran kendi yeniden denemelerinde (belirsiz
  /// bağlantı hatası) AYNI kimlikleri gönderir; ilk deneme yazılmışsa
  /// tekrar gönderim hiçbir şey yazmaz (OrderMutations.opApplied).
  Future<int> addProduct(
    String tenantId,
    String orderId, {
    required String productId,
    required String productName,
    required double unitPrice,
    int quantity = 1,
    String? opId,
    String? lineId,
  }) {
    // Kimlikler transaction DIŞINDA: yeniden denemede aynı kalır, ürün iki
    // kez eklenmez. Ekran kendi kimliğini verirse kendi yeniden denemeleri
    // de korunur.
    final op = opId ?? newOpId();
    final line = lineId ?? newLineId(productId);
    return _mutate<int>(tenantId, orderId, (data) {
      final now = _nowMs();
      final update = OrderMutations.addProduct(
        data,
        productId: productId,
        productName: productName,
        unitPrice: unitPrice,
        quantity: quantity,
        newLineId: line,
        nowMs: now,
        opId: op,
      );
      return (
        update: update,
        result: update.isEmpty ? _updatedAtOf(data) : now,
      );
    });
  }

  /// Ürün ekleme / adet değiştirme için işlem kimliği.
  static String newOpId() => _newId('op');

  /// Ürün eklemede açılacak yeni satırın id'si (yeniden denemelerde aynı
  /// kalsın diye çağıran bir kez üretip saklar).
  static String newLineId(String productId) => _newId(productId);

  /// Satırın adedini [delta] kadar değiştirir; 0'da satırı siler. Son kalem
  /// silinip adisyon tamamen boşalırsa adisyon 'empty' nedeniyle iptal olur.
  /// Dönen değer: yazılan `updatedAt` (ms).
  Future<int> changeItemQuantity(
    String tenantId,
    String orderId, {
    String? itemId,
    String? productId,
    double? unitPrice,
    required int delta,
    String? opId,
  }) {
    final op = opId ?? newOpId();
    return _mutate<int>(tenantId, orderId, (data) {
      final now = _nowMs();
      final update = OrderMutations.changeItemQuantity(
        data,
        itemId: itemId,
        productId: productId,
        unitPrice: unitPrice,
        delta: delta,
        nowMs: now,
        opId: op,
      );
      return (
        update: update,
        result: update.isEmpty ? _updatedAtOf(data) : now,
      );
    });
  }

  /// Kalan tutarın tamamını tahsil edip kapatır.
  /// [expectedAmount]: ekranda gösterilen kalan; farklıysa işlem yapılmaz.
  Future<PartialPaymentResult> closeOrder(
    String tenantId,
    String orderId,
    PaymentType paymentType, {
    double? expectedAmount,
  }) {
    // Kimlik transaction DIŞINDA üretilir: transaction yeniden denenirse
    // aynı tahsilat ikinci kez yazılmaz (OrderMutations.alreadyApplied).
    final paymentId = _newId(paymentType.name);
    return _mutate(tenantId, orderId, (data) {
      final r = OrderMutations.closeRemaining(
        data,
        type: paymentType,
        expectedKurus:
            expectedAmount == null
                ? null
                : OrderMutations.toKurus(expectedAmount),
        paymentId: paymentId,
        nowMs: _nowMs(),
      );
      return (
        update: r.update,
        result: PartialPaymentResult(
          amount: r.chargedKurus / 100.0,
          orderClosed: true,
        ),
      );
    });
  }

  /// Kalem bazlı (parçalı) tahsilat. [selections]: itemId → adet.
  /// [expectedAmount]: ekranda gösterilen tahsil tutarı.
  /// [expectedRemaining]: ekranda gösterilen kalan; farklıysa işlem yapılmaz
  /// (yanıtı kaybolmuş bir tahsilatın tekrar alınmasını önler).
  Future<PartialPaymentResult> recordPartialPayment(
    String tenantId,
    String orderId, {
    required PaymentType paymentType,
    required Map<String, int> selections,
    double? expectedAmount,
    double? expectedRemaining,
  }) {
    final paymentId = _newId(paymentType.name);
    return _mutate(tenantId, orderId, (data) {
      final r = OrderMutations.payItems(
        data,
        type: paymentType,
        selections: selections,
        expectedKurus:
            expectedAmount == null
                ? null
                : OrderMutations.toKurus(expectedAmount),
        expectedRemainingKurus:
            expectedRemaining == null
                ? null
                : OrderMutations.toKurus(expectedRemaining),
        paymentId: paymentId,
        nowMs: _nowMs(),
      );
      return (
        update: r.update,
        result: PartialPaymentResult(
          amount: r.chargedKurus / 100.0,
          orderClosed: r.closed,
        ),
      );
    });
  }

  /// Elle girilen tutarı tahsil eder (kalem seçmeden).
  /// [expectedRemaining]: ekranda gösterilen kalan; farklıysa işlem yapılmaz.
  Future<PartialPaymentResult> recordAmountPayment(
    String tenantId,
    String orderId, {
    required PaymentType paymentType,
    required double amount,
    double? expectedRemaining,
  }) {
    final kurus = OrderMutations.toKurus(amount);
    if (kurus <= 0) {
      return Future.error(const OrderException('Geçerli bir tutar girin.'));
    }
    final paymentId = _newId(paymentType.name);
    return _mutate(tenantId, orderId, (data) {
      final r = OrderMutations.payAmount(
        data,
        type: paymentType,
        amountKurus: kurus,
        expectedRemainingKurus:
            expectedRemaining == null
                ? null
                : OrderMutations.toKurus(expectedRemaining),
        paymentId: paymentId,
        nowMs: _nowMs(),
      );
      return (
        update: r.update,
        result: PartialPaymentResult(
          amount: r.chargedKurus / 100.0,
          orderClosed: r.closed,
        ),
      );
    });
  }

  /// Müşteri / adres / telefon notunu günceller (paket siparişler için).
  /// Boş string verilirse alan silinir.
  Future<void> updateCustomerNote(
    String tenantId,
    String orderId,
    String? note,
  ) async {
    final trimmed = note?.trim();
    await _mutate<void>(tenantId, orderId, (data) {
      OrderMutations.ensureOpen(data, 'not değiştirilemez');
      final update = <String, dynamic>{'updatedAt': _nowMs()};
      // Not alanı silme: Firestore'da alan `null` yazılır; model null/boşu
      // "not yok" olarak okur.
      update['customerNote'] =
          (trimmed == null || trimmed.isEmpty) ? null : trimmed;
      return (update: update, result: null);
    });
  }

  /// Açık siparişi iptal eder (silmez; iz bırakır). Tahsilat alınmışsa
  /// iptal edilemez.
  Future<void> cancelOrder(String tenantId, String orderId) {
    final op = newOpId();
    return _mutate<void>(tenantId, orderId, (data) {
      return (
        update: OrderMutations.cancel(data, nowMs: _nowMs(), opId: op),
        result: null,
      );
    });
  }

  /// Ana ekranda kullanılan: tüm açık siparişlerin canlı listesi.
  Stream<List<OrderModel>> streamOpenOrders(String tenantId) {
    return _firestore
        .streamCollection(
          FirestorePaths.orders(tenantId),
          whereFilters: [const QueryFilter(field: 'status', value: 'open')],
        )
        .map(_toOrders);
  }

  /// Kapanış zamanı [start, end) aralığındaki siparişler (canlı).
  ///
  /// Yalnızca `closedAt` üzerinde aralık sorgusu yapılır (tek alanlı
  /// otomatik indeks yeterli; bileşik indeks gerekmez). Açık ve iptal
  /// siparişlerde `closedAt` yoktur; yine de status istemcide süzülür.
  /// Önceki sürüm TÜM kapalı siparişleri indirip istemcide süzüyordu.
  Stream<List<OrderModel>> streamClosedOrdersInRange(
    String tenantId, {
    required DateTime start,
    required DateTime end,
  }) {
    return _firestore
        .streamCollection(
          FirestorePaths.orders(tenantId),
          whereFilters: [
            QueryFilter(
              field: 'closedAt',
              value: start.millisecondsSinceEpoch,
              type: QueryFilterType.isGreaterThanOrEqualTo,
            ),
            QueryFilter(
              field: 'closedAt',
              value: end.millisecondsSinceEpoch,
              type: QueryFilterType.isLessThan,
            ),
          ],
        )
        .map((list) => _toOrders(list).where((o) => o.isClosed).toList());
  }

  /// Aralığın satış raporu (canlı). Rapor ekranı ve Z raporu bunu kullanır.
  Stream<SalesReport> streamSalesReport(
    String tenantId, {
    required DateTime start,
    required DateTime end,
  }) {
    return streamClosedOrdersInRange(tenantId, start: start, end: end).map(
      (orders) => SalesReport.build(orders: orders, start: start, end: end),
    );
  }
}

/// Tahsilat sonucu: alınan tutar ve sipariş kapandı mı.
class PartialPaymentResult {
  const PartialPaymentResult({required this.amount, required this.orderClosed});
  final double amount;
  final bool orderClosed;
}
