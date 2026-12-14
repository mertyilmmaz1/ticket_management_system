import '../models/order_model.dart';

/// Kullanıcıya gösterilecek, Türkçe iş kuralı hatası.
/// (StateError.toString() "Bad state: ..." öneki eklediği için ayrı sınıf.)
class OrderException implements Exception {
  const OrderException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Adisyon açık değil (kapatılmış / iptal edilmiş): işlem belgeye
/// UYGULANMADI. (Ürün ekleme / adet değiştirmede işlem kimliği bundan ÖNCE
/// kontrol edilir; daha önce uygulanmış bir işlem bu hatayı almaz.) Ekran bu
/// hatayı ayırt eder: kaydedilemeyen ürün adıyla bildirilir ve "adisyon
/// kapatıldı" özetiyle birbirini ekrandan silmez.
class OrderNotOpenException extends OrderException {
  const OrderNotOpenException(super.message);
}

/// Sipariş belgesi üzerinde yapılan TÜM para/adet hesapları.
///
/// Saf fonksiyonlar: Firestore transaction'ı içinde okunan ham `data`
/// haritasını alır, yazılacak `update` haritasını döner. Böylece kurallar
/// birim testlerle doğrulanabilir (test/order_mutations_test.dart).
///
/// Para kuralları (canlı veri güvenliği):
///  - Tüm toplamlar KURUŞ (int) ile yapılır.
///  - Kalan = Σ(kalem) − Σ(tahsilat). Kalem bazlı ödeme (paidQuantity) tek
///    başına kalan tutarı belirlemez; "manuel tutar" tahsilatları da sayılır.
///  - Ekranda gösterilen tutar [expectedKurus] ile gönderilir; transaction
///    anındaki tutar farklıysa (başka cihaz ürün ekledi / tahsilat aldı)
///    HİÇBİR ŞEY yazılmaz ve kullanıcı uyarılır.
///  - Tahsilat hiçbir zaman kalan tutarı aşamaz.
class OrderMutations {
  OrderMutations._();

  static int toKurus(num v) => (v * 100).round();

  static int _int(Object? v) => v is num ? v.toInt() : 0;

  static double _double(Object? v) => v is num ? v.toDouble() : 0.0;

  static List<Map<String, dynamic>> readItems(Map<String, dynamic> data) =>
      (data['items'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();

  static List<Map<String, dynamic>> readPayments(Map<String, dynamic> data) =>
      (data['payments'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();

  static int itemUnitKurus(Map<String, dynamic> m) =>
      toKurus(_double(m['unitPrice']));

  static int itemsTotalKurus(List<Map<String, dynamic>> items) =>
      items.fold(0, (s, m) => s + itemUnitKurus(m) * _int(m['quantity']));

  static int paymentsTotalKurus(List<Map<String, dynamic>> payments) =>
      payments.fold(0, (s, p) => s + toKurus(_double(p['amount'])));

  static void ensureOpen(Map<String, dynamic> data, String action) {
    final status = data['status'];
    if (status == OrderStatus.open.name) return;
    if (status == OrderStatus.cancelled.name) {
      throw OrderNotOpenException('Bu adisyon iptal edilmiş; $action.');
    }
    throw OrderNotOpenException('Bu adisyon kapatılmış; $action.');
  }

  /// Ekranla aynı biçim: ₺1.250 / ₺1.250,50 (binlik ayraç nokta).
  static String tl(int kurus) {
    final negative = kurus < 0;
    final abs = kurus.abs();
    final digits = (abs ~/ 100).toString();
    final buf = StringBuffer();
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) buf.write('.');
      buf.write(digits[i]);
    }
    final cents = abs % 100;
    final body =
        cents == 0 ? '$buf' : '$buf,${cents.toString().padLeft(2, '0')}';
    return '${negative ? '-' : ''}₺$body';
  }

  // ───────────────────────────────────────────────────────────────────────
  // İşlem kimlikleri (ürün ekleme / adet değiştirme)
  // ───────────────────────────────────────────────────────────────────────

  /// Belgede saklanan son işlem kimliği sayısı.
  static const int appliedOpsLimit = 40;

  /// Bu [opId] ile işlem zaten uygulanmış mı?
  ///
  /// Firestore, yanıtı kaybolan bir commit'i (ör. Wi-Fi kopması) yeniden
  /// dener; ilk deneme sunucuya yazılmışsa ikinci deneme AYNI ürünü bir kez
  /// daha eklerdi (2 Tantuni → 4). Kimlik transaction dışında üretilir ve
  /// belgeye yazılır; tekrar gelirse hiçbir şey yapılmaz.
  static bool opApplied(Map<String, dynamic> data, String? opId) {
    if (opId == null) return false;
    final list = data['appliedOps'];
    return list is List && list.contains(opId);
  }

  static List<String> _withOp(Map<String, dynamic> data, String opId) {
    final raw = data['appliedOps'];
    final list = <String>[
      if (raw is List)
        for (final e in raw)
          if (e is String) e,
      opId,
    ];
    return list.length > appliedOpsLimit
        ? list.sublist(list.length - appliedOpsLimit)
        : list;
  }

  static OrderException changedElsewhere(int actualKurus) => OrderException(
    'Hesap başka bir cihazda değişti. Güncel kalan tutar ${tl(actualKurus)}. '
    'Lütfen tutarı kontrol edip tekrar deneyin.',
  );

  // ───────────────────────────────────────────────────────────────────────
  // Ürün ekleme / adet değiştirme
  // ───────────────────────────────────────────────────────────────────────

  /// Ürün ekler. Aynı ürün AYNI fiyattan (ve notsuz) bir satır varsa adedini
  /// artırır; fiyat değişmişse YENİ satır açar. Eski davranış mevcut satırın
  /// fiyatını eziyordu → önceden ödenmiş adetlerin fiyatı geriye dönük
  /// değişiyor, ciro ile tahsilat ayrışıyordu.
  static Map<String, dynamic> addProduct(
    Map<String, dynamic> data, {
    required String productId,
    required String productName,
    required double unitPrice,
    required String newLineId,
    required int nowMs,
    int quantity = 1,
    String? opId,
  }) {
    if (opApplied(data, opId)) return const <String, dynamic>{};
    ensureOpen(data, 'ürün eklenemez');
    if (quantity <= 0) throw const OrderException('Geçersiz adet.');
    if (unitPrice < 0) throw const OrderException('Geçersiz ürün fiyatı.');
    final items = readItems(data);
    ensureNoCarryOver(data, items);
    final unitKurus = toKurus(unitPrice);
    final idx = items.indexWhere(
      (m) =>
          m['productId'] == productId &&
          itemUnitKurus(m) == unitKurus &&
          (m['note'] == null || (m['note'] as String).trim().isEmpty),
    );
    if (idx >= 0) {
      items[idx] = {
        ...items[idx],
        'quantity': _int(items[idx]['quantity']) + quantity,
      };
    } else {
      items.add({
        'id': newLineId,
        'productId': productId,
        'productName': productName,
        'unitPrice': unitPrice,
        'quantity': quantity,
        'paidQuantity': 0,
      });
    }
    return {
      'items': items,
      'updatedAt': nowMs,
      if (opId != null) 'appliedOps': _withOp(data, opId),
    };
  }

  /// Eski sürümden kalma: tahsilatı kalemlerinden FAZLA olan açık adisyon
  /// (kalemleri silinmiş ya da azaltılmış). Yeni müşterinin ürünleri buna
  /// eklenirse önceki müşterinin parası yeni hesaptan sessizce düşülür.
  /// Önce bu adisyon kapatılmalı (fark raporda Mutabakat'ta görünür).
  static void ensureNoCarryOver(
    Map<String, dynamic> data,
    List<Map<String, dynamic>> items,
  ) {
    final paid = paymentsTotalKurus(readPayments(data));
    if (paid <= 0) return;
    if (items.isEmpty) throw leftoverPayment(paid);
    final excess = paid - itemsTotalKurus(items);
    if (excess > 0) throw excessPayment(excess);
  }

  static OrderException excessPayment(int excessKurus) => OrderException(
    'Bu adisyonda tahsilat, hesap toplamını ${tl(excessKurus)} aşıyor '
    '(eski sürüm kaydı). Yeni ürün eklemeden önce "Hesabı Kapat" ile bu '
    'adisyonu kapatın; fark raporda Mutabakat altında görünür.',
  );

  static OrderException leftoverPayment(int paidKurus) => OrderException(
    'Bu adisyonda önceki müşteriden ${tl(paidKurus)} tahsilat kalmış '
    '(kalemleri eski sürümde silinmiş). Yeni ürün eklemeden önce '
    '"Hesabı Kapat" ile bu adisyonu kapatın; tutar raporda Mutabakat '
    'altında görünür.',
  );

  /// Var olan bir satırın adedini [delta] kadar değiştirir (satır id ile).
  /// 0'a inerse satır silinir. Ödenmiş adedin ve tahsil edilmiş tutarın
  /// altına düşülemez.
  ///
  /// [itemId] bilinmiyorsa (ekranda yeni eklenen satır henüz sunucudan
  /// gelmediyse) satır, [productId] + [unitPrice] ile addProduct'ın
  /// birleştirme kuralına göre (aynı ürün, aynı fiyat, notsuz) transaction
  /// İÇİNDE bulunur.
  static Map<String, dynamic> changeItemQuantity(
    Map<String, dynamic> data, {
    String? itemId,
    String? productId,
    double? unitPrice,
    required int delta,
    required int nowMs,
    String? opId,
  }) {
    if (opApplied(data, opId)) return const <String, dynamic>{};
    ensureOpen(data, 'değişiklik yapılamaz');
    final items = readItems(data);
    if (delta > 0) ensureNoCarryOver(data, items);
    final int idx;
    if (itemId != null) {
      idx = items.indexWhere((m) => m['id'] == itemId);
    } else if (productId != null && unitPrice != null) {
      final unitKurus = toKurus(unitPrice);
      idx = items.indexWhere(
        (m) =>
            m['productId'] == productId &&
            itemUnitKurus(m) == unitKurus &&
            (m['note'] == null || (m['note'] as String).trim().isEmpty),
      );
    } else {
      throw const OrderException('Kalem bilgisi eksik.');
    }
    if (idx < 0) {
      throw const OrderException(
        'Kalem bulunamadı (başka bir cihazda silinmiş olabilir).',
      );
    }
    final m = items[idx];
    final qty = _int(m['quantity']);
    final paid = _int(m['paidQuantity']);
    final newQty = qty + delta;
    if (newQty < paid) {
      throw OrderException(
        '"${m['productName']}" kaleminden $paid adet tahsil edildi; '
        'bunun altına düşürülemez.',
      );
    }
    if (newQty <= 0) {
      items.removeAt(idx);
    } else {
      items[idx] = {...m, 'quantity': newQty};
    }
    final payments = readPayments(data);
    if (delta < 0) {
      final paidKurus = paymentsTotalKurus(payments);
      final newTotal = itemsTotalKurus(items);
      if (newTotal < paidKurus) {
        throw OrderException(
          'Bu adisyonda ${tl(paidKurus)} tahsil edildi; hesap toplamı '
          'bunun altına düşürülemez.',
        );
      }
    }
    final update = <String, dynamic>{
      'items': items,
      'updatedAt': nowMs,
      if (opId != null) 'appliedOps': _withOp(data, opId),
    };
    // Son kalem silindi, tahsilat ve paket notu da yoksa adisyon boş
    // kalmasın ("Açık ₺0" diye takılı kalan masa). İz bırakarak iptal edilir;
    // masaya yeni ürün eklenince yeni adisyon açılır.
    final note = (data['customerNote'] as String?)?.trim() ?? '';
    if (items.isEmpty && payments.isEmpty && note.isEmpty) {
      update['status'] = OrderStatus.cancelled.name;
      update['cancelledAt'] = nowMs;
      update['cancelReason'] = 'empty';
    }
    return update;
  }

  // ───────────────────────────────────────────────────────────────────────
  // Tahsilat
  // ───────────────────────────────────────────────────────────────────────

  static void _markAllPaid(List<Map<String, dynamic>> items) {
    for (var i = 0; i < items.length; i++) {
      items[i] = {...items[i], 'paidQuantity': _int(items[i]['quantity'])};
    }
  }

  static Map<String, dynamic> _closeFields(
    Map<String, dynamic> update,
    PaymentType type,
    int nowMs,
  ) {
    update['status'] = OrderStatus.closed.name;
    update['closedAt'] = nowMs;
    update['paymentType'] = type.name;
    return update;
  }

  /// Aynı [paymentId] ile tahsilat zaten yazılmışsa (transaction'ın yeniden
  /// denenmesi), ikinci kez yazmadan o kaydın sonucunu döndürür.
  static ({int chargedKurus, bool closed})? alreadyApplied(
    Map<String, dynamic> data,
    String paymentId,
  ) {
    for (final p in readPayments(data)) {
      if (p['id'] == paymentId) {
        return (
          chargedKurus: toKurus(_double(p['amount'])),
          closed: data['status'] == OrderStatus.closed.name,
        );
      }
    }
    // Tahsilat yazılmadan yapılan kapanış (kalan 0) işlem kimliği olarak
    // saklanır; yeniden denemede "zaten kapatılmış" hatası verilmez.
    if (opApplied(data, paymentId)) {
      return (
        chargedKurus: 0,
        closed: data['status'] == OrderStatus.closed.name,
      );
    }
    return null;
  }

  /// Kalan tutarın TAMAMINI [type] ile tahsil edip adisyonu kapatır.
  ///
  /// Kalan, kalem adetlerinden değil PARA üzerinden hesaplanır:
  /// kalan = Σ kalem − Σ tahsilat. (Eski hata: önce 200 TL manuel tutar
  /// alınmış 500 TL'lik hesapta "kapat" 500 TL daha kaydediyordu.)
  static ({Map<String, dynamic> update, int chargedKurus}) closeRemaining(
    Map<String, dynamic> data, {
    required PaymentType type,
    required int? expectedKurus,
    required String paymentId,
    required int nowMs,
  }) {
    final done = alreadyApplied(data, paymentId);
    if (done != null) {
      return (
        update: const <String, dynamic>{},
        chargedKurus: done.chargedKurus,
      );
    }
    ensureOpen(data, 'tekrar kapatılamaz');
    final items = readItems(data);
    final payments = readPayments(data);
    // Kalemsiz ama tahsilatlı (eski sürüm kaydı) adisyon: yeni tahsilat
    // alınmadan kapatılır; kayıtlı tutar raporda Mutabakat'ta görünür.
    if (items.isEmpty && payments.isEmpty) {
      throw const OrderException('Boş bir adisyon kapatılamaz.');
    }
    final total = itemsTotalKurus(items);
    final paid = paymentsTotalKurus(payments);
    final remaining = total - paid < 0 ? 0 : total - paid;
    if (expectedKurus != null && expectedKurus != remaining) {
      throw changedElsewhere(remaining);
    }

    if (remaining > 0) {
      final lines = <Map<String, dynamic>>[];
      for (final m in items) {
        final open = _int(m['quantity']) - _int(m['paidQuantity']);
        if (open > 0) {
          lines.add({
            'itemId': m['id'],
            'quantity': open,
            'unitPrice': _double(m['unitPrice']),
          });
        }
      }
      payments.add({
        'id': paymentId,
        'type': type.name,
        'amount': remaining / 100.0,
        'paidAt': nowMs,
        'lines': lines,
      });
    }
    _markAllPaid(items);
    final closingType =
        remaining > 0
            ? type
            : (parsePaymentType(
                  payments.isEmpty ? null : payments.last['type'],
                ) ??
                type);
    final update = <String, dynamic>{
      'items': items,
      'payments': payments,
      'updatedAt': nowMs,
      // Tahsilat yazılmadıysa kimlik burada saklanır (yeniden deneme).
      if (remaining == 0) 'appliedOps': _withOp(data, paymentId),
    };
    return (
      update: _closeFields(update, closingType, nowMs),
      chargedKurus: remaining,
    );
  }

  /// Seçilen kalem adetlerini [type] ile tahsil eder.
  ///
  /// Tahsil edilen tutar = min(seçilen kalemlerin tutarı, kalan tutar).
  /// (Önceden manuel tutarla alınmış para varsa seçili kalemler kalan tutarı
  /// aşabilir; fazlası tahsil edilmez.) Kalan 0'a inerse adisyon kapanır.
  static ({Map<String, dynamic> update, int chargedKurus, bool closed})
  payItems(
    Map<String, dynamic> data, {
    required PaymentType type,
    required Map<String, int> selections,
    required int? expectedKurus,
    required String paymentId,
    required int nowMs,
    int? expectedRemainingKurus,
  }) {
    final done = alreadyApplied(data, paymentId);
    if (done != null) {
      return (
        update: const <String, dynamic>{},
        chargedKurus: done.chargedKurus,
        closed: done.closed,
      );
    }
    ensureOpen(data, 'tahsilat alınamaz');
    final items = readItems(data);
    if (items.isEmpty) {
      throw const OrderException('Boş adisyondan tahsilat alınamaz.');
    }
    final clean = <String, int>{
      for (final e in selections.entries)
        if (e.value > 0) e.key: e.value,
    };
    if (clean.isEmpty) {
      throw const OrderException('Tahsilat için en az bir kalem seçin.');
    }

    final payments = readPayments(data);
    final total = itemsTotalKurus(items);
    final paid = paymentsTotalKurus(payments);
    final remaining = total - paid;
    if (remaining <= 0) {
      throw const OrderException(
        'Bu hesabın tamamı zaten tahsil edilmiş. "Hesabı Kapat" ile kapatın.',
      );
    }
    // Ekranda görülen kalan farklıysa (ilk deneme aslında yazılmış ya da
    // başka cihaz tahsilat almış) aynı kalemler ikinci kez tahsil edilmez.
    if (expectedRemainingKurus != null && expectedRemainingKurus != remaining) {
      throw changedElsewhere(remaining);
    }

    var selectedKurus = 0;
    final lines = <Map<String, dynamic>>[];
    for (final e in clean.entries) {
      final idx = items.indexWhere((m) => m['id'] == e.key);
      if (idx < 0) {
        throw const OrderException(
          'Seçilen kalem bulunamadı (başka bir cihazda değişmiş olabilir).',
        );
      }
      final m = items[idx];
      final open = _int(m['quantity']) - _int(m['paidQuantity']);
      if (e.value > open) {
        throw OrderException(
          '"${m['productName']}" için en fazla $open adet tahsil edilebilir.',
        );
      }
      selectedKurus += itemUnitKurus(m) * e.value;
      items[idx] = {...m, 'paidQuantity': _int(m['paidQuantity']) + e.value};
      lines.add({
        'itemId': e.key,
        'quantity': e.value,
        'unitPrice': _double(m['unitPrice']),
      });
    }

    final charge = selectedKurus < remaining ? selectedKurus : remaining;
    if (expectedKurus != null && expectedKurus != charge) {
      throw changedElsewhere(remaining);
    }
    if (charge <= 0) {
      throw const OrderException('Seçili kalemlerin tutarı 0.');
    }

    payments.add({
      'id': paymentId,
      'type': type.name,
      'amount': charge / 100.0,
      'paidAt': nowMs,
      'lines': lines,
    });

    // Yalnızca PARA tamamlanınca kapanır. (Eski kayıtlarda tüm adetler
    // ödenmiş görünüp para eksik kalabiliyordu; o durumda adisyon açık kalır
    // ve kalan "Hesabı Kapat" ile alınır.)
    final closes = paid + charge >= total;
    final update = <String, dynamic>{
      'items': items,
      'payments': payments,
      'updatedAt': nowMs,
    };
    if (closes) {
      _markAllPaid(items);
      _closeFields(update, type, nowMs);
    }
    return (update: update, chargedKurus: charge, closed: closes);
  }

  /// Kalem seçmeden, elle girilen tutarı [type] ile tahsil eder.
  /// Kalan tutarı aşamaz; kalan 0'a inerse adisyon kapanır.
  /// [expectedRemainingKurus]: ekranda görülen kalan. Farklıysa (ör. ilk
  /// deneme aslında yazılmış ya da başka cihaz tahsilat almış) işlem yapılmaz
  /// — aynı tutarın iki kez kaydedilmesini önler.
  static ({Map<String, dynamic> update, int chargedKurus, bool closed})
  payAmount(
    Map<String, dynamic> data, {
    required PaymentType type,
    required int amountKurus,
    required String paymentId,
    required int nowMs,
    int? expectedRemainingKurus,
  }) {
    if (amountKurus <= 0) {
      throw const OrderException('Geçerli bir tutar girin.');
    }
    final done = alreadyApplied(data, paymentId);
    if (done != null) {
      return (
        update: const <String, dynamic>{},
        chargedKurus: done.chargedKurus,
        closed: done.closed,
      );
    }
    ensureOpen(data, 'tahsilat alınamaz');
    final items = readItems(data);
    if (items.isEmpty) {
      throw const OrderException('Boş adisyondan tahsilat alınamaz.');
    }
    final payments = readPayments(data);
    final total = itemsTotalKurus(items);
    final paid = paymentsTotalKurus(payments);
    final remaining = total - paid;
    if (remaining <= 0) {
      throw const OrderException(
        'Bu hesabın tamamı zaten tahsil edilmiş. "Hesabı Kapat" ile kapatın.',
      );
    }
    if (expectedRemainingKurus != null && expectedRemainingKurus != remaining) {
      throw changedElsewhere(remaining);
    }
    if (amountKurus > remaining) {
      throw OrderException(
        'Kalan tutardan (${tl(remaining)}) fazla tahsilat alınamaz.',
      );
    }
    payments.add({
      'id': paymentId,
      'type': type.name,
      'amount': amountKurus / 100.0,
      'paidAt': nowMs,
      'lines': <Map<String, dynamic>>[],
    });
    final closes = paid + amountKurus >= total;
    final update = <String, dynamic>{'payments': payments, 'updatedAt': nowMs};
    if (closes) {
      _markAllPaid(items);
      update['items'] = items;
      _closeFields(update, type, nowMs);
    }
    return (update: update, chargedKurus: amountKurus, closed: closes);
  }

  /// Açık adisyonu iptal eder. Tahsilat alınmış adisyon iptal edilemez
  /// (alınan para raporlardan kaybolurdu).
  static Map<String, dynamic> cancel(
    Map<String, dynamic> data, {
    required int nowMs,
    String? opId,
  }) {
    // Yeniden denemede (ilk deneme yazılmış) hata vermeden hiçbir şey yapma.
    if (opApplied(data, opId)) return const <String, dynamic>{};
    ensureOpen(data, 'iptal edilemez');
    final payments = readPayments(data);
    final paid = paymentsTotalKurus(payments);
    final anyPaidItem = readItems(data).any((m) => _int(m['paidQuantity']) > 0);
    if (paid > 0 || anyPaidItem) {
      throw OrderException(
        'Bu adisyondan ${tl(paid)} tahsil edildi; iptal edilemez. '
        'Kalan tutarı tahsil edip hesabı kapatın.',
      );
    }
    return {
      'status': OrderStatus.cancelled.name,
      'cancelledAt': nowMs,
      'updatedAt': nowMs,
      if (opId != null) 'appliedOps': _withOp(data, opId),
    };
  }
}
